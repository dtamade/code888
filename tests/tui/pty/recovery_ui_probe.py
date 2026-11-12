#!/usr/bin/env python3
"""T8.2 L2 真 PTY：启动恢复提示 → 命令面板恢复 → .recovered 副本生成。

流程（零 mock，真 TUI + 真 swap）：
  ① 用 editor_probe --swap 在 <HOME>/swap 写一份「未保存编辑」快照；
  ② 启动 code888 tui（新 HOME 无 daemon、fake provider）；
  ③ 断言启动提示「检测到上次未保存的编辑」上屏；
  ④ Ctrl+Shift+P → 输「恢复」→ 断言目录项上屏 → Enter；
  ⑤ 断言副本 <src>.recovered 存在且内容含未保存的 'Z'，原件未变；
  ⑥ /quit 干净退出。
"""
from __future__ import annotations
import fcntl, os, pty, re, struct, sys, termios, time, select, signal, shutil

BIN = sys.argv[1] if len(sys.argv) > 1 else "build/bin/code888"
PROBE = sys.argv[2] if len(sys.argv) > 2 else "build/bin/editor_probe"
HOME = "/home/dtamade/.cache/gotmp/opencode/recovery_ui_home"
SRC = "/home/dtamade/.cache/gotmp/opencode/recovery_ui_src.pas"
shutil.rmtree(HOME, ignore_errors=True)
os.makedirs(f"{HOME}/swap", exist_ok=True)
# T8.2 形状保真：原件用 CRLF（模拟 Windows 风格），恢复副本必须仍是 CRLF。
open(SRC, "wb").write(b"program p;\r\nbegin\r\nend.\r\n")
ORIGINAL = open(SRC, "rb").read()
COPY = SRC + ".recovered"
# 关键：删掉上一轮可能残留的副本，否则「副本存在」是假阳性。
if os.path.exists(COPY):
    os.remove(COPY)
assert not os.path.exists(COPY), "setup must start with NO .recovered copy"

# ① 真编辑器写 swap（未保存 'Z'）
r = os.system(f'"{PROBE}" "{SRC}" --swap "{HOME}/swap" > /dev/null 2>&1')
if r != 0:
    print("SETUP_FAIL: editor_probe --swap failed"); sys.exit(2)

pid, fd = pty.fork()
if pid == 0:
    os.environ.update(HOME=HOME, CODE888_HOME=HOME, TERM="xterm-256color")
    os.execv(BIN, [BIN, "tui"])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 150, 0, 0))

buf = b""
def clean(b):
    t = b.decode("utf-8", "replace")
    return re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", t)
def pump(w):
    global buf
    end = time.time() + w
    while time.time() < end:
        rr, _, _ = select.select([fd], [], [], 0.05)
        if rr:
            try: d = os.read(fd, 65536)
            except OSError: break
            if not d: break
            buf += d
    return clean(buf)

try:
    s = pump(2.5)
    hint = "检测到上次未保存的编辑" in s or "恢复" in s
    print("STARTUP_HINT_VISIBLE=", hint)

    for key in (b"\x1b[80;6u", b"\x10"):
        os.write(fd, key)
        s = pump(1.0)
        if "Enter=执行" in s or "↑↓ 选择" in s:
            break
    os.write(fd, "恢复".encode("utf-8"))
    s = pump(1.0)
    listed = "recoverApply" in s or "恢复上次未保存" in s
    print("RECOVER_ITEM_VISIBLE=", listed)
    os.write(fd, b"\r")
    after = pump(1.5)

    copy_path = SRC + ".recovered"
    exists = os.path.exists(copy_path)
    copy_bytes = open(copy_path, "rb").read() if exists else b""
    content_ok = exists and (b"Z" in copy_bytes)
    shape_ok = exists and (b"\r\n" in copy_bytes) and (b"\n" not in copy_bytes.replace(b"\r\n", b""))
    orig_ok = open(SRC, "rb").read() == ORIGINAL
    print("RECOVERED_COPY_EXISTS=", exists)
    print("RECOVERED_COPY_HAS_UNSAVED_EDIT=", content_ok)
    print("RECOVERED_COPY_KEEPS_CRLF=", shape_ok)
    print("ORIGINAL_UNCHANGED=", orig_ok)
    print("STATUS_HINT=", "已恢复到副本" in after or "已恢复" in after)

    os.write(fd, b"/quit\n")
    end = time.time() + 8
    exited = False
    while time.time() < end:
        w, _ = os.waitpid(pid, os.WNOHANG)
        if w == pid:
            exited = True
            break
        rr, _, _ = select.select([fd], [], [], 0.2)
        if rr:
            try:
                os.read(fd, 65536)   # PTY 关闭/EOF 不跳出，继续等 waitpid
            except OSError:
                pass
    if not exited:
        os.kill(pid, signal.SIGTERM); time.sleep(0.2)
        os.waitpid(pid, os.WNOHANG)
    print("PTY_EXIT_CLEAN=", exited)
    ok = hint and listed and exists and content_ok and shape_ok and orig_ok and exited
    print("RECOVERY_UI_E2E=", ok)
    sys.exit(0 if ok else 1)
finally:
    try: os.close(fd)
    except OSError: pass
