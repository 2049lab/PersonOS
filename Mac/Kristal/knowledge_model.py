"""Application-local Kristal facet for structured, curated knowledge."""
from __future__ import annotations

import hashlib
import json
import re
import unicodedata
from typing import Annotated, Any, Iterator, Sequence

from kristal.domain import timeutil
from kristal.domain.access.labels import PermissionGroup
from kristal.domain.memory.base import MemoryModel, MemoryQuery, MemoryReader, RecallQuery, RecallScope
from kristal.domain.memory.model import BuildInput, Candidate, InputSegment, MemoryDraft, MemoryRecord, UserKey
from kristal.domain.models import ItemRecord
from kristal.domain.observation.kinds.common import (
    GapDurationSegmentation, ItemThread, TieredSummaryBuilder, TimelineRenderer,
)
from kristal.domain.observation.model import RenderedSegment, SegmentChange, SegmentDraft, Understanding, Unit
from kristal.domain.observation.profiles import ObservationProfile
from kristal.domain.observation.strategies import SegmentUnderstander, UnderstandContext, UnitExtractor
from kristal.domain.ports import Generator
from pydantic import BaseModel, ConfigDict, Field, StringConstraints

import knowledge_legacy as legacy

APP = "personos"
USER = "local"
TYPE = "knowledge"
FORMAT = "knowledge-markdown-v1"
LEGACY = "knowledge-card-v2"
SCOPE = "document/doc"
Text = Annotated[str, StringConstraints(strict=True, pattern=r"\S")]
Row = dict[str, Any]


class KnowledgeCard(BaseModel):
    """The same Markdown is used by the reader and the memory."""
    model_config = ConfigDict(extra="forbid", strict=True)
    title: Text
    content: Text
    aliases: list[Text] = Field(default_factory=list)


class ImportCard(KnowledgeCard):
    id: Annotated[str, Field(pattern=r"^[A-Za-z0-9_-]{1,96}$")]


def as_card(row: Row) -> Row:
    if row.get("schemaVersion") != 2:
        return row
    card = {k: row[k] for k in ("id", "title", "aliases") if k in row}
    return {**card, "content": legacy.markdown(row)}


def read_source(content: bytes, *, inferred: set[str] | None = None) -> list[Row]:
    cards: dict[str, Row] = {}
    for number, line in enumerate(content.splitlines(), 1):
        if not line.strip():
            continue
        try:
            obj = json.loads(line)
            if not isinstance(obj, dict):
                raise ValueError("Expected a card object")
            if obj.get("schemaVersion") == 2:
                legacy.LegacyCard.model_validate_json(line)
                as_card(obj)
            else:
                if "id" not in obj:
                    title = KnowledgeCard.model_validate(obj).title
                    obj["id"] = hashlib.sha256(normalize(title).encode()).hexdigest()[:32]
                    if inferred is not None:
                        inferred.add(obj["id"])
                ImportCard.model_validate(obj)
        except (KeyError, AttributeError, TypeError, ValueError) as exc:
            raise ValueError(f"第 {number} 行卡片格式错误，请检查标题、正文和旧版字段。") from exc
        if obj["id"] in cards:
            raise ValueError(f"第 {number} 行的卡片 ID 重复。")
        cards[obj["id"]] = obj
    if not cards:
        raise ValueError("没有可导入的知识卡片。")
    return list(cards.values())


def document(row: Row, position: int, stamp: str) -> Row:
    # Preserve the exact historical object as source evidence, including its figures.
    if row.get("schemaVersion") == 2:
        fmt, info, text = LEGACY, {"position": position, "card": row}, legacy.source_text(row)
    else:
        fmt, text = FORMAT, row["content"]
        info = {"position": position, **{k: v for k, v in row.items() if k != "content"}}
    return {
        "schema_version": "1.0", "kind_version": "1", "kind": "document", "subtype": "doc",
        "visibility": "app", "external_id": "knowledge-" + row["id"], "occurred_at": stamp,
        "metadata": {"format": fmt},
        "payload": {"title": row["title"], "content": [
            {"type": "text", "text": text}, {"type": "json", "data": info},
        ]},
    }


class CardUnits(UnitExtractor):
    def extract(self, item: ItemRecord) -> list[Unit]:
        text, info = item.payload["content"]
        data = info["data"]
        card = as_card(data["card"]) if "card" in data else {**data, "content": text["text"]}
        identity = {k: card[k] for k in ("id", "title", "aliases") if k in card}
        blocks = ({"type": "text", "text": card["content"]}, {"type": "json", "data": identity})
        return [Unit(item.item_id, item.version, {"block": 1}, timeutil.parse(item.occurred_at), None,
                     blocks, PermissionGroup.of(item),
                     timeutil.offset_of(item.occurred_at), timeutil.parse(item.updated_at))]


class CardRenderer(TimelineRenderer):
    def render(self, draft: SegmentDraft) -> RenderedSegment:
        unit, = draft.units
        result = super().render(draft)
        result.text = unit.content[0]["text"]
        result.data = unit.content[1]["data"]
        result.entries[0]["content"] = [unit.content[0]]
        return result


class CardSummary(SegmentUnderstander):
    def understand(self, seg: RenderedSegment, ctx: UnderstandContext) -> Understanding:
        return Understanding(seg.data["title"], seg.text.strip().split("\n\n", 1)[0][:320])


def card_profile() -> ObservationProfile:
    return ObservationProfile(
        name="knowledge_markdown", selector=SCOPE, threads=ItemThread(), units=CardUnits(),
        segmentation=GapDurationSegmentation(silence=0), renderer=CardRenderer(),
        understander=CardSummary(), builder=TieredSummaryBuilder(),
        accepts=lambda i: i.owner_app_id == APP and (i.metadata or {}).get("format") in (LEGACY, FORMAT),
    )


def normalize(text: str) -> str:
    return unicodedata.normalize("NFKC", text).casefold().strip()


def keywords(card: Row) -> Iterator[str]:
    yield card["title"]
    yield re.sub(r"(?:策略|因子)$", "", card["title"]).strip()
    yield from card.get("aliases", [])
    for name, _ in details(card.get("content", "")):
        yield name


def mentioned(name: str, query: str) -> bool:
    if name == query:
        return bool(name)
    if len(name) < 2 or name not in query:
        return False
    return not name.isascii() or bool(re.search(r"(?<![a-z0-9])" + re.escape(name) + r"(?![a-z0-9])", query))


def details(text: str) -> Iterator[tuple[str, str]]:
    """Keep the existing variant and implementation lookups for migrated editions."""
    for chapter in text.split("\n## "):
        if not chapter.startswith(("本地实现\n", "相关变体\n")):
            continue
        for subsection in chapter.split("\n### ")[1:]:
            name, _, body = subsection.partition("\n")
            yield name, body.strip()


def from_memory(data: Row, text: str) -> Row:
    # A previous edition can still be read before switching or after rollback.
    return as_card(data["card"]) if "card" in data else {**data, "content": text}


def excerpt(memory: Row, query: str) -> str:
    card = from_memory(memory["data"], memory["content"])
    text = normalize(query)
    concept = normalize(re.sub(r"(?:策略|因子)$", "", card["title"]))
    wants_code = any(word in text for word in ("源码", "实现", "口径", "qpp", "代码"))
    parts = []
    for name, body in details(card["content"]):
        if normalize(name) == concept and not wants_code:
            continue
        if mentioned(normalize(name), text):
            parts.append(name + "\n" + body)
    body = card["content"]
    for heading in ("本地实现", "相关变体", "参考资料", "官方条目与读图细节"):
        body = body.partition("\n## " + heading + "\n")[0]
    return "\n\n".join([*parts, body.strip()])


def relevance(card: Row, query: str) -> int:
    best = 0
    for n, value in enumerate(keywords(card)):
        name = normalize(value)
        if not name:
            continue
        if name == query:
            if n < 2:
                return 2000
            return 1800 if "历史检索名" in card["content"] and value in card.get("aliases", []) else 1500
        if mentioned(name, query):
            priority = 2 if n < 2 or ("历史检索名" in card["content"] and value in card.get("aliases", [])) else 1
            best = max(best, min(256, len(name)) * 4 + priority)
    return best


class KnowledgeParams(BaseModel):
    model_config = ConfigDict(extra="forbid")


class KnowledgeMemoryModel(MemoryModel):
    """Each curated card is a closed source segment in the current edition."""

    memory_type = TYPE
    params_model = KnowledgeParams
    sources = (SCOPE,)
    debounce_seconds = 0
    default_limit = 5

    def __init__(self, count: int):
        self.count = count

    def affected_units(self, changes: Sequence[SegmentChange]) -> set[str]:
        return {c.segment_id for c in changes}

    def gather(self, key: UserKey, unit: str, reader: MemoryReader) -> BuildInput:
        for seg in reader.segments_by_ids(key, [unit]):
            if (not seg.superseded and self.consumes(seg.kind, seg.subtype, seg.owner_app_id)
                    and seg.owner_app_id == APP and "id" in seg.data):
                part = InputSegment.of("c1", seg, reader.material(seg), seg.text)
                return BuildInput(key, unit, primary=(part,), extra=seg.data)
        return BuildInput(key, unit)

    def generate(self, inp: BuildInput, gen: Generator, trace: str = "-") -> list[MemoryDraft]:
        if inp.empty:
            return []
        part, = inp.primary
        return [MemoryDraft(part.text, inp.extra, part.start_at, part.end_at,
                            ((part.segment_id, 1.0),), level="card")]

    def order(self, records: list[MemoryRecord]) -> list[MemoryRecord]:
        return sorted(records, key=lambda m: m.data.get("id", str(m.data.get("position", ""))))

    def present(self, record: MemoryRecord, render) -> Row:
        return dict(record.data)

    def recall(self, q: RecallQuery, scope: RecallScope, store: MemoryQuery) -> list[Candidate]:
        if not scope.label_ids:
            return []
        rows = store.by_time(q.key, TYPE, scope.label_ids, q.time_lo, q.time_hi, ["card"],
                             self.count, scope.exclude)
        term = normalize(q.query or "")
        scored = [(relevance(from_memory(m.data, m.content_template), term) if term else 1, m) for m in rows]
        ranked = sorted((p for p in scored if p[0]), key=lambda p: (-p[0], p[1].data.get("id", str(p[1].data.get("position", "")))))
        return [Candidate(m.memory_id, n, score) for n, (score, m) in enumerate(ranked[:q.limit], 1)]
