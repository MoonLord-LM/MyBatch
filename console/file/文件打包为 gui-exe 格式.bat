@echo off
chcp 65001 >nul
setlocal disabledelayedexpansion
set "script=%~0" & set "script_path=%~f0" & set "script_dir=%~dp0" & set "script_name=%~n0" & set "script_ext=%~x0" & set "script_name_ext=%~nx0"
set "param1=%~1" & set "param1_path=%~f1" & set "param1_dir=%~dp1" & set "param1_name=%~n1" & set "param1_ext=%~x1" & set "param1_name_ext=%~nx1"
setlocal enabledelayedexpansion
if /i "!cd!"=="!SystemRoot!\System32" ( cd /d "!script_dir!" )
powershell -NoProfile -Command "Write-Host '[ !script_name_ext! ]' -ForegroundColor Cyan" && echo.



powershell -NoProfile -Command "Write-Host '将单个文件，打包转换为 exe 窗体程序，自动附加图标' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '支持携带资源文件，在指定文件路径后存放 .package.json 配置文件，可配置：包含路径 include，和排除路径 exclude' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '配置示例：{ \"include\" : [ \"lib/*\" ], \"exclude\" : [ \"*.txt\" ] }，只允许相对路径，支持 * 通配符' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '双击运行时，按提示输入要打包转换的文件的路径；也可以拖拽单个文件到此脚本上' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '适用于对不需要控制台交互的程序打包，不会显示 cmd 黑窗口，但是也无法展示输入输出流' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '双击生成的 exe 脚本，自动解码解压并打开原文件，如果是 ps1 / bat / py / exe 则自动执行' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '处理方式：把原文件内容，执行压缩，嵌入到自解压的 C# 程序中作为资源，编译出 exe 文件' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '尝试使用 PowerShell 内置的 GZipStream / ZipArchive / makecab.exe / 7-Zip 压缩，尽可能压缩到最小' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '优先使用系统的 C# Roslyn 编译器并开启 /deterministic 参数，保证相同输入打包出的 exe 字节完全一致' -ForegroundColor Green"
echo.



REM 检查 7-Zip 组件（可选）
if exist "!script_dir!7za.exe" (
    set "seven_zip=!script_dir!7za.exe"
) else if exist "!cd!\7za.exe" (
    set "seven_zip=!cd!\7za.exe"
) else if exist "!script_dir!..\7za.exe" (
    set "seven_zip=!script_dir!..\7za.exe"
) else if exist "..\7za.exe" (
    set "seven_zip=..\7za.exe"
) else if exist "!ProgramFiles!\7-Zip\7z.exe" (
    set "seven_zip=!ProgramFiles!\7-Zip\7z.exe"
) else if exist "!ProgramFiles(x86)!\7-Zip\7z.exe" (
    set "seven_zip=!ProgramFiles(x86)!\7-Zip\7z.exe"
) else (
    set "seven_zip=7z"
)
"!seven_zip!" i >nul 2>&1
if !errorlevel! neq 0 (
    set "seven_zip="
)

REM 检查 7-Zip 自解压模块（可选）
if exist "!script_dir!7zCon.sfx" (
    set "seven_zip_sfx=!script_dir!7zCon.sfx"
) else if exist "!cd!\7zCon.sfx" (
    set "seven_zip_sfx=!cd!\7zCon.sfx"
) else if exist "!script_dir!..\7zCon.sfx" (
    set "seven_zip_sfx=!script_dir!..\7zCon.sfx"
) else if exist "..\7zCon.sfx" (
    set "seven_zip_sfx=..\7zCon.sfx"
) else if exist "!ProgramFiles!\7-Zip\7zCon.sfx" (
    set "seven_zip_sfx=!ProgramFiles!\7-Zip\7zCon.sfx"
) else if exist "!ProgramFiles(x86)!\7-Zip\7zCon.sfx" (
    set "seven_zip_sfx=!ProgramFiles(x86)!\7-Zip\7zCon.sfx"
) else (
    set "seven_zip_sfx="
)

REM 检查 C# Roslyn 编译器（可选）
set "csharp_roslyn_compiler="
for %%v in (18 2022) do (
    for %%r in ("!ProgramFiles!" "!ProgramFiles(x86)!") do (
        for %%e in (Enterprise Professional Community BuildTools) do (
            if "!csharp_roslyn_compiler!"=="" (
                if exist "%%~r\Microsoft Visual Studio\%%v\%%e\MSBuild\Current\Bin\Roslyn\csc.exe" (
                    set "csharp_roslyn_compiler=%%~r\Microsoft Visual Studio\%%v\%%e\MSBuild\Current\Bin\Roslyn\csc.exe"
                )
            )
        )
    )
)



set "input_file=!param1_path!"

:input_file
    if "!input_file!"=="" (
        echo 请输入要打包转换的文件的路径
        set /p "input_file="
        if !errorlevel! neq 0 (
            echo 无输入，退出脚本
            echo.
            exit /b 0
        )
        echo.
    )
    if "!input_file!"=="" (
        echo 输入不能为空，请重新输入
        echo.
        goto input_file
    )
    set "input_file=!input_file:"=!"
    if "!input_file!"=="" (
        echo 输入不能为空，请重新输入
        echo.
        goto input_file
    )
    if "!input_file:~-1!"=="\" set "input_file=!input_file:~0,-1!"
    if not exist "!input_file!" (
        echo 错误：路径不存在："!input_file!"，请重新输入
        echo.
        set "input_file="
        goto input_file
    )
    if exist "!input_file!\" (
        echo 错误：不支持文件夹，请输入单个文件
        echo.
        set "input_file="
        goto input_file
    )



echo 开始处理："!input_file!"
echo.

for %%i in ("!input_file!") do (
    setlocal disabledelayedexpansion
    set "file_dir=%%~dpi"
    set "base_name=%%~ni"
    set "file_name_ext=%%~nxi"
    setlocal enabledelayedexpansion

    set "file_size=-1"
    for /f %%s in ('powershell -NoProfile -Command "try { ([System.IO.FileInfo]($env:input_file)).Length } catch { -1 }"') do set "file_size=%%s"
    if "!file_size!"=="-1" (
        echo 错误：文件大小获取失败："!input_file!"
        echo.
        pause
        exit /b 1
    )
    echo 原始大小：!file_size! 字节
    echo.

    REM 计算文件内容的 SHA512 哈希值
    set "file_sha512="
    for /f "delims=" %%a in ('
        powershell -NoProfile -Command ^
            "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
            "$sha512 = [System.Security.Cryptography.SHA512]::Create();" ^
            "$fileBytes = [System.IO.File]::ReadAllBytes($env:input_file);" ^
            "Write-Output ([System.BitConverter]::ToString($sha512.ComputeHash($fileBytes)).Replace('-', '').ToLowerInvariant());"
    ') do (
        set "file_sha512=%%a"
    )
    if "!file_sha512!"=="" (
        echo 错误：计算文件内容的 SHA512 哈希值失败："!input_file!"
        echo.
        pause
        exit /b 1
    )

    REM 读取打包配置文件，准备待打包文件清单与暂存目录
    set "temp_dir=%temp%\MyBatch\cache\!file_size!\!file_sha512!"
    set "stage_dir=!temp_dir!\src"
    set "list_file=!temp_dir!\list.txt"
    set "config_file=!input_file!.package.json"
    set "package_file_count="
    if exist "!config_file!" (
        echo 检测到配置文件："!config_file!"
        echo.
    )
    REM 从自身文件末尾的 -----BEGIN POWERSHELL CODE----- / -----END POWERSHELL CODE----- 之间提取 PowerShell 代码
    for /f "tokens=1,* delims==" %%a in ('
        powershell -NoProfile -Command ^
        "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
        "$lines = Get-Content -Encoding UTF8 -LiteralPath $env:script_path;" ^
        "$begin = [array]::IndexOf($lines, '-----BEGIN POWERSHELL CODE-----') + 1;" ^
        "$end = [array]::IndexOf($lines, '-----END POWERSHELL CODE-----');" ^
        "if ($begin -lt 1 -or $end -lt $begin) {" ^
        "    Write-Host '错误：未找到内嵌的 PowerShell 代码块' -ForegroundColor Red;" ^
        "    exit 1;" ^
        "};" ^
        "$code = $lines[$begin..($end - 1)] -join [System.Environment]::NewLine;" ^
        "Invoke-Expression $code"

    ') do (
        if "%%a"=="package_file_count" set "package_file_count=%%b"
    )
    if "!package_file_count!"=="" (
        echo 错误：解析打包配置或准备待打包文件失败："!config_file!"
        echo.
        pause
        exit /b 1
    )
    echo 待打包文件数：!package_file_count! 个
    echo.
    set "is_multi_file=1"
    if "!package_file_count!"=="1" set "is_multi_file=0"

    REM 如果输出文件已存在，则继续追加 .exe 后缀，直到文件名不重复
    set "output_file=!file_dir!!base_name!.exe"
    for /l %%n in (1,1,16) do (
        if exist "!output_file!" set "output_file=!output_file!.exe"
    )
    echo 目标文件："!output_file!"
    echo.

    REM 临时文件统一放在固定目录，保证生成一致性
    set "temp_dir=%temp%\MyBatch\cache\!file_size!\!file_sha512!"
    if not exist "!temp_dir!" ( mkdir "!temp_dir!" )

    REM 原始文件先复制到临时目录，并把修改时间固定为常量 1980-01-01（cab 可支持的最小值），保证生成一致性
    set "temp_src=!temp_dir!\src\!file_name_ext!"
    if not exist "!temp_dir!\src" ( mkdir "!temp_dir!\src" )
    if exist "!temp_src!" ( del /f /q "!temp_src!" )
    powershell -NoProfile -Command ^
        "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
        "[System.IO.File]::Copy($env:input_file, $env:temp_src, $true);" ^
        "$fixed_time = [datetime]::new(1980, 1, 1, 0, 0, 0, [System.DateTimeKind]::Utc);" ^
        "[System.IO.File]::SetCreationTime($env:temp_src, $fixed_time);" ^
        "[System.IO.File]::SetLastWriteTime($env:temp_src, $fixed_time);"
    if !errorlevel! neq 0 (
        echo 错误：复制原始文件失败："!temp_src!"
        echo.
        pause
        exit /b 1
    )



    REM 方式一：压缩为 gzip 格式（仅单文件）
    if "!is_multi_file!"=="0" (
        set "temp_gzip=!temp_dir!\archive.gz"
        if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
        if "!seven_zip!"=="" (
            echo 压缩方式：使用 PowerShell 内置的 GZipStream 压缩
            powershell -NoProfile -Command ^
                "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
                "Add-Type -AssemblyName System.IO.Compression;" ^
                "$rawBytes = [System.IO.File]::ReadAllBytes($env:temp_src);" ^
                "$memStream = New-Object System.IO.MemoryStream;" ^
                "$mode = [System.IO.Compression.CompressionMode]::Compress;" ^
                "$gzipStream = New-Object System.IO.Compression.GzipStream($memStream, $mode);" ^
                "$gzipStream.Write($rawBytes, 0, $rawBytes.Length);" ^
                "$gzipStream.Close();" ^
                "$bytes = $memStream.ToArray();" ^
                "$memStream.Close();" ^
                "[System.IO.File]::WriteAllBytes($env:temp_gzip, $bytes);"
            if !errorlevel! neq 0 (
                echo 错误：压缩失败："!input_file!"
                echo.
                if exist "!temp_src!" ( del /f /q "!temp_src!" )
                if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
                pause
                exit /b 1
            )
        ) else (
            echo 压缩方式：使用 7-Zip 压缩 gzip 格式
            "!seven_zip!" a -tgzip -mx=9 -mmt=on -mtc=off -mtm=off -mta=off -si"!file_name_ext!" "!temp_gzip!" < "!temp_src!" >nul
            if !errorlevel! neq 0 (
                echo 错误：压缩失败："!input_file!"
                echo.
                if exist "!temp_src!" ( del /f /q "!temp_src!" )
                if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
                pause
                exit /b 1
            )
        )
        if not exist "!temp_gzip!" (
            echo 错误：压缩文件生成失败："!temp_gzip!"
            echo.
            pause
            exit /b 1
        )
    )



    REM 方式二：压缩为 zip 格式
    set "temp_zip=!temp_dir!\archive.zip"
    if exist "!temp_zip!" ( del /f /q "!temp_zip!" )
    if "!is_multi_file!"=="1" (
        if "!seven_zip!"=="" (
            echo 压缩方式：使用 PowerShell 内置的 ZipArchive 压缩多文件 zip 格式
            powershell -NoProfile -Command ^
                "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
                "Add-Type -AssemblyName System.IO.Compression;" ^
                "$lines = [System.IO.File]::ReadAllLines($env:list_file, [System.Text.Encoding]::UTF8);" ^
                "$fixedOffset = [System.DateTimeOffset]::new(1980, 1, 1, 0, 0, 0, [System.TimeSpan]::Zero);" ^
                "$ms = New-Object System.IO.MemoryStream;" ^
                "$zipArchive = New-Object System.IO.Compression.ZipArchive($ms, [System.IO.Compression.ZipArchiveMode]::Create, $true);" ^
                "foreach ($rel in $lines) {" ^
                "    if ([string]::IsNullOrEmpty($rel)) { continue };" ^
                "    $src = [System.IO.Path]::Combine($env:stage_dir, $rel.Replace('/', '\'));" ^
                "    $entry = $zipArchive.CreateEntry($rel.Replace('\', '/'), [System.IO.Compression.CompressionLevel]::Optimal);" ^
                "    $entry.LastWriteTime = $fixedOffset;" ^
                "    $es = $entry.Open();" ^
                "    $bytes = [System.IO.File]::ReadAllBytes($src);" ^
                "    $es.Write($bytes, 0, $bytes.Length);" ^
                "    $es.Close();" ^
                "};" ^
                "$zipArchive.Dispose();" ^
                "[System.IO.File]::WriteAllBytes($env:temp_zip, $ms.ToArray());" ^
                "$ms.Close();"
        ) else (
            echo 压缩方式：使用 7-Zip 压缩多文件 zip 格式
            pushd "!stage_dir!"
            "!seven_zip!" a -tzip -mx=9 -mcu=on -mmt=on -mtc=off -mtm=off -mta=off -sccUTF-8 -scsUTF-8 -y "!temp_zip!" "@!list_file!" >nul
            set "zip_rc=!errorlevel!"
            popd
            if !zip_rc! neq 0 (
                echo 错误：压缩失败："!input_file!"
                echo.
                if exist "!temp_zip!" ( del /f /q "!temp_zip!" )
                pause
                exit /b 1
            )
        )

        if !errorlevel! neq 0 (
            echo 错误：压缩失败："!input_file!"
            echo.
            if exist "!temp_zip!" ( del /f /q "!temp_zip!" )
            pause
            exit /b 1
        )
    ) else if "!seven_zip!"=="" (
        echo 压缩方式：使用 PowerShell 内置的 ZipArchive 压缩
        powershell -NoProfile -Command ^
            "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
            "Add-Type -AssemblyName System.IO.Compression;" ^
            "$rawBytes = [System.IO.File]::ReadAllBytes($env:temp_src);" ^
            "$memStream = New-Object System.IO.MemoryStream;" ^
            "$zipArchive = New-Object System.IO.Compression.ZipArchive($memStream, [System.IO.Compression.ZipArchiveMode]::Create, $true);" ^
            "$entry = $zipArchive.CreateEntry($env:file_name_ext, [System.IO.Compression.CompressionLevel]::Optimal);" ^
            "$entry.LastWriteTime = [System.DateTimeOffset]::new(1980, 1, 1, 0, 0, 0, [System.TimeSpan]::Zero);" ^
            "$entryStream = $entry.Open();" ^
            "$entryStream.Write($rawBytes, 0, $rawBytes.Length);" ^
            "$entryStream.Close();" ^
            "$zipArchive.Dispose();" ^
            "$bytes = $memStream.ToArray();" ^
            "$memStream.Close();" ^
            "[System.IO.File]::WriteAllBytes($env:temp_zip, $bytes);"
        if !errorlevel! neq 0 (
            echo 错误：压缩失败："!input_file!"
            echo.
            if exist "!temp_src!" ( del /f /q "!temp_src!" )
            if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
            if exist "!temp_zip!" ( del /f /q "!temp_zip!" )
            pause
            exit /b 1
        )
    ) else (
        echo 压缩方式：使用 7-Zip 压缩 zip 格式
        "!seven_zip!" a -tzip -mx=9 -mmt=on -mtc=off -mtm=off -mta=off -si"!file_name_ext!" "!temp_zip!" < "!temp_src!" >nul
        if !errorlevel! neq 0 (
            echo 错误：压缩失败："!input_file!"
            echo.
            if exist "!temp_src!" ( del /f /q "!temp_src!" )
            if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
            if exist "!temp_zip!" ( del /f /q "!temp_zip!" )
            pause
            exit /b 1
        )
    )
    if not exist "!temp_zip!" (
        echo 错误：压缩文件生成失败："!temp_zip!"
        echo.
        pause
        exit /b 1
    )



    REM 方式三：压缩为 cab 格式（仅单文件）
    if "!is_multi_file!"=="0" (
        echo 压缩方式：使用 makecab 压缩 cab 格式
        set "temp_cab=!temp_dir!\archive.cab"
        if exist "!temp_cab!" ( del /f /q "!temp_cab!" )
        makecab /D CompressionType=LZX /D CompressionMemory=21 "!temp_src!" "!temp_cab!" >nul
        if !errorlevel! neq 0 (
            echo 错误：压缩失败："!input_file!"
            echo.
            if exist "!temp_src!" ( del /f /q "!temp_src!" )
            if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
            if exist "!temp_zip!" ( del /f /q "!temp_zip!" )
            if exist "!temp_cab!" ( del /f /q "!temp_cab!" )
            pause
            exit /b 1
        )
        if not exist "!temp_cab!" (
            if exist "!temp_src!" ( del /f /q "!temp_src!" )
            if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
            if exist "!temp_zip!" ( del /f /q "!temp_zip!" )
            echo 错误：压缩文件生成失败："!temp_cab!"
            echo.
            pause
            exit /b 1
        )
    )



    REM 方式四：压缩为 7z 格式的自解压 exe
    set "use_7z_exe=0"
    if not "!seven_zip!"=="" (
        if not "!seven_zip_sfx!"=="" (
            set "use_7z_exe=1"
        )
    )
    if "!use_7z_exe!"=="0" (
        echo 缺少 7-Zip 组件或自解压模块，只使用 gzip / zip / cab 方式压缩
        echo.
    )
    if "!use_7z_exe!"=="1" (
        echo 压缩方式：使用 7z 自解压 exe 格式
        set "temp_7z=!temp_dir!\archive.7z"
        if exist "!temp_7z!" ( del /f /q "!temp_7z!" )
        if "!is_multi_file!"=="1" (
            pushd "!stage_dir!"
            "!seven_zip!" a -t7z -mx=9 -m0=LZMA2 -md=2048m -mfb=256 -ms=off -mmt=on -mtc=off -mtm=off -mta=off -sccUTF-8 -scsUTF-8 -y "!temp_7z!" "@!list_file!" >nul
            set "seven_zip_rc=!errorlevel!"
            popd
            if !seven_zip_rc! neq 0 (
                echo 错误：压缩失败："!input_file!"
                echo.
                if exist "!temp_7z!" ( del /f /q "!temp_7z!" )
                pause
                exit /b 1
            )
        ) else (
            "!seven_zip!" a -t7z -mx=9 -m0=LZMA2 -md=2048m -mfb=256 -ms=off -mmt=on -mtc=off -mtm=off -mta=off -sccUTF-8 -scsUTF-8 -y "!temp_7z!" "!temp_src!" >nul
        )
        if !errorlevel! neq 0 (
            echo 错误：压缩失败："!input_file!"
            echo.
            if exist "!temp_src!" ( del /f /q "!temp_src!" )
            if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
            if exist "!temp_zip!" ( del /f /q "!temp_zip!" )
            if exist "!temp_cab!" ( del /f /q "!temp_cab!" )
            if exist "!temp_7z!" ( del /f /q "!temp_7z!" )
            pause
            exit /b 1
        )
        if not exist "!temp_7z!" (
            echo 错误：压缩文件生成失败："!temp_7z!"
            echo.
            if exist "!temp_src!" ( del /f /q "!temp_src!" )
            if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
            if exist "!temp_zip!" ( del /f /q "!temp_zip!" )
            if exist "!temp_cab!" ( del /f /q "!temp_cab!" )
            pause
            exit /b 1
        )

        set "temp_7z_exe=!temp_dir!\archive.sfx.exe"
        copy /b /y "!seven_zip_sfx!" + "!temp_7z!" "!temp_7z_exe!" >nul
        if !errorlevel! neq 0 (
            echo 错误：制作自解压 exe 失败："!temp_7z_exe!"
            echo.
            if exist "!temp_src!" ( del /f /q "!temp_src!" )
            if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
            if exist "!temp_zip!" ( del /f /q "!temp_zip!" )
            if exist "!temp_cab!" ( del /f /q "!temp_cab!" )
            if exist "!temp_7z!" ( del /f /q "!temp_7z!" )
            if exist "!temp_7z_exe!" ( del /f /q "!temp_7z_exe!" )
            pause
            exit /b 1
        )
        if exist "!temp_7z!" ( del /f /q "!temp_7z!" )
    )



    REM 选择体积最小的压缩包作为内嵌资源
    set "method="
    set "smallest_size="
    set "resource_file="
    echo.

    if "!is_multi_file!"=="0" (
        set "gzip_size=-1"
        for /f %%s in ('powershell -NoProfile -Command "try { ([System.IO.FileInfo]($env:temp_gzip)).Length } catch { -1 }"') do set "gzip_size=%%s"
        if "!gzip_size!"=="-1" (
            echo 错误：获取 gzip 压缩包大小失败："!temp_gzip!"
            echo.
            if exist "!temp_src!" ( del /f /q "!temp_src!" )
            if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
            if exist "!temp_zip!" ( del /f /q "!temp_zip!" )
            if exist "!temp_cab!" ( del /f /q "!temp_cab!" )
            if exist "!temp_7z!" ( del /f /q "!temp_7z!" )
            if exist "!temp_7z_exe!" ( del /f /q "!temp_7z_exe!" )
            pause
            exit /b 1
        )
        echo gzip 压缩包大小：!gzip_size! 字节
        set "method=gzip" & set "smallest_size=!gzip_size!" & set "resource_file=!temp_gzip!"
    )

    set "zip_size=-1"
    for /f %%s in ('powershell -NoProfile -Command "try { ([System.IO.FileInfo]($env:temp_zip)).Length } catch { -1 }"') do set "zip_size=%%s"
    if "!zip_size!"=="-1" (
        echo 错误：获取 zip 压缩包大小失败："!temp_zip!"
        echo.
        if exist "!temp_src!" ( del /f /q "!temp_src!" )
        if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
        if exist "!temp_zip!" ( del /f /q "!temp_zip!" )
        if exist "!temp_cab!" ( del /f /q "!temp_cab!" )
        if exist "!temp_7z!" ( del /f /q "!temp_7z!" )
        if exist "!temp_7z_exe!" ( del /f /q "!temp_7z_exe!" )
        pause
        exit /b 1
    )
    echo zip 压缩包大小：!zip_size! 字节
    if "!is_multi_file!"=="1" (
        set "method=zip" & set "smallest_size=!zip_size!" & set "resource_file=!temp_zip!"
    ) else (
        set "size_smaller=0"
        for /f "delims=" %%c in ('
            powershell -NoProfile -Command ^
                "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
                "Write-Output ([int]([int64]$env:zip_size -lt [int64]$env:smallest_size));"
        ') do (
            set "size_smaller=%%c"
        )
        if "!size_smaller!"=="1" (
            set "method=zip" & set "smallest_size=!zip_size!" & set "resource_file=!temp_zip!"
        )
    )

    if "!is_multi_file!"=="0" (
        set "cab_size=-1"
        for /f %%s in ('powershell -NoProfile -Command "try { ([System.IO.FileInfo]($env:temp_cab)).Length } catch { -1 }"') do set "cab_size=%%s"
        if "!cab_size!"=="-1" (
            echo 错误：获取 cab 压缩包大小失败："!temp_cab!"
            echo.
            if exist "!temp_src!" ( del /f /q "!temp_src!" )
            if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
            if exist "!temp_zip!" ( del /f /q "!temp_zip!" )
            if exist "!temp_cab!" ( del /f /q "!temp_cab!" )
            if exist "!temp_7z!" ( del /f /q "!temp_7z!" )
            if exist "!temp_7z_exe!" ( del /f /q "!temp_7z_exe!" )
            pause
            exit /b 1
        )
        echo cab 压缩包大小：!cab_size! 字节
        set "size_smaller=0"
        for /f "delims=" %%c in ('
            powershell -NoProfile -Command ^
                "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
                "Write-Output ([int]([int64]$env:cab_size -lt [int64]$env:smallest_size));"
        ') do (
            set "size_smaller=%%c"
        )
        if "!size_smaller!"=="1" (
            set "method=cab" & set "smallest_size=!cab_size!" & set "resource_file=!temp_cab!"
        )
    )

    if "!use_7z_exe!"=="1" (
        set "seven_zip_size=-1"
        for /f %%s in ('powershell -NoProfile -Command "try { ([System.IO.FileInfo]($env:temp_7z_exe)).Length } catch { -1 }"') do set "seven_zip_size=%%s"
        if "!seven_zip_size!"=="-1" (
            echo 错误：获取 7z 压缩包大小失败："!temp_7z_exe!"
            echo.
            if exist "!temp_src!" ( del /f /q "!temp_src!" )
            if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
            if exist "!temp_zip!" ( del /f /q "!temp_zip!" )
            if exist "!temp_cab!" ( del /f /q "!temp_cab!" )
            if exist "!temp_7z!" ( del /f /q "!temp_7z!" )
            if exist "!temp_7z_exe!" ( del /f /q "!temp_7z_exe!" )
            pause
            exit /b 1
        )
        echo 7z 压缩包大小：!seven_zip_size! 字节
        set "size_smaller=0"
        for /f "delims=" %%c in ('
            powershell -NoProfile -Command ^
                "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
                "Write-Output ([int]([int64]$env:seven_zip_size -lt [int64]$env:smallest_size));"
        ') do (
            set "size_smaller=%%c"
        )
        if "!size_smaller!"=="1" (
            set "method=7z" & set "smallest_size=!seven_zip_size!" & set "resource_file=!temp_7z_exe!"
        )
    )

    echo.
    echo 选择压缩方式：!method!，压缩包大小：!smallest_size! 字节
    echo.

    REM 以最终压缩包的大小和 SHA512 作为释放目录名
    set "package_file_size="
    set "package_file_sha512="
    for /f "tokens=1,2" %%h in ('
        powershell -NoProfile -Command ^
            "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
            "$sha512 = [System.Security.Cryptography.SHA512]::Create();" ^
            "$fs = [System.IO.File]::OpenRead($env:resource_file);" ^
            "$size = $fs.Length;" ^
            "Write-Output ($size.ToString() + ' ' + [System.BitConverter]::ToString($sha512.ComputeHash($fs)).Replace('-', '').ToLowerInvariant());" ^
            "$fs.Close();"
    ') do (
        set "package_file_size=%%h"
        set "package_file_sha512=%%i"
    )
    if "!package_file_sha512!"=="" (
        echo 错误：计算压缩包 SHA512 哈希值失败："!resource_file!"
        echo.
        pause
        exit /b 1
    )

    REM 提取内嵌的 C# 代码
    set "temp_cs=!temp_dir!\program.cs"
    if exist "!temp_cs!" ( del /f /q "!temp_cs!" )
    set "inner_begin_marker=-----BEGIN CSHARP CODE-----"
    set "inner_end_marker=-----END CSHARP CODE-----"
    set "origin_file_name_marker=-----ORIGIN FILE NAME-----"
    set "origin_file_size_marker=-----ORIGIN FILE SIZE-----"
    set "origin_file_sha512_marker=-----ORIGIN FILE SHA512-----"
    set "origin_file_product_marker=-----ORIGIN FILE PRODUCT-----"
    set "package_file_size_marker=-----PACKAGE FILE SIZE-----"
    set "package_file_sha512_marker=-----PACKAGE FILE SHA512-----"
    powershell -NoProfile -Command ^
        "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
        "$lines = Get-Content -Encoding UTF8 -LiteralPath $env:script_path;" ^
        "$begin = [array]::IndexOf($lines, $env:inner_begin_marker) + 1;" ^
        "$end = [array]::IndexOf($lines, $env:inner_end_marker);" ^
        "if ($begin -lt 1 -or $end -lt $begin) {" ^
        "    Write-Host '错误：未找到内嵌的 C# 代码块' -ForegroundColor Red;" ^
        "    exit 1;" ^
        "};" ^
        "$code = $lines[$begin..($end - 1)];" ^
        "for ($i = 0; $i -lt $code.Count; $i++) {" ^
        "    $code[$i] = $code[$i].Replace($env:origin_file_name_marker, $env:file_name_ext);" ^
        "    $code[$i] = $code[$i].Replace($env:origin_file_size_marker, $env:file_size);" ^
        "    $code[$i] = $code[$i].Replace($env:origin_file_sha512_marker, $env:file_sha512);" ^
        "    $code[$i] = $code[$i].Replace($env:origin_file_product_marker, $env:base_name);" ^
        "    $code[$i] = $code[$i].Replace($env:package_file_size_marker, $env:package_file_size);" ^
        "    $code[$i] = $code[$i].Replace($env:package_file_sha512_marker, $env:package_file_sha512);" ^
        "};" ^
        "$utf8NoBOM = [System.Text.UTF8Encoding]::new($false);" ^
        "[System.IO.File]::WriteAllLines($env:temp_cs, $code, $utf8NoBOM);"
    if !errorlevel! neq 0 (
        echo 错误：提取内嵌代码失败
        echo.
        if exist "!temp_src!" ( del /f /q "!temp_src!" )
        if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
        if exist "!temp_cab!" ( del /f /q "!temp_cab!" )
        if exist "!temp_7z!" ( del /f /q "!temp_7z!" )
        if exist "!temp_7z_exe!" ( del /f /q "!temp_7z_exe!" )
        if exist "!temp_cs!" ( del /f /q "!temp_cs!" )
        pause
        exit /b 1
    )
    if not exist "!temp_cs!" (
        echo 错误：提取内嵌代码文件生成失败："!temp_cs!"
        echo.
        if exist "!temp_src!" ( del /f /q "!temp_src!" )
        if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
        if exist "!temp_cab!" ( del /f /q "!temp_cab!" )
        if exist "!temp_7z!" ( del /f /q "!temp_7z!" )
        if exist "!temp_7z_exe!" ( del /f /q "!temp_7z_exe!" )
        pause
        exit /b 1
    )

    REM 自动生成图标：以源文件名的首字，绘制蓝色圆形 + 白色首字的 ico 文件
    set "icon_char=!base_name:~0,1!"
    set "temp_ico=!temp_dir!\icon.ico"
    if exist "!temp_ico!" ( del /f /q "!temp_ico!" )
    powershell -NoProfile -Command ^
        "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
        "Add-Type -AssemblyName System.Drawing;" ^
        "$ch = $env:icon_char;" ^
        "if ([string]::IsNullOrEmpty($ch) -or ($ch.Length -gt 0 -and [char]::IsWhiteSpace($ch[0]))) { $ch = 'M' }" ^
        "$sizeList = New-Object System.Collections.ArrayList;" ^
        "$streams = New-Object System.Collections.ArrayList;" ^
        "foreach ($s in @(16,32,48,256)) {" ^
        "    $bmp = New-Object System.Drawing.Bitmap($s,$s);" ^
        "    $g = [System.Drawing.Graphics]::FromImage($bmp);" ^
        "    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias;" ^
        "    $g.Clear([System.Drawing.Color]::Transparent);" ^
        "    $brush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(91,155,213));" ^
        "    $m = [int]($s*0.06);" ^
        "    $g.FillEllipse($brush, $m, $m, $s - 2*$m, $s - 2*$m);" ^
        "    $fs = [int]($s*0.55);" ^
        "    $font = New-Object System.Drawing.Font('Microsoft YaHei', $fs, [System.Drawing.FontStyle]::Bold);" ^
        "    $fmt = New-Object System.Drawing.StringFormat;" ^
        "    $fmt.Alignment = [System.Drawing.StringAlignment]::Center;" ^
        "    $fmt.LineAlignment = [System.Drawing.StringAlignment]::Center;" ^
        "    $rect = New-Object System.Drawing.RectangleF(0, [int]($s*0.04), $s, [int]($s*0.92));" ^
        "    $g.DrawString($ch, $font, [System.Drawing.Brushes]::White, $rect, $fmt);" ^
        "    $pms = New-Object System.IO.MemoryStream;" ^
        "    $bmp.Save($pms, [System.Drawing.Imaging.ImageFormat]::Png);" ^
        "    [void]$sizeList.Add($s); [void]$streams.Add($pms);" ^
        "    $g.Dispose(); $brush.Dispose(); $font.Dispose(); $fmt.Dispose(); $bmp.Dispose();" ^
        "};" ^
        "$ms = New-Object System.IO.MemoryStream;" ^
        "$bw = New-Object System.IO.BinaryWriter($ms);" ^
        "$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$streams.Count);" ^
        "$offset = 6 + 16 * $streams.Count;" ^
        "for ($i = 0; $i -lt $streams.Count; $i++) {" ^
        "    $s = $sizeList[$i]; $w = $(if ($s -eq 256) {0} else {$s});" ^
        "    $bw.Write([byte]$w); $bw.Write([byte]$w); $bw.Write([byte]0); $bw.Write([byte]0);" ^
        "    $bw.Write([uint16]1); $bw.Write([uint16]32);" ^
        "    $bw.Write([uint32]$streams[$i].Length); $bw.Write([uint32]$offset);" ^
        "    $offset = $offset + $streams[$i].Length;" ^
        "};" ^
        "foreach ($pms in $streams) { $bw.Write($pms.ToArray()); $pms.Dispose() }" ^
        "$bw.Flush();" ^
        "[System.IO.File]::WriteAllBytes($env:temp_ico, $ms.ToArray());" ^
        "$bw.Dispose(); $ms.Dispose();"
    if not exist "!temp_ico!" (
        echo 错误：自动生成图标失败："!temp_ico!"
        echo.
        if exist "!temp_src!" ( del /f /q "!temp_src!" )
        if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
        if exist "!temp_cab!" ( del /f /q "!temp_cab!" )
        if exist "!temp_7z!" ( del /f /q "!temp_7z!" )
        if exist "!temp_7z_exe!" ( del /f /q "!temp_7z_exe!" )
        if exist "!temp_cs!" ( del /f /q "!temp_cs!" )
        pause
        exit /b 1
    )

    REM 临时文件写入完成后，把时间统一刷新为 UNIX 0 时间戳（1970-01-01 00:00:00 UTC），保证生成一致性
    powershell -NoProfile -Command ^
        "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
        "$epoch = [System.DateTimeOffset]::FromUnixTimeSeconds(0).UtcDateTime;" ^
        "$paths = @($env:temp_gzip, $env:temp_zip, $env:temp_cab, $env:temp_7z, $env:temp_7z_exe, $env:temp_cs, $env:temp_ico);" ^
        "foreach ($p in $paths) {" ^
        "    if ([string]::IsNullOrEmpty($p)) { continue };" ^
        "    if (-not [System.IO.File]::Exists($p)) { continue };" ^
        "    [System.IO.File]::SetCreationTimeUtc($p, $epoch);" ^
        "    [System.IO.File]::SetLastWriteTimeUtc($p, $epoch);" ^
        "    [System.IO.File]::SetLastAccessTimeUtc($p, $epoch);" ^
        "}"
    if !errorlevel! neq 0 (
        echo 错误：临时文件时间刷新失败："!temp_dir!"
        echo.
        if exist "!temp_src!" ( del /f /q "!temp_src!" )
        if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
        if exist "!temp_cab!" ( del /f /q "!temp_cab!" )
        if exist "!temp_7z!" ( del /f /q "!temp_7z!" )
        if exist "!temp_7z_exe!" ( del /f /q "!temp_7z_exe!" )
        if exist "!temp_cs!" ( del /f /q "!temp_cs!" )
        if exist "!temp_ico!" ( del /f /q "!temp_ico!" )
        pause
        exit /b 1
    )



    echo 正在编译代码，并嵌入压缩包资源
    echo.
    if exist "!output_file!" ( del /f /q "!output_file!" )
    if not "!csharp_roslyn_compiler!"=="" (
        echo 使用 C# Roslyn 编译器 + /deterministic 参数，保证一致性 & REM
        echo.
        "!csharp_roslyn_compiler!" /deterministic /r:System.IO.Compression.dll /target:winexe /optimize "/pathmap:!temp_dir!=/src" ^
            /out:"!output_file!" ^
            /win32icon:"!temp_ico!" ^
            /resource:"!resource_file!" ^
            "!temp_cs!"
    ) else (
        echo 使用系统默认的 C# 编译器，不保证一致性 & REM
        echo.
        powershell -NoProfile -Command ^
            "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
            "[void][System.Reflection.Assembly]::LoadWithPartialName('Microsoft.CSharp');" ^
            "$provider = New-Object Microsoft.CSharp.CSharpCodeProvider;" ^
            "$params = New-Object System.CodeDom.Compiler.CompilerParameters;" ^
            "$params.OutputAssembly = $env:output_file;" ^
            "$params.GenerateExecutable = $true;" ^
            "$params.CompilerOptions = '/target:winexe /optimize /win32icon:\"' + $env:temp_ico + '\"';" ^
            "[void]$params.ReferencedAssemblies.Add('System.dll');" ^
            "[void]$params.ReferencedAssemblies.Add('System.Core.dll');" ^
            "[void]$params.ReferencedAssemblies.Add('System.IO.Compression.dll');" ^
            "[void]$params.ReferencedAssemblies.Add('System.Windows.Forms.dll');" ^
            "[void]$params.EmbeddedResources.Add($env:resource_file);" ^
            "$result = $provider.CompileAssemblyFromFile($params, $env:temp_cs);" ^
            "if ($result.Errors.Count -gt 0) {" ^
            "    Write-Host '错误：编译 C# 代码失败：' -ForegroundColor Red;" ^
            "    foreach ($err in $result.Errors) { Write-Host $err.ToString() -ForegroundColor Red };" ^
            "    exit 1;" ^
            "}"
    )
    if !errorlevel! neq 0 (
        echo 错误：编译 C# 代码失败："!temp_cs!"
        echo.
        if exist "!temp_src!" ( del /f /q "!temp_src!" )
        if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
        if exist "!temp_cab!" ( del /f /q "!temp_cab!" )
        if exist "!temp_7z!" ( del /f /q "!temp_7z!" )
        if exist "!temp_7z_exe!" ( del /f /q "!temp_7z_exe!" )
        if exist "!temp_cs!" ( del /f /q "!temp_cs!" )
        if exist "!temp_ico!" ( del /f /q "!temp_ico!" )
        if exist "!output_file!" ( del /f /q "!output_file!" )
        pause
        exit /b 1
    )
    echo 编译完成
    echo.
    if not exist "!output_file!" (
        echo 错误：生成 exe 文件不存在："!output_file!"
        echo.
        if exist "!temp_src!" ( del /f /q "!temp_src!" )
        if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
        if exist "!temp_cab!" ( del /f /q "!temp_cab!" )
        if exist "!temp_7z!" ( del /f /q "!temp_7z!" )
        if exist "!temp_7z_exe!" ( del /f /q "!temp_7z_exe!" )
        if exist "!temp_cs!" ( del /f /q "!temp_cs!" )
        if exist "!temp_ico!" ( del /f /q "!temp_ico!" )
        pause
        exit /b 1
    )

    if exist "!temp_src!" ( del /f /q "!temp_src!" )
    if exist "!temp_gzip!" ( del /f /q "!temp_gzip!" )
    if exist "!temp_cab!" ( del /f /q "!temp_cab!" )
    if exist "!temp_7z!" ( del /f /q "!temp_7z!" )
    if exist "!temp_7z_exe!" ( del /f /q "!temp_7z_exe!" )
    if exist "!temp_cs!" ( del /f /q "!temp_cs!" )
    if exist "!temp_ico!" ( del /f /q "!temp_ico!" )

    set "file_size=-1"
    for /f %%s in ('powershell -NoProfile -Command "try { ([System.IO.FileInfo]($env:output_file)).Length } catch { -1 }"') do set "file_size=%%s"
    echo 最终大小：!file_size! 字节

    endlocal
    endlocal
)



echo.
pause
exit /b 0



-----BEGIN CSHARP CODE-----
using System;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Diagnostics;
using System.Security.Cryptography;
using System.Windows.Forms;
using System.Runtime.InteropServices;

[assembly: System.Reflection.AssemblyTitle("-----ORIGIN FILE PRODUCT-----")]
[assembly: System.Reflection.AssemblyProduct("-----ORIGIN FILE PRODUCT-----")]

public static class Program
{
    private static string originFileName = "-----ORIGIN FILE NAME-----";
    private static long originFileSize = long.Parse("-----ORIGIN FILE SIZE-----");
    private static string originFileSha512 = "-----ORIGIN FILE SHA512-----";
    private static long packageFileSize = long.Parse("-----PACKAGE FILE SIZE-----");
    private static string packageFileSha512 = "-----PACKAGE FILE SHA512-----";

    private static void ShowError(string msg)
    {
        try { MessageBox.Show(msg, originFileName, MessageBoxButtons.OK, MessageBoxIcon.Error); } catch { }
    }

    [STAThread]
    private static int Main(string[] args)
    {
        string tempRoot = Path.Combine(Path.GetTempPath(), "MyBatch", "cache", packageFileSize.ToString(), packageFileSha512);
        try { if (!Directory.Exists(tempRoot)) Directory.CreateDirectory(tempRoot); } catch { }
        string extracted = Path.Combine(tempRoot, originFileName);

        bool needExtract = true;
        if (File.Exists(extracted))
        {
            try
            {
                FileInfo fi = new FileInfo(extracted);
                if (fi.Length == originFileSize)
                {
                    using (var sha = SHA512.Create())
                    using (var fs = File.OpenRead(extracted))
                    {
                        byte[] h = sha.ComputeHash(fs);
                        string hex = BitConverter.ToString(h).Replace("-", "").ToLowerInvariant();
                        if (string.Equals(hex, originFileSha512, StringComparison.OrdinalIgnoreCase))
                            needExtract = false;
                    }
                }
            }
            catch { }
        }

        if (needExtract)
        {
            var asm = Assembly.GetExecutingAssembly();
            string resName = null;
            foreach (string n in asm.GetManifestResourceNames())
            {
                string ln = n.ToLowerInvariant();
                if (ln.EndsWith(".gz") || ln.EndsWith(".zip") || ln.EndsWith(".cab") || ln.EndsWith(".exe")) { resName = n; break; }
            }
            if (resName == null)
            {
                ShowError("错误：未找到内嵌的压缩资源");
                return 1;
            }
            string lowerMethod = null;
            if (resName.EndsWith(".gz", StringComparison.OrdinalIgnoreCase)) lowerMethod = "gzip";
            else if (resName.EndsWith(".zip", StringComparison.OrdinalIgnoreCase)) lowerMethod = "zip";
            else if (resName.EndsWith(".cab", StringComparison.OrdinalIgnoreCase)) lowerMethod = "cab";
            else if (resName.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)) lowerMethod = "7z";
            if (lowerMethod == null)
            {
                ShowError("错误：未知的内嵌压缩资源格式：" + resName);
                return 1;
            }
            try
            {
                if (lowerMethod == "gzip")
                {
                    using (var stream = asm.GetManifestResourceStream(resName))
                    using (var gzip = new GZipStream(stream, CompressionMode.Decompress))
                    using (var outp = File.Create(extracted))
                    {
                        gzip.CopyTo(outp);
                    }
                    if (!File.Exists(extracted)) { ShowError("错误：gzip 解压失败"); return 1; }
                }
                else if (lowerMethod == "zip")
                {
                    using (var stream = asm.GetManifestResourceStream(resName))
                    using (var zip = new ZipArchive(stream, ZipArchiveMode.Read))
                    {
                        string rootFull = Path.GetFullPath(tempRoot) + Path.DirectorySeparatorChar;
                        foreach (var entry in zip.Entries)
                        {
                            string rel = entry.FullName.Replace('/', '\\');
                            if (string.IsNullOrEmpty(rel) || string.IsNullOrEmpty(entry.Name)) continue;
                            string dest = Path.GetFullPath(Path.Combine(tempRoot, rel));
                            if (!dest.StartsWith(rootFull, StringComparison.OrdinalIgnoreCase)) { ShowError("错误：非法的压缩包路径"); return 1; }
                            string parent = Path.GetDirectoryName(dest);
                            if (!Directory.Exists(parent)) Directory.CreateDirectory(parent);
                            using (var entryStream = entry.Open())
                            using (var outp = File.Create(dest))
                            {
                                entryStream.CopyTo(outp);
                            }
                        }
                    }
                    if (!File.Exists(extracted)) { ShowError("错误：zip 解压失败"); return 1; }
                }
                else if (lowerMethod == "cab")
                {
                    var rnd = new Random();
                    string tempFilePrefix = "MyBatch_" + rnd.Next(0, 32768) + "_" + rnd.Next(0, 32768) + "_" + rnd.Next(0, 32768) + "_" + rnd.Next(0, 32768);
                    string cabPath = Path.Combine(Path.GetTempPath(), tempFilePrefix + ".cab");
                    using (var stream = asm.GetManifestResourceStream(resName))
                    using (var outp = File.Create(cabPath)) { stream.CopyTo(outp); }
                    var cabPsi = new ProcessStartInfo("expand.exe", "\"" + cabPath + "\" \"" + extracted + "\"");
                    cabPsi.UseShellExecute = false;
                    cabPsi.CreateNoWindow = true;
                    using (var p = Process.Start(cabPsi)) { if (p != null) p.WaitForExit(); }
                    try { if (File.Exists(cabPath)) File.Delete(cabPath); } catch { }
                    if (!File.Exists(extracted)) { ShowError("错误：cab 解压失败"); return 1; }
                }
                else if (lowerMethod == "7z")
                {
                    var rnd = new Random();
                    string tempFilePrefix = "MyBatch_" + rnd.Next(0, 32768) + "_" + rnd.Next(0, 32768) + "_" + rnd.Next(0, 32768) + "_" + rnd.Next(0, 32768);
                    string sfxPath = Path.Combine(Path.GetTempPath(), tempFilePrefix + ".exe");
                    using (var stream = asm.GetManifestResourceStream(resName))
                    using (var outp = File.Create(sfxPath)) { stream.CopyTo(outp); }
                    var sfxPsi = new ProcessStartInfo(sfxPath, "-o\"" + tempRoot + "\" -y");
                    sfxPsi.UseShellExecute = false;
                    sfxPsi.CreateNoWindow = true;
                    using (var p = Process.Start(sfxPsi)) { if (p != null) p.WaitForExit(); }
                    try { if (File.Exists(sfxPath)) File.Delete(sfxPath); } catch { }
                    if (!File.Exists(extracted)) { ShowError("错误：7z 解压失败"); return 1; }
                }
                else
                {
                    ShowError("错误：未知的内嵌压缩方式：" + lowerMethod);
                    return 1;
                }
            }
            catch (Exception ex)
            {
                ShowError("错误：解压失败：" + ex.Message);
                return 1;
            }
        }

        try
        {
            string exeLocation = Assembly.GetExecutingAssembly().Location;
            string exeDirectory = Path.GetDirectoryName(exeLocation);
            ProcessStartInfo psi = new ProcessStartInfo();
            psi.WorkingDirectory = exeDirectory;
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            string lower = originFileName.ToLowerInvariant();
            string argStr = "";
            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i];
                if (a.IndexOf(' ') >= 0) argStr += " \"" + a + "\"";
                else argStr += " " + a;
            }
            if (lower.EndsWith(".ps1"))
            {
                psi.FileName = "powershell.exe";
                psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File \"" + extracted + "\"" + argStr;
            }
            else if (lower.EndsWith(".py"))
            {
                psi.FileName = "python.exe";
                psi.Arguments = "\"" + extracted + "\"" + argStr;
            }
            else if (lower.EndsWith(".bat"))
            {
                psi.FileName = "cmd.exe";
                psi.Arguments = "/s /c \"\"" + extracted + "\" " + argStr.TrimStart() + "\"";
            }
            else if (lower.EndsWith(".exe"))
            {
                psi.FileName = extracted;
                psi.Arguments = argStr.TrimStart();
            }
            else
            {
                psi.FileName = extracted;
                psi.Arguments = argStr.TrimStart();
                psi.UseShellExecute = true;
                Process.Start(psi);
                return 0;
            }
            using (Process p = Process.Start(psi))
            {
                if (p != null)
                {
                    p.WaitForExit();
                    return p.ExitCode;
                }
            }
            ShowError("错误：无法启动解压出的文件");
            return 1;
        }
        catch (Exception ex)
        {
            ShowError("错误：执行失败：" + ex.Message);
            return 1;
        }
    }
}
-----END CSHARP CODE-----



-----BEGIN POWERSHELL CODE-----
[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;
$ErrorActionPreference = 'Stop';

function Normalize-Pattern([string]$p) {
    $p = $p.Trim().Replace('\', '/')
    while ($p.StartsWith('./')) { $p = $p.Substring(2) }
    while ($p.EndsWith('/')) { $p = $p.Substring(0, $p.Length - 1) }
    return $p
}

function Validate-Pattern([string]$p) {
    if ([string]::IsNullOrWhiteSpace($p)) { throw '配置中存在空路径' }
    if ([System.IO.Path]::IsPathRooted($p)) { throw "配置中不允许绝对路径：$p" }
    if ($p -match '^[A-Za-z]:') { throw "配置中不允许绝对路径：$p" }
    foreach ($seg in ($p -split '/')) {
        if ($seg -eq '..') { throw "配置中不允许上级目录：.. ($p)" }
    }
}

function Convert-Pattern-ToRegex([string]$p) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('^')
    foreach ($ch in $p.ToCharArray()) {
        if ($ch -eq '*') { [void]$sb.Append('.*') }
        else { [void]$sb.Append([System.Text.RegularExpressions.Regex]::Escape([string]$ch)) }
    }
    [void]$sb.Append('$')
    return $sb.ToString()
}

function Matches-Pattern([string]$rel, [string]$pat) {
    if ($pat.Contains('*')) {
        return [System.Text.RegularExpressions.Regex]::IsMatch($rel, (Convert-Pattern-ToRegex $pat), [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }
    if ($rel -ieq $pat) { return $true }
    if ($rel.StartsWith($pat + '/', [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    return $false
}

$inputFile = $env:input_file
$inputDir = [System.IO.Path]::GetDirectoryName($inputFile)
$configFile = $env:config_file
$stageDir = $env:stage_dir
$listFile = $env:list_file
$originRel = [System.IO.Path]::GetFileName($inputFile)
$utf8NoBOM = [System.Text.UTF8Encoding]::new($false)

$include = @()
$exclude = @()
if ([System.IO.File]::Exists($configFile)) {
    $jsonText = [System.IO.File]::ReadAllText($configFile, [System.Text.Encoding]::UTF8)
    $cfg = ConvertFrom-Json -InputObject $jsonText
    if ($null -ne $cfg.include) { $include = @($cfg.include) }
    if ($null -ne $cfg.exclude) { $exclude = @($cfg.exclude) }
}
$includeNorm = @()
foreach ($p in $include) { $np = Normalize-Pattern ([string]$p); Validate-Pattern $np; $includeNorm += $np }
$excludeNorm = @()
foreach ($p in $exclude) { $np = Normalize-Pattern ([string]$p); Validate-Pattern $np; $excludeNorm += $np }

$allFiles = @()
if ($includeNorm.Count -gt 0) {
    foreach ($f in [System.IO.Directory]::EnumerateFiles($inputDir, '*', [System.IO.SearchOption]::AllDirectories)) {
        $allFiles += $f.Substring($inputDir.Length).TrimStart('\', '/').Replace('\', '/')
    }
}

$selected = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
[void]$selected.Add($originRel)
foreach ($pat in $includeNorm) {
    foreach ($rel in $allFiles) {
        if (Matches-Pattern $rel $pat) { [void]$selected.Add($rel) }
    }
}
$finalList = New-Object 'System.Collections.Generic.List[string]'
foreach ($rel in $selected) {
    $excluded = $false
    if ($rel -ieq $originRel) { $finalList.Add($rel); continue }
    foreach ($pat in $excludeNorm) {
        if (Matches-Pattern $rel $pat) { $excluded = $true; break }
    }
    if (-not $excluded) { $finalList.Add($rel) }
}
$finalList.Sort([StringComparer]::Ordinal)

if ([System.IO.Directory]::Exists($stageDir)) { [System.IO.Directory]::Delete($stageDir, $true) }
[System.IO.Directory]::CreateDirectory($stageDir) | Out-Null

$fixedTime = [datetime]::new(1980, 1, 1, 0, 0, 0, [System.DateTimeKind]::Utc)

foreach ($rel in $finalList) {
    $src = [System.IO.Path]::Combine($inputDir, $rel.Replace('/', '\'))
    $dst = [System.IO.Path]::Combine($stageDir, $rel.Replace('/', '\'))
    $dstDir = [System.IO.Path]::GetDirectoryName($dst)
    if (-not [System.IO.Directory]::Exists($dstDir)) { [System.IO.Directory]::CreateDirectory($dstDir) | Out-Null }
    [System.IO.File]::Copy($src, $dst, $true)
    [System.IO.File]::SetCreationTimeUtc($dst, $fixedTime)
    [System.IO.File]::SetLastWriteTimeUtc($dst, $fixedTime)
    [System.IO.File]::SetLastAccessTimeUtc($dst, $fixedTime)
}

[System.IO.File]::WriteAllLines($listFile, $finalList, $utf8NoBOM)

Write-Output "package_file_count=$($finalList.Count)"
-----END POWERSHELL CODE-----
