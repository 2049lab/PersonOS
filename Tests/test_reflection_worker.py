"""Test the offline worker boundary with fictional data and no model installation."""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from collections import Counter
from contextlib import contextmanager
from datetime import UTC, datetime
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import stories
import story_index
import story_reflection


def note(month, text="我决定重做 Aurora 的导览图，方便家人找到候鸟。", *, day=1, prefix=""):
    at = datetime(2025, month, day, tzinfo=UTC).isoformat()
    key = f"note-{month}-{day}"
    return {
        "external": key,
        "at": at,
        "text": prefix + text,
        "turns": [],
        "sub": "note",
        "origin": {
            "subtype": "note",
            "library": "PersonOS",
            "title": key,
            "original": key + "-local",
            "item": key,
            "version": 1,
        },
        "owner_turns": [{"id": key, "at": at, "start": len(prefix), "text": text}],
    }


def month_rows(month, project="Aurora"):
    return [
        note(month, f"为了让家人找到候鸟，我决定为 {project} 标注第{day}段沿湖路线。", day=day)
        for day in range(1, 4)
    ]


class ReflectionWorker(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        self.engine = self.base / "TiMem" / "engine"
        self.engine.mkdir(parents=True)
        self.index = self.engine / "index.sqlite3"
        self.cache = self.engine / story_reflection.CACHE
        self.reader = self.enterContext(patch("stories.signature", return_value="initial"))
        self.enterContext(patch("story_index.records", return_value=[]))
        # Keep real pursuit grouping and cache replay, with small windows for these fixtures.
        self.enterContext(patch("timem_pursuits.WINDOW", 3))
        self.enterContext(patch("local_reflection.version", side_effect=lambda _: self.version))
        self.enterContext(patch("local_reflection.open_model", side_effect=self.open_model))
        self.version = "local-a"
        self.opened = self.readings = 0
        self.interrupt = None

    @contextmanager
    def open_model(self, support):
        self.assertEqual(support, self.base)
        self.opened += 1
        yield SimpleNamespace(version=self.version, generate=self.generate)

    def generate(self, prompt, image):
        """Supply model output only. TiMem still builds and checks the actual prompts."""
        self.assertIsNone(image)
        data = json.loads(prompt.rsplit("\n", 1)[-1])
        if "候选" in data:
            return json.dumps({"items": [{"relation": "修正", "change": "继续验证通行条件"}]})
        self.readings += 1
        if self.interrupt:
            self.interrupt()
        return json.dumps({"items": [{
            "parent": 0,
            "question": "如何让家人一起观察候鸟？",
            "relation": "提出",
            "what": "沿湖观鸟路线" + ("晨雾" if "晨雾" in prompt else ""),
            "why": "为了让家人找到候鸟",
            "refs": [row[0] for row in data["新材料"][-2:]],
        }]})

    def publish(self, rows):
        story_index.publish(self.index, self.reader.return_value, rows, None, {}, Counter())

    def call(self, action="reflect", **kw):
        return stories.dispatch(self.base, self.base, self.base, None, {"action": action, **kw})

    def sync(self, rows):
        def project(_folder, inputs, _counts, _stamp):
            self.publish(inputs)

        with (
            patch("stories.project", side_effect=project),
            patch("stories.scan"),
            patch("stories.visible", return_value=[]),
            patch("stories.evidence", return_value=[]),
            patch("owner_terms.annotate"),
            patch("stories.inputs", return_value=rows),
        ):
            self.assertEqual(self.call("sync")["status"], "ready")

    def test_pursuit_crosses_month_boundaries_and_filters_hidden_predecessors(self):
        # Two batches of three passages over three calendar months.
        self.publish([row for month in range(1, 4) for row in month_rows(month)[:2]])
        with patch("story_reflection.BATCH", 1):
            partial = self.call()
            self.assertEqual(partial["status"], "partial")
            self.assertEqual(partial["stats"], {"completed": 1, "total": 2})
            self.assertEqual(self.call()["status"], "ready")
        first, second = self.call("evolution")["reflections"]
        self.assertEqual([e["source"] for e in first["events"]], ["note-1-2", "note-2-1"])
        self.assertEqual(first["why"], "为了让家人找到候鸟")
        self.assertEqual(second["track"], first["track"])
        self.assertEqual(second["predecessor"], first["id"])
        self.assertEqual(second["relation"], "修正")
        self.assertLess(second["basisStart"], second["start"])
        filtered, = self.call("evolution", query="通行条件")["reflections"]
        self.assertEqual(filtered["predecessor"], "")
        self.assertNotIn(first["id"], str(filtered))
        self.assertNotIn("reflections", self.call("evolution", start=second["start"]))
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(self.opened, 2)

    def test_monthly_cache_is_not_reused_with_the_same_model(self):
        self.publish(month_rows(1))
        self.assertEqual(self.call()["status"], "ready")
        saved = json.loads(self.cache.read_bytes())
        saved["reader"] = "reflection"
        self.cache.write_text(json.dumps(saved))
        self.assertNotIn("reflections", self.call("evolution"))
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(self.opened, 2)

    def test_missing_pursuit_reader_never_falls_back_to_monthly_inference(self):
        self.publish(month_rows(1))
        self.assertEqual(self.call()["status"], "ready")
        with patch.dict(sys.modules, {"timem_pursuits": None}):
            self.assertNotIn("reflections", self.call("evolution"))
            self.assertEqual(self.call()["status"], "unavailable")
            self.assertFalse(self.cache.exists())
            self.assertEqual(self.opened, 1)

    def test_missing_model_and_wrong_snapshot_never_generate(self):
        self.publish(month_rows(1))
        self.assertEqual(self.call(id="other")["status"], "changed")
        self.version = None
        self.assertEqual(self.call()["status"], "unavailable")
        self.assertNotIn("reflections", self.call("evolution"))
        self.assertEqual(self.opened, 0)

    def test_all_basis_dates_and_page_mapping(self):
        self.publish(
            [
                note(1),
                note(1, "我决定更新 Aurora 的导览图以便家人出行。", day=2),
                note(1, "我准备在 Aurora 增加无障碍路线，方便家人同行。", day=3, prefix="🌸" * 8100),
            ]
        )
        self.assertEqual(self.call()["status"], "ready")
        (item,) = self.call("evolution", query="无障碍")["reflections"]
        first, last = item["basisStart"], item["basisEnd"]
        self.assertLess(first, item["start"])
        citation = item["events"][-1]
        self.assertEqual(citation["offset"], 1)
        self.assertEqual(citation["original"], "note-1-3-local")
        page = self.call("detail", mode=2, id=citation["source"], offset=citation["offset"])
        self.assertIn(citation["quote"], page["steps"][0]["body"])
        self.assertIn("reflections", self.call("evolution", start=first, end=last + 1))
        for kw in ({"start": first + 1}, {"end": last}, {"offset": 30}, {"query": "missing"}, {"mode": 3}):
            self.assertNotIn("reflections", self.call("evolution", **kw))

    def test_source_withdrawal_removes_cross_period_inferences_and_keeps_newer_months(self):
        self.publish(month_rows(1) + month_rows(2, "晨雾") + month_rows(3))
        self.assertEqual(self.call()["status"], "ready")
        self.assertTrue(self.call("evolution", query="晨雾")["reflections"])
        self.reader.return_value = "withdrawn"
        self.assertEqual(self.call("evolution")["status"], "changed")
        self.sync(month_rows(1) + month_rows(3))
        self.assertNotIn("reflections", self.call("evolution", query="晨雾"))
        self.assertNotIn("晨雾", self.cache.read_text())
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(self.readings, 3)
        self.assertEqual(len(self.call("evolution")["reflections"]), 2)
        self.reader.return_value = "empty"
        self.sync([])
        self.assertFalse(self.cache.exists())
        self.assertNotIn("reflections", self.call("evolution"))
        self.assertEqual(self.call()["stats"], {"completed": 0, "total": 0})

    def test_parallel_reader_and_sync_do_not_block_on_generation(self):
        self.publish(month_rows(1))

        def concurrent():
            self.assertEqual(self.call()["status"], "busy")
            self.assertEqual(self.call("evolution")["status"], "ready")
            self.reader.return_value = "new"
            self.sync(month_rows(2))

        self.interrupt = concurrent
        self.assertEqual(self.call()["status"], "changed")
        self.assertNotIn("reflections", self.call("evolution"))

    def test_failed_model_keeps_completed_batches_and_redacts_errors(self):
        self.publish(month_rows(1) + month_rows(2))

        def fail():
            if self.readings == 2:
                raise ValueError("private message")

        self.interrupt = fail
        result = self.call()
        self.assertEqual(result["status"], "failed")
        self.assertNotIn("private", repr(result))
        self.assertEqual(len(self.call("evolution")["reflections"]), 1)
        self.assertEqual(result["stats"], {"completed": 1, "total": 2})
        self.interrupt = None
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(self.readings, 3)

    def test_sync_retries_cleanup_after_index_published_before_exit(self):
        self.publish(month_rows(1, "晨雾"))
        self.assertEqual(self.call()["status"], "ready")
        self.reader.return_value = "new"
        self.publish(month_rows(1, "Alpine"))
        self.assertNotIn("reflections", self.call("evolution"))
        self.assertTrue(self.cache.exists())
        self.assertEqual(self.call("sync")["status"], "ready")
        self.assertFalse(self.cache.exists())
        self.assertEqual(self.opened, 1)

    def test_changed_model_cannot_publish_in_flight_inference(self):
        self.publish(month_rows(1))

        def updated():
            self.version = "local-b"

        self.interrupt = updated
        self.assertEqual(self.call()["status"], "changed")
        self.assertFalse(self.cache.exists())
        self.assertNotIn("reflections", self.call("evolution"))
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(self.readings, 2)

    def test_new_snapshot_resumes_from_last_completed_batch(self):
        self.publish(month_rows(1) + month_rows(2))

        def update():
            if self.readings == 2:
                self.reader.return_value = "updated"
                self.sync(month_rows(1) + month_rows(2, "Alpine"))

        self.interrupt = update
        self.assertEqual(self.call()["status"], "changed")
        self.assertEqual(len(self.call("evolution")["reflections"]), 1)
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(self.readings, 3)

    def test_invalid_cached_reference_cannot_open_arbitrary_page(self):
        self.publish(month_rows(1))
        self.assertEqual(self.call()["status"], "ready")
        saved = json.loads(self.cache.read_bytes())
        claim = next(iter(saved["cache"].values()))[0]
        claim["refs"] = [1, 9000]
        self.cache.write_text(json.dumps(saved))
        self.assertNotIn("reflections", self.call("evolution"))
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(self.readings, 2)

    def test_corrupt_cache_and_interrupted_write(self):
        self.publish(month_rows(1))
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(self.cache.stat().st_mode & 0o777, 0o600)
        self.cache.write_text("{incomplete")
        self.assertNotIn("reflections", self.call("evolution"))
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(self.readings, 2)
        backup = self.engine / "other.json"
        self.cache.rename(backup)
        self.cache.symlink_to(backup)
        self.assertNotIn("reflections", self.call("evolution"))
        self.assertEqual(self.call()["status"], "ready")
        self.assertFalse(self.cache.is_symlink())
        self.assertTrue(backup.is_file())
        self.cache.unlink()
        part = self.cache.with_suffix(".part")
        part.write_text("private")
        self.reader.return_value = "new"
        self.sync([])
        self.assertFalse(part.exists())


if __name__ == "__main__":
    unittest.main()
