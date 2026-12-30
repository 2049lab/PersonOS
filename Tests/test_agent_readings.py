"""Fictional, private, published data for AgentReadingCheck. No installed service or model."""

from __future__ import annotations

import contextlib
import io
import json
import os
import shlex
import sqlite3
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).parent))
from test_archive import archive, capture
from test_session_memory import Model, worker


class PublishedReadings(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(dir="/tmp")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.support = self.root / "library"
        self.support.mkdir(mode=0o700)
        self.archive = self.support / ".kristal"
        self.folder = self.support / "TiMem/sessions"
        self.model = "fiction/" + "a" * 64
        self.policy = sqlite3.connect(self.support / "PersonOS.sqlite3")
        self.addCleanup(self.policy.close)
        with self.policy:
            self.policy.execute("create table policy(key text primary key, value text not null)")
            self.policy.executemany("insert into policy values(?, ?)", [
                ("session_memory_generation", "synthetic"), ("session_memory_route", self.model),
                ("session_memory_l2", "on"), ("session_memory_l3", "on"),
            ])
        for name in ("timeline.enabled", "l3.enabled"):
            self.folder.mkdir(mode=0o700, parents=True, exist_ok=True)
            (self.folder / name).touch(mode=0o600)
        turns = [
            dict(role="user", text="我决定以后优先考虑蓝色路线。", at=1743523140.25),
            dict(role="assistant", text="这是助手建议，不能用作本人依据。", at=1743523141.5),
            dict(role="user", text="我决定周末再比较西边的路线。", at=1743523260.5),
        ]
        text = "\n\n".join(("我" if t["role"] == "user" else "Codex") + "\n" + t["text"] for t in turns)
        row = capture("fiction-session", kind="conversation", source="Codex", turns=turns, text=text)
        archive.request(self.archive, dict(op="put", channel="agents", capture=row))
        inventory = worker.state(self.support, self.archive)
        items = list(worker.snapshot(self.archive, inventory.disabled, [archive.key(row["id"])]))
        self.db = worker.open_db(self.folder)
        self.addCleanup(self.db.close)
        generation = worker.digest([inventory.stamp, self.model])
        jobs = worker.reconcile(self.db, items, {}, generation, self.model, lambda: True,
                                access=inventory.access, for_timeline=True)
        self.assertEqual(len(jobs), 1)
        self.assertTrue(worker.finish(self.db, jobs[0], Model(), lambda: True))
        worker.timeline.publish(self.db, self.folder / "timeline.js", generation, items, worker.lookup, lambda: True)
        change = dict(kind="决定", topic="路线", title="周末比较两条路线",
                      summary="我决定先看蓝色路线，再比较西边的路线。", refs=["U1", "U3"])
        paths = [dict(change, kind=kind, stage="决定") for kind in ("project", "goal")]
        worker.changes.refresh(self.db, worker.lookup, self.model, lambda _: True,
                               lambda *_: json.dumps({"events": [change]}))
        # These citations span midnight. Model an existing queue so the legacy
        # parser and the full approval path still exercise both original turns.
        job, = worker.project_paths.plan(self.db, self.model)
        inputs = self.db.execute("""
            select s.item,s.version,s.recipe,json_extract(s.reading,'$.thread'),t.data,p.answer
            from sessions s join timeline_inputs t using(id) join parts p using(id)
            where s.id=? and p.position=0
        """, (job.key,)).fetchone()
        legacy = worker.digest([worker.project_paths.LEGACY_VERSION, self.model, *inputs])
        with self.db:
            self.db.execute("update session_paths set stamp=? where id=?", (legacy, job.key))
        worker.project_paths.refresh(self.db, self.model, lambda _: True, lambda *_: json.dumps({"events": paths}))
        data = worker.changes.report(self.db)
        data["perspectives"] = worker.project_paths.report(self.db, {row["id"]})
        self.assertEqual(len(data["events"]), 1)
        self.assertEqual(len(data["perspectives"]), 2)
        worker.timeline.write(self.folder / "changes.js", generation, data, lambda: True, variable="personosChanges")

    def projected(self, agent=True):
        swift = (worker.ROOT / "Mac/App/SessionReadings.swift").read_text()
        script = textwrap.dedent(swift.split('let projection = #"""', 1)[1].split('"""#', 1)[0])
        args = ["-", str(worker.LIB), str(self.support), str(self.archive)] + (["agent"] if agent else [])
        result = io.StringIO()
        with patch.object(sys, "path", list(sys.path)), patch.object(sys, "argv", args), contextlib.redirect_stdout(result):
            exec(script, {})
        return json.loads(result.getvalue() or "{}")

    def test_pointers_are_private_and_must_match_the_current_turn(self):
        self.assertNotIn("pointers", self.projected(False)["sessions"][0])
        current = self.projected()
        self.assertEqual(len(current["automatic"]), 1)
        self.assertEqual([p["pointer"] for p in current["sessions"][0]["pointers"]],
                         ["turn-000000000", "turn-000000002"])
        with self.db:
            self.db.execute("update timeline_coverage set pointers=json_remove(pointers,'$.U3')")
        self.assertEqual(len(self.projected()["sessions"][0]["pointers"]), 1)
        for malformed in ["broken", "[]", '{"U1": ["not-iso", "turn-000000000"]}', '{"U1": [false, {}]}']:
            with self.db:
                self.db.execute("update timeline_coverage set pointers=?", (malformed,))
            self.assertEqual(self.projected()["sessions"][0]["pointers"], [])
        with self.db:
            self.db.execute("drop table timeline_coverage")
        self.assertEqual([p["label"] for p in self.projected()["sessions"][0]["pointers"]], ["U1"])

    def test_managed_revocation_wins_even_with_old_files(self):
        for disabled in ("session_memory_l2", "session_memory_l3"):
            with self.policy:
                self.policy.execute("update policy set value='off' where key=?", (disabled,))
            self.assertEqual(self.projected(), {})
            self.assertEqual(self.projected(False).get("automatic", []), [])
            with self.policy:
                self.policy.execute("update policy set value='on' where key=?", (disabled,))
        with self.db:
            self.db.execute("update session_changes set state='pending'")
        self.assertEqual(self.projected()["automatic"], [])

    @unittest.skipUnless(os.environ.get("AGENT_READING_CHECK"), "Pass the compiled AgentReadingCheck path")
    def test_local_approval(self):
        # The child has its own HOME. Keep this temporary entry point on the
        # same interpreter as the synthetic worker, including any virtualenv.
        python = self.root / "Library/Application Support/PersonOS/Runtime/kristal-0.2.3/bin/python"
        python.parent.mkdir(parents=True)
        python.write_text(f'#!/bin/sh\nexec {shlex.quote(sys.executable)} "$@"\n')
        python.chmod(0o700)
        result = subprocess.run(
            [os.environ["AGENT_READING_CHECK"], "--published"], cwd=worker.ROOT,
            env=dict(HOME=str(self.root), CFFIXED_USER_HOME=str(self.root), PERSONOS_HOME=str(self.support),
                     PERSONOS_MEDIA=str(self.root / "media"), PATH="/usr/bin:/bin", TZ="Asia/Shanghai"),
            timeout=90, text=True, capture_output=True,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("PASS  Mac approval", result.stdout)


if __name__ == "__main__":
    unittest.main()
