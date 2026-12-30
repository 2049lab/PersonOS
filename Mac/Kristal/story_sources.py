"""Read current PersonOS libraries through isolated snapshots. Never start their pipelines."""

from __future__ import annotations

import hashlib
import json
import re
import sqlite3
from contextlib import closing
from datetime import datetime
from pathlib import Path
from tempfile import TemporaryDirectory

APP, USER = "personos", "local"
MEMORY_ROUTING = Path(__file__).with_name("memory-routing.toml")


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


def libraries(support, archive, *, include_collections=True):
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
    if not include_collections:
        return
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
    # Read a consistent WAL-aware snapshot without starting a pipeline on the originals.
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


def _account_id(folder):
    """hi_sync.message stores the first 32 hex characters of the connected account digest."""
    if folder and re.fullmatch("[0-9a-f]{64}", folder.parent.name):
        return folder.parent.name[:32]


def _sent_by_owner(message, account):
    sender = message.get("sender")
    return (account is not None and not message.get("withheld") and message.get("role") == "user"
            and isinstance(sender, dict) and sender.get("id") == account)


def owner_display_name(support, archive):
    """Read only the connected account's unambiguous display label, never other speakers."""
    for name, folder, allowed in libraries(support, archive):
        if name != "Hi":
            continue
        owner = _account_id(folder)
        label = None
        for item in original_items(folder):
            if (item.get("thread_id") not in allowed or item["kind"] != "conversation"
                    or item["subtype"] != "chat.im"):
                continue
            for message in item["payload"].get("messages", []):
                if not _sent_by_owner(message, owner):
                    continue
                value = message["sender"].get("name")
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


# Match Dialogue.filtered for old imports that predate the Swift-side filter.
_AGENT_WRAPPER = re.compile(
    r"^\s*(?:# AGENTS\.md instructions|# Files mentioned by the user:|"
    r"<(?:environment_context|permissions instructions|system-reminder|local-command|command-|"
    r"external_codex_apps_|user_instructions|skills_instructions|turn_aborted|instructions|"
    r"subagent_notification|collaboration_mode|agent_message|task-notification|system>|developer>)|"
    r"This session is being continued from a previous conversation)", re.I
)
_ATTACHMENTS = re.compile(r"(?:^|\n)(?:\[(?:图片|\d+ 张图片|文件(?:：[^]\n]*)?)\]\s*)+$")


def _authored_text(blocks, identifier, at):
    """All three writers supply one text block. Do not infer words from attachments or annotations."""
    if not blocks or not isinstance(identifier, str) or not identifier.strip() or not isinstance(at, str):
        return None
    first = blocks[0]
    if (first.get("type", "text") != "text" or first.get("withheld")
            or any(b.get("type", "text") == "text" for b in blocks[1:])):
        return None
    try:
        if datetime.fromisoformat(at.replace("Z", "+00:00")).tzinfo is None:
            return None
    except ValueError:
        return None
    words = first.get("text")
    if isinstance(words, str) and words.strip():
        return words


def _body(blocks, words):
    """Preserve the first block verbatim when a quote will point into it."""
    if not words:
        return plain(blocks)
    tail = plain(blocks[1:])
    return blocks[0]["text"] + ("\n" + tail if tail else "")


def _owner_message(message, account, agent):
    if message.get("role") != "user":
        return None
    if not agent and not _sent_by_owner(message, account):
        return None
    text = _authored_text(message.get("content"), message.get("id"), message.get("at"))
    if not text:
        return None
    if agent:
        if _AGENT_WRAPPER.match(text):
            return None
        words = _ATTACHMENTS.sub("", text)
        return words if words.strip() else None
    # Older Hi exports can contain a generated card description or an attachment name.
    if str(message.get("message_type", "1")) not in {"1", "text", "plainText", "markdown", "richText"}:
        return None
    if not re.match(r"^\s*\[(?:文件|图片|视频|卡片|语音|Hi 消息 [^]]*)\]", text):
        return text


def _conversation(messages, *, chat, group, account, agent):
    """Count scalar offsets in story_index.source's rendering. Repeated words need distinct anchors."""
    turns, owners = [], []
    separator = " " if chat else "  "
    offset = 0
    for message in messages:
        role = message.get("role") or "participant"
        if role in ("system", "tool") or message.get("withheld"):
            continue
        key, at = message.get("id"), message.get("at")
        if not isinstance(key, str) or not isinstance(at, str):
            continue
        words = _owner_message(message, account if chat else None, agent)
        body = _body(message.get("content") or [], words)
        if not body:
            continue
        start = offset + len(at) + len(role) + 2 * len(separator)
        if words:
            owners.append(dict(id=key, at=at, text=words, start=start))
        offset = start + len(body) + 1
        turn = dict(id=key, at=at, role=role, text=body)
        sender = message.get("sender")
        if chat:
            turn["sent_by_owner"] = _sent_by_owner(message, account)
            if isinstance(sender, dict) and sender.get("id"):
                turn["sender"] = {"id": digest("Hi/sender/" + str(sender["id"]))[:32]}
        if group and isinstance(sender, dict) and isinstance(sender.get("name"), str):
            turn["speaker"] = " ".join(sender["name"].split())[:64]
        turns.append(turn)
    return turns, owners


def _discovery_thread(library, payload, external):
    if library == "Hi":
        chat = (payload.get("context_info") or {}).get("chat_id")
        if isinstance(chat, (str, int)) and str(chat).strip():
            return digest("Hi/chat/" + str(chat))
    return digest(library + "|" + external)


def inputs(support, archive, counts, *, attribution=False):
    seen = set()
    for name, folder, allowed in libraries(support, archive):
        account = _account_id(folder) if name == "Hi" and allowed is not None else None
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
            if name == "PersonOS" and meta.get("channel") == "browser":
                origin["channel"] = "browser"
            phone_speakers = {}
            contacts, contact_owner = [], []
            if kind == "conversation":
                group = name == "Hi" and sub == "chat.im" and str((payload.get("context_info") or {}).get("chat_type")) == "2"
                direct = (attribution and account and sub == "chat.im"
                          and str((payload.get("context_info") or {}).get("chat_type")) == "1")
                agent = name == "PersonOS" and sub == "agent.session" and meta.get("channel") == "agents"
                turns, owner_turns = _conversation(
                    payload.get("messages", []), chat=sub == "chat.im", group=group or direct, account=account, agent=agent
                )
                counts[name + "_turns"] += len(turns)
                if not turns:
                    counts[name + "_pending"] += 1
                if attribution and payload.get("withheld"):
                    owner_turns = []
                if sub == "chat.im":
                    # Keep the exact review text for quote offsets alongside structured messages.
                    text = "\n".join(t["at"] + " " + t["role"] + " " + t["text"] for t in turns)
                    if direct and owner_turns:
                        from attribution_review import direct_contacts
                        contacts = direct_contacts(turns, folder.parent.name)
                        contact_owner = owner_turns
                    elif attribution and name == "Feishu":
                        from person_sources import feishu_conversation
                        contacts, contact_owner = feishu_conversation(folder, payload, turns)
                    if group:
                        phone_speakers = group_speakers(turns)
                    # Display labels stay in the phone index. Stable message tokens
                    # let a projection merge replays without exposing source IDs.
                    for turn in turns:
                        turn.pop("speaker", None)
                        turn["id"] = digest("Hi/message/" + turn["id"])
                else:
                    sub = "agent.session" if sub == "agent.session" else "transcript.ambient"
                    text = ""
            else:
                blocks = payload.get("content", [])
                turns, owner_turns = [], []
                words = None
                # Older card editions identify their purpose by collection only.
                if (kind == "document" and sub == "doc"
                        and (name == "knowledge" or meta.get("purpose") == "knowledge_base")):
                    origin["purpose"] = "knowledge_base"
                elif (name == "PersonOS" and kind == "document" and sub == "note"
                      and meta.get("channel") == "manual" and meta.get("kind") == "journal"):
                    if words := _authored_text(blocks, meta.get("id"), it["occurred_at"]):
                        owner_turns.append(dict(id=meta["id"], at=it["occurred_at"], text=words, start=0))
                text = _body(blocks, words)
                if meta.get("note"):
                    text = (text + "\n" if text else "") + meta["note"].rstrip()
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
                # A chat can span many storage partitions. This local grouping
                # hint deliberately stays outside the published origin.
                discovery_thread=_discovery_thread(name, payload, external),
                owner_turns=owner_turns,
                phone_speakers=phone_speakers,
                **({"contacts": contacts, "contact_owner": contact_owner} if contacts else {}),
                **({"attribution_scope": digest("Hi/owner/" + folder.parent.name)}
                   if attribution and account and owner_turns else {}),
            )


def signature(support, archive, media, *, include_collections=True, projection=None):
    """Detect edits and withdrawals without starting Kristal or touching payloads."""
    stamp = hashlib.sha256(b"personos-timem-10")

    def add(value):
        stamp.update(json.dumps(value, separators=(",", ":")).encode())
        stamp.update(b"\n")

    if projection:
        add(projection)
    for name, folder, allowed in libraries(support, archive, include_collections=include_collections):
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
