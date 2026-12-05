#!/usr/bin/env python3
"""Refuse AI attribution in a pull request's commit messages and body.

    python3 scripts/check_attribution.py --base origin/main   # CI passes PR_BODY
    python3 scripts/check_attribution.py --selftest

This repository is public, and commits here are the author's work,
tool-assisted. The patterns are assembled from fragments so this file does
not flag itself.
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys

_ASSISTANT = "Cla" + "ude"

FORBIDDEN = (
    r"Co-Authored-By:\s*" + _ASSISTANT,
    r"Generated with \[?" + _ASSISTANT,
    re.escape("noreply@" + "anthropic.com"),
)


def scan(text: str) -> list[str]:
    return [m.group(0) for p in FORBIDDEN for m in re.finditer(p, text, re.IGNORECASE)]


def selftest() -> int:
    bad = (
        "fix\n\nCo-Authored-By: " + _ASSISTANT + " Opus <x@example.invalid>",
        "co-authored-by:" + _ASSISTANT,
        "fix\n\nCo-Authored-By: Someone <noreply@" + "anthropic.com>",
        "Body.\n\nGenerated with [" + _ASSISTANT + " Code](https://example.invalid)",
    )
    good = (
        "fix: an ordinary change\n\nCo-Authored-By: A Person <a@example.invalid>",
        "",
    )
    failed = [t for t in bad if not scan(t)] + [t for t in good if scan(t)]
    for t in failed:
        print(f"selftest FAILED on {t!r}", file=sys.stderr)
    if not failed:
        print("attribution selftest ok")
    return 1 if failed else 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--base")
    ap.add_argument("--selftest", action="store_true")
    args = ap.parse_args()
    if args.selftest:
        return selftest()
    if not args.base:
        ap.error("--base is required")

    log = subprocess.run(
        ["git", "log", "--format=%B", f"{args.base}..HEAD"],
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    sources = (("commit message", log), ("PR body", os.environ.get("PR_BODY", "")))
    hits = [f"  {source}: {hit!r}" for source, text in sources for hit in scan(text)]
    if not hits:
        print("attribution check ok")
        return 0
    print("AI ATTRIBUTION FOUND (this repository is public):", file=sys.stderr)
    print("\n".join(dict.fromkeys(hits)), file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
