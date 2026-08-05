# M10 hooks S2 触发点接线设计

> 2026-08-05 · 依据 S1 注册表（`2026-08-05-hooks-registry-design.md`）· 契约 `docs/hooks/*`

## 1. 三仓对照（触发点语义）

| 方案 | 触发机制 | 借鉴 | 拒绝 |
|------|----------|------|------|
| codex | command hooks：PreToolUse/PostToolUse/SessionStart 等由 CLI 阶段点调用 | 阶段点语义：Pre 早于执行体、Post 晚于完成 | 跨进程 JSON 通道（S1 已拒） |
| opencode | plugin 事件流：session.start/end、tool.pre/post、事件带载荷对象 | 事件命名（`tool` 载荷含 name/input/result）；预算类事件独立可观测 | veto/改写载荷（S1 已拒） |
| grok | sampler/状态机转换点 emit event | 状态转换点即触发点（asAuthorizing→asExecuting、预算触顶判定后） | actor/mailbox 异步管道（S1 已拒） |

**落定**：触发点直接对齐 runtime 状态机既有节点（S3 tool 闭环、S11 预算判定、BindSession/Destroy），事件经 `MakeEvent`（protocol 通道）构造，`Fire` 到 S1 注册表。

## 2. 触发点与载荷

### 2.1 注入

`TRuntime.SetHookRegistry(AHooks: THookRegistry)` — 不 owns（与 SetProvider 一致）；默认 nil = 全部触发点 no-op（**零行为变化**，既有 396 测试不受影响）。

### 2.2 触发点清单

| 触发点 | 位置 | Kind | 时机语义 |
|--------|------|------|----------|
| SessionStart | `BindSession` 末尾 | `session_start` | 会话绑定后尽早（ARCHITECTURE §3.1） |
| SessionEnd | `TRuntime.Destroy`（FSession.Free 前） | `session_end` | 销毁资源前 |
| BudgetExhausted | `DeductBudget` 捕获 `EBudgetExhausted` 后 | `budget_exhausted` | 预算触顶判定后 |
| PreToolUse | 串行执行前 + 并行 task 收集阶段（每个 tool call 一次） | `tool_use` | **早于** `Invoke` 执行体（CONTRACT #1） |
| PostToolUse | 串行执行后 + 并行结果收集后（每个 tool call 一次） | `tool_result` | **晚于**工具完成/确定失败 |

### 2.3 载荷 schema（门测断言关键字段；回调不假设强制 schema，防御解析）

```
session_start:    {"session_id": "<id>"}
session_end:      {"session_id": "<id>"}
budget_exhausted: {"reason": "<error message>"}
tool_use:         {"tool": "<name>", "input": "<input json string>"}
tool_result:      {"tool": "<name>", "ok": <bool>, "error": "<msg>"}
```

### 2.4 事件构造

- `MakeEvent('<h<seq>>', NowTs, 'runtime', Kind, Payload)`；seq 为 runtime 内自增（不占 session 事件序列）
- 仅对**实际执行**的工具触发 Pre/Post（deny / 审批拒绝 / 未知工具 / invoke 缺失均不触发——PostToolUse 只对确定失败或完成的执行体）
- 单点封装 `FireHook(AType, AKind, APayload)`：`FHookRegistry = nil → Exit`；payload 用 JsonBuilder 构造（对齐 AppendRetryEvent 模式）

## 3. 验证（门测映射）

| 门测 | 断言 |
|------|------|
| TC-DOMAIN-001（Pre 早于执行体） | 顺序计数 pre:name < exec:name < post:name（替身工具函数在 log 里打 exec 标记） |
| TC-DOMAIN-003（SessionStart/End 可注册触发） | BindSession → session_start；Free → session_end |
| TC-DOMAIN-004（BudgetExhausted 可触发） | 预算 1 token 超支 → budget_exhausted 收到 |
| TC-DOMAIN-005（WorkspaceEvent） | S2 不含（workspace 真实事件源接线留 S3，替身覆盖已在 S1） |
| 载荷传递 | tool_use 载荷含工具名与 input；tool_result 含 ok/error |
| 不触发边界 | 被 deny 的工具无 Pre/Post |
| 零行为变化 | 未注入注册表时全量测试不变红 |

## 4. 文件

- `src/code888.runtime.pas`：`uses code888.hooks` + `SetHookRegistry` + `FireHook` + 五处触发点
- `tests/phase1/test_phase1.lpr`：+4 测试（SessionStart/End、Budget、Pre/Post 顺序、deny 不触发）
- 文档：`docs/runtime/CONTRACT.md`（hooks 接线一节）、`docs/hooks/ARCHITECTURE.md`（§5 邻模块交界实化）、`focused-gate.md`（对接标注）、`docs/plans/ROADMAP.md`

## 5. 不做（后续刀）

- WorkspaceEvent 真实接线（S3：workspace.pas 事件源 → hooks）
- veto/改写、跨进程插件、异步旁路（需改 CONTRACT）
