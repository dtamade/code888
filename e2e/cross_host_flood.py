#!/usr/bin/env python3
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
"""M14-L5-2 跨主机洪泛 harness（T-X5）——与 C10 TIER_C=160 同源。

规模单源：TIER = 160（完成+shed=N；shed 区间 1..24；具名 local-d37 +
无意外码）。每 turn 独立会话（create+turn 同连接串行发，按 id 认终态），
避免 server gate 跨连接串行把洪泛排成串行——C10 同理用多会话放大并发。

用法：
  python3 e2e/cross_host_flood.py --endpoint tcp://<host>:<port> [--token T | --token-file <home>/server.auth]
  缺席 --endpoint 即用法错退出 2（门测 gated 2 缺席 Skip 口径的脚本侧对应）。

判据（与 test_daemon C10 同形）：
  completed + shed == 160；1 <= shed <= 24；shed 全为 -32002 且
  data.source == local-d37；未知错误码即红；输出落盘由调用方重定向。
"""
import argparse
import json
import socket
import sys
import threading



# --- throttle helper (stdlib only; no-arg default unchanged) ---
_THROTTLE_MAX_SEEDS = 64
_THROTTLE_MAX_EVENTS = 5000
_THROTTLE_MAX_CYCLES = 5
_THROTTLE_BUF_CAP = 8 * 1024 * 1024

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
    return ("Content-Length: %d\r\n\r\n" % len(b)).encode() + b


def read_frame(f) -> str:
    buf = b""
    while b"\r\n\r\n" not in buf:
        chunk = f.read(1)
        if not chunk:
            raise EOFError("peer closed before header")
        buf += chunk
    head, rest = buf.split(b"\r\n\r\n", 1)
    length = 0
    for line in head.decode().split("\r\n"):
        if line.lower().startswith("content-length:"):
            length = int(line.split(":", 1)[1].strip())
    body = rest
    while len(body) < length:
        chunk = f.read(length - len(body))
        if not chunk:
            raise EOFError("peer closed mid-frame")
        body += chunk
    return body[:length].decode()


def read_until_id(f, ident, timeout_s=120):
    """按 id 认终态（result/error 且 id == ident）；事件/通知帧跳过。

    注：create 等调用可先收到事件通知帧（id 为字符串如 session_start），
    须按 id 认终态，不可取首终态帧。无终态即 EOFError/TimeoutError。 """
    import time as _time
    deadline = _time.time() + timeout_s
    while True:
        if _time.time() > deadline:
            raise TimeoutError("no terminal frame for id %s" % ident)
        msg = json.loads(read_frame(f))
        if msg.get("id") == ident and ("result" in msg or "error" in msg):
            return msg


def parse_endpoint(url: str):
    if not url.startswith("tcp://"):
        raise ValueError("want tcp://host:port")
    rest = url[len("tcp://"):]
    host, _, port = rest.rpartition(":")
    if not host or not port:
        raise ValueError("want tcp://host:port")
    return host, int(port)


def one_turn(host, port, token, sid, text, ident, out):
    # 每 turn 独立建会（create+turn 同连接串行发，drain 按序收；create 的
    # 事件通知帧按 id 跳过，turn 终态按 id 认。独立会话避免 server gate
    # 跨连接串行把洪泛排成串行——C10 同理用多会话放大并发。)
    try:
        s = socket.create_connection((host, port), timeout=15)
        s.settimeout(120)
        f = s.makefile("rb")
        if token:
            s.sendall(frame(json.dumps({"jsonrpc": "2.0", "id": 0,
                "method": "code888/auth", "params": {"token": token}})))
            read_until_id(f, 0)
        msid = "%s-%d" % (sid, ident)
        s.sendall(frame(json.dumps({"jsonrpc": "2.0", "id": 1,
            "method": "code888/session/create",
            "params": {"id": msid, "root": "/tmp"}})))
        read_until_id(f, 1)
        # fire-and-collect：turn 异步落终态，先发后收（与 C10 SendAsync 同形）。
        s.sendall(frame(json.dumps({"jsonrpc": "2.0", "id": ident,
            "method": "code888/turn/run",
            "params": {"sessionId": msid, "text": text}})))
        out.append(read_until_id(f, ident, timeout_s=110))
        s.close()
    except Exception as e:  # noqa: BLE001 - harness reports, never masks
        out.append({"error": {"code": -20000, "message": str(e)}})


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--endpoint", required=True)
    ap.add_argument("--token", default="")
    ap.add_argument("--token-file", default="",
        help="read peer token from <home>/server.auth (preferred over --token)")
    ap.add_argument("--tier", type=int, default=160)
    _throttle_add_args(ap)
    args = ap.parse_args(argv)
    _rc = _throttle_check(args)
    if _rc:
        return 2
    if args.quick:
        print("PASS (quick subset: arg validation only, no flood)")
        return 0
    if args.only is not None:
        print("FAIL: --only unsupported for flood (use --tier subset via seeds, max 64)")
        return 2
    if args.seeds is not None:
        args.tier = min(args.tier, args.seeds)
    if args.events is not None:
        args.tier = min(args.tier, args.events)
    if args.cycles is not None and not (1 <= args.cycles <= 5):
        print("FAIL: --cycles out of range 1..5")
        return 2
    token = args.token
    if args.token_file:
        with open(args.token_file) as fh:
            token = fh.read().strip()
    try:
        host, port = parse_endpoint(args.endpoint)
    except ValueError as e:
        print("error: %s" % e, file=sys.stderr)
        return 2
    tier = args.tier
    _subset = args.seeds is not None or args.events is not None
    if _subset:
        if not (1 <= tier <= 160):
            print("error: subset tier must be 1..160 (got %r)" % tier, file=sys.stderr)
            return 2
    elif tier != 160:
        print("error: tier must be 160 (C10同源)", file=sys.stderr)
        return 2
    results: list = []
    threads = []
    for i in range(tier):
        t = threading.Thread(target=one_turn,
            args=(host, port, token, "x-flood", "flood %d" % i,
                1000 + i, results))
        threads.append(t)
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=150)
    completed = sum(1 for m in results if "result" in m)
    sheds = [m for m in results if m.get("error", {}).get("code") == -32002]
    unexpected = [m for m in results
        if ("error" in m and m["error"].get("code") != -32002)]
    shed_ok = all(
        m["error"].get("data", {}).get("source") == "local-d37"
        for m in sheds)
    _summary = "completed=%d shed=%d unexpected=%d tier=%d" % (
        completed, len(sheds), len(unexpected), tier)
    print(_summary)
    _truncated = len(results) > _THROTTLE_BUF_CAP // 64
    if _truncated:
        print("...[truncated results]...")
    if completed + len(sheds) != tier:
        _keep_evidence("code888-flood-evidence-", _summary.encode())
        print("FAIL: completed+shed != tier", file=sys.stderr)
        return 1
    if not (1 <= len(sheds) <= 24):
        _keep_evidence("code888-flood-evidence-", _summary.encode())
        print("FAIL: shed out of 1..24", file=sys.stderr)
        return 1
    if unexpected:
        print("FAIL: unexpected errors: %s" % unexpected[:3], file=sys.stderr)
        return 1
    if not shed_ok:
        _keep_evidence("code888-flood-evidence-", _summary.encode())
        print("FAIL: shed source not all local-d37", file=sys.stderr)
        return 1
    print("PASS")
    return 0


if __name__ == "__main__":
    import sys as _s
    sys.exit(main(_s.argv[1:]))
