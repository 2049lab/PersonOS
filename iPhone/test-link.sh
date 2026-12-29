#!/bin/bash
# Pass an empty test simulator, never a personal device.
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
sim="${1:?Pass a test iOS Simulator UDID}"
dest="platform=iOS Simulator,id=$sim"
xcrun simctl bootstatus "$sim" -b
if app=$(xcrun simctl get_app_container "$sim" com.galapand.personos.context app 2>/dev/null); then
  if [[ ! -d "$app/PlugIns/PersonOSWidget.appex" ]]; then
    echo "This simulator has another PersonOS installation. Use an empty test simulator." >&2
    exit 1
  fi
fi
mkdir -p .build
/bin/bash ../Scripts/prepare-hub.sh
xcodegen generate
xcodebuild -quiet -project PersonOS.xcodeproj -scheme PersonOS -destination "$dest" \
  -derivedDataPath .build/DerivedData build-for-testing
umask 077
products=.build/DerivedData/Build/Products
invitation=$(mktemp .build/pair.XXXXXX)
run="$products/link-$$.xctestrun"
mode="${2:-}"
if [[ "$mode" == "--full" ]]; then
  PERSONOS_ROUNDTRIP_FILE="$PWD/$invitation" ../Tests/run.sh --access &
else
  ../Tests/phone-link.sh --simulate > "$invitation" &
fi
fixture=$!
cleanup() {
  rm -f "$invitation" "$run"
  if [[ "$mode" != "--full" ]]; then kill "$fixture" >/dev/null 2>&1 || true; fi
  wait "$fixture" 2>/dev/null || true
}
trap cleanup EXIT
for n in {1..720}; do
  if [[ -s "$invitation" ]]; then break; fi
  kill -0 "$fixture" || exit 1
  sleep 0.25
done
python3 - "$products" "$invitation" "$run" "$mode" <<'PY'
import os
import pathlib
import plistlib
import sys

root, invitation, output = map(pathlib.Path, sys.argv[1:4])
run = max(root.glob("PersonOS_iphonesimulator*.xctestrun"), key=lambda p: p.stat().st_mtime)
spec = plistlib.loads(run.read_bytes())
code = invitation.read_text().strip()
if not code.startswith("personos-link:"):
    raise SystemExit("Test Mac did not create a pairing invitation")
spec["PersonOSTests"]["EnvironmentVariables"]["PERSONOS_TEST_LINK"] = code
if sys.argv[4] == "--full":
    spec["PersonOSTests"]["EnvironmentVariables"]["PERSONOS_FULL_LINK"] = "1"
    if "PERSONOS_TEST_OFFLINE_PORT" in os.environ:
        spec["PersonOSTests"]["EnvironmentVariables"]["PERSONOS_TEST_OFFLINE_PORT"] = os.environ["PERSONOS_TEST_OFFLINE_PORT"]
output.write_bytes(plistlib.dumps(spec))
PY
xcodebuild -xctestrun "$run" -destination "$dest" -parallel-testing-enabled NO test-without-building
if [[ "$mode" == "--full" ]]; then wait "$fixture"; fi
