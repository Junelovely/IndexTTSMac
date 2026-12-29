"""Install locally from immutable sources. No bundled engine or model data."""
from pathlib import Path
import argparse
import hashlib
import importlib.util
import os
import platform
import shutil
import signal
import subprocess
import sys
import tempfile

REPO = "Junelovely/IndexTTSMac"
LITE = ("6578c3ee340cdb8e96a9bf25258e1c8049ca5cfc", "a650f6787a2d0615e0e902025c56b9fd9ab41fe9f2d72017cca670f224dcad68")
FULL = ("42f6cd8216cbf7b17778a400a5fecf83dfc885f4", "465116d23d87ab5333ac26484cffe68a051c3a3446099c3b3f16f3559f8b87d8")
ENGINE = "chenlu-hung/indextts2-mlx"
REV = "a1cd1cd7c52e0930e7cf5c55f4fe910167e2c51e"
ENGINE_SHA = "74f9befc052e6628a8419654f98316f925a627a04600c9ee98b2edda922f66d0"
log = None
stage = "准备安装"
child = None

class Stop(Exception):
    pass

def update(percent, text):
    global stage
    stage = text
    print(str(percent)+"|"+text, flush=True)

def interrupt(*args):
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    raise Stop()

def run(*args, cwd=None):
    global child
    child = subprocess.Popen(args, cwd=cwd, stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
    try:
        code = child.wait()
        if code:
            raise RuntimeError(stage+"失败，请查看安装日志")
    finally:
        if child.poll() is None:
            try:
                os.killpg(child.pid, signal.SIGTERM)
                child.wait(timeout=4)
            except subprocess.TimeoutExpired:
                os.killpg(child.pid, signal.SIGKILL)
                child.wait()
            except ProcessLookupError:
                pass
        child = None

def verify(path, wanted):
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for data in iter(lambda:f.read(4194304), b""):
            digest.update(data)
    if digest.hexdigest() != wanted:
        raise RuntimeError(stage+"校验未通过，请检查来源和版本")

def archive(dest, repo, ref, digest, local=None):
    if local:
        source = Path(local)
        if not source.is_file() or source.stat().st_size > 10485760:
            raise RuntimeError("请指定上游固定版本的 tar.gz 源码包")
        shutil.copyfile(source, dest)
    else:
        run("/usr/bin/curl","-q","-fsSL","--proto","=https","--retry","3","--retry-all-errors","--max-time","300",
            "--connect-timeout","20","-o",dest,"https://codeload.github.com/"+repo+"/tar.gz/"+ref)
    verify(dest, digest)

def source(work, edition, pin):
    dest = work/edition
    dest.mkdir()
    blob = work/(edition+".tar.gz")
    archive(blob,REPO,*pin)
    run("/usr/bin/tar","-xzf",blob,"--strip-components=1","-C",dest)
    return dest

def install(opts):
    if not opts.authorized or (not opts.engine and not opts.upstream):
        raise RuntimeError("请选择引擎来源并确认使用权限")
    full = opts.edition == "Full"
    if full and not opts.model:
        raise RuntimeError("请选择模型目录")
    dest = Path(opts.destination).expanduser().resolve()
    dest.mkdir(parents=True,exist_ok=True)
    target = dest/("IndexTTSMac "+opts.edition+".app")
    if os.path.lexists(target):
        raise RuntimeError("目标已存在。请先移走旧应用或更改安装位置。")
    if full and not Path(opts.model).is_dir():
        raise RuntimeError("请选择包含完整模型的目录")
    if shutil.disk_usage(dest).free < (12000000000 if full else 5000000000):
        raise RuntimeError("安装空间不足，请为 Lite 预留 5 GB，Full 预留 12 GB")
    update(3,"检查 Xcode 和 Metal")
    run("/usr/bin/xcodebuild","-version")
    run("/usr/bin/xcrun","metal","--version")
    with tempfile.TemporaryDirectory(dir=dest,prefix=".IndexTTSMac-") as tmp:
        folder = Path(tmp)
        cache = folder/"Cache"
        cache.mkdir(mode=0o700)
        update(8,"获取并校验应用源码")
        lite = source(folder,"Lite",LITE)
        repo = lite
        if full:
            repo = source(folder,"Full",FULL)
            spec = importlib.util.spec_from_file_location("full",lite/"Tools/build-full.py")
            builder = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(builder)
            builder.customize(repo)
            names=[]
            for label in ["main","converted"]:
                names += [line.split()[1] for line in (repo/(label+".sha256")).read_text().splitlines() if line]
            if len(names)!=11 or not all((Path(opts.model)/n).is_file() for n in names):
                raise RuntimeError("目录缺少模型文件。请先用 Lite 准备完整模型。")
        update(17,"校验本地引擎源码" if opts.engine else "从上游获取并校验引擎")
        archive(cache/(REV+".tar.gz"),ENGINE,REV,ENGINE_SHA,opts.engine)
        script = repo/"build.sh"
        old = 'export C="$HOME/Library/Caches/IndexTTSMacSource"'
        src = script.read_text()
        if src.count(old)!=1:
            raise RuntimeError("构建脚本与预期版本不符")
        script.write_text(src.replace(old,'export C="$ROOT/../Cache"'))
        deps = repo/"dependencies.sh"
        data = deps.read_text()
        if "archive upstream "+ENGINE+" "+REV+" "+ENGINE_SHA not in data:
            raise RuntimeError("引擎版本不匹配")
        # Do not permit automatic fallback from a local engine selection.
        deps.write_text(data.replace('if [[ ! -f "$blob" ]]; then','''if [[ ! -f "$blob" ]]; then
    if [[ "$dest" == upstream ]]; then exit 1; fi''').replace("curl --retry",'curl -q --proto "=https" --max-time 600 --retry'))
        dependencies = [line.split() for line in data.splitlines() if line.startswith("archive ") and not line.startswith("archive upstream ")]
        if len(dependencies) != 5:
            raise RuntimeError("编译依赖清单不完整")
        for i, (_, dest_name, project, revision, checksum) in enumerate(dependencies):
            update(22+i*4,"准备编译依赖 "+project+"（"+str(i+1)+"/5）")
            dest_file = cache/(revision+".tar.gz")
            previous = Path.home()/"Library/Caches/IndexTTSMacSource"/dest_file.name
            if previous.is_file() and not previous.is_symlink() and previous.stat().st_size <= 10485760:
                shutil.copyfile(previous,dest_file)
                try:
                    verify(dest_file,checksum)
                    continue
                except RuntimeError:
                    dest_file.unlink()
            archive(dest_file,project,revision,checksum)
        update(43,"正在本机编译，首次构建可能需要几分钟")
        try:
            run("/bin/bash","build.sh",cwd=repo)
        except RuntimeError:
            if (cache/"build.log").is_file():
                log.write((cache/"build.log").read_bytes()[-32000:])
            raise
        app = repo/"IndexTTSMac.app"
        if full:
            update(78,"复制并校验 11 个模型文件")
            builder.embed(app,Path(opts.model))
        update(93,"验证应用签名和资源")
        run("/usr/bin/codesign","--verify","--deep","--strict",app)
        if not (app/"Contents/MacOS/IndexTTSMac").is_file():
            raise RuntimeError("未生成可执行文件")
        if full != (app/"Contents/Resources/Models/standard").is_dir():
            raise RuntimeError("模型资源与版本不一致")
        update(98,"写入应用目录")
        run("/usr/bin/xcrun","swift",repo/"Install.swift",app,target,"create")
    update(100,"已安装 IndexTTSMac "+opts.edition)

def main():
    global log
    parser=argparse.ArgumentParser()
    parser.add_argument("edition",choices=("Lite","Full"))
    parser.add_argument("--destination",required=True)
    parser.add_argument("--model",default="")
    parser.add_argument("--authorized",action="store_true",required=True)
    source_group=parser.add_mutually_exclusive_group(required=True)
    source_group.add_argument("--engine")
    source_group.add_argument("--upstream",action="store_true")
    opts=parser.parse_args()
    os.umask(0o077)
    os.environ["PATH"]="/usr/bin:/bin:/usr/sbin:/sbin"
    signal.signal(signal.SIGTERM,interrupt)
    base=Path.home()/"Library/Logs/IndexTTSMacInstaller"
    base.mkdir(mode=0o700,parents=True,exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="wb",dir=base,prefix="setup-",suffix=".log",delete=False) as log:
        try:
            install(opts)
        except Stop:
            update(-2,"安装已取消")
            return 2
        except Exception as exc:
            log.write((repr(exc)+"\n").encode())
            update(-1,str(exc) if type(exc) is RuntimeError else stage+"失败，请查看安装日志")
            return 1
    return 0

if __name__=="__main__":
    sys.exit(main())
