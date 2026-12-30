"""Natural English questions must locate verifiable spans in the local reader."""
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Mac/Kristal"))

from local_passages import PassageQuery


class EnglishQuestionTests(unittest.TestCase):
    def test_heading_disambiguates_but_only_body_supplies_offsets(self):
        q = PassageQuery("Where is the Northwind pickup?")
        body = "🚲 Collect the cards at the PICKUP desk next to reception."
        hit = q.locate(body, "NORTHWIND")
        self.assertIsNotNone(hit)
        self.assertEqual(body[hit[1]:hit[2]], "PICKUP")
        self.assertIsNone(q.locate(body, "Westwind"))
        self.assertIsNone(q.locate("No information", "Northwind pickup"))
        self.assertIsNone(q.locate("Northwind's pickuptruck is missing."))

    def test_codes_boundaries_and_literal_keywords(self):
        q = PassageQuery("Who approved the AX-72 budget?")
        self.assertTrue(q.locate("The AX-72 budget was approved by Mira."))
        for other in ["AX-720", "PAX-72", "AX-72-1", "AX-72b"]:
            self.assertIsNone(q.locate(f"The {other} budget was approved by Mira."))
        self.assertIsNone(PassageQuery("Orchid release notes").locate("Orchid release"))
        self.assertIsNone(PassageQuery("What was it?").locate("It was there."))

    def test_history_and_current(self):
        self.assertTrue(PassageQuery("Which draft was the original Orion budget?").question.history)
        self.assertTrue(PassageQuery("What is the latest Orion budget").question.current)
        self.assertIsNone(PassageQuery("latest Orion budget").question)
        self.assertIsNone(PassageQuery("Whatever the time").question)

    def test_repetition_and_long_text_require_a_single_real_passage(self):
        q = PassageQuery("Where did we store the Willow speakers?")
        long = "Willow " + "filler " * 50
        text = long + "Willow speakers are in the rear hall."
        hit = q.locate(text)
        self.assertTrue(hit)
        self.assertEqual(text[hit[1]:hit[2]], "Willow speakers")
        self.assertIsNone(q.locate(long + "speakers alone."))


if __name__ == "__main__":
    unittest.main()
