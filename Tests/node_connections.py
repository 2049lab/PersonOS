"""Run with the optional archive runtime and only synthetic local connections."""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest

SOURCES = Path(__file__).resolve().parents[1] / "Mac/Kristal"


def digest(s):
    return hashlib.sha256(s.encode()).hexdigest()


class Mirrors(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.pin = digest("fixture")

    def connect(self, name, items):
        from kristal import Kristal

        folder = self.root / name / self.pin
        folder.mkdir(parents=True)
        (folder.parent / "connected").write_text(self.pin)
        with Kristal(app="personos", data_dir=folder / "Kristal", storage="sqlite",
                     pipeline="off", llm_provider="mock", log_level="ERROR") as k:
            if name == "Hi":
                sys.path.insert(0, str(SOURCES))
                from vertical_context import ensure_im
                ensure_im(k)
            for start in range(0, len(items), 10):
                result = k.add(user_id="local", items=items[start:start+10])
                self.assertTrue(all(row["status"] == "accepted" for row in result))
        db = sqlite3.connect(folder / "progress.sqlite3")
        self.addCleanup(db.close)
        return db

    def read(self, name, after=None, rejected=False):
        req = dict(support=str(self.root), source=name, pin=self.pin, after=after)
        p = subprocess.run([sys.executable, "-IB", SOURCES / "node_connections.py"], input=json.dumps(req),
                           timeout=60, text=True, capture_output=True,
                           env=dict(HOME=str(self.root), PATH=os.defpath, LANG="en_US.UTF-8"))
        if rejected:
            self.assertNotEqual(p.returncode, 0)
            self.assertFalse(p.stdout)
            return None
        self.assertEqual(p.returncode, 0)
        self.assertFalse("private-" in p.stdout)
        self.assertFalse(str(self.root) in p.stdout)
        return json.loads(p.stdout)

    def test_hi(self):
        def item(chat):
            thread = digest(chat + "/")
            msg = dict(id="private-message", at="2026-01-02T03:04:05+00:00", role="user", message_type="text",
                       content=[dict(type="text", text="Hello"), dict(type="json", data={"label": "private-note"})])
            return dict(schema_version="1.0", kind_version="1", source={"origin": "hi"}, visibility="app",
                        kind="conversation", subtype="chat.im", thread_id=thread, external_id=thread + "-1",
                        occurred_at=msg["at"], payload=dict(title="Hi", messages=[msg]))
        db = self.connect("Hi", [item("active"), item("private-chat")])
        db.executescript("""
            CREATE TABLE preferences(id TEXT, listed INT, mode TEXT);
            INSERT INTO preferences VALUES('active',1,'normal'),('private-chat',1,'excluded');
            CREATE VIEW eligible AS SELECT id AS chat, '' AS topic FROM preferences;
        """)
        first = self.read("Hi")["documents"]
        self.assertEqual(len(first), 1)
        self.assertIn("Hello", first[0]["text"])
        self.assertEqual(len(first[0]["id"]), 64)
        db.execute("UPDATE preferences SET listed=0")
        db.commit()
        self.assertFalse(self.read("Hi")["documents"])
        (self.root / "Hi/connected").write_text(digest("new account"))
        self.read("Hi", rejected=True)

    def test_redoc(self):
        def item(n):
            body = "Hello " + str(n) if n < 58 else "private-hidden"
            return dict(schema_version="1.0", kind_version="1", source={"origin": "redoc"}, visibility="app",
                        kind="document", subtype="doc", external_id=digest(str(n)), occurred_at="2026-01-02T03:04:05+00:00",
                        payload=dict(title="Document", url="https://example.org/private-url",
                                     content=[dict(type="text", text=body)]))
        db = self.connect("REDoc", [item(i) for i in range(59)])
        db.executescript("CREATE TABLE tracked(id TEXT); CREATE VIEW eligible AS SELECT id FROM tracked;")
        db.executemany("INSERT INTO tracked VALUES(?)", [(str(i),) for i in range(58)])
        db.commit()
        page = self.read("REDoc")
        self.assertEqual(len(page["documents"]), 51)
        self.assertEqual(len(page["next"]), 64)
        more = self.read("REDoc", page["next"])
        self.assertIsNone(more["next"])
        self.assertEqual(len({row["id"] for row in page["documents"] + more["documents"]}), 58)
        db.execute("DELETE FROM tracked")
        db.commit()
        self.assertFalse(self.read("REDoc")["documents"])


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as home:
        os.environ["HOME"] = home
        unittest.main(verbosity=2)
