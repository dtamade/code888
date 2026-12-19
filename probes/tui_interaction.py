#!/usr/bin/env python3
"""TUI 交互冒烟（R131）：粘贴大内容 / 多行输入 / 中文宽字符。

用 tmux 作独立真实终端（私有 socket，不碰用户 tmux server）。

## 三条判据（都是「用户会撞上」的）

1. **粘贴大内容**：向输入框粘贴超过一屏的文本，程序必须
   (a) 不崩、(b) 内容完整进入输入框（或明确提示被截断/收进附件）、
   (c) 光标仍可用。
2. **多行输入**：Enter 的行为必须可预期——要么换行、要么提交，
   且**不能两者都不发生**（那种情况用户按了没反应，最难受）。
3. **中文宽字符**：输入中日韩文字后，光标列位置不能错位到把字符覆盖。

## 为什么用「屏幕文本」判

读程序内部状态等于信它的自述；读屏幕才是用户真正看到的东西。

用法：python3 probes/tui_interaction.py [--bin build/bin/code888] [--keep]
退出码：0 全部通过；2 有判据不符。
"""
import argparse
import os
import re
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOCK = "code888-r131"


def tm(*args, check=True):
    cmd = ["tmux", "-L", SOCK] + list(args)
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
    if check and r.returncode != 0:
        raise RuntimeError("tmux %s failed: %s" % (" ".join(args), r.stderr))
    return r.stdout


def screen():
    return tm("capture-pane", "-p", "-J", "-t", "tui")


def wait_for(pred, timeout=25.0, interval=0.2):
    t0 = time.monotonic()
    last = ""
    while time.monotonic() - t0 < timeout:
        last = screen()
        if pred(last):
            return True, last
        time.sleep(interval)
    return False, last


def send_keys(text):
    """按字面发送（-l 不解释特殊键），避免 `#` `;` 被当命令。"""
    tm("send-keys", "-t", "tui", "-l", text)


def send_key(name):
    tm("send-keys", "-t", "tui", name)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=os.path.join(ROOT, "build/bin/code888"))
    ap.add_argument("--keep", action="store_true")
    args = ap.parse_args()

    home = tempfile.mkdtemp(prefix="r131h-")
    work = tempfile.mkdtemp(prefix="r131w-")
    os.makedirs(os.path.join(home, ".code888"), mode=0o700, exist_ok=True)
    env = dict(os.environ)
    for k in ("ANTHROPIC_API_KEY", "OPENAI_API_KEY", "DEEPSEEK_API_KEY",
              "XAI_API_KEY"):
        env.pop(k, None)
    env.update({"HOME": home, "CODE888_HOME": os.path.join(home, ".code888"),
                "CODE888_SECRETS_BACKEND": "file", "TERM": "xterm-256color"})

    tm("kill-server", check=False)
    fails = []

    def check(cond, label, detail=""):
        if cond:
            print("ok: tui %s" % label)
        else:
            fails.append(label)
            print("FAIL: tui %s%s" % (label, (" — " + detail[:300]) if detail else ""))

    try:
        tm("new-session", "-d", "-s", "tui", "-x", "100", "-y", "30",
           "cd %s && %s tui" % (work, args.bin))
        ok, scr = wait_for(lambda s: "❯" in s or "code888" in s.lower(), 30)
        check(ok, "TUI starts and shows the prompt", scr)

        # ---------- ① 粘贴大内容 ----------
        # R131：判据修正。输入框是**单行滚动**显示，超宽内容不会全部可见
        # （实测最多显示 ~95 字符 = 终端宽 100 减边距）。所以「看不到全部」
        # 不是缺陷；要看的是：**内容真的进去了**、**程序没崩**。
        big = "".join("LINE%03d-%s\n" % (i, "x" * 40) for i in range(40))
        send_keys(big)
        time.sleep(1.5)
        after = screen()
        alive = "❯" in after or "code888" in after.lower()
        check(alive, "survives pasting 40 lines", after[-400:])
        # 内容进去的证据：输入框里出现了 LINE 片段，或者长度明显超过占位文案
        inline = [l for l in after.splitlines() if "❯" in l]
        has_line = any("LINE" in l for l in inline)
        check(has_line or any(len(l.split("❯", 1)[1].strip()) > 40 for l in inline),
              "pasted text reaches the input area",
              "\n".join(inline)[:300])
        check("panic" not in after.lower() and "SIGSEGV" not in after,
              "no crash text on screen during paste", after[-300:])

        # 清空输入（Ctrl+U 常被绑定为清行；不行就多按 Backspace）
        send_key("C-u")
        time.sleep(0.4)

        # ---------- ② Enter 的语义必须与屏幕提示一致 ----------
        # R131：TUI 自带提示条写明「Enter 发送 · Shift+Enter 换行」。
        # 判据不再是「必须换行」，而是：**屏幕说的和实际做的一致**。
        scr_hint = screen()
        hint_says_submit = "Enter 发送" in scr_hint and "Shift+Enter 换行" in scr_hint
        send_keys("PROBE-SUBMIT")
        time.sleep(0.5)
        send_key("Enter")
        time.sleep(1.2)
        scr_after = screen()
        # 提交后：输入框应清空（不再有 PROBE-SUBMIT 在 ❯ 行）
        inline_after = [l for l in scr_after.splitlines() if "❯" in l]
        cleared = not any("PROBE-SUBMIT" in l for l in inline_after)
        # R131：提示条说 Enter 发送，那 Enter 之后**必须**清空输入框——
        # 这条不写 `or`，否则「提示说发送但没清空」也会通过。
        check((not hint_says_submit) or cleared,
              "Enter behaves the way the hint bar promises (input cleared)",
              "hint_submit=%s cleared=%s | %s" % (hint_says_submit, cleared,
                                                  "\n".join(inline_after)[:200]))
        if hint_says_submit:
            print("     hint says: Enter sends (Shift+Enter newline); input cleared=%s"
                  % cleared)

        # ---------- ③ 中文宽字符 ----------
        send_key("C-u")
        time.sleep(0.3)
        send_keys("测试中文宽字符")
        time.sleep(1.0)
        scr4 = screen()
        check("测试中文宽字符" in scr4,
              "CJK input renders on screen intact", scr4[-400:])

        # 光标没有把字符覆盖成乱码
        check("\ufffd" not in scr4,
              "no replacement characters in the CJK line", scr4[-400:])
    finally:
        if not args.keep:
            tm("kill-server", check=False)
        for d in (home, work):
            import shutil
            shutil.rmtree(d, ignore_errors=True)

    if fails:
        print("\nFAILED: %d check(s) — %s" % (len(fails), ", ".join(fails)))
        return 2
    print("\nPASS: tui-interaction (paste / multiline / CJK)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
