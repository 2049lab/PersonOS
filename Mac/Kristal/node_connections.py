"""Read one approved local connector through the desktop snapshot reader.

No provider calls. Return plain text and opaque continuation keys only.
"""
from __future__ import annotations

import json
import math
import os
import re
import sys
from contextlib import closing
from datetime import datetime
from pathlib import Path

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from story_sources import connected, digest, original_items, readonly

MAX_DOCUMENT = 512 * 1024
MAX_PAGE = 4 * 1024 * 1024


def grant(root, source, pin):
    """Same eligible views as story_sources.libraries, limited to one subscription."""
    folder = connected(root / source)
    if folder is None or folder.name != pin:
        raise ValueError("Connection changed")
    with closing(readonly(folder / "progress.sqlite3")) as db:
        if source == "Hi":
            allowed = {digest(chat + "/" + topic) for chat, topic in db.execute(
                """SELECT e.chat,e.topic FROM eligible e JOIN preferences p ON p.id=e.chat
                   WHERE p.listed=1 AND p.mode IN ('normal','focus')""")}
        elif source == "REDoc":
            allowed = {digest(key) for key, in db.execute("SELECT id FROM eligible")}
        else:
            raise ValueError("Unsupported subscription")
    return folder / "Kristal", allowed


def plain(blocks):
    return "\n".join(b["text"] for b in blocks if b.get("type") == "text" and
                     not b.get("withheld") and isinstance(b.get("text"), str)).strip()


def timestamp(value):
    try:
        stamp = float(value)
        if stamp > 1e11:
            stamp /= 1000
    except (TypeError, ValueError):
        try:
            stamp = datetime.fromisoformat(str(value)).timestamp()
        except (ValueError, OSError, OverflowError):
            return 0
    return stamp if math.isfinite(stamp) and 0 < stamp <= 253402300799 else 0


def document(source, pin, item, allowed):
    external = item.get("external_id")
    if not external or item.get("withheld"):
        return
    payload = item["payload"]
    if source == "Hi":
        if item.get("thread_id") not in allowed or (item["kind"], item["subtype"]) != ("conversation", "chat.im"):
            return
        rows = []
        for message in payload.get("messages", []):
            if message.get("withheld") or message.get("role") not in {"user", "participant"}:
                continue
            text = plain(message.get("content", []))
            if text:
                rows.append(f"{message.get('at', '')} {message['role']}  {text}")
        text = "\n".join(rows)
    else:
        if external not in allowed or (item["kind"], item["subtype"]) != ("document", "doc"):
            return
        text = plain(payload.get("content", []))
    if not text or len(text.encode()) > MAX_DOCUMENT:
        return
    modified = timestamp((item.get("metadata") or {}).get("modified")) or timestamp(item.get("occurred_at"))
    return dict(id=digest(source + "/" + pin + "/" + external), title=(payload.get("title") or source)[:160],
                text=text, modified=modified)


def page(support, source, pin, after=None):
    if source not in ("Hi", "REDoc") or not re.fullmatch("[a-f0-9]{64}", pin):
        raise ValueError("Unsupported connection")
    path, allowed = grant(support, source, pin)
    documents = []
    used = 0
    next_key = None
    with closing(original_items(path)) as items:
        for item in items:
            row = document(source, pin, item, allowed)
            if not row:
                continue
            if after:
                if row["id"] == after:
                    after = None
                continue
            size = len(json.dumps(row, ensure_ascii=False).encode())
            if len(documents) >= 51 or used + size > MAX_PAGE:
                next_key = documents[-1]["id"]
                break
            documents.append(row)
            used += size
    if grant(support, source, pin) != (path, allowed):
        raise ValueError("Connection changed")
    return dict(documents=documents, next=next_key)


if __name__ == "__main__":
    os.umask(0o077)
    try:
        request = json.load(sys.stdin)
        result = page(Path(request["support"]), request["source"], request["pin"], request.get("after"))
        print(json.dumps(result, ensure_ascii=False))
    except Exception:
        # Do not forward provider paths, account identifiers or underlying errors.
        sys.exit(1)
