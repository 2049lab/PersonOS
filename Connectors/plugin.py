"""Manage one local PersonOS plugin using the host CLI. No config edits, logins or MCP calls."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
SOURCE = ROOT / "plugins/personos-local"
MARKET = "personos-local"
ID = "personos-sync@" + MARKET
LEGACY = "1.0.0"
# SHA-256 of the individual file digests in sorted path order. Never overwrite a modified build.
PREVIOUS = {
    "2.1.2": "b8c09f215a18b889035288bd24e8d75d587846223062b70b930d6a8d9aa2cc3d",
    "2.1.1": "f0ead0fb20155a385d02fbec4cab132817536e2f4a91dffc3f26bb6b13d5f204",
    "2.1.0": "20159929d810969db8bfc60759820133e28cb3df890209b08e512c3f6adb2e5b",
    "2.0.0": "d22578f9a2b0b7324834e04e179b40236107bd82427e16c7e1d78745eeacad54",
    "2.0.1": "af615349c3a1d3e4a29fb5803079197fa2dc9c76aaee061a3b105dc3f2b50e0c",
}
VERSION = json.loads((SOURCE / ".codex-plugin/plugin.json").read_text())["version"]


def other_plugin(identifier: str) -> bool:
    return identifier != ID and identifier.partition("@")[0].lower().startswith("personos")


def personos_server(name: str, options: dict) -> bool:
    if options.get("enabled") is False:
        return False
    transport = options.get("transport", options)
    targets = [transport.get("url"), transport.get("command"), *(transport.get("args") or [])]
    return name.lower().startswith("personos") or any(
        marker in str(value).lower() for value in targets
        for marker in ("personos.py", "context_mcp.py", "personos-context", "personosai.com/", "personos-ai.com/")
    )


def codex_entries(path: Path) -> dict:
    """Codex may omit plugins with unavailable marketplaces from plugin list."""
    if not path.is_file():
        return {}
    text = path.read_text()
    try:
        import tomllib
    except ImportError:
        # Apple's Python 3.9. Only inspect plugin tables written by the CLI.
        entries = {}
        for block in re.split(r"(?m)^(?=\s*\[)", text):
            match = re.match(r"""\s*\[plugins\.(["'])(personos[^'"]+)\1\]""", block)
            if match:
                entries[match[2]] = not re.search(r"(?m)^\s*enabled\s*=\s*false\b", block)
        return entries
    plugins = tomllib.loads(text).get("plugins", {})
    return {key: value.get("enabled", True) for key, value in plugins.items()}


class Host:
    def __init__(self, name: str):
        self.name = name
        self.codex = name == "codex"
        home = Path.home()
        self.base = Path(os.environ.get("CODEX_HOME" if self.codex else "CLAUDE_CONFIG_DIR", home / ("." + name)))

    def run(self, *args, listing=False):
        command = [self.name, *args]
        if listing:
            command += ["--json"]
        # Never print host output. Registry listings may contain credential-bearing options.
        raw = subprocess.check_output(
            command, stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15,
            env={**os.environ, "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_TELEMETRY": "1"},
        )
        if listing:
            return json.loads(raw)

    def market(self):
        data = self.run("plugin", "marketplace", "list", listing=True)
        markets = data["marketplaces"] if self.codex else data
        matches = [m for m in markets if m["name"] == MARKET]
        if not matches:
            return "missing"
        location = matches[0].get("root" if self.codex else "path")
        if len(matches) != 1 or not location or Path(location).resolve() != ROOT:
            return "foreign"
        return "owned"

    def cache(self, version):
        return (self.base / "plugins/cache" / MARKET / "personos-sync" / version).resolve()

    def conflict(self, items: list, entry: dict | None) -> bool:
        if any(other_plugin(row.get("pluginId", row.get("id", ""))) and row.get("enabled", True)
               for row in items):
            return True
        if self.codex:
            flags = codex_entries(self.base / "config.toml")
            if any(other_plugin(key) and enabled for key, enabled in flags.items()):
                return True
            if entry is None and ID in flags:
                return True
            for server in self.run("mcp", "list", listing=True):
                if not personos_server(server["name"], server):
                    continue
                cwd = server["transport"].get("cwd")
                if not (entry and entry.get("version") in (VERSION, *PREVIOUS) and server["name"] == "personos_local"
                        and cwd and Path(cwd).resolve() == self.cache(entry["version"])):
                    return True
            return False
        # 'claude mcp list' probes remote servers. Inspect declarations only.
        settings = self.base / "settings.json"
        if settings.is_file():
            flags = json.loads(settings.read_text()).get("enabledPlugins", {})
            if any(other_plugin(key) and enabled for key, enabled in flags.items()):
                return True
            if entry is None and ID in flags:
                return True
        if any(personos_server(key, options) for row in items if row is not entry and row.get("enabled")
               for key, options in (row.get("mcpServers") or {}).items()):
            return True
        for config in {self.base / ".claude.json", Path.home() / ".claude.json", Path.cwd() / ".mcp.json"}:
            if not config.is_file():
                continue
            data = json.loads(config.read_text())
            for scope in [data, *data.get("projects", {}).values()]:
                if any(personos_server(key, opts) for key, opts in scope.get("mcpServers", {}).items()):
                    return True
        return False

    def inspect(self, removing=False):
        data = self.run("plugin", "list", listing=True)
        items = data["installed"] if self.codex else data
        matching = [row for row in items if row.get("pluginId", row.get("id")) == ID]
        if len(matching) > 1:
            return "foreign"
        entry = matching[0] if matching else None
        if entry and not entry.get("enabled"):
            return "disabled"
        if not removing and self.conflict(items, entry):
            return "conflict"
        if not entry:
            return "missing"
        version = entry.get("version")
        if version not in (VERSION, LEGACY, *PREVIOUS) or entry.get("scope", "user") != "user":
            return "foreign"
        cache = self.cache(version)
        if "installPath" in entry and Path(entry["installPath"]).resolve() != cache:
            return "foreign"
        files = ["hooks/hooks.json"]
        if version != LEGACY:
            files += ["access.py", "agent.py", "personos.py", "skills/context/SKILL.md", ".mcp.json", "codex.mcp.json",
                      ".codex-plugin/plugin.json", ".claude-plugin/plugin.json"]
        else:
            manifest = json.loads((cache / ("." + self.name + "-plugin") / "plugin.json").read_text())
            if (manifest.get("version") != LEGACY or manifest.get("name") != "personos-sync"
                    or "mcpServers" in manifest or (cache / ".mcp.json").exists()):
                return "foreign"
        if any(not (cache / f).is_file() or (cache / f).is_symlink() for f in files):
            return "foreign"
        if version in PREVIOUS:
            hashes = (hashlib.sha256((cache / f).read_bytes()).digest() for f in sorted(files))
            return "legacy" if hashlib.sha256(b"".join(hashes)).hexdigest() == PREVIOUS[version] else "foreign"
        if any((cache / f).read_bytes() != (SOURCE / f).read_bytes() for f in files):
            return "foreign"
        return "current" if version == VERSION else "legacy"

    def manage(self, action):
        owner = self.market()
        if owner == "foreign":
            return "foreign"
        state = self.inspect(removing=action == "remove")
        if state in ("current", "legacy") and owner != "owned":
            return "foreign"
        if action == "remove":
            if state in ("current", "legacy"):
                self.run("plugin", "remove" if self.codex else "uninstall", ID)
                return self.inspect(removing=True)
            return state
        if action == "status" or state not in ("missing", "legacy"):
            return state
        if owner == "missing":
            self.run("plugin", "marketplace", "add", str(ROOT))
            if self.market() != "owned":
                return "foreign"
        verb = "add" if self.codex else ("update" if state == "legacy" else "install")
        self.run("plugin", verb, ID)
        return self.inspect()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host", choices=("codex", "claude"))
    parser.add_argument("action", choices=("status", "install", "remove"))
    args = parser.parse_args()
    try:
        state = Host(args.host).manage(args.action)
    except (OSError, ValueError, KeyError, TypeError, AttributeError, subprocess.SubprocessError):
        state = "failed"
    print(state)
    if args.action == "status":
        return int(state == "failed")
    return int(state != ("current" if args.action == "install" else "missing"))


if __name__ == "__main__":
    sys.exit(main())
