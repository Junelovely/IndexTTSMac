#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
swiftc Sources/{Script,Jobs,Studio,Series,WaveJoin,Worker,Audio,Vault,Recorder,Actions}.swift Tests/SeriesFlow.swift -o "$T/test"
"$T/test" "$T" "$@"
