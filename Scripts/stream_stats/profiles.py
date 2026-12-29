"""Source-specific counts from (UTC seconds, thread, text, included) rows."""

from __future__ import annotations

from collections import Counter, defaultdict
import re

_URL = re.compile(r"https?://[^\s]+", re.I)
_PATH = re.compile(r"""(?:^|[\s\x60'"(（：])(?:~?[/\\]|\.\.?[/\\]|[A-Za-z]:[/\\]|[\w.-]+[/\\])[\w.-]""")
_COMMAND = re.compile(r"(?m)^[ \t]*(?:\$ )?(?:git|npm|pytest|python3?|pip|uv|make|bash|cargo)(?=\s|$)")
_HEADING = re.compile(r"(?m)^ {0,3}#{1,6}[ \t]+(\S[^\r\n]*)")
_FENCE = re.compile(r"(?ms)^ {0,3}(\x60{3,}|~{3,})[^\n]*\n.*?^ {0,3}\1[ \t]*\r?$")


def extra(kind: str, events: list[tuple[float, str, str, bool]], *, structure=None) -> list[dict]:
    """Return counts only. IM uses both directions. Other sources use included rows."""
    rows = []
    texts = [text for _, _, text, included in events if included]

    def add(label, hits, total, unit, rule):
        rows.append(dict(label=label, hits=hits, total=total, unit=unit, rule=rule))

    def match(label, pattern, rule):
        regex = re.compile(pattern)
        unit = {"document": "篇", "speech": "段"}.get(kind, "条")
        add(label, sum(bool(regex.search(t)) for t in texts), len(texts), unit, rule)

    if kind in ("im", "agent", "prompt"):
        # Stable sorting preserves input order for ties. Unknown threads are never pooled.
        groups = defaultdict(list)
        for _, thread, text, own in sorted(events, key=lambda e: e[0]):
            if thread.strip() and (kind == "im" or own):
                groups[thread].append(own if kind == "im" else text)
        threads = list(groups.values())

    if kind == "im":
        pairs = [(a, b) for flags in threads for a, b in zip(flags, flags[1:])]
        add("本人发出", len(texts), len(events), "条", "本人发送的消息占全部消息")
        add("收发交替", sum(a != b for a, b in pairs), len(pairs), "对", "同一已知会话内相邻两条一收一发")
        add("本人连发", sum(a and b for a, b in pairs), len(pairs), "对", "同一已知会话内相邻两条均由本人发出")
        add("有收有发", sum(any(t) and not all(t) for t in threads), len(threads), "个会话", "已知会话内收发各至少一条")
    elif kind in ("agent", "prompt"):
        if kind == "agent":
            clean = texts
            if structure is not None:
                texts = [t for _, _, t, own in structure if own]
                if len(texts) != len(clean):
                    raise ValueError("Missing agent structure")
            hits = sum(bool(_PATH.search(_URL.sub("", t))) for t in texts)
            add("路径写法", hits, len(texts), "条", "去掉网页链接后含绝对或相对路径写法")
            match("代码文件后缀", r"(?i)[\w-]+\.(?:py|jsx?|tsx?|swift|go|rs|java)\b",
                  "含 py、js、jsx、ts、tsx、swift、go、rs 或 java 文件名后缀")
            match("命令行写法", _COMMAND, "行首可带 $，以 git、npm、pytest、python、python3、pip、uv、make、bash 或 cargo 开头")
            texts = clean
        match("带问号", r"[?？]", "输入含中文或英文问号")
        match("重试字样", r"(?i)重试|再试|再跑|重新跑|\b(?:retry|rerun|try again)\b", "含重试、再试、再跑、重新跑、retry、rerun 或 try again")
        add("多次输入", sum(len(t) >= 2 for t in threads), len(threads), "个会话", "已知会话内本人输入至少两条")
        later = [text for t in threads for text in t[1:]]
        add("后续带问号", sum("?" in t or "？" in t for t in later), len(later), "条", "每个已知会话去掉本人首条输入后，余下输入含问号")
    elif kind == "document":
        match("标题行", _HEADING, "含一至六个井号加空格的标题行")
        match("网页链接", _URL, "正文含 HTTP 或 HTTPS 链接")
        match("围栏代码块", _FENCE, "含成对的三枚或更多反引号或波浪号围栏")
        match("列表行", r"(?m)^[ \t]*(?:[-+*]|\d+[.)、])[ \t]+\S", "含以减号、加号、星号或数字加标点及空格开头的列表行")
        sequences = Counter(tuple(h.strip() for h in titles) for t in texts
                            if len(titles := _HEADING.findall(t)) >= 2)
        add("重复标题序列", sum(n for n in sequences.values() if n > 1), sum(sequences.values()), "篇",
            "至少两个标题的正文中，去首尾空白后全部标题文字与顺序和另一篇相同")
    elif kind == "speech":
        match("相邻口头词重复", r"(嗯|啊|呃|那个|就是|然后)[\s，,。…、]*\1", "段内嗯、啊、呃、那个、就是或然后相邻重复，允许空白或标点")
        match("转折字样", r"但是|不过|可是|然而", "段内出现但是、不过、可是或然而")
    else:
        raise ValueError("Unsupported source kind")
    return rows
