# M10 hooks S2 触发点接线实现计划

> 2026-08-05 · 依据 `2026-08-05-hooks-wiring-design.md`

## Task 1 — 门测 RED（test_phase1.lpr +4）

- `TestHooksSessionStartEnd`：注入注册表 → `BindSession` 后 session_start 回调收到（断言 ctx.Event.Kind + payload session_id）→ runtime.Free 后 session_end 收到
- `TestHooksBudgetExhausted`：`SetBudgetLimits(1, 0)` + 脚本化超支 → budget_exhausted 收到
- `TestHooksPrePostOrder`：脚本化 tool_use + 替身工具函数（log 顺序标记）→ 断言 pre < exec < post、载荷含 tool 名与 input/ok
- `TestHooksDeniedNoFire`：权限 deny 的工具 → 无 tool_use/tool_result
- 编译失败（runtime 无 SetHookRegistry）→ RED

## Task 2 — 实现 GREEN

- `code888.runtime.pas`：uses code888.hooks；`FHookRegistry` 字段 + `SetHookRegistry`（不 owns）；`FireHook` 封装（nil→Exit；自增 seq；MakeEvent(…, 'runtime', …)；JsonBuilder 载荷由调用处传入）
- 五处触发点（设计 §2.2）
- `make test-phase1` 绿

## Task 3 — Mutation 验证

- 删 PreToolUse 触发 → Pre/Post 顺序测试变红
- 删 BudgetExhausted 触发 → 预算测试变红
- 恢复 → 全绿

## Task 4 — 文档 + 全量 + 提交

- `docs/runtime/CONTRACT.md`：hooks 接线节（SetHookRegistry + 五触发点 + 载荷）
- `docs/hooks/ARCHITECTURE.md`：§5 runtime/tools 交界实化（runtime 内触发点表）
- `focused-gate.md`：TC-DOMAIN-001/003/004 标注 runtime 接线测试
- ROADMAP changelog；全量 `make test`（预计 418+4=422）；`git diff --check`
- 提交：`feat(runtime): wire hook triggers session/tool/budget (M10 S2)`
