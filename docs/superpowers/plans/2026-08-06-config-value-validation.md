# M9 config S4 config 值校验 — 实施计划

> 见 spec `2026-08-06-config-value-validation.md`。目标：给 `TConfig` 加声明式约束表 + `Validate`，捕获坏类型/越界/非法枚举/必填缺失/未知键（严格可选），不破坏通用 Getter。

## 阶段

### P0 前置确认（无代码）
- [x] 三仓调查（codex 双层 Constrained / opencode Effect Schema 严格 / grok serde 软失败）
- [x] core `TConfig` 提供 `GetKeys`/`Has`/`TryGet*`（类型判断 + 遍历）
- [ ] 确认 `TryGet*` 对缺失键语义（是否 `Has` 需先判）

### P1 类型定义 + 构造器（code888.config）
- [ ] `TConfigValueKind` / `TConfigRule` / `TConfigSchema` / `SchemaRule` 构造器

### P2 `TConfig.Validate`
- [ ] `Validate(ASchema; AStrict=False): TStringArray`——逐条校验（缺失+Required / 类型 / 范围 / 枚举 / pattern / 严格未知键）
- [ ] 复用 core `GetKeys`/`Has`/`TryGet*`

### P3 集成
- [ ] cli `--config` 加载后跑 schema，错误 → 退出码 3 + `error: config: <key>: <reason>`
- [ ] 构造 cli 已知键 schema（max_rounds/token·tool_budget/compaction/retry/log_level 等）

### P4 门测（RED）
- [ ] test_config：ok / type mismatch / out of range / enum / required / strict unknown / missing optional ok / missing default ok
- [ ] phase1：cli `--config` 非法枚举 → 退出码 3
- [ ] mutation：去类型/越界/枚举校验 → 对应门测红

### P5 收尾
- [ ] CONTRACT §4 不变量 + S4 行
- [ ] ROADMAP M9（S1-S4 DONE）
- [ ] 提交 `feat(config): value validation schema (M9 S4)`

## 风险
- `TryGet*` 缺失键语义不明确 → P0 先确认，必要时用 `Has` 前置
- 不破坏 Getter：`Validate` 是附加方法，不动 `Get*`
- 正则：core 是否有可用正则 → 若无可退回「枚举/范围」为主，pattern 留空跳过
