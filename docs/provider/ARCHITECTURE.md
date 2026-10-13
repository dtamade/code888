# provider ARCHITECTURE.md

> 契约真源：[CONTRACT.md](CONTRACT.md)  
> 映射：[mappings/openai-compat.md](./mappings/openai-compat.md) · [mappings/anthropic-messages.md](./mappings/anthropic-messages.md) · [mappings/opencode-gateway.md](./mappings/opencode-gateway.md)

## 1. 位置

```text
runtime → TLLMProvider → 适配器 → core.http → vendor
                ↓
         StreamDelta only
```

## 2. 分层

| 层 | 内容 | 序列化 |
|----|------|--------|
| 门面 | TLLMProvider, Registry, ELLMError | 接口 |
| 适配器 | wire 编解码、SSE、拼装 | 私有 |
| 传输 | IHttpClient | local only |
| 域 | protocol 类型 | portable |

结构图（runtime 只见门面；适配器自写 wire，传输唯一 core.http）：

```mermaid
flowchart LR
    RT["runtime（只经 TLLMProvider 门面）"]
    REG["Provider 注册表（RegisterProvider / ResolveProvider）"]
    FAKE["fake（脚本回复，测试/默认）"]
    REPL["replay（预置 delta 回放）"]
    OA["openai（completions 流式/非流式）"]
    AN["anthropic（messages + content_block）"]
    HTTP["nextpas.core.http"]
    PROTO["protocol 类型（Message/ToolSpec/StreamDelta）"]
    SSE["ParseSSE（core 读端）"]

    RT --> REG
    REG --> FAKE
    REG --> REPL
    REG --> OA
    REG --> AN
    GW["gateway纯面（Classify/verdict，无执行/无调度）"]
    REG --> GW
    GW -.-> OA（换址复用 openai_compat；执行仍沿名单链，GW-T5 defer 书面）
    OA --> HTTP
    AN --> HTTP
    OA --> SSE
    AN --> SSE
    RT --> PROTO
    FAKE --> PROTO
    REPL --> PROTO
    OA --> PROTO
    AN --> PROTO
```

## 3. 适配器内：工具流状态机（学 grok + opencode）

```text
on tool chunk:
  bucket[index] ||= { id, name, args: "" }
  if first time: emit tool_use_start
  if id/name: update bucket
  if args frag: args += frag; emit tool_use_delta
on stream end / tool_calls finish:
  for each bucket: parse args JSON → emit tool_use_end
  emit message_end(reason, usage)
```

Anthropic：用 content_block 生命周期映射到同一 start/delta/end（见 anthropic 附录）。

**runtime 禁止**维护 index 桶。

## 4. 业界对照

| | codex | opencode | grok | code888 |
|--|-------|----------|------|---------|
| 映射组织 | api 层 | **protocols/*.ts 分文件** | types + stream 实现 | **mappings/*.md + 适配器 unit** |
| 流上送 | 事件 | **LLM.Event 全谱** | chunk | **StreamDelta 完备折叠** |
| 结束 | — | finish+usage | finish_reason+usage | **message_end** |
| 注册 | 配置 | 值 | 配置 | **Registry.Resolve** |

## 5. 建议 unit 布局

```text
code888.provider
code888.provider.fake / .replay
code888.provider.openai   // 实现 mappings/openai-compat
code888.provider.anthropic
```

## 6. 相关

CONTRACT · README · focused-gate · vendor-protocols · core-http-gap · protocol CONTRACT  
