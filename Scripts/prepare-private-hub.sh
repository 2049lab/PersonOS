#!/bin/bash
# Only isolated test fixtures may opt into a trusted checkout. App builds always strip private workers.
set -euo pipefail
if [[ $# -lt 1 || $# -gt 2 || ! -d "$1" || -L "$1" || ( $# == 2 && "$2" != --test-fixtures ) ]]; then
    echo "Usage: $0 <Kristal-resource-directory>" >&2
    exit 2
fi

dest=$(cd -- "$1" && pwd -P)
if [[ "$dest" != */Resources/Kristal ]]; then
    echo "Expected a staged Resources/Kristal directory" >&2
    exit 2
fi

# A local build directory may be reused for a public build.
workers=(hi_sync.py redoc_sync.py sync_catalog.py)
for worker in "${workers[@]}"; do
    if [[ -e "$dest/$worker" || -L "$dest/$worker" ]]; then
        unlink "$dest/$worker"
    fi
done
if [[ "${2:-}" != --test-fixtures || "$dest" == *.app/* || "${PERSONOS_DISTRIBUTION:-0}" == 1 || -z "${PERSONOS_PRIVATE_HUB:-}" ]]; then
    exit 0
fi

package="$PERSONOS_PRIVATE_HUB/package.sh"
if [[ ! -f "$package" || -L "$package" ]]; then
    echo "PERSONOS_PRIVATE_HUB must point to a trusted checkout with package.sh" >&2
    exit 1
fi
# Validate metadata with the host's pinned public tool before invoking the local packager.
catalog="$(dirname "$0")/../Hub/scripts/catalog.py"
python3 -IB "$catalog" --root "$PERSONOS_PRIVATE_HUB" --require hi redoc >/dev/null
stage=$(mktemp -d "$dest/.hub.XXXXXXXX")
trap '/usr/bin/find "$stage" -depth -delete' EXIT
/bin/bash -- "$package" "$stage"
for worker in "${workers[@]}"; do
    if [[ ! -s "$stage/$worker" || ! -f "$stage/$worker" || -L "$stage/$worker" ]]; then
        echo "Missing or invalid worker in private package: $worker" >&2
        exit 1
    fi
done
for worker in "${workers[@]}"; do
    install -m 0644 "$stage/$worker" "$dest/$worker"
done
