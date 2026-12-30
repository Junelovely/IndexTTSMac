"""Negative controls on actual measurements, a private WAV fixture and a stubborn child."""
import copy, ctypes, os, subprocess, sys, tempfile, wave
from pathlib import Path
from P0 import watch, pcm, validate
from P0Summary import check, read, GROUPS, PROBES

def rejects(name, f):
    try:
        f()
    except (ValueError, KeyError, EOFError, wave.Error):
        print('PASS reject',name)
    else:
        raise AssertionError(name)

d = Path(sys.argv[1])
t = Path(sys.argv[2])
rows = read(sorted(d.glob('original*.jsonl')))
probe = read([d/'probe.jsonl'])
base = check(rows,GROUPS,3)
check(probe,PROBES,1,base)
print('PASS actual baseline and probe')
rejects('missing independent process', lambda:check(rows[:-1],GROUPS,3))
rejects('duplicate process',lambda:check(rows+[rows[0]],GROUPS,3))
def mutate(label,group,modify):
    bad = list(rows)
    i = next(i for i,x in enumerate(bad) if x['name']==group and x['on'])
    bad[i] = copy.deepcopy(bad[i])
    modify(bad[i])
    rejects(label,lambda:check(bad,GROUPS,3))
mutate('nonzero status','short',lambda x:x.update(exit=1))
mutate('missing model file','standard',lambda x:x.update(checks=10))
mutate('missing ready','parts',lambda x:x['ready'].pop())
mutate('missing candidate','batch',lambda x:x['items'].pop())
mutate('changed PCM','mixed',lambda x:x['items'][0].update(pcm='0'*64))
mutate('wrong redo seed','redo',lambda x:x.update(seed=482))
mutate('joined data corruption','redo',lambda x:x['joined'].update(frames=3))
mutate('diagnostic truncated','plain',lambda x:x['ms'].pop('vocoder'))
mutate('input mismatch','short',lambda x:x.update(reference='0'*64))
bad = copy.deepcopy(probe)
bad[0]['mlx'].pop()
rejects('missing snapshot',lambda:check(bad,PROBES,1,base))
with tempfile.TemporaryDirectory(dir=t) as folder:
    f = Path(folder)/'file.wav'
    rejects('missing WAV',lambda:pcm(f))
    with wave.open(str(f),'wb') as w:
        w.setparams((1,2,22050,0,'NONE','NONE'))
        w.writeframes(bytes(512))
    rejects('silence',lambda:pcm(f))
    f.write_bytes(f.read_bytes()[:-2])
    rejects('truncated WAV',lambda:pcm(f))
    signal = Path(folder)/'active'
    cmd = [sys.executable,'-c','import os,signal,time,sys;signal.signal(signal.SIGTERM,signal.SIG_IGN);open(sys.argv[1],"w").write(str(os.getpid()));time.sleep(10)',signal]
    sample = ctypes.CDLL(str(t/'monitor.dylib')).snapshot
    rejects('timeout',lambda:watch(cmd,{},sample,.5))
    try:
        os.waitpid(int(signal.read_text()),os.WNOHANG)
    except ChildProcessError:
        print('PASS stubborn child reaped')
    else:
        raise AssertionError('unreaped')
    def critical(pid,buf):
        buf[4] = 4
        return 1
    rejects('critical pressure (simulated)',lambda:watch(['/bin/sleep','4'],{},critical))
