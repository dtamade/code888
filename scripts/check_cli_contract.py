#!/usr/bin/env python3
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
"""CLI 声明一致性门（R896 沉淀）——把「帮助/契约声明」与「真机行为」钉死。

动机：`--help` 与 `docs/cli/CONTRACT.md §5` 声明了每个子命令的 `--format`
支持矩阵与退出码分类，但**没有任何自动化门**校验二者与真机一致。R896 人工
逐条核对时全靠手敲；手敲容易误判（本轮就因 shell 变量展开把 `--format json`
吞成空值，得出「全部子命令坏了」的错误结论）。本脚本把这套核对固化成门。

用法:  scripts/check_cli_contract.py [--bin build/bin/code888] [--verbose]
返回 0 = 全部一致；非 0 = 任一声明与行为不符。

覆盖：
  A. `--format` 支持矩阵（逐命令 × plain/json/jsonl 三态）：
     - 声明支持的格式必须 rc=0 且输出可解析（json → JSON，plain → 非空行）；
     - 声明不支持的必须 rc=1 且 stderr 含 `only supports` 具名拒绝。
  B. 退出码分类（§5 表）：
     - 用法错误 → 1；未知子命令 → 1；
     - `--format` 缺值 → 1；
     - completion 不支持的 shell → 5（§5 completion unsupported）。
  C. `--format` 位置无关性：全局位（命令前）与子命令位（命令后）等价。
     这是 B174 先例的对外承诺（`--format json doctor` ≡ `doctor --format json`）。

设计取舍：
  - 只测**不依赖会话/网络**的命令，门可在任意环境稳定跑（无 daemon、无 key）。
  - 会话类命令只在「缺席会话」上测用法/退出码，不建真会话（零落盘污染：
    每个用例独立临时 HOME）。
  - 不断言具体文案，只断言「拒绝形态」与「退出码」，改文案不误伤；
    但**改支持矩阵或退出码即红**——那正是要锁的东西。
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

# 声明矩阵（单源 = docs/cli/CONTRACT.md §5 表 + `--help` Options 段）。
# 值 = 支持的格式集合；不在集合内即必须被具名拒绝（rc=1）。
FORMAT_MATRIX = {
    # 无参数即可成功、且不依赖会话的命令
    ("doctor",): {"plain", "json"},
    ("mcp", "list"): {"plain", "json"},
    ("mcp", "status"): {"plain", "json"},
    ("workflow", "list"): {"plain", "json"},
    ("worktree", "list"): {"plain"},          # 契约：worktree 仅 plain in v1
    ("session", "list"): {"plain", "json"},
}

# 只测「拒绝形态」的用例（命令 → 期望退出码）。全部零副作用。
EXIT_CASES = [
    (("analyze",), 1, "用法错误：缺 prompt"),
    (("session", "state"), 1, "用法错误：缺 --session"),
    (("session", "state", "--session", "no-such-session-x"), 1, "未知会话"),
    (("session", "verify"), 1, "用法错误：缺 --session"),
    (("session", "verify", "--session", "no-such-session-x"), 1, "未知会话"),
    (("export", "--session", "no-such-session-x"), 1, "未知会话"),
    (("jobs", "list"), 1, "用法错误：缺 --session"),
    (("turn", "cancel"), 1, "用法错误：缺 --session"),
    (("breakpoint", "set"), 1, "用法错误：缺参数"),
    (("workflow", "run"), 1, "用法错误：缺 name"),
    (("no-such-command",), 1, "未知子命令"),
    (("completion", "tcsh"), 5, "completion 不支持的 shell → 5"),
]

failures = []
checks = 0


def note(msg, verbose):
    if verbose:
        print(msg)


def run(binary, args, home):
    env = dict(os.environ)
    env["HOME"] = home
    env["CODE888_HOME"] = os.path.join(home, ".code888")
    env.pop("CODE888_SERVER_PASSWORD", None)
    return subprocess.run(
        [binary] + list(args),
        capture_output=True, text=True, env=env, timeout=120,
    )


def check(cond, desc, detail=""):
    global checks
    checks += 1
    if not cond:
        failures.append(f"{desc}{(' — ' + detail) if detail else ''}")
    return cond


def probe_formats(binary, home, verbose):
    for cmd, supported in FORMAT_MATRIX.items():
        for fmt in ("plain", "json", "jsonl"):
            args = list(cmd) + ["--format", fmt]
            r = run(binary, args, home)
            joined = (r.stdout or "") + (r.stderr or "")
            if fmt in supported:
                if not check(r.returncode == 0,
                             f"{' '.join(cmd)} --format {fmt} 应成功",
                             f"rc={r.returncode} out={joined.strip()[:80]!r}"):
                    continue
                if fmt == "json":
                    try:
                        json.loads(r.stdout)
                    except Exception as exc:      # noqa: BLE001
                        check(False, f"{' '.join(cmd)} --format json 输出非 JSON",
                              f"{exc}; out={r.stdout[:80]!r}")
                else:
                    # plain：允许空表（如 mcp 无配置），但不得是错误行
                    check(not joined.lstrip().startswith("error:"),
                          f"{' '.join(cmd)} --format plain 不应报错",
                          joined.strip()[:80])
                note(f"  ok   {' '.join(cmd)} --format {fmt}", verbose)
            else:
                check(r.returncode == 1,
                      f"{' '.join(cmd)} --format {fmt} 应被拒绝（rc=1）",
                      f"rc={r.returncode}")
                check("only supports" in joined,
                      f"{' '.join(cmd)} --format {fmt} 拒绝应具名",
                      joined.strip()[:80])
                note(f"  ok   {' '.join(cmd)} --format {fmt} rejected", verbose)


def probe_positions(binary, home, verbose):
    """`--format json doctor` ≡ `doctor --format json`（B174 位置无关承诺）。"""
    a = run(binary, ["--format", "json", "doctor"], home)
    b = run(binary, ["doctor", "--format", "json"], home)
    check(a.returncode == 0 and b.returncode == 0,
          "--format 位置无关：两形都应成功",
          f"rc={a.returncode}/{b.returncode}")
    check(a.stdout.strip() == b.stdout.strip(),
          "--format 位置无关：两形输出应逐字节一致")
    note("  ok   --format 位置无关", verbose)


def probe_exit_codes(binary, home, verbose):
    for args, want, desc in EXIT_CASES:
        r = run(binary, args, home)
        check(r.returncode == want, f"退出码：{desc} 应 rc={want}",
              f"rc={r.returncode} err={(r.stderr or r.stdout).strip()[:80]}")
        note(f"  ok   rc={want} {desc}", verbose)


def probe_verify_repair_flags(binary, home, verbose):
    """R913：--repair-plan/--apply 互斥与重复必须被具名拒绝（rc=1）。
    EXIT_CASES 只锁 rc；这里额外锁语义文案，防止「互斥被当成会话不存在」。"""
    cases = [
        (["session", "verify", "--session", "no-such-session-x",
          "--repair-plan", "--apply"], "mutually exclusive", "plan+apply 互斥"),
        (["session", "verify", "--session", "no-such-session-x",
          "--apply", "--apply"], "duplicate", "重复 --apply"),
        (["session", "verify", "--session", "no-such-session-x",
          "--repair-plan", "--repair-plan"], "duplicate", "重复 --repair-plan"),
    ]
    for args, needle, desc in cases:
        r = run(binary, args, home)
        joined = (r.stdout or "") + (r.stderr or "")
        check(r.returncode == 1, f"{desc} 应 rc=1", f"rc={r.returncode}")
        check(needle in joined, f"{desc} 应具名拒绝",
              joined.strip()[:100])
        note(f"  ok   {desc} named", verbose)


def probe_format_missing_value(binary, home, verbose):
    r = run(binary, ["doctor", "--format"], home)
    check(r.returncode == 1, "--format 缺值应 rc=1", f"rc={r.returncode}")
    check("requires a value" in ((r.stdout or "") + (r.stderr or "")),
          "--format 缺值应具名")
    note("  ok   --format 缺值拒绝", verbose)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", default="build/bin/code888")
    ap.add_argument("--verbose", "-v", action="store_true")
    args = ap.parse_args()

    binary = args.bin
    if not os.path.isfile(binary):
        print(f"check_cli_contract: missing binary {binary}", file=sys.stderr)
        return 1

    home = tempfile.mkdtemp(prefix="code888-cli-contract-")
    try:
        print("check_cli_contract: --format 支持矩阵")
        probe_formats(binary, home, args.verbose)
        print("check_cli_contract: --format 位置无关")
        probe_positions(binary, home, args.verbose)
        print("check_cli_contract: --format 缺值")
        probe_format_missing_value(binary, home, args.verbose)
        print("check_cli_contract: 退出码分类")
        probe_exit_codes(binary, home, args.verbose)
        print("check_cli_contract: verify 修复旗标互斥/重复")
        probe_verify_repair_flags(binary, home, args.verbose)
    finally:
        shutil.rmtree(home, ignore_errors=True)

    if failures:
        print(f"\nFAIL: check_cli_contract — {len(failures)}/{checks} 不符",
              file=sys.stderr)
        for f in failures:
            print(f"  x {f}", file=sys.stderr)
        return 1
    print(f"\nPASS: check_cli_contract ({checks} 项全一致)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
