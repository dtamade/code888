#!/usr/bin/env python3
"""按时刻重放探针落盘的 .bin/.tl：给出任意时刻的 40x120 屏（行裁剪）。

.tl 每行：`<ts> <offset> <len>`（数据块，offset 为 .bin 内偏移）或
`<ts> -1 0 @inject:N`（注入标记）。渲染与 smoke_tui.render_screen 同源。

用法:
  python3 probes/tui_screen_at.py build/logs/round-836-84b-0.bin \
      --at 18.70,18.75,19.00 --rows 8
  python3 probes/tui_screen_at.py <bin> --at 24.50:26.40:0.05 --grep two-marker
"""
import argparse
import os
import sys

_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(_ROOT, "scripts"))

import smoke_tui as st  # noqa: E402


def load_tl(path):
    marks = []  # (ts, offset, length, inject_or_None)
    with open(path) as f:
        for line in f:
            parts = line.split()
            if len(parts) == 4 and parts[3].startswith("@"):
                marks.append((float(parts[0]), -1, 0, parts[3]))
            elif len(parts) == 3:
                marks.append((float(parts[0]), int(parts[1]),
                              int(parts[2]), None))
    return marks


def screen_at(data, marks, t, rows, full):
    end = 0
    for ts, off, ln, inj in marks:
        if inj is not None:
            continue
        if ts <= t:
            end = max(end, off + ln)
    scr = st.render_screen(data[:end])
    if full:
        out = scr
    else:
        out = scr[:rows]
    return "\n".join(("|" + r.rstrip()) for r in out), scr


def parse_times(spec):
    times = []
    for part in spec.split(","):
        if ":" in part:
            a, b, step = (float(x) for x in part.split(":"))
            t = a
            while t <= b + 1e-9:
                times.append(round(t, 4))
                t += step
        else:
            times.append(float(part))
    return times


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("bin_path")
    ap.add_argument("--tl", default=None)
    ap.add_argument("--at", required=True, help="逗号分隔时刻或 a:b:step")
    ap.add_argument("--rows", type=int, default=8)
    ap.add_argument("--full", action="store_true")
    ap.add_argument("--grep", default=None, help="只打印含该串的时刻行")
    args = ap.parse_args()

    tl_path = args.tl or os.path.splitext(args.bin_path)[0] + ".tl"
    with open(args.bin_path, "rb") as f:
        data = f.read()
    marks = load_tl(tl_path)
    for t in parse_times(args.at):
        text, scr = screen_at(data, marks, t, args.rows, args.full)
        if args.grep is not None:
            hit = [i for i, r in enumerate(scr) if args.grep in r]
            print("== t=%.2f grep=%s rows=%s" % (t, args.grep, hit))
            if not hit:
                continue
        print("== t=%.2f ==" % t)
        print(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
