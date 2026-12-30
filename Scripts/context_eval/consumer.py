"""Evaluate natural queries before and after the real local MCP transport."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sqlite3
import sys
import tempfile
from contextlib import chdir, closing
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import native
from engine import CHANNELS, ROOT, Session, capture
from scoring import score, suite, summarize


def delivery(docs, case, items):
    """Use only delivered text to test support. Never hydrate a missing quote."""
    if len(items) > 5 or len({item["id"] for item in items}) != len(items):
        raise ValueError("Invalid MCP page")
    hits = []
    for item in items:
        key = item["id"]
        doc = docs[key]
        channel, _, source = CHANNELS[doc["source"]]
        expected = dict(agents="session", manual="note", files="file")[channel]
        if (item["kind"] != expected or item["source"] != source or item["title"] != doc["title"]
                or item["created"] != datetime.fromisoformat(doc["at"]).timestamp()):
            raise ValueError(f"Wrong attribution for {key}")
        # Direct conversation matches can include the archive's own speaker prefix.
        text = item["text"]
        if channel == "agents" and text == "我\n" + doc["text"]:
            text = text[2:]
        if not text or text not in doc["text"]:
            raise ValueError(f"Text differs from original {key}")
        hits.append(dict(id=key, excerpt=text))
    row = score(docs, case, hits)
    row["items"] = items
    return row


def compare(session, read, docs, cases):
    retrieved, delivered, partial = [], [], []
    for q in cases:
        term = q["question"]
        retrieved.append(score(docs, q, session.query(term)))
        items = read(term)
        delivered.append(delivery(docs, q, items))
        if len(q["need"]) > 1:
            selected = read(term, "first")
            if selected != items[:1]:
                raise ValueError(f"Selection mismatch: {q['id']}")
            partial.append(delivery(docs, q, selected))
    if read(cases[0]["question"], "deny"):
        raise ValueError("Denied items reached the caller")
    return dict(
        runtime=session.info,
        corpus_sha256=hashlib.sha256(json.dumps([docs, cases], sort_keys=True).encode()).hexdigest(),
        retrieval=summarize(retrieved), delivered=summarize(delivered), first_only=summarize(partial),
        receipt_checks=sum(len(r["items"]) for r in delivered + partial),
        denied_empty=True, first_rows=partial,
        rows=[dict(retrieval=a, delivered=b) for a, b in zip(retrieved, delivered)],
    )


def measure(exe, docs, cases):
    # Each evaluation gets a new registry, two independent readers, and a new
    # stdio connector. Set HOME before loading the SDK, even for in-process calls.
    with tempfile.TemporaryDirectory(prefix="context-eval-") as tmp, chdir(tmp):
        home = Path(tmp).resolve()
        support = home / "support"
        os.environ.clear()
        os.environ.update(HOME=str(home), PATH="/usr/bin:/bin", TMPDIR=str(home), TZ="UTC")
        sys.path.insert(0, str(ROOT / "Mac/Kristal"))
        import archive
        import original_search
        from loguru import logger

        with native.agent(exe, home) as (state, read):
            root = support / ".kristal"
            originals = {}
            for key, doc in docs.items():
                try:
                    originals[key], = archive.request(root, capture(key, doc))["rows"]
                finally:
                    logger.remove()
            with (closing(sqlite3.connect(support / "PersonOS.sqlite3")) as db,
                  closing(original_search.DesktopSearch(support)) as reader):
                report = compare(Session(reader, root, db, originals), read, docs, cases)
            report["local_model"] = state
            return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="context-build-") as build:
        exe = native.build(Path(build).resolve())
        report = measure(exe, *suite())
    if args.json:
        print(json.dumps(report, ensure_ascii=False, indent=2))
        return
    print("runtime", report["runtime"])
    for stage in ("retrieval", "delivered", "first_only"):
        print(stage, report[stage])
    print("receipts", report["receipt_checks"], "model", report["local_model"])


if __name__ == "__main__":
    main()
