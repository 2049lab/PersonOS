"""Batch local noun phrase hints for eligible owner turns only."""

from __future__ import annotations

import json
import subprocess


def annotate(rows, helper):
    # Fixtures and older installations can still use quoted names and intent phrases.
    if not helper or not helper.is_file():
        return
    turns = [t for r in rows for t in r.get("owner_turns", ()) if 4 <= len(t["text"]) <= 1600]
    for start in range(0, len(turns), 20000):
        batch = turns[start : start + 20000]
        lines = "".join(json.dumps(t["text"], ensure_ascii=False) + "\n" for t in batch)
        try:
            data = subprocess.run(
                [str(helper), "--terms"], input=lines.encode(), stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL, check=True, timeout=90,
            ).stdout.splitlines()
        except (OSError, subprocess.SubprocessError):
            return
        if len(data) != len(batch):
            return
        for t, line in zip(batch, data, strict=True):
            t["terms"] = json.loads(line)
