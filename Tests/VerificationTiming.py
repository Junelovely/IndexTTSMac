"""Sequential, offline. Supply an authorized synthetic WAV and a build directory."""
import json, os, subprocess, sys, tempfile, time, wave, hashlib, re
from pathlib import Path

app, model, ref = (Path(x).resolve() for x in sys.argv[1:4])
exe = app / "Contents/MacOS/IndexTTSMac"


def measure(mode, index):
    profile = mode.endswith("-on")
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        dest = root / "final.wav"
        job = dict(model=model.as_uri(), strength=1, gap=220, script="", profile=profile)
        if mode.startswith("speech"):
            job.update(script="早上好。", voice=ref.as_uri(), seed=478,
                       voiceSpan=dict(start=0, end=5), output=dest.as_uri())
        request = root / "request.json"
        request.write_text(json.dumps(job))
        start = time.monotonic()
        proc = subprocess.Popen([exe, "--job", request], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        marks = {}
        metrics = []
        count = 0
        for raw in proc.stdout:
            assert len(raw) < 512 and raw.endswith(b"\n")
            line = raw.decode().strip()
            now = time.monotonic()
            if line.startswith("校验 "):
                count += 1
            if line in ("@model.begin", "@model.ok"):
                marks[line] = now
            if line.startswith("生成完成"):
                marks["first"] = now
            if line.startswith("诊断 "):
                assert re.fullmatch(r"诊断 [A-Za-z0-9. =_:-]+", line)
                metrics.append(line)
        _, code, usage = os.wait4(proc.pid, 0)
        proc.returncode = os.waitstatus_to_exitcode(code)
        end = time.monotonic()
        assert proc.returncode == 0 and count == 11 and bool(metrics) == profile
        report = dict(mode=mode, run=index, wall_ms=round((end-start)*1000, 2),
                      rss_peak_bytes=usage.ru_maxrss)
        if mode.startswith("speech"):
            report["first_ms"] = round((marks["first"]-start)*1000, 2)
            with wave.open(str(dest)) as f:
                assert (f.getnchannels(),f.getframerate(),f.getsampwidth()) == (1,22050,2)
                report["frames"] = f.getnframes()
                report["pcm"] = hashlib.sha256(f.readframes(f.getnframes())).hexdigest()
        else:
            report["verify_ms"] = round((marks["@model.ok"]-marks["@model.begin"])*1000, 2)
        print(json.dumps(report), flush=True)
        for line in metrics:
            print(line, flush=True)


for spec in sys.argv[4:]:
    name, repeats = spec.split(":")
    for n in range(int(repeats)):
        measure(name, n+1)
