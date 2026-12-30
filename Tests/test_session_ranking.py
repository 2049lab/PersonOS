"""Keyword search over disposable, role- and version-bound conversations."""
from __future__ import annotations

import sqlite3
import sys
import unittest
from contextlib import closing, contextmanager
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Mac/Kristal"))
import original_search
import archive
import search_sources


def conversation(i, key, title, *lines, source="Codex"):
    at = 1710000000 + i * 60
    turns = [dict(role="assistant" if j % 2 else "user", text=line, at=at+j)
             for j, line in enumerate(lines)]
    text = "\n\n".join(("我" if turn["role"] == "user" else source) + "\n" + turn["text"] for turn in turns)
    return dict(channel="agents", capture=dict(id=key, kind="conversation", title=title, source=source,
                created=at, updated=at, turns=turns, text=text, note="", url="", html="", anchor="",
                tags=[], attachment=""))


@contextmanager
def sessions(rows, *, agents=None):
    agents = agents or {}
    with TemporaryDirectory() as tmp, patch.object(original_search, "LOCAL_SOURCES", ()):
        support, root = Path(tmp), Path(tmp) / "archive"
        with closing(sqlite3.connect(support / "PersonOS.sqlite3")) as db:
            db.execute("create table policy(key text primary key,value text not null)")
        archive.request(root, dict(op="page"))
        with archive.Kristal(app=archive.APP, data_dir=root, storage="sqlite",
                             pipeline="off", llm_provider="mock", log_level="ERROR") as sdk:
            batch = [archive.build(sdk, conversation(i, *row, source=agents.get(row[0], "Codex")), None)
                     for i, row in enumerate(rows)]
            sdk.add(user_id=archive.USER, items=batch)
        meta = search_sources.snapshot(support, root).metadata
        ids = {v["id"]: k for k, v in meta.items()}
        assert len(ids) == len(rows)
        with closing(original_search.DesktopSearch(support)) as worker:
            def search(term, *, exclude=(), stale=(), limit=4, context_type=None, intent=None,
                       max_chars=None, source=None, **options):
                allowed = {k: m["version"] - int(m["id"] in stale) for k, m in meta.items()}
                context = dict(context_type=context_type, intent=intent, max_chars=max_chars, source=source)
                request = dict(archive=str(root), term=term, allowed=allowed, readings=False,
                               limit=limit, retrieval=options, excluded=[ids[k] for k in exclude])
                request.update({k: v for k, v in context.items() if v is not None})
                hits = worker.call(request)["hits"]
                return {meta[h["item"]]["id"]: h for h in hits}

            yield search, ids


class SessionRanking(unittest.TestCase):
    def test_discussion_survives_a_full_page_of_recent_matches(self):
        question = "稻田的水位怎么控制？"
        answer = "  🌾稻田的进水口留在东埂，每天清晨量一次水深。"
        rows = [
            ("field", "春季田间记录", question, answer, "稻田雨后也按这个水深吗？"),
            *[(f"ask{i}", "稻田", f"再找一遍关于稻田的问答可以吗？第 {i} 次") for i in range(24)],
            *[(f"run{i}", "稻田检查", f"第 {i} 轮检查已结束，命中词为稻田。") for i in range(5)],
        ]
        with sessions(rows) as (search, ids):
            hits = search("稻田")
            self.assertEqual(len(hits), 4)
            self.assertIn("field", hits)
            hit = hits["field"]
            self.assertEqual((hit["item"], hit["version"], hit["focus"]), (ids["field"], 1, "稻田"))
            self.assertTrue(hit["segment"] and hit["raw"])
            first, *more = hit["citations"]
            self.assertEqual((first["id"], first["role"]), ("turn-000000001", "assistant"))
            self.assertEqual(answer[first["offset"]:first["offset"] + first["length"]], hit["excerpt"])
            self.assertEqual({c["id"] for c in more}, {"turn-000000000", "turn-000000002"})
            self.assertNotIn("field", search("稻田", rerank=False))
            self.assertNotIn("field", search("稻田", exclude=["field"]))
            self.assertNotIn("field", search("稻田", stale=["field"]))
            with patch.object(search_sources, "stamp", return_value="revoked"):
                self.assertEqual(search("稻田"), {})

    def test_distinct_replies_to_the_same_prompt_are_not_copies(self):
        prompt = "How should we hang the kites?"
        rows = [
            ("north", "Workshop", prompt, "Hang the kites on the north wall using cotton thread."),
            ("south", "Workshop", prompt, "Hang the kites on the south wall with clips."),
            ("repeat", "Workshop", prompt),
            ("another", "Workshop", prompt),
            ("different", "Workshop", "Can we fold the kites before carrying them on the train?"),
        ]
        with sessions(rows) as (search, ids):
            hits = search("Kites")
            self.assertEqual(set(hits), {"north", "south", "another", "different"})
            self.assertEqual(hits["another"]["copies"], {ids["repeat"]: 1})
            for key in ("north", "south"):
                self.assertIn(key, hits[key]["excerpt"])
                self.assertNotIn("copies", hits[key])
            self.assertEqual(len(search("kites", limit=5, deduplicate=False)), 5)

    def test_repeated_exchanges_leave_space_without_merging_different_numbers(self):
        rows = [
            ("outing", "On the water", "Should we rent a paddle?", "Use the spare paddle in the boathouse."),
            *[(f"run{i}", "Paddle", f"Check the paddle count for batch {i}.",
               f"Batch {i} recorded a paddle count of {i + 1}.") for i in range(27)],
        ]
        with sessions(rows) as (search, _):
            hits = search("paddle")
            self.assertIn("outing", list(hits)[:4])
            self.assertIn("run26", hits)
            self.assertEqual(len(hits), 4)
            self.assertFalse(any("copies" in h for h in hits.values()))
            self.assertNotIn("outing", search("paddle", deduplicate=False))
            self.assertIn("run25", search("paddle", exclude=["run26"]))

    def test_same_matching_turn_with_different_follow_ups_is_not_a_copy(self):
        question = "雾灯要装在哪边？"
        rows = [
            ("left", "夜航", question, "船尾左侧。"),
            ("right", "夜航", question, "船尾右侧。"),
            ("echo", "夜航", question, "船尾右侧。"),
        ]
        with sessions(rows) as (search, ids):
            hits = search("雾灯")
            self.assertEqual(set(hits), {"left", "echo"})
            self.assertEqual(hits["echo"]["copies"], {ids["right"]: 1})
            self.assertTrue(all(len(hit["citations"]) == 1 for hit in hits.values()))

    def test_overlapping_windows_do_not_count_as_independent_turns(self):
        rows = [
            ("bridge", "Trail", "Which bridge is open?", "Take the bridge near the dam."),
            ("one", "Bridge", "bridge " + "x" * 440 + " bridge " + "y" * 330 + " bridge", "Thanks."),
        ]
        with sessions(rows) as (search, _):
            hits = search("bridge")
            self.assertEqual(list(hits), ["bridge", "one"])
            self.assertEqual(len(hits["one"]["citations"]), 1)

    def test_recent_correction_survives_many_older_conversations(self):
        rows = [
            *[(f"trip{i}", "Field trip", f"Hike {i}: where is the trailhead?",
               f"The trailhead for hike {i} is by the lake.") for i in range(63)],
            ("move", "Correction", "The revised trailhead is next to the station."),
        ]
        with sessions(rows) as (search, _):
            self.assertEqual(list(search("trailhead", topK=1)), ["move"])

    def test_revisions_and_equally_supported_recent_questions_keep_priority(self):
        rows = [
            ("plan", "Travel", "Ferry timetable?", "The ferry leaves at six.", "Does the ferry take bikes?"),
            ("update", "Travel", "Revised ferry departure is at seven."),
            ("first", "Tickets", "Do the tickets cover bicycles?"),
            ("last", "Tickets", "Are the tickets valid on Sunday?"),
        ]
        with sessions(rows) as (search, _):
            self.assertEqual(list(search("ferry", topK=1)), ["update"])
            self.assertEqual(list(search("tickets")), ["last", "first"])


if __name__ == "__main__":
    unittest.main()
