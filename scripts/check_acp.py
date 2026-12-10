#!/usr/bin/env python3
"""I01a ACP stdio gate (real CLI process, newline JSON-RPC).

Covers initialize, session/new, streaming updates, session/request_permission
approve + reject, tool execution, session/load, repeat prompt, cancel during a
delayed turn, and protocol negative controls. No network: replay/fake providers.
"""
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
BASE = tempfile.mkdtemp(prefix="code888-acp-", dir=os.path.join(ROOT, "build"))
fails = []
WORK = {"proc": None}


def fail(msg):
    fails.append(msg)
    print("FAIL:", msg)


def home_dirs():
    home = tempfile.mkdtemp(prefix="home-", dir=BASE)
    chome = os.path.join(home, ".code888")
    project = tempfile.mkdtemp(prefix="project-", dir=BASE)
    os.makedirs(chome, mode=0o700)
    return home, chome, project


def write_config(chome, extra=""):
    with open(os.path.join(chome, "config.toml"), "w") as f:
        f.write('model = "fake-model"\n' + extra)


class Client:
    def __init__(self, env):
        self.next_id = 1
        self.proc = subprocess.Popen(
            [BIN, "acp"], cwd=ROOT, env=env,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True, bufsize=1)
        WORK["proc"] = self.proc

    def send(self, obj):
        self.proc.stdin.write(json.dumps(obj) + "\n")
        self.proc.stdin.flush()

    def read(self, what):
        line = self.proc.stdout.readline()
        if not line:
            err = self.proc.stderr.read()
            raise RuntimeError(f"eof waiting {what}: {err[-400:]}")
        return json.loads(line)

    def request(self, method, params):
        i = self.next_id
        self.next_id += 1
        self.send({"jsonrpc": "2.0", "id": i, "method": method,
                   "params": params})
        while True:
            doc = self.read(method)
            if doc.get("id") == i:
                return doc

    def close(self):
        try:
            self.proc.stdin.close()
        except Exception:
            pass
        try:
            rc = self.proc.wait(timeout=20)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            raise RuntimeError("acp did not exit on EOF")
        if rc != 0:
            raise RuntimeError(f"acp exit {rc}: {self.proc.stderr.read()[-300:]}")


def scenario_seq():
    return {
        "responses": [
            [
                {"kind": "text_delta", "text": "writing "},
                {"kind": "text_delta", "text": "file"},
                {"kind": "tool_use_start", "tool_id": "call_w1",
                 "tool_name": "WriteFile", "tool_index": 0},
                {"kind": "tool_use_end", "tool_id": "call_w1",
                 "tool_input": json.dumps({"path": "acp-approved.txt",
                                           "content": "acp-write-ok"})},
                {"kind": "message_end", "finish_reason": "tool_calls",
                 "done": True},
            ],
            [
                {"kind": "text_delta", "text": "done"},
                {"kind": "message_end", "finish_reason": "stop", "done": True},
            ],
        ]
    }


def run_prompt(c, sid, rid, text, decision, timeout=90):
    """Run one prompt; answer the first permission request with decision."""
    c.send({"jsonrpc": "2.0", "id": rid, "method": "session/prompt",
            "params": {"sessionId": sid,
                       "prompt": [{"type": "text", "text": text}]}})
    updates, perm = [], None
    while True:
        doc = c.read("prompt")
        if doc.get("method") == "session/update":
            updates.append(doc["params"]["update"]["content"]["text"])
        elif doc.get("method") == "session/request_permission":
            perm = doc["params"]
            if decision is None:
                continue
            c.send({"jsonrpc": "2.0", "id": doc["id"],
                    "result": {"outcome": {"outcome": "selected",
                                           "optionId": decision}}})
        if doc.get("id") == rid and ("result" in doc or "error" in doc):
            return doc, updates, perm


def scenario_approve():
    home, chome, project = home_dirs()
    write_config(chome, 'permission.rules = '
                        '["confirm WriteFile \\"acp-approved.txt\\""]\n')
    fixture = os.path.join(BASE, "seq-approve.json")
    json.dump(scenario_seq(), open(fixture, "w"))
    env = dict(os.environ, HOME=home, CODE888_HOME=chome,
               CODE888_ACP_PROVIDER="replay",
               CODE888_REPLAY_FIXTURE=fixture)
    c = Client(env)
    try:
        r = c.request("initialize", {"protocolVersion": 1})
        if r["result"]["protocolVersion"] != 1:
            fail("initialize protocolVersion")
        r = c.request("session/new", {"cwd": project, "mcpServers": []})
        sid = r["result"]["sessionId"]
        doc, updates, perm = run_prompt(c, sid, 2, "write it", "allow_once")
        if perm is None:
            fail("approve: no permission request")
        else:
            if [o["optionId"] for o in perm["options"]] != [
                    "allow_once", "allow_always", "reject_once"]:
                fail("approve: option ids")
            if perm["toolCall"]["kind"] != "edit":
                fail("approve: tool kind")
            if perm["sessionId"] != sid:
                fail("approve: session id")
        if doc.get("result", {}).get("stopReason") != "end_turn":
            fail(f"approve: stopReason {doc}")
        target = os.path.join(project, "acp-approved.txt")
        if not os.path.exists(target):
            fail("approve: file not written")
        elif open(target).read() != "acp-write-ok":
            fail("approve: file content")
        for part in ("writing ", "file", "done"):
            if part not in updates:
                fail(f"approve: missing streamed delta {part!r} in {updates}")
        r = c.request("session/load", {"sessionId": sid, "cwd": project})
        if "result" not in r:
            fail(f"session/load: {r}")
        doc, _, _ = run_prompt(c, sid, 4, "again", None)
        if doc.get("result", {}).get("stopReason") != "end_turn":
            fail(f"repeat prompt: {doc}")
        c.close()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()


def scenario_reject():
    home, chome, project = home_dirs()
    write_config(chome, 'permission.rules = '
                        '["confirm WriteFile \\"acp-approved.txt\\""]\n')
    fixture = os.path.join(BASE, "seq-reject.json")
    json.dump(scenario_seq(), open(fixture, "w"))
    env = dict(os.environ, HOME=home, CODE888_HOME=chome,
               CODE888_ACP_PROVIDER="replay",
               CODE888_REPLAY_FIXTURE=fixture)
    c = Client(env)
    try:
        r = c.request("initialize", {"protocolVersion": 1})
        r = c.request("session/new", {"cwd": project, "mcpServers": []})
        sid = r["result"]["sessionId"]
        doc, _, perm = run_prompt(c, sid, 2, "write it", "reject_once")
        if perm is None:
            fail("reject: no permission request")
        if doc.get("result", {}).get("stopReason") != "end_turn":
            fail(f"reject: stopReason {doc}")
        if os.path.exists(os.path.join(project, "acp-approved.txt")):
            fail("reject: file written despite rejection")
        c.close()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()


def scenario_cancel():
    home, chome, project = home_dirs()
    write_config(chome)
    env = dict(os.environ, HOME=home, CODE888_HOME=chome,
               CODE888_FAKE_DELAY_MS="1500")
    c = Client(env)
    try:
        c.request("initialize", {"protocolVersion": 1})
        r = c.request("session/new", {"cwd": project, "mcpServers": []})
        sid = r["result"]["sessionId"]
        c.send({"jsonrpc": "2.0", "id": 3, "method": "session/prompt",
                "params": {"sessionId": sid,
                           "prompt": [{"type": "text", "text": "slow"}]}})
        c.send({"jsonrpc": "2.0", "method": "session/cancel",
                "params": {"sessionId": sid}})
        while True:
            doc = c.read("cancel prompt")
            if doc.get("id") == 3:
                break
        if doc.get("result", {}).get("stopReason") != "cancelled":
            fail(f"cancel: stopReason {doc}")
        c.close()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()


def scenario_negative():
    home, chome, project = home_dirs()
    write_config(chome)
    env = dict(os.environ, HOME=home, CODE888_HOME=chome)
    c = Client(env)
    try:
        c.proc.stdin.write("{not json\n")
        c.proc.stdin.flush()
        doc = c.read("parse error")
        if doc.get("error", {}).get("code") != -32700:
            fail(f"parse error frame: {doc}")
        r = c.request("no/such", {})
        if r.get("error", {}).get("code") != -32601:
            fail(f"unknown method: {r}")
        r = c.request("session/prompt", {"sessionId": "x", "prompt": []})
        if r.get("error", {}).get("code") != -32602:
            fail(f"missing prompt: {r}")
        r = c.request("session/load", {"sessionId": "no-such",
                                       "cwd": project})
        if r.get("error", {}).get("code") != -32602:
            fail(f"unknown session load: {r}")
        c.close()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()


def handler(signum, frame):
    raise RuntimeError("gate step timed out")


def main():
    signal.signal(signal.SIGALRM, handler)
    try:
        for name, fn in (("approve", scenario_approve),
                         ("reject", scenario_reject),
                         ("cancel", scenario_cancel),
                         ("negative", scenario_negative)):
            signal.alarm(120)
            try:
                fn()
                print(f"ok: acp {name}")
            except Exception as e:
                fail(f"acp {name}: {e}")
            finally:
                signal.alarm(0)
                if WORK["proc"] is not None and WORK["proc"].poll() is None:
                    WORK["proc"].kill()
                WORK["proc"] = None
    finally:
        shutil.rmtree(BASE, ignore_errors=True)
    if fails:
        print(f"{len(fails)} gate(s) failed")
        sys.exit(1)
    print("PASS: check-acp (initialize/new/stream/permission/load/cancel/errors)")


if __name__ == "__main__":
    main()
