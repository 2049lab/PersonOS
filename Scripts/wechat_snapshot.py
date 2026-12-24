"""Keep a byte-verified local copy of the Mac chat stores, without opening them."""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import stat
import tempfile
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from pathlib import Path

SOURCE = Path.home() / "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files"
ARCHIVE = Path.home() / "Library/Application Support/PersonOS/WeChat"
STORES = ("message", "session", "bizchat", "contact", "hardlink")
SCOPE = tuple("db_storage/" + store for store in STORES) + ("msg",)


def inventory(root: Path, scope: tuple[str, ...]) -> dict[Path, os.stat_result]:
    files = {}
    for folder in scope:
        start = root / folder
        if start.is_symlink():
            raise ValueError("Unexpected link in the chat store.")
        if not start.exists():
            continue
        for entry in start.rglob("*"):
            info = entry.lstat()
            if stat.S_ISLNK(info.st_mode):
                raise ValueError("Unexpected link in the chat store.")
            if stat.S_ISREG(info.st_mode) and entry.name != ".DS_Store":
                files[entry.relative_to(root)] = info
    return files


def sha256(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def signature(info: os.stat_result) -> tuple[int, ...]:
    return info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


def copy_store(root: Path, dest: Path) -> dict:
    # Copy attachments first. If WeChat is updating during the pass, retry only
    # changed files. A manifest is published only after a stable inventory.
    recorded: dict[Path, tuple[tuple[int, ...], dict]] = {}

    def capture(pair: tuple[Path, os.stat_result]) -> tuple[Path, tuple[int, ...], dict]:
        name, info = pair
        src, target = root / name, dest / name
        target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        shutil.copyfile(src, target, follow_symlinks=False)
        if target.is_symlink():
            raise ValueError("Chat store contains a link.")
        target.chmod(0o600)
        digest = sha256(target)
        if digest != sha256(src):
            raise FileChanged
        return name, signature(info), dict(path=str(name), size=info.st_size, sha256=digest)

    for _ in range(5):
        try:
            before = inventory(root, SCOPE)
            if not any(k.parent == Path("db_storage/message") and k.suffix == ".db" for k in before):
                raise ValueError("No message database in this store.")
            for old in inventory(dest, SCOPE).keys() - before.keys():
                (dest / old).unlink(missing_ok=True)
                recorded.pop(old, None)
            changed = [(key, info) for key, info in before.items()
                       if key not in recorded or recorded[key][0] != signature(info)]
            ordered = sorted(changed, key=lambda pair: pair[0].parts[0] == "db_storage")
            # Always finish outstanding writes before retrying the same path.
            with ThreadPoolExecutor(max_workers=10) as pool:
                for name, stamp, row in pool.map(capture, ordered):
                    recorded[name] = (stamp, row)
            after = inventory(root, SCOPE)
            if recorded.keys() == after.keys() and all(
                signature(info) == recorded[key][0] for key, info in after.items()
            ):
                manifest = [recorded[key][1] for key in sorted(recorded)]
                if set(inventory(dest, SCOPE)) != after.keys():
                    raise ValueError("Incomplete archive.")
                return dict(files=manifest, size=sum(row["size"] for row in manifest))
        except (FileChanged, FileNotFoundError):
            continue
    raise ValueError("Chat store changed during capture. Retry when WeChat is idle.")


class FileChanged(Exception):
    pass


def snapshot(source: Path, archive: Path) -> Path:
    if source.is_symlink():
        raise ValueError("Unexpected link in the source path.")
    roots = sorted(p for p in source.iterdir() if p.is_dir() and not p.is_symlink()
                   and not (p / "db_storage").is_symlink() and (p / "db_storage/message").is_dir())
    if not roots:
        raise ValueError("No Mac WeChat chat stores found.")
    archive.mkdir(parents=True, exist_ok=True, mode=0o700)
    if archive.is_symlink() or archive.stat().st_mode & 0o077:
        raise ValueError("Choose a private archive directory.")
    now = datetime.now().astimezone()
    result = archive / now.strftime("source-%Y%m%d-%H%M%S-%f")
    with tempfile.TemporaryDirectory(dir=archive, prefix=".copy-") as temp:
        stage = Path(temp) / "source"
        stores = {}
        for root in roots:
            account = hashlib.sha256(root.name.encode()).hexdigest()[:24]
            stores[account] = copy_store(root, stage / account)
        index = stage / "manifest.json"
        index.write_text(json.dumps(dict(started=now.isoformat(), finished=datetime.now().astimezone().isoformat(),
                                         stores=stores), ensure_ascii=False, indent=2), encoding="utf-8")
        index.chmod(0o600)
        stage.rename(result)
    return result


if __name__ == "__main__":
    os.umask(0o077)
    print(snapshot(SOURCE, ARCHIVE))
