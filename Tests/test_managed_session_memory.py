"""Exercise the app-owned session job in a disposable home, including provider revocation."""

from __future__ import annotations

import hashlib
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from uuid import uuid4

from test_session_memory import Model, worker

import archive
import httpx
import maas
import session_readings

ROOT = Path(__file__).resolve().parents[1]
HERE = ROOT / "Scripts/session_memory"
URL = "https://example.test/v1/chat/completions"
ROUTE = "fixture/" + hashlib.sha256(URL.encode()).hexdigest()
KEY = "fictional-credential"
NOW = 1780201012
GRANT = str(uuid4())
NEXT = str(uuid4())


class AppSessions(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.support = self.home / "App Support"
        self.support.mkdir(mode=0o700)
        self.folder = self.support / "TiMem/sessions"
        self.archive = self.home / "Synthetic Archive"
        for attr, path in (("FOLDER", self.folder), ("SUPPORT", self.support), ("ARCHIVE", self.archive)):
            self.enterContext(patch.object(worker, attr, path))
        self.enterContext(patch.dict(os.environ))
        self.policy = sqlite3.connect(self.support / "PersonOS.sqlite3")
        self.addCleanup(self.policy.close)
        self.policy.executescript("""
            pragma journal_mode=WAL;
            create table policy(key text primary key, value text not null);
            create table audit(stamp real, channel text, action text, item text);
        """)
        self.request = dict(action="index", support=str(self.support), archive=str(self.archive))
        self.env = dict(HOME=str(self.home), CFFIXED_USER_HOME=str(self.home),
                        PATH="/usr/bin:/bin", LANG="en_US.UTF-8")

    def put(self, key="new", when=NOW, *, occurred=None, extra=None):
        body = "我打算试一下蓝色方案。"
        turns = [dict(text=body, at=when, role="user")]
        text = "我\n" + body
        if extra is not None:
            turns.append(dict(text=body, at=extra, role="user"))
            text += "\n\n我\n" + body
        capture = dict(id=key, kind="conversation", source="Codex", title="Synthetic", text=text,
                       turns=turns, url="", attachment="", note="",
                       anchor="", tags=[], html="", created=when, updated=when,
                       occurred=when if occurred is None else occurred)
        return archive.request(self.archive, dict(op="put", channel="agents", capture=capture))["rows"][0]["itemID"]

    def bind(self, **changes):
        settings = dict(generation=GRANT, model_id="provider/fixture", route=ROUTE, l2="on", history="off",
                        l3="off", since=str(NOW - 1))
        with self.policy:
            self.policy.executemany("insert or replace into policy values(?,?)",
                                    [("session_memory_" + k, v) for k, v in (settings | changes).items()])
        return dict(self.request, action="run", generation=GRANT, model="fixture", modelID="provider/fixture",
                    endpoint=URL, apiKey=KEY, history=False, l3=False)

    def launch(self, request, script=HERE / "managed.py"):
        with subprocess.Popen([sys.executable, "-IB", script], env=self.env, cwd=self.home,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              text=True) as process:
            process.stdin.write(json.dumps(request) + "\n")
            process.stdin.flush()
            process.wait(timeout=30)
            out, err = process.stdout.read(), process.stderr.read()
            self.assertNotIn(KEY, out + err)
            self.assertNotIn(URL, out + err)
            self.assertNotIn("蓝色方案", out + err)
            self.assertEqual(process.returncode, 0, err)
            self.assertEqual(len(out.splitlines()), 1)
            return json.loads(out)

    def test_relocated_bundle_without_legacy_configuration_or_development_paths(self):
        self.put()
        dest = self.home / "Relocated App/Resources/Kristal"
        subprocess.run(["/bin/bash", ROOT / "Scripts/prepare-library.sh", dest, sys.executable, "--managed"],
                       env=self.env, check=True, timeout=60)
        script = dest.parent / "SessionMemory/Scripts/session_memory/managed.py"
        self.assertTrue(script.is_file())
        self.assertFalse(list(dest.parent.rglob("route.json")))
        self.assertFalse(list(dest.parent.rglob("test_*.py")))
        report = self.launch(self.request, script)
        self.assertEqual((report["state"], report["l1_sessions"], report["l2_sessions"]), ("current", 1, 0))
        self.assertFalse(report["model_available"])
        self.assertTrue((self.folder / "reading.sqlite3").is_file())
        self.assertFalse((self.home / "Library").exists())
        self.assertEqual(self.policy.execute("select count(*) from audit").fetchone()[0], 0)

    def test_rejected_actions_and_old_installation_cannot_become_managed_jobs(self):
        self.put()
        for action in ("adopt", "l3", "search", "show"):
            self.assertEqual(self.launch(dict(self.request, action=action))["issue"], "invalid_request")
        current = self.support / "Runtime/session-memory/current"
        current.mkdir(parents=True)
        self.assertEqual(self.launch(self.request)["issue"], "legacy")
        self.assertFalse(self.folder.exists())

    def test_standalone_installer_cannot_take_over_an_app_owned_binding(self):
        maas.check_standalone_owner(self.support)
        self.bind(l2="off")
        with self.assertRaises(PermissionError):
            maas.check_standalone_owner(self.support)

    def test_pending_deletion_during_model_call_cannot_release_a_reading(self):
        import managed
        item = self.put()
        request = self.bind()

        def withdraw(*args, **kwargs):
            with sqlite3.connect(self.archive / "kristal.db") as db:
                db.execute("update kristal_items set deleted_ms=1 where item_id=?", (item,))
            return httpx.Response(200, json=dict(model="fixture", choices=[
                dict(message=dict(content=Model().generate("")), finish_reason="stop")]))

        with patch.object(httpx.Client, "post", side_effect=withdraw) as sent:
            managed.execute(request, connected=lambda: True)
            self.assertEqual(sent.call_count, 1)
            self.assertFalse(session_readings.snapshot(self.support, self.archive)[1])
            with sqlite3.connect(self.folder / "reading.sqlite3") as db:
                self.assertEqual(db.execute("select count(*) from parts where answer is not null").fetchone()[0], 0)

    def test_missing_library_does_not_create_it(self):
        self.assertEqual(self.launch(self.request)["state"], "waiting")
        self.assertFalse(self.archive.exists())

    def test_model_identity_and_generation_must_be_pinned(self):
        import managed
        self.put()
        request = self.bind()
        for change in [dict(generation="stale"), dict(modelID="other/fixture"), dict(model="other"),
                       dict(endpoint=URL + "?unsafe"), dict(endpoint=URL.replace("https", "http")),
                       dict(endpoint=URL.replace("example", "other")), dict(history=True), dict(l3=True)]:
            with self.subTest(change=change):
                report = self.launch(request | change)
                self.assertIn(report["issue"], ("revoked", "route_changed", "invalid_request"))
        with self.policy:
            self.policy.execute("delete from policy where key='session_memory_model_id'")
        missing = managed.execute(dict(request, modelID=None), connected=lambda: True)
        self.assertEqual(missing["issue"], "route_changed")
        self.assertEqual(self.policy.execute("select count(*) from audit").fetchone()[0], 0)

    def test_history_filter_transport_and_app_reader_use_the_same_route(self):
        import managed
        self.put("old", NOW - 86400)
        self.put("old_turn", NOW - 86400, occurred=NOW)
        self.put("old_start", NOW, occurred=NOW - 86400)
        self.put("mixed", NOW, extra=NOW - 86400)
        item = self.put()
        request = self.bind()
        response = httpx.Response(200, json=dict(model="fixture", choices=[
            dict(message=dict(content=Model().generate("")), finish_reason="stop")]))
        with patch.object(maas, "private", side_effect=AssertionError("Legacy caller")), \
             patch.object(httpx.Client, "post", return_value=response) as sent:
            report = managed.execute(request, connected=lambda: True)
            self.assertEqual(sent.call_count, 1)
            self.assertNotIn("thinking", sent.call_args.kwargs["json"])
            self.assertEqual(report["l2_sessions"], 1)
            self.assertNotIn(KEY, json.dumps(report))
            self.assertEqual(self.policy.execute("select item from audit").fetchall(), [("new",)])
            self.assertEqual(session_readings.snapshot(self.support, self.archive)[1][0]["item"], item)
            self.assertEqual((self.folder / "timeline.enabled").stat().st_mode & 0o777, 0o600)
            self.assertFalse((self.folder / "l3.enabled").exists())
            self.assertTrue((self.folder / "timeline.js").is_file())
            self.bind(l2="off", generation=NEXT)
            report = managed.execute(dict(self.request, generation=NEXT), connected=lambda: True)
            self.assertEqual(report["l2_sessions"], 1)
            self.assertEqual(sent.call_count, 1)
            self.assertTrue(session_readings.snapshot(self.support, self.archive)[1])

    def test_history_toggle_and_l3_marker_do_not_reissue_completed_readings(self):
        import managed
        self.put("old", NOW - 86400)
        self.put("new")
        request = self.bind()
        response = httpx.Response(200, json=dict(model="fixture", choices=[
            dict(message=dict(content=Model().generate("")), finish_reason="stop")]))
        with patch.object(httpx.Client, "post", return_value=response) as sent:
            self.assertEqual(managed.execute(request, connected=lambda: True)["l2_sessions"], 1)
            self.bind(generation=NEXT, history="on")
            all_rows = dict(request, generation=NEXT, history=True)
            self.assertEqual(managed.execute(all_rows, connected=lambda: True)["l2_sessions"], 2)
            self.bind(generation=GRANT, l3="on")
            no_key = dict(self.request, generation=GRANT)
            self.assertEqual(managed.execute(no_key, connected=lambda: True)["l2_sessions"], 2)
            self.assertEqual((self.folder / "l3.enabled").stat().st_mode & 0o777, 0o600)
            with self.policy:
                self.policy.execute("insert into policy values('chat', 'off')")
            self.assertFalse(managed.execute(no_key, connected=lambda: True)["external_enabled"])
            self.assertTrue((self.folder / "l3.enabled").is_file())
            with self.policy:
                self.policy.execute("delete from policy where key='chat'")
            self.bind(generation=NEXT, l3="off")
            self.assertEqual(managed.execute(dict(request, generation=NEXT), connected=lambda: True)["l2_sessions"], 2)
            self.assertFalse((self.folder / "l3.enabled").exists())
            self.assertEqual(sent.call_count, 2)
            self.assertEqual(self.policy.execute("select item from audit order by stamp").fetchall(),
                             [("new",), ("old",)])
            with self.policy:
                self.policy.execute("insert into policy values('agents', 'off')")
            self.assertFalse(session_readings.snapshot(self.support, self.archive)[1])
            report = managed.execute(dict(no_key, generation=NEXT), connected=lambda: True)
            self.assertEqual(report["state"], "paused")
            self.assertFalse((self.folder / "timeline.enabled").exists())
            with sqlite3.connect(self.folder / "reading.sqlite3") as db:
                self.assertEqual(db.execute("select count(*) from sessions").fetchone()[0], 0)

    def test_closed_stdin_is_revocation_even_when_the_grant_is_valid(self):
        self.put()
        request = self.bind()
        result = subprocess.run([sys.executable, "-IB", HERE / "managed.py"], env=self.env, cwd=self.home,
                                input=json.dumps(request) + "\n", capture_output=True,
                                check=True, text=True, timeout=15)
        self.assertEqual(json.loads(result.stdout), {"state": "failed", "issue": "revoked"})
        self.assertEqual(self.policy.execute("select count(*) from audit").fetchone()[0], 0)

    def test_refuses_unapproved_model_and_never_follows_redirects(self):
        import managed
        self.put()
        request = self.bind()
        calls = []
        def send(outgoing):
            calls.append(str(outgoing.url))
            if len(calls) == 1:
                return httpx.Response(307, headers={"Location": "https://other.example.test/chat/completions"})
            return httpx.Response(200, json=dict(model="other"))

        client = httpx.Client
        with patch.object(httpx, "Client", side_effect=lambda **kw: client(transport=httpx.MockTransport(send), **kw)):
            self.assertEqual(managed.execute(request, connected=lambda: True)["issue"], "307")
            self.assertEqual(calls, [URL])
            self.assertEqual(managed.execute(request, connected=lambda: True)["issue"], "model_mismatch")
            self.assertEqual(calls, [URL, URL])
            self.assertFalse(session_readings.snapshot(self.support, self.archive)[1])

    def test_late_response_after_revocation_is_never_published(self):
        import managed
        self.put()
        request = self.bind()
        def revoke(*args, **kwargs):
            self.bind(generation=NEXT)
            return httpx.Response(200, json=dict(model="fixture", choices=[
                dict(message=dict(content=Model().generate("")), finish_reason="stop")]))
        with patch.object(httpx.Client, "post", side_effect=revoke) as sent:
            managed.execute(request, connected=lambda: True)
            self.assertEqual(sent.call_count, 1)
            self.assertFalse(session_readings.snapshot(self.support, self.archive)[1])
            self.assertEqual(self.policy.execute("select count(*) from audit").fetchone()[0], 1)

    def test_connection_loss_cannot_send_or_issue_an_audit(self):
        import managed
        self.put()
        request = self.bind()
        with patch.object(httpx.Client, "post") as sent:
            result = managed.execute(request, connected=lambda: False)
            self.assertEqual(result["issue"], "revoked")
            sent.assert_not_called()
            self.assertEqual(self.policy.execute("select count(*) from audit").fetchone()[0], 0)

    def test_refresh_cannot_reuse_a_revoked_generation(self):
        import managed
        self.put()
        request = self.bind()
        with patch.object(worker, "main", side_effect=worker.Changed()):
            self.assertEqual(managed.execute(request, connected=lambda: True)["state"], "refreshing")
            connected = iter([True, False])
            lost = managed.execute(request, connected=lambda: next(connected))
            self.assertEqual(lost["issue"], "revoked")


if __name__ == "__main__":
    unittest.main()
