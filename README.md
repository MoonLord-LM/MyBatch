# MyBatch
[![self-check](https://github.com/MoonLord-LM/MyBatch/actions/workflows/self-check.yml/badge.svg)](https://github.com/MoonLord-LM/MyBatch/actions/workflows/self-check.yml)

A collection of commonly used Windows Batch scripts  

一些常用的 Windows 批处理脚本集合  

## [功能分类]

| 目录 | 功能分类 | 说明 |
| --- | --- | --- |
| [console/file](https://github.com/MoonLord-LM/MyBatch/tree/master/console/file) | [文件处理](#文件处理) | 压缩解压、加密解密、打包加壳、文件去重、生成文件列表等 |
| [console/git](https://github.com/MoonLord-LM/MyBatch/tree/master/console/git) | [代码管理](#代码管理) | Git 设置优化、差异导出、文件彻底删除、命令行批量操作等 |
| [console/media](https://github.com/MoonLord-LM/MyBatch/tree/master/console/media) | [多媒体工具](#多媒体工具) | 视频合并、切片、转码、AI 放大插帧、封面管理、字幕管理、批量重命名等 |
| [console/server](https://github.com/MoonLord-LM/MyBatch/tree/master/console/server) | [网络服务](#网络服务) | 内网穿透、本地文件服务器等 |
| [console/system](https://github.com/MoonLord-LM/MyBatch/tree/master/console/system) | [系统优化](#系统优化) | 垃圾清理、缓存清理、hosts 编辑等 |
| [gui](https://github.com/MoonLord-LM/MyBatch/tree/master/gui) | [窗体程序](#窗体程序) | 任务批量管理 |

## [脚本清单]

### 文件处理

| 脚本 | 说明 |
| --- | --- |
| [文件 ed2k 链接生成.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件%20ed2k%20链接生成.bat) | 为文件生成 ed2k 电驴下载链接 |
| [文件编解码 - 01 反转.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件编解码%20-%2001%20反转.bat) | 对文件做二进制 0/1 位反转处理 |
| [文件编解码 - 编码 pem 格式.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件编解码%20-%20编码%20pem%20格式.bat) | 将文件编码为 PEM 文本格式 |
| [文件编解码 - 解码 pem 格式.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件编解码%20-%20解码%20pem%20格式.bat) | 把 PEM 文本解码还原为原文件 |
| [文件打包为 bat 格式.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件打包为%20bat%20格式.bat) | 把文件或程序打包为单个 bat 文件，运行时自动还原 |
| [文件打包为 cli-exe 格式.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件打包为%20cli-exe%20格式.bat) | 把文件或程序打包为单个控制台 exe 文件，运行时自动还原 |
| [文件打包为 cli-exe 格式 - 无图标版.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件打包为%20cli-exe%20格式%20-%20无图标版.bat) | 把文件或程序打包为单个控制台 exe 文件，运行时自动还原 |
| [文件打包为 gui-exe 格式.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件打包为%20gui-exe%20格式.bat) | 把文件或程序打包为单个 exe 文件，运行时自动还原 |
| [文件打包为 gui-exe 格式 - 无图标版.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件打包为%20gui-exe%20格式%20-%20无图标版.bat) | 把文件或程序打包为单个 exe 文件，运行时自动还原 |
| [文件哈希值生成 - RHash 版.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件哈希值生成%20-%20RHash%20版.bat) | 计算文件的哈希值，使用 RHash 工具 |
| [文件哈希值生成.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件哈希值生成.bat) | 计算文件的哈希值 |
| [文件加解密 - 加密.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件加解密%20-%20加密.bat) | 加密文件，使用 OpenSSL 的 AES-256-GCM 算法 |
| [文件加解密 - 解密.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件加解密%20-%20解密.bat) | 解密文件，使用 OpenSSL 的 AES-256-GCM 算法 |
| [文件加密压缩 - 7z 存储.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件加密压缩%20-%207z%20存储.bat) | 加密压缩为 7z（最快读取速度） |
| [文件加密压缩 - 7z 最佳.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件加密压缩%20-%207z%20最佳.bat) | 加密压缩为 7z（最佳压缩比率） |
| [文件夹显示.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件夹显示.bat) | 取消文件夹的隐藏属性 |
| [文件夹隐藏.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件夹隐藏.bat) | 设置文件夹为隐藏属性 |
| [文件结构记录 - txt 格式.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件结构记录%20-%20txt%20格式.bat) | 记录指定目录的树形结构 |
| [文件列表生成 - csv 格式.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件列表生成%20-%20csv%20格式.bat) | 导出指定目录下的文件清单 |
| [文件列表生成 - json 格式.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件列表生成%20-%20json%20格式.bat) | 导出指定目录下的文件清单 |
| [文件列表生成 - txt 格式.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件列表生成%20-%20txt%20格式.bat) | 导出指定目录下的文件清单 |
| [文件名列表生成 - csv 格式.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件名列表生成%20-%20csv%20格式.bat) | 导出指定目录下的文件名清单 |
| [文件名列表生成 - json 格式.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件名列表生成%20-%20json%20格式.bat) | 导出指定目录下的文件名清单 |
| [文件名列表生成 - txt 格式.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件名列表生成%20-%20txt%20格式.bat) | 导出指定目录下的文件名清单 |
| [文件名整理 - 后缀名转小写.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件名整理%20-%20后缀名转小写.bat) | 把文件名后缀中的大写字母，统一转换为小写字母 |
| [文件名整理 - 删除前后重复部分.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件名整理%20-%20删除前后重复部分.bat) | 批量删除文件名中重复的前后缀部分 |
| [文件压缩 - 7z 存储.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件压缩%20-%207z%20存储.bat) | 压缩为 7z（最快读取速度） |
| [文件压缩 - 7z 最佳.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件压缩%20-%207z%20最佳.bat) | 压缩为 7z（最佳压缩比率） |
| [文件压缩 - exe 存储.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件压缩%20-%20exe%20存储.bat) | 压缩为自解压 exe（最快读取速度） |
| [文件压缩 - exe 最佳.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件压缩%20-%20exe%20最佳.bat) | 压缩为自解压 exe（最佳压缩比率） |
| [文件压缩 - zip 存储.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件压缩%20-%20zip%20存储.bat) | 压缩为 zip（最快读取速度） |
| [文件压缩 - zip 最佳.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件压缩%20-%20zip%20最佳.bat) | 压缩为 zip（最佳压缩比率） |
| [文件压缩 - gz 存储.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件压缩%20-%20gz%20存储.bat) | 单文件压缩为 gz（最快读取速度，结果可复现） |
| [文件压缩 - gz 最佳.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件压缩%20-%20gz%20最佳.bat) | 单文件压缩为 gz（最佳压缩比率，结果可复现） |
| [文件重复清理 - 仅比对大小.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件重复清理%20-%20仅比对大小.bat) | 仅按文件名称和大小比对去重，清理重复文件 |
| [文件重复清理 - 快速版.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件重复清理%20-%20快速版.bat) | 清理重复文件，使用 EveryThing 加速 |
| [文件重复清理.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件重复清理.bat) | 清理重复文件 |
| [文件重命名 - 添加 txt 后缀.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件重命名%20-%20添加%20txt%20后缀.bat) | 在原始文件名和文件后缀的后面，统一添加 txt 后缀 |
| [文件自动解压.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/file/文件自动解压.bat) | 使用内置的密码，自动解压压缩包 |

### 代码管理

| 脚本 | 说明 |
| --- | --- |
| [Git 差异文件导出.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/git/Git%20%E5%B7%AE%E5%BC%82%E6%96%87%E4%BB%B6%E5%AF%BC%E5%87%BA.bat) | 批量导出 Git 仓库中未提交的改动，保存为补丁文件 |
| [Git 差异文件导入.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/git/Git%20%E5%B7%AE%E5%BC%82%E6%96%87%E4%BB%B6%E5%AF%BC%E5%85%A5.bat) | 批量把补丁文件中的改动，导入到 Git 仓库 |
| [Git 设置优化 - 二进制仓库.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/git/Git%20设置优化%20-%20二进制仓库.bat) | 优化 Git 的二进制仓库设置 |
| [Git 设置优化 - 全局默认.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/git/Git%20设置优化%20-%20全局默认.bat) | 优化 Git 的全局默认设置 |
| [Git 提交本地代码.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/git/Git%20提交本地代码.bat) | 批量提交 Git 仓库的本地代码 |
| [Git 同步远端代码.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/git/Git%20同步远端代码.bat) | 批量同步 Git 仓库的远端代码 |
| [Git 仓库文件彻底删除.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/git/Git%20仓库文件彻底删除.bat) | 从所有分支历史中彻底删除指定文件，清理空间 |
| [Git 仓库清理压缩.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/git/Git%20仓库清理压缩.bat) | 清理压缩 Git 仓库，依次清理 reflog、垃圾回收、重新打包 |

### 多媒体工具

| 脚本 | 说明 |
| --- | --- |
| [二维码生成.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/二维码生成.bat) | 将输入的文本编码为二维码图片 |
| [二维码识别.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/二维码识别.bat) | 识别二维码图片并解码为文本 |
| [屏幕录制关闭.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/屏幕录制关闭.bat) | 关闭屏幕录制 |
| [屏幕录制开启 - 0.5 倍分辨率.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/屏幕录制开启%20-%200.5%20倍分辨率.bat) | 开启屏幕录制（输出 0.5 倍分辨率） |
| [屏幕录制开启 - 完整分辨率.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/屏幕录制开启%20-%20完整分辨率.bat) | 开启屏幕录制（输出完整分辨率） |
| [屏幕延时录制开启 - 0.5 倍分辨率.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/屏幕延时录制开启%20-%200.5%20倍分辨率.bat) | 开始屏幕延时慢速录制（输出 0.5 倍分辨率） |
| [屏幕延时录制开启 - 完整分辨率.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/屏幕延时录制开启%20-%20完整分辨率.bat) | 开始屏幕延时慢速录制（输出完整分辨率） |
| [视频编码查看.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频编码查看.bat) | 查看视频的编码格式信息 |
| [视频编码转换为 av1 - 画质优先.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频编码转换为%20av1%20-%20画质优先.bat) | 转换编码为 AV1（画质优先） |
| [视频编码转换为 av1 - 速度优先.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频编码转换为%20av1%20-%20速度优先.bat) | 转换编码为 AV1（速度优先） |
| [视频编码转换为 h264.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频编码转换为%20h264.bat) | 转换编码为 H.264 |
| [视频编码转换为 h265.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频编码转换为%20h265.bat) | 转换编码为 H.265 |
| [视频的画面内容替换.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频的画面内容替换.bat) | 替换视频画面内容 |
| [视频的声音内容替换.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频的声音内容替换.bat) | 替换视频音轨 |
| [视频的音画内容替换.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频的音画内容替换.bat) | 同时替换画面与音轨 |
| [视频分辨率扩大为2倍 - 动漫 AI 版.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频分辨率扩大为2倍%20-%20动漫%20AI%20版.bat) | AI 超分放大视频至 2 倍（动漫模型） |
| [视频分辨率扩大为2倍.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频分辨率扩大为2倍.bat) | 放大视频分辨率至 2 倍 |
| [视频分辨率扩大为3倍 - 动漫 AI 版.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频分辨率扩大为3倍%20-%20动漫%20AI%20版.bat) | AI 超分放大视频至 3 倍（动漫模型） |
| [视频分辨率扩大为4倍 - 动漫 AI 版.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频分辨率扩大为4倍%20-%20动漫%20AI%20版.bat) | AI 超分放大视频至 4 倍（动漫模型） |
| [视频分辨率扩大为4倍 - 通用 AI 版.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频分辨率扩大为4倍%20-%20通用%20AI%20版.bat) | AI 超分放大视频至 4 倍（通用模型） |
| [视频分辨率缩小为0.5倍.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频分辨率缩小为0.5倍.bat) | 缩小视频分辨率至 0.5 倍 |
| [视频封面导出.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频封面导出.bat) | 提取视频封面图 |
| [视频封面检查.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频封面检查.bat) | 检查视频是否含封面 |
| [视频封面嵌入.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频封面嵌入.bat) | 嵌入封面到视频 |
| [视频封面移除.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频封面移除.bat) | 移除视频封面 |
| [视频格式封装为 mkv.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频格式封装为%20mkv.bat) | 封装为 MKV 容器，不做转码 |
| [视频格式封装为 mp4.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频格式封装为%20mp4.bat) | 封装为 MP4 容器，不做转码 |
| [视频合并.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频合并.bat) | 合并多个视频片段 |
| [视频画面截取.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频画面截取.bat) | 截取视频某一帧画面 |
| [视频降噪.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频降噪.bat) | 对视频做降噪处理 |
| [视频切片截取.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频切片截取.bat) | 按指定的时间段切片，截取视频片段 |
| [视频详细参数导出.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频详细参数导出.bat) | 导出视频详细参数信息 |
| [视频音量均衡.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频音量均衡.bat) | 均衡视频音量，将过大或过小的音量，统一到 -16 LUFS |
| [视频音频导出.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频音频导出.bat) | 提取视频中的音频 |
| [视频帧率扩大为2倍 - 通用 AI 版.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频帧率扩大为2倍%20-%20通用%20AI%20版.bat) | AI 插帧把帧率提高至 2 倍 |
| [视频帧率扩大为3倍 - 通用 AI 版.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频帧率扩大为3倍%20-%20通用%20AI%20版.bat) | AI 插帧把帧率提高至 3 倍 |
| [视频帧率扩大为4倍 - 通用 AI 版.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频帧率扩大为4倍%20-%20通用%20AI%20版.bat) | AI 插帧把帧率提高至 4 倍 |
| [视频重命名 - 改为 VID + 生成时间.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频重命名%20-%20改为%20VID%20+%20生成时间.bat) | 按 VID + 生成时间规则重命名视频 |
| [视频重命名 - 改为 mmexport + 保存时间.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频重命名%20-%20改为%20mmexport%20+%20保存时间.bat) | 按微信导出规则重命名视频 |
| [视频重命名 - 添加生成日期前缀.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频重命名%20-%20添加生成日期前缀.bat) | 为视频名添加生成日期前缀 |
| [视频字幕导出.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频字幕导出.bat) | 提取视频字幕 |
| [视频字幕嵌入.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频字幕嵌入.bat) | 嵌入字幕到视频 |
| [视频字幕移除.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/视频字幕移除.bat) | 移除视频字幕 |
| [图片重复清理.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片重复清理.bat) | 比对图片的像素差异，清理内容相似的图片 |
| [图片分辨率扩大为2倍 - 动漫 AI 版.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片分辨率扩大为2倍%20-%20动漫%20AI%20版.bat) | AI 超分放大图片至 2 倍（动漫模型） |
| [图片分辨率扩大为3倍 - 动漫 AI 版.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片分辨率扩大为3倍%20-%20动漫%20AI%20版.bat) | AI 超分放大图片至 3 倍（动漫模型） |
| [图片分辨率扩大为4倍 - 动漫 AI 版.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片分辨率扩大为4倍%20-%20动漫%20AI%20版.bat) | AI 超分放大图片至 4 倍（动漫模型） |
| [图片分辨率扩大为4倍 - 通用 AI 版.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片分辨率扩大为4倍%20-%20通用%20AI%20版.bat) | AI 超分放大图片至 4 倍（通用模型） |
| [图片分辨率缩小 - 0.2 倍分辨率.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片分辨率缩小%20-%200.2%20倍分辨率.bat) | 把图片分辨率缩小为 0.2 倍（1/5） |
| [图片分辨率缩小 - 0.5 倍分辨率.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片分辨率缩小%20-%200.5%20倍分辨率.bat) | 把图片分辨率缩小为 0.5 倍（1/2） |
| [图片格式转换为 jpg - 最佳质量.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片格式转换为%20jpg%20-%20最佳质量.bat) | 图片格式转换为 JPG，使用最佳质量和完整色彩 |
| [图片格式转换为 jpg - 最小文件.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片格式转换为%20jpg%20-%20最小文件.bat) | 图片格式转换为 JPG，使用最差质量和不完整色彩 |
| [图片格式转码为 png.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片格式转码为%20png.bat) | 图片格式转换为 PNG，使用无损压缩，保留透明通道 |
| [图片缩放裁切 - 960x540.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片缩放裁切%20-%20960x540.bat) | 将图片等比缩放并居中裁切为 960x540 |
| [图片缩放裁切 - 1920x1080.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片缩放裁切%20-%201920x1080.bat) | 将图片等比缩放并居中裁切为 1920x1080 |
| [图片详细参数导出.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片详细参数导出.bat) | 导出图片详细参数信息 |
| [图片修改时间与命名检查.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片修改时间与命名检查.bat) | 检查图片修改时间与文件名是否一致 |
| [图片修改时间与命名刷新一致.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片修改时间与命名刷新一致.bat) | 把图片修改时间刷新为与文件名一致 |
| [图片重命名 - 改为 IMG + 拍摄时间.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片重命名%20-%20改为%20IMG%20+%20拍摄时间.bat) | 按 IMG + 拍摄时间重命名图片 |
| [图片重命名 - 改为 IMG + 修改时间.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片重命名%20-%20改为%20IMG%20+%20修改时间.bat) | 按 IMG + 修改时间重命名图片 |
| [图片重命名 - 改为 mmexport + 保存时间.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片重命名%20-%20改为%20mmexport%20+%20保存时间.bat) | 按微信导出规则重命名图片 |
| [图片重命名 - 改为 QQ截图 + 修改时间.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片重命名%20-%20改为%20QQ截图%20+%20修改时间.bat) | 按 QQ 截图规则重命名图片 |
| [图片重命名 - 改为 Screenshot + 截屏时间.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片重命名%20-%20改为%20Screenshot%20+%20截屏时间.bat) | 按 Screenshot 规则重命名图片 |
| [图片重命名 - 改为 拍摄时间序号.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/图片重命名%20-%20改为%20拍摄时间序号.bat) | 按拍摄时间 + 序号重命名图片 |
| [网页视频下载.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/网页视频下载.bat) | 下载 YouTube / AcFun / Bilibili / X.com 视频 |
| [音频封面导出.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/音频封面导出.bat) | 提取音频封面图 |
| [音频封面嵌入.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/音频封面嵌入.bat) | 嵌入封面到音频 |
| [音频封面移除.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/音频封面移除.bat) | 移除音频封面 |
| [音频格式转换为 m4a.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/media/音频格式转换为%20m4a.bat) | 音频编码转换为 m4a 格式 |

### 网络服务

| 脚本 | 说明 |
| --- | --- |
| [内网穿透 CloudFlare.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/server/内网穿透%20CloudFlare.bat) | 通过 CloudFlare 建立内网穿透隧道 |
| [内网穿透 Frp.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/server/内网穿透%20Frp.bat) | 通过 Frp 建立内网穿透隧道 |
| [文件服务器 OpenList.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/server/文件服务器%20OpenList.bat) | 启动 OpenList 文件服务器 |

### 系统优化

| 脚本 | 说明 |
| --- | --- |
| [打开虚拟应用列表.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/system/打开虚拟应用列表.bat) | 打开 Windows 虚拟应用列表 |
| [打开自启动文件夹 - 当前用户.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/system/打开自启动文件夹%20-%20当前用户.bat) | 打开当前用户的启动文件夹 |
| [打开自启动文件夹 - 所有用户.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/system/打开自启动文件夹%20-%20所有用户.bat) | 打开所有用户的启动文件夹 |
| [局域网机器扫描.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/system/局域网机器扫描.bat) | 扫描局域网内存在的主机 |
| [垃圾文件清理.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/system/垃圾文件清理.bat) | 清理系统垃圾文件，删除到回收站中 |
| [清理浏览器的组织管理策略.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/system/清理浏览器的组织管理策略.bat) | 清理 Chrome 浏览器的组织管理策略的注册表项 |
| [图标缓存清理.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/system/图标缓存清理.bat) | 清理重建图标缓存 |
| [显示器关闭.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/system/显示器关闭.bat) | 关闭显示器 |
| [显示器开启.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/system/显示器开启.bat) | 开启显示器 |
| [修改 hosts 文件.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/system/修改%20hosts%20文件.bat) | 用记事本打开系统 hosts 文件，编辑保存后自动刷新 DNS 缓存 |
| [重启桌面进程.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/console/system/重启桌面进程.bat) | 重启 Windows 资源管理器进程 |

### 窗体程序

| 脚本 / 文件 | 说明 |
| --- | --- |
| [MyBatchTask 任务管理.ps1](https://github.com/MoonLord-LM/MyBatch/blob/master/gui/MyBatchTask%20任务管理.ps1) | 图形化界面的任务批量管理工具 |
| [MyLLMAgent 智能助手.ps1](https://github.com/MoonLord-LM/MyBatch/blob/master/gui/MyLLMAgent%20智能助手.ps1) | LLM Agent 智能助手工具 |
| [精简 ps1 代码.bat](https://github.com/MoonLord-LM/MyBatch/blob/master/gui/精简%20ps1%20代码.bat) | 精简 ps1 脚本文件，移除多余的注释和空行 |

## [工程结构]

```
MyBatch/
├── console/
│   ├── file/         # 文件处理
│   ├── git/          # 代码仓库
│   ├── media/        # 多媒体工具
│   ├── server/       # 网络服务
│   └── system/       # 系统优化
├── gui/              # 窗体程序
├── example/          # 零散示例脚本
├── LLM.md            # 提示信息
├── README.md         # 工程说明
└── self-check.bat    # 自检脚本
```
