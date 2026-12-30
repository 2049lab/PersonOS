"""Batch local noun phrase hints for eligible owner turns only."""

from __future__ import annotations

import json
import subprocess
import tempfile


def annotate(rows, helper):
    # Fixtures and older installations can still use quoted names and intent phrases.
    if not helper or not helper.is_file():
        return
    turns = [t for r in rows for t in r.get("owner_turns", ()) if 4 <= len(t["text"]) <= 1600]
    for start in range(0, len(turns), 20000):
        batch = turns[start : start + 20000]
        try:
            # The helper replies before reading the whole batch. Two full
            # pipes can otherwise stall even subprocess.run's timeout on macOS.
            with tempfile.TemporaryFile() as requests:
                for turn in batch:
                    requests.write((json.dumps(turn["text"], ensure_ascii=False) + "\n").encode())
                requests.seek(0)
                data = subprocess.run(
                    [str(helper), "--terms"], stdin=requests, stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL, check=True, timeout=90,
                ).stdout.splitlines()
        except (OSError, subprocess.SubprocessError):
            return
        if len(data) != len(batch):
            return
        for t, line in zip(batch, data, strict=True):
            t["terms"] = json.loads(line)
