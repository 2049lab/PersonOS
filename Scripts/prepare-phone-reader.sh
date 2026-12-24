#!/bin/bash
# Build only the offline renderer. All card data arrive at runtime over the paired link.
set -euo pipefail
cd "$(dirname "$0")/.."
cache="$PWD/.build/KristalReader"
src="Mac/Kristal"
if ! cmp -s "$src/package-lock.json" "$cache/installed.lock" ||
   [[ ! -f "$cache/node_modules/markdown-it/dist/markdown-it.min.js" || ! -f "$cache/node_modules/katex/dist/katex.min.js" ]]; then
    mkdir -p "$cache"
    cp "$src"/package*.json "$cache/"
    (cd "$cache" && npm ci --ignore-scripts --no-audit --no-fund --prefer-offline)
    cp "$src/package-lock.json" "$cache/installed.lock"
fi
dest="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Knowledge"
tex="$cache/node_modules/katex"
md="$cache/node_modules/markdown-it"
mkdir -p "$dest/fonts"
cp "$tex"/dist/{katex.min.css,katex.min.js} "$tex/LICENSE" "$md/dist/markdown-it.min.js" "$dest/"
cp "$md/LICENSE" "$dest/Markdown-It-LICENSE"
cp "$tex"/dist/fonts/*.woff2 "$dest/fonts/"
cp "$src"/{cards.js,cards.css,card_markdown.js} iPhone/Knowledge/reader.{html,js,css} "$dest/"
