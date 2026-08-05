# runtime ApplyConfig 实现计划

> 2026-08-05 · 依据 `2026-08-05-runtime-config-design.md`

## Task 1 — RED
- test_phase1 +2：`TestRuntimeApplyConfig`（config 驱动轮数/预算/重试）+ `TestRuntimeApplyConfigDefaults`（缺省不改）
- 编译失败（无 ApplyConfig）→ RED

## Task 2 — GREEN
- `ApplyConfig` 实现（键表 → setter；缺失不改；0 预算维度不改）
- `make test-phase1` 绿

## Task 3 — Mutation
- 删 max_rounds 映射 → config 驱动轮数测试红
- 恢复

## Task 4 — 文档 + 全量 + 提交
- `docs/runtime/CONTRACT.md`（ApplyConfig + 键映射表）；ROADMAP changelog
- 全量 `make test`；`git diff --check`
- 提交 `feat(runtime): apply TOML config to orchestration setters (M8/M9)` 
