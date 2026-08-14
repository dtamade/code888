# M9 config S3 自动分层发现设计

> 2026-08-05 · S1-S2 显式分层已交付；本刀补 codex 风格自动发现

## 1. 三仓对照

| 方案 | 发现规则 | 借鉴 | 拒绝 |
|------|----------|------|------|
| codex | `~/.codex/config.toml` + 仓库级 `.codex/config.toml` 自动合并 | 用户级 + 项目级两候选、缺失静默跳过 | — |
| opencode | 全局 `opencode.json` + 项目级自动发现 | 用户级优先于项目级（后者覆盖） | — |
| grok | — | — | — |

**落定**：`DiscoverConfigLayers` 纯函数（候选列表按序返回存在的文件）；cli 组合候选：
- 用户级：`<Code888Home>/config.toml`（=`$CODE888_HOME` 或 `$HOME/.code888`，session 既有语义）
- 项目级：`<cwd>/.code888/config.toml`
- 显式 `--config` 永远最后（最高优先）
- 发现层缺失 → 静默跳过（与 S1 显式 Create 严格失败区分）；发现的层坏 TOML → 退出码 3（cli）

## 2. API 增量

```pascal
{ 纯函数：按序返回存在且为文件的候选；不存在静默跳过 }
function DiscoverConfigLayers(const ACandidates: array of string): TStringArray;
```

- config 模块**不引入** home/cwd 解析（依赖朝内；调用方 cli 组合路径）
- cli：无 `--config` 时也自动发现（用户级 + 项目级）；发现层 + 显式层 → `CreateLayers`

## 3. 验证

- config 门测 +2：存在/缺失/顺序；坏文件仍返回（加载时失败）
- cli 门测 +2：`CODE888_HOME` 指向临时目录放 config → `RunCli(['version'])` 无旗标 → 0；坏 config → 3
- 既有测试回归绿

## 4. 文件

- `src/code888.config.pas`（DiscoverConfigLayers）、`src/code888.cli.pas`（自动发现组合）
- `tests/config/test_config.lpr` +2、`tests/phase1/test_phase1.lpr` +1
- 文档：`docs/config/CONTRACT.md`、`docs/cli/CONTRACT.md`、ROADMAP

## 5. 不做

- XDG_CONFIG_HOME 支持（S4 可加）、schema 校验
