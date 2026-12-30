#!/bin/bash
# Standalone native registration checks. No installed app, profile, service or signing identity.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
mkdir -p .build
run=$(mktemp -d "$PWD/.build/browser-install.XXXXXXXX")
trap 'rm -rf "$run"' EXIT
export HOME="$run/home" CFFIXED_USER_HOME="$run/home" PERSONOS_HOME="$run/library" TMPDIR="$run/tmp/"
mkdir -p "$HOME" "$TMPDIR" "$run/Contents/Resources/Kristal" "$run/Contents/Helpers"
bash Scripts/prepare-market.sh "$run/Contents/Resources/Kristal"
browser="$run/Contents/Resources/Browser"
mkdir "$browser"
touch "$browser/visits.mjs"
python3 -IB Scripts/prepare-browser.py "$run/Contents"
test ! -e "$browser/visits.mjs"
# Fail closed on a wrong ZIP, preserving staged resources.
if PERSONOS_BROWSER_ZIP="$browser/manifest.json" python3 -IB Scripts/prepare-browser.py "$run/Contents" 2>"$run/error"; then
    exit 1
fi
grep -q 'Unexpected browser ZIP' "$run/error"
args=(-swift-version 5 -j 3 -module-cache-path "$PWD/.build/modules" -target "$(uname -m)-apple-macosx26.0")
xcrun swiftc "${args[@]}" -parse-as-library Mac/App/BrowserExtension.swift Tests/BrowserExtensionCheck.swift -o "$run/check"
"$run/check" "$browser"
xcrun swiftc "${args[@]}" -parse-as-library Mac/App/BrowserExtension.swift Scripts/RegisterBrowser.swift -o "$run/register"
host="$run/Contents/Helpers/PersonOSBridge"
xcrun swiftc "${args[@]}" Mac/Shared/*.swift Link/ContextTags.swift Mac/App/BrowserExtension.swift Mac/Host/*.swift -o "$host"
support="$HOME/Library/Application Support"
"$run/register" "$run" "$support"
export PERSONOS_BROWSER_STORE_ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
# Loose metadata and a runtime environment override may not add a third origin.
plutil -create xml1 "$run/Contents/Resources/Info.plist"
plutil -insert PersonOSBrowserStoreID -string "$PERSONOS_BROWSER_STORE_ID" "$run/Contents/Resources/Info.plist"
python3 -IB - "$support" "$host" <<'PY'
import json
from pathlib import Path
import subprocess
import sys

support, helper = map(Path, sys.argv[1:])
for profile in ("Google/Chrome", "Dia/User Data"):
    config = json.loads((support / profile / "NativeMessagingHosts/com.personos.local.json").read_bytes())
    assert config["path"] == str(helper)
    assert len(config["allowed_origins"]) == 2
    for origin in config["allowed_origins"]:
        subprocess.run([helper, origin], check=True, input=b"", timeout=5)
for origin in ["", "chrome-extension://" + "a" * 32 + "/", "chrome-extension://*/", origin + "suffix"]:
    assert subprocess.run([helper, origin], input=b"", timeout=5).returncode == 64
print("PASS  ZIP integrity, developer installer and compiled native host allowlist")
PY
