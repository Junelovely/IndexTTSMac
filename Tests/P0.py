"""macOS P0. Only use the generated Tingting fixture in a private scratch directory."""
import ctypes, hashlib, json, os, re, select, subprocess, sys, tempfile, time, uuid, wave
from pathlib import Path

SHORT = "早上好。"
LONG = "\n".join([SHORT, "请进。", "今天晴。", "出发吧。", SHORT,
                  "路上好。", "慢慢走。", "回家吧。", "晚安。", SHORT])
TEXT = dict(short=SHORT, standard="今天阳光明媚，微风吹过河岸。让我们沿着小路慢慢向前走，一起欣赏春天的美景。",
            mixed="今天是2026年12月30日，Mac Studio 价格为¥12999，优惠10%。",
            batch=SHORT, plain=LONG, parts=LONG, redo=LONG, emotion=SHORT)
MOODS = ['natural','warm','calm','bright']
LEVELS = [None,[.3,0,0,0,0,0,0,.35],[0,0,0,0,0,.12,0,.55],[.55,0,0,0,0,0,.25,0]]
FILES = set("gpt.safetensors w2vbert_mlx.safetensors bigvgan.safetensors s2mel.safetensors semantic_codec_mlx.safetensors campplus_mlx.safetensors tokenizer.model emotion.safetensors vq2emb.safetensors w2vbert_stats.safetensors config.json".split())
CLOCK = time.monotonic
def require(condition, reason):
    if not condition:
        raise ValueError(reason)

def digest(data):
    return hashlib.sha256(data).hexdigest()

def stamp(ref):
    s = ref.stat()
    return dict(size=s.st_size,modified=s.st_mtime-978307200,identity=dict(device=s.st_dev,inode=s.st_ino,
        modifiedSeconds=s.st_mtime_ns//10**9,modifiedNanos=s.st_mtime_ns%10**9,
        changedSeconds=s.st_ctime_ns//10**9,changedNanos=s.st_ctime_ns%10**9))

def pcm(path):
    require(path.is_file() and not path.is_symlink(), 'missing-wav')
    with wave.open(str(path)) as f:
        n = f.getnframes()
        require((f.getnchannels(),f.getframerate(),f.getsampwidth()) == (1,22050,2)
                and 0 < n <= 22050*3600 and path.stat().st_size == 44+2*n,'format')
        data = f.readframes(n)
        require(len(data) == n*2 and any(data),'empty-wav')
        return data

def info(data):
    return dict(frames=len(data)//2, pcm=digest(data))

def stop(p):
    if p.poll() is None:
        p.terminate()
        try:
            p.wait(timeout=.75)
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait(timeout=4)

def watch(cmd, r, sample, timeout=110):
    start = CLOCK()
    def elapsed():
        return round((CLOCK()-start)*1000,3)
    trace, marks, lines = [], [], []
    r.update(trace=trace, marks=marks)
    buf = (ctypes.c_uint64*5)()
    last, pressure = 0, None
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    try:
        os.set_blocking(p.stdout.fileno(),False)
        carry = b''
        eof = False
        while True:
            now = CLOCK()
            require(now-start < timeout,'timeout')
            if now-last >= .05:
                last = now
                rc = sample(p.pid,buf)
                require(rc >= 0,'pressure-monitor')
                if rc:
                    trace.append([elapsed(),*buf])
                    pressure = (pressure or now) if buf[4]>=2 else None
                    require(buf[4]<4 and (pressure is None or now-pressure<1.5)
                            and buf[0]<16*1024**3,'memory-pressure')
            if not eof and select.select([p.stdout],[],[],.009)[0]:
                data = os.read(p.stdout.fileno(),16384)
                eof = not data
                chunks = (carry+data).split(b'\n')
                carry = chunks.pop()
                require(len(carry)<1024 and len(lines)<500,'overflow')
                for raw in chunks:
                    t = elapsed()
                    line = raw.decode().strip()
                    lines.append(line)
                    if line.startswith('MEM '):
                        fields = line.split()
                        require(re.fullmatch('[a-z]+',fields[1]) and len(fields)==9,'probe')
                        r.setdefault('mlx',[]).append([t,fields[1],*map(int,fields[2:])])
                    for prefix,tag in [('准备参考','prepare'),('@model.begin','verify'),('加载 Index','load'),
                            ('@model.ok','loaded'),('提取参考音色','speaker'),('提取参考情绪','emotion'),
                            ('八维情绪','mix'),('@begin','begin'),('采样 T','generate'),
                            ('扩散 1 /','cfm'),('扩散 25 /','cfm25'),('@ready','ready'),('生成完成','final')]:
                        if line.startswith(prefix):
                            marks.append([t,tag])
                            break
            if eof:
                pid,status,usage = os.wait4(p.pid,os.WNOHANG)
                if pid:
                    p.returncode = os.waitstatus_to_exitcode(status)
                    r.update(wall=elapsed(),exit=p.returncode,rssMax=usage.ru_maxrss)
                    break
                time.sleep(.002)
        require(p.returncode == 0 and not carry and len(trace)>2,'exit-or-truncated')
        return lines
    finally:
        stop(p)
        p.stdout.close()

def validate(r, lines, jid):
    name = r['name']
    audits = [s[3:] for s in lines if s.startswith('校验 ')]
    r['checks'] = len(audits)
    require(len(audits)==11 and set(audits)==FILES and lines.count('@model.ok')==1 and
            lines.index('@model.begin')<min(lines.index('校验 '+s) for s in FILES) and
            max(lines.index('校验 '+s) for s in FILES)<lines.index('加载 IndexTTS 2.0 · FP32')<lines.index('@model.ok'),'audit')
    count = dict(parts=10,plain=10,batch=4,dialogue=4).get(name,1)
    indexes = [4] if name=='redo' else list(range(count)) if jid else []
    events = [s for s in lines if s.startswith('@') and not s.startswith('@model.')]
    expected = [f'@plan {jid} 10 plan.json'] if name=='parts' else []
    for i in indexes:
        seed = r['seed'] if name=='redo' else r['seed']+i
        expected.extend([f'@begin {jid} {i}',f'@ready {jid} {i} {i}.wav {seed}'])
    require(events==expected,'series-events')
    require(lines.count('采样 T=0.8 K=30 P=0.8 R=10.0 gap=220 steps=25 mel=1050')==count and
            lines.count('扩散 25 / 25')==count and not any('重新采样' in x for x in lines),'generation')
    end = dict(batch='试听完成 · 4 / 4 个版本可用',dialogue='批量完成 · 4 / 4 条可用',redo='目标段已生成').get(name,'生成完成')
    require(sum(x.startswith(end) for x in lines)==1,'completion')
    diags = [x for x in lines if x.startswith('诊断 ')]
    require(len(diags)==6*r['on'],'profile')
    if diags:
        for key in ['ms','bytes']:
            line, = [s for s in diags if s.startswith('诊断 '+key+' ')]
            r[key] = {k:int(v) for k,v in re.findall(r'(\w+)=(\d+)',line)}
        require({'cfm','vocoder','gpt','latent','verify','speaker','first','total'}<=r['ms'].keys(),'stage')
    r['ready'] = [t for t,k in r['marks'] if k==('ready' if jid else 'final')]
    require(len(r['ready'])==(len(indexes) or 1),'ready')
    r['tokens'] = [int(s.split()[1]) for s in lines if s.startswith('词元 ')]
    require(len(r['tokens'])==count,'tokens')
    return indexes

def run(root,name,pair,on,parent=None):
    r = dict(name=name,pair=pair,on=on,binary=binary,reference=reference)
    try:
        job = dict(model=model.as_uri(),voice=ref.as_uri(),voiceSpan=dict(start=0,end=5),
                   strength=1,gap=220,script=TEXT.get(name,SHORT),profile=on,seed=478,voiceStamp=stamp(ref))
        jid = None
        if name=='emotion':
            job.update(reference=job['voice'],emotionSpan=job['voiceSpan'],emotionStamp=job['voiceStamp'])
        if name.startswith('solo'):
            i = int(name[-1])
            job.update(seed=478+i,levels=LEVELS[i])
        folder = root/name
        folder.mkdir(mode=0o700)
        if parent:
            original,files,plan = parent
            require(stamp(ref)==original['voiceStamp'],'changed-reference')
            job = original.copy()
        if name in ('parts','batch','redo'):
            jid = str(uuid.uuid4()).upper()
            shelf = root/jid
            shelf.mkdir(mode=0o700)
            job['series'] = dict(id=jid,moods=MOODS if name=='batch' else [],random=False)
            if parent:
                job['series']['replacement'] = dict(index=4,segment=plan[4],seed=job['seed']+4+30)
        r['seed'] = job['series']['replacement']['seed'] if parent else job['seed']
        output = folder/'output.wav'
        job['output'] = output.as_uri()
        req = folder/'request.json'
        req.write_text(json.dumps(job))
        lines = watch([exe,'--job',req],r,sample)
        indexes = validate(r,lines,jid)
        paths = [shelf/f'{i}.wav' for i in indexes] if jid else [output]
        audio = [pcm(f) for f in paths]
        r['items'] = [info(a) for a in audio]
        result = None
        gap = bytes(4851*2)
        if name=='parts':
            plan = json.loads((shelf/'plan.json').read_text())
            require(len(plan)==10 and [len(x['pieces']) for x in plan]==r['tokens'],'plan')
            r['plan'] = digest(json.dumps(plan,sort_keys=True).encode())
            result = (job,paths,plan)
            data = pcm(output)
            require(data==gap.join(audio),'assembly')
            r['joined'] = info(data)
        if parent:
            old = [pcm(f) for f in files]
            updated = files.copy()
            updated[4] = paths[0]
            joined = folder/'joined.wav'
            start = CLOCK()
            subprocess.run([tmp/'join',joined,*updated],check=True,timeout=8,stderr=subprocess.DEVNULL)
            r['joinToolMs'] = round(1000*(CLOCK()-start),3)
            data = pcm(joined)
            require(old[4]!=audio[0] and old==[pcm(f) for f in files] and
                    gap.join(old[:4]+audio+old[5:])==data,'redo-assembly')
            r['joined'] = info(data)
            r['original'] = info(gap.join(old))
        r['ok'] = True
        return result
    except BaseException as e:
        r['error'] = str(e) if type(e)==ValueError and re.fullmatch('[a-z-]+',str(e)) else type(e).__name__
        raise
    finally:
        print(json.dumps(r,separators=(',',':')),flush=True)

if __name__=='__main__':
    exe,model,tmp = map(lambda p:Path(p).resolve(),sys.argv[1:4])
    ref = tmp/'voice.wav'
    with wave.open(str(ref)) as f:
        require((f.getnchannels(),f.getframerate(),f.getsampwidth())==(1,44100,2) and f.getnframes()>=220500,'fixture')
        reference = digest(f.readframes(220500))
    binary = digest(exe.read_bytes())
    sample = ctypes.CDLL(str(tmp/'monitor.dylib')).snapshot
    for arg in sys.argv[4:]:
        group,lo,hi = arg.split(':')
        for pair in range(int(lo),int(hi)+1):
            for on in ([False,True] if pair%2 else [True,False]):
                with tempfile.TemporaryDirectory(dir=tmp) as work:
                    for name in (['solo0','solo1','solo2','solo3'] if group=='independent' else [group]):
                        snapshot = run(Path(work),name,pair,on)
                        if snapshot:
                            run(Path(work),'redo',pair,on,snapshot)
