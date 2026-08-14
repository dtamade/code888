# M9 config S2 分层 merge 设计

> 2026-08-05 · S1 单文件 facade 已交付（427 绿）· 契约：`docs/config/CONTRACT.md`

## 1. 三仓对照（分层策略）

| 方案 | 分层 | 借鉴 | 拒绝 |
|------|------|------|------|
| codex | default → global → local → project（逐层覆盖 + 热重载全局配置） | 顺序覆盖语义（后层优先）；热重载作用于高层 | 动态分层发现（XDG/仓库根自动探测）留 S3；本刀显式传层 |
| opencode | 单文件 + schema | — | — |
| grok | — | — | — |

**落定**：显式层列表，后层覆盖前层（core `MergeFrom` 逐层合并）；热重载监听**最高层**文件，重载后重建全层 merge（保持底层值）。

## 2. API 增量（`code888.config.pas`）

```pascal
constructor Create(const ALayers: array of string);   // ≥1 层；后层覆盖前层；任一层缺失/坏 → EConfigError
constructor Create(const APath: string);              // S1 兼容（单层）
```

- 私有 `FLayers` + `Rebuild`（第 0 层加载，i≥1 `MergeFrom`）
- `Watch`/`CheckReload`：监听最高层；重载成功后 `Rebuild`（保留底层值）
- 坏 TOML 重载：捕获 → 保持旧配置（S1 语义不变）

## 3. 验证（test_config.lpr 增量）

1. 两层：底层 a=1,b=2；顶层 a=9 → a=9, b=2
2. 三层覆盖链
3. 任一层缺失 → EConfigError
4. Watch 顶层变化 → 重载后底层值保留 + 顶层新值生效
5. S1 全部测试回归绿

## 4. 不做

- 动态分层发现（XDG / 仓库根探测）、schema 校验（S3+）
