"""Exercise session-local, cited project links and research procedures."""

import json
import tempfile
import unittest
from pathlib import Path

from test_session_memory import Model, item, msg, worker
import project_structure as structure


class Structure(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.db = worker.open_db(Path(temp.name))
        self.addCleanup(self.db.close)
        self.rows = [
            msg(1, "灯塔计划简称灯塔组，海岸摄影是灯塔计划的子项目。"),
            msg(2, "海岸摄影的目标是完成四季图册。"),
            msg(3, "摄影调研先查潮汐，再拍三组样片，最后比较锐度。"),
            msg(4, "研究流程先查潮汐，后拍样片，核对三组样片的平均锐度。"),
        ]
        self.relations = [
            dict(kind="alias", source="灯塔组", target="灯塔计划", reason="灯塔组是灯塔计划的简称。", refs=["U1"]),
            dict(kind="partOf", source="海岸摄影", target="灯塔计划", reason="在灯塔计划下拍摄海岸。", refs=["U1"]),
            dict(kind="serves", source="海岸摄影", target="完成四季图册", reason="拍摄素材用于四季图册。", refs=["U2"]),
        ]
        self.method = dict(title="海岸摄影调研", purpose="比较沿岸不同位置的样片质量。", topic="海岸摄影",
                           steps=["先查询当天潮汐", "拍摄三组样片"], checks=["核对平均锐度"], refs=["U4", "U3"])
        self.calls = 0

    def sync(self, *rows):
        for job in worker.reconcile(self.db, rows, {}, "test", "mock", lambda: True, for_timeline=True):
            worker.finish(self.db, job, Model(), lambda: True)
        worker.project_paths.refresh(self.db, "mock", lambda _: True, lambda *_: '{"events":[]}')

    def generate(self, key, count, prompt, current):
        self.assertTrue(current())
        if prompt.startswith(structure.PAIR):
            return '{"links":[],"aliases":[]}'
        self.calls += 1
        return json.dumps(dict(relations=self.relations, methods=[self.method]))

    def process(self, allowed=None):
        structure.refresh(self.db, "mock", lambda _: True, self.generate, allowed=allowed)
        return structure.report(self.db, allowed)

    def test_history_noop_edit_and_purge(self):
        self.sync(item(self.rows))
        self.assertEqual(self.process(set()), ([], []))
        self.assertEqual(self.calls, 0)
        relations, methods = self.process()
        self.assertEqual({r["kind"] for r in relations}, {"partOf", "alias", "serves"})
        self.assertEqual(len(methods), 1)
        self.assertEqual([ref[2] for ref in methods[0]["refs"]], ["U3","U4"])
        self.assertEqual(self.process(), (relations, methods))
        self.assertEqual(self.calls, 1)
        self.assertEqual(self.process(set()), ([], []))
        self.sync(item([msg(1,"收到")],version=2))
        self.assertEqual(self.process(), ([], []))
        self.assertEqual(self.calls, 1)
        self.sync()
        self.assertEqual(structure.status(self.db), {})

    def test_unsupported_links_and_unsafe_steps(self):
        self.sync(item(self.rows))
        edge = self.relations[0]
        self.relations = [dict(edge, source="无关公司"), dict(edge, refs=["U9"]), dict(edge,target=edge["source"])]
        self.method["steps"][0] = "发送验证码以继续"
        self.assertEqual(self.process(), ([], []))

    def test_midflight_revocation(self):
        self.sync(item(self.rows))
        active = True
        def revoke(*args):
            nonlocal active
            response = self.generate(*args)
            active = False
            return response
        structure.refresh(self.db, "mock", lambda _: active, revoke)
        self.assertEqual(structure.report(self.db, None), ([], []))
        self.assertEqual(structure.status(self.db), {"pending": 1})

    def test_goals_need_two_compatible_observations(self):
        turns = [[f"2026-02-0{i} 08:00:00", f"U{i}", r["content"][0]["text"]]
                 for i, r in enumerate(self.rows, 1)]
        def milestone(i, kind):
            return dict(kind=kind, topic="海岸摄影", title="拍完四季图册", refs=[["sid", *turns[i]]])
        packets = structure.assignment_packets(turns, [milestone(0, "project"), milestone(1, "goal")])
        pair = dict(project="P1", goal="G1", reason="海岸摄影为四季图册提供素材。")
        raw = json.dumps(dict(links=[pair, dict(pair, goal="P1"), dict(pair, project="P3")], aliases=[]))
        edge, = structure.checked_assignments(raw, "sid", packets[0])
        self.assertEqual(edge["kind"], "serves")
        self.assertEqual(edge["source"],edge["target"])
        self.assertEqual([ref[2] for ref in edge["refs"]], ["U1","U2"])

    def test_methods_with_same_title_and_citations_stay_separate_across_projects(self):
        packet = dict(topics=[], turns=[["2026-02-01 08:00:00", f"U{i}", r["content"][0]["text"]]
                                        for i, r in enumerate(self.rows, 1)])
        raw = json.dumps(dict(relations=[], methods=[self.method, dict(self.method,topic="山间摄影")]))
        left,right = structure.checked(raw, "sid", packet)
        self.assertNotEqual(left["id"], right["id"])

    def test_late_session_and_revocation_leave_other_sessions_untouched(self):
        recent = item([msg(i, r["content"][0]["text"], day=9)
                       for i, r in enumerate(self.rows, 1)], key="recent")
        earlier = item(self.rows, key="earlier")
        self.sync(recent)
        _, initial = self.process()
        self.assertEqual(self.calls, 1)
        self.sync(recent, earlier)
        _, revised = self.process()
        self.assertEqual(self.calls, 2)
        self.assertEqual(revised[1:], initial)
        self.assertLess(revised[0]["refs"][-1][1], initial[0]["refs"][-1][1])
        self.sync(recent)
        self.assertEqual(self.process()[1], initial)
        self.assertEqual(self.calls, 2)
        self.assertEqual(structure.status(self.db, assignments=True), {"done": 1})

    def test_alias_review_requires_both_names_and_a_naming_statement(self):
        turns = [["2026-02-02 08:00:00", "U1", "灯塔计划简称灯塔组。"],
                 ["2026-02-02 09:00:00", "U2", "灯塔组和海岸摄影是一个项目吗？"]]
        packet, = structure.assignment_packets(turns, [])
        alias = self.relations[0]
        raw = json.dumps(dict(links=[], aliases=[
            alias, dict(alias, target="无关项目"), dict(alias, target="海岸摄影", refs=["U2"]),
        ]))
        result, = structure.checked_assignments(raw, "sid", packet)
        self.assertEqual((result["source"], result["target"]), ("灯塔组", "灯塔计划"))
        self.assertEqual(result["refs"][0][2], "U1")
