#!/bin/bash
# No login item, network or Keychain access is needed for preferences and health.
set -euo pipefail
cd "$(dirname "$0")/.."
bin="${1:-.build/Node/personos-node}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export PERSONOS_HOME="$tmp"
mkdir -p "$tmp/Node"
"$bin" new-profile >/dev/null
test -s "$tmp/Node/identity"
if "$bin" new-profile 2>/dev/null; then exit 1; fi
echo 'PASS · isolated pairing identity cannot be overwritten'
printf '%s\n' '{"mode":"inbox","devices":0}' > "$tmp/Node/role.json"
"$bin" doctor | grep -E 'FileVault +(enabled|disabled|unknown) · optional' >/dev/null
echo 'PASS · FileVault is informational for inboxes'
printf '%s\n' '{"mode":"node","devices":0}' > "$tmp/Node/role.json"
file="$tmp/Node/node.json"
printf '%s\n' '{"host":"studio.example.ts.net","sources":["codex","claude"],"interval":"5m"}' > "$file"
"$bin" status --json | grep -q '"intervalMinutes":5'
"$bin" every 30m >/dev/null
"$bin" status --json | grep -q '"intervalMinutes":30'
"$bin" every 2h >/dev/null
"$bin" status --json | grep -q '"intervalMinutes":120'
printf '%s\n' '{"host":"studio.example.ts.net","sources":["codex","claude","dsh","hermes","openclaw","opencode","gemini","kimi"],"interval":"2h"}' > "$file"
"$bin" name "Writing Mac" >/dev/null
"$bin" host example.local >/dev/null
"$bin" source disable hermes >/dev/null
"$bin" history hermes new >/dev/null
"$bin" doctor | grep "Settings" >/dev/null
mkdir -p "$tmp/fixture/Documents/Subfolder"
printf '%s\n' "Example" > "$tmp/fixture/Documents/Subfolder/example.md"
printf '%s\n' "Ignored" > "$tmp/fixture/Documents/Subfolder/extra.txt"
python3 - "$file" <<'PY'
import json, sys, pathlib, uuid
p = pathlib.Path(sys.argv[1])
data = json.loads(p.read_text())
assert data["displayName"] == "Writing Mac"
assert data["host"] == "example.local"
assert data["sources"] == ["codex","claude","dsh","openclaw","opencode","gemini","kimi"]
assert data["history"] == {"hermes":"new"}
data["folders"] = [{"id": str(uuid.uuid4()), "path": str(p.parent.parent / "fixture/Documents/Subfolder"),
                    "enabled": True, "exclude": ["*.txt"]}]
p.write_text(json.dumps(data))
PY
"$bin" preview | grep '1 files' >/dev/null
folder=$("$bin" folder list | awk '{print $1}')
"$bin" folder disable "$folder" >/dev/null
"$bin" folder list | grep -q 'off'
"$bin" folder enable "$folder" >/dev/null
"$bin" folder list | grep -q 'on'
if "$bin" history codex unknown 2>/dev/null; then exit 1; fi
if "$bin" folder add "$tmp/fixture" 2>/dev/null; then exit 1; fi
echo 'PASS · agent selection, history, labels, local previews and folder controls'
for duration in 90s 0m 2m 25h 90000000000000h; do
    if "$bin" every "$duration" 2>/dev/null; then exit 1; fi
done
"$bin" status --json | grep -q '"intervalMinutes":120'
for input in '{"host":"studio.local","sources":["codex"],"interval":"5m","key":"not-allowed"}' \
  '{"host":"studio.local","sources":["other"],"interval":"5m"}' \
  '{"host":"https://example.org","sources":["codex"],"interval":"5m"}'; do
    printf '%s\n' "$input" > "$file"
    if "$bin" status --json 2>/dev/null; then exit 1; fi
done
echo 'PASS · node.json, duration bounds, restricted sources, private endpoints and status JSON'
