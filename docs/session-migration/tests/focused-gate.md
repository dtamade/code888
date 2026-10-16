# session.migration focused-gate.md

> code888/session.migration — 随迁门测（capture/apply/discard 三段式）
> 对齐 [CONTRACT](../CONTRACT.md) 与 [ARCHITECTURE](../ARCHITECTURE.md)。
> E2E：`scripts/e2e_move_changes.py`（`make e2e-move-changes`）。

## 目标

- `TChangeSnapshot{Patch,TrackedPaths,UntrackedPaths}` 可编译且字段齐全
- capture/apply/discard 顺序与分型符合 CONTRACT §3–§4
- scope 相对化、ignored 不动、10MB 熔断、dirty 守卫、快照清单语义
- 二进制对称裁决（T6）落地后本门同步；此前不对称现状如实注记

## 前置条件

- 可编译 `code888.session.migration`
- 临时 git 仓库夹具（core `IGitManager` 真仓直测，不依赖远程）
- 已读 CONTRACT §3–§4

---

## 1. 编译测试

**TC-COMPILE-001**：随迁模块独立编译

| 输入 | 预期 |
|------|------|
| 编译 `code888.session.migration` | 成功 |

**TC-COMPILE-002**：快照类型符号

| 输入 | 预期 |
|------|------|
| `TChangeSnapshot`, `TSessionMoveOutcome` | 均可解析；`Patch/Tracked/Untracked` 齐全 |

---

## 2. 核心功能测试

**TC-FUNC-001**：capture 空树空 patch

| 输入 | 预期 |
|------|------|
| 干净树 capture | `Patch=''` 且两清单为空 |

**TC-FUNC-002**：capture tracked scope

| 输入 | 预期 |
|------|------|
| 源目录改 tracked 文件后 capture | `Patch` 非空；`TrackedPaths` 含相对路径；scope 外文件不进清单 |

**TC-FUNC-003**：capture untracked 清单

| 输入 | 预期 |
|------|------|
| 新增 untracked 文件后 capture | `UntrackedPaths` 含该文件；`Patch` 含 `new file` hunk |

**TC-FUNC-004**：capture 跳过 ignored

| 输入 | 预期 |
|------|------|
| `.gitignore` 命中文件 | 两清单均不含；`Patch` 不含 |

**TC-FUNC-005**：apply 空 patch 早返

| 输入 | 预期 |
|------|------|
| 空 `TChangeSnapshot` apply | 直接返，不抛 |

**TC-FUNC-006**：apply 落盘

| 输入 | 预期 |
|------|------|
| 非空快照 apply 到干净目标 | 目标文件内容一致；无 `apply-dirty/conflict` |

**TC-FUNC-007**：apply 目标 dirty 前置拒

| 输入 | 预期 |
|------|------|
| 目标触及路径有未提交修改 | `ESessionOpFailed` 分型 `apply-dirty`；源保留 |

**TC-FUNC-008**：apply 冲突显式错

| 输入 | 预期 |
|------|------|
| patch 与目标上下文失配 / 二进制段损坏 | 分型 `apply-conflict` |

**TC-FUNC-009**：discard 恢复 tracked

| 输入 | 预期 |
|------|------|
| discard 含 tracked 清单 | `CheckoutPaths('HEAD')` 后工作区恢复（index=preserve 约定） |

**TC-FUNC-010**：discard 删 untracked 按快照

| 输入 | 预期 |
|------|------|
| discard 含 untracked 清单 | 清单内文件删除；清单外新文件不动 |

**TC-FUNC-011**：三段式顺序 Move 编排

| 输入 | 预期 |
|------|------|
| `MoveSessionWithChanges` 全流程 | capture→apply→Move→discard；`smoMoved`；审计 `session_moved` changes |

**TC-FUNC-012**：Move 拒回滚目标

| 输入 | 预期 |
|------|------|
| Move 守卫拒 | 目标侧 discard 回滚，返 `smoFailed` |

**TC-FUNC-013**：源残留三态

| 输入 | 预期 |
|------|------|
| 源 discard 失败/残留 | 返 `smoMovedSourceDirty`，不回滚已成 move |

---

## 3. 边界测试

**TC-EDGE-001**：capture 非仓

| 输入 | 预期 |
|------|------|
| 非 git 目录 capture | 分型 `capture`，不抛裸异常 |

**TC-EDGE-002**：capture 10MB 熔断

| 输入 | 预期 |
|------|------|
| 超 `CODE888_SESSION_PATCH_MAX_BYTES` patch/单文件 | 分型 `capture-too-large` |

**TC-EDGE-003**：untracked 二进制对称（T6 已落地）

| 输入 | 预期 |
|------|------|
| untracked 二进制文件 | base64 全量段往返（`CBinPatchMark`），不再分型 `capture-binary`（该分型历史保留）；apply 剥离直接落盘 |

**TC-EDGE-004**：discard 空清单早返

| 输入 | 预期 |
|------|------|
| 空快照 discard | 直接返，不抛 |

---

## 4. 错误 / 不变量 / 依赖

### 4.1 错误

**TC-ERR-001**：分型可断言

| 验证 | 预期 |
|------|------|
| capture/apply/apply-dirty/apply-conflict/discard | `ESessionOpFailed.CreateEx` 第二参数逐种一例 |

### 4.2 不变量

**TC-INV-001**：三段式顺序

| 验证 | 预期 |
|------|------|
| 编排实现 | 破坏性 discard 在目标确认之后 |

**TC-INV-002**：快照清单语义

| 验证 | 预期 |
|------|------|
| discard 取 capture 时点清单 | 不重扫；清单外新文件不动 |

**TC-INV-003**：Apply 消歧互链

| 验证 | 预期 |
|------|------|
| 两处 CONTRACT | worktree `Apply(AMode)` 与 `ApplyChangeSnapshot` 各指对方主源 |

### 4.3 依赖

**TC-DEP-001**：只经 core git/fs + session 域

| 验证 | 预期 |
|------|------|
| uses 审查 | 无 worktree lifecycle / permission / runtime 实现依赖 |

**TC-DEP-002**：E2E 接线

| 验证 | 预期 |
|------|------|
| `make e2e-move-changes` | 绿（pty 跨 worktree 随迁端到端） |

---

## 测试矩阵

| 测试类别 | 用例 ID 前缀 | 用例数 | 优先级 |
|----------|--------------|--------|--------|
| 编译测试 | TC-COMPILE | 2 | P0 |
| 核心功能 | TC-FUNC | 13 | P0 |
| 边界测试 | TC-EDGE | 4 | P1 |
| 错误契约 | TC-ERR | 1 | P0 |
| 不变量 | TC-INV | 3 | P0 |
| 依赖约束 | TC-DEP | 2 | P1 |
| **合计** | — | **25** | — |

> **口径注记**：合计 25 = 本门测**规范用例数**（设计态）；实现态执行 = `tests/session/test_session.lpr` 内随迁腿 9（K92/B27/K98×2/K99/D4-move/K100/K101×2，注册段可查；2026-10-15 逐名复验 9/9 在位；2026-10-15 实跑 `build/bin/test_session_dom` 191/0/0 含随迁 9 腿在内（round-85-dom-verify.log）；实测以 `make test-session` 为准）。两者不混算。

### 覆盖对照

| 来源条款 | 覆盖用例 |
|----------|----------|
| CONTRACT 三段式顺序 | TC-FUNC-011/012/013, TC-INV-001 |
| scope 相对化/宿主回填 | TC-FUNC-002 |
| index=preserve/untracked=remove/ignored 不动 | TC-FUNC-004/009/010 |
| 10MB 熔断 | TC-EDGE-002 |
| 二进制对称（T6 口） | TC-EDGE-003 |
| 错误分型 | TC-FUNC-007/008, TC-EDGE-001/002/003, TC-ERR-001 |
| E2E | TC-DEP-002, TC-FUNC-011 |

---

本文件作为 session.migration focused gate。P0 全部通过前不扩张写语义。
