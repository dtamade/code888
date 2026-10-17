#!/usr/bin/env python3
"""round8.4b 根导航时间线取证：Alt+↑×5 → Alt+↓ 是否回到根 2 顶。

目的：判定 smoke round8.4b（`alt+down root nav did not return to second
root`）是产品键路丢事件/不生效，还是 harness 读流/截止期假红。与
smoke_tui.run_tui 同口径（HOME/TERM/清 API key/后置 TIOCSWINSZ/退出预算/
一次迭代只写一个相位），但读循环记录 chunk 到达时刻，并对采样时刻做截断
重建，提取「消息区最上方可见框头（╭…❯ <marker>）」随时间的取值：
  - ↑ 链是否把视口停到根 1 顶（top=one-marker）；
  - ↓ 注入后 top 是否回到根 2 顶（top=two-marker）；
  - 退出前最后一屏的 top 是什么（smoke 断言口径）。

用法:
  python3 probes/tui_round84b_nav.py [--runs N] [--step 0.25]
                                     [--outdir build/logs] [--keep-home]
输出：每轮逐采样行 + 关键跳变时刻 + FINAL 判定；末尾 PROBE: runs=N reds=M。
"""
import argparse
import fcntl
import os
import pty
import re
import select
import struct
import sys
import tempfile
import termios
import time

_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(_ROOT, "scripts"))

import smoke_tui as st  # noqa: E402

MARKS = ["one-marker", "two-marker", "three-marker",
         "four-marker", "five-marker", "six-marker"]
# 框头摘要文本是消息各行拼接（"four-markerl2l3l4l5l6"）——只取首个
# <name>-marker，避免把拼接尾巴当成名字（旧式 [A-Za-z0-9-]+ 全吞）。
HDR_RE = re.compile(r"❯\s*([a-z]+)-marker")


def build_plan():
    """smoke build_long_convo 同形同刻：paste 相位 + 1.2s 后 Enter，最后一次
    Enter 在 16.2s；括号粘贴对（xterm 形）。"""
    def msg(kw):
        return kw + "\n" + "\n".join("l%d" % i for i in range(2, 7))

    ph = [(1.5, b"\x1b[200~" + msg(MARKS[0]).encode() + b"\x1b[201~")]
    t = 1.5
    for i in range(6):
        t += 1.2
        ph.append((t, b"\n"))
        if i < 5:
            t += 1.5
            ph.append((t, b"\x1b[200~" + msg(MARKS[i + 1]).encode() +
                       b"\x1b[201~"))
    assert abs(t - 16.2) < 1e-9, t
    return ph


def nav_plan():
    ph = build_plan()
    ph += [
        (18.7, b"\x1b[1;3A"),
        (19.5, b"\x1b[1;3A"),
        (20.3, b"\x1b[1;3A"),
        (21.1, b"\x1b[1;3A"),
        (21.9, b"\x1b[1;3A"),
        (22.7, b"\x1b[1;3B"),
        (26.3, b"/quit\n"),
    ]
    return ph


def top_marker(screen_rows):
    for row in screen_rows:
        if "╭" in row and "❯" in row:
            m = HDR_RE.search(row)
            if m:
                return m.group(1) + "-marker"
    return None


def run_timed(home, plan, idle_after=3.0):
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
    ap.add_argument("--step", type=float, default=0.25)
    ap.add_argument("--outdir", default=os.path.join(_ROOT, "build", "logs"))
    ap.add_argument("--keep-home", action="store_true")
    args = ap.parse_args()
    os.chdir(_ROOT)
    if not os.path.exists("build/bin/code888"):
        print("FAIL: build/bin/code888 missing")
        return 2
    os.makedirs(args.outdir, exist_ok=True)
    print("loadavg start: %s" % (os.getloadavg(),))
    reds = 0
    plan = nav_plan()
    for i in range(args.runs):
        home = tempfile.mkdtemp(prefix="code888-84b-")
        chunks, rc, t_exit = run_timed(home, list(plan))
        data = b"".join(c for _, c in chunks if not c.startswith(b"@"))
        inj = ["%s@%.2f" % (c.decode(), t) for t, c in chunks if c.startswith(b"@")]
        print("run %d: bytes=%d exit=%d t_exit=%.2fs home=%s" %
              (i, len(data), rc, t_exit, home))
        # 关键注入时刻：18-19（第一个 ↑）、22-24（↓）、26-27（/quit）
        acc = b""
        idx = 0
        last_top = None
        transitions = []
        t = args.step
        while t <= t_exit:
            while idx < len(chunks) and chunks[idx][0] <= t:
                if not chunks[idx][1].startswith(b"@"):
                    acc += chunks[idx][1]
                idx += 1
            rows = st.render_screen(acc)
            tm = top_marker(rows)
            scr = "\n".join(rows)
            if 17.5 <= t <= 27.5:
                print("  t=%.2f top=%s one=%d two=%d six=%d" % (
                    t, tm, "one-marker" in scr, "two-marker" in scr,
                    "six-marker" in scr))
            if tm != last_top:
                transitions.append((t, tm))
                last_top = tm
            t += args.step
        print("  transitions: %s" % ["%.2f:%s" % (a, b) for a, b in transitions])
        final_rows = st.render_screen(data)
        final_top = top_marker(final_rows)
        final = "\n".join(final_rows)
        red = (final_top != "two-marker") or ("one-marker" in final)
        print("  FINAL top=%s one=%d two=%d -> %s" % (
            final_top, "one-marker" in final, "two-marker" in final,
            "RED" if red else "green"))
        rec = os.path.join(args.outdir, "round-836-84b-%d.bin" % i)
        with open(rec, "wb") as f:
            f.write(data)
        tl = os.path.join(args.outdir, "round-836-84b-%d.tl" % i)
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
            if args.keep_home:
                print("--- home kept: %s ---" % home)
        elif not args.keep_home:
            import shutil
            shutil.rmtree(home, ignore_errors=True)
        time.sleep(0.2)
        print("  injections: %s" % inj)
    print("loadavg end: %s" % (os.getloadavg(),))
    print("PROBE: runs=%d reds=%d" % (args.runs, reds))
    return 0


if __name__ == "__main__":
    sys.exit(main())
