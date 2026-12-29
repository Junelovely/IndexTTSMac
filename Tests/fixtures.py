"""Create disposable audio and example manifests for offline UI and storage tests."""
import array
import json
import math
from pathlib import Path
import random
import sys
import wave


def generate(directory):
    directory.mkdir(parents=True, exist_ok=True)
    rate = 24000
    cases = []
    for i in range(1, 11):
        name = f"voice_{i:02d}.wav"
        rng = random.Random(i)
        frames = array.array("h")
        for j in range(int(rate * 2.5)):
            t = j / rate
            envelope = (0.1 + 0.8 * math.sin(t * 6.8)**2) * (0.4 + 0.6 * math.cos(t * 12)**2)
            frames.append(int(9000 * envelope * rng.uniform(-1, 1)))
        if sys.byteorder != "little":
            frames.byteswap()
        with wave.open(str(directory / name), "wb") as f:
            f.setparams((1, 2, rate, 0, "NONE", "PCM"))
            f.writeframes(frames.tobytes())
        row = dict(prompt_audio=name, emo_mode=0, text=f"示例稿件第 {i} 条。")
        if i in (7, 8):
            ref = "emo_sad.wav" if i == 7 else "emo_hate.wav"
            (directory / ref).write_bytes((directory / name).read_bytes())
            row.update(emo_mode=1, emo_audio=ref)
        if i == 9:
            row.update(emo_mode=2, emo_vec_3=0.8)
        if i == 10:
            row.update(emo_mode=2, emo_vec_7=1)
        cases.append(json.dumps(row, ensure_ascii=False))
    (directory / "cases.jsonl").write_text("\n".join(cases)+"\n", encoding="utf-8")


if __name__ == "__main__":
    generate(Path(sys.argv[1]))
