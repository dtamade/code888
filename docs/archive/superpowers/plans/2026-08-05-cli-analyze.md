# M11 cli analyze 真跑实现计划

> 2026-08-05 · 依据 `2026-08-05-cli-analyze-design.md`

## Task 1 — RED
- TestCliExits：`analyze foo → 2` 改 `→ 0`（行为变更断言）
- +2 新测试（analyze 跑通消息落盘 / 无参数 usage 1）
- 现有实现 exit 2 → 新断言红

## Task 2 — GREEN
- ccAnalyze 分支实现（OpenOrCreateSession + 注册表/fake + RunTurnText + 打印）
- `make test-phase1` 绿

## Task 3 — Mutation
- 删 RunTurnText 调用 → 消息落盘测试红
- 恢复

## Task 4 — 文档 + 全量 + 提交
- `docs/cli/CONTRACT.md`（analyze 语义）、ROADMAP changelog
- 全量 `make test`；`git diff --check`
- 提交 `feat(cli): run analyze turn end-to-end (M11)`
