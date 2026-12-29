"""Check, install and verify IndexTTS 2.0 for Mac without UI automation."""

import argparse
import json
import os
import platform
import plistlib
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APPS = Path.home() / "Applications"
MODEL = Path.home() / "Library/Application Support/IndexTTSMac/Models/standard"
BUNDLE = {"Lite": "local.indexttsmac.studio.lite", "Full": "local.indexttsmac.studio.embedded"}


def report(state, **fields):
    print(json.dumps(dict(status=state, **fields), ensure_ascii=False), flush=True)


def available(*cmd):
    try:
        return (
            subprocess.run(
                cmd, check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=40
            ).returncode
            == 0
        )
    except (OSError, subprocess.TimeoutExpired):
        return False


def requirements():
    missing = []
    if platform.machine() != "arm64" or int(platform.mac_ver()[0].split(".")[0] or 0) < 14:
        missing.append("macOS 14+ / arm64")
    if not available("/usr/bin/xcode-select", "-p") or not available(
        "/usr/bin/xcodebuild", "-version"
    ):
        missing.append("Xcode")
    elif not available("/usr/bin/xcrun", "metal", "--version"):
        missing.append("Metal Toolchain")
    if sys.version_info < (3, 9):  # noqa: UP036 - diagnose an older system Python
        missing.append("Python 3.9+")
    return missing


def names():
    return [
        row.split()[1]
        for group in ("main", "converted")
        for row in (ROOT / (group + ".sha256")).read_text().splitlines()
        if row.strip()
    ]


def inspect_app(app, edition):
    if app.is_symlink() or not app.is_dir():
        raise ValueError("应用目录不存在或为符号链接")
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    exe = app / "Contents/MacOS/IndexTTSMac"
    if (
        info.get("CFBundleIdentifier") != BUNDLE[edition]
        or info.get("CFBundleExecutable") != "IndexTTSMac"
        or not exe.is_file()
        or exe.is_symlink()
        or not available("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
    ):
        raise ValueError("应用标识、可执行文件或签名校验失败。原文件未被替换。")
    return exe


def prepare(folder):
    with tempfile.TemporaryDirectory(prefix="indextts-prepare-") as tmp:
        work = Path(tmp)
        for src in (
            ROOT / "main.sha256",
            ROOT / "converted.sha256",
            ROOT / "Resources/ModelPlan.json",
        ):
            shutil.copyfile(src, work / src.name)
        tool = work / "prepare"
        sources = [
            ROOT / "Sources" / (x + ".swift")
            for x in ("Script", "Jobs", "ModelAssets", "ModelTransfer")
        ]
        subprocess.run(
            [
                "/usr/bin/xcrun",
                "swiftc",
                "-O",
                *sources,
                ROOT / "Installer/PrepareModels.swift",
                "-o",
                tool,
            ],
            check=True,
        )
        subprocess.run([tool, work, folder], check=True)


def verify(exe, folder):
    with tempfile.TemporaryDirectory(prefix="indextts-check-") as tmp:
        job = Path(tmp) / "check.json"
        job.write_text(
            json.dumps({"model": folder.as_uri(), "script": "", "strength": 1, "gap": 220})
        )
        result = subprocess.run(
            [exe, "--job", job], check=False, stdout=subprocess.PIPE, text=True, timeout=240
        )
        if result.returncode or "@model.ok" not in result.stdout.splitlines():
            raise ValueError("模型或 Metal 校验失败。" + result.stdout[-240:])


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("action", choices=["check", "install", "verify"], nargs="?", default="check")
    p.add_argument("--edition", choices=["Full", "Lite"], default="Lite")
    p.add_argument("--destination", type=Path, default=APPS)
    p.add_argument("--model", type=Path, default=MODEL)
    p.add_argument(
        "--authorized", action="store_true", help="用户已确认引擎获取、编译和本机使用权限"
    )
    source = p.add_mutually_exclusive_group()
    source.add_argument("--upstream", action="store_true")
    source.add_argument("--engine", type=Path)
    p.add_argument("--download-model", action="store_true", help="允许从 Hugging Face 补齐权重")
    p.add_argument("--open", action="store_true")
    a = p.parse_args()
    dest = a.destination.expanduser().resolve()
    model = a.model.expanduser().resolve()
    full = a.edition == "Full"
    app = dest / ("IndexTTSMac " + a.edition + ".app")
    if full and not os.path.lexists(app) and (dest / "IndexTTSMac 一体版.app").is_dir():
        app = dest / "IndexTTSMac 一体版.app"
    exists = os.path.lexists(app)
    embedded = app / "Contents/Resources/Models/standard"
    folder = embedded if full and exists else model
    expected = names()
    if len(set(expected)) != 11:
        raise ValueError("仓库内的模型清单不完整")
    missing = [name for name in expected if not (folder / name).is_file()]
    if a.action == "check":
        gaps = requirements()
        parent = next(x for x in [dest, *dest.parents] if x.exists())
        ram = int(subprocess.check_output(["/usr/sbin/sysctl", "-n", "hw.memsize"])) // 2**30
        report(
            "CHECK",
            edition=a.edition,
            requirements_missing=gaps,
            memory_GiB=ram,
            free_GB=round(shutil.disk_usage(parent).free / 1e9, 1),
            app=str(app),
            installed=exists,
            model=str(folder),
            files_found=len(expected) - len(missing),
            files_missing=missing,
            other_apps=[
                str(x)
                for path in dict.fromkeys((dest, Path("/Applications")))
                for x in path.glob("IndexTTSMac*.app")
                if x != app
            ],
        )
        return 0
    if a.action == "install":
        if exists and missing and a.download_model and not full:
            inspect_app(app, a.edition)
        if not exists:
            if not a.authorized or not (a.engine or a.upstream):
                raise ValueError("需要用户确认引擎使用权限并指定来源，尚未开始安装")
            if a.engine and not a.engine.expanduser().is_file():
                raise ValueError("指定的引擎源码包不存在")
        if not exists or (missing and a.download_model and not full):
            gaps = requirements()
            if gaps:
                raise ValueError("环境缺少 " + ", ".join(gaps))
        if full and not exists and missing and not a.download_model:
            raise ValueError("Full 需要完整模型。请指定已有模型目录或先准备模型")
        if full and not exists and missing and a.download_model:
            parent = next(x for x in [dest, *dest.parents] if x.exists())
            if shutil.disk_usage(parent).free < 12_000_000_000:
                raise ValueError("Full 构建需要至少 12 GB 空间，模型准备另计")
            prepare(model)
        if not exists:
            args = [
                sys.executable,
                "-I",
                "-B",
                ROOT / "Installer/install.py",
                a.edition,
                "--authorized",
                "--destination",
                dest,
                "--model",
                model,
            ]
            args += ["--engine", a.engine.expanduser().resolve()] if a.engine else ["--upstream"]
            subprocess.run(args, check=True)
        if not full and missing and a.download_model:
            prepare(model)
    exe = inspect_app(app, a.edition)
    folder = embedded if full else model
    if not all((folder / name).is_file() for name in expected):
        report("MODEL_REQUIRED", app=str(app), model=str(folder))
        return 2
    verify(exe, folder)
    if a.open:
        subprocess.run(["/usr/bin/open", app], check=True)
    report(
        "VERIFIED",
        edition=a.edition,
        app=str(app),
        model=str(folder),
        files=len(expected),
        requested_open=a.open,
        custom_lite_directory=not full and model != MODEL.resolve(),
    )
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.SubprocessError, plistlib.InvalidFileException) as err:
        report("ERROR", message=str(err))
        sys.exit(1)
