#!/bin/bash
set -euo pipefail
umask 077
dest="${1:?Pass the app Contents directory}/Resources/Kristal"
cd "$(dirname "$0")/.."
/bin/bash Scripts/prepare-hub.sh
source_dir="$PWD/Mac/Kristal"
if [[ "${PERSONOS_DISTRIBUTION:-0}" == 1 ]]; then
  Scripts/prepare-runtime.sh "$1"
  python="$1/Resources/Runtime/Archive/bin/python3.11"
else
  source Scripts/retrieval-runtime.sh
  check_retrieval_wheels
  runtime="$HOME/Library/Application Support/PersonOS/Runtime/kristal-0.2.3"
  python="$runtime/bin/python"
  if [[ ! -x "$python" ]]; then python3.11 -m venv "$runtime"; fi
  # The prepared builds share their package versions with the original releases.
  if [[ -n "${KRISTAL_WHEEL:-}${TIMEM_WHEEL:-}" ]]; then
    "$python" -IB -m pip --isolated install --disable-pip-version-check \
      --no-index --no-deps --force-reinstall --only-binary=:all: \
      ${KRISTAL_WHEEL:+"$KRISTAL_WHEEL"} ${TIMEM_WHEEL:+"$TIMEM_WHEEL"}
  fi
  if ! cmp -s "$source_dir/requirements.txt" "$runtime/requirements.txt" || ! "$python" -IB -c 'import kristal, timem, xberg; assert kristal.__version__ == "0.2.3"' 2>/dev/null; then
    "$python" -IB -m pip --isolated install --disable-pip-version-check --index-url https://pypi.org/simple -r "$source_dir/requirements.txt"
  fi
  "$python" -IB -m pip --isolated check
  if ! cmp -s "$source_dir/requirements.txt" "$runtime/requirements.txt"; then
    cp "$source_dir/requirements.txt" "$runtime/"
  fi
fi
mkdir -p "$dest/fonts"
/bin/bash Scripts/prepare-library.sh "$dest" "$python"
cache="$PWD/.build/KristalReader"
if ! cmp -s "$source_dir/package-lock.json" "$cache/installed.lock" || [[ ! -f "$cache/node_modules/markdown-it/dist/markdown-it.min.js" || ! -f "$cache/node_modules/katex/dist/katex.min.js" || ! -f "$cache/node_modules/echarts/dist/echarts.min.js" ]]; then
  mkdir -p "$cache"
  cp "$source_dir"/package*.json "$cache/"
  (cd "$cache" && npm ci --ignore-scripts --no-audit --no-fund --prefer-offline)
  cp "$source_dir/package-lock.json" "$cache/installed.lock"
fi
lib="$cache/node_modules/katex"
cp "$lib"/dist/{katex.min.css,katex.min.js,contrib/auto-render.min.js} "$lib/LICENSE" "$dest/"
cp "$lib"/dist/fonts/*.woff2 "$dest/fonts/"
charts="$cache/node_modules/echarts"
cp "$charts/dist/echarts.min.js" "$dest/"
cp "$charts/LICENSE" "$dest/ECharts-LICENSE"
cp "$charts/NOTICE" "$dest/ECharts-NOTICE"
cp "$cache/node_modules/markdown-it/dist/markdown-it.min.js" "$dest/"
cp "$cache/node_modules/markdown-it/LICENSE" "$dest/Markdown-It-LICENSE"
cp "$source_dir"/{card_markdown.js,cards.html,cards.css,cards.js,galaxy.css,orbit.js,galaxy.js,stardust.js,reader.html,reader.css,reader.js,labs.js} "$dest/"
node "$source_dir/bundle-models.mjs" "$dest"

mkdir -p "$1/Helpers"
xcrun swiftc -swift-version 5 -O -suppress-warnings -target "$(uname -m)-apple-macosx26.0" \
  Scripts/StoryVision.swift Scripts/StoryTerms.swift -o "$1/Helpers/PersonOSVision"
