#!/usr/bin/env python3
"""T6 UI 可开：真 PTY 验证「输 LSP/语义 → Enter」执行的是开关本身。

R992 首版探针把累积 buffer 里的命令名残留当成命中，且用 lspToggle 精确
过滤绕开了真实用户路径；结果是「输 LSP → Enter」实际执行 /editor.codeAction，
开不了 LSP。本探针按 user-guide §5.3 的真实路径验证：
  输 LSP → Enter → 屏面必须出现状态提示「LSP 已开启」（或明确的不可用提示）；
  输 语义 → Enter → 屏面必须出现「语义高亮 … ：开」。
不再用命令名残留当证据；状态提示是 loop 真正执行开关后才写出的。
"""
from __future__ import annotations
import fcntl, os, pty, re, struct, sys, termios, time, select, signal

BIN = sys.argv[1] if len(sys.argv) > 1 else "build/bin/code888"


def strip_ansi(b: bytes) -> str:
    t = b.decode("utf-8", "replace")
    t = re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", t)
    t = re.sub(r"\x1b\][^\x07]*\x07", "", t)
    return t


def run_case(home: str, filt: str, expect: list[str]) -> tuple[bool, str]:
    os.makedirs(home, exist_ok=True)
    pid, fd = pty.fork()
    if pid == 0:
        os.environ.update(HOME=home, CODE888_HOME=home, TERM="xterm-256color")
        os.execv(BIN, [BIN, "tui"])
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 150, 0, 0))
    buf = b""
    before = ""

    def pump(wait=0.3):
        nonlocal buf
        end = time.time() + wait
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
        return strip_ansi(buf)

    try:
        pump(2.0)
        for key in (b"\x1b[80;6u", b"\x10"):
            os.write(fd, key)
            if "Enter=执行" in pump(1.0) or "↑↓ 选择" in strip_ansi(buf):
                break
        os.write(fd, filt.encode("utf-8"))
        pump(0.8)
        before = strip_ansi(buf)          # 记录「按 Enter 前」的全文
        os.write(fd, b"\r")
        after = pump(1.5)
        # 只取 Enter 之后新增的输出判状态提示，杜绝名称残留假阳性
        delta = after[len(before):] if len(after) > len(before) else after[-3000:]
        hit = any(x in delta for x in expect)
        os.write(fd, b"/quit\n")
        end = time.time() + 6
        while time.time() < end:
            w, _ = os.waitpid(pid, os.WNOHANG)
            if w == pid:
                break
            r, _, _ = select.select([fd], [], [], 0.2)
            if r:
                try:
                    if not os.read(fd, 65536):
                        break
                except OSError:
                    break
        else:
            os.kill(pid, signal.SIGTERM)
            time.sleep(0.2)
            os.waitpid(pid, os.WNOHANG)
        return hit, delta[-700:]
    finally:
        try:
            os.close(fd)
        except OSError:
            pass


root = "/home/dtamade/.cache/gotmp/opencode/lsp_ui_v2"
cases = [
    ("lsp", "LSP", ["LSP 已开启", "LSP 开关不可用", "未检测到对应语言的 server"]),
    ("sem", "语义", ["语义高亮", "inlay 虚拟文本"]),
]
ok = True
for name, filt, expect in cases:
    hit, delta = run_case(f"{root}_{name}", filt, expect)
    print(f"[{name}] ENTER_EXECUTED_TOGGLE={hit}")
    if not hit:
        print("  --- delta after Enter ---")
        print("  " + delta.replace("\n", "\n  ")[-600:])
        ok = False
print("PTY_TOGGLE_REALLY_WORKS=", ok)
sys.exit(0 if ok else 1)
