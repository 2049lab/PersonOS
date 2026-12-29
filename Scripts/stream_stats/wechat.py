"""Keep the offline import inventory separate from the current eligible WeFlow mirror."""
from __future__ import annotations

import hashlib
import json
from collections import Counter
from contextlib import closing
from pathlib import Path

from local_inputs import _clean, sources

LABELS = {"1": "微信单聊", "2": "微信群聊"}
QUERY = """
SELECT c.kind, c.id, m.mid, m.sent, json_extract(m.raw,'$.kind'),
       json_extract(m.raw,'$.direction'),
       CASE WHEN json_extract(m.raw,'$.kind')='text'
            THEN json_extract(m.raw,'$.text') END,
       m.chat=json_extract(m.raw,'$.conversationId') AND m.mid=json_extract(m.raw,'$.id')
       AND m.sent=CAST(json_extract(m.raw,'$.sentAtUnixMs') AS INTEGER)
FROM eligible c LEFT JOIN messages m ON m.chat=c.id
WHERE c.kind IN ('1','2') ORDER BY c.kind, c.id, m.mid
"""


def read(support: Path, *, stamp_only=False, im_sequences=None):
    root = support / "WeChat"
    if root.is_symlink() or (root / "connected").is_symlink():
        raise PermissionError("Unexpected WeChat store")
    account = sources.connected(root)
    inventory, events = {}, {key: [] for key in LABELS.values()}
    sequences = {label: [] for label in LABELS.values()} if im_sequences is not None and not stamp_only else None
    digest = hashlib.sha256()
    local = root / "Imported/messages.sqlite3"
    if local.resolve() != local:
        raise PermissionError("Unexpected import location")
    if local.is_file():
        with closing(sources.readonly(local)) as db:
            chats, count = db.execute("SELECT (SELECT count(*) FROM chats),count(*) FROM messages").fetchone()
            inventory["imported"] = dict(chats=chats, count=count)
            digest.update(f"{chats}/{count}".encode())
    if account and (account / "progress.sqlite3").is_file():
        path = account / "progress.sqlite3"
        if path.resolve() != path:
            raise PermissionError("Unexpected mirror location")
        digest.update(account.name.encode())
        seen = set()
        counts = {key: Counter() for key in LABELS.values()}
        with closing(sources.readonly(path)) as db:
            db.execute("BEGIN")
            for row in db.execute(QUERY):
                digest.update(json.dumps(row, ensure_ascii=False).encode())
                if stamp_only:
                    continue
                kind, chat, mid, sent, category, direction, text, consistent = row
                key = LABELS[kind]
                info = counts[key]
                if chat not in seen:
                    info["chats"] += 1
                    seen.add(chat)
                if mid is None:
                    continue
                info["all"] += 1
                flag = None
                if category == "text" and consistent and direction in (1, 2):
                    info["text"] += 1
                    info["own_text"] += int(direction == 2)
                    if isinstance(text, str) and (clean := _clean(text)):
                        flag = direction == 2
                        events[key].append((sent / 1000, chat, clean, flag))
                        info["included"] += 1
                if sequences is not None:
                    # The query orders by kind and chat, so each room gets a local ordinal.
                    sequences[key].append((sent / 1000 if consistent else None, info["chats"], flag))
        inventory["sync"] = {key: {field: row[field] for field in
                             ("all", "chats", "text", "own_text", "included")}
                             for key, row in counts.items()}
        if sources.connected(root) != account:
            raise PermissionError("WeChat account changed")
    if sequences is not None:
        im_sequences.update(sequences)
    return digest.digest(), events, inventory
