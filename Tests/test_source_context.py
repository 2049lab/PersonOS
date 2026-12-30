"""Mixed source scopes use one real Kristal context and the same cited windows."""
import sys
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_original_search import Embeddings, search


class SourceContext(unittest.TestCase):
    def test_unrelated_reading_change_reuses_local_rows_until_source_changes(self):
        sources = search.search_sources
        chat = "wc-" + "b"*64
        message = dict(item=chat, version=1, channel="wechat", kind="wechat", chunks=["river"])
        with tempfile.TemporaryDirectory() as folder, closing(search.DesktopSearch(Path(folder), Embeddings())) as worker:
            archive = worker.archive = Path(folder)/"archive"
            with (patch.object(search.search_wechat, "stamp", return_value="one") as generation,
                  patch.object(search.search_wechat, "rows", return_value=[message]) as rows):
                first = worker.snapshot()
                version, catalog, readings = sources._view(Path(folder), archive, True, rows=True)
                with patch.object(sources, "_view", return_value=(version + "new", catalog, readings)):
                    refreshed = worker.snapshot()
                    self.assertNotEqual(first.stamp, refreshed.stamp)
                    self.assertEqual(first.items, refreshed.items)
                    rows.assert_called_once()
                    generation.return_value = "two"
                    rows.return_value = []
                    self.assertFalse(worker.snapshot().items)
                    self.assertEqual(rows.call_count, 2)

    def test_scoped_context_and_withdrawal_without_an_archive(self):
        with tempfile.TemporaryDirectory() as folder, closing(search.DesktopSearch(Path(folder), Embeddings())) as worker:
            chat, video = "wc-" + "a"*64, "gm-" + "b"*64
            title = "示例群 · Alice\n"
            message = dict(item=chat, version=2**51, channel="wechat", kind="wechat", title="示例群",
                           chunks=[title + "海港码头有一条船 W78T"], header=len(title), locator={"sent": 42})
            gallery = dict(item=video, version=2, channel="gallery", kind="video", title="示例视频",
                           chunks=["画面", "码头 W78T"], locator=dict(id="photo-id", sha="gallery"),
                           parts=[dict(text="画面", label="分类"), dict(text="码头 W78T", label="字幕", seconds=3.5)])
            request = dict(archive=folder+"/absent", readings=False, limit=5, allowed={}, term="W78T", excluded=[])
            with (patch.object(search.search_wechat, "stamp", return_value="a") as stamp,
                  patch.object(search.search_media, "stamp", return_value="b"),
                  patch.object(search.search_wechat, "rows", return_value=[message]) as rows,
                  patch.object(search.search_media, "rows", return_value=[gallery])):
                def results(sources, **kwargs):
                    return {h["item"]: h["source"] for h in worker.call(dict(request, sources=sources, **kwargs))["hits"]}
                self.assertEqual(results(["wechat", "video"])[video]["seconds"], 3.5)
                self.assertEqual(results(["wechat"])[chat]["text"], "海港码头有一条船 W78T")
                self.assertEqual(results(["photo"]), {})
                self.assertEqual(results([], allowed={chat: message["version"]}), {})
                self.assertEqual(results(["wechat"], excluded=[chat]), {})
                self.assertFalse(worker.call(request)["hits"])
                self.assertIn(chat, results(["wechat"], term="坐船"))
                self.assertIn("海港码头有一条船 W78T", worker.shared.embedder.documents)
                self.assertFalse(any("Alice" in t for t in worker.shared.embedder.documents))
                self.assertIn(chat, results(["wechat"], term="Alice"))
                rows.return_value = []
                stamp.return_value = "expired"
                self.assertEqual(results(["wechat"]), {})
                self.assertEqual(set(results(["video"])), {video})
                self.assertNotIn(chat, worker.shared.ready)


if __name__ == "__main__":
    unittest.main()
