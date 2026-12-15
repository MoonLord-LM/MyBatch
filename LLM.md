# 默认指令

首先，在任何对话或操作步骤之前，必须读取以下文件：  
1. 如果 README.md 文件存在，则尝试读取，理解整个工程结构  
2. 如果 LLM.md 文件存在，则尝试读取，理解操作要求、已知问题、编码规范等  
2. 如果 LOCAL.md 文件存在（可能被 .gitignore 忽略），则尝试读取，补充本地未公开信息，包含本地可用工具、开发测试环境等  

然后，如果用户没有给出明确指令，或者只是简单的 “执行 LLM” 等模糊指令时，按以下步骤行动：  
1. 审核全部的代码和文档，尝试给出对已有内容的修改建议，不直接修改任何文件  
2. 发散性思考，例如新增功能特性、优化整体架构、保持风格一致、删除多余内容、补充编码规范，完善文档信息等  
3. 逐条审核修改建议，综合考虑修改的正确性、复杂度、改动价值，汇总提供给用户  

需要注意，后续的所有操作，都必须严格按照以下规范执行，除非得到用户的额外确认和明确同意：  
1. 只允许在当前工程所在文件夹和系统临时文件夹内新增、修改、删除文件，禁止直接访问其它文件夹的文件  
2. 禁止执行关机、重启操作，禁止关停重要的应用程序或系统服务  
3. 禁止修改当前当前工程的代码记录。例如禁止执行 Git Commit、Revert 等命令  



# Issue

这里记录一些已知问题  
在使用 LLM 分析代码时，请参考已有结论，避免重复报告问题  

## 关于环境信息与兼容性

Windows 系统，只需要考虑：Microsoft Windows 11  
PowerShell 组件，只需要考虑：5.1.26100.4061 Desktop  
不需要为了兼容更多的老旧环境，而做额外适配，增加代码复杂度  

## example 已知问题

这里保存一些零散示例代码，仅用于参考，不保证质量  
不需要对这个目录进行代码分析  

## makecab 最佳参数说明

参数 `/D CompressionLevel=7` 对于 makecab 的 LZX 算法是无效的  
使用 `/D CompressionType=LZX /D CompressionMemory=21` 就已经是最佳压缩率  

## 拖动文件到 bat 脚本上时的传参问题

当拖动文件到 bat 脚本上时，如果路径中不包含空格，那么系统不会自动添加前后引号  
如果路径中包含 `=` `;` `,` 等特殊符号，会导致在 bat 脚本内部，使用 `%*` `%~1` 等方法获取到的参数被截断  
如果路径中包含 `&` 等特殊符号，会导致脚本报错退出  

测试代码如下：  

```batch
@echo off
chcp 65001 >nul
setlocal disabledelayedexpansion
echo "%*"
echo "%~1"
pause
exit /b 0
```

测试拖入 `C:\ABC123%%%!!!===;;;,,,.png` 文件，实际输出为：  

```txt
"C:\ABC123%%%!!!===;;;,,,.png"
"C:\ABC123%%%!!!"
```

测试拖入  `C:\ABC123&&&%%%!!!===;;;,,,.png` 文件，会直接报错退出  
使用 `call` 调用 bat 脚本，并传参 `C:\ABC123&&&%%%!!!===;;;,,,.png` 文件，不加前后引号，显示报错为：  

```txt
此时不应有 &。
```

目前，没有办法改变操作系统的拖动文件的传参行为，例如强制添加前后引号，也没办法改变 bat 的解析行为  
因此，这个问题没有比较好的解决方案  



# TODO

这里记录一些代办事项  

## MyBatchTask 任务管理.ps1

TODO 对任务增加：指定 exe 进程存在状态的检查机制  
TODO 对任务增加：指定 URL 可访问的健康检查机制  
TODO 对任务增加：按时间间隔，自动重启的机制  
TODO 对任务增加：健康检查失败后，自动重启的机制  
TODO 对任务增加：延迟 XX 秒后自动输入内容并回车的机制  

## 图片处理导致 exif 信息丢失

TODO 考虑使用 exiftool 来复制原始图片的 exif 信息  

## 外部依赖组件内嵌

TODO 考虑把比较小的 exe、dll 等组件，内嵌到脚本中，减少外部依赖  



# 编码规范

## 最佳实践

批处理脚本最佳实践：  

    关闭命令回显  
    使用 UTF-8 编码  
    组合使用 setlocal 和 endlocal 处理变量实时生效和特殊符号转义问题  
    开头位置，使用 powershell 显示带颜色的提示信息  
    正常退出时，使用 exit /b 0，异常退出时，使用 exit /b 1  
    结尾位置，使用 pause 或 timeout /t 3 /nobreak ，确保异常信息可以显示  

## 代码结构

建议的代码结构：  
统一基础配置 + 3 个空行 + 整体功能说明 + 3 个空行 + 权限检查/依赖组件检查 + 3 个空行 + 校验输入参数/定义公共变量 + 3 个空行 + 代码功能实现 + 3 个空行 + 尾部等待处理  

代码示例如下：  

```batch
@echo off
chcp 65001 >nul
setlocal disabledelayedexpansion
set "script=%~0" & set "script_path=%~f0" & set "script_dir=%~dp0" & set "script_name=%~n0" & set "script_ext=%~x0" & set "script_name_ext=%~nx0"
setlocal enabledelayedexpansion
if /i "!cd!"=="!SystemRoot!\System32" ( cd /d "!script_dir!" )
powershell -NoProfile -Command "Write-Host '[ !script_name_ext! ]' -ForegroundColor Cyan" && echo.



powershell -NoProfile -Command "Write-Host '这里是说明脚本整体功能的简单提示信息' -ForegroundColor Green"
echo.



REM 如果要获取管理员权限，在这里添加

REM 如果要检查依赖的外部组件，在这里添加



REM 如果要校验输入的参数，在这里添加

REM 如果要定义公共变量，在这里添加



REM 这里是代码主体功能部分



echo.
pause
exit /b 0

```

如果需要接收外部参数，可以在 `script` 行的后面，继续增加 `param_???` 的变量定义  
代码示例如下：  

```batch
@echo off
chcp 65001 >nul
setlocal disabledelayedexpansion
set "script=%~0" & set "script_path=%~f0" & set "script_dir=%~dp0" & set "script_name=%~n0" & set "script_ext=%~x0" & set "script_name_ext=%~nx0"
set "param1=%~1" & set "param1_path=%~f1" & set "param1_dir=%~dp1" & set "param1_name=%~n1" & set "param1_ext=%~x1" & set "param1_name_ext=%~nx1"
set "param2=%~2" & set "param2_path=%~f2" & set "param2_dir=%~dp2" & set "param2_name=%~n2" & set "param2_ext=%~x2" & set "param2_name_ext=%~nx2"
set "param3=%~3" & set "param3_path=%~f3" & set "param3_dir=%~dp3" & set "param3_name=%~n3" & set "param3_ext=%~x3" & set "param3_name_ext=%~nx3"
setlocal enabledelayedexpansion
if /i "!cd!"=="!SystemRoot!\System32" ( cd /d "!script_dir!" )
powershell -NoProfile -Command "Write-Host '[ !script_name_ext! ]' -ForegroundColor Cyan" && echo.
```

## 语言偏好

本工程的功能实现，尽量简化代码、减少依赖  
首先，尽量使用 Batch 批处理代码和 PowerShell 代码  
然后，考虑内嵌 C#.NET、VB.NET、VBScript 等代码  
最后，如果仍然不好实现或者代码过于复杂，可以考虑集成一些通用的、流行的外部 exe、dll 等，来实现复杂的功能  

## 右键以管理员身份运行

脚本如果用右键的"以管理员权限运行"，默认会切换到 `"!SystemRoot!\System32"` 系统目录  
通常情况下，脚本并不想改变当前目录，因此需要主动调用 `cd /d "!script_dir!"` 切换回脚本所在目录  

## 注释代码

统一用 `REM` 开头的注释  
避免用 `::` 开头的注释，这种代码本质是按标签解析的，部分场景下会导致错误  

## 获取管理员权限

代码示例如下：  

```batch
REM 获取系统管理员权限
net file >nul 2>&1
if !errorlevel! equ 0 (
    powershell -NoProfile -Command "Write-Host '已获取系统管理员权限' -ForegroundColor Green"
    echo.
) else (
    powershell -NoProfile -Command "Write-Host '需要系统管理员权限，请确认……' -ForegroundColor Green"
    echo.
    setlocal disabledelayedexpansion
    powershell start -verb "RunAs" "%~f0" "%~1" "%~2" "%~3" "%~4" "%~5" "%~6" "%~7" "%~8" "%~9" >nul 2>&1
    endlocal
    if !errorlevel! neq 0 (
        powershell -NoProfile -Command "Write-Host '错误：获取系统管理员权限失败' -ForegroundColor Red"
        echo.
        pause
        exit /b 1
    )
    exit /b 0
)
```

## 组件检查

示例代码 1 如下：  

```batch
REM 检查 ffmpeg 组件
if exist "!script_dir!ffmpeg.exe" (
    set "ffmpeg_path=!script_dir!ffmpeg.exe"
) else if exist "!cd!\ffmpeg.exe" (
    set "ffmpeg_path=!cd!\ffmpeg.exe"
) else if exist "!script_dir!..\ffmpeg.exe" (
    set "ffmpeg_path=!script_dir!..\ffmpeg.exe"
) else if exist "..\ffmpeg.exe" (
    set "ffmpeg_path=..\ffmpeg.exe"
) else (
    set "ffmpeg_path=ffmpeg"
)
"!ffmpeg_path!" -version >nul 2>&1
if !errorlevel! neq 0 (
    echo 错误：缺少 ffmpeg 组件 & REM
    echo 请从 https://ffmpeg.org/download.html 下载，然后把 ffmpeg.exe 放到脚本所在文件夹 & REM
    "explorer.exe" "https://ffmpeg.org/download.html"
    echo.
    pause
    exit /b 1
)
```

示例代码 2 如下：  

```batch
REM 检查 RHash 组件
if exist "!script_dir!rhash.exe" (
    set "rhash_path=!script_dir!rhash.exe"
) else if exist "!cd!\rhash.exe" (
    set "rhash_path=!cd!\rhash.exe"
) else if exist "!script_dir!..\rhash.exe" (
    set "rhash_path=!script_dir!..\rhash.exe"
) else if exist "..\rhash.exe" (
    set "rhash_path=..\rhash.exe"
) else (
    set "rhash_path=rhash"
)
"!rhash_path!" --version >nul 2>&1
if !errorlevel! neq 0 (
    echo 错误：缺少 RHash 组件 & REM
    echo 请从 https://rhash.sourceforge.io 下载，然后把 rhash.exe 放到脚本所在文件夹 & REM
    "explorer.exe" "https://rhash.sourceforge.io"
    echo.
    pause
    exit /b 1
)
```

示例代码 3 如下：  

```batch
REM 检查 OpenSSL-Win64 组件
set "libcrypto="
if exist "!script_dir!libcrypto-4-x64.dll" (
    set "libcrypto=!script_dir!libcrypto-4-x64.dll"
) else if exist "!cd!\libcrypto-4-x64.dll" (
    set "libcrypto=!cd!\libcrypto-4-x64.dll"
) else if exist "!script_dir!..\libcrypto-4-x64.dll" (
    set "libcrypto=!script_dir!..\libcrypto-4-x64.dll"
) else if exist "..\libcrypto-4-x64.dll" (
    set "libcrypto=..\libcrypto-4-x64.dll"
) else if exist "!ProgramFiles!\OpenSSL-Win64\bin\libcrypto-4-x64.dll" (
    set "libcrypto=!ProgramFiles!\OpenSSL-Win64\bin\libcrypto-4-x64.dll"
) else if exist "!ProgramFiles!\Git\mingw64\bin\libcrypto-4-x64.dll" (
    set "libcrypto=!ProgramFiles!\Git\mingw64\bin\libcrypto-4-x64.dll"
)
if "!libcrypto!" == "" (
    echo 错误：缺少 OpenSSL-Win64 组件 & REM
    echo 请从 https://slproweb.com/products/Win32OpenSSL.html 下载，然后把 libcrypto-4-x64.dll 放到脚本所在文件夹 & REM
    "explorer.exe" "https://slproweb.com/products/Win32OpenSSL.html"
    echo.
    pause
    exit /b 1
)
```

示例代码 4 如下：  

```batch
REM 检查 Video2X 组件
if exist "!script_dir!Video2X\video2x.exe" (
    set "video2x_path=!script_dir!Video2X\video2x.exe"
) else if exist "!cd!\Video2X\video2x.exe" (
    set "video2x_path=!cd!\Video2X\video2x.exe"
) else if exist "!script_dir!..\Video2X\video2x.exe" (
    set "video2x_path=!script_dir!..\Video2X\video2x.exe"
) else if exist "..\Video2X\video2x.exe" (
    set "video2x_path=..\Video2X\video2x.exe"
) else (
    set "video2x_path=video2x"
)
"!video2x_path!" --version >nul 2>&1
if !errorlevel! neq 0 (
    echo 错误：缺少 Video2X 组件 & REM
    echo 请从 https://github.com/k4yt3x/video2x/releases 下载，然后把 Video2X 文件夹放到脚本所在文件夹 & REM
    "explorer.exe" "https://github.com/k4yt3x/video2x/releases"
    echo.
    pause
    exit /b 1
)
```

示例代码 5 如下：  

```batch
REM 检查 Node.js 组件
call node -v >nul 2>&1
if !errorlevel! neq 0 (
    echo 错误：缺少 Node.js 组件 & REM
    echo 请从 https://nodejs.org/en/download 下载，并完成安装 & REM
    "explorer.exe" "https://nodejs.org/en/download"
    echo.
    pause
    exit /b 1
)
```

## 跳转标签

统一使用单个冒号 `:` 开头的标签，避免使用双冒号 `::` 写法，与注释混淆  
标签相关的代码，增加 4 个空格缩进，方便理解  

## 输入文件路径

需要删除引号、检查路径是否存在、检查路径是否是文件夹  

代码示例如下：  

```batch
:input_file
    if "!input_file!"=="" (
        echo 请输入要处理的文件的路径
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
```

## 输出中文乱码问题

首先，bat 脚本需要保存为 UTF-8 without BOM 格式，ps1 脚本需要保存为 UTF-8 with BOM 格式  
然后，中文系统的默认代码页为 936（GBK），需要使用 chcp 65001 将当前的代码页设置为 65001（UTF-8）  

有时候，连续多行代码都使用 echo 命令输出中文内容时，会出现输出乱码或者代码解析错误的问题，报错 XXX is not recognized  
可以将多行 echo 命令用空行、注释行分开，或者在末尾添加 & REM 这种无意义代码，进行规避  

调用 PowerShell 时，在开头添加 `[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;` 代码，指定以 UTF-8 编码输出  
如果只是简单的一行命令，可以不加这段代码  

调用 PowerShell 的 Get-Content、Set-Content、Add‑Content、Out-File 等，读写文件时，必须指定 UTF-8 编码  
优先考虑用 `[System.IO.File]` 的 `ReadAllText`、`WriteAllText`、`AppendAllText` 等方法替代  

代码示例如下：  

```powershell
# 读取时，使用 UTF-8 编码，等效于 -Encoding UTF8
$utf8 = [System.Text.Encoding]::UTF8
$utf8 = [System.Text.Encoding]::GetEncoding(65001)

# 读取时，严格校验编码必须是 UTF-8
$utf8Strict = [System.Text.Encoding]::GetEncoding(65001, [System.Text.EncoderFallback]::ExceptionFallback, [System.Text.DecoderFallback]::ExceptionFallback)

# 写入时，使用 UTF-8 编码，带 BOM 头，等效于 -Encoding UTF8
$utf8BOM = [System.Text.Encoding]::UTF8
$utf8BOM = [System.Text.UTF8Encoding]::new($true)
$utf8BOM = New-Object System.Text.UTF8Encoding($true)

# 写入时，使用 UTF-8 编码，不带 BOM 头
$utf8NoBOM = [System.Text.UTF8Encoding]::new($false)
$utf8NoBOM = New-Object System.Text.UTF8Encoding($false)
```

## 判断上一个命令是否执行成功

需要考虑到一些程序的异常退出码可能是负数，因此不建议使用 `if errorlevel 1` 的写法，这种写法是判断大于等于 1，才认为出现异常  
推荐使用 `if !errorlevel! neq 0` 的写法，`!errorlevel!` 不等于 0，就认为出现异常  

代码示例如下：  

```batch
REM 这里是上一个命令，注意要和下面的代码紧挨着
if !errorlevel! neq 0 (
    echo 错误：XXXXXX
    echo.
    pause
    exit /b 1
)
```

## 调用 PowerShell 命令

代码示例如下：  

```batch
powershell -NoProfile -Command "这里是 PowerShell 代码，传参可以用 $env:变量名 来传递"
powershell -NoProfile -ExecutionPolicy Bypass -File "这里是 PowerShell 脚本文件的路径"
```

优先使用 -Command 写法，而不是 -ExecutionPolicy Bypass -File 写法，尽量避免生成临时文件  

调用 PowerShell 的 Invoke-WebRequest 方法时，屏幕可能会出现闪烁和文字错乱  
需要在前面添加 `$ProgressPreference='SilentlyContinue';` 代码，来关闭进度条显示  

## 调用 PowerShell 输出带颜色的文字

普通的、不重要的、可忽略的输出信息，或者大量重复打印的信息，不需要带颜色  
建议把 `-ForegroundColor Cyan` 只用于开头位置显示脚本名称的颜色  
建议把 `-ForegroundColor Green` 只用于显示少量的正向提示信息  
建议把 `-ForegroundColor Red` 只用于显示少量的负向提示信息  
建议尽量不要使用 `-ForegroundColor Yellow` 等其它颜色  

## 内嵌 PowerShell 大段代码块

如果需要执行大段的复杂的 PowerShell 代码，建议把代码内嵌到 bat 文件末尾，用固定标记分隔  
如果需要多次重复启动 PowerShell 进程，也可以考虑把代码用一整段 PowerShell 代码实现，避免重复启动进程  
运行时，读取 bat 文件自身，提取出内嵌的 PowerShell 代码，然后使用 Invoke-Expression 执行，不生成临时文件  
这套方案，仅适用于大段的复杂的 PowerShell 代码，代码较少时，不建议使用  

同步执行的代码示例如下：  

```batch
REM 从自身文件末尾的 -----BEGIN POWERSHELL CODE----- / -----END POWERSHELL CODE----- 之间提取 PowerShell 代码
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
if !errorlevel! neq 0 (
    echo 错误：XXXXXX 失败，请检查报错信息
    echo.
    pause
    exit /b 1
)

echo.
pause
exit /b 0



-----BEGIN POWERSHELL CODE-----
[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;

# 这里是 PowerShell 代码主体部分，传参可以用 $env:变量名 来传递

-----END POWERSHELL CODE-----

```

异步执行的代码示例如下：  

```batch
REM 从自身文件末尾的 -----BEGIN POWERSHELL CODE----- / -----END POWERSHELL CODE----- 之间提取 PowerShell 代码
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
    "$encoded = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($code));" ^
    "Start-Process -WindowStyle Hidden -FilePath 'powershell' -ArgumentList @('-NoProfile','-WindowStyle','Hidden','-ExecutionPolicy','Bypass','-EncodedCommand',$encoded)"
if !errorlevel! neq 0 (
    echo 错误：XXXXXX 失败
    echo.
    pause
    exit /b 1
)

echo.
pause
exit /b 0



-----BEGIN POWERSHELL CODE-----
[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;

# 这里是 PowerShell 代码主体部分，传参可以用 $env:变量名 来传递

-----END POWERSHELL CODE-----

```

## 遍历文件时，处理路径的特殊符号

文件路径中可能包含 `!` 等特殊字符，在 enabledelayedexpansion 的环境中会解析为变量，导致错误  
因此，需要切换到 disabledelayedexpansion 的环境中，才能正确读取路径信息  

文件遍历的最佳实践的代码示例如下：  

```batch
for /f "delims=" %%f in (...) do (
    setlocal disabledelayedexpansion
    set "file_path=%%f"
    set "file_dir=%%~dpf"
    set "base_name=%%~nf"
    set "file_ext=%%~xf"
    ...
    setlocal enabledelayedexpansion

    REM 这里是代码主体功能部分，可以使用 "!file_path!" 等变量

    endlocal
    endlocal
)
```

如果需要将内层环境的变量（例如结果统计）传递到外部环境，可以使用文件暂存的方式来实现  
代码示例如下：  

```batch
REM 为了实现变量的跨域传递，将变量赋值语句保存到 "!temp_set!" 临时文件
set "temp_set=%temp%\MyBatch_%random%_%random%_%random%_%random%.tmp.bat" & type nul > "!temp_set!"

set /a "total=0"
set "file_path=!cd!"
for /f "delims=" %%f in ('
    powershell -NoProfile -Command ^
        "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
        "Get-ChildItem -LiteralPath $env:file_path -File -Force -Recurse | ForEach-Object { $_.FullName }"
    ') do (
    setlocal disabledelayedexpansion
    set "file_path=%%f"
    set "file_dir=%%~dpf"
    set "base_name=%%~nf"
    set "file_ext=%%~xf"
    setlocal enabledelayedexpansion

    REM 这里是代码主体功能部分，可以使用 "!file_path!" 等变量
    echo set /a "total+=1">> "!temp_set!"

    endlocal
    endlocal
)

REM 执行 "!temp_set!" 中的变量赋值语句，完成变量的跨域传递
call "!temp_set!" & if exist "!temp_set!" ( del /f /q "!temp_set!" )

REM 这里可以获取到内层的 "!total!" 的值
```

## 调用外部程序并读取输出内容

常用的写法为 for /f "delims=" %%a in ('外部程序命令') do set "变量名=%%a"  

最佳实践，是使用 PowerShell 命令进行外部程序路径和参数的包装  
变量使用 `$env:变量名` 的方式传递，这样不需要额外使用 " 或 ^ 符号，对外部程序路径或命令的参数进行处理  
同时，也不需要使用加 call 等写法，规避历史遗留的特殊机制（外部程序命令的第一个字符为 " 符号时，会被自动剥离掉一对首尾的 " 符号）  
在 PowerShell 中，调用完整路径的外部程序时，需要在前面加上 & 符号，指定为调用外部程序  

以调用 ffprobe.exe 获取视频文件的第一个音频流的编码格式为例  
最佳实践的代码示例如下：  

```batch
for /f "delims=" %%a in ('
    powershell -NoProfile -Command ^
        "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
        "& $env:ffprobe_path -v error -select_streams a:0 -show_entries stream=codec_name -of default=noprint_wrappers=1:nokey=1 $env:video_file 2>$null"
    ') do (
    set "audio_codec=%%a"
    echo audio_codec: %%a
)
```

以下示例代码，使用 `"!video_file!"` 传参  
虽然大部分时候可以正常运行，但是当变量的内容中包含 ^ 符号时，需要额外处理转义，因此不推荐  
不推荐的写法示例如下：  

```batch
ffprobe -v error -select_streams a:0 -show_entries stream=codec_name -of default=noprint_wrappers=1:nokey=1 "!video_file!"

for /f "delims=" %%a in ('ffprobe -v error -select_streams a:0 -show_entries stream^=codec_name -of default^=noprint_wrappers^=1:nokey^=1 "!video_file!" 2^>nul') do (
    set "audio_codec=%%a"
    echo audio_codec: %%a
)

for /f "delims=" %%a in ('call "!ffprobe_path!" -v error -select_streams a:0 -show_entries stream^=codec_name -of default^=noprint_wrappers^=1:nokey^=1 "!video_file!" 2^>nul') do (
    set "audio_codec=%%a"
    echo audio_codec: %%a
)
for /f "delims=" %%a in ('echo off ^& "!ffprobe_path!" -v error -select_streams a:0 -show_entries stream^=codec_name -of default^=noprint_wrappers^=1:nokey^=1 "!video_file!" 2^>nul') do (
    set "audio_codec=%%a"
    echo audio_codec: %%a
)
for /f "delims=" %%a in ('" "!ffprobe_path!" -v error -select_streams a:0 -show_entries stream^=codec_name -of default^=noprint_wrappers^=1:nokey^=1 "!video_file!" 2^>nul "') do (
    set "audio_codec=%%a"
    echo audio_codec: %%a
)
```

## 安全删除文件

禁止出现 del /f /q "!xxx!" 的写法  
一旦变量为空值，当前目录下所有文件都会被删除，必须写成 if exist "!xxx!" ( del /f /q "!xxx!" ) 的形式  

代码示例如下：  

```batch
set "temp_file=%temp%\MyBatch_%random%_%random%_%random%_%random%.tmp" & type nul > "!temp_file!"
if exist "!temp_file!" ( del /f /q "!temp_file!" )
```

一些可能比较重要的文件，优先删除到回收站，而不是直接彻底删除   

代码示例如下：  

```batch
set "file_to_delete=!xxx!"
powershell -NoProfile -Command "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8; Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($env:file_to_delete,'OnlyErrorDialogs','SendToRecycleBin')"
```

```powershell
Add-Type -AssemblyName Microsoft.VisualBasic;
[Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($env:file_to_delete, 'OnlyErrorDialogs', 'SendToRecycleBin');
[Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($env:dir_to_delete, 'OnlyErrorDialogs', 'SendToRecycleBin');
```

## 获取文件大小

避免使用 `%%~zf` 的写法，受 32 位有符号整数的返回值限制，无法处理超过 2GB 的文件，存在溢出风险  

代码示例如下：  

```batch
set "file_size=-1"
for /f %%s in ('powershell -NoProfile -Command "try { ([System.IO.FileInfo]($env:file_path)).Length } catch { -1 }"') do set "file_size=%%s"
if "!file_size!"=="-1" (
    echo 错误：文件大小获取失败："!file_path!"
    echo.
    pause
    exit /b 1
)
```

## 安全比较数字大小

谨慎使用 `( equ | neq | lss | leq | gtr | geq )` 这种比较数字的写法  
批处理的 `if` 数字比较底层用 **32-bit signed int**，范围：`-2147483648 ~ +2147483647`，存在溢出风险  
除了 `!errorlevel! equ 0` 这种与固定小数字的 `equ`、`neq` 的比较之外，其它场景都建议改为用 powershell 来做比较  

代码示例如下：  

```batch
set "size_smaller=0"
for /f "delims=" %%c in ('
    powershell -NoProfile -Command ^
        "[System.Console]::OutputEncoding=[System.Text.Encoding]::UTF8;" ^
        "Write-Output ([int]([int64]$env:file_size -lt [int64]$env:smallest_size));"
') do (
    set "size_smaller=%%c"
)
if "!size_smaller!"=="1" (
    set "smallest_size=!file_size!"
)
```

## echo 输出与括号问题

`echo` 后面的输出内容，应该避免出现 `(` 和 `)` 符号的硬编码  
否则，容易与上下文的括号产生错误配对，导致语法错误  
如果必须在代码块中输出英文括号，需要使用转义符 `^`  

代码示例如下：  

```batch
echo 英文括号需要转义：^(Hello^)
echo 中文括号可以不转义：（Hello）
```

## PowerShell 变量命名

变量名，使用 $xxxYyyZzz 的形式，例如 $configFilePath，小写字母开头，无分隔  
函数名，使用 XXX-XXX-XXX 的形式，例如 Save-Config-File，大写字母开头，横线分隔  
函数入参，使用 $XxxYyyZzz 的形式，例如 $ConfigFilePath，大写字母开头，无分隔  

函数内部的变量名，应该尽可能简单化，并且避免和外部全局变量名冲突  
如果在函数内仅读取外部变量，直接用 $xxx 的形式，例如 `$path = $configFilePath`  
如果在函数内仅修改外部变量的对象属性，直接用 $xxx 的形式，例如 `$configMap['yyy'] = 'zzz'`  
如果在函数内有对外部变量重新赋值，必须用 $script:xxx 的形式，例如 `$script:configFilePath = '...'`  

## PowerShell 引号使用

优先使用单引号 `'`  
只有需要变量扩展 / 子表达式才用双引号 `"`  

## PowerShell 命名空间

一般情况下，尽量不要使用命名空间或简写，应该写出完整的类名称  
类型加速器 [string]、[int]、[array]、[datetime]、[regex]、[char]、[double]、[type] 等除外  

代码示例如下：  

```powershell
[System.Console]::OutputEncoding
[System.Convert]::DBNull
[System.DateTimeOffset]::Now
[System.Diagnostics.ProcessStartInfo]::new()
[System.Drawing.Color]::Black
[System.Environment]::UserName
[System.Windows.Forms.Form]::new()
[System.Globalization.CultureInfo]::CurrentCulture
[System.IO.Directory]::GetCurrentDirectory()
[System.Math]::PI
[System.Net.Dns]::GetHostName()
[System.Runtime.InteropServices.Marshal]::GetLastWin32Error()
[System.Text.Encoding]::UTF8
[System.Threading.Thread]::CurrentThread
[System.Uri]::EscapeUriString('')
```

## 临时文件和临时文件夹

临时文件的后缀名，可根据需要，使用 .tmp 或 .tmp.bat 等  

代码示例如下：  

```batch
set "temp_file=%temp%\MyBatch_%random%_%random%_%random%_%random%.tmp" & type nul > "!temp_file!"
REM 这里是使用临时文件 temp_file 的代码
if exist "!temp_file!" ( del /f /q "!temp_file!" )

set "temp_dir=%temp%\MyBatch_%random%_%random%_%random%_%random%\"
if exist "!temp_dir!" ( rmdir /s /q "!temp_dir!" )
if not exist "!temp_dir!" ( mkdir "!temp_dir!" )
REM 这里是使用临时文件夹 temp_dir 的代码
if exist "!temp_dir!" ( rmdir /s /q "!temp_dir!" )
```

## 临时文件缓存

如果已知文件名和文件内容，需要将文件释放到临时文件目录，并进行缓存  
可以使用 %temp% + \MyBatch\cache + \文件大小 + \文件 SHA-512 的值 + \文件名，拼接一个较为安全的临时文件路径  

代码示例如下：  

```batch
REM 已知 input_file、file_size、file_name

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

set "temp_dir=%temp%\MyBatch\cache\!file_size!\!file_sha512!"
if not exist "!temp_dir!" ( mkdir "!temp_dir!" )
set "temp_file=!temp_dir!\!file_name!"
```

### FFmpeg 参数推荐

不建议使用 `-hide_banner` 隐藏版本版权编译信息横幅  
不建议使用 `-nostdin` 禁止从标准输入读取输入  
不建议使用 `-nostats` 禁止输出统计信息  

对于 mp4、3gp、m4v、f4v、mov 格式的视频和 m4a 格式的音频，尽量添加 -movflags +faststart 参数，以加快播放速度  

### 常见文件格式

在不增加代码复杂度的情况下，对某一类文件处理时，代码应该尽量兼容多一些格式  

视频格式：mp4 mkv ts avi wmv flv rmvb rm vob mpg mpeg 3gp m4v f4v mov webm  
音频格式：flac m4a mp3 wav ogg aac opus wma alac ac3 eac3 mp2  
图片格式：jpg jpeg png webp bmp gif tif tiff avif heic heif jfif psd ico  
字幕格式：srt ass  
字体格式：ttf otf woff2 woff eot  
压缩包格式：7z zip rar tar gz bz2 xz tgz tbz2 zst cab lz4 iso exe 001  
文档格式：doc docx xls xlsx ppt pptx pdf csv  
网页资源：css js ejs svg svgz eps pict mid midi ps pls swf class jar apk dmg bin  

可参考 CloudFlare 缓存的文件格式：https://developers.cloudflare.com/cache/concepts/default-cache-behavior/  

## 循环与退出

脚本可以使用 `:loop` 这种标签进行循环跳转，重复执行某些代码  
在循环的代码中，必须要求用户执行输入，否则就退出，避免无限循环  
在自动化环境中运行时，使用 `call` 和 `<nul` 的写法，就可以保证只执行一个循环  

批处理的 `set /p` 写法，无法区分 `<nul` 和直接按 Enter 键输入空白内容，错误码都为 1  
因此，循环里的 `无输入，退出脚本` 的错误，统一用 `exit /b 0` 写法，而不用 `exit /b 1` 写法  

代码示例如下：

```batch
:loop

    REM 这里是循环开始的代码

    echo 请输入要处理的 XXXXXX：
    set /p "input_xxxxxx="
    if !errorlevel! neq 0 (
        echo 无输入，退出脚本
        echo.
        exit /b 0
    )

    REM 这里是循环结束的代码

goto loop
```
