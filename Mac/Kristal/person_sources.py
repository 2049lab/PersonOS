"""Mac-only identity inputs. Never publish WeChat or imported messages to the archive."""
from __future__ import annotations

import json
import os
import re
import sqlite3
import tempfile
from contextlib import closing

from memory_attribution import person_name
from story_sources import digest, readonly
from timeline_connectors import generation, identity, scope

FEISHU = "PersonFeishu.json"
LIMIT = 8 * 1024 * 1024
HISTORY = 96


def snapshot(support):
    """Existing live grant and independently removable local copies. Pin each read."""
    result = {}
    for kind in ("WeChat", "WeChatImport", "FeishuImport"):
        try:
            if kind == "WeChat":
                current = scope(support, "微信")
                if current:
                    path, _, stamp = current
                    result[kind] = (path, path.parent.name, stamp)
            elif not support.is_symlink():
                if kind == "WeChatImport":
                    path = support.resolve() / "WeChat/Imported/messages.sqlite3"
                    stamp = generation(path)
                    with closing(readonly(path)) as db:
                        row = db.execute("select account from owner where id=1").fetchone()
                    if row and re.fullmatch("[0-9a-f]{64}", row[0]):
                        result[kind] = (path, row[0], stamp)
                else:
                    path = support.resolve() / "Insights" / FEISHU
                    stamp = identity(path)
                    if not path.stat().st_mode & 0o077 and stamp[1] <= LIMIT:
                        result[kind] = (path, "", stamp)
        except (OSError, ValueError, sqlite3.Error, TypeError, KeyError):
            continue
    return result


def fingerprint(state):
    return digest(json.dumps([(key, pin, stamp) for key, (_, pin, stamp) in state.items()]))


def _event(account, name, alias, mid, sent, text, me):
    key = digest(json.dumps([account, name, mid, sent, text, me], ensure_ascii=False))
    return dict(id=key, name=name, alias=alias, at=sent / 1000, quote=text[:240],
                source="contact:" + account + ":" + key, offset=0, me=me, excerpt=len(text) > 240)


def _private(text):
    return isinstance(text, str) and bool(text.strip()) and not re.fullmatch(r"\[[^\]]+\]", text.strip())


def _wechat(db, name, pin, wanted):
    live = name == "WeChat"
    relation = "eligible" if live else "chats"
    fields = "raw" if live else "direction,category"
    # Old timeline-only caches lack a speaker direction. Never guess from
    # display strings ("我", a peer name or a chat title), or block other apps.
    columns = {r[1] for r in db.execute("pragma table_info(messages)")}
    if not {"chat", "sent", "mid", "sender", "body", *fields.split(",")} <= columns:
        return
    if not {"id", "title", "kind"} <= {r[1] for r in db.execute(f"pragma table_info({relation})")}:
        return
    for chat, title in db.execute(f"select id,title from {relation} where cast(kind as text)='1'"):
        if not chat or not isinstance(chat, str):
            continue
        account = digest(f"{name}/{pin}/{chat}")
        if wanted and account != wanted:
            continue
        peers, events = set(), []
        for mid, sent, sender, body, *extra in db.execute(f"""
                select mid,sent,sender,body,{fields} from messages where chat=?
                order by sent desc,mid desc limit ?""", (chat, HISTORY)):
            if not mid or type(sent) is not int or not 0 < sent < 10**14 or not _private(body):
                continue
            if live:
                try:
                    row = json.loads(extra[0])
                    if (not isinstance(row, dict) or row.get("conversationId") != chat or row.get("id") != mid
                            or int(row.get("sentAtUnixMs", 0)) != sent or row.get("withheld")
                            or row.get("deleted") or row.get("revoked")
                            or (row.get("text") or row.get("voiceTranscript")) != body):
                        continue
                    direction, category = row.get("direction"), row.get("kind")
                    if direction == 1 and row.get("senderId"):
                        peers.add(str(row["senderId"]))
                except (TypeError, ValueError):
                    continue
            else:
                direction, category = extra
            if type(direction) is not int or direction not in (1, 2) or category in ("system", "recalled"):
                continue
            alias = person_name(sender) if direction == 1 and sender != chat else ""
            if direction == 1 and (not alias or alias in ("我", "系统")):
                alias = person_name(title) if title != chat else ""
            if direction == 1 and not alias:
                continue
            event = _event(account, name, alias, mid, sent, body, direction == 2)
            if wanted:
                event.update(quote=body[:8000], excerpt=len(body) > 8000)
            events.append(event)
        if len(peers) > 1 or {e["me"] for e in events} != {True, False}:
            continue
        # A directory rename may precede a new message. Preserve the original sender name too.
        newest = next(e for e in events if not e["me"])
        current = person_name(title) if title != chat else ""
        if current and current != newest["alias"]:
            newest["previousAlias"] = newest["alias"]
            newest["alias"] = current
        yield account, events


def _feishu(raw):
    """Normalize a user-selected, explicit p2p export. No CLI, credentials or network."""
    if not isinstance(raw, str) or len(raw.encode()) > LIMIT:
        raise ValueError("Invalid export")
    data = json.loads(raw)
    if not isinstance(data, dict) or data.get("version") != 1 or data.get("source") != "feishu":
        raise ValueError("Unsupported export")
    owner = data["owner_open_id"]
    if not isinstance(owner, str) or not re.fullmatch(r"ou_[a-zA-Z0-9_-]+", owner):
        raise ValueError("Missing owner")
    result, chats, seen = {}, set(), set()
    for chat in data["chats"]:
        if chat["chat_type"] != "p2p" or chat.get("withheld"):
            continue
        peer, key = chat["peer_open_id"], chat["chat_id"]
        if (not isinstance(key, str) or not key or key in chats or peer == owner
                or not re.fullmatch(r"ou_[a-zA-Z0-9_-]+", peer)):
            raise ValueError("Ambiguous chat")
        chats.add(key)
        account = feishu_key(digest(owner), peer)
        events = []
        for row in chat["messages"]:
            if (row.get("deleted") or row.get("withheld") or row.get("revoked") or row.get("msg_type") != "text"
                    or row.get("sender", {}).get("sender_type", "user") != "user"):
                continue
            sender = row["sender"]
            author = sender["id"]
            mid, sent = row["message_id"], int(row["create_time"])
            if (sender.get("id_type") != "open_id" or author not in (peer, owner)
                    or row.get("chat_id") != key or not isinstance(mid, str) or not mid or mid in seen
                    or not 0 < sent < 10**14):
                raise ValueError("Ambiguous message")
            seen.add(mid)
            body = row["body"]["content"]
            text = (json.loads(body) if isinstance(body, str) else body)["text"]
            alias = person_name(sender.get("name") or chat.get("peer_name")) if author == peer else ""
            if not _private(text) or (author == peer and not alias):
                continue
            events.append(_event(account, "FeishuImport", alias, mid, sent, text, author == owner))
        if {e["me"] for e in events} == {True, False}:
            result.setdefault(account, []).extend(events)
    for key, events in result.items():
        result[key] = sorted(events, key=lambda e: -e["at"])[:HISTORY]
    result = {k: v for k, v in result.items() if {e["me"] for e in v} == {True, False}}
    normalized = json.dumps(result, ensure_ascii=False, separators=(",", ":")).encode()
    if not result or len(normalized) > LIMIT:
        raise ValueError("No eligible direct chat or oversized export")
    return normalized


def feishu_key(owner, peer):
    return digest("Feishu/" + owner + "/" + digest("Feishu/sender/" + peer)[:32])


def update_import(directory, operation, value):
    path = directory / FEISHU
    if operation == "removeFeishu":
        path.unlink(missing_ok=True)
        return
    raw = _feishu(value)
    with tempfile.NamedTemporaryFile(dir=directory, delete=False) as f:
        from pathlib import Path
        temp = Path(f.name)
        try:
            f.write(raw)
            f.flush()
            os.fsync(f.fileno())
            temp.replace(path)
        finally:
            temp.unlink(missing_ok=True)


def channels(state, wanted=None):
    for name, (path, pin, _) in state.items():
        if name == "FeishuImport":
            records = json.loads(path.read_bytes())
            for key, events in records.items():
                if not wanted or wanted == key:
                    yield key, events
        else:
            with closing(readonly(path)) as db:
                db.execute("begin")
                yield from _wechat(db, name, pin, wanted)


def original(support, key, stamp):
    match = re.fullmatch("contact:([0-9a-f]{64}):[0-9a-f]{64}", key)
    if not match:
        return dict(status="invalid")
    state = snapshot(support)
    for _, events in channels(state, match[1]):
        events = sorted(events, key=lambda e: e["at"])
        for i, event in enumerate(events):
            if event["source"] == key and snapshot(support) == state:
                return dict(status="ready", stamp=stamp, conversation=events[max(0, i-3):i+4])
    return dict(status="changed")


def feishu_conversation(folder, payload, turns):
    """Existing authorized Kristal chat.im. Require a pinned owner and actual sender roles."""
    context = payload.get("context_info") or {}
    if (not folder or payload.get("withheld") or str(context.get("chat_type")) not in ("1", "p2p")
            or not re.fullmatch("[a-f0-9]{64}", folder.parent.name)):
        return [], []
    pin = folder.parent.name
    from datetime import datetime
    by_id = {}
    for message in payload.get("messages", []):
        if message.get("withheld") or not isinstance(message.get("id"), str):
            continue
        if message["id"] in by_id:
            return [], []
        by_id[message["id"]] = message
    pos, peers, own, others = 0, set(), [], []
    for turn in turns:
        start = pos + len(turn["at"]) + len(turn["role"]) + 2
        pos = start + len(turn["text"]) + 1
        sender = by_id[turn["id"]].get("sender") or {}
        if not isinstance(sender, dict) or sender.get("withheld"):
            continue
        uid = sender.get("id")
        if not isinstance(uid, str) or not uid or sender.get("sender_type", "user") != "user":
            continue
        try:
            when = datetime.fromisoformat(turn["at"].replace("Z", "+00:00"))
        except ValueError:
            continue
        if when.tzinfo is None:
            continue
        me = uid in (pin, pin[:32]) or digest(uid) == pin
        if turn["role"] == "user" and me:
            own.append(dict(start=start, at=turn["at"], text=turn["text"]))
        elif turn["role"] == "participant" and not me:
            peers.add(uid)
            if alias := person_name(sender.get("name")):
                others.append((feishu_key(pin, uid), alias, when.timestamp(), start, turn["text"][:240]))
    return (others[-HISTORY:], own[-HISTORY:]) if own and len(peers) == 1 and others else ([], [])
