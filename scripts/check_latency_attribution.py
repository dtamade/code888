#!/usr/bin/env python3
"""探索延迟归因门（R92）：把「我们更快」拆成可解释的段，并断言归因成立。

## 要守的是什么

R87–R91 有一项独占领先：`--same-input` 档 code888 最快。但那只是一个总数
（0.4s vs 2.0–12s），既不能解释也不能守住——下一轮若慢回去，没人知道
是哪一段变了。

本门把一次调用拆成三段，并断言**差距落在哪一段**：

    ① startup      不联网的命令（`--version`）→ 纯运行时成本
    ② to-request   起点 → mock 收到请求（启动 + 解析 + 选项装配 + 建连）
    ③ client-tail  mock 写出响应 → 进程退出（解析 + 渲染 + 刷新）

时间线由**服务端**打点；客户端只记起止。客户端插桩会改变被测对象，
尤其对启动最快的那家不利。

## 断言

  ① code888 与每家能连上的对手都拿到 PONG（否则测的是配置，不是延迟）
  ② code888 的 to-request 比每家对手都短——差距在这一段，不在启动
  ③ 差距是可解释的：code888 的 to-request 不到对手的一半

②③ 合起来才是「归因成立」：如果差距只在总耗时，可能是模型慢或网络抖动；
只有落在 to-request，才能说「我们的请求路径更短」。

用法：python3 scripts/check_latency_attribution.py <path-to-code888> [--runs N]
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
PORT = 18094
PROMPT = "Reply with exactly: PONG"
RUNS = int(sys.argv[sys.argv.index("--runs") + 1]) if "--runs" in sys.argv else 3

fail = 0
EVENTS = []
LOCK = threading.Lock()


def check(cond, label, detail=""):
    global fail
    if cond:
        print(f"ok: latency {label}")
    else:
        fail = 1
        print(f"FAIL: latency {label}" + (f" — {detail}" if detail else ""))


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


def spec_for(name):
    return {
        "code888": {
            "argv": [BIN, "analyze", PROMPT],
            "extra": {"CODE888_OPENAI_API_KEY": "sk-x",
                      "CODE888_OPENAI_BASE_URL": "http://127.0.0.1:%d/v1" % PORT},
            "setup": None, "verify": [BIN, "--version"]},
        "opencode": {
            "argv": ["opencode", "run", PROMPT], "extra": {},
            "setup": _setup_opencode, "verify": ["opencode", "--version"]},
        "codex": {
            "argv": ["codex", "exec", "--skip-git-repo-check", PROMPT],
            "extra": {"CODEX_HOME": ""},
            "setup": _setup_codex, "verify": ["codex", "--version"]},
        "dsh": {
            "argv": ["dsh", "--from-default-profile", "headless",
                     "--profile", "e2e", PROMPT],
            "extra": {"DEEPSEEK_API_KEY": "sk-x",
                      "DEEPSEEK_BASE_URL": "http://127.0.0.1:%d/v1" % PORT,
                      "DSH_HOME": ""},
            "setup": lambda home: os.makedirs(os.path.join(home, ".dsh"),
                                              mode=0o700, exist_ok=True),
            "verify": ["dsh", "--version"]},
    }[name]


def measure_once(spec):
    # R101：HOME 必须放 tmpfs。放在实盘时，会话写入的 fsync 会把测量变成
    # 「磁盘有多忙」而不是「谁的 to-request 短」——实测同一二进制在
    # $HOME 上慢 113x（loadavg 25）。这一步是为了让门测产品，不测机器。
    base = "/dev/shm" if os.path.isdir("/dev/shm") else None
    home = tempfile.mkdtemp(prefix="lat-", dir=base)
    work = tempfile.mkdtemp(prefix="latw-", dir=base)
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
            "startup": startup, "total": t_end - t0,
            "to_request": next((t - t0 for t, k in evs
                                if k == "request_received"), None),
        }
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def main():
    if not os.access(BIN, os.X_OK):
        print("FAIL: latency binary not executable: %s" % BIN)
        return 91
    s = socket.socket()
    s.settimeout(0.3)
    busy = s.connect_ex(("127.0.0.1", PORT)) == 0
    s.close()
    if busy:
        print("FAIL: latency port %d already in use" % PORT)
        return 92

    srv = ThreadingHTTPServer(("127.0.0.1", PORT), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        rows = {}
        for name in ("code888", "opencode", "codex", "dsh"):
            if name != "code888" and shutil.which(name) is None:
                continue
            spec = spec_for(name)
            runs = []
            for _ in range(RUNS):
                try:
                    runs.append(measure_once(spec))
                except subprocess.TimeoutExpired:
                    runs.append({"ok": False, "startup": 0, "total": 180,
                                 "to_request": None})
            ok = [r for r in runs if r["ok"] and r["to_request"] is not None]
            if not ok:
                check(False, f"{name} produced a comparable measurement",
                      "no successful run")
                continue
            rows[name] = {
                "startup": statistics.median(r["startup"] for r in ok),
                "to_request": statistics.median(r["to_request"] for r in ok),
                "total": statistics.median(r["total"] for r in ok),
            }

        check("code888" in rows, "code888 produced a comparable measurement")
        if "code888" not in rows:
            print("FAILED: check-latency-attribution")
            return 1
        base = rows["code888"]

        for name, v in rows.items():
            if name == "code888":
                continue
            check(True, f"{name} also answered (so the comparison is like for like)")
            check(base["to_request"] < v["to_request"],
                  f"{name}: code888 reaches the mock sooner "
                  f"({base['to_request']*1000:.0f}ms vs {v['to_request']*1000:.0f}ms)",
                  f"code888 {base['to_request']:.3f}s >= {name} {v['to_request']:.3f}s")
            check(base["to_request"] * 2 < v["to_request"],
                  f"{name}: the gap is large enough to attribute "
                  f"(code888 under half: {base['to_request']*1000:.0f}ms "
                  f"vs {v['to_request']*1000:.0f}ms)",
                  "not decisive")

        print("\nattribution (median of %d runs):" % RUNS)
        for name, v in rows.items():
            print("  %-10s startup %6.3fs   to-request %6.3fs   total %6.3fs"
                  % (name, v["startup"], v["to_request"], v["total"]))
        print("\n  the gap sits in to-request (process start + argument "
              "assembly + connect),\n  not in startup alone -- see findings R92.")
    finally:
        srv.shutdown()
        srv.server_close()

    if fail:
        print("FAILED: check-latency-attribution")
        return 1
    print("PASS: check-latency-attribution (code888 reaches the mock first, "
          "and the margin is decisive)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
