# workspace/git CONTRACT.md

> code888/workspace/git — **nextpas.core.git 之上的**结构化 Git 语义（Phase 0）  
> **D11**：不直链 libgit2；句柄与绑定在 **core.git** 内。

## 1. 模块职责

向 agent 域暴露 **结构化** Status / Diff / Commit 等只读语义。  
实现 `uses`（穷举，2026-09-08 收敛）：`nextpas.core.git`（门面）+
`nextpas.core.git.base`（状态/差异类型）+ `nextpas.core.git.libgit2`
（**仅** factory 注册 `initialization`，无直接 FFI 调用）+
`nextpas.core.base` / `nextpas.core.exception`（基础/错误）；
**不** `uses` 其它 code888 单元（纯底座，protocol 亦无依赖）。

**不负责**：libgit2 FFI、进程 `git` CLI 主路径（若 core 提供 CLI fallback，仍经 core，不经本模块再开旁路）。

## 2. 公开接口

```pascal
type GitStatusEntry = record
  path     : string
  index    : GitStatusKind
  workdir  : GitStatusKind
end;

type GitDiff = record
  hunks : array of Hunk
end;
// hunks 来自 core IGitRepositoryExt.DiffWorkingTree(ref)（tree-to-workdir_with_index），
// 扁平拼接所有变更文件的 hunks；每行 Lines[.] 首字符为 diff 前缀（' '=上下文 / '+'=新增 / '-'=删除）。
// 非法 ref（如 not-a-ref-xyz）→ EGitError（TC-EDGE-003）。

// M5+（2026-08-15）：树间参数化 diff
// DiffEx(AOldRef, ANewRef, AUnified, APaths)：
//   AUnified<0 = 默认 3 行上下文；APaths 空 = 不过滤；扁平 hunks 同 Diff。
//   AOldRef/ANewRef 为 revparse 规范（commit/branch/tag/hash）。

// M5+（2026-08-15）：逐行归属（透传 core TGitBlame，路径/无历史 → 空 hunks 非异常）
// Blame(path) : nextpas.core.git.base.TGitBlame
//   Hunks[].FinalCommitId / OrigCommitId 为 40-hex；OrigPath 为归属文件。

type GitCommit = record
  id      : string
  message : string
  author  : string
  date    : string
end;

// IGitRepository：本模块对外仓库句柄（内部委托 core.git，不暴露 libgit2 指针）
//   Diff(ARef) / DiffEx(AOldRef, ANewRef, AUnified, APaths) / Blame(APath) / Log / Status / IsClean / Close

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

1. **只通过 nextpas.core.git 系**访问仓库（§1 穷举表）；禁止本模块 `uses` libgit2 直接调用 / 直接 spawn git 当正式路径  
2. 对外句柄关闭后不可再用  
3. Commit id 为约定十六进制字符串（与 core 对齐）  
4. 改前读本 CONTRACT + bridge  

## 4. 错误契约

- 仓库不存在等 → `EGitError`（或 core 错误上的 agent 包装）  
- 通用 git 能力缺口 → **反哺 nextpas.core.git**，不在本模块重写绑定  

## 5. 开发契约

- 补丁不跨模块  
- 不把 libgit2 类型泄漏进 code888 公开 API  

---

本文件作为 workspace/git 稳定契约。
