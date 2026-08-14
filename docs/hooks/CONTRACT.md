# hooks CONTRACT.md

> code888/hooks — 钩子契约（Phase 0）

## 1. 模块职责

钩子层提供事件驱动扩展点（PreToolUse / PostToolUse / SessionStart 等），允许插件或外部代码注入自定义行为。

## 2. 公开类型

```pascal
type HookType = enum {
  PreToolUse
  PostToolUse
  SessionStart
  SessionEnd
  BudgetExhausted
  WorkspaceEvent
}

type HookContext = record
  event   : Event   // protocol TEvent 完整事件：Kind≡事件名，Payload≡data
  session : Session // 只读会话引用；可为 nil
end;
```

## 3. 核心钩子契约

```pascal
function RegisterHook(hookType: HookType, callback: HookContext -> void): HookId
function DeregisterHook(id: HookId): void
```

### 3.1 门档与选择器（M10 S4/S5 落地）

> 对照：grok-build GateKind（Observe/Tool/Stop）、codex matcher 别名去重。
> S4 = matcher + 三档门语义；S5 = 来源/信任分层（config 键）。对照记录：docs/reference-codebases.md §3.11。

- **GateKind 三档**：
  - **Observe**（`gkObserve`）：观察型（默认；fire-and-forget，不改主流程）。`RegisterHook` / `RegisterObserveHook` 注册。
  - **Tool**（`gkTool`）：工具门（可 Block 单次工具执行）。须先 `SetToolGateEnabled(True)`；回调返回 `hdBlock` → `Fire` 返回 `hfrBlocked` → 执行体把该 tool_call 替换为 blocked 错误 tool_result，流程继续。
  - **Stop**（`gkStop`）：停门（终止整轮 turn；触发即停，其余回调不再派发）。回调返回 `hdStop` → `Fire` 返回 `hfrStop` → runtime 落 `turn_finished{hook_stop}` 后正常 Completing→Idle 收尾。
- **matcher 语义**：注册时可选匹配器，**注册时预编译**（小写归一，大小写不敏感）；空 matcher = 全量：
  - `gkObserve` 匹配事件 Kind（`AEv.Kind` 小写比较）；
  - `gkTool` 匹配 payload 的 `tool` 字段（经 nextpas.core.json 解析；非 JSON / 缺字段 / 非字符串 → 不匹配）；
  - **`gkStop` 忽略 matcher（全量匹配）**。
- **裁决聚合**：`Fire` 门档先行（按注册序；任一 `hdBlock`/`hdStop` 立即返回，deny-wins fail-closed），observe 后行（仅当门全过）。门回调异常视同 `hdBlock`（fail-closed）。observe 回调异常仍单点隔离（TC-ERR-003）。
- **来源信任分层（S5）**：
  - `SetTrustedSources(['config', ...])` 声明信任来源白名单；`''`（空串）= 内部来源始终信任。
  - `gkTool` 注册须 `SetToolGateEnabled(True)` 且来源受信任；`gkStop` 注册须来源受信任；`gkObserve` 无限制。违反 → `RegisterGateHook` 返回 `0`（拒绝，fail-closed）。
  - 配置转发（runtime.ApplyConfig，注册表非 nil 且 `hooks.tool_gate=true` 时）：`hooks.tool_gate`（bool 总开关）+ `hooks.trusted_sources`（string array）。
- **兼容**：`RegisterHook` 签名不变；`Fire` 由 procedure 变为返回 `THookFireResult` 的 function（现有调用方忽略返回值仍兼容）。

## 4. 不变量

1. 钩子必须在特定阶段前执行（PreToolUse 在执行前）
2. 任何层改动必须先读此 CONTRACT
3. 钩子调用不可阻塞主流程：调度器（Fire）只做纯内存注册表遍历（无 IO/网络/LLM/工具执行/等待）；回调须快速返回，阻塞由回调注册方负责（与 runtime 观察者同一契约模型）
4. 核心能力若在 nextpas.core 更合适，必须反哺

## 5. 开发契约

- 任何改动前必须先读此 CONTRACT
- 补丁只能在现有模块里加字段/方法，绝不跨模块塞逻辑
- 钩子实现必须通过 protocol 传递 Event

---

本文件作为 hooks 层稳定契约。后续所有模块契约都必须与此对齐。