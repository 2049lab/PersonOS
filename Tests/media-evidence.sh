#!/bin/bash
# Offline Mac check, using the same read-only interpreter as the archive worker.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
runtime="${PERSONOS_TEST_RUNTIME:-$HOME/Library/Application Support/PersonOS/Runtime/kristal-0.2.3}"
test -x "$runtime/bin/python3.11"
mkdir -p .build
run=$(mktemp -d "$PWD/.build/media-evidence.XXXXXXXX")
trap 'rm -rf "$run"' EXIT
mkdir -p "$run/Resources/Kristal" "$run/Resources/Runtime" "$run/tmp" "$run/home"
ln -s "$runtime" "$run/Resources/Runtime/Archive"
cp Mac/Kristal/archive.py "$run/Resources/Kristal/"
xcrun swiftc -j 2 -swift-version 5 -parse-as-library Mac/Shared/*.swift Link/ContextTags.swift \
    Hub/connectors/file-import/mac/ImportFormat{,Mail,Markup,Rows,XML}.swift \
    Hub/connectors/local-folder/mac/FolderConnectorFiles.swift Mac/App/{MediaCopy,MediaEvidence,MediaHighlights,MediaPlayback,PhotoVision,OriginalTime}.swift Tests/PhotoFixtures.swift \
    Tests/MediaEvidenceCheck.swift -o "$run/check"
export TMPDIR="$run/tmp" HOME="$run/home" PERSONOS_HOME="$run/home" PERSONOS_MEDIA="$run/home/Media"
"$runtime/bin/python3.11" -IB - "$run" <<'PY'
import sys, wave
from pathlib import Path
root = Path(sys.argv[1])
with wave.open(str(root / 'fixture.wav'), 'wb') as output:
    output.setparams((1, 2, 8000, 0, 'NONE', ''))
    output.writeframes(bytes(4 * 8000 * 2))
PY
"$run/check" "$run"
if [[ -n "${PERSONOS_TEST_VISION:-}" ]]; then
    "$runtime/bin/python3.11" -IB Tests/MediaGalleryVision.py "$PERSONOS_TEST_VISION" "$run/fixture.png" "$run/blue.png"
fi
