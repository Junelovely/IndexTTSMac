"""Check reference validation in the installed executable without loading a model."""
import json
from pathlib import Path
import struct
import subprocess
import tempfile
import wave

APP = Path(__file__).resolve().parents[1] / "IndexTTSMac.app/Contents/MacOS/IndexTTSMac"
RATE = 44100


def pcm(path, frames, amplitude):
    with wave.open(str(path), "wb") as wav:
        wav.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
        pair = struct.pack("<hh", amplitude, -amplitude)
        wav.writeframes((pair * ((frames + 1) // 2))[:frames * 2])


def nonfinite(path, frames, last):
    # Direct float WAV preserves the invalid sample through the decoder. The
    # first two whole buffers alone would pass the energy gate.
    data = struct.pack("<f", 0.05) * (frames - 1) + struct.pack("<f", last)
    header = struct.pack("<4sI4s4sIHHIIHH4sI", b"RIFF", 36 + len(data), b"WAVE",
                         b"fmt ", 16, 3, 1, RATE, RATE * 4, 4, 32, b"data", len(data))
    path.write_bytes(header + data)


def check(root, lane, frames, signal, expected):
    candidate = root / "candidate.wav"
    control = root / "control.wav"
    model = root / "empty-model"
    output = root / "out.wav"
    request = root / "job.json"
    job = dict(model=model.as_uri(), voice=control.as_uri(), strength=1, gap=220,
               script="测试。", output=output.as_uri())
    job[lane] = candidate.as_uri()
    if isinstance(signal, int):
        pcm(candidate, frames, signal)
        key = "voiceSpan" if lane == "voice" else "emotionSpan"
        job[key] = dict(start=0, end=frames / RATE)
    else:
        nonfinite(candidate, frames, float(signal))
    request.write_text(json.dumps(job), encoding="utf-8")
    before = set(root.iterdir())
    child = subprocess.run([APP, "--job", request], capture_output=True,
                           text=True, timeout=10, check=False)
    lines = child.stdout.splitlines()
    if expected:
        valid = ("@model.begin" in lines and "@model.failed" in lines
                 and "无法读取 config.json" in child.stdout)
    else:
        valid = "@model." not in child.stdout and "参考音频无有效声音" in child.stdout
    if (not valid or child.returncode != 1 or output.exists()
            or set(root.iterdir()) != before or any(model.iterdir())):
        raise AssertionError(f"{lane} frames={frames} signal={signal} "
                             f"expectedPass={expected} exit={child.returncode} "
                             f"reachedModel={'@model.begin' in lines}")
    print("PASS", lane, frames, signal, "进入空模型校验" if expected else "拒绝参考")


def main():
    with tempfile.TemporaryDirectory() as work:
        root = Path(work)
        (root / "empty-model").mkdir()
        # Always supply a known-good voice when probing independent emotion.
        pcm(root / "control.wav", 65536, 1024)
        for lane in ["voice", "reference"]:
            for frames in [65536, 65537]:
                # At 16-bit signed PCM, 3/32768 < 1e-4 < 4/32768.
                for signal in [0, 1, 3, 4, 12]:
                    check(root, lane, frames, signal, (signal / 32768) ** 2 > 1e-8)
            for signal in ["nan", "inf"]:
                check(root, lane, 65537, signal, False)


if __name__ == "__main__":
    main()
