# M12 S3 session 池 + ServerCommand 翻译设计

> 2026-08-05 · agent 能力接入 LSP（M12 核心价值刀）

## 1. 三仓对照

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| codex | agent SDK 多 session 并行 | 每 session 独立 agent 视图 | — |
| opencode | server 内 session 管理 + tool 执行 | sessionId 路由键显式 | — |
| grok | — | — | — |

**落定**：
- `code888.server.agent`：`TAgentServer`（session 池 + 方法翻译），每 session **独立 TRuntime 实例**（ARCH 二选一写死：隔离优先，不共享可变状态）；`procedure TAgentServer.Handle(...)` 经 `AgentHandlerProc`（AUserData 透传）接入现有 `TJsonRpcHandler`——**transport 签名加 `const AUserData: Pointer`**（Pascal 无闭包，最小侵入；测试 handler 同步改签名）
- 池：`TAgentServer.Create(AHome)`；`CreateOrGet(Id, Root)`（对齐 D23 -s 语义：有则载无则建）；`OpenOrCreateSession(Home, Root, Id)` 落盘
- 方法面（`code888/` 前缀冻结）：
  - `code888/session/create` {id?, root?} → `{id}`（缺 id → 自动生成 `srv-<tick>`）
  - `code888/turn/run` {sessionId, text} → `{assistant:<文本>}`；缺 sessionId/未知 → **-32602**；`ERuntimeError` → **-32603**
  - `code888/state/get` {sessionId} → `{id,messages,events}`
  - 标准方法保留：initialize/shutdown/exit（S2 语义）；未知 → -32601
- provider：注册表解析（空表 fake 兜底，同 cli analyze）；纯对话（SetTools([])），工具留 S4

## 2. 验证

- 门测 `tests/server/test_agent.lpr`（内存 IO + userdata 驱动）7 组：create 幂等 / turn 文本 / 缺 sessionId -32602 / 未知 session -32602 / state 计数 / 未知 method -32601 / 多次 turn 消息累积
- mutation：去 create 兜底生成 → 红；去 -32602 校验 → 红
- cli：`server lsp --stdio` handler 换 AgentServer（LspMinHandler 退役）

## 3. 文件

- `src/code888.server.agent.pas`；transport 签名 +AUserData（测试/loop 同步）
- `tests/server/test_agent.lpr`；Makefile test-server +1
- 文档：CONTRACT §4.2 实现状态、ROADMAP

## 4. 不做

- `code888/event` 事件推送（S4，需 hooks 接线）、turn/cancel、工具、daemon/socket
