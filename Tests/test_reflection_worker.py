"""Test the offline worker boundary with fictional data and no model installation."""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from collections import Counter
from contextlib import contextmanager
from datetime import UTC, datetime
from itertools import pairwise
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
    return [note(month), note(month, f"我准备在 {project} 增加无障碍路线，方便家人同行。", day=3)]


class AdjacentPassages:
    """A reader contract fixture that intentionally crosses calendar boundaries."""

    @staticmethod
    def work_count(packets):
        return max(0, sum(map(len, packets)) - 1)

    @staticmethod
    def evolve(packets, model, cache, *, limit, current):
        events = (event for packet in packets for event in packet)
        retained, cards = {}, []
        for step, (a, b) in enumerate(pairwise(events), 1):
            key = stories.digest(a["id"] + b["id"])
            if key not in cache:
                if not limit:
                    break
                if not current():
                    raise InterruptedError
                prompt = {"本期": [[1, a["quote"]], [2, b["quote"]]]}
                reply = model.generate(json.dumps(prompt), None)
                retained[key] = json.loads(reply)["items"][0]["title"]
                limit -= 1
            else:
                retained[key] = cache[key]
            cards.append(
                {
                    "id": key,
                    "track": "fixture-track-id",
                    "question": f"沿湖观察第{step}步路线如何选？",
                    "relation": "延续" if cards else "起点",
                    "predecessor": cards[-1]["id"] if cards else "unavailable",
                    "title": retained[key],
                    "what": "标注路线",
                    "why": "",
                    "change": "",
                    "uncertainty": "",
                    "start": a["at"],
                    "end": b["at"],
                    "basisStart": a["at"],
                    "basisEnd": b["at"],
                    "events": [a, b],
                }
            )
        return cards, retained, len(cards)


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
        self.enterContext(patch("local_reflection.READER", "reflection", create=True))
        self.enterContext(patch("local_reflection.version", side_effect=lambda _: self.version))
        self.enterContext(patch("local_reflection.open_model", side_effect=self.open_model))
        self.version = "local-a"
        self.opened = self.months = self.bridges = self.reviews = 0
        self.interrupt = None
        self.link = False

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
            self.reviews += 1
            return json.dumps({"items": data["候选"]})
        if "早期" in data:
            self.bridges += 1
            if not self.link:
                return '{"items":[]}'
            refs = [data["早期"][0][0], data["本期"][-1][0]]
        else:
            self.months += 1
            if self.interrupt:
                self.interrupt()
            refs = [event[0] for event in data["本期"][-2:]]
        return json.dumps(
            {
                "items": [
                    {
                        "title": "晨雾" if "晨雾" in prompt else "候鸟",
                        "what": "整理路线图",
                        "why": "方便家人",
                        "change": "后来关注无障碍通行" if "早期" in data else "",
                        "uncertainty": "地点仍待定",
                        "refs": refs,
                    }
                ]
            }
        )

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

    def use_pursuits(self):
        self.enterContext(patch("local_reflection.READER", "pursuits"))
        self.enterContext(patch.dict(sys.modules, {"timem_pursuits": AdjacentPassages}))

    def test_real_pursuit_reader_follows_one_question_across_months(self):
        self.enterContext(patch("local_reflection.READER", "pursuits"))
        readings, links = [], []

        def answer(prompt, image):
            self.assertIsNone(image)
            payload = json.loads(prompt.rsplit("\n", 1)[-1])
            if "候选" in payload:
                links.append(payload)
                return json.dumps(
                    {"items": [{"i": 1, "parent": 1, "relation": "修正", "change": "继续验证通行条件"}]}
                )
            readings.append(payload)
            evidence = payload["新材料"]
            first = len(readings) == 1
            return json.dumps(
                {
                    "items": [
                        {
                            "parent": 0,
                            "question": "如何让家人一起观察候鸟？" if first else "路线是否便于通行？",
                            "relation": "提出" if first else "尝试",
                            "what": "你准备为家人标注沿湖观鸟路线。",
                            "why": "为了让家人找到候鸟",
                            "change": "",
                            "refs": [evidence[0][0], evidence[-1][0]],
                        }
                    ]
                }
            )

        self.enterContext(patch.object(self, "generate", side_effect=answer))
        self.publish(
            [
                note(
                    m,
                    f"为了让家人找到候鸟，我计划为 Aurora 补上{m}月路线第{day}段。"
                    if m < 3
                    else f"为了让家人找到候鸟，我决定把 Aurora 第{day}段改为无台阶路线。",
                    day=day,
                )
                for m in range(1, 4)
                for day in range(1, 9)
            ]
        )
        result = self.call()
        self.assertEqual(result["status"], "ready")
        self.assertEqual(result["stats"], {"completed": len(readings), "total": len(readings)})
        self.assertGreaterEqual(len(readings), 2)
        self.assertTrue(all(batch["旧线索"] == [] for batch in readings))
        self.assertGreater(len({line[1][:7] for line in readings[0]["新材料"]}), 1)
        self.assertEqual(len(links), len(readings) - 1)
        for batch, link in zip(readings[1:], links, strict=True):
            self.assertTrue(link["旧线索"][0]["evidence"])
            candidate = link["候选"][0]
            self.assertEqual(candidate["i"], 1)
            self.assertEqual(candidate["parent"], 0)
            self.assertEqual(candidate["relation"], "尝试")
            self.assertEqual(candidate["refs"], [row[0] for row in link["新材料"]])
            self.assertEqual(link["新材料"], [batch["新材料"][0], batch["新材料"][-1]])
        first, second, *_ = self.call("evolution")["reflections"]
        self.assertEqual(first["why"], "为了让家人找到候鸟")
        self.assertEqual(second["track"], first["track"])
        self.assertEqual(second["predecessor"], first["id"])
        self.assertEqual(second["question"], first["question"])
        self.assertEqual(second["relation"], "修正")
        self.assertEqual(second["change"], "继续验证通行条件")
        self.assertLess(second["basisStart"], second["start"])
        filtered = self.call("evolution", query="通行条件")["reflections"]
        self.assertEqual(filtered[0]["predecessor"], "")
        self.assertNotIn("reflections", self.call("evolution", start=second["start"]))
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(self.opened, 1)

    def test_reader_progress_counts_steps_across_month_boundaries(self):
        self.use_pursuits()
        self.publish(month_rows(1) + month_rows(2) + month_rows(3))
        partial = self.call()
        self.assertEqual(partial["status"], "partial")
        self.assertEqual(partial["stats"], {"completed": 4, "total": 5})
        self.assertEqual(self.cache.stat().st_mode & 0o777, 0o600)
        self.assertEqual(len(self.call("evolution")["reflections"]), 4)
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(self.call()["stats"], {"completed": 5, "total": 5})
        self.assertEqual(self.opened, 2)
        stages = self.call("evolution", query="沿湖观察")["reflections"]
        self.assertEqual(len(stages), 5)
        self.assertEqual([e["source"] for e in stages[1]["events"]], ["note-1-3", "note-2-1"])
        self.assertEqual(stages[1]["track"], "fixture-track-id")
        self.assertNotIn("reflections", self.call("evolution", query="fixture-track-id"))
        self.assertEqual(stages[1]["question"], "沿湖观察第2步路线如何选？")
        self.assertEqual(stages[1]["relation"], "延续")
        self.assertEqual(stages[0]["predecessor"], "")
        self.assertEqual(stages[1]["predecessor"], stages[0]["id"])
        visible = self.call("evolution", start=stages[1]["basisStart"])["reflections"]
        self.assertEqual(visible[0]["predecessor"], "")
        self.assertEqual(visible[1]["predecessor"], visible[0]["id"])
        (filtered,) = self.call("evolution", query="第2步")["reflections"]
        self.assertEqual(filtered["predecessor"], "")
        self.assertNotIn(stages[0]["id"], str(filtered))

    def test_pursuit_reader_does_not_reuse_monthly_cache_with_the_same_model(self):
        self.version = "mlx-local/fixture"
        self.publish(month_rows(1) + month_rows(2))
        self.assertEqual(self.call()["stats"]["total"], 2)
        self.use_pursuits()
        self.assertNotIn("reflections", self.call("evolution"))
        self.assertEqual(self.call()["stats"], {"completed": 3, "total": 3})
        self.assertEqual(self.opened, 2)
        self.reader.return_value = "withdrawn"
        self.sync(month_rows(2))
        (remaining,) = self.call("evolution")["reflections"]
        self.assertEqual(remaining["predecessor"], "")
        self.assertEqual(self.call()["stats"], {"completed": 1, "total": 1})
        self.assertEqual(self.opened, 2)

    def test_missing_pursuit_reader_never_falls_back_to_monthly_inference(self):
        self.publish(month_rows(1))
        self.assertEqual(self.call()["status"], "ready")
        with patch("local_reflection.READER", "pursuits"), patch.dict(sys.modules, {"timem_pursuits": None}):
            self.assertNotIn("reflections", self.call("evolution"))
            self.assertEqual(self.call()["status"], "unavailable")
            self.assertFalse(self.cache.exists())
            self.assertEqual(self.opened, 1)

    def test_single_passage_has_no_steps_and_never_opens_model(self):
        self.use_pursuits()
        self.publish([note(1)])
        result = self.call()
        self.assertEqual(result["status"], "ready")
        self.assertEqual(result["stats"], {"completed": 0, "total": 0})
        self.assertEqual(self.opened, 0)

    def test_missing_model_and_wrong_snapshot_never_generate(self):
        self.publish(month_rows(1))
        self.assertEqual(self.call(id="other")["status"], "changed")
        self.version = None
        self.assertEqual(self.call()["status"], "unavailable")
        self.assertNotIn("reflections", self.call("evolution"))
        self.assertEqual(self.opened, 0)

    def test_resume_reuse_and_version_change(self):
        self.publish([row for m in range(1, 9) for row in month_rows(m)])
        partial = self.call()
        self.assertEqual(partial["status"], "partial")
        self.assertEqual(partial["stats"], {"completed": 4, "total": 8})
        self.assertEqual(len(self.call("evolution")["reflections"]), 4)
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(self.call()["stats"], {"completed": 8, "total": 8})
        self.assertEqual((self.opened, self.months, self.bridges, self.reviews), (2, 8, 7, 8))
        self.version = "local-b"
        self.assertNotIn("reflections", self.call("evolution"))
        self.assertEqual(self.call()["status"], "partial")
        self.assertEqual(self.months, 12)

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
        self.assertEqual(
            set(citation), {"id", "source", "at", "name", "kind", "quote", "horizon", "offset", "original"}
        )
        self.assertEqual(citation["offset"], 1)
        self.assertEqual(citation["original"], "note-1-3-local")
        page = self.call("detail", mode=2, id=citation["source"], offset=citation["offset"])
        self.assertIn(citation["quote"], page["steps"][0]["body"])
        self.assertIn("reflections", self.call("evolution", start=first, end=last + 1))
        for kw in ({"start": first + 1}, {"end": last}, {"offset": 30}, {"query": "missing"}, {"mode": 3}):
            self.assertNotIn("reflections", self.call("evolution", **kw))

    def test_source_withdrawal_removes_cross_period_inferences_and_keeps_newer_months(self):
        self.link = True
        self.publish(month_rows(1) + month_rows(2, "晨雾") + month_rows(3))
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(len(self.call("evolution")["reflections"]), 5)
        self.assertTrue(self.call("evolution", query="晨雾")["reflections"])
        self.reader.return_value = "withdrawn"
        self.assertEqual(self.call("evolution")["status"], "changed")
        self.sync(month_rows(1) + month_rows(3))
        items = self.call("evolution")["reflections"]
        self.assertEqual(len(items), 2)
        self.assertFalse(any(c["change"] for c in items))
        self.assertNotIn("晨雾", self.cache.read_text())
        self.assertEqual((self.months, self.bridges), (3, 2))
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual((self.months, self.bridges), (3, 3))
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

    def test_failed_model_keeps_completed_months_and_redacts_errors(self):
        self.publish(month_rows(1) + month_rows(2))

        def fail():
            if self.months == 2:
                raise ValueError("private message")

        self.interrupt = fail
        result = self.call()
        self.assertEqual(result["status"], "failed")
        self.assertNotIn("private", repr(result))
        self.assertEqual(len(self.call("evolution")["reflections"]), 1)
        self.assertEqual(result["stats"], {"completed": 1, "total": 2})
        self.interrupt = None
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(self.months, 3)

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
        self.assertEqual(self.months, 2)

    def test_new_snapshot_resumes_from_last_completed_month(self):
        self.publish(month_rows(1) + month_rows(2))

        def update():
            if self.months == 2:
                self.reader.return_value = "updated"
                self.sync(month_rows(1) + month_rows(2, "Alpine"))

        self.interrupt = update
        self.assertEqual(self.call()["status"], "changed")
        self.assertEqual(len(self.call("evolution")["reflections"]), 1)
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(self.months, 3)

    def test_invalid_cached_reference_cannot_open_arbitrary_page(self):
        self.publish(month_rows(1))
        self.assertEqual(self.call()["status"], "ready")
        saved = json.loads(self.cache.read_bytes())
        claim = next(iter(saved["cache"].values()))[0]
        claim["refs"] = [1, 9000]
        self.cache.write_text(json.dumps(saved))
        self.assertNotIn("reflections", self.call("evolution"))
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(self.months, 2)

    def test_corrupt_cache_and_interrupted_write(self):
        self.publish(month_rows(1))
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(self.cache.stat().st_mode & 0o777, 0o600)
        self.cache.write_text("{incomplete")
        self.assertNotIn("reflections", self.call("evolution"))
        self.assertEqual(self.call()["status"], "ready")
        self.assertEqual(self.months, 2)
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
