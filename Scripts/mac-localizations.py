#!/usr/bin/env python3
"""Validate bilingual Mac resources and stage native .lproj bundles.

Use String(localized: "中文") for a complete UI phrase. Keep interpolations
String-valued (e.g. a formatted count) and put %@ in the English catalog for
each one. The original copy remains readable even in unbundled executables.
"""
import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import plistlib
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "Mac/Resources/Localization"
CALL = re.compile(r'\bString\(\s*localized:\s*')
LITERAL = re.compile(r'"((?:[^"\\\n]|\\.)*)"\s*\)')
SLOT = re.compile(r'%(?:(\d+)\$)?@')
HAN = re.compile(r"[\u3400-\u9fff]")
# Localized UI may be compiled into the main executable, its helpers or the
# widget. The shared AppleSync/Cloud/Link sources also run without this bundle.
TREES = ("Mac", "AppleSync", "Cloud", "Link", "Widgets")
TABLES = {"InfoPlist", "CloudPreview"}


def unique(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate key: {key}")
        result[key] = value
    return result


def load(path):
    return json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique)


def key_for(literal):
    """Normalize interpolation without mistaking a nested call for another slot."""
    result = []
    index = 0
    while index < len(literal):
        if literal.startswith(r'\(', index):
            index += 2
            depth = 1
            while depth and index < len(literal):
                depth += (literal[index] == "(") - (literal[index] == ")")
                index += 1
            if depth:
                raise ValueError("unterminated interpolation")
            result.append("%@")
        else:
            width = 2 if literal[index] == "\\" else 1
            result.append(literal[index:index + width])
            index += width
    return json.loads('"' + "".join(result) + '"')


def swift_files():
    for tree in TREES:
        for path in sorted((ROOT / tree).rglob("*.swift")):
            if not any(p in path.relative_to(ROOT).parts for p in ("node_modules", ".build", ".git", "Tests")):
                yield path


def scan():
    """Return the localization keys and every remaining line containing Han text.

    Inspect whole source lines after removing ONLY the localized literals.
    This includes enum values, multi-line strings and comparisons adjacent
    to translated text. Report them for review instead of rewriting them.
    """
    keys = defaultdict(set)
    leftovers = []
    for path in swift_files():
        filename = path.relative_to(ROOT).as_posix()
        for line_number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if line.lstrip().startswith(("//", "/*", "*")):
                continue
            start = 0
            pieces = []
            while call := CALL.search(line, start):
                literal = LITERAL.match(line, call.end())
                if not literal:
                    raise ValueError(f"{filename}:{line_number}: use a single-line literal localization key")
                pieces.append(line[start:call.start()] + "<UI>")
                keys[key_for(literal.group(1))].add(filename)
                start = literal.end()
            rest = "".join(pieces) + line[start:]
            if HAN.search(rest):
                leftovers.append((filename, line_number, rest.strip()))
    return keys, leftovers


def web_files():
    for tree in ("Mac/Chat", "Mac/Kristal"):
        for path in sorted((ROOT / tree).rglob("*")):
            if path.suffix in {".html", ".js", ".ts", ".tsx", ".css"} and not {
                "node_modules", "dist", ".build", "vendor"
            }.intersection(path.relative_to(ROOT).parts):
                yield path


def auxiliary_lines():
    # Include independent readers and the Mac inputs from the pinned Hub checkout.
    # These are reviewed separately from the native bundle's localization keys.
    paths = list(web_files()) + sorted((ROOT / "Hub/connectors").glob("*/mac/*.swift"))
    for path in paths:
        for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if HAN.search(line) and not line.lstrip().startswith(("//", "/*", "*")):
                yield path.relative_to(ROOT).as_posix(), n, line.strip()


def review(lines, strict, inventory):
    # Match complete source lines with translated literals removed, not source
    # positions. A new occurrence of a known line still requires review.
    reviewed = defaultdict(list)
    manifest = CATALOG / "Retained.tsv"
    for row in manifest.read_text(encoding="utf-8").splitlines():
        file, reason, line = row.split("\t", 2)
        if not reason or not line:
            raise ValueError("invalid retained line: " + row)
        reviewed[(file, line)].append(reason)

    report, problems = [], []
    counts = Counter()
    for file, n, line in lines:
        reasons = reviewed[(file, line)]
        reason = reasons.pop(0) if reasons else "UNREVIEWED"
        counts[reason] += 1
        report.append(f"{file}\t{n}\t{reason}\t{line}\n")
        if reason == "UNREVIEWED":
            problems.append(f"{file}:{n} unreviewed: {line}")
    for (file, line), reasons in reviewed.items():
        if reasons and (not file.startswith("Hub/") or (ROOT / "Hub/connectors").is_dir()):
            problems.append(f"{file} stale review: {line}")
    if inventory:
        inventory.write_text("".join(report), encoding="utf-8")
    print(f"Inventory: {len(report)} lines: {dict(sorted(counts.items()))}")
    if strict and problems:
        raise ValueError("\n".join(problems))


def compiled_keys(directory, keys):
    # Swift's compiler infers interpolation types. Verify that a formatting
    # change hasn't silently produced a %lld key where the catalog uses %@.
    generated = {
        item["key"] for path in directory.glob("*.stringsdata")
        for item in load(path)["tables"].get("Localizable", [])
    }
    if not generated:
        raise ValueError("no Swift localization data")
    unknown = sorted(k for k in generated - keys.keys() if HAN.search(k))
    if unknown:
        raise ValueError(f"missing compiler-generated keys: {unknown}")
    matched = generated & keys.keys()
    print(f"Swift confirmed {len(matched)} catalog keys")


def slots(text):
    matches = SLOT.findall(text)
    if "%" in SLOT.sub("", text) or (any(matches) and not all(matches)):
        raise ValueError(f"invalid format: {text}")
    return Counter(int(slot) if slot else i for i, slot in enumerate(matches, 1))


def translations():
    words = {}
    for path in sorted(CATALOG.glob("*.en.json")):
        if path.name.split(".")[0] in TABLES:
            continue
        for key, text in load(path).items():
            if key in words:
                raise ValueError(f"{path.name}: duplicate UI key {key}")
            words[key] = text
    return words


def check(name, original):
    values = translations() if name == "Localizable" else load(CATALOG / f"{name}.en.json")
    missing = original.keys() - values.keys()
    stale = values.keys() - original.keys()
    if missing or stale:
        raise ValueError(f"{name}: missing {sorted(missing)}, unused {sorted(stale)}")
    for key, text in values.items():
        if not isinstance(text, str) or not text.strip() or HAN.search(text) or text == original[key]:
            raise ValueError(f"{name}: missing English translation for {key}")
        if slots(original[key]) != slots(text):
            raise ValueError(f"{name}: placeholder mismatch for {key}")
    return values


def validate_and_stage(keys, output, target):
    info = plistlib.loads((ROOT / "Mac/Info.plist").read_bytes())
    if info["CFBundleDevelopmentRegion"] != "en":
        raise ValueError("unsupported languages must fall back to English")
    chinese = {
        "Localizable": {key: key for key in keys},
        "InfoPlist": {key: value for key, value in info.items() if key.endswith("UsageDescription")},
    }
    preview = ROOT / "Hub/connectors/cloud-apps/resources/catalog.json"
    if preview.is_file():
        chinese["CloudPreview"] = {
            entry["preview"]: entry["preview"] for app in load(preview)
            for entry in (app, app.get("hosted", {})) if entry.get("preview")
        }
    elif output and target == "mac":
        raise ValueError("missing the pinned Hub cloud catalog")
    english = {name: check(name, values) for name, values in chinese.items()}
    if target == "widget":
        info = plistlib.loads((ROOT / "Widgets/Info.plist").read_bytes())
        if info["CFBundleDevelopmentRegion"] != "en":
            raise ValueError("widget must fall back to English")
    if target != "mac":
        source = {"widget": "Widgets/PersonOSWidget.swift", "sayver": "Mac/App/SayverSyncSettings.swift"}[target]
        for tables in (chinese, english):
            subset = {k: v for k, v in tables["Localizable"].items() if source in keys[k]}
            if not subset:
                raise ValueError(f"no localized strings for {source}")
            tables.clear()
            tables["Localizable"] = subset
            if target == "sayver":
                name = subset["Sayver 同步设置"]
                tables["InfoPlist"] = {"CFBundleName": name, "CFBundleDisplayName": name}
    if output:
        # Preserve the existing Simplified Chinese copy for every Chinese locale.
        for locale, tables in (("en", english), ("zh-Hans", chinese), ("zh-Hant", chinese)):
            directory = output / (locale + ".lproj")
            directory.mkdir(parents=True, exist_ok=True)
            for name, values in tables.items():
                file = directory / (name + ".strings")
                file.write_bytes(plistlib.dumps(values, fmt=plistlib.FMT_BINARY))
                if plistlib.loads(file.read_bytes()) != values:
                    raise ValueError(f"invalid staged strings: {file}")
    print(f"Mac localization ({target}): " + ", ".join(f"{len(data)} {name}" for name, data in chinese.items()))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, help="staged Mac app Resources directory")
    parser.add_argument("--target", choices=("mac", "widget", "sayver"), default="mac")
    parser.add_argument("--audit", action="store_true", help="check remaining Chinese against the reviewed inventory")
    parser.add_argument("--compiled", type=Path, help="verify Xcode .stringsdata for this build")
    parser.add_argument("--inventory", type=Path, help="write every unwrapped Han line with file and line number")
    args = parser.parse_args()
    keys, leftovers = scan()
    if args.audit or args.inventory:
        print(f"Swift: {sum(1 for _ in swift_files())} files, {len(leftovers)} retained Han lines")
        review(leftovers + list(auxiliary_lines()), args.audit, args.inventory)
    if args.compiled:
        compiled_keys(args.compiled, keys)
    validate_and_stage(keys, args.output, args.target)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as error:
        sys.exit(str(error))
