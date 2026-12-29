"""Local catalog and evidence retrieval for the embedded SDK. See docs/kristal-timem.md."""
from __future__ import annotations

from contextlib import contextmanager
from datetime import datetime, timezone
from tempfile import TemporaryDirectory
from typing import Iterator

from kristal import Kristal
from kristal.api.objects import TypeDefinition
from kristal.domain.observation.kinds.common import (
    ItemThread, LlmUnderstander, MessageCountSegmentation, TimelineRenderer,
)
from kristal.domain.observation.kinds.conversation import MessageUnits
from kristal.domain.observation.profiles import ObservationProfile

from story_sources import APP, MEMORY_ROUTING, USER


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


def related_summaries(rows: list[dict], query: str) -> list[dict]:
    """Only project permitted titles and summaries. Reuse the published IDs for citations."""
    summaries = {f"summary-{i}": row for i, row in enumerate(rows)}
    items = [
        dict(schema_version="1.0", kind_version="1", kind="document", subtype="doc", visibility="app",
             external_id=key, occurred_at=datetime.fromtimestamp(row["at"], timezone.utc).isoformat(),
             payload=dict(content=[dict(type="text", text=row["title"] + "\n" + row["summary"])]))
        for key, row in summaries.items()
    ]
    with open_context() as k:
        results = k.add(user_id=USER, items=items)
        if len(results) != len(items) or any(r["status"] != "accepted" for r in results):
            raise ValueError("Incomplete summary batch")
        originals = {r["item_id"]: summaries[r["external_id"]] for r in results}
        ordered = {}
        for segment in evidence(k, query):
            for source in segment["sources"]:
                item_id = source["item_id"]
                ordered[item_id] = originals[item_id]
        return list(ordered.values())
