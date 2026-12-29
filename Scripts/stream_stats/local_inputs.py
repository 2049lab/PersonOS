"""Read native PersonOS events in memory. Call only from the offline, log-suppressed entry point."""
from __future__ import annotations

import hashlib
import json
import re
import sys
import unicodedata
from contextlib import closing
from datetime import datetime
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import context_stats as stats

sources = stats.sources
Event = tuple[float, str, str, bool]
HI = {"1": "Hi 单聊", "2": "Hi 群聊"}
AI, VOICE, NOTE = "AI 输入", "Sayver", "PersonOS 手记"
CODE_ORIGINS = {"codex": "Codex", "claude_code": "Claude Code", "x.personos.dsh": "DeepSeek Harness"}
CODE = tuple(CODE_ORIGINS.values())
LABELS = (*HI.values(), AI, "ChatGPT", VOICE, *CODE, NOTE)

_SENSITIVE = re.compile(
    r"口令|密码|私钥|密钥|银行卡|身份证|手机号|验证码|登录码|联系方式|邮箱|api.?key|password|secret|"
    r"bearer\b|authorization:|begin .*private key|(?:^|\W)(?:def |import |select .+ from |function )|\x00"
)
_PASTED = re.compile(
    r"转发|^引用|回复.*?:\s*「|^>|^#|^role:|^user:|^system:|^你是(?:一个|一名)|^身份|^背景:|^任务:|"
    r"^请扮演|^这是.*(?:文章|论文|提示词)"
)
_REMOVE = re.compile(
    r"\x60{3}[\s\S]*?(?:\x60{3}|$)|<[^>]{1,100}>|\[(?:文件|图片|视频|卡片|语音|hi 消息)[^\]]*\]|"
    r"(?:https?://|www\.)\S+|[\w.+-]*@\S+|[a-z0-9_-]{20,}|(?:ak|sk)[_-]\S+|\d{6,}|"
    r"\S*?/(?:[\w-]+/)+\S*|(?:[a-z0-9_-]+\.)+[a-z]{2,}\S*|(?:\d{1,3}\.){3}\d{1,3}"
)


def _clean(words: str, *, agent: bool = False) -> str:
    if not words or len(words) > (4200 if agent else 800):
        return ""
    text = unicodedata.normalize("NFKC", words).casefold().strip()
    if _SENSITIVE.search(text) or _PASTED.search(text):
        return ""
    text = " ".join(_REMOVE.sub(" ", text).split())
    return text if re.search(r"[一-鿿a-z]{2}" if agent else r"[一-鿿a-z]", text) else ""


def _archive_state(support: Path, archive: Path):
    """Limit the extra revision check to the local archive and its source policy."""
    registry, store = support / "PersonOS.sqlite3", archive / "kristal.db"
    if not registry.is_file() or not store.is_file():
        return None
    if registry.is_symlink() or archive.is_symlink() or store.is_symlink():
        raise PermissionError("Unexpected archive location")
    with closing(sources.readonly(registry)) as db:
        paused = sources._paused_inputs(db)
    if {"manual", "agents"} <= paused:
        return None
    stamp = hashlib.sha256()
    with closing(sources.readonly(store)) as db:
        db.execute("BEGIN")
        for row in db.execute("""SELECT permission_id,level,scope,item_ids,updated_at
                FROM kristal_permissions WHERE user_id=? ORDER BY permission_id""", (sources.USER,)):
            stamp.update(json.dumps(row).encode())
        for row in db.execute("""SELECT item_id,version,visibility,updated_at FROM kristal_items
                WHERE user_id=? AND owner_app_id=? ORDER BY item_id""", (sources.USER, sources.APP)):
            stamp.update(json.dumps(row).encode())
    return paused, stamp.digest()


def snapshot(support: Path, archive: Path):
    """Compare this opaque, in-memory value again immediately before releasing aggregates."""
    return stats.snapshot(support, True), _archive_state(support, archive)


def _barrier(sequences, label, room, at):
    if sequences is None:
        return
    try:
        stamp = datetime.fromisoformat(at.replace("Z", "+00:00")) if isinstance(at, str) else None
        seconds = stamp.timestamp() if stamp and stamp.tzinfo else None
    except (ValueError, OverflowError, OSError):
        seconds = None
    sequences[label].append((seconds, room, None))


def _chat_messages(folders, sequences=None):
    for folder, allowed in folders.items():
        if not allowed or not (owner := sources._account_id(folder)):
            continue
        for item in stats.conversations(folder, "chat.im"):
            thread = item.get("thread_id")
            if thread not in allowed:
                continue
            ctx = item["payload"].get("context_info") or {}
            label = HI.get(str(ctx.get("chat_type")))
            chat, topic = ctx.get("chat_id"), ctx.get("topic", "")
            if not label or not chat or sources.digest(chat + "/" + topic) != thread:
                continue
            channel = sources.digest(chat)
            visible = 0
            for msg in stats.visible_messages(item):
                visible += 1
                if str(msg.get("message_type")) != "1":
                    _barrier(sequences, label, channel, msg.get("at"))
                    continue
                mine = sources._sent_by_owner(msg, owner)
                sender = (msg.get("sender") or {}).get("id")
                if not mine and (msg.get("role") != "participant" or sender == owner
                                 or not re.fullmatch("[a-f0-9]{32}", sender or "")):
                    _barrier(sequences, label, channel, msg.get("at"))
                    continue
                words = sources._authored_text(msg.get("content"), msg.get("id"), msg.get("at"))
                if words:
                    yield msg["id"], label, channel, msg["at"], sender, words, mine
                else:
                    _barrier(sequences, label, channel, msg.get("at"))
            if sequences is not None and visible < len(item["payload"]["messages"]):
                # Do not inspect withheld messages, even for their timestamps.
                _barrier(sequences, label, channel, None)


def _archive_messages(archive, paused, agent_counts=None):
    """Use the same structured sessions and journal provenance as story_sources.inputs."""
    for item in sources.original_items(archive):
        if item.get("visibility") not in ("app", "domain") or item.get("withheld"):
            continue
        meta = item.get("metadata") or {}
        channel, key, external = meta.get("channel"), meta.get("id"), item.get("external_id")
        if not key or not external or channel in paused or "local-journal:" + key in paused:
            continue
        kind = (channel, item.get("kind"), item.get("subtype"))
        if kind == ("manual", "document", "note") and meta.get("kind") == "journal":
            blocks = item["payload"].get("content") or []
            at = item.get("occurred_at")
            if not any(block.get("withheld") for block in blocks):
                if words := sources._authored_text(blocks, key, at):
                    yield (NOTE, key), NOTE, sources.digest(external), at, None, words, True
        elif kind == ("agents", "conversation", "agent.session"):
            origin = (item.get("source") or {}).get("origin")
            label = CODE_ORIGINS.get(origin, meta.get("source"))
            if origin == "x.personos.chatgpt":
                label = "ChatGPT"
            elif label not in (*CODE, "ChatGPT"):
                label = AI
            room = sources._discovery_thread("PersonOS", item["payload"], external)
            counts = None
            if agent_counts is not None:
                counts = agent_counts.setdefault(label, dict(sessions=0, user=0, text=0))
                counts["sessions"] += 1
            for msg in stats.visible_messages(item):
                if counts is not None and msg.get("role") == "user":
                    counts["user"] += 1
                if words := sources._owner_message(msg, None, True):
                    if counts is not None:
                        counts["text"] += 1
                    yield (room, msg["id"]), label, room, msg["at"], None, words, True


def _messages(records, structural=None, sequences=None):
    """An identical replay counts once. Conflicting versions of a key count zero times."""
    seen = {}
    for key, label, channel, at, sender, words, mine in records:
        version = (label, channel, at, sender, words, mine)
        previous = seen.setdefault(key, version)
        if previous != version:
            if previous:
                _barrier(sequences, *previous[:3])
            _barrier(sequences, label, channel, at)
            seen[key] = None
    for version in seen.values():
        if version:
            label, channel, at, _, words, mine = version
            if text := _clean(words, agent=label in (AI, "ChatGPT", *CODE)):
                stamp = datetime.fromisoformat(at.replace("Z", "+00:00"))
                if stamp.tzinfo is None:
                    raise ValueError("Missing event timezone")
                if structural is not None and label in (*CODE, NOTE):
                    structural.setdefault(label, []).append((stamp.timestamp(), channel, words, mine))
                if sequences is not None:
                    sequences[label].append((stamp.timestamp(), channel, mine))
                yield label, (stamp.timestamp(), channel, text, mine)
            else:
                _barrier(sequences, label, channel, at)


def _speech(folders):
    """TiMem's half-open overlap rule, without speech-rate duration or language limits."""
    intervals = sorted(stats.speech_samples(folders), key=lambda row: row[1])
    latest = 0
    for i, (channel, start, end, words, mine) in enumerate(intervals):
        overlap = start < latest or (i + 1 < len(intervals) and intervals[i + 1][1] < end)
        latest = max(latest, end)
        if mine and not overlap and (text := _clean(words)):
            yield start / 1000, channel, text, True


def read_streams(support: Path, archive: Path, structural=None, agent_counts=None, *, im_sequences=None) -> dict[str, list[Event]]:
    """Return UTC seconds, opaque channel, normalized text and scope inclusion for each native event."""
    before = snapshot(support, archive)
    (folders, _), state = before
    streams = {label: [] for label in LABELS}
    sequences = {label: [] for label in HI.values()} if im_sequences is not None else None
    for label, event in _messages(_chat_messages(folders, sequences), sequences=sequences):
        streams[label].append(event)
    if state is not None:
        for label, event in _messages(_archive_messages(archive, state[0], agent_counts), structural):
            streams[label].append(event)
    streams[VOICE].extend(_speech(folders))
    for events in streams.values():
        events.sort(key=lambda row: row[0])
    if before != snapshot(support, archive):
        raise PermissionError("Source or access changed. Results discarded.")
    if im_sequences is not None:
        im_sequences.update(sequences)
    return streams
