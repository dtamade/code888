# focused-gate.md

> code888/workspace/git — 单元门测试（Phase 0）

## 目标

验证 **core.git 之上的门面 + 结构类型 + EGitError**（不直链 libgit2），对齐 [CONTRACT.md](../CONTRACT.md) 与 [ARCHITECTURE.md](../ARCHITECTURE.md)。

本门确保：

- `IGitRepository` / `GitStatusEntry` / `GitDiff` / `GitCommit` 可编译且字段齐全
- Open/Status/Diff/Log/Close 行为符合所有权与 Closed 不变量
- Commit ID 40 hex；仓库不存在 → `EGitError`
- 无 chdir、无 worktree lifecycle、无按工具名分支
- 主路径为 core.git 门面语义；不把 CLI 当隐式默认；禁止直链 libgit2

## 前置条件

- 可编译 `code888.workspace.git`
- 测试用临时 git 仓库夹具（或 core 桩返回结构数据）
- 不依赖真实远程网络
- 已读 CONTRACT §3–§4

---

## 1. 编译测试

**TC-COMPILE-001**：git 模块独立编译

| 输入 | 预期 |
|------|------|
| 编译 `code888.workspace.git` | 成功 |

**TC-COMPILE-002**：核心类型符号

| 输入 | 预期 |
|------|------|
| `GitStatusEntry`, `GitDiff`, `GitCommit`, `IGitRepository`, `EGitError` | 均可解析 |

**TC-COMPILE-003**：无上层 agent uses

| 输入 | 预期 |
|------|------|
| uses 审查 | 无 runtime/session/tools/permission/cli |

**TC-COMPILE-004**：门面方法存在

| 输入 | 预期 |
|------|------|
| Status / Diff / Log / Close | 接口或等价 API 可调用 |

---

## 2. 核心功能测试

**TC-FUNC-001**：Open 合法仓库

| 输入 | 预期 |
|------|------|
| 临时 git 仓库 path | 返回可用 `IGitRepository`；`IsOpen=true`（若有） |

**TC-FUNC-002**：Status 结构

| 输入 | 预期 |
|------|------|
| 修改一文件未暂存 | 至少一条 `GitStatusEntry`；`path` 非空；workdir 反映 Modified/Untracked 等 |

**TC-FUNC-003**：Diff 返回 hunks

| 输入 | 预期 |
|------|------|
| 对有变更仓库 `Diff('HEAD')` | `GitDiff.hunks` 可遍历；非纯 ANSI 依赖 |

**TC-FUNC-004**：Log 返回 Commit

| 输入 | 预期 |
|------|------|
| 至少 1 commit 的仓库 `Log(1)` | 长度 1；`id/message/author/date` 可读 |

**TC-FUNC-005**：Commit ID 40 hex

| 输入 | 预期 |
|------|------|
| `Log` 首条 `id` | Length=40；字符集 `[0-9a-f]`（或文档规定的大小写归一） |

**TC-FUNC-006**：Close 释放

| 输入 | 预期 |
|------|------|
| `Close` 后 | 资源释放；再 `Status` → `EGitError` |

**TC-FUNC-007**：Status 含 index 与 workdir 字段

| 输入 | 预期 |
|------|------|
| 构造/读取一条 entry | `index` 与 `workdir` 两字段均可读 |

**TC-FUNC-008**：Diff 空变更

| 输入 | 预期 |
|------|------|
| 干净树 Diff | hunks 为空数组（非 nil 崩溃） |

**TC-FUNC-009**：DiffEx 参数化（M5+，2026-08-15）

| 输入 | 预期 |
|------|------|
| 两 commit 仓库 `DiffEx('HEAD~1','HEAD',-1,['seed.txt'])` | 仅 seed.txt 的 hunks（路径过滤）；无过滤时报两文件 hunks；`AUnified=0` 无空格上下文行；`-1` 保持默认 3 行上下文 |

**TC-FUNC-010**：Blame（M5+，2026-08-15）

| 输入 | 预期 |
|------|------|
| 两 commit 仓库 `Blame('seed.txt')` | `Path` 正确；hunks≥1；`FinalCommitId` 40-hex；`OrigPath` 非空；不存在路径 → 空 hunks 不异常 |

---

## 3. 边界测试

**TC-EDGE-001**：Open 非仓库路径

| 输入 | 预期 |
|------|------|
| `/tmp/empty-dir-xxx` | 抛 `EGitError` |

**TC-EDGE-002**：Log(0)

| 输入 | 预期 |
|------|------|
| `Log(0)` | 空数组或文档规定的边界；不崩溃 |

**TC-EDGE-003**：Diff 非法 ref

| 输入 | 预期 |
|------|------|
| `Diff('not-a-ref-xyz')` | `EGitError` |

**TC-EDGE-004**：重复 Close

| 输入 | 预期 |
|------|------|
| Close 两次 | 第二次幂等或安全 EGitError；不双重释放崩溃 |

**TC-EDGE-005**：超大 count Log

| 输入 | 预期 |
|------|------|
| `Log(10_000)` 于小仓库 | 返回实际条数 ≤ 请求；不越界 |

**TC-EDGE-006**：路径为文件非目录

| 输入 | 预期 |
|------|------|
| Open 普通文件 path | `EGitError` |

---

## 4. 错误 / 不变量 / 依赖

### 4.1 错误

**TC-ERR-001**：仓库不存在 → EGitError

| 输入 | 预期 |
|------|------|
| 不存在 path | 异常类型为 `EGitError`（或子类） |

**TC-ERR-002**：Closed 使用 → EGitError

| 输入 | 预期 |
|------|------|
| Close 后 Diff | `EGitError` |

**TC-ERR-003**：错误消息非空

| 输入 | 预期 |
|------|------|
| 任意 EGitError | Message 非空，可供 OpFailed/ToolResult 使用 |

### 4.2 不变量

**TC-INV-001**：句柄所有权

| 验证 | 预期 |
|------|------|
| Open 后 Close | 实现拥有并释放句柄；无泄漏门测（桩计数或重复 Open 同 path） |

**TC-INV-002**：只读门面无 lifecycle API

| 验证 | 预期 |
|------|------|
| 公开符号 | 无 CreateWorktree/Apply/Remove/Bind |

**TC-INV-003**：无 chdir

| 验证 | 预期 |
|------|------|
| 源审 + 调用 Status 前后进程 cwd（若可测） | 门面不要求/不执行 chdir |

**TC-INV-004**：不看工具名

| 验证 | 预期 |
|------|------|
| API 表面 | Status/Diff 无 toolName 参数主路径 |

**TC-INV-005**：结构类型非 CLI 文本主契约

| 验证 | 预期 |
|------|------|
| Diff 返回类型 | 为 `GitDiff` 记录，非 `string` 终端输出作为唯一返回 |

### 4.3 依赖

**TC-DEP-001**：只 uses nextpas.core.git（禁直链 libgit2）

| 验证 | 预期 |
|------|------|
| module-registry / uses | 正式路径 **仅** `nextpas.core.git`；**无** libgit2 unit / 直 spawn `git` 当主路径（D11） |

**TC-DEP-002**：无 permission/runtime 依赖

| 验证 | 预期 |
|------|------|
| uses | 不出现 permission/runtime |

**TC-DEP-003**：与父/worktree 文档边界一致

| 验证 | 预期 |
|------|------|
| README 互链 | 声明只读；lifecycle 在 worktree |

---

## 测试矩阵

| 测试类别 | 用例 ID 前缀 | 用例数 | 优先级 |
|----------|--------------|--------|--------|
| 编译测试 | TC-COMPILE | 4 | P0 |
| 核心功能 | TC-FUNC | 10 | P0 |
| 边界测试 | TC-EDGE | 6 | P1 |
| 错误契约 | TC-ERR | 3 | P0 |
| 不变量 | TC-INV | 5 | P0 |
| 依赖约束 | TC-DEP | 3 | P1 |
| **合计** | — | **31** | — |

### 覆盖对照

| 来源条款 | 覆盖用例 |
|----------|----------|
| CONTRACT 公开类型 Status/Diff/Commit | TC-COMPILE-002, TC-FUNC-002..005/007 |
| IGitRepository 拥有句柄；Close 后不可用 | TC-FUNC-001/006, TC-INV-001, TC-ERR-002 |
| Commit ID 40 hex | TC-FUNC-005 |
| 仓库不存在 EGitError | TC-EDGE-001, TC-ERR-001/003 |
| 只做门面不做 lifecycle/裁决 | TC-INV-002/004, TC-DEP-002/003 |
| 不 chdir / 不拥有逻辑根 | TC-INV-003 |
| D11 只 uses core.git + 结构类型 | TC-FUNC-003, TC-INV-005, TC-DEP-001 |
| ARCHITECTURE 句柄状态机 | TC-FUNC-006, TC-EDGE-004, TC-ERR-002 |

---

本文件作为 workspace/git focused gate。P0 全部通过前不进入写操作扩张。
