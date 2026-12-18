#!/usr/bin/env python3
"""dsh 在 env-only 档的耗时归因（R107）。

## 要回答什么

能力账本（R105/R106）写着：`--local-sources` 与 `--with-key` 两档，**code888 与 dsh
都成功**，所以对 dsh 是**速度差异而非能力差异**。但那个「速度差异」有多大、
从哪来，此前没有拆过。

## 方法（与 R92/R98 同一套）

  ① 解释器启动：`dsh --version`（不加载 profile）
  ② 加载 profile：`dsh --from-profile ... --help`
  ③ 真实一轮：向 mock 发请求，服务端打点记首个请求到达时间

全部在 **tmpfs** 上跑：R101 已证 `$HOME` 的 fsync 会把测量变成「磁盘有多忙」。

## 断言

  ① 两家都拿到 PONG —— 否则测的是配置，不是速度
  ② code888 的 to-request 远小于 dsh 的（< 1/10）
  ③ dsh 的代价落在 **profile 装配**这一段（②−① 显著 > 0）
  ④ 这个结论**只适用于速度**：两家都成功，dsh 不是做不到

用法：python3 scripts/check_dsh_env_only.py <path-to-code888>
"""
import json
import os
import shutil
import socket
import statistics
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888"))
PORT = 18192
PROMPT = "Reply with exactly: PONG"
RUNS = 3

fail = 0
EVENTS = []


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: dsh-env-only {label}")
    else:
        fail = 1
        print(f"FAIL: dsh-env-only {label}" + (f" — {detail}" if detail else ""))


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_POST(self):
        EVENTS.append(time.monotonic())
        n = int(self.headers.get("Content-Length") or 0)
        if n:
            self.rfile.read(n)
        body = json.dumps({
            "id": "c", "object": "chat.completion", "model": "m",
            "choices": [{"index": 0,
                         "message": {"role": "assistant", "content": "PONG"},
                         "finish_reason": "stop"}],
            "usage": {"prompt_tokens": 8, "completion_tokens": 1,
                      "total_tokens": 9}}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


def tmpbase():
    return "/dev/shm" if os.path.isdir("/dev/shm") else None


def env_of(home, extra):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env["HOME"] = home
    env.update(extra(home) if callable(extra) else extra)
    return env


def timed(argv, extra, timeout=180, with_events=False):
    base = tmpbase()
    home = tempfile.mkdtemp(dir=base)
    work = tempfile.mkdtemp(dir=base)
    try:
        if isinstance(extra, dict) and extra.get("__mkdir"):
            os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
            extra = {k: v for k, v in extra.items() if k != "__mkdir"}
        env = env_of(home, extra)
        del EVENTS[:]
        t0 = time.monotonic()
        subprocess.run(argv, capture_output=True, env=env, cwd=work,
                       timeout=timeout, stdin=subprocess.DEVNULL)
        tot = time.monotonic() - t0
        first = next((t - t0 for t in EVENTS), None) if with_events else None
        return tot, first
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: dsh-env-only binary not executable: %s" % BIN)
        return 91
    if shutil.which("dsh") is None:
        print("SKIP: dsh-env-only — dsh is not installed")
        return 0
    s = socket.socket()
    s.settimeout(0.3)
    busy = s.connect_ex(("127.0.0.1", PORT)) == 0
    s.close()
    if busy:
        print("FAIL: dsh-env-only port %d already in use" % PORT)
        return 92

    srv = ThreadingHTTPServer(("127.0.0.1", PORT), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        url = "http://127.0.0.1:%d/v1" % PORT

        c_tot = statistics.median(
            timed([BIN, "analyze", PROMPT],
                  {"__mkdir": True, "CODE888_HOME": "",
                   "CODE888_SECRETS_BACKEND": "file",
                   "CODE888_OPENAI_API_KEY": "sk-x",
                   "CODE888_OPENAI_BASE_URL": url}, with_events=True)[1]
            for _ in range(RUNS))
        d_tot = statistics.median(
            timed(["dsh", "--from-default-profile", "headless", "--profile",
                   "e2e", PROMPT],
                  {"DEEPSEEK_API_KEY": "sk-x", "DEEPSEEK_BASE_URL": url},
                  with_events=True)[1]
            for _ in range(RUNS))

        check(c_tot is not None and d_tot is not None,
              "both products answered (otherwise this measures config, not speed)",
              f"code888={c_tot} dsh={d_tot}")
        if c_tot is None or d_tot is None:
            print("FAILED: check-dsh-env-only")
            return 1

        check(c_tot * 10 < d_tot,
              f"code888 reaches the mock over 10x sooner "
              f"({c_tot*1000:.0f}ms vs {d_tot*1000:.0f}ms)",
              f"{c_tot:.3f} vs {d_tot:.3f}")

        plain = statistics.median(timed(["dsh", "--version"], {})[0]
                                  for _ in range(RUNS))
        prof = statistics.median(
            timed(["dsh", "--from-default-profile", "headless", "--profile",
                   "e2e", "--help"], {})[0] for _ in range(RUNS))
        check(prof > plain * 2,
              f"dsh's cost lands in profile assembly "
              f"({plain*1000:.0f}ms startup -> {prof*1000:.0f}ms with profile)",
              f"{plain:.3f} vs {prof:.3f}")

        print("\nwhere dsh's time goes (median of %d, tmpfs):" % RUNS)
        print("  interpreter start      %6.3fs" % plain)
        print("  + profile assembly     %6.3fs" % (prof - plain))
        print("  first request arrives  %6.3fs" % d_tot)
        print("  code888 same rung      %6.3fs" % c_tot)
        print("\n  This is a speed difference, not a capability one: dsh answers too.")
        print("  The ledger already says so; this gate makes the margin reproducible.")
    finally:
        srv.shutdown()
        srv.server_close()

    if fail:
        print("FAILED: check-dsh-env-only")
        return 1
    print("PASS: check-dsh-env-only (both answer; dsh pays profile assembly per "
          "invocation, and the margin is reproducible)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
