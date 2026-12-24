"""Read current PersonOS libraries through isolated snapshots. Never start their pipelines."""

from __future__ import annotations

import hashlib
import json
import re
import sqlite3
from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory

APP, USER = "personos", "local"


def digest(s):
    return hashlib.sha256(s.encode()).hexdigest()


def readonly(path):
    db = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)
    db.execute("PRAGMA query_only=ON")
    return db


def connected(root):
    token = root / "connected"
    account = token.read_text().strip() if token.is_file() else ""
    if re.fullmatch("[0-9a-f]{64}", account):
        return root / account


def libraries(support, archive):
    yield "PersonOS", archive, None
    for name in ("Sayver", "Feishu"):
        root = support / name
        for path in sorted(root.glob("*/Kristal/kristal.db")):
            if path.resolve().is_relative_to(root.resolve()) and not path.is_symlink():
                yield name, path.parent, None
    for name in ("Hi", "REDoc"):
        folder = connected(support / name)
        if not folder or not (folder / "progress.sqlite3").is_file():
            continue
        with closing(readonly(folder / "progress.sqlite3")) as db:
            if name == "Hi":
                allowed = {
                    digest(chat + "/" + topic)
                    for chat, topic in db.execute("SELECT chat,topic FROM eligible")
                }
            else:
                allowed = {digest(i) for (i,) in db.execute("SELECT id FROM eligible")}
        yield name, folder / "Kristal", allowed
    for collection in ("knowledge", "course", "records"):
        pointer = support / "Kristal" / (collection + ".json")
        if pointer.is_file():
            current = json.loads(pointer.read_bytes())["folder"]
            if not re.fullmatch(collection + "-[a-z0-9_]{8}", current):
                raise ValueError("Unexpected collection")
            yield collection, pointer.parent / current, None


def original_items(path):
    from kristal import Kristal

    if not (path / "kristal.db").is_file():
        return
    # Consistent WAL-aware snapshot. RC2 is never allowed to open the RC1 source.
    with TemporaryDirectory() as tmp:
        with (
            closing(readonly(path / "kristal.db")) as src,
            closing(sqlite3.connect(Path(tmp) / "kristal.db")) as copy,
        ):
            src.backup(copy)
        with Kristal(
            app=APP, data_dir=tmp, storage="sqlite", pipeline="off", llm_provider="mock", log_level="ERROR"
        ) as k:
            page = 1
            while True:
                out = k.items(
                    USER, owner_app_ids=[APP], page=page, page_size=100, purpose="本机时序记忆建模与溯源"
                )
                for it in out["items"]:
                    if (
                        it.get("visibility") in ("app", "domain")
                        and it.get("payload")
                        and not it.get("withheld")
                    ):
                        yield it
                if not out["has_more"]:
                    break
                page += 1


def plain(blocks):
    return "\n".join(
        b.get("text") or b.get("description") or "" for b in blocks if not b.get("withheld")
    ).strip()


def owner_display_name(support, archive):
    """Read only the connected account's unambiguous display label, never other speakers."""
    for name, folder, allowed in libraries(support, archive):
        if name != "Hi":
            continue
        # hi_sync.message stores the first 32 hex characters of the account digest.
        owner = folder.parent.name[:32]
        label = None
        for item in original_items(folder):
            if (item.get("thread_id") not in allowed or item["kind"] != "conversation"
                    or item["subtype"] != "chat.im"):
                continue
            for message in item["payload"].get("messages", []):
                sender = message.get("sender") or {}
                if (message.get("withheld") or message.get("role") != "user"
                        or sender.get("id") != owner):
                    continue
                value = sender.get("name")
                if not isinstance(value, str):
                    continue
                value = " ".join(value.split())
                if not value or len(value) > 64:
                    continue
                if label and label != value:
                    return None
                label = value
        return label
    return None


def group_speakers(turns):
    """Key display names by Unicode scalar offset in the exact chat export, never by a guessed line number."""
    offset, names = 0, {}
    for turn in turns:
        name = turn.get("speaker")
        if name and turn["role"] == "participant":
            names[offset] = name
        offset += len(turn["at"]) + len(turn["role"]) + len(turn["text"]) + 3
    return names


def _paused_inputs(db):
    """Mirror hiddenOriginals using the immutable channel and id from archive.py."""
    return {key for (key,) in db.execute("""
        SELECT key FROM policy WHERE value='off'
          AND (key IN ('manual','agents','browser','files') OR key GLOB 'local-journal:*')
    """)}


def inputs(support, archive, counts):
    seen = set()
    for name, folder, allowed in libraries(support, archive):
        paused = set()
        if name == "PersonOS" and (support / "PersonOS.sqlite3").is_file():
            with closing(readonly(support / "PersonOS.sqlite3")) as db:
                paused = _paused_inputs(db)
        for it in original_items(folder):
            if (
                allowed is not None
                and it.get("thread_id" if name == "Hi" else "external_id") not in allowed
            ):
                counts[name + "_excluded"] += 1
                continue
            payload, meta = it["payload"], it.get("metadata") or {}
            external = it["external_id"]
            if name == "records" and external in seen:
                counts["duplicates"] += 1
                continue
            seen.add(external)
            if paused and (meta["channel"] in paused or "local-journal:" + meta["id"] in paused):
                counts["PersonOS_excluded"] += 1
                continue
            kind, sub = str(it["kind"]), it["subtype"]
            title = payload.get("title") or ""
            origin = dict(
                library=name,
                item=it["item_id"],
                version=it["version"],
                subtype=sub,
                title=title,
                original=meta.get("id") if name == "PersonOS" else None,
            )
            if name == "knowledge":
                origin["original"] = "knowledge:" + external.removeprefix("knowledge-")
            phone_speakers = {}
            if kind == "conversation":
                group = name == "Hi" and sub == "chat.im" and str((payload.get("context_info") or {}).get("chat_type")) == "2"
                turns = []
                for m in payload.get("messages", []):
                    if m.get("role") in ("system", "tool") or m.get("withheld"):
                        continue
                    body = plain(m.get("content", []))
                    if body:
                        turns.append(
                            dict(id=m["id"], at=m["at"], role=m.get("role", "participant"), text=body)
                        )
                        if group:
                            label = (m.get("sender") or {}).get("name")
                            if isinstance(label, str):
                                turns[-1]["speaker"] = " ".join(label.split())[:64]
                counts[name + "_turns"] += len(turns)
                if not turns:
                    counts[name + "_pending"] += 1
                if sub == "chat.im":
                    # A chat export is reference material. Preserve speakers and clocks;
                    # never label the participants as the assistant or a recorded voice.
                    text = "\n".join(t["at"] + " " + t["role"] + " " + t["text"] for t in turns)
                    if group:
                        phone_speakers = group_speakers(turns)
                    sub = "doc"
                    turns = []
                else:
                    sub = "agent.session" if sub == "agent.session" else "transcript.ambient"
                    text = ""
            else:
                text = plain(payload.get("content", []))
                turns = []
                if meta.get("note"):
                    text = (text + "\n" + meta["note"]).strip()
                if not text:
                    counts[name + "_pending"] += 1
                sub = "note" if sub == "note" else "doc"
            counts[name] += 1
            yield dict(
                external=digest(name + "|" + external),
                at=it["occurred_at"],
                sub=sub,
                origin=origin,
                text=text,
                turns=turns,
                phone_speakers=phone_speakers,
            )


def signature(support, archive, media):
    """Detect edits and withdrawals without starting Kristal or touching payloads."""
    stamp = hashlib.sha256(b"personos-timem-3")

    def add(value):
        stamp.update(json.dumps(value, separators=(",", ":")).encode())
        stamp.update(b"\n")

    for name, folder, allowed in libraries(support, archive):
        if not (folder / "kristal.db").is_file():
            continue
        add([name, str(folder), sorted(allowed) if allowed is not None else None])
        with closing(readonly(folder / "kristal.db")) as db:
            for row in db.execute(
                """SELECT permission_id,level,scope,item_ids,updated_at
                FROM kristal_permissions WHERE user_id=? ORDER BY permission_id""",
                (USER,),
            ):
                add(row)
            # Source IDs are versioned by Kristal. Timestamps exclude housekeeping writes.
            for row in db.execute(
                """SELECT item_id,version,visibility,updated_at
                FROM kristal_items WHERE user_id=? AND owner_app_id=? ORDER BY item_id""",
                (USER, APP),
            ):
                add(row)
    if (support / "PersonOS.sqlite3").is_file():
        with closing(readonly(support / "PersonOS.sqlite3")) as db:
            if paused := _paused_inputs(db):
                add(["paused-inputs", sorted(paused)])
            if db.execute("SELECT 1 FROM policy WHERE key='media' AND value='off'").fetchone():
                add("media-off")
                return stamp.hexdigest()
            for row in db.execute("SELECT media_id,title,note,hidden FROM media_edits ORDER BY media_id"):
                add(row)
        if (media / "Photos.sqlite3").is_file():
            add(str(media))
            with closing(readonly(media / "Photos.sqlite3")) as db:
                for row in db.execute("""SELECT id,sha256,local_time,utc_offset,time_source,kind,path
                        FROM timeline_media ORDER BY id"""):
                    add(row)
    return stamp.hexdigest()
