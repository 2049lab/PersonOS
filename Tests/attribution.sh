#!/bin/bash
# Exercise the Mac worker boundary without an app build or an existing local library.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
python=$(command -v python3.11)
contents="$tmp/Fixture.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources/Kristal" "$tmp/support/TiMem/engine" "$tmp/archive" "$tmp/media"
cp Mac/Kristal/*.py "$contents/Resources/Kristal/"
cp -R Mac/Resources/Attribution.bundle "$contents/Resources/Kristal/"
"$python" -IB - "$tmp" <<'PY'
from pathlib import Path
import json, re, subprocess, sys
root = Path(sys.argv[1])
import plistlib
(root / "Fixture.app/Contents/Info.plist").write_bytes(plistlib.dumps(dict(
    CFBundleExecutable="AttributionProfileCheck", CFBundlePackageType="APPL", CFBundleIdentifier="example.attribution-check",
    CFBundleDevelopmentRegion="en")))
sys.path.insert(0, "Tests")
from test_attribution_review import Review, stories
from story_sources import signature
keys = {key for p in Path("Mac/Insights").glob("*.swift")
        for key in re.findall(r'(?:labelText|AttributionText.value)\("([^"]+)"\)', p.read_text())}
for lang in ("zh-Hans", "zh-Hant", "en"):
    path = root / f"Fixture.app/Contents/Resources/Kristal/Attribution.bundle/Contents/Resources/{lang}.lproj/Attribution.strings"
    values = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", path]))
    assert set(values) == keys and all(values.values()), (lang, keys ^ values.keys())
    if lang == "en":
        assert not any(re.search(r"[\u3400-\u9fff]", t) for t in values.values())
case = Review()
try:
    case.setUp()
    case.index = root / "support/TiMem/engine/index.sqlite3"
    case.stamp.return_value = signature(root / "support", root / "archive", root / "media",
                                        projection=stories.MODEL_DIR)
    case.publish()
finally:
    case.doCleanups()
from test_person_channels import build, export
from person_sources import _feishu
sample = root / "Fixture.app/Contents/Resources/Kristal/Attribution.bundle/Contents/Resources/FeishuExample.json"
assert _feishu(sample.read_text())
second = root / "tianxiang"
index = second / "support/TiMem/engine/index.sqlite3"
index.parent.mkdir(parents=True)
stamp = signature(second / "support", second / "archive", second / "media", projection=stories.MODEL_DIR)
build(second / "support", index, stamp)
(second / "chat.json").write_text(export())
PY
sed '/^private typealias Palette/,$d' Mac/Insights/TimeStories.swift > "$tmp/Worker.swift"
sed '/^    func draftGoal/,$d' Mac/Insights/MemoryEvolution.swift > "$tmp/Group.swift"
echo '}' >> "$tmp/Group.swift"
xcrun swiftc -j 2 -swift-version 5 -target "$(uname -m)-apple-macosx26.0" -parse-as-library \
  "$tmp/Worker.swift" "$tmp/Group.swift" Mac/Insights/Attribution{Review,Profiles,Sheet}.swift Tests/AttributionCheck.swift -o "$contents/MacOS/AttributionProfileCheck"
HOME="$tmp" "$contents/MacOS/AttributionProfileCheck" "$tmp" "$python"
HOME="$tmp" "$contents/MacOS/AttributionProfileCheck" "$tmp/tianxiang" "$python" cross
