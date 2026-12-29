#!/bin/bash
# Share the Node runtime between analysis and cloud connectors.
set -euo pipefail
cd "$(dirname "$0")/.."
/bin/bash Scripts/prepare-hub.sh
dest="${1:?Pass the app Contents directory}"
cache="$PWD/.build/Pico"
arch=$(uname -m)
case "$arch" in
  arm64) node_package=node-bin-darwin-arm64 ;;
  x86_64) arch=x64; node_package=node-darwin-x64 ;;
  *) echo "Unsupported architecture: $arch" >&2; exit 1 ;;
esac
modules="$cache/node_modules"
node="$modules/$node_package/bin/node"
engine="$modules/opencode-darwin-$arch/bin/opencode"
sdk="$modules/@opencode-ai/sdk"
if ! cmp -s Mac/Pico/package-lock.json "$cache/package-lock.json" ||
  ! cmp -s Mac/Pico/package.json "$cache/package.json" ||
  [[ ! -f "$modules/@modelcontextprotocol/client/package.json" || ! -x "$node" || ! -x "$engine" || ! -e "$sdk/dist/v2/client.js" ]]; then
  mkdir -p "$cache"
  cp Mac/Pico/package*.json "$cache/"
  (cd "$cache" && npm ci --ignore-scripts --no-audit --no-fund --include=optional --prefer-offline)
fi
runtime="$dest/Resources/Pico"
mkdir -p "$runtime/node_modules/@opencode-ai" "$dest/Helpers"
cp Mac/Pico/*.mjs Mac/Pico/OpenCode-LICENSE "$runtime/"
cp Hub/connectors/cloud-apps/node/{cloud,direct,gmail}.mjs Hub/connectors/sayver/sayver.mjs "$runtime/"
cp "$modules/$node_package/LICENSE" "$runtime/Node-LICENSE"
for module in "$modules"/*; do
  case "$(basename "$module")" in node-*|opencode-darwin-*) continue ;; esac
  ditto "$module" "$runtime/node_modules/$(basename "$module")"
done
python3 -IB Hub/connectors/cloud-apps/providers.py
python3 Hub/connectors/cloud-apps/check-icons.py --check
rsync -a --delete Hub/connectors/cloud-apps/resources/ "$dest/Resources/CloudApps/"
# The checked-in Sayver endpoint is only a fixture for the mock OAuth tests.
python3 - "$dest/Resources/CloudApps/catalog.json" <<'PYTHON'
import json, os, re, sys
from pathlib import Path

path = Path(sys.argv[1])
apps = json.loads(path.read_text())
host = os.environ.get("PERSONOS_SAYVER_HOST", "")
if host:
    if len(host) > 253 or not re.fullmatch(r"(?:[a-z0-9][a-z0-9-]{0,62}\.)+[a-z]{2,63}", host):
        raise SystemExit("PERSONOS_SAYVER_HOST must be a DNS hostname")
    next(app for app in apps if app["slug"] == "sayver")["direct"] = host
else:
    apps = [app for app in apps if app["slug"] != "sayver"]
path.write_text(json.dumps(apps, ensure_ascii=False))
PYTHON
install -m 755 "$node" "$dest/Helpers/pico-node"
install -m 755 "$engine" "$dest/Helpers/opencode"
