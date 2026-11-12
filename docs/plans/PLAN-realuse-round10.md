# 长期机制第 10 轮（T3.8 截断单源：下沉 shared.textfit）

## 来源（架构债，非真 tmux 新 bug）
`docs/tui/remediation.md` T3.8「截断 helper 单源」长期未落地。R-B13 又
新增两处包装后，实际有 **5 处** `TruncateToWidth(...) + '…'`：
1. `tui.session.view.geom.ClipToWidthEllipsis`（已有 4 条门测，最完整）
2. `tui.session.view.status.SessionViewStatusTruncated`（R-B13 状态行）
3. `tui.statusproc.StatusResolve`（R-B13 同语义面）
4. `tui.scrollback.projection.CapSummary`（工具摘要）
5. `tui.editor.find`（head + 中间省略 + tail，语义不同）

同一算法 5 份表 = objective 的「模块化 / 复用度」直接缺口，且任何
省略号策略调整要改 5 处。

## 四家对照（T3.8 原文 + 本轮复核）
| 仓 | 共享原语层规模 |
|---|---|
| codex `render/line_utils.rs` | 76 行 |
| opencode `util/` 最大 | 193 行 |
| grok-build `render/line_utils.rs` | 503 行 |
| **本仓裁决** | 薄叶几十行、零 IO、零业务依赖；不新建 `tui.text`（避免再造通用文本工具） |

## 落地（R-B17，复用既有单源、零行为回归）
1. **新建 L2 底座薄叶** `src/code888.shared.textfit.pas`：导出
   `TuiEllipsize(const AText: string; AMaxCols: Integer): string`——
   `AMaxCols<=0` → ''；未超宽逐字节原样（零扰动）；超宽
   `TruncateToWidth(AText, AMaxCols-1) + '…'`（结果**显示宽 ≤ AMaxCols**）；
   `AMaxCols<=1` → '…'。算法只调 core `text.width.TruncateToWidth`
   （整字素，CJK/emoji 不撕）。零 IO、零 code888 依赖。
2. `view.geom.ClipToWidthEllipsis` 改**一行薄转发** `TuiEllipsize`
   （历史调用与 4 条门测零改）。
3. `view.status.SessionViewStatusTruncated` 改调 `TuiEllipsize`
   （仅保留动画 7 列预算语义）。
4. `statusproc.StatusResolve` 改调 `TuiEllipsize`（仅保留 7 列预算 +
   动画后缀）。
5. `projection.CapSummary` 改调 `TuiEllipsize`——顺带修正旧实现
   「结果宽 = 上限+1」的小缺陷（现 ≤ 上限），无宽度断言依赖。
6. `editor.find` 的 head+tail 中间省略语义不同，**保留**（登记）。
7. 新单元登记 `docs/module-registry.md` + allowlist 6 条边
   （shared.textfit→core 2 条 + 4 个消费者）。

## 失败优先 / 门证
- T3.8 门测在 `test_review_fixes.TestEllipsisWidth` 原有 4 条 ASCII 断言上
  新增 **CJK 合法 UTF-8 + 显示宽 ≤ 预算**、**ZWJ emoji 宽 ≤ 预算 + 合法
  UTF-8**、**负宽空串**；直驱 `TuiEllipsize`（同时经薄转发覆盖旧名）。
- `test_review_fixes` **11/0**；`test_app` 41/0、`test_scrollback` 49/0、
  `test_session` 254/0、`test_statusproc` 27/0、`test_tree` 29/0（全部受影响
  面零回归）。
- `check-modules` PASS：edges=3229 registered=3229 unregistered=0 dead=0
  （含新单元分层 L1 与 6 条新边）。
- **真 tmux 80×24**（`ru17-narrow.py`）：状态栏 `root=/home/…/go…` 经
  `TuiEllipsize` 截断正确（宽 ≤ 预算、省略标记可见）；WriteFile 内容仍
  全显（R-B14 不回退）。

## 观察项（登记不摊）
- `tui.editor.find` 的 head/tail 中间省略：语义不同，不并入
  `TuiEllipsize`；若未来需要统一「中间省略」，另开专项。
- 省略号策略若改（如 `...` vs `…`、宽字符省略号），现在只改
  `shared.textfit` 一处 + 门测。

## 纪律
不改裁决、不改阈、不放宽断言、零公网、`v0.1.0` tag 不动。
