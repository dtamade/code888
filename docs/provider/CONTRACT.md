# provider CONTRACT.md

> code888/provider — 大模型**语义出站门面**  
> **D18 / D22 / D28**；传输 **nextpas.core.http**  
> 域类型 **只**来自 protocol；映射附录：[`mappings/`](./mappings/)

---

## 1. 职责

### 1.1 定位

`TLLMProvider` = 对大模型的唯一语义通讯门面。  

**是：** 线协议适配、SSE 解析、**StreamDelta** 上送、Registry、模型列表、密钥内存注入。  
**不是：** HttpClient 产品、session、工具执行、权限、UI。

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
4. Fake/Replay 与真适配器 **同一** ILLMCompletion 形状。  
5. 仅 `uses` core.http + core.json；无 SDK。

---

## 2. 公开 API

### 2.1 Options

```pascal
type TCompletionOptions = record
  Model       : string
  Temperature : Double    // 哨兵=默认
  MaxTokens   : Integer   // 0=默认；Anthropic 路径适配器可强制默认值
end;
```

### 2.2 ILLMCompletion

```pascal
type ILLMCompletion = interface
  function  NextDelta(out Delta: TStreamDelta): Boolean;
  procedure Cancel;
  function  LastError: ELLMError;
end;
```

- `NextDelta=False`：正常耗尽（已发 message_end 或等价）。  
- Cancel：协作取消；随后 error 或 message_end(frCancelled)。  
- **禁止**把 raw body 当作本接口。  
- 适配器内部若需缓冲 HTTP body：用 **`nextpas.core.io.IStream`**（`BytesStream` / `ReadAll` 等），**禁止** `Classes.TStream` / `TStringStream`。

### 2.3 TLLMProvider

```pascal
type TLLMProvider = interface
  procedure SetAPIKey(const Key: string);
  procedure SetBaseURL(const URL: string);
  function ChatCompletion(
    const Messages: array of TMessage;
    const Tools: array of TToolSpec;
    const Options: TCompletionOptions
  ): ILLMCompletion;
  function GetModels: specialize TArray<TLLMModel>;
end;

type TLLMModel = record
  Id, DisplayName: string
end;
```

### 2.4 Registry

```pascal
procedure RegisterProvider(const Name: string; const Provider: TLLMProvider);
function  ResolveProvider(const Name: string): TLLMProvider;  // 未注册→明确失败
function  ProviderRegistered(const Name: string): Boolean;
procedure ClearProviderRegistry;
```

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

---

## 5. 桩与真供应商

| 名 | 说明 |
|----|------|
| fake / replay | D22；产出完备 StreamDelta |
| openai_compat | D28；附录 [mappings/openai-compat.md](./mappings/openai-compat.md) |
| anthropic_messages | D28；附录 [mappings/anthropic-messages.md](./mappings/anthropic-messages.md) |

Phase 2：双真适配 mock 绿；**无**工具执行闭环；**无**公网默认 CI。

---

## 6. 不变量

1. 对外只 Delta  
2. 拼装在适配器  
3. message_end 带 reason（usage 尽力）  
4. 密钥不落盘  
5. 无第二 HttpClient / SDK  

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
| [mappings/anthropic-messages.md](./mappings/anthropic-messages.md) | Anthropic 字段级 |
| [../protocol/CONTRACT.md](../protocol/CONTRACT.md) | StreamDelta / Usage |
| [../plans/vendor-protocols.md](../plans/vendor-protocols.md) | 登记表 |
| [../plans/core-http-gap.md](../plans/core-http-gap.md) | SSE 读缺口 |

---

## 9. 三仓对照（加深）

| 主题 | codex | opencode | grok | **code888** |
|------|-------|----------|------|-------------|
| 门面 | 多 client | generate/stream/turn + portable/local | 产品内 collect | **TLLMProvider + ILLMCompletion** |
| 流事件 | 类型事件 | **完整 Event + Usage** | Chunk/ToolCallDelta/FinishReason | **采纳折叠为 StreamDelta 完备集** |
| 协议实现 | api 层 | **protocols/* 分文件映射** | sampling-types wire | **mappings/ 附录** |
| 注册 | 配置 | 值、弱全局 | 配置 | **显式 Registry** |
| 非目标 | — | 不做 session | — | **同** |

**拒绝：** 公开 TStream body；runtime 拼 tool args；无附录的「感觉映射」。
