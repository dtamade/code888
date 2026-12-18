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


TOOLS_SEEN = []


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
        if req.get("tools"):
            names = [((t.get("function") or {}).get("name")) for t in req["tools"]]
            TOOLS_SEEN.append(names)
            if LOG_PATH:
                try:
                    with open(LOG_PATH + ".tools", "a", encoding="utf-8") as f:
                        f.write(json.dumps(names) + "\n")
                except OSError:
                    pass
        if self.path.startswith("/v1/chat/completions"):
            model = req.get("model") or MODEL
            if req.get("stream"):
                # R88：opencode 要求 SSE 流（否则报
                # "OpenAI Chat stream ended without finish_reason"）。
                # 标准 OpenAI chat chunk 序列：role 首帧 → 内容增量 → 带
                # finish_reason 的收尾帧 → [DONE]。
                chunks = [
                    {"id": "chatcmpl-local", "object": "chat.completion.chunk",
                     "model": model, "choices": [{"index": 0, "delta":
                     {"role": "assistant", "content": ""}, "finish_reason": None}]},
                    {"id": "chatcmpl-local", "object": "chat.completion.chunk",
                     "model": model, "choices": [{"index": 0, "delta":
                     {"content": REPLY}, "finish_reason": None}]},
                    {"id": "chatcmpl-local", "object": "chat.completion.chunk",
                     "model": model, "choices": [{"index": 0, "delta": {},
                     "finish_reason": "stop"}],
                     "usage": {"prompt_tokens": 8, "completion_tokens": 1,
                               "total_tokens": 9}},
                ]
                body = b""
                for c in chunks:
                    body += b"data: " + json.dumps(c).encode() + b"\n\n"
                body += b"data: [DONE]\n\n"
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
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
        elif self.path.startswith("/v1/messages"):
            # R89：Anthropic Messages 协议。dsh 的 DeepSeek 适配器用它。
            # gzip/压缩的请求体这里不管：我们只需要一个合法的回复体。
            model = req.get("model") or MODEL
            if req.get("stream"):
                body = b""
                ev = [
                    ("message_start", {"type": "message_start", "message": {
                        "id": "msg-local", "type": "message", "role": "assistant",
                        "model": model, "content": [], "stop_reason": None,
                        "usage": {"input_tokens": 8, "output_tokens": 0}}}),
                    ("content_block_start", {"type": "content_block_start",
                                             "index": 0,
                                             "content_block": {"type": "text",
                                                               "text": ""}}),
                    ("content_block_delta", {"type": "content_block_delta",
                                             "index": 0, "delta": {
                                                 "type": "text_delta",
                                                 "text": REPLY}}),
                    ("content_block_stop", {"type": "content_block_stop",
                                            "index": 0}),
                    ("message_delta", {"type": "message_delta",
                                       "delta": {"stop_reason": "end_turn"},
                                       "usage": {"output_tokens": 1}}),
                    ("message_stop", {"type": "message_stop"}),
                ]
                for name, payload in ev:
                    body += b"event: " + name.encode() + b"\n"
                    body += b"data: " + json.dumps(payload).encode() + b"\n\n"
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            self._send(200, {
                "id": "msg-local", "type": "message", "role": "assistant",
                "model": model,
                "content": [{"type": "text", "text": REPLY}],
                "stop_reason": "end_turn",
                "usage": {"input_tokens": 8, "output_tokens": 1},
            })
        elif self.path.startswith("/v1/responses"):
            # R87：OpenAI Responses API。codex 只支持 wire_api="responses"，
            # 且它需要 **SSE 事件流**（会等 response.completed），不是一次性 JSON
            # ——实测普通 JSON 会得到 "stream disconnected before completion"。
            model = req.get("model") or MODEL
            events = [
                {"type": "response.created",
                 "response": {"id": "resp-local", "object": "response",
                              "created_at": 0, "model": model,
                              "status": "in_progress", "output": []}},
                {"type": "response.output_item.added",
                 "output_index": 0,
                 "item": {"type": "message", "id": "msg-local",
                          "role": "assistant", "status": "in_progress",
                          "content": []}},
                {"type": "response.output_text.delta",
                 "item_id": "msg-local", "output_index": 0,
                 "content_index": 0, "delta": REPLY},
                {"type": "response.output_item.done",
                 "output_index": 0,
                 "item": {"type": "message", "id": "msg-local",
                          "role": "assistant", "status": "completed",
                          "content": [{"type": "output_text", "text": REPLY,
                                       "annotations": []}]}},
                {"type": "response.completed",
                 "response": {"id": "resp-local", "object": "response",
                              "created_at": 0, "model": model,
                              "status": "completed",
                              "output": [{"type": "message", "id": "msg-local",
                                          "role": "assistant",
                                          "status": "completed",
                                          "content": [{"type": "output_text",
                                                       "text": REPLY,
                                                       "annotations": []}]}],
                              "usage": {"input_tokens": 8, "output_tokens": 1,
                                        "total_tokens": 9}}},
            ]
            body = b""
            for ev in events:
                body += b"event: " + ev["type"].encode() + b"\n"
                body += b"data: " + json.dumps(ev).encode() + b"\n\n"
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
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
