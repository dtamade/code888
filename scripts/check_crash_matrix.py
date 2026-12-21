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
STAGES = ("after_user", "after_assistant", "before_done", "tool_inflight",
          "tool_committed")
TOOL_STAGES = {"tool_inflight", "tool_committed"}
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


def tool_fixture(root, stage):
    """R914：让 replay provider 发一条 tool_use，从而触发工具批与
    intent-commit 台账。恒定重放会让 turn 多轮，但 SIGKILL 落在第一批
    intent 之后，台账里恰好留下一条未配对的 intent。"""
    path = os.path.join(root, "fixture-" + stage + ".json")
    payload = {"deltas": [
        {"kind": "tool_use_start", "tool_id": "call_1",
         "tool_name": "bash", "tool_index": 0},
        {"kind": "tool_use_end", "tool_id": "call_1",
         "tool_name": "bash", "tool_index": 0,
         "tool_input": "{\"cmd\":\"echo crash\"}"},
        {"kind": "message_end", "finish_reason": "tool_calls", "done": True},
    ]}
    with open(path, "w", encoding="utf-8") as f:
        json.dump(payload, f)
    return path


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
    provider = "replay" if stage in TOOL_STAGES else "fake"
    if stage in TOOL_STAGES:
        env["CODE888_REPLAY_FIXTURE"] = tool_fixture(root, stage)
    p = subprocess.Popen(
        [binary, "analyze", "--local", "--provider", provider,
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
    tl = doc["tool_ledger"]
    warn_findings = [f for f in doc["findings"]
                     if f["severity"] == "warn"]
    assert len(warn_findings) == doc["counts"]["warnings"], \
        f"stage {stage}: counts/findings disagree: {doc['counts']} vs {warn_findings}"
    if stage == "tool_inflight":
        # R914 决定性断言：intent 已 fsync、工具未 dispatch 时被 SIGKILL，
        # 崩溃后必须显式报「in-flight 未决」——不谎报已提交、不自动重放。
        assert tl["exists"] is True and tl["in_flight"] == 1 and tl["commits"] == 0, \
            f"stage {stage}: expected 1 in-flight/0 commits, got {tl}"
        bad = (tl["bad_json"] + tl["bad_hash"] + tl["bad_version"] +
               tl["bad_seq"] + tl["duplicate"] + tl["orphan_commit"])
        assert bad == 0, \
            f"stage {stage}: ledger evidence damaged: {tl}"
        assert doc["counts"]["warnings"] >= 1, \
            f"stage {stage}: in-flight must be a visible warning: {doc['counts']}"
        assert any(f["code"] == "unresolved_call" for f in warn_findings), \
            f"stage {stage}: json missing per-call unresolved_call finding: {warn_findings}"
    elif stage == "tool_committed":
        # R148 决定性断言：commit 已 fsync 后崩溃，必须报「已提交」而不是
        # 继续挂着 in-flight；两边分得清，台账才有判定力。
        assert tl["exists"] is True and tl["in_flight"] == 0, \
            f"stage {stage}: expected no in-flight, got {tl}"
        assert tl["commits"] >= 1 and tl["committed"] >= 1, \
            f"stage {stage}: expected a committed call, got {tl}"
        bad = (tl["bad_json"] + tl["bad_hash"] + tl["bad_version"] +
               tl["bad_seq"] + tl["duplicate"] + tl["orphan_commit"])
        assert bad == 0, \
            f"stage {stage}: ledger evidence damaged: {tl}"
        assert not any(f["code"] == "unresolved_call" for f in warn_findings), \
            f"stage {stage}: committed call still reported unresolved: {warn_findings}"
    else:
        # R917：所有阶段（含无 in-flight 者）都须 counts/findings 自洽。
        assert tl["in_flight"] == 0, \
            f"stage {stage}: unexpected in-flight tool intent: {tl}"

    r = cli(binary, ["session", "recover", "--session", "crash"], home, work)
    rec = r.stdout.decode(errors="replace")
    assert r.returncode == 0, \
        f"stage {stage}: recover rc={r.returncode} err={r.stderr[:160]}"
    # 写点都在 journal 终态之前：未收尾 intent 必须可见（诚实恢复提示）。
    assert rec.startswith("t") and "prompt=crash at " + stage in rec, \
        f"stage {stage}: recover did not expose unfinished intent: {rec[:200]}"

    r = cli(binary, ["session", "replay", "crash", "--all"], home, work)
    rep = (r.stdout + r.stderr).decode(errors="replace")
    assert r.returncode == 0, \
        f"stage {stage}: replay --all rc={r.returncode} out={rep[:200]}"
    if stage == "after_user":
        assert rep.startswith("ok turns=0"), \
            f"stage {stage}: expected zero recordings: {rep[:200]}"
    elif stage in TOOL_STAGES:
        assert rep.startswith("ok turns=1"), \
            f"stage {stage}: expected one verified recording: {rep[:200]}"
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
