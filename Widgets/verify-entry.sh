#!/bin/bash
# A registered .appex can still exit before answering WidgetKit's descriptor query.
# Check the actual launch address of the native binary produced by Widgets/build.sh.
set -euo pipefail
binary=${1:?Expected a widget executable}
load_commands=$(xcrun otool -l "$binary")
text_address=$(awk '$1 == "segname" && $2 == "__TEXT" { getline; print $2; exit }' <<< "$load_commands")
entry_offset=$(awk '$1 == "entryoff" { print $2; exit }' <<< "$load_commands")
extension_stub=$(xcrun otool -Iv "$binary" | awk '
    /^Indirect symbols/ { stubs = /__TEXT,__stubs/ }
    stubs && $NF == "_NSExtensionMain" { print $1 }
')
if [[ -z "$text_address" || -z "$entry_offset" || -z "$extension_stub" ]] ||
   (( text_address + entry_offset != extension_stub )); then
    echo "PersonOSWidget must launch through _NSExtensionMain. Rebuild the widget before installing." >&2
    exit 1
fi
