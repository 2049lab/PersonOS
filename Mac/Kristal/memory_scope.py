"""Freeze only the intersection of a production run and current visible sources."""

import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import collections
import json
import os
from pathlib import Path

from story_media import evidence, visible
from story_sources import digest, inputs, readonly, signature

support = Path.home() / "Library/Application Support/PersonOS"
archive = Path.home() / ".kristal"
media = Path.home() / "Pictures/PersonOS"
folder = support / "TiMem/production"


def visible_items():
    counts = collections.Counter()
    for it in inputs(support, archive, counts):
        meta = it["origin"]
        yield (meta["library"], meta["item"], meta["version"])
    for it in evidence(support / "TiMem", list(visible(support, media)), counts):
        meta = it["origin"]
        yield (meta["library"], meta["item"], meta["version"], digest(it["text"]))


def manifest():
    stamp = signature(support, archive, media)
    allowed = set(visible_items())
    if signature(support, archive, media) != stamp:
        raise RuntimeError("Inputs changed")
    active = set()
    counts = collections.Counter()
    db = readonly(folder / "kristal.db")
    for key, data in db.execute("select item_id,metadata from kristal_items"):
        m = json.loads(data)
        item = (m["library"], m["item"], m["version"])
        if m["library"] in ("image", "video"):
            item += (m["revision"],)
        if item in allowed:
            active.add(key)
        else:
            counts[m["library"]] += 1
    db.close()
    print("current", len(allowed), "matched", len(active), "omitted", dict(counts))
    return dict(stamp=stamp, items=sorted(active))


if __name__ == "__main__":
    os.umask(0o077)
    current = manifest()
    tmp = folder / "scope.tmp"
    tmp.write_text(json.dumps(current))
    tmp.replace(folder / "scope.json")
