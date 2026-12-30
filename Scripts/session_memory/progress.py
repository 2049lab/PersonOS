"""Disposable owner-only counters. SQLite, not this file, remains the work queue."""

from __future__ import annotations

import json
import math
import os
import stat
import tempfile
import threading
import time
from contextlib import contextmanager

STAGES = {"inventory", "l1", "l2", "changes", "paths", "structure", "assignments", "publishing"}
STATES = {"running", "paused", "waiting", "completed", "failed", "interrupted"}
COUNTS = ("completed", "total", "pending", "retry", "blocked")
CLOCKS = ("started_at", "updated_at", "elapsed")
SESSIONS = ("l1_sessions", "l2_sessions")


def read(folder):
    """Poll just the tiny file. Never read back arbitrary strings or follow a link."""
    try:
        with os.fdopen(os.open(folder / "progress.json", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as f:
            info = os.fstat(f.fileno())
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                    or info.st_mode & 0o077 or info.st_nlink != 1 or info.st_size > 2048):
                return {}
            row = json.loads(f.read(2049))
        if (set(row) != {"version", "pid", "state", "stage", "in_flight", *COUNTS, *CLOCKS, *SESSIONS}
                or row["version"] != 1 or row["stage"] not in STAGES or row["state"] not in STATES
                or any(type(row[k]) is not int or row[k] < 0 for k in (*COUNTS, *SESSIONS, "pid", "in_flight"))
                or any(not math.isfinite(row[k]) or row[k] < 0 for k in CLOCKS)):
            return {}
        if row["state"] == "running":
            try:
                os.kill(row["pid"], 0)
            except ProcessLookupError:
                row.update(state="interrupted", in_flight=0)
        return row
    except (OSError, OverflowError, TypeError, ValueError):
        return {}


class Run:
    """A single lock owner feeds stage transitions, committed counts and active requests."""

    def __init__(self, folder=None, check=None):
        self.folder, self.check = folder, check
        self.started, self.start_clock = time.time(), time.monotonic()
        self.lock = threading.Lock()
        self.stopped = threading.Event()
        self.draining = threading.Event()
        self.in_flight = self.last = 0
        self.state, self.stage = "running", "inventory"
        self.counters = {}
        self.unfinished = {}
        self.sessions = dict.fromkeys(SESSIONS, 0)
        self.problem = False
        self.outcome = None

    def census(self, db, permit=None):
        if not self.folder:
            return
        rows = db.execute("""
            select s.id,s.item,s.version,count(p.id),count(p.answer),
                   count(case when p.answer is null and p.retry>0 then 1 end),
                   count(case when p.id is not null and p.answer is null and p.retry is null then 1 end)
            from sessions s left join parts p on s.id=p.id group by s.id
        """)
        l1 = l2 = total = ready = retry = blocked = 0
        self.unfinished = {}
        for key, item, version, size, done, retries, invalid in rows:
            l1 += 1
            l2 += int(size > 0 and size == done)
            if size and permit and permit(key, "L2", item, version):
                total += size
                ready += done
                retry += retries
                blocked += invalid
                self.unfinished[key] = size - done
        with self.lock:
            self.sessions = dict(l1_sessions=l1, l2_sessions=l2)
        if total:
            self.begin("l2", total, ready, retry, blocked)

    def paused(self):
        if self.check and not self.draining.is_set() and self.check():
            self.draining.set()
        return self.draining.is_set()

    def begin(self, stage, total=0, completed=0, retry=0, blocked=0):
        if not self.folder:
            return
        with self.lock:
            self.stage = stage
            self.counters[stage] = dict(total=total, completed=completed, blocked=blocked,
                                        retry=retry, pending=max(0, total-completed-blocked))
            self.write(force=True)

    def resume(self, stage):
        with self.lock:
            if stage in self.counters:
                self.stage = stage
                self.write(force=True)

    def advance(self, stage, *, completed=1, retry=0, blocked=0, session=False):
        if not self.folder:
            return
        with self.lock:
            row = self.counters[stage]
            row["completed"] = min(row["total"], row["completed"] + completed)
            row["blocked"] += blocked
            row["pending"] = max(0, row["total"] - row["completed"] - row["blocked"])
            row["retry"] = max(0, min(row["pending"], row["retry"] + retry))
            if session:
                self.sessions["l2_sessions"] += 1
            if stage == self.stage:
                self.write()

    def queue(self, db, table, allowed):
        """Read only indexed queue metadata once at each stage boundary."""
        if not self.folder:
            return
        stage = table.removeprefix("session_")
        if stage not in ("changes", "paths", "structure", "assignments"):
            raise ValueError("Invalid stage")
        scope = None if allowed is None else json.dumps(list(allowed))
        n, done, retries, blocked = db.execute(f"""
            select count(*), count(case when state in ('done','history','screened') then 1 end),
                count(case when state='pending' and retry>0 then 1 end),
                count(case when state='invalid' then 1 end)
            from {table} where ? is null or id in (select value from json_each(?))
        """, (scope, scope)).fetchone()
        self.begin(stage, n, done, retries, blocked)

    @contextmanager
    def request(self):
        if not self.folder:
            yield
            return
        with self.lock:
            self.in_flight += 1
            self.write(force=self.in_flight == 1)
        try:
            yield
        finally:
            with self.lock:
                self.in_flight -= 1
                self.write()

    def pulse(self):
        while not self.stopped.wait(2):
            with self.lock:
                self.write()

    def write(self, *, force=False):
        now = time.monotonic()
        if not force and now - self.last < 0.5:
            return
        row = dict(version=1, pid=os.getpid(), stage=self.stage, state=self.state,
                   started_at=self.started, updated_at=time.time(), elapsed=now - self.start_clock,
                   in_flight=self.in_flight, **self.counters[self.stage], **self.sessions)
        try:
            self.replace(row)
            self.last = now
        except OSError:
            # A transient display failure must not drop an approved response.
            # Retry at the next heartbeat or committed update.
            self.problem = True
            self.last = 0

    def replace(self, row):
        fd, name = tempfile.mkstemp(prefix=".progress-", dir=self.folder)
        try:
            with os.fdopen(fd, "w") as f:
                json.dump(row, f, separators=(",", ":"), allow_nan=False)
            os.replace(name, self.folder / "progress.json")
        finally:
            if os.path.exists(name):
                os.unlink(name)

    def finish(self, state=None):
        meaningful = [s for s in self.counters if s not in ("inventory", "publishing")
                      and self.counters[s]["total"]]
        unfinished = [s for s in meaningful if self.counters[s]["pending"] or self.counters[s]["blocked"]]
        if not state:
            if self.paused():
                state = "paused"
            elif self.problem or unfinished:
                state = "waiting"
            else:
                state = "completed"
        if state in ("paused", "waiting", "completed") and meaningful:
            self.stage = (unfinished or meaningful)[-1]
        self.state = state
        self.write(force=True)


# Jobs in one process share one writer, protected by worker.lock. Dispatch
# threads only signal counters. No material or source keys enter the sidecar.
active = Run()


@contextmanager
def track(folder, check):
    global active
    previous = active
    run = Run(folder, check)
    saved = read(folder)
    active = run
    thread = threading.Thread(target=run.pulse, daemon=True)
    outcome = None
    try:
        if run.paused() and saved:
            stage = run.stage = saved["stage"]
            run.counters[stage] = {k: saved[k] for k in COUNTS}
            run.sessions = {k: saved[k] for k in SESSIONS}
        else:
            run.begin("inventory")
        thread.start()
        try:
            yield run
        except BaseException as exc:
            outcome = "interrupted" if isinstance(exc, (KeyboardInterrupt, SystemExit)) else "failed"
            raise
        finally:
            run.stopped.set()
            thread.join()
            run.finish(run.outcome or outcome)
    finally:
        active = previous
