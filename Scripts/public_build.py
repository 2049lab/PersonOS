"""Bind the Developer ID build to a clean source tree and its selected update channel."""
from __future__ import annotations

import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tomllib

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Scripts"))
import appcast


def validate(channel: str, key: str, build: int, last: int) -> None:
    if channel not in ("stable", "preview") or not any(appcast.decoded(key, 32)):
        raise ValueError("Set PERSONOS_UPDATE_CHANNEL and PERSONOS_UPDATE_PUBLIC_KEY for a public build.")
    if build <= last:
        raise ValueError("Increase CFBundleVersion above the last public build.")


def git(*args: str) -> str:
    return subprocess.check_output(["git", *args], cwd=ROOT, timeout=30).decode().strip()


def sources() -> tuple[str, str]:
    if git("status", "--porcelain", "--ignore-submodules=none", "--untracked-files=all"):
        raise ValueError("Build from a clean checkout with the pinned Hub revision.")
    revision, hub = git("rev-parse", "HEAD"), git("rev-parse", "HEAD:Hub")
    if git("-C", "Hub", "rev-parse", "HEAD") != hub:
        raise ValueError("Initialize the pinned Hub before building.")
    return revision, hub


def main() -> None:
    channel = os.environ.get("PERSONOS_UPDATE_CHANNEL", "")
    key = os.environ.get("PERSONOS_UPDATE_PUBLIC_KEY", "")
    spec = tomllib.loads((ROOT / "docs/releases/current.toml").read_text())
    source = plistlib.loads((ROOT / "Mac/Info.plist").read_bytes())
    validate(channel, key, int(source["CFBundleVersion"]), spec["mac"]["build"])
    revision, hub = sources()
    if len(sys.argv) == 1:
        print(revision)
        return
    if len(sys.argv) != 2 or sys.argv[1] != revision:
        raise ValueError("Source revision changed during the build.")
    contents = Path(os.environ["PERSONOS_STAGING_DIR"]) / "PersonOS.app/Contents"
    path = contents / "Info.plist"
    info = plistlib.loads(path.read_bytes())
    appcast.inspect_app(contents, info, channel, key)
    for field in ("CFBundleVersion", "CFBundleShortVersionString", "PersonOSBrowserStoreID"):
        if info[field] != source[field]:
            raise ValueError(f"Staged {field} differs from the source.")
    if not os.access(contents / "Helpers/personos-node", os.X_OK):
        raise ValueError("Missing bundled node.")
    info["PersonOSSourceRevision"] = revision
    info["PersonOSHubRevision"] = hub
    path.write_bytes(plistlib.dumps(info, sort_keys=False))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError) as error:
        sys.exit(str(error))
