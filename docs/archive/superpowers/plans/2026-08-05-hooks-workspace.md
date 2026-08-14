# M10 hooks S3 WorkspaceEvent 接线实现计划

> 2026-08-05 · 依据 `2026-08-05-hooks-workspace-design.md`

## Task 1 — RED
- `tests/workspace/test_workspace.lpr` 加 `TestHooksWorkspaceEvent`（注册表注入 → Attach 触发 attached + payload root；Trust 触发 trust_changed；无注入不触发）
- 编译失败（workspace 无 SetHookRegistry）→ RED

## Task 2 — GREEN
- `src/code888.workspace.pas`：uses `code888.hooks` + `nextpas.core.time`；`FHookRegistry`/`FHookSeq` 字段 + `SetHookRegistry`；`Emit` 末尾 Fire WorkspaceEvent（kind=KindToStr，payload=SerializeEvent，Session=nil）
- `make test-workspace` 绿

## Task 3 — Mutation
- 删 Emit 触发 → 测试红；恢复绿

## Task 4 — 文档 + 全量 + 提交
- `docs/workspace/CONTRACT.md` hooks 节；`docs/hooks/ARCHITECTURE.md` §5 workspace 交界实化；ROADMAP changelog
- 全量 `make test`；`git diff --check`；提交 `feat(workspace): fire workspace events to hooks (M10 S3)`
