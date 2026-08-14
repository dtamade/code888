# M12 S9 磁盘读取实现计划

> 依据 `2026-08-05-server-file-read-design.md`

## Task 1 — RED
- test_agent +3（磁盘注入/越界跳过/不存在跳过）+ 临时目录 fixture

## Task 2 — GREEN
- 解析 file:// → 路径；文档表 miss → root 前缀校验 → ReadFileText → 组装
- 门测绿

## Task 3 — Mutation
- 去磁盘回退 → 红；恢复

## Task 4 — 文档 + 全量 + 提交
- CONTRACT/ROADMAP；全量；提交 `feat(server): file disk fallback in turn (M12 S9)`
