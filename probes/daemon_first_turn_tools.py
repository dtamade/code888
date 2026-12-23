#!/usr/bin/env python3
"""R219 回归门：新会话的**首轮** analyze 必须在 daemon 上带工具执行。

根因：`analyze -s <new>` 首轮 RPC unknown → 回退本地；本地无 `--tools`，
模型只输出 `<run_shell>` 文本。修复：UdsAnalyzeTurn 在同一连接上
state/get → session/create(root=cwd) → state/get → turn/run。

本门用本地 stub 记录请求体：daemon **不带 `--provider`**（按 config/env
自动解析），新 session 的第一个请求必须自带 `tools`（含 Exec），并真正
执行 Exec 工具调用。

负向：`--bin /bin/true` → daemon 起不来 → rc=2。

用法：
  python3 probes/daemon_first_turn_tools.py [--bin PATH] [--assert]
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")


class Stub:
    def __init__(self):
        self.requests = []
        self.httpd = None
        self.thread = None

    def start(self):
        outer = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def do_POST(self):
                n = int(self.headers.get("Content-Length", "0"))
                body = json.loads(self.rfile.read(n) or b"{}")
                msgs = body.get("messages", [])
                outer.requests.append({
                    "tools": bool(body.get("tools")),
                    "names": [t.get("function", {}).get("name")
                              for t in body.get("tools", [])],
                })
                if any(m.get("role") == "tool" for m in msgs):
                    out = {"id": "stub", "object": "chat.completion",
                           "created": 0, "model": body.get("model", "stub"),
                           "choices": [{"index": 0, "message": {
                               "role": "assistant", "content": "TOOL_DONE"},
                               "finish_reason": "stop"}],
                           "usage": {"prompt_tokens": 1, "completion_tokens": 1,
                                     "total_tokens": 2}}
                else:
                    out = {"id": "stub", "object": "chat.completion",
                           "created": 0, "model": body.get("model", "stub"),
                           "choices": [{"index": 0, "message": {
                               "role": "assistant", "content": None,
                               "tool_calls": [{"id": "call_1", "type": "function",
                                               "function": {"name": "Exec",
                                                            "arguments": json.dumps({"command": "pwd"})}}]},
                               "finish_reason": "tool_calls"}],
                           "usage": {"prompt_tokens": 1, "completion_tokens": 1,
                                     "total_tokens": 2}}
                b = json.dumps(out).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(b)))
                self.end_headers()
                self.wfile.write(b)

            def do_GET(self):
                b = b'{"object":"list","data":[]}'
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(b)))
                self.end_headers()
                self.wfile.write(b)

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()
        return self.httpd.server_address[1]

    def stop(self):
        if self.httpd is not None:
            self.httpd.shutdown()
            self.httpd.server_close()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print("FAIL: daemon-first-turn binary not found: " + binary)
        return 2
    stub = Stub()
    port = stub.start()
    tmp = tempfile.mkdtemp(prefix="c888-first-")
    home = os.path.join(tmp, "home")
    ws = os.path.join(tmp, "ws")
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg, mode=0o700, exist_ok=True)
    os.makedirs(ws)
    with open(os.path.join(cfg, "config.toml"), "w") as f:
        f.write('permission.profile = "full-access"\n'
                'permission.mode = "bypass"\n')
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": cfg,
                "CODE888_SECRETS_BACKEND": "file",
                "CODE888_OPENAI_API_KEY": "stub",
                "CODE888_OPENAI_BASE_URL": "http://127.0.0.1:%d/v1" % port,
                "CODE888_OPENAI_MODEL": "stub"})
    daemon = None
    try:
        daemon = subprocess.Popen(
            [binary, "--tools", "server", "daemon"], cwd=ws, env=env,
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL, start_new_session=True)
        sock = os.path.join(cfg, "codeServer888.sock")
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline and not os.path.exists(sock):
            if daemon.poll() is not None:
                break
            time.sleep(0.1)
        print("capability: daemon auto-resolves env provider; first turn has tools")
        if not os.path.exists(sock):
            print("  FAIL daemon did not create the UDS")
            return 2
        p = subprocess.run([binary, "analyze", "-s", "first",
                            "Run pwd and report."], cwd=ws, env=env,
                           stdin=subprocess.DEVNULL, capture_output=True,
                           text=True, timeout=90)
        out = (p.stdout or "") + (p.stderr or "")
        first = stub.requests[0] if stub.requests else {}
        tools_ok = bool(first.get("tools")) and "Exec" in first.get("names", [])
        ok = p.returncode == 0 and "TOOL_DONE" in out and tools_ok
        print("  %s code888      rc=%d first_has_tools=%s names=%s"
              % ("PASS" if ok else "FAIL", p.returncode,
                 first.get("tools"), first.get("names", [])[:6]))
        if args.do_assert and not ok:
            print("FAILED: daemon-first-turn (first RPC turn lacked tools)")
            return 2
        if args.do_assert:
            print("PASS: daemon-first-turn (new session created on the daemon "
                  "with Exec available on turn 1)")
        return 0
    finally:
        if daemon is not None and daemon.poll() is None:
            daemon.terminate()
            try:
                daemon.wait(timeout=5)
            except subprocess.TimeoutExpired:
                daemon.kill()
        stub.stop()
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
