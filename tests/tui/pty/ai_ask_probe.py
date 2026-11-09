#!/usr/bin/env python3
"""T7.2 L1 真 PTY：命令面板里选区 ask-agent 动作可达、且空选区被明确拒绝。

不打开文件时按「解释选中代码」必须给出「请先打开一个文件 / 请选中」的
因果输出（loop 真正执行了 EditorAiAsk，而不是把命令当 slash 吞掉）。
这验证差异化入口真的接进了 TUI，而非只在纯函数里存在。
"""
from __future__ import annotations
import fcntl, os, pty, re, struct, sys, termios, time, select, signal

BIN = sys.argv[1] if len(sys.argv) > 1 else "build/bin/code888"
HOME = "/home/dtamade/.cache/gotmp/opencode/ai_ui_home"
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
            try: d = os.read(fd, 65536)
            except OSError: break
            if not d: break
            buf += d
    return clean(buf)

try:
    pump(2.0)
    for key in (b"\x1b[80;6u", b"\x10"):
        os.write(fd, key)
        s = pump(1.0)
        if "Enter=执行" in s or "↑↓ 选择" in s:
            break
    os.write(fd, "解释".encode("utf-8"))
    s = pump(1.0)
    listed = "aiExplain" in s or "解释选中代码" in s
    print("AI_ITEM_VISIBLE=", listed)
    before = clean(buf)
    os.write(fd, b"\r")
    after = pump(1.5)
    delta = after[len(before):] if len(after) > len(before) else after[-3000:]
    # 空选区/未开面时 loop 必须给明确 hint（说明 EditorAiAsk 真被执行）
    guarded = ("请先打开一个文件" in delta or "请先在编辑器里选中" in delta or
               "问 agent 不可用" in delta or "选区过大" in delta)
    print("AI_ASK_DISPATCHED=", guarded)
    if not guarded:
        print("  --- delta ---")
        print("  " + delta.replace("\n", "\n  ")[-600:])
    os.write(fd, b"/quit\n")
    end = time.time() + 8
    exited = False
    while time.time() < end:
        w, _ = os.waitpid(pid, os.WNOHANG)
        if w == pid: exited = True; break
        r, _, _ = select.select([fd], [], [], 0.2)
        if r:
            try: os.read(fd, 65536)
            except OSError: pass
    if not exited:
        os.kill(pid, signal.SIGTERM); time.sleep(0.2)
        os.waitpid(pid, os.WNOHANG)
    print("PTY_EXIT_CLEAN=", exited)
    ok = listed and guarded and exited
    print("AI_UI_REACHABLE=", ok)
    sys.exit(0 if ok else 1)
finally:
    try: os.close(fd)
    except OSError: pass
