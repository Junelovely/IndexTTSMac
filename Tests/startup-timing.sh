#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=${1:-.}
model=${2:-"$HOME/Library/Application Support/IndexTTSMac/Models/standard"}
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
sources=("$root"/Sources/{Script,Jobs,Studio,Series,WaveJoin,Worker,Audio,Vault,Recorder,Actions,ModelSetup,ModelTransfer,ModelAssets,Style}.swift)
if [[ -f "$root/Sources/ModelAudit.swift" ]]; then sources+=("$root/Sources/ModelAudit.swift"); fi
swiftc -O "${sources[@]}" Tests/StartupTiming.swift -o "$T/start"
python3 -B - "$T/start" "$root/IndexTTSMac.app" "$model" <<'PY'
import subprocess,sys,time
for i in range(3):
    t=time.monotonic()
    p=subprocess.Popen(sys.argv[1:],stdout=subprocess.PIPE,text=True)
    line=p.stdout.readline().strip()
    dt=time.monotonic()-t
    rest=p.stdout.read().strip()
    assert p.wait()==0 and line
    print("run",i+1,"process_to_marker_ms",round(dt*1000,2),line,rest,flush=True)
PY
