"""Application-local Kristal facet for structured, curated knowledge."""
from __future__ import annotations

import hashlib
import json
import re
import unicodedata
from typing import Annotated, Any, Iterator, Mapping, Sequence

from kristal.domain import timeutil
from kristal.domain.access.labels import PermissionGroup
from kristal.domain.memory.base import MemoryModel, MemoryQuery, MemoryReader, RecallQuery, RecallScope
from kristal.domain.memory.model import BuildInput, Candidate, InputSegment, MemoryDraft, MemoryRecord, UserKey
from kristal.domain.models import ItemRecord
from kristal.domain.observation.kinds.common import (
    GapDurationSegmentation, ItemThread, TimelineRenderer,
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


def as_card(row: Row, *, archived: bool = False) -> Row:
    if row.get("schemaVersion") != 2:
        return row
    card = {k: row[k] for k in ("id", "title", "aliases") if k in row}
    return {**card, "content": legacy.markdown(row, archived=archived)}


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
        "metadata": {"format": fmt, "purpose": "knowledge_base"},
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
        return result


class CardSummary(SegmentUnderstander):
    def understand(self, seg: RenderedSegment, ctx: UnderstandContext) -> Understanding:
        return Understanding(seg.entries[0]["content"][1]["data"]["title"], seg.text.strip().split("\n\n", 1)[0][:320])


def card_profile() -> ObservationProfile:
    return ObservationProfile(
        name="knowledge_markdown", selector=SCOPE, threads=ItemThread(), units=CardUnits(),
        segmentation=GapDurationSegmentation(silence=0), renderer=CardRenderer(),
        understander=CardSummary(),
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
    wants_code = any(word in text for word in ("源码", "实现", "口径", "代码", "source code", "implementation"))
    parts = []
    for name, body in details(card["content"]):
        if normalize(name) == concept and not wants_code:
            continue
        if mentioned(normalize(name), text):
            parts.append(name + "\n" + body)
    body = card["content"]
    for heading in ("本地实现", "相关变体", "参考资料", "官方条目与读图细节"):
        body = body.partition("\n## " + heading + "\n")[0]
    # The chat panel sends a 1,600-character excerpt. A match near the end of a
    # long card must include its own passage, not just the opening paragraph.
    if not parts and len(body) > 1600 and len(text) >= 3:
        match = re.search(re.escape(text), body, re.IGNORECASE)
        if match and match.end() > 1600:
            start = max(0, match.start() - 350)
            paragraph = body.rfind("\n\n", start, match.start())
            body = "…" + body[paragraph + 2 if paragraph >= 0 else start:]
    return "\n\n".join([*parts, body.strip()])


def topic_match(name: str, query: str, *, title: bool) -> int:
    """Match a short CJK topic in a descriptive title, even inside a longer question."""
    # A topic near the start of a title beats an incidental mention or partial alias.
    def score(width: int, start: int) -> int:
        return min(256, width) * 4 + (2 if start < 5 else 1) * int(title)

    if len(query) >= 2 and query in name and re.search(r"[\u3400-\u9fff]", query):
        return score(len(query), name.index(query))
    if len(query) < 4 or len(name) < 3:
        return 0
    best = 0
    position = 0
    for match in re.finditer(r"[\u3400-\u9fff]{3,}", name):
        run = match.group()
        for start in range(len(run) - 2):
            width = max(3, best + 1)
            while start + width <= len(run) and run[start:start + width] in query:
                best = width
                position = match.start() + start
                width += 1
    return score(best, position) if best else 0


def passage_match(body: str, query: str) -> bool:
    """Require two distinct clues in one passage visible in the initial chat excerpt."""
    if not 5 <= len(query) <= 80:
        return False
    lead = body[:1500]
    content = re.sub(r"什么|怎么|怎样|如何|哪些|一个|一下|可以|需要|一直|帮我|请问", " ", query)
    runs = re.findall(r"[\u3400-\u9fff]{2,}", content)
    triples = {run[i:i+3] for run in runs for i in range(len(run)-2) if run[i:i+3] in lead}
    if not triples:
        return False
    pairs = {run[i:i+2] for run in runs for i in range(len(run)-1) if run[i:i+2] in lead}
    for anchor in triples:
        others = [word for word in pairs if word not in anchor and anchor in content.replace(word, " ")]
        for line in lead.splitlines():
            pos = line.find(anchor)
            if pos >= 0 and any(word in line[max(0, pos-120):pos+123] for word in others):
                return True
    return False


def relevance(card: Row, query: str) -> int:
    best = 0
    for n, value in enumerate(keywords(card)):
        name = normalize(value)
        if not name:
            continue
        if name == query:
            if n < 2:
                return 2000 if n == 0 else 1900
            return 1800 if "历史检索名" in card["content"] and value in card.get("aliases", []) else 1500
        if mentioned(name, query):
            priority = 2 if n < 2 or ("历史检索名" in card["content"] and value in card.get("aliases", [])) else 1
            best = max(best, min(256, len(name)) * 4 + priority)
        elif n != 1 and n < 2 + len(card.get("aliases", [])):
            best = max(best, topic_match(name, query, title=n == 0))
    if not best and len(query) >= 4 and not query.isascii() and query in card["content"]:
        return 3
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

    def __init__(self, count: int, members: frozenset[str] | None = None):
        self.count = count
        self.members = members

    def affected_units(self, changes: Sequence[SegmentChange]) -> set[str]:
        return {c.segment_id for c in changes}

    def gather(self, key: UserKey, unit: str, reader: MemoryReader) -> BuildInput:
        for seg in reader.segments_by_ids(key, [unit]):
            if (not seg.superseded and self.consumes(seg.kind, seg.subtype, seg.owner_app_id)
                    and seg.owner_app_id == APP):
                identity = seg.entries[0]["content"][1]["data"]
                part = InputSegment.of("c1", seg, reader.material(seg), seg.text)
                return BuildInput(key, unit, primary=(part,), extra=identity)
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

    def select_candidates(self, candidates: Sequence[Candidate], records: Mapping[str, MemoryRecord],
                          rerank_scores: Sequence[float] | None, limit: int, *, has_query: bool,
                          pool: int, params: BaseModel | None = None) -> tuple[list[MemoryRecord], dict[str, float]]:
        # An opening paragraph can mention several related cards. Use its overlap
        # to break ties, preserving the stronger title and alias matches.
        if has_query and rerank_scores is not None:
            valid = [c for c in candidates[:pool] if c.memory_id in records]
            rerank_scores = [c.score + min(1.0, max(0.0, score)) / 2
                             for c, score in zip(valid, rerank_scores)]
        return super().select_candidates(candidates, records, rerank_scores, limit,
                                         has_query=has_query, pool=pool, params=params)

    def recall(self, q: RecallQuery, scope: RecallScope, store: MemoryQuery) -> list[Candidate]:
        if not scope.label_ids:
            return []
        rows = store.by_time(q.key, TYPE, scope.label_ids, q.time_lo, q.time_hi, ["card"],
                             self.count, scope.exclude)
        term = normalize(q.query or "")
        short = re.fullmatch(r"(?:请问|请|帮我)?(?:查一下|查下|查查|查|什么是|解释一下)\s*([\u3400-\u9fff]{2})[?。]?", term)
        scored = []
        for m in rows:
            card = from_memory(m.data, m.content_template)
            if self.members is not None and card["id"] not in self.members:
                continue
            score = relevance(card, term) if term else 1
            if short and score < 16:
                score = max(score, min(15, relevance(card, short[1])))
            scored.append((score, m))
        # Two clues can outweigh a three-character title fragment but never a precise topic.
        if term and max((score for score, _ in scored), default=0) < 16:
            scored = [(15 if passage_match(m.content_template, term) else score, m) for score, m in scored]
        ranked = sorted((p for p in scored if p[0]), key=lambda p: (-p[0], p[1].data.get("id", str(p[1].data.get("position", "")))))
        if ranked and ranked[0][0] >= 16:
            # A precise topic should not drag in unrelated two-character aliases.
            ranked = [p for p in ranked if p[0] >= 12]
        return [Candidate(m.memory_id, n, score) for n, (score, m) in enumerate(ranked[:q.limit], 1)]
