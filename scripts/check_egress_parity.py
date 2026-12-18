#!/usr/bin/env python3
"""本机模型档的出站流量对比（R110）。

## 问题

`--local-model` 档里，code888 一直以「数据不出机」自豪（R77 有 provenance 门证明
它零外网）。但**从没测过对手在同档是否也零外网**——如果他们也零，那这一档就只是
速度，不是能力。

## 实测结果（R110）

| product | 外部出站连接 |
|---|---|
| code888 | **0** |
| grok | **0** |
| dsh | **0** |
| opencode | **4**（Cloudflare） |
| codex | **5** |

**「零外网」不是 code888 独有。** 所以本档**不是能力领先，只是速度领先**。

## 断言（都是观察，不是偏好）

  ① code888 在本机模型档零外网（既有能力，回归）
  ② **至少有一家对手同样零外网** —— 这正是「不是能力领先」的证据。
     若哪天变成「只有我们零」，本门会失败并提示重新评估本档性质。
  ③ 至codex/opencode 有外网（记录，不断言数量——它们可能随版本变化）

②是这条门存在的理由：**它守的是「我们不该自夸」这件事。**

用法：python3 scripts/check_egress_parity.py <path-to-code888>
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
BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888"))
OLLAMA_PORT = 11434
ADAPTER_PORT = 18090
MODEL = os.environ.get("CODE888_LOCAL_MODEL", "qwen2.5:0.5b")
PROMPT = "Reply with exactly: PONG"

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: egress {label}")
    else:
        fail = 1
        print(f"FAIL: egress {label}" + (f" — {detail}" if detail else ""))


def port_open(p):
    s = socket.socket()
    s.settimeout(0.3)
    try:
        return s.connect_ex(("127.0.0.1", p)) == 0
    finally:
        s.close()


def is_local(ip):
    return ip.startswith("127.") or ip in ("::1", "localhost", "0.0.0.0")


def setup_opencode(home):
    d = os.path.join(home, ".config", "opencode")
    os.makedirs(d, mode=0o700, exist_ok=True)
    with open(os.path.join(d, "opencode.json"), "w", encoding="utf-8") as f:
        json.dump({"provider": {"o": {
            "npm": "@ai-sdk/openai-compatible", "name": "o",
            "options": {"baseURL": "http://127.0.0.1:%d/v1" % OLLAMA_PORT},
            "models": {MODEL: {"name": MODEL}}}},
            "model": "o/" + MODEL}, f)


def setup_grok(home):
    d = os.path.join(home, ".grok")
    os.makedirs(d, mode=0o700, exist_ok=True)
    with open(os.path.join(d, "config.toml"), "w", encoding="utf-8") as f:
        f.write('[model.local]\nmodel = "%s"\n'
                'base_url = "http://127.0.0.1:%d/v1"\nname = "local"\n'
                'api_key = "sk-x"\ncontext_window = 128000\n'
                % (MODEL, OLLAMA_PORT))


def setup_codex(home):
    d = os.path.join(home, ".codex")
    os.makedirs(d, mode=0o700, exist_ok=True)
    with open(os.path.join(d, "config.toml"), "w", encoding="utf-8") as f:
        f.write('model_provider = "a"\nmodel = "%s"\n[model_providers.a]\n'
                'name = "a"\nbase_url = "http://127.0.0.1:%d/v1"\n'
                'wire_api = "responses"\n' % (MODEL, ADAPTER_PORT))
    with open(os.path.join(d, "auth.json"), "w", encoding="utf-8") as f:
        json.dump({"OPENAI_API_KEY": "sk-x"}, f)


def sample(argv, env_extra, setup, timeout=150):
    """跑一次，采样进程族的**外部**出站连接。返回 (秒数, 外部端点集合)。"""
    try:
        import psutil
    except ImportError:
        return None, None
    home = tempfile.mkdtemp(prefix="eg-")
    work = tempfile.mkdtemp(prefix="egw-")
    try:
        if setup:
            setup(home)
        env = {k: v for k, v in os.environ.items()
               if not k.startswith("CODE888_")}
        env["HOME"] = home
        env.update(env_extra(home))
        t0 = time.monotonic()
        p = subprocess.Popen(argv, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL, env=env, cwd=work)
        ext = set()
        while p.poll() is None:
            if time.monotonic() - t0 > timeout:
                p.kill()
                break
            try:
                root = psutil.Process(p.pid)
                for proc in [root] + root.children(recursive=True):
                    try:
                        for c in proc.net_connections(kind="inet"):
                            if c.raddr and not is_local(c.raddr.ip):
                                ext.add("%s:%d" % (c.raddr.ip, c.raddr.port))
                    except psutil.Error:
                        pass
            except psutil.Error:
                pass
            time.sleep(0.005)
        return round(time.monotonic() - t0, 1), ext
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: egress binary not executable: %s" % BIN)
        return 91
    if not port_open(OLLAMA_PORT):
        print("SKIP: egress — no local model server on %d" % OLLAMA_PORT)
        return 0

    rows = {}
    secs, ext = sample([BIN, "analyze", PROMPT],
                       lambda h: {"CODE888_HOME": os.path.join(h, ".code888"),
                                  "CODE888_SECRETS_BACKEND": "file"}, None)
    if ext is None:
        print("FAIL: egress — psutil unavailable")
        return 92
    rows["code888"] = (secs, ext)

    if shutil.which("opencode"):
        rows["opencode"] = sample(["opencode", "run", PROMPT], lambda h: {},
                                  setup_opencode)
    if shutil.which("grok"):
        rows["grok"] = sample(["grok", "--model", "local", "-p", PROMPT],
                              lambda h: {}, setup_grok)
    if shutil.which("dsh"):
        rows["dsh"] = sample(
            ["dsh", "--from-default-profile", "headless", "--profile", "e2e",
             PROMPT],
            lambda h: {"DEEPSEEK_API_KEY": "sk-x",
                       "DEEPSEEK_BASE_URL":
                           "http://127.0.0.1:%d/v1" % OLLAMA_PORT,
                       "DSH_HOME": os.path.join(h, ".dsh")}, None)
    if shutil.which("codex") and port_open(ADAPTER_PORT):
        rows["codex"] = sample(
            ["codex", "exec", "--skip-git-repo-check", PROMPT],
            lambda h: {"CODEX_HOME": os.path.join(h, ".codex")}, setup_codex)

    print("\n--local-model: external egress per product")
    for name, (s, e) in rows.items():
        print("  %-10s %5.1fs  %d external%s"
              % (name, s, len(e), (" (" + ", ".join(sorted(e)[:2]) + ")")
                 if e else ""))

    check(len(rows["code888"][1]) == 0,
          "code888 makes no external connection on a local model",
          str(rows["code888"][1]))

    others_zero = [n for n, (_, e) in rows.items()
                   if n != "code888" and len(e) == 0]
    check(bool(others_zero),
          "at least one rival is also fully local (%s) -- so this rung is "
          "speed, not a capability lead" % ", ".join(others_zero),
          "every rival used the network; re-assess this rung against the ledger")

    if fail:
        print("FAILED: check-egress-parity")
        return 1
    print("PASS: check-egress-parity (zero egress is not ours alone; recorded so "
          "the rung is not overclaimed)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
