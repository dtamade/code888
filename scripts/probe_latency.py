#!/usr/bin/env python3
"""延迟归因探针（R92）：把 --same-input 的速度差拆成可解释的段。

## 要回答的问题

R87–R91 测到 code888 比对手快，但没解释**为什么**。一个孤立的「快 0.4s」
既不能复现也不能归因。本探针把一次调用拆成：

    ① 进程启动   用一条**不联网**的命令测（`--version`），纯运行时成本
    ② 到请求     客户端起点 → mock 收到请求（启动 + 解析 + 建连）
    ③ 到首字节   客户端起点 → mock 写出响应（含服务端处理）
    ④ 总耗时     客户端起点 → 进程退出

## 为什么这样测

时间线由**服务端**打点，客户端只记起止。客户端自己插桩会改变被测对象
（尤其对启动快的那个不利）。③ 减去 ② 是服务端处理成本，④ 减去 ③ 是
客户端收尾成本（解析响应、渲染、刷新）。

用法：python3 scripts/probe_latency.py <path-to-code888> [--runs N]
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
PORT = 18093
PROMPT = "Reply with exactly: PONG"
RUNS = 3
if "--runs" in sys.argv:
    RUNS = int(sys.argv[sys.argv.index("--runs") + 1])

EVENTS = []
LOCK = threading.Lock()


def stamp(kind):
    with LOCK:
        EVENTS.append((time.monotonic(), kind))


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def _json(self, payload):
        body = json.dumps(payload).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _sse(self, frames):
        body = b"".join(frames)
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        stamp("request_received")
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        try:
            req = json.loads(raw or b"{}")
        except Exception:
            req = {}
        stamp("response_written")
        if req.get("stream"):
            # opencode 与 dsh 都要求 SSE；非流式会让它们重试到超时
            # （实测：opencode 报 "stream ended without finish_reason"，
            #  dsh 报 "stream ended before message_stop"）。
            if self.path.startswith("/v1/chat/completions"):
                fr = []
                for c in (
                    {"choices": [{"index": 0, "delta": {"role": "assistant",
                                                        "content": ""},
                                  "finish_reason": None}]},
                    {"choices": [{"index": 0, "delta": {"content": "PONG"},
                                  "finish_reason": None}]},
                    {"choices": [{"index": 0, "delta": {},
                                  "finish_reason": "stop"}]},
                ):
                    fr.append(b"data: " + json.dumps(c).encode() + b"\n\n")
                fr.append(b"data: [DONE]\n\n")
                self._sse(fr)
                return
            if self.path.startswith("/v1/messages"):
                fr = []
                for name, payload in (
                    ("message_start", {"type": "message_start", "message": {
                        "id": "m", "type": "message", "role": "assistant",
                        "model": "local-test-model", "content": [],
                        "stop_reason": None,
                        "usage": {"input_tokens": 8, "output_tokens": 0}}}),
                    ("content_block_start", {"type": "content_block_start",
                                             "index": 0,
                                             "content_block": {"type": "text",
                                                               "text": ""}}),
                    ("content_block_delta", {"type": "content_block_delta",
                                             "index": 0, "delta": {
                                                 "type": "text_delta",
                                                 "text": "PONG"}}),
                    ("content_block_stop", {"type": "content_block_stop",
                                            "index": 0}),
                    ("message_delta", {"type": "message_delta",
                                       "delta": {"stop_reason": "end_turn"},
                                       "usage": {"output_tokens": 1}}),
                    ("message_stop", {"type": "message_stop"}),
                ):
                    fr.append(b"event: " + name.encode() + b"\n")
                    fr.append(b"data: " + json.dumps(payload).encode() + b"\n\n")
                self._sse(fr)
                return
        if self.path.startswith("/v1/chat/completions"):
            self._json({"id": "c", "object": "chat.completion",
                        "model": "local-test-model",
                        "choices": [{"index": 0,
                                     "message": {"role": "assistant",
                                                 "content": "PONG"},
                                     "finish_reason": "stop"}],
                        "usage": {"prompt_tokens": 8, "completion_tokens": 1,
                                  "total_tokens": 9}})
        elif self.path.startswith("/v1/messages"):
            self._json({"id": "m", "type": "message", "role": "assistant",
                        "model": "local-test-model",
                        "content": [{"type": "text", "text": "PONG"}],
                        "stop_reason": "end_turn",
                        "usage": {"input_tokens": 8, "output_tokens": 1}})
        elif self.path.startswith("/v1/responses"):
            self._json({"id": "r", "object": "response", "created_at": 0,
                        "model": "local-test-model", "status": "completed",
                        "output": [{"type": "message", "id": "m0",
                                    "role": "assistant", "status": "completed",
                                    "content": [{"type": "output_text",
                                                 "text": "PONG",
                                                 "annotations": []}]}],
                        "usage": {"input_tokens": 8, "output_tokens": 1,
                                  "total_tokens": 9}})
        else:
            self._json({"error": "not found"})

    def log_message(self, *a):
        pass


def start_mock():
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


def base_env(home, extra=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file"})
    if extra:
        env.update(extra)
    return env


def _setup_codex(home):
    d = os.path.join(home, ".codex")
    os.makedirs(d, mode=0o700, exist_ok=True)
    with open(os.path.join(d, "config.toml"), "w", encoding="utf-8") as f:
        f.write('model_provider = "mock"\nmodel = "local-test-model"\n\n'
                '[model_providers.mock]\nname = "mock"\n'
                'base_url = "http://127.0.0.1:%d/v1"\nwire_api = "responses"\n' % PORT)
    with open(os.path.join(d, "auth.json"), "w", encoding="utf-8") as f:
        json.dump({"OPENAI_API_KEY": "sk-x"}, f)


def _setup_opencode(home):
    d = os.path.join(home, ".config", "opencode")
    os.makedirs(d, mode=0o700, exist_ok=True)
    with open(os.path.join(d, "opencode.json"), "w", encoding="utf-8") as f:
        json.dump({"provider": {"mock": {
            "npm": "@ai-sdk/openai-compatible", "name": "mock",
            "options": {"baseURL": "http://127.0.0.1:%d/v1" % PORT},
            "models": {"local-test-model": {"name": "local-test-model"}}}},
            "model": "mock/local-test-model"}, f)


def _setup_dsh(home):
    os.makedirs(os.path.join(home, ".dsh"), mode=0o700, exist_ok=True)


def spec_for(name):
    return {
        "code888": {
            "argv": [BIN, "analyze", PROMPT],
            "extra": {"CODE888_OPENAI_API_KEY": "sk-x",
                      "CODE888_OPENAI_BASE_URL": "http://127.0.0.1:%d/v1" % PORT},
            "setup": None,
            "verify": [BIN, "--version"],
        },
        "opencode": {
            "argv": ["opencode", "run", PROMPT], "extra": {},
            "setup": _setup_opencode, "verify": ["opencode", "--version"],
        },
        "codex": {
            "argv": ["codex", "exec", "--skip-git-repo-check", PROMPT],
            "extra": {"CODEX_HOME": ""},
            "setup": _setup_codex, "verify": ["codex", "--version"],
        },
        "dsh": {
            "argv": ["dsh", "--from-default-profile", "headless",
                     "--profile", "e2e", PROMPT],
            "extra": {"DEEPSEEK_API_KEY": "sk-x",
                      "DEEPSEEK_BASE_URL": "http://127.0.0.1:%d/v1" % PORT,
                      "DSH_HOME": ""},
            "setup": _setup_dsh, "verify": ["dsh", "--version"],
        },
    }[name]


def measure_once(spec):
    home = tempfile.mkdtemp(prefix="lat-")
    work = tempfile.mkdtemp(prefix="latw-")
    try:
        if spec["setup"]:
            spec["setup"](home)
        e = dict(spec["extra"])
        if "CODEX_HOME" in e:
            e["CODEX_HOME"] = os.path.join(home, ".codex")
        if "DSH_HOME" in e:
            e["DSH_HOME"] = os.path.join(home, ".dsh")
        env = base_env(home, e)

        t0 = time.monotonic()
        try:
            subprocess.run(spec["verify"], capture_output=True, env=env,
                           cwd=work, timeout=30, stdin=subprocess.DEVNULL)
        except Exception:
            pass
        startup = time.monotonic() - t0

        with LOCK:
            EVENTS.clear()
        t0 = time.monotonic()
        r = subprocess.run(spec["argv"], capture_output=True, text=True,
                           env=env, cwd=work, timeout=180,
                           stdin=subprocess.DEVNULL)
        t_end = time.monotonic()
        with LOCK:
            evs = list(EVENTS)
        body = (r.stdout or "") + (r.stderr or "")
        return {
            "ok": "PONG" in body,
            "err": body[-300:] if "PONG" not in body else "",
            "startup": startup, "total": t_end - t0,
            "to_request": next((t - t0 for t, k in evs
                                if k == "request_received"), None),
            "to_first_byte": next((t - t0 for t, k in evs
                                   if k == "response_written"), None),
        }
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: probe binary not executable: %s" % BIN)
        return 91
    s = socket.socket()
    s.settimeout(0.3)
    busy = s.connect_ex(("127.0.0.1", PORT)) == 0
    s.close()
    if busy:
        print("FAIL: probe port %d already in use" % PORT)
        return 92
    srv = start_mock()
    try:
        print("latency breakdown — %d runs each, medians\n" % RUNS)
        print("%-10s %10s %10s %10s %10s"
              % ("product", "startup", "to-request", "to-first-byte", "total"))
        print("-" * 56)
        rows = {}
        for name in ("code888", "opencode", "codex", "dsh"):
            if name != "code888" and shutil.which(name) is None:
                print("%-10s %10s" % (name, "(not installed)"))
                continue
            spec = spec_for(name)
            runs = []
            for _ in range(RUNS):
                try:
                    runs.append(measure_once(spec))
                except subprocess.TimeoutExpired:
                    runs.append({"ok": False, "startup": 0, "total": 180,
                                 "to_request": None, "to_first_byte": None})
            ok = [r for r in runs if r["ok"]]
            if not ok:
                # 打印最后一次失败输出，避免「无成功运行」这种无信息量的话
                last = runs[-1]
                print("%-10s %10s  %s" % (name, "(no successful run)",
                                          str(last.get("err", ""))[:120]))
                continue
            row = {
                "startup": statistics.median(r["startup"] for r in ok),
                "to_request": statistics.median(
                    r["to_request"] for r in ok if r["to_request"] is not None),
                "to_first_byte": statistics.median(
                    r["to_first_byte"] for r in ok if r["to_first_byte"] is not None),
                "total": statistics.median(r["total"] for r in ok),
                "runs": len(ok),
            }
            rows[name] = row
            print("%-10s %9.3fs %9.3fs %9.3fs %9.3fs"
                  % (name, row["startup"], row["to_request"],
                     row["to_first_byte"], row["total"]))
        print("\nwhere the time goes (median):")
        for name, v in rows.items():
            pre = v["to_request"] - v["startup"]
            server = v["to_first_byte"] - v["to_request"]
            tail = v["total"] - v["to_first_byte"]
            print("  %-10s total %.3fs = startup %.3fs + parse/build-request "
                  "%.3fs + server %.3fs + client-tail %.3fs"
                  % (name, v["total"], v["startup"], pre, server, tail))
    finally:
        srv.shutdown()
        srv.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
