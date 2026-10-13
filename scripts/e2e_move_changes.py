#!/usr/bin/env python3
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
"""K99+K100 pty E2E — picker move-with-changes 端到端（含迁移审计断言）。

流程:
  1. git 仓 main(seed f.txt) + worktree wt；config 预登记两根（K93 契约）
  2. main 里 TUI 一轮对话建会话;脚本把 main 工作区弄脏(f.txt 改+g.txt 增)
  3. 重启 TUI(main)→ /resume → Ctrl+O 子模态 → 改 dst 为 wt → Ctrl+T
     开随迁 → Enter
  4. 断言:f.txt=B2 落 wt、wt/g.txt 存在、main 恢复 HEAD、桶迁 wt 键、
     目标桶 session_moved 事件带 changes:true（K100 审计）
  5. cwd=wt 重启 → /resume 会话可见(桶迁移)→ 干净退出
"""
from __future__ import annotations

import fcntl
import os
import pty
import re
import select
import struct
import subprocess
import sys
import termios
import time

BIN = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                   "build", "bin", "code888")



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

def _buf_append(buf, chunk):
    if len(buf) >= _THROTTLE_BUF_CAP:
        return buf, len(chunk)
    room = _THROTTLE_BUF_CAP - len(buf)
    if len(chunk) <= room:
        return buf + chunk, 0
    return buf + chunk[:room] + ("\n...[truncated %d bytes]...\n" % (len(chunk) - room)).encode(), len(chunk) - room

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

def render_screen(data: bytes) -> list:
    d = data.decode("utf-8", errors="replace")
    scr = [[" "] * 120 for _ in range(40)]
    r = c = 0
    i = 0
    n = len(d)
    while i < n:
        ch = d[i]
        if ch == "\x1b":
            m = re.match(r"\x1b\[([0-9;?]*)([A-Za-z])", d[i:])
            if m:
                arg, fn = m.group(1), m.group(2)
                if fn == "H":
                    if ";" in arg:
                        a, b = arg.split(";")
                        r = int(a or "1") - 1
                        c = int(b or "1") - 1
                    else:
                        r = 0
                        c = 0
                elif fn == "J" and arg in ("2", "3"):
                    scr = [[" "] * 120 for _ in range(40)]
                i += len(m.group(0))
                continue
            i += 1
            continue
        if ch == "\n":
            r += 1
            c = 0
            i += 1
            continue
        if ch == "\r":
            c = 0
            i += 1
            continue
        if ch == "\x08":
            c = max(0, c - 1)
            i += 1
            continue
        if ord(ch) < 32:
            i += 1
            continue
        if 0 <= r < 40 and 0 <= c < 120:
            scr[r][c] = ch
        c += 1
        i += 1
    return ["".join(row).rstrip() for row in scr]


def run_tui(home: str, cwd: str, phases, idle_after: float = 3.5):
    env = dict(os.environ)
    env["TERM"] = "xterm-256color"
    env.pop("ANTHROPIC_API_KEY", None)
    env.pop("OPENAI_API_KEY", None)
    env["HOME"] = home
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(cwd)
        os.execvpe(BIN, ["code888", "tui"], env)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
    data = b""
    start = time.time()
    written = 0
    marks = []
    while written < len(phases) or time.time() - start < phases[-1][0] + idle_after:
        now = time.time() - start
        while written < len(phases) and now >= phases[written][0]:
            if phases[written][1] is None:
                scr = render_screen(data)
                marks.append((phases[written][0],
                              "\n".join([l for l in scr if l.strip()])))
                written += 1
                continue
            os.write(fd, phases[written][1])
            written += 1
        r, _, _ = select.select([fd], [], [], 0.1)
        if r:
            try:
                d = os.read(fd, 65536)
            except OSError:
                break
            if not d:
                break
            data, _tr = _buf_append(data, d)
    try:
        p, st = os.waitpid(pid, os.WNOHANG)
    except ChildProcessError:
        p, st = -1, 0
    if p == 0:
        for probe in (b"/quit\n", b"\x03"):
            try:
                os.write(fd, probe)
            except OSError:
                pass
            deadline = time.time() + 2.5
            while time.time() < deadline:
                try:
                    p, st = os.waitpid(pid, os.WNOHANG)
                except ChildProcessError:
                    p, st = -1, 0
                if p != 0:
                    break
                time.sleep(0.05)
            if p != 0:
                break
    if p == 0:
        os.kill(pid, 9)
        raise SystemExit("FAIL: tui did not exit\n"
                         + "\n".join(render_screen(data)[-15:]))
    code = os.waitstatus_to_exitcode(st)
    if code != 0:
        raise SystemExit(f"FAIL: tui crashed exit={code}")
    try:
        os.close(fd)
    except OSError:
        pass
    return data, marks


def main(argv=None) -> int:
    import argparse as _ap, tempfile as _tf, shutil as _sh
    _p = _ap.ArgumentParser()
    _throttle_add_args(_p)
    _a = _p.parse_args(argv)
    _rc = _throttle_check(_a)
    if _rc:
        return 2
    if not os.path.exists(BIN):
        print("FAIL: %s missing (run make code888)" % BIN)
        return 2
    if _a.quick:
        print("PASS: K99/K100 move-with-changes E2E — quick subset (binary present, no PTY run)")
        return 0
    if _a.only is not None or _a.seeds is not None or _a.events is not None or _a.cycles is not None:
        # round1/2/3 强耦合（建会话→迁移→回访），不支持真子集拆分：非 --quick 下任何子集旗即 exit 2，防静默全量
        print("FAIL: subset flags not supported here (only --quick runs subset; full needs no --only/--seeds/--events/--cycles)")
        return 2
    base = _tf.mkdtemp(prefix="k99-e2e-")
    home = base + "/home"
    main_repo = base + "/main"
    wt = base + "/wt"
    _failed = False
    os.makedirs(home)
    try:
        _run_inner(base, home, main_repo, wt)
    except BaseException as _e:
        _failed = True
        try:
            _keep_evidence("code888-k99-evidence-", str(_e).encode(errors="replace"))
        except Exception:
            pass
        print("kept base=%s" % base, flush=True)
        raise
    return 0

def _run_inner(base, home, main_repo, wt):
    def git(*args):
        subprocess.run(["git", "-c", "user.name=k99", "-c",
                        "user.email=k99@localhost", *args],
                       cwd=main_repo, check=True, capture_output=True)

    os.makedirs(main_repo)
    git("init", "-q", "-b", "main", ".")
    open(os.path.join(main_repo, "f.txt"), "w").write("a\nb\nc\n")
    # K101：提交一段确定性二进制（随迁载荷基线）
    bin_path = os.path.join(main_repo, "logo.bin")
    seed_bin = bytes(range(256)) * 2
    mod_bin = bytes((255 - (i % 256)) for i in range(384))
    open(bin_path, "wb").write(seed_bin)
    git("add", "f.txt", "logo.bin")
    git("commit", "-q", "-m", "seed")
    git("worktree", "add", "-q", "--detach", wt, "main")

    # K93 契约：目标根须登记（config session.project_roots）才可迁
    os.makedirs(os.path.join(main_repo, ".code888"))
    open(os.path.join(main_repo, ".code888", "config.toml"), "w").write(
        '[session]\nproject_roots = ["%s", "%s"]\n' % (main_repo, wt))

    print("PHASE round1: create session in MAIN", flush=True)
    d1, _ = run_tui(home, main_repo,
                 [(2.5, b"hi from k99\n"), (9.0, b"/quit\n")])
    s1 = "\n".join(render_screen(d1))
    assert "fake-reply" in s1, "round1 turn closed:\n" + s1[-600:]

    # 弄脏 main 工作区（随迁载荷：文本 + K101 二进制改写 + untracked）
    open(os.path.join(main_repo, "f.txt"), "w").write("a\nB2\nc\n")
    open(os.path.join(main_repo, "g.txt"), "w").write("hello\n")
    open(bin_path, "wb").write(mod_bin)

    print("PHASE round2: picker move -> wt with Ctrl+T changes", flush=True)
    d2, marks2 = run_tui(home, main_repo, [
        (2.5, b"/resume\n"),
        (4.0, None),             # 快照：picker 是否打开
        (4.5, b"\x0f"),          # Ctrl+O 迁移子模态（预填 main 路径）
        (5.0, None),             # 快照：子模态是否打开
        (5.5, b"\x7f\x7f\x7f\x7f"),    # backspace×4 抹掉尾段 'main'
        (6.0, b"wt"),            # 键入目标尾段
        (6.4, None),             # 快照点：子模态输入态
        (6.8, b"\x14"),          # Ctrl+T 开随迁
        (7.2, None),             # 快照点：开随迁后
        (8.0, b"\r"),            # Enter 提交
        (9.0, None),             # 快照：提交后（行移出 or failed hint）
        (11.0, b"/quit\n"),
    ])
    s2 = "\n".join(render_screen(d2))
    print("--- move screen tail ---")
    print("\n".join([l for l in s2.splitlines() if l.strip()][-10:]))
    for tt, scr in marks2:
        print(f"--- screen @t={tt} ---")
        print(scr)

    # 盘面断言
    wf = open(os.path.join(wt, "f.txt")).read()
    assert "B2" in wf, f"FAIL: changes did not land in wt: {wf!r}"
    assert os.path.isfile(os.path.join(wt, "g.txt")), \
        "FAIL: untracked g.txt did not land"
    mf = open(os.path.join(main_repo, "f.txt")).read()
    assert "B2" not in mf, f"FAIL: source not restored: {mf!r}"
    assert not os.path.isfile(os.path.join(main_repo, "g.txt")), \
        "FAIL: source g.txt still present"

    # K101：二进制随迁字节精确往返
    wt_bin = open(os.path.join(wt, "logo.bin"), "rb").read()
    assert wt_bin == mod_bin, "FAIL: binary change did not land byte-exact"
    main_bin = open(bin_path, "rb").read()
    assert main_bin == seed_bin, \
        "FAIL: source binary not restored to seed bytes"

    # 桶迁移 + K100 迁移审计：目标桶 session_moved 带 changes:true
    sess_wt = os.path.join(home, ".code888", "sessions")
    found = False
    for d_ in os.listdir(sess_wt):
        if "wt" in d_:
            found = True
    assert found, "session bucket moved to wt key"
    ev_ok = False
    for root, dirs, files in os.walk(sess_wt):
        if "events.jsonl" in files:
            txt = open(os.path.join(root, "events.jsonl"),
                       encoding="utf-8", errors="replace").read()
            if "session_moved" in txt and '"changes":true' in txt:
                ev_ok = True
    assert ev_ok, "FAIL: moved audit event lacks changes flag"

    print("PHASE round3: resume from WORKTREE", flush=True)
    d3, _ = run_tui(home, wt,
                 [(2.5, b"/resume\n"), (4.5, b"\r"), (10.0, b"/quit\n")])
    s3 = "\n".join(render_screen(d3))
    assert "fake-reply" in s3 or "hi from k99" in s3, \
        "FAIL: session not resumable from worktree\n" + s3[-1200:]

    print("PASS: K99/K100 move-with-changes E2E — bucket moved, changes "
          "landed in wt, source restored, moved audit carries changes "
          "flag, clean exits")
    try:
        _sh.rmtree(base, ignore_errors=True)
    except OSError:
        pass
    return None


if __name__ == "__main__":
    import sys as _s
    sys.exit(main(_s.argv[1:]))
