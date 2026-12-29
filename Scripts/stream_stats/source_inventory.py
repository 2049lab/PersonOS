"""Count authorized source coverage inside run.py's before/after signature check."""
from __future__ import annotations

import json
from contextlib import closing
from datetime import datetime
from pathlib import Path

from library_docs import clean
from local_inputs import Event, sources, stats

_DOCUMENTS = {"meeting_summary": "summaries", "meeting_transcript_source": "source_copies", "meeting": "overviews"}


def _items(folders):
    for folder in folders:
        for item in sources.original_items(folder):
            if item.get("visibility") in ("app", "domain") and not item.get("withheld"):
                yield folder.parent.name, item, item.get("metadata") or {}


def _meetings(folders):
    counts = dict(meetings=0, chunks=0, turns=0, summaries=0, source_copies=0, overviews=0)
    rooms, seen = set(), {}
    for account, item, meta in _items(folders):
        record = meta.get("record_type")
        if item.get("kind") == "document" and record in _DOCUMENTS:
            counts[_DOCUMENTS[record]] += 1
            continue
        if (item.get("kind") != "conversation" or item.get("subtype") != "transcript.meeting"
                or record != "meeting_transcript" or not meta.get("meeting_id") or meta.get("generated_by")):
            continue
        room = sources.digest(json.dumps([account, meta["meeting_id"]]))
        rooms.add(room)
        counts["chunks"] += 1
        for msg in stats.visible_messages(item):
            if msg.get("role") not in ("participant", "user"):
                continue
            text = sources._authored_text(msg.get("content"), msg.get("id"), msg.get("at"))
            if not text:
                continue
            key = room, msg["id"]
            version = datetime.fromisoformat(msg["at"].replace("Z", "+00:00")).timestamp(), text
            if seen.setdefault(key, version) != version:
                seen[key] = None
    # True includes this turn as meeting material. It makes no attribution to the account owner.
    rows = [(v[0], room, text, True) for (room, _), v in seen.items() if v and (text := clean(v[1]))]
    counts.update(meetings=len(rooms), turns=len(rows))
    return counts, sorted(rows, key=lambda row: row[0])


def _recordings(folders):
    recordings, transcripts, final = set(), set(), set()
    for account, item, meta in _items(folders):
        if not meta.get("recording_id"):
            continue
        key = account, meta["recording_id"]
        if item.get("kind") == "document" and meta.get("record_type") == "recording":
            recordings.add(key)
        elif item.get("kind") == "conversation" and item.get("subtype") == "transcript.ambient":
            transcripts.add(key)
            if meta.get("is_final") is True:
                final.add(key)
    return dict(recordings=len(recordings | transcripts), transcribed=len(transcripts),
                final=len(final), without_transcript=len(recordings - transcripts))


def _archive(support, archive):
    counts = dict(browser=0, files=0)
    registry, store = support / "PersonOS.sqlite3", archive / "kristal.db"
    if not registry.is_file() or not store.is_file():
        return counts
    if registry.is_symlink() or archive.is_symlink() or store.is_symlink():
        raise PermissionError("Unexpected archive location")
    with closing(sources.readonly(registry)) as db:
        paused = sources._paused_inputs(db)
    if not counts.keys() <= paused:
        for _, _, meta in _items([archive]):
            channel = meta.get("channel")
            if (channel in counts and channel not in paused and meta.get("id")
                    and "local-journal:" + meta["id"] not in paused):
                counts[channel] += 1
    return counts


def _folders(support, archive, *names):
    if any((support / name).is_symlink() for name in names):
        raise PermissionError("Unexpected library location")
    selected = {name: [] for name in names}
    for source, folder, allowed in sources.libraries(support, archive, include_collections=False):
        if source in selected and allowed is None:
            selected[source].append(folder)
    return selected


def collect(support: Path, archive: Path) -> tuple[dict, list[Event]]:
    """Read each selected store once when both totals and meeting rows are required."""
    folders = _folders(support, archive, "Feishu", "Sayver")
    meetings, rows = _meetings(folders["Feishu"])
    return dict(feishu=meetings, sayver=_recordings(folders["Sayver"]), archive=_archive(support, archive)), rows


def survey(support: Path, archive: Path) -> dict:
    return collect(support, archive)[0]


def feishu(support: Path, archive: Path) -> list[Event]:
    """Native all-speaker turns. Never use as owner speech or count summaries as turns."""
    return _meetings(_folders(support, archive, "Feishu")["Feishu"])[1]
