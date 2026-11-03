#!/usr/bin/env python3
"""check-editor-structure.py — T3.1 编辑态机拆分结构门。

判据（单源，改口径先改这里与 docs/tui/remediation.md T3.1 卡）：
  1. 每个编辑态机单元物理行数 ≤ 800；
  2. 每个类「常规方法」≤ 40：排除 constructor/destructor 与继承链钩子
     （AfterOpen/AfterClose/AfterEdit/OnBaselineReset/AddMemoryBytes）；
  3. 字段单一所有者：同一字段名不得同时声明在两个单元/类里。

正控 = 仓库内拆分后的真实单元；负控 = --self-test 生成 801 行与 41 方法
两个合成单元，两者都必须被判红。退出码 0 = 全绿。
"""

from __future__ import annotations

import argparse
import re
import shutil
import sys
import tempfile
from pathlib import Path

MAX_LINES = 800
MAX_METHODS = 40
HOOKS = {
    "AfterOpen",
    "AfterClose",
    "AfterEdit",
    "OnBaselineReset",
    "AddMemoryBytes",
}

UNITS = [
    "src/code888.tui.editor.document.pas",
    "src/code888.tui.editor.wrap.pas",
    "src/code888.tui.editor.view.pas",
    "src/code888.tui.editor.command.pas",
    "src/code888.tui.editor.mouse.pas",
    "src/code888.tui.editor.pair.pas",
    "src/code888.tui.editor.decor.pas",
    "src/code888.tui.editor.pas",
]

CLASS_RE = re.compile(r"^\s*(\w+)\s*=\s*class\b", re.IGNORECASE)
CLASS_END_RE = re.compile(r"^\s{0,4}end;", re.IGNORECASE)
METHOD_RE = re.compile(
    r"^\s*(function|procedure|constructor|destructor)\s+(\w+)", re.IGNORECASE
)
FIELD_RE = re.compile(r"^\s{4}(F\w+(?:\s*,\s*F\w+)*)\s*:", re.IGNORECASE)


def scan_unit(path: Path) -> tuple[list[str], dict[str, int]]:
    """返回 (违规行, {类名: 常规方法数})。"""
    lines = path.read_text(encoding="utf-8").splitlines()
    problems: list[str] = []
    if len(lines) > MAX_LINES:
        problems.append(
            f"{path}: {len(lines)} 行 > {MAX_LINES}"
        )
    classes: dict[str, int] = {}
    for i, line in enumerate(lines):
        m = CLASS_RE.match(line)
        if not m:
            continue
        cls = m.group(1)
        count = 0
        j = i + 1
        while j < len(lines) and not CLASS_END_RE.match(lines[j]):
            mm = METHOD_RE.match(lines[j])
            if mm:
                kind, name = mm.group(1).lower(), mm.group(2)
                if kind not in ("constructor", "destructor") and name not in HOOKS:
                    count += 1
            j += 1
        classes[cls] = count
        if count > MAX_METHODS:
            problems.append(
                f"{path}:{cls}: {count} 个常规方法 > {MAX_METHODS}"
            )
    return problems, classes


def scan_fields(path: Path) -> dict[str, list[str]]:
    """返回 {字段名: [类名, ...]}（只收集类声明的字段）。"""
    lines = path.read_text(encoding="utf-8").splitlines()
    out: dict[str, list[str]] = {}
    for i, line in enumerate(lines):
        m = CLASS_RE.match(line)
        if not m:
            continue
        cls = m.group(1)
        j = i + 1
        while j < len(lines) and not CLASS_END_RE.match(lines[j]):
            fm = FIELD_RE.match(lines[j])
            if fm:
                for name in re.split(r"\s*,\s*", fm.group(1)):
                    out.setdefault(name, []).append(cls)
            j += 1
    return out


def check(paths: list[Path]) -> list[str]:
    problems: list[str] = []
    owners: dict[str, list[str]] = {}
    for path in paths:
        if not path.is_file():
            problems.append(f"{path}: 缺失")
            continue
        unit_problems, _ = scan_unit(path)
        problems.extend(unit_problems)
        for name, classes in scan_fields(path).items():
            owners.setdefault(name, []).extend(
                f"{path.name}:{cls}" for cls in classes
            )
    for name, places in sorted(owners.items()):
        if len(places) > 1:
            problems.append(
                f"字段 {name} 多所有者: {', '.join(places)}"
            )
    return problems


def self_test() -> int:
    repo = Path(__file__).resolve().parent.parent
    scratch = Path(tempfile.mkdtemp(prefix="editor-structure-", dir=repo / "build"))
    try:
        neg_lines = scratch / "neg_lines.pas"
        neg_lines.write_text(
            "unit neg_lines;\ninterface\nimplementation\n"
            + ("{ filler }\n" * (MAX_LINES + 1))
            + "end.\n",
            encoding="utf-8",
        )
        neg_methods = scratch / "neg_methods.pas"
        body = "".join(f"    procedure M{i};\n" for i in range(MAX_METHODS + 1))
        neg_methods.write_text(
            "unit neg_methods;\ninterface\ntype\n  TBad = class\n"
            + body
            + "  end;\nimplementation\nend.\n",
            encoding="utf-8",
        )

        line_problems = check([neg_lines])
        method_problems = check([neg_methods])
        failed = False
        if not line_problems:
            print(f"FAIL: {MAX_LINES + 1} 行负控未被判红", file=sys.stderr)
            failed = True
        if not method_problems:
            print(f"FAIL: {MAX_METHODS + 1} 方法负控未被判红", file=sys.stderr)
            failed = True
        if failed:
            return 1
        print(
            f"PASS: 负控生效（{MAX_LINES + 1} 行 / {MAX_METHODS + 1} 方法均判红）"
        )
        return 0
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="跑 801 行 / 41 方法负控后，再检查仓库真实单元",
    )
    args = parser.parse_args()

    repo = Path(__file__).resolve().parent.parent
    paths = [repo / u for u in UNITS]
    problems = check(paths)
    if problems:
        for p in problems:
            print(f"FAIL: {p}", file=sys.stderr)
        return 1
    status = "PASS"
    if args.self_test:
        rc = self_test()
        if rc != 0:
            return rc
        status = "PASS: 负控生效"
    print(
        f"{status}: {len(paths)} 个编辑态机单元 ≤{MAX_LINES} 行 / "
        f"类 ≤{MAX_METHODS} 常规方法 / 字段单一所有者"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
