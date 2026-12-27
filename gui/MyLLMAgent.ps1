param(
    [string]$Model = '',
    [string]$WorkingDirectory = '',
    [string]$ModelsJson = ''
)

function Stop-MyLLMAgent { param($ErrorRecord) Write-Host "[Error] $($ErrorRecord.Exception.Message)"; exit 1 }

function New-AgentSessionState { param([string]$ScriptPath)
    $tokens = $null; $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($ScriptPath, [ref]$tokens, [ref]$errors)
    $state = [Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    foreach ($node in $ast.FindAll({ param($item) $item -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
        $body = $node.Body.Extent.Text.Trim()
        $state.Commands.Add([Management.Automation.Runspaces.SessionStateFunctionEntry]::new($node.Name, $body.Substring(1, $body.Length - 2)))
    }
    return $state
}

function ConvertTo-JsonText { param($Value, [int]$Depth = 30) return (ConvertTo-Json -InputObject $Value -Depth $Depth -Compress) }

function ConvertTo-AgentText { param($Value)
    if ($Value -is [string]) { return $Value }
    if ($Value -is [array]) { return (-join @($Value | ForEach-Object { if ($_.text -is [string]) { $_.text } })) }
    return ''
}

function ConvertFrom-AgentJson { param([string]$Text)
    try { $value = $Text | ConvertFrom-Json; if ($value -is [Management.Automation.PSCustomObject]) { return $value } } catch { }
    return $null
}

function Resolve-AgentPath { param([string]$Path, [string]$BaseDirectory)
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    $text = [Environment]::ExpandEnvironmentVariables($Path.Trim().Trim('"')).Trim()
    if (-not $text) { return '' }
    if (-not [IO.Path]::IsPathRooted($text)) { $text = [IO.Path]::Combine($BaseDirectory, $text) }
    return [IO.Path]::GetFullPath($text)
}

function New-AgentToolError { param([string]$Message, [string]$Path = '', $Extra = $null)
    $result = [ordered]@{ ok = $false }
    if ($Path) { $result['path'] = $Path }
    if ($null -ne $Extra) { foreach ($key in $Extra.Keys) { $result[$key] = $Extra[$key] } }
    $result['error_message'] = $Message
    return $result
}

function Read-File-Tool { param($Arguments, [hashtable]$Config)
    $rawPath = [string]$Arguments['path']
    if ([string]::IsNullOrWhiteSpace($rawPath)) { return (New-AgentToolError '缺少必填参数: path') }
    $path = Resolve-AgentPath $rawPath ([string]$Config['workingDirectory'])
    if ([IO.Directory]::Exists($path)) { return (New-AgentToolError '目标是目录，不是文件' $path) }
    if (-not [IO.File]::Exists($path)) { return (New-AgentToolError '文件不存在' $path) }
    $info = [IO.FileInfo]::new($path); $size = [int64]$info.Length; $modified = $info.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
    if ($size -ge 524288) { return (New-AgentToolError "文件过大: $size 字节，仅支持读取小于 512KB 的文件" $path @{ size_bytes = $size }) }
    try { $text = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) } catch { return (New-AgentToolError '文件读取失败' $path) }
    if ($text.IndexOf([char]0, 0, [Math]::Min($text.Length, 8192)) -ge 0) { return (New-AgentToolError '目标是二进制文件，不支持按文本读取' $path @{ size_bytes = $size; modified_time = $modified; is_binary = $true }) }
    $text = $text.Replace("`r`n", "`n").Replace("`r", "`n")
    $lines = if ($text.Length -eq 0) { 0 } else { @($text.Split("`n")).Count }
    return [ordered]@{ ok = $true; path = $path; size_bytes = $size; modified_time = $modified; total_lines = $lines; content = $text }
}

function Write-File-Tool { param($Arguments, [hashtable]$Config)
    $rawPath = [string]$Arguments['path']
    if ([string]::IsNullOrWhiteSpace($rawPath)) { return (New-AgentToolError '缺少必填参数: path') }
    if (-not $Arguments.ContainsKey('content') -or $null -eq $Arguments['content']) { return (New-AgentToolError '缺少必填参数: content') }
    $content = ([string]$Arguments['content']).Replace("`r`n", "`n").Replace("`r", "`n")
    $path = Resolve-AgentPath $rawPath ([string]$Config['workingDirectory'])
    if ([IO.Directory]::Exists($path)) { return (New-AgentToolError '目标是目录，不能写入文件' $path) }
    $existed = [IO.File]::Exists($path); $backupPath = ''
    if ($existed) {
        try {
            $backupDir = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'my-llm-agent-backups'); [void][IO.Directory]::CreateDirectory($backupDir)
            $backupPath = [IO.Path]::Combine($backupDir, [DateTime]::Now.ToString('yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0, 8) + [IO.Path]::GetExtension($path))
            [IO.File]::Copy($path, $backupPath, $false)
        } catch { return (New-AgentToolError '备份失败，未写入文件' $path) }
    }
    try {
        $parent = [IO.Path]::GetDirectoryName($path); if ($parent) { [void][IO.Directory]::CreateDirectory($parent) }
        [IO.File]::WriteAllText($path, $content, [Text.UTF8Encoding]::new($false))
    } catch { return (New-AgentToolError ('文件写入失败: ' + $_.Exception.Message) $path) }
    $info = [IO.FileInfo]::new($path); $lines = if ($content.Length -eq 0) { 0 } else { @($content.Split("`n")).Count }
    $result = [ordered]@{ ok = $true; path = $path; size_bytes = [int64]$info.Length; modified_time = $info.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'); total_lines = $lines; created = (-not $existed) }
    if ($backupPath) { $result['backup_path'] = $backupPath }
    return $result
}

function Stop-AgentProcessTree { param([Diagnostics.Process]$Process)
    if ($null -eq $Process) { return }
    try {
        $killInfo = [Diagnostics.ProcessStartInfo]::new([IO.Path]::Combine([Environment]::SystemDirectory, 'taskkill.exe'), "/pid $($Process.Id) /t /f")
        $killInfo.UseShellExecute = $false; $killInfo.CreateNoWindow = $true
        $killProcess = [Diagnostics.Process]::Start($killInfo)
        if ($null -ne $killProcess) { [void]$killProcess.WaitForExit(5000); $killProcess.Dispose() }
    } catch { }
    try { if (-not $Process.HasExited) { $Process.Kill() } } catch { }
}

function Invoke-RunCommand-Tool { param($Arguments, [hashtable]$Config)
    $rawPath = [string]$Arguments['path']
    if ([string]::IsNullOrWhiteSpace($rawPath)) { return (New-AgentToolError '缺少必填参数: path') }
    $workDir = [string]$Config['workingDirectory']; $resolvedPath = Resolve-AgentPath $rawPath $workDir
    if (-not [IO.File]::Exists($resolvedPath) -and $rawPath -notmatch '[\\/]') {
        $found = Get-Command $rawPath.Trim() -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $found) { $resolvedPath = [string]$found.Source }
    }
    if (-not [IO.File]::Exists($resolvedPath)) { return (New-AgentToolError "文件不存在: $resolvedPath" $resolvedPath) }
    $extension = [IO.Path]::GetExtension($resolvedPath).ToLowerInvariant()
    if (@('.exe', '.bat', '.cmd', '.py') -notcontains $extension) { return (New-AgentToolError "不支持的文件类型: $extension（仅支持 .exe / .bat / .cmd / .py）" $resolvedPath) }
    $timeout = 60; $rawTimeout = $Arguments['timeout']
    if ($null -ne $rawTimeout -and -not [string]::IsNullOrWhiteSpace([string]$rawTimeout)) {
        $parsed = 0
        if (-not [int]::TryParse(([string]$rawTimeout).Trim(), [ref]$parsed) -or $parsed -lt 1 -or $parsed -gt 3600) { return (New-AgentToolError "timeout 必须是 1-3600 的整数，当前值: $rawTimeout" $resolvedPath) }
        $timeout = $parsed
    }
    $argumentText = if ($null -ne $Arguments['arguments']) { [string]$Arguments['arguments'] } else { '' }
    $argumentSuffix = if ($argumentText) { ' ' + $argumentText } else { '' }
    if (-not [IO.Directory]::Exists($workDir)) { $workDir = [IO.Path]::GetDirectoryName($resolvedPath) }
    $startInfo = [Diagnostics.ProcessStartInfo]::new()
    $startInfo.UseShellExecute = $false; $startInfo.CreateNoWindow = $true; $startInfo.WorkingDirectory = $workDir
    $startInfo.RedirectStandardInput = $true; $startInfo.RedirectStandardOutput = $true; $startInfo.RedirectStandardError = $true
    if ($extension -eq '.exe') {
        $startInfo.FileName = $resolvedPath; $startInfo.Arguments = $argumentText
    } elseif ($extension -eq '.py') {
        $startInfo.FileName = 'python.exe'; $startInfo.Arguments = '-X utf8 "' + $resolvedPath + '"' + $argumentSuffix
        $startInfo.EnvironmentVariables['PYTHONUTF8'] = '1'; $startInfo.EnvironmentVariables['PYTHONIOENCODING'] = 'utf-8'
    } else {
        $startInfo.FileName = $env:ComSpec; $startInfo.Arguments = '/d /s /c "chcp 65001>nul & call "' + $resolvedPath + '"' + $argumentSuffix + '"'
    }
    $stopwatch = [Diagnostics.Stopwatch]::StartNew(); $stdoutBuffer = [BoundedByteBuffer]::new(32768); $stderrBuffer = [BoundedByteBuffer]::new(32768)
    $process = [Diagnostics.Process]::new(); $process.StartInfo = $startInfo
    try {
        try { if (-not $process.Start()) { return (New-AgentToolError '启动进程失败' $resolvedPath @{ arguments = $argumentText }) } }
        catch { return (New-AgentToolError ('启动进程失败: ' + $_.Exception.Message) $resolvedPath @{ arguments = $argumentText }) }
        try { $process.StandardInput.Close() } catch { }
        $stdoutTask = $process.StandardOutput.BaseStream.CopyToAsync($stdoutBuffer); $stderrTask = $process.StandardError.BaseStream.CopyToAsync($stderrBuffer)
        $timedOut = $false
        while (-not $process.WaitForExit(250)) {
            if ($stopwatch.Elapsed.TotalSeconds -ge $timeout) { $timedOut = $true; break }
            Write-AgentPing $Config
        }
        if ($timedOut) { Stop-AgentProcessTree $process; [void]$process.WaitForExit(3000) }
        [void]$stdoutTask.Wait(3000); [void]$stderrTask.Wait(3000); $stopwatch.Stop()
        $exitCode = if ($timedOut) { -1 } else { $process.ExitCode }
        $stdout = [Text.Encoding]::UTF8.GetString($stdoutBuffer.ToArray()); if ($stdout.Length -gt 8000) { $stdout = $stdout.Substring(0, 8000) }
        $stderr = [Text.Encoding]::UTF8.GetString($stderrBuffer.ToArray()); if ($stderr.Length -gt 8000) { $stderr = $stderr.Substring(0, 8000) }
        $result = [ordered]@{ ok = ((-not $timedOut) -and $exitCode -eq 0); path = $resolvedPath; arguments = $argumentText; exit_code = $exitCode; timed_out = $timedOut; working_directory = $workDir; run_time_ms = [int64]$stopwatch.ElapsedMilliseconds; stdout = $stdout; stderr = $stderr }
        if ($timedOut) { $result['error_message'] = "执行超时: $timeout 秒，进程已终止" }
        return $result
    } finally {
        try { if (-not $process.HasExited) { Stop-AgentProcessTree $process } } catch { }
        $process.Dispose(); $stdoutBuffer.Dispose(); $stderrBuffer.Dispose()
    }
}

function Get-AgentErrorText { param($ErrorValue, [string]$Default = '')
    if ($null -eq $ErrorValue) { return $Default }
    if ($ErrorValue -is [string]) { if ($ErrorValue.Length -gt 0) { return $ErrorValue }; return $Default }
    foreach ($key in @('message', 'type', 'code')) { $value = [string]$ErrorValue.$key; if (-not [string]::IsNullOrWhiteSpace($value)) { return $value } }
    return $Default
}

function Get-AgentHttpError { param($WebException)
    $result = @{ statusCode = 0; content = ''; error = $WebException.Message }
    if ($WebException.Status -eq [Net.WebExceptionStatus]::Timeout) { $result.error = '请求超时' }
    $response = $WebException.Response
    if ($null -eq $response) { return $result }
    try {
        $result.statusCode = [int]$response.StatusCode
        $reader = [IO.StreamReader]::new($response.GetResponseStream(), [Text.Encoding]::UTF8, $true)
        try { $result.content = $reader.ReadToEnd() } finally { $reader.Dispose() }
        $json = ConvertFrom-AgentJson $result.content
        $message = if ($null -ne $json) { Get-AgentErrorText $json.error (Get-AgentErrorText $json.message $WebException.Message) } else { $WebException.Message }
        $result.error = "HTTP $($result.statusCode): $message"
    } catch { } finally { try { $response.Dispose() } catch { } }
    return $result
}

function Write-AgentSseRaw { param([hashtable]$Config, [string]$Text)
    $sse = $Config['sse']
    try {
        if (-not [bool]$sse['sseStarted']) {
            $response = $Config['context'].Response
            $response.StatusCode = 200; $response.ContentType = 'text/event-stream; charset=utf-8'; $response.SendChunked = $true
            $response.Headers['Cache-Control'] = 'no-store'; $sse['stream'] = $response.OutputStream; $sse['sseStarted'] = $true
        }
        $bytes = [Text.Encoding]::UTF8.GetBytes($Text); $sse['stream'].Write($bytes, 0, $bytes.Length); $sse['stream'].Flush(); $sse['lastWrite'] = [DateTime]::UtcNow
    } catch { $Config['aborted'] = $true; throw }
}

function Write-AgentSseEvent { param([hashtable]$Config, $Data) Write-AgentSseRaw $Config ("data: " + (ConvertTo-JsonText $Data 30) + "`n`n") }

function Write-AgentSseChunk { param([hashtable]$Config, $Delta = $null, $FinishReason = $null, $Trace = $null, $Messages = $null, $Usage = $null)
    $sse = $Config['sse']; $choices = @()
    if ($null -ne $Delta) { $choices = @([ordered]@{ index = 0; delta = $Delta; finish_reason = $FinishReason }) }
    $chunk = [ordered]@{ id = [string]$sse['assistantId']; object = 'chat.completion.chunk'; created = [long]$sse['created']; model = [string]$sse['model']; choices = $choices }
    if ($null -ne $Trace) { $chunk['agent_trace'] = @($Trace) }
    if ($null -ne $Messages) { $chunk['agent_messages'] = @($Messages) }
    if ($null -ne $Usage) { $chunk['usage'] = $Usage }
    Write-AgentSseEvent $Config $chunk
}

function Write-AgentPing { param([hashtable]$Config)
    $sse = $Config['sse']
    if (-not [bool]$sse['sseStarted'] -or ((([DateTime]::UtcNow) - [DateTime]$sse['lastWrite']).TotalMilliseconds -lt 1000)) { return }
    Write-AgentSseRaw $Config ": ping`n`n"
}

function Write-AgentToolEvent { param([hashtable]$Config, [int]$Index, [int]$Round, [string]$Name, $Arguments, $Result)
    if (-not [bool]$Config['stream']) { return }
    $payload = [ordered]@{ type = 'agent_tool'; index = $Index; round = $Round; name = $Name; arguments = $Arguments }
    if ($null -ne $Result) { $payload['result'] = $Result }
    Write-AgentSseEvent $Config $payload
}

function Invoke-AgentModelRequest { param([object[]]$Messages, [hashtable]$Config)
    $result = @{ ok = $false; statusCode = 0; content = ''; reasoning = ''; tool_calls = @(); model = [string]$Config['model']; responseBody = ''; error = ''; usagePrompt = 0; usageCompletion = 0; usageTotal = 0; finishReason = ''; streamed = $false }
    $stream = [bool]$Config['stream']; $sse = $Config['sse']; $state = @{ text = [Text.StringBuilder]::new(); reasoning = [Text.StringBuilder]::new(); tools = @{}; toolRound = $false }
    $payload = @{}; foreach ($key in $Config['extras'].Keys) { $payload[$key] = $Config['extras'][$key] }
    $payload['model'] = [string]$Config['model']; $payload['messages'] = @($Messages); $payload['tools'] = @(Get-AgentToolDefinitions); $payload['tool_choice'] = 'auto'; $payload['stream'] = $stream
    if ($stream) { $payload['stream_options'] = @{ include_usage = $true } }
    $bodyBytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-JsonText $payload 50)); $response = $null
    $consume = {
        param($chunk, [bool]$deltaMode)
        if ($null -eq $chunk) { $result.error = '模型请求失败: 模型返回内容解析失败'; return $false }
        if ($null -ne $chunk.error) { $result.error = '模型请求失败: ' + (Get-AgentErrorText $chunk.error '模型返回错误'); return $false }
        if ($chunk.id) { $sse['assistantId'] = [string]$chunk.id }
        if ($chunk.created) { $sse['created'] = [long]$chunk.created }
        if ($chunk.model) { $result.model = [string]$chunk.model; $sse['model'] = [string]$chunk.model }
        if ($null -ne $chunk.usage) { $result.usagePrompt = [int]$chunk.usage.prompt_tokens; $result.usageCompletion = [int]$chunk.usage.completion_tokens; $result.usageTotal = [int]$chunk.usage.total_tokens }
        $choice = @($chunk.choices)[0]; if ($null -eq $choice) { return $true }
        if ($choice.finish_reason) { $result.finishReason = [string]$choice.finish_reason }
        $delta = if ($deltaMode) { $choice.delta } else { $choice.message }; if ($null -eq $delta) { return $true }
        $deltaReasoning = ConvertTo-AgentText $delta.reasoning_content; $deltaContent = ConvertTo-AgentText $delta.content
        if ($deltaReasoning) { [void]$state.reasoning.Append($deltaReasoning) }
        if ($deltaContent) { [void]$state.text.Append($deltaContent) }
        if ($null -ne $delta.tool_calls) {
            $toolDeltas = @($delta.tool_calls)
            for ($i = 0; $i -lt $toolDeltas.Count; $i++) {
                $toolDelta = $toolDeltas[$i]; if ($null -eq $toolDelta) { continue }
                if ($deltaMode) { $state.toolRound = $true }
                $toolIndex = if ($null -ne $toolDelta.index) { [int]$toolDelta.index } else { $i }
                if (-not $state.tools.ContainsKey($toolIndex)) { $state.tools[$toolIndex] = @{ id = ''; name = ''; arguments = '' } }
                $entry = $state.tools[$toolIndex]; if ($toolDelta.id) { $entry.id = [string]$toolDelta.id }
                if ($null -ne $toolDelta.function) {
                    $entry.name += [string]$toolDelta.function.name; $argumentDelta = $toolDelta.function.arguments
                    if ($null -ne $argumentDelta) { $entry.arguments += $(if ($argumentDelta -is [string]) { $argumentDelta } else { ConvertTo-JsonText $argumentDelta 20 }) }
                }
            }
        }
        if ($stream -and $deltaMode -and -not $state.toolRound -and ($deltaReasoning -or $deltaContent)) {
            $deltaOut = [ordered]@{}
            if (-not [bool]$sse['roleSent']) { $deltaOut['role'] = 'assistant'; $sse['roleSent'] = $true }
            if ($deltaReasoning) { $deltaOut['reasoning_content'] = $deltaReasoning }
            if ($deltaContent) { $deltaOut['content'] = $deltaContent }
            Write-AgentSseChunk $Config $deltaOut; $result.streamed = $true
        }
        return $true
    }
    try {
        $request = [Net.HttpWebRequest]::Create([string]$Config['chatUrl'])
        $request.Method = 'POST'; $request.Accept = $(if ($stream) { 'text/event-stream' } else { 'application/json' }); $request.UserAgent = 'MyLLMAgent/1.0'; $request.ContentType = 'application/json; charset=utf-8'; $request.ContentLength = $bodyBytes.Length
        $request.Timeout = [Threading.Timeout]::Infinite; $request.ReadWriteTimeout = [Threading.Timeout]::Infinite
        if ($request.RequestUri.IsLoopback) { $request.Proxy = $null }
        $apiKey = [string]$Config['apiKey']; if ($apiKey) { $request.Headers.Add('Authorization', 'Bearer ' + $apiKey.Trim()) }
        $requestStream = $request.GetRequestStream(); try { $requestStream.Write($bodyBytes, 0, $bodyBytes.Length) } finally { $requestStream.Dispose() }
        $response = $request.GetResponse(); $result.statusCode = [int]$response.StatusCode
        $reader = [IO.StreamReader]::new($response.GetResponseStream(), [Text.Encoding]::UTF8, $true)
        try {
            if ((([string]$response.ContentType) -match '(?i)json')) {
                $raw = $reader.ReadToEnd(); $result.responseBody = $raw
                if (-not (& $consume (ConvertFrom-AgentJson $raw) $false)) { return $result }
            } else {
                $sawData = $false; $sawDone = $false
                while ($null -ne ($line = $reader.ReadLine())) {
                    $line = $line.Trim(); if (-not $line.StartsWith('data:')) { continue }
                    $data = $line.Substring(5).Trim(); if (-not $data) { continue }
                    $sawData = $true; if ($data -eq '[DONE]') { $sawDone = $true; break }
                    if (-not (& $consume (ConvertFrom-AgentJson $data) $true)) { return $result }
                }
                if (-not $sawData) { $result.error = '模型请求失败: 上游未返回有效响应'; return $result }
                if (-not $sawDone -and -not $result.finishReason) { $result.error = '模型请求失败: 上游流已中断'; return $result }
            }
            $result.content = $state.text.ToString(); $result.reasoning = $state.reasoning.ToString(); $toolCalls = [Collections.Generic.List[object]]::new()
            foreach ($toolKey in @($state.tools.Keys | Sort-Object)) {
                $entry = $state.tools[$toolKey]; if ([string]::IsNullOrWhiteSpace([string]$entry.name)) { continue }
                $callId = [string]$entry.id; if (-not $callId) { $callId = 'call_' + [Guid]::NewGuid().ToString('N').Substring(0, 10) }
                $toolCalls.Add([ordered]@{ id = $callId; type = 'function'; function = [ordered]@{ name = [string]$entry.name; arguments = [string]$entry.arguments } })
            }
            $result.tool_calls = @($toolCalls.ToArray()); $result.ok = $true; return $result
        } finally { $reader.Dispose() }
    } catch [Net.WebException] {
        if ([bool]$Config['aborted']) { throw }
        $httpError = Get-AgentHttpError $_.Exception
        $result.statusCode = [int]$httpError.statusCode; $result.responseBody = [string]$httpError.content; $result.error = '模型请求失败: ' + [string]$httpError.error
        return $result
    } catch {
        if ([bool]$Config['aborted']) { throw }
        $result.error = '模型请求失败: 网络请求失败: ' + $_.Exception.Message; return $result
    } finally { if ($null -ne $response) { try { $response.Dispose() } catch { } } }
}

function Get-AgentToolDefinitions {
    $p = { param($Type, $Description) [ordered]@{ type = $Type; description = $Description } }
    $tool = { param($Name, $Description, $Properties, [string[]]$Required) [ordered]@{ type = 'function'; function = [ordered]@{ name = $Name; description = $Description; parameters = [ordered]@{ type = 'object'; properties = $Properties; required = @($Required) } } } }
    return @(
        & $tool 'read_file' '读取文本文件，返回文件内容、大小、修改时间、行数。' ([ordered]@{ path = & $p 'string' '读取文件路径（相对工作目录，或绝对路径，文件必须小于 512KB）' }) @('path')
        & $tool 'write_file' '写入文本文件，文件不存在则创建，已存在则覆盖全部内容。' ([ordered]@{
            path = & $p 'string' '写入文件路径（相对工作目录，或绝对路径）'; content = & $p 'string' '要写入的文本内容（UTF-8 编码）' }) @('path', 'content')
        & $tool 'run_command' '执行本地程序或脚本文件（仅支持 .exe / .bat / .cmd / .py），返回退出码、stdout、stderr、耗时和是否超时。' ([ordered]@{
            path = & $p 'string' '可执行文件或脚本路径（绝对路径、相对工作目录，或 PATH 中的命令名）'; arguments = & $p 'string' '传给程序或脚本的参数字符串，默认空'
            timeout = [ordered]@{ type = 'integer'; description = '执行超时时间（单位秒，范围 1-3600，默认 60 秒）'; minimum = 1; maximum = 3600 } }) @('path')
        & $tool 'ask_user' '向用户提问并等待回答，用户可以从提供的选项列表中选择。' ([ordered]@{
            question = & $p 'string' '要向用户提出的问题'; options = [ordered]@{ type = 'array'; items = [ordered]@{ type = 'string' }; description = '提供的选项列表（文本数组，用户可以手动输入或不选）' } }) @('question')
    )
}

function Get-AgentSystemPrompt { param([hashtable]$Config)
    return @"
你是一个 LLM Agent 智能助手，可以调用工具完成任务。
可用工具：read_file（读取文件）、write_file（写入文件）、run_command（执行本地程序或脚本）、ask_user（询问用户）。
需要用户确认同意或补充信息时，使用 ask_user 提问，不要替用户做重要的选择；关键信息或命令结果使用工具确认，不要凭空猜测；最终回答使用和用户提问相同的语言。
可以组合使用工具，编写脚本（batch / powershell / python）或访问互联网完成任务。

当前日期：$([DateTime]::Now.ToString('yyyy-MM-dd'))
操作系统：$([Environment]::OSVersion.VersionString)
工作目录：$([string]$Config['workingDirectory'])
临时文件夹：$([IO.Path]::GetTempPath())

以下规范必须遵守（除非用户明确同意）：
1. 只允许在当前工程所在文件夹和系统临时文件夹内新增、修改、删除文件，禁止直接访问其它文件夹的文件
2. 禁止执行关机、重启操作，禁止关停重要的应用程序或系统服务
3. 禁止修改当前工程的代码记录（如 Git Commit、Revert 等）
"@
}

function Invoke-AskUserTool { param($Arguments, [hashtable]$Config, $AskStore = $null)
    $question = [string]$Arguments['question']
    if ([string]::IsNullOrWhiteSpace($question)) { return (New-AgentToolError '缺少必填参数: question') }
    $options = @()
    if ($null -ne $Arguments['options']) {
        if ($Arguments['options'] -is [string]) { return (New-AgentToolError 'options 必须是字符串数组') }
        foreach ($option in @($Arguments['options'])) {
            if ($option -isnot [string]) { return (New-AgentToolError 'options 必须是字符串数组') }
            if ($option.Trim()) { $options += $option.Trim() }
        }
    }
    if ($null -eq $AskStore) { return (New-AgentToolError '当前非流式请求，不支持向用户提问，请自行决定并说明') }
    $timeoutSeconds = 300; $createdAt = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds(); $askId = [Guid]::NewGuid().ToString('N') + [Guid]::NewGuid().ToString('N')
    $slot = [hashtable]::Synchronized(@{ answered = $false; cancelled = $false; answer = ''; createdAt = $createdAt; timeoutSeconds = $timeoutSeconds })
    try { $AskStore[$askId] = $slot } catch { return (New-AgentToolError '提问保存失败') }
    try {
        Write-AgentSseEvent $Config ([ordered]@{ type = 'agent_ask_user'; id = $askId; question = $question.Trim(); options = @($options); expires_at = [long]($createdAt + $timeoutSeconds); wait_seconds = $timeoutSeconds })
        $deadline = [DateTime]::UtcNow.AddSeconds($timeoutSeconds)
        while ([DateTime]::UtcNow -lt $deadline) {
            if ([bool]$slot['answered']) { return [ordered]@{ ok = $true; answer = [string]$slot['answer'] } }
            if ([bool]$slot['cancelled']) { return [ordered]@{ ok = $false; error_message = '用户已取消回答' } }
            Write-AgentPing $Config; Start-Sleep -Milliseconds 100
        }
        return [ordered]@{ ok = $false; error_message = '等待用户回答超时' }
    } finally { try { $AskStore.Remove($askId) } catch { } }
}

function Invoke-AgentTool { param([string]$Name, $Arguments, [hashtable]$Config, $AskStore = $null)
    if ($null -eq $Arguments) { $Arguments = @{} }
    try {
        switch ($Name) {
            'read_file' { return (Read-File-Tool $Arguments $Config) }
            'write_file' { return (Write-File-Tool $Arguments $Config) }
            'run_command' { return (Invoke-RunCommand-Tool $Arguments $Config) }
            'ask_user' { return (Invoke-AskUserTool $Arguments $Config $AskStore) }
            default { return (New-AgentToolError "未知工具: $Name") }
        }
    } catch { if ([bool]$Config['aborted']) { throw }; return (New-AgentToolError "工具 $Name 执行异常: $($_.Exception.Message)") }
}

function Invoke-AgentTurn { param([object[]]$History, [hashtable]$Config, $AskStore = $null)
    $messages = [Collections.Generic.List[object]]::new()
    foreach ($item in @($History)) { if ($null -ne $item) { $messages.Add($item) } }
    if (-not [bool]$Config['stream']) { $AskStore = $null }
    $systemMessage = [ordered]@{ role = 'system'; content = (Get-AgentSystemPrompt -Config $Config) }
    $turnMessages = [Collections.Generic.List[object]]::new(); $trace = @(); $usagePrompt = 0; $usageCompletion = 0; $usageTotal = 0; $round = 0; $toolIndex = 0
    $lastModel = [string]$Config['model']
    while ($true) {
        $round++
        $response = Invoke-AgentModelRequest -Messages (@($systemMessage) + @($messages.ToArray())) -Config $Config
        $promptTokens = [int]$response.usagePrompt; $completionTokens = [int]$response.usageCompletion; $totalTokens = [int]$response.usageTotal
        $usagePrompt += $promptTokens; $usageCompletion += $completionTokens; $usageTotal += $(if ($totalTokens -gt 0) { $totalTokens } else { $promptTokens + $completionTokens })
        if ([string]$response.model) { $lastModel = [string]$response.model }
        if (-not [bool]$response.ok) {
            $status = [int]$response.statusCode; if ($status -lt 400) { $status = 502 }
            return @{ ok = $false; error = [string]$response.error; errorBody = [string]$response.responseBody; errorStatus = $status }
        }
        $modelReasoning = [string]$response.reasoning; $assistantText = [string]$response.content; $toolCalls = @($response.tool_calls)
        if ($toolCalls.Count -eq 0) {
            $finishReason = [string]$response.finishReason; if ([string]::IsNullOrWhiteSpace($finishReason)) { $finishReason = 'stop' }
            $finalMessage = [ordered]@{ role = 'assistant'; content = $assistantText }; if ($modelReasoning) { $finalMessage['reasoning_content'] = $modelReasoning }
            $turnMessages.Add($finalMessage)
            return @{ ok = $true; output = $assistantText; model = $lastModel; trace = @($trace); agentMessages = @($turnMessages.ToArray()); usagePrompt = $usagePrompt; usageCompletion = $usageCompletion; usageTotal = $usageTotal; reasoning = $modelReasoning; finishReason = $finishReason; streamed = [bool]$response.streamed }
        }
        $assistantMessage = [ordered]@{ role = 'assistant'; content = $(if ($assistantText) { $assistantText } else { $null }); tool_calls = $toolCalls }
        if ($modelReasoning) { $assistantMessage['reasoning_content'] = $modelReasoning }
        $messages.Add($assistantMessage); $turnMessages.Add($assistantMessage)
        foreach ($toolCall in $toolCalls) {
            $toolCallId = [string]$toolCall['id']; $toolName = [string]$toolCall['function']['name']; $toolArguments = [string]$toolCall['function']['arguments']
            $currentIndex = $toolIndex; $toolIndex++; $argumentsTable = @{}
            $parsed = ConvertFrom-AgentJson $toolArguments
            if ($null -ne $parsed) { foreach ($property in $parsed.PSObject.Properties) { $argumentsTable[$property.Name] = $property.Value } }
            $displayArguments = if ($null -ne $parsed) { $argumentsTable } else { $toolArguments }
            Write-AgentToolEvent $Config $currentIndex $round $toolName $displayArguments $null
            $toolStarted = [DateTime]::UtcNow
            $toolResult = if ($null -ne $parsed) { Invoke-AgentTool $toolName $argumentsTable $Config $AskStore } else { New-AgentToolError '工具参数不是合法的 JSON 对象' }
            $toolResult['cost_time_ms'] = [int64](([DateTime]::UtcNow - $toolStarted).TotalMilliseconds)
            try { $toolResultText = ConvertTo-JsonText $toolResult } catch { $toolResultText = '{"ok":false,"error_message":"工具结果序列化失败"}' }
            $toolMessage = [ordered]@{ role = 'tool'; tool_call_id = $toolCallId; content = $toolResultText }
            $messages.Add($toolMessage); $turnMessages.Add($toolMessage)
            $trace += [ordered]@{ round = $round; name = $toolName; arguments = $displayArguments; result = $toolResult }
            Write-AgentToolEvent $Config $currentIndex $round $toolName $displayArguments $toolResult
        }
    }
}

function Get-AgentModelsJsonOptions { param([string]$JsonPath)
    if (-not [IO.File]::Exists($JsonPath)) { return @{ ok = $false; error = 'config unavailable' } }
    try {
        $options = @()
        $config = [IO.File]::ReadAllText($JsonPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($item in @($config.models)) {
            if ($null -eq $item -or ($item.supportsToolCall -is [bool] -and -not $item.supportsToolCall)) { continue }
            $modelId = ([string]$item.id).Trim(); $chatUrl = [regex]::Replace(([string]$item.url).Trim().TrimEnd('/'), '(?i)/models$', '')
            if (-not $modelId -or $chatUrl -notmatch '(?i)^https?://') { continue }
            if ($chatUrl -notmatch '(?i)/chat/completions$') { if ($chatUrl -notmatch '(?i)/v\d+[a-z0-9.]*$') { $chatUrl += '/v1' }; $chatUrl += '/chat/completions' }
            $name = [string]$item.name; if (-not $name) { $name = [string]$item.vendor }
            $options += @{ id = $modelId; name = $name; vendor = [string]$item.vendor; chatUrl = $chatUrl; apiKey = [string]$item.apiKey; desc = [string]$item.desc }
        }
        if ($options.Count -eq 0) { return @{ ok = $false; error = 'config invalid' } }
        return @{ ok = $true; options = $options }
    } catch { return @{ ok = $false; error = 'config invalid' } }
}

function Get-AgentModelEntry { param([hashtable]$State, [string]$ModelId)
    $options = Get-AgentModelsJsonOptions ([string]$State['modelsJsonPath'])
    if (-not [bool]$options.ok) { return @{ ok = $false; status = 500; error = [string]$options.error } }
    $pool = @($options.options | Where-Object { [string]$_.id -eq $ModelId })
    if ($pool.Count -eq 0) { return @{ ok = $false; status = 404; error = 'model not found' } }
    return @{ ok = $true; status = 200; entry = (Get-Random -InputObject $pool) }
}

function Read-AgentHttpBody { param($Context)
    $reader = [IO.StreamReader]::new($Context.Request.InputStream, [Text.Encoding]::UTF8)
    try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
}

function Send-AgentHttpBytes { param($Context, [int]$StatusCode, [string]$ContentType, [byte[]]$Bytes)
    $response = $Context.Response
    $response.StatusCode = $StatusCode; $response.ContentType = $ContentType; $response.ContentLength64 = $Bytes.Length; $response.Headers['Cache-Control'] = 'no-store'
    if ($Bytes.Length -gt 0) { $response.OutputStream.Write($Bytes, 0, $Bytes.Length) }
    $response.OutputStream.Flush(); $response.Close()
}

function Send-AgentHttpJson { param($Context, [int]$StatusCode, $Data) Send-AgentHttpBytes $Context $StatusCode 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes((ConvertTo-JsonText $Data 30))) }

function Send-AgentHttpError { param($Context, [int]$StatusCode, [string]$Message) Send-AgentHttpJson $Context $StatusCode ([ordered]@{ error = [ordered]@{ message = $Message; type = $Message; code = $Message; param = $Message } }) }

function Send-AgentStaticFile { param($Context, [string]$FilePath, [string]$ContentType)
    if ([string]::IsNullOrEmpty($FilePath) -or -not [IO.File]::Exists($FilePath)) { Send-AgentHttpError $Context 404 'not found'; return }
    try { $bytes = [IO.File]::ReadAllBytes($FilePath) } catch { Send-AgentHttpError $Context 500 'read file failed'; return }
    Send-AgentHttpBytes $Context 200 $ContentType $bytes
}

function Invoke-AgentServerModels { param($Context, [hashtable]$State)
    $options = Get-AgentModelsJsonOptions ([string]$State['modelsJsonPath'])
    if (-not [bool]$options.ok) { Send-AgentHttpError $Context 500 ([string]$options.error); return }
    $defaultId = [string]$State['defaultModel']; $data = @(); $seen = @{}
    foreach ($option in @($options.options)) {
        $id = [string]$option.id; if ($seen.ContainsKey($id)) { continue }
        $seen[$id] = $true; $entry = [ordered]@{ id = $id; object = 'model'; created = 0; owned_by = [string]$option.name }
        if ($defaultId -and $id -eq $defaultId) { $data = @($entry) + $data } else { $data += $entry }
    }
    Send-AgentHttpJson $Context 200 ([ordered]@{ object = 'list'; data = @($data) })
}

function Invoke-AgentServerModelInfo { param($Context, [hashtable]$State, [string]$ModelId)
    $modelResult = Get-AgentModelEntry $State $ModelId
    if (-not [bool]$modelResult['ok']) { Send-AgentHttpError $Context ([int]$modelResult['status']) ([string]$modelResult['error']); return }
    $entry = $modelResult['entry']
    Send-AgentHttpJson $Context 200 ([ordered]@{ id = [string]$entry.id; object = 'model'; created = 0; owned_by = [string]$entry.name; name = [string]$entry.name; vendor = [string]$entry.vendor; desc = [string]$entry.desc })
}

function Add-AgentLogRecord { param([hashtable]$State, $Request, [int]$StatusCode, $Response)
    try {
        $records = $State['logRecords']
        [void]$records.Add((ConvertTo-JsonText ([ordered]@{ timestamp = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss'); request = $Request; code = $StatusCode; response = $Response })))
        while ($records.Count -gt 100) { $records.RemoveAt(0) }
    } catch { }
}

function Send-AgentChatError { param($Context, [hashtable]$State, $Request, [int]$StatusCode, [string]$Message)
    Add-AgentLogRecord $State $Request $StatusCode $Message; Send-AgentHttpError $Context $StatusCode $Message
}

function Invoke-AgentServerAskAnswer { param($Context, [hashtable]$State)
    $request = ConvertFrom-AgentJson (Read-AgentHttpBody $Context)
    if ($null -eq $request) { Send-AgentHttpError $Context 400 'request invalid'; return }
    $askId = [string]$request.id
    if ($askId -notmatch '^[a-f0-9]{64}$') { Send-AgentHttpError $Context 400 'id invalid'; return }
    if (-not $State['asks'].ContainsKey($askId)) { Send-AgentHttpError $Context 404 'ask not found'; return }
    $slot = $State['asks'][$askId]
    if ([bool]$slot['answered']) { Send-AgentHttpError $Context 409 'ask already answered'; return }
    if ([bool]$slot['cancelled']) { Send-AgentHttpError $Context 409 'ask already cancelled'; return }
    if ([string]$request.action -eq 'cancel') { $slot['cancelled'] = $true; Send-AgentHttpJson $Context 200 ([ordered]@{ ok = $true; id = $askId; cancelled = $true }); return }
    if (([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$slot['createdAt']) -gt [int]$slot['timeoutSeconds']) { Send-AgentHttpError $Context 410 '已超时'; return }
    $slot['answer'] = if ($null -eq $request.answer) { '' } else { ([string]$request.answer).Trim() }; $slot['answered'] = $true
    Send-AgentHttpJson $Context 200 ([ordered]@{ ok = $true; id = $askId })
}

function Invoke-AgentServerChat { param($Context, [hashtable]$State)
    $rawBody = Read-AgentHttpBody $Context; $request = ConvertFrom-AgentJson $rawBody
    if ($null -eq $request) { Send-AgentChatError $Context $State $rawBody 400 'request invalid'; return }
    $history = [Collections.Generic.List[object]]::new()
    foreach ($item in @($request.messages)) { if ($null -ne $item -and -not [string]::IsNullOrWhiteSpace([string]$item.role)) { $history.Add($item) } }
    if ($history.Count -eq 0) { Send-AgentChatError $Context $State $request 400 'messages invalid'; return }
    $modelId = [string]$request.model
    if ([string]::IsNullOrWhiteSpace($modelId)) { Send-AgentChatError $Context $State $request 400 'model required'; return }
    $modelResult = Get-AgentModelEntry $State $modelId
    if (-not [bool]$modelResult.ok) { Send-AgentChatError $Context $State $request ([int]$modelResult.status) ([string]$modelResult.error); return }
    $model = $modelResult.entry; $extras = @{}
    foreach ($property in $request.PSObject.Properties) { if ($property.Name -notin @('model', 'messages', 'stream', 'stream_options', 'tools', 'tool_choice')) { $extras[$property.Name] = $property.Value } }
    $streamRequest = ($request.stream -is [bool] -and $request.stream)
    $sse = @{ sseStarted = $false; assistantId = 'chatcmpl-' + [Guid]::NewGuid().ToString('N').Substring(0, 20); created = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds(); model = [string]$model.id; roleSent = $false; lastWrite = [DateTime]::UtcNow }
    $config = @{ chatUrl = [string]$model.chatUrl; apiKey = [string]$model.apiKey; model = [string]$model.id; workingDirectory = [string]$State['workingDirectory']; extras = $extras; context = $Context; sse = $sse; stream = $streamRequest; aborted = $false }
    try { $turn = Invoke-AgentTurn -History @($history.ToArray()) -Config $config -AskStore $State['asks'] }
    catch {
        if ([bool]$config['aborted']) { Add-AgentLogRecord $State $request 499 'client aborted'; try { $Context.Response.Close() } catch { }; return }
        $turn = @{ ok = $false; error = ('Agent 执行异常: ' + $_.Exception.Message); errorBody = ''; errorStatus = 500 }
    }
    if (-not [bool]$turn['ok']) {
        $message = [string]$turn['error']; if ([string]::IsNullOrWhiteSpace($message)) { $message = '未知错误' }
        $status = [int]$turn['errorStatus']; if ($status -lt 400) { $status = 502 }
        $errorBody = [string]$turn['errorBody']; if ([string]::IsNullOrWhiteSpace($errorBody)) { $errorBody = $message }
        Add-AgentLogRecord $State $request $status $errorBody
        try {
            if ([bool]$sse['sseStarted']) { Write-AgentSseEvent $config ([ordered]@{ type = 'agent_error'; status = $status; body = $errorBody }); Write-AgentSseRaw $config "data: [DONE]`n`n"; $Context.Response.Close() }
            elseif ($errorBody.TrimStart().StartsWith('{')) { Send-AgentHttpBytes $Context $status 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes($errorBody)) }
            else { Send-AgentHttpError $Context $status $message }
        } catch { try { $Context.Response.Close() } catch { } }
        return
    }
    $resultModel = [string]$turn['model']; if (-not $resultModel) { $resultModel = [string]$config['model'] }
    $answer = [string]$turn['output']; $reasoning = [string]$turn['reasoning']; $finishReason = [string]$turn['finishReason']; if (-not $finishReason) { $finishReason = 'stop' }
    $usagePrompt = [int]$turn['usagePrompt']; $usageCompletion = [int]$turn['usageCompletion']; $usageTotal = [int]$turn['usageTotal']; if ($usageTotal -le 0) { $usageTotal = $usagePrompt + $usageCompletion }
    $usage = $null; if ($usageTotal -gt 0) { $usage = [ordered]@{ prompt_tokens = $usagePrompt; completion_tokens = $usageCompletion; total_tokens = $usageTotal } }
    $message = [ordered]@{ role = 'assistant'; content = $answer }; if ($reasoning) { $message['reasoning_content'] = $reasoning }
    $trace = @($turn['trace']); $agentMessages = @($turn['agentMessages'])
    $responseObject = [ordered]@{ id = [string]$sse['assistantId']; object = 'chat.completion'; created = [long]$sse['created']; model = $resultModel; choices = @([ordered]@{ index = 0; message = $message; finish_reason = $finishReason }) }
    if ($null -ne $usage) { $responseObject['usage'] = $usage }
    $responseObject['agent_trace'] = $trace; $responseObject['agent_messages'] = $agentMessages
    Add-AgentLogRecord $State $request 200 $responseObject; $sse['model'] = $resultModel
    try {
        if (-not $streamRequest) { Send-AgentHttpJson $Context 200 $responseObject; return }
        if (-not [bool]$turn['streamed']) { Write-AgentSseChunk $config $message $null $trace $agentMessages }
        Write-AgentSseChunk $config @{} $finishReason $trace $agentMessages
        if ($null -ne $usage) { Write-AgentSseChunk $config $null $null $null $null $usage }
        Write-AgentSseRaw $config "data: [DONE]`n`n"; $Context.Response.Close()
    } catch { try { $Context.Response.Close() } catch { } }
}

function Invoke-AgentServerRequest { param($Context, [hashtable]$State, [string]$WebRoot)
    try {
        $request = $Context.Request; $method = $request.HttpMethod; $path = $request.Url.AbsolutePath
        if ($method -eq 'POST') {
            if ($path -eq '/api/v1/chat/completions') { Invoke-AgentServerChat $Context $State }
            elseif ($path -eq '/api/v1/ask_user/answer') { Invoke-AgentServerAskAnswer $Context $State }
            else { Send-AgentHttpError $Context 404 'not found' }
            return
        }
        if ($method -ne 'GET') { $Context.Response.AddHeader('Allow', 'GET, POST'); Send-AgentHttpError $Context 405 'method not allowed'; return }
        if ($path -eq '/' -or $path -eq '/index.html') { Send-AgentStaticFile $Context ([IO.Path]::Combine($WebRoot, 'index.html')) 'text/html; charset=utf-8'; return }
        if ($path -eq '/api/index.html') { Send-AgentStaticFile $Context ([IO.Path]::Combine($WebRoot, 'api-doc.html')) 'text/html; charset=utf-8'; return }
        if ($path.StartsWith('/vendor/')) {
            $fileName = $path.Substring(8)
            if (-not $fileName -or $fileName -match '[\\/]|\.\.') { Send-AgentHttpError $Context 404 'not found'; return }
            $contentType = if ($fileName.EndsWith('.js')) { 'application/javascript; charset=utf-8' } elseif ($fileName.EndsWith('.css')) { 'text/css; charset=utf-8' } else { 'application/octet-stream' }
            Send-AgentStaticFile $Context ([IO.Path]::Combine($WebRoot, 'vendor', $fileName)) $contentType; return
        }
        if ($path.StartsWith('/api/v1/models/')) { Invoke-AgentServerModelInfo $Context $State ([Uri]::UnescapeDataString($path.Substring(15))); return }
        if ($path -eq '/api/v1/log/view') { Send-AgentHttpBytes $Context 200 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes('[' + (@($State['logRecords'].ToArray()) -join ',') + ']')); return }
        if ($path -eq '/api/v1/log/clear') { $State['logRecords'].Clear(); Send-AgentHttpBytes $Context 200 'text/plain; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes('clear ok')); return }
        if ($path -eq '/api/v1' -or $path -eq '/api/v1/models') { Invoke-AgentServerModels $Context $State; return }
        Send-AgentHttpError $Context 404 'not found'
    } catch { try { Send-AgentHttpError $Context 500 $_.Exception.Message } catch { try { $Context.Response.Abort() } catch { } } }
}

function Start-AgentServer { param([string]$ScriptPath, [string]$WebRoot, [hashtable]$State)
    $pool = [Management.Automation.Runspaces.RunspaceFactory]::CreateRunspacePool(1, 16, (New-AgentSessionState $ScriptPath), $Host); $pool.Open()
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $port = [int]$probe.LocalEndpoint.Port; $probe.Stop()
    $listener = [Net.HttpListener]::new(); $listener.Prefixes.Add("http://127.0.0.1:$port/"); $listener.Start()
    $acceptLoop = @'
param($Listener, $Pool, $SharedState, $WebRoot)
$jobs = [System.Collections.ArrayList]::new()
while ($Listener.IsListening) {
    $context = $null; try { $context = $Listener.GetContext() } catch { break }
    for ($jobIndex = $jobs.Count - 1; $jobIndex -ge 0; $jobIndex--) {
        $job = $jobs[$jobIndex]; $done = $false
        try { $done = $job['async'].IsCompleted } catch { $done = $true }
        if (-not $done) { continue }
        try { [void]$job['ps'].EndInvoke($job['async']) } catch { }; try { $job['ps'].Dispose() } catch { }; $jobs.RemoveAt($jobIndex)
    }
    $requestPowerShell = $null
    try {
        $requestPowerShell = [System.Management.Automation.PowerShell]::Create(); $requestPowerShell.RunspacePool = $Pool
        [void]$requestPowerShell.AddCommand('Invoke-AgentServerRequest').AddArgument($context).AddArgument($SharedState).AddArgument($WebRoot)
        [void]$jobs.Add(@{ ps = $requestPowerShell; async = $requestPowerShell.BeginInvoke() })
    } catch {
        try { if ($null -ne $requestPowerShell) { $requestPowerShell.Dispose() } } catch { }
        try { $context.Response.StatusCode = 500; $context.Response.Close() } catch { }
    }
}
'@
    $runspace = [Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace(); $runspace.ApartmentState = [Threading.ApartmentState]::MTA; $runspace.Open()
    $serverPowerShell = [Management.Automation.PowerShell]::Create(); $serverPowerShell.Runspace = $runspace
    [void]$serverPowerShell.AddScript($acceptLoop).AddArgument($listener).AddArgument($pool).AddArgument($State).AddArgument($WebRoot); [void]$serverPowerShell.BeginInvoke()
    return @{ Listener = $listener; Pool = $pool; Runspace = $runspace; PowerShell = $serverPowerShell; BaseUrl = "http://127.0.0.1:$port/" }
}

function Stop-AgentServer { param($Server)
    if ($null -eq $Server) { return }
    try { $Server.Listener.Stop(); $Server.Listener.Close() } catch { }
    try { [void]$Server.PowerShell.BeginStop($null, $null); $Server.PowerShell.Dispose() } catch { }
    try { $Server.Runspace.Close(); $Server.Runspace.Dispose() } catch { }
    try { $Server.Pool.Close(); $Server.Pool.Dispose() } catch { }
}

function Show-AgentFatalDialog { param($Form, [string]$Message)
    try { [void][Windows.Forms.MessageBox]::Show($Form, $Message, 'MyLLMAgent', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Error) } catch { }
    try { $Form.Close() } catch { }
}

function Show-AgentTab { param([hashtable]$Tab)
    foreach ($item in $script:agentTabs) { $item['View'].Visible = ($item -eq $Tab); $item['Button'].Invalidate() }
    $script:agentActiveTab = $Tab
}

function Update-AgentTabs {
    $count = $script:agentTabs.Count
    $available = $script:agentTabStrip.ClientSize.Width - $script:agentAddButton.Width - 26 - ($count * 6)
    $width = [Math]::Max(80, [Math]::Min(200, [int]($available / [Math]::Max(1, $count))))
    foreach ($item in $script:agentTabs) { $item['Closable'] = ($count -gt 1); $item['Button'].Width = $width; $item['Button'].Invalidate() }
}

function Close-AgentTab { param([hashtable]$Tab)
    if ($null -eq $Tab -or $script:agentTabs.Count -le 1) { return }
    $index = $script:agentTabs.IndexOf($Tab); if ($index -lt 0) { return }
    $wasActive = ($script:agentActiveTab -eq $Tab)
    $script:agentTabs.RemoveAt($index); $script:agentTabStrip.Controls.Remove($Tab['Button']); $script:agentContentPanel.Controls.Remove($Tab['View'])
    try { $Tab['View'].Dispose() } catch { }; try { $Tab['Button'].Dispose() } catch { }
    Update-AgentTabs
    if ($wasActive) { Show-AgentTab $script:agentTabs[[Math]::Min($index, $script:agentTabs.Count - 1)] }
}

function Add-AgentTab {
    $script:agentTabCounter++; $tabId = $script:agentTabCounter
    $preferredModel = if ($null -ne $script:agentActiveTab) { [string]$script:agentActiveTab['Model'] } else { '' }
    $pageUrl = $script:agentBaseUrl + '?tab=' + $tabId + $(if ($preferredModel) { '&model=' + [Uri]::EscapeDataString($preferredModel) } else { '' })
    $button = [Windows.Forms.Button]::new(); $button.Size = [Drawing.Size]::new(200, 32); $button.Margin = [Windows.Forms.Padding]::new(0, 0, 6, 0); $button.TabStop = $false
    $button.FlatStyle = [Windows.Forms.FlatStyle]::Flat; $button.FlatAppearance.BorderSize = 0; $button.UseVisualStyleBackColor = $false
    $button.BackColor = [Drawing.Color]::White; $button.FlatAppearance.MouseOverBackColor = [Drawing.Color]::White; $button.FlatAppearance.MouseDownBackColor = [Drawing.Color]::White; $button.Cursor = [Windows.Forms.Cursors]::Hand
    $view = [Microsoft.Web.WebView2.WinForms.WebView2]::new(); $view.Dock = [Windows.Forms.DockStyle]::Fill; $view.Visible = $false
    $tab = @{ Id = $tabId; Title = "会话 $tabId"; Button = $button; View = $view; Model = $preferredModel; Url = $pageUrl; Hover = $false; Closable = $false }
    $button.Tag = $tab; $view.Tag = $tab
    $button.Add_Paint({ param($sender, $e)
        $tab = $sender.Tag; $active = ($script:agentActiveTab -eq $tab); $g = $e.Graphics
        $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $rect = [Drawing.Rectangle]::new(0, 0, $sender.Width - 1, $sender.Height - 1); $d = 16
        $path = [Drawing.Drawing2D.GraphicsPath]::new()
        $path.AddArc($rect.X, $rect.Y, $d, $d, 180, 90); $path.AddArc($rect.Right - $d, $rect.Y, $d, $d, 270, 90)
        $path.AddArc($rect.Right - $d, $rect.Bottom - $d, $d, $d, 0, 90); $path.AddArc($rect.X, $rect.Bottom - $d, $d, $d, 90, 90); $path.CloseFigure()
        $back = if ($active) { [Drawing.Color]::FromArgb(243, 239, 255) } elseif ([bool]$tab['Hover']) { [Drawing.Color]::FromArgb(243, 244, 246) } else { [Drawing.Color]::White }
        $brush = [Drawing.SolidBrush]::new($back); $g.FillPath($brush, $path); $brush.Dispose()
        if ($active) { $pen = [Drawing.Pen]::new([Drawing.Color]::FromArgb(217, 208, 247), 1); $g.DrawPath($pen, $path); $pen.Dispose() }
        $path.Dispose()
        $fore = if ($active) { [Drawing.Color]::FromArgb(91, 63, 166) } else { [Drawing.Color]::FromArgb(89, 99, 110) }
        $font = if ($active) { $script:agentTabFontBold } else { $script:agentTabFont }
        $titleFlags = [Windows.Forms.TextFormatFlags]::VerticalCenter -bor [Windows.Forms.TextFormatFlags]::EndEllipsis -bor [Windows.Forms.TextFormatFlags]::NoPrefix
        [Windows.Forms.TextRenderer]::DrawText($g, [string]$tab['Title'], $font, [Drawing.Rectangle]::new(12, 0, $sender.Width - 42, $sender.Height), $fore, $titleFlags)
        if ([bool]$tab['Closable']) {
            $closeFlags = $titleFlags -bor [Windows.Forms.TextFormatFlags]::HorizontalCenter
            [Windows.Forms.TextRenderer]::DrawText($g, '×', $script:agentTabFont, [Drawing.Rectangle]::new($sender.Width - 30, 0, 22, $sender.Height), [Drawing.Color]::FromArgb(140, 149, 159), $closeFlags)
        }
    })
    $button.Add_MouseDown({ param($sender, $e)
        if ($e.Button -ne [Windows.Forms.MouseButtons]::Left) { return }
        if ([bool]$sender.Tag['Closable'] -and $e.X -ge ($sender.Width - 30)) { Close-AgentTab $sender.Tag; return }
        Show-AgentTab $sender.Tag
    })
    $button.Add_MouseEnter({ param($sender, $e) $sender.Tag['Hover'] = $true; $sender.Invalidate() })
    $button.Add_MouseLeave({ param($sender, $e) $sender.Tag['Hover'] = $false; $sender.Invalidate() })
    $view.Add_CoreWebView2InitializationCompleted({
        param($sender, $e)
        if (-not $e.IsSuccess) { Show-AgentFatalDialog $script:agentMainForm ('WebView2 初始化失败: ' + $(if ($e.InitializationException) { $e.InitializationException.Message } else { '未知错误' })); return }
        try {
            $core = $sender.CoreWebView2
            $core.Settings.AreDevToolsEnabled = $false; $core.Settings.IsStatusBarEnabled = $false
            $core.Add_NewWindowRequested({ param($s, $eventArgs) $eventArgs.Handled = $true; try { Start-Process $eventArgs.Uri } catch { } })
            $core.Add_NavigationStarting({ param($s, $eventArgs) if ($eventArgs.Uri -eq 'about:blank' -or $eventArgs.Uri.StartsWith($script:agentBaseUrl)) { return }; $eventArgs.Cancel = $true; try { Start-Process $eventArgs.Uri } catch { } })
            $core.Add_WebMessageReceived({
                param($s, $eventArgs)
                try {
                    $message = $eventArgs.WebMessageAsJson | ConvertFrom-Json
                    if ([string]$message.type -eq 'model' -and $eventArgs.Source -match '[?&]tab=(\d+)') { foreach ($item in $script:agentTabs) { if ($item['Id'] -eq [int]$Matches[1]) { $item['Model'] = [string]$message.value } } }
                } catch { }
            })
            $sender.Source = [Uri]$sender.Tag['Url']
        } catch { Show-AgentFatalDialog $script:agentMainForm ('WebView2 初始化失败: ' + $_.Exception.Message) }
    })
    $script:agentTabs.Add($tab); $script:agentTabStrip.Controls.Add($button); $script:agentTabStrip.Controls.SetChildIndex($script:agentAddButton, $script:agentTabStrip.Controls.Count - 1)
    $script:agentContentPanel.Controls.Add($view); Show-AgentTab $tab; Update-AgentTabs
    try { [void]$view.Handle; [void]$view.EnsureCoreWebView2Async($script:agentWebViewEnv) } catch { Show-AgentFatalDialog $script:agentMainForm ('WebView2 初始化失败: ' + $_.Exception.Message) }
}

try {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles(); [Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)
    [Net.ServicePointManager]::DefaultConnectionLimit = 32; [Net.ServicePointManager]::Expect100Continue = $false
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
public static class AgentNative {
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
}
public sealed class BoundedByteBuffer : MemoryStream {
    private readonly int _max;
    public BoundedByteBuffer(int max) { _max = max; }
    public override void Write(byte[] buffer, int offset, int count) {
        int remaining = _max - (int)Length;
        if (count > 0 && remaining > 0) base.Write(buffer, offset, Math.Min(count, remaining));
    }
    public override Task WriteAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken) { Write(buffer, offset, count); return Task.CompletedTask; }
}
'@
    [void][AgentNative]::SetProcessDpiAwarenessContext([IntPtr](-4))
} catch { Stop-MyLLMAgent $_ }

$scriptDirectory = $PSScriptRoot
$modelsJsonPath = if ([string]::IsNullOrWhiteSpace($ModelsJson)) { [IO.Path]::Combine([Environment]::GetFolderPath('UserProfile'), '.codebuddy', 'models.json') } else { Resolve-AgentPath $ModelsJson $scriptDirectory }
$workingDirText = Resolve-AgentPath $WorkingDirectory $scriptDirectory
if (-not $workingDirText -or -not [IO.Directory]::Exists($workingDirText)) { $workingDirText = $scriptDirectory }
$webRoot = [IO.Path]::Combine($scriptDirectory, 'web')
$serverState = [hashtable]::Synchronized(@{
    modelsJsonPath = $modelsJsonPath; defaultModel = $Model.Trim(); workingDirectory = $workingDirText
    asks = [hashtable]::Synchronized(@{}); logRecords = [Collections.ArrayList]::Synchronized([Collections.ArrayList]::new())
})
$server = $null; $mainForm = $null
try { $server = Start-AgentServer -ScriptPath $PSCommandPath -WebRoot $webRoot -State $serverState } catch { Stop-MyLLMAgent $_ }

try {
    $webViewDir = [IO.Path]::Combine($scriptDirectory, 'lib', 'webview2')
    Add-Type -Path ([IO.Path]::Combine($webViewDir, 'Microsoft.Web.WebView2.Core.dll'))
    Add-Type -Path ([IO.Path]::Combine($webViewDir, 'Microsoft.Web.WebView2.WinForms.dll'))
    $env:PATH = [IO.Path]::Combine($webViewDir, 'x64') + ';' + $env:PATH

    $mainForm = [Windows.Forms.Form]::new(); $mainForm.Text = 'MyLLMAgent'; $mainForm.Size = [Drawing.Size]::new(1380, 1000); $mainForm.MinimumSize = [Drawing.Size]::new(960, 640)
    $mainForm.StartPosition = [Windows.Forms.FormStartPosition]::CenterScreen; $mainForm.BackColor = [Drawing.Color]::FromArgb(250, 250, 250)
    $script:agentMainForm = $mainForm; $script:agentBaseUrl = [string]$server.BaseUrl; $script:agentTabs = [Collections.Generic.List[object]]::new(); $script:agentActiveTab = $null; $script:agentTabCounter = 0
    $script:agentWebViewUserData = [IO.Path]::Combine([Environment]::GetFolderPath('LocalApplicationData'), 'MyLLMAgent', 'WebView2'); [void][IO.Directory]::CreateDirectory($script:agentWebViewUserData); $script:agentWebViewEnv = $null
    $script:agentTabFont = [Drawing.Font]::new('Microsoft YaHei UI', 9); $script:agentTabFontBold = [Drawing.Font]::new('Microsoft YaHei UI', 9, [Drawing.FontStyle]::Bold); $script:agentAddFont = [Drawing.Font]::new('Microsoft YaHei UI', 12)

    $script:agentTabStrip = [Windows.Forms.FlowLayoutPanel]::new(); $script:agentTabStrip.Dock = [Windows.Forms.DockStyle]::Fill; $script:agentTabStrip.Margin = [Windows.Forms.Padding]::new(0); $script:agentTabStrip.WrapContents = $false
    $script:agentTabStrip.Padding = [Windows.Forms.Padding]::new(12, 8, 12, 2); $script:agentTabStrip.BackColor = [Drawing.Color]::White
    $script:agentTabStrip.Add_Paint({ param($sender, $e) $pen = [Drawing.Pen]::new([Drawing.Color]::FromArgb(230, 233, 239), 1); $e.Graphics.DrawLine($pen, 0, $sender.Height - 1, $sender.Width, $sender.Height - 1); $pen.Dispose() })
    $script:agentTabStrip.Add_Resize({ param($sender, $e) Update-AgentTabs })
    $script:agentAddButton = [Windows.Forms.Button]::new(); $script:agentAddButton.Text = '+'; $script:agentAddButton.Size = [Drawing.Size]::new(32, 32); $script:agentAddButton.Margin = [Windows.Forms.Padding]::new(2, 0, 0, 0); $script:agentAddButton.TabStop = $false
    $script:agentAddButton.FlatStyle = [Windows.Forms.FlatStyle]::Flat; $script:agentAddButton.FlatAppearance.BorderSize = 0; $script:agentAddButton.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb(243, 244, 246); $script:agentAddButton.UseVisualStyleBackColor = $false
    $script:agentAddButton.BackColor = [Drawing.Color]::White; $script:agentAddButton.ForeColor = [Drawing.Color]::FromArgb(89, 99, 110); $script:agentAddButton.Font = $script:agentAddFont; $script:agentAddButton.Cursor = [Windows.Forms.Cursors]::Hand
    $script:agentAddButton.Add_Click({ param($sender, $e) Add-AgentTab }); $script:agentTabStrip.Controls.Add($script:agentAddButton)

    $script:agentContentPanel = [Windows.Forms.Panel]::new(); $script:agentContentPanel.Dock = [Windows.Forms.DockStyle]::Fill; $script:agentContentPanel.Margin = [Windows.Forms.Padding]::new(0)
    $layout = [Windows.Forms.TableLayoutPanel]::new(); $layout.Dock = [Windows.Forms.DockStyle]::Fill; $layout.ColumnCount = 1; $layout.RowCount = 2
    [void]$layout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new([Windows.Forms.SizeType]::Percent, 100)); [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new([Windows.Forms.SizeType]::Absolute, 46)); [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new([Windows.Forms.SizeType]::Percent, 100))
    $layout.Controls.Add($script:agentTabStrip, 0, 0); $layout.Controls.Add($script:agentContentPanel, 0, 1); $mainForm.Controls.Add($layout)
    $mainForm.Add_Shown({ param($sender, $e)
        try { $script:agentWebViewEnv = [Microsoft.Web.WebView2.Core.CoreWebView2Environment]::CreateAsync($null, $script:agentWebViewUserData).GetAwaiter().GetResult(); Add-AgentTab }
        catch { Show-AgentFatalDialog $script:agentMainForm ('WebView2 初始化失败: ' + $_.Exception.Message) }
    })
} catch { Stop-MyLLMAgent $_ }

try { [Windows.Forms.Application]::Run($mainForm) } catch { Stop-MyLLMAgent $_ }
Stop-AgentServer $server
try { if ($null -ne $mainForm) { $mainForm.Dispose() } } catch { }
