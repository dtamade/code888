# code888 文档地图

> **公理**：code888 长在 **nextpas.core** 上。决策：**D1–D28**（[`design-conventions.md`](./design-conventions.md) §0 / §7）。  
> **开发进度 / 下一刀：** [`plans/ROADMAP.md`](./plans/ROADMAP.md)。

## 先读顺序

1. [`plans/ROADMAP.md`](./plans/ROADMAP.md) — **现在做到哪、下一刀**  
2. [`design-conventions.md`](./design-conventions.md) — **§0 公理** + D1–D28  
3. [`nextpas-core-bridge.md`](./nextpas-core-bridge.md) — 如何 uses core / 反哺  
4. [`module-registry.md`](./module-registry.md) — 模块 × core facade  
5. [`architecture/overview.md`](./architecture/overview.md) — 两层 + 五平面  
6. 当前 Phase 详文：[`plans/phase1x.md`](./plans/phase1x.md)（NEXT）· [`plans/phase2.md`](./plans/phase2.md)  
7. 已完成：[`plans/phase0.md`](./plans/phase0.md) · [`plans/phase1.md`](./plans/phase1.md)  
8. 专题：[`plans/vendor-protocols.md`](./plans/vendor-protocols.md) · [`core-http-gap.md`](./plans/core-http-gap.md) · [`core-tui-gap.md`](./plans/core-tui-gap.md) · [`env-secrets-draft.md`](./plans/env-secrets-draft.md)  
9. [`plans/discussion-roadmap.md`](./plans/discussion-roadmap.md) — **定型档案**（非进度）  
10. [`reference-codebases.md`](./reference-codebases.md) — 可选灵感（非依赖）  

仓库根：[`../README.md`](../README.md)。

## plans/ 目录

| 文件 | 角色 |
|------|------|
| **[ROADMAP.md](./plans/ROADMAP.md)** | **开发主路线图（前向权威）** |
| [phase0.md](./plans/phase0.md) | 文档基线 DONE |
| [phase1.md](./plans/phase1.md) | 空壳竖切 DONE |
| [phase1x.md](./plans/phase1x.md) | 落盘 NEXT |
| [phase2.md](./plans/phase2.md) | Provider mock 计划 |
| [discussion-roadmap.md](./plans/discussion-roadmap.md) | 定型史档案 |
| [vendor-protocols.md](./plans/vendor-protocols.md) | 协议适配器登记 |
| [core-http-gap.md](./plans/core-http-gap.md) / [core-tui-gap.md](./plans/core-tui-gap.md) | core 缺口 |
| [env-secrets-draft.md](./plans/env-secrets-draft.md) | 密钥 env 草案 |

## 模块四件套

每个模块目录：`README` · `CONTRACT` · `ARCHITECTURE` · `tests/focused-gate`。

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
| tui | [`tui/`](./tui/) | D10, **D27** |
| cli | [`cli/`](./cli/) | **D22**, **D23** |
| server | [`server/`](./server/) | **D24** |

## 权威优先级

**决策 / API：**

1. 模块 **CONTRACT**  
2. **design-conventions §0 / §7**  
3. **ARCHITECTURE**  
4. **README**  
5. **focused-gate**  

**实现进度 / 下一刀：**

1. **[`plans/ROADMAP.md`](./plans/ROADMAP.md)**  
2. 当前 `phaseN.md`  
3. 模块文档中的 Phase 口述（冲突时以上游为准）

## 维护备忘

- **下一刀 / Phase 状态** → 只改 ROADMAP  
- 新决策 → §7 + CONTRACT + discussion-roadmap 档案一行  
- **core 依赖** → module-registry + bridge §4；TC-DEP 见 bridge §7.1  
- **协议适配器** → vendor-protocols 再动 provider  
- 测试 **nextpas.core.test**；基准 **nextpas.core.bench**  
