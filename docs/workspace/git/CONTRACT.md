# workspace/git CONTRACT.md

> code888/workspace/git — **nextpas.core.git 之上的**结构化 Git 语义（Phase 0）  
> **D11**：不直链 libgit2；句柄与绑定在 **core.git** 内。

## 1. 模块职责

向 agent 域暴露 **结构化** Status / Diff / Commit 等只读语义。  
实现 `uses`（穷举，按 `src/code888.workspace.git.pas:12-17,118-121` 实际如实写）：
interface 段 `nextpas.core.base` / `nextpas.core.git`（门面）/
`nextpas.core.git.base`（状态/差异类型）/ `nextpas.core.git.libgit2`
（**仅** factory 注册 `initialization`，无直接 FFI 调用）/
`nextpas.core.exception`（基础/错误）；
implementation 段 `nextpas.core.fs` / `nextpas.core.path` /
`nextpas.core.text`（`GitMainRoot` 的 gitfile 纯 Path 归一所致，零进程；
T5 已消 CLI，本节即回退后形态）。

**不负责**：libgit2 FFI、进程 `git` CLI 主路径（若 core 提供 CLI fallback，仍经 core，不经本模块再开旁路）。

## 2. 公开接口

```pascal
type GitStatusEntry = record
  path     : string
  index    : GitStatusKind
  workdir  : GitStatusKind
end;

type GitDiffFile = record
  oldPath   : string
  newPath   : string
  status    : TGitDiffStatus  // core.git.base 展示子集，非 libgit2
  additions : integer
  deletions : integer
  hunks     : array of Hunk
end;

type GitDiff = record
  files : array of GitDiffFile  // 一等分片，新代码用此归因
  hunks : array of Hunk         // 扁平兼容视图（Files[].Hunks[] 拼接，保留一版）
end;
// hunks 来自 core IGitRepositoryExt.DiffWorkingTreeEx(ref, DefaultGitDiffOptions)
// （tree-to-workdir_with_index），扁平视图与 Files 同源单次预分配拼接；
// 每行 Lines[.] 首字符为 diff 前缀（' '=上下文 / '+'=新增 / '-'=删除）。
// 非法 ref（如 not-a-ref-xyz）→ EGitError 前缀 invalid-ref（TC-EDGE-003）。

// M5+（2026-08-15）：树间参数化 diff（T2 起经 DiffWithOptions 单源）
// DiffEx(AOldRef, ANewRef, AUnified, APaths)：
//   AUnified<0 = 默认 3 行上下文；APaths 空 = 不过滤；Files 分片 + 扁平 hunks 同 Diff。
//   AOldRef/ANewRef 为 revparse 规范（commit/branch/tag/hash）。
//   非法 ref 对 → EGitError 前缀 invalid-ref。
// T7.4 L1（2026-11-13）：工作区参数化 diff（ref vs 工作区 + index，`git diff <ref>` 语义）
// DiffWorkdir(ARef, AUnified, APaths)：
//   AUnified<0 = 默认 3；APaths 空 = 不过滤；其余与 DiffEx 同形（Files + 扁平 hunks）。
//   编辑器 gutter 用 unified=0 + 单文件过滤（行号可直接当 0-based 行索引）。
// Status 经 StatusDetailed 单源（DefaultGitStatusFilter，与 IsClean 同口径）；
// Diff 经 DiffWorkingTreeEx + DefaultGitDiffOptions；旧口 StatusEntries/DiffWorkingTree
// 在本模块零调用（check-modules 门禁；新代码用 DiffWorkdir）。

// M5+（2026-08-15）：逐行归属（透传 core TGitBlame，路径/无历史 → 空 hunks 非异常）
// Blame(path) : nextpas.core.git.base.TGitBlame
//   Hunks[].FinalCommitId / OrigCommitId 为 40-hex；OrigPath 为归属文件。
// T7.4 L2（2026-11-13）：单行归属 BlameLine(path, line1Based, out info)
//   info = TGitBlameLineInfo{Found, CommitId(40hex), Author(core AuthorString),
//   Summary(core ShortMessage)}；一次全文件 blame + 按 commit 取元信息。
//   越界/无历史/坏路径/后端失败 → False（不抛）。实测慢（3k 行 ~2.4s），
//   调用方必须放异步 worker。

type GitCommit = record
  id      : string  // 小写 40hex（与 core 对齐）
  message : string
  author  : string
  date    : string  // 留空：core 暂无时间格式化门面，反哺队列，不在仓内第二套格式化
end;
// Log(ACount)：ACount<=0 返空；空仓无 HEAD 返空；其余 RevWalk 异常转 EGitError
//   前缀 backend（空与错可分）。过渡版号 v0.9：失败由静默空数组收紧为抛错。
// IsClean 冻结三句：untracked 计入 dirty、ignored 不计入、staged 计入；
//   实现显式组装 DefaultGitStatusFilter 走 StatusDetailed（与 Status 同一单源），
//   不直委托 core IsClean（实测 libgit2 后端 IsClean 经 Status 字符串表会计入
//   ignored，口径不同，探针证据见 T3）。

// IGitRepository：本模块对外仓库句柄（内部委托 core.git，不暴露 libgit2 指针）
//   Diff(ARef) / DiffEx(AOldRef, ANewRef, AUnified, APaths) / DiffWorkdir(ARef, AUnified, APaths) / Blame(APath) / BlameLine(APath, ALine, AInfo) / Log / Status / IsClean / Close
//   错误收敛：Closed 句柄再调任一方法 → EGitError 前缀 closed:（EnsureOpen 前置）；
//   Status / IsClean / Blame / Path 无 ref 参数，后端失败收敛 backend:（不套 invalid-ref）；
//   Diff / DiffEx 非法 ref 收敛 invalid-ref:；其余后端失败收敛 backend:。

// 纯函数：core TGitStatusFlags -> 双视角分类（表序即优先级，conflicted 首位；
//   ignored 仅 workdir 侧可见；空集 -> gskNone）
// FlagToIndexKind(F) / FlagToWorkdirKind(F) : TGitStatusKind

// 只读发现面（tui 装配点等经本包装查仓库身份，不直连 core.git）：
// GitDiscoverRepository(AStartPath) : string
//   向上查找 .git，命中返回仓库根，否则 ''（空入参/初始化失败/core 异常 → ''，不抛）。
// GitIsRepository(APath) : Boolean
//   Discover 非空即真（含 worktree）；语义 = core IsRepository 的 fail-closed 包装。
```

## 3. 不变量

1. **只通过 nextpas.core.git 系**访问仓库（§1 穷举表）；禁止本模块 `uses` libgit2 直接调用 / 直接 spawn git 当正式路径（T5 已消 `GitMainRoot` CLI：现 gitfile 纯 Path 归一零进程）
2. `Close` 冻结为幂等 no-op：第二次 `Close` 为 no-op，不抛；`Close` 后其余方法再调 → `EGitError`（前缀 `closed:`）
3. Commit ID 冻结为小写 40hex（全长 OID，与 core `OIDString` 对齐）
4. `Apply` 两义消歧：本模块无 `Apply`；worktree 生命周期 `Apply(AMode)` 主源见 [worktree CONTRACT](../worktree/CONTRACT.md)，跨目录落盘 `ApplyChangeSnapshot` 主源见 [session-migration CONTRACT](../../session-migration/CONTRACT.md)，两处互链，禁止混称
5. 改前读本 CONTRACT + bridge

## 4. 错误契约

- 仓库不存在等 → `EGitError`（或 core 错误上的 agent 包装）
- `EGitError` 消息前缀冻结四种之一：`not-a-repository:` / `closed:` /
  `invalid-ref:` / `backend:`（门测逐种一例；Close 幂等 no-op 不抛）
- 通用 git 能力缺口 → **反哺 nextpas.core.git**，不在本模块重写绑定  

## 6. 闭环裁决书（T8，G13 无悬空）

`status → diff shards（Files 一等 + capped/行帽由消费方）→ commit 信息
（`Log` 只读）→ branch 信息（`CurrentBranch` 只读薄透）→ stash / push /
merge / rebase` 逐项去向如下；写操作（commit / stash / push / merge /
rebase / 智能提交 / 自动 stash）一律书面 defer（理由：门面只读不变量 +
worktree lifecycle 归属；触发条件：独立 Phase 立项 + CONTRACT 修订 +
门测先行），不得 silently 塞进 Status。

```pascal
function CurrentBranch: string;
// core IGitRepository.CurrentBranch 薄透（libgit2 head 解析；空仓返回 ''；
// detached 返回 core 短名 'HEAD'，门面如实透传不改写；core 抛错转 backend 前缀）。
// 门面不做默认分支回退链（codex 三级/opencode 顺序均不取，
// 理由：回退链是装配策略，非门面语义；需要方在 worktree/tools 侧显式 fallback）。
```

## 7. 开发契约

- 补丁不跨模块  
- 不把 libgit2 类型泄漏进 code888 公开 API  

---

本文件作为 workspace/git 稳定契约。
