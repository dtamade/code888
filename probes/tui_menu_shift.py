#!/usr/bin/env python3
"""判定：斜杠菜单展开（布局高度收缩）是否把固定态视口顶行上移一行。

背景：8.4b 历史红屏 = 「裸粘性头 one-marker + fake-reply + ╰─╯ + head2 …」
（内容顶 = 逻辑行 6 = root2 起点上一行）+ composer 里 /quit 与菜单同屏。
静态推演：LMax = TotalRows + ChromeRows - Slack - Height，min(Offset,LMax)
钳制只在 H 变大/ChromeRows 变小时咬合；菜单展开会缩小 Scrollback.Height。
本探针用同一份 8.4b 相位表跑到 ↓ 落点（绿），随后只输入 "/q"（不回车）：
  t=24.4 菜单前屏（期望 head2 在 row0）
  t=25.6 菜单后屏（若顶行跳到 m6 → 钳制/布局相关，产品缺陷坐实）
用法: python3 probes/tui_menu_shift.py [--at 24.4,25.6]
"""
import argparse
import os
import re
import sys
import tempfile
import time
import traceback

_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(_ROOT, "scripts"))

import smoke_tui as st  # noqa: E402

HDR_RE = re.compile(r"❯\s*([A-Za-z0-9-]+)")
_READS = []
_REAL = {}


def install_hooks(t0):
    real_read, real_write = os.read, os.write
    _REAL["read"], _REAL["write"] = real_read, real_write

    def read_hook(fd, n):
        d = real_read(fd, n)
        if d:
            _READS.append((time.time() - t0, d))
        return d

    def write_hook(fd, data):
        if fd > 2:
            _WRITES.append((time.time() - t0, bytes(data)))
        return real_write(fd, data)

    os.read, os.write = read_hook, write_hook


_WRITES = []


def screen_at(t):
    acc = b"".join(d for ts, d in _READS if ts <= t)
    return st.render_screen(acc)


def top_head(rows):
    for row in rows:
        if "╭" in row and "❯" in row:
            m = HDR_RE.search(row)
            if m:
                return m.group(1)
    return None


def phases_with_menu():
    """8.4b 相位表 + 24.5 写 "/q"（开菜单不回车）。"""
    ph = [p for p in st.round84b_phases() if p[0] < 26.0]
    ph.append((24.5, b"/q"))
    return ph


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--at", default="23.4,24.4,25.6,26.6")
    args = ap.parse_args()
    os.chdir(_ROOT)
    if not os.path.exists("build/bin/code888"):
        print("FAIL: build/bin/code888 missing")
        return 2
    ats = [float(x) for x in args.at.split(",")]
    _READS.clear()
    _WRITES.clear()
    phases = phases_with_menu()
    home = tempfile.mkdtemp(prefix="code888-menu-shift-")
    t0 = time.time()
    install_hooks(t0)
    rc = 0
    try:
        st.run_tui(home, phases)
    except SystemExit as e:
        print("run_tui SystemExit: %s" % e)
        rc = 1
    except Exception:
        traceback.print_exc()
        rc = 1
    finally:
        os.read, os.write = _REAL["read"], _REAL["write"]
    for i, (t, b) in enumerate(_WRITES):
        print("   W%02d t=%6.2f %-18r" % (i, t, b[:14]))
    print("   reads=%d  dur=%.1fs" % (len(_READS), time.time() - t0))
    for t in ats:
        rows = screen_at(t)
        print("== t=%.2f top=%-14s one=%d two=%d menu=%d" % (
            t, top_head(rows), "one-marker" in "\n".join(rows),
            "two-marker" in "\n".join(rows),
            int(any("选择" in r for r in rows))))
        for i, r in enumerate(rows[:14]):
            print("   %2d|%s|" % (i, r[:70]))
    final = "\n".join(st.render_screen(b"".join(d for _, d in _READS)))
    verdict = "green" if ("two-marker" in final and "one-marker" not in final) else "RED"
    print("FINAL one=%d two=%d -> %s" % (
        "one-marker" in final, "two-marker" in final, verdict))
    print("MENUSHIFT_RC=%d" % rc)
    return rc


if __name__ == "__main__":
    sys.exit(main())
