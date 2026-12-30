# IndexTTS 2.0 for Mac

**Apple Silicon 原生离线配音与声音克隆，支持[本地 MCP](Docs/LOCAL-MCP.md)。** 在 Mac 上拖入参考录音，输入文字，按 ⌘↩ 生成配音。也可以让 Codex 等 AI 助手使用已授权的音色，一次生成 2–16 条独立的 WAV 文件。

**[工作台 2.3](https://github.com/Junelovely/IndexTTSMac/tree/v2.3.0) · [安装器 1.2](https://github.com/Junelovely/IndexTTSMac/releases/tag/installer-v1.2.0) · [MCP v1 接入指南](Docs/LOCAL-MCP.md)**

- **在工作台配音**　用参考录音引导情绪，或手动调节八维情感。长稿可以边生成边试听，只重做需要修改的段落。
- **从 AI 助手调用**　Lite 和 Full 均内置 stdio MCP 服务。一次配置后，客户端可在工作台关闭时按需启动服务，无需开放网络端口。
- **实测通过**　已在一体版 2.3 上通过 Codex App Server 调用全部 6 个工具，完成状态检查、音色查询、单篇合成、批量合成、进度查询和任务取消。

IndexTTSMac 基于 [IndexTTS 2.0（IndexTTS2）](https://github.com/index-tts/index-tts)，采用 SwiftUI、MLX Swift 和 Metal GPU 加速，保留非量化 FP32 权重和 25 步扩散。模型就绪后可断网合成。

**[下载图形安装器 1.2（工作台 2.3）](https://github.com/Junelovely/IndexTTSMac/releases/download/installer-v1.2.0/IndexTTSMac-Setup.dmg)** · **[让 AI 帮你安装](https://github.com/Junelovely/IndexTTSMac/blob/main/AI_INSTALL.md)** · [安装说明](https://github.com/Junelovely/IndexTTSMac/blob/main/Installer/README.md) · [版本与校验文件](https://github.com/Junelovely/IndexTTSMac/releases/tag/installer-v1.2.0)

安装器不含引擎、模型或成品应用，需联网在本机编译，未经 Apple 公证。请先确认有权使用[上游引擎](https://github.com/chenlu-hung/indextts2-mlx/tree/a1cd1cd7c52e0930e7cf5c55f4fe910167e2c51e)，并阅读[模型许可](Notices/IndexTTS-ZH.txt)。

## 让 AI 安装工作台并接入 MCP

```text
请按 https://github.com/Junelovely/IndexTTSMac/blob/main/AI_INSTALL.md 在这台 Mac 上安装 IndexTTS 2.0 for Mac，并为当前客户端接入本地 MCP。先检查已有版本和模型，工作台需 2.3 或更高版本，新装选 Lite。保留旧版和原有客户端配置。需要确认的引擎来源、使用权限和模型下载请一次问清。校验后打开工作台，由我选择授权音色。用 health 和 list_voices 验证连接，告诉我安装位置和结果。
```

## 让 AI 助手生成配音

1. 在工作台顶部点 **MCP**，授权库内音色，或添加有效期为 2 小时的临时参考。需要长期保存成品时，先选项目输出文件夹。
2. 启用本机调用，点「自检」。用「复制配置」接入支持 stdio 的客户端。Codex 用户可直接使用[终端配置命令](Docs/LOCAL-MCP.md#接入-codex)。
3. 在客户端新建对话，试试下面的指令。

> 使用 indextts 查看可用音色。如果只有一个，用亲切的语气把“欢迎回来。”和“今天我们从海边出发。”分别生成两条配音。等两条都完成后，给我两个 WAV 文件的路径。

MCP 默认关闭。开启后，同一 macOS 账户的客户端共享已授权音色。合成在本机完成，客户端仍可能把文字或结果发送给远程模型。详见[授权、任务和输出管理](Docs/LOCAL-MCP.md)。

## 我的 Mac 能跑吗？

| 项目 | 配置与建议 |
| --- | --- |
| 芯片与系统 | Apple Silicon（M 系列），应用最低部署目标 macOS 14。暂不支持 Intel Mac。 |
| 统一内存 | 短句建议 **24 GB 起**，长稿或同时运行其他大应用建议 32 GB 以上。仅在 48 GB 机型实测，16 GB 可能出现内存压力，8 GB 不建议使用。 |
| 磁盘 | Lite 应用约 19 MB，另需 6.09 GB 模型。Full 含模型约 6.11 GB。两版用同一套权重。 |
| 安装空间 | Lite 构建需 5 GB，准备模型另预留 8 GB。Full 在已有模型之外需 12 GB 构建空间。Xcode 和缓存另计。 |
| 安装工具 | 完整 Xcode、Metal Toolchain、Python 3.9+，源码方式另需 Git。工具版本须兼容当前系统。首次获取源码及模型需访问 GitHub 和 Hugging Face。 |

### 为什么占用较小？

- **安装体积**　应用直接使用 macOS 界面和音频框架，省去 Electron、Python 环境、PyTorch 和 Gradio。模型只保留推理所需的数据，Lite 更新时可以沿用已有模型。
- **运行内存**　长稿按段依次合成，段间清理 MLX 缓存。合成进程在任务结束后退出，空闲时无需常驻整套模型，代价是下一次生成需要重新加载。
- **原生支持**　应用和合成进程直接运行 arm64 代码，无需 Rosetta 2。MLX 使用统一内存，支持 Metal GPU 加速。CPU 也参与处理，当前没有专门接入 Apple 神经网络引擎（ANE）。

在 **M4 Pro · 48 GB** 上，四条不同短台词分开生成平均共需 15.82 秒，合批平均需 10.02 秒。三轮配对平均节省 **36.6%**，各条音频数据与独立生成一致。长稿、不同参考和其他机型的表现会有差异。[查看内存实测和测试条件](Docs/PERFORMANCE.md)

[快速开始](#快速开始) · [使用指南](Docs/USAGE.md) · [开发指南](Docs/DEVELOPMENT.md) · [深色界面](Docs/compact.png) · [许可与致谢](#许可与致谢)

![IndexTTSMac 配音工作台。左侧选择参考音色和情感，中间编辑稿件与预览分段，右侧试听、对比和导出成品。](Docs/workspace.png)

## 批量配音与长稿试听

- **多条独立台词**　选择音色后打开「多情绪 · 分段 · 批量」→「批量台词」，每行一条，每条最多 120 字且需能读成一个分段。可以边生成边试听或导出已完成的台词。
- **长稿提前听**　按 ⌘↩ 生成，首段就绪后点「试听」或「接续试听」。生成速度跟不上播放时会显示缓冲提示。
- **只改一个段落**　在「长稿 · 分段试听」中生成整篇，完成后选择「重做此段」。其余段落沿用上次音频。

![批量台词逐条试听、选用与导出](Docs/dialogue.png)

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

两版都使用 IndexTTS 2.0。Lite 和 Full 共享 2.3 工作台，区别在模型存放位置。初次使用推荐 Lite。已有完整模型可直接查看 [Full 构建与 DMG 打包步骤](Docs/DEVELOPMENT.md#构建-full-与打包-dmg)。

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
- **已有模型**　点「导入已有模型」，选择[包含 11 个文件的目录](Docs/USAGE.md#导入已有文件)。默认目录已有完整模型时无需下载。启动时先预检，显式导入仍执行完整校验。
- **中途退出**　再次打开应用，点「继续下载」。下载只在应用运行时进行。

顶栏显示「生成时完整校验」即可提交，表示预检已通过。需要提前核实全部文件时可点模型菜单的「重新校验」。每个生成任务都会完整校验并重新加载模型。

### 3. 可选的 Full 离线版

默认模型准备好后，退出应用，回到仓库目录执行下列命令。脚本会使用当前目录的源码，首次构建需要联网获取编译依赖。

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
