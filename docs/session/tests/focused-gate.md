# focused-gate.md

> code888/session — 单元门测试（Phase 0）

## 目标

验证 [CONTRACT.md](../CONTRACT.md) 与 [ARCHITECTURE.md](../ARCHITECTURE.md)：

- `Session` / `SessionSnapshot` / Budget / 绑定 / 事件队列 / 压缩入口
- **消息轨追加为主**、**快照 immutable**、**不持有物理树**
- `BudgetExhausted` / `SessionOpFailed` 错误形状
- 依赖朝内：类型用 protocol，绑定触达 workspace，不直执 git/tools/provider

## 前置条件

- 编译工具链可用
- `protocol` 类型可链接；workspace 绑定可用桩
- 测试隔离：无真实文件系统业务、无真实 git 仓、无网络大模型
- 已读 CONTRACT §2–§4 与 ARCHITECTURE §5–§7

---

## 1. 编译测试

**TC-COMPILE-001**：session 模块独立编译

| 输入 | 预期 |
|------|------|
| 编译 `code888.session.*` | 成功，无错误 |

**TC-COMPILE-002**：protocol 类型依赖

| 输入 | 预期 |
|------|------|
| 移除/断开 `Message` 等 protocol 符号 | 编译失败或明确缺符号 |

**TC-COMPILE-003**：`Session` 字段完整性

| 输入 | 预期 |
|------|------|
| 对照 CONTRACT | 含 id, messages, context, budget, permissions, events, state, compact |

**TC-COMPILE-004**：`SessionSnapshot` 字段完整性

| 输入 | 预期 |
|------|------|
| 对照 CONTRACT | 含 id, messages, budget, state, root |

---

## 2. 核心功能测试

### 2.1 创建与消息轨

**TC-FUNC-001**：创建会话

| 输入 | 预期 |
|------|------|
| `Session.Create('s1')` | id='s1'；messages 空；生命周期 Idle（或等价） |

**TC-FUNC-002**：追加用户消息

| 输入 | 预期 |
|------|------|
| `AppendMessage(userMsg)` | 长度 +1；既有条目不变；进入 Active |

**TC-FUNC-003**：连续追加多条

| 输入 | 预期 |
|------|------|
| 追加 user + assistant | 顺序保持；无原地改写历史内容 |

**TC-FUNC-004**：显式 Compact

| 输入 | 预期 |
|------|------|
| `Compact()` | 存在 CompactMeta / 标记；非静默清空无 Meta |

### 2.2 快照

**TC-FUNC-005**：`GetState` 返回快照

| 输入 | 预期 |
|------|------|
| `snapshot := GetState()` | 类型为 SessionSnapshot；字段可读 |

**TC-FUNC-006**：快照与后续追加隔离

| 输入 | 预期 |
|------|------|
| 取快照后再 Append | `snapshot.messages` 长度与内容保持取瞬时值 |

**TC-FUNC-007**：快照 root 为逻辑根

| 输入 | 预期 |
|------|------|
| 绑定后 GetState | `root` 有逻辑根语义；不暴露须由 workspace 私有的物理托管路径作为可写句柄 |

### 2.3 Budget

**TC-FUNC-008**：Budget 初始化

| 输入 | 预期 |
|------|------|
| `Budget.Create(10000, 50)` | remainingTokens=10000；remainingToolCalls=50 |

**TC-FUNC-009**：扣减成功路径

| 输入 | 预期 |
|------|------|
| Reserve/Deduct 合法量 | 剩余减少；未耗尽 |

**TC-FUNC-010**：取消原子释放

| 输入 | 预期 |
|------|------|
| 预留后 `AtomicRelease` | 预留归还；无泄漏计数 |

### 2.4 绑定

**TC-FUNC-011**：一对一绑定

| 输入 | 预期 |
|------|------|
| `BindWorktree('main')` | 绑定成功；逻辑根更新 |

**TC-FUNC-012**：拒绝第二活跃绑定（或替换策略显式）

| 输入 | 预期 |
|------|------|
| 已绑定时再 Bind 另一 id | 失败或文档化的显式替换；不得静默双活跃 |

**TC-FUNC-013**：解绑 Suspended

| 输入 | 预期 |
|------|------|
| `UnbindWorktree()` | 进入 Suspended（或等价）；可再 Bind 恢复 Active |

### 2.5 事件队列

**TC-FUNC-014**：Enqueue + Read FIFO

| 输入 | 预期 |
|------|------|
| 依次入队 A,B | 出队顺序 A 然后 B |

**TC-FUNC-015**：事件含时间戳与来源（对齐 D7）

| 输入 | 预期 |
|------|------|
| 构造 MessageAppended 事件 | 具备 ts 与 source 字段语义 |

---

## 3. 边界测试

**TC-EDGE-001**：空会话 id

| 输入 | 预期 |
|------|------|
| `Create('')` | 明确拒绝或规范允许；行为稳定不崩溃 |

**TC-EDGE-002**：Budget 零工具次数

| 输入 | 预期 |
|------|------|
| `Create(tokens, 0)` 后工具扣减 | 立即耗尽或拒绝；错误含剩余量 |

**TC-EDGE-003**：负 Budget 构造

| 输入 | 预期 |
|------|------|
| `Create(-1, -1)` | 拒绝或钳制；不进入未定义状态 |

**TC-EDGE-004**：Terminated 后再 Append

| 输入 | 预期 |
|------|------|
| 结束后 Append | `SessionOpFailed`（含恢复建议）或明确拒绝 |

**TC-EDGE-005**：Compacting 中写入

| 输入 | 预期 |
|------|------|
| 压缩过程中 Append | 拒绝或排队；不撕裂消息轨 |

**TC-EDGE-006**：空 EventQueue Read

| 输入 | 预期 |
|------|------|
| 空队列 Read | 空结果/阻塞策略文档化；不崩溃 |

**TC-EDGE-007**：未绑定 GetState.root

| 输入 | 预期 |
|------|------|
| 无 Bind | root 空/默认语义明确 |

---

## 4. 错误 / 不变量 / 依赖

### 4.1 错误契约

**TC-ERR-001**：`BudgetExhausted` 含剩余 token 与工具数

| 输入 | 预期 |
|------|------|
| 耗尽路径 | 错误对象同时携带二者 |

**TC-ERR-002**：`SessionOpFailed` 含恢复建议

| 输入 | 预期 |
|------|------|
| 非法操作（如 Terminated 写入） | 失败含 recovery hint 字段/文案 |

**TC-ERR-003**：绑定不存在的 worktree 桩

| 输入 | 预期 |
|------|------|
| `BindWorktree('missing')` | 失败可诊断；session 不假装持有物理树 |

### 4.2 不变量

**TC-INV-001**：历史追加为主

| 输入 | 预期 |
|------|------|
| 尝试“修改历史第 0 条”API（若存在） | 不存在或被拒；正路径只有 Append |

**TC-INV-002**：压缩是 Meta

| 输入 | 预期 |
|------|------|
| Compact | 非静默；有 Meta/事件可观测 |

**TC-INV-003**：快照 immutable

| 输入 | 预期 |
|------|------|
| 持有 snapshot 期间改 Session | snapshot 不变 |

**TC-INV-004**：至多一 active worktree

| 输入 | 预期 |
|------|------|
| 双绑尝试 | 不变式保持 |

**TC-INV-005**：不持有物理树所有权

| 验证方式 | 预期 |
|----------|------|
| 源审 + API 面 | 无 DestroyWorktree 物理删除职责在 session |

**TC-INV-006**：事件无业务闭包

| 输入 | 预期 |
|------|------|
| Event 载荷 | 纯数据事实 |

**TC-INV-007**：事件 FIFO

| 输入 | 预期 |
|------|------|
| 乱序写入模拟 | 读出仍按入队序 |

### 4.3 依赖约束

**TC-DEP-001**：无 git/chdir；落盘仅 core.fs/json

| 验证方式 | 预期 |
|----------|------|
| 代码审查 | 无 libgit2/chdir/业务 git；D19 落盘 **只**经 `nextpas.core.fs` + `core.json`（禁止野生 fopen 路径当正式实现） |

**TC-DEP-002**：无 provider/tools 执行

| 验证方式 | 预期 |
|----------|------|
| 符号表 | 无 ChatCompletion、无 ExecuteTool |

**TC-DEP-003**：依赖 protocol + 绑定 workspace

| 验证方式 | 预期 |
|----------|------|
| uses / 注册表 | 与 module-registry 及 ARCH §5 一致 |

**TC-DEP-004**：禁止反向依赖 runtime 实现

| 验证方式 | 预期 |
|----------|------|
| uses 图 | session 不 uses runtime 推进实现（类型引用 AgentState 除外若共享在 protocol/runtime 边界需文档化） |

---

## 测试矩阵

| 测试类别 | 用例 ID 前缀 | 用例数 | 优先级 |
|----------|--------------|--------|--------|
| 编译测试 | TC-COMPILE | 4 | P0 |
| 核心功能 | TC-FUNC | 15 | P0 |
| 边界测试 | TC-EDGE | 7 | P1 |
| 错误契约 | TC-ERR | 3 | P0 |
| 不变量 | TC-INV | 7 | P0 |
| 依赖约束 | TC-DEP | 4 | P1 |
| **合计** | — | **40** | — |

### 覆盖对照（CONTRACT / ARCHITECTURE）

| 来源条款 | 覆盖用例 |
|----------|----------|
| CONTRACT §2 `Session` / `SessionSnapshot` | TC-COMPILE-003/004, TC-FUNC-001..007 |
| CONTRACT 不变量 1 追加为主 / Meta 压缩 | TC-FUNC-002..004, TC-INV-001/002 |
| CONTRACT 不变量 2 一对一 worktree | TC-FUNC-011..013, TC-INV-004/005 |
| CONTRACT 不变量 3 快照 immutable | TC-FUNC-005/006, TC-INV-003 |
| CONTRACT 不变量 4 Budget 原子释放 | TC-FUNC-008..010, TC-ERR-001 |
| CONTRACT 错误 `BudgetExhausted` / `SessionOpFailed` | TC-ERR-001/002, TC-EDGE-004 |
| ARCH §4 Turn / 快照 / 绑定时序 | TC-FUNC-002/005/011, TC-EDGE-007 |
| ARCH §5 邻模块交界 | TC-DEP-001..004, TC-FUNC-014 |
| ARCH §6 生命周期状态 | TC-FUNC-001/013, TC-EDGE-004/005 |
| ARCH §7 事件有序 / 无逻辑 | TC-FUNC-014/015, TC-INV-006/007 |
| D7 Event / D15 逻辑根 / D16 Cancel≠丢树 | TC-FUNC-007/015, TC-INV-005, TC-FUNC-010 |
| **D19** 落盘 / events.jsonl 权威 / workspace-key 分桶 | TC-FUNC-*（Load/Append/List）、TC-INV 持久化相关（若有） |
| **D21** SnapshotOf / Cancel 不删目录 | TC-FUNC-005/006, TC-INV-003 |
| **D23** 最近序 meta（供 -c） | List/「最近」相关用例 |

---

本文件作为 session 模块的 focused gate 测试规范。所有 P0 用例必须通过后方可进入下一阶段。
