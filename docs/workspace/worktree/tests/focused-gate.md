# focused-gate.md

> code888/workspace/worktree — 单元门测试（Phase 0）

## 目标

验证 **lifecycle 状态机、isolation/apply_mode、托管目录、Cancel 分离**，对齐 [CONTRACT.md](../CONTRACT.md) 与 [ARCHITECTURE.md](../ARCHITECTURE.md)。

本门确保：

- `WorktreeState` 全枚举与合法迁移
- 托管路径前缀 `.code888/worktrees/`
- L1 commits 主、L3 dirty 默认关
- Subagent 默认 isolation=none
- Cancel op 不杀 Agent；不因 Agent cancel 自动 Remove
- 不 chdir；失败含 recovery

## 前置条件

- 可编译 `code888.workspace.worktree`（git/core 可桩）
- 临时目录可写，模拟项目根
- 已读 CONTRACT §2–§5

---

## 1. 编译测试

**TC-COMPILE-001**：worktree 模块编译

| 输入 | 预期 |
|------|------|
| 编译 unit | 成功 |

**TC-COMPILE-002**：WorktreeState 成员齐全

| 输入 | 预期 |
|------|------|
| 枚举 | 含 Detached, Attaching, BoundMain, BoundWorktree, CreatingWT, Applying, NeedsResolve, Removing, Gone |

**TC-COMPILE-003**：Command/Event 类型

| 输入 | 预期 |
|------|------|
| WorktreeCommand 字段 | op, name, ref, materializer, apply_mode |

**TC-COMPILE-004**：无 chdir / Decide API

| 输入 | 预期 |
|------|------|
| 公开符号 | 无 Chdir；无 Decide/Judge 裁决入口 |

---

## 2. 核心功能测试

**TC-FUNC-001**：Attach → BoundMain

| 输入 | 预期 |
|------|------|
| Detached 上 Attach | Attaching 后 BoundMain（或事件 Attached） |

**TC-FUNC-002**：CreateWorktree 进入 CreatingWT

| 输入 | 预期 |
|------|------|
| BoundMain + Create | state=CreatingWT；发 Progress |

**TC-FUNC-003**：Ready 路径在托管目录

| 输入 | 预期 |
|------|------|
| Create 成功 | Ready.path 以 `.code888/worktrees/` 为前缀 |

**TC-FUNC-004**：Bind → BoundWorktree

| 输入 | 预期 |
|------|------|
| BindWorktree(id) | state=BoundWorktree；ActiveId=id |

**TC-FUNC-005**：Apply L1 commits

| 输入 | 预期 |
|------|------|
| apply_mode=commits | 进入 Applying；成功 ApplyCompleted |

**TC-FUNC-006**：冲突 → NeedsResolve

| 输入 | 预期 |
|------|------|
| 注入冲突桩 | state=NeedsResolve；ApplyNeedsResolve 或 OpFailed 可区分冲突 |

**TC-FUNC-007**：Remove → Gone

| 输入 | 预期 |
|------|------|
| RemoveWorktree | Removing 后 Gone；托管目录清理（夹具断言） |

**TC-FUNC-008**：ListManaged

| 输入 | 预期 |
|------|------|
| 创建两棵未全部删除 | List 含已登记 id |

**TC-FUNC-009**：materializer 字段接受 linked

| 输入 | 预期 |
|------|------|
| materializer=linked | Create 不因未知 materializer 失败 |

---

## 3. 边界测试

**TC-EDGE-001**：Detached 上 Apply

| 输入 | 预期 |
|------|------|
| Apply | OpFailed；含 recovery；状态不变 |

**TC-EDGE-002**：双 active 拒绝

| 输入 | 预期 |
|------|------|
| 已 BoundWorktree A，再强制 Bind B 为第二 active | 拒绝或要求先 unbind；不断言双 active |

**TC-EDGE-003**：L3 dirty 默认关

| 输入 | 预期 |
|------|------|
| apply_mode=dirty，默认配置 | OpFailed 策略拒绝 |

**TC-EDGE-004**：isolation=none 不建目录

| 输入 | 预期 |
|------|------|
| 默认 isolation none 的操作路径 | 不创建 `.code888/worktrees/*` 新树 |

**TC-EDGE-005**：Create 失败清理半成品

| 输入 | 预期 |
|------|------|
| core 桩 Create 中途失败 | 回退状态；半成品目录尽力删除 |

**TC-EDGE-006**：空 name

| 输入 | 预期 |
|------|------|
| name='' Create | OpFailed |

**TC-EDGE-008**：linked 坏 ref 预校验（B159）

| 输入 | 预期 |
|------|------|
| linked + 不可解析 ref | OpFailed + `recVerifyRef`；无落盘残留（libgit2 后端静默落 HEAD，产品边界统一 fail-closed） |

**TC-EDGE-007**：Remove 不存在 id

| 输入 | 预期 |
|------|------|
| 未知 id | OpFailed + recovery |

---

## 4. 错误 / 不变量 / 依赖

### 4.1 错误

**TC-ERR-001**：OpFailed 含 op 与 recovery

| 输入 | 预期 |
|------|------|
| 任意失败路径 | 字段 op、error、recovery 均非空（或事件等价） |

**TC-ERR-002**：NeedsResolve 可恢复叙事

| 输入 | 预期 |
|------|------|
| 冲突后 | 状态停留 NeedsResolve 直至再 Apply/策略放弃 |

**TC-ERR-003**：非法迁移不改写状态

| 输入 | 预期 |
|------|------|
| BoundMain 上非法 op | 状态仍 BoundMain |

### 4.2 不变量

**TC-INV-001**：至多一个 active

| 验证 | 预期 |
|------|------|
| ActiveId 查询 | 同时最多一个非空 active |

**TC-INV-002**：不 chdir

| 验证 | 预期 |
|------|------|
| Create/Bind/Apply 过程 | 模块不调用进程 chdir |

**TC-INV-003**：CancelOp 不丢 Agent 信号

| 输入 | 预期 |
|------|------|
| Applying 时 CancelOp | 无「TerminateAgent」类出站；仅中止 wt op |

**TC-INV-004**：无自动 Remove on AgentCancel

| 输入 | 预期 |
|------|------|
| 模拟 AgentCancel 钩子（桩） | 不调用 RemoveWorktree |

**TC-INV-005**：Subagent isolation 默认 none

| 输入 | 预期 |
|------|------|
| 默认配置读取 | isolation=none |

**TC-INV-006**：托管前缀强制

| 输入 | 预期 |
|------|------|
| ManagedPath / Ready.path | 均在 `.code888/worktrees/` 下 |

### 4.3 依赖

**TC-DEP-001**：不直链 libgit2

| 验证 | 预期 |
|------|------|
| uses | 经 core.git / 父编排 |

**TC-DEP-002**：无 permission uses

| 验证 | 预期 |
|------|------|
| uses | 无 permission |

**TC-DEP-003**：与父/git README 边界一致

| 验证 | 预期 |
|------|------|
| 文档 | lifecycle 在此；Status 在 git；cwd 在父 |

---

## 测试矩阵

| 测试类别 | 用例 ID 前缀 | 用例数 | 优先级 |
|----------|--------------|--------|--------|
| 编译测试 | TC-COMPILE | 4 | P0 |
| 核心功能 | TC-FUNC | 9 | P0 |
| 边界测试 | TC-EDGE | 7 | P1 |
| 错误契约 | TC-ERR | 3 | P0 |
| 不变量 | TC-INV | 6 | P0 |
| 依赖约束 | TC-DEP | 3 | P1 |
| **合计** | — | **32** | — |

> **口径注记**：合计 32 = 本门测**规范用例数**（设计态）；实现态执行 = `tests/workspace/test_worktree.lpr`（2026-10-15 `grep -c T.Test(` 复验 54；2026-10-16 R831 复验 55；2026-10-15 实跑 `build/bin/test_worktree` 54/0/0（R60 round-60-verify.log）；2026-10-16 R831 复跑 55/0/0（round-831-testworktree.log + 稳定性复跑 round-831-testworktree-rerun.log）；worktree.store/worktree.util 各有专属门控与套件，明细以各注册段为准；实测以 `make test-worktree` 为准）。两者不混算。

### 覆盖对照

| 来源条款 | 覆盖用例 |
|----------|----------|
| CONTRACT WorktreeState 全枚举 | TC-COMPILE-002, TC-FUNC-001..007 |
| 至多一个 active；逻辑根协作 | TC-FUNC-004, TC-INV-001, TC-EDGE-002 |
| 托管 `.code888/worktrees/` | TC-FUNC-003, TC-INV-006 |
| Apply L1 主 / L3 默认关 | TC-FUNC-005, TC-EDGE-003 |
| isolation 默认 none | TC-EDGE-004, TC-INV-005 |
| Cancel 分离 D16 | TC-INV-003/004 |
| OpFailed + recovery；NeedsResolve | TC-ERR-001/002, TC-FUNC-006 |
| 不 chdir；无裁决；不直链 libgit2 | TC-COMPILE-004, TC-INV-002, TC-DEP-001/002 |
| ARCHITECTURE 迁移表 | TC-FUNC-*, TC-EDGE-001, TC-ERR-003 |
| **D26** L1+L2 Phase4 必达；托管 `.code888/worktrees/`；materializer auto/linked | TC-FUNC-003/005, TC-INV-006, TC-EDGE-003 |
| **D12/D14** isolation none；项目内托管 | TC-EDGE-004, TC-FUNC-003 |

---

本文件作为 workspace/worktree focused gate。P0 通过前不扩张 L3 dirty 默认行为。

---

## 实现增量覆盖矩阵（S12-S33）

Phase 0 32 用例聚焦 lifecycle 主体状态机。深化阶段（S12-S33）实现在 `tests/workspace/test_worktree.lpr` 共 55 门测（R831 时点值，含 op 标签文面单源腿；R666 复验 54/0/0；48 为 S33 时点值），每条对应一个 CONTRACT §5f 深化项。下表为深化增量与 Phase 0 原用例的映射：

| 深化项 | 门测名 | 对应 Phase 0 用例 | 备注 |
|--------|--------|-------------------|------|
| S1 lifecycle 状态机 | lifecycle reattach (S1) | TC-FUNC-001/002/004 | 主轴 |
| S2 Attach | attach repo-main (S2) | TC-FUNC-001 | — |
| S3 Apply recovery | apply L3 dirty disabled (S3) | TC-EDGE-003, TC-ERR-001 | recovery 分支 |
| S4 store full flow | store upsert/find/refresh (S4) | TC-FUNC-008 | — |
| S5+] 基础用例 | … | — | 见测试源 |
| S14 liveness guard | liveness guard (S14) | TC-INV-001（扩展） | fail-closed |
| S15 auto_gc throttle | auto_gc basic (S15) | — | 新增 |
| S16 per-kind TTL | per-kind TTL ex (S16) | — | 新增 |
| S17 接口面 | store schema version (S17) | TC-COMPILE-003 | — |
| S18 RefreshOnBoot | refresh on boot (S18) | TC-DEP-003 | — |
| S19 stale git prune | stale git worktree prune (S19) | — | 新增 |
| S20 ENOSPC | enospc recovery (S20) | TC-ERR-001 | recNoSpace |
| S21 adopt | adopt orphan (S21) | — | 新增 |
| S22 snapshot/rehydrate | snapshot + rehydrate (S22) | — | 新增 |
| S23+S24 三方合并 | three-way merge conflict (S24) | TC-FUNC-006 | 冲突检测 |
| S25 原子化 | implicit via store (S25) | TC-FUNC-008 | 半写防御，无显式 |
| S26 返值检查 | implicit via gc (S26) | TC-INV-001 | 核心路径返值 |
| S27 ResolveName 异常 | implicit (S27) | TC-FUNC-* | ENOTFOUND 路径 |
| S28 Apply 加锁 | implicit (S28) | TC-FUNC-005 | 并发安全 |
| S29 空 except | implicit (S29) | — | 日志可观测性 |
| S30 接口扩展 II | lifecycle ext interface (S30) | TC-COMPILE-003/004 | 三接口面 |
| S31 进度事件 | deferred（父模块） | — | 父 TWorkspace 职责 |
| S32 文档纠偏 | 本表 | — | 自指 |
| S33 macOS libproc | non-linux fallback (S33) | TC-INV-002 + 扩展 | fail-closed |
| R831 op 标签单源 | op tag text single-source (R831) | TC-ERR-001（扩展） | 6 常量全串 + 6 真腿 Op |

P0 32 用例为设计阶段硬门；深化增量覆盖以"实现门测全绿"为准（当前 55 绿，R831 复跑；R666 复验 54，48 为 S33 时点值）。

