#!/bin/bash
set -euo pipefail
dest="${1:?Pass the app Contents directory}/Resources/Chat"
cd "$(dirname "$0")/../Mac/Chat"
if ! cmp -s package-lock.json node_modules/.chat-lock || [[ ! -x node_modules/.bin/vite ]]; then
  npm ci --registry=https://registry.npmjs.org --ignore-scripts --prefer-offline --include=dev --no-fund --no-audit
  cp package-lock.json node_modules/.chat-lock
fi
npm run build
mkdir -p "$dest"
cp index.html dist/{chat.js,chat.css,licenses.md} "$dest/"
cat assistant-ui/{NOTICE,LICENSE,ui/LICENSE,ThinkShaper-LICENSE} >> "$dest/licenses.md"
