# IndexTTSMac

**在 Apple Silicon Mac 上，用一段参考人声为文字配音。** 导入录音、挑选音色、调整语气，再把满意的版本导出为 WAV。模型准备好后，整个过程可以离线完成。

IndexTTSMac 是一款基于 [IndexTTS 2.0](https://github.com/index-tts/index-tts) 的原生 macOS 应用。界面使用 SwiftUI，推理使用 Swift 和 MLX，采用非量化 FP32 权重和 25 步扩散。Python 只用于构建和准备模型。

[快速开始](#快速开始) · [使用指南](Docs/USAGE.md) · [开发指南](Docs/DEVELOPMENT.md) · [深色界面](Docs/compact.png) · [许可与致谢](#许可与致谢)

![IndexTTSMac 配音工作台。左侧选择参考音色和情感，中间编辑稿件与预览分段，右侧试听、对比和导出成品。](Docs/workspace.png)

## 用两种语气读同一段话

> 清晨的第一班渡轮，轻轻靠上码头。趁风还小，一起去海边走走吧。

1. **选一段声音。** 拖入已获授权的录音，或直接用麦克风录制。在波形上选取 3–10 秒清晰、无伴奏的独白，常用片段可以存入音色库。
2. **先听原声语气。** 粘贴上面的稿件，选择「随音色」，按 **⌘↩** 生成。试听后点「保留为 B」。
3. **再试一次。** 保持音色和稿件不变，切到「手动八维」，从「预设」里选「活力」，再次生成。也可以用另一段录音作为情绪参考。
4. **切换 A 和 B 试听。** 选择喜欢的版本，导出整段或波形选区。成品为 22.05 kHz、16 位、单声道 WAV。

写长稿时，可用「分段预览」核对日期、金额和百分比的读法，在「高级参数」里调整段间停顿。自动保存历史默认关闭，退出前记得导出成品。

## 快速开始

本仓库提供源码。首次构建需要访问 GitHub，首次准备模型需要访问 Hugging Face。安装前请阅读[模型许可](Notices/IndexTTS-ZH.txt)。

| 项目 | 要求 |
| --- | --- |
| 电脑与系统 | Apple Silicon Mac，macOS 14 或更高版本 |
| 构建工具 | 完整 Xcode、Metal 工具链、Git 和 Python 3 |
| 模型准备 | 首次转换辅助权重需要 [uv](https://docs.astral.sh/uv/) |
| 磁盘空间 | 模型约 6.09 GB，准备模型时请预留至少 12 GB，构建缓存另计 |

### 1. 构建应用

```sh
git clone https://github.com/Junelovely/IndexTTSMac.git
cd IndexTTSMac
xcrun metal --version
./build.sh
```

构建完成后，项目目录里会出现 `IndexTTSMac.app`。若 Metal 版本检查失败，请先确认 Xcode 的 Metal 工具链已安装。

### 2. 准备模型

首次使用时，在项目目录运行以下命令。脚本会下载缺失文件、转换辅助权重并校验 SHA-256。下载中断后可以再次运行。

```sh
./prepare.command
```

模型默认保存在 `~/Library/Application Support/IndexTTSMac/Models/standard`。**重新构建应用时，无需再次下载模型。** 已有匹配的完整模型可跳过这一步，启动后从顶栏选择模型目录。只有部分权重时，参见[导入已有文件](Docs/USAGE.md#导入已有文件)。

### 3. 启动

```sh
open ./IndexTTSMac.app
```

顶栏显示「IndexTTS 2.0」后即可生成。每次生成都会重新校验并加载模型，短句也需要等待加载完成。

## 数据与隐私

合成在 Mac 上完成，稿件和参考音频不会上传。应用只在主动录制时申请麦克风权限。音色库和可选的生成历史以未加密的本地文件保存，详见[数据位置与保存规则](Docs/USAGE.md#数据位置与保存规则)。

## 许可与致谢

本项目的原创应用代码和配套脚本采用 [MIT 许可证](LICENSE)，© 2026 Junelovely。允许修改、分发和商用，请保留版权声明和许可文本。

感谢 [IndexTTS](https://github.com/index-tts/index-tts)、[indextts2-mlx](https://github.com/chenlu-hung/indextts2-mlx) 和 [MLX Swift](https://github.com/ml-explore/mlx-swift) 项目。

- 模型和第三方组件各自适用其授权条款。请阅读[中文模型许可](Notices/IndexTTS-ZH.txt)、[英文模型许可](Notices/IndexTTS-EN.txt)与[组件来源](Notices/Sources.txt)，并确保有权使用所选声音和文本。
- [Swift 推理引擎的固定版本](https://github.com/chenlu-hung/indextts2-mlx/tree/a1cd1cd7c52e0930e7cf5c55f4fe910167e2c51e)未见独立许可证。构建脚本会从上游获取引擎。本项目的 MIT 许可不涵盖该引擎、模型或包含它们的完整应用，未经相应授权请勿分发。

> 该衍生品对原模型所作的任何改动与原模型原始权利人无关，原始权利人对该衍生品不背书、不担保、不承担责任。
