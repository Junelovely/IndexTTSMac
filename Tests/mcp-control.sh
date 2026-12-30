#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swiftc Sources/{Script,Jobs,Studio,Series,WaveJoin,Worker,Audio,Vault,Recorder,Actions,MCPStore}.swift Tests/MCPControl.swift -o "${1:?temporary test executable path}"
