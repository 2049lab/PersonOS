"""Local Kristal contract. All data is fictional and disposable."""
import base64
import json
import select
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Mac/Kristal'))
import archive


def capture(key, **fields):
    return dict(dict(id=key, kind='journal', url='', title='Example', text='First', source='Notes',
                     created=1780201012.7, updated=1780201013.2, attachment='', tags=['sample'],
                     note='', html='', anchor=''), **fields)


class ArchiveTests(unittest.TestCase):
    def setUp(self):
        from loguru import logger

        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        # Direct SDK calls bypass serve(), which closes the queued file sink after each request.
        self.addCleanup(logger.remove)
        self.home = Path(tmp.name)
        self.root = self.home / 'archive'

    def call(self, op, **kw):
        return archive.request(self.root, dict(op=op, **kw))

    def put(self, row, channel='manual', **opts):
        return self.call('put', capture=row, channel=channel, **opts)['rows'][0]

    def test_worker_handles_many_writes_with_a_small_descriptor_limit(self):
        # Bound only the disposable child. A fresh rc1 SDK per line leaks a log queue.
        launch = """
import resource, runpy, sys
soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
resource.setrlimit(resource.RLIMIT_NOFILE, (min(soft, 96), hard))
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
"""
        writes = [dict(op='put', channel='manual', capture=capture(str(i))) for i in range(64)]
        commands = writes + [dict(op='page')]
        # Darwin can block the parent and worker on opposing full pipes. Feed
        # the same requests from a file so the timeout also covers busy hosts.
        with tempfile.TemporaryFile(mode="w+", encoding="utf-8") as requests:
            for command in commands:
                requests.write(json.dumps(command) + "\n")
            requests.seek(0)
            child = subprocess.run(
                [sys.executable, '-IB', '-c', launch, archive.__file__, str(self.root)],
                stdin=requests, capture_output=True, text=True, timeout=45, check=True,
            )
        replies = [json.loads(line) for line in child.stdout.splitlines()]
        self.assertEqual(len(replies), len(commands))
        for index, reply in enumerate(replies):
            self.assertNotIn('error', reply, f"request {index}: {reply.get('error')}")
        self.assertEqual(replies[-1]['total'], len(writes))

    def test_worker_rechecks_revision_and_sees_other_writers(self):
        with subprocess.Popen([sys.executable, '-IB', archive.__file__, str(self.root)],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as worker:
            def send(**data):
                worker.stdin.write(json.dumps(data) + '\n')
                worker.stdin.flush()
                self.assertTrue(select.select([worker.stdout], [], [], 15)[0])
                return json.loads(worker.stdout.readline())

            first = send(op='page')
            self.put(capture("external"))
            interrupted = send(op='page', page=2, revision=first['revision'])
            self.assertTrue(interrupted['revisionChanged'])
            self.assertIn('error', interrupted)
            stale = send(op='remove', channel='manual', id='external', revision=first['revision'])
            self.assertIn('error', stale)
            latest = send(op='page')
            self.assertEqual(latest['rows'][0]['capture']['id'], 'external')
            removed = send(op='remove', channel='manual', id='external', revision=latest['revision'])
            self.assertNotIn('error', removed)
            self.assertEqual(self.call('page')['rows'], [])

    def test_bounded_index_pages_detect_concurrent_updates(self):
        for i in range(6):
            self.put(capture(str(i)))
        with patch.object(archive, "PAGE", 1):
            first = self.call("page", page=1)
            self.assertGreater(len(first["rows"]), 1)
            self.assertTrue(first["more"])
            cursor = first["nextPage"]
            rest = self.call("page", page=cursor, revision=first["revision"])
            ids = [row["capture"]["id"] for row in first["rows"] + rest["rows"]]
            self.assertCountEqual(ids, map(str, range(6)))
            self.assertFalse(rest["more"])
            self.put(capture("new"))
            with self.assertRaises(archive.ArchiveError):
                self.call("page", page=cursor, revision=first["revision"])
            with patch.object(archive, "BATCH_CHARS", 1):
                self.assertEqual(self.call("page", page=1)["nextPage"], 2)

    def test_large_scan_keeps_first_reply_small_and_bounds_followups(self):
        for i in range(8):
            self.put(capture(str(i), text="字" * 200, created=1780201012 + i))
        scan = archive.IndexScan()
        with (patch.object(archive, "PAGE", 1), patch.object(archive, "BATCH_CHARS", 1),
              patch.object(archive, "monotonic", return_value=10.0)):
            first = archive.request(self.root, dict(op="page"), scan)
            self.assertEqual(first["nextPage"], 2)

            def advance(previous):
                return archive.request(self.root, dict(op="page", page=previous["nextPage"],
                                                       revision=first["revision"]), scan)

            bulk = advance(first)
            self.assertEqual(len(bulk["rows"]), 4)
            # One 200-character note already exceeds this budget in UTF-8.
            with patch.object(archive, "CONTINUATION_BYTES", 512):
                large = advance(bulk)
                self.assertEqual(len(large["rows"]), 1)
            with patch.object(archive, "monotonic", side_effect=[10.0, 10.5]):
                slow = advance(large)
                self.assertEqual(len(slow["rows"]), 1)
            last = advance(slow)
            self.assertFalse(last["more"])
            self.assertEqual([row["capture"]["id"] for part in (first, bulk, large, slow, last)
                              for row in part["rows"]], list("76543210"))
            self.assertIsNone(scan.ids)

    def test_index_scan_sorts_once_and_authorizes_each_continuation(self):
        for i in range(7):
            self.put(capture(str(i), created=1780201012 + i // 2))
        with archive.Kristal(app=archive.APP, data_dir=self.root, storage="sqlite", pipeline="off",
                             llm_provider="mock", log_level="ERROR") as k:
            expected = k.items(archive.USER, owner_app_ids=[archive.APP])["items"]
            with (patch.object(archive, "PAGE", 1), patch.object(archive, "BATCH_PAGES", 2),
                  patch.object(k, "items", wraps=k.items) as listing,
                  patch.object(k.services.items, "get_many", wraps=k.services.items.get_many) as reads):
                scan = archive.IndexScan()
                rows = []
                page = 1
                while True:
                    result = archive.index_batch(k, dict(page=page, revision="one"), scan)
                    rows.extend(result["rows"])
                    self.assertEqual(result["total"], len(expected))
                    if not result["more"]:
                        break
                    page = result["nextPage"]
                self.assertEqual([row["itemID"] for row in rows], [item["item_id"] for item in expected])
                self.assertEqual(listing.call_count, 1)
                self.assertEqual(reads.call_count, len(expected) - 1)
                self.assertTrue(all(call.args[1].access.purpose for call in reads.call_args_list))
                self.assertIsNone(scan.ids)

                first = archive.index_batch(k, dict(page=1, revision="two"), scan)
                with patch.object(k.services.items, "get_many", return_value=dict(complete=False, items=[], not_found=[])):
                    with self.assertRaises(archive.ArchiveError):
                        archive.index_batch(k, dict(page=first["nextPage"], revision="two"), scan)

    def test_index_scan_omits_unused_attributions_when_supported(self):
        for i in range(4):
            self.put(capture(str(i)))
        with (archive.Kristal(app=archive.APP, data_dir=self.root, storage="sqlite", pipeline="off",
                              llm_provider="mock", log_level="ERROR") as k,
              patch.object(archive, "PAGE", 1)):
            read = k.services.items.get_many
            flags = []

            def updated(caller, req, *, include_attributions=True):
                flags.append(include_attributions)
                return read(caller, req)

            with patch.object(k.services.items, "get_many", updated):
                result = archive.index_batch(k, dict(page=1, revision="one"))
                self.assertEqual(len(result["rows"]), 4)
                self.assertEqual(flags, [False] * 3)

    def test_browser_scan_has_its_own_bounded_cursor(self):
        clips = []
        for i in range(5):
            self.put(capture(f"doc-{i}", created=1780201012 + i), "files")
            clips.append(self.put(capture(f"clip-{i}", kind="page", created=1780201012 + i), "browser"))
        with (archive.Kristal(app=archive.APP, data_dir=self.root, storage="sqlite", pipeline="off",
                              llm_provider="mock", log_level="ERROR") as k,
              patch.object(archive, "PAGE", 1), patch.object(archive, "BATCH_CHARS", 1),
              patch.object(k, "items", wraps=k.items) as listing,
              patch.object(k.services.items, "get_many", wraps=k.services.items.get_many) as reads):
            scan = archive.IndexScan()
            for page, clip in enumerate(reversed(clips), 1):
                result = archive.index_batch(k, dict(page=page, channel="browser", revision="one"), scan)
                self.assertEqual(result["rows"], [clip])
                self.assertEqual(result["total"], 5)
            self.assertEqual(listing.call_count, 1)
            self.assertEqual([call.args[1].item_ids for call in reads.call_args_list],
                             [[row["itemID"]] for row in reversed(clips[:-1])])
            self.assertIsNone(scan.ids)
            archive.index_batch(k, dict(page=1, channel="browser", revision="one"), scan)
            full = archive.index_batch(k, dict(page=2, revision="one"), scan)
            self.assertEqual(full["total"], 10)

    def test_browser_continuation_rechecks_the_origin(self):
        for i in range(4):
            self.put(capture(f"clip-{i}", kind="page"), "browser")
        with (archive.Kristal(app=archive.APP, data_dir=self.root, storage="sqlite", pipeline="off",
                              llm_provider="mock", log_level="ERROR") as k,
              patch.object(archive, "PAGE", 1), patch.object(archive, "BATCH_PAGES", 1)):
            scan = archive.IndexScan()
            request = dict(channel="browser", revision="one")
            archive.index_batch(k, dict(request, page=1), scan)
            batch = k.get_items(archive.USER, [scan.ids[1]])
            batch["items"][0]["source"] = {"origin": "x.sample.other"}
            with patch.object(k.services.items, "get_many", return_value=batch):
                with self.assertRaises(archive.ArchiveError):
                    archive.index_batch(k, dict(request, page=2), scan)

    def test_index_scan_never_reuses_other_scopes_or_generations(self):
        for i in range(5):
            self.put(capture(str(i)))
        scan = archive.IndexScan()
        with patch.object(archive, "PAGE", 1), patch.object(archive, "BATCH_PAGES", 1):
            first = archive.request(self.root, dict(op="page"), scan)
            self.assertTrue(first["more"])
            self.assertIsNotNone(scan.ids)
            browser = archive.request(self.root, dict(op="page", channel="browser"), scan)
            self.assertEqual(browser["rows"], [])
            self.assertIsNone(scan.ids)
            first = archive.request(self.root, dict(op="page"), scan)
            self.call("remove", channel="manual", id="1")
            with self.assertRaises(archive.RevisionChanged):
                archive.request(self.root, dict(op="page", page=first["nextPage"], revision=first["revision"]), scan)
            latest = archive.request(self.root, dict(op="page"), scan)
            self.assertEqual(latest["total"], 4)

    def test_index_scan_respects_denials_before_and_during_a_scan(self):
        from kristal.domain.models import PermissionRecord

        items = [self.put(capture(str(i), created=1780201012 + i)) for i in range(5)]
        with (archive.Kristal(app=archive.APP, data_dir=self.root, storage="sqlite", pipeline="off",
                              llm_provider="mock", log_level="ERROR") as k,
              patch.object(archive, "PAGE", 1), patch.object(archive, "BATCH_PAGES", 2)):
            scan = archive.IndexScan()
            first = archive.index_batch(k, dict(page=1, revision="one"), scan)
            denied = PermissionRecord("sample", k.account_domain, archive.USER, archive.APP, archive.APP,
                                      "deny", "user", archive.stamp(1780201111), item_ids=[items[2]["itemID"]])
            with patch.object(k.services.ctx.permissions, "of_user", return_value=[denied]):
                with self.assertRaises(archive.ArchiveError):
                    archive.index_batch(k, dict(page=first["nextPage"], revision="one"), scan)
                with patch.object(k, "items", wraps=k.items) as listing:
                    current = archive.index_batch(k, dict(page=1, revision="two"), scan)
                    self.assertEqual(current["total"], 4)
                    rest = archive.index_batch(k, dict(page=current["nextPage"], revision="two"), scan)
                    self.assertEqual([row["capture"]["id"] for row in rest["rows"]], ["1", "0"])
                    self.assertEqual(listing.call_count, 1)

            # Whole withheld items must still invalidate the scan, even if the
            # first two results are complete and the SDK excludes them from total.
            withheld = PermissionRecord("sample", k.account_domain, archive.USER, archive.APP, archive.APP,
                                        "once", "user", archive.stamp(1780201111), item_ids=[items[2]["itemID"]])
            with patch.object(k.services.ctx.permissions, "of_user", return_value=[withheld]):
                first = archive.index_batch(k, dict(page=1, revision="three"), scan)
                self.assertIsNone(scan.ids)
                with self.assertRaises(archive.ArchiveError):
                    archive.index_batch(k, dict(page=first["nextPage"], revision="three"), scan)

    def test_roundtrip_update_and_remove(self):
        record = capture('example')
        first = self.put(record)
        second = self.put(dict(record, text='New text'))
        self.assertEqual(first['itemID'], second['itemID'])
        self.assertEqual(second['version'], 2)
        self.assertEqual(self.put(dict(record, text='New text'))['version'], 2)
        self.assertEqual(self.call('page')['rows'][0]['capture']['text'], 'New text')
        with self.assertRaises(archive.ArchiveError):
            self.put(record, 'browser')
        self.call('remove', id='example', channel='manual')
        self.assertEqual(self.call('page')['rows'], [])

    def test_managed_blob_and_last_reference(self):
        original = self.home / 'sample.txt'
        original.write_text('This file is shared.')
        first = self.put(capture('a'), path=str(original))
        second = self.put(capture('b'), path=str(original))
        blob = Path(first['blobPath'])
        self.assertNotEqual(original, blob)
        self.assertEqual(first['blobID'], second['blobID'])
        original.rename(self.home / 'elsewhere.txt')
        self.assertEqual(blob.read_text(), 'This file is shared.')
        self.call('remove', id='a', channel='manual')
        self.assertTrue(blob.exists())
        self.call('remove', id='b', channel='manual')
        self.assertFalse(blob.exists())

    def test_migration_retries_cannot_overwrite_a_newer_version(self):
        record = capture("migration")
        args = dict(channel="manual", capture=record)
        first = self.call("migrate", **args)
        retry = self.call("migrate", **args)
        self.assertEqual(first["rows"], retry["rows"])
        self.put(dict(record, text="Newer"))
        with self.assertRaises(archive.ArchiveError):
            self.call("migrate", **args)
        self.assertEqual(self.call("page")["rows"][0]["capture"]["text"], "Newer")

    def test_browser_and_media_use_the_same_sdk_directory(self):
        self.put(capture("private"))
        self.put(capture("private-doc", kind="file", source="Files"), "files")
        browser = capture("clip", kind="page", url="https://example.invalid/", text="",
                          source="Browser", html="<p>Sample</p>", attachment="image.png")
        stored = self.put(browser, "browser", image=base64.b64encode(b"sample").decode())
        self.assertEqual(stored["subtype"], "doc")
        self.assertTrue((self.root / "kristal.db").is_file())
        self.assertEqual(Path(stored["blobPath"]), self.root / "files" / "blobs" / stored["blobID"])
        browser_page = self.call("page", channel="browser")
        self.assertEqual(browser_page["rows"], [stored])
        self.assertEqual(browser_page["total"], 1)
        for ext, subtype in (("m4a", "audio"), ("mov", "video"), ("png", "image"), ("pdf", "file")):
            file = self.home / ("sample." + ext)
            file.write_bytes(ext.encode())
            row = capture(ext, kind="file", source="Files", title=file.name, text="")
            original = self.put(row, "files", path=str(file))
            self.assertEqual(original["subtype"], subtype)
            self.assertEqual(original["capture"]["attachment"], file.name)
            edited = self.put(dict(original["capture"], note="Test", title="Revised"), "files")
            self.assertEqual(edited["itemID"], original["itemID"])
            self.assertEqual(edited["blobID"], original["blobID"])
            self.assertTrue(file.exists())
        self.assertEqual(self.call("page")["total"], 7)

    def test_extracted_text_and_opaque_attachments_stay_in_document_blocks(self):
        for name, body in (("article.pdf", "A local excerpt"), ("archive.zip", "")):
            source = self.home / name
            source.write_bytes(b"fixture")
            stored = self.put(capture(name, kind="file", source="Files", text=body), "files", path=str(source))
            self.assertEqual(stored["subtype"], "doc")
            self.assertEqual(stored["capture"]["text"], body)
            self.assertEqual(Path(stored["blobPath"]).read_bytes(), b"fixture")

    def test_stale_writer_and_incomplete_session(self):
        rev = self.call("page")["revision"]
        self.put(capture("doc"), revision=rev)
        with self.assertRaises(archive.ArchiveError):
            self.call("remove", id="doc", channel="manual", revision=rev)
        row = capture("with-no-clock", kind="conversation", source="Claude Code",
                      turns=[dict(role="user", text="Hello")])
        self.assertEqual(self.put(row, "agents")["subtype"], "doc")
        self.assertEqual(self.call("page")["total"], 2)

    def test_studio_document_keeps_mixed_times_and_message_boundaries(self):
        turns = [dict(role="user", text="Hello", at=1780201100, imageCount=1),
                 dict(role="assistant", text="Quoted\n\n我\nStill quoted")]
        row = capture("studio-sample", kind="conversation", source="Codex", turns=turns,
                      text="我\nHello\n\nCodex\nQuoted\n\n我\nStill quoted")
        saved = self.put(row, "agents")
        self.assertEqual(saved["subtype"], "doc")
        self.assertNotIn("turns", saved["capture"])
        self.assertEqual(self.call("dialogue", id=row["id"], channel="agents")["turns"], turns)
        self.put(dict(saved["capture"], note="Local note"), "agents", annotation=True)
        self.assertEqual(self.call("dialogue", id=row["id"], channel="agents")["turns"], turns)

    def test_reading_legacy_dialogues_does_not_change_the_archive(self):
        record = capture("legacy", kind="conversation", source="Codex",
                         text="我\nA\n\nB\n\n我\nC\n\nCodex\nFirst\n\nSecond")
        self.put(record, "agents")
        rev = self.call("page")["revision"]
        result = self.call("dialogue", id="legacy", channel="agents", revision=rev)
        self.assertEqual(result["revision"], rev)
        self.assertEqual(result["turns"], [
            dict(role="user", text="A\n\nB"), dict(role="user", text="C"),
            dict(role="assistant", text="First\n\nSecond")])
        with self.assertRaises(archive.ArchiveError):
            self.call("dialogue", id="legacy", channel="browser")
        self.put(dict(record, id="unmarked", text="A single text"))
        unmarked = self.call("dialogue", id="unmarked", channel="manual")
        self.assertEqual(unmarked["turns"], [dict(role="unknown", text="A single text")])

    def test_codex_image_counts_and_legacy_annotation(self):
        turns = [dict(role="user", text="layout\n[图片]", at=1700000000, imageCount=1)]
        row = capture("photo", kind="conversation", source="Codex", text="我\nlayout\n[图片]", turns=turns)
        stored = self.put(row, "agents")
        self.assertNotIn("turns", stored["capture"])
        self.assertEqual(self.call("dialogue", id="photo", channel="agents")["turns"], turns)
        self.put(dict(stored["capture"], note="ok"), "agents", annotation=True)
        self.assertEqual(self.call("dialogue", id="photo", channel="agents")["turns"], turns)

        raw = 'layout\n<image name=[Image #1] path="/tmp/sample.png">\n</image>'
        old = [dict(role="user", text=raw, at=1700000000)]
        record = self.put(dict(row, id="old", text="我\n"+raw, turns=old), "agents")
        self.assertEqual(record["capture"]["turns"], old)
        edit = {k: v for k, v in record["capture"].items() if k != "turns"}
        self.put(dict(edit, note="changed", text=row["text"]), "agents", annotation=True)
        self.assertEqual(self.call("dialogue", id="old", channel="agents")["turns"], old)

    def test_browser_dialogue_survives_annotation_without_invented_times(self):
        turns = [dict(role="user", text="Hi"), dict(role="assistant", text="Quote\n\n我\nHello")]
        clip = capture("thread-test", kind="conversation", source="Claude", turns=turns,
                       url="https://claude.ai/chat/test", text="我\nHi\n\nClaude\nQuote\n\n我\nHello")
        saved = self.put(clip, "browser")
        self.assertEqual(saved["subtype"], "doc")
        self.assertEqual(saved["capture"]["turns"], turns)
        edited = {k: v for k, v in clip.items() if k != "turns"}
        self.put(dict(edited, note="Example"), "browser")
        found = self.call("page", channel="browser")["rows"][0]["capture"]
        self.assertEqual(found["turns"], turns)
        self.assertEqual(self.call("dialogue", id="thread-test", channel="browser")["turns"], turns)
        self.assertNotIn("occurred", found)
        with self.assertRaises(archive.ArchiveError):
            self.put(dict(clip, text="mismatch"), "browser")

    def test_chatgpt_snapshot_never_rewrites_another_branch(self):
        turns = [dict(role='user', text='Hello', at=1780201100), dict(role='assistant', text='Hi', at=1780201102)]
        session = capture('session-chat', kind='conversation', source='ChatGPT', turns=turns, text='我\nHello\n\nChatGPT\nHi')
        saved = self.put(session, 'agents')
        repeated = self.put(dict(session, updated=1780201200), 'agents')
        self.assertEqual(repeated['version'], saved['version'])
        with self.assertRaises(archive.ArchiveError):
            self.put(dict(session, turns=[turns[0], dict(turns[1], text='New')], text='我\nHello\n\nChatGPT\nNew'), 'agents')
        next_turn = dict(role='user', text='Thanks', at=1780201104)
        extended = self.put(dict(session, turns=turns+[next_turn], text=session['text']+'\n\n我\nThanks'), 'agents')
        self.assertEqual(saved['itemID'], extended['itemID'])
        self.assertEqual(extended['version'], saved['version']+1)

    def test_conversation_preserves_attribution(self):
        turns = [dict(role='user', text='Hello', at=1780201100), dict(role='assistant', text='Hi', at=1780201102)]
        session = capture('session-test', kind='conversation', source='Codex', turns=turns, text='我\nHello\n\nCodex\nHi')
        saved = self.put(session, 'agents')
        self.assertEqual(saved['subtype'], 'agent.session')
        self.assertEqual(self.call("dialogue", id="session-test", channel="agents")["turns"], turns)
        self.assertEqual(saved['capture']['text'], session['text'])
        self.assertEqual(self.put(dict(session, title='New'), 'agents')['itemID'], saved['itemID'])
        with self.assertRaises(archive.ArchiveError):
            self.put(dict(session, turns=turns[:1], text='我\nHello'), 'agents')


if __name__ == '__main__':
    unittest.main()
