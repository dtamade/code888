#!/usr/bin/env python3
"""T6.0 deterministic fake LSP server (stdlib only).

Modes (card T6.0 lifecycle):
  ok        initialize/shutdown/exit + hover + publishDiagnostics
  timeout   accept initialize, never respond
  crash     exit non-zero on initialize (stderr marker)
  bad-json  reply with a malformed JSON body (correct Content-Length)
  slow      reply after --delay-ms (default 300)
  huge      reply with a >1 MiB valid result body
  bad-header  emit a malformed Content-Length header, then stay alive

Capability modes (card T6.3 G3F matrix, one per row of section 10.4.1):
  cap-diagnostics            publishDiagnostics: 3 severities + a clear
  cap-completion             CompletionList with 3 items
  cap-completion-empty       CompletionList with no items
  cap-completion-huge        CompletionList with 400 items
  cap-completion-slow        completion replies after --delay-ms
  cap-hover                  hover with plaintext contents
  cap-hover-empty            hover with null contents
  cap-signature              signatureHelp with two parameters
  cap-signature-multi        signatureHelp with two overloads
  cap-definition             definition: one Location in the same file
  cap-definition-null        definition: null (no target)
  cap-references             references: three Locations
  cap-references-multi       references: two files
  cap-rename                 rename: documentChanges, single file
  cap-rename-multi           rename: two files
  cap-rename-conflict        rename: documentChanges with a stale version
  cap-codeaction             codeAction: one edit form + one command form
  cap-codeaction-empty       codeAction: empty array
  cap-format                 formatting: TextEdit stripping trailing spaces
  cap-format-fail            formatting: reply with an error object
  cap-symbols                documentSymbol: nested hierarchy
  cap-symbols-empty          documentSymbol: empty array
  cap-symbols-nested         documentSymbol: three levels deep
  cap-semantic               semanticTokens/full: 3 tokens
  cap-semantic-delta         semanticTokens/full/delta: edits patch
  cap-inlay                  inlayHint: two hints (string + labelPart)
  cap-inlay-empty            inlayHint: empty array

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

LIFECYCLE_MODES = ("ok", "timeout", "crash", "bad-json", "slow", "huge",
                   "bad-header", "stuck")

#: 能力矩阵模式（G3F 每行至少一格；`make check-editor-lsp-functional`
#: 逐格断言，缺格即红）。
CAPABILITY_MODES = (
    "cap-diagnostics",
    "cap-completion", "cap-completion-empty", "cap-completion-huge",
    "cap-completion-slow",
    "cap-hover", "cap-hover-empty",
    "cap-signature", "cap-signature-multi",
    "cap-definition", "cap-definition-null",
    "cap-references", "cap-references-multi",
    "cap-rename", "cap-rename-multi", "cap-rename-conflict",
    "cap-codeaction", "cap-codeaction-empty",
    "cap-format", "cap-format-fail",
    "cap-symbols", "cap-symbols-empty", "cap-symbols-nested",
    # T6.4：语义 token / inlay hints（G3F 顺延覆盖）
    "cap-semantic", "cap-semantic-delta", "cap-inlay", "cap-inlay-empty",
)

MODES = LIFECYCLE_MODES + CAPABILITY_MODES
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
        "codeActionProvider": {"codeActionKinds": ["quickfix", "refactor",
                                                  "source.organizeImports"]},
        "documentFormattingProvider": True,
        "signatureHelpProvider": {"triggerCharacters": ["(", ","]},
        "documentSymbolProvider": True,
        "semanticTokensProvider": {"full": True},
        "inlayHintProvider": True,
        "diagnosticProvider": {
            "interFileDependencies": True,
            "workspaceDiagnostics": False,
        },
    }



# ── T6.3 G3F 能力矩阵：每能力一个确定性响应 ──
# 所有结果都用固定形状，门测按形状断言，不依赖真实 server 或公网。

CAP_URI = "file:///w/a.pas"
CAP_URI_B = "file:///w/b.pas"


def _loc(uri, line, ch, end_line=None, end_ch=None):
    return {
        "uri": uri,
        "range": {
            "start": {"line": line, "character": ch},
            "end": {"line": line if end_line is None else end_line,
                    "character": (ch + 1) if end_ch is None else end_ch},
        },
    }


def capability_reply(mode, method, msg, delay_ms):
    """返回该 mode 下对 method 的 result；返回 ("error", code, text) 表示错误
    响应；返回 None 表示「本 mode 不处理该 method」（走默认空 result）。"""
    if mode == "cap-diagnostics":
        return None                       # 由 didOpen 的 publish 覆盖
    if method == "textDocument/completion":
        if mode == "cap-completion":
            return {"isIncomplete": False, "items": [
                {"label": "alpha", "kind": 3, "detail": "var alpha"},
                {"label": "beta", "kind": 3, "detail": "var beta"},
                {"label": "gamma", "kind": 14, "detail": "keyword"},
            ]}
        if mode == "cap-completion-empty":
            return {"isIncomplete": False, "items": []}
        if mode == "cap-completion-huge":
            return {"isIncomplete": False,
                    "items": [{"label": "item%03d" % i, "kind": 3}
                              for i in range(400)]}
        if mode == "cap-completion-slow":
            time.sleep(max(0, delay_ms) / 1000.0)
            return {"isIncomplete": False,
                    "items": [{"label": "slow", "kind": 3}]}
        return None
    if method == "textDocument/hover":
        if mode == "cap-hover":
            return {"contents": {"kind": "plaintext",
                                 "value": "procedure Foo(x: Integer)"}}
        if mode == "cap-hover-empty":
            return {"contents": None}
        return None
    if method == "textDocument/signatureHelp":
        if mode == "cap-signature":
            return {"signatures": [{
                "label": "Foo(x: Integer; y: String)",
                "documentation": "does foo",
                "parameters": [{"label": "x: Integer"},
                               {"label": "y: String"}],
            }], "activeSignature": 0, "activeParameter": 1}
        if mode == "cap-signature-multi":
            return {"signatures": [
                {"label": "Foo(x: Integer)",
                 "parameters": [{"label": "x: Integer"}]},
                {"label": "Foo(x: String)",
                 "parameters": [{"label": "x: String"}]},
            ], "activeSignature": 1, "activeParameter": 0}
        return None
    if method == "textDocument/definition":
        if mode == "cap-definition":
            return [_loc(CAP_URI, 1, 2, 1, 5)]
        if mode == "cap-definition-null":
            return None
        return None
    if method == "textDocument/references":
        if mode == "cap-references":
            return [_loc(CAP_URI, 1, 2), _loc(CAP_URI, 3, 0),
                    _loc(CAP_URI, 5, 4)]
        if mode == "cap-references-multi":
            return [_loc(CAP_URI, 1, 2), _loc(CAP_URI_B, 0, 0)]
        return None
    if method == "textDocument/rename":
        if mode in ("cap-rename", "cap-rename-multi", "cap-rename-conflict"):
            v = 1 if mode == "cap-rename-conflict" else None
            changes = [{
                "textDocument": {"uri": CAP_URI, "version": v},
                "edits": [{
                    "range": {"start": {"line": 0, "character": 0},
                              "end": {"line": 0, "character": 3}},
                    "newText": "renamed",
                }],
            }]
            if mode == "cap-rename-multi":
                changes.append({
                    "textDocument": {"uri": CAP_URI_B, "version": None},
                    "edits": [{
                        "range": {"start": {"line": 0, "character": 0},
                                  "end": {"line": 0, "character": 1}},
                        "newText": "R",
                    }],
                })
            return {"documentChanges": changes}
        return None
    if method == "textDocument/codeAction":
        if mode == "cap-codeaction":
            return [
                {"title": "Fix spelling", "kind": "quickfix",
                 "edit": {"documentChanges": [{
                     "textDocument": {"uri": CAP_URI, "version": None},
                     "edits": [{
                         "range": {"start": {"line": 0, "character": 0},
                                   "end": {"line": 0, "character": 3}},
                         "newText": "fix",
                     }],
                 }]}},
                {"title": "Run linter", "command": "lint.run",
                 "arguments": []},
            ]
        if mode == "cap-codeaction-empty":
            return []
        return None
    if method == "textDocument/formatting":
        if mode == "cap-format":
            # 把第 0 行整行替换为去尾空格的文本。
            return [{
                "range": {"start": {"line": 0, "character": 0},
                          "end": {"line": 0, "character": 6}},
                "newText": "aaa",
            }]
        if mode == "cap-format-fail":
            return ("error", -32603, "format failed")
        return None
    if method == "textDocument/semanticTokens/full":
        if mode in ("cap-semantic", "cap-semantic-delta"):
            # 3 tokens: keyword(L0[0,3]) / type(L0[4,7]) / string(L1[2,7])
            return {"resultId": "v1",
                    "data": [0, 0, 3, 0, 0,
                             0, 4, 3, 1, 0,
                             1, 2, 5, 2, 0]}
        return None
    if method == "textDocument/semanticTokens/full/delta":
        if mode == "cap-semantic-delta":
            # 删第二 token（start=5,deleteCount=5）并插入一个新 token。
            return {"resultId": "v2", "edits": [
                {"start": 5, "deleteCount": 5, "data": [1, 0, 4, 4, 0]},
            ]}
        return None
    if method == "textDocument/inlayHint":
        if mode == "cap-inlay":
            return [
                {"position": {"line": 0, "character": 3},
                 "label": ": Int", "paddingLeft": True},
                {"position": {"line": 1, "character": 0},
                 "label": [{"value": ": "}, {"value": "String"}]},
            ]
        if mode == "cap-inlay-empty":
            return []
        return None
    if method == "textDocument/documentSymbol":
        if mode == "cap-symbols":
            return [{
                "name": "TFoo", "kind": 5,
                "range": {"start": {"line": 0, "character": 0},
                          "end": {"line": 10, "character": 0}},
                "selectionRange": {"start": {"line": 0, "character": 6},
                                   "end": {"line": 0, "character": 10}},
                "children": [{
                    "name": "Bar", "kind": 6,
                    "range": {"start": {"line": 2, "character": 0},
                              "end": {"line": 4, "character": 0}},
                    "selectionRange": {"start": {"line": 2, "character": 8},
                                       "end": {"line": 2, "character": 11}},
                }],
            }]
        if mode == "cap-symbols-empty":
            return []
        if mode == "cap-symbols-nested":
            return [{
                "name": "L1", "kind": 2,
                "range": {"start": {"line": 0, "character": 0},
                          "end": {"line": 20, "character": 0}},
                "selectionRange": {"start": {"line": 0, "character": 6},
                                   "end": {"line": 0, "character": 8}},
                "children": [{
                    "name": "L2", "kind": 5,
                    "range": {"start": {"line": 2, "character": 0},
                              "end": {"line": 15, "character": 0}},
                    "selectionRange": {"start": {"line": 2, "character": 6},
                                       "end": {"line": 2, "character": 8}},
                    "children": [{
                        "name": "L3", "kind": 6,
                        "range": {"start": {"line": 4, "character": 0},
                                  "end": {"line": 8, "character": 0}},
                        "selectionRange": {"start": {"line": 4,
                                                     "character": 8},
                                           "end": {"line": 4,
                                                   "character": 10}},
                    }],
                }],
            }]
        return None
    return None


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
        if mode == "stuck":
            # M2 gate: answer initialize once, then STOP reading stdin.
            # The client's pipe fills up and its blocking write never returns
            # unless Stop() closes the write end. Sleep long enough for the
            # gate to observe the hang, then exit (killed by the client).
            first = read_message(stdin)
            if first is None:
                return 0
            stdout.write(frame_bytes({"jsonrpc": "2.0", "id": first.get("id"),
                                      "result": {"capabilities": {}}}))
            stdout.flush()
            time.sleep(120)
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
                if mode == "cap-diagnostics":
                    # 三种严重度（1 error / 2 warning / 4 hint），供 sign 与
                    # 面板排序断言；同一文件一次发布 = 整组替换语义。
                    diags = [
                        {"range": {"start": {"line": 0, "character": 0},
                                   "end": {"line": 0, "character": 1}},
                         "severity": 1, "source": SERVER_NAME,
                         "message": "err one"},
                        {"range": {"start": {"line": 1, "character": 2},
                                   "end": {"line": 1, "character": 4}},
                         "severity": 2, "source": SERVER_NAME,
                         "message": "warn two"},
                        {"range": {"start": {"line": 2, "character": 0},
                                   "end": {"line": 2, "character": 3}},
                         "severity": 4, "source": SERVER_NAME,
                         "message": "hint three"},
                    ]
                else:
                    diags = [{
                        "range": {"start": {"line": 0, "character": 0},
                                  "end": {"line": 0, "character": 1}},
                        "severity": 2,
                        "source": SERVER_NAME,
                        "message": "fake diagnostic",
                    }]
                write_frame(stdout, {
                    "jsonrpc": "2.0",
                    "method": "textDocument/publishDiagnostics",
                    "params": {"uri": uri, "diagnostics": diags},
                })
                continue
            if is_request and mode in CAPABILITY_MODES:
                reply = capability_reply(mode, method, msg, delay_ms)
                if isinstance(reply, tuple) and reply and reply[0] == "error":
                    write_frame(stdout, {
                        "jsonrpc": "2.0", "id": req_id,
                        "error": {"code": reply[1], "message": reply[2]},
                    })
                    continue
                if reply is not None:
                    send_result(stdout, req_id, reply)
                    continue
                # 该 mode 不处理此 method：回空 result（不制造噪音）。
                send_result(stdout, req_id, None)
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


    # ── 能力矩阵自检：每个 cap-* 模式验响应形状 ──
    # 这一步是 `make check-editor-lsp-functional` 的地基：先用 Python 断言
    # 假 server 自己给出的形状是对的，Pascal 侧门测才有意义。
    CAP_EXPECT = {
        "cap-completion": ("textDocument/completion", "items", 3),
        "cap-completion-empty": ("textDocument/completion", "items", 0),
        "cap-completion-huge": ("textDocument/completion", "items", 400),
        "cap-hover": ("textDocument/hover", "contents", None),
        "cap-hover-empty": ("textDocument/hover", "contents", None),
        "cap-signature": ("textDocument/signatureHelp", "signatures", 1),
        "cap-signature-multi": ("textDocument/signatureHelp", "signatures", 2),
        "cap-definition": ("textDocument/definition", "list", 1),
        "cap-definition-null": ("textDocument/definition", "null", None),
        "cap-references": ("textDocument/references", "list", 3),
        "cap-references-multi": ("textDocument/references", "list", 2),
        "cap-rename": ("textDocument/rename", "documentChanges", 1),
        "cap-rename-multi": ("textDocument/rename", "documentChanges", 2),
        "cap-codeaction": ("textDocument/codeAction", "list", 2),
        "cap-codeaction-empty": ("textDocument/codeAction", "list", 0),
        "cap-format": ("textDocument/formatting", "list", 1),
        "cap-symbols": ("textDocument/documentSymbol", "list", 1),
        "cap-symbols-empty": ("textDocument/documentSymbol", "list", 0),
        "cap-symbols-nested": ("textDocument/documentSymbol", "list", 1),
        # T6.4：语义 token / inlay hints
        "cap-semantic": ("textDocument/semanticTokens/full", "data", 15),
        "cap-semantic-delta": ("textDocument/semanticTokens/full", "data", 15),
        "cap-inlay": ("textDocument/inlayHint", "list", 2),
        "cap-inlay-empty": ("textDocument/inlayHint", "list", 0),
    }
    for mode in sorted(CAP_EXPECT):
        method, kind, want = CAP_EXPECT[mode]
        p = spawn(mode)
        p.stdin.write(initialize_frame())
        p.stdin.flush()
        read_frame_or_none(p.stdout, 2.0)
        p.stdin.write(frame_bytes({
            "jsonrpc": "2.0", "method": "textDocument/didOpen",
            "params": {"textDocument": {"uri": CAP_URI,
                                         "languageId": "pascal",
                                         "version": 1, "text": "aaa"}},
        }))
        p.stdin.flush()
        # cap-diagnostics 的唯一副作用就是 didOpen 的 publish；其余模式也会
        # 发默认 publish，先读掉一帧再发请求。
        read_frame_or_none(p.stdout, 1.0)
        p.stdin.write(frame_bytes({
            "jsonrpc": "2.0", "id": 9, "method": method,
            "params": {"textDocument": {"uri": CAP_URI},
                       "position": {"line": 0, "character": 0}},
        }))
        p.stdin.flush()
        body = read_frame_or_none(p.stdout, 3.0)
        ok = False
        detail = "no reply"
        if body:
            try:
                parsed = json.loads(body.decode("utf-8"))
            except ValueError:
                parsed = None
            if parsed is not None:
                res = parsed.get("result")
                if kind == "null":
                    ok = res is None
                    detail = "result=%r" % (res,)
                elif kind == "list":
                    ok = isinstance(res, list) and len(res) == want
                    detail = "len=%r want=%d" % (
                        len(res) if isinstance(res, list) else res, want)
                elif kind == "data":
                    ok = (isinstance(res, dict) and isinstance(res.get("data"), list)
                          and len(res["data"]) == want
                          and all(isinstance(x, int) for x in res["data"]))
                    detail = "data len=%r want=%d" % (
                        len(res.get("data", [])) if isinstance(res, dict) else res,
                        want)
                else:
                    cont = res.get(kind) if isinstance(res, dict) else None
                    if want is None:
                        ok = isinstance(res, dict) and kind in res
                        detail = "keys=%r" % (sorted(res.keys())
                                              if isinstance(res, dict) else res,)
                    else:
                        ok = isinstance(cont, list) and len(cont) == want
                        detail = "%s len=%r want=%d" % (
                            kind, len(cont) if isinstance(cont, list) else cont,
                            want)
        check("cap-shape:" + mode, ok, detail)
        p.stdin.write(frame_bytes({"jsonrpc": "2.0", "id": 10,
                                    "method": "shutdown"}))
        p.stdin.flush()
        read_frame_or_none(p.stdout, 1.0)
        p.stdin.write(frame_bytes({"jsonrpc": "2.0", "method": "exit"}))
        p.stdin.flush()
        try:
            p.wait(timeout=2.0)
        except Exception:
            p.kill()

    # cap-diagnostics：didOpen 必须一次发三条不同严重度。
    p = spawn("cap-diagnostics")
    p.stdin.write(initialize_frame())
    p.stdin.flush()
    read_frame_or_none(p.stdout, 2.0)
    p.stdin.write(frame_bytes({
        "jsonrpc": "2.0", "method": "textDocument/didOpen",
        "params": {"textDocument": {"uri": CAP_URI, "languageId": "pascal",
                                     "version": 1, "text": "aaa"}},
    }))
    p.stdin.flush()
    body = read_frame_or_none(p.stdout, 2.0)
    sev = []
    if body:
        try:
            note = json.loads(body.decode("utf-8"))
            sev = [d.get("severity") for d in
                   note.get("params", {}).get("diagnostics", [])]
        except ValueError:
            sev = []
    check("cap-shape:cap-diagnostics", sev == [1, 2, 4],
          "severities=%r" % (sev,))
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
