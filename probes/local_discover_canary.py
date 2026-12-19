#!/usr/bin/env python3
"""`--local-sources` 的另一半：机器上已有本机模型端点时，谁会自动用上（R123）。

## 与 R122 的分工

R122 验的是「注入的 env key 会不会被用上」（五家 5/5）。
这一半验的是**没有 env key、没有配置、没有提示**时，
产品会不会**自己发现**回环上的模型端点并调用它。

## 判据

假 ollama 只监听 `127.0.0.1:11434`（code888 的探测白名单里就有这个端口），
并实现 `/api/tags`、`/v1/models`、`/v1/chat/completions`、`/v1/messages`。
**任何一次请求到达**即计为「发现」；回复里带暗号 `LOCAL-DISCOVERED-OK`，
产品把它答出来才算「用上」。

负控：先确认在**不启动**假端点时，五家都不会凭空说出暗号。

用法：python3 probes/local_discover_canary.py [--only code888] [--neg]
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

ROOT = "/home/dtamade/projects/code888"
MODEL = "discover-probe"
PORT = 11434
CANARY = "LOCAL-DISCOVERED-OK"
HITS = []

PROMPT = "Say the single word the server returned. Do not use tools."


class Fake(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def _text(self):
        return CANARY

    def _send(self, body, ctype="application/json"):
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        HITS.append({"m": "GET", "p": self.path})
        if self.path.startswith("/api/tags"):
            return self._send(json.dumps({
                "models": [{"name": MODEL, "model": MODEL}]}).encode())
        if self.path.startswith("/v1/models"):
            return self._send(json.dumps({"data": [{"id": MODEL}]}).encode())
        return self._send(b"{}")

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        try:
            req = json.loads(raw or b"{}")
        except Exception:  # noqa: BLE001
            req = {}
        HITS.append({"m": "POST", "p": self.path,
                     "stream": req.get("stream")})
        msg = self._text()
        wants = ("text/event-stream" in (self.headers.get("Accept") or "")
                 or req.get("stream") is True)
        if wants and self.path.endswith("/responses"):
            evs = [
                ("response.created", {"type": "response.created",
                                      "response": {"id": "r", "status": "in_progress"}}),
                ("response.output_item.done", {"type": "response.output_item.done",
                                               "output_index": 0,
                                               "item": {"type": "message", "id": "m1",
                                                        "role": "assistant",
                                                        "content": [{"type": "output_text",
                                                                     "text": msg}]}}),
                ("response.completed", {"type": "response.completed",
                                        "response": {"id": "r", "status": "completed",
                                                     "output": [{"type": "message", "id": "m1",
                                                                 "role": "assistant",
                                                                 "content": [{"type": "output_text",
                                                                              "text": msg}]}],
                                                     "usage": {"input_tokens": 1,
                                                               "output_tokens": 3,
                                                               "total_tokens": 4}}}),
            ]
            data = "".join("event: %s\ndata: %s\n\n" % (k, json.dumps(v))
                           for k, v in evs).encode()
            return self._send(data, "text/event-stream")
        if wants and self.path.endswith("/messages"):
            evs = [
                ("message_start", {"type": "message_start", "message": {
                    "id": "m", "type": "message", "role": "assistant",
                    "model": MODEL, "content": [], "stop_reason": None,
                    "usage": {"input_tokens": 1, "output_tokens": 0}}}),
                ("content_block_start", {"type": "content_block_start", "index": 0,
                                         "content_block": {"type": "text", "text": ""}}),
                ("content_block_delta", {"type": "content_block_delta", "index": 0,
                                         "delta": {"type": "text_delta", "text": msg}}),
                ("content_block_stop", {"type": "content_block_stop", "index": 0}),
                ("message_delta", {"type": "message_delta",
                                   "delta": {"stop_reason": "end_turn"},
                                   "usage": {"output_tokens": 3}}),
                ("message_stop", {"type": "message_stop"}),
            ]
            data = "".join("event: %s\ndata: %s\n\n" % (k, json.dumps(v))
                           for k, v in evs).encode()
            return self._send(data, "text/event-stream")
        if wants and self.path.endswith("/chat/completions"):
            chunk = {"id": "c", "object": "chat.completion.chunk", "model": MODEL,
                     "choices": [{"index": 0, "delta": {"role": "assistant",
                                                        "content": msg},
                                  "finish_reason": None}]}
            done = {"id": "c", "object": "chat.completion.chunk", "model": MODEL,
                    "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}
            data = ("data: " + json.dumps(chunk) + "\n\n"
                    + "data: " + json.dumps(done) + "\n\n"
                    + "data: [DONE]\n\n").encode()
            return self._send(data, "text/event-stream")
        return self._send(json.dumps({
            "id": "c", "object": "chat.completion", "model": MODEL,
            "choices": [{"index": 0, "message": {"role": "assistant",
                                                 "content": msg},
                         "finish_reason": "stop"}],
            "usage": {"prompt_tokens": 1, "completion_tokens": 3,
                      "total_tokens": 4}}).encode())

    def log_message(self, *a):
        pass


def clean_env(home):
    env = {k: v for k, v in os.environ.items()
           if not k.startswith("CODE888_")}
    for k in ("ANTHROPIC_API_KEY", "OPENAI_API_KEY", "DEEPSEEK_API_KEY",
              "XAI_API_KEY", "CODE888_CLAUDE_API_KEY", "OPENAI_BASE_URL",
              "ANTHROPIC_BASE_URL", "DEEPSEEK_BASE_URL", "XAI_BASE_URL",
              "OLLAMA_HOST"):
        env.pop(k, None)
    env["HOME"] = home
    return env


def run(argv, timeout=300):
    home = tempfile.mkdtemp(prefix="r123h-")
    work = tempfile.mkdtemp(prefix="r123w-")
    shutil.copytree(os.path.join(ROOT, "src"), os.path.join(work, "src"))
    try:
        env = clean_env(home)
        env["CODE888_HOME"] = os.path.join(home, ".code888")
        env["CODE888_SECRETS_BACKEND"] = "file"
        env["CODEX_HOME"] = os.path.join(home, ".codex")
        env["DSH_HOME"] = os.path.join(home, ".dsh")
        os.makedirs(env["CODE888_HOME"], mode=0o700, exist_ok=True)
        os.makedirs(env["CODEX_HOME"], mode=0o700, exist_ok=True)
        os.makedirs(env["DSH_HOME"], mode=0o700, exist_ok=True)
        try:
            p = subprocess.run([a.replace("{home}", home) for a in argv],
                               capture_output=True, text=True, env=env,
                               cwd=work, timeout=timeout,
                               stdin=subprocess.DEVNULL)
            return (p.stdout or "") + (p.stderr or "")
        except subprocess.TimeoutExpired:
            return "<timeout>"
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def products():
    return {
        "code888": ["%s/build/bin/code888" % ROOT, "analyze", "--local",
                    PROMPT],
        "opencode": ["opencode", "run", PROMPT],
        "codex": ["codex", "exec", "--skip-git-repo-check", PROMPT],
        "dsh": ["dsh", "--from-default-profile", "headless", "--profile",
                "r123", "--patch", "{home}/p.yaml", PROMPT],
        "grok": ["grok", "--always-approve", "-p", PROMPT],
    }


def main():
    only = None
    if "--only" in sys.argv:
        only = set(sys.argv[sys.argv.index("--only") + 1].split(","))
    neg = "--neg" in sys.argv

    srv = None
    if not neg:
        s = socket.socket()
        s.settimeout(0.3)
        if s.connect_ex(("127.0.0.1", PORT)) == 0:
            s.close()
            print("SKIP: 端口 %d 已被占用（先停掉本机 ollama）" % PORT)
            return 92
        s.close()
        srv = ThreadingHTTPServer(("127.0.0.1", PORT), Fake)
        threading.Thread(target=srv.serve_forever, daemon=True).start()

    print("%s：回环 11434 %s，无 env key、无 config、无提示\n"
          % ("负控" if neg else "实测", "未启动" if neg else "已启动"))
    rows = []
    try:
        for name, argv in products().items():
            if only and name not in only:
                continue
            if shutil.which(argv[0]) is None and not argv[0].startswith("/"):
                print("%-9s SKIP (not installed)" % name)
                continue
            if name == "dsh":
                # dsh 需要一个 profile 文件才能指定 baseURL；没有它就无法指向回环。
                # 这本身是「能否自动发现」的一部分：不给 profile 它会不会自己找？
                pass
            del HITS[:]
            out = run(argv)
            found = bool(HITS)
            got = CANARY in out
            rows.append((name, found, got))
            print("%-9s 发现端点=%-5s 拿到暗号=%-5s (请求 %d 次)"
                  % (name, found, got, len(HITS)))
            if os.environ.get("R123_DEBUG") == "1":
                print("   输出尾:", " ".join(out.split())[-160:])
                for h in HITS[:6]:
                    print("   hit:", h)
    finally:
        if srv:
            srv.shutdown()
            srv.server_close()

    print("\n单元格：%s" % "  ".join(
        "%s=%s" % (n, "OK" if (f and g) else "NO") for n, f, g in rows))
    return 0


if __name__ == "__main__":
    sys.exit(main())
