#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--app-only" ) ]]; then
  echo 'Usage: Scripts/install.sh [--app-only]' >&2
  exit 2
fi
source_app="$PWD/.build/PersonOS.app"
destination="$HOME/Applications/PersonOS.app"
support="$HOME/Library/Application Support/PersonOS"
mkdir -p "$HOME/Applications" "$support"
umask 077
codesign --verify --strict --deep "$source_app"
/bin/bash Widgets/verify-entry.sh "$source_app/Contents/PlugIns/PersonOSWidget.appex/Contents/MacOS/PersonOSWidget"
if [[ -e "$destination" ]] && [[ "$(plutil -extract CFBundleIdentifier raw "$destination/Contents/Info.plist")" != "com.personos.local" ]]; then
  echo 'A different app already occupies the install location.' >&2; exit 1
fi
if ps -ax -o comm= | grep -Fx "$destination/Contents/MacOS/PersonOS" >/dev/null; then
  echo "Quit PersonOS to update." >&2; exit 1
fi
stage=$(mktemp -d "$HOME/Applications/.personos.XXXXXXXX")
ditto "$source_app" "$stage/PersonOS.app"
codesign --verify --deep --strict "$stage/PersonOS.app"
if [[ -e "$destination" ]]; then mv "$destination" "$stage/previous.app";fi
if ! mv "$stage/PersonOS.app" "$destination"; then
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$destination";fi
    exit 1
fi
if [[ -d "$stage/previous.app" ]];then mv "$stage/previous.app" "$PWD/.build/previous-$(date +%s).bundle";fi
rmdir "$stage"
if [[ "${1:-}" != "--app-only" ]]; then
mkdir -p "$support/Browser"
ditto "$source_app/Contents/Resources/Browser" "$support/Browser"
python3 - "$destination/Contents/Helpers/PersonOSBridge" <<'PY'
from pathlib import Path
import sys, os, json, plistlib, re
config = dict(name="com.personos.local", description="PersonOS for Mac", path=sys.argv[1],type="stdio",
              allowed_origins=["chrome-extension://fmiijgjgdlcnhfclofbhpmamhhjegbdn/"])
info = plistlib.loads((Path(sys.argv[1]).parents[1] / "Info.plist").read_bytes())
store_id = info.get("PersonOSBrowserStoreID")
if store_id is not None:
    if not isinstance(store_id, str) or not re.fullmatch("[a-p]{32}", store_id):
        raise RuntimeError("Invalid Chrome Web Store item ID")
    origin = f"chrome-extension://{store_id}/"
    if origin not in config['allowed_origins']:
        config['allowed_origins'].append(origin)
for app in ("Google/Chrome","Dia/User Data"):
    dest=Path.home()/"Library/Application Support"/app/"NativeMessagingHosts"
    dest.mkdir(parents=True,exist_ok=True)
    manifest=dest/'com.personos.local.json'
    if manifest.exists() and json.loads(manifest.read_text())['path']!=sys.argv[1]:
        raise RuntimeError('Conflicting native messaging host')
    temp=dest/f'.personos.{os.getpid()}.tmp'
    temp.write_text(json.dumps(config,indent=2))
    temp.replace(manifest)
PY
fi
# ditto preserves the original directory date, even when a new icon was packaged.
touch "$destination"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$destination"
pluginkit -a "$destination/Contents/PlugIns/PersonOSWidget.appex"
echo "$destination"
