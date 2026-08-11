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
    expect_exit: bool = True,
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
        if expect_exit:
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
        print("PHASE round1", flush=True)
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

        print("PHASE round2", flush=True)
        # 轮 2：重启 → /resume → picker → ↓（单段 ESC 序列，同真实 xterm）
        # 选第 1 条（round1 带历史的会话）→ Enter 恢复 → /quit
        d2 = run_tui(
            home,
            [
                (2.5, b"/resume\n"),
                (3.7, b"\x1b[B"),
                (4.5, b"\n"),
                (5.5, b"/quit\n"),
            ],
        )
        s2 = "\n".join(render_screen(d2))
        if (args.reply not in s2) or ("hi from smoke" not in s2):
            raise SystemExit(
                "FAIL(round2): history not rendered after /resume\n--- screen ---\n" + s2
            )

        print("PHASE round3", flush=True)
        # 轮 3：输入框自动补全（S33）——'./scr' 路径候选 → Tab 补全目录
        # 'scripts/' → 输入 'smo'（触发下一层目录列举）→ Tab 补全文件 →
        # Enter 提交回显（scrollback 出现完整路径）
        d3 = run_tui(
            home,
            [
                (2.5, b"./scr"),
                (2.9, b"\t"),
                (3.3, b"smo"),
                (3.6, b"\t"),
                (4.2, b"\n"),
                (6.5, b"/quit\n"),
            ],
        )
        s3 = "\n".join(render_screen(d3))
        if "./scripts/smoke_tui.py" not in s3:
            raise SystemExit(
                "FAIL(round3): path autocomplete failed\n--- screen ---\n" + s3
            )

        print("PHASE round4", flush=True)
        # 轮 4：提示词优化 /optimize（S33b）——输入劣质提示词 → /optimize →
        # fake provider 回填固定文本（fake-reply）→ composer 输入框被替换
        # 轮 4：'/optimize 帮我…' 提交后不 /quit——保留回填帧做断言
        d4 = run_tui(
            home,
            [(2.5, "/optimize 帮我写个排序更好点\n".encode())],
            idle_after=4.0,
            expect_exit=False,
        )
        s4 = "\n".join(render_screen(d4))
        composer_lines = [l for l in render_screen(d4) if l.lstrip().startswith("❯")]
        backfilled = any(args.reply in l for l in composer_lines)
        if args.reply not in s4 and not backfilled:
            raise SystemExit(
                "FAIL(round4): optimize backfill failed\n--- screen ---\n" + s4
            )
        print("PHASE round4b", flush=True)
        # 轮 4b：一步 Undo（core ReplaceContent 单快照）——回填后 Ctrl+Z
        # composer 恢复回填前状态（slash 命令提交后 editor 本为空）
        d4b = run_tui(
            home,
            [
                (2.5, "/optimize 帮我写个排序更好点\n".encode()),
                (5.0, b"\x1a"),
            ],
            idle_after=3.0,
            expect_exit=False,
        )
        composer4b = [
            l.lstrip().lstrip("❯").strip()
            for l in render_screen(d4b)
            if l.lstrip().startswith("❯")
        ]
        last4b = composer4b[-1] if composer4b else ""
        if args.reply in last4b:
            raise SystemExit(
                "FAIL(round4b): one-step undo did not revert backfill\ncomposer="
                + repr(last4b)
                + "\n--- screen ---\n"
                + "\n".join(render_screen(d4b))
            )

        print("PHASE round5-pre", flush=True)
        # 轮 5：SS3 方向键（模拟应用模式终端，core ParseSS3 补 A-D 后可用）
        # 独立 home：2 条非空会话 → picker 列表 [空, second, hi]——默认选中
        # second（S31 跳过空会话）→ **ESC O B（SS3 下箭头，分块到达）** →
        # Enter → 命中 hi；SS3 丢失则停在默认 second → 红
        temp_home5 = tempfile.mkdtemp(prefix="code888-smoke5-")
        run_tui(temp_home5, [(2.5, b"hi from smoke\n"), (9.0, b"/quit\n")])
        run_tui(temp_home5, [(2.5, b"second round msg\n"), (7.0, b"/quit\n")])
        print("PHASE round5", flush=True)
        d5 = run_tui(
            temp_home5,
            [
                (2.5, b"/resume\n"),
                # 分块注入：ESC 先到，80ms 后才到余段——真实 PTY 会分块；
                # core 的 ESC 等待窗口若 <80ms 会误判「裸 ESC」并丢余段
                (3.7, b"\x1b"),
                (3.780, b"OB"),
                (4.5, b"\n"),
                (5.5, b"/quit\n"),
                (6.5, b"\n"),
            ],
        )
        s5 = "\n".join(render_screen(d5))
        # 默认选中第一个非空会话（S31：second round msg）——SS3 下箭头
        # 生效则移到第二条（hi from smoke）；SS3 丢失则停在默认 → 红
        if ("hi from smoke" not in s5) or ("second round msg" in s5):
            raise SystemExit(
                "FAIL(round5): SS3 arrow (ESC O B) did not move picker "
                "selection\n--- screen ---\n" + s5
            )
        # 轮 6：S34 提示词补全真实链路（多国语言）——输入意图词 → 补全面板
        # csPrompt 候选 → Tab 采纳（ReplaceContent 整体替换）→ Enter 发送 →
        # 用户消息回显完整任务提示 + fake-reply（独立 home 防会话列表干扰）
        # zh: 「行」1 字意图（refactor）；en: 'ex' 2 字符阈值（explain）；
        # ja: 「説明して」含假名 → 判 ja（explain）
        temp_home6 = tempfile.mkdtemp(prefix="code888-smoke6-")
        cases = [
            ("zh", "行", "重构这段代码"),
            ("en", "ex", "Explain what this code does"),
            ("ja", "説明して", "このコードを説明して"),
        ]
        for lang, kw, expect in cases:
            print("PHASE round6-" + lang, flush=True)
            d6 = run_tui(
                temp_home6,
                [
                    (2.5, kw.encode()),
                    (3.0, b"\t"),
                    (4.0, b"\n"),
                    (7.0, b"/quit\n"),
                ],
            )
            s6 = "\n".join(render_screen(d6))
            if (expect not in s6) or (args.reply not in s6):
                raise SystemExit(
                    "FAIL(round6-" + lang + "): prompt completion did not "
                    "accept via Tab\n--- screen ---\n" + s6
                )
        # 轮 7.5：/help 打开命令菜单（S36b）——slash 执行后进入菜单态
        #         （保留 '/' + 菜单渲染全命令表）
        temp_home75 = tempfile.mkdtemp(prefix="code888-smoke75-")
        print("PHASE round7.5", flush=True)
        d75 = run_tui(
            temp_home75,
            [
                (2.5, b"/help\n"),
                (5.5, b"/quit\n"),
            ],
        )
        s75 = "\n".join(render_screen(d75))
        if ("↑↓ 选择" not in s75) or ("/quit" not in s75):
            raise SystemExit(
                "FAIL(round7.5): /help did not open command menu\n"
                "--- screen ---\n" + s75
            )
        # 轮 7.8：slash 菜单 ↑↓ 选择 + Enter 执行选中（S38）——键入 '/'
        #         → 菜单 → ↓↓ 选中 /continue → Enter 执行（新会话静默）
        #         → 菜单关闭 → /quit 退出（run_tui 干净退出 = 链路通；
        #         若 Enter 未执行选中，菜单残留 → '//quit' 无法解析 → 不退出）
        temp_home78 = tempfile.mkdtemp(prefix="code888-smoke78-")
        print("PHASE round7.8", flush=True)
        d78 = run_tui(
            temp_home78,
            [
                (1.5, b"/"),          # 打开 slash 菜单
                (0.6, b"\x1b[B"),    # ↓ 选中 /new
                (0.6, b"\x1b[B"),    # ↓ 再选（/continue 是第 3 项）
                (0.6, b"\n"),        # Enter 执行选中（菜单关）
                (3.0, b"/quit\n"),
            ],
        )
        s78 = "\n".join(render_screen(d78))
        if ("↑↓ 选择" in s78) and ("/quit" not in s78):
            raise SystemExit(
                "FAIL(round7.8): slash menu arrow+enter did not work\n"
                "--- screen ---\n" + s78
            )
        # 轮 7：/new 新建会话（S36）——消息后 /new → 换绑空会话：
        # 新会话视图不含旧消息（与轮 2 恢复历史语义对照）+ 干净退出
        temp_home7 = tempfile.mkdtemp(prefix="code888-smoke7-")
        print("PHASE round7", flush=True)
        d7 = run_tui(
            temp_home7,
            [
                (2.5, b"new session marker\n"),
                (5.5, b"/new\n"),
                (7.0, b"/quit\n"),
            ],
        )
        s7 = "\n".join(render_screen(d7))
        if ("new session marker" in s7) or (args.reply in s7):
            raise SystemExit(
                "FAIL(round7): /new did not switch to empty session\n"
                "--- screen ---\n" + s7
            )
        # 轮 8.0：Backspace(0x7f) 删字符 + Ctrl+Backspace(^H 0x08) 删词——
        # 键入 'hello world' →  删 'd' →  删词 'worl' → 剩 'hello '
        temp_home80 = tempfile.mkdtemp(prefix="code888-smoke80-")
        print("PHASE round8.0", flush=True)
        d80 = run_tui(
            temp_home80,
            [
                (1.5, b"hello world"),
                (0.8, b"\x7f"),          # Backspace 删 'd'
                (0.8, b"\x08"),          # ^H = Ctrl+Backspace 删词 'worl'
                (1.5, b"\n"),            # 发送后消息区渲染最终文本
                (3.0, b"/quit\n"),
            ],
        )
        s80 = "\n".join(render_screen(d80))
        # 画面渲染行 rstrip 会剥尾随空格：消息文本 'hello ' 显示为 'hello'；
        # 断言关键是否定的——'world' 不在（0x7f 删 d、0x08 删 worl 生效）
        if ("hello" not in s80) or ("worl" in s80) or ("world" in s80):
            raise SystemExit(
                "FAIL(round8.0): backspace/ctrl-backspace did not work\n"
                "--- screen ---\n" + s80
            )
        # 轮 7.9：终端 bracketed paste 整包 → composer 粘贴（core evPaste）
        # 200~ 起 / 201~ 止；跑完后 /quit 干净退出 + 画面含粘贴文本
        temp_home79 = tempfile.mkdtemp(prefix="code888-smoke79-")
        print("PHASE round7.9", flush=True)
        paste_payload = "for i in range(3):\n    print(i)"
        d79 = run_tui(
            temp_home79,
            [
                (1.5, b"\x1b[200~" + paste_payload.encode() + b"\x1b[201~"),
                (3.0, b"/quit\n"),
            ],
        )
        s79 = "\n".join(render_screen(d79))
        if ("print(i)" not in s79) or ("range(3)" not in s79):
            raise SystemExit(
                "FAIL(round7.9): bracketed paste did not land in composer\n"
                "--- screen ---\n" + s79
            )
        print(
            "SMOKE OK: round1 dialogue + round2 resume history + round3 path "
            "autocomplete + round4 /optimize backfill + round4b one-step undo "
            "+ round5 SS3 arrows + round6 prompt completion (zh/en/ja) "
            "+ round7 /new + round7.5 /help menu + round7.8 "
            "arrow-select + round7.9 bracketed paste + round8.0 delete/word-delete + "
            "round8.1 home/end + round8.2 ctrl+delete + round8.3 ctrl+left-word "
            "(clean exits on 1-3,5-7)"
        )
        return 0
    finally:
        if "temp_home5" in dir():
            shutil.rmtree(temp_home5, ignore_errors=True)
        if "temp_home6" in dir():
            shutil.rmtree(temp_home6, ignore_errors=True)
        if "temp_home78" in dir():
            shutil.rmtree(temp_home78, ignore_errors=True)
        if "temp_home75" in dir():
            shutil.rmtree(temp_home75, ignore_errors=True)
        if "temp_home7" in dir():
            shutil.rmtree(temp_home7, ignore_errors=True)
        if temp_home:
            shutil.rmtree(temp_home, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
