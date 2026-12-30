#!/bin/bash
# Exercise the manual Codex path with the shipped reader, without starting the app or sync.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
reader=${1:-.build/AgentsView/agentsview-reader}
runtime=${PERSONOS_TEST_RUNTIME:-$HOME/Library/Application Support/PersonOS/Runtime/kristal-0.2.3}
[[ -x "$reader" ]] || { echo "Pass the path to a built agentsview-reader." >&2; exit 1; }
test -x "$runtime/bin/python3.11"
mkdir -p .build
run=$(mktemp -d "$PWD/.build/archive-import.XXXXXXXX")
trap 'rm -rf "$run"' EXIT
mkdir -p "$run"/{Helpers,Resources/Kristal,Resources/Runtime,tmp,home,library}
cp "$reader" "$run/Helpers/agentsview-reader"
cp Mac/Kristal/archive.py "$run/Resources/Kristal/"
ln -s "$runtime" "$run/Resources/Runtime/Archive"
export HOME="$run/home" CFFIXED_USER_HOME="$run/home" TMPDIR="$run/tmp/"
export PERSONOS_HOME="$run/library" PERSONOS_MEDIA="$run/media"
xcrun swiftc -swift-version 5 -j 2 -parse-as-library -Onone -whole-module-optimization -num-threads 2 \
    -module-cache-path "$run/modules" -o "$run/check" \
    Mac/Shared/*.swift Link/ContextTags.swift \
    Mac/App/{ImportBatch,ImportSources,ImportStorage,OriginalTime,SessionIndex,FolderConnector,SyncBacklog}.swift \
    Hub/connectors/file-import/mac/ImportFormat{,Mail,Markup,Rows,XML}.swift \
    Hub/connectors/local-folder/mac/FolderConnectorFiles.swift \
    Hub/connectors/agent-sessions/mac/{AgentSources,AgentsView,OpenCodeSessions}.swift \
    Hub/connectors/weflow/mac/WeChatImport.swift Tests/ArchiveImportCheck.swift
"$run/check"
