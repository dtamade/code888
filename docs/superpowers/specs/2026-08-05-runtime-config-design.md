# runtime ApplyConfig 设计（M8/M9 集成）

> 2026-08-05 · M9 config S1-S2（TOML+分层）与 M8 runtime 编排（S11-S16 setter 群）已就绪

## 1. 三仓对照

| 方案 | 机制 | 借鉴 | 拒绝 |
|------|------|------|------|
| codex | config.toml → agent 参数（max turns、budget 等），启动即应用 | TOML 键 → runtime setter 的映射表；缺失键不覆盖 | — |
| opencode | config → agent 配置（预算/工具开关） | 缺省保持 setter 默认（不改未配置项） | — |
| grok | — | — | — |

**落定**：`TRuntime.ApplyConfig(const ACfg: TConfig)`——读已知键 → 调既有 setter；缺失键不改（setter 默认保持）；非法值钳制（setter 已有语义）。

## 2. 键映射

| TOML 键 | setter |
|---------|--------|
| `agent.max_rounds` | `SetMaxToolRounds` |
| `agent.token_budget` / `agent.tool_budget` | `SetBudgetLimits`（缺失的维度保留 0=不限？→ 0 视为未配置不改） |
| `agent.compaction_budget` | `SetCompactionBudget` |
| `provider.retry_max` / `provider.retry_initial_delay_ms` / `provider.retry_max_delay_ms` | `SetProviderRetryPolicy`（任一键缺失 → 不应用该策略，保持当前） |

语义：预算维度 0 = 不限（S11 语义）；`token_budget` 缺省 0 → 不改 tokens 维度；同理 tools。

## 3. 验证（test_phase1 +2）

1. 有效 config（max_rounds=1 + token_budget=15 + retry 参数）→ ApplyConfig → RunTurn 脚本化多轮 → 断言轮数/预算/重试行为被 config 驱动
2. 空/缺省 config → ApplyConfig 后 setter 默认不变（max_rounds 默认 20？看默认值；用断言对照）

## 4. 文件

- `src/code888.runtime.pas`：uses code888.config；`ApplyConfig`
- `tests/phase1/test_phase1.lpr` +2
- 文档：`docs/runtime/CONTRACT.md`（ApplyConfig + 键表）、ROADMAP

## 5. 不做

- config 热重载自动 Apply（Watch 接线留后续）、provider model/API key 从 config 读（密钥经 env，M3 已定）
