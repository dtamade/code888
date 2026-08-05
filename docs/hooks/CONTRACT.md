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