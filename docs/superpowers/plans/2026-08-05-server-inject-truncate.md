# M12 S10 注入截断实现计划

> 依据 `2026-08-05-server-inject-truncate-design.md`

## Task 1 — RED
- test_agent +2（大文件截断 / 总预算）

## Task 2 — GREEN
- 组装点统一截断（单文件 32KB + 标记）；总预算 128KB 超限跳过
- 门测绿

## Task 3 — Mutation
- 去截断 → 红；恢复

## Task 4 — 文档 + 全量 + 提交
- CONTRACT/ROADMAP；全量；提交 `feat(server): injection truncation (M12 S10)`
