# focused-gate.md

> code888/protocol — 模块门测（M1 / D20）  
> 真源：[../CONTRACT.md](../CONTRACT.md) · [../ARCHITECTURE.md](../ARCHITECTURE.md)

## 目标

证明 protocol **公开类型、纯函数 API、不变量、错误契约、依赖边界** 与 CONTRACT 一致。

本门确保：

- `TMessage` / `TPart` / `TStreamDelta` / `TTool*` / `TPermissionClass` / `TEvent` / `TTokenUsage` / `TFinishReason` 可编译  
- Role / Part kind / StreamDelta kind **闭枚举**；JSON 必有 Part `"kind"`  
- **无** Message 权威 `tools[]`；工具只在 parts  
- 构造 / 校验 / 编解码 / 派生查询可测  
- protocol **不**实现 Runtime/Tools/HTTP；**不**依赖上层模块  

## 前置

- 编译工具链可用；`nextpas.core.test` 可用  
- protocol 可独立编译  
- 隔离：无真实 fs / git / 网络 / 大模型  
- 已读 CONTRACT（含 §2.8 StreamDelta、§3 API、§10 对照）

---

## 1. 编译与符号

### TC-COMPILE-001：独立编译

| 输入 | 预期 |
|------|------|
| 编译 `code888.protocol*` | 成功；无强制链接 runtime/session/tools/provider |

### TC-COMPILE-002：无上层 uses

| 输入 | 预期 |
|------|------|
| 静态检查 uses | 不出现 `code888.runtime` / `session` / `tools` / `hooks` / `provider` / `workspace` / `cli` / `tui` / `server` |

### TC-COMPILE-003：核心类型符号

| 输入 | 预期 |
|------|------|
| 符号表 | 存在 `TMessage`, `TPart`, `TPartKind`, `TMessageRole`, `TMessagePhase`, `TToolCall`, `TToolResult`, `TToolSpec`, `TToolStatus`, `TPermissionClass`, `TSideEffect`, `TStreamDelta`, `TStreamDeltaKind`, `TFinishReason`, `TTokenUsage`, `TEvent`, `TBudget`, `TErrorStage`, `TToolResultBodyKind` |

### TC-COMPILE-004：闭集与无双轨

| 输入 | 预期 |
|------|------|
| `TMessageRole` | 恰好四值 user/assistant/system/tool |
| `TPartKind` | 恰好五值 text/thinking/tool_use/tool_result/image |
| `TStreamDeltaKind` | 含 text/thinking/tool_use_start/delta/end/message_end/error |
| `TMessage` | **无** `tools` 字段；有可选 `Phase`、`Budget`、`Parts` |
| Part JSON | 必有 `"kind"`（编解码测） |

### TC-COMPILE-005：PermissionClass 全集

| 输入 | 预期 |
|------|------|
| 枚举 | 恰好 `Pure, Read, Write, Exec, Net, Meta`（标识符以实现为准，集合齐全） |

### TC-COMPILE-006：ToolStatus

| 输入 | 预期 |
|------|------|
| 枚举 | `pending` / `executing` / `completed` |

### TC-DOC-001：对照与映射文档

| 输入 | 预期 |
|------|------|
| CONTRACT §10 / ARCH §4 | 三仓对照与 codex 取舍表可读 |
| `docs/provider/mappings/` | 存在 `openai-compat.md` 与 `anthropic-messages.md` |

---

## 2. 构造与领域行为

### TC-FUNC-001：user 文本 Message

| 输入 | 预期 |
|------|------|
| `MakeTextMessage(id, mrUser, "hi")` | Role=user；Parts 长 1；kind=text；Id 非空；Validate 通过 |

### TC-FUNC-002：五类 Part

| 输入 | 预期 |
|------|------|
| 分别 Make text/thinking/tool_use/tool_result/image | kind 可区分；ValidatePart 在合法载荷下通过 |

### TC-FUNC-003：工具只在 Parts

| 输入 | 预期 |
|------|------|
| Message 含 pkToolUse / pkToolResult | CollectToolUses/Results 能投影；类型/JSON **无**权威 tools 数组 |

### TC-FUNC-004：PermissionClass 并行提示

| 输入 | 预期 |
|------|------|
| `PermissionClassAllowsParallel` | Pure/Read → True；Write/Exec/Net/Meta → False |

### TC-FUNC-005：ToolSpec 声明

| 输入 | 预期 |
|------|------|
| Name+Description+Input schema+Class+SideEffect | ValidateToolSpec 通过；缺 Name 失败 |

### TC-FUNC-006：ToolCall 状态可表示

| 输入 | 预期 |
|------|------|
| pending → executing → completed | 三态字段可写；Validate 在 Id/Name 非空时通过 |

### TC-FUNC-007：ToolResult 成功 / 失败

| 输入 | 预期 |
|------|------|
| Ok 文本/JSON | body_kind 匹配；Id 与 call 一致语义可表达 |
| `MakeToolResultError(..., esExecuting, ...)` | Error 含 `[Executing]` 前缀 |

### TC-FUNC-008：Budget 挂载

| 输入 | 预期 |
|------|------|
| Message.Budget 可读写 | protocol **不**自动扣减 |

### TC-FUNC-009：StreamDelta 最小生命周期

| 输入 | 预期 |
|------|------|
| 构造 start → delta → end → message_end | kind 正确；end 可带 ToolInput；message_end 可 HasUsage+FinishReason；Done 在 end/error 语义正确 |

### TC-FUNC-010：Usage 派生

| 输入 | 预期 |
|------|------|
| Output=10, Reasoning=3 | `VisibleOutputTokens` = 7；Reasoning>Output 时夹到 0 |

### TC-FUNC-011：Event 最小字段

| 输入 | 预期 |
|------|------|
| MakeEvent 五字段 | ValidateEvent：Id/Ts/Source/Kind 非空则通过；缺一失败 |
| `IsStableEventKind` | P0 表内 kind → True（含 `checkpoint_created/rolled_back/plan_approved/plan_denied` 四新增 + `sched_shed/sched_peak` D-T4 + `workflow_journal` E-T7；随意串 → False |

### TC-FUNC-012：Phase 缺省

| 输入 | 预期 |
|------|------|
| 未设 Phase | mpNone；序列化可省略 phase 键 |

### TC-FUNC-013：思考时长 + 折叠盖章 + 中断指纹（K68/K71/K73）

| 输入 | 预期 |
|------|------|
| `MakeThinkingPart` 缺省 | `DurationMs=0`（未知）；`PartToJSON` 省 `duration_ms` 键；回读仍 0（旧存档兼容） |
| `DurationMs=4200` | 编解码往返保真（`TestThinkDurationCodec`） |
| `FoldStreamDeltas(...,AThinkMs)` | 单值仅盖首个 `pkThinking`；0 不盖（`TestFoldStampsThinkDuration`） |
| `FoldStreamDeltas(...,AThinkMsList)` | 按序盖第 k 个 `pkThinking`（>0 才盖，短表余下不盖；`TestFoldStampsMultipleThinkDurations`） |
| `StreamDeltasTransportBroken` | 含 `transport_error` 类 `sdkError` 即 True；确定性错误不重试（`TestStreamBreakDetect` 语义，runtime 唯一判定源） |

### TC-FUNC-014：审批拒因 + 附带编解码（S10/S8）

| 输入 | 预期 |
|------|------|
| `TConfirmCallback` | 含 `out AFeedback`（B69 拒因通道；''=无理由，批准恒 ''） |
| `ToolCapabilitiesToJSON` 往返 | S8 默认往返一致 |
| `ToolCallToJSON/ToolResultToJSON` | 单向附带工具存在（调试/投影用，无 TryFrom） |
| `EmptyOwnedJsonObject/DefaultCompactKnobs/PartKindName` | 空对象/'{}'、压缩默认（尾 5 轮 + 近 10 条）、别名 = `PartKindToStr` |

---

## 3. 编解码

### TC-CODEC-001：Message round-trip

| 输入 | 预期 |
|------|------|
| 含多 Part 的 Message → JSON → 回读 | 字段语义一致；kind 标签保留 |

### TC-CODEC-002：禁止 tools 第二真源

| 输入 | 预期 |
|------|------|
| JSON 顶层含 `"tools": [...]` | `TryMessageFromJSON` **失败**（不默默采用） |

### TC-CODEC-003：未知 role 拒载

| 输入 | 预期 |
|------|------|
| `"role": "narrator"` 或其它非四值 | **失败**；不猜测为 user |

### TC-CODEC-004：未知 Part kind 拒载

| 输入 | 预期 |
|------|------|
| `"kind": "audio"` | **失败** |

### TC-CODEC-005：Event 一行形状

| 输入 | 预期 |
|------|------|
| EventToJSON | 含 id/ts/source/kind/payload；可再 FromJSON |

### TC-CODEC-006：枚举字符串稳定

| 输入 | 预期 |
|------|------|
| Role/Part/Delta/Finish/Status 与 CONTRACT JSON 名 | ToStr/TryStr 双向一致 |

---

## 4. 边界

### TC-EDGE-001：空 Parts

| 输入 | 预期 |
|------|------|
| `Parts=[]` | 类型可表示；ValidateMessage 对 Id/Role 仍可过（空 parts 不强制失败，除非实现选择更严并文档化） |

### TC-EDGE-002：空文本 Part

| 输入 | 预期 |
|------|------|
| text="" | 可表示；不隐式删 Part |

### TC-EDGE-003：空 ToolCall.input 对象

| 输入 | 预期 |
|------|------|
| Input=空 JSON 对象 | 合法形状；schema 符合性不在 protocol 执行 |

### TC-EDGE-004：超长 ImageRef（模拟）

| 输入 | 预期 |
|------|------|
| 很长 data URI 字符串 | 可持有；protocol **无**截断逻辑 |

### TC-EDGE-005：message_end 无 Usage

| 输入 | 预期 |
|------|------|
| HasUsage=False，Usage 全 0 | 合法；不得被测试当成「真实零 token 账单」断言强加 |

### TC-EDGE-006：tool_use 无 end（不完整流）

| 输入 | 预期 |
|------|------|
| 仅 start+delta | 单条 Delta 仍可 Validate 按 kind；**会话完整性**由 runtime 测，不在本模块强制全局状态机 |

---

## 5. 错误契约

### TC-ERR-001：三阶段 Error 前缀

| 输入 | 预期 |
|------|------|
| Inferring / Authorizing / Executing | `ErrorStagePrefix` 与 MakeToolResultError 产出含对应 `[…]` |

### TC-ERR-002：失败结果无阶段前缀

| 输入 | 预期 |
|------|------|
| Ok=false 且 Error 无阶段前缀 | ValidateToolResult **失败**（规范样例） |

### TC-ERR-003：workspace_op_failed 文档对齐

| 输入 | 预期 |
|------|------|
| 稳定 kind 常量/表 | 含 `workspace_op_failed`；Payload「操作名+恢复建议」在 CONTRACT/workspace 可引用同一语义 |

---

## 6. 不变量（审查 + 可自动化部分）

### TC-INV-001：无业务过程符号

| 方式 | 预期 |
|------|------|
| 符号/源审 | 无 `ExecuteTool`、`AdvanceTurn`、`CallProvider`、`Chdir` 等 |

### TC-INV-002：依赖只朝内

| 方式 | 预期 |
|------|------|
| module-registry + uses | 仅 core 基础；禁止 L2 agent 模块 |

### TC-INV-003：无 fs/http/git 业务 API

| 方式 | 预期 |
|------|------|
| 源审 | 无业务路径读写、无 libgit2、无 provider HTTP |

### TC-INV-004：压缩是 Meta 语义

| 方式 | 预期 |
|------|------|
| 文档 + kind | `meta_compacted` 在稳定表；不与普通 Write 混淆 |

### TC-INV-005：裁决不看工具名（消费方桩）

| 方式 | 预期 |
|------|------|
| 门测夹具 | 只比较 PermissionClass；同名不同 class / 同 class 不同名 |

### TC-INV-006：Part 载荷矩阵

| 输入 | 预期 |
|------|------|
| pkText 却填满 ToolUse | ValidatePart 失败（或 Construct 后 Clear 再 Validate 通过——实现二选一，须与 CONTRACT §2.3.1 一致并测） |

---

## 7. 测试矩阵

| 类别 | 前缀 | 约数 | 优先级 |
|------|------|------|--------|
| 编译/文档 | TC-COMPILE / TC-DOC | 7 | P0 |
| 功能 | TC-FUNC | 14 | P0 |
| 编解码 | TC-CODEC | 6 | P0 |
| 边界 | TC-EDGE | 6 | P1 |
| 错误 | TC-ERR | 3 | P0 |
| 不变量 | TC-INV | 6 | P0 |
| **合计** | — | **42** | — |

> **R715 未知 role 文案单源（2026-10-15）**：`test_protocol` 70→71（+1 `unknown role single-source`：纯面全串钉住 + types/codec 双真路等值；首跑即绿；wire 零变）。
>
> **R824 json 解析失败文面单源（2026-10-16）**：`test_protocol` 71→72（+1 `R824 json parse error single-source`：常量全串钉住 + TryPartFromJSON/TryMessageFromJSON/TryEventFromJSON 三真路同词等值；failing-first 红转绿；wire 零变）。
>
> **口径注记**：合计 42 = 本门测**规范用例数**（设计态；分类行加总 7+14+6+6+3+6=42 自洽；“~42/~43”为历史约数，本轮收紧）；实现态执行 = `tests/protocol/test_protocol.lpr` 单套件（2026-10-17 合流树 `grep -c T.Test(` 复验 73；2026-10-17 合流树实跑 `build/bin/test_protocol` 73/0/0，见 round-835-merged-suites.log；2026-10-16 复验 72（实跑 72/0/0，见 round-824-protocol.log）；71 为 R715 时点值，见 round-715-full.log；编解码/相位/预算腿均在注册段内，明细以注册段为准；实测以 `make test-protocol` 为准）。两者不混算。

### 覆盖对照

| CONTRACT | 用例 |
|----------|------|
| §2 类型（含 DurationMs/4 新增 kind/共享词表） | COMPILE-003..006, FUNC-001..012, FUNC-013..014 |
| §3 API（含 Fold 重载/TransportBroken/附带编解码） | FUNC + CODEC |
| §4 序列化 / 禁 tools | CODEC-001..002, FUNC-003 |
| §5 错误 | ERR-*, CODEC-003..004 |
| §6 不变量 | INV-* |
| §2.8 StreamDelta | FUNC-009, EDGE-005..006 |
| §10 对照 | DOC-001 |
| D6 并行 | FUNC-004, INV-005 |

---

## 8. DoD（本模块可标 DONE）

1. P0 用例全绿（`make test-protocol`）  
2. 实现符号与 CONTRACT §2–§3 对齐（允许 unit 拆分）  
3. 无 IO；uses 图干净  
4. 邻模块若仍依赖 P1 子集字段：允许暂时适配层，但 **不得**把双轨 tools / 开放 role 写回 protocol  

---

本文件与 CONTRACT 冲突时 **以 CONTRACT 为准** 并回写本文件。


## I01a-d 文件变更事实（protocol 切片）

`tests/protocol/test_protocol.lpr` 的 `file changes` 用例驱动纯 codec、
ValidateToolResult/Part、Part/Message/view 真实入口，覆盖：

- before/after UTF-8 roundtrip、旧消息逐字节兼容、record/string 副本隔离。
- 必填字段类型、闭集动作、未知侧不带正文、create/delete 缺席侧不变量。
- 文件数、路径/单侧/总载荷/wire 预算，NUL/坏 UTF-8，部分失败与 omitted。
- 负控：把 `old_text` 编码为空，两条前像/副本门必须失败，恢复后复绿。

直接消费者门：session 的 `file changes persist and isolate` 经真实
RecordMessage→events→LoadSession；provider 的两个 mock 请求路径确认呈现
old/new 不进入模型 wire。tools/runtime/ACP 定向套件保障结果类型加性兼容。
执行层捕获与编辑器 diff 留 I01a-d 后续；本门不声称真实工具已产 diff。

依赖图回归：`sh tests/protocol/check_dependencies.sh` 驱动生产 `proto_denied` 谓词的 49 条边；新叶回指 codec/validate/facade、依赖外层和未登记叶均拒绝。该门纳入 `make test-protocol`。


## I01a-g 消息默认值

- `message initialization constructor`：复用已取消变量、遍历所有 Role，检查
  Phase/Budget/Cancelled 与正常 JSON 省略取消键。
- `message initialization complete fold`：真实部分取消折叠后，同变量完整
  折叠并 codec 往返，完整回复恢复非取消。
- `message initialization failure` 与 `early failure`：未完成 build 和错误
  delta 在两条生产返回路径清掉旧取消标记。退回原 types/fold 必须两门红。
- runtime `R-B82 cancel keeps partial output`：真实异步流屏障取消、续答，
  确认旧前缀 true/新回复 false；flush、释放 runtime/session 后实际 LoadSession
  重载，两条消息及各自标志保持。
- `scripts/check_acp.py` 的 cancel-continue 从实际 events.jsonl 检查两个完整
  回复都省略 cancelled；全脚本继承用户 HOME，只隔离应用 CODE888_HOME。

构造/成功折叠在原生产源码也通过；红门及负控的确定性证据来自失败输出，
实客户端旧事件不会被本轮自动改写。完整证据 `docs/plans/verify/message-defaults.log`。


## I01a-i 文本便捷入口默认值

- `text message initialization constructor`：取消旧记录后逐 Role 重新构造，
  Id/Role/单文本Part/Phase/预算四字段/Cancelled 与正常 JSON 一起断言。
- `text message initialization try success`：strict role 成功入口消费相同断言，
  保留旧实现本来通过的成功回归。
- `text message initialization try failure`：未知 role 复用已取消记录，失败输出
  为空消息且默认取消 False，错误字面保持。
- 原 production types 负控须1/2/0，源码hash精确恢复后重建；回归范围为
  protocol及直接provider/runtime/ACP，完整证据 `text-message-defaults.log`。


## I01a-j 工具调用错误默认值

- `tool call initialization`：复用带无效/不完整参数错误的旧调用，为每个状态
  构造新合法调用；检查错误为空、标识/参数/状态正确、校验通过且 wire 省略错误；
  空输入仍为 `{}`。
- `tool call explicit error round-trip`：无效 JSON、不完整调用、长度限制三种
  Fold 失败事实经 Part codec 保持原因与调用标识。旧构造入口负控须复现错误残留。
