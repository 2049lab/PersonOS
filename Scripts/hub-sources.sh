# Sourced from the repository root by the Mac, Node and test builds.
# Keep reviewed Swift inputs explicit. Catalog entries cannot add build inputs.
/bin/bash Scripts/prepare-hub.sh
import_formats=(Hub/connectors/file-import/mac/ImportFormat{,Mail,Markup,Rows,XML}.swift)
hub_sources=(
    Hub/connectors/app-activity/mac/AppActivityMonitor.swift
    Hub/connectors/apple-planner/mac/PlannerReader.swift
    Hub/connectors/agent-sessions/mac/{AgentSources,AgentsView,OpenCodeSessions}.swift
    "${import_formats[@]}"
    Hub/connectors/local-folder/mac/FolderConnectorFiles.swift
    Hub/connectors/weflow/mac/WeChatImport.swift
)
