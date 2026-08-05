# M12 S3 session 池实现计划

> 依据 `2026-08-05-server-agent-design.md`

## Task 1 — RED
- transport 签名加 AUserData（测试 handler 同步）
- `tests/server/test_agent.lpr` 7 组；Makefile +1

## Task 2 — GREEN
- `code888.server.agent.pas`（TAgentServer 池 + Handle 翻译 + AgentHandlerProc）
- cli 换 handler；门测绿

## Task 3 — Mutation
- 去 create 自动 id → 红；去 sessionId 校验 → 红；恢复

## Task 4 — 文档 + 全量 + 提交
- CONTRACT/ROADMAP；全量；提交 `feat(server): session pool + code888/* commands (M12 S3)`
