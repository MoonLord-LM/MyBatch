@echo off
chcp 65001 >nul
setlocal disabledelayedexpansion
set "script=%~0" & set "script_path=%~f0" & set "script_dir=%~dp0" & set "script_name=%~n0" & set "script_name_ext=%~nx0"
set "param1=%~1" & set "param1_path=%~f1" & set "param1_dir=%~dp1" & set "param1_name=%~n1" & set "param1_ext=%~x1" & set "param1_name_ext=%~nx1"
setlocal enabledelayedexpansion
if /i "!cd!"=="!SystemRoot!\System32" ( cd /d "!script_dir!" )
powershell -NoProfile -Command "Write-Host '[ !script_name_ext! ]' -ForegroundColor Cyan" && echo.



powershell -NoProfile -Command "Write-Host '网页视频下载' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '支持输入视频链接单个下载，或者输入包含视频链接的 txt 文件路径批量下载' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '支持站点：' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '    YouTube / AcFun / Bilibili / X.com' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host 'Cookie 方案按优先级自动尝试：' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '    浏览器 CDP 端口 > 本地 Cookie 文件 > 无 Cookie' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '手动获取 Cookie 文件的插件：' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '    https://chromewebstore.google.com/detail/get-cookiestxt-locally/cclelndahbckbenkjhflpdbgdldlbecc' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '本地 Cookie 文件，命名为：' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '    www.youtube.com_cookies.txt / www.acfun.cn_cookies.txt / www.bilibili.com_cookies.txt / x.com_cookies.txt' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '浏览器 CDP 探测端口为 19222 和 9222，需浏览器已开启远程调试参数：' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '    --remote-debugging-port=19222' -ForegroundColor Green"
echo.



REM 检查 yt-dlp 组件
if exist "!script_dir!yt-dlp.exe" (
    set "ytdlp_path=!script_dir!yt-dlp.exe"
) else if exist "!cd!\yt-dlp.exe" (
    set "ytdlp_path=!cd!\yt-dlp.exe"
) else if exist "!script_dir!..\yt-dlp.exe" (
    set "ytdlp_path=!script_dir!..\yt-dlp.exe"
) else if exist "..\yt-dlp.exe" (
    set "ytdlp_path=..\yt-dlp.exe"
) else (
    set "ytdlp_path=yt-dlp"
)
"!ytdlp_path!" --version >nul 2>&1
if !errorlevel! neq 0 (
    echo 错误：缺少 yt-dlp 组件 & REM
    echo 请从 https://github.com/yt-dlp/yt-dlp 下载，然后把 yt-dlp.exe 放到脚本所在文件夹 & REM
    "explorer.exe" "https://github.com/yt-dlp/yt-dlp"
    echo.
    pause
    exit /b 1
)



set "input=!param1!"

call :init
goto :main_loop



:init
    "!ytdlp_path!" --update
    "!ytdlp_path!" --rm-cache-dir
    echo.
exit /b 0



:download_video
    set "input_url=%~1"
    call :parse_url "!input_url!"
    if !errorlevel! neq 0 (
        echo 不支持的链接: "!input_url!"
        echo.
        exit /b 1
    )

    call :select_cookie

    echo 站点: !site!
    echo Cookie 方案: !cookie_method!
    echo 在新窗口中下载: "!url!"

    set command1="!ytdlp_path!" ^
     !cookie_part! ^
     !site_extractor! ^
     --list-formats ^
     --verbose ^
     ""!url!""
    set command2="!ytdlp_path!" ^
     !cookie_part! ^
     !site_extractor! ^
     --concurrent-fragments 20 ^
     -f ""bestvideo+bestaudio/best"" ^
     --merge-output-format mp4 ^
     !embed_subs_part! ^
     --embed-thumbnail ^
     --embed-metadata ^
     --embed-chapters ^
     --embed-info-json ^
     --verbose ^
     ""!url!""

    start "" cmd /c "%command1% & %command2% || pause"
    echo.
exit /b 0



:download_video_list
    set "file_path=%~1"

    REM 计算总行数（即总有效链接数）
    set /a total_count=0
    for /f "usebackq tokens=*" %%a in ("!file_path!") do (
        set "line=%%a"
        REM 删除前后空白
        set "line=!line: =!"
        if not "!line!"=="" (
            set /a total_count+=1
        )
    )
    echo 视频总个数: !total_count!

    REM 初始化当前进度
    set /a current_count=0
    for /f "usebackq tokens=*" %%a in ("!file_path!") do (
        set "line=%%a"
        REM 删除前后空白
        set "line=!line: =!"
        if not "!line!"=="" (
            set /a current_count+=1
            echo 正在处理第 !current_count!/!total_count! 个链接...
            call :download_video "!line!"
        )
    )
exit /b 0



:parse_url
    set "url=%~1"
    set "site="
    set "host="
    set "local_cookie="
    set "site_extractor="
    set "embed_subs_part=--embed-subs"
    set "skip_strip=0"

    REM 识别站点
    echo "!url!" | findstr /L /C:"https://www.youtube.com/watch?v=" >nul
    if !errorlevel! equ 0 (
        set "site=youtube"
        set "host=youtube.com"
        set "local_cookie=www.youtube.com_cookies.txt"
        set "site_extractor=--extractor-args ""youtube:player_client=all"""
    )
    if "!site!"=="" (
        echo "!url!" | findstr /L /C:"https://www.acfun.cn/" >nul
        if !errorlevel! equ 0 (
            set "site=acfun"
            set "host=acfun.cn"
            set "local_cookie=www.acfun.cn_cookies.txt"
            set "embed_subs_part="
        )
    )
    if "!site!"=="" (
        echo "!url!" | findstr /L /C:"https://www.bilibili.com/" >nul
        if !errorlevel! equ 0 (
            set "site=bilibili"
            set "host=bilibili.com"
            set "local_cookie=www.bilibili.com_cookies.txt"
            set "embed_subs_part="
        )
    )
    if "!site!"=="" (
        echo "!url!" | findstr /L /C:"https://x.com/" >nul
        if !errorlevel! equ 0 (
            set "site=x"
            set "host=x.com"
            set "local_cookie=x.com_cookies.txt"
        )
    )
    if "!site!"=="" exit /b 1

    REM 按站点预处理 URL
    if "!site!"=="youtube" (
        REM 删除 & 和后面的内容
        if "!url!" neq "!url:&=!" (
            for /f "tokens=1 delims=&" %%i in ("!url!") do set "url=%%i"
        )
    )
    if "!site!"=="acfun" (
        REM 删除 ? 和后面的内容
        if "!url!" neq "!url:?=!" (
            for /f "tokens=1 delims=?" %%i in ("!url!") do set "url=%%i"
        )
    )
    if "!site!"=="bilibili" (
        REM festival 活动页链接（同时含 /festival/ 和 ?bvid=）直接原样传入 yt-dlp，不做处理
        echo "!url!" | findstr /L /C:"/festival/" >nul && echo "!url!" | findstr /L /C:"?bvid=" >nul && set "skip_strip=1"
        REM 其他链接删除 ? 和后面的内容
        if "!skip_strip!"=="0" (
            if "!url!" neq "!url:?=!" (
                for /f "tokens=1 delims=?" %%i in ("!url!") do set "url=%%i"
            )
        )
        REM 检查并确保 /video 的链接是以 / 结束的
        echo "!url!" | findstr /L /C:"https://www.bilibili.com/video/" >nul
        if !errorlevel! equ 0 (
            if "!url:~-1!" neq "/" (
                set "url=!url!/"
            )
        )
    )
    if "!site!"=="x" (
        REM 删除 & 和后面的内容
        if "!url!" neq "!url:&=!" (
            for /f "tokens=1 delims=&" %%i in ("!url!") do set "url=%%i"
        )
        set "url=!url:/video/1=!"
    )
exit /b 0



:select_cookie
    set "cookie_part="
    set "cookie_method="
    set "cdp_cookie_file=%temp%\MyBatch_%random%_%random%_%random%_%random%.tmp"

    REM YouTube 登录态依赖 google.com 的账号 Cookie，X.com 部分依赖 twitter.com
    set "cdp_domains=!host!"
    if "!site!"=="youtube" set "cdp_domains=youtube.com,google.com"
    if "!site!"=="x" set "cdp_domains=x.com,twitter.com"

    REM 方案 1：尝试从本地浏览器的 CDP 端口实时读取 Cookie
    set "cdp_host_url=!cdp_domains!"
    set "cdp_cookie_path=!cdp_cookie_file!"
    call :try_cdp
    if "!cdp_result!"=="CDP_OK" (
        set "cookie_part=--cookies ""!cdp_cookie_file!"""
        set "cookie_method=CDP 浏览器实时 Cookie"
        exit /b 0
    )

    REM 方案 2：尝试识别本地 Cookie 文件
    if exist "!script_dir!!local_cookie!" (
        set "cookie_part=--cookies ""!script_dir!!local_cookie!"""
        set "cookie_method=本地 Cookie 文件 (!local_cookie!)"
        exit /b 0
    )

    REM 方案 3：无 Cookie
    set "cookie_method=无 Cookie"
exit /b 0



:try_cdp
    set "cdp_result="
    for /f "delims=" %%a in ('
        powershell -NoProfile -Command ^
            "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
            "$lines = Get-Content -Encoding UTF8 -LiteralPath $env:script_path;" ^
            "$begin = [array]::IndexOf($lines, '-----BEGIN POWERSHELL CODE-----') + 1;" ^
            "$end = [array]::IndexOf($lines, '-----END POWERSHELL CODE-----');" ^
            "if ($begin -lt 1 -or $end -lt $begin) { Write-Output 'CDP_ERROR'; exit 1 };" ^
            "$code = $lines[$begin..($end - 1)] -join [System.Environment]::NewLine;" ^
            "Invoke-Expression $code"
    ') do set "cdp_result=%%a"
exit /b 0



:main_loop
    if "!input!"=="" (
        echo 请输入视频链接或包含视频链接的 txt 文件路径
        echo 支持站点：YouTube / AcFun / Bilibili / X.com
        echo.
        set /p "input="
        if !errorlevel! neq 0 (
            echo 无输入，退出脚本
            echo.
            exit /b 0
        )
    )

    REM 删除多余的引号和空格
    set "input=!input:"=!"
    set "input=!input: =!"
    if "!input!"=="" (
        echo 输入不能为空，请重新输入
        echo.
        goto main_loop
    )

    REM 检查是否是有效的文件路径
    if exist "!input!" (
        call :download_video_list "!input!"
    ) else (
        REM 如果不是文件路径，则校验 URL 并下载
        call :download_video "!input!"
    )
    set "input="
goto main_loop



-----BEGIN POWERSHELL CODE-----
[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;

$hostDomains = $env:cdp_host_url -split ','
$cookieFilePath = $env:cdp_cookie_path

function Test-Cdp-Port {
    param($Port)
    try {
        $targets = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/json" -TimeoutSec 2 -UseBasicParsing
        $pageTarget = $targets | Where-Object { $_.type -eq 'page' } | Select-Object -First 1
        if ($pageTarget) {
            return $pageTarget.webSocketDebuggerUrl
        }
        $version = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/json/version" -TimeoutSec 2 -UseBasicParsing
        if ($version.webSocketDebuggerUrl) {
            return $version.webSocketDebuggerUrl
        }
    } catch {
    }
    return $null
}

function Get-Cdp-Cookie-List {
    param($WebSocketUrl)
    $socket = [System.Net.WebSockets.ClientWebSocket]::new()
    $token = [System.Threading.CancellationToken]::None
    try {
        [void]$socket.ConnectAsync([Uri]$WebSocketUrl, $token).GetAwaiter().GetResult()
        $requestBytes = [System.Text.Encoding]::UTF8.GetBytes('{"id":1,"method":"Storage.getCookies"}')
        [void]$socket.SendAsync([ArraySegment[byte]]$requestBytes, [System.Net.WebSockets.WebSocketMessageType]::Text, $true, $token).GetAwaiter().GetResult()
        $buffer = New-Object byte[] 1048576
        $builder = [System.Text.StringBuilder]::new()
        do {
            $receiveResult = $socket.ReceiveAsync([ArraySegment[byte]]$buffer, $token).GetAwaiter().GetResult()
            [void]$builder.Append([System.Text.Encoding]::UTF8.GetString($buffer, 0, $receiveResult.Count))
        } while (-not $receiveResult.EndOfMessage)
        $response = $builder.ToString() | ConvertFrom-Json
        $filtered = [System.Collections.Generic.List[object]]::new()
        foreach ($cookie in $response.result.cookies) {
            if (-not $cookie.domain -or -not $cookie.name) {
                continue
            }
            $cookieDomain = $cookie.domain.TrimStart('.')
            $matched = $false
            foreach ($item in $hostDomains) {
                if ($cookieDomain -eq $item -or $cookieDomain.EndsWith('.' + $item)) {
                    $matched = $true
                    break
                }
            }
            if ($matched) {
                $filtered.Add($cookie)
            }
        }
        return $filtered.ToArray()
    } catch {
        return @()
    } finally {
        $socket.Dispose()
    }
}

function Save-Netscape-Cookie-File {
    param($Cookies, $FilePath)
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('# Netscape HTTP Cookie File')
    $lines.Add('# Generated by MyBatch from browser CDP')
    foreach ($cookie in $Cookies) {
        if (-not $cookie.domain -or -not $cookie.name) {
            continue
        }
        $domain = $cookie.domain
        $subdomains = if ($domain.StartsWith('.')) { 'TRUE' } else { 'FALSE' }
        $path = if ($cookie.path) { $cookie.path } else { '/' }
        $secure = if ($cookie.secure) { 'TRUE' } else { 'FALSE' }
        $expiration = 0
        if ($cookie.expires -and $cookie.expires -gt 0) {
            $expiration = [long][math]::Round($cookie.expires)
        }
        $lines.Add("$domain`t$subdomains`t$path`t$secure`t$expiration`t$($cookie.name)`t$($cookie.value)")
    }
    [System.IO.File]::WriteAllLines($FilePath, $lines, [System.Text.UTF8Encoding]::new($false))
}

$socketUrl = $null
foreach ($port in @(19222, 9222)) {
    $socketUrl = Test-Cdp-Port -Port $port
    if ($socketUrl) {
        break
    }
}
if (-not $socketUrl) {
    Write-Output 'CDP_UNAVAILABLE'
    exit 0
}
$cookieList = Get-Cdp-Cookie-List -WebSocketUrl $socketUrl
if ($cookieList.Count -eq 0) {
    Write-Output 'CDP_NO_COOKIES'
    exit 0
}
Save-Netscape-Cookie-File -Cookies $cookieList -FilePath $cookieFilePath
Write-Output 'CDP_OK'
-----END POWERSHELL CODE-----
