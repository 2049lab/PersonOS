#!/usr/bin/env python3
"""Collect notices for the Go modules in a built AgentsView reader, entirely offline."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import subprocess

SOURCE = Path(__file__).resolve().parents[1] / "Mac/AgentsView"
NOTICE = re.compile(r"(?:LICEN[CS]E|COPYING|NOTICE|PATENTS|COPYRIGHT)(?:[.-].+)?", re.I)


def go(*args: str) -> dict:
    command = os.environ.get("GO") or "go"
    try:
        result = subprocess.run(
            [command, *args], capture_output=True, check=True, timeout=30,
            env={**os.environ, "GOTOOLCHAIN": "local", "GOPROXY": "off", "GOWORK": "off"},
        )
        return json.loads(result.stdout)
    except (OSError, subprocess.SubprocessError, ValueError) as error:
        raise SystemExit(f"Cannot read go {args[0]} output. Set GO to the compiler used for the reader.") from error


def module_dir(cache: Path, name: str) -> Path:
    # Go's module cache escapes uppercase letters even on case-sensitive volumes.
    if not re.fullmatch(r"[A-Za-z0-9._/-]+@v[A-Za-z0-9.+_-]+", name) or name.startswith("/") or ".." in name:
        raise SystemExit("Expected a versioned module in the public Go module cache.")
    return cache / re.sub(r"[A-Z]", lambda m: "!" + m[0].lower(), name)


def notices(root: Path, label: str, *, standard_library: bool = False) -> str:
    if not root.is_dir():
        raise SystemExit(f"Missing {label}. Build the reader with a populated Go module cache first.")
    paths = []
    for folder, dirs, names in os.walk(root):
        if standard_library:
            if Path(folder) == root:
                dirs[:] = ["src"]
            elif Path(folder) == root / "src":
                dirs[:] = ["vendor"]
        dirs[:] = [d for d in dirs if d not in (".git", "testdata", "examples")]
        paths.extend(Path(folder, n) for n in names if NOTICE.fullmatch(n))
    if not any(p.name.upper().startswith(("LICENSE", "LICENCE", "COPYING")) for p in paths):
        raise SystemExit(f"Missing license text for {label}. Check the build toolchain and module cache.")
    sections = []
    for path in sorted(paths):
        title = f"{label} / {path.relative_to(root).as_posix()}"
        if path.is_symlink() or not path.is_file():
            raise SystemExit(f"Expected a regular license file for {title}.")
        text = path.read_text(encoding="utf-8").strip()
        if not text:
            raise SystemExit(f"Empty notice for {title}.")
        sections.append(f"=== {title} ===\n\n{text}")
    return "\n\n".join(sections)


def collect(binary: Path) -> str:
    if not binary.is_file():
        raise SystemExit("Missing agentsview-reader executable. Build it first.")
    build = go("version", "-m", "-json", str(binary.resolve()))
    env = go("env", "-json", "GOVERSION", "GOROOT", "GOMODCACHE")
    if build["Path"] != "go.kenn.io/agentsview" or not build.get("Deps"):
        raise SystemExit("Expected an AgentsView reader with embedded Go dependency metadata.")
    if build["GoVersion"] != env["GOVERSION"]:
        raise SystemExit(f"Use {build['GoVersion']} to collect notices for this reader.")
    version = build["GoVersion"].removeprefix("go")
    commit = json.loads((SOURCE / "upstream.json").read_text())["commit"]
    parts = [
        f"AgentsView reader (upstream {commit})\n\n" + (SOURCE / "LICENSE").read_text().strip(),
        notices(Path(env["GOROOT"]), f"Go {version}", standard_library=True),
    ]
    cache = Path(env["GOMODCACHE"])
    for module in sorted(build["Deps"], key=lambda dep: dep["Path"]):
        if "Replace" in module:
            raise SystemExit("Review replaced Go dependencies before distributing this reader.")
        name = f"{module['Path']}@{module['Version']}"
        parts.append(notices(module_dir(cache, name), name))
    return "\n\n".join(parts) + "\n"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("output", type=Path)
    options = parser.parse_args()
    try:
        output = collect(options.binary)
        options.output.write_text(output, encoding="utf-8")
    except (OSError, ValueError, KeyError) as error:
        raise SystemExit(
            f"Could not generate AgentsView notices ({type(error).__name__}). Check inputs and output permissions."
        ) from error
