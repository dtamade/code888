# provider CONTRACT.md

> code888/provider — 大模型**语义出站门面**  
> **D18 / D22 / D28**；传输 **nextpas.core.http**  
> 域类型 **只**来自 protocol；映射附录：[`mappings/`](./mappings/)

---

## 1. 职责

### 1.1 定位

`TLLMProvider` = 对大模型的唯一语义通讯门面。  

**是：** 线协议适配、SSE 解析、**StreamDelta** 上送、Registry、模型列表、密钥内存注入、
重试纯函数（状态分类/退避/钳帽/延迟；执行循环在适配器/transport）。
**不是：** HttpClient 产品、session、工具执行、权限、UI。

**收敛（provider-stabilize）：** 注册表 + 重试纯函数留本单元（`src/code888.provider.pas`
内 `GRegistry` 数组增/覆/查 + `LLMStatusIsRetryable/LLMRetryBackoffMs/LLMClampRetryHintMs/LLMStreamRetryDelayMs`），
**不拆** `provider.registry` / `provider.retry` 新单元；单入口语义不变（§2.3）。

### 1.2 与 protocol

| 方向 | 类型 |
|------|------|
| 入站 | `array of TMessage`、`array of TToolSpec`、`TCompletionOptions` |
| 出站 | `ILLMCompletion` → 多次 `TStreamDelta` |
| 传输字节（适配器私有） | **`nextpas.core.io.IStream`** / `IReader`（如 `BytesStream`）；**禁止** `Classes.TStream` |
| 禁止 | 公开未解析 body 当协议；平行 TLLMMessage 权威；**任何 FPC RTL 流类型** |

### 1.3 适配器义务（充分）

1. 遵守对应 **mappings/** 附录（openai_compat / anthropic_messages）。  
2. **工具流拼装**在适配器内完成（index 桶 → start/delta/end）；runtime 不拼 JSON。  
3. `message_end` 尽量携带 **FinishReason**；有 usage 则 **HasUsage=true** 并填 `TTokenUsage`。  
   **R927**：审核/内容过滤必须映射 `frContentFilter`——OpenAI `content_filter`、
   Responses `incomplete_details.reason=content_filter`、Anthropic `refusal`、
   Gemini safety 系；不得映射 `frLength`/`frStop`。Responses `refusal.delta`
   只作终态信号、不上送正文；`incomplete_details.reason=max_output_tokens`
   仍映射 `frLength`。**R929**：输出上限截断必须映射 `frLength`——OpenAI
   `length`、Anthropic `max_tokens`、Gemini `MAX_TOKENS`；runtime 据此对
   text-only 截断具名失败，适配器不得改写成 `frStop`/`frUnknown` 掩盖。
4. Fake/Replay 与真适配器 **同一** ILLMCompletion 形状。  
5. 仅 `uses` core.http + core.json；无 SDK。

---

## 2. 公开 API

### 2.1 Options

```pascal
type TCompletionOptions = record
  Model            : string;
  Temperature      : Double;           // CTempUnset=不上送
  MaxTokens        : Integer;          // 0=默认；Anthropic 路径适配器可强制默认值
  ToolChoice       : TToolChoice;      // tckUnset=不上送
  TopP             : Double;           // CTopPUnset=不上送
  Stop             : TStopSequences;   // 空=不上送；OA→stop[]；Anthropic→stop_sequences[]
  Seed             : Int64;            // CSeedUnset=不上送
  FrequencyPenalty : Double;           // CPenaltyUnset=不上送
  PresencePenalty  : Double;           // CPenaltyUnset=不上送
  TopK             : Integer;          // 0=不上送（Anthropic top_k）
end;

const
  CTempUnset    = -1.0;
  CTopPUnset    = -1.0;
  CPenaltyUnset = -999.0;
  CSeedUnset    = Low(Int64);  // 极大负数，避免与非负 seed 冲突
```

- 哨兵不上送由编码器保证：`TemperatureIsSet/TopPIsSet/PenaltyIsSet/SeedIsSet/ToolChoiceIsSet`
  + `Length(Stop)=0`/`TopK=0` 即省略字段，勿臆造 `0`/`auto`。
- `DefaultCompletionOptions` = 全缺省（`Model=''` + 哨兵/`0`/空分量）；
  `CompletionOptionsIsDefault=True` 即与两参等效路径。

### 2.2 ILLMCompletion

```pascal
type ILLMCompletion = interface
  function  NextDelta(out Delta: TStreamDelta): Boolean;
  procedure Cancel;
end;
```

- `NextDelta=False`：正常耗尽（已发 message_end 或等价）。  
- Cancel：协作取消；随后 error 或 message_end(frCancelled)。  
- **D4 活流取消传导**：活流泵 `Cancel` 经传输缝 `ISSECancel` 探测面放行在飞
  `RoundTrip`（桥取消令牌；`TSSEErrorReader.CancelSSE` 委托桥 `CancelTransport`），
  feeder/桥计数回基线零滞留；无面（canned/fake 直通 reader）仅置完成侧旗，零回归。  
- **禁止**把 raw body 当作本接口。  
- 适配器内部若需缓冲 HTTP body：用 **`nextpas.core.io.IStream`**（`BytesStream` / `ReadAll` 等），**禁止** `Classes.TStream` / `TStringStream`。

### 2.2b 推送缝冻结（K70，2026-09-27；N7 收敛 2026-09-30）

> 缝接口（`src/code888.provider.pas:113-135`）：`ILLMDeltaSink.OnDelta/OnStreamEnd` +
> `ILLMPumpSubmit.Submit` + `ILLMCompletionPush.StartPush` + `StartPushCompletion`。
> 冻结语义：`StartPush` 注册后立即返回（False = 无推送能力，调用方回退拉模型）；
> 推送与拉互斥（`StartPush` 后不得再调 `NextDelta`，`FPushed` 闩住二次 `StartPush`）；
> `OnStreamEnd` 恰一次（正常尾/取消/传输错都算，`AErr` 非空即错误收尾，活性契约）；
> 推送线程非 turn 执行线程，二者不得互等；有界背压（累积有上限，让出优先于堆积）。
> 预取消的完成拒绝 `StartPush`（False；D4 `push pre-cancel refuses` 钉住），
> 调用方回退拉路径仍得 `message_end(frCancelled)`。
> 跟随只读（M14 R2）：置过 `sessionIds` 过滤的连接为跟随者，`turn/run/cancel` 与
> `session/bind/unbind` 一律 `-32602` 只读拒绝，不触 runtime（`agent.pas` 会话域前置，
> `test_http follow` 锁定：不存在的 sessionId 亦先报只读而非 unknown session）。

### 2.3 TLLMProvider

```pascal
type TLLMProvider = interface
  procedure SetAPIKey(const Key: string);
  procedure SetBaseURL(const URL: string);
  function APIKey: string;  // S25：env 注入后主线程可读回验证
  procedure SetKeyEnvName(const AName: string);  // B8：401 刷新来源 env 名
  function RefreshAPIKey: Boolean;  // B8：重读 env，值变换 key 返 True，否则 False
  { 两参旧调用保留一轮，仅 deprecated 转发（经 DefaultCompletionOptions 到三参主路）；
    实现侧实例默认经 Set* 生效；新代码一律走 ProviderChatCompletion 三参主路 }
  function ChatCompletion(
    const Messages: array of TMessage;
    const Tools: array of TToolSpec
  ): ILLMCompletion; deprecated
    'two-param retained one round; forwards via DefaultCompletionOptions to ProviderChatCompletion';
  function GetModels: specialize TArray<TLLMModel>;
end;

type TLLMModel = record
  Id, DisplayName: string
end;

{ 单入口主路：三参唯一主路；两参仅接口 deprecated 方法（经 DefaultCompletionOptions）。
  sunset 后两参移除，新代码一律三参；Options=Default 与两参等效。
  分发：支持 ILLMProviderOpts 走 ChatCompletionOpts，否则 Default 等效回落两参形
  一轮直通（保 compact 摘要等无选项调用回兼容），非 Default 分量一律 Err
 （ELLMError lecOther，fail-closed，杜绝静默丢选项；旧实现经 WrapLegacyProvider
  显式包装，无探测回落；REMOVAL_IN next-round）。nil Provider 抛 EInvalidArgument。
  本单元无第二 ProviderChatCompletion 重载。 }
function ProviderChatCompletion(const Provider: TLLMProvider;
  const Messages: array of TMessage; const Tools: array of TToolSpec;
  const Options: TCompletionOptions): ILLMCompletion;

{ 具选项能力面（三真适配器实现；单入口经显式 `as` 取本面） +
  旧两参显式包装 TLegacyProviderOptsAdapter / WrapLegacyProvider（nil 即 nil；
  Default 转两参形，非 Default 即 Err；REMOVAL_IN next-round）。 }
```

**T-23 模型/强度选择面（`ILLMSelection`，GUID `{A7C88801-0D22-4F18-9B03-C0DE888F0004}`）**：

```pascal
type ILLMSelection = interface
  procedure SetModel(const AModel: string);
  function GetModel: string;
  procedure SetReasoningEffort(const AEffort: string);
  function GetReasoningEffort: string;
end;
```

`TCompatAdapterBase`（openai/anthropic/responses/gemini/grok 共用基类）、`TLegacyProviderOptsAdapter`
与 `TChainLLMProvider` 实现本面；`ApplyProviderSelection(Provider, Model, Effort)` 经
`QueryInterface` 探测后下发（不支持的 provider 返回 False，不抛）。实例级 `Model` 与
`ReasoningEffort` 并入 `EffectiveOptions` 终值——出站单入口
`BuildOpenAIChatRequestJSONCore` / `BuildResponsesRequestJSON` 读取该终值，避免两处写 model。
Wire 映射：OpenAI chat → `reasoning_effort`；OpenAI Responses → `reasoning.effort`；Anthropic
无对应字段（选项保留、不上送）；chain 在 `ChatCompletionOpts` 中优先显式 options，其次链选择。
`SetReasoningEffort('')` 清空即回 provider 缺省（与配置键 `provider.effort=""` 同义）；
`SetModel('')` 回落装配基线模型（环境/版本缺省，即 `/model default` 的语义锚点）。

**有效族与漂移自愈**：模型名校验的族 = **本次实际装配的 provider 族**
（`ConfiguredProviderName`，配置/env 判定），会话 meta 记录只代表上次运行。
装配族漂移（如 env 从 fake 切到 openai_compat）时，旧族 meta 模型在新族下不成立：
绑定期清该层选择并回落新族缺省，状态条以 `model reset (provider=…)` 告知（B193
warn-and-adopt，不阻绑）；`--model`/`/model`/配置文件给出的显式值仍 fail-fast
（带 `choices:` 清单），不跨族下发。`effort` 与族无关，仅在 meta 值非法时同样自愈。

### 2.4 Registry

```pascal
procedure RegisterProvider(const Name: string; const Provider: TLLMProvider);
function  ResolveProvider(const Name: string): TLLMProvider;  // 未注册→明确失败
function  ProviderRegistered(const Name: string): Boolean;
procedure ClearProviderRegistry;
```

- 归属收敛：注册表留本单元（`GRegistry` 数组增/覆/查），**不拆** `provider.registry`
  新单元；同名 **overwrite**，未知 Resolve **raise**（非 nil 崩）。

### 2.5 重试纯函数归属

- `LLMStatusIsRetryable`（429 + 5xx 可重试，501/505/525/526/408 例外表 provider 侧先拦截终结，其余 4xx 终结；401 走 B8 单次刷新，
  不进此预算）：委托 core `HttpStatusIsRetryable` 单源，越界值恒终结。
- `LLMBackoffCoreMs`（R-series T-PR1 退避数学**单源**：`ABaseMs·2^(AAttempt-1)` 指数 +
  确定性 hash 抖动 ±10%，同输入同输出可复现；`ACapMs≤0` 不限上溢饱和）+
  `LLMRetryBackoffMs`（快帽层薄转发，帽 `CODE888_LLM_RETRY_CAP_MS=10s` 不动）+
  `LLMClampRetryHintMs`（委托 core `ClampHintMs`，帽单源 `CODE888_LLM_RETRY_CAP_MS`；
  `<0` 无提示原样通过）+ `LLMStreamRetryDelayMs`（提示 `≥0` 优先并同帽收敛，
  否则回退退避）。
- **层级帽语义**（三层各守其位，数值冻结）：头前快帽 10s（本单元 `kLLMRetryCapMs`）
  ≤ turn 外帽 30s（`TRuntimeRetry` 缺省 `FMaxDelayMs`）≤ 总预算 120s
  （core `TRetryPolicy.Default.MaxTotalRetryMs`）；`inner≤outer≤total` 由
  `TestBackoffTierCaps` 门测钉死，任一违反即红。
- `TryRefreshAPIKey`（B8 原语）+ `MapHttpStatusToLLMError`（401/429/400-overflow/
  403-FreeTier 轮换/5xx 映射，`RetryAfterMs` 诚实上送，**不 sleep**）：留本单元，**不拆**
  `provider.retry` 新单元；执行循环（等待/重发）在适配器/transport。
- `BudgetTotalAttempts`（Q-series Q-T4 预算尝试数**单源**：流式 `(A+1)×(R+1)` 缺省 9，
  非流式 `R+1` 缺省 3；负值钳 0）+ `HedgeMaxTotalMs`（Q-T3，`<=0`→0 关闭否则 30000 冻结，
  装配侧 `code888.provider.assemble` 调用）+ `SampledWaitFires`/`SampledWaitHook`
 （Q-T3，首等待即时 + 每 `kThrottleWaitSampleN=16` 汇总，`code888.provider.assemble` 内闭环）
  + `RateHeadersToPairs`/`RateHeaderIsDetail`（Q-T3，`TLLMHttpResponse.Headers` →
  `name=value` 数组单源，供 `TRuntimeRetry.AppendRetryEventDetail` 的 `rl_*` 载荷；
  request 侧贯通记后继 Q-T5b）。
- `DialBudgetFor`（GW-T4 拨号预算**单源**：`TDialBudget{ConnectTimeoutMs,TimeoutMs,SSETimeoutMs}`
  初值 10000/30000/600000 全同现行常量，名仅归一不分档；`DefaultLLMTransport` 唯一消费；
  三 timer：Timeout=整包总窗/SSETimeout=SSE 长读窗/ConnectTimeout=H1 连接窗）。
- `BridgeGateway*`（GW-T5 网关感知 hint**单源**：`transport_error[:ms][;gateway=rotate-egress|wait-retry]`
  旁挂，缺席容忍旧串照读；调度表 rotate→切下一家/wait→同 IP honor/budget→烧预算/passthrough→透传不切；
  执行仍沿名单链，行为零变）。
- `TGatewayStats`（GW-T6 本地遥测**单源**：verdict×4 + switch/wait/hedge + estimate 偏差，
  内存有界无 IO/无 OTel/无外发；cluster 四钩经既有 `FCRetry` 事件落轨）+
  `GatewayBreakerShouldOpen`（最小熔断谓词，默认阈值 0 关闭 fail-open，半开单探针 frozen）。
- 预算双维（GW-O1 后半书面）：次数沿 `BudgetTotalAttempts` + 时间沿 hedge 30000 +
  快 10s/外 30s/总 120s（`Budget{attempts,time}` 书面）。

---

## 3. 通信（D18）

- 唯一管道 core.http；SSE **读** body，自写解析  
- runtime/session/cli/tui **禁止** uses core.http  
- portable：Message/Delta/Options；local：IHttpClient、ILLMCompletion  

---

## 4. 错误

```pascal
type TLLMErrorCode = (
  lecUnauthorized, lecRateLimited, lecContextOverflow,
  lecProtocolMalformed, lecCancelled, lecTransport, lecOther
);
// ELLMError: Code + Message；可包装 EHttpError
```

映射细则见各 mappings 附录。

**Q-T1 FreeTier 轮换信号（2026-10-05）**：403 且 body 命中 FreeTier 指纹集
（`freetier`/`free_tier`/`freeusage`/`free_usage`/`freecamo`，大小写不敏感，
`GatewayIsFreeTier` 单源）→ `lecTransport` + `[gateway:rotate-egress]` 后缀
（原文透传，不丢指纹）；401 仍走 B8 前置（判定序：B8 → FreeTier → Gemini/Grok → 通用映射；Gemini SAFETY 等 finish/block 词表由解码点经 ClassifyGeminiError 消费，Grok should_retry 否决由 LLMGrokStatusRetryable 在重试谓词消费）；
403 非指纹体仍 `lecOther` 终结；函数载体 `GatewayVerdictToRetryable`
（rotate/wait 可重试）。fallback 链按既有可重试语义自动切下一家。
- 估算=压缩规划启发 bytes/4 + image 不计（`EstimateMessageTokens`）。
- 计费=turn 扣减 `WeightedTokens`。
- 二者不互算。

**B8 401 认证刷新（2026-09-05）**：首见 401 且 `SetKeyEnvName` 配了来源
→ `RefreshAPIKey` 重读 env，值变则换 key、重建请求立即重试**一次**
（无退避、不占 K70 429/5xx 预算；流/整包两径 openai/anthropic 四位点同构）；
未轮换 → 终态 `lecUnauthorized` 点名 key env（如 `CODE888_OPENAI_API_KEY`）。
三仓：codex 单次刷新后重试之形（OAuth 机制拒收，本仓无 OAuth 面）/
grok 重解凭证之 env 重读义 / opencode 具名错误之终态诚实。fake/replay 恒 False。

---

## 5. 桩与真供应商

| 名 | 说明 |
|----|------|
| fake / replay | D22；产出完备 StreamDelta |
| openai_compat | D28；附录 [mappings/openai-compat.md](./mappings/openai-compat.md) |
| anthropic_messages | D28；附录 [mappings/anthropic-messages.md](./mappings/anthropic-messages.md) |
| openai_responses | D28 后补（2026-09-08 落地）：附录 [mappings/openai-responses.md](./mappings/openai-responses.md)；装配经 `CODE888_PROVIDER=openai_responses` 显式 opt-in（复用 openai key 系 env）；无厂商 SDK |
| opencodeGateway888 兼容网关 | 复用 `openai_compat` 换址实例（`BuildCompatProvider`，不新开实现）：附录 [mappings/opencode-gateway.md](./mappings/opencode-gateway.md)；诚实兼容客户端（不伪造 UA / 会话 ID 形状，走网关 compat 通道） |
| grok | 走 `openai_compat` 薄继承换址实例（`BuildCompatProvider`，不新开实现；R7） |

**B186 命名装配（2026-09-10）**：`ResolveNamedProvider(name)`（`code888.provider.assemble`）——`--provider` 显式选择单源。`fake`/`replay` 零密钥直装；`anthropic`（含别名 `anthropic_messages`/`claude`）、`openai`/`openai_compat`、`openai_responses` 走 `TryAssembleAnthropic`/`TryAssembleOpenAI`；未知名/缺 key → `EInvalidArgument`（点名 known 表/缺失 env）。**B194 默认装配单源（2026-09-10）**：`ResolveConfiguredProvider` 即 `ResolveNamedProvider(ConfiguredProviderName)` 直装（B193 并列谓词合一；改优先级只改判定一处；逐腿等价由 `TestConfiguredProvider` 三腿 + `TestConfiguredProviderName` 五腿共钉，变异改回落名两侧同红已证共命）。**B188 规范名（2026-09-10）**：`CanonicalProviderName`（大小写归一 + 别名折叠，纯函数）——cli 漂移对比与装配内别名判定共用单源。**B193 配置名与 resume 对比（2026-09-10）**：`ConfiguredProviderName`（默认装配唯一判定点：claude key → `anthropic`、openai key → `openai_compat`（`CODE888_PROVIDER=openai_responses` opt-in）、皆无 → `fake`；不构造实例）+ `CompareResumeProvider`（未记录恒一致；漂移 False + `session provider=X; current config provider=Y; using current (provider migrated)` note，执行上下文 note 同形）——TUI `NewBound` 记录/漂移告知单源。**B198 R1 值词汇桥（2026-09-10）**：`code888.provider.coremapping`（core 解码输出 → code888 fold 输入的终端 shaping 三件：finish 按名映射 `frNone→frUnknown`、usage `HasUsage:=Known` 未知腿落零 Total 取顶层两腿和（breakdown 子集不另加，防双计）、NonCached 按 `Input−CacheRead` 推导（旧 MapOpenAIUsage 同口径）、错误码 14 值全表有损腿显式钉住；永不 `Ord()` 直转，两边同名枚举序不同）。**R3 openai 非流委托（2026-09-10）**：`ParseOpenAINonStream` 成功体走 core `DecodeOpenAIResponse` + 桥（`CoreDecodeOpenAINonStream`；error 信封/解析失败形不变，违例转短 Err fail-closed）：stop+tools 收敛 `frToolCalls`、`reasoning` 键透出 thinking、缺 finish 不再读 stop；上游 total verbatim 舍去（core `TTokenUsage` 无 total 位，后续反哺候选）。**R3a anthropic 非流委托（2026-09-10）**：`ParseAnthropicNonStream` 成功体走 core `DecodeAnthropicResponse` + 桥（`CoreDecodeAnthropicNonStream`；缺 content/坏块/错信封转短 Err fail-closed，不再空帧 True）：缺 stop_reason 不再读 stop、`refusal` 进 contentfilter；用量沿 opencode 家系口径（input 腿即非缓存、Input 三腿和，`TestAnthropicUsageCacheFields` 75/85 原样钉住；缺 usage 键即无用量）。**R3b responses 非流委托（2026-09-10）**：`ParseResponsesNonStream` 成功体走 core `DecodeResponsesResponse` + 桥（`CoreDecodeResponsesNonStream`；error 信封形不变，违例转短 Err fail-closed）：`incomplete` 进 length（旧误读 stop，B197 已证伪）、`refusal` 按 core 口径舍去、reasoning 摘要透出 thinking、工具序号改工具序；用量明细由桥按厂商单数键覆盖（core `FillUsageResponses` 误读复数键，已记反哺队列，修好后覆盖恒等）。**P2-110 非法响应文面单源（2026-10-12）**：`ProviderInvalidResponseText` + 叶常量 `kProviderInvalidResponseSuffix`（` invalid response: `）唯一文本环，三家非流解码 except 腿（openai/anthropic/responses）同词消费，门测 provider 纯面直测一腿钉住，改词即红；wire 零变。**R3c responses 出站委托 core（2026-09-10，采用 epic 第五刀，encode 首刀）**：`BuildResponsesRequestJSON` 全 overload 经新单元 `code888.provider.reqmapping` 译为 core 请求记录（role/toolchoice 按名映射，永不 `Ord()`；文本按 `MessageTextContent` 口径合并；工具结果经 `ToolResultText` 拆包；空参→`{}`；thinking 不回喂；空消息丢弃与旧跳过同口径）+ core `EncodeResponsesRequest` 装配（旧约 200 行手写装配删除）：`stop`/penalties 系 chat 专用线位不再上送（旧出站误发，两家对照 codex/opencode 皆无）、system 改走顶层 `instructions`（codex 同形）、纯文本 user 取字符串 content 速记（与单 `input_text` 等义）、`stream` 全家 true-only 非流省略；`seed`/`top_p`/`temperature`/`max_output_tokens`/tools/tool_choice 哨兵门控原样透传（`TestResponsesEncodeOmitsChatOnlyKnobs` 红→绿钉住分叉；`TestResponsesSamplingOptions`/`TestResponsesOutboundShape` 两 pin 随 intentionally-dropped 翻转并注理由）。**R3d chat 出站委托 core（2026-09-10，采用 epic 第六刀，chat encode）**：`BuildOpenAIChatRequestJSON` 全 overload 经 `code888.provider.reqmapping`（新增 `MapChatMessages`/`NewChatCoreRequest`，工具与选项映射与 responses 共用）译为 core 请求记录 + core `EncodeOpenAIRequest` 装配（旧约 260 行手写装配删除）：`penalties`/`reasoning_content` 经核心反哺位保住（先行合入主树 `merge(agent)`：`CPenaltyUnset` + builders + `AgentWritePenalty` + 回显，core 自测 38/0；2026-09-11 core 主线改写后一等字段取消——反哺合入点不再是主树祖先，改走 `ExtraJson` 逃生舱经 `InjectPenaltyExtra` 透传，同写器/同谓词，门测值断言（`0.5`/`0.25` 精确，变异证活）钉住线值一致；2026-09-11 一等字段回归：跳过表滞留致静默丢失（干净重编门测 4 红实证），改直赋一等字段（`AssignPenaltyFields`）过渡；core 精简取消一等字段后改走 `ExtraJson` 逃生舱（`InjectPenaltyExtra`，同写器/同谓词，门测值断言钉住线值一致），回显仍在；2026-09-11 core 重加一等字段（`c7269a579d` 后主线在位，跳过表含三键）→ 逃生舱键被跳过致 4 红（`freq key`/`penalties kept via backfeed`/`top_k`×2），改回直赋一等字段（`AssignPenaltyFields`，同哨兵/同谓词；直测改断记录字段值 + `ExtraJson` 为空）复绿 147/0；2026-09-12 core 再精简取消一等字段（跳过表同步移除）→ 成员缺失致链路编译红，改回 `ExtraJson` 逃生舱（`InjectPenaltyExtra`，同写器/同谓词；直测改断 ExtraJson 键值 + 为空）复绿）；`stream` 全家 true-only 非流省略；system 合并去重单条首发；o1/o3/gpt-5 前缀改 `max_completion_tokens`（旧恒 `max_tokens`，推理族服务端拒收类）；空 tool 消息合成空占位不断轮次（旧出站同形保留）。**R3e anthropic 出站委托 core（2026-09-10，采用 epic 第七刀，encode 收官）**：`BuildAnthropicMessagesRequestJSON` 全 overload 经 `code888.provider.reqmapping`（新增 `MapAnthropicMessages`/`NewAnthropicCoreRequest`，工具与选项映射三家共用）译为 core 请求记录 + core `EncodeAnthropicRequest` 装配（旧约 210 行手写装配删除）：`top_k` 经核心反哺位保住（先行合入主树 `merge(agent)`：`TopK` + `WithTopK` + 非 count 上送，core 自测 35/0；2026-09-11 core 主线改写后一等字段取消——反哺合入点不再是主树祖先，改走 `ExtraJson` 逃生舱经 `InjectTopKExtra` 透传，同 Int 写器，`"top_k":5/40` 双门测钉住；2026-09-11 一等字段回归：跳过表滞留致静默丢失（同轮 4 红实证），改直赋一等字段（`AssignTopKField`）过渡；core 精简取消一等字段后改走 `ExtraJson` 逃生舱（`InjectTopKExtra`，`"top_k":5/40` 双门测钉住），本缝只调非 count 入口故旧规则成立；2026-09-11 core 重加一等字段（`TopK` 一等在位 + 跳过表含 `top_k`）→ 同轮 4 红，改回直赋一等字段（`AssignTopKField`，同门控；直测改断记录字段值）复绿；2026-09-12 core 再精简取消一等字段（跳过表同步移除）→ 成员缺失致链路编译红，改回 `ExtraJson` 逃生舱（`InjectTopKExtra`，`"top_k":40` 直测 + 为空）复绿）；`none` 收敛为 omit tools+choice（opencode 同形，结果等价）；`stream` 全家 true-only；system 合并去重（`#10#10`，core §0 确定性规则）；`max_tokens` 未设位补 4096 缺省（旧出站同口径，编码器 fail-fast 由翻译层消化）；错位 part 由编码器 fail-closed（旧出站容忍发怪线，从严）；空消息合成空文本占位（旧出站同形保留）；http(s) 图片透传（旧出站静默丢弃，意图增益）。教训两则：core 主树在脚下移动后必须干净重编（陈旧 PPU 致 `SetLength` 处 AV，`make clean` 后消失，非产品 bug）；`reqmapping` 入接口 uses 与 `provider.anthropic` 成环，改实现段引用（另两家无环：翻译单向依赖）。**R4 门面桥（2026-09-10，采用 epic 第八刀）**：新单元 `code888.provider.agentbridge`（`BridgeLLMProvider` 薄封装 TLLMProvider → core IAgentProvider，兑现 assemble.pas BLOCKED 注记）：请求词表逆翻译（role/part 按名，`System` 前置 system 消息，工具 `pcPure`/`seNone` 缺省，Thinking/ReasoningEffort/ResponseSchema（core 记录无此域，链内无生产者；本桥按既有“无域载体舍去”口径不回译，回译即死代码）等无域载体舍去；penalties/top_k 一等字段直通（core 已恢复 FrequencyPenalty/PresencePenalty/TopK，pin 4141c800b4 在位；哨兵门控与出站同谓词，未设位沿 DefaultCompletionOptions 哨兵/0 缺省；见 `src/code888.provider.agentbridge.pas:271-277`））+ delta 逐项转码（end 拆 finish+usage 双帧、无碎片工具 end 补终参防丢空参调用）+ 错误只译 ELLMError（`other→aecInvalidRequest` 近似不可重试错，原文透传；取消直通 `EAgentCancelled`；非 ELLMError 原样上抛，fallback 不降级编程 bug）+ 取消直达 + 用量未知腿落 `CUsageUnknown`；`ILLMProviderOpts` 新能力面（三真适配器声明，旧实现/门测零改动，桥经 `QueryInterface` 探测缺席回落两参形）。验证：五门测（complete/stream 文字+用量对等、401→authentication、Cancel 对等、一败一成经 core fallback 切换兑现）红（编译缺）→绿 + provider 140/0。生产接线经 `BuildProductionChain` 活链（`TRuntimeCluster.CreateConfiguredProvider` 消费：快照名单/调参 + 事件进 `FCRetry` 轨迹；`GetModels` 反哺待退役适配器时再议）。**R4 收官（2026-09-11）+ T-PR4b 生产接线（2026-10-04）：逆向（`IAgentProvider→TLLMProvider`）经 `ChainToLLMProvider` 落位 `agentbridge`（文档化归宿兑现：`BuildProductionChain` 经此返活链；`TChainLLMProvider`/`TChainStreamCompletion` 薄封装，错误逆译直用 `coremapping.CoreErrorToLLMCode` 单表）。生产切桥 R4 延期项已关闭（R-series T-PR4d，2026-10-04）：①去重语义书面——core 两路各走内层 retry，首 delta 落定，输路 Cancel + 增量不外泄（core 既有保证；hedge `MaxTotalMs` 装配侧显式 30000，core 缺省不动）+ ②费用复核书面——hedge `delay>0` opt-in 即用户接受双倍 token，`OnHedged` 落事件可审计，fallback 跨厂商切换为真实支出（见 user-guide 韧性键注记）；零配置生产路径保持直调（`TestProductionStaysDirect` 钉住，行为语义非延期）；链装配（`AssembleResilientAgentProvider` 空链拒绝 + 单成员直通）与生产直连装配点（`TestProductionStaysDirect`：干净 env 下 fake 本体直装）三门测钉住，静默改道即变红。**

**现行口径（2026-10-06，Task 4 provider 审计实测）**：core pin `4141c800b4` 一等采样字段在位（`FrequencyPenalty`/`PresencePenalty`/`TopK`），`reqmapping` 直赋一等字段（`NewChatCoreRequest`/`NewAnthropicCoreRequest`；`ExtraJson` 逃生舱零调用已删，见 `src/code888.provider.reqmapping.pas:90-92`），`agentbridge` 直通（上段）；R3d/R3e 尾句“改回 `ExtraJson` 逃生舱复绿”为 2026-09-12 时点态，现行以直赋为准（2026-09-16 回写，本轮复核）。现行门测 `make test-provider` → `test_provider` 237 通过 + `test_mapper_extend` 5 通过（0 失败；2026-10-17 合流树实跑 237/0/0 + 5/0/0，见 round-835-merged-suites.log；`grep -c T.Test(` 237/5 对齐；236/5 为 GW-series 后、R823 前时点值；214/3 为 2026-10-06 时点值；GW-series +11+2 与 R823 +1 后现行 237/5）；R3d“复绿 147/0”、R4“provider 140/0”为当时点值。feeder 有界（默认 64）/取消传导/退避帽与 Retry-After/多轮 tool 出站四域本轮审计无产品缺口，见 Task 4 报告。

Phase 2：双真适配 mock 绿；**无**工具执行闭环；**无**公网默认 CI。

---

## 6. 不变量

1. 对外只 Delta  
2. 拼装在适配器  
3. message_end 带 reason（usage 尽力）  
4. 密钥不落盘  
5. 无第二 HttpClient / SDK  

### 6.1 模型路由（Wave 3 刀 12，对照 opencode models）

- **variant 体系**：新单元 `code888.provider.routing`（`TModelVariant`
  具名 → provider + model + 尺寸档 small/large；`RegisterVariant`
  同名覆盖；`TryParseModelVariants` JSON 自校验 + `ModelVariantsToJson`
  往返；`BindVariant` 绑定注册表现有实例，未知名 fail-closed）。
- **任务分流**：`TModelRouter.Resolve`——title/summary 走 small 便宜路径
  （未配回落 main，零行为变化），chat/plan-review 恒主路；
  `CompactionProvider` = summary 路由（knife 9 槽的填充式：
  装配侧 `Rt.SetCompactionProvider(Router.CompactionProvider)`，
  CLI 装配属 Wave 4 surface）。
- **本地模型目录表**：`AddLocalModel`（name + baseURL + model，一次登记
  compat 实例 + small variant + 目录行；重名/空字段 fail-closed）。
- **泛接入点**：`BuildCompatProvider(BaseURL, Model)` 即 openai_compat
  换址实例——75+ 不自研，任意 OpenAI 兼容端点（云网关/本地
  llama-server/ollama）经 baseURL + 模型名接入；本地模型同源。
  opencodeGateway888 兼容网关同源（附录 [mappings/opencode-gateway.md](./mappings/opencode-gateway.md)）。
- 门测：`tests/provider/test_provider.lpr` **+10**（variant 注册/覆盖/
  绑定 + 任务分流/回落 + 压缩槽 + 本地表 + 泛接入 + JSON 表）。

### 6.2 系统文本来源（T-21，2026-10-26）

- provider 只消费调用方给定的消息序列；**不读** `AGENTS.md` /
  `CODE888.override.md` / 配置键。
- 系统文本由 runtime 请求宿主在 `ChatComplete` 边界前置一条 `mrSystem`
  消息（单源 `code888.context.prompt.AssembleSystemText`，详见
  [`../runtime/CONTRACT.md`](../runtime/CONTRACT.md) §3.8.4）。
- 各族既有 `mrSystem` 映射保持原样；`AReq.System`（agentbridge）语义不变。
- 关闭注入时消息数与内容与 T-21 之前完全一致（零行为变化）。

---

## 7. 开发

- 新厂商：mappings 新文 + Register + vendor-protocols + gate  
- 实现可落后文档（M3 对齐）  
- 测试 nextpas.core.test  

---

## 8. 相关

| | |
|--|--|
| [ARCHITECTURE.md](ARCHITECTURE.md) | 状态机与对照 |
| [mappings/openai-compat.md](./mappings/openai-compat.md) | OpenAI 字段级 |
| [mappings/opencode-gateway.md](./mappings/opencode-gateway.md) | opencodeGateway888 兼容网关（复用 openai_compat 换址） |
| [mappings/anthropic-messages.md](./mappings/anthropic-messages.md) | Anthropic 字段级 |
| [../protocol/CONTRACT.md](../protocol/CONTRACT.md) | StreamDelta / Usage |
| [../plans/vendor-protocols.md](../plans/vendor-protocols.md) | 登记表 |
| [../plans/core-http-gap.md](../plans/core-http-gap.md) | SSE 读缺口 |

---

## 9. 三仓对照（加深 · 含 transport borrow/refuse）

| 主题 | codex | opencode | grok | **code888** | 借鉴 / 拒绝 |
|------|-------|----------|------|-------------|-------------|
| 门面 | ModelClient / multi | generate/stream + portable | 产品内 collect | **TLLMProvider + ILLMCompletion** | 借统一门面；拒 SDK |
| 出站可测 | ResponsesClient + mock transport | protocol adapter + fetch mock | wiremock MockServer SSE | **`ILLMTransport.RoundTrip`** + `TMockLLMTransport` | 借「注入 mock 记请求」；拒整栈 wiremock 运行时依赖 |
| 流事件 | 类型事件 | 完整 Event+Usage | Chunk/ToolCallDelta | **StreamDelta 完备集** | 借 grok finish/usage 形状 |
| 协议实现 | api 层 | **protocols/* 分文件** | sampling-types | **openai / anthropic 分 unit + mappings/** | 借分文件；**拒** Claude 装 OpenAI |
| tool 流 | tool call 事件 | 协议内拼装 | ToolCallDelta index | **适配器内 index 桶 → start/delta/end** | 借 grok index 桶；**拒** runtime 拼 args / 执行工具 |
| **多轮 tool 出站** | Responses `function_call`/`output` | **openai-chat lowerToolMessages**（每 result 一条 `role=tool`）；**anthropic** `tool_use`/`tool_result`+`tool_use_id` | ConversationItem tool_calls | **protocol parts → 原生 wire**（OpenAI `tool_calls[]`+`tool_call_id` 拆条；Anthropic content 块 + `is_error`） | 借 opencode 拆条/块形状；**拒**把 tool 糊成纯 text；**拒**执行工具 |
| **Usage 保真** | 流末 usage | **mapUsage**（OA cached/reasoning；Anthropic non-cached+cache_*+merge） | sampling usage | **MapOpenAIUsage / MapAnthropicUsage** 填 `message_end`；缺 breakdown **不臆造** | 借 opencode 字段语义；拒假总数 |
| **多 index tool 流** | — | tool-stream index 桶 | ToolCallDelta index | **OpenAI buckets 多 index** + Fold **OpenTools[] 并行** | 借 index 键；拒单 index 演戏 |
| **生成 Options** | 请求字段 | generation maxTokens/temperature | sampling params | **`TCompletionOptions` + ChatCompletionOpts**；哨兵 `CTempUnset` 不上送 temperature；Anthropic 必填 max_tokens | 借 opencode generation；拒臆造温度 |
| **thinking/reasoning** | — | reasoning_content / thinking 块 | — | OA **reasoning_content→thinking_delta**；Anthropic 出站 **type:thinking** | 借 opencode 块形状；拒 text 糊弄 thinking |
| **tool_choice** | — | lowerToolChoice auto/none/required/named | — | **`TToolChoice`** → OA string/`function`；Anthropic `{type:auto|any|none|tool}`；unset **省略** | 借 opencode；拒臆造 auto |
| **流 usage/error** | — | stream_options.include_usage；error 事件 | — | 流式 **include_usage:true**；mid-stream error → **sdkError** + raise | 借 opencode；拒静默成功 |
| **stop / top_p** | generation stop/topP | stop / top_p；stop_sequences | — | **OA `stop[]`+`top_p`**；**Anthropic `stop_sequences`+`top_p`**；unset 省略 | 借 opencode；拒空数组臆造 |
| **sampling extras** | seed/freq/presence | openai-chat generation | — | **OA seed/frequency_penalty/presence_penalty**；**Anthropic top_k**；哨兵省略 | 借 opencode；拒臆造 0 |
| **429 Retry-After** | rate limit | executor retryAfterMs | — | 响应头进 `TLLMHttpResponse.Headers`；**`ELLMError.RetryAfterMs`** + message 提示；**不 sleep** | 借诚实上送；拒自动重试 |
| **BaseURL 网关** | base URL | baseURL + path | — | **`JoinProviderBaseURL`** 斜杠安全；OA `/chat/completions`；Anthropic `/v1/messages` | 借网关可替 base |
| **Registry** | — | 弱全局 | — | Resolve 未知 **raise**；同名 **overwrite** | 明确失败，非 nil 崩 |
| 注册 | 配置 | 弱全局 | 配置 | **显式 Registry** | — |
| 错误 | status 映射 | provider error | — | **401→unauthorized / 429→rate_limited** | 借分层 |
| 非目标 | — | 不做 session | — | **同；无公网默认 CI** | — |
| **模型路由** | — | models + variants + cheap/expensive | — | **variant 具名 + 任务分流 + 本地表 + compat 泛接入** | 借 variant/分流义；**拒** 75+ 自研目录与 cost 表（§6.1，刀 12） |

### 9.1 传输缝（D18 实现）

```pascal
ILLMTransport = interface
  function RoundTrip(const Req: TLLMHttpRequest): TLLMHttpResponse;
end;
```

- **所有** openai_compat / anthropic_messages 的 `ChatCompletion`：`BuildOutbound` → `Transport.RoundTrip` → Parse  
- `SetScriptedResponse` = 安装 `TScriptedLLMTransport`（仍 RoundTrip，**非旁路**）  
- **`THttpLLMTransport`**：`TLLMHttpRequest` → core `IHttpRequest`（`THttpRequestBuilder`）→ **`IHttpTransport.RoundTrip`**（生产可注入真 H1；门测 `TCannedCoreHttpTransport`）  
- **`TIdleGuardLLMTransport`**：对标 codex `stream_idle_timeout`；`ForceIdleFail` 门测可观测、不挂死  
- **Replay** 注册名 `replay`：零网重放预录 StreamDelta；夹具
  `tests/fixtures/provider_replay.json` 经 `TryParseReplayFixture` 装载
  （全量形状：text/thinking/tool_use_start/delta/end/message_end/error；
  未知 kind fail-closed），
  门测 `D4 replay fixture loads` 钉住解析→重放→折叠同形，
  `D4 replay tool frames` 钉住工具帧 start/delta/end 生命周期同形。  
- **`ISSECancel`**（D4 供给侧）：活流读侧可选取消面（QI 探测，无面回落置旗）；
  `TLSSECompletion.Cancel` 经本面调桥 `CancelTransport`，在飞 `RoundTrip`
  即时放行，门测 `D4 live cancel probe/pre-read/mid-stream` 钉住
  frCancelled 收束 + 桥/feeder 零滞留。  
- runtime / session / cli **禁止** `uses` core.http（http 仅 `provider.http`）  

**拒绝：** 公开 raw body 当协议；runtime 拼 tool args；无附录的「感觉映射」；仅 `SetScripted` 跳过请求构建；拉 full `nextpas.core.http` 进 surface。

- **传输文面单源（P2-129）**：
  `OpenSSE` 无传输/忙碌/落子失败三腿 + `RoundTrip` 无传输一腿共四处手写收敛；
  叶常量 `kHttpNoTransportText` / `kHttpFeederBusyText` /
  `kHttpFeederSpawnFailedText` 唯一文本环 +
  纯函数 `HttpNoTransportText` / `HttpFeederBusyText` /
  `HttpFeederSpawnFailedText`
  四腿同词消费（同单元内，零新依赖边），门测 provider 纯面直测一腿钉住
  （真路无传输双腿等值），改词即红；wire 零变。

- **等待文面单源（P2-130）**：
  `WaitForHeaders` 取消/头缺失双腿 + feeder 空响应/整包空响应双腿共四处手写收敛；
  叶常量 `kHttpCancelledText` / `kHttpHeadersNotReceivedText` /
  `kHttpNilResponseText` 唯一文本环 +
  纯函数 `HttpCancelledText` / `HttpHeadersNotReceivedText` /
  `HttpNilResponseText`
  四腿同词消费（同单元内，零新依赖边），门测 provider 纯面直测一腿钉住，
  改词即红；wire 零变。

- **空闲超时文面单源（P2-131）**：
  `TryFireIdleTimeout` + `WaitForHeaders` 无头等待双腿共两处手写收敛；
  叶常量 `kHttpIdleTimeoutPrefix` / `kHttpIdleTimeoutSuffix` 唯一文本环 +
  纯函数 `HttpIdleTimeoutText`（带数形非 inline：IntToStr 经实现区既有
  text.conv 边，接口段不新增 uses）
  双腿同词消费（同单元内，零新依赖边），门测 provider 纯面直测一腿钉住，
  改词即红；wire 零变。

- **兜底拷贝文面单源（P2-132）**：
  `FallbackCopy` ECore/ENextPasError 双腿 + 异类 foreign 一腿共三处手写收敛；
  叶常量 `kHttpFallbackCopyPrefix` / `kHttpFallbackCopyForeignPrefix`
  唯一文本环 +
  纯函数 `HttpFallbackCopyText` / `HttpFallbackCopyForeignText`
  三腿同词消费（同单元内，零新依赖边），门测 provider 纯面直测一腿钉住，
  改词即红；wire 零变。

- **M4（2026-11-26 全仓审查）——结构性加固，**未能复现缺陷**（必须如实记录）**：
  `TSSEBridge.ChunkSink` 原先**先 `Write` 后 `Inc(FPending)`**，而读侧
  `NoteBytesRead` 按实际读量扣减并钳 0。理论上读侧可扣到「尚未 Inc」的字节，
  之后写侧再 `Inc` ⇒ pending 永久高估 ⇒ `HasPendingData` 恒真 ⇒ 读侧跳过
  `FireIdleIfExpired` 进阻塞读 ⇒ **idle 超时静默失效**（`IsSettledEmpty =
  FDone and (FPending = 0)` 也会永假）。
  现改为**写前预占、写失败回滚**：pending 恒为真实在途字节的**上界**，
  `PeakPendingBytes` 语义随之变为「预占峰值」。
  **诚实边界**：门 `TestSSEBridgePendingReturnsToZero`（40 轮 canned 流 + 写读
  交错）在**改回旧顺序后仍然通过** —— canned transport 一次性交付、写侧不会
  长时间阻塞在管道上，该窗口太窄，且钳 0 会自愈。故该门定位为**计数不变式
  门**（守住 pending 终态必须归零），不是本加固的承重证明。加固价值在于让
  「pending 是上界」成为结构保证，而非修复一个当前可复现的缺陷。

- **M1（2026-11-26 全仓审查，瞬态失败永不重试）**：**整包传输异常必须产可重试码**。
  `THttpLLMTransport.RoundTrip` 的 `FCore.RoundTrip` 抛错（`ECore` / `ENextPasError`）
  与 `HttpResp = nil` 三条腿原先把 `Status` 置 **0**；而 `MapHttpStatusToLLMError`
  对 0 走末位 `else → lecOther`（终态），`TRuntimeRetry.ErrorRetryable` 只认
  `lecRateLimited/lecTransport` ⇒ 连接超时/DNS/TLS/对端重置**一次不重试**。
  这与下方 R919（读体腿特意置 500 产 `lecTransport`）语义分裂，也与本节
  「三腿统一 `Status := 500`…与 `FCore` 抛异常 / nil core 既有惯例一致」的描述
  不符（实现此前并非如此）。现三腿统一置 **500**，与 R919 同源。
  门：`TestTransportExceptionRetryable`（注入抛 `ECore` 的 core transport ⇒
  断言 `Status >= 500`、映射为 `lecTransport`、`ErrorRetryable` 为真；
  **红门实测 `got 0`**）。负控改回 0 即精确红。

- **R919 非流式 `RoundTrip` 体读中断（K69 口径扩写到整包路径）**：`THttpLLMTransport.RoundTrip` 的 `ReadAllBody` 异常一律是**传输层中断**，不再以 bare `except Result.Body := ''` 静默成「200 + 空 body」（旧行为让下游 `Parse*NonStream('')` 谎报 `lecProtocolMalformed` 且丢瞬态重试）。三腿（ECore / ENextPasError / TObject 异类）统一 `Status := 500`（transport-class，与 `FCore` 抛异常 / nil core 既有惯例一致）+ `HttpFallbackCopyText`/`HttpFallbackCopyForeignText` 文面单源 + `text/plain`；下游 `RaiseStatusError(500,…)` → `MapHttpStatusToLLMError` 归 `lecTransport`（可重试）。正常干净 EOF 空 body 仍为 200，不与读失败混淆；解析阶段失败维持 `lecProtocolMalformed` 不变。三仓对照见 `reference-codebases.md §3.37`。

- **通用传输错误单源（P2-133）**：
  feeder ECore/ENextPasError 双腿 + 异类 foreign 一腿 + RoundTrip 整包
  ECore/ENextPasError 双腿共五处手写收敛；
  叶常量 `kHttpTransportErrorPrefix` / `kHttpTransportErrorForeignPrefix`
  唯一文本环 +
  纯函数 `HttpTransportErrorText` / `HttpTransportErrorForeignText`
  五腿同词消费（同单元内，零新依赖边），门测 provider 纯面直测一腿钉住
  （真路整包 ECore 腿等值），改词即红；wire 零变。

### 9.2 扩展纪律（D3，N9 收敛 2026-09-30）

> 新增第 4 协议只加 mapper，零生产代码。`test_mapper_extend` 为扩展门：
> 三产品 mapper（responses/chat/anthropic 经 `reqmapping`）共享 `array of TMessage`
> 输入形；第 4 测试替身经本地名键注册表接入，不碰产品代码。
> 采样裁决（adopt/defer、重试顶、抖动、doom 隔离、服务端透传）同门锁定。

### 9.3 路由未知 provider 拒收文面单源（R823，2026-10-16；§9.2 后追加，只增不改旧节）

> 范围：`code888.provider.routing` 两处 `'routing: unknown provider '` 手写（`TModelVariantRegistry.BindVariant` variant 绑定一腿 + `TModelRouter.AddLocalModel` 六参显式形一腿；三参重载委托与相邻 `'routing: local model needs provider name'` 单腿文面分属它文不动）。收敛：立本单元叶常量 `kRoutingUnknownProviderPrefix` 唯一文本环（同单元内，零新依赖边），两腿同词消费 + 门测 provider 直测（`test_provider` 225→226：常量全串钉住 + `BindVariant`/`AddLocalModel` 六参两真路同词等值；failing-first：先加门测报 2 unknown identifier 红，后加叶常量 + 接线转绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 §9.1 P2-129..133 收敛先例（本刀只立拒收文面前缀常量改字面拼形，不断言新语义，不另立对照）。

- **门测**：`test_provider` 226/0/0 + `test_mapper_extend` 3/0/0。

### 9.4 config → 装配注入（R-B3 刀 1，2026-11-10；§9.3 后追加，只增不改旧节）

**为什么**：此前 `TryAssemble*` 只读 env（`GetEnv('CODE888_OPENAI_*')`），无参全局、
拿不到 `TConfig`；「配一次、下次自动用」只能每次 export。四家（opencode
`opencode.jsonc` provider 段 + auth.json / codex `config.toml`
`[model_providers.*]` 的 base_url + env_key / grok-build·dsh config+独立凭据）
共识 = 配置持久化端点/模型、凭据与配置分离。本刀补「配置→装配」通路。

**不变量**

- `SetOpenAIProviderConfig(ABaseURL, AAPIKey, AModel, AStream)`：启动期一次写
  模块级单值，装配期只读（与 R-A5 `GDaemonProviderName` 同形同生命周期）。
  `InjectedOpenAIConfig(...)` 只读回显，供门测/排错。
- **`ConfigEnv(AEnvName)` 是装配 env 读取的唯一入口**：全部 22 处原 `GetEnv`
  调用点统一走它（含 `ConfiguredProviderName` 的默认装配判定），否则「有
  config 无 env」会漏判。优先级 = **注入非空值 > env > 缺省**；按字段回落
  （只注入部分字段时其余逐字沿用 env/缺省），注入空串 = 旧行为零变。
- 仅窄管 4 个 `CODE888_OPENAI_*` 键；其余 vendor env 原样透传，不引入第二套
  配置框架、不开 blanket `provider.*` 白名单。
- 装配层**零 IO**：key_file 读取/0600 校验归 cli.support（见 cli CONTRACT），
  本单元只收已读好的字符串，守 provider→runtime/config 反向禁入。

**门测**：`test_provider` `TestOpenAIConfigInjection`（249/0/0）——全字段注入
驱动 `ConfiguredProviderName=openai_compat` + `BaseURL`/`APIKey` 取自注入；
部分注入字段回落 env；全空注入 == 纯 env 行为。负控：把 setter 的
`GInjected := True` 短路成 False → 门测精确红（248/1），还原转绿。

**拒绝**：不抄 opencode 的 JSON schema/codegen、不抄 codex 的多 provider 表；
本仓配置层已是 TOML 单源，只补「值注入」这一条缝。

### 9.5 注入面按调用隔离（R-B60，2026-11-17；§9.4 后追加）

**为什么**：§9.4 的注入是**进程级单值**且旧实现**无清除路径**——
`SetOpenAIProviderConfig('','','','')` 只清四个值、不清 `GInjected` 标志
（探针实测 `after reset has=TRUE`）。后果：同进程内第二次调用会沿用上一次
注入的端点/模型。`test-phase1` 的 10 条 `cli analyze` 红即此因——前序用例
经 `RunCli` 读到含 provider 的 config 并写入全局，后续 `analyze` 打到那个
真实端点（`HTTP 400 model ... not available`，每条 0.8～2.4s 真网络）。
四家对照：codex `Arc<Config>` 逐层传值、opencode Effect `Context.Service`
按 scope 注入、grok-build 静态量仅限 auth/telemetry 引导、deepseek-harness
「resolved at execution time, never order-dependent」——**无一家采用可变的
进程全局 provider 单值**。

**不变量**

- **`ClearOpenAIProviderConfig`：显式清除注入（复位 `GInjected` + 四值）。**
  与 `Set` 分开而不复用「传空串」语义：§9.4 的「注入空串 = 逐字回落 env」
  是部分注入所依赖的有效语义，清标志必须另有入口。
- **`RunCli` 入口先复位注入**（经 `cli.support.ResetProviderInjection`），
  保证本次调用的注入面**只由本次 config 决定**。复位在参数解析之后、
  config 装载之前，`--config` 与自动发现两条路径同等覆盖。
- 生产单命令（`programs/code888.lpr` 只调一次 `RunCli`）行为零变；
  受保护的是同进程多次调用（测试、嵌入式、未来 server 多请求）。
- 入口复位同时是**「默认公网 LLM 不当 CI 门测」纪律的执行点**：`analyze`
  用例不再继承外部端点，耗时从 866ms（真网络）降到 14ms（fake provider）。

**门测**（失败优先，旧实现下均点名红）：
- `test_phase1` `R-B60 provider injection clearable`——set 后 clear，
  断言标志为 False 且四值清空（旧实现 `GInjected` 恒 True → 红）。
- `test_phase1` `R-B60 RunCli does not leak injection`——A 目录放含
  provider 的 config、B 目录放干净 config，先后 `RunCli(['version'])`，
  断言第二次看不见第一次的注入（旧实现泄漏 → 红）。
  负向验证：注释掉 `RunCli` 内的 `ResetProviderInjection;` → 该门精确红，
  还原转绿。**测的是行为面（第二次不得沿用），不是出口是否残留**——
  入口复位后出口残留无害。

