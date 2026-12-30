"""Local ordered selections over the currently readable knowledge edition."""
from __future__ import annotations

import hashlib
import json
import tempfile
from pathlib import Path
from uuid import uuid4

from knowledge import collection_times, locked, open_store, read_edition
from knowledge_model import Row, as_card, normalize


def _valid_ids(ids: object) -> bool:
    return (isinstance(ids, list) and all(isinstance(i, str) and i for i in ids)
            and len(set(ids)) == len(ids))


def _load(path: Path) -> list[Row]:
    if not path.exists():
        return []
    data = json.loads(path.read_bytes())
    if not isinstance(data, dict) or data.get("version") != 1 or not isinstance(data.get("libraries"), list):
        raise ValueError("无法识别知识库目录，未覆盖原文件。")
    rows = data["libraries"]
    if any(not isinstance(book, dict) or not isinstance(book.get("name"), str)
           or not _valid_ids(book.get("cardIDs")) for book in rows) or not _valid_ids([b.get("id") for b in rows]):
        raise ValueError("知识库目录损坏，未覆盖原文件。")
    return rows


def member_ids(root: Path, library_id: str | None, library_name: str | None) -> frozenset[str]:
    """Match the panel's selection and read its members under the same knowledge lock."""
    for book in _load(root / "libraries.json"):
        if book["id"] == library_id and book["name"] == library_name:
            return frozenset(book["cardIDs"])
    raise ValueError("所选知识库已更名或不存在，请重新选择知识库。")


def _write(path: Path, data: Row) -> None:
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as out:
        tmp = Path(out.name)
        try:
            out.write(json.dumps(data, ensure_ascii=False).encode())
            out.flush()
            tmp.replace(path)
        finally:
            tmp.unlink(missing_ok=True)


def _fingerprint(card: Row) -> str:
    content = [card["id"], card["title"], card.get("aliases", []), card["content"]]
    return hashlib.sha256(json.dumps(content, ensure_ascii=False).encode()).hexdigest()


def save_topics(root: Path, cards: list[Row], topics: dict[str, tuple[str, list[str]]], *,
                figures: dict[str, dict[str, str]] | None = None) -> None:
    """Attach optional reading metadata to a specific revision without changing the original card."""
    path = root / "card-topics.json"
    ids = {card["id"] for card in cards}
    if ids != topics.keys() or len(ids) != len(cards):
        raise ValueError("主题目录与卡片不一致。")
    with locked(root):
        index = json.loads(path.read_bytes()) if path.exists() else {}
        for card in cards:
            key = card["id"]
            group, links = topics[key]
            if not group.strip() or not set(links) <= ids:
                raise ValueError("卡片主题或关联不完整。")
            index[key] = dict(digest=_fingerprint(card), topic=group,
                              related=list(dict.fromkeys(x for x in links if x != key)))
            if figures and key in figures:
                directory = root / "card-figures"
                directory.mkdir(mode=0o700, exist_ok=True)
                _write(directory / (index[key]["digest"] + ".json"), figures[key])
                index[key]["figures"] = True
        _write(path, index)


def _annotate(path: Path, cards: list[Row], selected: list[Row], originals: dict[str, tuple[Row, str]]) -> None:
    if not path.exists():
        return
    index = json.loads(path.read_bytes())
    valid = set()
    for card in cards:
        key = card["id"]
        if key not in index:
            continue
        digest = index[key]["digest"]
        if digest == _fingerprint(card):
            valid.add(key)
        elif key in originals:
            # A merge may have regenerated the same source with updated labels and local links.
            source, _ = originals[key]
            if source.get("schemaVersion") == 2 and digest == _fingerprint(as_card(source, archived=True)):
                valid.add(key)
    for card in cards:
        if card["id"] in valid:
            item = index[card["id"]]
            card.setdefault("view", {}).update(reviewGroup=item["topic"],
                                               related=[i for i in item["related"] if i in valid])
    # Only trusted, prepackaged figures for the selected, readable card revision.
    # Never resolve paths in incoming Markdown or send the artwork to chat.
    for card in selected:
        if card["id"] in valid and index[card["id"]].get("figures"):
            file = path.parent / "card-figures" / (index[card["id"]]["digest"] + ".json")
            if file.is_file() and not file.is_symlink():
                card["view"]["figures"] = json.loads(file.read_bytes())


def _revision(saved: Row, books: list[Row], visible: dict[str, Row]) -> str:
    state = [saved.get("folder"), books, list(visible)]
    return hashlib.sha256(json.dumps(state, sort_keys=True).encode()).hexdigest()


def _save(books: list[Row], book: Row | None, data: Row, visible: dict[str, Row]) -> Row:
    name = data["name"].strip()
    ids = data["cardIDs"]
    if not name or len(name) > 80 or any(c in name for c in "\r\n"):
        raise ValueError("请输入不超过 80 个字的知识库名称。")
    if any(b is not book and normalize(b["name"]) == normalize(name) for b in books):
        raise ValueError("这个知识库名称已使用。")
    if not ids or not _valid_ids(ids) or not set(ids) <= visible.keys():
        raise ValueError("请从当前可见卡片中选择，不能重复添加。")
    if book is None:
        book = dict(id=uuid4().hex, cardIDs=[])
        books.append(book)
    # Partial visibility must never silently prune other references on edit.
    missing = [i for i in book["cardIDs"] if i not in visible]
    book.update(name=name, cardIDs=ids + missing)
    return book


def request(root: Path, data: Row) -> Row:
    """Resolve references after Kristal authorization, under the same lock as publication."""
    action = data["action"]
    path = root / "libraries.json"
    with locked(root) as saved:
        books = _load(path)
        if action == "library_choices":
            return dict(choices=[dict(id=b["id"], name=b["name"]) for b in books])
        raw: dict[str, tuple[Row, str]] = {}
        topics = root / "card-topics.json"
        cards = []
        if saved:
            with open_store(root / saved["folder"], saved["count"]) as k:
                need_originals = action == "export_library" or topics.exists()
                cards = read_edition(k, saved["count"], view=True, raw=raw if need_originals else None)
        visible = {c["id"]: c for c in cards}
        target = data.get("libraryID")
        book = next((b for b in books if b["id"] == target), None)
        if target is not None and book is None:
            raise ValueError("未找到该知识库，请重新读取。")
        if action != "library_view":
            if _revision(saved, books, visible) != data.get("revision"):
                raise ValueError("卡片或知识库已更新，请重新读取后再试。")
            if action == "export_library" and book:
                ids = book["cardIDs"]
                if not ids or not set(ids) <= visible.keys():
                    raise ValueError("部分卡片暂不可读，未导出。")
                return dict(exportJSONL="".join(json.dumps(raw[i][0], ensure_ascii=False) + "\n" for i in ids))
            if action == "delete_library" and book:
                books.remove(book)
                book = None
            elif action == "save_library":
                book = _save(books, book, data, visible)
            else:
                raise ValueError("请选择知识库。")
            _write(path, dict(version=1, libraries=books))
        summaries = []
        for b in books:
            ids = [i for i in b["cardIDs"] if i in visible]
            summaries.append(dict(id=b["id"], name=b["name"], cardIDs=ids, missing=len(b["cardIDs"])-len(ids)))
        selected = [visible[i] for i in book["cardIDs"] if i in visible] if book else cards
        _annotate(topics, cards, selected, raw)
        if book:
            members = set(book["cardIDs"])
            for card in selected:
                info = card.get("view", {})
                if "related" in info:
                    info["related"] = [key for key in info["related"] if key in members]
        collected = collection_times(root, saved)
        catalog = [dict(id=c["id"], title=c["title"], aliases=c.get("aliases", []), collectedAt=collected.get(c["id"]),
                        topic=c.get("view", {}).get("reviewGroup") or "其他") for c in cards]
        return dict(libraryID=book["id"] if book else None, libraries=summaries, catalog=catalog,
                    revision=_revision(saved, books, visible), count=len(selected),
                    cardJSON=json.dumps(selected, ensure_ascii=False, separators=(",", ":")))
