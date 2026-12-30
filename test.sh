#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
C="$HOME/Library/Caches/IndexTTSMacSource"
KIT="$C/project/Sources/IndexTTS2Kit"
MODEL="$HOME/Library/Application Support/IndexTTSMac/Models/standard"
mkdir -p "$C"
swiftc Sources/{Script,Jobs}.swift Tests/Unit.swift -o "$C/unit"
"$C/unit"
if [[ -f "$MODEL/tokenizer.model" ]]; then
    swiftc "$KIT"/{Tokenizer,TextTokenizer,Normalize}.swift Sources/{Plan,Script,Jobs}.swift Tests/TokenTest.swift -o "$C/tokenizer"
    "$C/tokenizer" "$MODEL/tokenizer.model"
else
    echo "SKIP · 模型未准备，跳过真实分词测试"
fi
codesign --verify --deep --strict IndexTTSMac.app
plutil -lint IndexTTSMac.app/Contents/Info.plist
plutil -extract NSMicrophoneUsageDescription raw IndexTTSMac.app/Contents/Info.plist
python3 -B Tests/Preparation.py
python3 -B Tests/Energy.py
swiftc Sources/{Script,Jobs,Studio,Series,WaveJoin,Worker,Audio,Vault,Recorder,Actions}.swift Tests/Lifecycle.swift Tests/Storage.swift Tests/Revision.swift -o "$C/lifecycle"
REAL_EXAMPLES="${INDEXTTS_TEST_EXAMPLES:-}"
FIXTURES=$(mktemp -d)
trap 'rm -rf -- "$FIXTURES"' EXIT
export INDEXTTS_TEST_EXAMPLES="$FIXTURES"
python3 -B Tests/fixtures.py "$INDEXTTS_TEST_EXAMPLES"
"$C/lifecycle"
if [[ $# -gt 0 ]]; then
    if [[ -z "$REAL_EXAMPLES" || ! -f "$REAL_EXAMPLES/voice_01.wav" ]]; then
        echo '请通过 INDEXTTS_TEST_EXAMPLES 指定含已授权 voice_01.wav 的示例目录。' >&2
        exit 1
    fi
    export INDEXTTS_TEST_EXAMPLES="$REAL_EXAMPLES"
fi
if [[ "${1:-}" == "integration" ]]; then
    "$C/lifecycle" "$PWD/IndexTTSMac.app/Contents/MacOS/IndexTTSMac"
    shift
fi
if [[ $# != 0 ]]; then python3 Tests/smoke.py "$@"; fi
swiftc Sources/{Script,Jobs,ModelAssets,ModelTransfer}.swift Tests/Download.swift -o "$C/download-test"
python3 -B Tests/Download.py "$C/download-test"
