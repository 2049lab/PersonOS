"""Local Sayver playback checks with a synthetic cache, MCP response and player."""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from contextlib import closing
from importlib.util import find_spec
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Scripts/sayver"))
import channels
import collect
import mcp
import playback
import project
import view


class Playback(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.db = collect.open_store(self.root / "test.sqlite3")
        self.addCleanup(self.db.close)
        collect.mark(self.db, "disabled", [])
        self.rid = "00000000-0000-4000-8000-000000000001"
        self.key = project.digest(self.rid)[:16]
        # The directory's duration excludes gaps, whereas play_audio uses elapsed time.
        collect.put(self.db, "recording", self.rid, dict(started_at=1000, ended_at=4000, duration_ms=1000))
        self.client = Mock(tools={"play_audio"}, scopes={"audio:read"})
        self.reply = dict(recording_id=self.rid, start_ms=1200, end_ms=2200, size_bytes=3, audio=b"abc")
        self.client.call.return_value = self.reply
        self.player = self.enterContext(patch.object(playback.subprocess, "run"))

    def play(self, at_ms=1234):
        playback.play(self.db, self.client, self.key, at_ms)

    def test_relative_time_and_cleanup(self):
        paths = []

        def run(args, *, check, timeout):
            self.assertEqual(args[0], "/usr/bin/afplay")
            self.assertTrue(check)
            self.assertEqual(timeout, 61)
            path = Path(args[1])
            paths.append(path)
            self.assertEqual(path.read_bytes(), b"abc")
            self.assertEqual(path.stat().st_mode & 0o077, 0)

        self.player.side_effect = run
        self.play()
        self.client.call.assert_called_once_with("play_audio", recording_id=self.rid, at_ms=1234)
        self.player.assert_called_once()
        self.assertFalse(paths[0].exists())

    def test_failure_and_timeout_remove_audio(self):
        for error in (subprocess.TimeoutExpired("afplay", 61), subprocess.CalledProcessError(1, "afplay")):
            with self.subTest(error=error):
                self.player.side_effect = error
                with self.assertRaises(mcp.Failure):
                    self.play()
                self.assertFalse(Path(self.player.call_args.args[0][1]).exists())

    def test_disabled_and_missing_permission_do_not_fetch(self):
        collect.mark(self.db, "disabled", ["audio"])
        with self.assertRaisesRegex(mcp.Failure, "audio-disabled"):
            self.play()
        collect.mark(self.db, "disabled", [])
        self.client.scopes.clear()
        with self.assertRaises(mcp.Failure):
            self.play()
        self.client.scopes.add("audio:read")
        self.client.tools.clear()
        with self.assertRaises(mcp.Failure):
            self.play()
        self.client.call.assert_not_called()

    def test_invalid_offset_or_ambiguous_key_do_not_fetch(self):
        for value in (-1, True, 0.5, "100", None, 3000, 2**63):
            with self.subTest(value=value), self.assertRaises(mcp.Failure):
                self.play(value)
        for key in (None, "", self.rid, self.key + "0", "0" * 16):
            with self.subTest(key=key), self.assertRaises(mcp.Failure):
                playback.play(self.db, self.client, key, 0)
        collect.put(self.db, "recording", "second", dict(started_at=1))
        with patch.object(project, "digest", return_value=self.key), self.assertRaises(mcp.Failure):
            self.play()
        self.client.call.assert_not_called()

    def test_validate_before_playing(self):
        large = b"x" * (8 * 1024 * 1024 + 1)
        for change in (
            dict(recording_id="other"), dict(start_ms=-1), dict(start_ms=1235), dict(start_ms=False),
            dict(end_ms=1234), dict(end_ms=1200), dict(end_ms=3001), dict(end_ms=2200.0),
            dict(size_bytes=4), dict(size_bytes=3.0), dict(audio=b"", size_bytes=0),
            dict(audio="abc"), dict(audio=large, size_bytes=len(large)), dict(status="unavailable"),
        ):
            with self.subTest(fields=list(change)), self.assertRaises(mcp.Failure):
                self.client.call.return_value = {**self.reply, **change}
                self.play()
        for status in ("review_pending", "pending", "unavailable", "version_changed"):
            with self.subTest(status=status), self.assertRaises(mcp.Failure):
                self.client.call.return_value = dict(status=status)
                self.play()
        self.player.assert_not_called()

    def test_inconsistent_local_directory_does_not_fetch(self):
        for row in (
            dict(recording_id="other", started_at=1000),
            dict(started_at=-1),
            dict(started_at=1000, ended_at=900),
        ):
            collect.put(self.db, "recording", self.rid, row)
            with self.subTest(row=row), self.assertRaises(mcp.Failure):
                self.play()
        self.client.call.assert_not_called()

    def test_open_recording_and_inclusive_start(self):
        collect.put(self.db, "recording", self.rid, dict(started_at=1000, ended_at=None, duration_ms=0))
        self.client.call.return_value = {**self.reply, "start_ms": 0}
        self.play(0)
        self.client.call.assert_called_once_with("play_audio", recording_id=self.rid, at_ms=0)
        self.player.assert_called_once()

    def test_timeout_covers_watch_audio_but_is_bounded(self):
        collect.put(self.db, "recording", self.rid, dict(started_at=1000, ended_at=None))
        for duration in (1_200_000, 1_200_001):
            with self.subTest(duration=duration):
                self.client.call.return_value = {**self.reply, "start_ms": 0, "end_ms": duration}
                self.play()
                self.assertEqual(self.player.call_args.kwargs["timeout"], 1260)

    def test_search_index_exposes_days_without_copying_sentences_or_disabled_sources(self):
        self.enterContext(patch.object(view, "STATE", self.root))
        start = 1704124799000  # 2024-01-01 23:59:59 in Shanghai.
        collect.put(self.db, "recording", self.rid, dict(started_at=start, duration_ms=60000))
        lines = [dict(start_ms=i * 10, text="private-sentence") for i in range(5000)]
        collect.put(self.db, "transcript", self.rid, dict(rows=lines))
        collect.put(self.db, "transcript", "orphan", dict(rows=lines[:1]))
        rows = project.all_rows(self.db)
        rows.append(project.row(collect.archive_zone(self.db), "letter", "l", "2024-01-03", start, "date", "title", "private-letter"))

        def render(disabled):
            collect.mark(self.db, "disabled", disabled)
            view.refresh(self.db, rows, dict(disabled=disabled))
            script = (self.root / "data.js").read_text()
            self.assertNotIn("private-", script)
            self.assertNotIn(self.rid, script)
            return json.loads(script.removeprefix("window.sayver=").removesuffix(";\n"))

        data = render(["letter"])
        self.assertEqual(list(data["texts"]), [self.key])
        self.assertEqual(data["rows"][0]["meta"]["days"], {"2024-01-01": 0, "2024-01-02": 100})
        self.assertEqual(len(list((self.root / "texts").glob("*.js"))), 1)
        self.assertNotIn("days", render(["letter", "transcript"])["rows"][0]["meta"])
        self.assertEqual(render(["letter", "recording"])["rows"], [])
        self.assertFalse(list((self.root / "texts").glob("*.js")))

    def test_recording_day_uses_the_offset_at_each_turn(self):
        self.enterContext(patch.object(view, "STATE", self.root))
        collect.mark(self.db, "timezone", "America/New_York")
        # 01:30 EST and then 00:00 EDT the next day, 21.5 elapsed hours apart.
        collect.put(self.db, "recording", self.rid, dict(started_at=1741501800000, duration_ms=77400000))
        collect.put(self.db, "transcript", self.rid, dict(rows=[
            dict(start_ms=0, text="first"), dict(start_ms=77400000, text="second")
        ]))
        view.refresh(self.db, project.all_rows(self.db), {})
        script = (self.root / "data.js").read_text()
        data = json.loads(script.removeprefix("window.sayver=").removesuffix(";\n"))
        self.assertEqual(data["timezone"], "America/New_York")
        self.assertEqual(data["rows"][0]["meta"]["days"], {"2025-03-09": 0, "2025-03-10": 1})

    def test_timeline_keeps_exact_offsets_and_removes_disabled_text(self):
        collect.put(self.db, "transcript", self.rid, dict(rows=[
            dict(start_ms=1234, end_ms=1280, speaker_label="A", text="</script>"),
        ]))
        self.enterContext(patch.object(view, "STATE", self.root))

        def render():
            view.refresh(self.db, project.all_rows(self.db), dict(disabled=sorted(channels.disabled(self.db))))
            script = (self.root / "data.js").read_text()
            self.assertNotIn(self.rid, script)
            return json.loads(script.removeprefix("window.sayver=").removesuffix(";\n"))

        data = render()
        self.assertEqual(data["rows"][0]["meta"]["recording"], self.key)
        path = self.root / "texts" / data["texts"][self.key]
        self.assertIn('[1234,"A",', path.read_text())
        self.assertNotIn("</script>", path.read_text())
        collect.mark(self.db, "disabled", ["transcript"])
        self.assertEqual(render()["texts"], {})
        self.assertFalse(path.exists())
        self.client.call.assert_not_called()
        self.player.assert_not_called()


@unittest.skipUnless(find_spec("playwright"), "requires Playwright with Chromium")
class Timeline(unittest.TestCase):
    def test_local_search_context_and_links(self):
        from playwright.sync_api import expect, sync_playwright

        root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.enterContext(patch.object(view, "STATE", root))
        for name in ("index.html", "view.js", "view.css"):
            shutil.copyfile(Path(view.__file__).with_name(name), root / name)
        db = self.enterContext(closing(collect.open_store(":memory:")))
        collect.mark(db, "disabled", ["audio"])
        start = 1704124799000
        collect.put(db, "recording", "r", dict(started_at=start, duration_ms=60000))
        turns = [dict(start_ms=i * 10, text="散步" if i == 123 else "上下文") for i in range(500)]
        collect.put(db, "transcript", "r", dict(rows=turns))
        recording, = project.all_rows(db)
        zone = collect.archive_zone(db)
        letter = project.row(zone, "letter", "l", "2024-01-03", start, "日期", "出行", "一起散步")
        stats = dict(checked=project.instant(start, zone), grant_expires=project.instant(start + 60000, zone),
                     unavailable=[], tools=4, requests=3)
        view.refresh(db, [recording, letter], stats)
        view.health(dict(stats, disabled=["audio"], history_before="2023-12-28"))
        session = self.enterContext(sync_playwright())
        if not Path(session.chromium.executable_path).exists():
            self.skipTest("Chromium is not installed")
        browser = session.chromium.launch(executable_path=session.chromium.executable_path)
        self.addCleanup(browser.close)
        page = browser.new_page()
        errors = []
        page.on("pageerror", lambda exc: errors.append(str(exc)))
        page.goto((root / "index.html").as_uri() + "#" + letter["id"][:24])
        page.fill("#query", "散步")
        expect(page.locator("#list .excerpt")).to_have_count(2)
        page.locator("#list button").filter(has_text="原话").click()
        expect(page.locator(".target mark")).to_have_text("散步")
        expect(page.locator("#copy, button[data-at]")).to_have_count(0)
        link = "#" + recording["id"][:24] + "@1230"
        self.assertTrue(page.url.endswith(link))
        page.select_option("#date", "2024-01-02")
        expect(page.locator("#list .excerpt")).to_have_count(1)
        page.fill("#query", "上下文")
        expect(page.locator("#total")).to_have_text("399 条")
        self.assertEqual(page.locator("[data-hit]").count(), 60)
        self.assertLessEqual(page.locator("#words p").count(), 100)
        page.fill("#query", "散步")
        page.fill("#query", "未命中")
        expect(page.locator("#detail")).to_contain_text("没有找到匹配内容")
        page.evaluate("value => location.hash = value", link + "1")
        expect(page.locator("#words")).to_contain_text("没有这个时间点")
        page.evaluate("value => location.hash = value", link)
        expect(page.locator(".target span")).to_have_text("散步")
        page.click("#status")
        expect(page.locator("#coverage")).to_contain_text("2024-01-02 00:00:59")
        expect(page.locator("#coverage")).to_contain_text("下一轮从 2023-12-28 往前查")
        self.assertEqual(errors, [])


if __name__ == "__main__":
    unittest.main()
