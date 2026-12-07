#!/usr/bin/env python3
"""check_readyz.py — LR-46 /readyz real dependency probe."""
import http.client
import json
import os
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
home = tempfile.mkdtemp(prefix="code888-readyz-")
env = dict(os.environ, HOME=home, CODE888_HOME=os.path.join(home, ".code888"))
os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
# free port
import socket
s = socket.socket(); s.bind(("127.0.0.1", 0)); port = s.getsockname()[1]; s.close()
p = subprocess.Popen([BIN, "server", "daemon", "--addr", "127.0.0.1", "--port", str(port)],
                     cwd=home, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
try:
    deadline = time.time() + 10
    code, body = None, ""
    while time.time() < deadline:
        try:
            c = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
            c.request("GET", "/readyz")
            r = c.getresponse(); code = r.status; body = r.read().decode(errors="replace"); c.close()
            break
        except OSError:
            time.sleep(0.1)
    if code != 200 or json.loads(body).get("status") != "ready":
        print(f"FAIL: readyz {code} {body[:200]}"); sys.exit(1)
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
    c.request("POST", "/rpc", body='{"jsonrpc":"2.0","id":1,"method":"code888/hello","params":{"protocolVersion":1}}')
    r = c.getresponse()
    if r.status != 200:
        print(f"FAIL: rpc {r.status}"); sys.exit(1)
    c.close()
finally:
    p.terminate()
    try: p.wait(timeout=5)
    except Exception: p.kill()
print("PASS: check-readyz")
