"""Fast checks for a clean checkout. No app installation, accounts or signing needed."""
from __future__ import annotations

import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def git_files(*options: str) -> list[Path]:
    paths = subprocess.check_output(["git", "ls-files", "-z", *options], cwd=ROOT)
    return [Path(os.fsdecode(name)) for name in paths.split(b"\0") if name]


def check_sources() -> None:
    ignored = git_files("--cached", "--ignored", "--exclude-per-directory=.gitignore")
    if ignored:
        raise SystemExit(f"Tracked files match repository ignore rules: {ignored}")

    private_key = re.compile(rb"-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----")
    for name in git_files():
        path = ROOT / name
        if path.is_symlink():
            continue
        content = path.read_bytes()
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

    wheels = ROOT / "Mac/Kristal/Wheels"
    for line in (wheels / "SHA256SUMS").read_text().splitlines():
        digest, name = line.split()
        if hashlib.sha256((wheels / name).read_bytes()).hexdigest() != digest:
            raise SystemExit(f"Unexpected checksum for {name}")


def main() -> None:
    if sys.version_info < (3, 11):
        raise SystemExit("Run these checks with Python 3.11 or newer.")
    check_sources()
    python = [sys.executable, "-IB"]
    subprocess.run([*python, "Scripts/sync-design.py", "--check"], cwd=ROOT, check=True)
    for folder, pattern in [
        ("Connectors/tests", "test_connectors.py"),
        ("Scripts/knowledge_probe", "test_scenes.py"),
        ("Tests", "test_developer_id.py"),
        ("Tests", "test_wechat_archive.py"),
    ]:
        # Keep the optional installed Codex CLI integration out of the portable suite.
        subprocess.run([*python, "-m", "unittest", "discover", "-s", folder, "-p", pattern],
                       cwd=ROOT, env={**os.environ, "PATH": os.defpath}, check=True)
    for reader in ["StoryAtlas", "DecisionReviews"]:
        subprocess.run([*python, f"Tests/{reader}.py"], cwd=ROOT, check=True)
    cases = ["Chronicle", "MemoryEntities", "Motive", "OrbitCheck", "PicoEvents", "PicoLimits"]
    subprocess.run(["node", "--test", "Browser/tests/core.test.mjs",
                    *(f"Tests/{case}.mjs" for case in cases)], cwd=ROOT, check=True)


if __name__ == "__main__":
    main()
