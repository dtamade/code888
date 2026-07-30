# protocol ARCHITECTURE.md

> 契约真源：[CONTRACT.md](CONTRACT.md)

## 1. 位置

```text
Runtime / Session / Tools / Provider / TUI / …
    ↓ 只使用域类型
Protocol（本模块）
    ↓
nextpas.core.json（TJSONValue）
```

## 2. 职责

域模型、StreamDelta 流式面、Tool/Permission 形状、Event 落盘行型、序列化纪律。  
**不做** IO、执行、裁决、厂商解析。

## 3. 业界对照与取舍

### 3.1 总表

| 主题 | codex | opencode | grok-build | code888 |
|------|-------|----------|------------|---------|
| 域/传输分离 | protocol crate | llm schema ≠ HTTP protocol 包 | wire 与产品近 | **独立 protocol** |
| 内容模型 | ContentItem / TurnItem / Reasoning | tagged Part + reasoning | ChatContentBlock + reasoning_content | **五 Part + kind** |
| 流 | 丰富 | **Event 全谱 + Usage + Finish** | Chunk + ToolCallDelta | **StreamDelta 完备最小集** |
| 工具流 | call/output 分轨 | tool-input-* 状态 | **index 分片注释** | **start/delta/end + 适配器拼装** |
| 日志 | 多类型 rollout | session | updates.jsonl | **Event 一行（D19）** |

### 3.2 codex 取舍全表

见 CONTRACT **§8**（ResponseItem/TurnItem/ContentItem/Phase/Reasoning/Encrypted…）。

### 3.3 opencode 事件折叠

见 CONTRACT **§2.8.1**。  
**后移：** step-start/finish、text-start/end 成对强制、providerMetadata 全量、cache hint 上 Part。

### 3.4 grok 吸收

- `FinishReason` 枚举  
- `Usage` 字段与 details  
- **ToolCallDelta** 跨 chunk 无 id 的拼装纪律 → 写入 mappings + §2.8.3  
- **拒绝** wire message 当内部真源  

## 4. 流式组装（runtime 视角）

```text
state = empty assistant parts
on text_delta     → append/extend pkText
on thinking_delta → append/extend pkThinking
on tool_use_start → begin pending tool
on tool_use_delta → (provider 已拼；runtime 可忽略 frag 若只信 end)
on tool_use_end   → append pkToolUse(Status=pending)
on message_end    → 设 Phase/Budget from Usage；AppendEvent
on error          → Failed 路径
```

**推荐：** runtime 以 `tool_use_end.ToolInput` 为准，不重复解析 frag。

```mermaid
stateDiagram-v2
  [*] --> Streaming
  Streaming --> Streaming: text/thinking/tool deltas
  Streaming --> Ended: message_end
  Streaming --> Failed: error
  Ended --> [*]
  Failed --> [*]
```

## 5. 数据流（Turn）

```text
user Message → Event
→ ChatCompletion
→ deltas…
→ assistant Message → Event
→ (P3+) tool results → Event → 再 completion …
```

## 6. 相关

CONTRACT · README · focused-gate · [provider/mappings/](../provider/mappings/) · reference-codebases  
