"""Exercise the incremental activity worker against disposable, synthetic Kristal archives."""
from __future__ import annotations

import json
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import archive
import search_sources
import source_activity as activity
import stories
from story_sources import digest

AT = "2026-04-11T22:00:00+08:00"
PIN = digest("fictional-account")
TEXT = "合成的海蓝色展览场景"


def utterance(key, role="user", sender=PIN[:32], text=TEXT, **extra):
    return dict(id=key, at=AT, role=role, sender={"id": sender}, message_type="1",
                content=[{"type": "text", "text": text}, {"type": "json", "data": extra}])


def original(kind, subtype, external, payload, **values):
    return dict(kind=kind, subtype=subtype, external_id=external, payload=payload,
                schema_version="1.0", kind_version="1", visibility="app", occurred_at=AT, **values)


class SourceActivity(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.support = Path(root.name)
        self.root = self.support / ".kristal"
        self.policy = self.open(self.support / "PersonOS.sqlite3")
        self.policy.executescript("create table policy(key text primary key, value text not null);")

    def open(self, path):
        path.parent.mkdir(parents=True, exist_ok=True)
        db = sqlite3.connect(path)
        self.addCleanup(db.close)
        return db

    def put(self, key, kind, channel, text=TEXT):
        row = dict(id=key, kind=kind, url="", title="合成文件", text=text, source="Sample", created=1776006000,
                   updated=1776006050, attachment="", tags=[], note="", html="", anchor="")
        return archive.request(self.root, dict(op="put", channel=channel, capture=row))["rows"][0]["itemID"]

    def add(self, name, item):
        folder = self.support / name / PIN / "Kristal"
        with archive.Kristal(app=archive.APP, data_dir=folder, storage="sqlite", pipeline="off",
                             llm_provider="mock", log_level="ERROR") as sdk:
            if name == "Hi":
                from vertical_context import ensure_im
                ensure_im(sdk)
            sdk.add(user_id=archive.USER, items=[item])
        return folder

    def hi(self):
        folder = self.support / "Hi" / PIN
        db = self.open(folder / "progress.sqlite3")
        db.executescript("create table eligible(chat,topic); insert into eligible values ('room','');")
        (folder.parent / "connected").write_text(PIN)
        turns = [utterance("first"), utterance("other", "participant", "fictional-peer"),
                 utterance("reply", ref_id="other"), utterance("copied", text="> " + TEXT),
                 utterance("spoof", sender="fictional-peer")]
        thread = digest("room/")
        self.add("Hi", original("conversation", "chat.im", thread + "-0", {"messages": turns},
                                thread_id=thread, source={"origin": "hi"}))
        return db

    def redoc(self):
        folder = self.support / "REDoc" / PIN
        db = self.open(folder / "progress.sqlite3")
        db.executescript("create table eligible(id); insert into eligible values ('document');")
        (folder.parent / "connected").write_text(PIN)
        self.add("REDoc", original("document", "doc", digest("document"),
                                   {"content": [{"type": "text", "text": TEXT}]}, source={"origin": "redoc"}))
        return db

    def sayver(self):
        db = self.open(self.support / "SayverSync/progress.sqlite3")
        db.execute("create table jobs(name text primary key,value text)")
        info = dict(scopes=["transcripts:read"], tools=["read_transcript", "list_days", "read_records"],
                    records=["recordings"])
        with db:
            db.executemany("insert into jobs values(?,?)",
                           [(k, json.dumps(v)) for k, v in dict(account=PIN, disabled=[], mcp_capabilities=info).items()])
        msg = utterance("utterance", is_self=True, start_ms=0, end_ms=1500, utterance_id="utterance")
        self.add("Sayver", original("conversation", "transcript.ambient", "sayver-mcp-fiction",
                                    {"messages": [msg]}, source={"origin": "x.personos.sayver"},
                                    metadata=dict(record_type="transcript", is_final=True)))
        return db

    def sync(self, **kwargs):
        return activity.sync(self.support, self.root, **kwargs)

    def test_three_categories_reuse_and_incremental_replacement(self):
        self.hi()
        self.redoc()
        self.sayver()
        self.put("recording", "audio", "files")
        self.put("document", "file", "files")
        self.put("excluded", "conversation", "agents")
        report = self.sync()
        self.assertEqual(report["status"], "ready")
        stats = report["stats"]
        self.assertEqual([stats[k] for k in ("total", "processed", "chat", "voice", "document")], [5, 5, 1, 2, 2])
        self.assertEqual([stats[k] for k in ("owner", "participant", "quoted", "unknown", "material")], [1, 1, 2, 3, 2])
        with patch.object(search_sources, "_reader", side_effect=AssertionError("Unexpected warm read")):
            self.assertEqual(self.sync()["stats"]["reused"], 5)
        self.put("document", "file", "files", "第二版")
        self.assertEqual(self.sync()["stats"]["processed"], 1)
        cache = self.support / "TiMem/source-activity.sqlite3"
        self.assertFalse(cache.stat().st_mode & 0o077)
        for data in [TEXT, "fictional-peer", "合成文件", "sayver-mcp-fiction", PIN]:
            self.assertNotIn(data.encode(), cache.read_bytes())
        self.assertFalse((self.support / "TiMem/sessions").exists())

    def test_no_reads_after_revocation_and_pause(self):
        chat, docs, voice = self.hi(), self.redoc(), self.sayver()
        self.put("note", "journal", "manual")
        self.assertEqual(self.sync()["stats"]["completed"], 4)
        chat.executescript("delete from eligible")
        docs.executescript("delete from eligible")
        voice.executescript("""update jobs set value='["transcript"]' where name='disabled'""")
        self.policy.executescript("insert into policy values('local-journal:note','off')")
        with patch.object(search_sources, "_reader", side_effect=AssertionError("Revoked source was opened")):
            self.assertEqual(self.sync()["stats"]["removed"], 4)
            self.assertEqual(self.sync()["stats"]["total"], 0)
            self.policy.executescript("delete from policy; insert into policy values('session_memory_paused','on')")
            self.assertEqual(self.sync()["status"], "paused")
        self.policy.executescript("delete from policy")
        self.assertEqual(self.sync()["stats"]["completed"], 1)

    def test_stop_between_batches_when_source_is_disabled(self):
        for i in range(3):
            self.put(f"note{i}", "journal", "manual")
        read = search_sources._read
        calls = []
        def withdraw(*args):
            result = read(*args)
            calls.append(1)
            self.policy.executescript("insert into policy values('manual','off')")
            return result
        with patch.object(search_sources, "BATCH", 1), patch.object(search_sources, "_read", side_effect=withdraw):
            self.assertEqual(self.sync(), {"status": "changed"})
        self.assertEqual(len(calls), 1)
        self.assertEqual(self.sync()["stats"]["total"], 0)

    def test_scope_is_rechecked_before_cached_counts_leave(self):
        self.hi()
        self.assertEqual(self.sync()["stats"]["owner"], 1)
        report = activity._report
        def disconnect(*args):
            result = report(*args)
            (self.support / "Hi/connected").unlink()
            return result
        with patch.object(activity, "_report", side_effect=disconnect):
            self.assertEqual(self.sync(), {"status": "changed"})
        self.assertEqual(self.sync()["stats"]["completed"], 0)

    def test_visibility_loss_and_account_switch(self):
        self.hi()
        self.put("file", "file", "files")
        self.assertEqual(self.sync()["stats"]["completed"], 2)
        (self.support / "Hi/connected").write_text(digest("different-account"))
        local = self.open(self.root / "kristal.db")
        local.executescript("UPDATE kristal_items SET visibility='once'")
        with patch.object(search_sources, "_reader", side_effect=AssertionError("Out of scope")):
            report = self.sync()
        self.assertEqual(report["stats"]["total"], 0)
        self.assertEqual(report["stats"]["removed"], 2)

    def test_hidden_ambiguous_and_quoted_text_never_count_as_owner(self):
        masked = utterance("hidden")
        masked["withheld"] = True
        fake = utterance("fake")
        fake["role"] = "participant"
        quote = utterance("quote", text="小明：" + TEXT)
        turns = [utterance("duplicate"), utterance("duplicate"), masked, quote, fake]
        entry = activity.Entry("Hi", self.support / PIN / "Kristal", "sample", 1, "chat", "v1", "external")
        item = dict(payload={"messages": turns}, owner_app_id="personos", item_id="sample", version=1,
                    visibility="app", external_id="external", source={"origin": "hi"})
        row, = activity._counts(entry, item).values()
        self.assertEqual(row["owner"], 0)
        self.assertEqual(row["quoted"], 1)

    def test_unsafe_support_directory_never_creates_a_cache(self):
        alias = self.support / "alias"
        alias.symlink_to(self.support, target_is_directory=True)
        with self.assertRaises(PermissionError):
            activity.sync(alias, self.root)
        self.assertFalse((self.support / "TiMem").exists())

    def test_reader_does_not_use_unsafe_cached_data(self):
        self.put("file", "file", "files")
        self.assertEqual(self.sync()["status"], "ready")
        path = self.support / "TiMem/source-activity.sqlite3"
        path.chmod(0o644)
        result = stories.dispatch(self.support, self.root, self.support, None, {"action": "source_activity_sync"})
        self.assertEqual(result["status"], "failed")
        self.assertNotIn("stats", result)
        self.assertNotIn(str(self.support), json.dumps(result))

    def test_kristal_deny_purges_old_counts_without_a_connector_change(self):
        from kristal.domain.models import PermissionRecord

        self.hi()
        self.assertEqual(self.sync()["stats"]["owner"], 1)
        folder = self.support / "Hi" / PIN / "Kristal"
        with archive.Kristal(app=archive.APP, data_dir=folder, storage="sqlite", pipeline="off",
                             llm_provider="mock", log_level="ERROR") as sdk:
            key = sdk.items(archive.USER, include_payload=False)["items"][0]["item_id"]
            grant = PermissionRecord("grant", sdk.account_domain, archive.USER, archive.APP, archive.APP,
                                     "deny", "user", AT, item_ids=[key])
            sdk.services.ctx.permissions.save(grant)
        with patch.object(search_sources, "_reader", side_effect=AssertionError("Denied read")):
            stats = self.sync()["stats"]
        self.assertEqual((stats["removed"], stats["completed"], stats["owner"]), (1, 0, 0))

    def test_large_history_is_bounded_and_never_opens_agent_sessions(self):
        archive.request(self.root, {"op": "page"})
        with archive.Kristal(app=archive.APP, data_dir=self.root, storage="sqlite", pipeline="off",
                             llm_provider="mock", log_level="ERROR") as sdk:
            for start in range(0, 1050, 50):
                batch = []
                for offset in range(start, start + 50):
                    is_agent = offset % 2 == 0
                    capture = dict(id=f"sample-{offset}", kind="conversation" if is_agent else "journal",
                                   url="", title="Example", text=TEXT, source="Example", created=1776006000,
                                   updated=1776006050, attachment="", tags=[], note="", html="", anchor="")
                    batch.append(archive.build(sdk, dict(channel="agents" if is_agent else "manual", capture=capture), None))
                sdk.add(user_id=archive.USER, items=batch)
        read = search_sources._read
        calls = []
        def inspect(*args):
            rows = read(*args)
            calls.extend((row["item_id"], row["metadata"]["channel"]) for row in rows)
            return rows
        with patch.object(search_sources, "_read", side_effect=inspect), patch.object(
                search_sources.session_readings, "snapshot", side_effect=AssertionError("Touched AI readings")):
            stats = self.sync()["stats"]
            self.assertEqual((stats["total"], stats["completed"], stats["pending"]), (525, 64, 461))
            for _ in range(8):
                stats = self.sync()["stats"]
            self.assertEqual((stats["completed"], stats["pending"]), (525, 0))
            self.assertEqual(self.sync()["stats"]["reused"], 525)
        self.assertEqual(len(calls), 525)
        self.assertEqual(len(set(calls)), 525)
        self.assertEqual({channel for _, channel in calls}, {"manual"})

    def test_backfill_only_reads_requested_batch(self):
        for i in range(3):
            self.put(f"note{i}", "journal", "manual")
        for pending in (2, 1, 0):
            report = self.sync(limit=1)
            self.assertEqual(report["status"], "partial" if pending else "ready")
            self.assertEqual(report["stats"]["pending"], pending)
            self.assertEqual(report["stats"]["processed"], 1)
        with patch.object(search_sources, "_reader", side_effect=AssertionError("Status read a source")):
            result = stories.dispatch(self.support, self.root, self.support, None, {"action": "source_activity"})
        self.assertEqual(result["stats"]["completed"], 3)


if __name__ == "__main__":
    unittest.main()
