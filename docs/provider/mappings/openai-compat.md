# 映射附录：OpenAI 兼容 Chat Completions → protocol

> 适配器 id：`openai_compat`（D28）  
> 域模型：[../../protocol/CONTRACT.md](../../protocol/CONTRACT.md)  
> 门面：[../CONTRACT.md](../CONTRACT.md)  
> 对照：opencode `packages/llm/src/protocols/openai-chat.ts` / `openai-compatible-chat.ts`；  
> grok-build `xai-grok-sampling-types`（`ChatCompletionChunk` / `ToolCallDelta`）。

**范围：** `/v1/chat/completions`（`stream:true` 仅流式上送，非流省略）。Responses API 另文，不挡 P2。

**R3d（2026-09-10）+ 一等字段回归（2026-09-11）+ core 重加跟进（2026-09-11）+ core 再精简跟进（2026-09-12）：** 出站 JSON 装配委托 core `EncodeOpenAIRequest`
单一真相源（域模型经 `code888.provider.reqmapping` 译为 core 请求记录；
`penalties` 经 `ExtraJson` 逃生舱透传（core 再精简后无一等字段，跳过表同步移除无滞留；`InjectPenaltyExtra`
同写器/同谓词，未设位留空不上送）、`reasoning_content`
回显仍在；system 由编码器合并去重
单条首发；o1/o3/gpt-5 前缀改 `max_completion_tokens`）。

---

## 1. 请求：protocol → wire

### 1.1 顶层

| wire 字段 | 来源 |
|-----------|------|
| `model` | `TCompletionOptions.Model`（或实例 SetModel） |
| `stream` | 流式路径 `true`；非流省略（core 全家 true-only） |
| `temperature` | Options.Temperature；**`CTempUnset`（&lt;0）则省略**，勿臆造 |
| `max_tokens` | Options.MaxTokens；**0 则省略**（o1/o3/gpt-5 前缀改 `max_completion_tokens`，core Q-O1） |
| `top_p` | Options.TopP；**`CTopPUnset` 则省略** |
| `stop` | Options.Stop；**非空则 string 数组**（单/多统一数组形） |
| `seed` | Options.Seed；**`CSeedUnset` 则省略** |
| `frequency_penalty` / `presence_penalty` | Options；**`CPenaltyUnset` 则省略** |
| `tools` | 由 `TToolSpec[]` 映射（见下） |
| `tool_choice` | `TToolChoice`：`auto`/`none`/`required` 字符串；named→`{type:function,function:{name}}`；**unset 省略** |
| `stream_options` | 仅 `stream:true` 时：`{"include_usage":true}`（保证尾包 usage） |
| `messages` | 由 `TMessage[]` 映射 |

### 1.2 messages[]

| protocol | wire |
|----------|------|
| `Role=user` + parts text/image | `role:user`，`content` 为 string 或 content parts 数组 |
| `Role=assistant` + text/thinking/tool_use | `role:assistant`；text→content；**thinking→`reasoning_content`**（已实现）；tool_use→`tool_calls[]` |
| `Role=tool` + tool_result | `role:tool`，`tool_call_id`=Result.Id，`content`=结果文本/JSON 串 |
| `Role=system` + text | 首条单 `role:system`（多条合并去重，core §0 确定性规则） |

**多 part 文本：** 按 parts 顺序拼接，中间 `\n`（与常见 chat 习惯一致）。

**image：** `image_url` content part（URL 或 data URI）；不支持的网关 → 适配器错误 `lecProtocolMalformed` 或降级策略须显式。

### 1.3 tools[]（声明）

| TToolSpec | wire function tool |
|-----------|-------------------|
| Name | `function.name` |
| Description | `function.description`（可空则省略） |
| Input（JSON Schema 对象） | `function.parameters` |
| — | `type: "function"` |

`PermissionClass` / `SideEffect` **不**上送模型（仅 code888 内裁决）。

---

## 2. 非流式响应 → StreamDelta 序列

`choices[0].message`：

1. 若有 `reasoning_content` → 一条或多条 `thinking_delta`（可整段一次）  
2. 若有 `content` → `text_delta`（可整段一次）  
3. 每个 `tool_calls[i]` → `tool_use_start` +（args 可一次）`tool_use_delta` + `tool_use_end`  
4. 最后 `message_end`：  
   - `FinishReason` ← `choices[0].finish_reason`（map 见 §4）  
   - `Usage` ← 根级 `usage`（map 见 §5）  

---

## 3. 流式 SSE → StreamDelta

### 3.1 帧

- 行：`data: {json}`；`data: [DONE]` 结束  
- 忽略空行与注释行  

### 3.2 choice.delta

| delta 字段 | StreamDelta |
|------------|-------------|
| `content` 非空 | `text_delta`（Text=片段；BlockId 可固定 `"0"` 或空） |
| `reasoning_content` 非空 | **`thinking_delta`**（先于 content；非流式 message 同） |
| `tool_calls[]` | 见 §3.3 |
| `role` | 忽略（已由 Turn 约定 assistant） |

### 3.3 tool_calls 拼装（学 grok ToolCallDelta）

**Wire 事实：**

- 首包常带：`index`, `id?`, `type?`, `function.name?`, `function.arguments?`  
- 后续包常仅：`index`, `function.arguments` 碎片  

**适配器状态：** `Map[index] → { id, name, args: string builder, started: bool }`

| 事件 | 动作 |
|------|------|
| 见 index 且未 started | 发 `tool_use_start`（Id、Name；Id 可暂空待补）；started=true |
| 收到 id/name | 填桶；若 start 已发可再补（实现：start 尽量等有 id+name，或 start 后允许空 id 仅测试） |
| arguments 碎片 | 追加；发 `tool_use_delta`（ToolArgsFrag） |
| 流结束或 finish_reason=tool_calls 且桶未 end | 对每桶发 `tool_use_end`（完整 args 字符串可解析则填 Input JSON） |

**不变量：** 同一 index 只对应一次 start/end；delta 可多次。

### 3.4 结束

- 任一 chunk 带 `finish_reason` → 记到 pending  
- `[DONE]` 或连接结束 → 冲刷未 end 的 tool 桶 → `message_end(FinishReason, Usage?)`  
- 若只有 error 帧 → `error` delta，可不再 message_end（或 message_end reason=error）

---

## 4. finish_reason 映射

| wire | TFinishReason |
|------|---------------|
| `stop` | `frStop` |
| `length` | `frLength` |
| `tool_calls` | `frToolCalls` |
| `content_filter` | `frContentFilter` |
| `function_call`（旧） | `frToolCalls` |
| 其它/缺省 | `frUnknown` |
| 本地 Cancel | `frCancelled`（不依赖 wire） |

---

## 5. usage 映射

| wire（根 usage） | TTokenUsage |
|------------------|-------------|
| `prompt_tokens` | InputTokens（inclusive） |
| `completion_tokens` | OutputTokens（inclusive） |
| `total_tokens` | TotalTokens |
| `prompt_tokens_details.cached_tokens` | CacheReadInputTokens；并推 NonCachedInputTokens = prompt − cached（仅当有 breakdown） |
| `completion_tokens_details.reasoning_tokens` | ReasoningTokens |
| 无 breakdown | 可选字段留 0；**勿臆造** |
| 流式 usage | 任意 chunk 根 `usage`（含 finish 后的 include_usage 尾包）→ 写入最终 `message_end` |

实现：`MapOpenAIUsage`（非流/流共用）。不变量见 protocol CONTRACT §2.5（Usage）。

---

## 6. HTTP 错误 → ELLMError

| HTTP | Code |
|------|------|
| 401 | lecUnauthorized |
| 429 | lecRateLimited；若响应含 `Retry-After`/`retry-after-ms` → **`RetryAfterMs`** 可观测（秒×1000 或直读 ms）；**不自动 sleep** |
| 400 且 body 含 context 类 | lecContextOverflow（尽力解析） |
| 其它 4xx/5xx | lecOther 或 lecTransport |
| JSON/SSE 无法解析 | lecProtocolMalformed |
| 流/体中 `error` 对象 | sdkError → ChatCompletion **raise** lecProtocolMalformed（message 取自 wire） |
| Cancel | lecCancelled |

---

## 7. 测试要点（gate）

- 非流式：单 text → text_delta + message_end(stop)  
- 流式：多 content 碎片顺序拼接  
- tool_calls 跨 chunk 无 id 的后续包仍归同一 index  
- usage 在 message_end 可见（mock fixture）  
