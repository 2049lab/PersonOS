"""Use the checkout's real archive writer, permission snapshot and desktop reader."""

from __future__ import annotations

import os
import sqlite3
import sys
import tempfile
import time
from contextlib import chdir, closing, contextmanager
from datetime import datetime
from importlib.metadata import version
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
WORKER = HERE.parent if HERE.parent.name == "Kristal" else ROOT / "Mac/Kristal"
CHANNELS = {
    "聊天": ("agents", "conversation", "ChatGPT"),
    "文件": ("files", "file", "文档"),
    "照片转写": ("files", "file", "照片文字摘录"),
    "会议": ("manual", "journal", "会议纪要"),
}


def capture(key, doc):
    channel, kind, source = CHANNELS[doc["source"]]
    at = datetime.fromisoformat(doc["at"]).timestamp()
    row = dict(id=key, title=doc["title"], kind=kind, source=source,
               text=doc["text"], created=at, updated=at, url="", html="",
               attachment="", note="", tags=[], anchor="")
    if channel == "agents":
        import archive

        # The fixture clock advances a minute per turn. Let the real archive
        # render the transcript and assign stable turn identifiers.
        parts = doc.get("turns", [dict(role="user", text=doc["text"])])
        if not parts or "\n\n".join(part["text"] for part in parts) != doc["text"]:
            raise ValueError("Fixture text must match its turns")
        row["source"] = doc.get("agent", source)
        row["turns"] = [dict(role=part["role"], text=part["text"], at=at + 60 * i) for i, part in enumerate(parts)]
        row["updated"] = row["turns"][-1]["at"]
        row["text"] = archive.transcript(archive.messages(row, None), row["source"])
    return dict(op="put", channel=channel, capture=row)


class Session:
    def __init__(self, reader, root, policy, originals):
        self.reader, self.root, self.policy = reader, root, policy
        self.originals = originals
        self.ids = {row["itemID"]: key for key, row in originals.items()}
        self.allowed = {row["itemID"]: row["version"] for row in originals.values()}
        if len(self.ids) != len(originals):
            raise ValueError("Original identities collapsed during capture")
        if reader.shared.embedder.installed:
            raise RuntimeError("Expected an empty offline support directory")
        engine = type(reader.catalog.memory)
        self.info = dict(engine=engine.__module__ + "." + engine.__name__,
                         kristal=version("kristal"), timem=version("timem-core"),
                         vectors=False, readings=False)

    def query(self, term, *, options=None, limit=5, keys=None, trace=None):
        # Keep the original caller allowlist even after revocation. The reader
        # must invalidate its warm snapshot without help from the evaluator.
        allowed = {k: v for k, v in self.allowed.items() if keys is None or self.ids[k] in keys}
        hits = self.reader.call(dict(archive=str(self.root), term=term, allowed=allowed,
                                     excluded=[], limit=limit, readings=False,
                                     retrieval=options or {}), trace=trace)["hits"]
        if len(hits) > limit:
            raise ValueError("Desktop reader exceeded requested limit")
        result = []
        for hit in hits:
            item = hit["item"]
            if hit["version"] != allowed[item] or not hit.get("raw") or not hit["segment"]:
                raise ValueError("Invalid original hit")
            key = self.ids[item]
            result.append(dict(id=key, channel=self.originals[key]["channel"], version=hit["version"],
                               excerpt=hit["excerpt"], citations=hit.get("citations", [])))
        return result

    def verified_quotes(self, key, doc, citations):
        """Resolve only the cited ranges against the archived synthetic conversation."""
        import archive

        row = capture(key, doc)["capture"]
        if row["text"] != self.originals[key]["capture"]["text"]:
            raise ValueError("Conversation text changed")
        messages = archive.messages(row, None)
        positions = {m["id"]: i for i, m in enumerate(messages)}
        quotes = []
        for link in citations:
            index = positions.get(link["id"])
            if index is None:
                raise ValueError("Missing original turn")
            message = messages[index]
            text = message["content"][0]["text"]
            start, length = link["offset"], link["length"]
            if (message["role"] != link["role"] or
                    datetime.fromisoformat(message["at"]) != datetime.fromisoformat(link["at"]) or
                    type(start) is not int or type(length) is not int or not 0 <= start < start + length <= len(text)):
                raise ValueError("Invalid original turn or range")
            quotes.append(dict(index=index, offset=start, role=message["role"], text=text[start:start + length]))
        return sorted(quotes, key=lambda quote: (quote["index"], quote["offset"]))

    def _grant(self, keys, level):
        import archive
        from kristal.domain.models import PermissionRecord

        with archive.Kristal(app=archive.APP, data_dir=self.root, storage="sqlite",
                             pipeline="off", llm_provider="mock", log_level="ERROR") as sdk:
            grant = PermissionRecord("context-eval", sdk.account_domain, archive.USER,
                                     archive.APP, archive.APP, level, "user", archive.stamp(1744358400),
                                     item_ids=[self.originals[k]["itemID"] for k in keys])
            sdk.services.ctx.permissions.save(grant)

    @contextmanager
    def withdraw(self, scope, keys):
        if scope == "item":
            self._grant(keys, "deny")
            try:
                yield set(keys)
            finally:
                self._grant(keys, "app")
        elif scope == "files":
            with self.policy:
                self.policy.execute("insert into policy values ('files','off')")
            try:
                yield {k for k, row in self.originals.items() if row["channel"] == "files"}
            finally:
                with self.policy:
                    self.policy.execute("delete from policy where key='files'")
        else:
            raise ValueError(scope)


@contextmanager
def _environment(home):
    old = dict(os.environ)
    old_temp, old_path = tempfile.tempdir, sys.path[:]
    try:
        os.environ.clear()
        os.environ.update(HOME=str(home), TMPDIR=str(home), PATH="/usr/bin:/bin", TZ="UTC")
        time.tzset()
        tempfile.tempdir = str(home)
        sys.path.insert(0, str(WORKER))
        yield
    finally:
        tempfile.tempdir, sys.path[:] = old_temp, old_path
        os.environ.clear()
        os.environ.update(old)
        time.tzset()


@contextmanager
def desktop(docs):
    # Only called by the dedicated CLI process. Isolate SDK defaults, logs,
    # temporary stores and .env lookup before importing any production modules.
    os.umask(0o077)
    with (tempfile.TemporaryDirectory(prefix="context-eval-") as directory, chdir(directory),
          _environment(Path(directory).resolve())):
        home = Path(directory).resolve()
        import archive
        import original_search
        from loguru import logger

        support, root = home / "support", home / "archive"
        support.mkdir()
        with closing(sqlite3.connect(support / "PersonOS.sqlite3")) as db:
            db.execute("create table policy(key text primary key, value text not null)")
            originals = {}
            for key, doc in docs.items():
                try:
                    originals[key], = archive.request(root, capture(key, doc))["rows"]
                finally:
                    logger.remove()
            with closing(original_search.DesktopSearch(support)) as reader:
                yield Session(reader, root, db, originals)
