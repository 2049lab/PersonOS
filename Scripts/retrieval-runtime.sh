#!/bin/bash
# Shared by the app, inbox and command-line workers. Source from the project root.
check_retrieval_wheels() {
    [[ -n "${KRISTAL_WHEEL:-}${TIMEM_WHEEL:-}" ]] || return 0
    python3 -ISB - "${KRISTAL_WHEEL:-}" "${TIMEM_WHEEL:-}" <<'PY'
from pathlib import Path
import sys
from zipfile import ZipFile

for path, package, modules in (
    (sys.argv[1], "kristal-0.2.3", ["kristal/starter/passages.py",
                                  "kristal/infrastructure/memory_frameworks/passage_sources.py"]),
    (sys.argv[2], "timem_core-0.6.1", ["timem/passages.py", "timem/vectors.py"]),
):
    if not path:
        continue
    wheel = Path(path)
    if not wheel.name.startswith(package + "-") or wheel.suffix != ".whl" or not wheel.is_file():
        raise SystemExit(f"Expected a local {package} wheel. See docs/shared-retrieval.md.")
    with ZipFile(wheel) as archive:
        if not set(modules).issubset(archive.namelist()):
            raise SystemExit(f"Missing retrieval modules in {wheel.name}. See docs/shared-retrieval.md.")
PY
}

check_retrieval_runtime() {
    if ! "$1" -IB - "${2:-}" <<'PY'
from importlib.metadata import version
from inspect import signature
import sqlite3, ssl, sys, xberg

if (version("kristal"), version("timem-core")) != ("0.2.3", "0.6.1"):
    raise SystemExit("Unexpected retrieval runtime versions")
from kristal.starter.passages import PassageMemory, PassageSource
from timem.passages import PassageIndex
from timem.vectors import VectorCollection

if not all(hasattr(owner, "prune") for owner in (PassageMemory, VectorCollection)):
    raise SystemExit("Missing offline withdrawal support in the local retrieval runtime")
for method, required in (
    (PassageMemory.connect, {"existing_only"}),
    (PassageMemory.prepare, {"originals", "load_originals"}),
    (PassageMemory.context, {"vectors", "readings"}),
    (PassageMemory.sync_vectors, {"load_originals", "best_effort", "max_chunks", "versions", "originals", "readings"}),
    (PassageIndex.recall, {"exact"}),
    (VectorCollection.prune, {"reconcile"}),
    (VectorCollection.sync, {"max_chunks"}),
    (PassageMemory.prune, {"reconcile"}),
):
    if not required <= signature(method).parameters.keys():
        raise SystemExit(f"Missing hybrid retrieval support in {method.__qualname__}")

if sys.argv[1]:
    sys.path.insert(0, sys.argv[1])
    import original_search
PY
    then
        echo 'Rebuild with KRISTAL_WHEEL and TIMEM_WHEEL. See docs/shared-retrieval.md.' >&2
        return 1
    fi
}
