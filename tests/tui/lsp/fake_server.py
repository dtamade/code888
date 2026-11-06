#!/usr/bin/env python3
"""T6.0 deterministic fake LSP server (stdlib only).

Modes (card T6.0):
  ok        initialize/shutdown/exit + hover + publishDiagnostics
  timeout   accept initialize, never respond
  crash     exit non-zero on initialize (stderr marker)
  bad-json  reply with a malformed JSON body (correct Content-Length)
  slow      reply after --delay-ms (default 300)
  huge      reply with a >1 MiB valid result body

The server speaks LSP stdio framing (Content-Length: N\\r\\n\\r\\n<body>).
`--selftest` spawns one child per mode and validates the expected shape, so
the whole fixture is scriptable in one command without any Pascal client:

    python3 tests/tui/lsp/fake_server.py --selftest

Exit codes: 0 all modes passed; 1 assertion failure; 3 crash mode child.
"""

import json
import os
import select
import subprocess
import sys
import time

MODES = ("ok", "timeout", "crash", "bad-json", "slow", "huge", "bad-header")
CRASH_EXIT = 3
SERVER_NAME = "code888-fake-lsp"


def read_message(stream):
    """Read one LSP frame; return parsed JSON or None on EOF."""
    length = 0
    while True:
        line = stream.readline()
        if not line:
            return None
        if line in (b"\r\n", b"\n"):
            break
        text = line.decode("ascii", "replace").strip()
        if text.lower().startswith("content-length:"):
            length = int(text.split(":", 1)[1].strip())
    if length <= 0:
        return None
    body = stream.read(length)
    if body is None or len(body) != length:
        return None
    try:
        return json.loads(body.decode("utf-8"))
    except ValueError:
        return {"__malformed__": body}


def write_frame(stream, payload):
    """Write a JSON-RPC payload as one LSP frame."""
    if isinstance(payload, (bytes, bytearray)):
        body = bytes(payload)
    else:
        body = json.dumps(payload, ensure_ascii=True).encode("utf-8")
    stream.write(b"Content-Length: %d\r\n\r\n" % len(body))
    stream.write(body)
    stream.flush()


def send_result(stream, req_id, result):
    write_frame(stream, {"jsonrpc": "2.0", "id": req_id, "result": result})


def ok_capabilities():
    return {
        "textDocumentSync": {"openClose": True, "change": 2},
        "hoverProvider": True,
        "completionProvider": {"triggerCharacters": [".", ":"]},
        "definitionProvider": True,
        "referencesProvider": True,
        "renameProvider": True,
        "codeActionProvider": True,
        "documentFormattingProvider": True,
        "semanticTokensProvider": {"full": True},
        "inlayHintProvider": True,
        "diagnosticProvider": {
            "interFileDependencies": True,
            "workspaceDiagnostics": False,
        },
    }


def serve(mode, delay_ms, log_path):
    stdin = sys.stdin.buffer
    stdout = sys.stdout.buffer
    log = open(log_path, "a", encoding="utf-8") if log_path else None
    try:
        if mode == "bad-header":
            # Keep the process alive after the malformed header so the client
            # cannot rely on EOF to escape; it must reject the header itself.
            stdout.write(b"Content-Length: nope\r\n\r\n{}")
            stdout.flush()
            while True:
                if not stdin.read(4096):
                    return 0
        while True:
            msg = read_message(stdin)
            if msg is None:
                return 0
            if log is not None:
                log.write(json.dumps(msg, ensure_ascii=True) + "\n")
                log.flush()
            method = msg.get("method")
            req_id = msg.get("id")
            is_request = req_id is not None

            if method == "exit":
                return 0
            if mode == "timeout":
                # Accept anything, never answer; keep reading until EOF.
                continue
            if mode == "crash":
                if method == "initialize":
                    sys.stderr.write("boom: fake crash\n")
                    sys.stderr.flush()
                    return CRASH_EXIT
                continue
            if method == "initialize":
                if mode == "bad-json":
                    stdout.write(b"Content-Length: 16\r\n\r\n{not json.......")
                    stdout.flush()
                    continue
                if mode == "slow":
                    time.sleep(max(0, delay_ms) / 1000.0)
                result = {"capabilities": ok_capabilities(),
                          "serverInfo": {"name": SERVER_NAME, "version": "1.0"}}
                if mode == "huge":
                    result["data"] = "x" * (2 * 1024 * 1024)
                if is_request:
                    send_result(stdout, req_id, result)
                continue
            if method == "shutdown":
                if is_request:
                    send_result(stdout, req_id, None)
                continue
            if method == "initialized":
                continue
            if method == "textDocument/didOpen":
                uri = (msg.get("params") or {}).get("textDocument", {}).get("uri", "")
                write_frame(stdout, {
                    "jsonrpc": "2.0",
                    "method": "textDocument/publishDiagnostics",
                    "params": {
                        "uri": uri,
                        "diagnostics": [{
                            "range": {"start": {"line": 0, "character": 0},
                                      "end": {"line": 0, "character": 1}},
                            "severity": 2,
                            "source": SERVER_NAME,
                            "message": "fake diagnostic",
                        }],
                    },
                })
                continue
            if method == "textDocument/hover" and is_request:
                send_result(stdout, req_id, {
                    "contents": {"kind": "plaintext", "value": "fake hover"}
                })
                continue
            if is_request:
                write_frame(stdout, {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32601, "message": "method not found"},
                })
    finally:
        if log is not None:
            log.close()


def frame_bytes(payload):
    body = json.dumps(payload, ensure_ascii=True).encode("utf-8")
    return b"Content-Length: %d\r\n\r\n" % len(body) + body


def read_frame_or_none(stream, timeout_s):
    ready, _, _ = select.select([stream], [], [], timeout_s)
    if not ready:
        return None
    length = 0
    while True:
        line = stream.readline()
        if not line:
            return b""
        if line in (b"\r\n", b"\n"):
            break
        text = line.decode("ascii", "replace").strip()
        if text.lower().startswith("content-length:"):
            length = int(text.split(":", 1)[1].strip())
    return stream.read(length)


def spawn(mode, delay_ms=None, log_path=None):
    cmd = [sys.executable, os.path.abspath(__file__), "--mode", mode]
    if delay_ms is not None:
        cmd += ["--delay-ms", str(delay_ms)]
    if log_path:
        cmd += ["--log", log_path]
    return subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE)


def initialize_frame(req_id=1):
    return frame_bytes({
        "jsonrpc": "2.0",
        "id": req_id,
        "method": "initialize",
        "params": {"processId": None, "rootUri": None, "capabilities": {}},
    })


def selftest():
    failures = []

    def check(name, cond, detail=""):
        if cond:
            print("PASS " + name)
        else:
            failures.append(name)
            print("FAIL " + name + (": " + detail if detail else ""))

    # ok: startup <= 500ms, capabilities, diagnostics notification, clean exit
    p = spawn("ok")
    t0 = time.monotonic()
    p.stdin.write(initialize_frame())
    p.stdin.flush()
    body = read_frame_or_none(p.stdout, 2.0)
    elapsed = time.monotonic() - t0
    check("ok-startup<=500ms", body is not None and elapsed <= 0.5,
          "elapsed=%.3fs" % elapsed)
    parsed = None
    if body:
        try:
            parsed = json.loads(body.decode("utf-8"))
        except ValueError:
            parsed = None
    check("ok-initialize-id", bool(parsed) and parsed.get("id") == 1)
    caps = (parsed or {}).get("result", {}).get("capabilities", {})
    check("ok-capabilities", bool(caps.get("hoverProvider")) and
          bool(caps.get("completionProvider")))
    p.stdin.write(frame_bytes({
        "jsonrpc": "2.0", "method": "textDocument/didOpen",
        "params": {"textDocument": {"uri": "file:///t.txt", "languageId": "text",
                                     "version": 1, "text": "x"}},
    }))
    p.stdin.flush()
    note_body = read_frame_or_none(p.stdout, 2.0)
    note = None
    if note_body:
        try:
            note = json.loads(note_body.decode("utf-8"))
        except ValueError:
            note = None
    check("ok-diagnostics-notification",
          bool(note) and note.get("method") == "textDocument/publishDiagnostics")
    p.stdin.write(frame_bytes({"jsonrpc": "2.0", "id": 2, "method": "shutdown"}))
    p.stdin.flush()
    read_frame_or_none(p.stdout, 2.0)
    p.stdin.write(frame_bytes({"jsonrpc": "2.0", "method": "exit"}))
    p.stdin.flush()
    rc = p.wait(timeout=2.0)
    check("ok-clean-exit", rc == 0, "rc=%s" % rc)

    # timeout: no bytes within 300ms
    p = spawn("timeout")
    p.stdin.write(initialize_frame())
    p.stdin.flush()
    body = read_frame_or_none(p.stdout, 0.3)
    check("timeout-silent", body is None)
    p.kill()
    p.wait(timeout=2.0)

    # crash: non-zero and stderr marker
    p = spawn("crash")
    p.stdin.write(initialize_frame())
    p.stdin.flush()
    try:
        rc = p.wait(timeout=2.0)
    except subprocess.TimeoutExpired:
        p.kill()
        rc = None
    err = p.stderr.read().decode("utf-8", "replace")
    check("crash-exit", rc == CRASH_EXIT, "rc=%s" % rc)
    check("crash-stderr", "boom" in err, err.strip())

    # bad-json: one frame, invalid JSON body
    p = spawn("bad-json")
    p.stdin.write(initialize_frame())
    p.stdin.flush()
    body = read_frame_or_none(p.stdout, 2.0)
    bad = True
    if body:
        try:
            json.loads(body.decode("utf-8"))
            bad = False
        except ValueError:
            bad = True
    check("bad-json-invalid", body is not None and bad)
    p.kill()
    p.wait(timeout=2.0)

    # bad-header: malformed Content-Length must be visible immediately
    p = spawn("bad-header")
    line = p.stdout.readline()
    check("bad-header-invalid", b"Content-Length: nope" in line, repr(line))
    p.kill()
    p.wait(timeout=2.0)

    # slow: response after the delay
    p = spawn("slow", delay_ms=200)
    t0 = time.monotonic()
    p.stdin.write(initialize_frame())
    p.stdin.flush()
    body = read_frame_or_none(p.stdout, 2.0)
    elapsed = time.monotonic() - t0
    check("slow-delayed", body is not None and elapsed >= 0.18,
          "elapsed=%.3fs" % elapsed)
    p.kill()
    p.wait(timeout=2.0)

    # huge: >1 MiB valid body
    p = spawn("huge")
    p.stdin.write(initialize_frame())
    p.stdin.flush()
    body = read_frame_or_none(p.stdout, 5.0)
    huge_ok = False
    if body:
        try:
            parsed = json.loads(body.decode("utf-8"))
            huge_ok = len(body) > 1024 * 1024 and isinstance(
                parsed.get("result", {}).get("data"), str)
        except ValueError:
            huge_ok = False
    check("huge-body>1MiB", huge_ok)
    p.kill()
    p.wait(timeout=2.0)

    if failures:
        print("SELFTEST FAILED: " + ",".join(failures))
        return 1
    print("SELFTEST PASS (%d modes)" % len(MODES))
    return 0


def main():
    mode = "ok"
    delay_ms = 300
    log_path = None
    args = sys.argv[1:]
    i = 0
    while i < len(args):
        if args[i] == "--mode" and i + 1 < len(args):
            mode = args[i + 1]
            i += 2
        elif args[i] == "--delay-ms" and i + 1 < len(args):
            delay_ms = int(args[i + 1])
            i += 2
        elif args[i] == "--log" and i + 1 < len(args):
            log_path = args[i + 1]
            i += 2
        elif args[i] == "--selftest":
            return selftest()
        else:
            sys.stderr.write("unknown argument: %s\n" % args[i])
            return 2
    if mode not in MODES:
        sys.stderr.write("unknown mode: %s\n" % mode)
        return 2
    return serve(mode, delay_ms, log_path)


if __name__ == "__main__":
    sys.exit(main())
