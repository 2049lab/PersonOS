"""Synthetic IM reports with deliberate conversation ID and calendar collisions."""

import unittest

if __package__:
    from . import run
else:
    import run


class Kernels:
    @staticmethod
    def contrast(samples, *, limit):
        # Count the peer rows reaching the same anonymous conversation and month.
        rows = list(samples)
        own = {(room, month) for room, month, mine, _ in rows if mine}
        peers = [hits for room, month, mine, hits in rows if not mine and (room, month) in own]
        return dict(rooms=len(own), peers=len(peers), pine=sum(hits["pine"] for hits in peers))


def report(events):
    result = {"samples": {}}
    run.add_messages(result, events, ["pine", "spruce"], Kernels())
    return result


class MessageFilterTests(unittest.TestCase):
    def test_merge_recomputes_days_distinct_text_and_vocabulary(self):
        def rows(day):
            return [(day * 86400, "same-id", "pine pine maple", True),
                    ((day + 1) * 86400, "same-id", "ＰＩＮＥ  pine Maple", True)]

        result = report({"Hi 单聊": rows(0), "Hi 群聊": rows(1),
                         "微信单聊": rows(0), "微信群聊": rows(1)})
        self.assertEqual(set(result["samples"]), {"Hi", "微信"})
        for name, sample in [*result["samples"].items(), ("all", result["im_all"])]:
            with self.subTest(name=name):
                scale = 2 if name == "all" else 1
                self.assertEqual(sample["kind"], "im")
                self.assertEqual(sorted(sample["days"].values()), [scale, scale, 2 * scale])
                self.assertEqual(sample["distinct_rows"], 1)
                self.assertEqual(len(sample["groups"]), 2 * scale)
                pine = sample["words"]["pine"]
                self.assertEqual((pine["freq"], pine["n"], pine["unique"]), (8 * scale, 4 * scale, 1))
                self.assertEqual((pine["days"], pine["rooms"], pine["room_days"]), (3, 2 * scale, 4 * scale))
                self.assertEqual(set(sample["filters"]), {"单聊", "群聊"})
                for child in sample["filters"].values():
                    self.assertEqual(child["kind"], "im")
                    self.assertEqual((child["rows"], len(child["days"])), (2 * scale, 2))
                    word = child["words"]["pine"]
                    self.assertEqual((word["freq"], word["rooms"], word["unique"]), (4 * scale, scale, 1))
                    if name == "all":
                        self.assertTrue(child["words"]["maple"]["inherited"])
                        self.assertEqual(child["words"]["maple"]["n"], 4)
                    else:
                        self.assertNotIn("maple", child["words"])
        # Only the pooled events clear the automatic vocabulary thresholds.
        for sample in result["samples"].values():
            self.assertNotIn("maple", sample["words"])
        self.assertEqual(result["im_all"]["words"]["maple"]["freq"], 8)

    def test_colliding_ids_do_not_create_false_replies_or_matched_peers(self):
        events = {
            "Hi 单聊": [(1, "same-id", "pine", True), (5, "same-id", "pine", True)],
            "Hi 群聊": [(2, "same-id", "pine spruce", False), (6, "other-id", "pine", True)],
            "微信单聊": [(3, "same-id", "pine spruce", False), (7, "other-id", "pine", True)],
            "微信群聊": [(4, "same-id", "pine", True), (8, "same-id", "pine pine spruce", False)],
        }
        result = report(events)
        all_im = result["im_all"]
        tags = {r["label"]: (r["hits"], r["total"]) for r in all_im["tags"]}
        self.assertEqual(tags, {"本人发出": (5, 8), "有收有发": (1, 6),
                                "本人连发": (1, 2), "收发交替": (1, 2)})
        self.assertEqual(all_im["matched"], dict(rooms=4, peers=1, pine=2))
        for sample in (result["samples"]["Hi"], all_im["filters"]["单聊"]):
            self.assertEqual(sample["matched"]["peers"], 0)
        for sample in (result["samples"]["微信"], all_im["filters"]["群聊"]):
            self.assertEqual(sample["matched"]["peers"], 1)
        self.assertNotIn("same-id", str(result))
        self.assertNotIn("spruce", str(result))

        own = report({k: [e for e in rows if e[3]] for k, rows in events.items()})
        for sample, baseline in [(all_im, own["im_all"])] + [
            (sample, own["samples"][name]) for name, sample in result["samples"].items()
        ]:
            for key in sample.keys() - {"tags", "matched", "filters"}:
                self.assertEqual(sample[key], baseline[key], key)

    def test_filter_does_not_lose_a_parent_term_confined_to_one_room(self):
        im = report({"Hi 单聊": [(86400.0 * i, str(i), "maple test", True) for i in range(9)],
                     "Hi 群聊": [(0, "one", "maple maple", True), (1, "two", "pine", True)]})
        for s in (im["im_all"], im["samples"]["Hi"]):
            x = s["filters"]["群聊"]["words"]
            self.assertIn("maple", x)
            self.assertNotIn("test", x)
            self.assertEqual((x["maple"]["n"], x["maple"]["freq"], x["maple"]["rooms"]), (1, 2, 1))
            self.assertTrue(x["maple"]["inherited"])

    def test_missing_and_empty_chat_types_are_omitted(self):
        rows = [(1, "same-id", "pine", True)]
        result = report({"Hi 单聊": rows, "Hi 群聊": [], "微信单聊": rows})
        self.assertEqual(set(result["samples"]), {"Hi", "微信"})
        for sample in [*result["samples"].values(), result["im_all"]]:
            self.assertEqual(set(sample["filters"]), {"单聊"})
            self.assertEqual(sample["filters"]["单聊"]["rows"], sample["rows"])
        group_only = report({"微信群聊": rows})
        self.assertEqual(set(group_only["samples"]), {"微信"})
        self.assertEqual(set(group_only["im_all"]["filters"]), {"群聊"})


if __name__ == "__main__":
    unittest.main()
