#!/bin/bash
# One suite per invocation. Every executable runs in a new synthetic library.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
if (( $# > 1 )); then echo "Choose one suite at a time" >&2; exit 2; fi
suite=${1:-}
case "$suite" in
    "") tests=(Tests/{LocalSmoke,InsightCheck,ChronologyCheck,PersonalContextCheck,SyncBusyCheck}.swift) ;;
    --pico) tests=(Tests/PicoProviderCheck.swift) ;;
    --cloud|--sayver) ;;  # No Swift executable.
    --welcome) tests=(Tests/WelcomeCheck.swift) ;;
    --welcome-probe) tests=(Tests/WelcomeProbeCheck.swift) ;;
    --welcome-agents) tests=(Tests/WelcomeAgentsCheck.swift) ;;
    --welcome-model) tests=(Tests/WelcomeModelCheck.swift) ;;
    --welcome-quick) tests=(Tests/WelcomeQuickCheck.swift) ;;
    --welcome-apps) tests=(Tests/WelcomeAppsCheck.swift) ;;
    --apple-calendar) tests=(Tests/AppleCalendarCheck.swift) ;;
    --lock) tests=(Tests/AppLockCheck.swift) ;;
    --tabs) tests=(Tests/TabHitTests.swift) ;;
    --timeline-startup) tests=(Tests/TimelineStartupCheck.swift) ;;
    --session-readings) tests=(Tests/SessionReadingsCheck.swift) ;;
    --session-organizer) tests=(Tests/SessionOrganizerCheck.swift) ;;
    --session-progress) tests=(Tests/SessionProgressCheck.swift) ;;
    --session-activity) tests=(Tests/SessionActivityCheck.swift) ;;
    --flow-evidence) tests=(Tests/SessionFlowEvidenceCheck.swift) ;;
    --session-flow-sources) tests=(Tests/SessionFlowSourcesCheck.swift) ;;
    --save-session-preview) tests=(Tests/SaveSessionPreviewCheck.swift) ;;
    --perspective-evolution) tests=(Tests/PerspectiveEvolutionCheck.swift) ;;
    --project-resolution) tests=(Tests/ProjectResolutionCheck.swift) ;;
    --agent-readings) tests=(Tests/AgentReadingCheck.swift) ;;
    --project-brief) tests=(Tests/ProjectBriefCheck.swift) ;;
    --project-decisions) tests=(Tests/ProjectDecisionCheck.swift) ;;
    --access) tests=(Tests/AccessCheck.swift) ;;
    --source-access) tests=(Tests/SourceEvidenceFixtures.swift Tests/SourceAccessCheck.swift) ;;
    --source-evidence) tests=(Tests/SourceEvidenceCheck.swift Tests/SourceEvidenceFixtures.swift) ;;
    --unified-search) tests=(Tests/UnifiedSearchCheck.swift Tests/SourceEvidenceFixtures.swift) ;;
    --trust) tests=(Tests/TrustCheck.swift) ;;
    --studio) tests=(Tests/StudioCheck.swift) ;;
    --library-read) tests=(Tests/StudioLibraryCheck.swift) ;;
    --libraries) tests=(Tests/KnowledgeLibraryCheck.swift) ;;
    --node-folders) tests=(Tests/NodeFolderCheck.swift Mac/Node/{NodePreferences,NodeFolders}.swift) ;;
    --tags) tests=(Tests/TagChanges.swift) ;;
    --imports) tests=(Tests/ImportCenterCheck.swift) ;;
    --timem) tests=(Tests/TiMemSmoke.swift) ;;
    --search) tests=(Tests/OriginalSearchCheck.swift) ;;
    --benchmark-search) tests=(Tests/SearchRowsBenchmark.swift) ;;
    *) echo "Unknown test suite: $suite" >&2; exit 2 ;;
esac

mkdir -p .build
run=$(mktemp -d "$PWD/.build/smoke.XXXXXXXX")
cleanup() {
    if [[ -n "${gateway:-}" ]]; then
        kill "$gateway" 2>/dev/null || true
        wait "$gateway" 2>/dev/null || true
    fi
    /usr/bin/find "$run" -depth -delete
}
gateway=
trap cleanup EXIT
if [[ "$suite" == --pico || "$suite" == --cloud ]]; then
    PERSONOS_SAYVER_HOST=sayver.example.invalid Scripts/prepare-pico.sh "$run/Contents"
    node="$run/Contents/Helpers/pico-node"
    if [[ "$suite" == --cloud ]]; then
        "$node" Tests/CloudConnectors.mjs "$run/Contents/Resources"
        exit
    fi
    "$node" Tests/PicoEvents.mjs
    "$node" Tests/PicoLimits.mjs
    "$node" Tests/Investigation.mjs
    "$node" Tests/FolderAgent.mjs "$run/Contents"
    "$node" Tests/PicoHarness.mjs "$run/Contents"
    "$node" Tests/HarnessModels.mjs "$run/port" &
    gateway=$!
    for i in {1..100}; do [[ -s "$run/port" ]] && break; sleep 0.05; done
    PICO_TEST_PORT=$(cat "$run/port")
    export PICO_TEST_PORT
fi
if [[ "$suite" == --tabs ]]; then Scripts/prepare-chat.sh "$run"; fi
if [[ "$suite" == --tabs || "$suite" == --lock || "$suite" == --welcome ]]; then
    mkdir -p "$run/Resources"
    plutil -create xml1 "$run/Resources/Info.plist"
    plutil -insert CFBundleIdentifier -string com.personos.tests.tabs "$run/Resources/Info.plist"
    xcrun actool --platform macosx --target-device mac --minimum-deployment-target 14.0 \
        --compile "$run/Resources" --output-format human-readable-text --warnings --errors "$PWD/Widgets/Brand.xcassets"
    test -s "$run/Resources/Assets.car"
    ditto Mac/Resources/AgentIcons "$run/Resources/AgentIcons"
    ditto Mac/Resources/HardwareIcons "$run/Resources/HardwareIcons"
    ditto Mac/Welcome "$run/Resources/Welcome"
    cp Mac/Resources/Pico.png Mac/Resources/PersonOS.icns "$run/Resources/"
fi

runtime="$HOME/Library/Application Support/PersonOS/Runtime"
python="$runtime/kristal-0.2.3/bin/python"
if [[ "$suite" != --benchmark-search && "$suite" != --sayver ]]; then
    python3 Scripts/prepare-agentsview.py "$run"
    mkdir -p "$run/home/Library/Application Support/PersonOS"
    ln -s "$runtime" "$run/home/Library/Application Support/PersonOS/Runtime"
    ditto Mac/Resources/CloudApps "$run/Resources/CloudApps"
    if [[ "$suite" == --session-organizer || "$suite" == --session-flow-sources ]]; then
        if [[ -n "${PERSONOS_TEST_RUNTIME:-}" ]]; then
            test -x "$PERSONOS_TEST_RUNTIME/Archive/bin/python3.11"
            ditto "$PERSONOS_TEST_RUNTIME" "$run/Resources/Runtime"
        fi
        bash Scripts/prepare-library.sh "$run/Resources/Kristal" "" --managed
        cp Tests/SessionOrganizerFixture.py "$run/"
    else
        bash Scripts/prepare-library.sh "$run/Resources/Kristal"
    fi
    if [[ ( "$suite" == --lock || "$suite" == --welcome* ) && -n "${PERSONOS_TEST_RUNTIME:-}" ]]; then
        test -x "$PERSONOS_TEST_RUNTIME/Archive/bin/python3.11"
        /bin/cp -cR "$PERSONOS_TEST_RUNTIME" "$run/Resources/Runtime"
    fi
    if [[ "$suite" == --lock ]]; then
        path="$run/Resources/SessionMemory/Scripts/session_memory"
        mkdir -p "$path"
        cp Tests/SessionLeaseFixture.py "$path/managed.py"
    fi
    if [[ "$suite" == --pico ]]; then ditto "$run/Resources/" "$run/Contents/Resources/"; fi
fi
export HOME="$run/home" TMPDIR="$run/tmp/" CFFIXED_USER_HOME="$run/home"
export PERSONOS_HOME="$run/library" PERSONOS_MEDIA="$run/media" TZ=Asia/Shanghai
mkdir -p "$HOME" "$TMPDIR"
if [[ "$suite" == --welcome-quick ]]; then
    export PERSONOS_MEDIA="$PERSONOS_HOME/Media"
else
    mkdir -p "$PERSONOS_HOME" "$PERSONOS_MEDIA"
fi

if [[ "$suite" == --access || "$suite" == --unified-search || "$suite" == --search ]]; then
    export PERSONOS_TEST_ENCODER=0
    encoder=qwen3-embedding-0.6b-q8-b13800
    if [[ -f "$runtime/$encoder/model.gguf" || -f "$runtime/$encoder/active.json" ]]; then
        mkdir -p "$PERSONOS_HOME/Runtime"
        # The loader refuses symlinked model roots. Clone into the synthetic
        # library so that even an accidental write cannot touch the live model.
        /bin/cp -cR "$runtime/$encoder" "$PERSONOS_HOME/Runtime/$encoder"
        "$python" -ISB - "$run/Resources/Kristal" "$PERSONOS_HOME" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, sys.argv[1])
import embedding_install
if not embedding_install.verify(embedding_install.active(Path(sys.argv[2]))):
    sys.exit("Invalid local encoder fixture")
PY
        export PERSONOS_TEST_ENCODER=1
    fi
fi
if [[ "$suite" == --sayver ]]; then
    "$python" -IB -m unittest discover -s Tests -p 'test_sayver_*.py'
    exit
fi
if [[ "$suite" == --search ]]; then
    python3 -IB Tests/compile-app.py "$run/chat" Tests/ChatEvidenceCheck.swift
    PERSONOS_HOME="$run/chat-library" "$run/chat"
    for suite_file in test_search_wechat test_search_media test_source_context test_original_search; do
        "$python" -IB "Tests/$suite_file.py"
    done
    "$python" -IB Tests/test_original_search.py --fixture
fi
if [[ "$suite" == --timem ]]; then
    for check in test_kristal_timem_adapter test_vertical_context test_memory_publication StoryMedia \
        test_story_authorship test_story_evolution test_reflect_evidence test_context_stats test_local_reflection \
        test_reflection_worker test_story_references test_directions StoryAtlas DecisionReviews; do
        "$python" -IB "Tests/$check.py"
    done
fi
if [[ "$suite" == --imports ]]; then
    for check in ImportFormatCheck FolderConnectorCheck WeChatImportCheck; do
        python3 -IB Tests/compile-app.py "$run/$check" "Tests/$check.swift"
        "$run/$check"
    done
fi
python3 -IB Tests/compile-app.py "$run/smoke" "${tests[@]}"
"$run/smoke"
if [[ "$suite" == --agent-readings ]]; then
    AGENT_READING_CHECK="$run/smoke" "$python" -IB Tests/test_agent_readings.py
fi
