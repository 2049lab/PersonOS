#!/bin/bash
# Default builds are local ad-hoc previews. Only --notarize submits a DMG to Apple.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out="$PWD/.build/releases"
suffix=""
guide=docs/install-mac.txt

usage() {
    echo "Usage: Scripts/dmg.sh [--notarize | --resume notary.XXXXXXXX]" >&2
    exit 2
}

release_image() {
    local image="$1" name="${1##*/}"
    (cd "$(dirname "$image")" && shasum -a 256 "$name" > "$name.sha256" && shasum -a 256 -c "$name.sha256")
    mv "$image" "$image.sha256" "$out/"
    echo "$out/$name"
}

verify_contents() (
    local mount
    mount=$(mktemp -d "$out/mount.XXXXXXXX")
    hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mount" "$1"
    trap 'hdiutil detach -quiet "$mount" && rmdir "$mount"' EXIT
    codesign --verify --strict --deep "$requirement" "$mount/PersonOS.app"
    spctl --assess --type execute --verbose "$mount/PersonOS.app"
)

finish_notarization() {
    local job="$1" id image status
    local images=("$job"/PersonOS-*-signed.dmg)
    [[ ${#images[@]} == 1 && -f "${images[0]}" && ! -L "${images[0]}" ]] || usage
    image="${images[0]}"
    codesign --verify --strict "$requirement" "$image"
    id=$(plutil -extract id raw "$job/submission.json")
    echo "Apple submission $id. To resume: Scripts/dmg.sh --resume ${job##*/}"
    xcrun notarytool wait "$id" --keychain-profile "$profile" --timeout 30m --output-format json > "$job/status.json"
    status=$(plutil -extract status raw "$job/status.json")
    if [[ "$status" != Accepted ]]; then
        echo "Apple returned $status. Inspect the notary log for $id." >&2
        exit 1
    fi
    if ! xcrun stapler validate "$image" >/dev/null 2>&1; then
        xcrun stapler staple "$image"
    fi
    xcrun stapler validate "$image"
    hdiutil verify -quiet "$image"
    codesign --verify --strict "$requirement" "$image"
    spctl --assess --type open --context context:primary-signature --verbose "$image"
    verify_contents "$image"
    release_image "$image"
}

case "$#:${1:-}" in
    0:) ;;
    1:--notarize|2:--resume)
        if [[ $1 == --resume ]]; then
            [[ $2 =~ ^notary\.[[:alnum:]]{8}$ && -d "$out/$2" && ! -L "$out/$2" ]] || usage
        fi
        if [[ $1 == --notarize ]]; then
            revision=$(python3.11 -IB Scripts/public_build.py)
        fi
        profile="${PERSONOS_NOTARY_PROFILE:?Set PERSONOS_NOTARY_PROFILE to a notarytool keychain profile}"
        identity=$(python3 -IB Scripts/sign-developer-id.py --resolve-identity \
            --identity "${PERSONOS_DEVELOPER_ID:?Set PERSONOS_DEVELOPER_ID to a Developer ID Application certificate}")
        requirement="-R=anchor apple generic and certificate leaf = H\"$identity\""
        xcrun --find stapler >/dev/null
        xcrun notarytool history --keychain-profile "$profile" --output-format json >/dev/null
        if [[ $1 == --resume ]]; then
            finish_notarization "$out/$2"
            exit 0
        fi
        suffix="-signed"
        guide=docs/install-mac-signed.txt
        ;;
    *) usage ;;
esac

bash AppleSync/Tests/run.sh
mkdir -p "$out"
work=$(mktemp -d "$out/stage.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
export PERSONOS_STAGING_DIR="$work/volume" PERSONOS_DISTRIBUTION=1 DEBUG=0
mkdir "$PERSONOS_STAGING_DIR"
Scripts/build.sh
app="$PERSONOS_STAGING_DIR/PersonOS.app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
build=$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")
name="PersonOS-$version-$build-macOS-$(uname -m)$suffix.dmg"
if [[ -n "$suffix" ]]; then
    python3.11 -IB Scripts/public_build.py "$revision"
    python3 -IB Scripts/sign-developer-id.py "$app" --identity "$identity"
fi
codesign --verify --strict --deep "$app"
python3 -IB Tests/release.py "$app"
ln -s /Applications "$PERSONOS_STAGING_DIR/Applications"
cp "$guide" "$PERSONOS_STAGING_DIR/安装说明.txt"
cp LICENSE "$PERSONOS_STAGING_DIR/LICENSE.txt"
hdiutil create -quiet -fs HFS+ -format UDZO -volname "PersonOS $version" \
    -srcfolder "$PERSONOS_STAGING_DIR" "$work/$name"
hdiutil verify -quiet "$work/$name"
if [[ -z "$suffix" ]]; then
    release_image "$work/$name"
    exit 0
fi

# Keep Apple's submission receipt and the exact uploaded bytes across timeouts.
codesign --timestamp --sign "$identity" "$work/$name"
codesign --verify --strict "$requirement" "$work/$name"
job=$(mktemp -d "$out/notary.XXXXXXXX")
mv "$work/$name" "$job/"
echo "Notarization directory: $job"
xcrun notarytool submit "$job/$name" --keychain-profile "$profile" --no-wait \
    --output-format json > "$job/submission.json"
finish_notarization "$job"
