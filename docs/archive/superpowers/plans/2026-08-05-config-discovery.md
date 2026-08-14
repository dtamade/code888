# M9 config S3 自动分层发现实现计划

> 2026-08-05 · 依据 `2026-08-05-config-discovery-design.md`

## Task 1 — RED
- config 门测 +2（发现存在/缺失/顺序 + 坏文件仍列出）
- cli 门测 +1（CODE888_HOME config → 无旗标 version → 0；坏 → 3）
- 编译失败（无 DiscoverConfigLayers）→ RED

## Task 2 — GREEN
- `DiscoverConfigLayers`（Exists 检查，纯函数）
- cli RunCli：候选 = 用户级 + 项目级 + 显式 --config；无 --config 也发现
- 两个门测绿 + 回归绿

## Task 3 — Mutation
- 删项目级候选 → 项目配置不生效测试红（若有）或发现顺序测试红
- 恢复

## Task 4 — 文档 + 全量 + 提交
- `docs/config/CONTRACT.md`（DiscoverConfigLayers + 发现规则）、`docs/cli/CONTRACT.md`（自动发现）、ROADMAP
- 全量 `make test`；`git diff --check`
- 提交 `feat(config): auto-discover user/project config layers (M9 S3)`
