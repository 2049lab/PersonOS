"""Check disambiguation even when the local model always proposes a link."""

import json
import sqlite3
import sys
import tempfile
import unittest
from contextlib import closing, nullcontext
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import memory_attribution
import story_reflection
import timem_pursuits as pursuits
from story_sources import digest


def passage(n, text, kind="本人发言"):
    return dict(id=digest(str(n) + text)[:24], at=n, day="2025-03-02", quote=text,
                kind=kind, source="one-room", name="手记", offset=0, horizon="")


def worked(project):
    return f"我完成了{project}的候鸟保护区无障碍路线设计。"


class Proposal:
    version = "synthetic"

    def __init__(self, what="你尝试完善候鸟保护区无障碍路线设计。"):
        self.what = what
        self.prompts = []
        self.links = 0

    def generate(self, prompt, raw):
        self.prompts.append(prompt)
        payload = json.loads(prompt.rsplit("\n", 1)[-1])
        if "候选" in payload:
            self.links += 1
            row = dict(relation="延续", shared="完善候鸟保护区无障碍路线设计", change="补上路线标识")
        else:
            row = dict(question="完善候鸟保护区无障碍路线设计", what=self.what,
                       relation="尝试", parent=0, refs=[x[0] for x in payload["新材料"]])
        return json.dumps(dict(items=[row]))


class Attribution(unittest.TestCase):
    def test_same_room_and_day_cannot_bridge_projects_or_lend_a_claim(self):
        for a, b in (("Aurora", "Boreal"), ("「星桥」", "「河谷」"), ("甲项目", "乙项目"),
                     ("星桥项目", "河谷项目")):
            with self.subTest(a=a, b=b):
                first, second = passage(1, worked(a)), passage(2, worked(b))
                for entry in (second, dict(second, kind="相关材料")):
                    cards, _, _ = pursuits.evolve([[first, entry]], Proposal(), {})
                    self.assertEqual(cards, [])
                with patch.object(pursuits, "WINDOW", 1):
                    model = Proposal()
                    cards, cache, _ = pursuits.evolve([[first, second, passage(3, worked(a))]], model, {})
                    one, two, three = cards
                    self.assertNotEqual(one["track"], two["track"])
                    self.assertEqual(three["predecessor"], one["id"])
                    self.assertEqual(model.links, 1)
                    self.assertEqual(pursuits.evolve([[first, second, passage(3, worked(a))]],
                                                     model, cache, limit=0)[0], cards)

    def test_mention_forward_team_action_and_intent_cannot_prove_participation(self):
        for words in ("我听说 Aurora 的路线做好了。", "同事完成了 Aurora 的地图。", "我没有参与 Aurora。",
                      "我们完成了 Aurora 的路线设计。", "转发：我完成了 Aurora 的路线设计。",
                      "如果我完成了 Aurora 的路线设计。", "我提到了 Aurora 的路线设计。"):
            with self.subTest(words=words):
                self.assertEqual(pursuits.evolve([[passage(1, words)]], Proposal(), {})[0], [])
        words = passage(1, "我计划为 Aurora 完善候鸟保护区无障碍路线设计。")
        self.assertEqual(pursuits.evolve([[words]], Proposal("你已完成路线设计。"), {})[0], [])
        card, = pursuits.evolve([[words]], Proposal("你打算完善路线设计。"), {})[0]
        self.assertEqual(card["relation"], "提出")
        self.assertIn("意向", card["uncertainty"])
        self.assertEqual(pursuits.evolve([[dict(words, kind="相关材料")]], Proposal(), {})[0], [])

    def test_unattested_name_and_incompatible_context_are_rejected(self):
        words = passage(1, worked("Aurora"))
        self.assertFalse(pursuits.evolve([[words]], Proposal("你完成了 Boreal 的路线设计。"), {})[0])
        other = passage(2, worked("Boreal"), "相关材料")
        self.assertFalse(pursuits.evolve([[passage(1, "我今天完成了路线设计。"), other]], Proposal(), {})[0])
        self.assertFalse(pursuits.evolve([[passage(1, worked("Aurora 和 Boreal"))]], Proposal(), {})[0])

    def test_only_explicit_project_decision_can_bridge_a_rename(self):
        with patch.object(pursuits, "WINDOW", 1):
            words = [passage(1, worked("Aurora")), passage(2, worked("Boreal"))]
            model = Proposal()
            projects = {e["id"]: "private-canonical-label" for e in words}
            cards, cache, _ = pursuits.evolve([words], model, {}, projects=projects)
            self.assertEqual(cards[0]["track"], cards[1]["track"])
            self.assertNotIn("private-canonical-label", str((model.prompts, cards, cache)))
            projects[words[1]["id"]] = None
            replay, _, _ = pursuits.evolve([words], model, cache, limit=0, projects=projects)
            self.assertEqual(replay, cards[:1])
            self.assertEqual(pursuits.evolve([words], model, cache, projects=projects)[0], replay)

    def test_reader_reloads_owner_decisions_on_same_snapshot_and_after_rebuild(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(pursuits, "WINDOW", 1):
            support, model = Path(tmp), Proposal()
            index = support / "TiMem/engine/index.sqlite3"
            index.parent.mkdir(parents=True)
            opening = patch("local_reflection.open_model", return_value=nullcontext(model))
            self.enterContext(opening)
            self.enterContext(patch("local_reflection.version", return_value=model.version))
            events = [passage(n, worked("Aurora")) for n in (1, 2)]
            db = self.enterContext(closing(sqlite3.connect(index, isolation_level=None)))
            db.executescript("""
                create table state(stamp);
                insert into state values('current');
                create table originals(id,body);
                create table reflection_evidence(month,source,position,payload);
            """)
            for e in events:
                e["source"] = "note-" + str(e["at"])
                db.execute("insert into originals values(?,?)", (e["source"], e["quote"]))
                db.execute("insert into reflection_evidence values('2025-03',?,0,?)",
                           (e["source"], json.dumps(e)))

            def refresh():
                result = story_reflection.reflect(support, index, "current", lambda: True)
                self.assertEqual(result["status"], "ready")
                return story_reflection.read(db, index, "current", {})

            a, b = refresh()
            self.assertEqual(a["track"], b["track"])
            correction = {e["id"]: f"distinct-{n}" for n, e in enumerate(events)}
            memory_attribution.replace(support, json.dumps(dict(version=1, projects=correction)).encode())
            self.assertEqual(story_reflection.read(db, index, "current", {}), [])
            x, y = refresh()
            self.assertNotEqual(x["track"], y["track"])
            self.assertEqual(y["predecessor"], "")
            self.assertFalse(any("distinct-" in prompt for prompt in model.prompts))
            (index.parent / story_reflection.CACHE).unlink()
            self.assertEqual(refresh(), [x, y])


if __name__ == "__main__":
    unittest.main()
