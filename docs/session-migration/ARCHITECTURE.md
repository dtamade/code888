# session.migration ARCHITECTURE.md

> code888/session.migration — 随迁架构（session 域 L3 叶）

## 1. 模块位置

```
picker / cli ── MoveSessionWithChanges ──→ session.migration（本模块）
                                                    │ capture/apply/discard
                                                    ↓
                                    nextpas.core.git（IGitManager/IGitRepositoryExt）
                                    WorkdirPatchText / ApplyPatch / CheckoutPaths
                                                    │
                                        session.core/project（守卫/重键）
```

- **上**：picker（Ctrl+T 随迁 toggle）、cli、`runtime.hosts` 编排调用。
- **下**：仅 core git/fs/encoding/json + `session.core/project`；不经
  `workspace/git` 只读门面（写路径直调 core 薄适配，T5 逐点裁决前现状如实）。
- **横向**：不依赖 worktree lifecycle；`Apply`（worktree）与
  `ApplyChangeSnapshot`（本模块）为两义，见 [CONTRACT](CONTRACT.md) §3.10
  与 [worktree](../workspace/worktree/CONTRACT.md) 互链。

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| capture | scope 过滤 diff + patch 单源 + untracked 逐文件拼 hunk + 二进制段/熔断 |
| apply | 空 patch 早返 + 目标 dirty 守卫 + 二进制段剥离落盘 + 文本 `ApplyPatch` |
| discard | tracked `CheckoutPaths` + untracked 按快照直删 |
| Move 编排 | `MoveSessionWithChanges`：同目标跳三段→capture→apply→Move→源 discard；残留复检三态 |

**禁止**：worktree create/bind/remove；权限裁决；commit/stash/push/merge；
静默覆盖目标未提交修改。

## 3. 数据流

```mermaid
flowchart TD
    SRC[源目录 ADir] --> CAP[CaptureChangeSnapshot]
    CAP -->|scope 相对化| D[DiffWorkingTreeEx HEAD + WorkdirPatchText]
    CAP -->|StatusEntries untracked| U[untracked hunk 拼装]
    CAP --> SNAP[TChangeSnapshot]
    SNAP --> AP[ApplyChangeSnapshot @目标]
    AP -->|dirty 守卫| G{目标触及路径干净?}
    G -->|否| AD[apply-dirty 中止 源保留]
    G -->|是| W[二进制直落盘 + ApplyPatch]
    W --> MV[MoveSession 档案改名重键]
    MV -->|拒| RB[目标 discard 回滚]
    MV -->|成| DS[DiscardChangeSnapshot @源]
    DS --> RC[二次 capture 复检]
    RC --> OUT[smoMoved / smoMovedSourceDirty / smoFailed]
```

### 3.1 capture 双引擎

tracked 走 core `WorkdirPatchText` 单源连缀（`220-226`）+ `DiffWorkingTreeEx`
文件清单（`200-219`）；二进制腿（空 hunk）追加 base64 全量段（`228-269`）；
untracked 走 `StatusEntries` 清单逐文件读字节拼 `new file` hunk（`272-341`），
NUL 即 base64 全量段（T6 对称已落地，见 CONTRACT §3.7；旧“不对称拒”已作废）。

### 3.2 apply 双引擎

行切分（`399-420`）→ 二进制段剥离落盘（`424-510`，损坏/超限/写失败→
`apply-conflict`）→ 文本段 `ApplyPatch`（`504-510`，`EGitError` 转
`apply-conflict`）。`ApplyPatch` 整包校验语义（K97 探针）+ 目标 dirty
前置守卫（`376-397`，L2 全量 scope 同族熔断见 T7 `[未验证]`）。

## 4. 邻模块交界

| 邻模块 | 方向 | 协议 | 说明 |
|--------|------|------|------|
| picker/cli | ←调用 | MoveSessionWithChanges | Ctrl+T toggle；`session_moved` changes 审计 |
| session.core/project | ↓ | Move/守卫 | 改名原子性（B27）、宿主回填、同项目守卫 |
| core.git | ↓ | IGitManager/Ext | 薄适配直调（T5 裁决前现状） |
| workspace/git | 无 | — | 读门面；写路径不经（口径见 T5） |
| worktree | 无 | 消歧互链 | Apply 两义各指对方主源 |
| e2e_move_changes.py | 验证 | pty E2E | `make e2e-move-changes` |

## 5. 不变量（架构侧复述，断言以 CONTRACT 为准）

1. 三段式顺序 capture→apply→Move→discard，破坏性最后。
2. scope 相对化 + 宿主回填守卫 + index=preserve/untracked=remove + ignored 不动。
3. 10MB 熔断 `CODE888_SESSION_PATCH_MAX_BYTES` 四处。
4. 错误分型 capture/capture-too-large/apply/apply-dirty/apply-conflict/discard（capture-binary 历史保留，现不再触发）。
5. `Apply` 消歧互链（worktree 主源 ↔ 本模块主源）。
