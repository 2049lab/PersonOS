"""Generate a private, deterministic report from authorized local stores or a fixture."""
from __future__ import annotations

import argparse
import json
import os
import sys
import tempfile
from functools import partial
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from activity import summarize
from library_docs import documents, title_body_counts
from local_inputs import AI, CODE, HI, NOTE, VOICE, read_streams, snapshot, sources, stats
from measure import RULES, VERSION, describe, normalize
from profiles import extra
import audit
import code_signals
import echo_stats
import rhythm
import review_graph
import salience
import doc_mining
import sensory
import turns
import frame_counts
import media
import source_inventory
import wechat


class SnapshotChanged(PermissionError):
    """The complete read must restart, with freshly evaluated authorization."""


PROFILES = {**dict.fromkeys(HI.values(), "im"), **dict.fromkeys(CODE, "agent"), AI: "prompt", "ChatGPT": "prompt",
            VOICE: "speech", NOTE: "document"}


def one(kind, events, terms, kernels, bodies=None, *, meeting=False, use_jieba=False, inherited=()):
    if kind not in set(PROFILES.values()):
        raise ValueError("Unknown profile")
    data = describe(events, terms, kernels.contrast, document=kind == "document", meeting=meeting, use_jieba=use_jieba, inherited=inherited)
    if kind == "im":
        data["idf_cap"] = salience.order_terms(data["words"])
    review_graph.attach(data)
    label_rows = bodies if kind == "document" and bodies is not None else events
    data.update(kind=kind, tags=extra(kind, sorted(label_rows), structure=bodies if kind == "agent" else None),
                titles=False)
    if kind != "document":
        data["rhythm"] = rhythm.mine(data["days"])
        data["echo"] = echo_stats.mine(events)
    if kind == "agent" and bodies is not None:
        data["code"] = code_signals.mine(bodies, events)
    return data


def scoped_events(label, rows):
    """Keep equal native IDs in distinct accounts or conversation types independent."""
    return [(at, label + "/" + key, text, mine) for at, key, text, mine in rows]


def add_messages(result, events, terms, kernels, sequences=None, *, compute=one):
    """Recompute IM statistics on each requested union before grouping or pruning terms."""
    def calculate(labels, inherited=()):
        rows = [row for label in labels for row in scoped_events(label, events[label])]
        data = compute("im", rows, terms, kernels, inherited=inherited)
        if sequences is not None:
            interactions = turns.summarize({name: sequences[name] for name in labels})
            data["tags"] = interactions.pop("tags")
            data["turns"] = interactions
        return data

    def summarize(parts):
        summary = calculate([label for labels in parts.values() for label in labels])
        candidates = {w for w, x in summary["words"].items() if x["kind"] in ("自动词串", "英文整词")}
        summary["filters"] = {k: calculate(labels, candidates) for k, labels in parts.items() if labels}
        return summary

    kinds = {"1": "单聊", "2": "群聊"}
    union = {name: [] for name in kinds.values()}
    for app, labels in (("微信", wechat.LABELS), ("Hi", HI)):
        parts = {}
        for key, label in labels.items():
            if events.get(label):
                parts[kinds[key]] = [label]
                union[kinds[key]].append(label)
        if parts:
            result["samples"][app] = summarize(parts)
    if any(union.values()):
        result["im_all"] = summarize(union)


def analyze(args):
    kernels = stats.features(args.timem_src)
    terms = sorted({normalize(t) for t in args.term})
    result = dict(version=VERSION, params=RULES, terms=terms, samples={}, activity={})
    compute = partial(one, use_jieba=getattr(args, "jieba", False))
    output = result["samples"]
    if args.fixture:
        fixture = json.loads(args.fixture.read_text())
        for key, spec in fixture.items():
            output[key] = compute(spec["kind"], [tuple(e) for e in spec["events"]], terms, kernels)
    else:
        root, archive = args.support, args.archive
        if args.media:
            version_media, summary = media.read(root, args.pictures)
            if args.frame_cache:
                counts = frame_counts.counts(root, args.pictures, args.frame_cache)
                for key, data in summary.items():
                    if counts[key].get("n", 0) != data["n"]:
                        raise SnapshotChanged("Frame counts changed")
                    data["frames"] = counts[key]
            result["media"] = summary

        def stamp():
            return (snapshot(root, archive),
                    sources.signature(root, archive, root / "no-media", include_collections=False) if args.documents else None)
        before = stamp()
        structural = {}
        result["agents"] = {}
        sequences = {}
        inputs = read_streams(root, archive, structural, result["agents"], im_sequences=sequences)
        if args.wechat:
            version, chats, result["wechat"] = wechat.read(root, im_sequences=sequences)
            inputs.update(chats)
        add_messages(result, inputs, terms, kernels, sequences, compute=compute)
        ai_events = []
        for name, profile in PROFILES.items():
            events = inputs.get(name)
            if not events or profile == "im":
                continue
            output[name] = compute(profile, events, terms, kernels, structural.get(name))
            if profile in ("agent", "prompt"):
                ai_events.extend(scoped_events(name, events))
        if ai_events:
            result["ai_all"] = compute("prompt", ai_events, terms, kernels)
        result["empty"] = [key for key in (VOICE, NOTE, *CODE) if key not in output]
        if VOICE in output:
            folders, _ = stats.snapshot(root, False)
            samples = list(stats.speech_samples(folders))
            output[VOICE]["rate"] = kernels.speech_rate(iter(samples))
            output[VOICE]["voice"] = sensory.speech(samples)
        if args.documents:
            result["inventory"], meeting = source_inventory.collect(root, archive)
            if not any(result["inventory"]["feishu"].values()):
                result["inventory"].pop("feishu")
            if meeting:
                report = compute("speech", meeting, terms, kernels, meeting=True)
                report["material"] = True
                output["飞书会议 · 全体发言"] = report
            result["imports"] = doc_mining.imports(root, archive)
            for name, docs in documents(root, archive):
                titles = [(at, key, title, True) for at, key, title, _ in docs if title]
                bodies = [(at, key, body, True) for at, key, _, body in docs]
                output[name] = compute("document", titles, terms, kernels, bodies)
                output[name]["mining"] = doc_mining.mine(docs)
                output[name]["titles"] = True
                output[name]["body"] = title_body_counts(docs, output[name]["words"])
        if args.wechat and version != wechat.read(root, stamp_only=True)[0]:
            raise SnapshotChanged("WeChat input changed")
        if args.media and version_media != media.read(root, args.pictures, stamp_only=True)[0]:
            raise SnapshotChanged("Media input changed")
        if before != stamp():
            raise SnapshotChanged("The snapshot changed")
    for data in result.get("media", {}).values():
        data["visual"] = sensory.visual(data)
    if args.activity:
        for source, rows in json.loads(args.activity.read_text()).items():
            result["activity"][source] = summarize(rows)
    result["audit"] = audit.check(result)
    return result


def write_report(report, out):
    dest = out.absolute()
    if dest.suffix != ".html" or dest.is_symlink() or dest.resolve().is_relative_to(HERE.parents[1]):
        raise ValueError("Use an HTML file outside the repository")
    data = json.dumps(report, ensure_ascii=False, allow_nan=False, separators=(",", ":"))
    template = (HERE / "report.html").read_text()
    for name in ("css", "js"):
        fragment = (HERE / f"explorer.{name}").read_text()
        template = template.replace(f"__LAB_{name.upper()}__", fragment)
    if template.count("__REPORT__") != 1:
        raise ValueError("Invalid template")
    html = template.replace("__REPORT__", data.replace("<", r"\u003c"))
    dest.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=dest.parent, mode="w", encoding="utf8", delete=False) as f:
        temp = Path(f.name)
        try:
            f.write(html)
            f.flush()
            os.replace(temp, dest)
        finally:
            temp.unlink(missing_ok=True)


def main():
    os.umask(0o077)
    sys.addaudithook(stats.offline)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--timem-src", type=Path)
    parser.add_argument("--support", type=Path, default=Path.home() / "Library/Application Support/PersonOS")
    parser.add_argument("--archive", type=Path, default=Path.home() / ".kristal")
    parser.add_argument("--fixture", type=Path, help="read synthetic event JSON instead of local stores")
    parser.add_argument("--activity", type=Path, help="additional named daily count series")
    parser.add_argument("--wechat", action="store_true", help="include eligible WeChat chats and offline import counts")
    parser.add_argument("--documents", action="store_true", help="include eligible REDoc documents and meeting material")
    parser.add_argument("--media", action="store_true", help="include visible photo and video statistics")
    parser.add_argument("--pictures", type=Path, default=Path.home() / "Pictures/PersonOS")
    parser.add_argument("--frame-cache", type=Path, help="opt in to local face counts and GPS presence")
    parser.add_argument("--term", action="append", default=[], help="optional extra literal")
    parser.add_argument("--jieba", action="store_true", help="use the pinned offline Chinese dictionary and POS baseline")
    args = parser.parse_args()
    if args.frame_cache:
        cache = args.frame_cache
        if not args.media or args.fixture or cache.suffix != ".json" or cache.is_symlink():
            parser.error("--frame-cache needs --media and a local JSON path")
        if (cache.resolve().is_relative_to(HERE.parents[1]) or
                args.activity and cache.resolve() == args.activity.resolve()):
            parser.error("Keep the cache outside the repository and separate from activity input")
    try:
        with open(os.devnull, "w") as sink, redirect_stdout(sink), redirect_stderr(sink):
            try:
                result = analyze(args)
            except SnapshotChanged:
                result = analyze(args)
            write_report(result, args.out)
    except Exception as exc:
        parser.exit(1, f"Analysis failed ({type(exc).__name__}). No new report written.\n")
    print(f"Saved {len(result['samples'])} text samples and {len(result['activity'])} activity samples.")


if __name__ == "__main__":
    main()
