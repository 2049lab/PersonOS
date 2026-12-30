"""Synthetic acceptance checks for scope, sensitivity and date windows."""
import unittest
from datetime import datetime

if __package__:
    from . import run
else:
    import run


class ExploreTests(unittest.TestCase):
    def report(self, rows, kind="prompt", structural=None):
        return run.one(kind, rows, [], type("API", (), {"contrast": None}), structural)

    def test_common_labels_use_clean_text_for_every_agent(self):
        rows = [(1, "a", "check this", True), (2, "a", "why?", True)]
        raw = [(1, "a", "check this https://example.org/?retry=1", True), (2, "a", "why? main.swift", True)]
        agent = self.report(rows, "agent", raw)["tags"]
        shared = self.report(rows)["tags"]
        self.assertEqual(agent[3:], shared)
        self.assertEqual(agent[1]["hits"], 1)

    def test_local_terms_have_no_cross_session_rank(self):
        rows = [(86400*i, "one", "orchard " + str(i), True) for i in range(10)]
        r = self.report(rows)
        self.assertNotIn("orchard", r["words"])
        self.assertEqual(r["local"][0]["word"], "orchard")
        self.assertEqual(r["local"][0]["rooms"], 1)
        self.assertFalse(self.report(rows[:2])["local"])

    def test_blank_windows_and_ties(self):
        rows = [(86400*i, str(i%4), "pine maple", True) for i in range(10)]
        x = self.report(rows)
        self.assertIsNone(x["words"]["pine"]["burst"])
        self.assertAlmostEqual(x["words"]["pine"]["rank"], 0.5)
        self.assertAlmostEqual(x["words"]["maple"]["rank"], 0.5)
        self.assertEqual(x, self.report(list(reversed(rows))))

    def test_peak_accounts_for_exposure(self):
        # First week has more hits but lower share. Only observed records form the denominator.
        rows = []
        for i in range(28):
            day = datetime(2024, 1, i + 1, 12).timestamp()
            n = 100 if i < 7 else 10
            for j in range(n):
                here = j < (13 if i < 7 else 9 if i < 14 else 1)
                rows.append((day+j, str(j%7), "pine" if here else "maple", True))
        result = self.report(rows)
        b = result["words"]["pine"]["burst"]
        self.assertEqual((b["from"], b["hits"], b["total"]), ("2024-01-08",63,70))
        self.assertEqual((b["other"],b["outside"]), (105,840))
        self.assertEqual(sum(r["n"] for r in result["weeks"]), len(rows))

    def test_repeated_copy_does_not_fill_local_terms(self):
        rows = [(i, "a", "orchard", True) for i in range(20)]
        self.assertFalse(self.report(rows)["local"])
