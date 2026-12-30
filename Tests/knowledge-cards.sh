#!/bin/bash
# Import into an isolated Kristal store and exercise the app's packaged WebKit reader.
set -euo pipefail
umask 077
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
input=$(python3 -c 'import os,sys;print(os.path.abspath(sys.argv[1]))' "$1")
cd "$(dirname "$0")/.."
node Tests/OrbitCheck.mjs
mkdir -p .build
run=$(mktemp -d "$PWD/.build/cards-test.XXXXXXXX")
trap '/usr/bin/find "$run" -depth -delete' EXIT
xcrun swiftc -parse-as-library -swift-version 5 -module-cache-path .build/modules \
    Mac/Insights/KnowledgeSource.swift Tests/KnowledgeSourceCheck.swift -o "$run/source-check"
"$run/source-check"
Scripts/prepare-kristal.sh "$run/Contents"
dir="$run/Contents/Resources/Kristal"
python="$HOME/Library/Application Support/PersonOS/Runtime/kristal-0.2.3/bin/python"
"$python" -IB Tests/test_knowledge.py
"$python" -IB -c 'import json,sys;print(json.dumps(dict(action="import_cards",path=sys.argv[1])))' "$input" |
    "$python" -IB "$dir/bridge.py" "$run/Store" > "$run/cards.json"
"$python" -IB - "$run/cards.json" "$input" <<'PY'
import json,sys
from pathlib import Path
data=json.loads(Path(sys.argv[1]).read_bytes())
if 'error' in data:
    sys.exit(data['error'])
reader = json.loads(data["cardJSON"])
raw = [json.loads(line) for line in Path(sys.argv[2]).read_bytes().splitlines() if line.strip()]
assert len(reader) == len(raw)
for new, source in zip(reader, raw, strict=True):
    assert new["title"] == source["title"] and new["id"] == source.get("id", new["id"])
    if source.get("schemaVersion") == 2:
        assert new["content"].startswith(source["definition"])
        for key in ("principle", "takeaway", "example", "limitations", "execution", "method", "application"):
            if source.get(key):
                assert source[key] in new["content"].replace("\n> ", "\n")
        for key in ("grid", "chart"):
            assert new["view"].get(key) == source.get(key)
        for row in [source, *source.get("variants", [])]:
            for _, tex in row.get("math", []):
                assert tex in new["content"]
        for item in source.get("implementations", []):
            assert item["method"] in new["content"]
    else:
        assert new["content"] == source["content"] and "view" not in new
PY
xcrun swiftc -parse-as-library -swift-version 5 -module-cache-path .build/modules Tests/KnowledgeCardsCheck.swift -o "$run/check"
"$run/check" "$dir" "$run/cards.json"
