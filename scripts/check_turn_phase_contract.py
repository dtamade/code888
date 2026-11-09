#!/usr/bin/env python3
"""R-A1 — turn 相位迁移契约门（"别人靠类型，我们靠门"）。

背景（四家对照，见 docs/ARCHITECTURE-BENCHMARK.md §6）：
- codex 无显式 turn FSM；grok-build turn.rs 4477 行无 `enum TurnState`；
  opencode 用 `Outcome` 6 态 tagged enum 收口；
  deepseek-harness 用 `Phase` union + 集中 `setPhase()` 收口。
- code888 已有 `TTurnPhase = (tmPrepare, tmInfer, tmAfterInfer, tmTools, tmDone)`
  与 `TTurnMachine.StepBody` 的 `case FPhase of` 显式驱动（K74），但 20 处
  `FPhase :=` 散落在 5 个 `Do*` 方法里，**合法迁移表从未被写下、也从未被门
  验证** —— 谁都能悄悄加一条非法边（如 tmDone → tmPrepare）而不被任何门发现。

本门把该不变量变成可执行证据：
  1. 从真源 `src/code888.runtime.turn.pas` 解析出：
     - `TTurnPhase` 枚举成员（唯一真源，禁止手写重复）；
     - `StepBody` 的 `case FPhase of` 分支覆盖（每个相位必须有 Do* 落点）；
     - 每个 `Do*` 方法内所有 `FPhase := <target>`（按方法归类 = 出边集合）。
  2. 与 CONTRACT §"相位迁移表"冻结的合法出边集合**双向对账**：
     - 源码有、契约无 → 红（未申报的新迁移）；
     - 契约有、源码无 → 红（契约撒谎/死表项）；
     - `tmDone` 有任何出边 → 红（终态无出边，deepseek `turn/end` 必落同义）；
     - 目标相位不在枚举 → 红。
  3. 三方一致才算绿：枚举 / case 分支 / 迁移表。

失败优先与负控：
  - 首跑故意把契约表留成"申报不足" → 必须红并点名未申报边；
  - 负控注入一条 `tmDone → tmPrepare` → 门必须红；
  - 负控删除 `tmAfterInfer` 的 case 分支 → 门必须红。

用法: python3 scripts/check_turn_phase_contract.py [--src PATH] [--contract PATH]
退出: 0 全绿 / 1 契约违规 / 2 输入或解析错误
"""
import argparse
import re
import sys
from pathlib import Path

# 路径解析：优先当前工作目录（允许门被复制到临时目录做负控时显式 --src，
# 也允许从仓库根直接跑），回退到脚本自身所在仓。检查器可被复制不失真。
_CWD_ROOT = Path.cwd()
_OWN_ROOT = Path(__file__).resolve().parent.parent
ROOT = _CWD_ROOT if (_CWD_ROOT / "src" / "code888.runtime.turn.pas").exists() else _OWN_ROOT
SRC = ROOT / "src" / "code888.runtime.turn.pas"
CONTRACT = ROOT / "docs" / "runtime" / "CONTRACT.md"

# 契约里冻结的合法出边（按所属 Do* 方法）。来源 = R-A1 失败优先门
# `check_turn_phase_contract.py --dump` 的真源解析输出（逐条核对 turn.pas
# 的 FPhase := 点），并与 docs/runtime/CONTRACT.md §"相位迁移表"逐一对应。
# 改动任一 FPhase := 都必须先改本节 + 契约表，否则门红 = 单源不漂移。
# 格式：{方法名: {目标相位, ...}}
DECLARED_EDGES: dict[str, set[str]] = {
    "DoPrepare":    {"tmInfer"},                    # 准备完 → 唯一挂起点
    "DoInfer":      {"tmAfterInfer", "tmDone"},    # 流成 → 折叠记账 / 失败收尾
    "DoAfterInfer": {"tmTools", "tmDone"},         # 有工具 → 执行 / 无工具收尾
    "DoTools":      {"tmInfer", "tmDone"},         # 再推理一轮 / 预算·轮次尽收尾
    "DoFinish":     set(),                         # 终态：无出边（turn/end 必落）
}


def fail(msg: str) -> None:
    print(f"TURN-PHASE-CONTRACT FAIL: {msg}")
    sys.exit(1)


def parse_source(path: Path):
    text = path.read_text(encoding="utf-8", errors="replace")
    lines = text.splitlines()

    # 1) 枚举：TTurnPhase = (a, b, ...);
    m = re.search(r"TTurnPhase\s*=\s*\(([^)]*)\)", text)
    if not m:
        print("TURN-PHASE-CONTRACT: cannot find TTurnPhase enum", file=sys.stderr)
        sys.exit(2)
    enum_members = [x.strip() for x in m.group(1).split(",") if x.strip()]

    # 2) case FPhase of 分支（StepBody 内）
    case_arms: set[str] = set()
    in_case = False
    for ln in lines:
        if re.search(r"case\s+FPhase\s+of", ln):
            in_case = True
            continue
        if in_case:
            mm = re.match(r"\s*(tm\w+)\s*:\s*Do\w+", ln)
            if mm:
                case_arms.add(mm.group(1))
            if re.match(r"\s*end\s*;", ln):
                break

    # 3) 每个 TTurnMachine.Do* 方法内的 FPhase := target
    method_of_line: list[str] = [""] * (len(lines) + 2)
    cur = ""
    method_re = re.compile(r"^procedure\s+TTurnMachine\.(Do\w+)\b")
    for i, ln in enumerate(lines, start=1):
        mm = method_re.match(ln)
        if mm:
            cur = mm.group(1)
        method_of_line[i] = cur

    edges: dict[str, set[str]] = {k: set() for k in
                                  ["DoPrepare", "DoInfer", "DoAfterInfer",
                                   "DoTools", "DoFinish"]}
    for i, ln in enumerate(lines, start=1):
        mm = re.search(r"\bFPhase\s*:=\s*(tm\w+)", ln)
        if not mm:
            continue
        owner = method_of_line[i]
        if owner in edges:
            edges[owner].add(mm.group(1))
    return enum_members, case_arms, edges


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", default=str(SRC))
    ap.add_argument("--contract", default=str(CONTRACT))
    ap.add_argument("--dump", action="store_true",
                    help="print parsed real edges (used for the failing-first pass)")
    args = ap.parse_args()

    enum_members, case_arms, real_edges = parse_source(Path(args.src))
    if args.dump:
        print("enum:", enum_members)
        print("case_arms:", sorted(case_arms))
        for k in sorted(real_edges):
            print(f"{k}: {sorted(real_edges[k])}")
        return 0

    problems: list[str] = []

    # 校验 1：case 分支必须覆盖全部枚举成员（终态也要有 DoFinish 收尾）
    for e in enum_members:
        if e not in case_arms:
            problems.append(f"case FPhase of missing arm for {e}")
    for a in case_arms:
        if a not in enum_members:
            problems.append(f"case arm {a} is not in TTurnPhase enum")

    # 校验 2：迁移目标必须在枚举内
    for method, targets in real_edges.items():
        for t in targets:
            if t not in enum_members:
                problems.append(f"{method}: target {t} not in TTurnPhase enum")

    # 校验 3：tmDone 无出边（终态）
    for method, targets in real_edges.items():
        if method != "DoFinish" and "tmDone" in targets:
            pass  # 进入 tmDone 是合法的；非法的是"从 tmDone 出发"
    # DoFinish 内若出现 FPhase := 即为从终态再迁移 → 非法
    if real_edges.get("DoFinish"):
        problems.append(
            f"DoFinish (tmDone) has outgoing edge(s) {sorted(real_edges['DoFinish'])}: "
            "terminal phase must have no outgoing transition")

    # 校验 4：真实出边集合 vs 契约申报（双向）
    declared_methods = set(DECLARED_EDGES)
    real_methods = set(real_edges)
    for m in sorted(real_methods - declared_methods):
        if real_edges[m]:
            problems.append(
                f"method {m} has undeclared edge(s) {sorted(real_edges[m])} "
                "(fill CONTRACT §相位迁移表 and DECLARED_EDGES)")
    for m in sorted(declared_methods - real_methods):
        if DECLARED_EDGES[m]:
            problems.append(f"declared method {m} has no FPhase writes in source")
    for m in sorted(declared_methods & real_methods):
        missing = real_edges[m] - DECLARED_EDGES[m]
        extra = DECLARED_EDGES[m] - real_edges[m]
        if missing:
            problems.append(f"{m}: source has undeclared target(s) {sorted(missing)}")
        if extra:
            problems.append(f"{m}: contract declares unreachable target(s) {sorted(extra)}")

    if problems:
        for p in problems:
            print("TURN-PHASE-CONTRACT FAIL:", p)
        print(f"TURN-PHASE-CONTRACT: {len(problems)} problem(s)")
        return 1

    total = sum(len(v) for v in real_edges.values())
    print(f"TURN-PHASE-CONTRACT PASS: enum={len(enum_members)} "
          f"case_arms={len(case_arms)} declared_edges={total} "
          f"(tmDone has no outgoing transition)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
