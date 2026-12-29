"""Optional full face-count and GPS presence pass. Cache aggregates only, by visible set."""
from __future__ import annotations

import json
import os
import subprocess
import tempfile
from collections import Counter
from pathlib import Path

import media


def analyze(rows, executable):
    totals = {"photos": Counter(), "videos": Counter()}
    for start in range(0, len(rows), 320):
        batch = rows[start:start+320]
        request = "".join(json.dumps(dict(n=i, path=str(r["path"]), video=r["video"],
                                        frame=r.get("frame"))) + "\n" for i, r in enumerate(batch))
        out = subprocess.run([str(executable)], input=request, capture_output=True, text=True,
                             check=True, timeout=240, env={"PATH": "/usr/bin:/bin"})
        pending = set(range(len(batch)))
        for line in out.stdout.splitlines():
            i, count, gps = map(int, line.split("\t"))
            pending.remove(i)
            if gps not in (0, 1):
                raise ValueError("Invalid GPS indicator")
            bucket = totals["videos" if batch[i]["video"] else "photos"]
            bucket["gps"] += gps
            bucket["n"] += 1
            if count < 0:
                bucket["failed"] += 1
            else:
                bucket[f"faces_{min(4, count)}"] += 1
                bucket["detected"] += int(count > 0)
                bucket["boxes"] += count
        if pending:
            raise ValueError("Incomplete count")
    return totals


def _validate(total):
    fields = {"n", "failed", "detected", "boxes", "gps", *(f"faces_{i}" for i in range(5))}
    if not isinstance(total, dict) or set(total) != {"photos", "videos"}:
        raise ValueError("Unknown frame cache structure")
    for bucket in total.values():
        if (not isinstance(bucket, dict) or set(bucket) - fields
                or any(type(v) is not int or v < 0 for v in bucket.values())):
            raise ValueError("Invalid frame counts")
        b = Counter(bucket)
        faces = [b[f"faces_{i}"] for i in range(5)]
        if (b["n"] != b["failed"] + sum(faces) or b["detected"] != sum(faces[1:])
                or b["gps"] > b["n"] or b["boxes"] < sum(i*n for i, n in enumerate(faces))):
            raise ValueError("Inconsistent frame totals")


def counts(support, folder, store):
    rows = list(media.visible_rows(support, folder))
    stamp = media.fingerprint(rows)
    if store.is_symlink():
        raise ValueError("Unexpected cache path")
    if store.is_file():
        saved = json.loads(store.read_text())
        if (not isinstance(saved, dict) or set(saved) != {"v", "stamp", "counts"}
                or saved["v"] != 1 or not isinstance(saved["stamp"], str)):
            raise ValueError("Expected a frame count cache")
        _validate(saved["counts"])
        if saved["stamp"] == stamp:
            return saved["counts"]
    with tempfile.TemporaryDirectory() as tmp:
        tool = Path(tmp) / "FrameCounts"
        subprocess.run(["/usr/bin/swiftc", "-O", "-parse-as-library",
                        str(Path(__file__).with_name("FrameCounts.swift")), "-o", str(tool)],
                       capture_output=True, check=True, timeout=120)
        total = analyze(rows, tool)
        _validate(total)
    if stamp != media.fingerprint(list(media.visible_rows(support, folder))):
        raise PermissionError("Media changed during scan")
    store.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with tempfile.NamedTemporaryFile(mode="w", dir=store.parent, delete=False) as out:
        json.dump(dict(v=1, stamp=stamp, counts=total), out)
    os.replace(out.name, store)
    return total
