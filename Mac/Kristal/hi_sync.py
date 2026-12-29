"""Read a bounded batch of Hi messages into the account's local Kristal library."""
from __future__ import annotations

import json
import sqlite3
import sys
import time
from collections import defaultdict
from contextlib import closing, nullcontext
from datetime import datetime
from pathlib import Path

from kristal import Kristal, KristalError

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from vertical_context import ensure_im
from sync_catalog import (APP, CADENCE, DAY, USER, Client, SyncIssue, allowed, digest,
                          mark_seen, position, run, setup_preferences, verify)

INTERVAL = CADENCE["hi"]
STAR_INTERVAL = CADENCE["starred"]
PAGE = 50
BATCH = 20


def rich_text(body: dict) -> str:
    elements = {e.get("id"): e for e in body.get("elements", []) if isinstance(e, dict)}

    def render(node: dict) -> str:
        element = elements.get(node.get("id"), {})
        parts = [render(child) for child in node.get("children", [])]
        if parts:
            return "".join(parts) + ("\n" if "paragraph" in element else "")
        for kind in ("text", "link", "mention", "at", "emoji", "code", "image"):
            value = element.get(kind)
            if isinstance(value, dict):
                label = value.get("text") or value.get("name") or value.get("title") or ""
                url = value.get("url") if kind == "link" else ""
                return " ".join(filter(None, [label, url])) or ("[图片]" if kind == "image" else "")
        return ""

    return render(body.get("root", {})).strip()


def extract(row: dict) -> str:
    """Keep message text, never retrieve card targets, file bodies or media URLs."""
    raw = row.get("data") or ""
    try:
        body = json.loads(raw)
    except (TypeError, ValueError):
        body = {}
    try:
        for key in ("plainText", "markdown", "stream"):
            text = body.get(key, {}).get("text")
            if isinstance(text, str) and text.strip():
                return text
        if "richText" in body:
            text = rich_text(body["richText"])
            if text:
                return text
        if "card" in body:
            card = body["card"]
            return card.get("description") or card.get("lastMessage") or row.get("abbrevContent") or "[卡片]"
        for key, label in (("file", "文件"), ("image", "图片"), ("video", "视频"), ("audio", "语音")):
            if key in body:
                return f"[{label}]" + (body[key].get("name") or "")
    except (AttributeError, TypeError, RecursionError):
        pass
    return row.get("abbrevContent") or f"[Hi 消息 {row.get('type', '')}]"


def message(row: dict, account: str) -> dict:
    sender = (row.get("creatorContactId") or "").casefold()
    when = datetime.fromtimestamp(position(row["sendTime"]) / 1000).astimezone()
    if not row.get("id") or not row.get("sendTime"):
        raise SyncIssue("消息缺少编号或发送时间。")
    info = {"seq": str(row["seq"])}
    if row.get("refId"):
        info["ref_id"] = str(row["refId"])
    topic = (row.get("threadContext") or {}).get("threadId")
    if topic:
        info["topic"] = str(topic)
    content = [{"type": "text", "text": extract(row)}, {"type": "json", "data": info}]
    result = dict(id=str(row["id"]), at=when.isoformat(), role="user" if sender == account else "participant",
                  message_type=str(row.get("type") or "unknown"), content=content)
    if sender:
        result["sender"] = dict(id=digest(sender)[:32], name=row.get("creatorName") or "")
    return result


def save(k: Kristal, account: str, stream: sqlite3.Row, rows: list[dict]) -> int:
    # Stable partitions make a replay safe even if the upstream page has shifted.
    parts = defaultdict(list)
    thread = digest(stream["chat"] + "/" + stream["topic"])
    for row in rows:
        if str(row.get("category")) == "2" or str(row.get("recallFlag")) == "1":
            continue
        msg = message(row, account)
        size = len(json.dumps(msg, ensure_ascii=False).encode())
        part = str(position(row["seq"]) // 64) if size < 16000 else "long-" + digest(msg["id"])[:32]
        parts[part].append(msg)
    items = []
    for part, messages in parts.items():
        context = dict(chat_id=stream["chat"], chat_type=stream["kind"], topic=stream["topic"])
        items.append(dict(schema_version="1.0", kind_version="1", kind="conversation", subtype="chat.im",
                          source={"origin": "hi"}, visibility="app", thread_id=thread, external_id=thread + "-" + part,
                          occurred_at=messages[0]["at"], payload=dict(title=stream["name"] or "Hi",
                          context_info=context, messages=messages)))
    if items:
        results = k.add(user_id=USER, items=items)
        if len(results) != len(items) or any(r["status"] not in {"accepted", "duplicate", "updated"} for r in results):
            raise SyncIssue("Kristal 未完整接收消息，已保留上次进度。")
    return sum(map(len, parts.values()))


def setup(db: sqlite3.Connection) -> None:
    setup_preferences(db)
    db.executescript("""
        CREATE TABLE IF NOT EXISTS discovery (
            id INTEGER PRIMARY KEY, cursor TEXT, refreshed INTEGER DEFAULT 0, finished INTEGER DEFAULT 0);
        INSERT OR IGNORE INTO discovery(id) VALUES(1);
        CREATE TABLE IF NOT EXISTS star_check(id INTEGER PRIMARY KEY, refreshed INTEGER DEFAULT 0);
        INSERT OR IGNORE INTO star_check(id) VALUES(1);
        CREATE TABLE IF NOT EXISTS streams (
            chat TEXT, topic TEXT DEFAULT '', name TEXT, kind TEXT, pos TEXT,
            low TEXT, high TEXT, fresh INTEGER DEFAULT 1, history INTEGER DEFAULT 1,
            checked INTEGER DEFAULT 0, visited INTEGER DEFAULT 0, retry INTEGER DEFAULT 0,
            saved INTEGER DEFAULT 0, PRIMARY KEY(chat,topic));
        INSERT OR IGNORE INTO preferences(id) SELECT chat FROM streams WHERE topic='';
        CREATE TRIGGER IF NOT EXISTS resume_chat AFTER UPDATE OF mode ON preferences
            WHEN NEW.mode!='excluded' AND (OLD.mode='excluded' OR NEW.mode='focus') BEGIN
                UPDATE streams SET fresh=1,retry=0 WHERE chat=NEW.id AND (topic='' OR OLD.mode='excluded');
            END;
    """)
    if db.execute("PRAGMA user_version").fetchone()[0] == 0:
        db.executescript("""
            BEGIN IMMEDIATE;
            CREATE TABLE hi_scope(kind TEXT PRIMARY KEY, enabled INTEGER NOT NULL CHECK(enabled IN (0,1)));
            INSERT INTO hi_scope VALUES('1',1),('2',1),('service',0);
            CREATE TABLE hi_activity(chat TEXT PRIMARY KEY, service INTEGER NOT NULL DEFAULT 0,
                spoken INTEGER NOT NULL DEFAULT 0);
            DROP VIEW IF EXISTS eligible;
            DROP VIEW IF EXISTS directory;
            CREATE VIEW directory AS
                SELECT s.chat AS id,s.name AS title,c.kind,s.pos AS sortkey,'' AS subtitle,
                       coalesce(a.spoken,0) AS spoken
                FROM streams s LEFT JOIN hi_activity a ON a.chat=s.chat
                JOIN hi_scope c ON c.kind=CASE WHEN s.kind='2' THEN '2'
                    WHEN a.service=1 THEN 'service' ELSE '1' END
                WHERE s.topic='' AND c.enabled=1;
            CREATE VIEW eligible AS
                SELECT s.*,coalesce(p.mode='focus',0) AS focused,d.spoken
                FROM streams s JOIN directory d ON d.id=s.chat LEFT JOIN preferences p ON p.id=s.chat
                WHERE p.id IS NULL OR (p.listed=1 AND p.mode!='excluded');
            CREATE TRIGGER resume_scope AFTER UPDATE OF enabled ON hi_scope
                WHEN NEW.enabled AND NOT OLD.enabled BEGIN
                    UPDATE streams SET fresh=1,retry=0 WHERE chat IN
                        (SELECT id FROM directory WHERE kind=NEW.kind);
                END;
            UPDATE discovery SET cursor=NULL,finished=0,refreshed=0;
            PRAGMA user_version=1;
            COMMIT;
        """)


def classify(db: sqlite3.Connection, chats: list[dict]) -> None:
    # Recent chats expose the recipient contact, not an explicit account-type flag.
    # Keep only the derived class. Missing identifiers must not undo a known classification.
    flags = []
    for chat in chats:
        if str(chat.get("chatType")) != "1":
            continue
        contact = chat.get("recipientContactId")
        if not isinstance(contact, str) or contact.count("@") != 1:
            continue
        local, domain = contact.strip().casefold().split("@")
        if local and domain:
            flags.append((str(chat["id"]), domain in {"bot.com", "customer.com"}))
    db.executemany("""INSERT INTO hi_activity(chat,service) VALUES(?,?)
        ON CONFLICT(chat) DO UPDATE SET service=excluded.service""", flags)


def enabled(db: sqlite3.Connection, chat: str) -> bool:
    return allowed(db, chat) and db.execute("SELECT 1 FROM directory WHERE id=?", (chat,)).fetchone() is not None


def note_spoken(db: sqlite3.Connection, times: dict[str, int]) -> None:
    db.executemany("""INSERT INTO hi_activity(chat,spoken) VALUES(?,?)
        ON CONFLICT(chat) DO UPDATE SET spoken=max(spoken,excluded.spoken)""", times.items())


def record_speech(db: sqlite3.Connection, chat: str, rows: list[dict], account: str) -> None:
    latest = max((position(r["sendTime"]) for r in rows if str(r.get("category")) != "2"
                  and str(r.get("recallFlag")) != "1"
                  and (r.get("creatorContactId") or "").casefold() == account), default=0)
    if latest:
        note_spoken(db, {chat: latest})


def upgrade(db: sqlite3.Connection, folder: Path, client: Client, account: str, active, now: int) -> None:
    if db.execute("PRAGMA user_version").fetchone()[0] != 1:
        return
    # Existing accounts have no recipient classes or participation timestamps yet.
    if db.execute("SELECT 1 FROM streams LIMIT 1").fetchone():
        while True:
            discover(db, client, now, False, account, active)
            if not db.execute("SELECT cursor FROM discovery").fetchone()[0]:
                break
        times = {}
        if (folder / "Kristal" / "kristal.db").exists():
            with Kristal(app=APP, data_dir=folder / "Kristal", storage="sqlite", pipeline="off",
                         llm_provider="mock", log_level="ERROR") as k:
                page = 1
                while True:
                    if not active():
                        raise SyncIssue("同步已停止。")
                    result = k.items(USER, owner_app_ids=[APP], page=page, page_size=100,
                                     purpose="核对群聊中本人最近发言时间")
                    if not result["complete"]:
                        raise SyncIssue("本机历史记录读取不完整，请稍后重试。")
                    for item in result["items"]:
                        payload = item["payload"]
                        info = payload.get("context_info") or {}
                        if str(info.get("chat_type")) != "2":
                            continue
                        chat = info["chat_id"]
                        for msg in payload["messages"]:
                            if msg["role"] == "user":
                                ms = round(datetime.fromisoformat(msg["at"]).timestamp() * 1000)
                                times[chat] = max(times.get(chat, 0), ms)
                    if not result["has_more"]:
                        break
                    page += 1
        verify(client, account, active)
        with db:
            note_spoken(db, times)
    db.execute("PRAGMA user_version=2")


def star_due(db):
    if db.execute("SELECT 1 FROM eligible WHERE focused AND topic='' LIMIT 1").fetchone():
        return db.execute("SELECT refreshed FROM star_check").fetchone()[0] + STAR_INTERVAL
    return None


def check_stars(db, client, now, account, active):
    # One recent-chat head covers every star. Leave ordinary positions for the five-minute check.
    chats = client.page("im:recent-chats", "--page-size", "40")
    positions = {str(c["id"]): str(position(c["pos"])) for c in chats}
    updates = [(positions[s["chat"]], s["chat"]) for s in
               db.execute("SELECT chat,pos FROM eligible WHERE focused AND topic=''")
               if s["chat"] in positions and positions[s["chat"]] != s["pos"]]
    if updates and account is not None:
        verify(client, account, active)
    with db:
        db.executemany("UPDATE streams SET pos=?,fresh=1 WHERE chat=? AND topic=''", updates)
        db.execute("UPDATE star_check SET refreshed=?", (now,))


def discover(db: sqlite3.Connection, client: Client, now: int, force: bool,
             account: str | None = None, active=None) -> bool:
    state = db.execute("SELECT * FROM discovery").fetchone()
    full = not state["cursor"] and now - state["finished"] >= DAY
    scans = []
    if force or full or now - state["refreshed"] >= INTERVAL:
        scans.append(None)
    if state["cursor"]:
        scans.append(state["cursor"])
    stars = star_due(db)
    checked_stars = None not in scans and stars is not None and stars <= now
    if checked_stars:
        check_stars(db, client, now, account, active)
    pages = []
    for cursor in scans:
        args = ["--page-size", "40"]
        if cursor:
            args.extend(["--end-pos", cursor])
        chats = client.page("im:recent-chats", *args)
        end = str(min(position(c["pos"]) for c in chats)) if chats else None
        if cursor and end and position(end) >= position(cursor):
            raise SyncIssue("Hi 会话列表翻页停滞。")
        if any(not c.get("id") for c in chats):
            raise SyncIssue("Hi 会话缺少编号。")
        pages.append((cursor, end, chats))
    if pages and account is not None:
        verify(client, account, active)
    with db:
        if force:
            db.execute("UPDATE streams SET retry=0")

        if full:
            db.execute("UPDATE preferences SET seen=0")
        for cursor, end, chats in pages:
            db.executemany("""INSERT INTO streams(chat,name,kind,pos) VALUES(?,?,?,?)
                ON CONFLICT(chat,topic) DO UPDATE SET
                fresh=CASE WHEN pos != excluded.pos THEN 1 ELSE fresh END,
                pos=excluded.pos, name=excluded.name, kind=excluded.kind""",
                [(str(c["id"]), c.get("name"), c.get("chatType"), str(c["pos"])) for c in chats])
            classify(db, chats)
            mark_seen(db, (str(c["id"]) for c in chats))
            if not cursor:
                db.execute("UPDATE discovery SET refreshed=?", (now,))
                db.execute("UPDATE star_check SET refreshed=?", (now,))
            if cursor or full:
                db.execute("UPDATE discovery SET cursor=?, finished=?", (end, 0 if end else now))
                if not end:
                    db.execute("UPDATE preferences SET listed=seen")
    return checked_stars or bool(pages)


def plan(db: sqlite3.Connection, now: int) -> list[tuple[sqlite3.Row, bool]]:
    # Reserve capacity for both new traffic and older pages. One page per stream per pass.
    updates = db.execute("""SELECT * FROM eligible WHERE retry<=? AND high IS NOT NULL AND fresh
        ORDER BY focused DESC, checked, spoken DESC, length(pos) DESC, pos DESC LIMIT ?""", (now, BATCH)).fetchall()
    fresh = db.execute("""SELECT * FROM eligible WHERE retry<=? AND
        ((fresh AND high IS NULL) OR checked<=? OR (topic!='' AND checked<=?))
        ORDER BY focused DESC, fresh DESC, checked, spoken DESC, length(pos) DESC, pos DESC LIMIT ?""",
        (now, now-7*DAY, now-DAY, BATCH)).fetchall()
    past = db.execute("""SELECT * FROM eligible WHERE retry<=? AND history AND NOT fresh
        ORDER BY visited, focused DESC, spoken DESC, length(pos) DESC, pos DESC LIMIT ?""", (now, BATCH)).fetchall()
    result = []
    used = set()
    for i in range(max(len(updates), len(fresh), len(past))):
        for group in (updates, fresh, past):
            if i < len(group):
                s = group[i]
                key = (s["chat"], s["topic"])
                if key not in used:
                    used.add(key)
                    result.append((s, group is past))
    batch = result[:BATCH]
    if len(batch) == BATCH:
        # Even a sustained burst of priority traffic must leave room for quiet groups.
        oldest = db.execute("""SELECT * FROM eligible WHERE retry<=? AND (fresh OR checked<=? OR (topic!='' AND checked<=?))
            ORDER BY checked,visited,chat,topic LIMIT 1""", (now, now-7*DAY, now-DAY)).fetchone()
        if oldest and not any((s["chat"],s["topic"]) == (oldest["chat"],oldest["topic"]) for s, _ in batch):
            batch[-1] = (oldest, False)
    return batch


def fetch(client: Client, s: sqlite3.Row, past: bool) -> list[dict]:
    forward = not past and s["high"] is not None
    bound = s["high"] if forward else s["low"]
    args = ["--chat-id", s["chat"], "--limit", str(PAGE), "--order", "1" if forward else "2"]
    command = "im:messages"
    if s["topic"]:
        command = "im:thread-replies"
        args.extend(["--thread-id", s["topic"]])
    if bound is not None:
        flag = "--seq" if s["topic"] else ("--start-seq" if forward else "--end-seq")
        args.extend([flag, bound])
    rows = client.page(command, *args)
    by_seq = {}
    for row in rows:
        if str(row.get("chatId")) != s["chat"]:
            raise SyncIssue("Hi 消息和会话不匹配。")
        seq = position(row["seq"])
        if bound is not None and (seq <= position(bound) if forward else seq >= position(bound)):
            if seq == position(bound):
                continue
            raise SyncIssue("Hi 消息分页越界。")
        if seq in by_seq and by_seq[seq].get("id") != row.get("id"):
            raise SyncIssue("Hi 消息位置冲突。")
        by_seq[seq] = row
    return [by_seq[i] for i in sorted(by_seq)]


def commit(db: sqlite3.Connection, s: sqlite3.Row, past: bool, rows: list[dict], count: int, now: int) -> None:
    low, high = s["low"], s["high"]
    fresh, history = s["fresh"], s["history"]
    if rows:
        if past or low is None:
            low = str(rows[0]["seq"])
        if not past:
            fresh = int(high is not None)
            high = str(rows[-1]["seq"])
            history = int(bool(history) or s["low"] is None)
    elif past:
        history = 0
    else:
        fresh = 0
        if high is None:
            history = 0
    db.execute("""UPDATE streams SET low=?, high=?, fresh=?, history=?, saved=saved+?,
        checked=?, visited=?, retry=0 WHERE chat=? AND topic=?""",
        (low, high, fresh, history, count, s["checked"] if past else now, now, s["chat"], s["topic"]))
    if not s["topic"]:
        for row in rows:
            topic = (row.get("threadContext") or {}).get("threadId")
            if topic:
                db.execute("""INSERT INTO streams(chat,topic,name,kind,pos) VALUES(?,?,?,?,?)
                    ON CONFLICT(chat,topic) DO UPDATE SET fresh=1""",
                    (s["chat"], str(topic), s["name"], s["kind"], s["pos"]))


def stats(db: sqlite3.Connection, now: int) -> dict:
    saved, chats, pending, failed = db.execute("""SELECT coalesce(sum(saved),0),
        count(CASE WHEN topic='' AND saved>0 THEN 1 END),
        (SELECT count(*) FROM eligible WHERE history OR fresh),
        (SELECT count(*) FROM eligible WHERE retry>0) FROM streams""").fetchone()
    cursor, refreshed = db.execute("SELECT cursor,refreshed FROM discovery").fetchone()
    next_check = refreshed + INTERVAL
    star = star_due(db)
    if star is not None:
        next_check = min(next_check, star)
    return dict(messages=saved, chats=chats, pending=pending, failed=failed, discovering=bool(cursor),
                busy=bool(cursor or plan(db, now)), updated=now, nextCheck=next_check)


def sync(root: Path, pin: str, client: Client, active, force: bool = False) -> dict:
    account = client.account()
    if digest(account) != pin:
        raise SyncIssue("Hi 账号已切换。请切回原账号，或断开后连接新账号。")
    folder = root / pin
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    now = int(time.time())
    with closing(sqlite3.connect(folder / "progress.sqlite3")) as db:
        setup(db)
        upgrade(db, folder, client, account, active, now)
        discovered = discover(db, client, now, force, account, active)
        pages, errors = [], []
        for stream, past in plan(db, now):
            if not active():
                raise SyncIssue("同步已停止。")
            if not enabled(db, stream["chat"]):
                continue
            try:
                pages.append((stream, past, fetch(client, stream, past)))
            except (SyncIssue, ValueError, KeyError, TypeError) as error:
                errors.append((stream, error))
                if len(errors) >= 3:
                    break
        if pages:
            verify(client, account, active)
            archive = Kristal(app=APP, data_dir=folder / "Kristal", storage="sqlite", pipeline="off",
                              llm_provider="mock", log_level="ERROR") if any(rows for _, _, rows in pages) else nullcontext()
            with archive as k:
                if k is not None:
                    ensure_im(k)
                for stream, past, rows in pages:
                    if not active():
                        raise SyncIssue("同步已停止。")
                    try:
                        with db:
                            db.execute("BEGIN IMMEDIATE")
                            if not enabled(db, stream["chat"]):
                                continue
                            count = save(k, account, stream, rows) if rows else 0
                            if stream["kind"] == "2":
                                record_speech(db, stream["chat"], rows, account)
                            commit(db, stream, past, rows, count, now)
                    except (SyncIssue, KristalError, ValueError, TypeError, KeyError, OverflowError) as error:
                        errors.append((stream, error))
        with db:
            db.executemany("UPDATE streams SET retry=? WHERE chat=? AND topic=?",
                           [(now + 1800, s["chat"], s["topic"]) for s, _ in errors])
        result = stats(db, now)
        result["didCheck"] = not errors and (discovered or bool(pages))
        if errors:
            if not pages:
                result["busy"] = False
            error = errors[0][1]
            result["issue"] = str(error) if isinstance(error, SyncIssue) else "有消息未能保存，稍后重试。"
        elif result["failed"]:
            result["issue"] = "部分会话暂不可读，稍后重试。"
        return result


if __name__ == "__main__":
    run(sync)
