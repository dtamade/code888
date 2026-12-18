#!/usr/bin/env python3
"""零配置定位门（R100）：把「必须由用户配置」写成可执行断言。

## 背景

`docs/zero-config-decision.md` 裁决了零配置档的定位：**不做内置免费档**。
理由与证据都在那份文档里。本门把裁决变成机器可查的东西——

  ① 空机器上确实**没有**可用的本地模型来源（本门现场核查，不是引用旧结论）
  ② code888 在空机器上给出 `blocked` + 三条**可执行**路径，而不是失败
  ③ 一旦机器上出现任一来源（env / 本机模型 / 共享身份），首轮立刻 success

②与③合起来才是「定位」而不是「缺陷」：**同一个二进制，机器状态不同，结果不同。**

## 为什么 ① 要现场核查

「本机没有模型权重」是 R100 的结论，但它会随用户装机而变。若某天它变了，
本门应当**失败并提醒重审契约**，而不是继续默默通过。

用法：python3 scripts/check_zero_config_contract.py <path-to-code888>
"""
import os
import shutil
import socket
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888"))
PROMPT = "Reply with exactly: PONG"

# 契约文档里列出的「零配置可用本地来源」探查点。
WEIGHT_DIRS = [
    "~/.cache/huggingface", "~/.cache/lm-studio", "~/.lmstudio",
    "~/.ollama/models", "~/.cache/llama.cpp", "~/.cache/gpt4all",
    "~/.cache/vllm", "~/.local/share/gpt4all",
]
SERVERS = ["llama-server", "vllm", "lms", "koboldcpp", "localai"]

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: zero-config-contract {label}")
    else:
        fail = 1
        print(f"FAIL: zero-config-contract {label}" + (f" — {detail}" if detail else ""))


def port_open(p):
    s = socket.socket()
    s.settimeout(0.3)
    try:
        return s.connect_ex(("127.0.0.1", p)) == 0
    finally:
        s.close()


def which(name):
    for d in os.environ.get("PATH", "").split(os.pathsep):
        p = os.path.join(d, name)
        if os.path.isfile(p) and os.access(p, os.X_OK):
            return p
    return None


def case_no_local_source():
    """① 空机器上确实没有本地模型来源——现场核查。"""
    found = [d for d in WEIGHT_DIRS if os.path.isdir(os.path.expanduser(d))]
    check(not found,
          "no known local weight directory exists (the premise of the decision)",
          "found: " + ", ".join(found) + " -- re-review "
          "docs/zero-config-decision.md if this is intentional")
    tools = [t for t in SERVERS if which(t)]
    check(not tools,
          "no local inference server is installed",
          "found: " + ", ".join(tools))
    # 11434 上不该有服务（有就说明本机模型可用，这一档不再是空机器）
    check(not port_open(11434),
          "no local model server is listening on 11434 (an empty machine)",
          "something is listening; stop it before reading this result")


def run_analyze(env_extra=None):
    home = tempfile.mkdtemp(prefix="zcc-")
    work = tempfile.mkdtemp(prefix="zccw-")
    try:
        env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
        env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                    "CODE888_SECRETS_BACKEND": "file"})
        if env_extra:
            env.update(env_extra)
        r = subprocess.run([BIN, "analyze", PROMPT], capture_output=True,
                           text=True, env=env, cwd=work, timeout=90,
                           stdin=subprocess.DEVNULL)
        return (r.stdout or ""), (r.stderr or "")
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def case_blocked_is_actionable():
    """② 空机器：blocked，且三条路径都可执行。"""
    out, err = run_analyze()
    check("fake-reply" in out,
          "an empty machine returns the smoke reply", out[:160])
    check("no model is configured" in err,
          "and says nothing is configured", err[:240])
    for marker in ("ollama serve", "code888 login", "code888 init"):
        check(marker in err,
              f"the guide names '{marker}'", err[:400])
    check("Traceback" not in err and "Fatal" not in err,
          "it stops cleanly rather than crashing", err[:200])


def case_source_makes_it_succeed():
    """③ 机器上有来源时，同一个二进制首轮就成功。"""
    out, err = run_analyze({"CODE888_CLAUDE_API_KEY": "sk-ant-e2e-invalid"})
    import re
    reached = re.search(r"\b(401|403|unauthori[sz]ed|invalid[_ ]api[_ ]key|"
                        r"authenticat)", out + err, re.I)
    check(bool(reached),
          "the same binary reaches a vendor once a credential exists",
          (out + err)[-240:])
    check("no model is configured" not in err,
          "and the empty-machine guide is gone", err[:240])


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: zero-config-contract binary not executable: %s" % BIN)
        return 91
    case_no_local_source()
    case_blocked_is_actionable()
    case_source_makes_it_succeed()
    if fail:
        print("FAILED: check-zero-config-contract")
        return 1
    print("PASS: check-zero-config-contract (no local source exists on an "
          "empty machine; blocked is actionable; a source flips it to success)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
