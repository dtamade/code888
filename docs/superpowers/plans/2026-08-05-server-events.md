# M12 S4 事件推送实现计划

> 依据 `2026-08-05-server-events-design.md`

## Task 1 — RED
- test_agent +3（事件帧首帧/字段/顺序）；GNotifyServer 全局声明

## Task 2 — GREEN
- agent 单元：构造 AWriteFn、EmitEvent、AgentHookCallback、GAgentNotifier、CreateOrGet 注册 6 类型 hooks
- 门测绿

## Task 3 — Mutation
- EmitEvent 去写 → 红；恢复

## Task 4 — 文档 + 全量 + 端到端 + 提交
- CONTRACT/ROADMAP；全量；printf 帧验证；提交 `feat(server): push code888/event notifications via hooks (M12 S4)`
