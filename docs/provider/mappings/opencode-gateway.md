# 映射附录：opencodeGateway888 兼容网关 → protocol

> 适配器 id：复用 `openai_compat` 换址实例（`BuildCompatProvider`），不新开适配器实现。
> 域模型：[../../protocol/CONTRACT.md](../../protocol/CONTRACT.md)
> 门面：[../CONTRACT.md](../CONTRACT.md)
> 登记：[../../plans/vendor-protocols.md](../../plans/vendor-protocols.md)
> 对照：网关 `gateway/internal/handler/lane.go` / `freecamo.go` / `opencodehdr/headers.go` /
> `regionblock.go`；opencode `packages/llm/src/protocols/openai-chat.ts` /
> `packages/opencode/src/session/llm/request.ts`。
> 网关为 sibling 参照实现，不是编译依赖，不 `uses` 其代码。

**范围：** code888 作为接入客户端经网关兼容通道访问上游。code888 发干净标准
chat 形状，伪装与改写由网关完成。直连上游指纹门不是本附录目标。

**立场（冻结）：** 诚实兼容客户端。code888 不伪造 `opencode/` UA 前缀，不伪造
`ses_` / `msg_` 形状，走网关 compat lane。工具执行留在 code888 本地，上游恒为
标准清单可接受。

---

## 1. 请求：protocol → wire（经网关）

出站仍走 `openai_compat` 同一实现换址（`BuildCompatProvider(BaseURL, Model)`，
BaseURL 指向网关地址）。线形状与 [openai-compat.md](./openai-compat.md) §1 一致，
本节只列网关兼容通道下的约束增量。

### 1.1 顶层（增量约束）

| wire 字段 | 网关兼容要求 |
|-----------|--------------|
| `model` | 网关允许名单内的别名（`-free` 透传；死 id 由网关侧接替映射处理，客户端不硬编码对照表） |
| `stream` | `true`（网关强制上游流式后聚合回填；下游非流由网关回填） |
| `tools` | 非空才发送（空数组不上送；沿用 openai-compat 同规则） |
| `tool_choice` | 缺省 `auto`；非 `auto` 在网关侧可能归一或拒绝，客户端保持缺省 |
| `max_tokens` | 使用网关缺省附近的值；`max` 语义走 compat 可能被门，客户端不发 `max` |
| `system` | 首条单 system（合并去重；与 openai-compat 同口径） |
| 禁止 | 顶层不加 `sessionID` / `agent` / `metadata` / `response_format` / `providerOptions`；`http.body` overlay 不得覆盖协议字段 |

### 1.2 身份头（诚实）

| 头 | code888 行为 |
|----|--------------|
| `User-Agent` | 表明 code888 身份，不伪造 `opencode/` 前缀 |
| `Authorization` | 网关要求的凭证（内存注入，不落盘；见门面 §6 不变量 4） |
| 会话稳定键 | 使用 code888 自有会话 ID，保证同一会话请求落在同一通道；不伪造 `ses_` / `msg_` |
| 冲突头 | 不发送网关 direct 判定的一票否决头（`X-Grok-Conv-Id` / `session-id` / `thread-id` / `X-Claude-Code-Session-Id` 类） |

网关侧 `lane.go` 据 UA + 工具非空 + 冲突头判定 direct / compat。code888 按上表
发送即落 compat 改写通道：上游恒为标准清单 + 包络补齐 + 方言回译由网关完成。

### 1.3 工具语义边界

- 自定义工具上游不可见（compat REPLACE 语义）。code888 自定义能力经本地执行
  兑现，不指望上游透传。
- 工具流拼装仍在适配器内完成（门面 §1.3 第 2 条）；runtime 不拼 JSON。
- `PermissionClass` / `SideEffect` 不上送（沿用 openai-compat §1.3）。

---

## 2. 非流式响应 → StreamDelta 序列

与 [openai-compat.md](./openai-compat.md) §2 同形（网关回填后仍为标准 chat 非流包）。
`reasoning_content` → `thinking_delta`；`content` → `text_delta`；`tool_calls[i]` →
`tool_use_start` / `tool_use_delta` / `tool_use_end`；最后 `message_end` 带
FinishReason + Usage。

## 3. 流式 SSE → StreamDelta

与 [openai-compat.md](./openai-compat.md) §3 同形。`data: {json}` / `data: [DONE]`；
`choices.delta.content` / `reasoning_content` / `tool_calls[]` 按 index 桶拼装；
`finish_reason` 记 pending，`[DONE]` 后冲刷工具桶再 `message_end`。

---

## 4. finish_reason 映射

与 [openai-compat.md](./openai-compat.md) §4 同表（`stop` / `length` / `tool_calls` /
`content_filter` / 旧 `function_call` / 缺省 `frUnknown`；本地 Cancel 为
`frCancelled`）。

---

## 5. usage 映射

与 [openai-compat.md](./openai-compat.md) §5 同表（`MapOpenAIUsage` 共用；缺
breakdown 不臆造；流式尾包 usage 写入最终 `message_end`）。

---

## 6. HTTP 错误 → ELLMError（网关增量）

| 网关/上游信号 | Code | 客户端动作 |
|---------------|------|------------|
| 网关指纹门透传 `403 FreeTierError` | `lecTransport` + `[gateway:rotate-egress]` 后缀（原文透传） | 出口轮换信号：fallback 链按可重试语义自动切下一家（T-PR4b 名单链），不冷却整 IP；孤立单次不判死 |
| `429` 限流（含 `Retry-After`） | `lecRateLimited` + `RetryAfterMs` | 同 IP 等待再试；**不 sleep**（沿用门面语义） |
| `400` / `401` | 按现有映射（`lecOther` / `lecUnauthorized`） | 透传不换 IP；`401` 走 B8 单次刷新（配了 key env 名才触发） |
| `403` 非指纹体 | `lecOther`（原文透传） | 终结，不切换（与旧语义一致） |
| `5xx` / 传输错 | `lecTransport` / `lecOther` | 按现有重试预算执行 |
| 流/体中 `error` 对象 | raise `lecProtocolMalformed` | 沿用 openai-compat §6 |

分类依据：网关 `classify.go` 把 `FreeUsageLimitError`（日级）与 `RateLimitError`
（瞬时）分型，`400/401` 透传不换 IP。客户端映射保持同构，不自创第四类。
代码落点：`src/code888.provider.gateway.pas`（R-series T-PR6 纯函数
`ClassifyGatewayError`/`GatewayIsFreeTier` + Q-series Q-T1
`GatewayVerdictToRetryable`/`GatewayRotateHint`，无传输无 sleep）+
`src/code888.provider.pas` `MapHttpStatusToLLMError` 403 分支承接（B8 判定 → FreeTier → 通用映射；
经 `RaiseStatusError` 单源，三家整包同调）；换出口 IP 执行书面 defer（无出口管理面），
备用复用 T-PR4b 名单链见 §7 注记。
FreeTier 关键词集：`freetier`/`free_tier`/`freeusage`/`free_usage`/`freecamo`
（大小写不敏感，仅 403 生效）；429 verdict 附 `RetryAfterMs` 透传（`<0` = 无）。

---

## 7. 配置蓝图

| 层 | 内容 |
|----|------|
| 地址 | 网关基址可覆盖（`SetBaseURL`）；zen 直连为备用基址；同一 `TLLMProvider` 接口切换 |
| 模型 | 只引用网关允许名单别名；默认装配经 `ConfiguredProviderName`，不硬编码对照表 |
| 请求 | 标准 chat 形状；工具非空条件发送；系统合并去重；推理回显保留 |
| 传输 | 流式优先；超时 30 秒级；取消即时传导；唯一管道 core.http |
| 密钥 | 内存注入；来源 config / env；不持久化 |
| 可观测 | 记录模型别名解析结果、通道选择、错误分类；网关不可用时回退本地模型或另一基址 |
| 回退 | 复用 T-PR4b 名单链切下一家，不另建出口管理面/备用基址自动切换（GW-T5 调度表：rotate→切下一家不冷却整 IP；wait→同 IP honor hint；budget→烧预算；passthrough→透传不切；hint 旁挂 `;gateway=` 值对象，执行仍沿名单链） |

---

## 8. 不做的事

- 不复刻标准工具清单生成器与方言回译（网关职责；复制即双源漂移）。
- 不新开适配器实现（复用 `openai_compat` 换址；见门面 §6.1 泛接入点）。
- 不引入第二 HTTP 栈 / 厂商 SDK（D18）。
- 不把网关头与模型别名写死在业务代码（走配置与环境注入）。
- 公网探针不进 CI（门测走脚本化传输；live 探针手工运行）。

---

## 9. 测试要点（gate）

- 出站 JSON 含 `stream:true` + `stream_options.include_usage` + tools 非空省略规则（脚本化传输断言）。
- 头门测（`tests/provider/test_provider.lpr` `TestGatewayHeaders`）：诚实 UA、无一票否决头、会话稳定键存在。
- 错误门测（`TestGatewayClassify`：`FreeTierError` 触发轮换、`RateLimit` 同 IP 等待 + hint 透传、`400/401` 透传、其余进预算）。
- 回退门测：网关不可用时切备用基址或本地模型（复用 T-PR4b 名单链，见 §7 注记）。
