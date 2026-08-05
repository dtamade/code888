# M11 S2 cli analyze --tools 实现计划

> 依据 `2026-08-05-cli-analyze-tools-design.md`

## Task 1 — RED
- tools 门测 +1：RegisterPhase3Tools 幂等 + 6 工具可查（FindToolSpec read_file/exec…）
- phase1 +1：`analyze --tools hello` → 0（当前 --tools 当 prompt 拼接，Rest 拼接后仍 0……需让 --tools 不进入 prompt；先断言 --tools 不出现在 prompt？改为断言 exit 0 + 消息数 ≥ 2，先 RED：现在 --tools 在 prompt 里、无工具装配——行为断言无法区分 → 用「--tools 被提取出 prompt」断言？cli 输出无 prompt 可见……选 tools 门测为主 RED，phase1 为绿后冒烟）

## Task 2 — GREEN
- cli：`--tools` 提取（移除后参与拼接）+ RegisterPhase3Tools + SetTools(ListToolSpecs) + SetPermissionContext(DefaultPermissionContext)
- `make test-tools` / `make test-phase1` 绿

## Task 3 — Mutation
- RegisterPhase3Tools 去掉 exec 注册 → tools 门测红 → 恢复

## Task 4 — 文档 + 全量 + 提交
- CONTRACT analyze 行补 --tools；ROADMAP changelog
- 全量 `make test`；`git diff --check`
- 提交 `feat(cli): analyze --tools wiring (M11 S2)`
