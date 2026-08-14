# M11 cli --config 实现计划

> 2026-08-05 · 依据 `2026-08-05-cli-config-design.md`

## Task 1 — RED
- `TestCliConfigFlag`（6 断言：bad→3 / good→0 / 后置→0 / 缺值→1 / 重复→1 / -r 共存）
- 现行为：--config 进 positional → unknown → 1 → 断言 3 红

## Task 2 — GREEN
- RunCli 提取 `--config`；TConfig 加载；EConfigError → 3
- `make test-phase1` 绿

## Task 3 — Mutation
- 删 EConfigError 捕获（直接传播 → 未捕获异常）→ 测试红（断言变为异常而非 3）
- 恢复

## Task 4 — 文档 + 全量 + 提交
- `docs/cli/CONTRACT.md`（--config + 退出码 3）；ROADMAP changelog
- 全量 `make test`；`git diff --check`
- 提交 `feat(cli): load --config with exit code 3 on failure (M11)`
