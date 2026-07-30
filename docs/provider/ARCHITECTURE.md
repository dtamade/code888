# provider ARCHITECTURE.md

> code888/provider — 供应商适配架构（旗舰）  
> 契约真源：[CONTRACT.md](CONTRACT.md)

## 1. 模块位置

```text
Runtime (Inferring)
    ↓  只认 TLLMProvider
Provider 门面 + Registry
    ↓
适配器 fake | replay | openai_compat | anthropic_messages | …
    ↓  私有
nextpas.core.http + json
    ↓
外部 LLM HTTP API
```

**上：** runtime（唯一主消费者）  
**旁：** config 提供名与密钥（不存 key 于 provider）  
**下：** core.http；**域类型**只来自 protocol  

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 统一门面 | TLLMProvider |
| 注册解析 | Register / Resolve |
| 完成流 | ChatCompletion → ILLMCompletion → StreamDelta |
| 模型列表 | GetModels |
| 线协议 | 自写 OpenAI/Anthropic/… |
| 错误 | ELLMError 分层 |

**禁止：** 持久化 key；公开 HttpClient；执行 tools；runtime 见 raw SSE；平行域模型。

## 3. 业界对照（强制 · §0.3）

| 主题 | codex | opencode | grok-build | **code888** |
|------|-------|----------|------------|-------------|
| 抽象分层 | protocol 与 api client 分 crate | LLM：**portable 数据** vs **local 执行**；generate/stream/turn | HTTP + responses 收集在产品壳 | **门面接口 + 适配器**；Message/Delta portable，HttpClient local |
| 注册 | 配置选 backend | 值导入、避免隐式全局单例 | 产品配置 | **显式 Registry.Resolve**（适合 Pascal 进程） |
| 流上送 | 类型化事件 | stream 原语 | 字节/SSE 再 collect | **只上送 StreamDelta** |
| 多厂商 | OpenAI 生态深 | 多 provider + options | 兼容网关 | **自写适配**；compat BaseURL；无 SDK |
| 错误 | API/协议分层 | classification（如 context-overflow） | — | **ELLMError + Code** |
| 非目标 | — | LLM 包不做 session/permission | — | **同** |

### 3.1 拒绝

- `function ChatCompletion(...): TStream` 当**公开**契约（把 body 当协议）  
- runtime / UI 解析 SSE  
- 长期 `TLLMMessage` ≠ `protocol.TMessage`  
- 厂商 SDK、第二 HTTP 栈  
- 隐式「当前全局 provider」无 Resolve  

### 3.2 借鉴

- **opencode**：数据可序列化、执行不可序列化；流式一等；provider 不做 session  
- **codex**：传输与域模型分离、错误可分  
- **grok**：mock/SSE 测试与真网分离的工程习惯（gate 默认 mock）  

## 4. 内部结构（建议）

```text
code888.provider          — 门面类型、Registry、错误
code888.provider.fake     — D22
code888.provider.replay   — D22
code888.provider.openai   — openai_compat（M3/P2）
code888.provider.anthropic
```

适配器私有：

```text
BuildRequest(Messages, Tools, Options) → HTTP
ReadBody / ParseSSE → TStreamDelta
```

## 5. 数据流

```text
ChatCompletion(protocol.Messages, ToolSpecs, Options)
  → (适配器) 映射 wire JSON
  → core.http 出站
  → 读流、解析
  → NextDelta 送出 text_delta / …
  → message_end
runtime 组装 TMessage(role=assistant, parts=…)
  → 不 uses http
```

```mermaid
sequenceDiagram
  participant RT as runtime
  participant PV as TLLMProvider
  participant AD as 适配器
  participant H as core.http
  RT->>PV: ChatCompletion(Messages, Tools, Options)
  PV->>AD: 委托
  AD->>H: Request
  H-->>AD: Body 流
  loop
    AD-->>RT: NextDelta(StreamDelta)
  end
  RT->>RT: 组装 TMessage
```

## 6. 与 config / runtime

| 路径 | 行为 |
|------|------|
| 启动 | config/env → 名+key+baseURL → Resolve → Set* → runtime.SetProvider |
| Turn | runtime 只 NextDelta；Cancel 联动 completion.Cancel |
| 刷新配置 | 可 Resolve 新实例；旧 completion Cancel |

## 7. 不变量

1. 对外无 raw body 流  
2. 对内可 http stream  
3. Fake 与真适配同一 ILLMCompletion  
4. 默认门测无公网  
5. 通用 HTTP 能力反哺 core  

## 8. 相关

- [CONTRACT.md](CONTRACT.md) · [README.md](README.md) · [tests/focused-gate.md](tests/focused-gate.md)  
- [../protocol/CONTRACT.md](../protocol/CONTRACT.md)  
- [../plans/vendor-protocols.md](../plans/vendor-protocols.md)  
- [../plans/core-http-gap.md](../plans/core-http-gap.md)  
