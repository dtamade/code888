# M12 S1 JSON-RPC 2.0 消息模型 + Content-Length 帧设计

> 2026-08-05 · M12 server 第一刀：D24 stdio 必达路径的地基（消息层）

## 1. 三仓对照

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| codex | agent SDK stdio 传输（LSP 风格 Content-Length 帧） | 帧格式随 LSP 规范 | — |
| opencode | server/stdio 传输 + request id 生命周期 | 增量帧解析（半帧/多帧一次吞） | — |
| grok | — | — | — |

**落定**：`code888.server.rpc` 纯函数消息层（零 IO，门测无外部依赖）：
- `TJsonRpcError`（code/message/data）——规范错误码：-32700 parse · -32600 invalid request · -32601 method not found · -32602 invalid params · -32603 internal
- `TJsonRpcMessage`：Kind(req/notification/result/error) + Id（可空）+ Method + Params/Result/Error
- `EncodeJsonRpcMessage` / `DecodeJsonRpcMessage`（严格校验，见 §2）
- 帧：`FramePayload` / `TryReadFrame`（增量 buffer feed：半帧等待、多帧一次吐出；`Content-Length: N\r\n\r\n` + body，LSP 规范）

## 2. 严格性（decoder 拒绝 → 错误码）

| 输入 | 结果 |
|------|------|
| 缺 `jsonrpc:"2.0"` | -32600 |
| request/response 无 id / id 非法类型（非 string/int） | -32600 |
| notification 带 id | -32600 |
| response 同时有 result 与 error | -32600 |
| error 缺 code / message | -32600 |
| 非对象 JSON | -32600 |
| 帧头非 `Content-Length:` 整数 | 解析失败（false） |
| 帧长超上限（8 MiB 防御） | 解析失败 |

## 3. 文件

- `src/code888.server.rpc.pas`（纯消息层；进程/传输留 S2 起）
- `tests/server/test_rpc.lpr` + Makefile `test-server` 并入全量
- 文档：`docs/server/CONTRACT.md` 标记 S1、ROADMAP

## 4. 不做

- stdio/socket 传输、ServerCommand 翻译、session 池（S2+）
- LSP 方法面（initialize/shutdown…）语义
