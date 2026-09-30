# core.agent 复用与反哺对照报告（B197）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> 用户决策（2026-09-10）：复用 `nextpas.core.agent` 为主；core 不好或不正确时必须反哺（性能与优雅为准绳）；允许开 agent 子模块。
> 本报告只读对照产物，不改产品行为。两路侦察证据见下；落地顺序见 §5。

## 0. 结论先行

- 分层收敛：**codec 层先行**（encode/decode 替换，重合度 60–80%），**facade 层设桥**（`IAgentProvider → TLLMProvider` 适配消耗 hedge/throttle/fallback/usage-sink），**runtime loop 不动**（turn 编排/审批/hook/预算仍 code888）。
- 方向与 bridge §244 的关系：§244 写于 core 只有 resilience 时（“供应商差异留 code888”）。现 core 已有 81 个 agent 单元全套客户端，用户已授权 agent 域反哺——§244 在本 epic 范围内被本报告 + 用户决策覆盖，首次反哺落地时回写 bridge。
- 最大结构阻塞（三家通用）：terminal shaping（`sdkMessageEnd+HasUsage` vs `sdkFinish/sdkUsage`）、usage 零值语义（0 vs `CUsageUnknown`）、错误串拼写（`unauthorized/protocol_malformed/other` vs `authentication/protocol/...`，retry 事件已持久化旧拼写）。

## 1. 现状：谁在用什么

- code888 已复用 core.agent：`agent.base.types`、`agent.retry/throttle/fallback/hedge/clock`（韧性链 `AssembleResilientAgentProvider`，但只服务 `IAgentProvider` 栈）、`agent.resilience`（`HttpStatusIsRetryable`、`ClampHintMs`、`WaitCancelMs`）、`agent.base`（`TStreamDelta` 词表载体）。
- code888 自维护：三家适配器约 4300 行（anthropic 1404 / openai 1545 / responses 1425）+ `adaptercommon` + `transport/http` + `assemble`（命名/配置/规范名/漂移对比，B186–B195 刚收敛）+ `TLLMProvider` 注册表。
- core.agent 现有 81 单元：`agent.client.*`（P0 canonical 门面：openai/anthropic/responses/gemini/embeddings 编解码）+ `agent.provider.*`（旧名，计划 deprecated 转发）+ `agent.intf`（`IAgentProvider/IAgentCompletion`/token-counter/usage-sink/trace-sink/transcript-store）+ resilience 全套 + `quota/pricing/fold/snapshot/session/loop/tools/server`。

## 2. Codec 层对照（可替换份额）

| 家 | Encode 可替换 | Decode 可替换 | code888 独有（要 port-or-drop 决策） | core 独有（采用即得） |
|---|---|---|---|---|
| anthropic | ~70% | ~75% | `top_k`；静默 `max_tokens` 缺省；`{type:none}` 形；thinking signature 剥离；图片静默跳过 | thinking+signature+cache-control；`max_tokens` 缺失 fail-fast；typed 错误；fail-closed finalize；多 tool 并行槽位（code888 单槽并行 tool 会互相覆盖，既有 bug 类） |
| openai chat | ~60% | ~80%（最高） | penalties；`reasoning_content` 回显（多轮推理历史完整）；mid-stream `{error}` 终端化 | `max_completion_tokens`（o1/o3/gpt-5 否则 400）；`reasoning_effort`；`response_format`；`parallel_tool_calls`；system 合并；`ExtraJson` 逃生舱 |
| responses | ~55% | ~70% | refusal 文本 surfacing；`stop`/penalties 照发（服务端大概率拒收，存疑行为） | `instructions` 合并；`strict`；`reasoning.effort`；`text.format`；`previous_response_id`；`status` 诚实（code888 非流 `incomplete` 误判 `frStop`，既有 bug 类） |

code888 已证伪弱于 core 处（采用即修好）：并行 tool_use 单槽覆盖、responses 非流 `incomplete→frStop` 误判、403/404/408 塌陷为 `other`、over-broad `Pos('context')` 溢出嗅探。
core 已证伪弱于 code888 处（反哺候选）：chat 编码丢 `pkThinking`、流解码吞 mid-stream error 包、缺 penalties/`reasoning_content` 回显/`GetModels`。

## 3. Facade/runtime 层对照（桥接面）

- 生命周期：code888 有状态实例（key/baseurl/model setters + B8 401 刷新单次重试）vs core 按请求值语义（`TCompletionRequest` + `With*` builders，无 key 刷新、无 `GetModels`）。桥接必须映射 `aecAuthentication → 401 刷新` 或诚实放弃刷新。
- 取消：code888 协作轮询（`ECancelAbort` + turn token + 状态机）vs core token 直达（`EAgentCancelled`，hedge 子 token）。桥接翻译双向。
- 重试归属：core 禁止 provider 自重试（decorator + 首帧 settling + 流中不重放）；code888 有整轮重发（`RequestAndFoldResilient`）。采用门时去重，避免双重试。
- 记账：code888 4× 输出加权启发式 vs core 真 usage + μUSD 定价 + usage-sink。`HasUsage` 布尔 vs `Known` 需翻译。
- 命名空间：`openai_compat vs openai`、`replay`（core 无）、`gemini`（code888 无）、`CODE888_* vs NEXTPAS_AGENT_*` env。收敛需改名映射表 + 注册表语义（单例 vs 纯构造工厂）。
- runtime loop  above provider（turn 编排/审批/doom-loop/hook/permission/预算/压缩）无 core 对应物，不动；core 另有 `agent.loop/tools` 全栈，本 epic 不评估替换 turn，只消费 provider 层。

## 4. 反哺队列（core 不好/不正确 → worktree 回填，再复用）

> 落地状态（2026-09-11 实测）：1/2/3/5 已合入主树在位；4 无消费方，延期。

1. chat 编码保留 `pkThinking`（`reasoning_content` 回显）：~~正确性缺口~~已落地（core openai.encode 在位）。
2. 流解码 mid-stream error 包终端化：~~正确性缺口~~已落地（R2 合入 `78d563c405`；三家解码器 `sdkError` 在位）。
3. penalties/`reasoning_effort` 等缺失 knob：~~能力缺口~~已落地（一等字段在位，历经两轮拉锯现行稳定）。
4. `GetModels` 模型列表面：延期——code888 侧实现只回显配置模型且全仓零消费者（2026-09-11 实测），无人消费前不建真 `/models` 拉取。
5. `top_k`（anthropic）：~~code888 独有调参~~已落地（一等字段在位）。

## 5. 落地顺序

1. **R1 一致性门**：用 code888 现有 scripted/canned 向量驱动 core 编解码，红单列成表（只加门测，不动产品）。
2. **R2 反哺**（worktree 流程，core 主树 sevenz 脏块先确认）：§4 逐项回填，每项 core 自测绿 + 合入。
3. **R3 逐家采用**（assmble 接缝后，每家独立红绿）：openai-chat decode → anthropic decode → responses decode → responses encode → openai-chat encode → anthropic encode；每退役一家删一家 code888 适配器（禁双实现）。
4. **R4 facade 桥**：`IAgentProvider → TLLMProvider` 适配器，吃掉 hedge/throttle/fallback/usage-sink；`OnSwitch → retry 事件` TODO（assemble.pas:282）此时兑现。
5. **R5 登记**：module-registry provider 行 + bridge §4/§244 + provider CONTRACT 同步。

## 6. 产品决策（2026-09-12 已决三项，余两项未评估不动）

- 退役适配器 → **维持薄壳**：壳装运行时语义（key/401 刷新、会话绑定），core 无状态客户端无此物；删壳≠删需求。重审条件：401 刷新进 core + 第二个消费者验证。
- 生产切桥 → **维持直装**（`TestProductionStaysDirect` 继续钉死）：桥带 hedge（重复请求 = 真费用）、fallback（换模型 = 行为变更）。重审条件：影子流量成本对比取证。
- server provider 策略 → **维持 fake-only**（B195 延期维持）：放开=花真钱，需预算上限/开关/审计先行。
- 错误串拼写迁移：已扫（2026-09-12）——常见 typo 全仓干净，`TLEC` 为正当缩写（LLM Error Code）；缺具体所指，待出题人给串后再排兼容窗。
- env 命名空间：已评估（2026-09-12）——无活冲突（`NEXTPAS_AGENT_*` 只活在 core 各家工厂，code888 从不调 core 工厂）；收敛为退役适配器的前置项，随退役做，不单排。
