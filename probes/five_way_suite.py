#!/usr/bin/env python3
"""R195 端到端五方任务套件：一组真实任务的总分。

任务（全部实际运行，不读历史表）：
  1. 共享 bugfix（同一 repo/模型/题，五家都能做）—— 检验一般 agent 工作；
  2. 慢仓有界检索（15s 内给 partial）—— R192；
  3. 离线本地模型零配置（全新 HOME）—— R191；
  4. 最后 turn 文件回滚 —— R189；
  5. 跨 agent MCP 导入 —— R187。

计分：每个任务每方 PASS/FAIL；共享任务五家都可能 PASS，能力任务只有
code888 有对应产品面。`--assert` 要求 code888 满分且严格高于每一家对手。

用法：
  python3 probes/five_way_suite.py [--bin PATH] [--assert]
"""

import argparse
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PROBES = os.path.join(ROOT, "probes")
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
AGENTS = ("code888", "opencode", "codex", "grok", "dsh")


def run_probe(name, binary, timeout=900):
    p = os.path.join(PROBES, name)
    try:
        r = subprocess.run([sys.executable, p, "--bin", binary],
                           capture_output=True, text=True, timeout=timeout,
                           stdin=subprocess.DEVNULL)
        return (r.stdout or "") + (r.stderr or "")
    except subprocess.TimeoutExpired:
        return "<timeout>"


def parse_all(out, agent):
    return re.search(r"^\s*PASS\s+%s\b" % re.escape(agent), out, re.M) is not None


def parse_code888_only(out, agent):
    if agent == "code888":
        return re.search(r"^\s*PASS\s+code888\b", out, re.M) is not None
    # probes print "ok" when the rival correctly failed the capability;
    # "FAIL" means the rival achieved it (so code888 has no lead).
    return re.search(r"^\s*FAIL\s+%s\b" % re.escape(agent), out, re.M) is not None


TASKS = (
    ("shared bugfix", "five_way_bugfix.py", parse_all),
    ("bounded search", "search_deadline_five_way.py", parse_code888_only),
    ("offline zero-config", "zero_config_local_capability.py", parse_code888_only),
    ("last-turn undo", "session_undo_capability.py", parse_code888_only),
    ("MCP import", "opencode_mcp_import_capability.py", parse_code888_only),
)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: suite binary not found: " + binary)
        return 2

    score = {a: 0 for a in AGENTS}
    print("suite: five-way end-to-end task matrix (all probes are re-run)")
    for title, probe, parser in TASKS:
        print("  [%s]" % title)
        out = run_probe(probe, binary)
        if out == "<timeout>":
            print("    SKIP (probe timeout)")
            continue
        row = []
        for a in AGENTS:
            ok = parser(out, a)
            if ok:
                score[a] += 1
            row.append("%s=%s" % (a, "P" if ok else "F"))
        print("    " + " ".join(row))

    print("  totals: " + " ".join(
        "%s=%d/%d" % (a, score[a], len(TASKS)) for a in AGENTS))
    best_rival = max(score[a] for a in AGENTS if a != "code888")
    win = score["code888"] == len(TASKS) and score["code888"] > best_rival
    print("  => code888=%d, best rival=%d: %s" % (
        score["code888"], best_rival, "SUITE WIN" if win else "no suite win"))

    if args.do_assert and not win:
        print("FAILED: five-way-suite (code888 did not win the matrix)")
        return 2
    if args.do_assert:
        print("PASS: five-way-suite (code888 wins %d/%d; best rival %d)" % (
            score["code888"], len(TASKS), best_rival))
    else:
        print("measured: five-way-suite")
    return 0


if __name__ == "__main__":
    sys.exit(main())
