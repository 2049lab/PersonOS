"""End-to-end local reading checks. No login service, real archive or model."""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Scripts/session_memory"))
import worker


def msg(num, text, role="user", day=2):
    return dict(
        id=f"m{num}",
        at=datetime(2026, 2, day, 12).astimezone().isoformat(),
        role=role,
        content=[dict(type="text", text=text)],
    )


def item(messages, version=1, key="a"):
    return dict(
        item_id="it" + key,
        version=version,
        external_id="ext" + key,
        kind="conversation",
        subtype="agent.session",
        visibility="app",
        metadata=dict(id=key, channel="agents", source="Codex"),
        payload=dict(messages=messages),
    )


class Model:
    version = "test"

    def generate(self, prompt, raw=None):
        return json.dumps(
            dict(
                id="S",
                title="蓝色方案",
                summary="讨论蓝色候选方案。",
                summary_refs=["U1"],
                claims=[],
                signals=[],
            )
        )


class Cases(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.db = worker.open_db(Path(t.name))
        self.addCleanup(self.db.close)
        self.rows = [
            msg(1, "我打算试一下蓝色方案。"),
            msg(2, "我决定明天上线。", "assistant"),
        ]
        self.model = Model()

    def sync(self, items, names=None):
        return worker.reconcile(
            self.db, items, names or {}, "scope", self.model.version, lambda: True
        )

    def test_pinned_endpoint_and_external_pause(self):
        import sqlite3
        from contextlib import closing
        from hashlib import sha256

        import maas

        root = Path(self.db.execute("pragma database_list").fetchone()[2]).parent
        cfg = root / "config.json"
        url = "https://model.example.test/v1/chat/completions"
        cfg.write_text(json.dumps(dict(chat_url=url, api_key="fictional-test-key")))
        cfg.chmod(0o600)
        binding = dict(endpoint=sha256(url.encode()).hexdigest(), model="fictional")
        self.assertEqual(maas.credentials(cfg, binding)[0], url)
        cfg.write_text(json.dumps(dict(chat_url=url + "changed", api_key="fictional")))
        with self.assertRaises(PermissionError):
            maas.credentials(cfg, binding)
        with closing(sqlite3.connect(root / "PersonOS.sqlite3")) as db:
            db.executescript(
                "create table policy(key text,value text); create table audit(stamp,channel,action,item); insert into policy values('chat','off');"
            )
            self.assertFalse(maas.authorize(root, "model", 1, "a"))
            self.assertEqual(db.execute("select count(*) from audit").fetchone()[0], 0)
            db.execute("delete from policy")
            db.commit()
            self.assertTrue(maas.authorize(root, "model", 1, "a"))
            self.assertEqual(db.execute("select count(*) from audit").fetchone()[0], 1)
            db.executescript("""
                pragma user_version=1;
                pragma application_id=0x504F5352;
                create trigger writer before insert on audit when personos_writer_version()!=1
                begin select raise(abort, 'writer version'); end;
            """)
            self.assertTrue(maas.authorize(root, "model", 1, "a"))
            db.execute("pragma user_version=2")
            self.assertFalse(maas.authorize(root, "model", 1, "a"))
            self.assertEqual(db.execute("select count(*) from audit").fetchone()[0], 2)

    def test_busy_audit_never_sends_or_aborts_the_batch(self):
        import sqlite3
        from unittest.mock import patch

        import maas

        root = Path(self.db.execute("pragma database_list").fetchone()[2]).parent
        db = sqlite3.connect(root / "PersonOS.sqlite3")
        self.addCleanup(db.close)
        db.executescript(
            "create table policy(key text,value text); create table audit(stamp,channel,action,item);"
        )
        db.execute("begin immediate")
        with patch.object(maas, "WRITE_TIMEOUT", 0.01):
            with self.assertRaises(maas.Unavailable):
                maas.admit(root, "model", 1, "a", lambda: True)
            self.assertEqual(db.execute("select count(*) from audit").fetchone()[0], 0)

            attempts = 0

            def during_retry():
                nonlocal attempts
                attempts += 1
                if attempts == 2:
                    db.execute("insert into policy values('chat','off')")
                    db.commit()
                return True

            self.assertFalse(maas.admit(root, "model", 1, "a", during_retry))
            self.assertEqual(db.execute("select count(*) from audit").fetchone()[0], 0)
            db.execute("delete from policy")
            attempts = 0

            def unlocked():
                nonlocal attempts
                attempts += 1
                if attempts == 2:
                    db.commit()
                return True

            self.assertTrue(maas.admit(root, "model", 1, "a", unlocked))
            self.assertEqual(db.execute("select count(*) from audit").fetchone()[0], 1)

    def test_hallucinated_and_assistant_claims_are_dropped(self):
        job = self.sync([item(self.rows)])[0]
        data = json.loads(self.model.generate(""))
        self.model.generate = lambda _: json.dumps(data)
        for ref in ("A2", "U99"):
            data["claims"] = [
                dict(about="本人", basis="自述", text="希望明天上线。", refs=[ref])
            ]
            with self.assertRaises(ValueError):
                worker.finish(self.db, job, self.model, lambda: True)
        data["claims"] = [
            dict(about="本人", basis="自述", text="打算试蓝色方案", refs=["U1"])
        ]
        data["signals"] = [
            dict(
                question="助手怎样描述后续安排？",
                why="助手报告计划",
                refs=["A2"],
                domains=["D09"],
            )
        ]
        worker.finish(self.db, job, self.model, lambda: True)
        saved = worker.lookup(self.db, "a")
        self.assertEqual(saved["citations"]["U1"]["id"], "m1")
        self.assertEqual(saved["claims"][0]["about"], "本人")
        self.assertEqual(saved["signals"][0]["domains"], ["D09"])

    def test_optional_issues_do_not_drop_supported_summary_or_citations(self):
        job = self.sync([item(self.rows)])[0]
        data = json.loads(self.model.generate(""))
        data["claims"] = [
            dict(about="本人", basis="自述", text="用户表示已发布。", refs=["A2"]),
            dict(about="蓝色方案", text="计划试用", refs=["U1"]),
        ]
        data["signals"] = [
            dict(question="引用缺失", why="无依据", refs=["A10"], domains=[])
        ]
        calls = []

        def generate(prompt):
            calls.append(prompt)
            return json.dumps(data)

        answer = worker.review(generate, job.group)
        self.assertEqual(len(calls), 1)
        self.assertEqual(list(answer["citations"]), ["U1"])
        self.assertEqual([c["about"] for c in answer["claims"]], ["蓝色方案"])
        self.assertFalse(answer["signals"])
        self.assertEqual(answer["excluded"], {"claims": 1, "signals": 1})
        data["summary_refs"] = ["A10"]
        with self.assertRaises(ValueError):
            worker.review(generate, job.group)

    def test_l2_reuse_requires_exact_turn_and_citation_match(self):
        import previous
        from story_sources import digest

        obj = item(self.rows)
        thread = digest("PersonOS|exta")
        key = thread[:16]
        turns = [
            (digest(thread + "|" + r["id"]), r["at"], r["content"][0]["text"])
            for r in self.rows
        ]
        old = dict(
            id=key,
            agent="Codex",
            revision=worker.digest(turns),
            summary_refs=["U1"],
            claims=[],
            signals=[],
            title="蓝色方案",
            summary="想尝试",
            citations={"U1": dict(ptr=turns[0][0], at=turns[0][1])},
            review_expansion={"method": "review"},
        )
        history = {key: old}
        self.assertTrue(previous.rebind(obj, history)["reused"])
        self.assertFalse(
            previous.rebind(item(self.rows + [msg(3, "补充一条。")]), history)
        )
        self.assertFalse(
            previous.rebind(
                obj, {key: dict(old, citations={"U1": dict(ptr="bad", at=turns[0][1])})}
            )
        )
        jobs = worker.reconcile(
            self.db, [obj], {}, "gen", "test", lambda: True, history=history
        )
        self.assertFalse(jobs)
        self.assertEqual(worker.stats(self.db)["reused"], 1)
        self.assertEqual(
            worker.lookup(self.db, "a")["review_expansion"], old["review_expansion"]
        )
        self.assertFalse(self.sync([obj]))
        self.sync([item(self.rows + [msg(3, "晚到的新消息。", day=1)], version=2)])
        self.assertEqual(worker.stats(self.db)["reused"], 0)

    def test_timem_finds_original_even_if_summary_omits_it(self):
        jobs = self.sync([item([msg(1, "蓝色配方的代号是Cedarleaf。")])])
        worker.finish(self.db, jobs[0], self.model, lambda: True)
        matches = worker.retrieval.search([worker.lookup(self.db, "a")], "Cedarleaf")
        self.assertEqual(matches[0]["match"]["kind"], "引文")
        self.assertEqual(matches[0]["match"]["refs"], ["U1"])

    def test_evidence_keeps_the_tail_of_the_actual_referenced_span(self):
        obj = item([msg(1, "测试蓝色方案。" * 150 + "Cedarleaf")])
        (job,) = self.sync([obj])
        worker.finish(self.db, job, self.model, lambda: True)
        result = worker.lookup(self.db, "a")
        self.assertTrue(result["evidence"]["U1"].endswith("Cedarleaf"))
        self.assertEqual(
            result["citations"]["U1"]["length"], len(result["evidence"]["U1"])
        )

    def test_behavior_observation_requires_distinct_user_messages(self):
        obj = item([msg(1, "测试蓝色方案。" * 800)])
        (job,) = self.sync([obj])
        data = json.loads(self.model.generate(""))
        data["claims"] = [
            dict(about="本人", basis="行为观察", text="两次选择蓝色", refs=["U1", "U2"])
        ]
        self.model.generate = lambda _: json.dumps(data)
        worker.finish(self.db, job, self.model, lambda: True)
        self.assertFalse(worker.lookup(self.db, "a")["claims"])

    def test_waiting_merge_does_not_trigger_work_during_backoff(self):
        obj = item([msg(i, "这是蓝色方案。" * 620) for i in range(8)])
        self.sync([obj])
        with self.db:
            self.db.execute("update parts set retry=null where position>=0")
        self.assertFalse(worker.due(self.db))
        self.assertFalse(self.sync([obj]))

    def test_oldest_and_newest_sessions_both_make_progress(self):
        objects = [
            item([msg(1, "检查这个选择。", day=1 + i // 10)], key=str(i))
            for i in range(220)
        ]
        jobs = self.sync(objects)
        times = [job.order[2] for job in jobs]
        self.assertIn(max(times), times[:10])
        self.assertIn(min(times), times[:10])
        inv = worker.Inventory(
            "grants",
            {},
            set(),
            {x["item_id"]: (1, "app", 1, x["external_id"]) for x in objects},
        )
        _, required = worker.plan(self.db, inv, "test", False)
        self.assertIn("ext0", required)
        self.assertIn("ext219", required)

    def test_merge_tree_reuses_prior_root_when_session_grows(self):
        data = [msg(i, "合成数据段。" * 700) for i in range(26)]
        obj = item(data)
        jobs = self.sync([obj])
        leaves = len(jobs)
        self.assertGreater(leaves, 4)
        for _ in range(6):
            for job in jobs:
                worker.finish(self.db, job, self.model, lambda: True)
            jobs = self.sync([obj])
            if not jobs:
                break
        self.assertEqual(worker.stats(self.db)["complete"], 1)
        self.assertEqual(worker.lookup(self.db, "a")["parts"], leaves)
        self.assertEqual(
            self.db.execute("select count(*) from parts where position=-1").fetchone()[
                0
            ],
            1,
        )
        self.assertFalse(worker.due(self.db))
        self.sync([item(data[:6], version=2)])
        self.assertEqual(self.db.execute("pragma foreign_key_check").fetchall(), [])
        self.sync([])
        self.assertEqual(
            self.db.execute("select count(*) from dependencies").fetchone()[0], 0
        )

    def test_racing_append_preserves_existing_valid_parts(self):
        from unittest.mock import patch

        rows = [msg(i, "合成数据段。" * 700) for i in range(9)]
        obj = item(rows)
        job = self.sync([obj])[0]
        worker.finish(self.db, job, self.model, lambda: True)
        st1 = worker.Inventory("grants", {}, set(), {"ita": (1, "app", 1, "exta")})
        st2 = worker.Inventory("grants", {}, set(), {"ita": (2, "app", 2, "exta")})
        with (
            patch.object(worker, "state", side_effect=[st1, st2]),
            patch.object(worker, "snapshot", return_value=[obj]),
            patch.object(worker.features, "refresh"),
            patch.object(worker.maas, "version", return_value="test"),
        ):
            worker.tick(self.db, 0)
        self.assertFalse(list(worker.selected(self.db, st2, "test", False)))
        jobs = self.sync([item(rows + [msg(100, "新内容", day=3)], version=2)])
        self.assertNotIn(job.digest, [j.digest for j in jobs])
        self.assertEqual(worker.stats(self.db)["ready"], 1)

    def test_multi_part_needs_one_final_reading(self):
        obj = item([msg(i, "这是蓝色方案。" * 620) for i in range(8)])
        jobs = self.sync([obj])
        self.assertGreater(len(jobs), 1)
        for job in jobs:
            worker.finish(self.db, job, self.model, lambda: True)
        self.assertEqual(worker.stats(self.db)["l2_sessions"], 0)
        (merge,) = self.sync([obj])
        worker.finish(self.db, merge, self.model, lambda: True)
        self.assertFalse(self.sync([obj]))
        self.assertEqual(worker.stats(self.db)["l2_sessions"], 1)
        self.assertEqual(worker.lookup(self.db, "a")["summary"], "讨论蓝色候选方案。")

    def test_source_versions_are_isolated(self):
        a = worker.Inventory(
            "grants",
            {"a": ["node"]},
            set(),
            {"ita": (1, "app", 1, "a"), "itb": (1, "app", 1, "b")},
        )
        b = worker.Inventory(
            "grants",
            {"a": ["node"]},
            set(),
            {"ita": (1, "app", 1, "a"), "itb": (2, "app", 2, "b")},
        )
        self.assertTrue(a.valid("ita", b))
        self.assertFalse(a.valid("itb", b))
        self.assertNotEqual(a.stamp, b.stamp)
        b.access = "revoked"
        self.assertFalse(a.valid("ita", b))

    def test_unrelated_changes_do_not_reopen_completed_inputs(self):
        jobs = self.sync([item(self.rows), item(self.rows, key="b")])
        worker.finish(self.db, jobs[0], self.model, lambda: True)
        inventory = worker.Inventory(
            "grants", {}, set(), {"ita": (1, "app", 1, "a"), "itb": (2, "app", 2, "b")}
        )
        retained, required = worker.plan(self.db, inventory, self.model.version, False)
        self.assertEqual(retained, {"a"})
        self.assertEqual(required, ["b"])
        worker.reconcile(
            self.db,
            [item(self.rows, 2, "b")],
            {},
            "new",
            self.model.version,
            lambda: True,
            retained,
        )
        self.assertEqual(worker.stats(self.db)["complete"], 1)

    def test_order_replay_and_attribution(self):
        row = item(self.rows + [msg(3, "为什么用蓝色？", day=1), self.rows[0]])
        one = self.sync([row], {"a": ["x", "y"]})
        self.assertEqual(len(one), 1)
        self.assertEqual(len(worker.days(self.db)), 2)
        self.assertEqual(sum(d["users"] for d in worker.days(self.db)), 2)
        saved = worker.lookup(self.db, "a")
        self.assertEqual(saved["devices"], ["x", "y"])
        self.assertEqual(saved["claims"][0]["refs"][0]["id"], "m1")
        self.assertEqual(saved["signals"][0]["refs"][0]["id"], "m3")
        self.assertNotIn("上线", json.dumps(saved["claims"], ensure_ascii=False))
        self.assertTrue(worker.finish(self.db, one[0], self.model, lambda: True))
        self.assertFalse(
            self.sync(
                [item(list(reversed(row["payload"]["messages"])), 2)], {"a": ["y"]}
            )
        )
        self.assertEqual(worker.lookup(self.db, "a")["devices"], ["y"])
        self.assertEqual(worker.stats(self.db)["complete"], 1)

    def test_late_edit_deletion_and_stale_model(self):
        job = self.sync([item(self.rows)])[0]
        self.assertFalse(worker.finish(self.db, job, self.model, lambda: False))
        self.sync([item([msg(1, "调整到周四", day=1)], 2)])
        self.assertFalse(worker.finish(self.db, job, self.model, lambda: True))
        self.assertEqual([d["day"] for d in worker.days(self.db)], ["2026-02-01"])
        self.assertEqual(worker.stats(self.db)["complete"], 0)
        self.sync([])
        self.assertEqual(worker.stats(self.db)["sessions"], 0)
        self.assertEqual(worker.days(self.db), [])
        self.assertEqual(self.db.execute("select count(*) from parts").fetchone()[0], 0)

    def test_conflicts_wrappers_and_masking(self):
        x = item(
            [
                msg(1, "原始消息"),
                msg(1, "冲突副本"),
                msg(2, "<environment_context>test"),
                msg(3, "password: private-example"),
                dict(msg(4, "已撤下"), withheld=True),
            ]
        )
        self.sync([x])
        self.assertEqual(worker.stats(self.db)["empty"], 1)
        self.assertEqual(worker.days(self.db)[0]["eligible"], 0)
        self.assertNotIn("private-example", str(worker.lookup(self.db, "a")))

    def test_bad_citation_and_failed_retry(self):
        job = self.sync([item(self.rows)])[0]
        self.model.generate = lambda *a: (
            '{"id":"S","summary":"错误引用","summary_refs":["A999"],"claims":[],"signals":[]}'
        )
        with self.assertRaises(ValueError):
            worker.finish(self.db, job, self.model, lambda: True)
        self.assertEqual(worker.stats(self.db)["complete"], 0)
        self.assertTrue(worker.finish(self.db, job, Model(), lambda: True))
        self.assertFalse(self.sync([item(self.rows)]))

    def test_branch_and_revision_race(self):
        self.sync([item(self.rows), item(self.rows, key="b")])
        self.assertEqual(worker.stats(self.db)["sessions"], 2)
        with self.assertRaises(worker.Changed):
            worker.reconcile(self.db, [], {}, "x", self.model.version, lambda: False)
        self.assertEqual(worker.stats(self.db)["sessions"], 2)

    def test_read_while_unrelated_session_is_syncing(self):
        self.sync([item(self.rows), item(self.rows, key="b")], {"a": ["device"]})
        initial = worker.Inventory(
            "grants",
            {"a": ["device"]},
            set(),
            {"ita": (1, "app", 1, "exta"), "itb": (2, "app", 2, "extb")},
        )
        self.assertEqual(list(worker.selected(self.db, initial, "test", False)), ["a"])
        self.assertEqual(
            list(worker.selected(self.db, initial, "test", False, "b")), []
        )
        self.assertFalse(list(worker.selected(self.db, initial, "new model", False)))
        initial.devices.clear()
        self.assertFalse(list(worker.selected(self.db, initial, "test", False)))

    def test_feature_scope_idempotency_and_revocation(self):
        a = item(self.rows + [msg(3, "我想改用深蓝色。", day=1), self.rows[0]])
        self.sync([a])
        initial = worker.Inventory("grants", {}, set(), {"ita": (1, "app", 1, "exta")})

        def release(ids):
            self.assertEqual(ids, ["exta"])
            return [a]

        worker.features.refresh(self.db, initial, release, lambda: initial)
        self.assertEqual(worker.features.read(self.db, None)["Codex"]["inputs"], 2)
        self.assertEqual(
            sum(worker.features.read(self.db, "Codex")["days"].values()), 2
        )
        self.assertFalse(worker.features.pending(self.db, "grants"))
        worker.features.refresh(
            self.db, initial, lambda _: self.fail("reread"), lambda: initial
        )
        revoked = worker.Inventory("different", {}, set(), {})
        self.sync([item(self.rows, version=2)])
        self.assertFalse(worker.features.read(self.db, None))
        initial.versions["ita"] = (2, "app", 2, "exta")
        worker.features.refresh(
            self.db, initial, lambda _: [item(self.rows, version=2)], lambda: revoked
        )
        self.assertFalse(worker.features.read(self.db, None))
        self.sync([])
        self.assertFalse(worker.features.pending(self.db, "grants"))

    def test_one_malformed_reply_isolated_and_model_mismatch_stops(self):
        from unittest.mock import patch

        import httpx
        import maas

        with (
            patch.object(maas, "private", return_value={"model": "test"}),
            patch.object(
                maas,
                "credentials",
                return_value=("https://model.example.test", "unused"),
            ),
            patch.object(maas, "admit", return_value=True),
            maas.Batch(Path(".")) as batch,
        ):
            for response in (
                httpx.Response(200, json={"model": "test", "choices": []}),
                httpx.Response(200, text="truncated"),
            ):
                batch.ready = 0
                with (
                    patch.object(batch.client, "post", return_value=response),
                    self.assertRaises(ValueError),
                ):
                    batch.generate("a", 1, "test", lambda: True)
                self.assertFalse(batch.stopped.is_set())
            batch.ready = 0
            with (
                patch.object(
                    batch.client,
                    "post",
                    return_value=httpx.Response(200, json={"model": "unknown"}),
                ),
                self.assertRaises(maas.Unavailable),
            ):
                batch.generate("a", 1, "test", lambda: True)
            self.assertTrue(batch.stopped.is_set())

    def test_retry_keeps_evidence_and_does_not_repeat_an_invalid_prompt(self):
        jobs = self.sync([item(self.rows)])
        self.assertEqual(worker.instructions(jobs[0], "source"), "source")
        with self.db:
            self.db.execute("update parts set attempts=2,retry=0")
        again = self.sync([item(self.rows)])
        self.assertEqual(again[0].digest, jobs[0].digest)
        self.assertEqual(again[0].group, jobs[0].group)
        prompt = worker.instructions(again[0], "source")
        self.assertTrue(prompt.endswith("source"))
        self.assertIn("refs", prompt)
        self.assertEqual(worker.instructions(again[0], "a" * 24000), "a" * 24000)

    def test_isolated_network_error_does_not_abort_other_sessions(self):
        import threading
        from contextlib import nullcontext
        from types import SimpleNamespace
        from unittest.mock import patch

        keys = ["a", "b"]
        jobs = self.sync([item(self.rows, key=k) for k in keys])
        initial = worker.Inventory(
            "grants", {}, set(), {"it" + k: (1, "app", 1, "ext" + k) for k in keys}
        )

        def send(key, *_):
            if key == "a":
                raise worker.maas.Transient("ReadError")
            return Model().generate("")

        batch = SimpleNamespace(stopped=threading.Event(), generate=send)
        with (
            patch.object(worker, "state", return_value=initial),
            patch.object(worker.maas, "Batch", return_value=nullcontext(batch)),
        ):
            self.assertTrue(worker.run_batch(self.db, jobs, initial, 2))
            self.assertEqual(worker.stats(self.db)["complete"], 1)
            self.assertFalse(batch.stopped.is_set())
            self.assertEqual(worker.lookup(self.db, "a")["mode"], "extract")
            self.assertEqual(worker.lookup(self.db, "b")["mode"], "maas")

    def test_stats_and_reading_can_run_together_without_sharing_connections(self):
        import threading
        from unittest.mock import patch

        initial = worker.Inventory("grants", {}, set(), {"ita": (1, "app", 1, "exta")})
        barrier = threading.Barrier(2, timeout=3)
        root = Path(self.db.execute("pragma database_list").fetchone()[2]).parent

        def refresh(connection, *_):
            self.assertIsNot(self.db, connection)
            self.assertEqual(
                connection.execute("select count(*) from sessions").fetchone()[0], 1
            )
            barrier.wait()

        def process(connection, jobs, *_):
            self.assertIs(connection, self.db)
            self.assertEqual(len(jobs), 1)
            barrier.wait()
            return True

        with (
            patch.object(worker, "FOLDER", root),
            patch.object(worker, "state", return_value=initial),
            patch.object(worker, "snapshot", return_value=[item(self.rows)]),
            patch.object(worker.maas, "version", return_value="test"),
            patch.object(worker.maas, "available", return_value=True),
            patch.object(worker.features, "refresh", side_effect=refresh),
            patch.object(worker, "run_batch", side_effect=process),
        ):
            self.assertTrue(worker.tick(self.db, 5))

    def test_bounded_worker_and_provider_errors(self):
        import threading
        from contextlib import nullcontext
        from types import SimpleNamespace
        from unittest.mock import patch

        initial = worker.Inventory("grants", {}, set(), {"ita": (1, "app", 1, "exta")})
        jobs = self.sync([item(self.rows)])

        def throttled(*a):
            raise worker.maas.Unavailable(429)

        batch = SimpleNamespace(stopped=threading.Event(), generate=throttled)
        with (
            patch.object(worker, "state", return_value=initial),
            patch.object(worker.maas, "Batch", return_value=nullcontext(batch)),
        ):
            self.assertFalse(worker.run_batch(self.db, jobs, initial, 2))
            self.assertEqual(
                self.db.execute("select issue from service").fetchone()[0], "429"
            )
            batch.generate = lambda *a: "{}"
            for attempt in range(4):
                with self.db:
                    self.db.execute("update parts set retry=0")
                self.assertFalse(worker.run_batch(self.db, jobs, initial, 2))
                self.assertEqual(worker.stats(self.db)["retry"], int(attempt < 3))
            self.assertEqual(worker.stats(self.db)["blocked"], 1)
            self.assertFalse(self.sync([item(self.rows)]))
            jobs = self.sync([item([msg(1, "新的计划。")], version=2)])
            batch.generate = lambda *a: Model().generate("")
            self.assertTrue(worker.run_batch(self.db, jobs, initial, 2))
            self.assertEqual(worker.stats(self.db)["complete"], 1)
            self.assertEqual(worker.stats(self.db)["blocked"], 0)
            self.assertFalse(self.db.execute("select issue from service").fetchone())

    def test_append_keeps_prior_chunks(self):
        rows = [msg(i, "这是蓝色方案。" * 700) for i in range(8)]
        jobs = self.sync([item(rows)])
        self.assertGreater(len(jobs), 1)
        worker.finish(self.db, jobs[0], self.model, lambda: True)
        again = self.sync([item(rows + [msg(20, "增加一句话。", day=5)], 2)])
        self.assertNotIn(jobs[0].digest, [j.digest for j in again])
        self.assertTrue(again)


if __name__ == "__main__":
    unittest.main()
