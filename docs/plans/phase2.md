# code888 Phase 2 — 真 Provider（mock 流式 · 窄 DoD）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> **状态：DONE（D28 · 2026-07-31）** — 双协议 mock + `ILLMTransport` + `IHttpTransport` 包装 + idle/Cancel + **多轮 tool 出站原生 wire**；真公网 socket 仍非默认 CI。  
> 上游：[`ROADMAP.md`](./ROADMAP.md) · D18 / D22 / D28 · [`vendor-protocols.md`](./vendor-protocols.md)  
> 契约：[`../provider/CONTRACT.md`](../provider/CONTRACT.md) · [`../runtime/CONTRACT.md`](../runtime/CONTRACT.md)  
> 门测：`make test-provider` / `make test-phase2`

---

## 1. 一句话目标

> **OpenAI 兼容 + Anthropic Messages 两条自写适配器，在 mock HTTP 下完成流式/非流式；runtime 只见 TLLMProvider 与 Part——无工具执行闭环，无公网 CI 默认门测。**

---

## 2. 完成定义（DoD）

| # | 条件 | 说明 |
|---|------|------|
| P2-1 | **双适配器** | 注册 `openai_compat`（或 `openai`）与 `anthropic_messages`（或 `claude`），均实现完整 `TLLMProvider` 四方法 |
| P2-2 | **传输** | 实现内 **只** `uses nextpas.core.http` + `core.json`；无厂商 SDK；无 code888 公开 HttpClient |
| P2-3 | **流式** | mock 响应下 `ChatCompletion` 流可读至 EOF；映射为 text（及约定 thinking/tool_use **不执行**） |
| P2-4 | **非流式** | 同一适配器支持一次完整 body 路径（或等价） |
| P2-5 | **边界** | **runtime / cli / session / tui 零** `uses core.http`；vendor **内**解析 SSE/帧 |
| P2-6 | **密钥** | 仅 `SetAPIKey` 内存；来源 env/config 草案（[`env-secrets-draft.md`](./env-secrets-draft.md)）；不落盘 provider |
| P2-7 | **门测** | `make test-phase2`（名可调）**nextpas.core.test**；覆盖 TC-D28 子集（见 §5）；**默认无公网** |
| P2-8 | **Fake 仍在** | D22 桩继续绿；默认空转可仍 fake |

**成功叙事：** 「可切换 mock 真协议形状的 chat 路径」——不是生产级多模供应商矩阵。

---

## 3. 非目标

| 排除 | 归入 |
|------|------|
| CI 默认打真实 OpenAI/Anthropic API | 可选手工；永不默认门测 |
| 工具调用执行闭环（Write/Exec…） | Phase 3 |
| Gemini / Grok 专用适配器 | 后移；Grok 优先 openai_compat+BaseURL |
| OpenAI Responses API 全量 | 2.x 登记，不挡 P2 最小 |
| transport 工厂模块 | D18 YAGNI |
| TUI 流式渲染产品面 | Phase 6（可消费 Snapshot） |
| 完整 client SSE 进 core（若未反哺） | 可临时在 provider 解析并记 [core-http-gap](./core-http-gap.md) H1 |

---

## 4. 竖切切片

| 切片 | 内容 |
|------|------|
| **S0** | mock `IHttpClient`（或 core 测试替身）可注入适配器 |
| **S1** | `openai_compat`：非流式 POST + 解析 choices → text Part |
| **S2** | `openai_compat`：SSE/chunk 流式 → 增量或最终 text |
| **S3** | `anthropic_messages`：非流式 + 流式事件 |
| **S4** | runtime `RunTurn*` 接真适配器（仍 mock 传输）一轮 Idle→…→Idle |
| **S5** | 注册表 Resolve；错误 401/429 分层为 LLM 错误（测 mock） |
| **S6** | 文档：vendor-protocols 勾选 P2 最小；ROADMAP Phase 2 DONE |

建议顺序 S0→S1→S2→S3→S4；S5 可与 S2/S3 交错。

---

## 5. 门测子集（对齐 focused-gate TC-D28）

| 意向 | 锚点（名称以 gate 为准） |
|------|--------------------------|
| 两实现可注册 | TC-D28-001/002 |
| mock 流式可读 | TC-D28-003/004 |
| vendor 内解析，runtime 不见 raw SSE | TC-D28-005 |
| tool_use 可出现在流中但不执行 | TC-D28-007 |
| 取消可中断 mock 流（若易做） | TC-D28-008 |
| 401/429 分层 | TC-D28-009 |
| 双 vendor 均走 core.http（mock） | TC-D28-010 |
| SetBaseURL 兼容网关 | TC-D28-011 |
| 密钥不落盘 | TC-D28-012 |

未列 TC-D28 不挡关闭；公网集成测试默认 skip。

---

## 6. 依赖与前置

| 项 | 说明 |
|----|------|
| Phase 1 | **必须**（Fake + runtime 形状） |
| Phase 1.x | **强烈建议**（否则 chat 无法落盘调试） |
| core.http | 请求/响应/body 流；SSE **客户端读**见 gap |
| env-secrets-draft | 变量名约定 |

---

## 7. 工程

```text
make test-phase2          # 规划名
# 可选：make bench-phase2 测 mock 解析吞吐（core.bench）
```

---

## 8. 关闭检查单

- [x] openai_compat 流式+非流式 **经 ILLMTransport** 绿  
- [x] anthropic_messages 流式+非流式 **经 ILLMTransport** 绿  
- [x] runtime 零 core.http；无公网默认 CI（`make test-provider` **59**）  
- [x] **TCompletionOptions** 上 wire（temperature 哨兵省略；Anthropic max_tokens 必填）  
- [x] **reasoning_content→thinking_delta**；Anthropic 出站 **type:thinking**  
- [x] **tool_choice** 双厂商原生 wire；unset 省略  
- [x] OpenAI **stream_options.include_usage**；双厂商 **mid-stream error → sdkError/raise**  
- [x] **stop/top_p** 双厂商；**BaseURL** 斜杠安全；Registry 未知 raise / 同名 overwrite  
- [x] OA **seed/frequency_penalty/presence_penalty**；Anthropic **top_k**；**429 Retry-After → RetryAfterMs**（不 sleep）  
- [x] Mock transport 记录 outbound；401/429；Cancel；**stream idle**  
- [x] 双厂商 tool_use 入站流 + OpenAI 非流 tool_calls（不执行）  
- [x] **多轮 tool 出站原生 wire**（OpenAI `tool_calls`+`tool_call_id`；Anthropic `tool_use`+`tool_result`/`tool_use_id`/`is_error`；并行 result 拆条）  
- [x] **Usage 保真**（OA cached/reasoning；Anthropic cache_* + stream merge；trailing usage chunk）  
- [x] **多 index tool SSE** + Fold 并行 OpenTools  
- [x] **400 context overflow / protocol malformed / auth headers**  
- [x] **THttpLLMTransport** 包装 core `IHttpTransport`（canned 门测无公网）  
- [x] Replay 零网注册  
- [ ] vendor-protocols §4 勾选（文档登记可选）  
- [x] §3 非目标未被误交付  
- [x] Phase 2 / M3 **D28 轴 DONE**（真公网 socket 仍非默认 CI）  

### 已落地文件

| 单元 | 职责 |
|------|------|
| `code888.provider.transport` | `ILLMTransport` / Mock / Scripted / IdleGuard |
| `code888.provider.http` | `THttpLLMTransport` + `TCannedCoreHttpTransport` |
| `code888.provider.sse` | SSE `data:` 帧解析 |
| `code888.provider.openai` | Chat Completions build→transport→parse（入站 tool 桶 + **出站 multi-turn tool wire**） |
| `code888.provider.anthropic` | Messages build→transport→parse（tool_use 流 + **出站 tool_use/tool_result**） |
| `code888.provider.replay` | 预录 StreamDelta 重放 |
| `code888.provider` | `ELLMError` / `TBufferedCompletion`+Cancel / 401·429 |

---

## 9. 相关

| 文档 | 用途 |
|------|------|
| [ROADMAP.md](./ROADMAP.md) | 总进度 |
| [vendor-protocols.md](./vendor-protocols.md) | 适配器表 |
| [core-http-gap.md](./core-http-gap.md) | SSE 读缺口 |
| [phase1x.md](./phase1x.md) | 建议前置落盘 |
| [../provider/tests/focused-gate.md](../provider/tests/focused-gate.md) | TC-D28 全文 |
