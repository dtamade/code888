#!/usr/bin/env python3
"""统一能力记分卡：解析 docs/capability-scorecard.md 并判定是否 done（R164）。

规则（单源在记分卡抬头，本脚本实现）：
  1. 无 lag；
  2. 无 partial / unmeasured；
  3. 权重 3 的维度必须 lead 或 parity，且至少 2/3 为 lead；
  4. lead 权重 > parity 权重。

默认只报告并退出 0；`--assert-done` 在未满足时退出 1（供目标收口门使用）。
解析失败/重复维度退出 2。

用法：
  python3 scripts/check_capability_scorecard.py
  python3 scripts/check_capability_scorecard.py --assert-done
"""
import argparse
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DOC = os.path.join(ROOT, "docs", "capability-scorecard.md")
STATUSES = {"lead", "parity", "partial", "lag", "n-a", "unmeasured"}
ROW = re.compile(r"^\|\s*([^|]+?)\s*\|\s*([123])\s*\|\s*([a-z-]+)\s*\|\s*([^|]+?)\s*\|$")


def load():
    rows = []
    seen = set()
    with open(DOC, encoding="utf-8") as f:
        for line in f:
            m = ROW.match(line.strip())
            if not m:
                continue
            name, weight, status, evidence = m.groups()
            if name in ("维度",) or set(name) <= set("- "):
                continue
            if status not in STATUSES:
                raise ValueError(f"bad status {status!r} for {name}")
            if name in seen:
                raise ValueError(f"duplicate dimension {name!r}")
            seen.add(name)
            rows.append({"name": name, "weight": int(weight),
                         "status": status, "evidence": evidence})
    if not rows:
        raise ValueError("no scorecard rows parsed")
    return rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--assert-done", action="store_true")
    args = ap.parse_args()
    try:
        rows = load()
    except Exception as e:  # noqa: BLE001
        print(f"FAIL: scorecard parse: {e}")
        return 2

    by = {s: [r for r in rows if r["status"] == s] for s in STATUSES}
    w = {s: sum(r["weight"] for r in by[s]) for s in STATUSES}
    denominator = w["lead"] + w["parity"] + w["partial"] + w["lag"]
    score = (w["lead"] + w["partial"] / 2 - w["lag"]) / denominator
    print(f"dimensions={len(rows)} "
          f"lead={len(by['lead'])} parity={len(by['parity'])} "
          f"partial={len(by['partial'])} lag={len(by['lag'])} "
          f"n-a={len(by['n-a'])} unmeasured={len(by['unmeasured'])}")
    print(f"weighted: lead={w['lead']} parity={w['parity']} "
          f"partial={w['partial']} lag={w['lag']} "
          f"n-a={w['n-a']} unmeasured={w['unmeasured']}")
    print(f"score={score:.3f} (lead+partial/2-lag over lead+parity+partial+lag)")

    fails = []
    if by["lag"]:
        fails.append("lag present: " + ", ".join(r["name"] for r in by["lag"]))
    gaps_any = [r for r in rows
                if r["status"] in ("partial", "unmeasured")]
    if gaps_any:
        fails.append("partial/unmeasured: "
                     + ", ".join(r["name"] for r in gaps_any))
    w3_rows = [r for r in rows if r["weight"] == 3]
    w3_bad = [r for r in w3_rows if r["status"] not in ("lead", "parity")]
    if w3_bad:
        fails.append("weight-3 not lead/parity: "
                     + ", ".join(r["name"] for r in w3_bad))
    w3_leads = [r for r in w3_rows if r["status"] == "lead"]
    if len(w3_leads) * 3 < len(w3_rows) * 2:
        fails.append(f"weight-3 leads {len(w3_leads)}/{len(w3_rows)} < 2/3")
    if not (w["lead"] > w["parity"]):
        fails.append(f"lead weight {w['lead']} <= parity {w['parity']}")

    gaps = sorted([r for r in rows if r["status"] in
                   ("lag", "partial", "unmeasured")],
                  key=lambda r: (-r["weight"], r["status"]))
    for r in gaps:
        print(f"  gap: w{r['weight']} {r['status']:10s} {r['name']} "
              f"({r['evidence']})")

    if not fails:
        print("DONE: scorecard proves an overall lead")
        return 0
    print("NOT DONE:")
    for f in fails:
        print("  - " + f)
    return 1 if args.assert_done else 0


if __name__ == "__main__":
    sys.exit(main())
