# 映射附录：OpenAI Responses → protocol

> 适配器 id：`openai_responses`（D28 后补，2026-09-08 落地）
> 域模型：[../../protocol/CONTRACT.md](../../protocol/CONTRACT.md)
> 门面：[../CONTRACT.md](../CONTRACT.md)
> 对照：codex `codex-rs/core/src/client.rs`（`api.path = "responses"` 原生端点）；
> opencode `packages/core/src/github-copilot/responses/openai-responses-language-model.ts`
>（zod 事件分派）；grok-build 无 Responses/增量文本流先例（N/A，见 §3）。

**范围：** `POST /v1/responses`（`stream:true` 仅流式上送，非流省略）。
**禁止**把 Responses 假装成 chat/completions 糊弄（D28）：input/output
项形态、事件名、usage 键名均按 Responses 线格式，不复用 chat 字段。

**R3c（2026-09-10）：** 出站 JSON 装配委托 core `EncodeResponsesRequest`
单一真相源（域模型经 `code888.provider.reqmapping` 译为 core 请求记录；
`stop`/penalties 旧出站误发，本轮起不上送；system 改走顶层 `instructions`）。

---

## 1. 请求：protocol → wire

### 1.1 顶层

| wire | 来源 |
|------|------|
| `model` | Options.Model（实例默认经 `SetModel`） |
| `stream` | 流式路径 `true`；非流省略（core 全家 true-only，服务端缺省即非流） |
| `temperature` | Options；unset 省略 |
| `max_output_tokens` | Options.MaxTokens；`>0` 才上送（注意键名非 `max_tokens`） |
| `top_p` / `seed` | Options；unset 省略（`stop`/penalties 系 chat 专用线位，R3c 起不上送） |
| `instructions` | system 文本合并（core 去重拼接；input 内不再重复 system 项） |
| `tool_choice` | `TToolChoice`：auto/none/required 字面；named→`{type:function,name}`；**unset 省略** |
| `input` | protocol 轮次 → 输入项数组（见下） |
| `tools` | TToolSpec → `{type:function,name,description?,parameters}` |

**Header（适配器私有）：** `Authorization: Bearer` + `Content-Type: application/json`。

### 1.2 input 轮次

| protocol 序列 | wire 输入项 |
|---------------|-------------|
| system 文本 | 顶层 `instructions`（R3c；空文本跳过，input 内无 system 项） |
| user 文本 | `{role:user, content:"text"}` 字符串速记（与单 `input_text` 等义；空文本跳过） |
| user 含可编码图 | 保序多模态：文本→`input_text`，图片→`input_image{image_url: data URI 全串}` |
| assistant 文本 | `{role:assistant, content:[{type:output_text,text}]}`（多段按换行合并；thinking 不回喂，Responses 无 reasoning 输入位） |
| assistant pkToolUse | `{type:function_call, call_id, name, arguments}`（空参→`{}`） |
| mrTool pkToolResult | `{type:function_call_output, call_id, output}`（逐 result 一项） |

### 1.3 tools 声明

| TToolSpec | wire |
|-----------|------|
| Name | `name` |
| Description | `description`（空省略） |
| Input | `parameters`（空→`{}` 原样透传 schema） |

## 2. 响应：wire → StreamDelta

### 2.1 非流式 `response.output[]`

| output 项 | deltas |
|-----------|--------|
| `{type:message, content:[{type:output_text,text}]}` | `sdkTextDelta`（空文本跳过） |
| `{type:message, content:[{type:refusal,refusal}]}` | `sdkTextDelta`（拒答文本不断流） |
| `{type:function_call, call_id, name, arguments}` | start +（非空参）delta + end（`ToolInput` 缺参→`{}`） |
| 终态 | `sdkMessageEnd`（有工具→`frToolCalls` 否则 `frStop`）+ usage（见 §2.3） |
| 顶层 `error` | `sdkError`（`responses_error`，字符串/对象双形态） |

### 2.2 流式 SSE（`event:` 忽略，按 `data.type` 分派，与 core 解码器同词表）

| 事件 | deltas |
|------|--------|
| `response.output_text.delta{delta}` | `sdkTextDelta`（空跳过） |
| `response.reasoning_summary_text.delta{delta}` | `sdkThinkingDelta`（空跳过） |
| `response.output_item.added{item:function_call}` | `sdkToolUseStart`（`ToolId`=call_id，无则 item id） |
| `response.function_call_arguments.delta{item_id,delta}` | 累积 + `sdkToolUseDelta`（首帧前补 start） |
| `response.output_item.done{item:function_call}` | 未累积过的 arguments 补 delta + `sdkToolUseEnd`（`ToolInput`）；无前序 added/delta 时先补 start（start/end 配对不变量） |
| `response.completed{response.usage}` | usage 回填 + `sdkMessageEnd`（有工具→`frToolCalls` 否则 `frStop`） |
| `response.incomplete` | `sdkMessageEnd`（`frLength`） |
| `response.failed{response.error}` / `response.error{error}` | `sdkError`（`responses_error`，`Done`） |
| 其余（含 `response.created`） | 忽略 |
| 坏 JSON 帧 | `sdkError` + 流中止 |
| EOF 未见终态 | 合成 `sdkMessageEnd`（`frUnknown`，截断诚实呈现） |

### 2.3 usage

`response.usage`：`input_tokens/output_tokens/total_tokens` 直取；
`total=0` → in+out 求和；明细 `input_token_details.cached_tokens` /
`output_token_details.reasoning_tokens` guarded 回填（缺失保持 0，
不对 breakdown 臆造，与 chat 适配同纪律）。碎片经 Builder 累积（P8）。

## 3. 三仓对照结论

| 仓 | 实证 | 借鉴 / 拒绝 |
|----|------|-------------|
| codex | `codex-rs/core/src/client.rs:1374` 等 `api.path = "responses"`：原生 Responses 端点 + 流式 | 借端点形态（`/v1/responses` + `stream`）；拒其 SDK 机制（本仓无 OAuth/组织面，D28 自写适配） |
| opencode | `openai-responses-language-model.ts:1365-1640`：zod 按 `type` 分派 `output_text.delta/output_item.done/completed/incomplete/function_call_arguments.delta/added`；usage 取 input/output/cached/reasoning 明细 | 借事件词表与分派形状（含 reasoning 明细事件存在性）；拒 zod 运行时校验（本仓 core.json 显式取字段 + 缺失跳过） |
| grok-build | `crates/` 内无 Responses 端点与增量文本流先例（仅遥测 SSE） | N/A，如实记录无借用 |

装配：`CODE888_PROVIDER=openai_responses` 显式 opt-in（复用 openai key 系
env，无新密钥面）；活流 OpenSSE 直通已落地（单引擎 `TResponsesStreamMapper` +
泵 `TResponsesLSSECompletion`，对齐 chat K63 / anthropic K64；等价门测
`Responses live buffered equivalence` + 活性 `Responses live incremental
chunking`）。有意未移植：K70 有界自动重试（本 provider 无重试预算面，
OpenSSE 发起失败直接 transport 错）；K69 中断探测与 K74 Retry-After
提示随传输装饰器免费获得，与另两适配器同语义。
