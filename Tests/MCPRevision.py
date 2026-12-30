"""macOS. No model required. All fixtures and helper processes use temporary homes."""
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import uuid
import wave

ROOT = Path(__file__).resolve().parents[1]


def stop_confirmed(child):
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline:
        pid, status = os.waitpid(child.pid, os.WUNTRACED | os.WNOHANG)
        if pid:
            assert os.WIFSTOPPED(status), "did not hit live transaction"
            return
        time.sleep(.001)
    raise AssertionError("SIGSTOP timeout")


def scenario(exe, name):
    home = exe.parent / name
    home.mkdir(mode=0o700)
    (home / ".mcp-test").touch()
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), INDEXTTS_ISOLATED_HOME=str(home))
    runtime = home / "Library/Application Support/IndexTTSMac/mcp-runtime"
    policy = runtime / "policy.json"

    def run(op):
        subprocess.run([exe, op], check=True, env=env, timeout=20)

    def voices():
        return json.loads(policy.read_bytes())["voices"]

    def interrupt(child, op):
        try:
            if op == "many":
                deadline = time.monotonic() + 6
                while time.monotonic() < deadline and child.poll() is None:
                    if any(runtime.glob("[0-9A-F]*.wav")):
                        try:
                            if any(4096 < f.stat().st_size < size for f in runtime.glob(".ref-*.wav")):
                                child.send_signal(signal.SIGSTOP)
                                break
                        except FileNotFoundError:
                            pass
                else:
                    raise AssertionError(f"missed real encoding window, process status {child.poll()}")
            stop_confirmed(child)
            if op == "many":
                staged = list(runtime.glob(".ref-*.wav"))
                pending = list(runtime.glob("[0-9A-F]*.wav"))
                assert not voices() and pending and len(staged)==1 and 4096 < staged[0].stat().st_size < size
                assert len(list((runtime / "reference-intents").glob("*.json"))) >= 2
                print("hit live import, unregistered",len(pending),"hidden bytes",staged[0].stat().st_size)
                run("maintain")
                assert all(f.exists() for f in pending+staged)
                if name=="resume":
                    child.send_signal(signal.SIGCONT)
                    assert child.wait(timeout=5)==0
                    run("maintain")
                    run("live")
                    assert len(voices())==3 and len(list(runtime.glob("*.wav")))==3
                    print("PASS concurrent maintenance then resume, 3 valid grants")
                    return
            elif op=="commit":
                assert len(voices())==1 and len(list(runtime.glob("*.wav")))==1
                assert any((runtime / "reference-intents").glob("*.json"))
            else:
                assert len(voices())==(2 if op=="retire" else 0)
                assert len(list(runtime.glob("*.wav")))==len(voices())+1
                assert any((runtime / "reference-intents").glob("*.json"))
            child.kill()
            assert child.wait(timeout=3)==-signal.SIGKILL
        finally:
            if child.poll() is None:
                child.kill()
                child.wait(timeout=3)

    size = 15*192000*4
    with wave.open(str(home / "fixture.wav"), "wb") as w:
        if name in ("kill","resume"):
            w.setparams((2,2,192000,0,"NONE","NONE"))
            w.writeframes(b"\x01"*size)
        else:
            w.setparams((1,2,22050,0,"NONE","NONE"))
            w.writeframes(b"\x01"*44100)
    if name=="boundary":
        run("boundary")
    elif name=="commit":
        interrupt(subprocess.Popen([exe,"commit"],env=env),"commit")
        run("maintain")
        run("live")
        assert len(voices())==1 and len(list(runtime.glob("*.wav")))==1
        assert not any((runtime / "reference-intents").glob("*.json"))
        print("PASS SIGKILL after registration, grant retained and obsolete intent retired")
    elif name=="legacy":
        run("legacy")
        run("live")
        time.sleep(.7)
        interrupt(subprocess.Popen([exe,"expire"],env=env),"expire")
        run("maintain")
        assert not voices() and not list(runtime.glob("*.wav"))
        print("PASS v1 grant, interrupted expiry, SIGKILL then fresh maintenance")
    else:
        interrupt(subprocess.Popen([exe,"many"],env=env),"many")
        if name=="resume":
            interrupt(subprocess.Popen([exe,"retire"],env=env),"retire")
            run("maintain")
            run("live")
            assert len(voices())==2 and len(list(runtime.glob("*.wav")))==2
            print("PASS interrupted revocation after commit, 2 active grants intact")
            return
        owned = set(runtime.glob("*.wav"))
        original = policy.read_bytes()
        policy.write_bytes(b"{")
        run("maintain")
        assert set(runtime.glob("*.wav"))==owned
        policy.write_bytes(original)
        foreign = [runtime / (str(uuid.uuid4()).upper()+".wav"), runtime / (".ref-"+str(uuid.uuid4()).upper()+".wav")]
        for f in foreign:
            f.write_bytes(b"external")
        # Also replace one owned inode at its exact name. Never delete a substitute.
        replace = next(runtime.glob("[0-9A-F]*.wav"))
        swap = home / "swap"
        swap.write_bytes(b"external")
        swap.replace(replace)
        foreign.append(replace)
        run("maintain")
        run("maintain")
        assert set(runtime.glob("*.wav"))==set(foreign) and all(f.read_bytes()==b"external" for f in foreign)
        print("PASS SIGKILL mid-write, corrupt policy defers cleanup, valid policy reclaims hidden audio, 3 foreign files intact")


if __name__=="__main__":
    if not __debug__:
        raise SystemExit("run without -O")
    with tempfile.TemporaryDirectory() as temp:
        binary = Path(temp).resolve() / "revision"
        sources = "Script Jobs Studio Series WaveJoin Worker Audio Vault Recorder Actions MCPStore MCPJobs".split()
        subprocess.run(["swiftc","-D","MCP_TESTS",*["Sources/"+s+".swift" for s in sources],
                        "Tests/MCPRevision.swift","-o",binary],cwd=ROOT,check=True)
        for case in ("kill","resume","commit","legacy","boundary"):
            scenario(binary,case)
