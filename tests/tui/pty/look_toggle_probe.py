#!/usr/bin/env python3
"""R998 真 PTY：外观开关命令可达、Enter 真执行（状态提示是因果输出）。"""
from __future__ import annotations
import fcntl, os, pty, re, struct, sys, termios, time, select, signal

BIN = sys.argv[1] if len(sys.argv) > 1 else "build/bin/code888"
HOME = "/home/dtamade/.cache/gotmp/opencode/look_toggle_home"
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
    os.write(fd, "外观".encode("utf-8"))
    s = pump(1.0)
    listed = "行尾标记" in s and "当前行高亮" in s
    print("LOOK_ITEMS_VISIBLE=", listed)
    before = clean(buf)
    # 过滤「外观」命中 4 项，首项 = 行尾标记（目录序保证）
    os.write(fd, b"\r")
    after = pump(1.2)
    delta = after[len(before):] if len(after) > len(before) else after[-3000:]
    dispatched = "行尾标记 ↵：开" in delta or "行尾标记 ↵：关" in delta
    print("LOOK_TOGGLE_DISPATCHED=", dispatched)
    if not dispatched:
        print("  --- delta ---"); print("  " + delta.replace("\n", "\n  ")[-500:])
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
    ok = listed and dispatched and exited
    print("LOOK_UI_REACHABLE=", ok)
    sys.exit(0 if ok else 1)
finally:
    try: os.close(fd)
    except OSError: pass
