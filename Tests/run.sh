#!/bin/bash
# Run from any working directory. No installed app, permissions or services required.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
if [[ "${1:-}" == --connected ]]; then exec Tests/connected.sh; fi
if [[ $# == 0 ]]; then Tests/connected.sh; fi
source Scripts/hub-sources.sh
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
mkdir -p .build
build="$PWD/.build"
# Foundation shortens these macOS aliases when validating an existing file.
# Use the same name for the executable and its disposable data from the start.
case "$build" in
    /private/tmp/*|/private/var/*)
        if [[ "$build" -ef "${build#/private}" ]]; then build="${build#/private}"; fi ;;
esac
run=$(mktemp -d "$build/smoke.XXXXXXXX")
trap 'if [[ "$run" == "$build"/smoke.???????? ]]; then /usr/bin/find "$run" -depth -delete; fi' EXIT
if [[ "${1:-}" == --media ]]; then
    xcrun swiftc -swift-version 5 -O -parse-as-library Mac/App/OriginalTime.swift Mac/App/MediaThumbnail.swift \
        Tests/MediaPerformanceCheck.swift -o "$run/media-check"
    "$run/media-check"
    exit
fi
if [[ "${1:-}" == --cloud ]]; then
    PERSONOS_SAYVER_HOST=sayver.example.invalid Scripts/prepare-pico.sh "$run/Contents"
    xcrun swiftc -swift-version 5 -parse-as-library Mac/App/HubGoogleLogin.swift Tests/GoogleLoginCheck.swift -o "$run/google-login"
    "$run/google-login"
    xcrun swiftc -swift-version 5 -parse-as-library Mac/App/HubJoplinLogin.swift Tests/JoplinLoginCheck.swift -o "$run/joplin-login"
    "$run/joplin-login"
    "$run/Contents/Helpers/pico-node" Tests/TrelloCards.mjs
    "$run/Contents/Helpers/pico-node" Tests/TrelloLogin.mjs "$run/Contents/Resources"
    "$run/Contents/Helpers/pico-node" Hub/connectors/cloud-apps/tests/CloudConnectors.mjs "$run/Contents/Resources"
    exit
fi
if [[ "${1:-}" == --pico ]]; then
    PERSONOS_SAYVER_HOST=sayver.example.invalid Scripts/prepare-pico.sh "$run/Contents"
    "$run/Contents/Helpers/pico-node" Tests/PicoEvents.mjs
    "$run/Contents/Helpers/pico-node" Tests/PicoLimits.mjs
    "$run/Contents/Helpers/pico-node" Tests/Investigation.mjs
    "$run/Contents/Helpers/pico-node" Tests/FolderAgent.mjs "$run/Contents"
    "$run/Contents/Helpers/pico-node" Tests/PicoHarness.mjs "$run/Contents"
    "$run/Contents/Helpers/pico-node" Tests/HarnessModels.mjs "$run/port" &
    gateway=$!
    trap 'kill "$gateway" 2>/dev/null || true; wait "$gateway" 2>/dev/null || true; /usr/bin/find "$run" -depth -delete' EXIT
    for i in {1..100}; do [[ -s "$run/port" ]] && break; sleep 0.05; done
    export PICO_TEST_PORT=$(cat "$run/port")
fi
if [[ "${1:-}" == --tabs || "${1:-}" == --audit-navigation || "${1:-}" == --lock || "${1:-}" == --benchmark-unlock ]]; then
    Scripts/prepare-chat.sh "$run"
    # Give the standalone test bundle an identifier so AppKit loads its asset catalog.
    plutil -create xml1 "$run/Resources/Info.plist"
    plutil -insert CFBundleIdentifier -string com.personos.tests.tabs "$run/Resources/Info.plist"
    xcrun actool --platform macosx --target-device mac --minimum-deployment-target 14.0 \
        --compile "$run/Resources" --output-format human-readable-text --warnings --errors "$PWD/Widgets/Brand.xcassets"
    test -s "$run/Resources/Assets.car"
    ditto Hub/connectors/agent-sessions/icons "$run/Resources/AgentIcons"
    cp Mac/Resources/Pico.png Mac/Resources/PersonOS.icns "$run/Resources/"
fi
entry=Tests/LocalSmoke.swift
if [[ "${1:-}" == --imports ]]; then
    xcrun swiftc -swift-version 5 -parse-as-library "${import_formats[@]}" Hub/connectors/file-import/tests/ImportFormatCheck.swift -o "$run/formats"
    "$run/formats"
    xcrun swiftc -swift-version 5 -parse-as-library Hub/connectors/local-folder/mac/FolderConnectorFiles.swift Mac/App/SyncBacklog.swift Mac/App/FolderConnector.swift Tests/FolderConnectorCheck.swift -o "$run/folders"
    "$run/folders"
    xcrun swiftc -swift-version 5 -parse-as-library Mac/Shared/*.swift Link/ContextTags.swift Hub/connectors/weflow/mac/WeChatImport.swift Tests/WeChatImportCheck.swift -o "$run/wechat"
    "$run/wechat"
fi
optimization=-Onone
if [[ "${1:-}" == --benchmark-search ]]; then
    entry=Tests/SearchRowsBenchmark.swift
    optimization=-O
elif [[ "${1:-}" == --host-sources ]]; then
    # Only the archive adapter is used. Keep the worker and test data entirely
    # under the checkout, without an installed runtime or agent log readers.
    entry=Tests/PersonalHostSourcesCheck.swift
    runtime="$build/source-test-runtime"
    if [[ ! -x "$runtime/bin/python3.11" ]] || ! cmp -s Mac/Kristal/requirements.txt "$runtime/requirements.txt"; then
        python3.11 -I -m venv "$runtime"
        "$runtime/bin/python3.11" -IB -m pip --isolated install --no-cache-dir --disable-pip-version-check \
            --only-binary=:all: -r Mac/Kristal/requirements.txt
        cp Mac/Kristal/requirements.txt "$runtime/"
    fi
    mkdir -p "$run/Resources/Runtime" "$run/Resources/Kristal"
    ln -s "$runtime" "$run/Resources/Runtime/Archive"
    cp Mac/Kristal/archive.py "$run/Resources/Kristal/"
else
    python3 Hub/connectors/agent-sessions/build.py "$run"
    mkdir -p "$run/home/Library/Application Support/PersonOS" "$run/Resources/Kristal"
    runtime="$run/home/Library/Application Support/PersonOS/Runtime"
    source Scripts/retrieval-runtime.sh
    prepare_retrieval_runtime "$build/retrieval-tests"
    mkdir "$runtime"
    ln -s "$build/retrieval-tests" "$runtime/kristal-0.2.3"
    ditto Hub/connectors/cloud-apps/resources "$run/Resources/CloudApps"
    /bin/bash Scripts/prepare-library.sh "$run/Resources/Kristal"
    /bin/bash Scripts/prepare-private-hub.sh "$run/Resources/Kristal" --test-fixtures
    if [[ "${1:-}" == --access ]]; then
        cp Mac/Resources/PersonOS.icns Mac/Resources/Pico.png "$run/Resources/"
        ditto Hub/connectors/agent-sessions/icons "$run/Resources/AgentIcons"
    fi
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
    python="$runtime/kristal-0.2.3/bin/python"
    check_retrieval_runtime "$python" "$run/Resources/Kristal"
    /bin/bash Scripts/session_memory/prepare.sh "$run/worker"
    "$python" -IB "$run/worker/Scripts/session_memory/worker.py" --help >/dev/null
    /bin/bash Scripts/prepare-memory-production.sh "$runtime/production"
    Tests/retrieval.sh "$python"
    for check in test_kristal_timem_adapter test_sayver_options test_sayver_sync test_sayver_registration \
        test_sayver_search test_sayver_playback test_sayver_reconcile test_sayver_memory test_vertical_context \
        test_embedding_packaging test_memory_publication test_memory_decisions \
        test_memory_history StoryMedia test_story_authorship \
        test_story_evolution test_reflect_evidence test_context_stats test_local_reflection \
        test_reflection_worker test_story_references test_directions StoryAtlas DecisionReviews; do
        "$python" -IB "Tests/$check.py"
    done
    entry=Tests/TiMemSmoke.swift
fi
if [[ "${1:-}" == --benchmark-unlock ]]; then entry=Tests/UnlockBenchmark.swift; optimization=-O; fi
if [[ "${1:-}" == --lock ]]; then entry=Tests/AppLockCheck.swift; fi
if [[ "${1:-}" == --libraries ]]; then entry=Tests/KnowledgeLibraryCheck.swift; fi
if [[ "${1:-}" == --access ]]; then entry=Tests/AccessCheck.swift; fi
if [[ "${1:-}" == --audit-navigation ]]; then entry=Tests/AuditNavigationCheck.swift; fi
if [[ "${1:-}" == --review-shortlist ]]; then entry=Tests/ReviewShortlistCheck.swift; fi
if [[ "${1:-}" == --review-filters ]]; then entry=Tests/ReviewInboxCheck.swift; fi
if [[ "${1:-}" == --source-access ]]; then entry=Tests/SourceAccessCheck.swift; fi
if [[ "${1:-}" == --source-evidence ]]; then entry=Tests/SourceEvidenceCheck.swift; fi
if [[ "${1:-}" == --unified-search ]]; then entry=Tests/UnifiedSearchCheck.swift; fi
if [[ "${1:-}" == --timeline-startup ]]; then entry=Tests/TimelineStartupCheck.swift; fi
if [[ "${1:-}" == --verified-plugin ]]; then entry=Tests/VerifiedPluginCheck.swift; fi
if [[ "${1:-}" == --session-readings ]]; then entry=Tests/SessionReadingsCheck.swift; fi
if [[ "${1:-}" == --opencode-backfill ]]; then entry=Tests/OpenCodeBackfillCheck.swift; fi
if [[ "${1:-}" == --collector-extensions ]]; then entry=Tests/CollectorExtensions.swift; fi
if [[ "${1:-}" == --web-article ]]; then entry=Tests/WebArticleCheck.swift; fi
if [[ "${1:-}" == --personal-host ]]; then entry=Tests/PersonalHostCheck.swift; fi
if [[ "${1:-}" == --library-read ]]; then entry=Tests/PersonalHostLibraryCheck.swift; fi
if [[ "${1:-}" == --node-folders ]]; then entry=Tests/NodeFolderCheck.swift; fi
if [[ "${1:-}" == --trust ]]; then entry=Tests/TrustCheck.swift; fi
if [[ "${1:-}" == --tags ]]; then entry=Tests/TagChanges.swift; fi
if [[ "${1:-}" == --tabs ]]; then entry=Tests/TabHitTests.swift; fi
if [[ "${1:-}" == --imports ]]; then entry=Tests/ImportCenterCheck.swift; fi
sources=("${hub_sources[@]}" Mac/Shared/*.swift Mac/Insights/*.swift Mac/Access/*.swift Link/*.swift Cloud/*.swift AppleSync/*.swift Widgets/WidgetBridge.swift "$entry")
case "$entry" in
    Tests/SourceAccessCheck.swift|Tests/SourceEvidenceCheck.swift|Tests/UnifiedSearchCheck.swift)
        sources+=(Tests/SourceEvidenceFixtures.swift) ;;
esac
if [[ "$entry" == Tests/NodeFolderCheck.swift ]]; then sources+=(Mac/Node/NodePreferences.swift Mac/Node/NodeFolders.swift); fi
if [[ "$entry" == Tests/LocalSmoke.swift ]]; then
    sources+=(Tests/InsightCheck.swift Tests/ChronologyCheck.swift Tests/PersonalContextCheck.swift Tests/HubChecks.swift Tests/HubMailProgressChecks.swift Tests/LocalPickerCheck.swift Tests/CopilotSessionChoiceCheck.swift Tests/RepositoryAuthorsCheck.swift Tests/CollectorScopes.swift Tests/SyncBusyCheck.swift)
    python3 -IB Hub/scripts/package.py --output "$run/fixtures" weflow obsidian cursor
    "$runtime/kristal-0.2.3/bin/python" -IB Hub/tests/test_worker_contract.py --feeds "$run/fixtures/feeds"
fi
if [[ "$entry" == Tests/LocalSmoke.swift && -f "$run/Resources/Kristal/hi_sync.py" ]]; then
    sources+=(-D PERSONOS_INTERNAL_HUB "$PERSONOS_PRIVATE_HUB/Tests/HiConnection.swift")
    python3 -IB Hub/scripts/package.py --root "$PERSONOS_PRIVATE_HUB" --output "$run/fixtures" hi redoc
fi
for source in Mac/App/*.swift; do
    if [[ "$source" == Mac/App/Lifecycle.swift ]]; then
        sed 's/^@main //' "$source" > "$run/Lifecycle.swift"
        sources+=("$run/Lifecycle.swift")
    else
        sources+=("$source")
    fi
done
xcrun --sdk macosx swiftc "$optimization" -swift-version 5 -j "${PERSONOS_SWIFT_JOBS:-6}" -framework AVKit -framework Photos -framework PhotosUI -parse-as-library -module-cache-path "$run/modules" \
    -target "$(uname -m)-apple-macosx26.0" "${sources[@]}" -o "$run/smoke"
"$run/smoke"
