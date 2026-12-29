"""Mirror text from ordinary documents in the account's tracked REDoc spaces and owner searches, independently of Hi messages."""
from __future__ import annotations

import json
import re
import sqlite3
from itertools import count
import sys
import time
from contextlib import closing
from datetime import datetime
from pathlib import Path
from urllib.parse import urlsplit

from kristal import Kristal, KristalError

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from sync_catalog import (APP, CADENCE, DAY, USER, Client, SyncIssue, allowed, catalog_lock, digest,
                          run, setup_preferences)

RECONCILE = 7 * DAY
INTERVAL = CADENCE["redoc"]
PAGE_SIZE = 100
OWNER_BATCH = 10
BATCH = 3
RETRY = 1800
GRACE = 3600


def setup(db: sqlite3.Connection) -> None:
    setup_preferences(db)
    db.executescript("""
        CREATE TABLE IF NOT EXISTS spaces(
            id TEXT PRIMARY KEY, title TEXT NOT NULL, kind TEXT NOT NULL,
            refreshed INTEGER DEFAULT 0, finished INTEGER DEFAULT 0, retry INTEGER DEFAULT 0);
        CREATE TABLE IF NOT EXISTS discovery(
            id INTEGER PRIMARY KEY, refreshed INTEGER DEFAULT 0);
        INSERT OR IGNORE INTO discovery(id) VALUES(1);
        CREATE TABLE IF NOT EXISTS documents(
            id TEXT PRIMARY KEY, title TEXT, space TEXT NOT NULL, created TEXT, modified TEXT,
            stored TEXT, version TEXT, checked INTEGER DEFAULT 0, retry INTEGER DEFAULT 0,
            seen INTEGER DEFAULT 1, listed INTEGER DEFAULT 1);
        CREATE INDEX IF NOT EXISTS document_space ON documents(space,listed);
        CREATE VIEW IF NOT EXISTS directory AS
            SELECT id,title,kind,'' AS subtitle, CASE kind WHEN 'personal' THEN 2 ELSE 1 END AS sortkey
            FROM spaces;
        CREATE TRIGGER IF NOT EXISTS resume_space AFTER UPDATE OF mode ON preferences
            WHEN NEW.mode!='excluded' AND OLD.mode='excluded' BEGIN
                UPDATE spaces SET refreshed=0,finished=0,retry=0 WHERE id=NEW.id;
                UPDATE documents SET listed=0,retry=0 WHERE space=NEW.id;
            END;
    """)

    version = db.execute("PRAGMA user_version").fetchone()[0]
    if version >= 2:
        return
    owner_schema = """
        CREATE TABLE owners(
            id TEXT PRIMARY KEY, title TEXT NOT NULL, contact TEXT NOT NULL, department TEXT,
            refreshed INTEGER DEFAULT 0, finished INTEGER DEFAULT 0, retry INTEGER DEFAULT 0);
        CREATE TABLE owner_documents(document TEXT PRIMARY KEY, owner TEXT NOT NULL);
        CREATE INDEX owner_index ON owner_documents(owner);
        CREATE TRIGGER stop_owner AFTER UPDATE OF mode ON preferences
            WHEN NEW.mode='excluded' AND OLD.mode!='excluded' AND NEW.id LIKE 'owner:%' BEGIN
                DELETE FROM owner_documents WHERE owner=NEW.id;
                UPDATE owners SET refreshed=0,finished=0,retry=0 WHERE id=NEW.id;
            END;
    """ if version == 0 else ""
    # V1 retries have no provenance. Require a successful recheck before
    # allowing any subsequent network failure to use their old snapshot.
    db.executescript(f"""
        BEGIN IMMEDIATE;
        {owner_schema}
        DROP VIEW IF EXISTS eligible;
        DROP VIEW IF EXISTS tracked;
        ALTER TABLE spaces ADD COLUMN failure TEXT NOT NULL DEFAULT '';
        ALTER TABLE owners ADD COLUMN failure TEXT NOT NULL DEFAULT '';
        ALTER TABLE documents ADD COLUMN failure TEXT NOT NULL DEFAULT '';
        ALTER TABLE discovery ADD COLUMN failure TEXT NOT NULL DEFAULT '';
        ALTER TABLE discovery ADD COLUMN retry INTEGER NOT NULL DEFAULT 0;
        UPDATE spaces SET finished=0 WHERE retry>0;
        UPDATE owners SET finished=0 WHERE retry>0;
        UPDATE documents SET checked=0 WHERE retry>0;
        CREATE VIEW tracked AS
            SELECT s.id,s.title,s.kind,s.refreshed,s.finished,s.retry,NULL AS contact,s.failure
                FROM spaces s JOIN preferences p USING(id)
                WHERE p.listed AND p.mode!='excluded' AND s.kind IN ('personal','team')
            UNION ALL
            SELECT o.id,o.title,'owner',o.refreshed,o.finished,o.retry,o.contact,o.failure
                FROM owners o JOIN preferences p USING(id) WHERE p.listed AND p.mode!='excluded';
        CREATE VIEW document_scopes AS
            SELECT d.id,t.retry,t.failure,t.refreshed,t.finished
                FROM documents d JOIN tracked t ON d.space=t.id WHERE d.listed AND t.kind!='owner'
            UNION ALL
            SELECT o.document,t.retry,t.failure,t.refreshed,t.finished
                FROM owner_documents o JOIN tracked t ON o.owner=t.id WHERE t.kind='owner';
        CREATE VIEW sync_candidates AS
            SELECT * FROM documents WHERE id IN (SELECT id FROM document_scopes WHERE retry=0);
        CREATE VIEW eligible AS
            SELECT * FROM documents WHERE stored IS NOT NULL AND version IS NOT NULL AND checked>0
                AND (retry=0 OR (failure IN ('network','timeout')
                    AND checked BETWEEN unixepoch()-{GRACE}+1 AND unixepoch()))
                AND id IN (SELECT id FROM document_scopes WHERE retry=0 OR (
                    failure IN ('network','timeout') AND finished>0
                    AND refreshed BETWEEN unixepoch()-{GRACE}+1 AND unixepoch()));
        PRAGMA user_version=2;
        COMMIT;
    """)


def department_path(row: dict) -> tuple[str, ...]:
    return tuple(part.strip() for part in (row.get("departmentNamePath") or "").split(",") if part.strip())


def people(client: Client, account: str, query: str) -> dict:
    """A shared department implies no reporting line. Only look up candidates on user request."""
    if len(query) > 128 or ";" in query or any(ord(c) < 32 for c in query):
        raise SyncIssue("请输入一个姓名、薯名或邮箱。")

    def find(term, page):
        data = client.call("search:employee", "--query", term, "--page-size", "100", "--page", str(page))
        if not isinstance(data.get("items"), list):
            raise SyncIssue("无法读取员工搜索结果。")
        return data

    path = ()
    if not query:
        me = next((x for x in find(account, 1)["items"] if (x.get("email") or "").casefold() == account), {})
        path = department_path(me)
        query = me.get("department")
        if not path or not query:
            raise SyncIssue("暂时无法确定部门，请直接搜索同事。")
    result = {}
    # Bound interactive searches and label a partial list explicitly.
    for page in range(1, 6 if path else 2):
        data = find(query, page)
        for row in data["items"]:
            other = department_path(row)
            if path and other[:len(path)] != path:
                continue
            contact = (row.get("email") or "").casefold()
            identifier = str(row.get("userId") or "")
            if (str(row.get("accountType")) != "1" or not identifier.isdecimal() or not row.get("fullName")
                    or contact == account or not re.fullmatch(r"[^@,;\s]+@[^@,;\s]+", contact)):
                continue
            key = "owner:" + identifier
            result[key] = dict(id=key, title=row["fullName"], contact=contact, department=row.get("department") or "",
                               descendant=bool(path and len(other) > len(path)))
        if not data.get("hasMore"):
            break
    return dict(people=list(result.values()), organization=" › ".join(path), partialList=bool(data.get("hasMore")))


def space_id(value) -> bool:
    return isinstance(value, str) and 0 < len(value) <= 128 and value.isascii() and (
        value[0].isalnum() and value.replace("_", "").replace("-", "").isalnum())


def lookup(client: Client, url: str) -> list[dict]:
    try:
        parts = urlsplit(url)
        path = parts.path.strip("/").split("/")
        valid = (len(url) <= 4096 and parts.scheme == "https" and parts.netloc.lower() == "docs.xiaohongshu.com"
                 and len(path) == 2 and path[0] == "space" and space_id(path[1]))
    except ValueError:
        valid = False
    if not valid:
        raise SyncIssue("请粘贴 REDoc 空间链接，单篇文档链接无法添加。")
    key = path[1]
    # Use only the validated ID with the CLI. Never follow a pasted URL or forward share parameters.
    menu = client.call("docs:menu-list", "--space-id", key, "--page-num", "1")
    if not isinstance(menu.get("list"), list):
        raise SyncIssue("无法读取这个空间，请检查访问权限。")
    data = client.call("search:doc", "--space-ids", key, "--page", "1", "--page-size", "5")
    rows = data.get("items")
    if not isinstance(rows, list) or any(row.get("spaceId") != key for row in rows):
        raise SyncIssue("未能核对空间，请检查链接。")
    name = next((row["spaceName"] for row in rows if row.get("spaceName")), None)
    return [{"id": key, "title": name or "未命名空间 · " + digest(key)[:5].upper()}]


def search(client: Client, scope: str, key: str, active, full: bool, known=None) -> list[dict]:
    # Hi keeps implicit pagination state. Switching filters or jumping straight to a
    # deep page can return another scope's rows or an empty result before the end.
    result = []
    seen = set()
    for page in count(1):
        if not active():
            raise SyncIssue("同步已停止。")
        data = client.call("search:doc", scope, key, "--include-doc-type", "1",
                           "--page", str(page), "--page-size", str(PAGE_SIZE))
        rows = data.get("items")
        more = data.get("hasMore", False)
        if (not isinstance(rows, list) or not all(isinstance(d, dict) for d in rows)
                or not isinstance(more, bool) or (more and not rows)):
            raise SyncIssue("空间目录不完整，请稍后重试。")
        if scope == "--space-ids" and any(d.get("spaceId") != key for d in rows):
            raise SyncIssue("空间与文档不匹配。")
        if scope == "--space-ids" and any(d.get("hasSpacePermission") is False for d in rows):
            raise SyncIssue("空间访问权限已变化。", reason="permission")
        signature = digest("|".join((r.get("url") or "").split("?")[0] for r in rows))
        if rows and signature in seen:
            raise SyncIssue("空间目录翻页停滞，已保留上次进度。")
        seen.add(signature)
        result.extend(rows)
        # A busy day can push more than one page past the previous checkpoint.
        if not more or (not full and (known is None or known(rows[-1]))):
            return result


def checked_account(db, client, pin, active):
    if not active():
        raise SyncIssue("同步已停止。")
    try:
        account = client.account()
        if digest(account) != pin:
            raise SyncIssue("Hi 账号已切换。请切回原账号，或断开后连接新账号。", reason="permission")
    except SyncIssue as error:
        # Do not serve a cached authorization if the account itself cannot
        # be verified. Re-list the old account immediately when it returns.
        if active():
            with db:
                for table in ("spaces", "owners"):
                    db.execute(f"""UPDATE {table} SET finished=0,retry=1,failure=?
                        WHERE id IN (SELECT id FROM tracked)""", (error.reason,))
        raise
    if not active():
        raise SyncIssue("同步已停止。")
    return account


def suggest(db: sqlite3.Connection, client: Client, account: str, now: int, force: bool, active) -> bool:
    refreshed = db.execute("SELECT refreshed FROM discovery").fetchone()[0]
    if not force and refreshed and now - refreshed < RECONCILE:
        return False
    try:
        rows = search(client, "--doc-owner-ids", account, active, full=True)
    except (SyncIssue, TypeError, ValueError, KeyError) as error:
        # Candidate discovery is separate from checking the scopes already
        # selected. A failed suggestion must not prevent those checks.
        checked_account(db, client, digest(account), active)
        reason = error.reason if isinstance(error, SyncIssue) else "other"
        with db:
            db.execute("UPDATE discovery SET retry=?,failure=?", (now+RETRY, reason))
        return False
    names = {d["spaceId"]: d["spaceName"] for d in rows if space_id(d.get("spaceId")) and d.get("spaceName")}
    personal = {d["spaceId"] for d in rows if d.get("spaceId") in names
                and d.get("spaceName") == "我的个人空间" and d.get("hasSpacePermission") is True}
    checked_account(db, client, digest(account), active)
    with db:
        for key, title in names.items():
            kind = "personal" if personal == {key} else "candidate"
            db.execute("""INSERT INTO spaces(id,title,kind) VALUES(?,?,?)
                ON CONFLICT(id) DO UPDATE SET title=excluded.title""", (key, title, kind))
            db.execute("INSERT OR IGNORE INTO preferences(id,mode) VALUES(?,?)",
                       (key, "normal" if kind == "personal" else "excluded"))
        db.execute("UPDATE discovery SET refreshed=?,retry=0,failure=''", (now,))
    return True


def metadata(row: dict) -> tuple[str, ...]:
    url = urlsplit(row.get("url") or "")
    identifier = url.path.rstrip("/").split("/")[-1]
    if (url.scheme != "https" or url.hostname != "docs.xiaohongshu.com"
            or url.path.rstrip("/") != "/doc/" + identifier or not identifier
            or not identifier.isascii() or not identifier.replace("_", "").replace("-", "").isalnum()):
        raise SyncIssue("部分文档的链接无法识别，保留原目录。")
    modified = row.get("docUpdateTime") or row.get("docCreateTime")
    created = row.get("docCreateTime") or modified
    if not created:
        raise SyncIssue("缺少文档日期，保留原目录。")
    return (identifier, row.get("title") or "无标题文档", row["spaceId"],
            datetime.fromisoformat(created).astimezone().isoformat(),
            datetime.fromisoformat(modified).astimezone().isoformat())


def scope_batches(scopes, now):
    """Bound full owner imports. Combine established owners with distinct display names on the wire."""
    initial = None
    group = []
    names = set()
    for scope in scopes:
        full = bool(scope["retry"]) or not scope["finished"] or now - scope["finished"] >= RECONCILE
        if scope["kind"] != "owner":
            yield [scope], full
        elif full:
            if initial is None:
                initial = scope
        else:
            if scope["title"] in names or len(group) >= OWNER_BATCH:
                yield group, False
                group, names = [], set()
            group.append(scope)
            names.add(scope["title"])
    if group:
        yield group, False
    if initial:
        yield [initial], True


def scan_scopes(db, client, group, active, full):
    scope = group[0]
    owner = scope["kind"] == "owner"
    by_name = {s["title"]: s["id"] for s in group}

    def key_for(row):
        if not owner:
            return scope["id"]
        if row.get("ownerName") not in by_name:
            raise SyncIssue("文档所有者不匹配，保留上次进度。")
        return by_name[row["ownerName"]]

    def known(row):
        doc = metadata(row)
        previous = db.execute("""SELECT d.title,d.space,d.modified,d.listed,o.owner FROM documents d
            LEFT JOIN owner_documents o ON o.document=d.id WHERE d.id=?""", (doc[0],)).fetchone()
        return (previous is not None and (previous["owner"] == key_for(row) if owner else previous["listed"])
                and tuple(previous[:3]) == (doc[1], doc[2], doc[4]))

    selector = ("--doc-owner-ids", ",".join(s["contact"] for s in group)) if owner else ("--space-ids", scope["id"])
    items = search(client, *selector, lambda: active() and all(allowed(db, s["id"]) for s in group), full, known)
    titles = {s["id"]: s["title"] for s in group}
    docs = {s["id"]: [] for s in group}
    for row in items:
        key = key_for(row)
        docs[key].append(metadata(row))
        if not owner and row.get("spaceName"):
            titles[key] = row["spaceName"]
    return titles, docs


def record_scope(db, scope, full, title, docs, now):
    # One body per document, even when both a space and an owner select it.
    key = scope["id"]
    owner = scope["kind"] == "owner"
    with db:
        db.execute("BEGIN IMMEDIATE")
        if not allowed(db, key):
            return
        if full and not owner:
            db.execute("UPDATE documents SET seen=0 WHERE space=?", (key,))
        db.executemany("""INSERT INTO documents(id,title,space,created,modified,listed) VALUES(?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET title=excluded.title,space=excluded.space,
                created=excluded.created,modified=excluded.modified,
                seen=CASE WHEN excluded.listed THEN 1 ELSE seen END,
                listed=CASE WHEN excluded.listed THEN 1 WHEN space!=excluded.space THEN 0 ELSE listed END,
                stored=CASE WHEN title!=excluded.title OR space!=excluded.space THEN NULL ELSE stored END
            WHERE title!=excluded.title OR space!=excluded.space OR modified!=excluded.modified
               OR (excluded.listed AND (NOT listed OR NOT seen))""",
            (row + (int(not owner),) for row in docs))
        if owner:
            if full:
                db.execute("DELETE FROM owner_documents WHERE owner=?", (key,))
            db.executemany("""INSERT INTO owner_documents(document,owner) VALUES(?,?)
                ON CONFLICT(document) DO UPDATE SET owner=excluded.owner WHERE owner!=excluded.owner""",
                ((row[0], key) for row in docs))
        elif full:
            db.execute("UPDATE documents SET listed=seen WHERE space=?", (key,))
        table = "owners" if owner else "spaces"
        db.execute(f"UPDATE {table} SET title=?,refreshed=?,finished=?,retry=0,failure='' WHERE id=?",
                   (title, now, now if full else scope["finished"], key))


def discover(db, client, account, now, force, active, root):
    last, retry = db.execute("SELECT refreshed,retry FROM discovery").fetchone()
    due = (not last or now - last >= RECONCILE) and (retry <= now or force)
    if not due and not force and not db.execute(
            "SELECT 1 FROM tracked WHERE retry<=? AND (refreshed<=? OR retry) LIMIT 1",
            (now, now-INTERVAL)).fetchone():
        return False, False
    failed = False
    with catalog_lock(root):
        if due:
            suggest(db, client, account, now, False, active)
        scopes = db.execute("""SELECT * FROM tracked WHERE (retry<=? AND (refreshed<=? OR retry)) OR ?
            ORDER BY refreshed,id""", (now, now-INTERVAL, force)).fetchall()
        for index, (group, full) in enumerate(scope_batches(scopes, now)):
            if not force and index >= 3:
                break
            if not active():
                raise SyncIssue("同步已停止。")
            try:
                titles, docs = scan_scopes(db, client, group, active, full)
            except (SyncIssue, TypeError, ValueError, KeyError) as error:
                checked_account(db, client, digest(account), active)
                reason = error.reason if isinstance(error, SyncIssue) else "other"
                with db:
                    if not all(allowed(db, s["id"]) for s in group):
                        continue
                    failed = True
                    table = "owners" if group[0]["kind"] == "owner" else "spaces"
                    db.executemany(f"""UPDATE {table} SET retry=?,failure=?,
                        finished=CASE WHEN ? IN ('network','timeout') THEN finished ELSE 0 END
                        WHERE id=?""", ((now+RETRY, reason, reason, s["id"]) for s in group))
                continue
            checked_account(db, client, digest(account), active)
            for scope in group:
                key = scope["id"]
                record_scope(db, scope, full, titles[key], docs[key], now)
    return due or bool(scopes), failed


def plan(db: sqlite3.Connection, now: int, force: bool = False) -> list[sqlite3.Row]:
    return db.execute("""SELECT *,row_number() OVER (PARTITION BY space ORDER BY modified DESC,id) AS turn
        FROM sync_candidates WHERE (retry<=? OR ?) AND (stored IS NOT modified OR checked=0 OR retry>0)
        ORDER BY turn, modified DESC, id LIMIT ?""", (now, force, BATCH)).fetchall()


def read(client: Client, row: sqlite3.Row) -> dict:
    identifier = row["id"]
    response = client.call("openapi:call-api", "--alias", "redoc:docinfo:queryDocumentAsMarkdown:v1",
                           "--params", json.dumps({"shortcutId": identifier}))
    doc = response.get("result") or {}
    if not isinstance(doc, dict) or doc.get("deleteStatus") != 0 or not isinstance(doc.get("content"), str):
        raise SyncIssue("文档返回不完整。")
    # The Markdown endpoint skips image downloads. Do not keep temporary signed media links.
    text = re.sub(r"!\[([^\]\n]*)\]\([^\n)]*\)", lambda m: m[1] or "[图片]", doc["content"])
    text = re.sub(r"(?i)(https?://[^\s?\)]+)\?[^\s)]*(?:sign|token|expires)=[^\s)]*", r"\1", text)
    text = text.strip() or "[没有可保存的文字]"
    return dict(schema_version="1.0", kind_version="1", kind="document", subtype="doc",
                external_id=digest(identifier), visibility="app", source={"origin": "redoc"},
                occurred_at=row["created"], metadata={"source_hash": digest(text), "modified": row["modified"]},
                payload=dict(title=doc.get("title") or row["title"],
                             url="https://docs.xiaohongshu.com/doc/" + identifier,
                             content=[dict(type="text", text=text)]))


def selected(db, identifier):
    return db.execute("SELECT 1 FROM sync_candidates WHERE id=?", (identifier,)).fetchone() is not None


def issue_message(db, failures):
    labels = {"network": "网络异常", "timeout": "请求超时", "permission": "登录或权限异常"}
    causes = sorted({labels.get(row[0], "读取失败") for row in failures})
    delayed = db.execute("""SELECT 1 FROM eligible WHERE retry>0
        OR id NOT IN (SELECT id FROM sync_candidates) LIMIT 1""").fetchone()
    if delayed:
        detail = "部分内容暂用上次核验的版本，最长 1 小时。"
    else:
        detail = "未核验的内容暂不显示。"
    return "、".join(causes) + "，同步延迟。" + detail


def sync(root: Path, pin: str, client: Client, active, force: bool = False) -> dict:
    if not re.fullmatch("[0-9a-f]{64}", pin) or not active():
        raise SyncIssue("请重新连接账号。")
    folder = root / pin
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    now = int(time.time())
    with closing(sqlite3.connect(folder / "progress.sqlite3")) as db:
        setup(db)
        account = checked_account(db, client, pin, active)
        discovered, partial = discover(db, client, account, now, force, active, root)
        contents, errors = [], []
        for row in plan(db, now, force):
            if not active():
                raise SyncIssue("同步已停止。")
            if not selected(db, row["id"]):
                continue
            try:
                contents.append((row, read(client, row)))
            except (SyncIssue, ValueError, TypeError, KeyError) as error:
                errors.append((error.reason if isinstance(error, SyncIssue) else "other", row["id"]))
        if contents or errors:
            checked_account(db, client, pin, active)
        if contents:
            with Kristal(app=APP, data_dir=folder / "Kristal", storage="sqlite", pipeline="off",
                         llm_provider="mock", log_level="ERROR") as k:
                for row, item in contents:
                    if not active():
                        raise SyncIssue("同步已停止。")
                    with db:
                        db.execute("BEGIN IMMEDIATE")
                        if not selected(db, row["id"]):
                            continue
                        version = item["metadata"]["source_hash"]
                        if version != row["version"] or row["stored"] != row["modified"]:
                            try:
                                [result] = k.add(user_id=USER, items=[item])
                                if result["status"] not in {"accepted", "updated", "duplicate"}:
                                    errors.append(("other", row["id"]))
                                    continue
                            except KristalError:
                                errors.append(("other", row["id"]))
                                continue
                        db.execute("""UPDATE documents SET version=?, stored=modified, retry=0, failure='',
                            checked=? WHERE id=?""",
                                   (version, now, row["id"]))
        with db:
            db.executemany("""UPDATE documents SET retry=?,failure=?,
                checked=CASE WHEN ? IN ('network','timeout') THEN checked ELSE 0 END WHERE id=?""",
                ((now+RETRY, reason, reason, i) for reason, i in errors))
        discovering = bool(db.execute(
            "SELECT 1 FROM tracked WHERE retry<=? AND (refreshed<=? OR retry) LIMIT 1",
            (now, now-INTERVAL)).fetchone())
        failures = db.execute("""SELECT failure FROM tracked WHERE retry>0
            UNION ALL SELECT failure FROM discovery WHERE retry>0
            UNION ALL SELECT failure FROM sync_candidates WHERE retry>0""").fetchall()
        pending = db.execute("""SELECT count(*) FROM sync_candidates
            WHERE stored IS NOT modified OR checked=0 OR retry>0""").fetchone()[0]
        due = db.execute("""SELECT min(due) FROM (
            SELECT CASE WHEN retry>0 THEN retry ELSE refreshed+? END AS due FROM tracked
            UNION ALL SELECT retry FROM discovery WHERE retry>0
            UNION ALL SELECT retry FROM sync_candidates WHERE retry>0)""", (INTERVAL,)).fetchone()[0]
        result = dict(nextCheck=due, didCheck=not partial and not failures and (discovered or bool(contents)),
                      pending=pending, failed=len(failures), updated=now, discovering=discovering,
                      busy=bool(discovering or plan(db, now)))
        if failures:
            result["issue"] = issue_message(db, failures)
        return result


if __name__ == "__main__":
    run(sync, lookup, people)
