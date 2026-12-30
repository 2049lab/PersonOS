"""Local Kristal registration and lifecycle for the TiMem passage adapter."""

from __future__ import annotations

import logging
import threading
import time
from concurrent.futures import Executor
from contextlib import ExitStack
from itertools import islice
from pathlib import Path
from tempfile import TemporaryDirectory
from typing import TYPE_CHECKING, Any, Callable, Mapping

from kristal import Kristal
from kristal.api.capture.items import DataDeleteRequest, Filter
from kristal.api.common import Caller
from timem.passages import Source as PassageSource

from .passage_sources import Documents, Views
from .passage_vectors import EmbeddingUnavailable
from .timem_passages import PassageHit, TiMemPassages

if TYPE_CHECKING:
    from timem.evidence import EvidencePolicy
    from timem.retrieval import RetrievalPipeline


_APP, _OWNER, _INVENTORY = "prepared", "local", "passage-inventory"
_BLOCK = 64  # [initial] handles per independent document block
_PAGE = 16_384  # [initial] stay below the 2 MiB item limit including block metadata
_SETTLE = 0.25  # [initial] let already-running local tasks finish before forcing a flush


def _runtime(path: Path, model: TiMemPassages) -> Kristal:
    k = Kristal(
        app=_APP, storage="memory", data_dir=path, pipeline="local", llm_provider="mock",
        log_level="ERROR", log_dir=path / "logs", langfuse_public_key="", langfuse_secret_key="",
        mock_data_dir=None, seed_mock_data=False, milvus_uri="", redis_url="", s3_bucket="", mysql_host="",
        memory_types={"life_timeline": {"sources": ["conversation/*"]}, "social_graph": {"enabled": False}},
        pipeline_silence_seconds=0, pipeline_debounce_seconds=0, local_workers_main=1, local_workers_heavy=1,
    )
    with ExitStack() as startup:
        startup.callback(k.close)
        ctx = k.services.ctx
        ctx.retrieval.reranker = None
        k.runtime.pipeline.models.register(model)
        k.runtime.pipeline.models.bind_policy(ctx.routing)
        startup.pop_all()
    return k


class PassageMemory:
    """One private, disposable Kristal ledger and an optional durable TiMem vector collection."""

    def __init__(self, *, minimum: float = 0.56, margin: float = 0.05):
        self._reader = threading.RLock()
        self._model = TiMemPassages(minimum, margin)
        self._active = True
        self._published = False
        self._pages: dict[str, dict[str, str]] = {}
        with ExitStack() as startup:
            root = Path(startup.enter_context(TemporaryDirectory(prefix="kristal-passages-")))
            startup.callback(self._model.close)
            self._k = startup.enter_context(_runtime(root, self._model))
            self._resources = startup.pop_all()

    def __enter__(self) -> PassageMemory:
        return self

    def __exit__(self, *exc: Any) -> None:
        self.close()

    def close(self) -> None:
        with self._reader:
            self._active = False
            self._resources.close()

    def _check(self) -> None:
        if not self._active:
            raise RuntimeError("Passage memory is closed")

    def _partition(self, handles: dict[str, str]) -> dict[str, dict[str, str]]:
        """Keep each existing handle on its document, filling vacancies before adding pages."""
        pending = handles.copy()
        pages = {name: {key: pending.pop(key) for key in page if key in pending}
                 for name, page in self._pages.items()}
        additions = iter(pending.items())
        for page in pages.values():
            page.update(islice(additions, _PAGE - len(page)))
        number = 0
        while page := dict(islice(additions, _PAGE)):
            while f"{_INVENTORY}-{number}" in pages:
                number += 1
            pages[f"{_INVENTORY}-{number}"] = page
        return pages

    def _write(self, handles: dict[str, str]) -> None:
        k = self._k
        pages = self._partition(handles)
        for name, page in pages.items():
            if not page or page == self._pages.get(name):
                continue
            tokens = list(page.values())
            blocks = [{"type": "text", "text": "\n".join(tokens[i:i + _BLOCK])}
                      for i in range(0, len(tokens), _BLOCK)]
            ack, = k.add(user_id=_OWNER, external_id=name, subtype="doc", visibility="app",
                         content=blocks)
            if ack["status"] not in ("accepted", "updated", "duplicate"):
                raise RuntimeError("Passage inventory rejected")
            self._pages[name] = page
        empty = [name for name, page in pages.items() if not page]
        if empty:
            caller = Caller(_APP, k.account_domain, _OWNER, None, "aksk")
            request = DataDeleteRequest(filter=Filter(kinds=["document"], external_ids=empty))
            ack = k.services.items.delete_by_filter(caller, request)
            if k.services.items.deletion_status(caller, ack["deletion_id"])["skipped"]:
                raise RuntimeError("Passage withdrawal failed")
            for name in empty:
                del self._pages[name]
        # A flush competing with an active document task must otherwise back off on its lock.
        deadline = time.monotonic() + _SETTLE
        while time.monotonic() < deadline and not k.runtime.queue.quiet(0):
            time.sleep(0.001)
        if not k.flush(user_id=_OWNER, memory_types=[self._model.memory_type], timeout=15):
            raise RuntimeError("Passage inventory did not settle")

    def prepare(self, revisions: Mapping[str, str], versions: Mapping[str, int],
                load: Callable[[str], PassageSource | None], *,
                originals: Mapping[str, str] | None = None, load_originals: Documents | None = None) -> None:
        """Replace the authorized snapshot, loading only new or revised evidence."""
        with self._reader:
            self._check()
            model = self._model
            views = model.views
            if (self._published and revisions == views.revisions and versions == views.versions
                    and (originals or {}) == views.originals):
                return
            revs, nums = dict(revisions), dict(versions)
            self._published = False
            with model.preparing(revs, nums, load, dict(originals or {}), load_originals) as handles:
                if handles or self._pages:
                    self._write(handles)
            self._published = True

    def context(self, term: str, *, allowed: Mapping[str, str], limit: int = 10,
                executor: Executor | None = None, readings: bool = True, exact: bool = False,
                vectors: bool = True, policy: EvidencePolicy | None = None,
                pipeline: RetrievalPipeline | None = None, trace: dict | None = None) -> list[PassageHit]:
        """Resolve only authorized, linked hits from one ordinary Kristal context package."""
        with self._reader:
            self._check()
            if trace is not None:
                trace.clear()
            if not self._published or not term.strip() or not allowed or limit < 1:
                return []
            model = self._model
            with model.reading(term, allowed, limit, executor, readings, exact, vectors, policy, pipeline, trace) as nonce:
                package = self._k.context(_OWNER, query=nonce, memory_types=[model.memory_type],
                                          include_segments=True)
                return model.resolve(package, trace)

    def connect(self, directory: Path, embedder: Any, *, model_id: str, existing_only: bool = False) -> None:
        """Attach a leased vector directory. Text retrieval works without one."""
        with self._reader:
            self._check()
            self._model.connect(directory, embedder, model_id, existing_only=existing_only)

    def warm(self) -> bool:
        """Preload published vectors without a query, an encoder call or a grant."""
        with self._reader:
            self._check()
            backend = self._model.backend
        # The backend synchronizes its own reads and shutdown. Text preparation
        # can proceed independently of the disk read.
        return backend.warm() if backend is not None else False

    @property
    def connected(self) -> bool:
        return self._model.vectors is not None

    @property
    def items(self) -> set[str]:
        backend = self._model.backend
        return backend.items if backend else set()

    @property
    def ready(self) -> Mapping[str, str]:
        return self._model.vectors.ready if self.connected else {}

    @property
    def skipped(self) -> Mapping[str, str]:
        return self._model.vectors.skipped if self.connected else {}

    def _layout(self, revisions: Mapping[str, str], originals: Mapping[str, str] | None,
                readings: set[str] | None) -> Mapping[str, str]:
        self._check()
        if not self.connected:
            raise RuntimeError("No vector directory attached")
        if originals is not None or readings is not None:
            return Views.layout(revisions, originals or {}, readings or set())[1]
        views = self._model.views
        return views.indexed if self._published and revisions == views.revisions else revisions

    def needs_sync(self, revisions: Mapping[str, str], *, originals: Mapping[str, str] | None = None,
                   readings: set[str] | None = None) -> bool:
        """Check for edits, withdrawals or interrupted publication without loading passages."""
        indexed = self._layout(revisions, originals, readings)
        return self._model.vectors.needs_sync(indexed)

    def _writer(self) -> Any:
        self._check()
        backend = self._model.backend
        if backend is None:
            raise RuntimeError("No vector directory attached")
        if backend.existing_only:
            raise PermissionError("A scoped reader cannot publish vector changes")
        return self._model.vectors

    def prune(self, revisions: Mapping[str, str], *, originals: Mapping[str, str] | None = None,
              readings: set[str] | None = None, reconcile: Callable[[], None]) -> dict[str, int]:
        """Withdraw obsolete vectors even when a previous installation lost its encoder."""
        indexed = self._layout(revisions, originals, readings)
        return self._writer().prune(indexed, reconcile=reconcile)

    def changes(self, revisions: Mapping[str, str]) -> list[str]:
        self._check()
        if not self.connected:
            raise RuntimeError("No vector directory attached")
        views = self._model.views
        if not self._published or revisions != views.revisions:
            return self._model.vectors.changes(revisions)
        keys = self._model.vectors.changes(views.indexed)
        return list(dict.fromkeys(views.aliases.get(key, key) for key in keys))

    def sync_vectors(self, revisions: Mapping[str, str], load: Documents, *,
                     reconcile: Callable[[], None], batch_size: int = 128,
                     max_chunks: int | None = None,
                     progress: Callable[[int, int], None] | None = None,
                     load_originals: Documents | None = None, best_effort: bool = False,
                     versions: Mapping[str, int] | None = None, originals: Mapping[str, str] | None = None,
                     readings: set[str] | None = None) -> dict[str, int]:
        """Refresh in a background writer. Never hold the reader lock during inference."""
        vectors = self._writer()
        views = self._model.views
        if versions is not None or originals is not None or readings is not None:
            if versions is None or originals is None or readings is None:
                raise ValueError("A standalone writer requires versions, originals and readings")
            Views.validate(revisions, versions)
            views = Views.of(revisions, versions, originals, readings)
        elif revisions != views.revisions or not self._published:
            reconcile()
            raise ValueError("Unprepared vector snapshot")
        try:
            return vectors.sync(views.indexed, lambda keys: views.documents(keys, load, load_originals),
                                reconcile=reconcile, batch_size=batch_size, max_chunks=max_chunks, progress=progress)
        except EmbeddingUnavailable:
            if not best_effort:
                raise
            logging.getLogger(__name__).warning("Passage encoder unavailable, vector refresh pending")
            return dict(updated=0, removed=0, unchanged=0)
