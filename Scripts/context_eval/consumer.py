"""Evaluate natural queries before and after the real local MCP transport."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sqlite3
import sys
import tempfile
from collections import Counter
from contextlib import chdir, closing
from dataclasses import asdict
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import answers
import native
from engine import CHANNELS, ROOT, Session, capture
from scoring import GAPS, support_state, _unique, score, suite, summarize


def delivery(docs, case, items):
    """Use only delivered text to test support. Never hydrate a missing quote."""
    if len(items) > 5 or len({item["id"] for item in items}) != len(items):
        raise ValueError("Invalid MCP page")
    hits = []
    for item in items:
        key = item["id"]
        doc = docs[key]
        channel, _, source = CHANNELS[doc["source"]]
        expected = dict(agents="session", manual="note", files="file")[channel]
        if (item["kind"] != expected or item["source"] != source or item["title"] != doc["title"]
                or item["created"] != datetime.fromisoformat(doc["at"]).timestamp()):
            raise ValueError(f"Wrong attribution for {key}")
        # Direct conversation matches can include the archive's own speaker prefix.
        text = item["text"]
        if channel == "agents" and text == "我\n" + doc["text"]:
            text = text[2:]
        if not text or text not in doc["text"]:
            raise ValueError(f"Text differs from original {key}")
        hits.append(dict(id=key, excerpt=text))
    row = score(docs, case, hits)
    row["support"] = support_state(row)
    row["items"] = items
    return row


def compare(session, read, docs, cases, options):
    retrieved, delivered, partial = [], [], []
    for q in cases:
        term = q["question"]
        retrieved.append(score(docs, q, session.query(term, options=options)))
        items = read(term)
        delivered.append(delivery(docs, q, items))
        if len(q["need"]) > 1:
            selected = read(term, "first")
            if selected != items[:1]:
                raise ValueError(f"Selection mismatch: {q['id']}")
            partial.append(delivery(docs, q, selected))
    if read(cases[0]["question"], "deny"):
        raise ValueError("Denied items reached the caller")
    return dict(
        runtime=session.info, options=options,
        corpus_sha256=hashlib.sha256(json.dumps([docs, cases], sort_keys=True).encode()).hexdigest(),
        retrieval=summarize(retrieved), delivered=summarize(delivered), first_only=summarize(partial),
        support=dict(Counter(r["support"] for r in delivered)),
        first_support=dict(Counter(r["support"] for r in partial)),
        receipt_checks=sum(len(r["items"]) for r in delivered + partial),
        denied_empty=True, first_rows=partial,
        rows=[dict(retrieval=a, delivered=b) for a, b in zip(retrieved, delivered)],
    )


def measure(exe, docs, cases, options=None):
    # Each evaluation gets a new registry, two independent readers, and a new
    # stdio connector. Set HOME before loading the SDK, even for in-process calls.
    with tempfile.TemporaryDirectory(prefix="context-eval-") as tmp, chdir(tmp):
        home = Path(tmp).resolve()
        support = home / "support"
        os.environ.clear()
        os.environ.update(HOME=str(home), PATH="/usr/bin:/bin", TMPDIR=str(home), TZ="UTC")
        sys.path.insert(0, str(ROOT / "Mac/Kristal"))
        import archive
        import original_search
        from loguru import logger

        settings = asdict(original_search.RetrievalOptions.parse({} if options is None else options))
        with native.agent(exe, home, settings) as (state, read):
            root = support / ".kristal"
            originals = {}
            for key, doc in docs.items():
                try:
                    originals[key], = archive.request(root, capture(key, doc))["rows"]
                finally:
                    logger.remove()
            with (closing(sqlite3.connect(support / "PersonOS.sqlite3")) as db,
                  closing(original_search.DesktopSearch(support)) as reader):
                report = compare(Session(reader, root, db, originals), read, docs, cases, settings)
            # Test the actual connector fields independently of answer quality.
            # A valid negative control must not retry against the whole archive.
            key, doc = next((key, doc) for key, doc in docs.items() if doc["source"] == "聊天")
            topic = doc["text"][:20]
            task = dict(context_type="session", intent="continue", max_chars=256)
            page = read(topic, source="chatgpt", **task)
            if not page or page[0]["id"] != key or sum(len(item["text"]) for item in page) > 256:
                raise ValueError("Wrong typed MCP delivery")
            if read(topic, source="codex", **task):
                raise ValueError("Source filter widened an empty scope")
            report["typed_source_checked"] = True
            report["local_model"] = state
            return report


def display(name, report):
    print(name, report["runtime"], report["corpus_sha256"][:12], report["options"])
    for stage in ("retrieval", "delivered", "first_only"):
        s = report[stage]
        line = f'{stage} 命中 {s["hit"]}/{s["answerable"]}，齐全 {s["complete"]}/{s["answerable"]}'
        if s["insufficient"]:
            line += f'，缺证题有候选 {s["insufficient_nonempty"]}/{s["insufficient"]}'
        print(line)
    print("交付证据", report["support"], "回执核验", report["receipt_checks"])
    print("前五风险", report["delivered"]["flags"])
    for row in report["rows"]:
        r = row["delivered"]
        print(r["id"], r["support"], " ".join(
            h["id"] + ("*" if h["supports"] else "") +
            ("[" + ",".join(h["flags"]) + "]" if h["flags"] else "") for h in r["hits"]))
    print("模型", report["local_model"])
    output = report["output"]
    for part in ("all", "first_only"):
        result = output[part]
        print("最终输出", output["provider"], part, result["summary"] or "未覆盖", result["facts"] or "",
              f'{result["evaluated"]}/{result["total"]}')


def outputs(exe, reports, args):
    jobs = {name: dict(all=[r["delivered"] for r in report["rows"]], first_only=report["first_rows"])
            for name, report in reports.items()}
    inputs = dict(answers.request(row) for parts in jobs.values() for rows in parts.values() for row in rows)
    provider, responses, errors = "disabled", {}, {}
    if args.prompts:
        print(json.dumps(inputs, ensure_ascii=False, indent=2))
        return
    if args.replay:
        provider = "offline_replay"
        responses = json.loads(args.replay.read_text(encoding="utf-8"), object_pairs_hook=_unique)
        if not isinstance(responses, dict) or not responses or responses.keys() - inputs.keys():
            raise ValueError("Replay keys must match the current delivered prompts")
    elif args.generate:
        provider = "Apple FoundationModels"
        with tempfile.TemporaryDirectory(prefix="context-model-") as home:
            responses, errors = native.generate(exe, Path(home).resolve(), inputs)
    for name, parts in jobs.items():
        keys = {answers.request(r)[0] for rows in parts.values() for r in rows}
        reports[name]["output"] = dict(
            provider=provider, errors={k: v for k, v in errors.items() if k == "model" or k in keys},
            **{stage: answers.summarize_outputs(rows, responses) for stage, rows in parts.items()},
        )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--options-file", type=Path, help="retrieval settings for the isolated Swift and Python readers")
    parser.add_argument("--suite", choices=["baseline", "blind", "both"], default="both")
    output = parser.add_mutually_exclusive_group()
    output.add_argument("--generate", action="store_true", help="try on-device Chinese generation")
    output.add_argument("--prompts", action="store_true", help="export model inputs without labels")
    output.add_argument("--replay", type=Path, help="score offline outputs keyed by prompt digest")
    args = parser.parse_args()
    os.umask(0o077)
    reports = {}
    options = json.loads(args.options_file.read_text(encoding="utf-8"), object_pairs_hook=_unique) if args.options_file else {}
    with tempfile.TemporaryDirectory(prefix="context-build-") as build:
        exe = native.build(Path(build).resolve())
        for name, directory in (("baseline", HERE), ("blind", HERE / "blind")):
            if args.suite not in (name, "both"):
                continue
            report = measure(exe, *suite(directory), options=options)
            reports[name] = report
        outputs(exe, reports, args)
    if args.prompts:
        return
    if args.json:
        print(json.dumps(reports, ensure_ascii=False, indent=2))
    else:
        for name, report in reports.items():
            display(name, report)


if __name__ == "__main__":
    main()
