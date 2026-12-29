"""Inference in Kristal's MemoryModel. Native segments own all evidence."""

from __future__ import annotations

from dataclasses import replace

from kristal.domain.memory.model import BuildInput, InputSegment, MemoryDraft
from timem.production import Observation, produce, validate

from . import TiMemModel


class SemanticModel(TiMemModel):
    """Generate one independent model-backed memory for each approved segment."""

    memory_type = "timem"
    levels = ("day", "session", "segment", "matter", "thread", "goal", "person")

    def __init__(self, model):
        self.model = model
        self.policy = None
        self.followups = {}

    def close(self):
        pass

    def on_user_deleted(self, key, label_ids):
        pass

    def prepare(self, key, segment, kind, body):
        if (segment.account_domain, segment.user_id) != (key.account_domain, key.user_id):
            raise PermissionError("Wrong scope")
        if segment.superseded or not segment.label.groups:
            raise PermissionError("Inactive segment")
        primary = InputSegment.of("c0", segment, kind, body)
        return BuildInput(key, "segment:" + segment.segment_id, primary=(primary,))

    def gather(self, key, unit, reader):
        prefix, _, sid = unit.partition(":")
        if prefix != "segment":
            return BuildInput(key, unit)
        segments = reader.segments_by_ids(key, [sid])
        if not segments or segments[0].superseded:
            return BuildInput(key, unit)
        s = segments[0]
        return self.prepare(key, s, str(s.kind) + "/" + s.subtype, s.text)

    @staticmethod
    def observation(inp):
        (seg,) = inp.primary
        return Observation(seg.segment_id, seg.start_at.isoformat(), seg.text, seg.material)

    def generate_many(self, batch, *, numbered=False):
        if not batch:
            return {}
        if any(x.key != batch[0].key or x.label != batch[0].label for x in batch):
            raise PermissionError("Incompatible sources")
        results = produce(
            self.model, [self.observation(inp) for inp in batch], numbered=numbered
        )
        drafts = {}
        for inp in batch:
            source = inp.primary[0].segment_id
            if source in results:
                enriched = replace(inp, extra={"result": results[source]})
                drafts[source] = self.generate(enriched, None)[0]
        return drafts

    def generate(self, inp, gen, trace="-"):
        if not inp.primary:
            return []
        (seg,) = inp.primary
        result = inp.extra.get("result")
        if result is None:
            result = produce(self.model, [self.observation(inp)]).get(seg.segment_id)
        if result is None:
            raise ValueError("No grounded memory")
        if (
            result.get("model") != self.model.version
            or result.get("quote") != seg.text[slice(*result["span"])]
        ):
            raise ValueError("Stale interpretation")
        validate(self.observation(inp), result, self.model)
        spans = []
        for excerpt in result.get("evidence", []):
            if seg.text[slice(*excerpt["span"])] != excerpt["quote"]:
                raise ValueError("Invalid evidence")
            spans.append(excerpt["span"])
        hit = {
            "id": seg.segment_id,
            "segments": [seg.segment_id],
            "text": result["title"] + "\n" + result["summary"] + "\n" + result["memory"],
            "data": {
                "at": seg.start_at.isoformat(),
                "end": seg.end_at.isoformat(),
                "stream": seg.material,
                "locators": spans or [result["span"]],
                "phase": result["kind"],
                "status": "ready",
            },
        }
        return [
            MemoryDraft(
                content_template=result["title"]
                + "\n"
                + result["summary"]
                + "\n"
                + result["memory"],
                data={"kind": "segment", "interpretation": result, "hits": [hit]},
                level="segment",
                start_at=seg.start_at,
                end_at=seg.end_at,
                sources=((seg.segment_id, 1.0),),
            )
        ]

    def compose(self, groups):
        from timem.production import synthesize

        return synthesize(self.model, groups)

    def overview(self, inp, level, result):
        if not inp.primary or level not in set(self.levels) - {"segment"}:
            raise ValueError("Empty or unknown view")
        sources = tuple((s.segment_id, 1.0) for s in inp.primary)
        if (
            len({s for s, _ in sources}) != len(sources)
            or not result.get("evidence")
            or not set(result["evidence"]).issubset(s for s, _ in sources)
        ):
            raise ValueError("Invalid overview evidence")
        start = min(s.start_at for s in inp.primary)
        end = max(s.end_at for s in inp.primary)
        text = result["title"] + "\n" + result["summary"] + "\n" + result["memory"]
        if result.get("open"):
            text += "\n" + result["open"]
        hit = {
            "id": inp.unit,
            "segments": [s for s, _ in sources],
            "text": text,
            "data": {
                "at": start.isoformat(),
                "end": end.isoformat(),
                "status": "ready",
                "stream": level,
            },
        }
        return MemoryDraft(
            content_template=text,
            data={
                "kind": level,
                "interpretation": result,
                "hits": [hit],
                "overview": result["summary"],
            },
            level=level,
            start_at=start,
            end_at=end,
            sources=sources,
        )

    def review_dialogues(self, batch, *, by_role=False):
        from timem.production import review

        if not batch:
            return {}
        scope = batch[0][0]
        if any(inp.key != scope.key or inp.label != scope.label for inp, _, _ in batch):
            raise PermissionError("Mixed review scope")
        return review(
            self.model,
            [(self.observation(inp), draft, parts) for inp, draft, parts in batch],
            by_role=by_role,
        )

    def attribute(self, rows):
        from timem.production import attribute

        return attribute(self.model, rows)

    def episodes(self, rows, context):
        from timem.consolidation import extract

        return extract(self.model, rows, context)

    def screen(self, rows):
        from timem.consolidation import screen

        return screen(self.model, rows)

    def organize(self, kind, rows):
        from timem.consolidation import organize

        return organize(self.model, kind, rows)

    def associate(self, items):
        from timem.consolidation import associate

        return associate(self.model, items)

    def intentions(self, items):
        from timem.consolidation import intentions

        return intentions(self.model, items)

    def reconcile(self, mode, groups):
        from timem.consolidation import reconcile

        return reconcile(self.model, mode, groups)
