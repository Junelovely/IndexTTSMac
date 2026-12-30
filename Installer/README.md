# IndexTTS 2.0 for Mac 安装器

可选用[适合 AI 助手的命令行安装流程](https://github.com/Junelovely/IndexTTSMac/blob/main/AI_INSTALL.md)，支持环境检查、复用已有模型、补齐下载和自动校验。

安装器 1.2 在本机编译工作台 2.3，Lite 和 Full 共用相同版本的应用源码。适用于 macOS 14 及以上版本的 Apple Silicon Mac。此安装器不含推理引擎、模型或预编译的配音工作台。

## 开始前

1. 安装完整 Xcode，首次打开时按提示完成工具配置，并安装 Metal Toolchain。安装器会检查 Xcode、Metal 和系统 Python 3。
2. 确认有权获取、编译和使用 [chenlu-hung/indextts2-mlx](https://github.com/chenlu-hung/indextts2-mlx/tree/a1cd1cd7c52e0930e7cf5c55f4fe910167e2c51e)。固定版本未见独立许可证。安装器本身不授予任何引擎或模型权利。
3. 保持联网。安装器从 GitHub 获取固定版本的应用源码、MLX 和编译依赖并核对 SHA-256。首次构建可能需要几分钟。安装程序及生成的应用使用本机签名，未经 Apple 公证。

## 安装

打开磁盘映像，双击 IndexTTSMac Setup。安装目标默认为当前用户的「应用程序」文件夹。遇到同名应用时，请移走旧版或改选其他目录。

- Lite 需要至少 5 GB 构建空间，首次使用时可在工作台里下载或导入约 6.09 GB 的模型。下载模型时请预留 8 GB。
- Full 需要至少 12 GB 构建空间，并需选择已备齐 11 个模型文件的目录。可先用 Lite 准备模型。Full 在安装时联网编译，完成后即可离线使用。

默认从本地导入已获授权的引擎源码包，格式为 GitHub codeload 提供的 tar.gz，提交为 a1cd1cd7c52e0930e7cf5c55f4fe910167e2c51e。此方式不会自动下载引擎。若有权从上游获取源码，也可主动选择联网获取。确认使用权限后点「开始安装」。

安装器仅在本机编译，校验完成后将应用写入目标目录。安装日志保存在当前用户的 Library/Logs/IndexTTSMacInstaller 中。仅使用已获授权的声音与文本。使用模型前请阅读[模型许可](https://github.com/Junelovely/IndexTTSMac/blob/v2.3.0/Notices/IndexTTS-ZH.txt)和[组件来源](https://github.com/Junelovely/IndexTTSMac/blob/v2.3.0/Notices/Sources.txt)。

## 连接 AI 助手

工作台 2.3 内置本地 MCP，默认关闭。打开工作台顶部的「MCP」，授权音色，启用本机调用，再点「自检」和「复制配置」。如从旧版升级，请检查助手配置中的应用路径。详见[接入与测试步骤](https://github.com/Junelovely/IndexTTSMac/blob/v2.3.0/Docs/LOCAL-MCP.md)。

## 安装器源码

在项目根目录运行 `bash Installer/build.sh` 可重新生成安装器 DMG。安装器采用 MIT 许可，版权声明见 LICENSE。要使用其他版本的源码，请先复核安装脚本中的源地址、文件哈希和构建流程。
