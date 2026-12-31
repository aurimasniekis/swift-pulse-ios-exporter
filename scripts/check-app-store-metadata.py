#!/usr/bin/env python3
"""Checks docs/APP_STORE.md against App Store Connect's field limits.

Each limited field is a fenced ```text block preceded by `<!-- field: NAME, max N -->`. Table fields (name, subtitle)
are checked by their row label.
"""
import pathlib
import re
import sys

doc = pathlib.Path(__file__).resolve().parent.parent / "docs" / "APP_STORE.md"
text = doc.read_text(encoding="utf-8")
failures = 0


def check(label: str, value: str, limit: int) -> None:
    global failures
    length = len(value)
    status = "ok" if length <= limit else "TOO LONG"
    failures += length > limit
    print(f"{label:16} {length:5} / {limit:<5} {status}")


for name, limit, body in re.findall(r"<!-- field: (\w+), max (\d+) -->\s*```text\n(.*?)\n```", text, re.S):
    check(name, body, int(limit))

for label, limit in (("Name", 30), ("Subtitle", 30)):
    match = re.search(rf"^\| {label} \| (.+?) \|$", text, re.M)
    if match:
        check(label.lower(), match.group(1), limit)
    else:
        print(f"{label}: row not found")
        failures += 1

keywords = re.search(r"<!-- field: keywords, max \d+ -->\s*```text\n(.*?)\n```", text, re.S)
if keywords:
    words = keywords.group(1).split(",")
    if any(w != w.strip() or not w for w in words):
        print("keywords: remove spaces around commas and empty entries")
        failures += 1

sys.exit(1 if failures else 0)
