#!/usr/bin/env python3
"""CLI 启动路径探针（G-36 入库；原 /tmp/head2head/probe_cli.py 同口径重建）。

测 `code888 --version`（及可选对端）的进程启动 + 版本路径墙钟：
  - 默认 1 次预热丢弃 + 5 轮采样，报 first/median/min/max（ms）。
  - 文件系统缓存为**热**口径（冷启需 root drop_caches，标注未验证）。
  - 环境剔除 provider/API-key 变量，避免启动期网络/密钥分支干扰。

用法：
  python3 probes/cli_startup.py [--rounds 5] [--warmup 1]
      [--bin build/bin/code888] [--grok /path/to/grok] [--json PATH]

退出码：0 = 采样完成且每轮 rc=0；1 = 二进制缺失/任一轮非零；2 = 参数错误。
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def clean_env():
    env = dict(os.environ)
    for key in (
        "ANTHROPIC_API_KEY",
        "OPENAI_API_KEY",
        "CODE888_CLAUDE_API_KEY",
        "CODE888_OPENAI_API_KEY",
        "CODE888_PROVIDER",
    ):
        env.pop(key, None)
    return env


def one_run(bin_path, args, env):
    t0 = time.perf_counter()
    try:
        proc = subprocess.run(
            [bin_path] + args,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            env=env,
            timeout=30,
        )
        rc = proc.returncode
    except (OSError, subprocess.TimeoutExpired):
        return None, -1
    return (time.perf_counter() - t0) * 1000.0, rc


def measure(label, bin_path, args, rounds, warmup):
    env = clean_env()
    for _ in range(warmup):
        one_run(bin_path, args, env)
    samples = []
    bad = []
    for i in range(rounds):
        ms, rc = one_run(bin_path, args, env)
        if ms is None or rc != 0:
            bad.append({"round": i, "rc": rc})
            continue
        samples.append(ms)
    if not samples:
        return {"label": label, "bin": bin_path, "samples": [], "bad": bad}
    vals = sorted(samples)
    return {
        "label": label,
        "bin": bin_path,
        "args": args,
        "rounds": rounds,
        "warmup": warmup,
        "samples_ms": samples,
        "first_ms": samples[0],
        "median_ms": vals[len(vals) // 2],
        "min_ms": vals[0],
        "max_ms": vals[-1],
        "bad": bad,
    }


def print_report(rep):
    if not rep["samples_ms"]:
        print("%-8s %s  FAIL (no clean sample, bad=%r)" % (rep["label"], rep["bin"], rep["bad"]))
        return
    print(
        "%-8s %s  first=%.2fms median=%.2fms min=%.2fms max=%.2fms n=%d bad=%d"
        % (
            rep["label"],
            rep["bin"],
            rep["first_ms"],
            rep["median_ms"],
            rep["min_ms"],
            rep["max_ms"],
            len(rep["samples_ms"]),
            len(rep["bad"]),
        )
    )


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--rounds", type=int, default=5)
    ap.add_argument("--warmup", type=int, default=1)
    ap.add_argument("--bin", default=os.path.join(ROOT, "build/bin/code888"))
    ap.add_argument("--grok", default=None, help="可选对端二进制（如 grok）")
    ap.add_argument("--json", default=None)
    args = ap.parse_args(argv)

    if args.rounds < 1 or args.rounds > 50 or args.warmup < 0 or args.warmup > 10:
        print("FAIL: rounds 1..50, warmup 0..10", file=sys.stderr)
        return 2
    if not os.path.isfile(args.bin):
        print("FAIL: %s missing (run make code888)" % args.bin, file=sys.stderr)
        return 2

    print("CLI startup probe (warm FS cache; cold start needs root drop_caches)")
    reports = [measure("code888", args.bin, ["--version"], args.rounds, args.warmup)]
    if args.grok:
        if os.path.isfile(args.grok):
            reports.append(measure("grok", args.grok, ["--version"], args.rounds, args.warmup))
        else:
            print("WARN: grok binary not found: %s" % args.grok, file=sys.stderr)
    for rep in reports:
        print_report(rep)

    if args.json:
        os.makedirs(os.path.dirname(os.path.abspath(args.json)), exist_ok=True)
        with open(args.json, "w", encoding="utf-8") as f:
            json.dump({"reports": reports}, f, ensure_ascii=False, indent=2)

    rc = 0
    for rep in reports:
        if not rep["samples_ms"] or rep["bad"]:
            rc = 1
    print("RESULT: %s" % ("PASS" if rc == 0 else "FAIL"))
    return rc


if __name__ == "__main__":
    sys.exit(main())
