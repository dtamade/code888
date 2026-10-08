#!/usr/bin/env python3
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


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--endpoint", required=True)
    ap.add_argument("--token", default="")
    ap.add_argument("--token-file", default="",
        help="read peer token from <home>/server.auth (preferred over --token)")
    ap.add_argument("--tier", type=int, default=160)
    args = ap.parse_args()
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
    if tier != 160:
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
    print("completed=%d shed=%d unexpected=%d tier=%d" % (
        completed, len(sheds), len(unexpected), tier))
    if completed + len(sheds) != tier:
        print("FAIL: completed+shed != tier", file=sys.stderr)
        return 1
    if not (1 <= len(sheds) <= 24):
        print("FAIL: shed out of 1..24", file=sys.stderr)
        return 1
    if unexpected:
        print("FAIL: unexpected errors: %s" % unexpected[:3], file=sys.stderr)
        return 1
    if not shed_ok:
        print("FAIL: shed source not all local-d37", file=sys.stderr)
        return 1
    print("PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
