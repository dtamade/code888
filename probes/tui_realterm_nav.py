#!/usr/bin/env python3
"""tmux 真终端复刻 round8.4b：6 条消息 + Alt+↑×5 + Alt+↓ 根导航。

为什么：8.4b 的屏幕证据此前依赖自研迷你仿真器（render_screen）。本探针用
tmux 作为独立真实终端（私有 socket，不碰用户 tmux server），给出权威屏幕：
  1. 导航前 settled 屏（核对「二/四/五/六 可见、三被顶出」是否真终端同形）；
  2. ↑ 链之后顶框是否 one-marker、↓ 之后是否回到 two-marker；
  3. 每次按键的落地时刻（0.2s 采样）。

用法: python3 probes/tui_realterm_nav.py [--bin build/bin/code888] [--keep]
退出码: 0 = 真终端判据成立；2 = 不符（打印 PRE/POST 屏）。
"""
import argparse
import os
import re
import subprocess
import sys
import tempfile
import time

SOCK = "code888-probe"
SESS = "nav"
MARKS = ["one-marker", "two-marker", "three-marker",
         "four-marker", "five-marker", "six-marker"]
HDR_RE = re.compile(r"[╭]─\s*❯\s*([A-Za-z0-9-]+)")
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
START = time.time()


def tm(*args, check=True):
    r = subprocess.run(["tmux", "-L", SOCK, *args],
                       capture_output=True, text=True)
    if check and r.returncode != 0:
        raise SystemExit("tmux %s failed: %s" % (" ".join(args), r.stderr.strip()))
    return r


def hexkey(data: bytes) -> str:
    return " ".join("%02x" % b for b in data)


def send(data: bytes):
    tm("send-keys", "-t", SESS, "-H", *hexkey(data).split())


def paste(text: str):
    send(b"\x1b[200~" + text.encode() + b"\x1b[201~")


def pane() -> str:
    out = tm("capture-pane", "-p", "-t", SESS).stdout
    return "\n".join(line.rstrip() for line in out.splitlines())


def ts() -> float:
    return time.time() - START


def top_marker(text: str):
    for row in text.splitlines():
        m = HDR_RE.search(row)
        if m:
            return m.group(1)
    return None


def tracked_sleep(sec: float, samples: list, interval: float = 0.2):
    end = time.time() + sec
    while time.time() < end:
        samples.append((ts(), top_marker(pane())))
        time.sleep(interval)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=os.path.join(ROOT, "build/bin/code888"))
    ap.add_argument("--keep", action="store_true")
    args = ap.parse_args()
    os.chdir(ROOT)
    if not os.path.exists(args.bin):
        print("FAIL: %s missing" % args.bin)
        return 2
    home = tempfile.mkdtemp(prefix="code888-realnav-")
    print("loadavg start: %s home=%s" % (os.getloadavg(), home))
    tm("kill-session", "-t", SESS, check=False)
    tm("new-session", "-d", "-s", SESS, "-x", "120", "-y", "40",
       "env HOME=%s TERM=xterm-256color %s tui" % (home, args.bin))
    # 首帧：等 composer 出现
    deadline = time.time() + 20
    while time.time() < deadline and "composer" not in pane():
        time.sleep(0.2)
    if "composer" not in pane():
        print("FAIL: first frame not rendered")
        tm("kill-server", check=False)
        return 2
    samples = []
    # 6 条消息：paste → 1.2s → Enter → 1.5s（与 smoke build_long_convo 同刻）
    for i, mk in enumerate(MARKS):
        paste(mk + "\n" + "\n".join("l%d" % k for k in range(2, 7)))
        tracked_sleep(1.2, samples)
        send(b"\n")
        if i < 5:
            tracked_sleep(1.5, samples)
    tracked_sleep(2.6, samples)
    pre = pane()
    print("== PRE-NAV t=%.1f top=%s" % (ts(), top_marker(pre)))
    for row in pre.splitlines():
        if row.strip():
            print("   |%s" % row[:100])
    # ↑×5（0.8s 间隔，同 8.4b）
    for _ in range(5):
        send(b"\x1b[1;3A")
        tracked_sleep(0.8, samples)
    after_up = pane()
    print("== AFTER-UP t=%.1f top=%s one=%d six=%d" % (
        ts(), top_marker(after_up), "one-marker" in after_up,
        "six-marker" in after_up))
    # ↓ 一次 + 排空 3.2s（覆盖一个空闲 tick 窗）
    send(b"\x1b[1;3B")
    tracked_sleep(3.2, samples)
    post = pane()
    print("== POST-DOWN t=%.1f top=%s one=%d two=%d" % (
        ts(), top_marker(post), "one-marker" in post, "two-marker" in post))
    for row in post.splitlines():
        if row.strip():
            print("   |%s" % row[:100])
    print("== 顶框采样（top_marker 跳变）")
    prev = None
    for t, tm_val in samples:
        if tm_val != prev:
            print("   t=%6.2f top=%s" % (t, tm_val))
            prev = tm_val
    # 退出
    send(b"/quit\n")
    deadline = time.time() + 10
    exited = False
    while time.time() < deadline:
        r = tm("list-sessions", check=False)
        if SESS not in r.stdout:
            exited = True
            break
        time.sleep(0.3)
    print("== quit: exited=%s" % exited)
    tm("kill-server", check=False)
    ok = ("one-marker" not in post) and ("two-marker" in post)
    print("loadavg end: %s" % (os.getloadavg(),))
    if not ok:
        print("PROBE: realterm-nav RED (post-down 未回根 2)")
        return 2
    if not exited:
        print("PROBE: realterm-nav RED (/quit 未退出)")
        return 2
    if not args.keep:
        import shutil
        shutil.rmtree(home, ignore_errors=True)
    print("PROBE: realterm-nav green")
    return 0


if __name__ == "__main__":
    sys.exit(main())
