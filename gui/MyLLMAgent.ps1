param(
    [string]$Model = '',
    [string]$WorkingDirectory = '',
    [string]$ModelsJson = ''
)

function Stop-MyLLMAgent { param($ErrorRecord)
    Write-Host "[Error] $($ErrorRecord.Exception.Message)"
    exit 1
}

function New-AgentSessionState { param([string]$ScriptPath)
    $tokens = $null; $parseErrors = $null
    $scriptAst = [Management.Automation.Language.Parser]::ParseFile($ScriptPath, [ref]$tokens, [ref]$parseErrors)
    $sessionState = [Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    foreach ($functionNode in $scriptAst.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
        $bodyText = $functionNode.Body.Extent.Text.Trim()
        $sessionState.Commands.Add([Management.Automation.Runspaces.SessionStateFunctionEntry]::new($functionNode.Name, $bodyText.Substring(1, $bodyText.Length - 2)))
    }
    return $sessionState
}

function ConvertTo-JsonText { param($Value, [int]$Depth = 30)
    return (ConvertTo-Json -InputObject $Value -Depth $Depth -Compress)
}

function ConvertTo-NormalizedBaseUrl { param([string]$BaseUrl)
    $text = [regex]::Replace($BaseUrl.Trim().TrimEnd('/'), '(?i)/(chat/completions|models)$', '').TrimEnd('/')
    if ($text -notmatch '(?i)/v\d+[a-z0-9.]*$') { $text += '/v1' }
    return $text
}

function Resolve-AgentPath { param([string]$Path, [string]$BaseDirectory)
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    $text = [Environment]::ExpandEnvironmentVariables($Path.Trim().Trim('"')).Trim()
    if ($text.Length -eq 0) { return '' }
    if (-not [IO.Path]::IsPathRooted($text)) { $text = [IO.Path]::Combine($BaseDirectory, $text) }
    return [IO.Path]::GetFullPath($text)
}

function Read-File-Tool { param($Arguments, [hashtable]$Config)
    $rawPath = [string]$Arguments['path']
    if ([string]::IsNullOrWhiteSpace($rawPath)) { return [ordered]@{ ok = $false; error = '缺少必填参数: path' } }
    $path = Resolve-AgentPath $rawPath ([string]$Config['workingDirectory'])
    if ([IO.Directory]::Exists($path)) { return [ordered]@{ ok = $false; path = $path; error = '目标是目录，不是文件' } }
    if (-not [IO.File]::Exists($path)) { return [ordered]@{ ok = $false; path = $path; error = '文件不存在' } }
    $fileInfo = [IO.FileInfo]::new($path); $sizeBytes = [int64]$fileInfo.Length; $modifiedTime = $fileInfo.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
    if ($sizeBytes -ge 524288) { return [ordered]@{ ok = $false; path = $path; size_bytes = $sizeBytes; error = "文件过大（$sizeBytes 字节），仅支持读取小于 512KB 的文件" } }
    try { $text = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) } catch { return [ordered]@{ ok = $false; path = $path; error = '文件读取失败' } }
    if ($text.IndexOf([char]0, 0, [Math]::Min($text.Length, 8192)) -ge 0) { return [ordered]@{ ok = $false; path = $path; size_bytes = $sizeBytes; modified_time = $modifiedTime; is_binary = $true; error = '目标是二进制文件，不支持按文本读取' } }
    return [ordered]@{ ok = $true; path = $path; size_bytes = $sizeBytes; modified_time = $modifiedTime; content = $text.Replace("`r`n", "`n").Replace("`r", "`n") }
}

function Write-File-Tool { param($Arguments, [hashtable]$Config)
    $rawPath = [string]$Arguments['path']
    if ([string]::IsNullOrWhiteSpace($rawPath)) { return [ordered]@{ ok = $false; error = '缺少必填参数: path' } }
    if (-not $Arguments.ContainsKey('content') -or $null -eq $Arguments['content']) { return [ordered]@{ ok = $false; error = '缺少必填参数: content' } }
    $contentText = ([string]$Arguments['content']).Replace("`r`n", "`n").Replace("`r", "`n")
    $path = Resolve-AgentPath $rawPath ([string]$Config['workingDirectory'])
    if ([IO.Directory]::Exists($path)) { return [ordered]@{ ok = $false; path = $path; error = '目标是目录，不能写入文件' } }
    $existed = [IO.File]::Exists($path); $backupPath = $null
    if ($existed) {
        try {
            $backupDir = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'my-llm-agent-backups')
            [void][IO.Directory]::CreateDirectory($backupDir)
            $backupPath = [IO.Path]::Combine($backupDir, [DateTime]::Now.ToString('yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0, 8) + [IO.Path]::GetExtension($path))
            [IO.File]::Copy($path, $backupPath, $false)
        } catch { return [ordered]@{ ok = $false; path = $path; error = '备份失败，未写入文件' } }
    }
    try {
        $parentDir = [IO.Path]::GetDirectoryName($path)
        if ($parentDir) { [void][IO.Directory]::CreateDirectory($parentDir) }
        [IO.File]::WriteAllText($path, $contentText, [Text.UTF8Encoding]::new($false))
    } catch { return [ordered]@{ ok = $false; path = $path; error = '文件写入失败: ' + $_.Exception.Message } }
    $writtenInfo = [IO.FileInfo]::new($path)
    return [ordered]@{ ok = $true; path = $path; created = (-not $existed); backup = $backupPath; size_bytes = [int64]$writtenInfo.Length; modified_time = $writtenInfo.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'); total_lines = $(if ($contentText.Length -eq 0) { 0 } else { @($contentText.Split("`n")).Count }) }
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
    if ([string]::IsNullOrWhiteSpace($rawPath)) { return [ordered]@{ ok = $false; error = '缺少必填参数: path' } }
    $workDir = [string]$Config['workingDirectory']
    $resolvedPath = Resolve-AgentPath $rawPath $workDir
    if (-not [IO.File]::Exists($resolvedPath) -and $rawPath -notmatch '[\\/]') {
        $foundCommand = Get-Command $rawPath.Trim() -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $foundCommand) { $resolvedPath = [string]$foundCommand.Source }
    }
    if (-not [IO.File]::Exists($resolvedPath)) { return [ordered]@{ ok = $false; path = $resolvedPath; error = "文件不存在: $resolvedPath" } }
    $extension = [IO.Path]::GetExtension($resolvedPath).ToLowerInvariant()
    if (@('.exe', '.bat', '.cmd', '.py') -notcontains $extension) { return [ordered]@{ ok = $false; path = $resolvedPath; error = "不支持的文件类型: $extension（仅支持 .exe / .bat / .cmd / .py）" } }
    $timeout = 60; $rawTimeout = $Arguments['timeout']; $parsedTimeout = 0
    if ($null -ne $rawTimeout -and -not [string]::IsNullOrWhiteSpace([string]$rawTimeout)) {
        if (-not [int]::TryParse(([string]$rawTimeout).Trim(), [ref]$parsedTimeout) -or $parsedTimeout -lt 1 -or $parsedTimeout -gt 3600) { return [ordered]@{ ok = $false; path = $resolvedPath; error = 'timeout 必须是 1-3600 的整数' } }
        $timeout = $parsedTimeout
    }
    $argumentText = if ($null -ne $Arguments['arguments']) { [string]$Arguments['arguments'] } else { '' }
    $argumentSuffix = if ($argumentText) { ' ' + $argumentText } else { '' }
    if ([string]::IsNullOrWhiteSpace($workDir) -or -not [IO.Directory]::Exists($workDir)) { $workDir = [IO.Path]::GetDirectoryName($resolvedPath) }
    $startInfo = [Diagnostics.ProcessStartInfo]::new()
    $startInfo.UseShellExecute = $false; $startInfo.CreateNoWindow = $true; $startInfo.WorkingDirectory = $workDir; $startInfo.RedirectStandardInput = $true; $startInfo.RedirectStandardOutput = $true; $startInfo.RedirectStandardError = $true
    if ($extension -eq '.exe') { $startInfo.FileName = $resolvedPath; $startInfo.Arguments = $argumentText }
    elseif ($extension -eq '.py') {
        $pythonCommand = Get-Command python.exe -ErrorAction SilentlyContinue | Select-Object -First 1
        $pythonExe = if ($null -ne $pythonCommand) { [string]$pythonCommand.Source } else { 'python.exe' }
        $startInfo.FileName = $pythonExe; $startInfo.Arguments = '-X utf8 "' + $resolvedPath + '"' + $argumentSuffix
        $startInfo.EnvironmentVariables['PYTHONUTF8'] = '1'; $startInfo.EnvironmentVariables['PYTHONIOENCODING'] = 'utf-8'
    } else {
        $comspecText = if ([string]::IsNullOrWhiteSpace($env:ComSpec)) { [IO.Path]::Combine([Environment]::SystemDirectory, 'cmd.exe') } else { $env:ComSpec }
        $startInfo.FileName = $comspecText; $startInfo.Arguments = '/d /s /c "chcp 65001>nul & call "' + $resolvedPath + '"' + $argumentSuffix + '"'
    }
    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    $stdoutBuffer = [BoundedByteBuffer]::new(40000); $stderrBuffer = [BoundedByteBuffer]::new(40000)
    $process = [Diagnostics.Process]::new(); $process.StartInfo = $startInfo
    try {
        try { $started = $process.Start() } catch { return [ordered]@{ ok = $false; path = $resolvedPath; arguments = $argumentText; error = ('启动进程失败: ' + $_.Exception.Message) } }
        if (-not $started) { return [ordered]@{ ok = $false; path = $resolvedPath; arguments = $argumentText; error = '启动进程失败' } }
        try { $process.StandardInput.Close() } catch { }
        $stdoutTask = $process.StandardOutput.BaseStream.CopyToAsync($stdoutBuffer)
        $stderrTask = $process.StandardError.BaseStream.CopyToAsync($stderrBuffer)
        $timedOut = $false; $deadline = [DateTime]::UtcNow.AddSeconds($timeout)
        while (-not $process.WaitForExit(250)) {
            if ([DateTime]::UtcNow -ge $deadline) { $timedOut = $true; break }
            Write-AgentPing $Config
        }
        if ($timedOut) { Stop-AgentProcessTree $process; [void]$process.WaitForExit(3000) }
        [void]$stdoutTask.Wait(3000); [void]$stderrTask.Wait(3000)
        $exitCode = if ($timedOut) { -1 } else { $process.ExitCode }
        $stopwatch.Stop()
        $stdoutText = [Text.Encoding]::UTF8.GetString($stdoutBuffer.ToArray()); if ($stdoutText.Length -gt 8000) { $stdoutText = $stdoutText.Substring(0, 8000) }
        $stderrText = [Text.Encoding]::UTF8.GetString($stderrBuffer.ToArray()); if ($stderrText.Length -gt 8000) { $stderrText = $stderrText.Substring(0, 8000) }
        $result = [ordered]@{ ok = ((-not $timedOut) -and $exitCode -eq 0); path = $resolvedPath; arguments = $argumentText; exit_code = $exitCode; timed_out = $timedOut; stdout = $stdoutText; stderr = $stderrText; duration_ms = [int64]$stopwatch.ElapsedMilliseconds; working_directory = $workDir }
        if ($timedOut) { $result['error'] = "执行超时（$timeout 秒），进程已终止" }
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
    $result = @{ statusCode = 0; content = ''; error = '网络请求失败: ' + $WebException.Message }
    if ($WebException.Status -eq [Net.WebExceptionStatus]::Timeout) { $result.error = '请求超时' }
    if ($null -eq $WebException.Response) { return $result }
    try {
        $errorResponse = $WebException.Response
        $result.statusCode = [int]$errorResponse.StatusCode
        $reader = [IO.StreamReader]::new($errorResponse.GetResponseStream(), [Text.Encoding]::UTF8, $true)
        try { $result.content = $reader.ReadToEnd() } finally { $reader.Dispose(); $errorResponse.Dispose() }
        $message = ''
        try {
            $errorJson = $result.content | ConvertFrom-Json
            if ($null -ne $errorJson.error) { $message = Get-AgentErrorText $errorJson.error '' }
            elseif ($errorJson.message) { $message = [string]$errorJson.message }
        } catch { }
        if (-not $message) { $message = $WebException.Message }
        $result.error = "HTTP $($result.statusCode): $message"
    } catch { }
    return $result
}

function Write-AgentSseRaw { param([hashtable]$Config, [string]$Text)
    $sse = $Config['sse']
    if ($null -eq $sse) { return }
    try {
        if (-not [bool]$sse['sseStarted']) {
            $response = $Config['context'].Response
            $response.StatusCode = 200; $response.ContentType = 'text/event-stream; charset=utf-8'; $response.SendChunked = $true
            $response.Headers['Cache-Control'] = 'no-store'; $sse['sseStarted'] = $true
        }
        $outputStream = $Config['context'].Response.OutputStream
        $textBytes = [Text.Encoding]::UTF8.GetBytes($Text)
        $outputStream.Write($textBytes, 0, $textBytes.Length); $outputStream.Flush()
        $sse['lastWrite'] = [DateTime]::UtcNow
    } catch { $Config['aborted'] = $true; throw }
}

function Write-AgentSseEvent { param([hashtable]$Config, $Data)
    Write-AgentSseRaw $Config ("data: " + (ConvertTo-JsonText $Data 30) + "`n`n")
}

function Write-AgentSseChunk { param([hashtable]$Config, $Delta, $FinishReason = $null, $Trace = $null, $Usage = $null)
    $sse = $Config['sse']
    $choices = @()
    if ($null -ne $Delta) { $choices = @([ordered]@{ index = 0; delta = $Delta; finish_reason = $FinishReason }) }
    $chunk = [ordered]@{ id = [string]$sse['assistantId']; object = 'chat.completion.chunk'; created = [long]$sse['created']; model = [string]$sse['model']; choices = $choices }
    if ($null -ne $Trace) { $chunk['agent_trace'] = @($Trace) }
    if ($null -ne $Usage) { $chunk['usage'] = $Usage }
    Write-AgentSseEvent $Config $chunk
}

function Write-AgentPing { param([hashtable]$Config)
    $sse = $Config['sse']
    if ($null -eq $sse -or -not [bool]$sse['sseStarted']) { return }
    if ((([DateTime]::UtcNow) - [DateTime]$sse['lastWrite']).TotalMilliseconds -lt 1000) { return }
    Write-AgentSseRaw $Config ": ping`n`n"
}

function Write-AgentToolEvent { param([hashtable]$Config, [int]$Index, [int]$Round, [string]$Name, $Arguments, $Result)
    $payload = [ordered]@{ type = 'agent_tool'; index = $Index; round = $Round; name = $(if ($Name) { $Name } else { '未知工具' }); arguments = $Arguments }
    if ($null -ne $Result) { $payload['result'] = $Result }
    Write-AgentSseEvent $Config $payload
}

function Invoke-AgentModelRequest { param([object[]]$Messages, [hashtable]$Config)
    $modelName = [string]$Config['model']
    $result = [ordered]@{
        ok = $false; statusCode = 0; content = ''; reasoning = ''; tool_calls = @(); model = $modelName; responseBody = ''; error = ''
        usagePrompt = 0; usageCompletion = 0; usageTotal = 0; finishReason = ''; streamed = $false
    }
    $payload = [ordered]@{}
    foreach ($key in @($Config['extras'].Keys)) { $payload[$key] = $Config['extras'][$key] }
    $payload['model'] = $modelName; $payload['messages'] = @($Messages); $payload['tools'] = @(Get-AgentToolDefinitions); $payload['tool_choice'] = 'auto'; $payload['stream'] = $true
    $requestUrl = (ConvertTo-NormalizedBaseUrl ([string]$Config['baseUrl'])) + '/chat/completions'
    $bodyBytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-JsonText $payload 50))
    $response = $null
    $text = [Text.StringBuilder]::new(); $reasoning = [Text.StringBuilder]::new()
    try {
        $request = [Net.HttpWebRequest]::Create($requestUrl)
        $request.Method = 'POST'; $request.Accept = 'text/event-stream'; $request.UserAgent = 'MyLLMAgent/1.0'; $request.ContentType = 'application/json; charset=utf-8'; $request.ContentLength = $bodyBytes.Length
        $request.Timeout = [Threading.Timeout]::Infinite; $request.ReadWriteTimeout = [Threading.Timeout]::Infinite; $request.ServicePoint.Expect100Continue = $false
        if ($request.RequestUri.IsLoopback) { $request.Proxy = $null }
        $apiKey = [string]$Config['apiKey']
        if ($apiKey) { $request.Headers.Add('Authorization', 'Bearer ' + $apiKey.Trim()) }
        $requestStream = $request.GetRequestStream()
        try { $requestStream.Write($bodyBytes, 0, $bodyBytes.Length) } finally { $requestStream.Dispose() }
        $response = $request.GetResponse()
        $result.statusCode = [int]$response.StatusCode
        $reader = [IO.StreamReader]::new($response.GetResponseStream(), [Text.Encoding]::UTF8, $true)
        try {
            $toolEntries = @{}; $sawData = $false; $sawDone = $false; $suppressDeltas = $false
            while ($null -ne ($line = $reader.ReadLine())) {
                $trimmedLine = $line.Trim()
                if (-not $trimmedLine.StartsWith('data:')) { continue }
                $dataText = $trimmedLine.Substring(5).Trim()
                if (-not $dataText) { continue }
                $sawData = $true
                if ($dataText -eq '[DONE]') { $sawDone = $true; break }
                $chunk = $null
                try { $chunk = $dataText | ConvertFrom-Json } catch { }
                if ($null -eq $chunk) { $result.error = '模型请求失败: 模型返回内容解析失败'; return $result }
                if ($null -ne $chunk.error) { $result.error = '模型请求失败: ' + (Get-AgentErrorText $chunk.error '流式响应返回错误'); return $result }
                if ($chunk.model) { $result.model = [string]$chunk.model }
                if ($null -ne $chunk.usage) { $result.usagePrompt = [int]$chunk.usage.prompt_tokens; $result.usageCompletion = [int]$chunk.usage.completion_tokens; $result.usageTotal = [int]$chunk.usage.total_tokens }
                $choice = @($chunk.choices)[0]
                if ($null -eq $choice) { continue }
                if ($choice.finish_reason) { $result.finishReason = [string]$choice.finish_reason }
                $delta = $choice.delta
                if ($null -eq $delta) { continue }
                $deltaReasoning = [string]$delta.reasoning_content
                if (-not $deltaReasoning) { $deltaReasoning = [string]$delta.reasoning }
                $deltaContent = [string]$delta.content
                if ($deltaReasoning) { [void]$reasoning.Append($deltaReasoning) }
                if ($deltaContent) { [void]$text.Append($deltaContent) }
                $toolDeltas = @($delta.tool_calls | Where-Object { $null -ne $_ })
                if ($toolDeltas.Count -gt 0) {
                    $suppressDeltas = $true
                    for ($toolPosition = 0; $toolPosition -lt $toolDeltas.Count; $toolPosition++) {
                        $toolDelta = $toolDeltas[$toolPosition]
                        $toolIndex = if ($null -ne $toolDelta.index) { [int]$toolDelta.index } else { $toolPosition }
                        if (-not $toolEntries.ContainsKey($toolIndex)) { $toolEntries[$toolIndex] = @{ id = ''; name = ''; arguments = '' } }
                        $entry = $toolEntries[$toolIndex]
                        if ($toolDelta.id) { $entry.id = [string]$toolDelta.id }
                        if ($null -ne $toolDelta.function) {
                            $entry.name += [string]$toolDelta.function.name
                            $argumentDelta = $toolDelta.function.arguments
                            if ($null -ne $argumentDelta) { $entry.arguments += $(if ($argumentDelta -is [string]) { $argumentDelta } else { ConvertTo-JsonText $argumentDelta 20 }) }
                        }
                    }
                }
                if (-not $suppressDeltas -and ($deltaReasoning -or $deltaContent)) {
                    $deltaOut = [ordered]@{}
                    if (-not [bool]$Config['sse']['roleSent']) { $deltaOut['role'] = 'assistant'; $Config['sse']['roleSent'] = $true }
                    if ($deltaReasoning) { $deltaOut['reasoning_content'] = $deltaReasoning }
                    if ($deltaContent) { $deltaOut['content'] = $deltaContent }
                    Write-AgentSseChunk $Config $deltaOut
                    $result.streamed = $true
                }
            }
            if (-not $sawData) { $result.error = '模型请求失败: 上游未返回流式数据'; return $result }
            if (-not $sawDone -and -not $result.finishReason) { $result.error = '模型请求失败: 上游流已中断'; return $result }
            $result.content = $text.ToString(); $result.reasoning = $reasoning.ToString()
            $toolCalls = [Collections.Generic.List[object]]::new()
            foreach ($toolKey in @($toolEntries.Keys | Sort-Object)) {
                $entry = $toolEntries[$toolKey]
                if ([string]::IsNullOrWhiteSpace([string]$entry.name)) { continue }
                $callId = [string]$entry.id
                if ([string]::IsNullOrWhiteSpace($callId)) { $callId = 'call_' + [Guid]::NewGuid().ToString('N').Substring(0, 10) }
                $toolCalls.Add([ordered]@{ id = $callId; type = 'function'; function = [ordered]@{ name = [string]$entry.name; arguments = [string]$entry.arguments } })
            }
            $result.tool_calls = @($toolCalls.ToArray())
            if ([int]$result.usageTotal -le 0) { $result.usageTotal = [int]$result.usagePrompt + [int]$result.usageCompletion }
            $result.ok = $true
            return $result
        } finally { $reader.Dispose() }
    } catch [Net.WebException] {
        if ([bool]$Config['aborted']) { throw }
        $httpError = Get-AgentHttpError $_.Exception
        $result.statusCode = [int]$httpError.statusCode; $result.responseBody = [string]$httpError.content; $result.error = '模型请求失败: ' + [string]$httpError.error
        return $result
    } catch {
        if ([bool]$Config['aborted']) { throw }
        $result.error = '模型请求失败: 网络请求失败: ' + $_.Exception.Message
        return $result
    } finally {
        if ($null -ne $response) { try { $response.Dispose() } catch { } }
    }
}

function Get-AgentToolDefinitions {
    $p = { param($Type, $Description) [ordered]@{ type = $Type; description = $Description } }
    $tool = { param($Name, $Description, $Properties, [string[]]$Required) [ordered]@{ type = 'function'; function = [ordered]@{ name = $Name; description = $Description; parameters = [ordered]@{ type = 'object'; properties = $Properties; required = @($Required) } } } }
    return @(
        & $tool 'read_file' '读取文本文件，返回文件内容、文件大小、修改时间。' ([ordered]@{ path = & $p 'string' '读取文件路径（相对工作目录，或绝对路径，文件必须小于 512KB）' }) @('path')
        & $tool 'write_file' '写入文本文件，文件不存在则创建，已存在则覆盖全部内容。' ([ordered]@{
            path = & $p 'string' '写入文件路径（相对工作目录，或绝对路径）'; content = & $p 'string' '要写入的文本内容（UTF-8 编码，\n 换行符）' }) @('path', 'content')
        & $tool 'run_command' '执行本地程序或脚本（仅支持 .exe / .bat / .cmd / .py），返回退出码、stdout、stderr、耗时和是否超时。' ([ordered]@{
            path = & $p 'string' '可执行文件或脚本路径（绝对路径、相对工作目录，或 PATH 中的命令名）'; arguments = & $p 'string' '传给程序或脚本的参数字符串，默认空'
            timeout = [ordered]@{ type = 'integer'; description = '执行超时时间（单位秒，范围 1-3600，默认 60 秒）'; minimum = 1; maximum = 3600 } }) @('path')
        & $tool 'ask_user' '向用户提问并等待回答，用户可以从提供的选项列表中选择。' ([ordered]@{
            question = & $p 'string' '要向用户提出的问题'; options = [ordered]@{ type = 'array'; items = [ordered]@{ type = 'string' }; description = '提供的选项列表（文本数组，用户可以手动输入或不选）' } }) @('question')
    )
}

function Get-AgentSystemPrompt { param([hashtable]$Config)
    return @"
你是一个 LLM Agent 智能助手，可以调用 LLM 工具完成任务。
可用工具：read_file（读取文件）、write_file（写入文件）、run_command（执行文件）、ask_user（询问用户）。
为了完成复杂的任务：可以组合使用这些工具，可以尝试使用系统内的各种命令、软件、组件等，可以尝试编写 batch、powershell、python 脚本等，可以尝试访问互联网获取需要的数据或软件等。
需要用户确认方案或补充信息时，使用 ask_user 提问，不要替用户做重要的选择。
最终回答时，使用和用户提问相同的语言。

当前日期：$([DateTime]::Now.ToString('yyyy-MM-dd'))
操作系统：$([Environment]::OSVersion.VersionString)
工作目录：$([string]$Config['workingDirectory'])
临时文件夹：$([IO.Path]::GetTempPath())
控制台编码：chcp $([Console]::OutputEncoding.CodePage)

按 LLM Agent 的设计，目前每轮对话，只保留用户消息和最终 assistant 正文（含 reasoning_content）
在每次返回正文回复时，可以简单总结一下之前调用过哪些工具，拿到过什么结果

需要注意，后续的所有操作，都必须严格按照以下规范执行，除非得到用户的额外确认和明确同意：
1. 只允许在当前工程所在文件夹和系统临时文件夹内新增、修改、删除文件，禁止直接访问其它文件夹的文件
2. 禁止执行关机、重启操作，禁止关停重要的应用程序或系统服务
3. 禁止修改当前工程的代码记录。例如禁止执行 Git Commit、Revert 等命令
"@
}

function Invoke-AskUserTool { param($Arguments, [hashtable]$Config, $AskStore = $null)
    $question = [string]$Arguments['question']
    if ([string]::IsNullOrWhiteSpace($question)) { return [ordered]@{ ok = $false; error = '缺少必填参数: question' } }
    $options = @()
    if ($null -ne $Arguments['options']) {
        if ($Arguments['options'] -is [string]) { return [ordered]@{ ok = $false; error = 'options 必须是字符串数组' } }
        foreach ($optionItem in @($Arguments['options'])) {
            if ($optionItem -isnot [string]) { return [ordered]@{ ok = $false; error = 'options 必须是字符串数组' } }
            if ($optionItem.Trim().Length -gt 0) { $options += $optionItem.Trim() }
        }
    }
    if ($null -eq $AskStore) { return [ordered]@{ ok = $false; error = '提问保存失败' } }
    $timeoutSeconds = 300; $createdAt = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $askId = [Guid]::NewGuid().ToString('N') + [Guid]::NewGuid().ToString('N')
    $answerSlot = [hashtable]::Synchronized(@{ answered = $false; cancelled = $false; answer = ''; createdAt = $createdAt; timeoutSeconds = $timeoutSeconds })
    try { $AskStore[$askId] = $answerSlot } catch { return [ordered]@{ ok = $false; error = '提问保存失败' } }
    try {
        Write-AgentSseEvent $Config ([ordered]@{ type = 'agent_ask_user'; id = $askId; question = $question.Trim(); options = @($options); expires_at = [long]($createdAt + $timeoutSeconds); timeout_seconds = $timeoutSeconds })
        $deadline = [DateTime]::UtcNow.AddSeconds($timeoutSeconds)
        while ([DateTime]::UtcNow -lt $deadline) {
            if ([bool]$answerSlot['answered']) { return [ordered]@{ ok = $true; answer = [string]$answerSlot['answer'] } }
            if ([bool]$answerSlot['cancelled']) { return [ordered]@{ ok = $false; cancelled = $true; error = '用户已取消回答' } }
            Write-AgentPing $Config
            Start-Sleep -Milliseconds 100
        }
        return [ordered]@{ ok = $false; cancelled = $true; error = '等待用户回答超时' }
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
            default { return [ordered]@{ ok = $false; error = "未知工具: $Name" } }
        }
    } catch {
        if ([bool]$Config['aborted']) { throw }
        return [ordered]@{ ok = $false; error = "工具 $Name 执行异常: $($_.Exception.Message)" }
    }
}

function Invoke-AgentTurn { param([object[]]$History, [hashtable]$Config, $AskStore = $null)
    $messages = [Collections.Generic.List[object]]::new()
    foreach ($historyItem in @($History)) { if ($null -ne $historyItem) { $messages.Add($historyItem) } }
    $lastModelName = [string]$Config['model']; $toolCallTrace = @()
    $usagePrompt = 0; $usageCompletion = 0; $usageTotal = 0; $round = 0; $toolIndex = 0
    while ($true) {
        $round++
        $requestMessages = @([ordered]@{ role = 'system'; content = (Get-AgentSystemPrompt -Config $Config) }) + @($messages.ToArray())
        $modelResponse = Invoke-AgentModelRequest -Messages $requestMessages -Config $Config
        $usagePrompt += [int]$modelResponse.usagePrompt; $usageCompletion += [int]$modelResponse.usageCompletion; $usageTotal += [int]$modelResponse.usageTotal
        if (-not [string]::IsNullOrWhiteSpace([string]$modelResponse.model)) { $lastModelName = [string]$modelResponse.model }
        if (-not [bool]$modelResponse.ok) {
            $errorStatus = [int]$modelResponse.statusCode
            if ($errorStatus -lt 400) { $errorStatus = 502 }
            return @{
                ok = $false; output = ''; error = [string]$modelResponse.error; model = $lastModelName; trace = @($toolCallTrace)
                errorBody = [string]$modelResponse.responseBody; errorStatus = $errorStatus; usagePrompt = $usagePrompt; usageCompletion = $usageCompletion
                usageTotal = $usageTotal; reasoning = [string]$modelResponse.reasoning; finishReason = ''; streamed = $false
            }
        }
        $modelReasoning = [string]$modelResponse.reasoning; $assistantText = [string]$modelResponse.content; $toolCalls = @($modelResponse.tool_calls)
        if ($toolCalls.Count -eq 0) {
            $finishReason = [string]$modelResponse.finishReason
            if ([string]::IsNullOrWhiteSpace($finishReason)) { $finishReason = 'stop' }
            return @{
                ok = $true; output = $assistantText; error = ''; model = $lastModelName; trace = @($toolCallTrace)
                usagePrompt = $usagePrompt; usageCompletion = $usageCompletion; usageTotal = $usageTotal; reasoning = $modelReasoning
                finishReason = $finishReason; streamed = [bool]$modelResponse.streamed
            }
        }
        foreach ($toolCall in $toolCalls) {
            if ([string]::IsNullOrWhiteSpace([string]$toolCall['id'])) { $toolCall['id'] = 'call_' + [Guid]::NewGuid().ToString('N').Substring(0, 12) }
        }
        $assistantMessage = [ordered]@{ role = 'assistant'; content = $assistantText; tool_calls = $toolCalls }
        if ($modelReasoning) { $assistantMessage['reasoning_content'] = $modelReasoning }
        $messages.Add($assistantMessage)
        foreach ($toolCall in $toolCalls) {
            $toolCallId = [string]$toolCall['id']; $toolName = [string]$toolCall['function']['name']; $toolArgumentsText = [string]$toolCall['function']['arguments']
            $currentIndex = $toolIndex; $toolIndex++
            $argumentsTable = @{}; $displayArguments = $toolArgumentsText; $argumentsValid = $false
            if (-not [string]::IsNullOrWhiteSpace($toolArgumentsText)) {
                try {
                    $parsedArguments = $toolArgumentsText | ConvertFrom-Json
                    if ($parsedArguments -is [Management.Automation.PSCustomObject]) {
                        foreach ($argumentProperty in $parsedArguments.PSObject.Properties) { $argumentsTable[$argumentProperty.Name] = $argumentProperty.Value }
                        $displayArguments = $argumentsTable; $argumentsValid = $true
                    }
                } catch { }
            }
            Write-AgentToolEvent $Config $currentIndex $round $toolName $displayArguments $null
            $toolResult = if ($argumentsValid) { Invoke-AgentTool $toolName $argumentsTable $Config $AskStore } else { [ordered]@{ ok = $false; error = '工具参数不是合法的 JSON 对象' } }
            try { $toolResultText = ConvertTo-JsonText $toolResult } catch { $toolResultText = '{"ok":false,"error":"工具结果序列化失败"}' }
            $messages.Add([ordered]@{ role = 'tool'; tool_call_id = $toolCallId; content = $toolResultText })
            $toolCallTrace += [ordered]@{ round = $round; name = $toolName; arguments = $displayArguments; result = $toolResult }
            Write-AgentToolEvent $Config $currentIndex $round $toolName $displayArguments $toolResult
        }
    }
}

function Get-AgentModelsJsonOptions { param([string]$JsonPath)
    if (-not [IO.File]::Exists($JsonPath)) { return @{ ok = $false; options = @(); error = 'config unavailable' } }
    try {
        $modelsJson = [IO.File]::ReadAllText($JsonPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        $options = @()
        foreach ($modelItem in @($modelsJson.models)) {
            if ($null -eq $modelItem -or ($modelItem.supportsToolCall -is [bool] -and -not $modelItem.supportsToolCall)) { continue }
            $modelId = ([string]$modelItem.id).Trim(); $rawUrl = [string]$modelItem.url
            if (-not $modelId -or -not $rawUrl) { continue }
            $baseUrlText = ConvertTo-NormalizedBaseUrl $rawUrl; $parsedUri = $null
            if (-not [Uri]::TryCreate($baseUrlText, [UriKind]::Absolute, [ref]$parsedUri) -or ($parsedUri.Scheme -ne 'http' -and $parsedUri.Scheme -ne 'https')) { continue }
            $nameText = [string]$modelItem.name; if (-not $nameText) { $nameText = [string]$modelItem.vendor }
            $options += @{ id = $modelId; name = $nameText; vendor = [string]$modelItem.vendor; baseUrl = $baseUrlText; apiKey = [string]$modelItem.apiKey; desc = [string]$modelItem.desc }
        }
        if ($options.Count -eq 0) { return @{ ok = $false; options = @(); error = 'config invalid' } }
        return @{ ok = $true; options = $options }
    } catch { return @{ ok = $false; options = @(); error = 'config invalid' } }
}

function Get-AgentModelEntry { param([hashtable]$State, [string]$ModelId)
    $optionsResult = Get-AgentModelsJsonOptions ([string]$State['modelsJsonPath'])
    if (-not [bool]$optionsResult.ok) { return @{ ok = $false; status = 500; error = [string]$optionsResult.error } }
    $pool = @($optionsResult.options | Where-Object { [string]$_.id -eq $ModelId })
    if ($pool.Count -eq 0) { return @{ ok = $false; status = 404; error = 'model not found' } }
    return @{ ok = $true; status = 200; entry = (Get-Random -InputObject $pool) }
}

function Read-AgentHttpBody { param($Context)
    $reader = [IO.StreamReader]::new($Context.Request.InputStream, [Text.Encoding]::UTF8)
    try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
}

function Send-AgentHttpBytes { param($Context, [int]$StatusCode, [string]$ContentType, [byte[]]$Bytes)
    $response = $Context.Response
    $response.StatusCode = $StatusCode; $response.ContentType = $ContentType; $response.ContentLength64 = $Bytes.Length
    $response.Headers['Cache-Control'] = 'no-store'
    if ($Bytes.Length -gt 0) { $response.OutputStream.Write($Bytes, 0, $Bytes.Length) }
    $response.OutputStream.Flush(); $response.Close()
}

function Send-AgentHttpJson { param($Context, [int]$StatusCode, $Data)
    Send-AgentHttpBytes $Context $StatusCode 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes((ConvertTo-JsonText $Data 30)))
}

function Send-AgentHttpError { param($Context, [int]$StatusCode, [string]$Message)
    Send-AgentHttpJson $Context $StatusCode ([ordered]@{ error = [ordered]@{ message = $Message; type = $Message; code = $Message; param = $Message } })
}

function Send-AgentStaticFile { param($Context, [string]$FilePath, [string]$ContentType)
    if ([string]::IsNullOrEmpty($FilePath) -or -not [IO.File]::Exists($FilePath)) { Send-AgentHttpError $Context 404 'not found'; return }
    try { $fileBytes = [IO.File]::ReadAllBytes($FilePath) } catch { Send-AgentHttpError $Context 500 'read file failed'; return }
    Send-AgentHttpBytes $Context 200 $ContentType $fileBytes
}

function Invoke-AgentServerModels { param($Context, [hashtable]$State)
    $optionsResult = Get-AgentModelsJsonOptions ([string]$State['modelsJsonPath'])
    if (-not [bool]$optionsResult.ok) { Send-AgentHttpError $Context 500 ([string]$optionsResult.error); return }
    $defaultId = [string]$State['defaultModel']; $data = [Collections.Generic.List[object]]::new(); $seen = @{}
    foreach ($option in @($optionsResult.options)) {
        $id = [string]$option.id
        if ([string]::IsNullOrWhiteSpace($id) -or $seen.ContainsKey($id)) { continue }
        $seen[$id] = $true
        $entry = [ordered]@{ id = $id; object = 'model'; created = 0; owned_by = [string]$option.name }
        if ($defaultId -and $id -eq $defaultId) { $data.Insert(0, $entry) } else { [void]$data.Add($entry) }
    }
    Send-AgentHttpJson $Context 200 ([ordered]@{ object = 'list'; data = @($data.ToArray()) })
}

function Invoke-AgentServerModelInfo { param($Context, [hashtable]$State, [string]$ModelId)
    $modelResult = Get-AgentModelEntry $State $ModelId
    if (-not [bool]$modelResult['ok']) { Send-AgentHttpError $Context ([int]$modelResult['status']) ([string]$modelResult['error']); return }
    $entry = $modelResult['entry']
    Send-AgentHttpJson $Context 200 ([ordered]@{
        id = [string]$entry.id; object = 'model'; created = 0; owned_by = [string]$entry.name
        name = [string]$entry.name; vendor = [string]$entry.vendor; desc = [string]$entry.desc
    })
}

function Add-AgentLogRecord { param([hashtable]$State, $Request, [int]$StatusCode, $Response)
    try {
        $logRecords = $State['logRecords']
        [void]$logRecords.Add([ordered]@{ timestamp = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss'); request = $Request; code = $StatusCode; response = $Response })
        if ($logRecords.Count -gt 100) { $logRecords.RemoveRange(0, $logRecords.Count - 100) }
    } catch { }
}

function Send-AgentChatError { param($Context, [hashtable]$State, $Request, [int]$StatusCode, [string]$Message)
    Add-AgentLogRecord $State $Request $StatusCode $Message
    Send-AgentHttpError $Context $StatusCode $Message
}

function Invoke-AgentServerAskAnswer { param($Context, [hashtable]$State)
    $request = $null
    try { $request = (Read-AgentHttpBody $Context) | ConvertFrom-Json } catch { }
    if ($null -eq $request -or $request -isnot [Management.Automation.PSCustomObject]) { Send-AgentHttpError $Context 400 'request invalid'; return }
    $askId = [string]$request.id
    $action = if ([string]$request.action -eq 'cancel') { 'cancel' } else { 'answer' }
    $answerText = if ($null -eq $request.answer) { '' } else { ([string]$request.answer).Trim() }
    if ($askId -notmatch '^[a-f0-9]{64}$') { Send-AgentHttpError $Context 400 'id invalid'; return }
    $asks = $State['asks']
    if ($null -eq $asks -or -not $asks.ContainsKey($askId) -or $asks[$askId] -isnot [hashtable]) { Send-AgentHttpError $Context 404 'ask not found'; return }
    $slot = $asks[$askId]
    if ([bool]$slot['answered']) { Send-AgentHttpError $Context 409 'ask already answered'; return }
    if ([bool]$slot['cancelled']) { Send-AgentHttpError $Context 409 'ask already cancelled'; return }
    if ($action -eq 'cancel') { $slot['cancelled'] = $true; Send-AgentHttpJson $Context 200 ([ordered]@{ ok = $true; id = $askId; cancelled = $true }); return }
    if (([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$slot['createdAt']) -gt [int]$slot['timeoutSeconds']) { Send-AgentHttpError $Context 410 '已超时'; return }
    try { $slot['answer'] = $answerText; $slot['answered'] = $true } catch { Send-AgentHttpError $Context 500 'ask save failed'; return }
    Send-AgentHttpJson $Context 200 ([ordered]@{ ok = $true; id = $askId })
}

function Invoke-AgentServerChat { param($Context, [hashtable]$State)
    $rawBody = Read-AgentHttpBody $Context
    $request = $null
    try { $request = $rawBody | ConvertFrom-Json } catch { }
    if ($null -eq $request -or $request -isnot [Management.Automation.PSCustomObject]) { Send-AgentChatError $Context $State $rawBody 400 'request invalid'; return }
    $history = [Collections.Generic.List[object]]::new()
    foreach ($messageItem in @($request.messages)) {
        if ($null -eq $messageItem -or [string]::IsNullOrWhiteSpace([string]$messageItem.role)) { continue }
        $historyItem = [ordered]@{ role = [string]$messageItem.role }
        foreach ($property in $messageItem.PSObject.Properties) { if ($property.Name -ne 'role') { $historyItem[$property.Name] = $property.Value } }
        $history.Add($historyItem)
    }
    if ($history.Count -eq 0) { Send-AgentChatError $Context $State $request 400 'messages invalid'; return }
    $requestModelId = [string]$request.model
    if ([string]::IsNullOrWhiteSpace($requestModelId)) { Send-AgentChatError $Context $State $request 400 'model required'; return }
    $modelResult = Get-AgentModelEntry $State $requestModelId
    if (-not [bool]$modelResult.ok) { Send-AgentChatError $Context $State $request ([int]$modelResult.status) ([string]$modelResult.error); return }
    $modelEntry = $modelResult.entry
    $extras = @{}
    foreach ($property in $request.PSObject.Properties) { if ($property.Name -notin @('model', 'messages', 'stream', 'stream_options', 'tools', 'tool_choice')) { $extras[$property.Name] = $property.Value } }
    $completionId = 'chatcmpl-' + [Guid]::NewGuid().ToString('N').Substring(0, 20)
    $createdAt = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $sse = @{ sseStarted = $false; assistantId = $completionId; created = $createdAt; model = [string]$modelEntry.id; roleSent = $false; lastWrite = [DateTime]::UtcNow }
    $config = @{
        baseUrl = [string]$modelEntry.baseUrl; apiKey = [string]$modelEntry.apiKey; model = [string]$modelEntry.id
        workingDirectory = [string]$State['workingDirectory']; extras = $extras; context = $Context; sse = $sse; aborted = $false
    }
    try { $turnResult = Invoke-AgentTurn -History @($history.ToArray()) -Config $config -AskStore $State['asks'] }
    catch {
        if ([bool]$config['aborted']) { Add-AgentLogRecord $State $request 499 'client aborted'; try { $Context.Response.Close() } catch { }; return }
        $turnResult = @{ ok = $false; output = ''; error = ('Agent 执行异常: ' + $_.Exception.Message); model = [string]$config['model']; trace = @(); errorStatus = 500; errorBody = ''; usagePrompt = 0; usageCompletion = 0; usageTotal = 0; reasoning = ''; finishReason = '' }
    }
    $trace = @($turnResult['trace'])
    $resultModel = if ([string]::IsNullOrWhiteSpace([string]$turnResult['model'])) { [string]$config['model'] } else { [string]$turnResult['model'] }
    if (-not [bool]$turnResult['ok']) {
        $errorText = [string]$turnResult['error']; if ([string]::IsNullOrWhiteSpace($errorText)) { $errorText = '未知错误' }
        $errorStatus = [int]$turnResult['errorStatus']; if ($errorStatus -lt 400) { $errorStatus = 502 }
        $errorBody = [string]$turnResult['errorBody']; if ([string]::IsNullOrWhiteSpace($errorBody)) { $errorBody = $errorText }
        $errorIsJson = $errorBody.TrimStart().StartsWith('{')
        $logResponse = $errorBody
        if ($errorIsJson) { try { $logResponse = $errorBody | ConvertFrom-Json } catch { } }
        Add-AgentLogRecord $State $request $errorStatus $logResponse
        try {
            if ([bool]$sse['sseStarted']) { Write-AgentSseEvent $config ([ordered]@{ type = 'agent_error'; status = $errorStatus; body = $errorBody }); Write-AgentSseRaw $config "data: [DONE]`n`n"; $Context.Response.Close() }
            elseif ($errorIsJson) { Send-AgentHttpBytes $Context $errorStatus 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes($errorBody)) }
            else { Send-AgentHttpError $Context $errorStatus $errorText }
        } catch { try { $Context.Response.Close() } catch { } }
        return
    }
    $finalOutput = [string]$turnResult['output']; $finalReasoning = [string]$turnResult['reasoning']; $finishReason = [string]$turnResult['finishReason']
    if ([string]::IsNullOrWhiteSpace($finishReason)) { $finishReason = 'stop' }
    $usagePrompt = [int]$turnResult['usagePrompt']; $usageCompletion = [int]$turnResult['usageCompletion']; $usageTotal = [int]$turnResult['usageTotal']
    if ($usageTotal -le 0) { $usageTotal = $usagePrompt + $usageCompletion }
    $message = [ordered]@{ role = 'assistant'; content = $finalOutput }
    if ($finalReasoning) { $message['reasoning_content'] = $finalReasoning }
    $responseObject = [ordered]@{ id = $completionId; object = 'chat.completion'; created = $createdAt; model = $resultModel; choices = @([ordered]@{ index = 0; message = $message; finish_reason = $finishReason }) }
    if ($usageTotal -gt 0) { $responseObject['usage'] = [ordered]@{ prompt_tokens = $usagePrompt; completion_tokens = $usageCompletion; total_tokens = $usageTotal } }
    $responseObject['agent_trace'] = @($trace)
    Add-AgentLogRecord $State $request 200 $responseObject
    $sse['model'] = $resultModel
    try {
        if (-not [bool]$turnResult['streamed']) {
            $delta = [ordered]@{ role = 'assistant' }
            if ($finalOutput) { $delta['content'] = $finalOutput }
            if ($finalReasoning) { $delta['reasoning_content'] = $finalReasoning }
            Write-AgentSseChunk $config $delta; $sse['roleSent'] = $true
        }
        Write-AgentSseChunk $config @{} $finishReason $trace
        if ($usageTotal -gt 0) { Write-AgentSseChunk $config $null $null $null ([ordered]@{ prompt_tokens = $usagePrompt; completion_tokens = $usageCompletion; total_tokens = $usageTotal }) }
        Write-AgentSseRaw $config "data: [DONE]`n`n"
        $Context.Response.Close()
    } catch { try { $Context.Response.Close() } catch { } }
}

function Invoke-AgentServerRequest { param($Context, [hashtable]$State, [string]$WebRoot)
    try {
        $request = $Context.Request; $method = $request.HttpMethod; $path = $request.Url.AbsolutePath
        if ($method -eq 'GET') {
            if ($path -eq '/' -or $path -eq '/index.html') { Send-AgentStaticFile $Context ([IO.Path]::Combine($WebRoot, 'index.html')) 'text/html; charset=utf-8'; return }
            if ($path -eq '/api/index.html' -or $path -eq '/api/') { Send-AgentStaticFile $Context ([IO.Path]::Combine($WebRoot, 'api-doc.html')) 'text/html; charset=utf-8'; return }
            if ($path.StartsWith('/vendor/')) {
                $fileName = $path.Substring('/vendor/'.Length)
                if ($fileName.Length -eq 0 -or $fileName -match '[\\/]|\.\.') { Send-AgentHttpError $Context 404 'not found'; return }
                $contentType = if ($fileName.EndsWith('.js')) { 'application/javascript; charset=utf-8' } elseif ($fileName.EndsWith('.css')) { 'text/css; charset=utf-8' } else { 'application/octet-stream' }
                Send-AgentStaticFile $Context ([IO.Path]::Combine($WebRoot, 'vendor', $fileName)) $contentType; return
            }
            if ($path.StartsWith('/api/v1/models/')) {
                $modelId = $path.Substring('/api/v1/models/'.Length)
                try { $modelId = [Uri]::UnescapeDataString($modelId) } catch { }
                Invoke-AgentServerModelInfo $Context $State $modelId; return
            }
            if ($path -eq '/api/v1/log/view') { Send-AgentHttpJson $Context 200 @($State['logRecords'].ToArray()); return }
            if ($path -eq '/api/v1/log/clear') { $State['logRecords'].Clear(); Send-AgentHttpBytes $Context 200 'text/plain; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes('clear ok')); return }
            if ($path.StartsWith('/api/v1')) { Invoke-AgentServerModels $Context $State; return }
            Send-AgentHttpError $Context 404 'not found'; return
        }
        if ($method -eq 'POST') {
            if ($path -eq '/api/v1/chat/completions') { Invoke-AgentServerChat $Context $State; return }
            if ($path -eq '/api/v1/ask_user/answer') { Invoke-AgentServerAskAnswer $Context $State; return }
            Send-AgentHttpError $Context 404 'not found'; return
        }
        $Context.Response.AddHeader('Allow', 'GET, POST')
        Send-AgentHttpError $Context 405 'method not allowed'
    } catch { try { Send-AgentHttpError $Context 500 $_.Exception.Message } catch { try { $Context.Response.Abort() } catch { } } }
}

function Start-AgentServer { param([string]$ScriptPath, [string]$WebRoot, [hashtable]$State)
    $pool = [Management.Automation.Runspaces.RunspaceFactory]::CreateRunspacePool(1, 16, (New-AgentSessionState $ScriptPath), $Host)
    $pool.Open()
    $listener = $null
    for ($attempt = 0; $attempt -lt 5 -and $null -eq $listener; $attempt++) {
        $candidate = $null
        try {
            $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
            $probe.Start(); $port = [int]$probe.LocalEndpoint.Port; $probe.Stop()
            $candidate = [Net.HttpListener]::new(); $candidate.Prefixes.Add("http://127.0.0.1:$port/"); $candidate.Start()
            $listener = $candidate
        } catch {
            if ($null -ne $candidate) { try { $candidate.Close() } catch { } }
            if ($attempt -eq 4) { $pool.Dispose(); throw }
        }
    }
    $acceptLoopScript = @'
param($Listener, $Pool, $SharedState, $WebRoot)
$jobs = [System.Collections.ArrayList]::new()
while ($Listener.IsListening) {
    $context = $null
    try { $context = $Listener.GetContext() } catch { break }
    for ($jobIndex = $jobs.Count - 1; $jobIndex -ge 0; $jobIndex--) {
        $jobItem = $jobs[$jobIndex]; $jobDone = $false
        try { $jobDone = $jobItem['async'].IsCompleted } catch { $jobDone = $true }
        if (-not $jobDone) { continue }
        try { [void]$jobItem['ps'].EndInvoke($jobItem['async']) } catch { }
        try { $jobItem['ps'].Dispose() } catch { }
        $jobs.RemoveAt($jobIndex)
    }
    $requestPowerShell = $null
    try {
        $requestPowerShell = [System.Management.Automation.PowerShell]::Create()
        $requestPowerShell.RunspacePool = $Pool
        [void]$requestPowerShell.AddCommand('Invoke-AgentServerRequest').AddArgument($context).AddArgument($SharedState).AddArgument($WebRoot)
        $requestAsync = $requestPowerShell.BeginInvoke()
        [void]$jobs.Add(@{ ps = $requestPowerShell; async = $requestAsync })
    } catch {
        try { if ($null -ne $requestPowerShell) { $requestPowerShell.Dispose() } } catch { }
        try { $context.Response.StatusCode = 500; $context.Response.Close() } catch { }
    }
}
'@
    $runspace = [Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
    $runspace.ApartmentState = [Threading.ApartmentState]::MTA
    $runspace.Open()
    $serverPowerShell = [Management.Automation.PowerShell]::Create()
    $serverPowerShell.Runspace = $runspace
    [void]$serverPowerShell.AddScript($acceptLoopScript).AddArgument($listener).AddArgument($pool).AddArgument($State).AddArgument($WebRoot)
    [void]$serverPowerShell.BeginInvoke()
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
    foreach ($item in $script:agentTabs) {
        $active = ($item -eq $Tab)
        $item['Button'].BackColor = if ($active) { [Drawing.Color]::White } else { [Drawing.Color]::FromArgb(240, 242, 246) }
        $item['Button'].ForeColor = if ($active) { [Drawing.Color]::FromArgb(31, 35, 40) } else { [Drawing.Color]::FromArgb(89, 99, 110) }
        $item['Button'].Font = if ($active) { $script:agentTabFontBold } else { $script:agentTabFont }
        $item['View'].Visible = $active
    }
    $script:agentActiveTab = $Tab
}

function Resize-AgentTabs {
    if ($script:agentTabs.Count -eq 0) { return }
    $available = $script:agentTabStrip.ClientSize.Width - $script:agentAddButton.Width - 12 - ($script:agentTabs.Count * 4)
    $width = [Math]::Max(56, [Math]::Min(168, [int]($available / $script:agentTabs.Count)))
    foreach ($item in $script:agentTabs) { $item['Button'].Width = $width }
}

function Update-AgentTabButtons {
    $canClose = $script:agentTabs.Count -gt 1
    foreach ($item in $script:agentTabs) { $item['Button'].Text = if ($canClose) { $item['Title'] + '  ×' } else { $item['Title'] } }
}

function Close-AgentTab { param([hashtable]$Tab)
    if ($null -eq $Tab -or $script:agentTabs.Count -le 1) { return }
    $index = $script:agentTabs.IndexOf($Tab)
    if ($index -lt 0) { return }
    $wasActive = ($script:agentActiveTab -eq $Tab)
    $script:agentTabs.RemoveAt($index)
    $script:agentTabStrip.Controls.Remove($Tab['Button'])
    $script:agentContentPanel.Controls.Remove($Tab['View'])
    try { $Tab['View'].Dispose() } catch { }
    try { $Tab['Button'].Dispose() } catch { }
    Update-AgentTabButtons
    Resize-AgentTabs
    if ($wasActive) { Show-AgentTab $script:agentTabs[[Math]::Min($index, $script:agentTabs.Count - 1)] }
}

function Add-AgentTab {
    $script:agentTabCounter++
    $tabId = $script:agentTabCounter
    $preferredModel = if ($null -ne $script:agentActiveTab) { [string]$script:agentActiveTab['Model'] } else { '' }
    $pageUrl = $script:agentBaseUrl + '?tab=' + $tabId
    if ($preferredModel) { $pageUrl += '&model=' + [Uri]::EscapeDataString($preferredModel) }
    $button = [Windows.Forms.Button]::new()
    $button.Size = [Drawing.Size]::new(168, 26); $button.Margin = [Windows.Forms.Padding]::new(0, 0, 4, 0); $button.TabStop = $false
    $button.FlatStyle = [Windows.Forms.FlatStyle]::Flat; $button.FlatAppearance.BorderSize = 0; $button.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb(226, 230, 237)
    $button.TextAlign = [Drawing.ContentAlignment]::MiddleLeft; $button.AutoEllipsis = $true; $button.Cursor = [Windows.Forms.Cursors]::Hand
    $view = [Microsoft.Web.WebView2.WinForms.WebView2]::new()
    $view.Dock = [Windows.Forms.DockStyle]::Fill; $view.Visible = $false
    $view.CreationProperties = [Microsoft.Web.WebView2.WinForms.CoreWebView2CreationProperties]::new()
    $view.CreationProperties.UserDataFolder = $script:agentWebViewUserData

    $tab = @{ Id = $tabId; Title = "会话 $tabId"; Button = $button; View = $view; Model = $preferredModel; Url = $pageUrl }
    $button.Tag = $tab; $view.Tag = $tab
    $button.Add_MouseDown({
        param($sender, $e)
        if ($e.Button -ne [Windows.Forms.MouseButtons]::Left) { return }
        if ($e.X -ge ($sender.Width - 26)) { Close-AgentTab $sender.Tag } else { Show-AgentTab $sender.Tag }
    })
    $view.Add_CoreWebView2InitializationCompleted({
        param($sender, $e)
        if (-not $e.IsSuccess) {
            $message = if ($null -ne $e.InitializationException) { $e.InitializationException.Message } else { '未知错误' }
            Show-AgentFatalDialog $script:agentMainForm ('WebView2 初始化失败: ' + $message)
            return
        }
        try {
            $coreWebView = $sender.CoreWebView2
            $coreWebView.Settings.AreDevToolsEnabled = $false; $coreWebView.Settings.IsStatusBarEnabled = $false
            $coreWebView.Add_NewWindowRequested({ param($s, $eventArgs) $eventArgs.Handled = $true; try { Start-Process $eventArgs.Uri } catch { } })
            $coreWebView.Add_NavigationStarting({
                param($s, $eventArgs)
                if ($eventArgs.Uri -eq 'about:blank' -or $eventArgs.Uri.StartsWith($script:agentBaseUrl)) { return }
                $eventArgs.Cancel = $true
                try { Start-Process $eventArgs.Uri } catch { }
            })
            $coreWebView.Add_WebMessageReceived({
                param($s, $eventArgs)
                try {
                    $message = $eventArgs.WebMessageAsJson | ConvertFrom-Json
                    if ([string]$message.type -ne 'model' -or $eventArgs.Source -notmatch '[?&]tab=(\d+)') { return }
                    $messageTabId = [int]$Matches[1]
                    foreach ($item in $script:agentTabs) { if ($item['Id'] -eq $messageTabId) { $item['Model'] = [string]$message.value } }
                } catch { }
            })
            $sender.Source = [Uri]$sender.Tag['Url']
        } catch { Show-AgentFatalDialog $script:agentMainForm ('WebView2 初始化失败: ' + $_.Exception.Message) }
    })

    $script:agentTabs.Add($tab)
    $script:agentTabStrip.Controls.Add($button)
    $script:agentTabStrip.Controls.SetChildIndex($script:agentAddButton, $script:agentTabStrip.Controls.Count - 1)
    $script:agentContentPanel.Controls.Add($view)
    Show-AgentTab $tab
    Update-AgentTabButtons
    Resize-AgentTabs
    try { [void]$view.Handle; [void]$view.EnsureCoreWebView2Async($null) } catch { Show-AgentFatalDialog $script:agentMainForm ('WebView2 初始化失败: ' + $_.Exception.Message) }
}

try {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles()
    [Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)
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
$modelsJsonPath = if ([string]::IsNullOrWhiteSpace($ModelsJson)) { [IO.Path]::Combine([Environment]::GetFolderPath('UserProfile'), '.codebuddy', 'models.json') } else { $ModelsJson.Trim() }
$workingDirText = [Environment]::ExpandEnvironmentVariables($WorkingDirectory.Trim())
if ([string]::IsNullOrWhiteSpace($workingDirText)) { $workingDirText = $scriptDirectory }
elseif (-not [IO.Path]::IsPathRooted($workingDirText)) { $workingDirText = [IO.Path]::Combine($scriptDirectory, $workingDirText) }
$workingDirText = [IO.Path]::GetFullPath($workingDirText)
if (-not [IO.Directory]::Exists($workingDirText)) { $workingDirText = $scriptDirectory }
$webRoot = [IO.Path]::Combine($scriptDirectory, 'web')
$serverState = [hashtable]::Synchronized(@{
    modelsJsonPath = $modelsJsonPath; defaultModel = $Model.Trim(); workingDirectory = $workingDirText
    asks = [hashtable]::Synchronized(@{}); logRecords = [Collections.ArrayList]::Synchronized([Collections.ArrayList]::new())
})

$server = $null; $mainForm = $null
try { $server = Start-AgentServer -ScriptPath $PSCommandPath -WebRoot $webRoot -State $serverState } catch { Stop-MyLLMAgent $_ }

try {
    $webView2LibDir = [IO.Path]::Combine($scriptDirectory, 'lib', 'webview2')
    Add-Type -Path ([IO.Path]::Combine($webView2LibDir, 'Microsoft.Web.WebView2.Core.dll'))
    Add-Type -Path ([IO.Path]::Combine($webView2LibDir, 'Microsoft.Web.WebView2.WinForms.dll'))
    $env:PATH = [IO.Path]::Combine($webView2LibDir, $(if ([Environment]::Is64BitProcess) { 'x64' } else { 'x86' })) + ';' + $env:PATH

    $mainForm = [Windows.Forms.Form]::new()
    $mainForm.Text = 'MyLLMAgent'; $mainForm.Size = [Drawing.Size]::new(1180, 860); $mainForm.MinimumSize = [Drawing.Size]::new(900, 620)
    $mainForm.StartPosition = [Windows.Forms.FormStartPosition]::CenterScreen; $mainForm.BackColor = [Drawing.Color]::FromArgb(250, 250, 250)

    $script:agentMainForm = $mainForm
    $script:agentBaseUrl = [string]$server.BaseUrl
    $script:agentTabs = [Collections.Generic.List[object]]::new()
    $script:agentActiveTab = $null
    $script:agentTabCounter = 0
    $script:agentWebViewUserData = [IO.Path]::Combine([Environment]::GetFolderPath('LocalApplicationData'), 'MyLLMAgent', 'WebView2')
    [void][IO.Directory]::CreateDirectory($script:agentWebViewUserData)
    $script:agentTabFont = [Drawing.Font]::new('Microsoft YaHei UI', 9)
    $script:agentTabFontBold = [Drawing.Font]::new('Microsoft YaHei UI', 9, [Drawing.FontStyle]::Bold)
    $script:agentAddFont = [Drawing.Font]::new('Microsoft YaHei UI', 12)

    $script:agentTabStrip = [Windows.Forms.FlowLayoutPanel]::new()
    $script:agentTabStrip.Dock = [Windows.Forms.DockStyle]::Fill; $script:agentTabStrip.Margin = [Windows.Forms.Padding]::new(0)
    $script:agentTabStrip.WrapContents = $false; $script:agentTabStrip.Padding = [Windows.Forms.Padding]::new(6, 5, 6, 5)
    $script:agentTabStrip.BackColor = [Drawing.Color]::FromArgb(240, 242, 246)
    $script:agentTabStrip.Add_Resize({ param($sender, $e) Resize-AgentTabs })
    $addButton = [Windows.Forms.Button]::new()
    $addButton.Text = '+'; $addButton.Size = [Drawing.Size]::new(30, 26); $addButton.Margin = [Windows.Forms.Padding]::new(0); $addButton.TabStop = $false
    $addButton.FlatStyle = [Windows.Forms.FlatStyle]::Flat; $addButton.FlatAppearance.BorderSize = 0; $addButton.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb(226, 230, 237)
    $addButton.BackColor = $script:agentTabStrip.BackColor; $addButton.ForeColor = [Drawing.Color]::FromArgb(70, 78, 90)
    $addButton.Font = $script:agentAddFont; $addButton.Cursor = [Windows.Forms.Cursors]::Hand
    $addButton.Add_Click({ param($sender, $e) Add-AgentTab })
    $script:agentAddButton = $addButton
    $script:agentTabStrip.Controls.Add($addButton)

    $script:agentContentPanel = [Windows.Forms.Panel]::new()
    $script:agentContentPanel.Dock = [Windows.Forms.DockStyle]::Fill; $script:agentContentPanel.Margin = [Windows.Forms.Padding]::new(0)

    $layout = [Windows.Forms.TableLayoutPanel]::new()
    $layout.Dock = [Windows.Forms.DockStyle]::Fill; $layout.ColumnCount = 1; $layout.RowCount = 2
    [void]$layout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new([Windows.Forms.SizeType]::Percent, 100))
    [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new([Windows.Forms.SizeType]::Absolute, 36))
    [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new([Windows.Forms.SizeType]::Percent, 100))
    $layout.Controls.Add($script:agentTabStrip, 0, 0)
    $layout.Controls.Add($script:agentContentPanel, 0, 1)
    $mainForm.Controls.Add($layout)
    $mainForm.Add_Shown({ param($sender, $e) Add-AgentTab })
} catch { Stop-MyLLMAgent $_ }

try { [Windows.Forms.Application]::Run($mainForm) } catch { Stop-MyLLMAgent $_ }
Stop-AgentServer $server
try { if ($null -ne $mainForm) { $mainForm.Dispose() } } catch { }
