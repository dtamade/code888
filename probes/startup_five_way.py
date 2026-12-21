#!/usr/bin/env python3
"""启动延迟五方对局（R145）：同机、同命令、交错测量的可复现领先证据。

## 为什么是 `--version`

它是最干净的「进程冷启动到首行输出」探针：不碰网络、不需要凭据、五家都有。
它不是「整体超越」的证据，只是一维——**CLI 启动延迟**。四家都是
Node/Bun/大体积运行时应用，code888 是原生 FPC 二进制，这一维的差距是结构性的。

## 方法（固定，避免「只对一家有利」）

- 每家一个全新的空 HOME（XDG 同根），cwd 也是空目录；`TERM=dumb`；
  剥离 `CODE888_*`，避免测试/凭据配置改变启动成本。
- 先各跑 2 次预热，再轮转交错跑 N 轮（每轮换起始顺序），
  这样机器负载漂移是平摊到五家的，不是只打一家。
- 记录墙钟中位数 / 最小值 / p90，并给出相对 code888 的倍数。
- `--assert-lead`：要求 code888 中位数至少比**最快的**对手快 `--min-speedup`
  倍（默认 3×），且所有进程退出码为 0；否则 FAIL。

## 负向

```bash
cat > /tmp/slow888 <<'EOF'
#!/bin/sh
sleep 0.5
exec /path/to/code888 "$@"
EOF
chmod +x /tmp/slow888
python3 probes/startup_five_way.py --code888 /tmp/slow888 --assert-lead
# -> FAILED: startup-lead，code888 不再是 ≥3x 最快
```

用法：
  python3 probes/startup_five_way.py [--code888 PATH] [--assert-lead]
                                     [--rounds N] [--min-speedup X]
                                     [--rival name=path ...] [--home fresh|real]
"""
import argparse
import os
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_CODE888 = os.path.join(ROOT, "build/bin/code888")
DEFAULT_RIVALS = {
    "opencode": "/home/dtamade/.opencode/bin/opencode",
    "codex": "/home/dtamade/.local/node24/bin/codex",
    "grok-build": "/home/dtamade/.grok/bin/grok",
    "dsh": "/home/dtamade/.local/bin/dsh",
}


def measure(binary, cwd, env, timeout=30):
    a = time.monotonic()
    p = subprocess.run([binary, "--version"], stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, cwd=cwd, env=env,
                       stdin=subprocess.DEVNULL, timeout=timeout)
    return (time.monotonic() - a) * 1000.0, p.returncode


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--code888", default=DEFAULT_CODE888)
    ap.add_argument("--rival", action="append", default=[],
                    metavar="NAME=PATH", help="override a rival binary")
    ap.add_argument("--rounds", type=int, default=40)
    ap.add_argument("--min-speedup", type=float, default=3.0)
    ap.add_argument("--assert-lead", action="store_true")
    ap.add_argument("--home", choices=("fresh", "real"), default="fresh")
    args = ap.parse_args()

    tools = {"code888": os.path.abspath(args.code888)}
    tools.update(DEFAULT_RIVALS)
    for item in args.rival:
        name, _, path = item.partition("=")
        if not name or not path:
            print(f"FAIL: startup-lead bad --rival {item!r} (want name=path)")
            return 2
        tools[name] = os.path.abspath(path)
    if not os.path.exists(tools["code888"]):
        print(f"FAIL: startup-lead code888 binary not found: {tools['code888']}")
        return 2
    for name, path in tools.items():
        if not os.path.exists(path):
            print(f"FAIL: startup-lead rival {name} not found: {path}")
            print("       pass --rival name=path (the comparison is explicit, not skipped)")
            return 2

    tmp = tempfile.mkdtemp(prefix="c888-5way-")
    try:
        cwds, envs = {}, {}
        base_env = {k: v for k, v in os.environ.items()
                    if not k.startswith("CODE888_")}
        for name in tools:
            cwds[name] = os.path.join(tmp, name, "cwd")
            os.makedirs(cwds[name], exist_ok=True)
            if args.home == "fresh":
                home = os.path.join(tmp, name, "home")
                os.makedirs(home + "/.config", exist_ok=True)
                env = dict(base_env)
                env.update({"HOME": home, "XDG_CONFIG_HOME": home + "/.config",
                            "XDG_CACHE_HOME": home + "/.cache",
                            "XDG_DATA_HOME": home + "/.local/share",
                            "TERM": "dumb"})
                envs[name] = env
            else:
                envs[name] = dict(base_env)

        names = list(tools)
        print("tool versions (first line of --version):")
        for name in names:
            p = subprocess.run([tools[name], "--version"], capture_output=True,
                               text=True, cwd=cwds[name], env=envs[name],
                               stdin=subprocess.DEVNULL, timeout=30)
            line = (p.stdout or p.stderr).strip().splitlines()
            line = line[0][:90] if line else "(no output)"
            print(f"  {name:12s} rc={p.returncode}  {line}")
            if p.returncode != 0:
                print(f"FAIL: startup-lead {name} --version exited {p.returncode}")
                return 1

        for name in names:
            for _ in range(2):
                measure(tools[name], cwds[name], envs[name])

        samples = {n: [] for n in names}
        codes = {n: set() for n in names}
        for i in range(args.rounds):
            order = names[i % len(names):] + names[:i % len(names)]
            for name in order:
                ms, rc = measure(tools[name], cwds[name], envs[name])
                samples[name].append(ms)
                codes[name].add(rc)

        print("startup --version, interleaved,"
              f" home={args.home}, rounds={args.rounds}")
        print(f"{'tool':12s} {'median':>8s} {'min':>8s} {'p90':>8s} {'speedup':>8s}  rc")
        code_med = statistics.median(samples["code888"])
        for name in names:
            xs = sorted(samples[name])
            med = statistics.median(xs)
            p90 = xs[min(len(xs) - 1, int(0.9 * len(xs)))]
            print(f"{name:12s} {med:8.2f} {xs[0]:8.2f} {p90:8.2f} "
                  f"{med / code_med:7.2f}x  {sorted(codes[name])}")

        bad = [n for n in names if codes[n] != {0}]
        if bad:
            print(f"FAILED: startup-lead non-zero --version exit: {bad}")
            return 1

        fastest = min((statistics.median(samples[n]), n) for n in names
                      if n != "code888")
        need = code_med * args.min_speedup
        print(f"code888 {code_med:.2f}ms; fastest rival {fastest[1]} "
              f"{fastest[0]:.2f}ms -> {fastest[0] / code_med:.2f}x "
              f"(need >= {args.min_speedup:.1f}x)")
        if args.assert_lead and need > fastest[0]:
            print(f"FAILED: startup-lead code888 is not {args.min_speedup:.1f}x "
                  f"faster than every rival (needs <= {fastest[0] / args.min_speedup:.2f}ms)")
            return 1
        print("PASS: startup-lead" if args.assert_lead else "measured: startup-five-way")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
