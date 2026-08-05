# M12 S5 工具装配 + 工具事件设计

> 2026-08-05 · server 端工具能力（对齐 cli --tools）+ tool_use/tool_result 事件

## 1. 三仓对照

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| codex | exec/read 等工具随 agent 默认装配 | 内置集开箱即用 | 默认全开 |
| opencode | run 默认携带工具 | 开关装配点 | — |
| grok | — | — | — |

**落定**：
- `TAgentServer.SetToolsEnabled(AValue)`（默认 False）：True → `RegisterPhase3Tools` + 每 entry `SetTools(ListToolSpecs)` + `SetPermissionContext(DefaultPermissionContext)`（M4 read 类默认 approve）
- `SetProviderOverride(AProvider)`：测试注入（两步脚本 provider：tool_use(read_file) → text）；生产 nil → fake 兜底（现状不变）
- 工具事件零新代码：S4 已全类型注册 hooks → tool_use/tool_result 自动推送

## 2. 验证

- 门测 +2：EnableTools + 脚本 provider → turn → 帧序列含 tool_use + tool_result 事件 + assistant 响应；EnableTools + fake provider 纯对话不受影响（无 tool 事件）
- mutation：SetToolsEnabled 失效 → 工具事件测试红

## 3. 文件

- `src/code888.server.agent.pas`（开关 + override + CreateOrGet 应用）
- `tests/server/test_agent.lpr` +2（内置两步脚本替身）
- 文档 CONTRACT/ROADMAP

## 4. 不做

- turn/cancel（S6）、daemon/socket、exec 真执行（保持拒绝桩）
