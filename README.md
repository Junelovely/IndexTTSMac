# IndexTTSMac

在 Apple Silicon 上用 IndexTTS 2.0 做本地配音。SwiftUI 负责编辑和试听，Swift 与 MLX 在本机执行推理。模型准备好后可以断网使用，生成时无需 Python 或后台服务。

[使用指南](Docs/USAGE.md) · [开发指南](Docs/DEVELOPMENT.md) · [深色小窗口](Docs/compact.png) · [模型与依赖来源](Notices/Sources.txt)

![三栏工作台，左侧选择音色和八维情感，中间编写稿件，右侧试听与导出](Docs/workspace.png)

*界面截图使用程序生成的测试波形，不含真人录音。*

## 能做什么

- **选音色**　拖入文件或录音，在波形上选取 1–15 秒，常用片段可以存入本地音色库。
- **调情感**　沿用说话人的情绪，单独指定情绪参考，或手动混合八维情感。
- **写稿件**　检查数字、日期、金额的读法，预览实际分段和词元数，调整停顿、采样参数与种子。
- **做对比**　保留两个版本切换试听，导出整段或选区为 WAV。自动历史默认关闭，退出前请导出需要保留的成品。

## 从源码运行

需要 Apple Silicon Mac、macOS 14 或更高版本、完整 Xcode 与 Metal 工具链、Python 3 和 Git。首次构建需访问 GitHub。请先阅读下方的授权说明。

```sh
git clone https://github.com/Junelovely/IndexTTSMac.git
cd IndexTTSMac
xcrun metal --version
./build.sh
```

构建结果在当前目录的 `IndexTTSMac.app`。仓库只保存可编辑的源码、脚本、校验清单和文档，模型约 **6.09 GB**，由本机单独管理。无需安装 YZY 启动器。

**已有模型**　默认目录为 `~/Library/Application Support/IndexTTSMac/Models/standard`。应用启动时会校验并复用已有文件。其他位置的完整模型可在顶栏菜单选择。当前配置使用非量化 FP32 权重和 25 步扩散，文件须匹配[主权重](main.sha256)和[辅助权重](converted.sha256)清单。

**首次准备**　为模型和临时文件预留至少 12 GB。缺少辅助成品时请先安装 [uv](https://docs.astral.sh/uv/)，然后在项目目录执行 `./prepare.command`。工具只补齐缺项，优先读取本地匹配的辅助权重，其余从 Hugging Face 获取。下载中断可重新执行。详见[导入与恢复](Docs/USAGE.md#权重首次准备与恢复)。

```sh
open ./IndexTTSMac.app
```

选择一段有授权的清晰人声，建议 3–10 秒。输入一句话，按 **⌘↩** 生成，试听后导出 WAV。音频、稿件与历史保存在本机，历史和音色库没有加密。

## 继续开发

直接修改 [Sources](Sources) 里的 Swift 文件，退出当前构建的应用后执行 `./build.sh` 和 `./test.sh`。重新构建不需要重新下载已就绪的模型。[开发指南](Docs/DEVELOPMENT.md)列出了源码入口、依赖固定方式和测试命令。

## 授权与使用范围

本项目原创应用代码与配套脚本采用 [MIT 许可证](LICENSE)，© 2026 Junelovely。允许修改、分发与商用，复制或分发时请保留版权声明和许可文本。

- [IndexTTS 2.0](https://github.com/index-tts/index-tts) 的模型和第三方组件各有独立条款。使用模型前请阅读[中文许可](Notices/IndexTTS-ZH.txt)、[英文许可](Notices/IndexTTS-EN.txt)和[组件来源](Notices/Sources.txt)。仅使用获得授权的声音和文本。
- [Swift 推理引擎](https://github.com/chenlu-hung/indextts2-mlx/tree/a1cd1cd7c52e0930e7cf5c55f4fe910167e2c51e)的固定版本未见独立许可证。本仓库只提供本项目的适配逻辑，构建时从上游获取引擎。MIT 授权不涵盖该引擎、模型或整套构建产物。请在取得相应授权后使用，未经许可请勿分发含引擎的应用。

> 该衍生品对原模型所作的任何改动与原模型原始权利人无关，原始权利人对该衍生品不背书、不担保、不承担责任。
