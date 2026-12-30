"""Run against the pinned SDK with isolated fictional inputs, no provider or network."""
from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import bridge  # noqa: E402


class LocalReader(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.source = Path(tmp.name)
        self.root = self.source / "store"
        (self.source / "course.json").write_text(json.dumps({
            "id": "geometry", "stages": [{"id": "unit", "title": "练习"}],
        }))
        self.volume = self.source / "volume-1.json"

    def write_course(self, count=102):
        points = [
            {"sequence": i, "anchor": f"lesson-{i}", "title": f"标题{i}", "status": "ready",
             "body_html": '<p onclick="alert(1)">例子<img src="https://example.org/"></p>'}
            for i in range(1, count)
        ]
        points.append({"sequence": count, "anchor": "pending", "title": "第二问",
                       "status": "planned", "pending_note": "本节正文尚未撰写。小节问题：问题是什么？"})
        self.volume.write_text(json.dumps({"stage": "unit", "chapters": [
            {"id": "start", "lesson_number": 1, "title": "开始", "knowledge_points": points}
        ]}))

    def call(self, action, **kwargs):
        return bridge.request(self.root, {"action": action, **kwargs})["rows"]

    def test_page_boundary_reopen_and_withdrawal(self):
        self.write_course()
        initial = self.call("import", path=str(self.source))
        self.assertEqual(len(initial), 102)
        self.assertEqual(len(self.call("list")), 102)
        self.assertEqual(len(self.call("refresh")), 102)
        self.assertEqual(len(list(self.root.glob("course-*"))), 1)
        self.assertEqual(next(x for x in initial if not x["html"])["text"], "问题是什么？")
        self.assertEqual(next(x for x in initial if x["html"])["html"], "<p>例子</p>")
        self.volume.unlink()
        with self.assertRaises(bridge.ReadError):
            self.call("refresh")
        self.assertEqual(len(self.call("list")), 102)
        self.write_course(2)
        self.assertEqual(len(self.call("refresh")), 2)
        self.assertEqual(len(list(self.root.glob("course-*"))), 1)
        self.call("remove")
        self.assertEqual(self.call("list"), [])
        self.assertTrue(self.volume.exists())

    def test_question_has_no_editorial_status_in_kristal(self):
        self.write_course(2)
        records = bridge.course_items(self.source)
        self.assertEqual(records[0]["external_id"], "course-geometry-lesson-1")
        self.assertTrue(all("planned" not in r["metadata"] for r in records))
        self.assertEqual(records[-1]["payload"]["content"], [{"type": "text", "text": "问题是什么？"}])

    def test_legacy_course_ids_survive_project_import_and_refresh(self):
        self.write_course(2)
        folder = self.source / bridge.LEGACY_COURSE
        folder.mkdir(parents=True)
        catalog = self.source / "course.json"
        (folder / catalog.name).write_text(catalog.read_text().replace("geometry", folder.name))
        catalog.unlink()
        self.volume.rename(folder / self.volume.name)
        for rows in [self.call("import", path=str(self.source)), self.call("refresh")]:
            self.assertEqual({row["id"] for row in rows}, {"qpp-lesson-1", "qpp-pending"})

    def test_course_does_not_follow_directory_or_file_links(self):
        self.write_course(2)
        linked = self.source / "linked"
        linked.symlink_to(self.source, target_is_directory=True)
        with self.assertRaises(bridge.ReadError):
            self.call("import", path=str(linked))
        target = self.volume.rename(self.source / "elsewhere.json")
        self.volume.symlink_to(target)
        with self.assertRaises(bridge.ReadError):
            self.call("import", path=str(self.source))
        self.assertEqual(self.call("list"), [])

    def test_cannot_publish_a_secondary_archive(self):
        with self.assertRaises(bridge.ReadError):
            self.call("records", records=[])
        self.assertFalse(list(self.root.glob("records*")))

    def test_duplicate_never_replaces_a_good_copy(self):
        self.write_course(3)
        self.call("import", path=str(self.source))
        self.volume.write_text(self.volume.read_text().replace("lesson-2", "lesson-1"))
        with self.assertRaises(bridge.ReadError):
            self.call("refresh")
        self.assertEqual(len(self.call("list")), 3)

    def test_offline_figures_survive_restart_and_failed_refresh(self):
        self.write_course(2)
        volume = json.loads(self.volume.read_text())
        point = volume["chapters"][0]["knowledge_points"][0]
        point["body_html"] = "<p>图前</p><figure><code>figure:demo</code></figure><p>图后</p>"
        point["figures"] = [{"id": "demo", "title": "示例", "kind": "echarts",
                             "option": {"series": [{"type": "bar", "data": [2, 3]}]}}]
        self.volume.write_text(json.dumps(volume))
        self.call("import", path=str(self.source))
        def figures():
            result = next(i for i in self.call("list") if i["html"])
            self.assertIn("figure:demo", result["html"])
            return json.loads(result["figures"])
        self.assertEqual(figures(), point["figures"])
        point["figures"][0]["id"] = "wrong"
        self.volume.write_text(json.dumps(volume))
        with self.assertRaises(bridge.ReadError):
            self.call("refresh")
        self.assertEqual(figures()[0]["id"], "demo")


if __name__ == "__main__":
    unittest.main()
