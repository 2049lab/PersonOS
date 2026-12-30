#!/bin/bash
# Compile only the selected-file scan, import and storage path. No app build.
set -euo pipefail
cd "$(dirname "$0")/../.."
stage="${1:?Pass the disposable test directory}"
xcrun swiftc -swift-version 5 -j 2 -parse-as-library -Onone -whole-module-optimization -num-threads 2 \
  -module-cache-path "$stage/modules" -o "$stage/check" \
  Mac/Shared/*.swift Link/ContextTags.swift \
  Mac/App/{HubSnapshot,HubMailProgress,HubScopes,WorkerPackage}.swift \
  Mac/App/{ImportBatch,ImportSources,ImportStorage,OriginalTime,SessionIndex,FolderConnector,SyncBacklog}.swift \
  Hub/connectors/file-import/mac/ImportFormat{,Mail,Markup,Rows,XML}.swift \
  Hub/connectors/local-folder/mac/FolderConnectorFiles.swift \
  Hub/connectors/agent-sessions/mac/{AgentSources,AgentsView,OpenCodeSessions}.swift \
  Hub/connectors/weflow/mac/WeChatImport.swift \
  Tests/community/{Headless,ImportCheck}.swift
