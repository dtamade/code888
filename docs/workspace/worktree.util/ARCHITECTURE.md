# worktree.util ARCHITECTURE.md

> code888/workspace.worktree.util — 位置与调用关系

## 1. 模块位置

```
core.fs / os.env / process / platform.random / math.random
      ↑
code888.workspace.worktree.util   （L3，无状态叶）
      ↑                     ↑
workspace/git            workspace/worktree（GC liveness / 路径解析）
```

`check-modules` 同层 L3 互用合法；零其它 code888 依赖。

## 2. 调用关系

- GC 路径：`ScanProcCwds`（一次全量）→ 批内复用 → `IsWorktreePathInCwds`（逐条目前缀检查）。
- 装配路径：`GitExecutablePath`/`DfExecutablePath`（进程缓存）替代散落硬编码（`/usr/bin/git` 等）。
- 失败流向：一律 Boolean/空值，不抛异常；fail-closed 语义由调用方承载（见 CONTRACT §4）。

## 3. 设计说明

- `/proc` 扫描每批一次（GC 驱动），不在热路径逐条读链接。
- 工具路径缓存进程级：工具安装位置运行时不变假设；env 覆盖每次重读（测试可注入）。
- 非 Linux 无 `/proc`：False 占位，macOS libproc 扩展点已在源码注释登记。

## 4. 变更流程

1. 改语义 → 2. 同步模块门测（先红）→ 3. 跑 `test_worktree`（GC 消费侧）→
   4. 全量门测 → 5. ROADMAP §8。
