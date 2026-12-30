"""Project clocks from active connector libraries. Resolve text only on a day request."""

from __future__ import annotations

import json
import os
import re
import signal
import sqlite3
import stat
import sys
import time
from collections import Counter
from contextlib import closing
from datetime import datetime
from pathlib import Path
from tempfile import TemporaryDirectory

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from story_sources import APP, USER, digest, readonly

SOURCES = {"微信": "WeChat", "Hi": "Hi", "REDoc": "REDoc", "Sayver": "SayverSync"}


def identity(path, optional=False):
    try:
        info = path.lstat()
    except FileNotFoundError:
        if optional:
            return None
        raise
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1
            or path.resolve() != path):
        raise PermissionError("Invalid connector storage")
    return info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


def generation(path):
    if any(Path(str(path) + suffix).is_symlink() for suffix in ("-shm", "-journal")):
        raise PermissionError("Unexpected journal")
    return identity(path), identity(Path(str(path) + "-wal"), optional=True)


def sayver(root):
    """Only the active publisher's approved, completed recording and event classes."""
    status = root / "status.json"
    progress = root / "progress.sqlite3"
    stamp = identity(status), generation(progress)
    state = json.loads(status.read_bytes())
    if state.get("error") or state.get("pending"):
        return None
    if expiry := state.get("grant_expires"):
        if datetime.fromisoformat(expiry).timestamp() <= time.time():
            return None
    with closing(readonly(progress)) as db:
        jobs = {name: json.loads(value) for name, value in db.execute("""
            SELECT name,value FROM jobs WHERE name IN
            ('account','published','dirty','disabled','mcp_capabilities','unavailable')""")}
    if jobs.get("dirty") or not jobs.get("published"):
        return None
    off = set(jobs["disabled"]) | set(state["disabled"]) | set(state["unavailable"]) | set(jobs.get("unavailable", []))
    info = jobs.get("mcp_capabilities")
    if not info:
        # A historical local export cannot certify the current grant.
        return None
    active = set()
    for kind, scope, record in (("event", "events:read", "events"), ("transcript", "transcripts:read", "recordings"),
                                ("audio", "audio:read", "recordings")):
        tools = {"list_days", "read_records"}
        if kind == "transcript":
            tools.add("read_transcript")
        if kind == "audio":
            tools.add("play_audio")
        if kind not in off and scope in info["scopes"] and record in info["records"] and tools <= set(info["tools"]):
            active.add(kind)
    if "recording" in off:
        active -= {"transcript", "audio"}
    if "audio" in active or "transcript" in active:
        active.add("recording")
    if not active:
        return None
    return jobs["account"], (active, jobs["published"]), stamp


def scope(support, source):
    if support.is_symlink():
        raise PermissionError("Unexpected connector root")
    support = support.resolve()
    root = support / SOURCES[source]
    if source == "Sayver":
        current = sayver(root)
        if not current:
            return None
        pin, allowed, stamp = current
    else:
        marker = root / "connected"
        stamp = [identity(marker)]
        pin = marker.read_text().strip()
        summary = root / "summary.json"
        stamp.append(identity(summary, optional=True))
        if stamp[-1] and json.loads(summary.read_bytes()).get("pin") not in (None, pin):
            return None
        if source == "微信":
            stamp.append(identity(root / "enabled"))
            if (root / "enabled").read_text().strip() != pin:
                return None
    if not re.fullmatch("[a-f0-9]{64}", pin):
        return None
    account = (support / "Sayver" if source == "Sayver" else root) / pin
    if source != "Sayver":
        progress = account / "progress.sqlite3"
        stamp.append(generation(progress))
        if source == "微信":
            return progress, None, stamp
        with closing(readonly(progress)) as db:
            if source == "Hi":
                allowed = {digest(chat + "/" + topic) for chat, topic in db.execute("""
                    SELECT e.chat,e.topic FROM eligible e JOIN preferences p ON e.chat=p.id
                    WHERE p.listed=1 AND p.mode IN ('normal','focus')""")}
            else:
                allowed = {digest(key): version for key, version in db.execute("SELECT id,version FROM eligible")}
    archive = account / "Kristal/kristal.db"
    return archive, allowed, (stamp, generation(archive))


def entry(source, key, at, title, body):
    return dict(source=source, id=digest(source + "|" + key), date=at, title=title or source, body=body)


def wechat(path, day):
    with closing(readonly(path)) as db:
        if not day:
            return [(at / 1000, count) for at, count in db.execute("""
                SELECT min(m.sent),count(*) FROM messages m JOIN eligible e ON e.id=m.chat
                WHERE m.sent>0 GROUP BY m.sent/60000""")]
        rows = db.execute("""
            SELECT m.chat,m.mid,m.sent,e.title,m.sender,m.body FROM messages m JOIN eligible e ON e.id=m.chat
            WHERE m.sent>=? AND m.sent<? ORDER BY m.sent DESC,m.chat DESC,m.mid DESC""",
                          (int(day[0] * 1000), int(day[1] * 1000)))
        return [entry("微信", json.dumps([chat, mid]), at / 1000, title,
                      (sender + "　" if sender else "") + body) for chat, mid, at, title, sender, body in rows]


def approved(db, source, allowed):
    """Use the SDK's decisions for both the item and each individual message."""
    from kristal.domain.access.reading import Decision, ReadContext, judge_item
    from kristal.domain.models import App, ItemRecord, PermissionRecord

    app = db.execute("""SELECT app_id,name,owner,account_domain,read_scopes,trust,status
                        FROM kristal_apps WHERE app_id=? AND account_domain='default'""", (APP,)).fetchone()
    if not app or app[-1] != "active":
        return
    context = ReadContext(App(*app[:4], json.loads(app[4] or "[]"), *app[5:]))
    grants = [PermissionRecord(*p[:9], json.loads(p[9]) if p[9] else None, p[10]) for p in db.execute("""
        SELECT permission_id,account_domain,user_id,owner_app_id,grantee_app_id,level,set_by,
               updated_at,scope,item_ids,session_id FROM kristal_permissions
        WHERE account_domain='default' AND user_id=?""", (USER,))]
    if source == "Sayver":
        # Match the sync publisher's fingerprint after a complete atomic swap.
        rows = list(db.execute("""SELECT item_id,version,visibility,owner_app_id,user_id,updated_at
                                  FROM kristal_items ORDER BY item_id"""))
        if grants or digest(json.dumps(rows, ensure_ascii=False, separators=(",", ":"))) != allowed[1]:
            return
    live = "AND deleted_ms IS NULL" if any(r[1] == "deleted_ms" for r in db.execute("PRAGMA table_info(kristal_items)")) else ""
    db.row_factory = sqlite3.Row
    for row in db.execute(f"""
        SELECT item_id,account_domain,user_id,owner_app_id,kind,subtype,external_id,schema_version,
               kind_version,visibility,visibility_source,created_at,updated_at,occurred_at,version,thread_id,
               json_extract(metadata,'$.record_type') AS category, json_extract(metadata,'$.source_hash') AS fingerprint
        FROM kristal_items WHERE account_domain='default' AND user_id=? AND owner_app_id=?
        AND visibility IN ('app','domain') {live}""", (USER, APP)):
        fields = dict(row)
        category, fingerprint = fields.pop("category"), fields.pop("fingerprint")
        if source == "Hi":
            if row["thread_id"] not in allowed or row["subtype"] != "chat.im":
                continue
        elif source == "REDoc":
            if not fingerprint or allowed.get(row["external_id"]) != fingerprint or row["subtype"] != "doc":
                continue
        elif category not in allowed[0] or category not in ("event", "recording", "transcript"):
            continue
        item = ItemRecord(**fields, payload={})
        if judge_item(item, grants, context)[0] == Decision.ALLOW:
            yield item, grants, context


def clocks(db, source, allowed):
    from kristal.domain.access.reading import Decision, judge_item

    conversations = {}
    for item, grants, context in approved(db, source, allowed):
        if item.kind == "document":
            yield item, datetime.fromisoformat(item.occurred_at).timestamp()
        elif item.kind == "conversation":
            conversations[item.item_id] = item, grants, context
    if not conversations:
        return
    # A single partition can contain turns on different days. Only SQLite sees
    # the message JSON on this path. Do not return any text or sender names.
    clocks = db.execute("""
        SELECT i.item_id,json_extract(m.value,'$.at'),json_extract(m.value,'$.visibility')
        FROM kristal_items i JOIN json_each(i.payload,'$.messages') m
        WHERE i.account_domain='default' AND i.user_id=? AND i.owner_app_id=?
        AND i.item_id IN (SELECT value FROM json_each(?))
        AND json_extract(m.value,'$.role') IN ('user','participant')
        AND NOT coalesce(json_extract(m.value,'$.withheld'),0)
    """, (USER, APP, json.dumps(list(conversations))))
    for key, raw, visibility in clocks:
        item, grants, context = conversations[key]
        if visibility and judge_item(item, grants, context, visibility=visibility)[0] != Decision.ALLOW:
            continue
        if raw:
            yield item, datetime.fromisoformat(raw).timestamp()


def plain(blocks):
    return "\n".join(b["text"] for b in blocks if b.get("type") == "text" and not b.get("withheld"))


def material(source, item, day):
    if item.get("withheld") or item["owner_app_id"] != APP or item["visibility"] not in ("app", "domain"):
        return
    key, payload = item["item_id"], item["payload"]
    title = payload.get("title") or source
    if item["kind"] == "document":
        at = datetime.fromisoformat(item["occurred_at"]).timestamp()
        if day[0] <= at < day[1]:
            yield entry(source, key, at, title, plain(payload.get("content", [])))
        return
    for message in payload.get("messages", []):
        if message.get("withheld") or message.get("role") not in ("user", "participant") or not message.get("at"):
            continue
        at = datetime.fromisoformat(message["at"]).timestamp()
        if not day[0] <= at < day[1]:
            continue
        name = "我" if message["role"] == "user" else (message.get("sender") or {}).get("name", "")
        body = plain(message.get("content", []))
        yield entry(source, key + "/" + message["id"], at, title, (name + "　" if name else "") + body)


def details(db, source, selected, day):
    """Use the SDK on the same read snapshot as the catalog, without touching the live library."""
    from kristal import Kristal

    keys = list(selected)
    if not keys:
        return
    with TemporaryDirectory() as temp:
        with closing(sqlite3.connect(Path(temp) / "kristal.db")) as copy:
            db.backup(copy)
        with Kristal(app=APP, data_dir=temp, storage="sqlite", pipeline="off",
                     llm_provider="mock", log_level="ERROR") as reader:
            for offset in range(0, len(keys), 64):
                batch = keys[offset:offset + 64]
                reply = reader.get_items(USER, batch, purpose="查看本机时间线当天资料")
                if reply["not_found"] or [item["item_id"] for item in reply["items"]] != batch:
                    raise ValueError("Connector version changed")
                for item in reply["items"]:
                    if item["version"] != selected[item["item_id"]]:
                        raise ValueError("Stale connector item")
                    yield from material(source, item, day)


def project(path, source, allowed, day):
    if source == "微信":
        return wechat(path, day)
    with closing(readonly(path)) as db:
        db.execute("BEGIN")
        stream = clocks(db, source, allowed)
        if day:
            selected = {item.item_id: item.version for item, at in stream if day[0] <= at < day[1]}
            return list(details(db, source, selected, day))
        bins = Counter()
        for _, at in stream:
            if at > 0:
                bins[int(at // 60) * 60] += 1
        return list(bins.items())


def read(support, source=None, day=None):
    result = []
    valid = {}
    for name in [source] if source else SOURCES:
        try:
            before = scope(support, name)
            if not before:
                continue
            path, allowed, _ = before
            rows = project(path, name, allowed, day)
            after = scope(support, name)
            if after != before:
                # SQLite may create an empty WAL on the first read. Re-select
                # once, only within the same account and identical access scope.
                if after and after[:2] == before[:2]:
                    rows = project(path, name, allowed, day)
                    before, after = after, scope(support, name)
                if after != before:
                    if day:
                        raise PermissionError("Connector changed")
                    continue
        except FileNotFoundError:
            continue
        except (OSError, sqlite3.Error, KeyError, ValueError, TypeError):
            if day:
                raise
            # One unavailable or updating connector must not hide the others.
            continue
        if day:
            result.extend(rows)
        else:
            valid[name] = after
            result.extend(dict(source=name, at=at, count=n) for at, n in rows)
    if day:
        result.sort(key=lambda row: (row["date"], row["id"]), reverse=True)
        return result
    # An earlier source may have been withdrawn while scanning the others.
    live = set()
    for name, stamp in valid.items():
        try:
            if scope(support, name) == stamp:
                live.add(name)
        except (OSError, sqlite3.Error, KeyError, ValueError, TypeError):
            continue
    return [row for row in result if row["source"] in live]


if __name__ == "__main__":
    os.umask(0o077)
    # Normal Swift task cancellation must unwind TemporaryDirectory too.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    args = sys.argv[2:]
    if args:
        name, start, end = args
        bounds = float(start), float(end)
        if name not in SOURCES or not 0 < bounds[1] - bounds[0] <= 26 * 3600:
            sys.exit(1)
        result = read(Path(sys.argv[1]), name, bounds)
    else:
        result = read(Path(sys.argv[1]))
    print(json.dumps(result, ensure_ascii=False, separators=(",", ":"), allow_nan=False))
