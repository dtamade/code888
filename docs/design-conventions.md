# code888 设计风格与规范

> 本文档是 code888 的稳定设计基准，**所有代码与关键设计必须先读**。  
> 进度权威：[`plans/ROADMAP.md`](./plans/ROADMAP.md)。

## 0. 双公理（不可协商）

### 0.1 产品定位

```text
code888 = Pascal 界的旗舰级 AI coding agent 运行时
目标：模块化、性能、可扩展、优雅 — 对标业界一流 agent 产品体验
```

不是玩具 demo，不是「能跑就行」。契约、交互、性能、工程纪律均按**旗舰**标准。

### 0.2 实现底座

```text
code888 = 在 nextpas.core 之上长出的 agent 语义
底层能力 100% 来自 nextpas.core.* ，禁止旁路
禁止 app 代码 uses FPC RTL（Classes / SysUtils / System…）
```

| 层 | 放什么 | 不放什么 |
|----|--------|----------|
| **nextpas.core.*** | http / **io（IStream）** / git / tui / toml / fs / json / process / async / system.* / test / bench… | 任何 agent 概念 |
| **code888.*** | Message/Turn/Tool/Session/Permission；**自写**协议适配 | 第二套 http/git/tui/**io**；厂商 SDK；**FPC RTL**；直链 libgit2/平台 HTTP |
| **对照仓**（§0.3） | 产品/交互/架构**设计参照** | **不是**编译依赖；写代码不 `uses`；不抄语言 API |

路径与反哺：[`nextpas-core-bridge.md`](./nextpas-core-bridge.md)。

**§0.2.1 nextpas.core 维护义务（强制，对齐 AGENTS §7 worktree 流程）**

开发过程中遇到的 `nextpas.core.*` 问题与缺口，**就地修复/完善**，不允许在 code888 侧绕过、手抄第二套或留 TODO；反哺必须走 worktree 流程（权威见根目录 `AGENTS.md` §7）：

- **先开 worktree**：`git worktree add` 新 worktree → 在里面完成 + 自测 → 对方工作树干净才可安全合并回 core main（有未提交改动先停下来问）→ 最后清理新开的 worktree。
- **禁止直接改 core main 工作树**：core 为共享仓，main 上摊改动会卡住所有依赖方（本仓 `make test` 直接编译 core 源码）。
- **发现 core bug**：在新 worktree 内修复 → 提交 → commit message 写清「问题现象 + 根因 + 修复点 + 复现/验证方式」；再回 code888 继续推进。
- **core 能力缺失**（合法的底层能力，非 agent 概念）：在新 worktree 内完善 core（新增单元 / 扩展现有接口）→ 提交 → commit message 写清「为何放 core（§0.2 分层依据）+ 设计要点 + 与既有单元边界」；code888 侧再 `uses`。
- **禁止**：在 code888 侧实现本应属 core 的底层能力（第二套 http/io/json/fs/sync…）；用「绕过」掩盖 core 缺陷（如手写缓冲替代 IStream、自旋锁替代 sync.Mutex）。
- **不允许的留白**：commit 里不得留「core 待修，先这么凑合」式代码；遇到即停、先修 core。

### 0.3 设计方法论：多仓对照 · 择优（强制）

**每一个关键设计决策**（会话落盘、TUI 信息架构、工具/权限、CLI/LSP、Provider 协议面、worktree、配置 schema…）必须：

1. **打开并对照**下列参考实现（路径为本机 sibling，构建**不**写死）：  
   - `~/projects/codex`  
   - `~/projects/opencode`  
   - `~/projects/grok-build`  
   - `~/projects/deepseek-harness`（第四家，2026-11-09 加入）
   - `~/projects/t3code`（第五家，2026-11-19 加入）
   前 3 家为原固定对照；deepseek-harness 是 `everything-is-a-plugin`（Cordis）
   内核 + 事件溯源 + 性能预算门的新形态；t3code 提供多端协同与共享客户端参照，主题覆盖见 `reference-codebases.md` §1.1/§1.2。
   某主题若某家明显无材料，须写明「该仓 N/A + 理由」，不得默不作声只抄一家。
2. **比较**至少：问题切分、数据真源、UX 流程、失败/取消语义、可测性。  
3. **选择最好的设计**写入 code888 CONTRACT / Dn——可以是一家为主、多家折中、或自创更优；**禁止**无对照就拍脑袋定型。  
4. 在 ARCHITECTURE 或 CONTRACT 用**短表/短段**写清：借鉴了什么、拒绝了什么、为何更适合 Pascal + nextpas.core。  
5. **实现**仍只落在 `nextpas.core` + code888 语义；不引入对照仓运行时。

细则与主题索引：[`reference-codebases.md`](./reference-codebases.md)。  
开工入口：根目录 [`AGENTS.md`](../AGENTS.md)。

**对照侧重（2026-08-17 用户裁决；2026-11-19 补第五家）**：性能与 UI 体验维度**优先向 grok-build 借鉴**（体验最佳实证：性能 + UI），其余维度按五家择优；多端/手机协同优先核对 t3code 的共享客户端和路由实现。写对照结论时注明「性能/UI 维度锚 grok-build」。**性能预算门的形式**（机器缩放 / 预算即门禁 / 失败不放宽）另锚 deepseek-harness `benchmarks/`；必须同时记录被测路径、工作负载和机器，不能直接把对照仓局部阈值当成本仓端到端门限。主题索引见 `reference-codebases.md` §1.1/§1.2。

**冲突裁决：**

| 冲突 | 谁赢 |
|------|------|
| 对照仓 UX vs **core 能力边界** | **core + 反哺**；不在 code888 第二套引擎 |
| 对照仓 API 形状 vs **已冻结 CONTRACT/Dn** | **CONTRACT/Dn**（改决策须显式修订） |
| 五家互斥 | **择优**并文档化理由；不为凑共识混合不兼容的设计 |

### 0.4 TUI 高级感量化基准（旗舰，索引不复制数）

> 根基准，真源在 `tui/WORKBENCH.md §3.4` / `tui/CONTRACT.md §5` / `tui/PERFORMANCE.md §4.1`，本节只留指针，不复制项数与阈值。

- **色板**：真源见 `tui/WORKBENCH.md §3.4` 与 `code888.tui.theme.pas` 单源 `TuiThemeBuild`。
- **lift 与 WCAG**：口径与硬门槛见 `tui/CONTRACT.md §5` 与 `WORKBENCH §3.3` 克制原则，校验经 `ThemeValidate`；本节不复制比值。
- **主题矩阵**：项数、通过数与吞吐阈值见 `tui/PERFORMANCE.md §4.1`；门测目标与条目数见 [`plans/ROADMAP.md`](./plans/ROADMAP.md) §8，本节不复制数字。

## 1. 开发信条（已锁定）

1. **旗舰标准**：关键路径按一流 agent 产品做设计，不降级成脚本壳。  
2. **底座唯一**：IO/网络/终端/git/配置解析 → 只 `uses nextpas.core.<facade>`；**禁止**引用 FPC RTL（Classes.TStream、SysUtils、System. 等）作为 app 代码路径（豁免：FPC 编译器固有内建 `System.Length/Copy/SetLength/Pos` 等非 `uses` 调用，见 `nextpas-core-bridge.md` §2.2.1；门禁按剥离注释与字面量后的 `uses` 口径判定）。stream_adapter 存在于 core 内；code888 不得作为公开依赖使用。  
3. **多仓对照择优**：关键设计执行 §0.3（codex / opencode / grok-build / deepseek-harness）。
4. **按模块开发（强制）**：一次主攻 **一个** registry 模块；CONTRACT → 实现 → 模块门测 → 再动下一模块。产品 Phase 只是多模块增量的**验收打包**，不是跨目录撒代码的借口。节奏见 [`plans/ROADMAP.md`](./plans/ROADMAP.md) §1。  
5. **模块划分合理**：每层只暴露契约；补丁不跨模块塞逻辑；依赖只朝内。  
6. **文档先行**：`README` + `CONTRACT` + `ARCHITECTURE`（体例可参考 core）。  
7. **契约优先**：改前读本模块 CONTRACT + bridge +（若关键设计）对照结论。  
8. **反哺**：通用能力进 core，不在 code888 长第二套。  
9. **测试/基准**：只认 `nextpas.core.test` / `nextpas.core.bench`；优先 `tests/<module>/`。  
10. **松弛落地**：1–9 做好即可；不搞无意义仪式，**不**省略模块边界与对照。

---

## 2. 仓库物理布局（建议）

```
code888/
├── AGENTS.md                  # AI/人开工入口
├── README.md
├── Makefile
├── docs/
│   ├── design-conventions.md  # 本文件
│   ├── module-registry.md     # 模块 owner、依赖、truth level
│   ├── nextpas-core-bridge.md # ★ 唯一底座：core 路径与反哺
│   ├── reference-codebases.md # ★ 设计对照：codex / opencode / grok-build / deepseek-harness
│   ├── architecture/
│   │   └── overview.md        # 五平面总图
│   ├── protocol/
│   ├── runtime/
│   ├── session/
│   ├── workspace/
│   │   ├── git/
│   │   ├── worktree/
│   │   └── permission/
│   ├── tools/
│   ├── hooks/
│   ├── config/
│   ├── provider/
│   ├── tui/
│   ├── cli/
│   ├── server/
│   ├── version/
│   ├── shared/
│   ├── promptlib/
│   └── plans/
├── src/                       # 平铺 unit（nextpas 范式）
│   ├── code888.protocol.*.pas
│   ├── code888.runtime.*.pas
│   ├── code888.session.*.pas
│   ├── code888.workspace.*.pas
│   ├── code888.tools.*.pas
│   ├── code888.hooks.*.pas
│   ├── code888.config.*.pas
│   ├── code888.provider.*.pas
│   ├── code888.tui.*.pas
│   ├── code888.cli.*.pas
│   └── code888.server.*.pas     # 新增：LSP / JSON-RPC 服务
├── tests/                     # 每模块 focused gate
├── examples/
└── .code888/                  # 项目内托管（worktrees/ 等）
```

**Unit 命名**：`code888.<area>[.<sub>][.base|.intf|…]`，风格跟 `nextpas.core.*`。

**Sibling 仓库**：

```
~/projects/code888/           ← 本仓库：Pascal 旗舰 agent
~/projects/nextPas/core/      ← ★ 唯一实现底座 nextpas.core
~/projects/codex/             ← ★ 设计对照（非依赖）
~/projects/opencode/          ← ★ 设计对照（非依赖）
~/projects/grok-build/        ← ★ 设计对照（非依赖）
~/projects/deepseek-harness/  ← ★ 设计对照（非依赖，2026-11-09 加入第四家）
```

- **写代码只认** [`nextpas-core-bridge.md`](./nextpas-core-bridge.md)  
- **定设计必对照** [`reference-codebases.md`](./reference-codebases.md)（§0.3）  
- 绝对路径勿写死进构建（可用 `NEXTPAS_CORE`）。

---

## 3. 逻辑平面（依赖只朝内）

```
Surfaces (cli / tui / headless)
    ↓
Runtime  (agent 状态机)
    ↓
Session · Hooks · Tools · Workspace · Provider · Config
    ↓
Protocol (Message / Part / Event / ToolSpec …)   ← 最稳定
    ↓
nextpas.core.*   (http, json, fs, process, git, tui, toml, async, …)
```

**禁止**：Surface/Tool/Runtime **绕过 core** 直链 git/libgit2/平台 HTTP/原始终端主路径。  
**core 边界与反哺**：见 [`nextpas-core-bridge.md`](./nextpas-core-bridge.md)。

---

## 4. 模块边界表

| 模块 | 职责 | 别人只能… | **底层 core facade** |
|------|------|-----------|----------------------|
| `workspace/git` | 结构化 Status/Diff/Commit（agent 语义包装） | 只读语义 API | **nextpas.core.git**（不直链 libgit2） |
| `workspace/worktree` | lifecycle + isolation/apply 策略 | WorkspaceCommand + Event | **nextpas.core.git** |
| `workspace/permission` | PermissionClass 裁决 | 读 class，不看工具名 | （纯逻辑；无 IO） |
| `tools` | 语义工具 | 声明 + Invoke | 经 workspace；Fetch 等 **core.http** 实现内 |
| `runtime` | Agent FSM + 发命令 | 发命令，不改 cwd | 不直连 http/git/fs |
| `session` | 消息轨/Budget/绑定/落盘语义 | 快照 + Append/Load | 落盘 **core.fs/json** |
| `provider` | `TLLMProvider` + **自写协议适配** | 只调接口 | **core.http + core.json** |
| `tui` | 终端 UI 粘合 | 只经 runtime 发令 | **core.tui**（ext/full） |
| `cli` | argv 解析分发 | 退出码 | **core.process** |
| `config` | TOML 配置生命周期 | Get/Watch | **core.toml**（+ fs.watch） |

> **单元级机器源（T-51b 起默认硬门）**：本表是模块粒度的人读契约；unit 级可执行白名单＝
> `scripts/module-allowlist.txt`（TSV：unit / 允许前缀 / 理由 / 到期），由
> `scripts/check-modules.sh` 的 `allowlist_v2_gate()` 与同一张 uses 图逐边比对，默认 enforce。
> 新增边须登记 baseline 行（`sh scripts/module-allowlist-regen.sh` 全量重建）；设计允许的
> 例外写语义行（理由 + 到期，`-` 表示随设计存续），死例外与逾期同样判红。
> **body 漂移＝红**：`check-modules.sh` 末相位调用 `module-allowlist-regen.sh --check`，
> 机器源缺行/多行（未随 uses 图重建）直接判红——不靠提交者记得跑再生成；
> `MODULES_ALLOWLIST_ENFORCE=0` 时只报不拦（本地排查口径不变）。
---

## 5. 状态机交界协议

**WorkspaceCommand**（Workspace → Agent）：

```text
Attach | Trust | CreateWorktree | BindWorktree(none|id) | Apply(commits|patch) | SyncDirty | RemoveWorktree | RefreshStatus | CancelOp
```

---

## 5.1 VSCode 插件集成契约（Phase 1 新增，旧重号 §6 之其一，现归 §5.1；§6 唯一指文档契约）

> 必须考虑：VSCode 插件通过 CLI 或 LSP 调用 code888。
> 插件调用方式必须与 Codex / Cursor 等一致。

### 开发信条

- CLI 模式：`code888 analyze --file ...`
- LSP 模式：后台 `code888 server lsp --stdio`（推荐）
- 插件应同时支持两种调用，避免强依赖

> 后继演进：本机唯一常驻引擎 `codeServer888`（单窗口 stdio / 多窗口共享同一进程，见 `plans/codeServer888.md` §3a），本节 Phase 1 双路径保留为兼容基线。

### 模块要求

- `cli` 必须支持 `--lsp`、`--daemon` 子命令
- 新增 `server` 模块暴露 LSP / JSON-RPC 接口
- 插件调用契约必须在 `docs/workspace/` 下单独文档化

**WorkspaceEvent**（Workspace → Event 总线）：

```text
Attached | TrustChanged | RootChanged | WorktreeProgress | WorktreeReady | WorktreeOpFailed | ApplyPreview | ApplyCompleted | StatusChanged
```

**不变量**：

1. 逻辑根 = Workspace 当前绑定树
2. Agent 永远只看逻辑根，不直接 chdir
3. Subagent 默认 isolation = none
4. Cancel Agent ≠ 丢树；Cancel Workspace ≠ 丢 Agent

---

## 6. 文档契约（核心要求）

**每个模块必须有四件套**：

1. `docs/<module>/README.md` —— 导航 + 入口
2. `docs/<module>/CONTRACT.md` —— **公开 API、不变量、错误、所有权、线程安全**
3. `docs/<module>/ARCHITECTURE.md` —— 状态机/数据流/邻模块交界
4. `docs/<module>/tests/` —— focused gate（compile/smoke）

**改代码前**：必须先读对应模块的 CONTRACT。

**改依赖后**：凡动 `uses`（增/删/拆分单元）必须先 `make code888` 全量编译通过；删转发/改门面签名须先 grep 全仓调用方；改动面有门测覆盖须跑对应 `make test-*`（门面/运行时改动跑全量 `make test`）。FPC 实测三则（多轮断构建教训）：枚举值标识符不随类型别名透传（门面常量不可做默认参数值与 case 标签，须直连原单元）；同一单元不得同时出现在 interface 与 implementation 的 uses；open array 形参禁 `SetLength`（须具名动态数组类型）；全限定 `Unit.X` 引用须该单元在 uses。

### 6.1 实现依赖 vs 设计对照（两套强制，不同职责）

| 类型 | 权威 | 何时强制 | 禁止 |
|------|------|----------|------|
| **底层能力** | bridge + nextPas/core | **写每一行 IO/网络/…** | 旁路 core |
| **agent 契约** | CONTRACT + §0 / §7 | **改 API / 不变量前** | 静默扩契约 |
| **设计对照** | [`reference-codebases.md`](./reference-codebases.md) + §0.3 | **关键设计**（新模块面、改 Dn、改会话/TUI/工具/权限/CLI 主路径） | 无对照定型；`uses` 对照仓；照搬异语言 API |
| **进度** | [`plans/ROADMAP.md`](./plans/ROADMAP.md) | 选下一刀 | 与 ROADMAP 矛盾的私下加戏 |

已冻结项（如 D19）**实现**按 CONTRACT；若要**改冻结设计**，仍须 §0.3 对照 + 显式修订 Dn。

### 6.2 文档权威优先级

1. 本模块 **CONTRACT**  
2. **§0 双公理**（旗舰 + core 底座 + 多仓对照）+ **§7 决策** + **bridge**  
3. **ROADMAP**（进度）  
4. ARCHITECTURE → README → focused-gate  
5. reference-codebases / 各 DESIGN 附录 = **对照过程与结论**，不替代 CONTRACT

---

### 6.3 模块状态标注规范（强制，2026-08-14 起）

- **状态词表（五词，全仓统一）**：`DONE`（无占位，M1/M2/M4/M6/M9/M12）／
  `DONE（限定）`（M5「DONE（Status）/ Diff·Log 占位（非 DONE）」、M3「DONE（D28）」、
  M7「DONE（tools S1-S10）」、M9「DONE（S1-S4：+值校验 schema）」）／
  `增量`（有骨架加厚中，M8）／`增量（限定）`（增量家族豁免形式，适用 M10/M11 类
  切片未全完模块）／`增量（S1-SN 全 DONE）`（切片全完，M13 当前真实态）。
- **位置**：模块 README 第 3 行引用块第一行，固定格式
  `> **状态**：<标注> · 门测 <make 目标> · 权威 CONTRACT · 进度 ROADMAP §1.3`（标注五词见上表）。
- **写入纪律**：唯一写入点 = ROADMAP §1.3；变更后当日同步模块 README 状态行、
  §0/§2/§4 引用口径、glossary M 表一句话。ROADMAP 之外禁止出现模块状态陈述
  （handover 例外：允许摘要但须声明以 ROADMAP 为准）。
- **测试计数法**：唯一计数法 = tests/*.lpr 的 `T.Test(` 注册条目数（框架按
  TTestEntry 计数，「N passed」= 通过条目数，非断言数）；每次全量 make test 后
  当日由跑门测的模块作者把「X 套件 / Y 条目」写入 ROADMAP §8；testing.md 只写
  方法 + 指向 §8；根 README / handover / docs/README 一律不复制数字。
- **编号一致性**：D 新增 → §7 + glossary §1 同批更新；S 切片收口 → 当日 §8 登记
  + 收口时更新 glossary §3；M 一句话 → 随 §1.3。同步者 = 模块作者或文档批次；
  时机 = 切片收口提交时。
- **文档地图与归档**：新增/移动/归档文件 → 同步 docs/README 与 tui/README 索引
  + make docs-check；归档一律 git mv；删除仅限「全仓零引用且内容被完全取代」，
  且须先改引用再删。
- **修订登记**：§8 摘要行式（日期 | 模块/切片 | 状态变化 | 门测 X→Y | 引用文档/
  commit），严格日期升序，切片落地即登记。

---

## 7. 决策表（Phase 0 冻结项）

| ID  | 决策                                               |
| --- | -------------------------------------------------- |
| D1  | Runtime = 显式状态机                               |
| D2  | Tools = 语义能力为主                               |
| D3  | core 只收无 agent 概念的能力，可反哺               |
| D4  | 硬标准：模块化、性能、易扩展、优雅                 |
| D5  | Parts 对齐主流（含 thinking/tool_*)                |
| D6  | Pure/Read 可并行；**Write / Exec / Net / Meta** 策略串行（裁决只看 PermissionClass） |
| D7  | Event 为主，快照为辅                               |
| D8  | 命名域 code888.*，nextpas 范式                     |
| D9  | 配置 = TOML                                        |
| D10 | TUI = nextpas.core.tui，可反哺                     |
| D11 | Git = **nextpas.core.git**（其内 libgit2）；code888 **只 uses core.git**，禁止直链 libgit2；CLI 仅 core 内 fallback |
| D12 | Subagent 默认 isolation = none                     |
| D13 | Apply = L1 commits 主 / L2 次 / L3 可选默认关      |
| D14 | Worktree 托管 = 项目内`.code888/worktrees/`      |
| D15 | Workspace 拥有 cwd；Agent 不 chdir                 |
| D16 | Cancel Agent ≠ 丢树；Cancel Workspace ≠ 丢 Agent |
| D17 | 文档契约先行 → 开发松弛                           |
| D18 | 出站=语义通道（`TLLMProvider`/Tool/…）；**禁止** code888 第二套 HttpClient；传输唯一 `nextpas.core.http`（见 [`nextpas-core-bridge.md`](./nextpas-core-bridge.md) §4.1） |
| D19 | 会话落盘：`$CODE888_HOME`（默认 `~/.code888`）/ `sessions/<workspace-key>/<session-id>/`；权威 **`events.jsonl`**；分桶=**Workspace 逻辑根**（见 [`session/CONTRACT.md`](./session/CONTRACT.md) §6；可选灵感 [`reference-codebases.md`](./reference-codebases.md)） |
| D20 | Protocol 域模型（旗舰真源）：Part 五类 + **kind**；Role **闭**枚举；工具 **只在 parts**（禁 Message.`tools[]`）；**StreamDelta 完备最小集** + **FinishReason** + **TTokenUsage**（inclusive/breakdown）；Event 五字段 + P0 稳定 kind；纯函数 **构造/校验/编解码/派生**；`events.jsonl` 一行一 Event（见 [`protocol/CONTRACT.md`](./protocol/CONTRACT.md)） |
| D21 | Runtime **持有**当前 Session；`RunTurnText`/`RunTurnMessage`；`GetState`=不可变深快照；`Cancel`=停 in-flight+Event+SaveMeta，**不**删树/不删会话目录（见 [`runtime/CONTRACT.md`](./runtime/CONTRACT.md)） |
| D22 | **FakeProvider** + **ReplayProvider** 为正式 `TLLMProvider` 测试桩（禁默认真网）；SQL 兼容已落地：analyze/lsp 已真实现（M11/M12，退出码见 [`cli/CONTRACT.md`](./cli/CONTRACT.md)）；`version/help` 必达（见 provider/cli CONTRACT） |
| D23 | CLI 会话旗标（全局，可与子命令组合）：**`-c/--continue`** 最近会话；**`-r/--resume id`** 仅已存在否则退出 1；**`-s/--session-id id`** 有则载无则建；三者互斥；version/help 忽略（见 [`cli/CONTRACT.md`](./cli/CONTRACT.md) §6） |
| D24 | Server：**stdio + daemon 均入契约**；**一进程多 Session 池 + 显式 sessionId 路由**；扩展 method 前缀 `code888/*`；VSCode **CLI+LSP 双路径**（实现可分期）（见 [`server/CONTRACT.md`](./server/CONTRACT.md)；唯一引擎演进见 [`plans/codeServer888.md`](./plans/codeServer888.md)，旧名对照见该文件 §10） |
| D25 | Tools 目录：Phase3 **ReadFile/GitStatus/WriteFile/Exec(桩可)** 必达，**GitDiff 必达**（core.git diff/revwalk facade 已反哺收口，2026-08-15；见 [`ROADMAP`](./plans/ROADMAP.md) §1.3 M5），ListDir 建议，FetchUrl 占位(Net)；class 映射见 tools+permission CONTRACT；Exec=受控例外+白名单（D2/D6） |
| D26 | worktree：**Apply L1+L2 同为 Phase4 必达**；isolation 默认 **none**（Subagent 同）；托管 **`.code888/worktrees/<id>/`**；materializer 默认 **auto**（linked 优先）；L3 dirty 仍默认关（见 [`workspace/worktree/CONTRACT.md`](./workspace/worktree/CONTRACT.md)） |
| D27 | TUI：Agent 只经 runtime；呈现只经 **nextpas.core.tui** 并强制反哺；Phase6 三区+slash+picker（产品骨架可参考 grok，**实现不依赖 grok**；见 CONTRACT + 可选 archive/tui/DESIGN-FROM-GROK） |
| D28 | 真 Provider：在 **core.http+json** 上 **自写**协议适配（无厂商 SDK）；Phase2 必达 OpenAI 兼容（completions 流式+非流式）+ Anthropic Messages；可扩展 responses/Gemini/Grok…（见 provider CONTRACT + [`plans/vendor-protocols.md`](./plans/vendor-protocols.md)） |
| D29 | OS sandbox：**nextpas.core.process 子进程包裹门面（bwrap 优先）**，code888 不直接调平台 API；Phase 排期 = M8 runtime 编排完备后（对照 codex sandbox/execpolicy · grok SandboxStartup 内核级隔离；**先冻结门面决策**，杜绝日后旁路平台 API 违反 core-only；反哺候选登记 [`nextpas-core-bridge.md`](./nextpas-core-bridge.md) §6） |
| D30 | 空号（注销：§7 决策表 D29 直跳 D31，无 D30 决策；本行书面注销以闭合编号） |
| D31 | steer 语义：admit→promote 双阶段，promote 后模型可见；取消保留未消费输入（见 [`runtime/CONTRACT.md`](./runtime/CONTRACT.md) §3.1） |
| D32 | 后台任务归属：后台结果必须回注事件轨（内存态结果不算完成；见 [`runtime/CONTRACT.md`](./runtime/CONTRACT.md)） |
| D33 | 权限规则层：M11 override → 静态+learned pattern 规则（last-match-wins）→ 档位底线 → class 策略；allow 不得放宽 read-only 档；审计可导出（见 [`workspace/permission/CONTRACT.md`](./workspace/permission/CONTRACT.md) §4.9） |
| D34 | 压缩可解释：每次压缩落决策事件（保留了哪几 turns、为什么；见 [`runtime/CONTRACT.md`](./runtime/CONTRACT.md)） |
| D35 | review 门槛：高风险命令默认第二模型复核，可配关（见 [`tools/CONTRACT.md`](./tools/CONTRACT.md)） |
| D36 | Esc 路由：modal > 运行中任务 > composer，写死顺序（见 [`tui/CONTRACT.md`](./tui/CONTRACT.md)） |
| D37 | 调度策略：全局准入 + 分资源通道（agent 8/48、文件 8/32、执行 4/16、网络 4/16、媒体 2/8、元 8/48（L6 codeServer888 §6b 修订刀：与 agent lane 对齐）；全局 16 运行 / 144 排队（C10 由 64 上调，见 runtime CONTRACT §3.8 E4：最深单通道排队 128 + 16 余量）；超限排队，队列满拒绝（fail-closed 具名）；agent 数只定队列深度，不定线程数；E1 前景接线 + E2 后台接线 + E3 文件 lane 双门（通道位 + 同路径读共享写独占锁，写优先防饿死）+ 进程共享门与锁表（见 [`runtime/CONTRACT.md`](./runtime/CONTRACT.md) §3.8） |

---

## 8. Phase 0 交付物（已完成）

> 完整清单见 [`archive/plans/phase0.md`](./archive/plans/phase0.md)。定型轮次见 [`plans/discussion-roadmap.md`](./plans/discussion-roadmap.md)。

1. **总纲**：`design-conventions` + `module-registry` + `architecture/overview`  
2. **桥接与参考**：`nextpas-core-bridge` + `reference-codebases`  
3. **决策表 D1–D37 冻结**（§7；D30 空号已注销）  
4. **14 模块四件套**：README + CONTRACT + ARCHITECTURE + `tests/focused-gate`（非占位）  
5. **最小可编译空壳**：属 Phase 1（**已 DONE**；见 [`archive/plans/phase1.md`](./archive/plans/phase1.md)）

**Phase 0 完成定义**：边界清晰、契约可读、依赖可编译指向 core——**不要求**能 chat。实现进度见 [`plans/ROADMAP.md`](./plans/ROADMAP.md)。

---

## 9. 实现 Phase 索引（摘要不复制状态与数字）

> **进度与下一刀的权威：** [`plans/ROADMAP.md`](./plans/ROADMAP.md)。  
> 本表只列 Phase 与焦点；状态、门测数、DoD / 非目标 / 关闭单以 ROADMAP + `phaseN.md` 为准，本节不复制。

| Phase | 焦点 |
| ----- | ---- |
| 0 | 文档契约 + 决策表（项号见 §7；空号注销见 §7 注） |
| 1 | 空壳：protocol + Fake + runtime 空转 + cli version/help |
| **1.x** | 会话落盘 `events.jsonl` + CLI `-r`（[`phase1x.md`](./plans/phase1x.md)）（主模块见 ROADMAP） |
| 2 | mock：OpenAI 兼容 + Claude 流式；无工具闭环（[`phase2.md`](./plans/phase2.md)） |
| **2.x** | server 后置刀四件（鉴权 / 订阅退订 / UDS 控制面 / generate-schema，见 codeServer888 唯一引擎演进） |
| 3 | tools 最小集（决策见 §7 D25；状态与门测数见 ROADMAP） |
| 4 | worktree + Apply 两层（决策见 §7 D26；切片与门测数见 ROADMAP） |
| 5 | 权限强化 + hooks（切片见 ROADMAP） |
| 6 | TUI（决策见 §7 D27；状态与门测数见 ROADMAP） |
| 7 | 反哺 core 缺口收口 |

定型史档案：[`plans/discussion-roadmap.md`](./plans/discussion-roadmap.md)。

---

**本文件是设计基准（公理 + Dn）。** 改决策同步 §7 + CONTRACT；改实现排期只改 **ROADMAP**。

## 10. 验证分级与重型任务纪律（2026-10-08 起）

> 起因：M14-L4 收尾轮出现“评审一复述就全量重跑”的惯性，全量 `make test`（~10min）+ 全量 `bench-check`（~35min）被 routinized，违反最小充分原则。本节把验证分级写死：缺什么补什么，不缺不跑。

- **L1 受影响套件（每次改动必跑）**：改哪块跑哪块。影响面映射（主代理免思考，直接查表）：
  `server.relay.link`→`test_http`、`tui.img`→`test_img`、`server.daemon`→`test_daemon`＋`bench_turn`（turn bench 起真实 daemon）、`bench_*`→`bench-check` 对应腿、`*.md`/注释/`NEXTPAS_CORE.rev` 注释→`docs-check`。
- **L2 全量 `make test`（仅三处跑）**：合 main 前、公共模块接口变化、任务收尾。其余一律用 L1 + 已有绿证据。
- **L3 全量 `bench-check`（仅三处跑）**：热路径/`bench_*`/阈值改动、合 main 后（合后树是未验证过的新组合，且对方可能动了 bench）、任务收尾。其余一律不跑。
- **证据有效期**：代码未变，既有 `EXIT=0` 证据继续有效；评审/复述要求重跑时，先列“相对上次绿证据的 diff 清单”，清单为空则用已有证据顶回去，不开新跑。comment-only、纯文档改动只跑 `docs-check` + L1。
- **超时一次给足**：bench 驱动 `timeout 3000`，编译 `timeout 1500`；超时按配给事故记录（非产品失败），禁止静默整轮重跑。
- **重型任务永远后台 + 心跳**：输出进 `build/logs/`（gitignored，不进仓），轮询代替等待；等待期间只做只读收尾，不叠加新验证。

---

## 11. 并行会话写者边界（2026-10-19 起）

> 起因：外部会话与整改 lane 并行写同一主树（G-05），验收基线被他人未提交改动污染；本节把「谁能写、按什么序写、脏树怎么验收」写死。

- **主树脏时验收以 HEAD 为准**：任何验收结论若基于脏工作树，必须标注「基于 HEAD（工作树含他人并发改动）」；禁止把他人未提交改动当基线。
- **lane 唯一写者**：同一文件同一时刻只有一个写者；跨 lane 共用文件按 `docs/remediation.md` §G4.0 表定序（写者串行、落盘串行），单模块门测绿后再进下一模块。
- **冲突解决保留双方有效改动**：不删除、不注释、不雪藏任何一方；无法判断好坏时保留双方并标注「待确认」。
- **只读协作视图**：`sh scripts/worktrees.sh`（只读；列出 repo/worktree/分支/未提交数；不写任何 worktree、不动任何分支）。
- **core 侧**：core 反哺按 `AGENTS.md` #7 走独立 worktree（禁止在共享 main 工作树上改）；能力消费时序见 `docs/nextpas-core-bridge.md` §2.4。
- **单源指向关系**：本小节＝并行写者边界权威；`docs/nextpas-core-bridge.md` §2.4＝能力消费时序权威；`AGENTS.md` 只留一句指针，不复制细节。
