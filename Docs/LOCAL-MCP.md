# 本机 MCP v1 使用说明

工作台 2.3 的 Lite 和 Full 都内置 MCP v1。需要 Apple Silicon、macOS 14 或更高版本、完整模型和可用的 Metal 环境。运行时使用 Swift、MLX 和 macOS 框架，无需单独启动 Python、Node、网页服务或登录项。2.2 及更早版本需要先升级。

## 三步接入

1. 先双击打开开发包。Lite 准备好标准 FP32 模型并通过完整校验，一体版默认使用包内模型。Lite 使用本应用上次成功保存的模型位置，找不到选择记录时使用标准位置。一体版在窗口临时切换到外部模型不会改变无窗口进程的模型。
2. 点工作台顶部 **MCP**。在「音色授权」里选择允许克隆的库内音色，或点「添加临时参考」一次选择 1–16 个文件。逐个核对起点和终点，单位为秒，选段长度 1–15 秒，也可直接使用工作台当前参考选区。点「确认授权」后临时副本保留 2 小时。最多共 64 个已授权音色。核对「输出位置」，打开开关，点「自检」查看模型轻检、可写性与有效音色数。自检不会合成，真正合成前每次仍读取并核对全部 11 个文件。
3. 点「复制配置」，粘贴到支持 stdio 的可信 MCP 客户端。只合并 `indextts` 条目，保留其他服务。客户端若分栏填写，把 `command` 作为可执行文件路径，唯一参数填 `--mcp`。不要用 `open`、GUI 的包目录或 shell 拼接。移动应用后重新复制并重启客户端。可退出工作台，客户端会按需新建无窗口进程。

示意配置中的路径需替换为实际绝对路径，路径有空格时也无需另加转义引号。应用只写剪贴板，不会修改任何客户端文件。

```json
{
  "mcpServers": {
    "indextts": {
      "command": "/Applications/IndexTTSMac.app/Contents/MacOS/IndexTTSMac",
      "args": ["--mcp"]
    }
  }
}
```

先让客户端调用 `health`，确认 `enabled` 和 `preflight` 均为 true。再用 `list_voices` 取得音色 ID。示例提示词为「用已授权的‘旁白’音色和 warm 情绪合成‘早上好，欢迎回来。’，返回 WAV 路径。如果正在处理，保持连接并查询到完成。」

## 接入 Codex

如果终端里有 `codex` 命令，可以用它注册服务。将第一行改为实际安装路径，保留引号。安装器生成的应用名通常为 `IndexTTSMac Lite.app` 或 `IndexTTSMac Full.app`。已配置同名服务时，先用 `codex mcp get indextts` 核对路径。

```sh
APP="$HOME/Applications/IndexTTSMac Full.app"
test -x "$APP/Contents/MacOS/IndexTTSMac" &&
  codex mcp add indextts -- "$APP/Contents/MacOS/IndexTTSMac" --mcp &&
  codex mcp get indextts
```

在使用这份配置的客户端中开启新会话，让助手调用 `health` 和 `list_voices`。如果找不到服务，先核对客户端使用的 `CODEX_HOME` 和应用路径，再重载客户端。如果音色列表为空，在工作台重新授权音色。可用 `codex mcp remove indextts` 移除该配置。要阻止本机其他客户端调用，请同时在工作台关闭开关。

在 Apple Silicon 上，使用 Codex App Server 启动一体版 2.3，实测通过下表全部六项工具。测试使用系统合成的临时参考，核对了单篇、两条批量配音的 WAV 和清单，以及异步查询、取消和引擎释放。其他客户端的连接保持方式和超时可能不同。

## 六个工具

采用 [MCP 2025-06-18 初始化](https://modelcontextprotocol.io/specification/2025-06-18/basic/lifecycle) 和 [标准输入输出传输](https://modelcontextprotocol.io/specification/2025-06-18/basic/transports)。客户端发送 initialize，协商版本后通知 notifications/initialized，再发 tools/list 或 tools/call。支持 ping 和 notifications/cancelled。每行一个 UTF-8 JSON-RPC 2.0 对象，无批量 RPC 数组。请求和响应上限 128 KiB，写队列最多 32 帧。请持续读取输出，积压过多会关闭连接。请求 ID 使用至多 128 字节的字符串或安全整数，不复用进行中的 ID。工具结果可从 structuredContent 或 content 中的等价 JSON 文本读取。

| 工具 | arguments | 返回或作用 |
| --- | --- | --- |
| health | 空对象 | 开关、模型轻检、忙碌、版本、能力。不列出声音或目录 |
| list_voices | 空对象 | 只列有效授权的 voice_id、名称及适用时的 expires_at |
| synthesize | voice_id、text | 单篇合并成一个 WAV。最多 12000 字，按工作台相同的规范化及分词处理 |
| batch_synthesize | voice_id、lines | 同音色、同情绪、同参数的 2–16 条独立台词，逐条交付，不拼接 |
| get_job | job_id | 本连接当前进度、已完成数、每条结果、错误和文件位置 |
| cancel_job | job_id | 取消本连接的排队或在途任务。若返回 cancelling，稍后查询直到结束 |

以下为工具参数示例。用列表返回的真实 ID 替换占位符。

```json
{"voice_id":"VOICE_ID","text":"早上好。\n请进。","mood":"warm","strength":0.75,"gap_ms":220,"seed":"478","wait_seconds":30}
```

```json
{"voice_id":"VOICE_ID","lines":["早上好。","请进。","今天晴。"],"levels":[0.3,0,0,0,0,0,0,0.35],"wait_seconds":0}
```

- mood 选 natural 随音色、warm 亲切、calm 沉静、bright 活力。省略时随音色。也可用 levels 指定喜悦、愤怒、悲伤、恐惧、厌恶、低落、惊讶、平静八个 0–1 数值。mood 和 levels 互斥。strength 默认 1，范围 0–1，调节预设或手动情绪融合，随音色无附加情绪。
- seed 为无符号十进制**字符串**，最多 20 位，范围 0–18446744073709551615。省略自动抽取。批量每条递增，溢出回绕，重试可按工作台规则换种。单篇返回起始种子。gap_ms 仅单篇可传，0–1000 的整数，默认 220。批量每条限单行 120 字，归一化后必须在 120 词元的单个分段内。格式不合法整单拒绝，运行时单条超限记为 TOKEN_LIMIT，其余条目继续。
- wait_seconds 是 0–120 的整数，默认 30。0 立即返回 job_id。等待包含排队，超过响应等待后仍会继续处理。未拿到引擎的任务自提交起等待最多 60 秒，进入校验后不受此时限限制。建议每 0.5–2 秒查询一次。每连接按序处理 1 单，另可排 2 单，所有连接合计 4 单。不同连接间不保证严格先来先服务。每次合成启动独立子进程，共享同一账户的推理互斥锁，结束释放模型。旧发行版不识别这把锁，使用时避免同时合成。
- job_id 只在原连接有效，保留最近约 32 单状态。不能把 ID 交给另一个客户端。短连接请调大等待时间并同步取件，异步调用需保持连接。取消一个尚未响应的合成 RPC 会停止关联任务，取消查询不影响合成。已拿到 job_id 后使用 cancel_job，或在「MCP → 任务」请求所有者中止。EOF、宿主退出、撤销、到期、停用或切换输出会中止关联任务。工作进程 15 分钟无进度会被回收。

**取消的返回值**　`cancel_job` 表示这次取消命令是否受理。排队中可直接变为 `cancelled`，运行中一般先变为 `cancelling`。两者受理时均返回 `isError: false`、`cancel_accepted: true`，`error: JOB_CANCELLED` 描述合成终止原因。稍后用 `get_job` 查询，合成已取消或失败时为 `isError: true`。在取消处理中再次请求会收到 `cancel_error: CANCEL_PENDING`，已结束任务则为 `cancel_error: JOB_FINISHED`，这两种情况均返回 `cancel_accepted: false`、`isError: true`，保留已有任务状态、原有错误和已交付文件。未知或跨连接 ID 返回 `JOB_NOT_FOUND`。发布前发现撤销、到期、停用或输出切换，任务显示 `cancelled` 和 `AUTH_REVOKED`，工作台中止为 `JOB_CANCELLED`，写盘失败为 `OUTPUT_ERROR`。

进度包括 queued、verifying、generating、cancelling。终态为 completed、partial、failed、cancelled。检查 items 中从 1 开始的 index、status、seed、duration（秒）、path、整个 WAV 的 sha256 或 error。部分成功仍可取件。成功交付为 22050 Hz、16 位单声道 WAV。任务目录按 UUID 隔离，文件按 01.wav 等命名。manifest.json 使用相对文件名，记录最近一次原子发布的状态。非正常强杀后它可能仍显示生成中，已经完整发布的 WAV 保留。崩溃后不恢复队列。

## 授权与清理

服务不访问网络、不监听端口，不自动扫描素材。客户端无法传入模型、输入或输出路径、任意内部作业或推理开关。服务只向已启用的本机客户端开放授权音色。**同一 macOS 账户下所有能启动本程序的客户端共享授权**，Lite 和一体版共享开关，不能按客户端分别信任。同账户的其他进程本来就可能读取本地文件，这不是操作系统安全沙箱。请仅授权已获许可的声音。授权库内名称对客户端可见，不要在名称中放入隐私。客户端自身可能将台词、工具结果或文件交给其他模型或网络，请另行核对宿主设置。

- 撤销临时 ID 会删除对应私有副本，撤销库内授权保留库内原件。删除或替换库内音频会使授权失效。停用不清空授权。到期即拒绝，运行时周期清理，没有进程时延至下次打开。没有后台常驻清理服务。
- 默认 `~/Library/Application Support/IndexTTSMac/MCPOutputs`。按任务约 500 MB、7 天轮换，可能在写入期间短暂超额。只轮换有托管记录且身份未变的文件，不动手工加入的文件。重要作品请另存。授权项目文件夹后，后续任务写到新建的独立子目录，项目输出永不自动清理。更换位置不迁移成品。客户端会收到成品所在的绝对路径。
- 服务不写工作台历史，不在进度、状态或清单中保存稿件或参考原路径。授权配置、短期音频、运行锁、轮换记录和暂存作业位于同级 mcp-runtime 私有目录。工作进程读完请求即移除请求文件，异常终止的暂存由后续运行回收。磁盘删除不等于介质安全擦除。
- 临时音色在写入音频前先登记私有文件身份。导入、撤销或到期清理若意外中断，下次维护按收据核对并清理未获授权的副本和隐藏暂存。导入中的文件与有效授权受保护。配置损坏时暂停回收，待恢复后重试。旧版有效授权可继续使用。对于没有收据、也没有授权记录的旧残留，应用无法判定来源，会原样保留。
- JSON-RPC 返回 -32700 解析错误、-32600 非法请求、-32601 未知方法、-32602 协议参数错误、-32002 未完成初始化。工具语义错误通过 isError 和结构化 error 返回。DISABLED 请启用服务，VOICE_UNAUTHORIZED 请重新授权并刷新 ID，INVALID_ARGUMENT 请核对参数，ENGINE_BUSY 请稍后重试，MODEL_INVALID 请在工作台重新完整校验，AUTH_REVOKED 或 JOB_CANCELLED 请检查授权或任务操作，JOB_NOT_FOUND 请检查连接。OUTPUT 或 STORAGE 类错误请检查文件夹、可用空间与权限。遇到异常退出请先核对输出目录，重试会创建新任务。

## 开发验收

从源码根目录执行。应用运行不依赖 SDK。以下集成测试单独需要官方 Python MCP SDK、已安装的 Tingting 系统语音以及标准位置的完整模型。测试动态创建隔离 HOME 和合成参考，约两分钟。额外的 --timeout 会真正等待 60 秒。不要指向真实宿主配置。

```bash
./build.sh
T=$(mktemp -d)
uv venv "$T/venv"
uv pip install --python "$T/venv/bin/python" mcp==1.30.0
bash Tests/mcp-safety.sh
python3 -Bu Tests/MCPRevision.py
bash Tests/mcp-control.sh "$T/control"
"$T/venv/bin/python" -Bu Tests/MCPTests.py "$T/control" --timeout
```
