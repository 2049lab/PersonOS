from __future__ import annotations

import unittest

from scenes import Event, MINUTE, propose


def event(key: str, start: int, end: int, day: str = "2026-06-01") -> Event:
    return Event(key, day, start * MINUTE, end * MINUTE, key, "同一个评审")


class SceneTest(unittest.TestCase):
    def test_overlapping_sources_do_not_open_false_gap(self):
        items = [event("a", 1, 18),event("b", 2, 3),event("c", 17, 20)]
        self.assertEqual(propose(items[::-1],gap_minutes=6),[items])

    def test_breaks_are_review_boundaries(self):
        items = [event("a", 1, 2),event("b", 42, 44),event("c",45,48,"2026-06-02")]
        self.assertEqual(propose(items),[[x] for x in items])

    def test_every_event_survives_once(self):
        items = [event(str(i),i,i+1) for i in range(140)]
        self.assertEqual([r for group in propose(items) for r in group],items)
        self.assertEqual(propose([]),[])
        with self.assertRaises(ValueError):
            propose(items+[items[0]])
        with self.assertRaises(ValueError):
            propose([event("bad",2,1)])
