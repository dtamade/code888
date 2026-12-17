#!/usr/bin/env python3
"""stdout 洁净门（R81）：CLI 的标准输出必须能被管道安全消费。

背景：core 的 TSecurityLog 默认 TConsoleLogger 把 `[INFO] [OpenSSL] SSL
Context created` 写到 **stdout**。TUI 早用 SetMinLevel(selWarning) 静音，
但那条注释写着「analyze/daemon 不受影响」——于是 CLI 一直漏着。实测
`code888 analyze ... 2>/dev/null` 的"回复"里混进一行日志，任何把它写进
文件、喂给 `jq`、或作为 shell 变量的脚本都会被污染。

本门只问一件事：**stdout 里除了它该给的东西，还有没有别的**。

  ① 错误路径（真 provider 无有效凭据）：stdout 必须为空，错误在 stderr
  ② 真实回复路径（本机模型）：stdout 必须**恰好**是回复本身
  ③ 冒烟路径（fake）：stdout 必须恰好是 fake-reply
  ④ 任何路径下都不许出现 `[INFO]` / `[OpenSSL]` 这类日志行

用法：python3 scripts/check_stdout_clean.py <path-to-code888>
"""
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
PORT = 11434
PROMPT = "Reply with exactly: PONG"

fail = 0
LOG_MARKERS = ("[INFO]", "[OpenSSL]", "[DEBUG]", "[TRACE]", "SSL Context created")


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: stdout-clean {label}")
    else:
        fail = 1
        print(f"FAIL: stdout-clean {label}" + (f" — {detail}" if detail else ""))


def port_open():
    s = socket.socket()
    s.settimeout(0.3)
    try:
        return s.connect_ex(("127.0.0.1", PORT)) == 0
    finally:
        s.close()


def clean_env(home, extra=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file"})
    if extra:
        env.update(extra)
    return env


def fresh():
    h = tempfile.mkdtemp(prefix="sc-")
    w = tempfile.mkdtemp(prefix="scw-")
    os.makedirs(os.path.join(h, ".code888"), mode=0o700, exist_ok=True)
    return h, w


def analyze(env, cwd, timeout=120):
    return subprocess.run([BIN, "analyze", PROMPT], capture_output=True,
                          text=True, env=env, cwd=cwd, timeout=timeout,
                          stdin=subprocess.DEVNULL)


def no_log_noise(text, label):
    hits = [m for m in LOG_MARKERS if m in text]
    check(not hits, f"{label}: no log lines on stdout", str(hits))


def case_error_path():
    """① 错误路径：stdout 必须为空。"""
    home, work = fresh()
    try:
        env = clean_env(home, {"CODE888_CLAUDE_API_KEY": "sk-ant-e2e-invalid"})
        r = analyze(env, work)
        check(r.stdout.strip() == "",
              "an error run leaves stdout empty", repr(r.stdout[:200]))
        check("error" in r.stderr.lower() or "403" in r.stderr,
              "the error is still reported on stderr", r.stderr[:200])
        no_log_noise(r.stdout, "error run")
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def case_smoke_path():
    """③ 冒烟路径：stdout 恰好是 fake-reply。"""
    home, work = fresh()
    try:
        r = analyze(clean_env(home), work)
        check(r.stdout.strip() == "fake-reply",
              "the smoke run puts exactly the reply on stdout",
              repr(r.stdout[:200]))
        check("builtin" in r.stderr,
              "the builtin explanation stays on stderr", r.stderr[:200])
        no_log_noise(r.stdout, "smoke run")
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def case_real_reply_path():
    """② 真实回复路径：stdout 恰好是 PONG。"""
    if port_open():
        check(False, "port %d free before the real-reply case" % PORT,
              "something is already listening")
        return
    stub = subprocess.Popen([sys.executable, STUB, str(PORT)],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(80):
            if port_open():
                break
            time.sleep(0.1)
        home, work = fresh()
        try:
            r = analyze(clean_env(home), work)
            check(r.stdout.strip() == "PONG",
                  "a real reply is exactly what stdout carries",
                  repr(r.stdout[:200]))
            check("local model server" in r.stderr,
                  "the local-model notice stays on stderr", r.stderr[:240])
            no_log_noise(r.stdout, "real reply run")
        finally:
            shutil.rmtree(home, ignore_errors=True)
            shutil.rmtree(work, ignore_errors=True)
    finally:
        stub.kill()
        try:
            stub.wait(timeout=5)
        except Exception:
            pass


def case_json_is_parseable():
    """json 格式下 stdout 必须能被直接解析——日志会破坏这一点。"""
    import json
    home, work = fresh()
    try:
        r = subprocess.run([BIN, "analyze", PROMPT, "--format", "json"],
                           capture_output=True, text=True,
                           env=clean_env(home), cwd=work, timeout=120,
                           stdin=subprocess.DEVNULL)
        ok = True
        try:
            json.loads(r.stdout)
        except Exception as ex:
            ok = False
            detail = str(ex)[:160]
        check(ok, "json output parses as-is (no log prefix)",
              locals().get("detail", r.stdout[:160]))
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: stdout-clean binary not executable: %s" % BIN)
        return 91
    case_error_path()
    case_smoke_path()
    case_real_reply_path()
    case_json_is_parseable()
    if fail:
        print("FAILED: check-stdout-clean")
        return 1
    print("PASS: check-stdout-clean (error/smoke/real-reply/json all keep "
          "stdout free of log noise)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
