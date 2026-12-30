#!/bin/bash
# Build an isolated instrumented copy with the existing signed build's Release dependencies.
set -euo pipefail
cd "$(dirname "$0")/.."
C="$HOME/Library/Caches/IndexTTSMacSource"
P="$C/Derived/Build/Products/Release"
T="${1:?use a fresh private working directory}"
test -d "$T"
codesign --verify --deep --strict IndexTTSMac.app
diff -rq Sources "$C/project/Sources/IndexTTSMac"
cmp IndexTTSMac.app/Contents/MacOS/IndexTTSMac "$P/IndexTTSMac" >/dev/null || {
    # Xcode's executable is re-signed during packaging. Check linked image UUID.
    uuid() { dwarfdump --uuid "$1" | awk 'NR==1 {print $2}'; }
    id=$(uuid "$P/IndexTTSMac")
    test -n "$id" && test "$id" = "$(uuid IndexTTSMac.app/Contents/MacOS/IndexTTSMac)"
}
mkdir -m700 "$T/probe"
S="$T/probe"
cp Sources/*.swift "$S/"
python3 -B - "$S/Engine.swift" <<'PY'
from pathlib import Path
import sys, os
p = Path(sys.argv[1])
s = p.read_text()
def patch(old,new):
    global s
    if s.count(old)!=1:
        raise SystemExit('engine layout changed')
    s = s.replace(old,new)
for stage in ['load','speaker','emotion','condition']:
    anchor = f'meter.lap("{stage}")'
    patch(anchor,anchor+f'; snapshot("{stage}")')
patch('defer { MLX.Memory.clearCache() }',
      'snapshot("generate"); defer { snapshot("before"); MLX.Memory.clearCache(); snapshot("after") }')
patch('try publish(audio,to:dest)','try publish(audio,to:dest); snapshot("publish")')
patch('meter.restart()\n        let model', 'snapshot("verified"); meter.restart()\n        let model')
s += r'''
private func snapshot(_ tag:String) {
    var r = rusage_info_v4()
    let rc = withUnsafeMutablePointer(to:&r) {
        $0.withMemoryRebound(to:rusage_info_t?.self,capacity:1) {
            proc_pid_rusage(getpid(),RUSAGE_INFO_V4,$0)
        }
    }
    precondition(rc == 0)
    let m = MLX.Memory.snapshot()
    Engine.status("MEM \(tag) \(m.activeMemory) \(m.cacheMemory) \(m.peakMemory) \(r.ri_phys_footprint) \(r.ri_lifetime_max_phys_footprint) \(r.ri_pageins) \(r.ri_resident_size)")
}
'''
if os.getenv('P0_LIFETIME')=='1':
    patch('var encoder: ReferenceEncoder? = try ReferenceEncoder(dir: job.model, verbose: false)',
          'snapshot("base"); var encoder: ReferenceEncoder? = try ReferenceEncoder(dir: job.model, verbose: false); observedEncoder = encoder')
    patch('private func snapshot(_ tag:String) {', """
private weak var observedEncoder: ReferenceEncoder?
private func snapshot(_ stage:String) {
    let tag = ["generate","before","after","publish"].contains(stage)
        ? (observedEncoder == nil ? "gone" : "held") + stage : stage
""")
p.write_text(s)
PY
APP="$S/IndexTTSMac.app"
swiftc -swift-version 5 -O -whole-module-optimization -module-name IndexTTSMac \
    -target arm64-apple-macos14.0 -I "$P" -I "$C/mlx-swift/Source/Cmlx/include" \
    -I "$C/swift-numerics/Sources/_NumericsShims/include" "$S"/*.swift \
    "$P"/{MLX,Cmlx,Numerics,_NumericsShims,RealModule,ComplexModule,MLXNN,MLXFFT,MLXFast,MLXRandom,MLXLinalg,IndexTTS2Kit}.o \
    -framework Accelerate -framework Metal -lc++ -o "$S/IndexTTSMac"
ditto IndexTTSMac.app "$APP"
mv "$S/IndexTTSMac" "$APP/Contents/MacOS/IndexTTSMac"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"
codesign --verify --deep --strict IndexTTSMac.app
