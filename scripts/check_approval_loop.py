#!/usr/bin/env python3
"""check_approval_loop.py — remote approval request -> decide -> tool execution.

Real path: mock OpenAI SSE emits a WriteFile tool_call; daemon emits
`approval_request`; this client reads it via `code888/event/stream`, sends
`approval/decide`, and verifies the file is written (approve) or not (deny).
"""
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
from http.server import HTTPServer

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "scripts"))
import check_server_e2e as E
import check_real_llm_wire as W

SESSION = "s1"
PROOF = "APPROVAL_PROOF.txt"
CONTENT = "APPROVED_WRITE"


def free_port():
    return W._free_port()


def run_leg(bin_path, approve, expect_write):
    home = tempfile.mkdtemp(prefix="code888-approval-")
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg, mode=0o700, exist_ok=True)
    with open(os.path.join(cfg, "config.toml"), "w", encoding="utf-8") as f:
        f.write('permission.profile = "workspace"\n')
    proof = os.path.join(home, PROOF)
    port = free_port()
    log = []
    srv = HTTPServer(("127.0.0.1", port), W._sse_tool_calls(log))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    sock = os.path.join(home, "codeServer888.sock")
    env = dict(os.environ)
    env["HOME"] = home
    env["CODE888_HOME"] = cfg
    env["CODE888_OPENAI_API_KEY"] = W.DUMMY_KEY
    env["CODE888_OPENAI_BASE_URL"] = "http://127.0.0.1:%d/v1" % port
    env["CODE888_OPENAI_STREAM"] = "1"
    p = None
    c = None
    try:
        p = subprocess.Popen([bin_path, "server", "daemon", "--uds", sock,
                              "--tools", "--provider", "openai_compat"],
                             cwd=home, env=env,
                             stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        assert E.wait_sock(sock), "daemon socket never appeared"
        tok = open(os.path.join(cfg, "server.auth")).read().strip()
        c = E.RpcClient(sock)
        assert '"result":null' in c.rpc("code888/auth", {"token": tok})
        assert "capabilities" in c.rpc("initialize")
        r = c.rpc("code888/session/create", {"id": SESSION, "root": home}, want=2)
        assert '"result":{"id":"' + SESSION + '"' in r, r[:200]
        # fire turn without waiting for its response
        tid = c.id + 1
        c.s.sendall(E.frame(json.dumps({
            "jsonrpc": "2.0", "id": tid, "method": "code888/turn/run",
            "params": {"sessionId": SESSION, "text": "write the proof"}})))
        c.id = tid

        cursor = 0
        req = None
        deadline = time.time() + 20
        while time.time() < deadline:
            r = c.rpc("code888/event/stream",
                      {"sessionId": SESSION, "cursor": cursor, "max": 64})
            body = r.split("\r\n\r\n", 1)[-1]
            try:
                obj = json.loads(body)
            except Exception:
                time.sleep(0.1)
                continue
            res = obj.get("result") or {}
            cursor = res.get("cursor", cursor)
            for ev in res.get("events", []):
                if ev.get("kind") == "approval_request":
                    req = ev.get("payload") or {}
                    break
            if req:
                break
            time.sleep(0.1)
        assert req is not None, "approval_request event not observed"
        key = req.get("key", "")
        gen = int(req.get("generation", 0))
        assert key, f"approval key missing: {req}"
        r = c.rpc("code888/approval/decide",
                  {"sessionId": SESSION, "key": key, "generation": gen,
                   "approved": approve})
        assert '"first":true' in r or '"ok":true' in r, f"decide failed: {r[:200]}"

        deadline = time.time() + 10
        while time.time() < deadline and not os.path.exists(proof):
            time.sleep(0.1)
        exists = os.path.exists(proof)
        if expect_write:
            assert exists, "approved write did not land"
            assert open(proof, encoding="utf-8").read().strip() == CONTENT
        else:
            assert not exists, "denied write landed"
        c.rpc("code888/turn/cancel", {"sessionId": SESSION}, want=1)
        time.sleep(0.2)
        c.rpc("code888/control/shutdown")
        c.close(); c = None
        rc = E.wait_exit(p); p = None
        assert rc == 0, f"daemon shutdown rc={rc}"
        return True, ("approve" if approve else "deny") + " leg OK"
    except AssertionError as ex:
        return False, str(ex)
    finally:
        srv.shutdown()
        if c is not None:
            try: c.close()
            except Exception: pass
        if p is not None:
            p.terminate()
            try: p.wait(timeout=5)
            except Exception: p.kill()


def main():
    bin_path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
    ok1, d1 = run_leg(bin_path, True, True)
    ok2, d2 = run_leg(bin_path, False, False)
    print(("PASS" if ok1 and ok2 else "FAIL") + f": check-approval-loop (approve={d1}; deny={d2})")
    return 0 if ok1 and ok2 else 1


if __name__ == "__main__":
    sys.exit(main())
