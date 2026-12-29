"""Publish a synthetic sealed corpus without credentials, model requests or real user data."""
from __future__ import annotations

import hashlib
import os
import sqlite3
import sys
import unittest
from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
if os.environ.get("TIMEM_SRC"):
    sys.path.insert(1, os.environ["TIMEM_SRC"])


class Publication(unittest.TestCase):
    @unittest.skipUnless(os.getenv("TIMEM_SRC"), "requires TiMem production extensions")
    def test_sealed_inputs_and_grounded_output(self):
        from kristal import Kristal
        from memory_build import encode
        from memory_production import open_build
        from memory_publish import publish
        from memory_segments import Cutting
        from story_sources import APP, MEMORY_ROUTING, USER
        from timem.production import validate

        at = "2025-08-01T11:04:00+08:00"
        # The approved offline export is a sealed text snapshot with exact character spans.
        def item(library, kind, subtype, **payload):
            return dict(kind=kind, subtype=subtype, metadata=dict(library=library), schema_version="1.0",
                        kind_version="1", visibility="app", external_id=library, occurred_at=at, payload=payload)

        items = [
            item("PersonOS", "document", "note", content=[dict(type="text", text="The cedar grows here.")]),
            item("Hi", "document", "doc", content=[dict(type="text", text=f"{at} participant The cedar is tall.")]),
            item("ChatGPT", "conversation", "agent.session", messages=[
                dict(id="m1", at=at, role="user", content=[dict(type="text", text="Measure the cedar.")])
            ]),
        ]
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            with Kristal(config=MEMORY_ROUTING, app=APP, storage="sqlite", data_dir=root / "source",
                         pipeline="local", llm_provider="mock", log_level="ERROR") as k:
                saved = k.add(user_id=USER, items=items)
                self.assertEqual([r["status"] for r in saved], ["accepted"] * 3)
                self.assertTrue(k.flush(user_id=USER, memory_types=["timem"], timeout=30))
                segments = list(k.runtime.pipeline.segments.query_user(k.account_domain, USER, light=False))
                self.assertEqual(len(segments), 3)
            snapshot = (root / "source/kristal.db").rename(root / "inputs.db")
            snapshot.chmod(0o600)
            meta = {r["item_id"]: item["metadata"] for r, item in zip(saved, items, strict=True)}
            digest = hashlib.sha256()
            for s in sorted(segments, key=lambda row: row.segment_id):
                info = meta[s.sources[0]["item_id"]]
                digest.update(encode([s.segment_id, s.text, s.entries, s.label.keys, info]).encode())
            approval = root / "approval.json"
            approval.write_text(encode(dict(endpoint="offline", model="fixture", snapshot=digest.hexdigest())))
            approval.chmod(0o600)
            engine = SimpleNamespace(version="fixture")
            with patch("memory_build.Transport", return_value=SimpleNamespace(model=engine)):
                build = open_build(root)
            self.addCleanup(build.store.close)
            rows, parents = Cutting(build).build_segments()
            self.assertEqual(len(rows), 3)
            answers = {}
            for row in rows:
                obs = build.model.observation(build.prepare(row))
                if build.info(row)["library"] == "Hi":
                    self.assertEqual(obs.kind, "conversation/chat.im")
                    self.assertEqual(row.entries[0]["role"], "participant")
                answers[row.segment_id] = validate(
                    obs, dict(title="Cedar", summary="Tree height", memory="A cedar was mentioned.",
                              kind="reference", quote="cedar", open=""), engine,
                )
            publish(build, rows, parents, answers, {}, preview=True)
            with closing(sqlite3.connect(root / "preview.db")) as db:
                self.assertEqual(db.execute("SELECT count(*) FROM timem_review WHERE quote='cedar'").fetchone(), (3,))
                self.assertEqual(db.execute("SELECT DISTINCT memory_type FROM kristal_memories").fetchall(), [("timem",)])
                self.assertEqual(db.execute("SELECT count(DISTINCT parent) FROM timem_provenance").fetchone(), (3,))


if __name__ == "__main__":
    unittest.main()
