# focused-gate.md

> code888/workspace — 单元门测试（Phase 0）

## 目标

验证父模块 **Command / Event 总线、逻辑根编排、取消分离、子模块分派边界**，对齐 [CONTRACT.md](../CONTRACT.md) 与 [ARCHITECTURE.md](../ARCHITECTURE.md)。

本门确保：

- `WorkspaceCommand` / `WorkspaceEvent` / `WorkspaceSnapshot` 类型完整可编译
- 逻辑根 = 当前绑定树；Agent 不 chdir；Workspace 拥有 cwd
- Cancel Agent ≠ 丢树；Cancel Workspace ≠ 丢 Agent
- Subagent 默认 isolation=none；Apply L1/L2/L3 策略；托管目录约定
- 父模块只编排，不实现 libgit2 / 裁决细节

## 前置条件

- 编译工具链可用（FPC / 项目约定）
- workspace 单元可与 git/worktree/permission **桩**链接
- 测试隔离：可用临时目录模拟仓库；不强制真网
- 已读 CONTRACT §不变量 与 ARCHITECTURE §6–§7

---

## 1. 编译测试

**TC-COMPILE-001**：workspace 父模块编译

| 输入 | 预期 |
|------|------|
| 编译 `code888.workspace`（及桩子模块） | 成功；无语法/类型错误 |

**TC-COMPILE-002**：公开类型符号存在

| 输入 | 预期 |
|------|------|
| 引用 `WorkspaceCommand`, `WorkspaceEvent`, `WorkspaceSnapshot` | 可解析；字段与 CONTRACT 一致 |

**TC-COMPILE-003**：命令 op 族完整

| 输入 | 预期 |
|------|------|
| `WorkspaceOp` / 等价枚举 | 含 Attach, Trust, CreateWorktree, BindWorktree, Apply, SyncDirty, RemoveWorktree, RefreshStatus, CancelOp |

**TC-COMPILE-004**：无 Agent chdir API

| 输入 | 预期 |
|------|------|
| 符号表 / 公开 API 审查 | 父模块无 `Chdir` / `SetCurrentDir` 作为 Agent 可调入口 |

**TC-COMPILE-005**：依赖方向

| 输入 | 预期 |
|------|------|
| uses 图 | 不反向依赖 runtime 实现；可依赖 protocol 类型与 core.git 门面 |

---

## 2. 核心功能测试

### 2.1 Command 总线

**TC-FUNC-001**：Attach 成功

| 输入 | 预期 |
|------|------|
| `ExecuteCommand(Attach)` 于合法路径 | 发出 `Attached`；Snapshot 进入 BoundMain 或等价附着态 |

**TC-FUNC-002**：CreateWorktree → Ready

| 输入 | 预期 |
|------|------|
| `CreateWorktree` + materializer=linked | `WorktreeProgress` 后 `WorktreeReady`；路径前缀 `.code888/worktrees/` |

**TC-FUNC-003**：BindWorktree 切换逻辑根

| 输入 | 预期 |
|------|------|
| `BindWorktree(id)` | `RootChanged{kind:worktree}`；`LogicalRoot` = 该树路径 |

**TC-FUNC-004**：BindWorktree(none) 回主

| 输入 | 预期 |
|------|------|
| 已绑 worktree 时 `BindWorktree(none)` | 逻辑根回 main；`RootChanged{kind:main}` |

**TC-FUNC-005**：Apply L1 commits

| 输入 | 预期 |
|------|------|
| `Apply` + `apply_mode=commits` | 走 L1 主路径；成功则 `ApplyCompleted`（或 Preview→Completed） |

**TC-FUNC-006**：RefreshStatus

| 输入 | 预期 |
|------|------|
| `RefreshStatus` | 委托 git 桩；发出 `StatusChanged` |

**TC-FUNC-007**：Decide 编排

| 输入 | 预期 |
|------|------|
| `Decide(ToolSpec{class:Read})` | 委托 permission 桩；返回 `PermissionDecision`；不按 name 分支 |

### 2.2 Event 总线

**TC-FUNC-008**：事件 FIFO

| 输入 | 预期 |
|------|------|
| 连续 Progress 再 Ready | 订阅方按序收到；不重排 |

**TC-FUNC-009**：OpFailed 含 recovery

| 输入 | 预期 |
|------|------|
| 非法状态上 Apply | `WorktreeOpFailed` 含 op、error、recovery 建议 |

---

## 3. 边界测试

**TC-EDGE-001**：未 Attach 即 CreateWorktree

| 输入 | 预期 |
|------|------|
| Detached 上 Create | OpFailed；状态不进入 BoundWorktree |

**TC-EDGE-002**：重复 Bind 同一 id

| 输入 | 预期 |
|------|------|
| 已绑定 id 再 Bind 同 id | 幂等成功或明确 no-op 事件；不崩溃 |

**TC-EDGE-003**：至多一个 active worktree

| 输入 | 预期 |
|------|------|
| 已有 active 时再 Create+Bind 第二棵为 active | 拒绝或先要求 Unbind；不断言双 active |

**TC-EDGE-004**：L3 dirty 默认关

| 输入 | 预期 |
|------|------|
| `Apply`/`SyncDirty` 且 mode=dirty、配置默认 | OpFailed 或策略拒绝；不默认执行 L3 |

**TC-EDGE-005**：空 name CreateWorktree

| 输入 | 预期 |
|------|------|
| name='' | 校验失败 OpFailed |

**TC-EDGE-006**：Snapshot 与 Event 一致

| 输入 | 预期 |
|------|------|
| RootChanged 后读 Snapshot | `root` 与事件 new 路径一致 |

---

## 4. 错误 / 不变量 / 依赖

### 4.1 错误契约

**TC-ERR-001**：git 失败上浮

| 输入 | 预期 |
|------|------|
| git 桩抛 `EGitError` 于 RefreshStatus | 调用方可见 EGitError 或映射 OpFailed；不静默吞掉 |

**TC-ERR-002**：PermissionDenied 形状

| 输入 | 预期 |
|------|------|
| Decide 拒绝 | reason / 异常含**工具名与 class**（名仅用于信息） |

**TC-ERR-003**：非法 op 枚举

| 输入 | 预期 |
|------|------|
| 未定义 op 值 | 校验失败；不推进状态机 |

### 4.2 不变量

**TC-INV-001**：逻辑根 = 当前绑定树

| 验证 | 预期 |
|------|------|
| Bind 前后读 LogicalRoot | 始终等于当前绑定路径 |

**TC-INV-002**：Agent 不 chdir

| 验证 | 预期 |
|------|------|
| 执行 Bind/Apply 后检查进程 cwd API 暴露 | 无 Agent 可调 chdir；仅 Workspace 拥有 cwd 语义 |

**TC-INV-003**：Cancel Agent ≠ 丢树

| 输入 | 预期 |
|------|------|
| 模拟 runtime Cancel Agent（门测桩） | 不调用 RemoveWorktree；托管目录仍在 |

**TC-INV-004**：Cancel Workspace ≠ 丢 Agent

| 输入 | 预期 |
|------|------|
| `CancelOp` 于 Applying | 中止 op；不发「终止 Agent」命令 |

**TC-INV-005**：Subagent isolation 默认 none

| 输入 | 预期 |
|------|------|
| 派生 subagent 默认配置 | isolation=none；无自动 CreateWorktree |

**TC-INV-006**：permission 不看工具名

| 输入 | 预期 |
|------|------|
| 同 class 不同 name 两次 Decide | 裁决路径一致（permission 桩断言未读 name 主分支） |

### 4.3 依赖 / 边界

**TC-DEP-001**：父模块无 libgit2 直链

| 验证 | 预期 |
|------|------|
| 源审 / uses | 无直接 libgit2；仅经 git 子模块 |

**TC-DEP-002**：父模块无裁决策略表

| 验证 | 预期 |
|------|------|
| 源审 | Exec 白名单等在 permission，不在父 unit |

**TC-DEP-003**：与 worktree/git/permission 文档互链

| 验证 | 预期 |
|------|------|
| README 相关文档表 | 含三子模块链接；类型名与各 CONTRACT 一致 |

---

## 测试矩阵

| 测试类别 | 用例 ID 前缀 | 用例数 | 优先级 |
|----------|--------------|--------|--------|
| 编译测试 | TC-COMPILE | 5 | P0 |
| 核心功能 | TC-FUNC | 9 | P0 |
| 边界测试 | TC-EDGE | 6 | P1 |
| 错误契约 | TC-ERR | 3 | P0 |
| 不变量 | TC-INV | 6 | P0 |
| 依赖约束 | TC-DEP | 3 | P1 |
| **合计** | — | **32** | — |

> **R831 worktree op 标签文面单源（2026-10-16）**：`test_worktree` 54→55（+1 `op tag text single-source (R831)`：6 个 op 标签常量全串钉住 + 6 条真实失败腿 `Failed.Op` 归属 —— CreateWorktree 空名 / RemoveWorktree 空 id / Apply 无 active（patch 早失败）/ AdoptOrphan 不存在 / SnapshotWorktree 未注册 / RehydrateFromSnapshot 无快照；同实例各腿互不串扰；failing-first 红转绿（12 unknown identifier）；wire 零变：79 处手写字面量改常量引用，字节文本不变）。

> **口径注记**：合计 32 = 本门测**规范用例数**（设计态）；实现态执行 = `tests/workspace/test_workspace.lpr` + `test_worktree.lpr`（2026-10-15 `grep -c T.Test(` 复验：56 / 54；2026-10-16 R831 复验：56 / 55；2026-10-15 实跑 `build/bin/test_workspace` 56/0/0 + `build/bin/test_worktree` 54/0/0（R60 round-60-verify.log，需 `export NEXTPAS_CORE` 见 store 注记）；2026-10-16 R831 复跑 `test_worktree` 55/0/0（round-831-testworktree.log + 稳定性复跑 round-831-testworktree-rerun.log），同轮回归 `test_workspace` 60/0/0 + `test_worktree_store` 28/0/0 + `test_worktree_util` 5/0/0（round-831-*-build.log）；git/permission/restore/worktree.store/worktree.util 各有专属门控与套件，明细以各注册段为准；实测以 `make test-workspace` 为准）。两者不混算。

### 覆盖对照（CONTRACT / ARCHITECTURE / 关键不变量）

| 来源条款 | 覆盖用例 |
|----------|----------|
| CONTRACT 公开类型 WorkspaceCommand/Event/Snapshot | TC-COMPILE-002/003, TC-FUNC-001..009 |
| 逻辑根 = 当前绑定树；Workspace 拥有 cwd；Agent 不 chdir | TC-FUNC-003/004, TC-INV-001/002, TC-COMPILE-004 |
| Cancel Agent ≠ 丢树；Cancel Workspace ≠ 丢 Agent | TC-INV-003/004 |
| Subagent 默认 isolation=none | TC-INV-005 |
| permission 只看 PermissionClass | TC-FUNC-007, TC-INV-006, TC-ERR-002 |
| Apply L1/L2/L3；托管目录 | TC-FUNC-002/005, TC-EDGE-004 |
| git 错误 EGitError 上浮 | TC-ERR-001, TC-DEP-001 |
| ARCHITECTURE 状态机 / 总线 | TC-FUNC-001..009, TC-EDGE-001..003, TC-ERR-003 |
| 依赖朝内 / 子模块边界 | TC-COMPILE-005, TC-DEP-001..003 |

---

本文件作为 workspace 父模块 focused gate。所有 P0 用例必须通过后方可进入实现深化阶段。
