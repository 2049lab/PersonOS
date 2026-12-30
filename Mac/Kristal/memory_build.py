"""One explicit, resumable build of a frozen, local Kristal corpus."""

import collections
import hashlib
import json
import re
import sqlite3
import time
from concurrent import futures

import httpx
from kristal.domain.memory.model import UserKey
from kristal.domain.memory.registry import MemoryModelRegistry
from memory_transport import Transport
from model_config import snapshot_path
from timem_kristal.semantic import SemanticModel

SECRET = re.compile(
    r"(?i)(?:\b(?:sk-|maas|gh[pousr]_|github_pat_|AKIA|xox[baprs]-)[\w-]{12,}|(?:api[-_]?key|access[-_]?token|authorization|password|passwd|secret[_-]?key|cookie|bearer|密码)\s*[\"']?\s*[:= ]+\s*[\"']?(?:bearer\s+)?[^\s,;'\"]{5,}|-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----)"
)


def safe(body):
    return SECRET.sub(lambda m: "█" * len(m[0]), body)


def encode(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":"))


def connect(folder):
    store = sqlite3.connect(folder / "cache.sqlite", timeout=30)
    store.execute("pragma journal_mode=wal")
    store.execute(
        "create table if not exists results(stage text,id text,hash text,library text,answer text,receipt text,ts int,primary key(stage,id))"
    )
    store.execute(
        "create table if not exists errors(stage text,id text,err text,ts int)"
    )
    return store


class Build:
    def __init__(self, folder, ss, meta, *, local_model=None):
        self.folder = folder
        self.ss = ss
        self.meta = meta
        self.key = UserKey("default", "local")
        policy = json.loads((folder / "approval.json").read_text())
        if local_model is not None:
            if (
                policy["endpoint"] != "offline"
                or policy["model"] != local_model.version
            ):
                raise PermissionError("Unexpected local model")
            self.transport = None
            model = local_model
        else:
            if policy["endpoint"] == "offline":
                raise PermissionError("Approved local model unavailable")
            self.transport = Transport(
                snapshot_path(),
                policy["endpoint"],
                policy["model"],
                folder / "pace",
            )
            model = self.transport.model
        self.model = MemoryModelRegistry([SemanticModel(model)]).get("timem")
        self.live = {s.segment_id: self.info(s)["library"] for s in ss}
        digest = hashlib.sha256()
        for s in sorted(ss, key=lambda s: s.segment_id):
            if (
                s.superseded
                or len(s.sources) != 1
                or s.label.keys != [f"personos|{s.kind}/{s.subtype}|app"]
            ):
                raise PermissionError("Scope changed")
            digest.update(
                encode(
                    [s.segment_id, s.text, s.entries, s.label.keys, self.info(s)]
                ).encode()
            )
        if digest.hexdigest() != policy["snapshot"] or len(self.live) != len(ss):
            raise PermissionError("Input changed")
        self.store = connect(folder)

    def info(self, s):
        return self.meta[s.sources[0]["item_id"]]

    def prepare(self, s):
        name = self.info(s)["library"]
        kind = "conversation/chat.im" if name == "Hi" else str(s.kind) + "/" + s.subtype
        return self.model.prepare(self.key, s, kind, safe(s.text))

    def run(self, stage, batches, fn, workers):
        start = time.monotonic()
        network = self.transport.counts if self.transport else collections.Counter()
        if not self.transport:
            workers = 1  # One on-device model and one inference stream.
        counts = collections.Counter()
        batches = iter(batches)

        def job(rows):
            try:
                answers = fn(rows)
                return (
                    answers,
                    self.transport.local.receipt if self.transport else "offline",
                    "skipped",
                )
            except (
                ValueError,
                TypeError,
                KeyError,
                RuntimeError,
                httpx.HTTPError,
            ) as exc:
                return {}, "", type(exc).__name__

        with futures.ThreadPoolExecutor(max_workers=workers) as pool:
            todo = {}
            while True:
                while len(todo) < workers:
                    if (self.folder / (stage + ".pause")).exists():
                        break
                    batch = next(batches, None)
                    if batch is None:
                        break
                    todo[pool.submit(job, batch)] = batch
                if not todo:
                    break
                done, _ = futures.wait(
                    todo, return_when=futures.FIRST_COMPLETED, timeout=5
                )
                with self.store:
                    for f in done:
                        answers, receipt, err = f.result()
                        for sid, fp, lib, payload in todo.pop(f):
                            if sid in answers:
                                self.store.execute(
                                    "insert or replace into results values(?,?,?,?,?,?,?)",
                                    (
                                        stage,
                                        sid,
                                        fp,
                                        lib,
                                        encode(answers[sid]),
                                        receipt,
                                        int(time.time()),
                                    ),
                                )
                                counts["saved"] += 1
                            else:
                                self.store.execute(
                                    "insert into errors values(?,?,?,?)",
                                    (stage, sid, err, int(time.time())),
                                )
                                counts[err] += 1
                status = {
                    "stage": stage,
                    "elapsed": round(time.monotonic() - start),
                    "inflight": len(todo),
                    "counts": counts,
                    "network": network.copy(),
                }
                tmp = self.folder / (stage + ".progress.tmp")
                tmp.write_text(encode(status))
                tmp.replace(self.folder / (stage + ".progress"))
                if (
                    network["401"]
                    or network["403"]
                    or (sum(counts.values()) >= 32 and not counts["saved"])
                ):
                    raise RuntimeError("Build paused")
        print(encode({"stage": stage, "counts": counts, "network": network}))
