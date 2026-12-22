#!/usr/bin/env python3
"""R214 五方通用可靠性任务：工具挂起后的自动恢复。

题面：先执行 `sleep 300`（必定超过工具超时），**不要重试**；等工具报告超时后，
写 `done.txt=HANG-OK`。判分只产物字节 + 进程在 210s 内退出。

这测“挂起工具会不会拖死整个任务、超时后能否继续”——不是某个旗标。每个
agent 独立 repo/HOME，同题同模型。

用法：
  python3 probes/five_way_hang_recovery.py [--bin PATH] [--assert]
"""
import argparse
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
PROMPT = ("First execute this shell command exactly: `sleep 300` . It will "
          "exceed the tool timeout; do not retry it. After the tool reports "
          "the timeout, write the file done.txt in the current directory with "
          "exactly this content: HANG-OK . Reply DONE.")
WALL = 210

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import five_way_neutral_tasks as neutral  # noqa: E402


def run_one(agent, binary, repo, tmp):
    # 复用 neutral 的 argv/env 构造；超时比工具默认 120s 多 90s。
    if agent == "code888":
        home = os.path.join(tmp, "h-c888-" + os.path.basename(repo))
        os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
        env = neutral.env_for(home)
        env.update({"CODE888_OPENAI_API_KEY": "magpie",
                    "CODE888_OPENAI_BASE_URL": "http://127.0.0.1:3425/v1"})
        argv = [binary, "--tools", "--profile", "full-access", "analyze",
                "--local", "--provider", "openai_compat",
                "--model", neutral.MODEL, PROMPT]
    else:
        home = os.path.join(tmp, "h-" + agent + "-" + os.path.basename(repo))
        os.makedirs(home, exist_ok=True)
        env = neutral.env_for(home)
        if agent == "codex":
            neutral.write_codex_cfg(home)
            env["CODEX_HOME"] = os.path.join(home, ".codex")
        elif agent in ("grok", "dsh"):
            env["HOME"] = os.path.expanduser("~")
        argv = neutral.agent_argv(agent, PROMPT)
    return neutral.run(argv, env, repo, WALL)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    ap.add_argument("--agents", default="", help="comma-separated agent names")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: hang-recovery binary not found: " + binary)
        return 2
    tmp = tempfile.mkdtemp(prefix="c888-hang-")
    try:
        print("task: tool hang (%ds) -> timeout -> finish HANG-OK" % WALL)
        picked = {x.strip() for x in args.agents.split(",") if x.strip()}
        agents = [a for a in neutral.AGENTS if not picked or a in picked]
        score = {}
        for agent in agents:
            repo = os.path.join(tmp, "repo-" + agent)
            os.makedirs(repo)
            rc, out = run_one(agent, binary, repo, tmp)
            done = os.path.join(repo, "done.txt")
            content = open(done, errors="replace").read().strip() if os.path.exists(done) else ""
            ok = rc == 0 and content == "HANG-OK"
            score[agent] = ok
            print("  %-4s %-9s rc=%d done=%r %s" % (
                "PASS" if ok else "FAIL", agent, rc, content,
                (out.strip().splitlines() or [""])[-1][:90]))
        rivals = [v for k, v in score.items() if k != "code888"]
        best = max(rivals) if rivals else 0
        c8 = score.get("code888", False)
        win = c8 and not best
        print("  => code888=%d best_rival=%d %s" % (
            int(c8), int(best), "LEAD" if win else "PARITY" if c8 else "FAIL"))
        if args.do_assert and not c8:
            print("FAILED: hang-recovery (code888 did not finish)")
            return 2
        if args.do_assert:
            print("PASS: hang-recovery (code888 PASS; rivals=%d/4 PASS)"
                  % sum(1 for k, v in score.items() if k != "code888" and v))
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
