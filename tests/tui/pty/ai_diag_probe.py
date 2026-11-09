#!/usr/bin/env python3
"""T7.3 真 PTY：问题面板诊断的「解释 / 修复」命令可达、loop 真派发。

未开问题面板/无诊断时执行「修复诊断」必须给出「请先在问题面板选中一条
诊断」的因果输出（loop 真正执行了 EditorAiDiag，而不是把命令当 slash 吞掉）。
"""
from __future__ import annotations
import fcntl, os, pty, re, struct, sys, termios, time, select, signal

BIN = sys.argv[1] if len(sys.argv) > 1 else "build/bin/code888"
HOME = "/home/dtamade/.cache/gotmp/opencode/ai_diag_ui_home"
os.makedirs(HOME, exist_ok=True)

pid, fd = pty.fork()
if pid == 0:
    os.environ.update(HOME=HOME, CODE888_HOME=HOME, TERM="xterm-256color")
    os.execv(BIN, [BIN, "tui"])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 150, 0, 0))
buf = b""


def clean(b):
    return re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", b.decode("utf-8", "replace"))


def pump(w):
    global buf
    end = time.time() + w
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.05)
        if r:
            try:
                d = os.read(fd, 65536)
            except OSError:
                break
            if not d:
                break
            buf += d
    return clean(buf)


try:
    pump(2.0)
    for key in (b"\x1b[80;6u", b"\x10"):
        os.write(fd, key)
        s = pump(1.0)
        if "Enter=执行" in s or "↑↓ 选择" in s:
            break
    os.write(fd, "修复诊断".encode("utf-8"))
    s = pump(1.0)
    listed = "修复诊断" in s or "aiDiagFix" in s or "诊断" in s
    print("AI_DIAG_ITEM_VISIBLE=", listed)
    before = clean(buf)
    os.write(fd, b"\r")
    after = pump(1.5)
    delta = after[len(before):] if len(after) > len(before) else after[-3000:]
    guarded = ("请先在问题面板选中一条诊断" in delta or
               "诊断提问不可用" in delta or
               "诊断上下文无效" in delta)
    print("AI_DIAG_DISPATCHED=", guarded)
    if not guarded:
        print("  --- delta ---")
        print("  " + delta.replace("\n", "\n  ")[-800:])
    os.write(fd, b"/quit\n")
    end = time.time() + 8
    exited = False
    while time.time() < end:
        w, _ = os.waitpid(pid, os.WNOHANG)
        if w == pid:
            exited = True
            break
        r, _, _ = select.select([fd], [], [], 0.2)
        if r:
            try:
                os.read(fd, 65536)
            except OSError:
                pass
    if not exited:
        os.kill(pid, signal.SIGTERM)
        time.sleep(0.2)
        os.waitpid(pid, os.WNOHANG)
    print("PTY_EXIT_CLEAN=", exited)
    ok = listed and guarded and exited
    print("AI_DIAG_UI_REACHABLE=", ok)
    sys.exit(0 if ok else 1)
finally:
    try:
        os.close(fd)
    except OSError:
        pass
