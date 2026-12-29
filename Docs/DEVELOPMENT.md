# 开发指南

[项目首页](../README.md) · [使用指南](USAGE.md)

## 修改与重建

首次拉取后，进入仓库目录。已有本地改动时先提交或暂存，再同步主分支。

```sh
git switch main
git pull --ff-only
git switch -c feature/my-change
```

在仓库中编辑源码。退出本目录之前构建的应用，然后运行以下命令。

```sh
./build.sh
./test.sh
open ./IndexTTSMac.app
```

构建输出采用本地 ad hoc 签名，未公证。脚本在项目所在卷完成暂存和签名校验，再替换本项目通过检查的旧应用。若目标是符号链接、应用标识不同或签名已失效，脚本会保留目标并停止。不同源码副本共享默认模型、音色库和历史目录。

## 从哪里改

| 需求 | 主要入口 |
| --- | --- |
| 窗口、波形、设置与资料面板 | [Window](../Sources/Window.swift)、[WavePanel](../Sources/WavePanel.swift)、[Settings](../Sources/Settings.swift)、[Library](../Sources/Library.swift) |
| 编辑状态、录音和文件操作 | [Studio](../Sources/Studio.swift)、[Actions](../Sources/Actions.swift)、[Audio](../Sources/Audio.swift)、[Recorder](../Sources/Recorder.swift)、[Vault](../Sources/Vault.swift) |
| 文本规范化、分段和参数 | [Script](../Sources/Script.swift)、[Plan](../Sources/Plan.swift)、[Jobs](../Sources/Jobs.swift) |
| 推理、进度、取消和重试 | [main](../Sources/main.swift)、[Worker](../Sources/Worker.swift)、[Engine](../Sources/Engine.swift) |
| 模型准备与引擎适配 | [ModelSetup](../Sources/ModelSetup.swift)、[ModelTransfer](../Sources/ModelTransfer.swift)、[ModelAssets](../Sources/ModelAssets.swift)、[integrate.py](../integrate.py) |

每个任务由应用自己的 `--job` 子进程执行。主进程管理界面、进度、取消、试听和导出。每次任务重新校验并加载模型，因此短句也有启动开销。子进程结束后可以释放模型内存。

## 构建流程

[build.sh](../build.sh) 通过 [dependencies.sh](../dependencies.sh) 从 GitHub 获取固定版本的归档并核对 SHA-256。引擎源码只在本地缓存中展开。[integrate.py](../integrate.py) 对工作副本应用适配逻辑，检查变更前后的哈希。升级引擎时请逐项复核改动范围和预期结果。

脚本在 `~/Library/Caches/IndexTTSMacSource/project` 组装 Swift Package，并用 xcodebuild 编译 Release 版本。仓库根目录的 [Package.swift](../Package.swift) 是组装模板，请使用 `./build.sh` 构建。缓存中的修改会在下次构建时被覆盖。多个副本共享缓存，请串行构建。

构建日志在 `~/Library/Caches/IndexTTSMacSource/build.log`。若缓存损坏，退出构建后可移走该缓存目录并重试。模型与用户数据保存在独立的 Application Support 目录。

## 测试

先执行一次构建。基础测试会生成临时音频，覆盖文本分段、参数、模型准备、静音门限、录音回调模拟、历史、导出、取消及签名检查。缺少默认目录的分词器时会跳过真实分词测试。

```sh
./test.sh
bash Tests/formats.sh  # 可选，需要 ffmpeg，检查 WAV、M4A、MP3 选区
./render.sh            # 可选，需要图形会话和默认目录的完整模型
```

真实合成测试需要默认目录的完整模型。将一段已获授权的 3–5 秒清晰人声保存为 PCM WAV，命名为 `voice_01.wav`，通过环境变量指定它所在的目录。测试会在临时目录重复该音频以检查长参考选区。

```sh
INDEXTTS_TEST_EXAMPLES="$HOME/IndexTTS-examples" ./test.sh integration
```

测试音频、日志、模型、个人目录和本机构建产物均应留在本机。提交前请检查 `git diff --cached --stat` 及实际文件内容。

## Lite 版下载与验证

[ModelPlan.json](../Resources/ModelPlan.json) 固定了上游提交、下载长度、校验值、张量头信息与文件布局。清单不含参数数据。运行时只读取固定布局的字节区间，不反序列化 Python 对象。切换权重版本时，需同时更新下载清单与最终文件哈希，并与参考转换结果逐项比对。

`./test.sh` 包含本地 HTTP 服务模拟的中断、跨进程续传、错误范围、校验失败和文件冲突测试。运行 `bash Tests/setup.sh` 可在有图形会话和完整模型的 Mac 上验证欢迎窗口、目录导入、重新启动和进入工作台。可把已有模型目录作为第一个参数传入。

`prepare.py` 和 `prepare.command` 保留为开发时的参考转换工具，不随 Lite 应用打包。构建 Lite 只需 Python 标准库。直接使用参考工具转换原始辅助权重时仍需 uv。

## 构建 Full 与打包 DMG

两个构建过程共享缓存，请依次执行。Full 可直接使用 Lite 准备的模型。首次运行 Full 构建脚本需要 Git 仓库中已有 [v2.0.0](https://github.com/Junelovely/IndexTTSMac/tree/v2.0.0) 对应的提交。浅克隆可以先运行 `git fetch origin tag v2.0.0`。如果手头只有源码压缩包，请按[首页步骤](../README.md#快速开始)完整克隆仓库。

### 构建 Full

[构建脚本](../Tools/build-full.py)在临时目录中检出固定版本，设置应用内模型路径，再逐个复制并校验模型文件。成功后会在仓库根目录生成独立签名的 `IndexTTSMac Full.app`。保留原来的模型目录，方便 Lite 继续使用。

```sh
python3 Tools/build-full.py
```

若使用自选目录，改用下列命令，将路径换成包含 11 个模型文件的目录。

```sh
python3 Tools/build-full.py --model "/Volumes/Audio/Models/standard"
```

Full 使用固定的 2.0 工作台和内置模型配置，启动时优先校验包内权重。当前分支对 Lite 2.1 的修改不会自动带入 Full。若要修改 Full 的构建逻辑，请查看脚本中的 `customize` 和 `embed` 函数。

### 生成安装映像

先构建对应的应用，再按需运行[打包脚本](../Tools/package.sh)。

| 应用 | 打包命令 | 生成文件 |
| --- | --- | --- |
| `IndexTTSMac.app` | `bash Tools/package.sh Lite` | `IndexTTSMac-Lite.dmg` |
| `IndexTTSMac Full.app` | `bash Tools/package.sh Full` | `IndexTTSMac-Full.dmg` |

脚本会校验应用签名，生成磁盘映像，再挂载并复查其中的应用。Full 构建和 DMG 打包均会保留已有的同名目标，请先移走旧文件。安装映像只供本机构建验证，使用 ad hoc 签名，未经 Apple 公证。请遵守[第三方授权范围](../README.md#许可与致谢)，未经相应授权请勿分发成品。
