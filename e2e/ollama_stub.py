#!/usr/bin/env python3
"""最小 Ollama 兼容服务：供本地模型发现门使用。

只实现 code888 走一条 analyze 所需的两件事：

  GET  /api/tags        Ollama 原生清单（发现层用它确认"这是 Ollama"）
  POST /v1/chat/completions   OpenAI 兼容补全（provider 层真正调用）

响应形状按 Ollama 公开 API：
  · /api/tags 返回 {"models":[{...}]}
  · /v1/chat/completions 返回 OpenAI 形状的 choices[0].message.content

本服务**不是** Ollama 本身，只复刻它对外暴露的协议面。门测断言的是
"code888 能否发现并使用本机 OpenAI 兼容服务"，不是"Ollama 是否正常"。
"""
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODEL = "local-test-model"
REPLY = "PONG"


# 请求计数：供门从**服务端**证明「请求真的到了本机模型」。
# 比客户端采样可靠——本地请求几十毫秒就结束，采样会漏。
# 追加写入 $OLLAMA_STUB_LOG（若设），门据此做跨进程断言。
REQUESTS = []
LOG_PATH = sys.argv[2] if len(sys.argv) > 2 else None


def record(method, path, req_bytes=0, resp_bytes=0):
    REQUESTS.append((method, path))
    if not LOG_PATH:
        return
    try:
        with open(LOG_PATH, "a", encoding="utf-8") as f:
            f.write("%s %s %d %d\n" % (method, path, req_bytes, resp_bytes))
    except OSError:
        pass


class H(BaseHTTPRequestHandler):
    def _send(self, code, payload):
        body = json.dumps(payload).encode()
        record("RESP", self.path, 0, len(body))
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _dispatch_get(self):
        if self.path.startswith("/api/tags"):
            self._send(200, {"models": [{"name": MODEL, "model": MODEL}]})
        elif self.path.startswith("/v1/models"):
            self._send(200, {"object": "list", "data": [
                {"id": MODEL, "object": "model"}]})
        else:
            self._send(404, {"error": "not found"})

    def do_GET(self):
        record("GET", self.path)
        self._dispatch_get()

    def do_POST(self):
        record("POST", self.path)
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        try:
            req = json.loads(raw or b"{}")
        except Exception:
            req = {}
        if self.path.startswith("/v1/chat/completions"):
            model = req.get("model") or MODEL
            self._send(200, {
                "id": "chatcmpl-local",
                "object": "chat.completion",
                "model": model,
                "choices": [{
                    "index": 0,
                    "message": {"role": "assistant", "content": REPLY},
                    "finish_reason": "stop",
                }],
                "usage": {"prompt_tokens": 8, "completion_tokens": 1,
                          "total_tokens": 9},
            })
        else:
            self._send(404, {"error": "not found"})

    def log_message(self, *a):
        pass


def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 11434
    srv = ThreadingHTTPServer(("127.0.0.1", port), H)
    print("listening on 127.0.0.1:%d" % port, flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
