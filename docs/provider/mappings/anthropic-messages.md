# 映射附录：Anthropic Messages → protocol

> 适配器 id：`anthropic_messages`（D28）  
> 域模型：[../../protocol/CONTRACT.md](../../protocol/CONTRACT.md)  
> 门面：[../CONTRACT.md](../CONTRACT.md)  
> 对照：opencode `packages/llm/src/protocols/anthropic-messages.ts`；官方 Messages + stream events。

**范围：** `POST /v1/messages`（`stream:true` 仅流式上送，非流省略）。

**R3e（2026-09-10）+ 一等字段回归（2026-09-11）+ core 重加跟进（2026-09-11）+ core 再精简跟进（2026-09-12）：** 出站 JSON 装配委托 core `EncodeAnthropicRequest`
单一真相源（域模型经 `code888.provider.reqmapping` 译为 core 请求记录；
`top_k` 经 `ExtraJson` 逃生舱透传（core 再精简后无一等字段，跳过表同步移除无滞留；`InjectTopKExtra`
同 Int 写器，未设位留空不上送；本缝只调非 count 入口，
旧“count 下省略”成立）；
`none` 收敛为 omit tools+choice；错位 part 由
编码器 fail-closed；工具参数/scheme 由编码器校验归一）。  
**禁止**把 Claude 假装成 OpenAI chat/completions 糊弄（D28）。

---

## 1. 请求：protocol → wire

### 1.1 顶层

| wire | 来源 |
|------|------|
| `model` | Options.Model |
| `max_tokens` | **必填**（Anthropic 要求）；Options.MaxTokens≤0 时用适配器默认（须文档常量，如 4096） |
| `stream` | 流式路径 `true`；非流省略（core 全家 true-only） |
| `temperature` | Options；可省略 |
| `top_p` | Options.TopP；unset 省略 |
| `top_k` | Options.TopK；**≤0 省略** |
| `stop_sequences` | Options.Stop；非空 string 数组 |
| `system` | 所有 `Role=system` 的 text parts 拼接；或单条 system |
| `messages` | 仅 user/assistant/tool 轮次（见下） |
| `tools` | TToolSpec → Anthropic tools 格式 |
| `tool_choice` | `TToolChoice`：auto→`{type:auto}`；required→`{type:any}`；named→`{type:tool,name}`；**unset 省略**；none→省略 tools+choice（opencode 同形，结果等价） |

**Header（适配器私有）：** `x-api-key`、`anthropic-version`（实现钉版本号）。

### 1.2 messages 轮次

Anthropic **不**在 messages 里放 system（已抽到顶层）。

| protocol 序列 | wire |
|---------------|------|
| user text/image parts | `role:user`，`content` 块数组 |
| assistant text/thinking/tool_use | `role:assistant`，content：text / thinking / tool_use 块 |
| tool_result | **user** 消息中的 `tool_result` 块（Anthropic 惯例），`tool_use_id`=Result.Id |

**合并规则：** 连续同 role 可合并为一条 wire message（实现可选）；tool_result 必须紧跟对应 tool_use 轮次之后。

### 1.3 content 块

| Part | Anthropic block |
|------|-----------------|
| pkText | `{ "type":"text", "text":"..." }` |
| pkThinking | `{ "type":"thinking", "thinking":"..." }`（**已实现原生块**；signature / budget 产品面后移） |
| pkImage | image source base64/url 块 |
| pkToolUse | `{ "type":"tool_use", "id", "name", "input":{} }` |
| pkToolResult | `{ "type":"tool_result", "tool_use_id", "content":... }` |

### 1.4 tools 声明

| TToolSpec | wire |
|-----------|------|
| Name | `name` |
| Description | `description`（可空则省略） |
| Input schema | `input_schema` |
| — | 无 permission / SideEffect 上送 |

---

## 2. 非流式响应 → StreamDelta

`content[]` 按序：

| block type | deltas |
|------------|--------|
| `text` | `text_delta`（整段可一次） |
| `thinking` | `thinking_delta` |
| `tool_use` | `tool_use_start` + `tool_use_delta`（input JSON 串）+ `tool_use_end` |

然后 `message_end`：

- `FinishReason` ← `stop_reason`（§4）  
- `Usage` ← `usage`（§5）  

---

## 3. 流式 events → StreamDelta

典型事件（名称以官方为准，实现跟版本）：

| 事件 | 动作 |
|------|------|
| `message_start` | 可忽略或记 id |
| `content_block_start` (text) | 记 block 下标；可选 BlockId |
| `content_block_delta` (`text_delta`) | `text_delta` |
| `content_block_start` (thinking) | — |
| `content_block_delta` (thinking) | `thinking_delta` |
| `content_block_start` (tool_use) | `tool_use_start`（id, name） |
| `content_block_delta` (`input_json_delta`) | `tool_use_delta`（partial_json） |
| `content_block_stop` (tool_use) | `tool_use_end` |
| `message_delta` (stop_reason, usage) | 记 pending finish/usage |
| `message_stop` | 冲刷 → `message_end` |
| error 事件 | **`sdkError`**（ErrorCode←error.type，ErrorMessage←error.message）→ ChatCompletion raise |

**拼装：** tool 的 input 以字符串拼接 partial_json，end 时再 `json.Parse` → ToolCall.Input；失败 → `tool_use_end` 仍发，Input 空，并 `error` 或 message_end reason=error。

---

## 4. stop_reason → FinishReason

| Anthropic | TFinishReason |
|-----------|---------------|
| `end_turn` | `frStop` |
| `max_tokens` | `frLength` |
| `tool_use` | `frToolCalls` |
| `stop_sequence` | `frStop` |
| `refusal` 等 | `frContentFilter` 或 `frUnknown`（钉一种） |
| 本地 Cancel | `frCancelled` |

---

## 5. usage 映射

Anthropic 常为 **非 inclusive 的 input 分解**（与 opencode 文档一致）：

| wire | TTokenUsage |
|------|-------------|
| `input_tokens` | **NonCachedInputTokens**（Messages 文档：非缓存计数） |
| `cache_read_input_tokens` | CacheReadInputTokens |
| `cache_creation_input_tokens` | CacheWriteInputTokens |
| `output_tokens` | OutputTokens（含 thinking 时不拆；ReasoningTokens 恒 0，不臆造） |
| Inclusive `InputTokens` | `input_tokens + cache_read + cache_write`（缺省当 0） |
| 流式 | `message_start.message.usage` 与 `message_delta.usage` **右偏合并**（opencode mergeUsage） |

实现：`MapAnthropicUsage` + `MergeAnthropicUsage`。**不得**为凑等式伪造 cache 字段。

---

## 6. HTTP 错误

同 openai 附录分层；401/429 映射一致。  
body `type:error` 尽力解析 message → ELLMError。

---

## 7. 与 openai_compat 的差异（实现检查单）

| | openai_compat | anthropic_messages |
|--|---------------|-------------------|
| system | messages 内 role=system | 顶层 `system` |
| tool 结果 role | role=tool | user 内 tool_result 块 |
| 流 | chat SSE choices.delta | event stream content_block_* |
| max_tokens | 可选 | **必填** |

---

## 8. 测试要点

- system 抽离正确  
- tool_result 轮次角色正确  
- input_json_delta 多帧拼接  
- stop_reason=tool_use → frToolCalls  
- usage 含 cache 字段时不丢  
