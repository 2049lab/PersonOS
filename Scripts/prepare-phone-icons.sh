#!/bin/bash
# Package known source marks locally. Never fetch a favicon or look up a path supplied by a record.
set -euo pipefail
cd "$(dirname "$0")/.."
dest="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/JournalIcons"
mkdir -p "$dest"
cp Hub/connectors/agent-sessions/icons/{chatgpt,codex,openclaw,opencode,hermes,dsh}.png Hub/connectors/agent-sessions/icons/LobeIcons-LICENSE "$dest/"
cp Hub/connectors/cloud-apps/resources/Icons/sayver.png "$dest/"
# Clear any private icon left behind by an old incremental build.
rm -f "$dest/hi.png"
file=/Applications/WeChat.app/Contents/Resources/AppIcon.icns
output="$dest/wechat.png"
if [[ "$CONFIGURATION" == "Debug" && -r "$file" ]]; then
    sips -s format png -Z 120 "$file" --out "$output" >/dev/null
elif [[ -f "$output" ]]; then
    rm "$output"
fi
