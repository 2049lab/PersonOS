"""Opt-in evaluation of only the two pinned synthetic MCP suites on a bound DeepSeek route."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
import time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parents[1] / "Mac/Kristal")]

import answers
import model_config
from consumer import delivery
from scoring import CORPORA, _unique, suite

ROUTE = Path.home() / "Library/Application Support/PersonOS/Runtime/session-memory/current/Scripts/session_memory/route.json"


def synthetic_rows(reports):
    """Validate all 58 cases before the first call. Do not forward report metadata."""
    rows = []
    for name, expected in CORPORA.items():
        docs, cases = suite(HERE if name == "baseline" else HERE / "blind")
        digest = hashlib.sha256(json.dumps([docs, cases], sort_keys=True).encode()).hexdigest()
        if digest != expected or reports[name]["corpus_sha256"] != expected:
            raise ValueError(f"Unrecognized corpus: {name}")
        for case, pair in zip(cases, reports[name]["rows"], strict=True):
            raw = pair["delivered"]
            if raw["id"] != case["id"] or raw["question"] != case["question"]:
                raise ValueError("Question mismatch")
            for item in raw["items"]:
                if set(item) != {"id", "kind", "title", "text", "source", "created"}:
                    raise ValueError("Unexpected MCP fields")
                text = docs[item["id"]]["text"]
                if item["text"] not in (text, "我\n" + text):
                    raise ValueError("Unexpected MCP body")
            # Also check source, kind, title, timestamp, speaker prefix and unique IDs.
            rows.append(delivery(docs, case, raw["items"]))
    if len(rows) != 58 or len({answers.request(r)[0] for r in rows}) != 58:
        raise ValueError("Expected 58 distinct primary inputs")
    return rows


def citation_audit(rows, scores):
    """Separate transcription/source errors from short answers and missing sources."""
    counts = Counter()
    omitted = {}
    for row, result in zip(rows, scores["rows"], strict=True):
        if row["id"] != result["id"] or answers.request(row)[0] != result["input_sha256"]:
            raise ValueError("Output does not match this delivery")
        counts[result["status"]] += 1
        if result["status"] != "answer":
            continue
        hits = {h["id"]: h for h in row["hits"]}
        cited = set()
        claims = json.loads(result["raw"])["claims"]
        for claim, check in zip(claims, result["citations"], strict=True):
            counts["citations"] += 1
            errors = set(check["errors"])
            if errors.intersection({"not_delivered", "misquote"}):
                counts["unverifiable_quote"] += 1
            if errors.intersection({"wrong_evidence", "stale", "namesake", "other_project"}):
                counts["wrong_source"] += 1
            if "unbacked_answer" in errors:
                counts["answer_outside_quote"] += 1
            hit = hits.get(claim["id"])
            if hit and hit["group"] in row["need"] and "misquote" not in errors:
                group = hit["group"]
                if row["need"][group] in claim["quote"]:
                    cited.add(group)
                    if "missing_fact" in errors:
                        counts["fact_in_quote_only"] += 1
        missing = sorted(row["need"].keys() - cited)
        if missing:
            omitted[row["id"]] = missing
    fields = ("answer", "insufficient", "invalid", "citations", "unverifiable_quote",
              "wrong_source", "answer_outside_quote", "fact_in_quote_only")
    return dict({k: counts[k] for k in fields}, omitted=omitted)


def evaluate(rows, folder):
    import httpx

    route = model_config.private(ROUTE)
    config = model_config.bound_path(route)
    model = route["model"]
    if not model.lower().startswith("deepseek-"):
        raise ValueError("Expected a bound DeepSeek model")
    url, key = model_config.credentials(config, route)
    options = dict(model=model, stream=False, temperature=0, max_tokens=800,
                   response_format={"type": "json_object"})
    if config == model_config.legacy_path():
        options["thinking"] = {"type": "disabled"}
    folder.mkdir(mode=0o700)
    replies, records = {}, {}
    started = datetime.now(timezone.utc).isoformat()
    with httpx.Client(trust_env=False, follow_redirects=False, timeout=httpx.Timeout(90, connect=10)) as client:
        def run(row):
            digest, job = answers.request(row)
            if (model_config.private(ROUTE) != route or
                    model_config.credentials(config, route) != (url, key)):
                raise PermissionError("Model binding changed")
            messages = [dict(role="system", content=job["instructions"]),
                        dict(role="user", content=job["prompt"])]
            try:
                response = client.post(url, headers={"Authorization": "Bearer " + key},
                                       json=dict(options, messages=messages))
            except httpx.TransportError as exc:
                raise RuntimeError(type(exc).__name__) from None
            if response.status_code != 200:
                raise RuntimeError(f'{row["id"]}: HTTP {response.status_code}')
            data = response.json()
            if data["model"] != model:
                raise ValueError("MaaS returned a different model")
            choice = data["choices"][0]
            content = choice["message"]["content"]
            if choice["finish_reason"] != "stop" or not isinstance(content, str):
                raise ValueError(f'Incomplete output: {row["id"]}')
            usage = {k: data.get("usage", {}).get(k) for k in
                     ("prompt_tokens", "completion_tokens", "total_tokens")}
            return dict(id=row["id"], input_sha256=digest, raw=content, usage=usage,
                        model=data["model"], finish_reason=choice["finish_reason"])

        def save(record):
            replies[record["input_sha256"]] = record["raw"]
            records[record["id"]] = record["usage"]
            with (folder / "requests.ndjson").open("a", encoding="utf-8") as stream:
                print(json.dumps(record, ensure_ascii=False), file=stream)
            print(f'{len(replies)}/58 {record["id"]} {record["model"]}', file=sys.stderr, flush=True)

        # Verify the return envelope on the first real question. No test prompt
        # or secondary model. Keep concurrency and request rate bounded.
        save(run(rows[0]))
        with ThreadPoolExecutor(max_workers=3) as pool:
            pending = []
            for row in rows[1:]:
                if len(pending) == 3:
                    save(pending.pop(0).result())
                time.sleep(0.35)
                pending.append(pool.submit(run, row))
            for pending_call in pending:
                save(pending_call.result())

    def write(name, value):
        (folder / name).write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    write("replies.json", replies)
    scores = answers.summarize_outputs(rows, replies)
    scores["citation_audit"] = citation_audit(rows, scores)
    write("scores.json", dict(started=started, ended=datetime.now(timezone.utc).isoformat(),
                              options=options, corpora=CORPORA, usage=records, **scores))
    print(json.dumps(dict(strict=scores["summary"], facts=scores["facts"], audit=scores["citation_audit"]),
                     ensure_ascii=False, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("consumer", type=Path, help="consumer.py --suite both --json report")
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--replay", type=Path, help="rescore a matching replies.json offline")
    action.add_argument("--send", type=Path, metavar="NEW_DIR",
                        help="call the bound DeepSeek route and save results to a new private directory")
    args = parser.parse_args()
    os.umask(0o077)
    rows = synthetic_rows(json.loads(args.consumer.read_text(encoding="utf-8"), object_pairs_hook=_unique))
    if args.replay:
        replies = json.loads(args.replay.read_text(encoding="utf-8"), object_pairs_hook=_unique)
        if not isinstance(replies, dict) or replies.keys() != {answers.request(row)[0] for row in rows}:
            raise ValueError("Expected exactly the 58 stored request digests")
        scores = answers.summarize_outputs(rows, replies)
        print(json.dumps(dict(provider="offline_replay", strict=scores["summary"], facts=scores["facts"],
                              audit=citation_audit(rows, scores), rows=scores["rows"]), ensure_ascii=False, indent=2))
    elif args.send is None:
        print("58 validated synthetic inputs. No requests sent.")
    else:
        evaluate(rows, args.send)


if __name__ == "__main__":
    main()
