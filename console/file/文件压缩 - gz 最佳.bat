@echo off
chcp 65001 >nul
setlocal disabledelayedexpansion
set "script=%~0" & set "script_path=%~f0" & set "script_dir=%~dp0" & set "script_name=%~n0" & set "script_ext=%~x0" & set "script_name_ext=%~nx0"
set "param1=%~1" & set "param1_path=%~f1" & set "param1_dir=%~dp1" & set "param1_name=%~n1" & set "param1_ext=%~x1" & set "param1_name_ext=%~nx1"
setlocal enabledelayedexpansion
if /i "!cd!"=="!SystemRoot!\System32" ( cd /d "!script_dir!" )
powershell -NoProfile -Command "Write-Host '[ !script_name_ext! ]' -ForegroundColor Cyan" && echo.



powershell -NoProfile -Command "Write-Host '使用 7-Zip 对单个文件进行极限压缩，输出 gz 格式压缩包' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '压缩等级设为 9 - 极限压缩' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '参数使用 -mtc=off -mta=off -mtm=off，保证每次压缩结果完全一致' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '双击运行时，按提示输入要压缩的文件的路径；也可以拖拽单个文件到此脚本上' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '压缩为同名 gz 文件，保存到其所在的文件夹' -ForegroundColor Green"
powershell -NoProfile -Command "Write-Host '如果输出 gz 已存在，则跳过不处理' -ForegroundColor Green"
echo.



REM 检查 7-Zip 组件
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
    echo 错误：缺少 7-Zip 组件 & REM
    echo 请从 https://www.7-zip.org/download.html 下载，然后把 7za.exe 放到脚本所在文件夹 & REM
    "explorer.exe" "https://www.7-zip.org/download.html"
    echo.
    pause
    exit /b 1
)



set "input_file=!param1_path!"

:input_file
    if "!input_file!"=="" (
        echo 请输入要压缩的文件的路径
        set /p "input_file="
        if !errorlevel! neq 0 (
            echo 无输入，退出脚本
            echo.
            exit /b 1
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

set "zip_params=-tgzip -mx=9 -mmt=on -mtc=off -mtm=off -mta=off"

for %%i in ("!input_file!") do (
    setlocal disabledelayedexpansion
    set "out_name=%%~nxi"
    set "parent_dir=%%~dpi"
    setlocal enabledelayedexpansion

    set "output_path=!parent_dir!!out_name!.gz"
    echo 输出压缩包："!output_path!"
    echo.

    if exist "!output_path!" (
        echo 输出压缩包已存在："!output_path!"，跳过不处理
    ) else (
        "!seven_zip!" a !zip_params! -si"!out_name!" "!output_path!" < "!input_file!" >nul
        if !errorlevel! equ 0 (
            for /f %%s in ('powershell -NoProfile -Command "try { ([System.IO.FileInfo]($env:output_path)).Length } catch { -1 }"') do set "file_size=%%s"
            echo 压缩成功："!output_path!"，大小：!file_size! 字节
        ) else (
            echo 压缩失败："!input_file!"
            if exist "!output_path!" ( del /f /q "!output_path!" )
        )
    )

    endlocal
    endlocal
)



echo.
pause
exit /b 0
