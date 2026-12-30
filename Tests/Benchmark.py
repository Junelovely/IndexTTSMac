"""Serial, offline, opt-in. Requires an authorized synthetic reference of >=5s."""
import json, os, subprocess, sys, tempfile, time, uuid, wave, hashlib
from pathlib import Path

app = Path(__file__).resolve().parents[1]/'IndexTTSMac.app/Contents/MacOS/IndexTTSMac'
voice = Path(sys.argv[1]).resolve()
model = Path.home()/'Library/Application Support/IndexTTSMac/Models/standard'
short = '早上好。'
multi = short + '\n欢迎收听。'
levels = [0.3,0,0,0,0,0,0,0.35]


def run(name, profile=False, script=short, moods=None, warm=False, sections=False):
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp)
        work = base/'work'
        work.mkdir(mode=0o700)
        output = work/'final.wav'
        job = dict(model=model.as_uri(),voice=voice.as_uri(),voiceSpan=dict(start=0,end=5),
                   strength=1,gap=220,seed=479 if warm else 478,output=output.as_uri(),
                   script=script,profile=profile)
        if warm:
            job['levels'] = levels
        if moods or sections:
            key = str(uuid.uuid4()).upper()
            shelf = base/key
            shelf.mkdir(mode=0o700)
            job['series'] = dict(id=key,moods=moods or [],random=False)
        request = work/'job.json'
        request.write_text(json.dumps(job))
        start = time.monotonic()
        p = subprocess.Popen([app,'--job',request],stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
        lines, ready = [], []
        for line in p.stdout:
            if line.startswith('@ready '):
                ready.append(round(time.monotonic()-start,3))
            lines.append(line.strip())
        code = p.wait()
        elapsed = round(time.monotonic()-start,3)
        assert code == 0, (name,code)
        metrics = [line for line in lines if line.startswith('诊断 ')]
        assert bool(metrics) == profile
        assert lines.count('@model.begin') == lines.count('提取参考音色') == 1
        paths = [shelf/f'{i}.wav' for i in range(len(moods))] if moods else [output]
        if moods or sections:
            assert len(ready)==(len(moods) if moods else 2)
        frames, hashes = [], []
        for path in paths:
            with wave.open(str(path)) as w:
                assert (w.getnchannels(), w.getframerate(),w.getsampwidth()) == (1,22050,2)
                frames.append(w.getnframes())
                hashes.append(hashlib.sha256(w.readframes(w.getnframes())).digest())
        print(name,elapsed,'s',frames,'ready',ready,*metrics,flush=True)
        return hashes


if __name__ == '__main__':
    if sys.argv[2] == 'profile':
        run('first-off')
        run('repeat-off')
        run('repeat-on', True)
        run('multi-off',False,multi)
        run('multi-on',True,multi)
    elif sys.argv[2] == 'compare':
        a = run('single-natural')
        b = run('single-warm',warm=True)
        both = run('batch-off',moods=['natural','warm'])
        print('same PCM per version', [x==y for x,y in zip(a+b,both)],flush=True)
        run('batch-on',True,moods=['natural','warm'])
        run('sections-on',True,multi,sections=True)
