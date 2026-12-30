"""Real SQLite publication from incremental, synthetic, sealed source snapshots."""

from __future__ import annotations

import hashlib
import json
import os
import sqlite3
import sys
import unittest
from contextlib import closing, redirect_stdout
from io import StringIO
from pathlib import Path
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
if os.environ.get("TIMEM_SRC"):
    sys.path.insert(1, os.environ["TIMEM_SRC"])

from memory_decision_history import binding, read

TOPIC = dict(object="渡轮", scope="秋游")
CASES = {
    "a": ("秋游渡轮我选东岸。", "decided", dict(TOPIC, value="东岸")),
    "b": (
        "秋游渡轮从东岸改为西岸。",
        "corrected",
        dict(TOPIC, value="西岸", replaces="东岸"),
    ),
    "c": ("秋游渡轮撤销西岸选择。", "withdrawn", dict(TOPIC, replaces="西岸")),
    "d": ("秋游渡轮我选南岸。", "decided", dict(TOPIC, value="南岸")),
    "e": ("春游渡轮我选东岸。", "decided", dict(TOPIC, scope="春游", value="东岸")),
    "f": ("秋游渡轮东岸还需复核。", "insufficient", dict(TOPIC, replaces="东岸")),
    "g": ("秋游火车我选东岸。", "decided", dict(TOPIC, object="火车", value="东岸")),
    "h": ("秋游渡轮我重新选东岸。", "decided", dict(TOPIC, value="东岸")),
    "i": (
        "秋游渡轮从东岸改为北岸。",
        "corrected",
        dict(TOPIC, value="北岸", replaces="东岸"),
    ),
    "j": (
        "秋游渡轮从东岸改去外港吗？",
        "corrected",
        dict(TOPIC, value="外港", replaces="东岸"),
    ),
    "k": ("秋游渡轮手记决定选内港。", "decided", dict(TOPIC, value="内港")),
}


class Contract(unittest.TestCase):
    def test_anchors_cannot_be_invented_or_sourced_from_an_assistant(self):
        quote, state, fields = CASES["b"]
        for role, bad in [
            ("assistant", fields),
            ("user", dict(fields, scope="春游")),
            ("user", dict(fields, replaces="北岸")),
            ("user", dict(fields, scope="渡轮")),
            ("user", dict(fields, value="")),
        ]:
            with self.subTest(role=role, bad=bad), self.assertRaises(ValueError):
                binding(state, bad, dict(role=role, quote=quote))

    def test_legacy_reader(self):
        with TemporaryDirectory() as folder:
            path = Path(folder) / "old.db"
            self.assertEqual(read(path)["status"], "waiting")
            with closing(sqlite3.connect(path)) as db:
                db.execute("create table timem_review(segment_id)")
                self.assertEqual(read(path)["status"], "unavailable")
                db.execute(
                    "create view timem_decisions as select segment_id from timem_review"
                )
                self.assertEqual(
                    read(path, subject="渡轮", scope="秋游")["status"], "unavailable"
                )


@unittest.skipUnless(os.getenv("TIMEM_SRC"), "requires TiMem production extensions")
class CrossSource(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        from kristal import Kristal
        from story_sources import APP, MEMORY_ROUTING, USER

        tmp = TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.source = Path(tmp.name)
        items = []
        for i, (name, (quote, _, _)) in enumerate(CASES.items()):
            at = f"2025-08-{i + 1:02d}T12:00:00+08:00"
            content = [dict(type="text", text=quote)]
            if name in ("c", "k"):
                meta = dict(
                    library="PersonOS",
                    channel="manual",
                    kind="journal",
                    original="manual-note",
                )
                source = dict(
                    kind="document", subtype="note", payload=dict(content=content)
                )
            else:
                meta = dict(library="ChatGPT", original="chat-" + name)
                source = dict(
                    kind="conversation",
                    subtype="agent.session",
                    payload=dict(
                        messages=[
                            dict(id="m-" + name, at=at, role="user", content=content)
                        ]
                    ),
                )
            items.append(
                dict(
                    source,
                    metadata=meta,
                    schema_version="1.0",
                    kind_version="1",
                    visibility="app",
                    external_id=name,
                    occurred_at=at,
                )
            )
        with Kristal(
            config=MEMORY_ROUTING,
            app=APP,
            storage="sqlite",
            data_dir=cls.source,
            pipeline="local",
            llm_provider="mock",
            log_level="ERROR",
        ) as k:
            saved = k.add(user_id=USER, items=items)
            assert all(r["status"] == "accepted" for r in saved)
            assert k.flush(user_id=USER, memory_types=["timem"], timeout=30)
            cls.segments = list(
                k.runtime.pipeline.segments.query_user(
                    k.account_domain, USER, light=False
                )
            )
        cls.keys = {r["item_id"]: n for r, n in zip(saved, CASES, strict=True)}
        cls.meta = {
            r["item_id"]: item["metadata"] for r, item in zip(saved, items, strict=True)
        }

    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.calls = []

    def generate(self, prompt, _image):
        from memory_refine import DECISION_REVIEW
        from timem.production import ATTRIBUTION, INSTRUCTION, REVIEW

        rows = json.loads(prompt.splitlines()[-1])
        if prompt.startswith(DECISION_REVIEW):
            (quote,) = [r[-1] for r in rows]
            self.calls.append(quote)
            _, state, fields = next(v for v in CASES.values() if v[0] == quote)
            return json.dumps(
                dict(events=[dict(ref=0, state=state, previous=None, binding=fields)])
            )
        out = []
        for row in rows:
            i = row["i"]
            if prompt.startswith(ATTRIBUTION):
                out.append(dict(i=i, state="decision", support=[0]))
                continue
            draft = dict(
                i=i,
                title="出游安排",
                summary="已确认旧地点。",
                memory="旧地点不变。",
                open="",
            )
            if prompt.startswith(INSTRUCTION):
                quote = next(v[0] for v in CASES.values() if v[0] in row["text"])
                out.append(
                    dict(
                        draft,
                        kind="decision" if quote == CASES["k"][0] else "discussion",
                        quote=quote,
                    )
                )
            elif prompt.startswith(REVIEW):
                kind = (
                    "discussion"
                    if row["evidence"][0][-1] in (CASES["f"][0], CASES["j"][0])
                    else "decision"
                )
                out.append(dict(draft, kind=kind, user_refs=[0], assistant_refs=[]))
            else:
                self.fail("Unexpected inference")
        return json.dumps(dict(items=out))

    def publish(self, visible, *, cached=False):
        from memory_build import encode
        from memory_production import run
        from memory_verify import verify
        from timem import Model

        # Keep source/turn IDs stable between versions, as in a real incremental export.
        path = self.root / "inputs.db"
        with (
            closing(sqlite3.connect(self.source / "kristal.db")) as src,
            closing(sqlite3.connect(path)) as db,
        ):
            src.backup(db)
            digest = hashlib.sha256()
            for s in sorted(self.segments, key=lambda x: x.segment_id):
                item = s.sources[0]["item_id"]
                if self.keys[item] not in visible:
                    db.execute(
                        "delete from kristal_segments where segment_id=?",
                        (s.segment_id,),
                    )
                    db.execute("delete from kristal_items where item_id=?", (item,))
                else:
                    digest.update(
                        encode(
                            [
                                s.segment_id,
                                s.text,
                                s.entries,
                                s.label.keys,
                                self.meta[item],
                            ]
                        ).encode()
                    )
            db.commit()
        path.chmod(0o600)
        plan = self.root / "approval.json"
        plan.write_text(
            encode(
                dict(endpoint="offline", model="fixture", snapshot=digest.hexdigest())
            )
        )
        plan.chmod(0o600)
        with redirect_stdout(StringIO()):
            run(
                self.root,
                "all",
                0 if cached else 1,
                local_model=Model("fixture", self.generate),
            )
        path = self.root / "kristal.db"
        verify(path)
        return read(path, subject="渡轮", scope="秋游")

    def test_incremental_edits_withdrawal_deletion_and_stale_replay(self):
        self.assertEqual([e["choice"] for e in self.publish("a")["current"]], ["东岸"])
        corrected = self.publish("ab")
        self.assertEqual([e["choice"] for e in corrected["current"]], ["西岸"])
        self.assertEqual(len(self.calls), 2)
        self.assertEqual(self.publish("ab", cached=True), corrected)
        withdrawn = self.publish("abc")
        self.assertEqual(self.calls, [CASES[n][0] for n in "abc"])
        self.assertEqual(withdrawn["current"], [])
        a, b, c = withdrawn["history"]
        self.assertEqual(
            [a["status"], b["status"], c["status"]],
            ["superseded", "superseded", "withdrawn"],
        )
        self.assertEqual((a["next_id"], b["next_id"]), (b["event_id"], c["event_id"]))
        self.assertEqual(
            (b["previous_id"], c["previous_id"]), (a["event_id"], b["event_id"])
        )
        self.assertEqual(c["original"], "manual-note")
        self.assertEqual(a["locator"], {"message_id": "m-a"})
        self.assertTrue(all(e["parents"] for e in withdrawn["history"]))
        self.assertEqual(read(self.root / "preview.db")["current"], [])
        for visible in ("ab", "", "a", "ab", "abc"):
            result = self.publish(visible, cached=True)
            self.assertEqual(result["current"], [])
            self.assertEqual(read(self.root / "preview.db")["current"], [])
            self.assertEqual(
                [x["quote"] for x in result["history"]], [CASES[n][0] for n in visible]
            )
        fresh = self.publish("abh")
        self.assertEqual([e["original"] for e in fresh["current"]], ["chat-h"])

    def test_removed_current_cannot_reappear_on_stale_source_replay(self):
        self.assertEqual(len(self.publish("a")["current"]), 1)
        self.assertEqual(self.publish("", cached=True)["history"], [])
        stale = self.publish("a", cached=True)
        self.assertEqual(stale["current"], [])
        self.assertEqual(stale["history"][0]["status"], "superseded")
        self.assertEqual(read(self.root / "preview.db")["current"], [])
        self.assertEqual(
            [e["original"] for e in self.publish("ah")["current"]], ["chat-h"]
        )
        from memory_verify import verify

        path = self.root / "kristal.db"
        with closing(sqlite3.connect(path)) as db:
            db.execute("delete from timem_retired")
            db.commit()
        for fn in (verify, read):
            with self.assertRaisesRegex(ValueError, "Retired decisions changed"):
                fn(path)
        with self.assertRaisesRegex(ValueError, "Retired decisions changed"):
            self.publish("ah", cached=True)

    def test_reverse_delivery_and_independent_scope(self):
        self.assertEqual(self.publish("c")["current"], [])
        self.assertEqual(self.publish("bc")["current"], [])
        final = self.publish("abceg")
        self.assertEqual(final["current"], [])
        self.assertEqual(
            [r["status"] for r in final["history"]],
            ["superseded", "superseded", "withdrawn"],
        )
        unfiltered = read(self.root / "kristal.db")
        self.assertEqual(
            [r["original"] for r in unfiltered["current"]], ["chat-e", "chat-g"]
        )

    def test_single_session_schema_preserves_citations_without_claiming_new_scope(self):
        self.publish("a")
        path = self.root / "kristal.db"
        with closing(sqlite3.connect(path)) as db:
            db.executescript("""
                create table legacy as select segment_id,observation_id,memory_id,start_ms,end_ms,
                  event_id,state,status,is_current,previous_id,next_id,role,span,quote from timem_decisions;
                drop view timem_decisions;
                create view timem_decisions as select * from legacy;
                drop table timem_retired;
            """)
        result = read(path)
        self.assertEqual(result["edition"], 1)
        self.assertEqual(result["current"][0]["quote"], CASES["a"][0])
        self.assertEqual(result["current"][0]["locator"]["message_id"], "m-a")
        self.assertEqual(
            read(path, subject="渡轮", scope="秋游")["status"], "unavailable"
        )

    def test_ambiguous_old_value_and_competing_changes_cannot_retire_both(self):
        for visible in ("ahi", "abi"):
            with self.subTest(visible=visible):
                data = self.publish(visible)
                self.assertEqual(data["current"], [])
                self.assertEqual(len(data["unresolved"]), 3)
                self.assertTrue(all(not r["next_id"] for r in data["history"]))

    def test_preview_cannot_resolve_a_conflict_by_omitting_the_journal(self):
        cross = self.publish("ak")
        self.assertEqual(len(cross["unresolved"]), 2)
        preview = read(self.root / "preview.db")
        self.assertEqual(preview["current"], [])
        self.assertEqual([x["original"] for x in preview["unresolved"]], ["chat-a"])
        from memory_verify import verify

        verify(self.root / "preview.db")
        # A disagreement does not permanently retire either side.
        self.assertEqual(len(self.publish("a", cached=True)["current"]), 1)
        self.assertEqual(len(read(self.root / "preview.db")["current"]), 1)

    def test_note_confirmation_and_insufficient_dialogue_correction(self):
        result = self.publish("k")
        self.assertEqual(result["current"][0]["choice"], "内港")
        result = self.publish("aj")
        self.assertEqual(
            [row["status"] for row in result["history"]], ["conflict", "insufficient"]
        )
        self.assertEqual(result["current"], [])

    def test_filtered_native_projection_cannot_restore_or_expose_a_hidden_successor(
        self,
    ):
        from unittest.mock import patch
        import memory_atlas
        from memory_production import open_build
        from timem import Model

        source = self.publish("abc")
        a, b, c = source["history"]
        build = open_build(self.root, local_model=Model("fixture", self.generate))
        self.addCleanup(build.store.close)
        for name, visible in (("first", [a]), ("before", [a, b]), ("last", [c])):
            with (
                self.subTest(name=name),
                patch.object(memory_atlas, "folder", self.root),
            ):
                target = self.root / (name + ".db")
                with redirect_stdout(StringIO()):
                    memory_atlas.native(
                        build, {item["segment_id"]: {} for item in visible}, [], target
                    )
                data = read(target)
                self.assertEqual(data["current"], [])
                self.assertEqual(
                    [item["quote"] for item in data["history"]],
                    [item["quote"] for item in visible],
                )
                allowed = {item["event_id"] for item in visible} | {None}
                for item in data["history"]:
                    self.assertIn(item["next_id"], allowed)
                    self.assertIn(item["previous_id"], allowed)
                with closing(sqlite3.connect(target)) as db:
                    content = " ".join(
                        row[0]
                        for row in db.execute(
                            "select content_template from kristal_memories"
                        )
                    )
                    for item in source["history"]:
                        if item not in visible:
                            self.assertNotIn(item["quote"], content)

    def test_unresolved_branches_remain_side_by_side(self):
        for visible, statuses in (
            ("ad", ["conflict", "conflict"]),
            ("af", ["conflict", "insufficient"]),
        ):
            result = self.publish(visible)
            self.assertEqual(result["current"], [])
            self.assertEqual([e["status"] for e in result["unresolved"]], statuses)
            self.assertTrue(all(e["next_id"] is None for e in result["history"]))
            report = (self.root / "kristal.html").read_text()
            data = json.loads(report.split('id="data">')[1].split("</script>")[0])
            events = [e for r in data["rows"] for e in r.get("events", [])]
            self.assertEqual(len(events), 2)
            self.assertTrue(
                all(not e["current"] and "已定" not in e["label"] for e in events)
            )


if __name__ == "__main__":
    unittest.main()
