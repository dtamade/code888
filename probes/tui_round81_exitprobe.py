#!/usr/bin/env python3
"""Round8.1 exact-schedule reproduction with hung-process diagnostics.

Runs the exact phase schedule of smoke round8.1 N times. On "did not exit"
it snapshots /proc state, eu-stack backtrace, then probes /quit and Ctrl+C
while draining the PTY, dumping raw output + keeping the temp home.

Usage: python3 probes/tui_round81_exitprobe.py [N] [tag]

来源：R836 诊断期的一次性脚本 /tmp/r81repro.py，R837 收编入 probes/（内容一致 + 出处注记）。
加压请用本目录 spin-load.sh（README 约定），例如：
  probes/spin-load.sh 60 600 -- python3 probes/tui_round81_exitprobe.py 12 mainload
"""
import fcntl
import os
import pty
import select
import shutil
import struct
import subprocess
import sys
import tempfile
import termios
import time

BIN = "build/bin/code888"
PHASES = [
    (1.5, b"hello"),
    (2.3, b"\x1b[HX"),
    (3.1, b"\x1b[F!"),
    (4.3, b"\n"),
    (7.3, b"/quit\n"),
]
IDLE_AFTER = 3.0
T0 = 0.0
TAG = "r81"


def _rd(path):
    try:
        with open(path, "rb") as f:
            return f.read().decode("utf-8", "replace").strip()
    except OSError as e:
        return f"<{e}>"


def snap(pid, tag, out):
    out.append(f"== {tag} pid={pid} t={time.time() - T0:.2f}s")
    st = _rd(f"/proc/{pid}/status")
    keep = ("State", "Threads", "VmRSS", "voluntary_ctxt_switches",
            "nonvoluntary_ctxt_switches")
    out.append("status: " + "; ".join(
        ln for ln in st.splitlines()
        if ln.split(":")[0] in keep))
    out.append("wchan: " + _rd(f"/proc/{pid}/wchan"))
    out.append("syscall: " + _rd(f"/proc/{pid}/syscall"))
    out.append("stack: " + _rd(f"/proc/{pid}/stack"))
    try:
        tasks = sorted(os.listdir(f"/proc/{pid}/task"), key=int)
    except OSError:
        tasks = []
    for t in tasks:
        out.append(f"  tid {t}: wchan={_rd(f'/proc/{pid}/task/{t}/wchan')} "
                   f"syscall={_rd(f'/proc/{pid}/task/{t}/syscall')}")
    try:
        bt = subprocess.run(["eu-stack", "-p", str(pid)],
                            capture_output=True, timeout=30)
        out.append("eu-stack:\n" + bt.stdout.decode("utf-8", "replace")
                   + bt.stderr.decode("utf-8", "replace"))
    except (OSError, subprocess.TimeoutExpired) as e:
        out.append(f"eu-stack failed: {e}")


def drain(fd, data, tmo):
    """Read whatever arrives within tmo, appending to data; return data."""
    deadline = time.time() + tmo
    while True:
        left = deadline - time.time()
        if left <= 0:
            break
        r, _, _ = select.select([fd], [], [], min(0.05, left))
        if r:
            try:
                d = os.read(fd, 65536)
            except OSError:
                break
            if not d:
                break
            data += d
    return data


def run_once(n):
    global T0
    home = tempfile.mkdtemp(prefix=f"code888-{TAG}repro{n}-")
    env = dict(os.environ)
    env["TERM"] = "xterm-256color"
    env["HOME"] = home
    env.pop("ANTHROPIC_API_KEY", None)
    env.pop("OPENAI_API_KEY", None)
    pid, fd = pty.fork()
    if pid == 0:
        os.execvpe(BIN, ["code888", "tui"], env)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
    data = b""
    T0 = time.time()
    written = 0
    t_last_write = None
    t_exit = None
    t_restore = None
    t_stall_snap = None
    RESTORE = b"\x1b[?1049l"
    while True:
        now = time.time() - T0
        done_sched = (written >= len(PHASES)
                      and now >= PHASES[-1][0] + IDLE_AFTER)
        if t_exit is not None or done_sched:
            break
        if written < len(PHASES) and now >= PHASES[written][0]:
            os.write(fd, PHASES[written][1])
            if written == len(PHASES) - 1:
                t_last_write = time.time()
            written += 1
        try:
            p, st = os.waitpid(pid, os.WNOHANG)
        except ChildProcessError:
            p, st, t_exit = -1, 0, time.time()
            break
        if p != 0:
            t_exit = time.time()
            break
        r, _, _ = select.select([fd], [], [], 0.1)
        if r:
            try:
                d = os.read(fd, 65536)
            except OSError:
                break
            if not d:
                break
            data += d
            if t_restore is None and RESTORE in data:
                t_restore = time.time()
        if (t_restore is not None and t_stall_snap is None
                and t_exit is None and time.time() - t_restore > 0.5):
            t_stall_snap = time.time()
            _snap_after_restore = []
            snap(pid, "post-restore-stall", _snap_after_restore)
            with open(f"/tmp/{TAG}-stall{n}.diag", "w") as f:
                f.write("\n".join(_snap_after_restore))
            print(f"iter {n}: POST-RESTORE STALL snap -> "
                  f"/tmp/{TAG}-stall{n}.diag", flush=True)
    lat = None if t_exit is None or t_last_write is None else t_exit - t_last_write
    rd = None if t_restore is None or t_last_write is None else t_restore - t_last_write
    td = None if t_exit is None or t_restore is None else t_exit - t_restore
    if t_exit is None:
        try:
            p, st = os.waitpid(pid, os.WNOHANG)
        except ChildProcessError:
            p, st = -1, 0
    if p == 0:
        diag = []
        snap(pid, "alive-after-phases", diag)
        for probe in (b"/quit\n", b"\x03"):
            try:
                os.write(fd, probe)
            except OSError:
                pass
            deadline = time.time() + 2.0
            while time.time() < deadline:
                try:
                    p, st = os.waitpid(pid, os.WNOHANG)
                except ChildProcessError:
                    p, st = -1, 0
                if p != 0:
                    break
                data = drain(fd, data, 0.1)
            if p != 0:
                break
        if p == 0:
            snap(pid, "before-kill", diag)
            os.kill(pid, 9)
            try:
                os.waitpid(pid, 0)
            except ChildProcessError:
                pass
            with open(f"/tmp/{TAG}repro{n}.raw", "wb") as f:
                f.write(data)
            with open(f"/tmp/{TAG}repro{n}.diag", "w") as f:
                f.write("\n".join(diag))
            print(f"iter {n}: HUNG home={home} "
                  f"raw=/tmp/{TAG}repro{n}.raw diag=/tmp/{TAG}repro{n}.diag",
                  flush=True)
            return False
        shutil.rmtree(home, ignore_errors=True)
        print(f"iter {n}: SLOW-EXIT after probe "
              f"(rc={os.waitstatus_to_exitcode(st)}) "
              f"rd={'n/a' if rd is None else f'{rd:.2f}s'} "
              f"td={'n/a' if td is None else f'{td:.2f}s'}", flush=True)
        return True
    ec = os.waitstatus_to_exitcode(st)
    shutil.rmtree(home, ignore_errors=True)
    print(f"iter {n}: exited rc={ec} "
          f"lat={'n/a' if lat is None else f'{lat:.2f}s'} "
          f"rd={'n/a' if rd is None else f'{rd:.2f}s'} "
          f"td={'n/a' if td is None else f'{td:.2f}s'}", flush=True)
    return ec == 0


def main():
    global TAG
    n_runs = int(sys.argv[1]) if len(sys.argv) > 1 else 12
    if len(sys.argv) > 2:
        TAG = sys.argv[2]
    ok = 0
    for n in range(1, n_runs + 1):
        if run_once(n):
            ok += 1
    print(f"RESULT: {ok}/{n_runs} clean exits", flush=True)


if __name__ == "__main__":
    main()
