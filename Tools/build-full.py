"""Local-only IndexTTSMac build. The signed app contains its own verified FP32 model."""
from pathlib import Path
import hashlib, os, plistlib, subprocess, tempfile

import argparse
import shutil

root = Path(__file__).resolve().parents[1]
repo = root
version = '42f6cd8216cbf7b17778a400a5fecf83dfc885f4'
default_model = Path.home() / 'Library/Application Support/IndexTTSMac/Models/standard'
target = root / 'IndexTTSMac Full.app'

def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)

def edit(src, changes):
    text = src.read_text()
    for old, new in changes:
        if text.count(old) != 1:
            raise ValueError(f'Unexpected source in {src.name}: {old}')
        text = text.replace(old, new)
    src.write_text(text)

def customize(work):
    sources = work / 'Sources'
    edit(sources / 'Studio.swift', [
        ('''FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/IndexTTSMac/Models/standard")''',
         '''Bundle.main.resourceURL!
        .appendingPathComponent("Models/standard", isDirectory:true)'''),
        ('defaults.url(forKey:"model") ?? Self.standard', 'Self.standard'),
        ('                defaults.set(model,forKey:"model")\n', ''),
    ])
    window = sources / 'Window.swift'
    src = window.read_text()
    alert = src[src.index('        .alert("准备 IndexTTS'):src.index('    }\n    var references:')]
    edit(window, [
        ('    @State private var preparation = false\n', ''),
        (alert, ''),
        ('Button("默认目录")','Button("切回内置模型")'),
        ('Button("选择模型目录…")','Button("本次使用外部模型…")'),
        ('''                Divider()
                Button("准备模型…") { preparation = true }''',
         '''                Divider()
                Text("启动时自动使用应用内的 FP32 模型")'''),
        ('Text(studio.checked ? "IndexTTS 2.0" : studio.modelState.rawValue)',
         'Text(studio.checked ? (studio.model == Studio.standard ? "IndexTTS 2.0 · 内置" : "IndexTTS 2.0 · 外部") : studio.modelState.rawValue)'),
        ('Window("配音工作台",', 'Window("配音工作台 · 一体版",'),
    ])
    edit(sources / 'Engine.swift', [
        ('请选择完整模型目录或运行「准备模型」。', '请检查应用是否完整，或选择完整的外部模型目录。'),
        ('请移走损坏文件并重新准备。', '请恢复完整应用或选择其他模型目录。')
    ])
    edit(sources / 'main.swift', [('请重新准备模型','请恢复完整应用或选择匹配的模型目录')])
    info = work / 'Info.plist'
    plist = plistlib.loads(info.read_bytes())
    plist.update(CFBundleIdentifier='local.indexttsmac.studio.embedded',
                 CFBundleName='IndexTTSMac 一体版',CFBundleDisplayName='IndexTTSMac 一体版')
    info.write_bytes(plistlib.dumps(plist))
    edit(work / 'build.sh', [
        ('cp "$ROOT/"*.sha256 "$ROOT/prepare.py" "$ROOT/prepare.command" "$RES/"',
         'cp "$ROOT/main.sha256" "$ROOT/converted.sha256" "$RES/"'),
        ('local.indexttsmac.studio ', 'local.indexttsmac.studio.embedded ')
    ])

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
    if subprocess.run(["git","-C",repo,"cat-file","-e",version+"^{commit}"],capture_output=True).returncode:
        raise SystemExit("需要 v2.0.0 对应的 Git 提交。请完整克隆仓库，浅克隆请先执行 git fetch origin tag v2.0.0。")
    if os.path.lexists(target):
        raise SystemExit(f'目标已存在，请先移走旧版再构建。{target}')
    target.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.build-app.',dir=root) as tmp:
        work = Path(tmp)
        archive = subprocess.check_output(['git','-C',repo,'archive',version])
        run('/usr/bin/tar','-xf','-','-C',work,input=archive)
        customize(work)
        run('/bin/bash','build.sh',cwd=work)
        app = work/'IndexTTSMac.app'
        embed(app, model)
        run('xcrun','swift',work/'Install.swift',app,target,'create')
    print('Installed',target)
