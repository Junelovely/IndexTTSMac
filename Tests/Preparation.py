import contextlib
import hashlib
import io
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import prepare as p

def sha(b):
    return hashlib.sha256(b).hexdigest()

class Preparation(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.src = root/'导入'
        self.src.mkdir()
        target = root/'external'
        target.mkdir()
        (root/'model').symlink_to(target)
        locations = patch.multiple(p, root=root, model=root/'model', cache=root/'cache', yzy=root/'absent')
        locations.start()
        self.addCleanup(locations.stop)
        self.names = ['c%d'%i for i in range(5)]
        for name in self.names:
            (p.model/name).write_bytes(name.encode())
        (root/'converted.sha256').write_text(''.join(f'{sha(n.encode())}  {n}\n' for n in self.names))
        (root/'main.sha256').write_text(f'{sha(b"main")}  main\n')
        (self.src/'main').write_bytes(b'main')

    def test_ready_import_without_tools(self):
        with patch.object(p,'prepare_tools',side_effect=AssertionError), patch.object(p.subprocess,'run',side_effect=AssertionError):
            p.main(['--import',str(self.src)])
            p.main([])
            self.assertEqual((p.model/'main').read_bytes(),b'main')
            self.assertFalse(p.cache.exists())

    def test_resume_one_only(self):
        (p.model/'c2').unlink()
        def fake(name,dest):
            self.assertEqual(name,'c2')
            self.assertEqual(dest.parent.parent.resolve(),p.model.resolve())
            dest.write_bytes(b'c2')
        with patch.object(p,'prepare_tools'),patch.object(p,'run_conversion',side_effect=fake) as convert:
            p.main(['--aux-only'])
            p.main(['--aux-only'])
            self.assertEqual(convert.call_count,1)

    def test_conflict_and_invalid_args(self):
        bad = p.model/'c4'
        bad.write_bytes(b'keep')
        (p.model/'c1').unlink()
        with patch.object(p,'prepare_tools',side_effect=AssertionError):
            with self.assertRaisesRegex(SystemExit,'保留'):
                p.main([])
        self.assertEqual(bad.read_bytes(),b'keep')
        for args in [['--import'],['--import',str(bad)],['--import',str(p.cache)]]:
            with contextlib.redirect_stderr(io.StringIO()) as stream,self.assertRaises(SystemExit):
                p.main(args)
            self.assertIn('已存在的模型目录',stream.getvalue())

    def test_exclusive_publication(self):
        with tempfile.TemporaryDirectory(dir=p.model) as staging:
            src = Path(staging)/'new'
            src.write_bytes(b'other')
            with self.assertRaisesRegex(SystemExit,'保留'):
                p.publish(src,p.model/'c0',sha(b'other'))
        self.assertEqual((p.model/'c0').read_bytes(),b'c0')
        fd = os.open(p.model,os.O_RDONLY|os.O_DIRECTORY)
        try:
            p.fcntl.flock(fd,p.fcntl.LOCK_EX)
            with self.assertRaisesRegex(SystemExit,'已有准备任务'):
                p.main([])
        finally:
            os.close(fd)

    def test_no_yzy_urls(self):
        root = Path(__file__).resolve().parents[1]
        with patch.object(p,'root',root),patch.object(p,'acquire') as get:
            for path,expected in p.manifest('auxiliary').items():
                key = next((k for k in p.urls if k in path), Path(path).name)
                p.raw(key)
                url = 'https://huggingface.co/'+p.urls[key] if key in p.urls else p.base+key
                get.assert_called_with(p.cache/(key+'.raw'),url,expected)
            self.assertEqual(get.call_count,6)

if __name__ == '__main__':
    unittest.main(verbosity=2)
