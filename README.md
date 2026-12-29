# IndexTTSMac

**在 Apple Silicon Mac 上，用一段参考人声为文字配音。** 导入录音、挑选音色、调整语气，再把满意的版本导出为 WAV。模型准备好后，整个过程可以离线完成。

IndexTTSMac 是一款基于 [IndexTTS 2.0](https://github.com/index-tts/index-tts) 的原生 macOS 应用。界面使用 SwiftUI，推理使用 Swift 和 MLX，采用非量化 FP32 权重和 25 步扩散。Lite 版首次下载、转换模型和生成配音都在应用内完成。

**[下载 Mac 图形安装器（1.14 MB）](https://github.com/Junelovely/IndexTTSMac/releases/download/installer-v1.0.0/IndexTTSMac-Setup.dmg)** · [安装说明](Installer/README.md) · [版本与校验文件](https://github.com/Junelovely/IndexTTSMac/releases/tag/installer-v1.0.0)

适用于 Apple Silicon Mac，需 macOS 14 或更高版本、完整 Xcode 和 Metal Toolchain。安装器会引导你选择 Lite 或 Full，联网获取源码和依赖后在本机编译。安装器不含引擎或模型，未经 Apple 公证。请先确认有权使用[上游引擎](https://github.com/chenlu-hung/indextts2-mlx/tree/a1cd1cd7c52e0930e7cf5c55f4fe910167e2c51e)。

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

使用图形安装器时，打开 DMG，双击 **IndexTTSMac Setup**，选择版本和引擎来源，再点「开始安装」。如需手动构建，请按下方步骤操作。使用模型前请阅读[模型许可](Notices/IndexTTS-ZH.txt)。

| 版本 | 模型如何准备 | 适用场景 |
| --- | --- | --- |
| **Lite** | 首次打开时从 Hugging Face 下载，或导入已有目录 | 日常使用和开发。更新应用时可继续使用原有模型 |
| **Full** | 构建时将已校验的 11 个文件放入应用包 | 离线使用。移动整个应用即可保留模型 |

第一次使用建议先构建 Lite。已有完整模型可直接查看 [Full 构建与 DMG 打包步骤](Docs/DEVELOPMENT.md#构建-full-与打包-dmg)。

| 项目 | 要求 |
| --- | --- |
| 电脑与系统 | Apple Silicon Mac，macOS 14 或更高版本 |
| 构建工具 | 完整 Xcode、Metal 工具链、Git 和 Python 3 |
| 磁盘空间 | 模型约 6.09 GB，准备模型时请预留至少 8 GB，构建缓存另计 |

### 1. 构建 Lite

```sh
git clone https://github.com/Junelovely/IndexTTSMac.git
cd IndexTTSMac
xcrun metal --version
./build.sh
```

构建完成后，项目目录里会出现 `IndexTTSMac.app`。若 Metal 版本检查失败，请先确认 Xcode 的 Metal 工具链已安装。

### 2. 启动并准备模型

```sh
open ./IndexTTSMac.app
```

![初次启动时可下载模型或导入已有目录](Docs/setup.png)

- **首次下载**　点「立即下载」，等待约 6.09 GB 文件下载完成。应用自动整理和校验权重，随后进入工作台。需要保存在其他磁盘时，先点「更改」选择专用文件夹。
- **已有模型**　点「导入已有模型」，选择[包含 11 个文件的目录](Docs/USAGE.md#导入已有文件)。默认目录已有完整模型时会直接校验，无需下载。
- **中途退出**　再次打开应用，点「继续下载」。下载只在应用运行时进行。

顶栏显示「IndexTTS 2.0」后即可生成。每次生成都会重新校验并加载模型，短句也需要等待加载完成。

### 3. 可选的 Full 离线版

默认模型准备好后，退出应用，回到仓库目录执行下列命令。请使用完整 Git 克隆，以便脚本读取 Full 所需的 `v2.0.0` 源码。

```sh
python3 Tools/build-full.py
open "IndexTTSMac Full.app"
```

Full 应用约 6.11 GB，首次启动即可离线校验和使用。原模型目录会保留，Lite 可以继续使用它。

## 数据与隐私

合成在 Mac 上完成，稿件和参考音频不会上传。应用只在主动录制时申请麦克风权限。音色库和可选的生成历史以未加密的本地文件保存，详见[数据位置与保存规则](Docs/USAGE.md#数据位置与保存规则)。

## 许可与致谢

本项目的原创应用代码和配套脚本采用 [MIT 许可证](LICENSE)，© 2026 Junelovely。允许修改、分发和商用，请保留版权声明和许可文本。

感谢 [IndexTTS](https://github.com/index-tts/index-tts)、[indextts2-mlx](https://github.com/chenlu-hung/indextts2-mlx) 和 [MLX Swift](https://github.com/ml-explore/mlx-swift) 项目。

- 模型和第三方组件各自适用其授权条款。请阅读[中文模型许可](Notices/IndexTTS-ZH.txt)、[英文模型许可](Notices/IndexTTS-EN.txt)与[组件来源](Notices/Sources.txt)，并确保有权使用所选声音和文本。
- [Swift 推理引擎的固定版本](https://github.com/chenlu-hung/indextts2-mlx/tree/a1cd1cd7c52e0930e7cf5c55f4fe910167e2c51e)未见独立许可证。构建脚本会从上游获取引擎。本项目的 MIT 许可不涵盖该引擎、模型或包含它们的完整应用，未经相应授权请勿分发。

> 该衍生品对原模型所作的任何改动与原模型原始权利人无关，原始权利人对该衍生品不背书、不担保、不承担责任。
