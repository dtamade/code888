#!/usr/bin/env python3
"""check_test_quality.py — test-debt ratchet (LR-56).

Counts silent pass placeholders, source-text assertions and explicit skips.
The baseline may only decrease; --update is for reviewed removals.
"""
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
BASE = ROOT / "scripts" / "test-quality.baseline.json"


def counts():
    placeholders = 0
    skips = 0
    src_assert = 0
    for p in (ROOT / "tests").rglob("*.lpr"):
        t = p.read_text(encoding="utf-8", errors="replace")
        placeholders += t.count("CheckTrue(True")
        skips += len(re.findall(r"\bSkip\(", t))
        if "src/" in t and ("ReadFileText" in t or "Pos(" in t):
            src_assert += 1
    return {"placeholders": placeholders, "skips": skips, "source_assert_files": src_assert}


def main() -> int:
    cur = counts()
    if "--update" in sys.argv:
        BASE.write_text(json.dumps(cur, indent=2, sort_keys=True) + "\n")
        print("PASS: test-quality baseline updated", cur)
        return 0
    if not BASE.exists():
        print("FAIL: test-quality baseline missing")
        return 1
    base = json.loads(BASE.read_text())
    bad = [k for k in cur if cur[k] > base.get(k, 0)]
    if bad:
        print("FAIL: check-test-quality (debt increased):")
        for k in bad:
            print(f"  - {k}: {base.get(k,0)} -> {cur[k]}")
        return 1
    print("PASS: check-test-quality", cur)
    return 0


if __name__ == "__main__":
    sys.exit(main())
