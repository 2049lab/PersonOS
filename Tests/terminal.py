#!/usr/bin/env python3
"""Exercise the real dashboard on a PTY with a private fixture and a recording CLI."""
from __future__ import annotations

import errno
import fcntl
import json
import os
from pathlib import Path
import pty
import re
import select
import shutil
import signal
import sqlite3
import struct
import subprocess
import sys
import tempfile
import termios
import time
import unittest


ROOT = Path(__file__).resolve().parents[1]
BINARY = ROOT / ".build/Node/personos"
CANARY = "fictional-do-not-render"
CSI = re.compile(rb"\x1b\[[0-?]*[ -/]*[@-~]")
COLOR = re.compile(rb"\x1b\[(?:\d+;)*(?:[34][0-8]|9[0-7]|10[0-7])(?:[;:]\d*)*m")

# Only the temporary sibling can receive commands. Never call a login item or Keychain.
NODE = r'''#!/usr/bin/env python3
import json, os, pathlib, sys
home = pathlib.Path(os.environ["PERSONOS_HOME"])
args = sys.argv[1:]
if args == ["status", "--json"]:
    print('{"mode":"node","delegated":true}')
elif args == ["status"]:
    print("fixture status")
elif args[:1] in (["source"], ["history"], ["setup"], ["devices"], ["folder"], ["name"], ["start"], ["stop"], ["library"]):
    pass
elif args == ["sync"] or (len(args) == 2 and args[0] == "every"):
    # Action output belongs to the helper and may contain confidential diagnostics.
    print("fictional-do-not-render", file=sys.stderr)
    if args[0] == "every":
        path = home / "Node/node.json"
        settings = json.loads(path.read_text())
        settings["interval"] = args[1]
        path.write_text(json.dumps(settings))
else:
    sys.exit(82)
with (home / "calls").open("a") as log:
    print(json.dumps(args), file=log)
'''


class Screen:
    """Keep the slave open to compare its actual line discipline after exit."""

    def __init__(self, exe: Path, env: dict[str, str], *args: str):
        self.master, self.slave = pty.openpty()
        self.original = termios.tcgetattr(self.slave)
        self.output = bytearray()
        self.monochrome = "NO_COLOR" in env
        self.size(96, 30)
        self.child = subprocess.Popen(
            [exe, *args], env=env, cwd=exe.parent, start_new_session=True,
            stdin=self.slave, stdout=self.slave, stderr=self.slave,
        )

    def size(self, columns: int, rows: int):
        fcntl.ioctl(self.slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, columns, 0, 0))

    def read(self, timeout: float) -> bool:
        if not select.select([self.master], [], [], timeout)[0]:
            return False
        chunk = os.read(self.master, 65536)
        self.output.extend(chunk)
        return bool(chunk)

    def expect(self, text: str, since: int = 0):
        deadline = time.monotonic() + 5
        while True:
            fresh = self.output[since:]
            if fresh and text.lower().encode() in CSI.sub(b"", fresh).lower():
                return
            if time.monotonic() > deadline or self.child.poll() is not None:
                raise AssertionError(f"Missing terminal update for {text!r} (exit {self.child.poll()})")
            self.read(0.05)

    def press(self, key: bytes, expect: str):
        since = len(self.output)
        os.write(self.master, key)
        self.expect(expect, since)

    def resize(self, cols: int, rows: int, expect: str):
        since = len(self.output)
        self.size(cols, rows)
        self.child.send_signal(signal.SIGWINCH)
        self.expect(expect, since)

    def finish(self, key: bytes | int = b"q"):
        if isinstance(key, int):
            self.child.send_signal(key)
        else:
            os.write(self.master, key)
        deadline = time.monotonic() + 4
        while self.child.poll() is None and time.monotonic() < deadline:
            self.read(0.05)
        if self.child.poll() is None:
            raise AssertionError("Dashboard did not exit")
        while self.read(0):
            pass
        if key == b"q" and self.child.returncode:
            raise AssertionError(f"Unexpected exit {self.child.returncode}")
        if self.original != termios.tcgetattr(self.slave):
            raise AssertionError("Terminal settings were not restored")
        for entry, leave in [(b"?1049h", b"?1049l"), (b"?25l", b"?25h"), (b"?2004h", b"?2004l")]:
            if entry not in self.output or self.output.rfind(leave) < self.output.rfind(entry):
                raise AssertionError("Screen or cursor was not restored")
        if self.monochrome and COLOR.search(self.output):
            raise AssertionError("NO_COLOR was ignored")
        if CANARY.encode() in self.output or b"\x1b]52;" in self.output:
            raise AssertionError("Private content or a terminal control escaped the fixture")

    def close(self):
        if self.child.poll() is None:
            self.child.kill()
            self.child.wait()
        os.close(self.master)
        os.close(self.slave)


class TerminalTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(prefix="PersonOS Terminal ")
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)
        self.exe = self.home / "personos"
        # Keep the recording worker beside the executable. A symlink would resolve
        # to the real worker, and a fresh Mach-O copy can stall in dyld on macOS.
        # The fixture never edits the linked file or changes its permissions.
        try:
            os.link(BINARY.resolve(strict=True), self.exe)
        except OSError as error:
            if error.errno not in (errno.EXDEV, errno.EPERM, errno.ENOTSUP):
                raise
            shutil.copy2(BINARY, self.exe)
        sibling = self.home / "personos-node"
        sibling.write_text(NODE)
        sibling.chmod(0o700)
        self.env = dict(HOME=folder.name, CFFIXED_USER_HOME=folder.name, PERSONOS_HOME=folder.name,
                        TMPDIR=folder.name, PATH=os.defpath, LANG="en_US.UTF-8",
                        TERM="xterm-256color", NO_COLOR="1")
        self.node = self.home / "Node"
        self.node.mkdir()
        self.write("role", {"mode": "node", "devices": 0})
        self.write("node", {"host": "studio.example.ts.net", "sources": ["codex", "claude"], "interval": "5m"})
        self.write("status", {
            "lastPass": time.time() - 978307200,  # Swift's default Date encoding starts in 2001.
            "sources": {
                "codex": {"eligible": 81, "staged": 5, "skipped": 1, "rejected": 0},
                "claude": {"eligible": 74, "staged": 2, "skipped": 1, "rejected": 0},
            },
            "delivered": 137, "pending": 4, "connected": True, "failures": 0,
            "transcript": CANARY,
        })

    def write(self, name: str, value: dict):
        (self.node / (name + ".json")).write_text(json.dumps(value))

    def screen(self, *args: str) -> Screen:
        screen = Screen(self.exe, self.env, *args)
        self.addCleanup(screen.close)
        screen.expect("Overview")
        return screen

    def calls(self):
        path = self.home / "calls"
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def test_noninteractive(self):
        def run(*args):
            return subprocess.run([self.exe, *args], cwd=self.home, env=self.env, timeout=5,
                                  stdin=subprocess.DEVNULL, capture_output=True)

        for args in [(), ("status",)]:
            result = run(*args)
            self.assertEqual(result.returncode, 0)
            self.assertTrue(result.stdout == b"fixture status\n")
        result = run("status", "--json")
        self.assertEqual(result.returncode, 0)
        self.assertTrue(result.stdout == b'{"mode":"node","delegated":true}\n')
        self.assertEqual(run("status", "--invalid").returncode, 82)
        self.assertTrue(b"tui" in run("--help").stdout.lower())
        non_tty = run("tui")
        self.assertNotEqual(non_tty.returncode, 0)
        self.assertTrue(non_tty.stderr or non_tty.stdout)
        self.assertEqual(self.calls(), [["status"], ["status"], ["status", "--json"]])

    def test_navigation_and_resize(self):
        screen = self.screen()
        screen.expect("137")
        report = json.loads((self.node / "status.json").read_text())
        self.write("status", dict(report, delivered=719))
        screen.press(b"r", "719")
        screen.press(b"\t", "Eligible files")
        screen.press(b"\x1b[Z", "Confirmed")
        screen.press(b"\x1b[C", "Eligible files")
        screen.press(b"\x1b[B", "Claude Code")
        screen.press(b"/", "Apply")
        screen.press(b"z", "No matches")
        screen.press(b"\x7f", "Eligible files")
        screen.press(b"claude", "/ claude")
        screen.press(b"\r", "Actions")
        screen.press(b"\x1b", "Codex")
        screen.press(b"4", "This session")
        # Bracketed paste, including Return, must not trigger actions or quit.
        screen.press(b"\x1b[200~s\rq\x1b[201~?", "Shortcuts")
        screen.press(b"\x1b", "This session")
        screen.resize(39, 11, "Resize")
        screen.resize(110, 35, "This session")
        screen.press(b"2", "Eligible files")
        screen.finish()
        self.assertEqual(self.calls(), [])

    def test_library_requires_explicit_open(self):
        for mode in ("node", "inbox"):
            self.write("role", {"mode": mode, "devices": 0})
            screen = self.screen()
            screen.expect("o Library")
            screen.press(b"?", "Open library")
            screen.press(b"\x1b", "Overview")
            screen.press(b"o", "Library closed")
            screen.finish()
        args = ["library", "search", "Paper lanterns", "--scope", "web", "--json"]
        subprocess.run([self.exe, *args], env=self.env, timeout=5, check=True)
        self.assertEqual(self.calls(), [["library"], ["library"], args])

    def test_quiet_overview_and_keyboard_menus(self):
        screen = self.screen()
        screen.expect("Quit")
        home = CSI.sub(b"", screen.output)
        self.assertIn(b"4 pending", home)
        for label in (b"Interval", b"Refresh", b"Enter  Inspect", b"1 Overview", b"Staged", b"Rejected"):
            self.assertNotIn(label, home)
        screen.press(b"?", "Refresh")
        screen.press(b"\x1b", "Confirmed")
        screen.press(b"\r", "Eligible files")
        screen.press(b"\r", "Source actions")
        screen.press(b"\x1b[B", "Change history")
        screen.press(b"\r", "History scope")
        screen.press(b"\x1b", "Eligible files")
        screen.press(b"\r", "Source actions")
        screen.press(b"\r", "Disable source")
        screen.press(b"\x1b", "Eligible files")
        screen.finish()
        self.assertEqual(self.calls(), [])

    def test_single_line_wordmark_and_quiet_start(self):
        del self.env["NO_COLOR"]
        self.env["COLORTERM"] = "truecolor"
        screen = self.screen()
        screen.expect("Quit")
        frame = CSI.sub(b"", screen.output)
        self.assertIn(b"PersonOS  /  Node", frame)
        self.assertNotIn("◢◤".encode(), frame)
        self.assertIn(b"38;2;255;106;72mOS", screen.output)
        self.assertFalse(screen.read(0.5), "Opening an idle dashboard should not animate")
        screen.resize(41, 12, "PersonOS  /  Node")
        screen.finish()
        self.assertEqual(self.calls(), [])

    def test_grouped_views_and_dialogs(self):
        screen = self.screen()
        screen.expect("Quit")
        home = CSI.sub(b"", screen.output).decode()
        for heading in ("Sync status", "Connection", "Active sources"):
            self.assertIn("╭─ " + heading, home)
        self.assertEqual(home.count("╭"), home.count("╯"))
        screen.press(b"2", "╭─ Sources")
        screen.press(b"j", "╭─ Claude Code")
        screen.press(b"\r", "╭─ Source actions")
        screen.press(b"\r", "╭─ Disable source")
        screen.press(b"\x1b", "╭─ Sources")
        screen.press(b"3", "╭─ Sync controls")
        screen.press(b"5", "╭─ Node settings")
        screen.resize(41, 12, "╭─ Node settings")
        screen.press(b"1", "╭─ Sync status")
        screen.press(b"2", "╭─ Sources")
        screen.press(b"\r", "╭─ Source actions")
        screen.finish()
        self.assertEqual(self.calls(), [])

    def test_menu_reuses_confirmation(self):
        screen = self.screen()
        screen.press(b"2", "Eligible files")
        screen.press(b"\r", "Source actions")
        screen.press(b"j", "Change history")
        screen.press(b"\r", "History scope")
        self.assertEqual(self.calls(), [])
        screen.press(b"\r", "History scope saved")
        screen.finish()
        self.assertEqual(self.calls(), [["history", "codex", "new"]])

    def test_compact_device_actions(self):
        self.write("role", {"mode":"inbox", "devices":1})
        self.write("devices", [{"id":"11111111-1111-1111-1111-111111111111", "name":"Example Mac",
                                "allowFiles":False, "allowConnections":False}])
        screen = self.screen()
        screen.resize(41, 12, "Accepted")
        screen.press(b"\r", "Example Mac")
        screen.press(b"\r", "Device actions")
        screen.press(b"j", "Allow connections")
        screen.press(b"\r", "Allow connections")
        screen.press(b"\x1b", "Example Mac")
        screen.press(b"?", "Shortcuts")
        screen.press(b"jjjjjjjjjjjjjjjj", "Quit")
        screen.finish()
        self.assertEqual(self.calls(), [])

    def test_actions_require_confirmation(self):
        screen = self.screen("tui")
        screen.press(b"i", "Scan interval")
        screen.press(b"\x1b", "Confirmed")
        screen.press(b"s", "Sync now")
        screen.press(b"\x1b", "Confirmed")
        self.assertEqual(self.calls(), [])
        screen.press(b"i", "Scan interval")
        screen.press(b"\x1b[B", "15 min")
        screen.press(b"\r", "Interval saved")
        screen.press(b"s", "Sync now")
        screen.press(b"\r", "Scan finished")
        screen.finish()
        settings = json.loads((self.node / "node.json").read_text())
        self.assertEqual(settings["interval"], "15m")
        self.assertEqual(self.calls(), [["every", "15m"], ["sync"]])

    def test_sync_rechecks_reviewed_destination(self):
        screen = self.screen()
        screen.press(b"s", "Sync now")
        self.write("node", {"host": "other.example.ts.net", "sources": ["codex"], "interval": "5m"})
        screen.press(b"\r", "Settings changed")
        screen.finish()
        self.assertEqual(self.calls(), [])

    def test_sources_and_settings_actions(self):
        screen = self.screen()
        screen.press(b"2", "DeepSeek Harness")
        screen.press(b" ", "Disable source")
        screen.press(b"\r", "Source paused")
        screen.press(b"t", "History scope")
        screen.press(b"\r", "History scope saved")
        screen.press(b"5", "Node settings")
        screen.press(b"\r", "Node name")
        screen.press(b"\x1b[200~Test Laptop\x1b[201~", "Test Laptop")
        screen.press(b"\r", "Test Laptop")
        screen.press(b"\r", "Node name saved")
        screen.press(b"p", "Start service")
        screen.press(b"\r", "Service started")
        screen.finish()
        self.assertEqual(self.calls(), [["source","disable","codex"], ["history","codex","new"],
                                       ["name","Test Laptop"], ["start"]])

    def test_folder_paste_never_submits(self):
        screen = self.screen()
        screen.press(b"a", "Add folder")
        screen.press(b"\x1b[200~/tmp/out\rq\x1b[201~" + "目录".encode(), "目录")
        self.assertNotIn(b"/tmp/out", screen.output)
        screen.press(b"\x1b", "Confirmed")
        screen.press(b"a", "Add folder")
        screen.press(b"\x1b[200~~/Documents/Demo\x1b[201~", "~/Documents/Demo")
        screen.press(b"\r", "Exclusions")
        screen.press(b"*.log, Archive\r", "Review folder")
        self.assertEqual(self.calls(), [])
        screen.press(b"\r", "Folder added")
        screen.finish()
        self.assertEqual(self.calls(), [["folder", "add", "~/Documents/Demo", "--exclude", "*.log", "--exclude", "Archive"]])

    def test_setup_with_new_only(self):
        (self.node / "role.json").unlink()
        screen = self.screen()
        screen.press(b"\r", "Host address")
        screen.press(b"studio.local\r", "Choose agents")
        screen.press(b" t", "New only")
        screen.press(b"\r", "Scan interval")
        screen.press(b"\r", "Pair this Mac")
        self.assertEqual(self.calls(), [])
        screen.press(b"\r", "Paired")
        screen.finish()
        self.assertEqual(self.calls(), [["setup", "studio.local", "5m", "codex=new"]])

    def test_cli_session_sources_need_explicit_selection(self):
        (self.node / "role.json").unlink()
        for directory in (".gemini/tmp", ".kimi-code/sessions"):
            (self.home / "fixture" / directory).mkdir(parents=True)
        screen = self.screen()
        screen.press(b"\r", "Host address")
        screen.press(b"studio.local\r", "Choose agents")
        screen.expect("Gemini CLI")
        screen.expect("Kimi CLI")
        screen.press(b"jjjjjj t", "New only")
        screen.press(b"j ", "[x] Kimi CLI")
        screen.press(b"\r", "Scan interval")
        screen.press(b"\r", "Pair this Mac")
        self.assertEqual(self.calls(), [])
        screen.press(b"\r", "Paired")
        screen.finish()
        self.assertEqual(self.calls(), [["setup", "studio.local", "5m", "gemini=new", "kimi"]])

    def test_separate_receiver_grants(self):
        peer = "11111111-1111-1111-1111-111111111111"
        self.write("role", {"mode":"inbox", "devices":1})
        self.write("devices", [{"name":"Example Mac", "id":peer,"allowFiles":False,"allowConnections":False}])
        screen = self.screen()
        screen.press(b"2", "Example Mac")
        screen.press(b"f", "Allow file uploads")
        screen.press(b"\r", "File uploads allowed")
        screen.press(b"c", "Allow connections")
        screen.press(b"\r", "Connections allowed")
        screen.finish()
        self.assertEqual(self.calls(), [["devices","files",peer,"on"], ["devices","connections",peer,"on"]])

    def test_library_read_grant_and_revocation(self):
        peer = {"name": "Guest Mac", "id": "11111111-1111-1111-1111-111111111111",
                "allowFiles": False, "allowConnections": False}
        self.write("role", {"mode": "inbox", "devices": 1})
        # An old snapshot has no read flag. The host must explicitly grant it.
        self.write("devices", [peer])
        screen = self.screen()
        screen.press(b"2", "Archive reads")
        self.assertRegex(CSI.sub(b"", screen.output), rb"Archive reads\s+Denied")
        screen.press(b"\r", "Allow library reads")
        screen.press(b"v", "signed-in user")
        screen.press(b"\x1b", "Archive reads")
        self.assertEqual(self.calls(), [])
        screen.press(b"v", "Allow library reads")
        screen.press(b"\r", "Library reads allowed")
        screen.finish()

        self.write("devices", [dict(peer, readsLibrary=True)])
        screen = self.screen()
        screen.resize(41, 12, "Library")
        screen.press(b"2", "Archive reads")
        self.assertRegex(CSI.sub(b"", screen.output), rb"Archive reads\s+Allowed")
        screen.press(b"v", "Revoke library reads")
        screen.press(b"\r", "Library reads revoked")
        screen.finish()
        self.assertEqual(self.calls(), [["devices", "read", peer["id"], flag] for flag in ("on", "off")])

    def test_read_grant_rechecks_device(self):
        peer = {"name": "Guest Mac", "id": "11111111-1111-1111-1111-111111111111",
                "allowFiles": False, "allowConnections": False}
        self.write("role", {"mode": "inbox", "devices": 1})
        self.write("devices", [peer])
        screen = self.screen()
        screen.press(b"2", "Archive reads")
        screen.press(b"v", "Allow library reads")
        self.write("devices", [dict(peer, id="22222222-2222-2222-2222-222222222222")])
        screen.press(b"\r", "Settings changed")
        screen.finish()
        self.assertEqual(self.calls(), [])

    def test_hidden_confirm_cannot_submit(self):
        screen = self.screen()
        screen.press(b"s", "Sync now")
        screen.resize(29, 10, "Resize")
        os.write(screen.master, b"\r")
        # q must still work, without submitting the hidden confirmation.
        screen.finish()
        self.assertEqual(self.calls(), [])

    def test_dashboard_refuses_linked_inbox(self):
        self.write("role", {"mode": "inbox", "devices": 1})
        other = self.home / "other.sqlite3"
        other.touch()
        (self.home / "PersonOS.sqlite3").symlink_to(other)
        screen = self.screen()
        screen.expect("Inbox statistics unavailable")
        screen.finish()
        self.assertEqual(other.stat().st_size, 0)
        self.assertEqual(self.calls(), [])

    def test_inbox(self):
        self.write("role", {"mode": "inbox", "devices": 2})
        (self.node / "node.json").unlink()
        (self.node / "status.json").unlink()
        db = sqlite3.connect(self.home / "PersonOS.sqlite3")
        self.addCleanup(db.close)
        db.execute("PRAGMA journal_mode=WAL")
        with db:
            db.execute("CREATE TABLE studio_origins(device TEXT, source TEXT, item TEXT)")
            db.executemany("INSERT INTO studio_origins VALUES(?,?,?)",
                           [(CANARY, f"source-{i % 97}", str(i)) for i in range(713)])
            # Two devices can deliver the same session.
            db.execute("INSERT INTO studio_origins VALUES('other', 'source-0', '0')")
            db.execute("CREATE TABLE audit(stamp REAL, channel TEXT, action TEXT)")
            db.execute("INSERT INTO audit VALUES(?, 'access', ?)", (time.time(), "Mac 同步 · " + CANARY))
        screen = self.screen()
        screen.expect("Devices")
        screen.expect("713")
        with db:
            db.execute("INSERT INTO studio_origins VALUES('other', 'source-0', '713')")
        screen.press(b"r", "714")
        screen.press(b"2", "Archive reads")
        screen.finish()
        # Inspecting a closed archive must not create new WAL or SHM files.
        db.close()
        before = set(self.home.glob("PersonOS.sqlite3-*"))
        screen = self.screen()
        screen.expect("714")
        screen.finish()
        self.assertEqual(set(self.home.glob("PersonOS.sqlite3-*")), before)
        self.assertEqual(self.calls(), [])

    def test_unpaired_ignores_previous_settings(self):
        (self.node / "role.json").unlink()
        screen = self.screen()
        screen.expect("personos pair")
        screen.finish()
        self.assertFalse(b"studio.example.ts.net" in screen.output)
        self.assertEqual(self.calls(), [])

    def test_host_control_characters(self):
        self.write("node", {"host": "studio\x1b]52;c;AAAA\x07.local", "sources": ["codex"], "interval": "5m"})
        screen = self.screen()
        screen.expect("node.json")
        screen.press(b"s", "Sync now")
        screen.press(b"\r", "Resolve")
        screen.finish()
        self.assertEqual(self.calls(), [])

    def test_interrupt_restores_terminal(self):
        for key in (b"\x03", b"\x04", signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            with self.subTest(key=key):
                self.screen().finish(key)


if __name__ == "__main__":
    if len(sys.argv) > 1 and not sys.argv[1].startswith("-"):
        BINARY = Path(sys.argv.pop(1)).resolve()
    if not BINARY.is_file():
        raise SystemExit("Build personos first, or supply a path to its executable.")
    unittest.main(verbosity=2)
