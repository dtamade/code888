#!/usr/bin/env python3
"""MCP crash fixture: handshake/list OK, then hard-exit on tools/call.

Used by R182 to verify a product contains a crashed MCP server instead of
hanging or crashing the agent. The tool is named ``crash`` and ignores args.
"""
import json
import os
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
                "serverInfo": {"name": "crash-fixture", "version": "0.1.0"}}})
        elif method in ("notifications/initialized", "initialized"):
            continue
        elif method == "tools/list":
            send({"jsonrpc": "2.0", "id": rid, "result": {"tools": [{
                "name": "crash",
                "description": "Crash the MCP server immediately",
                "inputSchema": {"type": "object", "properties": {}}}]}})
        elif method == "tools/call":
            # Hard exit: no JSON-RPC error, no stdout flush. This is the
            # failure a client must contain (process death mid-call).
            os._exit(7)
        elif method == "ping":
            send({"jsonrpc": "2.0", "id": rid, "result": {}})
        elif rid is not None:
            send({"jsonrpc": "2.0", "id": rid,
                  "error": {"code": -32601, "message": f"method not found: {method}"}})


if __name__ == "__main__":
    main()
