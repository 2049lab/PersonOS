#!/bin/bash
set -euo pipefail
umask 077
dest="${1:?Pass the app Contents directory}/Resources/Kristal"
cd "$(dirname "$0")/.."
/bin/bash Scripts/prepare-hub.sh
source_dir="$PWD/Mac/Kristal"
if [[ "${PERSONOS_DISTRIBUTION:-0}" == 1 ]]; then
  Scripts/prepare-runtime.sh "$1"
else
  runtime="$HOME/Library/Application Support/PersonOS/Runtime/kristal-0.2.0rc1"
  if ! cmp -s "$source_dir/requirements.txt" "$runtime/requirements.txt" || ! "$runtime/bin/python" -IB -c 'import kristal, timem, xberg; assert kristal.__version__ == "0.2.0rc1"' 2>/dev/null; then
    python3.11 -m venv "$runtime"
    "$runtime/bin/python" -m pip --isolated install --disable-pip-version-check --index-url https://pypi.org/simple -r "$source_dir/requirements.txt"
    "$runtime/bin/python" -m pip check
    cp "$source_dir/requirements.txt" "$runtime/"
  fi
fi
cache="$PWD/.build/KristalReader"
if ! cmp -s "$source_dir/package-lock.json" "$cache/installed.lock" || [[ ! -f "$cache/node_modules/markdown-it/dist/markdown-it.min.js" || ! -f "$cache/node_modules/katex/dist/katex.min.js" || ! -f "$cache/node_modules/echarts/dist/echarts.min.js" ]]; then
  mkdir -p "$cache"
  cp "$source_dir"/package*.json "$cache/"
  (cd "$cache" && npm ci --ignore-scripts --no-audit --no-fund --prefer-offline)
  cp "$source_dir/package-lock.json" "$cache/installed.lock"
fi
mkdir -p "$dest/fonts" "$dest/timem_kristal"
cp "$source_dir/TiMem-LICENSE" "$dest/"
cp "$source_dir"/timem_kristal/{__init__,production}.py "$dest/timem_kristal/"
lib="$cache/node_modules/katex"
cp "$lib"/dist/{katex.min.css,katex.min.js,contrib/auto-render.min.js} "$lib/LICENSE" "$dest/"
cp "$lib"/dist/fonts/*.woff2 "$dest/fonts/"
charts="$cache/node_modules/echarts"
cp "$charts/dist/echarts.min.js" "$dest/"
cp "$charts/LICENSE" "$dest/ECharts-LICENSE"
cp "$charts/NOTICE" "$dest/ECharts-NOTICE"
cp "$cache/node_modules/markdown-it/dist/markdown-it.min.js" "$dest/"
cp "$cache/node_modules/markdown-it/LICENSE" "$dest/Markdown-It-LICENSE"
cp "$source_dir"/{memory-routing.toml,vertical_context.py,stories.py,decision_reviews.py,story_atlas.py,story_evolution.py,reflect_evidence.py,story_reflection.py,local_reflection.py,timem_reflection.py,timem_pursuits.py,timem_directions.py,timem_discovery.py,owner_terms.py,story_index.py,story_media.py,story_sources.py,bridge.py,knowledge.py,knowledge_libraries.py,knowledge_model.py,knowledge_legacy.py,card_markdown.js,cards.html,cards.css,cards.js,galaxy.css,orbit.js,galaxy.js,stardust.js,archive.py,sync_defaults.json,reader.html,reader.css,reader.js,labs.js} "$dest/"
cp Hub/connectors/weflow/worker/{wechat_reader,wechat_sync}.py "$dest/"
/bin/bash Scripts/prepare-market.sh "$dest"
/bin/bash Scripts/prepare-private-hub.sh "$dest"
node "$source_dir/bundle-models.mjs" "$dest"

mkdir -p "$1/Helpers"
xcrun swiftc -swift-version 5 -O -suppress-warnings -target "$(uname -m)-apple-macosx26.0" \
  Scripts/StoryVision.swift Scripts/StoryTerms.swift -o "$1/Helpers/PersonOSVision"
