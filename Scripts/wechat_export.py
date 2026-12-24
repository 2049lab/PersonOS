"""Export each conversation listed by the local TraceMemo reader, keeping its raw JSON."""

from __future__ import annotations

import argparse
import getpass
import hashlib
import json
import os
import re
import sys
import tempfile
import time
from datetime import date, timedelta
from urllib.parse import urlencode
from pathlib import Path

ARCHIVE = Path.home() / "Library/Application Support/PersonOS/WeChat"
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Mac/Kristal"))
from wechat_reader import Issue, Loopback, TooLarge, decode


FIRST_DAY = date(1970, 1, 2)


class Reader(Loopback):
    routes = ("/api/v1/health", "/api/v1/contact", "/api/v1/chatlog")
    public = "/api/v1/health"

    def __init__(self, token, port=6131):
        super().__init__(token, port)

    def read(self, route: str, **args: str) -> bytes:
        if route not in ("health", "contact", "chatlog"):
            raise Issue("不支持的本机接口。")
        return self.request("/api/v1/" + route + ("?" + urlencode(args) if args else ""))

    def health(self) -> None:
        response = decode(self.read("health"))
        if response.get("service") != "TraceMemo Reader" or response.get("ok") is not True:
            raise Issue("未识别到 TraceMemo Reader。")
        if response.get("ready") is not True:
            raise Issue("TraceMemo 的本机数据尚未就绪。")


def checked_list(body: dict, key: str) -> list[dict]:
    rows = body.get(key)
    if (not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows)
            or type(body.get("count")) is not int or len(rows) != body["count"]
            or body.get("truncated") or body.get("hasMore") or body.get("complete") is False
            or body.get("failedStores") or body.get("error")):
        raise Issue("本机返回的数据不完整，稍后重试。")
    return rows


def contacts(raw: bytes) -> list[dict]:
    rows = checked_list(decode(raw), "contacts")
    keys = [row.get("md5") for row in rows]
    if not keys or not all(isinstance(k, str) and re.fullmatch("[a-fA-F0-9]{32}", k) for k in keys):
        raise Issue("会话目录为空或缺少稳定的会话标识。")
    if len(set(keys)) != len(keys):
        raise Issue("会话目录有重复标识。")
    return rows


def catalog(raw: bytes) -> list[str]:
    return [row["md5"] for row in contacts(raw)]


def history(reader: Reader, key: str, end: date, start: str | None = None):
    # Use a calendar end bound so that TraceMemo also searches historical shards.
    params = {"talker": key, "endTime": end.isoformat()}
    if start:
        params["startTime"] = start
    try:
        raw = reader.read("chatlog", **params)
    except TooLarge:
        first = date.fromisoformat(start[:10]) if start else FIRST_DAY
        if first >= end:
            raise Issue("单日记录太大，未推进该会话。")
        middle = first + (end - first) // 2
        yield from history(reader, key, middle, start or first.isoformat())
        yield from history(reader, key, end, (middle + timedelta(days=1)).isoformat())
        return
    body = decode(raw)
    if not isinstance(body.get("contact"), dict) or body["contact"].get("md5") != key:
        raise Issue("会话标识不匹配，已跳过。")
    rows = checked_list(body, "messages")
    yield start, end, rows, raw


def save(file: Path, data: bytes) -> None:
    file.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with tempfile.NamedTemporaryFile(dir=file.parent, delete=False) as stream:
        name = Path(stream.name)
        stream.write(data)
    name.replace(file)


def dump(path: Path, body: dict) -> None:
    save(path, json.dumps(body, ensure_ascii=False, indent=2).encode())


def fetch(reader: Reader, folder: Path, key: str, end: date) -> list[dict]:
    parts = []
    for start, until, rows, raw in history(reader, key, end):
        name = f"{start}_{until}.json" if start else "all.json"
        save(folder / name, raw)
        parts.append(dict(file=name, messages=len(rows), sha256=hashlib.sha256(raw).hexdigest()))
    return parts


def archive_one(reader: Reader, run: Path, key: str, end: date) -> dict:
    folder = run / "sessions" / key
    if (folder / "manifest.json").is_file():
        stored = decode((folder / "manifest.json").read_bytes())
        for part in stored["parts"]:
            file = folder / part["file"]
            if file.parent != folder or file.is_symlink() or not file.is_file():
                raise Issue("Missing archived file")
            with file.open("rb") as stream:
                if hashlib.file_digest(stream, "sha256").hexdigest() != part["sha256"]:
                    raise Issue("Archived file checksum mismatch")
        return stored
    with tempfile.TemporaryDirectory(dir=run) as temp:
        staging = Path(temp) / "session"
        parts = fetch(reader, staging, key, end)
        record = dict(parts=parts, messages=sum(part["messages"] for part in parts))
        dump(staging / "manifest.json", record)
        staging.rename(folder)
    return record


def export_all(reader: Reader, root: Path, resume: Path | None = None) -> tuple[Path, dict]:
    reader.health()
    raw = reader.read("contact")
    keys = catalog(raw)
    root.mkdir(mode=0o700, exist_ok=True, parents=True)
    if root.is_symlink() or root.stat().st_mode & 0o077:
        raise Issue("需要仅当前用户可访问的本机目录。")
    if resume is None:
        end = date.today()
        run = Path(tempfile.mkdtemp(prefix=f"raw-{end}-", dir=root))
        (run / "sessions").mkdir(mode=0o700)
        save(run / "contacts.json", raw)
        dump(run / "run.json", dict(through=end.isoformat(), started=int(time.time())))
    else:
        run = resume
        if (run.parent.resolve() != root.resolve() or run.is_symlink() or not run.name.startswith("raw-")
                or run.stat().st_mode & 0o077 or (run / "sessions").is_symlink()
                or set(catalog((run / "contacts.json").read_bytes())) != set(keys)):
            raise Issue("目录或会话列表有变化，请重新导出。")
        end = date.fromisoformat(decode((run / "run.json").read_bytes())["through"])

    report = dict(listed=len(keys), through=end.isoformat(), saved=0, messages=0, empty=0,
                  failed=0, errors={}, directory_checked=False)
    for i, key in enumerate(keys):
        try:
            record = archive_one(reader, run, key, end)
        except Issue as exc:
            report["failed"] += 1
            report["errors"][key] = str(exc)
            if str(exc) in ("未获本机接口授权", "请确认本机服务已启动，接口和端口可用。"):
                break
        else:
            report["saved"] += 1
            report["messages"] += record["messages"]
            report["empty"] += int(record["messages"] == 0)
        if (i + 1) % 25 == 0:
            print(f"已检查 {i + 1}/{len(keys)} 个会话", flush=True)
    report["pending"] = len(keys) - report["saved"] - report["failed"]
    try:
        report["directory_checked"] = set(catalog(reader.read("contact"))) == set(keys)
    except Issue:
        pass
    report["finished"] = int(time.time())
    dump(run / "report.json", report)
    return run, report


def main() -> int:
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--resume", type=Path, help="已中断的 raw-* 目录")
    parser.add_argument("--check", action="store_true", help="只检查服务是否就绪，不读取聊天")
    args = parser.parse_args()
    Reader("").health()
    if args.check:
        print("TraceMemo Reader 已就绪。")
        return 0
    token = os.environ.get("TRACEMEMO_API_TOKEN")
    if not token:
        if not sys.stdin.isatty():
            raise Issue("请在本机终端输入接口令牌。")
        token = getpass.getpass("TraceMemo API Token（仅用于这次导出，不回显） ")
    run, report = export_all(Reader(token), ARCHIVE, args.resume)
    print(run)
    print("目录 {listed} · 已保存 {saved} · 空会话 {empty} · 消息 {messages} · 失败 {failed} · 待处理 {pending}".format(**report))
    if not report["directory_checked"]:
        print("结束时会话目录发生变化或无法核对，请保留这批结果并重新导出。")
    if report["failed"]:
        print("请检查 report.json，可对同一目录使用 --resume。")
    return int(report["failed"] > 0 or report["pending"] > 0 or not report["directory_checked"])


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Issue as error:
        sys.exit(str(error))
    except (OSError, ValueError, KeyError, EOFError):
        sys.exit("无法读写本机归档，请检查权限、磁盘空间和目录完整性。")
