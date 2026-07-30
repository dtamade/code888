# protocol/README.md

> code888/protocol — **agent 域模型**（全仓共用语言）  
> 旗舰契约：[CONTRACT.md](CONTRACT.md) · 架构/对照：[ARCHITECTURE.md](ARCHITECTURE.md)

## 1. 一句话

**protocol 定义「我们内部聊什么」**（Message / Part / Event / StreamDelta）；  
**不**定义 OpenAI/Anthropic 的 HTTP 线协议（那是 [provider](../provider/README.md)）。

## 2. 职责

| 做 | 不做 |
|----|------|
| 纯数据类型与序列化纪律 | IO / HTTP / git / chdir |
| Part 五件套 + Role 枚举 | 状态机、工具执行、权限引擎 |
| StreamDelta 流式面 | 厂商 SSE 解析 |
| Event 稳定 kind | 落盘实现（session） |

依赖：**只朝内**；可 `uses` nextpas.core.json 表示。  
**禁止** depends provider/runtime/session/…。

## 3. 与 provider

```text
provider ──映射──► protocol.StreamDelta / Message
protocol 绝不 depends provider
```

详见 CONTRACT §1.2 与 ARCH §3 三仓对照。

## 4. 先读

1. [CONTRACT.md](CONTRACT.md)  
2. [ARCHITECTURE.md](ARCHITECTURE.md) §3 对照  
3. [tests/focused-gate.md](tests/focused-gate.md)  
4. 实现：`src/code888.protocol.pas`（须对齐文档；文档领先时可暂落后）  

## 5. 相关

| 文档 | |
|------|--|
| [../provider/](../provider/) | 供应商适配 |
| [../session/](../session/) | Event 落盘 |
| [../plans/ROADMAP.md](../plans/ROADMAP.md) | M1 主攻 protocol |
| [../reference-codebases.md](../reference-codebases.md) | codex/opencode/grok |
