#!/usr/bin/env python3
"""Deterministic stdio MCP server used by T-24 end-to-end tests.

Protocol: JSON-RPC 2.0 over one JSON object per line on stdin/stdout.
Implemented methods: initialize, notifications/initialized, ping,
tools/list, tools/call.

Modes (``--mode`` or ``MCP_FAKE_MODE``):
  normal       full service (default)
  crash-now    exit before reading any request
  crash-list   answer initialize, then exit on tools/list
  bad-list     answer initialize, then violate the protocol on tools/list
               (result.tools is a string, not an array)
  bad-schema   tools/list entry has a non-object inputSchema (protocol violation)
  no-schema    tools/list entry omits inputSchema entirely (legal: no constraint)
  schema-object tools/list entry carries a valid object inputSchema
  crash-call   answer initialize + tools/list, then exit on tools/call
  malformed    answer initialize with a non-JSON line
  hang         never answer any request (reader exits on EOF)

Extra knobs:
  --delay-ms N       sleep N ms before every response
  --require-env K=V  exit 3 at startup unless environment matches K=V
  --log PATH         append one JSON line per request (argv/env assertions)
"""

from __future__ import annotations

import json
import os
import sys
import time
from typing import Any


TOOLS = [
    {
        "name": "echo",
        "description": "Echo the provided text",
        "inputSchema": {
            "type": "object",
            "properties": {"text": {"type": "string"}},
            "required": ["text"],
            "additionalProperties": False,
        },
    },
    {
        "name": "add",
        "description": "Add two numbers",
        "inputSchema": {
            "type": "object",
            "properties": {
                "a": {"type": "number"},
                "b": {"type": "number"},
            },
            "required": ["a", "b"],
            "additionalProperties": False,
        },
    },
    {
        "name": "boom",
        "description": "Always answers isError=true",
        "inputSchema": {"type": "object", "properties": {}},
    },
]


def _parse_args(argv: list[str]) -> dict[str, Any]:
    opts: dict[str, Any] = {
        "mode": os.environ.get("MCP_FAKE_MODE", "normal"),
        "delay_ms": int(os.environ.get("MCP_FAKE_DELAY_MS", "0") or "0"),
        "require_env": "",
        "log": "",
    }
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--mode" and i + 1 < len(argv):
            opts["mode"] = argv[i + 1]
            i += 2
        elif a == "--delay-ms" and i + 1 < len(argv):
            opts["delay_ms"] = int(argv[i + 1])
            i += 2
        elif a == "--require-env" and i + 1 < len(argv):
            opts["require_env"] = argv[i + 1]
            i += 2
        elif a == "--log" and i + 1 < len(argv):
            opts["log"] = argv[i + 1]
            i += 2
        else:
            i += 1
    return opts


def _log(opts: dict[str, Any], req: Any) -> None:
    if not opts["log"]:
        return
    try:
        with open(opts["log"], "a", encoding="utf-8") as fh:
            fh.write(json.dumps(req, ensure_ascii=False) + "\n")
    except OSError:
        pass


def _respond(payload: dict[str, Any]) -> None:
    sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def _result(req_id: Any, result: Any) -> None:
    _respond({"jsonrpc": "2.0", "id": req_id, "result": result})


def _error(req_id: Any, code: int, message: str) -> None:
    _respond(
        {
            "jsonrpc": "2.0",
            "id": req_id,
            "error": {"code": code, "message": message},
        }
    )


def _note_item(text: str) -> dict[str, Any]:
    return {"type": "text", "text": text}


def _call_tool(name: str, args: dict[str, Any]) -> dict[str, Any]:
    if name == "echo":
        text = args.get("text", "")
        return {"content": [_note_item(str(text))], "isError": False}
    if name == "add":
        try:
            total = float(args.get("a", 0)) + float(args.get("b", 0))
        except (TypeError, ValueError):
            return {"content": [_note_item("add: numeric a/b required")], "isError": True}
        if total == int(total):
            text = str(int(total))
        else:
            text = repr(total)
        return {"content": [_note_item(text)], "isError": False}
    if name == "boom":
        return {"content": [_note_item("boom: deliberate failure")], "isError": True}
    return {"content": [_note_item("unknown tool: " + name)], "isError": True}


def main(argv: list[str]) -> int:
    opts = _parse_args(argv)
    if opts["require_env"]:
        key, _, want = opts["require_env"].partition("=")
        if os.environ.get(key, "") != want:
            sys.stderr.write("fake mcp: required env mismatch\n")
            return 3
    mode = opts["mode"]
    if mode == "crash-now":
        return 7
    delay_s = max(0, opts["delay_ms"]) / 1000.0

    saw_list = False
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except json.JSONDecodeError:
            _respond(
                {
                    "jsonrpc": "2.0",
                    "id": None,
                    "error": {"code": -32700, "message": "parse error"},
                }
            )
            continue
        _log(opts, req)
        method = req.get("method", "")
        req_id = req.get("id", None)
        if req_id is None:
            # Notification (notifications/initialized): no response.
            continue
        if delay_s:
            time.sleep(delay_s)
        if mode == "hang":
            continue
        if method == "initialize":
            if mode == "malformed":
                sys.stdout.write("this is not json\n")
                sys.stdout.flush()
                continue
            _result(
                req_id,
                {
                    "protocolVersion": "2024-11-05",
                    "capabilities": {"tools": {"listChanged": False}},
                    "serverInfo": {"name": "fake", "version": "1.0"},
                },
            )
        elif method == "ping":
            _result(req_id, {})
        elif method == "tools/list":
            if mode == "crash-list":
                return 8
            if mode == "bad-list":
                # Protocol violation: MCP requires result.tools to be an array.
                _result(req_id, {"tools": "not-an-array"})
                continue
            if mode == "bad-schema":
                # Protocol violation: inputSchema, when present, must be an object.
                _result(req_id, {"tools": [{
                    "name": "echo",
                    "description": "bad schema tool",
                    "inputSchema": "not-an-object",
                }]})
                continue
            if mode == "no-schema":
                # Legal: absent inputSchema means "no constraint".
                _result(req_id, {"tools": [{"name": "ping", "description": "no schema field"}]})
                continue
            if mode == "schema-object":
                _result(req_id, {"tools": [{
                    "name": "typed",
                    "description": "typed tool",
                    "inputSchema": {
                        "type": "object",
                        "properties": {"msg": {"type": "string"}},
                        "required": ["msg"],
                    },
                }]})
                continue
            saw_list = True
            _result(req_id, {"tools": TOOLS})
        elif method == "tools/call":
            params = req.get("params", {}) or {}
            name = params.get("name", "")
            args = params.get("arguments", {}) or {}
            if mode == "crash-call":
                return 9
            if not isinstance(args, dict):
                _error(req_id, -32602, "arguments must be an object")
                continue
            _result(req_id, _call_tool(name, args))
        else:
            _error(req_id, -32601, "method not found: " + method)
    _ = saw_list
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
