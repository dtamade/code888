#!/usr/bin/env python3
# E-T5 g6 — PTY 场景端到端延迟量测（PERFORMANCE §4.4 回写取证单源脚本）。
#
# 用法: python3 e2e/pty_scene_latency.py [--rounds N] [--scene NAME]...
#         [--yaml-dir DIR] [--timeout-ms MS] [--json]
#
# 口径（§4.4 方法直译）：真 tmux 起场景（注入时刻 = 发起 new-session 前）→
# ~25ms 轮询 capture-pane 直到该场景 contains / first_line_contains 全部命中
# （≈首帧像素稳定）→ 命中时刻 − 注入时刻 = 单轮端到端延迟；缺省 5 轮取中位数。
# 场景源复用 tests/tui/pty/*.yaml（同名场景）；backend: pty-smoke 拒测
# （真交互时序面由 scripts/smoke_tui.py 覆盖，K15 裁决见 pty-harness-ruling.md）。
#
# 缺省场景 = 编辑器三场景（editor-open-first-paint / editor-plan-undo /
# editor-upgrade-save）。任一轮超时 → rc=1（不虚构绿）。
from __future__ import annotations

import argparse
import json
import os
import re
import shlex
import statistics
import subprocess
import sys
import time

DEFAULT_SCENES = [
    "editor-open-first-paint",
    "editor-plan-undo",
    "editor-upgrade-save",
    "editor-type",
]

# E3-T4：场景端到端中位数上限（注入 → 断言全部命中）。只收有阈值的场景；
# 未列场景维持只报告。editor-type = 进程启动 + 100 键→帧探针 + 断言输出，
# 初值按本机实测中位数量级放宽到 ~4×（共享机 load 摆动容差），并按 K121
# 形状先松后紧：故意改坏（--type 去掉、阈值调到不可达）即红。
MEDIAN_MAX_MS = {
    "editor-type": 300.0,
}
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def parse_scene(path: str) -> dict:
    with open(path, encoding="utf-8") as fh:
        text = fh.read()

    def one(pat: str) -> str:
        m = re.search(pat, text, re.M)
        return m.group(1) if m else ""

    cols = one(r"^size: \{cols: ([0-9]+),")
    rows = one(r"^size: \{cols: [0-9]+, rows: ([0-9]+)\}")
    return {
        "name": one(r"^name: (.+)$"),
        "backend": one(r"^backend: (.+)$"),
        "cols": int(cols) if cols else 120,
        "rows": int(rows) if rows else 40,
        "cmd": one(r"^command: '(.*)'$"),
        "needles": re.findall(r'^  - contains: "(.*)"$', text, re.M),
        "first": re.findall(r'^  - first_line_contains: "(.*)"$', text, re.M),
        "path": path,
    }


def tmux(*argv: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["tmux", *argv], capture_output=True, text=True, check=False
    )


def run_round(scene: dict, timeout_ms: int, seq: int) -> float | None:
    sess = "lat-%s-%d-%d" % (
        re.sub(r"[^a-z0-9]", "-", scene["name"].lower()),
        os.getpid(),
        seq,
    )
    inner = "bash -c " + shlex.quote(scene["cmd"])
    t0 = time.monotonic()
    tmux(
        "new-session", "-d",
        "-x", str(scene["cols"]), "-y", str(scene["rows"]),
        "-s", sess, inner,
    )
    hit: float | None = None
    deadline = t0 + timeout_ms / 1000.0
    try:
        while time.monotonic() < deadline:
            out = tmux("capture-pane", "-p", "-t", sess).stdout
            ok = all(n in out for n in scene["needles"])
            if ok and scene["first"]:
                first_line = out.split("\n", 1)[0]
                ok = all(f in first_line for f in scene["first"])
            if ok:
                hit = (time.monotonic() - t0) * 1000.0
                break
            time.sleep(0.025)
    finally:
        tmux("kill-session", "-t", sess)
    return hit


def main() -> int:
    ap = argparse.ArgumentParser(description="PTY scene end-to-end latency measurement")
    ap.add_argument("--rounds", type=int, default=5)
    ap.add_argument("--scene", action="append", dest="scenes", default=None,
                    help="scene name (yaml file stem or name: field); repeatable")
    ap.add_argument("--yaml-dir", default=os.path.join(ROOT, "tests", "tui", "pty"))
    ap.add_argument("--timeout-ms", type=int, default=8000)
    ap.add_argument("--json", action="store_true", help="also print JSON block")
    args = ap.parse_args()

    if args.rounds < 1:
        print("pty_scene_latency: --rounds must be >= 1", file=sys.stderr)
        return 2

    wanted = args.scenes if args.scenes else DEFAULT_SCENES
    scenes = []
    for want in wanted:
        path = os.path.join(args.yaml_dir, want + ".yaml")
        if not os.path.exists(path):
            path = os.path.join(args.yaml_dir, want)
        if not os.path.exists(path):
            print(f"pty_scene_latency: scene not found: {want}", file=sys.stderr)
            return 2
        scene = parse_scene(path)
        if scene["backend"] == "pty-smoke":
            print(f"pty_scene_latency: {scene['name']} backend=pty-smoke 拒测（smoke_tui.py 覆盖）", file=sys.stderr)
            return 2
        if not scene["needles"] and not scene["first"]:
            print(f"pty_scene_latency: {scene['name']} has no assertion needles", file=sys.stderr)
            return 2
        scenes.append(scene)

    # tmux 服务器预热：首轮不把 server 冷启开销记进场景延迟。
    tmux("start-server")

    results = []
    rc = 0
    timeout_failed = False
    threshold_failed = False
    seq = 0
    for scene in scenes:
        rounds = []
        for _ in range(args.rounds):
            seq += 1
            ms = run_round(scene, args.timeout_ms, seq)
            if ms is None:
                print(f"TIMEOUT {scene['name']} round {len(rounds) + 1} (>{args.timeout_ms}ms)")
                rounds.append(None)
                rc = 1
                timeout_failed = True
            else:
                rounds.append(ms)
        good = [m for m in rounds if m is not None]
        if good:
            median = statistics.median(good)
            print("ROUNDS %s %s" % (scene["name"], " ".join("%.2f" % m for m in rounds if m is not None)))
            print("MEDIAN %s %.2fms (min %.2f max %.2f n=%d)" % (
                scene["name"], median, min(good), max(good), len(good)))
            max_ms = MEDIAN_MAX_MS.get(scene["name"])
            if max_ms is not None:
                if median <= max_ms:
                    print("THRESHOLD %s %.2fms <= %.2fms PASS" % (
                        scene["name"], median, max_ms))
                else:
                    print("THRESHOLD %s %.2fms > %.2fms FAIL" % (
                        scene["name"], median, max_ms))
                    rc = 1
                    threshold_failed = True
            results.append({
                "scene": scene["name"],
                "rounds": [round(m, 3) for m in good],
                "median_ms": round(median, 3),
                "min_ms": round(min(good), 3),
                "max_ms": round(max(good), 3),
                "max_median_ms": max_ms,
            })
        else:
            results.append({"scene": scene["name"], "rounds": [], "median_ms": None})

    if args.json:
        print("JSON " + json.dumps({"rounds": args.rounds, "results": results}, ensure_ascii=False))
    if rc != 0:
        why = "threshold" if threshold_failed and not timeout_failed else (
            "timeout" if timeout_failed and not threshold_failed else "timeout+threshold")
        print("pty_scene_latency: FAILED (%s)" % why)
    else:
        print("pty_scene_latency: 全部命中 (scenes=%d rounds=%d)" % (len(scenes), args.rounds))
    return rc


if __name__ == "__main__":
    sys.exit(main())
