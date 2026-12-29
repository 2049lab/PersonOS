"""Count syntax in the original text of retained inputs, without inferring execution.

Both lists come from local_inputs._messages after _clean has accepted a row.
Path-only, link-only and code-only inputs can be absent from both populations.
"""
from __future__ import annotations

import re
from collections import Counter, defaultdict
from itertools import combinations

_SUFFIXES = "py js jsx ts tsx swift go rs java kt c cpp h sh sql json yaml yml toml md markdown mdx mdown".split()
_COMMANDS = "git npm npx pnpm yarn pytest python python3 pip pip3 uv make bash zsh cargo node swift swiftc xcodebuild docker kubectl".split()
_SUFFIX = re.compile(r"(?<=[\w-])\.((?ai:" + "|".join(_SUFFIXES) + r"))(?![\w/\\@#&=+-]|[.?]\w)")
_COMMAND = re.compile(r"(?m)^[ \t]*(?:\$[ \t]+)?(" + "|".join(_COMMANDS) + r")(?=\s|$)")
_LINK_BODY = r"""[^\s<>\x60"'()\[\]，。、；！？（）【】]+"""
_URL = re.compile(r"(?<![a-z0-9_])(?:https?://|www\.)" + _LINK_BODY, re.I)
_OTHER_URI = re.compile(r"(?:(?<![a-z0-9])[a-z][a-z0-9+.-]+://|(?<![:/])//|(?<![\w.+-])[\w.+-]+@)" + _LINK_BODY, re.I)
_FENCE = re.compile(r"^ {0,3}(\x60{3,}|~{3,})(.*)$")
_BOUNDARY = r"""(?:^|[\s\x60'"(（：])"""
_STRUCTURE = {
    "绝对路径": re.compile(_BOUNDARY + r"(?:[A-Za-z]:[\\/]|/|\\\\)[\w.-]"),
    "相对路径": re.compile(_BOUNDARY + r"(?:\.{1,2}[\\/]|(?!\d|(?i:http)/)[\w.-]+[\\/](?=[\w.-]+[\\/.]))[\w.-]"),
    "主目录路径": re.compile(_BOUNDARY + r"~[/\\][\w.-]"),
}
_ERRORS = {
    "异常类型": re.compile(r"(?m)^[ \t]*(?:[a-zA-Z_]\w*\.)*\w*(?:Error|Exception):"),
    "堆栈回溯": re.compile(r"(?m)^[ \t]*Traceback \(most recent call last\):"),
    "错误前缀": re.compile(r"(?im)(?:^|:\d+:)[ \t]*(?:fatal[ \t]+)?error:"),
    "HTTP 错误状态": re.compile(r"(?i)\bHTTP(?:/\d(?:\.\d)?)?[ \t]+[45]\d{2}\b"),
    "非零退出码": re.compile(r"(?i)\bexit (?:code|status)[:= ]+\-?[1-9]\d*\b"),
}
_KIND = {**dict.fromkeys(("." + s for s in _SUFFIXES), "文件后缀"),
         **dict.fromkeys(_COMMANDS, "命令行"),
         **dict.fromkeys((*_STRUCTURE, "网页链接", "围栏代码块"), "结构"),
         **dict.fromkeys(_ERRORS, "错误格式")}
_QUESTION = re.compile("[?？]")


def _paired_fence(text):
    opening = None
    for line in text.splitlines():
        if match := _FENCE.match(line):
            if opening is None:
                opening = match[1]
            elif match[1].startswith(opening) and not match[2].strip():
                return True
    return False


def _labels(text):
    found = set()
    if _paired_fence(text):
        found.add("围栏代码块")
    text, links = _URL.subn(" ", text)
    if links:
        found.add("网页链接")
    text = _OTHER_URI.sub(" ", text)
    found.update("." + ext.lower() for ext in _SUFFIX.findall(text))
    found.update(_COMMAND.findall(text))
    found.update(name for rules in (_STRUCTURE, _ERRORS) for name, pattern in rules.items() if pattern.search(text))
    return sorted(found)


def mine(structural, events) -> dict:
    """Compare the same retained event multiset, independent of ordering or timestamp ties."""
    keys = Counter()
    counts, rooms = Counter(), defaultdict(set)
    before = after = n = 0
    for at, room, text, mine_flag in structural:
        if mine_flag is not True:
            continue
        if not isinstance(room, str) or not room.strip():
            raise ValueError("Missing input session")
        keys[at, room] += 1
        n += 1
        before += bool(_QUESTION.search(text))
        labels = _labels(text)
        for label in labels:
            counts[label] += 1
            rooms[label].add(room)
        for pair in combinations(labels, 2):
            counts[pair] += 1
            rooms[pair].add(room)
    session_count = len({room for _, room in keys})
    for at, room, text, mine_flag in events:
        if mine_flag is True:
            keys[at, room] -= 1
            after += bool(_QUESTION.search(text))
    if any(keys.values()):
        raise ValueError("Agent sample mismatch")
    signals, pairs = [], []
    for key, count in counts.items():
        record = dict(n=count, rooms=len(rooms[key]))
        if isinstance(key, str):
            signals.append(dict(kind=_KIND[key], label=key, **record))
        else:
            pairs.append(dict(a=key[0], b=key[1], **record))
    signals.sort(key=lambda v: (-v["n"], -v["rooms"], v["label"]))
    pairs.sort(key=lambda v: (-v["n"], -v["rooms"], v["a"], v["b"]))
    return dict(n=n, rooms=session_count, signals=signals, pairs=pairs, questions=dict(before=before, after=after))
