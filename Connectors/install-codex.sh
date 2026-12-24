#!/bin/bash
# Run explicitly from Terminal. Codex installs a snapshot of the plugin.
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd -P)"
if ! command -v codex >/dev/null; then
    echo "请先安装支持 codex plugin 的 Codex CLI。" >&2
    exit 1
fi
codex plugin marketplace add "$root"
codex plugin add personos-local@personos-mac
