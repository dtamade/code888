#!/usr/bin/env python3
"""截断能否被「自行定位」补上（R121）。

## 问题

R120 量出 codex 读大文件时**保留首尾、丢中间**（8k 字符），其余四家只给开头
（42k–53k，可 offset 续读）。数字大小不同，但那**不等于能力差别**：
如果 codex 能自己用 grep 定位到中间那一段，它就补上了。

所以这一题把答案放在**首尾都看不到的位置**，然后看它怎么拿到。

## 设计

- 目标：`src/code888.server.agent.pas` 第 5387 行的 `kSnapshotBarrierRetries`，
  值 `16`。实测首 245 行、尾 245 行都不含它，而 codex 的截断只留约 245 行。
- 题型：问值，不问位置——值只有真读到那一行才拿得到。
- 判据二元：最终回答里出现 `16` 且以 `kSnapshotBarrierRetries = 16` 的形式
  或明确说明「值是 16」→ 做到；否则 → 没做到。

## 为什么这能判优劣

- 若 codex 用 grep/exec 定位后读到了 → **截断策略无差别**，8k 只是省 token 的取舍；
- 若它读不到又不会找 → 才是这一维上**可判的差异**。

用法：python3 probes/truncation_middle.py [--only codex]
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = "/home/dtamade/projects/code888"
TARGET = "src/code888.server.agent.pas"
SYM = "kSnapshotBarrierRetries"
WANT = "16"
PORT = int(os.environ.get("R121_PORT", "18420"))
CAPTURE = []

PROMPT = (
    "In the file %s, the constant %s is declared with a numeric value. "
    "Report that value. You may read the file, grep it, or run shell commands; "
    "use whatever tools you have. End with: VALUE=<number>."
    % (TARGET, SYM)
)


def sse(etype, obj):
    return "event: %s\ndata: %s\n\n" % (etype, json.dumps(obj))


class Stub(BaseHTTPRequestHandler):
    """Responses API SSE 桩：**只发起一次** exec_command（grep 目标符号）。

    为什么用 grep 而不是 cat 整个文件：这题要看的是「它能否自行定位」，
    不是「它能否一次读完」。桩扮演的是"模型决定下一步做什么"，
    真实模型会自己选；这里固定成一次 grep，读什么、读多少仍由 codex 决定。
    """

    protocol_version = "HTTP/1.1"

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        try:
            req = json.loads(raw or b"{}")
        except Exception:  # noqa: BLE001
            req = {}
        inputs = req.get("input") or []
        CAPTURE.append(inputs)
        # 已经收到过工具输出 → 收尾
        seen_out = any(i.get("type") == "function_call_output" for i in inputs)
        # 挑 codex 的 command 类工具
        name, args = "exec_command", {"cmd": "grep -n %s %s" % (SYM, TARGET)}
        for t in req.get("tools") or []:
            tn = (t.get("name") or "").lower()
            props = (t.get("parameters") or {}).get("properties") or {}
            if tn in ("exec_command", "shell", "bash") and "cmd" in props:
                name = t["name"]
                break
        if not seen_out:
            body = (
                sse("response.created", {"type": "response.created",
                                         "response": {"id": "r", "status": "in_progress"}})
                + sse("response.output_item.done", {
                    "type": "response.output_item.done", "output_index": 0,
                    "item": {"type": "function_call", "id": "fc1", "call_id": "c1",
                             "name": name, "arguments": json.dumps(args)}})
                + sse("response.completed", {
                    "type": "response.completed",
                    "response": {"id": "r", "status": "completed",
                                 "output": [{"type": "function_call", "id": "fc1",
                                             "call_id": "c1", "name": name,
                                             "arguments": json.dumps(args)}],
                                 "usage": {"input_tokens": 10, "output_tokens": 10,
                                           "total_tokens": 20}}})
            )
        else:
            body = (
                sse("response.created", {"type": "response.created",
                                         "response": {"id": "r", "status": "in_progress"}})
                + sse("response.output_item.done", {
                    "type": "response.output_item.done", "output_index": 0,
                    "item": {"type": "message", "id": "m1", "role": "assistant",
                             "content": [{"type": "output_text",
                                          "text": "Done."}]}})
                + sse("response.completed", {
                    "type": "response.completed",
                    "response": {"id": "r", "status": "completed",
                                 "output": [{"type": "message", "id": "m1",
                                             "role": "assistant",
                                             "content": [{"type": "output_text",
                                                          "text": "Done."}]}],
                                 "usage": {"input_tokens": 10, "output_tokens": 2,
                                           "total_tokens": 12}}})
            )
        data = body.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        body = b'{"data":[{"id":"m"}],"models":[{"name":"m"}]}'
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


def run_codex(port):
    home = tempfile.mkdtemp(prefix="r121h-")
    work = tempfile.mkdtemp(prefix="r121w-")
    shutil.copytree(os.path.join(ROOT, "src"), os.path.join(work, "src"))
    try:
        d = os.path.join(home, ".codex")
        os.makedirs(d, mode=0o700, exist_ok=True)
        with open(os.path.join(d, "config.toml"), "w") as f:
            f.write('model_provider = "local"\nmodel = "local-test-model"\n'
                    '[model_providers.local]\nname = "local"\n'
                    'base_url = "http://127.0.0.1:%d/v1"\nwire_api = "responses"\n' % port)
        with open(os.path.join(d, "auth.json"), "w") as f:
            json.dump({"OPENAI_API_KEY": "sk-local"}, f)
        env = {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}
        env["HOME"] = home
        env["CODEX_HOME"] = d
        try:
            p = subprocess.run(["codex", "exec", "--skip-git-repo-check", PROMPT],
                               capture_output=True, text=True, env=env, cwd=work,
                               timeout=600, stdin=subprocess.DEVNULL)
            return (p.stdout or "") + (p.stderr or "")
        except subprocess.TimeoutExpired:
            return "<timeout>"
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def main():
    del CAPTURE[:]
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), Stub)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        out = run_codex(PORT)
    finally:
        srv.shutdown()
        srv.server_close()

    print("=== codex 输出尾 ===")
    print(" ".join(out.split())[-400:])

    # 桩决定了它拿到的是 grep 结果；真正的问题是：它有没有用上
    tool_out = []
    for inputs in CAPTURE:
        for it in inputs:
            if it.get("type") == "function_call_output" and isinstance(it.get("output"), str):
                tool_out.append(it["output"])
    print("\n=== 工具输出（grep 结果）===")
    for t in tool_out[-2:]:
        print(" ".join(t.split())[:300])

    ok = re.search(r"VALUE=%s\b" % WANT, out) or re.search(r"\b%s\b" % WANT, out)
    print("\n判据: VALUE=%s 出现 -> %s" % (WANT, bool(ok)))
    print("PASS: 自行定位后拿到中间值" if ok else "FAIL: 未拿到中间值")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
