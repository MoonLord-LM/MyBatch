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
        $text = $node.Body.Extent.Text.Trim()
        if ($text.Length -lt 2) { continue }
        $state.Commands.Add([Management.Automation.Runspaces.SessionStateFunctionEntry]::new($node.Name, $text.Substring(1, $text.Length - 2)))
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
    try { return [IO.Path]::GetFullPath($text) } catch { return '' }
}

function New-AgentToolError { param([string]$Message, [string]$Path = '', $Extra = $null)
    $result = [ordered]@{ ok = $false }
    if ($Path) { $result['path'] = $Path }
    if ($null -ne $Extra) { foreach ($key in $Extra.Keys) { $result[$key] = $Extra[$key] } }
    $result['error_message'] = $Message
    return $result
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

function Read-File-Tool { param($Arguments, [hashtable]$Config)
    $rawPath = [string]$Arguments['path']
    if ([string]::IsNullOrWhiteSpace($rawPath)) { return (New-AgentToolError '缺少必填参数: path') }
    $path = Resolve-AgentPath $rawPath ([string]$Config['workingDirectory'])
    if (-not $path) { return (New-AgentToolError '路径无效' $rawPath) }
    if ([IO.Directory]::Exists($path)) { return (New-AgentToolError '目标是目录，不是文件' $path) }
    if (-not [IO.File]::Exists($path)) { return (New-AgentToolError '文件不存在' $path) }
    $info = [IO.FileInfo]::new($path); $modified = $info.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'); $size = $info.Length
    if ($size -ge 524288) { return (New-AgentToolError "文件过大: $size 字节, 仅支持读取小于 512KB 的文件" $path @{ size_bytes = $size }) }
    $headStream = [IO.File]::OpenRead($path)
    try {
        $bomBuffer = [byte[]]::new(2); $bomRead = $headStream.Read($bomBuffer, 0, 2)
        if ($bomRead -eq 2 -and (($bomBuffer[0] -eq 0xFF -and $bomBuffer[1] -eq 0xFE) -or ($bomBuffer[0] -eq 0xFE -and $bomBuffer[1] -eq 0xFF))) { return (New-AgentToolError '目标是 UTF-16 编码文件，不支持按文本读取' $path) }
    } finally { $headStream.Dispose() }
    try { $text = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) } catch { return (New-AgentToolError '文件读取失败' $path) }
    if ($text.IndexOf([char]0, 0, [Math]::Min($text.Length, 8192)) -ge 0) { return (New-AgentToolError '目标是二进制文件，不支持按文本读取' $path @{ size_bytes = $size; modified_time = $modified; is_binary = $true }) }
    $text = $text.Replace("`r`n", "`n").Replace("`r", "`n")
    $lines = if ($text.Length -eq 0) { 0 } else { @($text.Split("`n")).Count }
    return [ordered]@{ ok = $true; path = $path; size_bytes = $size; modified_time = $modified; total_lines = $lines; content = $text }
}

function Write-File-Tool { param($Arguments, [hashtable]$Config)
    $rawPath = [string]$Arguments['path']
    if ([string]::IsNullOrWhiteSpace($rawPath)) { return (New-AgentToolError '缺少必填参数: path') }
    if ($null -eq $Arguments['content'] -or $Arguments['content'] -isnot [string]) { return (New-AgentToolError '缺少必填参数: content') }
    $content = ([string]$Arguments['content']).Replace("`r`n", "`n").Replace("`r", "`n")
    if ($content.Length -gt 0 -and $content[0] -eq [char]0xFEFF) { $content = $content.Substring(1) }
    $path = Resolve-AgentPath $rawPath ([string]$Config['workingDirectory'])
    if (-not $path) { return (New-AgentToolError '路径无效' $rawPath) }
    if ([IO.Directory]::Exists($path)) { return (New-AgentToolError '目标是目录，不能写入文件' $path) }
    $existed = [IO.File]::Exists($path); $backupPath = ''
    # 保持原文件的 BOM 和换行符
    $hadBom = $false; $lineEnding = "`n"
    if ($existed) {
        try {
            $headStream = [IO.File]::OpenRead($path)
            try {
                $headBuffer = [byte[]]::new(8192); $headRead = $headStream.Read($headBuffer, 0, 8192)
                if ($headRead -ge 3 -and $headBuffer[0] -eq 0xEF -and $headBuffer[1] -eq 0xBB -and $headBuffer[2] -eq 0xBF) { $hadBom = $true }
                if ($headRead -gt 0) {
                    $headText = [Text.Encoding]::UTF8.GetString($headBuffer, 0, $headRead)
                    if ($headText.IndexOf("`r`n") -ge 0) { $lineEnding = "`r`n" } elseif ($headText.IndexOf("`r") -ge 0) { $lineEnding = "`r" }
                }
            } finally { $headStream.Dispose() }
        } catch { }
        if ($lineEnding -ne "`n") { $content = $content.Replace("`n", $lineEnding) }
    }
    if ($existed) {
        try {
            $backupDir = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'my-llm-agent-backups'); [void][IO.Directory]::CreateDirectory($backupDir)
            $sourceModified = [IO.File]::GetLastWriteTime($path)
            $backupPath = [IO.Path]::Combine($backupDir, [DateTime]::Now.ToString('yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0, 8) + [IO.Path]::GetExtension($path))
            [IO.File]::Copy($path, $backupPath, $false)
            try { [IO.File]::SetLastWriteTime($backupPath, $sourceModified) } catch { }
        } catch { return (New-AgentToolError '备份失败，未写入文件' $path) }
    }
    try {
        $parent = [IO.Path]::GetDirectoryName($path)
        if ($parent) {
            try { [void][IO.Directory]::CreateDirectory($parent) } catch { return (New-AgentToolError '创建目录失败' $path) }
        }
        [IO.File]::WriteAllText($path, $content, [Text.UTF8Encoding]::new($hadBom))
    } catch { return (New-AgentToolError ('文件写入失败: ' + $_.Exception.Message) $path) }
    $info = [IO.FileInfo]::new($path); $lines = if ($content.Length -eq 0) { 0 } else { @($content.Split("`n")).Count }
    $result = [ordered]@{ ok = $true; path = $path; size_bytes = [int64]$info.Length; modified_time = $info.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'); total_lines = $lines; created = (-not $existed) }
    if ($backupPath) {
        $backupInfo = [IO.FileInfo]::new($backupPath)
        $backupContent = [IO.File]::ReadAllText($backupPath, [Text.Encoding]::UTF8).Replace("`r`n", "`n").Replace("`r", "`n")
        $backupLines = if ($backupContent.Length -eq 0) { 0 } else { @($backupContent.Split("`n")).Count }
        $result['backup_path'] = $backupPath; $result['backup_size_bytes'] = [int64]$backupInfo.Length; $result['backup_modified_time'] = $backupInfo.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'); $result['backup_total_lines'] = $backupLines
    }
    return $result
}

function Stop-AgentProcessTree { param([Diagnostics.Process]$Process)
    if ($null -eq $Process) { return }
    try {
        if (-not $Process.HasExited) {
            # 先给进程树 3 秒宽限期自行退出，宽限失败再强制终止（与 timeout -k 的行为一致）
            $killInfo = [Diagnostics.ProcessStartInfo]::new('taskkill.exe', "/pid $($Process.Id) /t")
            $killInfo.UseShellExecute = $false; $killInfo.CreateNoWindow = $true
            $killProcess = [Diagnostics.Process]::Start($killInfo)
            if ($null -ne $killProcess) { [void]$killProcess.WaitForExit(3000); $killProcess.Dispose() }
        }
        if (-not $Process.HasExited) {
            $killInfo = [Diagnostics.ProcessStartInfo]::new('taskkill.exe', "/pid $($Process.Id) /t /f")
            $killInfo.UseShellExecute = $false; $killInfo.CreateNoWindow = $true
            $killProcess = [Diagnostics.Process]::Start($killInfo)
            if ($null -ne $killProcess) { [void]$killProcess.WaitForExit(5000); $killProcess.Dispose() }
        }
    } catch { }
    try { if (-not $Process.HasExited) { $Process.Kill() } } catch { }
}

function ConvertTo-AgentConsoleText { param([byte[]]$Bytes)
    if ($null -eq $Bytes -or $Bytes.Length -eq 0) { return '' }
    $strictUtf8 = [Text.Encoding]::GetEncoding(65001, [Text.EncoderFallback]::ExceptionFallback, [Text.DecoderFallback]::ExceptionFallback)
    try { return $strictUtf8.GetString($Bytes) } catch { }
    try { return [Text.Encoding]::GetEncoding(936).GetString($Bytes) } catch { }
    return [Text.Encoding]::UTF8.GetString($Bytes)
}

function Invoke-RunCommand-Tool { param($Arguments, [hashtable]$Config)
    $rawCommand = [string]$Arguments['command']
    if ([string]::IsNullOrWhiteSpace($rawCommand)) { return (New-AgentToolError '缺少必填参数: command') }
    $workDir = [string]$Config['workingDirectory']
    if (-not [IO.Directory]::Exists($workDir)) { return (New-AgentToolError '工作目录不存在' $rawCommand.Trim()) }
    $timeout = 60
    if ($null -ne $Arguments['timeout'] -and "$($Arguments['timeout'])".Trim()) {
        $parsed = 0
        if (-not [int]::TryParse([string]$Arguments['timeout'], [ref]$parsed) -or $parsed -lt 1 -or $parsed -gt 3600) { return (New-AgentToolError "timeout 必须是 1-3600 的整数，当前值: $($Arguments['timeout'])" $rawCommand.Trim()) }
        $timeout = $parsed
    }
    # 命令写入临时 .cmd 文件再执行，避免命令中的双引号被 cmd /c 的引号规则破坏
    $commandFilePath = ''
    try {
        $commandDir = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'my-llm-agent-commands'); [void][IO.Directory]::CreateDirectory($commandDir)
        $commandFilePath = [IO.Path]::Combine($commandDir, [Guid]::NewGuid().ToString('N') + '.cmd')
        [IO.File]::WriteAllText($commandFilePath, '@echo off' + [Environment]::NewLine + 'chcp 65001>nul' + [Environment]::NewLine + $rawCommand.Trim() + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
    } catch { }
    $startInfo = [Diagnostics.ProcessStartInfo]::new()
    $startInfo.UseShellExecute = $false; $startInfo.CreateNoWindow = $true; $startInfo.WorkingDirectory = $workDir
    $startInfo.RedirectStandardInput = $true; $startInfo.RedirectStandardOutput = $true; $startInfo.RedirectStandardError = $true
    $shellName = $(if ($env:ComSpec) { [string]$env:ComSpec } else { 'cmd.exe' })
    if ($commandFilePath) {
        $startInfo.FileName = $shellName; $startInfo.Arguments = '/d /s /c "' + $commandFilePath + '"'
    } else {
        $startInfo.FileName = $shellName; $startInfo.Arguments = '/d /s /c "chcp 65001>nul & ' + $rawCommand.Trim().Replace('"', '\"') + '"'
    }
    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    $process = [Diagnostics.Process]::new(); $process.StartInfo = $startInfo
    $outputLimitBytes = 512 * 1024
    $stdoutPath = ''; $stderrPath = ''; $stdoutStream = $null; $stderrStream = $null; $stdoutBuffer = $null; $stderrBuffer = $null; $spilled = $false
    try {
        try { [void]$process.Start() } catch { return (New-AgentToolError ('启动进程失败: ' + $_.Exception.Message) $rawCommand.Trim()) }
        try { $process.StandardInput.Close() } catch { }
        try {
            $token = [Guid]::NewGuid().ToString('N')
            $spillDir = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'my-llm-agent-downloads', $token); [void][IO.Directory]::CreateDirectory($spillDir)
            $stdoutPath = [IO.Path]::Combine($spillDir, 'stdout.log'); $stderrPath = [IO.Path]::Combine($spillDir, 'stderr.log')
            $stdoutStream = [IO.FileStream]::new($stdoutPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::Read)
            $stderrStream = [IO.FileStream]::new($stderrPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::Read)
            $stdoutTask = $process.StandardOutput.BaseStream.CopyToAsync($stdoutStream); $stderrTask = $process.StandardError.BaseStream.CopyToAsync($stderrStream)
        } catch {
            foreach ($stream in @($stdoutStream, $stderrStream)) { try { if ($null -ne $stream) { $stream.Dispose() } } catch { } }
            $stdoutStream = $null; $stderrStream = $null
            try { if ([IO.Directory]::Exists($spillDir)) { [IO.Directory]::Delete($spillDir, $true) } } catch { }
            $stdoutPath = ''; $stderrPath = ''
            $stdoutBuffer = [BoundedByteBuffer]::new(32768); $stderrBuffer = [BoundedByteBuffer]::new(32768)
            $stdoutTask = $process.StandardOutput.BaseStream.CopyToAsync($stdoutBuffer); $stderrTask = $process.StandardError.BaseStream.CopyToAsync($stderrBuffer)
        }
        $timedOut = $false
        while (-not $process.WaitForExit(250)) {
            if ($stopwatch.Elapsed.TotalSeconds -ge $timeout) { $timedOut = $true; break }
            Write-AgentPing $Config
        }
        if ($timedOut) { Stop-AgentProcessTree $process; [void]$process.WaitForExit(3000) }
        [void]$stdoutTask.Wait(3000); [void]$stderrTask.Wait(3000); $stopwatch.Stop()
        $exitCode = if ($timedOut) { -1 } else { $process.ExitCode }
        $result = [ordered]@{ ok = ((-not $timedOut) -and $exitCode -eq 0); command = $rawCommand.Trim(); exit_code = $exitCode; timed_out = $timedOut; working_directory = $workDir; run_time_ms = [int64]$stopwatch.ElapsedMilliseconds }
        if ($null -ne $stdoutStream) {
            try { $stdoutStream.Dispose() } catch { }; try { $stderrStream.Dispose() } catch { }
            $stdoutSize = [int64]0; $stderrSize = [int64]0
            try { $stdoutSize = [int64]([IO.FileInfo]::new($stdoutPath).Length) } catch { }
            try { $stderrSize = [int64]([IO.FileInfo]::new($stderrPath).Length) } catch { }
            if (($stdoutSize + $stderrSize) -ge $outputLimitBytes) {
                $base = $Config['context'].Request.Url.GetLeftPart([UriPartial]::Authority)
                $result['stdout_file'] = $stdoutPath; $result['stdout_size_bytes'] = $stdoutSize; $result['stdout_url'] = "$base/api/v1/files/$token/stdout.log"
                $result['stderr_file'] = $stderrPath; $result['stderr_size_bytes'] = $stderrSize; $result['stderr_url'] = "$base/api/v1/files/$token/stderr.log"; $spilled = $true
            } else {
                $result['stdout'] = ConvertTo-AgentConsoleText ([IO.File]::ReadAllBytes($stdoutPath)); $result['stderr'] = ConvertTo-AgentConsoleText ([IO.File]::ReadAllBytes($stderrPath))
            }
        } else {
            $result['stdout'] = ConvertTo-AgentConsoleText $stdoutBuffer.ToArray(); if ($result['stdout'].Length -gt 8000) { $result['stdout'] = $result['stdout'].Substring(0, 8000) }
            $result['stderr'] = ConvertTo-AgentConsoleText $stderrBuffer.ToArray(); if ($result['stderr'].Length -gt 8000) { $result['stderr'] = $result['stderr'].Substring(0, 8000) }
        }
        if ($timedOut) { $result['error_message'] = "执行超时: $timeout 秒, 进程已终止" }
        elseif ($exitCode -ne 0) { $result['error_message'] = "命令退出码非 0: $exitCode" }
        return $result
    } finally {
        try { if ($commandFilePath -and [IO.File]::Exists($commandFilePath)) { [IO.File]::Delete($commandFilePath) } } catch { }
        try { if (-not $process.HasExited) { Stop-AgentProcessTree $process } } catch { }
        $process.Dispose()
        foreach ($stream in @($stdoutStream, $stderrStream)) { try { if ($null -ne $stream) { $stream.Dispose() } } catch { } }
        foreach ($buffer in @($stdoutBuffer, $stderrBuffer)) { try { if ($null -ne $buffer) { $buffer.Dispose() } } catch { } }
        if (-not $spilled -and $stdoutPath) { try { $dir = [IO.Path]::GetDirectoryName($stdoutPath); if ([IO.Directory]::Exists($dir)) { [IO.Directory]::Delete($dir, $true) } } catch { } }
    }
}

function Write-AgentSseRaw { param([hashtable]$Config, [string]$Text)
    try {
        if (-not [bool]$Config['sseStarted']) {
            $response = $Config['context'].Response
            $response.StatusCode = 200; $response.ContentType = 'text/event-stream; charset=utf-8'; $response.SendChunked = $true
            $response.Headers['Cache-Control'] = 'no-store'; $Config['output'] = $response.OutputStream; $Config['sseStarted'] = $true
        }
        $bytes = [Text.Encoding]::UTF8.GetBytes($Text); $Config['output'].Write($bytes, 0, $bytes.Length); $Config['output'].Flush(); $Config['lastWrite'] = [DateTime]::UtcNow
    } catch { $Config['aborted'] = $true; throw }
}

function Write-AgentSseEvent { param([hashtable]$Config, $Data) Write-AgentSseRaw $Config ("data: " + (ConvertTo-JsonText $Data 30) + "`n`n") }

function Write-AgentSseChunk { param([hashtable]$Config, $Delta = $null, $FinishReason = $null, $Trace = $null, $Messages = $null, $Usage = $null)
    $choices = @()
    if ($null -ne $Delta) { $choices = @([ordered]@{ index = 0; delta = $Delta; finish_reason = $FinishReason }) }
    $chunk = [ordered]@{ id = [string]$Config['assistantId']; object = 'chat.completion.chunk'; created = [long]$Config['created']; model = [string]$Config['streamModel']; choices = $choices }
    if ($Config.ContainsKey('systemFingerprint') -and $Config['systemFingerprint']) { $chunk['system_fingerprint'] = [string]$Config['systemFingerprint'] }
    if ($null -ne $Trace) { $chunk['agent_trace'] = @($Trace) }
    if ($null -ne $Messages) { $chunk['agent_messages'] = @($Messages) }
    if ($null -ne $Usage) { $chunk['usage'] = $Usage }
    Write-AgentSseEvent $Config $chunk
}

function Write-AgentPing { param([hashtable]$Config)
    if (-not [bool]$Config['sseStarted'] -or ((([DateTime]::UtcNow) - [DateTime]$Config['lastWrite']).TotalMilliseconds -lt 1000)) { return }
    Write-AgentSseRaw $Config ": ping`n`n"
}

function Write-AgentToolEvent { param([hashtable]$Config, [int]$Index, [int]$Round, [string]$Name, $Arguments, $Result)
    if (-not [bool]$Config['stream']) { return }
    $payload = [ordered]@{ type = 'agent_tool'; index = $Index; round = $Round; name = $Name; arguments = $Arguments }
    if ($null -ne $Result) { $payload['result'] = $Result }
    Write-AgentSseEvent $Config $payload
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
            if ([bool]$Config['aborted']) { return [ordered]@{ ok = $false; error_message = '用户已断开连接' } }
            Write-AgentPing $Config; Start-Sleep -Milliseconds 100
        }
        return [ordered]@{ ok = $false; error_message = '等待用户回答超时' }
    } finally { try { $slot['expired'] = $true } catch { } }
}

function Get-AgentExtensionFilters { param($Value)
    $patterns = @()
    if ($null -eq $Value) { return $patterns }
    foreach ($item in @($Value)) {
        if ($item -is [string]) {
            foreach ($part in ($item -split ',')) {
                $trimmed = $part.Trim()
                if ($trimmed -and @($patterns) -notcontains $trimmed) { $patterns += $trimmed }
            }
        }
    }
    return $patterns
}

function Test-AgentFileNameMatch { param([string]$FileName, [string[]]$Include, [string[]]$Exclude)
    $extension = [IO.Path]::GetExtension($FileName).ToLowerInvariant(); $baseName = $FileName.ToLowerInvariant()
    foreach ($pattern in $Exclude) {
        if (-not $pattern -or $pattern -eq '*') { continue }
        $regex = '^' + [regex]::Escape($pattern.ToLowerInvariant()).Replace('\*', '.*') + '$'
        if ($baseName -match $regex -or ('.' + $extension) -match $regex) { return $false }
    }
    if ($Include.Count -eq 0 -or $Include -contains '*') { return $true }
    foreach ($pattern in $Include) {
        if (-not $pattern) { continue }
        $regex = '^' + [regex]::Escape($pattern.ToLowerInvariant()).Replace('\*', '.*') + '$'
        if ($baseName -match $regex -or ('.' + $extension) -match $regex) { return $true }
    }
    return $false
}

function Get-AgentMatchingFiles { param([string]$Directory, [string[]]$Include, [string[]]$Exclude, [Collections.Generic.List[string]]$List, [int]$Depth = 0)
    if ($Depth -gt 20) { return }
    try {
        foreach ($entry in [IO.Directory]::EnumerateFileSystemEntries($Directory)) {
            if ([IO.File]::GetAttributes($entry) -band [IO.FileAttributes]::Directory) { Get-AgentMatchingFiles $entry $Include $Exclude $List ($Depth + 1); continue }
            if (Test-AgentFileNameMatch ([IO.Path]::GetFileName($entry)) $Include $Exclude) { $List.Add($entry) }
        }
    } catch { }
}

function New-AgentRegex { param([string]$Source)
    $text = $Source
    if ($text.Length -gt 2 -and $text.StartsWith('/') -and $text.EndsWith('/')) { $text = $text.Substring(1, $text.Length - 2) }
    return [regex]::new($text)
}

# 按替换串方言展开 replace：$N、${N}、\N 引用捕获组（组不存在时原样保留），$$ 与 \\ 输出字面字符
function Expand-AgentRegexReplacement { param([string]$Replace, [System.Text.RegularExpressions.GroupCollection]$Groups)
    $result = [Text.StringBuilder]::new(); $length = $Replace.Length; $index = 0
    while ($index -lt $length) {
        $char = $Replace[$index]
        if ($char -ne '$' -and $char -ne '\') { [void]$result.Append($char); $index++; continue }
        $next = if ($index + 1 -lt $length) { $Replace[$index + 1] } else { [string]::Empty }
        if (($char -eq '$' -and $next -eq '$') -or ($char -eq '\' -and $next -eq '\')) { [void]$result.Append($char); $index += 2; continue }
        $number = $null; $consumed = 0; $tail = $Replace.Substring($index + 1)
        if ($char -eq '$' -and $tail.StartsWith('{')) {
            $match = [regex]::Match($tail, '^\{(\d{1,2})\}')
            if ($match.Success) { $number = [int]$match.Groups[1].Value; $consumed = $match.Length }
        } elseif ($next.Length -eq 1 -and [char]::IsDigit($next)) {
            $match = [regex]::Match($tail, '^\d{1,2}')
            if ($match.Success) { $number = [int]$match.Value; $consumed = $match.Length }
        }
        if ($null -ne $number -and $number -lt $Groups.Count) { [void]$result.Append([string]$Groups[$number].Value) } else { [void]$result.Append($Replace.Substring($index, 1 + $consumed)) }
        $index += 1 + $consumed
    }
    return $result.ToString()
}

function Get-AgentSearchMatches { param([string]$Path, [string]$Source, [string]$Mode, [int]$ContextLines)
    $stream = $null
    try { $stream = [IO.File]::OpenRead($Path) } catch { return @{ ok = $false; error = '无法读取文件' } }
    try {
        try { if (([IO.FileInfo]::new($Path).Length) -ge 524288) { return @{ ok = $false; error = '文件过大，跳过' } } } catch { }
        $head = [byte[]]::new(8192); $headRead = $stream.Read($head, 0, 8192)
        $isBinary = $false
        for ($i = 0; $i -lt $headRead; $i++) { if ($head[$i] -eq 0) { $isBinary = $true; break } }
        if ($isBinary -and $headRead -gt 0) { return @{ ok = $false; error = '二进制文件，跳过' } }
        $stream.Position = 0
        $regex = $null
        if ($Mode -eq 'regex') {
            try { $regex = New-AgentRegex $Source } catch { return @{ ok = $false; error = '正则表达式无效: ' + $Source } }
        }
        $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, $true)
        try {
            $matches = [Collections.Generic.List[object]]::new(); $matchCount = 0; $totalLines = 0
            $window = [Collections.Generic.List[object]]::new(); $pending = [Collections.Generic.List[object]]::new()
            while ($null -ne ($rawLine = $reader.ReadLine())) {
                $totalLines++
                $stillPending = [Collections.Generic.List[object]]::new()
                foreach ($entry in $pending) {
                    if ($entry['after_remaining'] -gt 0) {
                        $entry['context'] = @($entry['context']) + @([ordered]@{ line_number = $totalLines; text = $rawLine }); $entry['after_remaining']--
                        $stillPending.Add($entry)
                    } else { $matches.Add([ordered]@{ line_number = [int]$entry['line_number']; context = @($entry['context']) }) }
                }
                $pending = $stillPending
                $found = if ($null -ne $regex) { [bool]$regex.Match($rawLine).Success } else { $rawLine.Contains($Source) }
                if ($found) {
                    $matchCount++
                    $before = @($window | ForEach-Object { [ordered]@{ line_number = [int]$_['line_number']; text = [string]$_['text'] } })
                    $pending.Add(@{ line_number = $totalLines; after_remaining = $ContextLines; context = @($before) + @([ordered]@{ line_number = $totalLines; text = $rawLine }) })
                }
                $window.Add(@{ line_number = $totalLines; text = $rawLine })
                if ($ContextLines -gt 0 -and $window.Count -gt $ContextLines) { $window.RemoveAt(0) }
            }
            foreach ($entry in $pending) { $matches.Add([ordered]@{ line_number = [int]$entry['line_number']; context = @($entry['context']) }) }
            return @{ ok = $true; total_lines = $totalLines; match_count = $matchCount; matches = @($matches.ToArray()) }
        } finally { $reader.Dispose() }
    } finally { $stream.Dispose() }
}

function Backup-AgentFile { param([string]$Path)
    try {
        $backupDir = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'my-llm-agent-backups'); [void][IO.Directory]::CreateDirectory($backupDir)
        $sourceModified = [IO.File]::GetLastWriteTime($Path)
        $backupPath = [IO.Path]::Combine($backupDir, [DateTime]::Now.ToString('yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0, 8) + [IO.Path]::GetExtension($Path))
        [IO.File]::Copy($Path, $backupPath, $false)
        try { [IO.File]::SetLastWriteTime($backupPath, $sourceModified) } catch { }
        return $backupPath
    } catch { return '' }
}

function Set-AgentFileReplacements { param([string]$Path, [string]$Source, [string]$Replace, $Regex = $null)
    $stream = $null
    try { $stream = [IO.File]::OpenRead($Path) } catch { return @{ ok = $false } }
    $hasBom = $false; $isBinary = $false
    try {
        $head = [byte[]]::new(8192); $headRead = $stream.Read($head, 0, 8192)
        for ($i = 0; $i -lt $headRead; $i++) { if ($head[$i] -eq 0) { $isBinary = $true; break } }
        if ($headRead -ge 3 -and $head[0] -eq 0xEF -and $head[1] -eq 0xBB -and $head[2] -eq 0xBF) { $hasBom = $true }
        if ($isBinary -and $headRead -gt 0) { return @{ ok = $false } }
    } finally { if ($null -ne $stream) { $stream.Dispose() } }
    $text = ''
    try { $text = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) } catch { return @{ ok = $false } }
    $tempPath = $Path + '.replace-tmp-' + [Guid]::NewGuid().ToString('N').Substring(0, 16)
    $writer = [IO.StreamWriter]::new($tempPath, $false, [Text.UTF8Encoding]::new($hasBom))
    try {
        # 按 \r\n、\r、\n 切分并保留各行换行符，保持原文件的 BOM 和换行符
        $changedLines = @(); $replacements = 0; $totalLines = 0
        foreach ($segment in [regex]::Split($text, '(?<=(?:\r\n|\n|\r))')) {
            if ($segment.Length -eq 0) { continue }
            $totalLines++
            $ending = ''
            if ($segment.EndsWith("`r`n")) { $ending = "`r`n" } elseif ($segment.EndsWith("`n")) { $ending = "`n" } elseif ($segment.EndsWith("`r")) { $ending = "`r" }
            $line = $segment.Substring(0, $segment.Length - $ending.Length)
            $newLine = if ($null -ne $Regex) { $Regex.Replace($line, [System.Text.RegularExpressions.MatchEvaluator]{ param($m) Expand-AgentRegexReplacement $Replace $m.Groups }) } else { $line.Replace($Source, $Replace) }
            if ($newLine -ne $line) {
                $changedLines += [ordered]@{ line_number = $totalLines; before = $line; after = $newLine }
                $replacements++; $line = $newLine
            }
            $writer.Write($line); $writer.Write($ending)
        }
    } catch {
        try { if ([IO.File]::Exists($tempPath)) { [IO.File]::Delete($tempPath) } } catch { }
        throw
    } finally { $writer.Dispose() }
    if ($replacements -eq 0) { try { [IO.File]::Delete($tempPath) } catch { }; return @{ ok = $true; replacements = 0; total_lines = $totalLines; changed_lines = @() } }
    $backupPath = Backup-AgentFile $Path
    if ($backupPath -eq '' -and [IO.File]::Exists($Path)) { try { [IO.File]::Delete($tempPath) } catch { }; return @{ ok = $false; error_message = '备份失败，未写入文件' } }
    try { [IO.File]::Delete($Path); [IO.File]::Move($tempPath, $Path) } catch { try { [IO.File]::Delete($tempPath) } catch { }; return @{ ok = $false; error_message = '文件写入失败' } }
    $info = [IO.FileInfo]::new($Path)
    return @{ ok = $true; replacements = $replacements; total_lines = $totalLines; changed_lines = $changedLines; backup_path = $backupPath; size_bytes = [int64]$info.Length; modified_time = $info.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss') }
}

function Invoke-SearchText-Tool { param($Arguments, [hashtable]$Config)
    $rawDirectory = [string]$Arguments['directory']
    if ([string]::IsNullOrWhiteSpace($rawDirectory)) { return (New-AgentToolError '缺少必填参数: directory') }
    $directory = Resolve-AgentPath $rawDirectory ([string]$Config['workingDirectory'])
    if (-not $directory) { return (New-AgentToolError '路径无效' $rawDirectory) }
    if (-not [IO.Directory]::Exists($directory)) { return (New-AgentToolError '目录不存在' $directory) }
    $source = [string]$Arguments['source']
    if ([string]::IsNullOrWhiteSpace($source)) { return (New-AgentToolError '缺少必填参数: source') }
    $include = Get-AgentExtensionFilters $Arguments['include']; if ($include.Count -eq 0) { $include = @('*') }
    $exclude = Get-AgentExtensionFilters $Arguments['exclude']
    $mode = [string]$Arguments['pattern']; if ($mode -ne 'regex') { $mode = 'text' }
    $contextLines = 2
    if ($null -ne $Arguments['context_lines'] -and "$($Arguments['context_lines'])".Trim()) {
        $parsed = 0
        if ([int]::TryParse([string]$Arguments['context_lines'], [ref]$parsed)) { $contextLines = [Math]::Max(0, $parsed) }
    }
    $files = [Collections.Generic.List[string]]::new(); Get-AgentMatchingFiles $directory $include $exclude $files
    $results = @(); $totalMatches = 0; $scanned = 0
    foreach ($file in $files) {
        $scanned++
        $search = Get-AgentSearchMatches $file $source $mode $contextLines
        if (-not [bool]$search['ok']) { continue }
        if ([int]$search['match_count'] -eq 0) { continue }
        $totalMatches += [int]$search['match_count']
        $results += [ordered]@{ path = $file; match_count = [int]$search['match_count']; total_lines = [int]$search['total_lines']; matches = @($search['matches']) }
    }
    $returnValue = [ordered]@{ ok = $true; directory = $directory; scanned_files = $scanned; total_matches = $totalMatches; results = $results }
    $returnJson = ConvertTo-JsonText $returnValue 50
    if ([Text.Encoding]::UTF8.GetByteCount($returnJson) -ge 524288) {
        $token = [Guid]::NewGuid().ToString('N')
        try {
            $spillDir = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'my-llm-agent-downloads', $token); [void][IO.Directory]::CreateDirectory($spillDir)
            $spillPath = [IO.Path]::Combine($spillDir, 'search_results.json')
            [IO.File]::WriteAllText($spillPath, (ConvertTo-Json -InputObject $returnValue -Depth 50), [Text.UTF8Encoding]::new($false))
            $base = [string]$Config['context'].Request.Url.GetLeftPart([UriPartial]::Authority)
            $returnValue['results_file'] = $spillPath; $returnValue['results_url'] = "$base/api/v1/files/$token/search_results.json"; $returnValue['results_size_bytes'] = [int64]([IO.FileInfo]::new($spillPath).Length)
            $returnValue.Remove('results')
        } catch { }
    }
    return $returnValue
}

function Invoke-ReplaceText-Tool { param($Arguments, [hashtable]$Config)
    $rawDirectory = [string]$Arguments['directory']
    if ([string]::IsNullOrWhiteSpace($rawDirectory)) { return (New-AgentToolError '缺少必填参数: directory') }
    $directory = Resolve-AgentPath $rawDirectory ([string]$Config['workingDirectory'])
    if (-not $directory) { return (New-AgentToolError '路径无效' $rawDirectory) }
    if (-not [IO.Directory]::Exists($directory)) { return (New-AgentToolError '目录不存在' $directory) }
    $source = [string]$Arguments['source']
    if ([string]::IsNullOrWhiteSpace($source)) { return (New-AgentToolError '缺少必填参数: source') }
    if ($null -eq $Arguments['replace']) { return (New-AgentToolError '缺少必填参数: replace') }
    $replace = [string]$Arguments['replace']
    $include = Get-AgentExtensionFilters $Arguments['include']; if ($include.Count -eq 0) { $include = @('*') }
    $exclude = Get-AgentExtensionFilters $Arguments['exclude']
    $mode = [string]$Arguments['pattern']; if ($mode -ne 'regex') { $mode = 'text' }
    $regex = $null
    if ($mode -eq 'regex') {
        try { $regex = New-AgentRegex $source } catch { return (New-AgentToolError ('正则表达式无效: ' + $source)) }
    }
    $files = [Collections.Generic.List[string]]::new(); Get-AgentMatchingFiles $directory $include $exclude $files
    $results = @(); $totalReplacements = 0; $scanned = 0
    foreach ($file in $files) {
        $scanned++
        $replaceResult = Set-AgentFileReplacements $file $source $replace $regex
        if (-not [bool]$replaceResult['ok']) {
            $results += [ordered]@{ ok = $false; path = $file; error_message = [string]$replaceResult['error_message'] }; continue
        }
        if ([int]$replaceResult['replacements'] -eq 0) { continue }
        $totalReplacements += [int]$replaceResult['replacements']
        $entry = [ordered]@{ ok = $true; path = $file; replacements = [int]$replaceResult['replacements']; total_lines = [int]$replaceResult['total_lines']; changed_lines = @($replaceResult['changed_lines']) }
        if ($replaceResult['backup_path']) { $entry['backup_path'] = [string]$replaceResult['backup_path'] }
        if ($replaceResult['size_bytes']) { $entry['size_bytes'] = [int64]$replaceResult['size_bytes']; $entry['modified_time'] = [string]$replaceResult['modified_time'] }
        $results += $entry
    }
    $returnValue = [ordered]@{ ok = $true; directory = $directory; scanned_files = $scanned; total_replacements = $totalReplacements; results = $results }
    $returnJson = ConvertTo-JsonText $returnValue 50
    if ([Text.Encoding]::UTF8.GetByteCount($returnJson) -ge 524288) {
        $token = [Guid]::NewGuid().ToString('N')
        try {
            $spillDir = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'my-llm-agent-downloads', $token); [void][IO.Directory]::CreateDirectory($spillDir)
            $spillPath = [IO.Path]::Combine($spillDir, 'replace_results.json')
            [IO.File]::WriteAllText($spillPath, (ConvertTo-Json -InputObject $returnValue -Depth 50), [Text.UTF8Encoding]::new($false))
            $base = [string]$Config['context'].Request.Url.GetLeftPart([UriPartial]::Authority)
            $returnValue['results_file'] = $spillPath; $returnValue['results_url'] = "$base/api/v1/files/$token/replace_results.json"; $returnValue['results_size_bytes'] = [int64]([IO.FileInfo]::new($spillPath).Length)
            $returnValue.Remove('results')
        } catch { }
    }
    return $returnValue
}

function Get-AgentToolDefinitions { param([string[]]$Enabled = $null)
    $p = { param($Description) [ordered]@{ type = 'string'; description = $Description } }
    $tool = { param($Name, $Description, $Properties, [string[]]$Required) [ordered]@{ type = 'function'; function = [ordered]@{ name = $Name; description = $Description; parameters = [ordered]@{ type = 'object'; properties = $Properties; required = @($Required) } } } }
    $definitions = @(
        & $tool 'run_command' '执行命令，返回退出码、stdout、stderr、耗时和是否超时。命令通过 cmd.exe 在工作目录内解释执行（输出按 UTF-8 解码），超时后进程树被强制终止。' ([ordered]@{
            command = & $p '要执行的 shell 命令（在工作目录内执行）'
            timeout = [ordered]@{ type = 'integer'; description = '执行超时时间（单位秒，范围 1-3600，默认 60 秒）'; minimum = 1; maximum = 3600 } }) @('command')
        & $tool 'ask_user' '向用户提问并等待回答，用户可以从提供的选项列表中选择。' ([ordered]@{
            question = & $p '要向用户提出的问题'; options = [ordered]@{ type = 'array'; items = [ordered]@{ type = 'string' }; description = '提供的选项列表（文本数组，用户可以手动输入或不选）' } }) @('question')
        & $tool 'read_file' '读取文本文件，返回文件内容、大小、修改时间、行数。' ([ordered]@{ path = & $p '读取文件路径（相对工作目录，或绝对路径，文件必须小于 512KB）' }) @('path')
        & $tool 'write_file' '写入文本文件，文件不存在则创建，已存在则覆盖全部内容，并保持原文件的 BOM 和换行符。' ([ordered]@{
            path = & $p '写入文件路径（相对工作目录，或绝对路径）'; content = & $p '要写入的文本内容（UTF-8 编码）' }) @('path', 'content')
        & $tool 'search_text' '在指定目录的文本文件中搜索文本或正则表达式，返回每个匹配的文件、行号和上下文。超过 512KB 的文件跳过。' ([ordered]@{
            directory = & $p '搜索目录（相对工作目录，或绝对路径）'
            include = [ordered]@{ type = 'array'; items = [ordered]@{ type = 'string' }; description = '包含的文件后缀数组，支持 * 通配符，默认 *（所有文件），如 ["*.ps1", "*.bat"]' }
            exclude = [ordered]@{ type = 'array'; items = [ordered]@{ type = 'string' }; description = '排除的文件后缀数组，支持 * 通配符，如 ["*.min.js"]' }
            source = & $p '搜索的文本内容（仅支持单行，不含换行符）'
            pattern = [ordered]@{ type = 'string'; description = '搜索模式：text（普通文本）或 regex（正则表达式），默认 text'; enum = @('text', 'regex') }
            context_lines = [ordered]@{ type = 'integer'; description = '每处匹配前后各显示的上下文行数，默认 2' }
        }) @('directory', 'source')
        & $tool 'replace_text' '在指定目录的文本文件中批量替换文本或正则表达式，写入前自动备份原文件，并保持原文件的 BOM 和换行符。' ([ordered]@{
            directory = & $p '替换目录（相对工作目录，或绝对路径）'
            include = [ordered]@{ type = 'array'; items = [ordered]@{ type = 'string' }; description = '包含的文件后缀数组，支持 * 通配符，默认 *（所有文件）' }
            exclude = [ordered]@{ type = 'array'; items = [ordered]@{ type = 'string' }; description = '排除的文件后缀数组，支持 * 通配符' }
            source = & $p '要替换的文本内容（仅支持单行，不含换行符）'
            pattern = [ordered]@{ type = 'string'; description = '替换模式：text（普通文本）或 regex（正则表达式），默认 text'; enum = @('text', 'regex') }
            replace = & $p '替换后的文本；regex 模式下 $N、${N}、\N 引用捕获组，需要字面 $ 或 \ 时写 $$ 或 \\'
        }) @('directory', 'source', 'replace')
    )
    if ($null -eq $Enabled) { return $definitions }
    $enabledNames = @([string[]]$Enabled)
    if ($enabledNames.Count -eq 0) { return @() }
    return @($definitions | Where-Object { $enabledNames -contains [string]$_.function.name })
}

function Get-AgentDefaultSystemPromptText {
    return @"
你是一个 LLM Agent 智能助手，可以调用 LLM 工具完成任务。
可用工具：run_command（执行命令）、ask_user（询问用户）、read_file（读取文件）、write_file（写入文件）、search_text（搜索文本）、replace_text（替换文本）。

需要用户确认同意或补充信息时，使用 ask_user 提问，不要替用户做重要的选择。
对于关键的外部信息，或者命令执行的效果，使用工具进行确认，不做凭空猜测。
最终回答时，使用和用户提问相同的语言。

为了完成复杂的任务：
1. 可以组合使用可用工具
2. 可以尝试使用系统内的各种命令、软件、组件等
3. 可以尝试编写 shell、python 脚本代码等
4. 可以尝试访问互联网获取需要的数据或软件等

当前日期：{date}
操作系统：{system}
工作目录：{workspace}
临时文件夹：{temp}
本地命令行工具：{local_cli_tools}

run_command 输出过大时会溢写为临时文件，结果中的 stdout_url / stderr_url 是可供用户下载的链接，需要时直接提供给用户。
search_text / replace_text 结果过大时同样会溢写为临时文件，结果中的 results_url 是可供用户下载的链接，需要时直接提供给用户。

可下载文件的保存位置：{temp}my-llm-agent-downloads\<token>
可下载文件的链接格式：{base_url}/api/v1/files/<token>/<URL 编码的文件名>
用户无法直接访问本机的文件
因此，需要向用户提供文件时，先生成随机的 <token>（32 位十六进制字符串），作为临时文件夹名，把要提供的文件写入到该文件夹，然后按指定的格式拼接，得到下载链接，提供给用户
如果是图片，则额外补充 markdown 代码来展示，如果是视频，则额外补充 <video> 代码来展示
用户上传的文件也保存在上述保存位置，用户消息中会给出服务器路径和下载链接，文本文件可以用 read_file 读取
其它不需要下载的普通的临时文件，放到 my-llm-agent-downloads 文件夹以外的位置

需要注意，后续的所有操作，都必须严格按照以下规范执行，除非得到用户的额外确认和明确同意：
1. 只允许在当前工程所在文件夹和系统临时文件夹内新增、修改、删除文件，禁止直接访问其它文件夹的文件
2. 禁止执行关机、重启操作，禁止关停重要的应用程序或系统服务
3. 禁止修改当前工程的代码记录。例如禁止执行 Git Commit、Revert 等命令
"@
}

function Get-AgentLocalCliTools { param([hashtable]$State, [string[]]$ToolNames = $null)
    $now = [DateTime]::UtcNow
    $allNames = @(Get-AgentAllCliToolNames)
    if ($null -eq $ToolNames -or $ToolNames.Count -eq 0) {
        $ToolNames = $allNames
    }
    $validNames = @($ToolNames | Where-Object { $allNames -contains $_ })
    if ($validNames.Count -eq 0) { $validNames = $allNames }
    if ($null -ne $State['cliTools'] -and $null -ne $State['cliToolsExpires'] -and $State['cliToolsExpires'] -gt $now) {
        $cached = @{}
        foreach ($name in $validNames) { if ($State['cliTools'].ContainsKey($name)) { $cached[$name] = $State['cliTools'][$name] } }
        if ($cached.Count -eq $validNames.Count) { return $cached }
    }
    # 特殊版本探测：某些工具需要特定的版本参数或输出行号
    $specialFlags = @{ '7z' = @('-version'); 'unzip' = @('-v'); 'ffmpeg' = @('-version') }
    $specialLine = @{ 'zip' = 2 }
    $tools = @{}
    foreach ($name in $validNames) {
        try {
            $found = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $found) { continue }
            $exePath = [string]$found.Source
            if ($exePath -match 'WindowsApps') { continue }
            $version = ''
            $flags = if ($specialFlags.ContainsKey($name)) { [string[]]$specialFlags[$name] } else { @('--version', '-version') }
            foreach ($flag in $flags) {
                try {
                    $info = [Diagnostics.ProcessStartInfo]::new($exePath, $flag); $info.UseShellExecute = $false; $info.CreateNoWindow = $true; $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true
                    $probe = [Diagnostics.Process]::new(); $probe.StartInfo = $info; [void]$probe.Start()
                    # 异步读取输出，避免子进程继承管道句柄时 ReadToEnd 永久阻塞
                    $stdoutTask = $probe.StandardOutput.ReadToEndAsync(); $stderrTask = $probe.StandardError.ReadToEndAsync()
                    if (-not $probe.WaitForExit(2000)) { try { $probe.Kill() } catch { } }
                    $output = ''
                    try { if ($stdoutTask.Wait(1500)) { $output += $stdoutTask.Result } } catch { }
                    try { if ($stderrTask.Wait(1500)) { $output += $stderrTask.Result } } catch { }
                    if ($probe.ExitCode -eq 0 -and $output.Trim()) {
                        $lines = @($output.Split("`n") | Where-Object { $_.Trim() })
                        $lineIndex = if ($specialLine.ContainsKey($name)) { [Math]::Min($specialLine[$name], $lines.Count) } else { 1 }
                        $version = $lines[$lineIndex - 1].Trim()
                        # 去除 ANSI 转义码
                        $version = [regex]::Replace($version, '\x1b\[[0-9;]*[A-Za-z]', '')
                        break
                    }
                } catch { }
                finally { try { if ($null -ne $probe) { $probe.Dispose() } } catch { } }
            }
            if ($version.Length -gt 60) { $version = $version.Substring(0, 60) }
            $tools[$name] = @{ path = $exePath; version = $version }
        } catch { }
    }
    if ($tools.Count -eq 0) { $tools = @{ _error = '服务器上均未找到这些命令' } }
    $State['cliTools'] = $tools; $State['cliToolsExpires'] = $now.AddMinutes(10)
    return $tools
}

function Get-AgentLocalCliToolsText { param([hashtable]$State, [string[]]$ToolNames = $null)
    $tools = Get-AgentLocalCliTools $State $ToolNames
    $lines = [Collections.Generic.List[string]]::new()
    foreach ($key in @($tools.Keys)) {
        $entry = $tools[$key]
        if ($null -eq $entry -or $entry -isnot [hashtable] -or -not $entry.ContainsKey('path')) { continue }
        $line = '- ' + $key + ': ' + $entry['path']
        if ($entry['version']) { $line += ', 版本 ' + $entry['version'] }
        $lines.Add($line)
    }
    if ($lines.Count -eq 0) { return '<探测失败>' }
    return [string]::Join("`n", $lines.ToArray())
}

function Resolve-AgentPromptVariables { param([string]$Template, [hashtable]$Config)
    if ([string]::IsNullOrEmpty($Template)) { return '' }
    $baseUrl = ''
    try { if ($null -ne $Config['context']) { $baseUrl = [string]$Config['context'].Request.Url.GetLeftPart([UriPartial]::Authority) } } catch { }
    $text = $Template.Replace('{date}', [DateTime]::Now.ToString('yyyy-MM-dd')).Replace('{system}', [Environment]::OSVersion.VersionString).Replace('{workspace}', [string]$Config['workingDirectory']).Replace('{temp}', [IO.Path]::GetTempPath()).Replace('{base_url}', $baseUrl)
    if ($text.IndexOf('{local_cli_tools}') -ge 0) {
        $state = if ($null -ne $Config['state']) { $Config['state'] } else { $null }
        if ($null -ne $state) { $text = $text.Replace('{local_cli_tools}', (Get-AgentLocalCliToolsText $state $Config['cliTools'])) } else { $text = $text.Replace('{local_cli_tools}', '<探测失败>') }
    }
    return $text
}

function Get-AgentAllToolNames { return @('read_file', 'write_file', 'run_command', 'ask_user', 'search_text', 'replace_text') }

function Get-AgentAllCliToolNames { return @('wget', 'curl', 'netstat', 'nmap', 'gpg', 'openssl', 'htpasswd', 'jq', 'git', 'mvn', 'rsync', '7z', 'zip', 'unzip', 'python3', 'pip3', 'java', 'node', 'npm', 'make', 'cmake', 'gcc', 'g++', 'ffmpeg') }

function Merge-AgentSessionSettings { param($Settings)
    $merged = [ordered]@{ system_prompt = (Get-AgentDefaultSystemPromptText); tools = @(Get-AgentAllToolNames); local_cli_tools = @(Get-AgentAllCliToolNames); switch_mode = 'switch'; models = @() }
    if ($null -eq $Settings) { return $merged }
    if ($Settings.system_prompt -is [string]) { $merged['system_prompt'] = $Settings.system_prompt }
    if ($null -ne $Settings.tools) {
        $valid = @(Get-AgentAllToolNames); $tools = [Collections.Generic.List[string]]::new()
        foreach ($tool in @($Settings.tools)) { if ($tool -is [string] -and $valid -contains $tool -and -not $tools.Contains($tool)) { $tools.Add($tool) } }
        if ($tools.Count -gt 0) { $merged['tools'] = @($tools.ToArray()) }
    }
    if ($null -ne $Settings.local_cli_tools) {
        $cliTools = [Collections.Generic.List[string]]::new()
        foreach ($item in @($Settings.local_cli_tools)) { if ($item -is [string] -and (Get-AgentAllCliToolNames) -contains $item -and -not $cliTools.Contains($item)) { $cliTools.Add($item) } }
        if ($cliTools.Count -gt 0) { $merged['local_cli_tools'] = @($cliTools.ToArray()) }
    }
    if ($Settings.switch_mode -is [string] -and @('switch', 'fast_fail', 'retry_then_switch', 'retry_then_end') -contains $Settings.switch_mode) { $merged['switch_mode'] = $Settings.switch_mode }
    if ($null -ne $Settings.models) {
        $models = [Collections.Generic.List[string]]::new()
        foreach ($item in @($Settings.models)) { if ($item -is [string] -and $item.Trim() -and -not $models.Contains($item.Trim())) { $models.Add($item.Trim()) } }
        $merged['models'] = @($models.ToArray())
    }
    return $merged
}

function Get-AgentSessionItem { param([hashtable]$State, [string]$TabKey)
    $sessions = $State['sessions']
    foreach ($key in @($sessions.Keys)) { if ([DateTime]::UtcNow -gt [DateTime]$sessions[$key]['expires_at']) { [void]$sessions.Remove($key) } }
    if (-not $sessions.ContainsKey($TabKey)) { return $null }
    return $sessions[$TabKey]
}

function Get-AgentSessionSettings { param([hashtable]$State, [string]$TabKey)
    $item = Get-AgentSessionItem $State $TabKey
    if ($null -eq $item) { return Merge-AgentSessionSettings $null }
    return Merge-AgentSessionSettings $item['settings']
}

function Set-AgentSessionSettings { param([hashtable]$State, [string]$TabKey, $Settings)
    $merged = Merge-AgentSessionSettings $Settings
    $normalized = @{ system_prompt = [string]$merged['system_prompt']; tools = @($merged['tools']); local_cli_tools = @($merged['local_cli_tools']); switch_mode = [string]$merged['switch_mode']; models = @($merged['models']) }
    $State['sessions'][$TabKey] = @{ settings = $normalized; expires_at = [DateTime]::UtcNow.AddDays(1) }
    return $merged
}

function Get-AgentRequestTabKey { param($Context, $Body)
    $raw = [string]$Context.Request.QueryString['tab']
    if ([string]::IsNullOrWhiteSpace($raw) -and $null -ne $Body -and $Body.PSObject.Properties['tab'] -and $Body.tab -is [string]) { $raw = [string]$Body.tab }
    if ([string]::IsNullOrWhiteSpace($raw)) {
        $referer = [string]$Context.Request.Headers['Referer']
        if ($referer -match '[?&]tab=([^&#]+)') { $raw = [Uri]::UnescapeDataString($Matches[1]) }
    }
    $raw = $raw.Trim()
    if (-not $raw) { return 'default' }
    if ($raw.Length -gt 64) { $raw = $raw.Substring(0, 64) }
    return 'tab-' + $raw
}

function Invoke-AgentModelRequest { param([object[]]$Messages, [hashtable]$Config)
    $result = @{ ok = $false; statusCode = 0; content = ''; reasoning = ''; tool_calls = @(); model = [string]$Config['model']; responseBody = ''; error = ''; usagePrompt = 0; usageCompletion = 0; usageTotal = 0; finishReason = ''; streamed = $false; systemFingerprint = '' }
    $stream = [bool]$Config['stream']; $state = @{ text = [Text.StringBuilder]::new(); reasoning = [Text.StringBuilder]::new(); tools = @{} }
    $payload = $Config['extras'].Clone(); $payload['model'] = [string]$Config['model']; $payload['messages'] = @($Messages)
    $toolDefinitions = @(Get-AgentToolDefinitions ([string[]]$Config['toolsEnabled']))
    if ($toolDefinitions.Count -gt 0) { $payload['tools'] = $toolDefinitions; $payload['tool_choice'] = 'auto' } else { $payload.Remove('tools'); $payload.Remove('tool_choice') }
    $payload['stream'] = $stream
    if ($stream) { $payload['stream_options'] = @{ include_usage = $true } }
    $result.request = $payload
    $bodyBytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-JsonText $payload 50)); $response = $null
    $consume = {
        param($chunk, [bool]$deltaMode)
        if ($null -eq $chunk) { $result.error = '模型请求失败: 模型返回内容解析失败'; return $false }
        if ($null -ne $chunk.error) { $result.error = '模型请求失败: ' + (Get-AgentErrorText $chunk.error '模型返回错误'); return $false }
        if ($chunk.id) { $Config['assistantId'] = [string]$chunk.id }
        if ($chunk.created) { $Config['created'] = [long]$chunk.created }
        if ($chunk.model) { $result.model = [string]$chunk.model; $Config['streamModel'] = [string]$chunk.model }
        if ($null -ne $chunk.system_fingerprint) { $result.systemFingerprint = [string]$chunk.system_fingerprint; $Config['systemFingerprint'] = [string]$chunk.system_fingerprint }
        if ($null -ne $chunk.usage) { $result.usagePrompt = [int]$chunk.usage.prompt_tokens; $result.usageCompletion = [int]$chunk.usage.completion_tokens; $result.usageTotal = [int]$chunk.usage.total_tokens }
        $choice = @($chunk.choices)[0]
        if ($null -eq $choice) { if ($deltaMode) { return $true }; $result.error = '模型请求失败: 模型返回内容无效'; return $false }
        if ($choice.finish_reason) { $result.finishReason = [string]$choice.finish_reason }
        $delta = if ($deltaMode) { $choice.delta } else { $choice.message }
        if ($null -eq $delta) { if ($deltaMode) { return $true }; $result.error = '模型请求失败: 模型返回内容无效'; return $false }
        $deltaReasoning = ConvertTo-AgentText $delta.reasoning_content; $deltaContent = ConvertTo-AgentText $delta.content
        if ($deltaReasoning) { [void]$state.reasoning.Append($deltaReasoning) }
        if ($deltaContent) { [void]$state.text.Append($deltaContent) }
        if ($null -ne $delta.tool_calls) {
            $toolDeltas = @($delta.tool_calls)
            for ($i = 0; $i -lt $toolDeltas.Count; $i++) {
                $toolDelta = $toolDeltas[$i]; if ($null -eq $toolDelta) { continue }
                $toolIndex = if ($null -ne $toolDelta.index) { [int]$toolDelta.index } else { $i }
                if (-not $state.tools.ContainsKey($toolIndex)) { $state.tools[$toolIndex] = @{ id = ''; name = ''; arguments = '' } }
                $entry = $state.tools[$toolIndex]; if ($toolDelta.id) { $entry.id = [string]$toolDelta.id }
                if ($null -ne $toolDelta.function) {
                    $entry.name += [string]$toolDelta.function.name; $argumentDelta = $toolDelta.function.arguments
                    if ($null -ne $argumentDelta) { $entry.arguments += $(if ($argumentDelta -is [string]) { $argumentDelta } else { ConvertTo-JsonText $argumentDelta 20 }) }
                }
            }
        }
        if ($stream -and $deltaMode -and $state.tools.Count -eq 0 -and ($deltaReasoning -or $deltaContent)) {
            $deltaOut = [ordered]@{}
            if (-not [bool]$Config['roleSent']) { $deltaOut['role'] = 'assistant'; $Config['roleSent'] = $true }
            if ($deltaReasoning) { $deltaOut['reasoning_content'] = $deltaReasoning }
            if ($deltaContent) { $deltaOut['content'] = $deltaContent }
            Write-AgentSseChunk $Config $deltaOut; $result.streamed = $true
        }
        return $true
    }
    try {
        $request = [Net.HttpWebRequest]::Create([string]$Config['chatUrl'])
        $request.Method = 'POST'; $request.Accept = $(if ($stream) { 'text/event-stream' } else { 'application/json' }); $request.UserAgent = 'MyLLMAgent/1.0'; $request.ContentType = 'application/json; charset=utf-8'; $request.ContentLength = $bodyBytes.Length
        $request.Timeout = 600000; $request.ReadWriteTimeout = $(if ($stream) { [Threading.Timeout]::Infinite } else { 600000 })
        if ($request.RequestUri.IsLoopback) { $request.Proxy = $null }
        $apiKey = [string]$Config['apiKey']; if ($apiKey) { $request.Headers.Add('Authorization', 'Bearer ' + $apiKey.Trim()) }
        $requestStream = $request.GetRequestStream(); try { $requestStream.Write($bodyBytes, 0, $bodyBytes.Length) } finally { $requestStream.Dispose() }
        $response = $request.GetResponse(); $result.statusCode = [int]$response.StatusCode
        $reader = [IO.StreamReader]::new($response.GetResponseStream(), [Text.Encoding]::UTF8, $true)
        try {
            if ((([string]$response.ContentType) -match '(?i)json')) {
                $raw = $reader.ReadToEnd(); $result.responseBody = $raw; $result.responseData = ConvertFrom-AgentJson $raw
                if (-not (& $consume (ConvertFrom-AgentJson $raw) $false)) { return $result }
            } else {
                $sawData = $false; $sawDone = $false; $rawBody = ''
                while ($null -ne ($line = $reader.ReadLine())) {
                    $rawBody += $line + "`n"
                    $line = $line.Trim(); if (-not $line.StartsWith('data:')) { continue }
                    $data = $line.Substring(5).Trim(); if (-not $data) { continue }
                    $sawData = $true; if ($data -eq '[DONE]') { $sawDone = $true; break }
                    if (-not (& $consume (ConvertFrom-AgentJson $data) $true)) { return $result }
                }
                if (-not $sawData) {
                    $fallback = ConvertFrom-AgentJson $rawBody
                    if ($null -eq $fallback) { $result.error = '模型请求失败: 上游未返回有效响应'; return $result }
                    $result.responseBody = $rawBody
                    if (-not (& $consume $fallback $false)) { return $result }
                }
                if (-not $sawDone -and -not $result.finishReason) { $result.error = '模型请求失败: 上游流已中断'; return $result }
            }
            $result.content = $state.text.ToString(); $result.reasoning = $state.reasoning.ToString(); $toolCalls = [Collections.Generic.List[object]]::new()
            foreach ($toolKey in @($state.tools.Keys | Sort-Object)) {
                $entry = $state.tools[$toolKey]; if ([string]::IsNullOrWhiteSpace([string]$entry.name)) { continue }
                $callId = [string]$entry.id; if (-not $callId) { $callId = 'call_' + [Guid]::NewGuid().ToString('N').Substring(0, 10) }
                $toolCalls.Add([ordered]@{ id = $callId; type = 'function'; function = [ordered]@{ name = [string]$entry.name; arguments = [string]$entry.arguments } })
            }
            $result.tool_calls = @($toolCalls.ToArray()); $result.ok = $true
            $logMessage = [ordered]@{ role = 'assistant'; content = $result.content }
            if ($result.reasoning) { $logMessage['reasoning_content'] = [string]$result.reasoning }
            if ($result.tool_calls.Count -gt 0) { $logMessage['tool_calls'] = $result.tool_calls }
            if ($null -eq $result.responseData) { $logResponse = [ordered]@{ id = [string]$Config['assistantId']; object = 'chat.completion'; created = [long]$Config['created']; model = [string]$result.model; choices = @([ordered]@{ index = 0; message = $logMessage; finish_reason = [string]$result.finishReason }) }; if ($result.usageTotal -gt 0) { $logResponse['usage'] = [ordered]@{ prompt_tokens = $result.usagePrompt; completion_tokens = $result.usageCompletion; total_tokens = $result.usageTotal } }; if ($result.systemFingerprint) { $logResponse['system_fingerprint'] = [string]$result.systemFingerprint }; $result.responseData = $logResponse }
            return $result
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

function Invoke-AgentTool { param([string]$Name, $Arguments, [hashtable]$Config, $AskStore = $null)
    if ($null -eq $Arguments) { $Arguments = @{} }
    $enabled = @([string[]]$Config['toolsEnabled'])
    if ($enabled.Count -gt 0 -and $enabled -notcontains $Name) { return (New-AgentToolError "工具未启用: $Name") }
    try {
        switch ($Name) {
            'read_file' { return (Read-File-Tool $Arguments $Config) }
            'write_file' { return (Write-File-Tool $Arguments $Config) }
            'run_command' { return (Invoke-RunCommand-Tool $Arguments $Config) }
            'ask_user' { return (Invoke-AskUserTool $Arguments $Config $AskStore) }
            'search_text' { return (Invoke-SearchText-Tool $Arguments $Config) }
            'replace_text' { return (Invoke-ReplaceText-Tool $Arguments $Config) }
            default { return (New-AgentToolError "未知工具: $Name") }
        }
    } catch { if ([bool]$Config['aborted']) { throw }; return (New-AgentToolError "工具 $Name 执行异常: $($_.Exception.Message)") }
}

function Invoke-AgentTurn { param([object[]]$History, [hashtable]$Config, $AskStore = $null)
    $messages = [Collections.Generic.List[object]]::new()
    foreach ($item in @($History)) { if ($null -ne $item) { $messages.Add($item) } }
    if (-not [bool]$Config['stream']) { $AskStore = $null }
    $template = if ($Config.ContainsKey('systemPrompt')) { [string]$Config['systemPrompt'] } else { Get-AgentDefaultSystemPromptText }
    $systemText = (Resolve-AgentPromptVariables $template $Config).Trim()
    $requestMessages = [Collections.Generic.List[object]]::new()
    if ($systemText) { $requestMessages.Add([ordered]@{ role = 'system'; content = $systemText }) }
    $turnMessages = [Collections.Generic.List[object]]::new(); $trace = @(); $agentRounds = [Collections.Generic.List[object]]::new(); $usagePrompt = 0; $usageCompletion = 0; $usageTotal = 0; $round = 0; $toolIndex = 0; $maxRounds = 100
    while ($true) {
        $round++
        if ($round -gt $maxRounds) { return @{ ok = $false; error = "工具调用轮数超过上限: $maxRounds 轮"; errorBody = ''; errorStatus = 502; agent = @($agentRounds.ToArray()) } }
        if ([bool]$Config['aborted']) { return @{ ok = $false; error = '客户端已断开连接'; errorBody = ''; errorStatus = 499; agent = @($agentRounds.ToArray()) } }
        $response = Invoke-AgentModelRequest -Messages (@($requestMessages.ToArray()) + @($messages.ToArray())) -Config $Config
        $agentRounds.Add([ordered]@{ request = $response.request; code = [int]$response.statusCode; response = $(if ($null -ne $response.responseData) { $response.responseData } elseif ($response.responseBody) { $response.responseBody } else { [string]$response.error }) })
        $promptTokens = [int]$response.usagePrompt; $completionTokens = [int]$response.usageCompletion; $totalTokens = [int]$response.usageTotal
        $usagePrompt += $promptTokens; $usageCompletion += $completionTokens; $usageTotal += $(if ($totalTokens -gt 0) { $totalTokens } else { $promptTokens + $completionTokens })
        if (-not [bool]$response.ok) {
            $status = [int]$response.statusCode; if ($status -lt 400) { $status = 502 }
            return @{ ok = $false; error = [string]$response.error; errorBody = [string]$response.responseBody; errorStatus = $status; agent = @($agentRounds.ToArray()) }
        }
        $modelReasoning = [string]$response.reasoning; $assistantText = [string]$response.content; $toolCalls = @($response.tool_calls)
        if ($toolCalls.Count -eq 0) {
            $finishReason = [string]$response.finishReason; if ([string]::IsNullOrWhiteSpace($finishReason)) { $finishReason = 'stop' }
            $finalMessage = [ordered]@{ role = 'assistant'; content = $assistantText }; if ($modelReasoning) { $finalMessage['reasoning_content'] = $modelReasoning }
            $turnMessages.Add($finalMessage)
            return @{ ok = $true; output = $assistantText; model = [string]$response.model; trace = @($trace); agentMessages = @($turnMessages.ToArray()); agent = @($agentRounds.ToArray()); usagePrompt = $usagePrompt; usageCompletion = $usageCompletion; usageTotal = $usageTotal; reasoning = $modelReasoning; finishReason = $finishReason; streamed = [bool]$response.streamed }
        }
        $assistantMessage = [ordered]@{ role = 'assistant'; content = $(if ($assistantText) { $assistantText } else { $null }); tool_calls = $toolCalls }
        if ($modelReasoning) { $assistantMessage['reasoning_content'] = $modelReasoning }
        $messages.Add($assistantMessage); $turnMessages.Add($assistantMessage)
        foreach ($toolCall in $toolCalls) {
            if ([bool]$Config['aborted']) { return @{ ok = $false; error = '客户端已断开连接'; errorBody = ''; errorStatus = 499; agent = @($agentRounds.ToArray()) } }
            $toolCallId = [string]$toolCall['id']; if (-not $toolCallId) { $toolCallId = 'call_' + [Guid]::NewGuid().ToString('N').Substring(0, 16) }
            $toolName = [string]$toolCall['function']['name']; $toolArguments = [string]$toolCall['function']['arguments']
            $currentIndex = $toolIndex; $toolIndex++; $argumentsTable = @{}
            $parsed = ConvertFrom-AgentJson $toolArguments
            if ($null -ne $parsed) { foreach ($property in $parsed.PSObject.Properties) { $argumentsTable[$property.Name] = $property.Value } }
            $displayArguments = if ($null -ne $parsed) { $argumentsTable } else { $toolArguments }
            Write-AgentToolEvent $Config $currentIndex $round $toolName $displayArguments $null
            $toolStarted = [DateTime]::UtcNow
            $toolResult = if ($null -ne $parsed) { Invoke-AgentTool $toolName $argumentsTable $Config $AskStore } else { New-AgentToolError '工具参数不是合法的 JSON 对象' }
            $toolResult['cost_time_ms'] = [int64](([DateTime]::UtcNow - $toolStarted).TotalMilliseconds)
            $toolMessage = [ordered]@{ role = 'tool'; tool_call_id = $toolCallId; content = (ConvertTo-JsonText $toolResult) }
            $messages.Add($toolMessage); $turnMessages.Add($toolMessage)
            $trace += [ordered]@{ round = $round; name = $toolName; arguments = $displayArguments; result = $toolResult }
            Write-AgentToolEvent $Config $currentIndex $round $toolName $displayArguments $toolResult
        }
    }
}

function Get-AgentModelConfig { param([string]$JsonPath)
    if (-not [IO.File]::Exists($JsonPath)) { return @{ ok = $false; error = 'config unavailable' } }
    if (-not $script:agentModelConfigCache) { $script:agentModelConfigCache = @{} }
    $lastWrite = [IO.File]::GetLastWriteTime($JsonPath)
    $cached = $script:agentModelConfigCache[$JsonPath]
    if ($null -ne $cached -and $cached.LastWrite -eq $lastWrite) { return $cached.Data }
    try {
        $options = @()
        foreach ($item in @(([IO.File]::ReadAllText($JsonPath, [Text.Encoding]::UTF8) | ConvertFrom-Json).models)) {
            if ($null -eq $item -or ($item.supportsToolCall -is [bool] -and -not $item.supportsToolCall)) { continue }
            $modelId = ([string]$item.id).Trim(); $chatUrl = [regex]::Replace(([string]$item.url).Trim().TrimEnd('/'), '(?i)/models$', '')
            if (-not $modelId -or $chatUrl -notmatch '(?i)^https?://') { continue }
            if ($chatUrl -notmatch '(?i)/chat/completions$') { if ($chatUrl -notmatch '(?i)/v\d+[a-z0-9.]*$') { $chatUrl += '/v1' }; $chatUrl += '/chat/completions' }
            $name = [string]$item.name; if (-not $name) { $name = [string]$item.vendor }
            $options += @{ id = $modelId; name = $name; vendor = [string]$item.vendor; chatUrl = $chatUrl; apiKey = [string]$item.apiKey; desc = [string]$item.desc }
        }
        $result = if ($options.Count -eq 0) { @{ ok = $false; error = 'config invalid' } } else { @{ ok = $true; options = $options } }
        $script:agentModelConfigCache[$JsonPath] = @{ LastWrite = $lastWrite; Data = $result }
        return $result
    } catch { return @{ ok = $false; error = 'config invalid' } }
}

function Get-AgentModelEntry { param([hashtable]$State, [string]$ModelId)
    $config = Get-AgentModelConfig ([string]$State['modelsJsonPath'])
    if (-not [bool]$config['ok']) { return @{ ok = $false; status = 500; error = [string]$config['error'] } }
    $pool = @($config['options'] | Where-Object { [string]$_.id -eq $ModelId })
    if ($pool.Count -eq 0) { return @{ ok = $false; status = 404; error = 'model not found' } }
    return @{ ok = $true; status = 200; entry = (Get-Random -InputObject $pool) }
}

function Read-AgentHttpBody { param($Context)
    $reader = [IO.StreamReader]::new($Context.Request.InputStream, [Text.Encoding]::UTF8)
    try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
}

function Read-AgentHttpRequestBytes { param($Context)
    $stream = $Context.Request.InputStream; $length = [int]$Context.Request.ContentLength64
    if ($length -le 0) { return [byte[]]::new(0) }
    $buffer = [byte[]]::new($length); $offset = 0
    while ($offset -lt $length) { $read = $stream.Read($buffer, $offset, $length - $offset); if ($read -le 0) { break }; $offset += $read }
    if ($offset -lt $length) { $result = [byte[]]::new($offset); [Array]::Copy($buffer, $result, $offset); return $result }
    return $buffer
}

function Find-Bytes { param([byte[]]$Haystack, [byte[]]$Needle, [int]$Start = 0)
    if ($Needle.Length -eq 0 -or $Haystack.Length -lt $Needle.Length) { return -1 }
    for ($i = $Start; $i -le $Haystack.Length - $Needle.Length; $i++) { $match = $true; for ($j = 0; $j -lt $Needle.Length; $j++) { if ($Haystack[$i + $j] -ne $Needle[$j]) { $match = $false; break } }; if ($match) { return $i } }
    return -1
}

function Get-AgentMultipartFile { param([byte[]]$Body, [string]$Boundary, [string]$FieldName)
    $delimiter = [Text.Encoding]::ASCII.GetBytes("--" + $Boundary)
    $headerMarker = [Text.Encoding]::ASCII.GetBytes("Content-Disposition: form-data; name=`"" + $FieldName + "`"; filename=`"")
    $headerEnd = [Text.Encoding]::ASCII.GetBytes([char]13 + [char]10 + [char]13 + [char]10)
    $headerStart = Find-Bytes $Body $headerMarker
    if ($headerStart -lt 0) { return $null }
    $nameStart = $headerStart + $headerMarker.Length; $nameEnd = $nameStart
    while ($nameEnd -lt $Body.Length -and $Body[$nameEnd] -ne 0x22) { $nameEnd++ }
    $fileName = [Text.Encoding]::UTF8.GetString($Body, $nameStart, $nameEnd - $nameStart)
    $headerEndPos = Find-Bytes $Body $headerEnd $nameEnd
    if ($headerEndPos -lt 0) { return $null }
    $fileStart = $headerEndPos + $headerEnd.Length; $fileEnd = Find-Bytes $Body $delimiter $fileStart
    if ($fileEnd -lt 0) { return $null }
    $contentEnd = $fileEnd
    if ($contentEnd -ge 2 -and $Body[$contentEnd - 2] -eq 0x0D -and $Body[$contentEnd - 1] -eq 0x0A) { $contentEnd -= 2 }
    $fileData = [byte[]]::new($contentEnd - $fileStart); [Array]::Copy($Body, $fileStart, $fileData, 0, $fileData.Length)
    return @{ Name = $fileName; Data = $fileData }
}

function Sanitize-AgentDownloadName { param([string]$Name, [string]$Fallback)
    $clean = [regex]::Replace($Name, '[\x00-\x1F\x7F]', ''); $clean = $clean.Replace('/', '_').Replace('\', '_').Trim()
    if (-not $clean -or $clean -eq '.' -or $clean -eq '..') { return $Fallback }
    if ($clean.Length -gt 200) { $clean = $clean.Substring(0, 200) }
    return $clean
}

function Send-AgentHttpBytes { param($Context, [int]$StatusCode, [string]$ContentType, [byte[]]$Bytes, $ExtraHeaders = $null)
    $response = $Context.Response
    $response.StatusCode = $StatusCode; $response.ContentType = $ContentType; $response.ContentLength64 = $Bytes.Length; $response.Headers['Cache-Control'] = 'no-store'
    if ($null -ne $ExtraHeaders) { foreach ($key in $ExtraHeaders.Keys) { $response.Headers[$key] = [string]$ExtraHeaders[$key] } }
    $response.OutputStream.Write($Bytes, 0, $Bytes.Length); $response.OutputStream.Flush(); $response.Close()
}

function Send-AgentHttpJson { param($Context, [int]$StatusCode, $Data) Send-AgentHttpBytes $Context $StatusCode 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes((ConvertTo-JsonText $Data 30))) }

function Send-AgentHttpError { param($Context, [int]$StatusCode, [string]$Message) Send-AgentHttpJson $Context $StatusCode ([ordered]@{ error = [ordered]@{ message = $Message; type = $Message; code = $Message; param = $Message } }) }

function Send-AgentStaticFile { param($Context, [string]$FilePath, [string]$ContentType, $ExtraHeaders = $null)
    if ([string]::IsNullOrEmpty($FilePath) -or -not [IO.File]::Exists($FilePath)) { Send-AgentHttpError $Context 404 'not found'; return }
    $response = $Context.Response
    try {
        $response.StatusCode = 200; $response.ContentType = $ContentType; $response.ContentLength64 = [int64]([IO.FileInfo]::new($FilePath).Length); $response.Headers['Cache-Control'] = 'no-store'
        if ($null -ne $ExtraHeaders) { foreach ($key in $ExtraHeaders.Keys) { $response.Headers[$key] = [string]$ExtraHeaders[$key] } }
        $fileStream = [IO.FileStream]::new($FilePath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
        try {
            $buffer = [byte[]]::new(65536)
            while (($read = $fileStream.Read($buffer, 0, $buffer.Length)) -gt 0) { $response.OutputStream.Write($buffer, 0, $read) }
            $response.OutputStream.Flush()
        } finally { $fileStream.Dispose() }
        $response.Close()
    } catch { try { $response.Close() } catch { } }
}

function Add-AgentLogRecord { param([hashtable]$State, $Request, [int]$StatusCode, $Response, $Agent = $null)
    try {
        $records = $State['logRecords']
        [void]$records.Add((ConvertTo-JsonText ([ordered]@{ timestamp = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss'); request = $Request; agent = $Agent; code = $StatusCode; response = $Response })))
        while ($records.Count -gt 100) { $records.RemoveAt(0) }
    } catch { }
}

function Send-AgentChatError { param($Context, [hashtable]$State, $Request, [int]$StatusCode, [string]$Message)
    Add-AgentLogRecord $State $Request $StatusCode $Message; Send-AgentHttpError $Context $StatusCode $Message
}

function Invoke-AgentServerModels { param($Context, [hashtable]$State, $ModelId = $null)
    if ($null -ne $ModelId) {
        $modelResult = Get-AgentModelEntry $State ([string]$ModelId)
        if (-not [bool]$modelResult['ok']) { Send-AgentHttpError $Context ([int]$modelResult['status']) ([string]$modelResult['error']); return }
        $entry = $modelResult['entry']
        Send-AgentHttpJson $Context 200 ([ordered]@{ id = [string]$entry.id; object = 'model'; created = 0; owned_by = [string]$entry.name; name = [string]$entry.name; vendor = [string]$entry.vendor; desc = [string]$entry.desc })
        return
    }
    $config = Get-AgentModelConfig ([string]$State['modelsJsonPath'])
    if (-not [bool]$config['ok']) { Send-AgentHttpError $Context 500 ([string]$config['error']); return }
    $defaultId = [string]$State['defaultModel']; $data = @(); $seen = @{}
    foreach ($option in @($config['options'])) {
        $id = [string]$option.id; if ($seen.ContainsKey($id)) { continue }
        $seen[$id] = $true; $entry = [ordered]@{ id = $id; object = 'model'; created = 0; owned_by = [string]$option.name }
        if ($defaultId -and $id -eq $defaultId) { $data = @($entry) + $data } else { $data += $entry }
    }
    Send-AgentHttpJson $Context 200 ([ordered]@{ object = 'list'; data = @($data) })
}

function Remove-ExpiredAgentAsks { param([hashtable]$State)
    try {
        $now = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        foreach ($key in @($State['asks'].Keys)) {
            $slot = $State['asks'][$key]
            if ($null -eq $slot -or ($now - [long]$slot['createdAt']) -gt ([int]$slot['timeoutSeconds'] + 300)) { [void]$State['asks'].Remove($key) }
        }
    } catch { }
}

function Invoke-AgentServerAskAnswer { param($Context, [hashtable]$State)
    $request = ConvertFrom-AgentJson (Read-AgentHttpBody $Context)
    if ($null -eq $request) { Send-AgentHttpError $Context 400 'request invalid'; return }
    $askId = [string]$request.id
    if ($askId -notmatch '^[a-f0-9]{64}$') { Send-AgentHttpError $Context 400 'id invalid'; return }
    Remove-ExpiredAgentAsks $State
    if (-not $State['asks'].ContainsKey($askId)) { Send-AgentHttpError $Context 404 'ask not found'; return }
    $slot = $State['asks'][$askId]
    if ([bool]$slot['answered']) { Send-AgentHttpError $Context 409 'ask already answered'; return }
    if ([bool]$slot['cancelled']) { Send-AgentHttpError $Context 409 'ask already cancelled'; return }
    if ([string]$request.action -eq 'cancel') { $slot['cancelled'] = $true; Send-AgentHttpJson $Context 200 ([ordered]@{ ok = $true; id = $askId; cancelled = $true }); return }
    if (([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$slot['createdAt']) -gt [int]$slot['timeoutSeconds']) { Send-AgentHttpError $Context 410 '已超时'; return }
    $slot['answer'] = if ($null -eq $request.answer) { '' } else { ([string]$request.answer).Trim() }; $slot['answered'] = $true
    Send-AgentHttpJson $Context 200 ([ordered]@{ ok = $true; id = $askId })
}

function New-AgentSettingsJson { param($Settings, [switch]$WithDefault)
    $obj = [ordered]@{ system_prompt = [string]$Settings['system_prompt']; tools = @($Settings['tools']); local_cli_tools = @($Settings['local_cli_tools']); switch_mode = [string]$Settings['switch_mode']; models = @($Settings['models']) }
    if ($WithDefault) { $obj['default_system_prompt'] = (Get-AgentDefaultSystemPromptText) }
    return $obj
}

function Invoke-AgentServerSettingsGet { param($Context, [hashtable]$State)
    try { Send-AgentHttpJson $Context 200 (New-AgentSettingsJson (Get-AgentSessionSettings $State (Get-AgentRequestTabKey $Context $null)) -WithDefault) }
    catch { Send-AgentHttpError $Context 500 'settings read failed' }
}

function Invoke-AgentServerSettingsSet { param($Context, [hashtable]$State)
    try {
        $request = ConvertFrom-AgentJson (Read-AgentHttpBody $Context)
        if ($null -eq $request) { Send-AgentHttpError $Context 400 'request invalid'; return }
        Send-AgentHttpJson $Context 200 (New-AgentSettingsJson (Set-AgentSessionSettings $State (Get-AgentRequestTabKey $Context $request) $request))
    } catch { Send-AgentHttpError $Context 500 'settings write failed' }
}

function Invoke-AgentServerChat { param($Context, [hashtable]$State)
    $rawBody = Read-AgentHttpBody $Context; $request = ConvertFrom-AgentJson $rawBody
    if ($null -eq $request) { Send-AgentChatError $Context $State $rawBody 400 'request invalid'; return }
    Remove-ExpiredAgentAsks $State
    $history = [Collections.Generic.List[object]]::new()
    foreach ($item in @($request.messages)) { if ($null -ne $item -and -not [string]::IsNullOrWhiteSpace([string]$item.role)) { $history.Add($item) } }
    if ($history.Count -eq 0) { Send-AgentChatError $Context $State $request 400 'messages invalid'; return }
    $modelId = [string]$request.model
    if ([string]::IsNullOrWhiteSpace($modelId)) { Send-AgentChatError $Context $State $request 400 'model required'; return }
    $modelResult = Get-AgentModelEntry $State $modelId
    if (-not [bool]$modelResult['ok']) { Send-AgentChatError $Context $State $request ([int]$modelResult['status']) ([string]$modelResult['error']); return }
    $model = $modelResult['entry']; $extras = @{}
    foreach ($property in $request.PSObject.Properties) { if ($property.Name -notin @('model', 'messages', 'stream', 'stream_options', 'tools', 'tool_choice', 'tab')) { $extras[$property.Name] = $property.Value } }
    $streamRequest = [bool]$request.stream
    $session = Get-AgentSessionSettings $State (Get-AgentRequestTabKey $Context $request)
    $config = @{
        chatUrl = [string]$model.chatUrl; apiKey = [string]$model.apiKey; model = [string]$model.id; workingDirectory = [string]$State['workingDirectory']
        systemPrompt = [string]$session['system_prompt']; toolsEnabled = @([string[]]$session['tools']); cliTools = @([string[]]$session['local_cli_tools'])
        extras = $extras; context = $Context; stream = $streamRequest; aborted = $false; state = $State
        sseStarted = $false; output = $null; assistantId = 'chatcmpl-' + [Guid]::NewGuid().ToString('N').Substring(0, 20); created = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds(); streamModel = [string]$model.id; roleSent = $false; lastWrite = [DateTime]::UtcNow
    }
    try { $turn = Invoke-AgentTurn -History @($history.ToArray()) -Config $config -AskStore $State['asks'] }
    catch {
        if ([bool]$config['aborted']) { Add-AgentLogRecord $State $request 499 'client aborted'; try { $Context.Response.Close() } catch { }; return }
        $turn = @{ ok = $false; error = ('Agent 执行异常: ' + $_.Exception.Message); errorBody = ''; errorStatus = 500; agent = @() }
    }
    if (-not [bool]$turn['ok']) {
        $message = [string]$turn['error']; if ([string]::IsNullOrWhiteSpace($message)) { $message = '未知错误' }
        $status = [int]$turn['errorStatus']; if ($status -lt 400) { $status = 502 }
        $errorBody = [string]$turn['errorBody']; if ([string]::IsNullOrWhiteSpace($errorBody)) { $errorBody = $message }
        Add-AgentLogRecord $State $request $status $errorBody @($turn['agent'])
        try {
            if ([bool]$config['sseStarted']) { Write-AgentSseEvent $config ([ordered]@{ type = 'agent_error'; status = $status; body = $errorBody }); Write-AgentSseRaw $config "data: [DONE]`n`n"; $Context.Response.Close() }
            elseif ($errorBody.TrimStart().StartsWith('{')) { Send-AgentHttpBytes $Context $status 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes($errorBody)) }
            else { Send-AgentHttpError $Context $status $message }
        } catch { try { $Context.Response.Close() } catch { } }
        return
    }
    $resultModel = [string]$turn['model']; $answer = [string]$turn['output']; $reasoning = [string]$turn['reasoning']; $finishReason = [string]$turn['finishReason']
    $usagePrompt = [int]$turn['usagePrompt']; $usageCompletion = [int]$turn['usageCompletion']; $usageTotal = [int]$turn['usageTotal']
    $usage = $null; if ($usageTotal -gt 0) { $usage = [ordered]@{ prompt_tokens = $usagePrompt; completion_tokens = $usageCompletion; total_tokens = $usageTotal } }
    $message = [ordered]@{ role = 'assistant'; content = $answer }; if ($reasoning) { $message['reasoning_content'] = $reasoning }
    $trace = @($turn['trace']); $agentMessages = @($turn['agentMessages'])
    $responseObject = [ordered]@{ id = [string]$config['assistantId']; object = 'chat.completion'; created = [long]$config['created']; model = $resultModel; choices = @([ordered]@{ index = 0; message = $message; finish_reason = $finishReason }) }
    if ($null -ne $usage) { $responseObject['usage'] = $usage }
    if ($config.ContainsKey('systemFingerprint') -and $config['systemFingerprint']) { $responseObject['system_fingerprint'] = [string]$config['systemFingerprint'] }
    $responseObject['agent_trace'] = $trace; $responseObject['agent_messages'] = $agentMessages
    Add-AgentLogRecord $State $request 200 $responseObject @($turn['agent'])
    try {
        if (-not $streamRequest) { Send-AgentHttpJson $Context 200 $responseObject; return }
        if (-not [bool]$turn['streamed']) { Write-AgentSseChunk $config $message $null $trace $agentMessages }
        Write-AgentSseChunk $config @{} $finishReason $trace $agentMessages
        if ($null -ne $usage) { Write-AgentSseChunk $config $null $null $null $null $usage }
        Write-AgentSseRaw $config "data: [DONE]`n`n"; $Context.Response.Close()
    } catch { try { $Context.Response.Close() } catch { } }
}

function Invoke-AgentServerUpload { param($Context, [hashtable]$State)
    $request = $Context.Request; $contentType = [string]$request.ContentType
    if ($contentType -notmatch '^multipart/form-data;\s*boundary="?([^";]+)"?') { Send-AgentHttpError $Context 400 'content type must be multipart/form-data'; return }
    $boundary = $Matches[1].Trim('"')
    $bodyBytes = Read-AgentHttpRequestBytes $Context
    $filePart = Get-AgentMultipartFile $bodyBytes $boundary 'file'
    if ($null -eq $filePart -or $filePart.Data.Length -eq 0) { Send-AgentHttpError $Context 400 'file required'; return }
    $token = [Guid]::NewGuid().ToString('N')
    $downloadRoot = [IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetTempPath(), 'my-llm-agent-downloads'))
    $subdir = [IO.Path]::Combine($downloadRoot, $token); [void][IO.Directory]::CreateDirectory($subdir)
    $safeName = Sanitize-AgentDownloadName $filePart.Name $token
    $filePath = [IO.Path]::Combine($subdir, $safeName)
    try { [IO.File]::WriteAllBytes($filePath, $filePart.Data) } catch { Send-AgentHttpError $Context 500 'save failed'; return }
    $baseUrl = ''
    try { $baseUrl = [string]$request.Url.GetLeftPart([UriPartial]::Authority) } catch { }
    $downloadUrl = $baseUrl + '/api/v1/files/' + $token + '/' + [Uri]::EscapeDataString($safeName)
    Send-AgentHttpJson $Context 200 ([ordered]@{ name = $safeName; path = $filePath; size_bytes = [int64]$filePart.Data.Length; download_url = $downloadUrl })
}

function Invoke-AgentServerRequest { param($Context, [hashtable]$State, [string]$WebRoot)
    try {
        $request = $Context.Request; $method = $request.HttpMethod; $path = $request.Url.AbsolutePath
        if ($method -eq 'POST') {
            if ($path -eq '/api/v1/chat/completions') { Invoke-AgentServerChat $Context $State }
            elseif ($path -eq '/api/v1/files/upload') { Invoke-AgentServerUpload $Context $State }
            elseif ($path -eq '/api/v1/ask_user/answer') { Invoke-AgentServerAskAnswer $Context $State }
            elseif ($path -eq '/api/v1/settings/set') { Invoke-AgentServerSettingsSet $Context $State }
            else { Send-AgentHttpError $Context 404 'not found' }
            return
        }
        if ($method -ne 'GET') { $Context.Response.AddHeader('Allow', 'GET, POST'); Send-AgentHttpError $Context 405 'method not allowed'; return }
        if ($path -eq '/') { Send-AgentStaticFile $Context ([IO.Path]::Combine($WebRoot, 'index.html')) 'text/html; charset=utf-8'; return }
        if ($path -eq '/api/index.html') { Send-AgentStaticFile $Context ([IO.Path]::Combine($WebRoot, 'api.html')) 'text/html; charset=utf-8'; return }
        if ($path.StartsWith('/vendor/')) {
            $fileName = $path.Substring(8)
            if (-not $fileName -or $fileName -match '[\\/]|\.\.') { Send-AgentHttpError $Context 404 'not found'; return }
            $contentType = if ($fileName.EndsWith('.js')) { 'application/javascript; charset=utf-8' } elseif ($fileName.EndsWith('.css')) { 'text/css; charset=utf-8' } else { 'application/octet-stream' }
            Send-AgentStaticFile $Context ([IO.Path]::Combine($WebRoot, 'vendor', $fileName)) $contentType; return
        }
        if ($path -match '^/api/v1/files/([a-f0-9]{8,128})/([^/\\]+)$') {
            $fileName = [Uri]::UnescapeDataString($Matches[2])
            $fileName = [regex]::Replace($fileName, '[\x00-\x1F\x7F]', '').Trim()
            if (-not $fileName -or $fileName -eq '.' -or $fileName -eq '..' -or $fileName -match '\.\.') { Send-AgentHttpError $Context 404 'not found'; return }
            if ($fileName.Length -gt 200) { $fileName = $fileName.Substring(0, 200) }
            $downloadRoot = [IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetTempPath(), 'my-llm-agent-downloads'))
            $filePath = [IO.Path]::GetFullPath([IO.Path]::Combine($downloadRoot, $Matches[1], $fileName))
            if (-not $filePath.StartsWith($downloadRoot + '\', [StringComparison]::OrdinalIgnoreCase) -or -not [IO.File]::Exists($filePath)) { Send-AgentHttpError $Context 404 'not found'; return }
            $asciiName = [regex]::Replace($fileName, '[^\x20-\x7E]', '_')
            $disposition = "attachment; filename=`"$asciiName`"; filename*=UTF-8''$([Uri]::EscapeDataString($fileName))"
            Send-AgentStaticFile $Context $filePath 'application/octet-stream' @{ 'Content-Disposition' = $disposition; 'X-Content-Type-Options' = 'nosniff'; 'Content-Security-Policy' = 'sandbox' }; return
        }
        if ($path -eq '/api/v1/settings/get') { Invoke-AgentServerSettingsGet $Context $State; return }
        if ($path -eq '/api/v1/local-cli-tools') {
            $rawTools = [string]$Context.Request.QueryString['tools']
            $toolParam = $null
            if (-not [string]::IsNullOrWhiteSpace($rawTools)) { $toolParam = @($rawTools -split ',' | Where-Object { $_.Trim() }) }
            Send-AgentHttpJson $Context 200 (Get-AgentLocalCliTools $State $toolParam); return
        }
        if ($path.StartsWith('/api/v1/models/')) { Invoke-AgentServerModels $Context $State ([Uri]::UnescapeDataString($path.Substring(15))); return }
        if ($path -eq '/api/v1/log/view') { Send-AgentHttpBytes $Context 200 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes('[' + (@($State['logRecords'].ToArray()) -join ',') + ']')); return }
        if ($path -eq '/api/v1/log/clear') { $State['logRecords'].Clear(); Send-AgentHttpBytes $Context 200 'text/plain; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes('clear ok')); return }
        if ($path -eq '/api/v1' -or $path -eq '/api/v1/' -or $path -eq '/api/v1/models') { Invoke-AgentServerModels $Context $State; return }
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
    $width = [Math]::Max(140, [Math]::Min(200, [int](($script:agentTabStrip.ClientSize.Width - $script:agentAddButton.Width - 18) / [Math]::Max(1, $count)) - 6))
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
    $button = [Windows.Forms.Button]::new(); $button.Size = [Drawing.Size]::new(200, 46); $button.Margin = [Windows.Forms.Padding]::new(0, 0, 6, 0); $button.TabStop = $false
    $button.FlatStyle = [Windows.Forms.FlatStyle]::Flat; $button.FlatAppearance.BorderSize = 0; $button.UseVisualStyleBackColor = $false
    $button.BackColor = [Drawing.Color]::White; $button.FlatAppearance.MouseOverBackColor = [Drawing.Color]::White; $button.FlatAppearance.MouseDownBackColor = [Drawing.Color]::White; $button.Cursor = [Windows.Forms.Cursors]::Hand
    $view = [Microsoft.Web.WebView2.WinForms.WebView2]::new(); $view.Dock = [Windows.Forms.DockStyle]::Fill; $view.Visible = $false
    $tab = @{ Id = $tabId; Title = "会话 $tabId"; Button = $button; View = $view; Model = $preferredModel; Url = $pageUrl; Hover = $false; Closable = $false }
    $button.Tag = $tab; $view.Tag = $tab
    $button.Add_Paint({ param($sender, $e)
        $tab = $sender.Tag; $active = ($script:agentActiveTab -eq $tab); $g = $e.Graphics; $w = $sender.Width; $h = $sender.Height
        $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $path = [Drawing.Drawing2D.GraphicsPath]::new(); $d = $h - 1; $rect = [Drawing.Rectangle]::new(0, 0, $w - 1, $h - 1)
        $path.AddArc($rect.X, $rect.Y, $d, $d, 180, 90); $path.AddArc($rect.Right - $d, $rect.Y, $d, $d, 270, 90)
        $path.AddArc($rect.Right - $d, $rect.Bottom - $d, $d, $d, 0, 90); $path.AddArc($rect.X, $rect.Bottom - $d, $d, $d, 90, 90); $path.CloseFigure()
        $back = if ($active) { [Drawing.Color]::FromArgb(243, 239, 255) } elseif ([bool]$tab['Hover']) { [Drawing.Color]::FromArgb(243, 244, 246) } else { [Drawing.Color]::White }
        $brush = [Drawing.SolidBrush]::new($back); $g.FillPath($brush, $path); $brush.Dispose()
        if ($active) { $pen = [Drawing.Pen]::new([Drawing.Color]::FromArgb(217, 208, 247), 1); $g.DrawPath($pen, $path); $pen.Dispose() }
        $path.Dispose()
        $flags = [Windows.Forms.TextFormatFlags]::VerticalCenter -bor [Windows.Forms.TextFormatFlags]::NoPrefix
        $fore = if ($active) { [Drawing.Color]::FromArgb(91, 63, 166) } else { [Drawing.Color]::FromArgb(89, 99, 110) }
        $font = if ($active) { $script:agentTabFontBold } else { $script:agentTabFont }
        [Windows.Forms.TextRenderer]::DrawText($g, [string]$tab['Title'], $font, [Drawing.Rectangle]::new(12, 0, $w - 42, $h), $fore, $flags)
        if ([bool]$tab['Closable']) { [Windows.Forms.TextRenderer]::DrawText($g, '×', $script:agentTabFont, [Drawing.Rectangle]::new($w - 30, 0, 22, $h), [Drawing.Color]::FromArgb(140, 149, 159), ($flags -bor [Windows.Forms.TextFormatFlags]::HorizontalCenter)) }
    })
    $button.Add_MouseDown({ param($sender, $e)
        if ($e.Button -ne [Windows.Forms.MouseButtons]::Left) { return }
        if ([bool]$sender.Tag['Closable'] -and $e.X -ge ($sender.Width - 30)) { Close-AgentTab $sender.Tag; return }
        Show-AgentTab $sender.Tag
        try { $sender.Tag['View'].Focus() } catch { }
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
    $script:agentContentPanel.Controls.Add($view); Show-AgentTab $tab; Update-AgentTabs; try { $view.Focus() } catch { }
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
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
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
    $dpiAware = $false
    try { $dpiAware = [AgentNative]::SetProcessDpiAwarenessContext([IntPtr](-4)) } catch { }
    if (-not $dpiAware) { [void][AgentNative]::SetProcessDPIAware() }
} catch { Stop-MyLLMAgent $_ }

$scriptDirectory = $PSScriptRoot
$modelsJsonPath = if ([string]::IsNullOrWhiteSpace($ModelsJson)) { [IO.Path]::Combine([Environment]::GetFolderPath('UserProfile'), '.codebuddy', 'models.json') } else { Resolve-AgentPath $ModelsJson $scriptDirectory }
$workingDirText = Resolve-AgentPath $WorkingDirectory $scriptDirectory
if (-not $workingDirText -or -not [IO.Directory]::Exists($workingDirText)) { $workingDirText = $scriptDirectory }
$webRoot = [IO.Path]::Combine($scriptDirectory, 'web')
$serverState = [hashtable]::Synchronized(@{
    modelsJsonPath = $modelsJsonPath; defaultModel = $Model.Trim(); workingDirectory = $workingDirText
    asks = [hashtable]::Synchronized(@{}); sessions = [hashtable]::Synchronized(@{}); logRecords = [Collections.ArrayList]::Synchronized([Collections.ArrayList]::new())
})
$server = $null; $mainForm = $null
try { $server = Start-AgentServer -ScriptPath $PSCommandPath -WebRoot $webRoot -State $serverState } catch { Stop-MyLLMAgent $_ }

try {
    $webViewDir = [IO.Path]::Combine($scriptDirectory, 'webview2')
    Add-Type -Path ([IO.Path]::Combine($webViewDir, 'Microsoft.Web.WebView2.Core.dll'))
    Add-Type -Path ([IO.Path]::Combine($webViewDir, 'Microsoft.Web.WebView2.WinForms.dll'))
    $webViewArch = switch ([Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString()) { 'X86' { 'x86' } 'Arm64' { 'arm64' } default { 'x64' } }
    $env:PATH = [IO.Path]::Combine($webViewDir, $webViewArch) + ';' + $env:PATH

    $screenBounds = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $scale = [Math]::Min($screenBounds.Width / 1920.0, $screenBounds.Height / 1080.0); if ($scale -lt 1) { $scale = 1.0 }
    $windowWidth = [int][Math]::Round(600 * $scale); $windowHeight = [int][Math]::Round($windowWidth * 4 / 3)
    $mainForm = [Windows.Forms.Form]::new(); $mainForm.Text = 'MyLLMAgent'; $mainForm.AutoScaleMode = [Windows.Forms.AutoScaleMode]::None; $mainForm.Size = [Drawing.Size]::new($windowWidth, $windowHeight); $mainForm.MinimumSize = [Drawing.Size]::new($windowWidth, $windowHeight)
    $mainForm.StartPosition = [Windows.Forms.FormStartPosition]::CenterScreen; $mainForm.BackColor = [Drawing.Color]::FromArgb(250, 250, 250)
    $script:agentMainForm = $mainForm; $script:agentBaseUrl = [string]$server.BaseUrl; $script:agentTabs = [Collections.Generic.List[object]]::new(); $script:agentActiveTab = $null; $script:agentTabCounter = 0
    $script:agentWebViewUserData = [IO.Path]::Combine([Environment]::GetFolderPath('LocalApplicationData'), 'MyLLMAgent', 'WebView2'); [void][IO.Directory]::CreateDirectory($script:agentWebViewUserData); $script:agentWebViewEnv = $null
    $script:agentScale = $scale
    $script:agentTabFont = [Drawing.Font]::new('Microsoft YaHei UI', [single]20, [Drawing.GraphicsUnit]::Pixel); $script:agentTabFontBold = [Drawing.Font]::new('Microsoft YaHei UI', [single]20, [Drawing.FontStyle]::Bold, [Drawing.GraphicsUnit]::Pixel); $script:agentAddFont = [Drawing.Font]::new('Microsoft YaHei UI', [single]20, [Drawing.GraphicsUnit]::Pixel)

    $script:agentTabStrip = [Windows.Forms.FlowLayoutPanel]::new(); $script:agentTabStrip.Dock = [Windows.Forms.DockStyle]::Fill; $script:agentTabStrip.Margin = [Windows.Forms.Padding]::new(0); $script:agentTabStrip.WrapContents = $false
    $script:agentTabStrip.Padding = [Windows.Forms.Padding]::new(4, 3, 4, 3); $script:agentTabStrip.BackColor = [Drawing.Color]::White
    $script:agentTabStrip.Add_Paint({ param($sender, $e) $pen = [Drawing.Pen]::new([Drawing.Color]::FromArgb(230, 233, 239), 1); $e.Graphics.DrawLine($pen, 0, $sender.Height - 1, $sender.Width, $sender.Height - 1); $pen.Dispose() })
    $script:agentTabStrip.Add_Resize({ param($sender, $e) Update-AgentTabs })
    $script:agentAddButton = [Windows.Forms.Button]::new(); $script:agentAddButton.Text = '+'; $script:agentAddButton.Size = [Drawing.Size]::new(46, 46); $script:agentAddButton.Margin = [Windows.Forms.Padding]::new(2, 0, 0, 0); $script:agentAddButton.TabStop = $false
    $script:agentAddButton.FlatStyle = [Windows.Forms.FlatStyle]::Flat; $script:agentAddButton.FlatAppearance.BorderSize = 0; $script:agentAddButton.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb(243, 244, 246); $script:agentAddButton.UseVisualStyleBackColor = $false
    $script:agentAddButton.BackColor = [Drawing.Color]::White; $script:agentAddButton.ForeColor = [Drawing.Color]::FromArgb(89, 99, 110); $script:agentAddButton.Font = $script:agentAddFont; $script:agentAddButton.Cursor = [Windows.Forms.Cursors]::Hand
    $script:agentAddButton.Add_Click({ param($sender, $e) Add-AgentTab }); $script:agentTabStrip.Controls.Add($script:agentAddButton)

    $script:agentContentPanel = [Windows.Forms.Panel]::new(); $script:agentContentPanel.Dock = [Windows.Forms.DockStyle]::Fill; $script:agentContentPanel.Margin = [Windows.Forms.Padding]::new(0)
    $layout = [Windows.Forms.TableLayoutPanel]::new(); $layout.Dock = [Windows.Forms.DockStyle]::Fill; $layout.ColumnCount = 1; $layout.RowCount = 2
    [void]$layout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new([Windows.Forms.SizeType]::Percent, 100)); [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new([Windows.Forms.SizeType]::Absolute, 52)); [void]$layout.RowStyles.Add([Windows.Forms.RowStyle]::new([Windows.Forms.SizeType]::Percent, 100))
    $layout.Controls.Add($script:agentTabStrip, 0, 0); $layout.Controls.Add($script:agentContentPanel, 0, 1); $mainForm.Controls.Add($layout)
    $mainForm.Add_Shown({ param($sender, $e)
        try { $script:agentWebViewEnv = [Microsoft.Web.WebView2.Core.CoreWebView2Environment]::CreateAsync($null, $script:agentWebViewUserData).GetAwaiter().GetResult(); Add-AgentTab }
        catch { Show-AgentFatalDialog $script:agentMainForm ('WebView2 初始化失败: ' + $_.Exception.Message) }
    })
} catch { Stop-MyLLMAgent $_ }

try { [Windows.Forms.Application]::Run($mainForm) } catch { Stop-MyLLMAgent $_ }
Stop-AgentServer $server
try { if ($null -ne $mainForm) { $mainForm.Dispose() } } catch { }
