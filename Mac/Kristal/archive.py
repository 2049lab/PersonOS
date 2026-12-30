"""Authoritative local Items. Only the pinned Kristal runtime opens its store."""
from __future__ import annotations

import base64
import fcntl
import hashlib
import json
import mimetypes
import os
import sys
import uuid
from dataclasses import dataclass
from datetime import datetime
from importlib.metadata import version
from pathlib import Path
from time import monotonic
from typing import Any

from kristal import Kristal, KristalError
from kristal.api.common import Caller
from kristal.domain.capture.file_formats import CODE_EXTENSION_LANG, DOCUMENT_EXTENSIONS, ext_of
from kristal.domain.errors import DomainError
from kristal.domain.timeutil import ts_key

USER = "local"
APP = "personos"
BROWSER_ORIGIN = "x.personos.browser"
PAGE = 32
BATCH_PAGES = 4
BATCH_CHARS = 512 * 1024
CONTINUATION_BYTES = 8 * 1024 * 1024
CONTINUATION_SECONDS = 0.25
ORIGINS = {"ChatGPT": "x.personos.chatgpt", "Codex": "codex", "Claude Code": "claude_code", "Hermes": "x.personos.hermes",
           "OpenCode": "x.personos.opencode", "OpenClaw": "x.personos.openclaw", "DeepSeek Harness": "x.personos.dsh",
           "Gemini CLI": "x.personos.gemini", "Kimi CLI": "x.personos.kimi"}
Record = dict[str, Any]


class ArchiveError(Exception):
    pass


class RevisionChanged(ArchiveError):
    """The caller's projection was superseded by a different writer."""


def key(identifier: str) -> str:
    return "po-" + hashlib.sha256(identifier.encode()).hexdigest()


def stamp(seconds: float) -> str:
    return datetime.fromtimestamp(seconds).astimezone().isoformat()


def existing(k: Kristal, identifier: str) -> Record | None:
    result = k.items(USER, owner_app_ids=[APP], external_ids=[key(identifier)], purpose="核对原件")
    if not result["complete"] or result["total"] > 1 or len(result["items"]) != result["total"]:
        raise ArchiveError("原件标识冲突或不可读。")
    return next(iter(result["items"]), None)


def check_identity(old: Record | None, identifier: str, channel: str) -> None:
    if not old:
        return
    meta = old["metadata"]
    if meta["id"] != identifier or meta["channel"] != channel:
        raise ArchiveError("记录标识冲突。")


def attachment(k: Kristal, data: Record, old: Record | None) -> Record | None:
    row = data["capture"]
    if data.get("path"):
        file = Path(data["path"])
        if not file.is_absolute() or file.is_symlink() or not file.is_file():
            raise ArchiveError("请选择可读取的普通文件。")
        name = file.name
        source = file
    elif data.get("image"):
        source = base64.b64decode(data["image"], validate=True)
        name = row["attachment"]
    elif row.get("attachment"):
        if not old or old["metadata"].get("attachment") != row["attachment"]:
            raise ArchiveError("原附件不存在。")
        return file_block(old)
    else:
        return None
    mime = mimetypes.guess_type(name)[0] or "application/octet-stream"
    if Path(name).suffix.lower() == ".m4a":
        mime = "audio/mp4"
    if (len(source) if isinstance(source, bytes) else source.stat().st_size) > 200 * 1024 * 1024:
        raise ArchiveError("当前 Kristal 单个文件上限为 200 MiB，源文件已保留。")
    blob = k.put_blob(source, user_id=USER, mime_type=mime, name=name)
    family = mime.split("/")[0]
    return {"type": family if family in {"image", "audio", "video"} else "file",
            "name": name, "mime_type": mime, "ref": {"blob_id": blob["blob_id"]}}


def file_block(item: Record) -> Record | None:
    payload = item["payload"]
    if item["kind"] == "media":
        return {"name": item["metadata"]["attachment"], "type": payload["media_type"],
                "mime_type": payload["mime_type"], "ref": payload["ref"]}
    return next((b for b in payload.get("content", []) if b.get("ref")), None)


def standalone_media(block: Record, row: Record) -> bool:
    """Only send raw, parseable files through the SDK unpacker. Preserve extracted excerpts."""
    if block["type"] != "file":
        return True
    extension = ext_of(block["name"])
    return not (row["text"] or row["html"]) and (extension in DOCUMENT_EXTENSIONS or extension in CODE_EXTENSION_LANG)


def messages(row: Record, old: Record | None) -> list[Record]:
    prior = old["payload"]["messages"] if old else []
    if not row.get("turns"):
        return prior
    if len(row["turns"]) < len(prior):
        raise ArchiveError("会话已回滚，当前版本不能移除单条消息，保留上次记录。")
    return [{"role": t["role"], "id": f"turn-{i:09d}", "at": stamp(t["at"]),
             "content": [{"type": "text", "text": t["text"]}]}
            for i, t in enumerate(row["turns"])]


def check_export(old: Record, new: Record) -> bool:
    """A second ChatGPT export may select a different branch of the same conversation."""
    def signature(message: Record) -> tuple:
        return message["role"], message["content"][0]["text"], datetime.fromisoformat(message["at"])

    before, after = old["payload"], new["payload"]
    previous = [signature(m) for m in before["messages"]]
    current = [signature(m) for m in after["messages"]]
    if current[:len(previous)] != previous:
        raise ArchiveError("导出会话的分支或旧发言已改变，已保留原记录。")
    meta = dict(new["metadata"], updated=old["metadata"]["updated"])
    return len(previous) == len(current) and before["title"] == after["title"] and meta == old["metadata"]


def transcript(parts: list[Record], source: str) -> str:
    return "\n\n".join(("我" if m["role"] == "user" else source) + "\n" + m["content"][0]["text"]
                       for m in parts)


def web_turns(payload: Record) -> list[Record]:
    return next((block["data"]["turns"] for block in payload.get("content", [])
                 if block["type"] == "json" and "turns" in block["data"]), [])


def media_passages(payload: Record, duration=None):
    """Project evidence for one local blob. Never flatten it into capture.text or owner notes."""
    if payload.get("withheld") or not isinstance(payload.get("ref"), dict) or payload["ref"].get("withheld"):
        return
    family = payload.get("media_type")
    if family == "image":
        for kind in ("description", "ocr"):
            value = payload.get(kind)
            if isinstance(value, str) and value.strip() and "\0" not in value:
                yield dict(kind=kind, text=value.strip())
        return
    if family != "audio":
        return
    track = payload.get("transcript")
    if not isinstance(track, dict) or track.get("withheld"):
        return
    segments = track.get("segments")
    # A summary text can include withheld segments. Use only the segment list if present.
    if segments is None:
        segments = [dict(text=track.get("text"))]
    if not isinstance(segments, list):
        return
    bound = payload.get("duration_ms")
    if type(duration) in (int, float) and 0 < duration < 10**9:
        bound = round(duration * 1000)
    for segment in segments:
        if not isinstance(segment, dict) or segment.get("withheld"):
            continue
        text = segment.get("text")
        if not isinstance(text, str) or not text.strip() or "\0" in text:
            continue
        entry = dict(kind="speech", text=text.strip())
        span = segment.get("time_ms")
        if span is not None:
            if (not isinstance(span, list) or len(span) != 2 or any(type(v) is not int for v in span)
                    or not 0 <= span[0] < span[1] < 10**12
                    or (type(bound) is int and bound > 0 and (span[0] >= bound or span[1] > bound + 50))):
                continue
            entry["time_ms"] = span
        yield entry


def edit_media(payload: Record, edit: Record, duration) -> None:
    kind = edit.get("kind")
    family = payload["media_type"]
    if not ((family == "audio" and kind == "speech") or (family == "image" and kind in ("description", "ocr"))):
        raise ArchiveError("文字与原件类型不匹配。")
    key = "transcript" if kind == "speech" else kind
    if edit.get("clear") is True:
        payload.pop(key, None)
        return
    if kind == "speech":
        segments = edit.get("segments")
        if not isinstance(segments, list) or not segments or any(
                not isinstance(s, dict) or set(s) - {"text", "time_ms"} for s in segments):
            raise ArchiveError("转写缺少有效片段。")
        payload[key] = dict(segments=segments)
    else:
        payload[key] = edit.get("text")
    entries = [p for p in media_passages(payload, duration) if p["kind"] == kind]
    if len(entries) != (len(segments) if kind == "speech" else 1):
        raise ArchiveError("请检查文字内容和片段时间是否在原件范围内。")


def build(k: Kristal, data: Record, old: Record | None) -> Record:
    row, channel = data["capture"], data["channel"]
    if channel not in {"files", "agents", "manual", "browser"}:
        raise ArchiveError("无法识别的资料来源。")
    if old and old["metadata"]["url"] != row["url"]:
        raise ArchiveError("记录来源冲突。")
    meta = {field: row[field] for field in ("id", "kind", "url", "source", "note", "tags", "anchor",
            "created", "updated", "occurred", "timeSource", "duration") if field in row}
    meta.update(channel=channel, attachment="")
    if old:
        meta["created"] = old["metadata"]["created"]
        for field in ("occurred", "timeSource", "duration"):
            if field not in meta and field in old["metadata"]:
                meta[field] = old["metadata"][field]
    item = dict(schema_version="1.0", kind_version="1", external_id=key(row["id"]), visibility="app",
                occurred_at=stamp(meta.get("occurred", meta["created"])), metadata=meta)
    if channel == "agents" and row["source"] == "Codex":
        counts = old["metadata"].get("imageCounts") if old else None
        if row.get("turns"):
            counts = {str(i): t["imageCount"] for i, t in enumerate(row["turns"])
                      if t["role"] == "user" and t.get("imageCount")}
        if counts:
            meta["imageCounts"] = counts
    title = row["title"]
    structured = old["kind"] == "conversation" if old else (
        row.get("turns") and all(t.get("at") is not None for t in row["turns"]))
    if channel == "agents" and structured:
        turns = messages(row, old)
        if transcript(turns, row["source"]) != row["text"]:
            raise ArchiveError("会话正文与角色记录不一致。")
        item.update(kind="conversation", subtype="agent.session",
                    source={"origin": ORIGINS[row["source"]]}, payload=dict(title=title, messages=turns))
        return item

    if channel == "agents":
        if row.get("turns"):
            meta["userTimes"] = [t["at"] for t in row["turns"] if t["role"] == "user" and t.get("at")]
        elif old and "userTimes" in old["metadata"]:
            meta["userTimes"] = old["metadata"]["userTimes"]
    block = attachment(k, data, old)
    if block:
        meta["attachment"] = block["name"]
    if channel == "files" and block and standalone_media(block, row):
        family = block["type"]
        # Only an annotation on exactly this blob can retain or edit its evidence.
        # A folder refresh may reuse the same external id for completely different bytes.
        reuse = (old and old["kind"] == "media" and data.get("annotation") and not data.get("path")
                 and not data.get("image") and old["payload"]["ref"] == block["ref"])
        payload = dict(old["payload"]) if reuse else {}
        payload.update(title=title, media_type=family, ref=block["ref"], mime_type=block["mime_type"])
        if "mediaEdit" in data:
            if (not reuse or old.get("withheld") or row.get("itemID") != old["item_id"]
                    or row.get("itemVersion") != old["version"]):
                raise ArchiveError("原件已变化，请重新打开。")
            edit_media(payload, data["mediaEdit"], meta.get("duration"))
        item.update(kind="media", subtype=family, payload=payload)
        return item
    content = [{"type": "text", "text": row["text"]}]
    extras = {"html": row["html"]} if row["html"] else {}
    if channel == "browser" and row["kind"] == "conversation":
        # An annotation edit comes from the search index, which stores only the rendered text.
        dialogue = row.get("turns") or (web_turns(old["payload"]) if old else [])
        if dialogue:
            if any(m["role"] not in {"user", "assistant"} or m.get("at") is not None for m in dialogue):
                raise ArchiveError("网页发言格式不正确。")
            rendered = "\n\n".join(("我" if m["role"] == "user" else row["source"]) + "\n" + m["text"] for m in dialogue)
            if rendered != row["text"]:
                raise ArchiveError("网页对话与发言记录不一致。")
            extras.update(html=row["html"], turns=dialogue)
    if extras:
        content.append({"type": "json", "data": extras})
    if block:
        content.append(block)
    if channel == "browser":
        item["source"] = {"origin": BROWSER_ORIGIN}
    subtype = "note" if channel == "manual" else "doc"
    item.update(kind="document", subtype=subtype, payload={"title": title, "content": content})
    if row["url"]:
        item["payload"]["url"] = row["url"]
    return item


def project(k: Kristal, item: Record) -> Record:
    row = dict(item["metadata"])
    channel = row.pop("channel")
    row.pop("imageCounts", None)
    if item["external_id"] != key(row["id"]):
        raise ArchiveError("原件身份核对失败。")
    payload = item["payload"]
    if item["kind"] == "conversation":
        text = transcript(payload["messages"], row["source"])
        row["userTimes"] = [datetime.fromisoformat(m["at"]).timestamp()
                            for m in payload["messages"] if m["role"] == "user"]
    else:
        text = "".join(b["text"] for b in payload.get("content", []) if b["type"] == "text")
    if channel == "browser" and (web := web_turns(payload)):
        row["turns"] = web
    if (channel == "agents" and row["source"] == "Codex"
            and ("<image name=" in text or "# Files mentioned by the user:" in text)):
        # Give the shared prompt cleaner the old message boundaries, never split quoted roles.
        row["turns"] = dialogue(item)
    markup = next((b["data"]["html"] for b in payload.get("content", []) if b["type"] == "json" and "html" in b["data"]), "")
    row.update(title=payload["title"], text=text, html=markup)
    result = dict(capture=row, channel=channel, itemID=item["item_id"],
                  version=item["version"], subtype=item["subtype"])
    block = file_block(item)
    if block:
        bid = block["ref"]["blob_id"]
        location = k.blob(USER, bid, purpose="读取本机附件")
        row["mimeType"] = block.get("mime_type") or location["mime_type"]
        result.update(blobID=bid, blobPath=location["path"])
        if (channel == "files" and item["kind"] == "media" and not item.get("withheld")
                and payload.get("media_type") in ("image", "audio")):
            passages = list(media_passages(payload, row.get("duration")))
            result["mediaPassages"] = json.dumps(passages, ensure_ascii=False, separators=(",", ":"))
    return result


def dialogue(item: Record) -> list[Record]:
    """Read one conversation on demand. Never split a structured message on speaker-like text."""
    turns = read_turns(item)
    counts = item["metadata"].get("imageCounts", {})
    for i, turn in enumerate(turns):
        if turn["role"] == "user" and str(i) in counts:
            turn["imageCount"] = counts[str(i)]
    return turns


def read_turns(item: Record) -> list[Record]:
    payload = item["payload"]
    if item["kind"] == "conversation":
        return [dict(role=m["role"], text=m["content"][0]["text"], at=datetime.fromisoformat(m["at"]).timestamp())
                for m in payload["messages"] if m["role"] in {"user", "assistant"}]
    if turns := web_turns(payload):
        return turns

    # Older documents and imports without timestamps only have the display transcript.
    text = "".join(b["text"] for b in payload["content"] if b["type"] == "text")
    speakers = {"我": "user", item["metadata"]["source"]: "assistant"}
    if text.partition("\n")[0] not in speakers:
        return [dict(role="unknown", text=text)]
    result = []
    paragraphs: list[str] = []
    for block in text.split("\n\n"):
        name, newline, body = block.partition("\n")
        if newline and name in speakers:
            if paragraphs:
                result[-1]["text"] = "\n\n".join(paragraphs)
            result.append(dict(role=speakers[name]))
            paragraphs = [body]
        else:
            paragraphs.append(block)
    if not result:
        return [dict(role="unknown", text=text)]
    result[-1]["text"] = "\n\n".join(paragraphs)
    return result


@dataclass
class IndexScan:
    """A single worker's disposable pagination cursor. Never retain payloads or a database lease."""
    revision: str | None = None
    ids: list[str] | None = None

    def page(self, k: Kristal, number: int, scope: Record) -> Record:
        purpose = "重建本机原件查询索引"
        offset = (number - 1) * PAGE
        if self.ids is None:
            result = k.items(USER, owner_app_ids=[APP], **scope, page=number, page_size=PAGE, purpose=purpose)
            # Kristal 0.2.3 loads and sorts the whole catalog on every items() page.
            # Only use its payload-free owner index to plan a full-library scan. Browser
            # reads and permission-filtered catalogs keep the SDK's scoped pagination.
            if number == 1 and not scope and result["complete"] and result["total"] > 2 * PAGE:
                rows = k.services.ctx.items.list_light(k.account_domain, USER, owner_app_ids=[APP])
                if len(rows) == result["total"]:
                    rows.sort(key=lambda row: (ts_key(row.occurred_at), row.item_id), reverse=True)
                    ids = [row.item_id for row in rows]
                    if ids[:PAGE] == [item["item_id"] for item in result["items"]]:
                        self.ids = ids
            return result

        # All contents still pass through the SDK's authorization, withholding and audit.
        ids = self.ids[offset:offset + PAGE]
        if not ids:
            raise ArchiveError("原件分页异常。")
        batch = k.get_items(USER, ids, purpose=purpose)
        if (not batch["complete"] or batch["not_found"]
                or any(item["owner_app_id"] != APP for item in batch["items"])
                or [item["item_id"] for item in batch["items"]] != ids):
            raise ArchiveError("原件读取不完整。")
        return dict(items=batch["items"], complete=True, has_more=offset + PAGE < len(self.ids), total=len(self.ids))


def _projected_text_bytes(capture: Record) -> int:
    # Legacy dialogues carry both a display transcript and the original turns.
    size = sum(len(value.encode("utf-8")) for value in capture.values() if isinstance(value, str))
    return size + sum(len(turn["text"].encode("utf-8")) for turn in capture.get("turns") or ())


def index_batch(k: Kristal, data: Record, scan: IndexScan | None = None) -> Record:
    """Amortize SDK startup across pages while yielding the lease between batches."""
    browser = data.get("channel") == "browser"
    scope = dict(kinds=["document"], subtypes=["doc"], origins=[BROWSER_ORIGIN]) if browser else {}
    page = data.get("page", 1)
    if not isinstance(page, int) or page < 1:
        raise ArchiveError("原件分页异常。")
    scan = scan or IndexScan()
    if browser or page == 1 or scan.revision != data.get("revision"):
        scan.ids = None
    scan.revision = data.get("revision")
    # Keep the first response and scoped reads small. Only a validated owner
    # cursor can amortize the SDK lease over several transcript-heavy pages.
    continuation = scan.ids is not None
    budget = CONTINUATION_BYTES if continuation else BATCH_CHARS
    deadline = monotonic() + CONTINUATION_SECONDS
    rows = []
    for _ in range(BATCH_PAGES):
        result = scan.page(k, page, scope)
        if not result["complete"] or (result["has_more"] and not result["items"]):
            raise ArchiveError("原件读取不完整。")
        for item in result["items"]:
            if browser and item["metadata"]["channel"] != "browser":
                raise ArchiveError("剪藏来源与原件通道不符。")
            row = project(k, item)
            rows.append(row)
            if continuation:
                budget -= _projected_text_bytes(row["capture"])
            else:
                budget -= sum(len(value) for value in row["capture"].values() if isinstance(value, str))
            budget -= len(row.get("mediaPassages", "").encode("utf-8"))
        page += 1
        # Yield between complete SDK pages so the cursor never loses a row.
        if not result["has_more"] or budget <= 0 or (continuation and monotonic() >= deadline):
            break
    if not result["has_more"]:
        scan.ids = None
    return dict(rows=rows, more=result["has_more"], nextPage=page, total=result["total"])


def operate(k: Kristal, data: Record, scan: IndexScan | None = None) -> Record:
    op = data["op"]
    if op == "page":
        return index_batch(k, data, scan)
    if op == "dialogue":
        item = existing(k, data["id"])
        check_identity(item, data["id"], data["channel"])
        if not item or item["metadata"]["kind"] != "conversation":
            raise ArchiveError("找不到这段会话。")
        return dict(rows=[], turns=dialogue(item))
    if op not in {"put", "migrate", "remove"}:
        raise ArchiveError("未知的原件操作。")
    identifier = data["capture"]["id"] if op != "remove" else data["id"]
    old = existing(k, identifier)
    check_identity(old, identifier, data["channel"])
    if op == "remove":
        if old:
            # Remove the individual item through the capture service.
            caller = Caller(k.app_id, k.account_domain, USER, None, "aksk")
            k.services.items.delete(caller, old["item_id"])
            if existing(k, identifier):
                raise ArchiveError("删除未完成。")
        return dict(rows=[])
    if (old and data.get("annotation") and data["channel"] == "agents"
            and old["metadata"]["source"] == "Codex"):
        # A title/note edit comes from a cleaned search projection. Preserve the actual old body.
        data["capture"]["text"] = project(k, old)["capture"]["text"]
        data["capture"].pop("turns", None)
    item = build(k, data, old)
    if op == "migrate" and old:
        # Retry after an interruption, never roll back a newer SDK version.
        if any(item[field] != old[field] for field in ("kind", "subtype", "metadata", "payload")):
            raise ArchiveError("原件已被修改，已暂停迁移以保护两份内容。")
        return dict(rows=[project(k, old)])
    if (old and item["kind"] == "conversation" and item["metadata"]["source"] == "ChatGPT"
            and check_export(old, item)):
        return dict(rows=[project(k, old)])
    [result] = k.add(user_id=USER, items=[item])
    if result["status"] not in {"accepted", "updated", "duplicate"}:
        raise ArchiveError("Kristal 未接收原件（%s）。" % result.get("error", {}).get("error", "unknown"))
    stored = k.item(USER, result["item_id"], purpose="核验保存的原件")["item"]
    entry = project(k, stored)
    for name in ("id", "title", "text", "kind", "url", "source", "note", "tags", "anchor", "html"):
        if entry["capture"][name] != data["capture"][name]:
            raise ArchiveError("原件读回校验未通过。")
    return dict(rows=[entry])


def request(root: Path, data: Record, scan: IndexScan | None = None) -> Record:
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    coordination = root / ".personos"
    coordination.mkdir(mode=0o700, exist_ok=True)
    generation = coordination / "revision"
    with (coordination / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        revision = generation.read_text() if generation.exists() else ""
        if scan and (data["op"] != "page" or scan.revision != revision):
            scan.ids = None
        if "revision" in data and data["revision"] != revision:
            raise RevisionChanged("另一个窗口刚更新了资料，请重新载入。")
        if data["op"] not in {"page", "dialogue"}:
            # Invalidate readers even if this process exits between the SDK commit and reply.
            revision = uuid.uuid4().hex
            tmp = coordination / ".revision.tmp"
            tmp.write_text(revision)
            tmp.replace(generation)
        with Kristal(app=APP, data_dir=root, storage="sqlite", pipeline="off",
                     llm_provider="mock", log_level="ERROR") as k:
            return dict(operate(k, dict(data, revision=revision), scan), revision=revision)


def serve(root: Path) -> None:
    from loguru import logger

    scan = IndexScan()
    for line in sys.stdin.buffer:
        try:
            result = request(root, json.loads(line), scan)
        except RevisionChanged as error:
            result = dict(error=str(error), revisionChanged=True)
        except ArchiveError as error:
            result = dict(error=str(error))
        except (KristalError, DomainError) as error:
            if isinstance(error, DomainError) and error.http_status == 409:
                result = dict(error="Kristal 已将这份原件用于记忆，暂不支持单独删除。")
            else:
                result = dict(error=f"Kristal 未能完成操作（{error.code}）。")
        except (OSError, ValueError, TypeError, KeyError) as error:
            result = dict(error=f"原件处理失败（{type(error).__name__}）。")
        finally:
            # The standalone worker owns all its sinks. rc1 leaves a queued file
            # sink open after SDK close. Keep the SDK lease scoped to request().
            logger.remove()
        print(json.dumps(result, ensure_ascii=False, allow_nan=False), flush=True)


if __name__ == "__main__":
    os.umask(0o077)
    os.chdir(Path(__file__).resolve().parent)
    if version("kristal") != "0.2.3":
        sys.exit(1)
    serve(Path(sys.argv[1]).resolve())
