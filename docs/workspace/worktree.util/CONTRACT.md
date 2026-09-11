# worktree.util CONTRACT.md

> code888/workspace.worktree.util — 无状态工具函数契约（L3）
> Truth **source-contract**。

## 1. 模块职责

无状态纯函数 + 进程级工具路径缓存。不持有 lifecycle/store 状态。

## 2. 公开表面

```pascal
function RandomHex8: string;  // 8 位十六进制，OS 熵播种
function ScanProcCwds(out ACwds: TStringArray): Boolean;  // True=扫描成功
function IsWorktreePathInCwds(const ACwds: TStringArray; const AWtPath: string): Boolean;
function ResolveToolPath(const AEnvVar, AName: string;
  const AFallbacks: TStringArray): string;
function GitExecutablePath / DfExecutablePath: string;
```

## 3. 不变量

1. **空扫描不可能**：`ScanProcCwds=True` 则 `Length(ACwds)>0`；否则 False（fail-closed，调用方视为在用）。
2. **前缀语义**：`IsWorktreePathInCwds` 当且仅当任一 cwd 以 `AWtPath` 为前缀（`Pos(AWtPath,Cwd)=1`），与旧 `IsWorktreeInUse` 一致。
3. **解析顺序**：env 覆盖 → PATH → 兜底按序 → 全失败回 `AName`（fail-loud，不静默空串）。
4. **缓存**：工具路径首次解析后进程内缓存（位置不变假设）。
5. **无状态**：除 §3.4 缓存外无全局写；`RandomHex8` 每次重播种拉伸。

## 4. 错误契约

- `ScanProcCwds=False`：平台不支持（非 Linux）或扫描失败/空扫描 → 调用方 fail-closed，**禁止**当作“无人在用”。
- 已知上游缺陷已反哺修复（2026-09-11 实证 + 合入）：core `platform_file_readlink` 取 lstat size，
  `/proc` 符号链接 size 恒 0 → `Readlink` 回空串致扫描恒空；core 合入 `583fbc5158`
 （size 0 时实读，结果长度为准；小缓冲/单字节契约不变，core 门测 57/0）。
  本模块空扫描转 False 熔断保留为纵深（成功恒非空不变量）。
- `ResolveToolPath` 全失败不抛异常，回 `AName` 让 exec 层报错（信息含工具名）。

## 5. 变更政策

- 改前缀语义/解析顺序/缓存策略 → 先改门测再改实现；GC 消费侧 `test_worktree` 同步跑。
- 新增工具函数须无状态（或论证缓存），并附 pin。

## 6. 升格记录

- 2026-09-11：四件套补齐 + `make test-worktree-util` 5/5 绿 → Truth 由待定升格为
  source-contract；附带修空扫描 fail-open（成功恒空曾误导 GC，改 False 熔断）。
