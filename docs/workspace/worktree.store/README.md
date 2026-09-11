# worktree.store/README.md

> **状态**：Truth source-contract · 门测 `make test-worktree-store`（CRUD/集成见 `test-worktree`） · 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../../plans/ROADMAP.md`](../../plans/ROADMAP.md) §1.3
> code888/workspace.worktree.store — worktree 注册表持久化（L3，S4）

## 1. 模块职责

仓库内 `.code888/` 自包含持久化：注册表（`worktrees.json`）、结构化日志（`worktrees.log`）、
轻量 KV（`worktrees.meta.json`）、快照（`snapshots/`）。对照：opencode SQLite 家目录、
grok SQLite 家目录；本模块仓库自包含 + disk-scan 兜底 + WriteAtomic。
三仓对照与超越点见源码头注释。

## 2. 公开入口

| 入口类别 | 名称 | 说明 | 文档 |
|----------|------|------|------|
| 类型 | `TWorktreeEntry` / `TWorktreeKind` / `TKindMaxAge` / `TRefreshResult` / `TWorktreeSnapshot` | 条目/种类/TTL/对账报告/快照 | [CONTRACT.md](CONTRACT.md) §2 |
| 类 | `TWorktreeStore` | Load/Save/Upsert/Delete/Find/List/Touch/RebuildFromDisk/GC/Orphans/Log/Meta | [CONTRACT.md](CONTRACT.md) §3 |
| 接口 | `IWorktreeRegistry` | 管理面（GC/查询/对账），上层按需注入 | [CONTRACT.md](CONTRACT.md) §3 |
| 编解码 | `WorktreeKindToStr` / `TryStrToWorktreeKind` / `WorktreeEntryToJson` / `WorktreeEntryFromJson` | 注册表与快照共用同一字段映射 | [CONTRACT.md](CONTRACT.md) §4 |
| 常量 | `WORKTREE_STORE_SCHEMA_VERSION = 1` | 注册表 JSON 格式版本 | [CONTRACT.md](CONTRACT.md) §2 |

JSON schema（version 1）见源码头注释；字段映射见 [CONTRACT §4](./CONTRACT.md#4-编解码契约)。

## 3. 典型用法

```pascal
uses code888.workspace.worktree.store;
Store := TWorktreeStore.Create(RepoRoot);
if Store.Load(Entries) then ...;
Store.Upsert(E); Store.Touch(Id);
```

## 4. 依赖与边界

- `core.base/exception/fs/json/json.value/json.builder/time.cpu` + `core.text`（实现段）；禁 libgit2 直链。
- 消费方：`workspace/worktree`、`workspace/restore`（只读）、cli。IO 限 `.code888/` 内。
- 身份字段 id/path 皆空 → 压实（fail-closed）；其余缺失走缺省（旧文件可读）。

## 5. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | 公开表面、不变量、编解码契约（改代码前必读） |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 位置、对账/GC 数据流、与 worktree 交界 |
| [tests/focused-gate.md](tests/focused-gate.md) | 门测试与覆盖对照（含与 test-worktree 分工） |
| [../../module-registry.md](../../module-registry.md) | worktree.store 行：Truth source-contract |
---

本文件作为 worktree.store 层导航。后续所有模块契约都必须与此对齐。
