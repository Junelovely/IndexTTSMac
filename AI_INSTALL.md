# 让 AI 安装 IndexTTS 2.0 for Mac

把下面这段话发给能在目标 Mac 上读写文件、运行终端命令的 AI 助手。只能聊天的助手可以讲解步骤，无法代为安装。也可以选择[图形安装器](Installer/README.md)。

```text
请在这台 Mac 上安装 IndexTTS 2.0 for Mac，按 https://github.com/Junelovely/IndexTTSMac/blob/main/AI_INSTALL.md 执行。先检查环境，优先复用已有的应用和模型，新装选 Lite。需要我确认的引擎来源、使用权限和模型下载一次问清。完成后校验并打开，告诉我安装位置和校验结果。
```

## 给安装助手的执行步骤

目标是得到通过校验、可供用户打开的应用。沿用用户已做的选择。无需麦克风、用户录音、管理员权限或修改系统安全设置。遇到同名文件、校验失败或路径冲突时保留原件。

### 1. 确认当前环境

```sh
uname -m
sw_vers -productVersion
/usr/sbin/sysctl -n hw.memsize
/usr/bin/xcode-select -p
/usr/bin/xcodebuild -version
/usr/bin/xcrun metal --version
/usr/bin/python3 --version
```

需要 Apple Silicon、arm64 终端和 macOS 14 或以上。若在 Apple Silicon 上看到 x86_64，请切换到原生终端。短句建议 24 GB 起，详见[配置与实测](Docs/PERFORMANCE.md)。已有可用应用可直接使用。新建应用需完整 Xcode、Metal Toolchain、Git 和 Python 3.9+。缺少工具时请用户在 Xcode 完成首次设置、许可确认及组件安装。不要代为接受协议。

本指南为工作台 2.3 的安装流程。已有可用的旧版时，安装助手会校验和复用它。若用户明确要升级，请先保留原应用和未导出的成品，选择新的空目录安装并校验后再切换。

### 2. 在独立目录检查安装状态

```sh
work="$(mktemp -d)" &&
  /usr/bin/git clone -q --depth 1 --branch ai-install-v1.2.0 https://github.com/Junelovely/IndexTTSMac.git "$work/IndexTTSMac" &&
  cd "$work/IndexTTSMac" &&
  /usr/bin/python3 -I -B Installer/assist.py check
```

保留本次仓库路径，后续命令都在仓库根目录运行。若已在此版本的可信仓库内，可直接执行最后一行。脚本的最后一行是 JSON，前面可能有进度输出。

- 查看 `requirements_missing`、`memory_GiB`、`free_GB`、`installed`、`other_apps` 和 `files_missing`。文件齐全后仍需校验。Lite 构建需 5 GB，下载模型另留 8 GB。Full 在已有模型之外需 12 GB 构建空间。跨卷时分别核对剩余空间。
- 默认检查 `~/Applications/IndexTTSMac Lite.app`。如发现 Full 或「一体版」，加 `--edition Full` 检查。安装在系统应用目录则加 `--destination /Applications`。每次调用都要带上相同的版本和路径参数。对于手动构建的 `IndexTTSMac.app`，直接在可信应用里检查模型，避免重复安装。
- 已有来源可信的应用，先运行下面的验证命令。若通过，跳至第 4 步。签名校验能检查包完整性，无法证明本地签名应用的发布者身份。

```sh
/usr/bin/python3 -I -B Installer/assist.py verify --open
```

### 3. 仅补齐缺少的部分

仅询问尚未确认的事项，一次问清。用户可直接提供本地路径。

1. **需要编译应用时**，确认用户有权获取、编译和本机使用[固定版本的 Swift 引擎](https://github.com/chenlu-hung/indextts2-mlx/tree/a1cd1cd7c52e0930e7cf5c55f4fe910167e2c51e)。该版本未见独立许可证。询问使用本地授权源码包还是从上游下载。仅在用户确认权限后传入 `--authorized`，该选项本身不授予权利。
2. **需要模型时**，给出[模型许可](Notices/IndexTTS-ZH.txt)，询问复用现有目录还是允许从 Hugging Face 下载约 6.09 GB 模型。仅在获准下载时传入 `--download-model`。

以下命令按情况选一条。新装默认 Lite，应用和编译依赖从 GitHub 获取，使用[图形安装器相同的固定源码与哈希](Installer/install.py)。

**用户已确认引擎权限并同意联网获取引擎和模型**

```sh
/usr/bin/python3 -I -B Installer/assist.py install --authorized --upstream --download-model --open
```

**用户提供了授权的引擎源码包和现成模型**（先替换两个路径）

```sh
/usr/bin/python3 -I -B Installer/assist.py install --authorized --engine "/实际路径/引擎.tar.gz" --model "/实际路径/模型目录" --open
```

源码包须为上方固定提交对应的 GitHub codeload tar.gz。如果用户选择 Full，加 `--edition Full`，脚本会在本机打包模型，保留原目录。Full 完成后可独立离线运行。

**已有 Lite，仅需补齐模型且已获下载同意**

```sh
/usr/bin/python3 -I -B Installer/assist.py install --download-model --open
```

下载中断可重复执行同一命令。完整文件会先核对 SHA-256，下载器会尝试从已保存的位置继续。与清单冲突的文件应保留，改用空目录或请用户指定正确位置。默认模型目录为 `~/Library/Application Support/IndexTTSMac/Models/standard`。

### 4. 验收与反馈

| 最后一行的 status | 退出码 | 下一步 |
| --- | ---: | --- |
| CHECK | 0 | 仅完成检查，按上述步骤继续。 |
| VERIFIED | 0 | 应用标识、签名、Metal 设备与资源、模型配置及 11 个文件通过校验。 |
| MODEL_REQUIRED | 2 | 应用存在但模型缺失，尚未打开。Lite 可按上一步补齐或在应用中导入。Full 请检查内置模型和应用来源。 |
| ERROR | 1 | 报告具体错误与失败阶段。编译日志在 `~/Library/Logs/IndexTTSMacInstaller/`。 |

向用户报告版本、应用位置、模型位置和检查结果。`requested_open` 表示已向 macOS 发出打开请求。确认工作台实际出现后再报告启动成功。若 `custom_lite_directory` 为真或应用曾使用其他目录，请在 Lite 中点「导入已有模型」选择本次验证的目录。工作台 2.3 启动预检通过后会显示「生成时完整校验」。如需立即验证，请在模型菜单点「重新校验」。

验收使用空任务，不生成音频。用户要求试听时，再使用获授权的参考声音按[使用指南](Docs/USAGE.md)生成短句。不要将源码、引擎、模型或用户音频另行上传。

### 5. 用户要求接入本地 MCP 时

先用 `plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist"` 确认工作台为 2.3 或更高版本，`APP` 取上一步返回的实际应用路径。2.2 及更早版本即使通过模型校验也需要升级。按[本机 MCP 指南](Docs/LOCAL-MCP.md)在用户指定的客户端配置 `indextts` 服务，保留其他服务设置。不要自动授权整个音色库。

让客户端调用 `health` 和 `list_voices`，核对开关、预检和音色授权。用户要求实测且有已获授权的音色时，合成一句短稿。异步任务须在同一连接中用 `get_job` 查询至结束，核对 WAV 后返回本地路径。区分配置已写入、客户端已连接和真实合成通过三种结果。
