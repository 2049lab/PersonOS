#!/bin/bash
# Bootstrap an absent checkout only. Never discard a contributor's local changes.
set -euo pipefail
cd "$(dirname "$0")/.."
expected=$(git ls-files --stage -- Hub | awk '$1=="160000" && $3=="0" {print $2}')
if [[ -z "$expected" || -L Hub ]]; then
    echo "Build from a PersonOS Git checkout with its pinned Hub submodule." >&2
    exit 1
fi
if [[ ! -e Hub/.git ]]; then
    git submodule update --init --checkout -- Hub >&2
fi
if [[ "$(git -C Hub rev-parse HEAD)" != "$expected" ]]; then
    echo "Hub revision mismatch. Save local edits, then run git submodule update --init -- Hub." >&2
    exit 1
fi
if [[ "${PERSONOS_DISTRIBUTION:-0}" == 1 ]]; then
    changes=$(git -C Hub status --porcelain --untracked-files=all --ignored -- connectors scripts index.json)
    if [[ -n "$changes" ]]; then
        echo "Release builds require clean Hub build inputs." >&2
        exit 1
    fi
fi
python3 -IB Hub/scripts/catalog.py --require agent-access agent-sessions app-activity apple-health apple-contacts apple-mail apple-planner browser \
    cloud-apps file-import local-folder sayver weflow >/dev/null
