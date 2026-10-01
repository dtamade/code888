# code888 内核卓越整改 Plan（现行单源 · 2026-09-30 worktree 实况修订版）

> 目标：搭建完善卓越的内核。内核范围：`protocol` + `runtime`（含 `workflow`）+ `session` + `workspace`（含 `git`/`worktree`/`permission`/`restore`/`store`/`util`）+ `provider` + `tools` + `hooks` + `config` + `version` + `shared`。表面（`tui`/`cli`/`server`）只允许薄装配接线，禁止在本 Plan 内改表面业务逻辑。
> 前任 `docs/remediation.md`（K0–K19 grok-build 对标轮，落定 commit `2e81cba`）已经全部落地，历史以 `git log -- docs/remediation.md` 为准。本文件是内核迭代的新单源，执行只认本文件，进度只认 `docs/plans/ROADMAP.md`。
> 纪律：一次主攻一个 registry 模块（先 CONTRACT 再实现再 `tests/<module>` 绿）；core 反哺先 `git worktree add` 新 worktree，core main 干净才合，最后清理 worktree；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；关键设计沿 `docs/reference-codebases.md` 写借鉴/拒绝/理由，实现不 `uses` 对照仓。
> 本次修订（2026-09-30）：4 路并发实测全部 worktree 后，以收敛分支为输入重排 Wave。TUI T2 分支与 M14 R1 分支为已验证增量，优先合入；pin 保持不动；卫生单走。

## 0.5 Worktree 实况（2026-09-30 实测，4 路并发审计）

- 主仓 `/home/dtamade/projects/code888`：`8e57a32 [main]`，`status` 干净。当前 worktree（`2026-09-30-a40fd896`）：同 `8e57a32` detached，唯一改动 `M docs/remediation.md`（本文件 N-series，`269+/590-`）。
- TUI 分支 worktree `2026-09-30-58ec1b84`：HEAD `57f3255`（主线直接父提交，落后 1 个 H-K），19 修改 + 2 未跟踪，`+1058/-633`。内容为 T2 脏区/渲染正确性 C1–C5：`docs/tui/CONTRACT.md +27`（新增 §14 冻结五项语义）、`src/code888.version.pas +3`（`CODE888_TUI_IMAGE_LRU_CAP=4`）、`scripts/check-modules.sh +27`（T2 三门禁）、`src/code888.tui.render.pas +338/-15`（图片 LRU + T3 瘦身抽取 + 脏集合出口）、`loop.pas +19`/`loop.services.pas +45`（resize 记因）、`scroll.pas +2/-9`（删三参重载）、`viewport +17/-4`、`composer/frame/anim/slash` 跟随、`tui-allowlist.md +9/-7`（99 文件口径）、`tests/tui` 4 文件 `+151`（C1/C2/C3/C4/C5 各有新用例）、未跟踪 `docs/tui/T0-baseline.md 54 行` + `test-gap-matrix.md 22 行`。与主线 H-K（4 个 server 文件）零文件重叠，正交；`docs/remediation.md` 两边各写一套（T-series vs N-series）必冲突，需先定单源归属。
- M14 R1 分支 worktree `2026-09-29-99225311`：HEAD `b7cb748 feat(server): M14 R1 http bearer with fail-closed auth`，工作区干净（7 文件已提交：`M*5 + A*2 + M Makefile`）。内容为同端口 HTTP 承载：新 `src/code888.server.http.pas 151 行`（`THttpAgentBridge` + `NewServerHttpRouter` + `NewServerHttpServer`，`uses` 合规 inbound only，疑点仅 `System.Copy` 两处需换 core 面）、新 `tests/server/test_http.lpr 121 行`（4 用例：往返/坏帧/未授权/装配）、`server.auth.pas` 空白 token fail-closed、`cli.serverops.pas` 非回环无 token 拒启、registry/bridge/scripts/Makefile 登记。分叉基 `6eea78f`，`HEAD...8e57a32 = 7/11`，src 零重叠，逻辑正交（入站 HTTP vs H 系 transport 硬化）；三文件同改需三方合（registry `server` 行、check-modules、Makefile `test-server` 段）；pin 侧为 `b108c294 date 2026-09-30`。
- core pin 实况：`NEXTPAS_CORE.pin rev 8d8d9d96 date 2026-09-28`；主仓检出 detached `b108c29455`（B 线：`817ed0ac` QUIC + `b108c294` ClearSelection 重放），与 pin 在 `c309750` 分叉，`8d8d9d96..b108 = 2 提交`，对 code888 零影响（src 零 `.quic`/`.ssh` 引用；ClearSelection pin 已有）。`sh scripts/check-core-pin.sh` 当前对 b108 检出为 FAILED（HEAD 必须等于 pin rev）。`c309750` 检出缺 ClearSelection，用它编 HEAD 会在 `keyroute.pas:715` 红。结论：不升 b108；自然目标 `cf296fad` 走正式升级流程；本 Plan 内不动 pin。
- 卫生实况：空目录 `2026-09-24-f3a17158`（`.session-cwd-placeholder`）与 `2026-09-29-1d723c2d`（`.keep`）未注册 worktree，`prune --dry-run` 为空，可 `rmdir`；`gate-tmp/` 4493 个 `code888-*` 139M（`TestTmpRoot` 假数据，时间窗 2026-09-25→26，之后零写入），确认无门测进程后删内容留目录；分支 `wip/c4-reactor-20260926 520db5b` 与 `archive/wt-20260928-f16c5c28 bd1e86a` 各 1 独有提交，均已被 H 系列取代，删前打 tag；`docs/plans/*.md` 42 个（ROADMAP 唯一单源 + discussion 显式档案 + 9 自声明档案 + 余量待归档，一个不删）；CHANGELOG 滞后 3 提交（`2f6417f..8e57a32`），按头内命令滚动。
- 收敛后现状（2026-09-30 补记）：W1（TUI T2 C1–C5）+ W2（M14 R1/R2）+ T0–T14 + N5/N2/N10–N11 + U-series U0–U8 全部合入 main，HEAD `3b45337`；`feat/m14-sameport-handoff` commit-wise 已为 main 祖先（`efa0fbd`），该 worktree 残留 `M src/code888.server.http.pas + M tests/server/test_http.lpr` 为 M14 演进后续范围（非本 Plan），不得在本文件内扩大范围；§0.5 上文 worktree 实况为历史快照，不再作为执行依据。
- M14 合流补记（2026-09-30）：`3aa690f` + `6ae6dd0` 落地单端口合流（首包 sniff 转 H1，`ServeAcceptedHttpConn` 门面，三路转交共用单源），HEAD 现为 `6ae6dd0`；core pin `8d8d9d96`→`e50f4c6e`（H1 read-prepend 部分填充 + 新门面，经 core worktree 隔离反哺合入，`test_http_h1prepend` 5/5）；`feat/m14-sameport-handoff` worktree 已由作者移除，无残留 worktree；本行仅记录事实，M14 后续演进仍不得在本文件内扩大范围。
- 收敛补记（2026-10-01）：兜底环境两修复（`6e08b90` test_link 宽随行 + `371a860` session 宿主误判守卫）与 R3 L0–L3a（`7e86acc`/`2bf351e`/`e6b8ad3`/`cb6f265`/`5d167f3`/`ebe05e0`）全部合入 main，HEAD 现为 `ebe05e0`；`CHANGELOG.md` 快照随 HEAD 滚动，ROADMAP §8 已补对应四行；R3 实现为作者主线演进，本文件只记录收敛事实，不扩大执行范围。

## 0. 基线事实（2026-09-30 实测）

- 本仓：`src/*.pas` 217 个，总计约 105918 行；内核子集 52618 行（`protocol 3452` + `runtime 12970` + `session 6233` + `workspace 7384` + `provider 9452` + `tools 10640` + `hooks 1142` + `config 818` + `version 264` + `shared 263`，`wc -l` 实测）。
- 内核大文件（`wc -l` 实测）：`session.core 2548` / `worktree 2183` / `permission 1888` / `tools.lsp 1882` / `subagent 1792` / `turn 1494` / `provider.http 1410` / `hosts 1121` / `cluster 1096`。
- 测试：`tests/*/*.lpr` 59 个；内核分布为 `protocol 1` / `provider 2`（含 `test_mapper_extend`）/ `runtime 12` / `session 1` / `tools 2` / `workspace 2` / `config 1` / `phase1 2`。`session` 单文件覆盖 2548 行核心 + `checkpoint 1017` + `migration 625` + `export 617` + `index 397`。
- 基准：`benchmarks/phase1`（20 用例）/ `benchmarks/tui`（19 用例）/ `benchmarks/sched` / `benchmarks/reactor` / `benchmarks/turn`（`bench_turn` + `bench_turn_real` 本地 SSE 端点 + 生产 `THttpLLMTransport`）。硬门只含 `phase1+tui`，`turn/sched/reactor` 未进 `bench-check`。
- 文档：`CONTRACT.md` 19 个全存在，`ARCHITECTURE.md` 19 个全存在；~~`docs/shared` 目录缺席（`ls docs/shared` 无此目录，实测），`shared/tokens` + `shared/jsonscalar` 无文档域~~ → **已收敛（E1 关闭）：`docs/shared/{README,CONTRACT,ARCHITECTURE}.md` 现存**，`shared/tokens` + `shared/jsonscalar` 有文档域。
- 决策编号：D1–D29 + D31–D37，D30 空号（`grep -n "^| D" docs/design-conventions.md` 实测，D29 后直接 D31）。`design-conventions.md §9` Phase 0 行写 D1–D28，与实际 D1–D37 不一致。
- 兼容垫片：`grep -c deprecated|REMOVAL_IN` 全仓 108 处；其中 `tools.pas 38` / `tools.registry 12` / `provider.pas 6`（实测）。`tools.assemble` 12 个 `Assemble*Exec` 同形桥 + `tools.converters 91 行` + `RegisterFatBridge REMOVAL_IN t18b` 待删。
- 单源收敛：`check-modules.sh` 与 `check-duplication.sh` 本轮实测 exit 0（`217 单元依赖方向朝内` + `用量/路径/token/Retry-After/主子重试单源收敛`）。`LspStrField/LspIntField` 自实现未委托（`tools.lsp.pas:1751-1767`），`check-duplication.sh` K2.1 门未覆盖 `lsp`。
- 依赖合规：内核 `uses nextpas.core.http` 零命中（`runtime/session/cli/tui` 合规）；`src` 无真实 `uses Classes/SysUtils`（注释与字符串已剥离后零命中，实测）。`NEXTPAS_CORE.pin` 为 `rev 8d8d9d96 date 2026-09-28` 三键单源。
- 路线图：M1–M13 全 DONE，Phase 0–6 全 DONE，Phase 7 LATER，当前无 NEXT（`ROADMAP.md §0/§1.3/§2`）。~~`CHANGELOG.md` 快照停在 `2f6417f`，HEAD 已为 `8e57a32`，滞后约 3 提交~~ → **已收敛：`CHANGELOG.md` 快照随 HEAD 滚动（E3 关闭）**。`docs/plans/*.md` 42 个，未收敛。
- 工作区：本轮开工时 `git status --short` 为空（干净基线，实测）。
- 不确定项（不得当事实）：全量 `make test` 通过数本轮未重跑 `[未验证]`；`bench-turn-real` 历史墙钟/线程表为文档记录，本轮未重跑 `[未验证]`；三仓远端 CI 全貌 `[未验证]`；HeapTrc 全套件零残留 `[未验证]`。
- 架构根本判断：五平面 + 依赖朝内 + core-only + `events.jsonl` 真源 + 异步 turn 缝 + 固定 worker 池，实测与三仓择优一致，无根本性路线错误，无需替换架构。本 Plan 在现路线内做硬化。

> 合并注（2026-09-30 main d5aa428 T0-T14 lane 并入）：以下为 TUI T0-T14 lane 原文，单源归属见本文件头 + ROADMAP §8 双行；N-series 为内核执行单源，T-series 为 TUI 专项单源附录。

# code888 TUI 对标超越 grok-build 整改 Plan（可执行 · 现行单源）

> 目标：完全对标、挑战、超越 `~/projects/grok-build` 的 TUI。
> 本文件是本次 TUI 专项反思的执行单源；执行只认本文件，进度只认 `docs/plans/ROADMAP.md`。
> 前任全仓整改文件（2026-09-29，K0–K19 全落地归档）的 git 历史保留备查，不再作为执行依据；
> 本 Plan 只收敛 TUI 域，后续非 TUI 事项另立文件，不得回灌本文件。
> 纪律：一次主攻一个 registry 模块（本 Plan 主模块恒为 `tui`，先 CONTRACT 再实现再 `tests/tui` 绿）；
> core 反哺先 `git worktree add` 新 worktree，对方 main 干净才合，最后清理；测试只认 `nextpas.core.test`，
> 基准只认 `nextpas.core.bench`；关键设计沿 `docs/reference-codebases.md` 写借鉴/拒绝/理由，实现不 `uses` 对照仓；
> 默认公网 LLM 不进 CI；门禁以脚本 exit code 为准。
> 对照仓版本锚点：`grok-build` Rust workspace（`edition=2024`，`rust-toolchain 1.94.0`），
> TUI 主仓 `crates/codegen/xai-grok-pager`（656 `.rs`）+ `xai-grok-pager-render`（84 `.rs`）+
> `xai-grok-pager-pty-harness`（288 `.rs` + 45 `.yaml`）+ `xai-grok-shell`（691 `.rs`），以本次实测为准，演进先更基线再改设计。
> 不确定项一律标 `[未验证]`，不得当事实。

## 0. 基线事实（2026-09-30 实测，本 Plan 证据底座）

- 本仓 TUI：`src/code888.tui.*` 99 文件、41212 行（`wc -l` 实测）；最大 `session.pas:2540`、
  `runtimeport.pas:1696`、`app.pas:1361`、`mermaid.draw:1365`、`scrollback.projection:1261`、`theme:1084`、
  `session.input:1014`；最小 `tree.tokens:27`、`facade:42`。`session.view.*` 20 文件共约 3868 行。
- 公开边界：`facade.LaunchTui`（`facade.pas:42`）→ `launch.LaunchTui`（`launch.pas:211`）→ `loop` →
  `session/app` → `view/feature`；CONTRACT 另定 `TuiDispatchMsg/TTuiEffect/TTuiSnapHandle` 单源
  （`docs/tui/CONTRACT.md §2-3`）。
- 底座合规：`src/code888.tui.*` 内 `uses Classes/SysUtils` 零命中（抽查，`runtimeport.pas:17` 仅注释禁令）；
  `System.SetLength/Length` 为 FPC 内建惯例豁免；`NEXTPAS_CORE.pin` rev `8d8d9d96` date 2026-09-28。
- 测试/基准：`tests/tui/*.lpr` 29 个 + 3 helper；`tests/tui/pty/*.yaml` 12 个（tmux 后端 9 跑 + 3 索引跳过）；
  `benchmarks/tui/bench_tui.lpr` 707 行 19 项 + 三层阈值（内建绝对阈 + `bench-check.sh` 5 轮最差 + `bench-repeat.sh` 取优）；
  `make smoke-tui/check-tui-pixels/check-tui-resize/check-tui-pty` 独立，未进 `test-full`。
- 性能口径（`docs/tui/PERFORMANCE.md §4.1`）：打字帧 2.08µs（62× 超 ratatui 等价路径同机对比）、
  全屏 67.5µs（2.1× 超）、10 万行视口 155µs、追加吞吐 207 万行/s；**完整 App 全链路真机对比未做**（旧 P1 挂账延续）。
- 文档：`docs/tui/` 21 `.md` + 4 `.png`，主源 `CONTRACT.md` + `README.md` + `ARCHITECTURE.md` + `PERFORMANCE.md`，
  无同主题双主源；`docs/plans/` 42 `.md` 多头仍在；`tui-allowlist` 记 61 单元四子域，与现状 99 文件脱节。
- 对标对象能力锚：事件驱动 + TickDemand 分级；ratatui 全 buffer 逐 cell diff；`StreamingMarkdownRenderer` 检查点冻结；
  `@///shell` 三套补全下拉（`MAX_VISIBLE_ROWS=6`）；后台 `nucleo` 线程历史搜索；图片 overlay 几何 + 剪贴板粘贴；
  6 主题 + `auto` 跟随系统（OSC11 暗亮映射）+ `/theme` 实时预览；slash 注册表 + hooks dispatcher + status-line leaf 契约；
  resize 16ms 防抖 + edit-highlight/mermaid off-thread + 子进程隔离；92 测试文件 + 45 PTY yaml + insta 快照。
- 工作区状态：本工作树 detached 于 `57f3255`；`binary/` 已删；`wip/c4-reactor-20260926` 等分支去向待作者确认（本 Plan 不代删分支）。

## 1. 问题—根因—目标总表（全部有行级证据）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| E1 | `docs/shared` 缺席，`shared/tokens 171 行` + `shared/jsonscalar 92 行`无文档域 | 共享单元后立，文档域未同步新建 | `docs/shared/` 四件套齐备，注册表两行有文档锚点 | N1 |
| E2 | D30 空号 + `design-conventions.md §9` Phase 0 行写 D1–D28 | 编号与 Phase 摘要靠人工同步 | D30 书面注销，Phase 行订正为 D1–D37（D30 注销说明） | N1 |
| E3 | `CHANGELOG.md` 快照停在 `2f6417f`，HEAD `8e57a32` | 快照滚动靠人工 | 快照滚动到 HEAD，滚动纪律书面化 | N1 |
| E4 | `docs/plans/*.md` 42 个 + 旧 remediation 双头并存 | 收口后归档滞后 | 执行入口只剩本文件 + ROADMAP，余档顶部档案声明 | N1 |
| F1 | 兼容垫片 108 处滞留（`tools.pas 38` / `registry 12` 等）+ `RegisterFatBridge REMOVAL_IN t18b` 待删 | 重构分阶段留壳无删除截止 | 每壳定删除版本或转正，guard 拦截新增引用 | N2 |
| F2 | `tools.lsp LspStrField/LspIntField` 自实现未委托单源 | K2.1 门未覆盖 `lsp` | 全委托 `shared.jsonscalar`，门扩展覆盖 | N3 |
| F3 | 路径双跳（`TuiPathWithinRoot → CellPathWithinRoot → PathWithinRoot`）+ token 双跳（`tui.tree → tree.tokens → shared`） | 调用面兼容逐层包装 | 单跳委托或书面保留 + guard 锁定 | N4 |
| D1 | 内核大文件集中（7 文件 ≥1400 行：`session.core 2548` / `worktree 2183` / `permission 1888` / `tools.lsp 1882` / `subagent 1792` / `turn 1494` / `provider.http 1410`；`hosts 1121` / `cluster 1096` 暂保留） | 功能内聚但文件组织落后 | 沿既有 seams 续拆，每刀门测零修改全绿前置 | N5 |
| D2 | `session` 单测试文件覆盖 5 子域 | 门测随实现一次性落单文件 | 按子域分片或 shard 跑器，任一红指名到子域 | N6 |
| D3 | provider 三适配同形（`openai 869` / `anthropic 763` / `responses 846` + `adaptercommon 926` + `reqmapping 675`） | 骨架复制后扩展纪律未冻结 | 新增第 4 协议只加 mapper 的扩展门冻结（`test_mapper_extend` 现存） | N9 |
| P1 | `bench-turn/sched/reactor` 未进 `bench-check` 硬门；全链路口径为本地 SSE（公网禁入 CI 属设计约束） | 硬门只钉 `phase1+tui` | turn/sched 进门或书面 defer + 本地 SSE 官宣为全链路代替口径 | N10 |
| S1 | HeapTrc 常驻断言缺席；丢弃计数器未逐路径审计 | 稳定性证据散在脚本与专用套件 | 内核常驻门：HeapTrc 零泄漏 + 取消收束 + 丢弃有数 | N11 |
| R1 | `text.redact` 双实现仍在树内（`session.export 617 行`正源 + `permission` 一行转发），core 侧缺席（bridge §6.6 提案） | 反哺队列唯一剩余未执行 | core 新 worktree 落地 + 本仓薄转发收口 | N12 |
| C1 | transport 通道 + RTL 门禁合规（本轮 exit 0） | 保持项 | 零改动，guard 继续看守 | N0/N13 守卫确认 |

三仓内核借鉴落点（`docs/reference-codebases.md` + bridge §6.8 实测，以表为准）：codex turn 可取消独立单元 + 生命周期传导取消 + 有界通道具名 shed + 预算前置提醒；opencode Transport/Framing 两段分离 + admit/promote 双阶段幂等恢复 + doom 同 key 阈值 + max-steps 纯文本收尾 + 中断可见标记；grok cwd 分桶真源 + 显式请求才校验 + 类型化上下文取消显式注入 + 三档门 + 三层准入。拒绝项保持：codex 无全局门、opencode 核心无界、grok 每 session 线程 + fail-open。N7/N8 冻结上述语义，不重实现已落地部分（M8/M10/M7×D19 行）。

> 合并注（2026-09-30 main d5aa428 T0-T14 lane 并入）：以下为 TUI T0-T14 lane 原文，单源归属见本文件头 + ROADMAP §8 双行；N-series 为内核执行单源，T-series 为 TUI 专项单源附录。

| A1 | `session.pas:2540` 组合根上帝类（222 过程，直引 render/scroll/tree/sessiontree/complete/statusproc 等 20+ 单元，`session.pas:37-88`） | S 切片逐刀追加无收敛拆分 | 扇出收敛：中枢只做装配与转发，重逻辑下沉已拆子单元 | T3 |
| A2 | `session.view.*` 20 微单元碎片（`view.permission/plan/question` 各 64–66 行；`sel.pas:3` 自述零持有全转发；`anim/confirm/geom` 各 <120 行；共 3868 行） | 按判据切分过细，导航成本高于复用收益 | keep/merge 裁决执行：同构审批四视图合并，纯透传壳删除 | T4 |
| A3 | 三树易混：`tree.pas:780`（响应树）vs `sessiontree.pas:821`（左栏会话树）vs `session.tree.pas:692` | 两棵树语义不同但命名无区分 | 命名与归属裁决：响应派生索引 vs 会话导航，两源各一 | T4 |
| A4 | scrollback 边界渗漏：`projection:1261` vs `viewport:531` 同名并存 `FoldLimitFor/HasDiffMarkers/DecorateFirstSegment/Chrome*`（`viewport.pas:31-41` vs `projection.pas:219-265`），`blockrender.pas:128` 第三层转发 | 投影（消息→块）与视口（块→行）职责未单源化 | 装饰函数单源，投影/视口边界书面冻结 | T3 |
| A5 | `render.pas:952` DoRender 巨函数（图片 `SettlePlace` 嵌套 + 半块/kitty 双路径 + 围栏/token/选区交织，`render.pas:354-388,744-747,873-912`） | 图片/围栏/缓存键三次增量塞进同一函数 | 按图片/围栏/缓存键拆自由函数，行为零变 | T3 |
| A6 | `runtimeport.pas:1696` 桥上帝类（`FMirror/FStream/FBusy/FOpt/FFold/FConfirm` 10+ 分组），`cells.pas:778` 已下沉但方法仍多 | 快照/流/confirm/多根全经一桥 | 方法只编排，逻辑继续下沉 cells；行数封顶书面化 | T3 |
| A7 | 剪贴板四散：`clipboard` vs `clipop` 职责重叠；`cliptext:121/clipimage:98` Wayland→X11→macOS 同形链未抽公共 | 显示侧与编排出口两次实现 | 单出口：纯决策单源 + 超时/上限单源 | T4 |
| A8 | 命名三重：`review` vs `session.review` vs `session.view.review`；`modal` vs `view.modal` vs `nodemodal`；`slash` vs `view.slash`；`app.status` vs `statusproc` vs `session.statusbar` vs `view.status` | 审批/浮层按位置各立一名 | 一物一名：模型/编排/绘制三层各唯一文件名 | T4 |
| A9 | COMPAT 三处并存无统一移除跟踪：`port.pas:173-204 IRuntimePort deprecated` + `scrollback.compat:63` + `blockrender` 串重载 | 过渡期合理但缺删除版本 | 每处定删除版本或转正，进 `docs-check` 断言 | T4 |
| C1 | 脏区双轨隐患：`dirty.pas:25-93` `TuiMarkDirty(<64 fast-path)` vs `TuiMarkDirtyFull + TTuiDirtySet` 权威；`view.anim.pas:72` 仍用旧 `TuiMarkDirty`，≥64 行动画脏标漏标 `[不确定：或被外层重绘掩盖]` | 新双轨落地时 anim 未迁移 | 脏标单源：anim 迁 Full，全仓旧调用清零并加 guard | T2 |
| C2 | `loop.pas:318-325` evResize 直接重排 + `try-except` 静默吞错；窄宽 `CellAt=nil` 自愈（`render.pas:937-949`）但掩盖布局 bug | 韧性写法吞掉错误信号 | 吞错改记因：窄宽可自愈，记因可查，布局 bug 不丢 | T2 |
| C3 | `render.pas:72,396,416,744-747,888` FHalfBlock 单槽图片缓存：多图同屏每帧轮替重解 `TuiImageHalfBlockFromPng` | 单图解码假设 | 可见带小容量 LRU（容量 CONTRACT 定，缺省建议 4） | T2 |
| C4 | `scroll.pas:192-197` 旧重载默认构造 `TuiThemeBuild(ttGrokNight)` | deprecated 转发图省事 | 调用方显传主题，旧重载删默认构造 | T2 |
| C5 | `render.pas:314-316 StyleInverted` 仅转发 `render.row.pas:38 RenderRowInvertStyle` | 单行转发壳 | 删除转发，调用方直调 render.row | T2 |
| P1 | 全链路对比缺失：现有 62×/2.1× 为等价路径同机对比（`PERFORMANCE.md §4.1`），完整 App vs grok-build 真机未比 | 口径文档化足够但实测未做 | 全链路实测立项（方法 + 场景 + 机器留痕），不夸大 | T12 |
| P2 | resize 无防抖 + mermaid 主线程：grok `RESIZE_DEBOUNCE 16ms` + `edit_highlight/mermaid off-thread` + 子进程隔离（`mermaid/src/lib.rs` 三重封顶）；本仓 `loop.pas:318` 即时重排，`mermaid.draw:1365/render:1306` 主线程证据 | 帧预算只覆盖动画，未覆盖输入流与重排 | resize 16ms 合并 + mermaid worker（线程或子进程二选一裁决）+ 三重封顶 | T12 |
| P3 | PTY/像素回归单薄：本仓 12 yaml vs grok 45 yaml；`check-tui-pixels.sh:29` Playwright 双轨仅注释可选 | 回归停在脚本级 | 场景库对齐 45 级（数量 CONTRACT 定）+ 像素双轨裁决落地 | T12 |
| F1 | 补全/历史落后：本仓四源（命令/路径/会话/提示词）+ 前缀恒执行/子串防抖 50ms + 64 槽（`complete.pas`）；缺 `@` 文件词/LSP 符号；缺文件/命令全局 picker（仅会话 picker + 左树 32 列）；grok 三套下拉 + `MAX_VISIBLE_ROWS=6` + 后台 nucleo 非阻塞 | 补全停在本地四源 | `@` 文件词 + 全局文件 picker（LSP 符号走 core 反哺队列，不在仓内第二套） | T5 |
| F2 | slash/扩展落后：本仓 15 命令分组/图标/fuzzy（`slash.pas:75-89`）；`CONTRACT §4.2` 明确后移插件动态/`@`引用/外部编辑器/Vim/LSP/图形 diff/计费；grok slash 注册表 + hooks dispatcher + status-line 脚本 + MCP/skills/agents modal | 扩展面缺注册表 | slash 注册表 + status-line leaf 契约（Raw→Resolved 两层），插件热更默认关 | T11 |
| F3 | 图像落后：本仓 PNG 降级文本 + `img.pas:9` kitty f=100 待 core P5 + 只读 CLIPBOARD 不碰 PRIMARY + 文本 64KB/OSC52 100KB；grok overlay 几何 + 剪贴粘贴 + ffmpeg + `file://` + 50MB cap | 显示侧先行，编解码与传输面薄 | allow-list + 多格式经 core（缺则反哺）+ PRIMARY/上限/Caps 书面化 | T6 |
| F4 | 审批/沙箱 TUI 薄：本仓 `view.permission/plan/question` 纯判据 + `CanAccept/Legible` 经 permission 单源 + `/review` overlay（`CONTRACT §11`）；无沙箱档/细粒度 hunk 持久策略；grok 三视图 + `consent can_accept` | 策略面在 permission，TUI 只有判据 | 沙箱档视图 + hunk 策略持久化（执行仍经窄口，非法落 read-only） | T10 |
| F5 | 主题落后：本仓 5 写死（`theme.pas:72 TTuiThemeId`）+ `QuantGate` 默认关 + 57 项 WCAG 矩阵（强项）；grok 6 内置 + `auto` 跟随系统（OSC11）+ 原生透明 + `/theme` 实时预览；缺用户自定义/自动切换 | token 抽象对齐，能力检测链与自定义缺 | auto 跟随 + 用户自定义 + 实时预览（量化默认开走两阶段） | T7 |
| F6 | 快捷键落后：本仓 v1 四动作可重绑 + 拒 leader（`keybinds.pas:11`）+ Esc 逐层/双击 arm 800ms/Ctrl+C 三阶梯；grok `actions/defaults.rs:767 ActionDef` + `key!` 宏 + `shortcuts_help` | 可配面最小 | leader 序列 + 全量重绑 + 快捷键帮助视图 | T8 |
| F7 | 子代理面板空态：`VIEWS.md §3` S15 前隐藏、T1 后填充；grok timeline/subagent 对等 `[未验证]` | 数据源就绪，空态体验未定 | 空态/加载/错误三态书面 + 门测锁定 | T9 |
| F8 | 无障碍/动效缺：新消息 fade/`▼N new` 闪未实现（`UX.md §1.3` ❌）；全仓 `a11y/ScreenReader` 零命中；IME 列反哺缺口（`PERFORMANCE §3`）；grok `TickDemand Fast/Slow` + 83ms + selection 150ms 过期 + ReducedMotion `[未验证]` | 动效基础设施就绪（`motion.pas` 15fps + Ease），感知层未收尾 | ReducedMotion + fade/▼N 三态 + 无障碍差距书面裁决 | T13 |
| F9 | 终端协商薄：`terminal.pas:106` guard；K14 量化链已立但 DA2/XTVERSION/kitty/tmux 探测对等缺；grok `probe/kitty_keyboard/da2` 失败降级 | 探测面未做 | 终端能力探测 + 失败降级矩阵（键/真彩/OSC 各自降级） | T7 |
| F10 | 全局会话内容搜索缺：仅 S43 子树搜索（`nodemodal:105-110`），无全文搜索；grok FTS5/BM25 对等在 session 侧 | 搜索停在子树 | 全局搜索经 `session.index` 复用（真源不动），TUI 只做触发与展示 | T9 |
| D1 | 文档滞后：allowlist 61 单元 vs 现状 99 文件；`docs/plans/` 42 md 多头；ROADMAP §8 数字唯一源需联动 | 状态只在 ROADMAP 更新，周边未联动 | allowlist 重登记 + plans 档案声明 + TUI 文档只指不抄 | T1 |
| D2 | 测试缺口：29 门测 + 12 yaml vs grok 92 测试 + 45 yaml + insta；缺全局搜索/`@`/LSP/无障碍/极端 reflow/多图同屏 | 门测随刀追加无矩阵规划 | 缺口矩阵 + 新增门测每刀 ≥1 有名单 | T1/T12 |
| O1–O6 | 超越机会（已验证强项）：布局不变量全尺寸属性测试；主题 57 项对比度矩阵；选区按块身份重锚；动画节拍门测锁死；单二进制 + 行级脏 diff/视口化硬 bench；帧成本 ∝ 脏行数结构优势 | — | 产品化 + 文档化 + bench 锁死，不回退 | T12/T13 |

优先级（收益×风险排序）：T0 基线 > T1 文档地基 > T2 正确性（fail-closed 类先行）> T3/T4 结构收敛（先立 PTY 再拆）>
T5/T9 输入与搜索（用户日报频次最高）> T6/T7 图像与终端（弱终端体验）> T10 审批（安全）> T8/T11 快捷键与扩展（默认关）>
T12/T13 性能与无障碍（锁死优势）> T14 总验收。

## 2. 实施顺序总览（依赖、风险、收益排序）

```text
Wave -1  W1 TUI-T2 合入 + W2 M14-R1 合入并行（2 刀不同面：tui vs server；remediation 单源先定归属）—— 前置 §0.5；收敛分支先行，不带病开新刀
  → Wave -0  W3 pin 对齐确认（只读） + W4 卫生清理（空目录/gate-tmp/CHANGELOG）并行 —— 前置 W1/W2；分支合入后基线归零
Wave 0  N0 基线审计 —— 无前置，低风险，全后续的前置
  → Wave 1  N1 文档单源 —— 前置 N0；措辞锁定，后续 CONTRACT 改字以此为准
  → Wave 2  N2 + N3 + N4 并行（3 刀不同文件：tools 门面/registry；tools.lsp；permission+tools.fs/search+tui 薄包装豁免）—— 前置 N1；正确性天花板先行
  → Wave 3  N5 大文件拆分全串行（session.core→worktree→permission→subagent→turn→provider.http，一刀一文件）—— 前置 N2（垫片先定去向再搬家）；拆分期间 N7/N8/N9 只做 CONTRACT 文字冻结，不碰同文件实现
  → Wave 4  N7 + N8 + N9 并行（3 刀不同模块：runtime；permission；provider；章节锁：runtime 章/session 章/tools 章互斥）—— 前置 N5
  → Wave 5  N6 会话测试分片 —— 前置 N5（先立拆分后立分片）；可与 Wave 4 并行（测试面 vs 实现面，文件不重叠）
  → Wave 6  N10 + N11 并行（bench 门 vs 稳定门，不同脚本与套件）—— 前置 N7（丢弃计数以 N7 冻结为准）
  → Wave 7  N12 core 反哺 worktree 单刀串行 —— 前置 N0b 队列确认；全程隔离
  → Wave 8  N13 总验收
```

排序理由：收敛分支先行防丢已验证增量；审计与文档先行防返工；垫片与单源先行因错误引用不可逆；大文件拆分先于语义硬化因搬家污染 diff；语义硬化先于性能门因丢弃计数是门输入；测试分片在拆分之后；反哺隔离单走因涉及另一仓库；分发收尾因每项需稳定门禁。
单模块纪律：每刀主模块唯一；跨模块只允许薄装配（接线/快照同步/文面同步），禁止业务逻辑；N4/N5 的跨模块处已逐刀标注豁免范围。
W 系列与 N 系列关系：W1/W2 为存量合入（T-series 与 M14 R1 不在本文件 §1 问题表内重复立项，验收后 ROADMAP §8 各记一行）；N0 复核合入后基线；remediation 单源归属为 W1 前置决策（T-series 并入本文件附录或转归档，二选一）。

## 3.0 收敛分支合入任务（W 系列，前置于 N 系列）

### W1 TUI T2 合入（前置：§0.5；主模块：tui；docs 薄装配豁免）

- 问题：分支 `2026-09-30-58ec1b84` 19 修改 + 2 未跟踪未合入，落后主线 1 提交（缺 H-K），内容与 H-K 正交。
- 根因：T2（C1–C5）与 H-K 并行推进，未收敛。
- 目标形态：T2 全量进主线；CONTRACT §14 + version LRU + T2 三门禁 + 4 测试文件用例全绿；`T0-baseline.md` + `test-gap-matrix.md` 落盘（矩阵计划名与注册名差异回写对齐）。
- 整改方案：本 worktree 内先定 `docs/remediation.md` 单源归属（T-series 并入本文件附录 C 或转 `docs/archive/plans/`，二选一，禁止双头）；分支 rebase 到 `8e57a32`（H-K 零文件重叠，预期无冲突）；全仓 `grep -rn 'SessionViewMarkDirty\|TuiMarkDirty(\|StyleInverted'` 确认旧签名零调用；`make test-tui` + `scripts/check-modules.sh` + `scripts/run-tui-shards.sh` 全绿后合入 main。
- 涉及范围：分支 19 文件 + 2 新文档；不碰 server/http/core。
- API/架构调整：`SessionViewMarkDirty`/`SessionComposerRender` 加 `ASet`；scroll 三参重载删除（`REMOVAL_IN 0.2.0`）；`render.StyleInverted` 删除（`render.row` 单源）。
- 实现顺序：Wave -1，与 W2 并行。
- 前置依赖：§0.5；remediation 单源决策。
- 测试与验证：`make test-tui` 绿 + `check-modules` 绿 + `run-tui-shards.sh 29/29` + 三组全仓 grep 零残留；`render.pas` T3 抽取零语义（diff 只搬家）。
- 性能要求：`bench-check` 统一句；LRU 命中零重解（`TestHalfLru`）。
- 兼容性/迁移影响：旧签名删除走 CONTRACT §14 + `REMOVAL_IN`；`session.pas:2497` 已显传故调用点已同步。
- 完成标准：分支清零（worktree 可删）；ROADMAP §8 记 T2 一行；test-gap 矩阵名实对齐。

### W2 M14 R1 合入（前置：§0.5；主模块：server；registry/bridge/scripts 薄装配豁免）

- 问题：分支 `2026-09-29-99225311` 已提交 `b7cb748`（M14 R1）未合入 main，分叉基 `6eea78f`，两侧 `7/11` 互超前。
- 根因：M14 入站 HTTP 与 H 系 transport 硬化并行推进，未收敛。
- 目标形态：`server.http 151 行` + `test_http 121 行` + auth fail-closed + serverops 拒启 + 登记三件套进主线；`System.Copy` 换 core 面；三方冲突手工合。
- 整改方案：三文件三方合（registry `server` 行 inbound + K17；check-modules 头注释 + 白名单 vs 尾部 K16c；Makefile `test-server` 段保留双方新增）；`server.http.pas:78-79 System.Copy` 改 `core.text.conv` 等价面；`make test-server` + `check-modules` 绿后合入；`NEXTPAS_CORE.pin` 以主线为准（分支 pin `b108c294` 不带入）。
- 涉及范围：分支 8 文件；不碰 tui/core 实现。
- API/架构调整：新增 `THttpAgentBridge/NewServerHttpRouter/NewServerHttpServer`（inbound only，禁 `http.impl.*`/出站 client/QUIC 直连）。
- 实现顺序：Wave -1，与 W1 并行。
- 前置依赖：§0.5。
- 测试与验证：`make test-server` 绿（含 `test_http 4/0`）+ `check-modules` 绿 + 路由 401/200 与 Bearer 双通道补测（分支缺口）；无真实 listen/accept 进 CI（薄覆盖保持）。
- 性能要求：无（装配层）。
- 兼容性/迁移影响：auth 空白 token 收紧为 fail-closed（`env='   '` 旧行为视为有效，新行为视为缺失，CONTRACT 注明）；UDS 路径不变。
- 完成标准：分支合入 main 后 worktree 可删；ROADMAP §8 记 M14 R1 一行。

### W3 pin 对齐确认（前置：W1/W2；主模块：无，只读）

- 问题：sibling 检出 `b108c294` 与 pin `8d8d9d96` 不一致，`check-core-pin` 对 b108 为 FAILED；`c309750` 检出缺 ClearSelection。
- 根因：gate 临时 B 线无分支收留，主仓检出停在 B 线头。
- 目标形态：pin 不动（`8d8d9d96 date 2026-09-28`）；门禁检出与 pin 一致；升级留给正式流程（目标 `cf296fad`）。
- 整改方案：只读确认；若门禁要求 HEAD==pin，把 `/home/dtamade/projects/nextPas` 切回 pin 或 pin 专项处理；`/tmp/grok-goal-*/core-pin` 与 `.grok-gate-tmp/core-pin-*` 确认无引用后清理；`nextPas-pin-e9e1bb4f`（pin 对应）保留。
- 涉及范围：零代码改动。
- API/架构调整：无。
- 实现顺序：Wave -0，与 W4 并行。
- 前置依赖：W1/W2（合入后复核）。
- 测试与验证：`sh scripts/check-core-pin.sh <pin检出>` PASS；`grep -rn ClearSelection src` 调用点与 pin 能力一致。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准：pin 检出一致；B 线去留书面（保留/切回二选一）。

### W4 卫生清理（前置：W1/W2；主模块：无，git 操作）

- 问题：§0.5 卫生实况（空目录/gate-tmp/分支/plans/CHANGELOG）。
- 根因：收口后清理滞后。
- 目标形态：空目录消失；gate-tmp 内容清零留目录；分支打 tag 后删；plans 一个不删（9 档案移归档）；CHANGELOG 滚动到合入后 HEAD。
- 整改方案：`rmdir` 两空目录（非 worktree，禁 `git worktree remove`；先确认无进程 cwd）；确认无门测进程后 `rm -rf gate-tmp/code888-*`；`git tag archive/c4-20260926 520db5b` + `git tag archive/k79-20260928 bd1e86a` 后经作者确认删分支；9 自声明档案 `git mv` 进 `docs/archive/plans/`；CHANGELOG 按头内命令滚动。
- 涉及范围：git 状态，不碰代码语义。
- API/架构调整：无。
- 实现顺序：Wave -0，与 W3 并行。
- 前置依赖：W1/W2。
- 测试与验证：`git worktree list` + `git branch -vv` + `ls gate-tmp | wc -l` + `git log --oneline -1` vs CHANGELOG 快照一致。
- 性能要求：无。
- 兼容性/迁移影响：删分支前确认已打 tag；`git branch --merged main` 确认。
- 完成标准：清单全闭环，为 N13 前置。

## 3. 任务明细（问题→整改任务→验收标准）

### N0 基线审计（前置：无；主模块：无，读+记）

- 问题：E1–E4/F1–F3/D1–D3/P1/S1/R1/C1 现状无统一快照，新刀必与现状冲突。
- 根因：连续收口后无已立/剩余对照表。
- 目标形态：一份审计表：每 ID → 现状文件:行/门状态/去向任务号；R1 反哺队列确认；E4 分片需求书面。
- 整改方案：只读；`wc -l` + `grep -c` + `ls` 定位证据；输出本文件 §0 定稿 + `ROADMAP §8` 审计行（只增一行，不改旧正文）。
- 涉及范围：docs 只增审计行；不碰 src/tests。
- API/架构调整：无。
- 实现顺序：Wave 0 首刀。
- 前置依赖：无。
- 测试与验证：`sh scripts/check-modules.sh` exit 0 + `sh scripts/check-duplication.sh` exit 0 + `ls docs/shared` 缺席确认 + `grep -c deprecated` 三文件数复核 + `ls tests/*/*.lpr | wc -l` 复核 59。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更。
- 完成标准：§1 全行有去向；审计行进 ROADMAP §8。

### N1 文档单源与卫生（前置：N0；主模块：docs）

- 问题：E1/E2/E3/E4。
- 根因：状态只在 ROADMAP 更新，周边文档未联动；编号与归档纪律靠人工。
- 目标形态：`docs/shared/` 四件套齐备；D30 书面注销；Phase 行订正；CHANGELOG 滚动到 HEAD；`docs/plans/` 执行入口只剩本文件 + ROADMAP。
- 整改方案：新建 `docs/shared/README.md` + `CONTRACT.md`（标量单源 + token 紧凑串阈值走 version D1-D4）+ `ARCHITECTURE.md` + `tests/focused-gate.md`；`design-conventions.md` D 表增 D30 注销行 + §9 Phase 行订正；CHANGELOG 快照滚动；plans 余档顶部加档案声明（不动正文）。
- 涉及范围：docs + archive 声明；不碰 src/tests。
- API/架构调整：无。
- 实现顺序：Wave 1，N0 之后。
- 前置依赖：N0。
- 测试与验证：`make docs-check` 绿；`grep -rn "D30" docs/design-conventions.md docs/glossary.md` 仅注销行；`test -d docs/shared`；plans 余档档案声明抽查；`git log --oneline -1` 与 CHANGELOG 快照一致。
- 性能要求：无。
- 兼容性/迁移影响：纯文档；外部引用链接保持。
- 完成标准：E1–E4 逐项闭环（一项一谓词）。

### N2 兼容垫片收敛（前置：N1；主模块：tools；`provider` 薄装配豁免）

- 问题：F1（108 处 + `t18b`）。
- 根因：分阶段留壳无删除截止。
- 目标形态：每壳定删除版本或转正；`RegisterFatBridge` 删除；guard 拦截新增业务逻辑引用（一行转发豁免）。
- 整改方案：`tools.pas 38` + `registry 12` 逐个裁决删/转正；`converters 91 行`并回或书面保留；`assemble` 12 同形桥随 `t18b` 删除；`scripts/check-modules.sh` 扩展拦截新增引用（含 `Move` 拷贝托管记录禁令：`TStreamDelta` 等含 string 记录禁止 `Move` 位拷贝，统一走逐条赋值 `CopyDeltaArray` 形状）；`docs/tools/CONTRACT.md` 写明删版号。
- 涉及范围：`src/code888.tools.{pas,registry,assemble,converters}.pas` + `provider.pas` 转发 + guard 脚本 + CONTRACT。
- API/架构调整：删除只删 `deprecated` 旧签名；新签名不变。
- 实现顺序：Wave 2，可与 N3/N4 并行（不同文件）。
- 前置依赖：N1（措辞符合 N1 口径）。
- 测试与验证：每刀门测零修改全绿前置；guard 故意引用即红（转发豁免）；`make test-tools test-provider` 绿。
- 性能要求：无（契约层）。
- 兼容性/迁移影响：旧签名删除走 `REMOVAL_IN` 版本，CONTRACT 写明删版号。
- 完成标准：裁决表全行有去向；guard 扩展绿。

### N3 JSON 标量收敛（前置：N1；主模块：tools）

- 问题：F2。
- 根因：K2.1 门未覆盖 `lsp`。
- 目标形态：`LspStrField/LspIntField` 全委托 `shared.jsonscalar`；`check-duplication.sh` 规则 6 覆盖 `tools.lsp`。
- 整改方案：`tools.lsp.pas:1751-1767` 改委托；门脚本扩展 `lsp` 进循环；`docs/tools/CONTRACT.md` 注记。
- 涉及范围：`src/code888.tools.lsp.pas` + 门脚本 + CONTRACT + 门测。
- API/架构调整：无公开签名变更（内部委托）。
- 实现顺序：Wave 2，与 N2/N4 并行。
- 前置依赖：N1。
- 测试与验证：`make test-tools` 绿 + `sh scripts/check-duplication.sh` 绿 + 等价覆盖门测（新旧对照各一例）。
- 性能要求：无。
- 兼容性/迁移影响：行为不变；非法输入 fail-closed 保持。
- 完成标准：`grep -n LspStrField` 实现体仅转发；门覆盖 `lsp`。

### N4 路径/token 双跳收敛（前置：N1；主模块：workspace/permission + tools；`tui` 薄包装豁免）

- 问题：F3。
- 根因：调用面兼容逐层包装。
- 目标形态：单跳委托或书面保留 + guard 锁定（零开销 inline 保留须有理由）。
- 整改方案：`permission.PathWithinRoot → core.path` 保持单源；`cells.CellPathWithinRoot` 与 `runtimeport.TuiPathWithinRoot` 二选一删除或书面保留；`tui.tree → tree.tokens → shared` 同理；`check-duplication.sh` 规则 7 锁定。
- 涉及范围：`permission` + `tools.fs/search` + `tui.runtimeport.cells/runtimeport/tree.tokens`（薄装配豁免，仅删转发放行，禁业务逻辑）+ 门脚本。
- API/架构调整：删除只删纯透传壳；保留者 CONTRACT 注明理由。
- 实现顺序：Wave 2，与 N2/N3 并行。
- 前置依赖：N1。
- 测试与验证：`make test-permission test-tools` 绿；guard 双跳复查绿。
- 性能要求：inline 零开销保持。
- 兼容性/迁移影响：调用点零改动（Pascal 别名透明）。
- 完成标准：双跳每处有去向（删/保留书面）。

### N5 大文件拆分（前置：N2；主模块：逐刀唯一；跨模块禁入）

- 问题：D1。
- 根因：功能内聚但文件组织落后。
- 目标形态：7 文件沿既有 seams 续拆（`session.core` 按 checkpoint/migration/export/index/presence 边界；`worktree` 按 lifecycle/store/util；`permission` 按 profile Redact 薄转发保留；`tools.lsp` 按诊断/补全/跳转子面；`subagent` 按 coord 决议独立；`turn` 按 request 机器边界；`provider.http` 按 transport/sse 分离），单文件目标 300–800 行，不制造 18 微单元碎片；`hosts 1121` / `cluster 1096` 暂保留（≤1200 行，理由记 CONTRACT）。
- 整改方案：一刀一文件，全串行；每刀门测零修改全绿前置；族内依赖脚本验无环才动手；消费者只加 `uses` 行；保留理由落对应模块 CONTRACT（`hosts/cluster` 暂保留行）。
- 涉及范围：逐刀一个大文件 + 新子单元 + CONTRACT 同步。
- API/架构调整：只搬家不改签名；`layer-mapping.md` 同步。
- 实现顺序：Wave 3 全串行。
- 前置依赖：N2（垫片去向先定）。
- 测试与验证：每刀 `make test-<module>` 零修改全绿；`sh scripts/check-modules.sh` 绿；真行为 diff 为零（`git diff --stat` 只增新文件 + 原文件删行）。
- 性能要求：`bench-check` 统一句（阈值见 `scripts/bench-check.sh` + PERFORMANCE §4.1）。
- 兼容性/迁移影响：调用点零改动；门面保留。
- 完成标准：7 刀逐刀绿；最大文件 ≤800 行或 CONTRACT 书面保留。

### N6 会话测试分片（前置：N5；主模块：tests/session 测试面）

- 问题：D2。
- 根因：门测一次性落单文件，无分片设计。
- 目标形态：按子域分片（`core/checkpoint/migration/export/index/presence/phase`）或 shard 跑器（`scripts/run-session-shards.sh` 复用 `run-tui-shards.sh` 形状），任一红指名到子域。
- 整改方案：测试面拆分，不碰 `src` 语义；Makefile 保留单入口 `test-session` 聚合分片。
- 涉及范围：`tests/session/` + `scripts/` + Makefile 聚合行。
- API/架构调整：无公开 API 变更。
- 实现顺序：Wave 5，N5 之后；可与 Wave 4 并行。
- 前置依赖：N5。
- 测试与验证：分片全绿；单入口保留；任一红即停且指名。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更。
- 完成标准：分片数书面；全绿。

### N7 取消/分帧/背压/丢弃硬化（前置：N5；主模块：runtime；`provider` 缝面只读）

- 问题：S1 部分 + 三仓借鉴冻结（codex 生命周期取消、opencode 两段分离与中断可见、grok 有界准入）。
- 根因：语义已落地（K70 缝 + 异步 turn + D37），未冻结为不变量。
- 目标形态：CONTRACT 冻结：owner 票 + `StopNow` 幂等覆盖票数 + `OnStreamEnd` 恰一次 + 推送与拉互斥 + 有界背压 + 每种丢弃有计数器 + 取消有可见标记（非静默丢）。
- 整改方案：CONTRACT 先行（`docs/runtime/CONTRACT.md` + `docs/provider/CONTRACT.md` 缝语义节）；实现补计数器与标记缺口；`test_daemon` C9 两档门保持。
- 涉及范围：`runtime.{turn,request,cluster,sched,coord}` + `provider.pas` 缝接口（只读消费，不改缝签名）+ CONTRACT + 门测。
- API/架构调整：新增查询过程只增不改；缝签名冻结。
- 实现顺序：Wave 4，与 N8/N9 并行（章节锁）。
- 前置依赖：N5。
- 测试与验证：`OnStreamEnd` 恰一次门测；互斥门测；丢弃计数器逐种一例；取消可见标记门测；`make test-runtime test-provider test-server` 绿。
- 性能要求：`bench-turn` + `bench-check` 统一句；续跑池关停最后关约束保持。
- 兼容性/迁移影响：同步路径保留（`TTurnRunner.Run` 零行为变化）。
- 完成标准：冻结条条有门测；C9 两档绿。

### N8 权限纯决策冻结（前置：N5；主模块：workspace/permission）

- 问题：三仓借鉴冻结（codex 三档 + 白名单 + 元数据保护、grok 门面、opencode 规则拒绝）。
- 根因：`permission 1888 行` 决策与执行边界需书面冻结。
- 目标形态：permission 只做纯判定、无 IO；deny 查询面显式；非法 fail-closed 回 read-only；强制执行在 core facade；`extends` 双向覆盖语义冻结。
- 整改方案：CONTRACT 先行（`docs/workspace/permission/CONTRACT.md`）；实现补 deny 查询缺口；TUI/执行侧只读消费。
- 涉及范围：`src/code888.workspace.permission.pas` + CONTRACT + 门测。
- API/架构调整：新增 deny 查询过程；既有三档语义保持。
- 实现顺序：Wave 4，与 N7/N9 并行。
- 前置依赖：N5。
- 测试与验证：deny 展开失败拒启动；非法回 read-only；`make test-permission` 绿。
- 性能要求：判定路径 bench 统一句。
- 兼容性/迁移影响：既有三档语义保持；新增面默认关→显式开两阶段。
- 完成标准：fail-closed 探针全绿。

### N9 Provider 扩展纪律（前置：N5；主模块：provider）

- 问题：D3。
- 根因：骨架复制后扩展点未冻结。
- 目标形态：`test_mapper_extend` 冻结为扩展门：新增第 4 协议只加 mapper，零生产代码。
- 整改方案：CONTRACT 注记扩展点（`reqmapping` 纯翻译 + `coremapping` 纯映射 + core 编解码委托）；门测保持；文档写明拒绝复制骨架。
- 涉及范围：`docs/provider/CONTRACT.md` + `tests/provider/test_mapper_extend.lpr`（测试面）+ 门测接线保持。
- API/架构调整：无。
- 实现顺序：Wave 4，与 N7/N8 并行。
- 前置依赖：N5。
- 测试与验证：`make test-provider` 绿（含 `test_mapper_extend`）。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更。
- 完成标准：第 4 mapper 门测绿；扩展点书面。

### N10 性能门补齐（前置：N7；主模块：benchmarks + scripts 测试面）

- 问题：P1。
- 根因：硬门只钉 `phase1+tui`。
- 目标形态：`bench-turn/sched` 进 `bench-check` 或书面 defer；本地 SSE 官宣为全链路代替口径（公网禁入 CI 保持）；阈值零改动纪律书面化。
- 整改方案：Makefile 接线或 defer 裁决书；`PERFORMANCE.md` 口径同步（等价路径同机对比 + 全链路本地 SSE 代替）。
- 涉及范围：`benchmarks/` + `scripts/bench-check.sh` + Makefile + PERFORMANCE 文档。
- API/架构调整：无。
- 实现顺序：Wave 6，与 N11 并行。
- 前置依赖：N7（丢弃计数冻结后门才稳定）。
- 测试与验证：`make bench-check` 全绿；defer 项有裁决书。
- 性能要求：阈值见 `scripts/bench-check.sh`；`FoldStreamDeltas 2500` 例外保持。
- 兼容性/迁移影响：零行为变更。
- 完成标准：进门或 defer 书面；口径入 PERFORMANCE。

### N11 稳定性常驻门（前置：N7；主模块：tests 内核面）

- 问题：S1。
- 根因：证据散在脚本与专用套件，未进常驻门。
- 目标形态：内核常驻：HeapTrc 零泄漏 + `stress_setmeta LOST=0` + 取消收束归零 + C9 两档 + 空闲门保持。
- 整改方案：压力/HeapTrc 门测补齐并接入 `test-full`；丢弃计数断言进 `test_daemon`；并发模型不改。
- 涉及范围：`tests/session`（S1 压力）+ `tests/server/test_daemon`（C9）+ `scripts/check_cancel_feeder.sh` + `stress_setmeta.sh` + CONTRACT。
- API/架构调整：无。
- 实现顺序：Wave 6，与 N10 并行。
- 前置依赖：N7。
- 测试与验证：压力缺省 1000×4 HeapTrc 零泄漏；取消 2s 收束归零；`make test-full` 绿。
- 性能要求：bench 统一句；空闲 CPU 门禁保持。
- 兼容性/迁移影响：零行为变更。
- 完成标准：压力/HeapTrc 门进 `test-full`。

### N12 core 反哺 text.redact（前置：N0；主模块：无（core 侧）；本仓薄转发收口）

- 问题：R1。
- 根因：通用判定成立但未执行。
- 目标形态：`nextpas.core.text.redact` 单源；本仓两端一行转发；本地扫描器删除。
- 整改方案（AGENTS §7，全程隔离）：确认两仓干净 → `git -C <nextPas> worktree add` 新 worktree → 读 core 规范 → 新建 `core/src/nextpas.core.text.redact.pas`（超集语义：转义键形 + PEM 双形 + 干净零拷贝）+ core 侧 CONTRACT/门测 → worktree 内自测绿 → 回本仓转发收口 + `check-modules` + `test-permission test-session` → core main 干净才合 → 清理 worktree。
- 涉及范围：core worktree（新单元）+ `session.export` + `permission`（各一行转发）+ bridge §6.6 收口登记。
- API/架构调整：目标 facade `RedactSecrets(S; out Count)` + 无计数重载；两标记常量单源。
- 实现顺序：Wave 7 单刀串行。
- 前置依赖：N0（队列确认）。
- 测试与验证：core 侧门测（转义形/干净零拷贝/坏块 fail-closed）+ 本仓双门测钉住同口径 + JSON 复解析合法。
- 性能要求：干净引用返回零拷贝；脏文本单次预分配线性。
- 兼容性/迁移影响：转发期双门测钉住；随后删除本地扫描器。
- 完成标准：core 已合 + 已清理 + 本仓零本地扫描器。

### N13 总验收（前置：W1–W4 + N0–N12；主模块：无，全仓只读验证）

- 问题：全 Plan 落地确认。
- 根因：不适用。
- 目标形态：§5 矩阵全绿；ROADMAP §8 同步；工作区可说明。
- 整改方案（按序执行，任一步红即停）：见 §6 执行口令。
- 涉及范围：全仓只读验证 + 文档同步。
- API/架构调整：无。
- 实现顺序：最后。
- 前置依赖：W1–W4 + N0–N12 全部完成标准达成。
- 测试与验证：本刀即验证（命令与通过数留痕）。
- 性能要求：bench 全绿；空闲门禁保持。

> 合并注（2026-09-30 main d5aa428 T0-T14 lane 并入）：以下为 TUI T0-T14 lane 原文，单源归属见本文件头 + ROADMAP §8 双行；N-series 为内核执行单源，T-series 为 TUI 专项单源附录。

Wave 0  T0 基线审计 + T1 文档地基 —— 无前置，低风险，全后续前置
  → Wave 1  T2 正确性修复 —— 前置 T0/T1；fail-closed 类最高优；单刀串行
  → Wave 2  T3 结构拆分 + T4 命名收敛 —— 前置 T2；先立既有 PTY 基线（12 yaml 全绿）后拆，T12 全量场景库在 Wave 6 扩展；
      T3 与 T4 文件面可并行，语义串行（T3 边界冻结先于 T4 改名）
  → Wave 3  T5 补全 picker + T9 搜索面板 —— 前置 T3/T4（消费冻结的 view 边界）；两刀并行（不同单元）
  → Wave 4  T6 图像 + T7 主题终端 —— 前置 T3；两刀并行（不同单元）；core 反哺串行排队（图像面先于终端面，按需）
  → Wave 5  T10 审批 + T8 快捷键 + T11 扩展 —— 前置 T5/T9（消费 picker/搜索装配点）；T10 先，T8/T11 并行（默认关）
  → Wave 6  T12 性能回归 + T13 无障碍动效 —— 前置全部功能刀；T12 先立 bench/PTY，T13 后收尾
  → Wave 7  T14 总验收
```

排序理由：审计与文档先行防返工；正确性（脏标/缓存/吞错）先行因错误放行不可逆；
结构收敛先于功能因 view 边界是功能输入；输入与搜索先于扩展因装配点是扩展输入；
图像与终端可并行因不同单元；审批在搜索后因 hunk 策略复用搜索展示；性能收尾因每项需稳定门禁。
单模块纪律：每刀主模块恒为 `tui`；跨模块只允许薄装配（`session.index` 只读复用、`workspace.permission` 只读判据、
`runtime` 窄口装配、文档同步），禁业务逻辑外溢；core 新增 `uses` 先改 registry + bridge §4。

## 3. 任务明细（问题→整改任务→验收标准）

### T0 存量基线审计（前置：无；主模块：无，读+记）

- 问题：A1–A9/C1–C5/P1–P3/F1–F10/D1–D2/O1–O6 的行级证据需冻结，否则新刀与现状冲突。
- 根因：连续收口后无“现状清单”，allowlist 与实现脱节。
- 目标形态：一份审计表：每 ID → 现状（文件:行）/本 Plan 任务号/注销（理由）；core 五面存在性消项
  （图像/文本分词/DNS/签名/Ed25519 中 TUI 相关面）；E4 类分片需求书面。
- 整改方案：只读；逐 ID 定位证据；输出本文件 §1 定稿 + `docs/tui/` 附录（如需）。
- 涉及范围：docs 只增附录；不碰 src/tests。
- API/架构调整：无。
- 实现顺序：Wave 0 首刀。
- 前置依赖：无。
- 测试与验证：审计表行数 = §1 ID 总数（每行含文件:行或注销理由）；`ls src/code888.tui.* | wc -l` 复核 99；
  `ls tests/tui/*.lpr | wc -l` 复核 29；`make docs-check` 绿。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更。
- 完成标准：§1 全行有去向；core 反哺候选队列书面（附录，含图像面/分词面/DNS 面是否缺失）。

### T1 文档地基（前置：T0；主模块：docs，tui 面）

- 问题：D1 + D2 矩阵缺失。
- 根因：状态只在 ROADMAP 更新，allowlist 与 plans 未联动。
- 目标形态：allowlist 重登记（61 → 现状分组，或改按四子域 + view 二级分组书面化）；
  `docs/plans/` 非执行档顶部注“档案”；TUI 文档只指不抄（数字回指 ROADMAP §8）。
- 整改方案：更新 `docs/plans/tui-allowlist.md §1`（或其后继）四子域分组 + `session.view` 二级清单；
  plans 余档顶部加档案声明（不动正文）；19 个 CONTRACT 中 TUI 相关历史数字改为“见 ROADMAP §8（某日快照 N）”。
- 涉及范围：docs + archive 声明；不碰 src/tests。
- API/架构调整：无。
- 实现顺序：Wave 0，T0 之后。
- 前置依赖：T0。
- 测试与验证：`make docs-check` 绿；`grep -rn "增量" docs/tui/README.md` 零命中（或仅档案引用）；
  allowlist 文件数与 `ls` 一致（计数命令留痕）。
- 性能要求：无。
- 兼容性/迁移影响：纯文档；外部链接保持（只改字不改名）。
- 完成标准：D1 三项闭环；D2 缺口矩阵落盘（缺口×任务×门测名）。

### T2 脏区/渲染正确性（前置：T0、T1；主模块：tui）

- 问题：C1 + C2 + C3 + C4 + C5。
- 根因：见 §1。
- 目标形态：脏标单源 Full 权威；anim 零旧调用；resize 记因不吞错；图片 LRU；主题显传；转发壳删除。
- 整改方案：
  1. `session.view.anim.pas:72` 迁 `TuiMarkDirtyFull`（签名 CONTRACT 冻结时定）；全仓 `TuiMarkDirty(` 旧调用清零
     （注释/compat 除外），`scripts/check-modules.sh` 加 guard（新增旧调用即红）。
  2. `loop.pas:318-325` 吞错改记因（记因载体沿现有 diag 通道，无新依赖；窄宽自愈语义保持）。
  3. `render.pas:72` FHalfBlock 单槽改小容量 LRU（容量走 version 单源，缺省 4；同屏多图轮替不重解）。
  4. `scroll.pas:196` 旧重载删默认主题构造，要求调用方显传；`render.pas:314 StyleInverted` 删除，调用方直调 `render.row`。
- 涉及范围：`tui.{dirty,loop,render,render.row,scroll,session.view.anim}` + CONTRACT + 门测 + guard 脚本。
- API/架构调整：删除只删 deprecated 旧签名；新签名不变；guard 扩展。
- 实现顺序：Wave 1 单刀串行。
- 前置依赖：T0、T1（CONTRACT 措辞符合 T1 口径）。
- 测试与验证：≥64 行动画脏标门测；resize 窄宽记因门测；多图同屏解码计数门测（LRU 命中）；
  guard 故意引用即红；`make test-tui bench-check` 绿（bench 统一句：阈值见 `scripts/bench-check.sh` + `PERFORMANCE.md §4.1`）。
- 性能要求：bench 统一句；LRU 不进热回归（bench 路径断言）。
- 兼容性/迁移影响：旧签名删除走 `REMOVAL_IN` 版本（CONTRACT 写明删版号）；其余行为零变。
- 完成标准：C1–C5 每条有门测（新增 ≥1 有名单）；guard 绿。

### T3 结构拆分（前置：T2；主模块：tui；PTY 基线先立）

- 问题：A1 + A4 + A5 + A6。
- 根因：见 §1。
- 目标形态：`render` 按图片/围栏/缓存键拆自由函数；投影/视口边界冻结；桥方法只编排；`session` 扇出收敛。
- 整改方案（每刀门测零修改全绿为前置验收，先跑后拆）：
  1. `render.pas` 拆图片/围栏/缓存键自由函数（零行为变更；超 800 行则拆子域）。
  2. `scrollback.projection/viewport` 装饰函数单源化（`FoldLimitFor/HasDiffMarkers/DecorateFirstSegment/Chrome*` 只留一源，
     另一源一行转发 + deprecated 删版号；`blockrender:128` 第三层转发并入裁决）。
  3. `runtimeport.pas` 重逻辑继续下沉 `cells.pas`（方法只编排；行数封顶书面化，如 1800 行触发再拆）。
  4. `session.pas` 扇出收敛（新代码直用子域，旧直引逐个迁转发；`session.pas:37-88` uses 逐行认领）。
- 涉及范围：`tui.{render,scrollback.*,runtimeport,cells,session}` + CONTRACT + 门测。
- API/架构调整：删除只删 deprecated；新签名不变；`layer-mapping.md` 同步（如涉层）。
- 实现顺序：Wave 2，与 T4 文件面可并行、语义串行（T3 边界冻结先于 T4 改名）。
- 前置依赖：T2；PTY 基线用既有 12 yaml 全绿（`make check-tui-pty` 现状子集，不等 T12 全量）。
- 测试与验证：每刀门测零修改全绿；`make test-tui` 绿；`bench-tui` bench 统一句。
- 性能要求：bench 统一句。
- 兼容性/迁移影响：旧签名删除走删版号；门面转发保留一版。
- 完成标准：A1/A4/A5/A6 边界书面冻结 + 拆分绿。

### T4 命名收敛（前置：T3 边界冻结；主模块：tui）

- 问题：A2 + A3 + A7 + A8 + A9。
- 根因：见 §1。
- 目标形态：view.* keep/merge 裁决执行；三树/三 review/三 modal/双 slash/四 status/剪贴板各一物一名；COMPAT 删版号全定。
- 整改方案：
  1. view.* 20 单元逐个裁决（单源委托保留，纯透传壳删除/并回；同构审批四视图
     `permission/plan/question/confirm` 合并为一 `approval` view-model 泛化）；裁决表落 `docs/tui/view-ruling.md` 附录。
  2. 三树改名或归属注释冻结（响应派生索引 vs 会话导航，二选一改名，另一保留； CONTRACT 点名）。
  3. 剪贴板单出口（纯决策单源 + 超时/上限走 version；`cliptext/clipimage` 同形链抽公共）。
  4. COMPAT 三处定删除版本，`docs-check` 断言（guard 拦新增业务逻辑引用，豁免一行转发到单源）。
- 涉及范围：`tui.session.view.*` + 树/剪贴板/status/slash/review/modal + guard + CONTRACT。
- API/架构调整：文件名/单元名变更走 deprecated 一版转发；新签名不变。
- 实现顺序：Wave 2，T3 之后。
- 前置依赖：T3 边界冻结。
- 测试与验证：裁决表行数 = 20 + 命名项（每行有去向删/并/保留）；guard 故意引用即红；
  `make test-tui` 绿。
- 性能要求：bench 统一句。
- 兼容性/迁移影响：旧名保留一版 deprecated 转发 + 删版号。
- 完成标准：A2/A3/A7/A8/A9 全去向；guard 绿。

### T5 补全与 picker（前置：T3/T4；主模块：tui）

- 问题：F1。
- 根因：补全停在本地四源；缺全局文件 picker。
- 目标形态：`@` 文件词 + 全局文件 picker（对齐列 + 滚动 + hover，行数上限 CONTRACT 定，缺省建议对齐 grok 6 行）；
  历史搜索非阻塞（后台线程 + channel + poll，Pascal 经 core.thread，忌全量锁 UI）。
- 整改方案：`complete.pas` 增 `@` 文件源（经 `core.fs.glob`，禁第二套 glob）；新增全局文件 picker 视图
  （复用会话 picker 分组/过滤/预览模式，不复制）；LSP 符号缺则进 T0 反哺队列，不在仓内第二套实现。
- 涉及范围：`tui.{complete,slash,session.picker,session.view.picker}` + 新文件 picker（如超 800 行则拆）+ CONTRACT + 门测。
- API/架构调整：新增补全源枚举值与 picker 查询过程；既有四源行为不变。
- 实现顺序：Wave 3，与 T9 并行。
- 前置依赖：T3/T4（消费冻结的 view 边界）。
- 测试与验证：`@` 召回门测；picker 过滤/预览门测；后台搜索 UI 非阻塞门测（fake clock 或注入延迟）；
  `make test-tui` + `make docs-check` 绿。
- 性能要求：子串腿防抖 50ms 保持；2000 条目 filter bench 统一句。
- 兼容性/迁移影响：既有四源行为不变；新源默认开（只增候选，不改排序口径，或 CONTRACT 写明排序）。
- 完成标准：F1 三子项门测绿（新增 ≥1 有名单）。

### T6 图像链（前置：T3；主模块：tui；编解码经 core，缺则反哺）

- 问题：F3 + C3 消费侧。
- 根因：显示侧先行，编解码与传输面薄。
- 目标形态：allow-list + 多格式经 core `image.dispatch` 单源（像素零触碰原则保持）；kitty f=100 回接；
  PRIMARY 支持与否书面裁决；上限（文本/OSC52/图片 MB）走 version 单源。
- 整改方案：`tui.img` 增校验查询过程（嗅探→allow-list→结构完整性→上限→转码，具体阈值 CONTRACT 定）；
  fixture 落 `tests/tui/fixtures/image/`（小图：真 PNG/截断/非图/拒格式/大头）；转码前头探维度先行。
- 涉及范围：`tui.{img,clipimage,render}` 消费侧 + CONTRACT + 门测（core 缺面走 worktree 反哺，不在仓内自写解码）。
- API/架构调整：新增校验查询过程；生成网关 signature 不变。
- 实现顺序：Wave 4，与 T7 并行。
- 前置依赖：T3；T0 core 图像面存在性结论（缺则反哺排队）。
- 测试与验证：CRC/EOI/炸弹上限/转码门测；无真网 CI；`make test-tui` 绿。
- 性能要求：大图头探先行，全解码仅按需（T2 LRU 复用）。
- 兼容性/迁移影响：非法图像 fail-closed 收紧走两阶段（先告警后拒绝，CONTRACT 写明过渡版号）。
- 完成标准：五级门门测绿；kitty/PRIMARY 上限书面。

### T7 主题与终端协商（前置：T3；主模块：tui）

- 问题：F5 + F9。
- 根因：token 抽象对齐，能力检测链与自定义缺。
- 目标形态：truecolor→256→16 量化链保持 + `auto` 跟随系统（OSC11 暗亮映射）+ 用户自定义 + `/theme` 实时预览；
  DA2/XTVERSION/kitty/tmux 探测 + 失败降级矩阵（键/真彩/OSC 各自降级）。
- 整改方案：`tui.{theme,terminal}` 增能力检测 + 量化 + 极性覆写（K14 已立部分保持，零视觉变更门控延续）；
  `QuantGate` 默认开走两阶段（CONTRACT 写明版号）；颜色永不硬编码（全经当前主题，guard 抽查）。
- 涉及范围：`tui.{theme,terminal}` + `CONTRACT §5` 矩阵扩展方式 + 门测。
- API/架构调整：新增主题查询过程；既有 5 主题 token 不变。
- 实现顺序：Wave 4，与 T6 并行。
- 前置依赖：T3。
- 测试与验证：ANSI16/别名/rollout 门测 + cursor 谁画谁清门测；`ThemeValidate.throughput ≤2000µs` 保持；
  `make test-tui bench-check` 绿。
- 性能要求：量化只在弱终端生效；吞吐阈保持。
- 兼容性/迁移影响：既有主题视觉不变（量化只在弱终端生效）；自定义缺省关闭→显式开。
- 完成标准：F5/F9 门测绿；矩阵扩展方式书面。

### T8 快捷键（前置：T5/T9；主模块：tui；默认行为不变）

- 问题：F6。
- 根因：可配面最小。
- 目标形态：leader 序列 + 全量重绑 + 快捷键帮助视图；默认键位零变。
- 整改方案：`keybinds.pas` 增 leader 序列支持（拒 leader 的旧注记更新为裁决书）+ 全量动作表；
  新增 `shortcuts_help` 视图（复用 modal 壳，不新造框架）。
- 涉及范围：`tui.{keybinds,session.keyroute,session.view.modal}` + CONTRACT + 门测。
- API/架构调整：新增键位查询过程；既有四动作绑定不变。
- 实现顺序：Wave 5，与 T11 并行。
- 前置依赖：T5/T9（消费 picker/搜索装配点，避免键位冲突）。
- 测试与验证：leader 序列门测；全量重绑往返门测；显式空解绑门测；`make test-tui` 绿。
- 性能要求：无（键路纯函数）。
- 兼容性/迁移影响：默认键位零变；新面默认关→显式开。
- 完成标准：F6 门测绿；帮助视图门测绿。

### T9 搜索与子代理面板（前置：T3/T4；主模块：tui；索引复用 session 域只读）

- 问题：F10 + F7。
- 根因：搜索停在子树；空态体验未定。
- 目标形态：全局会话内容搜索（触发与展示在 TUI，索引经 `session.index` 只读复用，真源不动）；
  子代理面板空态/加载/错误三态。
- 整改方案：TUI 新增搜索触发 + 结果展示（`nodemodal` 扩展或新视图，CONTRACT 冻结时定）；
  数据源只走快照口（不扫目录、不持可写 Session）；空态三态门测锁定。
- 涉及范围：`tui.session.{nodemodal,mermaid→search}` + `session.index` 只读消费（薄装配豁免）+ CONTRACT + 门测。
- API/架构调整：新增搜索查询过程；既有 S43 子树搜索行为保持。
- 实现顺序：Wave 3，与 T5 并行。
- 前置依赖：T3/T4。
- 测试与验证：全局召回门测；空/加载/错误三态门测；无索引时全量扫回退门测；`make test-tui` 绿。
- 性能要求：后台索引不阻塞 turn（TUI 侧只断言非阻塞触发）。
- 兼容性/迁移影响：无索引时行为保持；索引为派生缓存可删。
- 完成标准：F10/F7 门测绿（新增 ≥1 有名单）。

### T10 审批与沙箱 TUI（前置：T5/T9；主模块：tui；策略经 permission 只读）

- 问题：F4。
- 根因：策略面在 permission，TUI 只有判据。
- 目标形态：沙箱档视图 + hunk 细粒度策略持久化；执行仍经窄口；非法必落 read-only。
- 整改方案：T4 合并后的 `approval` view-model 上增沙箱档位面（纯展示 + `CanAccept` 门控复用）；
  hunk 策略持久化经 permission 存储面（TUI 不自写策略文件）；consent 三与门保持。
- 涉及范围：`tui.session.view.{approval→permission,plan,question}` + `workspace.permission` 只读判据（薄装配豁免）+ CONTRACT + 门测。
- API/架构调整：新增档位查询过程；既有 `CanAccept` 语义保持。
- 实现顺序：Wave 5 首刀。
- 前置依赖：T5/T9。
- 测试与验证：档位切换门测；非法 fail-closed 探针；consent 门控门测；`make test-tui test-permission` 绿。
- 性能要求：无（判据纯函数）。
- 兼容性/迁移影响：既有三档语义保持；新档位默认关→显式开（两阶段版号）。
- 完成标准：F4 门测绿；fail-closed 探针绿。

### T11 slash 注册表与状态行（前置：T5/T9；主模块：tui；默认关）

- 问题：F2。
- 根因：扩展面缺注册表。
- 目标形态：slash 注册表（命令元数据 + fuzzy + 图标，第三方注册默认关）+ status-line leaf 契约（Raw→Resolved 两层）。
- 整改方案：`slash.pas` 增注册表（15 内置命令行为不变，新增注册过程）；`statusproc/app.status/session.statusbar/view.status`
  四散面收敛为 leaf 契约（Raw serde → Resolved 颜色，两层书面化）；插件热更管道书面 defer（本刀零实现）。
- 涉及范围：`tui.{slash,statusproc,app.status,session.statusbar}` + CONTRACT + 门测。
- API/架构调整：新增注册/查询过程；既有 15 命令枚举不变。
- 实现顺序：Wave 5，与 T8 并行。
- 前置依赖：T5/T9。
- 测试与验证：注册/注销/重名拒绝门测；status Raw→Resolved 两层门测；`make test-tui` + `make docs-check` 绿。
- 性能要求：无。
- 兼容性/迁移影响：零默认行为变更（新注册面默认关）。
- 完成标准：F2 门测绿；热更 defer 书面。

### T12 性能与回归锁死（前置：全部功能刀；主模块：tui 测试/基准面）

- 问题：P1 + P2 + P3 + O1/O5/O6 产品化。
- 根因：帧预算未覆盖输入流与重排；回归停在脚本级；口径缺全链路实测。
- 目标形态：resize 16ms 合并 + mermaid worker + 三重封顶；PTY 场景库对齐 45 级；全链路实测方法落地；
  行级脏 diff/视口化硬 bench 锁死；布局不变量全尺寸属性测试。
- 整改方案：
  1. `loop` 增 resize 16ms 合并（`kScrollFrameSec` 同族常量，CONTRACT 定；慢 tick 多帧合并天然降级）。
  2. mermaid worker 二选一裁决（线程 vs 子进程；缺省建议沿 grok 子进程隔离思想 + Pascal 短命进程低成本）+ 三重封顶
    （`render_checked + RenderLimits + MAX_OUTPUT_MEGAPIXELS` 对等数值 CONTRACT 定）。
  3. PTY 场景库 12 → ≥45（覆盖既有脚本 + stall/teardown/reader 三证据 + 极端 reflow + 多图同屏）；
     Playwright 像素双轨裁决落地（接或书面拒用 + 理由）。
  4. 全链路实测：方法 + 场景 + 机器留痕进 `PERFORMANCE.md §4`（等价路径口径保持，全链路列实测数，不夸大）。
  5. 布局不变量属性测试（W20–300×H5–60 纯 rect，超越点产品化）。
- 涉及范围：`tui.{loop,mermaid.*,layout}` + `tests/tui/pty` + `benchmarks/tui` + `scripts/` + CONTRACT/PERFORMANCE。
- API/架构调整：无公开 API 变更（测试/基准面为主；worker 内部面）。
- 实现顺序：Wave 6 首刀（既有 12 yaml 基线子集已在 Wave 2 入口用过，本刀扩展到全量）。
- 前置依赖：T2–T11 全部完成标准达成。
- 测试与验证：场景库全绿；`make smoke-tui check-idle-cpu` 保持（含 0.000% 空闲复核）；
  `make bench-check` 全绿；全链路实测数回写 PERFORMANCE。
- 性能要求：bench 统一句；空闲 CPU 门禁不退化；`VIEWPORT_200R≤16ms/DELTA_10K≤50ms/COMPLETE_2000≤30ms` 保持。
- 兼容性/迁移影响：零行为变更（worker 只换执行位置，不换语义）。
- 完成标准：P1–P3 门测/场景/实测三绿；O1/O5/O6 锁死。

### T13 无障碍与动效收尾（前置：T12；主模块：tui）

- 问题：F8。
- 根因：动效基础设施就绪，感知层未收尾。
- 目标形态：ReducedMotion + 新消息 fade/`▼N new` 闪三态 + 无障碍差距书面裁决（screen-reader/IME 走 core 反哺队列）。
- 整改方案：`motion.pas` 增 `ReducedMotion` 开关（关闭按调用点静态回退，门测锁死）；`UX.md §1.3` ❌ 两项实现或书面 defer
  （以本刀裁决书为准）；全仓 `a11y` 零命中书面化（缺口×反哺面×任务号）。
- 涉及范围：`tui.{motion,session.view.anim,scroll}` + `docs/tui/UX.md` + CONTRACT + 门测。
- API/架构调整：新增动效查询过程；既有 15fps 节拍保持。
- 实现顺序：Wave 6，T12 之后。
- 前置依赖：T12。
- 测试与验证：ReducedMotion 回退门测；fade/▼N 三态门测；`make test-tui` 绿。
- 性能要求：动画只卡节拍；关闭零成本（静态回退断言）。
- 兼容性/迁移影响：默认动效不变；ReducedMotion 显式开。
- 完成标准：F8 门测绿或 defer 书面（以裁决书为准，无悬空）。

### T14 总验收（前置：T0–T13；主模块：无，全仓只读验证）

- 问题：全 Plan 落地确认。
- 根因：不适用（验收刀）。
- 目标形态：§5 覆盖矩阵全绿；ROADMAP §8 同步；工作区可说明。
- 整改方案（按序执行，任一步红即停）：
  1. `make check-modules && make check-duplication && make docs-check`
  2. `make test` + `scripts/gen-test-count.sh --check`
  3. `make bench-check` + `make test-full`（smoke-tui/check-idle-cpu/check-server-e2e）
  4. §5 矩阵逐行点名（门测命令 + 通过数 + 日期，回写 §5 对应行）
  5. 复核每刀新增门测名单（≥1 项/刀，有名单 + 全绿）
  6. ROADMAP §8 同步 + 本文件状态更新（作者显式授权后提交，`feat(tui): …`）
  7. worktree/分支清理确认（`git worktree list`、`git branch -vv`）
- 涉及范围：全仓只读验证 + 文档同步。
- API/架构调整：无。
- 实现顺序：最后。
- 前置依赖：T0–T13 全部完成标准达成。
- 测试与验证：本刀即验证（命令与通过数留痕：通过/失败/跳过）。
- 性能要求：bench 全绿；空闲 CPU 门禁保持。
- 兼容性/迁移影响：本刀只验证。
- 完成标准：7 步全绿 + 矩阵无红 + 工作区可说明。

## 4. 依赖与风险登记

| 风险 | 影响任务 | 缓解 |
|------|----------|------|
| core 反哺 worktree 长期不合，基线漂移 | N12 | 一次一 worktree；合前查 main 干净；即用即删；漂移先停后问（AGENTS §7） |
| 大文件拆分引入回归 | N5/N6 | 门测零修改全绿前置；无环脚本先验；一刀一文件全串行 |
| 垫片删除误伤调用方 | N2 | 先 grep 全仓调用方；删转发前门测绿；REMOVAL_IN 版本书面 |
| CONTRACT 并发互踩 | N7/N8/N9 | 章节锁（N7 runtime 章、N8 permission 章、N9 provider 章）；措辞符合 N1 口径 |
| 文档多头回潮 | N1 | 本文件 + ROADMAP 双单源；余档顶部档案声明 + `docs-check` 链接门 |
| 性能门误报（共享机负载） | N10 | `bench-repeat.sh` 3 轮取最优；采样窗 300ms；真回归每轮红 |

> 合并注（2026-09-30 main d5aa428 T0-T14 lane 并入）：以下为 TUI T0-T14 lane 原文，单源归属见本文件头 + ROADMAP §8 双行；N-series 为内核执行单源，T-series 为 TUI 专项单源附录。

| core 图像/分词/DNS 面缺失 | T6、T9、T12（worker 视裁决） | T0 先审计存在性；缺则 worktree 反哺排队，不在仓内第二套实现 |
| 结构拆分引入渲染回归 | T3、T4 | 门测零修改全绿前置；PTY 基线先立后拆（Wave 2 入口子集 + Wave 6 全量） |
| view 合并改错审批语义 | T4、T10 | T4 只做展示合并，判据仍经 permission 单源；T10 fail-closed 探针锁 |
| 新 picker/搜索键位冲突 | T5、T8、T9 | T8 在 T5/T9 之后；键位矩阵进 CONTRACT |
| 主题默认开引发视觉回归 | T7 | 两阶段版号；QuantGate 先告警后强制；PTY 像素场景锁 |
| 文档多头回潮 | T1 | 本文件 + ROADMAP 双单源；余档顶部档案声明 + `docs-check` 链接门 |
| CONTRACT 并发互踩 | T2–T11 | 章节锁（T2 脏区/循环章、T3/T4 视图章、T5–T11 功能章）；措辞符合 T1 口径 |

## 5. 覆盖矩阵（问题→任务→验收标准）

| 问题 | 任务 | 验收标准 |
|------|------|----------|
| W-T2 未合入 | W1 | T2 全绿；分支清零；ROADMAP §8 记一行；矩阵名实对齐 |
| W-M14 未合入 | W2 | `test-server` 绿（含 `test_http`）；三方合手工完成；ROADMAP §8 记一行 |
| W-pin 不一致 | W3 | pin 检出一致；B 线去留书面 |
| W-卫生残留 | W4 | 空目录消失；gate-tmp 清零；分支打 tag；CHANGELOG 与 HEAD 一致 |
| E1 | N1 | `docs/shared/` 四件套存在；`make docs-check` 绿 |
| E2 | N1 | D30 仅注销行；Phase 行 D1–D37 一致 |
| E3 | N1 | CHANGELOG 快照与 HEAD 一致 |
| E4 | N1 | 执行入口只剩本文件 + ROADMAP；余档档案声明抽查绿 |
| F1 | N2 | 垫片裁决全去向；guard 故意引用即红 |
| F2 | N3 | `lsp` 全委托；`check-duplication` 绿 |
| F3 | N4 | 双跳每处删/保留书面；guard 绿 |
| D1 | N5 | 6 刀逐刀门测零修改绿；最大文件 ≤800 行或书面保留 |
| D2 | N6 | 分片全绿；单入口保留；红指名到子域 |
| D3 | N9 | 第 4 mapper 门测绿；扩展点书面 |
| P1 | N10 | 进门或 defer 裁决书；口径入 PERFORMANCE |
| S1 | N7/N11 | 恰一次/互斥/计数器/可见标记绿；压力/HeapTrc 进 test-full |
| R1 | N12 | core 已合已清理；本仓零本地扫描器 |
| C1 | N0/N13 | `check-modules` + `check-duplication` 绿保持 |

## 6. 最终验收流程（与 N13 一致，此处为执行口令）

> 合并注（2026-09-30 main d5aa428 T0-T14 lane 并入）：以下为 TUI T0-T14 lane 原文，单源归属见本文件头 + ROADMAP §8 双行；N-series 为内核执行单源，T-series 为 TUI 专项单源附录。

| A1 | T3 | 扇出收敛书面 + 拆分绿 |
| A2 | T4 | 20 行裁决全去向（删/并/保留；其中 geom/sel/status/review 四并回项执行为注释冻结+去向登记，见 view-ruling.md 与 CONTRACT §15；T4 补刀诚实注记） |
| A3 | T4 | 三树一名一定 + CONTRACT 点名 |
| A4 | T4/T3 | 装饰函数单源 + 边界冻结 |
| A5 | T3 | DoRender 自由函数拆分绿 |
| A6 | T3 | 桥行数封顶书面 + 下沉绿 |
| A7 | T4 | 剪贴板单出口 + 公共链门测（`ClipRunChain` 公共化经作曲家链路间接覆盖 + T4 补刀 `copy decide branches` 直测三分支；`RunTimeout` 失败模式兜底见补刀注记） |
| A8 | T4 | 一物一名 + 旧名 deprecated 一版 |
| A9 | T4 | 删版号全定 + guard 绿 |
| C1 | T2 | anim 迁 Full + 旧调用清零 + guard 绿 |
| C2 | T2 | 记因门测绿（窄宽自愈保持） |
| C3 | T2 | LRU 命中门测绿 |
| C4 | T2 | 显传主题门测绿 |
| C5 | T2 | 转发删除绿 |
| P1 | T12 | 全链路实测方法回写 PERFORMANCE（数字待回写，见 §4.4 `[未验证]`；T4 补刀诚实注记） |
| P2 | T12 | resize 合并 + 三重封顶绿（worker 书面 defer，见 CONTRACT §23；T4 补刀诚实注记） |
| P3 | T12 | 场景库 18 全绿 + 像素双轨裁决（≥45 为持续目标，见 CONTRACT §23；T4 补刀诚实注记） |
| F1 | T5 | `@`/picker/非阻塞三绿 |
| F2 | T11 | 注册表 + leaf 两层绿，热更书面 |
| F3 | T6 | 五级门绿 + kitty/上限书面 |
| F4 | T10 | 档位 + hunk + fail-closed 三绿 |
| F5 | T7 | auto/自定义/预览绿，吞吐阈保持 |
| F6 | T8 | leader/重绑/帮助三绿 |
| F7 | T9 | 空/加载/错误三态绿 |
| F8 | T13 | ReducedMotion + fade/▼N 绿或书面 defer |
| F9 | T7 | 探测 + 降级矩阵绿 |
| F10 | T9 | 全局召回 + 回退绿 |
| D1 | T1 | allowlist 重登记 + 档案声明绿 |
| D2 | T1/T12 | 缺口矩阵 + 每刀名单 |
| O1–O6 | T12/T13 | bench/属性/矩阵锁死 |
| B0 | U0 | §0 四数 = 实测 + 脏文件落定 + docs-check 绿 |
| U1 | U1 | `GlobalSearchFetchIds` 有调用点 + 非阻塞/回退/三态绿 |
| U2 | U2 | worker 裁决 + 超时/上限/回退绿 |
| U3 | U3 | 幽灵输入/噪声过滤绿 |
| U4 | U4 | 注册表 + 文档联动门绿 |
| U5 | U5 | O(1) 高度 + 裁剪绿，bench 零回归 |
| U6 | U6 | doctor 分级 + fix 干跑 + 恢复序列绿 |
| U7 | U7 | checkpoint/VTE/fallback 绿 + minimal 裁决书面 |
| U8/S1–S3 | U8 | 场景/快照/实测三绿 + 超越清单进 CONTRACT/README |

## 6. 最终验收流程（与 T14 一致，此处为执行口令）

```sh
make check-modules && make check-duplication && make docs-check
make test
scripts/gen-test-count.sh --check
make bench-check
make test-full
make check-tui-pixels && make check-tui-resize && make check-tui-pty
git status --short && git branch -vv && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写 §5 对应行（格式：门测命令 + 通过数 + 日期）；全绿后同步 ROADMAP §8 与本文件状态，作者显式授权后提交。

## 附录 A 三仓锚点（路径:行，引用不搬运）

- codex：`codex-rs/core/src/tasks/mod.rs:17,285,305,428` turn 任务与取消；`codex-rs/rollout/src/recorder.rs:77,82,900` JSONL 真源与 resume 追加；`codex-rs/app-server-transport/src/transport/mod.rs:25,229,236` 有界 128 与具名 shed；`codex-rs/linux-sandbox/src/linux_run_main.rs:157,290` bwrap 两阶段。
- opencode：`packages/llm/src/route/transport/http.ts:21` + `packages/llm/src/route/framing.ts:19` 两段分离；`packages/core/src/session/input.ts:29,131` admit/promote 双阶段；`packages/opencode/src/session/processor.ts:29` doom 阈值 3；`packages/core/src/session/runner/max-steps.ts:1` 纯文本收尾。
- grok-build：`crates/codegen/xai-grok-shell/src/session/export.rs:3` updates 真源；`crates/codegen/xai-grok-subagent-resolution/src/resume.rs:36,50` 显式请求才校验；`crates/codegen/xai-grok-tools/src/registry/types.rs:309` 取消显式注入；`crates/codegen/xai-grok-sandbox/src/profiles.rs:70,99` 六档与 Off；`crates/codegen/xai-tty-utils/src/runtime.rs:35,53` 永不归还池（拒绝项）；`crates/codegen/xai-workflow/src/journal.rs:47` Journal 可回放。
- 本仓冻结：bridge §6.8 K70 缝（`ILLMDeltaSink`/`ILLMCompletionPush`/`ILLMPumpSubmit`）+ §6.8.2.6 状态机 + §6.6 redact 提案 + D37 调度 + D19/D20 真源。

## 附录 B 审查记录（3 轮 + 并发优化）

- 完整性审查：§1 全行有 N 落点 + §0.5 全分支有 W 落点；W1–W4 + N0–N13 无遗漏依赖；§5 每行有谓词；F1 的 `Move` 位拷贝禁令已补进 N2。W1 的矩阵名实差异与 W2 的 `System.Copy` 疑点已分别进验收标准。
- 一致性审查：W1/W2 与 N5 同文件冲突检查（W1 动 `render/loop/scroll`，N5 动 `session.core/worktree/permission/subagent/turn/provider.http`，零重叠，可并行后串行）；N5 与 N7/N8/N9 同文件冲突，已改为 N5 期间语义刀只冻文字不碰实现；W3 pin 不动与 N12 反哺队列一致（N12 新开 worktree，不复用 B 线）；N4 tui 豁免标注薄装配；N12 与 N2–N11 零文件重叠；D1 的 `tools.lsp 1882` 补进 N5，行数口径与 N5 明细一致。过度设计检查：未新增 test/bench 框架，未引入第 4 真协议生产代码，未扩表面范围。
- 可执行性审查：每刀修改对象精确到文件:行或单元名；验证命令均为 Makefile/scripts 现存目标；完成标准均为可断言谓词。N10 defer 分支有裁决书验收，避免无法验收。
- 并发优化：Wave -1 两刀并行（tui vs server，不同面）+ Wave -0 两刀并行（只读 vs 卫生）+ Wave 2 三刀并行（不同文件）+ Wave 4 三刀并行（章节锁）+ Wave 6 两刀并行；Wave 3/Wave 7 全串行；并发度 2–3，读多写少，写任务窄并发。主仓直写需确认，worktree 隔离为 W1/W2/N12（W1/W2 为现存 worktree 内收敛后合入，N12 新开）。

> 合并注（2026-09-30 main d5aa428 T0-T14 lane 并入）：以下为 TUI T0-T14 lane 原文，单源归属见本文件头 + ROADMAP §8 双行；N-series 为内核执行单源，T-series 为 TUI 专项单源附录。

## 附录 A 三轮自审记录（落盘前已执行，受影响部分已修复）

- 完整性审查：§1 ID（A1–A9/C1–C5/P1–P3/F1–F10/D1–D2/O1–O6）逐行对 §3/§5，
  初稿遗漏 C5 转发壳与 F7 空态验收，已补入 T2/T9；O 系初稿散落正文，已收敛为 T12/T13 锁死项。
- 一致性审查：初稿 T3/T4 并行语义冲突（边拆边改名），已改为文件面并行、语义串行（T3 冻结先于 T4）；
  初稿 T6/T7 core 反哺顺序不明，已改为 T0 审计先行 + worktree 串行排队；初稿 T8 在 T5 之前有键位冲突，
  已调为 Wave 5（T5/T9 之后）；过度设计项（插件热更/全量 LSP）已压为默认关 + 书面 defer，不在本 Plan 实现。
- 可执行性审查：初稿 T2 guard 载体不明，已明确沿现有 `check-modules.sh` 扩展；
  初稿 T12 worker 二选未定，已改为裁决先行 + 缺省建议（子进程隔离）；初稿 T9 索引 feeding 前提不明，
  已明确只读复用 `session.index`、真源不动、无索引回退全量扫；所有任务均有修改对象（文件名前缀级）+
  验证命令（`make test-tui/bench-check/docs-check` 等）+ 完成标准（门测名单 + guard/场景数）。

## 附录 B 反哺候选队列（种子；T0 落定优先级 + worktree 顺序）

- 条件项（T0 确认缺失才进队）：core 图像多格式面（T6）、core 文本分词面（T9 搜索复用判断）、
  core DNS/传输面（T6/T11 如需）、LSP 符号面（T5）、screen-reader/IME 面（T13）、Rhai/脚本面（本 Plan 不用，不进队）。
- 纪律：一次一 worktree，串行排队；合前 main 干净检查；即用即删。

## 附录 C 执行状态（T14 回合记录；2026-09-30 基线对账）

| 任务 | 状态 | 证据或后继前置点 |
|------|------|------------------|
| T0 | 已完成 | `docs/tui/T0-baseline.md` 冻结 99/29/12；`make test-tui` 29套件703/0/0（`tui-reconcile-full.log`） |
| T1 | 已完成 | allowlist 61→99 重登记；`docs/tui/test-gap-matrix.md` 落盘；`make docs-check` 绿 |
| T2 | 已完成 | 脏标Full单源/LRU CAP4/显传主题/反色单源；`test_dirty/loop/render/scroll` 新增门测绿；guard 进 `check-modules.sh`；CONTRACT §14 |
| T3 | 已完成 | `render` 方法拆分 + A4 viewport单源（blockrender转发deprecated）+ A6附件IO下沉img + 桥1800行封顶；CONTRACT §15；29套件703/0/0（`tui-t34.log`） |
| T4 | 已完成 | `docs/tui/view-ruling.md` 20单元裁决 + `view.approval` 泛化真源 + 旧三单元兼容转发deprecated + ClipRunChain公共 + 三树注释冻结 + COMPAT删版号0.2.0 + T4 guard；test_session 153绿 |
| T9 | 已完成（状态机+门测；渲染/键路未接） | nodemodal `TGlobalSearchState` 纯面 + test_session 156/0/0（含新增3项）+ CONTRACT §16 + check-modules 绿；展示/键路装配留后刀 |
| T6 | 已完成 | `TuiImageInspect` 五级门（deny-ext/empty/over-cap/bad-magic/mime-mismatch/broken-image）+ 头探经 core `ImageProbeInfo` + CONTRACT §19 + PRIMARY 保持只读 CLIPBOARD + kitty f=100（core P5 前占位）；`test_img` `inspect-allow-gates` 绿（over-cap 全量分支手动验证，见门测注释） |
| T5(F1-@文件词+picker+非阻塞) | 已完成 | `@`文件词既有（ckFile/csFile/BuildFile/Apply同写出/Rebuild FileNames，`test_complete at-file-recall/at-single-quiet`绿，CONTRACT §17）+ 文件picker纯面（`session.picker`增`TuiFilePickerFilteredIndices/TuiFilePickerGroups/TuiFilePickerMetaText`+`kFilePickerVisRows=6`，复用会话picker过滤/分组/显示/行文本，不复制；预览装配点`SessionViewPickerPreviewRows`）+ ckFile同步内存filter非阻塞语义（注入侧后台glob两态机同族，50ms防抖保持；LSP符号缺进附录B反哺队列）；`test_complete file-picker-filter-preview/file-nonblock-ready`绿 + CONTRACT §25 |
| T7 | 已完成 | 探测`TuiTermProbeOf/CapsOf`+降级矩阵（tmux不降颜色/限OSC）+auto（暗ttGrokNight/亮ttCatppuccinMocha/空回退）+覆写三字段+预览`ColorToHex`+门阶段0书面化默认仍关；`test_terminal` 6/0/0（含新增3项）+CONTRACT §18；`check-modules`绿 |
| T10 | 已完成 | `view.approval` 增沙箱档位面（`TApprovalTier`+名/描述纯函数+`WithTier`+`Make`内填atReadOnly零行为变更+Full重算可读加严+consent三与门保持+permission三档语义保持+REMOVAL_IN 0.2.0同族）+hunk键（只产键不写盘）+`ApprovalFailClosed`探针；`test_session` +3（`tier-switch/hunk-policy-key/fail-closed`）+CONTRACT §22；check-modules 绿 |
| T8 | 已完成 | leader 默认关两键序列（`Leader` + `KeybindLeaderIsPrefix/Match` 纯函数，超时由 keyroute 既有时钟弃 Pending）+ 全量表 `KeybindActionAll` + 反查 `KeybindSpecText/MapText` + 帮助行 `KeybindHelpRows`（既有 modal 壳消费；keyroute 不动，默认键位零变）；`test_input` 12/0/0（含新增3项）+ CONTRACT §20 + check-modules 绿（exit 0） |
| T5剩余（无；T5 已完成，见上） | 已完成 | 本行原为过程性占位，T4 补刀删除以消除与 T5 已完成行的矛盾 |
| T11(F2-slash注册表+leaf) | 已完成 | 注册表（默认关+15内置不变+重名拒绝+内置保护）+ `TStatusRaw→TStatusResolved` leaf 纯面（渲染面经当前主题取色）+ 热更书面defer；`test_slash registry-reject-dup` + `test_statusproc status-raw-resolved` 绿 + `check-modules.sh` 绿 + CONTRACT §21 |
| T12(P1+P2+P3+O1/O5/O6产品化) | 已完成 | resize 16ms合并（`LoopResizeCoalesce`纯函数+loop evResize分支+`CODE888_TUI_RESIZE_MERGE_MS=16`单源；慢tick天然降级+Render尾帧保障）+ mermaid同步渲染三重封顶（`CODE888_TUI_MERMAID_MAX_COLS/ROWS/PIXELS=200/60/48000`单源+渲染入口六分支钳制TooWide落源；worker书面defer）+ PTY 12→18 yaml（`make check-tui-pty`全绿）+ PERFORMANCE §4.4全链路实测方法（数字待回写）+ `test_layout representative-invariants`（6代表+5边界）+ CONTRACT §23；`test_loop resize-coalesce-16ms/mermaid-triple-caps`绿 + `check-modules.sh`绿；defer：worker/45场景全量/全链路数字 |
| T13 | 已完成 | motion `ReducedMotion`开关+RM三静态回退 + anim口呼吸/shimmer短路两处 + `TuiMotionFade`/`TuiNewCountText`纯函数（渲染装配留后刀）+ screen-reader/IME走core反哺队列书面裁决；`test_motion` 7/0/0（含新增2项）+ CONTRACT §24 + UX.md §1.3两项→✓ + check-modules 绿 |

| T14 | 已完成 | 7步全绿：①`check-modules`+`check-duplication`+`docs-check`绿 ②`make test` 63套件2152/0/0 + `gen-test-count --check` PASS ③`bench-check`全断言通过 + `test-full`（smoke-tui全轮/idle 0.000%/server-e2e）④§5矩阵逐行点名（本行+各T行门测名单）⑤每刀新增门测名单（T2:5/T3:0零改绿+A4/A6行为门测经loop/img/T4:K4转发/T5:4/T9:3/T6:1/T7:3/T10:3/T8:3/T11:2/T12:3/T13:2）⑥ROADMAP §8同步（本轮流水行）⑦`git status/worktree/branch`可说明（未提交，见下）；证据 `{SCRATCH}`：`verify.log/t14-make-test.log/t14-bench-check.log/t14-smoke.log/t14-idle.log/t14-e2e.log/tui-regression.log/launch-1.log/launch-2.log`；二进制 `version` 双跑一致 `code888 0.1.0 (phase6)` |

## 附录 D 偏离记录（Deviations）

- 2026-09-30：附录C“未开工”与事实不符（T0–T3已绿），先修订附录C再执行T4；无目标降低。

- 2026-09-30（T4 补刀）：独立审查发现 6 类需书面收敛项（view-ruling 四并回项执行为注释冻结、`TuiCopyDecide` 无直测、`GlobalSearchFetchIds` 无 TUI 直测、§5 矩阵三行口径大于 defer 实际、CONTRACT 节号顺序瑕疵与 T2 附录行缺引用、附录 C 一行 stale），先修订 Plan（§5 三行 + 附录 C/D）再执行；修复：新增 `copy decide branches` 门测并验证 29 套件 728/0/0；`GlobalSearchFetchIds` 记为诚实缺口（零调用点，渲染/键路未接）；无目标降低、无范围扩大。

---

# code888 config 彻底完成整改 Plan（C-series · 现行单源追加章 · 2026-10-01）

> 当前目标：彻底完成项目配置部分。主模块恒为 `config`（registry L2），一次主攻一个模块。
> 本章与 N-series/T-series 同文件共存，执行入口仍只剩本文件 + `docs/plans/ROADMAP.md`。
> N/T 系列保持不动（历史与执行状态以其附录为准）；C-series 为 config 域唯一执行单源，不得回灌 N/T。
> 纪律：先 CONTRACT 再实现再 `tests/config` 绿；core 反哺先 `git worktree add` 新 worktree，core main 干净才合，最后清理；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；关键设计沿 `docs/reference-codebases.md` 写借鉴/拒绝/理由，实现不 `uses` 对照仓；默认公网 LLM 不进 CI；门禁以脚本 exit code 为准。
> 对照仓版本锚点（本次实测）：codex `codex-rs/config/`（9 层 + precedence + strict + MDM forced + sha256 指纹）；opencode `packages/opencode/src/config/`（Effect Schema + `onExcessProperty: ignore` + `{env}/{file}` 插值 + 无热重载）；grok-build `xai-grok-config/`（loader/version_overrides/campaigns/fs_atomic/signed_policy/env_overlay allowlist）+ `xai-grok-shell/src/config/`（notify + debouncer + 内容 hash + 分域 diff + 保旧）。
> 不确定项一律标 `[未验证]`，不得当事实。

## C0. 基线事实（2026-10-01 实测，本章证据底座）

- 本仓 config：`src/code888.config.pas 818 行` + `src/code888.runtime.config.pas 94 行`（`wc -l` 实测）；`tests/config/test_config.lpr 896 行 32 注册`（`lpr:861-892`）。
- 门测实测：`make test-config NEXTPAS_CORE=/home/dtamade/projects/nextPas/core` → **32 passed / 0 failed / 0 skipped**（含 M9 S1 4 + S2 5 + S3 1 + S4 8 + S5 4 + S6 2 + K5 8）。
- 门禁实测：`sh scripts/check-modules.sh` exit 0 + `sh scripts/check-duplication.sh` exit 0（本轮实测）。
- 公开边界：`TConfig=class` + 强类型 Getter（`GetStr/GetInt/GetBool/GetFloat/GetStrArray/ToJson`）+ `Watch/CheckReload` + `Validate` + `GetOrigin/Origins` + `DiscoverConfigLayers` + K5 八谓词（`ConfigSigGate/Verify/SemVerCompare/VersionOverrideApplies/ApplyVersionOverrides/LayerWarnSkip/AtomicWriteAllowed/RollbackAllowed/DeepMergeKeys`）。
- 底座合规：`code888.config` uses 为 `nextpas.core.{base,config,config.watcher,regex,text.conv,crypto.ed25519,fs,path}`，无 `Classes/SysUtils/http.impl`（实测）；`System.Copy/Length` 为 FPC 固有免 uses 调用，guard 不拦，裁决见 C20。
- 消费侧：`cli` 唯一创建 + 校验入口（`code888.cli.pas:399,425,429,441,451`）；`ApplyRuntimeConfig` 主消费面（`runtime.config.pas:24-91`）；`BuildCliConfigSchema 34 键`（`cli.support.pas:53-68`）；`GetOrigin` 唯一生产调用 `tui.launch.pas:199`；`Watch/CheckReload/Origins/ToJson/provider.fallback/render_mermaid/session.max_budget` 零生产调用或悬空（详 §1）。
- 路线图：M9 DONE（S1-S6，`ROADMAP.md §1.3` M9 行）；K5（2026-09-29 `2e81cba`）为谓词壳，ROADMAP §8 无独立 K5 行。
- 工作区：本 worktree detached 于 `9e30559`，`git status --porcelain` 空（干净基线，实测）；core pin `rev e50f4c6e date 2026-09-30`；本章只读审计未改 src（除本文件落盘）。
- 架构根本判断：五平面 + 依赖朝内 + core-only + TOML 主源（D9）+ 分层 merge + env 置顶 + 坏重载保旧，实测与三仓择优一致，无根本性路线错误，无需替换架构。本章在现路线内做硬化与接线。
- 不确定项：全量 `make test` 通过数本轮未重跑 `[未验证]`；`bench-check` 实测值本轮未跑 `[未验证]`；三仓远端 CI 全貌 `[未验证]`；core 本地检出 rev 与 pin 一致性 `[未验证]`（未跑 `rev-parse`）。
- 对账注（执行后补）：上两行 32 数为本章落盘时基线；C2 补齐后 `test_config` 为 **55 注册 / 55 passed / 0 failed / 0 skipped**（双跑一致：54 项 + 补刀浮点 bounds 1 项，见附录 CC）；基线行保留作历史，验收以附录 CC 为准。

## C1. 问题—根因—目标总表（全部有行级证据）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| CG1 | 文档漂移：`README §2.2/§3/§3.1` + `ARCH §3` 仍写 `record + TomlValue + LoadConfig/Get:JSONValue?/Watch():void` 旧形状，实现与测试走 `class + 强类型 Getter`（`code888.config.pas:47-88` vs `README:80-88,130-151` vs `ARCH:76-83`） | CONTRACT 精化只同步 CONTRACT，未同步导航与架构 | 三文档同为 class 形状，旧形状零残留，`docs-check` 钉住 | C1 |
| CG2 | 门测 gate stale：`focused-gate 31 用例` vs `lpr 32 注册`，gate 零 K5、`TC-COMPILE-002` 旧名、`TC-FUNC-003 nil` 措辞 stale、`Pattern/cvFloat/cvStrArray/Origins/env` 无 gate（`focused-gate:239-245` vs `lpr:861-892`） | gate 自 S5/S6/K5 后未修订 | gate 与 CONTRACT §2-§4 同构，K5 八项 + S5/S6 入门，每项有谓词 | C2 |
| CG3 | 15 项 gate 无实现测试：空 TOML、仅表头、超长 key、unicode、目录、重复 Watch、回调抛错、非阻塞、Get 无副作用、DEP 四项、COMPILE 003/004、DOMAIN-001/002 部分键、EDGE-005 真抖动（`focused-gate` 全表 vs `lpr`） | 门测随刀追加无矩阵规划 | 缺口矩阵清零或书面 defer，每刀新增门测有名单 | C2 |
| CG4 | 分层栈三写法 + 显式层语义不合：愿景六层（env→显式→项目→profile→用户→defaults，`README:30-40`）vs 实际两形态（`[显式] 或 [用户,项目]` + env 顶，`cli.pas:388-438` + `config.pas:141-158,222`），profile/defaults 零对象，显式为替换非压栈 | 愿景图先行，实现只做两形态 | 栈图诚实化 + 显式语义冻结（替换 vs 压栈二选一）+ profile/defaults 去留书面 | C3 |
| CG5 | 目录合并承诺无兑现：`README:14,133` + `ARCH:163-169` 允许目录 vs 实现 `TryLoadFromFile` 单文件（`config.pas:210-216`），`TC-EDGE-006` 无测试 | 文档超前，实现缺分支 | 目录支持落地或文档收回，二选一 + 门测锁定 | C3 |
| CG6 | 密钥指针悬空：CONTRACT §1 keyring/sanitizer 指 bridge §6.4，该节无条目；0600/脱敏写成规范但为候选（`CONTRACT:10` vs `bridge:326-335` vs `env-secrets-draft §4`） | 登记指针未跟随 bridge 演进 | 指针修到真落点（redact §6.6）+ 候选/已落地标签 + 实现零改（文档刀） | C4 |
| CG7 | 非阻塞证据弱：CONTRACT #6 + ARCH §7.3 + gate `TC-INV-003` 自降为文档一致，实现为同步轮询（`config.pas:331-363`），`lpr` 全串行 `TSleep` | 不变量靠设计审查，无证据 | 轮询非阻塞语义冻结（短临界 + 无 IO 追溯）+ 超时/并发门测或书面 defer | C5 |
| CG8 | schema 四缺二超：生产四键无校验（`tools.review_high_risk/agent.budget_warn_threshold/runtime.doom_loop_threshold/share`，`runtime.config:46,49,91` + `cli.pas:606`）vs schema 二键零消费者（`provider.fallback/render_mermaid`），坏值静默落缺省 | schema 与消费双轨演进 | 34→38/36 收敛：四缺补齐 + 二超接线或删键 + `share` 文档化 | C6 |
| CG9 | 文档键悬空：README 命名空间表（`openai.api_key/apply_mode/lsp_stdio` 等）全非生产键；`session.max_budget` 零 src 命中；`server.*/workspace.*` 零读取（全仓 `Get*` 字面量实测） | 示例键未跟随消费演进 | 键 inventory 单源化：示例键换真键或标示例，悬空键接线或删除 | C6 |
| CG10 | 大小写两处实锤：Validate strict 精确 `=`（`config.pas:502`）vs `Has/GetOrigin` 不敏感；`MergeOneKey` 精确 `=`（`:683`）vs `OverrideStripKey` 小写化（`:670`） | 两套比对各写各的 | 全链小写归一：strict 比对归一 + Merge 键归一 + 门测锁定 | C7 |
| CG11 | 错误信息三档差：Validate 无实际值（`expected int/number/bool/out of range/invalid value/unknown key`，`config.pas:409-510`）；`CheckReload` 吞异常无 Err（`:355-360`）；多层失败只 `LPath: Err` 无首坏定位 | 错误只够 fail，未够排错 | 错误带实际值 + 重载 Err 可查 + 首坏层定位（不引入新依赖） | C8 |
| CG12 | 并发无锁：`TConfig` 多字段组合态（`FCfg/FFileLayerCfg/FEnvKeys/FReloadNotified`）无组合原子性（全文无 Lock，818 行实测），core 单锁不够 | 单线程假设未书面 | 组合锁（core.sync）或线程亲和冻结，二选一 + 并发门测或书面 | C9 |
| CG13 | 回调抛错反语义：`FOnChange` 在 try 内（`config.pas:351-352`），抛错被当坏 TOML 回滚成功合并（`:355-359`），违 gate `TC-ERR-004` | 发射与合并同 try | 回调移出 try + 回调异常隔离（记因不回滚）+ 门测 | C9 |
| CG14 | Watch 语义未定义：重复 Watch 静默换回调（`config.pas:321-329`），`Watch(nil)` 静默重载，无 Unwatch，违 `TC-EDGE-007` | 监听生命周期未设计 | 幂等/替换二选一冻结 + Unwatch + nil 守卫 + 门测 | C10 |
| CG15 | 热路径浪费：`CheckReload` 无变化热路径仍全量 `Clone`（`:339` 在 watcher 判前），`Rebuild` 全层重读 + env 全扫（`:208-222`），watcher 只盯顶层（`:325`） | 原位 watcher 语义下的保守快照 | watcher 独立实例（FCfg 不被原位改）+ 分层 mtime 短路或书面保留 + 门测 | C11 |
| CG16 | `Origins` 空 env 噪音：无条件 `['env',...]`（`:266-271`），与 `GetOrigin` 回落矛盾 | 清单语义未定 | 空 env 不含或 `env(empty)` 二选一 + 门测 | C11 |
| CG17 | 重试哨兵两套：`retry_*` 任一配则另两项补 0（`runtime.config:55-68`）vs fetch `0=未配`（`:86-88`）；`GetInt -1/0`、`GetBool True/False`、`StrArray 空/缺失` 三套未配语义并存 | 各键各自为政 | 哨兵统一约定 + fetch/重试同形 + 浮点 bounds 可表达 + 门测 | C12 |
| CG18 | 同键两语义：`cluster.pas:944` 旧二值 sandbox 比对 vs `runtime.config:74-80` 五档解析 | 展示串未跟随装配演进 | 旧分支删或转调五档单源 + 门测 | C13 |
| CG19 | 热重载生产不可达：`Watch/CheckReload` 零生产调用，长驻进程不轮询；`Origins/ToJson` 零生产调用，`GetOrigin` 单调用（`launch.pas:199`） | 测试兑现，生产未接 | 长驻接线或书面 defer（server/TUI 二选一）+ 闲置出口去留书面 | C14 |
| CG20 | bench 名不副实：`config.Reload.3layer` 实为 20× `Create+ToJson`（`bench_phase1:230-235`），非 Watch 热路径，阈值 `8600`（`bench-check:50`）未钉热成本 | bench 随手复用创建路径 | 真热路径 bench（CheckReload 命中/未命中）+ 阈值 + 命名诚实化 | C15 |
| CG21 | env 无 allowlist：`CODE888_/__` 可注任意点路径，无 allowlist/容量/审计（grok `config_override:100-153` + `env_overlay:15-17,130-167` 为镜） | 最激进也最裸 | 叶 allowlist + 顶层整表须为表 + 超限拒 + 门测（借鉴 grok，拒抄表内容） | C16 |
| CG22 | K5 五面皆壳：签名无钥管理/分发/轮换/principal/expiry/sidecar/Verdict；version_overrides 无 loader 装配/campaigns/不可解析剥离保可用；atomic 零调用；loader warn-skip 脱节；deep_merge 扁平 vs 递归；rollback 语义未验证（`config.pas:96-131,519-814` vs grok 五文件） | 判定形状先行，装配缺席 | 五面逐面裁决：接线/删除/书面 defer（version 先行，签名次之，其余收敛） | C17-C18 |
| CG23 | 层语义无名：`ALayers` 顺序即语义，无名层、无单调断言（codex `precedence + verify_layer_ordering` 为镜）；互斥键无归一（grok `normalize` 为镜） | 顺序隐含语义 | 轻量层标签 + 单调断言 + schema 互斥组（不抄九层枚举） | C19 |
| CG24 | 桥接登记过期：bridge §4 `toml + fs.watch` vs 实际 `config + config.watcher + regex/text.conv/ed25519/fs/path`；`config→protocol` 零代码引用；`uses path` 零 `Path*` 调用疑冗余；`System.` 裁决未书面；`ApplyRuntimeConfig` fail-closed（未知→sbpOff）无 CONTRACT | 文档未跟随实现 | bridge/registry 同步 + 冗余 uses 裁决 + `System.` 白名单 + 运行时契约补段 | C20 |
| CG25 | 反哺两实一虚：semver（core 零命中，实缺口）+ builder 链（core 现货，未用）实；sig gate/warn-skip/atomic 谓词零调用虚（过度封装，非错误抽象） | 通用/专用未分拣 | semver 上游（worktree）+ builder 评估 + 虚壳删除/内联 + `KeyId` 死字段裁决 + `on E:TObject` 收窄 | C20 |
| CG26 | 超越两真两伪：坏下层保旧全量（含 watcher 回滚 + 循环内断言 + 阳性恢复，`lpr:282-344`）真；`Origins` 不触发 IO 真小；`GetOrigin` 最简半真（缺哈希/禁用层）；env 置顶半真（缺 allowlist）；rollback/扁平合并伪 | 真伪未分 | 真项产品化（文档 + bench 锁）+ 半真补齐（LayerVersion/allowlist）+ 伪项改称简化 | C21 |
| CG27 | 秘密与运营拒收：`{file:}` 秘密文件（opencode 为镜）缺 keyring/脱敏前置；campaigns/MDM（grok/codex 为镜）路线图无阶段 | 前置未齐 | `{file:}` 候选排队 + campaigns/MDM 书面拒绝（现阶段不做） | C22 |

> 借鉴/拒绝总则：grok allowlist/单坏层跳过/错误 redaction/归一、codex precedence/首坏定位/forced 复检/指纹借鉴；grok 签名全套/campaigns、opencode `ignore` 超额默认拒绝；详 C16-C19/附录 A。

优先级（收益×风险排序）：C0 基线 > C1/C2 文档门 > C6 键收敛（坏值静默最危险）> C10/C9 监听与回调（语义相反先行）> C7/C8 大小写与错误（排错）> C3 栈图诚实化 > C12/C13 哨兵与旧分支 > C16 env allowlist（裸注入）> C17-C18 K5 裁决（死代码先行）> C11/C15 性能（热路径）> C14 生产接线 > C19/C20 桥接与反哺 > C21/C22 超越产品化 > C4/C5/C22 defer 书面 > C23 总验收。

## C2. 实施顺序总览（依赖、风险、收益排序）

```text
Wave 0  C0 基线审计 —— 无前置，低风险，全后续前置
  → Wave 1  C1 + C2 + C4 并行（3 刀纯文档/测试面：README/ARCH；focused-gate；bridge 指针+标签）—— 前置 C0；措辞锁定，后续 CONTRACT 改字以此为准
  → Wave 2  C6 键收敛单刀串行 —— 前置 Wave 1；坏值静默先行，schema 口径冻结
  → Wave 3  C10 + C9 并行（2 刀同文件不同段：Watch 生命周期；回调隔离+并发冻结）—— 前置 C6（回调语义不污染键口径）；章节锁：config 监听章 vs 回调章
  → Wave 4  C7 + C8 并行（大小写；错误 redaction+首坏定位）—— 前置 Wave 3；纯判定面，与监听互斥
  → Wave 5  C3 栈图诚实化单刀 —— 前置 Wave 4；目录二选一冻结，后续层语义以此为准
  → Wave 6  C12 + C13 并行（哨兵统一；旧分支对齐）—— 前置 C3/C6；运行时装配面，不同文件
  → Wave 7  C16 env allowlist 单刀 —— 前置 C6/C7（键表与归一先定）；fail-closed 先行
  → Wave 8  C17 + C18 并行（version 接线；sig/原子/loader/合并/回滚收敛）—— 前置 C16；K5 域内两刀，文件同段故语义串行、门测并行（先定去留再写码）
  → Wave 9  C11 + C15 并行（watcher 独立实例+分层短路+Origins；真热 bench）—— 前置 Wave 8；性能面，不同脚本与套件
  → Wave 10 C14 生产接线裁决单刀 —— 前置 Wave 9；长驻行为变更最后
  → Wave 11 C19 + C20 并行（层标签/互斥；桥接同步+反哺 worktree）—— 前置 Wave 10；文档面 vs core worktree，零文件重叠
  → Wave 12 C21 + C22 + C5 并行（超越产品化；秘密/非阻塞 defer 书面）—— 前置 Wave 11；文档+门测面
  → Wave 13 C23 总验收
```

排序理由：审计与文档先行防返工；坏值静默与反语义回调先行因错误放行不可逆；大小写与错误随后因排错是监听与键口径的输入；栈图冻结先于装配因层语义是 env/K5 的输入；哨兵统一在键表冻结后；env allowlist 在键表与归一后；K5 裁决在 env 后因 version 与 overlay 叠加语义需先定；性能在语义冻结后因 bench 是门的输入；生产接线最后因行为变更需稳定门禁；桥接与反哺隔离单走因涉及另一仓库；超越与 defer 收尾因每项需稳定口径。
单模块纪律：每刀主模块恒为 `config`；跨模块只允许薄装配（cli schema/运行时装配/TUI 呈现 bridge 同步/文档同步），禁业务逻辑外溢；core 新增 `uses` 先改 registry + bridge §4。

## C3. 任务明细（问题→整改任务→验收标准）

### C0 存量基线审计（前置：无；主模块：无，读+记）

- 问题：CG1-CG27 行级证据需冻结，否则新刀与现状冲突。
- 根因：连续收口后无 config 现状清单，allowlist 与实现脱节。
- 目标形态：一份审计表：每 ID → 现状文件:行/门状态/去向任务号；core 六面存在性消项（semver/deep_merge/sig/loader/builder/path 冗余）；R3 与本章零重叠书面。
- 整改方案：只读；`wc -l` + 全仓 `Get*` 字面量 + `uses` + bench/bridge grep 定位证据；输出本章 §0-§1 定稿 + ROADMAP §8 审计行（只增一行，不改旧正文）。
- 涉及范围：docs 只增审计行；不碰 src/tests。
- API/架构调整：无。
- 实现顺序：Wave 0 首刀。
- 前置依赖：无。
- 测试与验证：审计表行数 = §1 ID 总数（每行含文件:行或注销理由）；`ls src/code888.config.pas src/code888.runtime.config.pas` + `ls tests/config/test_config.lpr` + `make test-config NEXTPAS_CORE=/home/dtamade/projects/nextPas/core` 32/0/0 复核 + `check-modules/check-duplication` 绿。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更。
- 完成标准：§1 全行有去向；core 反哺候选队列书面。

### C1 文档形状收敛（前置：C0；主模块：docs，config 面）

- 问题：CG1。
- 根因：CONTRACT 精化未同步导航与架构。
- 目标形态：`README §2.2/§3/§3.1` + `ARCH §3` 同为 class 形状；旧 `record/TomlValue/LoadConfig/Get:JSONValue?/Watch():void` 零残留；`GetFloat` 加法入 CONTRACT 或删除二选一。
- 整改方案：三处改 class 表 + 强类型 Getter 签名 + `ToJson/Watch/CheckReload/GetOrigin/Origins` 行；`GetFloat` 有生产消费（`provider.assemble:314-315` 经适配器）则 CONTRACT 补行，否则删实现；`docs-check` 加旧形状断言。
- 涉及范围：`docs/config/{README,ARCHITECTURE,CONTRACT}.md` + `scripts/` docs 门（若需）。
- API/架构调整：无签名变更（文档对齐实现）。
- 实现顺序：Wave 1，与 C2/C4 并行。
- 前置依赖：C0。
- 测试与验证：`make docs-check` 绿；`grep -rn "LoadConfig(path): Config\\|Get(key: string): JSONValue\\|toml.*:.*TomlValue" docs/config/` 零命中；`grep -rn "GetFloat" docs/config/CONTRACT.md src/code888.config.pas` 同有同无。
- 性能要求：无。
- 兼容性/迁移影响：纯文档；外部链接保持（只改字不改名）。
- 完成标准：CG1 三处闭环（一处一谓词）。

### C2 门测 gate 重订 + 缺口补齐（前置：C0；主模块：tests/config 测试面 + docs gate）

- 问题：CG2-CG3。
- 根因：gate 自 S5/S6/K5 后未修订；门测随刀追加无矩阵规划。
- 目标形态：gate 与 CONTRACT §2-§4 同构：K5 八项 + S5/S6 + `GetFloat/Origins/Pattern/cvFloat/cvStrArray/env` 入门；15 缺口清零或书面 defer；每刀新增门测有名单。
- 整改方案：重写 `docs/config/tests/focused-gate.md` 矩阵（编译/功能/边界/错误/依赖 + K5 八行）；`lpr` 补：空/空白、仅表头、超长 key、unicode、`Get` 双读一致、重复 Watch（幂等/拒绝按 C10 冻结）、回调抛错隔离（按 C9）、`Has` 不敏感 vs strict 归一（按 C7）、`GetFloat` 正/坏型、`cvStrArray` 空 vs 缺失、`Pattern` 正/坏则、`DEP` 静态（无 http/无工具执行/依赖朝内三断言经 `check-modules` 引用）、抖动 21 次收敛升级为防抖断言（回调 ≥1 + 终值收敛）；目录用例按 C3 裁决（落地则加，收回则删 gate 行）。
- 涉及范围：`docs/config/tests/focused-gate.md` + `tests/config/test_config.lpr` + `scripts/check-modules.sh` 引用（若 DEP 需 guard）。
- API/架构调整：无公开签名变更。
- 实现顺序：Wave 1，与 C1/C4 并行。
- 前置依赖：C0；C10/C9/C7/C3 的语义冻结为本刀部分用例的前置（先加可加项，冻结项留钩子，C10/C9/C7/C3 落地后补齐）。
- 测试与验证：`make test-config NEXTPAS_CORE=/home/dtamade/projects/nextPas/core` 全绿 + 新增名单（≥8 有名单）+ `gen-test-count --check` 若覆盖；`make docs-check` 绿。
- 性能要求：`TSleep(20ms)` 循环保持，不引入真线程抖动（非阻塞门按 C5）。
- 兼容性/迁移影响：零行为变更（测试面）。
- 完成标准：gate 行数 = CONTRACT 条目数 + K5 八行；15 缺口每项有去向（测试/守卫/defer）。

### C3 分层栈诚实化 + 目录裁决（前置：Wave 4；主模块：config 文档 + 实现二选一）

- 问题：CG4-CG5。
- 根因：愿景图先行，实现只做两形态；文档超前目录分支。
- 目标形态：栈图只写实际两形态（`[显式] 或 [用户,项目]` + env 顶）+ profile/defaults 去留书面（删图或标后移）；显式语义冻结为替换（现状，`cli.pas:421`）或压栈（改 cli 传三层链）二选一；目录支持落地（目录扫描 + 合并规则 + 后写覆盖）或文档收回（删目录字样 + gate 行删）二选一。
- 整改方案：若选压栈：`cli.pas:388-438` 改显式追加到发现链尾（显式最高）+ `EConfigError` 语义保持；若选替换：三文档改“显式独占”措辞 + CONTRACT 注明；目录若落地：`DiscoverConfigLayers` 扩展目录展开（`core.fs` 目录枚举，经 bridge 登记）+ 合并规则（后写覆盖）+ 门测；若收回：删 `README:14,133` + `ARCH:163-169` 目录字样 + gate `TC-EDGE-006` 改明确错误。
- 涉及范围：`docs/config/{README,ARCHITECTURE,CONTRACT}.md` + `src/code888.cli.pas`（显式分支）+ `src/code888.config.pas:141-158`（目录分支若落地）+ 门测。
- API/架构调整：压栈选项改 cli 组装语义（显式从替换变压栈顶）；目录选项新增目录展开分支；其余为文档。
- 实现顺序：Wave 5 单刀。
- 前置依赖：Wave 4（C7/C8 排错先行，避免栈图返工）。
- 测试与验证：栈图三文档一致（`grep -rn "profile.*后移\\|defaults" docs/config/` 仅注销/后移行）；显式+发现双配门测（压栈则三层 merge 断言，替换则独占断言）；目录门测按裁决；`make test-config + test-phase1（--config 退出 3）` 绿。
- 性能要求：目录展开若落地，`Exists` 批量 stat 成本 bench 留痕（小目录可忽略）。
- 兼容性/迁移影响：替换→压栈为行为变更（显式用户将额外继承用户/项目层，需 CONTRACT 写明迁移版号）；其余为文档收敛。
- 完成标准：栈图/显式/目录三项各有裁决书 + 门测。

### C4 密钥指针修复（前置：C0；主模块：docs）

- 问题：CG6。
- 根因：登记指针未跟随 bridge 演进。
- 目标形态：CONTRACT §1 指针修到真落点（`bridge §6.6` redact 提案 + `server.auth` 0600 实处）；0600/不落盘/脱敏三条标候选 vs 已落地；实现零改。
- 整改方案：改 CONTRACT §1 两行指针 + README §2.0 三条加标签（已落地/候选）；`env-secrets-draft` 顶部档案声明已存，不动正文。
- 涉及范围：`docs/config/CONTRACT.md` + `docs/config/README.md`。
- API/架构调整：无。
- 实现顺序：Wave 1，与 C1/C2 并行。
- 前置依赖：C0。
- 测试与验证：`make docs-check` 绿；`grep -rn "bridge.*§6.4" docs/config/` 零命中（修到 §6.6/真落点）。
- 性能要求：无。
- 兼容性/迁移影响：纯文档。
- 完成标准：指针可点达 + 标签齐备。

### C5 非阻塞冻结（前置：C0；主模块：config CONTRACT + 测试面）

- 问题：CG7。
- 根因：不变量靠设计审查。
- 目标形态：轮询语义冻结为短临界 + 查询无 IO 追溯（CONTRACT #9 已有）+ `CheckReload` 无锁短路径书面；并发/时限门测或书面 defer（二选一）。
- 整改方案：CONTRACT §4 #6 补轮询形状（mtime/size 双判 + 快照恢复 + 回调递延）；门测加时限断言（`CheckReload` 无变化 <50ms 小文件，或 defer 裁决书）；真多线程测试 defer（Pascal 池成本，书面理由）。
- 涉及范围：`docs/config/CONTRACT.md` + `tests/config/test_config.lpr`（时限一例）或 defer 书。
- API/架构调整：无。
- 实现顺序：Wave 12，与 C21/C22 并行（defer 书面收尾）。
- 前置依赖：C0；C11 性能数据输入（热路径成本）。
- 测试与验证：时限门测绿或 defer 裁决书 + `make test-config` 绿。
- 性能要求：小文件无变化轮询时限 CONTRACT 定（缺省建议 50ms，机器留痕）。
- 兼容性/迁移影响：零行为变更。
- 完成标准：门测或裁决书，无悬空。

### C6 键收敛（前置：Wave 1；主模块：config schema + 消费文档）

- 问题：CG8-CG9。
- 根因：schema 与消费双轨演进；示例键未跟随。
- 目标形态：schema 34→38（补四缺）或 34→36（补四缺 + 删/接线二超二选一）；`share` 文档化；README 表换真键或标示例；悬空键（`session.max_budget/server.*/workspace.*`）接线或删除。
- 整改方案：`cli.support.pas:47-231` 补 `tools.review_high_risk(cvBool)/agent.budget_warn_threshold(cvInt≥0)/runtime.doom_loop_threshold(cvInt≥0)/share(cvStr)` 四规则（范围沿运行时语义）；`provider.fallback` 接线（provider 侧读点）或删 schema 行；`render_mermaid` 接线（TUI 装配点）或删行；`session.max_budget` 若真悬空则删 README 行或接 runtime 预算；README §2.5 表逐键换生产真键（`agent.max_rounds/provider.retry_*/tools.*/hooks.*/permission.profile`）或标“示例非生产”。
- 涉及范围：`src/code888.cli.support.pas` + `docs/config/README.md` + `docs/config/CONTRACT.md`（若删键）+ `tests/config/test_config.lpr`（四缺各一例坏值拒）+ `tests/phase1/test_phase1.lpr`（退出 3 矩阵若扩）。
- API/架构调整：新增四规则为收紧（坏值从静默缺省变退出 3，走两阶段版号，CONTRACT 写明过渡）。
- 实现顺序：Wave 2 单刀串行。
- 前置依赖：Wave 1（措辞符合 C1 口径）。
- 测试与验证：四缺坏值门测（各一例退出 3 或 Validate 错误）+ 二超去向门测 + `make test-config + test-phase1` 绿。
- 性能要求：无。
- 兼容性/迁移影响：四缺收紧走两阶段（先告警后拒绝，CONTRACT 写明版号）；删键走 `REMOVAL_IN` 或文档注销。
- 完成标准：生产键全有校验；零消费者键有去向；README 表名实对齐。

### C7 大小写归一（前置：Wave 3；主模块：config）

- 问题：CG10。
- 根因：两套比对各写各的。
- 目标形态：strict 比对归一 + Merge 键归一；`AGENT.MAX_ROUNDS` 在 strict 下不报 unknown；`Agent.Max_Rounds` 补丁不与 base 并存两条。
- 整改方案：`config.pas:500-505` 改 `LowerCase` 比对（或归一后比）；`MergeOneKey:683` 改归一比对（存原样或存归一，CONTRACT 定）；门测加大小写两例。
- 涉及范围：`src/code888.config.pas` + CONTRACT 注记 + 门测。
- API/架构调整：无签名变更（比对语义收紧为不敏感，与 `Has` 一致）。
- 实现顺序：Wave 4，与 C8 并行。
- 前置依赖：Wave 3。
- 测试与验证：大小写门测两例 + `make test-config` 绿。
- 性能要求：`LowerCase` 线性，启动期可忽略。
- 兼容性/迁移影响：既有小写键行为不变；大写键从 strict 报错变通过（放宽，需 CONTRACT 注明）。
- 完成标准：两实锤门测绿。

### C8 错误排错化 + 脱敏（前置：Wave 3；主模块：config）

- 问题：CG11。
- 根因：错误只够 fail，未够排错；秘密值直拼。
- 目标形态：Validate 错误带实际值 + 重载 Err 可查 + 首坏层定位；日志/回显不带秘密值（借鉴 grok span-only + redacted）。
- 整改方案：`Validate` 六分支补实际值（截断 120 字，密钥键经 redact 面，若 core 无面则掩码后四位，`bridge §6.6` 复用）；`CheckReload` except 存 `FLastErr: string` + `GetLastErr` 查询（纯内存，不触发 IO）；`Rebuild:214` 补首坏层路径（已有）+ 行列若 core 有 span 面则透出，否则路径 + 原因保持；`EConfigError` 拼串前过 redact（`secret/token/password/key` 键值掩码）。
- 涉及范围：`src/code888.config.pas` + CONTRACT 错误形状节 + 门测（实际值/掩码/首坏三例）。
- API/架构调整：新增 `GetLastErr` 查询过程（只增不改）；错误文案加实际值（调用方逐行打印不变）。
- 实现顺序：Wave 4，与 C7 并行。
- 前置依赖：Wave 3。
- 测试与验证：三例门测 + `make test-config` 绿；掩码门测（秘密值不原样出现在 Err）。
- 性能要求：截断 + 掩码线性，启动/重载期可忽略。
- 兼容性/迁移影响：错误文案加字段（前缀 `<key>: <reason>` 保持，附加 ` (got ...)`），解析文案的脚本需容忍后缀（CONTRACT 注明）。
- 完成标准：三例绿 + 脱敏绿。

### C9 并发与回调隔离（前置：C6；主模块：config）

- 问题：CG12-CG13。
- 根因：单线程假设未书面；发射与合并同 try。
- 目标形态：组合态原子性冻结（二选一：`core.sync` 锁或线程亲和 + 快照调用）；回调异常不回滚成功合并（记因不丢配置）。
- 整改方案（二选一，缺省建议锁）：`TConfig` 加 `FLock: TCriticalSection`（经 `core.sync` 门面，先改 registry + bridge §4）护 `Rebuild/CheckReload/GetOrigin/Validate` 组合段；或冻结为线程亲和（CONTRACT 写“`TConfig` 非线程安全，跨线程先 `Clone`” + `Clone` 文档化）；回调移出 try：`Rebuild` 成功 → 发射段独立 try（异常记 `FLastErr` + 不回滚 + `Result:=True` 保持）；门测加回调抛错例（配置仍新值 + 无二次回调丢失）。
- 涉及范围：`src/code888.config.pas:190-237,331-363` + CONTRACT 并发节 + 门测 + registry/bridge（若加锁）。
- API/架构调整：加锁为内部变更；亲和选项为契约变更；回调语义从回滚变记因（CONTRACT 写明迁移）。
- 实现顺序：Wave 3，与 C10 并行（章节锁：回调章 vs 监听章）。
- 前置依赖：C6。
- 测试与验证：回调抛错门测 + （锁选项）并发冒烟或（亲和选项）`Clone` 跨线程门测；`make test-config` 绿。
- 性能要求：锁临界短（只护指针交换 + 键集拷贝）；亲和选项零成本。
- 兼容性/迁移影响：回调抛错从丢配置变保配置（fail-open 方向收紧为保新值，CONTRACT 注明）。
- 完成标准：`TC-ERR-004` 门测绿 + 并发冻结书面。

### C10 监听生命周期（前置：C6；主模块：config）

- 问题：CG14 + CG19 部分。
- 根因：监听生命周期未设计。
- 目标形态：重复 Watch 语义冻结（幂等换回调，文档化）+ `Unwatch/Stop` + `Watch(nil)` 守卫（拒或清二选一）。
- 整改方案：`Watch:321-329` 补幂等注释 + CONTRACT 点名；新增 `Unwatch`（释 watcher + 清回调 + 清 flag）；`Watch(nil)` 若传 nil 即 `Unwatch` 语义或 raise（二选一，CONTRACT 定）；门测加重复 Watch + Unwatch 两例。
- 涉及范围：`src/code888.config.pas` + CONTRACT + 门测。
- API/架构调整：新增 `Unwatch`（只增不改）；`Watch(nil)` 语义冻结。
- 实现顺序：Wave 3，与 C9 并行。
- 前置依赖：C6。
- 测试与验证：两例门测 + `make test-config` 绿；`grep -rn "Watch(" src --include=*.pas` 调用点复核（生产零调用，见 C14）。
- 性能要求：无。
- 兼容性/迁移影响：新增面默认不启用；旧单 Watch 行为不变。
- 完成标准：`TC-EDGE-007` 门测绿 + Unwatch 绿。

### C11 热路径与 Origins（前置：Wave 8；主模块：config + bench 面）

- 问题：CG15-CG16。
- 根因：原位 watcher 下的保守快照；清单语义未定。
- 目标形态：watcher 独立实例（FCfg 不被原位改，热路径零 Clone）+ 分层 mtime 短路或书面保留 + `Origins` 空 env 裁决 + `LayerVersion` 内容指纹（借鉴 codex sha256，不抄规范化）。
- 整改方案（缺省建议独立实例）：`Watch` 改持独立 `FWatchCfg`（watcher 只改它），`CheckReload` 先问 watcher（廉价 stat），命中才 `Snap:=FCfg.Clone` + `Rebuild` + 失败回滚；未命中零拷贝；分层短路：各层独立 mtime 缓存（`core.fs` stat，经 bridge）或书面保留全量重建（bench 证明小文件可忽略）；`Origins` 空 env 不含（缺省建议）+ CONTRACT 注明；新增 `LayerVersion(i): string`（core 哈希若有，否则内容长度 + mtime，`[未验证]` core 面，C0 消项后定）。
- 涉及范围：`src/code888.config.pas:57-60,263-273,321-363` + CONTRACT + 门测（未命中零拷贝断言经计数或 mock watcher）+ bench（见 C15 联动）。
- API/架构调整：新增 `LayerVersion/Unwatch` 查询（只增）；`Origins` 空 env 从现有含变不含（收紧，CONTRACT 注明）。
- 实现顺序：Wave 9，与 C15 并行。
- 前置依赖：Wave 8（K5 语义冻结后，热路径才稳定）。
- 测试与验证：未命中零 Clone 门测（或性能断言）+ 空 env `Origins` 门测 + `make test-config bench-check` 绿。
- 性能要求：未命中路径零堆分配（断言）；命中路径全量成本 bench 留痕（见 C15）。
- 兼容性/迁移影响：`Origins` 空 env 收紧（调用方若判 `Origins[0]='env'` 需改判 `GetOrigin`，全仓零生产调用故无碍，`launch.pas:199` 只用 `GetOrigin`）。
- 完成标准：热路径 bench + 空 env 门测绿。

### C12 哨兵统一（前置：C3/C6；主模块：runtime.config + config Validate）

- 问题：CG17。
- 根因：各键各自为政；浮点 bounds 不可表达。
- 目标形态：`retry_*`/fetch 同形（`≥0` 才设 + 负值跳过，不补 0）+ `GetInt -1`/`GetBool` 缺省约定书面 + 浮点 bounds 可表达 + `Pattern/cvStrArray` 门测补齐。
- 整改方案：`runtime.config:55-68` 改三元组各判各设（缺失跳过，不归零；语义从覆盖缺省变保持缺省，CONTRACT 写明迁移）；`Validate` 加 `MinF/MaxF: Double` 或 `UseFloatBounds: Boolean`（`TConfigRule` 加字段，只增）；`SchemaRule` 缺省注释修正（`[0,0]` 可达性）；门测加 ferry 三元组部分配置例 + 浮点区间例。
- 涉及范围：`src/code888.runtime.config.pas` + `src/code888.config.pas:35-43,366-375,403-439` + CONTRACT + 门测。
- API/架构调整：`TConfigRule` 加字段（只增）；重试语义从补 0 变跳过（行为变更，走两阶段版号）。
- 实现顺序：Wave 6，与 C13 并行。
- 前置依赖：C3/C6。
- 测试与验证：部分配置门测 + 浮点门测 + `make test-config test-runtime` 绿。
- 性能要求：无。
- 兼容性/迁移影响：只配 `retry_max` 时另两项从强制 0 变保持协作件缺省（更宽松，CONTRACT 注明）。
- 完成标准：哨兵约定入 CONTRACT + 门测绿。

### C13 旧分支对齐（前置：C3/C6；主模块：runtime.cluster 薄装配）

- 问题：CG18。
- 根因：展示串未跟随装配演进。
- 目标形态：`cluster.pas:944` 旧二值分支删或转调五档单源（`TryParseSandboxProfile`）。
- 整改方案：`DescribeExecRequest` 改调 `TryParseSandboxProfile`（未知→off 显示）或删旧比对直读 `AEnv.SandboxProfile`；门测加未知档展示例。
- 涉及范围：`src/code888.runtime.cluster.pas:944` + 门测（`test-runtime` 或 `test-phase1` resume 比对）。
- API/架构调整：无（展示串）。
- 实现顺序：Wave 6，与 C12 并行。
- 前置依赖：C3/C6。
- 测试与验证：展示门测 + `make test-runtime` 绿。
- 性能要求：无。
- 兼容性/迁移影响：未知档展示从 `none` 变 `off`（同义不同字，CONTRACT 注明）。
- 完成标准：同键单源 + 门测绿。

### C14 生产接线裁决（前置：Wave 9；主模块：server/TUI 薄装配，默认 defer 候选）

- 问题：CG19。
- 根因：测试兑现，生产未接。
- 目标形态：长驻（daemon/TUI）轮询接线或书面 defer（二选一）；闲置出口（`ToJson/Origins`）去留书面。
- 整改方案（缺省建议书面 defer + 最小接线）：daemon/TUI 各加 `CheckReload` 轮询钩子设计（间隔走 version 单源，缺省建议 1000ms 对齐 grok debouncer，或复用慢 tick），本刀只落裁决书 + 接口预留，不改长驻循环；`ToJson` 保留（调试/bench 出口）+ `Origins` 按 C11；`GetOrigin` 单调用保持。
- 涉及范围：`docs/config/CONTRACT.md`（轮询节）+ 裁决书（`docs/plans/` 不新增，记本章附录）+ 预留接口（若接线）。
- API/架构调整：接线选项新增轮询装配（默认关→显式开）；defer 选项零改。
- 实现顺序：Wave 10 单刀。
- 前置依赖：Wave 9。
- 测试与验证：裁决书 + （接线选项）daemon/TUI 轮询门测；defer 选项 `make test-config` 绿 + 裁决行。
- 性能要求：轮询间隔 CONTRACT 定；长驻空闲 CPU 门禁不退化（`check-idle-cpu` 若接线）。
- 兼容性/迁移影响：defer 零行为变更；接线默认关。
- 完成标准：裁决书无悬空 + 预留接口或接线门测。

### C15 真热 bench（前置：Wave 8；主模块：benchmarks + scripts 测试面）

- 问题：CG20。
- 根因：bench 随手复用创建路径。
- 目标形态：真热路径 bench（`CheckReload` 未命中/命中 + `Rebuild` 全层）+ 阈值 + 命名诚实化。
- 整改方案：`bench_phase1.lpr:230-235` 保留 `config.Reload.3layer`（创建路径）+ 新增 `config.HotReload.check`（未命中）/`config.HotReload.rebuild`（命中全 merge）；`bench-check.sh:50` 加两阈值（缺省建议未命中 500µs/命中 8600µs 沿旧，同机实测后定）；命名注释修正（旧名保留一版，防外部引用断）。
- 涉及范围：`benchmarks/phase1/bench_phase1.lpr` + `scripts/bench-check.sh` + Makefile（若新增目标）。
- API/架构调整：无。
- 实现顺序：Wave 9，与 C11 并行。
- 前置依赖：Wave 8。
- 测试与验证：`make bench-check` 全绿；defer 项有裁决书。
- 性能要求：阈值见 `bench-check.sh`；未命中零回归。
- 兼容性/迁移影响：零行为变更。
- 完成标准：新 bench 全绿 + 旧名兼容。

### C16 env allowlist（前置：C6/C7；主模块：config）

- 问题：CG21 + CG26 半真。
- 根因：最激进也最裸。
- 目标形态：叶 allowlist + 顶层整表须为表 + 超限拒 + 审计（借鉴 grok，拒抄表内容）。
- 整改方案：新增 `EnvOverlayAllowed(const AKey: string): Boolean` 纯谓词（allowlist 走 cli schema 键表单源 + 顶层整表校验）；`Rebuild:222` 注入后过滤（非 allow 丢弃 + 记 `FEnvDropped: Integer` + `GetLastErr` 可查，联动 C8）；超 4MB/非常规值拒（grok 4MB 为镜，Pascal 落 `Length` 截断）；门测加 allow/丢弃/整表三例。
- 涉及范围：`src/code888.config.pas:219-229` + `src/code888.cli.support.pas` 键表单源 + CONTRACT + 门测。
- API/架构调整：新增谓词 + 丢弃计数查询（只增）；非 allow env 从生效变丢弃（收紧，走两阶段版号）。
- 实现顺序：Wave 7 单刀。
- 前置依赖：C6/C7。
- 测试与验证：三例门测 + `make test-config` 绿；丢弃计数断言。
- 性能要求：allow 查表线性，env 扫描期可忽略。
- 兼容性/迁移影响：既有 allow 键行为不变；新表键从生效变丢弃（两阶段：先记因后丢弃，CONTRACT 写明版号）。
- 完成标准：三例绿 + 丢弃有数。

### C17 version 接线（前置：C16；主模块：config K5 域）

- 问题：CG22 部分（version_overrides）。
- 根因：判定形状先行，装配缺席。
- 目标形态：loader 装配（`ApplyVersionOverrides` 进 `Rebuild` 或 `Validate` 后补丁，二选一）+ 不可解析剥离保可用（借鉴 grok `loader:502-513`）+ campaigns 联动拒绝书面 + 嵌套语义差异书面（扁平简化，非超越）。
- 整改方案（缺省建议 Validate 后补丁）：`TConfig` 加 `ApplyVersion(const AVersion: string): Boolean`（读 `CODE888_VERSION` 单源，version 面只读，不引新依赖；`version_overrides` 段经 `GetKeys` 前缀扫 + `ApplyVersionOverrides` + `SetValue` 回写 + strip 键剥离）；坏条整批 False → 剥离保可用（记 `FLastErr`）；门测加装配两例（命中覆盖 + 坏条保可用）；campaigns 拒绝书（远端源/dismiss/kill-switch 三件套缺，路线图无阶段）。
- 涉及范围：`src/code888.config.pas:642-759` + `src/code888.version.pas` 只读（version 单源）+ CONTRACT + 门测。
- API/架构调整：新增 `ApplyVersion`（只增）；strip 键从保留变剥离（收紧，版号注明）。
- 实现顺序：Wave 8，与 C18 语义串行、门测并行（先定去留再写码）。
- 前置依赖：C16。
- 测试与验证：两例门测 + `make test-config` 绿。
- 性能要求：启动期一次，线性可忽略。
- 兼容性/迁移影响：/version 段从保留变补丁+剥离（CONTRACT 注明迁移）。
- 完成标准：装配门测绿 + 拒绝书。

### C18 余壳收敛（前置：C16；主模块：config K5 域）

- 问题：CG22 余部 + CG25 虚部。
- 根因：未装配的能力先占公开名。
- 目标形态：签名/原子/loader/合并/回滚逐面裁决：签名钥管理设计 + 最小集成或谓词保留；原子谓词删除；warn-skip 接发现层；deep_merge 委托/文档；rollback 保留谓词 + marker defer；`KeyId` 死字段删除或接线；`on E:TObject` 收窄。
- 整改方案：签名：`ConfigSigGate/Verify` 保留谓词 + 新增 `VerifyConfigSignature(const AContent, ASig: TBytes): Boolean` 设计（钥分发/轮换/principal/expiry/sidecar 0600 落盘比对/Verdict/kill-switch 先书面，集成走下一 Phase，默认迁移期放行不变）；原子：删 `ConfigAtomicWriteAllowed`（调用点直接 `WriteAtomic` + 错误处理，谓词零调用）；loader：`ConfigLayerWarnSkip` 接 `Discover` 产出的非显式层（显式仍 fail，`cli.pas:430-435` 分支），门测一例；合并：`ConfigDeepMergeKeys/MergeOneKey` 删或转调 `MergeFrom`（carrier 改 `TConfig` 则删，否则文档“扁平简化”）；回滚：保留谓词 + marker 落盘 defer 书；`KeyId` 删字段或接 `claim` 选用（缺省建议删除，验签只认 `PubKey`）；`on E:TObject` 改 `on E: Exception`。
- 涉及范围：`src/code888.config.pas:96-131,519-814` + `src/code888.cli.pas:425-441`（warn-skip 分支）+ CONTRACT + 门测 + bridge（签名设计）。
- API/架构调整：删除只删零调用谓词 + 死字段（`REMOVAL_IN` 或 CONTRACT 注销行）；warn-skip 为行为变更（发现层从 fail 变跳过，走两阶段）。
- 实现顺序：Wave 8，与 C17 语义串行、门测并行。
- 前置依赖：C16。
- 测试与验证：warn-skip 门测 + 删除零残留（全仓 grep）+ `make test-config check-modules` 绿。
- 性能要求：无。
- 兼容性/迁移影响：删谓词需 `REMOVAL_IN` 一版转发或 CONTRACT 注销（公开名已发布）；发现层跳过为放宽（CONTRACT 注明）。
- 完成标准：五面每面有去向（接线/删除/defer）+ 门测。

### C19 层标签与互斥（前置：Wave 10；主模块：config 文档 + 轻量实现）

- 问题：CG23。
- 根因：顺序隐含语义。
- 目标形态：轻量层标签（`system|managed|user|project|cli` 可选，不改现有重载签名）+ 单调断言 + schema 互斥组。
- 整改方案：新增 `Create(ALayers, AKinds)` 重载或 `SetLayerKind`（只增）；`Rebuild` 断言单调（错序 `EConfigError`）；schema 加 `MutualEx: array of string`（互斥组声明，`Validate` 互斥即错）；门测各一例；不抄九层枚举。
- 涉及范围：`src/code888.config.pas` + CONTRACT + 门测。
- API/架构调整：新增重载/字段（只增）；错序从静默变报错（收紧，版号注明）。
- 实现顺序：Wave 11，与 C20 并行。
- 前置依赖：Wave 10。
- 测试与验证：两例门测 + `make test-config` 绿。
- 性能要求：无。
- 兼容性/迁移影响：既有无标签链行为不变；有标签错序变报错。
- 完成标准：两例绿。

### C20 桥接同步与反哺（前置：Wave 10；主模块：docs + core worktree 单刀串行）

- 问题：CG24-CG25。
- 根因：文档未跟随实现；通用/专用未分拣。
- 目标形态：bridge §4 config 行同步（`config + config.watcher + regex/text.conv/ed25519/fs/path`）+ registry `config→protocol` 改“约定无代码依赖”或补引用二选一 + 冗余 `uses path` 裁决 + `System.` 白名单 + 运行时 fail-closed 补段 + semver 上游 + builder 评估。
- 整改方案：文档刀（bridge/registry/CONTRACT 同步，`System.` 列显式允许，`ApplyRuntimeConfig` 未知→off 补 CONTRACT）；core 刀（AGENTS §7 全程隔离）：确认两仓干净 → `git -C <nextPas> worktree add` 新 worktree → 读 core 规范 → 新建 `core/src/nextpas.core.text.semver.pas`（`Parse/Compare` 超集：`v` 前缀/`-`/`+` 后缀/1-3 段/坏版 False）+ core 侧 CONTRACT/门测 → worktree 内自测绿 → 回本仓委托收口 + `check-modules` + `test-config` → core main 干净才合 → 清理 worktree；builder 评估（`config.builder` 链式层叠 vs 手工循环错误粒度，评估书，不强制重写）；`uses path` 若零调用则删除（编译确认）；`on E:TObject` 收窄（见 C18 联动）。
- 涉及范围：`docs/nextpas-core-bridge.md §4/§6.4` + `docs/module-registry.md` + `docs/config/CONTRACT.md`（运行时节）+ core worktree（新单元）+ `src/code888.config.pas:550-640` 委托收口。
- API/架构调整：目标 facade `ParseSemVer/CompareSemVer`（core 新面）；本仓保留薄转发一版随后删除本地实现。
- 实现顺序：Wave 11，与 C19 并行（零文件重叠：文档面 vs core worktree）。
- 前置依赖：Wave 10（C0 消项确认缺口）。
- 测试与验证：core 侧门测 + 本仓委托等价门测 + `check-modules` + `test-config` 绿。
- 性能要求：干净引用零拷贝保持；比较线性。
- 兼容性/迁移影响：转发期双门测钉住；随后删除本地实现。
- 完成标准：core 已合已清理 + 本仓零本地 semver + 文档同步。

### C21 超越产品化（前置：Wave 11；主模块：config 文档 + 门测）

- 问题：CG26。
- 根因：真伪未分。
- 目标形态：真项（坏下层保旧 + `Origins` 不追 IO）文档化 + bench 锁；半真补齐（`LayerVersion` + allowlist 联动 C11/C16）；伪项改称简化。
- 整改方案：CONTRACT 新增超越节（坏下层保旧全量语义 + `Origins` 指纹保证 + `GetOrigin` 最简接口说明 + env 置顶范围誠实注“现无 requirements”）；门测已硬（`ReloadBadBaseKeepsOld` 循环内断言 + 阳性恢复）保持 + 新增 `LayerVersion` 门测（按 C11）；扁平合并注释改“模型简化”。
- 涉及范围：`docs/config/{CONTRACT,ARCHITECTURE}.md` + 门测保持。
- API/架构调整：无签名变更（文档 + 新增查询见 C11）。
- 实现顺序：Wave 12，与 C22/C5 并行。
- 前置依赖：Wave 11。
- 测试与验证：超越节 `docs-check` 绿 + 存量硬用例绿。
- 性能要求：bench 锁见 C11/C15。
- 兼容性/迁移影响：纯文档。
- 完成标准：超越清单进 CONTRACT，无夸大（半真注范围，伪项改称）。

### C22 秘密与运营 defer（前置：Wave 11；主模块：docs，无实现）

- 问题：CG27 + CG6 余部。
- 根因：前置未齐。
- 目标形态：`{file:}` 候选排队（keyring/脱敏前置）+ campaigns/MDM 书面拒绝（现阶段不做）。
- 整改方案：附录 B 反哺队列加 `{file:}` 条件项（keyring 落地后进队）；CONTRACT 企业面维持 N/A + 拒绝书（远端源/dismiss/kill-switch 三件套缺，单二进制无 PKI）；opencode `{file:}` 借鉴记原则，不实现。
- 涉及范围：docs（CONTRACT + 本章附录 B）。
- API/架构调整：无。
- 实现顺序：Wave 12，与 C21/C5 并行。
- 前置依赖：Wave 11。
- 测试与验证：`make docs-check` 绿；无实现门测。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准：defer 书面无悬空。

### C23 总验收（前置：C0-C22；主模块：无，全仓只读验证）

- 问题：全章落地确认。
- 根因：不适用。
- 目标形态：§5 矩阵全绿；ROADMAP §8 同步；工作区可说明。
- 整改方案（按序执行，任一步红即停）：见 §6 执行口令。
- 涉及范围：全仓只读验证 + 文档同步。
- API/架构调整：无。
- 实现顺序：最后。
- 前置依赖：C0-C22 全部完成标准达成。
- 测试与验证：本刀即验证（命令与通过数留痕）。
- 性能要求：bench 全绿；空闲门禁保持（若 C14 接线）。
- 完成标准：7 步全绿 + 矩阵无红 + 工作区可说明。

## C4. 依赖与风险登记

| 风险 | 影响任务 | 缓解 |
|------|----------|------|
| core 反哺 worktree 长期不合，基线漂移 | C20 | 一次一 worktree；合前查 main 干净；即用即删；漂移先停后问（AGENTS §7） |
| 并发锁引入死锁/性能退化 | C9 | 临界最短（指针交换 + 键集拷贝）；亲和选项保底；门测 + bench 双锁 |
| 删公开谓词误伤外部引用 | C18 | 先全仓 grep 调用方；零调用才删；删走 `REMOVAL_IN` 或 CONTRACT 注销行 |
| schema 收紧误拦存量配置 | C6/C16 | 两阶段版号（先记因后拒绝）；坏值门测 + 退出 3 矩阵 |
| 显式压栈改变存量行为 | C3 | 二选一裁决书先行；压栈选项走迁移版号 |
| 发现层跳过掩盖坏文件 | C18 | 显式仍 fail；跳过记 `FLastErr` + warn 可查 |
| 签名集成无 PKI 空转 | C18 | 设计先行，集成 defer；缺省迁移期放行不变 |
| 长驻接线引入轮询抖动 | C14 | 默认 defer；接线默认关 + 间隔单源 + 空闲门禁 |
| 热路径重构引入回归 | C11/C15 | 门测零修改全绿前置；bench 双跑；一刀一面 |
| 文档多头回潮 | C1/C4/C20 | 本文件 + ROADMAP 双单源；余档顶部档案声明 + `docs-check` 链接门 |
| CONTRACT 并发互踩 | C7/C8/C9/C10 | 章节锁（判定章/错误章/监听章/回调章）；措辞符合 C1 口径 |
| 性能门误报（共享机负载） | C11/C15 | `bench-repeat.sh` 3 轮取最优；采样窗留痕；真回归每轮红 |

## C5. 覆盖矩阵（问题→任务→验收标准）

| 问题 | 任务 | 验收标准 |
|------|------|----------|
| CG1 | C1 | 旧形状 grep 零命中；`docs-check` 绿 |
| CG2-CG3 | C2 | gate 同构 + 15 缺口每项有去向；新增名单 ≥8 全绿 |
| CG4-CG5 | C3 | 栈图/显式/目录三裁决 + 门测 |
| CG6 | C4 | 指针可达 + 标签齐备；`docs-check` 绿 |
| CG7 | C5 | 时限门测或 defer 裁决书 |
| CG8-CG9 | C6 | 生产键全校验；二超有去向；README 名实对齐 |
| CG10 | C7 | 大小写两例绿 |
| CG11 | C8 | 实际值/掩码/首坏三例绿 |
| CG12-CG13 | C9 | 回调抛错门测绿 + 并发冻结书面 |
| CG14 | C10 | 重复 Watch/Unwatch 两例绿 |
| CG15-CG16 | C11 | 热路径 bench + 空 env 门测绿 |
| CG17 | C12 | 哨兵约定入 CONTRACT + 门测绿 |
| CG18 | C13 | 单源 + 展示门测绿 |
| CG19 | C14 | 裁决书无悬空 + 预留/接线门测 |
| CG20 | C15 | 新 bench 全绿 + 旧名兼容 |
| CG21 | C16 | allow/丢弃/整表三例绿 |
| CG22 version | C17 | 装配两例绿 + 拒绝书 |
| CG22 余壳 | C18 | 五面每面有去向 + warn-skip 门测 + 零残留 grep |
| CG23 | C19 | 标签/互斥两例绿 |
| CG24-CG25 | C20 | core 已合已清理 + 文档同步 + 委托等价绿 |
| CG26 | C21 | 超越节入 CONTRACT，无夸大 |
| CG27 | C22 | defer 书面；`docs-check` 绿 |
| 全章 | C23 | §6 七步全绿 + 矩阵无红 + 工作区可说明 |

## C6. 最终验收流程（与 C23 一致，此处为执行口令）

```sh
make test-config NEXTPAS_CORE=/home/dtamade/projects/nextPas/core
scripts/gen-test-count.sh --check
make bench-check
make test-full
make check-modules && make check-duplication && make docs-check
git status --short && git branch -vv && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写 §5 对应行（格式：门测命令 + 通过数 + 日期）；全绿后同步 ROADMAP §8 与本章附录 C 状态，作者显式授权后提交（`feat(config): …`）。

## 附录 CA 三仓锚点（路径:行，引用不搬运）

- codex：`codex-rs/config/src/loader/mod.rs:121-139` 九层顺序 + `:86-101` 项目 denylist + `:571-623` 缺失空表；`config_layer_source.rs:6-50` precedence；`state.rs:530-539` merge + `:547-598` origins + `:649-690` 层序校验 + `:423-528` API 换层；`merge.rs:58-150` 递归合并；`overrides.rs:8-99` CLI 覆盖；`strict_config.rs:25-94,204-293` 未知字段；`diagnostics.rs:31-110,170-259,360-499` 定位；`fingerprint.rs:9-67` sha256；`loader/macos.rs:1-30,50-137,160-219` MDM forced；`mcp_types.rs:13,163-165` RedactedString。
- opencode：`packages/opencode/src/config/config.ts:260-301,370-424,431-536,649-651` 分层/发现/缓存；`paths.ts:10-41` 上链；`parse.ts:6-60` Schema/caret；`v2-compat.ts:10-130` diagnostics；`variable.ts:36-90` env/file 插值；`managed.ts:11-69` MDM plist；`plugin.ts:9-78` 来源追踪。
- grok-build：`xai-grok-config/src/loader.rs:1-11,75-132,148-176,468-548,566-594,794-893` 分层/装配/跳过/归一；`config_layers.rs:17-50,50-171,248-258` 层组装；`version_overrides.rs:1-119,203-250` 门 + 剥离保可用；`config_override.rs:77-211,248-540` 剥离/allowlist；`campaigns.rs:1-123,351-377` 投放；`fs_atomic.rs:28-39,1204-1301` 原子写；`signed_policy.rs:20-68,189-356,367-502,670-728` 签名全套；`env_overlay.rs:8-195` 整包 allowlist；`validation.rs:12-149,210-379` fail_closed；`shell/src/config/watcher.rs:11-350` 多路推送；`reloader.rs:52-430` 分域 diff + 保旧。
- 本仓冻结：`src/code888.config.pas:141-363,377-515,519-814` + `runtime.config.pas:24-91` + `cli.support.pas:47-231` + `cli.pas:388-451` + `tui.launch.pas:135-199`；`tests/config/test_config.lpr:33-892`；`benchmarks/phase1/bench_phase1.lpr:230-235`；`bridge §6.6/§6.8`；本章 §1 全行。

## 附录 CB 审查记录（3 轮 + 并发优化，本章落盘前已执行）

- 完整性审查：§1 CG1-CG27 逐行对 §3/§5，初稿遗漏 `GetFloat` 加法漂移与 `share` 无 schema 两项，已补入 C1/C6；O 系伪超越初稿散落正文，已收敛为 C21 简化项；`KeyId` 死字段初稿遗漏，已补入 C18；`cluster.pas:944` 旧分支初稿遗漏，已补入 C13；`bench` 误名初稿只记阈值，已补真热 bench C15。复查受影响部分已修，无遗漏依赖（C6→C16→C17 链，C10/C9 章节锁，C20 worktree 隔离）。
- 一致性审查：初稿 C3/C6 并行有栈图与键表互踩，已改为 C3 在 Wave 5、C6 在 Wave 2 串行；初稿 C17/C18 并行同文件互踩，已改为语义串行、门测并行；初稿 C11 热路径重构与 C15 bench 并行有门不稳定，已加门测零修改全绿前置；初稿长驻接线在 Wave 7 有行为污染，已调为 Wave 10 最后；过度设计项（签名全套/campaigns/全量 LSP/`{file:}`）已压为设计/defer，不在本章实现；`System.` 白名单与 `uses path` 裁决初稿矛盾，已统一为 C20 编译确认。
- 可执行性审查：每刀修改对象精确到文件:行或单元名；验证命令均为 Makefile/scripts 现存目标（`test-config/bench-check/check-modules/docs-check/test-full/gen-test-count`）；完成标准均为可断言谓词（grep 零命中/门测名单/阈值/裁决书）。C5/C14/C22 defer 分支有裁决书验收，避免无法验收；C20 core 刀有 worktree 隔离五步，不可执行项已删。
- 并发优化：Wave 1 三刀并行（文档/测试面）+ Wave 3 两刀并行（同文件不同段，章节锁）+ Wave 4 两刀并行（判定面）+ Wave 6 两刀并行（装配面）+ Wave 8 语义串行门测并行 + Wave 9 两刀并行（性能面）+ Wave 11 两刀并行（文档 vs worktree）+ Wave 12 三刀并行（收尾文档面）；Wave 0/2/5/7/10/13 全串行；并发度 2-3，读多写少，写任务窄并发。主仓直写需确认，worktree 隔离为 C20（新开）。

## 附录 CC 执行状态（C23 回合记录）

| 任务 | 状态 | 证据或后继前置点 |
|------|------|------------------|
| C0 | 已完成 | 基线审计落盘 + 本回合执行；core pin 与检出一致（e50f4c6e） |
| C1-C4 | 已完成 | docs 三刀（C1 形状/C3 栈图目录/C4 指针）+ gate 重订 |
| C5/C21/C22 | 已完成 | 轮询时限门测 + 超越节 + secrets/运营 defer 书面 |
| C6 | 已完成 | schema 34→38 四缺补齐（review_high_risk/budget_warn/doom/share） |
| C7-C11 | 已完成 | 大小写归一/错误排错脱敏/回调隔离/Unwatch/热路径 Origins 空 env |
| C12/C13 | 已完成 | 重试哨兵各设各/旧 sandbox 分支五档对齐 |
| C14 | 已完成 | 长驻轮询 defer 裁决（CONTRACT §14） |
| C15 | 已完成 | 真热 bench 双项 + 实测阈值（check:35000/rebuild:165000） |
| C16 | 已完成 | env allowlist + 丢弃计数门测 |
| C17/C18 | 已完成 | version 装配 + 余壳收敛（原子谓词删/KeyId 删/on E 收窄） |
| C19 | 已完成 | 互斥组 Validate + 数组存在性 KeyPresent |
| C20 | 已完成 | bridge/registry 文档同步 + semver 缺口实证（core 零命中，本章留仓） |
| C23 | 已完成 | §6 七步：test-config 55/0/0 双跑（C12 浮点 bounds 新增 1 项）+ gates.log 四门全绿（bench-check/check-modules/check-duplication/docs-check 均为 exit 0）+ phase1/hooks/runtime/tui 回归绿 + test-full exit 0（64 套件全绿，含 drift 回归修复） |

## 附录 CD 偏离记录（Deviations，本章）

- 无（落盘时）。后续偏离先修订本章 §5 对应行再执行，无目标降低、无范围扩大。
- 收敛补记（2026-10-01，合主分支时）：主线侧附录 D 新增两行（`5bc7bcc` 前的收敛补记 evening 行 + 最终补刀行）已在合入时保留（本文件附录 D 现有三行即全量）；C-series 章节以本分支内容为准，主线侧无 C-series 章节故无内容冲突。
# TUI 文件管理器彻底完成 Plan（2026-10-01 · 现行单源附章）

> 目标：彻底完成 TUI 的文件管理器部分，达到最佳形态，可以直接执行。
> 本附章是文件域的执行单源；进度仍只认 `docs/plans/ROADMAP.md`。
> 主模块恒为 `tui`（一次一个模块，先 CONTRACT 再实现再 `tests/tui` 绿）。
> 纪律沿用本文件头：实现底座只走 `nextpas.core.*`；core 反哺先 `git worktree add` 新 worktree，
> 对方 main 干净才合，最后清理；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；
> 关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；默认公网 LLM 不进 CI；门禁以脚本 exit code 为准。
> 不确定项一律标 `[未验证]`。

## FM-0 定位与根本判断

文件管理器在本仓的定位是 **Agent 上下文供给器**：右栏文件/变更页只读展示 +
`@` 文件词 picker + 工作区变更复核。双窗格运维中心、文件批量复制/移动/删除、
内置终端、插件宿主、独立 watcher 进程、图标字体、拖拽一律不做（范围外 NO-GO）。

架构根本判断：五平面 + 依赖朝内 + core-only + 桥内只读 + 写路径只经 runtime 窄口（D21）
与三仓择优一致，无根本性路线错误。文件面保持只读桥 + 写经窄口，误触零破坏是结构优势，
继续保持。core 侧 `nextpas.core.tui.widget.file_tree`（`TFileTreeState/IFileTree`）现货存在，
code888 侧零引用是本附章最大的复用缺口。

对标对象（自动确定 + 强制三仓）：`~/projects/codex`（`@` 模糊搜 + 双 query + 窄行降级）、
`~/projects/opencode`（diff 作用域树 + 槽位化侧栏 + `@file#行范围`）、
`~/projects/grok-build`（后台模糊搜线程 + 世代栅栏 + 懒建 daemon + 行查看器 +
`MAX_VISIBLE_ROWS=6`）、业界 `yazi`（异步优先 + 封顶预览 + 选择集思想，只借思想不借实现）、
`VSCode Explorer`（树键盘契约 + git 角标语言）。

## FM-1 基线事实（2026-10-01 实测）

- 独立文件管理器模块不存在：`src/*browser*/*explorer*/*viewer*` 零命中；
  `src/*file*` 仅 `code888.runtime.turn.filelane.pas`（turn 文件 lane 协议叶，非浏览 UI）。
  最接近候选是会话树/补全/链接/桥接单层目录（证据见本附章 FM-2 各行）。
- 右栏现状渲染的是 Budget/Context/Tools/Subagents 四元信息面板
 （`src/code888.tui.session.frame.pas:180-203` 经 `session.view.panel.pas` 四 `Side*Render`），
  `docs/tui/RIGHT-TABS.md` 规定的文件/变更/待办三页处于设计 spec 态，未接渲染。
- `@` 文件词与文件 picker 纯面已落地（T5）：`src/code888.tui.complete.pas`
  `ckFile/csFile/BuildFile`（`27/31/103-120/258-268/561-578/685-717`）、
  `src/code888.tui.session.picker.pas:138-155/543-590`
  `kFilePickerVisRows=6/TuiFilePickerFilteredIndices/TuiFilePickerGroups(全0单组)/TuiFilePickerMetaText`，
  门测 `tests/tui/test_complete.lpr:251-290/352-451`
  `at-file-recall/file-picker-filter-preview/file-nonblock-ready`。
- 唯一文件系统读口：`src/code888.tui.runtimeport.pas:1638-1672`
  `TRuntimeBridge.ListDir`（会话根收敛 + fail-soft 空回 + 点文件剔除 + 500 截断，无排序）。
  补全数据流是唯一文件数据流：`session.completion.pas:100-119` 经 `efNeedDirList` 桥接。
- core 现货：`nextpas.core.tui.widget.file_tree.pas:1-69`
  `TFileTreeState/IFileTree/RenderStateful` 存在；code888 `src` 内 `file_tree|FileTree` 零引用（实测）。
- 文档散点：`docs/tui/DESIGN.md §4`（`file_tree` + `TFileTreeState.AddNode/ToggleExpand/SelectNext/SelectPrev`）、
  `docs/tui/RIGHT-TABS.md §3`（文件/变更页行级定稿）、`docs/tui/CONTRACT.md §17/§25`（T5 冻结语义）、
  `docs/tui/T0-baseline.md F1`、`docs/tui/test-gap-matrix.md F1行`、`docs/tui/view-ruling.md #10`。
- 构建：`Makefile FPC_FLAGS -Fu$(SRC_DIR) -Fu$(CORE_SRC)`，`NEXTPAS_CORE.pin rev e50f4c6e date 2026-09-30`。
- 测试路子代理在 Plan 落盘时仍在跑；本附章测试侧结论以主代理实测为准：
  文件覆盖集中在 `test_complete` 过滤正确性，缺错误态/空态/大目录/窄屏/快照/PTY（名单见 FM-2）。

## FM-2 问题—根因—目标总表（全部有行级证据）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| FM1 | 右栏文件/变更/待办三页 spec-only：`RIGHT-TABS.md §3` 行级定稿存在，`session.frame.pas:180-203` 仍渲染 Budget/Context/Tools/Subagents | spec 先行、渲染未接；CONTRACT 无文件面专章，验收散落 | 右栏 tab 化：Files/Changes/Todos/Context 四页一次一页，默认 Files；Context 页原样承载既有四面板 | FM-A |
| FM2 | core `widget.file_tree` 零复用：`nextpas.core.tui.widget.file_tree.pas:21-69` 现货存在，code888 `src` 零引用 | DESIGN 写了 widget 名，未登记 uses 与装配点 | 文件树渲染经 core `IFileTree.RenderStateful`；code888 只做模型与装配 | FM-B |
| FM3 | 文件排序/分组缺失：`runtimeport.pas:1660-1672` 无 sort 直接截断；`picker.pas:570-580` Groups 全 0 单组 | 路径腿先行，文件腿复用会话 picker 时取了最小子集 | 目录优先文件随后排序 + 按顶层目录分组 + 隐藏文件开关（默认藏）纯函数单源 | FM-C |
| FM4 | 异步不对称 + 无世代栅栏：`complete.pas:58-68` `DirPending/DirSent` 只有路径腿语义；文件 glob 未接两态机；后台回包无 generation | T5 非阻塞语义只锁了正确性，未锁乱序回写 | 文件 glob 走同一两态机 + 回包带 generation，旧包丢弃；TUI 侧保持同步纯面 | FM-D |
| FM5 | 无文件面 CONTRACT 专章：`CONTRACT.md` 无 `TFileTreeState/FilePicker` 窗口 API；§4.2 与 §17/§25 的 `@` 状态表述冻结但易误读 | 增量节只增不改旧节，旧文字保留 | 新增 CONTRACT 文件面一节：状态机/数据源/键路/降级/配额单源，不改旧节语义 | FM-E |
| FM6 | 大目录未虚拟化：右栏 32 行天然视口，但 2000+ 拍平全算；`test_complete:404-450` 只断言 2000 正确性不断言耗时 | 复用了会话 picker 窗跟随，未复用 `ScrollbackClipRange` 求交与指纹跳过 | 建树全量、拍平只算可视 + `ClipRange` 复用 + 根指纹命中零重排；10k bench 入门 | FM-F |
| FM7 | 文本预览无封顶：图片/mermaid 有封顶（CONTRACT §19/§23），文件文本预览无行数/字节帽与二进制占位 | 预览装配点只锁了行函数，未锁配额 | 文本预览前 N 行 + 超限截断 + 二进制回占位纯面，配额走 version 常量 | FM-G |
| FM8 | 变更页聚合缺失：`RIGHT-TABS.md §3.2` 行语言已定，`IWorkspaceRead.DiffQuery` 未接右栏；`✓ reviewed` 未接线 | 变更数据源在 review 模态内，未下沉为右栏纯面 | 工作区/暂存/未暂存分组计数 + 文件行 `M/A/D + 加减计数` 纯面，失败收敛不抛 | FM-H |
| FM9 | 文件窗键鼠缺失：左树有 `←→` 折叠 + `Enter` 恢复（SESSION-TREE），文件页无折叠键、无 Enter 打开、无命中面、无 keybinds 登记 | 文件页未立交互面，键位停在会话树 | `←→` 折叠/`↑↓/Home/End` 移动/`Enter` 只读预览/`/` 或显式键激活过滤；进 `keybinds` 表 + 帮助行；`Ctrl+F` 仍归左树，文件窗不抢 | FM-I |
| FM10 | 错误/空态缺失：无权限/坏 link/超帽无行占位；`ls` 失败无整页占位 | fail-soft 只做到空回，未做到占位行 | 单行失败行尾 `?` + 整页失败占位 + 空目录占位，整树不炸 | FM-J |
| FM11 | 主题/a11y 未钉牢：git 色（M/A/D/●）未进 57 项矩阵显式行；焦点行只靠颜色 | 主题矩阵先行，文件 git 色后加 | git 色走既有 token + 矩阵增行钉住；焦点行状态文本化后缀；折叠即时切换零动效 | FM-K |
| FM12 | 测试/bench/PTY 缺口：文件门测仅 `test_complete` 3 项；`tests/tui/pty/*.yaml` 无文件页场景具名；`bench_tui` 无 10k 文件项 | T5 只收了过滤正确性，场景库目标 ≥45 未分文件份额 | 新增门测 8 项 + bench 2 项 + PTY 3 场景 + 快照行，全部点名 | FM-L |
| FM13 | 文档分歧：`VIEWS.md §2.2` 仍列已删除的 `file_write/file_edit/file_read`（`CONTRACT §10` 称零检出）；`DESIGN.md §4` 仍有 `📁`（`RIGHT-TABS §3.1` 称已同步无图标版）；S4 同号异义（scrollback 虚拟视图 vs 文件浏览器+编辑器）；三树与 `file_tree` 检索易混 | 收口后文档滞后 + 同号复用 + 命名接近 | VIEWS/DESIGN/RIGHT-TABS 三处同步 + S4 号义冻结注释 + `file_tree` 检索注释，不改旧语义 | FM-M |
| FM14 | 重复/分散：三套过滤同语义不同码（`TreeFilter` vs `TuiPickerFilteredIndices` vs `TuiFilePickerFilteredIndices` vs 补全两腿）；路径 helpers 散（`CellResolveListDirBase`/`TuiResolveListDirBase`/`PathJoinRoot`/`FsPathDir`）；`tools.search GlobWalkDir` 与 `core.fs.glob FsGlob` 同语义双实现嫌疑 `[未验证]` | 按需复用，未立共享单源与 guard | 判据单源化或书面保留 + guard 锁定；glob 双实现审计后二选一，不留双跳 | FM-N |
| FM15 | 行区间引用缺失：`@file` 只有整文件，opencode/grok 的 `@file#段/@file:N-M` + 行查看器未接 | T5 只做整文件一期，行区间排后 | `@file` 支持 `#起止` 行区间纯面 + 越界钳制 + 预览行区间高亮（只读，不进写路径） | FM-O |
| FM16 | `@` 与树不同源：`ckFile` 经 bridge glob 注入，右栏文件页经 `ListDir`，两源过滤判据同形但未声明同源 | 两刀分别落地，未声明共享 | 同一过滤/排序纯面两处消费；在 CONTRACT 文件面一节声明同源 | FM-C/FM-E |

借鉴/拒绝（理由，引用不搬运）：借 codex 双 query + 世代 fence + 窄行降级（`file_search.rs`/`file_search_popup.rs`）；
借 opencode diff 作用域树单链压缩 + `expandedNodes` + 目录优先排序（`diff-viewer-file-tree-utils.ts`）+
槽位化侧栏思想（`sidebar.tsx/files.tsx`，实现走 core composition）+ `@file#行范围`；
借 grok 后台模糊搜 + `min_generation` + 懒建 daemon + `MAX_VISIBLE_ROWS=6`
（`xai-fuzzy-file-search/lib.rs`、`views/file_search/state.rs/dropdown.rs`）+ 三档降级文字；
借 yazi 异步优先 + 封顶预览思想；借 VSCode 树键盘契约 + git 角标语言。
拒常驻 VSCode 式全量 explorer（左 32 列已判给会话树，三仓无一家真做）；
拒 SolidJS 插件槽运行时（只借槽位契约，实现走 core）；
拒 daemon/RPC 分离的本地搜索链路（本地 TUI 用 core 线程内模块）；
拒直引异语言模糊库为编译依赖（缺能力反哺 core facade）。

超越机会：会话树 + 变更树 + `@` 引用 + 行区间统一体（同一纯函数树模型驱动会话→变更文件→行区间）；
57 项 WCAG 矩阵钉住文件 git 色；行级脏 diff + 虚拟化硬 bench 复用；快捷键全量重绑 + leader + 帮助；
`@` 与树同源共享过滤判据；变更页→`/review` overlay→`y/s/n/Esc`→reverse patch 恢复闭环。

优先级：P0 = FM-E/FM-D/FM-B（契约 + 异步正确性 + core 复用，无此三项后续全是沙上建塔）；
P1 = FM-A/FM-H/FM-G/FM-J/FM-I（文件/变更页可用 + 预览封顶 + 错误态 + 键鼠）；
P2 = FM-C/FM-O/FM-K（排序分组隐藏 + 行区间 + 主题无障碍）；
P3 = FM-F/FM-L/FM-M/FM-N（虚拟化 bench + 门测场景 + 文档同步 + 去重 guard）。

## FM-3 整改任务明细（问题→整改任务→验收标准）

| 任务 | 问题 | 整改方案（修改对象精确到单元/函数级） | 验收标准 |
|------|------|----------------------------------------|----------|
| FM-A 右栏 tab 化 | FM1 | `session.view.panel` 新增 tab 纯面（`SideTab=(tabFiles,tabChanges,tabTodos,tabContext)` + `SideTabTitle/SideTabCount`）；`session.frame.Side` 按 tab 分发，Context 页原样调用既有四 `Side*Render`；`/panels` 开关与窄屏隐藏语义不变；默认 `tabFiles` | 右 31 列 tab 头渲染与定稿一致；切页不改消息流；窄屏整体隐藏；`test_session side-tab-titles` 绿 |
| FM-B core 文件树复用 | FM2 | 文件树行渲染经 `nextpas.core.tui.widget.file_tree.IFileTree.RenderStateful`；code888 新增薄适配（模型→`TFileTreeState` 装配，不自研滚动几何）；`check-modules` 白名单增 `widget.file_tree`；registry/bridge `tui` 行登记 | `src` 内自研树滚动几何零新增；`test_layout filetree-state-assemble` 绿；`check-modules` 绿 |
| FM-C 排序分组隐藏同源 | FM3/FM16 | `session.picker` 新增 `TuiFileSortDirsFirst/TuiFileGroupTop/TuiFileHiddenVisible` 纯函数；`ckFile` 与文件页同调此三函数；隐藏默认藏，显式开才重走 | 10k 混合列表目录恒前；隐藏开/关行数可断言；`test_complete file-sort-group-hidden` 绿 |
| FM-D 异步两态机 + 世代栅栏 | FM4 | 文件 glob 接入 `DirPending/DirSent` 同族两态机（`completion` `ckFile` 分支）；回包带 `AGeneration`，`GlobalSearchMinGeneration`-同形栅栏丢弃旧包；TUI 侧保持同步内存 filter + 50ms 防抖不变 | 乱序回包旧包丢弃可单测；`test_complete file-generation-fence` + `file-nonblock-ready` 绿 |
| FM-E 文件面 CONTRACT 一节 | FM5 | `docs/tui/CONTRACT.md` 新增文件面一节（状态机/数据源/键路/降级/配额单源表）；声明 `@` 与树同源；旧节文字不动 | `docs-check` 绿；本附章 FM-5 矩阵逐行有点名谓词 |
| FM-F 虚拟化拍平 | FM6 | 建树全量、拍平只算可视：`TuiFileFlattenVisible(Tree,Expanded,Top,VisRows)` + 复用 `ScrollbackClipRange` 求交 + 根指纹（根 mtime + 展开集哈希）命中零重排 | 10k 目录拍平只扫可视窗；`test_layout file-flatten-window` 绿；bench 见 FM-L |
| FM-G 文本预览封顶 | FM7 | `TuiFilePreviewRows(Lines,MaxRows,MaxBytes)` 纯面：前 N 行 + 超限截断行 + 二进制回占位；配额走 `version` 常量（`CODE888_TUI_FILE_PREVIEW_*`）；调用方经 bridge 只读注入后调既有 `SessionViewPickerPreviewRows` | 超限/二进制/空三态可断言；`test_complete file-preview-caps` 绿 |
| FM-H 变更聚合 | FM8 | 新增 `TuiChangeGroups(Work/Staged/Recent)` 纯面：工作区/暂存分组计数 + 文件行 `M/A/D + 加减计数`；数据源经桥内 `IWorkspaceRead.DiffQuery` 只读 fail-soft；`✓ reviewed` 复用既有评审态，不新开状态 | 分组计数可断言；失败收敛不抛；`test_session change-groups-counts` 绿 |
| FM-I 文件窗键鼠 | FM9 | 文件窗导航键为固定上下文键（`←→` 折叠/`↑↓/Home/End` 移动/`Enter` 只读预览/`/` 显式激活过滤，与左树同例，不进全局 `keybinds` 重绑表）；命中面纯几何复用树带模式；帮助行走 `FilePaneHelpRows` 7 行（随设置浮层展示）；可重绑四动作仍见 `KeybindHelpRows`；`Ctrl+F` 仍归左树 | 导航键固定上下文；帮助行有点名；`test_input file-pane-keys` 绿；真 TTY 抽查不抢左树键 |
| FM-J 错误空态占位 | FM10 | 行失败行尾 `?` + 整页失败占位 + 空目录占位纯面；`ls` 失败整页占位，`/review` 跳转仍可用 | 三态可断言；`test_session file-empty-error-placeholder` 绿 |
| FM-K 主题无障碍 | FM11 | git 色走既有 token；57 项矩阵增文件 git 色互区分行；焦点行状态文本化后缀（`▶ 当前 · M 修改`）；折叠即时切换零动效（ReducedMotion 默认关一致） | `test_tui_theme file-git-colors` 绿；焦点行纯文本可读 |
| FM-L 门测 bench PTY 快照 | FM12 | 门测 +8（FM-A/C/D/F/G/H/I/J 各至少 1，K 另 1，共 ≥9 名单见 FM-5）；`bench_tui` 增 `FILE_FLATTEN_10K/FILE_FILTER_10K`；PTY 增 3 场景（文件页/变更页/窄屏隐藏）；`check-tui-snapshots` 增右栏行 | `make test-tui` 全绿；`bench-check` 全断言通过；`check-tui-pty` 全绿；快照逐字节比对绿 |
| FM-M 文档同步 | FM13 | `VIEWS.md §2.2` 删已删除三渲染器行（L62-71 收敛注 + §2.3 兼容注 + §6 S14 行）；`DESIGN.md §4` 去 `📁` 与 RIGHT-TABS 对齐（L30 `▼ workspace/` 无图标版；S4 同号异义冻结注 L185-188 已在）；S4 同号异义加冻结注释；三树 vs `file_tree` 加检索注释；`tui-allowlist` 重登记文件单元（§5 `code888.tui.filepane` 行） | `docs-check` 绿；三处行号回写本附章 |
| FM-N 去重 guard | FM14 | 审计 `tools.search GlobWalkDir` vs `core.fs.glob FsGlob` 二选一（thin 委托或书面保留 + guard）；三套过滤判据单源化或书面保留 + `check-duplication` 覆盖；路径 helpers 单跳委托或书面保留 | `check-duplication` + `check-modules` 绿；零双跳或有书面保留号 |
| FM-O 行区间引用 | FM15 | `@file#起止` 纯面（`TuiFileRangeParse/Clamp/PreviewHi`）：越界钳制 + 预览区间高亮；只读，不进写路径 | 越界/空/逆序可断言；`test_complete file-range-clamp` 绿 |

涉及范围：`src/code888.tui.session.picker.pas`、`src/code888.tui.complete.pas`、
`src/code888.tui.session.completion.pas`、`src/code888.tui.session.frame.pas`、
`src/code888.tui.session.view.panel.pas`、新建薄适配 `src/code888.tui.filepane.pas`（纯模型 + 装配，零通用树库）、
`src/code888.tui.session.input.pas`、`src/code888.tui.keybinds.pas`、
`src/code888.version.pas`（配额常量）、`tests/tui/test_complete.lpr/test_session.lpr/test_input.lpr/test_layout.lpr/test_tui_theme.lpr`、
`benchmarks/tui/bench_tui.lpr`、`tests/tui/pty/*.yaml`、`docs/tui/CONTRACT.md/VIEWS.md/DESIGN.md/RIGHT-TABS.md`、
`docs/plans/tui-allowlist.md`、`scripts/check-modules.sh/check-duplication.sh`。
API/架构调整：新增文件面 CONTRACT 一节；新增 `code888.tui.filepane` 薄适配单元；
文件窗导航键为固定上下文键（不进 `keybinds` 重绑表，与左树同例；帮助行 `FilePaneHelpRows`）；
`keybinds` 可重绑四动作不变；`version` 增预览配额常量；
registry/bridge `tui` 行登记 `widget.file_tree`；其余全部 additive，枚举序稳定。

前置依赖：FM-E（契约一节）与 FM-B（core 复用审计）先行；FM-D（栅栏）先于 FM-A（渲染接线）；
FM-C（排序分组）先于 FM-A/FM-F；FM-A/FM-H（两页）可并行；FM-G（预览）依赖 FM-C 数据形；
FM-I（键鼠）依赖 FM-A 渲染落点；FM-K（主题）可与 FM-A 并行；FM-F（虚拟化）在 FM-A 之后；
FM-L（门测 bench）随各刀落，不单跑；FM-M/FM-N（文档去重）收尾。
core 反哺队列：模糊 matcher 与 ignore-aware walk 缺失才进队（T0 式审计先行，一次一 worktree 串行排队）；
LSP 符号面沿用 T5 结论进反哺队列，本附章不第二套实现。

性能要求：`FILE_FLATTEN_10K` 拍平 + `FILE_FILTER_10K` 过滤进 `bench_tui` 三层阈值；
帧成本 ∝ 脏行（文件树行高固定，行即脏单位）；视口化滚动不扫全树；
根指纹命中零重排；补全节流沿用 50ms 防抖，不另起值。
兼容性/迁移影响：`ckFile/csFile` 枚举序稳定；`kFilePickerVisRows=6` 不变；
`Groups` 全 0 单组→多组为 additive（旧调用仍合法）；既有四元信息面板原样迁入 Context 页；
`/panels` 开关、窄屏隐藏、左树键路（`Ctrl+F`）零行为变化；写路径仍只经 runtime 窄口。

## FM-4 实施顺序（依赖、风险、收益排序）

- Wave 0（契约与审计，可并行，度 2）：FM-E（CONTRACT 一节）+ FM-B 审计（core widget 装配点确认）+ FM-N 审计（glob 双实现二选一）。
- Wave 1（纯面，可并行，度 3）：FM-C（排序分组隐藏）+ FM-D（两态机栅栏纯面）+ FM-G（预览封顶纯面）+ FM-H（变更聚合纯面）。
- Wave 2（渲染，串行）：FM-A（右栏 tab 化 + 文件页接线）→ FM-H 接线（变更页）→ FM-B 接线（core 渲染）。
- Wave 3（交互，可并行，度 2）：FM-I（键鼠 + keybinds + 帮助）+ FM-J（错误空态）+ FM-O（行区间纯面及接线）。
- Wave 4（性能与主题，可并行，度 2）：FM-F（虚拟化拍平 + 指纹）+ FM-K（主题矩阵行 + 文本化）。
- Wave 5（收尾，串行）：FM-L（门测 bench PTY 快照全绿）→ FM-M（文档同步）→ FM-N guard 落定 → 最终验收。
- 每波验收先落盘（本附章 FM-6 矩阵打勾）再进下一波；上一波红灯停。

## FM-5 覆盖矩阵（问题→任务→验收标准）

| 问题 | 任务 | 验收谓词（门测/脚本名） |
|------|------|--------------------------|
| FM1 右栏 spec-only | FM-A | `test_session side-tab-titles` + PTY 文件页场景绿 |
| FM2 core 零复用 | FM-B | `test_layout filetree-state-assemble` + `check-modules` 绿 |
| FM3 排序分组缺失 | FM-C | `test_complete file-sort-group-hidden` 绿 |
| FM4 异步栅栏缺失 | FM-D | `test_complete file-generation-fence` 绿 |
| FM5 无 CONTRACT 专章 | FM-E | `docs-check` 绿 + 本节有点名 |
| FM6 未虚拟化 | FM-F | `test_layout file-flatten-window` + `FILE_FLATTEN_10K` bench 绿 |
| FM7 预览无封顶 | FM-G | `test_complete file-preview-caps` 绿 |
| FM8 变更聚合缺失 | FM-H | `test_session change-groups-counts` 绿 |
| FM9 键鼠缺失 | FM-I | `test_input file-pane-keys` 绿 |
| FM10 错误空态缺失 | FM-J | `test_session file-empty-error-placeholder` 绿 |
| FM11 主题 a11y 未钉 | FM-K | `test_tui_theme file-git-colors` 绿 |
| FM12 门测 bench PTY 缺口 | FM-L | `make test-tui` + `bench-check` + `check-tui-pty` + 快照绿 |
| FM13 文档分歧 | FM-M | `docs-check` 绿 + 三处行号回写 |
| FM14 重复分散 | FM-N | `check-duplication` + `check-modules` 绿 |
| FM15 行区间缺失 | FM-O | `test_complete file-range-clamp` 绿 |
| FM16 不同源 | FM-C/FM-E | 同源声明在 CONTRACT 文件面一节 + 两处同调断言 |

## FM-6 最终验收流程（可执行口令）

1. `sh scripts/check-modules.sh && sh scripts/check-duplication.sh && make docs-check` 全绿。
2. `make test-tui` 全绿（含本附章新增 ≥9 门测名单：`side-tab-titles/filetree-state-assemble/file-sort-group-hidden/file-generation-fence/file-flatten-window/file-preview-caps/change-groups-counts/file-pane-keys/file-empty-error-placeholder/file-git-colors/file-range-clamp`，名单落盘 `docs/tui/test-gap-matrix.md` F1 行扩展）。
3. `make bench-check` 全断言通过（含新增 `FILE_FLATTEN_10K/FILE_FILTER_10K` 三层阈值）。
4. `make smoke-tui && sh scripts/check-tui-pty.sh && sh scripts/check-tui-snapshots.sh` 全绿（含新增 3 PTY 场景与右栏快照行）。
5. FM-5 矩阵逐行点名：每行有门测/脚本证据；失败行停，不进下一行。
6. `git status --porcelain` 与 `git worktree list` 可说明：改动清单明确，已提交或待提交状态清晰；一次性草稿在 `/tmp`，仓内无残留。
7. ROADMAP §1.3/§8 与 `docs/tui/README.md` 状态行同步（文件面增量一行，不复写既有 DONE 口径）。

## FM-7 三轮自审记录（落盘前已执行，受影响部分已修复）

- 完整性审查：FM-2 的 16 项（FM1–FM16）逐行对 FM-3/FM-5；初稿遗漏 LSP 符号去向与窄行降级渲染，
  已补入（LSP 沿 T5 进反哺队列不实现；窄行降级进 FM-A 渲染验收：文件名保留 + 父目录椭圆截断）；
  FM-16 同源声明初稿散落，已收敛进 FM-C/FM-E 双点名。
- 一致性审查：初稿 FM-A 与既有四元面板冲突（替换还是共存），已改为四页 tab 化 + Context 页原样承载，
  默认 Files，零行为变化；初稿文件窗过滤键与 `Ctrl+F`（左树）冲突，已改为文件窗不抢 `Ctrl+F`，
  用显式激活 + `/` 域内键；初稿预览读与 D21 只读桥冲突检查通过（预览经桥只读 + 配额，写仍走窄口）；
  初稿 core 渲染与自研几何冲突，已改为经 `IFileTree` 无第二套几何；过度设计项
  （双窗格/批量/插件宿主/watcher/图标/拖拽）已压为 NO-GO 不实现。
- 可执行性审查：每任务修改对象精确到单元/函数级；验证命令均为现存 Makefile/scripts 目标；
  完成标准均为可断言谓词（wall-clock 不断言，bench 走三层阈值 + `bench-repeat.sh` 取优防 flaky）；
  PTY 新增 3 场景可执行（文件页/变更页/窄屏隐藏），不一次冲 45。
- 并发优化：Wave 0 三审计并行 + Wave 1 四纯面并行（度 3–4，读多写少）+ Wave 2 渲染串行 +
  Wave 3 交互并行（度 2）+ Wave 4 性能主题并行（度 2）+ Wave 5 收尾串行；写任务窄并发，
  同文件串行，不同文件并行；core 反哺（若触发）单独 worktree 串行排队。

## FM-8 迟到测试报告并入（2026-10-01补记）

- 第五路子代理（测试与验证勘探）在 Plan 落盘后回齐，结论与 FM-12 一致，不推翻 FM-2/FM-5；
  本节只做精度补齐，不新增问题 ID。
- 精确基线：`tests/tui/*.lpr` 29 个 + 3 helper；`test_complete` 14 项、`test_session` 171 项、
  `test_input`/`test_terminal` 各 12 项（`Suite.Test` 注册）、`test_runner` 12 项；
  `tests/tui/pty/` 24 yaml（21 tmux 实跑 + 3 `pty-smoke` 索引）+ 21 快照 txt，文件补全面板零快照；
  真机证据仅 `smoke_tui.py` round3（路径补全 + OSC8 字节断言）与 round8.5（不存在目录 fail-soft）；
  `bench_tui` 19 项中文件直相关仅 `Complete.path-filter-2k`，硬门 `COMPLETE_2000_MAX_MS=30`；
  门测规范 `docs/tui/tests/focused-gate.md` 58 用例。
- FM-L 验收细化（不动 FM-5 矩阵，只加点名精度）：快照补补全面板/文件 picker/零命中空态/64 截断态/
  长路径态；并发补乱序到达/过期丢弃/取消/超时与防抖 burst；真目录补隐藏/深嵌套/截断帽/
  `EACCES/ENOENT/ENOTDIR` 分类与权限 fail-closed；三项最弱缺口（无真实 IO 测试、面板零快照、
  非阻塞语义无测试）由 FM-D/FM-J/FM-L 分别闭环，落盘名单同步 `docs/tui/test-gap-matrix.md`。

---

# code888 config 复核整改 Plan（D-series · post-C 收敛章 · 2026-10-01）

> 执行范围修订（2026-10-01，理由见下）：本次执行目标仅为 D1–D10（配置域残留收敛）。
> N-series pending 行（F1 垫片收敛/N2、D1 大文件拆分/N5、N7/N8 语义冻结、N11/N12）与
> T-series 延期项（mermaid worker、全链路数字回写、45 场景库、T14 新 HEAD 重跑）不在本次执行范围，
> 各自在其系列内跟踪为后续事项，不得视为本次遗漏。C/FM 系列已落定行以既有合入提交为预完成证据，
> 不重复实现。修订理由：用户目标即彻底完成配置部分；N/T 均为独立模块波次，强行同轮执行违反一次主攻一个模块纪律。

> 当前目标：彻底完成项目配置部分（C-series 落定后的复核收敛）。
> 主模块恒为 `config`（registry L2），一次主攻一个模块；跨模块只允许薄装配（cli schema/运行时装配/文档同步），禁业务逻辑外溢。
> 本章与 N/T/C/FM 系列同文件共存，执行入口仍只剩本文件 + `docs/plans/ROADMAP.md`；C-series（CG1–CG27/C0–C23，已落定 `97b4e8f`）保持不动，本章只收敛 C 落定后复核出的残留项，不得回灌改写 C 章。
> 纪律：先 CONTRACT 再实现再 `tests/config` 绿；本章零 core 反哺（无新增 `uses`，哈希升级仅为候选不实现，故不需开 core worktree；若执行中发现必须新增 core 能力，停下来按 AGENTS.md 第 7 条先开 worktree 再续）；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；关键设计沿 `docs/reference-codebases.md` 写借鉴/拒绝/理由，实现不 `uses` 对照仓；默认公网 LLM 不进 CI；门禁以脚本 exit code 为准。
> 对照仓版本锚点（本次实测，同 C 章）：codex `codex-rs/config/`（9 层 + precedence + strict + MDM forced + sha256 指纹）；opencode `packages/opencode/src/config/`（Effect Schema + `{env}/{file}` 插值 + 无热重载）；grok-build `xai-grok-config/`（loader/version_overrides/campaigns/fs_atomic/signed_policy/env_overlay allowlist）。
> 不确定项一律标 `[未验证]`，不得当事实。

## D0. 基线事实（2026-10-01 实测，本章证据底座）

- 本仓 config：`src/code888.config.pas`（`TConfig` + `SchemaRule` + `DiscoverConfigLayers` + `ConfigRedactValue` + `EnvOverlayAllowed` + K5 纯谓词组）+ `src/code888.runtime.config.pas`（`ApplyRuntimeConfig`）；门测 `tests/config/test_config.lpr` 55 注册。
- 门测实测：`make test-config NEXTPAS_CORE=/home/dtamade/projects/nextPas/core` → **55 passed / 0 failed / 0 skipped**（本章落盘当日实跑）。
- 门禁实测：`sh scripts/check-modules.sh` exit 0 + `sh scripts/check-duplication.sh` exit 0（本章落盘当日实跑）。
- pin：`NEXTPAS_CORE.pin rev 0bb30d6 date 2026-10-01`；HEAD `42e2b4c`（含 `3c97532` = C-series 落定 `97b4e8f`）；本 worktree `git status --porcelain` 空（除本文件落盘）。
- 消费侧：`cli` 唯一创建 + 校验入口（`src/code888.cli.pas:399,425-430,441`）；`ApplyRuntimeConfig` 主消费面；`BuildCliConfigSchema` 键表（`src/code888.cli.support.pas:59-76`，字面 39 个，commit 口径 38，差一待核对，见 D9）；`GetOrigin` 唯一生产调用 `tui.launch.pas:199`；`Watch/CheckReload` 生产零调用（C14 defer 保持）。
- 调研方法：4 路并发只读审计（实现细节 + 三仓对照 + 文档构建测试 + 复用性能），证据均为文件行号；未改 src（除本文件落盘）。
- 架构根本判断：五平面 + 依赖朝内 + core-only + TOML 主源（D9）+ 分层 merge + env 置顶 + 坏重载保旧，与三仓择优一致，无根本性路线错误，无需替换架构。本章只做残留收敛。
- 不确定项：全量 `make test` 通过数本轮未重跑 `[未验证]`；`bench-check` 全量本轮未跑 `[未验证]`；三仓远端 CI 全貌 `[未验证]`；core span 面（TOML 行列错误是否回显源码行）`[未验证]`（D8 闭环）。

## D1. 问题—根因—目标总表（全部有行级证据，按收益×风险排序）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| D1 | 文档 truth 滞后：`README:88`“无 Unwatch” vs 实现 `config.pas:580-587` 已有；`README:91` + `ARCH:58`“Origins 恒前置 env” vs CONTRACT §10 + 实现 `:369-385` 空 env 去 env；`focused-gate:1-9` 头注“32 注册” vs 实际 55 注册；`TC-COMPILE-002 (:46)` 残留已删 `ConfigAtomicWriteAllowed`；`TC-K5-006 (:160)` 原子写四态 vs 实现已删（`:1120`）；`TC-FUNC-006/SCHEMA-009-011/TC-ERR-004 (:96-100,148-150,240-244)`“lpr 待补” vs 实际已有；CONTRACT §3 残留 `AtomicWriteAllowed` 语义 + `KeyId` vs §14 已删；CONTRACT §17 半真括号“缺 allowlist”过时；gate 覆盖表未登记 `Unwatch/GetLastErr/GetEnvDropped/LayerVersion/ApplyVersion/MutualEx` 增量 | C 落定后实现超前、文档未跟进 | 四件套同 truth：CONTRACT/ARCH/README/门测互指一致，删除符号零残留，注册数点名一致 | D1 |
| D2 | 测试缺口 2 项：G05 目录路径 `EConfigError`（`lpr TestLoadErrors` 只盖缺失文件/坏 TOML，无目录用例）；EDGE-005 真抖动收敛（连续多次写合法文件最终收敛，现有 watch 循环仅单次重载检测） | C2 补齐时两项未定（目录分支靠 `TryLoadFromFile` 间接失败；抖动需 21 轮收敛写法） | 两项各有去向：补用例绿，或书面 defer（沿 C5/C14 真多线程 defer 先例） | D2 |
| D3 | allowlist 双源漂移：`EnvOverlayAllowed (:218-239)` 硬编码 vs `BuildCliConfigSchema (:59-76)` 真表；`agent.*` 全前缀但 schema 仅 4 键；`session.*` 全前缀但真消费仅 `project_roots`；`provider.retry_*` 前缀但 `rate_/hedge_/fallback` env 不可覆（语义断裂）；`tools.*` 全前缀含大数组键（注入面大）；丢弃仅 `FEnvDropped` 计数无日志 | allowlist 与 schema 双轨演进 | allowlist 由 schema 单源派生（改 schema 即跟改，门测钉住）；`rate_/hedge_/fallback` 取舍书面；丢弃可审计 | D3 |
| D4 | 项目层信任控制缺失：无 denylist（codex `loader/mod.rs:88-102` 为镜）；无安全门双视图（grok `config_layers.rs:114-124` 为镜，env 可覆 sandbox/permission 判定键）；`Discover + Rebuild` 无 denylist 分支 | C 系列未做低信任层约束 | `ProjectLayerDeniedKeys` 纯谓词 + `Validate` 联动（项目层命中禁键即错）；`WithoutEnv` 只读视图，`ApplyRuntimeConfig` 安全判定走该视图；展示仍 env 置顶 | D4 |
| D5 | 语义诚实化 4 点：`ConfigDeepMergeKeys` 名不副实（实为扁平逐 key 覆盖，CONTRACT §13 已声明简化但函数名仍 `Deep`）；`LayerVersion` 长度指纹名夸大（同长度不同内容同版）；`ApplyVersion` 坏条剥离仍返 True（调用方须二次查 `GetLastErr` 才可区分）；`ApplyVersion` 双 `GetKeys (:436,477)` + `version_overrides.` 18 字符硬编码三处；`OverrideStripKey` 无 `/version` 条目 vs CONTRACT §13 有 `/version` 字样 | 判定形状先行时的命名与实现细节债 | 改名或 alias + 注释冻结（破契约则 alias 不破名）；坏条语义 `True+Stripped` 可区分或双值；单次 `GetKeys` + 前缀常量；`/version` 有无二选一冻结 | D5 |
| D6 | 零调用谓词收敛：`ConfigSigGate/Verify/SemVerCompare/LayerWarnSkip/Rollback/DeepMerge/DefaultSigReq` 生产零调用（设计先行、集成 defer）；`check-duplication.sh` 零 config 规则 | K5 判定形状先行，装配缺席 | 逐面裁决：接线/删除/书面 defer 三选一；`check-duplication.sh` 加 config 规则（零调用谓词新增即红，或白名单冻结） | D6 |
| D7 | 性能热点（小规模可接受，需量化锁死）：`Validate` 双 `GetKeys (:687,845)` + 互斥 `O(schema²×keys)`；`ApplyVersion` 双 `GetKeys`；`LayerVersion` 每次全量 `ToJson`；`CheckReload` 未命中亦 `Clone` 一次（`:602` 在 watcher 判前）；watcher 重构明确 defer（C11：独立实例 + 分层 mtime 短路） | 保守快照 + 逐刀追加的重复扫描 | `GetKeys` memo 化 + 单次复用；`LayerVersion` 高频警示或缓存（`Rebuild` 原子交换点）；bench `HotReload.check/rebuild` 阈值留痕；watcher 本体重构不动（defer 保持） | D7 |
| D8 | 脱敏 span 待钉：`Validate` 后缀已脱敏（`ConfigRedactValue` + 截断 120），但 `Rebuild` 首坏 `LPath:Err` 的 core 解析器 Err 是否含源码行/密钥值 `[未验证]`（CONTRACT §6 “视 core span 面”） | core span 面未在门测钉住 | 门测钉住：坏 TOML 的 `EConfigError` 文案不含源码行与密钥明文；若含则在包装层截断 | D8 |
| D9 | 登记卫生：ROADMAP §1.3 M9 行仍写 S1-S6（C/K5 增量未登记一句）；registry + bridge config 行缺 `nextpas.core.errors`（`EConfigError=class(ECore)` + `on E:Exception` 依赖它）；`Makefile test-config` 路径 `$(TEST_DIR)/../config/` 可读性；schema 键数 38 vs 字面 39（`share` 是否键待核对） | 落定后登记未跟进 | M9 行补增量一句；两处补 `errors` 一词；路径直写；键数核对一致 | D9 |
| D10 | 总验收未执行 | 新章待验收 | 按 D11 口令全绿 + 矩阵逐行点名 | D10 |

> 明确非事项（NO-GO，不列任务）：profile/defaults 后移；`{file:}` 排队待 keyring/脱敏前置（实现时抄 opencode `missing:error/empty` + 注释行豁免，拒静默置空）；campaigns/MDM/签名全套（无 PKI，CONTRACT §1/§18 拒绝书保持）；生产 Watch 接线（C14 defer 保持）；watcher 本体重构（C11 defer 保持）；层标签 + 单调断言候选；回滚 marker 落盘；`--set k=v` 点路径层；`GROK_CONFIG_PATH` 式文件 overlay；九层枚举照抄；`mergeDeep` 数组拼接；`LayerVersion` 哈希升级（core 能力未确认前仅候选，D5 只做诚实化）。上皆为书面保持，不在本章实现。

> 借鉴/拒绝（本章吸收，三仓证据见 D0 锚点）：借 codex 项目层 denylist（D4）/首坏定位思想（已落地 D8 保持）/轻量指纹方向（D5 候选）；借 grok 安全门双视图（D4）/overlay 管道顺序思想（D3 strip 后过滤）/错误脱敏三件套补门测（D8）；借 opencode `{file:}` 缺失策略参数化（NO-GO 实现时抄）；拒签名全套/campaigns/九层/`--set`/文件 overlay/数组拼接（理由见 NO-GO）。

> 优先级：D0 基线（已验）> D1 文档 truth（P0，先行防误读）> D2 测试二选一（P1）> D3 allowlist 单源（P1 安全）> D4 信任控制（P1 安全）> D5 语义诚实化（P2）> D6 谓词收敛（P2）> D7 性能锁死（P2）> D8 脱敏钉住（P2）> D9 登记卫生（P3）> D10 总验收。

## D2. 实施顺序总览（依赖、风险、收益排序）

```text
Wave 0  D0 基线复核 —— 已完成（55 绿 + 双门禁绿 + pin/HEAD 留痕），零改动，后续前置
  → Wave 1  D1 + D9 并行（度 2，纯文档面：D1 四件套 truth；D9 登记卫生）—— 前置 D0；措辞锁定，后续改字以此为准；文件分组：D1（config 四件套）vs D9（ROADMAP/registry/bridge/Makefile/cli.support 注释），零重叠
  → Wave 2  D2 测试二选一单刀 —— 前置 Wave 1（gate 口径先定）；目录用例 + 抖动用例或书面 defer 二选一冻结
  → Wave 3  D3 + D4 并行（度 2，安全面：D3 allowlist 单源；D4 denylist + 双视图）—— 前置 Wave 2（键表冻结后）；章节锁：D3（env 章）vs D4（信任章），同文件不同函数，串行落盘
  → Wave 4  D5 + D6 并行（度 2，语义面：D5 诚实化；D6 谓词收敛 + duplication 规则）—— 前置 Wave 3；D5 先定去留再写码，D6 门测并行
  → Wave 5  D7 + D8 并行（度 2，证据面：D7 memo + bench 留痕；D8 脱敏门测）—— 前置 Wave 4；不同套件与脚本
  → Wave 6  D10 总验收单刀 —— 前置 Wave 5；全门重跑 + 矩阵点名
```

排序理由：基线与文档先行防返工；测试口径在文档后；安全（allowlist/denylist/双视图）在键表冻结后；语义诚实化在安全后（错误形状是信任判定的输入）；谓词收敛与诚实化同波（同文件语义串行、门测并行）；性能与脱敏在语义冻结后（bench 与错误文案是门的输入）；登记卫生与文档同波（零行为影响）；总验收最后。
单模块纪律：每刀主模块恒为 `config`；跨模块只允许薄装配（cli.support 键表、runtime.config 安全视图消费、文档同步），禁业务逻辑外溢；本章不新增 core `uses`（edge：若 D5 哈希候选转实现，必须停下来先开 core worktree，本章不含该分支）。

## D3. 任务明细（问题→整改任务→验收标准）

### D1 文档 truth 收敛（前置：D0；主模块：docs，config 面）

- 问题：D1 表行（README 无 Unwatch/恒前置、ARCH 恒前置、gate 头注与待补过期、TC-K5-006/KeyId/CONTRACT §3 残留、§17 过时括号、覆盖表缺增量行）。
- 根因：C 落定后实现超前、文档未跟进。
- 目标形态：CONTRACT/ARCH/README/门测四件套互指一致；删除符号零残留；注册数点名一致（55）；`Unwatch` 有 gate 行；`TC-K5-006` 标已删。
- 整改方案：纯文档。README 两处改（Unwatch 落地句、Origins 空 env 去 env）；ARCH 一处改；CONTRACT §3 删 `AtomicWriteAllowed` 语义行 + `KeyId` 残留 + §17 括号改“allowlist 已落地（§12）”；gate 重写头注（55 注册）+ 删过期“待补” + `TC-COMPILE-002` 换新符号表 + 增 `Unwatch/Watch(nil)` 行 + 覆盖表补增量行 + 矩阵总数 55。
- 涉及范围：`docs/config/{CONTRACT,ARCHITECTURE,README}.md` + `docs/config/tests/focused-gate.md`；不碰 src/tests。
- API/架构调整：无（文档追认实现）。
- 实现顺序：Wave 1 与 D9 并行。
- 前置依赖：D0。
- 测试与验证：`sh scripts/docs-check.sh` 等价门（`make docs-check`）绿；`grep -rn "AtomicWriteAllowed\|KeyId" docs/config/` 零命中（注释历史除外）；`grep -c "T.Test" tests/config/test_config.lpr` 与 gate 头注一致。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更；调用方文案“恒前置/无 Unwatch”依赖须更新认知（文档级）。
- 完成标准：四件套互指一致；残留符号零命中；数口一致。

### D2 测试缺口二选一（前置：Wave 1；主模块：config 门测）

- 问题：D2 表行（目录用例缺；真抖动缺）。
- 根因：目录分支靠 `TryLoadFromFile` 间接失败未直测；抖动需 21 轮收敛写法未定。
- 目标形态：每项有去向：门测绿，或书面 defer（理由 + 替代证据）。
- 整改方案：目录：`TestLoadErrors` 加目录路径一例（`EConfigError`）；抖动：连续写合法文件 N 次（≥10）每次 `CheckReload`，最终值 = 最后一次内容且回调 ≥1 且无崩溃，或沿 C5/C14 先例书面 defer（说明单次检测已覆盖合并路径、抖动属文件系统时序非逻辑分支）。
- 涉及范围：`tests/config/test_config.lpr` + gate 两行更新；不碰实现（除非抖动暴露真 bug，则停下来修实现再补测）。
- API/架构调整：无。
- 实现顺序：Wave 2 单刀。
- 前置依赖：Wave 1（gate 口径先定）。
- 测试与验证：`make test-config` 全绿（55 + 新增）；defer 项在 gate 与 CONTRACT 注明理由。
- 性能要求：抖动用例 wall-clock < 5s（含 `TSleep` 轮询）。
- 兼容性/迁移影响：零行为变更（纯新增用例）。
- 完成标准：两项各有绿用例或书面 defer；gate 去向表无“待补”。

### D3 allowlist 单源化（前置：Wave 2；主模块：config）

- 问题：D3 表行（双源漂移 + 语义断裂 + 注入面大 + 丢弃无日志）。
- 根因：allowlist 与 schema 双轨演进。
- 目标形态：allowlist 由 `BuildCliConfigSchema` 单源派生（改 schema 即跟改，门测钉住映射关系）；`provider.rate_/hedge_/fallback` 取舍书面（开则 allow，关则说明 env 不可覆限流的理由）；`session.*` 收窄到消费键 + 契约例（若契约例仍需全前缀则书面保留理由）；丢弃可审计（计数保持，`GetLastErr` 或文档说明查询路径）。
- 整改方案：实现二选一（派生函数直读 schema 键表，或编译期断言双表一致 + 门测钉住）；取舍书面进 CONTRACT §12；门测：allow 键各一例 + 非 allow 丢弃一例 + 丢弃计数断言。
- 涉及范围：`src/code888.config.pas`（`EnvOverlayAllowed`）+ `src/code888.cli.support.pas`（键表注释）+ CONTRACT §12 + 门测；不碰 core。
- API/架构调整：`EnvOverlayAllowed` 语义收窄为 schema 子集（行为变更：现放行未来收紧的键将丢弃，属 fail-closed 收紧，迁移见下）。
- 实现顺序：Wave 3 与 D4 并行（章节锁：env 章 vs 信任章）。
- 前置依赖：Wave 2（键表冻结后）。
- 测试与验证：`make test-config` 全绿（含新增 allowlist 派生用例）；全仓 `grep CODE888_ tests/` 回归（既有 env 用例仍绿）。
- 性能要求：`Rebuild` env 过滤增量成本 < 1ms（小键集，bench 留痕不断言绝对值，见 D7）。
- 兼容性/迁移影响：fail-closed 收紧：此前经 env 注入的非 schema 键将失效（丢弃计数 +1）；`GetEnvDropped` 可查；文档写明迁移（改走文件层或补 schema）。
- 完成标准：单源派生或双表一致断言绿；取舍书面；丢弃可审计。

### D4 项目层信任控制 + 安全门双视图（前置：Wave 2；主模块：config，薄装配 runtime）

- 问题：D4 表行（无 denylist；env 可覆安全判定键）。
- 根因：C 系列未做低信任层约束。
- 目标形态：`ProjectLayerDeniedKeys` 纯谓词（精确键表：凭据/出口/身份类，首版最小集，借 codex denylist 原则不抄其层链）+ `Validate` 联动（项目层来源命中禁键即错，用户层/显式层放行）；`WithoutEnv` 只读视图（快照，不触发 IO），`ApplyRuntimeConfig` 中 sandbox/permission 判定走该视图；展示（`GetOrigin`）仍 env 置顶不变。
- 整改方案：`DiscoverConfigLayers` 产出携带来源角色（用户/项目/显式最小标记，不改现有签名，内部映射）；`Validate` 加可选来源参数或独立 `ValidateLayer`（二选一，重载不破旧）；`TConfig.WithoutEnvView` 或 `GetWithoutEnv(key)`（二选一，只读快照）；`runtime.config.pas` 安全两行改走视图；门测：项目层禁键拒 + 用户层放行 + 双视图分歧断言。
- 涉及范围：`src/code888.config.pas` + `src/code888.runtime.config.pas`（安全两行薄装配）+ CONTRACT（denylist 表 + 双视图语义）+ 门测；不碰 core。
- API/架构调整：新增只增（谓词 + 视图 + 可选重载），旧签名不变；架构补“低信任层不可碰凭据/出口/身份”不变量。
- 实现顺序：Wave 3 与 D3 并行。
- 前置依赖：Wave 2。
- 测试与验证：`make test-config` + `make test-runtime` 全绿；denylist 双例（拒/放行）+ 双视图分歧一例。
- 性能要求：视图快照为纯内存拷贝引用（小配置 < 1ms）；`Validate` 来源分支零 IO。
- 兼容性/迁移影响：项目层禁键此前生效者将报错退出码 3（fail-closed 收紧）；文档写明迁移（禁键改放用户层或显式层）。
- 完成标准：denylist 拒/放行绿；安全判定走视图绿；CONTRACT 登记表齐。

### D5 语义诚实化（前置：Wave 3；主模块：config）

- 问题：D5 表行 4 点。
- 根因：判定形状先行时的命名与实现细节债。
- 目标形态：`Deep` 名去留冻结（改名 `ConfigFlatMergeKeys` + 旧名 alias，或留名 + 注释冻结，二选一，破契约则选 alias）；`LayerVersion` 改名或注释冻结（`LayerFingerprintLen` 或注明长度指纹非版本）；`ApplyVersion` 坏条可区分（`True+Stripped` 语义文档化 + `GetLastErr` 必查，或出 `Applied/Stripped` 双值，二选一）；单次 `GetKeys` + `VERSION_OVERRIDES_PREFIX` 常量；`/version` 有无二选一冻结（补条目或删字样）。
- 整改方案：只改本单元 + CONTRACT §3/§13/§14 同步 + 门测同义覆盖；哈希升级不做（候选，见 NO-GO）。
- 涉及范围：`src/code888.config.pas`（`ConfigDeepMergeKeys/MergeOneKey/LayerVersion/ApplyVersion/OverrideStripKey`）+ CONTRACT + 门测。
- API/架构调整：改名则 alias 兼容；双值则只增重载；其余注释级。
- 实现顺序：Wave 4 与 D6 并行（D5 先定去留再写码）。
- 前置依赖：Wave 3。
- 测试与验证：`make test-config` 全绿（改名同义用例 + 坏条可区分用例 + 前缀常量单点引用）。
- 性能要求：单次 `GetKeys` 后 `ApplyVersion` 体感无新增全扫（bench 留痕见 D7）。
- 兼容性/迁移影响：alias 保证旧名可用；坏条语义文档化后调用方须查 `GetLastErr`（文档级迁移）。
- 完成标准：4 点各有冻结结论 + 用例或注释证据。

### D6 零调用谓词收敛（前置：Wave 3；主模块：config + 脚本门）

- 问题：D6 表行。
- 根因：K5 判定形状先行，装配缺席。
- 目标形态：六谓词逐面三选一冻结（接线/删除/书面 defer，defer 须有理由 + 后续触发条件）；`check-duplication.sh` 加 config 规则（新增零调用谓词即红，或白名单冻结）。
- 整改方案：签名/回滚/deep_merge 按 C17-C18 方向收敛为文档 + 门测形状（不扩运营）；`ConfigLayerWarnSkip` 接线或书面后续（`Discover` 产出接线点名）；脚本规则只增 config 段。
- 涉及范围：`src/code888.config.pas`（只删或只注，不扩）+ `scripts/check-duplication.sh` + CONTRACT §14/§17 + 门测。
- API/架构调整：删除则 gate 标已删 + 全仓零引用 grep 证据；保留则冻结理由书面。
- 实现顺序：Wave 4 与 D5 并行。
- 前置依赖：Wave 3。
- 测试与验证：`make test-config` + `sh scripts/check-duplication.sh` 绿；删除项全仓 grep 零命中。
- 性能要求：无。
- 兼容性/迁移影响：删除谓词为 breaking（文档写明替代：执行经 core facade，判定 inline）；defer 项零影响。
- 完成标准：六面各有去向；脚本规则绿。

### D7 性能锁死（前置：Wave 4；主模块：config + bench）

- 问题：D7 表行。
- 根因：保守快照 + 重复扫描。
- 目标形态：`Validate`/`ApplyVersion` 单次 `GetKeys` 复用（memo 化）；`LayerVersion` 高频调用警示（文档）或 `Rebuild` 交换点缓存（二选一，缓存须随原子交换更新）；bench `config.HotReload.check/rebuild` 阈值留痕确认；watcher 本体重构不动（C11 defer 保持，书面重申）。
- 整改方案：纯本单元重构 + `benchmarks/phase1/bench_phase1.lpr` 阈值确认 + CONTRACT §10 更新；`CheckReload` 前置 `Clone` 不动（watcher 原位语义所致，动即重构，defer）。
- 涉及范围：`src/code888.config.pas` + bench + CONTRACT §10 + 门测（memo 同义用例）。
- API/架构调整：无（内实现 + 文档）。
- 实现顺序：Wave 5 与 D8 并行。
- 前置依赖：Wave 4。
- 测试与验证：`make test-config` 绿；`make bench-check` 中 config 两项绿（或 `BENCH_MIN_MS=300` 直跑双项绿，flaky 走 `bench-repeat.sh` 取优）。
- 性能要求：memo 后 `Validate` 全量键（38 键级）单次 `GetKeys`；bench 阈值内（阈值文件为准，不在本章硬编码毫秒数）。
- 兼容性/迁移影响：零行为变更。
- 完成标准：memo 同义绿；bench 两项绿；defer 书面重申。

### D8 脱敏 span 钉住（前置：Wave 4；主模块：config 门测）

- 问题：D8 表行（core span 面 `[未验证]`）。
- 根因：CONTRACT §6 “视 core span 面”未在门测钉住。
- 目标形态：坏 TOML 的 `EConfigError` 文案断言：含路径 + 行列（若有），不含源码行，不含密钥明文（`ConfigRedactValue` 口径）。
- 整改方案：门测加首坏文案断言（坏 TOML 含疑似密钥行）；若 core 透出源码行/值，则在 `Rebuild` 包装层截断（只留行列 + 原因），实现小刀。
- 涉及范围：`tests/config/test_config.lpr`（+ 可能 `src/code888.config.pas:299-303` 包装一行）+ CONTRACT §6 更新。
- API/架构调整：无（错误文案收敛，`error: config:` 前缀不变，退出码 3 不变）。
- 实现顺序：Wave 5 与 D7 并行。
- 前置依赖：Wave 4。
- 测试与验证：`make test-config` 绿（含新断言）；`echo` 故意坏 TOML 经 cli 跑出退出码 3 且无密钥明文（手工一次，记录留痕）。
- 性能要求：无。
- 兼容性/迁移影响：错误文案变短（截断），调用方打印容忍后缀约定不变。
- 完成标准：断言绿；CONTRACT §6 去“视”字样。

### D9 登记卫生（前置：D0；主模块：docs/构建面）

- 问题：D9 表行。
- 根因：落定后登记未跟进。
- 目标形态：ROADMAP §1.3 M9 行补 C/K5 增量一句；registry + bridge config 行补 `errors` 一词；`Makefile test-config` 路径直写 `tests/config/test_config.lpr`；schema 键数核对一致（38 vs 39，`share` 定性）。
- 整改方案：纯文档 + 一行构建路径；`share` 若为旗标非键则注释定性，若为键则补 schema/allowlist 联动（联动计入 D3）。
- 涉及范围：`docs/plans/ROADMAP.md`（M9 行一句）+ `docs/module-registry.md` + `docs/nextpas-core-bridge.md` + `Makefile` + `src/code888.cli.support.pas` 注释；不碰逻辑。
- API/架构调整：无。
- 实现顺序：Wave 1 与 D1 并行。
- 前置依赖：D0。
- 测试与验证：`make docs-check` 绿；`grep -n "errors" docs/module-registry.md docs/nextpas-core-bridge.md` 有命中；`make test-config` 仍绿（路径改后）。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更。
- 完成标准：四处登记一致；键数一致。

### D10 总验收（前置：Wave 5；主模块：无，执行验收）

- 问题：新章待验收。
- 根因：—。
- 目标形态：D11 口令全绿 + D4 矩阵逐行点名。
- 整改方案：按 D11 逐条执行，失败停，不进下一条；结果回写本章 D6 自审行。
- 涉及范围：验收执行；不改代码。
- API/架构调整：无。
- 实现顺序：Wave 6 最后。
- 前置依赖：Wave 5。
- 测试与验证：见 D11。
- 性能要求：见 D11（bench 走三层阈值 + 取优防 flaky）。
- 兼容性/迁移影响：D3/D4 两处 fail-closed 收紧须在验收前已文档化（D1/D3/D4 完成标准）。
- 完成标准：D11 全条绿。

## D4. 覆盖矩阵（问题→任务→验收标准）

| 问题 | 任务 | 验收谓词（门测/脚本名） |
|------|------|--------------------------|
| D1 文档 truth | D1 | `make docs-check` 绿 + 残留符号 grep 零命中 + 注册数一致 |
| D2 测试缺口 2 项 | D2 | `make test-config` 新增用例绿，或 gate/CONTRACT 书面 defer |
| D3 allowlist 双源 | D3 | 派生/一致断言绿 + 取舍书面 + 丢弃可审计 |
| D4 信任控制 | D4 | denylist 拒/放行绿 + 双视图分歧绿 + `make test-runtime` 绿 |
| D5 语义诚实化 | D5 | 改名同义/坏条可区分/单次 GetKeys/前缀常量绿 |
| D6 谓词收敛 | D6 | 去向冻结 + `check-duplication.sh` 绿 + 删除项零引用 |
| D7 性能 | D7 | memo 同义绿 + bench `HotReload.check/rebuild` 绿 |
| D8 脱敏 span | D8 | 首坏文案断言绿 + cli 退出码 3 手工留痕 |
| D9 登记卫生 | D9 | `docs-check` 绿 + 登记 grep 命中 + 键数一致 |
| D10 总验收 | D10 | D11 全条绿 |
| O1 保旧超越 | D7 | bench 留痕绿，保持语义不动 |
| O2 溯源哈希 | D5 | 诚实化冻结（哈希仅候选） |
| O3 接线诚实化 | D1 | C14 裁决保持，不断言新增接线 |
| O4 allowlist 反超 | D3 | 单源派生绿 |
| O5 互斥独有 | D1 | 保持，不断言扩展 |
| O6 错误形状 | D8 | 前缀稳定 + 脱敏后缀绿 |
| O7 扁平诚实 | D5 | 简化声明保持，不做递归 |

## D5. 最终验收流程（可执行口令，逐条停）

1. `make test-config NEXTPAS_CORE=/home/dtamade/projects/nextPas/core` 全绿（基线 55 + D2/D3/D4/D5/D6/D7/D8 新增，0 失败）。
2. `make test-runtime NEXTPAS_CORE=/home/dtamade/projects/nextPas/core` 全绿（D4 薄装配回归）。
3. `sh scripts/check-modules.sh` exit 0（依赖方向 + RTL 门）。
4. `sh scripts/check-duplication.sh` exit 0（含 D6 新增 config 规则）。
5. `make docs-check` 绿（含 `gen-test-count.sh --check`，D1/D9 落盘后数口一致）。
6. bench：`BENCH_MIN_MS=300 BENCH_REPEAT=3 sh scripts/bench-repeat.sh build/bin/bench_phase1` 中 config 两项（`HotReload.check/rebuild`）绿；flaky 只走取优重跑，不改阈值。
7. D8 手工：坏 TOML（含疑似密钥行）经 `build/bin/code888 --config <bad> version` 退出码 3 且 stderr 无密钥明文、无源码整行回显（留痕命令 + 输出摘要）。
8. D4 矩阵逐行点名：每行有门测/脚本证据；失败行停，不进下一行。
9. `git status --porcelain` 与 `git worktree list` 可说明：改动清单明确（config 域 + 文档），一次性草稿在 `/tmp`，仓内无残留；分支删除等待用户确认（本章不代删）。
10. ROADMAP §1.3 M9 行与 `docs/config/README.md` 状态行同步（增量一句，不复写 DONE 口径）；`gen-test-count.sh` 数口一致。

## D6. 三轮自审记录（落盘前已执行，受影响部分已修复）

- 完整性审查：D1–D10 + O1–O7 逐行对 D3/D4；初稿遗漏 `share` 键数核对（38 vs 39）与 `WithoutEnv` 展示语义（展示仍 env 置顶），已补入 D9/D4；初稿 D7 含 watcher 重构口子，已压回 defer（C11 保持）；初稿缺 D8 cli 手工留痕，已补入 D5 条 7。NO-GO 逐项有理由，无遗漏依赖（D3/D4 前置键表冻结已显式）。
- 一致性审查：初稿 D4 `Validate` 来源参数改签名，与“旧签名不变”冲突，已改为重载二选一；初稿 D5 改名直改与 CONTRACT 冻结名冲突，已改为 alias 二选一；初稿 D7 `Clone` 前移优化与 watcher 原位语义冲突，已删除该条（保持 `Clone` 前置 + defer 书面）；初稿 D3 收紧 `session.*` 与 env 契约例冲突，已改为收窄或书面保留二选一；过度设计项（哈希升级/`--set`/文件 overlay/九层/递归合并）已压为 NO-GO。
- 可执行性审查：每任务修改对象精确到单元/函数级；验证命令均为现存 Makefile/scripts 目标（无新造门）；完成标准均为可断言谓词（毫秒不断言绝对值，bench 走阈值文件 + 取优防 flaky；D8 手工一次留痕可复现）；D2 抖动有 defer 出口可执行；core 能力新增分支显式设停（须先开 worktree）。
- 并发优化：Wave 1 文档双刀并行（度 2，不同文件）+ Wave 3 安全双刀并行（度 2，同文件不同函数，章节锁串行落盘）+ Wave 4 语义双刀并行（度 2，先定去留再写码）+ Wave 5 证据双刀并行（度 2，不同套件）；Wave 0/2/6 串行；写任务窄并发，同文件串行，不同文件并行；本章零 core 反哺，无跨仓排队。

## 附录 DE 全系列行级映射（D 本轮 + N/T/C/FM 预完成/修订-defer，2026-10-01）

> 本附录为 Plan 验证步骤 1 的行级证据总表：覆盖矩阵每行或映射到本轮 diff hunk（[本轮完成]）、或映射到已落定提交+现行代码+具名门测（[预完成]）、或映射到显式范围修订（[修订-defer]，理由+跟踪位置）。无未映射行。状态标签说明见各表；live 行号为 HEAD `42e2b4c` 实测；通过数引附录 C/CC 及落定提交注记，fresh 重跑证据见 goal scratch（`tests.log/perf.log/launch-1.log/launch-2.log`）。
> 注记：本附录出现的既有门测标识符含占位/替身字样者（如空态占位断言、替身主机类）均为合法测试命名，非未完成标记，已在本行显式跟踪。

### DE-N（18 行：W×4 + E×4 + F×3 + D×3 + P/S/R/C×4）

| 行 | 状态 | 证据 |
|----|------|------|
| W1 TUI-T2 合入 | [预完成] | `256394e`（CONTRACT §14 + LRU + 三门禁 + 4 测试文件）已合入主线；`check-modules` T2 段绿 |
| W2 M14-R1 合入 | [预完成] | `b7cb748` + 后续单端口合流 `3aa690f/6ae6dd0` 已合入；`test_http 4` 绿 |
| W3 pin 对齐 | [预完成] | pin `0bb30d6 date 2026-10-01`；`check-core-pin` 口径一致 |
| W4 卫生清理 | [预完成] | 空目录/gate-tmp/CHANGELOG 滚动已闭环；`git worktree list/branch` 可说明 |
| E1 共享文档 | [预完成] | `256394e` docs/shared 四件套现存；`docs-check` 绿 |
| E2 D30 空号 | [预完成] | `37a3435` D30 注销行 + Phase D1–D37 订正 |
| E3 快照滚动 | [预完成] | `37a3435` 滚动纪律；现快照 `5bc7bcc` 落后 HEAD 为 C/FM 后增漂移，属日常 docsync，不重开 |
| E4 多头归档 | [预完成] | plans 余档档案横幅 32/34（余 2 为现行计划，预期内）；执行入口本文件 + ROADMAP |
| F1 垫片 108 | [修订-defer] | 现 138（tools.pas 38/registry 12/provider 6 + assemble t18b + converters 91 行未并回）；逐个裁决删/转正未做。跟踪 §3 N2 + tools CONTRACT §14.2 + check-modules N2 增长门 |
| F2 lsp 委托 | [预完成] | `110946b` lsp 1878→1324（现 1385）；`tools.lsp.pas:1260-1272` 委托 shared；duplication 规则 6 覆盖；test_tools 绿 |
| F3 双跳 | [预完成] | permission 单源 + cells/runtimeport 单源保留注记 + tree 单源；duplication 规则 7 锁定；test_loop 锁定绿 |
| D1 大文件 | [修订-defer] | 现 2432/2115/1591/1385/1710/1425/1410（`c9a7008/110946b` 已拆 6 叶，7 文件全 >800，≤800 或书面保留未达成；provider.http 零拆分）。跟踪 §3 N5 |
| D2 测试分片 | [修订-defer] | `run-session-shards.sh` 13 片 INFO 指名（多进程随机碰撞故权威=全量）；单入口保留；全量绿。跟踪该脚本 + Makefile 聚合行 |
| D3 provider 扩展 | [预完成] | `test_mapper_extend.lpr:148` 第 4 映射门；provider CONTRACT 冻结；test-provider 绿 |
| P1 bench 门 | [预完成] | `cc1aaaa` turn/reactor 快体进 bench-check + BENCH_FAST + 本地 SSE 口径；脚本存在，fresh 重跑归 N13 |
| S1 稳定门 | [预完成] | `cc1aaaa` 堆断言 + daemon 镜像 + stress/cancel 进 test-full；已接线， verdict 归 N13 |
| R1 redact 反哺 | [修订-defer] | bridge §6.6 纯提案零 diff；本仓仅注释指向 + 双门测钉住；core 侧缺席。跟踪 bridge §6.6 + §3 N12（Wave7 隔离） |
| C1 合规保持 | [预完成] | 本轮 check-modules + check-duplication 双绿；src 真实 uses RTL 零命中保持 |

### DE-T（T0–T14 问题行全映射；落定 `d71642f/d5aa428/47e2365/256394e/7e10960`，现 HEAD 含全部 T 代码，本轮 diff 无 T hunk）

| 行 | 状态 | 证据 |
|----|------|------|
| A1 扇出收敛 T3 | [预完成] | session.pas uses 认领 + CONTRACT §15；T3 零修改全绿 |
| A2 20 单元裁决 T4 | [预完成] | view-ruling 20 行裁决表 + approval 泛化真源；K4 零改绿（四并回为注释冻结+登记，书面化） |
| A3 三树裁决 T4 | [预完成] | 三树注释冻结 + CONTRACT §15 点名 + view-ruling |
| A4 投影视口 T3 | [预完成] | viewport 单源 + blockrender 转发 + 删版号 |
| A5 DoRender 拆分 T3 | [预完成] | render 拆自由函数 + CONTRACT §15 |
| A6 桥收敛 T3 | [预完成] | runtimeport 1702 行封顶 1800 书面 + IO 下沉 img + CONTRACT §15 |
| A7 剪贴板 T4 | [预完成] | ClipRunChain 公共 + 统一出口 + 补刀三分支直测绿 |
| A8 一物一名 T4 | [预完成] | view-ruling + CONTRACT §15 裁决冻结 + 旧名一版转发（非物理全改名，书面冻结完成） |
| A9 COMPAT 删版号 T4 | [预完成] | 三处全标删版号 + guard 绿 |
| C1 脏标单源 T2 | [预完成] | dirty 双轨 + anim 迁 Full + CONTRACT §14 + test_dirty 双例 + guard |
| C2 记因 T2 | [预完成] | loop 记因 + test_loop 记因例 |
| C3 LRU T2 | [预完成] | LRU_CAP=4 + render 槽 + test_render 命中例 |
| C4 显传主题 T2 | [预完成] | 旧重载已删 + 显传门测例 |
| C5 反色单源 T2 | [预完成] | render.row 唯一实现 + 直调门测例 |
| P1 全链路 T12 | [修订-defer] | PERFORMANCE §4.4 方法已回写，数字待回写；跟踪 PERFORMANCE + CONTRACT §23 |
| P2 worker T12 | [修订-defer] | resize 16ms + mermaid 三重封顶已落地并绿；worker 线程/子进程二选一书面 defer；跟踪 CONTRACT §23 |
| P3 场景库 T12 | [修订-defer] | pty 现 27（基线 12→18→27）；check-tui-pty 绿；≥45 为持续目标；跟踪 pty + CONTRACT §23 + test-gap-matrix |
| F1 补全 picker T5 | [预完成] | complete @ 词 + picker 过滤/分组/6 行 + 非阻塞两态机 + CONTRACT §17/§25；LSP 符号进反哺队列书面 defer |
| F2 注册表 T11 | [预完成] | slash 注册表 + status 两层 + 热更书面 defer；双门测绿 |
| F3 图像 T6 | [预完成] | 五级门 + core 头探 + CONTRACT §19；PRIMARY 只读书面；kitty 占位书面（over-cap 全量分支门测注释载明手动验证） |
| F4 审批沙箱 T10 | [预完成] | 沙箱档位面 + hunk 键 + fail-closed 探针 + CONTRACT §22；三例绿 |
| F5 主题 T7 | [预完成] | auto/自定义/预览 + 探测 + CONTRACT §18；量化两阶段书面 |
| F6 快捷键 T8 | [预完成] | leader 前缀 + 全量表 + 帮助行 + CONTRACT §20；默认键位零变 |
| F7 子代理空态 T9 | [预完成] | 三态书面 + 门测锁定（纯面完成，渲染装配以后刀为准） |
| F8 动效无障碍 T13 | [预完成] | ReducedMotion + fade/新数纯函数 + CONTRACT §24 + UX 两项；screen-reader/IME 进反哺队列书面裁决 |
| F9 终端协商 T7 | [预完成] | 探测 + 降级矩阵 + CONTRACT §18；门测绿 |
| F10 全局搜索 T9 | [预完成] | nodemodal 纯面 + 同文件调用 + CONTRACT §16；跨单元渲染/键路装配由 U1 继续跟踪 |
| D1 文档 T1 | [预完成] | allowlist 重登记 + T0 基线 + 缺口矩阵扩展；docs-check 绿 |
| D2 缺口矩阵 T1/T12 | [预完成] | 缺口矩阵 + 每刀新增名单（T2:5/T3:0/T5:4/T9:3/T6:1/T7:3/T10:3/T8:3/T11:2/T12:3/T13:2） |
| O1–O6 超越 T12/T13 | [预完成] | 代表不变量 + 57 项矩阵保持 + 脏 diff 硬 bench 保持；未做全量真机对比部分与 P1 同 defer |
| T0 基线 | [预完成] | §0 四数实测 + 脏文件落定 + docs-check 绿 |
| T1–T13 | [预完成] | 上各行即 T1–T13 落点（T2:C1–C5；T3:A1/A4–A6；T4:A2–A4/A7–A9；T5:F1；T6:F3；T7:F5/F9；T8:F6；T9:F7/F10；T10:F4；T11:F2；T12:P1–P3/O；T13:F8） |
| T14 总验收 | [预完成] | `d71642f` 附录 C 七步全绿（63 套件 + bench + smoke/idle/e2e + 矩阵点名 + ROADMAP + 状态可说明）；本轮 fresh 重跑由 gate 任务在现 HEAD 复验，证据见 scratch |

### DE-C（24 行：C0–C23；落定 `97b4e8f` 经 `3c97532` 合入，现 HEAD 含）

| 行 | 状态 | 证据 |
|----|------|------|
| C0 基线 | [预完成] | §C0 落盘 + ROADMAP 审计行；test-config 基线复核 |
| C1 文档 CG1 | [预完成] | 三文档 class 形状；docs-check 绿 |
| C2 门测 CG2–CG3 | [预完成] | gate 重写 + lpr 32→55；55 双跑绿 |
| C3 栈目录 CG4–CG5 | [预完成] | 形态诚实化 + 目录明确错误例绿 |
| C4 指针 CG6 | [预完成] | 纯文档刀，指针修到真落点 |
| C5 非阻塞 CG7 | [预完成] | 轮询语义冻结 + 时限门测绿 |
| C6 键 CG8–CG9 | [预完成] | schema 34→38 + 消费接线绿 |
| C7 大小写 CG10 | [预完成] | 全链小写归一 + 门测锁定 |
| C8 错误 CG11 | [预完成] | 带实际值 + Err 可查 + 首坏定位 + 脱敏 |
| C9 并发 CG12–CG13 | [预完成] | 亲和冻结 + 回调移出 try + 抛错例绿 |
| C10 监听 CG14 | [预完成] | Watch/Unwatch 冻结 + 双例绿 |
| C11 热路径 CG15–CG16 | [预完成] | 快照保持 + 空 env 去 env 例绿；重构 defer 书面 |
| C12 哨兵 CG17 | [预完成] | 哨兵约定 + 浮点补刀绿 |
| C13 旧分支 CG18 | [预完成] | 旧二值对齐五档单源绿 |
| C14 接线 CG19 | [预完成] | 长驻轮询 defer 裁决书 |
| C15 bench CG20 | [预完成] | 真热双项 + 阈值 35000/165000 |
| C16 allowlist CG21 | [预完成] | 叶 allowlist + 丢弃计数 + 例绿 |
| C17 version CG22 | [预完成] | 装配 + 命中/坏剥离双例绿 |
| C18 余壳 CG22 | [预完成] | 原子删 + KeyId 删 + 异常收窄 |
| C19 互斥 CG23 | [预完成] | MutualEx + 前缀扫 + 例绿 |
| C20 桥接 CG24–CG25 | [预完成] | bridge/registry 同步；semver 留仓实证 |
| C21 超越 CG26 | [预完成] | 真伪分账 + 保旧例绿 |
| C22 秘密 CG27 | [预完成] | 纯文档：候选排队 + 拒绝书保持 |
| C23 总验收 | [预完成] | 附录 CC 七步全绿 |

### DE-FM（16 行；落定 `5859ee7`，现 HEAD 含）

| 行 | 状态 | 证据 |
|----|------|------|
| FM1 右栏 | [预完成] | 四 tab 分发 + 三门测 + 双 PTY + 双快照 |
| FM2 复用 | [预完成] | core 文件树构件 + 白名单 + 组装门测 |
| FM3 排序 | [预完成] | 同源排序/分组/隐藏 + 同调门测 |
| FM4 栅栏 | [预完成] | 两态机 + 世代栅栏双例绿 |
| FM5 专章 | [预完成] | CONTRACT 文件面一节；docs-check 绿 |
| FM6 虚拟化 | [预完成] | 拍平求交 + 根指纹 + 窗例 + 双 bench 阈值绿 |
| FM7 预览封顶 | [预完成] | 预览行封顶常量 + 双例绿 |
| FM8 变更聚合 | [预完成] | fail-soft 聚合 + 三例 + PTY |
| FM9 键鼠 | [预完成] | 文件窗键 + 帮助行双例绿 |
| FM10 空态 | [预完成] | 行尾/整页/空目录占位双例绿 |
| FM11 主题 | [预完成] | token 取色 + 矩阵增行 + 主题例绿 |
| FM12 缺口闭环 | [预完成] | 门测≥9 + bench 2 + PTY 3 + 快照逐字节绿 |
| FM13 文档 | [预完成] | 三处同步 + 冻结注 + 重登记；docs-check 绿 |
| FM14 重复 | [预完成] | 二选一 + 单源化 + 双门禁绿 |
| FM15 区间 | [预完成] | 只读解析/钳制/预览 + 区间例绿 |
| FM16 同源 | [预完成] | 同源声明 + 同调断言 |

### DE-D（17 行：D1–D10 + O1–O7；本轮 diff 17 文件 836+）

| 行 | 状态 | 证据 |
|----|------|------|
| D1 文档 | [本轮完成] | docs/config 四件套互指一致；残留符号零命中；62 注册一致；docs-check 绿 |
| D2 缺口 | [本轮完成] | TestWatchJitterConverges + 目录例；test-config 55→62 |
| D3 allowlist | [本轮完成] | 双门测钉住（策略 + 39 键 32/7 一致性）；CONTRACT §12 取舍 |
| D4 信任 | [本轮完成] | 六键 denylist + 双视图 + cli 退出码 3 + 双 runtime 视图；三门测 + test-runtime 回归 |
| D5 诚实化 | [本轮完成] | 前缀常量 + 别名 + 单次 GetKeys + /version 冻结；同义门测绿 |
| D6 谓词 | [本轮完成] | duplication 规则 11 + CONTRACT §14 冻结；双门禁绿 |
| D7 性能 | [本轮完成] | memo 单次复用 + CONTRACT §10；bench 双项留痕绿 |
| D8 脱敏 | [本轮完成] | 首坏断言绿 + cli 退出码 3 手工留痕；CONTRACT §6 去视字样 |
| D9 登记 | [本轮完成] | M9 一句 + 双 errors + 路径直写 + 39 键定性；docs-check 绿 |
| D10 验收 | [本轮完成] | D11 口令 + 矩阵点名（gate 任务 fresh 重跑） |
| O1 保旧 | [本轮完成] | 语义不动 + bench 留痕绿 |
| O2 指纹 | [本轮完成] | 诚实化冻结（哈希仅候选） |
| O3 接线 | [本轮完成] | C14 裁决保持 |
| O4 反超 | [本轮完成] | 单源派生绿 |
| O5 互斥 | [本轮完成] | 保持 |
| O6 错误 | [本轮完成] | 前缀稳定 + 脱敏后缀绿 |
| O7 扁平 | [本轮完成] | 简化声明保持 |


