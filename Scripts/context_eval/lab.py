"""Run the Mac retrieval lab in a disposable process. No network or user archive input."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
from dataclasses import asdict
from datetime import datetime
from pathlib import Path

LIB = Path(__file__).resolve().parent
HERE = LIB / "context_eval" if LIB.name == "Kristal" else LIB
sys.path.insert(0, str(HERE))

import answers
from engine import CHANNELS, desktop
from scoring import CORPORA, _unique, score, suite, summarize, support_state

SUITES = {"baseline": HERE, "blind": HERE / "blind"}
SOURCES = {"all": None, "chat": "聊天", "file": "文件", "meeting": "会议", "photo": "照片转写"}


def trace_query(reader, docs, term, options, keys):
    trace = {}
    hits = reader.query(term, options=options, keys=keys, trace=trace, limit=options.get("topK") or 5)
    if not trace:
        raise ValueError("Invalid search term")
    candidates = []
    for item, entry in trace.pop("pool").items():
        key = reader.ids[item]
        if key not in keys:
            raise ValueError("Out-of-scope candidate")
        if "representative" in entry:
            entry["representative"] = reader.ids[entry["representative"]]
        doc = docs[key]
        candidates.append(dict(id=key, title=doc["title"], source=doc["source"], at=doc["at"], **entry))
    candidates.sort(key=lambda c: (c.get("rank", 100), -c["strength"], c["id"]))
    return dict(question=term, candidates=candidates, returned=[h["id"] for h in hits], **trace)


def delivery(docs, case, hits, budget):
    """Construct a model input only from returned excerpts. Never hydrate missing text."""
    items, visible = [], []
    remaining = budget
    for hit in hits:
        doc = docs[hit["id"]]
        text = hit["excerpt"]
        if not text or text not in doc["text"]:
            raise ValueError("Unexpected original text")
        if budget:
            text = text[:remaining]
            if not text:
                break
            remaining -= len(text)
        channel, _, source = CHANNELS[doc["source"]]
        items.append(dict(id=hit["id"], text=text, title=doc["title"], source=source,
                          created=datetime.fromisoformat(doc["at"]).timestamp(),
                          kind=dict(agents="session", manual="note", files="file")[channel]))
        visible.append(dict(hit, excerpt=text))
    row = score(docs, case, visible)
    return dict(row, items=items, support=support_state(row))


def run(command):
    action = command["action"]
    corpus = command.get("suite", "both")
    names = list(SUITES) if corpus == "both" else [corpus]
    if action == "catalog":
        return dict(cases=[dict(id=q["id"], suite=name, question=q["question"])
                           for name in names for q in suite(SUITES[name])[1]])
    if action not in ("evaluate", "trace") or (action == "trace" and len(names) != 1):
        raise ValueError("Select one corpus for tracing")
    term = command.get("question", "").strip()
    if action == "trace" and (not 1 <= len(term) <= 256 or term.startswith(("#", "＃"))):
        raise ValueError("Invalid search term")
    source = SOURCES[command.get("source", "all")]
    supplied = command.get("options", {})
    budget = command.get("budget", 0)
    if type(budget) is not int or not 0 <= budget <= 4096:
        raise ValueError("Invalid excerpt budget")
    rows, delivered, defaults = [], [], []
    report = dict(corpora={}, budget=budget, source=command.get("source", "all"))
    for name in names:
        docs, cases = suite(SUITES[name])
        report["corpora"][name] = hashlib.sha256(json.dumps([docs, cases], sort_keys=True).encode()).hexdigest()
        keys = {k for k, v in docs.items() if not source or v["source"] == source}
        with desktop(docs) as reader:
            from original_search import RetrievalOptions
            options = asdict(RetrievalOptions.parse(supplied))
            report.update(runtime=reader.info, options=options)
            if action == "trace":
                report["trace"] = trace_query(reader, docs, term, options, keys)
                if command.get("compare"):
                    report["defaultTrace"] = trace_query(reader, docs, term, {}, keys)
                return report
            for q in cases:
                hits = reader.query(q["question"], options=options, keys=keys, limit=options["topK"] or 5)
                rows.append(score(docs, q, hits))
                delivered.append(delivery(docs, q, hits, budget))
                if command.get("compare"):
                    defaults.append(score(docs, q, reader.query(q["question"], keys=keys)))
    jobs = dict(answers.request(r) for r in delivered)
    replay = command.get("replay", {})
    if not isinstance(replay, dict) or replay.keys() - jobs.keys():
        raise ValueError("Replay does not match these prompts")
    grades = answers.summarize_outputs(delivered, replay)
    by_id = {v["id"]: v for v in grades["rows"]}
    report.update(pinned=all(report["corpora"][k] == CORPORA.get(k) for k in names),
                  summary=summarize(rows), delivered=summarize(delivered), jobs=jobs,
                  strict=grades["summary"], facts=grades["facts"], rows=[])
    if defaults:
        report["baseline"] = summarize(defaults)
    for i, (row, visible) in enumerate(zip(rows, delivered, strict=True)):
        report["rows"].append(dict(row, support=visible["support"], key=answers.request(visible)[0],
                                   defaultHits=[h["id"] for h in defaults[i]["hits"]] if defaults else None,
                                   grade=by_id.get(row["id"])))
    return report


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["catalog", "evaluate", "trace", "stdio"])
    parser.add_argument("--question", default="")
    parser.add_argument("--suite", choices=[*SUITES, "both"])
    parser.add_argument("--source", choices=SOURCES, default="all")
    parser.add_argument("--budget", type=int, default=0)
    parser.add_argument("--options", default="{}", help="RetrievalOptions v1 JSON")
    parser.add_argument("--compare", action="store_true")
    parser.add_argument("--replay", type=Path)
    parser.add_argument("--prompts", action="store_true")
    args = parser.parse_args()
    if args.action == "stdio":
        try:
            line = sys.stdin.buffer.readline(4 * 1024 * 1024 + 1)
            if not line.endswith(b"\n"):
                raise ValueError("Malformed command")
            report = run(json.loads(line, object_pairs_hook=_unique))
        except Exception as error:
            # Do not leak paths, input text or raw model output into application errors.
            report = dict(error=type(error).__name__)
    else:
        command = dict(action=args.action, question=args.question, source=args.source, budget=args.budget,
                       suite=args.suite or ("baseline" if args.action == "trace" else "both"),
                       compare=args.compare, options=json.loads(args.options, object_pairs_hook=_unique))
        if args.replay:
            command["replay"] = json.loads(args.replay.read_text(encoding="utf-8"), object_pairs_hook=_unique)
        report = run(command)
        if args.prompts:
            report = report["jobs"]
    print(json.dumps(report, ensure_ascii=False, allow_nan=False), flush=True)


if __name__ == "__main__":
    main()
