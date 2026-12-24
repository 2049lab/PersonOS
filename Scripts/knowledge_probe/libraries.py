"""Test extractive previews, link recovery and folder routing on independent notes and lessons."""
from __future__ import annotations

from collections import Counter, defaultdict
import json
from pathlib import Path
import re
from urllib.parse import unquote

from lxml import html
import numpy as np

from signals import clean_markdown, grouped, near_groups, tfidf


def preview(text: str, budget: int) -> str:
    """Extract passages near a heading or definition, then cover dispersed windows."""
    if len(text) <= budget:
        return text
    blocks = []
    for match in re.finditer(r"(?m)^[ \t]*(?:#{1,5}\s+|[^\n。]{1,30}(?:指的是|定义为|是指|表示|意味着))", text):
        blocks.append((match.start(), min(match.start()+64, text.find("\n",match.end())
                                           if "\n" in text[match.end():] else len(text))))
    chosen = set(range(min(budget//4, 96)))
    for start, end in blocks:
        chosen.update(range(start, min(end, start+max(0, int(budget*.6)-len(chosen)))))
    radius = max(1, (budget-len(chosen))//8)
    for center in (len(text)//4, len(text)//2, 3*len(text)//4, len(text)-radius):
        chosen.update(range(max(0, center-radius), min(len(text), center+radius)))
    if len(chosen) < budget:
        for i in range(len(text)):
            chosen.add(i)
            if len(chosen) == budget:
                break
    # Separate disjoint passages to prevent artificial cross-window terms.
    out = []
    last = -1
    for i in sorted(chosen)[:budget]:
        if i != last+1:
            out.append("\n")
        out.append(text[i])
        last = i
    return "".join(out)


def evaluate_quant(root: Path, cards: Path, forum: Path | None):
    points = []
    planned = 0
    for name in json.loads((root / "course.json").read_text())["volume_files"]:
        if Path(name).name != name or (root / name).is_symlink():
            raise ValueError("Unexpected course file")
        for chapter in json.loads((root / name).read_text())["chapters"]:
            for p in chapter["knowledge_points"]:
                if p["status"] != "ready" or not p.get("body_html"):
                    planned += 1
                    continue
                tree = html.fragment_fromstring(p["body_html"], create_parent="div")
                for node in tree.xpath(".//script | .//style"):
                    node.drop_tree()
                for h in tree.xpath(".//h2|.//h3|.//h4"):
                    h.text = "## " + (h.text or "")
                for n in tree:
                    n.tail = "\n" + (n.tail or "")
                text = "\n".join(" ".join(line.split()) for line in tree.text_content().splitlines() if line.strip())
                points.append((p["title"], text or tree.text_content()))
    heads = [t for t, _ in points]
    full = [s for _, s in points]
    small = [preview(s, len(s)//5) for s in full]
    lead = [s[:len(p.replace("\n", ""))] for p, s in zip(small, full)]
    # Do not consult the curated cards during selection. The evaluation measures literal coverage only.
    titles = set(json.loads(line)["title"] for line in cards.read_text().splitlines() if line.strip())
    keys = {x for x in titles if len(x) >= 2}
    sets = {}
    for name, parts in [("full", full), ("head", [""] * len(heads)), ("lead", lead), ("preview", small)]:
        sets[name] = {(i, term) for i, (title, body) in enumerate(zip(heads, parts))
                      for term in keys if term in title or term in body}
    counts = Counter(term for _, term in sets["full"])
    rare = {pair for pair in sets["full"] if counts[pair[1]] == 1}
    def coverage(pairs):
        return {"pairs": len(pairs), "unique": len({t for _, t in pairs}), "singletons": len(rare & pairs)}
    out = {"ready": len(points), "planned": planned, "reference_titles": len(titles),
           "body_chars": sum(map(len, full)), "preview_chars": sum(len(p.replace("\n", "")) for p in small),
           "coverage": {k: coverage(v & sets["full"]) for k, v in sets.items()}}
    if forum:
        states = Counter()
        for f in forum.glob("thread-*"):
            if f.is_symlink():
                continue
            if f.is_dir():
                record = json.loads((f / "crawl4ai.fetch.json").read_text())
                states["hidden" if record.get("quality_reason") == "course_content_hidden" else "separate_html"] += 1
            elif f.suffix == ".md":
                body = f.read_text().partition("## Content")[2]
                body = re.split(r"^## (?:Replies|Attachments)\b", body, flags=re.M)[0].strip()
                states["readable" if len(body) >= 80 else ("short" if body else "empty")] += 1
        out["forum"] = states
    return out


def local_links(files, originals):
    by_stem = defaultdict(list)
    for i, f in enumerate(files):
        by_stem[f.stem.lower()].append(i)
    links = defaultdict(set)
    for i, body in enumerate(originals):
        for raw in re.findall(r"\[\[([^\]\n]+)\]\]|\]\(([^)\n]+\.md(?:#[^)\n]*)?)\)", body):
            name = unquote((raw[0] or raw[1]).split("|")[0].split("#")[0])
            if "://" in name:
                continue
            ids = by_stem[Path(name.removesuffix(".md")).name.lower()]
            if len(ids) == 1 and ids[0] != i:
                links[i].add(ids[0])
    return links


def link_hits(parts, groups, links):
    x = tfidf(1).fit_transform(parts)
    similarities = (x @ x.T).toarray()
    group_ids = np.array(groups)
    hits, total, correct = 0, 0, 0
    for i, targets in links.items():
        targets = {j for j in targets if groups[i] != groups[j]}
        if not targets:
            continue
        similarities[i, group_ids == groups[i]] = 0
        best = {j for j in np.argsort(-similarities[i])[:5] if similarities[i, j] > 0}
        hits += int(bool(best & targets))
        correct += len(best & targets)
        total += len(targets)
    return {"queries_with_hit": hits, "edges_found": correct, "eligible_edges": total}


def directory_folds(files, root, groups):
    # Hold out whole topics in addition to grouping likely duplicates.
    mapping = {}
    folders = []
    for path, group in zip(files, groups):
        rel = path.relative_to(root)
        block = str(Path(*rel.parts[:2])) if len(rel.parts) > 2 else rel.parts[0] + "/."
        folders.append(block)
        mapping.setdefault(block, block)
    previous = {}
    for folder, group in zip(folders, groups):
        other = previous.setdefault(group, folder)
        if mapping[folder] != mapping[other]:
            old, new = mapping[folder], mapping[other]
            mapping = {k: new if v == old else v for k, v in mapping.items()}
    return [mapping[folder] for folder in folders]


def evaluate_ai(root: Path):
    files, raw, texts, labels = [], [], [], []
    skipped = Counter()
    for section in ("AI 工程", "Agent 记忆", "模型", "Benchmarks", "算法", "AI 安全", "数据集"):
        if (root / section).is_symlink():
            continue
        for f in sorted((root / section).rglob("*.md")):
            if f.is_symlink() or any(x.startswith(".") or ".backup" in x for x in f.relative_to(root).parts):
                skipped["backup_or_hidden"] += 1
                continue
            s = f.read_text(encoding="utf-8")
            # Obscure the link labels as well as the URLs before constructing retrieval features.
            body = clean_markdown(re.sub(r"!?\[[^\]\n]*\]\([^)\n]*\)", " ", s))
            body = re.sub(r"\[\[.*?\]\]|^# .*?$", " ", body, flags=re.M)
            if len(body.strip()) < 80:
                skipped["short"] += 1
                continue
            files.append(f)
            raw.append(s)
            texts.append(body)
            labels.append(section)
    # Keep all notes searchable. Train only on labels that have enough examples.
    preview_texts = [preview(s, min(2200, len(s))) for s in texts]
    groups, pairs = near_groups(preview_texts)
    freq = Counter(labels)
    rows = [(str(g), y, s) for g, y, s in zip(groups, labels, preview_texts) if freq[y] >= 10]
    topics = directory_folds(files, root, groups)
    topic_rows = [(g, y, s) for g, y, s in zip(topics, labels, preview_texts) if freq[y] >= 10]
    links = local_links(files, raw)
    edges = {i: ts for i, ts in links.items() if any(groups[i] != groups[j] for j in ts)}
    return {"documents": len(files), "skipped": skipped, "near_pairs": pairs,
            "folder_proxy": grouped(rows)[0], "unseen_topic_proxy": grouped(topic_rows)[0], "link_queries": len(edges),
            "title_only": link_hits([f.stem for f in files], groups, edges),
            "text_only": link_hits(preview_texts, groups, edges),
            "combined": link_hits([((f.stem+" ")*5 + p) for f, p in zip(files, preview_texts)], groups, edges)}
