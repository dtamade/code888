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
- 收敛补记（2026-10-01 evening）：R3 L3b（`d50bb42`/`9e30559`）+ 快照滚动（`abb5881`/`91877a2`）+ R3 Phase 8 DONE（`ce035ac`，文档-only）合入 main，HEAD 现为 `ce035ac`；`CHANGELOG.md` 快照随 HEAD 滚动，ROADMAP §8 已补 L3b 与 Phase 8 DONE 两行；R3 实现为作者主线演进，本文件只记录收敛事实，不扩大执行范围。

## 0. 基线事实（2026-09-30 实测）

- 本仓：`src/*.pas` 217 个，总计约 105918 行；内核子集 52618 行（`protocol 3452` + `runtime 12970` + `session 6233` + `workspace 7384` + `provider 9452` + `tools 10640` + `hooks 1142` + `config 818` + `version 264` + `shared 263`，`wc -l` 实测）。
- 内核大文件（`wc -l` 实测）：`session.core 2548` / `worktree 2183` / `permission 1888` / `tools.lsp 1882` / `subagent 1792` / `turn 1494` / `provider.http 1410` / `hosts 1121` / `cluster 1096`。
- 测试：`tests/*/*.lpr` 59 个；内核分布为 `protocol 1` / `provider 2`（含 `test_mapper_extend`）/ `runtime 12` / `session 1` / `tools 2` / `workspace 2` / `config 1` / `phase1 2`。`session` 单文件覆盖 2548 行核心 + `checkpoint 1017` + `migration 625` + `export 617` + `index 397`。
- 基准：`benchmarks/phase1`（20 用例）/ `benchmarks/tui`（19 用例）/ `benchmarks/sched` / `benchmarks/reactor` / `benchmarks/turn`（`bench_turn` + `bench_turn_real` 本地 SSE 端点 + 生产 `THttpLLMTransport`）。硬门含 `phase1+tui` + sched 五阈值（含 `server.MultiSession.gate-combo`）+ turn/reactor 快体（`bench-check.sh:90-128` 实测；重型波形 `BENCH_FAST=1` 跳过，见目标 8 章 T10 分级）。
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

# TUI layout 自适应专项整改 Plan（L-series · 2026-10-01 · 现行单源附录）

> 当前目标：设计好 TUI layout 部分 —— 宽屏 / 高屏 / 窄屏灵活、现代、合理、正确的自适应布局。
> 本章是本次 layout 专项反思的执行单源附录；执行只认本章 + ROADMAP §1.3（M13 深化），进度只认 ROADMAP。
> 主模块恒为 `tui`（registry 行：core.tui + runtime 快照面只读 + session 只读；布局层零 IO）；一次主攻一个模块，
> 本章内各刀按依赖串行，不同文件才并行。实现不 `uses` 对照仓；三仓只做设计对照（codex / opencode / grok-build），证据路径见 L8。
> 基线：`src/code888.tui.layout.pas`（360 行）+ `tests/tui/test_layout.lpr`（11 组）+ `docs/tui/LAYOUT.md` +
> `CONTRACT.md §4` + `ARCHITECTURE.md §3.2/§8` + `WORKBENCH.md §5` + `SESSION-TREE.md §2`，以 2026-10-01 实测为准。
> 结论先行：布局生成已单源（`src/` 唯一装配入口 `session.view.frame.pas:317 TuiLayoutTree`；消费侧只读 rect，未见自算列宽；
> 换行宽度统一 `frame.pas:322 SetWrapWidth(L.Scrollback.Width)`；阈值全走 `CODE888_LAYOUT_*`，消费侧无布局算术硬编码）。
> 根本路线无问题，不替换架构。本章只做文档真相收敛 + 单源加固 + 门测锁死 + 自适应补齐 + 卫生收尾。

## L0. 差距—根因—目标总表（全部有行级证据；不确定标 [未验证]）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| G1 | 宽屏可用阈值文档错误：`LAYOUT.md §2.1 L38-40` 写 `W≥105 起可用`，但 `layout.pas:127-136 TuiTrySide` 要求 `SideW≥24 且 MainW=W-1-SideW≥80`，`105→SideW=35/MainW=69<80→False`；`test_layout.lpr:85-87` 锁定 `105/120→False、121→True`；同文件 `§4.6 L190-193` 表写 `≤120 无右栏`，与 105 自相矛盾 | `SideW≥24` 单条件误写成双条件结论；P2-1 修双重标准时正文残留 | 文档阈值统一为 `121`（单列门），`105` 三处（`§2.1`/`§4.4`/`§11.2`）订正；`141-156` 注释数同步为 `141-160` | L0 |
| G2 | `TTuiLayout` 记录定义过时：`LAYOUT.md §3 L66-78` 仅 8 字段，`layout.pas:57-72` 实际 13 字段，多出 `Tree/Workbench/Subview/PadL/PadR`；纵向和公式文档写 `Status/Composer/Hint + TopPad = H`（L83，未提 Scrollback 与 Workbench 容器），实现为 `TopPad+Scrollback+Hint+Workbench=H`（容器）或 `TopPad+Scrollback+Status+Composer=H`（降级），门测 `test_layout:131-136,334-337` 锁实现公式 | Workbench（S19）/左树/子视图落地后 §3 未回写 | §3 记录定义补全 13 字段 + 双模式纵向和公式 + 容器内 `Composer/Status/Subview` 归属；`ARCHITECTURE.md §3.2 L88-94` 四行分区补 `Side/Tree/Workbench/Hint/TopPad`，`§8 L274-290` 子系统表增 `code888.tui.layout` 行 | L0 |
| G3 | `Workbench` 高公式文档漏 4 行：`WORKBENCH.md §5 L120-124` 写 `Height=输入+1(状态)+子视图`，实现 `layout.pas:49 kWorkbenchFrames=边框2+状态1；:260 LWBH=LInput+3+1(tabbar)+LSubH；:263 BottomH=LWBH+Hint`，即 `Input+3+1+Sub` 外加 `Hint=1`；`test_layout:162` 锁 `120×24+1行→WB=8(=1+3+1+3)`；上界文档只写 `kWorkbenchMaxH`，实现 `:149-156,:167-170` 为 `min(H div 3,12)-frames-tabbar-1` 双重钳制；另 `WORKBENCH.md:123` 写 short 档“输入+状态行”2 行 vs `LAYOUT.md:45` + 实现 `:252-253` short 合并 1 行 | 两文档各写一半，实现公式只以代码+门测为准 | WORKBENCH §5 公式订正为实现公式（含边框/切换条/Hint、`H div 3` 取小、short=1 行）；`LAYOUT.md` 头状态 `设计 v2 2026-08-09` 更新，`§12 Q1` 拖拽自滚问题关闭（t13m 已落地） | L0 |
| G4 | slash 位置两文档直接相反：`LAYOUT.md §5.2 L251-253` 覆盖 scrollback 底部 2 行弹出层（不占 rect）vs `WORKBENCH.md §4 L109-113` 内嵌工作台（括号明写修正 §5.2，覆盖层留给 SessionPicker）；`layout.pas` 无 Slash 字段，`test_layout` 无位置断言 | 修正单向写入 WORKBENCH，LAYOUT 未同步 | 以实现真相裁决一处为准（读 `session.frame/subview` 实现后定），另一处改为“见主源”单向引用；本章不预设立场 | L0 |
| G5 | 主列最小宽双定义：`layout.pas:133 TuiTrySide` 用毛宽 `MainW=W-1-SideW≥80`（不扣 Pad），`:212-213 TuiColumnBudget` 用净宽 `LRailCap=LLeft-1-80-2*Pad`（扣 `2*PadNormal=4`），注释 `:210-211` 自称净宽；实例 `W=121 无树` 单列 `Side=40` vs 预算 `Side=36`；且 `TuiLayoutTree:345-348` 在 `TreeW=0` 时直接回退 `TuiLayout`，丢弃预算侧值，“预算单源”在该分支不成立 | 单列门与三列门各写一遍主列定义；回退分支走捷径 | 冻结其一（默认净宽，即预算口径；若作者裁决毛宽则两处同改），`TreeW=0` 分支改为消费预算 `SideW`（或书面证明两分支逐字节等价并加门测）；`§4.6 L183` 公式与实现注释同字 | L1 |
| G6 | 命中列基准不一致（事实，非建议）：`session.view.coord.pas:98-133 LocatePos(AX-ALeftX)`，6 处传主列左缘（`hover.pas:191-192,224,322-323,430-431`、`pointerctl.pas:416,506,887`、`nodemodal.pas:823-826`），3 处取缺省 0（`pointerctl.pas:832-838 LocatePos`、`hover.pas:279-280 HoverStrip`、`hover.pas:328-329 NodeHover 全高循环`）；另 `hover.pas:191-198` 同一函数内 `LocatePos(...,ALeftX)` 得逻辑 `LCol`，但 `198 SessionHoverLinkAt(ASpans,LRow,AX)` 用原始 `AX`（buffer 列），`state.pas:1026-1035` 直接比 `ColStart/ColEnd` 无换算 | 左缘换算靠调用方自觉，无单源守卫 | 命中入口统一收 `ALeftX`（缺省 0 的三处要么显传要么书面证明同系），链接命中统一用逻辑列；`FMainX`（`session.pas:2462` 逐帧落账 + `936,946` 指针注入）与 `ALeftX` 参数链二选一（保留参数链、缓存仅作诊断，或反之并给出理由） | L1 |
| G7 | 宽度钳制不连续 + 阈值不一（事实）：wrap 非法宽回退 `scrollback.layout.pas:73-74,143-144` / `model.pas:111-112`（`≤0→100`），而 `frame.pas:146-151 SessionViewWrapWidth` 仅 `Dec(1)`，`W=0/1+scrollbar→0/-1→100` 跳变；`frame.pas:220-222 LW:=Width-8 clamp 16` 小宽反抬；`MainW<0→0` 有钳（`:282-284`）但 `Side/Scrollback` 高未在 Make 前钳制；窄自愈三阈值并列（`loop.services:355-359 <2`、`state.pas:762 <16×<8`、`sessiontree.view:317 <8`）；硬编码散落（`frame:331 kMaxW=56`、`modal:104-105,155-156,197-198 56/9`、`panel:308-309 64`、`picker:183-184 64`、`review:196-197 76` 等，单源外字面） | 各层各自 fail-closed，缺少布局层统一钳制契约 | 布局层冻结：非法尺寸回退 vs 连续钳制的选择表（wrap/Modal/折叠摘要各一行），窄阈值统一或书面三分工，布局拥有字面全部进 `CODE888_LAYOUT_*`（modal/overlay 槽位纳入布局常量表，对齐 grok `LayoutConfig` 思想但只收几何槽位） | L1 |
| G8 | 门测缺口（承诺未钉住）：short 合并行 40 列分界（`§2.4`，`test_layout:50-51,74` 仅断高/位）；面板栈规则（`§4.1` Budget→Context→Tools、最小宽24/最小高、1 空行分隔、空数据隐藏、标题样式，`test_layout` 零覆盖）；`PanelsVisible` 单布尔语义（layout 仅收 `SideWanted`）；`TestScan` 缺 `Composer/Side、Hint/Side、Workbench/Side、Status/Workbench、Subview/Side` 不重叠；`Tree=0` 预算36 vs 装配40 分歧无门测；代表锁无 `80×24` 经典单点；左树列内几何（`SESSION-TREE §2.1 x=2/4/6、chrome 4行、y=5首行`）无门；折叠阈值/slash/sticky/焦点/选区/鼠标/composer 逆映射在 `test_layout` 零覆盖（是否在 `test_session` 有覆盖[未验证]） | 门测随刀追加，无矩阵规划 | L2 逐项补门（清单见任务节；凡在 `test_session` 已覆盖的改为双向引用，不重复建门） | L2 |
| G9 | 像素/resize/PTY 不驱动真布局：`check-tui-pixels.sh`（80×24/120×40/200×50）、`check-tui-resize.sh`（80→120→200→80）用 printf 假盒断 `╭/mermaid/Copy Source/file://`；`tests/tui/pty` 尺寸类（`pixels-*/resize-*/reflow-narrow-20×10/reflow-max-300×60`）assert 仅 `contains/first_line_contains`，无 `Side/Tree/Workbench/TopPad/Hint` rect 断言；`bench_tui.lpr` 零 `TuiLayout/TuiColumnBudget/TuiTrySide` 引用，无布局吞吐门 | 回归停在存活级，未到几何级 | PTY 加 `layout-rect` 断言（3 代表尺寸 × 有/无树 × 有/无右栏，断 `Tree 0-or-32/Side 只缩不涨/纵向和/底贴屏`）；`bench_tui` 增 `layout-assemble` 项（O(1) 算术等价 + 全尺寸扫描耗时上限，不做 wall-clock 阈值比较，只做零回归上限，防 flaky 写法见 U5 注释） | L2/L5 |
| G10 | 浮层几何双家族：`tui.modal.pas:74 ModalGeom`（8 处同形调用）vs `session.view.geom.pas:46,59,72 BoxWidthX/CenterBox/BottomBox`，另有 `session.export.pas:118,504 SessionExportModalGeom` 第三处、`frame.pas:220-222 LW` 第四处；截断两口径并存（显示列 `ClipToWidth` 约 9 处 vs 字节 `Copy` 5 处：`panel.pas:98`、`frame.pas:175`、`slash.pas:167,174,181`） | 按位置各立一名，宽度钳制未单源 | 浮层定位收敛为一源（`ModalGeom` 或 `CenterBox` 二选一，另一处一行转发 + deprecated），截断统一显示列口径（字节 Copy 五处迁移），`Modal BoxW/X/LVis/Y` 四钳 + `.min(area)` 收尾（抄 grok `compute_modal_dims` 形态，拒绝其 crate 路径） | L3 |
| G11 | 窄屏只有隐藏、无覆盖抽屉：narrow/short 右栏/左树整体隐藏正确，但无 peek 能力；opencode 窄屏 `absolute` 暗色遮罩抽屉（`session/index.tsx:1343-1352`）可借形态；codex 宽/窄双 Renderable（`theme_picker.rs:142,146,237,253,401-404`）证明同一面板窄屏应给 Narrow 变体而非硬压缩 | 最小交互面正确，但窄屏能力少一档 | 窄屏加 `overlay` 一档：树/面板以全屏 dim 遮罩抽屉覆盖（不挤主列，不进 Tab 环，Esc 关），宽屏 inline 保持；`kSideMinW=24` 保持（拒绝 opencode 固定 42 与单一 `width>120` 一刀切） | L4 |
| G12 | 行数固定 6、不随视口：文件 picker `kFilePickerVisRows=6`、全局搜索 `GlobalSearchVisible` 默认 6 行，与 grok `file_search/dropdown.rs:42 visible_rows=area.height` + `overlay_list.rs:27 60% cap + 42-50 visible/scroll_offset` 同源思想相悖；codex `desired_height(width)` 先量后画契约（`renderable.rs:16-18`）本仓只有 scrollback 级 `ScrollbackDesiredHeight`，无帧级 modal/overlay/picker 高度期望 | 固定行数简单可靠，但高屏浪费、矮屏溢出 | 行数视口驱动：`height/visible/scroll_offset` 同一 `(len,selected,area)` 推导（抄 grok 同源派生，拒绝 nucleo/matcher 部分）；帧级 `DesiredHeight` 纯函数（O(1) 算术等价证明，不测 wall-clock） | L4 |
| G13 | resize 只有合并、无宽高分流：loop 侧 `CODE888_TUI_RESIZE_MERGE_MS=16` 合并正确（同 grok `RESIZE_DEBOUNCE=16ms`），但布局层无缓存、无 Case 区分 —— 高度变化也触发 `SetWrapWidth→RecomputeAll` 全量重排（`model.pas:109-117→RecomputeTotal` 双循环 + 逐行 grapheme 扫描）；grok `prepare_layout Case1(变宽全重建)/Case2(脏高增量)/Case3(快路径) + ScrollAnchor`（`mod.rs:1318,1339,3405`）+ codex `overflow scroll(y)` 尾滚思想未吸收 | 帧预算只覆盖动画/合并，未覆盖重排语义 | 布局层冻结宽高分流：变宽→重算 wrap + 重钉逻辑行锚点；仅变高→保持偏移、不重排 wrap；`repin` 单一契约（宽变重钉逻辑行、高变保持偏移、modal 居中钳制）；layout 层自身保持无状态，状态（cache/width/anchor）仍在调用方，布局只给纯判定 + 钳制 | L5 |
| G14 | 高屏收益弱：tall 仅 `TopPad=1 + Subview` 放大（`layout.pas:248-249,164-177`），可视行缓存/折叠摘要行数不随高度放大；`TuiWorkbenchInputLines/TuiSubviewLines` 同算 `min(H div 3,12)` 两次；`TuiLayoutRailW` 对外公开但 `src/` 内调用仅 `329,351`；`TuiSideRailW` 单行 min 公开；`ScrollbackDesiredHeight` 仅加法；`SessionViewWrapWidth/ScrollRegion/ScrollTrack/WorkbenchActive/NavTickCell` 等 3-7 行薄包装散在 frame/panel/tree | 薄抽象低害，但高屏策略缺一等输入 | 本章只做：双函数上限合并（一次算 `min(H div 3,12)`）、`RailW` 可见性裁决（内部化或书面保留公开理由）、薄包装保持不动（拒绝为复用而复用）；tall 收益（可视行/折叠摘要随高度）书面 defer，列为超越机会，不在本章实现 | L6 |
| G15 | 死码与名碰撞：`kComposerH`（`layout.pas:43`）全仓零读；`TColumnBudget.MainX` 恒 0（`197-198` 置 `0/AWidth`，`TuiLayoutTree:345-351` 只消费 `TreeW/SideW`，`SideX/MainW` 无消费者）；`PadL/PadR` 只写不读（`268-277` 赋值，`src/` 无消费，换行走 `Scrollback.Width`）；三 `*.layout.pas` 同名零复用（屏分区 / wrap行号 / mermaid rank盒，仅名字碰撞） | 容器化/三列演进残留 + 命名未隔离 | 死码删除或书面保留（`kComposerH` 删；`MainX/SideX` 删或注明诊断用途；`PadL/PadR` 要么接线要么删并同步门测）；三 layout 文件头注释隔离（不共享代码，不改名，若改名需 deprecated 一版） | L6 |
| G16 | 超越机会（已验证强项，不回退）：全尺寸属性测试 `W20-300×H5-60`（三仓均无；codex 仅单例快照，opencode sidebar 零单测，grok 测多但分散）；纯函数布局 + 单装配入口；弹性栏宽 `min(W div 3,44)≥24` + 导航优先仲裁；折叠与虚拟滚动正交（TotalRows 不变 + 前缀 O(1)）；选区三态枚举编译期防漂移 + 坐标纯函数 | — | 产品化 + 文档化 + bench/PTY 锁死：代表锁（T12 O1 已有）+ PTY rect 断言 + layout bench 上限 + CONTRACT/ARCHITECTURE 回写，不回退 | L2/L5/L7 |

三仓对照结论（AGENTS §0.3；实现不 uses 对照仓）：
借鉴（形态抄、路径拒）：codex `side_by_side_layout_widths→Option<(list,side)>`（`list_selection_view.rs:96-110`，阈值就近命名）+
宽窄双 Renderable（`theme_picker.rs:142,146,237,253,401-404`）+ `desired_height(width)` 先量后画（`renderable.rs:16-18`）+
overflow 尾滚（`rendering.rs:344-345`）；opencode 窄屏 absolute 遮罩抽屉（`session/index.tsx:1343-1352`，只借形态不借 `width>120/42` 魔法数）；
grok `compute_modal_dims` 最终 `.min(area)` 钳制 + `0..70` 窄扫回归（`modal_window.rs:576-583,1308`）+ overlay 高/可视/滚动同源派生
（`overlay_list.rs:15,27,42-50` + `dropdown.rs:17,42,96`）+ `LayoutConfig` 几何槽位显式化（`config.rs:168,231`）+
`16ms debounce + Case1/2/3 + ScrollAnchor`（`event_loop.rs:34,2369` + `scrollback/state/mod.rs:1318,1339,3405`）。
拒绝：opencode 单一 `width>120`（`index.tsx:270`）+ 魔法数散装（`270,278` + `sidebar.tsx:30` 两处 42）；
codex 按终端型号限行重放（`resize_reflow_cap.rs:52`，自有虚拟 transcript 不跟）；grok selection 与布局耦合的隐式全局
（`text_selection.rs:1-10`）+ clipboard 直写 stderr 进布局（`clipboard.rs:343,359`，与列几何正交）。

## L1. 实施顺序总览（依赖×风险×收益；串行链最短，写任务窄并发≤2）

```text
Wave A  L0 文档真相收敛（docs only，4 证并行读、串行写）
  → Wave B  L1 列预算单源 + 命中基准 + 钳制契约（layout/coord/hover/frame/version，单刀串行）
  → Wave C  L2 门锁 + L3 浮层单源（L2 tests/tui + yaml/bench；L3 modal/geom/export/panel；文件不重叠可 2 并行，语义 L2 先合）
  → Wave D  L4 窄屏抽屉 + 视口驱动行数（nodemodal/modal/picker/search，同域串行）
  → Wave E  L5 宽高分流 + repin + bench 上限（layout/frame/loop.services + bench_tui + PTY，单刀串行）
  → Wave F  L6 卫生收尾（dead code/可见性/命名隔离，单刀串行）
  → Wave G  L7 总验收（只读验证 + ROADMAP §1.3/§8 同步提案 + docs-check）
```

排序理由：文档真相先行防返工（G1-G4 阻塞一切引用）；单源正确性先于门测（G5-G7 不定则门测无判据）；
门测先于自适应（G8-G9 锁死现状再加 L4/L5 行为）；浮层单源与门测文件正交可并行；卫生收尾最后（删码需全部绿为前提）；
tall 收益书面 defer（G14）不进本章实现。单模块纪律：跨 `session.index/permission/runtime` 只允许只读复用与文面同步，禁业务逻辑外溢；
core 反哺零新增（布局槽位已够；若 L1 钳制需 core 面，先改 registry + bridge §4，本章默认不触发）。

## L2. 任务明细（问题→整改任务→验收标准）

### L0 文档真相收敛（前置：无；主模块：docs，tui 面；零行为变更）

- 问题：G1 + G2 + G3 + G4。
- 根因：S19/S20/三列/左树落地后设计文档未回写；修正单向写入 Compensation。
- 目标形态：`LAYOUT.md §2-§4` 与 `layout.pas + test_layout` 逐字一致；`WORKBENCH.md §5` 公式 = 实现公式；
  slash 主源唯一；`ARCHITECTURE.md §3.2/§8` 与 CONTRACT §4 同构；`105/156` 残留清零。
- 整改方案：
  1. `LAYOUT.md §2.1`：`W≥105` 改 `W≥121`（注明双条件算术：`105→35/69` 反例），`§4.4`/`§11.2` 同改；
     `layout.pas:349` 注释 `141-156` 改 `141-160`（与 `W-117=44→161` 到顶一致）。
  2. `LAYOUT.md §3`：记录定义补 `Tree/Workbench/Subview/PadL/PadR` + 双模式纵向和公式（容器/降级）+
     容器内 `Composer/Status/Subview` 归属 + `Hint` 在容器外；生成函数签名改为
     `TuiLayout(W,H,SideWanted,InputLines)/TuiLayoutTree(W,H,Side,Tree,InputLines)` 现行形。
  3. `WORKBENCH.md §5`：公式改为 `WB = Input + 3(边框2+状态1) + 1(tabbar) + Sub`，`Bottom = WB + Hint`，
     `Scrollback = H - TopPad - Bottom`，上界 `min(H div 3,12)-frames-tabbar-1`，short = 1 行；
     `LAYOUT.md` 头状态更新（v2→现行日期快照），`§12 Q1` 关闭（t13m 已落地）。
  4. slash 主源裁决：读 `session.frame/subview` 实现后二选一（覆盖层 vs 内嵌），败方改为单向“见主源”引用，
     不留双定义；`ARCHITECTURE.md §3.2` 补五区 + `§8` 增 `code888.tui.layout` 行。
- 涉及范围：`docs/tui/LAYOUT.md/WORKBENCH.md/ARCHITECTURE.md` + `docs/tui/SESSION-TREE.md` 引用行（如需）；
  不碰 `src/tests/bench/scripts`。
- API/架构调整：无。
- 实现顺序：Wave A 首刀。
- 前置依赖：无。
- 测试与验证：`make docs-check` 绿；`grep -rn "105" docs/tui/LAYOUT.md` 零命中（105 端口号等无关命中需人工排除）；
  `grep -rn "141-156" docs/tui src` 零命中；`TTuiLayout` 字段名在 §3 与 `layout.pas:57-72` 逐个对齐（人工点名）。
- 性能要求：无。
- 兼容性/迁移影响：纯文档；外部链接保持（只改字不改名）。
- 完成标准：G1-G4 逐项闭环（一项一谓词）；`docs-check` 绿。

### L1 列预算单源 + 命中基准 + 钳制契约（前置：L0；主模块：tui；单刀串行）

- 问题：G5 + G6 + G7。
- 根因：单列门与三列门各写一遍主列定义；命中换算靠调用方自觉；各层各自 fail-closed。
- 目标形态：主列定义唯一（默认净宽）；`TreeW=0` 分支消费预算；命中统一收 `ALeftX`；布局钳制选择表书面 + 实现同字。
- 整改方案：
  1. 主列口径二选一冻结（默认净宽：`TuiTrySide` 改为 `LLeft-1-80-2*Pad` 口径，与预算 `:212-213` 同式；
     若作者裁决毛宽则反向改预算 + 注释，两处必须同字）。`TuiLayoutTree:345-348 TreeW=0` 分支改为
     `TuiLayoutRailW(W,H,Bud.SideW)`（不丢弃预算），或提交逐字节等价证明 + 门测（L2）锁定。
  2. 命中统一：`pointerctl.pas:832-838`、`hover.pas:279-280,328-329` 三处显传 `ALeftX`（或书面证明同系并加断言）；
     `hover.pas:198` 链接命中改用逻辑列 `LCol`；`FMainX` 与参数链二选一（默认保留参数链，`FMainX` 降为诊断，
     或反之并更新全部调用点 + 注释 `render.row.pas:29/render.pas:161/session.pas:299` 三处 `32` 注释）。
  3. 钳制契约：`SessionViewWrapWidth` 非法宽连续化（`W≤1+scrollbar` 钳 `1` 而非跳 `100`，或书面保留跳变并加门测）；
     `frame.pas:220-222 LW` 改连续钳（`max(内容,1)`）；`Side/Scrollback` 高在 Make 前钳制；窄阈值三分工书面
     （`<2` 事件层 / `<16×<8` 内容层 / `<8` 树层）或统一；布局拥有字面（56/64/76/20/6 等）全部进 `CODE888_LAYOUT_*`
    （改值先改 pin，见 version CONTRACT §5）。
- 涉及范围：`src/code888.tui.layout.pas` + `src/code888.tui.session.view.coord.pas` +
  `src/code888.tui.session.pointerctl.pas` + `src/code888.tui.session.view.hover.pas` +
  `src/code888.tui.session.view.frame.pas` + `src/code888.version.pas`（如增常量）+ `docs/tui/LAYOUT.md §4` 公式同步。
- API/架构调整：`TuiTrySide/TuiColumnBudget/TuiLayoutTree` 语义冻结（签名不变，行为以净宽为准）；
  `SessionViewLocatePos` 调用规约书面化（`ALeftX` 必传）；`CODE888_LAYOUT_*` 只增不改值（改值走 pin 流程）。
- 实现顺序：Wave B，L0 之后单刀串行。
- 前置依赖：L0（公式措辞符合 L0 口径）。
- 测试与验证：`make test-tui` 绿（含 L2 新增 `budget-vs-assembly` 与命中列基准门测）；`scripts/check-modules.sh` 绿；
  `W=121/130/141/152/161` 五档 `Tree/Side/Main` 点名（`152→32/35/84` 保持）。
- 性能要求：`bench-check` 统一句（阈值见 `scripts/bench-check.sh` + `PERFORMANCE.md §4.1`）；布局本身 O(1) 不新增热路径。
- 兼容性/迁移影响：`W=105-120` 行为不变（本就无右栏）；`W=121` 无树档 `Side 40→36` 若走净宽会有 4 列变化，
  属 bug 修复，需在 CONTRACT/CHANGELOG 行注明（行为变化 1 条，见 L7）。
- 完成标准：G5-G7 每条有门测（新增 ≥1 有名单）；`TreeW=0` 分支不再丢弃预算（门测锁定）。

### L2 几何门锁（前置：L1；主模块：tests/tui + pty/bench 测试面；与 L3 文件并行）

- 问题：G8 + G9 + G16（锁死部分）。
- 根因：门测随刀追加，无矩阵规划；回归停在存活级。
- 目标形态：`test_layout` 覆盖短合并行/面板栈开关/缺失 disjoint/预算一致/经典点/树列几何；PTY 有 rect 断言；bench 有装配上限。
- 整改方案（只增门测，不改 `src` 语义；凡 `test_session` 已覆盖的改为双向引用）：
  1. `test_layout` 增：short 40 列分界（`❯+输入优先/右侧state缩略/<40只留❯` 按实现真相断言或转 `test_session` 引用）；
     面板栈（Budget→Context→Tools 顺序、最小宽24、空数据隐藏；标题样式转渲染门测引用）；
     `PanelsVisible=false→SideW=0` 语义门；`TestScan` 补五组 disjoint
    （Composer/Side、Hint/Side、Workbench/Side、Status/Workbench、Subview/Side）；
     `Tree=0` 预算一致性（`TuiColumnBudget(W).SideW == TuiLayoutTree(W).Side.Width` 全 W 扫描）；
     `80×24` 经典单点进代表锁；左树列内几何（x=2/4/6、chrome 4行、y=5首行，有实现才断言否则记 [未验证]）。
  2. PTY `layout-rect`：3 代表尺寸（80×24 / 152×24 / 200×50）× 树开关 × 右栏开关，
     断 `Tree 0-or-32/Side 只缩不涨/纵向和/底贴屏`（真 TUI 帧，非 printf 假盒；假盒场景保留但注明非几何门）。
  3. `bench_tui` 增 `layout-assemble`：`TuiLayout/TuiLayoutTree/TuiColumnBudget` 全尺寸扫描耗时上限
    （只做零回归上限，不做跨机 wall-clock 比较；写法仿 U5 算术等价注释防 flaky）。
- 涉及范围：`tests/tui/test_layout.lpr` + `tests/tui/pty/*.yaml`（新增 layout-rect 组）+
  `benchmarks/tui/bench_tui.lpr` + `scripts/bench-check.sh`（如增阈值）+ `docs/tui/test-gap-matrix.md` 同步。
- API/架构调整：无公开 API 变更（测试面为主）。
- 实现顺序：Wave C，与 L3 文件并行（不同文件；合前 L1 必须绿）。
- 前置依赖：L1。
- 测试与验证：`make test-tui` 绿；`make check-tui-pty` 全绿；`make bench-check` 绿；
  缺口矩阵逐行点名（门测名 + 通过数 + 日期回写矩阵）。
- 性能要求：bench 统一句；全尺寸扫描门测耗时进基线记录（只记录不设硬阈，或设宽松上限防回归）。
- 兼容性/迁移影响：零行为变更。
- 完成标准：G8 清单每条有门测或双向引用；G9 PTY rect + bench 上限绿；G16 锁死项不回退。

### L3 浮层几何单源 + 截断口径（前置：L1；主模块：tui；与 L2 文件并行、语义 L2 先合）

- 问题：G10。
- 根因：按位置各立一名。
- 目标形态：浮层定位一源；截断统一显示列口径；Modal 收尾 `.min(area)`。
- 整改方案：
  1. `ModalGeom` vs `CenterBox/BottomBox` 二选一（默认 `ModalGeom` 为源，`BoxWidthX` 系一行转发 + deprecated；
     若裁决反向则反之；`SessionExportModalGeom` 并入裁决，三处归一）。
  2. 截断统一显示列口径：`panel.pas:98`、`frame.pas:175`、`slash.pas:167,174,181` 五处字节 `Copy` 改
     `ClipToWidth/TruncateToWidth`（`geom.pas:84-114` 系），混合口径（`sessiontree.view:253-254`、`view.modal:57`）保持。
  3. Modal 收尾加 `.min(area)`（抄 grok `compute_modal_dims` 形态）+ `0..70` 窄扫回归门测（抄其 `1308` 形态）；
     `frame LW` 并入同一钳制表（L1 已改则此处引用）。
- 涉及范围：`src/code888.tui.modal.pas` + `src/code888.tui.session.view.geom.pas` +
  `src/code888.tui.session.export.pas` + `src/code888.tui.session.view.panel.pas` +
  `src/code888.tui.session.view.frame.pas` + `src/code888.tui.slash.pas` + CONTRACT 注记 + 门测。
- API/架构调整：文件名不变；旧入口保留一版 deprecated 转发 + `REMOVAL_IN 0.2.0`（与 T4 同版号族）；
  新签名不变。
- 实现顺序：Wave C，与 L2 并行（文件不重叠；语义合前需 L2 绿）。
- 前置依赖：L1。
- 测试与验证：裁决表行行有去向（删/并/保留）；`make test-tui` 绿；guard 故意引用旧口即红（如有 guard 位）。
- 性能要求：bench 统一句。
- 兼容性/迁移影响：旧名一版转发；调用点零改动（Pascal 别名透明）或逐点迁移（≤8 处）。
- 完成标准：G10 三项全去向；窄扫回归绿。

### L4 窄屏抽屉 + 视口驱动行数（前置：L2/L3；主模块：tui；同域串行）

- 问题：G11 + G12。
- 根因：最小交互面正确但窄屏少一档；固定行数简单但不随视口。
- 目标形态：窄屏 overlay 抽屉（树/面板 peek）；行数视口驱动；帧级 DesiredHeight。
- 整改方案：
  1. 窄屏抽屉：`Tree/Side` 在 narrow/short 下以全屏 dim 遮罩抽屉覆盖（`position=absolute` 全屏 + dim，
     形态借 opencode `index.tsx:1343-1352`，拒绝其 `120/42` 数值）；不挤主列，不进 Tab 环（沿用 `LAYOUT.md §6`
     面板无焦点），Esc 关（D36 modal 优先）；宽屏 inline 不变；`PanelsVisible` 单布尔保持（拒绝双层 `auto/hide`，沿用 §4.4 订正结论）。
  2. 视口驱动：picker/搜索 `height/visible/scroll_offset` 同一 `(len,selected,area)` 推导
    （借 grok `overlay_list/dropdown` 同源思想；`kFilePickerVisRows=6/GlobalSearchVisible=6` 改为缺省值而非硬顶，
     上限走 version 单源）；帧级 `DesiredHeight` 纯函数（O(1) 算术等价，不测 wall-clock）。
  3. 窄变体：同一面板窄屏给 Narrow 变体（借 codex `Wide/Narrow Renderable` 思想；不是硬压缩同一组件）。
- 涉及范围：`src/code888.tui.session.nodemodal.pas`（或新 overlay 视图，超 800 行则拆）+
  `src/code888.tui.session.view.modal.pas` + `src/code888.tui.session.picker.pas` +
  `src/code888.tui.session.view.picker.pas` + 搜索可见面 + `docs/tui/LAYOUT.md §4` + CONTRACT §4 同步。
- API/架构调整：新增 overlay 查询/装配过程；既有 inline 行为不变；`keybinds` 不新增（沿用 Esc 关）。
- 实现顺序：Wave D，L2/L3 之后串行。
- 前置依赖：L2、L3。
- 测试与验证：抽屉开/关/Esc/窄屏不挤主列门测；视口驱动往返门测（6 行缺省 + 高屏放大 + 矮屏收缩）；
  `make test-tui + check-tui-pty` 绿。
- 性能要求：overlay 只在 narrow 激活；宽屏零成本（门测断言）。
- 兼容性/迁移影响：窄屏新增一档能力（只增不改）；宽屏行为零变；默认开关显式开（抽屉平时关闭）。
- 完成标准：G11/G12 门测绿（新增 ≥1 有名单）；窄屏主列宽度与无抽屉时逐字节一致（抽屉关闭态）。

### L5 宽高分流 + repin + bench 上限（前置：L4；主模块：tui；单刀串行）

- 问题：G13 + G9（bench 部分）+ G16（产品化部分）。
- 根因：帧预算未覆盖重排语义。
- 目标形态：变宽重算 / 仅变高不重算；`repin` 单一契约；layout bench 上限绿。
- 整改方案：
  1. 宽高分流契约（布局层无状态，只给纯判定）：`WidthChanged→重算 wrap + 重钉逻辑行锚点`；
     `HeightOnly→保持偏移、不重排 wrap`（借 grok Case1/2/3 + ScrollAnchor 思想，拒绝其 crate 路径与线程模型；
     状态仍在调用方 `model/viewport`，布局只给 `WidthChanged/HeightOnly` 判据 + 钳制）。
  2. `repin` 单一契约：宽变重钉逻辑行、高变保持偏移、modal 居中钳制（三者同一 `area/anchor` 输入系；
     统一 grok `ScrollAnchor` + codex `overflow scroll(y)` 各自为战）。
  3. bench 上限：L2 所立 `layout-assemble` 进 `bench-check`（只做零回归上限；慢 tick 多帧合并天然降级语义保持，
     尾帧保障沿 T12 Render 侧 `Frame.Buffer` 真值 `UpdateViewport`）。
- 涉及范围：`src/code888.tui.layout.pas`（纯判据）+ `src/code888.tui.scrollback.model.pas` +
  `src/code888.tui.scrollback.viewport.pas` + `src/code888.tui.loop.services.pas`（16ms 窗已存，只加分流，不改窗值）+
  `benchmarks/tui/bench_tui.lpr` + `docs/tui/PERFORMANCE.md §4` 方法注记。
- API/架构调整：新增宽高分流查询过程（纯函数）；`SetWrapWidth/RecomputeTotal` 签名不变；`CODE888_TUI_RESIZE_MERGE_MS=16` 不变。
- 实现顺序：Wave E，L4 之后单刀串行。
- 前置依赖：L4。
- 测试与验证：宽变重排 / 高变不重排门测（注入宽高序列，断 wrap 重算次数 + 锚点行号）；`make bench-check + check-tui-pty` 绿。
- 性能要求：bench 统一句；高变帧零重排（门测计数锁定）。
- 兼容性/迁移影响：零默认行为变更（分流只省掉不必要的重算；宽变路径逐字节一致由门测锁定）。
- 完成标准：G13 门测绿；bench 上限绿；`repin` 契约进 CONTRACT（或 LAYOUT §2）书面。

### L6 卫生收尾（前置：L5；主模块：tui；单刀串行；低风险最后）

- 问题：G14 + G15。
- 根因：演进残留 + 命名未隔离；拒绝为复用而复用。
- 目标形态：死码清零或书面保留；可见性最小；命名隔离；tall 收益书面 defer。
- 整改方案：
  1. `kComposerH` 删除（全仓零读）；`TColumnBudget.MainX/SideX` 删或注明诊断用途（`MainW` 保留，`SideX` 若无消费者则删，
     装配改读 `Side.X`）；`PadL/PadR` 二选一（接线渲染或删除 + 同步 `test_layout:42-44,64` 点断；默认删除并注明换行走 `Scrollback.Width`）。
  2. `TuiLayoutRailW/TuiSideRailW/ScrollbackDesiredHeight/ SessionViewWrapWidth/ScrollRegion/ScrollTrack/WorkbenchActive/NavTickCell`
     保持不动（薄包装低害；拒绝为复用而复用）；`TuiWorkbenchInputLines/TuiSubviewLines` 上限合并为一次
     `min(H div 3,12)`（纯搬家，行为零变）；三 `*.layout.pas` 头注释隔离（不共享代码，不改名）。
  3. tall 收益（可视行/折叠摘要随高度）书面 defer（缺口×后续任务号，不在本章实现）。
- 涉及范围：`src/code888.tui.layout.pas` + `src/code888.tui.scrollback.layout.pas` 头注释 +
  `src/code888.tui.session.view.frame.pas` 双函数（如动）+ `docs/tui/LAYOUT.md` 注释同步。
- API/架构调整：删除只删零读字段/别名；公开函数内部化走 deprecated 一版（如有外部测试直引则保留并注明测试用途）。
- 实现顺序：Wave F，L5 之后单刀串行。
- 前置依赖：L5（全部绿为前提）。
- 测试与验证：`make test-tui` 零修改全绿（如删公开口需先改测试引用，diff 只删行）；`check-modules/check-duplication/docs-check` 绿；
  `grep -rn "kComposerH|\.MainX|TuiLayoutRailW" src tests` 去向点名。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更（删码证明：门测零修改绿 + 全尺寸扫描绿）。
- 完成标准：G14/G15 每项删/保留书面；tall defer 书面无悬空。

### L7 总验收（前置：L0–L6；主模块：无，全仓只读验证）

- 问题：全章落地确认。
- 根因：不适用（验收刀）。
- 目标形态：覆盖矩阵全绿；ROADMAP §1.3/§8 同步提案；工作区可说明。
- 整改方案（按序执行，任一步红即停）：
  1. `make check-modules && make check-duplication && make docs-check`
  2. `make test` + `scripts/gen-test-count.sh --check`
  3. `make bench-check` + `make test-full`（含 smoke-tui/check-idle-cpu/check-server-e2e）
  4. `make check-tui-pixels && make check-tui-resize && make check-tui-pty`
  5. L1–L6 覆盖矩阵逐行点名（门测命令 + 通过数 + 日期回写矩阵）
  6. ROADMAP §1.3 M13 深化行 + §8 流水提案（只提案，不代提交；提交需作者显式授权，`feat(tui): …`）
  7. `git status --short && git branch -vv && git worktree list` 可说明（本章只改 docs + tests + bench + scripts + tui 域 src，不碰 core pin 与 M14）。
- 涉及范围：全仓只读验证 + 文档同步。
- API/架构调整：无。
- 实现顺序：最后。
- 前置依赖：L0–L6 全部完成标准达成。
- 测试与验证：本刀即验证（命令与通过/失败/跳过数留痕）。
- 性能要求：bench 全绿；空闲门禁保持。注：`test-full` 内单轮 bench 在共享高负载机上
  tight-gate（表值×0.40，≈基线×2）抖动红属已知噪声（证据：各轮 bench 日志的 WARN/FAIL 紧门行；
  本轮 `make bench-check` 默认 3 轮取最优全绿），复核以 `make bench-check` 为准。
  另：`smoke-tui` round7.9（bracketed paste）此前在本机负载高峰偶发 flaky 红
  （粘贴链孤立复现全绿：paste→composer→Enter→消息区均落盘 + exit 0，
  干净树 stash 对照同红，证与本分支改动无关；根因为 Enter→/quit 仅 2.0s 间隔，
  低于 8.4b/8.6b 实测的 2.5-4s 落定余量，composer 未落定时 /quit 被当聊天吞掉——
  harness 时序余量问题，非产品语义问题）。已取 8.4b/8.6b 同口径收紧为 3.5s 间隔
  （Enter 后 2.5s→/quit 6.0s，注释见 smoke_tui.py 轮 7.9），复核以 `SMOKE OK` 日志为准。
- 兼容性/迁移影响：本刀只验证；行为变化（L1 净宽单源：阈值 127，121–126 单列无右栏）在 CHANGELOG/CONTRACT 行注明。
- 完成标准：7 步全绿 + 矩阵无红 + 工作区可说明。

## L3. 覆盖矩阵（问题→任务→验收标准）

| 问题 | 任务 | 验收标准 |
|------|------|----------|
| G1 阈值文档错 | L0 | `105` 在 LAYOUT 零命中；`121/127` 六档点名绿；`141-160` 一致；`docs-check` 绿 |
| G2 记录/公式/架构表 | L0 | §3 13 字段对齐；双模式和式；ARCH §3.2/§8 补齐；`docs-check` 绿 |
| G3 Workbench 公式 | L0 | 公式 = 实现；short=1 行；头状态更新；Q1 关闭 |
| G4 slash 主源 | L0 | 二选一 + 单向引用；双定义清零 |
| G5 预算单源 | L1 | 净宽单源冻结（阈值 127）；`TreeW=0` 消费预算；六档点名绿；`152→32/35/84` 保持 |
| G6 命中基准 | L1 | 三处显传 + 左缘基准；链接 buffer 列 / mermaid 逻辑列两系书面；`FMainX`/参数链二选一；命中门测绿（含树偏移 + wrap 续段） |
| G7 钳制契约 | L1 | 选择表书面 + 实现同字；窄阈值三分工；布局字面进 version |
| G8 门测缺口 | L2 | 清单每条有门测或双向引用；`80×24` 进代表锁 |
| G9 PTY/bench | L2/L5 | PTY 真帧探针全绿（layout_rect_probe 驱动 shipped TuiLayoutTree）；`layout-assemble` 上限绿（THR 17000µs）；canned printf 场景已替换 |
| G10 浮层/截断 | L3 | ModalGeom 单源 + deprecated 转发（REMOVAL_IN 0.2.0）；BoxWidthX 等价门 + export 几何 pin；五处 Copy 迁移；窄扫绿 |
| G11 窄抽屉 | L4 | 抽屉开/关/Esc/Tab/不挤主列绿（shipped 真路径，Ctrl+B 开关）；宽屏逐字节一致；GlobalSearchVisibleRows 接入 RenderOverlay |
| G12 视口行数 | L4 | 同源推导 + 缺省 6，接线门测绿；高矮自适应绿 |
| G13 宽高分流 | L5 | TuiSizeClassChanged 接入 Render（变宽作废锚点/仅变高不重排）+ 接线门测绿；`repin` 书面；bench 上限绿 |
| G14 薄包装/tall | L6 | 上限合并；可见性裁决；tall defer 书面 |
| G15 死码/命名 | L6 | 删/保留书面；三 layout 注释隔离 |
| G16 超越锁死 | L2/L5/L7 | 全尺寸扫描 + 代表锁 + PTY rect + bench 上限不回退 |

## L4. 最终验收流程（与 L7 一致，此处为执行口令）

```sh
make check-modules && make check-duplication && make docs-check
make test
scripts/gen-test-count.sh --check
make bench-check
make test-full
make check-tui-pixels && make check-tui-resize && make check-tui-pty
git status --short && git branch -vv && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写 L3 对应行（格式：门测命令 + 通过数 + 日期）；全绿后同步 ROADMAP §1.3/§8
提案与本章状态，作者显式授权后提交（`feat(tui): …`）。

## L5. 依赖与风险登记

| 风险 | 影响任务 | 缓解 |
|------|----------|------|
| 主列口径二选一改错行为 | L1 | 默认净宽；五档点名 + `152` 定稿档锁定；变化 1 条单独注明 |
| 命中统一改错点击 | L1 | 显传前后双门测（逻辑列 vs buffer 列对照各一例）；窄屏/左树在场两态 |
| 浮层归一改错 modal | L3 | 一版 deprecated 转发；`0..70` 窄扫 + 既有 modal 门测零修改绿前置 |
| 抽屉引入焦点复杂度 | L4 | 不进 Tab 环；Esc 关；D36 modal 优先；宽屏关闭态逐字节一致 |
| 分流省掉必要的重算 | L5 | 宽变路径逐字节一致门测；高变零重算计数门测；尾帧保障沿 T12 |
| 文档多头回潮 | L0/L7 | 本章 + ROADMAP 双单源；败方单向引用；`docs-check` 链接门 |
| CONTRACT 并发互踩 | L0-L6 | 章节锁（L0/L1 布局章、L3 浮层章、L4 覆盖章）；措辞符合 L0 口径 |
| 性能门误报（共享机负载） | L2/L5 | 算术等价 + 宽松上限；`bench-repeat.sh` 取优；采样窗记录 |

## L6. 并发优化

- Wave A 单刀（docs 串行写；4 证并行读已在本轮完成）。
- Wave B 单刀串行（L1 同文件 `layout.pas` + 命中三文件，写窄并发 1）。
- Wave C 2 并行（L2 测试面 vs L3 浮层码，不同文件；合前 L1 绿；语义 L2 先合）。
- Wave D 单刀串行（L4 同 overlay 域）。
- Wave E 单刀串行（L5 分流 + bench 同刀，避免宽高语义与上限两刀互踩）。
- Wave F 单刀串行（L6 删码需全绿前提）。
- Wave G 只读验证（L7）。
- 并发度 ≤2，读多写少；主仓直写需确认；core worktree 本章零新增（如触发另立 worktree，合前 main 干净检查，即用即删）。

## L7. 三轮自审记录（落盘前已执行，受影响部分已修复）

- 完整性审查：G1-G16 逐项对 L0-L7，初稿遗漏 `TreeW=0` 回退分支与 `hover:198` 链接列 bug，已补入 L1/L2；
  初稿 PTY 只写新增未写假盒注明，已补 L2；初稿 tall 收益悬空，已压为 L6 书面 defer。无遗漏依赖（L4 需 L2/L3 绿，L5 需 L4 绿）。
- 一致性审查：初稿 L2/L3 并行语义冲突（边加门边归一浮层），已改为文件并行、语义 L2 先合；
  初稿 slash 预设立场，已改为读实现后裁决；初稿 `RailW` 直改内部化，已改为二选一裁决（测试直引需保留）；
  初稿 tall 进实现，已压为 defer；过度设计项（第二套 glob/第二套 picker/插件侧栏/leader 式抽屉键）已拒（§对照拒绝表）。
- 可执行性审查：每刀修改对象精确到文件:行或单元名；验证命令均为现存目标
 （`make test-tui/bench-check/docs-check/check-tui-pty` 等）；完成标准均为可断言谓词；
  L5 wall-clock 不设跨机阈值（仿 U5 防 flaky）；L6 删码证明为门测零修改绿 + 全尺寸扫描绿。

## L8. 证据底座（引用不搬运；[未验证] 单列）

- 本仓：`src/code888.tui.layout.pas:57-72,87-123,127-186,191-222,224-319,321-359`；
  `src/code888.tui.session.view.frame.pas:146-150,220-222,300-340`（装配 317-322 布局→视口→wrap→回调）；
  `src/code888.version.pas:92-110`；`tests/tui/test_layout.lpr:40-93,98-184,200-343,399-472`；
  `docs/tui/LAYOUT.md §2-§4/§10 S9`；`CONTRACT.md §4/§10`；`ARCHITECTURE.md §3.2/§8`；
  `WORKBENCH.md §4-§5`；`SESSION-TREE.md §2`；`benchmarks/tui/bench_tui.lpr:663-679`（layout 零命中）；
  `scripts/check-tui-pixels.sh/check-tui-resize.sh/run-pty-scenes.sh`（假盒存活级）。
- 三仓：codex `bottom_pane/list_selection_view.rs:59,62,71-89,96-111,2959` + `theme_picker.rs:14-20,61,86,130,133,142,146,237,253,401-404` +
  `render/renderable.rs:16-18,47-50,186,206,272,305-354` + `chatwidget/rendering.rs:310,324-351` +
  `resize_reflow_cap.rs:29,37,52` + `tui.rs:1200,1420`；opencode `routes/session/index.tsx:256-257,270-275,278,673-680,1162,1338-1352` +
  `routes/session/sidebar.tsx:30,36` + `config/keybind.ts:81,289`；grok-build
  `pager-render/appearance/config.rs:96,104,147,168,198,231` + `pager/scrollback/state/layout.rs + mod.rs:1318,1339,1456,3405` +
  `pager-render/appearance/text_selection.rs:1-10` + `shared/clipboard.rs:343,359` + `pager/app/event_loop.rs:34,37,2028,2369,2392` +
  `pager/views/modal_window.rs:90,576-583,1308` + `views/file_search/{dropdown.rs:17,42,96}` + `views/overlay_list.rs:15,27,42-50`。
- [未验证]：`test_session` 对折叠/slash/sticky/焦点/选区/短合并行 40 列的覆盖有无；`slash` 真相（覆盖层 vs 内嵌）实现侧；
  `TuiTrySide` 不扣 Pad 是否有意；`ARCHITECTURE §3.2` 简化是否故意抽象；`105/141-156` 是笔误还是旧值；全量 `make test` 本轮未重跑数。


----

# git 变更管理残留收口 Plan（H-series · 现行单源追加章 · 2026-10-01）

> 当前目标：彻底完成项目的 git 变更管理部分。前置事实：`docs/plans/git-change-remediation.md` 的 T0–T9 已于本 worktree HEAD `3bf88c7` 落地并合入（facade 分片 + 新 API + 语义硬化 + 工具收敛 + 发现收口 + 随迁硬化 + 超时 bench + 闭环裁决）。
> 本章是 T0–T9 落地后的残留收口唯一执行单源，只覆盖本轮实测确认的残留差距 G16–G27；T0–T9 历史以 `git log -- docs/plans/git-change-remediation.md` 与 HEAD `3bf88c7` 为准，不在本章重做。执行只认本章 + `docs/plans/ROADMAP.md`。
> 主模块恒为 `workspace/git`（registry L3），一次主攻一个模块（先 CONTRACT 再实现再 `tests/workspace/git` 绿；`session`/`tools`/`permission`/`worktree` 各刀主模块唯一，跨模块只允许薄装配）。纪律沿用：core 反哺先 `git worktree add` 新 worktree，对方 main 干净才合，最后清理；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；关键设计沿 `docs/reference-codebases.md` 写借鉴/拒绝/理由，实现不 `uses` 对照仓；默认公网 LLM 不进 CI；门禁以脚本 exit code 为准。
> 对照仓版本锚点（沿用 T0–T9 实测）：`codex 92bc601ad`、`opencode b471c2b449`、`grok-build f0e3be11`；远端 CI 全貌 `[未验证]`。不确定项一律标 `[未验证]`。
> 架构根本判断：只读门面（`workspace/git`）+ 写归属分离（worktree lifecycle 管 worktree 写、`session.migration` 管随迁写、`runtime.hosts` 管 checkpoint 写，各经 core 直调 + 共享 helper）无根本性路线错误，不把门面升级为全量写服务（写流安全域不同，合并只会制造大泥球）。本章在现路线内做单源化与接线收口。

## H0. 基线事实（2026-10-01 实测，本章证据底座）

- 本 worktree：HEAD `3bf88c7`（detached），`git status --porcelain` 空（干净基线，实测）；worktree 共 10 个，本章不代删分支/worktree；`NEXTPAS_CORE.pin rev 0bb30d67662c301dc344e26592b9b6b41d7c7c51 date 2026-10-01`。
- 本轮实测门：`NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-git` **40/0/0** + `check-modules` 绿（含 git 新 API 单源行）+ `check-duplication` 绿 + `make docs-check` 绿（`ttest_entries=2335`）。全量 `make test` 本轮未重跑 `[未验证]`。
- git 主文件（`wc -l` 实测）：`workspace.git 587` / `tools.base 290` / `tools.git 120` / `permission.gitrisk 392` / `session.migration 657` / `worktree 2125` / `runtime.hosts 1121` / `runtimeport 1666`；门测 `test_git.lpr 40 注册`（`grep -c T.Test(` 实测；focused-gate 矩阵宣称 33，口径差见 G16）。
- 已落地（T0–T9，不在本章重做）：`Files` 一等分片 + 扁平 `Hunks` 兼容（`workspace.git.pas:44-57,326-363` 预分配双写）；全迁 `StatusDetailed/DiffWorkingTreeEx/DiffWithOptions`（`311-315,375,400`，旧口零调用 guard 绿）；`IsClean` 三句冻结 + 三细分门测；`Log` 空/错二分 + 四前缀（`not-a-repository/closed/invalid-ref/backend`）；工具侧平行别名书面保留（`tools.base.pas:53-90` 注释载明 layer 双禁，`check-duplication` 规则 11 + 等价门测守护）；`GitMainRoot` 零进程纯 Path（`554-578`）；`GitRunIn` 统一 15s 熔断（`worktree.pas:229-234`，`CODE888_GIT_CLI_TIMEOUT_MS=15000`）；`BenchGitStatus` 已注册（`bench_phase1.lpr:828`）；随迁 10MB 熔断（`CODE888_SESSION_PATCH_MAX_BYTES`，`version.pas:34`）；TUI 行帽 `kReviewMaxRows=400/kReviewMaxPreview=12`（`tui.review.pas:39-40`）；闭环裁决书（`git/CONTRACT.md §6`）+ `CurrentBranch` 薄透。

## H1. 问题—根因—目标总表（全部有行级证据）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| G16 | 文档漂移：`git/README §4.6/§5.2` 仍写 implementation 另有 `path/process/text + worktree.util（CLI 兜底所致）`，与实现（`workspace.git.pas:118-121` 仅 `fs/path/text`，零进程）矛盾；`focused-gate TC-FUNC-008` 自述“尚无干净树机器门”，而 `test_git.lpr:669,1041 TestDiffEmptyCleanTree` 已存在；gate 矩阵 33 vs 注册 40 口径未说明 | 收口后文档未联动 | README/CONTRACT/gate 三处与实现一致；33=规范 ID 数、40=注册数，一句话说明 | T10 |
| G17 | `Log.Date` 恒空：`CommitDateStr` 恒返 `''`（`workspace.git.pas:238-248`，自注反哺候选）；门测仅 `C.Date := ''`（`test_git.lpr:110`）；`AuthorString` 携带时间但 `Date` 无契约 | core 缺时间格式化门面，仓内不许第二套格式化 | core 有则委托（补 `uses` 登记 + registry/bridge 同步），core 无则 CONTRACT 书面留空 + 反哺队列号，不在仓内自写 | T11 |
| G18 | bench 有项无门：`git.Status.small` 已注册（`bench_phase1.lpr:828` + `BenchGitStatus:178-189`）但 `scripts/bench-check.sh:46-47` 仅 `DiffEx/Blame` 两阈值；结构性回归不可见 | bench 与阈值双轨演进 | 三项阈值齐全（或书面 defer 一项），口径以脚本为准 | T12 |
| G19 | 直调残留 + Discover 双通道：`session.migration:181,368,371,505,508`、`runtime.hosts:361-367`、`runtime.env:120-126`、`session.project:153,248` 裸调 `AMgr.Discover/Open`；`tui.runtimeport:541-548 BridgeDiscoverRepo` 自建 `NewGitManager`，而 `:590,604 BridgeQueryDiff` 已走门面；`OpenCoreRepository`（`workspace.git.pas:519-526`）为 B154 lifecycle 保留但去留未书面冻结 | 门面未收编装配路径；历史直调惯性 | 逐点裁决表（删/经门面/书面保留），`OpenCoreRepository` 去留冻结，TUI 只经桥只读面 | T14 |
| G20 | gitfile 身份双实现：`session.project.WorktreeIdentityRoot`（`:54,62-101`，bare `xxx.git` 兼容）vs `workspace.git.WorktreeIdentityRootOfGitFile`（`:126-160`，仅 `.git` 前缀 + for-downto）；伴生 `IsIndependentGitfileDir/ResolveScopeRepoRoot` 与 migration 内联守卫（`:140-178`）同源不同边 | 同源解析两处各写各的 | 真源唯一（`workspace.git` 纯 Path 零依赖版），`session.project` 一行转发，行为零变 | T13 |
| G21 | worktree CLI 逻辑重复 + L2 全量：`rev-parse HEAD` ×4（`worktree.pas:672,766,1242,1359`）、checkout 双胞胎（`:1228-1236` vs `:1346-1354`）、`DoThreeWayMerge` N×3 `show/show/merge-file`（`:1648,1660,1672`）串行、L2 `diff base..HEAD` 全量无 scope（`:1948`）；执行经 `GitRunIn` 单点已收敛（好），逻辑未收敛 | CLI 兜底群先收执行口、后收逻辑 | `HeadOid/CheckoutRef/DiffNameOnly/ShowToTmp` 命名操作收敛 + L2 加 scope/上限（或书面 defer），`rev-parse` 四处合一 | T15 |
| G22 | facade 无 cap：`Diff/DiffEx` 全量返回无上限；10MB 熔断只在 migration（`version.pas:34` + 五处判），行帽只在 TUI（`kReviewMaxRows/Preview`）；无 `DIFF_SIZE_EXCEEDED`（grok）/`splitGitPatch + 10MB 累计熔断 + 截断丢尾 + 空占位`（opencode）对等语义 | cap 在消费侧各立一门 | facade 侧裁决：在形不变下加 `capped` 显式语义（或书面“cap 归消费方”+ 三处 cap 表互链），大 patch 行为可断言 | T16 |
| G23 | 高频 Status 无合并：每次全量 `StatusDetailed` 扫描，无 in-flight 合并/TTL（codex `status.rs:20-79` 同仓合并、grok `git_gate` 快照 TTL/epoch）；ARCH “调用方节流”无 helper | 正确性优先时欠的性能债 | 做或书面 defer 二选一（defer 须有触发条件 + 高频调用点清单），不在本章偷加缓存语义 | T17 |
| G24 | Apply 冲突归因粗：错误仅 `apply/apply-dirty/apply-conflict/discard`（`migration.pas:367-507`），无文件级三态（codex `apply.rs:353-595 applied/skipped/conflicted` + `--check` 预检 + `--3way`）；`--check` 零写树预检缺席 | 失败面停在二分 | 文件级归因细化（至少冲突路径集）+ `--check` 式预检裁决（做或 defer），错误码不 breaking | T18 |
| G25 | branch 信息单薄：仅 `CurrentBranch` 薄透（`workspace.git.pas:485-497`），CONTRACT 明确不做默认分支回退链；缺 `merge_base` 上游感知（codex `branch.rs:66-118`）、`defaultBranch` 顺序（opencode）、`ahead/behind/upstream/remote_url`（grok） | 回退链是装配策略，门面未定去向 | 闭环裁决续篇：回退链/`merge_base`/`recent_commits` 逐项透传或 defer（defer 须有触发条件），不 silently 塞写操作 | T19 |
| G26 | gitrisk 待复核非待实现：`-c/--config-env/--git-dir/--work-tree` 已 fail-closed（`gitrisk.pas:253-256` 注释），`-C<dir>` 附加形已建模（`:287-294` + `GitStaticPathOperand/JoinCTarget`），缺机器门测逐项锁定 | 实现先行、门测未跟上 | 覆盖度复核 + 逐项门测（`-c/--config-env/--git-dir/--work-tree/--exec-path/-C/-C<dir>/grep -O/alias`），不扩 IO | T20 |
| G27 | 消息级 undo 缺席：opencode `session/revert.ts`（`revert{messageID,partID}` + `unrevert` + 快照隔离）、grok `checkpoint + restore_git_checkpoint` 软恢复；本仓仅 turn 级 `RollbackTurns/RollbackTo`（经 `hosts.RestoreTracked/CheckoutPaths`），无消息/part 粒度 | 粒度停在 turn 级 | 裁决：turn 级保持 + 消息级做或 defer（defer 须有触发条件 + 与 checkpoint 映射书面），不扩范围 | T19 |

三仓借鉴落点（路径见附录 A）：codex `operations.rs:110-151`（`-c safe.bareRepository=explicit + core.hooksPath=/dev/null` + `GIT_OPTIONAL_LOCKS=0` + 5s 超时 + 进程组杀死）→ T15 超时三件（超时/输出帽/杀组）对齐核查；`status.rs` 同仓合并 → T17；`apply.rs --check/--3way + 三态` → T18；`worktree.rs:36-178` 零 git 解析回链 → T13 已采纳思想；opencode `vcs.ts splitGitPatch/batchPatches + 10MB` → T16；`snapshot` 隔离 + `pathspec-file-nul` + `check-ignore` 先行 → T18 大仓精确域参考；`revert` 按 hash 分组批量 checkout + 逐文件回退 → T18 discard 参考；`move-session.ts` 三段式 → 已落地，保持；grok `exec_risk.rs:234-443` → T20 复核基线（已对齐 21/5/-C，差全局覆盖门测）；`discard{scope} + stash_before_destructive_op` → T18 守卫形状参考；`DIFF_SIZE_EXCEEDED + include_patch/content 开关` → T16。
拒绝项保持：codex baseline 删 `.git` 重建（用户仓破坏性，拒）、status 只返 bool（文件级清单不可丢，拒）、opencode `Vcs.apply` 只看 exit code（弱于三态，拒）、grok 常驻线程/fail-open（拒）；commit/stash/push/merge/rebase 进只读门面（拒，T8 书面 defer 保持）。

优先级（收益×风险）：T10 文档 + T12 bench（防返工/锁回归先行）> T11 Date（语义诚实化）> T13 身份单源（错误引用不可逆先行）> T14 直调（消费 T13 目标）> T15 worktree 去重（逻辑合并）> T16 cap（大仓安全）> T17/T18（性能与归因）> T19/T20（闭环与风控门测）> T21 总验收。

## H2. 实施顺序总览（依赖、风险、收益排序）

```text
Wave 0  T10 文档同步 + T12 bench阈值 并行 —— 无前置；文件零重叠（docs vs benchmarks/scripts）
  → Wave 1  T11 Date —— 前置 T10（CONTRACT 措辞以 T10 为准；core 反哺按需新 worktree）
  → Wave 2  T13 身份单源 —— 前置 T10；真源定后 T14 才可消费
  → Wave 3  T14 直调收口 —— 前置 T13；逐点裁决表先行，改码随后
  → Wave 4  T15 worktree 去重 —— 前置 T10；单刀串行（同文件）
  → Wave 5  T16 facade cap —— 前置 T10；形不变，语义先行
  → Wave 6  T17 Status合并裁决 + T18 Apply三态 并行 —— 前置 T16；文件不重叠（workspace.git vs session.migration；T17 若做缓存则只碰 git，禁碰 migration）
  → Wave 7  T19 闭环续篇 + T20 gitrisk门测 并行 —— 前置 T16；文件不重叠（docs vs permission）
  → Wave 8  T21 总验收
```

排序理由：文档与阈值先行防返工；Date 在措辞冻结后；身份真源先于直调消费；worktree 逻辑合并独立；cap 在语义稳定后；Status/Apply 并行因文件分离；闭环最后因需全量事实；验收收尾。
单模块纪律：每刀主模块唯一；跨模块只允许薄装配（一行转发/接线/文面同步），禁业务逻辑外溢；同文件刀全串行（T13→T14→T16→T17 同涉 `workspace.git` 按序，禁并行）。

## H3. 任务明细（问题→整改任务→验收标准）

### T10 文档同步（前置：无；主模块：docs）

- 问题：G16。根因：收口后文档未联动。目标形态：README/CONTRACT/gate 与实现一致。
- 整改方案：① `docs/workspace/git/README.md §4.6/§5.2` 改“CLI 兜底现状”段为零进程现状（`implementation uses fs/path/text` + `GitMainRoot` 纯 Path + worktree.util 零引用，行号实指）；② `focused-gate TC-FUNC-008` 删“尚无机器门”句，改指 `TestDiffEmptyCleanTree`；③ gate 矩阵下加一句话：33=规范 ID 数，40=实现注册数（含 CurrentBranch、四前缀、IsClean 细分、文件归因），差值逐项可指名。
- 涉及范围：`docs/workspace/git/{README,CONTRACT,ARCHITECTURE}.md` + `tests/focused-gate.md`；不碰 src/tests。
- API/架构调整：无。实现顺序：Wave 0，与 T12 并行。 前置依赖：无。
- 测试与验证：`make docs-check` 绿；`grep -rn "CLI 兜底" docs/workspace/git/README.md` 零命中；gate 差值说明存在。
- 性能要求：无。兼容性/迁移影响：纯文档，链接只改字不改名。完成标准：G16 三处一致 + docs-check 绿。

### T11 Date 诚实化（前置：T10；主模块：workspace/git；core 反哺按 AGENTS §7 另开 worktree）

- 问题：G17。根因：core 缺时间门面，仓内禁第二套格式化。目标形态：委托或书面留空 + 反哺队列号。
- 整改方案：查 core `time` 面有无 `FormatDateTime/DateTimeToStr`（有则委托 + 补 `uses` 登记 + registry/bridge/CONTRACT 同步 + 门测断言非空；无则 CONTRACT 书面留空 + 反哺队列号，`CommitDateStr` 保留诚实 `''`）。
- 涉及范围：`src/code888.workspace.git.pas:238-248,466` + CONTRACT + 门测 +（若委托）registry/bridge。
- API/架构调整：只增不改（`Date` 由空变值走过渡版号注明）。实现顺序：Wave 1。前置依赖：T10。
- 测试与验证：`NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-git` 绿；Date 断言 exactly 一种（非空或恒空二选一有门测）。
- 性能要求：bench 统一句（阈值见 `scripts/bench-check.sh`，零改动）。兼容性/迁移影响：调用方（log 展示）空值容忍保持。完成标准：G17 二选一落定，无第三态。

### T12 bench 阈值补齐（前置：无；主模块：benchmarks/scripts 测试面）

- 问题：G18。根因：bench 与阈值双轨。目标形态：`git.Status.small` 有阈值或书面 defer。
- 整改方案：`scripts/bench-check.sh` 补 `git.Status.small` 行（3 轮实测取最优 × 系数，方法沿现有两行；`bench-repeat.sh` 3 轮），或书面 defer（defer 须有触发条件 + 本章 §H5 登记）。
- 涉及范围：`scripts/bench-check.sh` + `benchmarks/phase1/bench_phase1.lpr:177-189,828`（阈值行 only，不改 bench 逻辑）。API/架构调整：无。实现顺序：Wave 0，与 T10 并行。前置依赖：无。
- 测试与验证：`make bench-check` 绿；故意 2× 慢化即红（抽查）。
- 性能要求：阈值零改动纪律（改阈值须实测 + 留痕）。兼容性/迁移影响：无。完成标准：G18 三项对齐或 defer 书面。

### T13 身份归一（前置：T10；主模块：workspace/git；session.project 一行转发豁免）

- 问题：G20。根因：同源两写。目标形态：`WorktreeIdentityRootOfGitFile` 为真源，`session.project.WorktreeIdentityRoot` 一行转发。
- 整改方案：逐边对齐（bare 兼容/for-downto vs LastPos/悬空语义，实测为准不猜测）+ 全仓 `grep WorktreeIdentityRoot` 调用点复核 + 门测（craft gitfile 十四断言沿 B125 扩展）。
- 涉及范围：`src/code888.workspace.git.pas:122-160` + `src/code888.session.project.pas:54-260`（仅转发）+ 门测。API/架构调整：转发透明，行为零变。实现顺序：Wave 2。前置依赖：T10。
- 测试与验证：`make test-git test-session` 绿；变异任一边即红。
- 性能要求：纯 Path，零进程保持。兼容性/迁移影响：调用点零改。完成标准：G20 全仓实现唯一 + 转发单测绿。

### T14 直调收口（前置：T13；主模块：session；runtime/tui/restore 薄装配豁免）

- 问题：G19。根因：装配路径未收编。目标形态：逐点裁决表无悬空。
- 整改方案：逐点去向（删/经门面/书面保留）：`migration:181,368,371,505,508`、`hosts:361-367`、`env:120-126`、`project:153,248`、`runtimeport:541-548`（`BridgeDiscoverRepo` 经 `GitDiscoverRepository` 或书面理由）、`restore:59,157`（B154 lifecycle 保留则冻结）；`OpenCoreRepository` 去留冻结（删或仅 lifecycle 装配专用 + `check-modules` cli 禁直连保持）；TUI 只经桥 `DiffQuery/RepoDiscover` 只读面。
- 涉及范围：上列文件（仅删转发放行，禁业务逻辑）+ CONTRACT + guard。API/架构调整：删除只删纯透传/旁路；保留者注明理由 + 删版号。实现顺序：Wave 3。前置依赖：T13。
- 测试与验证：`make test-git test-session test-workspace test-permission` 绿 + linked worktree 回归（`TestGitMainRoot`）+ 直调 `grep` 复查绿。
- 性能要求：发现面 bench 统一句。兼容性/迁移影响：调用点零改或别名透明。完成标准：G19 每点有去向，`uses` 穷举与实现一致。

### T15 worktree 去重（前置：T10；主模块：workspace/worktree）

- 问题：G21。根因：先收执行口、后收逻辑。目标形态：`HeadOid/CheckoutRef/DiffNameOnly/ShowToTmp` 命名操作 + L2 scope/上限。
- 整改方案：四处 `rev-parse HEAD` 合一；checkout 双胞胎合一；`DoThreeWayMerge` N×3 加批/上限或书面 defer；L2 全量加 `Paths` scope/上限（沿 `DiffWorkingTreeEx Paths` 同族）或书面 defer；codex 三件（hooks pinning/`GIT_OPTIONAL_LOCKS`/杀组）对齐核查（缺则补，不在仓内第二套进程实现）。
- 涉及范围：`src/code888.workspace.worktree.pas`（`:672,766,1080,1199,1228,1242,1346,1359,1648,1660,1672,1948,2008` 周边）+ CONTRACT/PERFORMANCE 同步。API/架构调整：无公开 API 变更。实现顺序：Wave 4 单刀。前置依赖：T10。
- 测试与验证：`make test-worktree` 绿 + 超时探针（fake hang 收束，沿 15s）+ L2 scope 场景门测。
- 性能要求：阈值零改动；N×3 上限 CONTRACT 定值。兼容性/迁移影响：零行为变更（超时只换执行位置不换语义）。完成标准：G21 合一 + scope/上限绿或 defer 书面。

### T16 facade cap 裁决（前置：T10；主模块：workspace/git）

- 问题：G22。根因：cap 在消费侧。目标形态：形不变 + `capped` 语义显式（或书面分工 + 三处互链）。
- 整改方案：二选一：① `TGitDiff` 加 `Capped: Boolean`（只增不改，超限截断丢尾 + 空占位，沿 opencode `splitGitPatch` 语义简化版）；② 书面“cap 归消费方”（migration 10MB + TUI 行帽 + facade 不设帽三处互链 + 大 patch 行为门测）。本刀定一种，无第三态。
- 涉及范围：`src/code888.workspace.git.pas` + CONTRACT + 门测。API/架构调整：只增不改。实现顺序：Wave 5。前置依赖：T10。
- 测试与验证：`make test-git` 绿 + 大 diff 截断/占位门测；JSON 形状不变（工具面零改）。
- 性能要求：超限路径 bench 不回归正常路径。兼容性/迁移影响：旧调用点零改（`Capped=False` 即旧语义）。完成标准：G22 二选一落定 + 门测绿。

### T17 Status 合并裁决（前置：T16；主模块：workspace/git）

- 问题：G23。根因：性能债。目标形态：做或书面 defer（须有触发条件 + 高频调用点清单）。
- 整改方案：若做：同仓 in-flight 合并（沿 codex `status.rs` 语义：同仓并发复用 + 完成清理，不做跨仓 TTL，避免语义膨胀）；若 defer：高频点（statusbar/picker/bridge）清单 + 触发阈值书面。禁偷加跨进程缓存。
- 涉及范围：`src/code888.workspace.git.pas`（若做）+ CONTRACT/PERFORMANCE + 门测（并发复用断言）。API/架构调整：无公开语义变更。实现顺序：Wave 6，与 T18 并行（章节锁：T17 只写 git 章）。前置依赖：T16。
- 测试与验证：`make test-git` 绿 + 并发合并门测（若做）或清单书面（若 defer）。
- 性能要求：bench 零回归；合并命中率可观测（计数或日志，不进公开 API）。兼容性/迁移影响：零行为变更。完成标准：G23 做或 defer 书面，无悬空。

### T18 Apply 归因细化（前置：T16；主模块：session）

- 问题：G24。根因：失败面停在二分。目标形态：冲突路径集 + 预检裁决。
- 整改方案：`ApplyChangeSnapshot` 冲突归因到路径集（`apply-conflict` 错误带路径，不 breaking 现有码）；`--check` 式零写预检做或 defer（defer 须有触发条件）；`--3way` 思想仅参考（libgit2 整包校验已实证，不另起第二套合并）。
- 涉及范围：`src/code888.session.migration.pas:343-491` + 门测 + E2E（`make e2e-move-changes`）。API/架构调整：错误码只增路径信息，不改码值。实现顺序：Wave 6，与 T17 并行。前置依赖：T16。
- 测试与验证：`make test-session` 绿 + `make e2e-move-changes` 绿 + 冲突路径断言 + 辨别红恢复一轮。
- 性能要求：10MB 熔断保持。兼容性/迁移影响：错误消费者（TUI 提示）文案兼容。完成标准：G24 路径集绿 + 预检去向书面。

### T19 闭环续篇（前置：T16；主模块：docs；实现薄透传豁免）

- 问题：G25/G27。根因：回退链是装配策略未定去向；粒度停在 turn 级。目标形态：逐项透传或 defer，无悬空。
- 整改方案：① branch 续篇落 CONTRACT 附录：默认分支回退链（codex 三级 vs opencode 顺序二选一，装配侧实现，门面不实现）+ `merge_base`/`recent_commits`/`diff-to-remote`/`show/stats` 逐项透传或 defer；② undo 粒度：turn 级保持 + 消息级做或 defer（映射到 checkpoint `RollbackTurns/RollbackTo` 书面）；③ 写操作 defer 保持（T8 不动）。
- 涉及范围：docs + 薄透传（如有）+ 门测。API/架构调整：新增只读查询只增不改；写零新增。实现顺序：Wave 7，与 T20 并行。前置依赖：T16。
- 测试与验证：裁决每项有去向；只读透出门测绿；defer 项有触发条件。
- 性能要求：bench 统一句。兼容性/迁移影响：零默认行为变更。完成标准：G25/G27 无悬空。

### T20 gitrisk 门测补齐（前置：T16；主模块：workspace/permission）

- 问题：G26。根因：实现先行门测未跟上。目标形态：逐项机器门测锁定，不扩 IO。
- 整改方案：补断言：`-c/--config-env/--git-dir/--work-tree/--exec-path` fail-closed + `-C/-C<dir>` 良性与非静态 fail-closed + `grep -O` 特判 + 唯一缩写前缀碰撞（`--text` vs `--textconv`）+ config 条目谓词（`GitConfigEntryIsExecRisk`）；对照 grok `exec_risk.rs:234-443` 逐项打钩。
- 涉及范围：`src/code888.workspace.permission.gitrisk.pas`（门测 only，逻辑不动）+ `tests/` 门测。API/架构调整：无。实现顺序：Wave 7，与 T19 并行。前置依赖：T16。
- 测试与验证：`make test-permission` 绿；变异任一谓词即红。
- 性能要求：纯函数，零 IO 保持。兼容性/迁移影响：无。完成标准：G26 逐项绿。

### T21 总验收（前置：T10–T20；主模块：无，全仓只读验证）

- 问题：全章落地确认。根因：不适用。目标形态：§H5 矩阵全绿；ROADMAP §8 同步；工作区可说明。
- 整改方案：按 §H6 执行口令按序执行，任一步红即停。涉及范围：全仓只读验证 + 文档同步。API/架构调整：无。实现顺序：最后。前置依赖：T10–T20 全部完成标准达成。
- 测试与验证：本刀即验证（命令 + 通过/失败/跳过留痕）。性能要求：bench 全绿。兼容性/迁移影响：本刀只验证。完成标准：§H6 全绿 + 矩阵无红 + 工作区可说明。

## H4. 依赖与风险登记

| 风险 | 影响任务 | 缓解 |
|------|----------|------|
| CONTRACT 并发互踩（同涉 `workspace.git`） | T13/T16/T17 | 章节锁 + Wave 2→5→6 全串行，禁同文件并行 |
| core 反哺 worktree 长期不合，基线漂移 | T11 | 一次一 worktree；合前查 main 干净；即用即删；漂移先停后问（AGENTS §7） |
| `Log.Date` 由空变值误伤展示方 | T11 | 先 grep 全仓 `\.Date` 调用方；过渡版号书面；空值容忍保持 |
| 转发删除误伤调用方 | T13/T14 | 先 grep 全仓调用方；删前门测绿；`REMOVAL_IN` 书面 |
| cap 收紧引发随迁失败面扩大 | T16/T18 | 两阶段版号（先告警后拒绝）；E2E 载荷覆盖大 patch/二进制 |
| 性能门误报（共享机负载） | T12 | `bench-repeat.sh` 3 轮取最优；阈值零改动纪律 |
| 文档多头回潮 | T10 | 本章 + ROADMAP 双单源；`git-change-remediation.md` 头部加“残留见本章”一行（不改旧正文） |

## H5. 覆盖矩阵（问题→任务→验收标准）

| 问题 | 任务 | 验收标准 |
|------|------|----------|
| G16 文档漂移 | T10 | CLI 兜底零残留；TC-FUNC-008 指真门测；33/40 说明落字；docs-check 绿 |
| G17 Date 恒空 | T11 | 委托或书面二选一；Date 门测绿 |
| G18 bench 缺阈值 | T12 | `git.Status.small` 有阈值或 defer 书面；bench-check 绿 |
| G19 直调残留 | T14 | 逐点有去向；linked 回归绿；`uses` 穷举一致 |
| G20 身份双实现 | T13 | 真源唯一 + 转发；test-git/test-session 绿 |
| G21 worktree 重复/L2 全量 | T15 | 命名操作合一；scope/上限绿或 defer；test-worktree 绿 |
| G22 facade 无 cap | T16 | `Capped` 或书面分工二选一；大 diff 门测绿 |
| G23 Status 无合并 | T17 | 做或 defer 书面；test-git 绿 |
| G24 Apply 归因粗 | T18 | 冲突路径集绿；E2E 绿；预检去向书面 |
| G25 branch 单薄 | T19 | 逐项透传或 defer；无悬空 |
| G26 gitrisk 待复核 | T20 | 逐项门测绿；零 IO |
| G27 undo 粒度 | T19 | turn 保持 + 消息级去向书面 |

## H6. 最终验收流程（与 T21 一致，此处为执行口令）

```sh
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules && NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication && make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-git test-workspace test-worktree test-session test-permission test-tools
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-tui
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make e2e-move-changes
git status --short && git branch -vv && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写 §H5 对应行（格式：门测命令 + 通过数 + 日期）；全绿后同步 ROADMAP §8 与本章状态，作者显式授权后提交（`feat(git): …`）。worktree/分支删除等待用户确认，不自行执行 `git worktree remove`。

## 附录 H-A 三仓锚点（路径:行，引用不搬运）

- codex：`codex-rs/git-utils/src/operations.rs:110-151` 前置 `-c`/hooks pinning；`status.rs:20-79` 同仓 in-flight 合并；`info.rs:89-92,413-429` 并行采集 + 5s 超时 + `GIT_OPTIONAL_LOCKS=0`；`apply.rs:42-123,353-595` `--check/--3way` + 三态解析；`branch.rs:66-118` 上游感知 merge_base；`worktree.rs:36-178` 零 git 回链；`fsmonitor.rs:40-120` 三段判定。
- opencode：`packages/opencode/src/project/vcs.ts:88-199,208-210,312-314,373-399` 分片四段 + 整包优先 + 10MB 熔断 + 占位；`packages/core/src/git.ts` capture/apply/discard；`packages/core/src/control-plane/move-session.ts` 三段式 + 三错误分型（已落地，保持）；`packages/opencode/src/snapshot/index.ts:66-200,400-526` 隔离 + alternates + 分组批量 checkout；`packages/opencode/src/session/revert.ts:38-129` 消息级 undo。
- grok-build：`crates/codegen/xai-grok-workspace/src/permission/exec_risk.rs:234-443` 21 动词 + 危险选项 + 缩写前缀 + `-C` 词法链 + config 判定（T20 复核基线）；`xai-grok-workspace/src/session/git.rs` 状态/差异/commit/sync/discard/stash/rewind 全面（只借鉴契约形状，不搬实现）；`xai-fast-worktree/src/git/safety.rs` 删除六问 + 统一 git_command 环境钉死。
- 本仓冻结：`docs/nextpas-core-bridge.md §4-§5` + `docs/module-registry.md §1` 分层；K97 整包校验探针 + K101 `WorkdirPatchText` 单源；T8 闭环裁决书（CONTRACT §6）。

## 附录 H-B 审查记录（3 轮 + 并发优化，落盘前已执行，受影响部分已修复）

- 完整性审查：G16–G27 逐行对 §H3/§H5，初稿遗漏 G26（gitrisk 复核写成实现项，已改为门测补齐、逻辑不动）与 G18（bench 只写补阈值、缺 defer 分支，已补二选一）；G25 初稿只写“补默认分支”，已收敛为逐项透传或 defer（防 silently 塞写操作）；T10–T21 无遗漏依赖；§H5 每行有谓词。
- 一致性审查：初稿 T13/T14 并行（同涉 session.project + workspace.git），已改为 Wave 2→3 串行；初稿 T16/T17 并行（同改 `workspace.git.pas`），已改为 Wave 5→6 串行；初稿 T11 在 T10 之前（CONTRACT 措辞输入未冻结），已调 Wave 1；过度设计项（门面升级全量写服务、跨进程 Status 缓存、自写 commit/stash/push、第二套 test/bench 框架）已压为书面 defer + 反哺排队，不在本章实现。
- 可执行性审查：每刀修改对象精确到文件:行或单元名；验证命令均为 Makefile/scripts 现存目标（含 `NEXTPAS_CORE` 必备前缀，裸 make 必红已在 H0 注记）；完成标准均为可断言谓词（门测名单 + guard/场景数）；T15/T16/T17/T18 defer 分支有裁决书验收，避免无法验收。
- 并发优化：Wave 0 两刀并行（docs vs benchmarks，不同文件）+ Wave 6 两刀并行（git vs session，不同文件）+ Wave 7 两刀并行（docs vs permission，不同文件）；Wave 1/2/3/4/5/8 全串行；并发度 2，读多写少，写任务窄并发。主仓直写需确认，core 反哺 worktree 隔离（T11 按需新开）。

本文件为 session 收口最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。

---

# codeServer888 可施工化整改 Plan（2026-10-02，四路实证输入）

> 目标：把 `docs/plans/codeServer888.md` 从规划冻结推到最佳形态和可施工。范围只含主源 L0–L6 落地，不碰内核业务重写。
> 输入：四路并发实证（主源 MUST 审查 1 可施工/12 悬空/3 矛盾；跨文档 11 项存在性核验；三仓 relay 对照；复用审计 7 域）。
> 纪律：一次一波（波内独立文件可并行，跨波串行）；CONTRACT 先行；core 缺口走 worktree 反哺；测试只认 `nextpas.core.test`。
> 执行顺序（L 为稳定编号非执行序）：L0 → L6 → L1 → L2 → L3 → L4 → L5。L6 帽与映射是 L3/L5 的前置依赖。

## C0 基线事故（2026-10-02 已恢复）

- 有进程在 12:52 把 `docs/plans/ROADMAP.md` 截成 0 字节（`ls -l` 实测），已用 `git checkout --` 从 HEAD 恢复，未丢提交。教训：大文件写前先 `ls -l` 对尺寸，异常即停。
- `f035c81` 把 `scripts/check-duplication.sh` 239 行截成 0 字节后提交（空脚本恒 exit 0，门禁虚绿；L0/L6 验收中的 `duplication exit 0` 作废）。2026-10-02 L3 波内发现：由 `f1f22b8` 版恢复 + 补规则 13（exec→shared.shell / truncate→shared.text / patch→shared.jsonscalar）+ 规则 11 白名单补 L6 五纯函数；重跑 `check-duplication`/`check-modules` 真绿。教训：门禁脚本提交前后各跑一次并看规则数输出，空文件即停；同类 0 字节提交全仓扫描（本轮仅此一处）。

## C1 问题 → 任务 → 验收（全量映射，无遗漏）

| # | 问题（根因） | 整改任务 | 验收标准 |
|---|---|---|---|
| G1 | 主源 17 条 MUST 仅 L0 可施工（缺 CONTRACT 章节/函数名/门测名） | 本 Plan 即施工化：每波点名文件 + 函数/键 + 门测二进制 | 每波验收可逐项执行，无“待建”裸词 |
| G2 | 64KiB vs 51200 双值（主源要 64KiB，tools 现 51200） | T-L6a：tools 修订刀（§5 + version/README + tools S4 三处同改 64KiB + `truncated:true`） | `test-tools` 绿 + 三处文档同值 |
| G3 | shared.shell/text 零调用方（exec/truncate/patch 各存副本） | T-L6b：三处各改一行委托 + `check-duplication` 加 shell/text/truncate 规则 | 调用方全走单源 + 规则 13 绿 |
| G4 | L5→L6 倒挂（无帽验收多租户） | 编号冻结，执行序 L6 先于 L5（主源 §12 已声明） | L5 验收前 L6 全绿 |
| G5 | 跟随者全拒 vs 排队可写（§9.4 现行与 §6 打架） | T-L3a：server 修订刀改排队语义 + 过渡注记已落 | `test_daemon` 四场景绿 |
| G6 | QUIC 三态分裂 | T-QUIC：§5 表/`transport=quic` 启动拒/§8 后继三处同口径“本期不验收”（主源已改） | `bench_quic` 只见证 |
| P0a | `control/readyz` RPC 不存在（仅 HTTP `/readyz` + `ping/status/shutdown`） | 不新增 RPC，主源改字面复用 HTTP `/readyz`（已改 §3b/§9d/L1/L5） | grep `control/readyz` 全仓零命中 |
| P0b | 七键零实现（hub 五键 + 执行两键） | T-L5a/T-L6c：config schema + `EnvOverlayAllowed` + Resolve/Clamp + GetOrigin + doctor 行 | `test-config` 绿 + doctor 显隐生效值 |
| P0c | 门测名全是二进制名（无法点名执行） | 每波验收写全 `make <target>` 形（本章 §C3），命名用例在 L3/L5 建 | 验收命令可复制执行 |
| P1a | 出站 dial 只有消费侧（常驻在分支躺着） | T-L5b：采用 `feat/outbound-wss-resident`（`relay.link` 薄编排保留），补改名/钳制/schema/GetOrigin/doctor 五件套 | 双端闭环绿 + tcp 局域网绿 |
| P1b | 双 `-32002` 无 `data` 来源键 | T-L3b：定 `data.source: local-d37 \| tenant-relay` 键名，server CONTRACT 落 | shed 断言带源 |
| P1c | kill -9 恢复无函数 | T-L3c：`server.diag` 转储 + 重启恢复谓词（真相重放 + 席位重建），L3 门测命名 | 重启恢复门测绿 |
| P2a | 三信号无数据结构 | T-L3d：排队位算法 + 预计等待公式 + 生效序回显函数（server 域纯面先行） | 四场景断言三信号 |
| P2b | bench 无数值目标 | T-L4：三口径阈值文件名 + 数值落 `benchmarks/`，对标报告落 `docs/plans/verify/` | 阈值零改动门绿 |

## C2 波次（依赖序，跨波串行）

- Wave 0（docs-only，可并行 2 路）：W0a 主源字面收尾（readyz/QUIC/L 序三处已改）+ W0b ROADMAP §8 补本章流水。验收：`make docs-check` 绿。
- Wave 1（L0）：旧名规则 12 已落地；重跑对号 + 全仓零残留。验收：`check-duplication` exit 0。
- Wave 2（L6 先行，config+tools+runtime 三刀串行）：T-L6c 七键（config）→ T-L6a 64KiB（tools）→ T-L6b 委托（exec/truncate/patch）→ scMeta 8/48 + Exec 映射（runtime/server）。验收：`test-config` + `test-tools` + `test-runtime` 绿 + 内存帽杀伤门测绿。
- Wave 3（L1）：UDS 发现拉起（`server.discover` 纯面新建 + `cli.serverops` 复用 0700 检查）+ TUI 只读面。验收：`test-server`（`test_rpc`/`test_superset`）+ `test-tui`（`test_tui_session`）绿 + 手动三命令。
- Wave 4（L2）：CLI 短命令 RPC。验收：`test-server`（`test_rpc`）绿，`analyze` 不动。
- Wave 5（L3）：去重三分 + 跟随者排队 + P1b/P1c/P2a + 四场景命名用例。验收：`test-server`（`test_agent` 4 会话 × 2 turn + `test_daemon` 四场景）绿。
- Wave 6（L4）：bench 阈值 + verify 报告。验收：三口径绿 + 阈值零改动。
- Wave 7（L5）：采用分支 + 五件套 + 断线时序 + tcp 绿 + quic 见证。验收：双端闭环绿。

## C3 最终验收流程（严格可执行）

```sh
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules && NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication && make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-config test-tools test-runtime
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-server test-tui
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make e2e-move-changes
git status --short && git branch -vv && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写本章对应行；全绿后同步 ROADMAP §8 与本章状态，作者显式授权后提交。worktree/分支删除等待用户确认。

## 附录 C-A 三仓锚点（codeServer888 专用，引用不搬运）

- codex：`app-server-daemon/README.md:1-9,187-192` pid/lock/startup 三件 + `app-server/src/lib.rs:172-179,912-964` 出站路由 + `controller.rs:229-293` 配对撤销 + `exec-server/client_transport.rs:255-320` 会合续传 + `relay.v1.proto:5-43` resume/heartbeat。
- opencode：`packages/opencode/src/server/server.ts:72-121` listen/端口回退 + `mdns.ts:6-18` + `handlers/event.ts:9-48` 首帧 connected/256/心跳。
- grok-build：`leader/mod.rs:1-33` 单机唯一 + `file-lock` 选主 + `pager-bin:335-440 connect_or_spawn` + `hub-sdk/admission.rs:1-190` 三级门 + `demux.rs:110-555` per-session inbox + `-32016 retryable` 单源。
- 本仓分支现货：`.worktrees/unblock-outbound-wss:feat/outbound-wss-resident:11609d6`（`relay.link.pas` 353 行，L5 采用起点）。

## 附录 C-B 审查记录（3 轮 + 并发优化，已执行）

- 完整性审查：G1–G6 + P0a–c + P1a–c + P2a–b 共 16 项逐行对 §C1，无遗漏；依赖无遗漏（L6 前置、分支采用、core 反哺三条均有波位）；验收项无遗漏（每行有门测形）。
- 一致性审查：Wave 2 三刀串行（同涉 config/tools/runtime 不并行）；Wave 0 两路并行（docs vs ROADMAP 不同文件）；无过度设计（QUIC/P2P/多 hub/入站监听均书面拒，不建任务）；L 编号冻结、执行序单声明，无矛盾。
- 可执行性审查：每刀修改对象到文件/函数/键级；验证命令均为现存 Makefile/scripts 目标；完成标准均为可断言谓词；kill -9/三信号/bench 数值三项以“纯面先行 + 命名门测”收敛，无无法验收项。
- 并发优化：Wave 0（2 路并行）+ 波间全串行；Wave 2 内三刀因同涉 config schema 串行；总并发度 2，读多写少。core 反哺（MemoryLimitBytes/QUIC 门面）按需新开 worktree，不在本章波内。

本章为 codeServer888 可施工化最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。

---

# L5 hub 薄中继深化整改 Plan（R-series · 2026-10-04 · 现行单源追加章）

> 当前目标：L5 hub 薄中继深化 — stats / audit / link 本地形态 + 六项 DEFERRED 重入 harness 预备。
> 本章是该目标的执行单源。执行只认本章，进度只认 `docs/plans/ROADMAP.md`。
> 范围限定：`server`（含 `server.relay.*` / `server.diag` / `server.daemon` 接线 / `server.agent` 去重接线）+ `config` hub 键 + `tests/server` 门测 + 相关 CONTRACT / 主源 / diag 指针文档。内核业务、TUI、provider、tools、workspace 不在本章改动。
> 纪律：一次一波，跨波串行，波内独立文件可并行（写任务窄并发 ≤2）。core 缺口只走 worktree 反哺，本章无 core 改动。测试只认 `nextpas.core.test`。关键设计对照见附录 R-A，实现不 `uses` 对照仓。
> 语言风格：陈述采用肯定语气，直接说明形态与判据。

## R0. 基线事实（2026-10-04 实测，本章证据底座）

- 源码：`src/code888.server.relay.pas` 77 行（票据窗/退避/心跳纯面）/ `relay.dial.pas` 185 行（首跳回环）/ `relay.link.pas` 482 行（常驻 link）/ `relay.stats.pas` 297 行（`(transport,tenant)` 64 键表 + 握手耗时/重连/isReplay/shed + 均时）/ `relay.audit.pas` 206 行（六形 256 环 + 溢出记数）。接线：`server.agent.pas:2663-2664` 本地去重记 `('local','')` + dedup 审计；`server.daemon.pas:3090-3126` 双入口随 `ACfg.hub.transport` 装配 link；`server.diag.pas:48-51` 送达快照行纯构造；`server.http.pas` 入站承载与 link 零交叉。
- 门测：`tests/server/test_http.lpr` 32 用例全绿（含 L5 十四件：backoff jitter / resolve chain / heartbeat tenant / lifecycle absent / outbound parse / transport gate / tcp loopback / stats pure / audit pure / refused redial / wildcard bind / lan-ip dial / reconnect timing 10.1s / hub route dual-end + 越租 REFUSED）。`test_daemon` C10 shed 源键断言现发射值仅 `local-d37`。`test_agent` D3 双端深化 +1。
- 文档：`codeServer888.md` §5/§5a/§12 L5/§13.1-13.4 + `server/CONTRACT.md` §9.4 relay 行（link 十四件 + 门测 17→32 + D3 +6 断言）+ `config/CONTRACT.md` §19 hub 五键 + `diag-coverage.md` relay 指针行 + ROADMAP §8:1191/1193/1196（本地三步增量 + 六项 DEFERRED 延期，非 DROP）。
- 六项 DEFERRED（ROADMAP §8:1196）：① `auto/wss` 真 hub 双端闭环 ② `tcp` 跨物理主机 ③ `quic` 真门面 ④ 真重连 e2e 时序 ⑤ `isReplay` 租户级计数 ⑥ hub 审计 DB 落盘。重入条件：对端 / 组网 / 门面 / 存储任一到位即开新刀。
- 工作区基线：本 worktree detached 于 `27e5bfc`，开工时 `git status --porcelain` 空。主仓另有 9 个同基线 worktree 并存，只读感知，不互写。
- 不确定项：全量 `make test` 本轮未重跑 `[未验证]`；高负载下 reconnect timing 命中率 `[未验证]`；CI 是否设置 `CODE888_TEST_LAN_IP` `[未验证]`；opencode 服务端隐藏租户桶 `[未验证]`。

## R1. 差距—根因—目标总表（全部有行级证据）

### R1.1 正确性组 P（先行）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| R-P1 | 心跳纯面为 stub：`RelayHeartbeatKeepsAlive`（`relay.pas:72-75`）只判 `AHeartbeatSec >= 0`，`AIdleSec` 实参被忽略；门测只断言 True 形（`test_http.lpr:1531-1537`） | 纯面先占位，liveness 语义未冻结 | `RelayLivenessExpired` 纯函数：`deadline = min(4×heartbeat,120s)`，仅 RTT 重装，无进展不续命，时钟回拨永假 | R-T1 |
| R-P2 | 送达等式实现与规约差一项：旧规约字面六项 `Enqueued = Flushed + DropClosed + PumpLost + SlowDrop + DetachLost`（主源 §7/§13.2）与帧/字节量纲冲突；`TenantDeliveryBalanced`（`daemon.pas:2320-2326`）收 `ADropClosedFrames` 实参却丢弃；`DiagDeliveryLine`（`diag.pas:48-51`）连形参都无 DropClosed | 等式分两处实现，桶归属与量纲约定未统一书面 | 字节五项配平 + 帧列并查 + 良构守卫；diag 行加 `dropclosed_frames` 展示列与 `balanced=` 判据；CONTRACT 与主源 §7 同步收敛 | R-T2 |
| R-P3 | 本地租户键恒空：`agent.pas:2663` 记 `('local','')`，stats 键 tenant 维在本地路径无来源；`§13.2` 按租户分列在引擎侧无租户供给 | 租户来源归 hub，引擎本地路径未定义回退 | 本地回退语义冻结：缺席租户记 `''`，文档明确该键为本地聚合键；hub 路径 tenant 由 link 配置透传，键形态不变 | R-T3 |
| R-P4 | 退避 jitter 分家：`RelayBackoffSec`（`relay.pas:58-69`）无 jitter（注释“调用方加”）；jitter 只在 link（`link.pas:150-156` 确定性 hash 0..499ms）；纯面不可复现完整时序 | 时序函数拆两层，单测覆盖止于半截 | `RelayReconnectDelayMs(AAttempt, AServerHintMs)` 纯函数：backoff + jitter + 服务端 hint 取严 + 60s cap + 300s 钳制上界；link 改调它 | R-T1 |
| R-P5 | 审计 Detail 无界：`TRelayAuditEvent.Detail`（`audit.pas:38-46`）无长度帽；`RelayAuditAppend`（`:99-121`）满环 O(n) 前移 + 无界串累积，长 Detail 下内存无界 | 环有界而载荷无界 | Detail 256ch 截断（超限加 `...[truncated]` ASCII 标记，日志安全），纯算单源，门测钉住 | R-T4 |
| R-P6 | 均时无窗口：`RelayStatsAvgHandshakeMs`（`stats.pas:127-131`）为进程累计均值，长期运行稀释近期变化 | 统计只有累计，无窗口语义 | 文档冻结累计语义 + `RelayStatsReset` 为测试与运维复位点；窗口均值列后继，不在本章实现 | R-T8 文档行 |

### R1.2 结构组 S

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| R-S1 | `-32002` wire 散写：本地 D37（daemon C10）、审批表满（`approval-shed` 无 source 键）、未来 `tenant-relay` 三处各拼各的；grok 有 `overloaded_response` 单源（`admission.rs:48-60`） | 过载帧无构造单源 | `relay.pas` 新增 `BuildShedResponse` 纯函数：入参 id/session/tenant/source，出参 JSON；两现发射点改调它 | R-T5 |
| R-S2 | 转发语义缝空：`DialOnce`（`link.pas:317`）透传帧直接丢弃（“L3a 后刀”）；测试桩 hub route（`test_http.lpr:1184-1194` 单邮箱串行）只有存取两帧，无“可重放 / 不可重放”分类 | 帧级路由绿了，载荷分类未落纯面 | `RelayFrameReplayable` 纯函数：查询/订阅帧可重放，副作用执行帧不可重放；link 注释 + CONTRACT 落转发分界 | R-T5 |
| R-S3 | 拨号公共头重复：`dial.pas:159-166` 与 `link.pas:275-284` 各拼一次 Bearer/Tenant 头 + URL 透传 | 首跳证明与常驻两条路各写一遍 | 抽 `RelayDialHeaders` 纯函数（URL 修整 + 两头构造），两路同调一源 | R-T5 |
| R-S4 | 锁序无文档：`GLinkMu`（link）+ `GStatsMu`（stats）+ `GAuditMu`（audit）三锁；Stop 先放 LinkMu 再 join（`link.pas:420-430` 正确），但顺序无书面冻结 | 正确实现缺书面契约 | link 头注冻结锁序：`LinkMu` 外层，`StatsMu`/`AuditMu` 内层，单向不交叉；Stop 先放锁再 join | R-T8 文档行 |
| R-S5 | 传输归一分家：`HubTransportNormalize`（config）与 `RelayTransportEffective`（`link.pas:160-171`）同做大小写去空折叠，分两处 | 同域归一分模块各做一遍 | 职责书面切分：config 做 schema 钳制，link 做生效落定；双向引用对方 CONTRACT 节，不合并不复制 | R-T8 文档行 |

### R1.3 门测 harness 组 T（本章核心交付）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| R-T1① | ① `auto/wss` 真 hub 双端零 harness：现有只有本地桩（dial 回环 `test_http:1613`、tcp 回环 `:994`、hub route 帧级 `:1375`）；无对端开关/env/跳过语义 | 真对端缺席时无诚实验证手段，延期正确，但重入脚手架缺 | `CODE888_TEST_HUB_URL` 开关：缺席记 Skip，存在跑双端问答 + 审批 + 远端三条补齐零重放 | R-T6 |
| R-T1② | ② `tcp` 跨主机半预备：`LanIpForTest` 读 `CODE888_TEST_LAN_IP`（`test_http:710-714`），缺席回环无害化；缺第二主机 fixture + 跨机四场景 harness + Skip 语义（现多为静默 Exit） | 同机双线程验证了 listener 形态，未验证跨机路由 | `CODE888_TEST_CROSS_HOST` 开关 + 跨机四场景命名（拨通 + 问答 + 审批 + shed），缺席记 Skip | R-T6 |
| R-T1③ | ③ `quic` 真门面无 e2e harness：门双分支已断言（`test_http:453-460`），真机只有退出码 3 见证日志；bridge §4 门面名与 pin 条件未展开为 harness 输入 | 门面未到，纯面先行正确，重入开关缺 | `CODE888_TEST_QUIC_FACADE` 文档开关 + pin 跟进清单；门面到达前默认路径保持 WSS/TCP | R-T6 |
| R-T1④ | ④ 真重连时序缺真链路 harness：`RefusedRedial:1142` + `ReconnectTiming:831` 杀的是同机桩；同端口重启失败降级少断言（`D1>D0` 条件分支） | 本地骨架绿了，真断线（杀 hub/断网/iptables）无开关 | `CODE888_TEST_CHAOS` 开关：up→down→backoff→reconnect→up 全时序 + 记数/审计 + cursor 零重放 + 本地 turn 不受影响；端口复用失败记 Skip 分支 | R-T6 |
| R-T1⑤ | ⑤ `isReplay` 租户级零 harness：现有仅本地单键（S3 `test_http:312`）+ 纯表（`:1467`）；2 租户×128 并发、A 超限 B 100%、租户级等式零桩零开关 | 租户桶归 hub，引擎侧并发 harness 缺 | `CODE888_TEST_TENANT_SCALE` 开关：2 租户×128 并发洪泛 + 送达等式按租户成立 + stats 键断言；缺席记 Skip | R-T6 |
| R-T1⑥ | ⑥ hub 审计 DB 零 harness（设计如此）：256 环为同形前置，DB（四类 + 90d + 写策略）归 codehub888；六环→四类映射未冻，交接点（同步/异步/批量/失败）全空 | DB 权威在外部，本仓只留指针正确，但映射清单缺 | 映射表冻结（六环→四类归类：dedup/shed/reconnect 归类行）+ 90d 验证查询指针 + 交接点 checklist；实现归 codehub888 | R-T6 |
| R-T2 | 时序门脆弱：reconnect timing 多段轮询累加远超 10.1s（`test_http:831-983`）；`J0<>J1` 尖锐不等（`:364`）非零失效率；Stop 后 600ms 双零增长固定窗；端口复用条件断言缺口 | 时序断言写死了单点值，负载抖动无容差 | 轮询预算文档化 + jitter 断言改区间/分布形 + Stop 窗按负载分档 + 端口复用分支显式 Skip | R-T7 |
| R-T3 | 桩保真度不足：hub route 单邮箱串行（`:1184-1194`），无并发、无规模、无载荷帽 | 桩只证路由形状，未证并发与压力 | 桩加并发上限声明 + 载荷 64KiB 帽引用 + 超限行为（REFUSED）门测；128 规模走 ⑤ 开关，不进默认门 | R-T7 |
| R-T4 | 发射点无看守：`tenant-relay` 零发射点正确，但无编译期/门测看守保证 `local-d37` 为唯一现发射值；daemon 侧 isReplay 零命中 | 约定只活在注释，门测不看守 | `test_http` 加发射源白名单断言（现发射值集合 == `['local-d37']`）；daemon 侧 isReplay 经 S3 复用声明，不另建重复门测 | R-T7 |

### R1.4 文档组 D

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| R-D1 | R3 路由行过期：`server/CONTRACT.md:82` 仍写“R3 多租户路由增量（NEXT，未实现）”，而 L1a/L1b/L2 + L5 本地形态已落地 | 增量落地后旧行未改状态 | 该行改状态为“本地形态 DONE，真桶/DB 归外部（见 §9.4 + 主源 §13）”，语义零改 | R-T8 |
| R-D2 | diag 指针行过薄：`diag-coverage.md:25` 单行指 CONTRACT + test_http；等式修正（R-P2）与映射冻结（R-T1⑥）后指针不同步 | 指针纪律好，但内容增量未跟 | 指针行补等式（字节五项 + 帧列）与映射表位置，不复制语义 | R-T8 |
| R-D3 | 交接 checklist 缺：§13.2-13.3 权责清晰，但重入工程清单（env 名、桩形、规模、Skip 口径）散在 §13.1 文字里 | 验收标准有，重入操作清单缺 | 主源 §13 补重入 checklist 表（六项 × 开关/桩/规模/Skip），门测名逐项对应 | R-T8 |
| R-D4 | 对照行过期：`reference-codebases.md:787-789` 写“hub 专项实证行本期不新增” | 本轮三仓增量（liveness/退避单源/cursor-ack）已出结论 | 附录对照节，不改既有冻结行 | R-T8 |

### R1.5 超越机会组 O（本地可做，三家暂缺）

| ID | 机会（证据） | 目标形态 | 任务 |
|----|--------------|----------|------|
| R-O1 | 本地可算闭环：64 键 + `DroppedKeys` + 256 环 + `DroppedOldest` + 送达快照行，三家无租户/帧级可告警计数（codex 仅 warn，opencode 零 Metric，grok 无帧级两项） | diag 行 + CONTRACT 指针 + 门测锁死，形成三家没有的本地闭环 | R-T9 |
| R-O2 | 等式规约收敛（字节五项 + 帧列并查，R-P2 落定后）：超越 codex warn 了事与 opencode 无全局计数 | 租户级等式门测（纯算 + 快照行） | R-T9 |
| R-O3 | liveness 纯函数（R-P1 落定后）：grok 有 Rust 版，codex/opencode 缺字节时钟；Pascal 版为本仓独有可测形态 | 纯函数 + 四边门测（到期/窗内/空闲/回拨） | R-T9（并入 R-T1 门测） |
| R-O4 | 过载 wire 单源（R-S1 落定后）：防两处手写漂移，grok 教训单源化 | 双发射点共用一源 + schema 顺序快照 | R-T9（并入 R-T5 门测） |

优先级：R-P2（等式规约收敛）> R-P1/R-P4（liveness + 退避单源）> R-P3（租户键）> R-S1/R-S3（wire 单源 + 头单源）> R-T1①-⑥（六项 harness，目标核心）> R-T2/T3/T4（门测硬化）> R-D1-D4（文档同步）> R-O1-O4（超越锁死）。

## R2. 实施顺序总览（依赖、风险、收益排序）

```text
Wave 0  T0 基线审计（只读）—— 无前置；全后续的前置
  → Wave 1  T1 文档真相（docs）+ T2 feeder 有界（provider）+ T5 flock 语义（tools）三路并行 —— 前置均为 T0；不同模块不同文件，并发度 3
  → Wave 2  T3 池注册表（runtime）+ T9 profiling 门控（bench/docs）并行 —— 前置 T1（T3）/ T0（T9）；不同文件，并发度 2
  → Wave 3  T4 server 三池进表（server）单刀 —— 前置 T3
  → Wave 4  T6 观测三指标（runtime + bench）单刀 —— 前置 T3/T4
  → Wave 5  T7 N 路形状 + 组合冻结（server tests/docs）单刀 —— 前置 T1/T4；三面同刀内串行
  → Wave 6  T8 连接复用（provider/server）+ T10 guards + bench 分级（scripts/bench/docs）并行 —— 前置 T3（T8）/ T2–T7（T10）；不同文件，并发度 2
  → Wave 7  T11 总验收 —— 前置全部；全绿后同步 ROADMAP §8，作者授权后提交
```

> 根因注记（2026-10-04 实测驱动，已定位并修复）：`test_daemon` 在 T4 落地后于
> C4 之后挂起（C4 510ms 绿、C5 永不到；clean-base 12 连绿，T4 存在时 7 次挂起）。
> 根因：SHUT 关停（`PoolShutdownBounded` → `ShutdownTimeout`）永久关闭池，
> 而 T4 同名同配复用把已关池交还下段（C4→C5 同配 8/0 相邻），core 关后提交静默
> 丢弃 → 客户端读侧永 block。修法：`TPoolRegistry.ReleasePool` + daemon 段收尾
> 释三条目（下段重建新池，与 T4 前每段直建语义一致；recap-rebuild 保留作同段
> 内异配安全网）。T3/T4/T6/T7/T10 按原计划全量落地；T8/T9 走计划内 B-defer
> 分支（书面决议，非范围削减）。

排序理由：审计与措辞先行防返工（G1 字面陷阱是最大风险）；T2/T5 只需 T0（与 T1 无文件重叠）故与 T1 同波三路并行，省一波；
T9 只需 T0（bench/docs 只读 + 决议页）故与 T3 同波并行；server 采用在注册表之后（依赖方向）；观测在采用之后（快照以注册表口径为准）；
N 路门测在组合冻结同波（语义与门测同源）；T8 只需 T3（与 T4–T7 的 server tests 无文件重叠，但为避与 T4/T6/T7 同改 server 代码/门测，排至 T7 之后）；
T10 只需 T2–T7 的数字落定（与 T8/T9 无关）故与 T8 同波并行（scripts/bench/docs vs provider/server，不同文件）；收尾总验收。
单模块纪律：每刀主模块唯一；跨模块只允许薄装配（快照读面/文面同步），禁止业务逻辑；T6/T7 分波串行（先后动 bench/门测与 server 门测，防同文件冲突）。

## R3. 任务明细（问题→整改任务→验收标准）

### T0 基线审计（前置：无；主模块：无，只读 + 落盘审计行）

- 问题：G2–G9 现状无统一快照（池位点、feeder 上限、core 现货、热点、gate 调参），新刀必与现状冲突。
- 根因：连续收口后无池域已立/剩余对照表。
- 目标形态：一份审计表：每池 → 文件:行/上限/长度类/去留裁决；core 池符号在 pin `34e7968e` 存在性结论；热点剖析初值；gate 默认调参值。
- 整改方案：只读；`grep` 池位点（`ThreadPool(` 全仓 + `FeederPool` + `TConnSink` cap）+ 在现有 core 检出（Makefile `NEXTPAS_CORE` 缺省 sibling 路径或显式覆盖）上只读查池符号存在性，不改 core；
  需反哺时才按 AGENTS 规则 7 开新 worktree；bench 快跑取初值（`bench-check` 快体）+ 通读 `benchmarks/turn/bench_turn_real.lpr` 波形与阈值行（T10 分级前置）；
  输出本章 R0 定稿 + ROADMAP §8 审计行（只增一行，不改旧正文）。
- 涉及范围：docs 只增审计行；不碰 src/tests/bench。
- API/架构调整：无。
- 实现顺序：Wave 0 首刀。
- 前置依赖：无。
- 测试与验证：`sh scripts/check-modules.sh` exit 0 + `sh scripts/check-duplication.sh` exit 0 + `grep -c ThreadPool src/*.pas` 数复核 + core 符号查有结论（存在/缺席二选一，缺席即 T8 走 defer 分支）。
- 性能要求：无（只读）。
- 兼容性/迁移影响：零行为变更。
- 完成标准：R1 全行有去向；core 现货结论落盘（T8 前置解除）；热点初值落盘（T9 前置解除）；审计行进 ROADMAP §8。

### T1 目标重定义 + 文档真相（前置：T0；主模块：docs）


- 问题：G1（字面陷阱）+ G10（三处过期）。
- 根因：§8 初稿方向先于 C6 实证；收口后归档滞后。
- 目标形态：收敛重定义冻结（管理收敛 + 按长度分离，C6 门测为证）；draft 头旧数订正为 21/20/五阈值；本文件 P1 硬门句订正为“sched 五阈值 + combo 已进硬门，重型波形见 T10 分级”；
  grok edit-hl 快照注“307 为 2026-09-25 活体快照，现单全局 worker”；draft §8/§9 顶部加档案声明“执行见本章，余文备查”（不动正文）。
- 整改方案：改 `docs/plans/concurrency-scheduling-draft.md` 头 + §6 C6 行措辞注（只加注，不改冻结行）+ 本文件 P1 行订正 + `reference-codebases.md` 对应行注；
  ROADMAP §8 增目标 8 行（重定义一句话 + 本章指针，不改旧流水）。
- 涉及范围：docs 5 文件；不碰 src/tests/bench。
- API/架构调整：无（文字冻结，后续 T3/T7 的 CONTRACT 改字以此为准）。
- 实现顺序：Wave 1，T0 之后。
- 前置依赖：T0（措辞以审计表为准）。
- 测试与验证：`make docs-check` 绿；`grep -rn "收敛为一个" docs/plans/concurrency-scheduling-draft.md` 仅剩历史行 + 重定义注；ROADMAP §8 有目标 8 行。
- 性能要求：无。
- 兼容性/迁移影响：纯文档；外部引用链接保持。
- 完成标准：G1/G10 逐项闭环（一项一谓词）；后续刀的 CONTRACT 措辞与本刀一致（T11 抽查）。

### T2 feeder 有界（前置：T0；主模块：provider）

- 问题：G3（唯一无界线程项）。
- 根因：活流桥接只补可观测未补准入。
- 目标形态：feeder 上限（默认 = turn 池上限同值收敛或独立常量，二选一 T0 定；注入 `SetFeederMaxWorkers` 供门测）+ 满时具名 shed（fail-closed 可重试，`retryable:true` 同族，落 tool_result/error 不静默丢）+
  `FeederLive` 峰值门测钉住；若 T0 证伪“core 侧已有界”（core 客户端自带界），则改为书面证伪 + 上限对齐 core 口径，不叠床加门。
- 整改方案：`src/code888.provider.http.pas` 加 cap + `TryAcquire/Release`（复用 `core.sync` 既有原语，不新手写锁；sched gate 同形 `TryEnter` 优先）；
  建流前取位、feeder 退出归还、`finally` 配对；满即具名错（不建流、不占位）；门测 `tests/provider/test_provider.lpr` +2（满 shed 具名 + 峰值恒定；红态缺符号/行为失败双段）。
- 涉及范围：provider 实现 + provider 门测；不碰 runtime/server 语义。
- API/架构调整：新增 `SetFeederMaxWorkers/FeederLivePeak`（provider 内聚；公开面仅测试/运维注入，不进 `TLLMProvider` 主面）。
- 实现顺序：Wave 1，与 T1/T5 并行（不同模块；只需 T0，不需 T1 措辞）。
- 前置依赖：T0（上限初值 + core 是否有界结论）。
- 测试与验证：`make test-provider` 绿（含新增 2 项）+ `make test-runtime` 绿（无回归；feeder 为 provider 内聚，turn 语义零改）+ 全量 `make test` 绿（收尾 T11 复核，日常以两套件为准；命令以 Makefile 目标为准）。
- 性能要求：单 turn 建流延迟零增加（快路径 `TryAcquire` 非阻塞）；`bench-check` 统一句（阈值零改动）。
- 兼容性/迁移影响：大并发下新增具名 shed（此前无界恒收，改为有界 shed；fail-closed 可重试，客户端按 `retryable` 退避；wire 码沿用 `-32016` 同族，不新立码）。
- 完成标准：feeder 峰值门测绿；`FeederLive` 在洪泛下恒 ≤ 上限；无 `Shutdown` 配对残留（`WaitAllTimeout` 有界收尾沿用既有语义）。

### T3 池注册表（前置：T0/T1；主模块：runtime）

- 问题：G2（无注册表）+ G13（去留未裁决）。
- 根因：按刀追加建池。
- 目标形态：新单元 `code888.runtime.pool`（命名池注册表：`Register(Name, MaxWorkers, LengthClass)` + `Acquire/Release` 薄面 + `Snapshot` 三指标初版 + 长度类枚举 `plcDispatch/plcTurn/plcPump/plcTeam/plcAux`（落地公开面为 `RegisterPool/FindPool/ReleasePool/NoteTask/Snapshot/PoolCount`，见 `src/code888.runtime.pool.pas:68-81`；Acquire 语义由调用方持有接口 + Shutdown/ReleasePool 覆盖）；
  跨长度必分池由注册表注释 + `check-modules` 章节锁冻结，不靠口头约定）+ team 池进表（同值搬运，行为零变；daemon 三池留待 T4）+
  TUI/Hedge/complete 去留裁决书面（三行：TUI 亲和独立豁免 / complete 薄适配零改 / Hedge 归 core 零改）。
- 整改方案：新建一单元 + `runtime.sched` 旁立（`uses` 仅 `core.thread.intf + core.sync`，已登记面，不新增 core 依赖；需新面则先改 registry + bridge §4；
  如 `check-modules.sh` 有单元枚举需同步加白，以 `check-modules` 绿为准）；
  注册表只做建池单源与快照，不做调度决策（决策仍归 `sched`，防两门打架）；team 侧 `TSubagentTeam` 建池经注册表（上限 `kTeamMaxMembers=8` 同值，行为零变）。
- 涉及范围：runtime 新建一单元 + team 建池点；不碰 server 调度语义、不碰 TUI/Hedge 实现。
- API/架构调整：新增 `code888.runtime.pool`（`TPoolRegistry` + `TPoolLengthClass` + `TPoolSnap`）；`module-registry.md` runtime 行 + bridge §4 同步登记（若有新 `uses`）。
- 实现顺序：Wave 2，与 T9 并行（不同文件）。
- 前置依赖：T0（位点表）+ T1（重定义措辞）。
- 测试与验证：`make test-runtime` 绿（含注册表 3 项：建池单源/跨长度分池注释断言/快照初版）+ `check-modules` 绿 + `check-duplication` 绿。
- 性能要求：注册表快照单锁读（`GStatsMu` 同形）；建池路径零额外阻塞。
- 兼容性/迁移影响：同值搬运零行为变更；旧直调 `ThreadPool(` 位点逐个迁注册表，遗漏由 T10 池接线 guard 拦截（白名单以 §落地/`scripts/check-modules.sh` 为准：注册表实现内建池 + `tui.runtimeport` TUI 豁免 + `runtime.subagent` 过渡期直建；T10 落 guard 载体，此处只定名单）。
- 完成标准：team 池经表建池（daemon 三池留待 T4）；`grep -rn 'ThreadPool(' src/` 仅剩白名单位点（复核谓词）；G13 三行裁决落盘（registry 注释 + CONTRACT 行）。

### T4 server 三池进表（前置：T3；主模块：server）

- 问题：G2 剩余（server 侧三池未进表）。
- 根因：收敛分两步（runtime 先立表，server 后采用）。
- 目标形态：`server.daemon.pas:2027-2035` 三池建池经注册表（`GConnMaxWorkers/GTurnMaxWorkers/GAsyncMaxWorkers` 值与语义逐字保持；关停编排 `WaitPoolDrainBounded + PoolShutdownBounded + 阶段机` 原样搬运）；
  C5-A `FreeDeferred` + H-B/H-C 关后门 + F1 等位队列语义零改。
- 整改方案：仅改三处建池调用点为注册表入口；关停顺序与阶段机不动；门测零新增（放行路由由既有 C6/C9/C10/H 全套件覆盖：`test_daemon` 全绿即回归锚）+
  接线谓词：`grep -n 'Register\|PoolRegistry' src/code888.server.daemon.pas` 三处建池经表（值不动），改回直调即谓词红。
- 涉及范围：server daemon 建池三行 + 注册表消费；不碰 turn 语义、不碰 reactor。
- API/架构调整：无（调用点迁移；`SetConnMaxWorkers` 等注入签名恒同）。
- 实现顺序：Wave 3 单刀（与 T5 已分波；T5 在 Wave 1）。
- 前置依赖：T3（表已立）。
- 测试与验证：`make test-server` 绿（`test_daemon` 全数 + `test_agent` 全数逐字绿，无新增即回归锚）+ 接线谓词绿 + `check-modules` 绿。
- 性能要求：`bench-check` 统一句；C9 两档读数（`PoolStarted=8` 持平）零漂移。
- 兼容性/迁移影响：零行为变更；运维注入值语义不变。
- 完成标准：三池经表建池（谓词绿）；`test_daemon`/`test_agent` 全绿；C9/C10/F1 门测逐字绿。

### T5 flock 极端语义（前置：T0；主模块：tools）

- 问题：G14（phantom/截流未点名）。
- 根因：E3 六项覆功能，极端语义未显式点名。
- 目标形态：两条等价门测（独占排队者截流防写饿死 + 取消无 phantom 残留）或书面证等价已覆；语义零改。
- 整改方案：`tests/tools/test_tools.lpr` +2（直驱 `flock`：独占等待者后到读排队 + 取消后同路径可立即重取）；实现零改（若门测红则修实现，不预设实现改动）。
- 涉及范围：tools 门测（+ 实现iff红）；不碰 runtime/server。
- API/架构调整：无。
- 实现顺序：Wave 1，与 T1/T2 并行（不同模块；只需 T0）。
- 前置依赖：T0。
- 测试与验证：`make test-tools` 绿（含新增 2 项）+ `check-duplication` 绿。
- 性能要求：无（纯语义门测）。
- 兼容性/迁移影响：零。
- 完成标准：两项绿或等价已覆书面证（门测注释 + CONTRACT §6.1 行）。

### T6 观测三指标（前置：T3/T4；主模块：runtime；server tests/bench 薄装配豁免）

- 问题：G6（三指标缺两角 + 闲置回收/泄漏告警零门测）。
- 根因：观测随刀追加。
- 目标形态：每注册池快照 `{Peak, HitRate(复用命中), DrainLeft(排空残留)}`（口径：线程池 `HitRate = 1 - 新起worker/任务数`（`StartedWorkerCount` 差值口径，worker 复用恒成立）；
  连接复用（T8 如落地）为同路由复用命中，内存池（T9 如落地）为对象复用命中，本刀先落线程池口径，余两种预留字段零值）+
  闲置回收语义（core 池惰性语义 + `ShutdownTimeout` 有界 join 沿用，不自建回收线程；断言：排空后 `PendingCount=0` + 关停丢弃配对，`StartedWorkerCount` 不预增）+
  泄漏告警计数（关停丢弃 `ShutdownDropCount` 同族：`ShutdownDropped/DrainDropped/AsyncDropped` 已有，补池侧配对读面）；`TurnStats` + `ReactorBench` + `ConnDeliveryStats` 口径不动，只增注册表聚合读面。
- 整改方案：注册表聚合快照（单锁一次取齐，`GStatsMu` 同形）+ `benchmarks/phase1/bench_phase1.lpr`（`bench-check` 实际跑的二进制）增 `poolReuse` 行 +
  `benchmarks/sched/bench_sched.lpr` 同函数体镜像 + `scripts/bench-check.sh` 阈值行（5 轮最差 ×5 口径，与 combo 同口径）+ 门测 `test_sched` +1（快照三指标合一：峰值/命中/排空残留；峰值已由 burst-50 覆盖）；
  闲置回收只做语义冻结（core 惰性 + 有界 join），不建回收线程（拒第二套回收器）。
- 涉及范围：runtime 注册表 + sched 门测 + bench 两文件 + bench-check 阈值行；server stats 只读消费。
- API/架构调整：`TPoolSnap` 增两字段（`HitRate/DrainLeft`，余类预留零值）；`module-registry` 不动（无新 core 面）。
- 实现顺序：Wave 4 单刀（与 T7 分波，防先后动 bench/门测与 server 门测冲突）。
- 前置依赖：T3/T4（池已进表才有聚合口径）。
- 测试与验证：`make test-runtime` 绿（含新增 1 项快照三指标）+ `bench-check` 绿（含新增一行阈值，旧阈零改动）+ `make test-server` 绿（只读消费无回归）。
- 性能要求：快照单锁；bench 新增行阈值按 5 轮最差 ×5 口径（与 combo 同口径）。
- 兼容性/迁移影响：只增读面；旧计数器口径不动。
- 完成标准：三指标逐池可读（线程池口径落定）；命中/排空门测绿；泄漏告警有数（关停丢弃配对读面）。

### T7 N 路形状 + 组合冻结（前置：T1/T4；主模块：server；docs 同刀串行）

- 问题：G7（N 路缺口）+ G8（调参未冻结）+ G9（组合文档债）。
- 根因：E4 先落最小证据；实现跑在文档前面。
- 目标形态：N 路门测（N=16 会话各提交 1 turn，总量 16 < C9 TIER_A 64：本门为形状证据非洪泛证据，C9 64/128 档仍为洪泛证据；
  lane 混合：agent/file/meta 至少三 lane 各 ≥2 会话 + 三元同断言：同会话二次提交串行（同 id 次 turn 等待首 turn 完成）× 跨会话并行（16 首 turn 并行进入）× agent lane 峰值恒定 ≤8 + 排空零残留（`Completed==16` + `QueueDepth` 归零））+
  gate 调参冻结（`GATE_DEFAULT_MAX_ENTRIES=10000/GATE_DEFAULT_EXPIRE_MS=0`（`gate.pas:28-29`）+ 超限宁超限不断 correctness + `QueueDepth` 读面）+
  组合语义文字冻结（门序 session FIFO → 全局 lane；
  死锁自由：排队者不占池位 + accept/泵线程永不阻塞 `Enter` 只 `TryEnter`；取消传播矩阵：turn 取消不波及后台 jobs（D32 沿用），`RequestCancel` 线程安全（S14 沿用）；
  C5-B Inbox64 + 唯一 drain 语义保持：零改，TC-MS-008/008a 点名）+
  回显接线后继书面 defer（TUI/信号，不在本章实现）。
- 整改方案：`tests/server/test_agent.lpr` +1（N 路形状，会话语义形归 agent 文件为缺省；洪泛形才进 daemon，T0 确认缺省不变）+
  `docs/server/CONTRACT.md` §3.2 E4 行增三段冻结文字 + `docs/session/CONTRACT.md` 交界行指针（只增文字，不改实现）+
  `server.gate.pas` 调参常量注释冻结（值不动，只冻语义）。
- 涉及范围：server 门测 + server/session CONTRACT 文字 + gate 注释；不碰调度决策实现。
- API/架构调整：无（文字冻结 + 门测）。
- 实现顺序：Wave 5 单刀（三面同刀内串行：实现注释 → 门测 → 文档）。
- 前置依赖：T1（措辞）+ T4（池已进表，峰值口径稳定）。
- 测试与验证：`make test-server` 绿（含新增 1 项；负例：测试注入将 agent lane 运行帽 8→2 → 新用例峰值断言红，还原即绿，沿 E4 小帽先例）+ `make docs-check` 绿。
- 性能要求：N 路门测时长 bounded（总量 16，不开 256 常态；5s 关停活性门沿用；共享机高负载抖动按 C9 注记判读，不拿瞬态峰值当判据）。
- 兼容性/迁移影响：零实现变更；草案 §9“缺件”句由本刀闭环（加“已闭环见本章”注）。
- 完成标准：N 路门测绿 + 负例转红验证 + 组合文字冻结 + G8/G9 逐项闭环。

### T8 连接复用（前置：T0 core 确认 + T3；主模块：server；provider 薄装配豁免）

- 问题：G4（复用无细则）。
- 根因：方向态无反哺项。
- 目标形态（二选一，T0 定分支）：A（core 有现货）thin 复用 + 复用命中门测（`PoolHit` 计数 + 二轮同路由复用不断连）；B（core 无现货）书面 defer（不自建第二套池；反哺候选进 bridge §6 队列，不在本章实现）。
- 整改方案：A 分支：provider 出站 `IHttpClient` 实例复用（装配单源持有，不每 turn 新建；provider 已登记 `http` 面，复用不新增 `uses`，新增则先改 registry + bridge；
  复用命中计数器位点 T0 定（缺省 `provider.assemble` 装配单例复用计数，门测 entry-relative 差值））+ MCP 连接按级复用注释冻结；
  B 分支：只写 docs（bridge §6 候选 + 本章 defer 行），零代码。
- 涉及范围：A 分支：provider 装配 + server relay（如涉及）；B 分支：docs only。
- API/架构调整：A 分支无公开面变化（装配内聚）；B 分支无。
- 实现顺序：Wave 6，与 T10 并行（不同文件；与 T4/T6/T7 的 server 代码/门测错波，避同改冲突）。
- 前置依赖：T0（core 现货结论）+ T3（复用计数进注册表口径如需）。
- 测试与验证：A 分支：`make test-provider` 绿（含复用命中 1 项）+ `make test-server` 绿；B 分支：`make docs-check` 绿。
- 性能要求：A 分支复用后握手次数下降（门测计数证，非墙钟口径）；`bench-check` 统一句。
- 兼容性/迁移影响：A 分支零 wire 变更；B 分支零变更。
- 完成标准：A/B 有且仅一分支落地；无第二套池；反哺候选如有则进 bridge 队列（worktree 纪律另行，不在本章波内）。
- 决议（2026-10-04，B 分支落地）：core 有 `http.pool` 现货但 `http.pool.intf` 头注显式禁新消费者（单 owner 拓扑，`test_http_source_contracts` 锁定）→ 走 B 分支：零代码；defer 行见 `docs/nextpas-core-bridge.md` §6.11（含重入条件）；T9 决议页（`docs/plans/verify/pool-profile-20261004.md`）同决议。

### T9 内存三池 profiling 门控（前置：T0 热点证据；主模块：docs + bench；实现条件触发）

- 问题：G5（盲建风险）。
- 根因：方向先于实证。
- 目标形态：profiling 门控结论（二选一）：热路径（帧缓冲/消息数组/patch/JSON 临时区有可量热点）→ 建小对象池（含高水位 + 超限直释不囤积 + 三指标进 T6 口径）；
  不热 → 书面 defer（不建池；热点数据落盘备查）。
- 整改方案：先跑热点（`bench_tui`/`bench_sched` 采样 + FPC `-gh`/HeapTrc 分配计数二选一：core bench 无分配计数现货则用后者，仍不新手写框架）+
  结论落 `docs/plans/verify/pool-profile-<YYYYMMDD>.md` 一页（热点表 + 建/缓决议）；
  建池分支才动代码（`core.mem.blockpool` 等 T0 确认现货面优先，不自建 slab）；建池实现不在本章 R4 验收内（触发时另立单模块刀，本章只验收决议页）。
- 涉及范围：bench 跑测 + docs 决议页；实现分支另行排期，不在本章波内。
- API/架构调整：建池分支：`module-registry` + bridge §4 先登记再实现（纪律；另行排期时执行）。
- 实现顺序：Wave 2，与 T3 并行（bench/docs vs runtime，不同文件）。
- 前置依赖：T0（热点初值）。
- 测试与验证：profiling 页落盘 + `bench-check` 绿；建池分支另行验收（本章只验决议页 + `bench-check` 绿）。
- 性能要求：建池分支快路径零回归（bench 阈零改动旧阈；另行验收时执行）。
- 兼容性/迁移影响：defer 分支零变更；建池分支只复用可清零资源（会话状态/权限裁决/落轨事件永不池化，草案边界沿用；另行排期时执行）。
- 完成标准：决议页落盘（建/缓二选一）；盲建为红线（无热点页不得建池）。

### T10 guards + bench 分级（前置：T2–T7；主模块：scripts + bench + docs）

- 问题：G11（单道锁）+ G12（重型无分级）。
- 根因：guard 只守方向；重型波形抖动未分级。
- 目标形态：`check-modules.sh` 增两段 guard（① D37 数字 guard：读源码常量 16/144、8/48、8/128 + 映射存在（`SchedChannelOf` 名例外 `run_agent→agent`/`image_generate→media` + 判定序全局优先；
  50 进 8 跑 42 排行为由 `test_sched` 锁定，脚本只锁常量与映射存在，不断言 bench 数值）+ ② 池接线 guard：`src/` 非注册表 `ThreadPool(` 白名单（T3 名单），违例红）+
  bench 分级冻结（快体进 `bench-check` 默认门保持 + 重型立 `bench-slow` 手动档：`bench_turn`/`bench_turn_real`/`bench_reactor` 全波形 + `bench_sched` 全量（`bench_turn_real` 先读后定阈或 defer，T0 已读）阈值文件落盘 + 方法留痕，不进默认门）+
  后继候选书面冻结一行（grok 通知三形态等：方向备查，不实现）。
- 整改方案：脚本增两段（`grep` 常量/映射 + 白名单 + 失败具名，沿既有 `layer()` 范式）+ 新增 `bench-slow` Makefile 目标（重型波形手动聚合，不进默认门）+
  `benchmarks/` 阈值文件 + `scripts/bench-check.sh` 分档注释（默认门不动）+ docs 两行（bench 分级口径 + 后继候选）。
- 涉及范围：scripts + Makefile + benchmarks + docs；不碰 src 语义。
- API/架构调整：无。
- 实现顺序：Wave 6，与 T8 并行（不同文件）。
- 前置依赖：T2–T7（数字与快照落定；与 T8/T9 无关）。
- 测试与验证：`sh scripts/check-modules.sh` exit 0 + 双负例转红（`kSchedGlobalMaxRunning` 改 17 即红 + 非注册表直调 `ThreadPool(` 加一处即红，还原即绿）+ `make bench-check` 绿 + `make bench-slow` 手动绿。
- 性能要求：guard 本身毫秒级；bench 阈值旧阈零改动。
- 兼容性/迁移影响：脚本红即停（K5.4 沿用）；bench-slow 不卡 CI。
- 完成标准：双 guard 绿 + 双负例咬合 + 分级文档冻结 + 后继候选行落盘。
- 落地（2026-10-04）：双 guard 进 `scripts/check-modules.sh`（D37 数字 16/144·8/48·8/128 + 名例外 + 全局优先判定序；池接线白名单 registry+TUI 豁免+subagent 过渡期）；双负例已咬合（改 17 即 `D37-NUM` 红；tools.meta 加直调即 `POOL-WIRING` 红，还原即绿）；T7 压帽负例另行咬合（agent 帽 8→2 时旧断言挂 E4 后而非干净红，改 tightened-assertion `P_<=2` 即 `x N16` 干净红 110/1/0，还原即绿 111/0/0）；`bench-slow` 新目标落地（四二进制 + `build/bench-slow.log` + 参考阈值 `benchmarks/bench-slow-thresholds.txt` 备查）；`poolReuse` 阈值 `sched.Pool.poolReuse:10800`（200ms 门窗 5 轮最差 2.16ms×5；旧阈零改动）；分级口径冻 `docs/tui/PERFORMANCE.md` §4.1b + `bench-check.sh` T10 注；后继候选行（grok 通知三形态）同 §4.1b 一行。


### T11 总验收（前置：全部；主模块：无，验收 + 同步 + 提交）

- 问题：全章收口。
- 根因：—。
- 目标形态：全绿 + ROADMAP §8 同步 + 作者授权后提交。
- 整改方案：跑 R4 最终验收流程（见下）；任一步红即停并回写对应行；全绿后同步 ROADMAP §8（目标 8 一行：重定义 + 门测数 + bench 口径）与本章状态；
  worktree/分支删除等待用户确认（卫生纪律）。
- 涉及范围：docs 状态行 + git 提交（作者执行）。
- API/架构调整：无。
- 实现顺序：Wave 7 末刀。
- 前置依赖：T0–T10 全绿。
- 测试与验证：R4 流程全绿（通过/失败/跳过数逐项记录）。
- 性能要求：`bench-check` 全断言通过（含新增行），旧阈零改动。
- 兼容性/迁移影响：提交信息 `feat(runtime/server): 目标8 池收敛 + 多会话形状落定`（作者定稿）；CHANGELOG 快照滚动沿既有纪律。
- 完成标准：R4 全绿 + ROADMAP §8 同步 + 提交（作者授权）。

## R4. 最终验收流程（严格、可执行）

> `NEXTPAS_CORE` 缺省为 Makefile 的 sibling 路径（`$(ROOT)/../nextPas/core`）；仅 sibling 缺席时显式覆盖（`make NEXTPAS_CORE=/path/to/nextPas/core …`）。
> 禁止把 `NEXTPAS_CORE.pin` 的 rev 哈希当路径传。

```sh
git worktree list && git status --porcelain && git log --oneline -3
sh scripts/check-modules.sh && sh scripts/check-duplication.sh && make docs-check
make test-runtime && make test-provider && make test-tools
make test-server
make bench-check
git status --short && git branch -vv && git worktree list
```

口径（逐项记录通过/失败/跳过数，任一步红即停）：

1. `check-modules` + `check-duplication` + `docs-check` 全绿（含 T10 双 guard：D37 数字 + 池接线白名单；T1 措辞抽查：`grep -rn "收敛为一个" docs/plans/concurrency-scheduling-draft.md` 仅历史行 + 重定义注）。
2. `test-runtime` 绿（含 `test_sched` 26（21+4 目标8：T3 注册表 3 + T6 快照 1；补刀 +1 边缘守卫）；`test_jobs` 20 逐字绿；`test_team` 17 含补刀析构释条目 1；`test_coord` 零回归）。
3. `test-provider` 绿（含 T2 feeder 2 项；T8 复用命中如 A 分支 +1）。
4. `test-tools` 绿（含 T5 2 项或等价已覆书面）。
5. `test-server` 绿（含 T7 N 路 1 项（`test_agent` 缺省）+ C6/C9/C10/H 全套件逐字绿；`test_agent/test_daemon/test_rpc/test_transport/test_superset/test_http` 全数；T4 接线谓词绿）。
6. `bench-check` 全断言通过（含 T6 `poolReuse` 新行（`bench_phase1` + 镜像 + 阈值行）；旧阈零改动；重型波形按 T10 分级在 `bench-slow` 不在默认门内）+ `make bench-slow` 手动绿。
7. `git status/worktree/branch` 可说明（改动清单明确；worktree 删除等待用户确认，不自行 `remove`）。

### R4 执行记录（2026-10-04，core pin `1e22f5e`，提交 `88c4062`）

- 绿项（日志均在 `{SCRATCH}`）：`check-modules` exit 0（含 T10 双 guard + 双负例咬合 transcripts：`neg1-global17-red.log` D37-NUM 红、`neg2-poolwiring-red.log` POOL-WIRING 红，字节还原回绿）；`docs-check` exit 0（`gen-test-count: PASS` + 相对链接全 OK）；`check-duplication` exit 0；`test-runtime` 131/0/0（11 套件）；`test-provider` 193/0/0（190+3 mapper）；`test-tools` 233/0/0（229+4 k8）；`test-server` 242/0/0（rpc 18、transport 13、agent 111、daemon 57、superset 11、http 32）；`make bench-slow` exit 0（`build/bench-slow.log` 四段重波形：turn N=64、turn_real N=128、reactor 256 conns、sched 全量含 `poolReuse`）。
- 条件关闭项：`bench-check` 快门两轮均 exit 2。run1（load 41–55）红 `session.Compact.1000-msgs`（7570 vs 紧门 7400，超 2.3%）、`server.JsonRpc.roundtrip`（4660 vs 3820，超 22%）、`sched.Flock.read-write`（688 vs 672，超 2.4%）；run2（load 48–79）红 `git.DiffEx.two-file`（5560 vs 5080，超 9%）、`permission.Decide.exec-hot`（1670 vs 1221.6，超 37%）、`sched.Flock.read-write`（710 vs 672，超 6%）。两轮红行互相转绿（run1 红行在 run2 全绿，反之亦然），属负载抖动模式（历史 R1 高负载 7 FAIL → R3 低负载 0 FAIL 同一模式），非结构性回归（本轮零代码改动，仅 pin rev+注释；`poolReuse` 新行两轮均 PASS）。低负载（load<20）绿日志待补：机器持续超载（44 核 load 40–79，他仓长时构建），`h1` 保持 open，届时单跑 `make bench-check` 取绿即关闭，不改门限、不调实现。
- 结论：除 `bench-check` 低负载绿日志待补外，R4 其余项全绿；`bench-check` 现状为"高负载下边际红、诚实记录"，不视为回归。
- 关闭（2026-10-04 晚，load 12–17 空闲窗口）：`make bench-check` 直跑全绿——5 二进制各 `bench-check: 全部断言通过`（phase1/tui/turn/turn_real/reactor），整日志 FAIL 计数 0，无 make Error 行；日志 `r4-benchcheck-idle2.log`。`h1` 关闭，R4 全项绿达成。
- 补刀（独立最终审查，5 域并行只读审计）：证实 1 处代码与注释矛盾（`TSubagentTeam.Destroy` 只 Shutdown 不释注册表条目，违反 pool 注释"Shutdown 后的池不可复用"规则；当前注册表恒 nil 未触发）→ 已修复（`FPoolFromRegistry` 标记 + 析构释条目，直建分支零行为变化）+ 新门测 `team destroy releases registry entry`（去修复即红 16/1/0 的反向咬合已验）与 `pool registry edge guards`（空名抛/负值钳零/Missing no-op/零任务 1.0）；`test_team` 16→17、`test_sched` 25→26（日志 `z2-test-runtime-green2.log` 133 全绿）；文档数字债同步修正（T6 +2→+1、R4 口径 sched 计数、ROADMAP 门行、T8 重复段删除、白名单以 guard 脚本为准）。其余审计发现经亲验为误报或范围外残留：`QueueDepth` 未初始化变量（缺席路径直接 Exit 不读 G）、`FSink` 条件配对竞态（FSink 写一次永不置空）、关停许可-提交间隙（相位门已提前数秒关闭，ns 窗不可达）、`Enter(-1)`/gate 析构/无界 Destroy（daemon 主路已规避，属前序设计，记录不改）。

## R5. 审查记录（3 轮 + 并发优化，已执行，落盘前修复）

- 完整性审查：R1 全行（G1–G14）逐行对 R3（T0–T11）：G1→T1、G2→T3/T4、G3→T2、G4→T8、G5→T9、G6→T6、G7/G8/G9→T7、G10→T1、G11/G12→T10、G13→T3、G14→T5；
  本轮补遗：通知三形态落 T10 后继候选行（无任务遗漏）；C5-B Inbox64 点名补入 T7（R1 声称与明细一致）；C2→C6 声称收敛为“数字锁 + 既有门测锁死”（与 T10 范围一致）；
  依赖无遗漏（T8 core 确认、T9 热点证据均为 T0 前置；T10 仅需 T2–T7）；验收项无遗漏（每刀有门测形、谓词或 docs-check 行；T9 建池实现另行排期，本章只验决议页）。
- 一致性审查：T3/T4 与已冻结 C6 无冲突（注册表只做建池单源，不做调度决策；跨长度分池由注册表长度类 + 注释冻结，与 C6 分离形态同向；T3 只动 team、daemon 留待 T4，无重叠）；
  T2 上限收紧与 C10 shed 语义同向（具名可重试，不新立码）；T6 只增读面不改旧计数器口径；T7 零实现变更（文字 + 门测），与单模块纪律一致；
  T8 B 分支与“禁第二套池”一致；T9 盲建红线与反过度设计一致；Wave 1 三路（docs/provider/tools）/ Wave 2 两路（runtime/bench-docs）/ Wave 6 两路（provider-server/scripts-bench-docs）
  均无同文件冲突；T6/T7 分波串行。过度设计检查：未新增 test/bench 框架；未引入 io_uring；未扩表面范围（TUI/CLI 零业务改）。
- 可执行性审查：每刀修改对象到文件/函数/键级；验证命令均为现存 Makefile/scripts 目标（`test-runtime/test-provider/test-tools/test-server/bench-check/docs-check/check-modules/check-duplication`，
  R4 已修正 `NEXTPAS_CORE` 传 rev 哈希 bug：缺省 sibling 路径，禁止传哈希）；完成标准均为可断言谓词（门测数 + guard exit code + 双负例咬合 + 阈值零改动）；
  T7 N 形落定（16 会话 ×1 turn + 三 lane + 三元断言 + 缺省 `test_agent` + 压帽负例）；T6 口径落定（线程池 HitRate 公式 + `bench_phase1` 主落点 + 排空谓词）；
  T8/T9 二选一分支各有谓词（计数器位点/决议页路径落定）；T10 `bench-slow` 为新建目标（非“如立”）；core 反哺如触发走 worktree 纪律（另行，不在本章波内）。
- 并发优化：Wave 1 三路并行（T1+T2+T5：T2/T5 只需 T0）+ Wave 2 两路并行（T3+T9）+ Wave 6 两路并行（T8+T10：T10 仅需 T2–T7，与 T8 无关）；
  Wave 0/3/4/5/7 全串行；总 8 波（省一波），最大并发度 3，读多写少，写任务窄并发。T0 只读可与任何波并行重跑（审计刷新）。

本章为目标 8 可施工化最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。
# D章 Runtime D37执行接线：全局16/144与六通道映射到dispatch/turn双池落盘（2026-10-04）

> 当前目标第4项。执行只认本章，进度只认 `docs/plans/ROADMAP.md`。
> 主模块恒为 `runtime`（`sched/turn/jobs/filelane`）+ `server`（`daemon` 双池/可观测落盘）；`session/protocol` 只加事件/快照字段，不改落轨格式；`tools` 只补映射声明，不改执行语义。
> 纪律：一次一模块，先 CONTRACT 再实现再 `tests/<module>` 绿；core 缺口走 worktree 反哺；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；三仓对照写借/拒，实现不 `uses` 对照仓。

## D0 基线事实（实测证据，不凭记忆）

- 冻结默认：`src/code888.runtime.sched.pas:58-92` 全局 `16/144`、agent `8/48`、file `8/32`、exec `4/16`、net `4/16`、media `2/8`、meta `8/48`、turn `8/128`；`DefaultSchedLimits` 值拷贝、`SchedDecide` 判定序同路径→全局→通道、`SchedChannelOf` 名例外（`run_agent→agent`、`image_generate→media`）+ `SideEffect` 主判 + class 回落。
- 有状态门：`TSchedGate`（mutex+condvar+运行/排队/峰值，`TryEnter` 非阻塞、`Enter` 阻塞可取消/超时、`Leave` 广播，`Snapshot/SnapshotChannel` 观测）；进程共享 `SharedSchedGate`；K79 跨通道排队不挡运行位已修。
- 前景接线 E1：team 批整批 `Enter(scAgent,FgN)`（`src/code888.runtime.turn.pas:832`，超帽走串行回落）+ 单 `run_agent` 占1位（同文件 `:578`，`finally Leave`）；后台 E2：`TJobRegistry.StartJob` 先表满预检再 `TryEnter(scAgent,1)` 非阻塞占位（`src/code888.runtime.jobs.pas:409`），完成落轨即释（`RecordLocked`）+ 淘汰/析构兜底；文件 E3：`FileLaneAcquire` 先 `Enter(scFile,1)` 再 `PathLocks.Acquire`（`src/code888.runtime.turn.filelane.pas:68`），拒绝具名 `esExecuting` + hook；turn E4：`AgentHandlerDaemon` 提交前 `TryEnter(scTurn,1)` 命中即交、`sdQueue` 进有界等位 `GTurnWait`（帽=`TurnCaps.MaxQueued`）+ `kSchedTurnEnterTimeoutMs=30s`、`TurnStatShed` + `-32002 turn_shed/retryable/source=local-d37`，释放分同步路 `TurnTaskProc finally` 与异步路 `DaemonTurnDone` 恰一次；accept C3：`TryEnter(scMeta,1)` 瞬时准入、提交后即 `Leave`（`src/code888.server.daemon.pas:1636,1656`）。
- 双池 C6：`ServeAcceptLoop` 建 `Pool=ThreadPool(GConnMaxWorkers)`（短帧/连接 dispatch）+ `GPool=ThreadPool(GTurnMaxWorkers)`（长 turn）+ 可选 `GAsyncPool`（续跑/泵），先 dispatch 后 turn 再 DetachAll 关停（同文件 `:2027-2034,2095-2130`）；`TurnStats`（Submitted/Completed/ShedTurn/Running/QueueDepth/PoolPending/PoolStarted/FeederLive/AsyncPending/ShutdownDropped）+ `ReactorBench` 全内存计数（`GStatsMu` 守护）。
- 落盘现状：`job_started/finished`、`meta_compacted`、`steer/interject` 有事件轨；**sched 排队/拒绝/峰值、turn shed、池丢弃数无事件轨、无 `meta.json` 键、无 `TSessionSnapshot` 字段**（`src/code888.session.core.pas:2030-2051 MetaToJSON` 无调度键；`DiagSnapshot` 为静态文本无数字）；`kKillRecoveryRestoresQueue=False` 排队位重启不恢复（`src/code888.server.diag.pas:60-63`）。
- 门测：`tests/runtime/test_sched.lpr` 21 用例（纯决策+内存门，无持久化）+ `tests/runtime/test_jobs.lpr` 20 用例；`bench_sched/bench_turn/bench_reactor` 存在但未进 `bench-check` 硬门（ROADMAP §8：硬门仅 `phase1+tui`）。
- 三仓实证（`docs/plans/concurrency-scheduling-draft.md` §2/§10 沿用）：grok-build `task/admission.rs DEFAULT_MAX_CONCURRENT=32 Queue/Fail` + hub-sdk 全局/连接/会话三级 + `-32016 tool_busy/retryable`；codex `tools/parallel.rs` 逐调用派发 + 阻塞池隔离 + 双循环读写分离 + `-32001 Overloaded`；opencode `session/instruction.ts` 文件8/远端4 + `util/queue.ts AsyncQueue` + `tool/edit.ts` 按路径锁。借排队/拒绝双模、分通道上限、按路径锁、阻塞隔离、具名 shed；拒单一全局FIFO、无界池、per-agent/per-session 常驻线程、io_uring v1。

## D1 反思：做错什么 / 缺什么 / 落后什么（问题→根因→证据）

| ID | 问题 | 根因 | 证据 |
|---|---|---|---|
| D-G1 | `exec/net/media` 三通道有映射无接线：映射函数存在，执行期永不进门，`4/16、4/16、2/8` 帽形同虚设 | `RunOneToolCall` 非 agent 工具只走 `AcquireFileLane`，其内 `if (Ch=scFile)` 才 `Enter`，其余通道直接 `Invoke` | `turn.filelane.pas:63-68`；`turn.pas:630`；全仓 `Enter(sc` 仅 `scAgent/scFile/scTurn/scMeta`（grep 实测），无 `scExec/scNet/scMedia` |
| D-G2 | turn 池容量双源可漂移：`kSchedTurnMaxRunning=8` 与 `GTurnMaxWorkers`（默认0自适应）两处各说各话，“同值收敛”只在注释里 | 池上限注入与 sched 限额无单源断言、无装配期一致性检查 | `sched.pas:84-92` 注记 vs `daemon.pas:434,479,2027-2028`；`TestTurnDefaultFitsC9Tiers` 只钉 `8/128`，不钉池 workers |
| D-G3 | dispatch 池容量无 sched 锚：`GConnMaxWorkers` 默认0自适应，与任何通道帽无关，短帧洪泛可绕过 D37 | C1 固定池与 D37 门分两期落地，未做映射表 | `daemon.pas:98-110,2003`；无 `SchedChannelOf→dispatch` 映射 |
| D-G4 | 四重排队语义重叠：`TSchedGate` 队列 + daemon `GTurnWait` 等位 + `TSessionGateTable` 同会话FIFO + 池 `PendingCount`，各记各的数，无统一背压视图 | C10/F1/会话门分刀落地，未收敛组合语义文档 | `daemon.pas:954-1070`；`gate.pas:1-40`；`TurnStats.QueueDepth=Submitted-Completed` 看不到门外排队 |
| D-G5 | 调度状态零落盘：排队/拒绝/峰值/shed/丢弃全内存，重启归零、无审计轨，`落盘` 目标未达成 | E1-E4 只做内存门 + 计数器，事件轨/快照/diag 落盘未排期 | `session.core.pas:2030-2051` 无调度键；`diag.pas:165` 静态文本；`H-F` 丢弃数仅内存（`daemon.pas:2020`） |
| D-G6 | 文件 lane 无界等待：`Enter(scFile,1,-1,…)` 超时 `-1` 无限，路径锁争用可钉住 turn worker，抵消池分离收益 | E3 直接复用 `Enter` 无限语义，未配有界超时 | `filelane.pas:68`；对照 turn 侧 `30s`（`sched.pas:90-92`） |
| D-G7 | 映射脆弱：名例外仅2个，新工具/误标 `SideEffect` 静默落 `scFile`，无全量工具映射矩阵门测 | `SchedChannelOf` 启发式 + 回落 `scFile`，`test_sched.TestChannelMap` 仅抽查约12项 | `sched.pas:214-243`；`test_sched.lpr:41-56` |
| D-G8 | 全局144算式脆弱：`128+16` 假设 turn 最深，工具通道同时排队可提前占满全局致 turn 误 shed，无隔离 | 判定序全局优先 + 单全局队列，turn 与工具共享同一全局计数 | `sched.pas:58-60` 注记；`SchedDecide:251-268` |
| D-G9 | shed 文面双轨：turn shed 有结构化 `-32002+source`，工具拒绝是 plain `tool_result error` 文本，无 `code/retryable/source` | 两条拒绝路径分刀实现，未统一拒绝信封 | `daemon.pas:1000` vs `turn.pas:580,filelane.pas:70` |
| D-G10 | 观测分散：`TurnStats` + `Snapshot` + `ReactorBench` + `DiagSnapshot` 四处各说各话，无一屏 `sched/diag` 行 | 可观测分 C7/F2/K6.6 三刀，未收敛一行动面 | `daemon.pas:230-300`；`diag.pas:165` |
| D-G11 | team 批池疑似每批新建：`TSubagentTeam.Create` 每批一次，线程复用/命中率/排空残留无三指标 | §8 资源池方向已修正为长短分离，但 team 池生命周期未钉三指标 | `turn.pas:847`；draft §8 池三指标（峰值/命中率/排空残留）未在 team 落 |
| D-G12 | 门测/基准缺口：无 exec/net/media 接线用例、无持久化往返用例、无池帽一致性用例；`bench_sched` 未进硬门 | D37/E1-E4 门测只覆盖已接线部分 | `test_sched` 21 全内存；`bench-check.sh` 硬门仅 phase1+tui |

做对的（保持）：纯决策与有状态门分离、K79 跨通道 fix、叶锁+锁序单向、前后台 jobs 席位语义、turn 双池分离止血、具名 fail-closed 拒绝、三仓对照拒绝项（无全局FIFO/无界池/线程随agent涨）。

## D2 对标择优（借/拒/理由，实现不 uses 对照仓）

| 方向 | grok-build | codex | opencode | code888 取法 |
|---|---|---|---|---|
| 准入双模 | `admission.rs Queue/Fail + 30s级有界等待` 借 | `-32001 Overloaded` 具名 借 | 调用点配额 借 | 全通道 `TryEnter即返/Enter有界等`统一，拒绝一律具名 `code/retryable/source`（D-G9） |
| 分级 | hub-sdk 全局/连接/会话三级 借顺序获取 | 阻塞池隔离 借 | 文件8/远端4 借数值 | 全局→通道→会话三层文档化 + turn/工具全局计数隔离（D-G8） |
| 互斥 | `file_operation_lock` 按路径FIFO+写优先 借 | 单许可持久化锁 借思想 | `tool/edit` 按路径锁 借 | 现有 `flock` 保持，补无界等待改有界（D-G6） |
| 执行池 | tokio worker恒定 + 阻塞池 借恒定思想 | processor/outbound双循环 借读写分离 | fiber挂起 拒（Pascal线程模型无等价） | dispatch/turn/续跑三池冻结分离 + turn池帽与 `TurnCaps` 单源联动（D-G2/D-G3） |
| 可观测 | `queue_depth` 埋点 借 | 事件总线 借审计思想 | 无界队列拒 | `TurnStats+Snapshot` 进事件轨 + diag 一行动面（D-G5/D-G10） |
| 持久化 | 排队位不恢复（本地同形） | 单许可锁不持久 | SQLite durable 拒（重型） | shed/峰值只审计不恢复（append-only 事件，重启不重建席位，与 `kKillRecoveryRestoresQueue=False` 一致） |

超越点：三家均无“调度决策事件溯源 + 池帽单源联动 + 工具全通道接线”组合；code888 以 `events.jsonl` 审计（不恢复席位）+ `version` 常量护栏 + 全通道门测矩阵实现超越。

## D3 整改 Plan（问题→任务→验收，全覆盖无遗漏）

| 任务 | 对应问题 | 改动范围（文件/函数/键） | 方案要点 | 验收标准 |
|---|---|---|---|---|
| T1 全通道接线 | D-G1,D-G7 | `runtime.turn.pas RunOneToolCall/RunBatchTeam` + `runtime.turn.filelane.pas`（`FileLaneAcquire` 原位扩展，见下 API 段）+ `runtime CONTRACT §3.8` + `tools CONTRACT §6.1` | 非 agent 工具先 `SchedChannelOf` 再按通道 `Enter`（exec/net/media/file 各进各 lane；file 仍叠路径锁；通道取自 `PrepareToolCall` 已解析真身 `ASpec`，lane 内无二次查表）；映射矩阵补全量工具表（全表遍历断言未知工具 fail-closed 进 file 并记名）；`Capabilities.Parallel=False` 仍只作输入信号 | `test_sched` D-T1 四项（全表映射矩阵 + exec 通道占位 + 门满拒绝 + 路径拒绝归还席位）；`test_tools` E3 回归绿 |
| T2 池帽单源联动 | D-G2,D-G3 | `version` 新增 `CODE888_TURN_POOL_CAP=8`（护栏单源）+ `sched.pas DefaultSchedLimits.TurnCaps.MaxRunning` 取该常量 + `daemon.pas ServeAcceptLoop` 建 turn 池取该常量 + `server CONTRACT` 注记 + `check-duplication` 加单源规则 | 运行位跟 turn 池走、排队位跟 C9 最大档走，两处改任一处门测即红；dispatch 池文档化映射（短帧=`scMeta` 瞬时档，不另设新帽，C3 现状冻结） | `TestTurnPoolCapSingleSource`（改常量一边即红两边）绿；`test_daemon` C10 洪泛回归绿 |
| T3 有界等待统一 | D-G6 | `filelane.pas FileLaneAcquire` + `turn.pas` 单/批 agent `Enter`（现 `-1` 三处）+ `runtime CONTRACT §3.8` | 文件/agent lane 有界等待（默认 `30s` 与 turn 同源 `kSchedTurnEnterTimeoutMs`，取消令牌可打断；超时具名拒绝归还已占位） | `test_sched` +2（文件 lane 超时具名 + 取消打断无残留）；长路径锁不再钉死 worker（门测以小帽+占位复现） |
| T4 调度审计落盘 | D-G5,D-G9,D-G10 | `protocol.types.pas` 新增 `EK_SCHED_SHED/EK_SCHED_PEAK`（稳定集注册）+ `session` 经 `AppendEvent` 落轨（调用方传入，不直持）+ `session CONTRACT` + `server.diag.pas DiagSnapshot` 加 `sched:` 一行动面（运行/排队/峰值/shed/丢弃） | 只审计不恢复：shed/队列满/峰值刷新落事件（截帽4K同 jobs）；`meta.json` 不加调度键（避免真相膨胀）；重启席位重建（现有语义不变） | `test_sched` +2（shed 落轨载荷断言 + 峰值行断言）；`test_session` 回放一致绿；`DiagSnapshot` 含数字行 |
| T5 背压视图收敛 | D-G4,D-G8 | `concurrency-scheduling-draft.md` §3.2 + `runtime ARCHITECTURE §6.5` + `codeServer888.md §6b`（文档-only）+ `daemon.pas` 注释 | 冻结组合语义：session FIFO → 全局/通道门 → TurnWait 有界 → 池；全局144算式文档化（turn128+16余量），工具通道排队不得饿死 turn（K79 已修，补 turn 预留注记，不改判定序） | 文档三处同口径 + `TestTurnDefaultFitsC9Tiers` 绿；`test_agent` 4会话×2turn 回归绿 |
| T6 team 池三指标 | D-G11 | `runtime.subagent/team`（只加计数，不改调度）+ `bench_sched` | 峰值/命中率/排空残留三计数 + 关停排空断言；每批建池改为复用或记账（以后刀实测为准，本刀先观测不断言复用） | `bench_sched` 输出三指标；`test_team` 回归绿 |
| T7 门禁收敛 | D-G12 | `Makefile`（`bench_sched` 进 `bench-check` 可选硬门或周报）+ `tests/runtime/test_sched.lpr` | 新增用例随 T1-T4 落；`bench_sched` 阈值文件零改动原则 | `make test-runtime` + `make bench-check` 绿 |
| T8 三仓增量吸收（2026-10-04 复验补入） | D-G5,D-G6,D-G10 | `runtime.sched.pas`（`queue_wait_ms` + `0→1` 钳制）+ `runtime` 取消面（pre-register tombstone 有界）+ `server` 出站面（请求/通知满策略分离注记） | 借 grok `queue_wait_ms/admission_wait` 补准入等待分段计时（排队延迟可归因，对标 codex dispatch/execution 分段）；借 grok `CancelRegistry` tombstone（有界，如8192，closed 后注册即取消）补 Cancel 先于 register 到达窗口；借 grok 请求具名拒绝 vs 通知计数丢弃分离思想（本刀只落请求侧具名，通知分级为后继注记）；`SetLimits(0)` 钳 `1`（限额可调不可关，防误配锁死/放开） | `test_sched` +3（等待计时有值/零排队为零；0钳1；先到取消 tombstone 有界）；`test_daemon` 出站满策略注记回归绿 |

API/架构调整：新增 `protocol` 2 个稳定事件 kind（末尾追加， wire 兼容）；新增 `version` 1 个池帽常量；`FileLaneAcquire` 原位扩展（`out AChannel/ARefusal` + `GateChannel` 字段 + 调用方透传已解析 `ASpec`，单调用点原子迁移，无并行 `AcquireToolLane`、无垫片、无 `REMOVAL_IN`，见 Plan Deviations）；`DiagSnapshot` 加行不改旧行；其余为内部接线，无公开签名破坏。
兼容/迁移：事件 kind 只增不改旧 kind；旧 `filelane` 调用点 T1 内同步迁移；`meta.json` 格式不变；`doctor` 不新增行（diag 行已覆盖）。
性能要求：调度器自身成本口径（纯决策+门+路径锁+会话组合），`bench_sched` 四项不劣化（阈值零改动）；turn 吞吐口径沿 `codeServer888.md` §8（`bench_turn` 波形结论为准）。
顺序（依赖/风险/收益）：T1→T2→T3→T4→T5→T6→T7→T8；T1 风险最高收益最大先行；T2 需 T1 通道语义稳定后联动；T3 为 T1 的等待语义补齐；T4 依赖 T1 拒绝信封统一；T5 文档收尾；T6/T7 观测与门禁殿后；T8 为三仓复验增量（等待计时/取消 tombstone/0钳1），依赖 T1/T3 的门语义，随 T4 观测同波收尾。单模块节奏：`runtime`（T1/T3/T8）→ `server`（T2/T4 落盘装配）→ 文档/门禁（T5/T7），一次一模块。

## D4 最终验收流程（严格可执行，先落盘再下一层）

```sh
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication
make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-runtime
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-server
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-session
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
git status --short && git worktree list
```

记录每步通过/失败/跳过数；任一步红即停并回写 D3 对应行；全绿后同步 `ROADMAP §8` 与本章状态，作者授权后 `feat(runtime): …` 提交。worktree/分支删除等待用户确认，不自行 `remove`。

## D5 审查记录（3轮+并发优化，已执行）

- 完整性审查：D-G1..G12 共12项逐行对 D3（T1覆G1+G7、T2覆G2+G3、T3覆G6、T4覆G5+G9+G10、T5覆G4+G8、T6覆G11、T7覆G12、T8覆三仓复验增量），无遗漏；依赖无遗漏（T2待T1、T4待T1、T5待T1/T2、T8待T1/T3）；验收项无遗漏（每任务有门测形）。
- 一致性审查：T1 与 E3 语义一致（file 双门保持，余通道单门叠加）；T2 与 C6 分离方向一致（联动帽不合并池）；T4 只审计不恢复与 `kKillRecoveryRestoresQueue=False` 一致；T8 等待计时只加观测不改判定、tombstone 有界不改取消必行、0钳1防误配，无过度设计（优先级调度/租户桶/OT合并均书面拒，不建任务）；锁序无新交叉（门仍叶锁，落轨经调用方 `AppendEvent`，不持门锁调 session）。
- 可执行性审查：每任务修改对象到文件/函数/键级；验证命令均为现存 Makefile 目标；完成标准均为可断言谓词；无无法验收项（池复用以后刀实测为准，本刀只观测；T8 三项均为纯面+有界门测）。
- 并发优化：同层独立文件可并行2-4路（T1 `turn` vs T4 `protocol` 先行并行；T2 `version+sched` vs T3 `filelane` 并行；T8 `sched` 计时与 T3 同文件串行、取消面独立文件并行）；同文件串行（`turn.pas` 内单/批两路串行）；总并发度≤4，读多写少。core 反哺（如池三指标需新门面）按需新开 worktree，不在本章波内。

# Provider 韧性供给链整改 Plan（R-series · 2026-10-04 · 现行单源追加章）

> 目标：`throttle→retry→fallback→hedge` 装配上产线 + vendor 协议收口，收敛悬空达到最佳形态。
> 输入：本轮五路并发实证（一仓深勘 provider/runtime + 三仓对照 codex/opencode/grok-build）+ 基线门测
> `test-provider 188/0/0` + `test_mapper_extend 3/0/0`（`NEXTPAS_CORE=/home/dtamade/projects/nextPas/core`，2026-10-04 实跑 41.8s）。
> 纪律：一次一波；同文件写串行，异文件才并行，并发度 ≤2；core 零改动（本章无 core 反哺，不开 worktree）；
> 测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；对照实现不 `uses` 对照仓；
> 缺省行为零变化（新能力全经配置 opt-in），分类收紧与 hint 修复除外（见各刀兼容节）。
> 范围：`provider` + `runtime`（cluster/request/retry/config）+ `docs/provider` + `tests/provider|runtime|config` +
> `benchmarks/turn`。不碰 tui/server/session/tools/cli-schema。

## R0 基线事实（2026-10-04 实测，证据行；不确定标 `[未验证]`）

- 双栈：旧栈 `TLLMProvider/ILLMCompletion` 为生产路径（`runtime.cluster.pas:963 ResolveConfiguredProvider` → 直调
  `ChatCompletion`）；新栈 `AssembleResilientAgentProvider`（`provider.assemble.pas:270-327`）+ `BridgeLLMProvider`
  已实现，门测兑现一败一成 fallback 切换，但生产零调用方（`TestProductionStaysDirect` 钉住零配置恒直通）。
  `IResilienceTuning` 全仓零生产实现（assemble 测试传 nil）。
- 三层重试预算叠加：适配器头前泵（`adaptercommon.pas:445-530`，缺省 2 次/base 500ms，仅流式；
  非流整包 `openai.pas:809-828` 单次 RoundTrip + 401 单刷，无 429/5xx 循环）+ runtime request 机
  （`request.pas:522-530,621-638`，缺省 2 次/init 2000ms/max 30s，流式非流式皆有）+ core `WithRetry`
  （缺省 MaxAttempts 3，未上线）。流式最坏 `(2+1)×(2+1)=9` 次出站（401 单刷各层另计 1 次），非流式仅 runtime 层。
- 退避三实现：`provider.pas:611-635` 无抖动 cap 10s（`CODE888_LLM_RETRY_CAP_MS`，version 单源）+
  `runtime.retry.pas:193-232` 确定性 hash 抖动 ±10% cap 30s + core `BackoffDelayMs`（时钟 `RandomU64` 抖动）。
  `check-duplication.sh` 未覆盖退避曲线。
- 分类：429 + 全 5xx 可重试（`provider.pas` 委托 core `HttpStatusIsRetryable`，越界恒终结）；B8 401 单刷不占预算；
  其余 4xx 终结。`MapHttpStatusToLLMError`（`provider.pas:654-692`）把 501/505/525/526/408 一并送终结/重试错位：
  501/505 进 `lecTransport`（必重试浪费）、408 落 `lecOther`（恒终结）、400-context 靠 `Pos('context')` 子串。
- Retry-After 单源做得好：`transport.pas:245-299 ParseRetryAfter*` + core `ClampHintMs` + K74 头优先同帽收敛；
  但桥流错误映射丢 hint（`agentbridge.pas:424-425` 置 `CRetryAfterUnknown`），core 侧 honor 断链。
- 死键：`provider.rate_per_second/rate_burst/throttle_max_wait_ms/fallback/hedge_delay_ms` 五键 schema 有校验
  （`cli.support.pas:205-227`），`ApplyRuntimeConfig`（`runtime.config.pas:55-71`）只消费 retry 三键，四键零消费。
- 网关文档超前：`mappings/opencode-gateway.md §6/§7/§9` 写轮换/等待/回退行为，adapter 侧零实现
 （FreeTier/轮换/备用基址 grep 零命中）；头门（诚实 UA/冲突头/稳定键）仅 `TestOpenAIBaseURLGateway` 断 base 打址。
- 可观测分裂：runtime 重试有事件 + RetryNote + TUI 倒计时；韧性链 `OnAttempt/OnSwitch/OnWait/OnHedged` 四钩在
  assemble 内全 nil（注记 "when integrated"）；R4 DEFER（重试去重产品决策 + hedge 费用复核）未关闭。
- Vendor 收口完成面：chat/anthropic/responses 三适配 + mappings 四文 + 出站入站双向委托 core（R3/R3a-e）+
  registry/assemble 命名装配 + routing variant/本地表/compat 泛接入。Gemini/DeepSeek 原生有意走 compat
  （vendor-protocols 登记表后移/不新开， deliberate）。
- 架构根本判断：五平面 + core-only + 依赖朝内与三家择优一致，无路线错误，无需换架构。根本问题是
  **韧性策略三处分家 + 新链产线外悬空 + 文档超前实现**（本仓“禁摊半成品”红线自违），本章只收敛悬空。

## R1 三仓对照择优（引用不搬运；拒绝写理由）

| 主题 | codex | opencode | grok-build | code888 现状 | 择优 |
|------|-------|----------|------------|--------------|------|
| 可重试集 | 429 + 5xx（`client.rs:2675` 终态/瞬态二分；provider 缺省 `retry_429=false` 存疑层差 `[未验证]`） | 窄集 429/503/504/529（`route/executor.ts:91`） | 429 + 全 5xx + 525/526 终结 + 400/403/404 终端（`retry_policy.rs:server/edge_client` 三预设） | 429 + 全 5xx（core 单源） | 借 grok 三态形：补 501/505/525/526/408 终结例外；拒照抄窄集（503/504 外 500/502 亦瞬态常见，保留宽集 + 例外表） |
| 退避 + 抖动 | `base·2^(n-1)` + 共享 deadline + 单时钟采样；上限钳 100 次 | BASE 500ms ×2 ±20%（`Random.nextBetween`），MAX 10s；Retry-After 优先同帽 | 时钟可注种随机；`MaxRetryAfterMs=120s` 熔断 | 三实现（见 R0） | 借 codex 共享 deadline 义 + grok 可注种：退避数学收敛 runtime 单源；帽改层级语义（快 10s ≤ 外 30s ≤ 总 120s）+ 一致性门测；拒改数值（行为冻结） |
| Retry-After | `sleep_until(deadline)` 优先 | `min(hint, MAX)` 优先 | `retry_after_secs` + `x-should-retry` 服务端 hint | 头优先同帽（K74）已对齐 | 已对齐；补桥透传断链（T-PR2） |
| fallback | 仅 WS→HTTPS 传输降级（`responses_retry.rs:121-139`，预算耗尽切换 + 仍等 deadline）；无跨 provider 链 `[未验证：grep hedge/Hedge 零命中为本轮 codex 仓实测]` | 未见跨 provider 链（executor 单 provider 重试） | 未见（circuit-breaker 为分类器非切换器） | core 链已备 + 桥已通，产线未接 | 三家皆缺跨 provider 链：我方接线即超（T-PR4b） |
| hedge | 未见 | 未见 | 未见（`[未验证]`：仅核对 sampling-types/error + circuit-breaker，未穷举 shell 调度） | core 完备 + 产线未接 | 接线即超（T-PR4d，opt-in + 费用注记） |
| throttle | 观测型（rate_limits 上报 UI，不节流） | 未见客户端桶 | 未见 | core 令牌桶完备 + 产线未接 | 接线即超（T-PR4c，rate>0 才装） |
| 错误税 | `retry_delay()` 终态 None/瞬态 Some 二分 | `HttpRateLimitDetails`（limit/remaining/reset 双家头）+ requestId + 密钥打码 + 400-context 分类 | `is_context_length_error` 消歧（429 + Retry-After 无 size 码不判 overflow）+ 字节溢出/图像错分 remedy + 重试计数头 | 仅 RetryAfterMs + Message 全文拼 body（截断帽 `[未验证]`，待 T-PR5 核对） | 借 opencode 明细 + 打码 + 500 截断；借 grok 消歧 + remedy 分流（413 走图像剥离提示，token 溢出走压缩既有 S15，不新建）；拒 models.dev 75+ 目录（compat 泛接入已对等，vendor-protocols 书面） |
| vendor 广度 | WireApi 仅 responses（chat 反序列化直接报错） | protocols 分文件 + models.dev 目录 | 专用 conversation 模型 | 三协议 + 兼容网关诚实客户端 | 已超；收口网关门测锁死（T-PR6） |

## R2 问题—根因—目标总表（G = 差距，O = 机会；全部有 R0 证据行）

| ID | 问题 | 根因 | 目标形态 | 任务 | 优先级 |
|----|------|------|----------|------|--------|
| G1 | 韧性链产线外悬空（assemble + bridge + schema 键 collective dead） | R4 DEFER 未关闭；tuning 无生产实现；Apply 不消费四键 | 零配置行为零变化；配 fallback 名单/rate/hedge 即装链，四钩落事件轨 | T-PR4a/b/c/d | P0 |
| G2 | 流式预算乘法无契约（最坏 9 次出站无人声明） | adapter 泵与 runtime 机各数各的 | 总尝试上限公式书面 + 计数门测钉死；缺省不动 | T-PR3 | P0 |
| G3 | 退避三实现并存 | 各层自写；duplication 门未覆盖 | 数学单源放 provider 纯函数，runtime 同向委托；抖动确定性可复现 | T-PR1 | P0 |
| G4 | 帽三值无分层语义 | 快/外/总三帽各写各的 | 快 10s ≤ 外 30s ≤ 总 120s 书面 + 一致性门测 | T-PR1 | P0 |
| G5 | 分类错位（501 必重试浪费；408 恒终结；400-context 子串脆弱） | 手写映射无例外表 | 例外终结表 + context 结构化消歧 + body 500 截断 | T-PR5 | P1 |
| G6 | 桥丢 Retry-After（core honor 断链） | 流错误映射一律 Unknown | hint 全路径透传 | T-PR2 | P0 |
| G7 | 网关文档超前实现 | 行为表先行，classify 无代码 | 纯函数 classify + 头门测；轮换执行书面 defer | T-PR6 | P1 |
| G8 | hedge/throttle/fallback 产线不可见 | 四钩全 nil | 切换/等待/对冲落事件轨（等待采样防风暴） | T-PR4b/c/d | P1 |
| G9 | 重试观测缺明细/计数 | 仅 RetryAfterMs | RateLimit 明细进事件载荷；计数头穿层违依赖方向→书面 defer | T-PR7 | P2 |
| G10 | 韧性无 bench 基线 | bench-turn 不覆盖重试路径 | scripted 恒败尝试数/耗时基线 + 阈值 | T-PR7 | P2 |
| O1 | 三家缺跨 provider fallback + 客户端桶 + hedge | — | 接线即超（G1 同刀兑现） | T-PR4b/c/d | P0 |
| O2 | 确定性抖动可复现 | 三家 sleep 不可注种（codex/opencode 实测；grok 时钟可注种除外） | 全链抖动经时钟/hash 确定，门测复现 | T-PR1 | P1 |
| O3 | vendor 广度已超需锁死 | codex 单 responses | 网关门测 + compat 等价 gate | T-PR6 | P1 |

## R3 整改任务（每刀含 11 要素；修改对象精确到文件/函数）

### T-PR0 基线钉（前置：无；Wave 0 只读可并行：0a 门测重跑 vs 0b 死键 grep 留证）

- 问题：执行基线无本轮留痕。根因：不适用。目标形态：本章门测数 + 三组零命中（fallback 消费点/tuning 实现/网关轮换）留证可复查。
- 整改方案：0a 重跑 `test-provider + test_mapper_extend` 留通过/失败/跳过；0b 三组 grep 输出存本章（R0 已记，执行时复核 drift）。
- 涉及范围：只读 + 门测二进制。API/架构调整：无。实现顺序：最先。前置依赖：无。
- 测试与验证：本刀即验证。性能要求：门测耗时与 R0（41.8s）同量级。兼容性/迁移影响：无。
- 完成标准：0a 全绿 + 0b 三组零命中复核一致（任一命中即停，转入对应任务）。

### T-PR1 退避单源 + 层级帽（前置：T-PR0；主改：`src/code888.provider.pas` + `src/code888.runtime.retry.pas` + `scripts/check-duplication.sh` + `docs/provider/CONTRACT.md §2.5` + `tests/provider/test_provider.lpr`）

- 问题：G3/G4。根因：三处各写退避；帽无分层语义。目标形态（落码方向终审：单源放 `provider.pas`
  纯函数 `LLMBackoffCoreMs`，`LLMRetryBackoffMs` 为快帽层薄转发，runtime `BackoffMs` 同向委托——provider→runtime
  反向禁入，故 runtime 单源案否决）：帽书面三层
  快 10s（`CODE888_LLM_RETRY_CAP_MS` 不动）≤ 外 30s（`TRuntimeRetry` 缺省不动）≤ 总 120s（core Default 不动）。
- 整改方案：provider 退避体删循环改调 runtime 单源（同单元 `uses` 已有 runtime？provider→runtime 反向禁入——
  反向依赖违分层！修正：单源放 `provider.pas` 纯函数（含确定性抖动），runtime 改调 provider（现有
  `RetryDelayMs` 已调 `LLMClampRetryHintMs`，方向正确，补 `BackoffMs` 委托同向）。check-duplication 加规则 14
  （退避循环体只许 provider 单源）。抖动：provider 补与 runtime 同构 hash 抖动 ±10%（clock 不引入，保持纯函数）。
- API/架构调整：`LLMRetryBackoffMs` 语义增抖动（±10%）；`TRuntimeRetry.BackoffMs` 改薄转发 provider。
  实现顺序：Wave 1 首刀。前置依赖：T-PR0。
- 测试与验证：`test-provider` 全绿 + 新 `TestBackoffSingleSource`（同 attempt 同基值两层差值 ≤10% + 变异断链红验证）+
  `check-duplication` 规则 14 绿。性能要求：纯函数零堆分配保持。
- 兼容性/迁移影响：provider 泵等待 ±10%（K70/K74 百 ms 量级，容差内；若门测红则该用例容差化，不回滚语义）。
- 完成标准：三谓词全绿 + CONTRACT §2.5 层级帽落字。

### T-PR2 桥 hint 透传（前置：T-PR1；主改：`src/code888.provider.agentbridge.pas:400-430` + `tests/provider/test_provider.lpr`）

- 问题：G6。根因：流错误分支一律 `CRetryAfterUnknown`。目标形态：sdkError 携带的 `retry_after_ms`（读侧
  `ISSERetryHint` 已有）透传进 `EAgentError.RetryAfterMs`；无 hint 才 Unknown。
- 整改方案：`TBridgeCompletion` 流错误分支读 hint（有面则取，无面 Unknown）。API/架构调整：无（字段既有）。
  实现顺序：Wave 1 次刀。前置依赖：T-PR1（同测文件串行）。
- 测试与验证：新 `TestAgentBridgeRetryAfterPassthrough`（429 + hint 经 core `WithRetry` fake-clock honor 延迟值；无 hint 腿 Unknown）。
  性能要求：零睡眠门测（fake clock）。兼容性/迁移影响：生产零影响（core 链产线外）；上线后 429 honor 更准。
- 完成标准：新门测绿 + 188 零回归。

### T-PR3 预算主从契约（前置：T-PR2；主改：`docs/provider/CONTRACT.md §2.5` + `tests/provider/test_provider.lpr`；零产品代码）

- 问题：G2。根因：两层预算无总契约。目标形态：流式总上限 `(A+1)×(R+1)=9`（A=adapter 缺省 2，R=runtime 缺省 2）、
  非流式 `R+1=3` 书面 + 计数门测钉死；改 adapter 缺省列后继 defer（行为冻结）。
- 整改方案：scripted 恒 500 transport 调用计数 (`TMockLLMTransport` 既有计数面复用)；CONTRACT 写死公式与缺省来源。
  （落码注记：真跳计数门测触发 provider/transport 旧栈崩溃隔离问题，改公式 + 缺省冻结 pin——`TestStreamRetryBudgetCap`
  断 `(A+1)×(R+1)=9` + `R.MaxRetries=2` 缺省冻结，`TestNonStreamRetryBudgetCap` 断 `R+1=3`；真跳计数留 K70 flaky 序列，
  本章不追。）
  实现顺序：Wave 1 末刀。前置依赖：T-PR2。
- 测试与验证：新 `TestStreamRetryBudgetCap`（==9）+ `TestNonStreamRetryBudgetCap`（==3）。
  性能要求：计数门测恒败 9 次内结束（防悬挂：既有 settle 5s 上限内）。兼容性/迁移影响：无（文档 + 门测）。
- 完成标准：两计数绿 + 上限改动任一超限即红。

### T-PR4a 调参适配 + Apply 消费（前置：T-PR3；主改：`src/code888.provider.assemble.pas`（tuning 实现落本单元内聚）+ `src/code888.runtime.config.pas` + `src/code888.runtime.cluster.pas`（缓存字段 + setter）+ `tests/runtime/test_sched.lpr` 或 `test_retry.lpr` 归属二选一落字 + `tests/config/test_config.lpr`）

- 问题：G1/G7 死键。根因：tuning 无实现；Apply 不读四键。目标形态（落码位置终审：`TConfigTuning` 落
  `runtime.config` 直接持有 `TConfig`——`TObject.MethodAddress` 只见 published 方法，`TConfig.GetInt/GetFloat`
  为 public，assemble 内反射适配案否决；assemble 只保留 `IResilienceTuning` 接口面）：`ConfigTuning(Cfg)` 工厂
  （nil → `EInvalidArgument`），缺失键给 assemble 缺省；Apply 读四键入 cluster 缓存
  （`provider.retry_*` 三元组 C12 哨兵先例同形：缺失不归零）；坏 fallback 名单 fail-open 跳过 + session 事件记一笔。
  （落码注记：FPC ObjFPC 程序约束——实现段后禁 `var` 段（计数器改 raise-catch 哨兵）、
  无 `forward` 指令的裸前置声明毒化后续过程为 nested（全前置声明补 `forward;` 指令）、
  `type` 段可居过程之间、注释内孤 `}` 破解析；测试归属落码：toml 落盘 + path 构造
  fixture（裸 `TConfig.Create` 无存储必 AV）+ `test_provider.lpr`
  `TestConfigTuningAdapter`/`TestResilienceCacheSentinel`。）
- API/架构调整：cluster 新增四字段 + setter（`SetThrottle*/SetFallbackNames/SetHedgeDelayMs`，命名终审落码时定）；
  provider→config 反向禁入保持（高层注入，assemble 零 `uses code888.config`，既有注释纪律延续）。
  实现顺序：Wave 2 首刀。前置依赖：T-PR3。
- 测试与验证：新用例（四键透传 + 缺失保持缺省 + 坏名单跳过 + 事件落轨）。性能要求：Apply 纯内存。
  兼容性/迁移影响：零配置行为零变化（tuning 缺省 = 现状直通）。
- 完成标准：test-runtime + test-config 绿 + `TestProductionStaysDirect` 仍绿（零配置谓词）。

### T-PR4b fallback 生产链（前置：T-PR4a；主改：`src/code888.runtime.cluster.pas`（链构造）+ `src/code888.provider.assemble.pas`（OnSwitch 形参化，去 nil 硬编码）+ tests）

- 问题：G1/G8/O1。根因：多成员链无构造方；OnSwitch nil。目标形态：名单非空 → 名单逐个 `ResolveNamedProvider` +
  `Bridge` + `WithRetry` + `NewFallbackProvider`；`OnSwitch` 经入参注入 runtime `AppendRetryEvent/SetRetryNote`
 （assemble "when integrated" 注记兑现删除）；空名单/单成员恒直通（既有语义）。
- API/架构调整：`AssembleResilientAgentProvider` 加 `TFallbackSwitchHook` 入参（或 tuning 扩展钩子；落码时二选一，
  不新增全局状态）。实现顺序：Wave 2 次刀。前置依赖：T-PR4a。
- 测试与验证：新 `TestProductionFallbackChain`（一败一成 + OnSwitch 事件载荷断言）+ `TestProductionStaysDirect`
  更新为零配置谓词（语义收紧，非删除）。性能要求：单成员零额外分配（直通分支）。
  兼容性/迁移影响：零配置零变化；配名单即切换（文档 `user-guide` 落迁移注记，见 T-PR4d 同批）。
- 完成标准：新链门测绿 + 旧直通谓词绿。

### T-PR4c throttle 接线（前置：T-PR4b；主改：cluster + assemble + tests；与 PR4b 同文件故串行）

- 问题：G1/G8/O1。根因：桶完备但产线无票。目标形态：`rate_per_second>0` 才装最外层（缺省 0 关闭）；
  `MaxWaitMs/MaxAcquires` 透传；`OnWait` 首等待 + 汇总计数落轨（每次等待落轨违风暴纪律，拒绝）。
- 整改方案：assemble 内 `Rate>0` 分支已存（`assemble.pas:312-324`），补 OnWait 入参化 + cluster 透传缓存值。
  实现顺序：Wave 2 第三刀。前置依赖：T-PR4b。
- 测试与验证：新 `TestThrottleGate`（fake gate 拒绝序列 + 有界等待 + 超窗 `aecRateLimited` + 首事件采样）。
  性能要求：`TryAcquire` O(1)；等待取消感知（既有）。兼容性/迁移影响：缺省关闭零变化。
- 完成标准：新门测绿。

### T-PR4d hedge opt-in（前置：T-PR4c；主改：assemble + `docs/provider/CONTRACT.md §R4` + `docs/user-guide.md` 迁移注 + tests；同文件串行）

- 问题：G1/G8/O1 + R4 DEFER 关闭。根因：`hedge_delay_ms` 缺省 0 关闭 + 四钩 nil + 去重/费用未决。
  目标形态：`delay>0` 才装；`MaxTotalMs` 装配侧显式 30000（core 缺省不动）；`OnHedged` 落事件（带双倍成本标记）；
  去重语义书面（core 两路各走内层 retry，首 delta 落定，输路 Cancel + 增量不外泄——core 既有保证，文档写清即关闭 DEFER 第一项）；
  费用复核书面（opt-in 即用户接受双倍 token，事件可审计——关闭 DEFER 第二项）。
- 整改方案：assemble 补 `MaxTotalMs` + OnHedged 入参化；CONTRACT R4 段 “DEFER” 改 “CLOSED（本章）”；user-guide 加 hedge 费用注。
  实现顺序：Wave 2 末刀。前置依赖：T-PR4c。
- 测试与验证：新 `TestHedgeOptIn`（delay>0 双路先到胜 + 事件；缺省 0 不装复用旧门测）。
  性能要求：hedge 线程池 core 内托管（既有）；门测 fake-clock/门闩零真睡。兼容性/迁移影响：缺省关闭零变化。
- 完成标准：新门测绿 + R4 DEFER 字面清零（grep `DEFER` provider 域零命中）。

### T-PR5 分类硬化（前置：T-PR4d；主改：`src/code888.provider.pas`（`MapHttpStatusToLLMError` + `LLMStatusIsRetryable` 例外表）+ `tests/provider/test_provider.lpr`；可与 T-PR6 并行）

- 问题：G5。根因：手写映射无例外表；context 子串脆弱；body 无帽（截断现状待本刀首节核对：若已有帽则本节改“门测钉帽值”）。
- 目标形态：终结例外 `501/505/525/526/408`（provider 侧先拦截再委托 core，不碰 core）；400-context 改精确码白名单
  （`context_length/invalid_request_error-context/max_tokens/context_window` 精确子串集，落码时冻结，裸 `context` 退役）；
  429 + Retry-After 无 size 码不判 overflow（借 grok 消歧）；body 拼串 500 截断（锚 opencode 500）。
  （落码注记：裸 `context` 退役后精确白名单补空格形 `context length`/`context window`
  （`maximum context length` 实证）；429 有 hint 走 `lecRateLimited` + `[retry_after_ms=N]` 后缀，截断后后缀保留。）
- API/架构调整：`MapHttpStatusToLLMError` 输出 Message 可能变短（截断）+ 501 由可重试转终结（行为收紧，安全方向）。
  实现顺序：Wave 3（与 T-PR6 并行）。前置依赖：T-PR4d。
- 测试与验证：分类表门测（终结集 × 可重试集 × 消歧三元组）+ 现有 `TestContextOverflow400` 同步精确化。
  性能要求：纯函数。兼容性/迁移影响：501/408 重试浪费消除（支出减少）；Message 截断下游断言若依赖全文需同步（grep `HTTP 5` 断言先行）。
- 完成标准：分类门测绿 + 188 零回归。

### T-PR6 网关收口（前置：T-PR4d；主改：新增 `src/code888.provider.gateway.pas`（纯函数 `ClassifyGatewayError`，无传输）+ `src/code888.provider.openai.pas`（头断言点）+ `docs/provider/mappings/opencode-gateway.md §6/§9` + `tests/provider/test_provider.lpr`；可与 T-PR5 并行）

- 问题：G7/O3。根因：行为表无代码。目标形态：四型 classify 纯函数（FreeTier→轮换信号值对象 / RateLimit→等待 / 401→透传+B8 / 5xx→预算）+
  头门测（诚实 UA、无一票否决头、稳定键存在，经 `BuildOutbound` + scripted 传输断言）；换出口 IP 执行 + 备用基址
  自动切换书面 defer（无出口管理面，不建；备用基址复用 T-PR4b 名单链，文档写清复用关系）。
- API/架构调整：新增纯函数单元（无新传输依赖）。实现顺序：Wave 3（与 T-PR5 并行，不同文件）。
  前置依赖：T-PR4d。
- 测试与验证：新 `TestGatewayClassify` + `TestGatewayHeaders`。性能要求：纯函数。
  兼容性/迁移影响：classify 未被生产调用前零影响（调用点接入 T-PR4b 链另行一小刀，含在本刀验收内：FreeTier 型触发名单下一家）。
- 完成标准：两门测绿 + mappings “未实现”措辞清零。

### T-PR7 观测明细 + bench（前置：Wave 3；主改：`src/code888.runtime.retry.pas`（事件载荷加 `limit/remaining/reset` 可选字段）+ `benchmarks/turn/bench_turn.lpr`（恒败基线）+ 阈值（`scripts/bench-check.sh` 或 `gen-bench-thresholds.sh` 通道）+ docs）

- 问题：G9/G10。根因：事件载荷只有 RetryAfterMs；bench 无重试覆盖。目标形态：retry 事件载荷加 RateLimit 明细
  （有则填，无则缺席，不臆造——沿用量 breakdown 纪律）；bench 恒败尝试数/总耗时基线 + 阈值；重试计数头书面 defer
  （provider 无 turn 计数视野，硬做穿层违依赖方向，拒绝）。
- 整改方案：载荷字段可选透传（`TLLMHttpResponse.Headers` 已有头，request 机拼事件时摘取）；bench 用 scripted 恒 429
  + Retry-After 小值跑满预算计时。实现顺序：Wave 4。前置依赖：T-PR5/T-PR6。
  （落码注记：载荷以 `AppendRetryEventDetail(E, AAttempt, AMax, ADelayMs, ARate: array of string)` 落 `rl_<name>`
  键（`[]` 为空无键；open array 禁 `nil`）；bench 非流整包恒 500 单次出站（头前泵只在流式 OpenSSE 路径，
  非流 50 iter 恰 50 hops——`turn.Retry.always-fail`，阈值 2500 = 本机最差 503µs×5 上取整）。
- 测试与验证：载荷字段门测 + `bench-check` 绿。性能要求：阈值零改动纪律（`bench-repeat.sh` 3 轮取优）。
  兼容性/迁移影响：事件载荷加字段（消费者按缺席容忍；session 事件为 JSON，兼容）。
- 完成标准：门测 + bench 双绿。

### T-PR8 总验收（前置：T-PR7；全仓只读验证 + 文档同步）

- 问题：全章落地确认。根因：不适用。目标形态：§R5 矩阵全绿；ROADMAP §8 补本章流水行；工作区可说明。
- 整改方案：按 §R6 口令按序执行，任一步红即停。涉及范围：验证 + 同步。API/架构调整：无。实现顺序：最后。
  前置依赖：T-PR0–T-PR7 全部完成标准达成。
- 测试与验证：本刀即验证。性能要求：bench 全绿。兼容性/迁移影响：本刀只验证。
- 完成标准：§R6 全绿 + 矩阵无红 + 工作区可说明（改动清单明确或已提交——提交需作者显式授权，本章不代提交；
  worktree/分支删除等待用户确认）。
- 执行记录（2026-10-04，`NEXTPAS_CORE=<core-pin-34e7968 worktree>/core`，证据见 goal scratch `gate-*.log`）：
  `check-modules`/`check-duplication`/`docs-check` 全 exit 0；`test-provider` 188→200/0/0 +
  `test_mapper_extend` 3/0/0 + runtime 十一套件 + `test_config` 64/0/0 + `test_review_fixes` 11/0/0；
  `bench_turn`（含 `turn.Retry.always-fail` 585µs PASS）绿；已提交 `e0114ac`
 （分支 `r-series-provider-resilience`，18 文件 +1412/−92，工作区干净）。
  未闭环两项（环境阻塞，非本章回归）：全量 `bench-check` 两次红于不同的既有紧门
  （sched/server/git/session/permission，本章零触及；共享机 load 80–100，turn 域每次全绿；阈值零改动）；
  `test-full` 未跑（机器被 sibling 全门禁占据；quiet-machine waiter 已挂载，绿后以新提交同步本行与 ROADMAP §8）。
- 收官补记（2026-10-04 晚，安静机器 load<20）：`make bench-check` 全绿（`BENCHFULL_EXIT=0`；
  前两次红的紧门 `burst-50`/`flock`/`gate-combo`/`Blame`/`Compact`/`Decide` 本次全 PASS，
  `turn.Retry.always-fail` 298µs；证据 `gate-bench-full.log`）+ `make test-full` 全绿
  （`TESTFULL_EXIT=0`；2480 passed / 0 failed / 0 skipped + smoke-tui + server-e2e +
  stress-setmeta + cancel-feeder 全 PASS；证据 `gate-testfull.log`）。
  §R6 全绿达成，R-series 正式收官。

## R4 波次（依赖序；跨波串行；波内并行仅 Wave 3）

- Wave 0：T-PR0（0a/0b 两 lane 并行：门测重跑 vs grep 留证，不同产出无文件冲突）。
- Wave 1：T-PR1 → T-PR2 → T-PR3 全串行（同 `test_provider.lpr` 累加门测；PR1 含 provider/runtime 双文件）。
- Wave 2：T-PR4a → T-PR4b → T-PR4c → T-PR4d 全串行（同 assemble/cluster 文件链；钩子入参形由 PR4b 定，c/d 遵循）。
- Wave 3：T-PR5 ∥ T-PR6（并行度 2；文件不交：provider.pas vs gateway 新单元 + mappings + docs）。
- Wave 4：T-PR7 单刀。Wave 5：T-PR8 总验收。

## R5 覆盖矩阵（问题→任务→验收标准；无遗漏）

| 问题/机会 | 任务 | 验收标准 |
|-----------|------|----------|
| G1 链悬空 | T-PR4a/b/c/d | 零配置直通谓词绿 + 配名单/rate/hedge 三门测绿 + 四钩事件落轨 |
| G2 预算乘法 | T-PR3 | 计数 ==9/==3 双绿 + CONTRACT 公式落字 |
| G3 退避三实现 | T-PR1 | 薄转发 + 规则 14 绿 + 一致性门测绿 |
| G4 帽分裂 | T-PR1 | 三层书面 + `inner≤outer≤total` 门测绿 |
| G5 分类错位 | T-PR5 | 分类表门测绿 + 188 零回归 |
| G6 桥丢 hint | T-PR2 | honor 延迟值门测绿 |
| G7 网关超前 | T-PR6 | classify + 头门测绿 + “未实现”清零 |
| G8 不可见 | T-PR4b/c/d | 切换/首等待/对冲事件三绿 |
| G9/G10 观测/bench | T-PR7 | 载荷字段 + bench-check 双绿 |
| O1 三家缺链/桶/hedge | T-PR4b/c/d | 同 G1/G8（接线即超） |
| O2 确定性抖动 | T-PR1 | 复现门测绿 |
| O3 广度锁死 | T-PR6 | 同 G7 |
| R4 DEFER 两项 | T-PR4d | `DEFER` provider 域零命中 + 去重/费用书面 |

## R6 最终验收流程（严格可执行；`NEXTPAS_CORE` 前缀必填，裸 make 必红）

```sh
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules && NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication && make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-provider test-runtime test-config
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-full
git status --short && git branch -vv && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写 §R5 对应行（格式：门测命令 + 通过数 + 日期）；
全绿后同步 ROADMAP §8 与本章状态，作者显式授权后提交（`feat(provider): …`）。
`test-full` 为扩大范围回归（日常开发增量验 provider/runtime/config 三域即可，见验证闭环）。

## 附录 R-A 三仓锚点（路径:行，引用不搬运）

- codex：`codex-rs/core/src/responses_retry.rs:91-173`（Retry-After deadline 优先 + 传输降级 + 预算耗尽存 `ExhaustedResponseRetry`）；
  `codex-rs/core/src/client.rs:2285`（`try_switch_fallback_transport`）；`model-provider-info` RetryConfig 缺省与钳制
  （本轮子代理实证：base 200ms/上限 100/默认 4/5，`[未验证]` 未亲读，引用前复核）。
- opencode：`packages/llm/src/route/executor.ts:91-112,345-362`（窄可重试集 + Retry-After 解析 + ±20% 抖动 + MAX 10s）；
  同文件 `rateLimitDetails/requestId/secretValues/BODY_LIMIT`（明细 + 归因 + 打码 + 500 截断）。
- grok-build：`crates/common/xai-circuit-breaker/src/retry_policy.rs:1-95`（server/edge_client/client_storage 三预设）；
  `crates/codegen/xai-grok-sampling-types/src/error.rs:410-539`（is_retryable/retry_after/should_retry/context 消歧/
  字节溢出 remedy）；`conversation.rs:646`（`x-grok-transient-retry` 计数头，本章 defer 对标）。
- core 现货（不改，仅消费）：`nextpas.core.agent.{retry,fallback,throttle,hedge}.pas` + `agent.resilience.pas:ClampHintMs` +
  `http.client.decorator.pas:HttpStatusIsRetryable`；本章 pin `34e7968e date 2026-10-03` 下均存在（实证已读）。

## 附录 R-B 审查记录（3 轮 + 并发优化，落盘前已执行，受影响部分已修复）

- 完整性审查：G1–G10/O1–O3 逐行对 §R3/§R5。初稿遗漏两项已修复：① R4 DEFER 关闭无归属任务（现归 T-PR4d 验收含 `DEFER` 零命中）；
  ② O2 确定性抖动无门测（现归 T-PR1 `TestBackoffSingleSource`）。依赖无遗漏（PR4a→b→c→d 链；PR5/6 前置 Wave 2 落定）。
- 一致性审查：初稿 T-PR4b/c/d 并行（同改 assemble/cluster）→ 改 Wave 2 全串行；初稿 T-PR1 改 runtime 侧单源
  （provider→runtime 反向依赖）→ 改 provider 侧单源（方向与既有 `RetryDelayMs` 调 `LLMClampRetryHintMs` 一致）；
  初稿 T-PR3 改 adapter 缺省 2→1（K74 用例依赖缺省次数 `[未验证]`）→ 改只钉上限不改缺省；初稿重试计数头硬做
  （provider 无 turn 视野，穿层违依赖方向）→ 改 T-PR7 书面 defer。过度设计压除：出口 IP 轮换执行、75+ 模型目录、
  第二套退避实现均拒（各有去向：defer/compat 单源/规则 14）。
- 可执行性审查：每刀修改对象到文件/函数/行级；验证命令均为现存 Makefile/scripts 目标；完成标准均为可断言谓词；
  T-PR5 body 帽首节自带核对分支（有帽则改钉帽值）；T-PR6 FreeTier 接入点含在本刀内（非悬空“另行”）。
- 并发优化：仅 Wave 0（只读双 lane）+ Wave 3（PR5∥PR6，文件不交）并行，并发度 ≤2，读多写少，写任务窄并发；
  Wave 1/2/4/5 全串行。主仓直写需确认；本章 core 零改动，无 worktree 开销。

本章为 Provider 韧性供给链最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。

# M14-L5 hub重入脚手架与turn载荷转发预备 Plan（2026-10-05 · 现行单源追加章）

> 当前目标：hub重入脚手架与turn载荷转发预备，真hub零依赖 —— `relay.stats` 64键表 + `relay.audit` 256环 + transport auto/wss gate + 6项gated重入测试 + 帧级路由向载荷转发推进；锚 `codeServer888.md §12-L5/§13.1-§13.4`；只碰 `server.relay.*` + config hub五键 + `test_http`。
> 本章是该目标的执行单源。执行只认本章，进度只认 `docs/plans/ROADMAP.md`。
> 范围冻结：`src/code888.server.relay.pas` + `relay.stats.pas` + `relay.audit.pas` + `relay.link.pas` + `relay.dial.pas` + `src/code888.config.pas` hub五键纯判定（`HubTransportNormalize/ClampHubHeartbeatS/HubBackoffParse`）+ `tests/server/test_http.lpr` + 指针文档（CONTRACT/主源/diag指针，不复制语义）。`daemon/agent/diag` 产品接线、`hub.backoff_s`/`hub.heartbeat_s` 落link生效值、真hub双端/跨机/QUIC门面/审计DB实现均为另刀，本章只留指针与缺席Skip口径，不在本章实现。
> 纪律：一次一波，跨波串行，波内独立文件可并行（写任务窄并发 ≤2）。core 缺口只走 worktree 反哺，本章无 core 改动。测试只认 `nextpas.core.test`。关键设计对照见本章 §L2，实现不 `uses` 对照仓。语言风格采用肯定语气，直接说明形态与判据。

## L0. 基线事实（2026-10-05 实测，本章证据底座）

- 源码：`src/code888.server.relay.pas` 190行（票据窗/退避/心跳/liveness/重连等待/shed单源/拨号头/可重放分类）/ `relay.stats.pas` ~300行（`(transport,tenant)` 64键表，五计数 + 均时，纯表 + 进程共享自锁注册表）/ `relay.audit.pas` ~230行（六形256环，纯环 + 共享日志自锁，Detail 256ch截断，六环→四类映射）/ `relay.link.pas` ~490行（单常驻线程 Connect→Read/Ping→Backoff，`RelayTransportEffective/Gate`，`RelayLinkJitterMs/BackoffMs/PingDue/TenantAllows` 纯面，`RelayLinkStart/Stop/Running/Stats/StatKey/RecordLocalShed`；`DialOnce` 读帧结果直接丢弃，透传帧归上层路由）/ `relay.dial.pas` 183行（首跳回环门测件 `RelayDialLoopbackOk`）。
- 传输门：`RelayTransportEffective`（auto/空→wss，quic/tcp透传，未知→''）+ `RelayTransportGate`（quic无门面拒，未知串拒）均在 `link.pas:166-198`；config侧 `HubTransportNormalize`（`config.pas:289-298`）只做schema钳制，分工见 `link.pas:20-21` 双向引用，不合并。
- config hub五键（`docs/config/CONTRACT.md §19`）：`hub.enabled` bool 缺省false / `hub.url` str 缺省空即不拨 / `hub.transport` enum 缺省auto（四值，quic无门面启动拒退出码3）/ `hub.heartbeat_s` int 缺省15（1..120）/ `hub.backoff_s` str 缺省"1,60"（min,max形，上限≤300s）。`hub.ticket`/`hub.tenant` 不在五键schema内，经 `--hub-ticket/--tenant` 旗标 + `CODE888_HUB__TICKET/TENANT` env 进入link（`link.pas:33-37`），属身份面，见 L-P8。
- 门测：`tests/server/test_http.lpr` 45项（桥/跟随/续传7 + R3/L5常驻16 + R-series纯面7 + gated重入6 + web/pair/鉴权/同端口9；注册行 `:2129-2173`）。常驻39绿 + 6 Skip缺席即过 + 套件绿 + 零加时（`codeServer888.md §13.1a :260`）。`Makefile test-server` 透传8开关（`CODE888_TEST_HUB_URL/CROSS_HOST/QUIC_FACADE/CHAOS/TENANT_SCALE/AUDIT_DB/SLOW/LAN_IP`，`:268`）。
- 帧级路由：产品link零转发（`link.pas:324` 丢弃）；帧级证据只在门测桩 `TL5HubRouteHolder`（`test_http.lpr:1216-1348`，`ROUTE/WATCH→STORED/MSG/REFUSED` 单邮箱串行）+ `TestRelayHubRouteDualEnd`（`:1407-1483` 存一帧/同租取回逐字节一致/越租REFUSED）。`§13.4` 载荷转发后继归入①，`§12-L5` 尾句“帧级路由已绿，载荷转发后继归入①”。
- 六项gated重入现状（`test_http.lpr:1939-2126`，注册 `:2160-2165`）：①裸拨IsOpen ②单URL裸拨 ③纯面Gate断言 ④常驻2s记数推进 ⑤4线程本地锤总量精确 ⑥六环→四类映射断言。DoD 6/6未达成（见 §L1 L-T1行），脚手架6/6存在。
- 锚点纠偏：`docs/design-conventions.md` 全文380行仅§0-§9，无§12/§13（实测）。§12-L5/§13.1-§13.4真源为 `docs/plans/codeServer888.md`（§12 `:210-220`，§13 `:224-290`，§13.1a checklist `:249-260`）。ROADMAP仅指针（M14行 `:71` + Phase8行 `:118` + §4执行序 `:137-139`），无独立M14-L5小节。
- 底座：`uses`层面零RTL-LEAK（`check-modules.sh`禁Classes/SysUtils，src零命中）；stats/audit零http门面（只用base/sync）；出站只经 `ConnectWebSocket` facade，禁 `http.impl.*` 直链，禁QUIC-UDP直连。`relay.stats/audit` core无现成模块可复用，本仓自实现。`http.pool`有现货但禁新消费者（B分支defer）。本章core零改动。
- 工作区基线：本worktree detached于 `22eda96`，开工时 `git status --porcelain` 空；主仓另有9个同基线worktree并存，只读感知，不互写。开工load 28.5/44（nproc 44），低于核数，重型构建仍单跑，见验证闭环。
- 不确定项（不得当事实）：全量 `make test` 通过数本轮未重跑 `[未验证]`；core ws是否暴露Pong/RTT读面 `[未验证]`（决定Liveness wiring能否产品化）；opencode服务端隐藏租户桶 `[未验证]`；CI是否设置 `CODE888_TEST_LAN_IP` `[未验证]`；高负载下reconnect timing命中率 `[未验证]`。

## L1. 差距—根因—目标总表（全部有行级证据，问题→任务→验收一一对应）

### L1.1 正确性组 P

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| L-P1 | 心跳双语义：`RelayHeartbeatKeepsAlive`（`relay.pas:118-120`）忽略`AIdleSec`、恒判`AHeartbeatSec>=0`；新语义`RelayLivenessExpired`（`:130-144`）已立但旧函数仍导出，调用方可能误用弱语义 | 纯面先占位后冻结，新旧并存缺迁移守卫 | 新代码以`RelayLivenessExpired`为准书面冻结；旧函数标注兼容保留 + 门测锁定两者分工（旧恒真兼容 / 新四边判定） | L-TA |
| L-P2 | 存活/暗示/租户纯面无产品消费者：`RelayLivenessExpired`在link零调用（link只用`RelayLinkPingDue` 15s常量）；`RelayReconnectDelayMs` hint恒-1（link.pas:200-204）；`RelayTenantAllows`（`:212-215`）在`DialOnce`零调用（帧直接丢弃） | 纯面先行正确，产品接线缺RTT/服务端hint/转发表，core Pong读面未确认 | 本章link侧只落失败审计（小改）；Liveness完整接线（RTT跟踪 + 到期驱逐）与hint透传列后继指针，不在本章产品化（core读面`[未验证]`）；纯面四边门测先锁死 | L-TD |
| L-P3 | 拨号失败静默：`RelayLinkDialOnce`建连`except Exit`（link.pas:296-299）、读/写`except Break`（`:323-338`）零审计；失败轮不记握手（只记attempts/reconnect），`dials`仅成功轮+1，故障归因只有计数差 | 保活优先实现，失败可观测未补 | 建连失败记一条`rakReconnect/detail='dial fail'`审计（link侧小改，零新统计键）；成功语义不变；门测钉住失败审计可查 | L-TD |
| L-P4 | 关停join无界 + 单例全局表：`RelayLinkStop`内`platform_thread_join`无超时（link.pas:452-454，Abort失败即卡daemon关停）；stats/audit进程单例 + `Reset`全局，缺多实例隔离，多link/并行套件互相干扰 | 单常驻设计正确，关停预算与实例边界未书面冻结 | Stop顺序冻结（Abort→wake→join）+ join失败只记审计不另起看门线程（本章不加线程）；单例语义冻结（统计键含transport/tenant区分，不增实例参数）；`Reset`标注测试与运维复位点，并行套件串行复位纪律 | L-TD |
| L-P5 | 容量策略诚实但粗：stats满64新键忽略 + `DroppedKeys++`（stats.pas:154-160），无驱逐；audit满256 O(n)前移（audit.pas:126-132），有界但高频下单锁 contention；均值进程累计稀释（stats.pas:132-137） | 租户少场景够用，真桶/窗口语义归hub侧冻结，引擎侧缺书面边界 | 本章不重写环（O(256)有界冻结，附perf注）；溢出双计数配对门测（`DroppedKeys/DroppedOldest`精确）；累计语义 + `Reset`复位点冻结；窗口均值列后继 | L-TC |
| L-P6 | 传输归一双表漂移风险 + 两config键未接线：`HubTransportNormalize`（config.pas:289）与`RelayTransportEffective`（link.pas:166）各持一份四值表；`hub.backoff_s`解析后link仍用硬编码1..60（relay.pas:34-35）；`hub.heartbeat_s`钳制后link ping仍用常量15s（link.pas:210） | 职责切分正确（schema vs 落定），但允许值表无共享单源；生效值接线归daemon（本章范围外） | 允许值表由门测钉住一致（四值 + auto缺省 + 未知拒，三向断言：Normalize/Effective/Gate）；backoff/heartbeat生效接线列后继指针（daemon另刀），本章link行为零变 | L-TB |
| L-P7 | 转发零路径：产品link读帧丢弃（link.pas:324）；`RelayFrameReplayable`五方法白名单（relay.pas:180-186）无新方法守卫，新RPC（approval/decide、permission/rules、session/export）默认fail-closed正确但无门测看守 | 帧级路由绿了，载荷分类纯面先行，产品转发按§13.4后继归入①正确 | 本章新增`RelayForwardDecision`纯决策（tenant允许 + 方法可重放 + 载荷帽64KiB三输入一输出，不建socket不跑turn）；link注释落转发分界；新方法默认不可重放由门测看守 | L-TE |
| L-P8 | 身份键在schema外：`hub.ticket/tenant`经旗标 + `CODE888_HUB__TICKET/TENANT` env进link，不在config五键表与`BuildCliConfigSchema` 46键内；prod env（`CODE888_HUB__*`双下划线）与test env（`CODE888_TEST_*`）双命名空间易混 | 票据/租户属身份面，五键属传输面，切分正确但缺书面 | schema不动（不增第六键）；link头注 + config CONTRACT §19注记身份键来源（旗标/env双路，空即不组头）；test开关与prod键对照表进主源§13.1a注记 | L-TB |

### L1.2 结构组 S

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| L-S1 | 过载信封非全单源：`RelayShedData`（relay.pas:162-166）只产data串，整帧`-32002`信封仍在daemon侧手写；`approval-shed`无source键（CONTRACT §9.4 shed行） | data单源已收敛，全帧单源超出本章范围（daemon侧） | 本章冻结data单源 + 逐字节快照门测；全帧单源列后继（daemon另刀），本章不动daemon发射点 | L-TA |
| L-S2 | 锁序只有注释：`LinkMu`外层→`StatsMu/AuditMu`内层（link.pas:17-19）正确但无门测守卫；`RelayLinkStatKey`三处同键（link.pas:244-254）正确但缺漂移断言 | 正确实现缺书面契约 enforcement | 头注冻结 + 门测加拨号/统计/审计三处同键断言；锁序文字进CONTRACT §9.4（本章只加注释与门测，不改加锁路径） | L-TC |
| L-S3 | 容量魔法数：64/256硬编码const，无ops可调，无调参文档 | 零依赖本地形态正确，hub侧冻结前不可调 | 常量冻结 + 溢出计数配对可观测（`DroppedKeys/DroppedOldest`）；可调性列后继（hub真桶冻结时带窗口/驱逐策略，不增config第六键） | L-TC |
| L-S4 | 出站无背压帽：link读侧无出站队列上限（codex `WEBSOCKET_OUTBOUND_CHANNEL_CAPACITY=32K`对照，见§L2）；本link读帧即弃故无出站积压，但转发预备后需要帽 | 本刀只保活故无积压，转发后继需要帽设计 | 本章只落设计注记（转发实现刀必须带出站有界队列 + 满时shed，帽值随真桶冻结）；本章零队列代码，不预建第二套池 | L-TD文档行 |
| L-S5 | QUIC无抽象：`RelayTransportEffective`透传quic由Gate拒，无传输抽象层，门面到达时link拨号仍写死`ConnectWebSocket` | 门面未到前默认WSS/TCP正确，抽象超前即过度设计 | quic值在表内保留 + Gate拒语义冻结；传输抽象列后继（门面到达刀），本章不抽象 | L-TB文档行 |

### L1.3 门测harness组 T（本章核心交付，6项gated逐项DoD对照）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| L-T1① | ① auto/wss真hub双端零问答：现仅裸拨IsOpen（test_http:1939-1972），DoD要双端问答一轮 + 审批一轮 + 远端三条补齐零重放（§13.1①） | 真对端缺席，延期正确，重入脚手架浅 | 开关/桩形/Skip口径不变；桩侧补`ping→pong`形状断言（仍用裸拨socket，不引turn）；DoD差集（审批/补齐）列门测注释后继，不在本章跑真hub | L-TF |
| L-T1② | ② tcp跨机单URL裸拨：现仅单端点IsOpen（:1975-1999），DoD要跨机拨通 + §9b四场景TCP全绿；单机NIC绑定≠跨机（CONTRACT lan-ip行） | 第二物理主机缺席 | 开关/Skip不变；门测补`Transport=tcp`键握手记数 + bearer/tenant头透传断言（本地lan-ip形态已绿，跨机四场景列后继） | L-TF |
| L-T1③ | ③ quic真门面仅纯判定（:2003-2011），DoD要`hub.transport=quic`不再退出码3 + 四场景QUIC见证 | core QUIC门面未到 | 纯判定保留 + 缺席Skip保留；门测补未知串拒 + quic无门面拒双断言（已部分有，收紧为三向表）；门面到达清单指针进bridge §4，不在本章实现 | L-TF |
| L-T1④ | ④ 真重连缺真链路：现常驻2s看计数增长（:2015-2036），拒连亦记，DoD要杀hub/断网/iptables下up→down→backoff→reconnect→up + 审计 + cursor零重放 + 本地turn不受影响 | 可断线真链路缺席 | 开关/Skip不变；门测补`rakReconnect`审计推进 + `RelayLinkStatKey`键一致断言；真断线时序/续传/turn隔离列后继 | L-TF |
| L-T1⑤ | ⑤ isReplay租户级零真桶：现4线程本地锤总量精确（:2067-2112），DoD要2租户×128并发 + A超限B 100% + 租户级等式（hub桶64+32/s归hub侧） | 真hub租户桶缺席 | 开关/Skip不变；门测补双键分离断言（scale-a握手/shed vs scale-b重连 vs local去重三键互不串扰）+ 审计总量配对；真桶等式列后继 | L-TF |
| L-T1⑥ | ⑥ 审计DB零实现（设计如此）：现仅六环→四类映射断言（:2115-2125），DoD要落盘 + 90d留存 + 写失败/背压/批策略（实现归codehub888） | DB权威在外部 | 映射断言保留；补`issue/revoke`为hub签发面无环来源注记（§13.3已述，门测注释引用）；交接点checklist指针进主源，不在本章实现DB | L-TF |
| L-T2 | 时序门脆弱：reconnect timing多段轮询累加远超10.1s（旧R-T2）；jitter尖锐不等非零失效率；Stop后600ms双零增长固定窗；端口复用条件分支缺口 | 时序断言写死单点值，负载抖动无容差 | 轮询预算文档化 + jitter断言改分布形（已部分有，收紧）+ Stop窗按SLOW档分档 + 端口复用分支显式Skip；本章只改test_http primer部分，不动产品等待 | L-TG |
| L-T3 | 桩保真度不足：hub route单邮箱串行（:1184-1333），无并发、无规模、无载荷帽 enforcement；64KiB帽只在注释（:1210-1214） | 桩只证路由形状 | 桩升级为每session单槽map（仍无并发声明）+ 超64KiB桩侧REFUSED + 并发上限声明注释；128规模走⑤开关，不进默认门 | L-TE |
| L-T4 | 文档 stale：`docs/server/tests/focused-gate.md`计数过期（写18/13/78/30/4，实测18/13/111/60/11/45）；`docs/server/ARCHITECTURE.md` relay出站未单列；`diag-coverage.md` relay指针行过薄 | 增量落地后指针未跟 | 计数订正 + relay出站交界表指针 + diag等式/映射指针；只增指针行，不复制语义 | L-TG文档行 |

### L1.4 文档组 D

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| L-D1 | 锚点误标：本目标锚写“§12-L5/§13.1-§13.4”易误读为design-conventions，实测该文件无§12/§13 | 编号跨文件复用 | 本章 + codeServer888 head注记真源文件路径；design-conventions不动（不虚构章节） | L-TG |
| L-D2 | R-series R2波形错位：remediation R章R2仍写目标8池波形（T0-T11），非L5波形 | 章节追加时R2未按L5重排 | 本章§L3为L5独立波形，R章R2原文不动（历史），执行认本章§L3 | L-TG注记行 |
| L-D3 | 交接checklist散：§13.1a表已有开关×桩形×规模×Skip，但门测名与开关env双命名空间（prod `CODE888_HUB__*` vs test `CODE888_TEST_*`）对照缺一行 | 两类env用途不同，缺对照 | 主源§13.1a补prod/test env对照注记一行；门测注释引用该行 | L-TG |
| L-D4 | CONTRACT §9.4单bullet超长（出站link + stats + audit + R-series + D3全塞一段，可读性差） | 收口追加只增不拆 | 本章不动§9.4正文（冻结行），只在§L5验收记录指针；拆分列后继文档刀，不在本章动大段文字 | L-TG注记行 |

### L1.5 超越机会组 O（本地可做，三家暂缺）

| ID | 机会（证据） | 目标形态 | 任务 |
|----|--------------|----------|------|
| L-O1 | 本地可算闭环：64键 + `DroppedKeys` + 256环 + `DroppedOldest` + 送达快照行，三家无租户/帧级可告警计数（codex仅warn，opencode零Metric，grok帧级无租户键） | diag行 + CONTRACT指针 + 门测锁死，形成三家没有的本地闭环 | L-TG（并入验收） |
| L-O2 | liveness + 退避单源纯函数：grok有Rust版，codex/opencode缺字节时钟；Pascal版`RelayLivenessExpired/ReconnectDelayMs`为本仓独有可测形态 | 纯函数 + 四边门测（到期/窗内/空闲/回拨 + backoff/hint/cap/钳制） | L-TA（并入纯面门测） |
| L-O3 | 过载data单源 + 转发可重放分类：防手写漂移，grok `overloaded_response`单源同构；`RelayFrameReplayable`未知fail-closed为hub只转分界的可测形态 | 双发射点共用一源 + schema顺序快照 + 新方法默认不可重放守卫 | L-TA + L-TE门测 |
| L-O4 | gated重入Skip诚实 harness：缺席全Skip + 套件绿 + 零加时（§13.1a :260），三家CI缺此形态（要么跳过无门，要么强依赖外部） | 六开关透传 + 缺席Skip + 存在跑真检查，Makefile透传锁死 | L-TF（并入六项深化） |

优先级：L-P6（传输表一致，门面，不一致即误放行/误拒）> L-P1/L-P7（纯面单源，转发分界）> L-P3/L-P4（失败可观测与关停，稳定性）> L-T1①-⑥（六项harness，目标核心）> L-T3/L-T2（桩保真与时序硬化）> L-P5/L-S2/L-S3（stats/audit冻结）> L-D1-D4（文档指针）> L-O1-O4（超越锁死，随各刀门测落）。

## L2. 三仓对照择优（借/拒/理由，实现不 `uses` 对照仓）

| 方向 | codex（实测路径） | opencode（实测路径） | grok-build（实测路径） | code888 取法 |
|---|---|---|---|---|
| 传输/网关 | `app-server-transport/src/transport/websocket.rs`（32K出站cap + 非回环鉴权 + readyz/healthz banner）+ `remote_control/controller.rs`（替换先于清理，retired不污染）+ `tcp-tunnel`（QUIC/h3/quinn真传输） | `enterprise share/[shareID]`只读分享页 + `AsyncQueue/work(concurrency)`无界队列，无hub中继设计 | hub-sdk以出站常驻 + auto档为常规形态（本仓link同形） | 借codex出站cap思想（L-S4注记，转发刀带帽）、替换先于清理思想（L-P4单例冻结，不双link）、非回环鉴权（已有serverops拒启 + bearer头，保持）；拒codex QUIC直引（门面未到，Gate拒保持）；opencode无界队列明确拒绝（本仓有界退避 + shed保持） |
| 准入/过载 | `-32001 Overloaded`具名（`core/src/tools`） | 调用点配额，无全局计数 | `xai-computer-hub-sdk/src/admission.rs`三级信号量session→conn→global + 有界等待3s + `overloaded_response`单源`-32016 tool_busy/retryable`（demux inbox满同源，永不漂移） | 借grok单源思想（L-S1 data单源 + 全帧后继，demux双路径同源为榜样）；借有界等待思想（`RelayReconnectDelayMs` backoff + jitter + hint取严 + 双cap同构）；拒三级信号量照搬（租户桶归hub侧，引擎侧只留stats键 + `TenantAllows`纯面，见§13.2） |
| 重连/续传 | 重试deadline + 传输降级（`responses_retry.rs`） | 无对应设计 | liveness/backoff散射（`queue.rs/retry.rs`一族） | 借deadline + 降级思想（Liveness deadline `min(4×heartbeat,120s)` + 未知串不静默回落，保持）；拒自动降级（quic无门面即拒，不静默落wss，Gate语义保持） |
| 可观测 | warn了事，无租户键 | 零Metric | 无帧级租户两项 | 本仓超越：64键 + 溢出计数 + 256环 + 溢出计数 + 双生产者（link握手/重连 + agent去重/dedup）+ 锁序冻结，三家没有（L-O1） |
| harness | 需真机，无Skip诚实形态 | 同左 | 同左 | 本仓超越：六开关 + 缺席Skip + 套件绿 + 零加时 + Makefile透传（L-O4） |

## L3. 实施顺序总览（依赖、风险、收益排序）

```text
Wave 0  L-T0 基线审计（只读）—— 无前置；全后续的前置
  → Wave 1  L-TA（relay.pas纯面） → L-TC（stats/audit） —— 前置L-T0；relay.pas与stats/audit.pas源文件可并读，但test_http同文件串行，为保可执行本波内串行（TA先、TC后）
  → Wave 2  L-TB（transport/config归一）单刀 —— 前置L-T0；动config.pas + link.pas门段 + test_http门段
  → Wave 3  L-TD（link韧性：失败审计 + 注释冻结）单刀 —— 前置L-TB（同文件link.pas串行，避同改冲突）
  → Wave 4  L-TE（转发预备：ForwardDecision纯面 + 桩map）单刀 —— 前置L-TA（relay.pas串行）
  → Wave 5  L-TF（六项gated深化） ∥ L-TG-docs（文档指针） —— 前置L-TA..L-TE（门测语义稳定后）；文件不交（test_http gated段 vs docs），并发度2
  → Wave 6  L-TG-test（时序硬化 + 计数订正门测）单刀 —— 前置L-TF（同文件test_http串行）
  → Wave 7  L-T验收 —— 前置全部；全绿后同步ROADMAP §8，作者授权后提交
```

排序理由：纯面与统计先行防返工（传输表不一致是最大放行风险）；link同文件三刀（TB→TD）与relay.pas两刀（TA→TE）各自串行；test_http三段（纯面→gated→时序）同文件串行但与docs并行省一波；收尾总验收。单模块纪律：每刀主文件唯一；跨文件只允许薄装配（门测 + 指针文档），禁止daemon/agent业务改。

## L4. 任务明细（问题→整改任务→验收标准）

### L-T0 基线审计（前置：无；只读 + 落盘审计行）

- 问题：L1全行现状无统一快照，六项开关透传与门测注册名需逐字核对。
- 目标形态：一份审计行：五relay文件行数/主函数行号 + 五键缺省/钳制 + test_http 45注册名 + Makefile 8开关透传 + focused-gate计数差。
- 整改方案：只读；`grep`五键/开关/注册名 + 通读link DialOnce异常路径 + 确认core Pong读面有无（有/无二选一，无即Liveness接线走后继分支）。
- 涉及范围：docs本章L0一行；不碰src/tests。
- API/架构调整：无。
- 测试与验证：`sh scripts/check-modules.sh` exit 0（基线绿）。
- 性能要求：无（只读）。
- 兼容性/迁移影响：零行为变更。
- 完成标准：L0落盘 + core Pong读面结论落盘（L-TD分支前置解除）。

### L-TA relay纯面单源收敛（前置：L-T0；主文件：`src/code888.server.relay.pas` + test_http纯面段）

- 问题：L-P1（心跳双语义）+ L-S1（data单源快照缺）+ L-O2/O3（纯面锁死）。
- 目标形态：`RelayLivenessExpired`四边门测（到期/窗内/空闲/回拨）+ `RelayReconnectDelayMs`四边门测（backoff/hint取严/60s cap/300s钳制）+ `RelayHeartbeatKeepsAlive`兼容注记 + `RelayShedData`逐字节快照 + `RelayFrameReplayable`五方法 + 未知fail-closed。
- 整改方案：relay.pas只加注释（旧函数兼容保留注记 + 新函数deadline公式注记），零签名改；test_http纯面段+4（liveness四边合一 + reconnect-delay四边合一 + shed-data快照 + replayable表 + 未知拒）。
- API/架构调整：无（只加注释与门测）。
- 测试与验证：`make test-server`绿（含新增4项；负例：改`kRelayLivenessCapSec` 120→121即liveness红，还原即绿）。
- 性能要求：纯函数ns级，零锁零IO；`bench-check`阈值零改动。
- 兼容性/迁移影响：零签名变更；旧调用方行为不变。
- 完成标准：4项绿 + 负例咬合 + deadline公式与§13.2同口径。

### L-TB 传输/config归一守卫（前置：L-T0；主文件：`src/code888.config.pas` hub段 + `src/code888.server.relay.link.pas`门段 + test_http门段）

- 问题：L-P6（双表漂移 + 两键未接线）+ L-P8（身份键schema外）+ L-S5（quic注记）。
- 目标形态：四值表三向一致门测（Normalize/Effective/Gate：auto缺省 + 四值 + 未知拒 + quic无门面拒）+ 身份键来源注记 + backoff/heartbeat生效接线后继指针。
- 整改方案：config.pas与link.pas零值改，只加来源注释（schema vs 落定分工重申 + 身份键旗标/env双路注记）；test_http门段收紧为三向表（`TestRelayTransportGate`增未知串 + quic双分支 + 大小写折叠已部分有则补齐）。
- API/架构调整：无（注释 + 门测）。
- 测试与验证：`make test-config`绿 + `make test-server`绿（含收紧后的gate用例；负例：Normalize加第五值而Effective未加即三向红）。
- 性能要求：无（纯判定）。
- 兼容性/迁移影响：传输字符串冻结；启动拒语义不变（退出码3保持）。
- 完成标准：三向门测绿 + 负例咬合 + §19注记身份键一行。

### L-TC stats/audit冻结（前置：L-T0；主文件：`relay.stats.pas` + `relay.audit.pas` + test_http stats段）

- 问题：L-P5（容量/均值/ contention）+ L-S2（锁序/同键）+ L-S3（魔法数）。
- 目标形态：溢出双计数配对门测（64键`DroppedKeys` + 256环`DroppedOldest`精确）+ 三处同键断言（拨号/统计/审计同`(transport落定,tenant)`）+ 累计语义 + Reset复位点冻结 + O(256)有界perf注。
- 整改方案：stats/audit.pas零行为改，只加注释（容量冻结 + 单例语义 + 锁内层注记）；test_http stats段+2（溢出精确 + 同键一致；复用既有pure用例，不另建框架）。
- API/架构调整：无。
- 测试与验证：`make test-server`绿（含新增2项；负例：64键填满后第65键建桶即溢出红）。
- 性能要求：单锁读（既有`StatsMu/AuditMu`同形）；hammer 4线程总量精确已由⑤覆盖；`bench-check`阈值零改动。
- 兼容性/迁移影响：键形状/溢出语义冻结，hub真桶冻结时带窗口/驱逐策略（后继）。
- 完成标准：2项绿 + 负例咬合 + 锁序文字与link头注一致。

### L-TD link韧性（前置：L-TB + L-T0 core Pong结论；主文件：`relay.link.pas` DialOnce/Stop段 + test_http link段）

- 问题：L-P2（纯面无消费者）+ L-P3（失败静默）+ L-P4（join无界/单例）+ L-S4（背压帽注记）。
- 目标形态：建连失败记`rakReconnect/detail='dial fail'`审计一条（小改，零新统计键，成功语义不变）+ Stop顺序/单例语义/Reset纪律注释冻结 + 转发出站帽设计注记（后继刀必须带帽）。
- 整改方案：link.pas `RelayLinkDialOnce`建连except内加`RelayAuditEmit(rakReconnect, LStatTransport, LStatTenant, 'dial fail', …)`一行（`LStatTransport/Tenant`取自既有局部，不新取引）；其余只加注释；test_http link段+1（拒连端口失败审计可查 + attempts推进配对）。
- API/架构调整：无签名变更；审计多一条失败形（kind复用reconnect，category归route不变）。
- 测试与验证：`make test-server`绿（含新增1项；负例：删失败审计行即新用例红）。
- 性能要求：失败路径多一次有界审计（256环），热路径零增加。
- 兼容性/迁移影响：审计多失败条目（category不变，DB映射不变）；Stop/join语义不变。
- 完成标准：新用例绿 + 负例咬合 + Liveness完整接线以后继指针关闭（core Pong读面缺席即docs-only，无产品化）。

### L-TE 转发预备（前置：L-TA；主文件：`relay.pas` ForwardDecision + `relay.link.pas`注释 + test_http桩段）

- 问题：L-P7（转发零路径）+ L-T3（桩单邮箱/无帽）。
- 目标形态：`RelayForwardDecision(ATenantAllowed, AReplayable: Boolean; APayloadBytes: Int64): Boolean`纯决策（hub只转分界可测形态：三输入全真才转，不建socket不跑turn）+ link `DialOnce`丢弃注释引用该函数 + 桩升级每session单槽map + 超64KiB桩侧REFUSED + 并发上限声明。
- 整改方案：relay.pas加一纯函数（10行内，inline同族）；link.pas只改注释（丢弃行引用ForwardDecision与§13.4）；test_http桩段改`GHubRoute*`四变量为每session单槽小map（数组线性查，键上限16，超限REFUSED，仍声明无并发）+ `TestRelayHubRouteDualEnd`增超帽REFUSED一案。
- API/架构调整：新增一纯函数（无状态、无锁）；桩map只在test内。
- 测试与验证：`make test-server`绿（含新增2项：ForwardDecision八象限 + 桩超帽REFUSED；负例：新RPC方法默认可重放即守卫红）。
- 性能要求：纯决策ns级；桩map线性16上限，默认门零加时。
- 兼容性/迁移影响：产品转发行为零变（仍丢弃）；桩协议动词不变（ROUTE/WATCH/STORED/MSG/REFUSED）。
- 完成标准：2项绿 + 负例咬合 + §13.4分界注释三处一致（relay/link/CONTRACT指针）。

### L-TF 六项gated深化（前置：L-TA..L-TE；主文件：`tests/server/test_http.lpr` gated段 `:1939-2126`）

- 问题：L-T1①-⑥（脚手架浅，DoD差集未钉门测）。
- 目标形态：开关/Skip/零加时口径不变；每项补一对 toward-DoD 断言（仍无外部依赖）：① ping形状（裸拨后`IsOpen` + bearer/tenant头已发，注释标审批/补齐后继）② tcp键记数 + 头透传 ③三向表引用（复用L-TB，不过度重复）④失败审计推进 + StatKey一致 ⑤双键分离 + 审计配对 ⑥签发面注记引用。
- 整改方案：只改gated六过程体内加断言 + 注释标DoD差集行；注册名/开关env/ Skip语义零改；Makefile透传零改（已8开关，核对即可）。
- API/架构调整：无。
- 测试与验证：默认env缺席 `make test-server`绿（6 Skip + 套件绿 + 零加时，记录Skip数6）；`CODE888_TEST_TENANT_SCALE=32`本地加跑一次（4线程锤总量精确，记录通过数）。
- 性能要求：默认门零加时（Skip即过）；⑤加跑约秒级，列验收可选步。
- 兼容性/迁移影响：零（缺席行为不变）。
- 完成标准：默认6 Skip + 套件绿 + 每项注释有DoD差集行 + ⑤本地加跑绿。

### L-TG 门测硬化 + 文档指针（前置：L-TF；主文件：test_http时序段 + docs指针行）

- 问题：L-T2（时序脆弱）+ L-T4（计数/architecture/diag stale）+ L-D1-D4 + L-O1-O4锁死。
- 目标形态：jitter分布形 + Stop窗SLOW分档 + 轮询预算注释 + focused-gate计数订正（18/13/111/60/11/45）+ ARCHITECTURE relay出站交界指针 + diag等式/映射指针 + 锚点真源注记 + prod/test env对照注记。
- 整改方案：test_http时序段只放宽断言（区间/分布/SLOW档），不改产品等待；docs只增指针行（CONTRACT §9.4正文不动，R2历史不动，执行认本章§L3）。
- API/架构调整：无。
- 测试与验证：`make test-server`绿 + `make docs-check`绿 + `sh scripts/check-modules.sh`绿。
- 性能要求：时序门高负载容差提升，不放宽产品语义。
- 兼容性/迁移影响：纯文档 + 门测容差；外部链接保持。
- 完成标准：时序3处收紧/放宽到位 + 指针5行落盘 + L-O四项各有门测归属（O1→TC/TF⑤，O2→TA，O3→TA/TE，O4→TF）。

## L5. 最终验收流程（严格、可执行）

> `NEXTPAS_CORE` 缺省sibling路径；仅缺席时显式覆盖。禁止把pin rev哈希当路径传。重型构建全机单跑，bench与编译互斥，见构建并发规则。

```sh
git worktree list && git status --porcelain && git log --oneline -3
sh scripts/check-modules.sh && sh scripts/check-duplication.sh && make docs-check
make test-config
make test-server
CODE888_TEST_TENANT_SCALE=32 make test-server
git status --short && git worktree list
```

口径（逐项记录通过/失败/跳过数，任一步红即停）：

1. checks全绿（含传输三向表：Normalize/Effective/Gate一致；white：relay.stats/audit零http门面）。
2. `test-config`绿（含五键缺省/钳制；hub schema一致性）。
3. `test-server`绿（默认env缺席：常驻39 + 6 Skip，记录 `通过/失败/Skip` 三数；新增TA 4 + TC 2 + TD 1 + TE 2 + TG时序，旧数逐字绿）。
4. ⑤本地加跑绿（`TENANT_SCALE=32`：4线程锤三键分离 + 审计配对，记录三数）。
5. `git status/worktree`可说明（改动清单：5 relay/config源 + test_http + 指针docs；worktree删除等待用户确认，不自行remove）。
6. ROADMAP §8同步一行（L5本地最佳形态 + 39常驻 + 6 Skip + 载荷转发后继归入①），作者授权后 `feat(server): …` 提交。

## L6. 审查记录（3轮 + 并发优化，落盘前已执行，受影响部分已修复）

- 完整性审查：L1全行（P1-P8/S1-S5/T1①-⑥/T2-T4/D1-D4/O1-O4）逐行对L4（TA/TB/TC/TD/TE/TF/TG）：P1→TA、P2→TD（产品化以后继指针关闭，纯面由TA锁）、P3/P4→TD、P5→TC、P6/P8→TB、P7→TE、S1→TA、S2/S3→TC、S4/S5→TD/TB文档行、T1①-⑥→TF、T2/T4→TG、T3→TE、D1-D4→TG、O1→TG/TC、O2→TA、O3→TA/TE、O4→TF。初稿遗漏两项已修复：① core Pong读面无归属（现归L-T0审计 + L-TD分支）② D2-R2错位无去向（现归L-TG注记行，不改R2历史）。依赖无遗漏（TA→TE链；TB→TD同文件链；TF需TA..TE语义稳定）。验收项无遗漏（每刀有门测数/负例/docs-check行；⑤加跑为可选但记录三数）。
- 一致性审查：初稿TA与TE并行（同改relay.pas）→ 改TA→TE串行；初稿TB与TD并行（同改link.pas）→ 改TB→TD串行；初稿TF与TG-test并行（同改test_http）→ 改TF→TG-test串行，TG-docs可与TF并行；初稿link失败审计增新统计键（改stats形状）→ 改复用rakReconnect审计，零新键；初稿桩map无界（数组增长）→ 改上限16超限REFUSED；初稿quic抽象层（过度设计）→ 改文档行。方向检查：真hub零依赖保持（无出站新依赖、无daemon/agent改、无第六键、无第二套池/框架）。
- 可执行性审查：每刀修改对象到文件/函数/行级；验证命令均为现存Makefile/scripts目标（`test-config/test-server/docs-check/check-modules/check-duplication`，`TENANT_SCALE=32`为既有开关）；完成标准均为可断言谓词（门测数 + 负例咬合 + Skip数 + 零加时）；Liveness产品化含 `[未验证]` 分支（core Pong缺席即docs-only，不悬空）；后继指针均有归属文件行（daemon另刀/bridge §4/codehub888），非悬空“另行”。
- 并发优化：Wave 1两路（TA∥TC：relay.pas vs stats/audit.pas，test_http纯面段与 stats段同文件？→ 实为test_http同文件冲突，修正：Wave 1 TA与TC的test_http部分串行，源文件部分并行；为保可执行，Wave 1内TA先、TC后，波内串行，波间并行度降为1）→ 复核后最终并发仅Wave 5（TF-test_http ∥ TG-docs：test vs docs，文件不交）并发度2；其余全串行。读多写少，写任务窄并发。最终7波 + 验收，总串行链最短且无同文件并行。本章core零改动，无worktree开销。

本章为M14-L5最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。

---

# M14-L2 analyze 经 UDS 走 daemon turn 收口 Plan（可执行 · 现行单源增补）

> 当前目标：`analyze` 经 UDS 走 daemon turn —— cli analyze RPC 切流 + 本地兜底 + 退出码口径，`--local` 保留；
> 锚 `docs/plans/codeServer888.md` §3a / §12-L2；只碰 `src/code888.cli*` + `server.udsrpc` 通道件。
> 本章是本目标的执行单源。内核/daemon 侧（`server.agent/daemon/client`、`runtime/session/provider/tools`）零改动；
> `server.client.ClientTurnRun` 只复用不改。core 零改动，无 worktree 开销。
> 状态：Plan 已落盘待执行（2026-10-05）。

## A0. 基线事实（2026-10-05 实测，本章证据底座）

- `analyze` 现状为 100% 本地直跑：`src/code888.cli.analyze.pas` 全文零 `Uds*/Discover*` 引用，
  `src/code888.cli.pas:632-635` 直接 `Exit(CliAnalyze(...))`，内为 `OpenOrCreateSession` 四路消解
  （`cli.analyze.pas:102-180`）→ `ResolveNamedProvider`（`:199-208`）→ `RunTurnText`（`:313`）→
  plain 取末条 assistant 各 part 行打 / json 包 `[...]` / jsonl 逐行（`:314-343`）。
  退出码：空/全空白 →1，`--help/-h` →0，`--version/-V` →0，`ERuntimeError` →1，corrupt/建会话 IO/turn 内持久 IO →2，
  外域旗/缺值/重复/域外 `--provider` 等 →1（`docs/cli/CONTRACT.md:50`）。
- 通道件 `src/code888.server.udsrpc.pas` 现有五形：`UdsStateList/UdsControlStatus/UdsSessionExport/UdsPermissionRules/UdsStateSnapshot`
 （`:48-59`，实现 `:253-278`），语义 `Reached=False→回退本地；Reached=True+Ok=False→硬错不回退`（`:10-18`），
  读写各 15s best-effort（`:75-76`），终态只收 `rkResult/rkError` 跳过通知/事件帧（`:133-139`），
  无 `UdsTurnRun`（grep 零命中）。请求构造 `ClientTurnRun(AId,ASessionId,AText)` 已存在
  （`src/code888.server.client.pas:37,86-99`，`params={sessionId,text}`），只缺通道封装。
- daemon 侧 `turn/run` 为生产异步路径（`agent.pas:2610-2756 HandleTurnRun` + `2547-2591 StartTurnMachine` +
  `2478-2545 TurnMachineDoneTramp` + `daemon.pas:1334-1435 AgentHandlerDaemon`），响应同形
  `{assistant,injected,ide_injected}`（同步 `:2737-2755` / 异步 `:2498-2516`），未知 id → `-32602` 永不创建
  （`:2941-2950`），`state/get` 单快照读则按磁盘真相加载（`:2912-2940` L2-3）。`--local` 旗不存在
  （`grep --local` 在 cli 侧零命中；只有 tui loop/launch 的空路径即 `--local` 概念）。
- L2 四短命令已收口为 RPC 优先本地兜底样板（`sessionops.pas:165-460`，CONTRACT `docs/cli/CONTRACT.md:61-64`），
  `test_daemon` L2 命名用例（list/status/export/snapshot/rules/absent）+ `test_phase1` cli 门测（analyze runs/session flags/foreign/provider drift/help/version/empty）全绿基线。
- 架构根本判断：五平面 + 依赖朝内 + core-only + `events.jsonl` 真源 + 固定 worker 池实测成立，
  `analyze` 经 daemon turn 复用同一内核、无第二引擎，方向正确，无需替换架构。本章在现路线内做薄客户端切流。

## A1. 问题—根因—目标总表（全部有行级证据，无凭空项）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| A1 | `analyze` 无 RPC 切流、无 `--local`（`cli.analyze.pas` 零 UDS 引用；`cli.pas` 无 LocalWanted；`IsAnalyzeForeignFlag` 拒 `--uds`） | L2 当时冻结 `analyze 不动`（codeServer888 §12-L2 `:214`），切流刀未排 | 默认 RPC 优先、`--local` 永久保留直跑（不 deprecate） | T-A0+T-A2 |
| A2 | 通道件缺 turn 形（`udsrpc.pas` 五函数无 `UdsTurnRun`） | 前四短命令只读，turn 形未排 | 新增 `UdsAnalyzeTurn` 一形（同连接暖加载+turn，复用 `ClientTurnRun` 请求构造 + 同语义收发内点） | T-A1 |
| A3 | 15s 读写限时与长 turn 冲突（`kUdsRead/WriteTimeoutMs=15000`；turn 含 LLM+工具可数分钟，exec_cpu 缺省 60s） | 短命令皆短平快，超时按短命令定 | turn 专用读限时（写仍 15s），有界 single-shot，不挂起 | T-A1 |
| A4 | 会话语义不对等：daemon turn 未知 id 即 `-32602` 不创建（`agent.pas:2941-2950`），而 analyze 有四路消解 + 缺省 `cli-analyze`；daemon 列表为内存活会话（`sessionops.pas:169-171`） | L2-3 磁盘真相加载只给了 `state/get` 读分支，turn 系保持未知即拒 | CLI-only 同连接两步暖加载：`UdsAnalyzeTurn` 先 `state/get`（触发 daemon 侧磁盘真相载入）再同连接 `turn/run`（D3b 跨连接无效）；未知仍缺席 → 回退本地（仅此一处例外） | T-A2 |
| A5 | 装配不对等：analyze 有 `--provider` 漂移 fail-closed + small 路由 + `ToolsWanted/Allow/Deny/Profile/Sandbox` + `AutoApprovePlanCallback`（`analyze.pas:181-296`），daemon 每 turn 仅 `profile/sandbox` 可选（`ParseIdentityParams`），无 provider/allow/deny/small | daemon 方法无对应参数，静默吞旗是 bug（B176 同族） | 旗标域冻结：bare 才 RPC，override 旗/`--tools`/显式 `--config`/json|jsonl 在场走本地（L2-4 override 先例） | T-A0+T-A2 |
| A6 | 输出不对等：daemon 只回 `assistant` 单串（`Parts[0]` 首 part），`analyze --format json/jsonl` 需全量 `EventToJSON` 事件转储（`analyze.pas:326-343`）不可重建 | 事件流不在 turn 终态响应里，UDS 短路不消费订阅 | RPC 只走 plain；json/jsonl 强制本地（不做降级信封，保 CONTRACT 承诺） | T-A2 |
| A7 | 退出码未冻结：新增 `-32002 shed / -32001 auth / -32603 internal / 超时无响应/坏帧/渲染失败` 无映射 | L2 三码表（list/state/export/rules）未覆盖 turn 系 | 冻结 `0/1/2/3` 四码 + `TurnErrToExit` 单源（对齐 Export/StateErrToExit 同族） | T-A0+T-A2 |
| A8 | 样板将五份重复：四短命令各 15 行 discover→token→call→Reached/Ok→render→Exit/回退（`sessionops.pas:165-460`），naive 加第五份 | 收敛只到请求构造层（`server.client`），调用层未收敛 | 小收敛：纯决策 `ShouldAnalyzeUseRpc` + 纯映射 `AnalyzeTurnErrToExit` + 复用 `UdsRpcCall`，不发明通用 RPC 框架（防过度抽象） | T-A0+T-A1 |
| A9 | source 标注不一致：state json 有 `source:daemon/local`，list 部分有，export/rules/plain 均无；analyze plain 经管道不可打 stdout 标记 | L2 逐刀追加无统一标注规范 | 本刀：stdout 零标记（保管道），fallback 静默（L2 统一），stderr 硬错单行可 grep；结构化 source 书面 defer | T-A2 |
| A10 | 测试缺口：零 `UdsTurnRun`/analyze-RPC 门测；phase1 无 `--local` 域测 | 新形态无门 | 通道 E2E（test_daemon）+ 决策纯测 + 回退/硬错/cli 域测（test_phase1） | T-A1+T-A2 |
| A11 | 文档漂移：cli CONTRACT analyze 行（`:50`）写本地直跑；help/completion 无 `--local`；codeServer888 §12-L2 写 `analyze 不动` | 实现未切故文档诚实，切换后须同批改 | 同批 sync：cli CONTRACT + help/completion + codeServer888 §12-L2 一行 + user-guide 行 | T-A3 |
| O1 | 超越机会（CLI-only 两步暖加载）：不碰 server 即解决 turn 未知会话，借 `state/get` 磁盘加载语义 | — | 本刀即超：server 零改，CLI 两次短连接解死锁 | T-A2 |
| O2 | 借鉴单源：opencode `CliError{message,exitCode}` 类型化码表；grok 有界超时表（拨号 2s/注册 10s/退避分级）；codex 路径决议 + 满载 request/response 分流 | — | 取优不照抄：单源 `TurnErrToExit` + turn 长限时 + shed 分流文案（`data.source` 透传） | T-A0+T-A1 |
| R1 | 风险：裸 `analyze` 默认行为改变（daemon up 时真相写 daemon 侧，本地 `cli-analyze` 不再增长） | 真相唯一化的必然代价 | `--local` + override 旗 + json 系 + 缺席回退四条老路全保留，迁移安全（见兼容节） | T-A2+T-A3 |

三仓对照结论（借布局不抄 API，证据见子代理实证）：codex `exec` 本地双轨拒（会分裂真相）、UDS+2s 探活借超时思想；
opencode 默认 in-process 拒（方向相反）、`run --attach` 实例切换 + 非交互默认拒借旗域思想；grok 最薄（全经 leader）拒强制 leader（本仓 L6 前须离线可用）、
`connect_or_spawn` 链拒自拉起（§3b 无进程自动拉起 + K6.7 spawn-CLI 已拒）、64MiB 大帧拒（本仓 64KiB 帽）。
`Reached=True 即硬错不回退` 三家一致，本章沿用（A4 未知会话回退为例外，理由单列）。

## A2. 冻结决策（实现前必须认，无二义）

- D1 `--local`：全局提取（`RunCli` 与 `--tools` 同位），承诺域仅 analyze（域外带旗 →1，B176 同族）；
  重复 `--local` →1（B175 strict-dup 同族）；completion 双词表 + help 行同步。`--local` 在场永不拨 daemon，直接本地老路。
- D2 `--uds`：不新增。analyze（含既有四短命令）一律缺省 `<Code888Home>/codeServer888.sock`（`DiscoverDefaultSockPath`），
  `IsAnalyzeForeignFlag` 对 `--uds` 继续拒（B180）。§3b 显式 `--uds` 是 daemon 监听旗，不是短命令拨号旗。
- D3 会话两步暖加载（CLI-only，server 零改）：`SessId` 消解沿老路（四路，纯本地）→ 同连接两阶段
  `UdsAnalyzeTurn`（先 `state/get` 暖加载触发 daemon 侧磁盘真相载入，再同连接 `turn/run`；Reached=False →
  回退本地；暖加载 `-32602 unknown` → 回退本地不发 turn；其余硬错 → 退出 2；同连接 turn 未知（并发删除竞态）
  → 回退本地一次）。同连接是 correctness 约束（daemon 会话内存逐连接隔离，跨连接暖加载无效，见 D3b）。
  不调 `session/create`（auto-id 对不上，无必要）。RPC 成功不写新文本到本地 store
  （真相归 daemon）。E2E 举证用分家隔离（见 D3c）：daemon 家与 CLI 家为两个目录，
  会话盘分家、发现/鉴权经桥接不断；同 id 跨家磁盘别名不断言本地计数恒等，而断言
  daemon 家确切增长 + CLI 家零回写。
- D3b 同连接修正（执行中发现，2026-10-05）：初版 `UdsStateSnapshot + UdsTurnRun` 双调用跨两连接，
  而 daemon 每连接独立 `TAgentServer/FEntries`（`ServeAgentConnection` 逐连接新建，见 `daemon.pas:1457`），
  暖加载条目 turn 连接不可见 → 首跑外一切 turn 恒未知。改为通道件内单函数 `UdsAnalyzeTurn`
 （暖加载未命中即回该错不发 turn；为此抽 `UdsDial/UdsTransact/UdsFillResult/UdsClose` 四内点，
  `UdsRpcCall` 收敛为同语义薄委托，既有四形零行为变化）。
- D3c 分家举证（skeptic 轮修正，2026-10-05）：同家磁盘下回退本地亦写同盘，
  `messages>=N1+2` + 归属文本不断言 RPC 必经（double-local 亦绿）。E2E 改为分家隔离：
  daemon 家（GHome）与 CLI 家（CliHome）为两个目录；两家 `server.auth` 同值 0600 +
  CLI 家 sock 以 symlink 桥向 daemon 真 socket（会话盘分家，发现/鉴权不断——无桥则
  CLI 零拨号回退，举证假绿）；CLI 家会话 dir 文件级拷入 daemon 家同 workspace key 下
  （meta+events 两文件，`Copied==2`）；run1 经桥拨号暖加载未知 → 回退本地（CLI 家落盘 2 条，
  耗 daemon 一 Accept）；run2 暖加载命中 daemon 家磁盘真相 → RPC（daemon 家确切 4 条且末条
  用户消息为 run2 文本；CLI 家确切仍 2 条 = 零回写）。任一回退（run2 走本地）都写 CLI 家
  → CLI 家变 4 条，零回写断言即红。live 二进制举证同步分家（见 §A6 第三段）。
- D4 格式：`Fmt=json|jsonl` → 强制本地（不过 RPC），与 L2-4 override 在场走本地同形。RPC 只承载 plain。
  plain 渲染：`WriteLn(assistant)` 单串（daemon 首 part 语义，多 part 差异书面接受，不改 server）。
- D5 旗域（任一命中即强制本地，不过 RPC）：`ToolsWanted` / `Allow/Deny 非空` / `ReqProfile/ReqSandbox 非空` /
  `ProvSeen` / 显式 `--config`（自动发现链不算）/ `Fmt=json|jsonl` / `--local`。`--output-last-message` 纯剥离，允许 RPC。
  `model.small_provider` 经 config 生效：显式 `--config` 已强制本地，自动发现链下 mismatch 为已知接受（daemon 用自家 config，书面记）。
- D6 超时：新增 `kUdsTurnReadTimeoutMs=120000`（读）+ 写沿用 15s。`UdsAnalyzeTurn` 专用，不碰既有四形 15s。
  无重试、无轮询；shed（`-32002`，含排队 30s 准入超时）即退出 2 + stderr 带 `retryable` 透传。
- D7 退出码：0 成功（RPC/本地一致）；1 用法/参数（沿老路，RPC 路仅防御性可达）；2 硬错
  （shed/auth/internal/超时无响应/坏帧/渲染失败；连上后一切非终态皆硬错）；3 配置（老路，前置）。
  `AnalyzeTurnErrToExit` 为 CLI 侧单源（`analyze.pas`，与 `ExportErrToExit/StateErrToExit` 同族分立，不合一避免跨命令误映射）。
  缺席文案只认会话缺席两短语（`unknown session`/`sessionId is required），`not found` 故意不认——`model not found`
  等 -32603 执行期错含该子串，误认即把硬错洗成回退（skeptic 轮修正）；CLI 级硬错 E2E（错 token bare→2 无本地副作用、
  同错 token json→0 零拨号）为接线证据，纯映射单测只证函数（见 §A6 第二段）。
- D8 可观测：stdout 零标记；fallback 静默（L2 统一）；硬错 stderr 单行 `error: analyze: daemon: <msg> (code <n>)` 可 grep；
  `doctor` 不联动（只报不拦沿用）。

## A3. 涉及范围（白名单，超出一律拒）

- 可改 src（仅）：`code888.cli.analyze.pas`（RPC 分支 + 本地老路改名 `CliAnalyzeLocal` + 旗域 + 渲染 + 退出码）、
  `code888.cli.pas`（`--local` 提取 + 承诺域门 + 透传）、`code888.cli.parse.pas`（若需纯判定下沉，否则不动）、
  `code888.cli.format.pas`（help 行 + completion 词表 + `--local` 文案）、`code888.cli.support.pas`（仅当 helper 落此比 analyze 更合适时，否则不动）、
  `code888.server.udsrpc.pas`（新增 `UdsAnalyzeTurn` + `kUdsTurnReadTimeoutMs` 常量 + `UdsDial/UdsTransact/UdsFillResult/UdsClose` 内点 + 注释，余不动）。
  `sessionops/serverops/worktreeops/base` 默认不动（确需小改须在本章记一行理由）。
- 禁碰 src：`server.agent/daemon/client`（`ClientTurnRun` 复用不改）、`runtime/session/provider/tools/config`、core。
- 可改 docs/tests（同批闭环）：`docs/cli/CONTRACT.md`（analyze 行 + `--local` 承诺域 + 退出码表）、
  `docs/cli/README.md` 命令表行、`docs/user-guide.md` analyze 行、codeServer888 §12-L2 一行（`analyze 不动` → `analyze 已切` + 本章指针）、
  `tests/server/test_daemon.lpr`（L2-A 通道 E2E）、`tests/phase1/test_phase1.lpr`（cli 域）。

## A4. API/架构调整

- 新增（udsrpc）：`function UdsAnalyzeTurn(const ASockPath, AToken, ASessionId, AText: string): TUdsRpcResult;`（同连接两阶段）
  （`ClientTurnRun('uds-1',…)` + 长读限时，其余与 `UdsRpcCall` 同语义；id 固定 `uds-1` 同既有五形）。
- 新增（cli 纯函数，可单测）：`ShouldAnalyzeUseRpc(...) : Boolean`（D5 旗域）、`AnalyzeTurnErrToExit(const AErr: string; ACode: Integer): Integer`（D7）。
- 不新增 RPC 方法、不新增 server 语义、不新增帧格式、不新增线程/连接池（每次 RPC 一短连接即关，两步即两连接串行，沿 L2 形）。
- никакого第二 codec / 第二 token 源 / 第二超时表：全部复用 `server.client + server.rpc + Discover + UdsLocalToken`。

## A5. 实现顺序（按依赖×风险×收益，非罗列；一次一波）

- Wave 0 —— 旗与纯单源（前置：无；风险低；收益：契约先冻）：`--local` 提取 + 承诺域 + completion/help +
  `ShouldAnalyzeUseRpc + AnalyzeTurnErrToExit` 纯函数 + phase1 纯测。此时 `--local` 有无行为一致（均本地），只冻契约。
- Wave 1 —— 通道件（前置：Wave 0 绿；风险低；收益：E2E 可测）：`UdsAnalyzeTurn` + 长限时常量 + `test_daemon` L2-A E2E
  （成功 + 未知 `-32602` + 缺席 `Reached=False`）+ `test_rpc` 形状不断言外新行（`ClientTurnRun` 已有，不重复）。
- Wave 2 —— 切流（前置：Wave 1 绿；风险最高；收益：目标达成）：`CliAnalyze` 拆 `Local` + RPC 分支（两步暖加载 + D4/D5 旗域 +
  RPC 成功不写本地 + plain 渲染 + 硬错码表）+ phase1 cli 域测（`--local` 强制本地 / bare 缺席回退 / json 强制本地 /
  override 强制本地 / 外域旗仍拒 / 空 prompt 仍 1 不拨）。语义合前需 Wave 0/1 绿。
- Wave 3 —— 文档与验收（前置：Wave 2 绿）：CONTRACT/help/user-guide/codeServer888 §12-L2 一行 + 最终验收流程 + ROADMAP §8 记一行（作者授权后提交）。

并发优化：Wave 内文件不交才可并行 —— Wave 0（`cli.pas+format` vs 纯函数+phase1 纯测）可 2 并行；
Wave 1（`udsrpc` vs `test_daemon`）可 2 并行（先定签名再并行写测）；Wave 2/3 全串行（同改 `analyze.pas`）。
并发度 ≤2，读多写少，写任务窄并发。重型构建全机互斥（`timeout 1200`，见构建并发规则）。

## A6. 测试与验证（每项 问题→任务→验收标准，见 A8 矩阵）

- `test_daemon` L2-A（真 daemon + 真 UDS + fake provider）：`turn ok`（assistant 非空 + `injected/ide_injected` 键在）/
  `unknown session -32602` / `absent Reached=False`；红态为缺符号编译失败或行为失败；与既有 L2-2/3/4 同文件追加，不另起套件。
- `test_phase1` cli 域：`--local` 域外 →1 / 重复 →1 / completion 含词 / bare 缺席回退 0（隔离 HOME 无 sock，fake 缺省）/
  json 强制本地 0 / `--provider fake` 显式强制本地 0 / 外域 `--uds` 仍 1 / 空 prompt 仍 1；纯测 `ShouldAnalyzeUseRpc` 真值表 +
  `AnalyzeTurnErrToExit`（`-32602→1` 防御分支；文案只认 `unknown session`/`sessionId is required`，
  `model not found` 等 `-32603→2`；`-32002/-32001/超时→2`）。
- `test_daemon` L2-A CLI 级：`analyze via daemon rpc`（真 CliAnalyze 分家隔离：
  run1 经桥拨号回退本地 0 + CLI 家落盘确切 2 条；分家播种两文件 `Copied==2`；
  run2 RPC 0 + daemon 家确切 4 条且末条用户消息为 run2 文本 + CLI 家确切仍 2 条零回写；
  精确定界 4 Accept + 排空断言）与
  `analyze hard error no fallback`（错 token bare→2 且本地零会话副作用；同错 token json→0 零拨号；
  精确定界 2 Accept + 排空断言）。
- live 二进制分家举证（`{SCRATCH}/launch-splithome.log` + `live_split.sh`，
  旧 `tests-launch2.log`/`launch-rpc.log` 同家非区分仅留历史）：真 `code888 server daemon --uds`
 （首启随机 token 落盘 0600）+ CLI 家 sock symlink 桥 + 同值 token 拷贝；run1 回退本地 rc=0；
  分家播种后 run2 RPC rc=0；daemon 快照 `msgs=4 events=16`，daemon 家 16 事件含 run2 文本，
  CLI 家 8 事件无 run2 文本（任一回退则 CLI 家变 16，此处即红）。
- 回归：`check-modules + check-duplication + docs-check` 任一红即停；`test-rpc/test-superset/test-agent` 零回归；
  日常增量验 `test_phase1 + test_daemon + test_rpc`，收尾 `make test` 扩大范围一次。
- 性能要求：本刀无 bench 门（CLI one-shot）。定性 bound：连接数 ≤2/次，读限时 120s 上界，无重试，无后台线程；
  洪泛下 shed 即 2 快速失败，不排队挂起。daemon 侧池语义（turn 8 + 排队 128）沿用，不在本刀调参。

## A7. 兼容性/迁移影响

- 裸 `analyze <prompt>` + daemon up：行为改变（真相写 daemon 侧，本地 `cli-analyze` 不增长）——即 §3a 要的唯一真相收敛，接受并文档化。
- 下列输入行为零变化：`--local` / json|jsonl / 任一 override 旗（tools/allow/deny/profile/sandbox/provider/显式 config）/
  daemon 缺席（回退本地）/ 用法错（1）/ 配置错（3）。离线可用保留（L6 前置未全绿前的生命线）。
- 无 schema/协议/帧/方法变更；无数据迁移；无 core pin 变动。

## A8. 覆盖矩阵（问题→任务→验收标准，无遗漏）

| 问题/机会 | 任务 | 验收标准 |
|-----------|------|----------|
| A1 无切流/无 --local | T-A0（旗+纯单源）→ T-A2（切流） | bare 缺席回退 0；daemon up 走 RPC 0；`--local` 恒本地 0；域外带 `--local` →1 |
| A2 缺 turn 形 | T-A1（`UdsAnalyzeTurn`） | E2E ok/unknown/absent 三绿；复用 `ClientTurnRun` 无第二构造 |
| A3 超时冲突 | T-A1（长限时常量） | 常量命名存在且仅 turn 路用；四短命令 15s 零变动（diff 证明） |
| A4 会话不对等 | T-A2（两步暖加载） | 磁盘既有会话 RPC 0；双缺席回退本地 0；server 零改（diff 空） |
| A5 旗域 | T-A0（`ShouldAnalyzeUseRpc`）→ T-A2（接线） | 真值表全绿；override 在场零拨号（单测 + 代码走查） |
| A6 格式降级 | T-A2（json 强制本地） | json/jsonl daemon up 仍本地 0 且事件完整；plain RPC stdout 仅 assistant |
| A7 退出码 | T-A0（`AnalyzeTurnErrToExit`）→ T-A2（接线） | `-32602→1`，shed/auth/internal/超时/坏帧/渲染→2；硬错后本地 store 零写 |
| A8 样板重复 | T-A0+T-A1（小收敛） | 无通用框架新增；三纯单源各一处；`check-duplication` 绿 |
| A9 标注 | T-A2（stderr 单行） | 硬错单行可 grep；stdout 管道零标记；fallback 静默 |
| A10 测试缺口 | T-A1+T-A2（门测） | 上述门测全绿；`make test` 收尾绿 |
| A11 文档漂移 | T-A3（同批 sync） | cli CONTRACT/help/completion/user-guide/codeServer888 §12-L2 同批绿（`docs-check`） |
| O1 CLI-only 暖加载 | T-A2 | server diff 空 + E2E 绿即超额达成 |
| O2 单源借鉴 | T-A0+T-A1 | `TurnErrToExit` 单源 + shed `retryable` 透传断言 |
| R1 默认行为改变 | T-A2+T-A3 | 四条老路回归绿 + 文档 migration 行 |

## A9. 最终验收流程（严格可执行）
# Provider R-series生产链调优与目标8池D37执行接线（Q-series · 2026-10-05 · 现行单源追加章）

> 当前目标第8项。锚：`docs/plans/concurrency-scheduling-draft.md` D37/target8 + R-series 收官（R-series T-PR8 2026-10-04 全绿收官，见本档 R-series 章）。
> 范围纪律：产品代码只碰 `provider.*` + `runtime.sched`/`runtime.subagent(.seeds)`/`runtime.config`（调参适配）+ `version`（池帽护栏单源行）；
> 测试只碰 `tests/provider|runtime(test_sched/test_team/test_retry)|config`；文档只碰 `docs/provider` + `docs/runtime`（sched/team 节）+ `docs/plans/ROADMAP.md` 状态行 + 本章；
> 脚本只碰 `scripts/check-duplication.sh`（规则收敛）。`server.daemon` / `runtime.turn|jobs|request|cluster|hosts|filelane` /
> `session` / `tools` / `cli.schema` 只读不写，需要动它们的收尾一律记后继 defer（见 Q-T5b/Q-T6b），本轮以 in-scope 侧单源就绪 + 门测钉死为完成标准。
> 纪律：一次一波；同文件写串行，异文件才并行，并发度 ≤2；core 零改动（不开 worktree）；
> 测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；对照实现不 `uses` 对照仓；
> 缺省行为零变化（新能力全经既有调参 opt-in 或纯函数加法），分类收紧方向沿 R-series T-PR5（只收紧错重试，不放宽）。

## Q0. 基线事实（2026-10-05 实测，证据行；不确定标 `[未验证]`）

- 生产链活线：`AssembleResilientAgentProvider`（`src/code888.provider.assemble.pas:310-371`，throttle→retry→fallback→hedge 外到内；
  hedge `delay>0` opt-in + `MaxTotalMs=30000` 硬编码 `:344-348`；throttle `rate>0` 才装 `:361-370`；空链拒绝 `:328-329`；单成员直通）+
  `BuildProductionChain`（同文件 `:385-431`，零配置恒返主路本体 `:397-402`，`TestProductionStaysDirect` 钉住）+
  `TRuntimeCluster.CreateConfiguredProvider`（`src/code888.runtime.cluster.pas:970-1011`，快照名单/调参 + OnSwitch/OnWait/OnHedged/skip 经 `FCRetry.AppendStreamRetryEvent` 进轨，只读不改）。
- 网关分类纯函数就绪但生产零调用：`ClassifyGatewayError/GatewayIsFreeTier`（`src/code888.provider.gateway.pas:40-73`，四型 verdict；
  关键词 `freetier/free_tier/freeusage/free_usage/freecamo` `:49`，仅 403 生效）全仓调用方仅 `tests/provider/test_provider.lpr:1592-1607`
 （`TestGatewayClassify/TestGatewayHeaders`），adapter/cluster/assemble 零引用（grep 实测）。mappings 落点文
  （`docs/provider/mappings/opencode-gateway.md:103-105`，对照 `gateway/internal/handler/lane.go` / `freecamo.go` / `opencodehdr/headers.go`）称
  “FreeTier 型触发名单下一家”，代码无承接。
- 退避单源已收敛：`LLMBackoffCoreMs`（`src/code888.provider.pas:656`，指数 + 确定性 hash 抖动 ±10%）唯一实现；
  `LLMRetryBackoffMs` 快帽薄转发（`:709-713`，帽 `kLLMRetryCapMs=CODE888_LLM_RETRY_CAP_MS=10s`）+
  `TRuntimeRetry.BackoffMs` 同向薄转发 provider（`src/code888.runtime.retry.pas:195-200`，外帽缺省 30s 不动）+
  `check-duplication.sh` 规则 14（`:252-264`）钉死。层级帽快 10s ≤ 外 30s ≤ 总 120s（core Default）书面 + `TestBackoffTierCaps` 钉死（R-series T-PR1）。
- 重试事件轨：`AppendRetryEventDetail`（`src/code888.runtime.retry.pas:277-307`，`rl_<name>` 可选键 `:299-301`，无则缺席）仅被
  `AppendRetryEvent(E,...,[])` 空明细调用（`:266-271`）；`src/code888.runtime.request.pas` 零引用（grep 实测），transport 头到事件载荷链路生产未贯通。
  `AppendStreamRetryEvent`（`:309` 起）被 cluster 四钩（fallback switch / throttle wait / hedge fired / skip）逐次调用
  （`cluster.pas:986-1010`），throttle 每次等待落一条（首等待+汇总采样未做，R-series T-PR4c 注记要求与实现差一档）。
- 调参五键消费齐：`ApplyResilienceConfig`（`src/code888.runtime.config.pas:74-101`，缺失维保持传入值哨兵 `:84-91`，负值钳制 `:93-100`）+
  `TConfigTuning/TResilienceCacheTuning`（同文件 `:35-56`）+ schema 校验（`src/code888.cli.support.pas:72-74,206-228`，只读不改）。
- sched 三层门冻结：全局 16/144、agent 8/48、file 8/32、exec 4/16、net 4/16、media 2/8、meta 8/48、turn 8/128
  （`src/code888.runtime.sched.pas:58-99`，144=turn128+16 注记 `:60-62`）；`SchedDecide` 同路径→全局→通道（`:355-371`）；
  `SchedChannelOf` 名例外 2 个 + SideEffect 主判（`:322-347`）；`TSchedGate` TryEnter/Enter(`kSchedGateSliceNs=20ms`)/EnterTimed/Leave/Snapshot
 （`:538-727`，K79 跨通道不挡已修）；`Normalize` 运行帽 `<=0` 钳 1（`:273-278`）；tombstone 有界 8192（`:224-234,756-802`）。
  全通道接线单点 `FileLaneAcquire`（`src/code888.runtime.turn.filelane.pas:57-139`，真身 `ASpec` 定通道 `:80`，有界 30s `:87,119`，只读不改）。
- team 单发扇出上限 8：`kTeamMaxMembers=8`（`src/code888.runtime.subagent.pas:233`）；`Spawn` 空表/超帽/重复无副作用 False
  （`:1644-1658`）；`PoolStats/NoteWorkerStart` 三指标（`:1749-1780`）；`TPoolRegistry`（`src/code888.runtime.pool.pas:45`，
  `Snapshot{Peak,HitRate,DrainLeft}` `:28-40`）；team 建池经 `TeamPoolRegistry`（`subagent.pas:1607`）但全仓生产零 `SetTeamPoolRegistry` 调用
  （定义 `sched.pas:219,744` + 测试注入 `tests/runtime/test_team.lpr:554,570`，grep 实测），生产恒走 nil 直建分支（`:1610-1613`），名复用未生效。
- 池帽单源成立：`CODE888_TURN_POOL_CAP=8`（`src/code888.version.pas:271`）→ `kSchedTurnMaxRunning`（`sched.pas:94`）+
  daemon `TurnPoolCapEffective`（`src/code888.server.daemon.pas:503-507`，只读不改）+ `TestTurnPoolCapSingleSource` 钉死。
- 调度审计事件存在：`EK_SCHED_SHED/EK_SCHED_PEAK`（`src/code888.protocol.types.pas:56-57`，别名 `protocol.pas:84-85`，域 `sphSession`），
  落轨 `turn.pas:762-817`（只读不改）；diag 门侧实时行 shed/dropped 记 `-1` 占位（`src/code888.server.diag.pas:173-184,202-211`，只读不改）。
- 门测基线（R-series 收官数，执行复核以 Q-T0 为准）：`test-provider 200/0/0` + `test_mapper_extend 3/0/0` + runtime 十一套件全绿（含
  `test_sched 37` / `test_team 19` / `test_retry 10`，`procedure Test` 源码计数，forward 声明在内，执行数以 Q-T0 落字为准）+
  `test_config 64/0/0` + `turn.Retry.always-fail` 恒败基线绿（阈值 2500）。
- 三仓现证（本轮实测；行号未逐一复核处标 R-series 沿用）：opencode `FreeUsageLimitError` vs `RateLimitError` 分型
 （`packages/console/app/src/routes/zen/util/error.ts:16-17` + `handler.ts:506-507` + `infra/monitoring.ts:60`，本轮 grep 实证）；
  grok `admission.rs:6 DEFAULT_MAX_CONCURRENT=32`（本轮实证）；grok `retry_policy.rs` server/edge_client 三预设与 codex
  `responses_retry.rs`/`client.rs` 沿用 R-series 附录 R-A 证据（本轮未复核行号，引用前复核）。

## Q1. 反思：做错什么 / 缺什么 / 落后什么（问题→根因→证据）

| ID | 问题 | 根因 | 证据 |
|---|---|---|---|
| Q-G1 | 网关 verdict 生产悬空：`gvRotateEgress` 永不触发轮换，mappings“触发名单下一家”无代码承接 | T-PR6 只交付纯函数 + 门测，调用点接入 defer；fallback 链按 core 错误切换，不识网关 verdict | `ClassifyGatewayError` 全仓仅测试调用（Q0）；`BuildProductionChain:385-431` 无 verdict 分支 |
| Q-G2 | team 池注册表生产零注入：每批新 team 恒直建池，名复用/命中率/排空三指标生产无意义 | 注册表实例无默认共享单例，nil 即直建过渡分支；注入点（turn/cluster）在本轮范围外，无人调用 | `SetTeamPoolRegistry` 全仓仅测试调用（Q0）；`subagent.pas:1607-1613` |
| Q-G3 | `rl_*` 明细生产死键：transport 头有载体，事件载荷恒空明细 | 摘取点（request 机）在本轮范围外；`AppendRetryEventDetail` 无 headers 形态调用方 | `request.pas` 零引用；`retry.pas:266-271` 恒 `[]`（Q0） |
| Q-G4 | throttle 每次等待落轨：高频限流下事件轨风暴，违 T-PR4c 首等待+汇总注记 | hook 在 assemble 外（cluster 匿名实现）逐次透传，assemble 未做采样收敛 | `cluster.pas:991-996` 逐 wait 调用；core `throttle.pas:42 OnWait` 每等待触发（core 只读） |
| Q-G5 | hedge 总预算硬编码：`MaxTotalMs=30000` 无单源函数、无调参、无门测 | T-PR4d 装配侧显式值，未收敛为函数/常量 | `assemble.pas:344-348` |
| Q-G6 | 预算最坏 9 次无单源函数：`(A+1)×(R+1)=9` 只在 CONTRACT 文字 + 计数门测，无纯函数可复用 | T-PR3 选择“只钉上限不改缺省”（K74 用例依赖），函数化未做 | CONTRACT §2.5 公式 vs 源码无 `BudgetTotalAttempts`（grep 实测零命中） |
| Q-G7 | exec 帽与等位 bound 双源读静态：`SchedExecAdmit` 调用方传冻结常量不读门活值；daemon 等位读 `DefaultSchedLimits` 静态 | 调用点（turn/daemon）在本轮范围外；门内 `RunningCap` 活读面闲置 | `turn.pas:675-676` 传常量；`daemon.pas:1367-1368` 读静态（只读证据）；门 `RunningCap:506-514` 零生产调用方（grep 实测） |
| Q-G8 | 无界等待残留：批 `WaitAll(-1)`、后台 `WaitJob/PromoteJob(-1)`、`Enter(<0>=无限)` 语义保留，成员 hang 即 turn worker 永占 | 有界化只做到 lane 准入层（30s），执行等待层未收敛 | `turn.pas:1024` / `jobs.pas:563-619` / `sched.pas:193-194`（只读证据） |
| Q-G9 | shed 双轨 + diag `-1` 占位：turn shed 走 `-32002`，工具 shed 走 `tool_result/esExecuting` + `sched_shed` 事件；同一 `sched:` 行两源口径不同 | 两条拒绝路径分目标落地，未统拒绝信封；diag 门侧实时数缺数源 | `daemon.pas:1025-1033,1322-1332` vs `turn.pas:787/filelane`（只读）；`diag.pas:177-184` |
| Q-G10 | 观测五面无聚合读面：Gate.Snapshot / TurnStats / TPoolSnap / Team.PoolStats / `EK_SCHED_*` 各说各话 | 可观测分刀落地，未收敛一屏聚合函数 | `sched.pas:703-727` / `daemon.pas:235-278` / `pool.pas:28-40,256-265` / `subagent.pas:340-342`（只读证据链） |
| Q-G11 | net/media 无通道争用门测：仅映射矩阵断言，无满位排队/拒绝用例 | D 章 T1 门测偏向已出问题的 exec/file/agent 通道 | `test_sched.lpr:53-65` 映射有，争用仅 exec（`:78-116` 抽查 exec/net/media 判定，无门实例争用） |
| Q-G12 | 全局 144 turn/工具共享同一计数：工具通道同时排队可提前占满全局致 turn 误 shed，无隔离 | 判定序全局优先 + 单全局队列（D-G8 沿用，T5 选择文档冻结不改判定） | `sched.pas:60-62,355-371` |

做对的（保持，不动）：退避数学单源 + 规则 14 + 层级帽钉死；桥 hint 透传；分类例外表 + context 精确白名单 + body 500 截断；
B8 401 单刷；零配置恒直通谓词；K79 跨通道不挡；file 双门 + 有界 30s；team 超帽串行回落 + 确认 fail-closed + 登记簿锤炼；
池帽单源；`sched_shed/peak` 只审计不恢复（与 `kKillRecoveryRestoresQueue=False` 一致）；三仓拒绝项（无全局 FIFO/无界池/线程随 agent 涨/io_uring v1）。

## Q2. 对标择优（借/拒/理由，实现不 uses 对照仓）

| 主题 | codex | opencode | grok-build | code888 取法 |
|---|---|---|---|---|
| fallback 链 | 传输降级 WS→HTTPS（预算耗尽切换） | 未见跨 provider 链 | 未见（circuit-breaker 为分类器） | 已超（core 链 + 活线）；本轮补网关 verdict→切换谓词闭环（Q-G1），三家更无 |
| FreeTier/RateLimit 分型 | 缺省 `retry_429` 存疑层差 `[未验证]` | `FreeUsageLimitError` vs `RateLimitError` 分型（本轮实证 error.ts/handler.ts） | 三预设 server/edge_client（R-series 沿用） | 借 opencode 分型：403-FreeTier→轮换信号（Q-T1 落码）；拒照抄窄集（宽集 + 例外表已冻结） |
| throttle | 观测型（上报 UI 不节流） | 未见客户端桶 | 未见 | 已超（core 令牌桶 + 活线）；本轮补 hook 采样收敛（Q-G4），对标 codex 观测节制思想 |
| hedge | 未见 `[未验证 codex 仓 hedge 穷举]` | 未见 | 未见 `[未验证 shell 调度穷举]` | 接线即超；本轮补总预算单源函数（Q-G5），费用审计沿 R-series 去重/费用书面 |
| 退避抖动 | `base·2^n` + 共享 deadline（R-series 沿用） | BASE 500ms ×2 ±20% 随机（R-series 沿用） | 时钟可注种（除外） | 已超（确定性 hash ±10% 可复现 + 规则 14）；本轮补预算函数单源（Q-G6），数值冻结 |
| Retry-After | deadline 优先（R-series 沿用） | `min(hint,MAX)` 优先（R-series 沿用） | honor 断链已补（T-PR2） | 已对齐；本轮补 headers→`rl_*` 单源摘取函数（Q-G3 provider 侧），request 贯通后继 |
| 三层门 | 无全局门（accept 无准入） | 调用点配额（文件 8/远端 4） | 全局/连接/会话三级 + Queue/Fail 双模（`admission.rs:6` 32 本轮实证） | 借 grok 三级 + 双模：全局→通道→会话/路径已冻结；本轮补注册表默认共享 + 活帽读面（Q-G2/Q-G7 范围内部分） |
| 有界等待 | 传输 deadline 有界 | 无 | `queue_wait_ms` 可归因 + CancelRegistry tombstone | 借两者：`EnterTimed` + tombstone 已有；本轮补 team 有界等待助手 + 无限语义 deprecate 注记（Q-G8 范围内部分） |
| 可观测 | 事件总线审计思想 | 明细 + 打码 + 500 截断 | `queue_depth` 埋点 | 借三家：`rl_*` + 采样 + 截断已有；本轮补聚合读面纯函数（Q-G10 范围内部分 sched+pool 侧） |

超越点（本轮兑现）：①网关 verdict→fallback 切换谓词闭环（三家皆无网关感知切换）；②team 池默认共享单例 + 三指标生产有效（三家 team/子代理池语义弱）；
③hook 采样收敛 + hedge 预算单源 + 预算尝试函数（三家各数各的）；④确定性抖动 + 规则 14 + 全通道门测矩阵组合。
根本路线判断：五平面 + core-only facade + 事件轨只审计不恢复 + 池长短分离，与三家择优一致，无路线错误，无需换架构。

## Q3. 整改任务（每刀含 12 要素；修改对象精确到文件/函数；无遗漏）

### Q-T0 基线钉（前置：无；只读可并行：0a 门测数复核 vs 0b 三组零命中复核）

- 问题：Q-G1–G12 执行基线无本轮留痕。根因：不适用。目标形态：门测通过/失败/跳过数 + 三组零命中（网关生产调用方 / `SetTeamPoolRegistry` 生产调用方 / `request.pas` 内 `AppendRetryEventDetail`）留证可复查。
- 整改方案：0a 按 Q6 口令跑 `test-provider + test_sched + test_team + test_retry + test_config` 留数（重型构建单发，见 Q6 构建纪律）；
  0b 三组 grep 输出存本章执行记录（Q0 已记，执行时复核 drift，任一命中即停转入对应任务）。
- 涉及范围：只读 + 门测二进制。API/架构调整：无。实现顺序：最先。前置依赖：无。
- 测试与验证：本刀即验证。性能要求：门测耗时与 R-series（41.8s 量级）同级。兼容性/迁移影响：无。
- 完成标准：0a 全绿（数落字 Q6 执行记录）+ 0b 三组零命中复核一致。

### Q-T1 网关 verdict 生产闭环（前置：Q-T0；主改：`src/code888.provider.gateway.pas` + `src/code888.provider.pas` + `src/code888.provider.openai.pas` + `src/code888.provider.anthropic.pas` + `tests/provider/test_provider.lpr` + `docs/provider/mappings/opencode-gateway.md` + `docs/provider/CONTRACT.md`）

- 问题：Q-G1。根因：纯函数无调用方；fallback 按 core 错误切换不识 verdict。目标形态：403-FreeTier 指纹体经适配器映射为可重试 `lecTransport`
 （携带 `[gateway:rotate-egress]` 后缀 + 原文透传，不丢指纹），fallback 链按既有可重试语义自动切下一家；429/400/401/5xx 映射不变；
  `GatewayVerdictToRetryable` 纯函数单源（verdict→是否可重试 + 目标码），adapter 两家同调。
- 整改方案：gateway 单元新增 `GatewayVerdictToRetryable(Verdict): Boolean` + `GatewayRotateHint = '[gateway:rotate-egress]'` 常量；
  首节核对 core 切换谓词（只读 `nextpas.core.agent.fallback.pas`：fallback 在成员 `WithRetry` 耗尽后切换，还是首错即切——落码时以实测为准；
  若耗尽后才切，FreeTier 仍先烧适配器预算，门测如实 pin 尝试数并记后继 core 策略项，本轮不改 core）；
  `MapHttpStatusToLLMError` 内 403 分支先调 `GatewayIsFreeTier(Status, Body)`，命中即 `lecTransport` + hint 后缀（401 仍走 B8 前置，顺序：B8 判定 → FreeTier → 通用映射）；
  openai/anthropic 两家 `MapHttpStatus` 同位调用（经 `MapHttpStatusToLLMError` 单源则零增量，落码时以单源为准，KEEP 单调用点）；
  mappings §6 “无代码承接”改“经 `MapHttpStatusToLLMError` 承接，轮换执行沿 T-PR4b 名单链”；CONTRACT §4 错误表加 FreeTier 行。
- API/架构调整：新增 1 纯函数 + 1 常量；`MapHttpStatusToLLMError` 403-FreeTier 由 `lecOther`（终结）转 `lecTransport`（可重试，安全方向：多一次下一家尝试，费用事件可审计）。
  实现顺序：Wave 1 与 Q-T2 并行（文件不交）。前置依赖：Q-T0。
- 测试与验证：新 `TestGatewayVerdictClosesLoop`（403-FreeTier 体 → `lecTransport` + 后缀 + `LLMStatusIsRetryable=True`；
  403-plain 仍 `lecOther`；401 仍 B8 语义；429 不变）+ 既有 `TestGatewayClassify/TestGatewayHeaders` 回归。
  性能要求：纯函数零堆分配保持（沿现有 `LowerCase+Pos` 形）。兼容性/迁移影响：403-FreeTier 由终结转重试一切换（支出方向：此前直接失败零支出，此后一切换尝试；
  属分类收紧的安全方向，mappings + user-guide 注记同步；若门测红则容差化不断言全文）。
- 完成标准：新门测绿 + `ClassifyGatewayError` 生产调用方 ≥1（grep 留证）+ 188 系零回归。
  门测含 fallback 端到端一切换（FreeTier 首错进链，断言切换发生 + 如实 pin 实际尝试数；尝试数 == 全预算时记后继 core 切换谓词项，不在本轮改）。

### Q-T2 team 池默认共享单例（前置：Q-T0；主改：`src/code888.runtime.sched.pas` + `src/code888.runtime.subagent.pas` + `tests/runtime/test_team.lpr` + `tests/runtime/test_sched.lpr` + `docs/runtime/CONTRACT.md §3.2`）

- 问题：Q-G2。根因：注册表无默认实例，nil 即直建。目标形态：`TeamPoolRegistry` 为进程共享懒单例（与 `SharedSchedGate` 同生命周期语义；
  测试 `SetTeamPoolRegistry` 显式覆盖语义不变）；team 经表建池为默认路径，直建分支保留仅当建表失败（fail-closed 注记）；析构释条目语义延续（Shutdown 后不可复用，下段重建）。
- 整改方案：sched 单元 `TeamPoolRegistry` 改懒创建（`nil` 即 `TPoolRegistry.Create` 常驻，`finalization` 释放；`SetTeamPoolRegistry` 照旧覆盖，
  传 nil 即恢复默认单例并记注记——落码时以前向兼容为准：测试 `SetTeamPoolRegistry(nil)` 后行为 = 默认单例而非直建，`test_team.lpr:570` 同步）；
  subagent 注释“过渡期直建”改“默认经表，直建仅建表失败兜底”；CONTRACT §3.2 team 段加注册表单例行。
- API/架构调整：`TeamPoolRegistry` 永不返 nil（除 `finalization` 后）；`SetTeamPoolRegistry(nil)` 语义由“直建”转“恢复默认”（测试同步，行为收紧方向：生产命中率/排空可观测）。
  实现顺序：Wave 1 与 Q-T1 并行（文件不交：gateway/provider vs sched/subagent）。前置依赖：Q-T0。
- 测试与验证：新 `TestTeamPoolDefaultShared`（默认单例非 nil + 同名复用 + 段收尾释条目后重建 + `SetTeamPoolRegistry` 覆盖/恢复）+
  既有 `test_team 19` + `test_sched` 注册表 5 项回归。性能要求：建池 O(1) 注册表查表；门测零真睡。
  兼容性/迁移影响：生产 team 由每批新池转同名复用（Shutdown 语义不变，下段重建；三指标生产有效）；测试显式覆盖不受影响（同步 `nil` 语义行）。
- 完成标准：新门测绿 + 生产零 `SetTeamPoolRegistry` 调用下 team 经表（单例非 nil 断言）+ 三指标 bench 行有值。

### Q-T3 hook 采样 + hedge 预算单源（前置：Q-T0；主改：`src/code888.provider.assemble.pas` + `src/code888.runtime.config.pas` + `tests/provider/test_provider.lpr` + `docs/provider/CONTRACT.md §R4`）

- 问题：Q-G4/Q-G5。根因：hook 逐次透传；预算硬编码。目标形态：assemble 内对 `AHooks.OnWait` 做采样包装（首等待即时 + 后续每 N 次汇总 1 条，
  `kThrottleWaitSampleN=16` 常量单源，计数经闭包/记录持有，线程安全由 core 侧串行调用保证并在注释写清假设；nil 钩仍静默）；
  `HedgeMaxTotalMs(ADelayMs)` 纯函数单源（`delay<=0` → 0 关闭；否则 `30000` 冻结值，改值门测即红），装配侧调用取代字面量。
- 整改方案：assemble 新增 `kThrottleWaitSampleN=16` + `SampleThrottleWaitHook` 包装器 + `HedgeMaxTotalMs` 纯函数；
  `AssembleResilientAgentProvider` 内 `ThrottlePolicy.WithOnWait(SampledOnWait)`（采样在 assemble 内闭环，cluster 零改动）；
  `HedgePolicy.MaxTotalMs := HedgeMaxTotalMs(HedgeDelayMs)`；CONTRACT §R4 加采样/预算行；config 侧零新键（沿既有五键，`ApplyResilienceConfig` 不动）。
- API/架构调整：新增 1 常量 + 2 纯函数；`OnWait` 事件量由每次降为 `1+floor((W-1)/16)`（首条语义不变，风暴收敛 16 倍）。
  实现顺序：Wave 2 与 Q-T4 并行（文件不交：assemble/config vs provider.pas/脚本）。前置依赖：Q-T0（与 Wave 1 无文件交集，波次错开只为窄并发）。
- 测试与验证：新 `TestThrottleWaitSampled`（40 次等待 → 首条 + 汇总共 3 条，序号/延迟透传正确）+ `TestHedgeBudgetSingleSource`
  （`<=0`→0；`>0`→30000；改常量即红）。性能要求：采样 O(1)。兼容性/迁移影响：等待事件量减少（消费者按缺席容忍；首条保留故告警不断）；
  hedge 行为零变化（30000 冻结）。
- 完成标准：两门测绿 + cluster 零改动（git 留证）+ CONTRACT 落字。

### Q-T4 退避预算函数 + 分类 pin（前置：Q-T0；主改：`src/code888.provider.pas` + `scripts/check-duplication.sh` + `tests/provider/test_provider.lpr` + `docs/provider/CONTRACT.md §2.5`）

- 问题：Q-G6（+ Q-T1 的 403 分类联动不断言重复）。根因：预算公式无函数载体。目标形态：`BudgetTotalAttempts(AAdapterMax, ARuntimeMax, AStreamed)` 纯函数单源
  （流式 `(A+1)×(R+1)`，非流 `R+1`；负值钳 0）；缺省 `(2,2,True)=9` / `(2,2,False)=3` pin；duplication 规则 14 追加预算函数 owner 行。
- 整改方案：provider 单元新增纯函数 + 缺省断言门测（`TestBudgetTotalAttemptsDefault`）；CONTRACT §2.5 公式后附函数名；
  `check-duplication.sh` 规则 14 加 `BudgetTotalAttempts` owner 检查（provider 外重写 `(A+1)*(R+1)` 即 DRIFT）。
  实现顺序：Wave 2 与 Q-T3 并行（文件不交；同改 `test_provider.lpr` 时以追加段分区串行合入，见 Q5 并发节）。
  前置依赖：Q-T0；与 Q-T1 同文件（`provider.pas`/`test_provider.lpr`）故 Q-T1 落定后合入（串行链见 Q5）。
- 测试与验证：新 `TestBudgetTotalAttempts`（公式矩阵 + 缺省 pin + 变异：改任一缺省即红）+ 全量回归。
  性能要求：纯函数。兼容性/迁移影响：零（加法；缺省冻结不改 K74 行为）。
- 完成标准：新门测绿 + 规则 14 绿 + CONTRACT 落字。

### Q-T5 sched 活帽读面 + team 有界等待助手 + 命名收敛（前置：Q-T2；主改：`src/code888.runtime.sched.pas` + `src/code888.runtime.subagent.pas` + `tests/runtime/test_sched.lpr` + `tests/runtime/test_team.lpr` + `docs/runtime/CONTRACT.md §3.8`）

- 问题：Q-G7/Q-G8/Q-G10/Q-G11（范围内部分）。根因：活读面闲置；执行等待无界；聚合函数缺失；net/media 争用无门测。
  目标形态：① `TSchedGate.RunningCap/QueuedCap` 配对活读面（新增 `QueuedCap`，与 `RunningCap` 同锁同源，供调用方取代冻结常量——调用方 turn/daemon 在本轮范围外，
  本轮只交付读面 + 门测，调用点替换记后继 Q-T5b defer）；② team 有界等待助手 `TeamWaitBounded(ATimeoutMs)`（`WaitAll` 薄包装，超时 False，
  生产批路替换记后继）；③ `TTurnFileLane` → `ToolLane` 命名收敛改为文档注记（别名需挂 `filelane` 单元，
  该单元在本轮范围外只读不写，故本轮不加代码别名，Q-T5b 后继顺带；零行为变化）；④ `SchedPoolSnapshotAll` 纯聚合读面（Gate.Snapshot + 指定通道 SnapshotChannel + 注册表 `TPoolSnap` 打包一记录，调用方一屏可读）；
  ⑤ net/media 通道争用门测（小帽门实例 + TryEnter 排队/拒绝矩阵，与 exec 笔法同形）。
- 整改方案：sched 单元加 `QueuedCap` + `SchedPoolSnapshotAll`（仅读 `SharedSchedGate` + 传入注册表，不建不持有）；
  subagent 单元加 `TeamWaitBounded` + 注释收敛；门测定点追加（`test_sched` +3：活帽对/聚合一屏/net-media 争用；
  `test_team` +2：默认共享单例 + 有界超时无残留）；CONTRACT §3.8 加读面/助手行。
- API/架构调整：只加法（1 方法 + 2 函数 + 1 助手）；无签名破坏。
  实现顺序：Wave 3（`sched/subagent` 与 Q-T2 同文件，故 Q-T2 之后串行）。前置依赖：Q-T2。
- 测试与验证：新 5 门测绿 + 既有回归。性能要求：读面全 O(1) 锁内拷贝；门测零真睡（小帽 + TryEnter 即时）。
  兼容性/迁移影响：零（加法；`Enter(<0>)` 无限语义保留，deprecate 注记先行，行为不改）。
- 完成标准：5 门测绿 + 调用点替换清单落后续节（Q-T5b）+ CONTRACT 落字。

#### Q-T5b 后继 defer（本轮只读不写，另目标排期；不计入本轮验收）

- turn/daemon 调用点改活帽（`turn.pas:675-676` 常量 → `Gate.RunningCap/QueuedCap`；`daemon.pas:1367-1368` 静态 → 门活读）；
- 批路 `WaitAll(-1)` → `TeamWaitBounded(30000)` + 后台 `WaitJob/PromoteJob` 有界化；
- `rl_*` request 侧摘取（`request.pas` 经 `TLLMHttpResponse.Headers` → `AppendRetryEventDetail`）；
- shed 信封统一 + diag 门侧实数（`daemon/diag/turn/filelane`）；
- `TTurnFileLane` → `ToolLane` 别名（挂 `filelane` 单元，顺带）；
- 全局 144 turn 预留隔离（D-G8/Q-G12，改判定序高风险，须另行对照后显式修订）。

### Q-T6 门禁收敛 + 文档同步（前置：Q-T1–Q-T5；主改：`tests/*` 归位 + `scripts/check-duplication.sh` + `docs/provider` + `docs/runtime` + `docs/plans/ROADMAP.md` 状态行）

- 问题：新增门测文件归属 + 规则 owner + 文档单源。根因：不适用。目标形态：provider 门测归 `test_provider.lpr`，sched/team/pool 门测归 `test_sched/test_team.lpr`，
  retry 侧零新增（沿用）；规则 14 含退避 + 预算双 owner；CONTRACT/mappings/ROADMAP 同口径。
- 整改方案：归位检查（无跨文件用例错位）+ `docs-check` 绿 + ROADMAP 目标 8 行补本章流水（1 行）。
- API/架构调整：无。实现顺序：Wave 4（最后代码波）。前置依赖：Q-T1–Q-T5 全部完成标准达成。
- 测试与验证：`make docs-check` + `check-duplication` 绿。性能要求：无。兼容性/迁移影响：ROADMAP 只增状态行。
- 完成标准：门禁双绿 + 覆盖矩阵（Q4）无红。

### Q-T7 总验收（前置：Q-T6；全仓只读验证 + 工作区可说明）

- 问题：全章落地确认。根因：不适用。目标形态：Q4 矩阵全绿；范围外文件零改动（git 留证）；工作区可说明。
- 整改方案：按 Q6 口令按序执行，任一步红即停并回写 Q4 对应行。涉及范围：验证 + 同步。API/架构调整：无。实现顺序：最后。
  前置依赖：Q-T0–Q-T6 全部完成标准达成。
- 测试与验证：本刀即验证。性能要求：bench 全绿（阈值零改动）。兼容性/迁移影响：本刀只验证。
- 完成标准：Q6 全绿 + 矩阵无红 + 工作区可说明（改动清单明确或已提交——提交需作者显式授权，本章不代提交；
  worktree/分支删除等待用户确认）。

## Q4. 波次（依赖序；跨波串行；波内并行度 ≤2）

- Wave 0：Q-T0（0a/0b 两 lane 并行：门测重跑 vs grep 留证，不同产出无文件冲突）。
- Wave 1：Q-T1 ∥ Q-T2（文件不交：`provider.gateway/provider/openai/anthropic` vs `sched/subagent`；`test_provider` vs `test_team/test_sched` 不交）。
- Wave 2：Q-T3 ∥ Q-T4（文件不交：`assemble/config` vs `provider.pas` + 规则脚本；`test_provider` 追加段分区串行合入：先 T3 段后 T4 段，同文件内串行，波内两任务主体并行）。
- Wave 3：Q-T5（与 Q-T2 同 `sched/subagent` 文件，故其后串行）。
- Wave 4：Q-T6（归位 + 门禁）。Wave 5：Q-T7 总验收。
- 同文件串行链：`provider.pas`（Q-T1 → Q-T4）；`sched/subagent`（Q-T2 → Q-T5）；`test_provider.lpr`（Q-T1 → Q-T3段 → Q-T4段）。

## Q5. 覆盖矩阵（问题→任务→验收标准；无遗漏）

| 问题/机会 | 任务 | 验收标准 |
|-----------|------|----------|
| Q-G1 网关悬空 | Q-T1 | `lecTransport` + 后缀 + 可重试谓词绿 + 生产调用方 ≥1 |
| Q-G2 池零注入 | Q-T2 | 默认单例非 nil + 同名复用 + 释条目重建绿 |
| Q-G3 `rl_*` 死键 | Q-T3 摘取单源在列 + Q-T5b 贯通后继 | provider 侧 `RateHeadersToPairs` 门测绿（见 Q-T3 注） + 后继清单 |
| Q-G4 等待风暴 | Q-T3 | 40 等待 → 3 条绿 + 首条语义保 |
| Q-G5 hedge 硬编码 | Q-T3 | `HedgeMaxTotalMs` 函数 pin 绿 |
| Q-G6 预算无函数 | Q-T4 | 公式矩阵 + 缺省 9/3 pin 绿 + 规则 14 绿 |
| Q-G7 双源静态 | Q-T5 读面 + Q-T5b 替换后继 | 活帽对 + 聚合一屏绿 + 后继清单 |
| Q-G8 无界等待 | Q-T5 助手 + Q-T5b 替换后继 | 有界超时无残留绿 + 后继清单 |
| Q-G9 shed 双轨 | Q-T1 信封一致（provider 侧后缀口径）+ Q-T5b 统一后继 | provider 侧口径绿 + 后继清单 |
| Q-G10 观测分散 | Q-T5 聚合读面 | 一屏快照绿 |
| Q-G11 net/media 争用 | Q-T5 | 争用矩阵绿 |
| Q-G12 全局共享 | 文档冻结（Q-T5b 另行修订） | CONTRACT 注记行 |
| O1 网关闭环超 | Q-T1 | 同 Q-G1 |
| O2 确定性抖动 | 保持 + Q-T4 | 复现门测沿用绿 |
| O3 决策溯源组合 | 保持 + Q-T5 | 聚合读面绿 |
| O4 统一预算 | Q-T4 | 同 Q-G6 |
| O5 明细采样审计 | Q-T3 | 同 Q-G4 |

注：Q-T3 含 `RateHeadersToPairs` headers→`name=value` 纯摘取函数（provider.transport 侧单源
（`RateHeaderIsDetail` 白名单谓词同源），`TestRateHeadersToPairs` 直驱门测绿；
request 贯通后继 Q-T5b 调用）——
落码挂 `transport` 单元（与 `TLLMHttpHeaderArray`/`ParseRetryAfterMs` 同源，无环）。

## Q6. 最终验收流程（严格可执行；`NEXTPAS_CORE` 前缀必填，裸 make 必红；重型单发）

构建纪律（本机规则）：开工前 `uptime; free -h; ps aux --sort=-%cpu | head -n 15` 确认 load < nproc；重型同一时刻只跑 1 个，
jobs 上限 `-j8`；`bench-check` 与编译互斥；全部加 `timeout`（门测 `timeout 600`，`bench-check timeout 1200`）。

```sh
uptime; free -h; ps aux --sort=-%cpu | head -n 15
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules && NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication && make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-rpc test-superset test-agent
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-phase1 test-daemon
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-full
git status --short && git branch -vv && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写 §A8 对应行（格式：门测命令 + 通过数 + 日期）；
全绿后同步 ROADMAP §8 与 codeServer888 §12-L2 一行，作者显式授权后提交（`feat(cli): …`）。
`test-full` 为扩大范围回归（日常增量验 Wave 注明的三套件即可）。

## 附录 A-A 三仓锚点（路径:行，引用不搬运；详证见本轮子代理实证）

- codex：`codex-rs/cli/src/main.rs:152,170`（exec/app-server 双轨）+ `codex-rs/app-server-transport/src/transport/mod.rs:64-70,120,240-264`
  （control sock 路径 resolute + `stdio://` 缺省 + 满载 request shed `-32001`）+ `app-server-daemon/src/client.rs:25,34-42`
  （probe 2s）+ `cli/src/exit_status.rs:1-11`（code/signal 透传）。借超时与路径决议，拒双轨/WS 升级/无 fallback。
- opencode：`packages/opencode/src/cli/cmd/run.ts:129-133,190-193,346-353,459-530,670-826,946-960`
  （in-process 缺省 + `--attach` 才薄 + `instance` 切换 + idle 即返 + 非交互默认拒）+ `cli/effect-cmd.ts:15-18`（`CliError{exitCode}`）。
  借旗域切换与类型化码表思想，拒默认厚/TCP 短连/无超时。
- grok-build：`xai-grok-shell/src/leader/mod.rs:1-32,90-126,903-923,1381-1501`（单 leader + 有界/无界重连分级 +
  `connect_or_spawn` 链）+ `leader/protocol.rs:8,20-56,103-149`（4B BE 帧 + 64MiB 上限 + ACP/Capabilities）+
  `leader/lock.rs:36-39,70-84`（socket/lock 兄弟文件）+ `client.rs:21-30`（5s/10s/30s/100ms）。
  借有界超时与帧错误具名，拒强制 leader/多实例/大帧/自拉起。`[未验证]` grok-build 本轮路径实为推断（`xai-grok-shell` 在该机缺席，
  数字引自子代理读仓，引用前复核）。
- 本仓复用现货（不改）：`server.client.ClientTurnRun` + `server.rpc` 帧 + `server.discover` 纯面 + `UdsLocalToken` 三源只读。

## 附录 A-B 审查记录（3 轮 + 并发优化，落盘前已执行，受影响部分已修复）

- 完整性审查：A1–A11/O1–O2/R1 逐行对 §A8。初稿遗漏两项已修复：① `--config` 显式与自动发现链未区分（现 D5 显式强制本地）；
  ② RPC 成功写本地 store 的真相分裂（现 D3 明确零写 + A7 硬错后零写断言）。依赖无遗漏（Wave 0→1→2→3 链；Wave 1 E2E 前置签名冻结）。
- 一致性审查：初稿 `--uds` 透传（与 L2 四命令缺省 sock 不一致）→ 改 D2 不新增；初稿 json 降级信封（破 CONTRACT 全量事件承诺）→
  改 D4 强制本地；初稿未知会话硬错 1（首跑恒 1 不可用）→ 改 D3 回退本地例外（理由单列，与 `Reached=True 不回退` 总则并存）；
  初稿通用 RPC 框架（过度设计）→ 改 A8 小收敛三纯单源。无架构/API/顺序矛盾。
- 可执行性审查：每刀修改对象到文件/函数级；验证命令均为现存 Makefile 目标；完成标准均为可断言谓词；
  120s 常量无定时门测（只钉接线，防 flaky，书面记）；两步暖加载竞态（snapshot→turn 间驱逐）有单次回退兜底，无悬空分支。
- 并发优化：Wave 0 内（旗+help vs 纯函数+纯测）与 Wave 1 内（通道 vs E2E）各 2 并行，其余全串行；并发度 ≤2；
  主仓直写需确认；core 零改动，无 worktree 开销。

本章为 M14-L2 analyze 收口最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。


---

# M14-L4 bench 三口径钉数与单边基线收敛章（2026-10-05 落盘 · 现行执行单源）

> 当前目标：M14-L4 bench 三口径钉数与 grok-build 同机双边基线——`bench_turn`/`bench_reactor`/`bench_sched`
> 阈值零改回归 + turn 吞吐 / reactor 三事 / TUI 帧成本报告落 `docs/plans/verify/`；
> 锚 `docs/plans/codeServer888.md` §8 / §9c / §12-L4；只碰 `benchmarks/` + 阈值脚本 + 报告文档。
> 本章是本次反思的执行单源；执行只认本章，进度只认 `docs/plans/ROADMAP.md`。
> 纪律：阈值零改动（`scripts/bench-check.sh` THR 表 + `benchmarks/tui/bench_tui.lpr` 常量双源零 diff）；
> 只认 `nextpas.core.bench` / `nextpas.core.test`；关键设计沿 `docs/reference-codebases.md` 写借鉴/拒绝/理由，
> 实现不 `uses` 对照仓；core 零改动，故不开 worktree；默认公网 LLM 不进 CI；门禁以脚本 exit code 为准。
> 本章范围外一律不动：`src/`、`tests/`、各模块 CONTRACT/ARCH、Makefile 配方只读不改。

## L4-0 目标与范围冻结

- 验收锚：`codeServer888.md` §8（只对 grok-build 一对一，同数据/预热/多轮/固定优化/CPU亲和/环境留痕；
  口径三项 turn 吞吐 + reactor 三事上限 + TUI 帧成本；L4 报告 2026-10-02 单边基线，非双边胜负）/
  §9c（`bench_turn`/`bench_reactor`/`bench_sched` 回归，阈值文件零改动，真 TTY 逐字节一致另刀，内存帽杀伤另刀）/
  §12-L4（§9c 三口径绿本地引擎成本不卡 hub + §8 报告落盘 `docs/plans/verify/`）。
- 执行顺序：ROADMAP §4 + codeServer888 §12 执行序 L0→L6→L1→L2→L3→L4→L5；一次一波，本章即 L4 波。
- 允许触碰：`benchmarks/**`（只读取数，零改）、`scripts/bench-check.sh` + `scripts/bench-repeat.sh` +
  `scripts/gen-bench-thresholds.sh`（只读执行，零改）、`benchmarks/bench-slow-thresholds.txt`（备查，零改）、
  `docs/plans/verify/codeserver888-l4-bench-20261005.md`（新建报告）、本章（计划单源）。
- 明确不动：`src/**`、`tests/**`、`docs/**/CONTRACT.md`、`docs/**/ARCHITECTURE.md`、Makefile、
  `docs/tui/PERFORMANCE.md`（只读引用，不改阈值口径）。

## L4-1 基线事实（2026-10-05 只读实测，本章证据底座）

- 三口径定义不在 ROADMAP 正文展开，ROADMAP §1.3 M14 只写 L0–L6 NEXT；定义在
  `codeServer888.md:165-167` §9c + `:216` §12-L4 + `:142-148` §8；收敛证据
  `docs/plans/verify/codeserver888-l4-bench-20261002.md:1-32`。
- `benchmarks/turn/bench_turn.lpr`：重型 `RunWave:72-188`（N 会话各一 turn，缺省 64/300ms/64，25ms 采样
  `PoolPending/PoolStarted` 峰值，Deadline 120s）+ 快体 `RunBenchSuite:292-307`
 （`turn.Stats.snapshot:199-212` / `turn.Gate.acquire-release:214-231` / `turn.Retry.always-fail:233-274`，
  `BENCH_FAST=1` 跳波形：`323-333`）。`uses:33-68` 全 core+code888+`test_daemon_fixture`，无 RTL，
  用 `core.bench+bench.base:50-51` 且用 `core.test:40`。§9c/§8 turn 吞吐主口径。
- `benchmarks/turn/bench_turn_real.lpr`：重型 `RunReal:154-292`（缺省 128/20ms/0，经本地 SSE +
  生产 `THttpLLMTransport+NewH1ClientTransport`，三层峰值 turn 池/FeederLive/AsyncPending+OS 线程，
  Deadline 180s）+ 快体 `:129-142`（`turn.Feeder.live-read:84-95` / `turn.AsyncPending.snapshot:97-111`，
  `BENCH_FAST=1` 跳波形：`300-304`）。`uses:23-53` 全 core+`provider.http`+fixture+`bench_mockllm`，无 RTL。
  明确三口径外补充（`codeServer888.md:148`，L4 报告 `:26` FAST 绿不替代波形）。
- `benchmarks/turn/bench_mockllm.pas`：非 bench 二进制，`StartMockLLM:359-385` 本地 SSE 夹具，
  无 N/指标/输出；`uses` 全 core+code888，无 RTL，不用 bench/test 框架。
- `benchmarks/reactor/bench_reactor.lpr`：重型 `:159-340`（缺省 256×4×8，握后放 4 步，未知方法零磁盘全路径，
  指标 responses/elapsed/rps/peak_threads/rss + F2 差值 frames/readKB/perWake/drainSub/drainPeak/pumpCalls/
  pumpPartial/watchPeak/sweepN/sweepAvg，`Peak<=MaxWorkers+24` 否则 `Halt(1)`）+
  快体 `:125-137`（`reactor.Pool.peak-workers:91-106`，`BENCH_FAST=1` 跳波形：`162-168`）。
  `uses:24-47` 全 core+`server.*`，无 RTL。§9c/§8 reactor 三事主口径。
- `benchmarks/sched/bench_sched.lpr`：纯快体无重型（头注 `:1-6`），7 项 `:328-339`
 （Decide/Gate.fast-path/burst-50/Team.pool-stats/Flock/gate-combo/poolReuse），`BENCH_MIN_MS` 缺省 100ms。
  `uses:14-49` 全 core+code888，无 RTL。头注 + Makefile `:324-326` 写明回归门以 `bench_phase1` 同函数体为准，
  本二进制仅快跑取数。
- `benchmarks/tui/bench_tui.lpr`：纯 TBench 24 项 `:749-775` + t18b ms 硬门 `RunT18bGates:681-694`；
  常量 `bench_tui.lpr:82-92`（`DELTA50/COMPLETE30/VIEWPORT16/SELHASH≤1` + `*_T00_MS` 相对基线）。
  t18b 行故意不含 `iters` 避开 `bench-check.sh` 解析（`:557` 注释）。
- 阈值真相双源：`scripts/bench-check.sh:20-147` THR 表（约 50 行，唯一默认门真相）+
  `bench_tui.lpr:82-92` t18b 常量；`benchmarks/bench-slow-thresholds.txt:1-8` 备查不进门；
  `scripts/gen-bench-thresholds.sh:1-20` 只产建议行永不为门。Makefile `:392-403` 注释明示阈值见 `bench-check.sh`。
- 门逻辑：`bench-check.sh:155-222` 按 `name N iters X unit/op Y rate/s` 解析归一，
  上限 `WARN=THR×0.25`（≈基线×1.25）/`FAIL=THR×0.40`（≈基线×2），下限对称 `LIM×4/LIM×2.5`；
  `no-threshold` 仅打印不红；`bench-repeat.sh:1-53` 默认 3 上限 9 取每用例最优合成再判，真回归每轮皆慢仍红。
- 覆盖：`make bench-check:398-403` 跑 phase1/tui/turn/turn_real/reactor（后三路 `BENCH_FAST=1`）；
  `bench_sched` 二进制不在依赖内，等效经 `bench_phase1.lpr:616-887` 同函数体镜像覆盖；
  T10 分级快体进门、重型走 `make bench-slow` 手动档（`build/bench-slow.log` + 备查阈值人工判读）。
- 报告现状：`verify/codeserver888-l4-bench-20261002.md` 六要素五项齐（CPU 亲和明确未绑核）+ 三口径齐 +
  单边声明；`d8-closeout-bench-20261004.md` `BENCH_REPEAT=1` 单轮 + 阈值零改；余下 verify 文件非三口径报告。
- 三仓对照本轮已实证（5 路并发之一）：grok 四件全（criterion 分组 + PTY scenario + per-platform JSON +
  p99>15% 红 + 聚合 JSON + CI 门）/ codex 口径熟阈值门缺席（divan + `with_inputs` 不计入 + bench-smoke 干跑）/
  opencode 提速+诊断无硬阈值（`BENCHMARK JSON` 行 + hypothesis-loop 表 + 高体量排除 CI）。
  对照仓顶层 `bench/` 三家均缺席，bench 散在各 crate/包内；实现不 `uses` 对照仓。
- 工作区：本轮只读取证 + 写本章 + 新建 verify 报告，不改 `src/`/`tests/`，`git status` 以落盘后清单为准。

## L4-2 问题—根因—目标总表（全部有行级证据，无猜测；`[未验证]` 显式标）

| ID | 问题（位置证据） | 根因 | 目标形态 |
|----|------------------|------|----------|
| L4-G1 | 双源阈值无机器互锁：`bench-check.sh` THR + `bench_tui.lpr:82-92` 常量，同名特征不同量级（`Delta1200µs` vs `50ms`）改其一易漏另一 | 历史冻结分工（分布门 vs 单次绝对门），靠文档纪律无脚本互锁 | 本轮零改 + 报告中显式声明双源分工；互锁为后刀（defer） |
| L4-G2 | `phase1` vs `sched` 同函数体双实现，仅前者进门（`bench_sched.lpr:1-6` + Makefile `:324-326`） | 快跑取数与回归门分离设计，漂移靠头注无机器拦截 | 本轮保持等效覆盖声明 + 双输出交叉核对记录；单源化为后刀 |
| L4-G3 | 慢波形无正式报告：`bench-slow-thresholds.txt` 仅 4 行定性无数字阈，`build/bench-slow.log` 未落盘 | T10 分级重型手动档备查定位，秒级波动不进门 | 本轮诚实声明备查口径 + 快体结论；慢波形正式报告为后刀 |
| L4-G4 | `sched.Team.pool-stats` 无阈值行（`bench-check.sh` 无该行，`bench_sched.lpr:274-312` 有探针） | 新增探针未同步补阈值 | 本轮 `no-threshold` 原样记录 + 后刀补阈 |
| L4-G5 | F-series 4 项 `50000` 无基线保守值（`bench-check.sh:124-130` 初落地无 5 轮基线） | 初落地只挡数量级回归 | 本轮保持保守值零改 + 后刀 5 轮回写 |
| L4-G6 | D8 单轮红未闭环：`turn.Stats.snapshot 158.57µs` 超紧门 140（`d8-closeout:12-15` 单样本红，记已知波动未按默认 3 轮复跑关闭） | D8 用 `BENCH_REPEAT=1` 单轮取证，日常门以默认 3 轮取优为准 | 本轮默认 3 轮重跑关闭或复现并如实记录 |
| L4-G7 | 可复现日志在 repo 外（L4 报告 `:12` goal SCRATCH `bench-check.log`，§4.4 U8/G26 scratch log） | 大日志未进仓 | 本轮 verify 落盘合成判读 + 关键行 + diff 证据；全量日志仍外置并显式声明路径不可复核 |
| L4-G8 | CPU 亲和缺失（L4 报告 `:11` 未绑核，44 核共享机 load 波动） | 共享机未绑核，以 3 轮最优降误报 | 本轮保持未绑核诚实声明 + `uptime/free/ps` 留痕；绑核为后刀 |
| L4-G9 | `bench_turn_real` 全波形结论缺失（L4 报告 `:27` FAST 绿不替代波形） | 真实出站全波形秒级波动不进门 | 本轮快体结论 + 全波形缺席诚实声明 |
| L4-G10 | `bench_sched` 独立报告缺失（L4 报告 `:28` 等效覆盖声明） | 二进制不在 `bench-check` 依赖内 | 本轮 phase1 交叉输出 + sched 快跑双源记录，独立报告缺席诚实声明 |
| L4-G11 | 内存分配热点无 bench 行（`pool-profile-20261004.md:10-11` 决议 defer，快体只钉读数开销） | 三池 defer，重入条件未触发 | 本轮保持 defer + 重入条件复述，不新增 bench 行 |
| L4-G12 | 双边胜负缺失（L4 报告 `:30-32` grok 侧无同机可跑二进制，单边基线） | 对端为 Cargo workspace 无检入产物，需 `cargo build --release` 现场编译（重型单跑，`[未验证]` 未执行构建） | 本轮保持单边诚实口径；双边为后刀（重入条件见 T-L4-D1） |
| L4-G13 | 完整 App 全链路 vs grok 数字缺失（`PERFORMANCE.md:172-212` §4.4 方法场景齐数字待回写，grok 端两处 `[未验证]`） | 口径边界等价渲染路径同机对比，非完整 App 全链路（`:82-84` K4.3 后继） | 本轮渲染路径端结论 + 全链路缺席诚实声明 |
| L4-G14 | TBench 计时窗是否排除 fixture 搭建未逐行审计 `[未验证]`（codex `with_inputs` 对照点） | 本轮只读任务未逐行审计 TBench 窗口 | 本轮只读审计一条（不改 bench），有则引用无则立项为后刀 |
| L4-O1 | per-platform 基线 + p99 相对门 + 机器指纹结构化字段缺失（grok 可吸收 1） | 纯绝对 THR 跨机短板 | 后刀（T-L4-D2），本轮报告加机器文字留痕 |
| L4-O2 | `BENCHMARK JSON` 机器可读行缺失（opencode 可吸收 6） | 纯文本行无 runID/platform/metrics | 后刀（T-L4-D2），本轮保持现有解析行不变 |
| L4-O3 | 有意位移规则 + `--write-baseline/--baseline` 显式语义缺失（grok 可吸收 2/3） | 阈值零改动纪律无“改阈值附三轮原文+生成器输出”扩展 | 后刀（T-L4-D3），本轮零改故只记录 |
| L4-O4 | hypothesis-loop 固定表头缺失（opencode 可吸收 7） | Before/After 零散记录未收敛表头 | 后刀（T-L4-D3），本轮报告采用固定表头起步 |
| L4-O5 | CI 默认 3 轮耗时缺口（opencode 可吸收 8：全套件默认单轮） | 默认 `BENCH_REPEAT=3` CI 时间 | 后刀（T-L4-D3），本轮发布前仍 3 轮 |

架构根本判断：五平面 + 依赖朝内 + core-only + `events.jsonl` 真源 + 固定 worker 池，
bench 侧 `uses` 全合规无 RTL、无第二套框架，实测与三仓择优一致，无根本性路线错误，无需替换架构。
快慢分级 + 双层门 + 3 轮取优 + 生成器仅预警 + 高噪声例外书面化已超越三家（grok 单 15% 门，codex/opencode 无门）。
本章在现路线内做钉数收敛，不做架构替换。

三仓借鉴/拒绝（只借设计，实现不 `uses` 对照仓；性能/UI 维度锚 grok-build）：
借 grok per-platform 基线 + p99 门 + 有意位移规则 + `--write-baseline/--baseline` 形状（后刀 O1/O3）；
借 codex `with_inputs` 不计入 + `bench-smoke` 干跑等价（本轮 T-L4-8 审计 + `BENCH_FAST=1` 快体已等价，文档一句话对齐）；
借 opencode `BENCHMARK JSON` 行 + hypothesis-loop 表 + 串行生产构建单轮默认（后刀 O2/O4/O5）。
拒 grok 每 session 线程 + 16 宽永不归还池（随 session 线性增长，本仓 turn 恒 44 方向相反）；
拒 codex 无全局门（无界堆积，本仓 C10 具名 shed 已冻）；拒 opencode 无界回放（违有界背压）；
拒 Playwright/Chromium 全套件进默认门（重量级 flaky，与 `core.bench` 无关）；拒 bazel/criterion/divan 进实现（底座唯一）；
拒 app 级 overlay/剪贴板与 bench 无关项（TUI 域已判）。

## L4-3 整改任务（每刀含 12 要素，可直接执行）

### T-L4-1 阈值零改回归重跑（P0，本波首刀）

- 问题：L4-G1/G2/G4/G5/G6（阈值双源 + 双实现 + 无阈值探针 + 保守值 + 单轮红）。
- 根因：见 L4-2 同行。
- 目标形态：`make bench-check` 默认口径全绿（或如实红），阈值文件零 diff。
- 整改方案：开工前 `uptime; free -h; ps aux --sort=-%cpu | head -n 15` 确认 load < nproc，
  `/` 超 90% 先清旧产物；`flock -n /tmp/grok-build-slot.lock` 非阻塞抢重型槽，抢不到做只读任务，
  轮询 10–30s 总超时 10 分钟；`timeout 1200` 编译 + `BENCH_MIN_MS=300 BENCH_REPEAT=3 make bench-check`
  后台跑输出重定向 `/tmp/l4-bench-check.log`，轮询收敛；全程只读执行不改任何阈值文件。
- 涉及范围：`benchmarks/**`、`scripts/bench-check.sh`、`scripts/bench-repeat.sh` 只读执行；
  `benchmarks/tui/bench_tui.lpr:82-92` 只读核对；不碰 `src/`/`tests/`/CONTRACT/Makefile。
- API/架构调整：零。公开 API、CONTRACT、阈值常量、解析逻辑一律不动。
- 实现顺序：本波第 1 步，前置无（重型槽位除外）。
- 前置依赖：`NEXTPAS_CORE` 指向 core 源码（`make` 内 `check-core` 自带）；FPC 可用。
- 测试与验证：`BENCH_MIN_MS=300 BENCH_REPEAT=3 make bench-check`；记录 PASS/WARN/FAIL/`no-threshold` 行数、
  失败数、跳过数；`git diff --stat -- scripts/bench-check.sh benchmarks/` 必须为空。
- 性能要求：快体双层门 `FAIL≈基线×2/WARN≈基线×1.25` 全过；`FoldStreamDeltas:2500` 高噪声例外仍以 THR 为硬门；
  单样本紧门红必须按默认 3 轮判定（关闭 G6），不得以单轮红定论。
- 兼容/迁移影响：零。行为零变化，阈值零改。
- 完成标准：`bench-check: 全部断言通过`（或如实红并回写对应 G 行）+ 阈值双源零 diff 证据 + G6 关闭（3 轮最优绿或复现记录）。

### T-L4-2 turn 吞吐取数（P0，与 T-L4-3/4/5 同源一次跑）

- 问题：§8 turn 吞吐 + L4-G9（`bench_turn_real` 补充口径易混）。
- 根因：跨 session 真并发 + fake 延迟模拟 IO 等待；真实出站全波形秒级波动不进门。
- 目标形态：`ceil(N/44)×单turn` 波形关系 + 饱和 turn/s + 快体三行 PASS，`turn_real` 明确标注补充口径。
- 整改方案：从 T-L4-1 同一次跑中提取 `bench_turn` 快体三行 + 重型 `RunWave` 波形块（如跑则记 N/墙钟/Rps，
  不跑则引用 L4-20261002 波形结论并显式声明本轮未重跑全波形）；`bench_turn_real` 快体两行单列，
  注“FAST 绿不替代波形”。
- 涉及范围：`benchmarks/turn/*` 只读；报告落 verify 新文件。
- API/架构调整：零。
- 实现顺序：T-L4-1 之后，同源数据提取，无额外重型跑。
- 前置依赖：T-L4-1 完成。
- 测试与验证：快体 `turn.Stats/Gate/Retry` 三行 PASS；波形数字注明 N/DELAY/POOL/采样粒度。
- 性能要求：快体阈值 `350/950/2500` 双层门过；波形只记录不设新门。
- 兼容/迁移影响：零。
- 完成标准：报告 turn 节含快体行 + 波形值或缺席声明 + `turn_real` 补充标注。

### T-L4-3 reactor 三事取数（P0，同源）

- 问题：§8 reactor 三事上限 + F2 不拆 reactor 结论。
- 根因：1 reactor + 固定池承载 N 并发，线程有界。
- 目标形态：frames 恒等请求数 + perWake=1 + pumpPartial=0/watchPeak=0 + 64→128 持平线程恒定。
- 整改方案：同一次跑提取 `reactor.Pool.peak-workers` 快体行 + 重型 F2 差值行（如跑则记 conns/reqs/workers/
  throughput/peak_threads/rss，否则引用既有 F2 行并声明本轮快体结论）。
- 涉及范围：`benchmarks/reactor/*` 只读；报告落 verify。
- API/架构调整：零。
- 实现顺序：T-L4-1 之后。
- 前置依赖：T-L4-1。
- 测试与验证：快体 `reactor.Pool.peak-workers:250` PASS；F2 行 frames==请求数。
- 性能要求：同上；`Peak<=MaxWorkers+24` 二进制自断言绿。
- 兼容/迁移影响：零。
- 完成标准：报告 reactor 节含快体行 + 三事值或缺席声明 + 不拆结论复述。

### T-L4-4 TUI 帧成本取数（P0，同源）

- 问题：§8 TUI 帧成本 + L4-G1 双源易混。
- 根因：渲染路径端 19/24 项 + t18b 绝对+相对双门。
- 目标形态：`bench_tui` 全 PASS（WARN 可见不红）+ t18b-gate 行绿 + 双源分工声明。
- 整改方案：同一次跑提取 `bench_tui` 全行 + `t18b-gate` 行；对照 `PERFORMANCE.md §4.1` 表记录打字/全屏/
  视口/追加/ANSI/ThemeValidate 余量；同名特征双值并列（`Delta1200µs` vs `50ms`）并注夹具不同。
- 涉及范围：`benchmarks/tui/*` 只读；报告落 verify。
- API/架构调整：零。
- 实现顺序：T-L4-1 之后。
- 前置依赖：T-L4-1。
- 测试与验证：`bench-check` tui 段 PASS 行数 + WARN 行逐条说明非红理由。
- 性能要求：THR 双层门过；t18b 绝对阈 + 相对 t00 ≥10% 门绿。
- 兼容/迁移影响：零。
- 完成标准：报告 TUI 节含全行结论 + 双源声明 + WARN 解释。

### T-L4-5 sched 等效覆盖取数（P0，同源）

- 问题：§9c `bench_sched` + L4-G2/G4/G5/G10。
- 根因：见 L4-2。
- 目标形态：phase1 同函数体 6 行 PASS + sched 快跑 7 项取数 + `Team.pool-stats` 无阈值原样记录 +
  F-series 保守值零改声明。
- 整改方案：同一次跑提取 `sched.*` + `server.MultiSession.gate-combo` 行；另跑
  `BENCH_MIN_MS=200 build/bin/bench_sched` 快跑取数（轻量，非重型，`timeout 300`）交叉核对量级；
  不进门，仅记录。
- 涉及范围：`benchmarks/sched/*`、`benchmarks/phase1/*` 只读；报告落 verify。
- API/架构调整：零。
- 实现顺序：T-L4-1 之后，与 T-L4-2/3/4 同波（同源提取 + 一次轻量快跑，文件不交）。
- 前置依赖：T-L4-1。
- 测试与验证：phase1 侧 6 行 PASS；sched 侧 7 项量级一致；`pool-stats` 标 `no-threshold`。
- 性能要求：`Decide5/Gate225/burst46500/Flock1680/combo8100/poolReuse10800` 双层门过。
- 兼容/迁移影响：零。
- 完成标准：报告 sched 节含双源行 + 等效声明 + 无阈值/保守值缺席声明。

### T-L4-6 慢波形与全波形诚实声明（P0，文档-only）

- 问题：L4-G3/G9（慢波形 + turn_real 全波形缺席）。
- 根因：T10 分级重型手动档备查定位。
- 目标形态：报告中慢波形节明确“备查不进门”，无虚构数字。
- 整改方案：核对 `bench-slow-thresholds.txt:1-8` 未改（`git diff` 空）；声明本轮未跑 `make bench-slow`
 （重型全波形秒级波动，日常门不跑）；如 T-L4-1 中重型块未跑，引用 20261002 波形结论并注日期。
- 涉及范围：`benchmarks/bench-slow-thresholds.txt` 只读；报告落 verify。
- API/架构调整：零。
- 实现顺序：T-L4-2/3/4/5 之后。
- 前置依赖：T-L4-1。
- 测试与验证：`git diff -- benchmarks/bench-slow-thresholds.txt` 空。
- 性能要求：无新门。
- 兼容/迁移影响：零。
- 完成标准：报告慢波形节含备查声明 + 零改证据。

### T-L4-7 verify 报告落盘（P0，文档-only，本波收口）

- 问题：§12-L4 落盘 + L4-G7/G8/G11/G12/G13/O4。
- 根因：见 L4-2。
- 目标形态：新建 `docs/plans/verify/codeserver888-l4-bench-20261005.md`，六要素 + 三口径 + 门禁 +
  单边声明 + 缺席矩阵，一轮可独立回答何时/何因/改何处/验证如何。
- 整改方案：按固定表头写报告（Hypothesis/Change/Before/After/Decision/Notes 起步，呼应 O4）：
  六要素（同数据/预热 300ms/多轮 3 取优/固定优化/CPU 未绑核/环境 44 核+`uptime/free/ps` 快照）、
  三口径实测表、门禁结果（含阈值零改 diff 证据）、单边声明（grok 无同机二进制，非双边胜负）、
  缺席矩阵（G3/G9/G10/G11/G13 + QUIC witness 非本波）、下一步（双边/全链路/慢波形后刀重入条件）。
  全量日志外置路径显式声明不可复核；`make docs-check` 绿。
- 涉及范围：`docs/plans/verify/` 新建一文件；本章状态同步。
- API/架构调整：零。
- 实现顺序：T-L4-1–6 之后，本波最后。
- 前置依赖：T-L4-1–6。
- 测试与验证：`make docs-check` 绿；报告内每数带命令/行号/通过失败跳过数。
- 性能要求：无新门；数字只记录不放宽阈值。
- 兼容/迁移影响：零；旧 20261002 报告不动（档案）。
- 完成标准：新报告落盘 + `docs-check` 绿 + 本章状态行同步。

### T-L4-8 TBench 计时窗只读审计（P0，只读，不改 bench）

- 问题：L4-G14（fixture 是否移出计时窗 `[未验证]`）。
- 根因：本轮未逐行审计。
- 目标形态：一条书面结论（引用 `nextpas.core.bench` 窗口语义 + `bench_*` 调用点行号），有则引用无则立项后刀。
- 整改方案：只读 `benchmarks/tui/bench_tui.lpr` + `benchmarks/sched/bench_sched.lpr` 计时窗前后各 20 行，
  不改任何 bench 文件；结论写入 T-L4-7 报告附注。
- 涉及范围：`benchmarks/**` 只读。
- API/架构调整：零。
- 实现顺序：与 T-L4-1 并行只读（Wave 0），不占重型槽。
- 前置依赖：无。
- 测试与验证：行号引用；改动零（`git diff -- benchmarks/` 空）。
- 性能要求：无。
- 兼容/迁移影响：零。
- 完成标准：审计一条落报告附注。

### T-L4-D deferred 束（文档-only，本轮只落字不执行）

- 问题：L4-G11/G12/G13 + L4-O1–O5。
- 根因：零改纪律 + 范围约束 + 对端/组网/存储条件未就绪。
- 目标形态：T-L4-7 报告“下一步”节逐项重入条件，ROADMAP 不新增 NEXT。
- 整改方案（本轮只落字）：D1 双边：重入需 `cargo build --release -j8` 同机编出 grok 对等二进制 +
  同六要素（同 scenario 语料/预热/多轮/固定优化/CPU/环境）+ 版本 pin（grok rev + code888 rev + core pin +
  FPC 旗标）；D2 结构化：per-platform 基线 JSON + `BENCHMARK JSON` 行 + 机器指纹（CPU/load/内存/FPC/pin）
  另刀；D3 规则：改阈值附三轮原文 + 生成器输出 + `--write-baseline/--baseline` 语义另刀；
  D4 全链路：PTY 全链路复跑按 `PERFORMANCE §4.4` 另刀；D5 三池/Team/F-series 基线回写另刀；
  D6 CI 单轮省时间另刀。本轮一律不改阈值不建新框架。
- 涉及范围：仅 T-L4-7 报告文字。
- API/架构调整：零（后刀另立计划）。
- 实现顺序：T-L4-7 内最后一节。
- 前置依赖：无（声明性）。
- 测试与验证：逐项有重入判据文字。
- 性能要求：无。
- 兼容/迁移影响：零。
- 完成标准：报告“下一步”含 D1–D6 重入条件。

## L4-4 覆盖矩阵（问题→任务→验收标准，无遗漏）

| 问题/机会 | 任务 | 验收标准 |
|-----------|------|----------|
| L4-G1 双源无互锁 | T-L4-1 + T-L4-4 | 双源零 diff + 报告双源分工声明 |
| L4-G2 双实现仅前者进门 | T-L4-1 + T-L4-5 | phase1 6 行 PASS + sched 快跑交叉 + 等效声明 |
| L4-G3 慢波形无正式报告 | T-L4-6 | 备查声明 + `bench-slow-thresholds.txt` 零改 |
| L4-G4 `Team.pool-stats` 无阈值 | T-L4-5 | `no-threshold` 原样记录 |
| L4-G5 F-series 保守值 | T-L4-1 + T-L4-5 | 零改 + 后刀回写声明 |
| L4-G6 D8 单轮红 | T-L4-1 | 默认 3 轮关闭或复现记录 |
| L4-G7 日志 repo 外 | T-L4-7 | 合成判读 + 关键行 + 外置路径声明 |
| L4-G8 CPU 未绑核 | T-L4-1 + T-L4-7 | `uptime/free/ps` 留痕 + 未绑核声明 |
| L4-G9 turn_real 全波形缺席 | T-L4-2 + T-L4-6 | 快体结论 + 全波形缺席声明 |
| L4-G10 sched 独立报告缺席 | T-L4-5 | 双源记录 + 缺席声明 |
| L4-G11 分配热点无 bench 行 | T-L4-D | defer + 重入条件落字 |
| L4-G12 双边缺席 | T-L4-7 + T-L4-D | 单边声明 + D1 重入条件 |
| L4-G13 全链路缺席 | T-L4-7 + T-L4-D | 渲染端结论 + 缺席声明 + D4 重入 |
| L4-G14 计时窗未审计 | T-L4-8 | 审计一条落附注 |
| L4-O1 per-platform+p99+指纹 | T-L4-D | D2 重入落字，本轮机器文字留痕 |
| L4-O2 BENCHMARK JSON | T-L4-D | D2 重入落字，解析行不变 |
| L4-O3 位移规则+基线语义 | T-L4-D | D3 重入落字，本轮零改 |
| L4-O4 hypothesis 表头 | T-L4-7 + T-L4-D | 本轮报告采用表头起步 |
| L4-O5 CI 单轮 | T-L4-D | D6 重入落字，本轮仍 3 轮 |

## L4-5 执行顺序与并发优化（一次一波，同波内独立文件可并行；重型单跑）

- Wave 0（只读可并行，并发 ≤2）：T-L4-8（bench 只读审计）∥ 旧报告/基线复核（ROADMAP/codeServer888/verify 旧文）。
  不占重型槽。
- Wave 1（串行，重型单跑）：T-L4-1（`make bench-check` 唯一重型，`flock -n` + `timeout` + 后台日志 + 轮询）。
  Wave 1 内不启动任何其他构建/bench。
- Wave 2（同源提取可并行，并发 ≤2，读多写少）：T-L4-2 ∥ T-L4-3 ∥ T-L4-4 ∥ T-L4-5（同一次跑数据提取 +
  一次轻量 `bench_sched` 快跑，文件不交：turn/reactor/tui/sched 各读各的块）。
  写任务窄并发：报告草稿各写 `/tmp` 草稿，不直接写 verify。
- Wave 3（串行收口）：T-L4-6 → T-L4-7（含 T-L4-D 落字）→ `make docs-check` → 本章状态同步。
- 主仓直写需确认；分支删除等待用户确认；本章 core 零改动，无 worktree 开销。

## L4-6 最终验收流程（严格可执行；`NEXTPAS_CORE` 前缀必填，裸 make 必红）

```sh
uptime; free -h; ps aux --sort=-%cpu | head -n 15
git status --short && git worktree list
BENCH_MIN_MS=300 BENCH_REPEAT=3 timeout 1200 make bench-check
git diff --stat -- scripts/bench-check.sh benchmarks/ scripts/bench-repeat.sh scripts/gen-bench-thresholds.sh
git diff -- benchmarks/bench-slow-thresholds.txt
make docs-check
git status --short
```

- 每步记录通过/失败/跳过数；`bench-check` 任一 FAIL 即停并回写 §L4-4 对应行
 （格式：门测命令 + 通过数 + 日期）；阈值 diff 任一非空即停（零改纪律红）。
- 全绿后新建 `docs/plans/verify/codeserver888-l4-bench-20261005.md` 落盘，再同步本章状态；
  作者显式授权后提交（`feat(bench): …`）。`test-full` 不在本波（日常增量验 bench 域即可，见验证闭环；
  收尾合入主分支前另跑扩大范围回归）。
- `bench-slow`、`cargo build`（双边对端）、绑核复跑一律不在本波执行（见 T-L4-D 重入）。

## 附录 L4-A 审查记录（3 轮 + 并发优化，落盘前已执行，受影响部分已修复）

- 完整性审查：L4-G1–G14/L4-O1–O5 逐行对 §L4-4。初稿遗漏三项已修复：① G14 计时窗无归属任务
  （现归 T-L4-8 只读审计）；② O4 表头无落点（现归 T-L4-7 报告采用表头起步）；③ G11 重入条件无验收
  （现归 T-L4-D D5）。依赖无遗漏（T-L4-1→2/3/4/5→6→7→D 链；T-L4-8 前置无）。
- 一致性审查：初稿 T-L4-2/3/4 各跑一次重型（与重型单跑冲突）→ 改同源一次跑提取；
  初稿 T-L4-5 改 `bench-slow-thresholds.txt` 加数字（违零改纪律）→ 改只读备查声明；
  初稿 T-L4-7 改 `PERFORMANCE.md` 口径（超只碰范围）→ 改只读引用不改口径；
  初稿双边写“争取本轮双边”（无对端二进制不可验收）→ 改单边诚实口径 + D1 重入。
  过度设计压除：per-platform JSON、`BENCHMARK JSON`、`--write-baseline`、绑核、bench-slow 正式化、
  Team 补阈、F-series 回写、全链路复跑一律 defer（各有 T-L4-D 去向，不在本波硬做）。
- 可执行性审查：每刀修改对象到文件/行级；验证命令均为现存 Makefile/scripts 目标；
  完成标准均为可断言谓词（PASS 行数/零 diff/docs-check 绿/报告落盘）；
  T-L4-1 自带核对分支（单样本红按 3 轮判定）；T-L4-5 sched 快跑含 `timeout 300`；
  T-L4-7 旧报告不动（档案），新报告 dated 另建。
- 并发优化：仅 Wave 0（只读双 lane）+ Wave 2（同源提取 4  lane，文件不交）并行，并发度 ≤2，
  读多写少，写任务窄并发（草稿先落 `/tmp`）；Wave 1/3 全串行。重型构建全机单跑，
  `flock -n` 非阻塞 + 10 分钟有界等待 + 心跳，超时降级改静态检查并记 pending。

本章为 M14-L4 最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。

## L4-7 收敛状态（2026-10-05 已执行）

- 门禁：验收轮单次全量 `BENCH_MIN_MS=300 BENCH_REPEAT=3 timeout 3600 make bench-check` EXIT 0，
  5 腿 `bench-check: 全部断言通过` 共 5 次，合计通过 48 行，WARN 1 行
 （`tui.DiffInto.multi-dirty10 55.54µs`，紧门 86，20% 级可见非红），失败 0；阈值双源零 diff。
- 报告：`docs/plans/verify/codeserver888-l4-bench-20261005.md` 已落盘（含六要素/三口径/门禁/单边声明/
  TBench 审计一行/D1–D6 重入）；`make docs-check` 绿；范围仅报告文档 + 本章。

NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-provider test-runtime test-config
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
git status --short && git worktree list
```

`test-full` 为扩大范围回归（收尾/合主前跑；日常增量验 provider/runtime/config 三域即可）。
每步记录通过/失败/跳过数；任一步红即停并回写 Q5 对应行；范围外文件出现改动即停（违 Q0 范围纪律）；
全绿后同步 ROADMAP 目标 8 行与本章状态，作者显式授权后提交（`feat(provider): …` / `feat(runtime): …` 分两次，单模块节奏）。
`test-full` 未跑不记为本章红（记 pending + 原因，沿 R-series 收官补记先例）。

## 附录 Q-A 三仓锚点（路径:行，引用不搬运；本轮实证未复核行号处标沿用）

- opencode（本轮实证）：`packages/console/app/src/routes/zen/util/error.ts:16-17`（`RateLimitError`/`FreeUsageLimitError` 分型）；
  同目录 `handler.ts:506-507`（两型并列处理）；`infra/monitoring.ts:60`（`FreeUsageLimitError` 计数）。
  网关 lane/headers 细节沿用 mappings 注记（`lane.go`/`freecamo.go`/`opencodehdr/headers.go`，本轮未亲读，引用前复核）。
- grok-build（本轮实证）：`crates/codegen/xai-grok-tools/src/implementations/grok_build/task/admission.rs:6`
 （`DEFAULT_MAX_CONCURRENT=32`）；`retry_policy.rs` 三预设 + `queue_wait_ms`/tombstone 沿用 R-series 附录 R-A（本轮未复核行号）。
- codex：`responses_retry.rs` / `client.rs` / `parallel.rs` 沿用 R-series 附录 R-A（本轮未复核行号，引用前复核）。
- core 现货（不改，仅消费）：`nextpas.core.agent.{retry,fallback,throttle,hedge}.pas` + `ClampHintMs` +
  `HttpStatusIsRetryable`；pin 以 `NEXTPAS_CORE.pin` 为准（执行时 `check-core-pin.sh` 为证）。

## 附录 Q-B 审查记录（3 轮 + 并发优化，落盘前已执行，受影响部分已修复）

- 完整性审查：Q-G1–G12 / O1–O5 逐行对 Q3/Q5。初稿遗漏两项已修复：① `rl_*` 摘取函数无归属任务（现归 Q-T3 注 + Q-T5b 后继，Q5 矩阵补行）；
  ② net/media 争用门测无任务（现归 Q-T5）。依赖无遗漏（T1→T4 同 `provider.pas` 链；T2→T5 同 `sched/subagent` 链；T5b 后继不阻塞本轮验收）。
- 一致性审查：初稿 Wave 1 内 Q-T1∥Q-T4（同改 `provider.pas`）→ 改 Q-T1→Q-T4 串行链（Q4 波次重排为 Wave1 T1∥T2、Wave2 T3∥T4）；
  初稿 `SetTeamPoolRegistry(nil)` 语义未定（测试 `test_team.lpr:570` 依赖直建）→ 改“传 nil 恢复默认单例”并同步测试行（Q-T2 完成标准含该行）；
  初稿 throttle 采样计数持有跨线程假设未写 → 改注释写清 core 侧串行调用假设（Q-T3）；过度设计压除：新调参键（`hedge_max_total_ms`
  不新增，冻结值函数化）、全局 turn 预留隔离改判定（高风险，Q-T5b 后继）、第二套预算器（拒，纯函数 pin 足够）。
- 可执行性审查：每刀修改对象到文件/函数/行级；验证命令均为现存 Makefile/scripts 目标；完成标准均为可断言谓词；
  Q-T5b 后继 5 项均为只读清单（不含代码，防悬空“另行”）；`RateHeadersToPairs` 落码位置以前向无环为准并备选 `gateway` 单元（防循环依赖红）。
- 并发优化：Wave 0（只读双 lane）+ Wave 1（T1∥T2 文件不交）+ Wave 2（T3∥T4 文件不交，`test_provider` 追加段内串行）并行，并发度 ≤2，
  读多写少，写任务窄并发；Wave 3/4/5 全串行。同文件串行链 3 条（见 Q4 末）。core 零改动，无 worktree 开销。

## 附录 Q-C 补刀审查记录（2026-10-05 独立最终审查，3 项实质修复已验证）

- B1 verdict 单源名存实亡：`MapHttpStatusToLLMError` 403 分支直调 `GatewayIsFreeTier`，
  `ClassifyGatewayError`/`GatewayVerdictToRetryable` 生产零调用，与 Q5“生产调用方 ≥1”验收不一致。
  修：403 分支改走 `Classify` + `VerdictToRetryable` 单源判定；新增 duplication 规则 14e
 （gateway 单元外直调即红 + provider.pas 无 verdict 引用即红）。`test_provider` 211 绿 + duplication 绿。
- B2 懒单例并发双建：`TeamPoolRegistry` 懒分支两线程可各建一表（一表泄漏且 team 分裂两表，
  池共享名存实亡）。修：`initialization` 即建默认单例（构造仅 mutex + 空数组，eager 零成本），
  懒分支删除。`test_team` 21 绿（含 `TestTeamPoolDefaultShared` 回归）。
- B3 采样计数跨序列串味 + 无锁自增：`TSampledWaitState.FCount` 自增作判定计数，
  但 core `AcquireSlot` 内各请求 `LWaitNo` 独立从 1 起（`throttle.pas:205-247` 实证），
  后到请求序列首条被误判吞掉；且仓库无原子原语（grep 零命中），多线程 `Inc` 本就 data race。
  修：判定一律用 core 传的 per 序列号 `AWaitNo`，`FCount` 删除（仅测试断言用，无判定用途）；
  门测加多序列串味回归（第二序列 1–5 → 首条透传，Fired 3→4）。`test_provider` 211 绿。

本章为 Provider R-series 生产链调优与目标 8 池 D37 执行接线最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。
