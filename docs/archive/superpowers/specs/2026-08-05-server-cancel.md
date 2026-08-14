# M12 S6 取消请求 + state 字段设计

> 2026-08-05 · `code888/turn/cancel` + state/get 增补

## 1. 三仓对照

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| codex | agent SDK session abort（进行中 turn 取消 + 状态回显） | 校验一致性 + 幂等 | 并发取消语义（本 server 单线程） |
| opencode | abort/lifecycle 状态机 | state 暴露给前端 | — |

**落定**：
- `code888/turn/cancel`：校验 sessionId（缺/未知 → -32602，对齐 turn/run）→ `Rt.Cancel`（M8 S14 已稳：写 session_state 事件 + asCancelled）→ 响应 `null`；幂等（重复 cancel 无害，事件重复写可接受）
- `state/get` 增补 `state` 字段（Snapshot.State）——VSCode/D24 需要状态回显
- 单线程模型：进行中 turn 的取消 = 标记 + 事件（并发打断由 runtime M8 已支持，server 层不引入线程）

## 2. 验证

- 门测 +3：未知 session → -32602；cancel → state/get `state:"Cancelled"`；双 cancel 幂等（两帧 null）
- mutation：cancel 分支失效 → 未知 session 测试红

## 3. 文件

- `src/code888.server.agent.pas`（cancel 分支 + state 字段）
- `tests/server/test_agent.lpr` +3
- CONTRACT/ROADMAP

## 4. 不做

- 并发 turn/cancel、daemon、LSP textDocument/*
