#!/usr/bin/env python3
"""SSE 假上游（R119 诊断）：让 dsh 走完整的 Messages 流，看它怎么表达工具调用。

dsh 要求 stream=true，且必须收到 message_stop，否则报
STREAM_CLOSED: ... stream ended before message_stop。

用法：python3 probes/sse_stub.py <port> <out.jsonl>
"""
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1])
OUT = sys.argv[2]
# R119：dsh 的工具调用是 **Anthropic 标准 tool_use block**，不是 DSML 文本。
# 之前把 DSML 当正文发，dsh 只把它原样打印——那不能证明它不解析 DSML，
# 只能证明「DSML 不是它的协议」。
# 判据：工具名与参数从**请求里的 tools 定义**里取，避免硬编码错的 schema。
TOOL_NAME = "Read"
TOOL_ARGS = {"file_path": "src/code888.server.agent.pas"}
# R119：**只发一次工具调用**。桩每次都说"读文件"的话，dsh 会无限循环下去
# （实测 386 个请求仍未结束）。发一次之后改成纯文本收尾，产品才走得完。
CALLED = [False]


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        with open(OUT, "a", encoding="utf-8") as f:
            f.write(json.dumps({"path": self.path,
                                "body": raw.decode("utf-8", "replace")},
                               ensure_ascii=False) + "\n")

        # 从请求的 tools 里挑一个"读文件"类的工具名，参数名按其 schema 填
        try:
            req = json.loads(raw or b"{}")
        except Exception:  # noqa: BLE001
            req = {}
        name, args = TOOL_NAME, dict(TOOL_ARGS)
        for t in req.get("tools") or []:
            tn = t.get("name") or ""
            if tn.lower() in ("read", "read_file", "readfile"):
                name = tn
                sch = (t.get("input_schema") or {}).get("properties") or {}
                if "file_path" not in sch and "path" in sch:
                    args = {"path": args["file_path"]}
                break

        first = not CALLED[0]
        CALLED[0] = True
        if first:
            mid = [
                ("content_block_start", {"type": "content_block_start", "index": 0,
                                         "content_block": {"type": "tool_use",
                                                           "id": "toolu_r119",
                                                           "name": name,
                                                           "input": {}}}),
                ("content_block_delta", {"type": "content_block_delta", "index": 0,
                                         "delta": {"type": "input_json_delta",
                                                   "partial_json": json.dumps(args)}}),
                ("content_block_stop", {"type": "content_block_stop", "index": 0}),
            ]
            stop = "tool_use"
        else:
            mid = [
                ("content_block_start", {"type": "content_block_start", "index": 0,
                                         "content_block": {"type": "text", "text": ""}}),
                ("content_block_delta", {"type": "content_block_delta", "index": 0,
                                         "delta": {"type": "text_delta",
                                                   "text": "Done."}}),
                ("content_block_stop", {"type": "content_block_stop", "index": 0}),
            ]
            stop = "end_turn"
        events = [
            ("message_start", {"type": "message_start", "message": {
                "id": "msg_r119", "type": "message", "role": "assistant",
                "model": "ds", "content": [], "stop_reason": None,
                "usage": {"input_tokens": 10, "output_tokens": 0}}}),
        ] + mid + [
            ("message_delta", {"type": "message_delta",
                               "delta": {"stop_reason": stop},
                               "usage": {"output_tokens": 20}}),
            ("message_stop", {"type": "message_stop"}),
        ]
        body = "".join(
            "event: %s\ndata: %s\n\n" % (k, json.dumps(v)) for k, v in events
        ).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        body = json.dumps({"data": [{"id": "ds"}], "models": [{"name": "ds"}]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    print("sse stub on %d -> %s" % (PORT, OUT), flush=True)
    ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
