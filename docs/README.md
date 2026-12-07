# code888 文档地图

> **双公理**：① **Pascal 旗舰** agent；② 长在 **nextpas.core** 上。  
> **设计方法**：关键决策对照 **codex · opencode · grok-build · deepseek-harness · t3code** 择优（[`design-conventions.md`](./design-conventions.md) §0）。  
> **进度 / 下一刀：** [`plans/ROADMAP.md`](./plans/ROADMAP.md)。

## 用户入口（0.2.0 Local GA）

- [快速开始](./user/quickstart.md) · [安装](./user/install.md) · [升级](./user/upgrade.md) · [排障](./user/troubleshooting.md)
- [隐私](./privacy.md) · [安全策略](../SECURITY.md)
- 当前发布契约：[RELEASE-0.2.0](./plans/RELEASE-0.2.0.md)

## 先读顺序（开发者）

1. [`../AGENTS.md`](../AGENTS.md) — 开工纪律  
2. [`plans/ROADMAP.md`](./plans/ROADMAP.md) — 现在做到哪、下一刀  
3. [`design-conventions.md`](./design-conventions.md) — **§0 双公理 + 对照方法论** + D1–D37  
4. [`reference-codebases.md`](./reference-codebases.md) — **五仓对照索引（设计强制）**  
5. [`nextpas-core-bridge.md`](./nextpas-core-bridge.md) — 如何 uses core / 反哺  
6. [`module-registry.md`](./module-registry.md) — 模块 × core facade  
7. [`architecture/overview.md`](./architecture/overview.md) — 两层 + 五平面  
8. 当前进度：[`plans/ROADMAP.md`](./plans/ROADMAP.md) §1.3（当前站位）/ §2（Phase 表）  
9. 专题：vendor-protocols / core-*-gap / env-secrets  
10. 用户视角：[`user-guide.md`](./user-guide.md)（快速入门/命令/退出码）  
11. 术语与编号：[`glossary.md`](./glossary.md)（D/M/S 编号 + 缩写）  
12. 测试体系：[`testing.md`](./testing.md)（测试方法；套件/条目数以 ROADMAP §8 为唯一记录，本页不写死数字）  
13. 交接摘要：[`handover.md`](./handover.md)（**非进度权威**；状态以 ROADMAP §1.3/§8 为准）  
14. [`plans/discussion-roadmap.md`](./plans/discussion-roadmap.md) — 定型档案（非进度）  

仓库根：[`../README.md`](../README.md)。

## plans/ 目录

| 文件 | 角色 |
|------|------|
| **[ROADMAP.md](./plans/ROADMAP.md)** | **开发主路线图（前向权威）** |
| [phase0.md](./archive/plans/phase0.md) | 文档基线 DONE |
| [phase1.md](./archive/plans/phase1.md) | 空壳竖切 DONE |
| [phase1x.md](./plans/phase1x.md) | 落盘 DONE |
| [phase2.md](./plans/phase2.md) | Provider mock DONE（D28） |
| [discussion-roadmap.md](./plans/discussion-roadmap.md) | 定型史档案 |
| [vendor-protocols.md](./plans/vendor-protocols.md) | 协议适配器登记 |
| [core-http-gap.md](./plans/core-http-gap.md) / [core-tui-gap.md](./plans/core-tui-gap.md) | core 缺口 |
| [env-secrets-draft.md](./plans/env-secrets-draft.md) | 密钥 env 草案 |
| [surpass-gap-plan.md](./archive/plans/surpass-gap-plan.md) | 追赶与超越分刀排期 + 18 刀收口记录（档案） |
| [surpass-final.md](./archive/plans/surpass-final.md) | **完整整改超越计划 FINAL（验收口径 + 防退化契约，档案）** |
| [remediation-grok-gap-plan.md](./archive/plans/remediation-grok-gap-plan.md) | 对标 grok-build 残留差距整改 Plan（K1–K5 可执行，不重复 18 刀，档案） |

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
| └ worktree.util | [`workspace/worktree.util/`](./workspace/worktree.util/) | 无状态工具函数；Truth source-contract |
| └ worktree.store | [`workspace/worktree.store/`](./workspace/worktree.store/) | 注册表持久化；Truth source-contract |
| └ permission | [`workspace/permission/`](./workspace/permission/) | D6, D25 |
| tools | [`tools/`](./tools/) | D2, **D25** |
| hooks | [`hooks/`](./hooks/) | 扩展点 |
| config | [`config/`](./config/) | D9 |
| provider | [`provider/`](./provider/) | D18, **D22**, **D28** |
| tui | [`tui/`](./tui/) | D10, **D27**；专题 15 文件分类索引见 `tui/README.md` §6（活跃/历史/进程存档） |
| cli | [`cli/`](./cli/) | **D22**, **D23** |
| server | [`server/`](./server/) | **D24** |
| shared | [`shared/`](./shared/) | 纯函数底座；Truth source-contract |
| version | [`version/`](./version/) | 纯常量单源；Truth source-contract |
| promptlib | [`promptlib/`](./promptlib/) | 内置提示词库；Truth source-contract |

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
- **测试计数唯一法** → tests/*.lpr 的 `T.Test(` 注册条目数（N passed=通过用例数非断言数）；全量 make test 当日写「X 套件 / Y 条目」→ ROADMAP §8；本页与根 README 不复制数字（规范见 design-conventions §6.3）  
- **新增/移动/归档文档** → 同步本页 + tui/README §6 索引 + make docs-check  
- **归档纪律** → 一律 git mv；批次映射登记 `archive/README.md`（含事件日志：日期+批次+映射）  

## 档案（archive/）

历史执行产物，**非权威**（权威 = ROADMAP §8 修订 + 本页上游文档）。供回溯「当时怎么想/怎么改」。

| 目录 | 内容 | 使用 |
|------|------|------|
| [`archive/superpowers/specs/`](./archive/superpowers/specs/) | 单刀设计规格（按日期-主题命名） | 查设计动机 |
| [`archive/superpowers/plans/`](./archive/superpowers/plans/) | 单刀执行计划 | 查落地步骤 |
| [archive/README.md](./archive/README.md) | 分区规则 + 原路径→新路径映射表 + 事件日志 | 查归档批次 |

## 术语 / 用户入口

| 文档 | 用途 |
|------|------|
| [`glossary.md`](./glossary.md) | 术语表：D1–D37 / M1–M14 / S 编号 / 缩写 |
| [`user-guide.md`](./user-guide.md) | 用户手册：构建 / 命令 / 退出码 / 快速上手 |
