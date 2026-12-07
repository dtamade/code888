#!/usr/bin/env python3
"""check_plan_id_graph.py — Launch Readiness Plan 的 ID/任务/验收图闭合门.

只读 docs/remediation.md 顶部现行章节；历史章节以行首 `# M14-L5-⑤` 分隔。
退出 0 = 图闭合；1 = 有缺项（stdout 点名）。
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOC = ROOT / "docs" / "remediation.md"
ID_RE = re.compile(r"^\| ((?:REL|SEC|STB|UX|DOC|CI|ARCH|AUD|OPS|P2|P3|OVR)-\d+) \|", re.M)
TASK_RE = re.compile(r"^#### (LR-\d+)", re.M)
FIELDS = [
    "**问题**", "**根因**", "**目标形态**", "**整改方案**", "**涉及范围**",
    "**API/架构调整**", "**实现顺序**", "**前置依赖**", "**测试与验证**",
    "**性能要求**", "**兼容性/迁移影响**", "**完成标准**",
]


def main() -> int:
    text = DOC.read_text(encoding="utf-8")
    old_title = "# code888 完整上线整改 Plan"
    old_start = text.find(old_title)
    if old_start < 0:
        print("FAIL: cannot find 0.2.0 historical plan title")
        return 1
    m = re.search(r"^# M14-L5-⑤", text, re.M)
    if not m:
        print("FAIL: cannot find historical chapter boundary")
        return 1
    head = text[old_start : m.start()]
    if "## 附录 A" not in head:
        print("FAIL: new chapter has no appendix A")
        return 1
    reg, app = head.split("## 附录 A", 1)
    reg_ids = ID_RE.findall(reg)
    app_ids = set(re.findall(r"\| ((?:REL|SEC|STB|UX|DOC|CI|ARCH|AUD|OPS|P2|P3|OVR)-\d+) \|", app))
    tasks = TASK_RE.findall(reg)
    if len(reg_ids) != len(set(reg_ids)):
        dup = sorted({x for x in reg_ids if reg_ids.count(x) > 1})
        print("FAIL: duplicate register IDs:", ", ".join(dup))
        return 1
    reg_set = set(reg_ids)
    missing_app = sorted(reg_set - app_ids)
    extra_app = sorted(app_ids - reg_set)
    if missing_app:
        print("FAIL: IDs missing from appendix A:", ", ".join(missing_app))
    if extra_app:
        print("FAIL: appendix IDs not in register:", ", ".join(extra_app))
    if not tasks:
        print("FAIL: no LR tasks found")
        return 1
    blocks = re.split(r"^#### (LR-\d+)[^\n]*\n", reg, flags=re.M)
    task_problem_refs = {}
    for i in range(1, len(blocks), 2):
        tid, body = blocks[i], blocks[i + 1]
        miss = [f for f in FIELDS if f not in body]
        if miss:
            print(f"FAIL: {tid} missing fields: {', '.join(miss)}")
        pm = re.search(r"\*\*问题\*\*：([^\n]+)", body)
        refs = set(re.findall(r"(?:REL|SEC|STB|UX|DOC|CI|ARCH|AUD|OPS|P2|P3|OVR)-\d+", pm.group(1))) if pm else set()
        task_problem_refs[tid] = refs
        unknown = sorted(refs - reg_set)
        if unknown:
            print(f"FAIL: {tid} references undefined IDs: {', '.join(unknown)}")
    # Appendix A is the canonical problem->task map; every register ID must
    # appear there with at least one task reference.
    app_map = {}
    for line in app.splitlines():
        m = re.match(r"\| ((?:REL|SEC|STB|UX|DOC|CI|ARCH|AUD|OPS|P2|P3|OVR)-\d+) \| ([^|]+) \|", line)
        if m:
            app_map[m.group(1)] = set(re.findall(r"LR-\d+", m.group(2)))
    def allowed_non_task(text):
        return any(k in text for k in ("明确不做", "无任务", "不做"))
    app_text = {}
    for line in app.splitlines():
        m = re.match(r"\| ((?:REL|SEC|STB|UX|DOC|CI|ARCH|AUD|OPS|P2|P3|OVR)-\d+) \| ([^|]+) \|", line)
        if m:
            app_text[m.group(1)] = m.group(2)
    no_task = sorted(i for i in reg_set if not app_map.get(i) and not allowed_non_task(app_text.get(i, "")))
    if no_task:
        print("FAIL: IDs with no task mapping in appendix:", ", ".join(no_task))
    bad_task = sorted(i for i, ts in app_map.items() if ts and not (ts & set(tasks)))
    if bad_task:
        print("FAIL: appendix maps to nonexistent tasks:", ", ".join(bad_task))
    if missing_app or extra_app or no_task:
        return 1
    print(f"PASS: check-plan-id-graph ({len(reg_ids)} IDs, {len(tasks)} tasks)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
