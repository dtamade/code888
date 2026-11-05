#!/usr/bin/env python3
# 全量须经顶层：make FULL=1 check-crash-matrix；禁直跑全量（资源节流）。
"""R911 会话崩溃一致性矩阵（真实 SIGKILL × 多时点）。

三仓审计（codex/opencode/grok-build）一致确认：没有「turn 进行中 SIGKILL，
再恢复并断言」的测试。本脚本用确定性注入替代墙钟竞态：

  CODE888_CRASH_STAGE=<stage>          目标写点
  CODE888_CRASH_READY_FILE=<path>      到达写点后由子进程创建
  外部脚本等就绪文件出现 → os.kill(pid, SIGKILL) → 删除就绪文件

每个阶段独立 fresh HOME；崩溃后用产品命令（非内部夹具）做 oracle：
  session verify    完整性必须 ok（坏行/坏头/坏 journal 一律不接受）
  session recover   早期阶段必须列出未收尾 turn；before_done 允许但必须诚实
  session replay --all  有飞行记录时必须全绿，无记录时如实 ok turns=0

用法: python3 scripts/check_crash_matrix.py [--bin build/bin/code888]
返回 0 = 全部通过；非 0 = 任一阶段断言失败。
"""
import argparse
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time

BIN = "build/bin/code888"
STAGES = ("after_user", "after_assistant", "before_done")
READY_WAIT = 15.0


def cli(binary, args, home, work):
    env = dict(os.environ)
    env["HOME"] = home
    env["CODE888_HOME"] = os.path.join(home, ".code888")
    return subprocess.run([binary, *args], cwd=work, env=env,
                          capture_output=True, timeout=30)


def wait_ready(path, proc):
    deadline = time.monotonic() + READY_WAIT
    while time.monotonic() < deadline:
        if os.path.exists(path):
            return True
        if proc.poll() is not None:
            return False
        time.sleep(0.01)
    return False


def crash_at(binary, root, stage):
    home = os.path.join(root, "home-" + stage)
    work = os.path.join(root, "ws-" + stage)
    os.makedirs(home, exist_ok=True)
    os.makedirs(work, exist_ok=True)
    ready = os.path.join(root, "ready-" + stage)
    env = dict(os.environ)
    env["HOME"] = home
    env["CODE888_HOME"] = os.path.join(home, ".code888")
    env["CODE888_CRASH_STAGE"] = stage
    env["CODE888_CRASH_READY_FILE"] = ready
    p = subprocess.Popen(
        [binary, "analyze", "--local", "--provider", "fake",
         "-s", "crash", "crash at " + stage],
        cwd=work, env=env, stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL)
    if not wait_ready(ready, p):
        p.kill()
        p.wait(timeout=10)
        raise AssertionError(f"stage {stage}: ready file never appeared")
    os.kill(p.pid, signal.SIGKILL)
    p.wait(timeout=10)
    if os.path.exists(ready):
        os.remove(ready)
    assert p.returncode == -signal.SIGKILL, \
        f"stage {stage}: expected SIGKILL, got rc={p.returncode}"
    return home, work


def check_stage(binary, root, stage):
    home, work = crash_at(binary, root, stage)
    r = cli(binary, ["session", "verify", "--session", "crash"], home, work)
    out = r.stdout.decode(errors="replace")
    assert r.returncode == 0 and out.startswith("session crash ok=TRUE"), \
        f"stage {stage}: verify not clean rc={r.returncode} out={out[:200]} err={r.stderr[:200]}"
    assert "error " not in out, f"stage {stage}: verify has error findings: {out[:200]}"

    r = cli(binary, ["session", "verify", "--session", "crash",
                     "--format", "json"], home, work)
    doc = json.loads(r.stdout.decode(errors="replace"))
    assert doc["ok"] is True and doc["counts"]["errors"] == 0, \
        f"stage {stage}: json report not clean: {doc}"

    r = cli(binary, ["session", "recover", "--session", "crash"], home, work)
    rec = r.stdout.decode(errors="replace")
    assert r.returncode == 0, \
        f"stage {stage}: recover rc={r.returncode} err={r.stderr[:160]}"
    # 三个写点都在 journal 终态之前：未收尾 intent 必须可见（诚实恢复提示）。
    assert rec.startswith("t") and "prompt=crash at " + stage in rec, \
        f"stage {stage}: recover did not expose unfinished intent: {rec[:200]}"

    r = cli(binary, ["session", "replay", "crash", "--all"], home, work)
    rep = (r.stdout + r.stderr).decode(errors="replace")
    assert r.returncode == 0, \
        f"stage {stage}: replay --all rc={r.returncode} out={rep[:200]}"
    if stage == "after_user":
        assert rep.startswith("ok turns=0"), \
            f"stage {stage}: expected zero recordings: {rep[:200]}"
    else:
        assert rep.startswith("ok turns=1"), \
            f"stage {stage}: expected one verified recording: {rep[:200]}"
    print(f"PASS: SIGKILL at {stage} — verify clean, intent visible, replay honest")


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=BIN)
    ap.add_argument("--only", default=None,
                    help="comma-separated subset of " + ",".join(STAGES))
    args = ap.parse_args(argv)
    binary = os.path.abspath(args.bin)
    if not os.path.isfile(binary):
        print(f"missing binary {binary}", file=sys.stderr)
        return 2
    stages = STAGES
    if args.only is not None:
        if args.only.strip() == "":
            print("FAIL: --only empty", flush=True)
            return 2
        stages = tuple(x.strip() for x in args.only.split(","))
        if not set(stages).issubset(set(STAGES)):
            print("FAIL: --only unknown stage", flush=True)
            return 2
    root = tempfile.mkdtemp(prefix="code888-crash-matrix-")
    try:
        for stage in stages:
            check_stage(binary, root, stage)
    except BaseException:
        print(f"evidence kept at {root}", flush=True)
        raise
    else:
        shutil.rmtree(root, ignore_errors=True)
    print("PASS: crash matrix all stages green")
    return 0


if __name__ == "__main__":
    sys.exit(main())
