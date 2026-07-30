# provider — 大模型语义出站

> **对外说话**；必须说回 protocol。  
> 真源：[CONTRACT.md](CONTRACT.md) · [ARCHITECTURE.md](ARCHITECTURE.md)

## 要点

- `ChatCompletion` → **ILLMCompletion** → **StreamDelta**（禁止公开 raw body 流）  
- **映射附录（实现必遵）：**  
  - [mappings/openai-compat.md](./mappings/openai-compat.md)  
  - [mappings/anthropic-messages.md](./mappings/anthropic-messages.md)  
- 工具 JSON **在适配器内**按 index 拼装  
- Fake/Replay 与真适配同一形状；默认 mock、无公网 CI  

## 先读

1. CONTRACT  
2. protocol CONTRACT（StreamDelta / Usage / FinishReason）  
3. 上述 mappings  
4. ARCH 状态机  
5. focused-gate  

## 相关

protocol · vendor-protocols · phase2 · core-http-gap · ROADMAP M3  
