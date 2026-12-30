"""Fictional, isolated Tianxiang scenario. No credentials, network or live connector."""
import json
import sqlite3
import sys
import tempfile
import unittest
from collections import Counter
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Mac/Kristal"), str(ROOT / "Hub/connectors/weflow/worker"), str(ROOT / "Tests")]
import story_sources
import story_index
import stories
import wechat_sync
import test_attribution_review as editor

BASE = 1740873600000


def wechat(root, pin="c" * 64, alias="天香", chat="wx-chat"):
    folder = root / "WeChat"
    (folder / pin).mkdir(exist_ok=True, parents=True)
    for key in ("connected", "enabled"):
        (folder / key).write_text(pin)
    path = folder / pin / "progress.sqlite3"
    with closing(sqlite3.connect(path)) as db, db:
        wechat_sync.setup(db)
        wechat_sync.discover(db, {chat: (alias, "1", "私聊", 0), "group": ("天香", "2", "群聊", 1)})
        for key in (chat, "group"):
            info = db.execute("select * from eligible where id=?", (key,)).fetchone()
            for n, (direction, words) in enumerate([
                (2, "我给你带了晚饭，记得休息。"),
                (1, "我是 Hi 上的天香，明天继续「青岚航线」的白鹭岛样线复核。"),
                (1, "我给你留了晚饭，记得吃饭，别太累了。"),
            ]):
                row = dict(id=f"msg-{n}", sentAtUnixMs=BASE+n, kind="text", direction=direction,
                           conversationId=key, senderId="peer" if direction == 1 else "self", text=words)
                db.execute("insert or replace into messages values(?,?,?,?,?,?)",
                           (key, *wechat_sync.flow_message(row, info)[:-1]))
    return path


def export():
    peer, owner = "ou_contact", "ou_owner"
    rows = []
    for i, (sender, words) in enumerate([
        (owner, "本周版本我来拍板，周五前必须发布。"),
        (peer, "「青岚航线」的白鹭岛样线复核，我今天负责验收。"),
        (peer, "「青岚航线」的「观测浮标」方案本周交付。"),
    ]):
        rows.append(dict(message_id=f"om_message{i}", chat_id="oc_dialog", create_time=str(BASE+1000+i),
                         msg_type="text", sender=dict(id=sender, id_type="open_id"),
                         body=dict(content=json.dumps({"text": words}))))
    return json.dumps(dict(source="feishu", version=1, owner_open_id=owner,
                           chats=[dict(chat_type="p2p", chat_id="oc_dialog", peer_open_id=peer,
                                       peer_name="香香", messages=rows)]), ensure_ascii=False)


def build(root, index, stamp):
    fixture = editor.Review()
    fixture.account = "a" * 64
    items = []
    for day, peer, alias, words in [
        (1, "work-a", "小香", "白鹭岛样线复核后请确认「观测浮标」方案。"),
        (2, "work-a", "天香", "「青岚航线」的版本我来拍板，周五前必须交付。"),
        (3, "work-b", "天香", "本月「合唱排练」订在音乐厅，带好谱子。"),
    ]:
        entry = fixture.chat(day, peer, alias)
        entry["payload"]["messages"][1]["content"][0]["text"] = words
        entry["payload"]["messages"][0]["content"][0]["text"] = "方案我来拍板，周五前必须交付。"
        items.append(entry)
    with patch("story_sources.libraries", return_value=[("Hi", root / fixture.account / "Kristal", {"allowed"})]), \
            patch("story_sources.original_items", return_value=items), patch("story_index.records", return_value=[]):
        rows = list(story_sources.inputs(root, root, Counter(), attribution=True))
        story_index.publish(index, stamp, rows, None, {}, Counter())
    return wechat(root)


class CrossPlatform(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.index = self.root / "TiMem/engine/index.sqlite3"
        self.index.parent.mkdir(parents=True)
        self.stamp = self.enterContext(patch("stories.signature", return_value="edition"))
        self.live = build(self.root, self.index, "edition")

    call, edit, page = editor.Review.call, editor.Review.edit, editor.Review.page

    def test_tianxiang_cross_platform_group_original_and_revoke(self):
        first = self.page()
        page = self.edit(first, "importFeishu", value=export())
        self.assertTrue(page["importedFeishu"])
        self.assertCountEqual([p["name"] for p in page["people"]], ["Hi", "Hi", "WeChat", "FeishuImport"])
        wx = next(p for p in page["people"] if p["name"] == "WeChat")
        hi = next(p for p in page["people"] if len(p["evidence"]) == 2)
        fs = next(p for p in page["people"] if p["name"] == "FeishuImport")
        link = self.edit(page, "merge", [wx["id"]], hi["id"])
        all_three = self.edit(link, "merge", [fs["id"]], hi["id"])
        self.assertEqual(sum(p["parent"] == hi["id"] for p in self.page()["people"]), 3)
        for p in (wx, fs):
            e = p["evidence"][0]
            original = self.call("person_original", id=e["source"])
            self.assertIn(e["quote"], [x["quote"] for x in original["conversation"]])
            self.assertTrue(any(x["me"] for x in original["conversation"]))
        with closing(sqlite3.connect(self.live)) as db, db:
            db.execute("update preferences set mode='excluded'")
        self.assertEqual(self.call("person_original", id=wx["evidence"][0]["source"])["status"], "changed")
        self.edit(all_three, "split", [wx["id"]], status="changed")
        current = self.page()
        self.assertNotIn("WeChat", str(current))
        self.assertNotIn("FeishuImport", str(self.edit(current, "removeFeishu")))
        self.assertFalse(self.page()["canUndo"])
        self.assertFalse((self.root / "Insights/PersonFeishu.json").exists())
        self.assertNotIn("晚饭".encode(), self.index.read_bytes())
        self.assertNotIn("晚饭", (self.root / "Insights/Attribution.json").read_text())

    def test_wechat_pins_two_sided_direction_and_import_are_independent(self):
        page = self.page()
        old = next(p["id"] for p in page["people"] if p["name"] == "WeChat")
        path = wechat(self.root, "d"*64)
        self.assertNotIn(old, str(self.page()))
        with closing(sqlite3.connect(path)) as db, db:
            db.execute("delete from messages where mid='msg-0'")
        self.assertNotIn("WeChat", str(self.page()))
        (self.root / "WeChat/enabled").unlink()
        path = self.root / "WeChat/Imported/messages.sqlite3"
        path.parent.mkdir()
        with closing(sqlite3.connect(path)) as db, db:
            db.executescript("""
                create table owner(id,account);
                create table chats(id,title,kind);
                create table messages(chat,mid,sent,sender,body,category,direction);
                insert into chats values('p','天香',1);
                insert into messages values('p','1',7000,'我','今天有空吗','text',2);
                insert into messages values('p','2',8000,'小香','晚饭一起吃吧','text',1);
            """)
            db.execute("insert into owner values(1,?)", ("e" * 64,))
        imported = next(p for p in self.page()["people"] if p["name"] == "WeChatImport")
        self.assertEqual(imported["title"], "天香")
        self.assertEqual(imported["evidence"][0]["previousAlias"], "小香")
        path.unlink()
        self.assertNotIn(imported["id"], str(self.page()))

    def test_feishu_history_and_bad_import(self):
        page = self.edit(self.page(), "importFeishu", value=export())
        self.edit(page, "importFeishu", value=export().replace("p2p", "group"), status="invalid")
        self.edit(page, "importFeishu", value=export().replace("ou_contact", "ou_owner"), status="invalid")
        self.assertEqual(self.page(), page)
        path = self.root / "Insights/PersonFeishu.json"
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        self.assertNotIn("ou_contact", path.read_text())
        self.edit(page, "removeFeishu")
        fixture = editor.Review()
        fixture.account = story_sources.digest("ou_owner")
        item = fixture.chat(1, "ou_contact", "香香")
        item["payload"]["context_info"]["chat_type"] = "p2p"
        with patch("story_sources.libraries", return_value=[("Feishu", self.root / fixture.account / "Kristal", None)]), \
                patch("story_sources.original_items", return_value=[item]), patch("story_index.records", return_value=[]):
            rows = list(story_sources.inputs(self.root, self.root, Counter(), attribution=True))
            story_index.publish(self.index, "edition", rows, None, {}, Counter())
        f = next(p for p in self.page()["people"] if p["name"] == "飞书")
        self.assertEqual(f["id"], next(p["id"] for p in page["people"] if p["name"] == "FeishuImport"))


if __name__ == "__main__":
    unittest.main()
