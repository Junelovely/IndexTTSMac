"""One-time model provisioning. Standard library until a conversion is necessary."""
import argparse
import ctypes
import fcntl
import hashlib
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parent
cache = Path.home() / 'Library/Caches/IndexTTSMacSource'
scripts = cache / 'upstream/scripts'
model = Path.home() / 'Library/Application Support/IndexTTSMac/Models/standard'
yzy = Path('/Applications/YZY启动器.app/Contents/Resources/python')
base = 'https://huggingface.co/vanch007/mlx-indextts2-standard-fp32/resolve/8fc2cc039677df289ae0abd3d1edfce223786edf/'
urls = {
    'campplus_cn_common.bin': 'funasr/campplus/resolve/4fabf087b172c8d3c2e461a824025321bfab0240/campplus_cn_common.bin',
    'facebook': 'facebook/w2v-bert-2.0/resolve/da985ba0987f70aaeb84a80f2851cfac8c697a7b/model.safetensors',
    'amphion': 'Amphion/MaskGCT/resolve/265c6cef07625665d0c28d2faafb1415562379dc/semantic_codec/model.safetensors'
}

def manifest(name):
    return {path: sha for sha, path in (line.split() for line in
            (root/(name+'.sha256')).read_text().splitlines() if line.strip())}

def digest(p):
    h = hashlib.sha256()
    with p.open('rb') as stream:
        for chunk in iter(lambda: stream.read(4*1024*1024), b''):
            h.update(chunk)
    return h.hexdigest()

def present(target, expected):
    if not os.path.lexists(target):
        return False
    if not target.is_file() or digest(target) != expected:
        raise SystemExit(f'校验失败。请移走文件后重试，原文件保留在 {target}')
    return True

def publish(src, target, expected):
    if digest(src) != expected:
        raise SystemExit(f'校验失败，请检查或移走暂存文件 {src}')
    try:
        # Stage on the target volume. Even an external writer must never be replaced.
        if sys.platform == 'darwin':
            libc = ctypes.CDLL(None, use_errno=True)
            if libc.renamex_np(os.fsencode(src), os.fsencode(target), 0x4):  # RENAME_EXCL
                err = ctypes.get_errno()
                raise OSError(err, os.strerror(err), str(target))
        else:
            os.link(src, target)
            src.unlink()
    except FileExistsError:
        if not present(target, expected):
            raise
    return target

def acquire(target, url, expected, source=None):
    if present(target, expected):
        return target
    if source and source.is_file():
        if digest(source) != expected:
            raise SystemExit(f'导入文件校验失败 {source}')
        with tempfile.TemporaryDirectory(dir=target.parent) as staging:
            copy = Path(staging)/target.name
            shutil.copyfile(source, copy)
            return publish(copy, target, expected)
    partial = target.with_suffix(target.suffix + '.part')
    if partial.is_symlink() or (partial.exists() and
            (not partial.is_file() or partial.stat().st_nlink != 1)):
        raise SystemExit(f'请先移走异常暂存路径 {partial}')
    if not partial.is_file() or digest(partial) != expected:
        print('正在获取', target.name, flush=True)
        subprocess.run(['curl','-fL','--retry','4','-C','-','-o',partial,url],check=True)
    return publish(partial, target, expected)

def raw(key):
    for path, sha in manifest('auxiliary').items():
        p = yzy/path
        if key not in path:
            continue
        if p.is_file() and digest(p) == sha:
            return p
        url = 'https://huggingface.co/'+urls[key] if key in urls else base+p.name
        return acquire(cache/(key+'.raw'), url, sha)
    raise SystemExit(f'缺少清单项 {key}')

def convert(name, dest):
    def run(tool, src, out):
        subprocess.run([sys.executable,scripts/(tool+'.py'),src,out],check=True)
    if name == 'campplus_mlx.safetensors':
        intermediate = dest.with_name('camp.raw')
        run('torch_bin_to_safetensors',raw('campplus_cn_common.bin'),intermediate)
        run('convert_campplus',intermediate,dest)
    elif name == 'semantic_codec_mlx.safetensors':
        run('convert_semantic_codec',raw('amphion'),dest)
    elif name == 'w2vbert_mlx.safetensors':
        run('convert_w2vbert',raw('facebook'),dest)
    elif name == 'w2vbert_stats.safetensors':
        run('torch_bin_to_safetensors',raw('wav2vec2bert_stats.pt'),dest)
    elif name == 'emotion.safetensors':
        import numpy as np
        from safetensors.numpy import save_file
        sys.path.insert(0,str(scripts))
        from torch_bin_to_safetensors import load_state_dict
        save_file({key:np.ascontiguousarray(load_state_dict(raw(file))) for key,file in
                   [('style','feat1.pt'),('emotion','feat2.pt')]},dest)
    else:
        raise SystemExit(f'未知转换项 {name}')

def prepare_tools():
    if not shutil.which('uv'):
        raise SystemExit('缺少转换工具，请先安装 uv（https://docs.astral.sh/uv/）')
    cache.mkdir(parents=True,exist_ok=True)
    if not all((scripts/(tool+'.py')).is_file() for tool in
               ['convert_campplus','convert_w2vbert','convert_semantic_codec','torch_bin_to_safetensors']):
        kit = acquire(cache/'kit.tar.gz',
            'https://codeload.github.com/chenlu-hung/indextts2-mlx/tar.gz/a1cd1cd7c52e0930e7cf5c55f4fe910167e2c51e',
            '74f9befc052e6628a8419654f98316f925a627a04600c9ee98b2edda922f66d0')
        scripts.parent.mkdir(exist_ok=True)
        subprocess.run(['tar','-xzf',kit,'--strip-components=1','-C',scripts.parent],check=True)

def run_conversion(name, dest):
    subprocess.run(['uv','run','--no-project','--python','3.12','--with','numpy==2.6.0',
                    '--with','safetensors==0.8.0','python','-B','-c',
                    'import prepare as p; p.convert(p.sys.argv[1],p.Path(p.sys.argv[2]))',
                    name,dest],cwd=root,check=True)

def provision(source, aux_only):
    converted = manifest('converted')
    primary = {} if aux_only else manifest('main')
    missing = []
    for name, sha in {**converted,**primary}.items():
        if not present(model/name,sha):
            missing.append(name)
    needed, downloads = [], []
    for name in missing:
        candidate = source/name if source else None
        if candidate and candidate.is_file():
            acquire(model/name, '', converted.get(name) or primary[name], candidate)
        elif name in converted:
            needed.append(name)
        else:
            downloads.append(name)
    if needed:
        prepare_tools()
        for name in needed:
            with tempfile.TemporaryDirectory(dir=model) as staging:
                dest = Path(staging)/name
                run_conversion(name,dest)
                publish(dest,model/name,converted[name])
    else:
        print('辅助权重已就绪，跳过转换及依赖准备。')
    for name in downloads:
        acquire(model/name, base+name, primary[name])

def main(argv=None):
    parser = argparse.ArgumentParser(description='校验已安装的权重，按需补全缺项')
    parser.add_argument('--import',dest='source',nargs='?',const='',metavar='目录')
    parser.add_argument('--aux-only',action='store_true')
    args = parser.parse_args(argv)
    if args.source is not None and (not args.source.strip() or not Path(args.source).expanduser().is_dir()):
        parser.error('--import 后请提供已存在的模型目录')
    model.mkdir(parents=True,exist_ok=True)
    lock = os.open(model, os.O_RDONLY | os.O_DIRECTORY)
    try:
        try:
            fcntl.flock(lock,fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit('此目录已有准备任务，请稍后重试。')
        provision(Path(args.source).expanduser() if args.source else None,args.aux_only)
    finally:
        os.close(lock)
    print('模型目录',model)

if __name__=='__main__':
    main()
