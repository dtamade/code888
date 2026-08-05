# M12 S6 取消实现计划

> 依据 `2026-08-05-server-cancel-design.md`

## Task 1 — RED
- test_agent +3（未知 session -32602 / cancel 后 state Cancelled / 幂等双 cancel）

## Task 2 — GREEN
- Handle 加 `code888/turn/cancel` 分支；state/get 加 `state` 字段
- 门测绿

## Task 3 — Mutation
- 去 cancel 分支 → 红；恢复

## Task 4 — 文档 + 全量 + 提交
- CONTRACT/ROADMAP；全量；提交 `feat(server): turn/cancel + state field (M12 S6)`
