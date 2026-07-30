# Provider 协议适配器登记（骑在 nextpas.core.http 上）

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
| `openai_compat` | OpenAI **Chat Completions** | `/v1/chat/completions` | SSE | 一次 POST | **2 必达** | TC-D28-001/003/009–011 |
| `openai_compat` + BaseURL | 任意 **OpenAI 兼容**网关 | 同上（相对 BaseURL） | 同上 | 同上 | 2（同一实现） | TC-D28-011 |
| `openai_responses` | OpenAI **Responses** | `/v1/responses`（以官方为准） | 事件流 | 是 | 2.x 登记，**不挡** P2 最小 | 后补 TC |
| `anthropic_messages` | Anthropic **Messages** | `/v1/messages` | 官方 stream | 是 | **2 必达** | TC-D28-002/004/009–010 |
| `gemini` | generateContent 等 | 后登记 | 是 | 是 | 后移 | — |
| `grok` / xAI | 专用或 **走 openai_compat** | 优先兼容端点 | 是 | 是 | 后移 | — |
| DeepSeek / Moonshot / … | 多走 **openai_compat** | 其 OpenAI 兼容 BaseURL | — | — | 不新开实现 | — |

**流 → protocol 映射（P2 最小；权威见 protocol/provider CONTRACT）**：

| 协议侧 | → StreamDelta | → 最终 Part（runtime 组装） |
|--------|---------------|------------------------------|
| assistant text / delta | `text_delta` | `pkText` |
| thinking / reasoning | `thinking_delta` | `pkThinking` |
| tool_calls / tool_use | `tool_use_delta` | `pkToolUse`（**不执行**，D28） |
| 流结束 | `message_end` | — |
| 错误 | `error` | — |
| tool result（**入站**历史） | — | `pkToolResult` |
| image | — | `pkImage`（后相可先拒） |

对上 API：**ILLMCompletion.NextDelta**，不是 raw HTTP `TStream`。

---

## 3. 实现纪律

1. **只** `uses nextpas.core.http`（及 json）；禁止第二 HTTP 栈 / 厂商 SDK。  
2. SSE：**读** `IHttpResponse.Body`，自写解析；core 的 `StartSSE` 是**服务端写**，不是客户端。缺口优先 **反哺 core**（见 core-http-gap）。  
3. runtime 只见 `TLLMProvider` 与 Part/流抽象；**不见** raw SSE / vendor JSON。  
4. 错误：传输 = `EHttpError`；401/429/上下文 = provider LLM 错误。  
5. Key 只内存 `SetAPIKey`；来自 config/环境（env-secrets-draft）。  
6. 新增适配器：先改**本表** + provider CONTRACT §6 + focused-gate TC，再写代码。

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
