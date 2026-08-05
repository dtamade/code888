# M12 S1 JSON-RPC 消息层实现计划

> 依据 `2026-08-05-server-jsonrpc-design.md`

## Task 1 — RED
- `tests/server/test_rpc.lpr` 门测：编解码 roundtrip 4 种；严格性拒绝 7 组；帧 roundtrip（分片/多帧/坏头/超长）
- Makefile `test-server` 目标

## Task 2 — GREEN
- `code888.server.rpc.pas`：类型 + Encode/Decode + 帧（增量 buffer feed）
- 门测绿

## Task 3 — Mutation
- decoder 放行缺 jsonrpc 字段 → 测试红；帧上限移除 → 红；恢复

## Task 4 — 文档 + 全量 + 提交
- CONTRACT/ROADMAP；全量 `make test`；提交 `feat(server): json-rpc 2.0 message layer (M12 S1)`
