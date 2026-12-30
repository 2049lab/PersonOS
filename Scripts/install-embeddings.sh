#!/bin/bash
# Explicit setup only. A supplied cache is strictly offline and must be complete.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
support="${PERSONOS_HOME:-$HOME/Library/Application Support/PersonOS}"
python="$support/Runtime/kristal-0.2.3/bin/python"
if [[ ! -x "$python" ]]; then
    python="$HOME/Applications/PersonOS.app/Contents/Resources/Runtime/Archive/bin/python3.11"
fi
if [[ ! -x "$python" ]]; then python=python3.11; fi
case "${1:-}" in
    "") if [[ -n "${PERSONOS_ARTIFACT_CACHE:-}" ]]; then
            set -- import "$PERSONOS_ARTIFACT_CACHE"
        else
            set -- download
        fi ;;
    --import) [[ $# -eq 2 ]] || exit 2; set -- import "$2" ;;
    --status|--check|--repair|--download) [[ $# -eq 1 ]] || exit 2; set -- "${1#--}" ;;
    *) echo "Use --import FOLDER, --download, --status, --check or --repair." >&2; exit 2 ;;
esac
exec "$python" -ISB Mac/Kristal/embedding_install.py "$1" "$support" "${@:2}"
