# provider — 大模型语义出站

> **状态**：M3 DONE（D28） · 门测 `make test-provider` · 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../plans/ROADMAP.md`](../plans/ROADMAP.md) §1.3
> **对外说话**；必须说回 protocol。  
> 真源：[CONTRACT.md](CONTRACT.md) · [ARCHITECTURE.md](ARCHITECTURE.md)

## 要点

- `ChatCompletion` → **ILLMCompletion** → **StreamDelta**（禁止公开 raw body 流）  
- **映射附录（实现必遵）：**  
  - [mappings/openai-compat.md](./mappings/openai-compat.md)  
  - [mappings/anthropic-messages.md](./mappings/anthropic-messages.md)  
  - [mappings/opencode-gateway.md](./mappings/opencode-gateway.md)（兼容网关，复用 openai_compat 换址）
  - grok 走 `openai_compat` 换址（不新开映射文件；见 `vendor-protocols` R7 注记）
- 工具 JSON **在适配器内**按 index 拼装  
- Fake/Replay 与真适配同一形状；默认 mock、无公网 CI  
- `code888 models [--provider] [--format plain|json]`（A03a）读 `code888.provider.catalog` 的 builtin 表（10 注册名→7 canonical 族；context/max output/effort/能力/USD 价格/来源/默认）；**未知模型继续透传（LR-61）**，catalog 只做展示/能力位，不做路由门；provider `/models` 刷新归 0.4（A03b）。

## 先读

1. CONTRACT  
2. protocol CONTRACT（StreamDelta / Usage / FinishReason）  
3. 上述 mappings  
4. ARCH 状态机  
5. focused-gate  

## 相关

protocol · vendor-protocols · phase2 · core-http-gap · ROADMAP M3  
