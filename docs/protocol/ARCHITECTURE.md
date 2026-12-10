# protocol ARCHITECTURE.md

> 契约真源：[CONTRACT.md](CONTRACT.md)  
> 目标：让实现者 **一眼看清** 位置、数据流、组装状态机与三仓取舍，无需翻实现猜。

---

## 1. 在系统中的位置

```text
Surfaces (cli / tui / server)
        ↓ Command / Snapshot
    Runtime（编排 · 状态机）
        ↓ 只使用域类型与纯函数
 Session · Provider · Tools · Permission · Workspace · …
        ↓
    Protocol（本模块 · 最稳）
        ↓
    nextpas.core.json（TJSONValue）(+ 可选 base)
```

**依赖只朝内。** protocol **不**依赖任何其它 code888 agent 模块。

---

## 2. 职责切分

| 职责 | 在 protocol？ | 说明 |
|------|---------------|------|
| 域类型定义 | **是** | Message/Part/Event/Delta/Tool\*/Usage… |
| 构造 / 校验 / 编解码 | **是** | 纯函数 |
| 派生收集（tool uses 等） | **是** | 只读投影 |
| 并行提示（class→bool） | **是** | 数据级常量语义；**不是**调度器 |
| SSE / HTTP / 厂商 JSON 拼装 | **否** | provider + mappings |
| events.jsonl 文件 IO | **否** | session（类型用 Event） |
| 工具执行 / 权限裁决 | **否** | tools / permission |
| Turn 状态机 | **否** | runtime（**消费** Delta） |
| Budget 扣减 | **否** | session/runtime |

---

## 3. 逻辑单元（实现映射）

```text
┌─────────────────────────────────────────────┐
│              code888.protocol                 │  facade
├──────────────┬──────────────┬───────────────┤
│ .types       │ .validate    │ .fold         │
│  全部 type   │  Validate*   │  流式折叠     │
│  + Make*构造 │  + TryStr*   │  Init/Apply/  │
│  + 枚举编解码 │              │  Finish/Fold  │
│  + 派生投影   │              │               │
├──────────────┴──────────────┼───────────────┤
│ .codec（JSON ↔ 域类型）      │  （派生查询在  │
│  + 事件构造                 │   types 内）   │
└─────────────────────────────┴───────────────┘
         │
         ▼
  nextpas.core.json
```

`filechanges` 是只依赖 types 的纯 codec 叶子；validate/codec 共享该叶，
fold 继续只依赖 types+validate，facade 直接依赖保持原四单元。精确图与
允许/禁止边测试见 CONTRACT §7 和 `tests/protocol/check_dependencies.sh`。

无 `code888.protocol.construct` 单元（见 CONTRACT §7；`uses` 之无法编译）。

M1 可先单 unit，**语义边界**仍按上图，避免将来把 IO 塞进 types。

---

## 4. 业界对照与取舍

### 4.1 总表

| 主题 | codex | opencode | grok-build | code888 |
|------|-------|----------|------------|---------|
| 域/传输 | protocol crate | llm schema ≠ HTTP | wire 近产品 | **独立 protocol** |
| 内容模型 | Content/Turn/Response 大族 | tagged Part + reasoning | ChatContent + tool_calls 挂件 | **五 Part + kind；工具只在 parts** |
| 流 | 丰富 item 流 | **Event 全谱** | Chunk + ToolCallDelta | **StreamDelta 完备最小集** |
| 工具流 | call/output | tool-input-* | **index 分片注释** | start/delta/end；**适配器拼装** |
| 日志 | 多类型 rollout | session | updates.jsonl | **Event 一行（D19）** |
| Usage | 有 | inclusive+breakdown | prompt/completion/details | **TTokenUsage** |

### 4.2 深取舍

- **codex：** 学「独立 protocol + Phase 可选 + call/output 生命周期」；拒 TurnItem/ResponseItem 膨胀。  
- **opencode：** 学「tagged parts、Usage 不变量、Event 谱、ToolResult 分 kind、ToolDefinition.description」；拒把全谱 start/end/step 塞进地基。  
- **grok：** 学「FinishReason、ToolCallDelta 跨 chunk 纪律、四 Role」；**拒** wire message 当内部真源与 Message 级 `tool_calls` 双轨。

细节表见 CONTRACT **§10**。

### 4.3 后移（防范围爬升）

step 事件、text-start/end 强制成对、encrypted、多块 tool content、file_ref/audio、providerMetadata 上 Part —— 见 CONTRACT §8。

---

## 5. 流式组装（runtime 视角 · 消费 protocol）

```text
state = 空的 assistant Message（或流式缓冲 parts）

on text_delta:
  按 BlockId 找到或新建 pkText → 追加 Text
on thinking_delta:
  按 BlockId → pkThinking
on tool_use_start:
  记录 ToolId/Name；尚不写入最终历史（或仅内部缓冲）
on tool_use_delta:
  runtime **可忽略** frag（若只信 end）；调试可存
on tool_use_end:
  append pkToolUse(Status=pending, Input=ToolInput)
on message_end:
  设 Phase/Budget（若有 Usage）；AppendEvent(message_appended)
on error:
  Failed 路径；可 AppendEvent；Done 语义

推荐：以 tool_use_end.ToolInput 为完整参数真源，不在 runtime 重解析 frag。
```

```mermaid
stateDiagram-v2
  [*] --> Idle
  Idle --> Streaming: ChatCompletion 开始
  Streaming --> Streaming: text/thinking/tool deltas
  Streaming --> Ended: message_end
  Streaming --> Failed: error
  Ended --> ToolLoop: 存在 pending tool_use（P3+）
  ToolLoop --> Streaming: 结果入轨后再 completion
  Ended --> [*]
  Failed --> [*]
```

P1/P2 可能无 ToolLoop；状态机属 **runtime**，图仅说明 Delta 语义如何被消费。

---

## 6. Turn 数据流（产品视角）

```text
用户输入
  → user TMessage
  → Event message_appended（session）
  → provider.ChatCompletion(Messages, ToolSpecs, Options)
  → 多次 TStreamDelta
  → runtime 组装 assistant TMessage
  → Event message_appended
  →（P3+）执行工具 → tool_result Parts / Events → 再 completion
```

**真源分层：**

| 层 | 真源 |
|----|------|
| 磁盘 resume | `events.jsonl` 中的 **Event** |
| 模型出站流 | **StreamDelta**（易失；可回放测试） |
| 厂商字节 | provider 私有；**绝不**上公开 API |

---

## 7. 校验与编解码职责

```text
坏 JSON / 未知 role / 禁止的 tools[] 键
    → protocol.Try*FromJSON = False
    → session Load 映射为 SessionCorrupt 或拒载策略
好数据
    → 域 record
    → runtime/tools 再做业务（schema 符合性、权限、IO）
```

protocol **不**执行 JSON Schema against input；只保证 **域形状**合法。

---

## 8. 与 permission 的形状共享

```text
TPermissionClass 定义在 protocol（避免 tools/permission 循环与重复）
permission 模块：Decide(class, …) 只看 class
protocol：PermissionClassAllowsParallel 提供 D6 数据级提示
```

并行 **调度** 在 runtime；protocol 不启线程、不排队。

---

## 9. 测试架构

| 层 | 内容 |
|----|------|
| 编译 | 独立编译；无上层 uses |
| 单测 | Make/Validate/Codec/Collect/Parallel/Usage 派生 |
| 文档门 | 稳定 kind 表、对照表存在、mappings 存在 |
| 非目标 | 真网、真 fs、runtime 状态机 |

规范：[tests/focused-gate.md](tests/focused-gate.md)。

---

## 10. 相关

CONTRACT · README · focused-gate ·  
[../provider/mappings/](../provider/mappings/) ·  
[../session/CONTRACT.md](../session/CONTRACT.md) ·  
[../reference-codebases.md](../reference-codebases.md) ·  
[../architecture/overview.md](../architecture/overview.md)
