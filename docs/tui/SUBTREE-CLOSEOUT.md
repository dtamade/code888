# 子树三方向收口可追溯记录（S42 统计 / S43 搜索 / S44 对比）

> 本文件只做对应关系索引，不复述规格：规格在 `TREE.md §3.3` 各行，
> 评审原文与处置在 `CLOSEOUT-M13.md`，实现即代码本身。
> 三方向均已落地（TREE §3.3 三行 ✅），本轮工作 = 可追溯性收口 + 门测复核。

## 1. S42 子树统计

- 规格：`TREE.md §3.3`「子树统计」行（`TSubtreeStats` 单遍聚合 +
  `FormatTokensCompact` + 模态脚注）。
- 评审 8 项：`CLOSEOUT-M13.md §3.4` 清零状态 + §3.6（closeout 复核抓出的
  `FormatTokensCompact` 前导零真实缺陷已修复补断言）。
- 门测：`test_tree`（统计断言）+ `test_session`（模态脚注数值断言；
  落地时计数见 TREE 行：test_tree 13 + test_session 50）。

## 2. S43 子树搜索

- 规格：`TREE.md §3.3`「子树搜索」行（`TuiSearchTree` 纯函数：全文匹配面、
  Unicode simple lowercase、连续子串、空查询/ARoot<0 恒 0 命中、原子跳转）。
- 评审 8 项：`CLOSEOUT-M13.md §2.4` 处置结果（§2 首引：6 项直接清零 +
  #4/#8 由主编吸收进实施规格书后清零）+ §2.x 落地小节 8 条逐项定案。
- 门测：`test_tree` + `test_session`（落地时计数见 TREE 行：
  test_tree 17 + test_session 53）。

## 3. S44 对话对比

- 规格：`TREE.md §3.3`「对话对比」行（`TuiDiffSubtree` 纯函数：会话内双根
  rkTool 序列 `(ToolName, Ok)` 精确对比 + 公共前后缀 + LCS DP + >1e6 降级近似
  + 两阶段子模态 picker→result；跨会话对比 = 文档占位）。
- 评审 8 缺口（`subtree-diff-spec` 工作流 `ISSUES` 清单）逐条落点核实
  （2026-09-08，直读源码）：
  1. 入口索引 → `kModalActDiff = 6` 末尾追加（`tui.app.pas:213`），
     `kModalActCount=7`，既有索引零触碰。
  2. 对象选择 → 对比子模态候选根选择器（`FModalDiffCands`/
     `RebuildDiffCandidates`，与 S43 搜索子模态同构）。
  3. 算法口径 → `TuiDiffSubtree`（`tui.tree.pas:664`），两侧 rkTool 块序
     序列 LCS（`TuiDiffItem/TuiDiffStats` 记录数组）。
  4. 结果展示 → 结果记录视图 + 统计行 + `=/−/+ ▸` 步骤行（`session.pas`
     `ModalDiffResSelIndex` 结果选中）。
  5. 边界 → 无失败藏、单根藏；无差异空态 `'no differences'`
    （`session.pas:4486/4519`），空/无差异跳转 no-op。
  6. 对比面 → 仅 rkTool 序列 `(ToolName, Ok)`，与 S43 搜索面刻意区分。
  7. 范围 → 会话内双根；跨会话 = 文档占位（TREE §3.3 行内声明）。
  8. 三仓对照 → TREE 行内对照表（codex TurnDiff / opencode 两段式 picker
     借形 / grok 无对应面 → 差异化定位）。
- 门测：`test_tree` + `test_session`（落地时计数见 TREE 行：
  test_tree 21 + test_session 57，含降级与模态边界用例）。

## 4. 本轮复核（2026-09-08）

- `test_tree` 28/28 全绿（含 S44 `diff degrade`）。
- `test_tui_session` 117/117 全绿（含 S44 模态边界、S39 定位）。
- 结论：三方向行为门测覆盖有效，无评审问题残留；跨会话对比保持文档占位，
  不属本轮范围。
