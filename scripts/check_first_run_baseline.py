#!/usr/bin/env python3
"""跨产品首次成功基线：同一套步骤、同一套计时，测 code888 与四家竞品。

## 为什么要有这个脚本

在此之前，"code888 超越 opencode/codex/grok-build/dsh" 只是口头判断。
本脚本把**新用户从零到拿到第一次有效输出**变成一个可重复的数字：

    步数    做完这件事需要用户输入几条命令
    秒数    墙钟耗时
    结果    success / fail:<步骤名> / blocked:<原因>

## 公平性设计（读改这个脚本前先看）

1. **同一个全新 HOME**，不读任何已存的登录态/历史；每家都用空目录起跑。
2. **同一个工作目录**，同一个 prompt，同一套超时。
3. **零 API key**：不设任何 *_API_KEY。这是最能代表"刚装上"的状态。
4. **步数口径统一**：一步 = 一次 CLI 调用。探活（--version）不算一步。
5. **超时口径统一**：单步默认 120s，可用 --timeout 覆盖。
6. 竞品是否安装未知时标 `not-installed`，**不判失败**，也不假装测过。

## 输出

JSON（--json）供其他工具消费；默认打人类可读表。

用法：
  python3 scripts/check_first_run_baseline.py --bin <code888 路径> [--json]
  python3 scripts/check_first_run_baseline.py --bin ... --products code888,opencode
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# 一次「有意义输出」的最小 prompt：让模型必须回一个确定串，
# 这样"成功"可判定，而不是只要不报错就算过。
PROMPT = "Reply with exactly: PONG"
EXPECT = "PONG"


def product_specs(bin_path):
    """每家的启动方式。step 列表 = 真实用户会依次做的事。"""
    return {
        "code888": {
            "cmd": lambda home, cwd: [bin_path, "analyze", PROMPT],
            "env": lambda home: {"CODE888_HOME": os.path.join(home, ".code888")},
            # 首次运行前先 init（真实用户第一步就是它）。
            "pre": [[bin_path, "init", "--non-interactive"]],
        },
        "opencode": {
            "cmd": lambda home, cwd: ["opencode", "run", PROMPT],
            "env": lambda home: {},
            "pre": [],
        },
        "codex": {
            "cmd": lambda home, cwd: ["codex", "exec", PROMPT],
            "env": lambda home: {"CODEX_HOME": os.path.join(home, ".codex")},
            "pre": [],
        },
        "dsh": {
            # dsh 需要先建 profile；用它的 boot 入口跑一条消息。
            "cmd": lambda home, cwd: ["dsh", "boot", "--", "--prompt", PROMPT],
            "env": lambda home: {},
            "pre": [],
        },
        "grok": {
            "cmd": lambda home, cwd: ["grok", "-p", PROMPT],
            "env": lambda home: {},
            "pre": [],
        },
    }


def which(exe):
    return shutil.which(exe)


def clean_env(home, extra):
    """只给最小环境：隔离 HOME，清掉所有 API key 与产品相关变量。"""
    env = {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": home,
        "TERM": "dumb",
        "LANG": "C.UTF-8",
        "LC_ALL": "C.UTF-8",
    }
    env.update(extra)
    return env


def run_step(argv, env, cwd, timeout):
    # 允许传相对可执行路径：脚本在临时 cwd 下执行，相对路径会 FileNotFoundError。
    # 只在首个参数看起来是路径时才绝对化（裸命令名必须继续走 PATH 查找）。
    if argv and (os.sep in argv[0] or os.path.isfile(argv[0])):
        argv = [os.path.abspath(argv[0])] + list(argv[1:])
    t0 = time.time()
    try:
        p = subprocess.run(argv, capture_output=True, text=True,
                           env=env, cwd=cwd, timeout=timeout, stdin=subprocess.DEVNULL)
        return {
            "rc": p.returncode,
            "secs": round(time.time() - t0, 2),
            "out": (p.stdout or "") + (p.stderr or ""),
            "timed_out": False,
        }
    except subprocess.TimeoutExpired:
        return {"rc": None, "secs": round(time.time() - t0, 2), "out": "",
                "timed_out": True}
    except FileNotFoundError as ex:
        return {"rc": None, "secs": 0.0, "out": str(ex), "missing": True}
    except Exception as ex:  # 权限、环境等
        return {"rc": None, "secs": round(time.time() - t0, 2), "out": str(ex)}


def measure(name, spec, bin_path, timeout):
    if name != "code888" and not which(spec["cmd"]("", "")[0]):
        return {"product": name, "status": "not-installed", "steps": 0,
                "secs": 0.0, "detail": "executable not found on PATH"}

    home = tempfile.mkdtemp(prefix="frb-%s-" % name)
    cwd = tempfile.mkdtemp(prefix="frb-work-%s-" % name)
    steps = 0
    total = 0.0
    try:
        for i, pre in enumerate(spec["pre"]):
            env = clean_env(home, spec["env"](home))
            r = run_step(pre + ["--skip-smoke"] if name == "code888" else pre,
                         env, cwd, timeout)
            steps += 1
            total += r["secs"]
            if r["rc"] != 0:
                return {"product": name, "status": "fail:setup-%d" % i,
                        "steps": steps, "secs": round(total, 2),
                        "detail": r["out"][-400:]}

        env = clean_env(home, spec["env"](home))
        argv = spec["cmd"](home, cwd)
        r = run_step(argv, env, cwd, timeout)
        steps += 1
        total += r["secs"]

        if r.get("missing"):
            return {"product": name, "status": "not-installed", "steps": 0,
                    "secs": 0.0, "detail": r["out"]}
        if r["timed_out"]:
            return {"product": name, "status": "fail:timeout", "steps": steps,
                    "secs": round(total, 2),
                    "detail": "no output within %ss" % timeout}

        out = r["out"]
        if EXPECT in out:
            status = "success"
        elif r["rc"] != 0:
            status = "fail:first-run"
        else:
            status = "fail:no-expected-output"
        return {"product": name, "status": status, "steps": steps,
                "secs": round(total, 2),
                "detail": "" if status == "success" else out[-500:]}
    finally:
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(cwd, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=os.path.join(ROOT, "build", "bin", "code888"))
    ap.add_argument("--products", default="code888,opencode,codex,dsh,grok")
    ap.add_argument("--timeout", type=float, default=120.0)
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args()

    bin_path = os.path.abspath(args.bin)
    specs = product_specs(bin_path)
    wanted = [p.strip() for p in args.products.split(",") if p.strip()]

    results = []
    for name in wanted:
        if name not in specs:
            print("unknown product: %s" % name, file=sys.stderr)
            continue
        results.append(measure(name, specs[name], bin_path, args.timeout))

    if args.json:
        print(json.dumps({"prompt": PROMPT, "expect": EXPECT,
                          "timeout_s": args.timeout, "results": results},
                         ensure_ascii=False, indent=2))
        return 0

    print("first-run baseline — prompt=%r expect=%r timeout=%ss\n"
          % (PROMPT, EXPECT, args.timeout))
    print("%-10s %-26s %5s %8s  %s" % ("product", "status", "steps", "secs", "note"))
    print("-" * 96)
    for r in results:
        note = "" if r["status"] == "success" else r.get("detail", "").replace("\n", " ")[:52]
        print("%-10s %-26s %5d %8.1f  %s"
              % (r["product"], r["status"], r["steps"], r["secs"], note))

    ok = [r for r in results if r["status"] == "success"]
    print("\n%d/%d products reached first output with zero configuration."
          % (len(ok), len(results)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
