# M12 S5 工具装配实现计划

> 依据 `2026-08-05-server-tools-design.md`

## Task 1 — RED
- test_agent +2（工具事件链路 / 纯对话不受影响）+ 两步脚本替身

## Task 2 — GREEN
- agent：FToolsEnabled、FProviderOverride、SetToolsEnabled/SetProviderOverride、CreateOrGet 应用装配
- 门测绿

## Task 3 — Mutation
- SetToolsEnabled 失效 → 红；恢复

## Task 4 — 文档 + 全量 + 端到端 + 提交
- CONTRACT/ROADMAP；全量；提交 `feat(server): tool wiring + tool events (M12 S5)`
