#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT
swiftc Sources/{Script,Jobs,Studio,Series,WaveJoin,Worker,Audio,Vault,Recorder,Actions,ModelSetup,ModelTransfer,ModelAudit,ModelAssets}.swift Tests/Setup.swift Sources/Style.swift -o "$TMP/test"
"$TMP/test" "$PWD/IndexTTSMac.app" "${1:-$HOME/Library/Application Support/IndexTTSMac/Models/standard}" "${@:2}"
