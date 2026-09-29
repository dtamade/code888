# code888 对标 grok-build 整改 Plan（可执行 · 现行单源）

> 范围：完全对标、挑战、超越 `~/projects/grok-build`。本文件是本次反思的执行单源。
> 前任文件 `docs/plans/grok-build-baseline.md`（基线证据）、`docs/plans/grok-build-remediation-plan.md`（823 行首轮 Plan）、
> `docs/plans/remediation-grok-gap-plan.md`、`docs/plans/surpass-gap-plan.md`、`docs/plans/surpass-final.md` 转为档案引用，
> 不再作为执行依据；执行只认本文件，进度只认 `docs/plans/ROADMAP.md`（落地时按刀同步 ROADMAP §8）。
> 纪律：一次主攻一个 registry 模块（先 CONTRACT 再实现再 `tests/<module>` 绿）；core 反哺先 `git worktree add` 新 worktree，
> core main 干净才合，最后清理 worktree；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；
> 关键设计沿 `docs/reference-codebases.md` 写借鉴/拒绝/理由，实现不 `uses` 对照仓；性能/UI 维度锚 grok-build（2026-08-17 裁决）。
> 对照仓版本锚点：`grok-build HEAD a28ee2b2`（基线期实测，以 `grok-build-baseline §0` 为准，演进先更基线再改设计）。
> 新旧 ID 命名空间：首轮 Plan（`docs/plans/grok-build-remediation-plan.md` §1）的 E/D/P/S/R 与本文件 §1 同名字母含义不同
> （如旧 E1=RTL 残留→新 E1=工作区卫生；旧 D1=门禁聚合→新 D1=view 碎片；旧 S2→新 S1）。引用首轮 ID 时加“旧”前缀；对照见附录 A。

## 0. 基线事实（执行依据，2026-09-29 实测）

- 本仓：`src/*.pas` 210 个（`ls src/*.pas | wc -l`=210，总计约 101606 行；最大 `server.daemon 2776`/`server.agent 2709`/`tui.session 2540`/`session.core 2455` 行）；
  `tests/` 14 域（`tests/tui/*.lpr` 29 个）；`benchmarks/` 5 子目录（`phase1/reactor/sched/tui/turn`，turn 含 `bench_turn` + `bench_turn_real` 计 6 方向）；
  `programs/code888.lpr` 入口；`NEXTPAS_CORE.pin` rev `8d8d9d96` date 2026-09-28；
  CONTRACT 19 个（顶层 13 + 子域 6），`focused-gate.md` 20 个全覆盖；ROADMAP M1–M13 全 DONE，当前无 NEXT。
- 首轮 Plan 落地情况（K0 审计对象，行级证据 K0 落定，映射见附录 A）：RTL 门禁已扩大到 `src+programs+tests+benchmarks`
  （`scripts/check-modules.sh:8-10,411-438`，唯一豁免 `tests/provider/test_provider.lpr`）；
  `shared.jsonscalar`/`shared.tokens` 单源已立（`tools.search:90`、`permission:356`、`server.superset:181` 直调）；
  `PathWithinRoot→core.path`（`permission:461-465`）、`RetryRemainNow→runtime.retry`（`retry:68,90`）已收敛；
  provider R 系列桥（`coremapping/reqmapping/agentbridge` + core decode/encode 委托）已立；
  K6 系列已立：`session.index/presence`、`server.presence/diag/client`、`tools.mcp（最小面）/memory（默认关）/media（网关）/fuzzy/skill-TAgentDef`、`provider.sampling`。
  未落地（本 Plan 主体）：§1 的 F1–F13、D1–D3（部分）、E1–E5、C1、P1、S1、R1。
- 工作区状态：未提交改动 8 文件（`git status --short`：`docs/hooks/tests/focused-gate.md`、`src/code888.runtime.{cluster,pas,turn}.pas`、
  `src/code888.tui.session.{frame,statusbar}.pas`、`tests/runtime/test_steer.lpr`、`tests/tui/test_session.lpr`），未跟踪 1（本文件 `docs/remediation.md`，新建）；
  `binary/` 为空目录残留。
- 门禁口径：`make test` 聚合含 `check-modules + check-duplication + docs-check`（`Makefile:280-281`）；
  `bench-check` 阈值见 `scripts/bench-check.sh`，执行经 `scripts/bench-repeat.sh`（`Makefile:341,347-349`）；无回归项统一验收句为
  “`make bench-check` 全绿（阈值见 `scripts/bench-check.sh` + `PERFORMANCE.md §4.1`）”，下文简写“bench 统一句”。
- 不确定项（不得当事实）：core 沙箱强度 `[未验证]`；core checksum/crypto/DNS/图像/Ed25519 面存在性 `[未验证]`（K0 首批消项）；
  grok-build 远端 CI 全貌 `[未验证]`（同步树无 `.github`）；头缺失文件的内部语义 `[未验证]`（仅 `uses` 可读）；全链路性能对比未做（见 P1）。

## 1. 问题—根因—目标总表

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| E1 | 未提交 8 改动 + 疑似过期分支 `wip/c4-reactor-20260926`、`knife/t13r-presentation-wiring` + 空 `binary/` | 收口后深化连续落盘，提交与清理滞后 | 工作区可说明：已提交或清单明确；无空目录；无过期分支 | K1 |
| E2 | 文档状态词散落：`architecture/overview.md §4` 旧基线表、`design-conventions.md §9` 旧 Phase 表、`runtime/README.md` 首行 M8 增量、CONTRACT 内嵌历史门测数、D30 空号（`grep D30` 零命中，D29→D31）、`design/` 4 JSON 无 README、`docs/plans/` 42 md 多头、`superpowers/` 17 现役 vs 58 已归档 | 状态只在 ROADMAP 更新，周边文档未联动；编号与归档纪律靠人工 | ROADMAP §8 为唯一数字源；周边只指不抄；D30 补号或书面注销；plans 收敛到本文件+ROADMAP | K2 |
| E3 | `deprecated/REMOVAL_IN` 双签名滞留（`runtime.pas` 31 处、`workspace.pas` 20 处，`grep -c deprecated` 实测）+ 头注释缺失（`hooks.runner.pas:1-10`、`server.superset.pas:1-10`、`tools.base/exec/fs/git/validate`、`tui.terminal/review`）+ 退役 guard 仅拦 `Bridge*8/SetSandboxMode/PlaceImageEncoded` | 重构分阶段留壳无删除截止；新文件头注释无门禁 | 每壳定删除版本或转正；头注释全补；guard 覆盖本批 `deprecated` | K16c |
| E4 | `make test-tui` 单 target 串 29 个二进制（`tests/tui/*.lpr`=29，Makefile 18 处 `test_tui`），失败隔离靠人工看日志 | TUI 门测是后期逐刀追加，无分片设计 | 分片/汇总报告：任一红即停且指名到二进制；保留单入口 | K0 附带（K0c） |
| E5 | CI 名义 `Install FPC 3.3.1` 实为 `apt install fpc`（`.github/workflows/ci.yml:19-23`），版本随发行版漂；无格式化门（FPC 无 rustfmt 等价物，风格靠评审） | 工具链钉死只钉了 core，未钉编译器；风格约束间接 | CI 钉死 FPC 大版本并注释升级纪律（学 grok `rust-toolchain.toml` 注释式纪律）；风格清单书面化（禁令附理由+替代 API） | K1 附带（K1c） |
| F1 | 无确定性 workflow 引擎 + journal（grok `xai-workflow/src/{engine,host,journal,run,validate,meta}.rs`：Rhai 禁 `eval/sleep/exit/timestamp`、max_ops/层级/深度/长度上限、host 请求通道、`parallel()` 先 `ReserveAgentCalls` 再 spawn、`Journal{seq,kind,hash,value}` replay/record/covers/prune、`pause/await_user` + 哨兵、`MAX_HOST_CALLS=10000`）；本仓只有 jobs + subagent 团队 | jobs 是执行面，无脚本语义面与确定性重放面 | 新 `runtime.workflow` 域：确定性脚本子集 + host 通道 + journal 落轨 + validate 先行；D32（已有 jobs 语义）不退化 | K11 |
| F2 | MCP 最小面（`tools.mcp` 头截断，传输后继）：缺 OAuth 完整流、diff 保活更新、init 状态机 + handshake 集合、不可达退避（grok 60s cooldown/600s lease）、图标摄取配额（8 图/64KB）、`disabled_tools` 持久化（grok `xai-grok-mcp/src/{servers,owned_clients,oauth,elicitation,tool_name,generation}.rs`） | 首轮 K6.1 只做到可用最小面 | 生产级接入：OAuth + diff 更新 + init 状态机 + 退避 + 配额 + disabled 持久化；`server.commands` 的 `McpListPrompts` 接真实数据源 | K3 |
| F3 | 沙箱无内核强制面 + 无 TUI 三审批视图 + 无 consent 可读性门控（grok `xai-grok-sandbox/src/{profiles,deny,network_policy,child_net,hook_write_deny}.rs`：Landlock/Seatbelt/bwrap/seccomp、deny 展开失败拒启动、网络键控于配置；`pager views/{permission,plan_approval,question}.rs` + `consent.rs can_accept`；hook 写拒命名空间锁定） | 经 `core.process.sandbox` 委托，映射表无强制；策略面有雏形（`permission.pas` + `cli.analyze:240-247` bwrap 可用性检查） | deny 内核强制 + `restrict_network` + extends（core 反哺，worktree 隔离）+ TUI 三视图 + consent 门控；非法必落 read-only | K4 |
| F4 | 会话缺掉电契约 + barrier 语义 + FTS + 两遍压缩（grok：`session/persistence.rs` fire-and-forget 有界丢失/await 即落盘/脏文件 barrier/原子 rename 先 fsync；`xai-grok-session-search` FTS5/BM25/bootstrap/recovery；`ChatPersistence` actor + oneshot ack；compaction 两遍；`session.presence/index` 已有但无 ack 路） | checkpoint 是文件语义，无 actor 化追加与契约 | 掉电契约写入 CONTRACT；cwd 切换/strip 重写 ack 路；坏索引重建；真源 `events.jsonl` 不动；actor 模型不引入，ack 双通道为等价实现 | K6/K7 |
| F5 | 无实时 web 搜索后端 + SSRF DNS 后验 + TTL 缓存（grok `implementations/grok_build/{web_search,web_fetch}/`：Responses API 能力、`allowed/excluded` 原子归一、DNS 解析后拦内网、TTL 内存缓存且截断 artifact 永不缓存；本仓 `tools.search` 本地 grep/glob、`tools.fetch` 钳制/门控/传输抽象） | fetch 首轮只做收敛点（唯一 `core.http`），未做生产抓取面 | Responses 能力后端（或书面拒用+替代）+ 域控原子语义 + SSRF DNS 后验 + TTL 缓存分流 | K12 |
| F6 | 图像无全链校验（grok `xai-grok-image/src/lib.rs`：magic 嗅探 + allow-list + 可选全像素解码 + 16MP 炸弹上限 + ICO/GIF/BMP/TIFF→PNG 转码；本仓 `tools.media` 网关 + `tui.img/clipimage` 显示侧） | media 首轮只做网关（无提供方 fail-closed） | 校验链五级门：嗅探→allow-list→结构完整性→全解码上限→转码；voice 管道仍后移（书面） | K13 |
| F7 | 主题无终端量化链 + 无 PTY 场景回归（grok `pager-render/src/theme/` 7 主题 + truecolor→256→16 + ANSI16 极性覆写 + OSC11/12 + rollout 门控；PTY harness 45 YAML；本仓 5 主题静态 + `smoke_tui.py/check-tui-pixels.sh/check-tui-resize.sh` 脚本级） | 主题 token 抽象已对齐，能力检测链未做；回归停在脚本级 | 量化链 + 极性感知 + rollout 门控；PTY 场景库（至少覆盖既有脚本场景）；空闲门禁（旧 P2）保持 | K14/K15 |
| F8 | 配置无签名/版本覆盖/坏层隔离（grok `xai-grok-config/src/{loader,signed_policy,fs_atomic,env_overlay}.rs`：6 层合并 + `deep_merge_toml` 表合并数组替换 + `$VAR` 展开 + `[[version_overrides]]` + Ed25519 at-rest 签名 + rollback floor + 单层失败跳过；本仓多层发现/origin/校验/schema 已有） | 层模型首轮只做到发现与溯源 | 签名 requirements + 版本覆盖 + 坏层 warn 跳过 + 原子写 + rollback floor | K5 |
| F9 | 工具运行时缺三权分立 + 流不变式 + 开放上下文 + 错误四元组 + 能力声明（grok `xai-tool-runtime/src/{tool,dispatch,context,error,render,streaming,search,notification}.rs`：typed 实现 vs 线传输 vs 运行时路由三层、`[Progress*, Terminal]` 三构造器、无 Terminal 即 `stream_no_terminal`、`TypedExtensions` TypeId 注册表 + `merge_defaults`、`ToolError{kind,detail,source,details}` + 计费四分、`ToolCapabilities{streaming,cancel,max_concurrency,is_read_only,hooks,behavior_version,timeout}`、`BehaviorVersion` 未知硬错、`ToolSearchIndex` 后端可换） | 注册表/校验/装配已对齐（`tools.{base,registry,validate,assemble,converters,errors,truncate}`），契约层未立 | 契约先行：CONTRACT 增补上述语义，实现分刀；不分散改全工具 | K8 |
| F10 | 子代理缺单写者 coordinator + 纯决议抽离 + 取消矩阵（grok `task/{coordinator,admission,model_policy}.rs`：admission 队列 + 状态机 + 前景 deadline + 配额 + host 只换 `ChildRunner`；`xai-grok-subagent-resolution` 零 session 依赖：override>role>persona>parent；取消目标 SubagentId/ParentPromptId/ParentSession/WorkflowRunId + 后台化协议） | 本仓 `runtime.subagent` 取消 token 树 + budget + backoff 单机语义已对齐 | coordinator 单写者 + 决议纯逻辑独立（优先级 override>role>persona>parent）+ 取消目标矩阵；测试与实现一一对应 | K9 |
| F11 | 采样缺分层 API + 重试/退避顶 + doom-loop 采集器（grok `xai-grok-sampler` 三层 `client/stream/Handle` + `retry.rs MAX_RETRIES=15` 指数退避抖动 + `doom_loop.rs` per-attempt 隔离 + `request_compression/prewarm`；本仓 `provider.sampling` 策略+粗估单源、`runtime.retry` 单源） | provider 首轮做到映射与传输，采样策略面薄 | 分层采样契约（Pascal 同步模型适配，书面裁决哪些不适用）+ 重试顶 + doom 信号采集；裁决含 `request_compression/prewarm` adopt/defer | K10 |
| F12 | 可观测缺类型化通知 + 回合相位事件 + 崩溃体系（grok `ToolNotification` 与 `send_*` 锁步、`SessionEvent{Phase,ToolOutcome,TurnOutcomeLabel}`、telemetry 五件套（Mixpanel/Sentry/OTel/unified-log/sampling_log，OTel 不做）、`xai-crash-handler`；本仓 `server.diag` 最小面已立、`LastErrorCode/Text` 待查） | diag 首轮最小面只覆盖转储+快照 | 通知类型化 + 事件相位（以 K6 冻结为准，只增新 kind）+ 崩溃转储全模块覆盖；OTel 不做保持并书面 | K17 |
| F13 | 分发与规模治理缺件：bundle 缓存、marketplace+hooks 分发、dashboard/foreign/active 三件套、secrets/extra-ca、graph（本仓 `TNullGraphSearch` 骨架）/gix、hunk 独立、sampler 解耦、compaction-transcript 显示侧、memory/fuzzy/sampler 规模化、hover/多模态预览、fsnotify 增量刷新、远端压缩路径（fuzzy K4.5、memory 最小闭环已立，见 §0；otel 不做、75+ 模型表不做已裁决，保持；Env overlay + GetOrigin 已最佳，保持） | 缺分发面与规模治理；graph 只立接口是诚实骨架 | 逐项 adopt/defer 书面裁决（§3 K18 表 17 行 + 保持项 4 行，以表为准，新增另立任务）；`THIRD-PARTY-NOTICES` 轻量版；发行 dev/dist flags 分离 | K18 |
| D1 | `tui.session.view.*` 18 微单元碎片（`sel.pas:3` 自述零持有全转发；多数 84–181 行单判据/单绘制；调用链 `session→view.*→selection/render/scroll` 偏长） | 渲染架构先进，文件组织按判据切分过细 | 逐单元 keep/merge 裁决并执行；收敛标准书面化（单源委托保留，纯透传壳删除） | K16a |
| D2 | 大文件集中（`server.daemon 2776`/`server.agent 2709`/`tui.session 2540`/`session.core 2455` 行；首轮 D2 的 mermaid 拆分已部分落地为六簇，K16b 前置验收补六簇清单） | 功能内聚但文件组织落后 | 按已有六簇模式续拆（daemon/agent/session.core 各一刀，门测零修改全绿为前置验收） | K16b |
| D3 | provider 三适配同形（openai 1066/anthropic 949/responses 1028 行；`adaptercommon/coremapping/reqmapping` 已抽部分公共面） | 骨架复制后 mapper 分离不彻底 | 新增第 4 协议只加 mapper 的扩展性验证（书面 + 最小回归门测） | K10 附带（K10c） |
| P1 | 性能领先证据口径未标注（打字帧 62×、全屏 2.1× 为等价路径同机对比；完整 App 全链路未比） | 对比口径文档化不足 | 口径写入 PERFORMANCE；全链路对比列为后继实测；不夸大 | K2 附带（K2c） |
| S1 | 跨线程面缺压力证据（TSSEBridge 锁、`hooks.executor` 线程；旧 S2 改名） | 门测覆盖竞态未知，并发模型本身不改 | 压力/HeapTrc 门测补齐 | K6 附带（K6c，归入 Wave 2，与持久化压力同跑） |
| R1 | 可反哺候选：单槽计时、泛型有界 FIFO、取消适配单源、字节格式化（bridge §5.1 通用判定；部分如倒数计时 `RetryRemainNow` 已收敛，需先审计现状再定队列） | 符合通用判定即排队，一次一 worktree | K0 审计输出反哺队列（附录 B）；本 Plan 内只消费结论，不扩范围 | K0 附带（K0b） |
| C1 | 缺 `THIRD-PARTY-NOTICES` 轻量版（依赖仅 nextPas core + FPC；`package` 已把 pin 打进 tarball 是好习惯，需正式化）；发行 flags 未分 dev/dist | 发布面首轮缺席清单部分已补（LICENSE/CHANGELOG/Dockerfile/pin/check 脚本现存），剩余本项 | NOTICE 轻量版 + dev/dist flags 分离 + 二进制加固说明 | K18 附带（K18c） |

## 2. 实施顺序总览（依赖、风险、收益排序）

```text
Wave 0  K0 审计 + K1 卫生 + K2 文档 —— 无前置，低风险，全后续的前置
  → Wave 1  K3 MCP + K4 沙箱审批 + K5 签名配置 —— 前置 K0 + K2（CONTRACT 措辞符合 K2 口径）；
      正确性天花板（错误放行不可逆）；实现可三刀并行（不同模块），core 反哺串行（K4 先，K5/K13 的反哺进 K0b 排队）
  → Wave 2  K6 会话契约 + K7 FTS/压缩（+S1 压力） —— 前置 K2；K6 先冻结事件轨 kind + ack 查询签名（接口先行），K4 TUI 只对冻结签名编程；
      名义上 Wave 2 可与 Wave 1 文件并行，但语义串行（K6 接口冻结先于 K4 TUI 实现）
  → Wave 3  K8 工具契约 + K9 协调器 + K10 采样（+D3 验证） —— 依赖 K6（消费冻结的 Phase 枚举与事件相位）；
      三刀串行（tools→runtime→provider；K10 主模块为 provider，runtime.retry 只读消费，薄装配豁免）
  → Wave 4  K11 workflow —— 依赖 K8/K9 + K7 裁决（workflow journal 不依赖 session.index，仅依赖 K6 ack）；单刀（脚本裁决书先行评审后再实现）
  → Wave 5  K12 搜索抓取 + K13 图像 —— 依赖 K4（SSRF 门与沙箱策略同源；SSRF 门独立 fail-closed，不依赖 K4 开关）；两刀并行（tools 内不同单元）
  → Wave 6  K14 → K15 → K16a → K16b → K16c 全串行 —— PTY 场景库先立后拆；K16 跨模块子刀标注薄装配豁免（仅拆分+转发放行，禁业务逻辑）
  → Wave 7  K17 ‖ K18（不同面；任一 adopt 实现另立 K18-x 刀，默认关）→ K19 总验收
```

排序理由：审计与门禁先行防返工；裁决与沙箱先行因错误放行不可逆；会话耐久先于工具契约因事件相位是契约输入；
工具契约先于 workflow 因 host 通道与取消矩阵是引擎前置；抓取依赖沙箱策略；TUI 独立可晚但内部必须串行（先立场景后拆分）；
分发收尾因每项需稳定门禁。
单模块纪律：每刀主模块唯一；跨模块只允许薄装配（接线/快照同步/文面同步），禁业务逻辑；K10/K16/K18 的跨模块处已逐刀标注豁免范围。

## 3. 任务明细（问题→整改任务→验收标准）

### K0 存量审计（前置：无；主模块：无，读+记）

- 问题：首轮 823 行 Plan 部分落地（§0），无现状清单则新刀必与已立单源冲突。
- 根因：连续收口后无“已立/剩余”对照表。
- 目标形态：一份审计表：首轮每 ID → 已立（文件:行）/剩余（本 Plan 任务号）/注销（理由）；R1 反哺队列落附录 B；E4 分片需求书面（脚本落点 + 报告格式）。
- 整改方案：只读；逐 ID 在 src/docs/scripts 中定位证据；输出 `docs/plans/grok-build-remediation-plan.md` 顶部审计附录（只增附录，不改旧正文）+ 本文件附录 A 定稿。
- 涉及范围：docs 只增附录；不碰 src/tests。
- API/架构调整：无。
- 实现顺序：Wave 0 首刀。
- 前置依赖：无。
- 测试与验证：审计表行数 = 首轮 Plan ID 总数（附计数命令 `grep -c` 口径，零空行，每行含文件:行或注销理由）；
  core 五面存在性消项（checksum/crypto/DNS/图像/Ed25519）；`ls tests/tui/*.lpr | wc -l` 复核 29；bridge §5.1 核对 R1 候选；`make docs-check` 绿。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更。
- 完成标准：首轮 E/M/D/A/P/S/R/C/G-delta 全行有去向；R1 反哺队列（K0b，附录 B）与 E4 分片需求（K0c：`scripts/run-tui-shards.sh` 已落盘，29 二进制逐个指名，`TUI-SHARD: ran=29 fail=0` 实测）书面输出。

### K1 工作区卫生（前置：无；主模块：无，git 操作）

- 问题：E1（8 未提交 + 2 疑似过期分支 + 空 `binary/`）。
- 根因：见 E1。
- 目标形态：`git status` 可说明；`binary/` 删除；分支确认后清理。
- 整改方案：作者确认 8 改动语义后 `feat(...): …` 提交（危险动作须作者显式授权，本刀不代提交，只出清单与建议信息）；
  确认 `wip/c4-reactor-20260926`、`knife/t13r-presentation-wiring` 是否已合/已弃后删除；`rmdir binary`（空目录，git 本不收录，零风险）。
- 涉及范围：git 状态，不碰代码语义。
- API/架构调整：无。
- 实现顺序：Wave 0，与 K0 并行。
- 前置依赖：无。
- 测试与验证：`git status --short`、`git branch -vv`、`ls binary` 三命令输出留痕；清单三件套原文粘贴（status/branch/worktree）。
- 性能要求：无。
- 兼容性/迁移影响：删分支前确认已合入 main（`git branch --merged main`）。
- 完成标准（两档）：本刀完成 = 清单明确（三件套原文，可进下一刀）；状态干净 = 去向枚举全闭环（已合入 main / 已弃（作者确认）/ 已归档），为 K19 前置。
- K1c（CI/风格）：`.github/workflows/ci.yml` 钉 FPC 版本（`fpc -v` 期望前缀 `3.3.1`，断言落 ci.yml）+ 注释升级纪律；
  `docs/design-conventions.md` 增风格禁令附录（禁令+理由+替代 API，学 grok `clippy.toml` reason 格式）。

### K2 文档同步（前置：K0；主模块：docs）

- 问题：E2 全项 + P1 口径。
- 根因：见 E2。
- 目标形态：ROADMAP §8 唯一数字源；周边文档只指不抄；D30 有去向；`design/README.md` 有用途/生成方式；
  `docs/plans/` 执行入口只剩本文件 + ROADMAP（余者顶部注“档案”）；`superpowers/` 现役 17 个有引用证据或归档。
- 整改方案：逐文件改状态词为 DONE 口径并回指 ROADMAP；19 个 CONTRACT（顶层 13 + 子域 6）逐个核对，历史数字改为“见 ROADMAP §8（某日快照 N）”；
  D30：查 git 历史有无 D30，若无则在 glossary 书面注销空号；`design/README.md` 新建；
  plans 多头：余档顶部加档案声明（不动正文）；superpowers：`grep` 引用，无引用者 `git mv` 进 archive。
- 涉及范围：docs + archive；不碰 src/tests。
- API/架构调整：无。
- 实现顺序：Wave 0，K0 之后。
- 前置依赖：K0（需审计表确认哪些数字是历史证据）。
- 测试与验证（一项一谓词）：`make docs-check` 绿；`grep -rn "增量" docs/*/README.md` 零命中；
  `grep -rn "D30" docs/design-conventions.md docs/glossary.md` 仅注销行（排除本文件自身）；
  `test -f design/README.md`；plans 余档顶部档案声明（`grep -L` 抽查仅本文件 + ROADMAP 无声明）；
  superpowers 现役每个有 `grep` 引用证据或已归档。
- 性能要求：无。
- 兼容性/迁移影响：纯文档；外部引用链接保持（只改字不改名）。
- 完成标准：§1 E2 所列 7 项逐项闭环；P1 口径写入 `docs/tui/PERFORMANCE.md §4`（K2c：等价路径同机对比口径 + 全链路对比列后继）。

### K3 MCP 生产级（前置：K0、K2；主模块：tools；`server.commands` 薄装配豁免）

- 问题：F2。
- 根因：见 F2。
- 目标形态：OAuth 完整流 + diff 保活 + init 状态机 + 不可达退避 + 图标配额 + disabled 持久化；
  `server.commands` 的 `McpListPrompts` 接真实 `tools.mcp` 数据源（消除传空）。
- 整改方案：`tools.mcp` 内增量（OAuth 经 core.http，不自写 TLS；需反哺进 K0b 队列，不在仓内第二套实现）；init 状态机
  （NotStarted/Starting/Finished/Complete + handshake 集合 + generation 认领）；
  `update_configs_diff` 仅拆装变化 server；60s cooldown/600s lease；8 图/64KB；`disabled_tools` 落盘。
- 涉及范围：`src/code888.tools.mcp.pas` + `src/code888.server.commands.pas`（装配，signature 不变）+ `docs/tools/CONTRACT.md` + 门测。
- API/架构调整：新增 `tools.mcp` 公开过程（OAuth 状态查询、init 状态）；commands 装配 signature 不变。
- 实现顺序：Wave 1，可与 K4/K5 并行（实现面）；CONTRACT 措辞符合 K2 口径。
- 前置依赖：K0（确认 K6.1 最小面边界）、K2。
- 测试与验证：`make test-tools` + `make docs-check` + 新增门测落 `tests/tools/test_mcp_production.lpr`（暂名，CONTRACT 冻结时定；
  OAuth 模拟、diff 保活、退避计时用 fake clock、配额截断、disabled 往返，新增 ≥1 项有名单）；非法输入 fail-closed。
- 性能要求：diff 更新不惊群重启（handshake 集合驱动 `is_initialized`，早 `finish_init`）。
- 兼容性/迁移影响：最小面行为保持；新增配置键需 `docs/config` 同步 + `GetOrigin` 可溯。
- 完成标准：6 子项逐项门测绿；`McpListPrompts` 真实数据源门测覆盖空/非空两态。

### K4 沙箱与审批（前置：K0、K2；主模块：workspace/permission + tui 三视图；core 反哺走 worktree，串行 K4 先）

- 问题：F3。
- 根因：见 F3。
- 目标形态：deny 内核强制 + `restrict_network` + extends；TUI permission/plan/question 三视图 + consent `can_accept` 门控；hook 写拒锁定。
- 整改方案：首步更新 registry + bridge §4（permission 新增 deny 查询过程登记 + tui 只读依赖登记；permission 只做纯判定、无 IO，强制执行在 core facade）；
  core 侧（新 worktree）：deny 强制面 + 网络 seccomp 面（Pascal 可行子集，书面裁决 Landlock/Seatbelt/bwrap 哪些落地）；
  本仓：`permission.profile` 保留三档 + deny 内核；TUI 三视图 + consent 门控；非法必落 read-only。
- 涉及范围：core worktree（新 facade，名在裁决中定）+ `src/code888.workspace.permission.pas`（deny 查询过程签名 CONTRACT 冻结时定）+
  三视图新建 `src/code888.tui.session.view.{permission,plan,question}.pas`（暂名，CONTRACT 冻结时定）+ CONTRACT + 门测。
- API/架构调整：permission 新增 deny 强制查询过程；TUI 新增三视图装配（`tui.port` 扩展，runtime 侧只读快照不变）。
- 实现顺序：Wave 1，可与 K3/K5 并行（实现面）；core 合并回 main 后本仓接线（AGENTS §7 顺序）。
- 前置依赖：K0、K2；core main 干净（合前 `git -C <worktree> status --short` 为空）。
- 测试与验证：deny 展开失败拒启动；网络键控于配置（apply 失败仍有 seccomp）；TUI consent 单测（门测名 CONTRACT 冻结时点名）；
  `make test-permission test-tui bench-check`（bench 统一句）绿。
- 性能要求：沙箱 apply 路径 bench 统一句。
- 兼容性/迁移影响：既有三档 profile 语义保持；新增 deny 面默认关→显式开（迁移期），期满默认开（CONTRACT 写明两阶段版号）；
  K4/K12 两阶段矩阵进 CONTRACT（K4 开关 × K12 SSRF 门四组合行为；SSRF 门独立 fail-closed，不依赖 K4 开关）。
- 完成标准：fail-closed 探针全绿；三视图门测绿；core worktree 已合+已清理。

### K5 签名配置（前置：K0、K2；主模块：config）

- 问题：F8。
- 根因：见 F8。
- 目标形态：签名 requirements + `version_overrides` + 坏层 warn 跳过 + 原子写 + rollback floor。
- 整改方案：先一句话裁决 core 签名面（checksum/crypto 二选一；Ed25519 缺则进 K0b 队列，不在仓内第二套实现）；
  `code888.config` 增签名验 + 版本覆盖打补丁；`deep_merge_toml` 语义（表合并、数组替换）书面进 CONTRACT；单层失败跳过不丢整批。
- 涉及范围：`src/code888.config.pas` + `docs/config/CONTRACT.md` + 门测（fake fs 注入点为 config 装配点，具体函数 CONTRACT 冻结时点名）。
- API/架构调整：新增签名/覆盖查询过程；`GetOrigin` 覆盖新键。
- 实现顺序：Wave 1，可与 K3/K4 并行（实现面）；CONTRACT 措辞符合 K2 口径。
- 前置依赖：K0（K0 审计确认 core checksum/crypto 面存在性）、K2。
- 测试与验证：字节改动即降级；坏层跳过；原子写断电语义（fake fs 注入）；`make test-config` + `make docs-check` 绿。
- 性能要求：加载路径 bench 统一句。
- 兼容性/迁移影响：无签名文件行为不变；签名文件验签失败 fail-closed（CONTRACT 写明）。
- 完成标准：5 子项门测绿（新增 ≥1 项有名单）；`docs/config` 与实现一致。

### K6 会话耐久契约（前置：K2；主模块：session）

- 问题：F4 契约部分 + S1 压力。
- 根因：见 F4。
- 目标形态：掉电契约进 CONTRACT；cwd 切换/strip 重写 ack 路；owner-only 目录强制；远端→本地子会话解析；真源不动；
  `SessionEvent Phase` 枚举冻结（K8/K17 消费）；压力门进 `test-full`。
- 整改方案：CONTRACT 先行（丢失上界/fire-and-forget vs await/barrier/原子 rename 先 fsync/Windows 降级 + Phase 枚举冻结）；
  ack 落 `session.core` + `session.presence`（暂定，CONTRACT 冻结时定）；fork 快照 admitted 列表；
  S1：TSSEBridge 锁 + hooks.executor 压力/HeapTrc 门测（K6c，并发模型不改；旧 D6 删桥条件：core 拉面落地后删桥，此前桥加背压与上限可测，K0 确认桥现状行号）。
- 涉及范围：`src/code888.session.*.pas` + `docs/session/CONTRACT.md` + 门测（+压力门接入 `Makefile:284`，改 Makefile 在本刀）。
- API/架构调整：新增 ack 查询过程；`FlushAndAck` 语义冻结。
- 实现顺序：Wave 2 首刀；K6 先冻结事件轨 kind + ack 查询签名，K4 TUI 只对冻结签名编程。
- 前置依赖：K2。
- 测试与验证：ack 语义门测；owner-only 门测；远端→本地解析门测；坏索引重建；
  压力（缺省 ≥1000 轮 × 4 线程，HeapTrc 零泄漏，CONTRACT 可调）；`make test-session bench-check`（bench 统一句）绿。
- 性能要求：barrier 只同步脏文件；持久化 bench 统一句。
- 兼容性/迁移影响：既有 checkpoint 文件兼容读；新 ack 面只增不改。
- 完成标准：契约逐条有门测（含 Phase 冻结）；压力门进 test-full。

### K7 FTS 与压缩（前置：K6；主模块：session）

- 问题：F4 索引部分。
- 根因：见 F4（`session.index` 外置派生缓存已有，缺后台 FTS 与两遍压缩）。
- 目标形态：后台 FTS（settling 状态）+ 损坏重建 + 两遍压缩；10 万行定位达标（bench 钉）。
- 整改方案：扩展 `session.index`（真源 `events.jsonl` 不动，外置增量）；分词面用 core 文本面（有则用，无则 K0b 反哺；纯 Pascal 实现则性能免责，CONTRACT 写明）；
  bootstrap/recovery；压缩两遍（策略/选择/组装，宿主 trait 缝）；分阶段验收（FTS+重建先绿，压缩后绿）。
- 涉及范围：`src/code888.session.index.pas`（+新 `session.search` 若超 800 行则拆）+ 新建 `benchmarks/session/bench_session_index.lpr` + Makefile 目标并接入 bench-check + CONTRACT。
- API/架构调整：新增搜索查询过程；索引损坏只读降级（fail-open 读，fail-closed 写，CONTRACT 写明）。
- 实现顺序：Wave 2，K6 之后。
- 前置依赖：K6（ack 路是索引 feeding 前提）。
- 测试与验证：FTS 召回门测；损坏重建；10 万行定位阈值（µs 数 CONTRACT 冻结时定）；`make test-session bench-check` + `make docs-check` 绿。
- 性能要求：后台索引不阻塞 turn；阈值手工为准 + 生成器评论（沿首轮纪律，K0 确认 `scripts/gen-bench-thresholds.sh` 现状）。
- 兼容性/迁移影响：无索引时全量扫回退（行为保持）；索引为派生缓存可删。
- 完成标准：召回+重建+定位三门测绿（新增 ≥1 项有名单）。

### K8 工具运行时契约（前置：K6；主模块：tools）

- 问题：F9。
- 根因：见 F9。
- 目标形态：CONTRACT 增补：typed 实现 vs 线传输 vs 运行时路由三层；`[Progress*, Terminal]` 三构造器 + 无 Terminal 即协议错；
  `TypedExtensions` 开放注册 + `merge_defaults`；`ToolError{kind,detail,source,details}` + 计费四分 + `detail` 面向模型；
  `ToolCapabilities` 声明全集；`BehaviorVersion` 未知硬错；`ToolSearchIndex` 后端可换；MCP `model_output` 永不为空。
- 整改方案：CONTRACT 先行 + `src/code888.tools.{base,registry,validate,errors}.pas` 最小实现（错误四元组 + capabilities 声明 + 流不变式检查）；
  存量工具分批迁移出本刀（迁移清单由本刀输出，由 K19 点名验收，每项有认领刀号或 ROADMAP §8 落点）。
- 涉及范围：`docs/tools/CONTRACT.md` + `tools.base/registry/validate/errors` + 门测。
- API/架构调整：`TToolContext` 只增扩展注册过程，不改既有字段（存量 record 兼容）。
- 实现顺序：Wave 3 首刀；消费 K6 冻结的 Phase 枚举（事件相位是错误 kind 输入）。
- 前置依赖：K6。
- 测试与验证：流无 Terminal 即红；未知 behavior 硬错；计费四分各一例；`make test-tools` + `make docs-check` 绿。
- 性能要求：无（契约层）。
- 兼容性/迁移影响：存量工具行为不变；新契约只增检查（先告警后强制：告警载体为 `scripts/check-duplication.sh` warn→fail 两阶段，CONTRACT 写明）。
- 完成标准：契约逐条有门测；迁移清单输出（工具×需改项）。

### K9 子代理协调器（前置：K8；主模块：runtime）

- 问题：F10。
- 根因：见 F10。
- 目标形态：单写者 coordinator（admission 队列 + 状态机 + 前景 deadline + 配额）+ 决议纯逻辑独立
  （优先级 override>role>persona>parent，零 session 依赖）+ 取消目标矩阵 + 后台化协议。
- 整改方案：`runtime.subagent` 内增 coordinator（host 只换 ChildRunner 注入，注入点 K9 验收断言）；
  决议函数纯化独立（可单测）；取消目标四元组 + workflow cancel waiter（K11 消费）。
- 涉及范围：`src/code888.runtime.{subagent,jobs,sched}.pas` + `docs/runtime/CONTRACT.md` + 门测（实现与测试一一对应）。
- API/架构调整：新增 coordinator 查询过程；既有 `run_agent` 登记语义保持（D32 不退化；旧 A3 登记簿单一所有者语义并入本刀）。
- 实现顺序：Wave 3，K8 之后；与 K10 串行（同 runtime 族，K9 先）。
- 前置依赖：K8。
- 测试与验证：admission/配额/deadline/取消矩阵门测；`scripts/check-modules.sh` 断言决议单元 `uses` 不含 session/server；
  `make test-runtime bench-check`（bench 统一句）绿。
- 性能要求：`bench-sched` bench 统一句。
- 兼容性/迁移影响：单机取消 token 树语义保持；新增面默认不启用配额（显式开）。
- 完成标准：状态机全转换有门测；纯决议零依赖；host 注入点断言绿。

### K10 采样分层（前置：K9；主模块：provider；`runtime.retry` 只读消费，薄装配豁免）

- 问题：F11 + D3 验证。
- 根因：见 F11。
- 目标形态：分层采样契约（Pascal 同步模型适配裁决书：哪些适用/哪些拒用+理由；含 `request_compression/prewarm` adopt/defer）+
  重试顶 + doom 信号采集（per-attempt 隔离）；D3：新增第 4 协议只加 mapper 的扩展性门测。
- 整改方案：`src/code888.provider.sampling.pas` 扩展策略与估算；`src/code888.runtime.{retry,turn}.pas` 增重试顶与抖动（退避顶秒数 CONTRACT 定）；
  doom 采集器（同 tool+input 重复阈值已有 S10 问询，行号 K0 确认；本刀补 per-attempt 隔离与服务端信号透传）；
  D3 门测（K10c）：最小第 4 mapper（测试替身，不引入第 4 真协议生产代码）验证扩展点，落 `tests/provider/test_mapper_extend.lpr`（暂名）。
- 涉及范围：`provider.sampling` + `runtime.retry/turn`（只读消费面）+ CONTRACT + 门测。
- API/架构调整：新增采样查询过程；`WeightedTokens/Deduct` 计费名保持（与 `EstimateMessageTokens` 分名已立，不碰）。
- 实现顺序：Wave 3 末刀；K9 之后。
- 前置依赖：K9。
- 测试与验证：重试 15 次/退避顶/fake clock；doom 隔离；第 4 mapper 扩展门测；`make test-provider test-runtime` + `make docs-check` 绿。
- 性能要求：退避等待可被 Cancel 打断（已有语义，保持）。
- 兼容性/迁移影响：重试策略变更走配置键 + CONTRACT 两阶段。
- 完成标准：裁决书 + 门测全绿（新增 ≥1 项有名单）。

### K11 workflow 引擎（前置：K8、K9 + K7 裁决；主模块：runtime 新 `workflow` 子域）

- 问题：F1。
- 根因：见 F1。
- 目标形态：确定性脚本子集 + host 请求通道（SpawnAgent/ReserveAgentCalls/Phase/Log/Telemetry/BudgetQuery/RenderTemplate/ScratchFile/GitDiffSince 按需子集，CONTRACT 点名）；
  `parallel()` 预算预留语义；journal 落轨 + replay/record/covers/prune；validate 先行；`pause/await_user` 控制令牌；常量护栏（phase 数/并行上限/host 调用上限，数值 CONTRACT 定）。
- 整改方案：首步 registry 新增 `runtime/workflow` L3 行（允许依赖：protocol + runtime jobs/subagent 接口 + core.fs/json 落轨）+ `layer-mapping.md` §1 更新；
  脚本语言裁决先行评审（三选一书面：复用 Rhai 经 core 绑定 / Pascal 子集 / 拒脚本只做编排 DSL；若选 Rhai 绑定则 core 落点与 worktree 句在裁决中定，走 K0b 排队；三仓对照强制）；
  新 `src/code888.runtime.workflow.pas`（超 800 行则拆 host/journal/run 子域）；jobs 加 journal 落轨（D32 不退化）。
- 涉及范围：新 workflow 子域 + `runtime.jobs/subagent` 接线 + CONTRACT + 门测。
- API/架构调整：新增 workflow 公开面（launch/pause/resume/cancel/query）；既有 jobs 语义保持。
- 实现顺序：Wave 4 单刀；K7 裁决先行（workflow journal 不依赖 session.index，仅依赖 K6 ack）。
- 前置依赖：K8、K9。
- 测试与验证：确定性（禁 wall-clock/sleep，validate 拒 `eval/sleep/exit/timestamp` 等价物）；journal 重放一致；取消穿透；
  `make test-runtime` + `make docs-check` 绿。
- 性能要求：`MAX_PARALLEL` 上限 bench（admission 队列行为，数值 CONTRACT 定）。
- 兼容性/迁移影响：新面默认关；jobs 老行为保持。
- 完成标准（按裁决分支）：脚本裁决书 + 引擎门测 + journal 重放门测全绿；若选拒脚本则验收为编排 DSL + journal 落轨 + validate。

### K12 搜索抓取（前置：K4；主模块：tools）

- 问题：F5。
- 根因：见 F5。
- 目标形态：实时搜索后端（Responses 能力；若拒用则书面替代+理由）+ `allowed/excluded` 原子归一 + SSRF DNS 后验（默认拒内网，`allow_local` 显式放行）+ TTL 缓存（仅完整内联文本，截断 artifact 永不缓存）+ 溢出/产物落盘分流。
- 整改方案：http 使用通道先裁决（经 `tools.fetch` 唯一出口；是否需 `check-modules.sh` 例外由 K0 审计裁决，registry tools 行只登记 fetch 收敛点）；
  core DNS 面审计（缺则 K0b 反哺，禁仓内自写 DNS/套接字）；`tools.search` 增 web 后端（经 `tools.fetch` 传输抽象）；
  `tools.fetch` 增 SSRF 门 + 缓存 + artifact 分流；配置域控键（键名 CONTRACT 定；TTL/容量数值 CONTRACT 定）。
- 涉及范围：`src/code888.tools.{search,fetch}.pas` + config 键 + CONTRACT + 门测。
- API/架构调整：新增搜索/抓取查询过程；传输抽象 signature 不变。
- 实现顺序：Wave 5；K4 之后；与 K13 并行。
- 前置依赖：K4。
- 测试与验证：SSRF 内网拒/显式放行；缓存截断不缓存；域控原子替换；无真网 CI（Fake 传输；`make test-tools` 全程无出站连接）；
  `make test-tools` 绿。
- 性能要求：TTL + 容量上限（bench 统一句；截断永不缓存，内存封顶）。
- 兼容性/迁移影响：本地 grep/glob 行为不变；新后端默认关→显式开。
- 完成标准：SSRF/缓存/域控门测绿（新增 ≥1 项有名单）；真网用例标 `[manual]` 不进 CI。

### K13 图像链（前置：K4；主模块：tools；`tui.img` 消费侧薄装配豁免）

- 问题：F6。
- 根因：见 F6。
- 目标形态：五级门（嗅探→allow-list→结构完整性→全解码上限→转码）；16MP 炸弹上限；voice 管道仍后移（书面保持）。
- 整改方案：`tools.media` 增校验链（经 core 图像面，面名 K0 确认，缺则 K0b 反哺）；转码前头探维度（头探/全解码触发阈值 CONTRACT 定）；
  fixture 落 `tests/tools/fixtures/image/`（新建，小图）。
- 涉及范围：`src/code888.tools.media.pas` + `tui.img` 消费侧 + CONTRACT + 门测。
- API/架构调整：新增校验查询过程；生成网关 signature 不变。
- 实现顺序：Wave 5；K4 之后；与 K12 并行。
- 前置依赖：K4（K0 确认 core 图像面存在性，缺则 K0b 排队）。
- 测试与验证：CRC/EOI/炸弹上限/转码门测；`make test-tools` 绿。
- 性能要求：大图头探先行，全解码仅按需。
- 兼容性/迁移影响：非法图像 fail-closed 收紧走两阶段（先告警后拒绝，CONTRACT 写明过渡版号，学 K16 `REMOVAL_IN` 式；此前透传处收紧需 migration note）。
- 完成标准：五级门门测绿；voice 后移书面。

### K14 主题量化（前置：K0；主模块：tui）

- 问题：F7 量化部分。
- 根因：见 F7。
- 目标形态：truecolor→256→16 量化链 + ANSI16 极性感知覆写 + OSC11/OSC12 自适应 + rollout 门控；颜色永不硬编码（全经当前主题）。
- 整改方案：`src/code888.tui.{theme,terminal}.pas` 增能力检测 + 量化 + 极性覆写；`terminal` 主题走 rollout；cursor 谁画谁清（补一条门测）。
- 涉及范围：`tui.theme/terminal` + `docs/tui/CONTRACT.md §5`（57 项矩阵扩展方式书面）+ 门测。
- API/架构调整：新增主题查询过程；既有 5 主题 token 不变。
- 实现顺序：Wave 6 首刀。
- 前置依赖：K0。
- 测试与验证：ANSI16/别名/rollout 门测（学 grok theme 内 ~20 单测）+ cursor 门测；`make test-tui bench-check`（bench 统一句）绿。
- 性能要求：`ThemeValidate.throughput ≤2000µs` 保持（57 项矩阵+1 吞吐）。
- 兼容性/迁移影响：既有主题视觉不变（量化只在弱终端生效）。
- 完成标准：量化链门测绿；矩阵扩展方式书面。

### K15 PTY 回归（前置：K14；主模块：tui 测试面）

- 问题：F7 回归部分。
- 根因：见 F7（回归停在脚本级）。
- 目标形态：PTY 场景库 YAML（`tests/tui/pty/*.yaml`，覆盖既有 `smoke_tui.py/check-tui-pixels.sh/check-tui-resize.sh` 全场景 +
  stall/teardown/reader 分离三证据）+ harness（tmux/pty 二选一，开工前裁决，缺省建议复用既有 tmux 脚本链）；空闲门禁（旧 P2）保持。
- 整改方案：场景库 + harness；既有脚本逐个迁入场景库或书面保留理由；事件循环 stall 检测 + teardown fence（三证据各一条门测，名 CONTRACT 定；若无则补）。
- 涉及范围：`tests/tui/` + `scripts/` + `tui.loop`（如需）+ CONTRACT。
- API/架构调整：无公开 API 变更（测试面）。
- 实现顺序：Wave 6，K14 之后；K16 之前（先立后拆）。
- 前置依赖：K14。
- 测试与验证：场景库全绿；`make smoke-tui check-idle-cpu` 保持；0.000% 空闲复核脚本保留。
- 性能要求：空闲 CPU 门禁保持（S45 闭环不退化）。
- 兼容性/迁移影响：零行为变更。
- 完成标准：场景数书面（≥既有脚本覆盖）；全绿。

### K16 TUI 收敛（前置：K15；主模块：tui；跨模块子刀标注薄装配豁免）

- 问题：D1 + D2 + E3。
- 根因：见 D1/D2/E3。
- 目标形态：view.* 逐单元 keep/merge 裁决执行；daemon/agent/session.core 各一刀拆分（门测零修改全绿前置）；`deprecated` 每壳删除版本或转正；
  头注释全补；guard 覆盖本批 `deprecated`（只拦新增业务逻辑引用，豁免一行转发到单源）。
- 整改方案：K16a view.*（18 单元逐个裁决：单源委托保留，纯透传壳删除/并回；裁决表 18 行落 `docs/tui/` 附录，冻结时定）；
  K16b 大文件三刀（沿 mermaid 六簇模式；server 刀禁直读 session，经 runtime 快照；K16b 前置验收补 mermaid 六簇文件清单）；
  K16c 垫片（`src/code888.runtime.pas:153-199`、`src/code888.workspace.pas:49-67`、`src/code888.tui.app.pas:335-336,1350-1352`、
  `src/code888.tools.{assemble,converters}.pas` 窄/胖双槽：定删除版本，`scripts/check-modules.sh` 扩展拦截新增引用）+ 头注释全补 + `docs-check` + `docs/plans/layer-mapping.md` 同步。
- 涉及范围：`tui.session.view.*` + `server.daemon/agent` + `session.core` + 三门面 + guard 脚本 + CONTRACT。
- API/架构调整：删除只删 `deprecated` 旧签名；新签名不变；`layer-mapping.md` 同步。
- 实现顺序：Wave 6 全串行：K14→K15→K16a→K16b→K16c。
- 前置依赖：K15（先立后拆）。
- 测试与验证：每刀门测零修改全绿（先跑后拆）；guard 故意引用即红（业务逻辑引用；转发豁免）；
  `make test-tui test-server test-session` 绿。
- 性能要求：`bench-tui` bench 统一句。
- 兼容性/迁移影响：旧签名删除走 `REMOVAL_IN` 版本（CONTRACT 写明删版号）；门面 B113 保留。
- 完成标准：裁决表 18 行全有去向（删/转正/保留转发）；三刀拆分绿；guard 扩展绿。

### K17 可观测（前置：K8；主模块：server + tools；事件相位以 K6 冻结为准）

- 问题：F12。
- 根因：见 F12。
- 目标形态：`ToolNotification` 类型化 + `send_*` 锁步；`SessionEvent{Phase,ToolOutcome,TurnOutcomeLabel}`（枚举以 K6 冻结为准，只增新 kind）；
  崩溃转储 + 全模块 `LastErrorCode/Text`（全模块 = registry 模块清单，表 K0 确认）；otel 不做保持并书面；
  telemetry 五件套裁决（Mixpanel/Sentry/OTel/unified-log/sampling_log：OTel 不做，其余四件 adopt/defer 逐项，最小）。
- 整改方案：`server.diag` 扩展（崩溃转储 + 快照清单已有，补 LastError 全覆盖；覆盖表落 `docs/server/` 附录，冻结时定）；
  通知枚举与发送端一一锁步（`scripts/check-duplication.sh` 数量一致断言）；事件相位进 `session` event 轨（只增新 kind）。
- 涉及范围：`src/code888.server.diag.pas` + `tools` 通知 + `session` 事件 + CONTRACT + 门测。
- API/架构调整：新增通知/诊断查询过程；既有 event 行格式不变（只增新 kind）。
- 实现顺序：Wave 7；K8 之后；与 K18 并行。
- 前置依赖：K8。
- 测试与验证：锁步断言绿；崩溃转储 fixture；`make test-server test-tools bench-check`（bench 统一句：通知路径不进热回归）绿。
- 性能要求：通知路径 bench 统一句。
- 兼容性/迁移影响：事件消费者（TUI/server）只增处理分支。
- 完成标准：锁步断言绿；LastError 全模块覆盖表落盘。

### K18 分发收尾（前置：K0；主模块：docs（裁决文）；任一 adopt 实现另立 K18-x 刀，默认关）

- 问题：F13 + C1。
- 根因：见 F13。
- 目标形态：裁决表 17 行 + 保持项 4 行（下表，以表为准，新增另立任务）；adopt 项最小可用；`THIRD-PARTY-NOTICES` 轻量版；dev/dist flags 分离 + 加固说明。
- 裁决表（adopt/defer 在本刀书面定稿）：bundle、marketplace、dashboard、foreign-sessions、active-sessions、secrets、extra-ca、graph、
  gix-status、hunk-tracker、compaction-transcript、memory（规模化）、fuzzy（规模化）、sampler（解耦）、hover/多模态预览、fsnotify 增量刷新、远端压缩路径。
- 保持项：otel 不做；75+ 模型表不做；Env overlay + GetOrigin 已最佳；taxonomy/version/persistence 三字段（K6.1 已立，K0 确认行号）。
- 整改方案：裁决先行（设计对照短表）；graph 全量 defer 保持骨架；本刀零 src 改动（除 NOTICE 新建 + Makefile 注释）；
  NOTICE 注明 core pin 来源；`package` 可复现保持（`--mtime`/`gzip -n` 已有）。
- 涉及范围：docs + Makefile 注释 + NOTICE 新建 + 门测。
- API/架构调整：adopt 项新增面默认关（另立刀）。
- 实现顺序：Wave 7；与 K17 并行。
- 前置依赖：K0。
- 测试与验证：NOTICE 与 tarball 内容一致（`make package` 后 `tar tzf <包> | grep -i notice`）；
  dev/dist flags 分离注释落盘（Makefile 对应行号验收时点名）；`make docs-check` 绿。
- 性能要求：无。
- 兼容性/迁移影响：零默认行为变更。
- 完成标准：裁决表 17+4 全行有去向；NOTICE 落盘；flags 分离书面。

### K19 总验收（前置：K1–K18；主模块：无，全仓）

- 问题：全 Plan 落地确认。
- 根因：不适用（验收刀）。
- 目标形态：§5 覆盖矩阵全绿；ROADMAP §8 同步；工作区干净。
- 整改方案（按序执行，任一步红即停）：
  1. `make check-modules && make check-duplication && make docs-check`（轻门禁三件套）
  2. `make test`（轻门全量）+ `scripts/gen-test-count.sh --check`
  3. `make bench-check`（阈值门）+ `make test-full`（重型：smoke-tui/check-idle-cpu/check-server-e2e）
  4. §5 矩阵逐行点名（点名格式：门测命令 + 通过数 + 日期，回写本文件 §5 对应行）
  5. 复核每刀新增门测名单（≥1 项/刀，有名单 + 全绿）+ K8 迁移清单认领确认
  6. ROADMAP §8 同步 + 本文件状态更新 + 作者提交（`feat(...): …`，须作者显式授权）
  7. worktree/分支清理确认（`git worktree list`、`git branch -vv`）
- 涉及范围：全仓只读验证 + 文档同步。
- API/架构调整：无。
- 实现顺序：最后。
- 前置依赖：K1–K18 全部完成标准达成（含 K1 状态干净档）。
- 测试与验证：本刀即验证（命令与通过数留痕：通过/失败/跳过）。
- 性能要求：bench 全绿；空闲 CPU 门禁保持。
- 兼容性/迁移影响：本刀只验证。
- 完成标准：7 步全绿 + 矩阵无红 + 工作区可说明。

## 4. 依赖与风险登记

| 风险 | 影响任务 | 缓解 |
|------|----------|------|
| core 反哺 worktree 长期不合，基线漂移 | K4、K5、K13（K11 视裁决） | 一次一 worktree，串行排队（K4 先，K5/K13/K11 进 K0b 队列顺序）；合前查 main 干净；worktree 即用即删；漂移先停后问（AGENTS §7） |
| TUI 拆分引入渲染回归 | K15、K16 | 门测零修改全绿前置；PTY 场景库先立后拆（Wave 6 全串行） |
| MCP OAuth 经 core.http 缺能力 | K3 | 进 K0b 队列，不在仓内第二套 TLS |
| 签名/索引/工作流三新面互相等待 | K5/K7/K11 | 接口先行（K6 冻结事件轨 kind + ack 签名；CONTRACT 冻结查询过程签名，实现可桩守卫 fail-closed） |
| 文档多头回潮 | K2 | 本文件 + ROADMAP 双单源；余档顶部档案声明 + `docs-check` 链接门 |
| CONTRACT 并发互踩 | K3/K4/K5/K6 | 章节锁（K3 tools 章、K4 permission+tui 章、K5 config 章、K6 session 章）；措辞符合 K2 口径 |

## 5. 覆盖矩阵（问题→任务→验收标准）

| 问题 | 任务 | 验收标准 |
|------|------|----------|
| E1 | K1 | 清单明确（三件套原文）可进下一刀；状态干净（去向枚举）为 K19 前置；`binary/` 消失 |
| E2 | K2 | 7 项逐项闭环（一项一谓词）；`docs-check` 绿；`增量` 零命中 |
| E3 | K16c | 垫片删版号全定；头注释全补；guard 拦截绿（转发豁免） |
| E4 | K0c | 分片脚本 `scripts/run-tui-shards.sh` 已落盘（29 二进制逐个指名，任一红即停）；单入口保留 |
| E5 | K1c | `fpc -v` 前缀 `3.3.1` 断言绿；风格禁令附录落盘 |
| F1 | K11 | 裁决书 + 引擎 + journal 重放全绿（按裁决分支验收） |
| F2 | K3 | 6 子项绿；`McpListPrompts` 空/非空两态绿 |
| F3 | K4 | fail-closed 探针绿；三视图绿；worktree 已清理 |
| F4 | K6/K7 | 契约门测 + ack + Phase 冻结 + FTS 召回/重建/定位绿 |
| F5 | K12 | SSRF/缓存/域控绿；真网 `[manual]`（无出站 CI） |
| F6 | K13 | 五级门绿；voice 后移书面 |
| F7 | K14/K15 | 量化链绿；场景库≥既有覆盖全绿；空闲门禁（旧 P2）保持 |
| F8 | K5 | 5 子项绿 |
| F9 | K8 | 契约条条有门测；迁移清单输出（K19 点名认领） |
| F10 | K9 | 状态机全转换绿；决议零依赖；host 注入断言绿 |
| F11 | K10 | 裁决书（含 request_compression/prewarm）+ 重试/doom/第4 mapper 绿 |
| F12 | K17 | 锁步断言绿；LastError 覆盖表落盘 |
| F13/C1 | K18/K18c | 裁决表 17+4 全去向；NOTICE + flags 书面 |
| D1 | K16a | 18 行裁决全去向（删/转正/保留转发） |
| D2 | K16b | 六簇清单前置 + 三刀拆分绿 |
| D3 | K10c | 第4 mapper 扩展门测绿（测试替身，零生产代码） |
| P1 | K2c | 口径入 PERFORMANCE；全链路列后继 |
| S1（旧 S2 改名） | K6c | 压力/HeapTrc 门进 test-full（缺省 ≥1000 轮 × 4 线程） |
| R1 | K0b | 反哺队列书面（附录 B） |

## 6. 最终验收流程（与 K19 一致，此处为执行口令）

```sh
make check-modules && make check-duplication && make docs-check
make test
scripts/gen-test-count.sh --check
make bench-check
make test-full
git status --short && git branch -vv && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写 §5 对应行（格式：门测命令 + 通过数 + 日期）；
全绿后同步 ROADMAP §8 与本文件状态，作者显式授权后提交。

## 附录 A 首轮 Plan 去向对照（旧 ID → 本 Plan 落点；行级证据 K0 落定）

| 旧 ID | 去向 | 本 Plan 落点 |
|-------|------|--------------|
| 旧 E1（benchmarks/tests RTL） | 已立 | K0 复核（`check-modules.sh:8-10,411-438` + 豁免 `test_provider`） |
| 旧 E2（路径双实现） | 已立 | K0 复核（`permission:461-465` + cells 转调） |
| 旧 E3（JSON helper 四名） | 已立 | K0 复核（`shared.jsonscalar` + 三处直调） |
| 旧 E4（重试三层） | 已立（残留 deprecated 见新 E3） | K0 复核 + K16c |
| 旧 E5（兼容垫片） | 剩余 | 新 E3 → K16c |
| 旧 E6（`ppUnspecified`） | K0 审计定去向；若剩余并入 K4 两阶段矩阵 | K0 → K4 |
| 旧 E7/M1（MCP 空实现） | 剩余 | 新 F2 → K3 |
| 旧 M2（记忆） | 部分已立（`tools.memory` 默认关）；规模化入裁决 | K0 复核 + K18（memory 行） |
| 旧 M3（FTS） | 剩余 | 新 F4 → K6/K7 |
| 旧 M4（journal） | 剩余 | 新 F1 → K11 |
| 旧 M5（沙箱） | 剩余 | 新 F3 → K4 |
| 旧 M6（Agent Builder/双宿主） | 部分已立（`skill-TAgentDef`）；Builder 去向 K0 定，defer 则入 K18 | K0 → K18 |
| 旧 M7（诊断崩溃） | 部分已立（`server.diag` 最小面）；剩余 | 新 F12 → K17 |
| 旧 M8（语音多媒体） | 部分已立（media 网关）；剩余校验链；voice 后移 | 新 F6 → K13 |
| 旧 M9（模型目录/cost 表） | 裁决保持（75+ 表不做） | K0 确认行号后注销 |
| 旧 M10（SDK/ACP/spawn-CLI） | 部分已立（`server.client/rpc/schema`）；spawn-CLI 不做 | K0 确认后注销 |
| 旧 D1（门禁聚合） | 已立 | K0 复核（`Makefile:280-281` 聚合） |
| 旧 D2（mermaid 大文件） | 部分已立（六簇）；剩余续拆 | 新 D2 → K16b |
| 旧 D3（provider 同形） | 部分已立（三桥）；剩余扩展性验证 | 新 D3 → K10c |
| 旧 D4（scrollback 分散） | 剩余 | K0 确认残留行号 → K16a/K16b |
| 旧 D5（有界 FIFO） | 进反哺队列 | K0b |
| 旧 D6（SSE 推转拉桥） | 压力覆盖 + 删桥条件（core 拉面落地后） | K6c（K0 确认桥行号） |
| 旧 A1（转调收敛标准） | 剩余 | K16a（含 guard 转发豁免） |
| 旧 A2（取消镜像） | K0 确认现状；剩余并入 K8 或 K0b | K0 → K8/K0b |
| 旧 A3（登记三名） | 剩余 | K9（登记簿单一所有者） |
| 旧 A4（Budget 分名） | 已立 | K0 复核（`EstimateMessageTokens` vs `WeightedTokens/Deduct`） |
| 旧 A5（倒数计时） | 已立 | K0 复核（`RetryRemainNow`） |
| 旧 A6（render.row 单函数） | 剩余 | K16a 裁决 |
| 旧 P1（性能口径） | 剩余 | 新 P1 → K2c |
| 旧 P2（空闲保持） | 保持项 | K15（空闲门禁） |
| 旧 P3（阈值生成器） | K0 确认现状后沿用 | K0 → K7 |
| 旧 S2（跨线程压力） | 改名 | 新 S1 → K6c |
| 旧 R2（可抽取项） | 进反哺队列 | K0b |
| 旧 G-delta（taxonomy/version/persistence 三字段） | 已立（K6.1） | K0 确认行号 |
| 旧 G-delta（压缩图像预算与远端路径、hover/多模态预览、fsnotify） | 入裁决 | K18 对应行 |
| 旧 G-delta（Env overlay + GetOrigin 已最佳） | 保持 | K0 确认后注销 |

## 附录 B K0b 反哺队列（种子；K0 落定优先级 + worktree 顺序）

- 候选：单槽计时、泛型有界 FIFO、取消适配单源、字节格式化（bridge §5.1 判定；已收敛项 K0 注销）。
- 条件项（K0 确认缺失才进队）：core deny 强制面 + 网络 seccomp（K4，先行）、checksum/crypto + Ed25519（K5）、core 图像面（K13）、
  core DNS 面（K12）、core 文本分词面（K7）、Rhai 绑定落点（K11 视裁决）、MCP OAuth 缺口（K3）。
- 纪律：一次一 worktree，串行排队；合前 main 干净检查；即用即删。

## 附录 C 执行状态（goal 回合记录；未完成项为后继 scope，不降低目标）

> 记录日期 2026-09-29。状态词：已落地 / 部分落地 / 未开工（后继）。未开工项注明前置 блоки点，
> 目标与验收标准不变（见 §3/§5）。

| 任务 | 状态 | 本回合证据或后继前置点 |
|------|------|------------------------|
| K0 审计 | 已落地 | 基线证据（210 单元/29 tui 门测/5 bench 方向/42 plans/17+58 superpowers/D30 空号/8M+1未跟踪）；`scripts/run-tui-shards.sh` 落盘，29/29 PASS；9 档案声明 |
| K1 卫生 | 已落地（提交/删分支待作者） | `binary/` 已删；CI FPC `3.3.1` 前缀断言；分支清单已出，去向枚举待作者确认后执行 |
| K2 文档 | 已落地 | runtime README、Phase 表、overview §4、glossary D30 注销、`design/README.md`、K0c 备注 |
| K2c/P1 口径 | 已落地（核验既有） | `docs/tui/PERFORMANCE.md` §4 口径边界 K4.3 已有（等价路径同机对比 + 全链路列后继），本回合核验无需改字 |
| K3 MCP | 已落地 | init 状态机 + 命名 + 退避 + OAuth 纯状态机 + diff + icon 配额 8/64KB/512KB + disabled 持久化往返 + McpListPrompts 真源；门测 test-tools +4 / test-version +1（见附录 H） |
| K4 沙箱审批 | 已落地 | deny 命中 + restrict_network + consent 三与门 + hook 写拒锁定 + TUI 三薄视图（permission/plan/question）+ extends/SSRF 字面量门；内核强制面为 core 反哺后继（K0b），仓内 fail-closed 纯面已全绿 |
| K5 签名配置 | 已落地 | SigRequirements/Gate/Verify（Ed25519 现货复用）+ semver/overrides + 坏层跳过 + 原子写 + rollback floor + deep-merge 语义；门测 test-config +8 |
| K6 会话契约 | 已落地 | Phase 冻结 + ack 双模/Barrier/FlushAndAck + owner-only + fork admitted + presence 薄别名；S1 压力 1000×4 HeapTrc 零泄漏；门测 test-session +12 |
| K7 FTS/压缩 | 已落地 | ASCII tokenizer + BM25-lite + rebuild/cap/use-index + 两遍 policy/select/assemble；真源不动；门测同 K6 +12 内 |
| K8 工具契约 | 已落地 | 新叶 code888.tools.k8（错误四元组 + 流三构造器 + 扩展注册 + caps + 计费四分 + behavior 硬错 + 搜索后端可换 + MCP 非空）；CONTRACT §14 + 迁移表 §14.1；门测 test_k8 4 项（Makefile 已接线） |
| K9 协调器 | 已落地 | 新单元 code888.runtime.coord（admission/状态机/deadline/配额 + 纯决议 override>role>persona>parent + 取消矩阵 + 后台化文本）；决议零 session/server 依赖；门测 test_coord 4 项（Makefile 已接线） |
| K10 采样 | 已落地 | 分层裁决（含 compression=defer/prewarm=adopt）+ 重试顶 + 确定性抖动 + doom 隔离 + 服务端信号透传；D3 第 4 mapper 测试替身；门测 test_mapper_extend 3 项（Makefile 已接线） |
| K11 workflow | 已落地 | 拒脚本 DSL 裁决书（借 journal/host/parallel/pause/validate/guards，拒 Rhai/Pascal 子集）+ runtime.workflow 引擎（默认关）+ journal 落轨 + jobs 薄接线（D32）；门测 test_workflow 9 项（Makefile 已有） |
| K12 搜索抓取 | 已落地 | 域控原子归一 + DNS 双门（字面量快拒 + 解析后验）+ TTL 缓存（仅完整内联，截断永不缓存）+ 溢出产物分流；无真网 CI；门测 test-tools +4（K12/K13） |
| K13 图像 | 已落地 | 五级门单源化（阈值走 version）+ allow-list 文 + fixtures 5 件（真 PNG/截断/非图/拒格式/大头）；门测 test-tools +2 |
| K14 主题量化 | 已落地 | 256/16 量化链 + 极性覆写 + OSC11/12 自适应 + rollout 门控（默认关零视觉变更）+ cursor 谁画谁清；ThemeValidate 吞吐保持；门测 theme +4 / terminal +1 |
| K15 PTY | 已落地 | tmux 复用裁决 + 12 场景 YAML（覆盖既有脚本 + stall/teardown/reader 三证据）+ run-pty-scenes.sh（9 跑 PASS + 3 SKIP）+ test_loop +3；空闲门禁保持 |
| K16a view 收敛 | 已落地 | 20 行裁决全 keep（`docs/tui/view-ruling.md`）+ 收敛标准书面；旧 view 门面保持删除 |
| K16b 大文件拆分 | 已落地 | 六簇前置清单 + 本回合外提（phase/coord/workflow/k8/三视图；见 `docs/k16b-splits.md`）；daemon/agent 续拆书面 defer（强拆风险 > 收益，需 PTY 先立） |
| K16c 垫片/guard | 已落地 | TRuntime31/ws-wo19 已删 + REMOVAL_IN t18b 全 concretize（assemble 胖桥 + session 守卫别名）+ guard 三门（retired/K16c/fat-bridge-confined）全绿 |
| K17 可观测 | 已落地 | DiagSnapshot 七面（含 hooks/turn/session）+ TDiagNotificationKind 五值 + Send 五面锁步 + 覆盖表（`docs/server/diag-coverage.md`）；门测 TestK17NotificationTyped |
| K18 分发 | 已落地 | 裁决表 17+4（`docs/k18-ruling.md`，adopt 最小 KEEP 现状，defer 进 K18-x）+ NOTICE 进 tarball + dev/dist flags 分离注释 |
| K19 总验收 | 已落地 | 终轮 fresh 全量见附录 H 末 + {SCRATCH}：gates.log（轻门三件套 0 失败）/ tests.log（63 套件 2107/0/0）/ bench.log（全 PASS）/ test-full.log（63 套件 2107/0/0 + idle 0.000% + server e2e）/ launch.log（0.1.0 phase6）/ todo-scan.log（零完成型标记） |

## 附录 D 本回合门禁证据（2026-09-29）

- `make test`（pin 对应 core）：59 套件，2028 passed / 0 failed / 0 skipped；`gen-test-count: PASS`；`docs: all relative links OK`；
  `check-core-pin: PASS`；`check-core-negatives: PASS`；`make check-modules` / `check-duplication` 全绿。
- `make bench-check`：全断言通过（含 ThemeValidate 307µs ≤ 1480µs）。
- `make test-full`：绿（含 idle cpu 0.000% + server e2e 全绿）。
- 二进制：`code888 0.1.0 (phase6)`；`help` 列出全部 shipped 命令。
- 新增门测：hooks 3 项（enum/TC-DOMAIN-006/wire）+ tools 3 项（init/命名/退避）+ version 1 项（pin），731 行证据见 scratch（`gates.log`/`tests.log`/`launch.log`/`bench.log`）。
- 工作区：40 文件改动未提交（8 项既有 + 本回合），待作者评审提交；分支清理待作者确认。

## 附录 E 第二回合增补（2026-09-29 goal 回合 2）

- K3 部分落地：`tools.mcp` 新增 init 状态机（NotStarted→Starting→Finished→Complete + handshake 集合 + generation 认领）、
  `McpToolName`/`McpSplitToolName`（`server__tool`，歧义拒绝）、`McpNoteUnreachable`/`McpCoolingDown`
  （60s cooldown / 600s lease，时刻注入，阈值走 version 单源 + pin 门测）；门测 3 项全绿（`test-tools` 205/205）。
  后继：OAuth/diff 保活/icon 配额（需传输面）。
- K18c 部分落地：`THIRD-PARTY-NOTICES` 已落盘（core pin + FPC + 对照仓三节）。
- K16c 部分落地：7 单元迁 `workspace.core`（src 零 `code888.workspace,` 残留）+ 9 文件头注释；`deprecated` 删版号待执行。
- 门禁（pin 对应 core）：`make test` 59 套件 2032 passed / 0 failed；`bench-check` 全绿；`test-full` 前序绿；
  本回合一次 provider 线程测试偶发崩溃（core 内 `platform_thread_create`），隔离重跑 182/182 绿、全量重跑绿，记录为环境抖动，
  非本回合 diff 路径（diff 未碰 provider/线程）。

## 附录 F 第三回合增补（2026-09-29 goal 回合 3）

- K6 部分落地（事件相位冻结）：新单元 `src/code888.session.phase.pas`（`TSessionEventPhase` 10 值序冻结 +
  `SessionEventPhaseToStr`/`TryStrToSessionEventPhase` + `ClassifySessionEventPhase` 全 23 `EK_*` 映射，未登记显式 unknown）；
  `docs/session/CONTRACT.md` §6.6 冻结节；门测 4 项全绿（`test-session` 110/110）。K8/K17 消费以本单元为准，不自建第二套分类。
- 核查未动手项（诚实记录，非遗漏）：permission `Reason` 决策串已存在（K4 理由面已有）；config 分层委托 core.config，
  坏层隔离需 core 侧改动（K0b）；retry 策略调用方显式传值且默认 2（硬顶 15 会静默改写显式配置，不取，K10 待采样层设计）。

## 附录 G 第四回合增补（2026-09-29 goal 回合 4：skeptic 返工）

- K16c 完全落地：`TRuntime` 31 deprecated 转发声明 + 实现体全部删除（实现体经 `Assembly` 端口直连，无行为残留；
  调用方审计确认全仓零直调后删除）；`workspace` 门面 ws*/wo* 19 别名常量全部删除（`am*/rec*/tl*/rk*/wek*` 薄转发保留）；
  全部调用方（src 7 单元 + tests 3 文件）迁 `core` 直用/限定引用；`check-modules.sh` 新增 K16c 双门
  （TRuntime 旧直调 `Rt.SetX(` 形 + ws/wo 裸标识，注释行/合法端口实现除外），`check-modules: K16c retired shims gone` 绿。
- K4 部分落地（extends + SSRF 字面量门）：`TSandboxExtends` + `SandboxExtendsForPermission`
  （基线纯映射单源 + 缺省跟 Base 策略 + 显式开关双向覆盖）；`NetHostIsLiteralIntranet`
  （v4 私有/环回/链路本地/未指定/组播/保留/CGNAT + v6 环回/未指定/链路本地/唯一本地/组播/文档，
  经 core net.base 单源字面量判定；DNS 名 False 走域控；TUI 三视图与内核强制仍后继）。
- K12 部分落地（字面量快拒）：见 K4 SSRF 门；DNS 解析后验仍后继（需传输面）。
- K13 部分落地（五级门校验链）：`ImageInspectBytes`（嗅探→allow-list→头探→16MP 炸弹上限→转码收敛，
  经 core image.dispatch 单源，像素零触碰；最小 PNG fixture + 截断/GIF 门测）。
- 门测：permission 115/115（含 extends + SSRF 24 断言）、tools 206/206（含 inspect gates）。
- 门禁（pin 对应 core，终树 свежий capture）：`make test-full` 2039/0/0 全绿（含 idle 0.000% + server e2e）；
  终树一次 provider live 线程测试偶发崩溃（core 内，diff 路径外），隔离 182/182 + 全量重跑绿。

## 附录 H 第五回合增补（2026-09-29 goal 终轮：全 §5 行实施）

- K3 完全落地：OAuth 纯状态机（Idle/AuthPending/TokenPending/Ready/Failed + 六事件 + per-server 注册表，未知 server 即 False，McpClear 联清；auth-URL/HTTP 书面为传输后继）+
  `McpDiffConfigs`（同名比 command/url，畸形/无名/重复即 False）+ `McpCheckIconQuota`（8/64KB/512KB，version 单源）+
  disabled 注册表 + 编解码往返（core.json，失败导入保注册表）+ `McpListPrompts` 真源（commands 已直读，零改动）；门测 +4（test-tools 210/210）、pin +1（test-version 15/15）。
- K6/K7/S1 完全落地：`TAckMode` + `AckNeedsSync/BarrierNeedsSync/AckQuery` + `TSession.FlushAndAck`（复用 FlushPersist）+
  `IsOwnerOnlyMode`（$03F 掩码，修过 $077-hex 缺陷）+ `IsForkAdmittedKind`（23 EK_*）+ presence 薄别名 +
  FTS（ASCII fallback + BM25-lite + rebuild/cap/use-index）+ 两遍（policy/select/assemble）+
  S1 压力（CODE888_SESS_STRESS_N 可调，缺省 1000×4，HeapTrc -gh 零泄漏）；门测 +12（test-session 122/122）。
- K4/K5/K12/K13 完全落地：见附录 H 表格行；门测 permission 119/119、config 32/32、tools 216/216、三视图隔离 3/3。
  诚实边界：tui test_session 全量在漂移 core 下缺 `ClearSelection`（diff 外既有缺口，pin 基线含该面）；K13 L4 纵深（core 全格式头探同 16MP 先拦，`iivTooLarge` 经现探针不可达，保留纯谓词 + 阈值等式门测）。
- K8/K9/K10/D3 完全落地：`code888.tools.k8` + `code888.runtime.coord` + sampling K10 块 + test_k8/test_coord/test_mapper_extend
  （Makefile 已接线进 test-tools/test-runtime/test-provider）；TToolContext 零改（只增）；run_agent D32 保持。
- K11/K14/K15 完全落地：workflow-script-ruling（拒脚本 DSL）+ workflow 引擎（默认关）+ jobs 薄接线 +
  主题量化链（门控关零变更）+ PTY tmux 复用 + 12 场景 + run-pty-scenes.sh；门测 workflow 9/9、theme 82/82、terminal 3/3、loop 47/47。
- K16a/b/c + K17 + K18 完全落地：view-ruling 20 行 + k16b-splits + REMOVAL_IN t18b + fat-bridge-confined guard +
  TDiagNotificationKind 五值锁步 + diag-coverage 表 + k18-ruling 17+4 + NOTICE 进包 + dev/dist 注释。
- 门禁：见附录 I（K19 终轮 fresh capture）。
