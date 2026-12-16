#!/usr/bin/env python3
"""check-editor-structure.py — T3.1/T3.2 编辑态机拆分结构门。

判据（单源，改口径先改这里与 docs/tui/remediation.md T3.1 卡）：
  1. 每个编辑态机单元物理行数 ≤ 800；
  2. 每个类「常规方法」≤ 40：排除 constructor/destructor 与继承链钩子
     （AfterOpen/AfterClose/AfterEdit/OnBaselineReset/AddMemoryBytes）；
  3. 字段单一所有者：同一字段名不得同时声明在两个单元/类里。

正控 = 仓库内真实单元；负控 = --self-test 生成严格 801 行 / 41 方法 /
冻结基线 +1 行 / +1 方法 / 重复字段 五组，全部必须被判红。
退出码 0 = 全绿。

T3.2 L0 补「冻结档」：FROZEN 里的 `session.editor.pas` 用各自只许减的
基线（实测 6397 行 / 229 常规方法），不套 800/40；每搬走一刀就下调基线。
根因：旧门只看 8 个 editor.* 单元，本文件从 2424 涨到 6397 无人看守。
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
    "src/code888.tui.editor.lsp.hover.state.pas",  # T3.2 L1
    "src/code888.tui.editor.lsp.overlay.state.pas",      # T3.2 L2：共享骨架
    "src/code888.tui.editor.lsp.signature.state.pas",   # T3.2 L2：签名模型
    "src/code888.tui.editor.lsp.reference.state.pas",  # T3.2 L3：引用模型
    "src/code888.tui.editor.multi.pas",                  # T5.1：多光标纯状态/计划
    "src/code888.tui.editor.multictl.pas",               # T5.1：批量写回控制器
    "src/code888.tui.editor.fold.pas",                   # T5.2：折叠模型
    "src/code888.tui.editor.foldkeys.pas",               # T5.2：折叠键语义
    "src/code888.tui.editor.buffers.pas",                # T5.3：多缓冲注册/LRU
    "src/code888.tui.editor.ai.patch.pas",               # T7.1：补丁提案集
    "src/code888.tui.editor.ai.queue.pas",               # T7.1/T7.4：多 agent 队列
    "src/code888.tui.editor.diff.semantic.pas",          # T7.4：词级语义 diff
    "src/code888.tui.editor.merge3.pas",                 # T7.4：行级三方合并
    "src/code888.tui.editor.findbar.ui.pas",             # T3.2：查找栏控制器
    "src/code888.tui.editor.completion.ui.pas",          # T3.2：补全弹层绘制/几何
]

# T3.2 L0/L1/L2：遗留页面组合层的冻结基线（只许减）。
# L0 = 6397L/229M；L1 搬 hover → 6338；L2 骨架+signature → 6288；L3 搬 references → 6217。
# 新增子系统单元一律进 UNITS 走 800/40 严格档，不要往这里加。
#
# 2026-12-06 T5.2 复核：session.editor +89 行 / +3 方法（折叠持久化
# FoldHash/FoldRestore/FoldPersist、sticky 覆盖层、gutter 折叠标记列）。
# 纯折叠模型在 editor.fold，键语义在 editor.foldkeys；页控只做接线。
# 基线同步到 6363L/237M，之后继续只许减。此前的 T5.1 复核（6274/234）保留
# 为历史。
#
# 2026-12-06 复核：三个冻结单元自上次定基线后，经 08d46f72（LSP 轮询委派，
# +2 方法）、28959d17（references 键路）、18935304/a8c0d5ed（F5 安全合并）、
# 04cb93f9（非片段插入体）、b377d9a7/cc4118aa（find 旧文坐标裁剪）等已审修复
# 新增必要代码与解释注释。find 的重复解释已合并；其余按实测同步基线。
# 冻结语义不变：从本次实测值起继续只许减，任何上调必须在这里记录理由。
# 2026-12-06 T5.3 复核：session.editor +458 行 / +15 方法（多缓冲接线：
# Open/Close 走注册表、tab 条渲染、Ctrl+Tab/Shift+Tab/Ctrl+Shift+W 键路、
# 脏 tab 二次确认、nav 持久化 buffers/ab、恢复读钩子与逐文件视图态回灌）。
# 纯注册/LRU/视图态在 editor.buffers（严格 800/40 档），逐文件内容/undo/
# caret/scroll/fold 仍由 TEditorFile+decor 持有；页控只做组合与键路。
# 基线同步到 6821L/252M，之后继续只许减。此前 T5.2 复核（6363/237）保留
# 为历史。
# 2026-12-07 T7.1 复核：session.editor +57 行 / +5 方法（多文件补丁接线：
# 每文件 DocVersion 随缓冲保存/恢复、BufferPath/Content/DocVersion/ReadOnly
# 与 FindBuffer 读面；多文件解析/队列/审阅/应用在 ai.patch/ai.queue/ai.review，
# 页控只做缓冲读写与切换）。基线同步到 6878L/257M，之后继续只许减。
# 2026-12-07 T3.2：查找/替换/跳转栏状态所有权下沉 `editor.findbar.ui`
# （模型实例/note/宽度/打开关闭/重搜/提交/全部替换/粘贴/鼠标），页控只留
# 公共门面与系统剪贴板/补全互斥副作用；-222 行 / -1 方法。
# 基线同步到 6656L/256M，之后继续只许减。
# 2026-12-07 T3.2：补全弹层绘制/几何下沉 `editor.completion.ui`（框宽高/
# 可见行/滚动/边框/候选行/滚动条/命中矩形），页面只留候选状态与一个行失效
# 回调；-135 行 / +1 方法（回调）。
# 基线同步到 6521L/257M，之后继续只许减。
# 2026-12-16 T3.2 L8：页头缓存与 12 个 FHead* 投影字段连同重算判据下沉
# `editor.header`（TEditorHeaderCache，含尾注拼接单源 Note）；页面只组装一次
# 输入记录；-39 行 / 0 方法。
# 基线同步到 6482L/257M，之后继续只许减。
# 2026-12-16 T3.2 L9：三类行内叠加 run（查找命中 / 诊断下划线 / 括号配对端）
# 的构建下沉 `editor.runs`（纯函数、输出到调用方缓冲），页面只传一帧快照；
# 顺带删掉 `FFrameHitCurInRow` 投影字段（改为局部返回）。-122 行 / -3 方法。
# 基线同步到 6360L/254M，之后继续只许减。
# 2026-12-16 T3.2 L10：页脚提示决策（含优先级顺序与「文本+宽度」缓存）下沉
# `editor.footer`，`FSaveHint` 世代校验与提示优先级归同一处。-21 行 / 0 方法。
# 基线同步到 6339L/254M，之后继续只许减。
# 至此可分离的状态簇已基本搬完：剩余低耦合候选多为「字段少但职责属页面」
# （按键分派、绘制、状态同步），下移只换文件不减少耦合。后续只在出现新的
# 自持状态簇时继续，不再按行数指标机械拆分。
FROZEN = {
    "src/code888.tui.session.editor.pas": {
        "max_lines": 6339,
        "max_methods": 254,
    },
    # 审计 R999 L0#2：两个 >800 行的纯内核单元此前完全未被结构门覆盖。
    # 它们各自是单一职责决策单源（补全+参数提示 / 查找匹配），拆开会把
    # 一个契约拆两处，故不机械重构，改为纳入冻结档「只许减」止住膨胀。
    "src/code888.tui.editor.complete.pas": {
        "max_lines": 1356,
        "max_methods": 6,
    },
    "src/code888.tui.editor.find.pas": {
        "max_lines": 909,
        "max_methods": 0,
    },
    # 审计 R999 L2#26：最后一个 >800 行却完全未被结构门覆盖的编辑器单元。
    # 它是单一职责的「编辑器语义 ↔ LSP 协议」桥（影子文档/UTF-16 换算/
    # 重放/重启代际），门测含 1MiB 延迟与随机影子对拍；拆开会把一个
    # 有状态协议桥拆两处，故同样纳入冻结档「只许减」。
    "src/code888.tui.lsp.bridge.pas": {
        "max_lines": 824,
        "max_methods": 22,
    },
    # LR-53 TUI 结构棘轮：所有 >800 行的 TUI 单元必须被结构门覆盖。
    # 下列单元是已审的单一职责/页面组合层，暂不机械拆分，纳入冻结档
    # 「只许减」；基线 = 2026-12-07 实测值。新增 >800 单元必须先进 UNITS
    # （800/40 严格档），不得直接加到这里。
    "src/code888.tui.session.pas": {"max_lines": 4847, "max_methods": 409},
    "src/code888.tui.loop.pas": {"max_lines": 4477, "max_methods": 84},
    "src/code888.tui.runtimeport.pas": {"max_lines": 4341, "max_methods": 99},
    "src/code888.tui.app.pas": {"max_lines": 2178, "max_methods": 0},
    "src/code888.tui.session.nodemodal.pas": {"max_lines": 2159, "max_methods": 94},
    "src/code888.tui.loop.services.pas": {"max_lines": 2002, "max_methods": 10},
    "src/code888.tui.session.keyroute.pas": {"max_lines": 1773, "max_methods": 28},
    "src/code888.tui.rowrender.pas": {"max_lines": 1626, "max_methods": 12},
    "src/code888.tui.render.pas": {"max_lines": 1529, "max_methods": 25},
    "src/code888.tui.session.state.pas": {"max_lines": 1465, "max_methods": 0},
    "src/code888.tui.scrollback.projection.pas": {"max_lines": 1427, "max_methods": 0},
    "src/code888.tui.theme.pas": {"max_lines": 1369, "max_methods": 0},
    "src/code888.tui.mermaid.draw.pas": {"max_lines": 1368, "max_methods": 0},
    "src/code888.tui.mermaid.render.pas": {"max_lines": 1354, "max_methods": 0},
    "src/code888.tui.udssnap.pas": {"max_lines": 1315, "max_methods": 5},
    "src/code888.tui.session.input.pas": {"max_lines": 1230, "max_methods": 0},
    "src/code888.tui.tree.pas": {"max_lines": 1085, "max_methods": 0},
    "src/code888.tui.runtimeport.cells.pas": {"max_lines": 1064, "max_methods": 0},
    "src/code888.tui.port.pas": {"max_lines": 1048, "max_methods": 0},
    "src/code888.tui.session.pickerctl.pas": {"max_lines": 992, "max_methods": 38},
    "src/code888.tui.filepane.pas": {"max_lines": 962, "max_methods": 0},
    "src/code888.tui.sessiontree.pas": {"max_lines": 931, "max_methods": 0},
    "src/code888.tui.complete.pas": {"max_lines": 923, "max_methods": 1},
    "src/code888.tui.syntax.pas": {"max_lines": 916, "max_methods": 0},
    "src/code888.tui.session.export.pas": {"max_lines": 913, "max_methods": 0},
    "src/code888.tui.session.pointerctl.pas": {"max_lines": 906, "max_methods": 48},
    "src/code888.tui.statusproc.pas": {"max_lines": 894, "max_methods": 12},
    "src/code888.tui.session.filepane.pas": {"max_lines": 884, "max_methods": 38},
    "src/code888.tui.selection.pas": {"max_lines": 856, "max_methods": 0},
    "src/code888.tui.session.tree.pas": {"max_lines": 832, "max_methods": 32},
    "src/code888.tui.editor.navstate.pas": {"max_lines": 831, "max_methods": 0},
}

# 负控用的冻结档常量（与 FROZEN 同形，便于造 +1 越界样本）
FROZEN_LINES = 120
FROZEN_METHODS = 12

CLASS_RE = re.compile(r"^\s*(\w+)\s*=\s*class\b", re.IGNORECASE)
CLASS_END_RE = re.compile(r"^\s{0,4}end;", re.IGNORECASE)
METHOD_RE = re.compile(
    r"^\s*(function|procedure|constructor|destructor)\s+(\w+)", re.IGNORECASE
)
FIELD_RE = re.compile(r"^\s{4}(F\w+(?:\s*,\s*F\w+)*)\s*:", re.IGNORECASE)


def scan_unit(path: Path, max_lines: int,
              max_methods: int) -> tuple[list[str], dict[str, int]]:
    """返回 (违规行, {类名: 常规方法数})；阈值由调用方按档位给定。"""
    lines = path.read_text(encoding="utf-8").splitlines()
    problems: list[str] = []
    if len(lines) > max_lines:
        problems.append(
            f"{path}: {len(lines)} 行 > {max_lines}"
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
        if count > max_methods:
            problems.append(
                f"{path}:{cls}: {count} 个常规方法 > {max_methods}"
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


def check(paths: list[Path], frozen: dict[Path, dict[str, int]] | None = None
          ) -> list[str]:
    """严格档扫 paths；冻结档按各自基线扫 frozen。
    字段单一所有者只对严格档单元生效——冻结档是跨页面组合层，通用字段名
    （FState/FSession/FTheme 等）在不同类里合法重名；对全量 TUI 套用会制造
    假红。冻结档仍受行数/方法数只许减约束。"""
    problems: list[str] = []
    owners: dict[str, list[str]] = {}
    frozen = frozen or {}
    all_paths = list(paths) + list(frozen.keys())
    for path in all_paths:
        if not path.is_file():
            problems.append(f"{path}: 缺失")
            continue
        if path in frozen:
            cfg = frozen[path]
            unit_problems, _ = scan_unit(
                path, cfg["max_lines"], cfg["max_methods"]
            )
        else:
            unit_problems, _ = scan_unit(path, MAX_LINES, MAX_METHODS)
            for name, classes in scan_fields(path).items():
                owners.setdefault(name, []).extend(
                    f"{path.name}:{cls}" for cls in classes
                )
        problems.extend(unit_problems)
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

        # T3.2 L0 三组新增负控
        neg_frozen_lines = scratch / "neg_frozen_lines.pas"
        neg_frozen_lines.write_text(
            "unit neg_frozen_lines;\nimplementation\n"
            + ("{ filler }\n" * FROZEN_LINES)
            + "end.\n",
            encoding="utf-8",
        )
        fp = check([], {neg_frozen_lines: {
            "max_lines": FROZEN_LINES - 1, "max_methods": 999}})
        if not fp:
            print("FAIL: 冻结基线 +1 行负控未被判红", file=sys.stderr)
            failed = True

        neg_frozen_methods = scratch / "neg_frozen_methods.pas"
        neg_frozen_methods.write_text(
            "unit neg_frozen_methods;\ninterface\ntype\n  TFrozen = class\n"
            + "".join(f"    procedure M{i};\n" for i in range(FROZEN_METHODS + 1))
            + "  end;\nimplementation\nend.\n",
            encoding="utf-8",
        )
        fm = check([], {neg_frozen_methods: {
            "max_lines": 9999, "max_methods": FROZEN_METHODS}})
        if not fm:
            print("FAIL: 冻结基线 +1 方法负控未被判红", file=sys.stderr)
            failed = True

        neg_dup_a = scratch / "neg_dup_a.pas"
        neg_dup_b = scratch / "neg_dup_b.pas"
        for p in (neg_dup_a, neg_dup_b):
            p.write_text(
                "unit " + p.stem + ";\ninterface\ntype\n  TCtl = class\n"
                + "    FSharedThing: Integer;\n  end;\nimplementation\nend.\n",
                encoding="utf-8",
            )
        dup = check([neg_dup_a, neg_dup_b])
        if not any("FSharedThing" in x for x in dup):
            print("FAIL: 字段多所有者负控未被判红", file=sys.stderr)
            failed = True

        if failed:
            return 1
        print(
            "PASS: 负控生效（严格 801 行 / 41 方法、冻结 +1 行 / +1 方法、"
            "字段多所有者，共 5 组均判红）"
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
    frozen = {repo / u: cfg for u, cfg in FROZEN.items()}
    problems = check(paths, frozen)
    # LR-53：覆盖棘轮——任何 >800 行的 TUI 单元都必须进严格档或冻结档。
    # 新增超限单元未登记即红，避免「门只覆盖 27/173」的旧洞复发。
    covered = set(paths) | set(frozen)
    for unit in sorted((repo / "src").glob("code888.tui*.pas")):
        if unit in covered:
            continue
        if len(unit.read_text(encoding="utf-8").splitlines()) > MAX_LINES:
            problems.append(
                f"{unit.name}: >{MAX_LINES} 行未纳入结构门（先加 UNITS 或 FROZEN）"
            )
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
    frozen_desc = ", ".join(
        f"{k.name}={v['max_lines']}L/{v['max_methods']}M" for k, v in frozen.items()
    )
    print(
        f"{status}: {len(paths)} 个严格单元 ≤{MAX_LINES} 行 / "
        f"类 ≤{MAX_METHODS} 常规方法；{len(frozen)} 个冻结单元只许减 "
        f"({frozen_desc})；字段单一所有者"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
