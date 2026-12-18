#!/usr/bin/env python3
"""协议转接层（R97）：把 responses / messages 请求翻译成 chat/completions。

## 为什么

真 ollama 只提供 `/v1/chat/completions`（`/v1/responses` 与 `/v1/messages`
都返回 400）。于是：

  · code888、opencode  说 chat/completions  → 能连
  · codex              只说 responses        → 结构上连不上
  · dsh                只说 messages         → 结构上连不上

这让 `--local-model` 等档位的对比**天然缺两家**——不是它们能力不行，是协议不通。
本层补上这个缺口：对外仍提供 responses / messages，对内转发到 chat/completions。

## 设计

  · **无状态**：每个请求独立翻译，不保存会话。
  · **只做形状转换**：不重写内容、不改 id、不猜测意图。
  · 上游可选 SSE 或普通 JSON——按请求里的 `stream` 决定，翻译后再映射。
  · 出错时返回**结构正确的错误体**，让客户端能正常报错而不是解析崩溃。

## 边界

本层是**测试基础设施**，用于让对比公平；它不进入产品路径，也不代表 code888
「支持」这两种协议对外的服务端角色。
"""
import json
import os
import sys
import threading
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# R118：允许环境覆盖，否则只能对接本机 ollama 的固定模型。
# 这样同一个转接层也能把 dsh/codex 接到记录代理或其它兼容端点。
UPSTREAM = os.environ.get("ADAPTER_UPSTREAM", "http://127.0.0.1:11434")
MODEL = os.environ.get("ADAPTER_MODEL", "qwen2.5:0.5b")


def call_chat(messages):
    """把统一的 messages[] 发给 ollama 的 chat/completions，返回文本。"""
    body = json.dumps({"model": MODEL, "messages": messages,
                       "stream": False}).encode()
    req = urllib.request.Request(
        UPSTREAM + "/v1/chat/completions", data=body,
        headers={"Content-Type": "application/json",
                 "Authorization": "Bearer sk-adapter"})
    with urllib.request.urlopen(req, timeout=120) as r:
        doc = json.loads(r.read().decode())
    ch = doc.get("choices") or []
    if not ch:
        return ""
    return ((ch[0].get("message") or {}).get("content") or "").strip()


def to_chat_messages(items):
    """responses 的 input / messages 的 content 都归一成 chat 的 messages[]。"""
    out = []
    for it in items or []:
        if not isinstance(it, dict):
            continue
        role = it.get("role") or "user"
        c = it.get("content")
        if isinstance(c, str):
            out.append({"role": role, "content": c})
        elif isinstance(c, list):
            parts = []
            for p in c:
                if isinstance(p, dict):
                    if p.get("type") in ("text", "input_text", "output_text"):
                        parts.append(p.get("text") or "")
                    elif p.get("type") == "message":
                        for q in p.get("content") or []:
                            if isinstance(q, dict):
                                parts.append(q.get("text") or "")
            out.append({"role": role, "content": "".join(parts)})
    if not out:
        out = [{"role": "user", "content": "hi"}]
    return out


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def _send(self, code, payload):
        body = json.dumps(payload).encode()
        self.send_response(code)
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

    def do_GET(self):
        # dsh 可能先探测模型清单；返回结构正确的空清单而不是 404，
        # 否则它会在发请求前就放弃。
        if self.path.startswith("/v1/models"):
            self._send(200, {"object": "list",
                             "data": [{"id": MODEL, "object": "model"}]})
        elif self.path.startswith("/api/tags"):
            self._send(200, {"models": [{"name": MODEL, "model": MODEL}]})
        else:
            self._send(404, {"error": {"message": "adapter: not found"}})

    def do_POST(self):
        # R113：把到来的请求落一行到日志文件，否则「对手有没有真的走转接层」
        # 只能靠猜（此前 log 只在启动时打一行，之后全静默）。
        try:
            with open(os.environ.get("ADAPTER_LOG", "/tmp/protocol_adapter.requests"),
                      "a", encoding="utf-8") as lf:
                lf.write("POST %s\n" % self.path)
        except OSError:
            pass
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        try:
            req = json.loads(raw or b"{}")
        except Exception:
            self._send(400, {"error": {"message": "adapter: bad json"}})
            return
        try:
            if self.path.startswith("/v1/responses"):
                self._responses(req)
            elif self.path.startswith("/v1/messages"):
                self._messages(req)
            else:
                self._send(404, {"error": {"message": "adapter: not found",
                                           "type": "not_found_error"}})
        except Exception as ex:
            self._send(502, {"error": {"message": "adapter: %s" % ex,
                                       "type": "upstream_error"}})

    # ---- OpenAI Responses 形状 ----
    def _responses(self, req):
        msgs = to_chat_messages(req.get("input") or req.get("messages"))
        text = call_chat(msgs)
        if req.get("stream"):
            evs = [
                ("response.created", {"type": "response.created", "response": {
                    "id": "resp-adapt", "object": "response", "created_at": 0,
                    "model": MODEL, "status": "in_progress", "output": []}}),
                ("response.output_item.added", {
                    "type": "response.output_item.added", "output_index": 0,
                    "item": {"type": "message", "id": "msg-adapt",
                             "role": "assistant", "status": "in_progress",
                             "content": []}}),
                ("response.output_text.delta", {
                    "type": "response.output_text.delta", "item_id": "msg-adapt",
                    "output_index": 0, "content_index": 0, "delta": text}),
                ("response.output_item.done", {
                    "type": "response.output_item.done", "output_index": 0,
                    "item": {"type": "message", "id": "msg-adapt",
                             "role": "assistant", "status": "completed",
                             "content": [{"type": "output_text", "text": text,
                                          "annotations": []}]}}),
                ("response.completed", {
                    "type": "response.completed", "response": {
                        "id": "resp-adapt", "object": "response",
                        "created_at": 0, "model": MODEL, "status": "completed",
                        "output": [{"type": "message", "id": "msg-adapt",
                                    "role": "assistant", "status": "completed",
                                    "content": [{"type": "output_text",
                                                 "text": text,
                                                 "annotations": []}]}],
                        "usage": {"input_tokens": 8, "output_tokens": 1,
                                  "total_tokens": 9}}}),
            ]
            fr = []
            for name, payload in evs:
                fr.append(b"event: " + name.encode() + b"\n")
                fr.append(b"data: " + json.dumps(payload).encode() + b"\n\n")
            self._sse(fr)
            return
        self._send(200, {
            "id": "resp-adapt", "object": "response", "created_at": 0,
            "model": MODEL, "status": "completed",
            "output": [{"type": "message", "id": "msg-adapt",
                        "role": "assistant", "status": "completed",
                        "content": [{"type": "output_text", "text": text,
                                     "annotations": []}]}],
            "usage": {"input_tokens": 8, "output_tokens": 1, "total_tokens": 9}})

    # ---- Anthropic Messages 形状 ----
    def _messages(self, req):
        msgs = to_chat_messages(req.get("messages"))
        if req.get("system"):
            sysmsg = req["system"]
            if isinstance(sysmsg, list):
                sysmsg = "".join(p.get("text") or "" for p in sysmsg
                                 if isinstance(p, dict))
            msgs = [{"role": "system", "content": sysmsg}] + msgs
        text = call_chat(msgs)
        if req.get("stream"):
            evs = [
                ("message_start", {"type": "message_start", "message": {
                    "id": "msg-adapt", "type": "message", "role": "assistant",
                    "model": MODEL, "content": [], "stop_reason": None,
                    "usage": {"input_tokens": 8, "output_tokens": 0}}}),
                ("content_block_start", {"type": "content_block_start",
                                         "index": 0,
                                         "content_block": {"type": "text",
                                                           "text": ""}}),
                ("content_block_delta", {"type": "content_block_delta",
                                         "index": 0,
                                         "delta": {"type": "text_delta",
                                                   "text": text}}),
                ("content_block_stop", {"type": "content_block_stop",
                                        "index": 0}),
                ("message_delta", {"type": "message_delta",
                                   "delta": {"stop_reason": "end_turn"},
                                   "usage": {"output_tokens": 1}}),
                ("message_stop", {"type": "message_stop"}),
            ]
            fr = []
            for name, payload in evs:
                fr.append(b"event: " + name.encode() + b"\n")
                fr.append(b"data: " + json.dumps(payload).encode() + b"\n\n")
            self._sse(fr)
            return
        self._send(200, {
            "id": "msg-adapt", "type": "message", "role": "assistant",
            "model": MODEL, "content": [{"type": "text", "text": text}],
            "stop_reason": "end_turn",
            "usage": {"input_tokens": 8, "output_tokens": 1}})

    def log_message(self, *a):
        pass


def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 18090
    srv = ThreadingHTTPServer(("127.0.0.1", port), H)
    print("adapter on 127.0.0.1:%d -> %s" % (port, UPSTREAM), flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
