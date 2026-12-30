"""Only synthetic chats and a loopback HTTP server. Never touch the user's WeChat data."""

from __future__ import annotations

import json
import sys
import tempfile
import threading
import unittest
from datetime import date, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts"))
from wechat_snapshot import snapshot
from wechat_export import Reader, Issue, export_all

PRIVATE, GROUP, OFFICE = "a"*32, "b"*32, "c"*32


class ArchiveTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)

    def test_snapshot(self):
        root = self.home / "source" / "test-account"
        for name in ["db_storage/message/message_0.db", "db_storage/message/message_0.db-wal",
                     "msg/file/report.pdf", "config/other", "db_storage/sns/other"]:
            file = root / name
            file.parent.mkdir(exist_ok=True, parents=True)
            file.write_bytes(b"fixture")
        result = snapshot(root.parent, self.home / "vault")
        stores = json.loads((result / "manifest.json").read_bytes())["stores"]
        self.assertEqual(len(stores), 1)
        self.assertEqual(len(next(iter(stores.values()))["files"]), 3)
        self.assertFalse((result / "test-account").exists())
        self.assertFalse(any(result.rglob("other")))
        (root / "msg/link").symlink_to(root / "config/other")
        with self.assertRaises(ValueError):
            snapshot(root.parent, self.home / "vault")
        self.assertEqual(len(list((self.home / "vault").iterdir())), 1)

    def server(self):
        self.log = []
        self.replies = {}
        self.contacts = [dict(md5=key, m_nsNickName="重名", type="group" if key==GROUP else "user",
                              isOfficialAccount=key==OFFICE) for key in (PRIVATE, GROUP, OFFICE)]
        self.catalog = dict(count=3, contacts=self.contacts)
        for row in self.contacts:
            self.replies[row["md5"]] = dict(contact=row, count=0, messages=[])
        parent = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                route = urlparse(self.path)
                args = parse_qs(route.query)
                parent.log.append((route.path, args, self.headers.get("Authorization")))
                if route.path == "/api/v1/health":
                    body = dict(ok=True, service="TraceMemo Reader", ready=True)
                elif route.path == "/api/v1/contact":
                    body = parent.catalog
                elif route.path == "/api/v1/chatlog":
                    body = parent.replies[args["talker"][0]]
                    if callable(body):
                        body = body(args)
                else:
                    body = 404
                if isinstance(body, int):
                    self.send_response(body)
                    self.send_header("Location", "/unsafe")
                    self.end_headers()
                    return
                self.send_response(200)
                self.end_headers()
                self.wfile.write(json.dumps(body).encode())

        httpd = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        worker = threading.Thread(target=httpd.serve_forever, args=(0.02,), daemon=True)
        worker.start()
        self.addCleanup(httpd.server_close)
        self.addCleanup(httpd.shutdown)
        return Reader("fictional-token", port=httpd.server_port)

    def test_raw_conversations(self):
        reader = self.server()
        for key in [PRIVATE, GROUP]:
            self.replies[key].update(count=2, messages=[
                {"from":"assistant", "id":"1", "isSender":True, "content":"one\ntwo"},
                {"from":"user", "id":"2", "isSender":False, "contentData":{"type":"image"}},
            ])
        run, report = export_all(reader, self.home)
        self.assertEqual((report["messages"], report["empty"], report["failed"]), (4, 1, 0))
        for key, expected in self.replies.items():
            file = run / "sessions" / key / "all.json"
            self.assertEqual(file.read_bytes(), json.dumps(expected).encode())
            self.assertEqual(file.stat().st_mode & 0o077, 0)
        self.assertEqual(self.log[0][-1], None)
        for route, args, token in self.log[1:]:
            self.assertEqual(token, "Bearer fictional-token")
            self.assertNotIn("limit", args)
            if route.endswith("/chatlog"):
                self.assertEqual(args["endTime"], [date.today().isoformat()])
                self.assertNotIn("startTime", args)
        self.assertNotIn(b"fictional-token", b"".join(f.read_bytes() for f in run.rglob("*") if f.is_file()))

    def test_mismatch_redirect_and_retry(self):
        reader = self.server()
        self.replies[GROUP]["count"] = 2
        original = self.replies[OFFICE]
        self.replies[OFFICE] = 302
        run, report = export_all(reader, self.home)
        self.assertEqual(report["failed"], 2)
        self.assertNotIn("/unsafe", [v[0] for v in self.log])
        self.log.clear()
        self.replies[GROUP]["count"] = 0
        self.replies[OFFICE] = original
        _, report = export_all(reader, self.home, resume=run)
        self.assertEqual(report["failed"], 0)
        self.assertEqual([a["talker"][0] for r,a,t in self.log if r.endswith("/chatlog")], [GROUP, OFFICE])
        self.contacts.pop()
        self.catalog["count"] -= 1
        with self.assertRaises(Issue):
            export_all(reader, self.home, resume=run)

    def test_split_oversized_response_and_verify_resume(self):
        reader = self.server()
        def large(params):
            if "startTime" not in params:
                return 413
            return dict(contact=self.contacts[0], count=1, messages=[{"id":params["startTime"][0]}])
        self.replies[PRIVATE] = large
        run, report = export_all(reader, self.home)
        self.assertEqual(report["messages"], 2)
        folder = run / "sessions" / PRIVATE
        parts = json.loads((folder / "manifest.json").read_bytes())["parts"]
        self.assertEqual(len(parts), 2)
        left, right = [json.loads((folder / part["file"]).read_bytes()) for part in parts]
        self.assertNotEqual(left["messages"][0]["id"], right["messages"][0]["id"])
        dates = [a for r, a, _ in self.log if a.get("talker") == [PRIVATE] and "startTime" in a]
        self.assertEqual(date.fromisoformat(dates[0]["endTime"][0]) + timedelta(days=1),
                         date.fromisoformat(dates[1]["startTime"][0]))
        (folder / parts[0]["file"]).write_bytes(b"{}")
        _, report = export_all(reader, self.home, resume=run)
        self.assertEqual(report["failed"], 1)

    def test_missing_authorization_stops_queue(self):
        reader = self.server()
        self.replies[PRIVATE] = 401
        _, report = export_all(reader, self.home)
        self.assertEqual(report["failed"], 1)
        self.assertEqual(report["pending"], 2)
        self.assertEqual(sum(1 for r, _, _ in self.log if r.endswith("/chatlog")), 1)

    def test_no_partial_success(self):
        reader = self.server()
        self.replies[PRIVATE] = self.replies[GROUP]
        self.replies[GROUP]["truncated"] = True
        self.replies[OFFICE] = 401
        _, report = export_all(reader, self.home)
        self.assertEqual(report["failed"], 3)
        self.assertEqual(report["empty"], 0)


if __name__ == "__main__":
    unittest.main()
