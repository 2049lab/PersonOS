"""Offline checks for material comparison with fictional, caller-supplied records."""
from datetime import datetime
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
from story_index import source
from story_references import ReferenceQuery, references


WHEN = "2025-06-12T11:00:00+08:00"
LATER = "2025-06-12T12:00:00+08:00"
AT = datetime.fromisoformat(WHEN).timestamp()
WORDS = "Aurora 的离线地图可以在渡轮上查看。"


def document(key, library="REDoc", subtype="doc", text=WORDS, at=WHEN):
    return dict(external=f"indexed-{key}", sub=subtype, text=text, at=at, turns=[],
                origin=dict(library=library, item=key, title="Aurora 的离线地图",
                            subtype=subtype, version=1, original=None))


def transcript(key, library, *texts):
    row = document(key, library, "transcript.ambient", "")
    row["turns"] = [dict(id=str(i), role="participant", text=text, at=WHEN) for i, text in enumerate(texts)]
    return row


class Material(unittest.TestCase):
    def test_short_exact_excerpt_and_half_open_turn_dates(self):
        recording = transcript("a", "Sayver", "🌊" * 8100, WORDS, WORDS)
        recording["turns"][-1]["at"] = LATER
        meeting = transcript("b", "Feishu", WORDS)
        # The session itself can begin before the matching speaker turn.
        meeting["at"] = "2025-06-11T10:00:00+08:00"
        query = ReferenceQuery(("aurora", "离线地图"), start=AT, end=AT + 3600)
        hits = references(iter([recording, meeting, document("c")]), {"route": query})["route"]
        self.assertEqual({h["kind"] for h in hits}, {"Sayver", "Feishu", "REDoc"})
        hit = next(h for h in hits if h["kind"] == "Sayver")
        self.assertEqual((hit["source"], hit["offset"], hit["at"]), ("indexed-a", 1, AT))
        body = source(recording)[4]
        self.assertEqual(body[hit["start"]:hit["start"] + len(hit["quote"])], WORDS)
        self.assertEqual(hit["start"], body.index(WORDS))

    def test_evidence_must_not_be_assembled(self):
        bad_turn = transcript("bad-clock", "Sayver", WORDS)
        bad_turn["turns"][0]["at"] = None
        records = [
            bad_turn,
            transcript("split", "Sayver", "Aurora 的计划", "离线地图"),
            document("long", text="Aurora" + "山" * 180 + "离线地图"),
            document("empty", text=""),
            document("missing", at=None),
            document("naive", at="2025-06-12T10:00:00"),
            document("hi", "Hi", "chat.im"),
            document("session", "PersonOS", "agent.session"),
            document("agent", "Sayver", "agent.session"),
            dict(document("mislabelled", "Sayver"), sub="agent.session"),
            document("other", "records"),
        ]
        query = ReferenceQuery(("Aurora", "离线地图"))
        self.assertEqual(references(records, {"q": query}), {"q": []})
        for phrases in [("Aurora",), ("Aurora", "AURORA"), ("离线", "离线地图")]:
            with self.subTest(phrases=phrases), self.assertRaises(ValueError):
                ReferenceQuery(phrases)

    def test_media_and_web_are_explicit_and_fail_closed(self):
        image = document("image", "image", "image", "   " + WORDS)
        image["origin"].update(clock="exif_with_offset", frame=None, original="media-image")
        image["details"] = dict(readable=True, labels=["Harbor"])
        video = document("video", "video", "video")
        video["origin"].update(clock="quicktime_with_offset", frame=2.5, original="media-video")
        video["details"] = image["details"]
        bad_clock = dict(image, external="guess", origin=dict(image["origin"], clock="file_created"))
        clip = document("page", "PersonOS", "doc", WORDS + "\nHarbor")
        clip["origin"]["channel"] = "browser"
        page = dict(clip, external="web", reference_kind="page", reference_text=WORDS)
        ai = dict(page, external="assistant", reference_kind="conversation")
        items = [image, video, bad_clock, clip, page, ai]
        optional = ("browser", "image", "video")
        result = references(items, {
            "default": ReferenceQuery(("Aurora", "离线")),
            "optional": ReferenceQuery(("Aurora", "离线"), sources=optional),
            "annotation": ReferenceQuery(("Aurora", "Harbor"), sources=optional),
        })
        self.assertFalse(result["default"])
        self.assertFalse(result["annotation"])
        self.assertEqual({h["source"] for h in result["optional"]}, {"web", "indexed-image", "indexed-video"})
        for row in (page, image, video):
            hit = next(h for h in result["optional"] if h["source"] == row["external"])
            _, name, _, _, body, *_ = source(row)
            self.assertEqual((hit["name"], hit["start"]), (name, body.index(WORDS)))
        self.assertEqual(next(h["frame"] for h in result["optional"] if h["kind"] == "video"), 2.5)

    def test_one_pass_multiple_questions_and_stable_limit(self):
        def records():
            for index in range(10_000):
                if index % 2500 == 0:
                    yield document(index, text="🌏" * 500 + WORDS + "渡轮。" * 500, at=LATER if index else WHEN)
                else:
                    yield document(index, text="没有目标短语的虚构记录。")

        answers = references(records(), {
            "new": ReferenceQuery(("离线", "Aurora", "渡轮"), window=36, limit=2),
            "old": ReferenceQuery(("渡轮", "地图"), end=AT + 3600),
            "other": ReferenceQuery(("渡轮", "地图"), sources=("Feishu",)),
        })
        self.assertEqual(len(answers["new"]), 2)
        for hit in answers["new"]:
            self.assertEqual(hit["at"], AT + 3600)
            self.assertIn("Aurora", hit["quote"])
            self.assertIn("渡轮", hit["quote"])
            self.assertLessEqual(len(hit["quote"]), 36)
        self.assertEqual([hit["source"] for hit in answers["old"]], ["indexed-0"])
        self.assertFalse(answers["other"])


if __name__ == "__main__":
    unittest.main()
