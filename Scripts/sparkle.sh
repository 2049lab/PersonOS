#!/bin/bash
# Print a verified tool directory, or stage Sparkle and print the SDK search path for swiftc.
set -euo pipefail
cd "$(dirname "$0")/.."

# https://github.com/sparkle-project/Sparkle/blob/2.11.2/Package.swift
version=2.11.2
checksum=0510ce38ba0f7404ea1898c90eb6126990f995fca74e6d0e6145651e5896fa68
url="https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-for-Swift-Package-Manager.zip"
cache="$PWD/.build/sparkle"
archive="$cache/Sparkle-$version.zip"
key=${PERSONOS_UPDATE_PUBLIC_KEY:-}
channel=${PERSONOS_UPDATE_CHANNEL-stable}

sign_framework() {
    local part target
    # The Mac host is unsandboxed. Drop the unused services and build-only files before signing.
    for part in Headers PrivateHeaders Modules XPCServices; do
        rm -rf "$framework/$part" "$framework/Versions/B/$part"
    done
    # sign-developer-id.py repeats this order with the distribution identity and timestamps.
    for target in "$framework/Versions/B/Autoupdate" "$framework/Versions/B/Updater.app" "$framework"; do
        /usr/bin/codesign --force --options runtime --timestamp=none --sign "${PERSONOS_SIGN_IDENTITY:--}" "$target"
    done
    /usr/bin/codesign --verify --strict --deep "$framework"
}

case "${1:-}:$#" in
    tools:1) ;;
    embed:2|sign:2)
        app=$2
        if [[ "$app" != "$PWD/.build/PersonOS.app" && "$app" != "${PERSONOS_STAGING_DIR:-}/PersonOS.app" ]] ||
           [[ "$app" != /*/PersonOS.app || -L "$app" || -L "$app/Contents" || -L "$app/Contents/Frameworks" ]]; then
            echo "Expected a staged PersonOS.app from Scripts/build.sh." >&2
            exit 1
        fi
        info="$app/Contents/Info.plist"
        framework="$app/Contents/Frameworks/Sparkle.framework"
        license="$app/Contents/Resources/Sparkle-LICENSE.txt"
        [[ -f "$info" && ! -L "$info" && ! -L "$app/Contents/Resources" ]]
        if [[ $1 == sign ]]; then
            [[ -d "$framework" && ! -L "$framework" && ! -L "$framework/Versions" && ! -L "$framework/Versions/B" ]]
            sign_framework
            exit 0
        fi
        # build.sh always starts with a fresh Info.plist. A local rebuild can change modes.
        rm -rf "$framework"
        rm -f "$license"
        if [[ -z "$key" ]]; then
            if [[ ${PERSONOS_DISTRIBUTION:-0} == 1 && -n "${PERSONOS_UPDATE_CHANNEL:-}" ]]; then
                echo "Set PERSONOS_UPDATE_PUBLIC_KEY for a distribution update channel." >&2
                exit 1
            fi
            exit 0
        fi
        case "$channel" in
            stable|preview) ;;
            *) echo "PERSONOS_UPDATE_CHANNEL must be stable or preview." >&2; exit 1 ;;
        esac
        python3 -IB - <<'PY'
import base64, os
key = os.environ["PERSONOS_UPDATE_PUBLIC_KEY"]
try:
    data = base64.b64decode(key, validate=True)
except ValueError:
    data = b""
if len(data) != 32 or not any(data) or base64.b64encode(data).decode() != key:
    raise SystemExit("Expected the Sparkle EdDSA public key in PERSONOS_UPDATE_PUBLIC_KEY.")
PY
        ;;
    *) echo "Usage: bash Scripts/sparkle.sh tools | {embed|sign} /path/to/staged/PersonOS.app" >&2; exit 2 ;;
esac

mkdir -p "$cache"
work=$(mktemp -d "$cache/fetch.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
if [[ ! -f "$archive" ]]; then
    curl --disable --proto '=https' --fail --location --silent --show-error --retry 2 \
        --connect-timeout 15 --max-time 180 --output "$work/archive.zip" "$url"
    mv "$work/archive.zip" "$archive"
fi
if [[ "$(shasum -a 256 "$archive" | cut -d' ' -f1)" != "$checksum" ]]; then
    echo "Sparkle $version SHA-256 mismatch. Remove .build/sparkle/Sparkle-$version.zip and retry." >&2
    exit 1
fi
# Never reuse a previously unpacked tool or framework as trusted build input.
ditto -x -k "$archive" "$work/sdk"
if [[ $1 == tools ]]; then
    tools=$(mktemp -d "$cache/tools-$version.XXXXXXXX")
    mv "$work/sdk/bin" "$tools/bin"
    echo "$tools/bin"
    exit 0
fi

# Compile against this build's own copy. Concurrent tests must not replace an in-use SDK.
mkdir -p "$app/Contents/Frameworks"
mv "$work/sdk/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$framework"
cp "$work/sdk/LICENSE" "$license"

plutil -insert PersonOSUpdateChannel -string "$channel" "$info"
plutil -insert SUFeedURL -string "https://raw.githubusercontent.com/2049lab/PersonOS/main/updates/$channel.xml" "$info"
plutil -insert SUPublicEDKey -string "$key" "$info"
plutil -insert SUDefaultsDomain -string "com.personos.local.updates.$channel" "$info"
plutil -insert SUScheduledCheckInterval -integer 3600 "$info"
plutil -insert SUSignedFeedFailureExpirationInterval -integer 0 "$info"
for field in SUEnableAutomaticChecks SUShowReleaseNotes SUVerifyUpdateBeforeExtraction \
    SURequireSignedFeed SURequireFeedBundleIdentifier; do
    plutil -insert "$field" -bool true "$info"
done
for field in SUAllowsAutomaticUpdates SUAutomaticallyUpdate SUEnableSystemProfiling SUAllowsKeyRotationBeforeExtraction; do
    plutil -insert "$field" -bool false "$info"
done
echo "$app/Contents/Frameworks"
