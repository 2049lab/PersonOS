#!/usr/bin/env python3
"""Check Mac strings, then optionally stage native resources in Contents/Resources.

Use String(localized: "中文") in Swift. Keep interpolations String-valued
(e.g. a formatted count) and put %@ in the catalog for each one. Use a
complete sentence so translators can reorder arguments with %2$@ etc.
The original Chinese doubles as a readable fallback for unbundled builds.
"""
import argparse
from collections import Counter
import json
from pathlib import Path
import plistlib
import re
import sys

ROOT = Path(__file__).resolve().parents[1] / "Mac"
CATALOG = ROOT / "Resources/Localization"
CALL = re.compile(r'\bString\(\s*localized:\s*')
LITERAL = re.compile(r'"((?:[^"\\\n]|\\.)*)"\s*\)')
INSERT = re.compile(r'\\\((?:[^()\n]|\([^()\n]*\))+\)')
SLOT = re.compile(r'%(?:(\d+)\$)?@')


def unique(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate key: {key}")
        result[key] = value
    return result


def source_keys():
    keys = set()
    for folder in ("App", "Access", "Insights"):
        for path in (ROOT / folder).glob("*.swift"):
            source = path.read_text(encoding="utf-8")
            for call in CALL.finditer(source):
                literal = LITERAL.match(source, call.end())
                location = f"{path.name}:{source.count(chr(10), 0, call.start()) + 1}"
                if not literal:
                    raise ValueError(f"{location}: use a literal localization key")
                key = INSERT.sub("%@", literal.group(1))
                try:
                    keys.add(json.loads('"' + key + '"'))
                except ValueError as error:
                    raise ValueError(f"{location}: unsupported interpolation or escape") from error
    return keys


def slots(text):
    matches = SLOT.findall(text)
    if "%" in SLOT.sub("", text) or (any(matches) and not all(matches)):
        raise ValueError(f"invalid format: {text}")
    return Counter(int(slot) if slot else i for i, slot in enumerate(matches, 1))


def check(name, original):
    values = json.loads((CATALOG / f"{name}.en.json").read_text(encoding="utf-8"), object_pairs_hook=unique)
    missing = original.keys() - values.keys()
    stale = values.keys() - original.keys()
    if missing or stale:
        raise ValueError(f"{name}: missing {sorted(missing)}, unused {sorted(stale)}")
    for key, text in values.items():
        if not isinstance(text, str) or not text.strip() or re.search(r"[\u3400-\u9fff]", text):
            raise ValueError(f"{name}: missing English translation for {key}")
        if slots(original[key]) != slots(text):
            raise ValueError(f"{name}: placeholder mismatch for {key}")
    return values


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, help="staged Mac app Resources directory")
    args = parser.parse_args()
    info = plistlib.loads((ROOT / "Info.plist").read_bytes())
    if info["CFBundleDevelopmentRegion"] != "en":
        raise ValueError("unsupported languages must fall back to English")
    chinese = {
        "Localizable": {key: key for key in source_keys()},
        "InfoPlist": {key: value for key, value in info.items() if key.endswith("UsageDescription")},
    }
    english = {name: check(name, values) for name, values in chinese.items()}
    if args.output:
        # Preserve the existing Simplified Chinese copy for every Chinese locale.
        for locale, tables in (("en", english), ("zh-Hans", chinese), ("zh-Hant", chinese)):
            directory = args.output / (locale + ".lproj")
            directory.mkdir(parents=True, exist_ok=True)
            for name, values in tables.items():
                (directory / (name + ".strings")).write_bytes(plistlib.dumps(values, fmt=plistlib.FMT_BINARY))
    print(f"Mac localization: {len(chinese['Localizable'])} UI keys, {len(chinese['InfoPlist'])} permission prompts")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as error:
        sys.exit(str(error))
