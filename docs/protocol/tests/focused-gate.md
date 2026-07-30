# focused-gate.md

> code888/protocol — 单元门测试（Phase 0）

## 目标

验证 [CONTRACT.md](../CONTRACT.md) 公开类型、不变量与错误契约，以及 [ARCHITECTURE.md](../ARCHITECTURE.md) 中「纯数据 / 零业务逻辑 / 依赖朝内」的边界。

本门确保：

- `TMessage` / `TPart` / `TStreamDelta` / `TTool*` / `TPermissionClass` / `TEvent` 可编译
- **Role 闭枚举**；Part **kind 标签**序列化纪律可测
- **无** Message.tools 第二真源（工具只在 parts）
- 历史追加、Meta 压缩、权限只看 class、Event 稳定 kind 可测
- protocol **不**实现 Runtime/Tools/HTTP，**不**依赖上层模块

## 前置条件

- 编译工具链可用（FPC / 项目约定编译器）
- protocol 单元可独立编译（无 runtime/session/tools 真实实现依赖）
- 测试环境隔离：不依赖真实文件系统、git 仓库、网络或大模型
- 已阅读 `CONTRACT.md`（含 StreamDelta、Role）与 `ARCHITECTURE.md` §3 对照

---

## 1. 编译测试

### 1.1 模块编译

**TC-COMPILE-001**：protocol 模块独立编译

| 输入 | 预期 |
|------|------|
| 编译 `code888.protocol.*`（或等价 unit） | 编译成功，无错误；无强制链接 runtime/tools |

**TC-COMPILE-002**：无上层 uses

| 输入 | 预期 |
|------|------|
| 静态检查 `uses` 子句 | 不出现 `code888.runtime` / `session` / `tools` / `hooks` / `provider` / `workspace` / `cli` / `tui` / `server` |

**TC-COMPILE-003**：核心类型符号存在

**TC-COMPILE-004**：Role / StreamDelta 完备 / 无双轨 tools

| 输入 | 预期 |
|------|------|
| 符号表 | `TMessageRole` 四值；`TStreamDeltaKind` 含 text/thinking/tool_use_start/delta/end/message_end/error |
| 符号表 | `TFinishReason`、`TTokenUsage`、`TToolResultBodyKind` 存在 |
| `TMessage` | **无**权威 tools[] 第二真源；可选 `Phase` |
| Part JSON | 必有 `"kind"` |

**TC-DOC-001**：对照与映射文档存在

| 输入 | 预期 |
|------|------|
| CONTRACT §8–§9 / ARCH §3 | codex 取舍表与三仓对照可读 |
| provider mappings | openai-compat + anthropic-messages 文存在（跨模块文档门） |

| 输入 | 预期 |
|------|------|
| 引用 `Message`, `Part`, `ToolCall`, `ToolResult`, `ToolSpec`, `PermissionClass` | 均可解析；字段与 CONTRACT §2 一致 |

**TC-COMPILE-004**：`PermissionClass` 枚举完整性

| 输入 | 预期 |
|------|------|
| 枚举成员列表 | 恰好包含 `Pure`, `Read`, `Write`, `Exec`, `Net`, `Meta`（顺序以实现为准，成员集合必须齐全） |

**TC-COMPILE-005**：`ToolCall.status` 合法值

| 输入 | 预期 |
|------|------|
| `ToolStatus` 定义 | 包含 `pending` / `executing` / `completed`（或等价标识符） |

---

## 2. 核心功能测试

### 2.1 Message / Part 领域

**TC-FUNC-001**：构造 user `Message`

| 输入 | 预期 |
|------|------|
| `role='user'`, 单一 `text` Part | 记录合法；`parts` 长度 1；`id` 非空 |

**TC-FUNC-002**：`Part` 变体 round-trip（语义）

| 输入 | 预期 |
|------|------|
| 分别构造 text / thinking / tool_use / tool_result / image | 各 `kind` 可区分；payload 与 kind 匹配（D5） |

**TC-FUNC-003**：assistant 消息可挂 `tools`

| 输入 | 预期 |
|------|------|
| `Message.tools` 含一个 `ToolCall` | 可选字段可为空数组或省略语义；有值时 id/name 有效 |

**TC-DOMAIN-001**：历史追加语义

| 输入 | 预期 |
|------|------|
| 对历史轨连续 Append 两条 `Message` | 长度 +2；既有条目内容不变（追加为主） |

**TC-DOMAIN-002**：`ToolSpec` 声明三段式之「声明」

| 输入 | 预期 |
|------|------|
| `name`, `input` JSONSchema, `class=Read`, `sideeffect` | 四字段齐全；缺 `class` 的构造在门测中判为非法 |

**TC-DOMAIN-003**：`ToolCall` 状态推进字段

| 输入 | 预期 |
|------|------|
| 初始 `pending`，写入 `executing`，再 `completed` | 字段可表示三态；门测记录合法迁移序列 |

**TC-DOMAIN-004**：`ToolResult` 成功回填

| 输入 | 预期 |
|------|------|
| `ok=True`, `output` 有值, `id` 与 call 一致 | 成功形状满足 CONTRACT；`error` 可空 |

**TC-DOMAIN-005**：`Budget` 挂载于 `Message`

| 输入 | 预期 |
|------|------|
| 构造带 `budget` 的 `Message` | 字段可读写；protocol 不自动扣减（无业务逻辑） |

**TC-FUNC-004**：`PermissionClass` 驱动并行提示（文档级断言）

| 输入 | 预期 |
|------|------|
| 映射表 Pure/Read → 可并行；Write/Exec/Net/Meta → 串行 | 与 D6 / ARCHITECTURE §4.3 一致（门测可用表驱动常量校验） |

---

## 3. 边界测试

### 3.1 空与极端载荷

**TC-EDGE-001**：空 `parts`

| 输入 | 预期 |
|------|------|
| `Message.parts = []` | 类型可表示；语义上由上层决定是否拒绝，protocol 不崩溃 |

**TC-EDGE-002**：空字符串 `text`

| 输入 | 预期 |
|------|------|
| `Part.kind=text`, `text=''` | 可表示；不隐式删除 Part |

**TC-EDGE-003**：未知/扩展 `role` 字符串

| 输入 | 预期 |
|------|------|
| `role='tool'` 或自定义 | 作为纯数据可承载；上层策略另测，protocol 不抛业务异常 |

**TC-EDGE-004**：超大 `image` data URI（模拟）

| 输入 | 预期 |
|------|------|
| 很长的 `image` 字符串 | 纯数据可持有；无 protocol 侧截断逻辑（截断属上层） |

**TC-EDGE-005**：`ToolCall.input` 空对象

| 输入 | 预期 |
|------|------|
| `input={}` | 合法 JSONValue；schema 校验属 tools/runtime，不在 protocol 执行 |

**TC-EDGE-006**：`tools` 与 `parts` 同时含 tool 信息

| 输入 | 预期 |
|------|------|
| `parts` 有 `tool_use` 且 `tools` 数组非空 | 类型允许；一致性由 runtime 保证，protocol 不强制归一 |

---

## 4. 错误 / 不变量 / 依赖

### 4.1 错误契约

**TC-ERR-001**：`ToolResult.error` 含阶段 `Executing`

| 输入 | 预期 |
|------|------|
| `ok=False`, `error='[Executing] …'` | 满足 CONTRACT §4 阶段要求 |

**TC-ERR-002**：阶段 `Authorizing` / `Inferring`

| 输入 | 预期 |
|------|------|
| 分别构造含 `[Authorizing]`、`[Inferring]` 前缀的 error | 三阶段均可表达；门测拒绝「无阶段纯自然语言」作为规范样例 |

**TC-ERR-003**：`WorkspaceOpFailed` 形状（跨文档对齐）

| 输入 | 预期 |
|------|------|
| 失败事件/结果含操作名 + 恢复建议字段语义 | 与 CONTRACT §4 一致；protocol/workspace 文档可引用同一形状 |

### 4.2 不变量

**TC-INV-001**：交互通道不变量

| 验证方式 | 预期 |
|----------|------|
| 架构/代码审查 + 文档断言 | 层间主路径仅 `Message` / `Event` / `WorkspaceCommand` |

**TC-INV-002**：压缩是 Meta

| 输入 | 预期 |
|------|------|
| 标记「压缩历史」的操作 class | 必须为 `Meta`；不得伪装为普通 Write 无审计路径 |

**TC-INV-003**：Event 时间戳与来源

| 输入 | 预期 |
|------|------|
| 构造/描述 Event 最小字段 | 必须含时间戳与来源；缺一则门测失败 |

**TC-INV-004**：裁决不看工具名

| 输入 | 预期 |
|------|------|
| 两工具同名不同 class / 同 class 不同名 | 门测夹具只比较 `PermissionClass`；禁止以 name 字符串做主路径分支（协议消费方桩） |

**TC-INV-005**：逻辑根不经 chdir

| 验证方式 | 预期 |
|----------|------|
| 代码审查 protocol + 消费方桩 | protocol 无 chdir API；切换经 `WorkspaceCommand` 文档约束 |

**TC-INV-006**：无业务逻辑符号

| 验证方式 | 预期 |
|----------|------|
| 符号表 / 源审 | protocol 单元无 `ExecuteTool`、`AdvanceState`、`CallProvider` 等业务过程 |

### 4.3 依赖约束

**TC-DEP-001**：无直接文件系统业务 API

| 验证方式 | 预期 |
|----------|------|
| 代码审查 | 无 `AssignFile` / 业务路径读写作为协议职责 |

**TC-DEP-002**：无 git / http 业务调用

| 验证方式 | 预期 |
|----------|------|
| 代码审查 | 无 libgit2、无 provider HTTP；仅允许 core 基础类型若已引入 |

**TC-DEP-003**：依赖方向只朝内

| 验证方式 | 预期 |
|----------|------|
| module-registry + uses 图 | protocol 允许 L0–L1；禁止依赖 L2 agent 模块 |

**TC-DEP-004**：反哺边界抽检

| 验证方式 | 预期 |
|----------|------|
| 设计审查 | 若仅通用 JSON 容器，应落在 core 而非扩张 protocol 业务过程 |

---

## 测试矩阵

| 测试类别 | 用例 ID 前缀 | 用例数 | 优先级 |
|----------|--------------|--------|--------|
| 编译测试 | TC-COMPILE | 5 | P0 |
| 核心功能 / 领域 | TC-FUNC / TC-DOMAIN | 9 | P0 |
| 边界测试 | TC-EDGE | 6 | P1 |
| 错误契约 | TC-ERR | 3 | P0 |
| 不变量 | TC-INV | 6 | P0 |
| 依赖约束 | TC-DEP | 4 | P1 |
| **合计** | — | **33** | — |

### 覆盖对照（CONTRACT / ARCHITECTURE）

| 来源条款 | 覆盖用例 |
|----------|----------|
| CONTRACT §2 公开类型 | TC-COMPILE-003/004/005, TC-FUNC-*, TC-DOMAIN-002..005 |
| CONTRACT §3 不变量 1–5 | TC-DOMAIN-001, TC-INV-001..005, TC-FUNC-004 |
| CONTRACT §4 错误契约 | TC-ERR-001..003 |
| ARCHITECTURE 纯数据 / 无状态 | TC-INV-006, TC-DOMAIN-005, TC-COMPILE-001 |
| ARCHITECTURE 依赖朝内 | TC-COMPILE-002, TC-DEP-001..004 |
| D5 Parts / D6 并行 / D7 Event | TC-FUNC-002, TC-FUNC-004, TC-INV-003 |

---

本文件作为 protocol 模块的 focused gate 测试规范。所有 P0 用例必须通过后方可进入下一阶段。
