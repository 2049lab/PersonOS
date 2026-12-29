#!/bin/bash
# Package known source marks locally. Never fetch a favicon or look up a path supplied by a record.
set -euo pipefail
cd "$(dirname "$0")/.."
dest="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/JournalIcons"
mkdir -p "$dest"
cp Hub/connectors/agent-sessions/icons/{chatgpt,codex,openclaw,opencode,hermes,dsh}.png Hub/connectors/agent-sessions/icons/LobeIcons-LICENSE "$dest/"
cp Hub/connectors/cloud-apps/resources/Icons/sayver.png "$dest/"
# Our local development installation can use the same icons as the Mac connector picker.
for mark in hi wechat; do
    case "$mark" in
        hi)
            if [[ -z "${PERSONOS_PRIVATE_HUB:-}" || "${PERSONOS_DISTRIBUTION:-0}" == 1 ]]; then
                rm -f "$dest/hi.png"
                continue
            fi
            file=/Applications/hi.app/Contents/Resources/electron.icns ;;
        wechat) file=/Applications/WeChat.app/Contents/Resources/AppIcon.icns ;;
    esac
    output="$dest/$mark.png"
    if [[ "$CONFIGURATION" == "Debug" && -r "$file" ]]; then
        sips -s format png -Z 120 "$file" --out "$output" >/dev/null
    elif [[ -f "$output" ]]; then
        rm "$output"
    fi
done
