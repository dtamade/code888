# handover.md — code888 交接摘要

> ⓘ **非进度权威**：状态以 [`plans/ROADMAP.md`](plans/ROADMAP.md) §1.3 / §8 为准，本文件可能滞后。
> 下一会话从这里继续。本文件只回答「现在在哪、最近做了什么、下一步做什么、有什么坑」。

## 1. 现在在哪

- **代码骨架 P1+P2 已竖切打通**：protocol → session → provider（含多轮 tool 原生 wire）→ runtime → cli 全链可跑
- **模块状态**：M1–M13 全线 DONE（M4 深化刀41-43 2026-08-20 门测85；M5 整模块 DONE 2026-08-15 DiffEx+Blame；M8 四刀收口 2026-08-14；M9 S1-S6 env overlay+GetOrigin 2026-08-15；M10 S1-S5+外部执行器落地 2026-08-15 CONTRACT §3.2 PREVIEW→落地 `code888.hooks.executor` 6 项 EXEC-*；M11 DONE 2026-08-15；M12 后置刀四件 2026-08-15 + **server superset 行 DONE（2026-08-31 S16：`TSupersetRow/TChildSummary` + 80ch/单游标 `?cursor=base64(lastActiveAt+id)&limit=64`，`CODE888_SERVER_LIST_LIMIT=64`）**；M13 tui DONE 收口判定 2026-08-15 + 后续深化刀24-88及41轮精耕至2026-08-31（增 K173-K189 warn 梯段收敛 73/73）+ **fix 半块 fail-closed（2026-08-31 `7b3583f`）** + **docs 同步（2026-08-31 `6d63ae9` tui focused-gate 56→73 / `17b7751` 头注 56→57 / `4d44070` handover+57收口 / `438c068` 补遗同步 / `ba8a770` EGitError 单参对齐）**，佐证 tui/TREE.md §3.3、CLOSEOUT-M13.md，详见 ROADMAP §1.3/§8；当前无 NEXT）
- **测试**：`make test` 120+ 及 `make test-tui` 40+ 全绿（server superset 4+2 新用例含 80ch UTF-8 截断/子计数/TokenSummary 紧凑/single-cursor 等价，2026-08-31；theme 73/73 全绿 K180-K189；fix 半块 fail-closed 2026-08-31 `7b3583f`；tui focused-gate 56→73 同步 2026-08-31 `6d63ae9` + 头注 56→57 `17b7751` + `4d44070` 57收口 + `438c068` 补遗同步）；套件/条目数以 ROADMAP §8 为唯一权威，此处不复制（见 ROADMAP §8）
- **测试（2026-09-10 实测更新）**：`make test` 42 套件 / 1324 条目全绿（B131–B144 门测卫生轮：全量日志零 `tests/*.lpr` 诊断；此轮前清过一次坏编译缓存，系已知 FPC 内部崩溃）+ `bench-check` 双轨 PASS + `docs-check` + `check-modules` 92 单元全绿
- **文档体系已立**：`AGENTS.md` / design-conventions / ROADMAP / 14 模块 README（含 CONTRACT）+ ARCHITECTURE（4 张 Mermaid 架构图）/ testing.md / glossary / user-guide

## 2. 最近做了什么（本阶段）

- 文档批次：模块 README 状态行统一 + `docs/architecture/overview.md` 反哺 + `docs/glossary.md` + `docs/user-guide.md` + ROADMAP 状态更新
- 架构图 4 张：runtime 状态机 / server 并发 / session 持久化 / provider 适配（各模块 `ARCHITECTURE.md`）
- `docs/testing.md`：测试方法 + 指向 ROADMAP §8（计数权威）
- Makefile：`docs-check` 目标（Markdown 引链检查）
- 反哺 core：`text.utils` / `toml.builder` / `tui.color` 新 facade（nextpas.core 仓内，已提交）
- 功能侧：tools 审批流程 S10、server 非阻塞控制面 S14 等（见 git log）

## 3. 下一刀

**以 ROADMAP §1.3 / §4 为准**：当前无 NEXT 模块（M13 tui 已收口 2026-08-15，不再列为候选）；增量队列已清空（M8 四刀 / M11 cli / M10 S4-S5+外部执行器 / M5 首刀+更深语义 / M12 后置刀 / M13 tui / D29 OS sandbox / M7×D19 恢复语义闭环均已收口 2026-08-14~16 + 后续41轮精耕至2026-08-31 K173-K189 warn 梯段 73/73，见 ROADMAP §4 / §8，不再列出）→ 无下一刀待开工，详见 ROADMAP §1.3 / §8。

```text
增量队列已清空（见 ROADMAP §4 / §8）：
- M5 git 整模块 DONE（更深语义 DiffEx 参数化 + Blame 2026-08-15）
- M11 cli DONE（2026-08-15 分发核对无桩 + 文档对齐）
- D29 OS sandbox 已实现（2026-08-16）+ M7×D19 恢复语义闭环七刀全收口（2026-08-16）+ 41轮精耕至2026-08-31 K173-K189
```

## 4. 环境与约定

- 实现底座 **只** `nextpas.core.*`（`~/projects/nextPas/core/src`），**禁止 FPC RTL**
- 关键设计对照 `~/projects/codex` · `~/projects/opencode` · `~/projects/grok-build` 择优
- 测试只 `nextpas.core.test`；基准 `nextpas.core.bench`
- 提交 `feat(<module>): …`；完成模块后更新 ROADMAP §1.3

## 5. 坑与未决

- **M5 git 已收口**：Diff/Log 首刀（core merge `5f41c2e7c`，21 门测绿）+ 更深语义（DiffEx 参数化 / Blame，core merge `49c82282b` + `51b489a72`，23 门测绿，bench 含 git 用例与阈值）
- `asPausedWorkspace` 状态枚举占位，未接线（workspace 突变协作恢复，将来）
- `MakeWorktreeProgressEvent` 失联：worktree CONTRACT（`docs/workspace/worktree/CONTRACT.md` §发射路径）要求父层消费 LogEvent 后经此发射，但全仓零调用（B150 普查浮出）；接线属产品变更，待立项
- 文档引链：改文件名/标题后跑 `make docs-check`
- 三个对照仓只读参考，**不** `uses`
