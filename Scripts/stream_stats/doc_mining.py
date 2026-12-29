"""Offline document statistics. Each corpus is reference material, never an authorship claim."""
from __future__ import annotations

import heapq
import html
import math
import re
import zlib
from collections import Counter, defaultdict, deque
from contextlib import closing
from datetime import datetime

from library_docs import body_without_heading, clean
from local_inputs import sources
from measure import ENGLISH, HAN, normalize

MAX_BODY = 32_000
STRUCTURAL = {"健康记录", "通讯录"}
FORMATS = STRUCTURAL | {"邮件", "短信", "笔记", "浏览器书签", "日历", "会议转写", "表格"}
PREFIX = {"文件": "file-", "文件夹": "file-", "本地文件夹": "folder-", **dict.fromkeys(FORMATS, "record-")}
HEADERS = re.compile(r"(?im)^[ \t]*(?:发件人|收件人|号码|方向|时间|from|to|cc|bcc|sender|tel|email|地址|姓名)[：:].*$")


_FENCE = re.compile(r"^[ \t]*(?:>[ \t]*)*(\x60{3,}|~{3,})")
_HIDDEN = re.compile(r"(?is)<!--.*?(?:-->|\Z)|<(script|style|pre|code)\b[^>]*>.*?(?:</\1\s*>|\Z)")
_LINK = re.compile(r"(!?)\[([^\]\n]{0,512})\](?:\((?:[^()\n]|\([^()\n]*\))*\)|\[[^\]\n]{0,512}\])")
_INLINE = re.compile(r"\x60+[^\x60\n]*\x60+|<[^<>\n]+>|!\[[^\]\n]*\]|\{\{[^{}\n]*\}\}")
_PATH = re.compile(
    r"(?i)(?:\b(?:https?|ftp|file|mailto|data):|www\.)[^\s，。；]+"
    r"|(?<!\w)(?:[a-z]:|\.{1,2}|~)?[/\\][^\s，。；]+"
    r"|(?<!\w)[\w.-]{1,128}[/\\][\w.-]{1,256}(?:[/\\]|\.)[^\s，。；]*"
    r"|(?<!\w)(?:[a-z0-9-]{1,63}\.){1,8}[a-z]{2,24}/[^\s，。；]*")
_MARK = re.compile(r"(?m)^[ \t]*(?:#{1,6}|[-*+>]+|\d+[.)])[ \t]+|[*~|#]+|_{2,}|(?<!\w)_(?!_)|_(?!\w)")


def _visible(raw):
    """Strip markup before flattening lines. Never dereference a link or include an image label."""
    lines = raw.lstrip("\ufeff\r\n").splitlines()
    if lines and lines[0].strip() == "---":
        for i, line in enumerate(lines[1:128], 1):
            if line.strip() in ("---", "..."):
                lines = lines[i+1:]
                break
    visible, fence = [], ""
    for line in lines:
        marker = _FENCE.match(line)
        if fence:
            if marker and marker[1].startswith(fence) and not line[marker.end():].strip():
                fence = ""
        elif marker:
            fence = marker[1]
        elif not line.startswith(("    ", "\t")) and not re.match(r"^ {0,3}\[[^]]+\]:", line):
            visible.append(line)
    text = _HIDDEN.sub(" ", html.unescape("\n".join(visible)))
    text = _LINK.sub(lambda m: " " if m[1] else m[2], text)
    text = _INLINE.sub(" ", text)
    return _MARK.sub(" ", _PATH.sub(" ", text)).strip()


def _phrases(runs):
    """Prefer bounded runs or repeated 3–5 character spans with varying neighbors on both sides."""
    candidates = {s for s in runs if 3 <= len(s) <= 5}
    seen, multi_left, multi_right = {}, set(), set()
    for s in runs:
        if len(s) <= 5:
            continue
        for width in (5, 4, 3):
            for i in range(len(s)-width+1):
                w = s[i:i+width]
                if w in candidates:
                    continue
                left, right = s[i-1] if i else "", s[i+width:i+width+1]
                previous = seen.setdefault(w, (left, right))
                if previous[0] != left:
                    multi_left.add(w)
                if previous[1] != right:
                    multi_right.add(w)
                if w in multi_left and w in multi_right:
                    candidates.add(w)
    return candidates


def _tokens(text):
    counts = Counter(ENGLISH.findall(text))
    runs = HAN.findall(text)
    phrases = _phrases(runs)
    for run in runs:
        i = 0
        while i < len(run)-1:
            word = next((run[i:i+w] for w in (5, 4, 3) if i+w <= len(run) and run[i:i+w] in phrases), None)
            if word:
                counts[word] += 1
                i += len(word)
            else:
                if not any(run[i+1:i+1+w] in phrases for w in (5, 4, 3)):
                    counts[run[i:i+2]] += 1
                i += 1
    return counts


def _sketch(text):
    sample = text[:4096]
    hashes = {zlib.crc32(sample[i:i+5].encode()) for i in range(len(sample)-4)}
    return frozenset(heapq.nsmallest(96, hashes))


def _near(rows):
    """Screened sketch similarity, not an assertion that the source documents are identical."""
    size = len(rows)
    buckets = defaultdict(lambda: deque(maxlen=32))
    seen, count = 0, 0
    top = []
    for index, (name, sketch) in enumerate(rows):
        anchors = sorted(sketch)[:4]
        candidates = range(index) if size <= 160 else sorted({k for h in anchors for k in buckets[h]})
        for j in candidates:
            prev, old = rows[j]
            seen += 1
            common = len(old & sketch)
            score = common / (len(old) + len(sketch) - common)
            if score >= 0.8:
                count += 1
                heapq.heappush(top, (round(score, 6), prev, name))
                if len(top) > 40:
                    heapq.heappop(top)
        for h in anchors:
            buckets[h].append(index)
    return dict(eligible=size, possible=size * (size-1) // 2, compared=seen, count=count,
                pairs=[dict(a=a, b=b, score=s) for s, a, b in sorted(top, key=lambda r: (-r[0], r[1], r[2]))])


def mine(docs):
    """Rows are (instant, opaque ID, title, body). Only the ordinal, counts and short terms leave here."""
    df, both, blind = Counter(), Counter(), Counter()
    chars = titled = truncated = blind_docs = 0
    retained, sketches = [], []
    items = sorted(docs)
    for index, (_, _, title, raw) in enumerate(items, 1):
        label = f"D{index:03d}"
        truncated += len(raw) > MAX_BODY
        title = normalize(clean(_visible(title[:512])))
        text = body_without_heading(title, _visible(raw[:MAX_BODY]))
        text = normalize(clean(HEADERS.sub("", text)))
        if not text:
            continue
        chars += len(text)
        terms = _tokens(text)
        df.update(terms.keys())
        if title:
            titled += 1
            headings = _tokens(title)
            headings.update(w for w in terms if not w.isascii() and w in title)
            missed = terms.keys() - headings.keys()
            blind_docs += bool(missed)
            blind.update(missed)
            both.update(terms.keys() & headings.keys())
        retained.append((label, terms))
        if len(text) >= 64:
            sketches.append((label, _sketch(text)))
    n = len(retained)

    def top(counts):
        return [dict(word=w, df=df[w], both=both[w], blind=blind[w])
                for w in heapq.nsmallest(80, counts, key=lambda w: (-counts[w], -df[w], w))]

    tfidf = []
    for label, counts in retained:
        features = ((-(1 + math.log(tf)) * (1 + math.log((1+n)/(1+df[w]))), w, tf) for w, tf in counts.items())
        terms = [dict(word=w, tf=tf, score=round(-score, 6)) for score, w, tf in heapq.nsmallest(6, features)]
        tfidf.append(dict(doc=label, terms=terms))
    return dict(n=len(items), bodies=n, titled=titled, chars=chars, truncated=truncated, vocab=len(df), suppressed=[],
                blind_docs=blind_docs, terms=top(df), blind=top(blind), tfidf=tfidf, near=_near(sketches))


def _marks(support, archive):
    registry = support / "PersonOS.sqlite3"
    store = archive / "kristal.db"
    if registry.is_symlink() or archive.is_symlink() or store.is_symlink() or support.is_symlink():
        raise PermissionError("Unexpected import location")
    if not registry.is_file() or not store.is_file():
        return {}
    with closing(sources.readonly(registry)) as db:
        db.execute("BEGIN")
        if "files" in sources._paused_inputs(db):
            return {}
        if not db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='import_marks'").fetchone():
            return {}
        return dict(db.execute("SELECT item,digest FROM import_marks"))


def imports(support, archive):
    """Intersect current SDK grants with the local import ledger. No attachments or secondary stores."""
    before = _marks(support, archive)
    if not before:
        return {}
    grouped = defaultdict(list)
    totals, seen = Counter(), set()
    for item in sources.original_items(archive):
        meta = item.get("metadata") or {}
        key, name = meta.get("id"), meta.get("source")
        if (item.get("visibility") not in ("app", "domain") or item.get("withheld")
                or item.get("kind") != "document" or item.get("subtype") != "doc"
                or meta.get("channel") != "files" or meta.get("kind") != "file"
                or name not in PREFIX or not isinstance(key, str) or key not in before or not key.startswith(PREFIX[name])
                or item.get("external_id") != "po-" + sources.digest(key) or key in seen):
            continue
        seen.add(key)
        totals[name] += 1
        if name in STRUCTURAL:
            continue
        payload = item.get("payload") or {}
        body = sources.plain(b for b in payload.get("content", []) if b.get("type") == "text")
        title = "" if name in ("邮件", "短信") else payload.get("title") or ""
        stamp = datetime.fromisoformat(item["occurred_at"].replace("Z", "+00:00"))
        if stamp.tzinfo is not None:
            grouped[name].append((stamp.timestamp(), key, title, body))
    result = {name: dict(n=totals[name], structural=name in STRUCTURAL,
                         mine=None if name in STRUCTURAL else mine(grouped[name])) for name in sorted(totals)}
    if _marks(support, archive) != before:
        raise PermissionError("Import scope changed")
    return result
