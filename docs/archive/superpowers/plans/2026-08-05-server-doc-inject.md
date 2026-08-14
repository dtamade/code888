# M12 S8 文档注入实现计划

> 依据 `2026-08-05-server-doc-inject-design.md`

## Task 1 — RED
- test_agent +3（注入内容/未打开跳过/空 files）

## Task 2 — GREEN
- turn/run 解析 files（jnkArray → uri 字符串数组）→ 组装注入文本 → RunTurnText；响应加 injected
- 门测绿

## Task 3 — Mutation
- 去组装 → 红；恢复

## Task 4 — 文档 + 全量 + 提交
- CONTRACT/ROADMAP；全量；提交 `feat(server): doc injection into turn (M12 S8)`
