"""Native memory model for one local Kristal instance."""

from __future__ import annotations

import json
from dataclasses import replace
from datetime import datetime

from kristal import Kristal
from kristal.domain.memory.base import MemoryModel
from kristal.domain.memory.model import Candidate
from pydantic import BaseModel, ConfigDict
from timem.retrieval import tokens

from . import production

__all__ = ["TiMemModel", "register"]


class Params(BaseModel):
    model_config = ConfigDict(extra="forbid")


def _window(record, lo, hi):
    if record.data.get("interpretation") and (
        (lo and record.start_at < lo) or (hi and record.end_at >= hi)
    ):
        return []
    hits = record.data.get("hits", [])
    if not lo and not hi:
        return hits
    selected = [
        h
        for h in hits
        if (not lo or datetime.fromisoformat(h["data"]["end"]) >= lo)
        and (not hi or datetime.fromisoformat(h["data"]["at"]) < hi)
    ]
    # A partial story could imply a link via evidence outside the requested window.
    # Use its independently produced source records in that case.
    if record.level == "story" and len(selected) != len(hits):
        return []
    return selected


class TiMemModel(MemoryModel):
    memory_type = "timem_stories"
    lens_enabled = False
    levels = ("story", "segment")
    params_model = Params
    sources = ("*/*",)

    def __init__(self, pipeline):
        self.policy = pipeline.ctx.routing
        self.linker = production.LinkStories(pipeline, self)
        self.followups = {self.linker.name: 0}

    def close(self):
        self.linker.clear()

    def on_user_deleted(self, key, label_ids):
        self.linker.clear(key)

    def affected_units(self, changes):
        return {"segment:" + c.segment_id for c in changes}

    def gather(self, key, unit, reader):
        return production.gather(self, key, unit, reader)

    def generate(self, inp, gen, trace="-"):
        return production.generate(inp)

    def _visible(self, q, scope, store):
        if not scope.label_ids:
            return
        exclude = list(scope.exclude)
        while True:
            page = store.by_time(
                q.key,
                self.memory_type,
                scope.label_ids,
                q.time_lo,
                q.time_hi,
                self.levels,
                production.PAGE,
                exclude,
            )
            yield from page
            if len(page) < production.PAGE:
                break
            exclude.extend(m.memory_id for m in page)

    def recall(self, q, scope, store):
        # Candidates are already built and permission scoped. Never infer new
        # relationships across readable, held and denied records during search.
        query = (q.query or "").strip().casefold()
        terms = set(tokens(query))
        ranked = []
        for record in self._visible(q, scope, store):
            hits = _window(record, q.time_lo, q.time_hi)
            if not hits:
                continue
            text = "\n".join(h["text"] for h in hits if h["data"]["status"] != "pending")
            coverage = (
                len(terms.intersection(tokens(text))) / max(1, len(terms)) if terms else 0
            )
            score = coverage + float(bool(query) and query in text.casefold())
            if query and not score:
                continue
            ranked.append((score, record, hits))
        ranked.sort(key=lambda r: (r[0], r[1].level == "story", r[1].end_at), reverse=True)
        covered = set()
        result = []
        for score, record, hits in ranked:
            ids = [h["id"] for h in hits if h["id"] not in covered]
            if not ids:
                continue
            if record.level == "story":
                covered.update(ids)
            hint = json.dumps(ids) if len(ids) < len(record.data["hits"]) else ""
            result.append(Candidate(record.memory_id, len(result) + 1, score, hint))
            if len(result) == q.limit:
                break
        return result

    def materialize(self, record, hint):
        if not hint or record.level != "segment":
            return record
        keep = set(json.loads(hint))
        hits = [h for h in record.data["hits"] if h["id"] in keep]
        return replace(
            record,
            data={"kind": "segment", "hits": hits},
            content_template=production.content(hits),
        )

    def order(self, records):
        return sorted(records, key=lambda r: r.start_at)

    def present(self, record, render):
        data = dict(record.data)
        data["hits"] = [dict(h, text=render(h["text"])) for h in data.get("hits", [])]
        if "overview" in data:
            data["overview"] = render(data["overview"])
        return data


def register(k: Kristal, *, private_projection: bool = False) -> TiMemModel:
    """Register before ingestion or flushing, once per local SDK instance."""
    rt = k.runtime
    pipeline = rt.pipeline
    if (
        rt.plan.storage not in ("memory", "sqlite")
        or pipeline is None
        or rt.plan.pipeline != "local"
        or rt.plan.deployment == "cluster"
    ):
        raise ValueError("TiMem requires a single-host Kristal instance with pipeline='local'")
    existing = pipeline.models.get(TiMemModel.memory_type)
    if isinstance(existing, TiMemModel):
        if existing.linker.private_owner != (k.app_id if private_projection else None):
            raise ValueError("Conflicting TiMem projection settings")
        return existing
    if existing is not None or production.LINK in pipeline.dispatcher.handlers:
        raise ValueError("Another model or handler already uses the TiMem name")
    engine = pipeline.models.get("timem")
    if engine is None or engine.uses_lens:
        raise ValueError("Story production requires unfiltered TiMem segments")
    model = TiMemModel(pipeline)
    model.sources = engine.sources
    model.linker.private_owner = k.app_id if private_projection else None
    model.debounce_seconds = k.settings.pipeline_debounce_seconds
    pipeline.dispatcher.register(model.linker)
    pipeline.models.register(model)
    return model
