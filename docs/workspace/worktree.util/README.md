# worktree.util/README.md

> **状态**：Truth source-contract · 门测 `make test-worktree-util` · 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../../plans/ROADMAP.md`](../../plans/ROADMAP.md) §1.3
> code888/workspace.worktree.util — 无状态工具函数（L3，P7 从 worktree god-unit 拆出）

## 1. 模块职责

只放与 lifecycle/store 状态无关的纯函数：随机后缀、`/proc` 扫描、路径批量检查、工具路径单点解析。
三仓对照：opencode `live_process_cwds` / grok `is_guarded`。

## 2. 公开入口

| 入口 | 说明 | 文档 |
|------|------|------|
| `RandomHex8` | 8 位随机十六进制后缀（OS 熵播种，不依赖 crypto） | [CONTRACT.md](CONTRACT.md) §2 |
| `ScanProcCwds` | 一次性扫描 `/proc` 收集全部进程 cwd；失败 False（fail-closed） | [CONTRACT.md](CONTRACT.md) §2 |
| `IsWorktreePathInCwds` | 批量前缀检查（语义与旧 `IsWorktreeInUse` 一致） | [CONTRACT.md](CONTRACT.md) §2 |
| `ResolveToolPath` / `GitExecutablePath` / `DfExecutablePath` | env 覆盖 → PATH → 兜底；首次后缓存；全失败回原名 fail-loud | [CONTRACT.md](CONTRACT.md) §2 |

## 3. 典型用法

```pascal
uses code888.workspace.worktree.util;
if ScanProcCwds(Cwds) and IsWorktreePathInCwds(Cwds, WtPath) then ...;
Git := GitExecutablePath;
```

## 4. 依赖与边界

- `core.base/fs/math.random/os.env/platform.random/process`；禁自研 RNG/熵源；禁 SysUtils。
- 无状态（除工具路径进程级缓存）；调用方：`workspace/git`、`workspace/worktree`。
- 空扫描不可能：成功恒非空，否则 False（2026-09-11 core readlink 取 `/proc` 长度恒 0 实证，见 CONTRACT §4）。

## 5. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | 公开表面、不变量、fail-closed 政策（改代码前必读） |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 位置、调用关系 |
| [tests/focused-gate.md](tests/focused-gate.md) | 门测试与覆盖对照 |
| [../../module-registry.md](../../module-registry.md) | worktree.util 行：Truth source-contract |
---

本文件作为 worktree.util 层导航。后续所有模块契约都必须与此对齐。
