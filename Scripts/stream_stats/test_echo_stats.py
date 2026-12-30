"""Only synthetic messages. No stores, adapters or LLMs are used."""
import json
import unittest
from datetime import datetime
from unittest.mock import patch

if __package__:
    from . import echo_stats as echo
else:
    import echo_stats as echo


class EchoTests(unittest.TestCase):
    def test_distinct_text_reuse_is_not_the_number_of_extra_occurrences(self):
        midnight = datetime(2025, 1, 2).timestamp()
        rows = [(midnight - 1, "private-a", "Ｈｅｌｌｏ", True), (midnight, "private-a", "hello ", True),
                (midnight + 1, "private-a", "HELLO", True), (midnight + 2, "private-a", "some   words", True),
                (midnight + 3, "private-b", "some\nwords", True), (midnight + 4, "private-c", "new", True),
                (midnight + 5, "private-b", "hello", False), (midnight + 6, "private-c", "  ", True)]
        result = echo.mine(rows)
        self.assertEqual(result, echo.mine(reversed(rows)))
        self.assertEqual((result["n"], result["unique"], result["repeats"], result["rate"]), (6, 3, 3, .5))
        self.assertEqual((result["repeated"], result["cross_days"], result["cross_rooms"]), (2, 1, 1))
        self.assertEqual([b["n"] for b in result["bins"]], [4, 2, 0, 0])
        self.assertEqual([b["unique"] for b in result["bins"]], [2, 1, 0, 0])
        encoded = json.dumps(result, ensure_ascii=False, allow_nan=False)
        for private in ("private-a", "hello", "some", str(int(midnight)), "2025-01"):
            self.assertNotIn(private, encoded)

    def test_lengths_and_empty_sample(self):
        result = echo.mine([(0, "test", "x" * length, True) for length in (1, 5, 6, 19, 20, 79, 80)])
        self.assertEqual([b["n"] for b in result["bins"]], [2, 2, 2, 1])
        self.assertEqual(result["near"]["eligible"], 3)
        result = echo.mine([(0, "test", "other person's text", False)])
        self.assertIsNone(result["rate"])
        self.assertTrue(all(b["rate"] is None for b in result["bins"]))
        self.assertEqual(result["near"]["possible"], 0)
        with self.assertRaises(ValueError):
            echo.mine([(0, "test", "unverified", "yes")])

    def test_near_compares_unique_long_texts_only(self):
        sentence = "Cloud forests shelter a variety of giant tropical ferns and orchids."
        texts = [sentence, sentence.upper(), sentence + "!", "江河湖泊沿海岸蜿蜒出发，山谷和海滩上有寻常的石头。", "tiny"]
        rows = [(i, "a", t, True) for i, t in enumerate(texts)]
        near = echo.mine(rows)["near"]
        self.assertEqual([near[k] for k in ("eligible", "selected", "possible", "compared", "count", "matched")],
                         [3, 3, 3, 3, 1, 2])
        self.assertEqual(echo.mine([(0, "c", "x" * 513, True)])["near"]["truncated"], 1)

    def test_bounds_do_not_depend_on_message_order(self):
        rows = [(1, "x", f"#{i:05d} common shared words with small edits", True) for i in range(5001)]
        result = echo.mine(rows)
        self.assertEqual(result, echo.mine(reversed(rows)))
        r = result["near"]
        self.assertEqual((r["eligible"], r["selected"], r["possible"]), (5001, 5000, 5000 * 4999 // 2))
        self.assertLessEqual(r["compared"], r["selected"] * r["anchors"] * r["bucket"])
        self.assertGreater(r["count"], 0)
        self.assertLessEqual(r["count"], r["compared"])

    def test_lower_bound_rejects_only_impossible_matches(self):
        rows = [(1, "test", f"shared opening then distinct words {i:04d}" + str(i) * 5, True)
                for i in range(225)]
        result = echo.mine(rows)["near"]
        with patch.object(echo, "_popcount", return_value=0):
            brute = echo.mine(rows)["near"]
        self.assertGreater(result.pop("pruned"), 0)
        self.assertEqual(brute.pop("pruned"), 0)
        self.assertEqual(result, brute)


if __name__ == "__main__":
    unittest.main()
