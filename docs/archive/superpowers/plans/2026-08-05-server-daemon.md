# M12 S11 daemon 实现计划

> 依据 `2026-08-05-server-daemon-design.md`

## Task 1 — RED
- test_daemon.lpr +3（create/turn 响应、事件推送、重连复用）+ 线程跑 daemon

## Task 2 — GREEN
- daemon 单元：Accept 循环 + ITcpStream 适配 + 每连接 AgentServer
- cli 接线；门测绿

## Task 3 — Mutation
- 去 Accept 循环 → 红；恢复

## Task 4 — 文档 + 全量 + 提交
- CONTRACT/ROADMAP；全量；提交 `feat(server): TCP daemon (M12 S11)`
