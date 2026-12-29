"""Fictional native events, read permissions and overlap blockers."""
from __future__ import annotations

import sqlite3
import sys
import tempfile
import unittest
from contextlib import closing
from datetime import datetime, timedelta
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import local_inputs as local

sources = local.sources
OWNER, OTHER = sources.digest("owner"), sources.digest("peer")
AT = datetime.fromisoformat("2025-04-02T01:30:00+08:00")


def message(key, words="Ｋite  Harbour", role="user", sender=OWNER, **changes):
    return dict({"id": key, "at": AT.isoformat(), "sender": {"id": sender[:32]}, "role": role,
                 "message_type": "1", "content": [{"type": "text", "text": words}]}, **changes)


def item(subtype, *messages, **metadata):
    return {"kind": "conversation", "subtype": subtype, "visibility": "app", "metadata": metadata,
            "payload": {"messages": messages}, "external_id": "po-" + sources.digest("session")}


def chat(room, kind, *messages):
    result = item("chat.im", *messages)
    result["thread_id"] = sources.digest(room + "/")
    result["payload"]["context_info"] = {"chat_type": kind, "chat_id": room, "topic": ""}
    return result


def turn(key, start, end, confirmed=True):
    data = {"utterance_id": key, "start_ms": start, "end_ms": end, "speaker_label": "a",
            "speaker_status": "confirmed" if confirmed else "pending", "speaker_role_id": "user",
            "speaker_display_name": "user"}
    msg = message(key, at=(AT + timedelta(milliseconds=start)).isoformat(),
                  content=[{"type": "text", "text": "Blue kite"}, {"type": "json", "data": data}])
    msg["sender"] = {"id": "user", "name": "user"}
    return msg


def sql(path, statement):
    with closing(sqlite3.connect(path)) as db:
        db.executescript(statement)


class LocalInputs(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.hi = self.root / "Hi" / OWNER / "Kristal"
        self.voice = self.root / "Sayver" / "example" / "Kristal"
        self.archive = self.root / "archive"
        self.policy = self.root / "PersonOS.sqlite3"
        self.records = {self.hi: [], self.voice: [], self.archive: []}
        for folder in self.records:
            folder.mkdir(parents=True)
            sql(folder / "kristal.db", """
                CREATE TABLE kristal_items(item_id,version,visibility,updated_at,user_id,owner_app_id);
                CREATE TABLE kristal_permissions(permission_id,level,scope,item_ids,updated_at,user_id);
                INSERT INTO kristal_permissions VALUES ('one','read','local','[]',0,'local');
            """)
        (self.root / "Hi" / "connected").write_text(OWNER)
        self.progress = self.hi.parent / "progress.sqlite3"
        sql(self.progress, "CREATE TABLE eligible(chat,topic); INSERT INTO eligible VALUES ('bay',''),('sea','');")
        sql(self.policy, "CREATE TABLE policy(key,value); INSERT INTO policy VALUES ('agents','on');")
        mock = patch.object(sources, "original_items", side_effect=self.records.__getitem__)
        self.reader = mock.start()
        self.addCleanup(mock.stop)

    def read(self):
        return local.read_streams(self.root, self.archive)

    def test_native_sources_authorship_and_conflicting_replays(self):
        mine = message("first")
        self.records[self.hi] = [
            chat("bay", 1, mine, mine, message("peer", "Hello https://example.test", "participant", OTHER),
                 message("conflict"), message("conflict", "alternate"), message("wrong", sender=OTHER),
                 message("unknown", role="participant"), message("hidden", withheld=True),
                 message("pasted", "> copied"), message("sensitive", "password sample"),
                 message("card", message_type=2), message("time", at="2025-04-02T11:30:00")),
            chat("sea", "2", message("group")),
            chat("closed", "2", message("no")),
            dict(chat("other", "2", message("bad")), thread_id=sources.digest("sea/")),
        ]
        streams = self.read()
        self.assertEqual(list(streams), ["Hi 单聊", "Hi 群聊", "AI 输入", "ChatGPT", "Sayver", "Codex", "Claude Code", "DeepSeek Harness", "PersonOS 手记"])
        self.assertCountEqual([(time, text, mine) for time, _, text, mine in streams["Hi 单聊"]],
                              [(AT.timestamp(), "kite harbour", True), (AT.timestamp(), "hello", False)])
        self.assertEqual(len(streams["Hi 群聊"]), 1)
        self.assertNotEqual(streams["Hi 单聊"][0][1], "bay")

    def test_only_eligible_ai_turns_keep_distinct_messages_with_same_text(self):
        self.records[self.archive] = [
            item("agent.session", message("a"), message("a"), message("b"), message("c", role="assistant"),
                 message("wrap", "<environment_context>payload"), message("hidden", withheld=True),
                 message("unsafe", "secret material"), channel="agents", id="session"),
            item("agent.session", message("foreign"), channel="browser", id="session"),
        ]
        self.assertEqual([event[2:] for event in self.read()["AI 输入"]], [("kite harbour", True)] * 2)
        sql(self.policy, "UPDATE policy SET value='off'")
        self.assertEqual(self.read()["AI 输入"], [])
        sql(self.policy, "INSERT INTO policy VALUES ('manual','off')")
        self.reader.reset_mock()
        self.read()
        self.assertNotIn((self.archive,), [call.args for call in self.reader.call_args_list])

    def test_require_policy_store_and_reject_redirected_registry(self):
        target = self.root / "moved.sqlite3"
        self.policy.rename(target)
        self.read()
        self.assertNotIn((self.archive,), [call.args for call in self.reader.call_args_list])
        self.policy.symlink_to(target)
        with self.assertRaises(PermissionError):
            self.read()

    def test_origin_and_journal_body_only(self):
        journal = {"kind": "document", "subtype": "note", "visibility": "app", "occurred_at": AT.isoformat(),
                   "metadata": {"id": "entry", "channel": "manual", "kind": "journal", "note": "annotation"},
                   "external_id": "note", "payload": {"content": [{"type": "text", "text": "Day One"},
                                                                   {"type": "image", "description": "caption"}]}}
        self.records[self.archive] = [
            item("agent.session", message("one", "sail"), channel="agents", source="Codex", id="session"),
            dict(item("agent.session", message("two", "boat"), channel="agents", id="task"),
                 external_id="task", source={"origin": "claude_code"}),
            item("agent.session", message("three", "Codex"), channel="agents", id="session"),
            dict(item("agent.session", message("four", "harbour"), channel="agents",
                      source="DeepSeek Harness", id="harness"), external_id="harness"),
            dict(item("agent.session", message("five", "<agent_message>relay</agent_message>"),
                      channel="agents", source="Codex", id="relay"), external_id="relay"),
            journal, dict(journal, metadata={"id": "other", "channel": "files", "kind": "journal"}),
            dict(journal, withheld=True), dict(journal, visibility="private"),
        ]
        inventory = {}
        streams = local.read_streams(self.root, self.archive, agent_counts=inventory)
        self.assertEqual(inventory["Codex"], {"sessions": 2, "user": 2, "text": 1})
        self.assertEqual(inventory["DeepSeek Harness"]["user"], 1)
        self.assertEqual([event[2] for event in streams["Codex"]], ["sail"])
        self.assertEqual([event[2] for event in streams["Claude Code"]], ["boat"])
        self.assertEqual([event[2] for event in streams["DeepSeek Harness"]], ["harbour"])
        self.assertEqual([event[2] for event in streams["AI 输入"]], ["codex"])
        self.assertEqual([event[2] for event in streams["PersonOS 手记"]], ["day one"])
        sql(self.policy, "INSERT INTO policy VALUES ('local-journal:entry','off')")
        self.assertEqual(self.read()["PersonOS 手记"], [])

    def test_speech_nested_overlaps_cross_recording_blockers_and_touching_endpoints(self):
        first = turn("clear", 10_000, 11_000)
        self.records[self.voice] = [
            item("transcript.ambient", turn("outer", 0, 9000, False), turn("inner", 1000, 1500),
                 turn("nested", 3000, 5000), turn("other", 9000, 10_000), first, first,
                 turn("edit", 12_000, 13_000), turn("edit", 13_000, 14_000), recording_id="one", is_final=True),
            item("transcript.ambient", turn("draft", 8800, 9500), recording_id="two", is_final=False),
        ]
        (sample,) = self.read()["Sayver"]
        self.assertEqual((sample[0], *sample[2:]), (AT.timestamp() + 10, "blue kite", True))

    def test_scope_policy_and_archive_revisions_fail_closed(self):
        for db, statement in [(self.progress, "DELETE FROM eligible WHERE chat='sea'"),
                              (self.archive / "kristal.db", "UPDATE kristal_permissions SET level='none'"),
                              (self.policy, "UPDATE policy SET value='off'")]:
            def read(folder):
                if folder == self.hi:
                    sql(db, statement)
                return []
            self.reader.side_effect = read
            with self.assertRaises(PermissionError):
                self.read()


if __name__ == "__main__":
    unittest.main()
