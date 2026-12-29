#!/bin/bash
# Compatibility entry for earlier instructions. Both hosts use the same marketplace.
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd -P)"
if [[ ! -f "$root/plugin.py" ]]; then root="$root/../AgentPlugins"; fi
exec /usr/bin/python3 -IB "$root/plugin.py" codex install
