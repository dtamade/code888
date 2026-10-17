#!/usr/bin/env python3
"""round8.3 时间线取证：带时间戳的 PTY 捕获 + 分段屏幕重建。

目的：判定 round8.3 假红/RED 的**时间演化**——用户行/框线/回显分别在哪一
刻上屏、turn 何时终态（Idle）、产品启动是否迟（首字节晚于首个注入相位）。

与 smoke_tui.run_tui 同口径（HOME/TERM/清 API key/后置 TIOCSWINSZ/退出
预算），但读循环记录每个 chunk 的到达时刻，并对给定时刻做「截断重建」：
把 <= t 的字节喂给 smoke_tui.render_screen，得到该时刻的屏幕。

用法:
  python3 probes/tui_round83_timeline.py [--runs N] [--step 0.5]
                                        [--outdir build/logs]
                                        [--keep-home]
输出：每轮一行时间线摘要 + 落盘 raw/时间线；末尾 PROBE: runs=N reds=M。
"""
import argparse
import fcntl
import os
import pty
import select
import struct
import sys
import tempfile
import termios
import time

_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(_ROOT, "scripts"))

import smoke_tui as st  # noqa: E402

PLAN = [
    (1.5, b"abc def"),
    (2.3, b"\x1b[1;5D!"),
    (3.1, b"\x1b[1;5DX"),
    (3.9, b"\x1b[F?"),
    (5.1, b"\n"),
    (8.1, b"/quit\n"),
]


def run_timed(home, plan, idle_after=3.0):
    """run_tui 的时间戳版：返回 (chunks, exit_code, exit_time)."""
    for i in range(len(plan) - 1):
        if plan[i][0] >= plan[i + 1][0]:
            raise SystemExit("FAIL: phases must be strictly increasing")
    env = dict(os.environ)
    env["TERM"] = "xterm-256color"
    env.pop("ANTHROPIC_API_KEY", None)
    env.pop("OPENAI_API_KEY", None)
    env["HOME"] = home

    pid, fd = pty.fork()
    if pid == 0:
        os.execvpe("build/bin/code888", ["code888", "tui"], env)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))

    chunks = []
    start = time.time()
    written = 0
    exit_code = None
    exit_time = None
    while written < len(plan) or time.time() - start < plan[-1][0] + idle_after:
        now = time.time() - start
        if written < len(plan):
            t_i, bytes_i = plan[written][0], plan[written][1]
            if now >= t_i:
                os.write(fd, bytes_i)
                chunks.append((time.time() - start, b"@inject:%d" % written))
                written += 1
        try:
            r, _, _ = select.select([fd], [], [], 0.05)
            if r:
                d = os.read(fd, 65536)
                if not d:
                    break
                chunks.append((time.time() - start, d))
        except OSError:
            break
    try:
        p, stt = os.waitpid(pid, os.WNOHANG)
    except ChildProcessError:
        p, stt = -1, 0
    if p == 0:
        # 与 run_tui 同口径：退出预算内继续排空；排空字节并回语料
        p, stt, more = st._await_exit(pid, fd, b"", st._EXIT_BUDGET_S)
        if more:
            chunks.append((time.time() - start, more))
    if p == 0:
        os.kill(pid, 9)
        exit_code = -9
    else:
        try:
            exit_code = os.waitstatus_to_exitcode(stt)
        except Exception:
            exit_code = -99
    exit_time = time.time() - start
    try:
        os.close(fd)
    except OSError:
        pass
    return chunks, exit_code, exit_time


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--runs", type=int, default=1)
    ap.add_argument("--step", type=float, default=0.5)
    ap.add_argument("--outdir", default=os.path.join(_ROOT, "build", "logs"))
    ap.add_argument("--keep-home", action="store_true")
    args = ap.parse_args()
    os.chdir(_ROOT)
    if not os.path.exists("build/bin/code888"):
        print("FAIL: build/bin/code888 missing")
        return 2
    os.makedirs(args.outdir, exist_ok=True)
    reds = 0
    for i in range(args.runs):
        home = tempfile.mkdtemp(prefix="code888-timeline-")
        chunks, rc, t_exit = run_timed(home, list(PLAN))
        data = b"".join(c for _, c in chunks if not c.startswith(b"@"))
        print("run %d: bytes=%d exit=%d t_exit=%.2fs home=%s" %
              (i, len(data), rc, t_exit, home))
        # 首字节时刻（启动迟的判据）
        first = None
        for t, c in chunks:
            if not c.startswith(b"@"):
                first = t
                break
        inj = [(t, c) for t, c in chunks if c.startswith(b"@")]
        print("  first_byte=%.2fs injections=%s" %
              (first if first else -1.0, ["%s@%.2f" % (c.decode(), t) for t, c in inj]))
        # 分段重建：对每个采样时刻截断累积流喂仿真器
        acc = b""
        idx = 0
        marks = []
        t = args.step
        while t <= t_exit:
            while idx < len(chunks) and chunks[idx][0] <= t:
                if not chunks[idx][1].startswith(b"@"):
                    acc += chunks[idx][1]
                idx += 1
            scr = "\n".join(st.render_screen(acc))
            marks.append((t, "Xabc" in scr, "fake-reply" in scr, "响应" in scr,
                          "[Idle]" in scr, "[Inferring]" in scr))
            t += args.step
        for m in marks:
            print("  t=%.1f Xabc=%d reply=%d hdr=%d idle=%d inferring=%d" % m)
        final = "\n".join(st.render_screen(data))
        red = "Xabc" not in final
        print("  FINAL: %s" % ("RED" if red else "green"))
        rec = os.path.join(args.outdir, "round-836-timeline-%d.bin" % i)
        with open(rec, "wb") as f:
            f.write(data)
        # 分块时间线：t off len（off = 在拼接流中的绝对偏移；注入块负 len）
        tl = os.path.join(args.outdir, "round-836-timeline-%d.tl" % i)
        off = 0
        with open(tl, "w") as f:
            for t, c in chunks:
                if c.startswith(b"@"):
                    f.write("%.4f %d %d %s\n" % (t, -1, 0, c.decode()))
                else:
                    f.write("%.4f %d %d\n" % (t, off, len(c)))
                    off += len(c)
        if red:
            reds += 1
            print("--- red screen ---")
            print(final)
            if args.keep_home:
                print("--- home kept: %s ---" % home)
        elif not args.keep_home:
            import shutil
            shutil.rmtree(home, ignore_errors=True)
        time.sleep(0.2)
    print("PROBE: runs=%d reds=%d" % (args.runs, reds))
    return 0


if __name__ == "__main__":
    sys.exit(main())
