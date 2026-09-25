# code888 架构总览

> **双公理**：① **Pascal 旗舰** agent；② 在 **nextpas.core** 上生长语义。  
> **设计**：关键决策对照 codex / opencode / grok-build 择优（非依赖）。  
> 路径与反哺：[`../nextpas-core-bridge.md`](../nextpas-core-bridge.md) · 对照：[`../reference-codebases.md`](../reference-codebases.md)。

## 1. 两层 + 五平面

```text
code888.*     agent 语义 + 自写协议适配
      ↓ 只 uses facade
nextpas.core.*   唯一能力底座（http git tui toml fs json process …）
      ↓
平台 / libgit2 / OS     （仅 core 内部）
```

五平面（依赖朝下）：

```text
Surfaces (cli / tui / server)
    ↓ Command / Snapshot
Runtime
    ↓
Session · Tools · Workspace · Provider · Config · Hooks
    ↓
Protocol（最稳，纯数据）
    ↓
nextpas.core.*
```

同一结构的图式（Mermaid，兼容 GitHub 渲染）：

```mermaid
flowchart LR
  subgraph SFC["Surfaces（入口）"]
    Cli["cli"]
    Tui["tui"]
    Server["server"]
  end
  Rt["runtime"]
  subgraph MID["能力层（横切）"]
    Sess["session"]
    Tools["tools"]
    WS["workspace"]
    Prov["provider"]
    Cfg["config"]
    Hk["hooks"]
  end
  Proto["protocol"]
  Core["nextpas.core.*"]
  Plat["平台 / libgit2 / OS"]

  Cli --> Rt
  Tui --> Rt
  Server --> Rt
  Rt --> MID
  MID --> Proto
  Proto --> Core
  Core --> Plat
```

### MID 先后顺序（横切规则）

MID 六能力不是并列 blob；由内向外的装配先后（`uses` 实测，行为以 `scripts/check-modules.sh` exit code 为准）：

```text
protocol / version / shared（零 code888 依赖）
  → session · config · provider（相互零 MID 边：session 仅 →protocol/version；
    config 零 code888 依赖；provider 仅 →protocol/version/shared 子单元）
  → hooks（+ session 只读引用；config 键经 runtime.ApplyConfig 转发，无直接 uses 边）
  → workspace（+ hooks 事件扇出 + restore 内 session 只读；永不 →tools）
  → tools（+ workspace.permission 中性类型例外；其余永不 →workspace）
  → runtime（唯一装配者：持有 Session，消费 provider/tools/workspace/hooks/config）
```

规则：

1. 依赖只朝内（外→内合法、同层合法、内→外 `REVERSE-DEP` 红）；MID 任一单元永不引用 `runtime*`（现存唯一 `runtime` 字样仅 `hooks.pas` 注释内迁入注，不进 `uses`）。
2. `workspace → tools` 一律红；`tools → workspace` 仅 `workspace.permission` 中性类型例外——禁令优先于同层合法（明细与反例见 [`plans/ws-tools-allowlist.md`](../plans/ws-tools-allowlist.md)，§2 裁决归 wstools 任务，本任务不改）。
3. `hooks` 只做事件扇出（`workspace → hooks` 单向，`Fire htWorkspaceEvent`）；`hooks` 永不回指 `workspace`/`tools`。
4. `workspace.permission` 为中性叶（无 IO；`RedactSecrets` 实现节薄转发 `session.export`，接口零 `session` 边）。
5. 编号换算单源见 [`plans/layer-mapping.md`](../plans/layer-mapping.md) §1；本文件只定先后，不重定义编号。

## 2. 交界

| 从 | 到 | 契约 |
|----|-----|------|
| Surface | runtime | RunTurn / Cancel / GetState / CliCommand |
| runtime | workspace | WorkspaceCommand |
| runtime | provider | **TLLMProvider only**（其下 core.http） |
| tui | core.tui | 呈现；agent 仍经 runtime |
| * | core | 已登记 facade only |

## 3. 不变量

1. 底层能力 **不**在 code888 再实现第二套  
2. **无**厂商 SDK；LLM 协议适配自写  
3. Agent 不 chdir；Git 只经 **core.git**  
4. 通用缺口 **反哺 core**  
5. 对照仓（codex/opencode/grok-build）**不是**依赖；**是**关键设计必对照对象  

## 4. 模块一览（2026-08 基线）

状态：**DONE** · **NEXT** · QUEUED · 增量（详见 [`ROADMAP.md`](../plans/ROADMAP.md) §1.3）；门测数见 [`testing.md`](../testing.md)。

| 模块 | 平面 | 状态 | 门测 |
|------|------|------|-----:|
| protocol | Protocol | **DONE** | 50 |
| session | 中间 | **DONE** | 36 |
| provider | 中间 | **DONE（D28）** | 60 |
| workspace/permission | 中间 | **DONE** | 60 |
| workspace/git | 中间 | Status DONE / Diff·Log 占位 | 19 |
| workspace（父编排层） | 中间 | **DONE** | 50 |
| workspace/worktree | 中间 | **DONE（S1–S38）** | 49 |
| tools | 中间 | **DONE（S1–S10）** | 38 |
| runtime | Runtime | 增量（S11–S16） | — |
| config | 中间 | **DONE（S1–S4）** | 17 |
| hooks | 中间 | 增量（S1–S3） | 19 |
| cli | Surface | 增量 | — |
| server | Surface | **DONE（S1–S14）** | 52* |
| tui | Surface | 状态见 ROADMAP §1.3 M13（S1–S44 全 DONE） | 见 §8 |

\* server = rpc 9 + transport 7 + agent 29 + daemon 7（历史计数）。套件/条目数以 [`plans/ROADMAP.md`](../plans/ROADMAP.md) §8 为唯一记录。

## 5. 相关

| 文档 | 用途 |
|------|------|
| [design-conventions.md](../design-conventions.md) | §0 公理、D1–D28 |
| [module-registry.md](../module-registry.md) | 依赖表（含 core） |
| [nextpas-core-bridge.md](../nextpas-core-bridge.md) | 底座细则 |
| [plans/vendor-protocols.md](../plans/vendor-protocols.md) | 协议适配器登记 |
| [testing.md](../testing.md) | 测试体系与清单 |
| [handover.md](../handover.md) | 交接单（下一会话起点） |
