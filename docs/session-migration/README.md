# session.migration README.md

> **状态**：DONE · 门测 `make e2e-move-changes` · 权威 CONTRACT · 进度 ROADMAP §1.3（M2 session 域 L3 叶）
> code888/session.migration — 会话变更随迁三段式（capture → apply → Move → discard）
> 位置注记：本四件套落 `docs/session-migration/`（与单元 `code888.session.migration`
> 同名对照，避免与 `docs/session/` 会话核心混淆；`physical-isolation-decision`
> 只管 `src/` 平铺/目录双模，不管 `docs/` 布局；`module-registry` 无
> `session.migration` 独立行，本模块为 session 域 L3 叶）。
> 主源：本文档为随迁写路径主源；git 读语义主源见
> [workspace/git](../workspace/git/CONTRACT.md)；执行总入口为
> [remediation](../remediation.md) T1/T6。

## 1. 模块职责

`code888.session.migration` 是会话跨目录迁移时的**变更随迁**唯一入口：
把源目录未提交变更搬到目标目录，再搬会话档案，最后清源。
只做 capture/apply/discard + `MoveSession/MoveSessionWithChanges` 编排，
零持有 `TSession`，落盘只经 `nextpas.core.fs/json/git`。

**三段式顺序（冻结）**：`CaptureChangeSnapshot`（源）→
`ApplyChangeSnapshot`（目标）→ `MoveSession`（档案改名+重键）→
`DiscardChangeSnapshot`（源清理）。破坏性操作（discard）排在确认目标
拿到变更之后；实现见 `src/code888.session.migration.pas:622-673`
（`MoveSessionWithChanges`）。

**不做**：worktree lifecycle（`Apply(AMode)` 见
[worktree](../workspace/worktree/CONTRACT.md)，与本模块
`ApplyChangeSnapshot` 消歧互链）；权限裁决；提交/push/merge。

## 2. 核心概念

| 概念 | 说明 |
|------|------|
| `TChangeSnapshot` | `{Patch, TrackedPaths, UntrackedPaths}`（`src/code888.session.migration.pas:22-41`） |
| scope 相对化 | `Scope=PathRelative(RepoRoot, ADir)`；`Opt.Paths=[Scope]`，全仓→`.`（`139-199`） |
| index=preserve | discard 只恢复工作区：`CheckoutPaths('HEAD', TrackedPaths)`，staged 保留（约定；core 侧 index 语义以 T6 复核为准 `[未验证]`） |
| untracked=remove | discard 按 capture 时点 `UntrackedPaths` 快照直删，不重扫（`530-536`）；误删会话迁走后新文件不可能 |
| ignored 不动 | capture 跳过 `gsIgnored`（`285-286`）；ignored 天然不在清单，discard 不碰 |
| 10MB 熔断 | `CODE888_SESSION_PATCH_MAX_BYTES=10MB`（`src/code888.version.pas:34`）；tracked patch/单文件/untracked/总 patch 四处熔断（`221-222,243-244,296-297,342-343`，分型 `capture-too-large`） |
| 二进制 | tracked 二进制走 `CBinPatchMark` base64 全量段、apply 剥离直落盘（`69-70,248-268,424-510`）；untracked 二进制直接拒（`299`，分型 `capture-binary`）；对称策略（拒或 base64 二选一、全链一致）由 T6 裁决，见 [CONTRACT](CONTRACT.md) §3 |
| 错误分型 | `capture / apply / apply-dirty / apply-conflict / discard`（`ESessionOpFailed.CreateEx` 第二参数，见 [CONTRACT](CONTRACT.md) §4） |
| E2E | `scripts/e2e_move_changes.py`（`make e2e-move-changes`；picker 跨 worktree 随迁端到端） |

## 3. 公开入口

| 入口 | 说明 |
|------|------|
| `CaptureChangeSnapshot(AMgr, ADir)` | 源抓快照；非仓/空 patch/超限/二进制各有分型 |
| `ApplyChangeSnapshot(AMgr, ADir, ASnap)` | 空 patch 直接返；目标 dirty 前置拒（`apply-dirty`）；文本走 `ApplyPatch`，失败转 `apply-conflict` |
| `DiscardChangeSnapshot(AMgr, ADir, ASnap)` | 空清单直接返；tracked checkout + untracked 按快照删 |
| `MoveSession / MoveSessionWithChanges` | 档案改名+重键；后者编排三段式并返回 `smoMoved/smoMovedSourceDirty/smoFailed` |

完整不变量见 [CONTRACT](CONTRACT.md)；架构见 [ARCHITECTURE](ARCHITECTURE.md)；
门测见 [tests/focused-gate](tests/focused-gate.md)。

## 4. 三仓对照（只借鉴/拒绝/理由，实现不 `uses` 对照仓）

| 轴 | 借鉴 | 拒绝 | 理由 |
|----|------|------|------|
| opencode `move-session.ts` + `git.ts` | 三段式顺序 + 三错误分型 + scope 相对化 + index=preserve/untracked=remove + ignored 不动 | git CLI 管道（`git diff/apply/checkout/clean` 全 spawn） | 底座纪律：git 面一律走 `nextpas.core`，禁旁路 shell |
| codex | 无变更迁移概念 | 整套缺席 | 无可借，拒（检索无 stash/apply 会话级用法） |
| grok-build | 无证据 | — | 如实录：未检索到跨目录随迁机制，无借 |

设计过程档案见 `docs/plans/git-change-migration.md`（K96–K101 刀序）。

## 5. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT](CONTRACT.md) | 快照形状、不变量、错误分型 |
| [ARCHITECTURE](ARCHITECTURE.md) | 三段式数据流、邻接、Apply 消歧 |
| [tests/focused-gate](tests/focused-gate.md) | capture/apply/discard 门测 |
| [workspace/git](../workspace/git/CONTRACT.md) | 读语义门面（Status/Diff/Log） |
| [worktree](../workspace/worktree/CONTRACT.md) | `Apply(AMode)` 主源（消歧对端） |
| [remediation](../remediation.md) | T1 主源、T6 二进制对称裁决 |
