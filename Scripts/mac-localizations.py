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
# Only simple string interpolations are supported. Nested calls can be
# factored into a local String before localization.
INSERT = re.compile(r'\\\((?:[^()\n]|\([^()\n]*\))+\)')
SLOT = re.compile(r'%(?:(\d+)\$)?@')


def unique(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate key: {key}")
        result[key] = value
    return result


# Only enforce complete coverage on the UI surfaces migrated so far.
# Navigation IDs, imports and messages from other devices are not UI keys.
COVERED = {
    "AgentSetup", "AppLock", "AppUpdates", "AppUpdatePolicy", "AppUpdateSettings",
    "AutoLock", "Composer", "Controls", "LockScreen", "MonthCalendar", "NavigationTitles",
    "SetupPanel", "Shell", "TimelineFilters", "WelcomeExamples", "WelcomeFilm",
    "WelcomeScene", "WelcomeSources", "AccessSettings", "RemoteSettings",
    "SyncStatusView", "SyncNodeSnapshot", "AutomaticReadSettings", "AgentTrustSettings",
}
HAN = re.compile(r"[\u3400-\u9fff]")


def source_keys(audit=False):
    keys = set()
    for folder in ("App", "Access", "Insights", "Shared"):
        for path in (ROOT / folder).glob("*.swift"):
            source = path.read_text(encoding="utf-8")
            covered = []
            for call in CALL.finditer(source):
                literal = LITERAL.match(source, call.end())
                location = f"{path.name}:{source.count(chr(10), 0, call.start()) + 1}"
                if not literal:
                    raise ValueError(f"{location}: use a literal localization key")
                covered.append((call.start(), literal.end()))
                key = INSERT.sub("%@", literal.group(1))
                try:
                    keys.add(json.loads('"' + key + '"'))
                except ValueError as error:
                    raise ValueError(f"{location}: unsupported interpolation or escape") from error
            if audit and path.stem in COVERED:
                for start, end in reversed(covered):
                    source = source[:start] + source[end:]
                for line, code in enumerate(source.splitlines(), 1):
                    if any(HAN.search(token) for token in re.findall(r'"([^"\n]*)"', code)):
                        raise ValueError(f"{path.name}:{line}: unlocalized Chinese string")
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
        if not isinstance(text, str) or not text.strip() or HAN.search(text) or text == original[key]:
            raise ValueError(f"{name}: missing English translation for {key}")
        if slots(original[key]) != slots(text):
            raise ValueError(f"{name}: placeholder mismatch for {key}")
    return values


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, help="staged Mac app Resources directory")
    parser.add_argument("--audit", action="store_true", help="also flag untranslated literals in migrated views")
    args = parser.parse_args()
    info = plistlib.loads((ROOT / "Info.plist").read_bytes())
    if info["CFBundleDevelopmentRegion"] != "en":
        raise ValueError("unsupported languages must fall back to English")
    chinese = {
        "Localizable": {key: key for key in source_keys(args.audit)},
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
