"""Use the explicitly selected examples directory. Run tests serially."""
import os
from pathlib import Path
import json,subprocess,tempfile,array,wave,math,sys
app = Path(__file__).resolve().parents[1]/'IndexTTSMac.app/Contents/MacOS/IndexTTSMac'
model = Path.home()/'Library/Application Support/IndexTTSMac/Models/standard'
examples = Path(os.environ['INDEXTTS_TEST_EXAMPLES'])
def run(tmp,mode):
    output = tmp/'sample.wav'
    req = dict(model=model.as_uri(),voice=(examples/'voice_01.wav').as_uri(),script='你好，欢迎收听。',strength=1,gap=220,seed=42,output=output.as_uri())
    if mode=='punct': req.update(script='。？！……',model=tmp.as_uri())
    if mode=='long': req.update(script='甲'*12001,model=tmp.as_uri())
    if mode=='join': req.update(script='早上好。\n欢迎收听。')
    if mode=='corrupt':
        (tmp/'config.json').write_text('{"version":2.5,"quantize_bits":8}')
        req.update(model=tmp.as_uri())
    if mode=='manual': req.update(levels=[0.35,0,0,0,0,0,0,0.2])
    if mode=='reference': req.update(reference=(examples/'emo_sad.wav').as_uri(),strength=0.6)
    if mode=='bad': req.update(model=tmp.as_uri())
    if mode=='badAudio': req.update(voice=(tmp/'missing.wav').as_uri())
    path=tmp/'job.json'
    path.write_text(json.dumps(req))
    p=subprocess.Popen([app,'--job',path],stdout=subprocess.PIPE,text=True)
    logs=[]
    for line in p.stdout:
        print(line,end='',flush=True)
        logs.append(line)
        if mode=='cancel' and '加载' in line: p.terminate()
    code=p.wait(timeout=10)
    if mode in ('punct','long'):
        assert code==1 and not output.exists() and '校验' not in ''.join(logs) and '@model' not in ''.join(logs)
        assert ('12000' if mode=='long' else '文字或数字') in ''.join(logs)
        print('PASS',mode,'before verification')
        return
    if mode in ('bad','badAudio','cancel','corrupt'):
        assert code!=0 and not output.exists()
        assert ('加载' if mode=='cancel' else '失败') in ''.join(logs)
        if mode in ('bad','corrupt'): assert '@model.failed' in ''.join(logs) and 'config.json' in ''.join(logs)
        if mode=='cancel': assert code==-15
        print('PASS', mode, 'exit',code)
        return
    assert code==0 and '扩散 25 / 25' in ''.join(logs)
    with wave.open(str(output)) as w:
        assert (w.getframerate(),w.getsampwidth(),w.getnchannels())==(22050,2,1)
        samples=array.array('h',w.readframes(w.getnframes()))
        rms=math.sqrt(sum(x*x for x in samples)/len(samples))/32768
        assert len(samples)>8000 and 0.001<rms<0.8
        if mode=='join':
            assert '第 2 / 2 段' in ''.join(logs)
            assert bytes(2*(22050*220//1000)) in samples.tobytes()
        print('frames',len(samples),'rms',round(rms,5),'peak',max(map(abs,samples)))
for mode in sys.argv[1:] or ['bad','badAudio','cancel','manual']:
    with tempfile.TemporaryDirectory() as work:run(Path(work),mode)
