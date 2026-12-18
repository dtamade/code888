#!/usr/bin/env python3
"""记录型代理（R117 诊断用）：抓产品实际发出的摘要请求形状。

与最小对照的差异只能靠**看真实请求**找出，不能靠猜提示词。
本代理把每个请求落到 JSONL：消息数、角色序列、每条长度、是否含探针串。

用法：python3 probes/record_proxy.py <port> <target-base-url> <out.jsonl>
"""
import json
import sys
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1])
TARGET = sys.argv[2].rstrip("/")
OUT = sys.argv[3]
NEEDLE = sys.argv[4] if len(sys.argv) > 4 else "QX7741DELTA"
SUMMARY_HINT = "Summarize the conversation"


def text_of(m):
    c = m.get("content")
    if isinstance(c, str):
        return c
    if isinstance(c, list):
        return "".join(x.get("text", "") for x in c if isinstance(x, dict))
    return ""


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        try:
            req = json.loads(raw or b"{}")
        except Exception:
            req = {}
        msgs = req.get("messages") or []
        roles = [m.get("role") for m in msgs]
        texts = [text_of(m) for m in msgs]
        joined = "\n".join(texts)
        is_summary = SUMMARY_HINT in joined or "briefing" in joined.lower()

        # 转发给真端点（摘要与非摘要都转发，产品行为才与平时一致）
        try:
            r = urllib.request.urlopen(urllib.request.Request(
                TARGET + "/chat/completions", raw,
                {"Content-Type": "application/json"}), timeout=300)
            body = r.read()
        except Exception as e:  # noqa: BLE001
            body = json.dumps({"error": {"message": str(e)}}).encode()

        with open(OUT, "a", encoding="utf-8") as f:
            f.write(json.dumps({
                "summary": is_summary,
                "n": len(msgs),
                "roles": roles,
                "lens": [len(t) for t in texts],
                "needle_in_request": NEEDLE in joined,
                "needle_msgs": [i for i, t in enumerate(texts) if NEEDLE in t],
                "last_role": roles[-1] if roles else None,
                "last_head": texts[-1][:300] if texts else "",
                "first_head": texts[0][:200] if texts else "",
            }, ensure_ascii=False) + "\n")

        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        try:
            r = urllib.request.urlopen(TARGET + "/models", timeout=60)
            body = r.read()
        except Exception:  # noqa: BLE001
            body = b'{"data":[]}'
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    print("recording proxy %d -> %s, out=%s" % (PORT, TARGET, OUT), flush=True)
    ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
