# focused-gate.md

> code888/hooks — 单元门测试（Phase 0）

## 目标

验证 [CONTRACT.md](../CONTRACT.md) 中 `HookType` / `HookContext` / `RegisterHook` / `DeregisterHook` 契约，以及 [ARCHITECTURE.md](../ARCHITECTURE.md) 中「阶段正确、非阻塞、异常隔离、protocol Event、依赖朝内」边界。

本门确保：

- 九种 `HookType` 齐全且可注册
- 注册/注销、同类型顺序、Pre 先于执行体可观测
- 回调不可阻塞主流程语义；单回调异常隔离
- 事件经 protocol `Event` 语义传递；无直接 git/chdir/工具执行

## 前置条件

- 编译工具链可用
- `code888.hooks.*` 可编译；protocol 类型可用
- 使用测试替身触发调度（无需真实 LLM / 真实 git）
- 已阅读 CONTRACT §2–§4 与 ARCHITECTURE §7

---

## 1. 编译测试

**TC-COMPILE-001**：hooks 模块编译

| 输入 | 预期 |
|------|------|
| 编译 `code888.hooks.*` | 成功，无错误 |

**TC-COMPILE-002**：公开符号存在

| 输入 | 预期 |
|------|------|
| `HookType`、`HookContext`、`RegisterHook`、`DeregisterHook` | 均可解析 |

**TC-COMPILE-003**：`HookType` 枚举完整性

| 输入 | 预期 |
|------|------|
| 枚举成员 | 恰好包含 PreToolUse、PostToolUse、SessionStart、SessionEnd、BudgetExhausted、WorkspaceEvent、PreCompact、PostCompact、TurnInterrupt |

**TC-COMPILE-004**：`HookContext` 字段

| 输入 | 预期 |
|------|------|
| 字段列表 | 含 `event: string`、`data`、`session`（与 CONTRACT 一致） |

**TC-COMPILE-005**：无非法业务硬依赖

| 输入 | 预期 |
|------|------|
| `uses` 审查 | 无 provider HTTP 实现、无 workspace git2 直接依赖作为 hooks 核心硬依赖 |

---

## 2. 核心功能测试

**TC-FUNC-001**：Register 返回 HookId

| 输入 | 预期 |
|------|------|
| `RegisterHook(PreToolUse, cb)` | 返回非空/有效 `HookId` |

**TC-FUNC-002**：Deregister 后不再触发

| 输入 | 预期 |
|------|------|
| 注册 → 注销 → 触发 PreToolUse | 回调计数保持 0 |

**TC-FUNC-003**：同类型多钩子顺序

| 输入 | 预期 |
|------|------|
| 依次注册 A、B、C 后触发 | 执行序 A→B→C |

**TC-FUNC-004**：不同类型互不干扰

| 输入 | 预期 |
|------|------|
| 仅注册 PostToolUse，触发 PreToolUse | Post 回调不执行 |

**TC-DOMAIN-001**：PreToolUse 在执行前可观测

| 输入 | 预期 |
|------|------|
| 替身：触发 Pre → 再标记「执行体开始」 | Pre 回调时间序严格早于执行体标记（CONTRACT #1）；（M10 S2 实测：test_phase1 `runtime hooks pre/post order`） |

**TC-DOMAIN-002**：PostToolUse 在完成后

| 输入 | 预期 |
|------|------|
| 替身：执行体结束标记 → Post 触发 | Post 不早于完成标记 |

**TC-DOMAIN-003**：SessionStart / SessionEnd 可注册触发

| 输入 | 预期 |
|------|------|
| 分别触发两类型 | 对应回调各至少一次 |

**TC-DOMAIN-004**：BudgetExhausted 可触发

| 输入 | 预期 |
|------|------|
| 注入预算耗尽上下文 | BudgetExhausted 回调收到 `HookContext` |

**TC-DOMAIN-005**：WorkspaceEvent 可触发

| 输入 | 预期 |
|------|------|
| `event='StatusChanged'` 等 | WorkspaceEvent 回调可读取 `ctx.event` |

**TC-DOMAIN-006**：TurnInterrupt 可触发（M10 S6）

| 输入 | 预期 |
|------|------|
| 触发 `turn_interrupt`（载荷 `session_id` + `source`） | 中断回调收到 Kind 与载荷；与其它类型互不干扰；门 Stop/超时沿既有 fail-closed 语义 |

**TC-FUNC-005**：HookContext 数据传递

| 输入 | 预期 |
|------|------|
| 触发时填入 data JSON | 回调内读到相同语义负载 |

---

## 3. 边界测试

**TC-EDGE-001**：重复 Deregister 同一 id

| 输入 | 预期 |
|------|------|
| 注销两次相同 id | 第二次安全（no-op 或明确错误）；不崩溃 |

**TC-EDGE-002**：Deregister 未知 id

| 输入 | 预期 |
|------|------|
| 从未注册的 id | 安全；不崩溃 |

**TC-EDGE-003**：空 data

| 输入 | 预期 |
|------|------|
| `data` 为空/null JSON | 回调可运行；防御性处理 |

**TC-EDGE-004**：空 event 字符串

| 输入 | 预期 |
|------|------|
| `event=''` | 可传递；回调不崩溃 |

**TC-EDGE-005**：大量同类型注册

| 输入 | 预期 |
|------|------|
| 注册 N 个（如 100）后触发 | 全部按序调用或达文档上限并有明确行为；不崩溃 |

**TC-EDGE-006**：注册后立即注销再注册

| 输入 | 预期 |
|------|------|
| id1 注销，再 Register 得 id2 | id2 可触发；id1 不可 |

**TC-EDGE-007**：SessionEnd 批量清理

| 输入 | 预期 |
|------|------|
| 会话内多个 id，SessionEnd 路径注销 | 触发后注册表无残留（可查询或再触发验证） |

---

## 4. 错误 / 不变量 / 依赖

### 4.1 错误与隔离

**TC-ERR-001**：回调抛错不影响后续钩子

| 输入 | 预期 |
|------|------|
| A 抛错，B 正常 | B 仍执行；主流程可继续 |

**TC-ERR-002**：回调抛错不影响主流程替身

| 输入 | 预期 |
|------|------|
| 唯一回调抛错 | 触发 API 返回后主流程标记仍可前进 |

**TC-ERR-003**：回调内再 Register/Deregister（重入）

| 输入 | 预期 |
|------|------|
| 触发中修改注册表 | 行为有定义（允许或延后应用）；不损坏内部结构 |

### 4.2 不变量

**TC-INV-001**：不可阻塞主流程（门测级）

| 输入 | 预期 |
|------|------|
| 回调内模拟长耗时（sleep/替身） | 调度器无 IO/网络/LLM/等待（纯内存遍历），Fire 返回即主流程可继续；回调快速返回为用户责任（CONTRACT #3） |

**TC-INV-002**：Pre 阶段约束

| 输入 | 预期 |
|------|------|
| 见 TC-DOMAIN-001 | 与 CONTRACT #1 一致 |

**TC-INV-003**：必须经 protocol Event 语义

| 输入 | 预期 |
|------|------|
| 触发路径审查 / 替身 | 事件带 protocol Event 要求的时间戳/来源语义，或明确映射自 Event（开发契约） |

**TC-INV-004**：不执行工具本体

| 输入 | 预期 |
|------|------|
| 仅 hooks 模块 + 空执行替身 | 注册审计钩子不会产生工具 side effect |

### 4.3 依赖

**TC-DEP-001**：无直接 chdir

| 验证方式 | 预期 |
|----------|------|
| 符号/审查 | hooks 无变更进程 cwd 的业务 API 调用 |

**TC-DEP-002**：无直接 git

| 验证方式 | 预期 |
|----------|------|
| 审查 | 无 libgit2/git CLI 直接调用 |

**TC-DEP-003**：依赖方向

| 验证方式 | 预期 |
|----------|------|
| 模块图 | 符合 registry：protocol + runtime；不依赖 cli/tui 实现 |

**TC-DEP-004**：改动对齐 CONTRACT

| 验证方式 | 预期 |
|----------|------|
| 文档门 | 公开符号与 CONTRACT §2–§3 一致；无私自新增正式 HookType |

---

## 测试矩阵

| 测试类别 | 用例 ID | 数量 | 优先级 |
|----------|---------|------|--------|
| 编译 | TC-COMPILE-001…005 | 5 | P0 |
| 核心功能 / 领域 | TC-FUNC-* / TC-DOMAIN-* | 11 | P0 |
| 边界 | TC-EDGE-001…007 | 7 | P1 |
| 错误 / 不变量 / 依赖 | TC-ERR-* / TC-INV-* / TC-DEP-* | 11 | P0/P1 |
| 门档 / 执行器（§5） | EXEC-* / K105 / K5.3 / B81 / B122 | 11 | P0 |
| **合计** | — | **45** | — |

> 计数口径：`tests/phase1/test_hooks.lpr` 的 `T.Test(` 注册条目数（=二进制 `passed` 条目数）；§5 为 M10 S4/S5 门档 + §3.2 执行器增量，原 34 为同步核时代计数。
> **口径注记**：合计 45 = 本门测**规范用例数**（设计态；分类行加总 5+11+7+11+11=45 自洽）；实现态执行 = `tests/phase1/test_hooks.lpr`（2026-10-15 `grep -c T.Test(` 实测 48；2026-10-15 实跑 `build/bin/test_hooks` 48/0/0，见 round-51-verify.log；差 3 腿待认领：`confirm callback failed single source (P2-86)`（ecddc2ee）+ `needs confirm single source (P2-87)`（84373a88）+ `gate timeout text single source (P2-109)`（35818515）；三腿均系 §3.2 文面单源腿，TC-*/EXEC-* 矩阵尚无对应 ID（B81 在矩阵内，P2-86/87/109 不在），待重分时按名认领；权威数以 `make test-hooks` 输出为准）。两者不混算。

## 覆盖对照

| 来源 | 覆盖点 | 对应 TC |
|------|--------|---------|
| CONTRACT §2 | HookType / HookContext | TC-COMPILE-003/004, TC-FUNC-005 |
| CONTRACT §3 | Register / Deregister | TC-FUNC-001/002, TC-EDGE-001/002 |
| CONTRACT 不变量 #1 | Pre 在执行前 | TC-DOMAIN-001, TC-INV-002 |
| CONTRACT 不变量 #3 | 不可阻塞 | TC-INV-001 |
| CONTRACT 开发契约 | 经 protocol Event | TC-INV-003 |
| ARCHITECTURE §2 禁止 | 无 git/chdir/执行工具 | TC-DEP-001/002, TC-INV-004 |
| ARCHITECTURE §4.2 | 注册顺序 | TC-FUNC-003 |
| ARCHITECTURE §6 | 注册表生命周期 | TC-FUNC-002, TC-EDGE-007 |
| ARCHITECTURE §5.1 | 依赖方向 | TC-COMPILE-005, TC-DEP-003 |
| module-registry | protocol + runtime | TC-DEP-003 |
| CONTRACT §3.1 门档 | matcher 预编译 + 三档门 + 来源信任 | 门匹配过滤 / 工具否决 / 停止截断 / 预编译大小写 / 信任策略 |
| CONTRACT §3.2 执行器 | FIFO + fail-closed + 有界等待 + 排空 | EXEC-ORDER / EXEC-GATE block+stop / EXEC-TIMEOUT / EXEC-DISPATCH / EXEC-SHUTDOWN / EXEC-CAPACITY / EXEC-GATE-OVERFLOW / EXEC-TIMEOUT-DEFAULT / K5.3 burst FIFO |
| CONTRACT §3.1 K105 | 5s/600s 分级 + 命令门 + 文案 | 超时分级 5s/600s / 异常 fail-closed / 超时 fail-closed / invoke-command 超时 |
| CONTRACT 载荷单源 | B69/B81 拒文 + B122 wire 形 | confirm-deny 单源 / payload wire 形 |
| CONTRACT §3.3 中断 | turn_interrupt observe-only | 中断触发 / 载荷形 / 门停止 / 门超时 |
| CONTRACT §6 kind 单源 (R832) | 9 叶常量全串 + 真路 kind 等值 | R832 hook kind text single-source / R832 compact hook kinds single-source |

---

本文件作为 hooks 模块 focused gate 规范。上述用例通过后方可认为本模块 Phase 0 门测达标。
