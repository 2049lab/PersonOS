"""Fixed, synthetic end-to-end checks. Run with --measure to print the top-five comparison."""

from __future__ import annotations

import sqlite3
import sys
import unittest
from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Mac/Kristal"))
import original_search
import archive
import local_passages
import retrieval
import search_sources

# Oldest first. Copy groups and relevance judgments do not depend on the ranker.
NOTICE = "山谷观测站暂停开放，雨后由北门进入。"
ROWS = [
    ("gate", "manual", "山谷观测站", "山谷观测站通行证可在入口领取。"),
    ("bus", "files", "接驳时刻", "山谷观测站末班车为七点。"),
    ("walk", "browser", "步道", "山谷观测站步行约十分钟。"),
    ("tour", "manual", "活动", "山谷观测站周末提供讲解。"),
    ("notice", "agents", "临时通知", NOTICE),
    ("mirror", "files", "临时通知", NOTICE),
    ("clip", "browser", "摘录", NOTICE),
    ("paste", "manual", "备份", NOTICE.replace("雨后", " 雨后 ")),
    ("pass", "files", "渡船票价 定稿", "渡船票价按单程十二元执行。"),
    ("fare", "manual", "渡船票价 修订版", "渡船票价修订为单程十五元。"),
    *[(f"draft{i}", "browser", "渡船票价 草稿", f"渡船票价暂定为 {i+2} 元。") for i in range(5)],
    ("tide", "files", "潮汐表", "潮汐表在入口处领取。"),
    *[(f"log{i}", "manual", "每日记录", f"第 {i} 次观测结束，带走潮汐表。") for i in range(5)],
    ("rain", "manual", "还书", "雨伞可在前台归还。"),
    ("sea", "files", "海图", "海图 · 更新安排在周一。"),
    ("lab", "agents", "轮值", "  🌱" + "甲" * 380 + "温室本周值班的是蓝组。"),
    ("lamp", "browser", "检查", "灯塔的检修已完成。"),
    ("other", "manual", "巡查", "雨伞已放好。工具箱由管理员归还。"),
    ("code", "manual", "库存", "箱号 R72 ，存放在院内。"),
    ("longer", "browser", "库存", "箱号 R728 ，存放在室内。"),
    ("seats", "agents", "剧场", ("座次草稿采用双排。", "座次定稿采用三排。")),
]
COPIES = {"mirror": "notice", "clip": "notice", "paste": "notice"}
TARGETS = {
    "山谷观测站": {"gate", "bus", "walk", "tour", "notice"},
    "渡船票价": {"fare"},
    "潮汐表": {"tide"},
    "雨伞归还": {"rain"},
    "海图更新": {"sea"},
    "温室值班": {"lab"},
    "灯塔检修": {"lamp"},
    "R72": {"code"},
    "座次": {"seats"},
}
MODES = [local_passages.LiteralMemory]
if local_passages.HYBRID:
    MODES.append(local_passages.PassageMemory)


def capture(index, key, channel, title, text):
    at = 1710000000 + index * 60
    row = dict(id=key, title=title, text=text, kind="journal", source="Fixture", url="",
               created=at, updated=at, note="", html="", anchor="", tags=[], attachment="")
    if channel == "agents":
        turns = [dict(role="user", text=t, at=at+i)
                 for i, t in enumerate(text if isinstance(text, tuple) else (text,))]
        row.update(kind="conversation", source="Codex", turns=turns,
                   text="\n\n".join("我\n" + turn["text"] for turn in turns))
    return dict(channel=channel, capture=row)


def corpus(rows=ROWS):
    with TemporaryDirectory() as temp:
        support, root = Path(temp), Path(temp) / "archive"
        with closing(sqlite3.connect(support / "PersonOS.sqlite3")) as db:
            db.execute("create table policy(key text primary key,value text not null)")
        archive.request(root, dict(op="page"))
        with archive.Kristal(app=archive.APP, data_dir=root, storage="sqlite",
                             pipeline="off", llm_provider="mock", log_level="ERROR") as sdk:
            batch = [archive.build(sdk, capture(i, *entry), None) for i, entry in enumerate(rows)]
            sdk.add(user_id=archive.USER, items=batch)
        meta = search_sources.snapshot(support, root).metadata
        assert len(meta) == len(rows)
        for mode in MODES:
            with (patch.object(retrieval, "PassageMemory", mode),
                  closing(original_search.DesktopSearch(support)) as worker):
                def query(term, limit=5, excluded=()):
                    allowed = {k: m["version"] for k, m in meta.items()}
                    result = worker.call(dict(archive=str(root), term=term, allowed=allowed,
                                              excluded=excluded, readings=False, limit=limit))
                    return [(meta[h["item"]]["id"], h) for h in result["hits"]]

                yield mode.__name__, query


def measure(query):
    successes = duplicates = slots = relevant = 0
    for term, targets in TARGETS.items():
        ids = [key for key, _ in query(term)]
        families = {COPIES.get(key, key) for key in ids}
        successes += bool(families & targets)
        relevant += len(families & targets)
        duplicates += len(ids) - len(families)
        slots += len(ids)
        print(term, ids)
    print(f"Hit@5={successes}/{len(TARGETS)} distinct relevant={relevant}/{sum(map(len, TARGETS.values()))}"
          f" duplicate slots={duplicates}/{slots}")


class RetrievalQuality(unittest.TestCase):
    def test_archive_to_ranked_evidence(self):
        for mode, query in corpus():
            with self.subTest(mode=mode):
                for term, targets in TARGETS.items():
                    hits = query(term)
                    keys = [COPIES.get(key, key) for key, _ in hits]
                    self.assertTrue(targets.issubset(keys), (term, keys))
                    self.assertEqual(len(keys), len(set(keys)))
                    self.assertLessEqual(len(keys), 5)
                    self.assertTrue(all(h["segment"] and h["version"] == 1 for _, h in hits))
                notice = dict(query("山谷观测站"))["notice"]
                self.assertEqual(len(notice["copies"]), 3)
                self.assertTrue(notice["raw"] and notice["citations"])
                excluded = [notice["item"], next(iter(notice["copies"]))]
                narrowed = query("山谷观测站", excluded=excluded)
                for _, h in narrowed:
                    self.assertFalse(set(excluded).intersection([h["item"], *h.get("copies", {})]))
                self.assertEqual(query("渡船票价", 1)[0][0], "fare")
                self.assertTrue(query("草稿", 1)[0][0].startswith("draft"))
                self.assertEqual(query("潮汐表", 1)[0][0], "tide")
                self.assertEqual([k for k, _ in query("R72")], ["code"])
                self.assertNotIn("other", dict(query("雨伞归还")))
                self.assertEqual(query("座次")[0][1]["citations"][0]["id"], "turn-000000001")
                hit = dict(query("温室值班"))["lab"]
                self.assertIn("温室本周值班", hit["excerpt"])
                self.assertEqual(hit["focus"], "温室本周值班")
                pointer = hit["citations"][0]
                message = next(row[3] for row in ROWS if row[0] == "lab")
                start = pointer["offset"]
                self.assertIn(hit["excerpt"], message[start:start+pointer["length"]])
                self.assertEqual(query("温室值班", excluded=[hit["item"]]), [])

    def test_copy_flood_and_same_heading(self):
        rows = [
            ("north", "manual", "工坊预约", "工坊预约请在北楼办理。"),
            ("west", "files", "工坊预约", "工坊预约请在西楼办理。"),
            *[(f"copy{i}", "browser", "工坊预约", "工坊预约周日暂停办理。") for i in range(23)],
        ]
        for mode, query in corpus(rows):
            with self.subTest(mode=mode):
                hits = dict(query("工坊预约"))
                self.assertEqual(len(hits), 3)
                self.assertTrue({"north", "west"} <= hits.keys())
                self.assertEqual(sum(len(h.get("copies", {})) for h in hits.values()), 22)

    def test_revision_in_a_single_session(self):
        rows = [("turns", "agents", "值班记录", (
            "班次已确认在上午。", "班次更正为下午。", "班次旧版保留在备忘录里。",
        ))]
        for mode, query in corpus(rows):
            with self.subTest(mode=mode):
                hit = dict(query("班次"))["turns"]
                self.assertEqual(hit["citations"][0]["id"], "turn-000000001")
                self.assertIn("下午", hit["excerpt"])

    def test_nearby_match_keeps_every_character_and_boundaries(self):
        locate = local_passages.PassageQuery("借书续期").locate
        self.assertTrue(locate("借书可在前台续期"))
        self.assertIsNone(locate("借书。续期"))
        self.assertIsNone(locate("借阅续期"))
        self.assertIsNone(locate("借书" + "远" * 9 + "续期"))
        self.assertTrue(local_passages.PassageQuery("电车").locate("电 车"))
        self.assertIsNone(local_passages.PassageQuery("电车").locate("电动汽车"))


if __name__ == "__main__":
    if "--measure" in sys.argv:
        for mode, query in corpus():
            print(mode)
            measure(query)
    else:
        unittest.main()
