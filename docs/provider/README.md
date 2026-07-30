# provider/README.md

> code888/provider — 大模型**语义出站**（唯一 LLM 桥梁）  
> 契约：[CONTRACT.md](CONTRACT.md) · 架构/对照：[ARCHITECTURE.md](ARCHITECTURE.md)

## 1. 一句话

**provider 负责「怎么跟外面的模型供应商把话对上」**，并且必须说回 **protocol** 的话（StreamDelta / Message）。  
传输只走 **nextpas.core.http**；**无**厂商 SDK、**无**第二 HttpClient（D18）。

## 2. 职责

| 做 | 不做 |
|----|------|
| TLLMProvider 门面 + Registry | session 落盘、工具执行、权限、UI |
| 自写 openai_compat / anthropic / fake… | 解析 SSE 交给 runtime |
| ChatCompletion → **ILLMCompletion**（Delta） | 公开 raw HTTP `TStream` 当协议 |
| SetAPIKey 内存注入 | 持久化密钥 |

## 3. 核心 API（摘要）

```text
RegisterProvider / ResolveProvider
TLLMProvider.ChatCompletion(Messages, ToolSpecs, Options): ILLMCompletion
ILLMCompletion.NextDelta / Cancel
```

消息与工具类型 = **protocol**（禁止平行 TLLMMessage 长期双轨）。

## 4. 流式边界

```text
Vendor SSE ──(适配器内解析)──► StreamDelta ──► runtime 组装 Message
```

**错误：** runtime 从 body 字节「猜」Part（旧 README 已废止）。

## 5. 先读

1. [CONTRACT.md](CONTRACT.md)  
2. [../protocol/CONTRACT.md](../protocol/CONTRACT.md)（StreamDelta）  
3. [ARCHITECTURE.md](ARCHITECTURE.md) §3 对照  
4. [../plans/vendor-protocols.md](../plans/vendor-protocols.md)  
5. [tests/focused-gate.md](tests/focused-gate.md)  

## 6. 相关

| 文档 | |
|------|--|
| [../nextpas-core-bridge.md](../nextpas-core-bridge.md) | D18 出站 |
| [../plans/phase2.md](../plans/phase2.md) | P2 验收 |
| [../plans/core-http-gap.md](../plans/core-http-gap.md) | SSE 读缺口 |
| [../plans/ROADMAP.md](../plans/ROADMAP.md) | M3 provider |
