#!/usr/bin/env python3
"""同输入对比门（R87）：把能配的对手真的配到本地 mock，测能力而非配置状态。

## 为什么

R86 的对比如实记录了对手的失败原因，但其中三家是 `config-missing` /
`not-signed-in`——那测的是「谁没被配置」，不是能力。把「对手没准备好」算成
「我们更强」是错误；反过来，**从不给对手机会**也同样不是对比。

本门做一件事：把能配的对手配置到同一个本地 mock 端点，跑同一条命令，
问同一个问题——**谁能拿到结果**。

## 覆盖范围（诚实说明）

  能进入同输入：code888、codex
    codex 用 `model_providers` + `wire_api="responses"`（它唯一支持的形状），
    且需要 SSE 事件流，mock 提供了完整 Responses 事件序列。

  不能进入同输入：opencode、dsh、grok
    它们的「指向本地 OpenAI 兼容端点」配置法本轮**没有验证过**。
    不猜——猜出来的配置会让对比看起来成立而实际不是同一输入。

## 本门断言

  ① code888 在同输入下必须 success（否则是产品回归，不是对比问题）
  ② codex 在同输入下必须 success——证明我们的对比管道对对手是公平的
  ③ 两家的请求都真的到达同一个 mock（服务端计数，非客户端推断）
  ④ code888 的耗时明显低于 codex（同样出结果，看代价）

用法：python3 scripts/check_same_input.py <path-to-code888>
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
MOCK_PORT = 18080
PROMPT = "Reply with exactly: PONG"

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: same-input {label}")
    else:
        fail = 1
        print(f"FAIL: same-input {label}" + (f" — {detail}" if detail else ""))


def port_open(port):
    s = socket.socket()
    s.settimeout(0.3)
    try:
        return s.connect_ex(("127.0.0.1", port)) == 0
    finally:
        s.close()


def start_mock(log_path):
    p = subprocess.Popen([sys.executable, STUB, str(MOCK_PORT), log_path],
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
    h = tempfile.mkdtemp(prefix="si-")
    w = tempfile.mkdtemp(prefix="siw-")
    os.makedirs(os.path.join(h, ".code888"), mode=0o700, exist_ok=True)
    os.makedirs(os.path.join(h, ".codex"), mode=0o700, exist_ok=True)
    return h, w


def base_env(home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file"})
    return env


def write_codex_config(home):
    with open(os.path.join(home, ".codex", "config.toml"), "w",
              encoding="utf-8") as f:
        f.write('model_provider = "mock"\n'
                'model = "local-test-model"\n\n'
                '[model_providers.mock]\n'
                'name = "mock"\n'
                'base_url = "http://127.0.0.1:%d/v1"\n'
                'wire_api = "responses"\n' % MOCK_PORT)
    with open(os.path.join(home, ".codex", "auth.json"), "w",
              encoding="utf-8") as f:
        json.dump({"OPENAI_API_KEY": "sk-mock-injected"}, f)


def run_code888(home, work, timeout=90):
    env = base_env(home)
    env["CODE888_OPENAI_API_KEY"] = "sk-mock-injected"
    env["CODE888_OPENAI_BASE_URL"] = "http://127.0.0.1:%d/v1" % MOCK_PORT
    t0 = time.time()
    r = subprocess.run([BIN, "analyze", PROMPT], capture_output=True,
                       text=True, env=env, cwd=work, timeout=timeout,
                       stdin=subprocess.DEVNULL)
    return r, round(time.time() - t0, 2)


def write_opencode_config(home):
    d = os.path.join(home, ".config", "opencode")
    os.makedirs(d, mode=0o700, exist_ok=True)
    cfg = {
        "$schema": "https://opencode.ai/config.json",
        "provider": {
            "mock": {
                "npm": "@ai-sdk/openai-compatible",
                "name": "mock",
                "options": {"baseURL": "http://127.0.0.1:%d/v1" % MOCK_PORT},
                "models": {"local-test-model": {"name": "local-test-model"}},
            }
        },
        "model": "mock/local-test-model",
    }
    with open(os.path.join(d, "opencode.json"), "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=2)


def run_opencode(home, work, timeout=180):
    t0 = time.time()
    r = subprocess.run(["opencode", "run", PROMPT], capture_output=True,
                       text=True, env=base_env(home), cwd=work,
                       timeout=timeout, stdin=subprocess.DEVNULL)
    return r, round(time.time() - t0, 2)


def write_dsh_config(home):
    # dsh 的端点走 DEEPSEEK_BASE_URL（env），没有配置文件可写；
    # 这里保留一个显式函数，让「dsh 需要什么」在代码里可见。
    os.makedirs(os.path.join(home, ".dsh"), mode=0o700, exist_ok=True)


def run_dsh(home, work, timeout=180):
    env = base_env(home)
    env["DEEPSEEK_API_KEY"] = "sk-mock-injected"
    env["DEEPSEEK_BASE_URL"] = "http://127.0.0.1:%d/v1" % MOCK_PORT
    env["DSH_HOME"] = os.path.join(home, ".dsh")
    t0 = time.time()
    r = subprocess.run(["dsh", "--from-default-profile", "headless",
                        "--profile", "e2e", PROMPT],
                       capture_output=True, text=True, env=env, cwd=work,
                       timeout=timeout, stdin=subprocess.DEVNULL)
    return r, round(time.time() - t0, 2)


def write_grok_config(home):
    """R96：grok 的无浏览器路径——`[model.<name>] api_key` 优先级最高。"""
    d = os.path.join(home, ".grok")
    os.makedirs(d, mode=0o700, exist_ok=True)
    with open(os.path.join(d, "config.toml"), "w", encoding="utf-8") as f:
        f.write('[model.mock]\n'
                'model = "local-test-model"\n'
                'base_url = "http://127.0.0.1:%d/v1"\n'
                'name = "mock"\n'
                'api_key = "sk-mock-injected"\n'
                'context_window = 128000\n' % MOCK_PORT)


def run_grok(home, work, timeout=180):
    t0 = time.time()
    r = subprocess.run(["grok", "--model", "mock", "-p", PROMPT],
                       capture_output=True, text=True, env=base_env(home),
                       cwd=work, timeout=timeout, stdin=subprocess.DEVNULL)
    return r, round(time.time() - t0, 2)


def run_codex(home, work, timeout=180):
    env = base_env(home)
    env["CODEX_HOME"] = os.path.join(home, ".codex")
    t0 = time.time()
    r = subprocess.run(["codex", "exec", "--skip-git-repo-check", PROMPT],
                       capture_output=True, text=True, env=env, cwd=work,
                       timeout=timeout, stdin=subprocess.DEVNULL)
    return r, round(time.time() - t0, 2)


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: same-input binary not executable: %s" % BIN)
        return 91
    if port_open(MOCK_PORT):
        print("FAIL: same-input port %d already in use" % MOCK_PORT)
        return 92
    rivals = [r for r in ("codex", "opencode", "dsh", "grok") if shutil.which(r)]
    if not rivals:
        print("SKIP: same-input — neither codex nor opencode is installed, so "
              "there is no rival to put on the same footing")
        return 0

    log = os.path.join(tempfile.mkdtemp(prefix="si-log-"), "requests.log")
    open(log, "w").close()
    mock = start_mock(log)
    if mock is None:
        print("FAIL: same-input could not start the local mock")
        return 92
    try:
        # --- code888 ---
        home, work = fresh()
        try:
            r, secs = run_code888(home, work)
            check("PONG" in r.stdout,
                  "code888 succeeds against the same mock", (r.stdout or "")[:160])
            c888_secs = secs
        finally:
            shutil.rmtree(home, ignore_errors=True)
            shutil.rmtree(work, ignore_errors=True)

        # --- codex ---
        home, work = fresh()
        try:
            write_codex_config(home)
            r, secs = run_codex(home, work)
            out = (r.stdout or "") + (r.stderr or "")
            check("PONG" in out,
                  "codex succeeds against the same mock "
                  "(the harness is fair to rivals)", out[-300:])
            codex_secs = secs
        finally:
            shutil.rmtree(home, ignore_errors=True)
            shutil.rmtree(work, ignore_errors=True)

        # --- opencode（R88 加入）---
        oc_secs = None
        if "opencode" in rivals:
            home, work = fresh()
            try:
                write_opencode_config(home)
                r, secs = run_opencode(home, work)
                out = (r.stdout or "") + (r.stderr or "")
                check("PONG" in out,
                      "opencode succeeds against the same mock", out[-300:])
                oc_secs = secs
            finally:
                shutil.rmtree(home, ignore_errors=True)
                shutil.rmtree(work, ignore_errors=True)

        # --- dsh（R89 加入）---
        dsh_secs = None
        if "dsh" in rivals:
            home, work = fresh()
            try:
                write_dsh_config(home)
                r, secs = run_dsh(home, work)
                out = (r.stdout or "") + (r.stderr or "")
                check("PONG" in out,
                      "dsh succeeds against the same mock", out[-300:])
                dsh_secs = secs
            finally:
                shutil.rmtree(home, ignore_errors=True)
                shutil.rmtree(work, ignore_errors=True)

        # --- grok（R96 加入）---
        gk_secs = None
        if "grok" in rivals:
            home, work = fresh()
            try:
                write_grok_config(home)
                r, secs = run_grok(home, work)
                out = (r.stdout or "") + (r.stderr or "")
                check("PONG" in out,
                      "grok succeeds against the same mock "
                      "(browser-free path via [model.*] api_key)", out[-300:])
                gk_secs = secs
            finally:
                shutil.rmtree(home, ignore_errors=True)
                shutil.rmtree(work, ignore_errors=True)

        # --- 请求真的到了同一个 mock ---
        reqs = [l.split() for l in open(log, encoding="utf-8").read().splitlines()
                if l.strip()]
        paths = [p[1] for p in reqs if len(p) >= 2 and p[0] != "RESP"]
        check(any("chat/completions" in p for p in paths),
              "code888 called the mock's completions endpoint", str(paths)[:240])
        if "dsh" in rivals:
            check(any("/v1/messages" in p for p in paths),
                  "dsh called the mock's messages endpoint", str(paths)[:240])
        if "codex" in rivals:
            check(any("/responses" in p for p in paths),
                  "codex called the mock's responses endpoint", str(paths)[:240])

        # --- 同样出结果，比代价 ---
        check(c888_secs < codex_secs,
              "both succeed; code888 does it faster than codex (%.1fs vs %.1fs)"
              % (c888_secs, codex_secs),
              "" if c888_secs < codex_secs else
              "code888 %.2fs >= codex %.2fs" % (c888_secs, codex_secs))
        if oc_secs is not None:
            check(c888_secs < oc_secs,
                  "and faster than opencode too (%.1fs vs %.1fs)"
                  % (c888_secs, oc_secs),
                  "" if c888_secs < oc_secs else
                  "code888 %.2fs >= opencode %.2fs" % (c888_secs, oc_secs))
        if dsh_secs is not None:
            check(c888_secs < dsh_secs,
                  "and faster than dsh too (%.1fs vs %.1fs)"
                  % (c888_secs, dsh_secs),
                  "" if c888_secs < dsh_secs else
                  "code888 %.2fs >= dsh %.2fs" % (c888_secs, dsh_secs))
        if gk_secs is not None:
            check(c888_secs < gk_secs,
                  "and faster than grok too (%.1fs vs %.1fs)"
                  % (c888_secs, gk_secs),
                  "" if c888_secs < gk_secs else
                  "code888 %.2fs >= grok %.2fs" % (c888_secs, gk_secs))
    finally:
        stop(mock)
    if fail:
        print("FAILED: check-same-input")
        return 1
    print("PASS: check-same-input (code888 and each configured rival all reach "
          "the same mock; the comparison measures capability, not configuration)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
