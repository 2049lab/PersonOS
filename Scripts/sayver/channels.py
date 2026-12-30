"""One local choice per user-visible category, applied before caching and publishing."""

from __future__ import annotations

import hashlib
import json
import sqlite3
from contextlib import closing

from mcp import ROOT, STATE, Failure, atomic

# Cache entries, background requests, new documents and older archive types share a switch.
GROUPS = {
    "recording": ("录音目录", "recording"),
    "audio": ("录音原声", "segments"),
    "transcript": ("逐字稿", "transcript"),
    "event": ("事件与摘要", "event", "coverage"),
    "todo": ("待办", "todo"),
    "activities": ("事件场景", "activities", "scene"),
    "clips": ("声音片段信息", "clips"),
    "profile": ("个人画像与历史版本", "profile", "current"),
    "relations": ("人物、关系与共同经历", "graph", "person", "shared", "social_card", "social_evidence"),
    "life": ("人生事件与事实", "life", "fact"),
    "chapter": ("日月年叙事", "chapter"),
    "letter": ("人生来信", "letter"),
}
OWNER = {kind: group for group, (_, *kinds) in GROUPS.items() for kind in kinds}


# Choices correspond to outputs. A read grant can back several independent choices.
FEATURES = {
    "transcript": (
        "transcripts:read",
        "原始转写",
        "逐字稿、说话人和发言时间",
        ("list_days", "read_records", "read_transcript"),
    ),
    "event": ("events:read", "事件与摘要", "录音标题、事件时间和内容摘要", ("list_days", "read_records")),
    "activities": ("activity:read", "事件场景", "场景标签和对应时段", ("list_days", "read_records")),
    "audio": (
        "audio:read",
        "录音原声",
        "仅播放时读取音频，不在后台下载",
        ("list_days", "read_records", "play_audio"),
    ),
    "profile": ("portrait:read", "个人画像", "当前画像、历史变化和压力估计", ("read_memory",)),
    "life": ("timeline:read", "人生事件", "长期经历、事实、进展和计划", ("read_memory",)),
    "chapter": ("timeline:read", "日月年回顾", "按天、月和年整理的回顾", ("read_memory",)),
    "relations": ("relationships:read", "人物关系", "人物、关系图和共同经历", ("read_memory",)),
    "letter": ("letters:read", "人生来信", "当前来信和历史来信", ("read_memory",)),
    "todo": ("todos:read", "待办", "待办事项、截止日期和完成状态", ("list_todos",)),
    "clips": ("sounds:read", "声音收藏", "环境声音的类别和时间，不含音频", ("list_days", "list_sound_clips")),
}

MEMORY = {
    "profile": ("portrait", "portrait_history"),
    "life": ("life_events",),
    "chapter": ("day", "month", "year"),
    "relations": ("people", "graph"),
    "letter": ("letter", "letter_history"),
}

RECORDS = {"event": "events", "activities": "scenes", "audio": "recordings", "transcript": "recordings"}
ALL_SCOPES = frozenset(row[0] for row in FEATURES.values())
DEFAULT_DISABLED = sorted(set(GROUPS) - {"event"})


def scopes(db):
    off = disabled(db)
    return {spec[0] for key, spec in FEATURES.items() if key not in off}


def supported(info, key):
    if not info:
        return True
    scope, _, _, tools = FEATURES[key]
    if scope not in info["scopes"] or not set(tools).issubset(info["tools"]):
        return False
    if key in MEMORY:
        return set(MEMORY[key]).issubset(info["memory"])
    return key not in RECORDS or RECORDS[key] in info["records"]


def connection(c):
    return dict(
        tools=sorted(c.tools),
        scopes=sorted(c.scopes),
        memory=c.inputs.get("read_memory", {}).get("kind", {}).get("enum", []),
        records=c.inputs.get("read_records", {}).get("kind", {}).get("enum", []),
    )


SECTIONS = {
    "content": ("录音内容", ("transcript", "event", "activities")),
    "audio": ("录音原声", ("audio",)),
    "memory": ("个人记忆", ("profile", "life", "chapter")),
    "relations": ("人物关系", ("relations",)),
    "letter": ("人生来信", ("letter",)),
    "todo": ("待办", ("todo",)),
    "clips": ("声音收藏", ("clips",)),
}


def capabilities(db):
    row = db.execute("SELECT value FROM jobs WHERE name='mcp_capabilities'").fetchone()
    return json.loads(row[0]) if row else {}


def group_choices(db):
    off = disabled(db)
    info = capabilities(db)

    def option(key):
        scope, title, detail, required = FEATURES[key]
        return dict(
            id=key,
            title=title,
            detail=detail,
            scope=scope,
            tools=required,
            enabled=key not in off,
            available=supported(info, key),
        )

    result = []
    for key, (title, members) in SECTIONS.items():
        children = [option(member) for member in members]
        names = [child["title"] for child in children if child["enabled"]]
        if len(members) == 1:
            row = children[0]
            children = []
        else:
            row = dict(
                id=key,
                title=title,
                detail="、".join(names or [c["title"] for c in children]),
                enabled=bool(names),
                available=any(child["available"] for child in children),
            )
        result.append(
            dict(
                **row,
                partial=0 < len(names) < len(members),
                extra=key in ("todo", "clips"),
                children=children,
            )
        )
    return result


def expand(db, changes):
    """Apply only touched sections or individual choices, with no last-write-wins ambiguity."""
    updates = {}
    for key, value in changes.items():
        if type(value) is not bool or key not in SECTIONS and key not in FEATURES:
            raise ValueError("invalid-selection")
        members = SECTIONS[key][1] if key in SECTIONS else (key,)
        if updates.keys() & set(members):
            raise ValueError("overlapping-selection")
        updates.update(dict.fromkeys(members, value))
    if {"transcript", "audio"} & updates.keys():
        off = disabled(db)
        updates["recording"] = any(updates.get(k, k not in off) for k in ("transcript", "audio"))
    return updates


def disabled(db):
    row = db.execute("SELECT value FROM jobs WHERE name='disabled'").fetchone()
    values = json.loads(row[0]) if row else []
    if not isinstance(values, list) or not set(values) <= GROUPS.keys():
        raise Failure("invalid-selection")
    off = set(values)
    if "recording" in off:
        # Older installs had a single switch for discovery, playback and transcript access.
        off.update(("audio", "transcript"))
    return off


def enabled(db, kind):
    return OWNER.get(kind, kind) not in disabled(db)


def can_collect(db, kind):
    if not enabled(db, kind):
        return False
    key = OWNER.get(kind, kind)
    if key == "recording":
        return any(can_collect(db, k) for k in ("transcript", "audio"))
    return supported(capabilities(db), key)


def choices(db):
    off = disabled(db)
    return [dict(id=k, title=v[0], enabled=k not in off) for k, v in GROUPS.items()]


def scrub_events(db):
    # Strip embedded task fields from restored archives too.
    db.execute("""UPDATE cache SET body=json_remove(body,'$.todos','$.todos_partial')
                  WHERE kind='event' AND (json_type(body,'$.todos') IS NOT NULL
                  OR json_type(body,'$.todos_partial') IS NOT NULL)""")
    db.execute("DELETE FROM jobs WHERE name='partial_todos'")


def legacy_documents(account, kinds):
    """Older imports have no underlying sync cache. Retain just their public SDK inputs."""
    src = ROOT / "Sayver" / account / "Kristal/kristal.db"
    if not src.exists():
        return [], {}
    if src.resolve() != src:
        raise Failure("unsafe-library")
    docs = []
    with closing(sqlite3.connect(src.as_uri() + "?mode=ro", uri=True)) as lib:
        links = {}
        if "event" in kinds or "recording" in kinds:
            links = {
                key: ext
                for key, ext in lib.execute(
                    "SELECT json_extract(metadata,'$.sync_id'),external_id FROM kristal_items "
                    "WHERE json_extract(metadata,'$.record_type')=?",
                    (kinds[0],),
                )
                if key
            }
        lib.row_factory = sqlite3.Row
        for row in lib.execute("""SELECT kind,subtype,external_id,schema_version,kind_version,
             payload,source,metadata,visibility,occurred_at FROM kristal_items
             WHERE json_extract(metadata,'$.sync_id') IS NULL"""):
            item = dict(row)
            for field in ("metadata", "payload", "source"):
                item[field] = json.loads(item[field]) if item[field] else {}
            if item["metadata"]["record_type"] in kinds:
                docs.append(item)
    return docs, links


def selection(db, updates):
    if any(k not in GROUPS or type(v) is not bool for k, v in updates.items()):
        raise ValueError("invalid-selection")
    before = disabled(db)
    after = (before - set(updates)) | {k for k, v in updates.items() if not v}
    if "recording" in after:
        if updates.get("transcript") or updates.get("audio"):
            raise ValueError("recording-required")
        after.update(("transcript", "audio"))
    return after


def invalidate(db, features):
    """Recheck only the categories affected by a selection or a change in access."""
    for key in features:
        if key in MEMORY:
            import memory_sync

            memory_sync.reset(db, key)
        elif key == "todo":
            db.execute("DELETE FROM jobs WHERE name='todo_check'")
        else:
            if key in ("transcript", "audio"):
                if key == "audio" and can_collect(db, "transcript"):
                    continue
                key = "recording"
            db.execute("DELETE FROM jobs WHERE name=?", ("dated:" + key,))


def apply(db, updates):
    """Called under the sync lock and a transaction. Recovery files are never queried as context."""
    from collect import archive_zone, day, encode, get, mark

    before = disabled(db)
    after = selection(db, updates)
    if before == after:
        return False
    account = get(db, "account")
    if not account or len(account) != 64 or any(c not in "0123456789abcdef" for c in account):
        raise Failure("verify-account-first")
    folder = STATE / "paused"
    folder.mkdir(mode=0o700, exist_ok=True)
    if folder.resolve() != folder:
        raise Failure("unsafe-recovery-path")
    if "recording" in after - before:
        zone = archive_zone(db)
        anchors = []
        for rid, body in db.execute(
            "SELECT key,body FROM cache WHERE kind='recording' ORDER BY observed LIMIT 3"
        ):
            anchors.append(
                [str(day(json.loads(body)["started_at"], zone)), hashlib.sha256(rid.encode()).hexdigest()]
            )
        mark(db, "anchors", anchors)
    if "todo" in after:
        scrub_events(db)
    # Titles require both event access and a visible recording. These can be disabled
    # and restored in either order, so the first switch off owns a shared recovery copy.
    title_keys = {"recording", "event"}
    title_file = folder / "recording_titles.json"
    if not before & title_keys and after & title_keys:
        titles = dict(
            db.execute("""SELECT key,json_extract(body,'$.title') FROM cache
            WHERE kind='recording' AND json_type(body,'$.title') IS NOT NULL""")
        )
        atomic(title_file, dict(account=account, titles=titles))
        if json.loads(title_file.read_bytes()) != dict(account=account, titles=titles):
            raise Failure("recovery-check")
    tables = ("cache", "snapshots", "queue")
    for group in sorted(after - before):
        kinds = GROUPS[group][1:]
        clause = "WHERE kind IN (" + ",".join("?" * len(kinds)) + ")"
        docs, links = legacy_documents(account, kinds)
        backup = dict(account=account, group=group, documents=docs, links=links)
        for table in tables:
            backup[table] = db.execute(f"SELECT * FROM {table} {clause}", kinds).fetchall()
        file = folder / (group + ".json")
        atomic(file, backup)
        if encode(json.loads(file.read_bytes())) != encode(backup):
            raise Failure("recovery-check")
        for table in tables:
            db.execute(f"DELETE FROM {table} {clause}", kinds)
    historic = []
    restored_links = {}
    for group in sorted(before - after, key=lambda key: key != "recording"):
        file = folder / (group + ".json")
        if not file.is_file():
            continue
        if file.resolve() != file:
            raise Failure("unsafe-recovery-path")
        backup = json.loads(file.read_bytes())
        if backup["account"] != account or backup["group"] != group:
            raise Failure("recovery-account")
        kinds = GROUPS[group][1:]
        for table in tables:
            records = backup[table]
            if group == "recording":
                # Pre-split backups interleaved playback metadata. Refresh it from the source.
                records = [r for r in records if r[0] != "segments"]
            if records:
                if any(r[0] not in kinds for r in records):
                    raise Failure("recovery-kind")
                db.executemany(
                    f"INSERT INTO {table} VALUES(" + ",".join("?" * len(records[0])) + ")", records
                )
        if group in ("event", "transcript") and "event" not in after:
            db.executemany(
                """UPDATE cache SET body=json_set(body,'$.title',?)
                WHERE kind='recording' AND key=? AND json_type(body,'$.title') IS NULL""",
                [(title, rid) for rid, title in backup.get("titles", {}).items()],
            )
        restored_links.update(backup.get("links", {}))
        for doc in backup["documents"]:
            if group == "event" and doc["metadata"]["record_type"] == "scene":
                # Older archives bundled scenes with events. Never show them with scenes off.
                if "activities" in after:
                    continue
                kinds = (*kinds, "scene")
            if doc["metadata"]["record_type"] not in kinds or doc["visibility"] != "app":
                raise Failure("recovery-kind")
            historic.append(doc)
    if before & title_keys and not after & title_keys and title_file.is_file():
        if title_file.resolve() != title_file:
            raise Failure("unsafe-recovery-path")
        backup = json.loads(title_file.read_bytes())
        if backup["account"] != account:
            raise Failure("recovery-account")
        db.executemany(
            """UPDATE cache SET body=json_set(body,'$.title',?)
            WHERE kind='recording' AND key=? AND json_type(body,'$.title') IS NULL""",
            [(title, rid) for rid, title in backup["titles"].items()],
        )
    if "transcript" in after:
        db.execute("""UPDATE cache SET body=json_remove(body,'$.transcript_version','$.transcript_revision',
                      '$.transcript_status','$.transcript_updated_at') WHERE kind='recording'""")
    if "event" in after:
        db.execute("""UPDATE cache SET body=json_remove(body,'$.title')
                      WHERE kind='recording' AND json_type(body,'$.title') IS NOT NULL""")
    if "todo" in after:
        scrub_events(db)
    if before - after:
        # Revisit source windows skipped while a switch was off.
        db.execute("DELETE FROM jobs WHERE name IN ('past','backfill')")
    mark(db, "restore_links", restored_links)
    mark(db, "restore_docs", historic)
    invalidate(db, before ^ after)
    mark(db, "disabled", sorted(after))
    mark(db, "dirty", True)
    return True
