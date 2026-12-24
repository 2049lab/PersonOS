"""Document versions, discovery and space-level authorization with an isolated account."""
from pathlib import Path
from unittest.mock import Mock, patch
import json
import sqlite3
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
import redoc_sync as docs


def doc(i, title="Example", stamp="2026-01-01 10:00:00", space="mine", name="我的个人空间"):
    return {"url": f"https://docs.xiaohongshu.com/doc/{i}?from=search", "title": title, "docUpdateTime": stamp,
            "docCreateTime": "2026-01-01 09:00:00", "spaceName": name, "spaceId": space,
            "hasSpacePermission": True}


class DocumentTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.pin = docs.digest("example")
        self.folder = self.root / self.pin
        self.database = self.folder / "progress.sqlite3"
        self.client = Mock()
        self.client.account.return_value = "example"
        self.client.call.side_effect = self.request
        self.own = [doc("a"), doc("c", space="team", name="Sample")]
        self.pages = {"mine": [doc("a"), doc("b")], "team": [self.own[1], doc("d", space="team", name="Sample")]}
        self.more = False
        self.fetched = []
        self.lookups = []
        self.v = "v1"

    def request(self, cmd, *args):
        params = dict(zip(args[::2], args[1::2]))
        if cmd == "docs:menu-list":
            return {"list": []}
        if cmd == "search:doc":
            if "--doc-owner-ids" in params:
                self.assertEqual(params["--doc-owner-ids"], "example")
                return dict(items=self.own, hasMore=False)
            key = params["--space-ids"]
            self.lookups.append((key, params["--page"]))
            return dict(items=self.pages[key], hasMore=self.more)
        self.assertEqual(cmd, "openapi:call-api")
        self.assertEqual(params["--alias"], "redoc:docinfo:queryDocumentAsMarkdown:v1")
        self.fetched.append(json.loads(params["--params"])["shortcutId"])
        return dict(result=dict(deleteStatus=0,content=self.v))

    def sync(self):
        return docs.sync(self.root, self.pin, self.client, lambda: True, force=True)

    def test_interval_and_manual_check_without_changes(self):
        initial = self.sync()
        self.assertTrue(initial["didCheck"])
        self.lookups.clear()
        def check_after(seconds):
            with patch.object(docs.time, "time", return_value=initial["updated"] + seconds):
                return docs.sync(self.root, self.pin, self.client, lambda: True)
        self.assertFalse(check_after(899)["didCheck"])
        self.assertFalse(self.lookups)
        self.assertTrue(check_after(900)["didCheck"])
        self.assertEqual(self.lookups, [("mine", "1")])
        self.assertTrue(self.sync()["didCheck"])
        self.assertEqual(len(self.lookups), 2)
        self.assertEqual(self.fetched, ["a", "b"])

    def test_space_discovery_and_opt_in(self):
        self.assertFalse(self.sync()["failed"])
        self.assertEqual(self.lookups, [("mine", "1")])
        self.assertEqual(self.fetched, ["a", "b"])
        with sqlite3.connect(self.database) as db:
            self.assertEqual(dict(db.execute("SELECT id,mode FROM preferences")), {"mine":"normal","team":"excluded"})
            self.assertEqual(db.execute("SELECT count(*) FROM directory").fetchone()[0], 2)
            db.execute("UPDATE preferences SET mode='excluded' WHERE id='mine'")
            db.execute("UPDATE spaces SET kind='team' WHERE id='team'")
            db.execute("UPDATE preferences SET mode='normal' WHERE id='team'")
        self.pages["mine"].append(doc("later"))
        self.sync()
        self.assertEqual(self.lookups[-1], ("team", "1"))
        self.assertEqual(self.fetched, ["a", "b", "c", "d"])
        self.pages["team"].append(doc("e", space="team", name="Sample"))
        self.sync()
        self.assertEqual(self.fetched, ["a", "b", "c", "d", "e"])

    def test_space_candidates_across_pages_keep_user_choices(self):
        self.folder.mkdir()
        self.client.call.side_effect = [
            dict(items=self.own, hasMore=True),
            dict(items=[doc("z", space="another", name="Sample")], hasMore=False),
            dict(items=self.own, hasMore=False),
        ]
        def discover(now):
            with sqlite3.connect(self.database) as db:
                docs.setup(db)
                docs.suggest(db, self.client, "example", now, False, lambda: True)
                return dict(db.execute("SELECT id,mode FROM preferences"))
        self.assertEqual(discover(1000000), {"mine": "normal", "team": "excluded", "another": "excluded"})
        with sqlite3.connect(self.database) as db:
            db.execute("UPDATE preferences SET mode='excluded' WHERE id='mine'")
            db.execute("UPDATE spaces SET kind='team' WHERE id='team'")
            db.execute("UPDATE preferences SET mode='normal' WHERE id='team'")
        expected = {"mine": "excluded", "team": "normal", "another": "excluded"}
        self.assertEqual(discover(1000001), expected)
        self.assertEqual(discover(1000002+docs.RECONCILE), expected)
        self.assertEqual([req.args[req.args.index("--page")+1] for req in self.client.call.call_args_list],
                         ["1", "2", "1"])
        self.assertFalse(self.fetched)

    def test_versions_and_restore(self):
        self.sync()
        self.sync()
        self.assertEqual(self.fetched, ["a", "b"])
        with sqlite3.connect(self.database) as db:
            db.execute("UPDATE preferences SET mode='excluded' WHERE id='mine'")
        self.pages["mine"] = [doc("a", "Renamed"), doc("b")]
        self.v = "v2"
        self.sync()
        self.assertEqual(self.fetched, ["a", "b"])
        with sqlite3.connect(self.database) as db:
            db.execute("UPDATE preferences SET mode='normal' WHERE id='mine'")
        self.assertEqual(self.sync()["pending"], 0)
        self.assertEqual(self.fetched, ["a", "b", "a"])
        with docs.Kristal(app=docs.APP, data_dir=self.folder/"Kristal", storage="sqlite",
                          pipeline="off", llm_provider="mock", log_level="ERROR") as k:
            stored = k.items(docs.USER, purpose="test")["items"]
            self.assertEqual(len(stored), 2)
            self.assertEqual({d["payload"]["content"][0]["text"] for d in stored}, {"v1","v2"})
            self.assertNotIn("not for storage", str(stored))

    def test_search_reestablishes_scope_after_switching_spaces(self):
        last_scope = None
        def search(cmd, *args):
            nonlocal last_scope
            if cmd != "search:doc":
                return self.request(cmd, *args)
            params = dict(zip(args[::2], args[1::2]))
            requested = params.get("--space-ids", "owned")
            page = params["--page"]
            if page == "1":
                last_scope = requested
            if last_scope == "owned":
                rows = self.own if page == "1" else [doc("only", space="another", name="Also mine")]
            else:
                rows = [doc(last_scope+page, space=last_scope, name="Space")]
            return dict(items=rows, hasMore=page == "1")
        self.client.call.side_effect = search
        self.assertFalse(self.sync()["discovering"])
        with sqlite3.connect(self.database) as db:
            db.execute("UPDATE spaces SET kind='team' WHERE id='team'")
            db.execute("UPDATE preferences SET mode='normal' WHERE id='team'")
        self.sync()
        with sqlite3.connect(self.database) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM spaces WHERE id='another'").fetchone()[0], 1)
            self.assertEqual(db.execute("SELECT count(*) FROM documents WHERE space='mine'").fetchone()[0], 2)
        self.sync()
        self.assertEqual(set(self.fetched), {"mine1", "mine2", "team1", "team2"})

    def test_deep_pages_require_contiguous_search(self):
        previous = 0
        def search(cmd, *args):
            nonlocal previous
            if cmd != "search:doc" or "--space-ids" not in args:
                return self.request(cmd, *args)
            number = int(args[args.index("--page")+1])
            if number == 1:
                previous = 0
            if number != previous+1:
                return {"items": []}
            previous = number
            return dict(items=[doc(str(number), name="Renamed")], hasMore=number < 8)
        self.client.call.side_effect = search
        self.assertEqual(self.sync()["pending"], 8-docs.BATCH)
        with sqlite3.connect(self.database) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM documents WHERE listed").fetchone()[0], 8)
            self.assertEqual(db.execute("SELECT title FROM tracked").fetchone()[0], "Renamed")

    def test_stalled_discovery_keeps_directory(self):
        self.sync()
        self.pages["mine"] = [doc("new")]
        self.more = True
        self.assertTrue(self.sync()["failed"])
        with sqlite3.connect(self.database) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM documents WHERE listed").fetchone()[0], 2)
        self.assertEqual(self.fetched, ["a","b"])

    def test_wrong_account_and_space(self):
        self.client.account.side_effect = ["example", "other"]
        with self.assertRaises(docs.SyncIssue):
            self.sync()
        self.client.account.side_effect = None
        self.pages["mine"] = self.pages["team"]
        self.assertEqual(self.sync()["failed"], 1)
        self.assertFalse(self.fetched)
        with self.assertRaises(docs.SyncIssue):
            docs.metadata({"url":"https://example.org/doc/a"})

    def test_paste_space_link(self):
        for url in ["file:///space/team", "https://example.org/space/team", "https://docs.xiaohongshu.com/doc/a",
                    "https://docs.xiaohongshu.com/space/a,b", "https://docs.xiaohongshu.com/space/"]:
            with self.assertRaises(docs.SyncIssue):
                docs.lookup(self.client, url)
        self.assertFalse(self.client.call.called)
        self.assertEqual(docs.lookup(self.client, "https://docs.xiaohongshu.com/space/team/?secret=skip#test"),
                         [{"id":"team", "title":"Sample"}])
        self.assertNotIn("secret", str(self.client.call.call_args_list))
        self.assertFalse(self.fetched)
        self.assertFalse(self.database.exists())

    def test_upgrade_legacy_pagination_columns(self):
        with sqlite3.connect(":memory:") as db:
            db.executescript("""
                CREATE TABLE spaces(id TEXT PRIMARY KEY,title TEXT,kind TEXT,page INTEGER,
                                    refreshed INTEGER,finished INTEGER,retry INTEGER,previous TEXT);
                INSERT INTO spaces VALUES('mine','Personal','personal',5,100,120,0,'prior');
                CREATE VIEW tracked AS SELECT * FROM spaces;
            """)
            docs.setup(db)
            db.execute("INSERT INTO preferences(id) VALUES('mine')")
            self.assertEqual(tuple(db.execute("SELECT id,refreshed,finished FROM tracked").fetchone()),
                             ("mine",100,120))
            docs.setup(db)
            self.assertEqual(db.execute("SELECT count(*) FROM tracked").fetchone()[0],1)

    def test_peers_by_exact_department_only_on_request(self):
        me = dict(email="example", departmentNamePath="Division,Studio", department="Studio")
        peer = dict(email="staff@example.org", fullName="Example", accountType="1",
                    userId="7", department="Studio", departmentNamePath="Division,Studio")
        self.client.call.side_effect = [dict(items=[me]), dict(items=[
            peer, peer, dict(peer, userId="8", departmentNamePath="Other,Studio"),
            dict(peer, userId="10", departmentNamePath="Division,Studio,Design"),
            dict(peer, userId="11", departmentNamePath="Division,Studio Extra"),
            dict(peer, userId="9", accountType="2")])]
        result = docs.people(self.client,"example","")
        self.assertEqual(result["organization"], "Division › Studio")
        self.assertEqual([(r["id"], r["descendant"]) for r in result["people"]],
                         [("owner:7",False),("owner:10",True)])
        self.assertEqual(self.client.call.call_count, 2)

    def add_owner(self):
        with sqlite3.connect(self.database) as db:
            db.execute("INSERT INTO owners(id,contact,title) VALUES('owner:7','staff@example.org','Example')")
            db.execute("INSERT INTO preferences(id) VALUES('owner:7')")

    def test_owner_overlap_transfer_and_unfollow(self):
        self.sync()
        self.add_owner()
        owned = [dict(doc("a"), ownerName="Example"),
                 dict(doc("x",space="other"), ownerName="Example", creatorName="Someone Else")]
        def request(cmd, *args):
            if cmd == "search:doc" and "staff@example.org" in args:
                return dict(items=owned,hasMore=False)
            return self.request(cmd,*args)
        self.client.call.side_effect = request
        self.sync()
        self.assertEqual(self.fetched, ["a","b","x"])
        with sqlite3.connect(self.database) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM eligible").fetchone()[0], 3)
            db.execute("UPDATE preferences SET mode='excluded' WHERE id='mine'")
            self.assertEqual({r[0] for r in db.execute("SELECT id FROM eligible")}, {"a","x"})
            db.execute("UPDATE preferences SET mode='excluded' WHERE id='owner:7'")
            self.assertEqual(db.execute("SELECT count(*) FROM eligible").fetchone()[0], 0)
            self.assertEqual(db.execute("SELECT count(stored) FROM documents").fetchone()[0], 3)
            db.execute("UPDATE preferences SET mode='normal' WHERE id='owner:7'")
        owned.pop()
        self.sync()
        with sqlite3.connect(self.database) as db:
            self.assertEqual(db.execute("SELECT id FROM eligible").fetchall(), [("a",)])
        self.assertEqual(self.fetched, ["a","b","x"])

    def test_bulk_follow_is_paced_then_coalesced(self):
        self.sync()
        self.add_owner()
        with sqlite3.connect(self.database) as db:
            db.execute("INSERT INTO owners(id,contact,title) VALUES('owner:8','other@example.org','Other')")
            db.execute("INSERT INTO preferences(id) VALUES('owner:8')")
        searches = []
        def request(cmd, *args):
            if cmd == "search:doc" and "--doc-owner-ids" in args:
                searches.append(args[1])
                names = {"staff@example.org":"Example","other@example.org":"Other"}
                return dict(items=[dict(doc(names[k],space="third"),ownerName=names[k])
                                   for k in args[1].split(",")],hasMore=False)
            return self.request(cmd,*args)
        self.client.call.side_effect = request
        self.assertTrue(self.sync()["discovering"])
        self.assertFalse(docs.sync(self.root, self.pin, self.client, lambda: True)["discovering"])
        self.sync()
        self.assertEqual(searches, ["staff@example.org","other@example.org","staff@example.org,other@example.org"])
        self.assertEqual(self.fetched, ["a","b","Example","Other"])

    def test_owner_mismatch_fails_closed(self):
        self.sync()
        self.add_owner()
        def wrong(cmd,*args):
            if cmd == "search:doc" and "staff@example.org" in args:
                return dict(items=[dict(doc("x"),ownerName="Different")],hasMore=False)
            return self.request(cmd,*args)
        self.client.call.side_effect = wrong
        result = self.sync()
        self.assertFalse(result["didCheck"])
        self.assertEqual(result["failed"],1)
        self.assertEqual(self.fetched,["a","b"])

    def test_manual_refresh_stops_at_known_page_and_catches_bursts(self):
        self.sync()
        calls = []
        pages = [[doc("a")],[doc("b")]]
        def more(cmd, *args):
            if cmd != "search:doc":
                return self.request(cmd,*args)
            self.assertIn("--space-ids",args)
            n = int(args[args.index("--page")+1])
            calls.append(n)
            return dict(items=pages[n-1],hasMore=n<len(pages))
        self.client.call.side_effect = more
        self.sync()
        self.assertEqual(calls,[1])
        self.assertEqual(self.fetched,["a","b"])
        pages[:0] = [[doc("c")],[doc("d")]]
        self.sync()
        self.assertEqual(calls,[1,1,2,3])
        self.assertEqual(self.fetched,["a","b","c","d"])

    def test_manual_refresh_retries_failed_body_only(self):
        def fail_one(cmd,*args):
            if cmd == "openapi:call-api" and json.loads(args[-1])["shortcutId"] == "a":
                raise docs.SyncIssue("Unavailable")
            return self.request(cmd,*args)
        self.client.call.side_effect = fail_one
        initial = self.sync()
        self.assertEqual(initial["failed"],1)
        self.assertFalse(initial["didCheck"])
        self.client.call.side_effect = self.request
        self.assertEqual(docs.sync(self.root, self.pin, self.client, lambda: True)["failed"],1)
        self.assertEqual(self.fetched,["b"])
        self.assertEqual(self.sync()["failed"],0)
        self.assertEqual(self.fetched,["b","a"])

    def test_text_only_no_temporary_image_links(self):
        self.v = "Text ![Diagram](https://example.org/image?token=credential)"
        row = dict(id="a",title="A",created="created",modified="modified")
        item = docs.read(self.client,row)
        self.assertEqual(item["payload"]["content"][0]["text"],"Text Diagram")
        self.assertNotIn("credential",str(item))

    def test_exclude_during_read(self):
        def change(cmd, *args):
            if cmd == "openapi:call-api":
                with sqlite3.connect(self.database) as db:
                    db.execute("UPDATE preferences SET mode='excluded'")
            return self.request(cmd, *args)
        self.client.call.side_effect = change
        self.sync()
        with sqlite3.connect(self.database) as db:
            self.assertEqual(db.execute("SELECT count(stored) FROM documents").fetchone()[0], 0)
        self.assertEqual(self.fetched, ["a"])


if __name__ == "__main__":
    unittest.main()
