"""Fictional inputs exercise ownership, exact quote offsets and source withdrawal offline."""
from collections import Counter
from contextlib import closing
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import story_index
import story_sources as sources


AT = "2025-02-03T17:02:04.123456+08:00"
QUOTE = "🌊 我想给海边的孩子\n做一本图册。"


def message(key, text=QUOTE, role="user", **fields):
    return dict(dict(id=key, role=role, at=AT, content=[dict(type="text", text=text)]), **fields)


def session(*messages, subtype="agent.session", channel="agents", **extra):
    return dict(item_id="sample", external_id="session", version=1, occurred_at="2025-01-01T00:00:00+08:00",
                kind="conversation", subtype=subtype, metadata=dict(kind="conversation", id="s1", channel=channel),
                payload=dict(title="Field notes", messages=messages), **extra)


def journal(**metadata):
    return dict(item_id="notes", external_id="journal", version=1, occurred_at=AT, kind="document", subtype="note",
                metadata=dict(dict(id="n1", kind="journal", channel="manual", note="Annotation"), **metadata),
                payload=dict(title="Title", content=[dict(type="text", text=QUOTE),
                                                     dict(type="image", description="Photo description")]))


class Authorship(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.archive = self.root / "archive"
        self.items = {}

    def read(self, *local):
        self.items[self.archive] = local
        with patch.object(sources, "original_items", side_effect=lambda path: self.items.get(path, [])):
            return list(sources.inputs(self.root, self.archive, Counter()))

    def test_hi_connected_sender_and_exact_position(self):
        account = sources.digest("example")
        folder = self.root / "Hi" / account
        folder.mkdir(parents=True)
        connected = folder.parent / "connected"
        connected.write_text(account)
        with closing(sqlite3.connect(folder / "progress.sqlite3")) as db:
            db.executescript("CREATE TABLE eligible(chat,topic); INSERT INTO eligible VALUES ('room','topic');")
            owner = dict(id=account[:32], name="River")
            other = dict(id="x" * 32, name="River")
            item = session(
                message("participant", role="participant", sender=owner),
                message("spoof", sender=other), message("no-sender"),
                message("hidden", sender=owner, withheld=True), message("card", sender=owner, message_type="card"),
                message("file", "[文件]summary.md", sender=owner),
                message("mine", sender=owner, message_type="1"),
                subtype="chat.im", thread_id=sources.digest("room/topic"),
            )
            item["payload"]["context_info"] = dict(chat_type="2")
            item["payload"]["messages"][-1]["content"].append(dict(type="json", data=dict(seq="9")))
            self.items[folder / "Kristal"] = [item]
            row, = self.read()
            self.assertEqual(row["phone_speakers"], {0: "River"})
            self.assertEqual(row["sub"], "chat.im")
            self.assertEqual(len({t["id"] for t in row["turns"]}), 6)
            from stories import material
            [item] = material(row)
            messages = item["payload"]["messages"]
            self.assertEqual(messages[1]["role"], "participant")
            self.assertEqual(messages[-1]["role"], "user")
            self.assertEqual(messages[-1]["id"], sources.digest("Hi/message/mine"))
            self.assertNotIn("River", str(item))
            self.assertNotIn(account[:32], str(item))
            self.assertEqual(row["owner_turns"], [dict(id="mine", at=AT, text=QUOTE, start=row["text"].rindex(QUOTE))])
            connected.write_text(sources.digest("someone-else"))
            self.assertEqual(self.read(), [])
            connected.write_text(account)
            db.executescript("DELETE FROM eligible")
            self.assertEqual(self.read(), [])

    def test_agent_turns_keep_ids_clocks_whitespace_and_unicode_offsets(self):
        text = "  " + QUOTE + "\n"
        row, = self.read(session(
            message("a", role="assistant"), message("sys", role="system"), message("b", role="tool"),
            message("one", text), message("two", QUOTE + "\n[文件：notes.md]\n[2 张图片]"),
        ))
        body = story_index.source(row)[4]
        self.assertEqual([t["id"] for t in row["turns"]], ["a", "one", "two"])
        self.assertEqual(row["owner_turns"], [
            dict(id="one", at=AT, text=text, start=body.index(text, body.index("  user  "))),
            dict(id="two", at=AT, text=QUOTE, start=body.rindex(QUOTE)),
        ])

    def test_unverified_or_generated_words_have_no_author(self):
        wrappers = ["# AGENTS.md instructions for /example", " <environment_context>…", "<system-reminder>",
                    "<permissions instructions>", "<INSTRUCTIONS>", "<subagent_notification>", "<agent_message>",
                    "# Files mentioned by the user:", "<command-name>", "[图片]", "[文件：sample.txt]"]
        row, = self.read(session(
            *(message(str(i), text) for i, text in enumerate(wrappers)),
            message("bad", at="not-a-clock"), message("no-zone", at="2025-01-01"), message(""),
            message("private", withheld=True), message("hidden", content=[dict(text=QUOTE, withheld=True)]),
            message("image", content=[dict(type="image", description=QUOTE)]),
            message("ambiguous", content=[dict(text=QUOTE), dict(text="other")]),
        ))
        self.assertFalse(row["owner_turns"])

    def test_journal_credits_only_written_body_and_withdraws(self):
        item = journal()
        row, = self.read(item)
        self.assertEqual(row["text"], QUOTE + "\nPhoto description\nAnnotation")
        self.assertEqual(row["owner_turns"], [dict(id="n1", at=AT, text=QUOTE, start=0)])
        with closing(sqlite3.connect(self.root / "PersonOS.sqlite3")) as db:
            db.executescript("""
                CREATE TABLE policy(key,value);
                INSERT INTO policy VALUES ('agents','off'),('local-journal:n1','off');
            """)
            self.assertEqual(self.read(item, session(message("t1"))), [])

    def test_knowledge_purpose_requires_a_document_and_import_evidence(self):
        same = dict(journal(), subtype="doc", external_id="knowledge-example")
        marked = dict(same, metadata=dict(same["metadata"], purpose="knowledge_base"))
        for library, item in (("knowledge", same), ("PersonOS", marked)):
            with self.subTest(library=library), patch.object(sources, "libraries", return_value=[
                (library, self.archive, None)
            ]):
                row, = self.read(item)
                self.assertEqual(row["origin"].get("purpose"), "knowledge_base")
                self.assertEqual(row["origin"]["library"], library)
                self.assertEqual(row["sub"], "doc")
                self.assertEqual(row["owner_turns"], [])
                self.assertIn(QUOTE, row["text"])
                if library == "knowledge":
                    self.assertEqual(row["origin"]["original"], "knowledge:example")

        for library in ("REDoc", "course", "PersonOS"):
            with self.subTest(library=library), patch.object(sources, "libraries", return_value=[
                (library, self.archive, None)
            ]):
                row, = self.read(same)
                self.assertNotIn("purpose", row["origin"])
                self.assertEqual(row["owner_turns"], [])
        note, = self.read(journal(purpose="knowledge_base"))
        self.assertNotIn("purpose", note["origin"])
        self.assertEqual(note["owner_turns"][0]["text"], QUOTE)

    def test_transcript_user_label_and_other_imports_do_not_establish_identity(self):
        for library in ("Sayver", "Feishu", "records"):
            with self.subTest(library=library), patch.object(sources, "libraries", return_value=[
                (library, self.archive, None)
            ]):
                transcript = session(message("x", sender=dict(name="我")), subtype="transcript.ambient")
                rows = self.read(dict(transcript, external_id="transcript"),
                                 journal(), session(message("y")))
                self.assertEqual([row["owner_turns"] for row in rows], [[], [], []])
        rows = self.read(session(message("z"), channel="browser"), journal(channel="files"),
                         journal(kind="clip"), session(message("u"), subtype="transcript.ambient"))
        self.assertEqual([row["owner_turns"] for row in rows], [[], [], [], []])


if __name__ == "__main__":
    unittest.main()
