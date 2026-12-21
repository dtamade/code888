#!/usr/bin/env python3
"""check_daemon_lifecycle.py — LR-28 daemon lifecycle gate.

Covers: PID file (0600, live pid, removed on exit), SIGTERM/SIGINT graceful
stop with rc=0, restart on the same UDS path, and `--port 0` printing the
real bound port (F-26).
"""
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "scripts"))
import check_server_e2e as E

BIN = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(ROOT, "build/bin/code888")
fail = []


def fresh() -> tuple[str, str, str]:
    home = tempfile.mkdtemp(prefix="code888-lifecycle-")
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg, mode=0o700, exist_ok=True)
    ws = os.path.join(home, "ws")
    os.makedirs(ws, exist_ok=True)
    return home, cfg, ws


def env_for(home: str, cfg: str) -> dict:
    return dict(os.environ, HOME=home, CODE888_HOME=cfg)


def start_uds(cfg: str, sock: str, home: str, ws: str):
    p = subprocess.Popen([BIN, "server", "daemon", "--uds", sock], cwd=ws,
                         env=env_for(home, cfg), stdout=subprocess.DEVNULL,
                         stderr=subprocess.PIPE)
    return p


def stop(p, sig: int, timeout: float = 10.0) -> int:
    if p.poll() is not None:
        return p.returncode
    p.send_signal(sig)
    try:
        return p.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        p.kill()
        p.wait(timeout=5)
        return -9


def pid_path(cfg: str) -> str:
    return os.path.join(cfg, "codeServer888.pid")


def check_pid_file(cfg: str, p, where: str) -> None:
    path = pid_path(cfg)
    if not os.path.isfile(path):
        fail.append(f"{where}: pid file missing")
        return
    mode = os.stat(path).st_mode & 0o777
    if mode != 0o600:
        fail.append(f"{where}: pid file mode {mode:o} (want 600)")
    body = open(path).read().strip()
    if body != str(p.pid):
        fail.append(f"{where}: pid file {body!r} != {p.pid}")


def hello(sock: str, cfg: str) -> None:
    tok = open(os.path.join(cfg, "server.auth")).read().strip()
    c = E.RpcClient(sock)
    try:
        r = c.rpc("code888/auth", {"token": tok})
        if '"result":null' not in r:
            raise AssertionError(f"auth failed: {r[:120]}")
        r = c.rpc("code888/hello", {"protocolVersion": 1})
        if '"serverVersion"' not in r:
            raise AssertionError(f"hello failed: {r[:120]}")
    finally:
        c.close()


def wait_live(sock: str, cfg: str, p, where: str, timeout: float = 10.0) -> bool:
    """Wait until the *new* pid is published and RPC succeeds.

    A stale socket from SIGKILL makes wait_sock return immediately, so pid +
    RPC are the only reliable readiness checks for the restart round.
    """
    deadline = time.time() + timeout
    last = ""
    while time.time() < deadline:
        path = pid_path(cfg)
        if os.path.isfile(path):
            try:
                body = open(path).read().strip()
            except OSError:
                body = ""
            if body == str(p.pid):
                try:
                    hello(sock, cfg)
                    return True
                except Exception as e:  # noqa: BLE001
                    last = str(e)
        time.sleep(0.1)
    fail.append(f"{where}: daemon did not become live ({last})")
    return False


home, cfg, ws = fresh()
sock = os.path.join(cfg, "codeServer888.sock")
p = start_uds(cfg, sock, home, ws)
try:
    if not E.wait_sock(sock):
        fail.append("SIGTERM round: socket did not appear")
    else:
        check_pid_file(cfg, p, "SIGTERM round")
        try:
            hello(sock, cfg)
        except Exception as e:
            fail.append(f"SIGTERM round: {e}")
        rc = stop(p, signal.SIGTERM)
        if rc != 0:
            fail.append(f"SIGTERM rc={rc} (want 0)")
        if os.path.exists(pid_path(cfg)):
            fail.append("SIGTERM round: pid file not removed")
finally:
    if p.poll() is None:
        p.kill()
        p.wait(timeout=5)

# Restart on the exact same UDS path: stale socket must not block a new daemon.
p = start_uds(cfg, sock, home, ws)
try:
    if not E.wait_sock(sock):
        fail.append("restart round: socket did not appear")
    else:
        check_pid_file(cfg, p, "restart round")
        try:
            hello(sock, cfg)
        except Exception as e:
            fail.append(f"restart round: {e}")
        rc = stop(p, signal.SIGINT)
        if rc != 0:
            fail.append(f"SIGINT rc={rc} (want 0)")
        if os.path.exists(pid_path(cfg)):
            fail.append("SIGINT round: pid file not removed")
finally:
    if p.poll() is None:
        p.kill()
        p.wait(timeout=5)

# SIGKILL leaves socket + pid behind; a restart on the same path must replace
# both and serve RPC again (stale-socket recovery).
p = start_uds(cfg, sock, home, ws)
try:
    if wait_live(sock, cfg, p, "SIGKILL seed"):
        p.kill()
        p.wait(timeout=5)
        if not os.path.exists(sock):
            fail.append("SIGKILL round: socket file not left behind")
        else:
            p2 = start_uds(cfg, sock, home, ws)
            try:
                if wait_live(sock, cfg, p2, "SIGKILL restart"):
                    rc = stop(p2, signal.SIGTERM)
                    if rc != 0:
                        fail.append(f"SIGKILL restart rc={rc} (want 0)")
                    if os.path.exists(pid_path(cfg)):
                        fail.append("SIGKILL restart: pid file not removed")
            finally:
                if p2.poll() is None:
                    p2.kill()
                    p2.wait(timeout=5)
finally:
    if p.poll() is None:
        p.kill()
        p.wait(timeout=5)

# --port 0 must print the kernel-assigned port and daemon status must reach it.
home2, cfg2, ws2 = fresh()
p = subprocess.Popen([BIN, "server", "daemon", "--addr", "127.0.0.1", "--port", "0"],
                     cwd=ws2, env=env_for(home2, cfg2),
                     stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
try:
    line = ""
    deadline = time.time() + 10
    while time.time() < deadline:
        line = p.stderr.readline().decode(errors="replace").strip()
        if "listening on" in line:
            break
        if p.poll() is not None:
            break
    m = re.search(r"listening on .*:(\d+)$", line)
    if not m or int(m.group(1)) == 0:
        fail.append(f"--port 0 did not report a real port: {line!r}")
    else:
        port = int(m.group(1))
        q = subprocess.run([BIN, "daemon", "status", "--addr", "127.0.0.1",
                            "--port", str(port), "--format", "json"],
                           cwd=ws2, env=env_for(home2, cfg2),
                           capture_output=True, timeout=10)
        if q.returncode != 0:
            fail.append(f"daemon status rc={q.returncode}: {q.stderr.decode(errors='replace')[:160]}")
        elif b"ok" not in q.stdout and b"status" not in q.stdout:
            fail.append(f"daemon status unexpected: {q.stdout[:160]!r}")
    rc = stop(p, signal.SIGTERM)
    if rc != 0:
        fail.append(f"TCP SIGTERM rc={rc} (want 0)")
finally:
    if p.poll() is None:
        p.kill()
        p.wait(timeout=5)

if fail:
    print("FAIL: check-daemon-lifecycle")
    for f in fail:
        print("  -", f)
    sys.exit(1)
print("PASS: check-daemon-lifecycle")
