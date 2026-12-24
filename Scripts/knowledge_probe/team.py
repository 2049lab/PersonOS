"""Read a single local team snapshot. Never serialize document text, IDs, people or titles."""
from __future__ import annotations

from collections import Counter
from contextlib import closing
from datetime import datetime
import json
from pathlib import Path
import re
import sqlite3

from signals import clean_markdown, directed_cues, grouped, near_groups, sha


def read_only(file: Path):
    if file.is_symlink() or not file.is_file():
        raise ValueError("Expected a local database")
    conn = sqlite3.connect(file.absolute().as_uri() + "?mode=ro", uri=True, timeout=3)
    conn.execute("PRAGMA query_only=ON")
    return conn


def catalog(db):
    return {sha(key): (stored, modified, version, retry) for key, stored, modified, version, retry in db.execute(
        """SELECT d.id,d.stored,d.modified,d.version,d.retry FROM eligible d
           JOIN tracked s ON s.id=d.space AND s.kind='team' WHERE d.listed""")}


def load(root: Path):
    pin = (root / "connected").read_text().strip()
    if not re.fullmatch("[a-f0-9]{64}", pin) or (root / pin).is_symlink():
        raise ValueError("No active local account")
    folder = root / pin
    docs, stats = [], Counter()
    with closing(read_only(folder / "progress.sqlite3")) as db:
        directory = catalog(db)
        ids = sorted(k for k, (saved, remote, v, _) in directory.items() if saved and saved == remote and v)
        stats.update(discovered=len(directory), saved=len(ids), pending=len(directory)-len(ids),
                     retry=sum(bool(v[3]) for v in directory.values()))
        with closing(read_only(folder / "Kristal/kristal.db")) as lib:
            for i in range(0, len(ids), 250):
                batch = ids[i:i+250]
                placeholders = ",".join("?" for _ in batch)
                rows = lib.execute(f"""SELECT external_id,metadata,payload FROM kristal_items
                    WHERE account_domain='default' AND user_id='local' AND owner_app_id='personos'
                    AND kind='document' AND subtype='doc' AND visibility='app'
                    AND json_extract(source,'$.origin')='redoc' AND external_id IN ({placeholders})""", batch)
                for key, meta, payload in rows:
                    info, obj = json.loads(meta), json.loads(payload)
                    if (info.get("modified"), info.get("source_hash")) != directory[key][1:3]:
                        continue
                    body = "\n".join(b["text"] for b in obj["content"] if b["type"] == "text").strip()
                    stats["version_matched"] += 1
                    # Earlier sync versions stored provider hashes. Only compare those as opaque versions.
                    stats["local_digest" if info["source_hash"] == sha(body) else "opaque_digest"] += 1
                    docs.append((obj["title"], body))
        current = catalog(db)
        if (root / "connected").read_text().strip() != pin or any(current.get(k) != directory[k] for k in ids):
            raise RuntimeError("Scope or version changed during read. Rerun with a stable selection.")
    return docs, stats


CLASSES = {
    "meeting": "会议纪要|会议记录|周会|例会|周报|月报|双周会",
    "study": "调研|综述|竞品|Survey",
    "evaluation": "评测|评估|测试报告|实验报告|benchmark",
    "design": "方案|技术设计|架构设计|系统设计",
    "delivery": "需求|排期|里程碑|PRD|项目计划",
}


def label(title: str):
    hits = [name for name, pattern in CLASSES.items() if re.search(pattern, title, re.I)]
    return hits[0] if len(hits) == 1 else None


def evaluate(root: Path):
    docs, stats = load(root)
    texts, titles, seen = [], [], set()
    for title, raw in docs:
        text = clean_markdown(raw).replace("[图片]", "").replace("[没有可保存的文字]", "")
        text = text.replace(title, "") if title else text
        if len(re.sub(r"[\W_]", "", text)) < 80:
            stats["little_text"] += 1
            continue
        h = sha("".join(text.split()))
        if h in seen:
            stats["repeated_body"] += 1
            continue
        seen.add(h)
        texts.append(text)
        titles.append(title)
    stats["usable"] = len(texts)
    if not texts:
        return {"counts": stats}
    docs_by_cue, lines_by_cue = Counter(), Counter()
    for body in texts:
        cues = [role for _, role in directed_cues(body)]
        lines_by_cue.update(cues)
        docs_by_cue.update(set(cues))
    mask = re.compile("|".join(CLASSES.values()), re.I)
    # Avoid the document heading, file path and label phrases in evaluation features.
    features = [mask.sub(" ", re.sub(r"^#+.*$", " ", b, flags=re.M))[:5000] for b in texts]
    groups, edges = near_groups(features)
    rows = [(str(g), label(t), x) for g, t, x in zip(groups, titles, features) if label(t) and x.strip()]
    support = Counter(lab for _, lab, _ in rows)
    train = [row for row in rows if support[row[1]] >= 5]
    stats["near_pairs_in_preview"] = edges
    return {"counts": stats, "measured": datetime.now().astimezone().isoformat(timespec="seconds"),
            "candidate_documents": docs_by_cue, "candidate_lines": lines_by_cue,
            "weak_title_support": support, "proxy": grouped(train)[0] if len({r[1] for r in train}) >= 2 else None}
