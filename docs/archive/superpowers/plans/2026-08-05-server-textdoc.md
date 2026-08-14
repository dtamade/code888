# M12 S7 文档注册表实现计划

> 依据 `2026-08-05-server-textdoc-design.md`

## Task 1 — RED
- test_agent +4（capabilities / didOpen+list / didChange+didClose / 坏 uri 忽略）

## Task 2 — GREEN
- agent：FOpenDocs 表 + 通知分支三方法 + capabilities + code888/documents
- 门测绿

## Task 3 — Mutation
- 去 didOpen 注册 → 红；恢复

## Task 4 — 文档 + 全量 + 提交
- CONTRACT/ROADMAP；全量；提交 `feat(server): LSP textDocument registry (M12 S7)`
