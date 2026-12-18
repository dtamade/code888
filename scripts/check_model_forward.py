#!/usr/bin/env python3
"""`--model` 必须真的进请求（R113）。

## 缺陷

在接真端点做检索矩阵时踩到：`code888 analyze --model X` 回显 `X`，
但发出去的是适配器自己的缺省模型（openai 族 = `gpt-4o-mini`），
于是真端点 404。

原因：分析路径**只校验、只回显**选中的模型，从来没把它下发到 provider。

## 门怎么判

起一个只记「请求里的 model 字段」的假端点，跑一次 analyze，
断言端点**收到的**模型就是命令行给的那个。

这条门不看回显——回显正是当初骗过我的地方。
"""
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else
                      os.path.join(ROOT, "build/bin/code888"))
PORT = 18320
WANT = "chosen-model-must-appear"
SEEN = []

fail = 0


def check(cond, label, detail=""):
    global fail
    if cond:
        print("ok: model-forward %s" % label)
    else:
        fail = 1
        print("FAIL: model-forward %s%s" % (label, (" — " + detail) if detail else ""))


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        try:
            req = json.loads(raw or b"{}")
        except Exception:
            req = {}
        SEEN.append(req.get("model"))
        body = json.dumps({
            "id": "c", "object": "chat.completion", "model": req.get("model") or "m",
            "choices": [{"index": 0, "message": {"role": "assistant",
                                                 "content": "PONG"},
                         "finish_reason": "stop"}],
            "usage": {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2},
        }).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: model-forward binary not executable: %s" % BIN)
        return 91
    s = socket.socket()
    s.settimeout(0.3)
    if s.connect_ex(("127.0.0.1", PORT)) == 0:
        print("FAIL: model-forward port %d busy" % PORT)
        return 92
    s.close()
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    home = tempfile.mkdtemp(prefix="mf-")
    work = tempfile.mkdtemp(prefix="mfw-")
    try:
        os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
        env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
        env.update({
            "HOME": home,
            "CODE888_HOME": os.path.join(home, ".code888"),
            "CODE888_SECRETS_BACKEND": "file",
            "CODE888_OPENAI_API_KEY": "sk-local",
            "CODE888_OPENAI_BASE_URL": "http://127.0.0.1:%d/v1" % PORT,
        })
        subprocess.run([BIN, "analyze", "--local", "--model", WANT,
                        "--effort", "low", "Reply with exactly: PONG"],
                       capture_output=True, text=True, env=env, cwd=work,
                       timeout=180, stdin=subprocess.DEVNULL)
        check(bool(SEEN), "the endpoint was reached at all",
              "no request arrived")
        if SEEN:
            check(SEEN[0] == WANT,
                  "the request carries the model the CLI chose (%r)" % SEEN[0],
                  "wanted %r" % WANT)
    finally:
        srv.shutdown()
        srv.server_close()
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)

    if fail:
        print("FAILED: check-model-forward")
        return 1
    print("PASS: check-model-forward (--model reaches the provider, not just the echo)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
