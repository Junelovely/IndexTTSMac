"""Local-only IndexTTSMac build. The signed app contains its own verified FP32 model."""
from pathlib import Path
import hashlib, os, plistlib, subprocess, tempfile

import argparse
import shutil

root = Path(__file__).resolve().parents[1]
default_model = Path.home() / 'Library/Application Support/IndexTTSMac/Models/standard'
target = root / 'IndexTTSMac Full.app'

def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)

def customize(work):
    # Both editions use the same Swift sources. The bundle ID selects model storage.
    info = work / 'Info.plist'
    plist = plistlib.loads(info.read_bytes())
    plist.update(CFBundleIdentifier='local.indexttsmac.studio.embedded',
                 CFBundleName='IndexTTSMac 一体版',CFBundleDisplayName='IndexTTSMac 一体版')
    info.write_bytes(plistlib.dumps(plist))
def embed(app, model):
    resources = app / 'Contents/Resources'
    dest = resources / 'Models/standard'
    dest.mkdir(parents=True)
    checks = {}
    for manifest, count in [('main',6),('converted',5)]:
        lines = (resources/(manifest+'.sha256')).read_text().splitlines()
        if len(lines) != count:
            raise ValueError('Incomplete model manifest')
        for line in lines:
            digest, name = line.split()
            if not name or name in ('.','..') or Path(name).name != name or name in checks:
                raise ValueError(name)
            checks[name] = digest
    size = 0
    for name, expected in checks.items():
        src, out = model/name, dest/name
        if not src.is_file() or src.is_symlink():
            raise ValueError(f'Expected a regular file: {name}')
        # APFS clones keep an independent file. Other volumes may require a full copy.
        if src.stat().st_dev == dest.stat().st_dev:
            run('/bin/cp', '-c', src, out)
        else:
            shutil.copyfile(src, out)
        if out.is_symlink() or src.samefile(out) or out.stat().st_nlink != 1:
            raise ValueError(f'Not an independent file: {name}')
        # Clones from an existing Full bundle inherit its read-only mode.
        out.chmod(0o600)
        run('/usr/bin/xattr', '-c', out)
        h = hashlib.sha256()
        with out.open('rb') as f:
            for chunk in iter(lambda: f.read(4*1024*1024), b''):
                h.update(chunk)
        if h.hexdigest() != expected:
            raise ValueError(f'Hash mismatch: {name}')
        out.chmod(0o444)
        size += out.stat().st_size
        print('Verified',name,flush=True)
    print('Bundled model bytes',size,flush=True)
    run('codesign','--force','--deep','--sign','-',app)
    run('codesign','--verify','--deep','--strict',app)

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description="为当前 Mac 构建内置 FP32 模型的 Full 版")
    parser.add_argument("--model", type=Path, default=default_model, help="已准备好的模型目录")
    model = parser.parse_args().model.expanduser().resolve()
    if not model.is_dir():
        raise SystemExit("请先在 Lite 中下载模型，或用 --model 指定已有模型目录。")
    if os.path.lexists(target):
        raise SystemExit(f'目标已存在，请先移走旧版再构建。{target}')
    target.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.build-app.',dir=root) as tmp:
        work = Path(tmp)
        # Stage only build inputs, including local edits. Never copy an existing
        # app, development caches or private folders into the working directory.
        for name in ('Sources', 'Resources', 'Notices'):
            shutil.copytree(root/name, work/name)
        for name in ('Package.swift', 'Info.plist', 'Install.swift', 'Icon.swift',
                     'build.sh', 'dependencies.sh', 'integrate.py', 'LICENSE',
                     'main.sha256', 'converted.sha256'):
            shutil.copyfile(root/name, work/name)
        customize(work)
        run('/bin/bash','build.sh',cwd=work)
        app = work/'IndexTTSMac.app'
        embed(app, model)
        run('xcrun','swift',work/'Install.swift',app,target,'create')
    print('Installed',target)
