# M12 S2 stdio 传输 + JSON-RPC 消息循环设计

> 2026-08-05 · S1 消息层之上加传输与循环（D24 stdio 必达路径）

## 1. 三仓对照

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| codex | agent SDK stdio 读循环 + handler 分发 | 单连接读循环 | — |
| opencode | server 传输层与 LSP handler 分离 | **传输抽象**：循环零 LSP 语义，handler 全权 | 语义进循环 |
| grok | — | — | — |

**落定**：
- `code888.server.transport`：`TJsonRpcIo`（ReadFn/WriteFn 函数指针 record，测试注入内存、产品注入 `platform_console_*`）+ `TJsonRpcHandler = procedure(const AMsg; var AResponse; var AHasResponse; var AStop)`
- `RunJsonRpcLoop(io, handler)`：读帧 → decode → request/notification 调 handler → 有响应写回；decode 失败 → 尽力取 id 回 **-32700**；坏帧/EOF → 停止；handler 设 AStop → 停止。loop 零 LSP 语义。
- 最小 LSP handler（cli 接线用，S3 扩展）：`initialize` → `{capabilities:{}}`；`shutdown` → 响应 null + AStop；`exit` → AStop；未知 → **-32601**
- cli：`server lsp` 无传输旗标 → usage **1**；`--stdio` → 真实循环（阻塞，cli 测试不进入）

## 2. 验证

- 门测（内存 IO 注入）：请求 roundtrip、通知无响应、handler 无响应 → -32601、坏 JSON → -32700、坏帧停止、AStop 停止、多请求顺序
- phase1 +1：`server lsp`（无旗标）→ 1
- mutation：去 decode 失败响应 → 测试红；去 handler 无响应兜底 → 红

## 3. 文件

- `src/code888.server.transport.pas`；cli `ccServerLsp` 接线
- `tests/server/test_transport.lpr`；Makefile 复用 test-server（两 lpr）
- 文档：CONTRACT §1.5、ROADMAP

## 4. 不做

- session 池/ServerCommand 翻译（S3）、daemon/socket、LSP textDocument/*（S4+）
