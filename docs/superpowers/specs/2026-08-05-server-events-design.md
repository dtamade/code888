# M12 S4 code888/event 事件推送设计（hooks → server 通知）

> 2026-08-05 · 编辑器可见 agent 内部进度

## 1. 三仓对照

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| codex | EventMsg 统一事件总线 | 事件带会话路由 | — |
| opencode | server → client notification 推送 | 通知帧与响应同写顺序（先事件后响应） | — |
| grok | — | — | — |

**落定**：
- `TAgentServer` 构造加 `AWriteFn: TJsonRpcWriteFn = nil`（nil = 不推送）；`EmitEvent(sessionId, kind, payload)` 组装 `code888/event` 通知帧直写
- hooks 接线：每 entry 一个 `THookRegistry`（runtime SetHookRegistry 引用，不 owns），6 类型全注册 `AgentHookCallback`；**全局 `GAgentNotifier: TAgentServer`**（hook 回调是全局过程指针，Pascal 无闭包；进程单服务器语义注释）
- 时序：`session_start` 在 create 的 BindSession 内同步触发 → 通知帧先于 create 响应（同写顺序，LSP 惯例）；turn 无事件（tool_use 需工具装配，S5）
- payload：`{sessionId, kind, payload?}`；kind = Event.Kind（'session_start'…）；payload 原始 JSON

## 2. 验证

- 门测 +3：create 后首帧为 `code888/event`（session_start）；kind/sessionId 字段；通知帧先于 create 响应
- mutation：EmitEvent 无操作化 → 事件测试红
- 端到端：printf 帧 create → 输出含事件帧

## 3. 文件

- `src/code888.server.agent.pas`（构造签名 + EmitEvent + 全局通知器 + 注册）
- `tests/server/test_agent.lpr` +3；文档 CONTRACT/ROADMAP

## 4. 不做

- turn/cancel 异步、工具事件（S5）、workspace 事件推流
