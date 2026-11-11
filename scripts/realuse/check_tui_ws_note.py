#!/usr/bin/env python3
# 长期机制第 4 轮 · 失败优先门：空目录（无 git）TUI 第一屏状态栏
# 不得出现被截断的 WorkspaceNote 残片（如 "ws=unavailable | not ▍"）。
# 本地 fake、零真端点、零仓库写入；证据 realuse-r4-screen.txt。
import os, shlex, shutil, subprocess, sys, tempfile, time

BIN = "build/bin/code888"
SESS = "ru4_gate"


def sh(a, **kw):
    return subprocess.run(a, capture_output=True, text=True, timeout=60, **kw)


def main():
    home = tempfile.mkdtemp(prefix="ru4g-home-")
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg); os.chmod(home, 0o700); os.chmod(cfg, 0o700)
    work = tempfile.mkdtemp(prefix="ru4g-work-")  # 空目录、无 git
    wrapper = os.path.join(home, "run.sh")
    with open(wrapper, "w") as f:
        f.write("#!/bin/sh\n")
        for k in ("HOME", "CODE888_HOME", "CODE888_PROVIDER",
                  "CODE888_OPENAI_API_KEY", "CODE888_OPENAI_BASE_URL",
                  "CODE888_OPENAI_MODEL", "CODE888_OPENAI_STREAM"):
            f.write(f"unset {k}\n")
        f.write(f"export HOME={shlex.quote(home)}\n")
        f.write(f"export CODE888_HOME={shlex.quote(cfg)}\n")
        f.write("export TERM=xterm-256color\n")
        f.write(f"exec {shlex.quote(os.path.abspath(BIN))} tui\n")
    os.chmod(wrapper, 0o700)
    sh(["tmux", "kill-session", "-t", SESS])
    sh(["tmux", "new-session", "-d", "-c", work, "-x", "120", "-y", "40",
        "-s", SESS, wrapper])
    time.sleep(5)
    scr = sh(["tmux", "capture-pane", "-p", "-t", SESS, "-S", "-40"]).stdout
    out = os.path.expanduser("~/.cache/gotmp/opencode/realuse-r4-gate-screen.txt")
    with open(out, "w", encoding="utf-8") as f:
        f.write(scr)
    status_lines = [ln for ln in scr.splitlines() if "ws=" in ln or "[Idle]" in ln]
    for ln in status_lines:
        print("STATUS:", repr(ln))
    # 判据：`ws=unavailable` 是短标签，其后不应再跟「 | 」note——
    # 120 列状态栏里 'not a git repository: <path>' 必然被截成
    # 「| n」「| not」「| no 」等任意长度残片，逐字枚举会漏（首版误绿）。
    # 直接钉「短标签不带 note 残片」：含 'ws=unavailable' 的行不得含 ' | '。
    has_ws = any("ws=unavailable" in ln for ln in status_lines)
    truncated = any(("ws=unavailable" in ln) and (" | " in ln)
                    for ln in status_lines)
    print("WS_UNAVAILABLE_VISIBLE", has_ws)
    print("TRUNCATED_NOTE", truncated)
    sh(["tmux", "send-keys", "-l", "-t", SESS, "/quit"])
    time.sleep(0.3); sh(["tmux", "send-keys", "-t", SESS, "Enter"])
    time.sleep(2)
    sh(["tmux", "kill-session", "-t", SESS])
    shutil.rmtree(home, ignore_errors=True); shutil.rmtree(work, ignore_errors=True)
    assert has_ws, "FAIL: ws=unavailable label lost"
    assert not truncated, "FAIL: truncated WorkspaceNote residue on status bar"
    print("PASS: status bar shows short ws label, no half-sentence note")
    return 0


if __name__ == "__main__":
    sys.exit(main())
