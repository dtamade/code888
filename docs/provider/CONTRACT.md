# provider CONTRACT.md

> code888/provider — 大模型**语义出站门面**（旗舰）  
> 决策 **D18 / D22 / D28**；传输唯一 **nextpas.core.http**  
> 域模型唯一 **protocol**（Message / ToolSpec / StreamDelta）；**禁止**平行 TLLMMessage 长期双轨。

## 1. 模块职责

### 1.1 定位

`TLLMProvider` 是 code888 对大模型的**唯一语义通讯门面**（agent 出站通道之一，D18）。  

- **是**：厂商线协议适配、SSE/帧解析、映射为 **protocol.StreamDelta**、模型列表、密钥内存注入  
- **不是**：通用 HttpClient、session 存储、工具执行、权限裁决、UI  

### 1.2 与 protocol

```text
runtime ──TLLMProvider──► provider 适配器 ──core.http──► vendor API
                              │
                              └── 解析后只上送 protocol.StreamDelta
                                    runtime 组装 protocol.Message
```

| 规则 | |
|------|--|
| 入站消息 | **`array of protocol.TMessage`** |
| 工具声明 | **`array of protocol.TToolSpec`**（供模型看 schema；不执行） |
| 出站流 | **`ILLMCompletion` → protocol.TStreamDelta** |
| 原始 HTTP body | **仅适配器私有**；禁止作为对上 API |

### 1.3 实现形态

```text
TLLMProvider
  └── 自写适配器（openai_compat / anthropic_messages / fake / replay / …）
        └── nextpas.core.http + nextpas.core.json
```

无 Pascal 厂商 SDK；登记见 [`../plans/vendor-protocols.md`](../plans/vendor-protocols.md)。

---

## 2. 公开 API

### 2.1 完成选项

```pascal
type TCompletionOptions = record
  Model       : string      // 必填（或 Resolve 时绑定的默认模型，须文档化）
  Temperature : Double      // 可选；NaN/哨兵 = 默认
  MaxTokens   : Integer     // 0 = 默认
  // 可扩展字段须保持后向兼容；vendor 私有项不进此公开 record（后相 providerOptions 映射表）
end;
```

### 2.2 完成流

```pascal
type ILLMCompletion = interface
  ['{…}']  // 实现期分配稳定 GUID
  function  NextDelta(out Delta: TStreamDelta): Boolean;
    // True=得到一条；False=正常结束（已发 message_end 或等价）
  procedure Cancel;
    // 协作取消；随后 NextDelta 以 error 或 False 结束
  function  LastError: ELLMError; // 无错可为 nil
end;
```

**禁止**将未解析的 `Classes.TStream`（HTTP body）作为 `TLLMProvider` 的公开返回类型。  
适配器 **内部**可读 `IHttpResponse.Body` 流。

### 2.3 门面

```pascal
type TLLMProvider = interface
  procedure SetAPIKey(const Key: string);
  procedure SetBaseURL(const URL: string);
  function  ChatCompletion(
    const Messages: array of TMessage;      // protocol
    const Tools: array of TToolSpec;        // protocol
    const Options: TCompletionOptions
  ): ILLMCompletion;
  function GetModels: specialize TArray<TLLMModel>;
end;

type TLLMModel = record
  Id          : string
  DisplayName : string
end;
```

| 方法 | 契约 |
|------|------|
| SetAPIKey | 仅内存；**不**落盘 |
| SetBaseURL | 覆盖端点（兼容网关） |
| ChatCompletion | 返回 **ILLMCompletion**；内容为 **StreamDelta** |
| GetModels | 可见模型列表（可固定/可拉取；CI 默认不公网） |

### 2.4 注册表（正式契约）

```pascal
procedure RegisterProvider(const Name: string; const Provider: TLLMProvider);
function  ResolveProvider(const Name: string): TLLMProvider;
  // 未注册 → 明确异常/错误，禁止静默 nil
function  ProviderRegistered(const Name: string): Boolean;
procedure ClearProviderRegistry; // 测试用
```

启动路径：config/env 给出名 → `ResolveProvider` → `SetAPIKey` / `SetBaseURL` → 交给 runtime。  
**拒绝**隐式全局「当前 provider」无 Resolve（与 opencode「值优于隐式全局」一致的是：**显式解析**；我们保留具名 Registry 以适配 Pascal 进程模型）。

---

## 3. 通信层（D18）

### 3.1 唯一管道

- 适配器内部 `uses nextpas.core.http` + `json`  
- SSE/事件：**读 body**，自写解析 → StreamDelta（core `StartSSE` 为服务端写，见 core-http-gap）  
- 缺口优先 **反哺 core.http**，禁止 fphttpclient/Indy/SDK 正式路径  

### 3.2 谁可碰 HTTP

| 模块 | core.http |
|------|-----------|
| provider 实现 | **允许**（私有） |
| runtime / session / cli / tui | **禁止**；只认 TLLMProvider |
| tools | 仅 Tool 语义需要时实现内允许 |

### 3.3 可序列化 vs 执行（学 opencode）

| 可序列化（portable） | 进程内执行（非序列化） |
|----------------------|------------------------|
| TMessage / TToolSpec / TCompletionOptions / TStreamDelta / TLLMModel | IHttpClient、活连接、ILLMCompletion 实例 |

---

## 4. 错误

```pascal
type TLLMErrorCode = (
  lecUnauthorized,      // 401
  lecRateLimited,       // 429
  lecContextOverflow,
  lecProtocolMalformed, // 厂商 JSON/SSE 无法映射
  lecCancelled,
  lecTransport,         // 已从 EHttp 包装或并列
  lecOther
);

// ELLMError：公开；携带 Code + Message；可链式保留 EHttpError
```

| 层 | 例 |
|----|-----|
| core.http | 超时、连接、TLS → 可包装为 lecTransport |
| provider | 401/429/溢出/畸形 → ELLMError |
| runtime | 未 Bind、状态机拒绝（非本模块） |

---

## 5. 测试桩（D22）

| 名 | 行为 |
|----|------|
| **fake** | 无网络；按脚本产出 StreamDelta |
| **replay** | 无网络；从夹具重放 delta/帧 |

不变量：完整四方法；CI **默认无公网**；与真适配器 **同一** ILLMCompletion 形状。

---

## 6. 真供应商（D28）

| 注册名 | 协议 | Phase |
|--------|------|-------|
| `openai_compat` | Chat Completions + SSE | **2 必达** |
| `anthropic_messages` | Messages + 官方流 | **2 必达** |
| 其它 | 见 vendor-protocols | 后移 / BaseURL 兼容 |

冻结：

1. vendor **内**解析；runtime **不**见 raw SSE  
2. 映射 protocol：text 必达；thinking 若有则 thinking_delta；tool_use 可出现在流中 **不执行**  
3. Phase 2：**无工具执行闭环** chat  
4. Cancel 与 runtime.Cancel 协作  

---

## 7. 不变量

1. 单一 TLLMProvider 门面  
2. 域类型只来自 protocol  
3. 对外流只 StreamDelta  
4. 密钥不落盘  
5. 唯一传输 core.http  
6. 无 code888 公开 HttpClient  
7. 通用 HTTP 能力反哺 core  

---

## 8. 开发契约

- 改前读本文 + protocol CONTRACT + bridge §4.1  
- 新增供应商：适配器 + Register + vendor-protocols 行 + gate  
- 实现可分期：文档领先；代码 M3 对齐（P1 Fake 须迁到 StreamDelta）  
- 测试：`nextpas.core.test`；`make test-provider`（规划名）  

---

## 9. 相关

| 文档 | |
|------|--|
| [ARCHITECTURE.md](ARCHITECTURE.md) | 对照与分层 |
| [README.md](README.md) | 导航 |
| [tests/focused-gate.md](tests/focused-gate.md) | 门测 |
| [../protocol/CONTRACT.md](../protocol/CONTRACT.md) | Message / StreamDelta |
| [../plans/vendor-protocols.md](../plans/vendor-protocols.md) | 适配器表 |
| [../nextpas-core-bridge.md](../nextpas-core-bridge.md) | D18 |
| [../reference-codebases.md](../reference-codebases.md) | 三仓 |

---

## 10. 业界对照摘要（择优）

| 主题 | codex | opencode | grok-build | **code888** |
|------|-------|----------|------------|-------------|
| 门面 | API client 多形态 | LLM generate/stream/turn；portable vs local | 产品内 HTTP+collect | **TLLMProvider + ILLMCompletion** |
| 注册 | 配置驱动 | 值导入、弱全局 | 产品配置 | **显式 Registry** |
| 流 | 类型事件 | stream 原语 | SSE 字节收集 | **StreamDelta 上送** |
| 多厂商 | OpenAI 重 | 多 provider | 兼容网关 | **自写适配 + BaseURL** |
| 非目标 | — | 不做 session/权限 | — | **同：不做 session/tools 执行** |

**拒绝：** 公开 raw `TStream`；runtime 解析 SSE；平行 TLLMMessage 双域模型；厂商 SDK。
