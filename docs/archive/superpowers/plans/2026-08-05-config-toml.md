# M9 config S1 单文件 TOML 实现计划

> 2026-08-05 · 依据 `2026-08-05-config-toml-design.md`

## Task 1 — RED
- `tests/config/test_config.lpr`（6 组断言：加载/Getter/缺省/EConfigError/ToJson/Watch 热重载/坏 TOML 保持旧配置）
- 编译失败（code888.config 不存在）→ RED

## Task 2 — GREEN
- `src/code888.config.pas` facade（core TConfig + watcher；EConfigError 包装；Watch/CheckReload）
- Makefile `test-config` + 并入 test；`make test-config` 绿

## Task 3 — Mutation
- 删缺省值返回（直接 default）→ 缺省测试红
- 删 watcher 回调 → 热重载测试红；恢复

## Task 4 — 文档 + 全量 + 提交
- `docs/config/` 三件（CONTRACT 精化/ARCHITECTURE/gate）；ROADMAP changelog
- 全量 `make test`；`git diff --check`
- 提交 `feat(config): add TOML config facade with hot reload (M9 S1)`
