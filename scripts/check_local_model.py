#!/usr/bin/env python3
"""本地模型自动发现门（R76）。

背景：四家里只有 opencode 零配置能真出结果（内置免费档）。那条路要付费，
本仓不做。但「零配置就看到真结果」还有一条不花钱的路：**用户本机可能已经
在跑模型服务**（Ollama / llama.cpp / LM Studio / vLLM）。本门证明 code888
能发现并使用它，同时证明它不会因此破坏既有语义。

四条腿：

  POS  起一个 Ollama 形状的本地服务（127.0.0.1:11434）→ 零配置 analyze
       → 必须真返回 PONG，且说明正在使用本机模型
  NEG1 不起服务 → 必须回落 fake（带说明），**不得**把「没有本地服务」
       当成错误
  NEG2 有真凭据 + 本地服务同时在跑 → 必须走凭据所指的厂商（鉴权失败），
       **不得**被本地服务劫持（凭据优先是既有契约）
  NEG3 端口探测必须只认本机回环：服务绑在 127.0.0.1 之外的地址时不得被
       当成「本地模型」（本门用「换端口」间接验证探测表是白名单而非扫描）

用法：python3 scripts/check_local_model.py <path-to-code888>
退出：0 全绿 / 非 0 失败。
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
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
STUB = os.path.join(ROOT, "e2e", "ollama_stub.py")
sys.path.insert(0, os.path.join(ROOT, "scripts"))
import ollama_provider  # noqa: E402

# R84：优先真 ollama，没有才用替身，并且**在输出里标注**。
PROV = ollama_provider.make_provider()
if PROV is None:
    print("FAIL: local-model CODE888_OLLAMA_REQUIRE_REAL=1 but no real ollama "
          "was found (set CODE888_OLLAMA_BIN or put ollama on PATH)")
    sys.exit(93)

OLLAMA_PORT = 11434
PROMPT = "Reply with exactly: PONG"

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: local-model {label}")
    else:
        fail = 1
        print(f"FAIL: local-model {label}" + (f" — {detail}" if detail else ""))


def port_in_use(port):
    s = socket.socket()
    s.settimeout(0.3)
    try:
        return s.connect_ex(("127.0.0.1", port)) == 0
    finally:
        s.close()


def start_stub(port=OLLAMA_PORT):
    """起一个本地模型服务：真模式起真 ollama，否则起替身。

    两者对 code888 的可见行为相同（都监听 11434 并说 OpenAI 兼容），
    区别只在「是不是真 ollama」——由 PROV.label() 在开头与结尾写明。
    """
    # 替身可以指定任意端口；真 ollama 只认自己的默认端口。NEG3 要测
    # 「非候选端口不被当成本地模型」，必须用一个能换端口的服务——
    # 那一段用替身是**正确的**，因为它测的是白名单逻辑，与 ollama 无关。
    if PROV.is_real and port == OLLAMA_PORT:
        argv = [PROV.path, "serve"]
    else:
        argv = [sys.executable, STUB, str(port)]
    env = dict(os.environ)
    env.setdefault("OLLAMA_MODELS",
                   os.environ.get("CODE888_OLLAMA_MODELS",
                                  os.path.expanduser("~/.ollama/models")))
    p = subprocess.Popen(argv, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, env=env)
    for _ in range(120):
        if port_in_use(port):
            return p
        time.sleep(0.1)
    p.kill()
    raise RuntimeError("stub did not start on port %d" % port)


def stop(p):
    if p is None:
        return
    p.kill()
    try:
        p.wait(timeout=5)
    except Exception:
        pass


def clean_env(home, extra=None):
    """零凭据环境：剥掉所有 CODE888_*，与基线口径一致。"""
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file",
                # 本机常驻 magpie:3425 时，旧门仍要能测“无本地服务”回退。
                "CODE888_LOCAL_EXCLUDE_PORTS": "3425"})
    if extra:
        env.update(extra)
    return env


def fresh_home():
    h = tempfile.mkdtemp(prefix="lm-")
    os.makedirs(os.path.join(h, ".code888"), mode=0o700, exist_ok=True)
    return h


def analyze(home, cwd, env_extra=None, timeout=90):
    env = clean_env(home, env_extra)
    return subprocess.run([BIN, "analyze", PROMPT], capture_output=True,
                          text=True, env=env, cwd=cwd, timeout=timeout,
                          stdin=subprocess.DEVNULL)


def case_local_found(work):
    """POS：本机有模型服务时，零配置必须真的用上它。"""
    stub = None
    try:
        if port_in_use(OLLAMA_PORT):
            check(False, "port %d is free before the positive case" % OLLAMA_PORT,
                  "something else is already listening")
            return
        stub = start_stub()
        home = fresh_home()
        try:
            r = analyze(home, work)
            out = r.stdout + r.stderr
            # 真 ollama 档不能要求精确 PONG：小模型不保证遵循指令，那测的是
            # 模型能力而非我们的链路。判据改为「非空且不是 fake-reply」。
            if PROV.is_real:
                got_real = bool(r.stdout.strip()) and "fake-reply" not in r.stdout
            else:
                got_real = "PONG" in r.stdout
            check(got_real,
                  "zero-config analyze returns a real reply from the local model",
                  out[:300])
            check("local model server" in r.stderr,
                  "it says it is using the local model", r.stderr[:300])
            check("Ollama" in r.stderr,
                  "it names which local server it found", r.stderr[:300])
            check("fake-reply" not in out,
                  "the local model replaces the fake fallback entirely", out[:200])
        finally:
            shutil.rmtree(home, ignore_errors=True)
    finally:
        stop(stub)


def case_no_local(work):
    """NEG1：没有本地服务时回落 fake，且不报错。"""
    if port_in_use(OLLAMA_PORT):
        check(False, "port %d is free before the negative case" % OLLAMA_PORT,
              "something else is already listening")
        return
    home = fresh_home()
    try:
        r = analyze(home, work)
        out = r.stdout + r.stderr
        check("fake-reply" in out,
              "without a local server it falls back to fake", out[:200])
        check("builtin" in r.stderr,
              "the fake fallback still explains itself", r.stderr[:240])
        check("local model server" not in r.stderr,
              "no local-model notice when there is none", r.stderr[:240])
    finally:
        shutil.rmtree(home, ignore_errors=True)


def case_credentials_win(work):
    """NEG2：有凭据时不得被本地服务劫持。"""
    stub = None
    try:
        if port_in_use(OLLAMA_PORT):
            check(False, "port %d is free before the credential case" % OLLAMA_PORT,
                  "something else is already listening")
            return
        stub = start_stub()
        home = fresh_home()
        try:
            r = analyze(home, work,
                        env_extra={"CODE888_CLAUDE_API_KEY": "sk-ant-e2e-invalid"})
            out = r.stdout + r.stderr
            reached = re.search(r"\b(401|403|unauthori[sz]ed|invalid[_ ]api[_ ]key|"
                                r"authenticat)", out, re.I)
            check(bool(reached),
                  "a real credential still reaches its vendor, not the local server",
                  out[-300:])
            check("local model server" not in r.stderr,
                  "the local server does not hijack a configured credential",
                  r.stderr[:240])
        finally:
            shutil.rmtree(home, ignore_errors=True)
    finally:
        stop(stub)


def case_probe_is_loopback_only(work):
    """NEG3：探测表是回环白名单，不是端口扫描。

    把服务起在**不在候选表**的端口上：既不能被发现，也不能因此报错。
    """
    alt = 11435
    if port_in_use(alt):
        check(False, "port %d is free for the whitelist case" % alt)
        return
    stub = start_stub(alt)
    home = fresh_home()
    try:
        r = analyze(home, work)
        out = r.stdout + r.stderr
        check("local model server" not in r.stderr,
              "a stray port outside the candidate table is not treated as local",
              r.stderr[:240])
        check("fake-reply" in out,
              "an unknown port leaves the normal fallback intact", out[:200])
    finally:
        shutil.rmtree(home, ignore_errors=True)
        stop(stub)


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: local-model binary not executable: %s" % BIN)
        return 91
    if not os.path.exists(STUB):
        print("FAIL: local-model stub missing: %s" % STUB)
        return 92
    print(PROV.banner())
    work = tempfile.mkdtemp(prefix="lm-work-")
    try:
        case_local_found(work)
        case_no_local(work)
        case_credentials_win(work)
        case_probe_is_loopback_only(work)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    PROV.cleanup()
    if fail:
        print("FAILED: check-local-model")
        return 1
    print("PASS: check-local-model (discovery, no-server fallback, "
          "credential precedence, loopback whitelist) using %s" % PROV.label())
    return 0


if __name__ == "__main__":
    sys.exit(main())
