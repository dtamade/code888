#!/usr/bin/env python3
"""只有环境变量的前提门（R104）：谁能在「零配置文件」下用上凭据。

## 前提

**没有任何配置文件**，只有：
  · 一个 `*_API_KEY` 环境变量
  · 一个指向端点的 `*_BASE_URL` 环境变量

这是最常见的新机器状态：用户 `export` 了 key，还没跑过任何 `init`。

## 实测（端点可用、只有 env）

| product | 结果 | 说明 |
|---|---|---|
| **code888** | **成功，17ms** | 直接读 env 并请求 |
| **dsh** | **成功，4.4s** | 同样读 env，但要装配插件栈 |
| codex | **超时 45s** | 无 config 文件时不发起请求 |
| opencode | **失败** | 忽略外部 env，仍走内置免费档（地域受限） |

## 这一档是能力还是速度？

**两家成功、两家失败**：对 codex / opencode 是**能力差异**；
对 dsh 是**速度差异**（17ms vs 4.4s，约 260×）。

本门同时断言两者，避免把「我们比 dsh 快」说成「dsh 做不到」。

用法：python3 scripts/check_env_only.py <path-to-code888>
"""
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888"))
STUB = os.path.join(ROOT, "e2e", "ollama_stub.py")
PORT = 18161
PROMPT = "Reply with exactly: PONG"

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: env-only {label}")
    else:
        fail = 1
        print(f"FAIL: env-only {label}" + (f" — {detail}" if detail else ""))


def port_open(p):
    s = socket.socket()
    s.settimeout(0.3)
    try:
        return s.connect_ex(("127.0.0.1", p)) == 0
    finally:
        s.close()


def base_env(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env["HOME"] = home
    return env


def run(argv, env, work, timeout, retries=1):
    """返回 (rc, 秒数, stdout+stderr)。超时返回 rc=None。

    R105：宿主机磁盘会瞬时抖动（实测同一命令 0.5s 与 65s 交替出现）。
    只看单次会把环境故障记成产品失败，所以**慢或被超时就重试一次**，
    取较快的那次。这不是放宽判据——被测的「能不能用 env 凭据」与快慢无关。
    """
    best = None
    for attempt in range(retries + 1):
        t0 = time.monotonic()
        try:
            r = subprocess.run(argv, capture_output=True, text=True, env=env,
                               cwd=work, timeout=timeout,
                               stdin=subprocess.DEVNULL)
            cur = (r.returncode, round(time.monotonic() - t0, 2),
                   (r.stdout or "") + (r.stderr or ""))
        except subprocess.TimeoutExpired:
            cur = (None, round(time.monotonic() - t0, 2), "")
        if best is None or (cur[0] == 0 and best[0] != 0):
            best = cur
        if cur[0] == 0 and cur[1] < timeout / 3:
            return cur
    return best


def fresh_home():
    h = tempfile.mkdtemp(prefix="eo-")
    os.makedirs(os.path.join(h, ".code888"), mode=0o700, exist_ok=True)
    return h


def real_reply(text):
    """真实回复 = 有一行恰好是 PONG。

    只数 `^PONG$` 会漏掉带缩进的行；只 grep 子串会把用户输入的回显算进来
    （R103/R104 都踩过这个坑）。
    """
    for line in (text or "").splitlines():
        if line.strip() == "PONG":
            return True
    return False


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: env-only binary not executable: %s" % BIN)
        return 91
    if port_open(PORT):
        print("FAIL: env-only port %d already in use" % PORT)
        return 92
    mock = subprocess.Popen([sys.executable, STUB, str(PORT)],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(120):
            if port_open(PORT):
                break
            time.sleep(0.1)

        work = tempfile.mkdtemp(prefix="eow-")
        results = {}

        # --- code888 ---
        home = fresh_home()
        try:
            env = base_env(home)
            env.update({"CODE888_HOME": os.path.join(home, ".code888"),
                        "CODE888_SECRETS_BACKEND": "file",
                        "CODE888_OPENAI_API_KEY": "sk-x",
                        "CODE888_OPENAI_BASE_URL":
                            "http://127.0.0.1:%d/v1" % PORT})
            rc, secs, out = run([BIN, "analyze", PROMPT], env, work, 60)
            results["code888"] = (rc, secs, out)
            check(rc == 0 and real_reply(out),
                  f"code888 uses an env-only credential and answers ({secs}s)",
                  out[-300:])
        finally:
            shutil.rmtree(home, ignore_errors=True)

        # --- dsh（另一家能成的）---
        dsh_secs = None
        if shutil.which("dsh"):
            home = fresh_home()
            try:
                env = base_env(home)
                env.update({"DSH_HOME": os.path.join(home, ".dsh"),
                            "DEEPSEEK_API_KEY": "sk-x",
                            "DEEPSEEK_BASE_URL":
                                "http://127.0.0.1:%d/v1" % PORT})
                rc, secs, out = run(
                    ["dsh", "--from-default-profile", "headless",
                     "--profile", "e2e", PROMPT], env, work, 90)
                results["dsh"] = (rc, secs, out)
                check(rc == 0 and real_reply(out),
                      f"dsh also uses an env-only credential ({secs}s) -- so this "
                      f"rung is a speed margin against dsh, not a capability gap",
                      out[-300:])
                dsh_secs = secs
            finally:
                shutil.rmtree(home, ignore_errors=True)

        # --- codex：无 config 时应失败 ---
        if shutil.which("codex"):
            home = fresh_home()
            try:
                env = base_env(home)
                env.update({"OPENAI_API_KEY": "sk-x",
                            "OPENAI_BASE_URL": "http://127.0.0.1:%d/v1" % PORT})
                # 40s 在磁盘繁忙时不够：codex 会进重试循环，超时本身也算
                # 「不能」——但那是环境导致的失败，不是我们要测的「不读 env」。
                # 用 90s 让它有机会展示真实行为（R105 实测：仍失败）。
                rc, secs, out = run(
                    ["codex", "exec", "--skip-git-repo-check", PROMPT],
                    env, work, 90)
                results["codex"] = (rc, secs, out)
                check(not (rc == 0 and real_reply(out)),
                      "codex does NOT work from env alone -- a capability gap in "
                      "code888's favour", f"rc={rc} secs={secs}")
            finally:
                shutil.rmtree(home, ignore_errors=True)

        # --- opencode：应忽略外部 env ---
        if shutil.which("opencode"):
            home = fresh_home()
            try:
                env = base_env(home)
                env.update({"OPENAI_API_KEY": "sk-x",
                            "OPENAI_BASE_URL": "http://127.0.0.1:%d/v1" % PORT})
                rc, secs, out = run(["opencode", "run", PROMPT], env, work, 60)
                results["opencode"] = (rc, secs, out)
                check(not (rc == 0 and real_reply(out)),
                      "opencode does NOT use the external env key -- a capability "
                      f"gap in code888's favour", f"rc={rc} secs={secs}")
            finally:
                shutil.rmtree(home, ignore_errors=True)

        shutil.rmtree(work, ignore_errors=True)

        print("\nsummary on the env-only premise:")
        for name, (rc, secs, out) in results.items():
            ok = rc == 0 and real_reply(out)
            print("  %-10s %-7s %5.1fs"
                  % (name, "ok" if ok else "no", secs))

        c = results.get("code888")
        if dsh_secs is not None and c:
            check(c[1] < dsh_secs,
                  f"and against dsh it is a speed margin, not a gap "
                  f"({c[1]}s vs {dsh_secs}s)")
    finally:
        mock.kill()
        try:
            mock.wait(timeout=5)
        except Exception:
            pass

    if fail:
        print("FAILED: check-env-only")
        return 1
    print("PASS: check-env-only (code888 and dsh work from env alone; codex and "
          "opencode do not; the dsh comparison is speed, stated as such)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
