#!/usr/bin/env python3
"""Responses API SSE 桩（R120）：给 codex 开一条能真正发起读文件的通道。

## 为什么需要

codex 走 **Responses API**（`/v1/responses`），且必须收 SSE 到
`response.completed`，否则报 `stream closed before response.completed`。
在截断矩阵里它「4 条消息、无工具结果」，是因为没有通道让它发起读文件调用，
不是它不读。

## 做什么

- 第一次请求：回一个 `function_call`（读目标文件），事件流收尾于
  `response.completed`；
- 之后：回普通文本收尾，避免无限循环（dsh 那边实测过 386 个请求还不停）。
- 工具名与参数按其请求里的 `tools` 定义挑，避免硬编码错的 schema。
- 原始请求体落 JSONL，供测量取出 codex 实际拿到的工具输出。

用法：python3 probes/responses_stub.py <port> <out.jsonl> [target-file]
"""
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1])
OUT = sys.argv[2]
TARGET = sys.argv[3] if len(sys.argv) > 3 else "src/code888.server.agent.pas"
CALLED = [False]


def sse(etype, obj):
    return "event: %s\ndata: %s\n\n" % (etype, json.dumps(obj))


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        with open(OUT, "a", encoding="utf-8") as f:
            f.write(json.dumps({"path": self.path,
                                "body": raw.decode("utf-8", "replace")},
                               ensure_ascii=False) + "\n")
        try:
            req = json.loads(raw or b"{}")
        except Exception:  # noqa: BLE001
            req = {}

        # 从 tools 里挑一个能"读文件"的，按它自己的 schema 组参数。
        # codex 的只读工具是 `exec_command`（要 `cmd`），不是 Read/shell——
        # 之前写死 `shell` 时它回 "unsupported call: shell"（R120 实测）。
        name, args = None, None
        for t in req.get("tools") or []:
            tn = (t.get("name") or "").lower()
            props = (t.get("parameters") or {}).get("properties") or {}
            if tn in ("read", "read_file", "readfile", "view"):
                name = t["name"]
                args = ({"file_path": TARGET} if "file_path" in props
                        else {"path": TARGET})
                break
            if tn in ("exec_command", "shell", "bash"):
                name = t["name"]
                args = ({"cmd": "cat " + TARGET} if "cmd" in props
                        else {"command": ["cat", TARGET]})
                break
        if name is None:
            name, args = "exec_command", {"cmd": "cat " + TARGET}

        first = not CALLED[0]
        CALLED[0] = True

        if self.path.startswith("/v1/responses"):
            rid = "resp_r120"
            if first:
                body = (
                    sse("response.created", {"type": "response.created",
                                             "response": {"id": rid, "status": "in_progress"}})
                    + sse("response.output_item.added", {
                        "type": "response.output_item.added", "output_index": 0,
                        "item": {"type": "function_call", "id": "fc_r120",
                                 "call_id": "call_r120", "name": name,
                                 "arguments": ""}})
                    + sse("response.function_call_arguments.delta", {
                        "type": "response.function_call_arguments.delta",
                        "item_id": "fc_r120", "output_index": 0,
                        "delta": json.dumps(args)})
                    + sse("response.output_item.done", {
                        "type": "response.output_item.done", "output_index": 0,
                        "item": {"type": "function_call", "id": "fc_r120",
                                 "call_id": "call_r120", "name": name,
                                 "arguments": json.dumps(args)}})
                    + sse("response.completed", {
                        "type": "response.completed",
                        "response": {"id": rid, "status": "completed",
                                     "output": [{"type": "function_call",
                                                 "id": "fc_r120",
                                                 "call_id": "call_r120",
                                                 "name": name,
                                                 "arguments": json.dumps(args)}],
                                     "usage": {"input_tokens": 10,
                                               "output_tokens": 10,
                                               "total_tokens": 20}}})
                )
            else:
                body = (
                    sse("response.created", {"type": "response.created",
                                             "response": {"id": rid, "status": "in_progress"}})
                    + sse("response.output_item.added", {
                        "type": "response.output_item.added", "output_index": 0,
                        "item": {"type": "message", "id": "msg_r120", "role": "assistant",
                                 "content": []}})
                    + sse("response.output_text.delta", {
                        "type": "response.output_text.delta", "item_id": "msg_r120",
                        "output_index": 0, "delta": "Done."})
                    + sse("response.output_item.done", {
                        "type": "response.output_item.done", "output_index": 0,
                        "item": {"type": "message", "id": "msg_r120", "role": "assistant",
                                 "content": [{"type": "output_text", "text": "Done."}]}})
                    + sse("response.completed", {
                        "type": "response.completed",
                        "response": {"id": rid, "status": "completed",
                                     "output": [{"type": "message", "id": "msg_r120",
                                                 "role": "assistant",
                                                 "content": [{"type": "output_text",
                                                              "text": "Done."}]}],
                                     "usage": {"input_tokens": 10, "output_tokens": 2,
                                               "total_tokens": 12}}})
                )
        else:
            body = json.dumps({"id": "c", "object": "chat.completion", "model": "m",
                               "choices": [{"index": 0,
                                            "message": {"role": "assistant",
                                                        "content": "Done."},
                                            "finish_reason": "stop"}],
                               "usage": {"prompt_tokens": 1, "completion_tokens": 1,
                                         "total_tokens": 2}}).encode().decode()

        data = body.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        body = json.dumps({"data": [{"id": "m"}], "models": [{"name": "m"}]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    print("responses stub %d -> %s target=%s" % (PORT, OUT, TARGET), flush=True)
    ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
