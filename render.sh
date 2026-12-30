#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
C="$HOME/Library/Caches/IndexTTSMacSource"
KIT="$C/project/Sources/IndexTTS2Kit"
FIXTURES=$(mktemp -d)
trap 'rm -rf -- "$FIXTURES"' EXIT
export INDEXTTS_TEST_EXAMPLES="$FIXTURES"
python3 -B Tests/fixtures.py "$INDEXTTS_TEST_EXAMPLES"
swiftc Sources/{Audio,Script,Jobs,Studio,Series,WaveJoin,Recorder,Actions,Worker,Vault,Library,Settings,Window,SeriesPanel,Plan,WavePanel,ModelAudit,ModelAssets,ModelTransfer,ModelSetup,MCPPanel,MCPStore,Style}.swift "$KIT"/{Tokenizer,Normalize,TextTokenizer}.swift Tests/Render.swift -o "$C/render"
"$C/render" "${1:-$C/StudioScreens}"
