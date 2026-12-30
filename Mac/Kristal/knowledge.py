"""Build, verify and atomically publish local Kristal knowledge editions."""
from __future__ import annotations

import fcntl
import hashlib
import json
import math
import os
import re
import shutil
import tempfile
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import Iterator

from kristal import Kristal
from kristal.api.common import Caller
from kristal.domain.observation.profiles import ProfileRegistry
from knowledge_legacy import reader_info
from knowledge_model import (
    APP, USER, TYPE, FORMAT, KnowledgeMemoryModel, Row, as_card, card_profile, document, excerpt,
    from_memory, read_source,
)


@contextmanager
def open_store(directory: Path, count: int, *, members: frozenset[str] | None = None) -> Iterator[Kristal]:
    """Use the same per-instance registry for ingestion and Context queries."""
    with Kristal(app=APP, data_dir=directory, storage="sqlite", pipeline="local",
                 llm_provider="mock", log_level="ERROR") as k:
        pipeline = k.runtime.pipeline
        # This dedicated edition must keep a single card intact, even for long documents.
        pipeline.profiles = ProfileRegistry([card_profile()])
        pipeline.models.register(KnowledgeMemoryModel(count, members))
        pipeline.models.bind_policy(k.services.ctx.routing)
        yield k


def memories(k: Kristal, count: int) -> list[Row]:
    """Use Kristal's generic reader. The RC's SDK.memories lists only life_timeline."""
    reader = k.services.context.read
    scope = reader.scope(Caller(APP, k.account_domain, USER, None, "aksk"), None)
    allowed = scope.readable_scope()
    rows = reader.store(scope).by_time(scope.key, TYPE, allowed.label_ids, None, None, ["card"],
                                       count + 1, allowed.exclude)
    readable, _ = scope.split(rows)
    result, _ = reader.render(scope, readable, False)
    reader.audit(scope, "knowledge.list", readable, [])
    return result


def read_edition(k: Kristal, count: int, *, view: bool = False, originals: list[Row] | None = None,
                 dated: bool = False, raw: dict[str, tuple[Row, str]] | None = None) -> list[Row]:
    """Recover catalogue order and chart resources only from permitted originals."""
    rows = memories(k, count)
    ordered = []
    for start in range(0, len(rows), 50):
        batch = rows[start:start+50]
        if any(len(m["sources"]) != 1 or len(m["sources"][0]["items"]) != 1 for m in batch):
            raise ValueError("知识来源不完整。")
        item_ids = [m["sources"][0]["items"][0]["item_id"] for m in batch]
        fetched = k.get_items(USER, item_ids)
        by_id = {i["item_id"]: i for i in fetched["items"]}
        for m, item_id in zip(batch, item_ids, strict=True):
            if item_id not in by_id:
                continue
            item = by_id[item_id]
            _, meta = item["payload"]["content"]
            info = meta["data"]
            pos = info["position"]
            card = from_memory(m["data"], m["content"])
            if item["external_id"] != "knowledge-" + card["id"]:
                raise ValueError("卡片和原件不匹配。")
            if raw is not None:
                source = info.get("card", card)
                if as_card(source) != card and as_card(source, archived=True) != card:
                    raise ValueError("知识原件与卡片不一致，请先核对来源。")
                raw[card["id"]] = (source, item["occurred_at"])
            if originals is not None:
                expected = document(originals[pos], pos, item["occurred_at"])
                if (item["payload"] != expected["payload"] or "card" in m["data"]
                        or card != as_card(originals[pos])):
                    raise ValueError("知识原件或正文校验失败。" + card["id"])
            if view and "card" in info:
                card["view"] = reader_info(info["card"])
            if dated:
                card["created"] = datetime.fromisoformat(item["occurred_at"]).timestamp()
            ordered.append((pos, card))
    ordered.sort(key=lambda pair: pair[0])
    return [card for _, card in ordered]


def build(directory: Path, cards: list[Row], stamp: str, retained: dict[str, str] | None = None) -> None:
    with open_store(directory, len(cards)) as k:
        for start in range(0, len(cards), 50):
            items = [document(c, i, (retained or {}).get(c["id"], stamp))
                     for i, c in enumerate(cards[start:start+50], start)]
            results = k.add(user_id=USER, items=items)
            if len(results) != len(items) or any(r["status"] != "accepted" for r in results):
                raise ValueError("原件写入不完整。")
        if not k.flush(full=True, timeout=180):
            raise ValueError("知识建模超时。")
        rows = read_edition(k, len(cards), view=True, originals=cards)
        if [c["id"] for c in rows] != [c["id"] for c in cards]:
            raise ValueError(f"知识及来源校验失败，读取到 {len(rows)} / {len(cards)} 条。")


@contextmanager
def locked(root: Path) -> Iterator[Row]:
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (root / ".knowledge.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        pointer = root / "knowledge.json"
        saved = json.loads(pointer.read_bytes()) if pointer.exists() else {}
        if saved:
            name = saved["folder"]
            if (not re.fullmatch(r"knowledge-[a-z0-9_]{8}", name) or (root / name).is_symlink()
                    or not (root / name / "kristal.db").is_file()):
                raise ValueError("本机知识目录无效。")
        yield saved


def _input(source: Path, inferred: set[str]) -> tuple[list[Row], str, str]:
    if source.is_symlink() or not source.is_file() or source.suffix.lower() != ".jsonl":
        raise ValueError("请选择知识卡片 JSONL 文件。")
    with source.open("rb") as stream:
        raw = stream.read()
        stamp = datetime.fromtimestamp(os.fstat(stream.fileno()).st_mtime, timezone.utc).isoformat()
    return read_source(raw, inferred=inferred), hashlib.sha256(raw).hexdigest(), stamp


def collection_times(root: Path, saved: Row) -> dict[str, float | None]:
    """First local import dates, separate from the source file's modification time."""
    if not saved:
        return {}
    path = root / saved["folder"] / "collected-at.json"
    if path.is_symlink() or not path.is_file():
        return {}
    try:
        times = json.loads(path.read_bytes())
    except (OSError, ValueError):
        return {}
    if not isinstance(times, dict):
        return {}
    return {key: value if type(value) in (float, int) and math.isfinite(value) else None
            for key, value in times.items()}


def _install(root: Path, old: Row, cards: list[Row], stamp: str, meta: Row,
             retained: dict[str, str] | None = None) -> Row:
    """Build off to the side. Keep a rollback pointer before switching the active edition."""
    directory = Path(tempfile.mkdtemp(prefix="knowledge-", dir=root))
    try:
        build(directory, cards, stamp, retained)
        previous = collection_times(root, old)
        if old and not previous:
            # Merges append new IDs. An offline legacy rebuild cannot establish their first import.
            existing = cards[:old["count"]] if retained is not None else cards
            previous = dict.fromkeys(c["id"] for c in existing)
        now = datetime.now(timezone.utc).timestamp()
        times = {c["id"]: previous.get(c["id"], now) for c in cards}
        (directory / "collected-at.json").write_text(json.dumps(times))
        pointer = dict(format=FORMAT, folder=directory.name, count=len(cards), **meta)
        if old:
            backup = root / ("previous-" + old["folder"] + ".json")
            backup.write_text(json.dumps(old))
        temp = root / "knowledge.tmp"
        temp.write_text(json.dumps(pointer))
        temp.replace(root / "knowledge.json")
    except BaseException:
        shutil.rmtree(directory)
        raise
    return pointer


def publish(root: Path, source: Path) -> Row:
    """Explicit full edition import for offline rebuilds. Interactive imports use merge_import."""
    cards, digest, stamp = _input(source, set())
    with locked(root) as old:
        if (old.get("format") == FORMAT and not old.get("merged")
                and old["digest"] == digest and old["source"] == str(source)):
            return old
        return _install(root, old, cards, stamp, dict(source=str(source), digest=digest))


def _prepare(root: Path, old: Row, source: Path) -> tuple[Row, list[Row], str, dict[str, str]]:
    inferred: set[str] = set()
    incoming, digest, stamp = _input(source, inferred)
    current: dict[str, tuple[Row, str]] = {}
    order = []
    if old:
        with open_store(root / old["folder"], old["count"]) as k:
            order = [c["id"] for c in read_edition(k, old["count"], raw=current)]
        if len(current) != old["count"]:
            raise ValueError("当前有原件不可读，已停止导入，原有卡片未变。")
    updates = []
    retained = {key: value[1] for key, value in current.items()}
    for row in incoming:
        key = row["id"]
        if key not in current:
            order.append(key)
        else:
            previous = current[key][0]
            if previous == row:
                continue
            if key in inferred:
                raise ValueError("卡片与已有标题重合。请为修订指定原 ID，为新卡指定独立 ID。")
            updates.append(previous["title"] if previous["title"] == row["title"]
                           else f'{previous["title"]} → {row["title"]}')
            del retained[key]
        current[key] = (row, stamp)
    # The confirmation is only valid for this input file and this active edition.
    token = old.get("folder", "") + "/" + digest
    plan = dict(token=token, added=len(order) - old.get("count", 0), updates=updates)
    return plan, [current[key][0] for key in order], stamp, retained


def plan_import(root: Path, source: Path) -> Row:
    with locked(root) as old:
        return _prepare(root, old, source)[0]


def merge_import(root: Path, source: Path, token: str | None) -> Row:
    with locked(root) as old:
        plan, rows, stamp, retained = _prepare(root, old, source)
        if token != plan["token"] and (token is not None or plan["updates"]):
            raise ValueError("文件或卡片已有变化，请重新确认导入。")
        if not plan["added"] and not plan["updates"]:
            return old
        meta = dict(source=str(source), digest=plan["token"].split("/")[-1])
        if old:
            meta.update(previous=old["folder"], merged=True)
        return _install(root, old, rows, stamp, meta, retained)


def list_cards(root: Path, *, view: bool = False) -> list[Row]:
    with locked(root) as saved:
        if not saved:
            return []
        with open_store(root / saved["folder"], saved["count"]) as k:
            return read_edition(k, saved["count"], view=view)


def phone_page(root: Path, query: str, offset: int, limit: int) -> list[Row]:
    """Keep the desktop's catalogue order and check the current sources on every request."""
    if not 1 <= limit <= 50 or not 0 <= offset <= 1_000_000 or len(query) > 256:
        raise ValueError("Invalid page")
    with locked(root) as saved:
        if not saved:
            return []
        with open_store(root / saved["folder"], saved["count"]) as k:
            cards = read_edition(k, saved["count"], dated=True)
    term = query.casefold().strip()
    if term:
        cards = [c for c in cards if any(term in value.casefold() for value in
                 (c["title"], *c.get("aliases", []), c["content"]))]
    return [{key: c[key] for key in ("id", "title", "content", "created")} for c in cards[offset:offset+limit]]


def lookup(root: Path, query: str, *, library_id: str | None = None, library_name: str | None = None) -> list[Row]:
    with locked(root) as saved:
        members = None
        if library_id is not None or library_name is not None:
            from knowledge_libraries import member_ids
            members = member_ids(root, library_id, library_name)
        if not query.strip() or not saved:
            return []
        with open_store(root / saved["folder"], saved["count"], members=members) as k:
            package = k.context(USER, query=query, memory_types=[TYPE])
            hits = []
            for memory in package["sections"][0]["memories"]:
                card = from_memory(memory["data"], memory["content"])
                hits.append({"id": card["id"], "title": card["title"], "memoryID": memory["memory_id"],
                             "text": excerpt(memory, query)})
            return hits
