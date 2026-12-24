"""Use source sections as labels. Never import or execute the course's TypeScript."""
from __future__ import annotations

from collections import Counter
import json
import re
from pathlib import Path

from lxml import html
import numpy as np

from signals import centrality, fit_predict, grouped, scores


def literal(source: str) -> dict:
    # Only support JSON values, unquoted identifier keys and trailing commas, outside strings.
    block = re.search(r"const\s+lesson\s*:\s*Lesson\s*=\s*(\{.*\})\s*;\s*export default lesson;", source, re.S)
    if block is None:
        raise ValueError("Unknown lesson format")
    value = re.sub(r'"(?:\\.|[^"\\])*"|([a-zA-Z_]\w*)\s*(?=:)|,(?=\s*[\]}])',
                   lambda m: json.dumps(m[1]) if m[1] else ("" if m[0] == "," else m[0]), block[1])
    return json.loads(value)


def sections(item: dict):
    case = item["caseStudy"]
    for text in item["why"]:
        yield "principle", text
    for layer in item["layers"]:
        for text in layer["text"]:
            yield "principle", text
    for text in case["story"]:
        yield "story", text
    for text in case["moves"] + [case["mirror"]]:
        yield "bridge", text


def older(path: Path):
    root = html.fromstring(path.read_text())
    for n, chapter in enumerate(root.xpath('//div[@class="zhang"]')):
        for p in chapter.xpath('./p | ./div[@class="shijian"]/p'):
            text = p.text_content().strip()
            if text:
                role = "principle" if p.getparent() is chapter else (
                    "bridge" if p.get("class") == "pi" else "story")
                yield str(n), role, text


def ranking(rows, margins):
    flat = Counter()
    adjusted = Counter()
    for group in sorted({g for g, _, _ in rows}):
        idx = [i for i, (g, _, _) in enumerate(rows) if g == group]
        sims = centrality([rows[i][2] for i in idx])
        flat[rows[idx[int(np.argmax(sims))]][1]] += 1
        # Emphasize the most central passages among those identified as teaching principles.
        keep = [i for i, j in enumerate(idx) if max(margins[j], key=margins[j].get) == "principle"]
        if not keep:
            adjusted["abstain"] += 1
            continue
        best = max(keep, key=lambda i: sims[i])
        adjusted[rows[idx[best]][1]] += 1
    return {"unweighted_top1": flat, "role_aware_top1": adjusted}


def contextual(rows, weights):
    # In narrative prose, the first commentary following a story can bridge back to the lesson.
    pred = [max(w, key=w.get) for w in weights]
    base = pred.copy()
    for i in range(1, len(rows)):
        if rows[i][0] == rows[i-1][0] and base[i-1] == "story" and base[i] == "principle":
            pred[i] = "bridge"
    return scores([r for _, r, _ in rows], pred)


def evaluate(root: Path):
    items = [literal(f.read_text()) for f in sorted((root / "content/lessons").glob("*.ts"))
             if f.name != "index.ts" and not f.is_symlink()]
    rows = [(item["id"], role, text) for item in items for role, text in sections(item)]
    stats, margins = grouped(rows)
    train_texts = {t for _, _, t in rows}
    out = [(g, r, t) for g, r, t in older(root / "管理心法.html") if t not in train_texts]
    pred, weights = fit_predict([t for _, _, t in rows], [r for _, r, _ in rows], [t for _, _, t in out])
    # Case lookup can still return its parent lesson, without changing the parent topic.
    links = [{"topic": d["title"], "example": d["caseStudy"]["title"],
              "points": [part["heading"] for part in d["layers"]]} for d in items]
    return {"grouped": stats, "with_context": contextual(rows, margins), **ranking(rows, margins), "case_links": links,
            "other_edition": {"count": len(out), "with_context": contextual(out, weights), **scores([r for _, r, _ in out], pred),
                              **ranking(out, weights)}}
