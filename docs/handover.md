# handover.md — code888 交接单

> 下一会话从这里继续。进度权威是 [`plans/ROADMAP.md`](plans/ROADMAP.md)；本文件只回答
> 「现在在哪、最近做了什么、下一步做什么、有什么坑」。

## 1. 现在在哪

- **代码骨架 P1+P2 已竖切打通**：protocol → session → provider（含多轮 tool 原生 wire）→ runtime → cli 全链可跑
- **模块状态**：M1–M7、M9、M12 DONE；M8 runtime 增量 S11-S16、M10 hooks S1-S3、M11 cli、M13 tui S1 已实现
- **测试**：`make test` 全绿 — **16 二进制 / 511 项**（protocol 50 · session 36 · provider 60 · permission 60 · git 19 · workspace 50 · worktree 49 · tools 38 · hooks 19 · config 17 · tui_theme 6 · rpc 9 · transport 7 · agent 29 · daemon 7 · phase1 55）
- **文档体系已立**：`AGENTS.md` / design-conventions / ROADMAP / 14 模块 README（含 CONTRACT）+ ARCHITECTURE（4 张 Mermaid 架构图）/ testing.md / glossary / user-guide

## 2. 最近做了什么（本阶段）

- 文档批次：模块 README 状态行统一 + `docs/architecture/overview.md` 反哺 + `docs/glossary.md` + `docs/user-guide.md` + ROADMAP 状态更新
- 架构图 4 张：runtime 状态机 / server 并发 / session 持久化 / provider 适配（各模块 `ARCHITECTURE.md`）
- `docs/testing.md`：测试体系清单（511 项对照表）
- Makefile：`docs-check` 目标（Markdown 引链检查）
- 反哺 core：`text.utils` / `toml.builder` / `tui.color` 新 facade（nextpas.core 仓内，已提交）
- 功能侧：tools 审批流程 S10、server 非阻塞控制面 S14 等（见 git log）

## 3. 下一刀

**ROADMAP §4 推荐：M13 tui（主题切片已 S1，产品面 QUEUED）或 M11 cli 深化。**

```text
关键路径：core.git 补 diff/revwalk facade → 收口 M5 的 Diff/Log 占位桩
M13 前置：core.tui gap（docs/plans/core-tui-gap.md）
```

## 4. 环境与约定

- 实现底座 **只** `nextpas.core.*`（`~/projects/nextPas/core/src`），**禁止 FPC RTL**
- 关键设计对照 `~/projects/codex` · `~/projects/opencode` · `~/projects/grok-build` 择优
- 测试只 `nextpas.core.test`；基准 `nextpas.core.bench`
- 提交 `feat(<module>): …`；完成模块后更新 ROADMAP §1.3

## 5. 坑与未决

- **M5 git 未标 DONE**：Diff / 多提交 Log 是占位桩，等 core.git 补 facade
- `asPausedWorkspace` 状态枚举占位，未接线（workspace 突变协作恢复，将来）
- 文档引链：改文件名/标题后跑 `make docs-check`
- 三个对照仓只读参考，**不** `uses`
