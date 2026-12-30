"""Offline validation CLI. Only explicitly selected datasets are read."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys

import lessons
import libraries
import research
import team


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--team", type=Path, help="Root of an existing, account-bound team library")
    parser.add_argument("--redoc", dest="team", type=Path, help=argparse.SUPPRESS)
    for arg in ("ai", "management", "course", "cards", "forum", "research"):
        parser.add_argument("--" + arg, type=Path)
    parser.add_argument("--pdf-python", default=sys.executable)
    opts = parser.parse_args()
    if not any((opts.ai, opts.team, opts.management, opts.course, opts.research)):
        parser.error("Select at least one corpus")
    if bool(opts.course) != bool(opts.cards) or (opts.forum and not opts.course):
        parser.error("Supply --course and --cards together, optionally with --forum")
    results = {}
    if opts.management:
        results["management"] = lessons.evaluate(opts.management)
    if opts.course:
        results["quant"] = libraries.evaluate_quant(opts.course, opts.cards, opts.forum)
    if opts.ai:
        results["ai"] = libraries.evaluate_ai(opts.ai)
    if opts.research:
        results["research"] = research.evaluate(opts.research, opts.pdf_python)
    if opts.team:
        results["team"] = team.evaluate(opts.team)
    print(json.dumps(results, ensure_ascii=False, indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
