#!/usr/bin/env python3
"""check_hello_negotiation.py — LR-40 hello protocol/capability gate."""
import json
import os
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "scripts"))
import check_server_e2e as E

BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
fail = []

home = tempfile.mkdtemp(prefix="code888-hello-")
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
    c = E.RpcClient(sock)
    r = c.rpc("code888/hello", {"protocolVersion": 1})
    body = r.split("\r\n\r\n", 1)[-1]
    obj = json.loads(body)
    res = obj.get("result") or {}
    try:
        expected_version = json.loads(
            subprocess.check_output([BIN, "version", "--format", "json"], text=True)
        )["version"]
    except Exception as exc:
        fail.append(f"cannot read binary version: {exc}")
        expected_version = None
    if expected_version is not None and res.get("serverVersion") != expected_version:
        fail.append(f"serverVersion {res.get('serverVersion')!r} != {expected_version!r}")
    if res.get("minClientProtocol") != 1:
        fail.append(f"minClientProtocol {res.get('minClientProtocol')!r}")
    caps = res.get("capabilities") or []
    for cap in ("approval.request", "event.stream", "pty.caps"):
        if cap not in caps:
            fail.append(f"capability missing: {cap}")
    r = c.rpc("code888/hello", {"protocolVersion": 99})
    if '"error"' not in r or "unsupported protocolVersion" not in r:
        fail.append(f"future protocol not rejected: {r[:200]}")
    c.close()
finally:
    p.terminate()
    try:
        p.wait(timeout=5)
    except Exception:
        p.kill()

if fail:
    print("FAIL: check-hello-negotiation")
    for f in fail:
        print("  -", f)
    sys.exit(1)
print("PASS: check-hello-negotiation")
