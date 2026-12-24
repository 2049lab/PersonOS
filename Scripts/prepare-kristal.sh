#!/bin/bash
set -euo pipefail
umask 077
dest="${1:?Pass the app Contents directory}/Resources/Kristal"
cd "$(dirname "$0")/.."
source_dir="$PWD/Mac/Kristal"
wheels="$source_dir/Wheels"
(cd "$wheels" && shasum -a 256 -c SHA256SUMS)
if [[ "${PERSONOS_DISTRIBUTION:-0}" == 1 ]]; then
  Scripts/prepare-runtime.sh "$1"
else
  runtime="$HOME/Library/Application Support/PersonOS/Runtime/kristal-0.1.14rc1"
  if ! cmp -s "$source_dir/requirements.txt" "$runtime/requirements.txt" || ! "$runtime/bin/python" -IB -c 'import kristal' 2>/dev/null; then
    python3.11 -m venv "$runtime"
    "$runtime/bin/python" -m pip --isolated install --disable-pip-version-check --index-url https://pypi.org/simple -r "$source_dir/requirements.txt"
    cp "$source_dir/requirements.txt" "$runtime/"
  fi
  # Keep native memory production independent of the editable archive runtime.
  story_runtime="$HOME/Library/Application Support/PersonOS/Runtime/timem-0.1.2"
  if ! cmp -s "$wheels/SHA256SUMS" "$story_runtime/installed.sha256" || ! "$story_runtime/bin/python" -IB -c 'import timem_kristal, timem, kristal' 2>/dev/null; then
    python3.11 -m venv "$story_runtime"
    "$story_runtime/bin/python" -m pip --isolated install --disable-pip-version-check --index-url https://pypi.org/simple \
      "$wheels/timem_core-0.6.1-py3-none-any.whl" "$wheels/timem_kristal_local-0.1.2-py3-none-any.whl"
    # pip otherwise skips rebuilt local wheels with the same version.
    "$story_runtime/bin/python" -m pip --isolated install --no-index --no-deps --force-reinstall \
      "$wheels/timem_core-0.6.1-py3-none-any.whl" "$wheels/timem_kristal_local-0.1.2-py3-none-any.whl"
    "$story_runtime/bin/python" -m pip check
    cp "$wheels/SHA256SUMS" "$story_runtime/installed.sha256"
  fi
fi
cache="$PWD/.build/KristalReader"
if ! cmp -s "$source_dir/package-lock.json" "$cache/installed.lock" || [[ ! -f "$cache/node_modules/markdown-it/dist/markdown-it.min.js" || ! -f "$cache/node_modules/katex/dist/katex.min.js" || ! -f "$cache/node_modules/echarts/dist/echarts.min.js" ]]; then
  mkdir -p "$cache"
  cp "$source_dir"/package*.json "$cache/"
  (cd "$cache" && npm ci --ignore-scripts --no-audit --no-fund --prefer-offline)
  cp "$source_dir/package-lock.json" "$cache/installed.lock"
fi
mkdir -p "$dest/fonts"
lib="$cache/node_modules/katex"
cp "$lib"/dist/{katex.min.css,katex.min.js,contrib/auto-render.min.js} "$lib/LICENSE" "$dest/"
cp "$lib"/dist/fonts/*.woff2 "$dest/fonts/"
charts="$cache/node_modules/echarts"
cp "$charts/dist/echarts.min.js" "$dest/"
cp "$charts/LICENSE" "$dest/ECharts-LICENSE"
cp "$charts/NOTICE" "$dest/ECharts-NOTICE"
cp "$cache/node_modules/markdown-it/dist/markdown-it.min.js" "$dest/"
cp "$cache/node_modules/markdown-it/LICENSE" "$dest/Markdown-It-LICENSE"
cp "$source_dir"/{stories.py,decision_reviews.py,story_atlas.py,story_index.py,story_media.py,story_sources.py,bridge.py,knowledge.py,knowledge_libraries.py,knowledge_model.py,knowledge_legacy.py,card_markdown.js,cards.html,cards.css,cards.js,galaxy.css,orbit.js,galaxy.js,stardust.js,archive.py,sync_defaults.json,sync_catalog.py,hi_sync.py,redoc_sync.py,wechat_reader.py,wechat_sync.py,reader.html,reader.css,reader.js,labs.js} "$dest/"
node "$source_dir/bundle-models.mjs" "$dest"

mkdir -p "$1/Helpers"
xcrun swiftc -swift-version 5 -O -suppress-warnings -target "$(uname -m)-apple-macosx26.0" \
  Scripts/StoryVision.swift -o "$1/Helpers/PersonOSVision"
