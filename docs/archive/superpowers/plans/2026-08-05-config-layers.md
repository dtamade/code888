# M9 config S2 分层 merge 实现计划

> 2026-08-05 · 依据 `2026-08-05-config-layers-design.md`

## Task 1 — RED
- test_config.lpr +4 断言组（两层/三层/层缺失 EConfigError/热重载保底层）
- 编译失败（无多层构造器）→ RED

## Task 2 — GREEN
- code888.config：`FLayers` + `Rebuild` + 多层构造器（重载保留 S1 单路径）；CheckReload 重载后 Rebuild
- `make test-config` 绿（S1 4 组回归 + 新 4 组）

## Task 3 — Mutation
- Rebuild 用 ReplaceFrom 替代 MergeFrom（丢底层）→ 两层测试红
- 恢复

## Task 4 — 文档 + 全量 + 提交
- `docs/config/CONTRACT.md` 多层精化；ROADMAP changelog
- 全量 `make test`；`git diff --check`
- 提交 `feat(config): layered merge with hot reload (M9 S2)`
