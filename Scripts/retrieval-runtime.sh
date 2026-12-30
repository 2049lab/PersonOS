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

# Keep a compatible local installation when provisioning another reader.
prepare_retrieval_runtime() {
    local runtime="$1" python="$1/bin/python" source_dir="$PWD/Mac/Kristal"
    check_retrieval_wheels
    if [[ ! -x "$python" ]]; then python3.11 -I -m venv "$runtime"; fi
    if [[ -n "${KRISTAL_WHEEL:-}${TIMEM_WHEEL:-}" ]]; then
      "$python" -IB -m pip --isolated install --disable-pip-version-check \
        --no-index --no-deps --force-reinstall --only-binary=:all: \
        ${KRISTAL_WHEEL:+"$KRISTAL_WHEEL"} ${TIMEM_WHEEL:+"$TIMEM_WHEEL"}
    fi
    if ! cmp -s "$source_dir/requirements.txt" "$runtime/requirements.txt" || ! "$python" -IB -c \
        'from importlib.metadata import version; assert (version("kristal"), version("timem-core"), version("xberg")) == ("0.2.3", "0.6.1", "1.5.5")' 2>/dev/null; then
      "$python" -IB -m pip --isolated install --disable-pip-version-check \
        --index-url https://pypi.org/simple --only-binary=:all: -r "$source_dir/requirements.txt"
    fi
    "$python" -IB -m pip --isolated check
    if ! cmp -s "$source_dir/requirements.txt" "$runtime/requirements.txt"; then
      cp "$source_dir/requirements.txt" "$runtime/"
    fi
}

check_retrieval_runtime() {
    local mode="${3:-auto}"
    if [[ -n "${KRISTAL_WHEEL:-}${TIMEM_WHEEL:-}" ]]; then mode=hybrid; fi
    "$1" -IB - "${2:-}" "$mode" <<'PY'
from importlib.metadata import version
from inspect import signature
import sqlite3, ssl, sys, xberg
from kristal import Kristal
from timem.retrieval import tokens

if (version("kristal"), version("timem-core")) != ("0.2.3", "0.6.1"):
    raise SystemExit("Unexpected retrieval runtime versions")
sys.path.insert(0, sys.argv[1] or "Mac/Kristal")
from local_passages import HYBRID, PassageMemory, PassageSource

if sys.argv[1]:
    import original_search
if not HYBRID:
    if sys.argv[2] == "hybrid":
        raise SystemExit("Vector indexing needs a compatible passage API. Local text search is available. See docs/shared-retrieval.md.")
    print("PersonOS retrieval: local text and citations", file=sys.stderr)
    raise SystemExit(0)

from timem.passages import PassageIndex
from timem.vectors import VectorCollection

if not all(hasattr(owner, "prune") for owner in (PassageMemory, VectorCollection)):
    raise SystemExit("Missing offline withdrawal support in the local retrieval runtime")
for method, required in (
    (PassageMemory.connect, {"existing_only"}),
    (PassageMemory.prepare, {"originals", "load_originals"}),
    (PassageMemory.context, {"vectors", "readings"}),
    (PassageMemory.sync_vectors, {"load_originals", "best_effort"}),
    (PassageIndex.recall, {"exact"}),
    (VectorCollection.prune, {"reconcile"}),
    (PassageMemory.prune, {"reconcile"}),
):
    if not required <= signature(method).parameters.keys():
        raise SystemExit(f"Missing hybrid retrieval support in {method.__qualname__}")
print("PersonOS retrieval: hybrid passage API", file=sys.stderr)
PY
}
