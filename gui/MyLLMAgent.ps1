# MyLLMAgent 本地 Agent
#
# 开源地址: https://github.com/MoonLord-LM/MyBatch
#
# 功能：
#     基于 OpenAI 兼容接口（默认 LM Studio: http://127.0.0.1:1234/v1）的简单本地 LLM Agent
#     只提供 4 个基础工具：read_file、write_file、run_file、sub_agent
#     支持文件读取与局部校验替换、本地程序执行、同步/异步子 Agent 任务
#     WinForms 界面支持类浏览器多页签、多对话并行执行、消息队列（插队/编辑/放弃）
#     默认自动识别 .codebuddy\models.json 中的模型（使用对应接口地址和 Key）；也可手动配置 v1 接口、获取/选择/输入模型并保存
#
# 配置文件：
#     MyLLMAgent.config.json（脚本同目录，可选，可在界面“设置”中保存）
#     环境变量：MYLLM_AGENT_BASE_URL / MYLLM_AGENT_API_KEY / MYLLM_AGENT_MODEL / MYLLM_AGENT_WORKING_DIRECTORY
#     同时兼容：OPENAI_BASE_URL / OPENAI_API_KEY / OPENAI_MODEL
#     命令行参数优先级最高：-BaseUrl / -ApiKey / -Model / -WorkingDirectory
#     配置字段：modelSource（auto=自动识别 .codebuddy/models.json，manual=手动配置接口）
#               baseUrl（以 /v1 结尾的地址）/ apiKey / model / workingDirectory
#               requestTimeoutSeconds=300 / runTimeoutSeconds=600
#               maxToolRounds=20 / maxHistoryTurns=8 / maxToolOutputChars=8000 / maxFileReadChars=50000
#               maxSubAgentDepth=2 / maxSubAgents=8
#
# 运行方式：
#     powershell -NoProfile -ExecutionPolicy Bypass -File "MyLLMAgent.ps1"
#
# 代码结构：
#     1: 通用基础设置
#     2: 程序全局设置
#     3: 功能实现
#     4: 窗体界面绘制
#     5: 程序启动

param(
    [string]$BaseUrl = '',
    [string]$ApiKey = '',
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

# 对指定的控件启用双缓冲，减少界面闪烁
function Enable-Double-Buffered {
    param([Parameter(Mandatory=$true)][System.Windows.Forms.Control]$Control)

    $flags = [System.Reflection.BindingFlags]::NonPublic -bor [System.Reflection.BindingFlags]::Instance
    $doubleBufferedProperty = [System.Windows.Forms.Control].GetProperty('DoubleBuffered', $flags)
    $doubleBufferedProperty.SetValue($Control, $true)
    return $doubleBufferedProperty.GetValue($Control)
}

# 规范化 OpenAI 兼容接口的基础地址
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
        [StructLayout(LayoutKind.Sequential)]
        public struct POINT { public int X; public int Y; }
        [StructLayout(LayoutKind.Sequential)]
        public struct SCROLLINFO {
            public uint cbSize;
            public uint fMask;
            public int nMin;
            public int nMax;
            public uint nPage;
            public int nPos;
            public int nTrackPos;
        }
        [DllImport("user32.dll")]
        public static extern bool SetProcessDPIAware();
        [DllImport("user32.dll")]
        public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
        [DllImport("user32.dll")]
        public static extern bool GetScrollInfo(IntPtr hWnd, int nBar, ref SCROLLINFO lpsi);
        [DllImport("user32.dll", EntryPoint = "SendMessageW")]
        public static extern IntPtr SendMessage(IntPtr hWnd, int Msg, IntPtr wParam, ref POINT lParam);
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
} catch {
    Handle-Exception $_
    pause
    exit 1
}



# ———————————————————————————————— 2: 程序全局设置 ————————————————————————————————

try {
    # 配置文件路径
    $script:configFilePath = [System.IO.Path]::Combine($scriptDirectory, 'MyLLMAgent.config.json')

    # CodeBuddy 模型列表文件路径（默认自动识别，可由环境变量或命令行参数覆盖）
    $userProfileDir = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::UserProfile)
    if ([string]::IsNullOrWhiteSpace($userProfileDir)) { $userProfileDir = [string]$env:USERPROFILE }
    $script:modelsJsonPath = [System.IO.Path]::Combine($userProfileDir, '.codebuddy', 'models.json')
    $envModelsJson = [System.Environment]::GetEnvironmentVariable('MYLLM_AGENT_MODELS_JSON')
    if (-not [string]::IsNullOrWhiteSpace($envModelsJson)) { $script:modelsJsonPath = $envModelsJson.Trim() }
    if (-not [string]::IsNullOrWhiteSpace($ModelsJson)) { $script:modelsJsonPath = $ModelsJson.Trim() }

    # 默认配置
    $script:defaultConfig = @{
        modelSource = 'auto'
        baseUrl = 'http://127.0.0.1:1234/v1'
        apiKey = ''
        model = ''
        workingDirectory = $scriptDirectory
        requestTimeoutSeconds = 300
        maxToolRounds = 20
        maxHistoryTurns = 8
        maxToolOutputChars = 8000
        maxFileReadChars = 50000
        runTimeoutSeconds = 600
        maxSubAgentDepth = 2
        maxSubAgents = 8
    }
    $script:agentConfig = @{}
    foreach ($configKey in $script:defaultConfig.Keys) {
        $script:agentConfig[$configKey] = $script:defaultConfig[$configKey]
    }
    $script:configLoadError = ''

    # 读取本地配置文件（可选）
    if ([System.IO.File]::Exists($script:configFilePath)) {
        try {
            $configText = [System.IO.File]::ReadAllText($script:configFilePath, $workingEncoding)
            if (-not [string]::IsNullOrWhiteSpace($configText)) {
                $configObject = $configText | ConvertFrom-Json
                if ($null -ne $configObject) {
                    $configHasModelSource = $false
                    foreach ($configProperty in $configObject.PSObject.Properties) {
                        $configKey = [string]$configProperty.Name
                        if ($configKey -eq 'modelSource' -and -not [string]::IsNullOrWhiteSpace([string]$configProperty.Value)) {
                            $configHasModelSource = $true
                        }
                        if (-not $script:agentConfig.ContainsKey($configKey)) { continue }
                        if ($null -eq $configProperty.Value) { continue }
                        $defaultValue = $script:agentConfig[$configKey]
                        if ($defaultValue -is [int]) {
                            $parsedInt = 0
                            if ([int]::TryParse([string]$configProperty.Value, [ref]$parsedInt)) {
                                $script:agentConfig[$configKey] = $parsedInt
                            }
                        } elseif ($defaultValue -is [double]) {
                            $parsedDouble = 0.0
                            if ([double]::TryParse([string]$configProperty.Value, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsedDouble)) {
                                $script:agentConfig[$configKey] = $parsedDouble
                            }
                        } else {
                            $script:agentConfig[$configKey] = [string]$configProperty.Value
                        }
                    }
                    # 兼容旧配置文件（没有 modelSource 字段）：存在自定义接口信息时按手动配置处理
                    if (-not $configHasModelSource) {
                        $hasLegacyManual = (([string]$script:agentConfig['baseUrl'] -ne [string]$script:defaultConfig['baseUrl']) -or
                            (-not [string]::IsNullOrWhiteSpace([string]$script:agentConfig['apiKey'])) -or
                            (-not [string]::IsNullOrWhiteSpace([string]$script:agentConfig['model'])))
                        if ($hasLegacyManual) { $script:agentConfig['modelSource'] = 'manual' }
                    }
                }
            }
        } catch {
            $script:configLoadError = $_.Exception.Message
        }
    }

    # 环境变量覆盖配置文件（接口相关覆盖会切换到手动配置模式）
    $manualOverrideRequested = $false
    $envConfigMap = [ordered]@{
        baseUrl = @('MYLLM_AGENT_BASE_URL', 'OPENAI_BASE_URL')
        apiKey = @('MYLLM_AGENT_API_KEY', 'OPENAI_API_KEY')
        model = @('MYLLM_AGENT_MODEL', 'OPENAI_MODEL')
        workingDirectory = @('MYLLM_AGENT_WORKING_DIRECTORY')
    }
    foreach ($configKey in $envConfigMap.Keys) {
        foreach ($envName in $envConfigMap[$configKey]) {
            $envValue = [System.Environment]::GetEnvironmentVariable($envName)
            if (-not [string]::IsNullOrWhiteSpace($envValue)) {
                $script:agentConfig[$configKey] = $envValue.Trim()
                if (@('baseUrl', 'apiKey', 'model') -contains $configKey) { $manualOverrideRequested = $true }
                break
            }
        }
    }

    # 命令行参数覆盖环境变量
    if (-not [string]::IsNullOrWhiteSpace($BaseUrl)) { $script:agentConfig['baseUrl'] = $BaseUrl.Trim(); $manualOverrideRequested = $true }
    if (-not [string]::IsNullOrWhiteSpace($ApiKey)) { $script:agentConfig['apiKey'] = $ApiKey.Trim(); $manualOverrideRequested = $true }
    if (-not [string]::IsNullOrWhiteSpace($Model)) { $script:agentConfig['model'] = $Model.Trim(); $manualOverrideRequested = $true }
    if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) { $script:agentConfig['workingDirectory'] = $WorkingDirectory.Trim() }

    $modelSourceText = ([string]$script:agentConfig['modelSource']).Trim().ToLowerInvariant()
    if ($modelSourceText -ne 'manual') { $modelSourceText = 'auto' }
    if ($manualOverrideRequested) { $modelSourceText = 'manual' }
    $script:agentConfig['modelSource'] = $modelSourceText

    # 规范化基础配置
    $script:agentConfig['baseUrl'] = ConvertTo-NormalizedBaseUrl -BaseUrl ([string]$script:agentConfig['baseUrl'])
    $workingDirText = [System.Environment]::ExpandEnvironmentVariables([string]$script:agentConfig['workingDirectory'])
    if ([string]::IsNullOrWhiteSpace($workingDirText)) { $workingDirText = $scriptDirectory }
    if (-not [System.IO.Path]::IsPathRooted($workingDirText)) {
        $workingDirText = [System.IO.Path]::Combine($scriptDirectory, $workingDirText)
    }
    try { $workingDirText = [System.IO.Path]::GetFullPath($workingDirText) } catch { }
    if (-not [System.IO.Directory]::Exists($workingDirText)) { $workingDirText = $scriptDirectory }
    $script:agentConfig['workingDirectory'] = $workingDirText

    if ([int]$script:agentConfig['requestTimeoutSeconds'] -lt 5) { $script:agentConfig['requestTimeoutSeconds'] = 5 }
    if ([int]$script:agentConfig['maxToolRounds'] -lt 1) { $script:agentConfig['maxToolRounds'] = 1 }
    if ([int]$script:agentConfig['maxToolRounds'] -gt 100) { $script:agentConfig['maxToolRounds'] = 100 }
    if ([int]$script:agentConfig['maxHistoryTurns'] -lt 1) { $script:agentConfig['maxHistoryTurns'] = 1 }
    if ([int]$script:agentConfig['maxHistoryTurns'] -gt 100) { $script:agentConfig['maxHistoryTurns'] = 100 }
    if ([int]$script:agentConfig['maxToolOutputChars'] -lt 1000) { $script:agentConfig['maxToolOutputChars'] = 1000 }
    if ([int]$script:agentConfig['maxToolOutputChars'] -gt 100000) { $script:agentConfig['maxToolOutputChars'] = 100000 }
    if ([int]$script:agentConfig['maxFileReadChars'] -lt [int]$script:agentConfig['maxToolOutputChars']) { $script:agentConfig['maxFileReadChars'] = [int]$script:agentConfig['maxToolOutputChars'] }
    if ([int]$script:agentConfig['maxFileReadChars'] -gt 500000) { $script:agentConfig['maxFileReadChars'] = 500000 }
    if ([int]$script:agentConfig['runTimeoutSeconds'] -lt 1) { $script:agentConfig['runTimeoutSeconds'] = 1 }
    if ([int]$script:agentConfig['runTimeoutSeconds'] -gt 3600) { $script:agentConfig['runTimeoutSeconds'] = 3600 }
    if ([int]$script:agentConfig['maxSubAgentDepth'] -lt 1) { $script:agentConfig['maxSubAgentDepth'] = 1 }
    if ([int]$script:agentConfig['maxSubAgentDepth'] -gt 5) { $script:agentConfig['maxSubAgentDepth'] = 5 }
    if ([int]$script:agentConfig['maxSubAgents'] -lt 1) { $script:agentConfig['maxSubAgents'] = 1 }
    if ([int]$script:agentConfig['maxSubAgents'] -gt 16) { $script:agentConfig['maxSubAgents'] = 16 }
} catch {
    Handle-Exception $_
    pause
    exit 1
}



# ———————————————————————————————— 3: 功能实现 ————————————————————————————————

try {
    # 把相对路径解析为绝对路径，支持去掉外层双引号和展开环境变量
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

    # 解析可执行文件或脚本路径，找不到时尝试在 PATH 中搜索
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

    # 解析整数参数，失败时返回 ok=false 和错误信息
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

    # 文本截断预览
    function Get-AgentPreviewText {
        param([string]$Text, [int]$MaxLength = 600)

        if ($null -eq $Text) { return '' }
        if ($MaxLength -lt 1) { $MaxLength = 1 }
        if ($Text.Length -le $MaxLength) { return $Text }
        return $Text.Substring(0, $MaxLength) + "`n...[已截断]"
    }

    # 检测文件编码和是否为二进制文件，只读取文件开头 64KB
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

    # 把文本拆成逻辑行，行数与 StreamReader.ReadLine 一致，同时保留换行符风格
    function Split-AgentTextLines {
        param([string]$Text)

        if ($null -eq $Text) { $Text = '' }
        $newline = "`r`n"
        if ($Text.Contains("`r`n")) { $newline = "`r`n" }
        elseif ($Text.Contains("`n")) { $newline = "`n" }
        elseif ($Text.Contains("`r")) { $newline = "`r" }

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

    # 工具 1：read_file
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

        $maxChars = [int]$Config['maxToolOutputChars']
        if ($maxChars -lt 1) { $maxChars = 8000 }
        $rawMaxChars = $Arguments['max_chars']
        if ($null -ne $rawMaxChars -and -not ($rawMaxChars -is [string] -and $rawMaxChars.Trim().Length -eq 0)) {
            $maxResult = ConvertTo-AgentIntValue -Value $rawMaxChars -Name 'max_chars' -DefaultValue $maxChars
            if (-not $maxResult['ok']) {
                return [ordered]@{ ok = $false; path = $resolvedPath; error = [string]$maxResult['error'] }
            }
            $maxChars = [int]$maxResult['value']
        }
        $maxAllowedChars = [int]$Config['maxFileReadChars']
        if ($maxAllowedChars -lt 1) { $maxAllowedChars = 50000 }
        if ($maxChars -gt $maxAllowedChars) { $maxChars = $maxAllowedChars }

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
        $returnedChars = 0
        $truncated = $false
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
                if ($truncated) { continue }

                $prefixText = if ($returnedLines -gt 0) { "`n" } else { '' }
                $pieceText = $prefixText + $lineText
                $remainingChars = $maxChars - $returnedChars
                if ($pieceText.Length -le $remainingChars) {
                    [void]$contentBuilder.Append($pieceText)
                    $returnedChars += $pieceText.Length
                    $returnedLines++
                } else {
                    if ($remainingChars -gt 0) {
                        [void]$contentBuilder.Append($pieceText.Substring(0, $remainingChars))
                        $returnedChars += $remainingChars
                        $returnedLines++
                    }
                    $truncated = $true
                }
            }
        } finally {
            $reader.Dispose()
            $fileStream.Dispose()
        }

        $actualEndLine = 0
        if ($returnedLines -gt 0) { $actualEndLine = $startLine + $returnedLines - 1 }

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
            returned_chars = $returnedChars
            truncated = $truncated
            content = $contentBuilder.ToString()
        }
    }

    # 工具 2：write_file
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

    # 进程输出解码：优先严格 UTF-8，失败后回退系统 ANSI 编码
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

    # 终止进程及其子进程树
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

    # 工具 3：run_file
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
        $stdoutStream = [System.IO.MemoryStream]::new()
        $stderrStream = [System.IO.MemoryStream]::new()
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
                $trackedProcessKey = [string]$script:agentActiveTurnId
                try { $script:agentProcessTracker[$trackedProcessKey] = $process } catch { }
            }
            try { $process.StandardInput.Close() } catch { }
            $stdoutTask = $process.StandardOutput.BaseStream.CopyToAsync($stdoutStream)
            $stderrTask = $process.StandardError.BaseStream.CopyToAsync($stderrStream)

            $timeoutSeconds = [int]$Config['runTimeoutSeconds']
            if ($timeoutSeconds -lt 1) { $timeoutSeconds = 600 }
            $timeoutMs = $timeoutSeconds * 1000
            $timedOut = $false
            if (-not $process.WaitForExit($timeoutMs)) {
                $timedOut = $true
                Stop-AgentProcessTree -Process $process
                [void]$process.WaitForExit(5000)
            }
            [void]$stdoutTask.Wait(5000)
            [void]$stderrTask.Wait(5000)
            try { [void]$process.WaitForExit() } catch { }
            $exitCode = $null
            try { $exitCode = $process.ExitCode } catch { }
            $stopwatch.Stop()

            $stdoutText = ConvertFrom-AgentProcessBytes -Bytes $stdoutStream.ToArray()
            $stderrText = ConvertFrom-AgentProcessBytes -Bytes $stderrStream.ToArray()
            $maxOutputChars = [int]$Config['maxToolOutputChars']
            if ($maxOutputChars -lt 1) { $maxOutputChars = 8000 }
            $stdoutTruncated = $false
            $stderrTruncated = $false
            if ($stdoutText.Length -gt $maxOutputChars) {
                $stdoutText = $stdoutText.Substring(0, $maxOutputChars) + "`n...[stdout 已截断]"
                $stdoutTruncated = $true
            }
            if ($stderrText.Length -gt $maxOutputChars) {
                $stderrText = $stderrText.Substring(0, $maxOutputChars) + "`n...[stderr 已截断]"
                $stderrTruncated = $true
            }

            $isOk = ($exitCode -eq 0 -and -not $timedOut)
            $result = [ordered]@{
                ok = $isOk
                path = $resolvedPath
                arguments = $argumentText
                exit_code = $exitCode
                timed_out = $timedOut
                stdout = $stdoutText
                stderr = $stderrText
                stdout_truncated = $stdoutTruncated
                stderr_truncated = $stderrTruncated
                duration_ms = [int64]$stopwatch.ElapsedMilliseconds
                working_directory = $workDir
            }
            if ($timedOut) {
                $result['error'] = "执行超时（$timeoutSeconds 秒），进程已终止"
            }
            return $result
        } finally {
            if (-not [string]::IsNullOrEmpty($trackedProcessKey) -and $null -ne $script:agentProcessTracker) {
                try {
                    if ([object]::ReferenceEquals($script:agentProcessTracker[$trackedProcessKey], $process)) {
                        $script:agentProcessTracker.Remove($trackedProcessKey)
                    }
                } catch { }
            }
            if ($null -ne $process) { try { $process.Dispose() } catch { } }
            try { $stdoutStream.Dispose() } catch { }
            try { $stderrStream.Dispose() } catch { }
        }
    }
    # 统一的 HTTP 请求，支持 OpenAI 兼容接口和错误信息提取
    function Invoke-AgentWebRequest {
        param([string]$Method, [string]$Url, [string]$ApiKey, [string]$BodyText, [int]$TimeoutSeconds)

        $webResult = @{
            ok = $false
            statusCode = 0
            content = ''
            error = ''
        }
        $response = $null
        $request = $null
        $trackedTurnId = ''
        try {
            try {
                [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
            } catch { }

            if ($TimeoutSeconds -lt 1) { $TimeoutSeconds = 300 }
            if ($TimeoutSeconds -gt 3600) { $TimeoutSeconds = 3600 }
            $timeoutMs = $TimeoutSeconds * 1000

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
            # 主对话线程的请求登记到共享表，便于用户点击“停止”时立即中止
            if ($script:agentActiveTurnId -and $null -ne $script:agentRequestTracker) {
                $trackedTurnId = [string]$script:agentActiveTurnId
                try { $script:agentRequestTracker[$trackedTurnId] = $request } catch { }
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
                if ($webException.Status -eq [System.Net.WebExceptionStatus]::Timeout) {
                    $webResult['error'] = "请求超时（$TimeoutSeconds 秒）"
                } else {
                    $webResult['error'] = '网络请求失败: ' + $webException.Message
                }
            }
        } catch {
            $webResult['error'] = '网络请求失败: ' + $_.Exception.Message
        } finally {
            if ($null -ne $response) { try { $response.Dispose() } catch { } }
            if (-not [string]::IsNullOrEmpty($trackedTurnId) -and $null -ne $script:agentRequestTracker) {
                try {
                    $trackedRequest = $script:agentRequestTracker[$trackedTurnId]
                    if ([object]::ReferenceEquals($trackedRequest, $request)) {
                        $script:agentRequestTracker.Remove($trackedTurnId)
                    }
                } catch { }
            }
        }
        return $webResult
    }

    # 获取模型列表（OpenAI 兼容的 /models 接口）
    function Get-AgentModelList {
        param([string]$BaseUrl, [string]$ApiKey, [int]$TimeoutSeconds = 15)

        $baseUrlText = ConvertTo-NormalizedBaseUrl -BaseUrl $BaseUrl
        $modelsUrl = $baseUrlText + '/models'
        $modelsResult = Invoke-AgentWebRequest -Method 'GET' -Url $modelsUrl -ApiKey $ApiKey -BodyText $null -TimeoutSeconds $TimeoutSeconds
        if (-not $modelsResult['ok']) {
            return @{ ok = $false; models = @(); error = "获取模型列表失败（$modelsUrl）: $($modelsResult['error'])" }
        }
        try {
            $modelsJson = $modelsResult['content'] | ConvertFrom-Json
            $modelIds = @()
            foreach ($modelItem in @($modelsJson.data)) {
                if ($null -ne $modelItem -and -not [string]::IsNullOrWhiteSpace([string]$modelItem.id)) {
                    $modelIds += [string]$modelItem.id
                }
            }
            return @{ ok = $true; models = @($modelIds); error = '' }
        } catch {
            return @{ ok = $false; models = @(); error = ('解析模型列表失败: ' + $_.Exception.Message) }
        }
    }

    # 解析模型名称，配置为空时读取 /models 的第一个模型
    function Resolve-AgentModelName {
        param([hashtable]$Config)

        $modelName = [string]$Config['model']
        if (-not [string]::IsNullOrWhiteSpace($modelName)) {
            return @{ ok = $true; model = $modelName.Trim(); error = '' }
        }
        $listResult = Get-AgentModelList -BaseUrl ([string]$Config['baseUrl']) -ApiKey ([string]$Config['apiKey']) -TimeoutSeconds 15
        if (-not $listResult['ok']) {
            return @{ ok = $false; model = ''; error = [string]$listResult['error'] }
        }
        $modelIds = @($listResult['models'])
        if ($modelIds.Count -eq 0) {
            return @{ ok = $false; model = ''; error = '模型服务返回的模型列表为空，请在主界面右上角选择模型或刷新模型列表' }
        }
        return @{ ok = $true; model = [string]$modelIds[0]; error = '' }
    }

    # 4 个基础工具的定义（OpenAI function calling 格式）
    function Get-AgentToolDefinitions {
        param([hashtable]$Config = $null)

        $defaultReadChars = 8000
        $maxReadChars = 50000
        if ($null -ne $Config) {
            if ([int]$Config['maxToolOutputChars'] -gt 0) { $defaultReadChars = [int]$Config['maxToolOutputChars'] }
            if ([int]$Config['maxFileReadChars'] -gt 0) { $maxReadChars = [int]$Config['maxFileReadChars'] }
        }
        $maxCharsDescription = "返回内容的最大字符数，默认 $defaultReadChars，最大 $maxReadChars"
        return @(
            [ordered]@{
                type = 'function'
                function = [ordered]@{
                    name = 'read_file'
                    description = '读取文件的基础信息和内容；支持按行范围（行号从 1 开始）和最大字符数截断。返回修改时间、总行数、文件大小、编码和内容等。'
                    parameters = [ordered]@{
                        type = 'object'
                        properties = [ordered]@{
                            path = [ordered]@{ type = 'string'; description = '文件路径（绝对路径或相对工作目录）' }
                            start_line = [ordered]@{ type = 'integer'; description = '起始行号（从 1 开始），默认 1' }
                            end_line = [ordered]@{ type = 'integer'; description = '结束行号（包含），默认读到文件末尾' }
                            max_chars = [ordered]@{ type = 'integer'; description = $maxCharsDescription }
                        }
                        required = @('path')
                    }
                }
            },
            [ordered]@{
                type = 'function'
                function = [ordered]@{
                    name = 'write_file'
                    description = '写入文本文件。省略 start_line 时覆盖整个文件（文件不存在则创建；若同时传 original_content，则先校验当前完整内容一致才写入）。提供 start_line 时从该行局部替换：original_content 非空时先按行校验原文完全匹配，不匹配则文件不修改；original_content 为空或省略时，在该行前插入 content（start_line 可为总行数+1 表示末尾追加）。返回是否修改成功及修改后的文件基础信息。'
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
                    description = '执行本地可执行文件或脚本（仅支持 .exe、.bat、.cmd、.py），可选传入参数字符串。返回退出码、stdout、stderr、耗时和是否超时等信息。'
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
                    description = '启动一个或多个子 Agent 任务，每个任务运行一个独立的子 Agent 来完成子任务。必须提供 tasks（任务指令内容，字符串或字符串列表）或 task_files（任务指令文件路径，字符串或字符串列表）至少一个。wait=true 时同步等待并返回全部结果和输出；wait=false 时异步执行，立即返回任务 ID，完成后以“子 Agent 完成通知”消息返回给调用方（仅主 Agent 支持异步）。'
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
                            wait = [ordered]@{ type = 'boolean'; description = '是否同步等待所有子 Agent 完成，默认 true；false 表示异步并在完成后通知' }
                        }
                        required = @()
                    }
                }
            }
        )
    }

    # 精简的初始系统提示词，包含 LOCAL.md 中的本地基础工具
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
            '1. 只使用提供的 4 个工具：read_file、write_file、run_file、sub_agent。',
            '2. 路径可用相对路径（基于工作目录）或绝对路径。修改已有文件前先用 read_file 读取目标片段；局部替换时把原文原样传给 original_content，校验失败时重新读取后再试。',
            '3. 工具返回可能因长度被截断；大文件或长输出请分段读取。不要重复读取无关内容。',
            '4. 优先使用下方本地工具，不要重复安装。除非用户明确要求，不要执行关机、重启、删除系统文件等危险操作。',
            '5. 最终回答使用用户的语言，简洁说明完成的操作、结果和关键文件/命令。',
            '',
            '本地基础工具（完整路径，可直接作为 run_file 的 path；支持 .exe/.bat/.cmd/.py）：',
            '- 媒体：FFmpeg=C:\AGI\CLI\ffmpeg.exe；MediaInfo=C:\AGI\CLI\MediaInfo.exe；Everything CLI=C:\AGI\CLI\es.exe',
            '- 文件/Git：7-Zip=C:\Program Files\7-Zip\7z.exe；Git=C:\Program Files\Git\bin\git.exe；Git Bash=C:\Program Files\Git\bin\bash.exe；SSH=C:\Program Files\Git\usr\bin\ssh.exe',
            '- 开发：Python=C:\Program Files\Python310\python.exe；pip=C:\Program Files\Python310\Scripts\pip.exe；JDK8=C:\Program Files\Eclipse Adoptium\jdk-8.0.412.8-hotspot\bin\java.exe；JDK17=C:\Program Files\Eclipse Adoptium\jdk-17.0.11.9-hotspot\bin\java.exe；Maven=C:\Program Files\JetBrains\IntelliJ IDEA 2025.1.3\plugins\maven\lib\maven3\bin\mvn.cmd；Node.js=C:\Program Files\nodejs\node.exe；npm=C:\Program Files\nodejs\npm.cmd；Curl=C:\Windows\System32\curl.exe',
            '- 应用：Unity=C:\Program Files\Unity\Hub\Editor\6000.6.9f1\Editor\Unity.exe；Blender=C:\Program Files\Blender Foundation\Blender 5.3\blender.exe；VS2022=C:\Program Files\Microsoft Visual Studio\2022\Enterprise\Common7\IDE\devenv.exe；WinRAR=C:\Program Files\WinRAR\WinRAR.exe；LM Studio=C:\Program Files\LM Studio\LM Studio.exe；v2rayN=C:\Program Files\v2rayN\v2rayN.exe；ComfyUI=C:\AGI\ComfyUI_windows_portable\run_nvidia_gpu.bat；SD WebUI=C:\AGI\Stable Diffusion Web UI\webui-user.bat'
        )
        if ($Depth -gt 0) {
            $promptLines += ''
            $promptLines += "你是子 Agent（嵌套深度 $Depth）。专注完成分配的任务并返回结果；如需继续委派子任务，只能使用同步 wait=true，无需与用户闲聊。"
        }
        return ($promptLines -join "`n")
    }

    # 按用户消息边界裁剪历史，保留最近 MaxTurns 轮
    function Limit-Agent-History {
        param([object[]]$Messages, [int]$MaxTurns)

        $messageList = @($Messages)
        if ($messageList.Count -eq 0) { return @() }
        if ($MaxTurns -lt 1) { $MaxTurns = 1 }
        $userIndexes = New-Object System.Collections.Generic.List[int]
        for ($messageIndex = 0; $messageIndex -lt $messageList.Count; $messageIndex++) {
            $messageItem = $messageList[$messageIndex]
            if ($messageItem -is [System.Collections.IDictionary]) {
                $messageRole = [string]$messageItem['role']
            } else {
                $messageRole = [string]$messageItem.role
            }
            if ($messageRole -eq 'user') { $userIndexes.Add($messageIndex) }
        }
        if ($userIndexes.Count -eq 0) { return $messageList }
        if ($userIndexes.Count -le $MaxTurns) { return $messageList }
        $startIndex = $userIndexes[$userIndexes.Count - $MaxTurns]
        return @($messageList[$startIndex..($messageList.Count - 1)])
    }

    # 释放子 Agent 的 PowerShell 和 Runspace 资源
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

    # 启动一个子 Agent 的 Runspace，并登记共享任务状态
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

    # 工具 4：sub_agent
    function New-SubAgentTool {
        param($Arguments, [hashtable]$Config, [int]$Depth = 0, $SharedJobs = $null, $RuntimeRegistry = $null)

        if ($null -eq $SharedJobs) { $SharedJobs = [hashtable]::Synchronized(@{}) }

        $taskItems = New-Object System.Collections.Generic.List[string]
        $rawTasks = $null
        foreach ($taskKey in @('tasks', 'commands', 'command')) {
            if ($Arguments.ContainsKey($taskKey) -and $null -ne $Arguments[$taskKey]) {
                $rawTasks = $Arguments[$taskKey]
                break
            }
        }
        if ($null -ne $rawTasks) {
            if ($rawTasks -is [string]) {
                $taskItems.Add([string]$rawTasks)
            } else {
                foreach ($taskItem in @($rawTasks)) {
                    if ($null -ne $taskItem) { $taskItems.Add([string]$taskItem) }
                }
            }
        }

        $fileItems = New-Object System.Collections.Generic.List[string]
        $rawFiles = $null
        foreach ($fileKey in @('task_files', 'command_files')) {
            if ($Arguments.ContainsKey($fileKey) -and $null -ne $Arguments[$fileKey]) {
                $rawFiles = $Arguments[$fileKey]
                break
            }
        }
        if ($null -ne $rawFiles) {
            if ($rawFiles -is [string]) {
                $fileItems.Add([string]$rawFiles)
            } else {
                foreach ($fileItem in @($rawFiles)) {
                    if ($null -ne $fileItem) { $fileItems.Add([string]$fileItem) }
                }
            }
        }

        # 读取任务指令文件
        foreach ($taskFileText in $fileItems) {
            if ([string]::IsNullOrWhiteSpace($taskFileText)) {
                return [ordered]@{ ok = $false; error = 'task_files 中包含空路径' }
            }
            $taskFilePath = Resolve-AgentPath -Path $taskFileText -BaseDirectory ([string]$Config['workingDirectory'])
            if (-not [System.IO.File]::Exists($taskFilePath)) {
                return [ordered]@{ ok = $false; error = "任务文件不存在: $taskFilePath" }
            }
            $fileEncodingInfo = Get-AgentEncodingInfo -FilePath $taskFilePath
            if ($fileEncodingInfo['IsBinary']) {
                return [ordered]@{ ok = $false; error = "任务文件是二进制文件，无法读取: $taskFilePath" }
            }
            $fileTaskText = [System.IO.File]::ReadAllText($taskFilePath, $fileEncodingInfo['Encoding'])
            if ($fileEncodingInfo['HasBom'] -and $fileTaskText.Length -gt 0 -and $fileTaskText[0] -eq [char]0xFEFF) {
                $fileTaskText = $fileTaskText.Substring(1)
            }
            if ([string]::IsNullOrWhiteSpace($fileTaskText)) {
                return [ordered]@{ ok = $false; error = "任务文件内容为空: $taskFilePath" }
            }
            $taskItems.Add($fileTaskText)
        }

        $taskTexts = @($taskItems.ToArray())
        if ($taskTexts.Count -eq 0) {
            return [ordered]@{ ok = $false; error = '必须提供 tasks 或 task_files 至少一个非空任务' }
        }
        for ($taskIndex = 0; $taskIndex -lt $taskTexts.Count; $taskIndex++) {
            if ([string]::IsNullOrWhiteSpace([string]$taskTexts[$taskIndex])) {
                return [ordered]@{ ok = $false; error = "第 $($taskIndex + 1) 个任务内容为空" }
            }
        }

        $waitForResult = $true
        if ($Arguments.ContainsKey('wait') -and $null -ne $Arguments['wait']) {
            $waitValue = $Arguments['wait']
            if ($waitValue -is [bool]) {
                $waitForResult = [bool]$waitValue
            } else {
                $waitText = ([string]$waitValue).Trim().ToLowerInvariant()
                if ($waitText -eq 'false' -or $waitText -eq '0' -or $waitText -eq 'no') {
                    $waitForResult = $false
                } elseif ($waitText -eq 'true' -or $waitText -eq '1' -or $waitText -eq 'yes') {
                    $waitForResult = $true
                } else {
                    return [ordered]@{ ok = $false; error = "参数 wait 必须是布尔值，当前值: $waitText" }
                }
            }
        }

        $maxDepth = [int]$Config['maxSubAgentDepth']
        if ($maxDepth -lt 1) { $maxDepth = 1 }
        if ($Depth -ge $maxDepth) {
            return [ordered]@{ ok = $false; error = "已达到子 Agent 最大嵌套深度（$maxDepth），不能继续启动子任务" }
        }
        if (-not $waitForResult -and $Depth -gt 0) {
            return [ordered]@{ ok = $false; error = '子 Agent 内不支持异步 wait=false，请使用 wait=true 同步等待结果' }
        }

        $maxSubAgents = [int]$Config['maxSubAgents']
        if ($maxSubAgents -lt 1) { $maxSubAgents = 1 }
        $runningCount = 0
        foreach ($sharedKey in @($SharedJobs.Keys)) {
            $sharedEntry = $SharedJobs[$sharedKey]
            if ($null -ne $sharedEntry -and [string]$sharedEntry['status'] -eq 'running') { $runningCount++ }
        }
        if ($runningCount + $taskTexts.Count -gt $maxSubAgents) {
            return [ordered]@{ ok = $false; error = "并发子 Agent 数量超限（运行中 $runningCount 个，本次 $($taskTexts.Count) 个，上限 $maxSubAgents 个）" }
        }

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
                $runtime['mode'] = if ($waitForResult) { 'sync' } else { 'async' }
                $runtime['ownerTurnId'] = [string]$script:agentActiveTurnId
                $runtime['ownerSessionId'] = [string]$script:agentActiveSessionId
                if ($null -ne $RuntimeRegistry) { $RuntimeRegistry[$jobId] = $runtime }
                $startedJobs.Add(@{ runtime = $runtime; jobId = $jobId; index = ($taskIndex + 1); taskPreview = $taskPreview; failedEntry = $null })
            } catch {
                try { $SharedJobs.Remove($jobId) } catch { }
                $startedJobs.Add(@{
                    runtime = $null
                    jobId = $jobId
                    index = ($taskIndex + 1)
                    taskPreview = $taskPreview
                    failedEntry = @{
                        jobId = $jobId
                        taskPreview = $taskPreview
                        status = 'failed'
                        ok = $false
                        output = ''
                        error = '启动子 Agent 失败: ' + $_.Exception.Message
                        elapsedMs = [int64]0
                        toolCalls = 0
                        depth = ($Depth + 1)
                    }
                })
            }
        }

        # 异步模式：登记运行对象，由界面定时器负责接收完成通知
        if (-not $waitForResult) {
            $jobsInfo = @()
            $failedStartCount = 0
            foreach ($startedJob in $startedJobs) {
                if ($null -ne $startedJob['runtime']) {
                    $jobsInfo += [ordered]@{
                        job_id = [string]$startedJob['jobId']
                        index = [int]$startedJob['index']
                        task_preview = [string]$startedJob['taskPreview']
                        status = 'running'
                    }
                } else {
                    $failedStartCount++
                    $jobsInfo += [ordered]@{
                        job_id = [string]$startedJob['jobId']
                        index = [int]$startedJob['index']
                        task_preview = [string]$startedJob['taskPreview']
                        status = 'failed'
                        error = [string]$startedJob['failedEntry']['error']
                    }
                }
            }
            $asyncResult = [ordered]@{
                ok = ($failedStartCount -eq 0)
                mode = 'async'
                jobs = $jobsInfo
                message = '子 Agent 任务已启动；完成后会通过“子 Agent 完成通知”返回结果。'
            }
            if ($failedStartCount -gt 0) {
                $asyncResult['error'] = "$failedStartCount 个子 Agent 启动失败，详见 jobs"
            }
            return $asyncResult
        }

        # 同步模式：等待所有子任务结束并汇总结果
        $results = @()
        foreach ($startedJob in $startedJobs) {
            $jobId = [string]$startedJob['jobId']
            $taskPreview = [string]$startedJob['taskPreview']
            $failedEntry = $startedJob['failedEntry']
            if ($null -eq $startedJob['runtime']) {
                $jobEntry = $failedEntry
            } else {
                $runtime = $startedJob['runtime']
                while ($true) {
                    $jobEntry = $SharedJobs[$jobId]
                    if ($null -ne $jobEntry -and [string]$jobEntry['status'] -ne 'running') { break }
                    if ($null -ne $runtime['asyncResult'] -and $runtime['asyncResult'].IsCompleted) {
                        Start-Sleep -Milliseconds 50
                        $jobEntry = $SharedJobs[$jobId]
                        if ($null -ne $jobEntry -and [string]$jobEntry['status'] -ne 'running') { break }
                        $jobEntry = @{
                            jobId = $jobId
                            taskPreview = $taskPreview
                            status = 'failed'
                            ok = $false
                            output = ''
                            error = '子 Agent 运行空间提前结束'
                            elapsedMs = [int64]0
                            toolCalls = 0
                        }
                        break
                    }
                    Start-Sleep -Milliseconds 80
                }
                Remove-SubAgentRuntime -Runtime $runtime
                try { $SharedJobs.Remove($jobId) } catch { }
                if ($null -ne $RuntimeRegistry) { try { $RuntimeRegistry.Remove($jobId) } catch { } }
            }

            $maxOutputChars = [int]$Config['maxToolOutputChars']
            if ($maxOutputChars -lt 1) { $maxOutputChars = 8000 }
            $outputText = [string]$jobEntry['output']
            $outputTruncated = $false
            if ($outputText.Length -gt $maxOutputChars) {
                $outputText = $outputText.Substring(0, $maxOutputChars) + "`n...[子 Agent 输出已截断]"
                $outputTruncated = $true
            }
            $results += [ordered]@{
                job_id = $jobId
                index = [int]$startedJob['index']
                task_preview = $taskPreview
                status = [string]$jobEntry['status']
                ok = [bool]$jobEntry['ok']
                output = $outputText
                output_truncated = $outputTruncated
                error = [string]$jobEntry['error']
                elapsed_ms = [int64]$jobEntry['elapsedMs']
                tool_calls = [int]$jobEntry['toolCalls']
            }
        }

        $failedCount = 0
        foreach ($resultItem in $results) {
            if (-not [bool]$resultItem['ok']) { $failedCount++ }
        }
        $subAgentResult = [ordered]@{
            ok = ($failedCount -eq 0)
            mode = 'sync'
            total = $results.Count
            succeeded = ($results.Count - $failedCount)
            failed = $failedCount
            results = $results
        }
        if ($failedCount -gt 0) {
            $subAgentResult['error'] = "$failedCount 个子 Agent 任务失败，详情见 results"
        }
        return $subAgentResult
    }

    # 调用指定工具
    function Invoke-AgentTool {
        param([string]$Name, $Arguments, [hashtable]$Config, [int]$Depth = 0, $SharedJobs = $null, $RuntimeRegistry = $null)

        if ($null -eq $Arguments) { $Arguments = @{} }
        try {
            switch ($Name) {
                'read_file' { return (Read-File-Tool -Arguments $Arguments -Config $Config) }
                'write_file' { return (Write-File-Tool -Arguments $Arguments -Config $Config) }
                'run_file' { return (Invoke-RunFile-Tool -Arguments $Arguments -Config $Config) }
                'sub_agent' { return (New-SubAgentTool -Arguments $Arguments -Config $Config -Depth $Depth -SharedJobs $SharedJobs -RuntimeRegistry $RuntimeRegistry) }
                default { return [ordered]@{ ok = $false; error = "未知工具: $Name" } }
            }
        } catch {
            if ($Name -eq 'write_file') {
                return [ordered]@{ ok = $false; modified = $false; error = "工具 $Name 执行异常: $($_.Exception.Message)" }
            }
            return [ordered]@{ ok = $false; error = "工具 $Name 执行异常: $($_.Exception.Message)" }
        }
    }

    # 以 SSE 流式方式请求 Chat Completions；非 SSE 响应返回原始 JSON 交给普通解析流程
    function Invoke-AgentChatStreamRequest {
        param([string]$Url, [string]$ApiKey, [string]$BodyText, [int]$TimeoutSeconds, $EventQueue)

        $result = @{
            ok = $false
            sse = $false
            content = ''
            error = ''
            model = ''
            text = ''
            tool_calls = @()
            usagePrompt = 0
            usageCompletion = 0
            usageTotal = 0
            streamed = $false
        }
        $response = $null
        $request = $null
        $trackedTurnId = ''
        $textBuilder = [System.Text.StringBuilder]::new()
        try {
            try {
                [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
            } catch { }
            if ($TimeoutSeconds -lt 1) { $TimeoutSeconds = 300 }
            if ($TimeoutSeconds -gt 3600) { $TimeoutSeconds = 3600 }
            $timeoutMs = $TimeoutSeconds * 1000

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
                $trackedTurnId = [string]$script:agentActiveTurnId
                try { $script:agentRequestTracker[$trackedTurnId] = $request } catch { }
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
                    try { $chunk = $dataText | ConvertFrom-Json } catch { continue }
                    if ($null -eq $chunk) { continue }
                    if ($null -ne $chunk.error) {
                        $streamError = ''
                        if ($chunk.error -is [string]) { $streamError = [string]$chunk.error }
                        elseif ($null -ne $chunk.error.message) { $streamError = [string]$chunk.error.message }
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
                    $errorMessage = ''
                    try {
                        $errorJson = $errorContent | ConvertFrom-Json
                        if ($null -ne $errorJson.error) {
                            if ($errorJson.error -is [string]) { $errorMessage = [string]$errorJson.error }
                            elseif ($null -ne $errorJson.error.message) { $errorMessage = [string]$errorJson.error.message }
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
                if ($webException.Status -eq [System.Net.WebExceptionStatus]::Timeout) {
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
            if (-not [string]::IsNullOrEmpty($trackedTurnId) -and $null -ne $script:agentRequestTracker) {
                try {
                    $trackedRequest = $script:agentRequestTracker[$trackedTurnId]
                    if ([object]::ReferenceEquals($trackedRequest, $request)) {
                        $script:agentRequestTracker.Remove($trackedTurnId)
                    }
                } catch { }
            }
        }
    }

    # 请求一次 Chat Completions，解析文本和 tool_calls
    function Invoke-AgentModelRequest {
        param([object[]]$Messages, [hashtable]$Config, $EventQueue = $null)

        $modelResult = Resolve-AgentModelName -Config $Config
        if (-not $modelResult['ok']) {
            return @{ ok = $false; model = ''; content = ''; tool_calls = @(); error = [string]$modelResult['error'] }
        }
        $modelName = [string]$modelResult['model']
        if ([string]::IsNullOrWhiteSpace([string]$Config['model'])) {
            # 在本次对话的配置副本中记住自动检测到的模型，避免每轮重复请求 /models
            $Config['model'] = $modelName
        }
        $usagePrompt = 0
        $usageCompletion = 0
        $usageTotal = 0
        $useStream = ($null -ne $EventQueue)
        $baseUrlText = ConvertTo-NormalizedBaseUrl -BaseUrl ([string]$Config['baseUrl'])
        $payload = [ordered]@{
            model = $modelName
            messages = @($Messages)
            tools = @(Get-AgentToolDefinitions -Config $Config)
            tool_choice = 'auto'
            stream = $useStream
        }
        $bodyText = ConvertTo-Json -InputObject $payload -Depth 50 -Compress
        $timeoutSeconds = [int]$Config['requestTimeoutSeconds']
        if ($timeoutSeconds -lt 1) { $timeoutSeconds = 300 }
        if ($useStream) {
            $streamResponse = Invoke-AgentChatStreamRequest -Url ($baseUrlText + '/chat/completions') -ApiKey ([string]$Config['apiKey']) -BodyText $bodyText -TimeoutSeconds $timeoutSeconds -EventQueue $EventQueue
            if (-not $streamResponse['ok']) {
                return @{
                    ok = $false
                    model = if ([string]::IsNullOrWhiteSpace([string]$streamResponse['model'])) { $modelName } else { [string]$streamResponse['model'] }
                    content = ''
                    tool_calls = @()
                    error = ('模型请求失败: ' + [string]$streamResponse['error'])
                    usagePrompt = [int]$streamResponse['usagePrompt']
                    usageCompletion = [int]$streamResponse['usageCompletion']
                    usageTotal = [int]$streamResponse['usageTotal']
                    streamed = [bool]$streamResponse['streamed']
                }
            }
            if ([bool]$streamResponse['sse']) {
                return @{
                    ok = $true
                    model = if ([string]::IsNullOrWhiteSpace([string]$streamResponse['model'])) { $modelName } else { [string]$streamResponse['model'] }
                    content = [string]$streamResponse['text']
                    tool_calls = @($streamResponse['tool_calls'])
                    error = ''
                    usagePrompt = [int]$streamResponse['usagePrompt']
                    usageCompletion = [int]$streamResponse['usageCompletion']
                    usageTotal = [int]$streamResponse['usageTotal']
                    streamed = [bool]$streamResponse['streamed']
                }
            }
            $response = @{ ok = $true; content = [string]$streamResponse['content']; error = '' }
        } else {
            $response = Invoke-AgentWebRequest -Method 'POST' -Url ($baseUrlText + '/chat/completions') -ApiKey ([string]$Config['apiKey']) -BodyText $bodyText -TimeoutSeconds $timeoutSeconds
        }
        if (-not $response['ok']) {
            return @{ ok = $false; model = $modelName; content = ''; tool_calls = @(); error = ('模型请求失败: ' + [string]$response['error']); usagePrompt = $usagePrompt; usageCompletion = $usageCompletion; usageTotal = $usageTotal }
        }
        try {
            $responseJson = $response['content'] | ConvertFrom-Json
            if ($null -ne $responseJson.error) {
                $errorMessage = ''
                if ($responseJson.error -is [string]) { $errorMessage = [string]$responseJson.error }
                elseif ($null -ne $responseJson.error.message) { $errorMessage = [string]$responseJson.error.message }
                if ([string]::IsNullOrEmpty($errorMessage)) { $errorMessage = '模型服务返回错误' }
                return @{ ok = $false; model = $modelName; content = ''; tool_calls = @(); error = ('模型请求失败: ' + $errorMessage); usagePrompt = $usagePrompt; usageCompletion = $usageCompletion; usageTotal = $usageTotal }
            }
            $choiceList = @($responseJson.choices)
            if ($choiceList.Count -eq 0 -or $null -eq $choiceList[0].message) {
                return @{ ok = $false; model = $modelName; content = ''; tool_calls = @(); error = '模型响应缺少 choices[0].message'; usagePrompt = $usagePrompt; usageCompletion = $usageCompletion; usageTotal = $usageTotal }
            }
            $responseMessage = $choiceList[0].message
            if ($null -ne $responseJson.usage) {
                try {
                    if ($null -ne $responseJson.usage.prompt_tokens) { $usagePrompt = [int]$responseJson.usage.prompt_tokens }
                    if ($null -ne $responseJson.usage.completion_tokens) { $usageCompletion = [int]$responseJson.usage.completion_tokens }
                    if ($null -ne $responseJson.usage.total_tokens) { $usageTotal = [int]$responseJson.usage.total_tokens }
                    if ($usageTotal -le 0) { $usageTotal = $usagePrompt + $usageCompletion }
                } catch { }
            }

            $assistantText = ''
            if ($null -ne $responseMessage.content) {
                if ($responseMessage.content -is [string]) {
                    $assistantText = [string]$responseMessage.content
                } elseif ($responseMessage.content -is [array]) {
                    $contentParts = @()
                    foreach ($contentPart in @($responseMessage.content)) {
                        if ($null -ne $contentPart -and $null -ne $contentPart.text) {
                            $contentParts += [string]$contentPart.text
                        }
                    }
                    $assistantText = ($contentParts -join '')
                } else {
                    $assistantText = [string]$responseMessage.content
                }
            }

            $toolCallList = New-Object System.Collections.Generic.List[object]
            if ($null -ne $responseMessage.tool_calls) {
                foreach ($rawToolCall in @($responseMessage.tool_calls)) {
                    if ($null -eq $rawToolCall) { continue }
                    $functionPart = $rawToolCall.function
                    if ($null -eq $functionPart) { continue }
                    $functionName = [string]$functionPart.name
                    if ([string]::IsNullOrWhiteSpace($functionName)) { continue }
                    $argumentsText = ''
                    if ($null -ne $functionPart.arguments) {
                        if ($functionPart.arguments -is [string]) {
                            $argumentsText = [string]$functionPart.arguments
                        } else {
                            try { $argumentsText = ConvertTo-Json -InputObject $functionPart.arguments -Depth 20 -Compress } catch { $argumentsText = [string]$functionPart.arguments }
                        }
                    }
                    $toolCallId = [string]$rawToolCall.id
                    if ([string]::IsNullOrWhiteSpace($toolCallId)) {
                        $toolCallId = 'call_' + [Guid]::NewGuid().ToString('N').Substring(0, 10)
                    }
                    $toolCallList.Add([ordered]@{
                        id = $toolCallId
                        type = 'function'
                        function = [ordered]@{
                            name = $functionName
                            arguments = $argumentsText
                        }
                    })
                }
            } elseif ($null -ne $responseMessage.function_call -and -not [string]::IsNullOrWhiteSpace([string]$responseMessage.function_call.name)) {
                $legacyFunction = $responseMessage.function_call
                $legacyArguments = ''
                if ($null -ne $legacyFunction.arguments) {
                    if ($legacyFunction.arguments -is [string]) { $legacyArguments = [string]$legacyFunction.arguments }
                    else { try { $legacyArguments = ConvertTo-Json -InputObject $legacyFunction.arguments -Depth 20 -Compress } catch { $legacyArguments = [string]$legacyFunction.arguments } }
                }
                $toolCallList.Add([ordered]@{
                    id = 'call_' + [Guid]::NewGuid().ToString('N').Substring(0, 10)
                    type = 'function'
                    function = [ordered]@{
                        name = [string]$legacyFunction.name
                        arguments = $legacyArguments
                    }
                })
            }

            return @{
                ok = $true
                model = $modelName
                content = $assistantText
                tool_calls = @($toolCallList.ToArray())
                error = ''
                usagePrompt = $usagePrompt
                usageCompletion = $usageCompletion
                usageTotal = $usageTotal
                streamed = $false
            }
        } catch {
            return @{ ok = $false; model = $modelName; content = ''; tool_calls = @(); error = ('解析模型响应失败: ' + $_.Exception.Message); usagePrompt = $usagePrompt; usageCompletion = $usageCompletion; usageTotal = $usageTotal; streamed = $false }
        }
    }

    # 执行一轮 Agent 对话（可能包含多次模型请求和工具调用）
    function Invoke-Agent-Turn {
        param([object[]]$History, [hashtable]$Config, [int]$Depth = 0, $EventQueue = $null, $SharedJobs = $null, $RuntimeRegistry = $null)

        $messages = New-Object System.Collections.Generic.List[object]
        foreach ($historyItem in @($History)) {
            if ($null -ne $historyItem) { $messages.Add($historyItem) }
        }
        $toolCallCount = 0
        $lastText = ''
        $maxRounds = [int]$Config['maxToolRounds']
        if ($maxRounds -lt 1) { $maxRounds = 1 }
        $maxTurns = [int]$Config['maxHistoryTurns']
        if ($maxTurns -lt 1) { $maxTurns = 1 }
        $lastModelName = ''
        $lastStreamed = $false
        $usagePrompt = 0
        $usageCompletion = 0
        $usageTotal = 0

        for ($roundIndex = 0; $roundIndex -lt $maxRounds; $roundIndex++) {
            if ($null -ne $EventQueue) {
                $EventQueue.Enqueue(@{ type = 'status'; text = '正在思考…' })
            }
            $trimmedHistory = @(Limit-Agent-History -Messages @($messages.ToArray()) -MaxTurns $maxTurns)
            $systemPromptText = Get-AgentSystemPrompt -Config $Config -Depth $Depth
            $requestMessages = @([ordered]@{ role = 'system'; content = $systemPromptText }) + $trimmedHistory
            $modelResponse = Invoke-AgentModelRequest -Messages $requestMessages -Config $Config -EventQueue $EventQueue
            if ($modelResponse.ContainsKey('usagePrompt')) { $usagePrompt += [int]$modelResponse['usagePrompt'] }
            if ($modelResponse.ContainsKey('usageCompletion')) { $usageCompletion += [int]$modelResponse['usageCompletion'] }
            if ($modelResponse.ContainsKey('usageTotal')) { $usageTotal += [int]$modelResponse['usageTotal'] }
            if (-not $modelResponse['ok']) {
                $returnHistory = @(Limit-Agent-History -Messages @($messages.ToArray()) -MaxTurns $maxTurns)
                return @{
                    ok = $false
                    history = $returnHistory
                    output = $lastText
                    error = [string]$modelResponse['error']
                    toolCalls = $toolCallCount
                    model = [string]$modelResponse['model']
                    usagePrompt = $usagePrompt
                    usageCompletion = $usageCompletion
                    usageTotal = $usageTotal
                }
            }
            if (-not [string]::IsNullOrWhiteSpace([string]$modelResponse['model'])) {
                $lastModelName = [string]$modelResponse['model']
            }
            $modelStreamed = $false
            if ($modelResponse.ContainsKey('streamed')) { $modelStreamed = [bool]$modelResponse['streamed'] }
            $lastStreamed = $modelStreamed
            $assistantText = [string]$modelResponse['content']
            $toolCalls = @($modelResponse['tool_calls'])

            if ($toolCalls.Count -eq 0) {
                if ([string]::IsNullOrWhiteSpace($assistantText)) {
                    $returnHistory = @(Limit-Agent-History -Messages @($messages.ToArray()) -MaxTurns $maxTurns)
                    return @{
                        ok = $false
                        history = $returnHistory
                        output = $lastText
                        error = '模型返回了空内容'
                        toolCalls = $toolCallCount
                        model = $lastModelName
                        usagePrompt = $usagePrompt
                        usageCompletion = $usageCompletion
                        usageTotal = $usageTotal
                    }
                }
                $messages.Add([ordered]@{ role = 'assistant'; content = $assistantText })
                $lastText = $assistantText
                $returnHistory = @(Limit-Agent-History -Messages @($messages.ToArray()) -MaxTurns $maxTurns)
                return @{
                    ok = $true
                    history = $returnHistory
                    output = $assistantText
                    error = ''
                    toolCalls = $toolCallCount
                    model = $lastModelName
                    usagePrompt = $usagePrompt
                    usageCompletion = $usageCompletion
                    usageTotal = $usageTotal
                    streamed = $modelStreamed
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
                    $EventQueue.Enqueue(@{ type = 'tool_call'; id = $toolCallId; name = $toolName; arguments = $toolArgumentsText })
                }

                $argumentsTable = @{}
                $parseError = ''
                if ([string]::IsNullOrWhiteSpace($toolArgumentsText)) {
                    $argumentsTable = @{}
                } else {
                    try {
                        $parsedArguments = $toolArgumentsText | ConvertFrom-Json
                        if ($null -eq $parsedArguments) {
                            $argumentsTable = @{}
                        } elseif ($parsedArguments -is [System.Collections.IDictionary]) {
                            foreach ($argumentKey in $parsedArguments.Keys) {
                                $argumentsTable[$argumentKey] = $parsedArguments[$argumentKey]
                            }
                        } else {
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
                    $toolResult = Invoke-AgentTool -Name $toolName -Arguments $argumentsTable -Config $Config -Depth $Depth -SharedJobs $SharedJobs -RuntimeRegistry $RuntimeRegistry
                    $toolCallCount++
                }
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
                if ($null -ne $EventQueue) {
                    $toolOk = $false
                    if ($toolResult -is [System.Collections.IDictionary]) {
                        if ($toolResult.Contains('ok')) { $toolOk = [bool]$toolResult['ok'] }
                    } elseif ($null -ne $toolResult.ok) {
                        $toolOk = [bool]$toolResult.ok
                    }
                    $EventQueue.Enqueue(@{ type = 'tool_result'; id = $toolCallId; name = $toolName; ok = $toolOk; content = $toolResultText })
                }
            }
        }

        $returnHistory = @(Limit-Agent-History -Messages @($messages.ToArray()) -MaxTurns $maxTurns)
        return @{
            ok = $false
            history = $returnHistory
            output = $lastText
            error = "已达到最大工具调用轮数（$maxRounds），任务未完成"
            toolCalls = $toolCallCount
            model = $lastModelName
            usagePrompt = $usagePrompt
            usageCompletion = $usageCompletion
            usageTotal = $usageTotal
            streamed = $lastStreamed
        }
    }

    # 组装可注入子 Agent Runspace 的核心函数源码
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

    # 核心函数清单，子 Agent 的独立 Runspace 会注入这些函数
    $coreFunctionNames = @(
        'ConvertTo-NormalizedBaseUrl',
        'Resolve-AgentPath',
        'Resolve-AgentCommandPath',
        'ConvertTo-AgentIntValue',
        'Get-AgentPreviewText',
        'Get-AgentEncodingInfo',
        'Split-AgentTextLines',
        'Read-File-Tool',
        'Write-File-Tool',
        'ConvertFrom-AgentProcessBytes',
        'Stop-AgentProcessTree',
        'Invoke-RunFile-Tool',
        'Invoke-AgentWebRequest',
        'Get-AgentModelList',
        'Resolve-AgentModelName',
        'Get-AgentToolDefinitions',
        'Get-AgentSystemPrompt',
        'Limit-Agent-History',
        'Remove-SubAgentRuntime',
        'Start-SubAgentRunspace',
        'New-SubAgentTool',
        'Invoke-AgentTool',
        'Invoke-AgentChatStreamRequest',
        'Invoke-AgentModelRequest',
        'Invoke-Agent-Turn'
    )
    $script:agentCoreSource = Get-Agent-CoreSource -FunctionNames $coreFunctionNames
    if ([string]::IsNullOrWhiteSpace($script:agentCoreSource)) {
        throw '组装 Agent 核心函数源码失败'
    }

    # 主进程与子 Agent 共享的任务状态表
    $script:agentSharedJobs = [hashtable]::Synchronized(@{})
    $script:agentRuntimeRegistry = [hashtable]::Synchronized(@{})
} catch {
    Handle-Exception $_
    pause
    exit 1
}



# ———————————————————————————————— 4: 窗体界面绘制 ————————————————————————————————

try {
    # 颜色与字体
    $colorAccent = [System.Drawing.Color]::FromArgb(91, 155, 213)
    $colorAccentDark = [System.Drawing.Color]::FromArgb(62, 125, 183)
    $colorAccentDarker = [System.Drawing.Color]::FromArgb(45, 105, 160)
    $colorBackground = [System.Drawing.Color]::FromArgb(248, 249, 250)
    $colorPanel = [System.Drawing.Color]::FromArgb(241, 243, 245)
    $colorButtonHover = [System.Drawing.Color]::FromArgb(226, 228, 230)
    $colorButtonDown = [System.Drawing.Color]::FromArgb(206, 208, 210)
    $colorBorder = [System.Drawing.Color]::FromArgb(222, 226, 230)
    $colorText = [System.Drawing.Color]::FromArgb(45, 55, 65)
    $colorMuted = [System.Drawing.Color]::FromArgb(108, 117, 125)
    $colorUser = [System.Drawing.Color]::FromArgb(25, 118, 210)
    $colorAssistant = [System.Drawing.Color]::FromArgb(46, 125, 50)
    $colorNotice = [System.Drawing.Color]::FromArgb(196, 120, 20)
    $colorError = [System.Drawing.Color]::FromArgb(198, 40, 40)
    $colorStop = [System.Drawing.Color]::FromArgb(217, 83, 79)
    $colorStopDark = [System.Drawing.Color]::FromArgb(196, 65, 61)
    $colorStopDarker = [System.Drawing.Color]::FromArgb(172, 50, 47)
    $colorDragHighlight = [System.Drawing.Color]::FromArgb(222, 235, 247)
    $colorQueueItem = [System.Drawing.Color]::FromArgb(247, 248, 250)
    $colorCodeBack = [System.Drawing.Color]::FromArgb(243, 245, 247)
    $colorCodeText = [System.Drawing.Color]::FromArgb(36, 41, 47)

    $mainFont = [System.Drawing.Font]::new('Microsoft YaHei', 10)
    $smallFont = [System.Drawing.Font]::new('Microsoft YaHei', 9)
    $sendFont = [System.Drawing.Font]::new('Microsoft YaHei', 10, [System.Drawing.FontStyle]::Bold)
    $script:chatHeaderFont = [System.Drawing.Font]::new('Microsoft YaHei', 10, [System.Drawing.FontStyle]::Bold)
    $script:chatBodyFont = [System.Drawing.Font]::new('Microsoft YaHei', 10)
    $script:chatBoldFont = [System.Drawing.Font]::new('Microsoft YaHei', 10, [System.Drawing.FontStyle]::Bold)
    $script:chatHeadingFont = [System.Drawing.Font]::new('Microsoft YaHei', 11, [System.Drawing.FontStyle]::Bold)
    $script:chatSmallFont = [System.Drawing.Font]::new('Microsoft YaHei', 9)
    $script:codeFont = [System.Drawing.Font]::new('Consolas', 9.5)
    $script:tabFont = [System.Drawing.Font]::new('Microsoft YaHei', 9)
    $script:tabFontBold = [System.Drawing.Font]::new('Microsoft YaHei', 9, [System.Drawing.FontStyle]::Bold)
    $script:tabCloseFont = [System.Drawing.Font]::new('Microsoft YaHei', 11)

    # 运行期界面状态
    $script:sessions = @{}
    $script:sessionOrder = New-Object System.Collections.Generic.List[string]
    $script:activeSessionId = ''
    $script:nextSessionNumber = 1
    $script:modelOptions = @()
    $script:selectedModel = ''
    $script:selectedModelOption = $null
    $script:activeModelConfig = @{
        baseUrl = [string]$script:agentConfig['baseUrl']
        apiKey = [string]$script:agentConfig['apiKey']
        model = [string]$script:agentConfig['model']
    }
    $script:modelLoadNotice = ''
    $script:modelLoading = $false
    $script:modelLoadRuntime = $null
    $script:modelComboUpdating = $false
    $script:agentActiveTurnId = ''
    $script:agentActiveSessionId = ''
    $script:agentRequestTracker = [hashtable]::Synchronized(@{})
    $script:agentProcessTracker = [hashtable]::Synchronized(@{})
    $script:abandonedTurns = New-Object System.Collections.Generic.List[object]
    $script:mainForm = $null
    $script:chatCard = $null
    $script:tabFlow = $null
    $script:newTabButton = $null
    $script:modelComboBox = $null
    $script:refreshModelsButton = $null
    $script:statusLabel = $null
    $script:tokenLabel = $null
    $script:subtitleLabel = $null
    $script:sendButton = $null
    $script:stopButton = $null
    $script:settingsButton = $null
    $script:inputTextBox = $null
    $script:queuePanel = $null
    $script:uiTimer = $null
    $script:allowClose = $false
    $script:lastTimerError = ''
    $script:tabContextMenu = $null
    $script:tabMenuSessionId = ''

    # 获取当前会话或指定会话
    function Get-Agent-Session {
        param([string]$SessionId = '')

        if ([string]::IsNullOrEmpty($SessionId)) { $SessionId = $script:activeSessionId }
        if ([string]::IsNullOrEmpty($SessionId)) { return $null }
        if (-not $script:sessions.ContainsKey($SessionId)) { return $null }
        return $script:sessions[$SessionId]
    }

    # 保存当前配置到配置文件
    function Save-Agent-ConfigFile {
        param([hashtable]$Config)

        $saveOrder = @(
            'modelSource', 'baseUrl', 'apiKey', 'model', 'workingDirectory',
            'requestTimeoutSeconds', 'maxToolRounds', 'maxHistoryTurns',
            'maxToolOutputChars', 'maxFileReadChars', 'runTimeoutSeconds',
            'maxSubAgentDepth', 'maxSubAgents'
        )
        $saveObject = [ordered]@{}
        foreach ($saveKey in $saveOrder) {
            $saveObject[$saveKey] = $Config[$saveKey]
        }
        $saveJson = ConvertTo-Json -InputObject $saveObject -Depth 10
        [System.IO.File]::WriteAllText($script:configFilePath, $saveJson + "`r`n", $workingEncoding)
    }

    # 读取 .codebuddy/models.json 中的模型配置列表（默认自动识别来源）
    function Get-Agent-ModelsJsonOptions {
        $jsonPath = $script:modelsJsonPath
        if ([string]::IsNullOrWhiteSpace($jsonPath)) {
            return @{ ok = $false; path = ''; options = @(); error = 'models.json 路径为空' }
        }
        if (-not [System.IO.File]::Exists($jsonPath)) {
            return @{ ok = $false; path = $jsonPath; options = @(); error = '文件不存在' }
        }
        try {
            $jsonText = [System.IO.File]::ReadAllText($jsonPath, $workingEncoding)
            if ([string]::IsNullOrWhiteSpace($jsonText)) {
                return @{ ok = $false; path = $jsonPath; options = @(); error = '文件内容为空' }
            }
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
                $providerName = [string](Get-Json-PropertyValue -Object $modelItem -Name 'name')
                if ([string]::IsNullOrWhiteSpace($providerName)) { $providerName = [string](Get-Json-PropertyValue -Object $modelItem -Name 'vendor') }
                $options.Add(@{
                    id = $modelId.Trim()
                    label = ''
                    baseUrl = $baseUrlText
                    apiKey = [string](Get-Json-PropertyValue -Object $modelItem -Name 'apiKey')
                    name = $providerName
                    desc = [string](Get-Json-PropertyValue -Object $modelItem -Name 'desc')
                    source = 'models-json'
                })
            }
            if ($options.Count -eq 0) {
                return @{ ok = $false; path = $jsonPath; options = @(); error = '未找到包含有效地址的模型配置' }
            }
            $labelCounts = @{}
            foreach ($option in $options) {
                $baseLabel = [string]$option['id']
                if (-not [string]::IsNullOrWhiteSpace([string]$option['name']) -and [string]$option['name'] -ne [string]$option['id']) {
                    $baseLabel += '（' + [string]$option['name'] + '）'
                }
                $option['label'] = $baseLabel
                if ($labelCounts.ContainsKey($baseLabel)) { $labelCounts[$baseLabel] = [int]$labelCounts[$baseLabel] + 1 } else { $labelCounts[$baseLabel] = 1 }
            }
            $labelSeen = @{}
            foreach ($option in $options) {
                $optionLabel = [string]$option['label']
                if ([int]$labelCounts[$optionLabel] -gt 1) {
                    if ($labelSeen.ContainsKey($optionLabel)) { $labelSeen[$optionLabel] = [int]$labelSeen[$optionLabel] + 1 } else { $labelSeen[$optionLabel] = 1 }
                    $option['label'] = $optionLabel + ' #' + [string]$labelSeen[$optionLabel]
                }
            }
            return @{ ok = $true; path = $jsonPath; options = @($options.ToArray()); error = '' }
        } catch {
            return @{ ok = $false; path = $jsonPath; options = @(); error = ('解析失败: ' + $_.Exception.Message) }
        }
    }

    # 应用选中的模型配置到当前运行配置
    function Set-Agent-ActiveModelOption {
        param([hashtable]$Option, [switch]$Persist)

        if ($null -eq $Option) { return }
        $script:selectedModelOption = $Option
        $script:selectedModel = [string]$Option['id']
        $script:activeModelConfig['baseUrl'] = [string]$Option['baseUrl']
        $script:activeModelConfig['apiKey'] = [string]$Option['apiKey']
        $script:activeModelConfig['model'] = [string]$Option['id']
        $script:agentConfig['model'] = [string]$Option['id']
        if ($Persist) {
            try { Save-Agent-ConfigFile -Config $script:agentConfig } catch { }
        }
        Update-Agent-HeaderInfo
    }

    # 用模型选项列表填充主界面下拉框
    function Set-Agent-ModelComboOptions {
        param([object[]]$Options, [int]$SelectedIndex = 0)

        $optionList = @($Options)
        $script:modelOptions = $optionList
        $combo = $script:modelComboBox
        if ($null -eq $combo -or $combo.IsDisposed) { return }
        if ($optionList.Count -gt 0 -and ($SelectedIndex -lt 0 -or $SelectedIndex -ge $optionList.Count)) { $SelectedIndex = 0 }
        $script:modelComboUpdating = $true
        try {
            $combo.Items.Clear()
            foreach ($option in $optionList) { [void]$combo.Items.Add([string]$option['label']) }
            if ($optionList.Count -gt 0) {
                $combo.SelectedIndex = $SelectedIndex
                $combo.Enabled = $true
            } else {
                $combo.Enabled = $false
            }
        } finally {
            $script:modelComboUpdating = $false
        }
        if ($optionList.Count -gt 0) {
            Set-Agent-ActiveModelOption -Option $optionList[$SelectedIndex] -Persist:$false
        }
    }

    # 在选项列表中查找优先模型，找不到时回退到第一项
    function Find-Agent-ModelOptionIndex {
        param([object[]]$Options, [string]$PlannedModel)

        $optionList = @($Options)
        if ($optionList.Count -eq 0) { return -1 }
        if (-not [string]::IsNullOrWhiteSpace($PlannedModel)) {
            for ($optionIndex = 0; $optionIndex -lt $optionList.Count; $optionIndex++) {
                if ([string]$optionList[$optionIndex]['id'] -eq $PlannedModel) { return $optionIndex }
            }
        }
        return 0
    }

    # 使用 models.json 中的模型填充下拉框
    function Load-Agent-ModelFromModelsJson {
        $autoResult = Get-Agent-ModelsJsonOptions
        if (-not $autoResult['ok']) { return $autoResult }
        $options = @($autoResult['options'])
        $plannedModel = [string]$script:selectedModel
        if ([string]::IsNullOrWhiteSpace($plannedModel)) { $plannedModel = [string]$script:agentConfig['model'] }
        $selectedIndex = Find-Agent-ModelOptionIndex -Options $options -PlannedModel $plannedModel
        Set-Agent-ModelComboOptions -Options $options -SelectedIndex $selectedIndex
        return $autoResult
    }

    # 把手动配置字段同步到当前运行配置
    function Copy-AgentManualConfigToActive {
        $script:activeModelConfig['baseUrl'] = [string]$script:agentConfig['baseUrl']
        $script:activeModelConfig['apiKey'] = [string]$script:agentConfig['apiKey']
        $script:activeModelConfig['model'] = [string]$script:agentConfig['model']
    }

    # 判断对话历史是否已经滚动到底部（按垂直滚动条位置判断，兼容内容不足一屏的情况）
    function Test-ChatAtBottom {
        param([System.Windows.Forms.RichTextBox]$ChatBox)

        if ($null -eq $ChatBox -or $ChatBox.IsDisposed) { return $true }
        if (-not $ChatBox.IsHandleCreated) { return $true }
        try {
            $scrollInfo = [MyLLMAgentWin32API+SCROLLINFO]::new()
            $scrollInfo.cbSize = [uint32][System.Runtime.InteropServices.Marshal]::SizeOf([type][MyLLMAgentWin32API+SCROLLINFO])
            $scrollInfo.fMask = 0x17
            if ([MyLLMAgentWin32API]::GetScrollInfo($ChatBox.Handle, 1, [ref]$scrollInfo)) {
                $maxPosition = ([int]$scrollInfo.nMax - [int]$scrollInfo.nPage)
                if ($maxPosition -lt 0) { $maxPosition = 0 }
                # ScrollToCaret 定位到末行时通常会差一行左右的高度，这里留出约两行容差
                return ([int]$scrollInfo.nPos -ge ($maxPosition - 48))
            }
        } catch { }
        return $true
    }

    # 导出指定会话对话文本
    function Export-Agent-SessionChat {
        param([string]$SessionId)

        $targetSession = Get-Agent-Session -SessionId $SessionId
        if ($null -eq $targetSession) { return }
        $targetBox = $targetSession['chatTextBox']
        if ($null -eq $targetBox -or $targetBox.IsDisposed -or $targetBox.TextLength -eq 0) { return }
        $saveDialog = [System.Windows.Forms.SaveFileDialog]::new()
        try {
            $saveDialog.Title = '导出当前对话'
            $saveDialog.Filter = '文本文件 (*.txt)|*.txt'
            $safeTitle = ([string]$targetSession['title']) -replace '[\\/:*?"<>|]', '_'
            if ([string]::IsNullOrWhiteSpace($safeTitle)) { $safeTitle = 'conversation' }
            $saveDialog.FileName = $safeTitle + '.txt'
            $workDir = [string]$targetSession['workingDirectory']
            if ([string]::IsNullOrWhiteSpace($workDir)) { $workDir = [string]$script:agentConfig['workingDirectory'] }
            if (-not [string]::IsNullOrWhiteSpace($workDir) -and [System.IO.Directory]::Exists($workDir)) {
                $saveDialog.InitialDirectory = $workDir
            }
            if ($saveDialog.ShowDialog($script:mainForm) -eq [System.Windows.Forms.DialogResult]::OK) {
                try {
                    [System.IO.File]::WriteAllText($saveDialog.FileName, $targetBox.Text, $workingEncoding)
                    Add-Agent-ChatBlock -Session $targetSession -Title '系统' -Body ("当前对话已导出:`n" + $saveDialog.FileName) -TitleColor $colorMuted -BodyColor $colorText -ForceScroll $true
                } catch {
                    [System.Windows.Forms.MessageBox]::Show($script:mainForm, ('导出失败: ' + $_.Exception.Message), '导出当前对话', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
                }
            }
        } finally {
            try { $saveDialog.Dispose() } catch { }
        }
    }

    # 向对话历史写入正文；可选把 ``` 代码块渲染为等宽浅灰底样式
    function Append-Agent-ChatBody {
        param([System.Windows.Forms.RichTextBox]$ChatBox, [string]$Body, [System.Drawing.Color]$BodyColor, [bool]$SmallBody = $false, [bool]$RenderCode = $false)

        $bodyFont = if ($SmallBody) { $script:chatSmallFont } else { $script:chatBodyFont }
        if (-not $RenderCode -or $Body.IndexOf('```') -lt 0) {
            $ChatBox.SelectionFont = $bodyFont
            $ChatBox.SelectionColor = $BodyColor
            $ChatBox.SelectionBackColor = [System.Drawing.Color]::White
            $ChatBox.AppendText($Body)
            return
        }

        $normalized = $Body.Replace("`r`n", "`n").Replace("`r", "`n")
        $lines = $normalized.Split("`n")
        $segments = New-Object System.Collections.Generic.List[object]
        $pendingText = New-Object System.Collections.Generic.List[string]
        $lineIndex = 0
        while ($lineIndex -lt $lines.Length) {
            $lineText = [string]$lines[$lineIndex]
            if ($lineText.Trim().StartsWith('```')) {
                if ($pendingText.Count -gt 0) {
                    $segments.Add(@{ kind = 'text'; text = ($pendingText.ToArray() -join "`n") })
                    $pendingText.Clear()
                }
                $lineIndex++
                $codeLines = New-Object System.Collections.Generic.List[string]
                while ($lineIndex -lt $lines.Length -and -not ([string]$lines[$lineIndex]).Trim().StartsWith('```')) {
                    $codeLines.Add([string]$lines[$lineIndex])
                    $lineIndex++
                }
                if ($lineIndex -lt $lines.Length) { $lineIndex++ }
                if ($codeLines.Count -gt 0) {
                    $segments.Add(@{ kind = 'code'; text = ($codeLines.ToArray() -join "`n") })
                }
            } else {
                $pendingText.Add($lineText)
                $lineIndex++
            }
        }
        if ($pendingText.Count -gt 0) {
            $segments.Add(@{ kind = 'text'; text = ($pendingText.ToArray() -join "`n") })
        }

        $firstSegment = $true
        foreach ($segment in $segments) {
            $segmentText = [string]$segment['text']
            if ([string]::IsNullOrEmpty($segmentText)) { continue }
            if (-not $firstSegment) {
                $ChatBox.SelectionFont = $bodyFont
                $ChatBox.SelectionColor = $BodyColor
                $ChatBox.SelectionBackColor = [System.Drawing.Color]::White
                $ChatBox.AppendText("`n")
            }
            $firstSegment = $false
            if ([string]$segment['kind'] -eq 'code') {
                $ChatBox.SelectionFont = $script:codeFont
                $ChatBox.SelectionColor = $colorCodeText
                $ChatBox.SelectionBackColor = $colorCodeBack
                $ChatBox.AppendText($segmentText)
                $ChatBox.SelectionBackColor = [System.Drawing.Color]::White
            } else {
                $textLines = $segmentText.Split("`n")
                for ($textLineIndex = 0; $textLineIndex -lt $textLines.Length; $textLineIndex++) {
                    if ($textLineIndex -gt 0) {
                        $ChatBox.SelectionFont = $bodyFont
                        $ChatBox.SelectionColor = $BodyColor
                        $ChatBox.SelectionBackColor = [System.Drawing.Color]::White
                        $ChatBox.AppendText("`n")
                    }
                    $plainLine = [string]$textLines[$textLineIndex]
                    $headingMatch = [regex]::Match($plainLine, '^(#{1,6})\s+(.+)$')
                    if ($headingMatch.Success) {
                        $ChatBox.SelectionFont = $script:chatHeadingFont
                        $ChatBox.SelectionColor = $BodyColor
                        $ChatBox.SelectionBackColor = [System.Drawing.Color]::White
                        $ChatBox.AppendText($headingMatch.Groups[2].Value)
                        continue
                    }
                    $remainingText = $plainLine
                    while ($remainingText.Length -gt 0) {
                        $tokenMatch = [regex]::Match($remainingText, '(\*\*[^*]+\*\*|`[^`]+`)')
                        if (-not $tokenMatch.Success) {
                            $ChatBox.SelectionFont = $bodyFont
                            $ChatBox.SelectionColor = $BodyColor
                            $ChatBox.SelectionBackColor = [System.Drawing.Color]::White
                            $ChatBox.AppendText($remainingText)
                            break
                        }
                        if ($tokenMatch.Index -gt 0) {
                            $ChatBox.SelectionFont = $bodyFont
                            $ChatBox.SelectionColor = $BodyColor
                            $ChatBox.SelectionBackColor = [System.Drawing.Color]::White
                            $ChatBox.AppendText($remainingText.Substring(0, $tokenMatch.Index))
                        }
                        $tokenText = $tokenMatch.Value
                        if ($tokenText.StartsWith('**')) {
                            $ChatBox.SelectionFont = $script:chatBoldFont
                            $ChatBox.SelectionColor = $BodyColor
                            $ChatBox.SelectionBackColor = [System.Drawing.Color]::White
                            $ChatBox.AppendText($tokenText.Substring(2, $tokenText.Length - 4))
                        } else {
                            $ChatBox.SelectionFont = $script:codeFont
                            $ChatBox.SelectionColor = $colorCodeText
                            $ChatBox.SelectionBackColor = $colorCodeBack
                            $ChatBox.AppendText($tokenText.Substring(1, $tokenText.Length - 2))
                            $ChatBox.SelectionBackColor = [System.Drawing.Color]::White
                        }
                        $remainingText = $remainingText.Substring($tokenMatch.Index + $tokenMatch.Length)
                    }
                }
            }
        }
    }

    # 开始一个流式回复块（先写入标题，正文随增量逐字追加）
    function Start-Agent-StreamBlock {
        param([hashtable]$Session)

        if ($null -eq $Session) { return }
        $chatBox = $Session['chatTextBox']
        if ($null -eq $chatBox -or $chatBox.IsDisposed) { return }
        $shouldScroll = (Test-ChatAtBottom -ChatBox $chatBox)
        $savedScroll = $null
        if (-not $shouldScroll -and $chatBox.IsHandleCreated) {
            try {
                $scrollPoint = [MyLLMAgentWin32API+POINT]::new()
                [void][MyLLMAgentWin32API]::SendMessage($chatBox.Handle, 0x04DD, [IntPtr]::Zero, [ref]$scrollPoint)
                $savedScroll = $scrollPoint
            } catch { $savedScroll = $null }
        }
        $chatBox.SuspendLayout()
        try {
            if ($chatBox.TextLength -gt 0) {
                $chatBox.SelectionStart = $chatBox.TextLength
                $chatBox.SelectionLength = 0
                $chatBox.AppendText("`n`n")
            }
            $chatBox.SelectionStart = $chatBox.TextLength
            $chatBox.SelectionLength = 0
            $chatBox.SelectionFont = $script:chatHeaderFont
            $chatBox.SelectionColor = $colorAssistant
            $chatBox.AppendText('Agent  ' + [DateTime]::Now.ToString('HH:mm:ss') + "`n")
            $Session['streamActive'] = $true
            $Session['streamBodyStart'] = $chatBox.TextLength
            if ($shouldScroll) {
                $chatBox.ScrollToCaret()
            } elseif ($null -ne $savedScroll -and $chatBox.IsHandleCreated) {
                try { [void][MyLLMAgentWin32API]::SendMessage($chatBox.Handle, 0x04DE, [IntPtr]::Zero, [ref]$savedScroll) } catch { }
            }
        } finally {
            $chatBox.ResumeLayout()
        }
    }

    # 追加一段流式输出文本
    function Add-Agent-StreamDelta {
        param([hashtable]$Session, [string]$Text)

        if ($null -eq $Session -or [string]::IsNullOrEmpty($Text)) { return }
        if (-not [bool]$Session['streamActive']) {
            Start-Agent-StreamBlock -Session $Session
        }
        $chatBox = $Session['chatTextBox']
        if ($null -eq $chatBox -or $chatBox.IsDisposed) { return }
        $shouldScroll = (Test-ChatAtBottom -ChatBox $chatBox)
        $savedScroll = $null
        if (-not $shouldScroll -and $chatBox.IsHandleCreated) {
            try {
                $scrollPoint = [MyLLMAgentWin32API+POINT]::new()
                [void][MyLLMAgentWin32API]::SendMessage($chatBox.Handle, 0x04DD, [IntPtr]::Zero, [ref]$scrollPoint)
                $savedScroll = $scrollPoint
            } catch { $savedScroll = $null }
        }
        $chatBox.SuspendLayout()
        try {
            $chatBox.SelectionStart = $chatBox.TextLength
            $chatBox.SelectionLength = 0
            $chatBox.SelectionFont = $script:chatBodyFont
            $chatBox.SelectionColor = $colorText
            $chatBox.SelectionBackColor = [System.Drawing.Color]::White
            $chatBox.AppendText($Text)
            if ($shouldScroll) {
                $chatBox.ScrollToCaret()
            } elseif ($null -ne $savedScroll -and $chatBox.IsHandleCreated) {
                try { [void][MyLLMAgentWin32API]::SendMessage($chatBox.Handle, 0x04DE, [IntPtr]::Zero, [ref]$savedScroll) } catch { }
            }
        } finally {
            $chatBox.ResumeLayout()
        }
    }

    # 结束流式回复块，用完整文本重新渲染 Markdown 样式
    function Complete-Agent-StreamBlock {
        param([hashtable]$Session, [string]$Content = '')

        if ($null -eq $Session -or -not [bool]$Session['streamActive']) { return }
        $chatBox = $Session['chatTextBox']
        $bodyStart = [int]$Session['streamBodyStart']
        $Session['streamActive'] = $false
        $Session['streamBodyStart'] = -1
        if ($null -eq $chatBox -or $chatBox.IsDisposed) { return }
        if ($bodyStart -lt 0 -or $bodyStart -gt $chatBox.TextLength) {
            if (-not [string]::IsNullOrEmpty($Content)) {
                $chatBox.SelectionStart = $chatBox.TextLength
                $chatBox.SelectionLength = 0
                Append-Agent-ChatBody -ChatBox $chatBox -Body $Content -BodyColor $colorText -SmallBody $false -RenderCode $true
            }
            return
        }
        $shouldScroll = (Test-ChatAtBottom -ChatBox $chatBox)
        $savedScroll = $null
        if (-not $shouldScroll -and $chatBox.IsHandleCreated) {
            try {
                $scrollPoint = [MyLLMAgentWin32API+POINT]::new()
                [void][MyLLMAgentWin32API]::SendMessage($chatBox.Handle, 0x04DD, [IntPtr]::Zero, [ref]$scrollPoint)
                $savedScroll = $scrollPoint
            } catch { $savedScroll = $null }
        }
        $chatBox.SuspendLayout()
        try {
            $wasReadOnly = $chatBox.ReadOnly
            $chatBox.ReadOnly = $false
            try {
                $chatBox.Select($bodyStart, $chatBox.TextLength - $bodyStart)
                $chatBox.SelectedText = ''
                $chatBox.SelectionStart = $chatBox.TextLength
                $chatBox.SelectionLength = 0
                if (-not [string]::IsNullOrEmpty($Content)) {
                    Append-Agent-ChatBody -ChatBox $chatBox -Body $Content -BodyColor $colorText -SmallBody $false -RenderCode $true
                }
            } finally {
                $chatBox.ReadOnly = $wasReadOnly
            }
            $chatBox.SelectionStart = $chatBox.TextLength
            $chatBox.SelectionLength = 0
            $chatBox.SelectionFont = $script:chatBodyFont
            $chatBox.SelectionColor = $colorText
            $chatBox.SelectionBackColor = [System.Drawing.Color]::White
            if ($shouldScroll) {
                $chatBox.ScrollToCaret()
            } elseif ($null -ne $savedScroll -and $chatBox.IsHandleCreated) {
                try { [void][MyLLMAgentWin32API]::SendMessage($chatBox.Handle, 0x04DE, [IntPtr]::Zero, [ref]$savedScroll) } catch { }
            }
        } finally {
            $chatBox.ResumeLayout()
        }
    }

    # 向指定会话的对话历史追加一个块；用户停留在底部时自动跟随，向上翻阅历史时保持滚动位置
    function Add-Agent-ChatBlock {
        param([hashtable]$Session, [string]$Title, [string]$Body, [System.Drawing.Color]$TitleColor, [System.Drawing.Color]$BodyColor, [bool]$SmallBody = $false, [bool]$ForceScroll = $false, [bool]$RenderCode = $false)

        if ($null -eq $Session) { return }
        $chatBox = $Session['chatTextBox']
        if ($null -eq $chatBox -or $chatBox.IsDisposed) { return }
        $shouldScroll = ($ForceScroll -or (Test-ChatAtBottom -ChatBox $chatBox))
        $savedScroll = $null
        if (-not $shouldScroll -and $chatBox.IsHandleCreated) {
            try {
                $scrollPoint = [MyLLMAgentWin32API+POINT]::new()
                [void][MyLLMAgentWin32API]::SendMessage($chatBox.Handle, 0x04DD, [IntPtr]::Zero, [ref]$scrollPoint)
                $savedScroll = $scrollPoint
            } catch { $savedScroll = $null }
        }

        $chatBox.SuspendLayout()
        try {
            if ($chatBox.TextLength -gt 0) {
                $chatBox.SelectionStart = $chatBox.TextLength
                $chatBox.SelectionLength = 0
                $chatBox.AppendText("`n`n")
            }
            $chatBox.SelectionStart = $chatBox.TextLength
            $chatBox.SelectionLength = 0
            $chatBox.SelectionFont = $script:chatHeaderFont
            $chatBox.SelectionColor = $TitleColor
            $chatBox.AppendText($Title + '  ' + [DateTime]::Now.ToString('HH:mm:ss') + "`n")
            if (-not [string]::IsNullOrEmpty($Body)) {
                $chatBox.SelectionStart = $chatBox.TextLength
                $chatBox.SelectionLength = 0
                Append-Agent-ChatBody -ChatBox $chatBox -Body $Body -BodyColor $BodyColor -SmallBody $SmallBody -RenderCode $RenderCode
            }
            $chatBox.SelectionStart = $chatBox.TextLength
            $chatBox.SelectionLength = 0
            $chatBox.SelectionFont = $script:chatBodyFont
            $chatBox.SelectionColor = $colorText
            $chatBox.SelectionBackColor = [System.Drawing.Color]::White
            if ($shouldScroll) {
                $chatBox.ScrollToCaret()
            } elseif ($null -ne $savedScroll -and $chatBox.IsHandleCreated) {
                try { [void][MyLLMAgentWin32API]::SendMessage($chatBox.Handle, 0x04DE, [IntPtr]::Zero, [ref]$savedScroll) } catch { }
            }
        } finally {
            $chatBox.ResumeLayout()
        }
    }

    # 更新指定会话的状态文字
    function Set-Agent-Status {
        param([hashtable]$Session, [string]$Text, [System.Drawing.Color]$Color)

        if ($null -eq $Session) { return }
        $Session['statusText'] = $Text
        $Session['statusColor'] = $Color
        if ([string]$Session['id'] -eq $script:activeSessionId) {
            if ($null -ne $script:statusLabel -and -not $script:statusLabel.IsDisposed) {
                $script:statusLabel.Text = $Text
                $script:statusLabel.ForeColor = $Color
            }
        }
    }

    # 空闲状态提示：显示当前会话异步子 Agent 数量
    function Update-Agent-IdleStatus {
        param([hashtable]$Session)

        if ($null -eq $Session -or [bool]$Session['busy']) { return }
        $runningCount = 0
        foreach ($jobId in @($script:agentRuntimeRegistry.Keys)) {
            $runtime = $script:agentRuntimeRegistry[$jobId]
            if ($null -eq $runtime) { continue }
            if ([string]$runtime['mode'] -eq 'sync') { continue }
            if ([string]$runtime['ownerSessionId'] -ne [string]$Session['id']) { continue }
            $isCompleted = $false
            try {
                $isCompleted = ($null -ne $runtime['asyncResult'] -and $runtime['asyncResult'].IsCompleted)
            } catch { $isCompleted = $true }
            if (-not $isCompleted) { $runningCount++ }
        }
        if ($runningCount -gt 0) {
            Set-Agent-Status -Session $Session -Text "子 Agent 运行中：$runningCount" -Color $colorNotice
        } else {
            Set-Agent-Status -Session $Session -Text '就绪' -Color $colorMuted
        }
    }

    # 更新标题栏的当前会话工作目录和接口地址信息
    function Update-Agent-HeaderInfo {
        if ($null -eq $script:subtitleLabel -or $script:subtitleLabel.IsDisposed) { return }
        $activeSession = Get-Agent-Session
        $workDirText = [string]$script:agentConfig['workingDirectory']
        if ($null -ne $activeSession -and -not [string]::IsNullOrWhiteSpace([string]$activeSession['workingDirectory'])) {
            $workDirText = [string]$activeSession['workingDirectory']
        }
        $sourceText = if ([string]$script:agentConfig['modelSource'] -eq 'auto') { '自动识别' } else { '手动配置' }
        $script:subtitleLabel.Text = "接口: $($script:activeModelConfig['baseUrl'])    [$sourceText]    工作目录: $workDirText"
    }

    # 刷新当前会话的输入区按钮与状态显示
    function Update-Agent-ActiveControls {
        $session = Get-Agent-Session
        if ($null -eq $session) { return }
        $isBusy = [bool]$session['busy']
        if ($null -ne $script:statusLabel -and -not $script:statusLabel.IsDisposed) {
            $script:statusLabel.Text = [string]$session['statusText']
            $script:statusLabel.ForeColor = $session['statusColor']
        }
        if ($null -ne $script:tokenLabel -and -not $script:tokenLabel.IsDisposed) {
            $script:tokenLabel.Text = 'Token: ' + ([int64]$session['tokenTotal']).ToString('N0')
        }
        if ($null -ne $script:sendButton -and -not $script:sendButton.IsDisposed) {
            $script:sendButton.Text = if ($isBusy) { '加入队列' } else { '发送' }
        }
        if ($null -ne $script:stopButton -and -not $script:stopButton.IsDisposed) {
            $script:stopButton.Enabled = $isBusy
            if ($isBusy) {
                $script:stopButton.BackColor = $colorStop
                $script:stopButton.ForeColor = [System.Drawing.Color]::White
            } else {
                $script:stopButton.BackColor = $colorPanel
                $script:stopButton.ForeColor = $colorMuted
            }
        }
        Update-Agent-HeaderInfo
    }

    # 更新页签标题、忙碌标记和宽度
    function Update-Agent-TabHeader {
        param([hashtable]$Session)

        if ($null -eq $Session) { return }
        $titleLabel = $Session['tabTitleLabel']
        $tabPanel = $Session['tabPanel']
        if ($null -eq $titleLabel -or $titleLabel.IsDisposed -or $null -eq $tabPanel -or $tabPanel.IsDisposed) { return }
        $isActive = ([string]$Session['id'] -eq $script:activeSessionId)
        $isBusy = [bool]$Session['busy']
        $queueCount = $Session['pendingQueue'].Count
        $shownTitle = [string]$Session['title']
        if ($isBusy) { $shownTitle = '● ' + $shownTitle }
        if ($queueCount -gt 0) { $shownTitle += " ($queueCount)" }
        $titleLabel.Text = $shownTitle
        $titleLabel.Font = if ($isActive -or $isBusy) { $script:tabFontBold } else { $script:tabFont }
        if ($isActive) {
            $titleLabel.ForeColor = $colorText
        } elseif ($isBusy) {
            $titleLabel.ForeColor = $colorAccent
        } else {
            $titleLabel.ForeColor = $colorMuted
        }
        $measured = [System.Windows.Forms.TextRenderer]::MeasureText($shownTitle, $titleLabel.Font)
        $tabWidth = $measured.Width + 40
        if ($tabWidth -lt 96) { $tabWidth = 96 }
        if ($tabWidth -gt 220) { $tabWidth = 220 }
        $tabPanel.Width = $tabWidth
        $tabPanel.BackColor = if ($isActive) { [System.Drawing.Color]::White } else { $colorPanel }
        $tabPanel.Invalidate()
    }

    # 创建队列行操作按钮
    function New-Agent-QueueActionButton {
        param([string]$Text, [System.Drawing.Color]$ForeColor, $ButtonTag)

        $button = [System.Windows.Forms.Button]::new()
        $button.Text = $Text
        $button.Tag = $ButtonTag
        $button.Font = $smallFont
        $button.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $button.FlatAppearance.BorderSize = 0
        $button.FlatAppearance.MouseOverBackColor = $colorButtonHover
        $button.FlatAppearance.MouseDownBackColor = $colorButtonDown
        $button.BackColor = $colorQueueItem
        $button.ForeColor = $ForeColor
        $button.Dock = [System.Windows.Forms.DockStyle]::Fill
        $button.Margin = [System.Windows.Forms.Padding]::new(1, 3, 1, 3)
        return $button
    }

    # 刷新当前会话的消息队列显示
    function Update-Agent-QueuePanel {
        $panel = $script:queuePanel
        if ($null -eq $panel -or $panel.IsDisposed) { return }
        $panel.SuspendLayout()
        try {
            $panel.Controls.Clear()
            $panel.RowStyles.Clear()
            $panel.ColumnStyles.Clear()
            $panel.ColumnCount = 1
            $panel.RowCount = 0
            [void]$panel.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))

            $session = Get-Agent-Session
            if ($null -eq $session) { return }
            $queueItems = @($session['pendingQueue'].ToArray())
            if ($queueItems.Count -eq 0) { $panel.RowCount = 0; return }

            for ($queueIndex = 0; $queueIndex -lt $queueItems.Count; $queueIndex++) {
                $queueItem = $queueItems[$queueIndex]
                $itemId = [string]$queueItem['id']
                $rowLayout = [System.Windows.Forms.TableLayoutPanel]::new()
                $rowLayout.Dock = [System.Windows.Forms.DockStyle]::Fill
                $rowLayout.BackColor = $colorQueueItem
                $rowLayout.Margin = [System.Windows.Forms.Padding]::new(0, 2, 0, 2)
                $rowLayout.ColumnCount = 5
                $rowLayout.RowCount = 1
                [void]$rowLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Absolute, 34))
                [void]$rowLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
                [void]$rowLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Absolute, 54))
                [void]$rowLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Absolute, 54))
                [void]$rowLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Absolute, 54))
                [void]$rowLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))

                $indexLabel = [System.Windows.Forms.Label]::new()
                $indexLabel.Text = "#$($queueIndex + 1)"
                $indexLabel.Font = $smallFont
                $indexLabel.ForeColor = $colorMuted
                $indexLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
                $indexLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
                $indexLabel.Margin = [System.Windows.Forms.Padding]::Empty
                $rowLayout.Controls.Add($indexLabel, 0, 0)

                $itemTextLabel = [System.Windows.Forms.Label]::new()
                $itemTextLabel.Text = Get-CompactText -Text ([string]$queueItem['text']) -MaxLength 160
                $itemTextLabel.Font = $smallFont
                $itemTextLabel.ForeColor = $colorText
                $itemTextLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
                $itemTextLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
                $itemTextLabel.AutoEllipsis = $true
                $itemTextLabel.Margin = [System.Windows.Forms.Padding]::new(4, 0, 4, 0)
                $rowLayout.Controls.Add($itemTextLabel, 1, 0)

                $buttonTag = @{ sessionId = [string]$session['id']; itemId = $itemId }

                $frontActionText = if ([bool]$session['busy']) { '插队' } else { '发送' }
                $frontButton = New-Agent-QueueActionButton -Text $frontActionText -ForeColor $colorAccentDark -ButtonTag $buttonTag
                $frontButton.Add_Click({
                    param($EventSender, $EventArgs)
                    $info = $EventSender.Tag
                    $targetSession = Get-Agent-Session -SessionId ([string]$info['sessionId'])
                    if ($null -ne $targetSession) {
                        Move-Agent-QueueItemToFront -Session $targetSession -ItemId ([string]$info['itemId'])
                    }
                })
                $rowLayout.Controls.Add($frontButton, 2, 0)

                $editButton = New-Agent-QueueActionButton -Text '编辑' -ForeColor $colorText -ButtonTag $buttonTag
                $editButton.Add_Click({
                    param($EventSender, $EventArgs)
                    $info = $EventSender.Tag
                    $targetSession = Get-Agent-Session -SessionId ([string]$info['sessionId'])
                    if ($null -eq $targetSession) { return }
                    $itemId = [string]$info['itemId']
                    $targetItem = $null
                    foreach ($queueEntry in @($targetSession['pendingQueue'].ToArray())) {
                        if ([string]$queueEntry['id'] -eq $itemId) { $targetItem = $queueEntry; break }
                    }
                    if ($null -eq $targetItem) { return }
                    $editedText = Show-Agent-EditDialog -Text ([string]$targetItem['text']) -Owner $script:mainForm
                    if ($null -eq $editedText) { return }
                    $editedText = $editedText.Trim()
                    if ([string]::IsNullOrWhiteSpace($editedText)) {
                        [System.Windows.Forms.MessageBox]::Show($script:mainForm, '消息内容不能为空。', '编辑队列消息', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
                        return
                    }
                    $targetItem['text'] = $editedText
                    Update-Agent-QueuePanel
                })
                $rowLayout.Controls.Add($editButton, 3, 0)

                $abandonButton = New-Agent-QueueActionButton -Text '放弃' -ForeColor $colorError -ButtonTag $buttonTag
                $abandonButton.Add_Click({
                    param($EventSender, $EventArgs)
                    $info = $EventSender.Tag
                    $targetSession = Get-Agent-Session -SessionId ([string]$info['sessionId'])
                    if ($null -ne $targetSession) {
                        Remove-Agent-QueueItem -Session $targetSession -ItemId ([string]$info['itemId'])
                    }
                })
                $rowLayout.Controls.Add($abandonButton, 4, 0)

                [void]$panel.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 36))
                $panel.RowCount = $queueIndex + 1
                $panel.Controls.Add($rowLayout, 0, $queueIndex)
            }
        } finally {
            $panel.ResumeLayout()
        }
    }

    # 切换当前激活的页签
    function Select-Agent-Session {
        param([string]$SessionId)

        $session = Get-Agent-Session -SessionId $SessionId
        if ($null -eq $session) { return }
        $previousSessionId = $script:activeSessionId
        $switchedSession = (-not [string]::IsNullOrEmpty($previousSessionId) -and $previousSessionId -ne [string]$session['id'])
        if ($switchedSession -and $null -ne $script:inputTextBox -and -not $script:inputTextBox.IsDisposed) {
            $previousSession = Get-Agent-Session -SessionId $previousSessionId
            if ($null -ne $previousSession) {
                $previousSession['draft'] = [string]$script:inputTextBox.Text
            }
        }
        $script:activeSessionId = [string]$session['id']
        foreach ($id in @($script:sessionOrder.ToArray())) {
            $itemSession = $script:sessions[$id]
            if ($null -eq $itemSession) { continue }
            $chatBox = $itemSession['chatTextBox']
            if ($null -ne $chatBox -and -not $chatBox.IsDisposed) {
                $chatBox.Visible = ($id -eq $script:activeSessionId)
            }
            Update-Agent-TabHeader -Session $itemSession
        }
        $activeBox = $session['chatTextBox']
        if ($null -ne $activeBox -and -not $activeBox.IsDisposed) {
            $activeBox.Visible = $true
            $activeBox.BringToFront()
        }
        $tabPanel = $session['tabPanel']
        if ($null -ne $tabPanel -and -not $tabPanel.IsDisposed -and $null -ne $script:tabFlow) {
            try { $script:tabFlow.ScrollControlIntoView($tabPanel) } catch { }
        }
        if ($switchedSession -and $null -ne $script:inputTextBox -and -not $script:inputTextBox.IsDisposed) {
            $draftText = [string]$session['draft']
            $script:inputTextBox.Text = $draftText
            $script:inputTextBox.SelectionStart = $draftText.Length
        }
        Update-Agent-QueuePanel
        Update-Agent-ActiveControls
    }

    # 新建一个页签会话
    function New-Agent-Session {
        param([switch]$Select)

        $sessionId = 'session-' + [Guid]::NewGuid().ToString('N').Substring(0, 10)
        $sessionNumber = $script:nextSessionNumber
        $script:nextSessionNumber++
        $session = @{
            id = $sessionId
            title = "新对话 $sessionNumber"
            hasDefaultTitle = $true
            history = @()
            busy = $false
            powerShell = $null
            runspace = $null
            asyncResult = $null
            eventQueue = $null
            activeTurnId = ''
            pendingQueue = New-Object System.Collections.Generic.List[object]
            pendingSubAgentMessages = New-Object System.Collections.Generic.List[string]
            statusText = '就绪'
            statusColor = $colorMuted
            tokenPrompt = [int64]0
            tokenCompletion = [int64]0
            tokenTotal = [int64]0
            workingDirectory = [string]$script:agentConfig['workingDirectory']
            customWorkingDirectory = $false
            draft = ''
            streamActive = $false
            streamBodyStart = -1
            chatTextBox = $null
            tabPanel = $null
            tabTitleLabel = $null
            tabCloseLabel = $null
        }

        # 对话历史框
        $chatBox = [System.Windows.Forms.RichTextBox]::new()
        $chatBox.ReadOnly = $true
        $chatBox.BorderStyle = [System.Windows.Forms.BorderStyle]::None
        $chatBox.BackColor = [System.Drawing.Color]::White
        $chatBox.ForeColor = $colorText
        $chatBox.Font = $mainFont
        $chatBox.Dock = [System.Windows.Forms.DockStyle]::Fill
        $chatBox.ScrollBars = [System.Windows.Forms.RichTextBoxScrollBars]::Vertical
        $chatBox.WordWrap = $true
        $chatBox.DetectUrls = $true
        $chatBox.HideSelection = $false
        $chatBox.ShortcutsEnabled = $true
        $chatBox.Visible = $false
        $chatBox.Tag = $sessionId
        $chatBox.Add_LinkClicked({
            param($EventSender, $LinkClickedEventArgs)
            if ($LinkClickedEventArgs.LinkText -match '^https?://') {
                try { Start-Process $LinkClickedEventArgs.LinkText } catch { }
            }
        })

        # 每个对话历史框独立的右键菜单
        $chatContextMenu = [System.Windows.Forms.ContextMenuStrip]::new()
        $copySelectedItem = [System.Windows.Forms.ToolStripMenuItem]::new()
        $copySelectedItem.Text = '复制选中'
        $copySelectedItem.Tag = $chatBox
        $copySelectedItem.Add_Click({
            param($EventSender, $EventArgs)
            $targetBox = $EventSender.Tag
            if ($null -ne $targetBox -and -not $targetBox.IsDisposed -and $targetBox.SelectedText.Length -gt 0) {
                try { [System.Windows.Forms.Clipboard]::SetText($targetBox.SelectedText) } catch { }
            }
        })
        $copyAllItem = [System.Windows.Forms.ToolStripMenuItem]::new()
        $copyAllItem.Text = '复制全部'
        $copyAllItem.Tag = $chatBox
        $copyAllItem.Add_Click({
            param($EventSender, $EventArgs)
            $targetBox = $EventSender.Tag
            if ($null -ne $targetBox -and -not $targetBox.IsDisposed -and $targetBox.TextLength -gt 0) {
                try { [System.Windows.Forms.Clipboard]::SetText($targetBox.Text) } catch { }
            }
        })
        $exportChatItem = [System.Windows.Forms.ToolStripMenuItem]::new()
        $exportChatItem.Text = '导出当前对话...'
        $exportChatItem.Tag = $sessionId
        $exportChatItem.Add_Click({
            param($EventSender, $EventArgs)
            Export-Agent-SessionChat -SessionId ([string]$EventSender.Tag)
        })
        $clearChatItem = [System.Windows.Forms.ToolStripMenuItem]::new()
        $clearChatItem.Text = '清空当前对话...'
        $clearChatItem.Tag = $sessionId
        $clearChatItem.Add_Click({
            param($EventSender, $EventArgs)
            Clear-Agent-SessionChat -SessionId ([string]$EventSender.Tag)
        })
        $chatContextMenu.Items.Add($copySelectedItem) | Out-Null
        $chatContextMenu.Items.Add($copyAllItem) | Out-Null
        $chatContextMenu.Items.Add([System.Windows.Forms.ToolStripSeparator]::new()) | Out-Null
        $chatContextMenu.Items.Add($exportChatItem) | Out-Null
        $chatContextMenu.Items.Add([System.Windows.Forms.ToolStripSeparator]::new()) | Out-Null
        $chatContextMenu.Items.Add($clearChatItem) | Out-Null
        $chatContextMenu.Add_Opening({
            param($EventSender, $CancelEventArgs)
            $targetBox = $EventSender.SourceControl
            if ($null -ne $targetBox) {
                $EventSender.Items[0].Enabled = ($targetBox.SelectedText.Length -gt 0)
                $EventSender.Items[1].Enabled = ($targetBox.TextLength -gt 0)
                $EventSender.Items[3].Enabled = ($targetBox.TextLength -gt 0)
                $targetSession = Get-Agent-Session -SessionId ([string]$targetBox.Tag)
                $canClear = ($targetBox.TextLength -gt 0 -and $null -ne $targetSession -and -not [bool]$targetSession['busy'])
                $EventSender.Items[5].Enabled = $canClear
            }
        })
        $chatBox.ContextMenuStrip = $chatContextMenu
        $session['chatTextBox'] = $chatBox
        if ($null -ne $script:chatCard -and -not $script:chatCard.IsDisposed) {
            $script:chatCard.Controls.Add($chatBox)
        }

        # 页签标题条
        $tabPanel = [System.Windows.Forms.Panel]::new()
        $tabPanel.Tag = $sessionId
        $tabPanel.Height = 30
        $tabPanel.Width = 140
        $tabPanel.Margin = [System.Windows.Forms.Padding]::new(0, 5, 4, 0)
        $tabPanel.BackColor = $colorPanel
        $tabPanel.ContextMenuStrip = $script:tabContextMenu
        $tabPanel.Add_Paint({
            param($EventSender, $PaintEventArgs)
            $isActiveTab = ([string]$EventSender.Tag -eq $script:activeSessionId)
            if ($isActiveTab) {
                $accentPen = [System.Drawing.Pen]::new($colorAccent, 2)
                try {
                    $PaintEventArgs.Graphics.DrawLine($accentPen, 0, $EventSender.ClientSize.Height - 1, $EventSender.ClientSize.Width, $EventSender.ClientSize.Height - 1)
                } finally {
                    $accentPen.Dispose()
                }
            } else {
                $borderPen = [System.Drawing.Pen]::new($colorBorder, 1)
                try {
                    $PaintEventArgs.Graphics.DrawLine($borderPen, 0, $EventSender.ClientSize.Height - 1, $EventSender.ClientSize.Width, $EventSender.ClientSize.Height - 1)
                } finally {
                    $borderPen.Dispose()
                }
            }
        })
        $tabPanel.Add_Click({
            param($EventSender, $EventArgs)
            Select-Agent-Session -SessionId ([string]$EventSender.Tag)
        })

        $tabLayout = [System.Windows.Forms.TableLayoutPanel]::new()
        $tabLayout.Dock = [System.Windows.Forms.DockStyle]::Fill
        $tabLayout.ColumnCount = 2
        $tabLayout.RowCount = 1
        [void]$tabLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
        [void]$tabLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Absolute, 24))
        [void]$tabLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
        $tabLayout.Margin = [System.Windows.Forms.Padding]::Empty
        $tabPanel.Controls.Add($tabLayout)

        $tabTitleLabel = [System.Windows.Forms.Label]::new()
        $tabTitleLabel.Tag = $sessionId
        $tabTitleLabel.Text = [string]$session['title']
        $tabTitleLabel.Font = $script:tabFont
        $tabTitleLabel.ForeColor = $colorMuted
        $tabTitleLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
        $tabTitleLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
        $tabTitleLabel.AutoEllipsis = $true
        $tabTitleLabel.Padding = [System.Windows.Forms.Padding]::new(10, 0, 2, 0)
        $tabTitleLabel.Margin = [System.Windows.Forms.Padding]::Empty
        $tabTitleLabel.Cursor = [System.Windows.Forms.Cursors]::Hand
        $tabTitleLabel.ContextMenuStrip = $script:tabContextMenu
        $tabTitleLabel.Add_Click({
            param($EventSender, $EventArgs)
            Select-Agent-Session -SessionId ([string]$EventSender.Tag)
        })
        $tabTitleLabel.Add_DoubleClick({
            param($EventSender, $EventArgs)
            Rename-Agent-Session -SessionId ([string]$EventSender.Tag)
        })
        $tabLayout.Controls.Add($tabTitleLabel, 0, 0)

        $tabCloseLabel = [System.Windows.Forms.Label]::new()
        $tabCloseLabel.Tag = $sessionId
        $tabCloseLabel.Text = '×'
        $tabCloseLabel.Font = $script:tabCloseFont
        $tabCloseLabel.ForeColor = $colorMuted
        $tabCloseLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
        $tabCloseLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
        $tabCloseLabel.Margin = [System.Windows.Forms.Padding]::Empty
        $tabCloseLabel.Cursor = [System.Windows.Forms.Cursors]::Hand
        $tabCloseLabel.ContextMenuStrip = $script:tabContextMenu
        $tabCloseLabel.Add_MouseEnter({
            param($EventSender, $EventArgs)
            if (-not $EventSender.IsDisposed) { $EventSender.ForeColor = $colorError }
        })
        $tabCloseLabel.Add_MouseLeave({
            param($EventSender, $EventArgs)
            if (-not $EventSender.IsDisposed) { $EventSender.ForeColor = $colorMuted }
        })
        $tabCloseLabel.Add_Click({
            param($EventSender, $EventArgs)
            Close-Agent-Session -SessionId ([string]$EventSender.Tag)
        })
        $tabLayout.Controls.Add($tabCloseLabel, 1, 0)

        $session['tabPanel'] = $tabPanel
        $session['tabTitleLabel'] = $tabTitleLabel
        $session['tabCloseLabel'] = $tabCloseLabel

        $script:sessions[$sessionId] = $session
        $script:sessionOrder.Add($sessionId)
        if ($null -ne $script:tabFlow -and -not $script:tabFlow.IsDisposed) {
            $script:tabFlow.Controls.Add($tabPanel)
            if ($null -ne $script:newTabButton -and -not $script:newTabButton.IsDisposed) {
                $script:tabFlow.Controls.SetChildIndex($script:newTabButton, $script:tabFlow.Controls.Count - 1)
            }
            try { $script:tabFlow.ScrollControlIntoView($tabPanel) } catch { }
        }

        Add-Agent-Welcome -Session $session
        if ($Select -or [string]::IsNullOrEmpty($script:activeSessionId)) {
            Select-Agent-Session -SessionId $sessionId
        } else {
            Update-Agent-TabHeader -Session $session
        }
        return $session
    }

    # 弹出文件夹选择框
    function Select-Agent-Folder {
        param([string]$InitialPath, [string]$Title = '选择工作目录', [System.Windows.Forms.Form]$Owner = $null)

        $folderDialog = [System.Windows.Forms.FolderBrowserDialog]::new()
        try {
            $folderDialog.Description = $Title
            $folderDialog.ShowNewFolderButton = $true
            if (-not [string]::IsNullOrWhiteSpace($InitialPath) -and [System.IO.Directory]::Exists($InitialPath)) {
                $folderDialog.SelectedPath = $InitialPath
            }
            $dialogOwner = $Owner
            if ($null -eq $dialogOwner) { $dialogOwner = $script:mainForm }
            if ($folderDialog.ShowDialog($dialogOwner) -eq [System.Windows.Forms.DialogResult]::OK) {
                return [string]$folderDialog.SelectedPath
            }
            return ''
        } finally {
            $folderDialog.Dispose()
        }
    }

    # 设置指定会话的工作目录；ResetDefault 时恢复为全局默认工作目录
    function Set-Agent-SessionWorkingDirectory {
        param([string]$SessionId, [string]$Path = '', [switch]$ResetDefault)

        $targetSession = Get-Agent-Session -SessionId $SessionId
        if ($null -eq $targetSession) { return }
        if ($ResetDefault) {
            $newDir = [string]$script:agentConfig['workingDirectory']
            $targetSession['customWorkingDirectory'] = $false
            $suffixText = '（全局默认）'
        } else {
            $newDir = [System.Environment]::ExpandEnvironmentVariables([string]$Path)
            if ([string]::IsNullOrWhiteSpace($newDir) -or -not [System.IO.Directory]::Exists($newDir)) {
                [System.Windows.Forms.MessageBox]::Show($script:mainForm, "工作目录不存在: $newDir", '设置工作目录', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
                return
            }
            try { $newDir = [System.IO.Path]::GetFullPath($newDir) } catch { }
            $targetSession['customWorkingDirectory'] = $true
            $suffixText = '（当前会话）'
        }
        $targetSession['workingDirectory'] = $newDir
        Update-Agent-HeaderInfo
        Add-Agent-ChatBlock -Session $targetSession -Title '系统' -Body ("工作目录已设置为: $newDir $suffixText") -TitleColor $colorMuted -BodyColor $colorText -ForceScroll $true
    }

    # 会话工作目录设置对话框
    function Show-Agent-SessionDirDialog {
        param([string]$SessionId)

        $targetSession = Get-Agent-Session -SessionId $SessionId
        if ($null -eq $targetSession) { return }

        $dialog = [System.Windows.Forms.Form]::new()
        $dialog.Text = '设置会话工作目录'
        $dialog.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
        $dialog.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
        $dialog.MaximizeBox = $false
        $dialog.MinimizeBox = $false
        $dialog.ShowInTaskbar = $false
        $dialog.ShowIcon = $false
        $dialog.ClientSize = [System.Drawing.Size]::new(620, 210)
        $dialog.Font = $mainFont
        $dialog.BackColor = $colorBackground

        $layout = [System.Windows.Forms.TableLayoutPanel]::new()
        $layout.Dock = [System.Windows.Forms.DockStyle]::Fill
        $layout.Padding = [System.Windows.Forms.Padding]::new(16, 14, 16, 12)
        $layout.ColumnCount = 1
        $layout.RowCount = 4
        [void]$layout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
        [void]$layout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 30))
        [void]$layout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 42))
        [void]$layout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
        [void]$layout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 46))
        $dialog.Controls.Add($layout)

        $hintLabel = [System.Windows.Forms.Label]::new()
        $hintLabel.Text = "对话「$($targetSession['title'])」的工作目录（全局默认: $($script:agentConfig['workingDirectory'])）"
        $hintLabel.Font = $smallFont
        $hintLabel.ForeColor = $colorMuted
        $hintLabel.AutoSize = $false
        $hintLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
        $hintLabel.AutoEllipsis = $true
        $hintLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
        $hintLabel.Margin = [System.Windows.Forms.Padding]::Empty
        $layout.Controls.Add($hintLabel, 0, 0)

        $pathPanel = [System.Windows.Forms.TableLayoutPanel]::new()
        $pathPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
        $pathPanel.ColumnCount = 2
        $pathPanel.RowCount = 1
        [void]$pathPanel.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
        [void]$pathPanel.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Absolute, 88))
        [void]$pathPanel.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
        $pathPanel.Margin = [System.Windows.Forms.Padding]::new(0, 2, 0, 2)
        $layout.Controls.Add($pathPanel, 0, 1)

        $pathTextBox = [System.Windows.Forms.TextBox]::new()
        $pathTextBox.Text = [string]$targetSession['workingDirectory']
        $pathTextBox.Dock = [System.Windows.Forms.DockStyle]::Fill
        $pathTextBox.Margin = [System.Windows.Forms.Padding]::new(0, 5, 8, 5)
        $pathTextBox.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
        $pathPanel.Controls.Add($pathTextBox, 0, 0)

        $browseButton = [System.Windows.Forms.Button]::new()
        $browseButton.Text = '浏览'
        $browseButton.Dock = [System.Windows.Forms.DockStyle]::Fill
        $browseButton.Margin = [System.Windows.Forms.Padding]::new(0, 4, 0, 4)
        $browseButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $browseButton.BackColor = $colorPanel
        $browseButton.FlatAppearance.BorderSize = 1
        $browseButton.FlatAppearance.MouseOverBackColor = $colorButtonHover
        $browseButton.FlatAppearance.MouseDownBackColor = $colorButtonDown
        $pathPanel.Controls.Add($browseButton, 1, 0)

        $infoLabel = [System.Windows.Forms.Label]::new()
        $infoLabel.Text = '支持直接输入路径或点击浏览选择文件夹；仅影响当前对话的 Agent 工作目录，不影响全局默认值。'
        $infoLabel.Font = $smallFont
        $infoLabel.ForeColor = $colorMuted
        $infoLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
        $infoLabel.AutoSize = $false
        $infoLabel.TextAlign = [System.Drawing.ContentAlignment]::TopLeft
        $infoLabel.Margin = [System.Windows.Forms.Padding]::new(0, 4, 0, 0)
        $layout.Controls.Add($infoLabel, 0, 2)

        $buttonPanel = [System.Windows.Forms.FlowLayoutPanel]::new()
        $buttonPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
        $buttonPanel.FlowDirection = [System.Windows.Forms.FlowDirection]::RightToLeft
        $buttonPanel.WrapContents = $false
        $buttonPanel.Padding = [System.Windows.Forms.Padding]::new(0, 8, 0, 0)
        $layout.Controls.Add($buttonPanel, 0, 3)

        $cancelButton = [System.Windows.Forms.Button]::new()
        $cancelButton.Text = '取消'
        $cancelButton.Size = [System.Drawing.Size]::new(88, 32)
        $cancelButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $cancelButton.BackColor = $colorPanel
        $cancelButton.FlatAppearance.BorderSize = 1
        $cancelButton.FlatAppearance.MouseOverBackColor = $colorButtonHover
        $cancelButton.FlatAppearance.MouseDownBackColor = $colorButtonDown
        $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
        $buttonPanel.Controls.Add($cancelButton)

        $saveButton = [System.Windows.Forms.Button]::new()
        $saveButton.Text = '保存'
        $saveButton.Size = [System.Drawing.Size]::new(88, 32)
        $saveButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $saveButton.BackColor = $colorAccent
        $saveButton.ForeColor = [System.Drawing.Color]::White
        $saveButton.FlatAppearance.BorderSize = 0
        $saveButton.FlatAppearance.MouseOverBackColor = $colorAccentDark
        $saveButton.FlatAppearance.MouseDownBackColor = $colorAccentDarker
        $buttonPanel.Controls.Add($saveButton)

        $defaultButton = [System.Windows.Forms.Button]::new()
        $defaultButton.Text = '使用全局默认'
        $defaultButton.Size = [System.Drawing.Size]::new(110, 32)
        $defaultButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $defaultButton.BackColor = $colorPanel
        $defaultButton.FlatAppearance.BorderSize = 1
        $defaultButton.FlatAppearance.MouseOverBackColor = $colorButtonHover
        $defaultButton.FlatAppearance.MouseDownBackColor = $colorButtonDown
        $buttonPanel.Controls.Add($defaultButton)

        $defaultButton.Tag = $pathTextBox
        $defaultButton.Add_Click({
            param($EventSender, $EventArgs)
            $targetBox = $EventSender.Tag
            if ($null -ne $targetBox -and -not $targetBox.IsDisposed) {
                $targetBox.Text = [string]$script:agentConfig['workingDirectory']
                $targetBox.Focus()
            }
        })
        $browseButton.Tag = $pathTextBox
        $browseButton.Add_Click({
            param($EventSender, $EventArgs)
            $targetBox = $EventSender.Tag
            if ($null -eq $targetBox -or $targetBox.IsDisposed) { return }
            $selectedPath = Select-Agent-Folder -InitialPath $targetBox.Text -Title '选择当前对话的工作目录' -Owner $EventSender.FindForm()
            if (-not [string]::IsNullOrWhiteSpace($selectedPath)) { $targetBox.Text = $selectedPath }
        })
        $saveButton.Tag = @{ sessionId = $SessionId; textBox = $pathTextBox; dialog = $dialog }
        $saveButton.Add_Click({
            param($EventSender, $EventArgs)
            $uiContext = $EventSender.Tag
            if ($null -eq $uiContext) { return }
            $pathTextBox = $uiContext['textBox']
            $dialog = $uiContext['dialog']
            $newPath = [System.Environment]::ExpandEnvironmentVariables($pathTextBox.Text.Trim())
            if ([string]::IsNullOrWhiteSpace($newPath) -or -not [System.IO.Directory]::Exists($newPath)) {
                [System.Windows.Forms.MessageBox]::Show($dialog, "工作目录不存在: $newPath", '设置会话工作目录', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
                $pathTextBox.Focus()
                return
            }
            Set-Agent-SessionWorkingDirectory -SessionId ([string]$uiContext['sessionId']) -Path $newPath
            $dialog.DialogResult = [System.Windows.Forms.DialogResult]::OK
            $dialog.Close()
        })

        $dialog.AcceptButton = $saveButton
        $dialog.CancelButton = $cancelButton
        try {
            [void]$dialog.ShowDialog($script:mainForm)
        } finally {
            try { $dialog.Dispose() } catch { }
        }
    }

    # 为指定会话选择工作目录
    function Open-Agent-SessionWorkingDirectoryDialog {
        param([string]$SessionId)

        $targetSession = Get-Agent-Session -SessionId $SessionId
        if ($null -eq $targetSession) { return }
        Show-Agent-SessionDirDialog -SessionId $SessionId
    }

    # 重命名指定页签
    function Rename-Agent-Session {
        param([string]$SessionId)

        $targetSession = Get-Agent-Session -SessionId $SessionId
        if ($null -eq $targetSession) { return }
        $newTitleText = Show-Agent-EditDialog -Text ([string]$targetSession['title']) -Owner $script:mainForm -DialogTitle '重命名对话' -DialogHeight 190
        if ($null -eq $newTitleText) { return }
        $newTitleText = Get-CompactText -Text $newTitleText -MaxLength 40
        if ([string]::IsNullOrWhiteSpace($newTitleText) -or $newTitleText -eq [string]$targetSession['title']) { return }
        $targetSession['title'] = $newTitleText
        $targetSession['hasDefaultTitle'] = $false
        Update-Agent-TabHeader -Session $targetSession
    }

    # 清空指定对话的聊天记录和上下文
    function Clear-Agent-SessionChat {
        param([string]$SessionId)

        $targetSession = Get-Agent-Session -SessionId $SessionId
        if ($null -eq $targetSession) { return }
        if ([bool]$targetSession['busy'] -or $null -ne $targetSession['powerShell']) {
            [System.Windows.Forms.MessageBox]::Show($script:mainForm, '当前对话仍在运行，请先停止后再清空。', '清空当前对话', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
            return
        }
        $answer = [System.Windows.Forms.MessageBox]::Show($script:mainForm, "确定清空对话「$($targetSession['title'])」的聊天记录、上下文和待发送队列吗？", '清空当前对话', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
        if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        $targetSession['history'] = @()
        $targetSession['pendingSubAgentMessages'].Clear()
        $targetSession['pendingQueue'].Clear()
        $targetSession['tokenPrompt'] = [int64]0
        $targetSession['tokenCompletion'] = [int64]0
        $targetSession['tokenTotal'] = [int64]0
        $targetBox = $targetSession['chatTextBox']
        if ($null -ne $targetBox -and -not $targetBox.IsDisposed) { $targetBox.Clear() }
        Add-Agent-Welcome -Session $targetSession
        Update-Agent-TabHeader -Session $targetSession
        Set-Agent-Status -Session $targetSession -Text '就绪' -Color $colorMuted
        if ([string]$targetSession['id'] -eq $script:activeSessionId) {
            Update-Agent-QueuePanel
            Update-Agent-ActiveControls
        }
    }

    # 判断会话及其子 Agent 是否仍有后台任务
    function Test-Agent-SessionHasWork {
        param([hashtable]$Session)

        if ($null -eq $Session) { return $false }
        if ([bool]$Session['busy'] -or $null -ne $Session['powerShell']) { return $true }
        $sessionId = [string]$Session['id']
        foreach ($jobId in @($script:agentRuntimeRegistry.Keys)) {
            $runtime = $script:agentRuntimeRegistry[$jobId]
            if ($null -ne $runtime -and [string]$runtime['ownerSessionId'] -eq $sessionId) { return $true }
        }
        return $false
    }

    # 关闭除指定页签外的其他页签
    function Close-Other-Agent-Sessions {
        param([string]$SessionId)

        $keepSession = Get-Agent-Session -SessionId $SessionId
        if ($null -eq $keepSession) { return }
        $otherIds = @($script:sessionOrder.ToArray() | Where-Object { $_ -ne $SessionId })
        if ($otherIds.Count -eq 0) { return }
        $hasBusyOther = $false
        foreach ($otherId in $otherIds) {
            if (Test-Agent-SessionHasWork -Session (Get-Agent-Session -SessionId ([string]$otherId))) {
                $hasBusyOther = $true
                break
            }
        }
        if ($hasBusyOther) {
            $answer = [System.Windows.Forms.MessageBox]::Show($script:mainForm, '其他对话仍有运行中的任务，确定停止并关闭其他页签吗？', '关闭其他页签', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
            if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        }
        foreach ($otherId in $otherIds) {
            $otherSession = Get-Agent-Session -SessionId ([string]$otherId)
            if ($null -eq $otherSession) { continue }
            if ([bool]$otherSession['busy'] -or $null -ne $otherSession['powerShell']) {
                Stop-Agent-Turn -Session $otherSession -Silent
            }
            Close-Agent-Session -SessionId ([string]$otherId) -SkipConfirm
        }
        Select-Agent-Session -SessionId $SessionId
        if ($null -ne $script:inputTextBox -and -not $script:inputTextBox.IsDisposed) { $script:inputTextBox.Focus() }
    }

    # 关闭全部页签并新建一个空对话
    function Close-All-Agent-Sessions {
        $allIds = @($script:sessionOrder.ToArray())
        if ($allIds.Count -eq 0) { return }
        $hasBusy = ($script:agentRuntimeRegistry.Count -gt 0)
        if (-not $hasBusy) {
            foreach ($sessionId in $allIds) {
                if (Test-Agent-SessionHasWork -Session (Get-Agent-Session -SessionId ([string]$sessionId))) {
                    $hasBusy = $true
                    break
                }
            }
        }
        if ($hasBusy) {
            $answer = [System.Windows.Forms.MessageBox]::Show($script:mainForm, '所有对话中仍有运行中的任务，确定停止并关闭全部页签吗？', '关闭全部页签', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
            if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        }
        foreach ($sessionId in $allIds) {
            $targetSession = Get-Agent-Session -SessionId ([string]$sessionId)
            if ($null -eq $targetSession) { continue }
            if ([bool]$targetSession['busy'] -or $null -ne $targetSession['powerShell']) {
                Stop-Agent-Turn -Session $targetSession -Silent
            }
            Close-Agent-Session -SessionId ([string]$sessionId) -SkipConfirm
        }
        if ($null -ne $script:inputTextBox -and -not $script:inputTextBox.IsDisposed) { $script:inputTextBox.Focus() }
    }

    # 关闭一个页签会话
    function Close-Agent-Session {
        param([string]$SessionId, [switch]$SkipConfirm)

        $session = Get-Agent-Session -SessionId $SessionId
        if ($null -eq $session) { return }
        if (-not $SkipConfirm -and ([bool]$session['busy'] -or $null -ne $session['powerShell'])) {
            $answer = [System.Windows.Forms.MessageBox]::Show($script:mainForm, "对话「$($session['title'])」仍在运行，确定停止并关闭吗？", '关闭对话', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
            if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }
            Stop-Agent-Turn -Session $session -Silent
        }

        # 停止归属于该会话的子 Agent 任务
        foreach ($jobId in @($script:agentRuntimeRegistry.Keys)) {
            $runtime = $script:agentRuntimeRegistry[$jobId]
            if ($null -eq $runtime) { continue }
            if ([string]$runtime['ownerSessionId'] -ne $SessionId) { continue }
            try {
                if ($null -ne $runtime['powerShell'] -and $null -ne $runtime['asyncResult'] -and -not $runtime['asyncResult'].IsCompleted) {
                    [void]$runtime['powerShell'].BeginStop($null, $null)
                }
            } catch { }
            $script:abandonedTurns.Add(@{
                powerShell = $runtime['powerShell']
                runspace = $runtime['runspace']
                asyncResult = $runtime['asyncResult']
            })
            try { $script:agentRuntimeRegistry.Remove($jobId) } catch { }
            try { $script:agentSharedJobs.Remove($jobId) } catch { }
        }

        $orderIndex = $script:sessionOrder.IndexOf($SessionId)
        $session['pendingQueue'].Clear()
        $session['pendingSubAgentMessages'].Clear()
        $tabPanel = $session['tabPanel']
        $chatBox = $session['chatTextBox']
        try { if ($null -ne $tabPanel -and -not $tabPanel.IsDisposed) { $tabPanel.Dispose() } } catch { }
        try { if ($null -ne $chatBox -and -not $chatBox.IsDisposed) { $chatBox.Dispose() } } catch { }
        try { $script:sessions.Remove($SessionId) } catch { }
        try { $script:sessionOrder.Remove($SessionId) } catch { }

        if ($script:sessionOrder.Count -eq 0) {
            $script:activeSessionId = ''
            if ($null -ne $script:inputTextBox -and -not $script:inputTextBox.IsDisposed) {
                $script:inputTextBox.Text = ''
            }
            New-Agent-Session -Select | Out-Null
            return
        }
        if ($script:activeSessionId -eq $SessionId) {
            $nextIndex = [Math]::Min($orderIndex, $script:sessionOrder.Count - 1)
            if ($nextIndex -lt 0) { $nextIndex = 0 }
            Select-Agent-Session -SessionId ([string]$script:sessionOrder[$nextIndex])
        }
    }

    # 设置会话忙碌状态并同步界面
    function Set-Agent-SessionBusy {
        param([hashtable]$Session, [bool]$Busy)

        if ($null -eq $Session) { return }
        $Session['busy'] = $Busy
        Update-Agent-TabHeader -Session $Session
        if ([string]$Session['id'] -eq $script:activeSessionId) {
            Update-Agent-ActiveControls
            if ($Session['pendingQueue'].Count -gt 0) {
                Update-Agent-QueuePanel
            }
        }
    }

    # 根据首条用户消息更新会话标题
    function Update-Agent-SessionTitleFromText {
        param([hashtable]$Session, [string]$Text)

        if ($null -eq $Session) { return }
        if (-not [bool]$Session['hasDefaultTitle']) { return }
        $titleText = Get-CompactText -Text $Text -MaxLength 14
        if ([string]::IsNullOrWhiteSpace($titleText)) { return }
        $Session['title'] = $titleText
        $Session['hasDefaultTitle'] = $false
        Update-Agent-TabHeader -Session $Session
    }

    # 添加队列消息
    function Add-Agent-QueueItem {
        param([hashtable]$Session, [string]$Text)

        if ($null -eq $Session -or [string]::IsNullOrWhiteSpace($Text)) { return }
        $queueItem = @{
            id = 'queue-' + [Guid]::NewGuid().ToString('N').Substring(0, 10)
            text = $Text.Trim()
        }
        $Session['pendingQueue'].Add($queueItem)
        Update-Agent-TabHeader -Session $Session
        if ([string]$Session['id'] -eq $script:activeSessionId) {
            Update-Agent-QueuePanel
        }
    }

    # 放弃队列消息
    function Remove-Agent-QueueItem {
        param([hashtable]$Session, [string]$ItemId)

        if ($null -eq $Session) { return }
        $queueList = $Session['pendingQueue']
        for ($queueIndex = $queueList.Count - 1; $queueIndex -ge 0; $queueIndex--) {
            if ([string]$queueList[$queueIndex]['id'] -eq $ItemId) {
                $queueList.RemoveAt($queueIndex)
            }
        }
        Update-Agent-TabHeader -Session $Session
        if ([string]$Session['id'] -eq $script:activeSessionId) {
            Update-Agent-QueuePanel
        }
    }

    # 队列消息插队：忙碌时移到队首，空闲时立即发送
    function Move-Agent-QueueItemToFront {
        param([hashtable]$Session, [string]$ItemId)

        if ($null -eq $Session) { return }
        $queueList = $Session['pendingQueue']
        $foundItem = $null
        $foundIndex = -1
        for ($queueIndex = 0; $queueIndex -lt $queueList.Count; $queueIndex++) {
            if ([string]$queueList[$queueIndex]['id'] -eq $ItemId) {
                $foundItem = $queueList[$queueIndex]
                $foundIndex = $queueIndex
                break
            }
        }
        if ($null -eq $foundItem) { return }
        if ([bool]$Session['busy']) {
            if ($foundIndex -gt 0) {
                $queueList.RemoveAt($foundIndex)
                $queueList.Insert(0, $foundItem)
            }
            if ([string]$Session['id'] -eq $script:activeSessionId) {
                Update-Agent-QueuePanel
            }
            return
        }
        $queueList.RemoveAt($foundIndex)
        Update-Agent-TabHeader -Session $Session
        if ([string]$Session['id'] -eq $script:activeSessionId) {
            Update-Agent-QueuePanel
        }
        Submit-Agent-UserMessage -Session $Session -Text ([string]$foundItem['text'])
    }

    # 启动队列中的下一条消息
    function Start-Next-Agent-QueuedMessage {
        param([hashtable]$Session)

        if ($null -eq $Session -or [bool]$Session['busy']) { return }
        $queueList = $Session['pendingQueue']
        if ($queueList.Count -eq 0) { return }
        $nextItem = $queueList[0]
        $queueList.RemoveAt(0)
        Update-Agent-TabHeader -Session $Session
        if ([string]$Session['id'] -eq $script:activeSessionId) {
            Update-Agent-QueuePanel
        }
        Submit-Agent-UserMessage -Session $Session -Text ([string]$nextItem['text'])
    }

    # 提交用户消息并启动一轮对话
    function Submit-Agent-UserMessage {
        param([hashtable]$Session, [string]$Text)

        if ($null -eq $Session -or [string]::IsNullOrWhiteSpace($Text)) { return }
        $Text = $Text.Trim()
        Update-Agent-SessionTitleFromText -Session $Session -Text $Text
        $Session['history'] = @($Session['history']) + @([ordered]@{ role = 'user'; content = $Text })
        Add-Agent-ChatBlock -Session $Session -Title '你' -Body $Text -TitleColor $colorUser -BodyColor $colorText -ForceScroll $true
        Start-Agent-Turn -Session $Session
    }

    # 发送输入框内容：空闲时直接发送，忙碌时加入队列
    function Send-Agent-Input {
        $session = Get-Agent-Session
        if ($null -eq $session) { return }
        if ($null -eq $script:inputTextBox -or $script:inputTextBox.IsDisposed) { return }
        $inputText = [string]$script:inputTextBox.Text
        if ([string]::IsNullOrWhiteSpace($inputText)) { return }
        $script:inputTextBox.Text = ''
        $session['draft'] = ''
        $script:inputTextBox.Focus()
        if ([bool]$session['busy']) {
            Add-Agent-QueueItem -Session $session -Text $inputText
            return
        }
        Submit-Agent-UserMessage -Session $session -Text $inputText
    }

    # 启动一轮 Agent 对话（后台 Runspace 执行，避免阻塞界面；多个会话可并行）
    function Start-Agent-Turn {
        param([hashtable]$Session)

        if ($null -eq $Session -or [bool]$Session['busy']) { return }
        $script:lastTimerError = ''
        Set-Agent-SessionBusy -Session $Session -Busy $true
        Set-Agent-Status -Session $Session -Text '正在思考…' -Color $colorAccent

        $turnId = 'turn-' + [Guid]::NewGuid().ToString('N').Substring(0, 12)
        $turnEventQueue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
        $configSnapshot = Copy-AgentConfigDictionary -Source $script:agentConfig
        if (-not [string]::IsNullOrWhiteSpace([string]$Session['workingDirectory'])) {
            $configSnapshot['workingDirectory'] = [string]$Session['workingDirectory']
        }
        if (-not [string]::IsNullOrWhiteSpace([string]$script:activeModelConfig['baseUrl'])) {
            $configSnapshot['baseUrl'] = ConvertTo-NormalizedBaseUrl -BaseUrl ([string]$script:activeModelConfig['baseUrl'])
        }
        $configSnapshot['apiKey'] = [string]$script:activeModelConfig['apiKey']
        $chosenModel = [string]$script:selectedModel
        if ([string]::IsNullOrWhiteSpace($chosenModel)) { $chosenModel = [string]$script:activeModelConfig['model'] }
        if ([string]::IsNullOrWhiteSpace($chosenModel)) { $chosenModel = [string]$configSnapshot['model'] }
        if (-not [string]::IsNullOrWhiteSpace($chosenModel)) { $configSnapshot['model'] = $chosenModel.Trim() }
        $historySnapshot = @($Session['history'])
        $payload = @{
            turnId = $turnId
            sessionId = [string]$Session['id']
            history = $historySnapshot
            config = $configSnapshot
            coreSource = [string]$script:agentCoreSource
            eventQueue = $turnEventQueue
            requestTracker = $script:agentRequestTracker
            processTracker = $script:agentProcessTracker
            sharedJobs = $script:agentSharedJobs
            runtimeRegistry = $script:agentRuntimeRegistry
        }
        $workerScript = @'
param($Payload)
$ErrorActionPreference = 'Stop'
$coreSource = [string]$Payload['coreSource']
$history = @($Payload['history'])
$script:agentCoreSource = $coreSource
$script:agentActiveTurnId = [string]$Payload['turnId']
$script:agentActiveSessionId = [string]$Payload['sessionId']
$script:agentRequestTracker = $Payload['requestTracker']
$script:agentProcessTracker = $Payload['processTracker']
try {
    . ([scriptblock]::Create($coreSource))
    return Invoke-Agent-Turn -History $history -Config $Payload['config'] -Depth 0 -EventQueue $Payload['eventQueue'] -SharedJobs $Payload['sharedJobs'] -RuntimeRegistry $Payload['runtimeRegistry']
} catch {
    return @{ ok = $false; history = $history; output = ''; error = ('Agent 执行异常: ' + $_.Exception.Message); toolCalls = 0; model = ''; usagePrompt = 0; usageCompletion = 0; usageTotal = 0 }
}
'@
        $runspace = $null
        $powerShell = $null
        try {
            $runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
            $runspace.ApartmentState = [System.Threading.ApartmentState]::MTA
            $runspace.Open()
            $powerShell = [System.Management.Automation.PowerShell]::Create()
            $powerShell.Runspace = $runspace
            $powerShell.AddScript($workerScript) | Out-Null
            $powerShell.AddArgument($payload) | Out-Null
            $asyncResult = $powerShell.BeginInvoke()
            $Session['powerShell'] = $powerShell
            $Session['runspace'] = $runspace
            $Session['asyncResult'] = $asyncResult
            $Session['eventQueue'] = $turnEventQueue
            $Session['activeTurnId'] = $turnId
        } catch {
            if ($null -ne $powerShell) { try { $powerShell.Dispose() } catch { } }
            if ($null -ne $runspace) { try { $runspace.Close() } catch { }; try { $runspace.Dispose() } catch { } }
            Add-Agent-ChatBlock -Session $Session -Title '错误' -Body ('启动 Agent 执行空间失败: ' + $_.Exception.Message) -TitleColor $colorError -BodyColor $colorError
            Set-Agent-Status -Session $Session -Text '出错' -Color $colorError
            Set-Agent-SessionBusy -Session $Session -Busy $false
        }
    }

    # 停止指定会话当前这一轮对话，立即恢复输入；后台线程通过中止请求或停止管道回收
    function Stop-Agent-Turn {
        param([hashtable]$Session, [switch]$Silent)

        if ($null -eq $Session) { return }
        if (-not [bool]$Session['busy'] -and $null -eq $Session['powerShell']) { return }
        $turnId = [string]$Session['activeTurnId']

        # 先停止本轮同步子 Agent 任务（异步子 Agent 作为后台任务继续运行）
        if (-not [string]::IsNullOrEmpty($turnId) -and $null -ne $script:agentRuntimeRegistry) {
            foreach ($jobId in @($script:agentRuntimeRegistry.Keys)) {
                $syncRuntime = $script:agentRuntimeRegistry[$jobId]
                if ($null -eq $syncRuntime) { continue }
                if ([string]$syncRuntime['mode'] -ne 'sync' -or [string]$syncRuntime['ownerTurnId'] -ne $turnId) { continue }
                try {
                    $childAsync = $syncRuntime['asyncResult']
                    if ($null -ne $syncRuntime['powerShell'] -and $null -ne $childAsync -and -not $childAsync.IsCompleted) {
                        [void]$syncRuntime['powerShell'].BeginStop($null, $null)
                    }
                } catch { }
                $script:abandonedTurns.Add(@{
                    powerShell = $syncRuntime['powerShell']
                    runspace = $syncRuntime['runspace']
                    asyncResult = $syncRuntime['asyncResult']
                })
                try { $script:agentRuntimeRegistry.Remove($jobId) } catch { }
                try { $script:agentSharedJobs.Remove($jobId) } catch { }
            }
        }

        if (-not [string]::IsNullOrEmpty($turnId) -and $null -ne $script:agentRequestTracker) {
            $activeRequest = $null
            try { $activeRequest = $script:agentRequestTracker[$turnId] } catch { }
            if ($null -ne $activeRequest) { try { [void]$activeRequest.Abort() } catch { } }
            try { $script:agentRequestTracker.Remove($turnId) } catch { }
        }

        # 终止本轮正在执行的本地命令进程树
        if (-not [string]::IsNullOrEmpty($turnId) -and $null -ne $script:agentProcessTracker) {
            $activeProcess = $null
            try {
                $activeProcess = $script:agentProcessTracker[$turnId]
                $script:agentProcessTracker.Remove($turnId)
            } catch { }
            if ($null -ne $activeProcess) {
                Stop-AgentProcessTree -Process $activeProcess
            }
        }

        if ($null -ne $Session['powerShell']) {
            $abandoned = @{
                powerShell = $Session['powerShell']
                runspace = $Session['runspace']
                asyncResult = $Session['asyncResult']
            }
            try {
                if ($null -ne $Session['asyncResult'] -and -not $Session['asyncResult'].IsCompleted) {
                    [void]$Session['powerShell'].BeginStop($null, $null)
                }
            } catch { }
            $script:abandonedTurns.Add($abandoned)
        }

        $Session['powerShell'] = $null
        $Session['runspace'] = $null
        $Session['asyncResult'] = $null
        $Session['eventQueue'] = $null
        $Session['activeTurnId'] = ''
        if ([bool]$Session['streamActive']) {
            $partialStreamText = ''
            $streamBox = $Session['chatTextBox']
            $streamStartPos = [int]$Session['streamBodyStart']
            if ($null -ne $streamBox -and -not $streamBox.IsDisposed -and $streamStartPos -ge 0 -and $streamStartPos -le $streamBox.TextLength) {
                $partialStreamText = $streamBox.Text.Substring($streamStartPos)
            }
            Complete-Agent-StreamBlock -Session $Session -Content $partialStreamText
        }
        $Session['streamActive'] = $false
        $Session['streamBodyStart'] = -1
        $Session['history'] = @($Session['history']) + @([ordered]@{ role = 'assistant'; content = '（用户已停止本轮请求）' })
        $stoppedStatusText = '已停止'
        if ($Session['pendingQueue'].Count -gt 0) {
            $stoppedStatusText = "已停止，待发送队列 $($Session['pendingQueue'].Count) 条"
        }
        Set-Agent-Status -Session $Session -Text $stoppedStatusText -Color $colorNotice
        Set-Agent-SessionBusy -Session $Session -Busy $false
        if ($Silent) { return }
        Add-Agent-ChatBlock -Session $Session -Title '系统' -Body '已停止当前请求。' -TitleColor $colorNotice -BodyColor $colorMuted -ForceScroll $true
        if ([string]$Session['id'] -eq $script:activeSessionId -and $null -ne $script:inputTextBox -and -not $script:inputTextBox.IsDisposed) {
            $script:inputTextBox.Focus()
        }
    }

    # 清理已结束的被停止轮次占用的 Runspace
    function Clear-AbandonedTurns {
        if ($script:abandonedTurns.Count -eq 0) { return }
        for ($turnIndex = $script:abandonedTurns.Count - 1; $turnIndex -ge 0; $turnIndex--) {
            $abandoned = $script:abandonedTurns[$turnIndex]
            $isCompleted = $false
            try {
                $isCompleted = ($null -eq $abandoned['asyncResult'] -or $abandoned['asyncResult'].IsCompleted)
            } catch { $isCompleted = $true }
            if (-not $isCompleted) { continue }
            try { if ($null -ne $abandoned['powerShell'] -and $null -ne $abandoned['asyncResult']) { [void]$abandoned['powerShell'].EndInvoke($abandoned['asyncResult']) } } catch { }
            try { if ($null -ne $abandoned['powerShell']) { $abandoned['powerShell'].Dispose() } } catch { }
            try { if ($null -ne $abandoned['runspace']) { $abandoned['runspace'].Close() } } catch { }
            try { if ($null -ne $abandoned['runspace']) { $abandoned['runspace'].Dispose() } } catch { }
            $script:abandonedTurns.RemoveAt($turnIndex)
        }
    }

    # 从指定会话的事件队列读取 Agent 运行事件并显示到对话历史
    function Invoke-Agent-EventDrain {
        param([hashtable]$Session)

        if ($null -eq $Session) { return }
        $eventQueue = $Session['eventQueue']
        if ($null -eq $eventQueue) { return }
        $eventItem = $null
        while ($eventQueue.TryDequeue([ref]$eventItem)) {
            if ($null -eq $eventItem) { continue }
            $eventType = [string]$eventItem['type']
            if ($eventType -eq 'status') {
                Set-Agent-Status -Session $Session -Text ([string]$eventItem['text']) -Color $colorMuted
            } elseif ($eventType -eq 'stream_delta') {
                Add-Agent-StreamDelta -Session $Session -Text ([string]$eventItem['content'])
            } elseif ($eventType -eq 'stream_end') {
                Complete-Agent-StreamBlock -Session $Session -Content ([string]$eventItem['content'])
            } elseif ($eventType -eq 'assistant_text') {
                Add-Agent-ChatBlock -Session $Session -Title 'Agent' -Body ([string]$eventItem['content']) -TitleColor $colorAssistant -BodyColor $colorText -RenderCode $true
            } elseif ($eventType -eq 'tool_call') {
                $toolName = [string]$eventItem['name']
                $argsPreview = Format-Tool-Arguments-Preview -ToolName $toolName -ArgumentsText ([string]$eventItem['arguments'])
                Add-Agent-ChatBlock -Session $Session -Title ("工具调用 · $toolName") -Body $argsPreview -TitleColor $colorMuted -BodyColor $colorMuted -SmallBody $true
                Set-Agent-Status -Session $Session -Text ("执行工具：$toolName") -Color $colorMuted
            } elseif ($eventType -eq 'tool_result') {
                $toolName = [string]$eventItem['name']
                $toolOk = [bool]$eventItem['ok']
                $resultTitle = if ($toolOk) { "工具结果 · $toolName" } else { "工具结果 · $toolName（失败）" }
                $resultTitleColor = if ($toolOk) { $colorMuted } else { $colorError }
                $resultPreview = Format-Tool-Result-Preview -ToolName $toolName -ResultText ([string]$eventItem['content'])
                Add-Agent-ChatBlock -Session $Session -Title $resultTitle -Body $resultPreview -TitleColor $resultTitleColor -BodyColor $colorMuted -SmallBody $true
            }
        }
    }

    # 结束指定会话的一轮 Agent 对话
    function Complete-Agent-Turn {
        param([hashtable]$Session)

        if ($null -eq $Session) { return }
        if ($null -eq $Session['powerShell'] -or $null -eq $Session['asyncResult']) { return }
        $workerOutput = $null
        $invokeError = ''
        try {
            $workerOutput = $Session['powerShell'].EndInvoke($Session['asyncResult'])
        } catch {
            $invokeError = $_.Exception.Message
        }
        try { $Session['powerShell'].Dispose() } catch { }
        try { $Session['runspace'].Close() } catch { }
        try { $Session['runspace'].Dispose() } catch { }
        $Session['powerShell'] = $null
        $Session['runspace'] = $null
        $Session['asyncResult'] = $null

        $turnResult = $null
        if ($null -ne $workerOutput -and @($workerOutput).Count -gt 0) {
            $turnResult = @($workerOutput)[@($workerOutput).Count - 1]
        }
        Invoke-Agent-EventDrain -Session $Session
        $completedTurnId = [string]$Session['activeTurnId']
        if (-not [string]::IsNullOrEmpty($completedTurnId) -and $null -ne $script:agentRequestTracker) {
            try { $script:agentRequestTracker.Remove($completedTurnId) } catch { }
        }
        $Session['activeTurnId'] = ''
        $Session['eventQueue'] = $null

        $turnSucceeded = $false
        $turnUsageSuffix = ''
        if ($null -eq $turnResult) {
            $errorText = if ([string]::IsNullOrEmpty($invokeError)) { 'Agent 未返回结果' } else { $invokeError }
            Add-Agent-ChatBlock -Session $Session -Title '错误' -Body $errorText -TitleColor $colorError -BodyColor $colorError
            Set-Agent-Status -Session $Session -Text '出错' -Color $colorError
        } else {
            $turnOk = [bool]$turnResult['ok']
            $turnModel = [string]$turnResult['model']
            $turnPromptTokens = [int64]0
            $turnCompletionTokens = [int64]0
            $turnTotalTokens = [int64]0
            if ($turnResult -is [System.Collections.IDictionary]) {
                if ($turnResult.Contains('usagePrompt')) { $turnPromptTokens = [int64]$turnResult['usagePrompt'] }
                if ($turnResult.Contains('usageCompletion')) { $turnCompletionTokens = [int64]$turnResult['usageCompletion'] }
                if ($turnResult.Contains('usageTotal')) { $turnTotalTokens = [int64]$turnResult['usageTotal'] }
            }
            if ($turnTotalTokens -gt 0) {
                $Session['tokenPrompt'] = [int64]$Session['tokenPrompt'] + $turnPromptTokens
                $Session['tokenCompletion'] = [int64]$Session['tokenCompletion'] + $turnCompletionTokens
                $Session['tokenTotal'] = [int64]$Session['tokenTotal'] + $turnTotalTokens
                $turnUsageSuffix = " · 本轮 $($turnTotalTokens.ToString('N0')) tokens（输入 $($turnPromptTokens.ToString('N0')) / 输出 $($turnCompletionTokens.ToString('N0'))）"
            }
            if (-not [string]::IsNullOrWhiteSpace($turnModel)) {
                if ([string]::IsNullOrWhiteSpace([string]$script:selectedModel)) {
                    $fallbackOption = @{
                        id = $turnModel
                        label = $turnModel
                        baseUrl = [string]$script:activeModelConfig['baseUrl']
                        apiKey = [string]$script:activeModelConfig['apiKey']
                        name = ''
                        desc = ''
                        source = 'endpoint'
                    }
                    Set-Agent-ModelComboOptions -Options @($fallbackOption) -SelectedIndex 0
                }
                Update-Agent-HeaderInfo
            }
            if ($null -ne $turnResult['history']) {
                $Session['history'] = @($turnResult['history'])
            }
            if ($turnOk) {
                $finalText = [string]$turnResult['output']
                $turnStreamed = $false
                if ($turnResult -is [System.Collections.IDictionary]) {
                    if ($turnResult.Contains('streamed')) { $turnStreamed = [bool]$turnResult['streamed'] }
                }
                if (-not [string]::IsNullOrEmpty($finalText) -and -not $turnStreamed) {
                    Add-Agent-ChatBlock -Session $Session -Title ('Agent' + $turnUsageSuffix) -Body $finalText -TitleColor $colorAssistant -BodyColor $colorText -RenderCode $true
                }
                $turnSucceeded = $true
            } else {
                $errorText = [string]$turnResult['error']
                if ([string]::IsNullOrWhiteSpace($errorText)) { $errorText = '未知错误' }
                Add-Agent-ChatBlock -Session $Session -Title '错误' -Body $errorText -TitleColor $colorError -BodyColor $colorError
                Set-Agent-Status -Session $Session -Text '出错' -Color $colorError
            }
        }
        Set-Agent-SessionBusy -Session $Session -Busy $false

        # 优先发送队列中的下一条用户消息，其次处理子 Agent 完成通知
        if ($Session['pendingQueue'].Count -gt 0) {
            Start-Next-Agent-QueuedMessage -Session $Session
            return
        }
        if ($Session['pendingSubAgentMessages'].Count -gt 0) {
            Invoke-PendingSubAgentNotifications -Session $Session
            return
        }
        if ($turnSucceeded) {
            Update-Agent-IdleStatus -Session $Session
        }
        if ([string]$Session['id'] -eq $script:activeSessionId -and $null -ne $script:inputTextBox -and -not $script:inputTextBox.IsDisposed) {
            $script:inputTextBox.Focus()
        }
    }

    # 检查异步子 Agent 完成情况，显示通知并收集给所属会话主 Agent 的通知消息
    function Invoke-AsyncSubAgentCheck {
        $jobIds = @($script:agentRuntimeRegistry.Keys)
        if ($jobIds.Count -eq 0) { return }
        foreach ($jobId in $jobIds) {
            $runtime = $script:agentRuntimeRegistry[$jobId]
            if ($null -eq $runtime) { continue }
            # 同步子 Agent 由调用它的轮次自行等待和清理，这里只处理异步任务
            if ([string]$runtime['mode'] -eq 'sync') { continue }
            $jobEntry = $script:agentSharedJobs[$jobId]
            $isDone = $false
            if ($null -ne $jobEntry -and [string]$jobEntry['status'] -ne 'running') {
                $isDone = $true
            } elseif ($null -ne $runtime['asyncResult'] -and $runtime['asyncResult'].IsCompleted) {
                Start-Sleep -Milliseconds 20
                $jobEntry = $script:agentSharedJobs[$jobId]
                if ($null -ne $jobEntry -and [string]$jobEntry['status'] -ne 'running') {
                    $isDone = $true
                } else {
                    $previewText = [string]$runtime['taskPreview']
                    $jobEntry = @{
                        jobId = $jobId
                        taskPreview = $previewText
                        status = 'failed'
                        ok = $false
                        output = ''
                        error = '子 Agent 运行空间意外结束'
                        elapsedMs = [int64]0
                        toolCalls = 0
                    }
                    $isDone = $true
                }
            }
            if (-not $isDone) { continue }

            Remove-SubAgentRuntime -Runtime $runtime
            try { $script:agentRuntimeRegistry.Remove($jobId) } catch { }
            try { $script:agentSharedJobs.Remove($jobId) } catch { }

            $ownerSessionId = [string]$runtime['ownerSessionId']
            $ownerSession = Get-Agent-Session -SessionId $ownerSessionId
            $jobStatus = [string]$jobEntry['status']
            $jobOk = [bool]$jobEntry['ok']
            $jobOutput = [string]$jobEntry['output']
            $jobError = [string]$jobEntry['error']
            $jobPreview = [string]$jobEntry['taskPreview']
            $jobElapsed = [int64]$jobEntry['elapsedMs']
            $jobToolCalls = [int]$jobEntry['toolCalls']

            $maxNotifyChars = [int]$script:agentConfig['maxToolOutputChars']
            if ($maxNotifyChars -lt 1) { $maxNotifyChars = 8000 }
            $modelOutputText = $jobOutput
            if ($modelOutputText.Length -gt $maxNotifyChars) {
                $modelOutputText = $modelOutputText.Substring(0, $maxNotifyChars) + "`n...[输出已截断]"
            }
            $displayOutputText = $jobOutput
            if ($displayOutputText.Length -gt 2000) {
                $displayOutputText = $displayOutputText.Substring(0, 2000) + "`n…（仅显示前 2000 字符）"
            }
            $stateName = if ($jobOk) { '完成' } else { '失败' }
            $displayLines = @("任务: $jobPreview", "耗时: $jobElapsed ms", "工具调用次数: $jobToolCalls")
            if ($jobOk) {
                $displayLines += '输出:'
                $displayLines += $displayOutputText
            } else {
                $displayLines += ('错误: ' + $jobError)
                if ($jobOutput.Length -gt 0) {
                    $displayLines += '输出:'
                    $displayLines += $displayOutputText
                }
            }

            $notifyLines = @(
                '[子 Agent 完成通知]',
                "job_id: $jobId",
                "状态: $jobStatus",
                "耗时: $jobElapsed ms",
                "任务摘要: $jobPreview"
            )
            if ($jobOk) {
                $notifyLines += '输出:'
                $notifyLines += $modelOutputText
            } else {
                $notifyLines += ('错误: ' + $jobError)
                if ($jobOutput.Length -gt 0) {
                    $notifyLines += '输出:'
                    $notifyLines += $modelOutputText
                }
            }
            if ($null -eq $ownerSession) { continue }
            Add-Agent-ChatBlock -Session $ownerSession -Title ("子 Agent 完成通知 · $jobId（$stateName）") -Body ($displayLines -join "`n") -TitleColor $colorNotice -BodyColor $colorText
            $ownerSession['pendingSubAgentMessages'].Add(($notifyLines -join "`n"))
            if (-not [bool]$ownerSession['busy']) {
                Set-Agent-Status -Session $ownerSession -Text '收到子 Agent 通知' -Color $colorNotice
                if ($ownerSession['pendingQueue'].Count -eq 0) {
                    Invoke-PendingSubAgentNotifications -Session $ownerSession
                }
            }
        }
    }

    # 把待处理的子 Agent 通知交给对应会话的主 Agent
    function Invoke-PendingSubAgentNotifications {
        param([hashtable]$Session)

        if ($null -eq $Session -or [bool]$Session['busy']) { return }
        if ($Session['pendingSubAgentMessages'].Count -eq 0) { return }
        if ($Session['pendingQueue'].Count -gt 0) { return }
        $combinedNotification = (@($Session['pendingSubAgentMessages'].ToArray()) -join "`n`n")
        $Session['pendingSubAgentMessages'].Clear()
        $Session['history'] = @($Session['history']) + @([ordered]@{ role = 'user'; content = $combinedNotification })
        Start-Agent-Turn -Session $Session
    }

    # 界面定时器：处理各会话事件、完成轮次、子 Agent 通知和模型列表加载
    function Update-Agent-Background {
        Clear-AbandonedTurns
        foreach ($sessionId in @($script:sessionOrder.ToArray())) {
            $session = Get-Agent-Session -SessionId $sessionId
            if ($null -eq $session) { continue }
            Invoke-Agent-EventDrain -Session $session
            if ([bool]$session['busy'] -and $null -ne $session['asyncResult'] -and $session['asyncResult'].IsCompleted) {
                Complete-Agent-Turn -Session $session
            }
        }
        Invoke-AsyncSubAgentCheck
        foreach ($sessionId in @($script:sessionOrder.ToArray())) {
            $session = Get-Agent-Session -SessionId $sessionId
            if ($null -eq $session) { continue }
            if (-not [bool]$session['busy'] -and $session['pendingSubAgentMessages'].Count -gt 0 -and $session['pendingQueue'].Count -eq 0) {
                Invoke-PendingSubAgentNotifications -Session $session
            }
        }
        Complete-Agent-ModelLoad
        # 有会话运行或流式输出时提高界面刷新频率，逐字显示更平滑
        $hasBusySession = $false
        foreach ($sessionId in @($script:sessionOrder.ToArray())) {
            $currentSession = Get-Agent-Session -SessionId $sessionId
            if ($null -ne $currentSession -and [bool]$currentSession['busy']) {
                $hasBusySession = $true
                break
            }
        }
        if ($null -ne $script:uiTimer -and -not $script:uiTimer.IsDisposed) {
            $desiredInterval = if ($hasBusySession) { 50 } else { 150 }
            if ($script:uiTimer.Interval -ne $desiredInterval) {
                $script:uiTimer.Interval = $desiredInterval
            }
        }
    }

    # 根据当前模型来源刷新模型列表
    function Refresh-Agent-ModelSource {
        if ($script:modelLoading) { return }
        $activeSession = Get-Agent-Session
        if ([string]$script:agentConfig['modelSource'] -eq 'auto') {
            $autoResult = Load-Agent-ModelFromModelsJson
            if ($autoResult['ok']) {
                if ($null -ne $activeSession -and -not [bool]$activeSession['busy']) {
                    Update-Agent-IdleStatus -Session $activeSession
                }
                return
            }
            if ($null -ne $activeSession) {
                Add-Agent-ChatBlock -Session $activeSession -Title '提示' -Body ("读取 models.json 失败（$($autoResult['path'])）：$($autoResult['error'])") -TitleColor $colorNotice -BodyColor $colorNotice
            }
            if ($script:modelOptions.Count -eq 0) {
                Copy-AgentManualConfigToActive
                Start-Agent-ModelLoad
            }
            return
        }
        Start-Agent-ModelLoad
    }

    # 启动后台加载手动接口的模型列表（/models）
    function Start-Agent-ModelLoad {
        if ($script:modelLoading) { return }
        $plannedModel = [string]$script:selectedModel
        if ([string]::IsNullOrWhiteSpace($plannedModel)) { $plannedModel = [string]$script:activeModelConfig['model'] }
        if ([string]::IsNullOrWhiteSpace($plannedModel)) { $plannedModel = [string]$script:agentConfig['model'] }
        $baseUrlText = ConvertTo-NormalizedBaseUrl -BaseUrl ([string]$script:activeModelConfig['baseUrl'])
        $apiKeyText = [string]$script:activeModelConfig['apiKey']
        $payload = @{
            baseUrl = $baseUrlText
            apiKey = $apiKeyText
            coreSource = [string]$script:agentCoreSource
        }
        $workerScript = @'
param($Payload)
$ErrorActionPreference = 'Stop'
$script:agentCoreSource = [string]$Payload['coreSource']
try {
    . ([scriptblock]::Create($script:agentCoreSource))
    return Get-AgentModelList -BaseUrl ([string]$Payload['baseUrl']) -ApiKey ([string]$Payload['apiKey']) -TimeoutSeconds 8
} catch {
    return @{ ok = $false; models = @(); error = $_.Exception.Message }
}
'@
        $runspace = $null
        $powerShell = $null
        try {
            $runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
            $runspace.ApartmentState = [System.Threading.ApartmentState]::MTA
            $runspace.Open()
            $powerShell = [System.Management.Automation.PowerShell]::Create()
            $powerShell.Runspace = $runspace
            $powerShell.AddScript($workerScript) | Out-Null
            $powerShell.AddArgument($payload) | Out-Null
            $asyncResult = $powerShell.BeginInvoke()
            $script:modelLoadRuntime = @{
                powerShell = $powerShell
                runspace = $runspace
                asyncResult = $asyncResult
                plannedModel = $plannedModel
                baseUrl = $baseUrlText
                apiKey = $apiKeyText
            }
            $script:modelLoading = $true
            $script:modelOptions = @()
            $script:selectedModelOption = $null
            if ($null -ne $script:modelComboBox -and -not $script:modelComboBox.IsDisposed) {
                $script:modelComboUpdating = $true
                try {
                    $script:modelComboBox.Items.Clear()
                    [void]$script:modelComboBox.Items.Add('正在加载模型…')
                    $script:modelComboBox.SelectedIndex = 0
                    $script:modelComboBox.Enabled = $false
                } finally {
                    $script:modelComboUpdating = $false
                }
            }
            if ($null -ne $script:refreshModelsButton -and -not $script:refreshModelsButton.IsDisposed) {
                $script:refreshModelsButton.Enabled = $false
            }
        } catch {
            if ($null -ne $powerShell) { try { $powerShell.Dispose() } catch { } }
            if ($null -ne $runspace) { try { $runspace.Close() } catch { }; try { $runspace.Dispose() } catch { } }
            $script:modelLoading = $false
            $script:modelLoadRuntime = $null
            if ($null -ne $script:refreshModelsButton -and -not $script:refreshModelsButton.IsDisposed) {
                $script:refreshModelsButton.Enabled = $true
            }
        }
    }

    # 完成模型列表加载并填充下拉框
    function Complete-Agent-ModelLoad {
        if (-not $script:modelLoading -or $null -eq $script:modelLoadRuntime) { return }
        $runtime = $script:modelLoadRuntime
        $isCompleted = $false
        try { $isCompleted = ($null -ne $runtime['asyncResult'] -and $runtime['asyncResult'].IsCompleted) } catch { $isCompleted = $true }
        if (-not $isCompleted) { return }

        $workerOutput = $null
        try {
            $workerOutput = $runtime['powerShell'].EndInvoke($runtime['asyncResult'])
        } catch { }
        try { $runtime['powerShell'].Dispose() } catch { }
        try { $runtime['runspace'].Close() } catch { }
        try { $runtime['runspace'].Dispose() } catch { }
        $script:modelLoadRuntime = $null
        $script:modelLoading = $false
        if ($null -ne $script:refreshModelsButton -and -not $script:refreshModelsButton.IsDisposed) {
            $script:refreshModelsButton.Enabled = $true
        }

        $listResult = $null
        if ($null -ne $workerOutput -and @($workerOutput).Count -gt 0) {
            $listResult = @($workerOutput)[@($workerOutput).Count - 1]
        }
        $plannedModel = [string]$runtime['plannedModel']
        $models = @()
        if ($null -ne $listResult -and [bool]$listResult['ok']) {
            $seenModels = @{}
            foreach ($modelId in @($listResult['models'])) {
                $modelText = [string]$modelId
                if ([string]::IsNullOrWhiteSpace($modelText)) { continue }
                if ($seenModels.ContainsKey($modelText)) { continue }
                $seenModels[$modelText] = $true
                $models += $modelText
            }
        }
        $errorText = ''
        if ($models.Count -eq 0) {
            if ($null -ne $listResult -and -not [string]::IsNullOrWhiteSpace([string]$listResult['error'])) {
                $errorText = [string]$listResult['error']
            } else {
                $errorText = '模型列表为空'
            }
        }

        $baseUrlText = [string]$runtime['baseUrl']
        $apiKeyText = [string]$runtime['apiKey']
        $optionList = New-Object System.Collections.Generic.List[object]
        foreach ($modelId in $models) {
            $optionList.Add(@{
                id = $modelId
                label = $modelId
                baseUrl = $baseUrlText
                apiKey = $apiKeyText
                name = ''
                desc = ''
                source = 'endpoint'
            })
        }
        if ($optionList.Count -gt 0) {
            $effectiveOptions = @($optionList.ToArray())
            $selectedIndex = -1
            if (-not [string]::IsNullOrWhiteSpace($plannedModel)) {
                for ($optionIndex = 0; $optionIndex -lt $effectiveOptions.Count; $optionIndex++) {
                    if ([string]$effectiveOptions[$optionIndex]['id'] -eq $plannedModel) { $selectedIndex = $optionIndex; break }
                }
            }
            if ($selectedIndex -lt 0) {
                if (-not [string]::IsNullOrWhiteSpace($plannedModel)) {
                    $effectiveOptions = @($effectiveOptions) + @(@{ id = $plannedModel; label = $plannedModel; baseUrl = $baseUrlText; apiKey = $apiKeyText; name = ''; desc = ''; source = 'endpoint' })
                    $selectedIndex = $effectiveOptions.Count - 1
                } else {
                    $selectedIndex = 0
                }
            }
            Set-Agent-ModelComboOptions -Options $effectiveOptions -SelectedIndex $selectedIndex
        } elseif (-not [string]::IsNullOrWhiteSpace($plannedModel)) {
            $fallbackOption = @{ id = $plannedModel; label = $plannedModel; baseUrl = $baseUrlText; apiKey = $apiKeyText; name = ''; desc = ''; source = 'endpoint' }
            Set-Agent-ModelComboOptions -Options @($fallbackOption) -SelectedIndex 0
        } else {
            $script:selectedModel = ''
            $script:selectedModelOption = $null
            $script:modelOptions = @()
            if ($null -ne $script:modelComboBox -and -not $script:modelComboBox.IsDisposed) {
                $script:modelComboUpdating = $true
                try {
                    $script:modelComboBox.Items.Clear()
                    [void]$script:modelComboBox.Items.Add('无法加载模型')
                    $script:modelComboBox.SelectedIndex = 0
                    $script:modelComboBox.Enabled = $false
                } finally {
                    $script:modelComboUpdating = $false
                }
            }
        }
        if (-not [string]::IsNullOrWhiteSpace([string]$script:selectedModel)) {
            $script:agentConfig['model'] = [string]$script:selectedModel
        }
        Update-Agent-HeaderInfo

        $activeSession = Get-Agent-Session
        if (-not [string]::IsNullOrEmpty($errorText)) {
            if ($null -ne $activeSession) {
                Add-Agent-ChatBlock -Session $activeSession -Title '错误' -Body ("获取模型列表失败（$baseUrlText/models）: $errorText") -TitleColor $colorError -BodyColor $colorError
                if (-not [bool]$activeSession['busy']) {
                    Set-Agent-Status -Session $activeSession -Text '模型加载失败' -Color $colorError
                }
            }
        } else {
            if ($null -ne $activeSession -and -not [bool]$activeSession['busy']) {
                Update-Agent-IdleStatus -Session $activeSession
            }
        }
    }

    # 欢迎信息
    function Add-Agent-Welcome {
        param([hashtable]$Session)

        $modelText = [string]$script:selectedModel
        if ([string]::IsNullOrWhiteSpace($modelText)) { $modelText = [string]$script:activeModelConfig['model'] }
        if ([string]::IsNullOrWhiteSpace($modelText)) { $modelText = [string]$script:agentConfig['model'] }
        if ([string]::IsNullOrWhiteSpace($modelText)) { $modelText = '从右上角模型下拉框选择' }
        if ($null -ne $script:selectedModelOption -and -not [string]::IsNullOrWhiteSpace([string]$script:selectedModelOption['name'])) {
            $modelText = $modelText + '（' + [string]$script:selectedModelOption['name'] + '）'
        }
        $sourceText = if ([string]$script:agentConfig['modelSource'] -eq 'auto') { "models.json 自动识别（$($script:modelsJsonPath)）" } else { '手动接口配置' }
        $sessionWorkDir = [string]$Session['workingDirectory']
        if ([string]::IsNullOrWhiteSpace($sessionWorkDir)) { $sessionWorkDir = [string]$script:agentConfig['workingDirectory'] }
        $welcomeLines = @(
            "模型: $modelText",
            "模型来源: $sourceText",
            "工作目录: $sessionWorkDir",
            "服务地址: $($script:activeModelConfig['baseUrl'])",
            '直接输入任务即可开始。Agent 提供 4 个工具：read_file、write_file、run_file、sub_agent。',
            '操作提示：Enter 发送，Shift+Enter 换行，Esc 停止当前对话；忙碌时发送会加入队列（可插队、编辑、放弃）。'
        )
        if (-not [string]::IsNullOrEmpty($script:configLoadError)) {
            $welcomeLines += "配置文件读取失败（已使用默认值）: $($script:configLoadError)"
        }
        Add-Agent-ChatBlock -Session $Session -Title '系统' -Body ($welcomeLines -join "`n") -TitleColor $colorMuted -BodyColor $colorText
    }

    # 把压缩 JSON 格式化为易读文本并截断
    function Format-Json-Preview {
        param([string]$Text, [int]$MaxLength = 1200)

        if ([string]::IsNullOrEmpty($Text)) { return '' }
        $formattedText = $Text
        try {
            $parsedObject = $Text | ConvertFrom-Json
            $prettyText = ConvertTo-Json -InputObject $parsedObject -Depth 12
            if (-not [string]::IsNullOrEmpty($prettyText)) { $formattedText = $prettyText }
        } catch { }
        if ($formattedText.Length -gt $MaxLength) {
            $formattedText = $formattedText.Substring(0, $MaxLength) + "`n…（已截断，完整内容已返回给模型）"
        }
        return $formattedText
    }

    # 读取 JSON 对象字段（兼容字典和 PSCustomObject）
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

    # 把文本压成一行并截断
    function Get-CompactText {
        param([string]$Text, [int]$MaxLength = 120)

        if ([string]::IsNullOrEmpty($Text)) { return '' }
        $flatText = ($Text -replace '\s+', ' ').Trim()
        if ($flatText.Length -le $MaxLength) { return $flatText }
        return $flatText.Substring(0, $MaxLength) + '…'
    }

    # 把工具参数压缩成易读摘要
    function Format-Tool-Arguments-Preview {
        param([string]$ToolName, [string]$ArgumentsText)

        if ([string]::IsNullOrWhiteSpace($ArgumentsText)) { return '（无参数）' }
        try { $parsedArgs = $ArgumentsText | ConvertFrom-Json } catch { $parsedArgs = $null }
        if ($null -eq $parsedArgs) { return Format-Json-Preview -Text $ArgumentsText -MaxLength 400 }

        $pathValue = [string](Get-Json-PropertyValue -Object $parsedArgs -Name 'path')
        $parts = @()
        if ($ToolName -eq 'read_file') {
            if ($pathValue) { $parts += "path: $pathValue" }
            foreach ($fieldName in @('start_line', 'end_line', 'max_chars')) {
                $fieldValue = Get-Json-PropertyValue -Object $parsedArgs -Name $fieldName
                if ($null -ne $fieldValue -and -not [string]::IsNullOrWhiteSpace([string]$fieldValue)) {
                    $parts += "${fieldName}: $fieldValue"
                }
            }
        } elseif ($ToolName -eq 'write_file') {
            if ($pathValue) { $parts += "path: $pathValue" }
            $contentValue = [string](Get-Json-PropertyValue -Object $parsedArgs -Name 'content')
            $contentLineCount = 0
            if ($contentValue.Length -gt 0) { $contentLineCount = @((Split-AgentTextLines -Text $contentValue)['Lines']).Count }
            $parts += "content: $($contentValue.Length) 字符 / $contentLineCount 行"
            $startLineValue = Get-Json-PropertyValue -Object $parsedArgs -Name 'start_line'
            if ($null -ne $startLineValue -and -not [string]::IsNullOrWhiteSpace([string]$startLineValue)) {
                $parts += "start_line: $startLineValue"
            }
            $originalValue = Get-Json-PropertyValue -Object $parsedArgs -Name 'original_content'
            if ($null -ne $originalValue) {
                $originalTextValue = [string]$originalValue
                $originalLineCount = 0
                if ($originalTextValue.Length -gt 0) { $originalLineCount = @((Split-AgentTextLines -Text $originalTextValue)['Lines']).Count }
                $parts += "original_content: $($originalTextValue.Length) 字符 / $originalLineCount 行"
            }
        } elseif ($ToolName -eq 'run_file') {
            if ($pathValue) { $parts += "path: $pathValue" }
            $runArguments = [string](Get-Json-PropertyValue -Object $parsedArgs -Name 'arguments')
            if (-not [string]::IsNullOrEmpty($runArguments)) {
                $parts += "arguments: $(Get-CompactText -Text $runArguments -MaxLength 200)"
            }
        } elseif ($ToolName -eq 'sub_agent') {
            $waitValue = Get-Json-PropertyValue -Object $parsedArgs -Name 'wait'
            if ($null -eq $waitValue) { $parts += 'wait: true（默认）' } else { $parts += "wait: $(([string]$waitValue).ToLowerInvariant())" }
            $rawTasks = Get-Json-PropertyValue -Object $parsedArgs -Name 'tasks'
            if ($null -eq $rawTasks) { $rawTasks = Get-Json-PropertyValue -Object $parsedArgs -Name 'commands' }
            $taskItems = @()
            if ($rawTasks -is [string]) {
                $taskItems = @([string]$rawTasks)
            } elseif ($null -ne $rawTasks) {
                $taskItems = @($rawTasks | ForEach-Object { [string]$_ })
            }
            if ($taskItems.Count -eq 1) {
                $parts += "tasks: 1 项「$(Get-CompactText -Text $taskItems[0] -MaxLength 100)」"
            } elseif ($taskItems.Count -gt 1) {
                $parts += "tasks: $($taskItems.Count) 项"
                for ($itemIndex = 0; $itemIndex -lt [Math]::Min($taskItems.Count, 4); $itemIndex++) {
                    $parts += "  $($itemIndex + 1). $(Get-CompactText -Text $taskItems[$itemIndex] -MaxLength 90)"
                }
                if ($taskItems.Count -gt 4) { $parts += '  …' }
            }
            $rawTaskFiles = Get-Json-PropertyValue -Object $parsedArgs -Name 'task_files'
            if ($null -eq $rawTaskFiles) { $rawTaskFiles = Get-Json-PropertyValue -Object $parsedArgs -Name 'command_files' }
            $fileItems = @()
            if ($rawTaskFiles -is [string]) {
                $fileItems = @([string]$rawTaskFiles)
            } elseif ($null -ne $rawTaskFiles) {
                $fileItems = @($rawTaskFiles | ForEach-Object { [string]$_ })
            }
            if ($fileItems.Count -gt 0) {
                $parts += "task_files: $($fileItems.Count) 项（$(Get-CompactText -Text ($fileItems -join '; ') -MaxLength 140)）"
            }
        }
        if ($parts.Count -eq 0) { return Format-Json-Preview -Text $ArgumentsText -MaxLength 400 }
        return ($parts -join "`n")
    }

    # 把工具结果压缩成易读摘要
    function Format-Tool-Result-Preview {
        param([string]$ToolName, [string]$ResultText)

        if ([string]::IsNullOrWhiteSpace($ResultText)) { return '' }
        try { $parsedResult = $ResultText | ConvertFrom-Json } catch { $parsedResult = $null }
        if ($null -eq $parsedResult) { return Format-Json-Preview -Text $ResultText -MaxLength 700 }

        $okValue = Get-Json-PropertyValue -Object $parsedResult -Name 'ok'
        $okFlag = [bool]$okValue
        $errorText = Get-CompactText -Text ([string](Get-Json-PropertyValue -Object $parsedResult -Name 'error')) -MaxLength 320
        $lines = @()

        if ($ToolName -eq 'read_file') {
            if ($okFlag) {
                $truncatedText = if ([bool](Get-Json-PropertyValue -Object $parsedResult -Name 'truncated')) { ' · 已截断' } else { '' }
                $lines += "成功 · 第 $(Get-Json-PropertyValue $parsedResult 'start_line')-$(Get-Json-PropertyValue $parsedResult 'end_line') 行 / 共 $(Get-Json-PropertyValue $parsedResult 'total_lines') 行 · 返回 $(Get-Json-PropertyValue $parsedResult 'returned_lines') 行（$(Get-Json-PropertyValue $parsedResult 'returned_chars') 字符）$truncatedText"
                $bomText = if ([bool](Get-Json-PropertyValue -Object $parsedResult -Name 'has_bom')) { ' (BOM)' } else { '' }
                $lines += "大小: $(Get-Json-PropertyValue $parsedResult 'size_bytes') 字节 · 修改: $(Get-Json-PropertyValue $parsedResult 'modified_time') · 编码: $(Get-Json-PropertyValue $parsedResult 'encoding')$bomText"
                $contentPreview = Get-CompactText -Text ([string](Get-Json-PropertyValue -Object $parsedResult -Name 'content')) -MaxLength 360
                if (-not [string]::IsNullOrEmpty($contentPreview)) { $lines += "内容: $contentPreview" }
            } else {
                $lines += "失败: $errorText"
            }
        } elseif ($ToolName -eq 'write_file') {
            if ($okFlag) {
                $lines += "成功 · 动作: $(Get-Json-PropertyValue $parsedResult 'action') · 共 $(Get-Json-PropertyValue $parsedResult 'total_lines') 行 · $(Get-Json-PropertyValue $parsedResult 'size_bytes') 字节 · 修改: $(Get-Json-PropertyValue $parsedResult 'modified_time') · 编码: $(Get-Json-PropertyValue $parsedResult 'encoding')"
            } else {
                $lines += "未修改 · $errorText"
                $actualPreview = [string](Get-Json-PropertyValue -Object $parsedResult -Name 'actual_preview')
                if (-not [string]::IsNullOrEmpty($actualPreview)) { $lines += "当前内容片段: $(Get-CompactText -Text $actualPreview -MaxLength 200)" }
            }
        } elseif ($ToolName -eq 'run_file') {
            $exitCodeValue = Get-Json-PropertyValue -Object $parsedResult -Name 'exit_code'
            $durationValue = Get-Json-PropertyValue -Object $parsedResult -Name 'duration_ms'
            if ($null -eq $exitCodeValue -and $null -eq $durationValue) {
                $lines += "失败: $errorText"
            } else {
                $stateText = if ($okFlag) { '成功' } else { '失败' }
                $timeoutText = if ([bool](Get-Json-PropertyValue -Object $parsedResult -Name 'timed_out')) { '是' } else { '否' }
                $lines += "$stateText · 退出码: $exitCodeValue · 耗时: $durationValue ms · 超时: $timeoutText"
                if (-not [string]::IsNullOrEmpty($errorText)) { $lines += "错误: $errorText" }
                $stdoutPreview = Get-CompactText -Text ([string](Get-Json-PropertyValue -Object $parsedResult -Name 'stdout')) -MaxLength 260
                $stderrPreview = Get-CompactText -Text ([string](Get-Json-PropertyValue -Object $parsedResult -Name 'stderr')) -MaxLength 260
                if (-not [string]::IsNullOrEmpty($stdoutPreview)) { $lines += "STDOUT: $stdoutPreview" }
                if (-not [string]::IsNullOrEmpty($stderrPreview)) { $lines += "STDERR: $stderrPreview" }
            }
        } elseif ($ToolName -eq 'sub_agent') {
            $modeValue = [string](Get-Json-PropertyValue -Object $parsedResult -Name 'mode')
            if ($modeValue -eq 'sync') {
                $stateText = if ($okFlag) { '成功' } else { '部分失败' }
                $lines += "$stateText · 同步 · 共 $(Get-Json-PropertyValue $parsedResult 'total') 个（成功 $(Get-Json-PropertyValue $parsedResult 'succeeded')，失败 $(Get-Json-PropertyValue $parsedResult 'failed')）"
                if (-not [string]::IsNullOrEmpty($errorText)) { $lines += "错误: $errorText" }
                $resultItems = @((Get-Json-PropertyValue -Object $parsedResult -Name 'results') | Where-Object { $null -ne $_ })
                $displayCount = [Math]::Min($resultItems.Count, 4)
                for ($itemIndex = 0; $itemIndex -lt $displayCount; $itemIndex++) {
                    $item = $resultItems[$itemIndex]
                    $itemOk = [bool](Get-Json-PropertyValue -Object $item -Name 'ok')
                    $itemState = if ($itemOk) { '完成' } else { '失败' }
                    $itemText = [string](Get-Json-PropertyValue -Object $item -Name 'output')
                    if (-not $itemOk) {
                        $itemError = [string](Get-Json-PropertyValue -Object $item -Name 'error')
                        if (-not [string]::IsNullOrEmpty($itemError)) { $itemText = $itemError }
                    }
                    $lines += "  $(Get-Json-PropertyValue $item 'index'). [$itemState] $(Get-CompactText -Text $itemText -MaxLength 110)（$(Get-Json-PropertyValue $item 'elapsed_ms') ms）"
                }
                if ($resultItems.Count -gt $displayCount) { $lines += "  … 其余 $($resultItems.Count - $displayCount) 项见完整结果" }
            } elseif ($modeValue -eq 'async') {
                $stateText = if ($okFlag) { '成功' } else { '部分失败' }
                $lines += "$stateText · 异步已启动"
                if (-not [string]::IsNullOrEmpty($errorText)) { $lines += "错误: $errorText" }
                foreach ($jobItem in @((Get-Json-PropertyValue -Object $parsedResult -Name 'jobs') | Where-Object { $null -ne $_ })) {
                    $jobStatus = [string](Get-Json-PropertyValue -Object $jobItem -Name 'status')
                    $jobLine = "  $(Get-Json-PropertyValue $jobItem 'index'). $(Get-Json-PropertyValue $jobItem 'job_id') [$jobStatus] $(Get-CompactText -Text ([string](Get-Json-PropertyValue -Object $jobItem -Name 'task_preview')) -MaxLength 80)"
                    $jobError = [string](Get-Json-PropertyValue -Object $jobItem -Name 'error')
                    if (-not [string]::IsNullOrEmpty($jobError)) { $jobLine += " · $jobError" }
                    $lines += $jobLine
                }
                $lines += '完成后会通过子 Agent 完成通知返回结果。'
            } else {
                $lines += "失败: $errorText"
            }
        } else {
            return Format-Json-Preview -Text $ResultText -MaxLength 700
        }

        $previewText = ($lines -join "`n")
        if ($previewText.Length -gt 900) {
            $previewText = $previewText.Substring(0, 900) + "`n…（已截断，完整结果已返回给模型）"
        }
        return $previewText
    }

    # 设置输入框拖放效果：支持文件和文本
    function Set-AgentInputDropEffect {
        param($DragEventArgs)

        $dataObject = $DragEventArgs.Data
        if ($null -ne $dataObject -and (
            $dataObject.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop) -or
            $dataObject.GetDataPresent([System.Windows.Forms.DataFormats]::UnicodeText) -or
            $dataObject.GetDataPresent([System.Windows.Forms.DataFormats]::Text)
        )) {
            $DragEventArgs.Effect = [System.Windows.Forms.DragDropEffects]::Copy
        } else {
            $DragEventArgs.Effect = [System.Windows.Forms.DragDropEffects]::None
        }
    }

    # 复制配置字典（避免跨线程共享同一个可变字典）
    function Copy-AgentConfigDictionary {
        param([hashtable]$Source)

        $copy = @{}
        foreach ($configKey in $Source.Keys) { $copy[$configKey] = $Source[$configKey] }
        return $copy
    }

    # 编辑文本的对话框（队列消息编辑、页签重命名共用），返回新文本；取消返回 null
    function Show-Agent-EditDialog {
        param([string]$Text, [System.Windows.Forms.Form]$Owner, [string]$DialogTitle = '编辑队列消息', [int]$DialogHeight = 300)

        $dialog = [System.Windows.Forms.Form]::new()
        $dialog.Text = $DialogTitle
        $dialog.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
        $dialog.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
        $dialog.MaximizeBox = $false
        $dialog.MinimizeBox = $false
        $dialog.ShowInTaskbar = $false
        $dialog.ShowIcon = $false
        $dialog.ClientSize = [System.Drawing.Size]::new(560, $DialogHeight)
        $dialog.Font = $mainFont
        $dialog.BackColor = $colorBackground

        $layout = [System.Windows.Forms.TableLayoutPanel]::new()
        $layout.Dock = [System.Windows.Forms.DockStyle]::Fill
        $layout.Padding = [System.Windows.Forms.Padding]::new(14, 14, 14, 12)
        $layout.ColumnCount = 1
        $layout.RowCount = 2
        [void]$layout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
        [void]$layout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
        [void]$layout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 46))
        $dialog.Controls.Add($layout)

        $textBox = [System.Windows.Forms.TextBox]::new()
        $textBox.Multiline = $true
        $textBox.AcceptsReturn = $true
        $textBox.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
        $textBox.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
        $textBox.Font = $mainFont
        $textBox.BackColor = [System.Drawing.Color]::White
        $textBox.ForeColor = $colorText
        $textBox.Dock = [System.Windows.Forms.DockStyle]::Fill
        $textBox.Margin = [System.Windows.Forms.Padding]::new(0, 0, 0, 6)
        $textBox.Text = $Text
        $layout.Controls.Add($textBox, 0, 0)

        $buttonPanel = [System.Windows.Forms.FlowLayoutPanel]::new()
        $buttonPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
        $buttonPanel.FlowDirection = [System.Windows.Forms.FlowDirection]::RightToLeft
        $buttonPanel.WrapContents = $false
        $buttonPanel.Padding = [System.Windows.Forms.Padding]::new(0, 8, 0, 0)
        $layout.Controls.Add($buttonPanel, 0, 1)

        $cancelButton = [System.Windows.Forms.Button]::new()
        $cancelButton.Text = '取消'
        $cancelButton.Size = [System.Drawing.Size]::new(88, 32)
        $cancelButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $cancelButton.BackColor = $colorPanel
        $cancelButton.FlatAppearance.BorderSize = 1
        $cancelButton.FlatAppearance.MouseOverBackColor = $colorButtonHover
        $cancelButton.FlatAppearance.MouseDownBackColor = $colorButtonDown
        $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
        $buttonPanel.Controls.Add($cancelButton)

        $okButton = [System.Windows.Forms.Button]::new()
        $okButton.Text = '保存'
        $okButton.Size = [System.Drawing.Size]::new(88, 32)
        $okButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $okButton.BackColor = $colorAccent
        $okButton.ForeColor = [System.Drawing.Color]::White
        $okButton.FlatAppearance.BorderSize = 0
        $okButton.FlatAppearance.MouseOverBackColor = $colorAccentDark
        $okButton.FlatAppearance.MouseDownBackColor = $colorAccentDarker
        $okButton.DialogResult = [System.Windows.Forms.DialogResult]::OK
        $buttonPanel.Controls.Add($okButton)

        $dialog.CancelButton = $cancelButton
        try {
            $dialogResult = $dialog.ShowDialog($Owner)
            if ($dialogResult -eq [System.Windows.Forms.DialogResult]::OK) {
                return $textBox.Text
            }
            return $null
        } finally {
            try { $dialog.Dispose() } catch { }
        }
    }

    # 设置对话框：默认自动识别 models.json；也可手动配置 v1 接口、获取/选择模型、输入 Key 并保存
    function Show-Agent-SettingsDialog {
        $autoInfo = Get-Agent-ModelsJsonOptions
        $autoStatusText = if ($autoInfo['ok']) { "已识别 $($autoInfo['options'].Count) 个模型" } else { "不可用：$($autoInfo['error'])" }
        $initialSource = [string]$script:agentConfig['modelSource']

        $dialog = [System.Windows.Forms.Form]::new()
        $dialog.Text = 'MyLLMAgent 设置'
        $dialog.StartPosition = 'CenterParent'
        $dialog.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
        $dialog.MaximizeBox = $false
        $dialog.MinimizeBox = $false
        $dialog.ShowInTaskbar = $false
        $dialog.ShowIcon = $false
        $dialog.ClientSize = [System.Drawing.Size]::new(820, 650)
        $dialog.Font = $mainFont
        $dialog.BackColor = $colorBackground

        $layout = [System.Windows.Forms.TableLayoutPanel]::new()
        $layout.Dock = [System.Windows.Forms.DockStyle]::Fill
        $layout.Padding = [System.Windows.Forms.Padding]::new(16, 12, 16, 12)
        $layout.ColumnCount = 1
        $layout.RowCount = 5
        [void]$layout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
        [void]$layout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 182))
        [void]$layout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 236))
        [void]$layout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 58))
        [void]$layout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
        [void]$layout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 48))
        $dialog.Controls.Add($layout)

        function New-SettingsLabel {
            param([string]$Text)
            $label = [System.Windows.Forms.Label]::new()
            $label.Text = $Text
            $label.Dock = [System.Windows.Forms.DockStyle]::Fill
            $label.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
            $label.Margin = [System.Windows.Forms.Padding]::new(0, 0, 8, 0)
            return $label
        }
        function New-SettingsTextBox {
            param([string]$Text)
            $textBox = [System.Windows.Forms.TextBox]::new()
            $textBox.Text = $Text
            $textBox.Dock = [System.Windows.Forms.DockStyle]::Fill
            $textBox.Margin = [System.Windows.Forms.Padding]::new(0, 7, 8, 7)
            $textBox.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
            return $textBox
        }
        function New-SettingsSecondaryButton {
            param([string]$Text)
            $button = [System.Windows.Forms.Button]::new()
            $button.Text = $Text
            $button.Dock = [System.Windows.Forms.DockStyle]::Fill
            $button.Margin = [System.Windows.Forms.Padding]::new(4, 5, 0, 5)
            $button.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
            $button.BackColor = $colorPanel
            $button.FlatAppearance.BorderSize = 1
            $button.FlatAppearance.MouseOverBackColor = $colorButtonHover
            $button.FlatAppearance.MouseDownBackColor = $colorButtonDown
            return $button
        }

        # 模型来源选择
        $sourceGroup = [System.Windows.Forms.GroupBox]::new()
        $sourceGroup.Text = '模型来源'
        $sourceGroup.Dock = [System.Windows.Forms.DockStyle]::Fill
        $sourceGroup.Margin = [System.Windows.Forms.Padding]::new(0, 2, 0, 2)
        $sourceLayout = [System.Windows.Forms.TableLayoutPanel]::new()
        $sourceLayout.Dock = [System.Windows.Forms.DockStyle]::Fill
        $sourceLayout.ColumnCount = 1
        $sourceLayout.RowCount = 4
        [void]$sourceLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
        [void]$sourceLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 28))
        [void]$sourceLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 46))
        [void]$sourceLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 30))
        [void]$sourceLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
        $sourceLayout.Padding = [System.Windows.Forms.Padding]::new(10, 2, 10, 2)
        $sourceGroup.Controls.Add($sourceLayout)

        $autoSourceRadio = [System.Windows.Forms.RadioButton]::new()
        $autoSourceRadio.Text = '默认自动识别 .codebuddy\models.json 中的模型'
        $autoSourceRadio.AutoSize = $false
        $autoSourceRadio.Dock = [System.Windows.Forms.DockStyle]::Fill
        $autoSourceRadio.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
        $autoSourceRadio.Margin = [System.Windows.Forms.Padding]::Empty
        $sourceLayout.Controls.Add($autoSourceRadio, 0, 0)

        $autoStatusLabel = [System.Windows.Forms.Label]::new()
        $autoStatusLabel.Text = "文件: $($autoInfo['path'])`n状态: $autoStatusText"
        $autoStatusLabel.Font = $smallFont
        $autoStatusLabel.ForeColor = if ($autoInfo['ok']) { $colorMuted } else { $colorNotice }
        $autoStatusLabel.AutoSize = $false
        $autoStatusLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
        $autoStatusLabel.AutoEllipsis = $true
        $autoStatusLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
        $autoStatusLabel.Margin = [System.Windows.Forms.Padding]::new(22, 0, 0, 0)
        $sourceLayout.Controls.Add($autoStatusLabel, 0, 1)

        $manualSourceRadio = [System.Windows.Forms.RadioButton]::new()
        $manualSourceRadio.Text = '手动配置模型接口（v1 地址）'
        $manualSourceRadio.AutoSize = $false
        $manualSourceRadio.Dock = [System.Windows.Forms.DockStyle]::Fill
        $manualSourceRadio.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
        $manualSourceRadio.Margin = [System.Windows.Forms.Padding]::Empty
        $sourceLayout.Controls.Add($manualSourceRadio, 0, 2)

        $sourceHintLabel = [System.Windows.Forms.Label]::new()
        $sourceHintLabel.Text = '自动识别失败时会回退到手动接口配置；手动配置会保存到本脚本同目录的配置文件中。'
        $sourceHintLabel.Font = $smallFont
        $sourceHintLabel.ForeColor = $colorMuted
        $sourceHintLabel.AutoSize = $false
        $sourceHintLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
        $sourceHintLabel.AutoEllipsis = $true
        $sourceHintLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
        $sourceHintLabel.Margin = [System.Windows.Forms.Padding]::new(22, 0, 0, 0)
        $sourceLayout.Controls.Add($sourceHintLabel, 0, 3)
        $layout.Controls.Add($sourceGroup, 0, 0)

        # 手动接口配置
        $manualGroup = [System.Windows.Forms.GroupBox]::new()
        $manualGroup.Text = '手动接口配置'
        $manualGroup.Dock = [System.Windows.Forms.DockStyle]::Fill
        $manualGroup.Margin = [System.Windows.Forms.Padding]::new(0, 2, 0, 2)
        $manualLayout = [System.Windows.Forms.TableLayoutPanel]::new()
        $manualLayout.Dock = [System.Windows.Forms.DockStyle]::Fill
        $manualLayout.ColumnCount = 3
        $manualLayout.RowCount = 4
        [void]$manualLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Absolute, 112))
        [void]$manualLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
        [void]$manualLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Absolute, 116))
        [void]$manualLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 46))
        [void]$manualLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 46))
        [void]$manualLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 46))
        [void]$manualLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
        $manualLayout.Padding = [System.Windows.Forms.Padding]::new(10, 2, 10, 4)
        $manualGroup.Controls.Add($manualLayout)

        $baseUrlLabel = New-SettingsLabel -Text '接口地址:'
        $baseUrlTextBox = New-SettingsTextBox -Text ([string]$script:agentConfig['baseUrl'])
        $fetchModelsButton = New-SettingsSecondaryButton -Text '获取模型'
        $manualLayout.Controls.Add($baseUrlLabel, 0, 0)
        $manualLayout.Controls.Add($baseUrlTextBox, 1, 0)
        $manualLayout.Controls.Add($fetchModelsButton, 2, 0)

        $modelLabel = New-SettingsLabel -Text '模型:'
        $manualModelComboBox = [System.Windows.Forms.ComboBox]::new()
        $manualModelComboBox.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDown
        $manualModelComboBox.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $manualModelComboBox.Font = $mainFont
        $manualModelComboBox.Dock = [System.Windows.Forms.DockStyle]::Fill
        $manualModelComboBox.Margin = [System.Windows.Forms.Padding]::new(0, 7, 8, 7)
        $manualModelComboBox.DropDownWidth = 480
        $initialManualModel = [string]$script:agentConfig['model']
        if (-not [string]::IsNullOrWhiteSpace($initialManualModel)) { $manualModelComboBox.Text = $initialManualModel }
        $manualLayout.Controls.Add($modelLabel, 0, 1)
        $manualLayout.Controls.Add($manualModelComboBox, 1, 1)
        $manualLayout.SetColumnSpan($manualModelComboBox, 2)

        $apiKeyLabel = New-SettingsLabel -Text 'API Key:'
        $apiKeyTextBox = New-SettingsTextBox -Text ([string]$script:agentConfig['apiKey'])
        $apiKeyTextBox.UseSystemPasswordChar = $true
        $showApiKeyCheckBox = [System.Windows.Forms.CheckBox]::new()
        $showApiKeyCheckBox.Text = '显示'
        $showApiKeyCheckBox.Dock = [System.Windows.Forms.DockStyle]::Fill
        $showApiKeyCheckBox.Margin = [System.Windows.Forms.Padding]::new(4, 6, 0, 6)
        $showApiKeyCheckBox.Font = $smallFont
        $manualLayout.Controls.Add($apiKeyLabel, 0, 2)
        $manualLayout.Controls.Add($apiKeyTextBox, 1, 2)
        $manualLayout.Controls.Add($showApiKeyCheckBox, 2, 2)

        $manualStatusLabel = [System.Windows.Forms.Label]::new()
        $manualStatusLabel.Text = '填写接口地址和 API Key 后点击「获取模型」；也可以直接输入模型 ID 后点击「保存」。'
        $manualStatusLabel.Font = $smallFont
        $manualStatusLabel.ForeColor = $colorMuted
        $manualStatusLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
        $manualStatusLabel.AutoSize = $false
        $manualStatusLabel.AutoEllipsis = $true
        $manualStatusLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
        $manualStatusLabel.Margin = [System.Windows.Forms.Padding]::new(0, 2, 0, 0)
        $manualLayout.Controls.Add($manualStatusLabel, 0, 3)
        $manualLayout.SetColumnSpan($manualStatusLabel, 3)
        $layout.Controls.Add($manualGroup, 1, 1)

        # 工作目录
        $workDirPanel = [System.Windows.Forms.TableLayoutPanel]::new()
        $workDirPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
        $workDirPanel.ColumnCount = 3
        $workDirPanel.RowCount = 1
        [void]$workDirPanel.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Absolute, 112))
        [void]$workDirPanel.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
        [void]$workDirPanel.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Absolute, 116))
        [void]$workDirPanel.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
        $workDirPanel.Margin = [System.Windows.Forms.Padding]::new(0, 2, 0, 2)
        $workDirLabel = New-SettingsLabel -Text '默认工作目录:'
        $workDirTextBox = New-SettingsTextBox -Text ([string]$script:agentConfig['workingDirectory'])
        $browseButton = New-SettingsSecondaryButton -Text '浏览'
        $workDirPanel.Controls.Add($workDirLabel, 0, 0)
        $workDirPanel.Controls.Add($workDirTextBox, 1, 0)
        $workDirPanel.Controls.Add($browseButton, 2, 0)
        $layout.Controls.Add($workDirPanel, 0, 2)

        $noteLabel = [System.Windows.Forms.Label]::new()
        $noteLabel.Text = "模型文件: $($script:modelsJsonPath)`n配置文件: MyLLMAgent.config.json（脚本同目录）`n提示: 接口一般以 /v1 结尾（自动补全）；默认工作目录用于新建会话，顶部「会话目录」按钮或页签右键可单独设置当前会话的目录。"
        $noteLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
        $noteLabel.AutoSize = $false
        $noteLabel.Font = $smallFont
        $noteLabel.ForeColor = $colorMuted
        $noteLabel.TextAlign = [System.Drawing.ContentAlignment]::TopLeft
        $noteLabel.Margin = [System.Windows.Forms.Padding]::new(0, 4, 0, 4)
        $layout.Controls.Add($noteLabel, 0, 3)

        $buttonPanel = [System.Windows.Forms.FlowLayoutPanel]::new()
        $buttonPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
        $buttonPanel.FlowDirection = [System.Windows.Forms.FlowDirection]::RightToLeft
        $buttonPanel.WrapContents = $false
        $buttonPanel.Padding = [System.Windows.Forms.Padding]::new(0, 8, 0, 0)
        $layout.Controls.Add($buttonPanel, 0, 4)

        # 事件处理器通过脚本作用域上下文访问对话框控件
        $script:settingsUi = @{
            dialog = $dialog
            autoRadio = $autoSourceRadio
            manualRadio = $manualSourceRadio
            manualGroup = $manualGroup
            baseUrlTextBox = $baseUrlTextBox
            apiKeyTextBox = $apiKeyTextBox
            modelComboBox = $manualModelComboBox
            workDirTextBox = $workDirTextBox
            statusLabel = $manualStatusLabel
            fetchButton = $fetchModelsButton
            autoStatusText = $autoStatusText
        }

        if ($initialSource -eq 'manual') { $manualSourceRadio.Checked = $true } else { $autoSourceRadio.Checked = $true }
        $manualGroup.Enabled = $manualSourceRadio.Checked

        $sourceRadioChanged = {
            param($EventSender, $EventArgs)
            $uiContext = $script:settingsUi
            if ($null -ne $uiContext) {
                $uiContext['manualGroup'].Enabled = [bool]$uiContext['manualRadio'].Checked
            }
        }
        $autoSourceRadio.Add_CheckedChanged($sourceRadioChanged)
        $manualSourceRadio.Add_CheckedChanged($sourceRadioChanged)

        $showApiKeyCheckBox.Add_CheckedChanged({
            param($EventSender, $EventArgs)
            $apiKeyBox = $script:settingsUi['apiKeyTextBox']
            if ($null -ne $apiKeyBox) {
                $apiKeyBox.UseSystemPasswordChar = (-not $EventSender.Checked)
            }
        })

        $browseButton.Add_Click({
            $uiContext = $script:settingsUi
            $dialogWindow = $uiContext['dialog']
            $workDirBox = $uiContext['workDirTextBox']
            $folderDialog = [System.Windows.Forms.FolderBrowserDialog]::new()
            $folderDialog.Description = '选择 Agent 工作目录'
            $folderDialog.ShowNewFolderButton = $true
            if ([System.IO.Directory]::Exists($workDirBox.Text)) {
                $folderDialog.SelectedPath = $workDirBox.Text
            }
            try {
                if ($folderDialog.ShowDialog($dialogWindow) -eq [System.Windows.Forms.DialogResult]::OK) {
                    $workDirBox.Text = $folderDialog.SelectedPath
                }
            } finally {
                $folderDialog.Dispose()
            }
        })

        $fetchModelsButton.Add_Click({
            $uiContext = $script:settingsUi
            $dialogWindow = $uiContext['dialog']
            $urlBox = $uiContext['baseUrlTextBox']
            $keyBox = $uiContext['apiKeyTextBox']
            $modelBox = $uiContext['modelComboBox']
            $statusLabel = $uiContext['statusLabel']
            $fetchUrl = ConvertTo-NormalizedBaseUrl -BaseUrl $urlBox.Text
            $parsedUri = $null
            if (-not [System.Uri]::TryCreate($fetchUrl, [System.UriKind]::Absolute, [ref]$parsedUri) -or ($parsedUri.Scheme -ne 'http' -and $parsedUri.Scheme -ne 'https')) {
                [System.Windows.Forms.MessageBox]::Show($dialogWindow, '接口地址不是有效的 http/https 地址。', '获取模型列表', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
                $urlBox.Focus()
                return
            }
            $urlBox.Text = $fetchUrl
            $fetchKey = $keyBox.Text.Trim()
            $previousCursor = $dialogWindow.Cursor
            $dialogWindow.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
            try {
                $listResult = Get-AgentModelList -BaseUrl $fetchUrl -ApiKey $fetchKey -TimeoutSeconds 10
            } finally {
                $dialogWindow.Cursor = $previousCursor
            }
            if (-not $listResult['ok']) {
                $statusLabel.Text = '获取失败: ' + [string]$listResult['error']
                $statusLabel.ForeColor = $colorError
                [System.Windows.Forms.MessageBox]::Show($dialogWindow, ('获取模型列表失败: ' + [string]$listResult['error']), '获取模型列表', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
                return
            }
            $modelIds = @()
            $seenModels = @{}
            foreach ($modelItem in @($listResult['models'])) {
                $modelId = [string]$modelItem
                if ([string]::IsNullOrWhiteSpace($modelId)) { continue }
                if ($seenModels.ContainsKey($modelId)) { continue }
                $seenModels[$modelId] = $true
                $modelIds += $modelId
            }
            if ($modelIds.Count -eq 0) {
                $statusLabel.Text = '获取失败: 模型列表为空'
                $statusLabel.ForeColor = $colorError
                [System.Windows.Forms.MessageBox]::Show($dialogWindow, '模型列表为空，请确认接口地址和 API Key。', '获取模型列表', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
                return
            }
            $currentModelText = $modelBox.Text.Trim()
            $modelBox.Items.Clear()
            foreach ($modelId in $modelIds) { [void]$modelBox.Items.Add($modelId) }
            if (-not [string]::IsNullOrWhiteSpace($currentModelText) -and $modelBox.FindStringExact($currentModelText) -ge 0) {
                $modelBox.SelectedItem = $currentModelText
            } elseif ([string]::IsNullOrWhiteSpace($currentModelText)) {
                $modelBox.SelectedIndex = 0
            } else {
                $modelBox.Text = $currentModelText
            }
            $statusLabel.Text = "已获取 $($modelIds.Count) 个模型，请选择或直接输入模型 ID。"
            $statusLabel.ForeColor = $colorAssistant
        })

        $cancelButton = [System.Windows.Forms.Button]::new()
        $cancelButton.Text = '取消'
        $cancelButton.Size = [System.Drawing.Size]::new(94, 34)
        $cancelButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $cancelButton.BackColor = $colorPanel
        $cancelButton.FlatAppearance.BorderSize = 1
        $cancelButton.FlatAppearance.MouseOverBackColor = $colorButtonHover
        $cancelButton.FlatAppearance.MouseDownBackColor = $colorButtonDown
        $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
        $buttonPanel.Controls.Add($cancelButton)

        $saveButton = [System.Windows.Forms.Button]::new()
        $saveButton.Text = '保存'
        $saveButton.Size = [System.Drawing.Size]::new(94, 34)
        $saveButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $saveButton.BackColor = $colorAccent
        $saveButton.ForeColor = [System.Drawing.Color]::White
        $saveButton.FlatAppearance.BorderSize = 0
        $saveButton.FlatAppearance.MouseOverBackColor = $colorAccentDark
        $saveButton.FlatAppearance.MouseDownBackColor = $colorAccentDarker
        $saveButton.Add_Click({
            $uiContext = $script:settingsUi
            $dialogWindow = $uiContext['dialog']
            $workDirBox = $uiContext['workDirTextBox']
            $newWorkDir = [System.Environment]::ExpandEnvironmentVariables($workDirBox.Text.Trim())
            if ([string]::IsNullOrWhiteSpace($newWorkDir)) { $newWorkDir = $scriptDirectory }
            if (-not [System.IO.Path]::IsPathRooted($newWorkDir)) {
                $newWorkDir = [System.IO.Path]::Combine($scriptDirectory, $newWorkDir)
            }
            try { $newWorkDir = [System.IO.Path]::GetFullPath($newWorkDir) } catch { }
            if (-not [System.IO.Directory]::Exists($newWorkDir)) {
                [System.Windows.Forms.MessageBox]::Show($dialogWindow, "工作目录不存在: $newWorkDir", 'MyLLMAgent 设置', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
                $workDirBox.Focus()
                return
            }

            $selectedSource = if ($uiContext['manualRadio'].Checked) { 'manual' } else { 'auto' }
            $newConfig = Copy-AgentConfigDictionary -Source $script:agentConfig
            $newConfig['workingDirectory'] = $newWorkDir
            $savedLines = @()
            if ($selectedSource -eq 'manual') {
                $baseUrlBox = $uiContext['baseUrlTextBox']
                $apiKeyBox = $uiContext['apiKeyTextBox']
                $modelBox = $uiContext['modelComboBox']
                $newBaseUrl = ConvertTo-NormalizedBaseUrl -BaseUrl $baseUrlBox.Text
                $parsedUri = $null
                if (-not [System.Uri]::TryCreate($newBaseUrl, [System.UriKind]::Absolute, [ref]$parsedUri) -or ($parsedUri.Scheme -ne 'http' -and $parsedUri.Scheme -ne 'https')) {
                    [System.Windows.Forms.MessageBox]::Show($dialogWindow, '接口地址不是有效的 http/https 地址。', 'MyLLMAgent 设置', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
                    $baseUrlBox.Focus()
                    return
                }
                if ($newBaseUrl -notmatch '(?i)/v\d+[a-z0-9.]*$') {
                    [System.Windows.Forms.MessageBox]::Show($dialogWindow, "接口地址格式无效:`n$newBaseUrl", 'MyLLMAgent 设置', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
                    $baseUrlBox.Focus()
                    return
                }
                $newModelText = $modelBox.Text.Trim()
                if ([string]::IsNullOrWhiteSpace($newModelText)) {
                    [System.Windows.Forms.MessageBox]::Show($dialogWindow, '请选择或输入模型 ID。', 'MyLLMAgent 设置', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
                    $modelBox.Focus()
                    return
                }
                $newConfig['modelSource'] = 'manual'
                $newConfig['baseUrl'] = $newBaseUrl
                $newConfig['apiKey'] = $apiKeyBox.Text.Trim()
                $newConfig['model'] = $newModelText
                $savedLines += '模型来源: 手动配置'
                $savedLines += "接口地址: $newBaseUrl"
                $savedLines += "模型: $newModelText"
            } else {
                $newConfig['modelSource'] = 'auto'
                $savedLines += '模型来源: 自动识别 .codebuddy\models.json'
                $savedLines += "模型文件: $($script:modelsJsonPath)"
                $savedLines += "自动识别状态: $($uiContext['autoStatusText'])"
            }

            try {
                Save-Agent-ConfigFile -Config $newConfig
            } catch {
                [System.Windows.Forms.MessageBox]::Show($dialogWindow, ('保存配置文件失败: ' + $_.Exception.Message), 'MyLLMAgent 设置', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
                return
            }

            $script:agentConfig = $newConfig
            $script:selectedModel = [string]$newConfig['model']
            $script:selectedModelOption = $null
            Copy-AgentManualConfigToActive
            # 全局默认工作目录变更时，同步尚未单独设置目录的会话
            foreach ($sessionId in @($script:sessionOrder.ToArray())) {
                $existingSession = Get-Agent-Session -SessionId $sessionId
                if ($null -ne $existingSession -and -not [bool]$existingSession['customWorkingDirectory']) {
                    $existingSession['workingDirectory'] = $newWorkDir
                }
            }
            Update-Agent-HeaderInfo
            $savedLines += "全局默认工作目录: $newWorkDir"
            $savedLines += "配置文件: $($script:configFilePath)"
            $script:settingsReloadMode = $selectedSource
            $activeSession = Get-Agent-Session
            if ($null -ne $activeSession) {
                Add-Agent-ChatBlock -Session $activeSession -Title '系统' -Body ("设置已保存。`n" + ($savedLines -join "`n")) -TitleColor $colorMuted -BodyColor $colorText -ForceScroll $true
            }
            $dialogWindow.DialogResult = [System.Windows.Forms.DialogResult]::OK
            $dialogWindow.Close()
        })
        $buttonPanel.Controls.Add($saveButton)

        $dialog.AcceptButton = $saveButton
        $dialog.CancelButton = $cancelButton
        $script:settingsReloadMode = ''
        try {
            [void]$dialog.ShowDialog($script:mainForm)
        } finally {
            try { $dialog.Dispose() } catch { }
            $script:settingsUi = $null
        }

        $reloadMode = [string]$script:settingsReloadMode
        if ($reloadMode -eq 'manual') {
            Copy-AgentManualConfigToActive
            Start-Agent-ModelLoad
        } elseif ($reloadMode -eq 'auto') {
            $autoResult = Load-Agent-ModelFromModelsJson
            if (-not $autoResult['ok']) {
                $activeSession = Get-Agent-Session
                if ($null -ne $activeSession) {
                    Add-Agent-ChatBlock -Session $activeSession -Title '提示' -Body ("读取 models.json 失败（$($autoResult['path'])）：$($autoResult['error'])。已回退到手动接口配置。") -TitleColor $colorNotice -BodyColor $colorNotice
                }
                Copy-AgentManualConfigToActive
                Start-Agent-ModelLoad
            } else {
                $activeSession = Get-Agent-Session
                if ($null -ne $activeSession -and -not [bool]$activeSession['busy']) {
                    Update-Agent-IdleStatus -Session $activeSession
                }
            }
        }
    }

    # 主窗口
    $mainForm = [System.Windows.Forms.Form]::new()
    $script:mainForm = $mainForm
    $mainForm.Text = 'MyLLMAgent 本地 Agent'
    $mainForm.Size = [System.Drawing.Size]::new(1180, 840)
    $mainForm.MinimumSize = [System.Drawing.Size]::new(900, 640)
    $mainForm.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $mainForm.Font = $mainFont
    $mainForm.BackColor = $colorBackground
    $mainForm.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::None
    $mainForm.KeyPreview = $true
    Enable-Double-Buffered $mainForm | Out-Null

    # 应用图标：蓝色圆形 + 白色 A
    $appIconBitmap = [System.Drawing.Bitmap]::new(32, 32)
    $appIconGraphics = [System.Drawing.Graphics]::FromImage($appIconBitmap)
    $appIconGraphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $appIconGraphics.Clear([System.Drawing.Color]::Transparent)
    $appIconBrush = [System.Drawing.SolidBrush]::new($colorAccent)
    $appIconGraphics.FillEllipse($appIconBrush, 1, 1, 30, 30)
    $appIconFont = [System.Drawing.Font]::new($mainForm.Font.FontFamily, 15, [System.Drawing.FontStyle]::Bold)
    $appIconFormat = [System.Drawing.StringFormat]::new()
    $appIconFormat.Alignment = [System.Drawing.StringAlignment]::Center
    $appIconFormat.LineAlignment = [System.Drawing.StringAlignment]::Center
    $appIconRect = [System.Drawing.RectangleF]::new(0, 2, 32, 28)
    $appIconGraphics.DrawString('A', $appIconFont, [System.Drawing.Brushes]::White, $appIconRect, $appIconFormat)
    try { $appIconBrush.Dispose() } catch { }
    try { $appIconFont.Dispose() } catch { }
    try { $appIconFormat.Dispose() } catch { }
    try { $appIconGraphics.Dispose() } catch { }
    $appWindowIcon = [System.Drawing.Icon]::FromHandle($appIconBitmap.GetHicon())
    $mainForm.Icon = $appWindowIcon

    # 主布局：顶部信息栏 + 页签/模型栏 + 对话历史 + 消息队列 + 输入区域
    $mainLayout = [System.Windows.Forms.TableLayoutPanel]::new()
    $mainLayout.Dock = [System.Windows.Forms.DockStyle]::Fill
    $mainLayout.ColumnCount = 1
    $mainLayout.RowCount = 5
    [void]$mainLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
    [void]$mainLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 38))
    [void]$mainLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 42))
    [void]$mainLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
    [void]$mainLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::AutoSize, 0))
    [void]$mainLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 112))
    $mainLayout.Margin = [System.Windows.Forms.Padding]::Empty
    $mainForm.Controls.Add($mainLayout)

    # 顶部信息栏（不再重复显示与窗口标题相同的标题文字）
    $headerPanel = [System.Windows.Forms.Panel]::new()
    $headerPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
    $headerPanel.BackColor = [System.Drawing.Color]::White
    $headerPanel.Padding = [System.Windows.Forms.Padding]::new(16, 3, 12, 3)
    $headerPanel.Margin = [System.Windows.Forms.Padding]::Empty
    $headerPanel.Add_Paint({
        param($EventSender, $PaintEventArgs)
        $borderPen = [System.Drawing.Pen]::new($colorBorder, 1)
        try {
            $PaintEventArgs.Graphics.DrawLine($borderPen, 0, $EventSender.ClientSize.Height - 1, $EventSender.ClientSize.Width, $EventSender.ClientSize.Height - 1)
        } finally {
            $borderPen.Dispose()
        }
    })
    $mainLayout.Controls.Add($headerPanel, 0, 0)

    $headerLayout = [System.Windows.Forms.TableLayoutPanel]::new()
    $headerLayout.Dock = [System.Windows.Forms.DockStyle]::Fill
    $headerLayout.ColumnCount = 2
    $headerLayout.RowCount = 1
    [void]$headerLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
    [void]$headerLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::AutoSize))
    [void]$headerLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
    $headerLayout.Margin = [System.Windows.Forms.Padding]::Empty
    $headerPanel.Controls.Add($headerLayout)

    $subtitleLabel = [System.Windows.Forms.Label]::new()
    $subtitleLabel.Text = ''
    $subtitleLabel.Font = $smallFont
    $subtitleLabel.ForeColor = $colorMuted
    $subtitleLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
    $subtitleLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $subtitleLabel.AutoEllipsis = $true
    $subtitleLabel.Margin = [System.Windows.Forms.Padding]::new(0, 0, 8, 0)
    $headerLayout.Controls.Add($subtitleLabel, 0, 0)
    $script:subtitleLabel = $subtitleLabel

    $headerButtons = [System.Windows.Forms.FlowLayoutPanel]::new()
    $headerButtons.AutoSize = $true
    $headerButtons.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $headerButtons.WrapContents = $false
    $headerButtons.FlowDirection = [System.Windows.Forms.FlowDirection]::LeftToRight
    $headerButtons.Anchor = [System.Windows.Forms.AnchorStyles]::Right
    $headerButtons.Margin = [System.Windows.Forms.Padding]::Empty
    $headerButtons.Padding = [System.Windows.Forms.Padding]::new(0, 2, 0, 0)
    $headerLayout.Controls.Add($headerButtons, 1, 0)

    $tokenLabel = [System.Windows.Forms.Label]::new()
    $tokenLabel.Text = 'Token: 0'
    $tokenLabel.Font = $smallFont
    $tokenLabel.ForeColor = $colorMuted
    $tokenLabel.AutoSize = $true
    $tokenLabel.Anchor = [System.Windows.Forms.AnchorStyles]::Left
    $tokenLabel.Margin = [System.Windows.Forms.Padding]::new(0, 8, 10, 0)
    $headerButtons.Controls.Add($tokenLabel)
    $script:tokenLabel = $tokenLabel

    $statusLabel = [System.Windows.Forms.Label]::new()
    $statusLabel.Text = '就绪'
    $statusLabel.Font = $smallFont
    $statusLabel.ForeColor = $colorMuted
    $statusLabel.AutoSize = $true
    $statusLabel.Anchor = [System.Windows.Forms.AnchorStyles]::Left
    $statusLabel.Margin = [System.Windows.Forms.Padding]::new(0, 8, 10, 0)
    $headerButtons.Controls.Add($statusLabel)
    $script:statusLabel = $statusLabel

    $settingsButton = [System.Windows.Forms.Button]::new()
    $settingsButton.Text = '设置'
    $settingsButton.Size = [System.Drawing.Size]::new(74, 30)
    $settingsButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $settingsButton.BackColor = $colorPanel
    $settingsButton.ForeColor = $colorText
    $settingsButton.FlatAppearance.BorderSize = 1
    $settingsButton.FlatAppearance.MouseOverBackColor = $colorButtonHover
    $settingsButton.FlatAppearance.MouseDownBackColor = $colorButtonDown
    $settingsButton.Margin = [System.Windows.Forms.Padding]::new(0, 1, 0, 0)
    $settingsButton.Add_Click({
        Show-Agent-SettingsDialog
        if ($null -ne $script:inputTextBox -and -not $script:inputTextBox.IsDisposed) {
            $script:inputTextBox.Focus()
        }
    })
    $headerButtons.Controls.Add($settingsButton)
    $script:settingsButton = $settingsButton

    $sessionDirButton = [System.Windows.Forms.Button]::new()
    $sessionDirButton.Text = '会话目录'
    $sessionDirButton.Size = [System.Drawing.Size]::new(82, 30)
    $sessionDirButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $sessionDirButton.BackColor = $colorPanel
    $sessionDirButton.ForeColor = $colorText
    $sessionDirButton.FlatAppearance.BorderSize = 1
    $sessionDirButton.FlatAppearance.MouseOverBackColor = $colorButtonHover
    $sessionDirButton.FlatAppearance.MouseDownBackColor = $colorButtonDown
    $sessionDirButton.Margin = [System.Windows.Forms.Padding]::new(0, 1, 8, 0)
    $sessionDirButton.Add_Click({
        Open-Agent-SessionWorkingDirectoryDialog -SessionId $script:activeSessionId
        if ($null -ne $script:inputTextBox -and -not $script:inputTextBox.IsDisposed) {
            $script:inputTextBox.Focus()
        }
    })
    # 将“会话目录”按钮放在“设置”按钮左侧
    $headerButtons.Controls.Add($sessionDirButton)
    $headerButtons.Controls.SetChildIndex($sessionDirButton, $headerButtons.Controls.Count - 2)

    # 页签与模型选择栏
    $tabBarPanel = [System.Windows.Forms.Panel]::new()
    $tabBarPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
    $tabBarPanel.BackColor = $colorPanel
    $tabBarPanel.Margin = [System.Windows.Forms.Padding]::Empty
    $tabBarPanel.Add_Paint({
        param($EventSender, $PaintEventArgs)
        $borderPen = [System.Drawing.Pen]::new($colorBorder, 1)
        try {
            $PaintEventArgs.Graphics.DrawLine($borderPen, 0, $EventSender.ClientSize.Height - 1, $EventSender.ClientSize.Width, $EventSender.ClientSize.Height - 1)
        } finally {
            $borderPen.Dispose()
        }
    })
    $mainLayout.Controls.Add($tabBarPanel, 0, 1)

    $tabBarLayout = [System.Windows.Forms.TableLayoutPanel]::new()
    $tabBarLayout.Dock = [System.Windows.Forms.DockStyle]::Fill
    $tabBarLayout.ColumnCount = 2
    $tabBarLayout.RowCount = 1
    [void]$tabBarLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
    [void]$tabBarLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::AutoSize))
    [void]$tabBarLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
    $tabBarLayout.Margin = [System.Windows.Forms.Padding]::Empty
    $tabBarLayout.Padding = [System.Windows.Forms.Padding]::new(8, 0, 8, 0)
    $tabBarPanel.Controls.Add($tabBarLayout)

    $tabFlow = [System.Windows.Forms.FlowLayoutPanel]::new()
    $tabFlow.Dock = [System.Windows.Forms.DockStyle]::Fill
    $tabFlow.FlowDirection = [System.Windows.Forms.FlowDirection]::LeftToRight
    $tabFlow.WrapContents = $false
    $tabFlow.AutoScroll = $true
    $tabFlow.BackColor = $colorPanel
    $tabFlow.Margin = [System.Windows.Forms.Padding]::Empty
    $tabFlow.Padding = [System.Windows.Forms.Padding]::new(0, 0, 0, 0)
    $tabBarLayout.Controls.Add($tabFlow, 0, 0)
    $script:tabFlow = $tabFlow

    $newTabButton = [System.Windows.Forms.Button]::new()
    $newTabButton.Text = '+'
    $newTabButton.Font = [System.Drawing.Font]::new('Microsoft YaHei', 12, [System.Drawing.FontStyle]::Bold)
    $newTabButton.Size = [System.Drawing.Size]::new(30, 28)
    $newTabButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $newTabButton.BackColor = $colorPanel
    $newTabButton.ForeColor = $colorMuted
    $newTabButton.FlatAppearance.BorderSize = 0
    $newTabButton.FlatAppearance.MouseOverBackColor = $colorButtonHover
    $newTabButton.FlatAppearance.MouseDownBackColor = $colorButtonDown
    $newTabButton.Margin = [System.Windows.Forms.Padding]::new(2, 6, 0, 0)
    $newTabButton.Add_Click({
        $newSession = New-Agent-Session -Select
        if ($null -ne $script:inputTextBox -and -not $script:inputTextBox.IsDisposed) {
            $script:inputTextBox.Focus()
        }
    })
    $tabFlow.Controls.Add($newTabButton)
    $script:newTabButton = $newTabButton

    # 页签右键菜单：重命名、关闭当前 / 其他 / 全部页签
    $tabMenuRenameItem = [System.Windows.Forms.ToolStripMenuItem]::new()
    $tabMenuRenameItem.Text = '重命名对话'
    $tabMenuRenameItem.Add_Click({
        param($EventSender, $EventArgs)
        if (-not [string]::IsNullOrEmpty($script:tabMenuSessionId)) { Rename-Agent-Session -SessionId $script:tabMenuSessionId }
    })
    $tabMenuSetDirItem = [System.Windows.Forms.ToolStripMenuItem]::new()
    $tabMenuSetDirItem.Text = '设置工作目录...'
    $tabMenuSetDirItem.Add_Click({
        param($EventSender, $EventArgs)
        if (-not [string]::IsNullOrEmpty($script:tabMenuSessionId)) { Open-Agent-SessionWorkingDirectoryDialog -SessionId $script:tabMenuSessionId }
    })
    $tabMenuResetDirItem = [System.Windows.Forms.ToolStripMenuItem]::new()
    $tabMenuResetDirItem.Text = '恢复默认工作目录'
    $tabMenuResetDirItem.Add_Click({
        param($EventSender, $EventArgs)
        if (-not [string]::IsNullOrEmpty($script:tabMenuSessionId)) { Set-Agent-SessionWorkingDirectory -SessionId $script:tabMenuSessionId -ResetDefault }
    })
    $tabMenuCloseItem = [System.Windows.Forms.ToolStripMenuItem]::new()
    $tabMenuCloseItem.Text = '关闭当前页签'
    $tabMenuCloseItem.Add_Click({
        param($EventSender, $EventArgs)
        if (-not [string]::IsNullOrEmpty($script:tabMenuSessionId)) { Close-Agent-Session -SessionId $script:tabMenuSessionId }
    })
    $tabMenuCloseOthersItem = [System.Windows.Forms.ToolStripMenuItem]::new()
    $tabMenuCloseOthersItem.Text = '关闭其他页签'
    $tabMenuCloseOthersItem.Add_Click({
        param($EventSender, $EventArgs)
        if (-not [string]::IsNullOrEmpty($script:tabMenuSessionId)) { Close-Other-Agent-Sessions -SessionId $script:tabMenuSessionId }
    })
    $tabMenuCloseAllItem = [System.Windows.Forms.ToolStripMenuItem]::new()
    $tabMenuCloseAllItem.Text = '关闭全部页签'
    $tabMenuCloseAllItem.Add_Click({
        param($EventSender, $EventArgs)
        Close-All-Agent-Sessions
    })
    $tabContextMenu = [System.Windows.Forms.ContextMenuStrip]::new()
    $tabContextMenu.Items.Add($tabMenuRenameItem) | Out-Null
    $tabContextMenu.Items.Add($tabMenuSetDirItem) | Out-Null
    $tabContextMenu.Items.Add($tabMenuResetDirItem) | Out-Null
    $tabContextMenu.Items.Add([System.Windows.Forms.ToolStripSeparator]::new()) | Out-Null
    $tabContextMenu.Items.Add($tabMenuCloseItem) | Out-Null
    $tabContextMenu.Items.Add($tabMenuCloseOthersItem) | Out-Null
    $tabContextMenu.Items.Add($tabMenuCloseAllItem) | Out-Null
    $tabContextMenu.Add_Opening({
        param($EventSender, $CancelEventArgs)
        $sourceControl = $EventSender.SourceControl
        if ($null -ne $sourceControl -and -not [string]::IsNullOrEmpty([string]$sourceControl.Tag)) {
            $script:tabMenuSessionId = [string]$sourceControl.Tag
        } else {
            $script:tabMenuSessionId = $script:activeSessionId
        }
        $sessionCount = $script:sessionOrder.Count
        $targetSession = Get-Agent-Session -SessionId $script:tabMenuSessionId
        $hasSessionId = (-not [string]::IsNullOrEmpty($script:tabMenuSessionId))
        $EventSender.Items[1].Enabled = $hasSessionId
        $EventSender.Items[2].Enabled = ($hasSessionId -and $null -ne $targetSession -and [bool]$targetSession['customWorkingDirectory'])
        $EventSender.Items[4].Enabled = $hasSessionId
        $EventSender.Items[5].Enabled = ($sessionCount -gt 1)
        $EventSender.Items[6].Enabled = ($sessionCount -gt 0)
    })
    $script:tabContextMenu = $tabContextMenu

    $modelPanel = [System.Windows.Forms.TableLayoutPanel]::new()
    $modelPanel.AutoSize = $true
    $modelPanel.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $modelPanel.ColumnCount = 3
    $modelPanel.RowCount = 1
    $modelPanel.Margin = [System.Windows.Forms.Padding]::Empty
    $modelPanel.Anchor = [System.Windows.Forms.AnchorStyles]::Right
    [void]$modelPanel.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::AutoSize))
    [void]$modelPanel.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Absolute, 300))
    [void]$modelPanel.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::AutoSize))
    [void]$modelPanel.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 36))
    $tabBarLayout.Controls.Add($modelPanel, 1, 0)

    $modelLabel = [System.Windows.Forms.Label]::new()
    $modelLabel.Text = '模型'
    $modelLabel.Font = $smallFont
    $modelLabel.ForeColor = $colorMuted
    $modelLabel.AutoSize = $true
    $modelLabel.Anchor = [System.Windows.Forms.AnchorStyles]::Left
    $modelLabel.Margin = [System.Windows.Forms.Padding]::new(0, 0, 6, 0)
    $modelPanel.Controls.Add($modelLabel, 0, 0)

    $modelComboBox = [System.Windows.Forms.ComboBox]::new()
    $modelComboBox.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $modelComboBox.Font = $smallFont
    $modelComboBox.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $modelComboBox.DropDownWidth = 560
    $modelComboBox.Margin = [System.Windows.Forms.Padding]::new(0, 6, 6, 6)
    $modelComboBox.Anchor = [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $modelComboBox.Add_SelectedIndexChanged({
        param($EventSender, $EventArgs)
        if ($script:modelComboUpdating) { return }
        $selectedIndex = $EventSender.SelectedIndex
        if ($selectedIndex -lt 0 -or $selectedIndex -ge $script:modelOptions.Count) { return }
        $option = $script:modelOptions[$selectedIndex]
        Set-Agent-ActiveModelOption -Option $option -Persist
    })
    $modelPanel.Controls.Add($modelComboBox, 1, 0)
    $script:modelComboBox = $modelComboBox

    $refreshModelsButton = [System.Windows.Forms.Button]::new()
    $refreshModelsButton.Text = '刷新'
    $refreshModelsButton.Font = $smallFont
    $refreshModelsButton.Size = [System.Drawing.Size]::new(60, 26)
    $refreshModelsButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $refreshModelsButton.BackColor = $colorBackground
    $refreshModelsButton.ForeColor = $colorText
    $refreshModelsButton.FlatAppearance.BorderSize = 1
    $refreshModelsButton.FlatAppearance.MouseOverBackColor = $colorButtonHover
    $refreshModelsButton.FlatAppearance.MouseDownBackColor = $colorButtonDown
    $refreshModelsButton.Margin = [System.Windows.Forms.Padding]::new(0, 6, 0, 4)
    $refreshModelsButton.Add_Click({
        Refresh-Agent-ModelSource
    })
    $modelPanel.Controls.Add($refreshModelsButton, 2, 0)
    $script:refreshModelsButton = $refreshModelsButton

    # 对话历史区域
    $chatOuterPanel = [System.Windows.Forms.Panel]::new()
    $chatOuterPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
    $chatOuterPanel.BackColor = $colorBackground
    $chatOuterPanel.Padding = [System.Windows.Forms.Padding]::new(12, 8, 12, 8)
    $chatOuterPanel.Margin = [System.Windows.Forms.Padding]::Empty
    $mainLayout.Controls.Add($chatOuterPanel, 0, 2)

    $chatCard = [System.Windows.Forms.Panel]::new()
    $chatCard.Dock = [System.Windows.Forms.DockStyle]::Fill
    $chatCard.BackColor = [System.Drawing.Color]::White
    $chatCard.Padding = [System.Windows.Forms.Padding]::new(14, 12, 8, 12)
    $chatOuterPanel.Controls.Add($chatCard)
    $script:chatCard = $chatCard

    # 消息队列区域
    $queuePanel = [System.Windows.Forms.TableLayoutPanel]::new()
    $queuePanel.Dock = [System.Windows.Forms.DockStyle]::Fill
    $queuePanel.AutoSize = $true
    $queuePanel.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
    $queuePanel.AutoScroll = $true
    $queuePanel.ColumnCount = 1
    $queuePanel.RowCount = 0
    $queuePanel.BackColor = $colorBackground
    $queuePanel.Padding = [System.Windows.Forms.Padding]::new(12, 0, 12, 4)
    $queuePanel.Margin = [System.Windows.Forms.Padding]::Empty
    $queuePanel.MaximumSize = [System.Drawing.Size]::new(0, 158)
    $mainLayout.Controls.Add($queuePanel, 0, 3)
    $script:queuePanel = $queuePanel

    # 输入区域
    $inputPanel = [System.Windows.Forms.Panel]::new()
    $inputPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
    $inputPanel.BackColor = $colorPanel
    $inputPanel.Padding = [System.Windows.Forms.Padding]::new(12, 8, 12, 10)
    $inputPanel.Margin = [System.Windows.Forms.Padding]::Empty
    $inputPanel.Add_Paint({
        param($EventSender, $PaintEventArgs)
        $borderPen = [System.Drawing.Pen]::new($colorBorder, 1)
        try {
            $PaintEventArgs.Graphics.DrawLine($borderPen, 0, 0, $EventSender.ClientSize.Width, 0)
        } finally {
            $borderPen.Dispose()
        }
    })
    $mainLayout.Controls.Add($inputPanel, 0, 4)

    $inputLayout = [System.Windows.Forms.TableLayoutPanel]::new()
    $inputLayout.Dock = [System.Windows.Forms.DockStyle]::Fill
    $inputLayout.ColumnCount = 2
    $inputLayout.RowCount = 2
    [void]$inputLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
    [void]$inputLayout.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Absolute, 112))
    [void]$inputLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
    [void]$inputLayout.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Absolute, 22))
    $inputLayout.Margin = [System.Windows.Forms.Padding]::Empty
    $inputPanel.Controls.Add($inputLayout)

    $inputTextBox = [System.Windows.Forms.TextBox]::new()
    $inputTextBox.Multiline = $true
    $inputTextBox.AcceptsReturn = $true
    $inputTextBox.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
    $inputTextBox.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $inputTextBox.Font = $mainFont
    $inputTextBox.BackColor = [System.Drawing.Color]::White
    $inputTextBox.ForeColor = $colorText
    $inputTextBox.Dock = [System.Windows.Forms.DockStyle]::Fill
    $inputTextBox.Margin = [System.Windows.Forms.Padding]::new(0, 0, 8, 0)
    $inputTextBox.AllowDrop = $true
    $inputTextBox.Add_KeyDown({
        param($EventSender, $KeyEventArgs)
        if ($KeyEventArgs.KeyCode -eq [System.Windows.Forms.Keys]::Enter -and -not $KeyEventArgs.Shift) {
            $KeyEventArgs.SuppressKeyPress = $true
            $KeyEventArgs.Handled = $true
            Send-Agent-Input
        } elseif ($KeyEventArgs.KeyCode -eq [System.Windows.Forms.Keys]::Escape) {
            $activeSession = Get-Agent-Session
            if ($null -ne $activeSession -and [bool]$activeSession['busy']) {
                $KeyEventArgs.SuppressKeyPress = $true
                $KeyEventArgs.Handled = $true
                Stop-Agent-Turn -Session $activeSession
            }
        }
    })
    $inputTextBox.Add_DragEnter({
        param($EventSender, $DragEventArgs)
        Set-AgentInputDropEffect -DragEventArgs $DragEventArgs
        if ($DragEventArgs.Effect -eq [System.Windows.Forms.DragDropEffects]::Copy) {
            $EventSender.BackColor = $colorDragHighlight
        }
    })
    $inputTextBox.Add_DragOver({
        param($EventSender, $DragEventArgs)
        Set-AgentInputDropEffect -DragEventArgs $DragEventArgs
    })
    $inputTextBox.Add_DragLeave({
        param($EventSender, $EventArgs)
        $EventSender.BackColor = [System.Drawing.Color]::White
    })
    $inputTextBox.Add_DragDrop({
        param($EventSender, $DragEventArgs)
        $EventSender.BackColor = [System.Drawing.Color]::White
        $dataObject = $DragEventArgs.Data
        $droppedText = ''
        if ($null -ne $dataObject -and $dataObject.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
            $fileDrop = $dataObject.GetData([System.Windows.Forms.DataFormats]::FileDrop)
            $fileParts = @()
            foreach ($filePath in @($fileDrop)) {
                if (-not [string]::IsNullOrWhiteSpace([string]$filePath)) {
                    $fileParts += ('"' + [string]$filePath + '"')
                }
            }
            if ($fileParts.Count -gt 0) { $droppedText = ($fileParts -join ' ') + ' ' }
        } elseif ($null -ne $dataObject -and $dataObject.GetDataPresent([System.Windows.Forms.DataFormats]::UnicodeText)) {
            $droppedText = [string]$dataObject.GetData([System.Windows.Forms.DataFormats]::UnicodeText)
        } elseif ($null -ne $dataObject -and $dataObject.GetDataPresent([System.Windows.Forms.DataFormats]::Text)) {
            $droppedText = [string]$dataObject.GetData([System.Windows.Forms.DataFormats]::Text)
        }
        if (-not [string]::IsNullOrEmpty($droppedText)) {
            $insertPosition = $EventSender.SelectionStart
            $EventSender.SelectedText = $droppedText
            $EventSender.SelectionStart = $insertPosition + $droppedText.Length
            $EventSender.Focus() | Out-Null
        }
    })
    $inputLayout.Controls.Add($inputTextBox, 0, 0)
    $script:inputTextBox = $inputTextBox

    $buttonStack = [System.Windows.Forms.TableLayoutPanel]::new()
    $buttonStack.Dock = [System.Windows.Forms.DockStyle]::Fill
    $buttonStack.ColumnCount = 1
    $buttonStack.RowCount = 2
    [void]$buttonStack.ColumnStyles.Add([System.Windows.Forms.ColumnStyle]::new([System.Windows.Forms.SizeType]::Percent, 100))
    [void]$buttonStack.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Percent, 56))
    [void]$buttonStack.RowStyles.Add([System.Windows.Forms.RowStyle]::new([System.Windows.Forms.SizeType]::Percent, 44))
    $buttonStack.Margin = [System.Windows.Forms.Padding]::Empty
    $inputLayout.Controls.Add($buttonStack, 1, 0)

    $sendButton = [System.Windows.Forms.Button]::new()
    $sendButton.Text = '发送'
    $sendButton.Font = $sendFont
    $sendButton.Dock = [System.Windows.Forms.DockStyle]::Fill
    $sendButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $sendButton.BackColor = $colorAccent
    $sendButton.ForeColor = [System.Drawing.Color]::White
    $sendButton.FlatAppearance.BorderSize = 0
    $sendButton.FlatAppearance.MouseOverBackColor = $colorAccentDark
    $sendButton.FlatAppearance.MouseDownBackColor = $colorAccentDarker
    $sendButton.Margin = [System.Windows.Forms.Padding]::new(0, 0, 0, 2)
    $sendButton.Add_Click({
        Send-Agent-Input
    })
    $buttonStack.Controls.Add($sendButton, 0, 0)
    $script:sendButton = $sendButton

    $stopButton = [System.Windows.Forms.Button]::new()
    $stopButton.Text = '停止'
    $stopButton.Font = $smallFont
    $stopButton.Dock = [System.Windows.Forms.DockStyle]::Fill
    $stopButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $stopButton.BackColor = $colorStop
    $stopButton.ForeColor = [System.Drawing.Color]::White
    $stopButton.FlatAppearance.BorderSize = 0
    $stopButton.FlatAppearance.MouseOverBackColor = $colorStopDark
    $stopButton.FlatAppearance.MouseDownBackColor = $colorStopDarker
    $stopButton.Enabled = $false
    $stopButton.Margin = [System.Windows.Forms.Padding]::new(0, 2, 0, 0)
    $stopButton.Add_Click({
        $activeSession = Get-Agent-Session
        if ($null -ne $activeSession) {
            Stop-Agent-Turn -Session $activeSession
        }
    })
    $buttonStack.Controls.Add($stopButton, 0, 1)
    $script:stopButton = $stopButton

    $inputHintLabel = [System.Windows.Forms.Label]::new()
    $inputHintLabel.Text = 'Enter 发送（忙碌时加入队列）/ Shift+Enter 换行 / Esc 停止；支持拖入文件或文本'
    $inputHintLabel.Font = $smallFont
    $inputHintLabel.ForeColor = $colorMuted
    $inputHintLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
    $inputHintLabel.TextAlign = [System.Drawing.ContentAlignment]::BottomLeft
    $inputHintLabel.AutoEllipsis = $true
    $inputHintLabel.Margin = [System.Windows.Forms.Padding]::new(0, 2, 0, 0)
    $inputLayout.Controls.Add($inputHintLabel, 0, 1)
    $inputLayout.SetColumnSpan($inputHintLabel, 2)

    # 窗口显示时初始化模型来源、欢迎信息和焦点
    $mainForm.Add_Shown({
        param($EventSender, $EventArgs)
        try {
            $script:selectedModel = [string]$script:agentConfig['model']
            $startupNotice = ''
            $needManualModelLoad = $false
            if ([string]$script:agentConfig['modelSource'] -eq 'auto') {
                $autoResult = Load-Agent-ModelFromModelsJson
                if (-not $autoResult['ok']) {
                    $startupNotice = "自动识别 models.json 失败（$($autoResult['path'])）：$($autoResult['error'])。已回退到手动接口配置。"
                    Copy-AgentManualConfigToActive
                    $needManualModelLoad = $true
                }
            } else {
                Copy-AgentManualConfigToActive
                $needManualModelLoad = $true
            }
            if ($script:sessionOrder.Count -eq 0) {
                New-Agent-Session -Select | Out-Null
            }
            if (-not [string]::IsNullOrEmpty($startupNotice)) {
                $activeSession = Get-Agent-Session
                if ($null -ne $activeSession) {
                    Add-Agent-ChatBlock -Session $activeSession -Title '提示' -Body $startupNotice -TitleColor $colorNotice -BodyColor $colorNotice
                }
            }
            Update-Agent-HeaderInfo
            $script:uiTimer.Start()
            if ($needManualModelLoad) {
                Start-Agent-ModelLoad
            } else {
                $activeSession = Get-Agent-Session
                if ($null -ne $activeSession) { Update-Agent-IdleStatus -Session $activeSession }
            }
            if ($null -ne $script:inputTextBox -and -not $script:inputTextBox.IsDisposed) {
                $script:inputTextBox.Focus()
            }
        } catch {
            [System.Windows.Forms.MessageBox]::Show($mainForm, ($_.Exception.Message), 'MyLLMAgent 初始化失败', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        }
    })

    # 全局快捷键：Esc 停止当前对话
    $mainForm.Add_KeyDown({
        param($EventSender, $KeyEventArgs)
        if ($KeyEventArgs.KeyCode -eq [System.Windows.Forms.Keys]::Escape) {
            $activeSession = Get-Agent-Session
            if ($null -ne $activeSession -and [bool]$activeSession['busy']) {
                $KeyEventArgs.SuppressKeyPress = $true
                $KeyEventArgs.Handled = $true
                Stop-Agent-Turn -Session $activeSession
            }
        }
    })

    # 关闭窗口时如果仍有后台任务，进行确认
    $mainForm.Add_FormClosing({
        param($EventSender, $FormClosingEventArgs)
        $hasBackgroundWork = ($script:agentRuntimeRegistry.Count -gt 0)
        if (-not $hasBackgroundWork) {
            foreach ($sessionId in @($script:sessionOrder.ToArray())) {
                $session = Get-Agent-Session -SessionId $sessionId
                if ($null -eq $session) { continue }
                if ([bool]$session['busy'] -or $null -ne $session['powerShell']) {
                    $hasBackgroundWork = $true
                    break
                }
            }
        }
        if ($hasBackgroundWork -and -not $script:allowClose) {
            $answer = [System.Windows.Forms.MessageBox]::Show($mainForm, '仍有对话或子 Agent 任务在运行，确定退出吗？', '退出确认', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
            if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) {
                $FormClosingEventArgs.Cancel = $true
                return
            }
            $script:allowClose = $true
        }
    })

    # 界面定时器：处理后台事件、子 Agent 通知和模型加载
    $script:uiTimer = [System.Windows.Forms.Timer]::new()
    $script:uiTimer.Interval = 150
    $script:uiTimer.Add_Tick({
        try {
            Update-Agent-Background
        } catch {
            $timerErrorText = '界面更新异常: ' + $_.Exception.Message
            $activeSession = Get-Agent-Session
            if ($null -ne $activeSession) {
                Set-Agent-Status -Session $activeSession -Text '内部错误' -Color $colorError
                if ($script:lastTimerError -ne $timerErrorText) {
                    $script:lastTimerError = $timerErrorText
                    Add-Agent-ChatBlock -Session $activeSession -Title '错误' -Body $timerErrorText -TitleColor $colorError -BodyColor $colorError -ForceScroll $true
                }
            }
        }
    })
} catch {
    Handle-Exception $_
    pause
    exit 1
}



# ———————————————————————————————— 5: 程序启动 ————————————————————————————————

try {
    # 程序启动
    [System.Windows.Forms.Application]::Run($mainForm)

    # 结束后清理资源
    $forceExitProcess = $false
    try { if ($null -ne $script:uiTimer) { $script:uiTimer.Stop(); $script:uiTimer.Dispose() } } catch { }

    # 清理模型列表加载线程
    if ($null -ne $script:modelLoadRuntime) {
        $modelRuntime = $script:modelLoadRuntime
        $modelCompleted = $false
        try {
            $modelCompleted = ($null -ne $modelRuntime['asyncResult'] -and $modelRuntime['asyncResult'].IsCompleted)
        } catch { $modelCompleted = $true }
        if ($modelCompleted) {
            try { [void]$modelRuntime['powerShell'].EndInvoke($modelRuntime['asyncResult']) } catch { }
            try { $modelRuntime['powerShell'].Dispose() } catch { }
            try { $modelRuntime['runspace'].Close() } catch { }
            try { $modelRuntime['runspace'].Dispose() } catch { }
        } else {
            try { [void]$modelRuntime['powerShell'].BeginStop($null, $null) } catch { }
            $forceExitProcess = $true
        }
        $script:modelLoadRuntime = $null
    }

    # 清理各会话的后台轮次
    if ($null -ne $script:sessions) {
        foreach ($sessionId in @($script:sessionOrder.ToArray())) {
            $session = $script:sessions[$sessionId]
            if ($null -eq $session) { continue }
            if ($null -ne $session['powerShell']) {
                $turnCompleted = $false
                try {
                    if ($null -ne $session['asyncResult'] -and $session['asyncResult'].IsCompleted) { $turnCompleted = $true }
                } catch { }
                if ($turnCompleted) {
                    try { $session['powerShell'].Dispose() } catch { }
                    try { if ($null -ne $session['runspace']) { $session['runspace'].Close() } } catch { }
                    try { if ($null -ne $session['runspace']) { $session['runspace'].Dispose() } } catch { }
                } else {
                    # 对话线程仍在等待模型响应时不阻塞退出，只请求停止，清理后直接结束进程
                    try { [void]$session['powerShell'].BeginStop($null, $null) } catch { }
                    $forceExitProcess = $true
                }
            }
        }
    }

    foreach ($abandoned in @($script:abandonedTurns.ToArray())) {
        $abandonedCompleted = $false
        try {
            $abandonedCompleted = ($null -eq $abandoned['asyncResult'] -or $abandoned['asyncResult'].IsCompleted)
        } catch { $abandonedCompleted = $true }
        if (-not $abandonedCompleted) {
            try { if ($null -ne $abandoned['powerShell']) { [void]$abandoned['powerShell'].BeginStop($null, $null) } } catch { }
            $forceExitProcess = $true
        } else {
            try { if ($null -ne $abandoned['powerShell'] -and $null -ne $abandoned['asyncResult']) { [void]$abandoned['powerShell'].EndInvoke($abandoned['asyncResult']) } } catch { }
            try { if ($null -ne $abandoned['powerShell']) { $abandoned['powerShell'].Dispose() } } catch { }
            try { if ($null -ne $abandoned['runspace']) { $abandoned['runspace'].Close() } } catch { }
            try { if ($null -ne $abandoned['runspace']) { $abandoned['runspace'].Dispose() } } catch { }
        }
    }
    $script:abandonedTurns.Clear()
    try { $script:agentRequestTracker.Clear() } catch { }
    try { $script:agentProcessTracker.Clear() } catch { }
    foreach ($jobId in @($script:agentRuntimeRegistry.Keys)) {
        $runtimeItem = $script:agentRuntimeRegistry[$jobId]
        if ($null -ne $runtimeItem) {
            $runtimeAsync = $runtimeItem['asyncResult']
            if ($null -ne $runtimeAsync -and -not $runtimeAsync.IsCompleted) {
                $forceExitProcess = $true
            }
        }
        Remove-SubAgentRuntime -Runtime $runtimeItem -Force
        try { $script:agentRuntimeRegistry.Remove($jobId) } catch { }
    }
    foreach ($jobId in @($script:agentSharedJobs.Keys)) {
        try { $script:agentSharedJobs.Remove($jobId) } catch { }
    }
    try { $mainForm.Dispose() } catch { }
    try { if ($null -ne $appWindowIcon) { $appWindowIcon.Dispose() } } catch { }
    try { if ($null -ne $appIconBitmap) { $appIconBitmap.Dispose() } } catch { }
    if ($forceExitProcess) {
        [System.Environment]::Exit(0)
    }
} catch {
    Handle-Exception $_
    pause
    exit 1
}
