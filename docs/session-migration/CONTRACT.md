# session.migration CONTRACT.md

> code888/session.migration — 变更随迁契约（session 域 L3 叶）
> 主源：随迁写路径唯一断言；执行入口 [remediation](../remediation.md) T1/T6。

## 1. 模块职责

会话跨目录迁移时的变更随迁（capture/apply/discard + Move 编排）。
实现 `src/code888.session.migration.pas`；门面 `code888.session` 一行
`inline` 转发（`src/code888.session.pas:124,283-285`）。
依赖 core（`fs/git.base/git.intf/text.builder/text.view/encoding/json`）
+ `session.core/project` + `version`（10MB 帽）；零持有 `TSession`。

## 2. 公开接口

```pascal
type TChangeSnapshot = record
  Patch: string;                      // unified patch + 二进制 base64 段连缀
  TrackedPaths: TStringArray;         // capture 时点 tracked 清单
  UntrackedPaths: TStringArray;       // capture 时点 untracked 清单
end;

type TSessionMoveOutcome = (smoMoved, smoMovedSourceDirty, smoFailed);

function CaptureChangeSnapshot(const AMgr: IGitManager; const ADir: string): TChangeSnapshot;
procedure ApplyChangeSnapshot(const AMgr: IGitManager; const ADir: string; const ASnap: TChangeSnapshot);
procedure DiscardChangeSnapshot(const AMgr: IGitManager; const ADir: string; const ASnap: TChangeSnapshot);
function MoveSession(const AHome: string; const ARegistry: TProjectRegistry;
  const ASrcWorkspaceKey, ASessionId, ADstRoot: string; AWithChanges: Boolean = False): Boolean;
function MoveSessionWithChanges(const AHome: string; const ARegistry: TProjectRegistry;
  const AGit: IGitManager; const ASrcWorkspaceKey, ASessionId, ADstRoot, ASrcDir: string): TSessionMoveOutcome;
```

## 3. 不变量

1. **三段式顺序冻结**：capture（源）→ apply（目标）→ Move（档案）→
   discard（源）。同目标跳三段；apply 拒则源保留；Move 拒则目标侧
   discard 回滚；源 discard 失败为事后警告（`smoMovedSourceDirty`），不回滚。
2. **scope 相对化**：`Scope=PathRelative(RepoRoot, ADir)`；diff/status 均按
   scope 过滤（`Scope + '/'` 前缀），全仓 scope 为 `.` 不过滤。
3. **宿主回填守卫**：`DiscoverRepository` 上浮根与 `ADir` 不一致时按
   gitfile/目录存在性回填或判非仓（`139-189`），纯暂存误判按非仓分型。
4. **index=preserve**：discard 约定只恢复工作区、staged 保留；
   实现经 core `CheckoutPaths('HEAD', TrackedPaths)`——core 侧是否含
   index 重置以 T6 复核为准 `[未验证]`。
5. **untracked=remove**：discard 按 capture 时点 `UntrackedPaths` 快照直删
   （不重扫）；**ignored 不动**（capture 跳过 `gsIgnored`，ignored 永不进清单）。
6. **10MB 熔断冻结**：`CODE888_SESSION_PATCH_MAX_BYTES = 10 * 1024 * 1024`
  （`src/code888.version.pas:34`）；tracked patch、tracked 单文件、
   untracked 单文件、总 patch 四处熔断，分型 `capture-too-large`。
7. **二进制对称冻结（T6 已落地）**：tracked 与 untracked 二进制同策略——
   走 `CBinPatchMark/CBinDeleteMark` base64 全量段、apply 剥离直接落盘；
   空文件走文本腿（`@@ -0,0` 空 patch 由 `ApplyPatch` 落盘）；分型保留
   `capture-binary` 仅作历史兼容（现不再触发），`capture-too-large` 不变。
8. **空输入幂等**：`Apply` 空 patch 直接返；`Discard` 空清单直接返。
9. **目标 dirty 前置拒**：apply 前快照触及路径在目标侧有任何未提交状态
   即拒（分型 `apply-dirty`），不覆盖他人修改。
10. **Apply 消歧**：`Apply` 一词指 `workspace/worktree` 的
    `TWorktreeLifecycle.Apply(AMode)`（L1/L2/L3 策略应用，主源见
    [worktree CONTRACT](../workspace/worktree/CONTRACT.md)）；
    跨目录落盘一律称 `ApplyChangeSnapshot`（主源即本文件），两处互链，
    禁止混称。

## 4. 错误契约

- 全族 `ESessionOpFailed`，`CreateEx(Msg, Recovery)` 第二参数即分型：
  `capture`（无 manager/非仓）、`capture-too-large`（四处 10MB 熔断）、
  `capture-binary`（历史保留：T6 前 untracked 二进制拒因，现对称 base64 全量段已不再触发）、`apply`（无 manager/非仓）、
  `apply-dirty`（目标触及路径脏，tracked/untracked 各一形）、
  `apply-conflict`（二进制段损坏/超限/写失败、`ApplyPatch` 失败转译）、
  `discard`（无 manager/非仓）。
- `MoveSessionWithChanges` 返回三态代替抛错：
  `smoMoved`（全成）、`smoMovedSourceDirty`（move 成、源残留）、
  `smoFailed`（未搬成）。

## 5. 开发契约

- 补丁只增快照字段/分型，不跨模块塞逻辑；通用 git 能力反哺 core。
- 改磁盘/快照语义先改本 CONTRACT，再改实现与门测。
- 三仓对照只写借鉴/拒绝/理由，实现不 `uses` 对照仓。
