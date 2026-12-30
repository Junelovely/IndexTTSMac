# P0 本机性能基线与内存采样

测试工具使用当前签名的开发版和匹配的本地 Release 缓存。只跑工作进程和隔离的重拼工具，不操作窗口、历史、麦克风或播放设备。工具不会下载模型。用已准备好标准非量化模型的 Apple Silicon Mac，在项目根目录使用 Bash 和 Python 3。不要与其他推理或构建并行，确保设备内存充足。下例建一个全新的本地证据目录，输出含自制样本的哈希，不保存文稿、进程日志或路径。

```bash
set -euo pipefail
umask 077
D=$(mktemp -d)
T=$(mktemp -d "$D/private.XXXXXXXX")
trap 'rm -rf -- "$T"' EXIT
A="$PWD/IndexTTSMac.app/Contents/MacOS/IndexTTSMac"
M="$HOME/Library/Application Support/IndexTTSMac/Models/standard"
codesign --verify --deep --strict IndexTTSMac.app
shasum -a 256 "$A"
say -v Tingting -o "$T/ref.aiff" '清晨，阳光洒进窗户。打开一本书，让我们一起听听今天的故事。'
afconvert -f WAVE -d LEI16@44100 -c 1 "$T/ref.aiff" "$T/voice.wav"
clang -O2 -dynamiclib Tests/P0Monitor.c -o "$T/monitor.dylib"
swiftc -O Sources/{Jobs,Script,WaveJoin}.swift Tests/P0Join.swift -o "$T/join"
python3 -B Tests/P0.py "$A" "$M" "$T" short:1:3 standard:1:3 mixed:1:3 batch:1:3 parts:1:3 plain:1:3 independent:1:3 > "$D/original.jsonl"
python3 -B Tests/P0.py "$A" "$M" "$T" emotion:1:3 > "$D/original-emotion.jsonl"
bash Tests/P0Probe.sh "$T"
P="$T/probe/IndexTTSMac.app/Contents/MacOS/IndexTTSMac"
shasum -a 256 "$P"
python3 -B Tests/P0.py "$P" "$M" "$T" short:1:1 standard:1:1 batch:1:1 parts:1:1 emotion:1:1 > "$D/probe.jsonl"
python3 -B Tests/P0Test.py "$D" "$T"
python3 -B Tests/P0Summary.py "$D" > "$D/summary.txt"
codesign --verify --deep --strict IndexTTSMac.app
echo "$D"
```

- 先确认本机 Tingting 可离线使用。只读前 5 秒做计算与摘要，发动机按同一选区写私有 WAV。系统版本和语音资源可能改变样本。复测前比较 reference 及程序摘要。试选标准段的 6–12 秒判据按输出帧数验收。
- 组名后的两个数字是含首尾的配对编号。奇数先关诊断后开，偶数反转。每个样本启动独立子进程，核对完整 11 项校验输出及顺序边界。额外复测例如 `short:4:5` 单独写入新文件 `original-extra.jsonl`。汇总读取所有 original*.jsonl 及 probe.jsonl，拒绝缺组、缺对、重复键、失败、PCM 或参考不一致。若异常中断，保留失败日志并在新目录复查，勿把失败文件改为成功。
- short 是约 1 秒样本，standard 是实测标准段，mixed 是中英数字，batch 是四情绪短句，independent 是四个逐一匹配的独立任务。plain 和 parts 用相同的十行稿，parts 自动附带第 5 段重做，emotion 用同一系统样本同时走两条参考路径。重做复用原请求、选区、文件标识及原始计划，以原种子加 3 倍段数为新种子。重拼工具调用项目 WaveJoin，耗时含工具启动，单列于 joinToolMs。检查每个旧文件未变、仅目标不同、拼接和间隔逐帧正确。
- 时间从启动工作进程前算起，单位毫秒。marks 记录 stdout 接收事件，ready 记录整件生成通知或逐件发布通知，wall 截止 wait4 回收。没有测 UI 调度、播放器或实际听感。cfm 为第 1 步完成，cfm25 为第 25 步完成。ms 和 bytes 来自诊断，tokens 按处理顺序。items 是最终普通成品、分段、目标段或候选的 PCM 摘要与帧数。种子以 seed 为首项，随后逐项加一，重做直接记录实际新种子。重试或意外跳段会触发测试失败。
- trace 每行依次为毫秒、实时 phys_footprint、历史最高 phys_footprint、累计 pageins、当前 RSS、系统压力等级。目标间隔 50 毫秒，实际间隔看时间戳。rssMax 来自 wait4。mlx 每行依次为毫秒、阶段、MLX 活跃、缓存、峰值、实时 footprint、历史峰值、累计 pageins、RSS。内存均为字节。before 和 after 包围原有清缓存调用，未新增求值或同步屏障。工具仅在新目录编译应用副本，复用上次 Release 的 Kit 和 MLX 对象文件，检查原源码和可执行文件 UUID，禁止使用不匹配的缓存。
- 监控器在压力持续 1.5 秒达警告级、到达严重级、进程实际占用达 16 GiB 或单进程超过 110 秒时中止。先终止，再在超时后强杀和回收当前子进程。50 毫秒采样无法捕获所有短尖峰或证明任一对象的存活，受控实机测量也不能替代其他机型验收。

可选的第二个隔离测量包再增加一处加载编码器前的基线及弱引用。仍用同一临时目录，在上面 Bash 会话清理前执行。held 或 gone 只说明当次观测状态，不能证明生产版本相同的生命周期，也不能预测主动释放的净效果。

```bash
mkdir -m 700 "$T/life"
P0_LIFETIME=1 bash Tests/P0Probe.sh "$T/life"
L="$T/life/probe/IndexTTSMac.app/Contents/MacOS/IndexTTSMac"
python3 -B Tests/P0.py "$L" "$M" "$T" parts:1:1 emotion:1:1 > "$D/lifetime.jsonl"
python3 -B Tests/P0Lifetime.py "$D"
```
