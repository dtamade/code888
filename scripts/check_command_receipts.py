#!/usr/bin/env python3
"""check_command_receipts.py — LR-42 duplicate command_id idempotency."""
import json
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "scripts"))
import check_server_e2e as E

BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
home = tempfile.mkdtemp(prefix="code888-receipt-")
cfg = os.path.join(home, ".code888")
os.makedirs(cfg, mode=0o700, exist_ok=True)
sock = os.path.join(cfg, "codeServer888.sock")
env = dict(os.environ, HOME=home, CODE888_HOME=cfg)
p = subprocess.Popen([BIN, "server", "daemon", "--uds", sock], cwd=home,
                     env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
try:
    if not E.wait_sock(sock):
        print("FAIL: daemon socket did not appear")
        sys.exit(1)
    tok = open(os.path.join(cfg, "server.auth")).read().strip()
    c = E.RpcClient(sock)
    c.rpc("code888/auth", {"token": tok})
    params = {"id": "rc", "root": home, "command_id": "cmd-1"}
    r1 = c.rpc("code888/session/create", params, want=2)
    r2 = c.rpc("code888/session/create", params, want=1)
    body1 = r1.split("\r\n\r\n", 1)[-1]
    body2 = r2.split("\r\n\r\n", 1)[-1]
    if '"result":{"id":"rc"' not in body2:
        print("FAIL: duplicate returned no result:", body2[:200])
        sys.exit(1)
    if "session_start" in r2:
        print("FAIL: duplicate re-emitted session_start")
        sys.exit(1)
    # LR-42：turn/run command_id——第二次返回原结果且不重跑（fake provider）。
    tparams = {"sessionId": "rc", "text": "hi", "command_id": "turn-1"}
    t1 = c.rpc("code888/turn/run", tparams)
    t2 = c.rpc("code888/turn/run", tparams)
    dec = json.JSONDecoder()

    def last_result(raw):
        obj = None
        i = 0
        while i < len(raw):
            j = raw.find("{", i)
            if j < 0:
                break
            try:
                cand, end = dec.raw_decode(raw[j:])
            except Exception:
                i = j + 1
                continue
            if isinstance(cand, dict) and "result" in cand:
                obj = cand
            i = j + end
        return obj or {}

    a = last_result(t1.split("\r\n\r\n", 1)[-1])
    b = last_result(t2.split("\r\n\r\n", 1)[-1])
    if not a or not b:
        print("FAIL: turn/run duplicate returned no result")
        sys.exit(1)
    if a.get("result") != b.get("result"):
        print("FAIL: turn/run duplicate result differs:", a, b)
        sys.exit(1)
    c.rpc("code888/control/shutdown")
    c.close()
    p.wait(timeout=5)
finally:
    if p.poll() is None:
        p.kill()
print("PASS: check-command-receipts")
