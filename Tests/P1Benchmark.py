"""Run against the signed development executable, using P0's private Tingting fixture."""
import ctypes, json, sys, tempfile, uuid, wave
from pathlib import Path
import P0 as p

LINES = ["早上好。","请进。","今天晴。","出发吧。"]
def observe(root,tag,pair,index=None):
    dialogue = index is None
    i = 0 if dialogue else index
    r = dict(name=tag,pair=pair,seed=478+i,on=False,binary=p.binary,reference=p.reference)
    try:
        work = root/'work'
        work.mkdir(mode=0o700)
        out = work/'full.wav'
        job = dict(model=p.model.as_uri(),voice=p.ref.as_uri(),voiceSpan=dict(start=0,end=5),
                   voiceStamp=p.stamp(p.ref),seed=r['seed'],strength=1,gap=220,script=LINES[i],
                   output=out.as_uri(),profile=False)
        jid = None
        if dialogue:
            jid = str(uuid.uuid4()).upper()
            shelf = root/jid
            shelf.mkdir(mode=0o700)
            job['series'] = dict(id=jid,moods=[],dialogue=LINES,random=False)
        req = work/'request.json'
        req.write_text(json.dumps(job))
        lines = p.watch([p.exe,'--job',req],r,p.sample)
        r['speaker'] = lines.count('提取参考音色')
        r['load'] = lines.count('加载 IndexTTS 2.0 · FP32')
        p.require(r['load']==r['speaker']==1,'setup')
        if dialogue:
            p.require(lines[-1]=='批量完成 · 4 / 4 条可用' and not out.exists(),'batch-result')
            p.validate(r,lines,jid)
            paths = [shelf/f'{j}.wav' for j in range(4)]
        else:
            p.validate(r,lines,None)
            paths = [out]
        r['items'] = [p.info(p.pcm(f)) for f in paths]
        r['ok'] = True
        return r['items']
    except BaseException as error:
        r['error'] = type(error).__name__
        raise
    finally:
        print(json.dumps(r,separators=(',',':')),flush=True)

if __name__=='__main__':
    p.exe,p.model,p.tmp = [Path(x).resolve() for x in sys.argv[1:4]]
    p.ref = p.tmp/'voice.wav'
    with wave.open(str(p.ref)) as f:
        p.require((f.getframerate(),f.getnchannels(),f.getsampwidth())==(44100,1,2) and f.getnframes()>=220500,'fixture')
        p.reference = p.digest(f.readframes(220500))
    p.binary = p.digest(p.exe.read_bytes())
    p.sample = ctypes.CDLL(str(p.tmp/'monitor.dylib')).snapshot
    baseline = None
    for pair in range(1,4):
        for batch in ([False,True] if pair%2 else [True,False]):
            outputs = []
            for i in ([None] if batch else range(4)):
                with tempfile.TemporaryDirectory(dir=p.tmp) as work:
                    outputs += observe(Path(work),'dialogue' if batch else f'line{i}',pair,i)
            if baseline is None:
                baseline = outputs
            p.require(outputs==baseline,'pcm-or-length')
