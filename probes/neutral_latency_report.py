#!/usr/bin/env python3
"""R209 中性套件耗时配对报告（只读；从 run log 提取，不重跑）。

输入是 `probes/five_way_neutral_tasks.py` 的 stdout 日志（可多份=多次重复）。
输出：

- 每方通过数 / 样本数 / 中位耗时；
- 逐 (重复, 题目) 配对：code888 是否快于每一家（仅双方都 PASS 的样本）；
- 中位耗时差（负=code888 更快）。

用法：
  python3 probes/neutral_latency_report.py /dev/shm/r209-full*.log
"""
import re
import statistics
import sys

LINE = re.compile(r"^\s+(PASS|FAIL)\s+(\S+)\s+rc=(\d+)\s+([0-9.]+)s")
TASK = re.compile(r"^\s{2}\[(.+?)\]")


def parse(path):
    rows = []
    task = ""
    for line in open(path, encoding="utf-8", errors="replace"):
        m = TASK.match(line)
        if m:
            task = m.group(1)
            continue
        m = LINE.match(line)
        if m and task:
            rows.append({"task": task, "agent": m.group(2),
                         "ok": m.group(1) == "PASS", "secs": float(m.group(4))})
    return rows


def main():
    paths = sys.argv[1:]
    if not paths:
        print("usage: neutral_latency_report.py <log> [<log> ...]")
        return 1
    runs = [parse(p) for p in paths]
    agents = []
    for r in runs:
        for row in r:
            if row["agent"] not in agents:
                agents.append(row["agent"])
    if "code888" not in agents:
        print("FAIL: no code888 rows in the logs")
        return 2

    print("reps=%d" % len(runs))
    print("  %-10s %-8s %-9s" % ("agent", "pass", "median"))
    for a in agents:
        rows = [row for r in runs for row in r if row["agent"] == a]
        ok = sum(1 for row in rows if row["ok"])
        med = statistics.median([row["secs"] for row in rows]) if rows else 0.0
        print("  %-10s %-8s %6.1fs" % (a, "%d/%d" % (ok, len(rows)), med))

    # Pair by (run index, task); only pairs where both passed.
    print("  paired (code888 faster, only both-PASS):")
    for rival in [a for a in agents if a != "code888"]:
        wins = 0
        pairs = 0
        deltas = []
        for r in runs:
            by_task = {}
            for row in r:
                if row["ok"] and row["agent"] in ("code888", rival):
                    by_task.setdefault(row["task"], {})[row["agent"]] = row["secs"]
            for task, t in by_task.items():
                if "code888" not in t or rival not in t:
                    continue
                pairs += 1
                d = t["code888"] - t[rival]
                deltas.append(d)
                if d < 0:
                    wins += 1
        if pairs:
            print("    %-10s %2d/%2d faster, median delta %+5.1fs"
                  % (rival, wins, pairs, statistics.median(deltas)))
        else:
            print("    %-10s no paired samples" % rival)
    return 0


if __name__ == "__main__":
    sys.exit(main())
