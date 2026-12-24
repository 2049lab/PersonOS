#!/bin/bash
# Run from any working directory. No installed app, permissions or services required.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
mkdir -p .build
run=$(mktemp -d "$PWD/.build/smoke.XXXXXXXX")
trap 'if [[ "$run" == "$PWD"/.build/smoke.???????? ]]; then /usr/bin/find "$run" -depth -delete; fi' EXIT
if [[ "${1:-}" == --cloud ]]; then
    PERSONOS_SAYVER_HOST=sayver.example.invalid Scripts/prepare-pico.sh "$run/Contents"
    "$run/Contents/Helpers/pico-node" Tests/CloudConnectors.mjs "$run/Contents/Resources"
    exit
fi
if [[ "${1:-}" == --pico ]]; then
    PERSONOS_SAYVER_HOST=sayver.example.invalid Scripts/prepare-pico.sh "$run/Contents"
    "$run/Contents/Helpers/pico-node" Tests/PicoEvents.mjs
    "$run/Contents/Helpers/pico-node" Tests/PicoLimits.mjs
    "$run/Contents/Helpers/pico-node" Tests/Investigation.mjs
    "$run/Contents/Helpers/pico-node" Tests/FolderAgent.mjs "$run/Contents"
    "$run/Contents/Helpers/pico-node" Tests/HarnessModels.mjs "$run/port" &
    gateway=$!
    trap 'kill "$gateway" 2>/dev/null || true; wait "$gateway" 2>/dev/null || true; /usr/bin/find "$run" -depth -delete' EXIT
    for i in {1..100}; do [[ -s "$run/port" ]] && break; sleep 0.05; done
    export PICO_TEST_PORT=$(cat "$run/port")
fi
if [[ "${1:-}" == --tabs || "${1:-}" == --lock ]]; then
    Scripts/prepare-chat.sh "$run"
    # Give the standalone test bundle an identifier so AppKit loads its asset catalog.
    plutil -create xml1 "$run/Resources/Info.plist"
    plutil -insert CFBundleIdentifier -string com.personos.tests.tabs "$run/Resources/Info.plist"
    xcrun actool --platform macosx --target-device mac --minimum-deployment-target 14.0 \
        --compile "$run/Resources" --output-format human-readable-text --warnings --errors "$PWD/Widgets/Brand.xcassets"
    test -s "$run/Resources/Assets.car"
    ditto Mac/Resources/AgentIcons "$run/Resources/AgentIcons"
    ditto Mac/Resources/HardwareIcons "$run/Resources/HardwareIcons"
    cp Mac/Resources/Pico.png "$run/Resources/"
fi
entry=Tests/LocalSmoke.swift
optimization=-Onone
if [[ "${1:-}" == --benchmark-search ]]; then
    entry=Tests/SearchRowsBenchmark.swift
    optimization=-O
else
    python3 Scripts/prepare-agentsview.py "$run"
    runtime="$HOME/Library/Application Support/PersonOS/Runtime"
    mkdir -p "$run/home/Library/Application Support/PersonOS" "$run/Resources/Kristal"
    ln -s "$runtime" "$run/home/Library/Application Support/PersonOS/Runtime"
    ditto Mac/Resources/CloudApps "$run/Resources/CloudApps"
    cp Mac/Kristal/{stories.py,decision_reviews.py,story_atlas.py,story_index.py,story_media.py,story_sources.py,bridge.py,knowledge.py,knowledge_libraries.py,knowledge_model.py,knowledge_legacy.py,archive.py,sync_defaults.json,sync_catalog.py,hi_sync.py,redoc_sync.py,wechat_reader.py,wechat_sync.py} "$run/Resources/Kristal/"
    # Bundled helpers make Foundation resolve the CLI's resources inside Contents.
    if [[ -d "$run/Contents/Resources" ]]; then
        ditto "$run/Resources/" "$run/Contents/Resources/"
    fi
fi
export HOME="$run/home" TMPDIR="$run/tmp/" CFFIXED_USER_HOME="$run/home"
export PERSONOS_HOME="$run/library" PERSONOS_MEDIA="$run/media" TZ=Asia/Shanghai
mkdir -p "$HOME" "$TMPDIR" "$run/modules" "$PERSONOS_HOME" "$PERSONOS_MEDIA"

# Compile the real app with only its executable entry point replaced.
if [[ "${1:-}" == --timem ]]; then
    "$runtime/timem-0.1.2/bin/python" -IB Tests/StoryMedia.py
    "$runtime/timem-0.1.2/bin/python" -IB Tests/StoryAtlas.py
    "$runtime/timem-0.1.2/bin/python" -IB Tests/DecisionReviews.py
    entry=Tests/TiMemSmoke.swift
fi
if [[ "${1:-}" == --lock ]]; then entry=Tests/AppLockCheck.swift; fi
if [[ "${1:-}" == --libraries ]]; then entry=Tests/KnowledgeLibraryCheck.swift; fi
if [[ "${1:-}" == --access ]]; then entry=Tests/AccessCheck.swift; fi
if [[ "${1:-}" == --trust ]]; then entry=Tests/TrustCheck.swift; fi
if [[ "${1:-}" == --tags ]]; then entry=Tests/TagChanges.swift; fi
if [[ "${1:-}" == --tabs ]]; then entry=Tests/TabHitTests.swift; fi
sources=(Mac/Shared/*.swift Mac/Insights/*.swift Mac/Access/*.swift Link/*.swift Cloud/*.swift AppleSync/*.swift Widgets/WidgetBridge.swift "$entry")
if [[ "$entry" == Tests/LocalSmoke.swift ]]; then sources+=(Tests/InsightCheck.swift Tests/ChronologyCheck.swift Tests/PersonalContextCheck.swift); fi
for source in Mac/App/*.swift; do
    if [[ "$source" == Mac/App/Lifecycle.swift ]]; then
        sed 's/^@main //' "$source" > "$run/Lifecycle.swift"
        sources+=("$run/Lifecycle.swift")
    else
        sources+=("$source")
    fi
done
xcrun --sdk macosx swiftc "$optimization" -swift-version 5 -j 6 -framework AVKit -framework Photos -framework PhotosUI -parse-as-library -module-cache-path "$run/modules" \
    -target "$(uname -m)-apple-macosx26.0" "${sources[@]}" -o "$run/smoke"
"$run/smoke"
