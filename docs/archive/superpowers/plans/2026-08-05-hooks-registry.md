# M10 hooks 注册表实现计划

> 2026-08-05 · 依据 `2026-08-05-hooks-registry-design.md` · 契约：`docs/hooks/*`

## Task 1 — 门测 RED（`tests/phase1/test_hooks.lpr`）

- 新增独立测试程序，覆盖 33 TC 分组（约 20 个 Test* 过程）：
  - 注册/注销/顺序/互不干扰/句柄唯一
  - Pre 早于执行体（替身时序标记）/ Post 晚于完成
  - SessionStart/SessionEnd/Budget/WorkspaceEvent 触发 + ctx.Event.Kind/Payload
  - 重复注销/未知 id/空 Payload/空 Kind/100 注册/注销重注册/批量清理
  - 回调抛错隔离（A 抛错 B 仍执行）/ 回调内重入注册表
  - uses 审查断言（编译期由 uses 列表保证）
- 编译失败（`code888.hooks` 不存在）→ RED
- 每断言用 `T`（nextpas.core.test 的断言宏），失败时输出标识

## Task 2 — 实现 GREEN

- 新增 `src/code888.hooks.pas`：`THookType`/`THookContext`/`THookCallback`/`THookId`/`THookRegistry`
- `RegisterHook` 单调 id；`DeregisterHook` 安全 no-op；`Fire` 快照遍历 + try/except 隔离
- `CountFor` 供断言
- Makefile：`test-hooks` 目标 + 并入 `make test`
- `make test-hooks` 绿

## Task 3 — Mutation 验证

- 改「Fire 捕获异常后 continue」为 break → 隔离测试变红
- 改「Deregister 后不再触发」→ 恢复源码 → 绿
- 改「顺序遍历」为倒序 → 顺序测试变红 → 恢复

## Task 4 — 文档 + 全量验证 + 提交

- CONTRACT：HookContext 字段精化（Event: TEvent / Session）、非阻塞语义落定（调度器无阻塞业务 + 回调用户责任）、删除「异步旁路」未决表述
- ARCHITECTURE：§2/§4.1 同步序调度 + 快照重入语义；数据流图同步
- focused-gate：TC-INV-001 断言措辞同步
- ROADMAP changelog；`git diff --check`
- 全量 `make test`（预计 +约20 断言全绿）
- 提交：`feat(hooks): add hook registry with isolated dispatch (M10 S1)`

## 验收

- 33 TC 覆盖断言全绿；mutation 三处均验证
- `git diff --check` 干净；ROADMAP changelog 记录
