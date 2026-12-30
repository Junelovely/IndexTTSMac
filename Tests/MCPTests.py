"""External stdio/SDK integration. No real settings or audio input required."""
import concurrent.futures, fcntl, hashlib, json, os, select, subprocess, sys, tempfile, time
from pathlib import Path

APP = Path('IndexTTSMac.app/Contents/MacOS/IndexTTSMac').resolve()
MODEL = Path.home()/'Library/Application Support/IndexTTSMac/Models/standard'
ctl = Path(sys.argv[1]).resolve()
live = []
def control(*args):
    return subprocess.check_output([ctl,*args],env=env,text=True,timeout=90).strip()

def until(predicate, timeout=15):
    start=time.monotonic()
    while time.monotonic()-start < timeout:
        result=predicate()
        if result: return result
        time.sleep(.06)
    raise TimeoutError()

def available():
    with open(runtime/'model.lock','a') as lock:
        try: fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError: return False
        return True

def children(pid):
    out=subprocess.run(['pgrep','-P',str(pid)],capture_output=True,text=True)
    return [int(s) for s in out.stdout.split()]

def alive(pid):
    try: os.kill(pid,0)
    except ProcessLookupError: return False
    return True

class Client:
    def __init__(self,path=APP):
        self.p=subprocess.Popen(path if isinstance(path,list) else [path,'--mcp'],env=env,stdin=subprocess.PIPE,stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL,bufsize=0)
        live.append(self)
        self.seq=0
        self.send('initialize',dict(protocolVersion="2025-06-18",capabilities={},clientInfo=dict(name="test",version="1")))
        assert self.read()['result']['protocolVersion']=='2025-06-18'
        self.send('notifications/initialized',{},False)
    def write(self,data):
        buf=memoryview(data+b'\n')
        while buf: buf=buf[self.p.stdin.write(buf):]
    def send(self,method,params,response=True):
        obj=dict(jsonrpc='2.0',method=method,params=params)
        if response:
            self.seq+=1
            obj["id"]=self.seq
        self.write(json.dumps(obj,ensure_ascii=False).encode())
        return self.seq
    def read(self,seconds=70):
        assert select.select([self.p.stdout],[],[],seconds)[0], 'response timeout'
        raw=self.p.stdout.readline(131074)
        assert raw.endswith(b'\n') and len(raw)<=131073 and b'fixture.wav' not in raw and b'NotShared' not in raw
        obj=json.loads(raw)
        assert obj['jsonrpc']=='2.0'
        return obj
    def call(self,name,**args):
        n=self.send("tools/call",dict(name=name,arguments=args))
        reply=self.read()
        assert reply['id']==n
        result=reply['result']
        assert type(result["isError"]) is bool
        self.rpc_error=result["isError"]
        assert json.loads(result['content'][0]['text'])==result['structuredContent']
        return result['structuredContent']
    def synth(self,**args):
        return self.call("synthesize",**(dict(voice_id=voice,text="早上好。",seed="478",wait_seconds=0)|args))
    def job(self,jid): return self.call("get_job",job_id=jid)
    def cancel(self,jid): return self.call("cancel_job",job_id=jid)
    def finish(self,jid,timeout=40):
        return until(lambda:(j if (j:=self.job(jid))['status'] in ['cancelled','failed','completed','partial'] else None),timeout)
    def stop(self,kill=False):
        if self.p.poll() is None:
            if kill: self.p.kill()
            else: self.p.stdin.close()
            self.p.wait(timeout=8)
        live.remove(self)

def run():
    global voice
    a=Client()
    assert not a.call("health")['enabled']
    assert a.call("list_voices")['error']=='DISABLED'
    assert a.call("synthesize",text="测试")['error']=='DISABLED'
    print("PASS headless MCP process",control("dock",str(a.p.pid)),"default disabled")
    for raw,expected in [(b'{',-32700),(b'x'*131073,-32700),(b'[]',-32600)]:
        a.write(raw)
        assert a.read()['error']['code']==expected
    a.send("tools/call",dict(name="other"))
    assert a.read()['error']['code']==-32602
    voice=control('grant')
    assert len(a.call("list_voices")["voices"])==1
    assert a.synth(voice_id="../audio")['error']=='VOICE_UNAUTHORIZED'
    for kwargs in [dict(seed=123),dict(seed="18446744073709551616"),dict(seed="-2"),dict(wait_seconds=True),
                   dict(gap_ms=1.1),dict(strength=False),dict(text="。！"),dict(text="啊"*12001),dict(mood="none"),
                   dict(levels=[0]*7),dict(levels=[1]*8,mood="warm"),dict(levels=[2]*8),dict(voice="/tmp/voice.wav"),
                   dict(output="/tmp/test.wav"),dict(model="/tmp"),dict(parameters={})]:
        assert a.synth(**kwargs)['error']=='INVALID_ARGUMENT'
    for lines in [["一"],["二"]*17,["一","甲"*121],["一","二\n三"]]:
        assert a.call("batch_synthesize",voice_id=voice,lines=lines)['error']=='INVALID_ARGUMENT'
    assert not a.call('health')['preflight']
    failed=a.synth(wait_seconds=10)
    assert failed['error']=='MODEL_INVALID' and a.rpc_error
    late=a.cancel(failed["job_id"])
    assert a.rpc_error and late["error"]=="MODEL_INVALID" and late["cancel_error"]=="JOB_FINISHED" and not late["cancel_accepted"]
    model.parent.mkdir(exist_ok=True,parents=True)
    model.symlink_to(MODEL,target_is_directory=True)
    assert a.call("health")['preflight']
    print("PASS framing, oversized, invalid input, unauthorized ID, hidden library voice, missing model")
    print(control("conflict"))
    print(control("timeout"))
    print(control("race"))
    b=Client()
    with open(runtime/'model.lock','a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        lines=dict(name="synthesize",arguments=dict(voice_id=voice,text="后台任务",wait_seconds=30))
        token=a.send("tools/call",lines)
        assert a.call("health")['busy']
        a.send("notifications/cancelled",dict(requestId=token),False)
        until(lambda:not list(runtime.glob("slot-*.json")))
        def submit(c): return [c.synth() for _ in range(3)]
        with concurrent.futures.ThreadPoolExecutor(2) as pool: groups=list(pool.map(submit,[a,b]))
        ids=[[x['job_id'] for x in group if 'job_id' in x] for group in groups]
        assert sum(map(len,ids))==4 and all(1<=len(q)<=3 for q in ids)
        assert all(x.get('error')=='ENGINE_BUSY' for g in groups for x in g if 'job_id' not in x)
        assert b.cancel(ids[0][0])['error']=='JOB_NOT_FOUND' and b.rpc_error
        assert a.job(ids[1][0])['error']=='JOB_NOT_FOUND' and a.rpc_error
        assert a.cancel("unknown")['error']=='JOB_NOT_FOUND' and a.rpc_error
        for c,g in zip([a,b],ids):
            for jid in g:
                accepted=c.cancel(jid)
                assert accepted["status"]=="cancelled" and accepted["error"]=="JOB_CANCELLED"
                assert accepted["cancel_accepted"] and not c.rpc_error
                assert c.job(jid)["error"]=="JOB_CANCELLED" and c.rpc_error
                assert c.cancel(jid)["cancel_error"]=="JOB_FINISHED" and c.rpc_error
        print("PASS raw isError queued cancel=false, cancelled get=true, terminal retry/unknown/foreign/failed=true")
        q=[a.synth() for _ in range(4)]
        assert all(x['status']=='queued' for x in q[:3]) and q[3]['error']=='ENGINE_BUSY'
        for x in q[:3]: a.cancel(x['job_id'])
        print('PASS notification cancellation, concurrent admission 4/6, local cap 3, session isolation')
        if '--timeout' in sys.argv:
            start=time.monotonic()
            q=a.call("synthesize",voice_id=voice,text="超时")
            waited=time.monotonic()-start
            assert q['status']=='queued' and 29.9<=waited<32
            assert a.finish(q['job_id'])['error']=='ENGINE_BUSY'
            elapsed=time.monotonic()-start
            assert 59.9<=elapsed<63
            print("PASS default wait and queued expiry",round(waited,2),round(elapsed,2))
    t=a.synth(levels=[0,.2,0,0,0,0,0,.5],text="测试语音。\n第二段。",seed="18446744073709551615")
    until(lambda:a.job(t['job_id'])['status']=='generating')
    print(control("busy"))
    claim=b.synth()
    assert b.job(claim['job_id'])['status']=='queued' and len(children(a.p.pid))==1 and not children(b.p.pid)
    busy=root/"empty.json"
    busy.write_text(json.dumps(dict(model=model.as_uri())))
    cli=subprocess.run([APP,'--job',busy],capture_output=True,env=env,timeout=5)
    assert cli.returncode==75 and cli.stdout==b'@busy\n'
    control('interrupt',t['job_id'])
    assert a.finish(t['job_id'])['error']=='JOB_CANCELLED'
    assert b.finish(claim['job_id'])['status']=='completed'
    late=b.cancel(claim["job_id"])
    assert b.rpc_error and late["status"]=="completed" and late["cancel_error"]=="JOB_FINISHED"
    print("PASS GUI+2 clients+CLI exclusion, GUI owner cancellation, next real worker succeeds, late cancel rejects completed")
    for command in ["disable","revoke","expiry"]:
        token=control('temporary','1.5' if command=='expiry' else '7200')
        t=a.synth(voice_id=token)
        until(lambda:not available())
        if command=="disable": control(command)
        if command=="revoke": control(command,token)
        assert a.finish(t['job_id'])['error']=='AUTH_REVOKED'
        assert a.synth(voice_id=token)['error'] in ('DISABLED','VOICE_UNAUTHORIZED')
        if command=="disable": control("enable")
        print("PASS active cancellation and future rejection",command)
    t=a.synth()
    until(lambda:not available())
    kid=children(a.p.pid)[0]
    start=time.monotonic()
    a.stop(kill=True)
    until(lambda:not alive(kid) and available(),5)
    print("PASS SIGKILL server worker gone and model unlocked seconds",round(time.monotonic()-start,3))
    # Keep stdin open after killing a disposable host. Parent identity must
    # independently stop the service and worker even with a leaked writer.
    bridge = [sys.executable,"-c","import subprocess,sys; subprocess.run([sys.argv[1], '--mcp'])",str(APP)]
    host = Client(bridge)
    service = until(lambda:children(host.p.pid))[0]
    host.synth()
    until(lambda:not available())
    kid=children(service)[0]
    host.stop(kill=True)
    until(lambda:not alive(service) and not alive(kid) and available(),5)
    host.p.stdin.close()
    print("PASS host death despite open stdin, service and worker exit")
    c=Client()
    t=c.synth()
    until(lambda:not available())
    kid=children(c.p.pid)[0]
    accepted=c.cancel(t['job_id'])
    assert accepted["cancel_accepted"] and not c.rpc_error and accepted["status"]=="cancelling"
    assert accepted["error"]=="JOB_CANCELLED"
    assert c.finish(t['job_id'])['status']=='cancelled' and c.rpc_error
    until(lambda:not alive(kid) and available(),5)
    print("PASS raw running cancel_job isError=false, cancelled get=true, stale reservation reclaimed")
    text="2026年12月30日，气温25.6度。"*5
    before=set((support/"MCPOutputs").iterdir())
    empty=b.call("batch_synthesize",voice_id=voice,lines=[text,text],wait_seconds=60)
    assert b.rpc_error and empty["status"]=="failed" and empty["completed"]==0
    assert all(row["error"]=="TOKEN_LIMIT" for row in empty["items"])
    assert "manifest" not in empty and set((support/"MCPOutputs").iterdir())==before
    assert not (support/"MCPOutputs"/empty["job_id"]).exists()
    print("PASS real all TOKEN_LIMIT batch failed without output directory")
    t=b.call("batch_synthesize",voice_id=voice,lines=["早上好。",text,"请进。"],wait_seconds=60)
    assert t['status']=='partial' and t['items'][1]['error']=='TOKEN_LIMIT',t['status']
    manifest=Path(t['manifest'])
    assert json.loads(manifest.read_bytes())['status']=='partial'
    for item in t['items'][::2]:
        wav=Path(item["path"]).read_bytes()
        assert hashlib.sha256(wav).hexdigest()==item["sha256"] and item["duration"]>0
    print("PASS automatic seed, real batch partial + 2 atomic WAV hashes and manifest")
    assert len(list(runtime.glob("*.wav")))>=1
    switching=b.synth(text="正在合成的消息。\n下一段继续。")
    until(lambda:b.job(switching["job_id"])["status"]=="generating")
    control("project")
    stopped=b.finish(switching["job_id"])
    assert stopped["status"]=="cancelled" and stopped["error"]=="AUTH_REVOKED" and b.rpc_error
    assert not any((base/switching["job_id"]).exists() for base in [root/"project",support/"MCPOutputs"])
    assert manifest.exists() and all(Path(i["path"]).exists() for i in t["items"][::2])
    print("PASS real output switch during generation cancelled AUTH_REVOKED, no new audio, earlier files retained")
    t=c.call("batch_synthesize",voice_id=voice,lines=["请进。","让我们一起开始。","最后一条。"],wait_seconds=0)
    def first():
        j=c.job(t['job_id'])
        return j if j['completed']==1 else None
    j=until(first,30)
    item=Path(j['items'][0]['path'])
    assert item.is_relative_to(root/'project')
    kid=children(c.p.pid)[0]
    c.stop()
    until(lambda:not alive(kid) and available(),5)
    assert item.exists() and json.loads(Path(j['manifest']).read_bytes())['status']=='cancelled'
    unknown=manifest.parent/"user-file"
    unknown.write_text("mine")
    control("rotate")
    assert unknown.read_text()=="mine" and item.exists() and not manifest.exists()
    print("PASS EOF mid-batch stops worker and retains project output, managed expiry spares unknown files")
    b.stop()
    assert not list(runtime.glob("work-*")) and not list(runtime.glob("slot-*.json"))
    assert not list((support/"StudioV2/History").glob("*"))
    for f in list(support.rglob("manifest.json"))+list(runtime.rglob("*.json")):
        data=f.read_text()
        assert "早上好" not in data and "fixture.wav" not in data and "气温" not in data
    print("PASS privacy, no history, runtime cleanup")
    assert json.loads((runtime/"policy.json").read_text())["enabled"]
    print(control("gui"))
    subprocess.run([sys.executable,"Tests/MCPSDK.py",APP],env=env,check=True,timeout=100)
    if "--full" in sys.argv:
        full=Path(sys.argv[sys.argv.index('--full')+1]).resolve()
        model.unlink()
        d=Client(full)
        assert d.call("health")['preflight'] and d.call("health")['enabled']
        assert d.synth(wait_seconds=40)['status']=='completed'
        d.stop()
        print("PASS isolated Full embedded model, Lite grant sharing and synthesis without external model")
    print("PASS complete")

with tempfile.TemporaryDirectory(prefix="mcp-test-",dir=ctl.parent) as folder:
    root=Path(folder).resolve()
    (root/".mcp-test").touch()
    support=root/"Library/Application Support/IndexTTSMac"
    runtime=support/"mcp-runtime"
    model=support/"Models/standard"
    env={**os.environ,"HOME":str(root),"CFFIXED_USER_HOME":str(root),"INDEXTTS_ISOLATED_HOME":str(root),"TMPDIR":str(root)}
    subprocess.run(["say","-v","Tingting","-o",root/"ref.aiff","清晨，阳光洒进窗户。打开一本书，让我们一起听听今天的故事。"],check=True)
    subprocess.run(["afconvert","-f","WAVE","-d","LEI16@44100","-c","1",root/"ref.aiff",root/"fixture.wav"],check=True)
    try: run()
    finally:
        for c in list(live): c.stop()
