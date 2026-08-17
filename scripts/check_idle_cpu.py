#!/usr/bin/env python3
"""M13 空闲 CPU 复核（PERFORMANCE.md §4.2 可重复测法）——SMOKE 基建脚本。

用法:  scripts/check_idle_cpu.py [--seconds 15] [--rows 24 --cols 80]
起 code888 tui 于 pty,静置 N 秒(零输入),按 /proc/<pid>/stat ticks
折算空闲 CPU 占比;样本足够则断言 <0.1% 关闸(与 §4.2 记录同方法)。
返回 0 = 达标;非 0 = 超标或失败。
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


def proc_ticks(pid: int) -> tuple[int, int]:
    with open(f"/proc/{pid}/stat", "rb") as f:
        raw = f.read()
    rparen = raw.rfind(b")")
    rest = raw[rparen + 2:].split()   # '('后首个=state(field3),依次 field4..
    # field14=utime → rest[11]; field15=stime → rest[12]
    return int(rest[11]), int(rest[12])


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--seconds", type=float, default=15.0)
    ap.add_argument("--rows", type=int, default=24)
    ap.add_argument("--cols", type=int, default=80)
    ap.add_argument("--limit", type=float, default=0.1,
                    help="空闲 CPU 关闸百分比(默认 0.1,PERFORMANCE §4.2)")
    args = ap.parse_args()

    env = dict(os.environ)
    env["TERM"] = "xterm-256color"
    for k in ("ANTHROPIC_API_KEY", "OPENAI_API_KEY"):
        env.pop(k, None)
    import tempfile
    env["HOME"] = tempfile.mkdtemp(prefix="code888-idle-")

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
        u0, s0 = proc_ticks(pid)
        t0 = time.time()
        # 静置:只排空输出,零输入
        end = t0 + args.seconds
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
        print(f"idle cpu: {pct:.3f}%  (wall {wall:.1f}s, busy {busy:.3f}s, "
              f"{u1-u0}+{s1-s0} ticks)")
        # 静默读:等子进程自然收尾(无 quit 输入,直接关)
        try:
            os.kill(pid, 9)
            os.waitpid(pid, 0)
        except OSError:
            pass
        if pct > args.limit:
            print(f"FAIL: idle cpu {pct:.3f}% > gate {args.limit}%")
            return 1
        print(f"PASS: idle cpu <= {args.limit}% (PERFORMANCE.md 4.2 gate)")
        return 0
    finally:
        try:
            os.close(fd)
        except OSError:
            pass


if __name__ == "__main__":
    sys.exit(main())