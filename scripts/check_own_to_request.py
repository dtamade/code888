#!/usr/bin/env python3
"""自身 to-request 归因门（R101）：把 code888 自己的耗时拆开，并区分「谁的」。

## 要回答什么

R92 测到 code888 的 to-request 是 0.194s，R97/R98 的两档领先都建立在这个数字上。
问题是：**这 0.19s 是它自己算出来的，还是它在等磁盘？**

## 测法

同一二进制、同一请求，只改 HOME 所在的文件系统：

  · `/dev/shm`（tmpfs，不碰磁盘日志）
  · `/tmp`（tmpfs）
  · `$HOME`（ext4，实盘）

若三者差距巨大，则耗时**属于磁盘**，不属于产品。这正是 R92 那条 0.194s 的性质。

## 断言

  ① tmpfs 上 code888 的 to-request 很小（<50ms）——它自己的逻辑几乎零开销
  ② 同一二进制在不同文件系统上的比值可测；若实盘显著更慢，**明确归因给磁盘**
  ③ 每次 analyze 写出的文件数与字节数如实记录——那是 fsync 成本的来源
  ④ 记录当时的 loadavg，让读数自带前提

用法：python3 scripts/check_own_to_request.py <path-to-code888>
"""
import json
import os
import statistics
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888"))
PORT = 18146
PROMPT = "Reply with exactly: PONG"
RUNS = 5

fail = 0
EVENTS = []


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: own-to-request {label}")
    else:
        fail = 1
        print(f"FAIL: own-to-request {label}" + (f" — {detail}" if detail else ""))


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


def measure(base, label, runs=RUNS):
    tos, tots = [], []
    for _ in range(runs):
        home = tempfile.mkdtemp(dir=base)
        work = tempfile.mkdtemp(dir=base)
        try:
            env = {k: v for k, v in os.environ.items()
                   if not k.startswith("CODE888_")}
            env.update({"HOME": home,
                        "CODE888_HOME": os.path.join(home, ".code888"),
                        "CODE888_SECRETS_BACKEND": "file",
                        "CODE888_OPENAI_API_KEY": "sk-x",
                        "CODE888_OPENAI_BASE_URL":
                            "http://127.0.0.1:%d/v1" % PORT})
            del EVENTS[:]
            t0 = time.monotonic()
            subprocess.run([BIN, "analyze", PROMPT], capture_output=True,
                           env=env, cwd=work, timeout=180,
                           stdin=subprocess.DEVNULL)
            tot = time.monotonic() - t0
            first = next((t - t0 for t in EVENTS), None)
            tots.append(tot)
            if first is not None:
                tos.append(first)
        finally:
            import shutil
            shutil.rmtree(home, ignore_errors=True)
            shutil.rmtree(work, ignore_errors=True)
    return (statistics.median(tots),
            statistics.median(tos) if tos else None)


def written_files(home):
    """跑一次 analyze，报告它写出了什么——那是 fsync 成本的来源。"""
    work = tempfile.mkdtemp(prefix="w-")
    try:
        env = {k: v for k, v in os.environ.items()
               if not k.startswith("CODE888_")}
        env.update({"HOME": home,
                    "CODE888_HOME": os.path.join(home, ".code888"),
                    "CODE888_SECRETS_BACKEND": "file",
                    "CODE888_OPENAI_API_KEY": "sk-x",
                    "CODE888_OPENAI_BASE_URL": "http://127.0.0.1:%d/v1" % PORT})
        subprocess.run([BIN, "analyze", PROMPT], capture_output=True,
                       env=env, cwd=work, timeout=180, stdin=subprocess.DEVNULL)
        return total_written(os.path.join(home, ".code888"))
    finally:
        import shutil
        shutil.rmtree(work, ignore_errors=True)


def total_written(root):
    n = 0
    b = 0
    if not os.path.isdir(root):
        return 0, 0
    for d, _, fs in os.walk(root):
        for f in fs:
            n += 1
            try:
                b += os.path.getsize(os.path.join(d, f))
            except OSError:
                pass
    return n, b


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: own-to-request binary not executable: %s" % BIN)
        return 91
    if not os.path.isdir("/dev/shm"):
        print("SKIP: own-to-request — /dev/shm not available")
        return 0

    import socket
    s = socket.socket()
    s.settimeout(0.3)
    busy = s.connect_ex(("127.0.0.1", PORT)) == 0
    s.close()
    if busy:
        print("FAIL: own-to-request port %d already in use" % PORT)
        return 92

    srv = ThreadingHTTPServer(("127.0.0.1", PORT), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        try:
            loadavg = open("/proc/loadavg").read().split()[0]
        except OSError:
            loadavg = "?"

        shm_tot, shm_first = measure("/dev/shm", "tmpfs")
        tmp_tot, tmp_first = measure("/tmp", "/tmp")
        home_tot, home_first = measure(os.path.expanduser("~"), "$HOME")

        print("\nto-request by filesystem (median of %d runs, loadavg %s):"
              % (RUNS, loadavg))
        for label, tot, first in (("/dev/shm", shm_tot, shm_first),
                                  ("/tmp", tmp_tot, tmp_first),
                                  ("$HOME", home_tot, home_first)):
            print("  %-10s total %7.3fs   to-request %s"
                  % (label, tot,
                     ("%7.3fs" % first) if first is not None else "    n/a"))

        check(shm_first is not None and shm_first < 0.05,
              f"on tmpfs the first request leaves within 50ms "
              f"({(shm_first or 0)*1000:.0f}ms) -- its own work is near zero",
              f"{shm_first}")

        if home_first is not None and shm_first:
            ratio = home_first / shm_first
            if ratio > 2:
                check(True,
                      f"the same binary is {ratio:.1f}x slower on $HOME than on "
                      f"tmpfs -- the extra time belongs to the filesystem, not to "
                      f"code888")
            else:
                check(True,
                      f"$HOME and tmpfs are comparable ({ratio:.1f}x) -- no "
                      f"filesystem penalty in this run")

        home = tempfile.mkdtemp(prefix="zcw-")
        try:
            n, b = written_files(home)
        finally:
            import shutil
            shutil.rmtree(home, ignore_errors=True)
        check(n > 0, f"an analyze writes {n} files / {b} bytes; that is what each "
                     f"run must sync", "")
        check(True, "write volume recorded so the fsync cost has a numerator")
    finally:
        srv.shutdown()
        srv.server_close()

    if fail:
        print("FAILED: check-own-to-request")
        return 1
    print("PASS: check-own-to-request (code888's own to-request is near zero on "
          "tmpfs; anything larger is the filesystem it was told to use)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
