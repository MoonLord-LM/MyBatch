# MyLLMAgent 本地 Agent（WebView2 界面）；配置：%USERPROFILE%\.codebuddy\models.json；参数：-ModelsJson / -WorkingDirectory / -Model

param(
    [string]$Model = '',
    [string]$WorkingDirectory = '',
    [string]$ModelsJson = ''
)

function Stop-MyLLMAgent {
    param($ErrorRecord)
    Write-Host "[ Error ] $($ErrorRecord.Exception.Message)"
    if ($ErrorRecord.InvocationInfo) { Write-Host "[ Error ] $($ErrorRecord.InvocationInfo.PositionMessage.Trim())" }
    pause
    exit 1
}

function Use-TextValue {
    param([string]$Value, [string]$Fallback)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $Fallback }
    return $Value.Trim()
}

function Get-AgentEngineFunctions {
    $tokens = $null
    $parseErrors = $null
    $scriptAst = [System.Management.Automation.Language.Parser]::ParseFile($PSCommandPath, [ref]$tokens, [ref]$parseErrors)
    return @($scriptAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true))
}

function New-AgentSessionState {
    param($Functions)
    $sessionState = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    foreach ($functionAst in $Functions) {
        $bodyText = $functionAst.Body.Extent.Text.Trim()
        $sessionState.Commands.Add([System.Management.Automation.Runspaces.SessionStateFunctionEntry]::new($functionAst.Name, $bodyText.Substring(1, $bodyText.Length - 2)))
    }
    return $sessionState
}

try {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()
    [System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)
    Get-Culture > $null
    Get-UICulture > $null
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class MyLLMAgentWin32API {
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
}
'@
    try { [void][MyLLMAgentWin32API]::SetProcessDpiAwarenessContext([IntPtr](-4)) } catch { }
    if (-not ('BoundedByteBuffer' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Threading.Tasks;
public sealed class BoundedByteBuffer : MemoryStream {
    private readonly int _maxBytes;
    public BoundedByteBuffer(int maxBytes) { _maxBytes = Math.Max(0, maxBytes); }
    public override void Write(byte[] buffer, int offset, int count) {
        if (count <= 0) { return; }
        int remaining = _maxBytes - (int)Length;
        if (remaining <= 0) { return; }
        if (count > remaining) { count = remaining; }
        base.Write(buffer, offset, count);
    }
    public override Task WriteAsync(byte[] buffer, int offset, int count, System.Threading.CancellationToken cancellationToken) {
        Write(buffer, offset, count);
        return Task.CompletedTask;
    }
}
'@
    }

    $scriptDirectory = $PSScriptRoot
    $defaultModelsJson = [System.IO.Path]::Combine([System.Environment]::GetFolderPath('UserProfile'), '.codebuddy', 'models.json')
    $script:modelsJsonPath = Use-TextValue $ModelsJson (Use-TextValue $env:MYLLM_AGENT_MODELS_JSON $defaultModelsJson)

    $configFile = @{ workingDirectory = ''; model = '' }
    if ([System.IO.File]::Exists($script:modelsJsonPath)) {
        try {
            $configObject = [System.IO.File]::ReadAllText($script:modelsJsonPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($null -ne $configObject.agent) {
                $configFile.workingDirectory = [string]$configObject.agent.workingDirectory
                $configFile.model = [string]$configObject.agent.model
            }
        } catch { }
    }
    $workingDirText = Use-TextValue $WorkingDirectory (Use-TextValue $env:MYLLM_AGENT_WORKING_DIRECTORY (Use-TextValue $configFile.workingDirectory ''))
    $defaultModelText = Use-TextValue $Model (Use-TextValue $env:MYLLM_AGENT_MODEL (Use-TextValue $configFile.model ''))
    $workingDirText = [System.Environment]::ExpandEnvironmentVariables($workingDirText)
    if ([string]::IsNullOrWhiteSpace($workingDirText)) { $workingDirText = $scriptDirectory }
    elseif (-not [System.IO.Path]::IsPathRooted($workingDirText)) { $workingDirText = [System.IO.Path]::Combine($scriptDirectory, $workingDirText) }
    try { $workingDirText = [System.IO.Path]::GetFullPath($workingDirText) } catch { }
    if (-not [System.IO.Directory]::Exists($workingDirText)) { $workingDirText = $scriptDirectory }
    $script:agentConfig = @{ workingDirectory = $workingDirText; model = $defaultModelText.Trim() }
} catch {
    Stop-MyLLMAgent $_
}

function ConvertTo-NormalizedBaseUrl {
    param([string]$BaseUrl)
    $text = if ([string]::IsNullOrWhiteSpace($BaseUrl)) { 'http://127.0.0.1:1234/v1' } else { $BaseUrl.Trim() }
    $text = $text.TrimEnd('/')
    $text = [regex]::Replace($text, '(?i)/(chat/completions|models)$', '').TrimEnd('/')
    if ($text -notmatch '(?i)/v\d+[a-z0-9.]*$') { $text += '/v1' }
    return $text
}

function Resolve-AgentPath {
    param([string]$Path, [string]$BaseDirectory)
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    $text = [System.Environment]::ExpandEnvironmentVariables($Path.Trim().Trim('"')).Trim()
    if ($text.Length -eq 0) { return '' }
    if (-not [System.IO.Path]::IsPathRooted($text)) {
        $base = if ([string]::IsNullOrWhiteSpace($BaseDirectory)) { [System.IO.Directory]::GetCurrentDirectory() } else { $BaseDirectory }
        $text = [System.IO.Path]::Combine($base, $text)
    }
    try { return [System.IO.Path]::GetFullPath($text) } catch { return $text }
}

function Limit-AgentText {
    param([string]$Text, [int]$MaxLength)
    if ($null -eq $Text -or $Text.Length -le $MaxLength) { return $Text }
    $cut = [Math]::Max(0, $MaxLength)
    if ($cut -gt 0 -and $cut -lt $Text.Length -and [char]::IsLowSurrogate($Text[$cut])) { $cut-- }
    return $Text.Substring(0, $cut)
}

function Read-AgentTextFile {
    param([string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $encoding = [System.Text.UTF8Encoding]::new($false)
    $offset = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $encoding = [System.Text.UTF8Encoding]::new($true); $offset = 3
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        $encoding = [System.Text.UnicodeEncoding]::new($false, $true); $offset = 2
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) {
        $encoding = [System.Text.UnicodeEncoding]::new($true, $true); $offset = 2
    } else {
        for ($index = $offset; $index -lt [Math]::Min($bytes.Length, 8192); $index++) {
            if ($bytes[$index] -eq 0) { return @{ Binary = $true; Encoding = $encoding; Text = '' } }
        }
    }
    $text = $encoding.GetString($bytes, $offset, $bytes.Length - $offset)
    return @{ Binary = $false; Encoding = $encoding; Text = $text.Replace("`r`n", "`n").Replace("`r", "`n") }
}

function Read-File-Tool {
    param($Arguments, [hashtable]$Config)
    $rawPath = [string]$Arguments['path']
    if ([string]::IsNullOrWhiteSpace($rawPath)) { return [ordered]@{ ok = $false; error = '缺少必填参数: path' } }
    $path = Resolve-AgentPath $rawPath ([string]$Config['workingDirectory'])
    if ([System.IO.Directory]::Exists($path)) { return [ordered]@{ ok = $false; path = $path; error = '目标是目录，不是文件' } }
    if (-not [System.IO.File]::Exists($path)) { return [ordered]@{ ok = $false; path = $path; error = '文件不存在' } }
    $fileInfo = [System.IO.FileInfo]::new($path)
    $modifiedTime = $fileInfo.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
    if ($fileInfo.Length -ge 524288) {
        return [ordered]@{ ok = $false; path = $path; size_bytes = [int64]$fileInfo.Length; error = "文件过大（$($fileInfo.Length) 字节），仅支持读取小于 512KB 的文件" }
    }
    $fileData = Read-AgentTextFile $path
    if ($fileData.Binary) {
        return [ordered]@{ ok = $false; path = $path; size_bytes = [int64]$fileInfo.Length; modified_time = $modifiedTime; is_binary = $true; error = '目标是二进制文件，不支持按文本读取' }
    }
    return [ordered]@{ ok = $true; path = $path; size_bytes = [int64]$fileInfo.Length; modified_time = $modifiedTime; content = $fileData.Text }
}

function New-AgentFileBackup {
    param([string]$Path)
    $backupDir = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), 'my-llm-agent-backups')
    if (-not [System.IO.Directory]::Exists($backupDir)) { [void][System.IO.Directory]::CreateDirectory($backupDir) }
    $backupName = [DateTime]::Now.ToString('yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0, 8) + [System.IO.Path]::GetExtension($Path)
    $backupPath = [System.IO.Path]::Combine($backupDir, $backupName)
    [System.IO.File]::Copy($Path, $backupPath, $false)
    return $backupPath
}

function Write-File-Tool {
    param($Arguments, [hashtable]$Config)
    $rawPath = [string]$Arguments['path']
    if ([string]::IsNullOrWhiteSpace($rawPath)) { return [ordered]@{ ok = $false; error = '缺少必填参数: path' } }
    if (-not $Arguments.ContainsKey('content') -or $null -eq $Arguments['content']) { return [ordered]@{ ok = $false; error = '缺少必填参数: content' } }
    $contentText = [string]$Arguments['content']
    $path = Resolve-AgentPath $rawPath ([string]$Config['workingDirectory'])
    if ([System.IO.Directory]::Exists($path)) { return [ordered]@{ ok = $false; path = $path; error = '目标是目录，不能写入文件' } }
    $fileExisted = [System.IO.File]::Exists($path)
    $encoding = [System.Text.UTF8Encoding]::new($false)
    if ($fileExisted) {
        $oldData = Read-AgentTextFile $path
        if ($oldData.Binary) { return [ordered]@{ ok = $false; path = $path; error = '目标是二进制文件，不支持文本写入' } }
        $encoding = $oldData.Encoding
    }
    $backupPath = $null
    if ($fileExisted) {
        try { $backupPath = New-AgentFileBackup $path } catch { return [ordered]@{ ok = $false; path = $path; error = '备份失败，未写入文件' } }
    }
    try {
        $parentDir = [System.IO.Path]::GetDirectoryName($path)
        if ($parentDir -and -not [System.IO.Directory]::Exists($parentDir)) { [void][System.IO.Directory]::CreateDirectory($parentDir) }
        [System.IO.File]::WriteAllText($path, $contentText, $encoding)
    } catch {
        return [ordered]@{ ok = $false; path = $path; error = '文件写入失败: ' + $_.Exception.Message }
    }
    $writtenInfo = [System.IO.FileInfo]::new($path)
    return [ordered]@{
        ok = $true; path = $path; created = (-not $fileExisted); backup = $backupPath
        size_bytes = [int64]$writtenInfo.Length; modified_time = $writtenInfo.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
        total_lines = $(if ($contentText.Length -eq 0) { 0 } else { @($contentText.Split("`n")).Count })
    }
}

function ConvertFrom-AgentProcessBytes {
    param([byte[]]$Bytes)
    if ($null -eq $Bytes -or $Bytes.Length -eq 0) { return '' }
    try { return [System.Text.UTF8Encoding]::new($false, $true).GetString($Bytes) } catch { return [System.Text.Encoding]::Default.GetString($Bytes) }
}

function Stop-AgentProcessTree {
    param([System.Diagnostics.Process]$Process)
    if ($null -eq $Process) { return }
    try {
        $killInfo = [System.Diagnostics.ProcessStartInfo]::new()
        $killInfo.FileName = [System.IO.Path]::Combine([System.Environment]::SystemDirectory, 'taskkill.exe')
        $killInfo.Arguments = "/pid $($Process.Id) /t /f"
        $killInfo.UseShellExecute = $false
        $killInfo.CreateNoWindow = $true
        $killProc = [System.Diagnostics.Process]::Start($killInfo)
        if ($null -ne $killProc) { [void]$killProc.WaitForExit(5000); $killProc.Dispose() }
    } catch { }
    try { if (-not $Process.HasExited) { $Process.Kill() } } catch { }
}

function Invoke-RunFile-Tool {
    param($Arguments, [hashtable]$Config)
    $rawPath = [string]$Arguments['path']
    if ([string]::IsNullOrWhiteSpace($rawPath)) { return [ordered]@{ ok = $false; error = '缺少必填参数: path' } }
    $workDir = [string]$Config['workingDirectory']
    $resolvedPath = Resolve-AgentPath $rawPath $workDir
    if (-not [System.IO.File]::Exists($resolvedPath) -and $rawPath -notmatch '[\\/]') {
        foreach ($dirText in ([string]$env:PATH).Split(';')) {
            $cleanDir = $dirText.Trim().Trim('"')
            if ($cleanDir.Length -eq 0) { continue }
            foreach ($extensionText in @('', '.exe', '.bat', '.cmd', '.py')) {
                $candidate = [System.IO.Path]::Combine($cleanDir, $rawPath.Trim() + $extensionText)
                if ([System.IO.File]::Exists($candidate)) { $resolvedPath = $candidate; break }
            }
            if ([System.IO.File]::Exists($resolvedPath)) { break }
        }
    }
    if (-not [System.IO.File]::Exists($resolvedPath)) { return [ordered]@{ ok = $false; path = $resolvedPath; error = "文件不存在: $resolvedPath" } }
    $extension = [System.IO.Path]::GetExtension($resolvedPath).ToLowerInvariant()
    if (@('.exe', '.bat', '.cmd', '.py') -notcontains $extension) {
        return [ordered]@{ ok = $false; path = $resolvedPath; error = "不支持的文件类型: $extension（仅支持 .exe / .bat / .cmd / .py）" }
    }
    $timeout = 60
    $rawTimeout = $Arguments['timeout']
    if ($null -ne $rawTimeout -and -not ($rawTimeout -is [string] -and $rawTimeout.Trim().Length -eq 0)) {
        $parsedTimeout = 0
        if (-not [int]::TryParse(([string]$rawTimeout).Trim(), [ref]$parsedTimeout) -or $parsedTimeout -lt 1 -or $parsedTimeout -gt 3600) {
            return [ordered]@{ ok = $false; path = $resolvedPath; error = 'timeout 必须是 1-3600 的整数' }
        }
        $timeout = $parsedTimeout
    }
    $argumentText = if ($null -ne $Arguments['arguments']) { [string]$Arguments['arguments'] } else { '' }
    $argumentSuffix = if ($argumentText.Length -gt 0) { ' ' + $argumentText } else { '' }
    if ([string]::IsNullOrWhiteSpace($workDir) -or -not [System.IO.Directory]::Exists($workDir)) { $workDir = [System.IO.Path]::GetDirectoryName($resolvedPath) }
    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.UseShellExecute = $false; $startInfo.CreateNoWindow = $true; $startInfo.WorkingDirectory = $workDir
    $startInfo.RedirectStandardInput = $true; $startInfo.RedirectStandardOutput = $true; $startInfo.RedirectStandardError = $true
    if ($extension -eq '.exe') {
        $startInfo.FileName = $resolvedPath; $startInfo.Arguments = $argumentText
    } elseif ($extension -eq '.py') {
        $pythonExe = (Get-Command python.exe -ErrorAction SilentlyContinue).Source
        if (-not $pythonExe) { $pythonExe = 'python.exe' }
        $startInfo.FileName = $pythonExe; $startInfo.Arguments = '-X utf8 "' + $resolvedPath + '"' + $argumentSuffix
        $startInfo.EnvironmentVariables['PYTHONUTF8'] = '1'; $startInfo.EnvironmentVariables['PYTHONIOENCODING'] = 'utf-8'
    } else {
        $comspecText = if ([string]::IsNullOrWhiteSpace($env:ComSpec) -or -not [System.IO.File]::Exists($env:ComSpec)) { [System.IO.Path]::Combine([System.Environment]::SystemDirectory, 'cmd.exe') } else { $env:ComSpec }
        $startInfo.FileName = $comspecText
        $startInfo.Arguments = '/d /s /c "chcp 65001>nul & call "' + $resolvedPath + '"' + $argumentSuffix + '"'
    }
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $stdoutStream = [BoundedByteBuffer]::new(40000)
    $stderrStream = [BoundedByteBuffer]::new(40000)
    $process = $null
    $trackedKey = ''
    try {
        $process = [System.Diagnostics.Process]::new()
        $process.StartInfo = $startInfo
        try {
            if (-not $process.Start()) { return [ordered]@{ ok = $false; path = $resolvedPath; arguments = $argumentText; error = '启动进程失败' } }
        } catch {
            return [ordered]@{ ok = $false; path = $resolvedPath; arguments = $argumentText; error = ('启动进程失败: ' + $_.Exception.Message) }
        }
        if ($script:agentActiveTurnId -and $null -ne $script:agentProcessTracker) {
            $trackedKey = [Guid]::NewGuid().ToString('N')
            try { $script:agentProcessTracker[$trackedKey] = @{ process = $process; turnId = [string]$script:agentActiveTurnId } } catch { }
        }
        try { $process.StandardInput.Close() } catch { }
        $stdoutTask = $process.StandardOutput.BaseStream.CopyToAsync($stdoutStream)
        $stderrTask = $process.StandardError.BaseStream.CopyToAsync($stderrStream)
        $timedOut = $false
        if (-not $process.WaitForExit($timeout * 1000)) {
            $timedOut = $true
            Stop-AgentProcessTree $process
            [void]$process.WaitForExit(3000)
        }
        [void]$stdoutTask.Wait(3000)
        [void]$stderrTask.Wait(3000)
        $exitCode = $null
        if ($timedOut) { $exitCode = -1 } else { try { $exitCode = $process.ExitCode } catch { } }
        $stopwatch.Stop()
        $result = [ordered]@{
            ok = ((-not $timedOut) -and $exitCode -eq 0); path = $resolvedPath; arguments = $argumentText; exit_code = $exitCode; timed_out = $timedOut
            stdout = (Limit-AgentText (ConvertFrom-AgentProcessBytes $stdoutStream.ToArray()) 8000); stderr = (Limit-AgentText (ConvertFrom-AgentProcessBytes $stderrStream.ToArray()) 8000)
            duration_ms = [int64]$stopwatch.ElapsedMilliseconds; working_directory = $workDir
        }
        if ($timedOut) { $result['error'] = "执行超时（$timeout 秒），进程已终止" }
        return $result
    } finally {
        if ($trackedKey) { try { $script:agentProcessTracker.Remove($trackedKey) } catch { } }
        if ($null -ne $process) { $process.Dispose() }
        $stdoutStream.Dispose()
        $stderrStream.Dispose()
    }
}

function Get-AgentErrorText {
    param($ErrorValue, [string]$Default = '')
    if ($null -eq $ErrorValue) { return $Default }
    if ($ErrorValue -is [string]) { if ([string]::IsNullOrEmpty($ErrorValue)) { return $Default }; return [string]$ErrorValue }
    foreach ($key in @('message', 'type', 'code')) {
        $value = [string]$ErrorValue.$key
        if (-not [string]::IsNullOrWhiteSpace($value)) { return $value }
    }
    return $Default
}

function Register-AgentTrackedRequest {
    param($Request)
    if (-not $script:agentActiveTurnId -or $null -eq $script:agentRequestTracker) { return '' }
    try {
        $key = [Guid]::NewGuid().ToString('N')
        $script:agentRequestTracker[$key] = @{ request = $Request; turnId = [string]$script:agentActiveTurnId }
        return $key
    } catch { return '' }
}

function Unregister-AgentTrackedRequest {
    param([string]$TrackedKey)
    if ($TrackedKey -and $null -ne $script:agentRequestTracker) { try { $script:agentRequestTracker.Remove($TrackedKey) } catch { } }
}

function ConvertTo-AgentContentText {
    param($Content)
    if ($null -eq $Content) { return '' }
    if ($Content -is [string]) { return [string]$Content }
    if ($Content -is [array]) {
        $builder = [System.Text.StringBuilder]::new()
        foreach ($part in $Content) {
            if ($null -ne $part -and $null -ne $part.text) { [void]$builder.Append([string]$part.text) }
            elseif ($part -is [string]) { [void]$builder.Append([string]$part) }
        }
        return $builder.ToString()
    }
    return [string]$Content
}

function Get-AgentHttpError {
    param($WebException)
    $result = @{ statusCode = 0; content = ''; error = '' }
    if ($null -ne $WebException.Response) {
        try {
            $errorResponse = $WebException.Response
            $result.statusCode = [int]$errorResponse.StatusCode
            $errorReader = [System.IO.StreamReader]::new($errorResponse.GetResponseStream(), [System.Text.Encoding]::UTF8, $true)
            try { $result.content = $errorReader.ReadToEnd() } finally { $errorReader.Dispose(); $errorResponse.Dispose() }
            $message = ''
            try {
                $errorJson = $result.content | ConvertFrom-Json
                if ($null -ne $errorJson.error) { $message = Get-AgentErrorText $errorJson.error '' }
                elseif (-not [string]::IsNullOrWhiteSpace([string]$errorJson.message)) { $message = [string]$errorJson.message }
            } catch { }
            if ([string]::IsNullOrWhiteSpace($message)) { $message = $WebException.Message }
            $result.error = "HTTP $($result.statusCode): $message"
        } catch { $result.error = $WebException.Message }
    } elseif ($WebException.Status -eq [System.Net.WebExceptionStatus]::Timeout) { $result.error = '请求超时' }
    else { $result.error = '网络请求失败: ' + $WebException.Message }
    return $result
}

function Invoke-AgentModelHttp {
    param([string]$Url, [string]$ApiKey, [string]$BodyText, $EventQueue = $null)
    $result = [ordered]@{
        ok = $false; statusCode = 0; content = ''; reasoning = ''; tool_calls = @(); model = ''
        usagePrompt = 0; usageCompletion = 0; usageTotal = 0; responseBody = ''; error = ''
    }
    $response = $null
    $trackedKey = ''
    $text = [System.Text.StringBuilder]::new()
    $reasoning = [System.Text.StringBuilder]::new()
    try {
        $request = [System.Net.HttpWebRequest]::Create($Url)
        $request.Method = 'POST'
        $request.Accept = 'text/event-stream'
        $request.UserAgent = 'MyLLMAgent/1.0'
        $request.Timeout = [System.Threading.Timeout]::Infinite
        $request.ReadWriteTimeout = [System.Threading.Timeout]::Infinite
        if ($request.RequestUri.IsLoopback) { $request.Proxy = $null }
        if (-not [string]::IsNullOrWhiteSpace($ApiKey)) { $request.Headers.Add('Authorization', 'Bearer ' + $ApiKey.Trim()) }
        $trackedKey = Register-AgentTrackedRequest $request
        $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($BodyText)
        $request.ContentType = 'application/json; charset=utf-8'
        $request.ContentLength = $bodyBytes.Length
        $requestStream = $request.GetRequestStream()
        try { $requestStream.Write($bodyBytes, 0, $bodyBytes.Length) } finally { $requestStream.Dispose() }
        $response = $request.GetResponse()
        $result.statusCode = [int]$response.StatusCode
        $contentType = ''
        try { $contentType = [string]$response.ContentType } catch { }
        $reader = [System.IO.StreamReader]::new($response.GetResponseStream(), [System.Text.Encoding]::UTF8, $true)
        try {
            if ($contentType -notmatch '(?i)text/event-stream') {
                $rawBody = $reader.ReadToEnd()
                $result.error = '模型服务未返回 SSE 流'
                try {
                    $json = $rawBody | ConvertFrom-Json
                    if ($null -ne $json.error) { $result.error = Get-AgentErrorText $json.error $result.error; $result.responseBody = $rawBody }
                } catch { }
                return $result
            }
            $toolEntries = @{}
            while ($true) {
                $line = $reader.ReadLine()
                if ($null -eq $line) { break }
                $trimmedLine = $line.Trim()
                if (-not $trimmedLine.StartsWith('data:')) { continue }
                $dataText = $trimmedLine.Substring(5).Trim()
                if ($dataText.Length -eq 0) { continue }
                if ($dataText -eq '[DONE]') { break }
                try { $chunk = $dataText | ConvertFrom-Json } catch { $result.error = '模型返回内容解析失败'; return $result }
                if ($null -eq $chunk) { continue }
                if ($null -ne $chunk.error) { $result.error = Get-AgentErrorText $chunk.error '流式响应返回错误'; return $result }
                if (-not [string]::IsNullOrWhiteSpace([string]$chunk.model)) { $result.model = [string]$chunk.model }
                if ($null -ne $chunk.usage) {
                    if ($null -ne $chunk.usage.prompt_tokens) { $result.usagePrompt = [int]$chunk.usage.prompt_tokens }
                    if ($null -ne $chunk.usage.completion_tokens) { $result.usageCompletion = [int]$chunk.usage.completion_tokens }
                    if ($null -ne $chunk.usage.total_tokens) { $result.usageTotal = [int]$chunk.usage.total_tokens }
                }
                $choiceList = @($chunk.choices)
                if ($choiceList.Count -eq 0) { continue }
                $delta = $choiceList[0].delta
                if ($null -eq $delta) { continue }
                $deltaReasoning = if ($null -ne $delta.reasoning_content) { [string]$delta.reasoning_content } elseif ($null -ne $delta.reasoning) { [string]$delta.reasoning } else { '' }
                if ($deltaReasoning.Length -gt 0) {
                    [void]$reasoning.Append($deltaReasoning)
                    if ($null -ne $EventQueue) { $EventQueue.Enqueue(@{ type = 'reasoning_delta'; content = $deltaReasoning }) }
                }
                $deltaContent = ConvertTo-AgentContentText $delta.content
                if ($deltaContent.Length -gt 0) {
                    [void]$text.Append($deltaContent)
                    if ($null -ne $EventQueue) { $EventQueue.Enqueue(@{ type = 'content_delta'; content = $deltaContent }) }
                }
                if ($null -ne $delta.tool_calls) {
                    foreach ($toolDelta in @($delta.tool_calls)) {
                        if ($null -eq $toolDelta) { continue }
                        $toolIndex = if ($null -ne $toolDelta.index) { [int]$toolDelta.index } else { 0 }
                        if (-not $toolEntries.ContainsKey($toolIndex)) { $toolEntries[$toolIndex] = @{ id = ''; name = ''; arguments = '' } }
                        $entry = $toolEntries[$toolIndex]
                        if (-not [string]::IsNullOrWhiteSpace([string]$toolDelta.id)) { $entry.id = [string]$toolDelta.id }
                        if ($null -ne $toolDelta.function) {
                            $entry.name += [string]$toolDelta.function.name
                            $entry.arguments += [string]$toolDelta.function.arguments
                        }
                    }
                }
            }
            $result.content = $text.ToString()
            $result.reasoning = $reasoning.ToString()
            $toolCallList = [System.Collections.Generic.List[object]]::new()
            foreach ($toolKey in @($toolEntries.Keys | Sort-Object)) {
                $entry = $toolEntries[$toolKey]
                if ([string]::IsNullOrWhiteSpace([string]$entry.name)) { continue }
                $callId = [string]$entry.id
                if ([string]::IsNullOrWhiteSpace($callId)) { $callId = 'call_' + [Guid]::NewGuid().ToString('N').Substring(0, 10) }
                $toolCallList.Add([ordered]@{ id = $callId; type = 'function'; function = [ordered]@{ name = [string]$entry.name; arguments = [string]$entry.arguments } })
            }
            $result.tool_calls = @($toolCallList.ToArray())
            if ([int]$result.usageTotal -le 0) { $result.usageTotal = [int]$result.usagePrompt + [int]$result.usageCompletion }
            $result.ok = $true
            return $result
        } finally {
            $reader.Dispose()
        }
    } catch [System.Net.WebException] {
        $httpError = Get-AgentHttpError $_.Exception
        $result.statusCode = [int]$httpError.statusCode
        $result.responseBody = [string]$httpError.content
        $result.error = [string]$httpError.error
        return $result
    } catch {
        $result.error = '网络请求失败: ' + $_.Exception.Message
        return $result
    } finally {
        if ($null -ne $response) { try { $response.Dispose() } catch { } }
        Unregister-AgentTrackedRequest $trackedKey
    }
}

function Invoke-AgentSingleModelRequest {
    param([object[]]$Messages, [hashtable]$Config, $EventQueue = $null)
    $modelName = [string]$Config['model']
    $result = @{ ok = $false; model = $modelName; content = ''; reasoning = ''; tool_calls = @(); usagePrompt = 0; usageCompletion = 0; usageTotal = 0; statusCode = 0; responseBody = ''; error = '' }
    if ([string]::IsNullOrWhiteSpace($modelName)) { $result.error = '未指定模型'; return $result }
    $requestUrl = (ConvertTo-NormalizedBaseUrl ([string]$Config['baseUrl'])) + '/chat/completions'
    $bodyText = ConvertTo-Json -InputObject ([ordered]@{
        model = $modelName
        messages = @($Messages)
        tools = @(Get-AgentToolDefinitions)
        tool_choice = 'auto'
        stream = $true
    }) -Depth 50 -Compress
    $http = Invoke-AgentModelHttp -Url $requestUrl -ApiKey ([string]$Config['apiKey']) -BodyText $bodyText -EventQueue $EventQueue
    foreach ($key in @('ok', 'statusCode', 'content', 'reasoning', 'tool_calls', 'model', 'usagePrompt', 'usageCompletion', 'usageTotal', 'responseBody', 'error')) { $result[$key] = $http[$key] }
    if (-not [bool]$http.ok) { $result.error = '模型请求失败: ' + [string]$http.error }
    return $result
}

function New-AgentToolDefinition {
    param([string]$Name, [string]$Description, $Properties, [string[]]$Required = @())
    return [ordered]@{
        type = 'function'
        function = [ordered]@{ name = $Name; description = $Description; parameters = [ordered]@{ type = 'object'; properties = $Properties; required = @($Required) } }
    }
}

function Get-AgentToolDefinitions {
    return @(
        New-AgentToolDefinition 'read_file' '读取文本文件（小于 512KB），返回文件内容、大小、修改时间。' ([ordered]@{
            path = [ordered]@{ type = 'string'; description = '读取文件路径（相对工作目录，或绝对路径）' }
        }) @('path')
        New-AgentToolDefinition 'write_file' '写入文本文件，文件不存在则创建，已存在则覆盖全部内容并自动备份。' ([ordered]@{
            path = [ordered]@{ type = 'string'; description = '写入文件路径（相对工作目录，或绝对路径）' }
            content = [ordered]@{ type = 'string'; description = '要写入的文本内容（UTF-8 编码，\n 换行符）' }
        }) @('path', 'content')
        New-AgentToolDefinition 'run_file' '执行本地程序或脚本（仅支持 .exe / .bat / .cmd / .py），返回退出码、stdout、stderr、耗时和是否超时。' ([ordered]@{
            path = [ordered]@{ type = 'string'; description = '可执行文件或脚本路径（绝对路径、相对工作目录，或 PATH 中的命令名）' }
            arguments = [ordered]@{ type = 'string'; description = '传给程序或脚本的参数字符串，默认空' }
            timeout = [ordered]@{ type = 'integer'; description = '执行超时时间（单位秒，范围 1-3600，默认 60 秒）'; minimum = 1; maximum = 3600 }
        }) @('path')
        New-AgentToolDefinition 'ask_user' '向用户提问并等待回答（最多 300 秒），用户可选择选项、输入文本或关闭卡片。' ([ordered]@{
            question = [ordered]@{ type = 'string'; description = '要向用户提出的问题' }
            options = [ordered]@{ type = 'array'; items = [ordered]@{ type = 'string' }; description = '提供的选项列表（文本数组，用户也可以手动输入或不选）' }
        }) @('question')
    )
}

function Get-AgentSystemPrompt {
    param([hashtable]$Config)
    return (@(
        '你是一个 LLM Agent 智能助手，可以调用工具完成任务。',
        '可用工具：read_file（读取文件）、write_file（写入文件）、run_file（执行文件）、ask_user（询问用户）。',
        '需要用户确认或补充信息时，使用 ask_user 提问，不要替用户做重要的选择。',
        '最终回答使用用户提问相同的语言。',
        '',
        "当前时间：$([DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss'))",
        '操作系统：Microsoft Windows 11',
        "工作目录：$([string]$Config['workingDirectory'])",
        '',
        '需要注意，后续的所有操作，都必须严格按照以下规范执行，除非得到用户的额外确认和明确同意：',
        '1. 只允许在当前工程所在文件夹和系统临时文件夹内新增、修改、删除文件，禁止直接访问其它文件夹的文件',
        '2. 禁止执行关机、重启操作，禁止关停重要的应用程序或系统服务',
        '3. 禁止修改当前工程的代码记录。例如禁止执行 Git Commit、Revert 等命令'
    ) -join "`n")
}

function Invoke-AskUserTool {
    param($Arguments, $EventQueue = $null, $AskStore = $null)
    $question = [string]$Arguments['question']
    if ([string]::IsNullOrWhiteSpace($question)) { return [ordered]@{ ok = $false; error = '缺少必填参数: question' } }
    $options = @()
    if ($null -ne $Arguments['options']) {
        $rawOptions = $Arguments['options']
        if ($rawOptions -is [string]) { return [ordered]@{ ok = $false; error = 'options 必须是字符串数组' } }
        foreach ($optionItem in @($rawOptions)) {
            if ($optionItem -isnot [string]) { return [ordered]@{ ok = $false; error = 'options 必须是字符串数组' } }
            $optionText = $optionItem.Trim()
            if ($optionText.Length -gt 0) { $options += $optionText }
        }
    }
    if ($null -eq $EventQueue -or $null -eq $AskStore) { return [ordered]@{ ok = $false; error = '当前非流式请求，不支持向用户提问，请自行决定并说明' } }
    $askId = [Guid]::NewGuid().ToString('N') + [Guid]::NewGuid().ToString('N')
    $timeoutSeconds = 300
    $createdAt = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $answerSlot = [hashtable]::Synchronized(@{ answered = $false; cancelled = $false; answer = ''; createdAt = $createdAt; timeoutSeconds = $timeoutSeconds })
    try {
        $AskStore[$askId] = $answerSlot
        foreach ($askKey in @($AskStore.Keys)) {
            $askItem = $AskStore[$askKey]
            if ($askKey -eq $askId -or $askItem -isnot [System.Collections.IDictionary]) { continue }
            $itemCreatedAt = [long]$askItem['createdAt']
            if ($itemCreatedAt -gt 0 -and ($createdAt - $itemCreatedAt) -gt ($timeoutSeconds * 2)) { [void]$AskStore.Remove($askKey) }
        }
    } catch {
        return [ordered]@{ ok = $false; error = '提问保存失败' }
    }
    try {
        $EventQueue.Enqueue(@{ type = 'ask_user'; id = $askId; question = $question.Trim(); options = @($options); timeoutSeconds = $timeoutSeconds })
    } catch {
        return [ordered]@{ ok = $false; error = '提问发送失败' }
    }
    $waitStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    while ($waitStopwatch.Elapsed.TotalSeconds -lt $timeoutSeconds) {
        if ([bool]$answerSlot['answered']) { return [ordered]@{ ok = $true; answer = [string]$answerSlot['answer'] } }
        if ([bool]$answerSlot['cancelled']) { return [ordered]@{ ok = $false; cancelled = $true; error = '用户已取消回答' } }
        Start-Sleep -Milliseconds 100
    }
    return [ordered]@{ ok = $false; cancelled = $true; error = '等待用户回答超时' }
}

function Invoke-AgentTool {
    param([string]$Name, $Arguments, [hashtable]$Config, $EventQueue = $null, $AskStore = $null)
    if ($null -eq $Arguments) { $Arguments = @{} }
    try {
        switch ($Name) {
            'read_file' { return (Read-File-Tool -Arguments $Arguments -Config $Config) }
            'write_file' { return (Write-File-Tool -Arguments $Arguments -Config $Config) }
            'run_file' { return (Invoke-RunFile-Tool -Arguments $Arguments -Config $Config) }
            'ask_user' { return (Invoke-AskUserTool -Arguments $Arguments -EventQueue $EventQueue -AskStore $AskStore) }
            default { return [ordered]@{ ok = $false; error = "未知工具: $Name" } }
        }
    } catch {
        return [ordered]@{ ok = $false; error = "工具 $Name 执行异常: $($_.Exception.Message)" }
    }
}

function Invoke-Agent-Turn {
    param([object[]]$History, [hashtable]$Config, $EventQueue = $null, $AskStore = $null)
    $messages = [System.Collections.Generic.List[object]]::new()
    foreach ($historyItem in @($History)) { if ($null -ne $historyItem) { $messages.Add($historyItem) } }
    $lastText = ''
    $lastModelName = [string]$Config['model']
    $toolCallCount = 0
    $toolCallTrace = @()
    $usagePrompt = 0
    $usageCompletion = 0
    $usageTotal = 0
    $usedToolCallIds = @{}
    $round = 0
    while ($true) {
        $round++
        $requestMessages = @([ordered]@{ role = 'system'; content = (Get-AgentSystemPrompt -Config $Config) }) + @($messages.ToArray())
        $modelResponse = Invoke-AgentSingleModelRequest -Messages $requestMessages -Config $Config -EventQueue $EventQueue
        $usagePrompt += [int]$modelResponse.usagePrompt
        $usageCompletion += [int]$modelResponse.usageCompletion
        $usageTotal += [int]$modelResponse.usageTotal
        if (-not [string]::IsNullOrWhiteSpace([string]$modelResponse.model)) { $lastModelName = [string]$modelResponse.model }
        if (-not [bool]$modelResponse.ok) {
            $errorStatus = [int]$modelResponse.statusCode
            if ($errorStatus -lt 400) { $errorStatus = 502 }
            return @{
                ok = $false; output = $lastText; error = [string]$modelResponse.error; toolCalls = $toolCallCount; model = $lastModelName
                trace = @($toolCallTrace); errorBody = [string]$modelResponse.responseBody; errorStatus = $errorStatus
                usagePrompt = $usagePrompt; usageCompletion = $usageCompletion; usageTotal = $usageTotal; reasoning = [string]$modelResponse.reasoning
            }
        }
        $modelReasoning = [string]$modelResponse.reasoning
        $assistantText = [string]$modelResponse.content
        $toolCalls = @($modelResponse.tool_calls)
        if ($toolCalls.Count -eq 0) {
            if ([string]::IsNullOrWhiteSpace($assistantText)) {
                return @{
                    ok = $false; output = $lastText; error = '模型未生成正文'; toolCalls = $toolCallCount; model = $lastModelName
                    trace = @($toolCallTrace); errorStatus = 502
                    usagePrompt = $usagePrompt; usageCompletion = $usageCompletion; usageTotal = $usageTotal; reasoning = $modelReasoning
                }
            }
            $messages.Add([ordered]@{ role = 'assistant'; content = $assistantText })
            return @{
                ok = $true; output = $assistantText; error = ''; toolCalls = $toolCallCount; model = $lastModelName
                trace = @($toolCallTrace); usagePrompt = $usagePrompt; usageCompletion = $usageCompletion; usageTotal = $usageTotal; reasoning = $modelReasoning
            }
        }
        foreach ($toolCall in $toolCalls) {
            $callIdText = [string]$toolCall['id']
            if ([string]::IsNullOrWhiteSpace($callIdText) -or $usedToolCallIds.ContainsKey($callIdText)) {
                do { $callIdText = 'call_' + [Guid]::NewGuid().ToString('N').Substring(0, 12) } while ($usedToolCallIds.ContainsKey($callIdText))
                $toolCall['id'] = $callIdText
            }
            $usedToolCallIds[$callIdText] = $true
        }
        $messages.Add([ordered]@{ role = 'assistant'; content = $assistantText; tool_calls = $toolCalls })
        if (-not [string]::IsNullOrWhiteSpace($assistantText)) { $lastText = $assistantText }
        foreach ($toolCall in $toolCalls) {
            $toolCallId = [string]$toolCall['id']
            $toolName = [string]$toolCall['function']['name']
            $toolArgumentsText = [string]$toolCall['function']['arguments']
            if ($null -ne $EventQueue) { $EventQueue.Enqueue(@{ type = 'tool_call'; id = $toolCallId; name = $toolName; arguments = $toolArgumentsText; round = $round }) }
            $argumentsTable = @{}
            $displayArguments = $toolArgumentsText
            $argumentsValid = $false
            if (-not [string]::IsNullOrWhiteSpace($toolArgumentsText)) {
                try {
                    $parsedArguments = $toolArgumentsText | ConvertFrom-Json
                    if ($null -ne $parsedArguments -and $parsedArguments -isnot [string] -and $parsedArguments -isnot [array]) {
                        foreach ($argumentProperty in $parsedArguments.PSObject.Properties) { $argumentsTable[$argumentProperty.Name] = $argumentProperty.Value }
                        $displayArguments = $argumentsTable
                        $argumentsValid = $true
                    }
                } catch { }
            }
            if ($argumentsValid) {
                $toolResult = Invoke-AgentTool -Name $toolName -Arguments $argumentsTable -Config $Config -EventQueue $EventQueue -AskStore $AskStore
            } else {
                $toolResult = [ordered]@{ ok = $false; error = '工具参数不是合法的 JSON 对象' }
            }
            $toolCallCount++
            $toolResultText = ''
            try { $toolResultText = ConvertTo-Json -InputObject $toolResult -Depth 30 -Compress } catch { $toolResultText = '{"ok":false,"error":"工具结果序列化失败"}' }
            $messages.Add([ordered]@{ role = 'tool'; tool_call_id = $toolCallId; content = $toolResultText })
            $toolCallTrace += [ordered]@{ round = $round; name = $toolName; arguments = $displayArguments; result = $toolResult }
            if ($null -ne $EventQueue) { $EventQueue.Enqueue(@{ type = 'tool_result'; id = $toolCallId; name = $toolName; ok = [bool]$toolResult.ok; content = $toolResultText }) }
        }
    }
}

function Get-AgentModelsJsonOptions {
    param([string]$JsonPath)
    $result = @{ ok = $false; options = @(); error = '' }
    if ([string]::IsNullOrWhiteSpace($JsonPath)) { $result.error = 'models.json 路径为空'; return $result }
    if (-not [System.IO.File]::Exists($JsonPath)) { $result.error = '文件不存在'; return $result }
    try {
        $jsonText = [System.IO.File]::ReadAllText($JsonPath, [System.Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($jsonText)) { $result.error = '文件内容为空'; return $result }
        $modelsJson = $jsonText | ConvertFrom-Json
        $options = [System.Collections.Generic.List[object]]::new()
        foreach ($modelItem in @($modelsJson.models)) {
            if ($null -eq $modelItem) { continue }
            if ($modelItem.supportsToolCall -is [bool] -and -not $modelItem.supportsToolCall) { continue }
            $modelId = [string]$modelItem.id
            $rawUrl = [string]$modelItem.url
            if ([string]::IsNullOrWhiteSpace($modelId) -or [string]::IsNullOrWhiteSpace($rawUrl)) { continue }
            $baseUrlText = ConvertTo-NormalizedBaseUrl $rawUrl
            $parsedUri = $null
            if (-not [System.Uri]::TryCreate($baseUrlText, [System.UriKind]::Absolute, [ref]$parsedUri) -or ($parsedUri.Scheme -ne 'http' -and $parsedUri.Scheme -ne 'https')) { continue }
            $nameText = [string]$modelItem.name; $vendorText = [string]$modelItem.vendor
            $options.Add(@{ id = $modelId.Trim(); name = $(if ([string]::IsNullOrWhiteSpace($nameText)) { $vendorText } else { $nameText }); vendor = $vendorText; baseUrl = $baseUrlText; apiKey = [string]$modelItem.apiKey; desc = [string]$modelItem.desc })
        }
        if ($options.Count -eq 0) { $result.error = '未找到包含有效地址的模型配置'; return $result }
        $result.ok = $true
        $result.options = @($options.ToArray())
        return $result
    } catch {
        $result.error = '解析失败: ' + $_.Exception.Message
        return $result
    }
}

function Read-AgentHttpBody {
    param($Context)
    $reader = [System.IO.StreamReader]::new($Context.Request.InputStream, [System.Text.Encoding]::UTF8)
    try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
}

function Send-AgentHttpBytes {
    param($Context, [int]$StatusCode, [string]$ContentType, [byte[]]$Bytes)
    $response = $Context.Response
    $response.StatusCode = $StatusCode
    $response.ContentType = $ContentType
    $response.ContentLength64 = $Bytes.Length
    $response.Headers['Cache-Control'] = 'no-store'
    if ($Bytes.Length -gt 0) { $response.OutputStream.Write($Bytes, 0, $Bytes.Length) }
    $response.OutputStream.Flush()
    $response.Close()
}

function Send-AgentHttpJson {
    param($Context, [int]$StatusCode, $Data)
    Send-AgentHttpBytes $Context $StatusCode 'application/json; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Data -Depth 30 -Compress)))
}

function Send-AgentHttpError {
    param($Context, [int]$StatusCode, [string]$Message)
    if ([string]::IsNullOrWhiteSpace($Message)) { $Message = 'request failed' }
    Send-AgentHttpJson $Context $StatusCode ([ordered]@{ error = [ordered]@{ message = $Message; type = $Message; code = $Message; param = $Message } })
}

function Send-AgentStaticFile {
    param($Context, [string]$FilePath, [string]$ContentType)
    if ([string]::IsNullOrEmpty($FilePath) -or -not [System.IO.File]::Exists($FilePath)) { Send-AgentHttpError $Context 404 'not found'; return }
    try { $fileBytes = [System.IO.File]::ReadAllBytes($FilePath) } catch { Send-AgentHttpError $Context 500 'read file failed'; return }
    Send-AgentHttpBytes $Context 200 $ContentType $fileBytes
}

function Write-AgentSseRaw {
    param($Context, [hashtable]$StreamState, [string]$Text)
    if (-not [bool]$StreamState['sseStarted']) {
        $response = $Context.Response
        $response.StatusCode = 200
        $response.ContentType = 'text/event-stream; charset=utf-8'
        $response.Headers['Cache-Control'] = 'no-store'
        $response.SendChunked = $true
        $StreamState['sseStarted'] = $true
    }
    $textBytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    $outputStream = $Context.Response.OutputStream
    $outputStream.Write($textBytes, 0, $textBytes.Length)
    $outputStream.Flush()
}

function Write-AgentSseEvent {
    param($Context, [hashtable]$StreamState, $Data)
    Write-AgentSseRaw $Context $StreamState ("data: " + (ConvertTo-Json -InputObject $Data -Depth 30 -Compress) + "`n`n")
}

function Write-AgentSseChunk {
    param($Context, [hashtable]$StreamState, $Delta, [string]$FinishReason = $null, $Trace = $null)
    $chunk = [ordered]@{
        id = [string]$StreamState['assistantId']; object = 'chat.completion.chunk'; created = [long]$StreamState['created']; model = [string]$StreamState['model']
        choices = @([ordered]@{ index = 0; delta = $Delta; finish_reason = $FinishReason })
    }
    if ($null -ne $Trace) { $chunk['agent_trace'] = @($Trace) }
    Write-AgentSseEvent $Context $StreamState $chunk
}

function Send-AgentServerTurnEvent {
    param($Context, [hashtable]$StreamState, $EventItem)
    if ($null -eq $EventItem) { return }
    $eventType = [string]$EventItem['type']
    if ($eventType -eq 'reasoning_delta' -or $eventType -eq 'content_delta') {
        $content = [string]$EventItem['content']
        if ([string]::IsNullOrEmpty($content)) { return }
        $delta = [ordered]@{}
        if (-not [bool]$StreamState['roleSent']) { $delta['role'] = 'assistant'; $StreamState['roleSent'] = $true }
        if ($eventType -eq 'reasoning_delta') { $delta['reasoning_content'] = $content }
        else {
            [void]$StreamState['streamedContent'].Append($content)
            $delta['content'] = $content
        }
        Write-AgentSseChunk $Context $StreamState $delta
        return
    }
    if ($eventType -eq 'tool_call' -or $eventType -eq 'tool_result') {
        $toolName = [string]$EventItem['name']
        if ([string]::IsNullOrWhiteSpace($toolName)) { $toolName = '未知工具' }
        if ($eventType -eq 'tool_call') {
            $toolRound = [int]$EventItem['round']
            if ($toolRound -lt 1) { $toolRound = 1 }
            $index = [int]$StreamState['nextToolIndex']
            $StreamState['nextToolIndex'] = $index + 1
            $argumentText = if ($EventItem['arguments'] -is [string]) { [string]$EventItem['arguments'] } else { '' }
            $parsedArguments = $argumentText
            if (-not [string]::IsNullOrWhiteSpace($argumentText)) {
                try { $parsedArguments = $argumentText | ConvertFrom-Json } catch { $parsedArguments = $argumentText }
            }
            $StreamState['lastToolEntry'] = @{ index = $index; round = $toolRound; name = $toolName; arguments = $parsedArguments }
            Write-AgentSseEvent $Context $StreamState ([ordered]@{ type = 'agent_tool'; index = $index; round = $toolRound; name = $toolName; arguments = $parsedArguments })
            return
        }
        $entry = $StreamState['lastToolEntry']
        if ($null -eq $entry) { $entry = @{ index = 0; round = 1; name = $toolName; arguments = @{} } }
        $resultText = [string]$EventItem['content']
        $parsedResult = $resultText
        if (-not [string]::IsNullOrWhiteSpace($resultText)) {
            try { $parsedResult = $resultText | ConvertFrom-Json } catch { $parsedResult = $resultText }
        }
        Write-AgentSseEvent $Context $StreamState ([ordered]@{ type = 'agent_tool'; index = [int]$entry['index']; round = [int]$entry['round']; name = [string]$entry['name']; arguments = $entry['arguments']; result = $parsedResult })
        return
    }
    if ($eventType -eq 'ask_user') {
        $timeoutSeconds = 300
        if ($null -ne $EventItem['timeoutSeconds']) { $timeoutSeconds = [int]$EventItem['timeoutSeconds'] }
        Write-AgentSseEvent $Context $StreamState ([ordered]@{
            type = 'agent_ask_user'; id = [string]$EventItem['id']; question = [string]$EventItem['question']; options = @($EventItem['options'])
            expires_at = [long]([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + $timeoutSeconds); timeout_seconds = $timeoutSeconds
        })
    }
}

function Invoke-AgentServerModels {
    param($Context, [hashtable]$State)
    $optionsResult = Get-AgentModelsJsonOptions ([string]$State['modelsJsonPath'])
    if (-not [bool]$optionsResult.ok) { Send-AgentHttpError $Context 500 ([string]$optionsResult.error); return }
    $defaultId = [string]$State['defaultModel']
    $data = [System.Collections.Generic.List[object]]::new()
    $defaultEntry = $null
    $seen = @{}
    foreach ($option in @($optionsResult.options)) {
        $id = [string]$option.id
        if ([string]::IsNullOrWhiteSpace($id) -or $seen.ContainsKey($id)) { continue }
        $seen[$id] = $true
        $entry = [ordered]@{ id = $id; object = 'model'; created = 0; owned_by = [string]$option.name }
        if ($defaultId -and $id -eq $defaultId) { $defaultEntry = $entry } else { [void]$data.Add($entry) }
    }
    if ($null -ne $defaultEntry) { $data.Insert(0, $defaultEntry) }
    Send-AgentHttpJson $Context 200 ([ordered]@{ object = 'list'; data = @($data.ToArray()) })
}

function Invoke-AgentServerModelInfo {
    param($Context, [hashtable]$State, [string]$ModelId)
    $optionsResult = Get-AgentModelsJsonOptions ([string]$State['modelsJsonPath'])
    if (-not [bool]$optionsResult.ok) { Send-AgentHttpError $Context 500 ([string]$optionsResult.error); return }
    $modelPool = @($optionsResult.options | Where-Object { [string]$_.id -eq $ModelId })
    if ($modelPool.Count -eq 0) { Send-AgentHttpError $Context 404 'model not found'; return }
    $modelEntry = Get-Random -InputObject $modelPool
    Send-AgentHttpJson $Context 200 ([ordered]@{
        id = [string]$modelEntry.id; object = 'model'; created = 0; owned_by = [string]$modelEntry.name
        name = [string]$modelEntry.name; vendor = [string]$modelEntry.vendor; desc = [string]$modelEntry.desc
    })
}

function Add-AgentLogRecord {
    param([hashtable]$State, $Request, [int]$StatusCode, $Response)
    $logRecords = $State['logRecords']
    if ($null -eq $logRecords) { return }
    try {
        [void]$logRecords.Add([ordered]@{ timestamp = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss'); request = $Request; code = $StatusCode; response = $Response })
        while ($logRecords.Count -gt 100) { $logRecords.RemoveAt(0) }
    } catch { }
}

function Send-AgentChatError {
    param($Context, [hashtable]$State, $Request, [int]$StatusCode, [string]$Message)
    Add-AgentLogRecord $State $Request $StatusCode $Message
    Send-AgentHttpError $Context $StatusCode $Message
}

function Invoke-AgentServerAskAnswer {
    param($Context, [hashtable]$State)
    $request = $null
    try { $request = (Read-AgentHttpBody $Context) | ConvertFrom-Json } catch { $request = $null }
    if ($null -eq $request -or $request -isnot [System.Management.Automation.PSCustomObject]) { Send-AgentHttpError $Context 400 'request invalid'; return }
    $askId = [string]$request.id
    $action = if ([string]$request.action -eq 'cancel') { 'cancel' } else { 'answer' }
    $answerText = if ($null -eq $request.answer) { '' } else { ([string]$request.answer).Trim() }
    if ($askId -notmatch '^[a-f0-9]{64}$') { Send-AgentHttpError $Context 400 'id invalid'; return }
    if ($action -eq 'answer' -and [string]::IsNullOrEmpty($answerText)) { Send-AgentHttpError $Context 400 'answer required'; return }
    $asks = $State['asks']
    if ($null -eq $asks -or -not $asks.ContainsKey($askId) -or $asks[$askId] -isnot [hashtable]) { Send-AgentHttpError $Context 404 'ask not found'; return }
    $slot = $asks[$askId]
    if ([bool]$slot['answered']) { Send-AgentHttpError $Context 409 'ask already answered'; return }
    if ([bool]$slot['cancelled']) { Send-AgentHttpError $Context 409 'ask already cancelled'; return }
    if ($action -eq 'cancel') {
        $slot['cancelled'] = $true
        Send-AgentHttpJson $Context 200 ([ordered]@{ ok = $true; id = $askId; cancelled = $true })
        return
    }
    $createdAt = [long]$slot['createdAt']
    $timeoutSeconds = [int]$slot['timeoutSeconds']
    if ($timeoutSeconds -le 0) { $timeoutSeconds = 300 }
    if ($createdAt -gt 0 -and ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $createdAt) -gt $timeoutSeconds) { Send-AgentHttpError $Context 410 '已超时'; return }
    try {
        $slot['answer'] = $answerText
        $slot['answered'] = $true
    } catch {
        Send-AgentHttpError $Context 500 'ask save failed'
        return
    }
    Send-AgentHttpJson $Context 200 ([ordered]@{ ok = $true; id = $askId })
}

function Stop-AgentTurnResources {
    param([hashtable]$State, [string]$TurnId)
    foreach ($trackerName in @('requestTracker', 'processTracker')) {
        $tracker = $State[$trackerName]
        if ($null -eq $tracker) { continue }
        foreach ($trackerKey in @($tracker.Keys)) {
            $entry = $tracker[$trackerKey]
            if ($entry -isnot [hashtable] -or [string]$entry['turnId'] -ne $TurnId) { continue }
            try {
                if ($trackerName -eq 'requestTracker') { if ($null -ne $entry['request']) { [void]$entry['request'].Abort() } }
                elseif ($null -ne $entry['process']) { Stop-AgentProcessTree $entry['process'] }
            } catch { }
            try { $tracker.Remove($trackerKey) } catch { }
        }
    }
}

function Invoke-AgentServerChat {
    param($Context, [hashtable]$State)
    $rawBody = Read-AgentHttpBody $Context
    $request = $null
    try { $request = $rawBody | ConvertFrom-Json } catch { $request = $null }
    if ($null -eq $request -or $request -isnot [System.Management.Automation.PSCustomObject]) { Send-AgentChatError $Context $State $rawBody 400 'request invalid'; return }
    $rawMessages = $request.messages
    if ($null -eq $rawMessages) { Send-AgentChatError $Context $State $request 400 'messages invalid'; return }
    $history = [System.Collections.Generic.List[object]]::new()
    foreach ($messageItem in @($rawMessages)) {
        if ($null -eq $messageItem) { continue }
        $roleText = [string]$messageItem.role
        if ([string]::IsNullOrWhiteSpace($roleText)) { continue }
        $history.Add([ordered]@{ role = $roleText; content = (ConvertTo-AgentContentText $messageItem.content) })
    }
    if ($history.Count -eq 0) { Send-AgentChatError $Context $State $request 400 'messages invalid'; return }
    $requestModelId = [string]$request.model
    if ([string]::IsNullOrWhiteSpace($requestModelId)) { Send-AgentChatError $Context $State $request 400 'model required'; return }
    $optionsResult = Get-AgentModelsJsonOptions ([string]$State['modelsJsonPath'])
    if (-not [bool]$optionsResult.ok) { Send-AgentChatError $Context $State $request 500 ([string]$optionsResult.error); return }
    $modelPool = @($optionsResult.options | Where-Object { [string]$_.id -eq $requestModelId })
    if ($modelPool.Count -eq 0) { Send-AgentChatError $Context $State $request 404 'model not found'; return }
    $modelEntry = Get-Random -InputObject $modelPool
    $config = @{
        baseUrl = [string]$modelEntry.baseUrl; apiKey = [string]$modelEntry.apiKey; model = [string]$modelEntry.id
        workingDirectory = [string]$State['workingDirectory']
    }
    $turnId = 'turn-' + [Guid]::NewGuid().ToString('N').Substring(0, 12)
    $wantStream = ($request.stream -is [bool] -and [bool]$request.stream)
    $eventQueue = $null
    if ($wantStream) { $eventQueue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new() }
    $turnPayload = @{ turnId = $turnId; history = @($history.ToArray()); config = $config; eventQueue = $eventQueue; state = $State }
    $turnScript = @'
param($Payload)
$ErrorActionPreference = 'Stop'
$script:agentActiveTurnId = [string]$Payload['turnId']
$script:agentRequestTracker = $Payload['state']['requestTracker']
$script:agentProcessTracker = $Payload['state']['processTracker']
try {
    return Invoke-Agent-Turn -History @($Payload['history']) -Config $Payload['config'] -EventQueue $Payload['eventQueue'] -AskStore $Payload['state']['asks']
} catch {
    return @{ ok = $false; output = ''; error = ('Agent 执行异常: ' + $_.Exception.Message); toolCalls = 0; model = [string]$Payload['config']['model']; trace = @(); errorStatus = 500; usagePrompt = 0; usageCompletion = 0; usageTotal = 0; reasoning = '' }
}
'@
    $streamState = @{
        sseStarted = $false; assistantId = 'chatcmpl-' + [Guid]::NewGuid().ToString('N').Substring(0, 20)
        created = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds(); model = [string]$config['model']
        streamedContent = [System.Text.StringBuilder]::new(); lastToolEntry = $null; nextToolIndex = 0; roleSent = $false
    }
    $turnPowerShell = $null; $turnAsync = $null; $turnResult = $null; $completedNormally = $false
    try {
        try {
            $turnPowerShell = [System.Management.Automation.PowerShell]::Create()
            $turnPowerShell.RunspacePool = $State['turnPool']
            [void]$turnPowerShell.AddScript($turnScript)
            [void]$turnPowerShell.AddArgument($turnPayload)
            $turnAsync = $turnPowerShell.BeginInvoke()
        } catch {
            Send-AgentHttpError $Context 500 ('启动 Agent 执行空间失败: ' + $_.Exception.Message)
            return
        }
        if ($wantStream) {
            $lastWrite = [DateTime]::UtcNow
            while ($true) {
                $eventItem = $null
                while ($eventQueue.TryDequeue([ref]$eventItem)) { Send-AgentServerTurnEvent $Context $streamState $eventItem; $lastWrite = [DateTime]::UtcNow }
                if ($turnAsync.IsCompleted) {
                    while ($eventQueue.TryDequeue([ref]$eventItem)) { Send-AgentServerTurnEvent $Context $streamState $eventItem }
                    break
                }
                if ((([DateTime]::UtcNow) - $lastWrite).TotalMilliseconds -gt 1000) { Write-AgentSseRaw $Context $streamState ": ping`n`n"; $lastWrite = [DateTime]::UtcNow }
                Start-Sleep -Milliseconds 15
            }
        } else {
            while (-not $turnAsync.IsCompleted) { Start-Sleep -Milliseconds 20 }
        }
        $outputs = $turnPowerShell.EndInvoke($turnAsync)
        if ($null -ne $outputs -and @($outputs).Count -gt 0) { $turnResult = @($outputs)[@($outputs).Count - 1] }
        $completedNormally = $true
    } catch {
        if (-not [bool]$streamState['sseStarted']) { try { Send-AgentHttpError $Context 500 $_.Exception.Message } catch { } }
        Stop-AgentTurnResources $State $turnId
        try { if ($null -ne $turnPowerShell -and $null -ne $turnAsync -and -not $turnAsync.IsCompleted) { [void]$turnPowerShell.BeginStop($null, $null) } } catch { }
    } finally {
        if ($completedNormally -or ($null -ne $turnAsync -and $turnAsync.IsCompleted)) {
            try { if ($null -ne $turnPowerShell) { $turnPowerShell.Dispose() } } catch { }
        }
    }
    if (-not $completedNormally) { try { $Context.Response.Close() } catch { }; return }
    if ($null -eq $turnResult) { try { Send-AgentHttpError $Context 500 'Agent 未返回结果' } catch { }; return }
    $trace = @()
    if ($null -ne $turnResult['trace']) { $trace = @($turnResult['trace']) }
    $resultModel = if ([string]::IsNullOrWhiteSpace([string]$turnResult['model'])) { [string]$config['model'] } else { [string]$turnResult['model'] }
    $emptyReply = $false
    if (-not [bool]$turnResult['ok']) {
        $errorText = [string]$turnResult['error']
        if ([string]::IsNullOrWhiteSpace($errorText)) { $errorText = '未知错误' }
        $emptyReply = ($errorText -eq '模型未生成正文')
        if (-not $emptyReply) {
            $errorStatus = [int]$turnResult['errorStatus']; if ($errorStatus -lt 400) { $errorStatus = 502 }
            $errorBody = [string]$turnResult['errorBody']; if ([string]::IsNullOrWhiteSpace($errorBody)) { $errorBody = $errorText }
            $errorIsJson = $errorBody.TrimStart().StartsWith('{')
            $logResponse = $errorBody
            if ($errorIsJson) { try { $logResponse = $errorBody | ConvertFrom-Json } catch { } }
            Add-AgentLogRecord $State $request $errorStatus $logResponse
            try {
                if ($wantStream -and [bool]$streamState['sseStarted']) {
                    Write-AgentSseEvent $Context $streamState ([ordered]@{ type = 'agent_error'; status = $errorStatus; body = $errorBody })
                    Write-AgentSseRaw $Context $streamState "data: [DONE]`n`n"
                    $Context.Response.Close()
                } elseif ($errorIsJson) {
                    Send-AgentHttpBytes $Context $errorStatus 'application/json; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes($errorBody))
                } else {
                    Send-AgentHttpError $Context $errorStatus $errorText
                }
            } catch { try { $Context.Response.Close() } catch { } }
            return
        }
    }
    $finalOutput = if ($emptyReply) { '' } else { [string]$turnResult['output'] }
    $usagePrompt = [int]$turnResult['usagePrompt']; $usageCompletion = [int]$turnResult['usageCompletion']; $usageTotal = [int]$turnResult['usageTotal']
    if ($usageTotal -le 0) { $usageTotal = $usagePrompt + $usageCompletion }
    $finalReasoning = if ($emptyReply) { '' } else { [string]$turnResult['reasoning'] }
    $message = [ordered]@{ role = 'assistant'; content = $finalOutput }
    if (-not [string]::IsNullOrEmpty($finalReasoning)) { $message['reasoning_content'] = $finalReasoning }
    $responseObject = [ordered]@{
        id = 'chatcmpl-' + [Guid]::NewGuid().ToString('N').Substring(0, 20); object = 'chat.completion'
        created = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds(); model = $resultModel
        choices = @([ordered]@{ index = 0; message = $message; finish_reason = 'stop' })
    }
    if ($usageTotal -gt 0) { $responseObject['usage'] = [ordered]@{ prompt_tokens = $usagePrompt; completion_tokens = $usageCompletion; total_tokens = $usageTotal } }
    $responseObject['agent_trace'] = @($trace)
    Add-AgentLogRecord $State $request 200 $responseObject
    if (-not $wantStream) { Send-AgentHttpJson $Context 200 $responseObject; return }
    $streamState['model'] = $resultModel
    try {
        $streamedText = $streamState['streamedContent'].ToString()
        if ($finalOutput -and -not $streamedText.EndsWith($finalOutput, [System.StringComparison]::Ordinal)) {
            $delta = [ordered]@{}
            if (-not [bool]$streamState['roleSent']) { $delta['role'] = 'assistant'; $streamState['roleSent'] = $true }
            $delta['content'] = $finalOutput
            Write-AgentSseChunk $Context $streamState $delta
        }
        Write-AgentSseChunk $Context $streamState @{} 'stop' $trace
        if ($usageTotal -gt 0) {
            Write-AgentSseEvent $Context $streamState ([ordered]@{
                id = [string]$streamState['assistantId']; object = 'chat.completion.chunk'; created = [long]$streamState['created']; model = [string]$streamState['model']; choices = @()
                usage = [ordered]@{ prompt_tokens = $usagePrompt; completion_tokens = $usageCompletion; total_tokens = $usageTotal }
            })
        }
        Write-AgentSseRaw $Context $streamState "data: [DONE]`n`n"
        $Context.Response.Close()
    } catch { try { $Context.Response.Close() } catch { } }
}

function Invoke-AgentServerRequest {
    param($Context, [hashtable]$State, [string]$WebRoot)
    try {
        $request = $Context.Request
        $method = $request.HttpMethod
        $path = $request.Url.AbsolutePath
        if ($method -eq 'GET') {
            if ($path -eq '/' -or $path -eq '/index.html') { Send-AgentStaticFile $Context ([System.IO.Path]::Combine($WebRoot, 'index.html')) 'text/html; charset=utf-8'; return }
            if ($path -eq '/api/index.html' -or $path -eq '/api/') { Send-AgentStaticFile $Context ([System.IO.Path]::Combine($WebRoot, 'api-doc.html')) 'text/html; charset=utf-8'; return }
            if ($path.StartsWith('/vendor/')) {
                $fileName = $path.Substring('/vendor/'.Length)
                if ($fileName.Length -eq 0 -or $fileName -match '[\\/]' -or $fileName.Contains('..')) { Send-AgentHttpError $Context 404 'not found'; return }
                $contentTypes = @{ '.js' = 'application/javascript; charset=utf-8'; '.css' = 'text/css; charset=utf-8'; '.html' = 'text/html; charset=utf-8' }
                $contentType = $contentTypes[[System.IO.Path]::GetExtension($fileName).ToLowerInvariant()]
                if (-not $contentType) { $contentType = 'application/octet-stream' }
                Send-AgentStaticFile $Context ([System.IO.Path]::Combine($WebRoot, 'vendor', $fileName)) $contentType
                return
            }
            if ($path -eq '/api/v1' -or $path -eq '/api/v1/' -or $path -eq '/api/v1/models') { Invoke-AgentServerModels $Context $State; return }
            if ($path.StartsWith('/api/v1/models/')) {
                $encodedModelId = $path.Substring('/api/v1/models/'.Length)
                $modelId = $encodedModelId
                try { $modelId = [System.Uri]::UnescapeDataString($encodedModelId) } catch { }
                Invoke-AgentServerModelInfo $Context $State $modelId
                return
            }
            if ($path -eq '/api/v1/log/view') {
                Send-AgentHttpJson $Context 200 @($State['logRecords'].ToArray())
                return
            }
            if ($path -eq '/api/v1/log/clear') {
                if ($null -ne $State['logRecords']) { $State['logRecords'].Clear() }
                Send-AgentHttpBytes $Context 200 'text/plain; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes('clear ok')); return
            }
            Send-AgentHttpError $Context 404 'not found'
            return
        }
        if ($method -eq 'POST') {
            if ($path -eq '/api/v1/chat/completions') { Invoke-AgentServerChat $Context $State; return }
            if ($path -eq '/api/v1/ask_user/answer') { Invoke-AgentServerAskAnswer $Context $State; return }
            Send-AgentHttpError $Context 404 'not found'
            return
        }
        $Context.Response.AddHeader('Allow', 'GET, POST')
        Send-AgentHttpError $Context 405 'method not allowed'
    } catch {
        try { Send-AgentHttpError $Context 500 $_.Exception.Message } catch { try { $Context.Response.Abort() } catch { } }
    }
}

function Show-AgentFatalDialog {
    param($Form, [string]$Message)
    try { [void][System.Windows.Forms.MessageBox]::Show($Form, $Message, 'MyLLMAgent', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) } catch { }
    try { $Form.Close() } catch { }
}

try {
    $script:engineFunctions = Get-AgentEngineFunctions
    $script:engineState = New-AgentSessionState $script:engineFunctions
    $script:turnPool = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspacePool(1, 8, $script:engineState, $Host)
    $script:turnPool.Open()
    $script:httpPool = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspacePool(1, 16, $script:engineState.Clone(), $Host)
    $script:httpPool.Open()
    $script:webRoot = [System.IO.Path]::Combine($scriptDirectory, 'web')
    $script:agentRequestTracker = [hashtable]::Synchronized(@{})
    $script:agentProcessTracker = [hashtable]::Synchronized(@{})
    $script:serverState = [hashtable]::Synchronized(@{
        modelsJsonPath = [string]$script:modelsJsonPath
        defaultModel = [string]$script:agentConfig['model']
        workingDirectory = [string]$script:agentConfig['workingDirectory']
        turnPool = $script:turnPool
        asks = [hashtable]::Synchronized(@{})
        requestTracker = $script:agentRequestTracker
        processTracker = $script:agentProcessTracker
        logRecords = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())
    })

    $script:serverListener = $null
    $script:serverPort = 0
    for ($attempt = 0; $attempt -lt 5 -and $null -eq $script:serverListener; $attempt++) {
        $candidate = $null
        try {
            $probe = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
            $probe.Start()
            $port = [int]$probe.LocalEndpoint.Port
            $probe.Stop()
            $candidate = [System.Net.HttpListener]::new()
            $candidate.Prefixes.Add("http://127.0.0.1:$port/")
            $candidate.Start()
            $script:serverListener = $candidate
            $script:serverPort = $port
        } catch {
            if ($null -ne $candidate) { try { $candidate.Close() } catch { } }
            if ($attempt -eq 4) { throw }
        }
    }
    $script:serverBaseUrl = "http://127.0.0.1:$($script:serverPort)/"

    $acceptLoopScript = @'
param($Listener, $Pool, $SharedState, $WebRoot)
$jobs = New-Object System.Collections.ArrayList
while ($Listener.IsListening) {
    $context = $null
    try { $context = $Listener.GetContext() } catch { break }
    for ($jobIndex = $jobs.Count - 1; $jobIndex -ge 0; $jobIndex--) {
        $jobItem = $jobs[$jobIndex]
        $jobDone = $false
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
        [void]$requestPowerShell.AddScript('param($Context, $State, $WebRoot) Invoke-AgentServerRequest -Context $Context -State $State -WebRoot $WebRoot')
        [void]$requestPowerShell.AddArgument($context)
        [void]$requestPowerShell.AddArgument($SharedState)
        [void]$requestPowerShell.AddArgument($WebRoot)
        $requestAsync = $requestPowerShell.BeginInvoke()
        [void]$jobs.Add(@{ ps = $requestPowerShell; async = $requestAsync })
    } catch {
        try { if ($null -ne $requestPowerShell) { $requestPowerShell.Dispose() } } catch { }
        try { $context.Response.StatusCode = 500; $context.Response.Close() } catch { }
    }
}
'@
    $script:serverRunspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
    $script:serverRunspace.ApartmentState = [System.Threading.ApartmentState]::MTA
    $script:serverRunspace.Open()
    $script:serverPowerShell = [System.Management.Automation.PowerShell]::Create()
    $script:serverPowerShell.Runspace = $script:serverRunspace
    [void]$script:serverPowerShell.AddScript($acceptLoopScript)
    [void]$script:serverPowerShell.AddArgument($script:serverListener)
    [void]$script:serverPowerShell.AddArgument($script:httpPool)
    [void]$script:serverPowerShell.AddArgument($script:serverState)
    [void]$script:serverPowerShell.AddArgument($script:webRoot)
    $script:serverAsync = $script:serverPowerShell.BeginInvoke()
} catch {
    Stop-MyLLMAgent $_
}

try {
    $webIndexPath = [System.IO.Path]::Combine($script:webRoot, 'index.html')
    if (-not [System.IO.File]::Exists($webIndexPath)) { throw "缺少界面文件: $webIndexPath" }
    $webView2LibDir = [System.IO.Path]::Combine($scriptDirectory, 'lib', 'webview2')
    $webView2Arch = if ([System.Environment]::Is64BitProcess) { 'x64' } else { 'x86' }
    foreach ($dllName in @('Microsoft.Web.WebView2.Core.dll', 'Microsoft.Web.WebView2.WinForms.dll')) {
        $dllPath = [System.IO.Path]::Combine($webView2LibDir, $dllName)
        if (-not [System.IO.File]::Exists($dllPath)) { throw "缺少 WebView2 运行库: $dllPath" }
        Add-Type -Path $dllPath
    }
    $loaderDir = [System.IO.Path]::Combine($webView2LibDir, $webView2Arch)
    if (-not [System.IO.File]::Exists([System.IO.Path]::Combine($loaderDir, 'WebView2Loader.dll'))) { throw "缺少 WebView2Loader.dll: $loaderDir" }
    $env:PATH = $loaderDir + ';' + $env:PATH

    $mainForm = [System.Windows.Forms.Form]::new()
    $mainForm.Text = 'MyLLMAgent'
    $mainForm.Size = [System.Drawing.Size]::new(1180, 860)
    $mainForm.MinimumSize = [System.Drawing.Size]::new(900, 620)
    $mainForm.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $mainForm.Font = [System.Drawing.Font]::new('Microsoft YaHei UI', 10)
    $mainForm.BackColor = [System.Drawing.Color]::FromArgb(250, 250, 250)
    $webView = [Microsoft.Web.WebView2.WinForms.WebView2]::new()
    $webView.Dock = [System.Windows.Forms.DockStyle]::Fill
    $mainForm.Controls.Add($webView)
    $webViewUserData = [System.IO.Path]::Combine([System.Environment]::GetFolderPath('LocalApplicationData'), 'MyLLMAgent', 'WebView2')
    [void][System.IO.Directory]::CreateDirectory($webViewUserData)
    $webView.CreationProperties = [Microsoft.Web.WebView2.WinForms.CoreWebView2CreationProperties]::new()
    $webView.CreationProperties.UserDataFolder = $webViewUserData

    $webView.Add_CoreWebView2InitializationCompleted({
        param($sender, $e)
        if (-not $e.IsSuccess) {
            $message = if ($null -ne $e.InitializationException) { $e.InitializationException.Message } else { '未知错误' }
            Show-AgentFatalDialog $mainForm ('WebView2 初始化失败: ' + $message)
            return
        }
        try {
            $coreWebView = $webView.CoreWebView2
            try { $coreWebView.Settings.AreDevToolsEnabled = $false } catch { }
            try { $coreWebView.Settings.IsStatusBarEnabled = $false } catch { }
            $coreWebView.Add_NewWindowRequested({
                param($s, $args)
                $args.Handled = $true
                try { Start-Process $args.Uri } catch { }
            })
            $coreWebView.Add_NavigationStarting({
                param($s, $args)
                if ($args.Uri -eq 'about:blank' -or $args.Uri.StartsWith($script:serverBaseUrl)) { return }
                $args.Cancel = $true
                try { Start-Process $args.Uri } catch { }
            })
            $webView.Source = [Uri]$script:serverBaseUrl
        } catch {
            Show-AgentFatalDialog $mainForm ('WebView2 初始化失败: ' + $_.Exception.Message)
        }
    })
    $mainForm.Add_Shown({
        param($sender, $e)
        try { [void]$webView.EnsureCoreWebView2Async($null) } catch { Show-AgentFatalDialog $mainForm ('WebView2 初始化失败: ' + $_.Exception.Message) }
    })
} catch {
    Stop-MyLLMAgent $_
}

try {
    [System.Windows.Forms.Application]::Run($mainForm)
    try { if ($null -ne $script:serverListener) { $script:serverListener.Stop(); $script:serverListener.Close() } } catch { }
    try { if ($null -ne $script:serverPowerShell -and $null -ne $script:serverAsync) { [void]$script:serverPowerShell.BeginStop($null, $null) } } catch { }
    try { if ($null -ne $script:serverPowerShell) { $script:serverPowerShell.Dispose() } } catch { }
    try { if ($null -ne $script:serverRunspace) { $script:serverRunspace.Close(); $script:serverRunspace.Dispose() } } catch { }
    try { if ($null -ne $script:httpPool) { $script:httpPool.Close(); $script:httpPool.Dispose() } } catch { }
    try { if ($null -ne $script:turnPool) { $script:turnPool.Close(); $script:turnPool.Dispose() } } catch { }
    try { if ($null -ne $mainForm) { $mainForm.Dispose() } } catch { }
} catch {
    Stop-MyLLMAgent $_
}
