"""Offline CLI/assistant checks. Mutate only fresh APFS clones in a private directory."""
import json
import runpy
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
app = root / "IndexTTSMac.app"
exe = app / "Contents/MacOS/IndexTTSMac"
source = Path(sys.argv[1]).resolve()
assets = json.loads((app / "Contents/Resources/ModelPlan.json").read_bytes())
verify = runpy.run_path(str(root / "Installer/assist.py"))["verify"]
with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    model = work / "model"
    model.mkdir(mode=0o700)
    for asset in assets:
        name = asset["name"]
        assert Path(name).name == name and not (source / name).is_symlink()
        subprocess.run(["/bin/cp", "-c", source / name, model / name], check=True)
        assert not (model / name).samefile(source / name)
    request = work / "check.json"
    request.write_text(json.dumps(dict(model=model.as_uri(), script="", strength=1, gap=220)))
    marker = model / "tokenizer.model"
    data = marker.read_bytes()

    def blocked(label, replace=False):
        child = subprocess.Popen([exe, "--job", request], stdout=subprocess.PIPE,
                                 stderr=subprocess.DEVNULL, text=True)
        lines = []
        for line in child.stdout:
            lines.append(line.rstrip())
            if replace and line.strip() == "校验 gpt.safetensors":
                copy = work / "replacement"
                copy.write_bytes(data)
                copy.replace(marker)
        assert child.wait() == 1 and "@model.failed" in lines and "@model.ok" not in lines
        assert any("tokenizer.model" in line and line.startswith("失败") for line in lines)
        assert not any(line.startswith("加载") for line in lines)
        print("PASS", label, flush=True)

    marker.unlink()
    blocked("missing")
    marker.write_bytes(data[:-1])
    blocked("truncated")
    marker.unlink()
    other = work / "other"
    other.write_bytes(data)
    marker.symlink_to(other)
    blocked("symlink")
    marker.unlink()
    marker.write_bytes(data)
    blocked("same-content file replaced during verification", replace=True)
    marker.write_bytes(data[:-1]+bytes([data[-1]^1]))
    try:
        verify(exe, model)
    except ValueError as exc:
        assert "tokenizer.model" in str(exc)
    else:
        raise AssertionError("installer accepted corrupt model")
    marker.write_bytes(data)
    verify(exe, model)
    print("PASS installer verify rejected one-byte change and accepted repaired clone")
assert not work.exists()
print("PASS isolated clones and temporary requests removed")
