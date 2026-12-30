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
from engine import CHANNELS, WORKER, desktop
from facets import RUBRIC, slots
from scoring import CORPORA, GAPS, _unique, score, suite, summarize, support_state

SUITES = {"baseline": HERE, "blind": HERE / "blind"}
SOURCES = {"all": None, "chat": "聊天", "file": "文件", "meeting": "会议", "photo": "照片转写"}


def discussions():
    """A trace-only corpus. Never merge demonstrations into the two scored suites."""
    data = json.loads((HERE / "discussions.json").read_bytes(), object_pairs_hook=_unique)
    docs = data["originals"]
    for doc in docs.values():
        if "turns" in doc:
            doc["text"] = "\n\n".join(turn["text"] for turn in doc["turns"])
    return docs, [dict(id=f"T{i}", suite="discussions", profile=data["profile"], question=q)
                  for i, q in enumerate(data["questions"], 1)]


def profile_catalog():
    """Only ship data examples. Neither an app request nor an imported draft can choose a file."""
    return [
        dict(id=name, options=json.loads((HERE / "profiles" / f"{name}.json").read_bytes(), object_pairs_hook=_unique))
        for name in ("resume-session", "verify-original", "review-recent")
    ]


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
    # Candidate previews can precede deduplication or trimming. Only the reader's
    # actual hits establish which text survived this run, in the returned order.
    excerpts = []
    characters = 0
    for hit in hits:
        key, text = hit["id"], hit["excerpt"]
        if key not in keys or not text:
            raise ValueError("Unexpected original excerpt")
        doc = docs[key]
        row = dict(id=key, title=doc["title"], source=doc.get("agent", doc["source"]), at=doc["at"])
        if text not in doc["text"]:
            # An indexed title can match on its own. Keep the heading and
            # position without treating either as a passage of body evidence.
            if hit["citations"] or text not in doc["title"]:
                raise ValueError("Unverified original excerpt")
        elif "turns" in doc and hit["citations"]:
            row["quotes"] = reader.verified_quotes(key, doc, hit["citations"])
            characters += sum(len(quote["text"]) for quote in row["quotes"])
        else:
            row["excerpt"] = text
            characters += len(text)
        excerpts.append(row)
    return dict(question=term, candidates=candidates, returned=[h["id"] for h in hits],
                excerpts=excerpts, characters=characters, **trace)


def delivery(docs, case, hits, budget, gaps):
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
    return dict(row, items=items, support=support_state(row, gaps))


def local_labels(directory, docs, cases):
    def optional(name):
        path = directory / name
        return json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=_unique) if path.exists() else {}

    rubric, gaps = optional("facets.json"), optional("gaps.json")
    if not isinstance(rubric, dict) or not isinstance(gaps, dict):
        raise ValueError("Expected label maps")
    unused = set(rubric)
    for q in cases:
        need = q["need"]
        if need and not any(slots(label, rubric) for label in need.values()):
            raise ValueError("An answerable question needs at least one answer field")
        for key, label in need.items():
            unused.discard(label)
            fields = slots(label, rubric)
            if not isinstance(fields, list) or any(
                not isinstance(field, list) or not field or
                any(not isinstance(v, str) or not v.strip() or v not in docs[key]["text"] for v in field)
                for field in fields
            ):
                raise ValueError(f"Invalid fact slots for {key}")
    if unused or gaps.keys() - {q["id"] for q in cases if not q["need"]}:
        raise ValueError("Unknown fact or gap label")
    for group in gaps.values():
        if any(not text or text not in docs[key]["text"] for key, text in group.items()):
            raise ValueError("Invalid gap excerpt")
    return rubric, gaps


def run(command, *, fixtures=None):
    action = command["action"]
    # The app pipe has no path parameter. Custom corpora are CLI-only and
    # cannot acquire the built-in provider eligibility flag.
    directories = {"custom": fixtures} if fixtures else SUITES
    corpus = "custom" if fixtures else command.get("suite", "both")
    names = list(directories) if corpus == "both" else [corpus]
    if action == "capabilities":
        # Read two existence flags from the worker support directory. Never
        # open the archive, start an encoder, download weights or read a query.
        sys.path.insert(0, str(WORKER))
        from local_embeddings import LocalEmbeddings
        model = LocalEmbeddings(Path.home())
        return dict(capabilities=dict(hybrid=model.provider != "none", installed=model.installed,
                                      provider=model.provider, configurationError=bool(model.configuration_error),
                                      model=model.model_id, dimension=model.dim))
    if corpus == "discussions" and action != "trace":
        raise ValueError("Discussion examples are only available in local traces")
    if action == "catalog":
        return dict(profiles=profile_catalog(), trials=discussions()[1],
                    cases=[dict(id=q["id"], suite=name, question=q["question"])
                           for name in names for q in suite(directories[name])[1]])
    if action not in ("evaluate", "trace") or (action == "trace" and len(names) != 1):
        raise ValueError("Select one corpus for tracing")
    term = command.get("question", "").strip()
    if action == "trace" and (not 1 <= len(term) <= 256 or term.startswith(("#", "＃"))):
        raise ValueError("Invalid search term")
    source = SOURCES[command.get("source", "all")]
    supplied = command.get("options", {})
    compare = command.get("compare", False)
    if type(compare) is not bool or (not compare and command.get("comparison") is not None):
        raise ValueError("Select a comparison before providing comparison settings")
    compact = command.get("compact", False)
    if type(compact) is not bool:
        raise ValueError("Invalid answer style")
    budget = command.get("budget", 0)
    if type(budget) is not int or not 0 <= budget <= 4096:
        raise ValueError("Invalid excerpt budget")
    rows, delivered, defaults = [], [], []
    report = dict(corpora={}, compact=compact, budget=budget, source=command.get("source", "all"))
    for name in names:
        docs, cases = discussions() if name == "discussions" else suite(directories[name])
        rubric, gaps = local_labels(fixtures, docs, cases) if fixtures else (RUBRIC, GAPS)
        report["corpora"][name] = hashlib.sha256(json.dumps([docs, cases], sort_keys=True).encode()).hexdigest()
        keys = {k for k, v in docs.items() if not source or v["source"] == source}
        with desktop(docs) as reader:
            from original_search import RetrievalOptions
            options = asdict(RetrievalOptions.parse(supplied))
            report.update(runtime=reader.info, options=options)
            if compare:
                comparison = asdict(RetrievalOptions.parse(command.get("comparison", {})))
                report["comparison"] = comparison
            if action == "trace":
                report["trace"] = trace_query(reader, docs, term, options, keys)
                if compare:
                    report["defaultTrace"] = trace_query(reader, docs, term, comparison, keys)
                return report
            for q in cases:
                hits = reader.query(q["question"], options=options, keys=keys, limit=options["topK"] or 5)
                rows.append(score(docs, q, hits))
                delivered.append(dict(delivery(docs, q, hits, budget, gaps), compact=compact, suite=name, rubric=rubric))
                if compare:
                    control = reader.query(q["question"], options=comparison, keys=keys, limit=comparison["topK"] or 5)
                    defaults.append(score(docs, q, control))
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
                                   suite=visible["suite"], excerpts={h["id"]: h["excerpt"] for h in visible["hits"]},
                                   defaultHits=[h["id"] for h in defaults[i]["hits"]] if defaults else None,
                                   grade=by_id.get(row["id"])))
    return report


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["catalog", "evaluate", "trace", "stdio"])
    parser.add_argument("--question", default="")
    data = parser.add_mutually_exclusive_group()
    data.add_argument("--suite", choices=[*SUITES, "discussions", "both"])
    data.add_argument("--fixtures", type=Path, help="local custom directory with originals.json and questions.json")
    parser.add_argument("--source", choices=SOURCES, default="all")
    parser.add_argument("--budget", type=int, default=0)
    config = parser.add_mutually_exclusive_group()
    config.add_argument("--options-file", type=Path, help="JSON settings exported by the Mac app")
    config.add_argument("--options", default="{}", help="RetrievalOptions v1 JSON")
    comparison = parser.add_mutually_exclusive_group()
    comparison.add_argument("--compare", action="store_true", help="Compare with default settings")
    comparison.add_argument("--compare-with", type=Path, help="Compare with another exported settings file")
    parser.add_argument("--compact", action="store_true", help="ask for minimal extractive answers")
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
        if args.action != "evaluate" and (args.replay or args.prompts or args.compact or args.budget):
            parser.error("answer options require evaluate")
        raw_options = args.options_file.read_text(encoding="utf-8") if args.options_file else args.options
        command = dict(action=args.action, question=args.question, source=args.source, budget=args.budget,
                       suite=args.suite or ("baseline" if args.action == "trace" else "both"),
                       compact=args.compact, compare=args.compare, options=json.loads(raw_options, object_pairs_hook=_unique))
        if args.compare_with:
            if args.action not in ("trace", "evaluate"):
                parser.error("--compare-with requires trace or evaluate")
            command.update(compare=True, comparison=json.loads(args.compare_with.read_text(encoding="utf-8"),
                                                                object_pairs_hook=_unique))
        if args.replay:
            command["replay"] = json.loads(args.replay.read_text(encoding="utf-8"), object_pairs_hook=_unique)
        report = run(command, fixtures=args.fixtures.resolve() if args.fixtures else None)
        if args.prompts:
            report = report["jobs"]
    print(json.dumps(report, ensure_ascii=False, allow_nan=False), flush=True)


if __name__ == "__main__":
    main()
