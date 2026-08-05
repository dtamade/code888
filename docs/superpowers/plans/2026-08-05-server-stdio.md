# M12 S2 stdio 传输实现计划

> 依据 `2026-08-05-server-stdio-design.md`

## Task 1 — RED
- `tests/server/test_transport.lpr`：内存 IO 驱动 RunJsonRpcLoop 6 组
- Makefile：test-server 编译两 lpr
- phase1 +1：`server lsp` 无旗标 → 1

## Task 2 — GREEN
- `code888.server.transport.pas`（TJsonRpcIo/Handler/RunJsonRpcLoop）+ cli 接线（--stdio → console io + 最小 LSP handler；无旗标 → 1）
- 门测绿

## Task 3 — Mutation
- 去 -32700 响应分支 → 红；去 -32601 兜底 → 红；恢复

## Task 4 — 文档 + 全量 + 提交
- CONTRACT/ROADMAP；全量 `make test`；提交 `feat(server): stdio transport + rpc loop (M12 S2)`
