# worktree.store ARCHITECTURE.md

> code888/workspace.worktree.store — 位置、数据流与交界

## 1. 模块位置

```
core.fs / json / time.cpu (+ text 实现段)
      ↑
code888.workspace.worktree.store   （L3，.code888/ 自包含持久化）
      ↑                     ↑
workspace/worktree      workspace/restore（只读）· cli（装配）
```

`check-modules` 同层 L3 互用合法；禁 libgit2 直链（git 面归 `workspace/git`）。

## 2. 数据流

```
内存条目[] ⇄ BuildJson/ParseJson ⇄ worktrees.json（WriteAtomic）
Upsert/Delete/Touch = Load → 改内存 → Save（读-改-写；并发由调用方串行，见 workspace）
RebuildFromDisk：.code888/worktrees/ 目录 × .git/worktrees/ 注册 → 重建（disk-scan 兜底）
GC：last_accessed_at + kind TTL（MaybeAutoGc 经 meta stamp 节流）
RefreshOnBoot：注册表 × 磁盘 × git 三方对账 → TRefreshResult（stale 删 / orphan 报 / prune 数）
Snapshot/Rehydrate：条目 + HEAD ref → snapshots/<id>.json（崩溃恢复，HEAD 校验 fail-closed）
LogEvent：JSONL 追加 worktrees.log（level/event/payload）
Meta：worktrees.meta.json 轻 KV（throttle stamp 等）
```

## 3. 邻层交界

| 邻模块 | 关系 | 约束 |
|--------|------|------|
| `workspace/worktree` | 生命周期拥有方，Create/Remove/Apply 经 Store 持久化 | 并发串行由上层保证 |
| `workspace/restore` | 只读恢复装配 | 不写 Store |
| `workspace/git` | git 侧 worktree 清单（对账输入） | Store 不直链 git 实现 |
| `worktree.util` | liveness 扫描原语 | GC 判定调用方组合 |

## 4. 失败与恢复矩阵

| 场景 | 行为 | 依据 |
|------|------|------|
| 文件不存在 | 空注册表 True | §3 |
| version 缺失/未来 | False | §3.1 |
| 坏条目 | 压实，True | §3.2 |
| 读写异常 | WARN 日志 + False | §3.6 |
| 快照 HEAD 不符 | fail-closed 不恢复 | test-worktree S34 |

## 5. 变更流程

1. 改语义 → 2. 同步模块门测（先红）→ 3. 跑 `test_worktree`（53 条目集成）→
   4. 全量门测 → 5. ROADMAP §8。
