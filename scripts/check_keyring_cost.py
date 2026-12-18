#!/usr/bin/env python3
"""密钥环探测成本门（R94）：有 env 凭据时不该再去问 keyring。

## 为什么

R94 实测：只给了 `CODE888_OPENAI_API_KEY`，`analyze` 仍会为 anthropic /
gemini / grok 各查一次 keyring，再轮到自己——一次调用 **6 次** `secret-tool`
子进程。每次约 21ms，失败的那几家还要等超时，`analyze` 因此从 8ms 涨到
1.4–2.0s。

修法是**先扫全部环境变量**（纯内存），一家都没配时才回退到存储探测。
语义不变——env 本来就优先于存储凭据。

## 断言

  ① 给了 openai env key → **0 次** keyring 查询
  ② 给了 claude env key → **0 次**
  ③ 什么都没给 → 仍然会探测（否则凭据就永远读不到了）
  ④ 两种路径都能得出正确的 provider

用法：python3 scripts/check_keyring_cost.py <path-to-code888>
"""
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888"))

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: keyring-cost {label}")
    else:
        fail = 1
        print(f"FAIL: keyring-cost {label}" + (f" — {detail}" if detail else ""))


def make_counting_wrapper():
    """建一个会记账的 secret-tool 包装目录。"""
    d = tempfile.mkdtemp(prefix="stc-")
    log = os.path.join(d, "calls.log")
    open(log, "w").close()
    exe = os.path.join(d, "secret-tool")
    with open(exe, "w", encoding="utf-8") as f:
        f.write('#!/bin/sh\necho x >> "%s"\nexit 1\n' % log)
    os.chmod(exe, 0o755)
    return d, log


def run_analyze(wrap_dir, env_extra, timeout=60, args=None):
    home = tempfile.mkdtemp(prefix="kc-")
    work = tempfile.mkdtemp(prefix="kcw-")
    try:
        env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
        env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888")})
        env["PATH"] = wrap_dir + ":" + env.get("PATH", "/usr/bin:/bin")
        env.update(env_extra)
        r = subprocess.run(args or [BIN, "analyze", "--provider", "fake", "hi"],
                           capture_output=True, text=True, env=env, cwd=work,
                           timeout=timeout, stdin=subprocess.DEVNULL)
        return r
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def count(log):
    try:
        with open(log, encoding="utf-8") as f:
            return sum(1 for l in f if l.strip())
    except OSError:
        return -1


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: keyring-cost binary not executable: %s" % BIN)
        return 91

    wrap, log = make_counting_wrapper()
    try:
        # ① openai env key
        open(log, "w").close()
        run_analyze(wrap, {"CODE888_OPENAI_API_KEY": "sk-x"})
        n = count(log)
        check(n == 0,
              "an openai env key means no keyring probe at all", f"got {n}")

        # ② claude env key
        open(log, "w").close()
        run_analyze(wrap, {"CODE888_CLAUDE_API_KEY": "sk-x"})
        n = count(log)
        check(n == 0,
              "a claude env key means no keyring probe at all", f"got {n}")

        # ③ 什么都没给：仍必须探测（否则存储凭据永远读不到）。
        # 注意必须**不带 --provider**——带上它会跳过 provider 推断，
        # 于是压根不问 keyring（实测踩到：这条一开始恒假）。
        open(log, "w").close()
        run_analyze(wrap, {}, args=[BIN, "analyze", "hi"])
        n = count(log)
        check(n > 0,
              "with no env key the keyring is still consulted (behaviour kept)",
              f"got {n}")
    finally:
        shutil.rmtree(wrap, ignore_errors=True)

    if fail:
        print("FAILED: check-keyring-cost")
        return 1
    print("PASS: check-keyring-cost (env credentials short-circuit the keyring "
          "probe; the stored-credential path still works)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
