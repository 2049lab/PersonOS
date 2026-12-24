#!/usr/bin/env python3
"""Build the pinned AgentsView providers without installing a daemon or indexing a home."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

project = Path(__file__).resolve().parents[1]
source = project / "Mac/AgentsView"
cache = project / ".build/AgentsView"
local = project.parent / "personos-context-backend/build"
manifest = json.loads((source / "upstream.json").read_bytes())
commit = manifest["commit"]
default = local / "upstream-sources.noindex/kenn-io--agentsview"


def stage(work):
    upstream = Path(os.environ.get("AGENTSVIEW_SOURCE", default))
    if not upstream.is_dir():
        upstream = cache / "upstream"
        if not (upstream / ".git").is_dir():
            subprocess.run(["git", "init", "-q", upstream], check=True)
        git = ["git", "-C", upstream]
        if subprocess.run([*git, "cat-file", "-e", commit], stderr=subprocess.DEVNULL).returncode:
            subprocess.run([*git, "fetch", "--depth=1", manifest["repository"], commit], check=True, timeout=150)
        subprocess.run([*git, "checkout", "--detach", "-q", commit], check=True)
    for filename, expected in manifest["files"].items():
        content = (upstream / filename).read_bytes()
        if hashlib.sha256(content).hexdigest() != expected:
            sys.exit(f"Unexpected AgentsView source {filename}. Set AGENTSVIEW_SOURCE to checkout {commit}.")
        target = work / filename
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(content)
    subprocess.run(["git", "apply", "--no-index", str(source / "dialogue.patch")], cwd=work, check=True)
    for path in source.iterdir():
        if path.suffix == ".go" or path.name in ("go.mod", "go.sum"):
            shutil.copyfile(path, work / path.name)


def build():
    go = os.environ.get("GO") or shutil.which("go") or str(local / "toolchains.noindex/go/bin/go")
    if not Path(go).is_file():
        sys.exit("Install Go 1.27.3 or newer, or set GO to its executable path.")
    binary = cache / "agentsview-reader"
    digest = hashlib.sha256(Path(__file__).read_bytes())
    digest.update(subprocess.check_output([go, "version"], timeout=20))
    for path in sorted(source.iterdir()):
        if path.is_file():
            digest.update(path.name.encode())
            digest.update(path.read_bytes())
    key = digest.hexdigest()
    stamp = cache / "stamp"
    if not (binary.is_file() and stamp.is_file() and stamp.read_text() == key):
        with tempfile.TemporaryDirectory(dir=cache) as folder:
            work = Path(folder)
            stage(work)
            env = dict(os.environ, GOWORK="off", CGO_ENABLED="1")
            subprocess.run([go, "test", "-mod=readonly", "-trimpath", "."], cwd=work, env=env, check=True)
            subprocess.run([go, "build", "-mod=readonly", "-trimpath", "-ldflags=-s -w", "-o", "reader", "."],
                           cwd=work, env=env, check=True)
            (work / "reader").replace(binary)
            stamp.write_text(key)
    if len(sys.argv) > 1:
        dest = Path(sys.argv[1])
        (dest / "Helpers").mkdir(exist_ok=True, parents=True)
        (dest / "Resources").mkdir(exist_ok=True, parents=True)
        shutil.copy(binary, dest / "Helpers/agentsview-reader")
        shutil.copyfile(source / "LICENSE", dest / "Resources/AgentsView-LICENSE.txt")
        if os.environ.get("PERSONOS_DISTRIBUTION") == "1":
            subprocess.run(
                [sys.executable, "-IB", project / "Scripts/go-notices.py", binary,
                 dest / "Resources/AgentsView-Notices.txt"],
                env=dict(os.environ, GO=go), check=True, timeout=90,
            )


cache.mkdir(parents=True, exist_ok=True)
with (cache / ".lock").open("a") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    build()
