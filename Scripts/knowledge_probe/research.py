"""Separate roadmaps, source evidence, alternate drafts and experiment status."""
from __future__ import annotations

import json
from pathlib import Path
import re
import subprocess
import zipfile

from lxml import etree
import numpy as np

from signals import sha, tfidf


def slides(path):
    with zipfile.ZipFile(path) as f:
        names = [n for n in f.namelist() if re.fullmatch(r"ppt/slides/slide\d+\.xml", n)]
        for name in sorted(names, key=lambda n: int(re.search(r"\d+", n)[0])):
            if f.getinfo(name).file_size > 8_000_000:
                raise ValueError("Unexpected slide size")
            xml = etree.fromstring(f.read(name), etree.XMLParser(resolve_entities=False, no_network=True))
            yield "\n".join("".join(t.itertext()).strip() for t in xml.iter("{*}p") if "".join(t.itertext()).strip())


def overlaps(a, b):
    def shingles(body):
        s = re.sub(r"\W", "", body)
        return {s[i:i+7] for i in range(len(s)-6)}
    x, y = shingles(a), shingles(b)
    return len(x & y) / max(1, min(len(x), len(y)))


def route_test(modules):
    # Remove the explicit relations from the prediction input. Parent IDs remain the reference.
    questions = [" ".join(m[k] for k in ("name", "question", "problem")) for m in modules]
    papers = [(i, p) for i, m in enumerate(modules) for p in m["papers"]]
    def recover(fields):
        parts = [" ".join(p[k] for k in fields) for _, p in papers]
        x = tfidf(1).fit_transform(questions + parts)
        order = np.argsort(-(x[len(questions):] @ x[:len(questions)].T).toarray(), axis=1)
        return {f"hit_at_{k}": sum(int(target in row[:k]) for (target, _), row in zip(papers, order)) for k in (1,2)}
    return {"candidates": len(modules), "references": len(papers), "title": recover(["title"]),
            "question_and_argument": recover(["question", "contribution", "boundary"])}


def ledger(text):
    rows = {}
    row_count = 0
    headings = {}
    for number, line in enumerate(text.splitlines(), 1):
        if line.startswith("|"):
            cols = [c.strip() for c in line.strip("|").split("|")]
            key = re.match(r"\[?(E\d{3})\b", cols[0]) if len(cols) >= 4 else None
            if key:
                row_count += 1
                for identifier in set(re.findall(r"\bE\d{3}\b", cols[0])):
                    rows.setdefault(identifier, []).append((number, cols[2], cols[3]))
        if match := re.match(r"^#{2,4}\s+(E\d{3})\b", line):
            headings.setdefault(match[1], []).append(line)
    flags, negatives = [], []
    for key, records in rows.items():
        states = {state for _, state, _ in records}
        open_state = any(re.search(r"待跑|未开始|规划|跑中", v) for v in states)
        final = any(re.search("最终结果|完成|已结束", h) for h in headings.get(key, []))
        if len(states) > 1 or (open_state and final):
            flags.append(key)
        if any(re.search(r"作废|推翻|否决|撤销|无效|证伪", state+verdict) for _, state, verdict in records):
            negatives.append(key)
    return {"rows": row_count, "ids": len(rows), "status_review": flags,
            "review_lines": {k: [n for n, _, _ in rows[k]] for k in flags}, "negative_or_retracted": negatives}


def evaluate(root: Path, python: str):
    data = json.loads((root / "research_data.json").read_text())
    modules = data["modules"]
    # Explicit graph edges and inferred candidates are intentionally not counted together.
    links = {(m["id"], p["id"]) for m in modules for p in m["papers"]}
    arxiv = {match[1] for m in modules for p in m["papers"] for src in p.get("sources", [])
             if (match := re.search(r"arxiv\.org/(?:abs|pdf|html)/(\d{4}\.\d+)", src["url"]))}
    pages = json.loads(subprocess.run([python, "-IB", str(Path(__file__).with_name("paper_pages.py")), str(root)],
                                     capture_output=True, check=True, timeout=180).stdout)
    readable = {Path(k).stem: v for k, v in pages.items() if len(v) >= 80}
    page_ids = {re.sub(r"v\d+$", "", k) for k in readable}
    digest = {sha("".join(v.split())) for v in readable.values()}
    deck = next(f for f in root.glob("*.pptx") if not f.is_symlink() and not f.name.startswith("~"))
    new = list(slides(deck))
    old = [s.strip() for s in re.split(r"=== ppt/slides/slide\d+\.xml ===", (root / "ppt.txt").read_text()) if s.strip()]
    text_files = [p for folder in (root, root / "mem-train", root / "mem-train/docs") for p in
                  (folder.rglob("*.md") if folder.name == "docs" else folder.glob("*.md")) if not p.is_symlink()]
    docs = [f.read_text() for f in text_files]
    mentioned_ids = set(re.findall(r"\b\d{4}\.\d{4,5}", "\n".join(docs)))
    return {"markdown_linked_local_papers": len(mentioned_ids & page_ids),
            "pdfs": len(pages), "readable_page_one": len(readable), "unique_page_one": len(digest),
            "linked_arxiv_ids": len(arxiv), "local_arxiv_candidates": len(arxiv & page_ids),
            "verified_in_page_one": sum(any(i in text for text in readable.values()) for i in arxiv & page_ids),
            "md_docs": len(docs), "md_chars": sum(map(len, docs)), "logs_ignored": len(list(root.rglob("*.log"))),
            "slides": len(new), "slide_text_chars": [len(s) for s in new],
            "export_overlap": [overlaps(a,b) for a,b in zip(old,new)],
            "directions": [m["name"] for m in modules], "explicit_paper_links": len(links),
            "problem_method_links": sum(len(m["problems"]) for m in data["methods"]),
            "blind_recovery": route_test(modules),
            "experiments": ledger((root / "mem-train/docs/EXPERIMENTS.md").read_text())}
