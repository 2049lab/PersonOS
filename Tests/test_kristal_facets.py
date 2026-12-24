"""Offline compatibility check for Kristal 0.1.14rc1, independent of the Mac library.

Three test facets share one declared topic and three fixture days. Explicit markers
replace semantic extraction. They never classify untagged messages or merge topics.
"""
from __future__ import annotations

import tempfile
import unittest
from contextlib import closing, contextmanager
from datetime import datetime, timedelta, timezone
from pathlib import Path

from kristal.api.capture.items import ItemsBatchRequest
from kristal.api.common import Caller
from kristal.api.memory.context import ContextQueryRequest
from kristal.api.objects import AppIn
from kristal.application.container import build_services
from kristal.domain.memory.base import MemoryModel
from kristal.domain.memory.model import BuildInput, Candidate, InputSegment, MemoryDraft
from kristal.infrastructure.clients.sqlite import SQLite
from kristal.infrastructure.llm.mock import MockGenerator
from kristal.infrastructure.storage.catalog import bootstrap_catalog
from kristal.infrastructure.storage.schema import ensure_schema
from kristal.infrastructure.tasks.local import LocalTaskQueue, ManualClock
from pydantic import BaseModel

START = datetime(2026, 1, 1, 8, tzinfo=timezone.utc)
CALLER = Caller("example", "demo", "reader", None, "aksk")
TOPIC = "availability"
FACETS = ("knowledge", "cognition", "decision")


class Params(BaseModel):
    pass


class ExplicitStatements(MemoryModel):
    """A deliberately small test of shared evidence and independent memory versions."""

    params_model = Params
    sources = ("conversation/agent.session",)

    def __init__(self, name: str):
        self.memory_type = name

    def affected_units(self, changes):
        return {TOPIC} if changes else set()

    def gather(self, key, unit, reader):
        # The dates are fixed fixtures, not a production strategy for finding related topics.
        inputs = []
        prefix = f"[{unit}/{self.memory_type}] "
        for day in range(3):
            for s in reader.segments_on_day(key, (START + timedelta(days=day)).date()):
                if s.superseded or not self.consumes(s.kind, s.subtype, s.owner_app_id):
                    continue
                lines = [b["text"][len(prefix):] for e in s.entries if e.get("role") == "user"
                         for b in e.get("content", []) if b.get("type") == "text"
                         and b["text"].startswith(prefix)]
                if lines:
                    inputs.append(InputSegment.of(f"c{len(inputs)}", s, reader.material(s), " ".join(lines)))
        return BuildInput(key, unit, tuple(inputs))

    def generate(self, inp, gen, trace="-"):
        if not inp.primary:
            return []
        parts = [s.text for s in inp.primary]
        data = {"topic": inp.unit, "statements": parts}
        if self.memory_type == "knowledge":
            text = " ".join(dict.fromkeys(parts))
        else:
            text = parts[-1]
            data["previous"] = parts[:-1]
        # Kristal compares sources positionally, including references with equal weights.
        sources = tuple(sorted((s.segment_id, 1.0) for s in inp.primary))
        return [MemoryDraft(text, data, inp.primary[0].start_at, inp.primary[-1].end_at,
                            sources, level="topic")]

    def order(self, records):
        return records

    def present(self, record, render):
        return record.data

    def recall(self, q, scope, store):
        if not scope.label_ids:
            return []
        rows = store.by_time(q.key, self.memory_type, scope.label_ids, q.time_lo, q.time_hi,
                             ["topic"], q.limit, scope.exclude)
        return [Candidate(r.memory_id, i) for i, r in enumerate(rows, 1)]


@contextmanager
def example(path: Path):
    clock = ManualClock(START + timedelta(hours=1))
    with closing(SQLite(path=path)) as db, closing(LocalTaskQueue(clock)) as queue:
        ensure_schema(db)
        services = build_services(
            None, "http://localhost", pipeline=True, clock=clock, queue=queue, db=db,
            generator=MockGenerator(), recognition=False, interpretation=False, debounce_seconds=1,
            memory_types={"life_timeline": {"enabled": False}, "social_graph": {"enabled": False}},
            extra_models=[ExplicitStatements(name) for name in FACETS],
        )
        bootstrap_catalog(services.ctx)
        if not services.ctx.app(CALLER.app_id):
            services.admin.register_app(AppIn(
                app_id=CALLER.app_id, name="Example", owner="library",
                account_domain=CALLER.account_domain, trust="first_party", read_scopes=["*/*"],
            ))

        def write(day: int, entries: list[tuple[str, str]]) -> dict:
            at = START + timedelta(days=day)
            clock.set(max(clock.now(), at + timedelta(hours=1)))
            messages = [
                dict(id=f"m{i}", role=role, at=(at + timedelta(seconds=i)).isoformat(),
                     content=[dict(type="text", text=text)])
                for i, (role, text) in enumerate(entries)
            ]
            item = dict(schema_version="1.0", kind="conversation", kind_version="1",
                        subtype="agent.session", external_id=f"session-{day}", thread_id=f"thread-{day}",
                        occurred_at=at.isoformat(), payload={"messages": messages}, visibility="app")
            result = services.items.write_batch(CALLER, ItemsBatchRequest(items=[item]))["results"][0]
            clock.advance(240)
            queue.run_until_idle()
            return result

        def read() -> dict:
            request = ContextQueryRequest(memory_types=list(FACETS), include_segments=True)
            output = services.context.query(CALLER, request)
            assert output["complete"]
            return {s["memory_type"]: s["memories"] for s in output["sections"]}

        yield write, read


class LocalFacets(unittest.TestCase):
    def test_three_contributions_to_one_topic(self):
        """Prove native fan-in, including correction, separately from the imported-card facet."""
        with tempfile.TemporaryDirectory() as folder:
            with example(Path(folder) / "test.sqlite") as (write, read):
                key = "[availability/knowledge] "
                item_ids = set()
                initial = None
                for day, note in enumerate(("Theory A.", "Theory B.", "Project C.")):
                    item_ids.add(write(day, [("user", key + note)])["item_id"])
                    card, = read()["knowledge"]
                    initial = initial or card["memory_id"]
                    self.assertEqual(card["memory_id"], initial)
                    self.assertEqual((card["version"], card["sources_total"]), (day + 1, day + 1))
                    self.assertEqual({i["item_id"] for s in card["sources"] for i in s["items"]}, item_ids)
                self.assertEqual(write(1, [("user", "No longer supports the topic.")])["status"], "updated")
                revised, = read()["knowledge"]
                self.assertEqual((revised["memory_id"], revised["version"], revised["sources_total"]),
                                 (initial, 4, 2))
                self.assertEqual(revised["content"], "Theory A. Project C.")

    def test_cross_session_revision_and_restart(self):
        one = [("user", "[availability/knowledge] Publication can follow creation."),
               ("user", "[availability/cognition] I assumed creation was enough."),
               ("assistant", "[availability/decision] Include all files by creation date.")]
        two = [("user", "[availability/knowledge] Access can follow publication."),
               ("user", "[availability/cognition] I now distinguish publication from access."),
               ("user", "[availability/decision] Check import time.")]
        three = [("user", "[availability/decision] Check both import time and permission.")]
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "test.sqlite"
            with example(path) as (write, read):
                a = write(0, one)
                self.assertEqual(a["status"], "accepted")
                first = read()
                self.assertEqual(first["decision"], [])
                initial, = first["knowledge"]
                self.assertEqual((initial["version"], initial["sources_total"]), (1, 1))
                b = write(1, two)
                self.assertEqual(b["status"], "accepted")
                second = read()
                block, = second["knowledge"]
                self.assertEqual(block["memory_id"], initial["memory_id"])
                self.assertEqual((block["version"], block["sources_total"]), (2, 2))
                self.assertEqual(block["content"], "Publication can follow creation. Access can follow publication.")
                self.assertEqual({i["item_id"] for s in block["sources"] for i in s["items"]},
                                 {a["item_id"], b["item_id"]})
                self.assertEqual(second["decision"][0]["content"], "Check import time.")
                belief, = second["cognition"]
                self.assertEqual(belief["data"]["previous"], ["I assumed creation was enough."])
                self.assertEqual(belief["content"], "I now distinguish publication from access.")
                self.assertEqual(write(1, two)["status"], "duplicate")
                self.assertEqual(read()["knowledge"][0]["version"], 2)
                self.assertEqual(write(2, three)["status"], "accepted")
                latest = read()
                decision, = latest["decision"]
                self.assertEqual(decision["data"]["previous"], ["Check import time."])
                self.assertEqual(decision["content"], "Check both import time and permission.")
                self.assertEqual(latest["knowledge"][0]["version"], 2)
                self.assertEqual(latest["cognition"][0]["version"], belief["version"])
            with example(path) as (_, read):
                self.assertEqual(read(), latest)

    def test_source_correction_rebuilds_only_supported_statements(self):
        with tempfile.TemporaryDirectory() as folder:
            with example(Path(folder) / "test.sqlite") as (write, read):
                self.assertEqual(write(0, [("user", "[availability/knowledge] Keep this.")])["status"],
                                 "accepted")
                self.assertEqual(write(1, [("user", "[availability/knowledge] Retracted."),
                                           ("user", "[availability/decision] Adopt it.")])["status"], "accepted")
                before, = read()["knowledge"]
                self.assertEqual(before["sources_total"], 2)
                # The conversation protocol merges by message id. Correct both original messages.
                change = write(1, [("user", "Correction to the source."),
                                   ("assistant", "[availability/decision] This was only a suggestion.")])
                self.assertEqual(change["status"], "updated")
                latest = read()
                after, = latest["knowledge"]
                self.assertEqual(after["memory_id"], before["memory_id"])
                self.assertEqual(after["content"], "Keep this.")
                self.assertEqual(after["sources_total"], 1)
                self.assertEqual(latest["decision"], [])


if __name__ == "__main__":
    from loguru import logger
    logger.disable("kristal")
    unittest.main()
