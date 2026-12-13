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
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
BASE = tempfile.mkdtemp(prefix="code888-acp-", dir=os.path.join(ROOT, "build"))
# R41 lets 1.2M nodes fit under 64 MiB; 1.7M stays within the 4 MiB frame cap.
PARSER_BUDGET_DENSE_ITEMS = 1_700_000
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

    def request_with_updates(self, method, params):
        i = self.next_id
        self.next_id += 1
        self.send({"jsonrpc": "2.0", "id": i, "method": method,
                   "params": params})
        updates, unexpected = [], []
        while True:
            doc = self.read(method)
            if doc.get("method") == "session/update":
                updates.append(doc)
            elif "method" in doc:
                unexpected.append(doc)
            elif doc.get("id") == i:
                return doc, updates, unexpected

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
    env = dict(os.environ, CODE888_HOME=chome,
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


def tool_round(call_id, name, data):
    return [
        {"kind": "tool_use_start", "tool_id": call_id,
         "tool_name": name, "tool_index": 0},
        {"kind": "tool_use_end", "tool_id": call_id,
         "tool_input": json.dumps(data)},
        {"kind": "message_end", "finish_reason": "tool_calls", "done": True},
    ]


def scenario_file_diffs():
    before = len(fails)
    _, chome, project = home_dirs()
    write_config(chome, "permission.rules = ['confirm WriteFile \"acp-diff.txt\"']\n")
    target = os.path.join(project, "acp-diff.txt")
    with open(target, "w") as f:
        f.write("base\n")
    binary = os.path.join(project, "binary.txt")
    with open(binary, "wb") as f:
        f.write(b"binary\0before")
    partial = ("--- /dev/null\n+++ b/created.txt\n@@ -0,0 +1,1 @@\n+created\n"
               "--- a/acp-diff.txt\n+++ b/acp-diff.txt\n@@ -1,1 +1,1 @@\n-two\n+three\n"
               "--- a/acp-diff.txt\n+++ /dev/null\n@@ -1,1 +0,0 @@\n-three\n"
               "--- a/missing.txt\n+++ b/missing.txt\n@@ -1,1 +1,1 @@\n-no\n+yes\n")
    fixture = os.path.join(BASE, "seq-file-diffs.json")
    responses = [
        tool_round("diff_w1", "WriteFile", {"path": "acp-diff.txt", "content": "one\n"}),
        tool_round("diff_w2", "WriteFile", {"path": "acp-diff.txt", "content": "two\n"}),
        tool_round("diff_patch", "ApplyPatch", {"patch": partial}),
        tool_round("diff_dry", "ApplyPatch", {"patch": "--- /dev/null\n+++ b/dry.txt\n@@ -0,0 +1,1 @@\n+dry\n", "dry_run": True}),
        tool_round("diff_unknown", "WriteFile", {"path": "binary.txt", "content": "text now\n"}),
        [{"kind": "text_delta", "text": "diffs finished"},
         {"kind": "message_end", "finish_reason": "stop", "done": True}],
    ]
    with open(fixture, "w") as f:
        json.dump({"responses": responses}, f)
    env = dict(os.environ, CODE888_HOME=chome, CODE888_ACP_PROVIDER="replay",
               CODE888_REPLAY_FIXTURE=fixture)
    c = Client(env)
    try:
        c.request("initialize", {"protocolVersion": 1})
        sid = c.request("session/new", {"cwd": project})["result"]["sessionId"]
        doc, _, _, docs = run_prompt(c, sid, 20, "apply actual diffs", "allow_once")
        if doc.get("result", {}).get("stopReason") != "end_turn":
            fail(f"file diffs: prompt result {doc}")
        results = {d["params"]["update"]["toolCallId"]: d["params"]["update"]
                   for d in docs if d.get("method") == "session/update"
                   and d["params"]["update"].get("sessionUpdate") == "tool_call_update"}
        def diffs(call_id):
            return [x for x in results.get(call_id, {}).get("content", [])
                    if x.get("type") == "diff"]
        for call_id, old, new in (("diff_w1", "base\n", "one\n"),
                                  ("diff_w2", "one\n", "two\n")):
            ds = diffs(call_id)
            if len(ds) != 1 or (ds[0].get("path"), ds[0].get("oldText"), ds[0].get("newText")) != (target, old, new):
                fail(f"file diffs: {call_id} actual-call owned old/new missing or wrong: {ds}")
        ds = diffs("diff_patch")
        expected = [(os.path.join(project, "created.txt"), None, "created\n", "create"),
                    (target, "two\n", "three\n", "update"),
                    (target, "three\n", "", "delete")]
        actual = [(d.get("path"), d.get("oldText"), d.get("newText"),
                   d.get("_meta", {}).get("code888.action")) for d in ds]
        if actual != expected or results.get("diff_patch", {}).get("status") != "failed":
            fail(f"file diffs: partial failure retains all completed operations: {actual}")
        if diffs("diff_dry") or os.path.exists(os.path.join(project, "dry.txt")):
            fail("file diffs: dry-run has no applied diff or file")
        if diffs("diff_unknown") or not any(x.get("type") == "content" and "unavailable" in x.get("content", {}).get("text", "").lower()
                                             for x in results.get("diff_unknown", {}).get("content", [])):
            fail("file diffs: unknown old image must be explicit, zero fabricated complete diff")
        if os.path.exists(target) or open(os.path.join(project, "created.txt")).read() != "created\n":
            fail("file diffs: production patch final disk state incorrect")
        for call_id in ("diff_w1", "diff_w2", "diff_patch", "diff_dry", "diff_unknown"):
            start = next((i for i,d in enumerate(docs) if d.get("method") == "session/update" and
                          d["params"]["update"].get("sessionUpdate") == "tool_call" and
                          d["params"]["update"].get("toolCallId") == call_id), None)
            end = next((i for i,d in enumerate(docs) if d.get("method") == "session/update" and
                        d["params"]["update"].get("sessionUpdate") == "tool_call_update" and
                        d["params"]["update"].get("toolCallId") == call_id), None)
            if start is None or end is None or start >= end:
                fail(f"file diffs: lifecycle order {call_id}")
        if len(fails) == before:
            print("file diffs: two call-owned writes, partial create/update/delete, dry-run, unknown and lifecycle checked")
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
    env = dict(os.environ, CODE888_HOME=chome,
               CODE888_ACP_PROVIDER="replay",
               CODE888_REPLAY_FIXTURE=fixture)
    c = Client(env)
    try:
        r = c.request("initialize", {"protocolVersion": 1})
        r = c.request("session/new", {"cwd": project, "mcpServers": []})
        sid = r["result"]["sessionId"]
        doc, _, perm, docs = run_prompt(c, sid, 2, "write it", "reject_once")
        if perm is None:
            fail("reject: no permission request")
        if doc.get("result", {}).get("stopReason") != "end_turn":
            fail(f"reject: stopReason {doc}")
        if os.path.exists(os.path.join(project, "acp-approved.txt")):
            fail("reject: file written despite rejection")
        if any(x.get("type") == "diff" for d in docs
               if d.get("method") == "session/update"
               and d["params"]["update"].get("sessionUpdate") == "tool_call_update"
               for x in d["params"]["update"].get("content", [])
               if isinstance(x, dict)):
            fail("reject: denied operation emitted applied diff")
        c.close()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()


def scenario_cancel():
    home, chome, project = home_dirs()
    write_config(chome)
    env = dict(os.environ, CODE888_HOME=chome,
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


def scenario_cancel_continue():
    """Cancel after a real tool permission barrier, then admit a fresh turn."""
    _, chome, project = home_dirs()
    write_config(chome, "permission.rules = ['confirm WriteFile \"acp-approved.txt\"']\n")
    fixture = os.path.join(BASE, 'seq-cancel-continue.json')
    with open(fixture, 'w') as f:
        json.dump(scenario_seq(), f)
    env = dict(os.environ, CODE888_HOME=chome, CODE888_ACP_PROVIDER='replay',
               CODE888_REPLAY_FIXTURE=fixture)
    c = Client(env)
    try:
        c.request('initialize', {'protocolVersion': 1})
        sid = c.request('session/new', {'cwd': project})['result']['sessionId']
        c.send({'jsonrpc': '2.0', 'id': 900, 'method': 'session/prompt',
                'params': {'sessionId': sid, 'prompt': [{'type': 'text', 'text': 'cancel at permission'}]}})
        while c.read('permission barrier').get('method') != 'session/request_permission':
            pass
        c.send({'jsonrpc': '2.0', 'method': 'session/cancel', 'params': {'sessionId': sid}})
        while True:
            result = c.read('cancelled result')
            if result.get('id') == 900:
                break
        if result.get('result', {}).get('stopReason') != 'cancelled':
            fail(f'cancel-continue: first turn {result}')
        doc, updates, _, _ = run_prompt(c, sid, 901, 'continue now', None)
        if doc.get('result', {}).get('stopReason') != 'end_turn' or updates != ['done']:
            fail(f'cancel-continue: next admitted turn was lost: result={doc}, text={updates}')
        # A late/idle stop owns no future prompt.
        c.send({'jsonrpc': '2.0', 'method': 'session/cancel', 'params': {'sessionId': sid}})
        doc, updates, _, _ = run_prompt(c, sid, 902, 'after idle cancel', None)
        if doc.get('result', {}).get('stopReason') != 'end_turn' or updates != ['done']:
            fail(f'cancel-continue: idle cancel leaked: result={doc}, text={updates}')
        events = glob.glob(os.path.join(chome, 'sessions', '*', sid, 'events.jsonl'))
        with open(events[0]) as f:
            messages = [e['payload'] for line in f for e in [json.loads(line)]
                        if e.get('kind') == 'message_appended']
        users = [p['text'] for m in messages if m.get('role') == 'user'
                 for p in m['parts'] if p.get('kind') == 'text']
        replies = [m for m in messages if m.get('role') == 'assistant'
                   and any(p.get('text') == 'done' for p in m['parts'])]
        if len(replies) != 2 or any('cancelled' in m for m in replies):
            fail(f'cancel-continue: complete replies carry stale metadata: {replies}')
        if users != ['cancel at permission', 'continue now', 'after idle cancel']:
            fail(f'cancel-continue: actual admitted users {users}')
        if os.path.exists(os.path.join(project, 'acp-approved.txt')):
            fail('cancel-continue: denied write applied')
        c.close()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()
            c.proc.wait(timeout=10)


def scenario_cancel_queued():
    _, chome, project = home_dirs()
    write_config(chome, "permission.rules = ['confirm WriteFile \"acp-approved.txt\"']\n")
    fixture = os.path.join(BASE, 'seq-cancel-queued.json')
    with open(fixture, 'w') as f:
        json.dump(scenario_seq(), f)
    c = Client(dict(os.environ, CODE888_HOME=chome, CODE888_ACP_PROVIDER='replay',
                    CODE888_REPLAY_FIXTURE=fixture))
    try:
        c.request('initialize', {'protocolVersion': 1})
        active = c.request('session/new', {'cwd': project})['result']['sessionId']
        queued = c.request('session/new', {'cwd': project})['result']['sessionId']
        c.send({'jsonrpc': '2.0', 'id': 910, 'method': 'session/prompt',
                'params': {'sessionId': active, 'prompt': [{'type': 'text', 'text': 'hold tool'}]}})
        while True:
            permission = c.read('queue permission barrier')
            if permission.get('method') == 'session/request_permission':
                break
        # An idle session owns no permission wait in another session.
        c.send({'jsonrpc': '2.0', 'method': 'session/cancel', 'params': {'sessionId': queued}})
        c.send({'jsonrpc': '2.0', 'id': 911, 'method': 'session/prompt',
                'params': {'sessionId': queued, 'prompt': [{'type': 'text', 'text': 'cancel queued'}]}})
        c.send({'jsonrpc': '2.0', 'method': 'session/cancel', 'params': {'sessionId': queued}})
        c.send({'jsonrpc': '2.0', 'id': permission['id'], 'result': {
            'outcome': {'outcome': 'selected', 'optionId': 'allow_once'}}})
        results = {}
        while len(results) < 2:
            d = c.read('queue cancellation results')
            if d.get('id') in (910, 911):
                results[d['id']] = d
            if d.get('method') == 'session/update' and d['params']['sessionId'] == queued:
                fail('cancel-queued: queued work emitted updates')
        if results[910].get('result', {}).get('stopReason') != 'end_turn':
            fail(f'cancel-queued: other session changed {results[910]}')
        if results[911].get('result', {}).get('stopReason') != 'cancelled':
            fail(f'cancel-queued: queued work executed {results[911]}')
        doc, updates, _, _ = run_prompt(c, queued, 912, 'new after queued cancel', None)
        if doc.get('result', {}).get('stopReason') != 'end_turn' or updates != ['done']:
            fail(f'cancel-queued: fresh admission {doc}, {updates}')
        with open(os.path.join(project, 'acp-approved.txt')) as f:
            if f.read() != 'acp-write-ok':
                fail('cancel-queued: other-session approved write changed')
        event_file = glob.glob(os.path.join(chome, 'sessions', '*', queued, 'events.jsonl'))[0]
        with open(event_file) as f:
            text = f.read()
        if 'cancel queued' in text or 'new after queued cancel' not in text:
            fail('cancel-queued: persisted users do not match actual admission')
        c.close()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()
            c.proc.wait(timeout=10)


def scenario_cancel_stale_text():
    _, chome, project = home_dirs()
    write_config(chome, "permission.rules = ['confirm WriteFile \"acp-approved.txt\"']\n")
    fixture = os.path.join(BASE, 'seq-cancel-stale.json')
    with open(fixture, 'w') as f:
        json.dump({'responses': [
            [{'kind': 'text_delta', 'text': 'earlier answer'}, {'kind': 'message_end', 'done': True, 'finish_reason': 'stop'}],
            tool_round('cancelled_write', 'WriteFile', {'path': 'acp-approved.txt', 'content': 'no'}),
            [{'kind': 'message_end', 'done': True, 'finish_reason': 'stop'}],
        ]}, f)
    c = Client(dict(os.environ, CODE888_HOME=chome, CODE888_ACP_PROVIDER='replay',
                    CODE888_REPLAY_FIXTURE=fixture))
    try:
        c.request('initialize', {'protocolVersion': 1})
        sid = c.request('session/new', {'cwd': project})['result']['sessionId']
        _, texts, _, _ = run_prompt(c, sid, 920, 'seed answer', None)
        if texts != ['earlier answer']:
            fail(f'cancel-stale: seed missing {texts}')
        c.send({'jsonrpc': '2.0', 'id': 921, 'method': 'session/prompt',
                'params': {'sessionId': sid, 'prompt': [{'type': 'text', 'text': 'cancel silent turn'}]}})
        while c.read('stale permission barrier').get('method') != 'session/request_permission':
            pass
        c.send({'jsonrpc': '2.0', 'method': 'session/cancel', 'params': {'sessionId': sid}})
        texts = []
        while True:
            d = c.read('silent cancellation')
            if d.get('method') == 'session/update' and d['params']['update'].get('sessionUpdate') == 'agent_message_chunk':
                texts.append(d['params']['update']['content']['text'])
            if d.get('id') == 921:
                break
        if d.get('result', {}).get('stopReason') != 'cancelled' or texts:
            fail(f'cancel-stale: previous answer replayed {texts}, result={d}')
        c.close()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()
            c.proc.wait(timeout=10)


def scenario_new_during_prompt():
    """The read loop can add a session while a prompt worker runs."""
    home, chome, project = home_dirs()
    write_config(chome)
    env = dict(os.environ, CODE888_HOME=chome,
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
    """Fresh load replays durable history; resume attaches without replay."""
    _, chome, project = home_dirs()
    write_config(chome, 'permission.rules = [\'confirm WriteFile "acp-approved.txt"\']\n')
    fixture = os.path.join(BASE, 'seq-load-replay.json')

    def set_fixture(responses):
        with open(fixture, 'w') as f:
            json.dump({"responses": responses}, f)

    def text_response(text):
        return [{"kind": "text_delta", "text": text},
                {"kind": "message_end", "finish_reason": "stop", "done": True}]

    # Seed an actual user/tool/assistant conversation through the shipped host.
    set_fixture(scenario_seq()["responses"])
    env = dict(os.environ, CODE888_HOME=chome, CODE888_ACP_PROVIDER='replay',
               CODE888_REPLAY_FIXTURE=fixture)
    c = Client(env)
    sid = ''
    try:
        c.request("initialize", {"protocolVersion": 1})
        r = c.request("session/new", {"cwd": project, "mcpServers": []})
        sid = r["result"]["sessionId"]
        doc, seed_updates, permission, seed_docs = run_prompt(c, sid, 2, "hello", "allow_once")
        if doc.get("result", {}).get("stopReason") != "end_turn":
            fail(f"restore seed prompt: {doc}")
        if permission is None or seed_updates != ['writing ', 'file', 'done']:
            fail(f"restore seed tool flow: permission={permission}, updates={seed_updates}")
        approved = os.path.join(project, 'acp-approved.txt')
        if not os.path.exists(approved) or open(approved).read() != 'acp-write-ok':
            fail('restore seed tool did not write expected contents')
        c.close()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()

    event_files = glob.glob(os.path.join(chome, "sessions", "*", sid,
                                         "events.jsonl"))
    if len(event_files) != 1:
        fail(f"fresh-load seed event file count: {event_files}")
        event_path, before_events = None, None
    else:
        event_path = event_files[0]
        with open(event_path, "rb") as f:
            before_events = f.read()

    # A historical write must stay a display fact even after the file changes.
    with open(approved, 'w') as f:
        f.write('external-edit-must-survive-load')
    seed_tools = [d['params']['update'] for d in seed_docs
                  if d.get('method') == 'session/update'
                  and d['params']['update'].get('sessionUpdate') in ('tool_call', 'tool_call_update')]
    # A new process restores from disk. The response is held until replay ends.
    set_fixture([text_response('after load')])
    c2 = Client(env)
    try:
        c2.request("initialize", {"protocolVersion": 1})
        r, history, unexpected = c2.request_with_updates(
            "session/load", {"sessionId": sid, "cwd": project})
        if "result" not in r:
            fail(f"fresh-process load: {r}")
        projected = [(u.get("params", {}).get("update", {}).get("sessionUpdate"),
                      (u.get("params", {}).get("update", {}).get("content", {}).get("text")
                       if isinstance(u.get("params", {}).get("update", {}).get("content"), dict) else None))
                     for u in history]
        expected = [("user_message_chunk", "hello"),
                    ("agent_message_chunk", "writing file"),
                    ("tool_call", None), ("tool_call_update", None),
                    ("agent_message_chunk", "done")]
        if projected != expected:
            fail(f"fresh-process load history: expected {expected}, got {projected}")
        if unexpected:
            fail(f"session/load emitted unexpected non-history requests: {unexpected}")
        if history and history[-2]["params"]["update"].get("status") != "completed":
            fail(f"restored tool result not completed: {history[-2]}")
        restored_tools = [d['params']['update'] for d in history
                          if d['params']['update'].get('sessionUpdate') in ('tool_call', 'tool_call_update')]
        if restored_tools != seed_tools:
            fail(f"restored tools/diff differ from committed live facts: {restored_tools}")
        if any(d['params']['sessionId'] != sid for d in history):
            fail('history routed to a different session')
        message_ids = [d['params']['update'].get('messageId') for d in history
                       if d['params']['update']['sessionUpdate'].endswith('_chunk')]
        if any(not i for i in message_ids) or len(set(message_ids)) != 3:
            fail(f'history lost distinct message identities: {message_ids}')
        repeated, repeated_history, extra = c2.request_with_updates(
            'session/load', {'sessionId': sid, 'cwd': project})
        if repeated.get('result') != {} or repeated_history != history or extra:
            fail('warm load did not reproduce the same immutable transcript')
        if event_path is not None:
            with open(event_path, "rb") as f:
                if f.read() != before_events:
                    fail("session/load changed the persisted event stream")
        approved = os.path.join(project, 'acp-approved.txt')
        if not os.path.exists(approved) or open(approved).read() != 'external-edit-must-survive-load':
            fail('session/load repeated the historical write')
        doc, updates, _, _ = run_prompt(c2, sid, 100, "after load", None)
        if doc.get("result", {}).get("stopReason") != "end_turn" or updates != ['after load']:
            fail(f"fresh-process post-load prompt: {doc}, {updates}")
        c2.close()
    finally:
        if c2.proc.poll() is None:
            c2.proc.kill()

    # Resume restores executable context while leaving transcript replay to load.
    set_fixture([text_response('after resume')])
    c3 = Client(env)
    try:
        r = c3.request("initialize", {"protocolVersion": 1})
        if "resume" not in r["result"]["agentCapabilities"].get(
                "sessionCapabilities", {}):
            fail("resume: initialize capability missing")
        r, history, unexpected = c3.request_with_updates(
            "session/resume", {"sessionId": sid, "cwd": project})
        if "result" not in r:
            fail(f"fresh-process resume: {r}")
        if history or unexpected:
            fail(f"session/resume unexpectedly emitted updates/requests: {history}, {unexpected}")
        doc, updates, _, _ = run_prompt(c3, sid, 3, "after resume", None)
        if doc.get("result", {}).get("stopReason") != "end_turn" or updates != ['after resume']:
            fail(f"fresh-process post-resume prompt: {doc}, {updates}")
        c3.close()
    finally:
        if c3.proc.poll() is None:
            c3.proc.kill()

def check_long_load_cancellation(env, sid, project, event_path, meta_path,
                                 before_events, before_meta, expected):
    """Use pipe backpressure to retain a real host during cancel and EOF.

    Deterministic scheduling/identity races have event-barrier Pascal tests.
    The short pause here lets a 4105-frame load fill the OS pipe while the
    client deliberately stops reading; it is not a latency assertion.
    """
    def assert_unchanged():
        for path, original in ((event_path, before_events), (meta_path, before_meta)):
            with open(path, 'rb') as f:
                if f.read() != original:
                    raise AssertionError('cancelled history changed persisted bytes')

    c = Client(env)
    try:
        c.request('initialize', {'protocolVersion': 1})
        c.send({'id': 'load-cancel', 'method': 'session/load',
                'params': {'sessionId': sid, 'cwd': project}})
        first = c.read('first replay frame')
        if first.get('method') != 'session/update':
            raise AssertionError(f'load did not begin replay: {first}')
        time.sleep(0.05)
        c.send({'method': '$/cancel_request', 'params': {'requestId': 'load-cancel'}})
        c.send({'id': 'reader-alive', 'method': 'initialize',
                'params': {'protocolVersion': 1}})
        seen, prefix = {}, [first]
        while len(seen) < 2:
            doc = c.read('cancel and reader response')
            if doc.get('method') == 'session/update':
                prefix.append(doc)
            elif doc.get('id') in ('load-cancel', 'reader-alive'):
                seen[doc['id']] = doc
            else:
                raise AssertionError(f'unexpected load cancel frame: {doc}')
        if seen['load-cancel'].get('error', {}).get('code') != -32800:
            raise AssertionError(f'load cancellation result: {seen}')
        if not 0 < len(prefix) < len(expected):
            raise AssertionError(f'load did not stop within history: {len(prefix)}')
        for index, frame in enumerate(prefix):
            update = frame['params']['update']
            if update.get('messageId') != expected[index][0]:
                raise AssertionError(f'cancelled prefix lost order at {index}')
        if 'result' not in seen['reader-alive']:
            raise AssertionError('reader request failed during load')
        absent, _, _, _ = run_prompt(c, sid, 900, 'must remain unloaded', None)
        if absent.get('error', {}).get('code') != -32603:
            raise AssertionError('cancelled fresh load published owner')
        assert_unchanged()
        c.send({'method': '$/cancel_request', 'params': {'requestId': 'load-cancel'}})
        complete, history, extra = c.request_with_updates(
            'session/load', {'sessionId': sid, 'cwd': project})
        if complete.get('result') != {} or len(history) != len(expected) or extra:
            raise AssertionError('retry after cancel failed complete replay')
        # A cancelled warm replay preserves the already attached runtime.
        c.send({'id': 'warm-cancel', 'method': 'session/load',
                'params': {'sessionId': sid, 'cwd': project}})
        first = c.read('warm replay frame')
        if first.get('method') != 'session/update':
            raise AssertionError(f'warm replay failed: {first}')
        time.sleep(0.05)
        c.send({'method': '$/cancel_request', 'params': {'requestId': 'warm-cancel'}})
        while True:
            doc = c.read('warm cancellation')
            if doc.get('id') == 'warm-cancel':
                break
        if doc.get('error', {}).get('code') != -32800:
            raise AssertionError(f'warm load cancellation failed: {doc}')
        attached, silent, extra = c.request_with_updates(
            'session/resume', {'sessionId': sid, 'cwd': project})
        if attached.get('result') != {} or silent or extra:
            raise AssertionError('warm cancellation lost owner or silent resume')
        assert_unchanged()
        c.close()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()
            c.proc.wait(timeout=10)

    c = Client(env)
    try:
        c.request('initialize', {'protocolVersion': 1})
        sibling = c.request('session/new', {'cwd': project})['result']['sessionId']
        c.send({'id': 910, 'method': 'session/load',
                'params': {'sessionId': sid, 'cwd': project}})
        first = c.read('EOF first replay frame')
        if first.get('method') != 'session/update':
            raise AssertionError(f'EOF load failed before replay: {first}')
        c.send({'id': 911, 'method': 'session/resume',
                'params': {'sessionId': sibling, 'cwd': project}})
        c.proc.stdin.close()
        # EOF grace is 2 seconds. Keep the stdout pipe full across that grace.
        time.sleep(2.3)
        results = {}
        for line in c.proc.stdout:
            doc = json.loads(line)
            if doc.get('id') in (910, 911):
                results[doc['id']] = doc
        rc = c.proc.wait(timeout=20)
        if rc != 0:
            raise AssertionError(f'load EOF exit {rc}: {c.proc.stderr.read()[-400:]}')
        if any(results.get(i, {}).get('error', {}).get('code') != -32800
               for i in (910, 911)):
            raise AssertionError(f'EOF failed to cancel active load and queued resume: {results}')
        assert_unchanged()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()
            c.proc.wait(timeout=10)
    print('ok: acp load-cancel (fresh/warm/retry/reader/EOF)')


def scenario_load_long_history(target_messages=2105, verify_rejections=True):
    """Fresh stdio load replays the entire semantic transcript across pages."""
    _, chome, project = home_dirs()
    write_config(chome)
    fixture = os.path.join(BASE, 'seq-load-long-history.json')

    def set_fixture(text):
        with open(fixture, 'w') as f:
            json.dump({"responses": [[
                {"kind": "text_delta", "text": text},
                {"kind": "message_end", "finish_reason": "stop", "done": True},
            ]]}, f)

    env = dict(os.environ, CODE888_HOME=chome, CODE888_ACP_PROVIDER='replay',
               CODE888_REPLAY_FIXTURE=fixture)
    set_fixture('seed')
    c = Client(env)
    try:
        c.request('initialize', {'protocolVersion': 1})
        sid = c.request('session/new', {'cwd': project})['result']['sessionId']
        response, _, _, _ = run_prompt(c, sid, 2, 'seed user', None)
        if response.get('result', {}).get('stopReason') != 'end_turn':
            raise AssertionError(f'long-history seed prompt failed: {response}')
        c.close()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()

    event_path, = glob.glob(os.path.join(chome, 'sessions', '*', sid,
                                         'events.jsonl'))
    with open(event_path) as f:
        events = [json.loads(line) for line in f if line.strip()]
    messages = [e for e in events if e.get('kind') == 'message_appended']
    seed_user = next(e for e in messages if e['payload'].get('role') == 'user')
    template = json.loads(json.dumps(seed_user))
    expected = [(e['payload']['id'], e['payload']['role'],
                 e['payload']['parts'][0].get('text', '')) for e in messages]
    while len(expected) < target_messages:
        index = len(expected) + 1
        event = json.loads(json.dumps(template))
        event['id'] = f'r34-long-event-{index}'
        event['ts'] = f'2026-12-12T00:00:{index % 60:02d}Z'
        event['source'] = 'r34-test'
        event['payload']['id'] = f'r34-long-message-{index}'
        event['payload']['parts'] = [dict(event['payload']['parts'][0],
                                           text=f'history-{index}')]
        events.append(event)
        expected.append((event['payload']['id'], 'user', f'history-{index}'))
    with open(event_path, 'w') as f:
        for event in events:
            f.write(json.dumps(event, separators=(',', ':')) + '\n')
    meta_path = os.path.join(os.path.dirname(event_path), 'meta.json')
    with open(meta_path) as f:
        meta = json.load(f)
    meta['event_count'] = len(events)
    meta['message_count'] = target_messages
    with open(meta_path, 'w') as f:
        json.dump(meta, f, separators=(',', ':'))
    with open(event_path, 'rb') as f:
        before_events = f.read()
    with open(meta_path, 'rb') as f:
        before_meta = f.read()

    set_fixture('after long load')
    if target_messages == 4105:
        check_long_load_cancellation(env, sid, project, event_path, meta_path,
                                     before_events, before_meta, expected)
    c2 = Client(env)
    try:
        c2.request('initialize', {'protocolVersion': 1})
        response, history, unexpected = c2.request_with_updates(
            'session/load', {'sessionId': sid, 'cwd': project})
        if response.get('result') != {}:
            raise AssertionError(f'long-history session/load response: {response}')
        if unexpected:
            raise AssertionError(f'long-history load emitted other requests: {unexpected}')
        projected = []
        for frame in history:
            update = frame.get('params', {}).get('update', {})
            kind = update.get('sessionUpdate')
            role = 'user' if kind == 'user_message_chunk' else (
                'assistant' if kind == 'agent_message_chunk' else None)
            content = update.get('content', {})
            projected.append((update.get('messageId'), role, content.get('text')))
            if frame.get('params', {}).get('sessionId') != sid:
                raise AssertionError('long-history update routed to another session')
        if projected != expected:
            first_diff = next((i for i, pair in enumerate(zip(projected, expected))
                               if pair[0] != pair[1]), min(len(projected), len(expected)))
            raise AssertionError(
                f'long-history replay mismatch at {first_diff}: '
                f'expected {len(expected)} updates, got {len(projected)}')
        with open(event_path, 'rb') as f:
            if f.read() != before_events:
                raise AssertionError('long-history load changed the event stream')
        with open(meta_path, 'rb') as f:
            if f.read() != before_meta:
                raise AssertionError('long-history load changed session metadata')
        response, updates, _, _ = run_prompt(c2, sid, 100, 'after long load', None)
        if (response.get('result', {}).get('stopReason') != 'end_turn'
                or updates != ['after long load']):
            raise AssertionError(f'post-load prompt failed: {response}, {updates}')
        c2.close()
    finally:
        if c2.proc.poll() is None:
            c2.proc.kill()

    if not verify_rejections:
        return

    # Exercise multi-batch success and whole-request rejection in fresh hosts.
    for kind, count, text, metadata, error in (
            ('updates', 4097, 'x', None, None),
            ('total-updates', 65537, 'x', None, 'total update limit'),
            ('total-encoded', 170, 'x', None, 'total encoded byte limit'),
            ('source', 3, 'x', 'm' * ((4 * 1024 * 1024 // 3) + 100),
             None),
            ('encoded', 2, '"' * 1100000, None, None),
            ('payload', 6505, 'x', None, 'message payload')):
        rejected = []
        for index in range(count):
            event = json.loads(json.dumps(template))
            event['id'] = f'r34-{kind}-event-{index}'
            event['payload']['id'] = f'r34-{kind}-message-{index}'
            event['payload']['parts'][0]['text'] = text
            if metadata is not None:
                event['payload']['parts'][0]['metadata'] = {'blob': metadata}
            if kind == 'total-encoded':
                event['payload']['id'] = 'i' * 2048 + str(index)
                part = event['payload']['parts'][0]
                event['payload']['parts'] = [dict(part) for _ in range(200)]
            if kind == 'payload' and index == 4096:
                event['payload']['role'] = 'wizard'
            rejected.append(event)
        with open(event_path, 'w') as f:
            for event in rejected:
                f.write(json.dumps(event, separators=(',', ':')) + '\n')
        meta['event_count'] = len(rejected)
        meta['message_count'] = count
        with open(meta_path, 'w') as f:
            json.dump(meta, f, separators=(',', ':'))
        with open(event_path, 'rb') as f:
            rejected_before = f.read()
        c3 = Client(env)
        try:
            c3.request('initialize', {'protocolVersion': 1})
            response, history, unexpected = c3.request_with_updates(
                'session/load', {'sessionId': sid, 'cwd': project})
            if error is None:
                if response.get('result') != {} or unexpected or len(history) != count:
                    raise AssertionError(f'{kind} multi-batch history failed: {response}, {len(history)}')
                for index, frame in enumerate(history):
                    update = frame['params']['update']
                    if (frame['params']['sessionId'] != sid
                            or update.get('messageId') != f'r34-{kind}-message-{index}'
                            or update.get('content', {}).get('text') != text):
                        raise AssertionError(f'{kind} ordered replay mismatch at {index}')
                resume, silent, other = c3.request_with_updates(
                    'session/resume', {'sessionId': sid, 'cwd': project})
                if resume.get('result') != {} or silent or other:
                    raise AssertionError(f'{kind} resume was not silent')
            else:
                if (response.get('error', {}).get('code') != -32602 or history
                        or unexpected or error not in response['error'].get('message', '')):
                    raise AssertionError(f'{kind} history was not atomically rejected: {response}')
                response, _, _, _ = run_prompt(c3, sid, 100, 'must remain unloaded', None)
                if response.get('error', {}).get('code') != -32603:
                    raise AssertionError(f'{kind} failed load registered an owner: {response}')
            with open(event_path, 'rb') as f:
                if f.read() != rejected_before:
                    raise AssertionError(f'{kind} history load changed WAL')
            c3.close()
        finally:
            if c3.proc.poll() is None:
                c3.proc.kill()


def scenario_load_rejected_snapshot():
    """Rejected fresh snapshot emits no history and publishes no runtime."""
    _, chome, project = home_dirs()
    write_config(chome)
    env = dict(os.environ, CODE888_HOME=chome)
    c = Client(env)
    try:
        c.request('initialize', {'protocolVersion': 1})
        sid = c.request('session/new', {'cwd': project})['result']['sessionId']
        response, _, _, _ = run_prompt(c, sid, 100, 'seed', None)
        if response.get('result', {}).get('stopReason') != 'end_turn':
            raise AssertionError(f'oversize seed failed: {response}')
        c.close()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()
    event_path, = glob.glob(os.path.join(chome, 'sessions', '*', sid, 'events.jsonl'))
    with open(event_path) as f:
        events = [json.loads(line) for line in f if line.strip()]
    user = next(e['payload'] for e in events if e.get('kind') == 'message_appended'
                and e['payload'].get('role') == 'user')
    user['parts'][0]['text'] = 'x' * (4 * 1024 * 1024)
    with open(event_path, 'w') as f:
        for event in events:
            f.write(json.dumps(event) + '\n')
    with open(event_path, 'rb') as f:
        before = f.read()
    c2 = Client(env)
    try:
        c2.request('initialize', {'protocolVersion': 1})
        r, history, unexpected = c2.request_with_updates(
            'session/load', {'sessionId': sid, 'cwd': project})
        if (r.get('error', {}).get('code') != -32602 or history or unexpected
                or 'budget' not in r['error'].get('message', '')):
            raise AssertionError(f'oversize snapshot not atomically rejected: {r}')
        r, _, _, _ = run_prompt(c2, sid, 100, 'must remain unloaded', None)
        if r.get('error', {}).get('code') != -32603:
            raise AssertionError(f'failed replay still registered runtime: {r}')
        with open(event_path, 'rb') as f:
            if f.read() != before:
                raise AssertionError('failed replay changed persisted messages')
        c2.close()
    finally:
        if c2.proc.poll() is None:
            c2.proc.kill()


def scenario_close_lifecycle():
    """Close uses the real host, including an active permission barrier."""
    home, chome, project = home_dirs()
    write_config(chome, 'permission.rules = '
                        '["confirm WriteFile \\"acp-approved.txt\\""]\n')
    fixture = os.path.join(BASE, "seq-close.json")
    with open(fixture, "w") as f:
        json.dump(scenario_seq(), f)
    env = dict(os.environ, CODE888_HOME=chome,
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
        deletable = c.request("session/new", {"cwd": project, "mcpServers": []})["result"]["sessionId"]
        delete_dir = persisted_session_dir(chome, deletable)
        if c.request("session/delete", {"sessionId": deletable}).get("result") != {} or os.path.exists(delete_dir):
            raise AssertionError("idle session did not delete during another permission wait")
        queued = c.request("session/new", {"cwd": project, "mcpServers": []})["result"]["sessionId"]
        c.send({"jsonrpc": "2.0", "id": 701, "method": "session/prompt",
                "params": {"sessionId": queued,
                           "prompt": [{"type": "text", "text": "queued"}]}})
        guarded = {target: snapshot_files(persisted_session_dir(chome, target))
                   for target in (sid, queued)}
        for target in (sid, queued):
            for method in ('session/close', 'session/delete', 'session/load', 'session/resume'):
                r, updates, unexpected = c.request_with_updates(
                    method, {"sessionId": target, "cwd": project})
                if r.get("error", {}).get("code") != -32000 or updates or unexpected:
                    raise AssertionError(f"active/queued session {method} was allowed: {r}")
            if snapshot_files(persisted_session_dir(chome, target)) != guarded[target]:
                raise AssertionError("busy lifecycle rejection changed session files")
        # A sibling load shares the single worker and queues behind the turn.
        # The reader still handles initialize and the permission reply.
        load_id = c.next_id
        c.next_id += 1
        c.send({'id': load_id, 'method': 'session/load',
                'params': {'sessionId': idle, 'cwd': project}})
        if 'result' not in c.request('initialize', {'protocolVersion': 1}):
            raise AssertionError('reader failed while sibling load queued')
        c.send({"jsonrpc": "2.0", "id": pending["id"],
                "result": {"outcome": {"outcome": "selected", "optionId": "allow_once"}}})
        finished = set()
        while finished != {700, 701, load_id}:
            doc = c.read("settled prompts and sibling load")
            if doc.get('method') == 'session/update' and doc['params']['sessionId'] == idle:
                raise AssertionError('empty sibling load emitted history')
            if doc.get('id') == load_id:
                if doc.get('result') != {}:
                    raise AssertionError(f'sibling load failed after permission: {doc}')
                finished.add(load_id)
            elif doc.get("id") in (700, 701) and ("result" in doc or "error" in doc):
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


def persisted_session_dir(chome, sid):
    paths = glob.glob(os.path.join(chome, "sessions", "*", sid))
    if len(paths) != 1:
        raise AssertionError(f"expected one persisted session for {sid}: {paths}")
    return paths[0]


def snapshot_files(directory):
    files = {}
    for root, _, names in os.walk(directory):
        for name in names:
            path = os.path.join(root, name)
            with open(path, "rb") as f:
                files[os.path.relpath(path, directory)] = f.read()
    return files


def assert_delete_audit(chome, sid, reason, ok):
    path = os.path.join(chome, "sessions", "gc-audit.jsonl")
    with open(path) as f:
        rows = [json.loads(line) for line in f if line.strip()]
    if not any(row.get("action") == "delete" and row.get("session") == sid
               and row.get("reason") == reason and row.get("ok") is ok for row in rows):
        raise AssertionError(f"missing delete audit: {sid}, {reason}, {ok}")
    if os.stat(path).st_mode & 0o777 != 0o600:
        raise AssertionError("delete audit permissions differ from 0600")


def scenario_delete_lifecycle():
    home, chome, project = home_dirs()
    write_config(chome)
    env = dict(os.environ, CODE888_HOME=chome, CODE888_ACP_PROVIDER="fake")
    c = Client(env)
    deleted_dirs = []
    try:
        caps = c.request("initialize", {"protocolVersion": 1})["result"]["agentCapabilities"]
        if caps.get("sessionCapabilities", {}).get("delete") != {}:
            raise AssertionError("delete capability missing")
        sid = c.request("session/new", {"cwd": project, "mcpServers": []})["result"]["sessionId"]
        keep = c.request("session/new", {"cwd": project, "mcpServers": []})["result"]["sessionId"]
        doc, _, _, _ = run_prompt(c, sid, 800, "record history before delete", None)
        if doc.get("result", {}).get("stopReason") != "end_turn":
            raise AssertionError(f"delete seed prompt failed: {doc}")
        directory = persisted_session_dir(chome, sid)
        keep_dir = persisted_session_dir(chome, keep)
        keep_before = snapshot_files(keep_dir)
        before = snapshot_files(directory)
        # Notifications are ignored; explicit null ids are invalid requests.
        c.send({"jsonrpc": "2.0", "method": "session/delete", "params": {"sessionId": sid}})
        if c.request("session/load", {"sessionId": sid, "cwd": project}).get("result") != {}:
            raise AssertionError("notification delete disturbed persisted history")
        c.send({"jsonrpc": "2.0", "id": None, "method": "session/delete",
                "params": {"sessionId": sid}})
        null_id = c.read("null id delete rejection")
        if null_id.get("error", {}).get("code") != -32600:
            raise AssertionError(f"null request id delete was accepted: {null_id}")
        for params in ({}, {"sessionId": None}, {"sessionId": 42},
                       {"sessionId": ""}, {"sessionId": "../escape"}):
            response = c.request("session/delete", params)
            if response.get("error", {}).get("code") != -32602:
                raise AssertionError(f"invalid delete params: {response}")
        if snapshot_files(directory) != before:
            raise AssertionError("invalid delete mutated target history")
        # Populate the real cached index before deleting an owned session.
        listing = subprocess.run([BIN, "session", "list", "--format", "json"],
                                 cwd=project, env=env, text=True, capture_output=True, timeout=30)
        if listing.returncode != 0 or sid not in listing.stdout:
            raise AssertionError(f"index seed failed: {listing.returncode}: {listing.stdout} {listing.stderr}")
        checkpoint = os.path.join(directory, "checkpoints")
        os.makedirs(checkpoint)
        with open(os.path.join(checkpoint, "fixture.json"), "w") as f:
            f.write("{}")
        if c.request("session/delete", {"sessionId": sid}).get("result") != {}:
            raise AssertionError("owned idle session delete failed")
        if os.path.exists(directory):
            raise AssertionError("delete retained session/checkpoints")
        deleted_dirs.append(directory)
        assert_delete_audit(chome, sid, "explicit", True)
        for root, _, names in os.walk(os.path.join(chome, "sessions")):
            for name in names:
                if name.startswith("index.json"):
                    with open(os.path.join(root, name)) as f:
                        if sid in f.read():
                            raise AssertionError("deleted id survived cached index cleanup")
        for target in (sid, sid, "acp-unknown-id"):
            if c.request("session/delete", {"sessionId": target}).get("result") != {}:
                raise AssertionError("repeated/unknown delete is not idempotent")
        for method in ("session/load", "session/resume"):
            if c.request(method, {"sessionId": sid, "cwd": project}).get("error", {}).get("code") != -32602:
                raise AssertionError(f"deleted session still {method}s")
        doc, _, _, _ = run_prompt(c, sid, 801, "deleted session", None)
        if doc.get("error", {}).get("code") != -32603:
            raise AssertionError("deleted runtime still accepts prompts")
        if snapshot_files(keep_dir) != keep_before:
            raise AssertionError("delete mutated unrelated session")
        doc, _, _, _ = run_prompt(c, keep, 802, "unrelated session continues", None)
        if doc.get("result", {}).get("stopReason") != "end_turn":
            raise AssertionError("delete disturbed unrelated prompt")
        c.close()
        if any(os.path.exists(path) for path in deleted_dirs):
            raise AssertionError("EOF resurrected deleted history")
    finally:
        if c.proc.poll() is None:
            c.proc.kill()
            c.proc.wait(timeout=10)


def scenario_delete_external_lease():
    import fcntl
    home, chome, project = home_dirs()
    write_config(chome)
    env = dict(os.environ, CODE888_HOME=chome, CODE888_ACP_PROVIDER="fake")
    c = Client(env)
    try:
        sid = c.request("session/new", {"cwd": project, "mcpServers": []})["result"]["sessionId"]
        doc, _, _, _ = run_prompt(c, sid, 809, "persist before external lease", None)
        if doc.get("result", {}).get("stopReason") != "end_turn":
            raise AssertionError(f"external lease seed prompt failed: {doc}")
        directory = persisted_session_dir(chome, sid)
        if c.request("session/close", {"sessionId": sid}).get("result") != {}:
            raise AssertionError("could not settle external lease fixture")
        # A fixed historical timestamp catches accidental refreshes within one second.
        meta_path = os.path.join(directory, "meta.json")
        with open(meta_path) as f:
            meta = json.load(f)
        meta["updated_at"] = "2000-01-01T00:00:00"
        with open(meta_path, "w") as f:
            json.dump(meta, f, separators=(",", ":"))
        if c.request("session/resume", {"sessionId": sid, "cwd": project}).get("result") != {}:
            raise AssertionError("could not resume external lease fixture")
        before = snapshot_files(directory)
        if json.loads(before["meta.json"])["updated_at"] != meta["updated_at"]:
            raise AssertionError("resume refreshed historical timestamp")
        with open(os.path.join(directory, ".session.lock"), "a+") as lease:
            fcntl.flock(lease, fcntl.LOCK_SH)
            response = c.request("session/delete", {"sessionId": sid})
            if response.get("error", {}).get("code") != -32000:
                raise AssertionError(f"external lease did not refuse delete: {response}")
            if snapshot_files(directory) != before:
                raise AssertionError("external lease refusal changed session files")
            assert_delete_audit(chome, sid, "active", False)
            doc, _, _, _ = run_prompt(c, sid, 810, "detached after refused delete", None)
            if doc.get("error", {}).get("code") != -32603:
                raise AssertionError("failed physical delete retained stale ACP owner")
            # Refusal preserves recoverable history; load remains an explicit action.
            if c.request("session/resume", {"sessionId": sid, "cwd": project}).get("result") != {}:
                raise AssertionError("external lease refusal lost recoverable history")
        if c.request("session/delete", {"sessionId": sid}).get("result") != {} or os.path.exists(directory):
            raise AssertionError("delete retry failed after external lease released")
        c.close()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()
            c.proc.wait(timeout=10)


def scenario_delete_unloaded():
    home, chome, project = home_dirs()
    write_config(chome)
    env = dict(os.environ, CODE888_HOME=chome, CODE888_ACP_PROVIDER="fake")
    c = Client(env)
    try:
        sid = c.request("session/new", {"cwd": project, "mcpServers": []})["result"]["sessionId"]
        directory = persisted_session_dir(chome, sid)
        before = snapshot_files(directory)
        if c.request("session/close", {"sessionId": sid}).get("result") != {}:
            raise AssertionError("close before delete failed")
        if snapshot_files(directory) != before:
            raise AssertionError("close changed persisted history")
        c.close()
        c = Client(env)
        duplicate = os.path.join(chome, "sessions", "ambiguous-workspace", sid)
        shutil.copytree(directory, duplicate)
        response = c.request("session/delete", {"sessionId": sid})
        if response.get("error", {}).get("code") != -32602:
            raise AssertionError(f"ambiguous disk-only id was deleted: {response}")
        if snapshot_files(directory) != before or snapshot_files(duplicate) != before:
            raise AssertionError("ambiguous delete changed either workspace")
        # Reattach the exact workspace: its owner disambiguates the target.
        if c.request("session/resume", {"sessionId": sid, "cwd": project}).get("result") != {}:
            raise AssertionError("could not reattach known workspace")
        if c.request("session/delete", {"sessionId": sid}).get("result") != {}:
            raise AssertionError("owner did not disambiguate delete")
        if os.path.exists(directory) or snapshot_files(duplicate) != before:
            raise AssertionError("owned delete crossed workspace boundary")
        # Now unique, the other workspace can be deleted without loading it.
        if c.request("session/delete", {"sessionId": sid}).get("result") != {} or os.path.exists(duplicate):
            raise AssertionError("disk-only unique delete failed")
        c.close()
    finally:
        if c.proc.poll() is None:
            c.proc.kill()
            c.proc.wait(timeout=10)


def scenario_delete_storage_failure():
    home, chome, project = home_dirs()
    write_config(chome)
    env = dict(os.environ, CODE888_HOME=chome, CODE888_ACP_PROVIDER="fake")
    c = Client(env)
    directory = None
    try:
        sid = c.request("session/new", {"cwd": project, "mcpServers": []})["result"]["sessionId"]
        directory = persisted_session_dir(chome, sid)
        if c.request("session/close", {"sessionId": sid}).get("result") != {}:
            raise AssertionError("could not close storage failure fixture")
        before = snapshot_files(directory)
        os.chmod(directory, 0o500)
        response = c.request("session/delete", {"sessionId": sid})
        if response.get("error", {}).get("code") != -32603:
            raise AssertionError(f"storage failure did not return internal error: {response}")
        if snapshot_files(directory) != before:
            raise AssertionError("unwritable directory failure changed session files")
        assert_delete_audit(chome, sid, "explicit", False)
        os.chmod(directory, 0o700)
        if c.request("session/delete", {"sessionId": sid}).get("result") != {} or os.path.exists(directory):
            raise AssertionError("delete retry failed after permissions repaired")
        c.close()
    finally:
        if directory and os.path.isdir(directory):
            os.chmod(directory, 0o700)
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
    env = dict(os.environ, CODE888_HOME=chome,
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


def run_raw_acp(env, payload):
    proc = subprocess.Popen(
        [BIN, "acp"], cwd=ROOT, env=env,
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    WORK["proc"] = proc
    try:
        out, err = proc.communicate(payload, timeout=30)
        return proc.returncode, out, err
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait(timeout=10)
        WORK["proc"] = None


def run_open_stdin_overflow(env, payload):
    proc = subprocess.Popen(
        [BIN, "acp"], cwd=ROOT, env=env,
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    WORK["proc"] = proc
    try:
        try:
            proc.stdin.write(payload)
            proc.stdin.flush()
        except BrokenPipeError:
            pass
        rc = proc.wait(timeout=10)
        out = proc.stdout.read()
        err = proc.stderr.read()
        return rc, out, err
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait(timeout=10)
        WORK["proc"] = None


def initialize_frame(frame_bytes, request_id, ending=b"\n"):
    doc = {"jsonrpc": "2.0", "id": request_id, "method": "initialize",
           "params": {"protocolVersion": 1}}
    body = json.dumps(doc, separators=(",", ":")).encode("utf-8")
    raw_size = frame_bytes - (1 if ending == b"\r\n" else 0)
    if len(body) > raw_size:
        raise AssertionError("initialize fixture exceeds target frame size")
    return body + b" " * (raw_size - len(body)) + ending


def dense_array_request(item_count, request_id=804):
    prefix = (b'{"jsonrpc":"2.0","id":' + str(request_id).encode()
              + b',"method":"no/such","params":[')
    if item_count < 0:
        raise AssertionError("dense array item count must be non-negative")
    body = prefix + b"0," * max(0, item_count - 1)
    if item_count:
        body += b"0"
    body += b"]}"
    if len(body) > 4 * 1024 * 1024:
        raise AssertionError(
            f"dense JSON fixture exceeds ACP frame cap: {len(body)} bytes")
    return body + b"\n"


def scenario_parser_allocation_budget():
    """A dense frame over the parser allocation cap fails, then the process recovers."""
    _, chome, _ = home_dirs()
    write_config(chome)
    env = dict(os.environ, CODE888_HOME=chome)
    client = Client(env)
    try:
        dense = dense_array_request(PARSER_BUDGET_DENSE_ITEMS)
        expected_bytes = PARSER_BUDGET_DENSE_ITEMS * 2 + 57
        if len(dense) != expected_bytes:
            raise AssertionError(f"dense JSON fixture size drifted: {len(dense)}")
        client.proc.stdin.write(dense.decode("ascii"))
        client.proc.stdin.flush()
        rejected = client.read("parser allocation budget error")
        if rejected.get("id") is not None:
            raise AssertionError(
                f"incomplete JSON-RPC envelope must use null ID: {rejected}")
        error = rejected.get("error", {})
        if error.get("code") != -32000 or error.get("message") != (
                "JSON parser allocation budget exceeded"):
            raise AssertionError(f"dense frame was not resource-rejected: {rejected}")

        client.send({"jsonrpc": "2.0", "id": 805,
                     "method": "initialize", "params": {"protocolVersion": 1}})
        recovered = client.read("valid request after parser budget rejection")
        if recovered.get("id") != 805 or recovered.get("result", {}).get(
                "protocolVersion") != 1:
            raise AssertionError(f"ACP process did not recover after budget rejection: {recovered}")
        client.close()
    finally:
        if client.proc.poll() is None:
            client.proc.kill()
            client.proc.wait(timeout=10)


def scenario_input_frame_budget():
    """Exercise byte caps, CRLF accounting, chunk boundaries and EOF framing."""
    home, chome, project = home_dirs()
    write_config(chome)
    env = dict(os.environ, CODE888_HOME=chome)

    small_one = json.dumps({"jsonrpc": "2.0", "id": 3, "method": "initialize",
                            "params": {"protocolVersion": 1}}, separators=(",", ":")).encode()
    small_two = json.dumps({"jsonrpc": "2.0", "id": 4, "method": "initialize",
                            "params": {"protocolVersion": 1}}, separators=(",", ":")).encode()
    eof_frame = json.dumps({"jsonrpc": "2.0", "id": 5, "method": "initialize",
                            "params": {"protocolVersion": 1}}, separators=(",", ":")).encode()
    accepted = (initialize_frame(4 * 1024 * 1024, 1)
                + initialize_frame(4 * 1024 * 1024, 2, b"\r\n")
                + small_one + b"\n" + small_two + b"\n" + eof_frame)
    rc, out, err = run_raw_acp(env, accepted)
    if rc != 0:
        raise AssertionError(f"exact LF/CRLF/EOF frames exited {rc}: {err[-300:]!r}")
    docs = [json.loads(line) for line in out.splitlines()]
    if [doc.get("id") for doc in docs] != [1, 2, 3, 4, 5]:
        raise AssertionError(f"exact and coalesced frames were lost/reordered: {docs}")
    if any(doc.get("result", {}).get("protocolVersion") != 1 for doc in docs):
        raise AssertionError("valid boundary frames did not reach initialize")

    over_errors = []
    for label, ending in (("complete LF", b"\n"),
                          ("complete CRLF", b"\r\n"),
                          ("EOF without LF", b"")):
        over = initialize_frame(4 * 1024 * 1024 + 1, 6, ending)
        rc, out, err = run_raw_acp(env, over)
        if rc != 2 or out or b"frame" not in err.lower():
            over_errors.append(
                f"{label}: rc={rc}, stdout={len(out)} bytes, stderr={err[-300:]!r}")
    if over_errors:
        raise AssertionError("; ".join(over_errors))

    over = initialize_frame(4 * 1024 * 1024 + 1, 7, b"")
    rc, out, err = run_open_stdin_overflow(env, over)
    if rc != 2 or out or b"frame" not in err.lower():
        raise AssertionError(
            "open stdin without LF must stop at frame cap: "
            f"rc={rc}, stdout={len(out)} bytes, stderr={err[-300:]!r}")


def scenario_negative():
    home, chome, project = home_dirs()
    write_config(chome)
    env = dict(os.environ, CODE888_HOME=chome)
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
        r, history, extra = c.request_with_updates("session/load", {"sessionId": "no-such",
                                       "cwd": project})
        if r.get("error", {}).get("code") != -32602 or history or extra:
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
        for name, fn in (("file-diffs", scenario_file_diffs),
                         ("approve", scenario_approve),
                         ("reject", scenario_reject),
                         ("cancel", scenario_cancel),
                         ("cancel-continue", scenario_cancel_continue),
                         ("cancel-queued", scenario_cancel_queued),
                         ("cancel-stale-text", scenario_cancel_stale_text),
                         ("new-during-prompt", scenario_new_during_prompt),
                         ("load-restore", scenario_load_restore),
                         ("load-long-history", lambda: (
                             scenario_load_long_history(),
                             scenario_load_long_history(4105, verify_rejections=False))),
                         ("load-rejected-snapshot", scenario_load_rejected_snapshot),
                         ("close-lifecycle", scenario_close_lifecycle),
                         ("delete-lifecycle", scenario_delete_lifecycle),
                         ("delete-external-lease", scenario_delete_external_lease),
                         ("delete-unloaded", scenario_delete_unloaded),
                         ("delete-storage-failure", scenario_delete_storage_failure),
                         ("eof-pending", scenario_eof_pending),
                         ("parser-allocation-budget", scenario_parser_allocation_budget),
                         ("input-frame-budget", scenario_input_frame_budget),
                         ("negative", scenario_negative)):
            signal.alarm(120)
            try:
                before = len(fails)
                fn()
                if len(fails) == before:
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
          "fresh-load/session-race/close-lifecycle/delete-lifecycle/external-lease/"
          "delete-unloaded/storage-failure/eof-pending/parser-allocation-budget/"
          "input-frame-budget/file-diffs/cancel-continue/queued/stale-text/errors)")


if __name__ == "__main__":
    main()
