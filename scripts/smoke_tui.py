#!/usr/bin/env python3
"""code888 TUI 真终端冒烟（S29/S30）。

用法: python3 scripts/smoke_tui.py [--timeout N] [--home DIR]

在 PTY 里启动 `code888 tui`（默认 fake provider，零网络），
验证端到端闭环：
  轮 1（对话）:
    1. 输入文本 → efRunRequest → bridge turn（fake 流式）→ 镜像 → 渲染
    2. 屏幕含用户输入回显与 fake-reply
    3. /quit → 干净退出（无 SIGKILL 兜底则失败）
  轮 2（会话恢复 /resume）:
    4. 同 HOME 重启 TUI → /resume → picker → Enter → 屏幕恢复历史 fake-reply
    5. /quit → 干净退出

已知坑（勿踩）：
- pty.fork 后必须 ioctl 设置 winsize（0x0 会渲染空屏）
- script(1) 不转发管道输入，别用它喂键
- 退出断言失败 ≠ 按键无效：先确认 winsize 与轮询时序
"""
from __future__ import annotations

import argparse
import fcntl
import os
import pty
import re
import shutil
import struct
import sys
import tempfile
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


def run_tui(
    home: str,
    phases: list[tuple[float, bytes]],
    idle_after: float = 3.0,
) -> bytes:
    """启动 TUI，按时间表注入按键（秒 → 字节流），等退出；返回全部 PTY 输出。

    phases: 每项 (自启动起秒数, 写入字节)；最后一项写完后最多等 idle_after。
    """
    env = dict(os.environ)
    env["TERM"] = "xterm-256color"
    env.pop("ANTHROPIC_API_KEY", None)
    env.pop("OPENAI_API_KEY", None)
    env["HOME"] = home

    pid, fd = pty.fork()
    if pid == 0:
        os.execvpe("build/bin/code888", ["code888", "tui"], env)
    # winsize 必设：0x0 会让 TUI 渲染空屏（S29 实测）
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))

    data = b""
    start = time.time()
    written = 0
    while written < len(phases) or time.time() - start < phases[-1][0] + idle_after:
        now = time.time() - start
        while written < len(phases) and now >= phases[written][0]:
            os.write(fd, phases[written][1])
            written += 1
        try:
            import select

            r, _, _ = select.select([fd], [], [], 0.1)
            if r:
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
        raise SystemExit("FAIL: tui did not exit on /quit")
    return data


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--home", default=None, help="HOME 目录（会话落盘点）")
    ap.add_argument("--reply", default="fake-reply", help="期望的 fake 回显文本")
    args = ap.parse_args()

    temp_home = None
    home = args.home
    if not home:
        temp_home = tempfile.mkdtemp(prefix="code888-smoke-")
        home = temp_home
    try:
        # 轮 1：对话闭环（2.5s 启动 → 输入 → 等 turn → /quit）
        d1 = run_tui(home, [(2.5, b"hi from smoke\n"), (9.0, b"/quit\n")])
        s1 = "\n".join(render_screen(d1))
        f1 = []
        if args.reply not in s1:
            f1.append(f"missing reply text: {args.reply!r}")
        if "hi from smoke" not in s1:
            f1.append("missing user echo: 'hi from smoke'")
        if "[Idle]" not in s1:
            f1.append("missing Idle status")
        if f1:
            raise SystemExit("FAIL(round1): " + "; ".join(f1) + "\n--- screen ---\n" + s1)

        # 轮 2：重启 → /resume → picker → ↓（ESC 序列拆段，core 单段写入
        # 会解析失败）选第 1 条（round1 带历史的会话）→ Enter 恢复 → /quit
        d2 = run_tui(
            home,
            [
                (2.5, b"/resume\n"),
                (3.7, b"\x1b"),
                (4.0, b"[B"),
                (4.5, b"\n"),
                (5.5, b"/quit\n"),
            ],
        )
        s2 = "\n".join(render_screen(d2))
        if "sessions" not in s2:
            raise SystemExit("FAIL(round2): picker did not open\n--- screen ---\n" + s2)
        if args.reply not in s2:
            raise SystemExit(
                "FAIL(round2): history not rendered after /resume\n--- screen ---\n" + s2
            )
        print("SMOKE OK: round1 dialogue + round2 resume history render, clean exits")
        return 0
    finally:
        if temp_home:
            shutil.rmtree(temp_home, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
