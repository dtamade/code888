#!/usr/bin/env python3
"""真终端（tmux）验证 round8.3 语义：Ctrl+← 词移动 + 行尾 + 发送后消息区文本。

为什么需要它：smoke_tui.py 的内容断言依赖自研迷你终端仿真器
（render_screen，只建模 H/J + 文本）；该仿真器是近似模型，高负载下可能
重建丢内容产生假红（2026-10-17 09:47 round8.3 假红即属此类：产品侧
session 事件已记录 text="Xabc !def?"，断言却报 did not work）。
本探针用 tmux 作为真实终端，独立于 harness 仿真器给出「真终端屏幕」
证据：既是产品渲染的权威判据，也是 harness 假红的独立甄别器。

用法: python3 probes/tui_realterm_word_move.py [--bin build/bin/code888]
退出码: 0 = 真终端屏幕含 'Xabc !def?' 与 fake 回显；2 = 不符（打印屏幕）。
"""
import argparse
import os
import shutil
import subprocess
import sys
import tempfile
import time

SESSION = "code888-realterm-probe"


def tm(*args, check=True):
    r = subprocess.run(["tmux", *args], capture_output=True, text=True)
    if check and r.returncode != 0:
        raise SystemExit("tmux %s failed: %s" % (" ".join(args), r.stderr.strip()))
    return r


def pane() -> str:
    return tm("capture-pane", "-p", "-t", SESSION).stdout


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default="build/bin/code888")
    args = ap.parse_args()
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    binary = os.path.join(root, args.bin) if not os.path.isabs(args.bin) else args.bin
    if not os.path.exists(binary):
        print("FAIL: %s missing (run make code888)" % binary)
        return 2
    home = tempfile.mkdtemp(prefix="code888-realterm-")
    tm("kill-session", "-t", SESSION, check=False)
    try:
        # 与 smoke round8.3 同口径：fake provider（清空 API key 环境变量）
        env = " ".join([
            "HOME=%s" % home,
            "TERM=xterm-256color",
            "unset ANTHROPIC_API_KEY OPENAI_API_KEY;",
            "cd %s &&" % root,
            "exec %s tui" % binary,
        ])
        tm("new-session", "-d", "-s", SESSION, "-x", "120", "-y", "40",
           "bash", "-lc", env)
        time.sleep(2.5)                     # 启动（与 smoke 相位同量级）
        tm("send-keys", "-t", SESSION, "-l", "abc def")
        time.sleep(0.8)
        tm("send-keys", "-t", SESSION, "C-Left")      # \x1b[1;5D
        time.sleep(0.8)
        tm("send-keys", "-t", SESSION, "-l", "!")
        time.sleep(0.8)
        tm("send-keys", "-t", SESSION, "C-Left")
        time.sleep(0.8)
        tm("send-keys", "-t", SESSION, "-l", "X")
        time.sleep(0.8)
        tm("send-keys", "-t", SESSION, "End")         # \x1b[F
        time.sleep(0.8)
        tm("send-keys", "-t", SESSION, "-l", "?")
        time.sleep(1.2)
        before = pane()                                # 发送前：composer 内容
        tm("send-keys", "-t", SESSION, "Enter")
        time.sleep(3.0)                                # 等 fake 回显（~1-2s）
        after = pane()                                 # 发送后：消息区文本
        send_ok = "Xabc !def?" in before
        area_ok = "Xabc !def?" in after
        reply_ok = "fake-reply" in after
    finally:
        tm("kill-session", "-t", SESSION, check=False)
        shutil.rmtree(home, ignore_errors=True)
    print("=== composer before Enter ===")
    print(before)
    print("=== screen after Enter ===")
    print(after)
    print("composer_has_text   : %s" % send_ok)
    print("message_area_has_text: %s" % area_ok)
    print("reply_present       : %s" % reply_ok)
    if send_ok and area_ok and reply_ok:
        print("REALTERM-PROBE: PASS")
        return 0
    print("REALTERM-PROBE: FAIL")
    return 2


if __name__ == "__main__":
    sys.exit(main())
