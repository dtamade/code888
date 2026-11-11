#!/usr/bin/env python3
# 长期机制第 3 轮 · 失败优先门：真 tmux TUI + 真 HTTPS 请求，
# 断言 core 的 INFO security log 不污染 composer/状态区。
# 观察证据：~/.cache/gotmp/opencode/realuse-r3-screen.txt AFTER_TASK_25s 段
#   「❯ 输入消息… [2026-11-11 …] [INFO] [OpenSSL] SSL Context created」顶掉用户提示。
import os, shlex, shutil, subprocess, sys, tempfile, time

BIN = "build/bin/code888"
U = os.path.expanduser("~/.code888")
CACHE = os.path.expanduser("~/.cache/gotmp/opencode")
SESS = "ru3_loggate"


def sh(a, **kw):
    return subprocess.run(a, capture_output=True, text=True, timeout=60, **kw)


def cap(out):
    return sh(["tmux", "capture-pane", "-p", "-t", SESS, "-S", "-80"]).stdout


def main():
    home = tempfile.mkdtemp(prefix="ru3g-home-")
    cfg = os.path.join(home, ".code888")
    os.makedirs(cfg); os.chmod(home, 0o700); os.chmod(cfg, 0o700)
    shutil.copy(os.path.join(U, "provider.key"), os.path.join(cfg, "provider.key"))
    os.chmod(os.path.join(cfg, "provider.key"), 0o600)
    with open(os.path.join(cfg, "config.toml"), "w") as f:
        f.write('provider.base_url = "https://api.888933.xyz/v1"\n')
        f.write('provider.key_file = "%s"\n' % os.path.join(cfg, "provider.key"))
        f.write('provider.model = "hy4free"\nprovider.stream = "1"\n')
        f.write('permission.profile = "full-access"\n')
    work = tempfile.mkdtemp(prefix="ru3g-work-")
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
    time.sleep(4)
    boot = cap(None)
    if "permission.profile" in boot or "信任档" in boot:
        sh(["tmux", "send-keys", "-l", "-t", SESS, "y"])
        time.sleep(0.2); sh(["tmux", "send-keys", "-t", SESS, "Enter"])
        time.sleep(3)
    # 触发一次真 HTTPS（模型回复即可，不必工具）
    sh(["tmux", "send-keys", "-l", "-t", SESS, "Say OK"])
    time.sleep(0.3); sh(["tmux", "send-keys", "-t", SESS, "Enter"])
    time.sleep(20)
    scr = cap(None)
    with open(os.path.join(CACHE, "realuse-r3-loggate-screen.txt"), "w") as f:
        f.write(scr)
    bad = ("[OpenSSL]" in scr) or ("SSL Context created" in scr) or ("[INFO]" in scr)
    print("SSL_LOG_ON_SCREEN", bad)
    if bad:
        for line in scr.splitlines():
            if "[INFO]" in line or "OpenSSL" in line:
                print("  LEAK:", line[:140])
    sh(["tmux", "send-keys", "-l", "-t", SESS, "/quit"])
    time.sleep(0.3); sh(["tmux", "send-keys", "-t", SESS, "Enter"])
    time.sleep(2)
    sh(["tmux", "kill-session", "-t", SESS])
    shutil.rmtree(home, ignore_errors=True); shutil.rmtree(work, ignore_errors=True)
    assert not bad, "FAIL: core INFO security log polluted TUI frame"
    print("PASS: TUI frame free of core INFO log after real HTTPS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
