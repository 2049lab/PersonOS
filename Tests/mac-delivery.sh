#!/bin/bash
# Run the same isolated cross-device and update gates on one frozen checkout.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
if [[ $# != 1 || ! -x "$1/Contents/Resources/Runtime/Archive/bin/python3.11" ]]; then
    echo "Usage: Tests/mac-delivery.sh /absolute/path/to/staged/PersonOS.app" >&2
    exit 2
fi
app=$(cd "$1" && pwd -P)
runtime="$app/Contents/Resources/Runtime/Archive"
revision=$(git rev-parse HEAD)
verify_checkout() {
    if [[ $(git rev-parse HEAD) != "$revision" || -n $(git status --porcelain --ignore-submodules=none) ]]; then
        echo "Use an unchanged, clean checkout throughout this test." >&2
        exit 1
    fi
}
verify_checkout
python3 -IB -c 'import fastapi, uvicorn' || {
    echo 'Activate a Python environment with Relay/requirements.txt.' >&2
    exit 2
}
codesign --verify --strict --deep "$app"
python3.11 -IB Scripts/sign-developer-id.py --dry-run "$app"
python3.11 -IB Tests/release.py "$app"
export PERSONOS_TEST_SPARKLE_BIN
PERSONOS_TEST_SPARKLE_BIN=$(bash Scripts/sparkle.sh tools)
for test in developer_id release_assets appcast delivery; do
    python3.11 -IB "Tests/test_$test.py"
done
for test in mac-localizations app-updates update-signal browser-extension node-login recovery worker-recovery sync-status; do
    bash "Tests/$test.sh"
done
if [[ ${PERSONOS_TEST_REPLACEMENT:-0} == 1 ]]; then
    python3.11 -IB Tests/update_rehearsal.py
fi
bash Tests/private-network.sh --gateway
bash Tests/personal-host-clips.sh "$runtime"
bash Tests/node-clips.sh "$runtime"
bash Tests/run.sh --host-sources
bash Tests/photo-link.sh
PERSONOS_TEST_RUNTIME="$runtime" bash Tests/media-evidence.sh
verify_checkout
echo "PASS · local delivery checks ($revision). Physical-device tests are separate."
