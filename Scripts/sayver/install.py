"""Install the local collector and CLI. Scheduling is an explicit step after consent."""

from __future__ import annotations

import os
import plistlib
import shutil
import subprocess
import sys
from pathlib import Path

BASE = Path.home()
ROOT = BASE / "Library/Application Support/PersonOS"
PYTHON = ROOT / "Runtime/kristal-0.2.3/bin/python"
BIN = BASE / ".local/share/personos-sayver"
CLI = BASE / ".local/bin/personos-sayver"
LABEL = "com.personos.sayver.sync"
PLIST = BASE / "Library/LaunchAgents" / (LABEL + ".plist")
DOMAIN = "gui/" + str(os.getuid())


def install_settings(src, state):
    source = src.parents[1] / "Mac/App/SayverSyncSettings.swift"
    app = state / "Sayver 同步设置.app"
    contents = app / "Contents"
    binary = contents / "MacOS/SayverSettings"
    binary.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    tmp = binary.with_suffix(".new")
    subprocess.run(
        [
            "xcrun",
            "swiftc",
            "-parse-as-library",
            "-swift-version",
            "5",
            "-D",
            "SAYVER_STANDALONE",
            "-target",
            os.uname().machine + "-apple-macosx14.0",
            source,
            "-o",
            tmp,
        ],
        check=True,
    )
    tmp.replace(binary)
    info = dict(
        CFBundleName="Sayver 同步设置",
        CFBundleExecutable=binary.name,
        CFBundleDevelopmentRegion="en",
        CFBundleVersion="1",
        CFBundleIdentifier="com.personos.sayver.settings",
        CFBundlePackageType="APPL",
        CFBundleShortVersionString="1.0",
        LSMinimumSystemVersion="14.0",
        NSPrincipalClass="NSApplication",
    )
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    subprocess.run(
        [sys.executable, "-IB", src.parents[1] / "Scripts/mac-localizations.py",
         "--target", "sayver", "--output", contents / "Resources"],
        check=True,
    )
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", app], check=True)


def install():
    subprocess.run([PYTHON, "-IB", "-c", "import kristal"], check=True)
    BIN.mkdir(parents=True, mode=0o700, exist_ok=True)
    CLI.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
    state = ROOT / "SayverSync"
    state.mkdir(parents=True, mode=0o700, exist_ok=True)
    src = Path(__file__).resolve().parent
    install_settings(src, state)
    if not (BIN / "vault-mcp").exists():
        subprocess.run(
            ["swiftc", "-parse-as-library", src / "Vault.swift", "-o", BIN / "vault-mcp"], check=True
        )
    for name in (
        "channels.py",
        "reconcile.py",
        "memory_sync.py",
        "playback.py",
        "search.py",
        "collect.py",
        "mcp.py",
        "main.py",
        "project.py",
        "publish.py",
        "view.py",
        "install.py",
        "view.js",
        "view.css",
        "index.html",
    ):
        dest = (BIN if name.endswith(".py") else state) / name
        if (src / name).resolve() != dest.resolve():
            tmp = dest.with_suffix(".new")
            shutil.copyfile(src / name, tmp)
            tmp.replace(dest)
    CLI.write_text("""#!/bin/sh
set -eu
umask 077
cd "$HOME/.local/share/personos-sayver"
case "${1-}" in
    start|stop) exec /usr/bin/python3 -IB install.py "$1" ;;
    *) exec "$HOME/Library/Application Support/PersonOS/Runtime/kristal-0.2.3/bin/python" -IB main.py "$@" ;;
esac
""")
    CLI.chmod(0o700)


def schedule(enable):
    key = DOMAIN + "/" + LABEL
    if subprocess.run(["launchctl", "print", key], check=False, capture_output=True).returncode == 0:
        if enable:
            return
        subprocess.run(["launchctl", "bootout", key], check=True)
    if not enable:
        PLIST.unlink(missing_ok=True)
        return
    PLIST.parent.mkdir(parents=True, exist_ok=True)
    job = dict(
        Label=LABEL,
        ProgramArguments=[str(PYTHON), "-IB", str(BIN / "main.py"), "sync"],
        StartInterval=900,
        RunAtLoad=True,
        ProcessType="Background",
        Umask=0o077,
        StandardOutPath="/dev/null",
        StandardErrorPath="/dev/null",
    )
    PLIST.write_bytes(plistlib.dumps(job))
    subprocess.run(["launchctl", "bootstrap", DOMAIN, PLIST], check=True)


if __name__ == "__main__":
    os.umask(0o077)
    if sys.argv[1:] in (["start"], ["stop"]):
        schedule(sys.argv[1] == "start")
    elif len(sys.argv) == 1:
        install()
    else:
        raise SystemExit("Usage: install.py [start|stop]")
