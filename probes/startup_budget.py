#!/usr/bin/env python3
"""启动指令预算门（R142）：`--version` 的启动工作量用 callgrind 计数钉住。

## 为什么用指令数而不是墙钟

启动耗时几乎全是一次性的初始化代码（加载器/IO 只占 ~0.2ms），而这台机器
是共享的：同一份二进制两次测量能差 1ms 以上。callgrind 的 Ir 计数在同一
二进制上可复现，且初始化回归（多一层循环、多建一张表）在 Ir 上是整块台阶，
不会被噪声吞掉。

## 起点（R142 实测）

`nextpas.core.mem.sizeclass.InitLookup` 原先对 8192 个槽位各扫 69 个 class：
3,308,634 Ir，占一个最小 core 程序启动的 52%。改成单向前进游标后：

| 二进制 | 启动 Ir |
|---|---|
| 修前（app 489c4a7a / core 6cf52903） | 11,637,970 |
| R142 sizeclass 单趟（core ee252bd8） | 8,418,187 |
| R142 默认构建（core 3aa5423b） | 8,417,696 |
| R143 GBK 惰性建表（core 480bc833） | 7,746,919 |
| R144 HPACK 解码表惰性（core dc1f0a48） | 6,871,078 |

预算取 7,200,000：比当前高约 4.8%，但低于回退 R144 后的 7,747,049、
回退 R143 后的约 7.54M，以及回退 R142 后的 11.6M——任一修复被回退都会撞线。

## 断言

  - `--version` 退出码为 0，stdout 以 `code888 ` 开头（确实测的是启动路径）
  - callgrind `summary:` 的 Ir ≤ 预算
  - valgrind 缺失或输出不可解析 → FAIL（性能门不静默跳过）

子进程环境会去掉全部 `CODE888_*`：Makefile 为测试目标导出了 9 个空的
`CODE888_TEST_*`，而二进制启动时会扫这些变量（每个约 +18k Ir）；不剥离时
`make check-startup-budget` 测到 8.60M、直接跑测到 8.42M。门必须与调用方式无关，
也不该让凭据/配置改变一个版本探针的成本。

用法：python3 probes/startup_budget.py [--bin PATH] [--budget N]
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
DEFAULT_BUDGET = 7_200_000


def measure(binary):
    """Return (ir, version_line) or raise RuntimeError with the reason."""
    valgrind = shutil.which("valgrind")
    if not valgrind:
        raise RuntimeError("valgrind not found; this perf gate does not skip")
    with tempfile.TemporaryDirectory(prefix="c888-startup-") as tmp:
        out = os.path.join(tmp, "callgrind.out")
        env = {k: v for k, v in os.environ.items()
               if not k.startswith("CODE888_")}
        p = subprocess.run(
            [valgrind, "--tool=callgrind", "--callgrind-out-file=" + out,
             "--quiet", binary, "--version"],
            capture_output=True, text=True, timeout=180,
            stdin=subprocess.DEVNULL, env=env,
        )
        if p.returncode != 0:
            raise RuntimeError(
                f"profiled run exited {p.returncode}: "
                f"{(p.stderr or p.stdout).strip()[:400]}")
        line = (p.stdout or "").strip().splitlines()
        line = line[0] if line else ""
        if not line.startswith("code888 "):
            raise RuntimeError(f"unexpected --version output: {line[:200]!r}")
        if not os.path.exists(out):
            raise RuntimeError("callgrind wrote no output file")
        with open(out, encoding="utf-8", errors="replace") as f:
            m = re.search(r"^summary:\s*(\d+)\s*$", f.read(), re.M)
        if not m:
            raise RuntimeError("callgrind output has no summary line")
        return int(m.group(1)), line


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--budget", type=int, default=DEFAULT_BUDGET)
    args = ap.parse_args()

    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: startup-budget binary not found: {binary}")
        return 2
    try:
        ir, line = measure(binary)
    except Exception as e:  # noqa: BLE001 - any failure here must be red
        print(f"FAIL: startup-budget could not measure: {e}")
        return 2

    print(f"binary : {binary}")
    print(f"version: {line}")
    print(f"startup instructions: {ir:,} (budget {args.budget:,})")
    if ir > args.budget:
        print("FAILED: startup-budget — --version startup exceeds the budget "
              f"by {ir - args.budget:,} instructions")
        return 1
    print(f"PASS: startup-budget ({args.budget - ir:,} instructions of headroom)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
