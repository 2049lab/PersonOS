"""Fictional CLI and account. Never launch Codex or make an HTTP request."""

import hashlib
import json
import os
import plistlib
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import closing
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
from uuid import uuid4

from test_session_memory import Model, worker
import test_managed_session_memory as fixtures
import codex_session
import managed

ENDPOINT = "codex://chatgpt"
MODEL = "test-model"
ROUTE = MODEL + "/" + hashlib.sha256(ENDPOINT.encode()).hexdigest()
FAKE_SERVER = """
import json,sys,os
def send(row):
    print(json.dumps(row), flush=True)
def event(method, **params):
    send(dict(method=method,params=dict(threadId='fresh',turnId='test',**params)))
for line in sys.stdin:
    rpc=json.loads(line)
    method, params = rpc['method'],rpc.get('params',{})
    with open(sys.argv[1],'a') as f: f.write(line)
    if 'id' not in rpc: continue
    fault=sys.argv[2]
    result={}
    if method=='account/read':
        assert params['refreshToken'] is False
        result=dict(requiresOpenaiAuth=True,account=dict(type='apiKey' if fault=='api' else 'chatgpt',
                    email='no-such-account@example.invalid',planType='mock'))
    if method=='config/read':
        result=dict(config=dict(model_provider='openai',forced_login_method='chatgpt',
                    chatgpt_base_url='https://chatgpt.com/backend-api/',
                    openai_base_url='https://example.invalid' if fault=='redirect' else None))
    if method=='model/list':
        result=dict(data=[dict(isDefault=True,hidden=False,model='other' if fault=='wrong' else 'test-model')])
    if method=='thread/start':
        assert params['isolatedDynamicTools'] and params['dynamicTools']==[] and params['ephemeral']
        assert params.get('developerInstructions') and params.get('baseInstructions')
        assert params['sandbox']=='read-only' and params['approvalPolicy']=='never'
        assert params['modelProvider']=='openai' and params['allowProviderModelFallback'] is False
        result=dict(model='test-model',modelProvider='openai',approvalPolicy='never',
                    isolatedDynamicTools=fault!='tools',instructionSources=[],
                    sandbox=dict(type='readOnly',networkAccess=False),
                    thread=dict(id='fresh',ephemeral=True,modelProvider='openai'))
    if method=='turn/start':
        result=dict(turn=dict(id='test'))
    send(dict(id=rpc['id'],result=result))
    if method=='turn/start':
        if fault=='account': event('account/updated',authMode='apikey')
        if fault=='rpc': send(dict(id=52,method='item/tool/call',params={}))
        if fault=='mismatch': event('model/rerouted')
        text = sys.argv[3] if 'summary_refs' in params['input'][0]['text'] else '{"events":[]}'
        event('item/completed',item=dict(type='agentMessage',text=text,phase='final_answer'))
        event('turn/completed',turn=dict(id='test',status='completed'))
"""


class CodexFixture(unittest.TestCase):
    put = fixtures.AppSessions.put
    separate = False

    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.enterContext(patch("pwd.getpwuid")).return_value.pw_dir = str(self.home)
        base = self.home / "Library/Application Support"
        self.support = base / "PersonOS"
        self.archive = self.home / ".kristal"
        self.contents = self.home / "Example.app/Contents"
        script = self.contents / "Resources/SessionMemory/Scripts/session_memory/codex_session.py"
        script.parent.mkdir(parents=True)
        script.touch()
        self.enterContext(patch.object(codex_session, "__file__", str(script)))
        bundle = "com.personos.test"
        if self.separate:
            identifier = str(uuid4())
            bundle = "com.personos.library." + identifier
            self.support = base / "PersonOS Libraries" / identifier
            self.support.parent.mkdir(mode=0o700, parents=True)
            self.archive = self.support / ".kristal"
        (self.contents / "Info.plist").write_bytes(plistlib.dumps(dict(CFBundleIdentifier=bundle)))
        self.support.mkdir(mode=0o700, parents=True)
        self.archive.mkdir(mode=0o700)
        self.folder = self.support / "TiMem/sessions"
        for name, value in (("SUPPORT", self.support), ("FOLDER", self.folder), ("ARCHIVE", self.archive)):
            self.enterContext(patch.object(worker, name, value))
        self.policy = self.enterContext(closing(sqlite3.connect(self.support / "PersonOS.sqlite3")))
        self.policy.executescript("""
            create table policy(key text primary key,value text not null);
            create table audit(stamp real,channel,action,item);
        """)
        grant = str(uuid4())
        with self.policy:
            settings = dict(generation=grant, route=ROUTE, model_id="personos-codex/" + MODEL,
                            l2="on", l3="off", since=str(fixtures.NOW-1), history="off")
            self.policy.executemany("insert into policy values(?,?)",
                                    [("session_memory_" + k, v) for k, v in settings.items()])
        self.probe = dict(action="codex_probe", support=str(self.support), archive=str(self.archive))
        self.request = dict(self.probe, action="run", provider="codex", model=MODEL, modelID=settings["model_id"],
                            endpoint=ENDPOINT, history=False, l3=False, generation=grant)
        self.enterContext(patch.dict(os.environ, {"PERSONOS_CODEX_HOME": str(self.home), "HOME": str(self.support),
                                               "OPENAI_API_KEY": "never-forward", "CODEX_API_KEY": "never-forward"},
                                     clear=True))
        if self.separate:
            os.environ["PERSONOS_CODEX_LIBRARY_BUNDLE"] = bundle
        self.enterContext(patch("httpx.Client.post", side_effect=AssertionError("API fallback")))
        self.transcript = self.home / "fictional"
        self.fault = ""
        original = subprocess.Popen
        def fake(command, **options):
            self.assertEqual(command[0], codex_session.EXECUTABLE)
            self.assertEqual(options["env"]["HOME"], str(self.home))
            self.assertEqual(set(options["env"]), {"HOME", "LANG", "PATH", "TMPDIR"})
            self.assertIn("--forced-login-method", command)
            self.assertEqual(command[command.index("--forced-login-method") + 1], "chatgpt")
            self.assertNotIn("never-forward", str(options["env"]))
            self.assertNotIn("蓝色方案", str(command) + str(options["env"]))
            return original([sys.executable, "-IB", "-c", FAKE_SERVER, self.transcript,
                             self.fault, Model().generate("")], **options)
        self.launch = self.enterContext(patch("subprocess.Popen", side_effect=fake))

    def execute(self, request):
        result = managed.execute(request, connected=lambda: True)
        self.assertNotIn("example.invalid", str(result))
        self.assertNotIn("蓝色方案", str(result))
        return result

    def sent(self):
        if not self.transcript.exists():
            return []
        return [json.loads(line) for line in self.transcript.read_text().splitlines()
                if json.loads(line)["method"] == "turn/start"]


class SeparateLibraryChecks(CodexFixture):
    separate = True

    def test_signed_host_binds_one_library_and_probe_cannot_grant_access(self):
        self.assertEqual(self.execute(self.probe), dict(state="ready", model=MODEL))
        self.assertEqual(self.sent(), [])
        self.assertFalse(self.folder.exists())
        self.put()
        self.put(key="old", when=fixtures.NOW-100)
        self.assertEqual(self.execute(dict(self.request, generation=str(uuid4())))["issue"], "revoked")
        self.assertEqual(self.execute(self.request)["l2_sessions"], 1)
        self.assertEqual(len(self.sent()), 1)
        self.assertEqual(self.policy.execute("select item from audit").fetchall(), [("new",)])

    def test_no_main_library_or_other_library_even_before_opening_policy(self):
        primary = self.support.parent.parent / "PersonOS"
        other = self.support.parent / str(uuid4())
        for root, archive in ((primary, self.home / ".kristal"), (other, other / ".kristal"),
                              (self.support, self.home / ".kristal")):
            override = dict(support=str(root), archive=str(archive))
            with self.subTest(override=override), patch.dict(os.environ, HOME=str(root)), \
                    patch.object(managed, "readonly", side_effect=AssertionError("wrong policy")):
                self.assertEqual(self.execute(self.probe | override)["state"], "unavailable")
                self.assertEqual(self.execute(self.request | override)["issue"], "codex_unavailable")
        self.launch.assert_not_called()

    def test_wrong_bundle_untrusted_directory_or_environment_cannot_start(self):
        for key in ("PERSONOS_HOME", "CFFIXED_USER_HOME", "HOME", "PERSONOS_CODEX_LIBRARY_BUNDLE"):
            with self.subTest(key=key), patch.dict(os.environ, {key: str(self.home)}):
                self.assertEqual(self.execute(self.probe)["state"], "unavailable")
        with patch.dict(os.environ):
            del os.environ["PERSONOS_CODEX_LIBRARY_BUNDLE"]
            self.assertEqual(self.execute(self.probe)["state"], "unavailable")
            primary = self.support.parent.parent / "PersonOS"
            os.environ["HOME"] = str(primary)
            self.assertEqual(self.execute(dict(self.probe, support=str(primary),
                                               archive=str(self.home / ".kristal")))["state"], "unavailable")
        self.support.parent.chmod(0o755)
        self.assertEqual(self.execute(self.probe)["state"], "unavailable")
        self.support.parent.chmod(0o700)
        moved = self.home / "moved"
        self.support.parent.rename(moved)
        self.support.parent.symlink_to(moved, target_is_directory=True)
        self.assertEqual(self.execute(self.probe)["state"], "unavailable")
        self.support.parent.unlink()
        moved.rename(self.support.parent)
        (self.contents / "Info.plist").write_bytes(plistlib.dumps(
            dict(CFBundleIdentifier="com.personos.library." + str(uuid4()))))
        self.assertEqual(self.execute(self.probe)["state"], "unavailable")
        self.launch.assert_not_called()


class CodexChecks(CodexFixture):
    def test_temporary_pipe_pressure_does_not_repeat_a_partial_request(self):
        with open(os.devnull, "wb") as sink:
            server = codex_session.Server(SimpleNamespace(stdin=sink), lambda: True, time.monotonic() + 1)
            with patch.object(server, "wait") as wait, patch("os.write", side_effect=[2, BlockingIOError(), 1]) as send:
                server.send()
        self.assertEqual([bytes(call.args[1]) for call in send.call_args_list], [b"{}\n", b"\n", b"\n"])
        self.assertEqual(wait.call_count, 3)

    def test_home_cannot_be_redirected_by_a_matching_pair_of_paths(self):
        other = self.home / "untrusted"
        other.mkdir()
        root = other / "Library/Application Support/PersonOS"
        root.mkdir(parents=True, mode=0o700)
        with patch.dict(os.environ, PERSONOS_CODEX_HOME=str(other), HOME=str(root)):
            self.assertEqual(self.execute(dict(self.probe, support=str(root), archive=str(other / ".kristal")))["state"],
                             "unavailable")
        self.launch.assert_not_called()

    def test_probe_is_explicit_and_sends_no_material(self):
        self.assertEqual(self.execute(self.probe), dict(state="ready", model=MODEL))
        self.assertEqual(self.sent(), [])
        self.assertFalse(self.folder.exists())
        self.assertEqual(self.policy.execute("select count(*) from audit").fetchone()[0], 0)

    def test_no_account_or_api_fallback_no_history_no_replay(self):
        self.put()
        self.put(key="earlier", when=fixtures.NOW-100)
        for fault in ("api", "wrong", "tools", "redirect"):
            self.fault = fault
            self.assertIn(self.execute(self.request)["issue"], {"codex_login", "codex_unsupported"})
            self.assertEqual(self.sent(), [])
        self.fault = ""
        self.assertEqual(self.execute(self.request)["l2_sessions"], 1)
        self.assertEqual(self.execute(self.request)["l2_sessions"], 1)
        self.assertEqual(len(self.sent()), 1)
        self.assertEqual(self.policy.execute("select item from audit").fetchall(), [("new",)])

    def test_no_leased_home_or_unexpected_api_key(self):
        self.assertEqual(self.execute(dict(self.request, apiKey="no"))["state"], "failed")
        del os.environ["PERSONOS_CODEX_HOME"]
        self.assertEqual(self.execute(self.probe)["state"], "unavailable")
        self.launch.assert_not_called()

    def test_authorized_l3_runs_fresh_turns_and_reuses_empty_results(self):
        self.put()
        with self.policy:
            self.policy.execute("update policy set value='on' where key='session_memory_l3'")
        for _ in range(2):
            report = self.execute(dict(self.request, l3=True))
            self.assertEqual(report["l2_sessions"], 1)
            self.assertEqual(report["paths"], {"done": 1})
            self.assertEqual(report["l3"], {"done": 1})
        self.assertEqual(len(self.sent()), 3)
        self.assertEqual(self.launch.call_count, 3)
        audits = [row[0] for row in self.policy.execute("select action from audit")]
        self.assertEqual(sum("L3" in entry and "Codex" in entry for entry in audits), 2)

    def test_pause_during_setup_stops_before_audit_and_turn(self):
        self.put()
        original = codex_session.Server.prepare
        def pause(*args):
            result = original(*args)
            with closing(sqlite3.connect(self.support / "PersonOS.sqlite3")) as db, db:
                db.execute("insert into policy values('session_memory_paused','on')")
            return result
        with patch.object(codex_session.Server, "prepare", pause):
            report = self.execute(self.request)
        self.assertTrue(report["paused"])
        self.assertEqual(report["l2_sessions"], 0)
        self.assertEqual(self.sent(), [])
        self.assertEqual(self.policy.execute("select count(*) from audit").fetchone()[0], 0)

    def test_activation_revoked_before_response_cannot_publish(self):
        self.put()
        original = codex_session.Server.generate
        def revoke(*args):
            result = original(*args)
            with closing(sqlite3.connect(self.support / "PersonOS.sqlite3")) as db, db:
                db.execute("update policy set value='off' where key='session_memory_l2'")
            return result
        with patch.object(codex_session.Server, "generate", revoke):
            self.assertEqual(self.execute(self.request)["issue"], "revoked")
        self.assertEqual(len(self.sent()), 1)
        with closing(worker.open_db(self.folder)) as db:
            self.assertEqual(worker.stats(db)["l2_sessions"], 0)

    def test_consent_cannot_be_replaced_by_a_probe_or_a_different_endpoint(self):
        self.put()
        for request in (dict(self.probe, prompt="unwanted"), dict(self.request, l3=True),
                        dict(self.request, generation=str(uuid4())), dict(self.request, endpoint=fixtures.URL),
                        dict(self.request, provider="agent"), dict(self.request, modelID="provider/" + MODEL)):
            self.assertEqual(self.execute(request)["state"], "failed")
        self.launch.assert_not_called()

    def test_discard_response_on_account_switch_rerouting_or_undesired_rpc(self):
        self.put()
        for fault in ("account", "rpc", "mismatch"):
            self.fault = fault
            self.assertEqual(self.execute(self.request)["l2_sessions"], 0)
        self.assertEqual(len(self.sent()), 3)
