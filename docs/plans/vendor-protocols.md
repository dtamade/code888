# Provider 协议适配器登记（骑在 nextpas.core.http 上）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> **公理**：无厂商 SDK；协议自写；传输只 `nextpas.core.http` + `nextpas.core.json`。  
> 契约：[`../provider/CONTRACT.md`](../provider/CONTRACT.md) D18/D22/D28。  
> **实现排期：** Phase 2 → [`phase2.md`](./phase2.md) · 总进度 [`ROADMAP.md`](./ROADMAP.md)。

---

## 1. 一层图

```text
runtime → TLLMProvider
            ├── FakeProvider / ReplayProvider     # D22 测/空转，零网络
            ├── OpenAICompat                      # chat/completions 流式+非流式；可选 responses
            ├── AnthropicMessages                 # messages 流式+非流式
            ├── GeminiAdapter                     # 后移
            └── GrokAdapter / 其它                # 后移；或走 OpenAICompat+BaseURL
                  │
                  └── uses nextpas.core.http + json
                        自写请求 JSON + 读 Body + SSE/事件解析
```

---

## 2. 登记表

| 适配器 id | 协议 | 默认路径（可 SetBaseURL） | 流式 | 非流式 | Phase | 门测锚点 |
|-----------|------|---------------------------|------|--------|-------|----------|
| `fake` / `replay` | （无网） | — | 是 | 是 | **1 必达** | TC-D22-* |
| `openai_compat` | OpenAI **Chat Completions** | `/v1/chat/completions` | SSE | 一次 POST | **2 必达** | [mappings/openai-compat.md](../provider/mappings/openai-compat.md) · TC-D28 |
| `openai_compat` + BaseURL | 任意 **OpenAI 兼容**网关 | 同上（相对 BaseURL） | 同上 | 同上 | 2（同一实现） | 同上 · TC-D28-011 |
| `openai_responses` | OpenAI **Responses** | `/v1/responses` | 事件流 | 是 | 2.x，**不挡** P2 | ✅ 2026-09-08 落地（`code888.provider.responses` + test_provider 10 项；见 provider CONTRACT §5） |
| `anthropic_messages` | Anthropic **Messages** | `/v1/messages` | 官方 stream | 是 | **2 必达** | [mappings/anthropic-messages.md](../provider/mappings/anthropic-messages.md) · TC-D28 |
| `gemini` | generateContent 等 | 后登记 | 是 | 是 | 后移 | — |
| `grok` / xAI | 专用或 **走 openai_compat**（R7 薄继承已落地，不新开实现） | 优先兼容端点 | 是 | 是 | 后移→R7 落定 | 同上 · 登记纪律：先改本表+CONTRACT §6+gate |
| DeepSeek / Moonshot / … | 多走 **openai_compat** | 其 OpenAI 兼容 BaseURL | — | — | 不新开实现 | — |

**流 → protocol 映射（P2 最小；权威见 protocol/provider CONTRACT）**：

| 协议侧 | → StreamDelta | → 最终 Part（runtime 组装） |
|--------|---------------|------------------------------|
| assistant text | `text_delta` | `pkText` |
| thinking / reasoning | `thinking_delta` | `pkThinking` |
| tool 开始 | `tool_use_start` | — |
| tool args 碎片 | `tool_use_delta` | — |
| tool 参数完成 | `tool_use_end` | `pkToolUse`（**不执行**） |
| 流结束 | `message_end` + FinishReason + Usage? | — |
| 错误 | `error` | — |
| tool result（入站历史） | — | `pkToolResult` |
| image | — | `pkImage` |

对上 API：**ILLMCompletion.NextDelta**。字段级映射见 **mappings/**。

---

## 3. 实现纪律

1. **只** `uses nextpas.core.http`（及 json）；禁止第二 HTTP 栈 / 厂商 SDK。  
2. SSE：**读** `IHttpResponse.Body`，自写解析；core 的 `StartSSE` 是**服务端写**，不是客户端。缺口优先 **反哺 core**（见 core-http-gap）。  
3. runtime 只见 `TLLMProvider` 与 Part/流抽象；**不见** raw SSE / vendor JSON。  
4. 错误：传输 = `EHttpError`；401/429/上下文 = provider LLM 错误。  
5. Key 只内存 `SetAPIKey`；来自 config/环境（env-secrets-draft）。  
6. 新增适配器：先改**本表** + provider CONTRACT §6 + focused-gate TC，再写代码。

---

## 3.5 泛接入用法（K3.4 可执行：每步皆有门测 pin，无公网）

> 75+ 模型目录不自研；任意 OpenAI 兼容端点走同一实现换址。cost 表明确不做
> （选型由 variant 具名 + 任务分流 + 本地表覆盖；见 provider CONTRACT §6.1）。

**步骤 1——任意兼容网关**（pin：`TestOpenAIProviderScripted` + `TestRouteCompatDistinct`）：

```pascal
P := BuildCompatProvider('https://gateway.example/v1', 'my-model');
P.SetAPIKey('sk-...');                 { 生产：config/env 注入 }
P.SetStream(False);
// 自验证（零公网，走 RoundTrip 的脚本化传输）：
//   P.SetScriptedResponse(200, '{"choices":[...],"usage":{...}}');
//   C := P.ChatCompletion(Msgs, Tools); DrainCompletion(C) → 'from-openai'
```

**步骤 2——本地模型一次登记**（pin：`TestRouteLocalModel`）：

```pascal
R := TModelRouter.Create(MainProvider);
CheckTrue(R.AddLocalModel('ollama-qwen', 'http://127.0.0.1:11434/v1',
  'qwen3:8b', Err));                   { compat 实例 + small variant + 目录行 }
CheckTrue(R.ResolveVariant('ollama-qwen', Got));  { 绑定即用 }
// 重名/空字段 fail-closed（同门测：duplicate/empty → False）
```

**步骤 3——不需要做的事**：不建 75+ 目录表，不建 cost 表，不为 DeepSeek /
Moonshot / 本地网关新开适配器实现（登记表 DeepSeek 行：走 `openai_compat` +
其 BaseURL）。

---

## 4. Phase 2 最小完成定义

- [ ] `openai_compat`：流式 + 非流式，mock HTTP 门测绿（TC-D28）  
- [ ] `anthropic_messages`：流式 + 非流式，mock 绿（TC-D28）  
- [ ] 二者均无公网依赖 CI  
- [ ] 文档/registry/`module-registry` 与本表一致  
- [ ] runtime 仍零 `uses core.http`

**不做 P2 最小**：Gemini/Grok 专用、Responses 全量、真网集成（可选另套）、工具执行闭环。

---

## 5. 相关

- [core-http-gap.md](./core-http-gap.md)  
- [../nextpas-core-bridge.md](../nextpas-core-bridge.md)  
- [../module-registry.md](../module-registry.md)  
- [../provider/tests/focused-gate.md](../provider/tests/focused-gate.md)  
