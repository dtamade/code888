# AUDIT-STATUS — 审计覆盖与残余风险（现行）

> 单源：本页是 code888 审计覆盖与残余风险的现行结论。
> 深度问题清单：[`AUDIT-20261126.md`](./AUDIT-20261126.md)（现行）。
> 结构扫描（历史）：[`AUDIT-FULL.md`](./AUDIT-FULL.md)（328/328 逐文件结构扫过，
> 不等于深度审查）。
> 整改任务：`docs/remediation.md` Launch Readiness `LR-57`/`LR-59`。

## 1. 覆盖

| 口径 | 数值 | 日期 |
|---|---|---|
| 源码单元 | 354 / 228,569 行 | 2026-12-07 |
| 深度审查 | 44 单元 ≈ 13% | 2026-11-26 |
| 未深度审查 | 300 单元 ≈ 87%（TUI 163 单元 / 100,627 行） | 2026-11-26 |
| 结构扫描 | 328 文件（不等同深度） | 2026-11-11 |
| 测试条目 | 4,223（`gen-test-count --check`） | 2026-12-07 |

## 2. 已关闭

- 15 个 high（H6–H15，提交见 `AUDIT-20261126.md`）。
- 2026-11-26 清单中已在当前代码修复的项（如 unknown-tool confirm、`LCount` 初始化），
  以源码/门测为准逐项标记。

## 3. 未关闭（0.2.0 风险接受/待收口）

| 类别 | 数量 | 处置 |
|---|---|---|
| `tui.session` Phase 1 medium | 24 | LR-57/LR-59 逐项修复或书面接受 |
| `tui.session` Phase 1 low | 13 | 同上 |
| 主清单 M3–M42 | 40 | LR-59 逐项对照；high 清零，medium 修复/接受 |
| 主清单 L1–L9 | 9 | 同上 |
| `tui.editor` 批次 medium/low | ~14 | LR-57 增量段 + LR-59 |
| 未深度审查 300 单元 | 300 | 高风险面 100% 基线审查；其余抽样 + 接受（LR-57） |

## 4. 高风险面（0.2.0 必须基线审查）

`src/code888.server.*`、`src/code888.tools.exec/fs/fetch/*`、
`src/code888.session.*`、`src/code888.provider.*`、`src/code888.config.*`、
`src/code888.workspace.permission/git/worktree*`、
`src/code888.runtime.turn/journal/sched.*`、`src/code888.tui.session.editor*`。

## 5. 风险接受

- 接受人：项目所有者（solo maintainer），日期 2026-12-07。
- 范围：未深度审查的 300 单元中，不属于 §4 高风险面的部分；接受方式为
  「高风险面 100% + 其余抽样 + 本页记录」。
- 触发重审：出现 high/安全/数据完整性缺陷，或 0.3 开始远程/多设备 GA。
- 本页由 LR-59 持续更新；任何 open 项必须有 fixed/accepted/deferred 结论。
