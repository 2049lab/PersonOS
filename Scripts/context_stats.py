"""Aggregate offline speech timing and optional Hi term comparisons.

Run with the PersonOS Kristal Python runtime and -IB. Use --timem-src to
select a trusted checkout when the installed TiMem lacks feature_stats.
Only --term enables Hi. Its date bounds use each message's own local date.
No persisted index, model, audio reads or network access.
"""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
import re
import sys
from contextlib import closing, redirect_stderr, redirect_stdout
from datetime import date, datetime
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import story_sources as sources


def features(src):
    if src is None:
        from timem import feature_stats
        return feature_stats
    # Load only this standalone module. Do not replace the packaged Kristal or TiMem runtime.
    spec = importlib.util.spec_from_file_location("_local_feature_stats", src / "timem/feature_stats.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def scope(support, compare):
    """Track only selected stores. Kristal enforces permissions on each snapshot read."""
    folders = {}
    voice = support / "Sayver"
    if voice.is_symlink():
        raise PermissionError("Unexpected recording source")
    for path in sorted(voice.glob("*/Kristal/kristal.db")):
        if path.is_file() and not path.is_symlink() and path.resolve().is_relative_to(voice):
            folders[path.parent] = None
    if compare:
        root = support / "Hi"
        if root.is_symlink() or (root / "connected").is_symlink():
            raise PermissionError("Unexpected chat source")
        account = sources.connected(root)
        if account:
            path = account / "Kristal/kristal.db"
            progress = account / "progress.sqlite3"
            if any(p.resolve() != p for p in (path, progress)):
                raise PermissionError("Unexpected account location")
            if progress.is_file() and path.is_file():
                with closing(sources.readonly(progress)) as db:
                    folders[path.parent] = {sources.digest(chat + "/" + topic)
                                            for chat, topic in db.execute("SELECT chat,topic FROM eligible")}
    return folders


def snapshot(support, compare):
    """The same revision fields as story_sources.signature, without unrelated libraries."""
    folders = scope(support, compare)
    stamp = hashlib.sha256()
    for folder in folders:
        stamp.update(json.dumps(str(folder)).encode())
        with closing(sources.readonly(folder / "kristal.db")) as db:
            db.execute("BEGIN")
            for row in db.execute("""SELECT permission_id,level,scope,item_ids,updated_at
                    FROM kristal_permissions WHERE user_id=? ORDER BY permission_id""", (sources.USER,)):
                stamp.update(json.dumps(row).encode())
            for row in db.execute("""SELECT item_id,version,visibility,updated_at FROM kristal_items
                    WHERE user_id=? AND owner_app_id=? ORDER BY item_id""", (sources.USER, sources.APP)):
                stamp.update(json.dumps(row).encode())
    return folders, stamp.digest()


def conversations(folder, subtype):
    for item in sources.original_items(folder):
        if (item.get("kind") == "conversation" and item.get("subtype") == subtype
                and item.get("visibility") in ("app", "domain") and not item.get("withheld")):
            yield item


def visible_messages(item):
    for message in item["payload"]["messages"]:
        if not message.get("withheld") and not any(b.get("withheld") for b in message.get("content", ())):
            yield message


_NOISE = re.compile(r"(?:https?://|www\.)\S+|[\w.+-]*@\S+|[a-z0-9_-]{20,}|(?:ak|sk)[_-][a-z0-9-]+|"
                    r"\b\d{6,}\b|\S*?/(?:[\w-]+/)+\S*")


def patterns(terms):
    result = {}
    for term in terms:
        word = " ".join(term.casefold().split())
        if not word:
            raise ValueError("An empty comparison term is ambiguous")
        literal = re.escape(word)
        result[word] = re.compile(r"(?<![a-z0-9])" + literal + r"(?![a-z0-9])" if word.isascii() else literal)
    return result


def chat_samples(folders, terms, since, until):
    """Deduplicate topic replays. Keep non-hits in both denominators and drop conflicting copies."""
    matches = patterns(terms)
    seen = {}
    for folder, allowed in folders.items():
        if not allowed or not (owner := sources._account_id(folder)):
            continue
        for item in conversations(folder, "chat.im"):
            thread = item.get("thread_id")
            if thread not in allowed:
                continue
            context = item["payload"].get("context_info") or {}
            chat, topic = context.get("chat_id"), context.get("topic", "")
            if not chat or sources.digest(chat + "/" + topic) != thread:
                continue
            for msg in visible_messages(item):
                if str(msg.get("message_type")) != "1":
                    continue
                sender = (msg.get("sender") or {}).get("id")
                mine = sources._sent_by_owner(msg, owner)
                if not mine and (msg.get("role") != "participant" or sender == owner
                                 or not re.fullmatch("[a-f0-9]{32}", sender or "")):
                    continue
                words = sources._authored_text(msg.get("content"), msg.get("id"), msg.get("at"))
                if not words or len(words.strip()) > 500:
                    continue
                day = datetime.fromisoformat(msg["at"]).date()
                if not since <= day <= until:
                    continue
                text = " ".join(_NOISE.sub(" ", words.casefold()).split())
                if not re.search("[a-z一-龥]{2}", text):
                    continue
                hits = tuple(word for word, pattern in matches.items() if pattern.search(text))
                sample = (sources.digest(chat), day.isoformat()[:7], mine, hits)
                version = (msg["at"], sender, sources.digest(words), sample)
                key = msg["id"]
                if seen.setdefault(key, version) != version:
                    seen[key] = None
    for version in seen.values():
        if version:
            yield version[-1]


def speech_samples(folders):
    """Include other speakers and provisional intervals as blockers, without their words."""
    clocks, turns = {}, {}
    for folder, allowed in folders.items():
        if allowed is not None:
            continue
        for item in conversations(folder, "transcript.ambient"):
            meta = item["metadata"]
            if not meta.get("recording_id") or type(meta.get("is_final")) is not bool:
                raise ValueError("Ambiguous recording")
            recording = sources.digest(json.dumps([folder.parent.name, meta["recording_id"]]))
            for msg in visible_messages(item):
                info, = [b["data"] for b in msg["content"] if b["type"] == "json"]
                words, = [b["text"] for b in msg["content"] if b["type"] == "text"]
                start, end = info["start_ms"], info["end_ms"]
                at = datetime.fromisoformat(msg["at"])
                if (not info.get("utterance_id") or at.tzinfo is None
                        or type(start) is not int or type(end) is not int or not 0 <= start < end):
                    raise ValueError("Ambiguous transcript timing")
                absolute = round(at.timestamp() * 1000)
                if clocks.setdefault(recording, absolute - start) != absolute - start:
                    raise ValueError("Inconsistent transcript clock")
                sender = msg.get("sender") or {}
                mine = (meta["is_final"] and msg.get("role") == "user"
                        and sender.get("id") == sender.get("name") == "user"
                        and info.get("speaker_status") == "confirmed" and bool(info.get("speaker_label"))
                        and info.get("speaker_role_id") == info.get("speaker_display_name") == "user")
                key = recording, info["utterance_id"]
                turns.setdefault(key, set()).add((absolute, absolute + end - start, words if mine else "", mine))
    for (recording, _), versions in turns.items():
        for start, end, words, mine in versions:
            confirmed = mine and len(versions) == 1
            yield recording, start, end, words if confirmed else "", confirmed


def report(support, kernels, terms=(), since=date.min, until=date.max):
    if since > until:
        raise ValueError("Reversed date range")
    before = snapshot(support, bool(terms))
    folders, _ = before
    result = {"speech_rate": kernels.speech_rate(speech_samples(folders))}
    if terms:
        result["contrast"] = kernels.contrast(chat_samples(folders, terms, since, until))
    if before != snapshot(support, bool(terms)):
        raise PermissionError("Source or access changed. Results discarded.")
    return result


def offline(event, args):
    if event in {"socket.connect", "socket.sendto", "socket.getaddrinfo"}:
        raise PermissionError("Offline only")


def main():
    os.umask(0o077)
    sys.addaudithook(offline)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--timem-src", type=Path, help="trusted TiMem src directory")
    parser.add_argument("--support", type=Path, default=Path.home() / "Library/Application Support/PersonOS")
    parser.add_argument("--term", action="append", default=[], help="literal Hi comparison term (repeatable)")
    parser.add_argument("--since", type=date.fromisoformat, default=date.min, help="first Hi date (inclusive)")
    parser.add_argument("--until", type=date.fromisoformat, default=date.max, help="last Hi date (inclusive)")
    args = parser.parse_args()
    try:
        # Keep third-party logs and exception messages, which may quote private data, off the console.
        with open(os.devnull, "w") as sink, redirect_stdout(sink), redirect_stderr(sink):
            result = report(args.support.resolve(), features(args.timem_src), args.term, args.since, args.until)
        print(json.dumps(result, allow_nan=False, ensure_ascii=False, indent=2))
    except Exception as exc:  # noqa: BLE001 - sanitize every failure at the process boundary.
        parser.exit(1, f"Offline analysis failed ({type(exc).__name__}). No results returned.\n")


if __name__ == "__main__":
    main()
