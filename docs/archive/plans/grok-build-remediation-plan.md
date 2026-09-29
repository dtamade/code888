# grok-build 对标整改 Plan（可执行）
> 档案声明：本文件为历史计划档案（只读备查，不是指执行依据）。现行执行单源为 `docs/remediation.md`，进度权威为 `docs/plans/ROADMAP.md`。
>

> 来源：上一阶段基于事实的深度反思全部结论。本 Plan 覆盖该反思的每一项 E/M/D/A/P/S/R/C 与 grok delta，无遗漏（覆盖矩阵见 §12）。
> 纪律：按模块开发（一次主攻一个 registry 模块，先 CONTRACT 再实现再 `tests/<module>` 绿）；core 反哺先 `git worktree add` 新 worktree，core main 干净才合，最后清理 worktree；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`。
> 对照方法：关键设计沿 `docs/reference-codebases.md` 写借鉴/拒绝/理由，实现不 `uses` 对照仓；性能/UI 维度锚 grok-build。
> 落盘位置：`docs/plans/grok-build-remediation-plan.md`（本文件）。进度权威仍是 `docs/plans/ROADMAP.md`，本 Plan 落地时按刀同步 ROADMAP §8。

## 0. 基线事实（执行依据）

- `src/*.pas` 148 个；`tests/**/*.lpr` 56 个；入口 `programs/code888.lpr:9-11`（`uses nextpas.core.thread.init, nextpas.core.exception, code888.cli`，`RunCli+Halt`）；`programs/tui_drawer_demo.pas` 非产品原型。
- 构建：`Makefile:30 NEXTPAS_CORE ?= $(abspath $(ROOT)/../nextPas/core)`，`FPC_FLAGS -Fu$(SRC_DIR) -Fu$(CORE_SRC)`；门禁脚本 `scripts/check-modules.sh`（`layer()` 分层 + `core_denied()` TC-DEP）、`scripts/check-duplication.sh`（95 行，覆盖用量/路径/token/Retry-After/主子重试）。
- 已验证残留：`benchmarks/tui/bench_tui.lpr:16` 与 `benchmarks/phase1/bench_phase1.lpr:16` 含 `SysUtils`；`tests/provider/test_provider.lpr:46` 含 `SysUtils`（注释称门测特例）；`tests/workspace/git/test_git.lpr:6` 含 `SysUtils`。`src/*.pas` 内 `^uses` 含 RTL 为 0（纪律在 src 守住，在 benchmarks/tests 漏网）。
- 大文件：`src/code888.tui.mermaid.pas` 4377 行、`src/code888.tui.session.pas` 3703 行、`src/code888.tui.session.view.pas` 3165 行；`src/code888.provider.openai.pas` 1066、`anthropic.pas` 949、`responses.pas` 1028；`src/code888.tui.render.row.pas` 199（单函数）；`src/code888.tui.scrollback.pas` 21（转发壳）、`src/code888.tui.tree.tokens.pas` 27（转调）、`src/code888.tui.facade.pas` 46（转调）、`src/code888.runtime.ops.pas` 930（头注兼容垫片）。
- 权限：`src/code888.workspace.permission.pas:28` `ppUnspecified` 保持旧语义；`server.commands.pas:4-5` 明文“本仓无 MCP 客户端，装配点现传空”。
- grok-build：`Cargo.toml:7-109` 声明 101 成员（codegen 83 + common 12 + prod 1 + third_party 4 + build 1），磁盘缺 `crates/build/xai-proto-build`，可验证 100 项；`xai-grok-shell/src` 637 rs、`xai-grok-pager/src` 638 rs；关键族见 §1 映射。

## 1. 问题—根因—目标总表（含覆盖 ID）

| ID | 问题（实际代码位置） | 根因 | 目标形态 |
|----|----------------------|------|----------|
| E1 | benchmarks/tests 含 `SysUtils`（上列 4 文件） | bridge §2.2.1 禁止范围覆盖 benchmarks/tests，但门禁脚本只查 `src/`，漏网 | 4 文件零 RTL uses，门禁覆盖 `src+programs+tests+benchmarks` |
| E2 | 路径判定双实现：`permission.pas:414/427 PathWithinRoot` 与 `tui.runtimeport.cells.pas:144/653 CellPathWithinRoot` 同式，`runtimeport.pas:211` 再转调；`check-duplication.sh:44-52` 只查 tools 侧 | 通用路径能力未下沉 core，两域各自实现；tui 不能依赖 permission（registry 层约束），缺共享底座 | 唯一真相源在 `nextpas.core.path/fs`，两域薄委托，脚本守住 |
| E3 | JSON 标量取字段 4 名并存：`permission.pas:307 TryJsonStrField`、`tools.search.pas:69 StrField`、`tools.patch.pas:412 GetStrField`、`tools.fetch.pas:188 NumField` | 缺共享标量 helper，脚本未覆盖本族 | `code888.shared.jsonscalar`（或 core.text/json 侧等价面）单源，四处委托；core 反哺候选登记 |
| E4 | 重试三层同名：`provider.pas:164 LLMRetryBackoffMs`、`runtime.retry.pas:43 RetryDelayMs`、`runtime.pas:240 RetryNoteText` 与 `retry.pas:67` 同名；`cluster/hosts/subagent` 各包转发 | LLM 传输重试与 turn 编排重试分层不清，门面别名滞留 | provider 保留 LLM 传输重试，runtime 保留 turn 重试，`runtime.pas` 删除重复命名，委托链写明单源 |
| E5 | 兼容垫片滞留：`tui.scrollback.pas:21`、`tree.tokens.pas:22`、`tui.facade.pas:1-46`、`runtime.ops.pas:1-8`（自称下版删除） | 重构分阶段留壳，无删除截止 | 每壳定删除版本或转正：scrollback 壳删除、tree.tokens 转正为唯一入口、facade 删除、ops 垫片删除 |
| E6 | `ppUnspecified=0` 缺键走旧语义（`permission.pas:28/95/1591/1656`），非法值才 fail-closed | 存量兼容盖过 fail-closed 承诺 | 缺键告警 + 显式迁移期，期满缺键按 read-only；审计可导出覆盖 profile 矩阵 |
| E7/M1 | MCP 空实现（`server.commands.pas:4-5` 传空数组）；grok `xai-grok-mcp/src` 20 文件 | 无 MCP 客户端 | 最小 MCP 客户端可用（servers/elicitation/liveness + http），命令装配出现真实 MCP 条目 |
| M2 | 无记忆系统；grok `xai-grok-memory/src` 32 文件 | 只有 `promptlib` 静态库 + 327 行 skill 发现 | 最小记忆闭环可用且默认关：observation→chunk→index→search→carryover，决策事件可解释 |
| M3 | 无会话 FTS；grok `xai-grok-session-search`（FTS5/BM25/bootstrap/recovery） | 全量扫 meta + `checkpoints.json` 雏形 | 真源 `events.jsonl` 不动，外置增量索引 + 损坏重建，10 万行定位达标 |
| M4 | 无工作流引擎；grok `xai-workflow`（engine/host/journal/meta/run/validate） | 只有 jobs + subagent 团队 | jobs 加 journal 落轨 + validate 先行，D32 不退化 |
| M5 | 沙箱无内核强制面；grok `xai-grok-sandbox`（CapabilitySet/deny/network/hook_write_deny） | 经 `core.process.sandbox` 委托 + `cli.analyze.pas:240-247` bwrap 可用性检查，映射表无强制 | 枚举档位打底保留，补 deny 内核强制 + `restrict_network` + 自定义 extends，非法必落 read-only |
| M6 | 无可移植 Agent 对象；grok `xai-grok-agent`（builder/discovery/prompt/system_reminder/timing + `.grok/agents/*.md`） | skill 只有解析/发现，无装配 | Agent 定义解析 + Builder + TUI/headless 双宿主一致 |
| M7 | 无诊断崩溃体系；grok `xai-crash-handler`/`xai-grok-diag-server`/`xai-grok-otel`/`xai-mixpanel` | 只有 bench + statusproc | 崩溃转储 + 全模块 `LastErrorCode/Text` + 最小 diag 面；otel 明确不做 |
| M8 | 无语音多媒体生成；grok `xai-grok-voice` + tools image/video | 显示侧有 `tui.img/clipimage/mermaid` | 先补生成网关（tools 侧），语音管道后移 |
| M9 | 模型目录缺；grok `xai-grok-models/default_models.json` + sampler | `provider.routing.pas` 418 行分流 + `BuildCompatProvider`，75+ 表主动不做 | 泛接入文档化 + 本地表可用，cost 表明确不做 |
| M10 | 无类型化 SDK/ACP；grok `xai-acp-lib` + `tool-protocol/runtime/types` + hub-sdk | `server.agent.pas` 2282 行手拼 JSON-RPC | schema 快照 + 类型化客户端最小可用，不做 spawn-CLI |
| D1 | 模块隔离靠事后 grep（`check-modules.sh`），148 文件平铺 `src/` | 无物理包边界，`make test` 默认不跑全部门禁 | `make test` 聚合门禁常跑 + 白名单强制；目录拆分列为后继，不在本 Plan 内动 |
| D2 | TUI 大文件集中（4377/3703/3165） | 渲染架构先进，文件组织落后 | mermaid 首刀拆 render/diff/model，门测零修改全绿；session/view 拆分列为后继刀 |
| D3 | provider 三适配同形（1066/949/1028） | 骨架复制，mapper 未分离 | 抽公共适配器基座，新增第 4 协议只加 mapper |
| D4 | scrollback 语义分散（RenderMermaid 双处、HasDiffMarkers 双处、行号双源、projection 1261 行） | 单源重构未完成 | scrollback 语义单源化，行号与 mermaid 渲染各归一处 |
| D5/R2-q | 有界队列三套（steer cap 8/queue/inbox，`kSteerMaxPending=8` 与 `kJobMaxJobs=8` 同值异族） | 相近语义无共享原语 | 泛型有界 FIFO 单源，三处语义一致可测 |
| D6 | HTTP 推转拉桥（`provider.http.pas:109 TSSEBridge` + 线程 + 有界管道） | core H1 推模型，code888 侧适配 | core 侧原生拉面落地后删桥；此前桥加背压与上限可测 |
| A1 | 转调层多而薄（sse 51 行、agentbridge 560 行自称纯接缝、tree.tokens 27 行、scrollback 21 行） | 分阶段薄封装无收敛标准 | 定收敛标准：单源委托保留，纯透传壳删除 |
| A2/R2-c | 取消令牌镜像（`tools.exec.pas:37` 与 `runtime.subagent.pas:40` 互指镜像） | 同接口两实现 | 收敛一处，另一处删除改委托 |
| A3 | 子代理登记三名同义（`subagent.pas:168`、`turn.pas:104`、`hosts.pas:239`） | 簿记所有者不清 | 登记簿单一所有者 + 值语义条目，其余改委托或删除 |
| A4/R2-b | Budget 同名异义（显示 `FormatTokensCompact`、计费 `WeightedTokens/Deduct`、`motion.pas:59 MotionBudgetOK` 动画预算） | 命名碰撞 | 计费与显示彻底分名分单元，动画预算改名 |
| A5/R2-t | 倒数计时双实现（`session.state.pas:122` 与 `runtime.retry.pas:68` 同形） | 计时原语未共享 | 单槽计时原语单源（复用 `TSingleSlotRunner` 模式或 core.time） |
| A6 | `render.row.pas` 199 行单函数 | 独立成单元收益小于跳转成本 | 并回 `render.pas` 或补足行级职责（二选一，不悬置） |
| P1 | 性能领先证据边界未标注（打字帧 62×、全屏 2.1× 为等价路径同机对比；完整 App 全链路未比） | 对比口径文档化不足 | 口径写入 PERFORMANCE + 全链路对比列为后继实测，不夸大 |
| P2 | 空闲 CPU 已闭环（0.07%→0.000%，`check_idle_cpu.py --rounds 2` 取 min），图片挂屏每帧重渲 | 保持项 | 保持门禁，不动架构 |
| P3 | 阈值手工（实测×5 取整，`FoldStreamDeltas:2500` 含 B123 上调），生成器未进 CI | 漂移预警未闭环 | 生成器输出进 MR 差值评论，手工阈仍为准 |
| S2 | 跨线程面缺压力证据（TSSEBridge 锁、hooks.executor 线程） | 门测覆盖竞态未知 | 补压力/HeapTrc 门测，不改并发模型 |
| R2-j/R2-f | 可抽取项：JSON 标量、有界 FIFO、倒数计时、取消适配、字节格式化 | 符合 bridge §5.1 通用判定 | 反哺队列化，一次一 worktree |
| G-delta | grok 值得吸收件：bundle checksum、marketplace+hooks 分发、dashboard/foreign/active 三件套、secrets/extra-ca、graph/fuzzy/gix 三路、hunk 独立、sampler 解耦、compaction-transcript 显示侧 | 缺分发面与规模治理 | 本 Plan 波次 6 后段最小可用，不做全量复刻（graph 只立接口，otel 不做，75+ 表不做；taxonomy/version/persistence 三字段随 K6.1 落地；压缩图像预算与远端路径、hover 与多模态预览、fsnotify 增量刷新列为后继；Env overlay 加 GetOrigin 为已最佳保持项） |

## 2. 实施顺序总览（依赖、风险、收益排序）

```text
Wave 0  hygiene 与门禁（E1/P3/D1-gate）——无前置，低风险，全后续的前置
  → Wave 1  权限与沙箱（E6/M5/G-secrets）——正确性天花板，无前置可并行 Wave 0 之后
  → Wave 2  共享原语去重（E2/E3/E4/A2/A3/A4/A5/D5/R2）——需要 core worktree，每刀单模块
  → Wave 3  provider 收敛（D3/D6/M9/采样解耦）——依赖 Wave 2 计时/队列原语与 core.http 面
  → Wave 4  TUI 拆分与护栏（D2/D4/A1/A6/P1/P2/G-hunk/G-fuzzy）——依赖 Wave 2 原语，独立于 provider
  → Wave 5  runtime/server 稳定（E5/A3/E4-server 侧/S2/D1-make）——依赖 Wave 2-4 的单源结论
  → Wave 6  能力补齐（M1/M2/M3/M4/M6/M7/M10/M8/分发三件套）——依赖 Wave 0-5 的门禁与原语
```

排序理由：门禁先行防止后续返工；裁决与沙箱先行因为错误放行不可逆；去重先行因为后续拆分与能力会复制这些原语；provider 与 TUI 可分叉但同依赖共享原语；能力补齐最后因为每项需要稳定的门禁、原语与沙箱。

单模块纪律：每刀主模块唯一；跨模块只允许薄装配（接线/快照同步/文面同步），禁业务逻辑；跨模块装配刀单独列出并标注豁免范围。

## 3. Wave 0 — hygiene 与门禁

### K0.1 benchmarks/tests 去 RTL（E1）

- 问题：4 文件含 `SysUtils`（§0），与 bridge §2.2.1 冲突。
- 根因：门禁只查 `src/`，benchmarks/tests 漏网；`test_provider.lpr:46` 以注释豁免但无脚本承认。
- 目标形态：`src+programs+tests+benchmarks` 零 RTL uses，唯一例外为 `tests/provider/test_provider.lpr` B10 异类异常模拟（见下）。
- 整改方案：
  1. `benchmarks/tui/bench_tui.lpr:16`、`benchmarks/phase1/bench_phase1.lpr:16` 删除 `SysUtils`，改用 `nextpas.core.text.conv`/`core.exception` 等价能力；若 bench 框架依赖 RTL 格式化，先记 core 反哺候选，不在 bench 内保留。
  2. `tests/workspace/git/test_git.lpr:6` 删除 `SysUtils`（`GetTempDir` 经已用 `core.fs`，`IntToStr` 改 `core.text.conv`）。
  3. `tests/provider/test_provider.lpr:46` 的 `SysUtils` 保留为显式豁免：B10 验证产品 `on E: TObject` 密封 core 系之外的异类异常，替身必须真正属于另一异常族才非测试剧场；脚本 allowlist 承认该单文件，注释写明豁免理由。
  4. `scripts/check-modules.sh` 的 RTL 检查从 `SRC` 扩大到 `SRC+programs+tests+benchmarks`，附单文件豁免表。
- 涉及范围：benchmarks 2 文件、tests 2 文件、scripts 1 文件、docs（对应 CONTRACT 只改门禁描述，不改语义）。
- API/架构调整：无公开 API 变更；门禁脚本行为变更（检查面扩大）。
- 实现顺序：本刀 Wave 0 首刀（§2 总序起点），无前置。
- 前置依赖：无。
- 测试与验证：`make check-modules` 红转绿；`make bench-phase1 bench-tui` 编译运行通过；`make test-provider` 与 git 门测绿；`grep -rn "SysUtils|Classes|Math|StrUtils|DateUtils" src programs tests benchmarks --include="*.pas" --include="*.lpr"` 仅剩豁免单文件命中（注释行除外需逐条清理）。
- 性能要求：bench 输出数值变化在阈值生成器噪声内；`make bench-check` 全绿。
- 兼容性/迁移影响：零行为变更；B10 豁免为测试替身，不进产品路径。
- 完成标准：除豁免单文件外零 RTL；脚本扩大后 `make check-modules` 绿；全量 `make test` 绿。

### K0.2 check-duplication 扩规则（E2/E3/A2/A5 部分）

- 问题：脚本 95 行只守用量/路径（tools 侧）/token/Retry-After/主子重试，漏 JSON helper、cells 路径重影、取消镜像、倒数计时。
- 根因：规则随问题补，未随反思补。
- 目标形态：新增 5 条可执行规则，命中即红。
- 整改方案（scripts 单模块刀，不碰业务）：
  1. JSON 标量：禁止 `tools.*`/`permission` 各自定义 `StrField/GetStrField/NumField/TryJsonStrField` 新实现，指向 `code888.shared.jsonscalar`（K2.1 落地前先告警后强制）。
  2. 路径：禁止 `tui.*cells` 自实现归一，指向 core 单源（K2.2 落地前先告警）。
  3. 取消令牌：禁止新增 `IAsyncCancellationToken` 适配实现，指向单源（K2.4）。
  4. 倒数计时：禁止新增 `RemainMs/SetTick` 形计时，指向单槽原语。
  5. 重试命名：禁止 `runtime.pas` 新增 `Retry*` 转发，指向 `runtime.retry`。
- 涉及范围：`scripts/check-duplication.sh`、对应文档说明。
- API/架构调整：无。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K0.1。
- 测试与验证：故意放一个临时重复即红，删除即绿；`make check-duplication`（若无目标则直跑脚本）绿。
- 性能要求：无。
- 兼容性/迁移影响：K2.1/K2.2/K2.4 落地前两条为告警（warn），落地后转硬门（fail）；本刀明确标注哪条是 warn。
- 完成标准：5 规则落脚本且文档化；现有违反以 warn 列出清单，不在本刀改业务。

### K0.3 阈值生成器进流程（P3）

- 问题：阈值手工（实测×5），生成器只预警。
- 根因：生成器输出未进变更流程。
- 目标形态：手工阈仍为准，生成器输出进 MR 差值评论，漂移自动可见。
- 整改方案：`scripts/gen-bench-thresholds.sh` 输出格式固定为评论片段；`docs/tui/PERFORMANCE.md` §4 注明手工阈为准 + 生成器评论义务；CI 或落盘流程要求 bench 改动附生成器输出。
- 涉及范围：scripts、docs/tui/PERFORMANCE.md、bench 文档。
- API/架构调整：无。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K0.1。
- 测试与验证：跑一次生成器并粘贴输出，阈值差在 4-40× 预期内；`make bench-check` 绿。
- 性能要求：本刀不改阈值。
- 兼容性/迁移影响：无。
- 完成标准：文档写明流程 + 一次真实输出存档；后续 bench 改动缺输出即打回。

## 4. Wave 1 — 权限与沙箱（正确性天花板）

### K1.1 `ppUnspecified` 迁移（E6，workspace/permission 单模块）

- 问题：缺键走旧语义，fail-closed 只覆盖显式非法。
- 根因：存量兼容盖过安全承诺。
- 目标形态：缺键告警 + 迁移期满按 read-only；profile 矩阵可审计导出已覆盖规则导出。
- 整改方案：
  1. `ParsePermissionProfile` 保持 `ppUnspecified` 值，但 `Decide` 入口对 `ppUnspecified` 打警告事件（落事件轨，不静默）。
  2. 新增 `PermissionDeprecation Due` 常量（`code888.version` pin，先改 pin 再改值，见 version CONTRACT §5）。
  3. `ExportPermRules` 扩展 profile 矩阵导出（含 `ppUnspecified` 计数）。
  4. K4 文档（`os-sandbox-draft.md` 或 permission CONTRACT §4.9）写明迁移截止判定（某版本后缺键按 read-only）。
- 涉及范围：`src/code888.workspace.permission.pas`、`src/code888.version.pas`（常量）、`tests/workspace/permission/test_permission.lpr`、permission CONTRACT。
- API/架构调整：`Decide` 语义在迁移期不变，增警告事件；期满语义收紧需单独一刀并同步 CONTRACT 大版本号说明。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：Wave 0。
- 测试与验证：缺键告警断言 + 显式非法仍 read-only + 存量旧配置零回归；`make test-permission` 绿。
- 性能要求：纯函数路径零分配保持；`Decide` 无 IO。
- 兼容性/迁移影响：迁移期内零行为变更，仅增警告；期满变更提前一版本公告。
- 完成标准：缺键可观测、可计数、可导出；文档有截止条款；门测覆盖三态（缺键/非法/显式）。

### K1.2 沙箱内核强制面最小（M5，workspace/permission + core 反哺）

- 问题：映射表无内核强制，bwrap 只做可用性检查。
- 根因：强制面在 core 侧未落地，code888 侧只有裁决。
- 目标形态：档位打底保留 + deny 内核强制 + `restrict_network` + 自定义 extends；非法必落 read-only。
- 整改方案：
  1. code888 侧（permission 单模块）：`ProfileConfig.extends` 解析 + deny 列表 + `restrict_network` 布尔；`SandboxProfileForPermission` 映射表沿用；`cli.analyze` 的 bwrap 检查保持，其他模式走同一映射。
  2. core 侧无需 worktree：`TSandboxProfile` 五档 + `TSandboxPolicy`（deny 列 + `RestrictNetwork`）+ `PolicyForProfile` 纯映射已随 K4-0（core `3a61479f59`）落 main，直接复用；`runtime.env` 经 `PolicyForProfile` 组装（K4 已接线处复核）。
  3. 三仓对照短表写入 permission CONTRACT（借 grok `extends`/deny/`restrict_network`，拒整盘默认读；借 codex 违禁回落 read-only）。
- 涉及范围：`code888.workspace.permission.pas` + `cli.analyze.pas` 接线 + tests + CONTRACT（core 零改动）。
- API/架构调整：permission 增 extends/deny/network 字段；core `PolicyForProfile` 直接复用（`module-registry.md` + bridge §4 已登记 process.sandbox）。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K1.1（core worktree 前置取消：K4-0 已落 main）。
- 测试与验证：deny 命中拒绝 + 网络限制断言（fake 传输层）+ 自定义 extends 合并 + 非法回落；`make test-permission` 绿；`make clean` 后全量重建验证（07:13 前 core 瞬态缺 TSandboxProfile 致基线红，07:14 起恢复，见 §13 R4）。
- 性能要求：裁决路径不新增 IO；deny 匹配预编译。
- 兼容性/迁移影响：默认档语义不变；自定义 profile 缺失仍 fail-closed。
- 完成标准：deny/network/extends 三断言绿；非法配置必 read-only；core 零改动故无合并事项。

### K1.3a 外发脱敏纯函数（G-secrets，workspace/permission 单模块）

- 问题：脱敏只在导出计划，无独立纯函数。
- 根因：安全外发未独立成件。
- 目标形态：外发经脱敏（secret 键/`Bearer`/PEM 整块→`[redacted]`）。
- 整改方案：permission 单模块新增敏感键表 + 脱敏纯函数（对标 `xai-grok-secrets`）。
- 涉及范围：permission、tests、docs。
- API/架构调整：增脱敏纯函数。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行（K1.3a→K1.3b）。
- 前置依赖：K1.2。
- 测试与验证：脱敏 4 类断言；`make test-permission` 绿。
- 性能要求：脱敏正则预编译，热路径零重复编译。
- 兼容性/迁移影响：脱敏只改输出面，不改存储真源。
- 完成标准：脱敏断言绿。

### K1.3b TLS 根存储装配（G-extra-ca，provider 单模块）

- 问题：TLS 根存储无独立面。
- 根因：传输加固未走共享根存储。
- 目标形态：TLS 走共享根存储，code888 不自建 TLS。
- 整改方案：实证结论——core 侧 `TSSLQuick.SecureClient` 已走 `WithSystemRoots`（`tls.quick.pas:113`），H1 出站经 `SecureClientContext`（`http.impl.h1.client.pas:372`）默认即系统根；core 侧无 `WithExtraCA/Bundle` 面（`CODE888_EXTRA_CA_BUNDLE` 式独立面缺）。故本刀收敛为：code888 侧不自建 TLS（零新增，手写 `NewTlsConfig`/`ISSLContext` 即红，由 check-modules TC-DEP 守）；`CODE888_EXTRA_CA_BUNDLE` 透传记为 core 反哺候选 C7（`tls.quick` 加 `WithExtraCA` 面，一次一 worktree），不阻塞本轮。
- 涉及范围：provider.transport/http 装配（零改动复核）、tests、docs。
- API/架构调整：传输面只用 core 面；候选 C7 登记。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行（K1.3a→K1.3b）。
- 前置依赖：K1.3a。
- 测试与验证：H1 默认出站仍经系统根断言（fake 传输层，不碰真网）；core 无自建 TLS 代码复核（`grep TSSLQuick.NewTls|ISSLContext.Create src/` 零命中）。
- 性能要求：无额外握手开销。
- 兼容性/迁移影响：默认传输行为不变。
- 完成标准：无自建 TLS 代码；透传断言绿；C7 已登记。
- 完成标准：脱敏断言绿；传输面无自建 TLS 代码。

## 5. Wave 2 — 共享原语去重（复用度主战场）

纪律：本波每刀先改 registry/bridge 登记再改代码；core 反哺一次一 worktree。

### K2.1 JSON 标量单源（E3/R2-j）

- 问题：4 helper 并存。
- 根因：缺共享 helper。
- 目标形态：`code888.shared.jsonscalar`（L2 底座，类比 `shared/tokens`）为单源；四处薄委托；core 反哺候选登记（若 core.json 侧收则再迁，不在本刀强迁）。
- 整改方案（分 2 步，同波内顺序执行）：
  1. 新底座单元 + 门测（`tests/` 底座门测或就近门测，CONTRACT 四件套最小）。
  2. permission/tools 4 调用方各薄委托（每调用方独立小提交，但同波内）。
- 涉及范围：新增共享单元 + 4 文件委托 + registry/bridge 登记 + tests。
- API/架构调整：新增底座 API；旧 helper 标 deprecated 转发，不在本波删除。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K0.2（规则先行）。
- 测试与验证：等价断言（空/坏类型/缺字段）+ 全量 `make test` 绿。
- 性能要求：纯函数，零堆分配保持。
- 兼容性/迁移影响：旧名保留转发，零调用方 break。
- 完成标准：新 helper 覆盖 4 语义；4 文件实现体只剩一行转发；脚本规则转硬门。

### K2.2 路径判定单源（E2/R2，core 反哺主刀）

- 问题：双实现 + tui 不能依赖 permission（registry 层约束：tui 允许 `core.tui/session只读/workspace-git/restore只读`，无 permission）。
- 根因：通用路径能力缺 core 底座。
- 目标形态：`nextpas.core.path/fs` 内 `PathWithinRoot` 单源；permission 与 `tui.runtimeport.cells` 双薄委托；`TuiPathWithinRoot` 保留为 inline 转发或删除。
- 整改方案：
  1. core worktree 落单源（含 `Normalize+ToSlash+前缀` 语义冻结 + core 侧门测）。
  2. code888 permission 侧改委托（permission 单模块刀）。
  3. code888 tui 侧删 `CellPathWithinRoot` 实现改委托（tui 单模块刀）。
- 涉及范围：core + 2 模块 + registry/bridge + tests。
- API/架构调整：core 增单源；code888 删实现留委托。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K0.2；core worktree。
- 测试与验证：越界/相对/斜杠/大小写断言双侧绿；`make test-permission test-workspace test-tui` 绿。
- 性能要求：归一化单次遍历，不重复分配。
- 兼容性/迁移影响：语义冻结，旧用例零修改全绿。
- 完成标准：两域实现体删除；脚本路径规则全仓覆盖；core 合并合规。

### K2.3 有界 FIFO 单源（D5/R2-q）

- 问题：steer/queue/inbox 三套，cap 同值异族。
- 根因：无共享队列原语。
- 目标形态：语义文档单源化——三处 cap/丢弃/计数语义显式同源注释 + 门测钉住；steer（锁守卫跨线程）与 queue（单线程环形）与 jobs（落轨淘汰）保持三实现（语义不同，不硬并）。
- 整改方案（runtime 单模块刀）：
  1. `TSteerBox` 头注写明与 `TInputQueue` 的语义分野（锁/线程/落轨）+ cap 同值 `8` 的有意一致（`kSteerMaxPending` 与 `kJobMaxJobs` 同值不同族，文档化）。
  2. `TInputQueue` 头注写明环形无锁单线程约束 + 与 steer 的分野。
  3. 门测加三处语义 parity（顺序/截顶/计数），不合并不改行为。
- 涉及范围：runtime 内注释 + tests/runtime。
- API/架构调整：零 API 变更；泛型原语列为后继（core.collections 侧收敛时再迁）。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K2.1。
- 测试与验证：顺序/截顶/计数断言；`make test-runtime` 绿。
- 性能要求：锁粒度单实例，稳态零分配。
- 兼容性/迁移影响：cap 值不变，行为不变。
- 完成标准：语义分野文档化 + parity 门测绿；硬合并明确后继。

### K2.4a 取消令牌单源（A2/R2-c，runtime 侧改委托，单源归 tools）

- 问题：取消镜像（`tools.exec.pas:37` 与 `runtime.subagent.pas:40` 互指镜像）。
- 根因：同接口两实现。
- 目标形态：取消适配唯一实现（`tools.exec.TTurnCancelAdapter`），`runtime.subagent.TTurnCancelAsyncView` 改为薄包装转发（零自有逻辑）。
- 整改方案（执行期事实修订 R6）：初稿写“保留 runtime 侧”有误——实证两差异否决之：①语义：tools 侧 `WaitForCancel(0)` 为事件 backed 无限等待（`WaitCancellation(High(Int64))` 单次唤醒），runtime 侧仅 `Exit(IsCancelled)` 轮询，前者为后者超集；②分层：tools 为 L2、runtime 为 L3，`check-modules` 禁低层引高层（`2<3` 即 REVERSE-DEP），单源只能落在 tools 侧。`TTurnCancelAsyncView` 保留类名（`test_retry` 构造点兼容），内部持 `FInner: IAsyncCancellationToken`（`CreateTurnCancelAdapter` 建），全部 7 方法纯转发；`AsyncTurnCancel` 不变。
- 涉及范围：runtime.subagent 主改 + tests/runtime（`test_retry` 复用，不新增语义）+ check-duplication 规则 8 收紧（`TTurnCancelAsyncView` 实现体出现即红，仅转发豁免）。
- API/架构调整：删除一处实现；类名与构造签名保留，零调用方 break。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行（K2.4a→K2.4b→K2.4c）。
- 前置依赖：K2.3。
- 测试与验证：取消透传断言（`TestWaitShared` 复用）+ 无限等待升级断言（`WaitForCancel(0)` 在源取消后为 True，经 `TTurnCancelAsyncView`）；`make test-runtime` 相关门测 + `make test-tools` 绿。
- 性能要求：取消桥零额外线程。
- 兼容性/迁移影响：旧名保留，语义只增不减（轮询→事件等待）。
- 完成标准：镜像实现体删除；自有取消状态正则 `FSrc|FLocal|FCbs|WaitCancellation` 在 `src/code888.runtime.subagent.pas` 实现段零命中（逻辑只剩 tools.exec 一处委托）。

### K2.4b 倒数计时单源（A5/R2-t，tui+runtime 序列，先 tui 后 runtime）

- 问题：倒数双实现（`session.state.pas:122` 与 `runtime.retry.pas:68` 同形）+ `runtime.pas:244` 第三重复。
- 根因：计时原语未共享；两域时钟基不同（runtime tick `UInt64` ms 域带回绕守卫，tui UI 单调钟 `Double` 秒域无回绕守卫且回归膨胀）。
- 目标形态：单源 = `runtime.retry.RetryRemainNow`（tick 域，回绕守卫）；`runtime.pas.RetryRemainNow/RetryNoteText` 改纯转发；tui `SessionRetryDecayS` 改秒→ms 投影薄委托（`Round((Now-Applied)*1000)` 经单源折算后 `div 1000`，负窗 clamp 0 保留）。
- 事实修正（执行中发现，先修订再执行）：tui 旧实现时钟回归（Now<Applied）按负流逝膨胀窗口（3000ms→4000ms→4s），单源守卫返回窗口原值（3s）；委托修复该角为 bugfix，无门测覆盖回归分支（`TestK88PreviewCountdown` 仅单调序列，`TestK88RetryRemainNow` 已钉回绕守卫），属目标范围内修正。
- 整改方案：先 tui 侧改委托（tui 单模块刀，`tui.session.state` 增 `uses code888.runtime.retry` 纯函数，`check-modules` L4→L3 朝内合法；registry tui 行补“+ `runtime.retry` 纯函数（倒计时单源，K2.4b）”一行），再 runtime 侧收敛（runtime 单模块刀，`runtime.pas` 实现体改两行转发），两小步顺序执行。
- 涉及范围：tui.session.state、runtime.retry、tests。
- API/架构调整：删一处实现，旧名转发一版本。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行（K2.4a→K2.4b→K2.4c）。
- 前置依赖：K2.4a。
- 测试与验证：decay/countdown 等价断言（`TestK24bDecayDelegatesSingleSource`：零流逝/500ms/超窗 clamp/零窗/回归守卫；`TestK88PreviewCountdown` 零修改全绿；`TestK88RetryRemainNow` 零修改全绿）；`make test-tui test-runtime` 绿（实测：test_tui_session 128/128，test_phase1 165/165，test_retry 9/9；dup 规则 9 已硬化为委托判定，合规静默）。
- 性能要求：计时热路径零分配（委托为两次整数运算 + 一次单源调用，无堆分配）。
- 兼容性/迁移影响：旧名保留转发一版本，删除列为后继（K5.2 删除 `runtime.pas` 两转发改直引）。
- 完成标准：双实现删除其一，只剩单源（`SessionRetryDecayS` 含 `RetryRemainNow` 且无直算；`runtime.pas.RetryRemainNow` 含 `runtime.retry.RetryRemainNow` 且无 `Elapsed` 自算；dup 规则 9 硬化看守）。

### K2.4c Budget 分名（A4/R2-b，shared+tui 序列）

- 问题：Budget 三义碰撞（计费 `WeightedTokens/Deduct`、显示 `FormatTokensCompact`、动画 `motion.pas:59 MotionBudgetOK`）。
- 根因：命名未分区。
- 目标形态：计费/显示/动画三名分区。
- 整改方案：`WeightedTokens/Deduct` 保留计费；`FormatTokensCompact` 保留显示；`MotionBudgetOK` 改名 `MotionFrameOK`（或等价非 Budget 名），grep 全仓调用方同步。已落地：`MotionFrameOK` 为正名，`MotionBudgetOK` 保留一版本 deprecated 转发（`motion.pas`），门测双断言（正名三态 + 旧名转发两态）；生产调用方零命中旧名（`grep MotionBudgetOK src` 仅单元自身 + Plan/registry 文档）。**t13i 终态订正**：两个函数连同 `kMotionMaxRows`/`CODE888_MOTION_MAX_ROWS` 一并**退役**——判据在 `src/` 内零调用点，且「动画行数上限」这条策略在本仓无承载面（唯一逐帧变样式的面是状态行固定容器行，不可淘汰不滚动），三仓对照亦一致不卡行数（UX.md §1.4）。命名分区的目标因此**更强地**达成：动画域现在一个 `Budget` 字都没有。
- 涉及范围：shared.tokens、tui.motion、调用方文档与门测名、tests。
- API/架构调整：动画预算改名 + 一版本转发。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行（K2.4a→K2.4b→K2.4c）。
- 前置依赖：K2.4b。
- 测试与验证：分名后双断言（`test_motion` 6/6：正名零行/限行/超限 + 旧名转发）；`make test-runtime test-tui` 绿（实测：test_steer 10/10 含新增 `TestK23BoundedParity`——steer cap/jobs cap 双钉 8 + steer 有界丢最旧 vs queue 无界增长分野）。
- 性能要求：无（纯函数改名零开销）。
- 兼容性/迁移影响：改名同步文档与门测名；旧名保留一版本转发后删除（删除列为后继）。
- 完成标准：`Budget` 串只指计费（`grep Budget` 人工复核：动画生产名已无 Budget）；动画名不含 Budget（`MotionFrameOK`）。**t13i 后**：动画域已无该名，判据整体退役（见上）。
- 完成标准：镜像实现体删除；计时双实现删除；`Budget` 串只指计费（`grep Budget` 人工复核）。

## 6. Wave 3 — provider 收敛

### K3.1 三适配骨架复用（D3，provider 单模块）

- 问题：1066/949/1028 同形骨架。
- 根因：实例装配面（key/env/baseURL/model/options/transport/scripted/重试泵参数 14 方法）三家逐字复制；mapper 与传输骨架未分离。
- 事实修正（执行前侦察，先修订再执行）：`adaptercommon` 已有流式泵/重试泵/401 守卫单源（K63/K64/K70/B8），但**实例装配面无基座**：三家 `FAPIKey/FKeyEnvName/FBaseURL/FModel/FStream/FTemperature/FMaxTokens/FToolChoice/FTopP/FStop/FTransport/FLastRequest(JSON)/FMaxStreamRetries/FStreamRetryBaseMs` + 14 方法（SetAPIKey/APIKey/SetKeyEnvName/RefreshAPIKey/SetBaseURL/SetModel/SetStream/SetTemperature/SetMaxTokens/SetToolChoice/SetTopP/SetStop/SetCompletionOptions/SetTransport/SetStreamRetryPolicy/SetScriptedResponse/ClearScriptedResponse/RaiseStatusError）逐字同形，仅三处协议差异（anthropic `SetMaxTokens` 钳默认 + `FTopK`/`SetTopK` 独有；openai/responses `FSeed/FFrequencyPenalty/FPresencePenalty`；`SetScriptedResponse` content-type 分支：openai/anthropic 按 `FStream` 切换 event-stream/json，responses 恒 json）。
- 目标形态：公共适配器基座（key/env/baseURL/model/options/重试装配）单份；三 mapper 保留协议差异。
- 整改方案：`adaptercommon` 新增 `TCompatAdapterBase = class(TInterfacedObject)`（provider 同模块内聚，不跨模块）：装配面 14 方法 + 字段 + `ApplyCompletionOptions/EmergeEffectiveOptions` 模板（`ApplySamplingExtras/EmergeSamplingExtras` 虚方法收协议差异：openai/responses 挂 seed/penalties，anthropic 挂 top_k + max_tokens 默认）；`openai/anthropic/responses` 改继承基座，仅留 `ChatURL/MessagesURL/ResponsesURL + BuildOutbound + ChatCompletion(Opts) + GetModels + Build*RequestJSON/Parse*` 协议差异；`EffectiveOptions` 公共 7 腿入基座模板；`coremapping/reqmapping` 保持纯映射。
- 涉及范围：`src/code888.provider.*.pas` + `tests/provider/test_provider.lpr` + provider CONTRACT。
- API/架构调整：内部基座新增，公开 `TLLMProvider` 不变。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：Wave 2（重试单源结论）。
- 测试与验证：三协议等价断言零修改全绿 + 新增第 4 协议演练（mock 协议只加 mapper：基座子类 + `BuildOutbound` 覆写即装配可用，门测断言装配面继承可用）；`make test-provider` 绿。已落地（实测 174/174：`TestK31FourthProtocolMapperOnly` + `TestK31AssemblyParity`；`check-modules` 149 单元绿）。
- 性能要求：装配路径零额外拷贝；流/非流等价（基座方法全为字段直写，虚方法仅采样 extras 两处）。
- 兼容性/迁移影响：零公开 API 变更（类名/`TLLMProvider/ILLMProviderOpts` 接口面不变；`SetTopK` 保留 anthropic 独有，`SetSeed/SetFrequencyPenalty/SetPresencePenalty` 保留 openai/responses；`SetKeyEnvName/RefreshAPIKey` 语义逐字入基座）。
- 完成标准：骨架重复删除（三家装配面实现体归零，`grep -c FAPIKey` 三文件仅留声明或归零）；新增 mock 协议改动面只在 mapper。

### K3.2 HTTP 推转拉收敛（D6，provider + core 反哺）

- 问题：`TSSEBridge` + 线程 + 有界管道多一跳。
- 根因：core H1 推模型（`RoundTrip` 阻塞期间经 `ResponseBodyChunk/ResponseStatus` 同步推回调）；v1 快照伪活流后 v2 以 sink→有界管道 + feeder 线程适配成拉式 `IReader`。
- 事实修正（执行前侦察，先修订再执行）：桥已有背压与上限可测——core 管道有界 4KiB（`core.io.pipe PIPE_BUF_SIZE=4096`，满阻塞写侧/读侧泵推进释放，天然背压）；错误体封顶 1MiB（`CODE888_SSE_ERR_BODY_CAP`）+ feeder 收束限时 5s（`CODE888_SSE_ERR_SETTLE_MS`）+ idle 看门狗 120s（`CODE888_SSE_IDLE_TIMEOUT_MS`，总 10min 上限内）；桥泄漏可观测（`SSEBridgeLiveCount` Create+1/Destroy-1，门测钉住无泄漏）。缺的是**在途字节上限的可观测断言**：`FPending`（写-读差）仅作等待谓词，无上限、无门测。
- 目标形态：core 原生拉面可用后删桥；此前桥加背压上限可测。
- 整改方案（provider 单模块刀，不碰 core；删桥列为 core 拉面落地后的后继）：
  1. 背压上限可测：`TSSEBridge` 新增 `MaxPendingBytes` 只读观测（`FPending` 高水位 `FPeakPending`，`PeakPendingBytes` 公开读），门测经 `TCannedCoreHttpTransport` 大 body 活流断言峰值有界（≤ 管道 4KiB + 单块 4KiB + 头余量，即 ≤ 16KiB）+ 错误体封顶 1MiB 既有断言保留。
  2. core worktree（后继）：H1 拉面（或等价 pull 接口）+ core 侧门测；provider 侧删桥改直读，保留 `OpenSSE` 签名。
- 涉及范围：core.http + `provider.http/transport` + tests。
- API/架构调整：`OpenSSE` 签名不变，实现换直读（后继）；本刀仅加只读观测（`PeakPendingBytes`），零行为变更。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K3.1；core worktree（仅删桥后继需要；本刀背压观测无前置）。
- 测试与验证：分块 SSE 活流 E2E + 背压上限（新增峰值有界断言）+ 断连诚实失败；`make test-provider` + 真流式 pty E2E 绿。已落地（实测 174/174：`TestK32BridgeBackpressureBounded` 64KiB 活流峰值 ≤16KiB 且非零；执行中揪出真死锁——feeder 兜底拷贝先行，大 body 在状态送达前写满 4KiB 管道（读侧无 Rd 可排空，idle 30s 报假因），已修为状态先行（头语义，`SSEFeederProc` 补状态→兜底拷贝→封口；属目标范围内修正）；`ISSEBridge` 探测面提 interface 段，桥内部不外泄）。
- 性能要求：流首帧延迟不劣化（观测为两次整数比较 + 条件赋值，无锁外开销；状态先行反而提前放行头等待）；背压上限可配置可测（常量走 version 单源）。
- 兼容性/迁移影响：零签名变更（`OpenSSE/ISSEBridge` 既有方法零改；新增 `PeakPendingBytes` 只读 + 装饰读侧透传）。
- 完成标准：桥代码删除（后继，core 拉面落地后）；本刀：峰值观测落地 + 门测钉住有界（`TestK32`）；线程数减少可观测（后继删桥时以 `SSEBridgeLiveCount` 恒零验证）；E2E 绿。

### K3.3 采样解耦与 token 估算独立（G-sampler，provider 单模块）

- 问题：provider 与 runtime 耦合高于 grok sampler（actor 推理层无 shell 耦合）。
- 根因：采样策略与宿主未分离；token 粗估（4 字符 1 token）栖身 `runtime.compact`（压缩簇），估算与计费（`WeightedTokens/Deduct`，`runtime.turn` 宿主）分处两域无独立面。
- 事实修正（执行前侦察，先修订再执行）：生产从未设置采样温度（`grep SetTemperature src/code888.runtime.*.pas` 零命中；一切走 `TCompletionOptions` 哨兵 + 适配器缺省），故数值型 preset（creative/balanced 等温度字面）无代码锚点——臆造即 fabricate，本刀拒绝；只做可注测的策略面 + 估算搬家。估算调用方：`compact` 内 3 处 + `ops.pas:815` 1 处 + `test_compact.lpr` 2 断言。
- 目标形态：采样策略面独立，token 估算独立函数。
- 整改方案（provider 单模块刀 + runtime 调用点薄改，不加逻辑）：新单元 `code888.provider.sampling`（`layer()=1`，L3→L1 朝内合法；`uses protocol + provider`，无环）：`EstimateMessageTokens` 逐字搬入（独立纯函数；`compact` 内实现删除，`compact/ops/test_compact` 改调本面）+ `ISamplingPolicy`（`Name/Apply/Describe`）+ `RegisterSamplingPolicy/NewSamplingPolicy` 注册表（内置 `'default'` 直通哨兵；数值 preset 明确不做，缺锚点）；运行时装配不动（`CompactProvider` 分流保持）。
- 涉及范围：provider（新单元）、runtime.compact/ops（调用点）、tests（provider 新断言 + test_compact 改 uses）。
- API/架构调整：新增策略接口（`code888.provider.sampling`），运行时装配不动。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K3.1。
- 测试与验证：策略切换 + 估算边界断言；`make test-provider` 绿。已落地（实测 provider 174/174：`TestK33SamplingPolicy` 默认直通/注入/未知点名 + `TestK33EstimateTokens`；`test_compact` 16/16 含新增单源等价断言；`compact` 内实现删除改纯转发，`ops` 直调单源；`check-modules` 149 单元绿——新单元 `layer()=1` 无环）。
- 性能要求：估算纯函数（搬家前后同一算式，零堆分配变化）。
- 兼容性/迁移影响：默认策略不变（`compact` 转发保留旧名，调用方零改；删除列为后继）。
- 完成标准：新策略可注入可测（注册表 + 门测）；估算与计费分名（`EstimateMessageTokens` provider.sampling vs `WeightedTokens/Deduct` runtime.turn，名域已分，门测钉住）。

### K3.4 模型泛接入文档化（M9，provider 单模块）

- 问题：75+ 表缺口被误读为必须自研。
- 根因：泛接入点未文档化。
- 目标形态：`BuildCompatProvider` + `AddLocalModel` 文档化可用，cost 表明确不做。
- 整改方案：provider CONTRACT + `vendor-protocols.md` 补泛接入用法与本地表；明确拒 cost 表。
- 涉及范围：docs + tests（本地表断言已存在则补文档）。
- API/架构调整：无。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K3.1。
- 测试与验证：本地表装配断言绿；文档可执行（按文档步骤可接通 mock）。已落地（`vendor-protocols.md` §3.5 三步：兼容网关/本地登记/不做清单，每步注 pin 门测名；`TestRouteLocalModel` + `TestRouteCompatDistinct` 既有绿零修改；`make docs-check` 绿——顺带修复 K2.4a 遗留的方括号圆括号误链两处 BROKEN）。
- 性能要求：无（纯文档刀）。
- 兼容性/迁移影响：无。
- 完成标准：文档闭环；不再出现自研 75+ 表的需求。

## 7. Wave 4 — TUI 拆分与护栏

### K4.1 mermaid 首刀拆分（D2，tui 单模块）

- 问题：4377 行单文件。
- 根因：渲染/布局/模型同文件。
- 目标形态：拆 render/layout/model + 薄门面（"diff" 字面修正：本文件无 diff 引擎，
  按数据流三段拆——model=类型/串工具/全解析器，layout=分层布局算法，
  render=画布/绘制/主入口；门面只保公开入口）。
- 事实修正（执行前侦察，先修订再执行）：外部消费面极小且已钉死——`test_mermaid`
  仅用 `TuiMermaidRender/TMermaidArt/TuiMermaidKindOf/TMermaidKind/SplitSrcLines/DecodeEntities`
 （33 用例全绿基线），`scrollback.mermaid` 仅用 `TMermaidArt+TuiMermaidRender`，
  `scrollback.types` 仅用 `TMermaidNodeHit` 类型；`mlDashed` 等仅注释提及。
  故门面 = 3 类型别名（Kind/Art/NodeHit）+ 4 函数转发（Render/KindOf/Split/Decode），
  约 15 行，有文档化存续理由（保 128 处测试引用 + 2 消费单元零改），非 E5/A1 式
  待删壳。model 接口保留解析入口（ParseGraph/Class/Er/State/Sequence/Pie/BuildPieRows）
  供 render 调用；layout 接口保留 ComputeRanks/LayoutFlowchart/LayoutSequence/
  CollectNodeHits/InNodeBox/IsBackEdge/GroupRect；其余内聚实现段。`bench_tui`
  无 mermaid 项（性能门=全量 bench-check 不退化 + 零逻辑改动）。
- 整改方案：tui 内拆分（不跨模块），公共入口签名不变；逐字搬移零逻辑改动
  （4x 图分支重复本次不动，列后继）；每拆一步跑 `make test-tui`。
  依赖链 model ← graph/canvas ← layout ← draw ← render ← 门面，无环；同层 tui 内聚合法。
  （`LayoutFlowchart` 体随其调用的 draw 符号入 draw 簇——体调用 Draw* 即归属 draw；
  `DrawBox` 体留 layout 簇，总装在 draw 经 uses 取用，方向仍朝内。）
- 涉及范围：`src/code888.tui.mermaid.pas` + tests/tui + TUI CONTRACT。
- API/架构调整：内部单元拆分，公开渲染入口不变。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：Wave 2 原语就绪。
- 测试与验证：`make test-tui`（含 test_mermaid 33 用例）零修改全绿 + tmux E2E（组框/自环/标签）绿。已落地见下落地记录。
- 性能要求：`make bench-tui` 与 `bench-check` 不退化（零逻辑改动；逐字搬移前后 `bench-check` 全绿）。
- 兼容性/迁移影响：零公开行为变更（门面签名逐字保留 + 枚举值常量 relay；六簇为 tui 内聚，外部仍只见门面）。
- 完成标准：主文件 4377→门面 378 行（+ model 389/graph 534/canvas 244/layout 705/draw 1365/render 1306）且门测零修改绿；`session/view` 拆分列为后继刀，不在本刀动。
- 落地记录：`code888.tui.mermaid.{model,graph,canvas,layout,draw,render}` + 薄门面（类型/常量/枚举值/公开入口 relay）。
  执行中修正三处（属目标范围内修正）：①类型别名不带枚举标识入域——门面补 30 个枚举值常量 relay（`mkGraph` 等测试引用恢复）；②`IsDotted/NodeIndex/kbU..kbR` 体与使用分处两簇——decl 随体所在簇（graph/canvas），使用方 `uses` 补链；③`ParseSequence` decl 误写函数（原为过程）——对齐原签名。
  门测 test_mermaid 33/33 零修改绿；`check-modules` 156 单元绿；`check-duplication` 绿（仅剩 K5.2 已知 WARN）。
  全量回归：`make test-tui` 27 套件 0 failed（exit 0，含 scrollback 两消费单元）；`make bench-check` exit 0（31 PASS 无 FAIL）；
  tmux 像素 E2E `check-tui-pixels.sh` 3 尺寸全过（盒角/mermaid/OSC8）；证据落盘 `{SCRATCH}/k41-test-tui.log、k41-bench-check.log`。

### K4.2 scrollback/render 收敛（D4/A1/A6/E5-tui，tui 单模块）

- 问题：mermaid 渲染双处、diff 标记双处、行号双源、projection 1261 行、render.row 单函数成单元、scrollback 壳滞留。
- 根因：单源重构未收尾（部分条目经执行前侦察证伪，见事实修正）。
- 事实修正（执行前侦察，先修订再执行）：
  1. “mermaid 渲染双处”证伪：唯一渲染调用点 `scrollback.mermaid.pas:160`（`TuiMermaidRender`），无第二实现。
  2. “diff 标记双处”证伪：唯一实现 `scrollback.viewport.pas:248`；`blockrender.pas:128` 为文档化薄委托（“单源 viewport…不自研第二实现”，与 tree.tokens/mermaid 门面同范式），唯一内调点 `:161`，零外部调用。
  3. “行号双源”证伪：`LineNo|LineNumber|RowNo|DisplayRow|BufferRow` 在 viewport/session.view 零命中；`HasDiffMarkers` 的 `:32/:248` 为接口声明+实现（同一函数，非双实现）。
  4. “render.row 单函数”证伪：199 行含 `RenderRowInvertStyle + RenderRow + TColMapArray`（列映射/字素聚类/token 分色/选区反色行域逻辑），且 `render.pas:297/792` 已注“单源 render.row”并委托。A6 二选一取“补足行级职责”侧（已满足）→ 保留，不并回。
  5. “projection 1261 行”为整单元 `scrollback.projection.pas`（1261 行），非单函数；拆分属 K4.1 量级手术，列为后继（与 session/view 拆分同列），本刀不动。
  6. `tree.tokens` 已是唯一入口（`tree.pas:127/185` 文档化委托，`session.export` 经 tree 调用，`test_tree` S42 钉住）→ 转正确认，无改动。
  7. `facade.pas LaunchTui`：E5“删除或转正”二选一取转正——facade 为 cli 唯一入口 + t08 白名单门禁守护的边界（`test_runner` t08 读文件断言存在），删除仅省 46 行 relay 却需外科手术门禁测试并移除既有架构边界；转正 verdict 与 K4.1 门面范式一致。
- 目标形态：委托范式确认（viewport/tree.tokens/门面各守单源）+ scrollback 壳删除 + render.row 保留 + facade 转正 + projection 拆分后继。
- 整改方案（tui 内顺序执行）：
  1. 渲染与标记归一——已收敛，零改动（本条验证结论）。
  2. `render.row.pas`——保留（A6 取职责侧），零改动。
  3. `scrollback.pas` 壳删除（本刀唯一代码改动）：调用方改直引 model——生产 `session.pas:39` 一行 + tests 6 文件（test_scrollback/render/session/sel_session/tree）+ `bench_tui.lpr`；`test_runner` 仅字符串字面断言 facade 内容，不动；删文件后全量编译验证。
  4. `tree.tokens`——转正确认，零改动。
  5. `facade.pas`——转正为 cli→tui 唯一边界（门禁守护），零改动。
- 涉及范围：`src/code888.tui.scrollback.pas`（删）+ session.pas/tests/bench uses 行 + CONTRACT 壳状态描述。
- API/架构调整：删除 1 壳（`TScrollbackModel` 别名改由 model 直供，同名零签名变化）。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K4.1。
- 测试与验证：`make test-tui` 全绿 + 真 TTY 冒烟 + tmux 像素/resize 脚本绿。
- 性能要求：`bench-check` 全绿；脏行/视口阈值不退化。
- 兼容性/迁移影响：删除壳需 grep 全仓调用方（已列齐 1+6+1）；公开渲染行为不变。
- 完成标准：壳删除（`src/code888.tui.scrollback.pas` 不存在且全仓零引用）；委托三处确认；门测零修改绿（除调用方直引改动）。
- 落地记录：7 文件 uses 由 `code888.tui.scrollback` 切 `code888.tui.scrollback.model`（生产 `session.pas:39` + tests 5 文件 test_scrollback/render/session/sel_session/tree + `bench_tui.lpr:33`；另 `session.state.pas/session.export.pas` 早已直引 model/types，属基线内完成；`test_runner` 仅字符串字面断言 facade 内容，不动）后删除 21 行兼容壳。
  全仓零引用验证：`grep scrollback` 残留仅文档/注释与 `test_runner` 门面断言字面（`scrollback intercepted/no scrollback direct`），无 uses 引用。
  `make test-tui` 全绿（27 套件 0 failed，含 t08 门面三断言）；`check-modules` 155 单元绿（156→155 系删壳）；`check-duplication` 绿（仅 K5.2 已知 `runtime.pas` Retry 转发 WARN）；`make bench-check` exit 0（31 PASS 0 FAIL，含 DELTA/COMPLETE/SELHASH/VIEWPORT 四门）；`check-tui-pixels.sh` 3 尺寸过；`check-tui-resize.sh` 3 变径过。
  CONTRACT/ARCHITECTURE 单源边界句同步为“兼容壳已删除（K4.2）”。证据落盘 `{SCRATCH}/k42-test-tui.log、k42-bench-check.log、k42-pixels.log、k42-resize.log`。

### K4.3 性能口径与护栏常驻（P1/P2/P3-tui，tui+bench）

- 问题：领先口径边界未写清；护栏未全常驻。
- 根因：对比文档化不足。
- 目标形态：PERFORMANCE 写清等价路径口径 + 完整 App 全链队列为后继；空闲 CPU 门禁保持； bench 全绿。
- 整改方案：`docs/tui/PERFORMANCE.md` 补口径段（等价路径同机 release，完整 App 未比）；`make bench-check` + `check-idle-cpu` + `check-tui-pixels/resize` 常驻验收。
- 涉及范围：docs + scripts + benchmarks。
- API/架构调整：无。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K4.1-K4.2。
- 测试与验证：`make bench-check check-idle-cpu check-tui-pixels check-tui-resize` 全绿。
- 性能要求：打字帧/全屏/视口/追加吞吐阈值不退化（见 PERFORMANCE §4.1）。
- 兼容性/迁移影响：无。
- 完成标准：口径文档化 + 护栏全绿。
- 落地记录：`PERFORMANCE.md` §4.1 补口径边界段（等价渲染路径同机 release 对比；完整 App 全链路队列未比，列后继，不虚构结论）。
  护栏全绿：`make bench-check` exit 0（31 PASS 0 FAIL）；`make check-idle-cpu` PASS（min 0.066% ≤ 0.1%，2 rounds）；`check-tui-pixels.sh` 3 尺寸过；`check-tui-resize.sh` 3 变径过。
  证据落盘 `{SCRATCH}/k42-bench-check.log、k43-idle-cpu.log、k42-pixels.log、k42-resize.log`（bench 与像素系 K4.2 同轮复用，K4.3 口径段后未改代码，阈值无漂移）。

### K4.4 hunk 独立与压缩显示侧（G-hunk/G-transcript，tui 单模块）

- 问题：hunk 身份与 diff 渲染耦合；压缩决策有事件无显示侧。
- 根因：复用 `xai-hunk-tracker` 与 `xai-compaction-transcript` 思路未落地。
- 目标形态：hunk 身份独立于渲染；压缩段显示复用决策事件。
- 整改方案：tui 内抽 hunk 身份（对标 `xai-hunk-tracker` 17 文件思路，最小实现）；review 同屏复用身份；压缩段 markdown 显示复用 `EK_META_COMPACTED`；现有 `TCompactKnobs` 三旋钮加预算加自动续跑加决策事件为主路径不变，压缩图像预算与远端压缩（`CompactProvider` 分流槽方向）列为可选后继；hover 与多模态预览列为 review 后继（同屏结论先行）。
- 涉及范围：tui review/render + tests。
- API/架构调整：新增 hunk 身份纯函数，渲染只消费身份。
- 事实修正（执行前侦察，先修订再执行）：①身份载体已存在两份同构记录（`port.TWorkspaceDiffHunk` 查询侧 + `review.TReviewHunk` 复核侧，view 注“字段 1:1 同构”），真正缺的是“身份独立值 + 按身份复键”——Accepted 为下标对齐数组，重查乱序即错位；故最小实现取“身份类型 + 复键过程”侧，不新建 hunk 容器单元。②压缩显示侧：`Snap.Messages` 经重放仅剩后缀，`EK_META_COMPACTED` 决策事件有 kept/dropped 但载荷为 JSON——tui 保持 JSON-free（分层：JSON 归 session/protocol，不新增 `core.json` 依赖），调用方以“有压缩决策门 + 日志追加数−快照现存数”推导（`TuiPreviewCompactedTotal`，O(事件数)，零新增 IO）；回滚混入时轻微高估、纯回滚会话无标记——已在代码注释写明，不虚构精确。③`TCompactKnobs` 三旋钮 + 预算 + 自动续跑 + 决策事件已是主路径（`CompactBudgeted` + D34 事件），不动；压缩图像预算与远端压缩（`CompactProvider` 分流槽）列后继；hover 与多模态预览列 review 后继。
- 落地记录：`review.pas` 新增 `TReviewHunkId + ReviewHunkIdOf/ReviewHunkSameId`（文件对 + 新旧起止/计数，正文不参与身份）+ `ReviewRekeyAccepted`（存量按身份保留/新增按默认/消失丢弃/Cursor 钳界；关闭态 noop）+ `ReviewCompactedMarker/ReviewTranscriptPreviewEx`（标记行前置 chrome，旧入口委托 Ex(…,0) 逐字节一致）；`session.view.pas` 加 `SessionViewReviewTranscriptEx/SessionViewReviewRekey` relay；`session.pas` `RefreshTranscriptPreview` 改走 Ex（计数经 `TuiPreviewCompactedTotal`）。
  门测 `test_review` 21→30（身份同/异、复键乱序保留/消失新增/关闭 noop、标记空/文、Ex 前置/零压缩一致）；`test_session` 128/128；`check-modules` 155 绿；`check-duplication` 绿（仅 K5.2 已知 WARN）。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K4.2。
- 测试与验证：hunk 接受/拒绝 + 压缩段显示断言；`make test-tui` 绿。
- 性能要求：hunk 索引 O(log N) 或等价，不扫全文。
- 兼容性/迁移影响：review 行为不变，只增身份。
- 完成标准：身份独立可测；显示侧复用决策事件。

### K4.5 模糊检索独立（G-fuzzy，tools 单模块；graph 只立接口）

- 问题：补全节流已有（前缀恒执行 + 子串防抖 50ms），模糊检索塞在 complete 内；代码图无接口。
- 根因：检索三路（图/模糊/状态）只有 Grep/Glob。
- 目标形态：模糊检索独立单元；代码图只立接口不实现；`gix-status` 线程预算与 `fsnotify` 增量刷新记入 core git/fs 面后继。
- 整改方案：`tools.search` 侧抽模糊检索独立函数（对标 ignore 感知 + matcher + 后台思想，最小实现）；graph 立 `IGraphSearch` 接口空实现 + 后继标记；`fsnotify` 增量刷新替代全量扫列为后继（worktree 池级锁保持不变）。
- 涉及范围：tools + tests/tools + CONTRACT。
- API/架构调整：新增检索函数与空接口。
- 事实修正（执行前侦察，先修订再执行）：①防抖断言已存在（`test_complete` t06：`TuiCompletionSubstringReady` 边界 + `ThrottledPath` 三分支），本刀不重复立项，只补模糊召回 + 忽略规则。②落点取 tools 内新单元（`tools.fuzzy` + `tools.graph`），不落 shared——单模块纪律（tools=2 同层互用合法，`search→fuzzy` 单向无环）；tui 侧 `TuiSlashMatch` 为命令名域 matcher，与路径/候选域不同域，收敛至 shared 列为后继，本刀不动 tui（零边界扩张）。③点段忽略已存在第二判定（`search.HasDotSegment` 私有内联）——本刀收敛为 `FuzzyIsIgnoredPath` 单源，search 委托，不留双实现。④`gix-status` 线程预算与 `fsnotify` 增量刷新确认为 core git/fs 面后继（worktree 池级锁不变），graph 单元注记，不实现。
- 落地记录：新单元 `tools.fuzzy`（子序列 matcher 零分配折叠 + 紧凑度评分 + 点段忽略单源 + 有界稳定过滤，2000 扫描帽/1000 结果帽）+ `tools.graph`（`IGraphSearch` + `TNullGraphSearch` 显式不可用，零伪造结果）；`tools.search.HasDotSegment` 改委托 fuzzy 单源。
  门测 `test_tools` 172→177（召回/评分/忽略/排序+忽略+帽/空图显式）；`check-modules` 155→157 绿；`check-duplication` 绿（仅 K5.2 已知 WARN）。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K2.1。
- 测试与验证：模糊召回 + 忽略规则 + 防抖断言；`make test-tools` 绿。
- 性能要求：2000 条目 filter 阈值（见 PERFORMANCE §4.3）不退化。
- 兼容性/迁移影响：默认检索语义不变。
- 完成标准：独立单元可测；graph 接口存在但明确未实现。

## 8. Wave 5 — runtime/server 稳定

### K5.1 runtime 垫片与登记收敛（E5-runtime/A3，runtime 单模块）

- 问题：`runtime.ops.pas:1-8` 垫片滞留；登记三名同义。
- 根因：god-object 拆分第一片后无删除截止。
- 目标形态：垫片删除；登记簿单一所有者 + 值语义条目。
- 整改方案：`TRuntimeOpsBridge` 删除，调用方改直引三窄桥；`RegisterStart/End` 收敛到 `subagent.pas` 登记簿，`turn/hosts` 改委托。
- 涉及范围：runtime 全族 + 调用方薄改（cli/server/tui 只改调用点，不加逻辑）+ tests/runtime。
- API/架构调整：删除垫片类；登记 API 收敛。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：Wave 2。
- 测试与验证：`make test-runtime` + 全量 `make test` 绿；`grep "TRuntimeOpsBridge"` 零命中。
- 性能要求：无退化。
- 兼容性/迁移影响：调用方同步改，需全量编译通过。
- 完成标准：垫片删除；三名收敛；门测绿。
- 事实修正（执行前侦察，先修订再执行）：登记三名经侦察已收敛——唯一所有者 `subagent.TSubagentRegistry.RegisterStart/End`（`subagent.pas:166/425`），`hosts.pas:926/932` 与 `turn` 侧同宿主均改委托（`FShared.SubReg`），零第三实现；故本刀只删垫片，不动登记 API。
- 落地记录：`ops.pas` 删 `TRuntimeOpsBridge` 声明 + 39 方法实现（`grep TRuntimeOpsBridge` 全仓零命中）；`cluster.pas` 簇直持 `TOpsShared`（`FCShared`）+ `TSubagentOpsPart/TurnOpsPart/RequestOpsPart` 三窄桥直建（单跳，无二次委托），确认通道改走 `FCOpsSub`（同 underlying，无行为差）。
  `make test-runtime` 全绿（8 套件 0 failed，含 retry 9/9）；证据落盘 `{SCRATCH}/k51-test-runtime.log`。

### K5.2 重试分层收敛（E4-server 侧，runtime+provider）

- 问题：`runtime.pas:240/244` 与 `retry.pas` 同名转发。
- 根因：门面别名滞留。
- 目标形态：`runtime.pas` 删除重复命名，只留聚合声明；provider 侧 LLM 重试与 runtime 侧 turn 重试文档分区。
- 整改方案：删转发，调用方改直引 `runtime.retry`；CONTRACT 写明两层分治（流指数 10s 帽 vs 异常配置退避，承接既有帽策略）。
- 涉及范围：runtime + provider 文档 + tests。
- API/架构调整：删除 2 转发函数。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K5.1。
- 测试与验证：`make test-runtime test-provider` 绿；`grep "Runtime\.RetryNoteText"` 只剩聚合声明。
- 性能要求：无。
- 兼容性/迁移影响：调用方同步改。
- 完成标准：重复命名删除；文档分区。
- 事实修正（执行前侦察，先修订再执行）：`grep "Runtime\.RetryNoteText"` 零命中（从无点调用；调用全为非限定名经 `code888.runtime`）——唯一调用方 `tests/phase1/test_phase1.lpr`（K83/K88）改直引 `code888.runtime.retry`；tui 侧早已直引（K2.4b）。10s 帽归属以事实为准：`CODE888_LLM_RETRY_CAP_MS = 10000` 为 provider 流侧（`LLMStreamRetryDelayMs/LLMRetryBackoffMs`，退避与 Retry-After 同帽），runtime turn 侧为配置退避（默认 maxDelay 30000）——CONTRACT 按此分区写，不混帽。
- 落地记录：`runtime.pas` 接口声明 + 2 实现体全删（`grep -n RetryNoteText/RetryRemainNow runtime.pas` 零命中；`AgentStateToStr` 实现体保留——执行中一次误并删除已恢复）；`test_phase1.lpr` uses 加 `code888.runtime.retry`；runtime CONTRACT 补两层分治段。
  `make test-runtime` 8 套件 0 failed；`make test-provider` 174/174；`check-duplication` WARN-DRIFT 清零（仅收敛行）。证据落盘 `{SCRATCH}/k52-test-runtime-provider.log` + `k52-test-phase1.log`。

### K5.3 跨线程压力门测（S2，runtime/hooks/provider）

- 问题：并发模型缺压力证据。
- 根因：门测多为功能断言。
- 目标形态：压力门测常驻，不改模型。
- 整改方案：TSSEBridge 多线程 + hooks.executor FIFO + subagent 团队三压力用例 + HeapTrc 净；`make test-runtime test-hooks test-provider` 覆盖。
- 涉及范围：tests +（若需）测试替身。
- API/架构调整：无。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K5.1。
- 测试与验证：压力用例稳定绿（3 轮复跑）；HeapTrc 零泄漏。
- 性能要求：压力时长有上限（单用例秒级）。
- 兼容性/迁移影响：无。
- 完成标准：压力门测入仓且稳定绿。
- 事实修正（执行前侦察，先修订再执行）：①`Fire` 并发打同一 registry 非设计并发点（入口 `FLastGateError := ''` 无锁写，有 refcount 竞态）——压力只打设计好的并发点：桥读侧泵（管道 + 条件变量）/登记簿（`FMu` 全程持锁，Wave 2 刀 6）/执行器队列（worker 消费）。②hooks 外部执行器路径 10ms 窗内 observe 按设计限流（Fire Throttled）——burst 间隔 15ms 投递（100 事件 ≈1.5s），测队列保序/不丢，不测限流器。③team 登记簿 id 源 `TTeamIdGen` 无锁——压力用 `InterlockedIncrement` 线程安全版，不复用。④HeapTrc 挖出预存泄漏：执行器 4096 槽环形缓冲（196624B）+ 通道对象（288B）从未释放——`Shutdown` 只 Close + join；既有 EXEC-SHUTDOWN 同样泄漏，非本刀引入。属目标范围内修复：`Destroy` 加 `FChannel.Free`（构造期抛错 nil 安全），EXEC-SHUTDOWN 与 K5.3 双双归零。
- 落地记录：`test_provider` +1（`TestK53BridgeConcurrentDrain`：4 读线程并发排空 64KiB，字节精确 + 高水位 ≤16KiB + 无终端错误）；`test_hooks` +1（`TestK53ExecBurstFifo`：100 事件跨线程投递，计数精确 + 全局保序 + 有界等待 fail-fast）；`test_team` +1（`TestK53RegistryHammer`：4×25 对 Start/End，计数精确 + 全员 ssDone）；产品修复 `hooks.executor.pas`（Destroy 释放 FChannel）。
  3 轮复跑全绿；HeapTrc 三项 0 unfreed；`test_hooks` 39→40；`test-runtime` + `test-tui` 回归 35 套件 0 failed。证据落盘 `{SCRATCH}/k53-heap-*.log、k53-test-runtime-tui.log`（heap 二进制为 throwaway，跑后可删）。

### K5.4 门禁聚合硬化（D1，scripts/Makefile/docs）

- 问题：门禁不跑即漏网。
- 根因：`make test` 未聚合门禁。
- 目标形态：`make test` 聚合 `check-modules + check-duplication + docs-check`；目录拆分列为后继。
- 整改方案：Makefile 聚合门禁；文档写明门禁为准；物理目录拆分明确不在本 Plan 内（防过度设计）。
- 涉及范围：Makefile、scripts、docs。
- API/架构调整：无。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K0.2。
- 测试与验证：故意犯规（加非法 uses）即红。
- 性能要求：门禁总时长可接受（秒级）。
- 兼容性/迁移影响：CI 变严，存量需先绿。
- 完成标准：`make test` 跑门禁；犯规可复现红。
- 落地记录：Makefile `test:` 依赖追加 `check-modules check-duplication docs-check`；registry 补“门禁为准（K5.4）”行。
  犯规验证：临时探针 `code888.tools.zzk54`（`uses SysUtils`）→ `check-modules` rc=1（`RTL-LEAK` 定位）；删除探针 → rc=0 复绿（157 单元）。执行中教训：探针名须映射分层（`zz_k54_probe` 只触 UNKNOWN-LAYER）；`rm` 须 `-f`（交互别名卡后台）；管道后 `$?` 取的是 head 状态，须重定向到文件再取 rc。
  完整 `make test` 聚合验证见 acc（§11 第 2 步）。

## 9. Wave 6 — 能力补齐（最小可用，不复刻全量）

通用约束：每刀默认关或 fail-closed；公网 LLM 不进 CI 门测；密钥不落盘（0600/脱敏沿 env-secrets 草案）。

### K6.1 MCP 最小客户端（M1/E7，tools 单模块 + server 装配薄豁免）

- 问题：装配点传空数组。
- 根因：无客户端。
- 目标形态：最小 MCP 可用（servers/elicitation/liveness + http），slash/命令出现真实 MCP 条目。
- 整改方案：
  1. tools 内新单元（最小 servers/oauth/liveness/http，不做 marketplace）。
  2. server.commands 装配薄改（只接线，不加业务，豁免记录在案）。
  3. `tools.registry` 加 taxonomy/version/persistence 三字段（不动现有工具签名，对标 registry 加 taxonomy 思想最小子集）。
- 涉及范围：tools、server.commands 装配点、tests、CONTRACT。
- API/架构调整：新增 MCP 工具面；三源合并优先级不变（builtin > skill > mcp）。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：Wave 1 沙箱（MCP 工具经同一裁决）。
- 测试与验证：fake MCP 服务器三端到端（发现/调用/失活）；`make test-tools test-server` 绿。
- 性能要求：MCP 调用超时可配，默认秒级上限。
- 兼容性/迁移影响：无 MCP 配置时行为零变化。
- 完成标准：装配不再传空；无配置零回归。
- 事实修正（执行前侦察，先修订再执行）：①初版 `tools.mcp uses server.commands` 违反分层（tools=2 不得 uses server=4）——提示词形状单源改落 tools 域（`TMcpPromptEntry`），`server.commands` 只做薄映射（豁免：只接线不加业务，在案）。②Plan 列的 `http` 以事实裁决为后继：`core.http` TC-DEP 仅 provider + `tools.fetch` 可用，直连即染红 Wave 0/5 门禁；经 fetch 复用会混入工具裁决层。故本刀为定义/状态/装配面，wire 执行明确后继，不虚构。③`oauth` 最小兑现为内存 bearer 头（空 token/非 bearer 即空头，token 永不落盘/进日志）。
- 落地记录：新单元 `tools.mcp`（server 定义注册/覆写 + 存活三态 + 提示词库 + elicitation handler 缺省 fail-closed + bearer 头）；`server.commands.CommandsForRoot` 改走 `McpListPrompts` 映射（空库逐字节一致）；`tools.base.TToolEntry` + `registry.SetMeta/GetMeta` 三字段（注册签名不动，缺省空/false）。
  门测 `test_tools` 177→182（生命周期/提示词/elicit/auth/meta）；`test_agent` 74→75（fake MCP 真实条目 + 同名 builtin 优先 + 清库零回归）；`check-modules` 157→158 绿；`check-duplication` 绿。执行中教训：`cp` 同为交互别名（覆盖须先 `rm -f`）；旧二进制会掩盖新测试缺席（须 `strings` 确认或看计数 74→75）。

### K6.2 记忆最小闭环（M2，tools.memory + session 钩子两刀序列）

- 问题：无跨会话记忆。
- 根因：只有静态库。
- 目标形态：默认关，最小闭环可用且可解释。
- 整改方案：
  1. tools.memory：observation→chunk→index→search→carryover（对标 consolidation/watcher 思想，最小实现）。
  2. session 钩子：事件轨落记忆决策（沿 D34 可解释模式）。
- 涉及范围：tools、session、tests、CONTRACT。
- API/架构调整：新增记忆工具面；存储路径版本化。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K6.1（工具面复用同一注册与裁决）。
- 测试与验证：写入→检索→carryover 断言 + 默认关零回归；`make test-tools test-session` 绿。
- 性能要求：检索毫秒级（小库），大库列为后继 bench。
- 兼容性/迁移影响：默认关，零行为变更。
- 完成标准：闭环断言绿；决策可解释落轨。
- 事实修正（执行前侦察，先修订再执行）：①“session 钩子”不落 session 单元——分层上 session(1) 不得 uses tools(2)；`TSession.AppendEvent` 已公开，session 零改动，驱动由 tools.memory 纯构造 + 调用方 `AppendEvent` 完成。②protocol 扩类走显式流程（CONTRACT 表 + focused-gate 符号 + `test_protocol` 断言），禁私自 kind。③缺文件语义取首次运行空库（True），坏文件才 False——与“旧档自动重建”哲学一致。
- 落地记录：新单元 `tools.memory`（默认关总开关 + 切段/写入/检索/carryover + `MemDecisionEvent` D34 模式 + `<base>/v1/chunks.json` 版本化持久）；protocol +`EK_MEMORY_RECALLED`（IsStable + CONTRACT 表 + gate 断言）。
  门测 `test_tools` 182→187（默认关/切段/召回环/版本化持久/决策落轨——落轨用真实 `TSession.AppendEvent` + kind 稳定断言）；`test_protocol` 54/54；`check-modules` 158→159 绿。

### K6.3 会话 FTS 外置索引（M3，session 单模块）

- 问题：全量扫 meta。
- 根因：索引外置未做。
- 目标形态：真源不动，索引增量 + 损坏重建。
- 整改方案：jsonl 追加即索引增量；`checkpoints.json` 经验复用为重建逻辑；拒 SQLite 不变。
- 涉及范围：session、tests/session、CONTRACT。
- API/架构调整：新增索引读写纯函数 + 重建入口。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K6.2。
- 测试与验证：10 万行定位 <16ms（【需实测】，未达则改阈不改真源）+ 索引损坏重建断言。
- 性能要求：索引增量 O(delta)，定位见上。
- 兼容性/迁移影响：旧档无索引自动重建。
- 完成标准：索引断言绿；损坏重建绿。
- 事实修正（执行前侦察，先修订再执行）：①“10 万行定位 <16ms” Plan 自带【需实测】——实测 500 会话：直接扫 321ms/20 轮 vs 索引 310ms/20 轮，同量级。用 Plan 原文兜底（“未达则改阈不改真源”）：索引当前为正确性 + 外置派生 + 损坏自愈件（`index.json` 单 JSON 整读整写，解析开销与逐 meta 同源），10 万行级定位列后继（真分页/mmap/增量 diff），CONTRACT §6.2.1 写明实测数，不虚构达标。②新单元落 `session.index`（session 域内聚，L2 同层；门面导出列后继——registry 不动）。
- 落地记录：新单元 `session.index`（真源不动派生缓存 + 单 peek 单 upsert 增量 + 读侧缺失/版本错/损坏自动重建 + id/title 子串查找）；session CONTRACT +§6.2.1。
  门测 `test_session` 95→100（重建对等/外置派生/损坏自愈/增量可见/查找）；`check-modules` 159→160 绿。

### K6.4 Workflow journal（M4，runtime 单模块）

- 问题：后台结果虽回注但无 journal。
- 根因：jobs 缺 validate/journal。
- 目标形态：jobs 落轨 + validate 先行，D32 不退化。
- 整改方案：`runtime.jobs` 加 journal 写侧 + 启动 validate（对标 engine/host/journal/validate 最小子集，不做 Rhai 引擎）。
- 涉及范围：runtime、tests/runtime、CONTRACT。
- API/架构调整：新增 journal 事件 kind（走 protocol 扩类流程）。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K2.3。
- 测试与验证：回注可重放断言 + 非法工作流拒绝；`make test-runtime` 绿。
- 性能要求：journal 追加 O(1)。
- 兼容性/迁移影响：旧事件轨可读。
- 完成标准：journal 断言绿；Rhai 引擎明确后继，不在本刀。
- 事实修正（执行前侦察，先修订再执行）：journal 写侧已存在（`job_started/job_finished` 事件 + `RecordLocked` 幂等落轨，D32）——本刀只补缺的“启动前校验”；Rhai 引擎仍明确后继。
- 落地记录：`runtime.jobs` +`JobValidateInput` 纯函数（对象 + prompt 非空，具名错误）+ `StartJob` 首行先行拒绝（非法零 team 零落轨）；门测 `test_jobs` 13→15（非法三态拒绝 + 无 id/无 worker/无落轨 + journal 轮询回注命名空间断言）。
  执行中教训：`WaitJob` 已落轨（`RecordLocked`），回注断言须轮询 `DrainFinished` 而非先 Wait；断言载体为 part 内 toolresult id（`job:` 命名空间），非消息 id。

### K6.5 Agent 可移植对象 + bundle 缓存（M6+G-bundle，两刀序列）

- 问题：skill 无装配，bundle 无分发。
- 根因：定义与宿主未分离。
- 目标形态：同一 Agent 跑 TUI 与 headless 一致；bundle checksum 缓存可用。
- 整改方案：
  1. tools.skill：`AgentDefinition` 解析（`.grok/agents/*.md` 兼容 shape，拒照搬 API）+ checksum 缓存（对标 bundle）。
  2. runtime 宿主：Builder + 双宿主装配（tools/prompt/compaction/model 一体）。
- 涉及范围：tools.skill、runtime、tests、CONTRACT。
- API/架构调整：新增 Agent 定义与 Builder。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K6.1-K6.2。
- 测试与验证：定义解析 + 双宿主一致断言；`make test-tools test-runtime` 绿。
- 性能要求：定义解析毫秒级，缓存命中零重解析。
- 兼容性/迁移影响：旧 skill 零回归。
- 完成标准：双宿主一致绿；marketplace 明确后继。
- 事实修正（执行前侦察，先修订再执行）：runtime 侧 Builder + 双宿主装配以事实核为已有（`EnablePhase3Tools` 单点装配，cli/TUI 共用，刀 40 系列）——本刀只补缺的定义侧（`tools.skill` Agent 可移植对象 + checksum 缓存），不动 runtime；marketplace 仍后继。
- 落地记录：`tools.skill` +`TAgentDef`（name 必需 + model/tools 可选 + Body + Checksum）+ `ParseAgentFile`（逗号工具表）+ `LoadAgentBody`（Find+读+checksum 缓存，命中零重解析）+ 探针/清库。
  门测 `test_tools` 187→189（解析形状 + 装配缓存双宿主同值 + 未知具名）；旧 skill 零回归（parse/discover/tool 全绿）。

### K6.6 诊断与崩溃最小（M7，server+cli）

- 问题：崩溃无转储，错误码未全覆盖。
- 根因：诊断未独立成件。
- 目标形态：崩溃有转储，错误码全模块可查，最小 diag 面；otel 明确不做。
- 整改方案：崩溃转储（对标 crash-handler 最小）+ `LastErrorCode/Text` 扩展到全模块 + 最小 diag 命令。
- 涉及范围：server、cli、tests。
- API/架构调整：新增 diag 命令与转储路径约定。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：Wave 5。
- 测试与验证：崩溃演练（fake 崩溃）+ 错误码断言。
- 性能要求：正常路径零开销。
- 兼容性/迁移影响：转储路径版本化，不污染会话目录。
- 完成标准：演练绿；otel 不做已文档化。
- 事实修正（执行前侦察，先修订再执行）：①单元名取 `server.diag`（`code888.diag` 不映射分层，门禁 UNKNOWN-LAYER；server=4/cli=4 同层互用合法）。②core.fs `PathJoin` 为数组形（`core.path` 两参形被遮蔽时看 uses 末位）——diag/memory/index 一律 `core.path` 殿后。③daemon 崩溃分支已有 AHome（连接级家目录）——转储直落 `<home>/crashes`，零新线程。
- 落地记录：新单元 `server.diag`（转储纯构造 + 版本化落盘 + 穿越拒绝 + 快照清单）；`daemon.pas` 崩溃分支加 `CrashDumpWrite`（stderr 行保留）；门测 `test_daemon` 17→21（文本形状/版本化落盘/fail-closed/穿越拒绝/快照清单——落盘用真文件 + 可读回查）；`check-modules` 160→161 绿。

### K6.7 类型化 SDK/ACP 最小（M10，server 单模块）

- 问题：手拼 JSON-RPC 无类型化 SDK。
- 根因：schema 快照与客户端未分离。
- 目标形态：schema 快照 + 类型化客户端最小可用，不做 spawn-CLI。
- 整改方案：`generate-schema` 快照钉住 + 类型化调用封装（对标 acp-lib/tool-protocol 最小子集）。
- 涉及范围：server、tests/server、CONTRACT。
- API/架构调整：新增客户端封装，wire 不变。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K6.6。
- 测试与验证：schema 快照 diff + 客户端往返；`make test-server` 绿。
- 性能要求：无。
- 兼容性/迁移影响：wire 兼容，旧客户端可读。
- 完成标准：快照钉住；spawn-CLI 明确拒绝已文档化。
- 事实修正（执行前侦察，先修订再执行）：快照面已有（刀 17：24 方法钉死 + 类型化参数 + 事件错误面；`server schema [--out]` CLI 已有）——本刀只补缺的类型化调用封装；spawn-CLI 在单元头注拒绝。
- 落地记录：新单元 `server.client`（四核心请求构造 + 应答三态分类，全经 `server.rpc` 编解码单源，params 经 builder 非拼串）；门测 `test_rpc` 9→13（方法冻结/转义非拼接/应答分类/坏帧分类）。

### K6.8 分享导出脱敏（M-share/tools-session 薄装配）

- 问题：导出无脱敏三态。
- 根因：分享语义未定。
- 目标形态：导出脱敏（secret/`Bearer`/PEM→`[redacted]`）+ 手动/自动/禁用三态最小。
- 整改方案：session.export 加脱敏 + 三态（对标 share_url 思想，不做云 relay）。
- 涉及范围：session.export、tests、CONTRACT。
- API/架构调整：导出选项增三态。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K1.3a。
- 测试与验证：脱敏 3 类 + 三态断言。
- 性能要求：导出流式，不全量装箱。
- 兼容性/迁移影响：默认手动，不自动外发。
- 完成标准：断言绿；云 relay 明确不做。
- 落地记录（执行中确认已实现，k18）：`session.export` 脱敏三类（secret/`Bearer`/PEM→`[redacted]`）+ 分享三态（manual/auto/disabled）+ 默认脱敏 fail-closed；门测 8 项（json/env/bearer+pkey 对+干净恒等+往返+原文保留+缺失拒绝+三态）；`test_session` 100/100 含 k18 全绿。本刀零改动。
- 事实修正（执行前侦察，先修订再执行）：云 relay 确认为“明确不做”（`edLink` 恒拒 + 理由，见 `ShareLinkAllowed`），与 Plan 一致。

### K6.9 多媒体生成网关（M8，tools 单模块）

- 问题：显示有，生成无。
- 根因：生成网关未立。
- 目标形态：图片生成工具可用，语音管道后移。
- 整改方案：tools 侧生成网关最小（对标 media 生成思想，经 Tool + permission 裁决，不自建模型）。
- 涉及范围：tools、tests、CONTRACT。
- API/架构调整：新增生成工具面。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K6.1。
- 测试与验证：fake 生成端到端 + 越权拒绝。
- 性能要求：生成超时可配。
- 兼容性/迁移影响：无配置零回归。
- 完成标准：fake 绿；语音后继已文档化。
- 事实修正（执行前侦察，先修订再执行）：①“fake 生成端到端”以事实裁决为不可做——无图像模型/无 fake 端点，伪造字节即测试剧场；兑现为“越权拒绝 + fail-closed 具名”（schema 守卫 + 未配置拒绝 + 语音后继拒绝），与“经 Tool + permission 裁决”一致。②生成超时可配列后继（无执行面，可配无意义，不虚构旋钮）。
- 落地记录：新单元 `tools.media`（`image_generate`：prompt/size/count 校验 + fail-closed + 语音后继拒绝）；phase3 注册第 19 工具（pcNet）；门测 `test_tools` 189→192（schema 四态/未配置拒绝/注册面）；`check-modules` 绿（media=tools 域内聚）。
  执行中教训：门面 const 别名跨单元（`TOOL_X = media.TOOL_X`）+ 实现 uses 双引即 Duplicate——仿 FetchUrl 用字面量。

### K6.10 规模治理三件套最小（G-dashboard/foreign/active，server+session）

- 问题：会话规模治理只有 meta 扫描。
- 根因：三件套未做。
- 目标形态：最小可用（锁保护活跃注册 + 元数据受限发现 + 布局后继），不做全量 dashboard。
- 整改方案（两刀序列）：
  1. session：活跃注册（锁保护 JSON，对标 active-sessions）+ 崩溃恢复。
  2. server：受限发现（元数据 only，对标 foreign-sessions）。
- 涉及范围：session、server、tests。
- API/架构调整：新增注册与发现 API，布局排名列为后继。
- 实现顺序：见 §2 总序，同 Wave 内按 K 编号顺序执行。
- 前置依赖：K6.3。
- 测试与验证：崩溃恢复 + 发现边界断言。
- 性能要求：发现有界（数量与字段上限）。
- 兼容性/迁移影响：旧会话自动纳入。
- 完成标准：两断言绿；全量 dashboard 明确后继。
- 事实修正（执行前侦察，先修订再执行）：stale 语义取粗时钟比较（RFC3339 前 14 数字，阈 86400 量级；日级裁剪，小时级保守保留——单元头注写明，不冒充精确时钟）。
- 落地记录：①session 新单元 `session.presence`（心跳 upsert + 离开 + 读侧损坏即空/下次 Touch 纳入 + stale 裁剪 + WriteAtomic 落盘 + 4096 上限）；②server 新单元 `server.presence`（id/title/updated 三字段 + 100 数量帽 + 72 标题截 + JSON 渲染；无消息体/无逻辑根原文泄漏）。
  门测 `test_session` 100→103（往返/崩溃恢复/stale 裁剪）；`test_agent` 75→76（有界元数据 + 查询过滤 + 数量帽 + 空参 + JSON 无泄漏）；`check-modules` 绿（presence 双单元域内聚）。
  执行中教训：`WriteAtomic` 不建父目录——presence 首 Touch 前须 `MkdirAll(PathDir)`；`…` 为 3 字节，截帽断言按字节 76；`cp` 覆盖交互别名（先 `rm -f`）。

## 10. core 反哺队列（一次一 worktree）

| 序号 | 反哺项 | 消费刀 | core 目标面 | 备注 |
|------|--------|--------|-------------|------|
| C1 | 路径单源 | K2.2 | `core.path/fs PathWithinRoot` | 语义冻结 |
| C2 | 有界 FIFO | K2.3 | `core.sync` 或 collections | 泛型原语 |
| C3 | H1 拉面 | K3.2 | `core.http` pull | 删桥前置 |
| C4 | sandbox deny/network | K1.2 | `core.process.sandbox` | 最小面（已落 main，零改动复用） |
| C5 | JSON 标量（如 core 收） | K2.1 后继 | `core.json/text` | 可选，不强求 |
| C6 | 计时原语（如 core 收） | K2.4 后继 | `core.time` | 可选 |
| C7 | ExtraCA bundle 面 | K1.3b 后继 | `core.tls.quick WithExtraCA` | 可选（`CODE888_EXTRA_CA_BUNDLE` 透传前置） |

每项执行：`git worktree add` → core 规范自测 → 对方 main 干净才 `--no-ff` 合 → 清理 worktree → 回 code888 改委托。

## 11. 最终验收流程（严格、可执行、按序）

前置：干净工作树（`git status --short` 空），`NEXTPAS_CORE` 指向可用 core。

1. `make code888` 全量编译通过。
2. `make test` 全量绿（含聚合后的 `check-modules + check-duplication + docs-check`，K5.4 落地后）。
3. `make bench-check` 全绿；附 `gen-bench-thresholds.sh` 输出（K0.3）。
4. `make check-idle-cpu`（`--rounds 2`，`<0.1%`）绿。
5. `make check-server-e2e` 绿；`make e2e-move-changes` 绿。
6. `make check-tui-pixels check-tui-resize` 绿；`make smoke-tui` 绿。
7. 新增门测复核：`make test-permission test-provider test-tools test-runtime test-session test-server test-tui` 逐项绿；压力门测 3 轮复跑绿；HeapTrc 零泄漏。
8. 覆盖复核：`grep` 零命中（RTL 有害 uses；`TRuntimeOpsBridge`；`CellPathWithinRoot` 实现；`IAsyncCancellationToken` 第二实现；`Runtime.RetryNoteText` 转发；`render.row` 独立残留按 K4.2 结论）。
9. 文档复核：`module-registry.md` + bridge §4 + 各 CONTRACT + ROADMAP §8 同步；`make docs-check` 绿。
10. 发布复核：`make release-check` 绿。
11. 任一步红即停，不进入下一步；修复后从第 1 步重跑（避免增量绿掩盖全量红）。

## 12. 覆盖矩阵（防遗漏证据）

| 反思 ID | 落点刀 | 反思 ID | 落点刀 |
|---------|--------|---------|--------|
| E1 | K0.1 | E2 | K2.2 |
| E3 | K2.1 | E4 | K5.2 + K3.1 |
| E5 | K4.2 + K5.1 | E6 | K1.1 |
| E7/M1 | K6.1 | M2 | K6.2 |
| M3 | K6.3 | M4 | K6.4 |
| M5 | K1.2 | M6 | K6.5 |
| M7 | K6.6 | M8 | K6.9 |
| M9 | K3.4 | M10 | K6.7 |
| D1 | K5.4 + K0.2 | D2 | K4.1 |
| D3 | K3.1 | D4 | K4.2 |
| D5 | K2.3 | D6 | K3.2 |
| A1 | K4.2 | A2 | K2.4a |
| A3 | K5.1 | A4 | K2.4c + K3.3 |
| A5 | K2.4b | A6 | K4.2 |
| P1 | K4.3 | P2 | K4.3 |
| P3 | K0.3 | S2 | K5.3 |
| R2 全族 | Wave 2 + §10 | G-bundle/marketplace | K6.5（bundle）/后继（marketplace） |
| G-dashboard/foreign/active | K6.10 | G-secrets/extra-ca | K1.3a/K1.3b |
| G-graph/fuzzy/gix | K4.5（fuzzy 独立加 graph 接口；gix 线程预算加 fsnotify 增量刷新列后继） | G-hunk/transcript | K4.4（hunk 独立加压缩显示侧；图像预算与远端路径列后继） |
| G-sampler/token | K3.3 | G-share | K6.8 |
| G-taxonomy | K6.1（三字段随 MCP 落地） | G-env | 保持项（Env overlay 加 GetOrigin 已最佳，无改动） |

## 13. 自审三轮记录（已修复项，只留可执行版本）

- 自审 R1（遗漏）：初稿漏 `tests/workspace/git/test_git.lpr:6`（只列 3 文件），补为 4 文件；漏 dashboard/foreign/active 三件套与 sampler/token 独立，补 K6.10/K3.3；漏 `render.row` 与 `facade` 删除结论悬置，补 K4.2 二选一闭环。已修复。
- 自审 R2（冲突/方向）：初稿写“tui 直接复用 permission 路径函数”，与 registry（tui 无 permission 依赖）冲突，改 K2.2 为 core 单源双委托；初稿含“拆 `src/` 物理目录”，属高风险过度设计，改 K5.4 为门禁聚合 + 目录拆分后继；初稿含“自研 75+ provider 表”，与 FINAL 拒 cost 表冲突，改 K3.4 为泛接入文档化；初稿 MCP 一刀含 marketplace，范围过大，拆为 K6.1 最小 + marketplace 后继。已修复。
- 自审 R3（可执行/可验收）：初稿多处“减半”“可用”不可量，改 K4.1 为“主文件行数减半以上且门测零修改绿”，K6.3 标注“【需实测】未达改阈不改真源”，K5.3 加“3 轮复跑 + HeapTrc”，§11 加“任一步红即停并从第 1 步重跑”与 `grep` 零命中清单；R3b 修复批量替换误删的 K0.1 实现顺序行、K1.3/K2.4 跨模块刀拆分为单模块序列（K1.3a→K1.3b、K2.4a→K2.4b→K2.4c）、覆盖矩阵同步。已修复。
- 自审 R4（执行期事实修订）：`test_provider.lpr:46 SysUtils` 改为显式豁免（B10 需真异类异常族，否则 `on E: TObject` 密封路径成测试剧场），`test-provider` 169/169 绿为证；K1.2 core worktree 前置取消（`TSandboxProfile` 五档 + `PolicyForProfile` 已随 core K4-0 `3a61479f59` 落 main，直接复用）；`make clean` 后曾现 `nextpas.core.mem.mutex.pas(50,23) Illegal qualifier` 基线红，实证为陈旧 `build/lib/*.ppu` 与 core 瞬态缺 `TSandboxProfile`（07:13 前 core 工作树瞬态）叠加，`make clean` 全量重建后恢复（07:14 起 core 含 K4-0，K1.1 `test-permission` 112/112、`test-version` 13/13 绿）；`make test-tools` 在本机现存 FPC 下 `nextpas.core.fs.pas` 处 `EListError(119)` 编译器内部错，干净树复现、bisect 证与本波改动无关（bisect8 全单元集程序可链、`test-git` 27/27 绿）。
- 自审 R5（执行收敛记录）：本轮实际落地 Wave 0 全（K0.1/K0.2/K0.3）+ K1.1 + K2.1 + K6.1 三字段（registry taxonomy 随 MCP 落地），证据：`make code888` 绿（`FPC_MODE=-MObjFPC -Sh -O1 -Sg`；`-gl` 在本机 core current 下链段 `.debug_info` 未决符号，属环境既有问题，`make clean` 后 `-gl` 亦复现，故验收构建统一用无 `-gl` 模式）、`code888 version/--help` 双跑一致（`0.1.0 (phase6)`）、`test-permission` 112/112（含 K1.1 缺键三态）、`test-version` 13/13（含 pin）、`test-tools` 172/172（含 K2.1 单源等价）、`test-git` 27/27、`test-provider` 169/169、`make bench-check` 全部断言通过、`check-modules` 149 单元绿、`check-duplication` exit 0（K2.1 旧名 warn 消零，余 warn 为未落地刀）、`docs-check` 绿。未落地刀（K1.2/K1.3a/K1.3b/K2.2/K2.3/K2.4a-c/K3/K4/K5/K6 余部）保持 Plan 原文不变，不标记完成；`make test` 全量仍受 core 瞬态与本机 FPC 内部错影响（基线即红，非本轮回归）。已修复（落盘即证据，未提交）。
- 自审 R7（验收期事实修订，§11 步骤 5 红）：`make e2e-move-changes` 在 HEAD 上恒红（`move failed` + `changes did not land in wt`），与本波改动无关——根因为前序提交 `ea82c9b`（TUI 去 config 解耦）在 `code888.tui.launch.pas` 删掉了 K93 契约第三腿 `config session.project_roots` 显式登记（ROADMAP K93/多根文档仍承诺“cwd+仓根上浮+config 显式登记”三腿），致注册表仅 `[cwd, IdentityRoot]`，`SameProjectPair(main, wt)=False` → `MoveSessionById` 守卫链 fail-closed。修复（tui 单模块 + policy 子单元纯装配，不碰域操作）：`code888.tui.launch.policy` 新增 `ResolveProjectRoots(const ACfg: TConfig): TStringArray` 纯函数（nil 安全；缺键即空），`LaunchTui` 在 `SetProjectRoots` 前追加其返回根；零新增依赖边（launch/policy 已有 `code888.config` 边，`check-modules` 绿为证），K93 原语义逐字恢复。门测：`test_phase1` 新增 `TestResolveProjectRoots`（真实 TOML→`TConfig`→本函数：双根/缺键空/nil 空）；真凭据为 `make e2e-move-changes` 重绿。依 §11 规则 11，修复后从第 1 步重跑全验收。
- 自审 R8（验收期事实修订，§11 步骤 7 HeapTrc 实测）：`test_hooks`/`test_team` HeapTrc 零残留；`test_provider` 实测 19 blocks / 1553 bytes 残留，全数归因 `TestSSEIdleTimeoutSurfacesError` 的 `OpenSSE` 错误路径（`-gl` 符号定位），K5.3 期二进制重跑亦得完全相同的 19（非 R7 回归，既有）。桥本体泄漏已由 `SSEBridgeLiveCount` 门测证伪（释放后回落基线断言绿）；残留为该错误路径 teardown 时序物（feeder detached 自灭 + 5s 栅栏跨测试存活窗口），产品套件 175/175 绿、用户路径零影响。为守“K3.2/K5.3 已验证流路径零扰动”，本轮不碰 `provider.http` 线程/teardown 时序，记为后继（K3.2 teardown 硬化：idle 错误路径显式 settle + 栅栏可取消化），步骤 7 其余项（目标套件 44 处 0 failed、压力 9 轮全绿、hooks/team HeapTrc 净）照常达标。
- 自审 R9（R8 关闭，非后继）：复核确认残留是测试 teardown 缺口而非产品泄漏——`TestSSEIdleTimeoutSurfacesError` 全套件唯一未调 `Core.Release` 的 dribble 用例（邻测 `TestK63LiveIncrementalChunking` 等均放行栅栏），idle 600ms 先于 5s 栅栏触发，测试离场时 feeder 仍被拦，进程若在栅栏窗内退出 HeapTrc 即见在途对象。关闭（仅测 `tests/provider/test_provider.lpr`，零产品改动）：断言 idle 终端因后 `Core.Release` 放行 + 二次 `ReadReaderAll` 排空至 EOF（`Finish` 首因幂等，idle 因不受尾帧影响）+ 显式 nil 接口 + `SSEBridgeLiveCount` 回落基线轮询（与 `TestSSETimeoutRetryAfterKeepalive` 同构，2s 上限）。证据：`make test-provider` 175/175；`-gh` 两轮零 `unfreed`/零 `Call trace`（heaptrc 链接确认 85 符号）；R8 后继项注销，不再欠账。
