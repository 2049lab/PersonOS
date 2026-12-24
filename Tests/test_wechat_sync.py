"""Read-only integration fixtures for the WeFlow plugin."""
from __future__ import annotations

import json
import sqlite3
import subprocess
import sys
import tempfile
import threading
import unittest
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest.mock import patch
from urllib.parse import urlparse

MODULES = Path(__file__).resolve().parents[1] / "Mac/Kristal"
sys.path.insert(0, str(MODULES))
import wechat_sync as wx
from wechat_reader import WeFlow, Issue

TOKEN = "wfi_" + "a" * 43
DIRECT, GROUP, OFFICE = "a"*32, "b"*32, "c"*32


class Service:
    def __init__(self):
        self.log = []
        self.probes = []
        self.realm = 'Bearer realm="WeFlow-Lite integrations"'
        self.capabilities = [dict(operation=k, available=True) for k in WeFlow.operations]
        self.failure = None
        self.owner = "example"
        self.invalid = False
        self.onread = None
        self.second = False
        self.revoked = False
        self.paged = False
        self.entries = [dict(id=key, displayName="同名", kind=kind)
                        for key, kind in [(DIRECT,1), (GROUP,2), (OFFICE,3)]]

    def request(self, path, auth, body):
        route = urlparse(path)
        if auth != "Bearer " + TOKEN or self.revoked:
            return 401
        if route.path == "/v1/capabilities":
            return dict(version="1", capabilities=self.capabilities)
        if route.path != "/v1/query":
            return 404
        operation, args = body["operation"], body["input"]
        self.log.append((operation, args))
        cursor = args.get("cursor")
        if operation == "accounts.list":
            result = dict(items=[dict(id=self.owner, ready=True)])
        elif operation == "conversations.list":
            # Empty filtered pages may still have an opaque continuation.
            result = dict(items=self.entries, nextCursor="") if cursor else dict(items=[], nextCursor="more")
        elif operation == "messages.list":
            key = args["conversationId"]
            if self.onread:
                self.onread(key)
            if self.invalid and cursor:
                return 400
            rows = [dict(id=mid, conversationId="wrong" if self.invalid else key, kind="text",
                         direction=direction, senderId="friend", sentAtUnixMs=str(1780000000123+i),
                         text=text, voiceTranscript="", custom={"a":1})
                    for i,(mid,direction,text) in enumerate([("one",1,"第一条"),("two",2,"第二条"),("three",1,"三")])]
            if self.paged:
                result = dict(items=rows[1:2] if cursor else rows[:1], nextCursor="" if cursor else "next")
            else:
                result = dict(items=rows if self.second else rows[:2], nextCursor="")
        else:
            return 403
        return dict(schema="weflow-lite.integration.result.v1", operation=operation, data=result)

    def server(self):
        service = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                size = int(self.headers.get("Content-Length", "0"))
                body = json.loads(self.rfile.read(size)) if size else {}
                auth = self.headers.get("Authorization")
                service.probes.append((self.path, bool(auth)))
                response = service.request(self.path, auth, body)
                if auth and service.failure:
                    status, code = service.failure
                    response = {"error": {"code": code}}
                else:
                    status = response if isinstance(response, int) else 200
                self.send_response(status)
                if status == 401:
                    self.send_header("WWW-Authenticate", service.realm)
                    response = {"error": {"code": "UNAUTHORIZED"}}
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                if not isinstance(response, int):
                    self.wfile.write(json.dumps(response).encode())

            do_POST = do_GET

        return ThreadingHTTPServer(("127.0.0.1", 0), Handler)


class TestWeChat(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.service = Service()
        httpd = self.service.server()
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        self.addCleanup(httpd.server_close)
        self.addCleanup(httpd.shutdown)
        self.port = httpd.server_port
        self.reader = WeFlow(TOKEN, self.port)
        delay = patch("wechat_reader.time.sleep")
        delay.start()
        self.addCleanup(delay.stop)

    def reads(self):
        return [(args["conversationId"], args) for name,args in self.service.log if name=="messages.list"]

    def connect(self):
        state = wx.sync(self.root, self.reader, "identify")
        self.pin = state["pin"]
        (self.root/"connected").write_text(self.pin)
        self.file = self.root/self.pin/"progress.sqlite3"
        self.db = sqlite3.connect(self.file)
        self.addCleanup(self.db.close)
        self.assertEqual(self.sql("SELECT * FROM messages"), [])

    def sql(self, op, *args):
        with self.db:
            return self.db.execute(op, args).fetchall()

    def enable(self):
        (self.root/"enabled").write_text(self.pin)

    def test_service_check_never_uses_token(self):
        cmd = [sys.executable, "-IB", str(MODULES/"wechat_sync.py"), str(self.root), "probe"]
        result = subprocess.run(cmd, input=json.dumps({"port": self.port}).encode(),
                                capture_output=True, check=True, timeout=8)
        self.assertIs(json.loads(result.stdout).get("available"), True)
        self.assertEqual(self.service.probes, [("/v1/capabilities", False)])
        self.assertEqual(list(self.root.iterdir()), [])
        self.service.realm = "Other"
        with self.assertRaisesRegex(Issue, "端口"):
            self.reader.account()
        self.assertFalse(any(auth for _, auth in self.service.probes))
        self.assertEqual(self.service.log, [])

    def test_authorization_guidance(self):
        self.service.capabilities.pop()
        with self.assertRaisesRegex(Issue, "消息分页"):
            self.reader.account()
        self.service.capabilities[0].update(available=False, reason="ACCOUNT_NOT_ACTIVE")
        with self.assertRaisesRegex(Issue, "切换"):
            self.reader.account()
        self.service.capabilities[0].update(reason="APPLICATION_LOCKED")
        with self.assertRaisesRegex(Issue, "解锁"):
            self.reader.account()
        self.service.revoked = True
        with self.assertRaisesRegex(Issue, "凭据"):
            self.reader.account()
        self.service.failure = (403, "TIME_RANGE_DENIED")
        with self.assertRaisesRegex(Issue, "时间"):
            self.reader.account()
        self.service.failure = (503, TOKEN)
        with self.assertRaises(Issue) as error:
            self.reader.account()
        self.assertNotIn(TOKEN, str(error.exception))
        self.assertEqual(self.reads(), [])

    def test_directory_preferences_and_incremental(self):
        self.connect()
        wx.sync(self.root, self.reader, "sync")
        self.assertEqual(self.reads(), [])
        self.enable()
        self.sql("UPDATE preferences SET mode='excluded' WHERE id=?", GROUP)
        self.sql("UPDATE hi_scope SET enabled=0 WHERE kind='service'")
        self.assertEqual(wx.sync(self.root,self.reader,"sync")["messages"], 2)
        self.assertEqual([a for a,b in self.reads()],[DIRECT])
        self.assertEqual(self.sql("SELECT sender FROM messages ORDER BY mid"),[("同名",),("我",)])
        self.assertNotIn("startTimeUnixMs",self.reads()[0][1])
        self.service.second = True
        self.sql("UPDATE chats SET checked=checked-500")
        wx.sync(self.root,self.reader,"sync")
        self.assertIn("startTimeUnixMs", self.service.log[-1][1])
        self.assertEqual(len(self.sql("SELECT * FROM messages")),3)
        self.assertEqual(json.loads(self.sql("SELECT raw FROM messages WHERE mid='three'")[0][0])["custom"],{"a":1})
        self.sql("UPDATE preferences SET mode='focus' WHERE id=?",GROUP)
        self.sql("UPDATE hi_scope SET enabled=1 WHERE kind='service'")
        wx.sync(self.root,self.reader,"sync")
        self.assertEqual(len(self.sql("SELECT * FROM messages")),9)
        self.assertEqual(self.reads()[-2][0],GROUP)
        self.assertNotIn("startTimeUnixMs",self.reads()[-2][1])
        self.assertGreater(self.sql("SELECT spoken FROM directory WHERE id=?",GROUP)[0][0],0)
        self.sql("UPDATE preferences SET mode='excluded' WHERE id=?",GROUP)
        self.assertEqual(len(self.sql("SELECT * FROM messages JOIN eligible ON chat=eligible.id")),6)

    def test_account_drift_and_bad_page(self):
        self.connect()
        self.enable()
        self.service.invalid = True
        report = wx.sync(self.root,self.reader,"sync")
        self.assertEqual(report["failed"],3)
        self.assertFalse(self.sql("SELECT * FROM chats WHERE checked"))
        self.service.owner = "other-account"
        with self.assertRaises(Issue):
            wx.sync(self.root,self.reader,"refresh")
        self.assertFalse(self.sql("SELECT * FROM messages"))

    def test_exclusion_in_flight(self):
        self.connect()
        self.enable()
        def exclude(key):
            with closing(sqlite3.connect(self.file)) as other, other:
                other.execute("UPDATE preferences SET mode='excluded' WHERE id=?", (key,))
        self.service.onread = exclude
        state = wx.sync(self.root,self.reader,"sync")
        self.assertEqual(state["failed"], 0)
        self.assertEqual(self.sql("SELECT count(*) FROM preferences WHERE mode='excluded'"), [(3,)])
        self.assertFalse(self.sql("SELECT * FROM messages"))
        self.assertFalse(self.sql("SELECT * FROM chats WHERE checked"))

    def test_weflow_pages_and_account(self):
        self.service.paged = True
        self.service.entries = [self.service.entries[1]]
        with patch("wechat_reader.time.sleep"):
            self.connect()
            self.assertNotIn("messages.list", [op for op,_ in self.service.log])
            self.enable()
            wx.sync(self.root,self.reader,"sync")
            self.assertEqual(self.sql("SELECT checked,cursor FROM chats"),[(0,"next")])
            wx.sync(self.root,self.reader,"sync")
            self.assertEqual(self.sql("SELECT sender,sent FROM messages ORDER BY mid"),
                             [("friend",1780000000123),("我",1780000000124)])
            self.assertEqual(self.sql("SELECT cursor FROM chats"),[("",)])
            self.sql("UPDATE chats SET checked=checked-500")
            wx.sync(self.root,self.reader,"sync")
            self.assertIn("startTimeUnixMs",self.service.log[-1][1])
            self.service.invalid=True
            wx.sync(self.root,self.reader,"sync")
            self.assertEqual(self.sql("SELECT cursor FROM chats"),[("",)])
            self.service.owner="different"
            with self.assertRaises(Issue):
                wx.sync(self.root,self.reader,"sync")
            self.service.revoked=True
            with self.assertRaises(Issue):
                wx.sync(self.root,self.reader,"sync")

    def test_worker(self):
        request=json.dumps(dict(port=self.port, token=TOKEN))
        worker=MODULES/"wechat_sync.py"
        def run(action):
            cmd=[sys.executable,"-IB",str(worker),str(self.root),action]
            raw=subprocess.run(cmd,input=request.encode(),capture_output=True,check=True,timeout=20)
            self.assertNotIn(TOKEN.encode(),raw.stdout+raw.stderr)
            return json.loads(raw.stdout)
        self.pin=run("identify")["pin"]
        (self.root/"connected").write_text(self.pin)
        self.enable()
        self.assertEqual(run("sync")["messages"],6)
        self.assertTrue(all(TOKEN.encode() not in p.read_bytes() for p in self.root.rglob("*") if p.is_file()))


if __name__=="__main__":
    if sys.argv[1:] == ["serve"]:
        demo = Service()
        demo.paged = True
        with closing(demo.server()) as httpd:
            print(httpd.server_port,flush=True)
            httpd.serve_forever()
    else:
        unittest.main()
