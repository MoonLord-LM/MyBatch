# MyLLMAgent 本地 Agent（WebView2 界面）
#
# 开源地址: https://github.com/MoonLord-LM/MyBatch
#
# 功能：
#     基于 OpenAI 兼容接口（默认 LM Studio: http://127.0.0.1:1234/v1）的本地 LLM Agent
#     界面复用 llm-agent 页面（WebView2 内嵌显示），Markdown 渲染、推理过程、工具调用分组、提问卡片、
#     模型报错自动切换、复制对话（JSON）、一键清空对话等均由页面 HTML/JS 完成
#     本脚本只负责：本地 HTTP 服务（静态页面 + /api/v1/models、/api/v1/models/{id}、/api/v1/chat/completions、
#     /api/v1/ask_user/answer、/api/v1/log/view、/api/v1/log/clear，对话接口支持 SSE 流式与非流式 JSON，与 llm-agent 一致）
#     以及 5 个基础工具：read_file、write_file、run_file、sub_agent（同步）、ask_user
#
# 配置文件：
#     直接使用 CodeBuddy 配置文件：%USERPROFILE%\.codebuddy\models.json（可用环境变量 MYLLM_AGENT_MODELS_JSON 或参数 -ModelsJson 指定）
#     修改配置后可在界面点击「刷新模型」或重启程序生效，程序不会写入该文件
#     模型字段：models[].id / url / apiKey / name / vendor / desc（同 id 多条配置会随机负载均衡，与 llm-agent / llm-proxy 一致）
#     可选 Agent 字段：agent.workingDirectory（默认工作目录）/ agent.model（默认模型，列表中排在最前）
#     兼容旧版：读取 %APPDATA%\MyLLMAgent\settings.json 中的 workingDirectory 作为默认工作目录
#     环境变量：MYLLM_AGENT_MODELS_JSON / MYLLM_AGENT_WORKING_DIRECTORY / MYLLM_AGENT_MODEL
#     命令行参数：-ModelsJson / -WorkingDirectory / -Model
#     调用日志：保存在内存中（timestamp / request / code / response，最多保留最近 100 条，重启后清空）
#
# 运行方式：
#     powershell -NoProfile -ExecutionPolicy Bypass -File "MyLLMAgent.ps1"
#
# 目录结构：
#     gui\MyLLMAgent.ps1                本脚本（HTTP 服务 + 工具执行 + WebView2 宿主）
#     gui\web\index.html                 界面页面（来自 llm-agent 页面，改为本地 API 地址）
#     gui\web\api-doc.html               本地 API 文档页面（/api/index.html）
#     gui\web\vendor\                    markdown-it / DOMPurify / highlight.js 本地库
#     gui\lib\webview2\                  Microsoft.Web.WebView2 SDK 运行库（缺失时自动从 NuGet 下载到 %LOCALAPPDATA%\MyLLMAgent\WebView2SDK）
#
# 代码结构：
#     1: 通用基础设置
#     2: 程序全局设置
#     3: 核心功能（工具、模型请求、Agent 轮次）
#     4: 本地 HTTP 服务（静态页面 + API）
#     5: 窗体与 WebView2 宿主
#     6: 程序启动与清理

param(
    [string]$Model = '',
    [string]$WorkingDirectory = '',
    [string]$ModelsJson = ''
)

# ———————————————————————————————— 1: 通用基础设置 ————————————————————————————————

# 异常处理
function Handle-Exception {
    param([Parameter(Mandatory=$true)][System.Management.Automation.ErrorRecord]$ErrorRecord)
    ''
    "[ Error ] Message: $($ErrorRecord.Exception.Message)"
    if ($ErrorRecord.InvocationInfo) {
        "[ Error ] Line: $($ErrorRecord.InvocationInfo.ScriptLineNumber)"
        if ($ErrorRecord.InvocationInfo.Line) {
            "[ Error ] Code: $($ErrorRecord.InvocationInfo.Line.Trim())"
        }
    }
    ''
}

try {
    # 设置更现代的窗口样式
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()
    [System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)
    # 修改输出编码前先访问语言信息，避免系统公共对话框变成英文
    Get-Culture > $null
    Get-UICulture > $null
    [System.Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    # 加载 Win32 API，启用高 DPI 感知
    $win32ApiCode =
@'
    using System;
    using System.Runtime.InteropServices;
    public static class MyLLMAgentWin32API {
        [DllImport("user32.dll")]
        public static extern bool SetProcessDPIAware();
        [DllImport("user32.dll")]
        public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    }
'@
    Add-Type -TypeDefinition $win32ApiCode
    $dpiResult = $false
    try {
        $dpiResult = [MyLLMAgentWin32API]::SetProcessDpiAwarenessContext([IntPtr](-4))
    } catch { }
    if (-not $dpiResult) {
        try { [void][MyLLMAgentWin32API]::SetProcessDPIAware() } catch { }
    }
    $scriptDirectory = if ($PSScriptRoot) { $PSScriptRoot } else { [System.IO.Directory]::GetCurrentDirectory() }
    $systemDirectory = [System.Environment]::SystemDirectory
    $workingEncoding = [System.Text.UTF8Encoding]::new($false)
    # 有界字节缓冲：供 run_file 异步读取子进程输出，超出上限的字节直接丢弃，避免超长输出占满内存
    if (-not ('BoundedByteBuffer' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.IO;
public sealed class BoundedByteBuffer : Stream {
    private readonly MemoryStream _inner = new MemoryStream();
    private readonly int _maxBytes;
    public bool Truncated { get; private set; }
    public BoundedByteBuffer(int maxBytes) { _maxBytes = Math.Max(0, maxBytes); }
    public byte[] ToArray() { return _inner.ToArray(); }
    public override bool CanRead { get { return false; } }
    public override bool CanSeek { get { return false; } }
    public override bool CanWrite { get { return true; } }
    public override long Length { get { return _inner.Length; } }
    public override long Position { get { return _inner.Position; } set { throw new NotSupportedException(); } }
    public override void Flush() { }
    public override int Read(byte[] buffer, int offset, int count) { throw new NotSupportedException(); }
    public override long Seek(long offset, SeekOrigin origin) { throw new NotSupportedException(); }
    public override void SetLength(long value) { throw new NotSupportedException(); }
    public override void Write(byte[] buffer, int offset, int count) {
        if (count <= 0) { return; }
        int remaining = _maxBytes - (int)_inner.Length;
        if (remaining <= 0) { Truncated = true; return; }
        if (count > remaining) { _inner.Write(buffer, offset, remaining); Truncated = true; }
        else { _inner.Write(buffer, offset, count); }
    }
    protected override void Dispose(bool disposing) {
        if (disposing) { _inner.Dispose(); }
        base.Dispose(disposing);
    }
}
'@
    }
} catch {
    Handle-Exception $_
    pause
    exit 1
}

# ———————————————————————————————— 2: 程序全局设置 ————————————————————————————————

try {
    # CodeBuddy 配置文件路径（直接复用 CodeBuddy 的模型配置文件，可由环境变量或命令行参数覆盖）
    $userProfileDir = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::UserProfile)
    if ([string]::IsNullOrWhiteSpace($userProfileDir)) { $userProfileDir = [string]$env:USERPROFILE }
    $script:modelsJsonPath = [System.IO.Path]::Combine($userProfileDir, '.codebuddy', 'models.json')
    $envModelsJson = [System.Environment]::GetEnvironmentVariable('MYLLM_AGENT_MODELS_JSON')
    if (-not [string]::IsNullOrWhiteSpace($envModelsJson)) { $script:modelsJsonPath = $envModelsJson.Trim() }
    if (-not [string]::IsNullOrWhiteSpace($ModelsJson)) { $script:modelsJsonPath = $ModelsJson.Trim() }
    # 旧版用户设置文件：只读取其中保存的默认工作目录（兼容旧配置）
    $appDataDir = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::ApplicationData)
    $script:settingsFilePath = [System.IO.Path]::Combine($appDataDir, 'MyLLMAgent', 'settings.json')
    # 读取旧版用户设置文件中的默认工作目录
    function Read-Agent-UserSettings {
        param([string]$SettingsFilePath)
        if ([string]::IsNullOrWhiteSpace($SettingsFilePath)) { return '' }
        if (-not [System.IO.File]::Exists($SettingsFilePath)) { return '' }
        try {
            $settingsText = [System.IO.File]::ReadAllText($SettingsFilePath, [System.Text.Encoding]::UTF8)
            if ([string]::IsNullOrWhiteSpace($settingsText)) { return '' }
            $settingsObject = $settingsText | ConvertFrom-Json
            if ($null -ne $settingsObject -and $null -ne $settingsObject.workingDirectory) {
                return [string]$settingsObject.workingDirectory
            }
        } catch { }
        return ''
    }
    # 读取 models.json 中的可选 agent 字段（文件不存在或读取失败时返回空配置）
    function Read-Agent-ConfigFile {
        param([string]$ConfigPath)
        $config = @{ workingDirectory = ''; model = '' }
        if ([string]::IsNullOrWhiteSpace($ConfigPath) -or -not [System.IO.File]::Exists($ConfigPath)) { return $config }
        try {
            $configText = [System.IO.File]::ReadAllText($ConfigPath, [System.Text.Encoding]::UTF8)
            if ([string]::IsNullOrWhiteSpace($configText)) { return $config }
            $configObject = $configText | ConvertFrom-Json
            if ($null -eq $configObject -or $null -eq $configObject.agent) { return $config }
            foreach ($configProperty in $configObject.agent.PSObject.Properties) {
                $configKey = [string]$configProperty.Name
                if (-not $config.ContainsKey($configKey) -or $null -eq $configProperty.Value) { continue }
                $config[$configKey] = [string]$configProperty.Value
            }
        } catch { }
        return $config
    }
    # 读取配置文件并应用用户设置、环境变量、命令行参数覆盖，得到默认工作目录与默认模型
    $readResult = Read-Agent-ConfigFile -ConfigPath $script:modelsJsonPath
    $workingDirText = [string]$readResult['workingDirectory']
    $defaultModelText = [string]$readResult['model']
    $savedWorkingDir = Read-Agent-UserSettings -SettingsFilePath $script:settingsFilePath
    if (-not [string]::IsNullOrWhiteSpace($savedWorkingDir)) { $workingDirText = $savedWorkingDir }
    $envWorkingDirectory = [System.Environment]::GetEnvironmentVariable('MYLLM_AGENT_WORKING_DIRECTORY')
    if (-not [string]::IsNullOrWhiteSpace($envWorkingDirectory)) { $workingDirText = $envWorkingDirectory.Trim() }
    $envModel = [System.Environment]::GetEnvironmentVariable('MYLLM_AGENT_MODEL')
    if (-not [string]::IsNullOrWhiteSpace($envModel)) { $defaultModelText = $envModel.Trim() }
    if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) { $workingDirText = $WorkingDirectory.Trim() }
    if (-not [string]::IsNullOrWhiteSpace($Model)) { $defaultModelText = $Model.Trim() }
    $workingDirText = [System.Environment]::ExpandEnvironmentVariables($workingDirText)
    if ([string]::IsNullOrWhiteSpace($workingDirText)) { $workingDirText = $scriptDirectory }
    if (-not [System.IO.Path]::IsPathRooted($workingDirText)) {
        $workingDirText = [System.IO.Path]::Combine($scriptDirectory, $workingDirText)
    }
    try { $workingDirText = [System.IO.Path]::GetFullPath($workingDirText) } catch { }
    if (-not [System.IO.Directory]::Exists($workingDirText)) { $workingDirText = $scriptDirectory }
    $script:agentConfig = @{
        workingDirectory = $workingDirText
        model = $defaultModelText.Trim()
    }
} catch {
    Handle-Exception $_
    pause
    exit 1
}

# ———————————————————————————————— 3: 核心功能（工具、模型请求、Agent 轮次） ————————————————————————————————

try {
function ConvertTo-NormalizedBaseUrl {
    param([string]$BaseUrl)
    $baseUrlText = if ($null -eq $BaseUrl) { '' } else { $BaseUrl.Trim() }
    if ($baseUrlText.Length -eq 0) {
        $baseUrlText = 'http://127.0.0.1:1234/v1'
    }
    $baseUrlText = $baseUrlText.TrimEnd('/')
    $baseUrlText = [regex]::Replace($baseUrlText, '(?i)/(chat/completions|models)$', '').TrimEnd('/')
    if ($baseUrlText -notmatch '(?i)/v\d+[a-z0-9.]*$') {
        $baseUrlText += '/v1'
    }
    return $baseUrlText
}

function Resolve-AgentPath {
        param([string]$Path, [string]$BaseDirectory)
        if ($null -eq $Path) { return '' }
        $pathText = $Path.Trim()
        if ($pathText.Length -ge 2 -and $pathText.StartsWith('"') -and $pathText.EndsWith('"')) {
            $pathText = $pathText.Substring(1, $pathText.Length - 2)
        }
        $pathText = [System.Environment]::ExpandEnvironmentVariables($pathText)
        if ([string]::IsNullOrWhiteSpace($pathText)) { return '' }
        if (-not [System.IO.Path]::IsPathRooted($pathText)) {
            $baseText = if ([string]::IsNullOrWhiteSpace($BaseDirectory)) { [System.IO.Directory]::GetCurrentDirectory() } else { $BaseDirectory }
            $pathText = [System.IO.Path]::Combine($baseText, $pathText)
        }
        try {
            return [System.IO.Path]::GetFullPath($pathText)
        } catch {
            return $pathText
        }
    }
function Resolve-AgentCommandPath {
        param([string]$Path, [string]$BaseDirectory)
        $resolvedPath = Resolve-AgentPath -Path $Path -BaseDirectory $BaseDirectory
        if ([System.IO.File]::Exists($resolvedPath)) { return $resolvedPath }
        $trimmedPath = if ($null -eq $Path) { '' } else { $Path.Trim().Trim('"') }
        if ($trimmedPath.Length -gt 0 -and $trimmedPath -notmatch '[\\/]') {
            $extensions = @('', '.exe', '.bat', '.cmd', '.py')
            $pathText = [System.Environment]::GetEnvironmentVariable('PATH')
            if (-not [string]::IsNullOrEmpty($pathText)) {
                foreach ($dirText in $pathText.Split(';')) {
                    $cleanDir = $dirText.Trim().Trim('"')
                    if ($cleanDir.Length -eq 0) { continue }
                    foreach ($extensionText in $extensions) {
                        $candidatePath = [System.IO.Path]::Combine($cleanDir, $trimmedPath + $extensionText)
                        if ([System.IO.File]::Exists($candidatePath)) {
                            try { return [System.IO.Path]::GetFullPath($candidatePath) } catch { return $candidatePath }
                        }
                    }
                }
            }
        }
        return $resolvedPath
    }
function ConvertTo-AgentIntValue {
        param($Value, [string]$Name, [int]$DefaultValue)
        if ($null -eq $Value) { return @{ ok = $true; value = $DefaultValue } }
        if ($Value -is [string] -and $Value.Trim().Length -eq 0) { return @{ ok = $true; value = $DefaultValue } }
        $valueText = if ($Value -is [string]) { $Value.Trim() } else { [string]$Value }
        $parsedValue = 0
        if (-not [int]::TryParse($valueText, [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsedValue)) {
            return @{ ok = $false; error = "参数 $Name 必须是整数，当前值: $valueText" }
        }
        if ($parsedValue -le 0) {
            return @{ ok = $false; error = "参数 $Name 必须大于 0，当前值: $parsedValue" }
        }
        return @{ ok = $true; value = $parsedValue }
    }
function Get-AgentPreviewText {
        param([string]$Text, [int]$MaxLength = 600)
        if ($null -eq $Text) { return '' }
        if ($MaxLength -lt 1) { $MaxLength = 1 }
        if ($Text.Length -le $MaxLength) { return $Text }
        return $Text.Substring(0, $MaxLength) + "`n...[已截断]"
    }
function Get-AgentEncodingInfo {
        param([string]$FilePath)
        $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
        $encodingInfo = @{
            Encoding = $utf8NoBom
            EncodingName = 'utf-8'
            HasBom = $false
            IsBinary = $false
        }
        $fileShare = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
        $fileStream = [System.IO.File]::Open($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $fileShare)
        try {
            if ($fileStream.Length -le 0) { return $encodingInfo }
            $buffer = New-Object byte[] 65536
            $readCount = $fileStream.Read($buffer, 0, $buffer.Length)
            if ($readCount -le 0) { return $encodingInfo }
            if ($readCount -ge 3 -and $buffer[0] -eq 0xEF -and $buffer[1] -eq 0xBB -and $buffer[2] -eq 0xBF) {
                $encodingInfo['Encoding'] = [System.Text.UTF8Encoding]::new($true)
                $encodingInfo['EncodingName'] = 'utf-8'
                $encodingInfo['HasBom'] = $true
                return $encodingInfo
            }
            if ($readCount -ge 4 -and $buffer[0] -eq 0xFF -and $buffer[1] -eq 0xFE -and $buffer[2] -eq 0x00 -and $buffer[3] -eq 0x00) {
                $encodingInfo['Encoding'] = [System.Text.UTF32Encoding]::new($false, $true)
                $encodingInfo['EncodingName'] = 'utf-32le'
                $encodingInfo['HasBom'] = $true
                return $encodingInfo
            }
            if ($readCount -ge 4 -and $buffer[0] -eq 0x00 -and $buffer[1] -eq 0x00 -and $buffer[2] -eq 0xFE -and $buffer[3] -eq 0xFF) {
                $encodingInfo['Encoding'] = [System.Text.UTF32Encoding]::new($true, $true)
                $encodingInfo['EncodingName'] = 'utf-32be'
                $encodingInfo['HasBom'] = $true
                return $encodingInfo
            }
            if ($readCount -ge 2 -and $buffer[0] -eq 0xFF -and $buffer[1] -eq 0xFE) {
                $encodingInfo['Encoding'] = [System.Text.UnicodeEncoding]::new($false, $true)
                $encodingInfo['EncodingName'] = 'utf-16le'
                $encodingInfo['HasBom'] = $true
                return $encodingInfo
            }
            if ($readCount -ge 2 -and $buffer[0] -eq 0xFE -and $buffer[1] -eq 0xFF) {
                $encodingInfo['Encoding'] = [System.Text.UnicodeEncoding]::new($true, $true)
                $encodingInfo['EncodingName'] = 'utf-16be'
                $encodingInfo['HasBom'] = $true
                return $encodingInfo
            }
            for ($byteIndex = 0; $byteIndex -lt $readCount; $byteIndex++) {
                if ($buffer[$byteIndex] -eq 0) {
                    $encodingInfo['IsBinary'] = $true
                    return $encodingInfo
                }
            }
            $strictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
            $testLength = $readCount
            $isUtf8 = $false
            for ($tryIndex = 0; $tryIndex -le 3 -and $testLength -gt 0; $tryIndex++) {
                try {
                    [void]$strictUtf8.GetString($buffer, 0, $testLength)
                    $isUtf8 = $true
                    break
                } catch {
                    $testLength--
                }
            }
            if ($isUtf8) { return $encodingInfo }
            $encodingInfo['Encoding'] = [System.Text.Encoding]::Default
            if ($encodingInfo['Encoding'].CodePage -eq 936) {
                $encodingInfo['EncodingName'] = 'gbk'
            } else {
                $encodingInfo['EncodingName'] = $encodingInfo['Encoding'].WebName
            }
            return $encodingInfo
        } finally {
            $fileStream.Dispose()
        }
    }
function Split-AgentTextLines {
        param([string]$Text)
        if ($null -eq $Text) { $Text = '' }
        $newline = if ($Text.Contains("`n")) { if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" } } elseif ($Text.Contains("`r")) { "`r" } else { "`r`n" }
        $normalized = $Text.Replace("`r`n", "`n").Replace("`r", "`n")
        $trailingNewline = $false
        if ($normalized.EndsWith("`n")) {
            $trailingNewline = $true
            $normalized = $normalized.Substring(0, $normalized.Length - 1)
        }
        $lines = @()
        if ($Text.Length -gt 0) {
            if ($normalized.Length -eq 0) { $lines = @('') } else { $lines = @($normalized.Split("`n")) }
        }
        return @{
            Lines = [string[]]$lines
            TrailingNewline = $trailingNewline
            Newline = $newline
        }
    }
function Read-File-Tool {
        param($Arguments, [hashtable]$Config)
        $rawPath = [string]$Arguments['path']
        if ([string]::IsNullOrWhiteSpace($rawPath)) {
            return [ordered]@{ ok = $false; error = '缺少必填参数 path' }
        }
        $resolvedPath = Resolve-AgentPath -Path $rawPath -BaseDirectory ([string]$Config['workingDirectory'])
        if ([System.IO.Directory]::Exists($resolvedPath)) {
            return [ordered]@{ ok = $false; path = $resolvedPath; error = '目标是目录，不是文件' }
        }
        if (-not [System.IO.File]::Exists($resolvedPath)) {
            return [ordered]@{ ok = $false; path = $resolvedPath; error = "文件不存在: $resolvedPath" }
        }
        $startResult = ConvertTo-AgentIntValue -Value $Arguments['start_line'] -Name 'start_line' -DefaultValue 1
        if (-not $startResult['ok']) {
            return [ordered]@{ ok = $false; path = $resolvedPath; error = [string]$startResult['error'] }
        }
        $startLine = [int]$startResult['value']
        $endLine = 0
        $rawEndLine = $Arguments['end_line']
        if ($null -ne $rawEndLine -and -not ($rawEndLine -is [string] -and $rawEndLine.Trim().Length -eq 0)) {
            $endResult = ConvertTo-AgentIntValue -Value $rawEndLine -Name 'end_line' -DefaultValue 0
            if (-not $endResult['ok']) {
                return [ordered]@{ ok = $false; path = $resolvedPath; error = [string]$endResult['error'] }
            }
            $endLine = [int]$endResult['value']
            if ($endLine -lt $startLine) {
                return [ordered]@{ ok = $false; path = $resolvedPath; error = "end_line ($endLine) 不能小于 start_line ($startLine)" }
            }
        }
        $fileInfo = [System.IO.FileInfo]::new($resolvedPath)
        $encodingInfo = Get-AgentEncodingInfo -FilePath $resolvedPath
        $modifiedTimeText = $fileInfo.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
        if ($encodingInfo['IsBinary']) {
            return [ordered]@{
                ok = $false
                path = $resolvedPath
                size_bytes = [int64]$fileInfo.Length
                modified_time = $modifiedTimeText
                encoding = [string]$encodingInfo['EncodingName']
                has_bom = [bool]$encodingInfo['HasBom']
                is_binary = $true
                error = '目标是二进制文件，不支持按文本读取'
            }
        }
        $contentBuilder = [System.Text.StringBuilder]::new()
        $totalLines = 0
        $returnedLines = 0
        $fileShare = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
        $fileStream = [System.IO.File]::Open($resolvedPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $fileShare)
        $reader = [System.IO.StreamReader]::new($fileStream, $encodingInfo['Encoding'], $true)
        try {
            while ($true) {
                $lineText = $reader.ReadLine()
                if ($null -eq $lineText) { break }
                $totalLines++
                if ($totalLines -lt $startLine) { continue }
                if ($endLine -gt 0 -and $totalLines -gt $endLine) { continue }
                if ($returnedLines -gt 0) { [void]$contentBuilder.Append("`n") }
                [void]$contentBuilder.Append($lineText)
                $returnedLines++
            }
        } finally {
            $reader.Dispose()
            $fileStream.Dispose()
        }
        $actualEndLine = 0
        if ($returnedLines -gt 0) { $actualEndLine = $startLine + $returnedLines - 1 }
        # 限制返回给模型的字符数（参考 llm-agent 服务端 read_file 的 max_chars 截断逻辑）
        $maxChars = 50000
        $rawMaxChars = $Arguments['max_chars']
        if ($null -ne $rawMaxChars -and -not ($rawMaxChars -is [string] -and $rawMaxChars.Trim().Length -eq 0)) {
            $maxResult = ConvertTo-AgentIntValue -Value $rawMaxChars -Name 'max_chars' -DefaultValue 50000
            if (-not $maxResult['ok']) {
                return [ordered]@{ ok = $false; path = $resolvedPath; error = [string]$maxResult['error'] }
            }
            $maxChars = [Math]::Min([int]$maxResult['value'], 50000)
        }
        $contentText = $contentBuilder.ToString()
        $truncated = $false
        if ($contentText.Length -gt $maxChars) {
            $cutIndex = $maxChars
            if ($cutIndex -gt 0 -and $cutIndex -lt $contentText.Length -and [char]::IsLowSurrogate($contentText[$cutIndex])) { $cutIndex-- }
            $contentText = $contentText.Substring(0, $cutIndex)
            $truncated = $true
        }
        return [ordered]@{
            ok = $true
            path = $resolvedPath
            size_bytes = [int64]$fileInfo.Length
            modified_time = $modifiedTimeText
            encoding = [string]$encodingInfo['EncodingName']
            has_bom = [bool]$encodingInfo['HasBom']
            total_lines = $totalLines
            start_line = $startLine
            end_line = $actualEndLine
            returned_lines = $returnedLines
            truncated = $truncated
            content = $contentText
        }
    }
function New-AgentFileBackup {
        param([string]$Path)
        if ([string]::IsNullOrWhiteSpace($Path) -or -not [System.IO.File]::Exists($Path)) {
            return @{ ok = $true; backup = $null; error = '' }
        }
        try {
            $backupDir = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), 'my-llm-agent-backups')
            if (-not [System.IO.Directory]::Exists($backupDir)) {
                [void][System.IO.Directory]::CreateDirectory($backupDir)
            }
            # 文件名：时间戳-64位随机十六进制[.原扩展名]（与 llm-agent 最新备份命名一致）
            $randomHex = [Guid]::NewGuid().ToString('N') + [Guid]::NewGuid().ToString('N')
            $fileExtension = [System.IO.Path]::GetExtension($Path)
            $backupName = [DateTime]::Now.ToString('yyyyMMdd-HHmmss') + '-' + $randomHex
            if (-not [string]::IsNullOrEmpty($fileExtension)) { $backupName += $fileExtension }
            $backupPath = [System.IO.Path]::Combine($backupDir, $backupName)
            [System.IO.File]::Copy($Path, $backupPath, $false)
            return @{ ok = $true; backup = $backupPath; error = '' }
        } catch {
            return @{ ok = $false; backup = $null; error = '备份失败，未写入文件' }
        }
    }
function Write-File-Tool {
        param($Arguments, [hashtable]$Config)
        $rawPath = [string]$Arguments['path']
        if ([string]::IsNullOrWhiteSpace($rawPath)) {
            return [ordered]@{ ok = $false; modified = $false; error = '缺少必填参数 path' }
        }
        if (-not $Arguments.ContainsKey('content') -or $null -eq $Arguments['content']) {
            return [ordered]@{ ok = $false; modified = $false; error = '缺少必填参数 content' }
        }
        $contentText = [string]$Arguments['content']
        $resolvedPath = Resolve-AgentPath -Path $rawPath -BaseDirectory ([string]$Config['workingDirectory'])
        if ([System.IO.Directory]::Exists($resolvedPath)) {
            return [ordered]@{ ok = $false; modified = $false; path = $resolvedPath; error = '目标是目录，不能写入文件' }
        }
        $hasStartLine = $false
        $rawStartLine = $Arguments['start_line']
        if ($null -ne $rawStartLine -and -not ($rawStartLine -is [string] -and $rawStartLine.Trim().Length -eq 0)) {
            $hasStartLine = $true
        }
        $hasOriginalParam = $Arguments.ContainsKey('original_content') -and $null -ne $Arguments['original_content']
        $fileExisted = [System.IO.File]::Exists($resolvedPath)
        $encodingInfo = @{
            Encoding = [System.Text.UTF8Encoding]::new($false)
            EncodingName = 'utf-8'
            HasBom = $false
            IsBinary = $false
        }
        $oldText = ''
        if ($fileExisted) {
            $encodingInfo = Get-AgentEncodingInfo -FilePath $resolvedPath
            if ($encodingInfo['IsBinary']) {
                return [ordered]@{ ok = $false; modified = $false; path = $resolvedPath; error = '目标是二进制文件，不支持文本写入' }
            }
            $oldText = [System.IO.File]::ReadAllText($resolvedPath, $encodingInfo['Encoding'])
            if ($encodingInfo['HasBom'] -and $oldText.Length -gt 0 -and $oldText[0] -eq [char]0xFEFF) {
                $oldText = $oldText.Substring(1)
            }
        }
        $oldDetail = Split-AgentTextLines -Text $oldText
        $oldLines = @($oldDetail['Lines'])
        $oldCount = $oldLines.Count
        # 省略 start_line：覆盖整个文件（文件不存在则创建）
        if (-not $hasStartLine) {
            if ($hasOriginalParam) {
                $expectedDetail = Split-AgentTextLines -Text ([string]$Arguments['original_content'])
                $expectedLines = @($expectedDetail['Lines'])
                $oldJoined = (@($oldLines) -join "`n")
                $expectedJoined = (@($expectedLines) -join "`n")
                if ($oldJoined -cne $expectedJoined) {
                    return [ordered]@{
                        ok = $false
                        modified = $false
                        path = $resolvedPath
                        validation_failed = $true
                        error = '原始内容校验失败，文件未修改'
                        expected_lines = $expectedLines.Count
                        actual_total_lines = $oldCount
                        actual_preview = Get-AgentPreviewText -Text $oldJoined -MaxLength 600
                    }
                }
            }
            $parentDir = [System.IO.Path]::GetDirectoryName($resolvedPath)
            if (-not [string]::IsNullOrEmpty($parentDir) -and -not [System.IO.Directory]::Exists($parentDir)) {
                [void][System.IO.Directory]::CreateDirectory($parentDir)
            }
            $backupPath = $null
            if ($fileExisted) {
                $backupResult = New-AgentFileBackup -Path $resolvedPath
                if (-not $backupResult['ok']) {
                    return [ordered]@{ ok = $false; modified = $false; path = $resolvedPath; error = [string]$backupResult['error'] }
                }
                $backupPath = $backupResult['backup']
            }
            [System.IO.File]::WriteAllText($resolvedPath, $contentText, $encodingInfo['Encoding'])
            $newDetail = Split-AgentTextLines -Text $contentText
            $newLines = @($newDetail['Lines'])
            $writtenInfo = [System.IO.FileInfo]::new($resolvedPath)
            $actionText = if ($fileExisted) { 'overwrite' } else { 'create' }
            return [ordered]@{
                ok = $true
                modified = $true
                path = $resolvedPath
                created = (-not $fileExisted)
                action = $actionText
                backup = $backupPath
                size_bytes = [int64]$writtenInfo.Length
                modified_time = $writtenInfo.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
                total_lines = $newLines.Count
                encoding = [string]$encodingInfo['EncodingName']
                has_bom = [bool]$encodingInfo['HasBom']
            }
        }
        # 提供 start_line：局部替换或插入，必须先校验再写入
        if (-not $fileExisted) {
            return [ordered]@{ ok = $false; modified = $false; path = $resolvedPath; error = '文件不存在，无法按行替换；新建文件请省略 start_line' }
        }
        $startResult = ConvertTo-AgentIntValue -Value $rawStartLine -Name 'start_line' -DefaultValue 0
        if (-not $startResult['ok']) {
            return [ordered]@{ ok = $false; modified = $false; path = $resolvedPath; error = [string]$startResult['error'] }
        }
        $startLine = [int]$startResult['value']
        $startIndex = $startLine - 1
        $originalText = if ($hasOriginalParam) { [string]$Arguments['original_content'] } else { '' }
        $isInsert = ($originalText.Length -eq 0)
        $removeCount = 0
        if ($isInsert) {
            if ($startIndex -lt 0 -or $startIndex -gt $oldCount) {
                return [ordered]@{
                    ok = $false
                    modified = $false
                    path = $resolvedPath
                    error = "start_line ($startLine) 超出范围，文件共 $oldCount 行，插入位置允许 1..$($oldCount + 1)"
                }
            }
        } else {
            $blockDetail = Split-AgentTextLines -Text $originalText
            $blockLines = @($blockDetail['Lines'])
            $blockCount = $blockLines.Count
            if ($startIndex -lt 0 -or ($startIndex + $blockCount) -gt $oldCount) {
                $actualPreviewText = ''
                if ($startIndex -ge 0 -and $startIndex -lt $oldCount) {
                    $actualPreviewText = (@($oldLines[$startIndex..($oldCount - 1)]) -join "`n")
                }
                return [ordered]@{
                    ok = $false
                    modified = $false
                    path = $resolvedPath
                    validation_failed = $true
                    error = "原始内容校验失败，文件未修改：起始行 $startLine 与原始内容行数 $blockCount 超出文件总行数 $oldCount"
                    actual_total_lines = $oldCount
                    actual_preview = Get-AgentPreviewText -Text $actualPreviewText -MaxLength 600
                }
            }
            for ($lineOffset = 0; $lineOffset -lt $blockCount; $lineOffset++) {
                $expectedLine = [string]$blockLines[$lineOffset]
                $actualLine = [string]$oldLines[$startIndex + $lineOffset]
                if (-not [string]::Equals($actualLine, $expectedLine, [System.StringComparison]::Ordinal)) {
                    $actualEndIndex = [Math]::Min($oldCount - 1, $startIndex + $blockCount - 1)
                    $actualPreviewText = (@($oldLines[$startIndex..$actualEndIndex]) -join "`n")
                    $mismatchLine = $startLine + $lineOffset
                    $expectedSnippet = Get-AgentPreviewText -Text $expectedLine -MaxLength 120
                    $actualSnippet = Get-AgentPreviewText -Text $actualLine -MaxLength 120
                    return [ordered]@{
                        ok = $false
                        modified = $false
                        path = $resolvedPath
                        validation_failed = $true
                        mismatch_line = $mismatchLine
                        error = "原始内容校验失败，文件未修改：第 $mismatchLine 行不匹配（期望: $expectedSnippet ；实际: $actualSnippet）"
                        expected_lines = $blockCount
                        actual_total_lines = $oldCount
                        actual_preview = Get-AgentPreviewText -Text $actualPreviewText -MaxLength 600
                    }
                }
            }
            $removeCount = $blockCount
        }
        # 校验通过后，在内存中构建新内容
        $contentDetail = Split-AgentTextLines -Text $contentText
        $newContentLines = @($contentDetail['Lines'])
        $beforeLines = @()
        if ($startIndex -gt 0) { $beforeLines = @($oldLines[0..($startIndex - 1)]) }
        $afterStartIndex = $startIndex + $removeCount
        $afterLines = @()
        if ($afterStartIndex -lt $oldCount) { $afterLines = @($oldLines[$afterStartIndex..($oldCount - 1)]) }
        $newLines = @($beforeLines) + @($newContentLines) + @($afterLines)
        $oldTrailing = [bool]$oldDetail['TrailingNewline']
        $contentTrailing = [bool]$contentDetail['TrailingNewline']
        $touchesEnd = (($startIndex + $removeCount) -ge $oldCount)
        $newTrailing = $oldTrailing
        if ($touchesEnd) {
            if ($newContentLines.Count -eq 0) {
                $newTrailing = $oldTrailing
            } elseif ($isInsert) {
                $newTrailing = $contentTrailing
            } else {
                $newTrailing = ($oldTrailing -or $contentTrailing)
            }
        }
        $newlineText = [string]$oldDetail['Newline']
        $newText = ''
        if ($newLines.Count -gt 0) {
            $newText = ($newLines -join $newlineText)
            if ($newTrailing) { $newText += $newlineText }
        }
        $parentDir = [System.IO.Path]::GetDirectoryName($resolvedPath)
        if (-not [string]::IsNullOrEmpty($parentDir) -and -not [System.IO.Directory]::Exists($parentDir)) {
            [void][System.IO.Directory]::CreateDirectory($parentDir)
        }
        $backupPath = $null
        $backupResult = New-AgentFileBackup -Path $resolvedPath
        if (-not $backupResult['ok']) {
            return [ordered]@{ ok = $false; modified = $false; path = $resolvedPath; error = [string]$backupResult['error'] }
        }
        $backupPath = $backupResult['backup']
        [System.IO.File]::WriteAllText($resolvedPath, $newText, $encodingInfo['Encoding'])
        $newDetail = Split-AgentTextLines -Text $newText
        $finalLines = @($newDetail['Lines'])
        $writtenInfo = [System.IO.FileInfo]::new($resolvedPath)
        $actionText = if ($isInsert) { 'insert' } else { 'replace' }
        return [ordered]@{
            ok = $true
            modified = $true
            path = $resolvedPath
            created = $false
            action = $actionText
            backup = $backupPath
            start_line = $startLine
            replaced_lines = $removeCount
            inserted_lines = $newContentLines.Count
            size_bytes = [int64]$writtenInfo.Length
            modified_time = $writtenInfo.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
            total_lines = $finalLines.Count
            encoding = [string]$encodingInfo['EncodingName']
            has_bom = [bool]$encodingInfo['HasBom']
        }
    }
function ConvertFrom-AgentProcessBytes {
        param([byte[]]$Bytes)
        if ($null -eq $Bytes -or $Bytes.Length -eq 0) { return '' }
        try {
            $strictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
            return $strictUtf8.GetString($Bytes)
        } catch {
            return [System.Text.Encoding]::Default.GetString($Bytes)
        }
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
            if ($null -ne $killProc) {
                [void]$killProc.WaitForExit(5000)
                $killProc.Dispose()
            }
        } catch { }
        try { if (-not $Process.HasExited) { $Process.Kill() } } catch { }
    }
function Invoke-RunFile-Tool {
        param($Arguments, [hashtable]$Config)
        $rawPath = [string]$Arguments['path']
        if ([string]::IsNullOrWhiteSpace($rawPath)) {
            return [ordered]@{ ok = $false; error = '缺少必填参数 path' }
        }
        $resolvedPath = Resolve-AgentCommandPath -Path $rawPath -BaseDirectory ([string]$Config['workingDirectory'])
        if (-not [System.IO.File]::Exists($resolvedPath)) {
            return [ordered]@{ ok = $false; path = $resolvedPath; error = "文件不存在: $resolvedPath" }
        }
        $extension = [System.IO.Path]::GetExtension($resolvedPath).ToLowerInvariant()
        if (@('.exe', '.bat', '.cmd', '.py') -notcontains $extension) {
            return [ordered]@{ ok = $false; path = $resolvedPath; error = "不支持的文件类型: $extension（仅支持 .exe / .bat / .cmd / .py）" }
        }
        $argumentText = ''
        if ($Arguments.ContainsKey('arguments') -and $null -ne $Arguments['arguments']) {
            $argumentText = [string]$Arguments['arguments']
        }
        $workDir = [string]$Config['workingDirectory']
        if ([string]::IsNullOrWhiteSpace($workDir) -or -not [System.IO.Directory]::Exists($workDir)) {
            $workDir = [System.IO.Path]::GetDirectoryName($resolvedPath)
        }
        $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $startInfo.RedirectStandardInput = $true
        $startInfo.WorkingDirectory = $workDir
        if ($extension -eq '.exe') {
            $startInfo.FileName = $resolvedPath
            $startInfo.Arguments = $argumentText
        } elseif ($extension -eq '.py') {
            $pythonExe = Resolve-AgentCommandPath -Path 'python.exe' -BaseDirectory $workDir
            if (-not [System.IO.File]::Exists($pythonExe)) {
                $localPython = 'C:\Program Files\Python310\python.exe'
                if ([System.IO.File]::Exists($localPython)) { $pythonExe = $localPython }
            }
            if (-not [System.IO.File]::Exists($pythonExe)) {
                return [ordered]@{ ok = $false; path = $resolvedPath; error = '未找到 python.exe，无法执行 .py 脚本' }
            }
            $startInfo.FileName = $pythonExe
            $pythonArguments = '-X utf8 "' + $resolvedPath + '"'
            if ($argumentText.Length -gt 0) { $pythonArguments += ' ' + $argumentText }
            $startInfo.Arguments = $pythonArguments
            $startInfo.EnvironmentVariables['PYTHONUTF8'] = '1'
            $startInfo.EnvironmentVariables['PYTHONIOENCODING'] = 'utf-8'
        } else {
            $comspecText = $env:ComSpec
            if ([string]::IsNullOrWhiteSpace($comspecText) -or -not [System.IO.File]::Exists($comspecText)) {
                $comspecText = [System.IO.Path]::Combine($systemDirectory, 'cmd.exe')
            }
            $startInfo.FileName = $comspecText
            $cmdInnerText = 'chcp 65001>nul & call "' + $resolvedPath + '"'
            if ($argumentText.Length -gt 0) { $cmdInnerText += ' ' + $argumentText }
            $startInfo.Arguments = '/d /s /c "' + $cmdInnerText + '"'
        }
        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        # 字节上限按单字符最多 4 字节预留（40000 字节可解码超过 8000 个 ASCII/多字节字符）
        $outputByteLimit = 40000
        $stdoutStream = [BoundedByteBuffer]::new($outputByteLimit)
        $stderrStream = [BoundedByteBuffer]::new($outputByteLimit)
        $process = $null
        $trackedProcessKey = ''
        try {
            $process = [System.Diagnostics.Process]::new()
            $process.StartInfo = $startInfo
            try {
                $started = $process.Start()
            } catch {
                return [ordered]@{ ok = $false; path = $resolvedPath; arguments = $argumentText; error = ('启动进程失败: ' + $_.Exception.Message) }
            }
            if (-not $started) {
                return [ordered]@{ ok = $false; path = $resolvedPath; arguments = $argumentText; error = '启动进程失败' }
            }
            if ($script:agentActiveTurnId -and $null -ne $script:agentProcessTracker) {
                $trackedProcessKey = [Guid]::NewGuid().ToString('N')
                $trackerKind = if ($script:agentTrackerKind) { [string]$script:agentTrackerKind } else { 'main' }
                $trackerJobId = if ($script:agentTrackerJobId) { [string]$script:agentTrackerJobId } else { '' }
                $trackerTurnId = if ($script:agentTrackerTurnId) { [string]$script:agentTrackerTurnId } else { [string]$script:agentActiveTurnId }
                try {
                    $script:agentProcessTracker[$trackedProcessKey] = @{
                        process = $process
                        kind = $trackerKind
                        jobId = $trackerJobId
                        turnId = $trackerTurnId
                    }
                } catch { }
            }
            try { $process.StandardInput.Close() } catch { }
            $stdoutTask = $process.StandardOutput.BaseStream.CopyToAsync($stdoutStream)
            $stderrTask = $process.StandardError.BaseStream.CopyToAsync($stderrStream)
            # 不限制执行时长，等待进程结束（可由界面「停止」按钮强制终止）
            $process.WaitForExit()
            [void]$stdoutTask.Wait(5000)
            [void]$stderrTask.Wait(5000)
            try { [void]$process.WaitForExit() } catch { }
            $exitCode = $null
            try { $exitCode = $process.ExitCode } catch { }
            $stopwatch.Stop()
            $stdoutText = ConvertFrom-AgentProcessBytes -Bytes $stdoutStream.ToArray()
            $stderrText = ConvertFrom-AgentProcessBytes -Bytes $stderrStream.ToArray()
            # 限制返回给模型的输出长度（参考 llm-agent 服务端 run_file 的截断逻辑）
            $maxOutputChars = 8000
            $stdoutTruncated = [bool]$stdoutStream.Truncated
            $stderrTruncated = [bool]$stderrStream.Truncated
            if ($stdoutText.Length -gt $maxOutputChars) {
                $cutIndex = $maxOutputChars
                if ([char]::IsLowSurrogate($stdoutText[$cutIndex])) { $cutIndex-- }
                $stdoutText = $stdoutText.Substring(0, $cutIndex)
                $stdoutTruncated = $true
            }
            if ($stderrText.Length -gt $maxOutputChars) {
                $cutIndex = $maxOutputChars
                if ([char]::IsLowSurrogate($stderrText[$cutIndex])) { $cutIndex-- }
                $stderrText = $stderrText.Substring(0, $cutIndex)
                $stderrTruncated = $true
            }
            $isOk = ($exitCode -eq 0)
            return [ordered]@{
                ok = $isOk
                path = $resolvedPath
                arguments = $argumentText
                exit_code = $exitCode
                stdout = $stdoutText
                stderr = $stderrText
                stdout_truncated = $stdoutTruncated
                stderr_truncated = $stderrTruncated
                duration_ms = [int64]$stopwatch.ElapsedMilliseconds
                working_directory = $workDir
            }
        } finally {
            if (-not [string]::IsNullOrEmpty($trackedProcessKey) -and $null -ne $script:agentProcessTracker) {
                try {
                    $trackedEntry = $script:agentProcessTracker[$trackedProcessKey]
                    if ($trackedEntry -is [hashtable] -and [object]::ReferenceEquals($trackedEntry['process'], $process)) {
                        $script:agentProcessTracker.Remove($trackedProcessKey)
                    }
                } catch { }
            }
            if ($null -ne $process) { try { $process.Dispose() } catch { } }
            try { $stdoutStream.Dispose() } catch { }
            try { $stderrStream.Dispose() } catch { }
        }
    }
function Invoke-AgentWebRequest {
        param([string]$Method, [string]$Url, [string]$ApiKey, [string]$BodyText, [int]$TimeoutSeconds = 0)
        $webResult = @{
            ok = $false
            statusCode = 0
            content = ''
            error = ''
        }
        $response = $null
        $request = $null
        $trackedRequestKey = ''
        try {
            try {
                [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
            } catch { }
            # TimeoutSeconds <= 0 表示不限制超时，一直等待响应（可由界面「停止」按钮中止）
            $timeoutMs = [System.Threading.Timeout]::Infinite
            if ($TimeoutSeconds -gt 0) { $timeoutMs = $TimeoutSeconds * 1000 }
            $request = [System.Net.HttpWebRequest]::Create($Url)
            $request.Method = $Method
            $request.Accept = 'application/json'
            $request.UserAgent = 'MyLLMAgent/1.0'
            $request.Timeout = $timeoutMs
            $request.ReadWriteTimeout = $timeoutMs
            if ($request.RequestUri.IsLoopback) { $request.Proxy = $null }
            if (-not [string]::IsNullOrWhiteSpace($ApiKey)) {
                $request.Headers.Add('Authorization', 'Bearer ' + $ApiKey.Trim())
            }
            # 请求按唯一键登记到共享表（主对话与并行子 Agent 可同时在途），便于用户点击“停止”时全部中止
            if ($script:agentActiveTurnId -and $null -ne $script:agentRequestTracker) {
                $trackedRequestKey = [Guid]::NewGuid().ToString('N')
                $trackerKind = if ($script:agentTrackerKind) { [string]$script:agentTrackerKind } else { 'main' }
                $trackerJobId = if ($script:agentTrackerJobId) { [string]$script:agentTrackerJobId } else { '' }
                $trackerTurnId = if ($script:agentTrackerTurnId) { [string]$script:agentTrackerTurnId } else { [string]$script:agentActiveTurnId }
                try {
                    $script:agentRequestTracker[$trackedRequestKey] = @{
                        request = $request
                        kind = $trackerKind
                        jobId = $trackerJobId
                        turnId = $trackerTurnId
                    }
                } catch { }
            }
            if ($Method -ne 'GET' -and $null -ne $BodyText) {
                $request.ContentType = 'application/json; charset=utf-8'
                $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($BodyText)
                $request.ContentLength = $bodyBytes.Length
                $requestStream = $request.GetRequestStream()
                try {
                    $requestStream.Write($bodyBytes, 0, $bodyBytes.Length)
                } finally {
                    $requestStream.Dispose()
                }
            }
            $response = $request.GetResponse()
            $webResult['statusCode'] = [int]$response.StatusCode
            $responseStream = $response.GetResponseStream()
            $reader = [System.IO.StreamReader]::new($responseStream, [System.Text.Encoding]::UTF8, $true)
            try {
                $webResult['content'] = $reader.ReadToEnd()
            } finally {
                $reader.Dispose()
            }
            $webResult['ok'] = ($webResult['statusCode'] -ge 200 -and $webResult['statusCode'] -lt 300)
            if (-not $webResult['ok']) {
                $webResult['error'] = "HTTP $($webResult['statusCode'])"
            }
        } catch [System.Net.WebException] {
            $webException = $_.Exception
            if ($null -ne $webException.Response) {
                try {
                    $errorResponse = $webException.Response
                    $webResult['statusCode'] = [int]$errorResponse.StatusCode
                    $errorStream = $errorResponse.GetResponseStream()
                    $errorReader = [System.IO.StreamReader]::new($errorStream, [System.Text.Encoding]::UTF8, $true)
                    try {
                        $webResult['content'] = $errorReader.ReadToEnd()
                    } finally {
                        $errorReader.Dispose()
                        $errorResponse.Dispose()
                    }
                    $errorMessage = ''
                    try {
                        $errorJson = $webResult['content'] | ConvertFrom-Json
                        if ($null -ne $errorJson.error) {
                            if ($errorJson.error -is [string]) {
                                $errorMessage = [string]$errorJson.error
                            } elseif ($null -ne $errorJson.error.message) {
                                $errorMessage = [string]$errorJson.error.message
                            } elseif ($null -ne $errorJson.error.type) {
                                $errorMessage = [string]$errorJson.error.type
                            } elseif ($null -ne $errorJson.error.code) {
                                $errorMessage = [string]$errorJson.error.code
                            }
                        } elseif ($null -ne $errorJson.message) {
                            $errorMessage = [string]$errorJson.message
                        }
                    } catch { }
                    if ([string]::IsNullOrEmpty($errorMessage)) { $errorMessage = $webException.Message }
                    $webResult['error'] = "HTTP $($webResult['statusCode']): $errorMessage"
                } catch {
                    $webResult['error'] = $webException.Message
                }
            } else {
                if ($webException.Status -eq [System.Net.WebExceptionStatus]::Timeout -and $TimeoutSeconds -gt 0) {
                    $webResult['error'] = "请求超时（$TimeoutSeconds 秒）"
                } else {
                    $webResult['error'] = '网络请求失败: ' + $webException.Message
                }
            }
        } catch {
            $webResult['error'] = '网络请求失败: ' + $_.Exception.Message
        } finally {
            if ($null -ne $response) { try { $response.Dispose() } catch { } }
            if (-not [string]::IsNullOrEmpty($trackedRequestKey) -and $null -ne $script:agentRequestTracker) {
                try {
                    $trackedEntry = $script:agentRequestTracker[$trackedRequestKey]
                    if ($trackedEntry -is [hashtable] -and [object]::ReferenceEquals($trackedEntry['request'], $request)) {
                        $script:agentRequestTracker.Remove($trackedRequestKey)
                    }
                } catch { }
            }
        }
        return $webResult
    }
function Get-AgentToolDefinitions {
        return @(
            [ordered]@{
                type = 'function'
                function = [ordered]@{
                    name = 'read_file'
                    description = '读取文件的基础信息和内容；支持按行范围（行号从 1 开始）读取，超长内容按 max_chars 截断（默认 50000，最大 50000）。返回修改时间、总行数、文件大小、编码、是否截断和内容等。'
                    parameters = [ordered]@{
                        type = 'object'
                        properties = [ordered]@{
                            path = [ordered]@{ type = 'string'; description = '文件路径（绝对路径或相对工作目录）' }
                            start_line = [ordered]@{ type = 'integer'; description = '起始行号（从 1 开始），默认 1' }
                            end_line = [ordered]@{ type = 'integer'; description = '结束行号（包含），默认读到文件末尾' }
                            max_chars = [ordered]@{ type = 'integer'; description = '返回内容的最大字符数，默认 50000，最大 50000' }
                        }
                        required = @('path')
                    }
                }
            },
            [ordered]@{
                type = 'function'
                function = [ordered]@{
                    name = 'write_file'
                    description = '写入文本文件。省略 start_line 时覆盖整个文件（文件不存在则创建；若同时传 original_content，则先校验当前完整内容一致才写入）。提供 start_line 时从该行局部替换：original_content 非空时先按行校验原文完全匹配，不匹配则文件不修改；original_content 为空或省略时，在该行前插入 content（start_line 可为总行数+1 表示末尾追加）。修改已有文件前会自动备份到系统临时目录并在结果中返回 backup 路径。返回是否修改成功及修改后的文件基础信息。'
                    parameters = [ordered]@{
                        type = 'object'
                        properties = [ordered]@{
                            path = [ordered]@{ type = 'string'; description = '文件路径（绝对路径或相对工作目录）' }
                            content = [ordered]@{ type = 'string'; description = '要写入的完整字符内容，可为空字符串' }
                            start_line = [ordered]@{ type = 'integer'; description = '局部替换/插入的起始行号（从 1 开始）；省略表示覆盖整个文件' }
                            original_content = [ordered]@{ type = 'string'; description = '替换位置期望的原始内容（通常来自 read_file 的 content）；非空时严格校验，不匹配则不修改' }
                        }
                        required = @('path', 'content')
                    }
                }
            },
            [ordered]@{
                type = 'function'
                function = [ordered]@{
                    name = 'run_file'
                    description = '执行本地可执行文件或脚本（仅支持 .exe、.bat、.cmd、.py），可选传入参数字符串。返回退出码、stdout、stderr 和耗时等信息。'
                    parameters = [ordered]@{
                        type = 'object'
                        properties = [ordered]@{
                            path = [ordered]@{ type = 'string'; description = '可执行文件或脚本路径（绝对路径、相对工作目录，或 PATH 中的命令名）' }
                            arguments = [ordered]@{ type = 'string'; description = '传给程序或脚本的参数字符串，原样传递，默认空' }
                        }
                        required = @('path')
                    }
                }
            },
            [ordered]@{
                type = 'function'
                function = [ordered]@{
                    name = 'sub_agent'
                    description = '启动一个或多个子 Agent 任务，每个任务运行一个独立的子 Agent 来完成子任务。必须提供 tasks（任务指令内容，字符串或字符串列表）或 task_files（任务指令文件路径，字符串或字符串列表）至少一个。同步等待并返回全部结果和输出。'
                    parameters = [ordered]@{
                        type = 'object'
                        properties = [ordered]@{
                            tasks = [ordered]@{
                                type = 'array'
                                items = [ordered]@{ type = 'string' }
                                description = '任务指令内容列表，每一项启动一个子 Agent（也支持传单个字符串）'
                            }
                            task_files = [ordered]@{
                                type = 'array'
                                items = [ordered]@{ type = 'string' }
                                description = '任务指令文件路径列表，每个文件内容作为一项任务并启动一个子 Agent（也支持传单个字符串）'
                            }
                            wait = [ordered]@{ type = 'boolean'; description = '是否同步等待所有子 Agent 完成（当前仅支持 true）' }
                        }
                        required = @()
                    }
                }
            },
            [ordered]@{
                type = 'function'
                function = [ordered]@{
                    name = 'ask_user'
                    description = '向用户提问并等待回答，用户可以选择提供的选项或者手动输入文本。需要用户确认或补充信息时使用，不要替用户做重要的选择。'
                    parameters = [ordered]@{
                        type = 'object'
                        properties = [ordered]@{
                            question = [ordered]@{ type = 'string'; description = '要向用户提出的问题' }
                            options = [ordered]@{
                                type = 'array'
                                items = [ordered]@{ type = 'string' }
                                description = '提供的选项列表（文本数组，用户可以不选）'
                            }
                        }
                        required = @('question')
                    }
                }
            }
        )
    }
function Get-AgentSystemPrompt {
        param([hashtable]$Config, [int]$Depth = 0)
        $workingDirText = [string]$Config['workingDirectory']
        $promptLines = @(
            '你是 MyLLMAgent，一个运行在 Windows 11 本地环境中的轻量级 Agent。通过调用工具完成任务，不要猜测文件内容或执行结果。',
            '',
            "工作目录：$workingDirText",
            "当前时间：$([DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss'))",
            '',
            '规则：',
            '1. 只使用提供的 5 个工具：read_file、write_file、run_file、sub_agent、ask_user。',
            '2. 路径可用相对路径（基于工作目录）或绝对路径。修改已有文件前先用 read_file 读取目标片段；局部替换时把原文原样传给 original_content，校验失败时重新读取后再试。',
            '3. 大文件可用 start_line / end_line 按需分段读取；不要重复读取无关内容。',
            '4. 需要用户确认或补充信息时，使用 ask_user 提问，不要替用户做重要的选择。',
            '5. 优先使用下方本地工具，不要重复安装。除非得到用户的额外确认和明确同意，只允许在工作目录或系统临时目录内新增、修改、删除文件；禁止执行关机、重启、停止重要应用或系统服务；禁止执行 Git Commit、Revert 等修改代码记录的操作。',
            '6. 最终回答使用用户提问相同的语言，简洁说明完成的操作、结果和关键文件/命令。',
            '',
            '本地基础工具（完整路径，可直接作为 run_file 的 path；支持 .exe/.bat/.cmd/.py）：',
            '- 媒体：FFmpeg=C:\AGI\CLI\ffmpeg.exe；MediaInfo=C:\AGI\CLI\MediaInfo.exe；Everything CLI=C:\AGI\CLI\es.exe',
            '- 文件/Git：7-Zip=C:\Program Files\7-Zip\7z.exe；Git=C:\Program Files\Git\bin\git.exe；Git Bash=C:\Program Files\Git\bin\bash.exe；SSH=C:\Program Files\Git\usr\bin\ssh.exe',
            '- 开发：Python=C:\Program Files\Python310\python.exe；pip=C:\Program Files\Python310\Scripts\pip.exe；JDK8=C:\Program Files\Eclipse Adoptium\jdk-8.0.412.8-hotspot\bin\java.exe；JDK17=C:\Program Files\Eclipse Adoptium\jdk-17.0.11.9-hotspot\bin\java.exe；Maven=C:\Program Files\JetBrains\IntelliJ IDEA 2025.1.3\plugins\maven\lib\maven3\bin\mvn.cmd；Node.js=C:\Program Files\nodejs\node.exe；npm=C:\Program Files\nodejs\npm.cmd；Curl=C:\Windows\System32\curl.exe',
            '- 应用：Unity=C:\Program Files\Unity\Hub\Editor\6000.6.9f1\Editor\Unity.exe；Blender=C:\Program Files\Blender Foundation\Blender 5.3\blender.exe；VS2022=C:\Program Files\Microsoft Visual Studio\2022\Enterprise\Common7\IDE\devenv.exe；WinRAR=C:\Program Files\WinRAR\WinRAR.exe；LM Studio=C:\Program Files\LM Studio\LM Studio.exe；v2rayN=C:\Program Files\v2rayN\v2rayN.exe；ComfyUI=C:\AGI\ComfyUI_windows_portable\run_nvidia_gpu.bat；SD WebUI=C:\AGI\Stable Diffusion Web UI\webui-user.bat'
        )
        if ($Depth -gt 0) {
            $promptLines += ''
            $promptLines += "你是子 Agent（嵌套深度 $Depth）。专注完成分配的任务并返回结果；如需继续委派子任务，只能使用同步 wait=true，无需与用户闲聊。子 Agent 无法向用户提问，需要确认时请自行决定并在结果中说明假设。"
        }
        return ($promptLines -join "`n")
    }
function Remove-SubAgentRuntime {
        param($Runtime, [switch]$Force)
        if ($null -eq $Runtime) { return }
        $powerShellObject = $Runtime['powerShell']
        $asyncObject = $Runtime['asyncResult']
        $runspaceObject = $Runtime['runspace']
        if ($Force) {
            # 强制退出时不等待仍阻塞在 HTTP 请求中的工作线程，只发出停止请求
            $stillRunning = $false
            try {
                if ($null -ne $powerShellObject -and $null -ne $asyncObject -and -not $asyncObject.IsCompleted) {
                    [void]$powerShellObject.BeginStop($null, $null)
                    $stillRunning = $true
                }
            } catch { }
            if ($stillRunning) { return }
        } else {
            try {
                if ($null -ne $powerShellObject -and $null -ne $asyncObject) {
                    [void]$powerShellObject.EndInvoke($asyncObject)
                }
            } catch { }
        }
        try { if ($null -ne $powerShellObject) { $powerShellObject.Dispose() } } catch { }
        try { if ($null -ne $runspaceObject) { $runspaceObject.Close() } } catch { }
        try { if ($null -ne $runspaceObject) { $runspaceObject.Dispose() } } catch { }
    }
function Start-SubAgentRunspace {
        param([string]$JobId, [string]$TaskText, [string]$TaskPreview, [int]$Depth, [hashtable]$Config, $SharedJobs, [string]$CoreSource, $RuntimeRegistry = $null)
        if ([string]::IsNullOrWhiteSpace($CoreSource)) { $CoreSource = [string]$script:agentCoreSource }
        if ($null -eq $SharedJobs) { $SharedJobs = [hashtable]::Synchronized(@{}) }
        $startedUtc = [DateTime]::UtcNow
        $SharedJobs[$JobId] = @{
            jobId = $JobId
            taskPreview = $TaskPreview
            status = 'running'
            ok = $false
            output = ''
            error = ''
            elapsedMs = [int64]0
            toolCalls = 0
            depth = $Depth
            startedUtc = $startedUtc
        }
        $runspace = $null
        $powerShell = $null
        try {
            $runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
            $runspace.ApartmentState = [System.Threading.ApartmentState]::MTA
            $runspace.Open()
            $payload = @{
                jobId = $JobId
                taskText = $TaskText
                taskPreview = $TaskPreview
                depth = $Depth
                config = $Config
                coreSource = $CoreSource
                sharedJobs = $SharedJobs
                ownerTurnId = [string]$script:agentActiveTurnId
                ownerSessionId = [string]$script:agentActiveSessionId
                runtimeRegistry = $RuntimeRegistry
                requestTracker = $script:agentRequestTracker
                processTracker = $script:agentProcessTracker
            }
            $workerScript = @'
param($Payload)
$ErrorActionPreference = 'Stop'
$jobId = [string]$Payload['jobId']
$taskPreview = [string]$Payload['taskPreview']
$depth = [int]$Payload['depth']
$coreSource = [string]$Payload['coreSource']
$sharedJobs = $Payload['sharedJobs']
$script:agentCoreSource = $coreSource
$script:agentActiveTurnId = [string]$Payload['ownerTurnId']
$script:agentActiveSessionId = [string]$Payload['ownerSessionId']
$script:agentRequestTracker = $Payload['requestTracker']
$script:agentProcessTracker = $Payload['processTracker']
$script:agentTrackerKind = 'sub'
$script:agentTrackerJobId = $jobId
$script:agentTrackerTurnId = [string]$Payload['ownerTurnId']
$startedUtc = [DateTime]::UtcNow
$jobResult = @{
    jobId = $jobId
    taskPreview = $taskPreview
    status = 'failed'
    ok = $false
    output = ''
    error = ''
    elapsedMs = [int64]0
    toolCalls = 0
    depth = $depth
}
try {
    . ([scriptblock]::Create($coreSource))
    $history = @([ordered]@{ role = 'user'; content = [string]$Payload['taskText'] })
    $turn = Invoke-Agent-Turn -History $history -Config $Payload['config'] -Depth $depth -EventQueue $null -SharedJobs $sharedJobs -RuntimeRegistry $Payload['runtimeRegistry']
    if ($null -ne $turn) {
        $jobResult['toolCalls'] = [int]$turn['toolCalls']
        $jobResult['output'] = [string]$turn['output']
        if ([bool]$turn['ok']) {
            $jobResult['status'] = 'completed'
            $jobResult['ok'] = $true
        } else {
            $jobResult['status'] = 'failed'
            $jobResult['ok'] = $false
            $jobResult['error'] = [string]$turn['error']
        }
    } else {
        $jobResult['error'] = '子 Agent 未返回结果'
    }
} catch {
    $jobResult['status'] = 'failed'
    $jobResult['ok'] = $false
    $jobResult['error'] = '子 Agent 执行异常: ' + $_.Exception.Message
} finally {
    $jobResult['elapsedMs'] = [int64](([DateTime]::UtcNow - $startedUtc).TotalMilliseconds)
    $jobResult['completedUtc'] = [DateTime]::UtcNow
    try { $sharedJobs[$jobId] = $jobResult } catch { }
}
'@
            $powerShell = [System.Management.Automation.PowerShell]::Create()
            $powerShell.Runspace = $runspace
            $powerShell.AddScript($workerScript) | Out-Null
            $powerShell.AddArgument($payload) | Out-Null
            $asyncResult = $powerShell.BeginInvoke()
            return @{
                jobId = $JobId
                powerShell = $powerShell
                runspace = $runspace
                asyncResult = $asyncResult
                taskPreview = $TaskPreview
                depth = $Depth
                ownerSessionId = [string]$script:agentActiveSessionId
                startedUtc = $startedUtc
            }
        } catch {
            if ($null -ne $powerShell) { try { $powerShell.Dispose() } catch { } }
            if ($null -ne $runspace) { try { $runspace.Close() } catch { }; try { $runspace.Dispose() } catch { } }
            $SharedJobs[$JobId] = @{
                jobId = $JobId
                taskPreview = $TaskPreview
                status = 'failed'
                ok = $false
                output = ''
                error = '启动子 Agent 运行空间失败: ' + $_.Exception.Message
                elapsedMs = [int64]0
                toolCalls = 0
                depth = $Depth
            }
            throw
        }
    }
    # 工具 4：sub_agent（同步启动一个或多个独立 Runspace 子 Agent 并汇总结果）
    function New-SubAgentTool {
        param($Arguments, [hashtable]$Config, [int]$Depth = 0, $SharedJobs = $null, $RuntimeRegistry = $null)
        if ($null -eq $SharedJobs) { $SharedJobs = [hashtable]::Synchronized(@{}) }
        if ($Depth -ge 3) { return [ordered]@{ ok = $false; error = '子 Agent 嵌套深度已达到上限（3 层），请直接完成当前任务或返回结果' } }
        # 读取任务列表：兼容 tasks / commands / command（字符串或数组）与 task_files / command_files
        $taskTexts = New-Object System.Collections.Generic.List[string]
        foreach ($taskKey in @('tasks', 'commands', 'command')) {
            if (-not $Arguments.ContainsKey($taskKey) -or $null -eq $Arguments[$taskKey]) { continue }
            $rawTasks = $Arguments[$taskKey]
            if ($rawTasks -is [string]) { $taskTexts.Add([string]$rawTasks) }
            else { foreach ($taskItem in @($rawTasks)) { if ($null -ne $taskItem) { $taskTexts.Add([string]$taskItem) } } }
            break
        }
        foreach ($fileKey in @('task_files', 'command_files')) {
            if (-not $Arguments.ContainsKey($fileKey) -or $null -eq $Arguments[$fileKey]) { continue }
            $rawFiles = $Arguments[$fileKey]
            $filePaths = @()
            if ($rawFiles -is [string]) { $filePaths = @([string]$rawFiles) }
            else { foreach ($fileItem in @($rawFiles)) { if ($null -ne $fileItem) { $filePaths += [string]$fileItem } } }
            foreach ($taskFileText in $filePaths) {
                if ([string]::IsNullOrWhiteSpace($taskFileText)) { return [ordered]@{ ok = $false; error = 'task_files 中包含空路径' } }
                $taskFilePath = Resolve-AgentPath -Path $taskFileText -BaseDirectory ([string]$Config['workingDirectory'])
                if (-not [System.IO.File]::Exists($taskFilePath)) { return [ordered]@{ ok = $false; error = "任务文件不存在: $taskFilePath" } }
                $fileEncodingInfo = Get-AgentEncodingInfo -FilePath $taskFilePath
                if ($fileEncodingInfo['IsBinary']) { return [ordered]@{ ok = $false; error = "任务文件是二进制文件，无法读取: $taskFilePath" } }
                $fileTaskText = [System.IO.File]::ReadAllText($taskFilePath, $fileEncodingInfo['Encoding'])
                if ($fileEncodingInfo['HasBom'] -and $fileTaskText.Length -gt 0 -and $fileTaskText[0] -eq [char]0xFEFF) { $fileTaskText = $fileTaskText.Substring(1) }
                if ([string]::IsNullOrWhiteSpace($fileTaskText)) { return [ordered]@{ ok = $false; error = "任务文件内容为空: $taskFilePath" } }
                $taskTexts.Add($fileTaskText)
            }
            break
        }
        if ($taskTexts.Count -eq 0) { return [ordered]@{ ok = $false; error = '必须提供 tasks 或 task_files 至少一个非空任务' } }
        for ($taskIndex = 0; $taskIndex -lt $taskTexts.Count; $taskIndex++) {
            if ([string]::IsNullOrWhiteSpace([string]$taskTexts[$taskIndex])) { return [ordered]@{ ok = $false; error = "第 $($taskIndex + 1) 个任务内容为空" } }
        }
        if ($taskTexts.Count -gt 16) { return [ordered]@{ ok = $false; error = "单次 sub_agent 最多支持 16 个任务，当前 $($taskTexts.Count) 个，请拆分批次" } }
        # 限制全局同时运行的子 Agent 数量，避免一次性创建过多 Runspace
        if ($null -ne $RuntimeRegistry) {
            $runningSubAgents = 0
            foreach ($runtimeKey in @($RuntimeRegistry.Keys)) {
                $runtimeItem = $RuntimeRegistry[$runtimeKey]
                if ($null -eq $runtimeItem) { continue }
                $runtimeCompleted = $false
                try { $runtimeCompleted = ($null -ne $runtimeItem['asyncResult'] -and $runtimeItem['asyncResult'].IsCompleted) } catch { $runtimeCompleted = $true }
                if (-not $runtimeCompleted) { $runningSubAgents++ }
            }
            if (($runningSubAgents + $taskTexts.Count) -gt 8) {
                return [ordered]@{ ok = $false; error = "同时运行的子 Agent 已达上限（8 个），当前运行 $runningSubAgents 个，请等待完成后重试" }
            }
        }
        # 当前仅支持同步等待（页面负责按模型自动切换，不再有界面定时器处理异步完成通知）
        $waitForResult = $true
        if ($Arguments.ContainsKey('wait') -and $null -ne $Arguments['wait']) {
            $waitValue = $Arguments['wait']
            if ($waitValue -is [bool]) { $waitForResult = [bool]$waitValue }
            else {
                $waitText = ([string]$waitValue).Trim().ToLowerInvariant()
                if ($waitText -eq 'false' -or $waitText -eq '0' -or $waitText -eq 'no') { $waitForResult = $false }
                elseif ($waitText -ne 'true' -and $waitText -ne '1' -and $waitText -ne 'yes') { return [ordered]@{ ok = $false; error = "参数 wait 必须是布尔值，当前值: $waitText" } }
            }
        }
        if (-not $waitForResult) { return [ordered]@{ ok = $false; error = '当前运行模式不支持异步子 Agent，请使用 wait=true 同步等待结果' } }
        $batchId = [Guid]::NewGuid().ToString('N').Substring(0, 8)
        $startedJobs = New-Object System.Collections.Generic.List[object]
        for ($taskIndex = 0; $taskIndex -lt $taskTexts.Count; $taskIndex++) {
            $taskText = [string]$taskTexts[$taskIndex]
            $taskPreview = ($taskText -replace '\s+', ' ').Trim()
            if ($taskPreview.Length -gt 120) { $taskPreview = $taskPreview.Substring(0, 120) + '...' }
            if ($taskPreview.Length -eq 0) { $taskPreview = '（空任务）' }
            $jobId = 'sub-' + $batchId + '-' + ($taskIndex + 1)
            try {
                $runtime = Start-SubAgentRunspace -JobId $jobId -TaskText $taskText -TaskPreview $taskPreview -Depth ($Depth + 1) -Config $Config -SharedJobs $SharedJobs -CoreSource ([string]$script:agentCoreSource) -RuntimeRegistry $RuntimeRegistry
                $runtime['ownerTurnId'] = [string]$script:agentActiveTurnId
                $runtime['ownerSessionId'] = [string]$script:agentActiveSessionId
                if ($null -ne $RuntimeRegistry) { $RuntimeRegistry[$jobId] = $runtime }
                $startedJobs.Add(@{ runtime = $runtime; jobId = $jobId; index = ($taskIndex + 1); taskPreview = $taskPreview; failedEntry = $null })
            } catch {
                try { $SharedJobs.Remove($jobId) } catch { }
                $startedJobs.Add(@{
                    runtime = $null; jobId = $jobId; index = ($taskIndex + 1); taskPreview = $taskPreview
                    failedEntry = @{ jobId = $jobId; taskPreview = $taskPreview; status = 'failed'; ok = $false; output = ''; error = ('启动子 Agent 失败: ' + $_.Exception.Message); elapsedMs = [int64]0; toolCalls = 0; depth = ($Depth + 1) }
                })
            }
        }
        # 等待所有子任务结束并汇总结果
        $results = @()
        foreach ($startedJob in $startedJobs) {
            $jobId = [string]$startedJob['jobId']
            $taskPreview = [string]$startedJob['taskPreview']
            if ($null -eq $startedJob['runtime']) {
                $jobEntry = $startedJob['failedEntry']
            } else {
                $runtime = $startedJob['runtime']
                while ($true) {
                    $jobEntry = $SharedJobs[$jobId]
                    if ($null -ne $jobEntry -and [string]$jobEntry['status'] -ne 'running') { break }
                    if ($null -ne $runtime['asyncResult'] -and $runtime['asyncResult'].IsCompleted) {
                        Start-Sleep -Milliseconds 50
                        $jobEntry = $SharedJobs[$jobId]
                        if ($null -ne $jobEntry -and [string]$jobEntry['status'] -ne 'running') { break }
                        $jobEntry = @{ jobId = $jobId; taskPreview = $taskPreview; status = 'failed'; ok = $false; output = ''; error = '子 Agent 运行空间提前结束'; elapsedMs = [int64]0; toolCalls = 0 }
                        break
                    }
                    Start-Sleep -Milliseconds 80
                }
                Remove-SubAgentRuntime -Runtime $runtime
                try { $SharedJobs.Remove($jobId) } catch { }
                if ($null -ne $RuntimeRegistry) { try { $RuntimeRegistry.Remove($jobId) } catch { } }
            }
            $results += [ordered]@{
                job_id = $jobId
                index = [int]$startedJob['index']
                task_preview = $taskPreview
                status = [string]$jobEntry['status']
                ok = [bool]$jobEntry['ok']
                output = [string]$jobEntry['output']
                error = [string]$jobEntry['error']
                elapsed_ms = [int64]$jobEntry['elapsedMs']
                tool_calls = [int]$jobEntry['toolCalls']
            }
        }
        $failedCount = 0
        foreach ($resultItem in $results) { if (-not [bool]$resultItem['ok']) { $failedCount++ } }
        $subAgentResult = [ordered]@{
            ok = ($failedCount -eq 0)
            mode = 'sync'
            total = $results.Count
            succeeded = ($results.Count - $failedCount)
            failed = $failedCount
            results = $results
        }
        if ($failedCount -gt 0) { $subAgentResult['error'] = "$failedCount 个子 Agent 任务失败，详情见 results" }
        return $subAgentResult
    }
function Invoke-AskUserTool {
        param($Arguments, $EventQueue = $null, $AskStore = $null)
        $question = ''
        if ($Arguments -is [System.Collections.IDictionary] -and $Arguments.Contains('question') -and $null -ne $Arguments['question']) {
            $question = [string]$Arguments['question']
        }
        if ([string]::IsNullOrWhiteSpace($question)) {
            return [ordered]@{ ok = $false; error = '缺少必填参数: question' }
        }
        $options = @()
        if ($Arguments -is [System.Collections.IDictionary] -and $Arguments.Contains('options') -and $null -ne $Arguments['options']) {
            $rawOptions = $Arguments['options']
            if ($rawOptions -is [string]) {
                return [ordered]@{ ok = $false; error = 'options 必须是字符串数组' }
            }
            foreach ($optionItem in @($rawOptions)) {
                if ($optionItem -isnot [string]) {
                    return [ordered]@{ ok = $false; error = 'options 必须是字符串数组' }
                }
                $optionText = $optionItem.Trim()
                if ($optionText.Length -gt 0) { $options += $optionText }
            }
        }
        if ($null -eq $EventQueue -or $null -eq $AskStore) {
            return [ordered]@{ ok = $false; error = '当前非流式请求，不支持向用户提问，请自行决定并说明' }
        }
        # 与 llm-agent 一致：64 位小写十六进制 id
        $askId = [Guid]::NewGuid().ToString('N') + [Guid]::NewGuid().ToString('N')
        $answerSlot = [hashtable]::Synchronized(@{
            answered = $false
            cancelled = $false
            answer = ''
            source = ''
        })
        try { $AskStore[$askId] = $answerSlot } catch {
            return [ordered]@{ ok = $false; error = '提问保存失败' }
        }
        $timeoutSeconds = 300
        try {
            try {
                $EventQueue.Enqueue(@{
                    type = 'ask_user'
                    id = $askId
                    question = $question.Trim()
                    options = @($options)
                    timeoutSeconds = $timeoutSeconds
                    slot = $answerSlot
                })
            } catch {
                return [ordered]@{ ok = $false; error = '提问发送失败' }
            }
            $waitStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
            while ($waitStopwatch.Elapsed.TotalSeconds -lt $timeoutSeconds) {
                if ([bool]$answerSlot['answered']) {
                    # 参考 llm-agent 最新实现：工具结果只返回 ok 与 answer
                    return [ordered]@{
                        ok = $true
                        answer = [string]$answerSlot['answer']
                    }
                }
                if ([bool]$answerSlot['cancelled']) {
                    return [ordered]@{ ok = $false; cancelled = $true; error = '用户已取消回答' }
                }
                Start-Sleep -Milliseconds 100
            }
            $answerSlot['cancelled'] = $true
            try { $EventQueue.Enqueue(@{ type = 'ask_user_closed'; id = $askId; reason = 'timeout' }) } catch { }
            return [ordered]@{ ok = $false; cancelled = $true; error = '等待用户回答超时' }
        } finally {
            try { if ($AskStore.ContainsKey($askId)) { [void]$AskStore.Remove($askId) } } catch { }
        }
    }
function Invoke-AgentTool {
        param([string]$Name, $Arguments, [hashtable]$Config, [int]$Depth = 0, $SharedJobs = $null, $RuntimeRegistry = $null, $EventQueue = $null, $AskStore = $null)
        if ($null -eq $Arguments) { $Arguments = @{} }
        try {
            switch ($Name) {
                'read_file' { return (Read-File-Tool -Arguments $Arguments -Config $Config) }
                'write_file' { return (Write-File-Tool -Arguments $Arguments -Config $Config) }
                'run_file' { return (Invoke-RunFile-Tool -Arguments $Arguments -Config $Config) }
                'sub_agent' { return (New-SubAgentTool -Arguments $Arguments -Config $Config -Depth $Depth -SharedJobs $SharedJobs -RuntimeRegistry $RuntimeRegistry) }
                'ask_user' { return (Invoke-AskUserTool -Arguments $Arguments -EventQueue $EventQueue -AskStore $AskStore) }
                default { return [ordered]@{ ok = $false; error = "未知工具: $Name" } }
            }
        } catch {
            if ($Name -eq 'write_file') {
                return [ordered]@{ ok = $false; modified = $false; error = "工具 $Name 执行异常: $($_.Exception.Message)" }
            }
            return [ordered]@{ ok = $false; error = "工具 $Name 执行异常: $($_.Exception.Message)" }
        }
    }
function Invoke-AgentChatStreamRequest {
        param([string]$Url, [string]$ApiKey, [string]$BodyText, [int]$TimeoutSeconds = 0, $EventQueue)
        $result = @{
            ok = $false
            sse = $false
            content = ''
            error = ''
            model = ''
            text = ''
            reasoning = ''
            tool_calls = @()
            usagePrompt = 0
            usageCompletion = 0
            usageTotal = 0
            streamed = $false
            statusCode = 0
            responseBody = ''
        }
        $response = $null
        $request = $null
        $trackedRequestKey = ''
        $textBuilder = [System.Text.StringBuilder]::new()
        $reasoningBuilder = [System.Text.StringBuilder]::new()
        try {
            try {
                [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
            } catch { }
            # TimeoutSeconds <= 0 表示不限制超时，一直等待响应（可由界面「停止」按钮中止）
            $timeoutMs = [System.Threading.Timeout]::Infinite
            if ($TimeoutSeconds -gt 0) { $timeoutMs = $TimeoutSeconds * 1000 }
            $request = [System.Net.HttpWebRequest]::Create($Url)
            $request.Method = 'POST'
            $request.Accept = 'text/event-stream, application/json'
            $request.UserAgent = 'MyLLMAgent/1.0'
            $request.Timeout = $timeoutMs
            $request.ReadWriteTimeout = $timeoutMs
            if ($request.RequestUri.IsLoopback) { $request.Proxy = $null }
            if (-not [string]::IsNullOrWhiteSpace($ApiKey)) {
                $request.Headers.Add('Authorization', 'Bearer ' + $ApiKey.Trim())
            }
            if ($script:agentActiveTurnId -and $null -ne $script:agentRequestTracker) {
                $trackedRequestKey = [Guid]::NewGuid().ToString('N')
                $trackerKind = if ($script:agentTrackerKind) { [string]$script:agentTrackerKind } else { 'main' }
                $trackerJobId = if ($script:agentTrackerJobId) { [string]$script:agentTrackerJobId } else { '' }
                $trackerTurnId = if ($script:agentTrackerTurnId) { [string]$script:agentTrackerTurnId } else { [string]$script:agentActiveTurnId }
                try {
                    $script:agentRequestTracker[$trackedRequestKey] = @{
                        request = $request
                        kind = $trackerKind
                        jobId = $trackerJobId
                        turnId = $trackerTurnId
                    }
                } catch { }
            }
            $request.ContentType = 'application/json; charset=utf-8'
            $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($BodyText)
            $request.ContentLength = $bodyBytes.Length
            $requestStream = $request.GetRequestStream()
            try {
                $requestStream.Write($bodyBytes, 0, $bodyBytes.Length)
            } finally {
                $requestStream.Dispose()
            }
            $response = $request.GetResponse()
            $contentType = ''
            try { $contentType = [string]$response.ContentType } catch { }
            $responseStream = $response.GetResponseStream()
            $reader = [System.IO.StreamReader]::new($responseStream, [System.Text.Encoding]::UTF8, $true)
            try {
                if ($contentType -notmatch '(?i)text/event-stream') {
                    # 服务端未使用 SSE，按普通 JSON 响应读取
                    $result['ok'] = $true
                    $result['sse'] = $false
                    $result['content'] = $reader.ReadToEnd()
                    return $result
                }
                $result['ok'] = $true
                $result['sse'] = $true
                $toolEntries = @{}
                while ($true) {
                    $line = $reader.ReadLine()
                    if ($null -eq $line) { break }
                    $trimmedLine = $line.Trim()
                    if ($trimmedLine.Length -eq 0) { continue }
                    if ($trimmedLine.StartsWith(':')) { continue }
                    if ($trimmedLine.StartsWith('event:')) { continue }
                    if (-not $trimmedLine.StartsWith('data:')) { continue }
                    $dataText = $trimmedLine.Substring(5).Trim()
                    if ([string]::IsNullOrEmpty($dataText)) { continue }
                    if ($dataText -eq '[DONE]') { break }
                    $chunk = $null
                    try { $chunk = $dataText | ConvertFrom-Json } catch {
                        # 与 llm-agent 页面 readCompletion 一致：SSE 数据解析失败视为本次模型响应异常，由上层自动切换模型重试
                        $result['ok'] = $false
                        $result['error'] = '模型返回内容解析失败'
                        break
                    }
                    if ($null -eq $chunk) { continue }
                    if ($null -ne $chunk.error) {
                        $streamError = ''
                        if ($chunk.error -is [string]) { $streamError = [string]$chunk.error }
                        elseif ($null -ne $chunk.error.message) { $streamError = [string]$chunk.error.message }
                        elseif ($null -ne $chunk.error.type) { $streamError = [string]$chunk.error.type }
                        elseif ($null -ne $chunk.error.code) { $streamError = [string]$chunk.error.code }
                        if ([string]::IsNullOrEmpty($streamError)) { $streamError = '流式响应返回错误' }
                        $result['ok'] = $false
                        $result['error'] = $streamError
                        break
                    }
                    if (-not [string]::IsNullOrWhiteSpace([string]$chunk.model)) { $result['model'] = [string]$chunk.model }
                    if ($null -ne $chunk.usage) {
                        if ($null -ne $chunk.usage.prompt_tokens) { $result['usagePrompt'] = [int]$chunk.usage.prompt_tokens }
                        if ($null -ne $chunk.usage.completion_tokens) { $result['usageCompletion'] = [int]$chunk.usage.completion_tokens }
                        if ($null -ne $chunk.usage.total_tokens) { $result['usageTotal'] = [int]$chunk.usage.total_tokens }
                    }
                    $choiceList = @($chunk.choices)
                    if ($choiceList.Count -eq 0) { continue }
                    $delta = $choiceList[0].delta
                    if ($null -eq $delta) { continue }
                    $deltaReasoning = ''
                    if ($null -ne $delta.reasoning_content) {
                        $deltaReasoning = [string]$delta.reasoning_content
                    } elseif ($null -ne $delta.reasoning) {
                        $deltaReasoning = [string]$delta.reasoning
                    }
                    if (-not [string]::IsNullOrEmpty($deltaReasoning)) {
                        [void]$reasoningBuilder.Append($deltaReasoning)
                        # 推理内容已经通过 reasoning_delta 实时推送，标记为流式响应，避免上层再按“非流式响应”重复推送 reasoning_text
                        $result['streamed'] = $true
                        if ($null -ne $EventQueue) {
                            try { $EventQueue.Enqueue(@{ type = 'reasoning_delta'; content = $deltaReasoning }) } catch { }
                        }
                    }
                    $deltaContent = ''
                    if ($null -ne $delta.content) {
                        if ($delta.content -is [string]) {
                            $deltaContent = [string]$delta.content
                        } elseif ($delta.content -is [array]) {
                            foreach ($contentPart in @($delta.content)) {
                                if ($null -ne $contentPart -and $null -ne $contentPart.text) { $deltaContent += [string]$contentPart.text }
                            }
                        } else {
                            $deltaContent = [string]$delta.content
                        }
                    }
                    if (-not [string]::IsNullOrEmpty($deltaContent)) {
                        [void]$textBuilder.Append($deltaContent)
                        $result['streamed'] = $true
                        if ($null -ne $EventQueue) {
                            try { $EventQueue.Enqueue(@{ type = 'stream_delta'; content = $deltaContent }) } catch { }
                        }
                    }
                    if ($null -ne $delta.tool_calls) {
                        foreach ($toolDelta in @($delta.tool_calls)) {
                            if ($null -eq $toolDelta) { continue }
                            $toolIndex = 0
                            if ($null -ne $toolDelta.index) { $toolIndex = [int]$toolDelta.index }
                            if (-not $toolEntries.ContainsKey($toolIndex)) {
                                $toolEntries[$toolIndex] = @{ id = ''; name = ''; arguments = '' }
                            }
                            $entry = $toolEntries[$toolIndex]
                            if ($null -ne $toolDelta.id -and -not [string]::IsNullOrWhiteSpace([string]$toolDelta.id)) {
                                $entry['id'] = [string]$toolDelta.id
                            }
                            $deltaFunction = $toolDelta.function
                            if ($null -ne $deltaFunction) {
                                $deltaName = [string]$deltaFunction.name
                                if (-not [string]::IsNullOrEmpty($deltaName)) {
                                    $existingName = [string]$entry['name']
                                    if ([string]::IsNullOrEmpty($existingName)) {
                                        $entry['name'] = $deltaName
                                    } elseif ($deltaName -ne $existingName -and -not $existingName.EndsWith($deltaName)) {
                                        $entry['name'] = $existingName + $deltaName
                                    }
                                }
                                if ($null -ne $deltaFunction.arguments) {
                                    $entry['arguments'] = [string]$entry['arguments'] + [string]$deltaFunction.arguments
                                }
                            }
                        }
                    }
                }
                $finalText = $textBuilder.ToString()
                $result['text'] = $finalText
                $result['reasoning'] = $reasoningBuilder.ToString()
                $result['statusCode'] = [int]$response.StatusCode
                $toolCallList = New-Object System.Collections.Generic.List[object]
                $toolKeys = @($toolEntries.Keys | Sort-Object)
                foreach ($toolKey in $toolKeys) {
                    $entry = $toolEntries[$toolKey]
                    if ([string]::IsNullOrWhiteSpace([string]$entry['name'])) { continue }
                    $toolCallId = [string]$entry['id']
                    if ([string]::IsNullOrWhiteSpace($toolCallId)) {
                        $toolCallId = 'call_' + [Guid]::NewGuid().ToString('N').Substring(0, 10)
                    }
                    $toolCallList.Add([ordered]@{
                        id = $toolCallId
                        type = 'function'
                        function = [ordered]@{
                            name = [string]$entry['name']
                            arguments = [string]$entry['arguments']
                        }
                    })
                }
                $result['tool_calls'] = @($toolCallList.ToArray())
                if ([int]$result['usageTotal'] -le 0) {
                    $result['usageTotal'] = [int]$result['usagePrompt'] + [int]$result['usageCompletion']
                }
                if ([bool]$result['streamed'] -and $null -ne $EventQueue) {
                    try { $EventQueue.Enqueue(@{ type = 'stream_end'; content = $finalText }) } catch { }
                }
                return $result
            } catch {
                # 流读取中途异常：保留已接收内容并结束流式块，随后由上层显示错误
                if ([string]::IsNullOrEmpty([string]$result['error'])) {
                    $result['ok'] = $false
                    $result['error'] = '流式响应读取失败: ' + $_.Exception.Message
                }
                if ([bool]$result['streamed'] -and $null -ne $EventQueue) {
                    try { $EventQueue.Enqueue(@{ type = 'stream_end'; content = $textBuilder.ToString() }) } catch { }
                }
                return $result
            } finally {
                $reader.Dispose()
            }
        } catch [System.Net.WebException] {
            $webException = $_.Exception
            if ($null -ne $webException.Response) {
                try {
                    $errorResponse = $webException.Response
                    $statusCode = [int]$errorResponse.StatusCode
                    $errorStream = $errorResponse.GetResponseStream()
                    $errorReader = [System.IO.StreamReader]::new($errorStream, [System.Text.Encoding]::UTF8, $true)
                    $errorContent = ''
                    try {
                        $errorContent = $errorReader.ReadToEnd()
                    } finally {
                        $errorReader.Dispose()
                        $errorResponse.Dispose()
                    }
                    $result['statusCode'] = $statusCode
                    $result['responseBody'] = $errorContent
                    $errorMessage = ''
                    try {
                        $errorJson = $errorContent | ConvertFrom-Json
                        if ($null -ne $errorJson.error) {
                            if ($errorJson.error -is [string]) { $errorMessage = [string]$errorJson.error }
                            elseif ($null -ne $errorJson.error.message) { $errorMessage = [string]$errorJson.error.message }
                            elseif ($null -ne $errorJson.error.type) { $errorMessage = [string]$errorJson.error.type }
                            elseif ($null -ne $errorJson.error.code) { $errorMessage = [string]$errorJson.error.code }
                        } elseif ($null -ne $errorJson.message) {
                            $errorMessage = [string]$errorJson.message
                        }
                    } catch { }
                    if ([string]::IsNullOrEmpty($errorMessage)) { $errorMessage = $webException.Message }
                    $result['error'] = "HTTP ${statusCode}: $errorMessage"
                } catch {
                    $result['error'] = $webException.Message
                }
            } else {
                if ($webException.Status -eq [System.Net.WebExceptionStatus]::Timeout -and $TimeoutSeconds -gt 0) {
                    $result['error'] = "请求超时（$TimeoutSeconds 秒）"
                } else {
                    $result['error'] = '网络请求失败: ' + $webException.Message
                }
            }
            return $result
        } catch {
            $result['ok'] = $false
            $result['error'] = '网络请求失败: ' + $_.Exception.Message
            return $result
        } finally {
            if ($null -ne $response) { try { $response.Dispose() } catch { } }
            if (-not [string]::IsNullOrEmpty($trackedRequestKey) -and $null -ne $script:agentRequestTracker) {
                try {
                    $trackedEntry = $script:agentRequestTracker[$trackedRequestKey]
                    if ($trackedEntry -is [hashtable] -and [object]::ReferenceEquals($trackedEntry['request'], $request)) {
                        $script:agentRequestTracker.Remove($trackedRequestKey)
                    }
                } catch { }
            }
        }
    }
    # 请求一次 Chat Completions（单个模型），解析文本、推理内容和 tool_calls（非 SSE 普通 JSON 响应）
    function Invoke-AgentSingleModelRequest {
        param([object[]]$Messages, [hashtable]$Config, $EventQueue = $null)
        $modelName = [string]$Config['model']
        $modelResult = @{ ok = $false; model = $modelName; content = ''; tool_calls = @(); error = ''; usagePrompt = 0; usageCompletion = 0; usageTotal = 0; streamed = $false; reasoning = ''; statusCode = 0; responseBody = '' }
        if ([string]::IsNullOrWhiteSpace($modelName)) { $modelResult['error'] = '未指定模型'; return $modelResult }
        $useStream = ($null -ne $EventQueue)
        $baseUrlText = ConvertTo-NormalizedBaseUrl -BaseUrl ([string]$Config['baseUrl'])
        $bodyText = ConvertTo-Json -InputObject ([ordered]@{
            model = $modelName
            messages = @($Messages)
            tools = @(Get-AgentToolDefinitions)
            tool_choice = 'auto'
            stream = $useStream
        }) -Depth 50 -Compress
        if ($useStream) {
            $streamResponse = Invoke-AgentChatStreamRequest -Url ($baseUrlText + '/chat/completions') -ApiKey ([string]$Config['apiKey']) -BodyText $bodyText -EventQueue $EventQueue
            $modelResult['usagePrompt'] = [int]$streamResponse['usagePrompt']
            $modelResult['usageCompletion'] = [int]$streamResponse['usageCompletion']
            $modelResult['usageTotal'] = [int]$streamResponse['usageTotal']
            $modelResult['streamed'] = [bool]$streamResponse['streamed']
            $modelResult['reasoning'] = [string]$streamResponse['reasoning']
            $modelResult['statusCode'] = [int]$streamResponse['statusCode']
            $modelResult['responseBody'] = [string]$streamResponse['responseBody']
            if (-not $streamResponse['ok']) { $modelResult['error'] = '模型请求失败: ' + [string]$streamResponse['error']; return $modelResult }
            if ([bool]$streamResponse['sse']) {
                $modelResult['ok'] = $true
                if (-not [string]::IsNullOrWhiteSpace([string]$streamResponse['model'])) { $modelResult['model'] = [string]$streamResponse['model'] }
                $modelResult['content'] = [string]$streamResponse['text']
                $modelResult['tool_calls'] = @($streamResponse['tool_calls'])
                $modelResult['responseBody'] = ''
                return $modelResult
            }
            $response = @{ ok = $true; content = [string]$streamResponse['content']; error = '' }
        } else {
            $response = Invoke-AgentWebRequest -Method 'POST' -Url ($baseUrlText + '/chat/completions') -ApiKey ([string]$Config['apiKey']) -BodyText $bodyText
        }
        $modelResult['statusCode'] = [int]$response['statusCode']
        $modelResult['responseBody'] = [string]$response['content']
        if (-not $response['ok']) {
            $modelResult['error'] = '模型请求失败: ' + [string]$response['error']
            return $modelResult
        }
        try {
            $responseText = [string]$response['content']
            $responseJson = $responseText | ConvertFrom-Json
            $usagePrompt = 0
            $usageCompletion = 0
            $usageTotal = 0
            if ($null -ne $responseJson.usage) {
                if ($null -ne $responseJson.usage.prompt_tokens) { $usagePrompt = [int]$responseJson.usage.prompt_tokens }
                if ($null -ne $responseJson.usage.completion_tokens) { $usageCompletion = [int]$responseJson.usage.completion_tokens }
                if ($null -ne $responseJson.usage.total_tokens) { $usageTotal = [int]$responseJson.usage.total_tokens }
            }
            if ($usageTotal -le 0) { $usageTotal = $usagePrompt + $usageCompletion }
            $modelResult['usagePrompt'] = $usagePrompt
            $modelResult['usageCompletion'] = $usageCompletion
            $modelResult['usageTotal'] = $usageTotal
            if ($null -ne $responseJson.error) {
                $errorMessage = ''
                if ($responseJson.error -is [string]) { $errorMessage = [string]$responseJson.error }
                elseif ($null -ne $responseJson.error.message) { $errorMessage = [string]$responseJson.error.message }
                elseif ($null -ne $responseJson.error.type) { $errorMessage = [string]$responseJson.error.type }
                elseif ($null -ne $responseJson.error.code) { $errorMessage = [string]$responseJson.error.code }
                if ([string]::IsNullOrEmpty($errorMessage)) { $errorMessage = '模型服务返回错误' }
                $modelResult['statusCode'] = 200
                $modelResult['error'] = '模型请求失败: ' + $errorMessage
                return $modelResult
            }
            $choiceList = @($responseJson.choices)
            if ($choiceList.Count -eq 0 -or $null -eq $choiceList[0].message) {
                $modelResult['statusCode'] = 200
                $modelResult['error'] = '模型响应缺少 choices[0].message'
                return $modelResult
            }
            $responseMessage = $choiceList[0].message
            if ($null -ne $responseMessage.reasoning_content) { $modelResult['reasoning'] = [string]$responseMessage.reasoning_content }
            elseif ($null -ne $responseMessage.reasoning) { $modelResult['reasoning'] = [string]$responseMessage.reasoning }
            $assistantText = ''
            if ($null -ne $responseMessage.content) {
                if ($responseMessage.content -is [string]) { $assistantText = [string]$responseMessage.content }
                elseif ($responseMessage.content -is [array]) {
                    foreach ($contentPart in @($responseMessage.content)) { if ($null -ne $contentPart -and $null -ne $contentPart.text) { $assistantText += [string]$contentPart.text } }
                } else { $assistantText = [string]$responseMessage.content }
            }
            $toolCallList = New-Object System.Collections.Generic.List[object]
            if ($null -ne $responseMessage.tool_calls) {
                foreach ($rawToolCall in @($responseMessage.tool_calls)) {
                    if ($null -eq $rawToolCall -or $null -eq $rawToolCall.function) { continue }
                    $functionName = [string]$rawToolCall.function.name
                    if ([string]::IsNullOrWhiteSpace($functionName)) { continue }
                    $argumentsText = ''
                    if ($null -ne $rawToolCall.function.arguments) {
                        if ($rawToolCall.function.arguments -is [string]) { $argumentsText = [string]$rawToolCall.function.arguments }
                        else { try { $argumentsText = ConvertTo-Json -InputObject $rawToolCall.function.arguments -Depth 20 -Compress } catch { $argumentsText = [string]$rawToolCall.function.arguments } }
                    }
                    $toolCallId = [string]$rawToolCall.id
                    if ([string]::IsNullOrWhiteSpace($toolCallId)) { $toolCallId = 'call_' + [Guid]::NewGuid().ToString('N').Substring(0, 10) }
                    $toolCallList.Add([ordered]@{ id = $toolCallId; type = 'function'; function = [ordered]@{ name = $functionName; arguments = $argumentsText } })
                }
            }
            $modelResult['ok'] = $true
            $modelResult['statusCode'] = 200
            $modelResult['responseBody'] = ''
            $modelResult['content'] = $assistantText
            $modelResult['tool_calls'] = @($toolCallList.ToArray())
            return $modelResult
        } catch {
            $modelResult['statusCode'] = 200
            $modelResult['error'] = '解析模型响应失败: ' + $_.Exception.Message
            return $modelResult
        }
    }
    # 执行一轮 Agent 对话（可能包含多次模型请求和工具调用；单个模型的失败由页面自动切换下一个模型重试）
    function Invoke-Agent-Turn {
        param([object[]]$History, [hashtable]$Config, [int]$Depth = 0, $EventQueue = $null, $SharedJobs = $null, $RuntimeRegistry = $null, $AskStore = $null)
        $messages = New-Object System.Collections.Generic.List[object]
        foreach ($historyItem in @($History)) {
            if ($null -ne $historyItem) { $messages.Add($historyItem) }
        }
        $modelName = [string]$Config['model']
        $toolCallCount = 0
        $toolCallTrace = @()
        $round = 0
        $lastText = ''
        $lastModelName = $modelName
        $usagePrompt = 0
        $usageCompletion = 0
        $usageTotal = 0
        # 不限制工具调用轮数：模型调用工具就继续执行，直到模型给出最终回复或出错
        while ($true) {
            $round++
            if ($null -ne $EventQueue) {
                $EventQueue.Enqueue(@{ type = 'round_start'; round = $round })
                $EventQueue.Enqueue(@{ type = 'status'; text = '正在思考…' })
            }
            $systemPromptText = Get-AgentSystemPrompt -Config $Config -Depth $Depth
            $requestMessages = @([ordered]@{ role = 'system'; content = $systemPromptText }) + @($messages.ToArray())
            $modelResponse = Invoke-AgentSingleModelRequest -Messages $requestMessages -Config $Config -EventQueue $EventQueue
            $usagePrompt += [int]$modelResponse['usagePrompt']
            $usageCompletion += [int]$modelResponse['usageCompletion']
            $usageTotal += [int]$modelResponse['usageTotal']
            if (-not $modelResponse['ok']) {
                $errorStatus = [int]$modelResponse['statusCode']
                if ($errorStatus -lt 400) { $errorStatus = 502 }
                $errorModelName = $lastModelName
                if (-not [string]::IsNullOrWhiteSpace([string]$modelResponse['model'])) { $errorModelName = [string]$modelResponse['model'] }
                return @{
                    ok = $false
                    output = $lastText
                    error = [string]$modelResponse['error']
                    toolCalls = $toolCallCount
                    model = $errorModelName
                    trace = @($toolCallTrace)
                    errorBody = [string]$modelResponse['responseBody']
                    errorStatus = $errorStatus
                    usagePrompt = $usagePrompt
                    usageCompletion = $usageCompletion
                    usageTotal = $usageTotal
                }
            }
            if (-not [string]::IsNullOrWhiteSpace([string]$modelResponse['model'])) {
                $lastModelName = [string]$modelResponse['model']
            }
            $modelStreamed = [bool]$modelResponse['streamed']
            $modelReasoning = [string]$modelResponse['reasoning']
            if (-not $modelStreamed -and -not [string]::IsNullOrWhiteSpace($modelReasoning) -and $null -ne $EventQueue) {
                # 非流式（普通 JSON）响应一次性返回推理过程
                $EventQueue.Enqueue(@{ type = 'reasoning_text'; content = $modelReasoning })
            }
            $assistantText = [string]$modelResponse['content']
            $toolCalls = @($modelResponse['tool_calls'])
            if ($toolCalls.Count -eq 0) {
                if ([string]::IsNullOrWhiteSpace($assistantText)) {
                    return @{
                        ok = $false
                        output = $lastText
                        error = '模型未生成正文'
                        toolCalls = $toolCallCount
                        model = $lastModelName
                        trace = @($toolCallTrace)
                        errorStatus = 502
                        usagePrompt = $usagePrompt
                        usageCompletion = $usageCompletion
                        usageTotal = $usageTotal
                    }
                }
                $messages.Add([ordered]@{ role = 'assistant'; content = $assistantText })
                $lastText = $assistantText
                return @{
                    ok = $true
                    output = $assistantText
                    error = ''
                    toolCalls = $toolCallCount
                    model = $lastModelName
                    trace = @($toolCallTrace)
                    usagePrompt = $usagePrompt
                    usageCompletion = $usageCompletion
                    usageTotal = $usageTotal
                    reasoning = $modelReasoning
                }
            }
            # 确保 tool_call id 在历史中唯一，避免模型复用相同 id
            $usedToolCallIds = @{}
            foreach ($existingMessage in $messages) {
                if ($existingMessage -is [System.Collections.IDictionary] -and $existingMessage.Contains('tool_calls')) {
                    foreach ($existingCall in @($existingMessage['tool_calls'])) {
                        if ($null -ne $existingCall -and $null -ne $existingCall['id']) {
                            $usedToolCallIds[[string]$existingCall['id']] = $true
                        }
                    }
                }
            }
            foreach ($toolCall in $toolCalls) {
                $callIdText = [string]$toolCall['id']
                if ([string]::IsNullOrWhiteSpace($callIdText) -or $usedToolCallIds.ContainsKey($callIdText)) {
                    do {
                        $callIdText = 'call_' + [Guid]::NewGuid().ToString('N').Substring(0, 12)
                    } while ($usedToolCallIds.ContainsKey($callIdText))
                    $toolCall['id'] = $callIdText
                }
                $usedToolCallIds[$callIdText] = $true
            }
            $messages.Add([ordered]@{
                role = 'assistant'
                content = $assistantText
                tool_calls = $toolCalls
            })
            if (-not [string]::IsNullOrWhiteSpace($assistantText)) {
                $lastText = $assistantText
                if ($null -ne $EventQueue -and -not $modelStreamed) {
                    $EventQueue.Enqueue(@{ type = 'assistant_text'; content = $assistantText })
                }
            }
            foreach ($toolCall in $toolCalls) {
                $toolCallId = [string]$toolCall['id']
                $toolName = [string]$toolCall['function']['name']
                $toolArgumentsText = [string]$toolCall['function']['arguments']
                if ($null -ne $EventQueue) {
                    $EventQueue.Enqueue(@{ type = 'tool_call'; id = $toolCallId; name = $toolName; arguments = $toolArgumentsText; round = $round })
                }
                $argumentsTable = @{}
                $parseError = ''
                if (-not [string]::IsNullOrWhiteSpace($toolArgumentsText)) {
                    try {
                        $parsedArguments = $toolArgumentsText | ConvertFrom-Json
                        if ($null -ne $parsedArguments -and $parsedArguments -isnot [string] -and $parsedArguments -isnot [array]) {
                            foreach ($argumentProperty in $parsedArguments.PSObject.Properties) {
                                $argumentsTable[$argumentProperty.Name] = $argumentProperty.Value
                            }
                        }
                    } catch {
                        $parseError = $_.Exception.Message
                    }
                }
                if (-not [string]::IsNullOrEmpty($parseError)) {
                    $toolResult = [ordered]@{ ok = $false; error = "工具参数 JSON 解析失败: $parseError" }
                } else {
                    $toolResult = Invoke-AgentTool -Name $toolName -Arguments $argumentsTable -Config $Config -Depth $Depth -SharedJobs $SharedJobs -RuntimeRegistry $RuntimeRegistry -EventQueue $EventQueue -AskStore $AskStore
                }
                $toolCallCount++
                $toolResultText = ''
                try {
                    $toolResultText = ConvertTo-Json -InputObject $toolResult -Depth 30 -Compress
                } catch {
                    $toolResultText = '{"ok":false,"error":"工具结果序列化失败"}'
                }
                $messages.Add([ordered]@{
                    role = 'tool'
                    tool_call_id = $toolCallId
                    content = $toolResultText
                })
                $toolOk = $false
                if ($toolResult -is [System.Collections.IDictionary]) {
                    if ($toolResult.Contains('ok')) { $toolOk = [bool]$toolResult['ok'] }
                } elseif ($null -ne $toolResult.ok) {
                    $toolOk = [bool]$toolResult.ok
                }
                $toolCallTrace += [ordered]@{
                    round = $round
                    name = $toolName
                    arguments = $argumentsTable
                    result = $toolResult
                }
                if ($null -ne $EventQueue) {
                    $EventQueue.Enqueue(@{ type = 'tool_result'; id = $toolCallId; name = $toolName; ok = $toolOk; content = $toolResultText })
                }
            }
        }
    }
function Get-Agent-CoreSource {
        param([string[]]$FunctionNames)
        $tokens = $null
        $parseErrors = $null
        $scriptAst = [System.Management.Automation.Language.Parser]::ParseFile($PSCommandPath, [ref]$tokens, [ref]$parseErrors)
        $functionAsts = $scriptAst.FindAll({
            param($node)
            ($node -is [System.Management.Automation.Language.FunctionDefinitionAst]) -and ($FunctionNames -contains $node.Name)
        }, $true)
        $sourceParts = @()
        foreach ($functionName in $FunctionNames) {
            $matchedAst = $functionAsts | Where-Object { $_.Name -eq $functionName } | Select-Object -First 1
            if ($null -ne $matchedAst) {
                $sourceParts += $matchedAst.Extent.Text
            }
        }
        return ($sourceParts -join "`n`n")
    }
    # 核心函数清单，子 Agent 的独立 Runspace 以及本地 HTTP 服务处理请求时注入这些函数
    $script:coreFunctionNames = @(
        'ConvertTo-NormalizedBaseUrl',
        'Resolve-AgentPath',
        'Resolve-AgentCommandPath',
        'ConvertTo-AgentIntValue',
        'Get-AgentPreviewText',
        'Get-AgentEncodingInfo',
        'Split-AgentTextLines',
        'Read-File-Tool',
        'New-AgentFileBackup',
        'Write-File-Tool',
        'ConvertFrom-AgentProcessBytes',
        'Stop-AgentProcessTree',
        'Invoke-RunFile-Tool',
        'Invoke-AgentWebRequest',
        'Get-AgentToolDefinitions',
        'Get-AgentSystemPrompt',
        'Remove-SubAgentRuntime',
        'Start-SubAgentRunspace',
        'New-SubAgentTool',
        'Invoke-AskUserTool',
        'Invoke-AgentTool',
        'Invoke-AgentChatStreamRequest',
        'Invoke-AgentSingleModelRequest',
        'Invoke-Agent-Turn'
    )
    $script:agentCoreSource = Get-Agent-CoreSource -FunctionNames $script:coreFunctionNames
    if ([string]::IsNullOrWhiteSpace($script:agentCoreSource)) {
        throw '组装 Agent 核心函数源码失败'
    }
    # 主进程与子 Agent、HTTP 请求处理共享的运行时表
    $script:agentSharedJobs = [hashtable]::Synchronized(@{})
    $script:agentRuntimeRegistry = [hashtable]::Synchronized(@{})
    $script:agentRequestTracker = [hashtable]::Synchronized(@{})
    $script:agentProcessTracker = [hashtable]::Synchronized(@{})
} catch {
    Handle-Exception $_
    pause
    exit 1
}

# ———————————————————————————————— 4: 本地 HTTP 服务（静态页面 + API） ————————————————————————————————

try {
    # 读取 JSON 字段（兼容字典和 PSCustomObject）
function Get-Json-PropertyValue {
        param($Object, [string]$Name)
        if ($null -eq $Object) { return $null }
        if ($Object -is [System.Collections.IDictionary]) {
            if ($Object.Contains($Name)) { return $Object[$Name] }
            return $null
        }
        $property = $Object.PSObject.Properties[$Name]
        if ($null -ne $property) { return $property.Value }
        return $null
    }
    # 读取 models.json 中的模型配置列表（与 llm-agent / llm-proxy 的 models.json 格式一致）
    function Get-AgentModelsJsonOptions {
        param([string]$JsonPath)
        $result = @{ ok = $false; path = $JsonPath; options = @(); error = '' }
        if ([string]::IsNullOrWhiteSpace($JsonPath)) { $result['error'] = 'models.json 路径为空'; return $result }
        if (-not [System.IO.File]::Exists($JsonPath)) { $result['error'] = '文件不存在'; return $result }
        try {
            $jsonText = [System.IO.File]::ReadAllText($JsonPath, [System.Text.Encoding]::UTF8)
            if ([string]::IsNullOrWhiteSpace($jsonText)) { $result['error'] = '文件内容为空'; return $result }
            $modelsJson = $jsonText | ConvertFrom-Json
            $options = New-Object System.Collections.Generic.List[object]
            foreach ($modelItem in @($modelsJson.models)) {
                if ($null -eq $modelItem) { continue }
                $modelId = [string](Get-Json-PropertyValue -Object $modelItem -Name 'id')
                if ([string]::IsNullOrWhiteSpace($modelId)) { continue }
                $rawUrl = [string](Get-Json-PropertyValue -Object $modelItem -Name 'url')
                if ([string]::IsNullOrWhiteSpace($rawUrl)) { continue }
                $baseUrlText = ConvertTo-NormalizedBaseUrl -BaseUrl $rawUrl
                $parsedUri = $null
                if (-not [System.Uri]::TryCreate($baseUrlText, [System.UriKind]::Absolute, [ref]$parsedUri) -or ($parsedUri.Scheme -ne 'http' -and $parsedUri.Scheme -ne 'https')) { continue }
                $nameText = [string](Get-Json-PropertyValue -Object $modelItem -Name 'name')
                $vendorText = [string](Get-Json-PropertyValue -Object $modelItem -Name 'vendor')
                $displayName = if ([string]::IsNullOrWhiteSpace($nameText)) { $vendorText } else { $nameText }
                $options.Add(@{
                    id = $modelId.Trim()
                    name = $displayName
                    vendor = $vendorText
                    baseUrl = $baseUrlText
                    apiKey = [string](Get-Json-PropertyValue -Object $modelItem -Name 'apiKey')
                    desc = [string](Get-Json-PropertyValue -Object $modelItem -Name 'desc')
                })
            }
            if ($options.Count -eq 0) { $result['error'] = '未找到包含有效地址的模型配置'; return $result }
            $result['ok'] = $true
            $result['options'] = @($options.ToArray())
            return $result
        } catch {
            $result['error'] = ('解析失败: ' + $_.Exception.Message)
            return $result
        }
    }
    # 读取 HTTP 请求体文本
    function Read-AgentHttpBody {
        param($Context)
        $reader = [System.IO.StreamReader]::new($Context.Request.InputStream, [System.Text.Encoding]::UTF8)
        try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
    }
    # 发送固定长度 HTTP 响应并关闭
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
    # 发送 JSON 响应
    function Send-AgentHttpJson {
        param($Context, [int]$StatusCode, $Data)
        $jsonText = ConvertTo-Json -InputObject $Data -Depth 30 -Compress
        Send-AgentHttpBytes -Context $Context -StatusCode $StatusCode -ContentType 'application/json; charset=utf-8' -Bytes ([System.Text.Encoding]::UTF8.GetBytes($jsonText))
    }
    # 发送 OpenAI 风格的错误 JSON 响应
    function Send-AgentHttpError {
        param($Context, [int]$StatusCode, [string]$Message)
        if ([string]::IsNullOrWhiteSpace($Message)) { $Message = 'request failed' }
        Send-AgentHttpJson -Context $Context -StatusCode $StatusCode -Data ([ordered]@{ error = [ordered]@{ message = $Message; type = $Message; code = $Message; param = $Message } })
    }
    # 发送静态文件
    function Send-AgentStaticFile {
        param($Context, [string]$FilePath, [string]$ContentType)
        if ([string]::IsNullOrEmpty($FilePath) -or -not [System.IO.File]::Exists($FilePath)) {
            Send-AgentHttpError -Context $Context -StatusCode 404 -Message 'not found'
            return
        }
        $fileBytes = $null
        try { $fileBytes = [System.IO.File]::ReadAllBytes($FilePath) } catch { Send-AgentHttpError -Context $Context -StatusCode 500 -Message 'read file failed'; return }
        Send-AgentHttpBytes -Context $Context -StatusCode 200 -ContentType $ContentType -Bytes $fileBytes
    }
    # SSE：首次写入时初始化响应头，之后逐条输出 data: 事件（与 llm-agent 页面 readCompletion 协议一致）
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
        $jsonText = ConvertTo-Json -InputObject $Data -Depth 30 -Compress
        Write-AgentSseRaw -Context $Context -StreamState $StreamState -Text ("data: " + $jsonText + "`n`n")
    }
    # 输出一个 chat.completion.chunk 帧（delta 为 @{} 表示结束帧）
    function Write-AgentSseChunk {
        param($Context, [hashtable]$StreamState, [hashtable]$Delta, [string]$FinishReason = $null, $Trace = $null)
        $choice = [ordered]@{ index = 0; delta = $Delta; finish_reason = $FinishReason }
        $chunk = [ordered]@{
            id = [string]$StreamState['assistantId']
            object = 'chat.completion.chunk'
            created = [long]$StreamState['created']
            model = [string]$StreamState['model']
            choices = @($choice)
        }
        if ($null -ne $Trace) { $chunk['agent_trace'] = @($Trace) }
        Write-AgentSseEvent -Context $Context -StreamState $StreamState -Data $chunk
    }
    # 把一个 Agent 运行事件翻译成 llm-agent 页面可识别的 SSE 事件
    function Send-AgentServerTurnEvent {
        param($Context, [hashtable]$StreamState, $EventItem)
        if ($null -eq $EventItem) { return }
        $eventType = [string]$EventItem['type']
        if ($eventType -eq 'reasoning_delta' -or $eventType -eq 'reasoning_text' -or $eventType -eq 'stream_delta' -or $eventType -eq 'assistant_text') {
            $content = [string]$EventItem['content']
            if ([string]::IsNullOrEmpty($content)) { return }
            $delta = [ordered]@{}
            if (-not [bool]$StreamState['roleSent']) {
                $delta['role'] = 'assistant'
                $StreamState['roleSent'] = $true
            }
            if ($eventType -eq 'reasoning_delta' -or $eventType -eq 'reasoning_text') {
                $delta['reasoning_content'] = $content
            } else {
                [void]$StreamState['streamedContent'].Append($content)
                $delta['content'] = $content
            }
            Write-AgentSseChunk -Context $Context -StreamState $StreamState -Delta $delta
            return
        }
        if ($eventType -eq 'tool_call') {
            $toolId = [string]$EventItem['id']
            $toolName = [string]$EventItem['name']
            if ([string]::IsNullOrWhiteSpace($toolName)) { $toolName = '未知工具' }
            $toolRound = [int]$EventItem['round']
            if ($toolRound -lt 1) { $toolRound = 1 }
            $argumentValue = $EventItem['arguments']
            $argumentText = if ($argumentValue -is [string]) { [string]$argumentValue } else { '' }
            $parsedArguments = @{}
            if (-not [string]::IsNullOrWhiteSpace($argumentText)) {
                try { $parsedArguments = $argumentText | ConvertFrom-Json } catch { $parsedArguments = $argumentText }
            }
            $index = [int]$StreamState['nextToolIndex']
            $StreamState['nextToolIndex'] = $index + 1
            $entry = @{ index = $index; round = $toolRound; name = $toolName; arguments = $parsedArguments }
            if (-not [string]::IsNullOrEmpty($toolId)) { $StreamState['toolEntries'][$toolId] = $entry }
            $StreamState['lastToolEntry'] = $entry
            Write-AgentSseEvent -Context $Context -StreamState $StreamState -Data ([ordered]@{ type = 'agent_tool'; index = $index; round = $toolRound; name = $toolName; arguments = $parsedArguments })
            return
        }
        if ($eventType -eq 'tool_result') {
            $toolId = [string]$EventItem['id']
            $toolName = [string]$EventItem['name']
            $entry = $null
            if (-not [string]::IsNullOrEmpty($toolId) -and $StreamState['toolEntries'].ContainsKey($toolId)) { $entry = $StreamState['toolEntries'][$toolId] }
            if ($null -eq $entry) { $entry = $StreamState['lastToolEntry'] }
            if ($null -eq $entry) { $entry = @{ index = 0; round = 1; name = $toolName; arguments = @{} } }
            $resultText = [string]$EventItem['content']
            $parsedResult = $resultText
            if (-not [string]::IsNullOrWhiteSpace($resultText)) {
                try { $parsedResult = $resultText | ConvertFrom-Json } catch { $parsedResult = $resultText }
            }
            Write-AgentSseEvent -Context $Context -StreamState $StreamState -Data ([ordered]@{ type = 'agent_tool'; index = [int]$entry['index']; round = [int]$entry['round']; name = [string]$entry['name']; arguments = $entry['arguments']; result = $parsedResult })
            return
        }
        if ($eventType -eq 'ask_user') {
            $timeoutSeconds = 300
            if ($null -ne $EventItem['timeoutSeconds']) { $timeoutSeconds = [int]$EventItem['timeoutSeconds'] }
            Write-AgentSseEvent -Context $Context -StreamState $StreamState -Data ([ordered]@{
                type = 'agent_ask_user'
                id = [string]$EventItem['id']
                question = [string]$EventItem['question']
                options = @($EventItem['options'])
                expires_at = [long]([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + $timeoutSeconds)
                timeout_seconds = $timeoutSeconds
            })
            return
        }
    }
    # 模型列表：同一 id 只返回一项（owned_by 为 name），默认模型排在最前
    function Invoke-AgentServerModels {
        param($Context, [hashtable]$State)
        $optionsResult = Get-AgentModelsJsonOptions -JsonPath ([string]$State['modelsJsonPath'])
        if (-not [bool]$optionsResult['ok']) {
            Send-AgentHttpError -Context $Context -StatusCode 500 -Message ([string]$optionsResult['error'])
            return
        }
        $defaultId = [string]$State['defaultModel']
        $data = New-Object System.Collections.Generic.List[object]
        $defaultEntry = $null
        $seen = @{}
        foreach ($option in @($optionsResult['options'])) {
            $id = [string]$option['id']
            if ([string]::IsNullOrWhiteSpace($id) -or $seen.ContainsKey($id)) { continue }
            $seen[$id] = $true
            $entry = [ordered]@{ id = $id; object = 'model'; created = 0; owned_by = [string]$option['name'] }
            if (-not [string]::IsNullOrEmpty($defaultId) -and $id -eq $defaultId) { $defaultEntry = $entry }
            else { [void]$data.Add($entry) }
        }
        if ($null -ne $defaultEntry) { $data.Insert(0, $defaultEntry) }
        Send-AgentHttpJson -Context $Context -StatusCode 200 -Data ([ordered]@{ object = 'list'; data = @($data.ToArray()) })
    }
    # 模型信息：返回指定 id 的模型详情，同 id 多条配置时随机取一条（与 llm-agent / llm-proxy 一致）
    function Invoke-AgentServerModelInfo {
        param($Context, [hashtable]$State, [string]$ModelId)
        $optionsResult = Get-AgentModelsJsonOptions -JsonPath ([string]$State['modelsJsonPath'])
        if (-not [bool]$optionsResult['ok']) {
            Send-AgentHttpError -Context $Context -StatusCode 500 -Message ([string]$optionsResult['error'])
            return
        }
        $modelPool = @($optionsResult['options'] | Where-Object { [string]$_['id'] -eq $ModelId })
        if ($modelPool.Count -eq 0) {
            Send-AgentHttpError -Context $Context -StatusCode 404 -Message 'model not found'
            return
        }
        $modelEntry = Get-Random -InputObject $modelPool
        Send-AgentHttpJson -Context $Context -StatusCode 200 -Data ([ordered]@{
            id = [string]$modelEntry['id']
            object = 'model'
            created = 0
            owned_by = [string]$modelEntry['name']
            name = [string]$modelEntry['name']
            vendor = [string]$modelEntry['vendor']
            desc = [string]$modelEntry['desc']
        })
    }
    # 追加一条调用日志到内存：字段与 llm-agent / llm-proxy 一致（timestamp / request / code / response），最多保留最近 100 条
    function Add-AgentLogRecord {
        param([hashtable]$State, $Request, [int]$StatusCode, $Response)
        $logRecords = $State['logRecords']
        if ($null -eq $logRecords) { return }
        try {
            [void]$logRecords.Add([ordered]@{
                timestamp = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss')
                request = $Request
                code = $StatusCode
                response = $Response
            })
            while ($logRecords.Count -gt 100) { $logRecords.RemoveAt(0) }
        } catch { }
    }
    # 记录调用日志并返回错误响应（请求校验失败时使用）
    function Send-AgentChatError {
        param($Context, [hashtable]$State, $Request, [int]$StatusCode, [string]$Message)
        Add-AgentLogRecord -State $State -Request $Request -StatusCode $StatusCode -Response $Message
        Send-AgentHttpError -Context $Context -StatusCode $StatusCode -Message $Message
    }
    # 提交 ask_user 卡片回答
    function Invoke-AgentServerAskAnswer {
        param($Context, [hashtable]$State)
        $request = $null
        try { $request = (Read-AgentHttpBody -Context $Context) | ConvertFrom-Json } catch { $request = $null }
        if ($null -eq $request) { Send-AgentHttpError -Context $Context -StatusCode 400 -Message 'request invalid'; return }
        $askId = [string](Get-Json-PropertyValue -Object $request -Name 'id')
        $answerValue = Get-Json-PropertyValue -Object $request -Name 'answer'
        $answerText = if ($null -eq $answerValue) { '' } else { ([string]$answerValue).Trim() }
        if ($askId -notmatch '^[a-f0-9]{64}$') { Send-AgentHttpError -Context $Context -StatusCode 400 -Message 'id invalid'; return }
        if ([string]::IsNullOrEmpty($answerText)) { Send-AgentHttpError -Context $Context -StatusCode 400 -Message 'answer required'; return }
        $asks = $State['asks']
        if ($null -eq $asks -or -not $asks.ContainsKey($askId)) { Send-AgentHttpError -Context $Context -StatusCode 404 -Message 'ask not found'; return }
        $slot = $asks[$askId]
        if ($slot -isnot [hashtable] -or [bool]$slot['answered']) { Send-AgentHttpError -Context $Context -StatusCode 409 -Message 'ask already answered'; return }
        try {
            $slot['answer'] = $answerText
            $slot['source'] = 'web'
            $slot['answered'] = $true
        } catch {
            Send-AgentHttpError -Context $Context -StatusCode 500 -Message 'ask save failed'
            return
        }
        Send-AgentHttpJson -Context $Context -StatusCode 200 -Data ([ordered]@{ ok = $true; id = $askId })
    }
    # 调用模型并执行工具循环：stream=true 按 llm-agent 的 SSE 协议流式返回，否则返回 chat.completion JSON
    function Invoke-AgentServerChat {
        param($Context, [hashtable]$State)
        $rawBody = ''
        $request = $null
        try {
            $rawBody = Read-AgentHttpBody -Context $Context
            $request = $rawBody | ConvertFrom-Json
        } catch { $request = $null }
        if ($null -eq $request) { Send-AgentChatError -Context $Context -State $State -Request $rawBody -StatusCode 400 -Message 'request invalid'; return }
        $rawMessages = Get-Json-PropertyValue -Object $request -Name 'messages'
        if ($null -eq $rawMessages) { Send-AgentChatError -Context $Context -State $State -Request $request -StatusCode 400 -Message 'messages invalid'; return }
        $history = New-Object System.Collections.Generic.List[object]
        foreach ($messageItem in @($rawMessages)) {
            if ($null -eq $messageItem) { continue }
            $roleText = [string](Get-Json-PropertyValue -Object $messageItem -Name 'role')
            if ([string]::IsNullOrWhiteSpace($roleText)) { continue }
            $contentValue = Get-Json-PropertyValue -Object $messageItem -Name 'content'
            $contentText = ''
            if ($contentValue -is [string]) {
                $contentText = [string]$contentValue
            } elseif ($null -ne $contentValue) {
                foreach ($partItem in @($contentValue)) {
                    if ($null -ne $partItem) {
                        $partText = Get-Json-PropertyValue -Object $partItem -Name 'text'
                        if ($null -ne $partText) { $contentText += [string]$partText }
                    }
                    if ($partItem -is [string]) { $contentText += [string]$partItem }
                }
            }
            $history.Add([ordered]@{ role = $roleText; content = $contentText })
        }
        if ($history.Count -eq 0) { Send-AgentChatError -Context $Context -State $State -Request $request -StatusCode 400 -Message 'messages invalid'; return }
        $requestModelId = [string](Get-Json-PropertyValue -Object $request -Name 'model')
        if ([string]::IsNullOrWhiteSpace($requestModelId)) { Send-AgentChatError -Context $Context -State $State -Request $request -StatusCode 400 -Message 'model required'; return }
        $optionsResult = Get-AgentModelsJsonOptions -JsonPath ([string]$State['modelsJsonPath'])
        if (-not [bool]$optionsResult['ok']) { Send-AgentChatError -Context $Context -State $State -Request $request -StatusCode 500 -Message ([string]$optionsResult['error']); return }
        $modelPool = @($optionsResult['options'] | Where-Object { [string]$_['id'] -eq $requestModelId })
        if ($modelPool.Count -eq 0) { Send-AgentChatError -Context $Context -State $State -Request $request -StatusCode 404 -Message 'model not found'; return }
        $modelEntry = Get-Random -InputObject $modelPool
        $config = @{
            baseUrl = [string]$modelEntry['baseUrl']
            apiKey = [string]$modelEntry['apiKey']
            model = [string]$modelEntry['id']
            workingDirectory = [string]$State['workingDirectory']
        }
        $turnId = 'turn-' + [Guid]::NewGuid().ToString('N').Substring(0, 12)
        # 与 llm-agent 一致：仅 stream === true 时走 SSE 流式，其余情况返回普通 JSON
        $streamValue = Get-Json-PropertyValue -Object $request -Name 'stream'
        $wantStream = ($streamValue -is [bool] -and [bool]$streamValue)
        $eventQueue = $null
        if ($wantStream) { $eventQueue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new() }
        $turnPayload = @{
            turnId = $turnId
            history = @($history.ToArray())
            config = $config
            coreSource = [string]$State['coreSource']
            eventQueue = $eventQueue
            sharedJobs = $State['sharedJobs']
            runtimeRegistry = $State['runtimeRegistry']
            askStore = $State['asks']
            requestTracker = $State['requestTracker']
            processTracker = $State['processTracker']
        }
        $turnScript = @'
param($Payload)
$ErrorActionPreference = 'Stop'
$coreSource = [string]$Payload['coreSource']
$script:agentCoreSource = $coreSource
$script:agentActiveTurnId = [string]$Payload['turnId']
$script:agentActiveSessionId = 'web'
$script:agentRequestTracker = $Payload['requestTracker']
$script:agentProcessTracker = $Payload['processTracker']
$script:agentTrackerKind = 'main'
$script:agentTrackerJobId = ''
$script:agentTrackerTurnId = [string]$Payload['turnId']
try {
    . ([scriptblock]::Create($coreSource))
    return Invoke-Agent-Turn -History @($Payload['history']) -Config $Payload['config'] -Depth 0 -EventQueue $Payload['eventQueue'] -SharedJobs $Payload['sharedJobs'] -RuntimeRegistry $Payload['runtimeRegistry'] -AskStore $Payload['askStore']
} catch {
    return @{ ok = $false; output = ''; error = ('Agent 执行异常: ' + $_.Exception.Message); toolCalls = 0; model = [string]$Payload['config']['model']; trace = @(); errorStatus = 500; usagePrompt = 0; usageCompletion = 0; usageTotal = 0 }
}
'@

        $streamState = @{
            sseStarted = $false
            assistantId = 'chatcmpl-' + [Guid]::NewGuid().ToString('N').Substring(0, 20)
            created = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
            model = [string]$config['model']
            streamedContent = [System.Text.StringBuilder]::new()
            toolEntries = @{}
            lastToolEntry = $null
            nextToolIndex = 0
            roleSent = $false
        }
        $turnRunspace = $null
        $turnPowerShell = $null
        $turnAsync = $null
        $turnResult = $null
        $completedNormally = $false
        try {
            try {
                $turnRunspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
                $turnRunspace.ApartmentState = [System.Threading.ApartmentState]::MTA
                $turnRunspace.Open()
                $turnPowerShell = [System.Management.Automation.PowerShell]::Create()
                $turnPowerShell.Runspace = $turnRunspace
                [void]$turnPowerShell.AddScript($turnScript)
                [void]$turnPowerShell.AddArgument($turnPayload)
                $turnAsync = $turnPowerShell.BeginInvoke()
            } catch {
                Send-AgentHttpError -Context $Context -StatusCode 500 -Message ('启动 Agent 执行空间失败: ' + $_.Exception.Message)
                $completedNormally = $false
                return
            }
            if ($wantStream) {
                # 边执行边把事件队列中的内容翻译为 SSE 帧写出
                while ($true) {
                    $eventItem = $null
                    $hadEvent = $false
                    while ($eventQueue.TryDequeue([ref]$eventItem)) {
                        $hadEvent = $true
                        Send-AgentServerTurnEvent -Context $Context -StreamState $streamState -EventItem $eventItem
                    }
                    if ($turnAsync.IsCompleted) {
                        while ($eventQueue.TryDequeue([ref]$eventItem)) {
                            Send-AgentServerTurnEvent -Context $Context -StreamState $streamState -EventItem $eventItem
                        }
                        break
                    }
                    if (-not $hadEvent) { Start-Sleep -Milliseconds 15 }
                }
            } else {
                # 非流式：不产生事件，等待本轮执行结束
                while (-not $turnAsync.IsCompleted) { Start-Sleep -Milliseconds 20 }
            }
            $outputs = $turnPowerShell.EndInvoke($turnAsync)
            if ($null -ne $outputs -and @($outputs).Count -gt 0) { $turnResult = @($outputs)[@($outputs).Count - 1] }
            $completedNormally = $true
        } catch {
            # 客户端断开或写入失败：中止本轮在途 HTTP 请求与本地进程
            if (-not [bool]$streamState['sseStarted']) {
                try { Send-AgentHttpError -Context $Context -StatusCode 500 -Message $_.Exception.Message } catch { }
            }
            try {
                foreach ($trackerKey in @($State['requestTracker'].Keys)) {
                    $trackedEntry = $State['requestTracker'][$trackerKey]
                    if ($trackedEntry -is [hashtable] -and [string]$trackedEntry['turnId'] -eq $turnId) {
                        try { if ($null -ne $trackedEntry['request']) { [void]$trackedEntry['request'].Abort() } } catch { }
                        try { $State['requestTracker'].Remove($trackerKey) } catch { }
                    }
                }
                foreach ($trackerKey in @($State['processTracker'].Keys)) {
                    $trackedEntry = $State['processTracker'][$trackerKey]
                    if ($trackedEntry -is [hashtable] -and [string]$trackedEntry['turnId'] -eq $turnId) {
                        try { if ($null -ne $trackedEntry['process']) { Stop-AgentProcessTree -Process $trackedEntry['process'] } } catch { }
                        try { $State['processTracker'].Remove($trackerKey) } catch { }
                    }
                }
                if ($null -ne $turnPowerShell -and $null -ne $turnAsync -and -not $turnAsync.IsCompleted) { [void]$turnPowerShell.BeginStop($null, $null) }
            } catch { }
        } finally {
            if ($completedNormally -or ($null -ne $turnAsync -and $turnAsync.IsCompleted)) {
                try { if ($null -ne $turnPowerShell) { $turnPowerShell.Dispose() } } catch { }
                try { if ($null -ne $turnRunspace) { $turnRunspace.Close(); $turnRunspace.Dispose() } } catch { }
            }
        }
        if (-not $completedNormally) {
            try { $Context.Response.Close() } catch { }
            return
        }
        if ($null -eq $turnResult) {
            try { Send-AgentHttpError -Context $Context -StatusCode 500 -Message 'Agent 未返回结果' } catch { }
            return
        }
        $trace = @()
        if ($null -ne $turnResult['trace']) { $trace = @($turnResult['trace']) }
        $resultModel = if ([string]::IsNullOrWhiteSpace([string]$turnResult['model'])) { [string]$config['model'] } else { [string]$turnResult['model'] }
        $turnOk = [bool]$turnResult['ok']
        $emptyReply = $false
        if (-not $turnOk) {
            $errorText = [string]$turnResult['error']
            if ([string]::IsNullOrWhiteSpace($errorText)) { $errorText = '未知错误' }
            $emptyReply = ($errorText -eq '模型未生成正文')
            if (-not $emptyReply) {
                $errorStatus = [int]$turnResult['errorStatus']
                if ($errorStatus -lt 400) { $errorStatus = 502 }
                $errorBody = [string]$turnResult['errorBody']
                if ([string]::IsNullOrWhiteSpace($errorBody)) { $errorBody = $errorText }
                $errorIsJson = $errorBody.TrimStart().StartsWith('{')
                $logResponse = $errorBody
                if ($errorIsJson) { try { $logResponse = $errorBody | ConvertFrom-Json } catch { } }
                Add-AgentLogRecord -State $State -Request $request -StatusCode $errorStatus -Response $logResponse
                try {
                    if ($wantStream -and [bool]$streamState['sseStarted']) {
                        Write-AgentSseEvent -Context $Context -StreamState $streamState -Data ([ordered]@{ type = 'agent_error'; status = $errorStatus; body = $errorBody })
                        Write-AgentSseRaw -Context $Context -StreamState $streamState -Text "data: [DONE]`n`n"
                        $Context.Response.Close()
                    } elseif ($errorIsJson) {
                        # 上游返回的原始错误 JSON 直接透传（与 llm-agent 页面错误展示一致）
                        Send-AgentHttpBytes -Context $Context -StatusCode $errorStatus -ContentType 'application/json; charset=utf-8' -Bytes ([System.Text.Encoding]::UTF8.GetBytes($errorBody))
                    } else {
                        Send-AgentHttpError -Context $Context -StatusCode $errorStatus -Message $errorText
                    }
                } catch { try { $Context.Response.Close() } catch { } }
                return
            }
        }
        # 成功（或“模型未生成正文”按空正文正常结束）：组装与 llm-agent 一致的 chat.completion 响应，并记录调用日志
        $finalOutput = if ($emptyReply) { '' } else { [string]$turnResult['output'] }
        $usagePrompt = [int]$turnResult['usagePrompt']
        $usageCompletion = [int]$turnResult['usageCompletion']
        $usageTotal = [int]$turnResult['usageTotal']
        if ($usageTotal -le 0) { $usageTotal = $usagePrompt + $usageCompletion }
        $finalReasoning = if ($emptyReply) { '' } else { [string]$turnResult['reasoning'] }
        $message = [ordered]@{ role = 'assistant'; content = $finalOutput }
        if (-not [string]::IsNullOrEmpty($finalReasoning)) { $message['reasoning_content'] = $finalReasoning }
        $responseObject = [ordered]@{
            id = 'chatcmpl-' + [Guid]::NewGuid().ToString('N').Substring(0, 20)
            object = 'chat.completion'
            created = [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
            model = $resultModel
            choices = @([ordered]@{ index = 0; message = $message; finish_reason = 'stop' })
        }
        if ($usageTotal -gt 0) { $responseObject['usage'] = [ordered]@{ prompt_tokens = $usagePrompt; completion_tokens = $usageCompletion; total_tokens = $usageTotal } }
        $responseObject['agent_trace'] = @($trace)
        Add-AgentLogRecord -State $State -Request $request -StatusCode 200 -Response $responseObject
        if (-not $wantStream) {
            Send-AgentHttpJson -Context $Context -StatusCode 200 -Data $responseObject
            return
        }
        $streamState['model'] = $resultModel
        try {
            $streamedText = $streamState['streamedContent'].ToString()
            if (-not [string]::IsNullOrEmpty($finalOutput) -and -not $streamedText.EndsWith($finalOutput, [System.StringComparison]::Ordinal)) {
                # 上游未按 SSE 返回时，补发最终正文（首帧携带 role，与 llm-agent 一致）
                $delta = [ordered]@{}
                if (-not [bool]$streamState['roleSent']) { $delta['role'] = 'assistant'; $streamState['roleSent'] = $true }
                $delta['content'] = $finalOutput
                Write-AgentSseChunk -Context $Context -StreamState $streamState -Delta $delta
            }
            Write-AgentSseChunk -Context $Context -StreamState $streamState -Delta @{} -FinishReason 'stop' -Trace $trace
            if ($usageTotal -gt 0) {
                # 携带 usage 的收尾帧（choices 为空数组，与 llm-agent 一致）
                Write-AgentSseEvent -Context $Context -StreamState $streamState -Data ([ordered]@{
                    id = [string]$streamState['assistantId']
                    object = 'chat.completion.chunk'
                    created = [long]$streamState['created']
                    model = [string]$streamState['model']
                    choices = @()
                    usage = [ordered]@{ prompt_tokens = $usagePrompt; completion_tokens = $usageCompletion; total_tokens = $usageTotal }
                })
            }
            Write-AgentSseRaw -Context $Context -StreamState $streamState -Text "data: [DONE]`n`n"
            $Context.Response.Close()
        } catch { try { $Context.Response.Close() } catch { } }
    }
    # 请求路由：静态页面 + /api/v1/models、/api/v1/models/{id}、/api/v1/chat/completions、/api/v1/ask_user/answer、/api/v1/log/view、/api/v1/log/clear
    function Invoke-AgentServerRequest {
        param($Context, [hashtable]$State, [string]$WebRoot)
        try {
            $request = $Context.Request
            $method = $request.HttpMethod
            $path = $request.Url.AbsolutePath
            if ($method -eq 'GET') {
                if ($path -eq '/' -or $path -eq '/index.html') {
                    Send-AgentStaticFile -Context $Context -FilePath ([System.IO.Path]::Combine($WebRoot, 'index.html')) -ContentType 'text/html; charset=utf-8'
                    return
                }
                if ($path.StartsWith('/vendor/')) {
                    $fileName = $path.Substring('/vendor/'.Length)
                    if ($fileName.Length -gt 0 -and $fileName -notmatch '[\\/]' -and -not $fileName.Contains('..')) {
                        $contentType = 'application/octet-stream'
                        $lowerName = $fileName.ToLowerInvariant()
                        if ($lowerName.EndsWith('.js')) { $contentType = 'application/javascript; charset=utf-8' }
                        elseif ($lowerName.EndsWith('.css')) { $contentType = 'text/css; charset=utf-8' }
                        elseif ($lowerName.EndsWith('.html')) { $contentType = 'text/html; charset=utf-8' }
                        Send-AgentStaticFile -Context $Context -FilePath ([System.IO.Path]::Combine($WebRoot, 'vendor', $fileName)) -ContentType $contentType
                        return
                    }
                    Send-AgentHttpError -Context $Context -StatusCode 404 -Message 'not found'
                    return
                }
                if ($path -eq '/api/index.html' -or $path -eq '/api/') {
                    Send-AgentStaticFile -Context $Context -FilePath ([System.IO.Path]::Combine($WebRoot, 'api-doc.html')) -ContentType 'text/html; charset=utf-8'
                    return
                }
                if ($path -eq '/api/v1' -or $path -eq '/api/v1/' -or $path -eq '/api/v1/models') { Invoke-AgentServerModels -Context $Context -State $State; return }
                if ($path.StartsWith('/api/v1/models/')) {
                    $encodedModelId = $path.Substring('/api/v1/models/'.Length)
                    $modelId = $encodedModelId
                    try { $modelId = [System.Uri]::UnescapeDataString($encodedModelId) } catch { }
                    Invoke-AgentServerModelInfo -Context $Context -State $State -ModelId $modelId
                    return
                }
                if ($path -eq '/api/v1/log/view') {
                    $logRecords = @()
                    if ($null -ne $State['logRecords']) { $logRecords = @($State['logRecords'].ToArray()) }
                    Send-AgentHttpJson -Context $Context -StatusCode 200 -Data $logRecords
                    return
                }
                if ($path -eq '/api/v1/log/clear') {
                    if ($null -ne $State['logRecords']) { $State['logRecords'].Clear() }
                    Send-AgentHttpBytes -Context $Context -StatusCode 200 -ContentType 'text/plain; charset=utf-8' -Bytes ([System.Text.Encoding]::UTF8.GetBytes('clear ok'))
                    return
                }
                Send-AgentHttpError -Context $Context -StatusCode 404 -Message 'not found'
                return
            }
            if ($method -eq 'POST') {
                if ($path -eq '/api/v1/chat/completions') { Invoke-AgentServerChat -Context $Context -State $State; return }
                if ($path -eq '/api/v1/ask_user/answer') { Invoke-AgentServerAskAnswer -Context $Context -State $State; return }
                Send-AgentHttpError -Context $Context -StatusCode 404 -Message 'not found'
                return
            }
            $Context.Response.AddHeader('Allow', 'GET, POST')
            Send-AgentHttpError -Context $Context -StatusCode 405 -Message 'method not allowed'
        } catch {
            try { Send-AgentHttpError -Context $Context -StatusCode 500 -Message $_.Exception.Message } catch { try { $Context.Response.Abort() } catch { } }
        }
    }
    # 从脚本 AST 提取 HTTP 处理所需的函数源码（核心函数 + 服务函数），供每个请求的独立 Runspace 使用
    $script:serverFunctionNames = @(
        'Get-Json-PropertyValue',
        'Get-AgentModelsJsonOptions',
        'Read-AgentHttpBody',
        'Send-AgentHttpBytes',
        'Send-AgentHttpJson',
        'Send-AgentHttpError',
        'Send-AgentStaticFile',
        'Write-AgentSseRaw',
        'Write-AgentSseEvent',
        'Write-AgentSseChunk',
        'Send-AgentServerTurnEvent',
        'Invoke-AgentServerModels',
        'Invoke-AgentServerModelInfo',
        'Add-AgentLogRecord',
        'Send-AgentChatError',
        'Invoke-AgentServerAskAnswer',
        'Invoke-AgentServerChat',
        'Invoke-AgentServerRequest'
    )
    $script:serverSource = $script:agentCoreSource + "`n`n" + (Get-Agent-CoreSource -FunctionNames $script:serverFunctionNames)
    $script:handlerScript = "param(`$Context, `$State, `$WebRoot)`n" + $script:serverSource + "`nInvoke-AgentServerRequest -Context `$Context -State `$State -WebRoot `$WebRoot`n"
    $script:webRoot = [System.IO.Path]::Combine($scriptDirectory, 'web')
    $script:serverState = [hashtable]::Synchronized(@{
        modelsJsonPath = [string]$script:modelsJsonPath
        defaultModel = [string]$script:agentConfig['model']
        workingDirectory = [string]$script:agentConfig['workingDirectory']
        coreSource = [string]$script:agentCoreSource
        asks = [hashtable]::Synchronized(@{})
        sharedJobs = $script:agentSharedJobs
        runtimeRegistry = $script:agentRuntimeRegistry
        requestTracker = $script:agentRequestTracker
        processTracker = $script:agentProcessTracker
        logRecords = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())
    })
} catch {
    Handle-Exception $_
    pause
    exit 1
}

# ———————————————————————————————— 5: 窗体与 WebView2 宿主 ————————————————————————————————

# 查找 WebView2 SDK 运行库目录：优先 gui\lib\webview2；不存在时从 NuGet 下载并缓存到 %LOCALAPPDATA%\MyLLMAgent\WebView2SDK
function Resolve-AgentWebView2LibDir {
    param([string]$ScriptDir)
    $archName = if ([Environment]::Is64BitProcess) { 'x64' } else { 'x86' }
    $hasRuntimeFiles = {
        param([string]$BaseDir)
        return ([System.IO.File]::Exists([System.IO.Path]::Combine($BaseDir, 'Microsoft.Web.WebView2.Core.dll')) -and
            [System.IO.File]::Exists([System.IO.Path]::Combine($BaseDir, 'Microsoft.Web.WebView2.WinForms.dll')) -and
            [System.IO.File]::Exists([System.IO.Path]::Combine($BaseDir, $archName, 'WebView2Loader.dll')))
    }
    $localDir = [System.IO.Path]::Combine($ScriptDir, 'lib', 'webview2')
    if (& $hasRuntimeFiles $localDir) { return $localDir }
    $sdkVersion = '1.0.2903.40'
    $cacheDir = [System.IO.Path]::Combine([Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData), 'MyLLMAgent', 'WebView2SDK', $sdkVersion)
    if (& $hasRuntimeFiles $cacheDir) { return $cacheDir }
    [void][System.IO.Directory]::CreateDirectory($cacheDir)
    $packageUrl = "https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/$sdkVersion/microsoft.web.webview2.$sdkVersion.nupkg"
    $zipPath = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), 'MyLLMAgent.WebView2.' + [Guid]::NewGuid().ToString('N') + '.zip')
    $extractDir = $zipPath + '.extract'
    try {
        Invoke-WebRequest -Uri $packageUrl -OutFile $zipPath -UseBasicParsing -TimeoutSec 120
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $extractDir)
        Copy-Item (Join-Path $extractDir 'lib\net462\Microsoft.Web.WebView2.Core.dll') $cacheDir -Force
        Copy-Item (Join-Path $extractDir 'lib\net462\Microsoft.Web.WebView2.WinForms.dll') $cacheDir -Force
        foreach ($loaderArch in @('x64', 'x86')) {
            $loaderTarget = Join-Path $cacheDir $loaderArch
            [void][System.IO.Directory]::CreateDirectory($loaderTarget)
            Copy-Item (Join-Path $extractDir "runtimes\win-$loaderArch\native\WebView2Loader.dll") $loaderTarget -Force
        }
    } finally {
        try { if ([System.IO.File]::Exists($zipPath)) { [System.IO.File]::Delete($zipPath) } } catch { }
        try { if ([System.IO.Directory]::Exists($extractDir)) { [System.IO.Directory]::Delete($extractDir, $true) } } catch { }
    }
    if (-not (& $hasRuntimeFiles $cacheDir)) { throw "下载 WebView2 SDK 失败，请手动将 Microsoft.Web.WebView2 SDK 文件放到: $localDir" }
    return $cacheDir
}

try {
    $webIndexPath = [System.IO.Path]::Combine($script:webRoot, 'index.html')
    if (-not [System.IO.File]::Exists($webIndexPath)) { throw "缺少界面文件: $webIndexPath" }
    $webView2LibDir = Resolve-AgentWebView2LibDir -ScriptDir $scriptDirectory
    $coreDllPath = [System.IO.Path]::Combine($webView2LibDir, 'Microsoft.Web.WebView2.Core.dll')
    $winFormsDllPath = [System.IO.Path]::Combine($webView2LibDir, 'Microsoft.Web.WebView2.WinForms.dll')
    $webView2Arch = if ([Environment]::Is64BitProcess) { 'x64' } else { 'x86' }
    $webView2LoaderDir = [System.IO.Path]::Combine($webView2LibDir, $webView2Arch)
    $env:PATH = $webView2LoaderDir + ';' + $env:PATH
    Add-Type -Path $coreDllPath
    Add-Type -Path $winFormsDllPath
    $mainFont = [System.Drawing.Font]::new('Microsoft YaHei UI', 10)
    $mainForm = [System.Windows.Forms.Form]::new()
    $mainForm.Text = 'MyLLMAgent'
    $mainForm.Size = [System.Drawing.Size]::new(1180, 860)
    $mainForm.MinimumSize = [System.Drawing.Size]::new(900, 620)
    $mainForm.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $mainForm.Font = $mainFont
    $mainForm.BackColor = [System.Drawing.Color]::FromArgb(250, 250, 250)
    $webView = [Microsoft.Web.WebView2.WinForms.WebView2]::new()
    $webView.Dock = [System.Windows.Forms.DockStyle]::Fill
    $mainForm.Controls.Add($webView)
    # 启动本地 HTTP 服务（随机空闲端口，仅监听 127.0.0.1）
    $script:serverListener = $null
    $script:serverPort = 0
    for ($attempt = 0; $attempt -lt 5; $attempt++) {
        try {
            $probeListener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
            $probeListener.Start()
            $candidatePort = [int]$probeListener.LocalEndpoint.Port
            $probeListener.Stop()
            $candidateListener = [System.Net.HttpListener]::new()
            $candidateListener.Prefixes.Add("http://127.0.0.1:$candidatePort/")
            $candidateListener.Start()
            $script:serverListener = $candidateListener
            $script:serverPort = $candidatePort
            break
        } catch {
            try { if ($null -ne $candidateListener) { $candidateListener.Close() } } catch { }
            if ($attempt -eq 4) { throw }
        }
    }
    $script:serverBaseUrl = "http://127.0.0.1:$($script:serverPort)/"
    # 后台 Runspace 接受 HTTP 请求，每个请求交给独立 PowerShell 实例并发处理（避免 SSE 长连接阻塞其他请求）
    $acceptLoopScript = @'
param($Listener, $HandlerScript, $SharedState, $WebRoot)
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
        [void]$requestPowerShell.AddScript($HandlerScript)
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
    [void]$script:serverPowerShell.AddArgument($script:handlerScript)
    [void]$script:serverPowerShell.AddArgument($script:serverState)
    [void]$script:serverPowerShell.AddArgument($script:webRoot)
    $script:serverAsync = $script:serverPowerShell.BeginInvoke()
    # WebView2 初始化（异步任务用 WinForms Timer 轮询，避免在 UI 线程阻塞等待死锁）
    $webViewUserData = [System.IO.Path]::Combine([System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::LocalApplicationData), 'MyLLMAgent', 'WebView2')
    if (-not [System.IO.Directory]::Exists($webViewUserData)) { [void][System.IO.Directory]::CreateDirectory($webViewUserData) }
    $script:wvState = @{ step = 'env'; envTask = $null; ensureTask = $null; error = '' }
    $script:wvTimer = [System.Windows.Forms.Timer]::new()
    $script:wvTimer.Interval = 50
    $script:wvTimer.Add_Tick({
        if ($script:wvState['error']) { return }
        try {
            if ($script:wvState['step'] -eq 'env') {
                $script:wvState['envTask'] = [Microsoft.Web.WebView2.Core.CoreWebView2Environment]::CreateAsync($null, $webViewUserData, $null)
                $script:wvState['step'] = 'wait-env'
                return
            }
            if ($script:wvState['step'] -eq 'wait-env') {
                if (-not $script:wvState['envTask'].IsCompleted) { return }
                if ($script:wvState['envTask'].IsFaulted -or $script:wvState['envTask'].IsCanceled) { throw ('WebView2 环境初始化失败: ' + $script:wvState['envTask'].Exception.GetBaseException().Message) }
                $envObject = $script:wvState['envTask'].GetAwaiter().GetResult()
                $script:wvState['ensureTask'] = $webView.EnsureCoreWebView2Async($envObject)
                $script:wvState['step'] = 'wait-core'
                return
            }
            if ($script:wvState['step'] -eq 'wait-core') {
                if (-not $script:wvState['ensureTask'].IsCompleted) { return }
                if ($script:wvState['ensureTask'].IsFaulted -or $script:wvState['ensureTask'].IsCanceled) { throw ('WebView2 控件初始化失败: ' + $script:wvState['ensureTask'].Exception.GetBaseException().Message) }
                $null = $script:wvState['ensureTask'].GetAwaiter().GetResult()
                $coreWebView = $webView.CoreWebView2
                $script:wvTimer.Stop()
                try { $coreWebView.Settings.AreDevToolsEnabled = $false } catch { }
                try { $coreWebView.Settings.IsStatusBarEnabled = $false } catch { }
                $coreWebView.Add_NewWindowRequested({
                    param($EventSender, $EventArgs)
                    $EventArgs.Handled = $true
                    try { Start-Process $EventArgs.Uri } catch { }
                })
                $coreWebView.Add_NavigationStarting({
                    param($EventSender, $EventArgs)
                    if ($EventArgs.Uri -eq 'about:blank') { return }
                    if (-not $EventArgs.Uri.StartsWith($script:serverBaseUrl)) {
                        $EventArgs.Cancel = $true
                        try { Start-Process $EventArgs.Uri } catch { }
                    }
                })
                $webView.Source = [Uri]$script:serverBaseUrl
                $script:wvState['step'] = 'done'
                return
            }
        } catch {
            $script:wvState['error'] = $_.Exception.Message
            try { $script:wvTimer.Stop() } catch { }
            try { [System.Windows.Forms.MessageBox]::Show($mainForm, ('WebView2 初始化失败: ' + $_.Exception.Message), 'MyLLMAgent', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null } catch { }
            try { $mainForm.Close() } catch { }
        }
    })
    $mainForm.Add_Shown({
        param($EventSender, $EventArgs)
        try { $script:wvTimer.Start() } catch { }
    })
    $mainForm.Add_FormClosing({
        param($EventSender, $FormClosingEventArgs)
        try { if ($null -ne $script:wvTimer) { $script:wvTimer.Stop() } } catch { }
    })
} catch {
    Handle-Exception $_
    pause
    exit 1
}

# ———————————————————————————————— 6: 程序启动与清理 ————————————————————————————————

try {
    [System.Windows.Forms.Application]::Run($mainForm)
    # 结束后清理资源
    try { if ($null -ne $script:wvTimer) { $script:wvTimer.Stop(); $script:wvTimer.Dispose() } } catch { }
    try { if ($null -ne $script:serverListener) { $script:serverListener.Stop(); $script:serverListener.Close() } } catch { }
    try { if ($null -ne $script:serverPowerShell -and $null -ne $script:serverAsync) { [void]$script:serverPowerShell.BeginStop($null, $null) } } catch { }
    try { if ($null -ne $script:serverPowerShell) { $script:serverPowerShell.Dispose() } } catch { }
    try { if ($null -ne $script:serverRunspace) { $script:serverRunspace.Close(); $script:serverRunspace.Dispose() } } catch { }
    try { if ($null -ne $mainForm) { $mainForm.Dispose() } } catch { }
} catch {
    Handle-Exception $_
    pause
    exit 1
}
