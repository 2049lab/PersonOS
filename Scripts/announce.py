"""Verify an active public update before notifying a private, self-hosted stream."""
from __future__ import annotations

import argparse
import fcntl
import os
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Scripts"))
import appcast


def announce(directory: Path, channel: str, key: str, record: Path) -> int:
    if channel not in ("stable", "preview") or not directory.is_dir():
        raise ValueError("Specify a valid release channel and existing service directory.")
    appcast.decoded(key, 32)
    args = argparse.Namespace(command="live", require_active=True,
                              feed=ROOT / "updates" / f"{channel}.xml", record=record)
    with tempfile.TemporaryDirectory() as tmp:
        feed = appcast.run(args, Path(tmp), channel, key)
    if feed.paused or not 0 < feed.build < 2 ** 64:
        raise ValueError("No active build to announce.")
    target = directory / channel
    with (directory / ".announce.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if target.is_symlink():
            raise ValueError("Unexpected symlink.")
        if target.exists() and int(target.read_text()) >= feed.build:
            raise ValueError("This build or a later one was already announced.")
        with tempfile.TemporaryDirectory(dir=directory) as work:
            staged = Path(work) / "build"
            staged.write_text(f"{feed.build}\n")
            os.replace(staged, target)
    return feed.build


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--record", type=Path, default=ROOT / "docs/releases/current.toml")
    args = parser.parse_args()
    channel = os.environ["PERSONOS_UPDATE_CHANNEL"]
    build = announce(Path(os.environ["PERSONOS_RELEASE_NOTICES"]), channel,
                     os.environ["PERSONOS_UPDATE_PUBLIC_KEY"], args.record)
    print(f"Announced {channel} build {build}.")
