"""Account-bound read-only CLI clients and local resource preferences."""
from __future__ import annotations

import fcntl
import hashlib
import json
import os
import re
import sqlite3
import subprocess
import sys
from contextlib import contextmanager
from pathlib import Path

from kristal import KristalError

CADENCE = json.loads(Path(__file__).with_name("sync_defaults.json").read_text())
DAY = 86400
APP = "personos"
USER = "local"


class SyncIssue(Exception):
    """Only fixed, non-content messages cross the process boundary."""

    def __init__(self, message: str, *, reason: str = "other"):
        super().__init__(message)
        self.reason = reason


def cli_failure(value: object) -> SyncIssue:
    # The CLI places a bracketed error code at the start of a JSON error.
    # Diagnostic text can include private URLs or arguments. Never forward it.
    message = value.get("error") if isinstance(value, dict) else None
    match = re.match(r"^\[(\d{7})\](?:\s|$)", message) if isinstance(message, str) else None
    code = match[1] if match else None
    if code in {"1001002", "1001003"}:
        return SyncIssue("请检查 Hi 登录状态和访问权限。", reason="permission")
    if code in {"1002001", "1002006"}:
        return SyncIssue("Hi 网络请求失败，稍后重试。", reason="network")
    if code == "1002005":
        return SyncIssue("Hi 请求超时，稍后重试。", reason="timeout")
    return SyncIssue("Hi 查询失败，请检查网络和本机登录状态。")


def digest(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()


def position(value: object) -> int:
    if not str(value).isascii() or not str(value).isdecimal():
        raise SyncIssue("Hi 返回的位置无效，已保留上次进度。")
    return int(value)


class Client:
    def __init__(self, executable: Path, home: Path):
        self.executable = executable
        self.env = {"HOME": str(home), "PATH": f"{executable.parent}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
                    "LANG": "en_US.UTF-8"}

    def call(self, command: str, *args: str) -> dict:
        try:
            response = subprocess.run([self.executable, command, *args], env=self.env, cwd="/",
                                      stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                      timeout=35 if command == "docs:get" else 15, check=False)
            value = json.loads(response.stderr if response.returncode else response.stdout)
            if not response.returncode and isinstance(value, dict) and value.get("success", True) is True:
                return value
            raise cli_failure(value)
        except subprocess.TimeoutExpired:
            raise SyncIssue("Hi 请求超时，稍后重试。", reason="timeout") from None
        except (OSError, ValueError, subprocess.SubprocessError):
            pass
        raise cli_failure(None)

    def account(self) -> str:
        value = self.call("search:me").get("xhsContactId")
        if not isinstance(value, str) or not value:
            raise SyncIssue("未识别到 Hi 账号，请先登录 Hi CLI。", reason="permission")
        return value.casefold()

    def page(self, command: str, *args: str) -> list[dict]:
        data = self.call(command, *args)
        if data.get("success") is True and isinstance(data.get("result"), list):
            return data["result"]
        raise SyncIssue("Hi 返回的分页结果不完整。")


def setup_preferences(db: sqlite3.Connection) -> None:
    db.row_factory = sqlite3.Row
    db.executescript("""
        CREATE TABLE IF NOT EXISTS preferences(
            id TEXT PRIMARY KEY, mode TEXT NOT NULL DEFAULT 'normal'
                CHECK(mode IN ('normal','focus','excluded')),
            seen INTEGER NOT NULL DEFAULT 1, listed INTEGER NOT NULL DEFAULT 1);
    """)


def mark_seen(db: sqlite3.Connection, identifiers) -> None:
    db.executemany("""INSERT INTO preferences(id) VALUES(?)
        ON CONFLICT(id) DO UPDATE SET seen=1, listed=1""", ((v,) for v in identifiers))


def allowed(db: sqlite3.Connection, identifier: str) -> bool:
    return db.execute("""SELECT 1 FROM preferences WHERE id=? AND listed AND mode!='excluded'""",
                      (identifier,)).fetchone() is not None


def verify(client: Client, account: str, active) -> None:
    if not active() or client.account() != account:
        raise SyncIssue("账号或授权已变化，这批内容未写入。")


@contextmanager
def catalog_lock(root: Path):
    # A pasted-link lookup also searches the document catalog and would reset paging.
    with (root / "catalog.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SyncIssue("正在更新空间目录，请稍后重试。")
        yield


def main(sync, lookup=None, people=None) -> dict:
    root, executable, home = map(Path, sys.argv[1:4])
    client = Client(executable, home)
    if sys.argv[4] == "identify":
        return {"pin": digest(client.account())}
    parent = os.getppid()
    token = root / "connected"
    pin = token.read_text()
    if len(pin) != 64 or any(c not in '0123456789abcdef' for c in pin):
        raise SyncIssue('请重新连接账号。')

    def active() -> bool:
        return os.getppid() == parent and token.exists() and token.read_text() == pin
    if sys.argv[4] == "people" and people is not None:
        account = client.account()
        if digest(account) != pin:
            raise SyncIssue("当前账号与已连接的账号不同。")
        results = people(client, account, sys.stdin.read(129).strip())
        verify(client, account, active)
        return {"pin": pin, **results}
    if sys.argv[4] == "lookup" and lookup is not None:
        account = client.account()
        if digest(account) != pin:
            raise SyncIssue("当前账号与已连接的账号不同。")
        with catalog_lock(root):
            results = lookup(client, sys.stdin.read(4097).strip())
        verify(client, account, active)
        return {"pin": pin, "spaces": results}

    with (root / "sync.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SyncIssue("另一个窗口正在同步。")
        return sync(root, pin, client, active, force=sys.argv[4] == "refresh")


def run(sync, lookup=None, people=None) -> None:
    os.umask(0o077)
    try:
        reply = main(sync, lookup, people)
    except SyncIssue as problem:
        reply = {"issue": str(problem)}
    except (OSError, sqlite3.Error, ValueError, KeyError, TypeError, KristalError):
        reply = {"issue": "本机同步失败，已保留上次进度。"}
    print(json.dumps(reply, ensure_ascii=False))
