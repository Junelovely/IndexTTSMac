# IndexTTS 2.0 for Mac 的配置、原生支持与资源占用

选机器时先看统一内存，再看磁盘。**短句配音建议从 24 GB 统一内存起步**。如果还会同时开剪辑软件，或经常生成长稿，建议预留更多空间，可考虑 32 GB 及以上。这些是按一次短句实测留出系统和其他应用余量的建议。暂未验证 8、16、24 或 32 GB 机型的运行下限。

## 工作台 2.2 的配音实测

测试机为 M4 Pro、48 GB 统一内存。使用同一段由系统 Tingting 朗读的 5 秒参考，FP32、25 步扩散，关闭性能诊断。阶段对照在 2.2 发布前的同一推理实现上完成。后续界面修正与 Full 打包单独核对了音频，未重复整组计时。

| 场景 | 结果 | 适用范围 |
| --- | --- | --- |
| 四条不同台词 | 四次独立生成平均共 15.82 秒，单批平均 10.02 秒 | 三轮交错测试，逐轮平均节省 36.61%，每条种子、帧数和 PCM 一致 |
| 提前释放参考编码器 | 十对测试的工作进程物理内存峰值下降 1.30–1.76 GB | 比较同一实现提前释放与原先保留编码器，按进程历史物理占用峰值采样，非全系统内存 |
| 普通十短段 | 一次界面回归中约 4.49 秒首段就绪，约 23.84 秒全稿与历史准备好 | 使用静音播放器，未测扬声器出声延迟。接续试听可能需要等待 |

单批只校验和载入一次模型，逐条合成后退出。工作台不跨任务常驻权重。不同的句长、参考和系统负载会影响结果。参见[基线采样方法](PERFORMANCE-P0.md)和[批量对照脚本](../Tests/P1Benchmark.py)。下文所列 Lite 2.1 历史数据使用不同稿件，不宜直接比较。

## 哪些环节原生运行？

| 环节 | 实现和边界 |
| --- | --- |
| 工作台 | SwiftUI、AppKit 和 AVFoundation 处理界面、录音、播放与导出。无需浏览器、本地网页服务或 Electron。 |
| 语音合成 | 主程序和合成子进程使用同一个 arm64 可执行文件，直接在 Apple Silicon 上运行，无需 Rosetta 2。Swift 通过 MLX Swift 调用 MLX 原生计算库。 |
| GPU 与 CPU | 应用检查 Metal 设备与着色器资源。MLX 在 GPU 可用时默认选择 GPU，CPU 也承担文件校验、分词和任务调度等工作。统一内存允许 CPU 和 GPU 共享数据，仍有中间张量和缓存开销。 |
| 神经网络引擎 | 当前合成路径没有专门接入 Core ML 或 Apple Neural Engine。没有持续 GPU 利用率、带宽或功耗测量，无法判断是否跑满芯片。 |
| 安装与模型整理 | 本机构建用到 Xcode、Metal Toolchain 和 Python。运行合成无需启动 Python 或 PyTorch。首次整理部分权重会选取、重排并校验张量，不涉及 CPU 指令转译。 |

可查阅 [MLX 的统一内存说明](https://github.com/ml-explore/mlx#readme)、[MLX 默认设备选择](https://github.com/ml-explore/mlx/blob/ce45c52505c8158ea48d2a54e8caae05efd86bfe/mlx/device.cpp#L11-L13)和[应用推理代码](../Sources/Engine.swift)。

## 为什么磁盘占用较小？

| 内容 | 大小 | 包含什么 |
| --- | ---: | --- |
| 图形安装器 DMG | 1.14 MB | 负责下载、校验和本机编译，未附带引擎、模型或工作台 |
| Lite 应用 | 约 19 MB | 工作台、编译后的引擎与 Metal 资源 |
| 模型目录 | 6.09 GB | 11 个文件，共 6,090,223,058 字节 |
| Full 应用 | 约 6.11 GB | 工作台和同一套模型，可整包移动 |

Lite 和 Full 完整可用时体积接近。Lite 便于替换应用并复用模型。Full 构建后仍会保留原模型目录，计算磁盘空间时要把两处都算上。表中没有计算 Xcode、构建缓存、录音和生成历史。

与把 Python、PyTorch、Gradio 和 Electron 一起打包的桌面方案相比，这里省去了随包分发的解释器、框架和网页运行环境。模型按[文件清单](../Resources/ModelPlan.json)准备，只取推理需要的权重和配置，省去训练优化器状态等数据。主模型采用非量化 FP32，扩散固定 25 步。节省磁盘空间不能直接换算成节省的运行内存，部分训练数据原本就可能不会加载。

功能也影响占用。当前支持随音色、独立情绪参考和手动八维控制，不额外常驻用于从文字推断情绪的语言模型。功能不同的整合包需要先对齐选项再比较。

## 运行时如何控制内存？

1. [工作台](../Sources/Worker.swift)为合成启动独立进程。任务完成后进程退出，释放模型和推理工作区。工作台仍可保留波形和成品。下一次生成要重新校验、加载模型，短句也会有等待时间。
2. [分段逻辑](../Sources/Jobs.swift)逐段生成并拼接，避免多段同时推理。已经生成的音频仍会占用内存，超长稿件的峰值可能继续增长。
3. [合成引擎](../Sources/Engine.swift)将 MLX 可复用的空闲缓存限制为 768 MiB，每段生成结束时清理缓存。活跃张量、模型权重和进程总内存均可超过这个数值。

## 一次短句实测

在 Apple M4 Pro、48 GB 统一内存、macOS 27.3.1 上，使用 Lite 2.1，禁止合成进程对外联网。参考音频由 macOS 的 Tingting 系统语音朗读下文生成。

> 清晨的第一班渡轮，轻轻靠上码头。趁风还小，一起去海边走走吧。

合成文本为「你好，欢迎收听。」。使用随音色、随机种子 478、单段 14 个文本词元、FP32 和 25 步扩散。输出 48,640 帧、22,050 Hz 单声道 WAV，约 2.21 秒。包含校验、加载与写盘，整次任务耗时 14.00 秒。

| 同一次任务的指标 | 峰值 | 统计范围 |
| --- | ---: | --- |
| 系统记录的进程内存占用 | **15.87 GB** | `/usr/bin/time -l` 的 `peak memory footprint`，15,870,993,936 字节 |
| 最大驻留集 | 10.08 GB | 同一命令的 `maximum resident set size`，10,078,027,776 字节 |
| MLX 活跃缓冲区 | 8.71 GB | 引擎日志里的 `MLX.Memory.peakMemory`，只统计 MLX 活跃分配 |

三种统计有重叠，峰值出现时间也可能不同，**不能相加或相减**。表中使用十进制 GB，范围为合成任务，不含工作台、操作系统和其他应用。没有同机、同稿、同参考音频、同精度的其他项目对照数据，无法给出节省百分比、速度排名或音质等同结论。

判断一台 Mac 是否够用，请同时查看「活动监视器 → 内存」中的内存压力和交换空间。可参考 [MLX Swift 的内存统计定义](https://github.com/ml-explore/mlx-swift/blob/0.31.6/Source/MLX/Memory.swift#L199-L214)及 [Apple 的活动监视器指南](https://support.apple.com/zh-cn/guide/activity-monitor/actmntr1004/mac)。

## 如何在自己的 Mac 上复核

以下示例使用图形安装器的默认 Lite 路径，需已准备好模型和 Tingting 系统语音。自定义安装请调整路径。第一组命令仅检查程序架构、最低系统版本和链接库。

```sh
exe="$HOME/Applications/IndexTTSMac Lite.app/Contents/MacOS/IndexTTSMac"
lipo -archs "$exe"
xcrun vtool -show-build "$exe"
otool -L "$exe"
```

第二组命令在同一个终端执行一次真实合成。若要复核离线使用，可在模型准备好后自行断网。音频与任务文件存放在新建的临时目录中。

```sh
(
  set -e
  work="$(mktemp -d)"
  echo "$work"
  say -v Tingting -o "$work/ref.aiff" '清晨的第一班渡轮，轻轻靠上码头。趁风还小，一起去海边走走吧。'
  /usr/bin/python3 -I -B - "$work" <<'PY'
import json, sys
from pathlib import Path
d = Path(sys.argv[1]).resolve()
model = Path.home() / "Library/Application Support/IndexTTSMac/Models/standard"
job = dict(model=model.as_uri(), voice=(d/"ref.aiff").as_uri(),
           output=(d/"voice.wav").as_uri(), script="你好，欢迎收听。",
           strength=1, gap=220, seed=478)
(d/"job.json").write_text(json.dumps(job))
PY
  /usr/bin/time -l "$exe" --job "$work/job.json"
  afinfo "$work/voice.wav"
)
```

记录系统版本、芯片、内存、生成时长和三项峰值。系统语音版本、参考录音、缓存、稿件长度、并发应用及采样结果都可能改变数字。
