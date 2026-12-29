"""Offline transfer tests. Use a new client process to prove restart resume."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import hashlib, tempfile, threading, time, subprocess, sys

data=bytes(i%251 for i in range(1310720))
requests=[]
class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    def do_GET(self):
        r = self.headers.get('Range')
        requests.append((self.path,r))
        start=int(r[6:-1]) if r and self.path!='/ignore' else 0
        self.send_response(206 if start else 200)
        if start:
            pos=start+1 if self.path=='/wrong' else start
            self.send_header('Content-Range',f'bytes {pos}-{len(data)-1}/{len(data)}')
        self.send_header('Content-Length',str(len(data)-start))
        self.end_headers()
        try:
            payload=data if self.path!='/corrupt' else bytes(len(data))
            for i in range(start,len(data),16384):
                self.wfile.write(payload[i:i+16384])
                if self.path=='/pause':time.sleep(0.015)
        except (BrokenPipeError,ConnectionResetError): pass

with ThreadingHTTPServer(('127.0.0.1',0),Handler) as srv, tempfile.TemporaryDirectory() as temp:
    threading.Thread(target=srv.serve_forever,daemon=True).start()
    root=Path(temp)
    endpoint='http://127.0.0.1:'+str(srv.server_port)
    def run(mode):
        subprocess.run([sys.argv[1],root,endpoint,mode],check=True,timeout=15)
    part=root/'.IndexTTSMac-Downloads'/(hashlib.sha256(data).hexdigest()+'.part')
    target=root/'file'
    run('pause')
    offset=part.stat().st_size
    run('wrong')
    assert part.stat().st_size==offset and not target.exists()
    run('resume')
    assert requests[-1]==('/resume',f'bytes={offset}-') and len(requests)==3
    target.unlink()
    part.parent.mkdir(exist_ok=True)
    part.write_bytes(data[:1234])
    run('ignore')
    assert requests[-1]==('/ignore','bytes=1234-')
    target.unlink()
    run('corrupt')
    assert not target.exists()
    other=root/'unrelated'
    other.write_bytes(b'not a download')
    part.symlink_to(other)
    run('symlink')
    part.unlink()
    target.write_bytes(b'existing')
    run('conflict')
    assert other.read_bytes()==b'not a download' and target.read_bytes()==b'existing'
    assert len(requests)==5
    srv.shutdown()
