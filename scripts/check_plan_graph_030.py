#!/usr/bin/env python3
"""check_plan_graph_030.py — 0.3.0 Peer Table Plan 的 gap/task/cycle 闭合门.

只读 docs/remediation.md 顶部 0.3.0 章节；0.2.0 历史图由
check_plan_id_graph.py 单独校验（两者由 make check-plan-id-graph 串联）。
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOC = ROOT / "docs" / "remediation.md"
NEW_TITLE = "# code888 0.3.0 — 与六家同席整改 Plan"
OLD_TITLE = "# code888 完整上线整改 Plan"
GAP_RE = re.compile(r"^\| (G\d{2}) \|", re.M)
CARD_RE = re.compile(r"^### ([A-Z]\d{2})\b", re.M)


def main() -> int:
    text = DOC.read_text(encoding="utf-8")
    if not text.startswith(NEW_TITLE):
        print("FAIL: 0.3.0 plan is not at the top of docs/remediation.md")
        return 1
    old = text.find(OLD_TITLE)
    if old < 0:
        print("FAIL: cannot find 0.2.0 historical plan boundary")
        return 1
    new = text[:old]

    gaps = [line for line in new.splitlines() if re.match(r"^\| G\d{2} \|", line)]
    if len(gaps) != 63:
        print(f"FAIL: expected 63 gap rows (G00-G62), got {len(gaps)}")
        return 1

    cards = CARD_RE.findall(new)
    if len(cards) != len(set(cards)):
        print("FAIL: duplicate task cards")
        return 1
    card_set = set(cards)

    refs = set()
    for line in gaps:
        cols = [c.strip() for c in line.strip("|").split("|")]
        if len(cols) < 6:
            print(f"FAIL: malformed gap row: {line[:80]}")
            return 1
        if not cols[4] or not cols[5]:
            print(f"FAIL: gap {cols[0]} has no task/release")
            return 1
        refs.update(re.findall(r"\b[A-Z]\d{2}\b", cols[4]))
    missing = sorted(refs - card_set)
    if missing:
        print("FAIL: gap references missing task cards:", ", ".join(missing))
        return 1
    orphan = sorted(card_set - refs)
    if orphan:
        print("FAIL: task cards not referenced by any gap:", ", ".join(orphan))
        return 1

    for card in sorted(card_set):
        m = re.search(r"^### " + card + r"\b.*?(?=^### |\Z)", new, re.M | re.S)
        body = m.group(0) if m else ""
        if "**问题**" not in body:
            print(f"FAIL: {card} missing problem")
            return 1
        if "**完成标准**" not in body and "**拒绝理由**" not in body:
            print(f"FAIL: {card} missing completion/rejection")
            return 1

    if "## 7. 最终验收" not in new or "## 9. 自审与三轮独立审查" not in new:
        print("FAIL: missing final acceptance or review section")
        return 1

    # Dependency table: no self-loop, no cycle.  Letter suffixes are slices.
    dep_sec = new.split("### 4.4 依赖表", 1)
    if len(dep_sec) != 2:
        print("FAIL: missing dependency table")
        return 1
    dep_sec = dep_sec[1].split("### 4.5", 1)[0]
    edges = {}
    for line in dep_sec.splitlines():
        if not line.startswith("|") or "---" in line:
            continue
        cols = [c.strip() for c in line.strip("|").split("|")]
        if len(cols) < 2:
            continue
        nodes = re.findall(r"[A-Z]\d{2}[a-c]?", cols[0])
        deps = re.findall(r"[A-Z]\d{2}[a-c]?", cols[1])
        for node in nodes:
            edges.setdefault(node, set()).update(d for d in deps if d != node)
    if any(node in deps for node, deps in edges.items()):
        print("FAIL: dependency self-loop")
        return 1
    seen, stack, cycle = set(), [], []

    def dfs(node: str) -> None:
        if node in stack:
            cycle.extend(stack[stack.index(node):] + [node])
            return
        if node in seen or cycle:
            return
        seen.add(node)
        stack.append(node)
        for dep in edges.get(node, ()):
            dfs(dep)
        stack.pop()

    for node in list(edges):
        dfs(node)
    if cycle:
        print("FAIL: dependency cycle:", " -> ".join(cycle))
        return 1

    print(f"PASS: check-plan-graph-030 ({len(gaps)} gaps, {len(cards)} tasks)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
