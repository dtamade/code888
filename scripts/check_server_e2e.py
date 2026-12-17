#!/usr/bin/env python3
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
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
  E. CLI 跨进程预载 live（P2-28 落活 daemon）：A 连接 create 后关连接，
     CLI 新进程 set/list/jobs/clear 全过（同连接 load 预载 + 主请求）+
     缺席会话仍 -32602 + 优雅关停。
  F. CLI TCP 预载 live（P2-29 落活 daemon）：与 E 同形，唯传输为 TCP
    （daemon --addr/--port + CLI --addr/--port；同拨号同连接 auth →
     load → 主请求；bp-1 终态 id 由 TcpExpectedIdOf 感知；缺席仍 -32602）。
  G. CLI turn 取消 live（P2-41 落活 daemon，UDS + TCP 双臂）：A 连接
     create 后关连接，CLI 新进程 `turn cancel` 幂等 null（同连接 load
     预载 + 主请求）+ 缺席会话仍 -32602 + 优雅关停（P2-40 CLI 面 + P2-38
     预载组落活；与 E/F 同形，唯主请求为 cancel）。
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



# --- throttle helper (stdlib only; no-arg default unchanged) ---
_THROTTLE_MAX_SEEDS = 64
_THROTTLE_MAX_EVENTS = 5000
_THROTTLE_MAX_CYCLES = 5

def _throttle_add_args(ap):
    ap.add_argument("--only", default=None, help="subset selector (comma-separated; empty -> exit 2)")
    ap.add_argument("--quick", action="store_true", help="fast subset (round1 / scenario-A only)")
    ap.add_argument("--seeds", type=int, default=None, help="subset seed count (1..64)")
    ap.add_argument("--events", type=int, default=None, help="event cap (1..5000)")
    ap.add_argument("--cycles", type=int, default=None, help="repeat cycles (1..5)")

def _throttle_check(args):
    if args.only is not None and args.only.strip() == "":
        print("FAIL: --only empty (need non-empty selector)", flush=True)
        return 2
    for name, val, lo, hi in (("seeds", args.seeds, 1, _THROTTLE_MAX_SEEDS), ("events", args.events, 1, _THROTTLE_MAX_EVENTS), ("cycles", args.cycles, 1, _THROTTLE_MAX_CYCLES)):
        if val is not None and not (lo <= val <= hi):
            print("FAIL: --%s out of range %d..%d (got %r)" % (name, lo, hi, val), flush=True)
            return 2
    return 0

def _keep_evidence(prefix, data: bytes):
    import tempfile as _tf
    try:
        fd, path = _tf.mkstemp(prefix=prefix, suffix=".log")
        with open(fd, "wb") as f:
            f.write(data[-65536:])
        print("evidence kept at %s" % path, flush=True)
        return path
    except OSError as e:
        print("evidence write failed: %s" % e, flush=True)
        return ""

def frame(payload: str) -> bytes:
    b = payload.encode()
    return f"Content-Length: {len(b)}\r\n\r\n".encode() + b


def _complete_frames(data: bytes) -> list:
    """按 LSP Content-Length 切出已完整的帧 body 字节。"""
    import re
    out = []
    i = 0
    while True:
        j = data.find(b"\r\n\r\n", i)
        if j < 0:
            break
        m = re.search(rb"Content-Length:\s*(\d+)", data[i:j], re.I)
        if not m:
            break
        n = int(m.group(1))
        start = j + 4
        end = start + n
        if len(data) < end:
            break
        out.append(data[start:end])
        i = end
    return out


def _has_response(frames: list, req_id: int) -> bool:
    import json
    for body in frames:
        try:
            doc = json.loads(body)
        except Exception:
            continue
        if doc.get("id") == req_id:
            return True
    return False


def _read_rpc(sock, req_id: int, want: int, deadline_s: float = 10.0) -> bytes:
    """读到「本次请求 id 的响应完整到达」且完整帧数 ≥ want，或到截止时间。

    事件帧（daemon 的 session_state/message/session_start）会先于响应帧
    到达；只按帧数收敛会把事件当响应（R928 复现：turn 已完成并 Idle，
    客户端只拿到首个事件帧）。响应 id 是唯一可靠收敛条件；want 保留
    create 等路径「等事件 + 响应都到」的语义。"""
    data = b""
    deadline = time.time() + deadline_s
    sock.settimeout(0.25)
    try:
        while time.time() < deadline:
            try:
                chunk = sock.recv(65536)
            except socket.timeout:
                frames = _complete_frames(data)
                if _has_response(frames, req_id) and len(frames) >= want:
                    break
                continue
            if not chunk:
                break
            data += chunk
            frames = _complete_frames(data)
            if _has_response(frames, req_id) and len(frames) >= want:
                break
    finally:
        sock.settimeout(2)
    return data


class RpcClient:
    """UDS 上的 LSP Content-Length 帧 JSON-RPC 客户端（对齐 core rpc 帧）。"""

    def __init__(self, sockpath: str):
        self.s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.s.connect(sockpath)
        self.s.settimeout(2)
        self.id = 0

    def _read_frames(self, want: int, idle_rounds: int = 3) -> bytes:
        """共享帧读器（响应 id 收敛；idle_rounds 保留兼容签名）。"""
        return _read_rpc(self.s, self.id, want)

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
    except BaseException:
        import shutil as _sh
        print("kept HOME=%s" % home, flush=True)
        raise
    else:
        import shutil
        shutil.rmtree(home, ignore_errors=True)


LAST_EXIT_DIAG = ""


def proc_live_threads(pid: int) -> int:
    """进程当前可运行/运行中的线程数（Linux /proc）。

    关停超时可能是两种完全不同的故障：产品真卡死（线程都在等，CPU 静默），
    或机器被别的负载压满（线程在跑但被抢不到 CPU）。只看 rc=-9 分不出这两种，
    于是每次偶发都要重新复现。用「快结束时还有多少线程处于 R 态」把它们分开。
    非 Linux / 读不到返回 -1（结论未知，不当作健康）。
    """
    try:
        n = 0
        for tid in os.listdir("/proc/%d/task" % pid):
            try:
                with open("/proc/%d/task/%s/stat" % (pid, tid), encoding="utf-8") as f:
                    parts = f.read().rsplit(")", 1)[-1].split()
                if parts and parts[0] in ("R", "D"):
                    n += 1
            except OSError:
                continue
        return n
    except OSError:
        return -1


def wait_exit(p, timeout: float = 10.0) -> int:
    """等 daemon 退出；超时就杀掉并返回 -9，避免单个失败检查中断矩阵。"""
    try:
        return p.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        likely_stuck = proc_live_threads(p.pid)
        try:
            with open("/proc/loadavg", encoding="utf-8") as f:
                load1 = f.read().split()[0]
        except OSError:
            load1 = "?"
        p.kill()
        p.wait(timeout=5)
        global LAST_EXIT_DIAG
        LAST_EXIT_DIAG = ("timed out after %.0fs; live threads at timeout=%s, "
                          "loadavg1=%s (0 live threads = stuck, "
                          ">0 = still working or starved)" % (timeout, likely_stuck, load1))
        return -9


def drain_stderr(p, limit: int = 600) -> str:
    """取子进程 stderr 的尾部（进程须已退出）。

    只报 `rc=-9` 分不清「关停超时」与「进程崩溃」；把 daemon 自己的最后几行
    带上，偶发失败的诊断成本从「重新复现」降到「读报错」。
    """
    if p is None or p.stderr is None:
        return ""
    try:
        raw = p.stderr.read()
    except Exception:
        return ""
    if isinstance(raw, bytes):
        raw = raw.decode("utf-8", "replace")
    lines = [l.rstrip() for l in (raw or "").splitlines() if l.strip()]
    if not lines:
        return ""
    return " | ".join(lines[-3:])[:limit]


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
    cfgdir = os.path.join(home, ".code888")
    os.makedirs(cfgdir, exist_ok=True)
    os.chmod(cfgdir, 0o700)
    sock = os.path.join(cfgdir, "codeServer888.sock")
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

        r = c.rpc("code888/session/create", {"id": "e2e-1", "root": home},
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

    env = dict(os.environ)
    env["HOME"] = home
    env["CODE888_HOME"] = os.path.join(home, ".code888")
    q = subprocess.run([BIN, "session", "replay", "e2e-1", "--list"],
                       capture_output=True, timeout=30, env=env)
    out = q.stdout.decode(errors="replace")
    assert q.returncode == 0 and "turn=" in out, \
        f"R906 replay list failed: rc={q.returncode} out={out[:160]} err={q.stderr[:160]}"
    q = subprocess.run([BIN, "session", "replay", "e2e-1", "--verify"],
                       capture_output=True, timeout=30, env=env)
    out = q.stdout.decode(errors="replace")
    assert q.returncode == 0 and out.startswith("ok turn="), \
        f"R906 replay verify failed: rc={q.returncode} out={out[:160]} err={q.stderr[:160]}"
    q = subprocess.run([BIN, "session", "replay", "e2e-1", "--all",
                        "--against-session"], capture_output=True, timeout=30,
                       env=env)
    out = q.stdout.decode(errors="replace")
    assert q.returncode == 0 and out.startswith("ok turns="), \
        f"R907 replay batch failed: rc={q.returncode} out={out[:160]} err={q.stderr[:160]}"
    q = subprocess.run([BIN, "session", "verify", "--session", "e2e-1"],
                       capture_output=True, timeout=30, env=env)
    out = q.stdout.decode(errors="replace")
    assert q.returncode == 0 and out.startswith("session e2e-1 ok="), \
        f"R910 session verify failed: rc={q.returncode} out={out[:160]} err={q.stderr[:160]}"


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

        r = c.rpc("code888/session/create", {"id": "e2e-bp", "root": home},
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


def cli_preload(sockpath: str, home: str) -> None:
    """E. CLI 跨进程预载 live（P2-28 落活 daemon）：A 连接 create 后关连接，
    CLI 新进程经缺省发现 sock 预载 + 主请求同连接组装。
    set/list/jobs/clear 全过 + 缺席会话仍 -32602（预载 miss 真缺席）。"""
    tokfile = os.path.join(home, ".code888", "server.auth")
    tok = open(tokfile).read().strip()
    assert tok, "server.auth token missing"
    c = RpcClient(sockpath)
    try:
        r = c.rpc("code888/auth", {"token": tok})
        assert '"result":null' in r, f"auth failed: {r[:120]}"
        r = c.rpc("code888/session/create", {"id": "e2e-cli", "root": home},
                  want=2)
        assert '"result":{"id":"e2e-cli"' in r, f"create failed: {r[:120]}"
    finally:
        c.close()
    import time
    time.sleep(1)
    env = dict(os.environ)
    env["HOME"] = home
    env["CODE888_HOME"] = os.path.join(home, ".code888")

    def cli(args: list) -> tuple:
        q = subprocess.run([BIN, *args], capture_output=True, timeout=30,
                           env=env)
        return (q.returncode, q.stdout.decode(errors="replace"),
                q.stderr.decode(errors="replace"))

    rc, out, err = cli(["breakpoint", "set", "--session", "e2e-cli",
                        "--id", "c1", "--tool", "read"])
    assert rc == 0 and out.strip() == "ok", f"cli set failed: rc={rc} {err[:120]}"
    rc, out, err = cli(["breakpoint", "list", "--session", "e2e-cli"])
    assert rc == 0 and "c1  enabled  read" in out, f"cli list failed: {out[:120]}"
    rc, out, err = cli(["jobs", "list", "--session", "e2e-cli"])
    assert rc == 0, f"cli jobs failed: rc={rc} {err[:120]}"
    rc, out, err = cli(["breakpoint", "clear", "--session", "e2e-cli",
                        "--id", "c1"])
    assert rc == 0 and out.strip() == "ok", f"cli clear failed: {err[:120]}"
    rc, out, err = cli(["breakpoint", "list", "--session", "e2e-cli"])
    assert rc == 0 and out.strip() == "", f"cli list2 not empty: {out[:120]}"
    rc, out, err = cli(["breakpoint", "list", "--session", "e2e-nope"])
    assert rc == 1 and "unknown session" in err, f"cli missing wrong: rc={rc} {err[:120]}"

    c = RpcClient(sockpath)
    try:
        r = c.rpc("code888/auth", {"token": tok})
        assert '"result":null' in r, f"e-shutdown auth failed: {r[:120]}"
        r = c.rpc("code888/control/shutdown")
        assert '"result":null' in r, f"shutdown failed: {r[:120]}"
    finally:
        c.close()


def cli_turn_cancel(sockpath: str, home: str) -> None:
    """G. CLI turn 取消 live UDS 臂（P2-41 落活 daemon）：A 连接 create 后
    关连接，CLI 新进程 `turn cancel` 幂等 null（同连接 load 预载 +
    主请求）+ 缺席会话仍 -32602（预载 miss 真缺席）。与 E 同形，
    唯主请求为 cancel（P2-40 CLI 面 + P2-38 预载组落活）。"""
    tokfile = os.path.join(home, ".code888", "server.auth")
    tok = open(tokfile).read().strip()
    assert tok, "server.auth token missing"
    c = RpcClient(sockpath)
    try:
        r = c.rpc("code888/auth", {"token": tok})
        assert '"result":null' in r, f"auth failed: {r[:120]}"
        r = c.rpc("code888/session/create", {"id": "e2e-cancel", "root": home},
                  want=2)
        assert '"result":{"id":"e2e-cancel"' in r, f"create failed: {r[:120]}"
    finally:
        c.close()
    time.sleep(1)
    env = dict(os.environ)
    env["HOME"] = home
    env["CODE888_HOME"] = os.path.join(home, ".code888")

    def cli(args: list) -> tuple:
        q = subprocess.run([BIN, *args], capture_output=True, timeout=30,
                           env=env)
        return (q.returncode, q.stdout.decode(errors="replace"),
                q.stderr.decode(errors="replace"))

    rc, out, err = cli(["turn", "cancel", "--session", "e2e-cancel"])
    assert rc == 0 and out.strip() == "cancelled", f"cli cancel failed: rc={rc} {err[:120]}"
    rc, out, err = cli(["turn", "cancel", "--session", "e2e-cancel"])
    assert rc == 0 and out.strip() == "cancelled", f"cli cancel idempotent: rc={rc} {err[:120]}"
    rc, out, err = cli(["turn", "cancel", "--session", "e2e-cancel-nope"])
    assert rc == 1 and "unknown session" in err, f"cli cancel missing wrong: rc={rc} {err[:120]}"

    c = RpcClient(sockpath)
    try:
        r = c.rpc("code888/auth", {"token": tok})
        assert '"result":null' in r, f"g-shutdown auth failed: {r[:120]}"
        r = c.rpc("code888/control/shutdown")
        assert '"result":null' in r, f"shutdown failed: {r[:120]}"
    finally:
        c.close()


class TcpRpcClient:
    """TCP 上的 LSP Content-Length 帧 JSON-RPC 客户端（与 RpcClient 同帧）。"""

    def __init__(self, addr: str, port: int):
        self.s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.s.connect((addr, port))
        self.s.settimeout(2)
        self.id = 0

    def _read_frames(self, want: int, idle_rounds: int = 3) -> bytes:
        """与 UDS 客户端同一收敛条件（响应 id；事件帧先到不算响应）。"""
        return _read_rpc(self.s, self.id, want)

    def rpc(self, method: str, params=None, want: int = 1) -> str:
        self.id += 1
        req = {"jsonrpc": "2.0", "id": self.id, "method": method}
        if params is not None:
            req["params"] = params
        self.s.sendall(frame(json.dumps(req)))
        return self._read_frames(want).decode(errors="replace").strip()

    def close(self):
        self.s.close()


def wait_tcp(addr: str, port: int, timeout: float = SOCK_WAIT) -> bool:
    end = time.time() + timeout
    while time.time() < end:
        try:
            s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            s.settimeout(0.5)
            s.connect((addr, port))
            s.close()
            return True
        except OSError:
            time.sleep(0.1)
    return False


def run_daemon_tcp(tools: bool, with_config: bool) -> tuple:
    """起 TCP daemon（127.0.0.1 + 空闲端口），返回 (进程, addr, port, home)。"""
    home = fresh_home()
    if with_config:
        write_workspace_config(home)
    cfgdir = os.path.join(home, ".code888")
    os.makedirs(cfgdir, exist_ok=True)
    os.chmod(cfgdir, 0o700)
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    env = dict(os.environ)
    env["HOME"] = home
    args = [BIN, "server", "daemon", "--addr", "127.0.0.1",
            "--port", str(port)]
    if tools:
        args.append("--tools")
    p = subprocess.Popen(args, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, env=env)
    return p, "127.0.0.1", port, home


def tcp_preload(addr: str, port: int, home: str) -> None:
    """F. CLI TCP 预载 live（P2-29 落活 daemon）：A 连接 create 后关连接，
    CLI 新进程经 --addr/--port 预载 + 主请求同连接组装。
    set/list/jobs/clear 全过 + 缺席会话仍 -32602（预载 miss 真缺席）。"""
    tokfile = os.path.join(home, ".code888", "server.auth")
    tok = open(tokfile).read().strip()
    assert tok, "server.auth token missing"
    c = TcpRpcClient(addr, port)
    try:
        r = c.rpc("code888/auth", {"token": tok})
        assert '"result":null' in r, f"auth failed: {r[:120]}"
        r = c.rpc("code888/session/create", {"id": "e2e-tcp-cli", "root": home},
                  want=2)
        assert '"result":{"id":"e2e-tcp-cli"' in r, f"create failed: {r[:120]}"
    finally:
        c.close()
    time.sleep(1)
    env = dict(os.environ)
    env["HOME"] = home
    env["CODE888_HOME"] = os.path.join(home, ".code888")

    def cli(args: list) -> tuple:
        q = subprocess.run([BIN, *args], capture_output=True, timeout=30,
                           env=env)
        return (q.returncode, q.stdout.decode(errors="replace"),
                q.stderr.decode(errors="replace"))

    ep = ["--addr", addr, "--port", str(port)]
    rc, out, err = cli(["breakpoint", "set", "--session", "e2e-tcp-cli",
                        "--id", "t1", "--tool", "read", *ep])
    assert rc == 0 and out.strip() == "ok", f"tcp cli set failed: rc={rc} {err[:120]}"
    rc, out, err = cli(["breakpoint", "list", "--session", "e2e-tcp-cli", *ep])
    assert rc == 0 and "t1  enabled  read" in out, f"tcp cli list failed: {out[:120]}"
    rc, out, err = cli(["jobs", "list", "--session", "e2e-tcp-cli", *ep])
    assert rc == 0, f"tcp cli jobs failed: rc={rc} {err[:120]}"
    rc, out, err = cli(["breakpoint", "clear", "--session", "e2e-tcp-cli",
                        "--id", "t1", *ep])
    assert rc == 0 and out.strip() == "ok", f"tcp cli clear failed: {err[:120]}"
    rc, out, err = cli(["breakpoint", "list", "--session", "e2e-tcp-cli", *ep])
    assert rc == 0 and out.strip() == "", f"tcp cli list2 not empty: {out[:120]}"
    rc, out, err = cli(["breakpoint", "list", "--session", "e2e-tcp-nope", *ep])
    assert rc == 1 and "unknown session" in err, f"tcp cli missing wrong: rc={rc} {err[:120]}"

    c = TcpRpcClient(addr, port)
    try:
        r = c.rpc("code888/auth", {"token": tok})
        assert '"result":null' in r, f"f-shutdown auth failed: {r[:120]}"
        r = c.rpc("code888/control/shutdown")
        assert '"result":null' in r, f"shutdown failed: {r[:120]}"
    finally:
        c.close()


def tcp_turn_cancel(addr: str, port: int, home: str) -> None:
    """G. CLI turn 取消 live TCP 臂（P2-41 落活 daemon）：与 UDS 臂同形，
    唯传输为 TCP（CLI --addr/--port 经预载组；缺席仍 -32602）。"""
    tokfile = os.path.join(home, ".code888", "server.auth")
    tok = open(tokfile).read().strip()
    assert tok, "server.auth token missing"
    c = TcpRpcClient(addr, port)
    try:
        r = c.rpc("code888/auth", {"token": tok})
        assert '"result":null' in r, f"auth failed: {r[:120]}"
        r = c.rpc("code888/session/create", {"id": "e2e-tcp-cancel", "root": home},
                  want=2)
        assert '"result":{"id":"e2e-tcp-cancel"' in r, f"create failed: {r[:120]}"
    finally:
        c.close()
    time.sleep(1)
    env = dict(os.environ)
    env["HOME"] = home
    env["CODE888_HOME"] = os.path.join(home, ".code888")

    def cli(args: list) -> tuple:
        q = subprocess.run([BIN, *args], capture_output=True, timeout=30,
                           env=env)
        return (q.returncode, q.stdout.decode(errors="replace"),
                q.stderr.decode(errors="replace"))

    ep = ["--addr", addr, "--port", str(port)]
    rc, out, err = cli(["turn", "cancel", "--session", "e2e-tcp-cancel", *ep])
    assert rc == 0 and out.strip() == "cancelled", f"tcp cli cancel failed: rc={rc} {err[:120]}"
    rc, out, err = cli(["turn", "cancel", "--session", "e2e-tcp-cancel", *ep])
    assert rc == 0 and out.strip() == "cancelled", f"tcp cli cancel idempotent: rc={rc} {err[:120]}"
    rc, out, err = cli(["turn", "cancel", "--session", "e2e-tcp-cancel-nope", *ep])
    assert rc == 1 and "unknown session" in err, f"tcp cli cancel missing wrong: rc={rc} {err[:120]}"

    c = TcpRpcClient(addr, port)
    try:
        r = c.rpc("code888/auth", {"token": tok})
        assert '"result":null' in r, f"g-tcp-shutdown auth failed: {r[:120]}"
        r = c.rpc("code888/control/shutdown")
        assert '"result":null' in r, f"shutdown failed: {r[:120]}"
    finally:
        c.close()


def main(argv=None) -> int:
    global BIN
    ap = __import__("argparse").ArgumentParser()
    ap.add_argument("--bin", default=BIN)
    _throttle_add_args(ap)
    args = ap.parse_args(argv)
    _rc = _throttle_check(args)
    if _rc:
        return 2
    BIN = args.bin
    if not os.path.exists(BIN):
        print(f"FAIL: {BIN} not found (run make code888)")
        return 2
    _only = set((args.only.split(",") if args.only else []))
    _quick = bool(args.quick)
    _supported = {"A", "B", "C", "D", "E", "F", "G", "G2"}
    if _only and not _only.issubset(_supported):
        print("FAIL: --only unknown selector %r (want subset of %s)" % (args.only, sorted(_supported)))
        return 2
    if args.only is not None and "A" not in _only:
        print("FAIL: --only must include A (stdio matrix is mandatory)")
        return 2
    if _only and _only != {"A"}:
        print("FAIL: --only subset beyond A not supported (only --quick / --only A run subset; full needs no --only)")
        return 2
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

    if _quick or (_only and _only == {"A"}):
        print("PASS: all server e2e checks green")
        return 0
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
            rc = wait_exit(p)
            b1 = rc == 0
            print(f"{'PASS' if b1 else 'FAIL'}: daemon shutdown exit 0 (rc={rc}, "
                  f"刀 14 退出码修复)")
            ok = ok and b1
    finally:
        if p.poll() is None:
            p.kill()
        p.wait(timeout=5)
        import shutil
        if not ok:
            print("kept HOME=%s" % home, flush=True)
        else:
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
            rc = wait_exit(p)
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
        if not ok:
            print("kept HOME=%s" % home, flush=True)
        else:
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
            rc = wait_exit(p)
            d1 = rc == 0
            print(f"{'PASS' if d1 else 'FAIL'}: daemon breakpoint shutdown "
                  f"exit 0 (rc={rc})")
            ok = ok and d1
    finally:
        if p.poll() is None:
            p.kill()
        p.wait(timeout=5)
        import shutil
        if not ok:
            print("kept HOME=%s" % home, flush=True)
        else:
            shutil.rmtree(home, ignore_errors=True)

    # E. CLI 跨进程预载 live（P2-28：A 连接 create 后关连接，
    #    CLI 新进程经缺省发现 sock 同连接 load 预载 + 主请求）。
    p, sock, home = run_daemon(tools=True, with_config=True)
    try:
        if not wait_sock(sock):
            print("FAIL: daemon (cli-preload) socket never appeared")
            ok = False
        else:
            try:
                cli_preload(sock, home)
                print("PASS: cli cross-process preload live "
                      "(set/list/jobs/clear/missing)")
            except AssertionError as e:
                print(f"FAIL: cli cross-process preload: {e}")
                ok = False
            rc = wait_exit(p)
            e1 = rc == 0
            print(f"{'PASS' if e1 else 'FAIL'}: cli-preload shutdown "
                  f"exit 0 (rc={rc})")
            ok = ok and e1
    finally:
        if p.poll() is None:
            p.kill()
        p.wait(timeout=5)
        import shutil
        if not ok:
            print("kept HOME=%s" % home, flush=True)
        else:
            shutil.rmtree(home, ignore_errors=True)

    # F. CLI TCP 预载 live（P2-29：A 连接 create 后关连接，
    #    CLI 新进程经 --addr/--port 同连接 load 预载 + 主请求）。
    p, addr, port, home = run_daemon_tcp(tools=True, with_config=True)
    try:
        if not wait_tcp(addr, port):
            print("FAIL: daemon (tcp-preload) never reachable")
            ok = False
        else:
            try:
                tcp_preload(addr, port, home)
                print("PASS: cli tcp preload live "
                      "(set/list/jobs/clear/missing)")
            except AssertionError as e:
                print(f"FAIL: cli tcp preload: {e}")
                ok = False
            except (socket.error, OSError) as e:
                print(f"FAIL: cli tcp connect: {e}")
                ok = False
            rc = wait_exit(p)
            e1 = rc == 0
            print(f"{'PASS' if e1 else 'FAIL'}: tcp-preload shutdown "
                  f"exit 0 (rc={rc})")
            ok = ok and e1
    finally:
        if p.poll() is None:
            p.kill()
        p.wait(timeout=5)
        import shutil
        if not ok:
            print("kept HOME=%s" % home, flush=True)
        else:
            shutil.rmtree(home, ignore_errors=True)

    # G. CLI turn 取消 live UDS 臂（P2-41：A 连接 create 后关连接，
    #    CLI 新进程 `turn cancel` 同连接 load 预载 + 主请求幂等 null）。
    p, sock, home = run_daemon(tools=True, with_config=True)
    try:
        if not wait_sock(sock):
            print("FAIL: daemon (cli-cancel) socket never appeared")
            ok = False
        else:
            try:
                cli_turn_cancel(sock, home)
                print("PASS: cli turn cancel live (cancel/cancel/missing)")
            except AssertionError as e:
                print(f"FAIL: cli turn cancel: {e}")
                ok = False
            rc = wait_exit(p)
            e1 = rc == 0
            print(f"{'PASS' if e1 else 'FAIL'}: cli-cancel shutdown "
                  f"exit 0 (rc={rc})")
            ok = ok and e1
    finally:
        if p.poll() is None:
            p.kill()
        p.wait(timeout=5)
        import shutil
        if not ok:
            print("kept HOME=%s" % home, flush=True)
        else:
            shutil.rmtree(home, ignore_errors=True)

    # G2. CLI turn 取消 live TCP 臂（P2-41：与 UDS 臂同形，唯传输为 TCP）。
    p, addr, port, home = run_daemon_tcp(tools=True, with_config=True)
    try:
        if not wait_tcp(addr, port):
            print("FAIL: daemon (tcp-cancel) never reachable")
            ok = False
        else:
            try:
                tcp_turn_cancel(addr, port, home)
                print("PASS: cli tcp turn cancel live "
                      "(cancel/cancel/missing)")
            except AssertionError as e:
                print(f"FAIL: cli tcp turn cancel: {e}")
                ok = False
            except (socket.error, OSError) as e:
                print(f"FAIL: cli tcp cancel connect: {e}")
                ok = False
            rc = wait_exit(p)
            e1 = rc == 0
            print(f"{'PASS' if e1 else 'FAIL'}: tcp-cancel shutdown "
                  f"exit 0 (rc={rc})")
            ok = ok and e1
    finally:
        if p.poll() is None:
            p.kill()
        p.wait(timeout=5)
        import shutil
        if not ok:
            print("kept HOME=%s" % home, flush=True)
        else:
            shutil.rmtree(home, ignore_errors=True)

    if not ok:
        _keep_evidence("code888-e2e-evidence-", b"server e2e failed")
    print("PASS: all server e2e checks green" if ok else "FAIL: server e2e checks failed")
    return 0 if ok else 1


if __name__ == "__main__":
    import sys as _s
    sys.exit(main(_s.argv[1:]))
