#!/usr/bin/env python3
"""check_server_security.py — LR-20/21/22a real daemon probes.

Covers: root allowlist, profile cap, sandbox=none refusal, file:// traversal
refusal + multiline injection, non-loopback bind refusal, query-token refusal.
"""
import http.client
import json
import os
import socket
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "scripts"))
import check_server_e2e as E

BIN = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
fail = []


def _free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def _start_uds(home):
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg, mode=0o700, exist_ok=True)
    sock = os.path.join(home, "codeServer888.sock")
    env = dict(os.environ, HOME=home, CODE888_HOME=cfg)
    p = subprocess.Popen([BIN, "server", "daemon", "--uds", sock], cwd=home,
                         env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    assert E.wait_sock(sock), "UDS socket did not appear"
    token = open(os.path.join(cfg, "server.auth")).read().strip()
    c = E.RpcClient(sock)
    assert '"result":null' in c.rpc("code888/auth", {"token": token})
    return p, c, cfg


def _rpc_result(c, method, params=None, want=1):
    raw = c.rpc(method, params, want=want)
    dec = json.JSONDecoder()
    found = []
    i = 0
    while i < len(raw):
        j = raw.find("{", i)
        if j < 0:
            break
        try:
            obj, end = dec.raw_decode(raw[j:])
            found.append(obj)
            i = j + end
        except Exception:
            i = j + 1
    # prefer the JSON-RPC response carrying id; fall back to last object
    for obj in reversed(found):
        if isinstance(obj, dict) and "id" in obj:
            return obj
    return found[-1] if found else {}


def test_identity():
    home = tempfile.mkdtemp(prefix="code888-sec-id-")
    p, c, cfg = None, None, None
    try:
        p, c, cfg = _start_uds(home)
        for label, params in [
            ("root_etc", {"id": "x1", "root": "/etc"}),
            ("full_access", {"id": "x2", "root": home, "profile": "full-access"}),
            ("sandbox_none", {"id": "x3", "root": home, "sandbox": "none"}),
        ]:
            obj = _rpc_result(c, "code888/session/create", params)
            if "error" not in obj:
                fail.append(f"{label}: expected error, got {obj}")
        ok = _rpc_result(c, "code888/session/create", {"id": "ok", "root": home})
        if "result" not in ok:
            fail.append(f"allowed root failed: {ok}")
    finally:
        if c: c.close()
        if p: p.terminate(); p.wait(timeout=15)


def test_injection():
    home = tempfile.mkdtemp(prefix="code888-sec-inj-")
    cfgdir = os.path.join(home, ".code888")
    os.makedirs(cfgdir, mode=0o700, exist_ok=True)
    sock = os.path.join(home, "codeServer888.sock")
    env = dict(os.environ, HOME=home, CODE888_HOME=cfgdir)
    p = subprocess.Popen([BIN, "server", "daemon", "--uds", sock], cwd=home,
                         env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    try:
        assert E.wait_sock(sock), "UDS socket did not appear"
        token = open(os.path.join(cfgdir, "server.auth")).read().strip()
        c = E.RpcClient(sock)
        c.rpc("code888/auth", {"token": token})
        note = os.path.join(home, "note.txt")
        open(note, "w", encoding="utf-8").write("line1\nline2\n")
        for label, sid, files, want in [
            ("positive", "p1", ["file://" + note], True),
            ("traversal", "t1", ["file://" + home + "/../etc/hostname"], False),
        ]:
            r = _rpc_result(c, "code888/session/create", {"id": sid, "root": home})
            if "result" not in r:
                fail.append(f"create {sid}: {r}")
                continue
            r = _rpc_result(c, "code888/turn/run",
                            {"sessionId": sid, "text": "hi", "files": files}, want=2)
            # wait for idle
            deadline = time.time() + 10
            st = None
            while time.time() < deadline:
                st = _rpc_result(c, "code888/state/get", {"sessionId": sid})
                raw = json.dumps(st)
                if "line2" in raw or "hostname" in raw:
                    break
                time.sleep(0.1)
            raw = json.dumps(st)
            has_file = "<file" in raw
            if want and not (has_file and "line2" in raw):
                fail.append(f"{label}: multiline injection missing: {raw[:300]}")
            if (not want) and has_file:
                fail.append(f"{label}: traversal injected: {raw[:300]}")
        c.close()
    finally:
        p.terminate()
        p.wait(timeout=15)


def test_nonloopback():
    home = tempfile.mkdtemp(prefix="code888-sec-lan-")
    cfg = os.path.join(home, ".code888"); os.makedirs(cfg, mode=0o700, exist_ok=True)
    env = dict(os.environ, HOME=home, CODE888_HOME=cfg)
    r = subprocess.run([BIN, "server", "daemon", "--addr", "0.0.0.0", "--port", "0"],
                       cwd=home, env=env, capture_output=True, text=True, timeout=15)
    if r.returncode == 0:
        fail.append("non-loopback bind was accepted")


def test_query_token():
    home = tempfile.mkdtemp(prefix="code888-sec-http-")
    cfg = os.path.join(home, ".code888"); os.makedirs(cfg, mode=0o700, exist_ok=True)
    port = _free_port()
    env = dict(os.environ, HOME=home, CODE888_HOME=cfg)
    p = subprocess.Popen([BIN, "server", "daemon", "--addr", "127.0.0.1",
                          "--port", str(port)], cwd=home, env=env,
                         stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    try:
        tok = None
        for _ in range(100):
            try:
                tok = open(os.path.join(cfg, "server.auth")).read().strip()
                if tok:
                    break
            except FileNotFoundError:
                pass
            time.sleep(0.05)
        assert tok, "server.auth missing"
        body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "code888/state/get",
                           "params": {"sessionId": "nope"}})
        for label, path, headers, want in [
            ("query", f"/rpc?auth_token={tok}", {}, 401),
            ("bearer", "/rpc", {"Authorization": "Bearer " + tok}, 200),
        ]:
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
            conn.request("POST", path, body=body, headers={"Content-Type": "application/json", **headers})
            got = conn.getresponse().status
            conn.close()
            if got != want:
                fail.append(f"{label} token: HTTP {got}, want {want}")
    finally:
        p.terminate()
        p.wait(timeout=15)


def _start_uds_env(home, extra_env):
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg, mode=0o700, exist_ok=True)
    sock = os.path.join(home, "codeServer888.sock")
    env = dict(os.environ, HOME=home, CODE888_HOME=cfg, **extra_env)
    p = subprocess.Popen([BIN, "server", "daemon", "--uds", sock], cwd=home,
                         env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    assert E.wait_sock(sock), "UDS socket did not appear"
    token = open(os.path.join(cfg, "server.auth")).read().strip()
    return p, sock, token


def test_rate_limit():
    home = tempfile.mkdtemp(prefix="code888-sec-rate-")
    p = sock = None
    try:
        p, sock, token = _start_uds_env(
            home, {"CODE888_SERVER_RATE_PER_SEC": "1", "CODE888_SERVER_RATE_BURST": "1"})
        c = E.RpcClient(sock)
        try:
            assert '"result":null' in c.rpc("code888/auth", {"token": token})
            time.sleep(1.1)
            denied = 0
            for _ in range(5):
                if "rate limited" in c.rpc("code888/control/ping"):
                    denied += 1
            if denied < 3:
                fail.append(f"rate limit not enforced (denied={denied}/5)")
            time.sleep(1.1)
            if "rate limited" in c.rpc("code888/control/ping"):
                fail.append("rate limiter did not refill")
        finally:
            c.close()
    finally:
        if p is not None:
            p.terminate()
            p.wait(timeout=15)


def test_idle_timeout():
    home = tempfile.mkdtemp(prefix="code888-sec-idle-")
    p = sock = None
    try:
        p, sock, token = _start_uds_env(
            home, {"CODE888_SERVER_IDLE_TIMEOUT_S": "1"})
        c = E.RpcClient(sock)
        try:
            assert '"result":null' in c.rpc("code888/auth", {"token": token})
            time.sleep(2.5)
            closed = False
            try:
                got = c.rpc("code888/control/ping")
                closed = (got.strip() == "")
            except Exception:
                closed = True
            if not closed:
                fail.append("idle connection was not closed")
        finally:
            c.close()
    finally:
        if p is not None:
            p.terminate()
            p.wait(timeout=15)


def main():
    for fn in (test_identity, test_injection, test_nonloopback, test_query_token,
               test_rate_limit, test_idle_timeout):
        try:
            fn()
        except Exception as e:
            fail.append(f"{fn.__name__}: {e}")
    if fail:
        print("FAIL: check-server-security")
        for f in fail:
            print("  -", f)
        return 1
    print("PASS: check-server-security")
    return 0


if __name__ == "__main__":
    sys.exit(main())
