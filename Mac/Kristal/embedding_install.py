"""Explicit offline import or pinned installation. See docs/local-embeddings.md."""
from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import platform
import re
import shutil
import signal
import stat
import subprocess
import sys
import tarfile
import tempfile
from contextlib import contextmanager

RELEASE = "qwen3-embedding-0.6b-q8-b13800"
SERVER_HASH = "e161a1fbccdbb485384f97a6fde84aeff79f9de22802e675d36a60fc8f32c971"
MODEL_HASH = "06507c7b42688469c4e7298b0a1e16deff06caf291cf0a5b278c308249c3e439"
SERVER_URL = "https://github.com/ggml-org/llama.cpp/releases/download/b13800/llama-b13800-bin-macos-arm64.tar.gz"
MODEL_URL = ("https://huggingface.co/Qwen/Qwen3-Embedding-0.6B-GGUF/resolve/"
             "370f27d7550e0def9b39c1f16d3fbaa13aa67728/Qwen3-Embedding-0.6B-Q8_0.gguf")
BLOCK = 1024 * 1024


def supported():
    return sys.platform == "darwin" and platform.machine() == "arm64"


def _directory(path, *, create=False):
    if create:
        path.mkdir(mode=0o700, exist_ok=True)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o022:
        raise PermissionError("Unexpected runtime directory")
    return path


@contextmanager
def _read(path, *, imported=False):
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    with os.fdopen(os.open(path, flags), "rb") as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode) or (
            not imported and (info.st_uid != os.getuid() or info.st_mode & 0o022 or info.st_nlink != 1)
        ):
            raise PermissionError("Unexpected artifact")
        yield stream


def _small(path, size=4096):
    with _read(path) as stream:
        data = stream.read(size + 1)
    if len(data) > size:
        raise ValueError("Unexpected metadata")
    return data.decode()


def _atomic(path, value):
    tmp = tempfile.NamedTemporaryFile(dir=path.parent, delete=False)
    try:
        with tmp:
            tmp.write(json.dumps(value, separators=(",", ":")).encode())
            tmp.flush()
            os.fsync(tmp.fileno())
        os.replace(tmp.name, path)
    finally:
        Path(tmp.name).unlink(missing_ok=True)


def active(support):
    """Old deployments keep the top-level files. Managed slots are never symlinks."""
    base = support / "Runtime" / RELEASE
    try:
        _directory(support)
        _directory(base.parent)
        _directory(base)
        slot = json.loads(_small(base / "active.json"))
    except FileNotFoundError:
        return base
    if not isinstance(slot, str) or not re.fullmatch(r"slot-[a-z0-9_]{8,40}", slot):
        raise ValueError("Unexpected model selection")
    return _directory(base / slot)


def _selected(support):
    # An explicit import can replace a malformed selector. Never interpret
    # its contents as a recovery path or follow it to load old binaries.
    try:
        return active(support)
    except (OSError, ValueError):
        return None


@contextmanager
def install_lock(support):
    _directory(support, create=True)
    runtime = _directory(support / "Runtime", create=True)
    base = _directory(runtime / RELEASE, create=True)
    fd = os.open(base / ".install.lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    with os.fdopen(fd, "r+") as lock:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise PermissionError("Unexpected lock")
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield base


def _hash(path):
    with _read(path) as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def _runtime(archive, output=None):
    """Use only the pinned archive. Never extract a path or create a tar link."""
    with _read(archive) as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != SERVER_HASH:
            raise ValueError("Invalid server archive")
        stream.seek(0)
        with tarfile.open(fileobj=stream, mode="r:gz") as tar:
            members = {}
            for member in tar:
                path = PurePosixPath(member.name)
                if path.is_absolute() or ".." in path.parts:
                    raise ValueError("Unsafe archive")
                if len(path.parts) != 2 or not (path.name == "llama-server" or path.suffix == ".dylib"):
                    continue
                if path.name in members or not (member.isfile() or member.issym()):
                    raise ValueError("Unexpected runtime member")
                members[path.name] = member
            if "llama-server" not in members:
                raise ValueError("Missing server")
            expected = {}
            for name, member in members.items():
                seen = set()
                while member.issym():
                    link = PurePosixPath(member.linkname)
                    if len(link.parts) != 1 or link.name not in members or link.name in seen:
                        raise ValueError("Unsafe archive link")
                    seen.add(link.name)
                    member = members[link.name]
                with tar.extractfile(member) as data:
                    if output is None:
                        expected[name] = hashlib.file_digest(data, "sha256").hexdigest()
                    else:
                        target = output / name
                        with target.open("xb") as dest:
                            shutil.copyfileobj(data, dest, BLOCK)
                        target.chmod(0o500 if name == "llama-server" else 0o400)
            return expected


def _legacy(root):
    # The original installer kept checksums, not the compressed distribution.
    # Restrict compatibility to that layout, and never trust an imported list.
    expected = {}
    for line in _small(root / "SHA256SUMS", 65536).splitlines():
        if not (match := re.fullmatch(r"([a-f0-9]{64})  (model\.gguf|llama/[^/]+)", line)):
            raise ValueError("Malformed legacy checksums")
        digest, name = match.groups()
        if name in expected:
            raise ValueError("Duplicate legacy checksum")
        expected[name] = digest
    if expected.pop("model.gguf", None) != MODEL_HASH:
        raise ValueError("Unexpected legacy model")
    return {Path(name).name: value for name, value in expected.items()}


def verify(root):
    try:
        _directory(root)
        folder = _directory(root / "llama")
        legacy = root.name == RELEASE
        expected = _legacy(root) if legacy else _runtime(root / "llama.tar.gz")
        actual = {p.name for p in folder.iterdir() if not legacy or p.suffix == ".dylib" or p.name == "llama-server"}
        if "llama-server" not in expected or actual != expected.keys():
            return False
        for name, digest in expected.items():
            path = folder / name
            if legacy and name.endswith(".dylib") and path.is_symlink():
                target = path.resolve(strict=True)
                if target.parent != folder.resolve() or target.name not in expected:
                    return False
                path = target
            if _hash(path) != digest:
                return False
        return os.access(folder / "llama-server", os.X_OK) and _hash(root / "model.gguf") == MODEL_HASH
    except (OSError, ValueError, RuntimeError, tarfile.TarError, EOFError):
        return False


def report_index(directory, done, total):
    """Report only publication counts. Index correctness never depends on this file."""
    try:
        _atomic(_directory(directory) / "progress.json", dict(done=done, total=total))
    except OSError:
        # A missing indicator must not invalidate a committed TiMem batch.
        return False
    return True


def status(support):
    result = dict(state="missing", index="absent")
    if not supported():
        result["state"] = "unsupported"
        return result
    try:
        root = active(support)
        if (root / "model.gguf").is_file() and (root / "llama/llama-server").is_file():
            result["state"] = "installed"
            result["legacy"] = root.name == RELEASE
        elif root.name != RELEASE or (root / "model.gguf").exists() or (root / "llama").exists():
            result["state"] = "incomplete"
        result["repair"] = (root / "llama.tar.gz").is_file() and (root / "model.gguf").is_file()
    except (OSError, ValueError):
        result["state"] = "incomplete"
    try:
        directory = _directory(support / "KristalRetrieval")
        if (directory / "index/kristal.db").is_file():
            result["index"] = "existing"
        progress = json.loads(_small(directory / "progress.json"))
        if (isinstance(progress, dict) and type(progress.get("done")) is int
                and type(progress.get("total")) is int and 0 <= progress["done"] <= progress["total"] < 2**53):
            result.update(done=progress["done"], total=progress["total"],
                          index="completed" if progress["done"] == progress["total"] else "pending")
    except (OSError, ValueError):
        pass
    return result


def _copy(stream, dest, limit, notify):
    digest = hashlib.sha256()
    count = 0
    with dest.open("xb") as output:
        while data := stream.read(BLOCK):
            count += len(data)
            if count > limit:
                raise ValueError("Unexpected artifact size")
            digest.update(data)
            output.write(data)
            if count % (8 * BLOCK) == 0:
                notify(dict(state="transfer", artifact=dest.name, size=count))
        output.flush()
        os.fsync(output.fileno())
    return digest.hexdigest()


def download(url, dest, limit, notify):
    # No curlrc, inherited proxy, cookies, credentials or user-controlled URL.
    args = ["/usr/bin/curl", "--disable", "--proto", "=https", "--proto-redir", "=https",
            "--fail", "--silent", "--location", "--connect-timeout", "15", "--max-time", "900", url]
    with subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          env={"PATH": "/usr/bin:/bin", "HOME": str(dest.parent)}) as child:
        try:
            digest = _copy(child.stdout, dest, limit, notify)
            if child.wait(timeout=15):
                raise ConnectionError("Download failed")
            return digest
        finally:
            if child.poll() is None:
                child.kill()


def probe(root):
    from local_embeddings import LocalEmbeddings
    instance = LocalEmbeddings(root.parent.parent.parent, candidate=root)
    try:
        return instance.warm()
    finally:
        instance.close()


def install(support, action, source=None, notify=lambda _: None):
    if not supported() or action not in ("import", "repair", "download"):
        raise ValueError("Unsupported installation")
    if action == "import" and (source is None or source.is_symlink() or not source.is_dir()):
        raise ValueError("Select a local folder")
    with install_lock(support) as base:
        root = _selected(support)
        if action == "repair":
            if root is None or root == base:
                raise ValueError("Import the offline package")
            source = root
        if root is not None and not (root == base and action == "import") and verify(root) and probe(root):
            return
        slot = Path(tempfile.mkdtemp(prefix="slot-", dir=base))
        try:
            for name, pin, url, limit in (("llama.tar.gz", SERVER_HASH, SERVER_URL, 256 * BLOCK),
                                          ("model.gguf", MODEL_HASH, MODEL_URL, 1024 * BLOCK)):
                dest = slot / name
                if action == "download":
                    digest = download(url, dest, limit, notify)
                else:
                    with _read(source / name, imported=True) as stream:
                        digest = _copy(stream, dest, limit, notify)
                if digest != pin:
                    raise ValueError("Artifact checksum mismatch")
            notify(dict(state="checking"))
            folder = _directory(slot / "llama", create=True)
            _runtime(slot / "llama.tar.gz", folder)
            if not verify(slot) or not probe(slot):
                raise RuntimeError("Local server health check failed")
            _atomic(base / "active.json", slot.name)
        finally:
            if _selected(support) != slot:
                shutil.rmtree(slot)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["status", "check", "import", "download", "repair"])
    parser.add_argument("support", type=Path)
    parser.add_argument("source", nargs="?", type=Path)
    args = parser.parse_args()
    if not args.support.is_absolute() or ".." in args.support.parts:
        parser.error("Expected an absolute support path")
    sys.path.insert(0, str(Path(__file__).resolve().parent))

    def emit(value):
        print(json.dumps(value), flush=True)

    try:
        if args.action in ("download", "import", "repair"):
            install(args.support, args.action, args.source, emit)
        if args.action == "check" and not probe(active(args.support)):
            raise RuntimeError("Unavailable")
        result = status(args.support)
        if args.action != "status":
            result["state"] = "ready"
        emit(result)
    except (OSError, ValueError, RuntimeError, tarfile.TarError, EOFError, subprocess.SubprocessError) as error:
        issue = ("busy" if isinstance(error, BlockingIOError) else
                 "network" if isinstance(error, ConnectionError) else
                 "invalid" if isinstance(error, (ValueError, tarfile.TarError, EOFError)) else
                 "unavailable" if isinstance(error, RuntimeError) else "files")
        emit(dict(state="failed", issue=issue))
        raise SystemExit(1) from None


if __name__ == "__main__":
    os.umask(0o077)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    main()
