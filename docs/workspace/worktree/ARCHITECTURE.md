# workspace/worktree ARCHITECTURE.md

> code888/workspace/worktree — 生命周期与策略架构（Phase 0）

## 1. 模块位置

```
Runtime ──WorkspaceCommand──► 父 workspace（逻辑根 / cwd / Event 总线）
                                    │
                    ┌───────────────┼────────────────┐
                    ▼               ▼                ▼
              ★ worktree/         git/          permission/
              状态机+策略        只读门面         Decide
              isolation
              apply_mode
              托管目录
                    │
                    ▼
            nextpas.core.git（worktree 原语）
```

本模块是 workspace 域 L3 子模块，专注：

1. **lifecycle 状态机**（`WorktreeState`）
2. **isolation / apply_mode / materializer 策略**
3. **托管目录** `.code888/worktrees/`

不拥有 cwd；不发布 Agent 可见逻辑根（由父在 Bind 后更新）。

---

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 状态推进 | 合法迁移表；非法 op → OpFailed |
| Create | 在托管前缀下 materialize 工作树 |
| Bind 协作 | 报告 active id/path；父改 LogicalRoot |
| Apply | 按 L1/L2/L3 策略应用；冲突 → NeedsResolve |
| Remove | 清理托管目录与 git worktree 元数据 |
| CancelOp | 中止在途；不隐含杀 Agent、不隐含无请求删已就绪树 |
| List | 扫描托管目录元数据 |

**禁止**：chdir；Decide；直链 libgit2；双 active 绑定；L3 默认开启；Cancel Agent 级联 Remove。

---

## 3. 核心类型

```pascal
type WorktreeState = (
  Detached, Attaching, BoundMain, BoundWorktree,
  CreatingWT, Applying, NeedsResolve, Removing, Gone
);

// S23/S24：amThreeWay（git merge-file --diff3 三方合并）
type ApplyMode = (commits, patch, dirty, three_way);  // L1 / L2 / L3 / L3'

type Isolation = (none, worktree);

type WorktreeCommand = record
  op           : WorktreeOp;
  name         : string;
  ref          : string;
  materializer : string;     // linked | copy | cow | auto
  apply_mode   : ApplyMode;
end;

// 事件：与父 WorkspaceEvent 字段对齐（Progress/Ready/OpFailed/Apply*）
```

### 3.1 类型角色

| 类型 | 角色 |
|------|------|
| `WorktreeState` | 唯一 lifecycle 真值（父 Snapshot 投影） |
| `ApplyMode` | Apply 策略键（D13） |
| `Isolation` | 是否建树（D12 默认 none） |
| `WorktreeCommand` | 状态机输入（源自父 Command） |
| 托管 path | 文件系统约定，非 protocol 类型 |

### 3.2 与 git 类型

Apply 前可消费 `GitStatusEntry` / `GitDiff` 做预览；**写生命周期**不通过 `IGitRepository` 的只读门面冒充。

---

## 4. 数据流

```mermaid
flowchart TD
    CMD[WorktreeCommand] --> SM{状态机}
    SM -->|Create| MAT[materializer]
    MAT --> DIR[写入 .code888/worktrees/id]
    DIR --> CORE[core.git worktree add]
    SM -->|Bind| ACT[设置 active id]
    ACT --> PARENT[父更新 LogicalRoot]
    SM -->|Apply| MODE{apply_mode}
    MODE -->|commits L1| L1[提交应用]
    MODE -->|patch L2| L2[补丁应用]
    MODE -->|dirty L3| L3{配置允许?}
    L3 -->|否| FAIL[OpFailed]
    L3 -->|是| DIRTY[脏同步]
    L1 --> PREV[ApplyPreview]
    L2 --> PREV
    DIRTY --> PREV
    PREV --> RES{冲突?}
    RES -->|是| NR[NeedsResolve]
    RES -->|否| OK[ApplyCompleted]
    SM -->|Remove| RM[Removing → 删托管目录]
    SM --> EV[事件 → 父 Event 总线]
```

### 4.1 Create 时序

```mermaid
sequenceDiagram
    participant P as 父 workspace
    participant W as worktree
    participant C as nextpas.core.git
    participant FS as 文件系统

    P->>W: CreateWorktree(name, ref, materializer)
    W->>W: state=CreatingWT
    W->>P: Progress(phase=create)
    W->>FS: 确保 .code888/worktrees/
    W->>C: worktree_add(managed_path, ref)
    alt 成功
        W->>P: Ready(id, path, base_ref)
        W->>W: 可保持 Creating 完成态供 Bind
    else 失败
        W->>P: OpFailed(op, error, recovery)
        W->>W: 回退 BoundMain/Detached
        W->>FS: 尽力清理半成品
    end
```

### 4.2 Apply L1 主路径

```mermaid
flowchart LR
    A[Apply commits] --> B[收集源树提交集]
    B --> C[预览 ApplyPreview]
    C --> D[应用到目标 ref/main 策略]
    D --> E{成功?}
    E -->|是| F[ApplyCompleted]
    E -->|冲突| G[NeedsResolve]
    E -->|其它| H[OpFailed + recovery]
```

### 4.3 isolation=none 短路

```mermaid
flowchart TD
    Q[需要隔离?] --> I{isolation}
    I -->|none| S[不 Create；沿用当前逻辑根]
    I -->|worktree| C[CreateWorktree 路径]
```

---

## 5. 邻模块交界

| 邻模块 | 方向 | 协议 | 说明 |
|--------|------|------|------|
| [父 workspace](../ARCHITECTURE.md) | ↔ | Command / Event | 控制面与逻辑根 |
| [git](../git/ARCHITECTURE.md) | → 只读 | Status/Diff | 预览与校验 |
| [permission](../permission/ARCHITECTURE.md) | 无 | — | 裁决在工具调用前 |
| `session` | 间接 | active id | 至多一 active |
| `nextpas.core.git` | ↓ | worktree 原语 | 不直链 libgit2 |
| `runtime` | 间接 | 父 Command | 不 chdir |

### 5.1 依赖方向

```
父 workspace → worktree → core.git
                ↘ git（只读）
```

- worktree **禁止** uses runtime/tools/permission
- worktree **禁止** 修改进程 cwd
- module-registry：L3，依赖 nextpas.core.git + workspace 门面，truth=**source-contract**

### 5.2 职责对照

| 能力 | worktree | git | 父 |
|------|----------|-----|-----|
| 状态机 | ✅ | ❌ | 投影 |
| Status 结构 | 消费 | ✅ | 事件 |
| LogicalRoot | 提供 path | ❌ | ✅ 拥有 |
| Decide | ❌ | ❌ | 委托 |

---

## 6. 状态机

与 [CONTRACT.md](CONTRACT.md) `WorktreeState` 一致（纠正旧文档 Idle/Failed 等非契约名）。

```mermaid
stateDiagram-v2
    [*] --> Detached

    Detached --> Attaching : Attach
    Attaching --> BoundMain : 成功
    Attaching --> Detached : OpFailed

    BoundMain --> CreatingWT : CreateWorktree
    CreatingWT --> BoundMain : 失败回退 / CancelOp
    CreatingWT --> BoundWorktree : Ready 且 Bind
    CreatingWT --> BoundMain : Ready 未 Bind（登记托管树）

    BoundMain --> BoundWorktree : BindWorktree(id)
    BoundWorktree --> BoundMain : Bind none / 回主

    BoundWorktree --> Applying : Apply
    BoundMain --> Applying : Apply（策略允许）
    Applying --> NeedsResolve : 冲突
    NeedsResolve --> Applying : 继续解决
    NeedsResolve --> BoundWorktree : 放弃策略（实现定义）
    Applying --> BoundWorktree : ApplyCompleted（保持绑树）
    Applying --> BoundMain : ApplyCompleted（策略回主）
    Applying --> BoundWorktree : CancelOp

    BoundWorktree --> Removing : RemoveWorktree
    BoundMain --> Removing : Remove（指定托管 id）
    Removing --> Gone : 清理完成
    Removing --> BoundWorktree : CancelOp（未删完）
    Gone --> BoundMain : 逻辑根回 main
    Gone --> Detached : 无主

    BoundMain --> BoundMain : RefreshStatus / Trust
    BoundWorktree --> BoundWorktree : RefreshStatus / Trust
```

### 6.1 合法迁移表（摘要）

| 从 \ 到 | 触发 |
|---------|------|
| Detached → Attaching | Attach |
| Attaching → BoundMain | 附着成功 |
| BoundMain → CreatingWT | CreateWorktree |
| CreatingWT → BoundWorktree | Ready+Bind |
| BoundWorktree → Applying | Apply |
| Applying → NeedsResolve | 冲突 |
| Applying → Bound* | ApplyCompleted / CancelOp |
| * → Removing | RemoveWorktree |
| Removing → Gone | 完成 |
| 任意非法 | 保持原状 + OpFailed |

### 6.2 在途与 CancelOp

| 状态 | CancelOp |
|------|----------|
| CreatingWT | 中止；清理半成品；回 BoundMain/Detached |
| Applying | 中止应用；可能留 NeedsResolve 或回绑树 |
| Removing | 中止删除；树可能仍在 |
| 稳态 | 幂等 no-op |

**D16**：Cancel 不杀 Agent；Agent Cancel 不强制 Remove。

---

## 7. 不变量

### 7.1 生命周期与绑定

1. **至多一个 active worktree**
2. **逻辑根 = 当前绑定树**（由父在 Bind 后保证；本模块提供 path）
3. Workspace（父）拥有 cwd；**本模块与 Agent 均不 chdir**
4. **Cancel Workspace op ≠ 丢 Agent**；**Cancel Agent ≠ 丢树**

### 7.2 策略

5. **Subagent 默认 isolation = none**
6. isolation 在 Create 时固定
7. **Apply：L1 commits 主；L2 patch 次；L3 dirty 默认关**
8. materializer ∈ { linked, copy, cow, auto }

### 7.3 托管目录

9. 主路径 worktree **必须**位于 `.code888/worktrees/`
10. Remove 成功后托管目录应清理（尽力；失败 → OpFailed+recovery）
11. 半成品 Create 失败必须尽力清理，避免泄漏

### 7.4 错误

12. `WorktreeOpFailed` **必须**含操作名与**恢复建议**
13. 冲突进入 **NeedsResolve**，并发 ApplyNeedsResolve（或等价）

### 7.5 工程

14. 不直链 libgit2；经 core + 只读 git 门面
15. 改动前读 CONTRACT；通用 worktree 原语反哺 nextpas.core
16. 状态名与 CONTRACT 枚举一致，禁止文档私造 Idle/Failed 作为正式态（可用 OpFailed 事件）

---

## 8. 错误与恢复建议（示例）

| 场景 | recovery 示例 |
|------|----------------|
| 未 Attach 就 Create | 「先 Attach 到仓库根」 |
| 已有 active 再 Bind 另一 | 「先 BindWorktree(none) 或 Remove」 |
| L3 关闭 | 「启用 dirty 策略或改用 commits/patch」 |
| 冲突 NeedsResolve | 「解决冲突后再次 Apply」 |
| 托管目录无写权限 | 「检查 .code888 权限」 |

---

本文件作为 workspace/worktree 架构文档。实现与 focused-gate 必须与 CONTRACT 状态枚举一致。
