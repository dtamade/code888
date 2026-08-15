# handover.md — code888 交接摘要

> ⓘ **非进度权威**：状态以 [`plans/ROADMAP.md`](plans/ROADMAP.md) §1.3 / §8 为准，本文件可能滞后。
> 下一会话从这里继续。本文件只回答「现在在哪、最近做了什么、下一步做什么、有什么坑」。

## 1. 现在在哪

- **代码骨架 P1+P2 已竖切打通**：protocol → session → provider（含多轮 tool 原生 wire）→ runtime → cli 全链可跑
- **模块状态**：M1–M7、M9、M10、M12 DONE（M12 后置刀四件 2026-08-15 收口；**M10 外部执行器落地 2026-08-15**——CONTRACT §3.2 PREVIEW→落地，`code888.hooks.executor`，门测 6 项 EXEC-*）；M8 runtime 增量（S11-S16 全 DONE + 四刀收口 2026-08-14）；M11 cli 增量（限定，收口点 DONE 2026-08-14）；**M13 tui DONE（收口判定 2026-08-15）**（33 套件全绿 + 真 TTY 冒烟 28 轮；佐证 tui/TREE.md §3.3、CLOSEOUT-M13.md）
- **测试**：`make test` 全绿 — **33 套件（13 门测目标）**；数字唯一记录在 ROADMAP §8，此处不复制明细
- **文档体系已立**：`AGENTS.md` / design-conventions / ROADMAP / 14 模块 README（含 CONTRACT）+ ARCHITECTURE（4 张 Mermaid 架构图）/ testing.md / glossary / user-guide

## 2. 最近做了什么（本阶段）

- 文档批次：模块 README 状态行统一 + `docs/architecture/overview.md` 反哺 + `docs/glossary.md` + `docs/user-guide.md` + ROADMAP 状态更新
- 架构图 4 张：runtime 状态机 / server 并发 / session 持久化 / provider 适配（各模块 `ARCHITECTURE.md`）
- `docs/testing.md`：测试方法 + 指向 ROADMAP §8（计数权威）
- Makefile：`docs-check` 目标（Markdown 引链检查）
- 反哺 core：`text.utils` / `toml.builder` / `tui.color` 新 facade（nextpas.core 仓内，已提交）
- 功能侧：tools 审批流程 S10、server 非阻塞控制面 S14 等（见 git log）

## 3. 下一刀

**以 ROADMAP §4 为准**：当前无 NEXT 模块（M13 tui 已收口 2026-08-15，不再列为候选）→ 增量队列。

```text
剩余增量队列（详见 ROADMAP §4；M8 四刀 / M11 收口点 / M10 S1-S5+外部执行器 / M5 首刀+更深语义 / M12 后置刀 / M13 tui 收口均已收口）：
1. M5 git —— **整模块 DONE（更深语义 2026-08-15 收口：DiffEx 参数化 + Blame）**
2. M11 cli —— 增量（限定）收尾
```

## 4. 环境与约定

- 实现底座 **只** `nextpas.core.*`（`~/projects/nextPas/core/src`），**禁止 FPC RTL**
- 关键设计对照 `~/projects/codex` · `~/projects/opencode` · `~/projects/grok-build` 择优
- 测试只 `nextpas.core.test`；基准 `nextpas.core.bench`
- 提交 `feat(<module>): …`；完成模块后更新 ROADMAP §1.3

## 5. 坑与未决

- **M5 git 已收口**：Diff/Log 首刀（core merge `5f41c2e7c`，21 门测绿）+ 更深语义（DiffEx 参数化 / Blame，core merge `49c82282b` + `51b489a72`，23 门测绿，bench 含 git 用例与阈值）
- `asPausedWorkspace` 状态枚举占位，未接线（workspace 突变协作恢复，将来）
- 文档引链：改文件名/标题后跑 `make docs-check`
- 三个对照仓只读参考，**不** `uses`
