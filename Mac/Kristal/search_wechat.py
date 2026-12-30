"""Project visible local WeChat messages into shared retrieval. See docs/wechat.md."""
from __future__ import annotations

import os
import re
import sqlite3
import stat
from contextlib import closing
from dataclasses import dataclass
from pathlib import Path
from typing import Iterator

from archive import RevisionChanged
from story_sources import digest, readonly

_BATCH = 256
_PIN = re.compile(r"[0-9a-fA-F]{64}")


def _identity(path: str, *, optional: bool = False):
    try:
        info = os.lstat(path)
    except FileNotFoundError:
        if optional:
            return None
        raise
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
        raise PermissionError("Unexpected WeChat file")
    if optional and not info.st_size:
        # Opening a WAL database read-only can materialize an empty journal.
        return None
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


def _marker(path: str) -> str:
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as handle:
        return handle.read(65).decode("ascii")


@dataclass(frozen=True)
class _Source:
    path: Path
    active: str | None
    markers: tuple[str, ...]
    generation: tuple

    def check(self):
        if _generation(self.path, self.markers) != self.generation:
            raise RevisionChanged("WeChat source changed during enumeration")


def _generation(path: Path, markers: tuple[str, ...]) -> tuple:
    file = str(path)
    return (_identity(file), _identity(file + "-wal", optional=True), *map(_identity, markers))


def _sources(support: Path) -> Iterator[_Source]:
    root = support / "WeChat"
    if not support.is_absolute() or ".." in support.parts or support.is_symlink() or root.is_symlink():
        return
    for imported in (False, True):
        try:
            pin, markers = None, ()
            if not imported:
                markers = str(root / "connected"), str(root / "enabled")
                before = tuple(map(_identity, markers))
                pin = _marker(markers[0])
                if not _PIN.fullmatch(pin) or _marker(markers[1]) != pin:
                    continue
            path = root / "Imported/messages.sqlite3" if imported else root / pin / "progress.sqlite3"
            if path.parent.is_symlink():
                continue
            for suffix in ("-shm", "-journal"):
                _identity(str(path) + suffix, optional=True)
            generation = _generation(path, markers)
            if not imported and generation[2:] != before:
                raise RevisionChanged("WeChat account changed")
            yield _Source(path, pin, markers, generation)
        except (OSError, UnicodeError):
            # Neither a disabled subscription nor a missing local import authorizes the other.
            continue


def stamp(support: Path) -> str:
    """O(1) file metadata and two bounded account markers. No SQL or message reads."""
    sources = [(source.active, source.generation) for source in _sources(support)]
    return digest(repr(sources)) if sources else ""


def _message(imported: bool, pin: str, row: tuple) -> dict | None:
    chat, title, mid, sent, sender, body = row
    if not (all(isinstance(s, str) and "\0" not in s for s in (chat, title, mid, sender, body))
            and chat and mid and isinstance(sent, int) and 0 < sent < 10**14 and body.strip()):
        return None
    # Same byte-length framing and exact untrimmed text as Swift WeChatSearch.Hit.
    prefix = "import/" if imported else "sync/"
    item = "wc-" + digest(f"{prefix}{pin}{len(chat.encode())}:{chat}{mid}")
    body_digest = digest(body)
    sha = digest(f"{sent}:{len(title.encode())}:{title}{len(sender.encode())}:{sender}{body_digest}")
    locator = dict(imported=imported, pin=pin, chat=chat, mid=mid, sent=sent, digest=body_digest, sha=sha)
    header = f"{title} · {sender}\n"
    return dict(item=item, version=1 + int(sha[:13], 16), channel="wechat", kind="wechat", title=title,
                header=len(header), chunks=[header + body], locator=locator)


def _live(db: sqlite3.Connection, table: str, alias: str) -> str:
    columns = {r[1] for r in db.execute(f"PRAGMA table_info({table})")}
    return f" AND {alias}.deleted_ms IS NULL" if "deleted_ms" in columns else ""


def _scan(source: _Source, db: sqlite3.Connection) -> Iterator[dict]:
    db.execute("PRAGMA trusted_schema=OFF")
    db.execute("PRAGMA busy_timeout=250")
    version = db.execute("PRAGMA data_version").fetchone()
    imported = source.active is None
    pin = source.active
    if imported:
        owner = db.execute("SELECT account FROM owner WHERE id=1" + _live(db, "owner", "owner")).fetchone()
        if not owner or not isinstance(owner[0], str) or not _PIN.fullmatch(owner[0]):
            return
        pin = owner[0]
    table = "chats" if imported else "eligible"
    live = _live(db, "messages", "m") + _live(db, table, "c")
    # Keyset pages release SQLite's read lock before a consumer can pause to encode a message.
    query = f"""SELECT m.chat,c.title,m.mid,m.sent,m.sender,m.body
                FROM messages m JOIN {table} c ON m.chat=c.id
                WHERE (m.chat,m.mid)>(?,?){live}
                ORDER BY m.chat,m.mid LIMIT ?"""
    cursor = "", ""
    while True:
        source.check()
        batch = db.execute(query, (*cursor, _BATCH)).fetchall()
        if db.execute("PRAGMA data_version").fetchone() != version:
            raise RevisionChanged("WeChat records changed")
        source.check()
        for row in batch:
            if message := _message(imported, pin, row):
                yield message
        if len(batch) < _BATCH:
            break
        cursor = batch[-1][0], batch[-1][2]
    source.check()


def rows(support: Path) -> Iterator[dict]:
    """Yield a provisional generation. Exhaust it and compare stamp before publishing."""
    sources = tuple(_sources(support))
    for source in sources:
        emitted = False
        try:
            with closing(readonly(source.path)) as db:
                for row in _scan(source, db):
                    emitted = True
                    yield row
        except (sqlite3.Error, OSError):
            if emitted:
                raise RevisionChanged("WeChat source unavailable") from None
            # An unavailable source contributes no rows, never a stale cached view.
    if tuple(_sources(support)) != sources:
        raise RevisionChanged("WeChat permissions changed")
