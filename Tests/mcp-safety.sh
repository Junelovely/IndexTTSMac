#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
T=$(cd "$T" && pwd -P)
touch "$T/.mcp-test"
swiftc Sources/{Script,Jobs,WaveJoin,Worker,Audio,Vault,MCPStore}.swift Tests/MCPSafety.swift -o "$T/safety"
INDEXTTS_ISOLATED_HOME="$T" CFFIXED_USER_HOME="$T" "$T/safety"
