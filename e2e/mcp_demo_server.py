#!/usr/bin/env python3
"""最小 MCP stdio server：供 code888 的 MCP 端到端门使用。

只实现握手 + 发现 + 调用三件事（MCP 的 stdio 传输就是逐行 JSON-RPC）：

  · initialize                → 回 protocolVersion / serverInfo / capabilities
  · notifications/initialized → 无响应（客户端单向）
  · tools/list                → 回一个 add 工具
  · tools/call                → 真算 a+b 并回结果
  · 未知方法                   → JSON-RPC -32601

故意做得极简：端到端门要验的是**协议边界**（code888 能否真的 spawn、握手、
列工具、调通并拿到结果），不是某个 server 的功能。
"""
import json
import sys

PROTOCOL_VERSION = "2024-11-05"


def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def main():
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except Exception:
            continue
        method = req.get("method")
        rid = req.get("id")

        if method == "initialize":
            send({"jsonrpc": "2.0", "id": rid, "result": {
                "protocolVersion": PROTOCOL_VERSION,
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "e2e-demo", "version": "0.1.0"}}})
        elif method in ("notifications/initialized", "initialized"):
            continue
        elif method == "tools/list":
            send({"jsonrpc": "2.0", "id": rid, "result": {"tools": [{
                "name": "add",
                "description": "Add two integers",
                "inputSchema": {"type": "object",
                                "properties": {"a": {"type": "integer"},
                                               "b": {"type": "integer"}},
                                "required": ["a", "b"]}}]}})
        elif method == "tools/call":
            params = req.get("params") or {}
            args = params.get("arguments") or {}
            if params.get("name") != "add":
                send({"jsonrpc": "2.0", "id": rid,
                      "error": {"code": -32602, "message": "unknown tool"}})
                continue
            try:
                total = int(args["a"]) + int(args["b"])
            except Exception:
                send({"jsonrpc": "2.0", "id": rid,
                      "error": {"code": -32602, "message": "a and b must be integers"}})
                continue
            send({"jsonrpc": "2.0", "id": rid, "result": {
                "content": [{"type": "text", "text": str(total)}],
                "isError": False}})
        elif method == "ping":
            send({"jsonrpc": "2.0", "id": rid, "result": {}})
        elif rid is not None:
            send({"jsonrpc": "2.0", "id": rid,
                  "error": {"code": -32601, "message": f"method not found: {method}"}})


if __name__ == "__main__":
    try:
        main()
    except (KeyboardInterrupt, BrokenPipeError):
        pass
