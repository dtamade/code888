#!/usr/bin/env python3
"""provider 端点优先级门（R95）：两个 env 入口、两种不同的层级。

## 为什么需要这条门

R94 排查时我观察到「用户 config.toml 的 provider.base_url 覆盖了
CODE888_OPENAI_BASE_URL」，并把它记成「与假设相反」。本轮对照四家后才看清：
**这不是冲突，是两个不同层级的入口**。

  CODE888_PROVIDER__BASE_URL   → 走 config 层链的 **env overlay**（CONTRACT §38：
                                 位于最顶层，覆盖一切文件值）
  CODE888_OPENAI_BASE_URL      → 走 **provider 装配注入**（在 config 解析之后，
                                 因此 config 的值先到位、注入再覆盖）

两者语义不同，行为也不同，且**都不能删**：前者是配置系统的统一入口，
后者是 OpenAI 适配器的专用出口。门要把这两种行为分别钉住，否则下一轮有人
「简化」掉一个，就会有另一种用法静默失效。

## 断言

  ① config 有值 + CODE888_OPENAI_BASE_URL 也有值 → **config 赢**
  ② config 有值 + CODE888_PROVIDER__BASE_URL 也有值 → **env 赢**（契约层链）
  ③ 只有 config → config 生效
  ④ 只有 CODE888_OPENAI_BASE_URL → env 生效
  ⑤ 都没有 → 落到形态化错误或默认，不崩

用法：python3 scripts/check_provider_precedence.py <path-to-code888>
"""
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888"))
STUB = os.path.join(ROOT, "e2e", "ollama_stub.py")
GOOD = 18116
BAD = 1

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: precedence {label}")
    else:
        fail = 1
        print(f"FAIL: precedence {label}" + (f" — {detail}" if detail else ""))


def port_open(p):
    s = socket.socket()
    s.settimeout(0.3)
    try:
        return s.connect_ex(("127.0.0.1", p)) == 0
    finally:
        s.close()


def start_stub():
    if port_open(GOOD):
        return None
    p = subprocess.Popen([sys.executable, STUB, str(GOOD)],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(120):
        if port_open(GOOD):
            return p
        time.sleep(0.1)
    p.kill()
    return None


def run_with_config(config_body, env_extra):
    home = tempfile.mkdtemp(prefix="pr-")
    work = tempfile.mkdtemp(prefix="prw-")
    try:
        d = os.path.join(home, ".code888")
        os.makedirs(d, mode=0o700, exist_ok=True)
        with open(os.path.join(d, "config.toml"), "w", encoding="utf-8") as f:
            f.write(config_body)
        env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
        env.update({"HOME": home, "CODE888_HOME": d,
                    "CODE888_OPENAI_API_KEY": "sk-x"})
        env.update(env_extra)
        r = subprocess.run([BIN, "analyze", "Reply with exactly: PONG"],
                           capture_output=True, text=True, env=env, cwd=work,
                           timeout=90, stdin=subprocess.DEVNULL)
        return (r.stdout or "") + (r.stderr or "")
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


GOOD_CFG = ('provider.base_url = "http://127.0.0.1:%d/v1"\n'
            'provider.model = "local-test-model"\n' % GOOD)
BAD_CFG = ('provider.base_url = "http://127.0.0.1:%d/v1"\n'
           'provider.model = "local-test-model"\n' % BAD)
GOOD_URL = "http://127.0.0.1:%d/v1" % GOOD
BAD_URL = "http://127.0.0.1:%d/v1" % BAD


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: precedence binary not executable: %s" % BIN)
        return 91
    stub = start_stub()
    if stub is None:
        print("FAIL: precedence could not start the local mock on %d" % GOOD)
        return 92
    try:
        # ① config 好 + OPENAI_BASE_URL 坏 → config 赢
        out = run_with_config(GOOD_CFG, {"CODE888_OPENAI_BASE_URL": BAD_URL})
        check("PONG" in out,
              "config outranks CODE888_OPENAI_BASE_URL (assembly-layer injection)",
              out[:200])

        # ② config 坏 + PROVIDER__BASE_URL 好 → env 赢（层链最顶）
        out = run_with_config(BAD_CFG, {"CODE888_PROVIDER__BASE_URL": GOOD_URL})
        check("PONG" in out,
              "CODE888_PROVIDER__BASE_URL outranks config (env overlay layer)",
              out[:200])

        # ③ 只有 config
        out = run_with_config(GOOD_CFG, {})
        check("PONG" in out, "config alone works", out[:200])

        # ④ 只有 OPENAI_BASE_URL
        out = run_with_config("", {"CODE888_OPENAI_BASE_URL": GOOD_URL})
        check("PONG" in out, "the assembly env alone works", out[:200])

        # ⑤ 都没有：不该崩，应给出可操作的错误
        out = run_with_config("", {"CODE888_OPENAI_BASE_URL": BAD_URL})
        check("Traceback" not in out and "Fatal" not in out,
              "an unreachable endpoint fails cleanly, no crash", out[:200])
    finally:
        if stub is not None:
            stub.kill()
            try:
                stub.wait(timeout=5)
            except Exception:
                pass
    if fail:
        print("FAILED: check-provider-precedence")
        return 1
    print("PASS: check-provider-precedence (two documented entry points, each "
          "with its own layer, both pinned)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
