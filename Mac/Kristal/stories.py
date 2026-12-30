"""PersonOS local TiMem builder and reader. Private inputs never cross a network."""

from __future__ import annotations

import collections
import fcntl
import json
import os
import shutil
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from story_index import (PUBLISHED_SUMMARIES, SUMMARY_LIMIT, insight_sources, memory_axis, publish,
                         question_memories, read, related_page)
from story_media import evidence, refresh_publication, scan, visible
from story_sources import APP, MEMORY_ROUTING, USER, digest, inputs, owner_display_name, signature


MODEL_DIR = "model-0.2"
STORY_TYPES = ["timem", "timem_stories"]


def atomic(path, obj):
    tmp = path.with_suffix(".part")
    tmp.write_text(json.dumps(obj, ensure_ascii=False))
    tmp.replace(path)


def material(source):
    ext, stamp = source["external"], source["at"]
    args = dict(
        kind_version="1",
        schema_version="1.0",
        visibility="app",
        occurred_at=stamp,
        metadata=source["origin"],
        subtype=source["sub"],
    )
    if "details" in source:
        if not source["text"]:
            return
        kind = source["sub"]
        payload = dict(media_type=kind, ref={"url": Path(source["path"]).as_uri()})
        if kind == "image":
            payload["description"] = source["text"]
        else:
            ms = max(0, round((source["origin"]["frame"] or 0) * 1000))
            payload["script"] = dict(segments=[dict(time_ms=[ms, ms + 1], text=source["text"])])
        args["metadata"] = dict(source["origin"], revision=digest(source["text"]))
        yield dict(args, kind="media", external_id=ext, payload=payload)
    elif source["turns"]:
        messages = []
        for i, turn in enumerate(source["turns"]):
            message = dict(at=turn["at"], content=[{"type": "text", "text": turn["text"]}])
            if source["sub"] == "chat.im":
                message.update(id=turn["id"], role="user" if turn["sent_by_owner"] else "participant")
                if "sender" in turn:
                    message["sender"] = turn["sender"]
            else:
                message.update(id="m" + digest(str(turn["id"]) + "-" + str(i)), role=turn["role"])
            messages.append(message)
        yield dict(args, kind="conversation", external_id=ext, payload=dict(messages=messages))
    else:
        text = source["text"]
        for i in range(0, len(text), 32000):
            snippet = text[i : i + 32000]
            if snippet.strip():
                yield dict(
                    args,
                    kind="document",
                    external_id=f"{ext}-{i}",
                    payload=dict(content=[dict(type="text", text=snippet)]),
                )


def open_store(path):
    from kristal import Kristal
    from timem_kristal import register
    from vertical_context import install_im

    k = Kristal(
        config=MEMORY_ROUTING,
        app=APP,
        data_dir=path,
        storage="sqlite",
        pipeline="local",
        llm_provider="mock",
        log_level="ERROR",
        pipeline_debounce_seconds=3600,
    )
    install_im(k)
    model = register(k, private_projection=True)
    # Batch writes. Kristal.flush explicitly drains native follow-ups and rebuilds.
    model.followups = {model.linker.name: 3600}
    return k


def existing_items(k):
    page = 1
    existing = {}
    while True:
        result = k.items(USER, page=page, page_size=100, include_payload=False)
        for it in result["items"]:
            if it["external_id"] in existing or not it.get("metadata"):
                raise ValueError("Unexpected source in private projection")
            existing[it["external_id"]] = it
        if not result["has_more"]:
            return existing
        page += 1


def needs_reset(k, existing, wanted):
    # Kristal merges turns on update. Rebuild the disposable model when a
    # document or turn disappeared rather than carrying an obsolete source.
    for key, previous in existing.items():
        item = wanted.get(key)
        if not item or item["subtype"] != previous["subtype"]:
            return True
        if item["metadata"] == previous["metadata"]:
            continue
        if item["kind"] == "conversation":
            old = k.item(USER, previous["item_id"])["item"]
            ids = {m["id"] for m in item["payload"]["messages"]}
            if any(m["id"] not in ids for m in old["payload"]["messages"]):
                return True
    return False


def push(k, batch):
    from kristal.domain.errors import DomainError

    for attempt in range(4):
        try:
            results = k.add(user_id=USER, items=batch)
            break
        except DomainError as exc:
            if exc.http_status != 429 or attempt == 3:
                raise
            time.sleep(max(1, (exc.details or {}).get("retry_after", 60)))
    for item, out in zip(batch, results, strict=True):
        if out["status"] not in ("accepted", "updated", "duplicate"):
            raise RuntimeError("Source not accepted")
        yield out["item_id"], item["metadata"]


def resume_interrupted(k):
    """The SDK's durable flush marker can outlive its in-process queue after a quit.

    Only called under PersonOS's exclusive projection lock on a newly opened
    engine. Resume that user's same task through the dispatcher and its lock.
    """
    from kristal.application.memory.flush import _active_ptr_id
    from kristal.application.pipeline.tasks import TaskName
    from kristal.domain.ports import Task

    rt = k.runtime.pipeline
    types = STORY_TYPES
    marker = rt.ctx.deletions.get(_active_ptr_id(k.account_domain, USER, types))
    if not marker or not marker.get("flush_id"):
        return
    fid = marker["flush_id"]
    job = rt.ctx.deletions.get(fid)
    if not job or job.get("status") != "running":
        return
    if (job.get("_user"), job.get("_domain"), job.get("_app_id"), job.get("memory_types")) != (
        USER,
        k.account_domain,
        APP,
        types,
    ):
        raise ValueError("Unrecognized projection job")
    rt.dispatcher.run_inline(
        Task(
            TaskName.FLUSH,
            dict(account_domain=k.account_domain, user_id=USER, flush_id=fid, memory_types=types),
            "resume:" + fid,
        )
    )


def project(folder, rows, counts, stamp):
    wanted = {}
    for row in rows:
        for item in material(row):
            if item["external_id"] in wanted:
                raise ValueError("Ambiguous origin")
            wanted[item["external_id"]] = item
    model = folder / MODEL_DIR
    for attempt in range(2):
        with open_store(model) as k:
            existing = existing_items(k)
            if not needs_reset(k, existing, wanted):
                native = {}
                batch = []
                for key, item in wanted.items():
                    old = existing.get(key)
                    if old and old["metadata"] == item["metadata"]:
                        native[old["item_id"]] = item["metadata"]
                        continue
                    batch.append(item)
                    if len(batch) == 32:
                        native.update(push(k, batch))
                        batch = []
                        atomic(
                            folder / "progress.json",
                            dict(step="ingest", done=len(native), total=len(wanted)),
                        )
                if batch:
                    native.update(push(k, batch))
                if len(native) != len(wanted):
                    raise ValueError("Source count mismatch")
                atomic(folder / "progress.json", dict(step="link", done=len(native)))
                resume_interrupted(k)
                if native and not k.flush(timeout=7200, user_id=USER, memory_types=STORY_TYPES):
                    raise RuntimeError("Kristal flush failed")
                rt = k.runtime.pipeline
                d = k.account_domain
                counts["revision"] = rt.segments.latest_revision(d, USER)
                if rt.cursors.get(d, USER, "timem_stories.link") != counts["revision"] or any(
                    rt.dirty.of_user(d, USER, name) for name in STORY_TYPES
                ):
                    raise RuntimeError("TiMem has pending changes")
                counts["segments"] = sum(1 for _ in rt.segments.query_user(d, USER, light=True))
                atomic(folder / "progress.json", dict(step="index"))
                publish(folder / "index.sqlite3", stamp, rows, k, native, counts)
                return
        if attempt:
            raise ValueError("Model reset failed")
        # Only our generated engine inside this dedicated folder is disposable.
        if model.is_symlink() or model.parent != folder:
            raise ValueError("Unexpected model directory")
        shutil.rmtree(model)


_SEARCH_ACTIONS = {"list", "library", "phone_library", "facet", "threads", "phone_threads", "phone_originals"}


class StoryReader:
    """Read-only entry point used on the owning Mac's serialized search pipe."""

    def __init__(self, support, embedder):
        self.support = support
        self.embedder = embedder
        self._readers = {}

    def _reader(self, manual):
        from vertical_context import SummaryReader

        # One memory lookup may need both manual entries and published threads.
        # Keep the two projections separate so they do not withdraw one another.
        if manual not in self._readers:
            self._readers[manual] = SummaryReader(self.embedder)
        return self._readers[manual]

    def close(self):
        for reader in self._readers.values():
            reader.close()
        self._readers.clear()

    def call(self, request, archive, media):
        action = request["action"]
        if request.get("id") or not request.get("query", "").strip():
            raise ValueError("Expected a scoped search")
        if action == "manual":
            rows = request["manual"]
            if len(rows) > SUMMARY_LIMIT:
                raise ValueError("Too many manual summaries")
            matches = self._reader(True).related(request["query"], rows, excluding=set(request.get("excluded") or []))
            # The caller owns these current versions and verifies them again at delivery.
            return dict(status="ready", items=[dict(id=row["id"], title="", names="", at=row["at"],
                                                    amount=1) for row in matches])
        if action not in _SEARCH_ACTIONS and action != "question":
            raise ValueError("Expected a published search")
        result = dispatch(self.support, archive, media, None, request, related=self._reader(False).related)
        if result.get("status") != "ready":
            self._readers.pop(False).close()
        return result


def dispatch(support, archive, media, helper, request, *, related=None):
    root = support / "TiMem"
    root.mkdir(mode=0o700, exist_ok=True)
    folder = root / "engine"
    folder.mkdir(mode=0o700, exist_ok=True)
    if root.is_symlink() or folder.is_symlink() or (folder / MODEL_DIR).is_symlink():
        raise ValueError("Unexpected location for derived data")
    index = folder / "index.sqlite3"
    progress = folder / "progress.json"

    from story_atlas import revision, read as read_atlas, publish as publish_atlas
    production = root / "production"
    edition = revision(production)
    if edition:
        index = folder / "atlas.sqlite3"

    def stamp():
        version = revision(production)
        current = signature(support, archive, media, projection=None if version else MODEL_DIR)
        return digest(current + version) if version else current

    current = stamp()

    def prune_reflections():
        from story_reflection import prune
        return prune(support, index, current, lambda: current == stamp())

    if request["action"] in ("person_list", "person_detail", "person_saved"):
        from person_sources import snapshot
        from attribution_review import _revision
        from memory_attribution import load
        state = snapshot(support)
        version = _revision(load(support) or {"version": 1}, state)
        action = {"person_list": "list", "person_detail": "detail", "person_saved": "saved_story"}[request["action"]]
        if request.get("excluded"):
            return dict(status="invalid")
        result = read_atlas(index, current, dict(request, mode=4, action=action), local=state)
        if current != stamp() or version != _revision(load(support) or {"version": 1}, snapshot(support)):
            return dict(status="changed")
        return dict(result, personRevision=version) if result is not None else dict(status="waiting")
    if request["action"] == "person_state":
        from person_sources import snapshot
        from attribution_review import _revision
        from memory_attribution import load
        return dict(status="ready", stamp=current,
                    personRevision=_revision(load(support) or {"version": 1}, snapshot(support)))
    if request["action"] == "person_original":
        from person_sources import original
        result = original(support, request.get("id") or "", current)
        return result if current == stamp() else dict(status="changed")
    if request["action"] == "attribution":
        from attribution_review import review
        result = review(support, index, current, request, lambda: stamp() == current)
        return result if stamp() == current else dict(status="changed")
    if request["action"] == "profile":
        label = owner_display_name(support, archive)
        if current != stamp():
            return dict(status="changed")
        return dict(status="ready", displayName=label)
    if (edition and request["action"] == "saved_story"
            and (request.get("id") or "").startswith("person:")):
        result = read_atlas(index, current, dict(request, mode=4))
        if current != stamp():
            return dict(status="changed")
        return result if result is not None else dict(status="waiting")
    if request["action"] in ("question", "saved_story"):
        result = question_memories(index, current, request, formal=bool(edition), related=related)
        if current != stamp():
            return dict(status="changed")
        return result if result is not None else dict(status="waiting")
    if request["action"] == "axis":
        result = memory_axis(index, current, formal=bool(edition),
                             start=request.get("start"), end=request.get("end"))
        return result if stamp() == current else dict(status="changed")
    if request["action"] == "reflect":
        from story_reflection import reflect
        if request.get("id") and request["id"] != current:
            return dict(status="changed", stamp=current)
        return reflect(support, index, current, lambda: current == stamp())
    if request["action"] == "evolution":
        from story_evolution import read as read_evolution
        result = read_evolution(index, current, request)
        return result if stamp() == current else dict(status="changed")
    if request["action"] == "insights":
        result = insight_sources(index, current, request.get("excluded"),
                                 start=request.get("start"), end=request.get("end"))
        if edition and (support / "Insights" / "DecisionReviews.json").is_file():
            result["stats"] = {"hasSavedReviews": 1}
        return result if stamp() == current else dict(status="changed")
    if request["action"] in ("reviews", "related"):
        from decision_reviews import review
        if not edition:
            return dict(status="unavailable")
        result = review(support, index, current, request)
        return result if stamp() == current else dict(status="changed")
    if not edition and request.get("action") == "facet":
        return dict(status="unavailable")
    if not edition and request["action"] == "phone_threads":
        # The legacy desktop reader orders mixed and all threads as modes 0 and 1.
        request = dict(request, mode=0 if request["mode"] == 7 else 1)

    def read_page(page):
        return (read_atlas if edition else read)(index, current, page)

    def read_summaries(page):
        return read_atlas(index, current, page, limit=PUBLISHED_SUMMARIES)

    if request["action"] in _SEARCH_ACTIONS:
        bulk = read_summaries if edition and request.get("mode") != 2 else None
        found = related_page(read_page, request, related, read_summaries=bulk)
    else:
        found = read_page(request)
    if request["action"] in _SEARCH_ACTIONS | {"detail"} and current != stamp():
        return dict(status="changed")
    if found is not None:
        # A previous sync may have stopped after publishing the index, before cleanup.
        if request["action"] == "sync":
            refresh_publication(root, visible(support, media, videos_only=True))
            if not prune_reflections():
                return dict(status="changed")
        return found
    if request["action"] != "sync":
        status = json.loads(progress.read_bytes()) if progress.exists() else {}
        return dict(status="waiting", step=status.get("step", "start"))
    with (root / "sync.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return dict(status="waiting")
        try:
            counts = collections.Counter()
            photos = list(visible(support, media))
            atomic(progress, dict(step="vision", total=len(photos)))
            scan(root, photos, helper)
            atomic(progress, dict(step="sources"))
            rows = list(inputs(support, archive, counts, attribution=True))
            rows.extend(evidence(root, photos, counts))
            from owner_terms import annotate
            annotate(rows, helper)
            if current != stamp():
                return dict(status="changed")
            if edition:
                counts = publish_atlas(index,production,current,rows)
            else:
                project(folder, rows, counts, current)
            if current != stamp():
                return dict(status="changed")
            if not prune_reflections():
                return dict(status="changed")
            atomic(progress, dict(step="ready", **counts))
            return dict(status="ready", stats=counts, stamp=current)
        except Exception:
            atomic(progress, dict(step="failed"))
            raise


if __name__ == "__main__":
    os.umask(0o077)
    try:
        response = dispatch(*map(Path, sys.argv[1:]), json.load(sys.stdin))
    except Exception as error:
        # Do not log private paths, input text or model output.
        response = dict(status="failed", step=type(error).__name__)
    print(json.dumps(response, ensure_ascii=False))
