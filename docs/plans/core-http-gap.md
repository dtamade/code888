# nextpas.core.http × code888 能力对照

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**


> **只读审计**（[phase1.md](../archive/plans/phase1.md) §7）· 2026-07-30  
> 源：`~/projects/nextPas/core/docs/http/{README,CONTRACT}.md` + `core/src/nextpas.core.http*.pas`  
> 消费方：code888 **provider**（D18 / D22 / D28）、可选 tools FetchUrl  
> **禁止**在 code888 再实现第二套 HTTP 客户端。

---

## 1. 结论摘要

| 结论 | 说明 |
|------|------|
| **Phase 1（FakeProvider）** | **不依赖** core.http 真连接；S2 可用内存流。core 缺口 **不阻塞** P1 DoD。 |
| **Phase 2（真流式）** | 传输面 **够用**：`IHttpClient` + 响应 `Body: IReader` + 取消 + 错误种类 + H1/H2/TLS。 |
| **关键缺口** | ~~core 的 SSE 是 **服务端写端**（`StartSSE`），**不是** EventSource **客户端解析器**~~。**已反哺关闭（2026-08-08）**：`nextpas.core.http.sse.ParseSSE`（客户端读解析，规范对齐；code888 `code888.provider.sse` 降为薄包装）。 |
| **反哺优先级** | P0：~~通用 **SSE 客户端读解析**（若多消费者）~~ **DONE** —— `ParseSSE` 已入 core（nextPas core `8bac11718`），code888 消费；否则 provider 内解析可接受，但应评估反哺。 |

---

## 2. code888 需要什么

| 需求 | 来源 | Phase |
|------|------|-------|
| 出站 POST JSON（Chat Completions / Messages） | D28 | 2 |
| 读响应体流（SSE 或分块） | D28 流式 | 2 |
| 协作取消（对齐 runtime.Cancel） | D21/D28 | 2 |
| 超时 / 连接 / TLS / 代理 | 生产 | 2+ |
| HTTP/2 复用 | D18 叙事 | 2（按 core 默认能力） |
| 错误分层（传输 vs LLM 语义） | provider CONTRACT | 2：core 给传输；provider 映射 401/429 |
| Mock / 注入 Transport | focused-gate | 1–2 |
| Fake 无网流 | D22 | 1 — **零 HTTP** |

---

## 3. core 已有（可直接用）

| 能力 | 入口 / 符号 | 备注 |
|------|-------------|------|
| 客户端门面 | `NewHttpClient` / `IHttpClient` | `nextpas.core.http` 或 `.minimal` |
| 请求构建 | `THttpRequestBuilder`、`Send` | README 推荐 builder |
| 出站流式 body | `SendStreaming(..., IReader, ContentLength)` | **请求体**上传；非 LLM 下行 SSE |
| 响应 body | `IHttpResponse.Body: IReader` | 可边读边解析 |
| 分块读 body | `HttpRequestReadChunks`（`http.stream`） | 上传/通用 chunk 回调；读响应亦可用 `IReader` |
| 取消 | `IHttpCancelToken` / `NewHttpCancelToken` / `WithCancelToken` | 协作检查点 → `hekCanceled` |
| 超时 | `WithTimeout` / `WithConnectTimeout` / `THttpClientOptions` | 长流注意默认 30s；SSE 消费需调大或 0（文档有警示） |
| 错误 | `EHttpError` + `THttpErrorKind` | `hekTimeout/Connect/Protocol/Parse/Canceled/Status/…` |
| JSON 辅助 | `PostJson` / `GetJson` / ensure 变体 | 非流式一次体方便；流式场景少用 ensure 整包 |
| TLS / 代理 / Bearer | `WithTLSContext` / `WithProxyUrl` / `WithBearerAuth` | 生产网关 |
| H1 / H2 | impl 注册表 | 门面不强迫感知版本 |
| 可测注入 | `NewHttpClient(ATransport)` | mock transport 门测友好 |
| SSE **写** | `StartSSE` / `ISSEEventWriter` | **服务端**推事件；CONTRACT 写明非 EventSource 客户端 |

权威细节：`nextPas/core/docs/http/CONTRACT.md`、`README.md`。

---

## 4. 缺口与归属

| 缺口 | 严重度 | 建议归属 | 说明 |
|------|--------|----------|------|
| **SSE 客户端解析**（`data:` / event / id 行状态机） | **高（Phase 2）** | 优先 **反哺** `nextpas.core.http`（如 `ParseSSE` / `ISSEEventReader` over `IReader`）；短期可放 provider 内但标反哺候选 | core 明确 non-goal 是「不是 EventSource 客户端」→ 产品化后应反哺 |
| OpenAI / Claude **帧→Part** 映射 | 中 | **code888.provider** | agent/协议语义，不进 core |
| LLM 语义错误（401/429/上下文超长） | 中 | **code888.provider** | 在 HTTP status + body 上包装 |
| `TStream` vs `IReader` 抽象对齐 | 低–中 | provider 适配层 | CONTRACT 写 TStream；实现可桥 IReader/自有流 |
| 默认读超时 vs 长 SSE | 中 | 使用约定 | 文档：流式请求显式 `WithTimeout(0)` 或大超时 + Cancel |
| 整包 `GetString` 吃掉流 | 低 | 规范 | 流式路径禁止 ensure 整 body API |
| H3 | 低 | core 路线图 | 非 code888 阻塞 |

---

## 5. 按 Phase 怎么用

### Phase 1（S2 FakeProvider）

```text
不需要 NewHttpClient。
Fake 直接产出「类流」对象（内存队列 / 假 IReader / 自有 TStream）。
形状尽量接近「增量 text delta」，方便 Phase 2 换真实现。
```

### Phase 2（D28）

```text
1. NewHttpClient + Bearer + BaseURL
2. POST JSON（非流式请求体即可）
3. 读 Resp.Body（IReader），循环读行/块
4. 【缺口】解析 SSE → 事件
5. 映射为 Part/delta → 交给 runtime
6. CancelToken 与 runtime.Cancel 挂钩
7. mock：注入 IHttpTransport 或本地 mock server
```

**Claude / OpenAI** 差异只在 URL、头、JSON 与事件 JSON 形状（provider 内），共享「读 body + SSE 状态机」。

---

## 6. 反哺候选清单（给 nextPas/core）

| ID | 候选 | 动机 | 建议优先级 |
|----|------|------|------------|
| H1 | **SSE client reader** over `IReader` | 多厂商 LLM、多项目复用；避免各业务自写易碎解析 | **解码器 DONE**：整包 `ParseSSE`（P9，core `8bac11718`）+ 增量 `TSSEFeeder`（刀 61，merge `acff5fd9d`）；余下为 IReader 便利包装（并 H3） |
| H2 | 文档示例：长 SSE + Timeout(0) + Cancel | 降踩坑 | P1 |
| H3 | 可选：`Send` 后按 `Content-Type: text/event-stream` 的便利包装 | 糖，非必须 | P2 |

反哺流程：[`../nextpas-core-bridge.md`](../nextpas-core-bridge.md) §5–§6。

---

## 7. 对 code888 的直接建议

1. **P1 开干不等人**：Fake 零 HTTP。  
2. **P2 前**决定：SSE 解析放 core（推荐）还是 provider 临时 + 反哺 issue。  
3. provider 错误：`EHttpError` → 传输；HTTP 4xx/5xx body → LLM 错误类型（D28 §6.3）。  
4. 门测：继续 **mock transport**，与 core 可测性一致。  
5. 不要用 `StartSSE` 做客户端。

---

## 8. 相关

| 文档 | 用途 |
|------|------|
| [phase1.md](../archive/plans/phase1.md) | P1 DoD |
| [core-tui-gap.md](./core-tui-gap.md) | TUI 对照 |
| [../provider/CONTRACT.md](../provider/CONTRACT.md) | D18/D22/D28 |
| [../nextpas-core-bridge.md](../nextpas-core-bridge.md) | 依赖与反哺 |
| `nextPas/core/docs/http/CONTRACT.md` | core 权威 |
