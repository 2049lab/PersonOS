"""Exercise the shared source snapshot against disposable Kristal archives."""

from __future__ import annotations

import json
import os
import subprocess
import sqlite3
import sys
import tempfile
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import archive
import search_sources as sources


def capture(key, **overrides):
    return dict(dict(id=key, kind="journal", url="", title="Test", text="Sample", source="Notes",
                     created=1780201012.7, updated=1780201013.2, attachment="", tags=["sample"],
                     note="", html="", anchor=""), **overrides)


class Sources(unittest.TestCase):
    def setUp(self):
        from loguru import logger

        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.addCleanup(logger.remove)
        self.support = Path(temp.name) / "support"
        self.support.mkdir()
        self.root = Path(temp.name) / "archive"
        self.policy = sqlite3.connect(self.support / "PersonOS.sqlite3")
        self.addCleanup(self.policy.close)
        self.policy.executescript("""
            pragma journal_mode=WAL;
            create table policy(key text primary key,value text not null);
            create table audit(item text);
        """)

    def put(self, key, channel="manual", **kwargs):
        return archive.request(self.root, dict(op="put", channel=channel, capture=capture(key, **kwargs)))["rows"][0]["itemID"]

    def snapshot(self, **kwargs):
        return sources.snapshot(self.support, self.root, **kwargs)

    def stamp(self, **kwargs):
        return sources.stamp(self.support, self.root, **kwargs)

    def sdk(self):
        return archive.Kristal(app=archive.APP, data_dir=self.root, storage="sqlite",
                               pipeline="off", llm_provider="mock", log_level="ERROR")

    def test_not_installed_returns_stable_empty_without_creating_archive(self):
        first = self.snapshot()
        self.assertEqual(self.stamp(), first.stamp)
        self.assertEqual(first.items, {})
        self.assertEqual(list(first.documents([])), [])
        self.assertFalse(self.root.exists())

    def test_older_database_without_pending_deletion_column(self):
        item = self.put("legacy")
        with sqlite3.connect(self.root / "kristal.db") as db:
            db.execute("alter table kristal_items drop column deleted_ms")
        db.close()
        current = self.snapshot()
        self.assertEqual(set(current.items), {item})
        doc, = current.documents([item])
        self.assertEqual(doc["chunks"][0]["text"], "Sample")
        self.assertEqual(self.stamp(), current.stamp)

    def test_more_than_1024_originals_and_no_warm_payload_reads(self):
        archive.request(self.root, dict(op="page"))
        with self.sdk() as k:
            for start in range(0, 1050, 50):
                batch = [archive.build(k, dict(channel="manual", capture=capture(str(i))), None)
                         for i in range(start, start+50)]
                k.add(user_id=archive.USER, items=batch)
        current = self.snapshot(readings=False)
        self.assertEqual(len(current.items), 1050)
        def collect():
            return {doc["id"] for doc in current.documents(current.items)}

        with ThreadPoolExecutor(max_workers=1) as pool:
            background = pool.submit(collect)
            # SDK audit writes and lease renewals must not look like withdrawals
            # to a concurrent desktop reader.
            for _ in range(12):
                self.assertEqual(self.stamp(readings=False), current.stamp)
                if background.done():
                    break
                time.sleep(0.01)
            self.assertEqual(background.result(timeout=30), {str(i) for i in range(1050)})
        with patch.object(sources, "build_runtime", side_effect=AssertionError("No warm SDK reads")):
            self.assertEqual(self.stamp(readings=False), current.stamp)
            self.assertEqual(self.snapshot(readings=False).items, current.items)
            self.assertEqual(list(current.documents([])), [])

    def test_denials_withdraw_even_if_no_archive_writer_changed_the_revision(self):
        from kristal.domain.models import PermissionRecord

        a = self.put("a")
        b = self.put("b")
        initial = self.snapshot()
        with self.sdk() as k:
            grant = PermissionRecord("grant", k.account_domain, archive.USER, archive.APP, archive.APP,
                                     "deny", "user", archive.stamp(1780201111), item_ids=[a])
            k.services.ctx.permissions.save(grant)
        self.assertEqual(set(self.snapshot().items), {b})
        self.assertNotEqual(self.stamp(), initial.stamp)
        with self.assertRaises(sources.RevisionChanged):
            list(initial.documents([a]))
        with self.sdk() as k:
            grant.level = "once"
            grant.item_ids = [b]
            k.services.ctx.permissions.save(grant)
        self.assertEqual(set(self.snapshot().items), {a})
        with self.sdk() as k:
            grant.level = "app"
            k.services.ctx.permissions.save(grant)
        self.assertEqual(set(self.snapshot().items), {a, b})
        with sqlite3.connect(self.root / "kristal.db") as db:
            db.execute("update kristal_items set deleted_ms=1 where item_id=?", (b,))
        db.close()
        self.assertEqual(set(self.snapshot().items), {a})

    def test_l2_is_bound_to_the_authorized_item_and_version(self):
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        from test_session_memory import Model, worker

        route = self.support / "Runtime/session-memory/release.fixture/Scripts/session_memory/route.json"
        route.parent.mkdir(parents=True)
        (route.parents[3] / "current").symlink_to(route.parents[2])
        route.write_text(json.dumps(dict(model="fictional", endpoint="a"*64)))
        route.chmod(0o600)
        turns = [dict(role="user", text="合成 Cedarleaf 信息", at=1780201012)]
        a = self.put("a", channel="agents", source="Codex", kind="conversation",
                     text="我\n" + turns[0]["text"], turns=turns)
        b = self.put("b")
        initial = self.snapshot()
        with self.sdk() as k:
            original = archive.existing(k, "a")
        scope = worker.state(self.support, self.root)
        model = "fictional/" + "a"*64
        db = worker.open_db(self.support / "TiMem/sessions")
        self.addCleanup(db.close)
        jobs = worker.reconcile(db, [original], scope.devices, worker.digest([scope.stamp, model]), model,
                                lambda: True, access=scope.access)
        self.assertTrue(worker.finish(db, jobs[0], Model(), lambda: True))
        current = self.snapshot()
        self.assertEqual(current.items[b], initial.items[b])
        self.assertNotEqual(current.items[a], initial.items[a])
        self.assertEqual(current.readings[a]["key"], "a")
        generation = sources.session_readings._generation
        def changing(*args):
            return (*generation(*args), object())
        with patch.object(sources.session_readings, "_generation", changing):
            with self.assertRaises(sources.RevisionChanged):
                self.snapshot()
        doc, = current.documents([a])
        self.assertEqual(doc["reading"], current.readings[a])
        self.assertEqual(self.snapshot(readings=False).items, initial.items)
        with self.policy:
            self.policy.execute("insert into policy values('agents','off')")
        self.assertFalse(self.snapshot().readings)
        self.assertNotIn(a, self.snapshot().items)

    def test_processes_share_the_same_stamp_and_ignore_external_storage_settings(self):
        item = self.put("one")
        current = self.snapshot()
        child = """
import sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import search_sources
print(search_sources.stamp(Path(sys.argv[2]), Path(sys.argv[3])))
"""
        value = subprocess.check_output(
            [sys.executable, "-IB", "-c", child, str(Path(sources.__file__).parent),
             str(self.support), str(self.root)], text=True, timeout=15, env={"HOME": str(self.support)}
        )
        self.assertEqual(current.stamp, value.strip())
        other = self.support / "must-not-be-created.sqlite3"
        with patch.dict(os.environ, {"KRISTAL_SQLITE_PATH": str(other)}):
            doc, = current.documents([item])
        self.assertFalse(other.exists())
        self.assertEqual(doc["id"], "one")

    def test_browser_text_keeps_native_turns_and_ignores_html(self):
        turns = [dict(role="user", text="Question"), dict(role="assistant", text="Answer")]
        item = self.put("clip", channel="browser", kind="conversation", source="Example",
                        turns=turns, text="我\nQuestion\n\nExample\nAnswer", html="<script>omitted</script>")
        doc, = self.snapshot().documents([item])
        self.assertEqual([c["text"] for c in doc["chunks"]], ["Question", "Answer"])
        self.assertTrue(all(c["message"] is None and c["at"] is None for c in doc["chunks"]))
        self.assertNotIn("omitted", str(doc))

    def test_revoke_between_delivered_documents(self):
        keys = [self.put("a"), self.put("b")]
        documents = self.snapshot().documents(keys)
        self.assertEqual(next(documents)["id"], "a")
        with self.policy:
            self.policy.execute("insert into policy values ('manual','off')")
        with self.assertRaises(sources.RevisionChanged):
            next(documents)

    def test_noop_sync_does_not_change_content_stamp(self):
        first = self.put("a")
        version = self.stamp()
        self.assertEqual(first, self.put("a"))
        self.assertEqual(self.stamp(), version)

    def test_visible_messages_do_not_expand_withheld_turns(self):
        archive.request(self.root, dict(op="page"))
        with self.sdk() as k:
            turns = [dict(role="user", text="Visible", at=1780201012),
                     dict(role="assistant", text="Withheld", at=1780201013)]
            row = capture("session", source="Codex", kind="conversation", turns=turns,
                          text="我\nVisible\n\nCodex\nWithheld")
            item = archive.build(k, dict(channel="agents", capture=row), None)
            item["payload"]["messages"][1]["visibility"] = "once"
            result, = k.add(user_id=archive.USER, items=[item])
            self.assertEqual(result["status"], "accepted")
        current = self.snapshot()
        doc, = current.documents(current.items)
        self.assertEqual([x["text"] for x in doc["chunks"]], ["Visible"])

    def test_original_window_offsets_preserve_untrimmed_message_coordinates(self):
        sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts/session_memory"))
        import search_index

        body = "  \n\t" + ("雨🌦️e\u0301" * 356) + "  "
        turns = [dict(role="user", text=body, at=1780201012)]
        key = self.put("space", channel="agents", source="Codex", kind="conversation",
                       text="我\n" + body, turns=turns)
        view = self.snapshot()
        raw = {}
        doc, = search_index.raw_documents(view, [key], cache=raw)
        citations = raw[key].locators
        self.assertTrue(any(c and c["offset"] > 768 for c in citations))
        for text, locator in zip(doc["chunks"], citations, strict=True):
            if locator:
                start = locator["offset"]
                self.assertEqual(body[start:start + locator["length"]], text)
                self.assertEqual(locator["id"], "turn-000000000")
                self.assertEqual(locator["role"], "user")

    def test_payload_reads_skip_person_enrichment_and_support_legacy_sdk(self):
        from kristal.application.capture.items import ItemAppService

        key = self.put("projection")
        view = self.snapshot()
        original = ItemAppService.get_many
        options = []

        def modern(service, caller, request, *, include_attributions=True):
            options.append(include_attributions)
            return original(service, caller, request)

        def legacy(service, caller, request):
            return original(service, caller, request)

        with patch.object(ItemAppService, "get_many", modern):
            projected = list(view.documents([key]))
        self.assertEqual(options, [False])
        with patch.object(ItemAppService, "get_many", legacy):
            self.assertEqual(list(view.documents([key])), projected)

    def test_incremental_changes_reuse_unchanged_original_ids_and_fingerprints(self):
        first = self.put("a")
        second = self.put("b")
        current = self.snapshot()
        self.assertEqual(current.stamp, self.stamp())
        self.assertEqual(set(current.items), {first, second})
        self.assertEqual(current.metadata[first], dict(id="a", version=1, channel="manual", kind="journal", subtype="note"))
        doc, = current.documents([second])
        self.assertEqual(doc["item"], second)
        self.assertEqual(doc["chunks"][0]["text"], "Sample")
        self.assertEqual(current.stamp, self.stamp())
        self.assertEqual(self.put("a", text="New"), first)
        later = self.snapshot()
        self.assertEqual(later.items[second], current.items[second])
        self.assertNotEqual(later.items[first], current.items[first])
        with self.assertRaises(sources.RevisionChanged):
            list(current.documents([first]))
        archive.request(self.root, dict(op="remove", channel="manual", id="a"))
        self.assertEqual(set(self.snapshot().items), {second})

    def test_scope_change_revalidates_every_warm_result(self):
        a, b = self.put("a"), self.put("b", channel="browser", kind="page")
        current = self.snapshot()
        with self.policy:
            self.policy.execute("insert into audit values ('unrelated')")
        self.assertEqual(current.stamp, self.stamp())
        with self.policy:
            self.policy.execute("insert into policy values ('manual','off')")
        self.assertNotEqual(current.stamp, self.stamp())
        self.assertEqual(set(self.snapshot().items), {b})
        with self.assertRaises(sources.RevisionChanged):
            list(current.documents([a]))
        with self.policy:
            self.policy.execute("insert into policy values ('restore:b','off')")
            self.policy.execute("delete from policy where key='manual'")
            self.policy.execute("insert into policy values ('local-journal:a','off')")
        self.assertFalse(self.snapshot().items)

    def test_long_session_preserves_role_coordinates_and_ignores_wrappers(self):
        turns = [dict(role="user", text="<environment_context>synthetic", at=1780201011)]
        turns.extend(dict(role="user" if i % 2 else "assistant", text=f"line {i}", at=1780201012+i)
                     for i in range(120))
        text = "\n\n".join(("我" if t["role"] == "user" else "Codex") + "\n" + t["text"] for t in turns)
        key = self.put("turns", channel="agents", source="Codex", kind="conversation", text=text, turns=turns)
        current = self.snapshot()
        doc, = current.documents([key])
        self.assertEqual(len(doc["chunks"]), 64)
        self.assertEqual(doc["chunks"][0]["text"], "line 0")
        self.assertEqual(doc["chunks"][0]["role"], "assistant")
        self.assertEqual(doc["chunks"][-1]["message"], "turn-000000120")
        self.assertEqual(doc["chunks"][-1]["text"], "line 119")
        self.assertNotIn("environment_context", str(doc["chunks"]))


if __name__ == "__main__":
    unittest.main()
