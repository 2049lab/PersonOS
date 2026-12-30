#!/bin/bash
# Keep authorized evidence current while the Mac app is closed.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
support="$HOME/Library/Application Support/PersonOS"
resources="$HOME/Applications/PersonOS.app/Contents/Resources"
python="$support/Runtime/kristal-0.2.3/bin/python"
if [[ -x "$resources/Runtime/Archive/bin/python3.11" ]]; then python="$resources/Runtime/Archive/bin/python3.11"; fi
worker="$resources/Kristal/original_search.py"
[[ -x "$python" && -f "$worker" ]] || {
    echo 'Install the Mac app with Kristal retrieval before scheduling updates.' >&2
    exit 1
}
source Scripts/retrieval-runtime.sh
check_retrieval_runtime "$python" "$resources/Kristal"
bash Scripts/install-embeddings.sh "$python" "$resources/Kristal"
label=com.personos.kristal-retrieval
domain="gui/$(id -u)"
mkdir -p "$HOME/Library/LaunchAgents"
plist="$HOME/Library/LaunchAgents/$label.plist"
next=$(mktemp "$HOME/Library/LaunchAgents/.$label.XXXXXXXX")
trap 'rm -f "$next"' EXIT
"$python" -IB - "$next" "$label" "$worker" "$python" <<'PY'
from pathlib import Path
import sys
import plistlib
path, label, worker, exe = sys.argv[1:]
Path(path).write_bytes(plistlib.dumps(dict(
    Label=label, ProgramArguments=[exe, "-IB", worker, "--sync"],
    WorkingDirectory=str(Path(worker).parent), RunAtLoad=True, StartInterval=120,
    LowPriorityIO=True, Nice=10, ProcessType="Background", Umask=0o077)))
PY
plutil -lint "$next"
if launchctl print "$domain/$label" >/dev/null 2>&1; then
    if cmp -s "$next" "$plist"; then exit 0; fi
    launchctl bootout "$domain/$label"
fi
mv -f "$next" "$plist"
launchctl bootstrap "$domain" "$plist"
