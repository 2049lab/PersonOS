"""Synthetic dialogue through the approved, offline native publisher and read-only verifier."""

from __future__ import annotations

import hashlib
import json
import os
import sqlite3
import sys
import unittest
from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
if os.environ.get("TIMEM_SRC"):
    sys.path.insert(1, os.environ["TIMEM_SRC"])

from memory_decisions import check_dialogue, project, verify_session


class BoundClaims(unittest.TestCase):
    def setUp(self):
        self.entries = [
            dict(role=role, content=[dict(text="同一句话。")])
            for role in ("assistant", "user")
        ]
        self.body = "assistant | 同一句话。\nuser | 同一句话。"
        self.answer = dict(kind="decision", support=[0], evidence=[])
        for entry, start in zip(
            self.entries, (self.body.index("同"), self.body.rindex("同"))
        ):
            self.answer["evidence"].append(
                dict(role=entry["role"], span=[start, start + 5], quote="同一句话。")
            )
        self.answer.update(quote="同一句话。", span=self.answer["evidence"][1]["span"])

    def test_same_words_different_owner_and_bad_indices(self):
        check_dialogue(self.body, self.entries, self.answer)
        for refs in ([], [-1], [True], [1], ["0"]):
            with self.subTest(refs=refs), self.assertRaises(ValueError):
                check_dialogue(self.body, self.entries, dict(self.answer, support=refs))
        with self.assertRaises(ValueError):
            check_dialogue(
                self.body,
                self.entries,
                dict(self.answer, span=self.answer["evidence"][0]["span"]),
            )
        with self.assertRaises(ValueError):
            project([("a", self.answer)], {"a#12": ("decided", None)})

    def test_one_segment_multiple_events_and_no_automatic_link_by_time(self):
        a = self.answer
        keys = [f"a#{e['span'][0]}" for e in a["evidence"]]
        changes = {keys[0]: ("proposed", None), keys[1]: ("decided", keys[0])}
        other = dict(a, kind="discussion", support=[])
        changes["b#12"] = ("proposed", None)
        result = project([("a", a), ("b", other)], changes)
        verify_session(list(result.items()))
        self.assertEqual(result["a"]["kind"], "decision")
        self.assertEqual(result["b"]["kind"], "discussion")
        self.assertEqual(result["a"]["resolution"]["events"][0]["next"], keys[1])
        with self.assertRaises(ValueError):
            project(
                [("a", a), ("b", other)],
                dict(changes, **{"b#12": ("withdrawn", keys[1])}),
            )
        with self.assertRaises(ValueError):
            project([("a", other)], {keys[1]: ("decided", None)})
        with self.assertRaises(ValueError):
            verify_session([("a", dict(result["a"], memory="已定旧版本"))])


@unittest.skipUnless(os.getenv("TIMEM_SRC"), "requires TiMem production extensions")
class NativeDecisions(unittest.TestCase):
    # The semantic reader is scripted. The entire publishing, attribution,
    # evidence binding and verification path runs against real temporary databases.
    lines = (
        ("帮我比较两处码头。", "我建议从东岸上船。"),
        ("行程不变。我选东岸上船。", "记录好了。"),
        ("上一条作废，改在西岸上船。", "已更新。"),
        ("这趟船取消，两个地点都不用。", "收到。"),
        ("假如我选东岸会怎样？", "可以试试。"),
        ("返程我选火车。", "明白。"),
    )

    def setUp(self):
        from kristal import Kristal
        from memory_build import encode
        from story_sources import APP, MEMORY_ROUTING, USER

        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = self.root = Path(tmp.name)
        messages = []
        for day, pair in enumerate(self.lines, 1):
            for n, (role, text) in enumerate(zip(("user", "assistant"), pair)):
                messages.append(
                    dict(
                        id=f"m{day}-{n}",
                        at=f"2025-08-{day:02d}T11:0{n}:00+08:00",
                        role=role,
                        content=[dict(type="text", text=text)],
                    )
                )
        meta = dict(library="ChatGPT")
        item = dict(
            kind="conversation",
            subtype="agent.session",
            metadata=meta,
            schema_version="1.0",
            kind_version="1",
            visibility="app",
            external_id="trip",
            occurred_at=messages[0]["at"],
            payload=dict(messages=messages),
        )
        with Kristal(
            config=MEMORY_ROUTING,
            app=APP,
            storage="sqlite",
            data_dir=root / "source",
            pipeline="local",
            llm_provider="mock",
            log_level="ERROR",
        ) as k:
            (saved,) = k.add(user_id=USER, items=[item])
            self.assertEqual(saved["status"], "accepted")
            self.assertTrue(k.flush(user_id=USER, memory_types=["timem"], timeout=30))
            segments = list(
                k.runtime.pipeline.segments.query_user(
                    k.account_domain, USER, light=False
                )
            )
        (root / "source/kristal.db").rename(root / "inputs.db").chmod(0o600)
        digest = hashlib.sha256()
        for s in sorted(segments, key=lambda row: row.segment_id):
            digest.update(
                encode([s.segment_id, s.text, s.entries, s.label.keys, meta]).encode()
            )
        plan = root / "approval.json"
        plan.write_text(
            encode(
                dict(endpoint="offline", model="fixture", snapshot=digest.hexdigest())
            )
        )
        plan.chmod(0o600)
        self.events = [
            (1, "proposed", None),
            (3, "decided", 1),
            (5, "corrected", 3),
            (7, "withdrawn", 5),
            (11, "decided", None),
        ]

    def generate(self, prompt, _image):
        from memory_refine import DECISION_REVIEW
        from timem.production import ATTRIBUTION, BOUNDARIES, INSTRUCTION, REVIEW

        rows = json.loads(prompt.splitlines()[-1])
        if prompt.startswith(DECISION_REVIEW):
            self.assertEqual(len(rows), 13)
            self.assertTrue(rows[3][3])
            self.assertFalse(rows[2][3])
            self.assertFalse(rows[9][3])
            return json.dumps(
                dict(
                    events=[dict(ref=i, state=s, previous=p) for i, s, p in self.events]
                )
            )
        result = []
        for row in rows:
            i = row["i"]
            if prompt.startswith(BOUNDARIES):
                result.append(dict(i=i, starts=list(range(len(row["units"])))))
                continue
            if prompt.startswith(ATTRIBUTION):
                refused = row["quotes"][0][1].startswith("假如")
                result.append(
                    dict(
                        i=i,
                        state="discussion" if refused else "decision",
                        support=[] if refused else [len(row["quotes"]) - 1],
                    )
                )
                continue
            draft = dict(
                i=i,
                title="选择行程",
                summary="已在东岸订票。",
                memory="旧结论：东岸为最终地点。",
                open="",
            )
            if prompt.startswith(INSTRUCTION):
                quote = next(user for user, _ in self.lines if user in row["text"])
                result.append(dict(draft, kind="discussion", quote=quote))
            elif prompt.startswith(REVIEW):
                own = [k for k, role, _ in row["evidence"] if role == "user"]
                kind = (
                    "discussion"
                    if row["evidence"][0][-1] in (self.lines[0][0], self.lines[3][0])
                    else "decision"
                )
                result.append(
                    dict(draft, kind=kind, user_refs=own, assistant_refs=[len(own)])
                )
            else:
                self.fail("Unexpected inference stage")
        return json.dumps(dict(items=result))

    def test_produce_withdraw_reverify_and_reject_stale_edits(self):
        from memory_production import run
        from memory_verify import verify
        from timem import Model

        with patch(
            "memory_build.Transport", side_effect=AssertionError("unexpected network")
        ):
            run(self.root, "all", 1, local_model=Model("fixture", self.generate))
        path = self.root / "kristal.db"
        for name in ("preview.db", "kristal.db"):
            stats = verify(self.root / name)
            self.assertEqual(stats["conversation_turns"], 12)
            self.assertEqual(
                stats["decisions"],
                dict(superseded=3, withdrawn=1, insufficient=1, decided=1),
            )
        report = path.with_suffix(".html").read_text()
        data = json.loads(report.split('id="data">')[1].split("</script>")[0])
        events = [e for row in data["rows"] for e in row.get("events", [])]
        self.assertEqual(len(events), 6)
        self.assertEqual(sum(e["current"] for e in events), 1)
        with closing(sqlite3.connect(path)) as db:
            rows = db.execute("""select event_id,previous_id,next_id,state,status,is_current,quote,segment_id
                                 from timem_decisions order by start_ms""").fetchall()
            self.assertEqual(
                [r[3] for r in rows],
                [
                    "proposed",
                    "decided",
                    "corrected",
                    "withdrawn",
                    "insufficient",
                    "decided",
                ],
            )
            self.assertEqual([r[6] for r in rows if r[5]], ["返程我选火车。"])
            self.assertEqual(rows[1][6], "我选东岸上船。")
            self.assertEqual([r[1] for r in rows[1:4]], [r[0] for r in rows[:3]])
            self.assertEqual([r[2] for r in rows[:3]], [r[0] for r in rows[1:4]])
            self.assertEqual(
                db.execute("""select count(*) from timem_decisions d join timem_provenance p
                                            using(segment_id) where instr((select text from kristal_segments
                                            where segment_id=d.segment_id),d.quote)>0""").fetchone()[
                    0
                ],
                6,
            )
            for level, text in db.execute(
                "select level,content_template from kristal_memories"
            ):
                self.assertNotIn("旧结论", text)
                self.assertNotIn("已在东岸订票", text)
                if level == "session":
                    self.assertIn("已撤回", text)
                    self.assertIn("返程我选火车", text)
                    self.assertNotIn("我选东岸上船", text)
        # The same verified snapshot must be reproducible with no new model call.
        run(
            self.root,
            "all",
            0,
            local_model=Model("fixture", lambda *_: self.fail("cache miss")),
        )
        self.assertEqual(verify(path), stats)
        for statement in (
            "update kristal_memories set data=json_set(data,'$.interpretation.resolution.events[0].current',json('true')) where level='segment'",
            "update kristal_memories set data=json_set(data,'$.interpretation.memory','东岸为最终地点') where level='session'",
            "update kristal_memories set content_template='东岸为最终地点' where level='day'",
            "update kristal_segments set entries=json_set(entries,'$[0].role','assistant')",
            "delete from timem_provenance where segment_id=(select segment_id from timem_decisions where state='withdrawn')",
        ):
            with self.subTest(statement=statement):
                changed = self.root / "changed.db"
                with (
                    closing(sqlite3.connect(path)) as src,
                    closing(sqlite3.connect(changed)) as db,
                ):
                    src.backup(db)
                    db.execute(statement)
                    db.commit()
                with self.assertRaises(ValueError):
                    verify(changed)
        # Reject a cached retraction lacking its predecessor before atomic replace.
        before = path.read_bytes()
        with closing(sqlite3.connect(self.root / "cache.sqlite")) as db:
            db.execute("""update results set answer=json_set(answer, '$.events[3].previous', null)
                          where stage='conclusions'""")
            db.commit()
        with self.assertRaisesRegex(ValueError, "Missing earlier decision"):
            run(self.root, "all", 0, local_model=Model("fixture", self.generate))
        self.assertEqual(path.read_bytes(), before)

    def test_offline_approval_never_falls_through_to_credentials(self):
        from memory_production import open_build
        from timem import Model

        with patch(
            "memory_build.Transport", side_effect=AssertionError("unexpected network")
        ):
            with self.assertRaises(PermissionError):
                open_build(self.root)
            with self.assertRaises(PermissionError):
                open_build(self.root, local_model=Model("unapproved", self.generate))


if __name__ == "__main__":
    unittest.main()
