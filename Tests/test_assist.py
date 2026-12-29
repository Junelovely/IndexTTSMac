"""Offline guard checks for the assistant installer. Run with python3 -I -B Tests/test_assist.py."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "Installer/assist.py"


class AssistTests(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.dest = Path(root.name) / "测试 Applications"
        self.folder = Path(root.name) / "模型"

    def invoke(self, code, *args):
        cmd = [
            sys.executable,
            "-I",
            "-B",
            SCRIPT,
            *args,
            "--destination",
            self.dest,
            "--model",
            self.folder,
        ]
        result = subprocess.run(cmd, check=False, capture_output=True, text=True, timeout=110)
        self.assertEqual(result.returncode, code, result.stderr + result.stdout)
        return json.loads(result.stdout.splitlines()[-1])

    def test_check_does_not_create_directories(self):
        info = self.invoke(0, "check")
        self.assertEqual(info["status"], "CHECK")
        self.assertEqual(info["files_found"], 0)
        self.assertEqual(len(info["files_missing"]), 11)
        self.assertFalse(self.dest.exists() or self.folder.exists())

    def test_requires_both_authorization_and_source(self):
        for arg in ("--upstream", "--authorized"):
            info = self.invoke(1, "install", arg)
            self.assertIn("权限", info["message"])
            self.assertFalse(self.dest.exists() or self.folder.exists())

    def test_preserves_conflicting_target(self):
        self.dest.mkdir()
        target = self.dest / "IndexTTSMac Lite.app"
        target.write_text("keep")
        info = self.invoke(1, "install")
        self.assertEqual(info["status"], "ERROR")
        self.assertEqual(target.read_text(), "keep")

    def test_missing_local_source_does_not_trigger_download(self):
        info = self.invoke(1, "install", "--authorized", "--engine", self.dest / "missing.tar.gz")
        self.assertIn("不存在", info["message"])
        self.assertFalse(self.dest.exists() or self.folder.exists())


if __name__ == "__main__":
    unittest.main()
