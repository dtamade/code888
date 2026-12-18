#!/usr/bin/env python3
"""零配置本地来源门（R90）：用户机器上**已有东西**时，首轮能不能用上。

## 这一档在测什么

R74–R89 的零配置档跑的是**完全空白**的 HOME——没有凭据、没有本机模型。
那里 code888 报 `blocked` 而 opencode（额度足时）报 `success`。这是真实差距：
他们有不花钱的内置档，我们不买。

但「完全空白」不是常见处境。**真实用户的机器上往往已经有东西**：一把
`CODE888_*_API_KEY`、一次 `code888 login` 留下的凭据、一个跑着的本地模型、
或者另一家工具已登录的身份。本门要回答的是：

    当机器上**已经有**可用来源时，首轮 analyze 会不会用上它？

## 逐来源断言（顺序即优先级）

  ① env 凭据        CODE888_*_API_KEY        → 首轮直达厂商
  ② 已存凭据        login 留下的 file/keyring → 首轮直达厂商
  ③ 本机模型        11434 在跑                → 首轮真出结果
  ④ 共享身份        opt-in + 他家 auth.json   → 首轮直达厂商
  ⑤ 空机器          真的什么都没有            → blocked（可操作）

①–④ 任一成立时**必须 success**；只有 ⑤ 允许 blocked。
这五条合起来才是「零配置档」的完整语义——此前基线只测了 ⑤。

用法：python3 scripts/check_local_sources.py <path-to-code888>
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
BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
STUB = os.path.join(ROOT, "e2e", "ollama_stub.py")
MOCK_PORT = 18081
OLLAMA_PORT = 11434
PROMPT = "Reply with exactly: PONG"

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: local-sources {label}")
    else:
        fail = 1
        print(f"FAIL: local-sources {label}" + (f" — {detail}" if detail else ""))


def port_open(port):
    s = socket.socket()
    s.settimeout(0.3)
    try:
        return s.connect_ex(("127.0.0.1", port)) == 0
    finally:
        s.close()


def fresh():
    h = tempfile.mkdtemp(prefix="ls-")
    w = tempfile.mkdtemp(prefix="lsw-")
    os.makedirs(os.path.join(h, ".code888"), mode=0o700, exist_ok=True)
    return h, w


def base_env(home, extra=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file"})
    if extra:
        env.update(extra)
    return env


def run(home, work, extra=None, timeout=90):
    return subprocess.run([BIN, "analyze", PROMPT], capture_output=True,
                          text=True, env=base_env(home, extra), cwd=work,
                          timeout=timeout, stdin=subprocess.DEVNULL)


def reached_vendor(text):
    return re.search(r"\b(401|403|unauthori[sz]ed|invalid[_ ]api[_ ]key|"
                     r"authenticat)", text or "", re.I) is not None


def case_env_credential():
    """① 环境变量凭据。"""
    home, work = fresh()
    try:
        # 用本地 mock 当厂商端点：本门测「首轮有没有用上凭据」，
        # 不是「能不能连真 OpenAI」。假 key 打到 mock 会 4xx，但请求已发出。
        r = run(home, work, {
            "CODE888_OPENAI_API_KEY": "sk-local-sources",
            "CODE888_OPENAI_BASE_URL": "http://127.0.0.1:%d/v1" % MOCK_PORT})
        out = (r.stdout or "") + (r.stderr or "")
        check("PONG" in r.stdout,
              "an env credential is used on the very first turn", out[:240])
        check("no model is configured" not in out,
              "and the empty-machine guide is not shown", out[:240])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def case_stored_credential():
    """② `login` 存下的凭据。"""
    home, work = fresh()
    try:
        env = base_env(home)
        p = subprocess.run([BIN, "login", "anthropic", "--api-key-stdin"],
                           capture_output=True, text=True, env=env,
                           input="sk-ant-e2e-invalid\n", timeout=60)
        check(p.returncode == 0, "login stored a credential",
              (p.stdout + p.stderr)[:200])
        r = run(home, work)
        out = (r.stdout or "") + (r.stderr or "")
        check(reached_vendor(out),
              "a stored credential is used on the very first turn after login",
              out[-300:])
        check("fake-reply" not in (r.stdout or ""),
              "and it does not fall back to the smoke reply", (r.stdout or "")[:160])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def case_local_model(stub):
    """③ 本机跑着的模型。"""
    home, work = fresh()
    try:
        r = run(home, work)
        check("PONG" in r.stdout,
              "a running local model is used on the very first turn",
              ((r.stdout or "") + (r.stderr or ""))[:240])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def case_shared_identity():
    """④ opt-in 共享身份。"""
    home, work = fresh()
    try:
        os.makedirs(os.path.join(home, ".codex"), mode=0o700, exist_ok=True)
        with open(os.path.join(home, ".codex", "auth.json"), "w",
                  encoding="utf-8") as f:
            json.dump({"OPENAI_API_KEY": "sk-borrowed"}, f)
        r = run(home, work, {
            "CODE888_SHARE_LOCAL_AUTH": "1",
            "CODE888_OPENAI_BASE_URL": "http://127.0.0.1:%d/v1" % MOCK_PORT})
        out = (r.stdout or "") + (r.stderr or "")
        check("PONG" in r.stdout,
              "an opted-in shared identity is used on the very first turn",
              out[:240])
        check("borrowing" in r.stderr,
              "and it names the source", r.stderr[:240])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def case_empty_machine():
    """⑤ 真的什么都没有：允许 blocked，但必须可操作。"""
    home, work = fresh()
    try:
        r = run(home, work)
        out = (r.stdout or "") + (r.stderr or "")
        check("fake-reply" in out,
              "an empty machine gives the smoke reply", (r.stdout or "")[:160])
        check("no model is configured" in r.stderr,
              "and says nothing is configured", r.stderr[:240])
        check("ollama" in r.stderr and "code888 login" in r.stderr,
              "and lists the ways forward", r.stderr[:400])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: local-sources binary not executable: %s" % BIN)
        return 91
    if port_open(MOCK_PORT):
        print("FAIL: local-sources port %d already in use" % MOCK_PORT)
        return 92
    mock = subprocess.Popen([sys.executable, STUB, str(MOCK_PORT)],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    stub = None
    try:
        for _ in range(120):
            if port_open(MOCK_PORT):
                break
            time.sleep(0.1)
        case_env_credential()
        case_stored_credential()
        case_shared_identity()
        # 本机模型：11434 必须由我们起，且测完清掉
        if port_open(OLLAMA_PORT):
            check(False, "port %d free before the local-model case" % OLLAMA_PORT,
                  "something else is listening")
        else:
            stub = subprocess.Popen([sys.executable, STUB, str(OLLAMA_PORT)],
                                    stdout=subprocess.DEVNULL,
                                    stderr=subprocess.DEVNULL)
            for _ in range(120):
                if port_open(OLLAMA_PORT):
                    break
                time.sleep(0.1)
            case_local_model(stub)
            # 「空机器」要求 11434 真的空着——不先停掉 stub，这一条测的
            # 仍是「有本机模型」。顺序错会让断言恒假（实测踩到）。
            stub.kill()
            try:
                stub.wait(timeout=5)
            except Exception:
                pass
            stub = None
            for _ in range(50):
                if not port_open(OLLAMA_PORT):
                    break
                time.sleep(0.1)
        case_empty_machine()
    finally:
        for p in (stub, mock):
            if p is not None:
                p.kill()
                try:
                    p.wait(timeout=5)
                except Exception:
                    pass
    if fail:
        print("FAILED: check-local-sources")
        return 1
    print("PASS: check-local-sources (env, stored, local model and shared "
          "identity all take effect on the first turn; an empty machine says so)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
