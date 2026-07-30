# protocol ARCHITECTURE.md

> code888/protocol — 域模型架构（旗舰）  
> 契约真源：[CONTRACT.md](CONTRACT.md)

## 1. 模块位置

```text
Surfaces (cli / tui / server)
    ↓
Runtime
    ↓
Session · Tools · Provider · Workspace · …
    ↓  全部说「protocol 话」
Protocol   ← 本模块：Message / Part / Event / StreamDelta / ToolSpec
    ↓  可选
nextpas.core.json（TJSONValue）等基础类型
```

- **上**：几乎所有 agent 模块  
- **下**：仅 core 基础类型；**禁止** agent 模块反向 depends  
- **旁路禁止**：HTTP wire、厂商 SDK 类型  

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 域模型 | 统一用户/助手/工具/事件的内容形状 |
| 流式面 | StreamDelta 供 provider→runtime |
| 工具声明形状 | ToolSpec + PermissionClass（裁决在 permission） |
| 落盘行型 | Event 五字段；支撑 D19 |
| 序列化纪律 | Part `kind` 标签；Role 闭枚举 |

**不负责：** 状态机、HTTP、执行工具、权限策略引擎、UI。

## 3. 业界对照（强制 · §0.3）

| 主题 | codex (`codex-rs/protocol`) | opencode (`packages/llm` schema) | grok-build (sampling-types / shell) | **code888 选择** |
|------|------------------------------|----------------------------------|--------------------------------------|------------------|
| 域模型独立 | 独立 protocol crate，与 API client 分离 | llm **数据 schema** 与 HTTP `packages/protocol` 分离 | ChatContentBlock 偏 **OpenAI wire** | **独立 protocol 模块** = 域模型；wire 只在 provider |
| 内容切片 | ContentItem / TurnItem / Reasoning | tagged `type`：text/media/tool-call/tool-result/**reasoning** | text + image_url；reasoning 常挂 message 字段 | **五 Part + kind 标签**；thinking≡reasoning |
| 工具位置 | FunctionCall 与 Message 分轨 | tool 亦为 ContentPart | `tool_calls[]` 挂在 message | **仅 parts 内 tool_***；废止 Message.tools 双真源 |
| 角色 | 强类型 | MessageRole | Role enum | **mrUser\|Assistant\|System\|Tool** |
| 流式 | 丰富事件模型 | stream / streamTurn | SSE 在 shell collect | **StreamDelta 最小五 kind** |
| 日志权威 | rollout JSONL 多类型 | session 侧 | updates.jsonl 等 | **Event 一行一对象（D19）**；拒多 envelope 主路径 |

### 3.1 拒绝

- 把 grok/OpenAI **wire Message** 当 session 真源  
- Part 无 discriminator 的「裸字段大记录」JSON  
- 同时维护 `Message.tools` 与 `parts.tool_use` 两套权威  
- 在 protocol 实现 provider 行为  

### 3.2 借鉴

- **codex**：域模型与传输分离、工具调用生命周期清晰  
- **opencode**：portable 数据 schema、tagged union Part、reasoning 一等、LLM 不做 session  
- **grok**：流式收集与产品壳分离的工程直觉（实现落在 provider/runtime）  

## 4. 类型角色

| 类型 | 角色 | 主消费者 |
|------|------|----------|
| TMessage / TPart | 历史与 Turn 载体 | session, runtime, tui, provider 入站 |
| TStreamDelta | 模型输出增量 | provider→runtime |
| TToolCall / TToolResult | 工具实例与结果 | runtime, tools, hooks |
| TToolSpec | 注册与给模型看的 schema | tools, provider 出站声明 |
| TPermissionClass | 裁决键 | permission, runtime |
| TEvent | 可观测与 resume 真源行 | session, hooks, tui, server |
| TBudget | 计数形状 | session, runtime |

## 5. 数据流

```text
用户输入
  → runtime 构造 TMessage(role=user, parts=[text])
  → session.AppendEvent(message_appended)
  → provider.ChatCompletion(messages, toolSpecs, options)
  → ILLMCompletion 多次 NextDelta
        text_delta / thinking_delta / tool_use_delta / …
  → runtime 组装 assistant TMessage
  → session.AppendEvent(message_appended)
  → （工具环 Phase3+）tool_result parts …
```

```mermaid
flowchart LR
  subgraph protocol_types [protocol 形状]
    M[TMessage]
    D[TStreamDelta]
    E[TEvent]
  end
  U[User] --> RT[runtime]
  RT --> M
  RT --> PV[provider]
  PV --> D
  D --> RT
  RT --> M
  RT --> E
  E --> SS[session 落盘]
```

## 6. 序列化

- Event / Message / Part：**UTF-8 JSON**  
- Part：**必有** `"kind"`  
- Role：四字面量  
- `TJSONValue`：core.json  

## 7. 不变量（架构）

1. 无 IO、无上层 uses  
2. 工具真源只在 Parts  
3. StreamDelta 不替代 Event 权威日志  
4. 稳定 Event kind 扩展须改 CONTRACT  
5. 改形状同步 provider / session / gate  

## 8. 相关

- [CONTRACT.md](CONTRACT.md) · [README.md](README.md) · [tests/focused-gate.md](tests/focused-gate.md)  
- [../provider/ARCHITECTURE.md](../provider/ARCHITECTURE.md)  
- [../reference-codebases.md](../reference-codebases.md)  
