#!/usr/bin/env python3
"""daemon 后台作业跨重启：五方审计（R159）。

## 能力定义

**detached daemon-held job**：CLI 退出后作业仍在 daemon 里跑；可 `list` 看状态、
`logs` 重放原始事件、`attach` 跟随、`stop` 终止、`respawn` 重开；daemon 被
SIGKILL 后重启，作业必须标 `interrupted` 并可 respawn。不是 shell `&`，也不是
「服务进程还在」。

## code888

复用 `scripts/check_bg.py`（真实 CLI + daemon）：start → list → attach →
logs → respawn → stop → rm，daemon SIGKILL → restart → `interrupted` →
respawn，10-job cap 与负向。

## 四家（最近似路径）

- opencode：`service` 管理后台 server，但没有 job 注册表（无 list/logs/attach/respawn）；
- codex：`queue` 只给已有 session 排队消息，无 job 日志/attach/respawn；
- grok-build：无 background/job 命令；
- dsh：无 background/job 命令。

`--assert`：code888 的 check_bg 通过 + 四家均无该产品面才 PASS。

负向：
  python3 probes/background_job_capability.py --bin /bin/true --assert
  -> FAILED（check_bg 无法起 daemon）

用法：
  python3 probes/background_job_capability.py [--bin PATH] [--assert]
"""
import argparse
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BIN = os.path.join(ROOT, "build/bin/code888")
CHECK_BG = os.path.join(ROOT, "scripts", "check_bg.py")
OPENCODE = "/home/dtamade/.opencode/bin/opencode"
CODEX = "/home/dtamade/.local/node24/bin/codex"
GROK = "/home/dtamade/.grok/bin/grok"
DSH = "/home/dtamade/.local/bin/dsh"


def run(cmd, timeout=180):
    p = subprocess.run(cmd, capture_output=True, text=True,
                       stdin=subprocess.DEVNULL, timeout=timeout)
    return p.returncode, ((p.stdout or "") + (p.stderr or ""))


def code888(binary):
    rc, out = run([sys.executable, CHECK_BG, binary], 240)
    ok = rc == 0 and "PASS: check-bg" in out
    return ok, "check_bg: start/list/attach/logs/respawn/stop/rm + SIGKILL restart"


def opencode():
    rc, out = run([OPENCODE, "--help"], 30)
    low = out.lower()
    ok = (rc == 0 and "service" in low and " bg " not in low
          and "job" not in low and "respawn" not in low)
    return ok, "service only; no job list/logs/attach/respawn"


def codex():
    rc1, top = run([CODEX, "--help"], 30)
    rc2, q = run([CODEX, "queue", "--help"], 30)
    low = q.lower()
    ok = (rc1 == 0 and rc2 == 0 and "queue a message" in low
          and "respawn" not in low and "attach" not in low)
    return ok, "queue is message queue only; no job logs/attach/respawn"


def grok():
    rc, out = run([GROK, "--help"], 30)
    low = out.lower()
    ok = rc == 0 and "background" not in low and "job" not in low
    return ok, "no background/job command"


def dsh():
    rc, out = run([DSH, "--help"], 30)
    low = out.lower()
    ok = rc == 0 and "background" not in low and "job" not in low
    return ok, "no background/job command"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default=DEFAULT_BIN)
    ap.add_argument("--assert", dest="do_assert", action="store_true")
    args = ap.parse_args()
    binary = os.path.abspath(args.bin)
    if not os.path.exists(binary):
        print(f"FAIL: background-job-capability binary not found: {binary}")
        return 2

    print("capability: detached daemon job survives CLI exit and daemon SIGKILL")
    c_ok, c_detail = code888(binary)
    print(f"  {'PASS' if c_ok else 'FAIL'} code888      {c_detail}")
    checks = [("opencode", opencode), ("codex", codex),
              ("grok-build", grok), ("dsh", dsh)]
    results = {"code888": c_ok}
    for name, fn in checks:
        ok, detail = fn()
        results[name] = ok
        print(f"  {'NO  ' if ok else 'FAIL'} {name:12s} {detail}")

    if args.do_assert and not all(results.values()):
        print("FAILED: background-job-capability code888 failed or a rival has the path")
        return 1
    print("PASS: background-job-capability (code888 has the job lifecycle;"
          " four rivals do not)" if args.do_assert
          else "measured: background-job-capability")
    return 0


if __name__ == "__main__":
    sys.exit(main())
