"""Read authorized document collections as material, without assigning authorship."""
from __future__ import annotations

import re
from datetime import datetime
from pathlib import Path

from local_inputs import sources

PRIVATE = re.compile(r"(?im)^.*(?:密码|口令|密钥|私钥|验证码|身份证|银行卡|手机号|护照|api.?key|password|secret|"
                     r"bearer |authorization:|private key|access.?token|refresh.?token|cookie:|BEGIN [A-Z ]*KEY).*$")
NOISE = re.compile(r"(?i)https?://\S+|www\.\S+|[a-z0-9._+-]{1,128}@\S+|[a-z0-9_-]{20,}|(?:ak|sk)[_-]\S+|\b\d{6,}\b")


def clean(text):
    return NOISE.sub(" ", PRIVATE.sub("", text)).strip()


def body_without_heading(title, raw):
    from measure import normalize
    first, _, rest = raw.strip().partition("\n")
    return rest if normalize(first.strip().lstrip("#").strip()) == normalize(title) else raw


def documents(support: Path, archive: Path):
    for name, folder, allowed in sources.libraries(support, archive, include_collections=False):
        if name != "REDoc" or allowed is None:
            continue
        rows = []
        for item in sources.original_items(folder):
            if (item.get("kind") != "document" or not item.get("external_id")
                    or item.get("visibility") not in ("app", "domain") or item.get("withheld")):
                continue
            if item["external_id"] not in allowed:
                continue
            body = sources.plain(item["payload"].get("content", ()))
            title = clean(item["payload"].get("title") or "")
            stamp = datetime.fromisoformat(item["occurred_at"].replace("Z", "+00:00"))
            if stamp.tzinfo is not None and (body.strip() or title):
                rows.append((stamp.timestamp(), sources.digest(item["external_id"]), title, body))
        if rows:
            yield name, sorted(rows)



def title_body_counts(docs, words):
    """Compare title vocabulary with body presence on the same set of dated, titled documents."""
    from collections import Counter
    from measure import normalize, hits

    body = Counter()
    both = Counter()
    # Precompile a lookahead per width so overlapping Han terms of any length can match.
    patterns = []
    for size in range(2, 6):
        terms = sorted(w for w in words if len(w) == size and not w.isascii())
        if terms:
            patterns.append(re.compile("(?=(" + "|".join(map(re.escape, terms)) + "))"))
    latin = re.compile(r"(?<![a-z0-9_])[a-z]{2,16}(?![a-z0-9_])")
    for _, _, title, raw in docs:
        if not title:
            continue
        text = normalize(clean(body_without_heading(title, raw)))
        found = {w for w in latin.findall(text) if w in words}
        for pattern in patterns:
            found.update(pattern.findall(text))
        body.update(found)
        both.update(found.intersection(hits(normalize(title), words)))
    return {w: dict(body=body[w], both=both[w]) for w in words}
