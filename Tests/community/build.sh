#!/bin/bash
# Compile the Mac market and selected-file import path. No app build.
set -euo pipefail
cd "$(dirname "$0")/../.."
stage="${1:?Pass the disposable test directory}"
# Use the production palette and catalog metadata without the shell or account sign-in UI.
{
  echo 'import SwiftUI'
  sed -n '/^extension Color {/,/^}/p; /^struct Rule: View/p' Mac/App/Shell.swift
  sed -n '/^extension ConnectedSource {/,/^}/p' Mac/App/ConnectedService.swift
} > "$stage/Palette.swift"
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
xcrun swiftc -swift-version 5 -j 2 -parse-as-library -Onone -whole-module-optimization -num-threads 2 \
  -module-cache-path "$stage/modules" -o "$stage/check" \
  Mac/Shared/*.swift Link/ContextTags.swift \
  "$stage/Palette.swift" Mac/App/{AgentSessionPackage,Connector,DesignComponents,DesignTokens,WorkerPackage}.swift \
  Mac/App/{ConnectedSource,ConnectedLabels}.swift \
  Mac/App/Hub*.swift \
  Mac/App/{ImportBatch,ImportSources,ImportStorage,OriginalTime,SessionIndex,FolderConnector,SyncBacklog}.swift \
  Hub/connectors/file-import/mac/ImportFormat{,Mail,Markup,Rows,XML}.swift \
  Hub/connectors/local-folder/mac/FolderConnectorFiles.swift \
  Hub/connectors/agent-sessions/mac/{AgentSources,AgentsView,OpenCodeSessions}.swift \
  Hub/connectors/weflow/mac/WeChatImport.swift \
  Tests/community/{Headless,ImportCheck,MarketCheck}.swift
