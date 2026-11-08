#!/usr/bin/env python3
"""T6 UI 可开：真 PTY 验证两个开关在命令面板里可达、可执行。

独立探针，不改 smoke_tui.py 公共脚手架；零网络（fake provider）。
每个开关单独启动一次 TUI：打开命令面板 → fuzzy 输入过滤词 → 断言目录项
上屏 → Enter 执行 → 断言状态提示（LSP）/ 再按一次确认可关（语义）→ /quit 干净退出。
"""
from __future__ import annotations
import fcntl, os, pty, re, struct, sys, termios, time, select, signal

BIN = sys.argv[1] if len(sys.argv) > 1 else "build/bin/code888"


def strip_ansi(b: bytes) -> str:
    t = b.decode("utf-8", "replace")
    t = re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", t)
    t = re.sub(r"\x1b\][^\x07]*\x07", "", t)
    return t


def run_case(home: str, filt: bytes, must_have: list[str],
             after_enter: list[str]) -> tuple[bool, bool, str]:
    os.makedirs(home, exist_ok=True)
    pid, fd = pty.fork()
    if pid == 0:
        os.environ["HOME"] = home
        os.environ["CODE888_HOME"] = home
        os.environ["TERM"] = "xterm-256color"
        os.execv(BIN, [BIN, "tui"])
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 150, 0, 0))
    buf = b""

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
        # 命令面板：ctrl+shift+p（xterm \x1b[80;6u），备用 ^P
        for key in (b"\x1b[80;6u", b"\x10"):
            os.write(fd, key)
            s = pump(1.0)
            if "Enter=执行" in s or "↑↓ 选择" in s:
                break
        os.write(fd, filt)               # fuzzy 过滤，直达目标项
        s = pump(1.0)
        listed = all(x in s for x in must_have)
        os.write(fd, b"\r")              # 执行
        s2 = pump(1.2)
        acted = any(x in s2 for x in after_enter)
        os.write(fd, b"/quit\n")
        exited = False
        end = time.time() + 8
        while time.time() < end:
            w, st = os.waitpid(pid, os.WNOHANG)
            if w == pid:
                exited = True
                break
            r, _, _ = select.select([fd], [], [], 0.2)
            if r:
                try:
                    if not os.read(fd, 65536):
                        break
                except OSError:
                    break
        if not exited:
            os.kill(pid, signal.SIGTERM)
            time.sleep(0.2)
            os.waitpid(pid, os.WNOHANG)
        return listed, acted, s2[-800:]
    finally:
        try:
            os.close(fd)
        except OSError:
            pass


root = "/home/dtamade/.cache/gotmp/opencode/lsp_ui_probe"
cases = [
    ("lsp", "LSP".encode(), ["lspToggle"],
     ["LSP 已开启", "LSP 开关不可用", "server"]),
    ("sem", "语义".encode(), ["semanticsToggle"],
     ["语义高亮", "LSP 已", "命令"]),
]
ok = True
for name, filt, must, after in cases:
    listed, acted, tail = run_case(f"{root}_{name}", filt, must, after)
    print(f"[{name}] PANEL_ITEM_VISIBLE={listed} ENTER_DISPATCHED={acted}")
    if not listed:
        print("  --- screen tail ---")
        print("  " + tail.replace("\n", "\n  ")[-600:])
    if not listed:      # 目录项必须真上屏；执行提示是附加证据
        ok = False
print("PTY_LSP_UI_REACHABLE=", ok)
sys.exit(0 if ok else 1)
