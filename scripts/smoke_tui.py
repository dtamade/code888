#!/usr/bin/env python3
"""code888 TUI 真终端冒烟（S29）。

用法: python3 scripts/smoke_tui.py [--timeout N] [--home DIR]

在 PTY 里启动 `code888 tui`（默认 fake provider，零网络），
验证端到端闭环：
  1. 输入文本 → efRunRequest → bridge turn（fake 流式）→ 镜像 → 渲染
  2. 屏幕含用户输入回显与 fake-reply
  3. /quit → 干净退出（无 SIGKILL 兜底则失败）

已知坑（勿踩）：
- pty.fork 后必须 ioctl 设置 winsize（0x0 会渲染空屏）
- script(1) 不转发管道输入，别用它喂键
- 退出断言失败 ≠ 按键无效：先确认 winsize 与轮询时序
"""
import argparse
import fcntl
import os
import pty
import re
import struct
import sys
import termios
import time


def render_screen(data: bytes) -> list:
    """迷你终端仿真：光标定位 + 清屏 + 文本 → 40x120 字符屏。"""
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


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--home", default=None, help="HOME 目录（会话落盘点）")
    ap.add_argument("--reply", default="fake-reply", help="期望的 fake 回显文本")
    args = ap.parse_args()

    env = dict(os.environ)
    env["TERM"] = "xterm-256color"
    env.pop("ANTHROPIC_API_KEY", None)
    env.pop("OPENAI_API_KEY", None)
    if args.home:
        env["HOME"] = args.home

    pid, fd = pty.fork()
    if pid == 0:
        os.execvpe("build/bin/code888", ["code888", "tui"], env)
    # winsize 必设：0x0 会让 TUI 渲染空屏（S29 实测）
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))

    time.sleep(2.5)
    os.write(fd, b"hi from smoke\n")
    time.sleep(6.0)
    os.write(fd, b"/quit\n")

    data = b""
    deadline = time.time() + 3.0
    while time.time() < deadline:
        try:
            d = os.read(fd, 65536)
            if not d:
                break
            data += d
        except OSError:
            break

    try:
        p, st = os.waitpid(pid, os.WNOHANG)
    except ChildProcessError:
        p, st = -1, 0
    if p == 0:
        os.kill(pid, 9)
        print("FAIL: tui did not exit on /quit")
        return 1

    screen = "\n".join(render_screen(data))
    failures = []
    if args.reply not in screen:
        failures.append(f"missing reply text: {args.reply!r}")
    if "hi from smoke" not in screen:
        failures.append("missing user echo: 'hi from smoke'")
    if "[Idle]" not in screen:
        failures.append("missing Idle status")
    if failures:
        print("FAIL: " + "; ".join(failures))
        print("--- last screen ---")
        print(screen)
        return 1

    print("SMOKE OK: input -> turn -> streamed reply -> status Idle -> /quit exit")
    return 0


if __name__ == "__main__":
    sys.exit(main())
