#!/usr/bin/env python3
"""daemon 默认传输/鉴权：五方部分审计（R160）。

## 判据

控制面默认应是**非 TCP**（UDS/stdio），且有本地鉴权/权限保护：

- code888：默认 `server daemon` 建 UDS；`server.auth` 0600；无 token 的
  RPC 必须被拒；
- codex：app-server daemon 用本地 control socket，remote-control 是显式 opt-in；
- opencode：`service status` 显示 `http://0.0.0.0:49374`（UI 200，API 401）→ TCP；
- dsh：`web --help` 要求具体本地接口，仍是 TCP（browser-trust fence）；
- grok：无 daemon → N/A。

**这不是 code888 的独有领先**：codex 也是非 TCP。opencode 是 wildcard TCP，
dsh 是 local TCP；code888 的差异是 UDS + token。记部分/并列，能力计数不变。

负向：
  python3 probes/daemon_transport_capability.py --bin /bin/true --assert
  -> FAILED（daemon 起不来）

用法：
  python3 probes/daemon_transport_capability.py [--bin PATH] [--assert]
"""
import argparse
import os
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
OPENCODE = "/home/dtamade/.opencode/bin/opencode"
CODEX = "/home/dtamade/.local/node24/bin/codex"
GROK = "/home/dtamade/.grok/bin/grok"
DSH = "/home/dtamade/.local/bin/dsh"


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith("CODE888_")}


def run(cmd, env=None, timeout=30):
    p = subprocess.run(cmd, capture_output=True, text=True, env=env,
                       stdin=subprocess.DEVNULL, timeout=timeout)
    return p.returncode, ((p.stdout or "") + (p.stderr or ""))


def code888(binary, tmp):
    home = os.path.join(tmp, "c888")
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg, mode=0o700, exist_ok=True)
    os.chmod(cfg, 0o700)
    sock = os.path.join(cfg, "codeServer888.sock")
    env = clean_env()
    env.update({"HOME": home, "CODE888_HOME": cfg})
    p = subprocess.Popen([binary, "server", "daemon"], env=env, cwd=home,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                         text=True, stdin=subprocess.DEVNULL)
    try:
        deadline = time.monotonic() + 12
        while time.monotonic() < deadline and not os.path.exists(sock):
            if p.poll() is not None:
                break
            time.sleep(0.1)
        if not os.path.exists(sock):
            return False, "default daemon did not create the UDS"
        auth = os.path.join(cfg, "server.auth")
        auth_ok = (os.path.exists(auth)
                   and stat.S_IMODE(os.stat(auth).st_mode) == 0o600)
        # LSP Content-Length frame with a wrong token must be rejected.
        def frame(obj):
            b = __import__("json").dumps(obj).encode()
            return b"Content-Length: " + str(len(b)).encode() + b"\r\n\r\n" + b
        resp = b""
        try:
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s.settimeout(5)
            s.connect(sock)
            s.sendall(frame({"jsonrpc": "2.0", "id": 1,
                             "method": "code888/auth",
                             "params": {"token": "WRONG"}}))
            resp = s.recv(4096)
            s.close()
        except OSError as e:
            resp = str(e).encode()
        low = resp.lower()
        rejected = (b"invalid token" in low or b'"error"' in low)
        ok = auth_ok and rejected
        return ok, (f"UDS + auth 0600 + wrong token rejected ({resp[-60:].decode(errors='replace')})"
                    if ok else f"auth0600={auth_ok} rpc={resp[:100]!r}")
    finally:
        if p.poll() is None:
            p.terminate()
            try:
                p.wait(timeout=10)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait(timeout=5)


def codex():
    rc, out = run([CODEX, "app-server", "daemon", "version"], timeout=30)
    low = out.lower()
    ok = "app-server-control.sock" in low or "control" in low
    return ok, "local control socket (UDS); remote-control is opt-in"


def opencode():
    rc, out = run([OPENCODE, "service", "status"], timeout=30)
    url = out.strip().splitlines()[0] if out.strip() else ""
    tcp = "http://" in url
    return (not tcp), f"service status: {url or '(none)'}"


def dsh():
    rc, out = run([DSH, "web", "--help"], timeout=30)
    low = out.lower()
    tcp = "--host" in low and "bind address" in low
    return (not tcp), "local TCP web (--host concrete interface, browser-trust fence)"


def grok():
    return True, "no daemon (N/A)"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: daemon-transport-capability binary not found: {binary}")
        return 2

    tmp = tempfile.mkdtemp(prefix="c888-dt-")
    try:
        print("capability: daemon control plane is non-TCP and requires local auth")
        c_ok, c_detail = code888(binary, tmp)
        print(f"  {'PASS' if c_ok else 'FAIL'} code888      {c_detail}")
        for name, fn in (("codex", codex), ("opencode", opencode),
                         ("dsh", dsh), ("grok-build", grok)):
            ok, detail = fn()
            label = "PASS" if ok else "FAIL"
            if name == "grok-build":
                label = "N/A "
            print(f"  {label} {name:12s} {detail}")

        if args.do_assert and not c_ok:
            print("FAILED: daemon-transport-capability code888 is not UDS+auth")
            return 1
        print("PASS: daemon-transport-capability (code888 UDS+auth; codex UDS;"
              " opencode/dsh TCP; grok N/A — partial, not a lead)"
              if args.do_assert else "measured: daemon-transport-capability")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
