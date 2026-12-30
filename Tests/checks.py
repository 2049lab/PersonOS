"""Fast checks for a clean checkout. No app installation, accounts or signing needed."""
from __future__ import annotations

import json
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]


def git_files(*options: str) -> list[Path]:
    paths = subprocess.check_output(["git", "ls-files", "-z", *options], cwd=ROOT)
    return [Path(os.fsdecode(name)) for name in paths.split(b"\0") if name]


# Inspect every tracked file, including ones added before ignore rules existed.
PRIVATE_PATH = re.compile(rb"(?:/Users/(?!Shared/)|(?<![\w$])/home/)[\w.-]+/|(?:~|\$HOME|\$\{HOME\})/project/|[\x22\x27]project/[\w-]+/[\w-]+[\x22\x27]")
INTERNAL_URL = re.compile(rb"https?://[A-Za-z0-9.-]+\.internal\b", re.I)
DEVICE_NAME = re.compile(rb"\bstudio\.(?:local|example\.ts\.net)\b|\bStudio inbox\b|\bStudio +\xe4\xb8\x8a", re.I)
TAILNET = re.compile(rb"\b[\w-]+\.(?!example\.)[\w-]+\.ts\.net\b", re.I)


def check_public_source(name: Path, content: bytes) -> None:
    if name.name == ".coverage" or name.name.startswith(".coverage.") or content.startswith(b"SQLite format 3\x00"):
        raise SystemExit(f"Local database or coverage output in {name}")
    if b"\x00" in content[:4096]:
        return
    if PRIVATE_PATH.search(content) or INTERNAL_URL.search(content) or DEVICE_NAME.search(content):
        raise SystemExit(f"Use a portable path, role name or public service in {name}")
    if "Tests" not in name.parts and TAILNET.search(content):
        raise SystemExit(f"Use an example network address in {name}")


def check_sources() -> None:
    ignored = git_files("--cached", "--ignored", "--exclude-per-directory=.gitignore")
    if ignored:
        raise SystemExit(f"Tracked files match repository ignore rules: {ignored}")

    private_key = re.compile(rb"-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----")
    for name in git_files():
        path = ROOT / name
        if path.is_symlink() or name == Path("Hub"):
            continue
        content = path.read_bytes()
        check_public_source(name, content)
        if private_key.search(content):
            raise SystemExit(f"Private key header in {name}")
        if path.suffix == ".py":
            compile(content, str(name), "exec")
        elif path.suffix in {".plist", ".entitlements", ".json", ".apns"}:
            parse = plistlib.loads if path.suffix in {".plist", ".entitlements"} else json.loads
            try:
                parse(content)
            except (ValueError, plistlib.InvalidFileException) as error:
                raise SystemExit(f"{name}: {error}") from error
        elif path.suffix == ".sh":
            subprocess.run(["bash", "-n", path], check=True)
        elif path.suffix in {".js", ".mjs"}:
            if subprocess.run(["node", "--check", "--input-type=module"], input=content).returncode:
                raise SystemExit(f"Invalid JavaScript in {name}")


def check_retrieval_bundle() -> None:
    """Desktop and standalone CLI must ship the same adapter without local source overrides."""
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        desktop = root / "Resources/Kristal"
        worker = root / "worker"
        desktop.mkdir(parents=True)
        (desktop / "local_passages.py").touch()  # Restage over a development build.
        subprocess.run(["bash", "Scripts/prepare-library.sh", desktop], cwd=ROOT, check=True)
        subprocess.run(["bash", "Scripts/session_memory/prepare.sh", worker], cwd=ROOT, check=True)
        package = Path("evidence_adapter")
        source = ROOT / "Mac/Kristal" / package
        for lib in (desktop, worker / "Mac/Kristal"):
            for name in {"LICENSE", "__init__.py", *(p.name for p in source.glob("*.py"))}:
                if (lib / package / name).read_bytes() != (source / name).read_bytes():
                    raise SystemExit(f"Incorrect adapter file {name}")
            if any((lib / name).exists() for name in ("local_passages.py", "timem", "kristal")):
                raise SystemExit("Unexpected retrieval override")


def main() -> None:
    if sys.version_info < (3, 11):
        raise SystemExit("Run these checks with Python 3.11 or newer.")
    subprocess.run(["bash", "Scripts/prepare-hub.sh"], cwd=ROOT, check=True)
    check_sources()
    check_retrieval_bundle()
    python = [sys.executable, "-IB"]
    subprocess.run([*python, "Hub/scripts/checks.py"], cwd=ROOT, check=True)
    subprocess.run([*python, "Scripts/sync-design.py", "--check"], cwd=ROOT, check=True)
    subprocess.run([*python, "Tests/mac-localization-resources.py"], cwd=ROOT, check=True)
    for folder, pattern in [
        ("Scripts/knowledge_probe", "test_scenes.py"),
        ("Tests", "test_developer_id.py"),
        ("Tests", "test_development_runtime.py"),
        ("Tests", "test_private_hub.py"),
        ("Tests", "test_model_config.py"),
        ("Tests", "test_public_sources.py"),
        ("Tests", "test_release_assets.py"),
        ("Tests", "test_appcast.py"),
        ("Tests", "test_delivery.py"),
        ("Tests", "test_hub.py"),
    ]:
        subprocess.run([*python, "-m", "unittest", "discover", "-s", folder, "-p", pattern],
                       cwd=ROOT, env={**os.environ, "PATH": os.defpath}, check=True)
    for reader in ["StoryAtlas", "DecisionReviews"]:
        subprocess.run([*python, f"Tests/{reader}.py"], cwd=ROOT, check=True)
    cases = ["Chronicle", "MemoryEntities", "Motive", "OrbitCheck", "PicoEvents", "PicoLimits"]
    subprocess.run(["node", "--test",
                    *(f"Tests/{case}.mjs" for case in cases)], cwd=ROOT, check=True)


if __name__ == "__main__":
    main()
