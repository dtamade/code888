# M11 cli --config 接线设计

> 2026-08-05 · M9 config S1-S2 已交付（TConfig + 分层 + 热重载）· 契约：`docs/cli/CONTRACT.md`

## 1. 三仓对照

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| codex | 自动分层发现（~/.codex/config.toml + 仓库级），无显式旗标 | — | 自动发现留 M9 S3（本刀显式旗标） |
| opencode | 显式 `--config <path>` 全局旗标 | 显式旗标任意位置可解析 | — |
| grok | — | — | — |

**落定**：`--config <path>` 显式旗标（任意位置），加载失败 → stderr + **退出码 3**（现有：1=usage/not found，2=corrupt）；成功静默（值消费留后续刀）。

## 2. 实现（`code888.cli.pas`）

- `RunCli` 开头扫描 `--config <path>`（重复 → usage 1；缺值 → usage 1）；提取后剩余 args 照旧走 `ParseCliCommand`（config 旗标不进 positional）
- 有 config：`TConfig.Create(path)`；`EConfigError` → `error: config: <msg>` → exit 3
- 本刀不消费配置值（闭环：加载校验 + 退出码语义）；`code888` 主程序入口不变

## 3. 验证

- `TestCliConfigFlag`（test_phase1）：bad.toml → 3；good.toml → 0（version 仍输出）；旗标后置 → 0；缺值 → 1；重复 → 1；与 `-r` 共存不冲突
- 既有 TestCliParse/TestCliExits 回归绿

## 4. 文件

- `src/code888.cli.pas`（uses code888.config）
- `tests/phase1/test_phase1.lpr` +1 测试
- 文档：`docs/cli/CONTRACT.md`（--config + 退出码 3）、ROADMAP

## 5. 不做

- 配置值消费（agent.max_rounds → runtime）、自动分层发现（M9 S3）
