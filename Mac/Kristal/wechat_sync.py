"""Persistent WeChat subscription. Only summaries cross the worker boundary (docs/wechat.md)."""
from __future__ import annotations

import fcntl
import hashlib
import json
import os
import sqlite3
import sys
import time
from contextlib import closing
from pathlib import Path

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from sync_catalog import CADENCE, DAY, mark_seen, setup_preferences
from wechat_reader import CursorExpired, Issue, TooLarge, WeFlow

BATCH = 16
RECHECK = 7 * DAY
OVERLAP = 120


def setup(db: sqlite3.Connection):
    # The Swift reader opens read-only even when no worker holds a WAL handle.
    setup_preferences(db)
    db.executescript("""
        CREATE TABLE IF NOT EXISTS hi_scope(kind TEXT PRIMARY KEY, enabled INTEGER NOT NULL);
        INSERT OR IGNORE INTO hi_scope VALUES('1',1),('2',1),('service',1);
        CREATE TABLE IF NOT EXISTS chats(
            id TEXT PRIMARY KEY, title TEXT NOT NULL, kind TEXT NOT NULL, subtitle TEXT NOT NULL,
            position INTEGER NOT NULL, checked INTEGER DEFAULT 0, full INTEGER DEFAULT 0,
            spoken INTEGER DEFAULT 0, retry INTEGER DEFAULT 0, issue TEXT DEFAULT '',
            cursor TEXT DEFAULT '', page_size INTEGER DEFAULT 100, since INTEGER DEFAULT 0,
            started INTEGER DEFAULT 0, attempted INTEGER DEFAULT 0, requested INTEGER DEFAULT 0);
        CREATE TABLE IF NOT EXISTS messages(
            chat TEXT NOT NULL, mid TEXT NOT NULL, sent INTEGER NOT NULL, sender TEXT NOT NULL,
            body TEXT NOT NULL, raw TEXT NOT NULL, PRIMARY KEY(chat,mid));
        CREATE INDEX IF NOT EXISTS by_chat ON messages(chat,sent DESC,mid DESC);
        CREATE INDEX IF NOT EXISTS by_time ON messages(sent DESC,chat DESC,mid DESC);
        CREATE VIEW IF NOT EXISTS directory AS SELECT id,title,kind,
            CASE WHEN issue='' THEN subtitle ELSE '等待重试' END AS subtitle,
            CAST(100000000-position AS TEXT) AS sortkey,spoken FROM chats;
        CREATE VIEW IF NOT EXISTS eligible AS SELECT c.*, p.mode='focus' AS focused
            FROM chats c JOIN preferences p USING(id) JOIN hi_scope s USING(kind)
            WHERE p.listed AND p.mode!='excluded' AND s.enabled;
        CREATE TRIGGER IF NOT EXISTS resume_chat AFTER UPDATE OF mode ON preferences
            WHEN NEW.mode!='excluded' AND (OLD.mode='excluded' OR NEW.mode='focus') BEGIN
                UPDATE chats SET checked=0,full=0,retry=0,cursor='',started=0 WHERE id=NEW.id;
            END;
        CREATE TRIGGER IF NOT EXISTS resume_kind AFTER UPDATE OF enabled ON hi_scope
            WHEN NEW.enabled AND NOT OLD.enabled BEGIN
                UPDATE chats SET checked=0,full=0,retry=0,cursor='',started=0 WHERE kind=NEW.kind;
            END;
    """)


def discover(db, entries):
    with db:
        db.execute("UPDATE preferences SET seen=0 WHERE seen")
        db.executemany("""INSERT INTO chats(id,title,kind,subtitle,position) VALUES(?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET title=excluded.title,kind=excluded.kind,
            subtitle=excluded.subtitle,position=excluded.position""",
                       ((key, *value) for key, value in entries.items()))
        mark_seen(db, entries)
        db.execute("UPDATE preferences SET listed=0 WHERE NOT seen AND listed")


def due(db, now: int):
    return db.execute("""
        SELECT * FROM eligible WHERE retry<=? AND
           (requested OR cursor!='' OR checked<=? - CASE WHEN focused THEN ? ELSE ? END)
        ORDER BY attempted - 30*focused, position LIMIT ?
    """, (now, now, CADENCE["starred"], CADENCE["hi"], BATCH)).fetchall()


def flow_message(row, chat):
    mid, timestamp = row.get("id"), row.get("sentAtUnixMs")
    if not isinstance(mid, str) or not mid or not str(timestamp).isdecimal() or not 0 < int(timestamp) < 10**14:
        raise Issue("WeFlow 的消息编号或时间无效。")
    mine = row.get("direction") == 2
    if row.get("direction") == 3:
        author = "系统"
    elif mine:
        author = "我"
    elif chat["kind"] == "1":
        author = chat["title"]
    else:
        author = row.get("senderId") or "群成员"
    body = row.get("text") or row.get("voiceTranscript") or "[" + str(row.get("kind") or "消息") + "]"
    return mid, int(timestamp), author, body, json.dumps(row, ensure_ascii=False, separators=(",", ":")), mine


def flow_page(reader, chat, now):
    since = chat["since"] if chat["cursor"] else (
        max(0, chat["checked"] - OVERLAP) if chat["full"] >= now - RECHECK else 0)
    limit = chat["page_size"]
    while True:
        try:
            rows, cursor = reader.messages(chat["id"], since, chat["cursor"], limit)
            break
        except TooLarge:
            if limit == 1:
                raise Issue("WeFlow 返回的单条消息超过接口限制。")
            if chat["cursor"]:
                raise CursorExpired("调整分页大小后重试。")
            limit = max(1, limit // 2)
    records = [flow_message(row, chat) for row in rows]
    if len({row[0] for row in records}) != len(records):
        raise Issue("WeFlow 单页出现重复消息编号。")
    return records, cursor, since, limit


def save(db, chat, rows, now, active, cursor="", since=0, limit=100):
    key = chat["id"]
    with db:
        db.execute("BEGIN IMMEDIATE")
        current = db.execute("SELECT * FROM eligible WHERE id=?", (key,)).fetchone()
        if not active() or not current or current["cursor"] != chat["cursor"] or current["checked"] != chat["checked"]:
            return 0
        db.executemany("""INSERT INTO messages(chat,mid,sent,sender,body,raw) VALUES(?,?,?,?,?,?)
            ON CONFLICT(chat,mid) DO UPDATE SET sent=excluded.sent,sender=excluded.sender,
            body=excluded.body,raw=excluded.raw WHERE messages.raw!=excluded.raw""",
                       ((key, *record[:-1]) for record in rows))
        spoken = max((row[1] for row in rows if row[-1]), default=0)
        started = chat["started"] or now
        # A cursor is bound to the exact original query. Advance the watermark only on its last page.
        checked = chat["checked"] if cursor else started
        complete = chat["full"] if cursor or since else started
        db.execute("""UPDATE chats SET checked=?,full=?,cursor=?,started=?,since=?,page_size=?,
                      attempted=?,retry=0,requested=0,issue='',spoken=max(spoken,?) WHERE id=?""",
                   (checked, complete, cursor, started if cursor else 0, since, limit, now, spoken, key))
        if not active():
            raise Issue("同步已停止。")
    return len(rows)


def refresh(db, reader, active, force=False):
    now = int(time.time())
    if force:
        with db:
            db.execute("UPDATE chats SET retry=0,requested=1 WHERE id IN (SELECT id FROM eligible) AND cursor=''")
    saved = checked = 0
    errors = []
    started = time.monotonic()
    for chat in due(db, now):
        if not active() or time.monotonic() - started > 12:
            break
        key = chat["id"]
        if not db.execute("SELECT 1 FROM eligible WHERE id=?", (key,)).fetchone():
            continue
        try:
            rows, cursor, since, limit = flow_page(reader, chat, now)
            saved += save(db, chat, rows, now, active, cursor, since, limit)
            checked += 1
        except CursorExpired:
            with db:
                db.execute("""UPDATE chats SET cursor='',started=0,checked=0,attempted=?,
                              page_size=max(1,page_size/2) WHERE id=?""", (now, key))
        except Issue as problem:
            if not active():
                raise
            with db:
                db.execute("UPDATE chats SET retry=?,issue=? WHERE id=?", (now + 900, str(problem), key))
            errors.append(str(problem))
            if len(errors) >= 3:
                break
    outstanding = db.execute("SELECT count(*) FROM eligible WHERE retry>0").fetchone()[0]
    upcoming = db.execute("""SELECT min(max(retry,checked+CASE WHEN focused THEN ? ELSE ? END))
                              FROM eligible""", (CADENCE["starred"], CADENCE["hi"])).fetchone()[0]
    issue = errors[0] if errors else "部分会话暂不可读，稍后重试。" if outstanding else None
    return dict(messages=saved, didCheck=bool(checked), busy=bool(due(db, now)) and not errors,
                failed=outstanding, nextCheck=max(now + 30, upcoming or now + CADENCE["hi"]), issue=issue)


def sync(root: Path, reader: WeFlow, action: str):
    parent = os.getppid()
    marker = root / "connected"
    flag = root / "enabled"
    identify = action == "identify"
    if action not in ("identify", "sync", "refresh", "directory"):
        raise Issue("未知操作。")
    pin = hashlib.sha256(("weflow/" + reader.account()).encode()).hexdigest()
    if not identify and pin != marker.read_text():
        raise Issue("WeFlow 账号已切换，请断开并重新连接。")

    def active():
        return (os.getppid() == parent and marker.exists() and marker.read_text() == pin
                and flag.exists() and flag.read_text() == pin)

    folder = root / pin
    folder.mkdir(mode=0o700, exist_ok=True)
    with closing(sqlite3.connect(folder / "progress.sqlite3")) as db:
        setup(db)
        # Account and grants are validated even during backfill. Avoid re-reading
        # every directory page for every single group history page.
        db.execute("CREATE TABLE IF NOT EXISTS discovery(id INTEGER PRIMARY KEY, updated INTEGER)")
        last = db.execute("SELECT updated FROM discovery WHERE id=1").fetchone()
        if action != "sync" or not last or time.time() - last[0] >= CADENCE["hi"]:
            entries = reader.directory()
            discover(db, entries)
            with db:
                db.execute("INSERT OR REPLACE INTO discovery VALUES(1,?)", (int(time.time()),))
        count = db.execute("SELECT count(*) FROM preferences WHERE listed").fetchone()[0]
        stats = {}
        if not identify and action != "directory" and active():
            stats = refresh(db, reader, active, force=action == "refresh")
        return dict(pin=pin, updated=time.time(), chats=count, **stats)


def main():
    os.umask(0o077)
    root, action = Path(sys.argv[1]), sys.argv[2]
    auth = json.load(sys.stdin)
    port = auth["port"]
    if type(port) is not int or not 1024 <= port <= 65535:
        raise Issue("请输入 1024 到 65535 之间的端口。")
    if action == "probe":
        WeFlow.probe(port)
        return dict(available=True)
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (root / "sync.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Issue("微信同步正在运行，稍后重试。")
        if auth.get("provider", "WeFlow") != "WeFlow":
            raise Issue("请断开旧连接，再连接 WeFlow。")
        return sync(root, WeFlow(auth["token"], port), action)


if __name__ == "__main__":
    try:
        result = main()
    except Issue as problem:
        result = dict(issue=str(problem))
    except (OSError, sqlite3.Error, ValueError, TypeError, KeyError, OverflowError):
        result = dict(issue="本机微信同步失败，已保留上次进度。")
    print(json.dumps(result, ensure_ascii=False))
