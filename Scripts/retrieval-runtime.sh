#!/bin/bash
# Shared by the app, inbox and command-line workers. Source from the project root.
copy_evidence_adapter() {
    local package="$1/evidence_adapter"
    mkdir -p "$package"
    cp Mac/Kristal/evidence_adapter/{*.py,LICENSE} "$package/"
    # Development builds can reuse an older staging directory.
    rm -f "$1/local_passages.py"
}

install_archive_packages() {
    local python="$1" packages="$2"
    "$python" -IB -m pip --isolated install --disable-pip-version-check --index-url https://pypi.org/simple \
        --no-compile --only-binary=:all: --target "$packages" -r Mac/Kristal/requirements.txt
    # Console entry points and pip's wheel provenance embed absolute build paths.
    rm -rf "$packages/bin"
    find "$packages" -name direct_url.json -delete
}

check_retrieval_packages() {
    "$1" -IB - Mac/Kristal/requirements.txt <<'PY'
from importlib.metadata import PackageNotFoundError, version
from pathlib import Path
import sys

for pin in Path(sys.argv[1]).read_text().splitlines():
    name, expected = pin.split("==")
    try:
        actual = version(name)
    except PackageNotFoundError:
        raise SystemExit(f"Missing {pin}") from None
    if actual != expected:
        raise SystemExit(f"Expected {pin}, found {actual}")
PY
}

prepare_retrieval_runtime() {
    local runtime="$1" python="$1/bin/python" pins="Mac/Kristal/requirements.txt"
    if [[ ! -x "$python" ]]; then "${2:-python3.11}" -I -m venv "$runtime"; fi
    if ! cmp -s "$pins" "$runtime/requirements.txt" || ! check_retrieval_packages "$python" 2>/dev/null; then
        # Older installs may have a locally patched wheel with the same version.
        "$python" -IB -m pip --isolated install --disable-pip-version-check --force-reinstall \
            --index-url https://pypi.org/simple --only-binary=:all: -r "$pins"
        check_retrieval_packages "$python"
        cp "$pins" "$runtime/"
    fi
    "$python" -IB -m pip --isolated check
}

check_retrieval_runtime() {
    check_retrieval_packages "$1" || return 1
    "$1" -IB - "${2:-Mac/Kristal}" <<'PY'
from inspect import signature
from pathlib import Path
import sqlite3, ssl, sys, xberg
from kristal import Kristal
from timem.evidence import EvidencePolicy
from timem.passages import PassageIndex, Turn
from timem.vectors import VectorCollection

lib = Path(sys.argv[1]).resolve()
sys.path.insert(0, str(lib))
from evidence_adapter import PassageMemory, PassageSource
if (lib / "original_search.py").is_file():
    import original_search

for method, required in (
    (EvidencePolicy, {"context_type", "intent", "max_chars"}),
    (PassageSource, {"turns", "channel", "context_types", "quotes"}),
    (PassageMemory.connect, {"existing_only"}),
    (PassageMemory.prepare, {"originals", "load_originals"}),
    (PassageMemory.context, {"vectors", "readings", "policy", "pipeline", "trace"}),
    (PassageMemory.sync_vectors, {"load_originals", "best_effort", "versions", "max_chunks"}),
    (PassageIndex.recall, {"exact", "policy", "pipeline", "trace"}),
    (VectorCollection.prune, {"reconcile"}),
    (PassageMemory.prune, {"reconcile"}),
):
    if not required <= signature(method).parameters.keys():
        raise SystemExit(f"Missing retrieval support in {method.__qualname__}")
PY
}
