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


class H(BaseHTTPRequestHandler):
    def _send(self, code, payload):
        body = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path.startswith("/api/tags"):
            self._send(200, {"models": [{"name": MODEL, "model": MODEL}]})
        elif self.path.startswith("/v1/models"):
            self._send(200, {"object": "list", "data": [
                {"id": MODEL, "object": "model"}]})
        else:
            self._send(404, {"error": "not found"})

    def do_POST(self):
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
