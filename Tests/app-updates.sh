#!/bin/bash
# Use an isolated command-line test bundle. Never launch PersonOS, check the live feed or install anything.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build
run=$(mktemp -d "$PWD/.build/update-tests.XXXXXXXX")
trap 'rm -rf "$run"' EXIT
export HOME="$run/home" CFFIXED_USER_HOME="$run/home" TMPDIR="$run/tmp/" PERSONOS_SIGN_IDENTITY=-
export PERSONOS_STAGING_DIR="$run/staging space"
unset PERSONOS_UPDATE_CHANNEL PERSONOS_UPDATE_PUBLIC_KEY PERSONOS_HOME PERSONOS_DISTRIBUTION
app="$PERSONOS_STAGING_DIR/PersonOS.app"
info="$app/Contents/Info.plist"
binary="$app/Contents/MacOS/PersonOSUpdateCheck"
framework="$app/Contents/Frameworks/Sparkle.framework"
mkdir -p "$HOME" "$TMPDIR" "$app/Contents/"{MacOS,Resources}
args=(-swift-version 5 -warnings-as-errors -module-cache-path .build/modules -parse-as-library
      Mac/App/AppUpdatePolicy.swift Mac/App/AppUpdates.swift Tests/CheckFailure.swift Tests/AppUpdateTests.swift -o "$binary")

reset_info() {
    cp Mac/Info.plist "$info"
    for field in CFBundleExecutable CFBundleName CFBundleDisplayName; do
        plutil -replace "$field" -string PersonOSUpdateCheck "$info"
    done
    plutil -remove CFBundleURLTypes "$info" 2>/dev/null || true
    plutil -replace CFBundleIdentifier -string "org.example.updates.$(uuidgen)" "$info"
}
run_test() {
    codesign --force --timestamp=none --sign - "$app"
    codesign --verify --deep --strict "$app"
    HOMEBREW_PREFIX="$run/brew-$1" /usr/bin/sandbox-exec -p '(version 1) (allow default) (deny network*)' "$binary" "$1"
}

reset_info
if PERSONOS_DISTRIBUTION=1 PERSONOS_UPDATE_CHANNEL=preview bash Scripts/sparkle.sh embed "$app"; then exit 1; fi
key=$(python3 -IB -c 'import base64; print(base64.b64encode(bytes(range(32))).decode())')
export PERSONOS_UPDATE_PUBLIC_KEY="$key"
if PERSONOS_UPDATE_CHANNEL=other bash Scripts/sparkle.sh embed "$app"; then exit 1; fi
if PERSONOS_UPDATE_PUBLIC_KEY=invalid bash Scripts/sparkle.sh embed "$app"; then exit 1; fi

for channel in stable preview; do
    reset_info
    sdk=$(PERSONOS_UPDATE_CHANNEL="$channel" bash Scripts/sparkle.sh embed "$app")
    [[ -d "$framework" && -s "$app/Contents/Resources/Sparkle-LICENSE.txt" ]]
    [[ $(plutil -extract SUPublicEDKey raw "$info") == "$key" ]]
    [[ $(plutil -extract SUDefaultsDomain raw "$info") == "com.personos.local.updates.$channel" ]]
    [[ $(plutil -extract SUSignedFeedFailureExpirationInterval raw "$info") == 0 ]]
    for field in SUEnableAutomaticChecks SUShowReleaseNotes SUVerifyUpdateBeforeExtraction \
        SURequireSignedFeed SURequireFeedBundleIdentifier; do
        [[ $(plutil -extract "$field" raw "$info") == true ]]
    done
    for field in SUAllowsAutomaticUpdates SUAutomaticallyUpdate SUEnableSystemProfiling SUAllowsKeyRotationBeforeExtraction; do
        [[ $(plutil -extract "$field" raw "$info") == false ]]
    done
    # Test starting the real updater without starting a network session or using the app's defaults.
    plutil -replace SUDefaultsDomain -string "org.example.updates.$(uuidgen)" "$info"
    plutil -replace SUEnableAutomaticChecks -bool false "$info"
    xcrun swiftc "${args[@]}" -D PERSONOS_SPARKLE -F "$sdk" -framework Sparkle \
        -Xlinker -rpath -Xlinker @executable_path/../Frameworks
    bash Scripts/sparkle.sh sign "$app"
    [[ ! -e "$framework/XPCServices" && ! -e "$framework/Headers" ]]
    run_test "$channel"
done

run_test brew
PERSONOS_HOME="$run/empty" run_test isolated
plutil -replace SUFeedURL -string 'https://example.invalid/other.xml' "$info"
run_test invalid

unset PERSONOS_UPDATE_PUBLIC_KEY
reset_info
[[ -z $(bash Scripts/sparkle.sh embed "$app") && ! -e "$framework" && ! -e "$app/Contents/Resources/Sparkle-LICENSE.txt" ]]
xcrun swiftc "${args[@]}"
run_test local

# Exercise the checksum error without touching the real cache or downloading another archive.
mkdir -p "$run/corrupt/Scripts" "$run/corrupt/.build/sparkle"
cp Scripts/sparkle.sh "$run/corrupt/Scripts/"
printf 'wrong archive' > "$run/corrupt/.build/sparkle/Sparkle-2.11.2.zip"
if bash "$run/corrupt/Scripts/sparkle.sh" tools 2>"$run/error"; then exit 1; fi
grep -q 'SHA-256 mismatch' "$run/error"
