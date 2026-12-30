#!/bin/bash
# Use a prepared extension, temporary manifests and the real bridge. Never touch browser profiles.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
browser="${1:-$PWD/.build/PersonOS.app/Contents/Resources/Browser}"
if [[ ! -f "$browser/manifest.json" ]]; then
    echo "Pass the prepared Browser directory or run Scripts/build.sh first." >&2
    exit 2
fi
mkdir -p .build
run=$(mktemp -d "$PWD/.build/browser-install.XXXXXXXX")
trap 'rm -rf "$run"' EXIT
args=(-swift-version 5 -j 4 -target "$(uname -m)-apple-macosx26.0")
xcrun swiftc "${args[@]}" -parse-as-library Mac/App/BrowserExtension.swift Tests/BrowserExtensionCheck.swift -o "$run/check"
export PERSONOS_HOME="$run/home" PERSONOS_BROWSER_STORE_ID=pppppppppppppppppppppppppppppppp
"$run/check" "$browser"

# Exercise the process boundary, including loose metadata next to an otherwise unconfigured helper.
mkdir -p "$run/Resources"
plutil -create xml1 "$run/Resources/Info.plist"
plutil -insert PersonOSBrowserStoreID -string "$PERSONOS_BROWSER_STORE_ID" "$run/Resources/Info.plist"
store=abcdefghijklmnopabcdefghijklmnop
plutil -create xml1 "$run/store.plist"
plutil -insert PersonOSBrowserStoreID -string "$store" "$run/store.plist"
check_origin() {
    local expected=$1 origin=$2 status=0
    "$run/PersonOSBridge" "$origin" </dev/null || status=$?
    if [[ "$status" -ne "$expected" ]]; then
        echo "Unexpected bridge exit $status for $origin, expected $expected" >&2
        exit 1
    fi
}
for build in local store; do
    bridge_args=("${args[@]}")
    expected=64
    if [[ "$build" == store ]]; then
        bridge_args+=(-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$run/store.plist")
        expected=0
    fi
    xcrun swiftc "${bridge_args[@]}" Mac/Shared/*.swift Link/ContextTags.swift Mac/App/BrowserExtension.swift Mac/Host/*.swift \
        -o "$run/PersonOSBridge"
    check_origin 0 chrome-extension://fmiijgjgdlcnhfclofbhpmamhhjegbdn/
    check_origin "$expected" "chrome-extension://$store/"
    check_origin 64 "chrome-extension://$PERSONOS_BROWSER_STORE_ID/"
    check_origin 64 "chrome-extension://$store/suffix"
    check_origin 64 "https://$store/"
    check_origin 64 "chrome-extension://*/"
    check_origin 64 ""
done
echo "PASS  Real native bridge origin allowlist with and without an embedded store ID"
