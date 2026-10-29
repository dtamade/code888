#!/usr/bin/env python3
"""T-14 TUI 首帧 / 加载交互门禁探针（真 PTY，三档会话 × N 轮）。

目标（Plan T-14）：
  - 首帧 ≤ 90 ms（异步装载：首帧只渲染 loading 态，不等会话 I/O）
  - 63k 会话加载完成 ≤ 250 ms（S1；empty/12 为 ≤100 ms 的 S2 先行线）
  - 加载期间键入回显 ≤ 16 ms（流节拍；键路不等装载）
  - 峰值 RSS ≤ 32 MB、线程 < 64、inotify 实例 ≤ 4

三档：
  empty  空 HOME 首启（后台新建会话）
  12     12 事件夹具（`-r <id> tui`）
  63k    63000 事件夹具（`-r <id> tui`，默认剖面 default）

N=4 资源档（G-33）：三档跑完后并发起 4 个前端（63k，各独占夹具 HOME 副本），
断言单进程线程 <64、4 进程线程总和 <64、inotify 实例单进程 ≤4 且总和 ≤4
（监视实例不随会话数线性增长）。

用法：
  python3 probes/tui_load_gate.py [--rounds 5] [--sizes empty,12,63k]
      [--n4 4] [--bench-out build/logs/tui-load-bench.txt] [--json PATH]
      [--negative] [--keep] [--fixtures DIR]

  --negative 冻结注入（SIGSTOP/SIGCONT，不改产品代码）：首帧前停 300 ms、
              首帧后停 120 ms 再放键入令牌——探针必须判红（exit 0 = 已验证
              门禁能红）。正常模式 exit 0 = 全门通过。

bench 行（供 scripts/bench-check.sh 双层门）：
  tui.LoadGate.<size>.first-frame  N iters  <µs> µs/op ...
  tui.LoadGate.<size>.load         N iters  <µs> µs/op ...
  tui.LoadGate.<size>.echo-in-load N iters  <µs> µs/op ...
"""
from __future__ import annotations

import argparse
import fcntl
import json
import os
import pty
import re
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time
from urllib.parse import quote

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "scripts"))
import smoke_tui as st  # noqa: E402

FIRST_FRAME_GATE_MS = 90.0
ECHO_GATE_MS = 16.0
RSS_GATE_MB = 32.0
THREADS_GATE = 64
WATCH_GATE = 4
N4_SESSIONS = 4
ECHO_TOKEN = "Zq7"
ECHO_WAIT_MS = 400.0
QUIT_SETTLE_MS = 30.0
RUN_TIMEOUT_S = 20.0

SIZE_SPECS = {
    "empty": {"events": 0, "sid": "", "load_gate_ms": 100.0},
    "12": {"events": 12, "sid": "s-t14-12", "load_gate_ms": 100.0},
    "63k": {"events": 63000, "sid": "s-t14-63k", "load_gate_ms": 250.0},
}


def pct(values, p):
    if not values:
        return None
    vals = sorted(values)
    idx = min(len(vals) - 1, max(0, int(round((len(vals) - 1) * p))))
    return vals[idx]


def fmt(v, nd=1):
    return "n/a" if v is None else ("%.*f" % (nd, v))


def median(values):
    return pct(values, 0.5)


def default_workdir():
    """夹具工作根：优先 /tmp（Linux 常为 tmpfs），隔离存储抖动。

    TMPDIR 在本仓开发/CI 环境指向磁盘（~/.cache/gotmp）。同一份代码在
    磁盘根上，12 事件的 bind 会因 meta 写回/fsync 抬高约 70ms，探针测到
    的是存储而不是首帧/装载交互路径。夹具是探针脚手架，不该进入被测
    口径；/tmp 不可用时回退 TMPDIR。
    """
    if os.path.isdir("/tmp") and os.access("/tmp", os.W_OK):
        return tempfile.mkdtemp(prefix="code888-t14-", dir="/tmp")
    return tempfile.mkdtemp(prefix="code888-t14-")


def build_fixtures(base, sizes, gen_bin):
    """返回 {size: (home, sid)}；夹具目录确定性复用，meta 按本探针工作根改写。"""
    ws_root = os.path.join(base, "ws")
    os.makedirs(ws_root, exist_ok=True)
    key = quote(ws_root, safe="")
    out = {}
    for size in sizes:
        spec = SIZE_SPECS[size]
        home = os.path.join(base, "home-" + size)
        os.makedirs(home, exist_ok=True)
        sid = spec["sid"]
        if sid:
            bucket = os.path.join(home, "sessions", key)
            dest = os.path.join(bucket, sid)
            os.makedirs(bucket, exist_ok=True)
            if not os.path.isfile(os.path.join(dest, "events.jsonl")):
                print(
                    "GEN fixture size=%s events=%d -> %s"
                    % (size, spec["events"], dest),
                    flush=True,
                )
                subprocess.run(
                    [
                        gen_bin,
                        dest,
                        str(spec["events"]),
                        "--seed",
                        "20261019",
                        "--profile",
                        "default",
                    ],
                    check=True,
                )
            meta_path = os.path.join(dest, "meta.json")
            with open(meta_path, "r", encoding="utf-8") as f:
                meta = json.load(f)
            meta["id"] = sid
            meta["workspace_key"] = key
            meta["root"] = ws_root
            meta["title"] = "T-14 %s events" % size
            meta["provider_name"] = "fake"
            with open(meta_path, "w", encoding="utf-8") as f:
                json.dump(meta, f, ensure_ascii=False, separators=(",", ":"))
        out[size] = (home, sid)
    return out, ws_root


def proc_sample(pid):
    """(VmHWM MB, Threads, inotify fd count, inotify wd count) / None。"""
    try:
        with open("/proc/%d/status" % pid, "r", encoding="utf-8") as f:
            status = f.read()
    except OSError:
        return None
    rss_mb = 0.0
    threads = 0
    m = re.search(r"^VmHWM:\s+(\d+)\s+kB", status, re.M)
    if m:
        rss_mb = int(m.group(1)) / 1024.0
    m = re.search(r"^Threads:\s+(\d+)", status, re.M)
    if m:
        threads = int(m.group(1))
    instances = 0
    watches = 0
    fd_dir = "/proc/%d/fd" % pid
    try:
        fds = os.listdir(fd_dir)
    except OSError:
        fds = []
    for name in fds:
        try:
            link = os.readlink(os.path.join(fd_dir, name))
        except OSError:
            continue
        if "inotify" not in link:
            continue
        instances += 1
        try:
            with open(
                "/proc/%d/fdinfo/%s" % (pid, name), "r", encoding="utf-8"
            ) as f:
                watches += f.read().count("inotify wd:")
        except OSError:
            pass
    return rss_mb, threads, instances, watches


def launch(bin_path, home, ws_root, sid):
    env = dict(os.environ)
    env["HOME"] = home
    env["TERM"] = "xterm-256color"
    for key in (
        "ANTHROPIC_API_KEY",
        "OPENAI_API_KEY",
        "CODE888_CLAUDE_API_KEY",
        "CODE888_OPENAI_API_KEY",
        "CODE888_PROVIDER",
    ):
        env.pop(key, None)
    pid, fd = pty.fork()
    if pid == 0:
        try:
            os.chdir(ws_root)
            argv = [bin_path]
            if sid:
                argv += ["-r", sid]
            argv += ["tui"]
            os.execvpe(bin_path, argv, env)
        except BaseException:
            os._exit(127)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
    return pid, fd


def run_one(bin_path, home, ws_root, sid, negative=False):
    pid, fd = launch(bin_path, home, ws_root, sid)
    t0 = time.monotonic()
    data = b""
    screen = ""
    first_frame = None
    load_done = None
    echo_sent = None
    echo_at = None
    quit_sent = False
    exited = False
    rss_peak = 0.0
    threads_max = 0
    watch_max = 0
    wd_max = 0
    next_proc = t0
    next_stop = t0
    stop_stage = 0
    if negative:
        os.kill(pid, signal.SIGSTOP)
        next_stop = t0 + 0.300
        stop_stage = 1
    status = None
    try:
        while True:
            now = time.monotonic()
            if now - t0 > RUN_TIMEOUT_S:
                status = "timeout"
                break
            # 负向注入：SIGCONT 推进下一阶段
            if negative and stop_stage and now >= next_stop:
                os.kill(pid, signal.SIGCONT)
                stop_stage = 0
            # 读取 PTY
            try:
                ready, _, _ = select.select([fd], [], [], 0.001)
            except OSError:
                break
            if ready:
                try:
                    chunk = os.read(fd, 65536)
                except OSError:
                    chunk = b""
                if not chunk:
                    exited = True
                    try:
                        _, wst = os.waitpid(pid, 0)
                        status = os.waitstatus_to_exitcode(wst)
                    except OSError:
                        status = None
                    break
                data += chunk
                screen = "\n".join(st.render_screen(data))
                if first_frame is None and "ws=" in screen:
                    first_frame = (time.monotonic() - t0) * 1000.0
                    if negative and not stop_stage:
                        os.kill(pid, signal.SIGSTOP)
                        stop_stage = 2
                        next_stop = time.monotonic() + 0.120
                    echo_sent = time.monotonic()
                    try:
                        os.write(fd, ECHO_TOKEN.encode())
                    except OSError:
                        pass
                if first_frame is not None and load_done is None:
                    m = re.search(r"session=[A-Za-z0-9._-]+", screen)
                    if m:
                        load_done = (time.monotonic() - t0) * 1000.0
                if echo_sent is not None and echo_at is None:
                    if st._composer_has(ECHO_TOKEN)(screen):
                        echo_at = (time.monotonic() - echo_sent) * 1000.0
            # 进程采样（峰值单调；实例/线程取观测最大）
            now = time.monotonic()
            if now >= next_proc:
                sample = proc_sample(pid)
                if sample is not None:
                    rss_peak = max(rss_peak, sample[0])
                    threads_max = max(threads_max, sample[1])
                    watch_max = max(watch_max, sample[2])
                    wd_max = max(wd_max, sample[3])
                next_proc = now + 0.002
            # 收尾：装载完成 + 回显测得（或等待超时）+ 短暂沉降后 /quit
            if load_done is not None and not quit_sent:
                echo_ready = echo_at is not None or (
                    echo_sent is not None
                    and (now - echo_sent) * 1000.0 >= ECHO_WAIT_MS
                )
                if echo_ready and (
                    (now - t0) * 1000.0 >= load_done + QUIT_SETTLE_MS
                ):
                    try:
                        os.write(fd, b"\x7f\x7f\x7f/quit\n")
                    except OSError:
                        pass
                    quit_sent = True
            wpid, wst = os.waitpid(pid, os.WNOHANG)
            if wpid != 0:
                status = "exit"
                status = os.waitstatus_to_exitcode(wst)
                exited = True
                break
        if not exited:
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
            try:
                os.waitpid(pid, 0)
            except OSError:
                pass
            status = status or "killed"
    finally:
        try:
            os.close(fd)
        except OSError:
            pass
    now = time.monotonic()
    return {
        "first_frame_ms": first_frame,
        "load_ms": load_done,
        "echo_ms": echo_at,
        "echo_in_load": bool(
            echo_sent is not None
            and load_done is not None
            and (echo_sent - t0) * 1000.0 < load_done
        ),
        "load_window_ms": (
            None
            if first_frame is None or load_done is None
            else load_done - first_frame
        ),
        "rss_peak_mb": rss_peak,
        "threads": threads_max,
        "watch_instances": watch_max,
        "watch_descriptors": wd_max,
        "elapsed_ms": (now - t0) * 1000.0,
        "exit": status,
    }


def run_parallel(bin_path, base, ws_root, src_home, sid, count):
    """N 个独立 TUI 前端并发（G-33）：每进程独占一份夹具 HOME。

    TUI 的设计是「一个前端绑定一个会话」（单写者），多会话 = 多前端。
    共享同一 HOME 会让多进程同时写 meta，探针测到锁/写冲突而非资源预算；
    故复制 HOME（夹具 10.9 MB × N，tmpfs 上开销可忽略）。
    """
    homes = []
    for i in range(count):
        dst = os.path.join(base, "home-n4-%d" % i)
        if not os.path.isdir(dst):
            shutil.copytree(src_home, dst)
        homes.append(dst)

    procs = []
    for i, home in enumerate(homes):
        pid, fd = launch(bin_path, home, ws_root, sid)
        procs.append(
            {
                "idx": i,
                "pid": pid,
                "fd": fd,
                "t0": time.monotonic(),
                "data": b"",
                "first": None,
                "load": None,
                "quit": False,
                "exited": False,
                "status": None,
                "rss": 0.0,
                "threads": 0,
                "watch": 0,
                "wd": 0,
            }
        )
    deadline = time.monotonic() + RUN_TIMEOUT_S
    try:
        while time.monotonic() < deadline:
            all_exited = True
            for p in procs:
                if p["exited"]:
                    continue
                all_exited = False
                try:
                    ready, _, _ = select.select([p["fd"]], [], [], 0)
                except OSError:
                    ready = []
                if ready:
                    try:
                        chunk = os.read(p["fd"], 65536)
                    except OSError:
                        chunk = b""
                    if chunk:
                        p["data"] += chunk
                        screen = "\n".join(st.render_screen(p["data"]))
                        now = time.monotonic()
                        if p["first"] is None and "ws=" in screen:
                            p["first"] = (now - p["t0"]) * 1000.0
                        if p["first"] is not None and p["load"] is None:
                            if re.search(r"session=[A-Za-z0-9._-]+", screen):
                                p["load"] = (now - p["t0"]) * 1000.0
                sample = proc_sample(p["pid"])
                if sample is not None:
                    p["rss"] = max(p["rss"], sample[0])
                    p["threads"] = max(p["threads"], sample[1])
                    p["watch"] = max(p["watch"], sample[2])
                    p["wd"] = max(p["wd"], sample[3])
                if p["load"] is not None and not p["quit"]:
                    if (time.monotonic() - p["t0"]) * 1000.0 >= p["load"] + QUIT_SETTLE_MS:
                        try:
                            os.write(p["fd"], b"\x7f\x7f\x7f/quit\n")
                        except OSError:
                            pass
                        p["quit"] = True
                pid, wst = os.waitpid(p["pid"], os.WNOHANG)
                if pid != 0:
                    p["status"] = os.waitstatus_to_exitcode(wst)
                    p["exited"] = True
            if all_exited:
                break
    finally:
        for p in procs:
            if not p["exited"]:
                try:
                    os.kill(p["pid"], signal.SIGKILL)
                except OSError:
                    pass
                try:
                    os.waitpid(p["pid"], 0)
                except OSError:
                    pass
            try:
                os.close(p["fd"])
            except OSError:
                pass
    return [
        {
            "idx": p["idx"],
            "first_frame_ms": p["first"],
            "load_ms": p["load"],
            "rss_peak_mb": p["rss"],
            "threads": p["threads"],
            "watch_instances": p["watch"],
            "watch_descriptors": p["wd"],
            "exit": p["status"],
        }
        for p in procs
    ]


def gate_parallel(rows):
    """G-33：N=4 并发前端的进程级资源预算。

    - 单进程线程 <64（目标门；实测 2）。
    - N 进程线程总和 <64（N=4 档预算，防「每会话起线程池」的线性膨胀）。
    - inotify 实例：单进程 ≤4 且总和 ≤4（监视实例不随会话数线性增长）。
    """
    checks = []
    threads = [r["threads"] for r in rows]
    watches = [r["watch_instances"] for r in rows]
    tmax = max(threads, default=0)
    tsum = sum(threads)
    wmax = max(watches, default=0)
    wsum = sum(watches)
    checks.append(("threads-max", tmax < THREADS_GATE, "max=%d gate<%d" % (tmax, THREADS_GATE)))
    checks.append(
        ("threads-total", tsum < THREADS_GATE, "sum=%d gate<%d (N=%d)" % (tsum, THREADS_GATE, len(rows)))
    )
    checks.append(("watch-max", wmax <= WATCH_GATE, "max=%d gate<=%d" % (wmax, WATCH_GATE)))
    checks.append(
        (
            "watch-total",
            wsum <= WATCH_GATE,
            "sum=%d gate<=%d (non-linear across N=%d)" % (wsum, WATCH_GATE, len(rows)),
        )
    )
    bad_exit = [r["exit"] for r in rows if r["exit"] != 0]
    checks.append(("clean-exit", not bad_exit, "bad=%r" % (bad_exit,) if bad_exit else "all zero"))
    return checks


def gate_rounds(rows, spec, require_echo_in_load):
    """单档判定；返回 [(metric, ok, detail)]。"""
    checks = []
    ff = [r["first_frame_ms"] for r in rows if r["first_frame_ms"] is not None]
    ld = [r["load_ms"] for r in rows if r["load_ms"] is not None]
    ff_med = median(ff)
    ld_med = median(ld)
    checks.append(
        (
            "first-frame",
            ff_med is not None and ff_med <= FIRST_FRAME_GATE_MS,
            "p50=%sms gate<=%sms n=%d" % (fmt(ff_med), fmt(FIRST_FRAME_GATE_MS), len(ff)),
        )
    )
    checks.append(
        (
            "load-complete",
            ld_med is not None and ld_med <= spec["load_gate_ms"],
            "p50=%sms gate<=%sms n=%d" % (fmt(ld_med), fmt(spec["load_gate_ms"]), len(ld)),
        )
    )
    in_load = [r["echo_ms"] for r in rows if r["echo_in_load"] and r["echo_ms"] is not None]
    echo_med = median(in_load)
    if require_echo_in_load and not in_load:
        checks.append(("echo-in-load", False, "no during-load sample (load window too short)"))
    elif in_load:
        checks.append(
            (
                "echo-in-load",
                echo_med <= ECHO_GATE_MS,
                "p50=%sms gate<=%sms n=%d" % (fmt(echo_med), fmt(ECHO_GATE_MS), len(in_load)),
            )
        )
    else:
        checks.append(("echo-in-load", True, "no during-load sample (size load window < key trip)"))
    rss = max((r["rss_peak_mb"] for r in rows), default=0.0)
    checks.append(("rss-peak", rss <= RSS_GATE_MB, "max=%.1fMB gate<=%.1fMB" % (rss, RSS_GATE_MB)))
    thr = max((r["threads"] for r in rows), default=0)
    checks.append(("threads", thr < THREADS_GATE, "max=%d gate<%d" % (thr, THREADS_GATE)))
    wt = max((r["watch_instances"] for r in rows), default=0)
    checks.append(("watch-instances", wt <= WATCH_GATE, "max=%d gate<=%d" % (wt, WATCH_GATE)))
    bad_exit = [r["exit"] for r in rows if r["exit"] != 0]
    checks.append(
        ("clean-exit", not bad_exit, "bad=%r" % (bad_exit,) if bad_exit else "all zero")
    )
    return checks


def benchstat_line(name, vals):
    """T-17 标定出口：跨轮次 p50/P95/P99/mean（µs），供 bench-check 读中位数。"""
    if not vals:
        return None
    med = median(vals) * 1000.0
    p95 = pct(vals, 0.95) * 1000.0
    p99 = pct(vals, 0.99) * 1000.0
    mean = sum(vals) / len(vals) * 1000.0
    return (
        "BENCHSTAT %s median_us=%.3f p95_us=%.3f p99_us=%.3f mean_us=%.3f "
        "samples=%d iters=1" % (name, med, p95, p99, mean, len(vals))
    )


def bench_lines(size, rows):
    out = []
    spec = SIZE_SPECS[size]
    for metric, key in (
        ("first-frame", "first_frame_ms"),
        ("load", "load_ms"),
    ):
        vals = [r[key] for r in rows if r[key] is not None]
        if not vals:
            continue
        us = median(vals) * 1000.0
        out.append(
            "tui.LoadGate.%s.%s %d iters %.3f µs/op %.3f Kops/s 0.000 stddev"
            % (size, metric, len(vals), us, 1000.0 / us if us > 0 else 0.0)
        )
        stat = benchstat_line("tui.LoadGate.%s.%s" % (size, metric), vals)
        if stat:
            out.append(stat)
    echo = [r["echo_ms"] for r in rows if r["echo_in_load"] and r["echo_ms"] is not None]
    if echo:
        us = median(echo) * 1000.0
        out.append(
            "tui.LoadGate.%s.echo-in-load %d iters %.3f µs/op %.3f Kops/s 0.000 stddev"
            % (size, len(echo), us, 1000.0 / us if us > 0 else 0.0)
        )
        stat = benchstat_line("tui.LoadGate.%s.echo-in-load" % size, echo)
        if stat:
            out.append(stat)
    del spec
    return out


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--rounds", type=int, default=5)
    ap.add_argument("--sizes", default="empty,12,63k")
    ap.add_argument(
        "--n4",
        type=int,
        default=N4_SESSIONS,
        help="N=4 并发前端资源档（0=关闭；需 sizes 含 63k）",
    )
    ap.add_argument("--bin", default=os.path.join(ROOT, "build/bin/code888"))
    ap.add_argument(
        "--gen", default=os.path.join(ROOT, "build/bin/gen_session_fixture")
    )
    ap.add_argument("--fixtures", default=None, help="fixture/workdir base (default: temp)")
    ap.add_argument("--bench-out", default=None)
    ap.add_argument("--json", default=None)
    ap.add_argument("--negative", action="store_true")
    ap.add_argument("--keep", action="store_true")
    args = ap.parse_args(argv)

    sizes = [s.strip() for s in args.sizes.split(",") if s.strip()]
    unknown = [s for s in sizes if s not in SIZE_SPECS]
    if unknown:
        print("FAIL: unknown sizes %r (known: %s)" % (unknown, ",".join(SIZE_SPECS)))
        return 2
    if not os.path.isfile(args.bin):
        print("FAIL: %s missing (run make code888)" % args.bin)
        return 2
    if any(SIZE_SPECS[s]["sid"] for s in sizes) and not os.path.isfile(args.gen):
        print("FAIL: %s missing (run make gen-session-fixture)" % args.gen)
        return 2
    if args.rounds < 1 or args.rounds > 50:
        print("FAIL: --rounds must be 1..50")
        return 2

    base = args.fixtures or default_workdir()
    os.makedirs(base, exist_ok=True)
    print("T-14 TUI load gate")
    print(
        "host=%s nproc=%s loadavg=%s"
        % (
            os.uname().sysname + " " + os.uname().release,
            os.cpu_count(),
            ",".join("%.2f" % x for x in os.getloadavg()),
        ),
        flush=True,
    )
    print(
        "sizes=%s rounds=%d negative=%s base=%s"
        % (",".join(sizes), args.rounds, args.negative, base),
        flush=True,
    )
    fixtures, ws_root = build_fixtures(base, sizes, args.gen)

    report = {"sizes": {}, "gates": {}, "n4": None, "negative": args.negative}
    failures = []
    bench = []
    for size in sizes:
        home, sid = fixtures[size]
        rows = []
        print("== size=%s home=%s sid=%s" % (size, home, sid or "(new)"), flush=True)
        for r in range(args.rounds):
            row = run_one(args.bin, home, ws_root, sid, negative=args.negative)
            rows.append(row)
            print(
                "  r%d first_frame=%sms load=%sms echo=%sms in_load=%d "
                "rss=%.1fMB threads=%d watch=%d wd=%d elapsed=%sms exit=%r"
                % (
                    r,
                    fmt(row["first_frame_ms"]),
                    fmt(row["load_ms"]),
                    fmt(row["echo_ms"]),
                    int(row["echo_in_load"]),
                    row["rss_peak_mb"],
                    row["threads"],
                    row["watch_instances"],
                    row["watch_descriptors"],
                    fmt(row["elapsed_ms"], 0),
                    row["exit"],
                ),
                flush=True,
            )
        checks = gate_rounds(rows, SIZE_SPECS[size], size == "63k")
        report["sizes"][size] = {"rows": rows, "checks": checks}
        for metric, ok, detail in checks:
            print("  %s %-16s %s" % ("PASS" if ok else "FAIL", metric, detail), flush=True)
            if not ok:
                failures.append("%s/%s: %s" % (size, metric, detail))
        bench.extend(bench_lines(size, rows))

    if args.n4 > 0 and not args.negative and "63k" in fixtures:
        home, sid = fixtures["63k"]
        print("== n4=%d concurrent frontends (63k, G-33)" % args.n4, flush=True)
        rows = run_parallel(args.bin, base, ws_root, home, sid, args.n4)
        for r in rows:
            print(
                "  p%d first_frame=%sms load=%sms rss=%.1fMB threads=%d watch=%d wd=%d exit=%r"
                % (
                    r["idx"],
                    fmt(r["first_frame_ms"]),
                    fmt(r["load_ms"]),
                    r["rss_peak_mb"],
                    r["threads"],
                    r["watch_instances"],
                    r["watch_descriptors"],
                    r["exit"],
                ),
                flush=True,
            )
        checks = gate_parallel(rows)
        report["n4"] = {"rows": rows, "checks": checks}
        for metric, ok, detail in checks:
            print("  %s %-16s %s" % ("PASS" if ok else "FAIL", metric, detail), flush=True)
            if not ok:
                failures.append("n4/%s: %s" % (metric, detail))

    report["gates"]["failures"] = failures
    report["gates"]["bench"] = bench
    if args.negative:
        reddened = len(failures) > 0
        print(
            "NEGATIVE: %s (%d gate violation(s))"
            % ("gate reddened as expected" if reddened else "gate STAYED GREEN", len(failures)),
            flush=True,
        )
        rc = 0 if reddened else 1
    else:
        print(
            "RESULT: %s%s"
            % ("PASS" if not failures else "FAIL", "" if not failures else " (%d)" % len(failures)),
            flush=True,
        )
        for item in failures:
            print("  - " + item, flush=True)
        rc = 0 if not failures else 1

    if args.bench_out:
        os.makedirs(os.path.dirname(os.path.abspath(args.bench_out)), exist_ok=True)
        with open(args.bench_out, "w", encoding="utf-8") as f:
            f.write("\n".join(bench) + ("\n" if bench else ""))
    if args.json:
        os.makedirs(os.path.dirname(os.path.abspath(args.json)), exist_ok=True)
        with open(args.json, "w", encoding="utf-8") as f:
            json.dump(report, f, ensure_ascii=False, indent=2)
    if not args.keep and not args.fixtures:
        import shutil

        shutil.rmtree(base, ignore_errors=True)
    return rc


if __name__ == "__main__":
    sys.exit(main())
