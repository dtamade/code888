# protocol — agent 域模型

> **内部语言**（Message / Part / Event / StreamDelta / Usage）  
> 真源：[CONTRACT.md](CONTRACT.md) · 对照与流图：[ARCHITECTURE.md](ARCHITECTURE.md)

## 要点

- 与 **provider** 分离：本模块无 HTTP、无厂商  
- Part **kind** 标签；工具 **只在 parts**  
- 流式：**StreamDelta 完备最小集**（含 tool_use 生命周期、message_end、Usage、FinishReason）  
- 三仓择优与 **codex 取舍表**见 CONTRACT §8–§9  

## 先读

1. CONTRACT（尤其 §2.6–2.8）  
2. ARCH §3 对照  
3. [../provider/mappings/](../provider/mappings/)（看 delta 如何从 wire 来）  
4. focused-gate  

## 相关

provider · session · ROADMAP M1 · reference-codebases  
