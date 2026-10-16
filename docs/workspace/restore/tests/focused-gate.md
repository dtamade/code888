# focused-gate.md

> code888/workspace/restore — 恢复装配门测（M7×D19，7 knives）

## 目标

验证 **会话 → 工作树恢复装配**（`RestoreSessionWorkspace`）只读语义，对齐 [CONTRACT.md](../CONTRACT.md) 与 [ARCHITECTURE.md](../ARCHITECTURE.md)。

本门确保：

- `Session.Root` 为主仓根真源（空 → 明错，不猜 cwd）
- 真 git 仓库 `Attach` 成功 → `wsBoundMain` + `Root=Sess.Root`
- `BoundWorktreeId` 存活 → `woBindWorktree` 注入 `Path` → `wsBoundWorktree` + `Active=Id`
- `BoundWorktreeId` 失效（ghost）→ 保持 `wsBoundMain` + `ANote` 显降级，不静默
- 非 git 目录 → `False + AError`（`EGitError` 适配），会话本身不改
- 只读：不 `CreateWorktree` / 不改 `sessions` / 不 chdir

## 前置条件

- 可编译 `code888.workspace.restore`（依赖 session/workspace/worktree.store/git 适配）
- 临时 git 仓库夹具可用（`git init`）
- 已读 CONTRACT §2–§3 与 ARCHITECTURE §4

---

## 1. 编译测试

**TC-COMPILE-001**：restore 模块编译

| 输入 | 预期 |
|------|------|
| 编译 `code888.workspace.restore` | 成功 |

**TC-COMPILE-002**：公开符号

| 输入 | 预期 |
|------|------|
| `RestoreSessionWorkspace` | 可解析；签名含 `TSession/TWorkspace/AError/ANote` |

**TC-COMPILE-003**：无反向依赖

| 输入 | 预期 |
|------|------|
| uses 审查 | 无 `runtime` / `tui` / `cli` 反向依赖 |

---

## 2. 核心功能测试

**TC-FUNC-001**：Attach 真 git 仓库

| 输入 | 预期 |
|------|------|
| `Sess.Root=临时 git 根，BoundWorktreeId=''` | `True`；`Ws.State=wsBoundMain`；`Ws.Root` 归一后等于输入根 |

**TC-FUNC-002**：Root 空

| 输入 | 预期 |
|------|------|
| `Sess.Root=''` | `False`；`AError` 含 `logical root`；`Ws=nil` |

**TC-FUNC-003**：绑定存活恢复

| 输入 | 预期 |
|------|------|
| 真托管树（`TWorktreeStore` 已登记 `id`）+ `Sess.BoundWorktreeId=id` | `True`；`Ws.State=wsBoundWorktree`；`Ws.Root` 等于 Store `Path`；`Ws.ActiveWorktree=id` |

**TC-FUNC-004**：绑定失效降级

| 输入 | 预期 |
|------|------|
| `BoundWorktreeId=ghost`（Store Find 未命中） | `True`；`Ws.State=wsBoundMain`；`ANote` 含 `no longer registered` |

**TC-FUNC-004b**：注册表命中但目录失踪降级

| 输入 | 预期 |
|------|------|
| Store 命中但托管树目录已删 | `True`；`Ws.State=wsBoundMain`；`Ws.Root` 为主仓根（不悬空）；`ANote` 非空 |

**TC-FUNC-005**：非 git 目录

| 输入 | 预期 |
|------|------|
| `Sess.Root=/tmp/empty-non-git` | `False`；`AError` 非空（`Not a git repository`） |

**TC-FUNC-006**：只读不创树

| 输入 | 预期 |
|------|------|
| 任意恢复调用前后 | 托管目录 `.code888/worktrees` 未新增未绑定的新树文件（除 Store 既有） |

---

## 3. 边界测试

**TC-EDGE-001**：旧会话无绑定字段（空 BoundWorktreeId）

| 输入 | 预期 |
|------|------|
| 旧 meta 空绑定 | 等价 TC-FUNC-001（仅主仓 Attach） |

**TC-EDGE-002**：Store 为空目录

| 输入 | 预期 |
|------|------|
| 新仓无 `.code888/worktrees.json` | 等价降级（ANote 或保持 wsBoundMain），不崩 |

**TC-EDGE-003**：Root 含 symlink（若平台支持）

| 输入 | 预期 |
|------|------|
| symlink 根 | 按 `OpenRepository` 判定；失败则 `AError`，成功则 Ws 根为输入路径（归一由 Workspace 负责） |

---

## 4. 错误 / 不变量 / 依赖

### 4.1 错误

**TC-ERR-001**：Attach 失败事件收敛

| 输入 | 预期 |
|------|------|
| 非 git 根 | 从 `wekWorktreeOpFailed` 事件取 `OpName: Error` 作为 `AError`，非空 |

### 4.2 不变量

**TC-INV-001**：不 chdir

| 验证 | 预期 |
|------|------|
| 恢复前后 `GetCwd` | 未改变 |

**TC-INV-002**：不改 sessions

| 验证 | 预期 |
|------|------|
| 恢复前后 `sessions/<ws>/<id>/events.jsonl` | 内容不变（仅读） |

**TC-INV-003**：无独立持久

| 验证 | 预期 |
|------|------|
| 成功恢复后 | 需调用方再 `Dispatch(BindWorktree)` 才落盘；restore 本身不写 meta |

### 4.3 依赖

**TC-DEP-001**：只读 store 查询

| 验证 | 预期 |
|------|------|
| 实现审查 / 调用计数 | 仅 `Find`，无 `Create/Remove/Apply` |

**TC-DEP-002**：git 仅 OpenRepository 适配

| 验证 | 预期 |
|------|------|
| uses / 调用 | 经 `workspace/git.OpenRepository` 适配，不直链 libgit2 |

---

## 测试矩阵

| 测试类别 | 用例 ID 前缀 | 用例数 | 优先级 |
|----------|--------------|--------|--------|
| 编译测试 | TC-COMPILE | 3 | P0 |
| 核心功能 | TC-FUNC | 7 | P0 |
| 边界测试 | TC-EDGE | 3 | P1 |
| 错误契约 | TC-ERR | 1 | P0 |
| 不变量 | TC-INV | 3 | P0 |
| 依赖约束 | TC-DEP | 2 | P1 |
| **合计** | — | **19** | — |

> **R751 恢复五字面单源（2026-10-15）**：`test_workspace` +1 `restore-texts single-source`（五纯面全串钉住；wire 零变）。
>
> **R754 幽灵分类文案单源（2026-10-15）**：`test_workspace` +1 `ghost-kinds single-source`（三纯面全串钉住；wire 零变）。
>
> **R755 幽灵附注文案单源（2026-10-15）**：`test_workspace` +1 `ghost-notes single-source`（双纯面全串钉住；wire 零变）。
>
> **R771 校验文件名双叶单源（2026-10-16）**：`test_workspace` +1 `restore-validate-names single-source`（双常量全串钉住；wire 零变）。

> **口径注记**：合计 19 = 本门测**规范用例数**（设计态）；实现态执行 = `tests/session/test_session.lpr` 内 ckpt 腿 25（创建/水位/索引/损坏恢复/快照/回滚/归档/计数/FTS）+ `tests/runtime/test_checkpoint_wire.lpr` 6（默认关/每 prompt/轨迹模式/联合回滚/真仓 untracked/非 git；2026-10-15 复验 ckpt 25 + wire 6 零变；2026-10-15 实跑 session 191/0/0（round-59-verify.log）+ runtime 11 套件全绿（round-57-verify.log，含 wire 6）双绿证在卷）；W7 归档/暂存腿与 S-T4 分词腿分属它域（本轮不动）；明细以各注册段为准；实测以 `make test-session` + `make test-runtime` 为准）。两者不混算。

### 覆盖对照

| 来源条款 | 覆盖用例 |
|----------|----------|
| CONTRACT 输入快照/输出逻辑根 | TC-FUNC-001/002/005 |
| 只读 + 不落盘 + 不 chdir | TC-FUNC-006, TC-INV-001/002/003 |
| 绑定存活/失效/目录失踪 | TC-FUNC-003/004/004b |
| 依赖方向 | TC-COMPILE-003, TC-DEP-001/002 |
| ARCHITECTURE 数据流 | TC-FUNC-*/TC-ERR-001 |

---

本文件作为 workspace/restore focused gate。P0 通过前不扩展为写操作。
