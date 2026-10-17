#!/usr/bin/env python3
"""round8.4b 真 harness 复刻 + 相位写时刻取证（只记录，不改 harness 语义）。

为什么：8.4b 红必须区分「产品键路/落点不对」与「harness 相位门/截止期假红」。
本探针直接调用 scripts/smoke_tui.run_tui（**同一份相位表** round84b_phases、
同一份门谓词、同一份退出预算），只在进程内 monkey-patch os.read/os.write 记录：
  - 每个相位真实写入时刻（门是否等到 _PHASE_WAIT_TIMEOUT=10s 上限）；
  - (t, bytes) 读时间线 → 用同一 render_screen 重建任意时刻屏幕。

--scan lo,hi,step 打印逐帧时间线（首行文本 + 顶框头），给出「窗口顶何时
动了、动到哪、之后有没有再动」——静态终屏分不出「落点偏」与「落点对、
后续被布局变更再锚走」。

判定口径与 smoke 一致：末屏含 two-marker 且不含 one-marker。

用法: python3 probes/tui_round84b_harness.py [--runs N] [--at 18.6,22.8,24.7,26.5]
      [--scan 17.5,30,0.2] [--dump run0]
"""
import argparse
import os
import re
import shutil
import sys
import tempfile
import time

_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(_ROOT, "scripts"))

import smoke_tui as st  # noqa: E402

HDR_RE = re.compile(r"❯\s*([A-Za-z0-9-]+)")
_READS = []   # (t, bytes)
_WRITES = []  # (t, bytes)


def top_head(rows):
    """顶框头：第一个「╭ 行且含 ❯」的行上的 marker（无 ❯ 的粘性头不命中）。"""
    for row in rows:
        if "╭" in row and "❯" in row:
            m = HDR_RE.search(row)
            if m:
                return m.group(1)
    return None


_REAL = {}


def install_hooks(t0):
    real_read, real_write = os.read, os.write
    _REAL["read"], _REAL["write"] = real_read, real_write

    def read_hook(fd, n):
        data = real_read(fd, n)
        if data:
            _READS.append((time.time() - t0, data))
        return data

    def write_hook(fd, data):
        if fd > 2:
            _WRITES.append((time.time() - t0, bytes(data)))
        return real_write(fd, data)

    os.read = read_hook
    os.write = write_hook


def screen_at(t):
    acc = b"".join(d for ts, d in _READS if ts <= t)
    return st.render_screen(acc)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--runs", type=int, default=1)
    ap.add_argument("--at", default="18.6,22.8,24.6,26.5,27.5")
    ap.add_argument("--scan", default=None, help="lo,hi,step 逐帧时间线")
    ap.add_argument("--dump", default=None, help="保存原始流到 build/logs/<name>")
    ap.add_argument("--keep-home", action="store_true")
    args = ap.parse_args()
    os.chdir(_ROOT)
    if not os.path.exists("build/bin/code888"):
        print("FAIL: build/bin/code888 missing")
        return 2
    print("loadavg start: %s" % (os.getloadavg(),))
    ats = [float(x) for x in args.at.split(",")]
    scan = None
    if args.scan:
        lo, hi, step = (float(x) for x in args.scan.split(","))
        scan = []
        t = lo
        while t <= hi + 1e-9:
            scan.append(t)
            t += step
    reds = 0
    for run in range(args.runs):
        _READS.clear()
        _WRITES.clear()
        phases = st.round84b_phases()
        t0 = time.time()
        install_hooks(t0)
        try:
            home = tempfile.mkdtemp(prefix="code888-84b-harness-")
            data = st.run_tui(home, phases)
        finally:
            os.read, os.write = _REAL["read"], _REAL["write"]
        print("== run %d: phases=%d writes=%d reads=%d home=%s" % (
            run, len(phases), len(_WRITES), len(_READS), home))
        for i, (t, b) in enumerate(_WRITES):
            lag = ""
            if i < len(phases):
                lag = " plan=%.1f lag=%+.2fs" % (phases[i][0], t - phases[i][0])
            print("   W%02d t=%6.2f %-22r%s" % (i, t, b[:16], lag))
        if args.dump:
            fn = "build/logs/%s-%d.bin" % (args.dump, run)
            with open(fn, "wb") as f:
                f.write(data)
            print("   raw stream -> %s (%d bytes)" % (fn, len(data)))
        if scan:
            print("   --- scan (lo,hi,step) ---")
            prev = None
            for t in scan:
                rows = screen_at(t)
                th = top_head(rows)
                row0 = rows[0][:26] if rows else ""
                if (th, row0) != prev:
                    print("   t=%6.2f top=%-14s row0=%r" % (t, th, row0))
                    prev = (th, row0)
        for t in ats:
            rows = screen_at(t)
            print("   t=%.2f top=%s one=%d two=%d six=%d" % (
                t, top_head(rows), "one-marker" in "\n".join(rows),
                "two-marker" in "\n".join(rows), "six-marker" in "\n".join(rows)))
        final = "\n".join(st.render_screen(data))
        red = ("two-marker" not in final) or ("one-marker" in final)
        print("   FINAL one=%d two=%d -> %s" % (
            "one-marker" in final, "two-marker" in final,
            "RED" if red else "green"))
        if red:
            reds += 1
            print("--- final screen ---\n" + final)
        if not (red or args.keep_home):
            shutil.rmtree(home, ignore_errors=True)
    print("loadavg end: %s" % (os.getloadavg(),))
    print("PROBE: runs=%d reds=%d" % (args.runs, reds))
    return 0


if __name__ == "__main__":
    sys.exit(main())
