# M10 hooks S3 WorkspaceEvent 接线设计

> 2026-08-05 · S1/S2 已交付（注册表 + runtime/tools 五触发点）· 契约 `docs/hooks/*`

## 1. 三仓对照（workspace 事件源）

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| codex | 全部变更走 EventMsg 事件流 | 所有变更经统一事件总线 | — |
| opencode | event 流含 workspace/文件事件 | 事件命名与载荷语义 | — |
| grok | sampler 事件管道 | — | actor 队列（S1 已拒） |

**落定**：`TWorkspace.Emit` 是全部 10 种 workspace 事件的唯一入口（843 行）→ 单点接线，一处覆盖 all kinds，零遗漏风险。

## 2. 接线

- `TWorkspace` + `SetHookRegistry(AHooks)`（不 owns；nil=关闭，默认零行为变化）
- `Emit` 末尾：`Fire(htWorkspaceEvent, MakeEvent('w<seq>', NowTs, 'workspace', WorkspaceEventKindToStr(Kind), SerializeEvent(AEvent)), nil)`
  - kind 即事件名：`attached` / `trust_changed` / `status_changed` / …（S1 TC-DOMAIN-005：回调可读 `ctx.event`）
  - payload = 完整序列化事件（root/op/error 等全字段）
  - Session 传 nil（workspace 无会话引用；CONTRACT 允许）
- 依赖方向：workspace → hooks（hooks 不 uses workspace，无环）

## 3. 验证

- `tests/workspace/test_workspace.lpr` +1 测试：注入注册表 → `Dispatch(MakeAttachCommand('/repo'))` → `attached` 收到且 payload 含 root；`woTrust` → `trust_changed`；未注入 → 不触发
- mutation：删 Emit 触发 → 测试红；恢复
- 全量 `make test`；文档：`docs/workspace/CONTRACT.md`（hooks 节）、`docs/hooks/ARCHITECTURE.md`（§5 workspace 交界）、ROADMAP

## 4. 不做

- workspace→runtime 事件回灌、session 挂接（nil 语义保持）
