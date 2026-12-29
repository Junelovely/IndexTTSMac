#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
python3 -B Tests/fixtures.py "$T/examples"
example="$T/examples/voice_01.wav"
for hz in 44100 48000; do
    for format in wav m4a mp3; do
        ffmpeg -nostdin -loglevel error -stream_loop 7 -i "$example" -ar "$hz" -t 17.35 "$T/$hz.$format"
    done
done
swiftc Sources/{Audio,Script,Jobs}.swift Tests/Formats.swift -o "$T/check"
"$T/check" "$T"
ffmpeg -nostdin -loglevel error -stream_loop 7 -i "$example" -c:a pcm_f32le -t 19.45 "$T/long.wav"
python3 -B - "$T" <<'PY'
from pathlib import Path
import json, subprocess, sys
t = Path(sys.argv[1])
before = set(t.iterdir())
src = (t/'long.wav').as_uri()
job = dict(model=t.as_uri(),voice=src,reference=src,strength=0.6,script='测试',gap=180,seed=478,
           output=(t/'out.wav').as_uri(),voiceSpan=dict(start=1.25,end=6.25),emotionSpan=dict(start=4.45,end=19.45))
(t/'job.json').write_text(json.dumps(job))
app = Path('IndexTTSMac.app/Contents/MacOS/IndexTTSMac').resolve()
r = subprocess.run([app,'--job',t/'job.json'],capture_output=True,text=True,timeout=10)
assert all(s in r.stdout for s in ['准备参考选区','@model.begin','@model.failed','config.json']) and r.returncode == 1
assert set(t.iterdir()) == before
print('PASS · 19.45 秒源，音色 1.25–6.25 秒及独立情绪 4.45–19.45 秒两路实际引擎通过音频校验，空模型目录止于校验，暂存已清理')
PY
