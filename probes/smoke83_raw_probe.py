#!/usr/bin/env python3
"""round8.3 原始字节流取证：harness 仿真器保真度诊断。

背景：2026-10-17 09:47 全量门 smoke round8.3 假红（产品 session 事件已记录
正确文本，断言却报 did not work）。smoke_tui.render_screen 只建模 H/J/文本
（忽略 K/A/B/C/D/m/滚动区等），属近似模型——本探针把 round8.3 的 PTY 原始
字节落盘并统计各 CSI 指令用量，判定「断言字面是否曾写入流」与「仿真器是否
重建丢失」，为修 harness 提供证据。

用法: python3 probes/smoke83_raw_probe.py [--runs N] [--outdir DIR] [--bin PATH]
输出: 每次运行的 原始流转储 + 一行统计（含 has_raw/has_screen/CSI 直方图）。
"""
import argparse
import os
import re
import sys
import tempfile
import time

_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(_ROOT, "scripts"))

import smoke_tui as st  # noqa: E402  （复用 harness：run_tui / render_screen）

PLAN = [
    (1.5, b"abc def"),
    (2.3, b"\x1b[1;5D!"),
    (3.1, b"\x1b[1;5DX"),
    (3.9, b"\x1b[F?"),
    (5.1, b"\n"),
    (8.1, b"/quit\n"),
]

CSI = re.compile(rb"\x1b\[([0-9;?]*)([A-Za-z])")


def hist(data: bytes) -> dict:
    h = {}
    for m in CSI.finditer(data):
        key = m.group(2).decode()
        h[key] = h.get(key, 0) + 1
    return dict(sorted(h.items(), key=lambda kv: -kv[1]))


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--runs", type=int, default=1)
    ap.add_argument("--outdir", default=os.path.join(_ROOT, "build", "logs"))
    args = ap.parse_args()
    # harness 以相对路径 build/bin/code888 直启产品：探针须在仓根运行
    os.chdir(_ROOT)
    if not os.path.exists("build/bin/code888"):
        print("FAIL: build/bin/code888 missing (run make code888)")
        return 2
    os.makedirs(args.outdir, exist_ok=True)
    reds = 0
    for i in range(args.runs):
        home = tempfile.mkdtemp(prefix="code888-rawprobe-")
        try:
            data = st.run_tui(home, list(PLAN))
        finally:
            pass
        rec = os.path.join(args.outdir, "round-836-smoke83-raw-%d.bin" % i)
        with open(rec, "wb") as f:
            f.write(data)
        screen = "\n".join(st.render_screen(data))
        has_raw = b"Xabc" in data
        has_scr = "Xabc" in screen
        print("run %d: bytes=%d has_raw=%s has_screen=%s clears=%d "
              "csi=%s -> %s" % (
                  i, len(data), has_raw, has_scr, data.count(b"\x1b[2J"),
                  hist(data),
                  "RED" if not has_scr else "green"))
        if not has_scr:
            reds += 1
            print("--- reconstructed screen (red) ---")
            print(screen)
            print("--- raw saved: %s ---" % rec)
        time.sleep(0.2)
    print("PROBE: runs=%d reds=%d" % (args.runs, reds))
    return 0


if __name__ == "__main__":
    sys.exit(main())
