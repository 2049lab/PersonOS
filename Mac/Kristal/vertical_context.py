"""Local catalog and evidence retrieval for the embedded SDK. See docs/kristal-timem.md."""
from __future__ import annotations

import json
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from tempfile import TemporaryDirectory
from typing import Iterator

from kristal import Kristal
from kristal.api.objects import TypeDefinition
from kristal.domain.observation.kinds.common import (
    ItemThread, LlmUnderstander, MessageCountSegmentation, TimelineRenderer,
)
from kristal.domain.observation.kinds.conversation import MessageUnits
from kristal.domain.observation.profiles import ObservationProfile

from story_sources import APP, MEMORY_ROUTING, USER, digest


def ensure_im(k: Kristal) -> None:
    """The embedded catalog needs a definition even for capture with the pipeline off."""
    if not k.types(kind="conversation", subtype="chat.im")["types"]:
        k.services.admin.put_type("conversation", "chat.im", TypeDefinition(version="1"))


def im_profile(generator) -> ObservationProfile:
    return ObservationProfile(
        name="im", selector="conversation/chat.im", threads=ItemThread(), units=MessageUnits(),
        segmentation=MessageCountSegmentation(silence=1), renderer=TimelineRenderer(merge_speaker=False),
        understander=LlmUnderstander(generator, "observation.understand.im", scene="人与人即时消息"),
    )


def install_im(k: Kristal) -> None:
    ensure_im(k)
    pipeline = k.runtime.pipeline
    pipeline.profiles.register(im_profile(pipeline.generator))


@contextmanager
def open_context() -> Iterator[Kristal]:
    """One authorized batch. Never attach the background pipeline to an originals store."""
    with TemporaryDirectory() as tmp, Kristal(
        config=MEMORY_ROUTING, app=APP, storage="sqlite", data_dir=tmp, pipeline="local",
        llm_provider="mock", log_level="ERROR", pipeline_silence_seconds=1, pipeline_debounce_seconds=1,
    ) as k:
        install_im(k)
        yield k


def evidence(k: Kristal, query: str) -> list[dict]:
    """Keep source-linked entries in hit order. TiMem's chat previews flatten participant roles."""
    if not k.flush(timeout=30, user_id=USER, memory_types=["timem"]):
        raise TimeoutError("Local TiMem projection did not complete")
    package = k.context(USER, query, memory_types=["timem"], include_segments=True, purpose="本机线索检索")
    if not package["complete"] or not all(section["complete"] for section in package["sections"]):
        raise ValueError("Incomplete TiMem context")
    segments = {s["segment_id"]: s for s in package["segments"]}
    ranked = {}
    for section in package["sections"]:
        for memory in section["memories"]:
            for hit in memory["data"]["hits"]:
                for sid in hit["segments"]:
                    if sid in segments:
                        ranked[sid] = segments[sid]
    return list(ranked.values())


class _Superseded(Exception):
    """A newer published projection replaced a background writer's input."""


class SummaryReader:
    """One serial reader for the current list projection. No archive or production database."""

    def __init__(self, embedder=None):
        from kristal.starter.passages import PassageMemory

        self._directory = None
        self._memory = PassageMemory()
        self._embedder = embedder
        self._writer = None
        self._job = None
        self._snapshot = None

    def close(self):
        self._snapshot = None
        if self._writer:
            self._writer.shutdown(wait=True, cancel_futures=True)
        try:
            self._memory.close()
        finally:
            if self._directory:
                self._directory.cleanup()

    def _refresh(self, revisions, texts, *, vectors):
        """Use the host encoder, but never put a summary into its originals collection."""
        memory = self._memory

        def reconcile():
            if revisions is not self._snapshot or (vectors and not self._embedder.installed):
                raise _Superseded

        if not vectors or not revisions:
            if memory.connected:
                memory.prune(revisions, reconcile=reconcile)
            return
        if not memory.connected:
            self._directory = TemporaryDirectory(prefix="story-passages-")
            memory.connect(Path(self._directory.name), self._embedder, model_id=self._embedder.model_id)
            self._writer = ThreadPoolExecutor(1, thread_name_prefix="summary-index")
        if self._job:
            if not self._job.done():
                return
            job, self._job = self._job, None
            try:
                job.result()
            except _Superseded:
                pass

        def load(keys):
            return [dict(item=k, version=1, chunks=[texts[k][:480]]) for k in keys]

        if not memory.needs_sync(revisions):
            return
        small = len(memory.changes(revisions)) <= 8
        self._job = self._writer.submit(memory.sync_vectors, revisions, load,
                                        reconcile=reconcile, batch_size=16, best_effort=True)
        if small:
            try:
                self._job.result(timeout=0.8)
            except (_Superseded, TimeoutError):
                # Text remains available while the local encoder starts.
                pass

    def related(self, query, rows, *, excluding=(), limit=20):
        """Give Kristal the current authorized projection and resolve only hits from its ledger."""
        from kristal.starter.passages import PassageSource

        sources, texts, revisions = {}, {}, {}
        for row in rows:
            key = digest(str(row["id"]))
            if key in sources:
                raise ValueError("Duplicate published summary")
            text = ((row.get("title") or "") + "\n" + (row.get("summary") or "")).strip()
            if not text:
                continue
            sources[key] = row
            texts[key] = text
            revisions[key] = digest(json.dumps([row["at"], text], ensure_ascii=False))
        if self._snapshot != revisions:
            self._snapshot = None
            self._memory.prepare(revisions, dict.fromkeys(revisions, 1), lambda k: PassageSource(
                at=datetime.fromtimestamp(sources[k]["at"], timezone.utc), parts=(texts[k],), order=k))
            self._snapshot = revisions
        vectors = bool(self._embedder and self._embedder.installed)
        self._refresh(self._snapshot, texts, vectors=vectors)
        visible = {k: r for k, r in revisions.items() if sources[k]["id"] not in excluding}
        hits = self._memory.context(query, allowed=visible, limit=min(limit, 20), vectors=vectors)
        return [sources[h.item] for h in hits if h.item in visible and h.segment and h.version == 1
                and (h.part == 0 or h.vector and h.vector["chunk"] == 0)]
