#!/bin/bash
# Preserve the marketplace path registered by v1 and the CLI path used by generic MCP clients.
set -euo pipefail
cd "$(dirname "$0")/.."
resources="${1:?Expected staging Resources directory}"
market="$resources/AgentPlugins"
generic="$resources/Connectors"
mkdir -p "$market" "$generic/plugins/personos-local"
for entry in .agents .claude-plugin plugins plugin.py; do
  ditto "Connectors/$entry" "$market/$entry"
done
cp Connectors/{README.md,install-codex.sh} "$generic/"
cp Connectors/plugins/personos-local/{personos,access,agent}.py "$generic/plugins/personos-local/"
