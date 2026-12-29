"""Fictional documents and temporary, marked imports only."""
import json
import math
import sqlite3
import sys
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import doc_mining as dm


class MiningTests(unittest.TestCase):
    def test_markdown_only_counts_visible_prose(self):
        source = """
---
name: hiddenfront
---
# Summary
[Forest](https://example.invalid/hiddenpath) and **API** AI
[river][ref]
[ref]: https://example.invalid/file
![hidepic](assets/privatepic.png)
<img alt="hiddenalt" src="/path/to/picture.jpg"> <b>meadow</b>
<!-- hiddencomment -->
~~~python
  print('hiddenfence')
~~~
    hiddenindent = 1
```js
hiddenjs()
```
`hiddeninline` https://host.invalid/secretpath /private/hiddenfolder/bad.md
C:\\sensitive\\hiddenpath.txt ./assets/ghost.png docs/nested/output.txt
"""
        parsed = dm.mine([(1, "x", "Summary", source)])
        terms = {t["word"] for t in parsed["terms"]}
        self.assertTrue({"forest", "api", "ai", "river", "meadow"} <= terms, terms)
        for key in ("hidden", "private", "secretpath", "assets", "ghost", "nested", "example", "hidepic"):
            self.assertNotIn(key, str(parsed))

    def test_literal_terms_are_not_removed_and_title_is_not_body(self):
        result = dm.mine([(0, "r", "titleonly.md", "MD MD markdown 我们\nhttps://hidden.invalid/path"),
                          (1, "s", "other.pdf", "MD forest")])
        self.assertEqual(result["suppressed"], [])
        terms = {t["word"]: t["df"] for t in result["terms"]}
        self.assertEqual(terms, {"md": 2, "markdown": 1, "forest": 1, "我们": 1})
        self.assertNotIn("titleonly", str(result))
        self.assertNotIn("hidden", str(result))
        self.assertNotIn("pdf", str(result))

    def test_complete_chinese_phrases_do_not_emit_each_interior_pair(self):
        result = dm.mine([(1, "k", "森林保护计划", "森林保护，森林保护。推进海洋生态治理，维护海洋生态平衡。")])
        terms = {row["word"]: row for row in result["terms"]}
        self.assertEqual(terms["森林保护"]["both"], 1)
        self.assertIn("海洋生态", terms)
        self.assertFalse({"林保", "洋生", "生态", "保护"} & terms.keys())

    def test_frequency_title_blind_spot_and_denominators(self):
        docs = [(1, "private-id", "Cedar", "# Cedar\ncedar elm elm"),
                (2, "b", "Maple", "cedar"), (3, "c", "", "elm"), (4, "d", "Title", "# Title")]
        result = dm.mine(docs)
        self.assertEqual(result, dm.mine(docs[::-1]))
        self.assertEqual([result[k] for k in ("n", "bodies", "titled", "blind_docs")], [4, 3, 2, 2])
        terms = {t["word"]: t for t in result["terms"]}
        self.assertEqual(terms["cedar"], dict(word="cedar", df=2, both=1, blind=1))
        self.assertEqual(terms["elm"], dict(word="elm", df=2, both=0, blind=1))
        self.assertEqual(len(result["tfidf"]), 3)
        top = result["tfidf"][0]["terms"][0]
        self.assertEqual((top["word"], top["tf"]), ("elm", 2))
        self.assertAlmostEqual(top["score"], (1 + math.log(2)) * (1 + math.log(4 / 3)), places=5)
        self.assertNotIn("private-id", str(result))
        self.assertNotIn("cedar elm", str(result))
        self.assertEqual(dm.mine([])["near"]["possible"], 0)

    def test_near_and_redaction(self):
        body = "Cedar maple orchard woodland coastal river valley meadow forest northern islands. " * 3
        docs = [(1, "a", "A", body), (2, "b", "B", body + " test"),
                (3, "c", "C", "你好世界桃子西瓜香蕉橘子小树山川河流" * 5),
                (4, "d", "D", "password: zebra\nhttps://bad.invalid/red\nivy@example.invalid\n密钥 青松\n")]
        r = dm.mine(docs)
        self.assertEqual(r["near"]["eligible"], 3)
        self.assertEqual((r["near"]["possible"], r["near"]["compared"], r["near"]["count"]), (3, 3, 1))
        for term in ("zebra", "invalid", "ivy", "青松"):
            self.assertNotIn(term, str(r))
        self.assertEqual(dm.mine([(0, "a", "", "word " * 10000)])["truncated"], 1)
        json.dumps(r, allow_nan=False)

    def test_import_marks_and_privacy(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            archive = root / "archive"
            archive.mkdir()
            (archive / "kristal.db").touch()
            with closing(sqlite3.connect(root / "PersonOS.sqlite3")) as db:
                db.executescript("CREATE TABLE policy(key,value); CREATE TABLE import_marks(item PRIMARY KEY,digest);")
                items = []
                sources = ["文件", "文件夹", "本地文件夹", "笔记", "健康记录", "通讯录", "知识库", "邮件", "短信",
                           "浏览器书签", "日历", "会议转写", "表格", "文件", "文件", "文件", "文件"]
                for idx, source in enumerate(sources):
                    key = ("file-" if source in ("文件", "文件夹") else "folder-" if source == "本地文件夹"
                           else "record-") + f"{idx:064x}"
                    if idx != 13:
                        db.execute("INSERT INTO import_marks VALUES (?,?)", (key, "digest"))
                    text = "sensitive" if idx in (4, 5, 6) or idx >= 13 else "marble marble"
                    items.append(dict(kind="document", subtype="doc", visibility="app", withheld=idx == 14,
                                      metadata=dict(kind="file", source=source, channel="files" if idx != 15 else "browser", id=key),
                                      external_id="po-" + dm.sources.digest(key), occurred_at="2024-02-01T12:00:00Z",
                                      payload=dict(title="Example", content=[dict(type="text", text=text, withheld=idx == 16)])))
                db.commit()
                with patch.object(dm.sources, "original_items", return_value=items) as open_items:
                    result = dm.imports(root, archive)
                    self.assertEqual(set(result), set(sources) - {"知识库"})
                    self.assertEqual(result["健康记录"], dict(n=1, structural=True, mine=None))
                    self.assertIsNone(result["通讯录"]["mine"])
                    self.assertEqual(result["文件"]["mine"]["bodies"], 1)
                    self.assertNotIn("sensitive", str(result))
                    db.execute("INSERT INTO policy VALUES('files','off')")
                    db.commit()
                    open_items.reset_mock()
                    self.assertEqual(dm.imports(root, archive), {})
                    open_items.assert_not_called()


if __name__ == "__main__":
    unittest.main()
