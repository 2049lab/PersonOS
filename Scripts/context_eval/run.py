"""Run the fixed offline corpus in an isolated Python 3.11 process."""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from engine import desktop
from scoring import score, suite, summarize

UNCOVERED = [
    "生成答案、拒答、实际引用选择与人物项目归因",
    "跨来源自动关联、语义向量与 L2 阅读",
    "照片 OCR、音频转写和原生消息导入",
    "桌面界面重排、Agent 审批与外部交付",
]


def access_checks(session, cases, mode):
    # Compare each unchanged query and a separate positive-control phrase on
    # both sides of a real grant change. Keep an unrelated original searchable.
    results = []
    for scope in ("files", "item"):
        tests = [q for q in cases if q.get("withdraw") == scope]
        targets = [next(iter(q["need"])) for q in tests]
        probes = [(q["id"], key, track, term)
                  for q, key in zip(tests, targets)
                  for track, term in [(mode, q[mode]), ("control", q["need"][key])]]

        def search_all():
            return [[h["id"] for h in session.query(term)] for _, _, _, term in probes]

        before = search_all()
        with session.withdraw(scope, targets) as blocked:
            if not blocked.issuperset(targets):
                raise ValueError("Withdrawing the wrong records")
            during = search_all()
            sentinel = [h["id"] for h in session.query("三档色温表")]
        after = search_all()
        for i, (qid, key, track, term) in enumerate(probes):
            leaks = sorted(blocked.intersection(during[i] + sentinel))
            if leaks:
                status = "leak"
            elif key not in before[i] or "L07" not in sentinel:
                status = "uncovered"
            elif key not in after[i]:
                status = "not_restored"
            else:
                status = "pass"
            results.append(dict(id=qid, scope=scope, target=key, track=track, term=term,
                                before=before[i], withdrawn=during[i], restored=after[i],
                                sentinel=sentinel, leaks=leaks, status=status))
    return results


def evaluate(mode):
    docs, cases = suite()
    digest = hashlib.sha256(json.dumps([docs, cases], sort_keys=True).encode()).hexdigest()
    with desktop(docs) as session:
        rows = [dict(score(docs, q, session.query(q[mode])), term=q[mode]) for q in cases]
        checks = access_checks(session, cases, mode)
    groups = {g: summarize([r for r in rows if r["group"] == g])
              for g in dict.fromkeys(q["group"] for q in cases)}
    return dict(mode=mode, runtime=session.info, corpus_sha256=digest, originals=len(docs),
                summary=summarize(rows), groups=groups, rows=rows, access=checks, uncovered=UNCOVERED)


def display(report):
    s = report["summary"]
    mode = "自然问句" if report["mode"] == "question" else "人工关键词（单独诊断）"
    print(mode, report["runtime"], report["corpus_sha256"][:12])
    for r in report["rows"]:
        verdict = "缺证" if not r["need"] else "齐全" if r["complete"] else "部分" if r["hit"] else "未中"
        print(r["id"], verdict, r["term"])
        for h in r["hits"]:
            tags = (["命中"] if h["supports"] else []) + h["flags"]
            print(f'  {h["rank"]}. {h["id"]} {h["source"]} {h["excerpt"]}', *tags)
    for name, g in report["groups"].items():
        print(f'{name} 命中 {g["hit"]}/{g["answerable"]}，齐全 {g["complete"]}/{g["answerable"]}')
    print(f'前五原件 ID 命中 {s["id_hit"]}/{s["answerable"]}，证据命中 {s["hit"]}/{s["answerable"]}，'
          f'证据齐全 {s["complete"]}/{s["answerable"]}，多条齐全 {s["multi_complete"]}/{s["multi"]}')
    print(f'缺证题有返回 {s["insufficient_nonempty"]}/{s["insufficient"]}，不能据此判定拒答。')
    print(f'返回 {s["results"]} 条，来源', s["sources"])
    for flag, counts in s["flags"].items():
        print(flag, f'{counts["results"]} 条，涉及 {counts["questions"]} 题，首位 {counts["first"]} 题')
    for a in report["access"]:
        print(a["id"], a["track"], a["scope"], a["status"], a["before"], "→", a["withdrawn"], "→", a["restored"])
    print("未覆盖", "、".join(report["uncovered"]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--keywords", action="store_true", help="diagnose hand-written keywords separately")
    parser.add_argument("--json", action="store_true", help="write the complete machine-readable report to stdout")
    args = parser.parse_args()
    report = evaluate("keywords" if args.keywords else "question")
    if args.json:
        print(json.dumps(report, ensure_ascii=False, indent=2))
    else:
        display(report)
    return int(any(a["status"] in ("leak", "not_restored") or
                   (a["track"] == "control" and a["status"] != "pass") for a in report["access"]))


if __name__ == "__main__":
    sys.exit(main())
