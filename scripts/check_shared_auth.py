#!/usr/bin/env python3
"""共享本机已有登录身份门（R85）。

## 调研结论（见 findings R85）

四家里只有两家有外部可读的明文本地身份：
  codex   `$CODEX_HOME/auth.json` → `OPENAI_API_KEY`
  grok    `~/.grok/auth.json` → 条目内 `key`（grok 装配只认环境变量，
          本轮不支持，明确跳过而不是假装支持）
opencode 已迁进 SQLite（私有表结构，不做）；dsh 只有环境变量（无可共享）。

## 本门验什么

  ① 默认关闭：未设 `CODE888_SHARE_LOCAL_AUTH=1` 时，即使 codex 身份存在也**不读**
  ② 开启后可用：拿到 codex 的 key 并真的发请求（用本地 mock 做终点）
  ③ 必须说明来源：stderr 点名借的是谁的身份、以及怎么退出
  ④ 不落盘：跑完之后 code888 自己的凭据存储里**没有**新增条目
  ⑤ 只读：跑完之后 codex 的 auth.json **逐字节不变**
  ⑥ 文件缺失/坏 JSON 时静默回落，不报错

用法：python3 scripts/check_shared_auth.py <path-to-code888>
"""
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
STUB = os.path.join(ROOT, "e2e", "ollama_stub.py")
MOCK_PORT = 18080
PROMPT = "Reply with exactly: PONG"

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: shared-auth {label}")
    else:
        fail = 1
        print(f"FAIL: shared-auth {label}" + (f" — {detail}" if detail else ""))


def port_open(port):
    s = socket.socket()
    s.settimeout(0.3)
    try:
        return s.connect_ex(("127.0.0.1", port)) == 0
    finally:
        s.close()


def start_mock():
    p = subprocess.Popen([sys.executable, STUB, str(MOCK_PORT)],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(120):
        if port_open(MOCK_PORT):
            return p
        time.sleep(0.1)
    p.kill()
    return None


def stop(p):
    if p is None:
        return
    p.kill()
    try:
        p.wait(timeout=5)
    except Exception:
        pass


def fresh():
    h = tempfile.mkdtemp(prefix="sa-")
    w = tempfile.mkdtemp(prefix="saw-")
    os.makedirs(os.path.join(h, ".code888"), mode=0o700, exist_ok=True)
    os.makedirs(os.path.join(h, ".codex"), mode=0o700, exist_ok=True)
    return h, w


def write_codex_auth(home, key):
    p = os.path.join(home, ".codex", "auth.json")
    with open(p, "w", encoding="utf-8") as f:
        json.dump({"OPENAI_API_KEY": key}, f)
    os.chmod(p, 0o600)
    return p


def env_for(home, share):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({
        "HOME": home,
        "CODE888_HOME": os.path.join(home, ".code888"),
        "CODE888_SECRETS_BACKEND": "file",
        # 把请求导到一个本地 mock：本门测的是「凭据有没有被用上」，
        # 不是「能不能连 OpenAI」。
        "CODE888_OPENAI_BASE_URL": "http://127.0.0.1:%d/v1" % MOCK_PORT,
    })
    if share:
        env["CODE888_SHARE_LOCAL_AUTH"] = "1"
    return env


def run(home, work, share, timeout=90):
    return subprocess.run([BIN, "analyze", PROMPT], capture_output=True,
                          text=True, env=env_for(home, share), cwd=work,
                          timeout=timeout, stdin=subprocess.DEVNULL)


def stored_credentials(home):
    """code888 自己的凭据存储里有什么（文件后端）。"""
    d = os.path.join(home, ".code888", "secrets")
    if not os.path.isdir(d):
        return []
    return sorted(os.listdir(d))


def case_disabled_by_default(mock):
    """① 默认关闭。"""
    home, work = fresh()
    try:
        auth = write_codex_auth(home, "sk-codex-default-off")
        before = open(auth, "rb").read()
        r = run(home, work, share=False)
        out = r.stdout + r.stderr
        check("borrowing" not in r.stderr,
              "a foreign credential is NOT used unless opted in", r.stderr[:240])
        check("fake-reply" in out,
              "without opt-in it falls back to the smoke reply", r.stdout[:120])
        check(open(auth, "rb").read() == before,
              "the foreign auth file is untouched")
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def case_enabled_borrows(mock):
    """②③ 开启后能用上，并且说明来源。"""
    home, work = fresh()
    try:
        auth = write_codex_auth(home, "sk-codex-enabled")
        before = open(auth, "rb").read()
        r = run(home, work, share=True)
        out = r.stdout + r.stderr
        check("PONG" in r.stdout,
              "the borrowed credential actually drives a request", out[:240])
        check("borrowing" in r.stderr and "codex" in r.stderr,
              "it names whose credential was borrowed", r.stderr[:300])
        check("not copied" in r.stderr,
              "it says the credential is not copied into our storage",
              r.stderr[:300])
        check("opt out" in r.stderr,
              "it says how to opt out", r.stderr[:300])

        # ④ 不落盘
        check(stored_credentials(home) == [],
              "nothing was written to code888's own credential store",
              str(stored_credentials(home)))
        # ⑤ 只读
        check(open(auth, "rb").read() == before,
              "the source auth file is byte-for-byte unchanged")
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def case_missing_file(mock):
    """⑥ 文件缺失时静默回落。"""
    home, work = fresh()
    try:
        r = run(home, work, share=True)
        out = r.stdout + r.stderr
        check("fake-reply" in out,
              "with no foreign auth it falls back without error", r.stdout[:120])
        check("borrowing" not in r.stderr,
              "it does not claim to have borrowed anything", r.stderr[:240])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def case_broken_json(mock):
    """⑥ 坏 JSON 时静默回落，不崩。"""
    home, work = fresh()
    try:
        p = os.path.join(home, ".codex", "auth.json")
        with open(p, "w", encoding="utf-8") as f:
            f.write("{not json")
        r = run(home, work, share=True)
        out = r.stdout + r.stderr
        check("fake-reply" in out,
              "a corrupt foreign auth file falls back cleanly", r.stdout[:120])
        check("Traceback" not in out and "error:" not in out.lower(),
              "and does not surface as an error to the user", out[:240])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def case_empty_key(mock):
    """⑥ 空 key 不算有效凭据。"""
    home, work = fresh()
    try:
        write_codex_auth(home, "")
        r = run(home, work, share=True)
        check("borrowing" not in r.stderr,
              "an empty key is not treated as a usable credential",
              r.stderr[:240])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: shared-auth binary not executable: %s" % BIN)
        return 91
    if port_open(MOCK_PORT):
        print("FAIL: shared-auth port %d already in use" % MOCK_PORT)
        return 92
    mock = start_mock()
    if mock is None:
        print("FAIL: shared-auth could not start the local mock")
        return 92
    try:
        case_disabled_by_default(mock)
        case_enabled_borrows(mock)
        case_missing_file(mock)
        case_broken_json(mock)
        case_empty_key(mock)
    finally:
        stop(mock)
    if fail:
        print("FAILED: check-shared-auth")
        return 1
    print("PASS: check-shared-auth (opt-in only, named source, never copied, "
          "read-only, silent fallback)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
