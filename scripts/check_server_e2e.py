#!/usr/bin/env python3
"""M13 装配一致性 server 端到端冒烟（刀 14 沉淀）——SMOKE 基建脚本。

用法:  scripts/check_server_e2e.py [--bin build/bin/code888]
覆盖（每场景独立隔离 HOME，互不串扰）：
  A. stdio warning 语义矩阵：config workspace 时 `--tools` 才打信任档位
     warning（无工具不打扰）；无 config + `--tools` 不误报；EOF 干净退出 0。
  B. daemon UDS 完整握手（--tools）：首启 token 鉴权 → initialize →
     session/create（session_start 事件）→ turn/run（fake provider 零网络）
     → control/status → control/shutdown 优雅关停（退出码 0——刀 14 修复
     case 尾部 Result := 1 兜底覆盖 daemon 退出码的缺陷）。
  C. daemon 无 --tools：无 warning；auth + status 回归。
  D. daemon 断点名键 live（P2-18 落活 daemon）：set 无 input 即裸 tool
     名键（经 list 读 key 断言）+ 有 input 即 exact 键零回归 +
     双 clear 后空表 + 优雅关停。
返回 0 = 全部通过；非 0 = 任一场景失败。
"""
import json
import os
import socket
import subprocess
import sys
import tempfile
import time

BIN = "build/bin/code888"
SOCK_WAIT = 5.0


def frame(payload: str) -> bytes:
    b = payload.encode()
    return f"Content-Length: {len(b)}\r\n\r\n".encode() + b


class RpcClient:
    """UDS 上的 LSP Content-Length 帧 JSON-RPC 客户端（对齐 core rpc 帧）。"""

    def __init__(self, sockpath: str):
        self.s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.s.connect(sockpath)
        self.s.settimeout(2)
        self.id = 0

    def _read_frames(self, want: int, idle_rounds: int = 3) -> bytes:
        """读到凑齐 want 个完整帧，或连续 idle_rounds 轮 0.2s 超时无新字节。

        原先“sleep 0.4s 后读到超时为止”在读端恰被调度出去时，会把
        分两批到达的事件帧+响应帧只读到第一批（第二批尚在出站队列），
        造成偶发 `create: no session_start event` 误红；此处按帧数收敛，
        数字仍小（want=1/2），无长等待风险。"""
        import re

        data = b""
        quiet = 0
        self.s.settimeout(0.2)
        try:
            while quiet < idle_rounds:
                try:
                    chunk = self.s.recv(65536)
                except socket.timeout:
                    quiet += 1
                    continue
                if not chunk:
                    break
                data += chunk
                quiet = 0
                if len(re.findall(rb"Content-Length:", data)) >= want:
                    break
        finally:
            self.s.settimeout(2)
        return data

    def rpc(self, method: str, params=None, want: int = 1) -> str:
        self.id += 1
        req = {"jsonrpc": "2.0", "id": self.id, "method": method}
        if params is not None:
            req["params"] = params
        self.s.sendall(frame(json.dumps(req)))
        return self._read_frames(want).decode(errors="replace").strip()

    def close(self):
        self.s.close()


def fresh_home() -> str:
    return tempfile.mkdtemp(prefix="code888-e2e-")


def write_workspace_config(home: str) -> None:
    d = os.path.join(home, ".code888")
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "config.toml"), "w") as f:
        f.write('permission.profile = "workspace"\n')


def run_stdio(tools: bool, with_config: bool) -> tuple[int, str]:
    """起 `server lsp --stdio [--tools]`，stdin 立即 EOF，返回 (退出码, stderr)。"""
    home = fresh_home()
    try:
        if with_config:
            write_workspace_config(home)
        env = dict(os.environ)
        env["HOME"] = home
        args = [BIN, "server", "lsp", "--stdio"]
        if tools:
            args.append("--tools")
        p = subprocess.run(args, input=b"", capture_output=True, timeout=30, env=env)
        return p.returncode, p.stderr.decode(errors="replace")
    finally:
        import shutil
        shutil.rmtree(home, ignore_errors=True)


def wait_sock(sockpath: str, timeout: float = SOCK_WAIT) -> bool:
    end = time.time() + timeout
    while time.time() < end:
        if os.path.exists(sockpath):
            return True
        time.sleep(0.1)
    return False


def run_daemon(tools: bool, with_config: bool) -> tuple[int, str, str]:
    """起 daemon UDS，返回 (退出码, stderr, home)——调用方负责 terminate/清理。"""
    home = fresh_home()
    if with_config:
        write_workspace_config(home)
    sock = os.path.join(home, "e2e.sock")
    env = dict(os.environ)
    env["HOME"] = home
    args = [BIN, "server", "daemon", "--uds", sock]
    if tools:
        args.append("--tools")
    p = subprocess.Popen(args, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, env=env)
    return p, sock, home


def daemon_handshake(sockpath: str, home: str) -> None:
    """auth → initialize → create → turn → status → shutdown 全链路断言。"""
    tokfile = os.path.join(home, ".code888", "server.auth")
    tok = open(tokfile).read().strip()
    assert tok, "server.auth token missing"
    c = RpcClient(sockpath)
    try:
        r = c.rpc("code888/auth", {"token": tok})
        assert '"result":null' in r, f"auth failed: {r[:120]}"

        r = c.rpc("initialize")
        assert 'capabilities' in r, f"initialize failed: {r[:120]}"

        r = c.rpc("code888/session/create", {"id": "e2e-1", "root": "/tmp"},
                  want=2)
        assert "session_start" in r, f"create: no session_start event: {r[:120]}"
        assert '"result":{"id":"e2e-1"' in r, f"create failed: {r[:120]}"

        r = c.rpc("code888/turn/run", {"sessionId": "e2e-1", "text": "hi"})
        assert '"assistant"' in r, f"turn/run failed: {r[:120]}"

        r = c.rpc("code888/control/status")
        assert '"authed":true' in r, f"status failed: {r[:120]}"

        r = c.rpc("code888/control/shutdown")
        assert '"result":null' in r, f"shutdown failed: {r[:120]}"
    finally:
        c.close()


def breakpoint_namekey(sockpath: str, home: str) -> None:
    """D. 断点名键 live E2E（P2-18 落活 daemon）：无 input 即裸 tool 名键。

    set 只回 `{"ok":true}`（key 不回显），经 list 读 key 断言；
    exact 面（有 input 即 `tool:input`）同跑零回归；双 clear 后空表。"""
    tokfile = os.path.join(home, ".code888", "server.auth")
    tok = open(tokfile).read().strip()
    assert tok, "server.auth token missing"
    c = RpcClient(sockpath)
    try:
        r = c.rpc("code888/auth", {"token": tok})
        assert '"result":null' in r, f"auth failed: {r[:120]}"

        r = c.rpc("initialize")
        assert 'capabilities' in r, f"initialize failed: {r[:120]}"

        r = c.rpc("code888/session/create", {"id": "e2e-bp", "root": "/tmp"},
                  want=2)
        assert '"result":{"id":"e2e-bp"' in r, f"create failed: {r[:120]}"

        r = c.rpc("code888/breakpoint/set",
                  {"sessionId": "e2e-bp", "id": "bp1", "tool": "read"})
        assert '"ok":true' in r, f"breakpoint/set failed: {r[:160]}"

        r = c.rpc("code888/breakpoint/list", {"sessionId": "e2e-bp"})
        assert '"key":"read"' in r, f"name-key missing in list: {r[:200]}"

        r = c.rpc("code888/breakpoint/set",
                  {"sessionId": "e2e-bp", "id": "bp2", "tool": "read",
                   "input": '{"path":"a"}'})
        assert '"ok":true' in r, f"exact set failed: {r[:160]}"

        r = c.rpc("code888/breakpoint/list", {"sessionId": "e2e-bp"})
        assert 'read:{' in r, f"exact key missing in list: {r[:200]}"

        r = c.rpc("code888/breakpoint/clear",
                  {"sessionId": "e2e-bp", "id": "bp1"})
        assert '"ok":true' in r, f"clear bp1 failed: {r[:160]}"
        r = c.rpc("code888/breakpoint/clear",
                  {"sessionId": "e2e-bp", "id": "bp2"})
        assert '"ok":true' in r, f"clear bp2 failed: {r[:160]}"

        r = c.rpc("code888/breakpoint/list", {"sessionId": "e2e-bp"})
        assert '"breakpoints":[]' in r, f"list not empty after clear: {r[:200]}"

        r = c.rpc("code888/control/shutdown")
        assert '"result":null' in r, f"shutdown failed: {r[:120]}"
    finally:
        c.close()


def main() -> int:
    global BIN
    ap = __import__("argparse").ArgumentParser()
    ap.add_argument("--bin", default=BIN)
    args = ap.parse_args()
    BIN = args.bin
    if not os.path.exists(BIN):
        print(f"FAIL: {BIN} not found (run make code888)")
        return 1

    ok = True
    # A. stdio warning 语义矩阵
    rc, err = run_stdio(tools=True, with_config=True)
    a1 = rc == 0 and "warning: permission.profile=workspace" in err
    print(f"{'PASS' if a1 else 'FAIL'}: stdio --tools + workspace cfg -> warning + exit 0"
          f" (rc={rc})")
    ok = ok and a1

    rc, err = run_stdio(tools=False, with_config=True)
    a2 = rc == 0 and "warning" not in err
    print(f"{'PASS' if a2 else 'FAIL'}: stdio no-tools + workspace cfg -> silent + exit 0"
          f" (rc={rc})")
    ok = ok and a2

    rc, err = run_stdio(tools=True, with_config=False)
    a3 = rc == 0 and "warning" not in err
    print(f"{'PASS' if a3 else 'FAIL'}: stdio --tools no cfg -> no false warning + exit 0"
          f" (rc={rc})")
    ok = ok and a3

    # B. daemon --tools 完整握手 + 优雅关停
    p, sock, home = run_daemon(tools=True, with_config=True)
    try:
        if not wait_sock(sock):
            print("FAIL: daemon socket never appeared")
            ok = False
        else:
            try:
                daemon_handshake(sock, home)
                print("PASS: daemon --tools UDS handshake (auth/initialize/create/"
                      "turn/status/shutdown)")
            except AssertionError as e:
                print(f"FAIL: daemon handshake: {e}")
                ok = False
            except (socket.error, OSError) as e:
                print(f"FAIL: daemon connect: {e}")
                ok = False
            rc = p.wait(timeout=10)
            b1 = rc == 0
            print(f"{'PASS' if b1 else 'FAIL'}: daemon shutdown exit 0 (rc={rc}, "
                  f"刀 14 退出码修复)")
            ok = ok and b1
    finally:
        if p.poll() is None:
            p.kill()
        p.wait(timeout=5)
        import shutil
        shutil.rmtree(home, ignore_errors=True)

    # C. daemon 无 --tools 回归
    p, sock, home = run_daemon(tools=False, with_config=True)
    try:
        if not wait_sock(sock):
            print("FAIL: daemon (no-tools) socket never appeared")
            ok = False
        else:
            try:
                daemon_handshake(sock, home)
                print("PASS: daemon no-tools UDS handshake")
            except AssertionError as e:
                print(f"FAIL: daemon no-tools handshake: {e}")
                ok = False
            rc = p.wait(timeout=10)
            err = p.stderr.read().decode(errors="replace")
            c1 = "warning" not in err
            print(f"{'PASS' if c1 else 'FAIL'}: daemon no-tools -> no warning"
                  f" (exit rc={rc})")
            ok = ok and c1
    finally:
        if p.poll() is None:
            p.kill()
        p.wait(timeout=5)
        import shutil
        shutil.rmtree(home, ignore_errors=True)

    # D. daemon 断点名键 live E2E（P2-18 落活 daemon）
    p, sock, home = run_daemon(tools=True, with_config=True)
    try:
        if not wait_sock(sock):
            print("FAIL: daemon (breakpoint) socket never appeared")
            ok = False
        else:
            try:
                breakpoint_namekey(sock, home)
                print("PASS: daemon breakpoint name-key live "
                      "(set-nokey/list/exact/clear-empty/shutdown)")
            except AssertionError as e:
                print(f"FAIL: daemon breakpoint name-key: {e}")
                ok = False
            except (socket.error, OSError) as e:
                print(f"FAIL: daemon breakpoint connect: {e}")
                ok = False
            rc = p.wait(timeout=10)
            d1 = rc == 0
            print(f"{'PASS' if d1 else 'FAIL'}: daemon breakpoint shutdown "
                  f"exit 0 (rc={rc})")
            ok = ok and d1
    finally:
        if p.poll() is None:
            p.kill()
        p.wait(timeout=5)
        import shutil
        shutil.rmtree(home, ignore_errors=True)

    print("PASS: all server e2e checks green" if ok else "FAIL: server e2e checks failed")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
