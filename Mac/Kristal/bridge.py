"""Local PersonOS reader. Only the Kristal SDK opens its database."""
from __future__ import annotations

import fcntl
import hashlib
import html
import json
import os
import re
import shutil
import sys
import tempfile
from datetime import datetime, timezone
from html.parser import HTMLParser
from importlib.metadata import version
from pathlib import Path
from typing import Any

from kristal import Kristal, KristalError

USER = "local"
# Preserve the project layout and external IDs understood by the original importer.
LEGACY_COURSE = Path("backend/domains/knowledge_hub/content/courses/quant-curriculum")
QUESTION_PREFIX = "本节正文尚未撰写。小节问题："
Record = dict[str, Any]


class ReadError(Exception):
    pass


class Article(HTMLParser):
    """Keep typography and tables, with no active elements or source attributes."""

    tags = frozenset("p h2 h3 h4 small table thead tbody tr td th li ol ul strong em "
                     "mark code pre aside blockquote figure figcaption br sub sup".split())

    def __init__(self, raw: str):
        super().__init__()
        self.output: list[str] = []
        self.words: list[str] = []
        self.feed(raw)
        self.close()

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        if tag in self.tags:
            self.output.append(f"<{tag}>")

    def handle_endtag(self, tag: str) -> None:
        if tag in self.tags:
            self.output.append(f"</{tag}>")
            if tag in {"h2", "h3", "h4", "p", "tr", "li", "pre", "td", "th"}:
                self.words.append(" ")

    def handle_data(self, data: str) -> None:
        self.output.append(html.escape(data))
        self.words.append(data)


def document(key: str, subtype: str, stamp: float, title: str, text: str,
             meta: Record, *, url: str = "", markup: str = "", figures: list[Record] | None = None) -> Record:
    content = [{"type": "text", "text": text}]
    if markup:
        content.append({"type": "json", "data": {"body_html": markup, "figures": figures or []}})
    return {
        "schema_version": "1.0", "kind_version": "1", "visibility": "app",
        "kind": "document", "subtype": subtype, "external_id": key,
        "occurred_at": datetime.fromtimestamp(stamp, timezone.utc).isoformat(),
        "metadata": meta,
        "payload": {"title": title, "content": content, **({"url": url} if url else {})},
    }


def validate_figures(markup: str, figures: list[Record]) -> None:
    anchors = re.findall(r"<figure>\s*<code>figure:([\w-]+)</code>\s*</figure>", markup)
    identifiers = [figure["id"] for figure in figures]
    if sorted(anchors) != sorted(identifiers) or len(set(identifiers)) != len(identifiers):
        raise ReadError("图表与正文位置不匹配，已保留原课程。")
    for figure in figures:
        if figure["kind"] not in {"echarts", "line", "bar", "scatter", "lab"}:
            raise ReadError("课程含有未支持的图表类型。")
        if figure["kind"] == "echarts" and not figure.get("option", {}).get("series"):
            raise ReadError("图表缺少数据。")
        json.dumps(figure, allow_nan=False)


def course_directory(directory: Path) -> Path:
    if directory.is_symlink() or not directory.is_dir():
        raise ReadError("请选择课程目录。")
    if not (directory / "course.json").exists():
        for name in LEGACY_COURSE.parts:
            directory /= name
            if directory.is_symlink() or not directory.is_dir():
                raise ReadError("请选择包含 course.json 的课程目录。")
    return directory.resolve()


def course_items(directory: Path) -> list[Record]:
    def load(path: Path) -> Record:
        if path.is_symlink() or not path.is_file():
            raise ReadError("请检查课程目录中的清单和分卷文件。")
        return json.loads(path.read_bytes())

    course = load(directory / "course.json")
    course_id = course["id"]
    if (not isinstance(course_id, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,96}", course_id)
            or not course["stages"]):
        raise ReadError("无法识别这套课程。")
    prefix = "qpp-" if course_id == LEGACY_COURSE.name else f"course-{course_id}-"
    items = []
    for n, stage in enumerate(course["stages"], 1):
        path = directory / f"volume-{n}.json"
        volume = load(path)
        stamp = path.stat().st_mtime
        if stage["id"] != volume["stage"] or not volume["chapters"]:
            raise ReadError("分卷与目录不一致，请检查课程文件。")
        for chapter in volume["chapters"]:
            for point in chapter["knowledge_points"]:
                raw = point.get("body_html", "")
                if raw.strip():
                    text = "".join(Article(raw).words)
                else:
                    raw = ""
                    text = point.get("pending_note", "").removeprefix(QUESTION_PREFIX).strip()
                    if not text:
                        raise ReadError("知识点缺少正文或问题，已保留原课程。")
                figures = point.get("figures", [])
                validate_figures(raw, figures)
                metadata = {
                    "volume": n, "section": stage["title"], "chapter": chapter["title"],
                    "lesson": chapter["lesson_number"], "position": point["sequence"],
                    "chapter_id": chapter["id"], "anchor": point["anchor"],
                    "related": point.get("prerequisite_refs", []) + point.get("continues_at", []),
                }
                items.append(document(prefix + point["anchor"], "doc", stamp, point["title"],
                                      text, metadata, markup=raw, figures=figures))
    if not items:
        raise ReadError("课程没有可读取的知识点。")
    return items


def read_documents(k: Kristal) -> list[Record]:
    rows = []
    page = 1
    while True:
        response = k.items(USER, kinds=["document"], owner_app_ids=["personos"],
                           subtypes=["doc"],
                           page=page, page_size=100, purpose="本机知识库阅读")
        if not response["complete"]:
            raise ReadError("部分原件无法读取。")
        for item in response["items"]:
            payload = item["payload"]
            blocks = payload["content"]
            rich = blocks[1]["data"] if len(blocks) > 1 else {}
            raw = rich.get("body_html", "")
            text = blocks[0]["text"]
            if not raw:
                text = text.removeprefix(QUESTION_PREFIX)
            rows.append({
                "id": item["external_id"], "title": payload["title"],
                "text": text, "subtype": item["subtype"],
                "html": "".join(Article(raw).output) if raw else "",
                "figures": json.dumps(rich.get("figures", []), ensure_ascii=False, separators=(",", ":")),
                "stamp": datetime.fromisoformat(item["occurred_at"]).timestamp(),
                **item["metadata"],
            })
        if not response["has_more"]:
            if len(rows) != response["total"]:
                raise ReadError("读取数量不完整，请重试。")
            return rows
        page += 1


def run_store(directory: Path, items: list[Record] | None = None) -> list[Record]:
    with Kristal(app="personos", data_dir=directory, storage="sqlite", pipeline="off",
                 llm_provider="mock", log_level="ERROR") as k:
        if items is not None:
            for start in range(0, len(items), 50):
                batch = items[start:start + 50]
                results = k.add(user_id=USER, items=batch)
                if len(results) != len(batch) or any(r["status"] != "accepted" for r in results):
                    raise ReadError("有原件未能写入，请检查来源内容。")
        rows = read_documents(k)
        if items is not None and {r["id"] for r in rows} != {r["external_id"] for r in items}:
            raise ReadError("写入和读回的原件不一致。")
        return rows


def publish(root: Path, scope: str, old: Record, source: str, items: list[Record]) -> list[Record]:
    # The RC has no single-item SDK delete. Replacing an isolated, verified copy also
    # removes withdrawn rows without ever touching Kristal's private tables.
    digest = hashlib.sha256(json.dumps(items, ensure_ascii=False, sort_keys=True).encode()).hexdigest()
    if old.get("digest") == digest and old.get("source") == source:
        return run_store(root / old["folder"])
    folder = Path(tempfile.mkdtemp(dir=root, prefix=scope + "-"))
    try:
        rows = run_store(folder, items)
        tmp = root / (scope + ".tmp")
        tmp.write_text(json.dumps({"folder": folder.name, "digest": digest, "source": source}))
        tmp.replace(root / (scope + ".json"))
    except BaseException:
        shutil.rmtree(folder)
        raise
    if old:
        shutil.rmtree(root / old["folder"])
    return rows


def request(root: Path, data: Record) -> Record:
    if version("kristal") != "0.2.3":
        raise ReadError("请重新构建 PersonOS 的本地知识库环境。")
    action = data["action"]
    library_actions = {"library_view", "save_library", "delete_library", "export_library", "library_choices"}
    if action in library_actions or action in {"cards", "plan_import", "import_cards", "knowledge_context", "phone_cards"}:
        # Python -I excludes the script's directory. Use only the trusted bundle.
        module_dir = str(Path(__file__).resolve().parent)
        if module_dir not in sys.path:
            sys.path.insert(0, module_dir)
        import knowledge

        if action == "phone_cards":
            return {"phoneCards": knowledge.phone_page(root, data["query"], data["offset"], data["limit"])}
        try:
            if action == "knowledge_context":
                return {"hits": knowledge.lookup(root, data["query"], library_id=data.get("libraryID"),
                                                 library_name=data.get("name"))}
            if action in library_actions:
                import knowledge_libraries
                return knowledge_libraries.request(root, data)
            if action == "plan_import":
                return {"plan": knowledge.plan_import(root, Path(data["path"]))}
            if action == "import_cards":
                knowledge.merge_import(root, Path(data["path"]), data.get("token"))
        except ValueError as exc:
            raise ReadError(str(exc)) from exc
        cards = knowledge.list_cards(root, view=True)
        return {"cardJSON": json.dumps(cards, ensure_ascii=False, separators=(",", ":")), "count": len(cards)}
    scope = "course"
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (root / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        pointer = root / (scope + ".json")
        old = json.loads(pointer.read_bytes()) if pointer.exists() else {}
        if old and (not re.fullmatch(scope + r"-[a-z0-9_]{8}", old["folder"])
                    or (root / old["folder"]).is_symlink()
                    or not (root / old["folder"]).is_dir()):
            raise ReadError("本机知识库目录异常。")
        source = old.get("source", "")
        if action == "list":
            rows = run_store(root / old["folder"]) if old else []
        elif action == "remove":
            if old:
                pointer.unlink()
                shutil.rmtree(root / old["folder"])
            rows, source = [], ""
        elif action in {"import", "refresh"}:
            source = data["path"] if action == "import" else source
            if not source or not Path(source).is_absolute():
                raise ReadError("请选择课程目录。")
            folder = course_directory(Path(source))
            source = str(folder)
            rows = publish(root, scope, old, source, course_items(folder))
        else:
            raise ReadError("不支持此操作。")
        return {"source": source, "rows": rows}


if __name__ == "__main__":
    os.umask(0o077)
    root = Path(sys.argv[1]).resolve()
    # Keep the SDK away from the invoking shell's .env, TOML and provider credentials.
    for key in tuple(os.environ):
        if key.startswith(("KRISTAL_", "OPENAI_", "LANGFUSE_")):
            del os.environ[key]
    os.chdir(Path(__file__).resolve().parent)
    try:
        response = request(root, json.load(sys.stdin))
    except ReadError as error:
        response = {"error": str(error)}
    except KristalError as error:
        response = {"error": f"本机知识库操作未完成（{error.code}）。"}
    except (OSError, ValueError, KeyError, TypeError) as error:
        response = {"error": f"无法读取资料，请检查目录、文件格式和权限（{type(error).__name__}）。"}
    json.dump(response, sys.stdout, ensure_ascii=False)
