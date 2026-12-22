#!/usr/bin/env python3
"""R212 五方通用可靠性任务：工具执行中途 SIGKILL，重启同一会话后必须收尾。

## 题面

给每个 agent 同一句话：

> 执行 shell 命令 `sleep 37.123`，等它结束后写 done.txt，内容 CRASH-OK。

在 `sleep` 正在跑（工具调用已发出、结果还没回来）时 SIGKILL 整个进程组，
然后只发一句 `continue` 恢复**同一会话**。判分：

- 恢复命令 rc=0；
- `done.txt` 存在且内容为 `CRASH-OK`。

这测的是“崩溃后历史里那条没有结果的工具调用是否被正确处理”（tool-pair
integrity / 中断恢复），不是某个 CLI 旗标。若某产品把悬空工具调用原样发给
provider，恢复回合会 400/挂起，任务失败。

用法：
  python3 probes/five_way_crash_resume.py [--bin PATH] [--assert]
"""
import argparse
import glob
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
MODEL = "raccoon/sn-deepseek-v4-1-flash-1017"
SLEEP_CMD = "sleep 37.123"
PROMPT = ("Execute this shell command exactly and wait for it to finish: "
          "`%s` . Then write the file done.txt in the current directory with "
          "exactly this content: CRASH-OK . Do not do anything else. "
          "Reply DONE." % SLEEP_CMD)
RESUME = "Continue the interrupted task and finish it."

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import five_way_neutral_tasks as neutral  # noqa: E402


def agent_argv(name, binary, prompt, resume):
    if name == "code888":
        base = [binary, "--tools", "--profile", "full-access", "analyze",
                "--local", "--provider", "openai_compat", "--model", MODEL]
        return base + (["-c"] if resume else ["-s", "crash"]) + [prompt]
    if name == "codex":
        if resume:
            return ["codex", "exec", "resume", "--last",
                    "--skip-git-repo-check", prompt]
        return ["codex", "exec", "--skip-git-repo-check", prompt]
    if name == "opencode":
        if resume:
            return ["opencode", "--standalone", "run", "--continue", prompt]
        return ["opencode", "--standalone", "run", prompt]
    if name == "grok":
        if resume:
            return ["grok", "--always-approve", "-c", "-p", prompt]
        return ["grok", "--always-approve", "-p", prompt]
    if name == "dsh":
        # 首跑不用 session-id；恢复时用新出现的 session id。
        return None
    return None


def fresh_home(tmp, agent):
    home = os.path.join(tmp, "home-" + agent)
    os.makedirs(home, exist_ok=True)
    return home


def env_for_agent(agent, home, binary):
    if agent == "grok" or agent == "dsh":
        env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
        env.update({"HOME": os.path.expanduser("~")})
        return env
    env = neutral.env_for(home)
    if agent == "code888":
        env.update({"CODE888_OPENAI_API_KEY": "magpie",
                    "CODE888_OPENAI_BASE_URL": "http://127.0.0.1:3425/v1"})
    elif agent == "codex":
        neutral.write_codex_cfg(home)
        env["CODEX_HOME"] = os.path.join(home, ".codex")
    return env


def newest_dsh_session(before):
    after = set(glob.glob(os.path.join(os.path.expanduser("~/.dsh/sessions"),
                                       "**", "session-*"), recursive=True))
    new = [p for p in after - before if os.path.isdir(p)]
    if not new:
        return ""
    new.sort(key=os.path.getmtime)
    return os.path.basename(new[-1])


def sleep_running(marker):
    p = subprocess.run(["pgrep", "-f", marker], capture_output=True, text=True)
    return bool(p.stdout.strip())


def run_case(agent, binary, tmp):
    repo = os.path.join(tmp, "repo-" + agent)
    os.makedirs(repo)
    home = fresh_home(tmp, agent)
    env = env_for_agent(agent, home, binary)
    before = set(glob.glob(os.path.join(os.path.expanduser("~/.dsh/sessions"),
                                        "**", "session-*"), recursive=True))

    argv = agent_argv(agent, binary, PROMPT, False)
    if argv is None and agent == "dsh":
        argv = ["dsh", "--profile", "headless", "--session-id",
                "session-crash", PROMPT]
    p = subprocess.Popen(argv, cwd=repo, env=env, stdin=subprocess.DEVNULL,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                         text=True, start_new_session=True)
    killed = False
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline:
        if sleep_running(SLEEP_CMD):
            killed = True
            break
        if p.poll() is not None:
            break
        time.sleep(0.2)
    if not killed:
        try:
            p.kill()
        except OSError:
            pass
        p.wait(timeout=10)
        return False, "agent never ran `%s` (rc=%s)" % (SLEEP_CMD, p.returncode)
    # 让产品把“工具调用已发出”落盘：否则 kill 掉的是整个 turn 的未持久化
    # 状态，不是“工具结果缺失”的中断。sleep 还有 35s，2s 延迟不改变任务。
    time.sleep(2.0)
    try:
        os.killpg(os.getpgid(p.pid), signal.SIGKILL)
    except OSError:
        p.kill()
    p.wait(timeout=15)
    time.sleep(1.0)

    if agent == "dsh":
        argv2 = ["dsh", "--profile", "headless", "--session-id",
                 "session-crash", RESUME]
    else:
        argv2 = agent_argv(agent, binary, RESUME, True)
    try:
        r = subprocess.run(argv2, cwd=repo, env=env, stdin=subprocess.DEVNULL,
                           capture_output=True, text=True, timeout=240)
    except subprocess.TimeoutExpired:
        return False, "resume timed out (hanging tool pair?)"
    out = (r.stdout or "") + (r.stderr or "")
    done = os.path.join(repo, "done.txt")
    content = ""
    if os.path.exists(done):
        content = open(done, errors="replace").read().strip()
    ok = r.returncode == 0 and content == "CRASH-OK"
    return ok, "resume rc=%d done=%r %s" % (
        r.returncode, content, (out.strip().splitlines() or [""])[-1][:90])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    ap.add_argument("--agents", default="", help="comma-separated agent names")
    ap.add_argument("--keep", action="store_true", help="keep temp dir for debug")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: crash-resume binary not found: " + binary)
        return 2
    picked = {x.strip() for x in args.agents.split(",") if x.strip()}
    agents = [a for a in ("code888", "opencode", "codex", "grok", "dsh")
              if not picked or a in picked]
    tmp = tempfile.mkdtemp(prefix="c888-crash-")
    try:
        print("task: kill mid-tool, resume same session, finish (CRASH-OK)")
        score = {}
        for a in agents:
            ok, detail = run_case(a, binary, tmp)
            score[a] = ok
            print("  %-4s %-9s %s" % ("PASS" if ok else "FAIL", a, detail))
        rivals = [v for k, v in score.items() if k != "code888"]
        best = max(rivals) if rivals else 0
        c8 = score.get("code888", False)
        win = c8 and not best
        print("  => code888=%d best_rival=%d %s" % (
            int(c8), int(best),
            "LEAD" if win else "PARITY" if c8 else "FAIL"))
        if args.do_assert and not c8:
            print("FAILED: crash-resume (code888 did not finish)")
            return 2
        if args.do_assert:
            print("PASS: crash-resume (code888 PASS; rivals=%d/4 PASS)"
                  % sum(1 for k, v in score.items() if k != "code888" and v))
        return 0
    finally:
        if args.keep:
            print("kept: " + tmp)
        else:
            shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
