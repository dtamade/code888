# workspace/git/README.md

> **状态**：M5 DONE（Status + Diff·Log 首刀收口：DiffEx 参数化 + Blame） · 门测 `make test-git` · 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../../plans/ROADMAP.md`](../../plans/ROADMAP.md) §1.3
> code888/workspace/git — **nextpas.core.git 之上**的结构化 Git 语义（Phase 0）  
> **D11**：不直链 libgit2；句柄与绑定只在 core.git 内。

## 1. 模块职责

`workspace/git` 是 code888 访问 Git 仓库的**唯一结构化门面**。它只 `uses nextpas.core.git`，把 core 能力收成 agent 域只读语义 API，向上层交付 **Status / Diff / Commit** 等**结构类型**，并把错误统一为 **`EGitError`**。

核心职责：

1. **仓库生命周期** — `Open` / `Close`；`IGitRepository` **委托** core.git 句柄（不暴露 libgit2 指针）
2. **Status** — 索引区与工作区状态条目（`GitStatusEntry`）
3. **Diff** — 结构化 hunk 差异（`GitDiff`）
4. **Commit / Log** — 提交元数据列表（`GitCommit`）
5. **错误隔离** — 路径非法、非仓库、句柄已关闭等一律 `EGitError`
6. **CLI fallback 边界** — 主路径经 **core.git**（其内可为 libgit2）；CLI 仅 core 内明确 fallback，本模块不另开旁路

**不做**：

- worktree create/bind/remove（属 [worktree/](../worktree/README.md)）
- 权限裁决（属 [permission/](../permission/README.md)）
- 拥有 cwd / 逻辑根（属 [父 workspace](../README.md)）
- merge / rebase / push 等业务工作流（若通用可反哺 core，agent 工作流不在本模块）
- 按工具名分支或 Agent chdir

---

## 2. 核心概念

### 2.1 IGitRepository（仓库门面）

```pascal
type IGitRepository = interface
  function Status: TArray<GitStatusEntry>;
  function Diff(ref: string): GitDiff;
  function Log(count: integer): TArray<GitCommit>;
  function IsOpen: boolean;
  procedure Close;
end;

// 工厂（伪代码）
function OpenRepository(path: string): IGitRepository;
```

**所有权**：

- 实例**拥有**底层句柄；调用方负责 `Close`
- `Close` 后任何方法 → `EGitError`
- **不可跨线程共享**同一实例（core.git / 底层绑定约束；门面不内置大锁作为默认）

### 2.2 GitStatusEntry

```pascal
type GitStatusKind = (
  Unmodified,
  Added,
  Modified,
  Deleted,
  Renamed,
  TypeChange,
  Untracked,
  Ignored,
  Conflicted
  // 实现可扩展，但门测至少覆盖 Modified/Added/Deleted/Untracked
);

type GitStatusEntry = record
  path    : string;
  index   : GitStatusKind;   // 暂存区相对 HEAD
  workdir : GitStatusKind;   // 工作区相对暂存区
end;
```

### 2.3 GitDiff / Hunk

```pascal
type Hunk = record
  old_start : integer;
  old_lines : integer;
  new_start : integer;
  new_lines : integer;
  header    : string;
  lines     : array of string;  // 可含 +/-/ 前缀约定
end;

type GitDiff = record
  hunks : array of Hunk;
end;
```

Diff 是**结构结果**，不是彩色终端字符串。TUI/工具自行渲染。

### 2.4 GitCommit

```pascal
type GitCommit = record
  id      : string;   // 40 字符小写十六进制（全长 OID）
  message : string;
  author  : string;
  date    : string;   // 实现约定 ISO8601 或 unix；门测固定一种
end;
```

### 2.5 EGitError

```pascal
type EGitError = class(Exception)
  // 必须可区分：NotARepository / Closed / InvalidOid / Backend 等
  // Phase 0 至少：消息非空；仓库不存在可识别
end;
```

所有门面失败路径**禁止**抛裸 `Exception` 而不包装为 `EGitError`（或子类）。

### 2.6 与逻辑根的关系

- git 模块**接收路径参数**（通常是父 Workspace 的 `LogicalRoot` 或 `git_root`）
- **不**自己维护「当前绑定树」
- **不**调用 chdir；相对路径语义由调用方解析后再传入绝对/规范路径

---

## 3. 公开入口

| 入口 | 说明 |
|------|------|
| `OpenRepository(path)` | 打开仓库；失败 `EGitError` |
| `repo.Status` | 返回 `GitStatusEntry` 数组 |
| `repo.Diff(ref)` | 相对 ref 的 `GitDiff` |
| `repo.Log(count)` | 最近 `count` 条 `GitCommit` |
| `repo.Close` | 释放句柄；幂等 Close 可允许第二次 no-op 或第二次仍安全 |
| `repo.IsOpen` | 查询是否仍可用 |

完整不变量见 **[CONTRACT.md](CONTRACT.md)**。架构见 **[ARCHITECTURE.md](ARCHITECTURE.md)**。

Unit 名建议：`code888.workspace.git`。

---

## 4. 典型用法

### 4.1 父 Workspace RefreshStatus

```pascal
var
  repo: IGitRepository;
  entries: TArray<GitStatusEntry>;
begin
  repo := OpenRepository(workspace.LogicalRoot);
  try
    entries := repo.Status;
    // 映射为 WorkspaceEvent.StatusChanged
  finally
    repo.Close;
  end;
end;
```

### 4.2 工具 Read 语义：看 diff

```pascal
repo := OpenRepository(gitRoot);
diff := repo.Diff('HEAD');
// 将 diff.hunks 填入 ToolResult.output（结构化 JSON）
repo.Close;
```

### 4.3 错误处理

```pascal
try
  repo := OpenRepository('/tmp/not-a-repo');
except
  on E: EGitError do
    // 上层 → WorktreeOpFailed 或 ToolResult [Executing]
end;
```

### 4.4 Close 后再用

```pascal
repo.Close;
// repo.Status  → 必须 EGitError（Closed）
```

### 4.5 Commit ID 约定

```pascal
commits := repo.Log(1);
// Length(commits[0].id) = 40
// 仅含 0-9a-f
```

### 4.6 不做的事（反例）

```pascal
// ❌ 在 git 模块内 CreateWorktree
// ❌ 在 Status 里根据工具名过滤
// ❌ chdir(repoPath) 再跑 git CLI 作为主路径（除非显式 fallback 标志）
```

---

## 5. 依赖与边界

```
workspace 父 / tools / worktree（只读查询）
        ↓  Open / Status / Diff / Log
   workspace/git（本模块）
        ↓
   nextpas.core.git  →  libgit2
   （可选 CLI fallback，非默认）
```

| 邻模块 | 方向 | 说明 |
|--------|------|------|
| [父 workspace](../README.md) | ← 调用 | RefreshStatus、快照 git_root |
| [worktree/](../worktree/README.md) | ← 可选只读 | Apply 前 Status/Diff；**不**经 git 做 lifecycle 写 |
| [permission/](../permission/README.md) | 无直接 | 裁决不经过 git |
| `tools` | ← 调用 | Git Status/Diff 类语义工具 |
| `runtime` | 间接 | 只经 WorkspaceCommand / 工具 |
| `nextpas.core.git` | ↓ | 底层绑定；通用能力反哺 |

**依赖方向**：

- 本模块 **允许** nextpas.core.git
- **禁止**依赖 runtime / session / tools / permission 实现
- **禁止**向上拥有 Workspace cwd

### 5.1 补丁规则

1. 先读 [CONTRACT.md](CONTRACT.md)
2. 只加门面方法/结构字段，不塞 agent 工作流
3. 新错误类型应落在 `EGitError` 族
4. 若能力与 agent 无关 → 反哺 `nextpas.core.git`

### 5.2 反哺候选（core.git 缺口）

| 缺口 | 影响 | 临时处理 |
|------|------|----------|
| `git_diff_*` 未绑定到 facade | `Diff(ref)` 无法返回 hunks | 返回空 `GitDiff`（不崩溃）；core 补 diff facade 后填充 |
| `IGitCommit` 无 `ParentOID(idx)` / revwalk | `Log(count)` 无法遍历历史 | 仅返回 HEAD commit（1 条）；core 补 revwalk 后扩展 |
| `DateTimeToStr` 未登记为本模块依赖 | `GitCommit.Date` 无法格式化 | 留空；时间信息由 `AuthorString` 携带 |

---

## 6. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | 公开类型、不变量、EGitError |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 门面位置、数据流、邻接、不变量 |
| [tests/focused-gate.md](tests/focused-gate.md) | Open/Status/Diff/Log/Close 门测 |
| [../README.md](../README.md) | 父编排与逻辑根 |
| [../worktree/README.md](../worktree/README.md) | lifecycle；本模块只读配合 |
| [../permission/README.md](../permission/README.md) | 裁决边界（互不侵入） |
| [../../design-conventions.md](../../design-conventions.md) | D11：只 uses core.git，不直链 libgit2 |
| [../../nextpas-core-bridge.md](../../nextpas-core-bridge.md) | core.git 路径与反哺 |
| [../../module-registry.md](../../module-registry.md) | workspace/git L3 focused-runtime（D11） |
| [../../protocol/README.md](../../protocol/README.md) | 上层 Event/Tool 载荷形状 |

---

本文件作为 workspace/git 导航。类型名与 [CONTRACT.md](CONTRACT.md) 一致；与父模块及兄弟模块互相链接。
