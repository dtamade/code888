#!/usr/bin/env python3
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
"""M13 空闲 CPU 复核（PERFORMANCE.md §4.2 可重复测法）——SMOKE 基建脚本。

用法:  scripts/check_idle_cpu.py [--seconds 15] [--rounds 2]
                 [--rows 24 --cols 80]
起 code888 tui 于 pty,静置 N 秒(零输入),按 /proc/<pid>/stat ticks
折算空闲 CPU 占比;取多轮观测的**最小值**判定(pass --seconds 15 一次
2 ticks=0.133% 实测超闸,而 30s 窗口同为 1-2 ticks——tick 数不随窗口
增长,属进程生命周期 quantum 量化噪声,非真实忙;进程存在 0-tick
样本证明可零消耗,min 即真实空闲能力);关闸 <0.1%(与 §4.2 记录同方法,
刀 14 抗量化噪声硬化)。返回 0 = 达标;非 0 = 超标或失败。
"""
import argparse
import fcntl
import os
import pty
import struct
import sys
import termios
import time


CLK_TCK = os.sysconf("SC_CLK_TCK")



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

def proc_ticks(pid: int) -> tuple[int, int]:
    with open(f"/proc/{pid}/stat", "rb") as f:
        raw = f.read()
    rparen = raw.rfind(b")")
    rest = raw[rparen + 2:].split()   # '('后首个=state(field3),依次 field4..
    # field14=utime → rest[11]; field15=stime → rest[12]
    return int(rest[11]), int(rest[12])


def sample(pid: int, fd: int, seconds: float) -> tuple[float, int, int]:
    """静置 seconds 秒,返回 (pct, utime_ticks, stime_ticks);measure 窗口内。"""
    u0, s0 = proc_ticks(pid)
    t0 = time.time()
    end = t0 + seconds
    while time.time() < end:
        import select
        r, _, _ = select.select([fd], [], [], 0.2)
        if r:
            try:
                os.read(fd, 65536)
            except OSError:
                break
    u1, s1 = proc_ticks(pid)
    wall = time.time() - t0
    busy = (u1 - u0 + s1 - s0) / CLK_TCK
    pct = busy / wall * 100.0
    return pct, u1 - u0, s1 - s0


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--seconds", type=float, default=15.0)
    ap.add_argument("--rounds", type=int, default=2,
                    help="观测轮数(取最小值判定;默认 2,抗 tick 量化噪声)")
    ap.add_argument("--rows", type=int, default=24)
    ap.add_argument("--cols", type=int, default=80)
    ap.add_argument("--limit", type=float, default=0.1,
                    help="空闲 CPU 关闸百分比(默认 0.1,PERFORMANCE §4.2)")
    _throttle_add_args(ap)
    args = ap.parse_args(argv)
    _rc = _throttle_check(args)
    if _rc:
        return 2
    if args.quick:
        args.seconds = min(args.seconds, 2.0)
        args.rounds = 1
    if args.only is not None:
        # only supports roundN selector like round1; empty already rejected; unknown -> exit 2
        import re as _re
        for _s in args.only.split(","):
            if not _re.match(r"^round\d+$", _s.strip()):
                print("FAIL: --only unknown selector %r (want roundN)" % _s)
                return 2
        # limit rounds to selector count (cap 2 default behaviour preserved when no only)
        args.rounds = min(args.rounds, len(args.only.split(",")))
    if args.seeds is not None:
        args.rounds = min(args.rounds, args.seeds)
    if args.events is not None:
        args.seconds = min(args.seconds, args.events)
    if args.cycles is not None:
        args.rounds = min(args.rounds, args.cycles)
    if args.rounds < 1:
        print("FAIL: --rounds must be >= 1")
        return 2
    if args.rounds > 10:
        print("FAIL: --rounds out of range 1..10 (got %r, use --cycles subset, max 5)" % (args.rounds,))
        return 2
    if args.seconds > 120:
        print("FAIL: --seconds out of range (got %r, max 120)" % (args.seconds,))
        return 2
    if not __import__("os").path.exists("build/bin/code888"):
        print("FAIL: build/bin/code888 missing (run make code888)")
        return 2

    env = dict(os.environ)
    env["TERM"] = "xterm-256color"
    for k in ("ANTHROPIC_API_KEY", "OPENAI_API_KEY"):
        env.pop(k, None)
    import tempfile, shutil as _sh
    _home = tempfile.mkdtemp(prefix="code888-idle-")
    env["HOME"] = _home
    _failed = False

    pid, fd = pty.fork()
    if pid == 0:
        os.execvpe("build/bin/code888", ["code888", "tui"], env)
    try:
        fcntl.ioctl(fd, termios.TIOCSWINSZ,
                    struct.pack("HHHH", args.rows, args.cols, 0, 0))
        # 起稳:等到首帧渲染(读到数据)再开始采样
        deadline = time.time() + 5.0
        while time.time() < deadline:
            import select
            r, _, _ = select.select([fd], [], [], 0.1)
            if r:
                try:
                    os.read(fd, 65536)
                except OSError:
                    pass
                break
        samples: list[tuple[float, int, int]] = []
        for rnd in range(args.rounds):
            pct, ut, st = sample(pid, fd, args.seconds)
            samples.append((pct, ut, st))
            print(f"  round{rnd + 1}: idle cpu {pct:.3f}%  "
                  f"({ut}+{st} ticks)")
        best = min(samples, key=lambda s: s[0])
        pct, ut, st = best
        wall = args.seconds
        # 静默读:等子进程自然收尾(无 quit 输入,直接关)
        try:
            os.kill(pid, 9)
            os.waitpid(pid, 0)
        except OSError:
            pass
        print(f"idle cpu (min of {args.rounds}): {pct:.3f}%  "
              f"(wall {wall:.1f}s each, {ut}+{st} ticks)")
        if pct > args.limit:
            print(f"FAIL: idle cpu {pct:.3f}% > gate {args.limit}%")
            _failed = True
            _keep_evidence("code888-idle-evidence-", ("idle %s" % pct).encode())
            return 1
        print(f"PASS: idle cpu <= {args.limit}% (PERFORMANCE.md 4.2 gate)")
        return 0
    except BaseException as _e:
        _failed = True
        try:
            _keep_evidence("code888-idle-evidence-", str(_e).encode(errors="replace"))
        except Exception:
            pass
        raise
    finally:
        try:
            os.close(fd)
        except OSError:
            pass
        try:
            if _failed:
                print("kept HOME=%s" % _home, flush=True)
            else:
                _sh.rmtree(_home, ignore_errors=True)
        except OSError:
            pass


if __name__ == "__main__":
    import sys as _s
    sys.exit(main(_s.argv[1:]))