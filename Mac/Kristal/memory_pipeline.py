"""Explicit PersonOS rebuild. Keep networked production outside the App reader."""

import fcntl
import os
import sys
from pathlib import Path

os.umask(0o077)
sys.path.insert(0, str(Path(__file__).resolve().parent))
from memory_atlas import publish
from memory_layers import (
    confirm,
    enrich,
    episodes,
    narrate,
    reviewed,
    save,
    start,
    structures,
    synchronize,
)
from memory_scope import folder, manifest


def run():
    with (folder / "producer.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        save("scope", manifest())
        b, r, v = start()
        raw = episodes(b, r, v)
        save("events", raw)
        ev, people = reviewed(b, raw, r)
        save("matters", ev)
        save("people", people)
        synchronize(b, ev, r)
        enrich(b, ev, r)
        tracks, goals = structures(b, ev)
        confirm(b, goals)
        narrate(b, tracks, ev)
        b.store.close()
        b.transport.client.close()
        del b, r, v
        publish()


if __name__ == "__main__":
    run()
