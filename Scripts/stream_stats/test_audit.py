"""Cross-check synthetic reports without opening any stores."""
import copy
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import audit
import run
import sensory
from test_filters import Kernels


class AuditTests(unittest.TestCase):
    def assert_invalid(self, data):
        with self.assertRaises(ValueError) as error:
            audit.check(data)
        self.assertNotIn("private", str(error.exception))

    def test_empty_and_unrelated_fixtures(self):
        for report in ({}, {"samples": {"private": {"rows": 2}}}, {"samples": {}, "media": {"photos": {"n": 4}}}):
            self.assertEqual(audit.check(report), {"checks": 0, "groups": []})

    def test_term_checks_are_per_source_and_allow_partial_reviews(self):
        word = dict(kind="自动词串", n=8, unique=6, signal=dict(forms={"alone": 2, "other": 6},
                    support=5, linked=3, pct=.5), nlp=dict(samples=6, matches=4, tags={"n": 3, "v": 1}),
                    review={"label": "保留"})
        data = dict(words={"private": word, "pending": {"kind": "英文整词"}, "literal": {"kind": "固定字串"}},
                    review=dict(selected=2, checked=1, counts={"保留": 1}))
        report = {"samples": {"test": data}}
        self.assertEqual(audit.check(report)["groups"], [{"label": "词项与筛选", "checks": 3}])
        for section, field, value in [
            ("signal", "forms", {"alone": 7}), ("signal", "support", 7), ("signal", "linked", 6),
            ("signal", "pct", 1.2), ("nlp", "samples", 7), ("nlp", "matches", 7),
            ("nlp", "tags", {"v": 3}), ("review", "label", "private"),
            (None, "counts", {"忽略": 1}), (None, "selected", 3), (None, "checked", 2),
        ]:
            changed = copy.deepcopy(data)
            target = changed["words"]["private"][section] if section else changed["review"]
            target[field] = value
            self.assert_invalid({"samples": {"test": changed}})

    def test_review_is_binary_and_scoped_to_every_filter(self):
        def reviewed(label):
            return {"words": {"private": {"word": "private", "kind": "英文整词", "review": {"label": label}}},
                    "review": {"selected": 1, "checked": 1, "counts": {label: 1}}}

        combined, child, leaf = reviewed("保留"), reviewed("忽略"), reviewed("保留")
        combined["filters"] = {"a": child}
        child["filters"] = {"b": leaf}
        report = {"ai_all": combined}
        self.assertEqual(audit.check(report)["checks"], 3)
        leaf["review"]["counts"] = {"忽略": 1}
        self.assert_invalid(report)
        child["filters"]["b"] = reviewed("待定")
        self.assert_invalid(report)
        child["filters"]["b"] = {"words": {"private": {"kind": "英文整词"}}}
        self.assertEqual(audit.check(report)["checks"], 2)

    def test_review_requires_current_summary_and_eligible_items(self):
        data = {"words": {"private": {"word": "private", "kind": "英文整词", "review": {"label": "忽略"}}}}
        report = {"samples": {"example": data}}
        self.assert_invalid(report)
        data["review"] = {"selected": 1, "checked": 1, "counts": {"忽略": 1, "other": 0}}
        self.assert_invalid(report)
        data["review"]["counts"] = {"忽略": True}
        self.assert_invalid(report)
        data["review"]["counts"] = {"忽略": 1, "保留": 0}
        self.assertEqual(audit.check(report)["checks"], 1)
        report["terms"] = ["ＰＲＩＶＡＴＥ"]
        data["words"]["second"] = {"word": "second", "kind": "英文整词"}
        self.assert_invalid(report)

    def test_old_terms_and_chat_filters(self):
        old = {"words": {"private": {"n": 3, "signal": {"pct": None}}, "older": {"n": 8}}}
        report = {"im_all": {"filters": {"单聊": old}}}
        audit.check(report)
        old["words"]["private"]["signal"]["pct"] = -0.1
        self.assert_invalid(report)

    def test_im_union_both_axes_and_gaps(self):
        result = {"samples": {}}
        rows = {"Hi 单聊": [(1, "r", "private", True), (4, "r", "private", False)],
                "微信群聊": [(1, "r", "private", False), (8, "r", "private", True)],
                "微信单聊": [(1, "r", "private", False)]}
        sequences = {k: [(t, room, own) for t, room, _, own in events] for k, events in rows.items()}
        run.add_messages(result, rows, [], Kernels(), sequences)
        original = copy.deepcopy(result)
        out = audit.check(result)
        self.assertEqual(result, original)
        self.assertGreater(out["checks"], 0)
        self.assertEqual(out["checks"], sum(r["checks"] for r in out["groups"]))
        self.assertNotIn("private", json.dumps(out))
        for path in [("im_all", "filters", "单聊", "rows"), ("samples", "微信", "turns", "blocked"),
                     ("im_all", "turns", "gaps", 0, "bins", 1), ("samples", "Hi", "heat", 0, 0),
                     ("im_all", "weeks", 0, "n"), ("im_all", "rhythm", "weekdays", 0, "total"),
                     ("im_all", "echo", "unique")]:
            data = copy.deepcopy(result)
            target = data
            for key in path[:-1]:
                target = target[key]
            target[path[-1]] += 1
            self.assert_invalid(data)

    def test_ai_same_room_names_and_later_questions(self):
        events = [(1, "r", "private", True), (2, "r", "hello?", True)]
        ai = {name: run.one(kind, events, [], Kernels()) for name, kind in
              (("Codex", "agent"), ("ChatGPT", "prompt"))}
        rows = [row for name in ai for row in run.scoped_events(name, events)]
        result = {"samples": ai, "ai_all": run.one("prompt", rows, [], Kernels())}
        self.assertGreater(audit.check(result)["checks"], 0)
        tag = next(t for t in result["ai_all"]["tags"] if t["label"] == "后续带问号")
        tag["hits"] -= 1
        self.assert_invalid(result)

    def test_speech_rate_and_media_have_distinct_denominators(self):
        voice = sensory.speech([("x", 0, 2000, "甲", True), ("y", 4000, 5000, "乙", True)])
        rate = dict(input_segments=2, owner_segments=2, excluded={"duration": 1},
                    accepted=dict(segments=1, recordings=1, han_chars=1, seconds=2, chars_per_minute=None))
        photo = {"n": 4, "daily": {"2024-05-31": 2}, "dated_n": 2, "dated_days": 1,
                 "frames": {"n": 4, "failed": 1, "faces_1": 3, "detected": 3, "boxes": 3}}
        photo["visual"] = sensory.visual(photo)
        result = {"samples": {"Sayver": {"voice": voice, "rate": rate}}, "media": {"photos": photo}}
        self.assertGreater(audit.check(result)["checks"], 0)
        for place, key in [(rate["accepted"], "han_chars"), (voice, "rate_seconds"),
                           (photo["visual"], "n"), (photo["frames"], "detected")]:
            place[key] += 1
            self.assert_invalid(result)
            place[key] -= 1


if __name__ == "__main__":
    unittest.main()
