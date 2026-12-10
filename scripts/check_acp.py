#!/usr/bin/env python3
"""I01a ACP stdio gate (real CLI process, newline JSON-RPC).

Covers initialize, session/new, streaming updates, session/request_permission
approve + reject, tool execution, session/load, repeat prompt, cancel during a
delayed turn, and protocol negative controls. No network: replay/fake providers.
"""
import glob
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
    updates, docs, perm = [], [], None
    while True:
        doc = c.read("prompt")
        docs.append(doc)
        if doc.get("method") == "session/update":
            upd = doc["params"]["update"]
            if upd.get("sessionUpdate") == "agent_message_chunk":
                updates.append(upd["content"]["text"])
        elif doc.get("method") == "session/request_permission":
            perm = doc["params"]
            if decision is None:
                continue
            c.send({"jsonrpc": "2.0", "id": doc["id"],
                    "result": {"outcome": {"outcome": "selected",
                                           "optionId": decision}}})
        if doc.get("id") == rid and ("result" in doc or "error" in doc):
            return doc, updates, perm, docs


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
        caps = r["result"]["agentCapabilities"]
        if "resume" not in caps.get("sessionCapabilities", {}):
            fail("initialize missing sessionCapabilities.resume")
        r = c.request("session/new", {"cwd": project, "mcpServers": []})
        sid = r["result"]["sessionId"]
        doc, updates, perm, docs = run_prompt(c, sid, 2, "write it",
                                              "allow_once")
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
        call_idx = upd_idx = perm_idx = result_idx = None
        for i, d in enumerate(docs):
            if d.get("method") == "session/update":
                u = d["params"]["update"]
                if (u.get("sessionUpdate") == "tool_call"
                        and u.get("toolCallId") == "call_w1"):
                    call_idx = i
                    if u.get("status") != "pending":
                        fail(f"approve: tool_call status {u}")
                    if u.get("kind") != "edit" or u.get("title") != "WriteFile":
                        fail(f"approve: tool_call shape {u}")
                    if u.get("rawInput", {}).get("path") != "acp-approved.txt":
                        fail(f"approve: tool_call rawInput {u}")
                if (u.get("sessionUpdate") == "tool_call_update"
                        and u.get("toolCallId") == "call_w1"):
                    upd_idx = i
                    if u.get("status") != "completed":
                        fail(f"approve: tool update status {u}")
            if d.get("method") == "session/request_permission":
                perm_idx = i
            if d.get("id") == 2:
                result_idx = i
        if None in (call_idx, perm_idx, upd_idx, result_idx):
            fail(f"approve: missing tool lifecycle events: {docs}")
        if not (call_idx < perm_idx < upd_idx < result_idx):
            fail("approve: tool/permission ordering "
                 f"{call_idx},{perm_idx},{upd_idx},{result_idx}")
        r = c.request("session/load", {"sessionId": sid, "cwd": project})
        if "result" not in r:
            fail(f"session/load: {r}")
        doc, _, _, _ = run_prompt(c, sid, 4, "again", None)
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
        doc, _, perm, _ = run_prompt(c, sid, 2, "write it", "reject_once")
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


def scenario_new_during_prompt():
    """The read loop can add a session while a prompt worker runs."""
    home, chome, project = home_dirs()
    write_config(chome)
    env = dict(os.environ, HOME=home, CODE888_HOME=chome,
               CODE888_FAKE_DELAY_MS="800")
    c = Client(env)
    try:
        c.request("initialize", {"protocolVersion": 1})
        r = c.request("session/new", {"cwd": project, "mcpServers": []})
        sid = r["result"]["sessionId"]
        c.send({"jsonrpc": "2.0", "id": 2, "method": "session/prompt",
                "params": {"sessionId": sid,
                           "prompt": [{"type": "text", "text": "slow"}]}})
        c.send({"jsonrpc": "2.0", "id": 3, "method": "session/new",
                "params": {"cwd": project, "mcpServers": []}})
        result2 = None
        sid2 = None
        while result2 is None or sid2 is None:
            doc = c.read("new during prompt")
            if doc.get("id") == 2 and ("result" in doc or "error" in doc):
                result2 = doc
            if doc.get("id") == 3:
                if "error" in doc:
                    fail(f"new during prompt: {doc}")
                sid2 = doc["result"]["sessionId"]
        if result2.get("result", {}).get("stopReason") != "end_turn":
            fail(f"new during prompt result: {result2}")
        if sid2 == sid or not sid2:
            fail("new during prompt returned the active session id")
        c.close()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()


def scenario_load_restore():
    """Fresh process: session/load must take the on-disk restore path."""
    home, chome, project = home_dirs()
    write_config(chome)
    env = dict(os.environ, HOME=home, CODE888_HOME=chome)
    c = Client(env)
    try:
        c.request("initialize", {"protocolVersion": 1})
        r = c.request("session/new", {"cwd": project, "mcpServers": []})
        sid = r["result"]["sessionId"]
        doc, _, _, _ = run_prompt(c, sid, 2, "hello", None)
        if doc.get("result", {}).get("stopReason") != "end_turn":
            fail(f"restore seed prompt: {doc}")
        c.close()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()
    c2 = Client(env)
    try:
        c2.request("initialize", {"protocolVersion": 1})
        r = c2.request("session/load", {"sessionId": sid, "cwd": project})
        if "result" not in r:
            fail(f"fresh-process load: {r}")
        doc, _, _, _ = run_prompt(c2, sid, 2, "after load", None)
        if doc.get("result", {}).get("stopReason") != "end_turn":
            fail(f"fresh-process post-load prompt: {doc}")
        c2.close()
    finally:
        if c2.proc.poll() is None:
            c2.proc.kill()
    c3 = Client(env)
    try:
        r = c3.request("initialize", {"protocolVersion": 1})
        if "resume" not in r["result"]["agentCapabilities"].get(
                "sessionCapabilities", {}):
            fail("resume: initialize capability missing")
        r = c3.request("session/resume", {"sessionId": sid, "cwd": project})
        if "result" not in r:
            fail(f"fresh-process resume: {r}")
        doc, _, _, _ = run_prompt(c3, sid, 2, "after resume", None)
        if doc.get("result", {}).get("stopReason") != "end_turn":
            fail(f"fresh-process post-resume prompt: {doc}")
        c3.close()
    finally:
        if c3.proc.poll() is None:
            c3.proc.kill()


def scenario_close_lifecycle():
    """Close uses the real host, including an active permission barrier."""
    home, chome, project = home_dirs()
    write_config(chome, 'permission.rules = '
                        '["confirm WriteFile \\"acp-approved.txt\\""]\n')
    fixture = os.path.join(BASE, "seq-close.json")
    with open(fixture, "w") as f:
        json.dump(scenario_seq(), f)
    env = dict(os.environ, HOME=home, CODE888_HOME=chome,
               CODE888_ACP_PROVIDER="replay", CODE888_REPLAY_FIXTURE=fixture)
    c = Client(env)
    try:
        r = c.request("initialize", {"protocolVersion": 1})
        if "close" not in r["result"]["agentCapabilities"].get("sessionCapabilities", {}):
            raise AssertionError("close capability missing")
        sid = c.request("session/new", {"cwd": project, "mcpServers": []})["result"]["sessionId"]
        c.send({"jsonrpc": "2.0", "id": 700, "method": "session/prompt",
                "params": {"sessionId": sid,
                           "prompt": [{"type": "text", "text": "hold permission"}]}})
        while True:
            pending = c.read("permission barrier")
            if pending.get("method") == "session/request_permission":
                break
        idle = c.request("session/new", {"cwd": project, "mcpServers": []})["result"]["sessionId"]
        if c.request("session/close", {"sessionId": idle}).get("result") != {}:
            raise AssertionError("idle session did not close during another turn")
        queued = c.request("session/new", {"cwd": project, "mcpServers": []})["result"]["sessionId"]
        c.send({"jsonrpc": "2.0", "id": 701, "method": "session/prompt",
                "params": {"sessionId": queued,
                           "prompt": [{"type": "text", "text": "queued"}]}})
        for target in (sid, queued):
            r = c.request("session/close", {"sessionId": target})
            if r.get("error", {}).get("code") != -32000:
                raise AssertionError(f"active/queued session close was allowed: {r}")
        c.send({"jsonrpc": "2.0", "id": pending["id"],
                "result": {"outcome": {"outcome": "selected", "optionId": "allow_once"}}})
        finished = set()
        while finished != {700, 701}:
            doc = c.read("settled prompts")
            if doc.get("id") in (700, 701) and ("result" in doc or "error" in doc):
                if doc.get("result", {}).get("stopReason") != "end_turn":
                    raise AssertionError(f"close attempt disturbed a pending prompt: {doc}")
                finished.add(doc["id"])
        with open(os.path.join(project, "acp-approved.txt")) as f:
            if f.read() != "acp-write-ok":
                raise AssertionError("permission completion lost after close attempts")
        events = glob.glob(os.path.join(chome, "sessions", "*", sid, "events.jsonl"))
        if len(events) != 1:
            raise AssertionError("persisted session missing")
        with open(events[0], "rb") as f:
            before = f.read()
        for _ in range(2):
            if c.request("session/close", {"sessionId": sid}).get("result") != {}:
                raise AssertionError("close is not idempotent")
        with open(events[0], "rb") as f:
            if f.read() != before:
                raise AssertionError("close changed persisted event history")
        doc, _, _, _ = run_prompt(c, sid, 702, "closed session", None)
        if doc.get("error", {}).get("code") != -32603:
            raise AssertionError("closed runtime still accepts prompts")
        for method in ("session/load", "session/resume"):
            r = c.request(method, {"sessionId": sid, "cwd": project})
            if "result" not in r:
                raise AssertionError(f"{method} after close: {r}")
            doc, _, _, _ = run_prompt(c, sid, 703, "restored session", None)
            if doc.get("result", {}).get("stopReason") != "end_turn":
                raise AssertionError(f"prompt after {method}: {doc}")
            if c.request("session/close", {"sessionId": sid}).get("result") != {}:
                raise AssertionError("restored session did not close")
        c.close()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()
            c.proc.wait(timeout=10)


def scenario_eof_pending():
    """EOF cancels the active permission and settles queued work without a turn."""
    home, chome, project = home_dirs()
    write_config(chome, 'permission.rules = '
                        '["confirm WriteFile \\"acp-approved.txt\\""]\n')
    fixture = os.path.join(BASE, "seq-eof.json")
    with open(fixture, "w") as f:
        json.dump(scenario_seq(), f)
    env = dict(os.environ, HOME=home, CODE888_HOME=chome,
               CODE888_ACP_PROVIDER="replay", CODE888_REPLAY_FIXTURE=fixture)
    c = Client(env)
    try:
        c.request("initialize", {"protocolVersion": 1})
        sid = c.request("session/new", {"cwd": project})["result"]["sessionId"]
        queued = c.request("session/new", {"cwd": project})["result"]["sessionId"]
        c.send({"jsonrpc": "2.0", "id": 800, "method": "session/prompt",
                "params": {"sessionId": sid,
                           "prompt": [{"type": "text", "text": "wait for permission"}]}})
        while c.read("EOF permission barrier").get("method") != "session/request_permission":
            pass
        c.send({"jsonrpc": "2.0", "id": 801, "method": "session/prompt",
                "params": {"sessionId": queued,
                           "prompt": [{"type": "text", "text": "queued before EOF"}]}})
        c.proc.stdin.close()
        results = {}
        for line in c.proc.stdout:
            doc = json.loads(line)
            if doc.get("method") == "session/request_permission":
                raise AssertionError("new permission request after EOF")
            if doc.get("id") in (800, 801):
                results[doc["id"]] = doc
            if (doc.get("method") == "session/update"
                    and doc["params"]["sessionId"] == queued):
                raise AssertionError("queued turn executed after EOF")
        rc = c.proc.wait(timeout=20)
        if rc != 0:
            raise AssertionError(f"EOF exit {rc}: {c.proc.stderr.read()[-400:]}")
        for rid in (800, 801):
            if results.get(rid, {}).get("result", {}).get("stopReason") != "cancelled":
                raise AssertionError(f"EOF did not settle {rid} as cancelled: {results}")
        if os.path.exists(os.path.join(project, "acp-approved.txt")):
            raise AssertionError("EOF permission cancellation still wrote the file")
    finally:
        if c.proc.poll() is None:
            c.proc.kill()
            c.proc.wait(timeout=10)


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
                         ("new-during-prompt", scenario_new_during_prompt),
                         ("load-restore", scenario_load_restore),
                         ("close-lifecycle", scenario_close_lifecycle),
                         ("eof-pending", scenario_eof_pending),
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
    print("PASS: check-acp (initialize/new/stream/permission/load/cancel/"
          "fresh-load/session-race/close-lifecycle/eof-pending/errors)")


if __name__ == "__main__":
    main()
