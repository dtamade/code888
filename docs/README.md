# code888 文档地图

> **公理**：code888 长在 **nextpas.core** 上。决策：**D1–D28**（[`design-conventions.md`](./design-conventions.md) §0 / §7）。
## 先读顺序

1. [`design-conventions.md`](./design-conventions.md) — **§0 公理（core 底座）** + D1–D28  
2. [`nextpas-core-bridge.md`](./nextpas-core-bridge.md) — **如何 uses core** / 反哺  
3. [`module-registry.md`](./module-registry.md) — 模块 × **core facade**  
4. [`architecture/overview.md`](./architecture/overview.md) — 两层+五平面  
5. [`plans/phase0.md`](./plans/phase0.md) / [`phase1.md`](./plans/phase1.md) — 阶段  
6. [`plans/vendor-protocols.md`](./plans/vendor-protocols.md) — LLM **自写协议**登记（无 SDK）  
7. [`plans/core-http-gap.md`](./plans/core-http-gap.md) · [`core-tui-gap.md`](./plans/core-tui-gap.md) — core 能力对照  
8. [`reference-codebases.md`](./reference-codebases.md) — **可选** grok/codex 灵感（非依赖）  

仓库根另有简版 [`../README.md`](../README.md)。

## 模块四件套

每个模块目录：`README`（导航）· `CONTRACT`（API/不变量）· `ARCHITECTURE`（数据流）· `tests/focused-gate`（门测）。

| 模块 | 路径 | 关键决策 |
|------|------|----------|
| protocol | [`protocol/`](./protocol/) | D5–D7, **D20** |
| runtime | [`runtime/`](./runtime/) | D1, **D21** |
| session | [`session/`](./session/) | **D19**, D21 |
| workspace | [`workspace/`](./workspace/) | D15–D16, D26 |
| └ git | [`workspace/git/`](./workspace/git/) | D11 |
| └ worktree | [`workspace/worktree/`](./workspace/worktree/) | D12–D14, **D26** |
| └ permission | [`workspace/permission/`](./workspace/permission/) | D6, D25 |
| tools | [`tools/`](./tools/) | D2, **D25** |
| hooks | [`hooks/`](./hooks/) | 扩展点 |
| config | [`config/`](./config/) | D9 |
| provider | [`provider/`](./provider/) | D18, **D22**, **D28** |
| tui | [`tui/`](./tui/) | D10, **D27**（core.tui）；灵感附录可选 DESIGN-FROM-GROK |
| cli | [`cli/`](./cli/) | **D22**, **D23** |
| server | [`server/`](./server/) | **D24** |

## 权威优先级

1. 模块 **CONTRACT**  
2. **design-conventions §7**（跨模块 Dn）  
3. **ARCHITECTURE**  
4. **README**  
5. **focused-gate**  

冲突时以上游为准，并回写下游。

## 维护备忘

- 新决策：写入 §7 + 对应 CONTRACT + discussion-roadmap +（如收口）phase0  
- 导航层（README/ARCH）须在 CONTRACT 大改后同步，避免过时 Dn 引用  
- **core 依赖**：改 `uses` 先改 [`module-registry.md`](./module-registry.md) + [`nextpas-core-bridge.md`](./nextpas-core-bridge.md) §4；TC-DEP 交叉表见 bridge §7.1  
- **协议适配器**：改 [`plans/vendor-protocols.md`](./plans/vendor-protocols.md) 再动 provider  
- **truth level**：以 module-registry 为准；模块 README 勿写过期 draft
