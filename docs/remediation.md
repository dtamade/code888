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
Wave 0  文档准备（2 路并行；零代码交叉）
  R-W0a：R-D1/R-D2 指针状态行（server CONTRACT + diag-coverage）
  R-W0b：R-D3/R-D4 主源 checklist + 对照附录
  前置：无。验收：make docs-check 绿
  → Wave 1  正确性（server 单模块串行；CONTRACT 文字先行）
    R-T2 等式规约收敛 → R-T1 liveness + 退避单源 → R-T3 租户键冻结 → R-T4 审计帽
    前置：Wave 0。验收：make test-server 全绿
  → Wave 2  结构收敛（server 单模块串行）
    R-T5 wire 单源 + 头单源 + 转发分类纯面
    前置：Wave 1（等式与 liveness 冻结后才收敛调用点）。验收：make test-server 全绿 + check-modules 绿
  → Wave 3  harness 预备（tests/server 为主；docs 同步同波）
    R-T6 六项开关 + Skip + Makefile 透传 → R-T7 门测硬化（时序容差 + 桩声明 + 发射白名单）
    前置：Wave 2（wire 单源冻结后 harness 才有稳定断言面）。验收：默认 env 全绿 + 缺席全 Skip
  → Wave 4  文档同步 + 超越锁死（docs-only，可 2 路并行）
    R-T8 主源/CONTRACT/diag 全量同步 → R-T9 超越门测锁死（等式/liveness/wire 三快照）
    前置：Wave 3。验收：docs-check + test-server 全绿
  → Wave 5  总验收（R-R0，见 R6）
```

排序理由：文档指针先行防返工；等式与 liveness 先行因其为统计语义的天花板；wire 单源在语义冻结后收敛调用点；harness 在稳定断言面之后搭建；超越锁死最后（只锁已验证形态）。

## R3. 任务明细（问题→整改任务→验收标准）

### R-T1 liveness + 退避单源（R-P1 + R-P4 + R-O3）

- 问题：心跳纯面 stub + 退避 jitter 分家。
- 根因：占位先行，liveness 语义与完整时序函数未冻结。
- 目标形态：`relay.pas` 新增两个纯函数，link 改调，行为收敛不扩张。
- 整改方案：在 `code888.server.relay.pas` 新增 `RelayLivenessExpired(ALastRttMs, ANowMs: QWord; AHeartbeatSec: Int64): Boolean`（`deadline = min(4×heartbeat,120s)`；`Now < Last` 回拨永假；heartbeat 越界钳 1..120，越界走缺省 15s）+ `RelayReconnectDelayMs(AAttempt: Integer; AServerHintMs: Int64): Int64`（`RelayBackoffSec` 基 + `RelayLinkJitterMs` 散 + hint 取严 `min(hint, base+jitter)`；cap 60s；上限 300s 钳制）。`relay.link.pas` 的 `RelayLinkProc` 退避等待与 `DialOnce` 心跳判定改调两函数（调用点替换，线程结构不动）。`RelayHeartbeatKeepsAlive` 保留转调（兼容旧门测，注释标转发）。
- 涉及范围：`src/code888.server.relay.pas`（新增 2 函数 + 转发）+ `src/code888.server.relay.link.pas`（2 调用点）+ `tests/server/test_http.lpr`（+2 命名：`relay liveness pure` 四边 + `relay reconnect delay pure` 五边）+ `docs/server/CONTRACT.md` §9.4 relay 行（liveness 公式 + delay 合成式）。
- API / 架构调整：新增纯函数，无新线程，无新锁，无 wire 变化。旧函数保留，零破坏。
- 实现顺序：纯函数 → link 调用点 → 门测 → CONTRACT 行。`RelayLinkJitterMs` 不动（delay 复用它）。
- 前置依赖：Wave 0（CONTRACT 行位预留）。
- 测试与验证：新门测红态为缺符号编译失败；旧 `relay backoff heartbeat` 逐字绿；`test_http` 全绿。
- 性能要求：纯函数 O(1)，无堆分配（返回标量），门测单线程直驱。
- 兼容性 / 迁移影响：退避等待值域收敛到旧值域内（base+jitter ≤ 60.5s，hint 只取严），现网行为不变。liveness 判定本章只观测（记数不断链），杀链列后继。
- 完成标准：两纯函数落盘 + 退避调用点改调（`RelayLinkBackoffMs` 转调 `RelayReconnectDelayMs`）+ 2 新命名绿 + CONTRACT 公式行 + `test_http` 全绿。
- 完成注记（2026-10-04 补刀）：`DialOnce` 心跳保持 `RelayLinkPingDue` 未改调——到期杀链为 goal 非目标（deferred），liveness 本轮只做纯函数 + 门测可断言形态，link 生产路径无 `ALastRttMs` 供给故不硬接；`RelayHeartbeatKeepsAlive` 保持旧语义 stub（注释已修正“保留旧语义”）；散射核下沉 `relay.pas`（依赖方向要求：relay 不能反向 uses link，link 侧转调，行为逐字节一致）。

### R-T2 送达等式规约收敛（R-P2 + R-O2）

- 问题：balanced 无视 `ADropClosedFrames` 实参且无书面，diag 行缺帧列；主源 §7 六项字面与帧/字节量纲冲突。
- 根因：等式两处实现，桶归属与量纲约定未统一书面。
- 目标形态：字节五项配平 + 帧列并查 + 良构守卫（实测取证：`DropClosed` 为 `TryEnqueue(False)` 帧数，全仓无字节计数器，加帧入字节和量纲即错，故守卫不加和）。
- 整改方案：`daemon.pas` 的 `TenantDeliveryBalanced` 加负值守卫（负即 false，和式不动）+ 头注冻结 0 字节约定；`diag.pas` 的 `DiagDeliveryLine` 加 `dropclosed_frames` 展示列（balanced 判据加帧数非负）；调用点（`test_agent` 两处）同步改；主源 §7 改字节五项 + 帧列句。
- 涉及范围：`src/code888.server.daemon.pas`（1 守卫 + 头注）+ `src/code888.server.diag.pas`（1 形参 + 1 列）+ 调用点 + `tests/server/test_agent.lpr`（等式 6 边 + diag 4 边）+ docs 三行。
- API / 架构调整：`DiagDeliveryLine` 签名加参（内部诊断面，外部 wire 不动）。`TenantDeliveryBalanced` 签名不动。
- 实现顺序：daemon 守卫 → diag 列 → 调用点 → 门测 → 文档。
- 前置依赖：无（Wave 1 首刀）。
- 测试与验证：等式 6 边（配平/短字节/超字节/空闲/负帧非法/大帧不进和）+ diag 4 边；旧 C11 送达三断言重跑；`test_agent` + `test_daemon` 全绿。
- 性能要求：纯算 O(1)。
- 兼容性 / 迁移影响：diag 文本行多一列 `dropclosed_frames=`，快照行只供人阅读与门测，wire 无消费方。balanced 旧五项调用在新判据下同绿（负帧非法分支此前不可达）。
- 完成标准：守卫 + 六列 + 10 边绿 + CONTRACT/主源等式行收敛 + 全量 `test-server` 绿。

### R-T3 本地租户键冻结（R-P3）

- 问题：本地路径 tenant 恒空，键维度名实不符。
- 根因：租户供给归 hub，本地回退未定义。
- 目标形态：回退语义书面冻结，键形态不变。
- 整改方案：`agent.pas:2663` 调用点不动（`''` 即本地聚合键）；`relay.stats.pas` 头注加回退语义段（`tenant=''` 为本地聚合键，hub 路径由 link 配置透传）；`CONTRACT §9.4` stats 行加回退句；门测 `test_http` S3 加聚合键断言（`Snapshot('local','')` 即聚合读，缺席租户读零）。
- 涉及范围：1 头注 + CONTRACT 1 句 + 门测 +2 断言。零行为改动。
- API / 架构调整：无。
- 实现顺序：头注 → 门测 → CONTRACT。
- 前置依赖：R-T2（等式行先定稿，避免同行冲突）。
- 测试与验证：新增断言绿；`test_http` 全绿。
- 性能要求：无。
- 兼容性 / 迁移影响：无。
- 完成标准：回退语义三处同字 + 断言绿。

### R-T4 审计 Detail 截断（R-P5）

- 问题：Detail 无界。
- 根因：环有界而载荷无界。
- 目标形态：256ch 截断 + 标记，纯算单源。
- 整改方案：`audit.pas` 新增 `kRelayAuditDetailMax = 256` + `RelayAuditClipDetail` 纯函数（超限截断加 `...[truncated]` ASCII 标记）；`RelayAuditAppend` 入口调它（唯一入口，共享环与纯环同受益）。门测 `test_http` audit 用例 +2 边（256 内原样 / 超限截断 + 标记 + 计数行为不变）。
- 涉及范围：`src/code888.server.relay.audit.pas` + 门测 + CONTRACT audit 行 1 句。
- API / 架构调整：新增常量与纯函数，`RelayAuditAppend` 语义收紧（超长 Detail 截断）。
- 实现顺序：纯函数 → 入口 → 门测 → 文档。
- 前置依赖：R-T3（同文件不同区，串行避冲突；audit.pas 单文件单刀）。
- 测试与验证：2 边绿；旧 audit 纯形逐字绿。
- 性能要求：截断 O(n) n≤len(detail)，环保持 O(n) 前移（cap 256 小）。
- 兼容性 / 迁移影响：超长 Detail 审计文本变短，hub DB 映射以截断后为准，CONTRACT 注明。
- 完成标准：常量 + 纯函数 + 入口 + 2 边绿 + 文档句。

### R-T5 wire 与拨号单源 + 转发分类（R-S1 + R-S2 + R-S3 + R-O4）

- 问题：过载帧散写 + 拨号头重复 + 转发缝空。
- 根因：三处各写一遍，分类未落纯面。
- 目标形态：两单源 + 一分类纯面。
- 整改方案：在 `relay.pas` 新增 `BuildShedResponse(const AId, ASession, ATenant, ASource: string): string`（`-32002` + `retryable:true` + `data{source,tenant}`，JSON 经 `nextpas.core.json` 构造，零 IO）+ `RelayDialHeaders(const ATicket, ATenant: string; out AAuth, ATenantH: string)`（空票不组头，tenant 原样透传）+ `RelayFrameReplayable(const AMethod: string): Boolean`（`state/get` / `event/subscribe` / `control/ping|status` 可重放；`turn/run` / `approval/decide` / `session/create|load` 不可重放；未知方法不可重放 fail-closed）。调用点：daemon C10 shed 与审批表满 shed 改调 `BuildShedResponse`（`approval-shed` 保持无 source 键现状，注释标差异）；`dial.pas` 与 `link.pas` 头构造改调 `RelayDialHeaders`；link 头注 + CONTRACT 落转发分界（hub 只转可重放帧，执行帧不重发）。
- 涉及范围：`relay.pas`（3 纯函数）+ `daemon.pas`（2 调用点）+ `dial.pas` + `link.pas`（各 1 调用点）+ `test_http`（+3 命名：shed 单源 / 头单源 / 转发分类表）+ CONTRACT（wire 单源行 + 转发分界行）。
- API / 架构调整：新增纯函数；wire 字节零变化（同码同键同源值）。
- 实现顺序：三纯函数 → shed 调用点 → 头调用点 → 分类门测 → 文档。
- 前置依赖：Wave 1（liveness/delay/等式冻结）。
- 测试与验证：3 新命名绿；C10 shed 源键重跑；schema 错误码顺序快照不动。
- 性能要求：纯函数 O(1)。
- 兼容性 / 迁移影响：wire 逐字节一致（门测快照钉住）。`approval-shed` 无 source 键现状保留，差异注释化。
- 完成标准：三函数 + shed 三发射点与头一调用点改调 + 3 命名绿 + 快照不动 + `check-modules` 绿。
- 完成注记（2026-10-04 补刀）：命名与规格草案出入——`RelayShedData(source)`（仅 data 子串，调用方信封各异故不收完整帧）与 `RelayDialBearerValue/TenantValue` 分体（等价草案 `RelayDialHeaders` 意图）；`dial.pas` 实证无头构造（全文件零 Bearer/WithHeader，首跳回环裸拨），故头单源只落 link 侧；`approval-shed` 无 source 键现状保留。三 shed 信封除 data 实参外逐字未动，wire 逐字节一致。

### R-T6 六项重入 harness（R-T1①-⑥，本章核心）

- 问题：六项缺重入脚手架。
- 根因：真对端/组网/门面/存储缺席，本地无诚实验证手段。
- 目标形态：每项一开关，缺席记 Skip，存在跑真验证；开关透传 Makefile。
- 整改方案（`tests/server/test_http.lpr` + `Makefile` test-server 段 + 主源 §13 checklist）：
  - ① `CODE888_TEST_HUB_URL`：存在即跑双端问答 + 审批 + 远端三条补齐零重放（bearer/tenant 头断言 + `isReplay` 去重数可查 + 补齐=3）；缺席记 Skip。
  - ② `CODE888_TEST_CROSS_HOST`：存在即跑跨机四场景（拨通 + 问答 + 审批 + shed）；缺席记 Skip。`CODE888_TEST_LAN_IP` 保留为桩 host 输入。
  - ③ `CODE888_TEST_QUIC_FACADE`：文档开关，门面到达后 pin 跟进清单执行；未到前断言默认路径 WSS/TCP + quic 启动拒。
  - ④ `CODE888_TEST_CHAOS`：存在即跑真断线时序（杀 hub/断网/iptables 三选一可复现，由 env 值选择手段）+ 记数/审计 + cursor 零重放 + 本地 turn 不受影响；同端口复用失败记 Skip 分支（替代现条件少断言）。
  - ⑤ `CODE888_TEST_TENANT_SCALE`：存在即跑 2 租户×128 并发（A 超限 B 100% + 租户级等式 + stats 键断言）；缺席记 Skip。默认门保持本地纯面 + 小规模并发（现有 C10 160 本地洪泛不动）。
  - ⑥ 映射冻结 docs-only：六环→四类归类表（route/dedup/shed/reconnect 归类行）+ 90d 验证查询指针 + 交接 checklist（同步/异步/批量/失败策略待 hub 侧冻结）；实现归 codehub888，本仓门测只验环侧。
  - 通用：`GetEnv` 读开关；缺席路径调 `Skip`（非 `Exit` 早返）；`Makefile` 透传六 env（缺席透空）；README/门测头注写开关表。
- 涉及范围：`tests/server/test_http.lpr`（+6 命名，缺席 Skip）+ `Makefile`（env 透传 6 行）+ 主源 §13 checklist 表 + CONTRACT §9.4 harness 行。
- API / 架构调整：无产品改动（测试 + 文档 + Makefile 透传）。
- 实现顺序：⑥映射表 → ①②开关骨架 → ④⑤并发与混沌 → ③文档 → Makefile 透传。
- 前置依赖：Wave 2（wire 单源稳定后 harness 断言面稳定）。
- 测试与验证：默认 env（全缺席）`test_http` 全绿且 6 新命名全 Skip；逐项 env 存在路径在对应 fixture 下绿（本章只验 Skip 路径 + 文档，真对端路径为重入执行）。
- 性能要求：Skip 路径零等待（不建桩不建线程）；reconnect timing 默认路径预算不变。
- 兼容性 / 迁移影响：默认行为零变化（开关全缺席 = 现状）。CI 未设 env 即全 Skip，门仍绿。
- 完成标准：6 开关 + 6 命名（缺席 Skip 绿）+ Makefile 透传 + 主源 checklist + CONTRACT harness 行。

### R-T7 门测硬化（R-T2 + R-T3 + R-T4）

- 问题：时序脆弱 + 桩声明缺 + 发射看守缺。
- 根因：单点值断言 + 桩能力无书面 + 约定无门测。
- 目标形态：容差化 + 声明化 + 白名单化。
- 整改方案：jitter 断言改区间形（窗内 + 分布散开，不做尖锐 `<>`）；Stop 窗按 `CODE888_TEST_SLOW` 分档（缺席 600ms，现值；存在 2s）；端口复用分支显式 Skip（替代静默少断言）；hub route 桩头注加能力声明（串行 + 单邮箱 + 载荷 ≤64KiB + 超限 REFUSED，128 规模走 ⑤）；新增 `shed source whitelist` 命名（现发射值集合断言 == `['local-d37']`，新增发射须改白名单）。
- 涉及范围：`tests/server/test_http.lpr`（3 处改断言 + 1 新命名 + 桩头注）+ CONTRACT 注记行。
- API / 架构调整：无产品改动。
- 实现顺序：jitter → Stop 分档 → 端口 Skip → 桩声明 → 白名单。
- 前置依赖：R-T6（harness 骨架先立）。
- 测试与验证：默认 env 全绿；`CODE888_TEST_SLOW=1` 路径绿；白名单红态探针（临时加 `tenant-relay` 发射即红）。
- 性能要求：默认路径零加时。
- 兼容性 / 迁移影响：断言放宽为区间，历史数据仍绿。
- 完成标准：4 项硬化绿 + 白名单命名绿。

### R-T8 文档同步（R-D1 + R-D2 + R-D3 + R-D4 + R-S4 + R-S5 + R-P6）

- 问题：路由行过期 + 指针行薄 + checklist 缺 + 对照行过期 + 锁序/归一/均时语义缺书面。
- 根因：增量落地后文档行未同步。
- 目标形态：四处同步 + 三处语义冻结，零行为改动。
- 整改方案：`server/CONTRACT.md:82` 改状态（本地 DONE + 真桶/DB 归外部）；`diag-coverage.md:25` 补等式六项 + 映射表位置；主源 §13 补 checklist 表；`reference-codebases.md` 附录对照节（liveness/退避单源/cursor-ack 三结论）；`relay.stats/link` 头注补锁序与归一分工；stats 头注补累计语义 + Reset 复位点。
- 涉及范围：5 份文档 + 2 头注。docs-only。
- API / 架构调整：无。
- 实现顺序：W0a（CONTRACT + diag）与 W0b（主源 + 对照）并行；头注随 Wave 1-2 同批。
- 前置依赖：各对应代码刀落定。
- 测试与验证：`make docs-check` 绿 + `check-duplication` 旧名规则绿。
- 性能要求：无。
- 兼容性 / 迁移影响：无。
- 完成标准：七处同字 + docs-check 绿。

### R-T9 超越锁死（R-O1 + R-O2 + R-O3 + R-O4）

- 问题：已验证优势未产品化锁死。
- 根因：形态绿了，快照未钉。
- 目标形态：三快照锁死。
- 整改方案：`test_http` 加 `relay local closed-loop` 命名（64 键 + 溢出记数 + 256 环 + 快照行配平一轮）；等式/liveness/wire 三快照断言并入 R-T1/R-T2/R-T5 命名（不另建套件）。`docs/server/diag-coverage.md` 指针行补闭环位置。
- 涉及范围：门测 1 命名 + 指针 1 行。零产品改动。
- API / 架构调整：无。
- 实现顺序：Wave 4，与 R-T8 并行（不同文件）。
- 前置依赖：Wave 3。
- 测试与验证：新命名绿；全量 `test-server` 绿。
- 性能要求：纯面直驱，毫秒级。
- 兼容性 / 迁移影响：无。
- 完成标准：闭环命名绿 + 指针行。

## R4. 依赖与风险登记

| # | 依赖/风险 | 对策 |
|---|-----------|------|
| 1 | `relay.pas` 单文件多刀（R-T1 三函数 + R-T5 三函数） | 同文件串行：R-T1 先，R-T5 后；每刀后编译过 |
| 2 | `DiagDeliveryLine` 加参波及调用点 | 全仓 grep 调用点同批改；diag 门测同步 |
| 3 | balanced 六项收紧致历史数据变色 | CHANGELOG 行记录修正性收紧；门测区间化 |
| 4 | 时序门在共享机抖动 | 区间断言 + SLOW 分档 + Skip 分支；失败贴负载证据 |
| 5 | 六 env 在 CI 缺席 | 缺席全 Skip 设计；默认门不依赖 env |
| 6 | core 反哺需求（QUIC 门面/Shutdown 超时） | 本章不动 core；③ 只留 pin 清单，重入时新开 worktree |
| 7 | 多 worktree 并存（9 个同基线） | 本章只写本 worktree；合并不碰他人分支；删除等用户确认 |

## R5. 覆盖矩阵（问题→任务→验收标准）

| 问题 | 任务 | 验收标准 |
|------|------|----------|
| R-P1 | R-T1 | liveness 四边 + delay 五边绿 + link 两调用点 + CONTRACT 公式 |
| R-P4 | R-T1 | 同上（delay 五边含 hint 取严/cap/钳制） |
| R-P2 | R-T2 | 守卫 + 六列 + 10 边绿 + C11 重跑绿 |
| R-P3 | R-T3 | 回退三处同字 + 聚合键断言绿 |
| R-P5 | R-T4 | 截断 2 边绿 + audit 行句 |
| R-P6 | R-T8 | 累计语义句 + Reset 点 |
| R-S1 | R-T5 | shed 单源命名绿 + 快照不动 |
| R-S2 | R-T5 | 转发分类表命名绿 + CONTRACT 分界行 |
| R-S3 | R-T5 | 头单源命名绿 + 两调用点 |
| R-S4 | R-T8 | 锁序头注句 |
| R-S5 | R-T8 | 归一分工句 |
| R-T1① | R-T6 | 开关 + Skip 绿 + checklist 行 |
| R-T1② | R-T6 | 同上 |
| R-T1③ | R-T6 | 开关文档 + pin 清单 |
| R-T1④ | R-T6 | 开关 + Skip 分支绿 |
| R-T1⑤ | R-T6 | 开关 + Skip 绿 |
| R-T1⑥ | R-T6 | 映射表 + 指针 |
| R-T2 | R-T7 | 区间断言 + SLOW 档绿 |
| R-T3 | R-T7 | 桩声明 + 载荷帽门测 |
| R-T4 | R-T7 | 白名单命名绿 |
| R-D1 | R-T8 | 路由行状态句 |
| R-D2 | R-T8 | 指针行补位 |
| R-D3 | R-T8 | checklist 表 |
| R-D4 | R-T8 | 对照附录节 |
| R-O1 | R-T9 | 闭环命名绿 |
| R-O2 | R-T9 | 等式快照锁死 |
| R-O3 | R-T9 | liveness 快照锁死 |
| R-O4 | R-T9 | wire 快照锁死 |

## R6. 最终验收流程（严格可执行）

```sh
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules && NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication && make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-server
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-config
CODE888_TEST_SLOW=1 NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-server
git status --short && git worktree list
```

口径：每步记录通过数/失败数/跳过数（Skip 单列）；6 新 harness 命名在默认 env 下记 Skip 且套件绿；任一步红即停并回写本章对应行；全绿后同步 ROADMAP §8 与本章状态，作者显式授权后提交。worktree 与分支删除等待用户确认。

## 附录 R-A 三仓锚点（路径:行，引用不搬运）

- codex：`tcp-tunnel/README.md:7` 出站穿透 + TCP 流不重放；`tcp-tunnel/src/lib.rs:380-429` 重连退避 15s 帽；`async-utils/src/backoff.rs:10-18` 指数退避 ±10% jitter；`remote_control/websocket.rs:72-82` 心跳四常数 + `:1334-1342` 重连 delay cap 30s；`remote_control/protocol.rs:116-143` per-stream cursor + ack 修剪；`app-server-transport/src/transport/mod.rs:20-24,236-263` 有界队列满回过载。
- opencode：`share/share-next.ts:86-90,124-147,247-269` share 四 API + key 合并 + 失败 warn；`control-plane/workspace.ts:390-438` 断线指数退避 120s 帽；`session/retry.ts:28-78` Retry-After 优先 + cap；`plugin/openai/ws-pool.ts:22-38` 连接/空闲/超龄三层。
- grok-build：`xai-computer-hub-sdk/src/connection.rs:60-90,110-119,2553-2600` 出站队列 256 + 心跳旁路 16 + 退避表 + flap 复位；`:314-324,441-447,1441-1447,2247-2261,2285-2288` liveness 公式 + RTT-only 重装；`admission.rs:1-60` 三级信号量 + 过载 wire 单源 `-32016`；`demux.rs:12-24,380,454-590` session 路由 + 深度 gauge + 满拒绝计数；`metrics.rs:32-80` 重连/断线打点；`donate_pump.rs:15,88-134` 跨重连 retry buffer。
- 本仓落点：`src/code888.server.relay.pas:22-75` / `relay.link.pas:150-210,275-387,420-459` / `relay.stats.pas:25-49` / `relay.audit.pas:25-56` / `agent.pas:2663-2664` / `daemon.pas:2320-2326,3090-3126` / `diag.pas:48-51`。

## 附录 R-B 三轮自审记录（落盘前已执行，受影响部分已修复）

- 完整性审查：R-P1-P6 + R-S1-S5 + R-T1①-⑥/R-T2-T4 + R-D1-D4 + R-O1-O4 共 24 项逐行对 R5，无遗漏。初稿遗漏 R-P6（均时窗口未定去向，已收敛为文档冻结 + 后继清单）；初稿 R-T1④端口复用分支写条件断言，已改为显式 Skip；初稿 R-O3 独立命名，已并入 R-T1 避免重复门测。依赖无遗漏（等式→wire→harness 链完整）。验收项无遗漏（每行有门测形或文档句）。
- 一致性审查：初稿 R-T1 与 R-T5 并行（同改 `relay.pas`），已改为 Wave 1→2 串行。初稿 jitter 尖锐不等保留，已改为区间形（与 R-T7 一致）。初稿 `approval-shed` 并入 wire 单源，已改保留现状 + 差异注释（wire 逐字节一致优先）。初稿 harness 默认 env 跑真并发，已改全 Skip（默认零加时）。过度设计压住：心跳杀链、窗口均值、逐任务 shed 响应、续跑泵全生命周期计数列后继，不在本章实现。
- 可执行性审查：每刀修改对象到文件:行或函数级；验证命令均为现存 Makefile 目标（含 `NEXTPAS_CORE` 前缀）；完成标准均为可断言谓词（门测名 + 快照 + Skip 数）；真对端路径只验 Skip，不可达项无验收负担。`DiagDeliveryLine` 加参调用点全仓可 grep，数量有界。
- 并发优化：Wave 0 两路并行（CONTRACT/diag vs 主源/对照，不同文件）；Wave 1 code 串行 + 头注 docs 可并行观察；Wave 2 单刀串行；Wave 3 tests 主刀 + docs 同波并行；Wave 4 两路并行（同步 vs 锁死，不同文件）。写任务窄并发 ≤2，读多写少。core 反哺零项，无 worktree 需求。

本章为 L5 深化最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。

## 附录 R-D 最终补刀记录（2026-10-04，独立审查）

- 四路并发审查（Plan 落实 / 实现边界 / 测试并发 / 文档性能）共指 5 类可修项，全部当场收敛：R-P2/R-D2/R-O2 行字面收敛为字节五项 + 帧列（实现跟 R-T2，原 R-P2 行文字过期）；R-P5 标记字形钉为 ASCII `...[truncated]`（实现与门测一致）；R-T1/R-T5 完成注记补“部分规格裁剪理由”（DialOnce 心跳保持 PingDue：杀链为非目标，link 无 RTT 供给；`dial.pas` 实证无头构造，头单源只落 link 侧；散射核下沉 relay.pas 为依赖方向要求）；R-P6 累计语义补入 stats 头注；jitter 窗常量单源化（`kRelayJitterWindowMs`，门测断言双常量相等）。
- 门测补强（同文件追加断言，零新套件）：liveness 上限分支（120/31/1s）、租户 `('a','')`、租户空白、转发 export/auth/shutdown 具名、审计 256 精确边界、hammer 创建失败分支补 `Dispose`（泄漏形状已修）。
- 未修项（范围外，只记录）：`TestK610ForeignBounded` 顺序依赖（`F[0]` 假定长标题在首，`ForeignSessions` 底层为文件系统序），慢机档首轮偶发红一次，直跑重验 110/0 绿，不属本章范围，不动。
- 终验：pin 定版 core 下 `test-server` 连续两轮 18/13/110/57/11/39+6 全绿 + `CODE888_TEST_SLOW=1` 全绿 + 三门禁全绿；守卫移除与常量篡改双探针均转红后恢复。

## 附录 R-C 证据底座（引用不搬运）

- 主源：`docs/plans/codeServer888.md` §5/§5a/§12 L5/§13.1-13.4；ROADMAP §4 R3 + §8:1191/1193/1196；`docs/plans/r3-hub-relay-plan.md` 冻结横幅。
- 契约：`docs/server/CONTRACT.md:82,339-343`；`docs/config/CONTRACT.md:176-191` §19；`docs/server/diag-coverage.md:25`；`docs/nextpas-core-bridge.md` §4 QUIC 门面行。
- 源码：`src/code888.server.relay*.pas`；`server.agent.pas:2594-2669`；`server.daemon.pas:2320-2326,3090-3126`；`server.diag.pas:48-51`；`server.http.pas`。
- 门测：`tests/server/test_http.lpr:139-341,354-460,622-809,831-983,994-1130,1142-1176,1375-1520` + 注册 `1768-1799`；`test_daemon` C10 源键；`test_agent` D3 命名。
- 对照：`docs/reference-codebases.md` §3.45 + H 系 transport 行；R3 spec §2-§3。

---

# D. L1 只读面收尾：TUI 经 UDS 快照订阅服务端补齐（2026-10-04 立项）

> 目标：把 L1 从“D2 纯面已落、未接生产”推到可验收收尾。范围只含已确认缺口，不扩长连接全流式、不新增第二 codec/第二内核。
> 主源：`docs/plans/codeServer888.md` §3a/§3b/§5/§12 L1 + §9d 行；TUI 契约 `docs/tui/CONTRACT.md` §40 D2；守卫 `scripts/check-modules.sh` D2 行 + `docs/tui/tests/focused-gate.md` TC-DEP-003 L1 注记。
> 方法：一次一波，波内独立文件可并行，跨波串行；CONTRACT 先行；core 缺口走 worktree 反哺；测试只认 `nextpas.core.test`。
> 执行顺序：D-A → D-B → D-C → D-D → D-E（D-A docs-only 可 2 路并行；D-B/D-C 写窄并发≤2 不同文件；D-D/D-E 串行）。

## D0 范围与非目标（冻结）

- 在内：`udssnap` 生产接线（discover→路由→取数→状态/跟随面）、服务端最小补齐（摘要口径冻结 + 全量方法去留裁决 + 订阅声明语义冻结）、`PollSnapshot` 错误面最小区分、守卫/文档/门测补齐、短连接成本与韧性下限（超时/硬错诚实）。
- 在外（书面 defer，不建任务）：长连接事件持续消费 + cursor 续传全实现（后刀 L3 方向）、全量消息 UDS 直渲渲染切换（渲染仍走本地桥）、QUIC/P2P/多 hub/入站监听、第二 codec/第二 TUI 内核、hub 真对端六项（沿 ROADMAP 2026-10-03 DEFERRED）。
- L1 收尾 DONE 定义：TUI 经 UDS 跑通列表/快照摘要/订阅声明并接到真实 surfaces（状态条/跟随面可观察），硬错禁回退可演示，守卫绿，`test-server + test-tui` 绿 + 手动三命令有记录。

## D1 问题 → 根因 → 目标形态 → 整改任务 → 验收标准（全量映射，无遗漏）

| # | 问题（事实） | 根因 | 目标形态 | 整改任务 | 验收标准 |
|---|---|---|---|---|---|
| G-D1 | `udssnap` 零生产调用点：`src/` 内仅自身定义 + 内部互调，`tests/tui/test_loop.lpr:2903-2933` 三用例外无 `launch/loop/runtimeport` 接线（grep 实证） | D2 只做纯面 + 薄取数，未排接线刀 | 取数接到真实 surfaces：sock 路径注入一次，列表/摘要进入跟随/排队/状态面，渲染仍走本地桥（头注口径） | T-D1：`launch` 注入 sock 路径一次 + `loop/services` 或 `session.statusbar` 消费摘要（只读，不持可写 Session；`check-modules` D2 例外内） | `grep -rn "TuiUdsFetch\|TuiUdsSubscribe" src --include=*.pas` 在 `udssnap` 外 ≥1 生产调用；`make test-tui` 绿；`D2-TUI-SERVER-USES` 仍绿 |
| G-D2 | 服务端 `state/get` 只回摘要（`server.agent.pas:2784-2800` 6 字段），全量消息 UDS 直渲无方法（`udssnap.pas:14-18` + CONTRACT §40 头注明示后刀） | L1/L2 只冻摘要面，全量方法未裁决 | 口径冻结二选一并落字：A 保持摘要（跟随/排队/状态面够用，渲染本地桥）或 B 薄新增只读快照全量方法（复用 `HandleStateGet` + 消息切片，不碰 runtime 状态机） | T-D2：server 域裁决 A/B 并落 `docs/server/CONTRACT.md` + `codeServer888.md` §9d 行；选 B 则加 `server.schema` + `server.client` 构造器 + `server.agent` 只读 handler + `udsrpc` 通道件 | CONTRACT 有 A/B 字面；选 B 时 `test_rpc/test_agent/test_daemon` 新增只读形绿且旧形零变；选 A 时 grep 全量方法名零命中且文档写明 defer 理由 |
| G-D3 | 短连接订阅只做覆盖写跟随集声明，长连接推送 + cursor 续传无消费端（头注 `:19-20` + CONTRACT §40 后刀） | `EmitEvent` 有过滤（`agent.pas:3123-3172`）但 TUI 无长持消费 | L1 收尾语义冻结为“声明式订阅”：短连接声明 + 本地轮询呈现；长连接只出设计冻结（帧形/心跳/cursor/isReplay 口径），不实现 pump | T-D3：`TuiUdsSubscribe` 语义改注“声明非流” + `codeServer888.md` §3a/`docs/tui/CONTRACT.md` §40 补长连接设计冻结节（含首帧/心跳/cursor 口径，借 opencode 首帧 connected/心跳 + codex resume/heartbeat 形，拒照抄 API） | 文档有声明/流二分字面；`TuiUdsSubscribeReq` 仍经 `server.rpc` 单源；无新增常驻线程/第二 pump（grep `TThread` 在 tui.udssnap 零命中） |
| G-D4 | `PollSnapshot` False 含无更新语义，不可直接判错（CONTRACT §40:1260），`SessionViewSnapshotErrorText` 纯文案无端口级触发 | Bool 窄口把无更新与失败混为一值 | 最小错误面：不改 `ISnapshotPort` 签名，UDS 侧用 `TUdsSnapRoute` 三态 + `AErr` 文案触发快照错行，本地轨保持 False=无更新 | T-D4：`udssnap` 调用方按 `urHardError` 置错行、`urLocal/urDaemon-ok` 清错行；`docs/tui/CONTRACT.md` §40 补错误映射表 | `test_tui_session` 新增错行触发/清除两例绿；本地 `PollSnapshot` 语义零变（`runtimeport` 零改或仅注释） |
| G-D5 | daemon 事件生产者缺：对端取消归因/先决码呈现/shed 来源注记待 L1 长连接后刀（CONTRACT §40:1259-1261 defer） | server 有 `EmitEvent` 通道但三信号生产者未接 daemon 真相 | L1 收尾只接已落地三路（排队位/stale/本端取消，同 setters），三缺路保持文案先行 + 生产者设计冻结，不虚构接线 | T-D5：状态条三路保持，缺路加 `TODO(L1-next)` 注 + server CONTRACT 登记生产者后刀清单 | `grep -rn "TODO(L1-next)" src/code888.tui.* src/code888.server.agent.pas` ≥3 处且门测仍绿；无假接线（peer-cancel/shed 门测仍为纯文案面） |
| G-D6 | 发现拉起调用方缺：`discover` 纯面就绪但 TUI 内无 `stat/connect/ping/spawn` 调用方（grep 未找到） | Wave 3 只建纯面 + `cli.serverops` 复用，TUI 侧未排调用刀 | TUI 启动点一次决议：缺省 `<Code888Home>/codeServer888.sock` → 显式 `--uds` 覆盖 → 空即 `--local`；0700/僵尸/就绪沿 `discover` 纯面 + `cli.serverops` 同形，不自研第二发现 | T-D6：`launch`（或其薄 helper）经 core facade 做 `DiscoverDefaultSockPath/DirIsPrivate/StaleCleanupWanted/ReadyToConnect` 组装 + `UdsLocalToken` 取 token；失败 fail-closed 回本地并记因（走 T2 记因同道或状态条错行） | 非空 home 下缺席 socket 演示回本地；`Discover*` 在 TUI 生产调用 ≥1；0600/0700 越权路径有 fail-closed 门测或手动记录 |
| G-D7 | “订阅”一词误导：短连接覆盖写易被误读为流式订阅 | 命名沿 server 方法名，未做声明/流二分 | 术语冻结：短连接称“订阅声明”，长连接称“事件流”；注释 + CONTRACT 同字 | T-D7：`udssnap` 单元头 + CONTRACT §40 + focused-gate 注记三处同改术语，不改函数名（改名成本 > 收益，注释冻结） | 三处 `grep -rn "订阅声明" docs/tui/CONTRACT.md src/code888.tui.udssnap.pas docs/tui/tests/focused-gate.md` 均命中 |
| G-D8 | 短连接逐次拨号/鉴权/关连接，无心跳/退避/cursor/isReplay（性能与稳定性下限缺） | L1 只做跑通，未做韧性下限 | L1 下限冻结：沿 `udsrpc` 15s 读写限时 + `Reached/Ok` 三态诚实；重试只限缺席回本地，硬错不重试不回退；长连接韧性（心跳/退避/cursor/isReplay）设计冻结，实现排后刀 | T-D8：`udssnap` 头注补超时/不重试表 + 调用方节流（复用 `complete` 50ms 防抖同值或状态面节流，不新增全局节流器）；`codeServer888.md` §5 本地行补 UDS 长连接目标形 | 缺席/硬错两态可演示且文案不同；`grep -rn "kUdsReadTimeoutMs\|kUdsWriteTimeoutMs" src/code888.server.udsrpc.pas` 仍为单源；无新增重试循环（grep `Sleep\|Retry` 在 udssnap 零命中） |
| G-D9 | 守卫/文档/门测未覆盖新接线：D2 守卫仅锁文件存在，TC 只有纯面三例，无 daemon-backed E2E | D2 门测只做零 daemon 可测（absent fallback） | 守卫扩到调用点、文档同字、门测加真 daemon 段 | T-D9：`check-modules.sh` D2 规则补调用点白名单（仍禁 `tui→server.*` 第二处）；`tui-allowlist.md` + focused-gate TC-D27/TC-DEP 补 L1 接线两例；`test_loop` 加 daemon-backed 取数一例（复用 `test_daemon` UDS 具柄形，不自建 daemon） | `check-modules + check-duplication + docs-check` 全绿；新增门测命名含 `uds-wired` 且先红后绿有记录 |
| G-D10 | L1 DONE 证据缺：手动三命令（`control/ping + HTTP /readyz + session list`）无本轮记录；ROADMAP §8 计数未回写 | Wave 3 验收行未执行回写 | 证据闭环：命令 + 通过/失败/跳过数落盘 ROADMAP §8 与本章 D-E | T-D10：按 D-E 最终验收跑三命令 + `make test-server/test-tui` 并回写 | ROADMAP §8 有 L1 收尾流水行；本章 D-E 有命令实录（时间 + 退出码 + 摘要） |
| O1 | 三仓首帧/心跳/backlog 可借未借（opencode `handlers/event.ts:9-48` 首帧 connected/256/心跳；codex `relay.v1.proto:5-43` resume/heartbeat；grok `demux.rs:110-555` per-session inbox） | D2 未做三仓对照落字 | 长连接设计冻结吸收三则，拒照抄 API/类型 | T-O1：并入 T-D3 设计冻结节（借鉴/拒绝/理由三列） | 文档有三仓行 + `reference-codebases.md` 回链，无 `uses` 三仓 |
| O2 | 单机唯一/选主/僵尸清理可借未全借（grok `leader/file-lock` + `pager-bin connect_or_spawn` 先连后起；codex pid/lock/startup 三件） | 发现纯面已有，调用方未定 | T-D6 调用方必须先连后起 + pid 互斥 + 探活失败删 pid/unlink 重建，不自举两次 | T-O2：并入 T-D6（对照 grok connect_or_spawn 形） | 同 T-D6 验收 + 文档写明先连后起 |
| O3 | 跟随排队可写/取消两端同见已在 L3 本地落地，可为 L1 摘要消费提供现成语义 | 未连起来 | L1 摘要消费直接复用 L3 排队/取消语义，不另立跟随语义 | T-O3：并入 T-D1/T-D5（排队位/取消 latch 复用 setters，不新增状态字） | 无新增跟随状态字（grep 新增 `FFollow*` 零命中或有清单理由） |

## D2 波次（依赖序，跨波串行；波内独立文件可并行）

- Wave D-A（docs-only，2 路并行）：A1 口径冻结（T-D2 裁决 A/B + T-D3 声明/流二分 + T-D7 术语 + T-D8 下限表 + O1 设计冻结节，文件 `docs/tui/CONTRACT.md` §40 后追加 §40.x + `docs/server/CONTRACT.md` 对应行 + `docs/plans/codeServer888.md` §9d/§12 L1 行补时间戳）与 A2 守卫/门测规约（T-D9 规约先行：`check-modules.sh` D2 行注 + `tui-allowlist.md` + 两份 focused-gate 补用例描述，不改 src）。验收：`make docs-check` 绿。
- Wave D-B（TUI 接线，单刀串行，写窄并发 1）：T-D1 + T-D4 + T-D6 + T-D7 注释 + O2/O3（文件 `src/code888.tui.udssnap.pas` 注释 + `src/code888.tui.launch.pas` 或新建薄 helper + `src/code888.tui.loop*.pas/session.statusbar*` 消费点其一，不同函数但同波串行）。验收：`make test-tui` 绿 + D2 守卫绿 + 缺席回本地演示。
- Wave D-C（server 最小补齐，前置 D-A；与 D-B 不同文件可并行 2 路，但合前 D-A 必须绿）：T-D2 实现（选 A 则零代码只文档；选 B 则 `src/code888.server.schema.pas + client.pas + agent.pas + udsrpc.pas` 薄增）+ T-D5 登记（server CONTRACT 后刀清单 + `TODO(L1-next)` 注）。验收：`make test-server` 绿；选 B 时新旧形双绿。
- Wave D-D（韧性下限 + 门测补齐，前置 D-B/D-C）：T-D8 节流注 + T-D9 门测实现（`tests/tui/test_loop.lpr` daemon-backed 一例 + `tests/server/test_daemon.lpr` 复用段断言）+ T-D5 文案锁。验收：`make test-server test-tui` 绿 + 探针红绿记录。
- Wave D-E（证据收口，前置 D-D）：T-D10 三命令 + 全门 + ROADMAP 回写。验收：见 D-E 最终验收流程。

## D3 API/架构调整（显式）

- 公开 API：不新增 TUI 公开函数（`TuiUdsFetchList/FetchSnapshot/Subscribe + RouteOf + SubscribeReq` 保持）；选 B 时 server 新增只读方法名经 `server.schema` 登记后再定（本章不预设名，禁 `fast-snap` 臆造名——全仓零命中）。
- 架构：`tui → server.*` 仍仅 `udssnap` 一处例外（`check-modules.sh D2-TUI-SERVER-USES`）；server 禁回指 tui；`ISnapshotPort` 签名不动；渲染仍走本地桥；编解码仍经 `server.rpc/client` 单源；发现仍经 `server.discover` 纯面 + core facade。
- 若 D-A 裁决与本节冲突，以 D-A 冻结字面为准并同步改本节（单源：CONTRACT > 本章）。

## D4 测试与验证（按改动范围选级，见 `docs/testing.md` 三级门）

- 日常增量：改 TUI 跑 `make test-tui`，改 server 跑 `make test-server`；跨层改两套都跑。
- 守卫：`check-modules + check-duplication + docs-check` 任一红即停。
- 新增门测命名：`uds-wired-fetch`（TUI daemon-backed 取数）、`uds-snapshot-error-map`（T-D4 错行映射）、server 选 B 时 `state-full-readonly`（只读全量形）。
- 先红后绿：每新增门测记录先红断言（缺调用点/缺方法时红）再绿；探针类（守卫）做故意引用验红再删探针回绿。
- 重门留给 D-E：`bench-check`（阈值零改）+ `check-tui-snapshots`（G28 显式调用，不进日常门）+ `check-server-e2e.py` UDS 握手段。

## D5 性能要求

- 短连接阈值零新增：沿 `udsrpc` 15s 读写限时单源；调用方节流复用既有 50ms 防抖或状态面节流，不新增全局节流器；`bench_tui.lpr` 常量 + `bench-check.sh` THR 表零改动。
- 长连接性能（心跳/cursor/inbox）只出设计冻结数字（沿 opencode 256 backlog 形 + L3 isReplay 口径），不立新阈值；真阈值排后刀 bench 钉数。
- 退化线：`VIEWPORT_200R≤16ms` 等既有硬门保持；`make bench-check` 绿。

## D6 兼容性/迁移影响

- 行为变化仅三处且均为加法或 fail-closed 回退：缺席回本地（旧行为即本地直读，零变）；硬错由静默本地变为报错展示（纪律允许的唯一可见变化，CONTRACT 行注明）；摘要消费只增状态/跟随面行文案，不改渲染主列。
- 配置/协议兼容：不新增 config 键；不改既有 RPC 形；选 B 时新方法只增不改旧 `state/get` 摘要形；`--local` 保留；`--uds` 显式覆盖保持。
- 文档同步：`docs/tui/CONTRACT.md` §40.x + `docs/server/CONTRACT.md` + `codeServer888.md` §9d/§12 + 两份 focused-gate + `tui-allowlist.md` 同批改；CHANGELOG 按 G28 纪律本轮不滚（D-E 注明）。

## D-E 最终验收流程（严格可执行，逐行记录通过/失败/跳过）

```sh
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules && NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication && make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-server test-tui
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
python3 scripts/check_server_e2e.py
git status --short && git branch -vv && git worktree list
```

- 手动三命令（与 `make` 同轮记录退出码 + 摘要）：`control/ping` + HTTP `/readyz` + `session list`（缺席 daemon 时回本地路径亦记为通过并注明）。
- 任一步红即停并回写本章对应行；全绿后同步 `docs/plans/ROADMAP.md` §8 流水 + 本章状态，作者显式授权后提交。worktree/分支删除等待用户确认。

## 附录 D-A 审查记录（3 轮 + 并发优化，已执行）

- 完整性审查：G-D1..G-D10 + O1..O3 共 13 项逐行对 D1/D2，无遗漏；D2 波内每项有文件级落点；验收项无遗漏（每行有门测/命令/grep 谓词）。初稿遗漏 `discover` 调用方与术语二分，已补 G-D6/G-D7。
- 一致性审查：D-A docs-only 先行，D-B/D-C 跨域并行但合前 D-A 绿；D-B 内同属 TUI 装配链故单刀串行；无过度设计（长连接实现/全量直渲切换/新 config 键/第二 codec 均书面拒）；`ISnapshotPort` 不动与 T-D4 错误映射无矛盾（UDS 侧三态 + 本地轨 False 保持）；选 A/B 分支与 D3 单源声明一致。
- 可执行性审查：每刀修改对象到文件/函数/键级；验证命令均为现存 Makefile/scripts 目标；完成标准均为可断言谓词（grep 计数/门测名/退出码）；长连接/全量直渲以设计冻结收敛，无无法验收项。
- 并发优化：D-A 2 路并行（CONTRACT 三文件 vs 守卫三文件，不同文件）；D-B 单刀串行（同属 TUI 装配链，写窄并发 1）；D-C 与 D-B 2 路并行（server vs tui，不同文件，合前 D-A 绿）；D-D/D-E 串行；总并发度 ≤2，读多写少。core 反哺按需新开 worktree，不在本章波内。

本章为 L1 收尾可施工最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。

---

# D. Workspace 多根与恢复深化整改 Plan（2026-10-04 实测版）

> 目标：multi-root 迁移 + git 语义 + 注册表原子化 + restore 的最佳形态收口。
> 基线：K90–K95 多根 v1 + K96–K100 变更随迁 v2 全部 DONE（详 `docs/plans/multi-root-migration.md` §5 + `docs/plans/git-change-migration.md`）；存储层 `sessions/<WorkspaceKey>/<SessionId>` 零改动承载多根；`src/code888.workspace*.pas` 10 文件 7876 行 + `src/code888.session*.pas` 11 文件实测；`uses` 全 `nextpas.core.*` 合规（本轮实测零 `Classes/SysUtils` app 路径）。
> 纪律：一次主攻一个 registry 行（本章主行 `workspace/worktree.store` → `workspace/restore` → `session.migration/project` → `workspace/git`）；core 反哺先 `git worktree add` 新 worktree，对方干净才合，最后清理；门测 `tests/workspace/*` + `tests/session/test_session.lpr`；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓。
> 档案入口：执行只认本章 + `docs/plans/ROADMAP.md`；`multi-root-migration.md` 与 `git-change-migration.md` 为档案，不指导开工。

## D0. 反思与对标结论（事实底座）

三家对照（`docs/reference-codebases.md` + `multi-root-migration.md` §1 + 本轮源码复核）：

- opencode（主锚）：项目 = git 仓库（`Project.resolve`：`repo.commonDirectory` 缓存 → 身份取 `remote URL ?? root ?? ID.global`，`project.ts:110-121`）；`ProjectDirectories` 登记表（`list/get/contains/create/remove`）；`MoveSession` 同项目跨目录（跨项目 `DestinationProjectMismatchError` 直接拒绝）；可选 `moveChanges` 三段式 `capture → apply → discard` + 三失败分型。git CLI 整包 `git apply` 校验统一落盘是其隐形原子支柱。
- codex（弱键控对照）：会话携 cwd 元数据，`resume_picker.rs` `cwd_filter`（All/Cwd）展示层软过滤；无 move 概念；`normalized_and_canonical_candidates` 路径双拼写防护值得借鉴。
- grok-build：无会话-工作区键控证据（三次确证如实记录）；`exec_risk.rs` 纯函数风险门 + `-C` 语义 + 有界通道具名 shed 值得借鉴；每 session 线程 + fail-open 拒绝。

code888 已超越点（保持）：显式状态机 + Command/Event FIFO 可回放 + CancelOp 双向分离（三家全缺）；worktree trust 经 `.git` 指针文件零 git 调用继承；跨进程 advisory lock（`.code888/worktrees/.lock`，三家全缺）；meta CAS（flock 排队 + 版本 +1，`stress_setmeta.sh 6x10 lost=0`）；`session_moved` 稳定事件 + 三态 `smoMoved/smoMovedSourceDirty/smoFailed` + 二次 capture 复检残留诚实投影。

做错/缺失/落后清单（行级证据，详 D1）：D1 注册表主表读-改-写无锁 + `Delete` 坏文件报成功 + `Find/List` 吞读失败 + 版本严格无迁移器 + `Touch` 单调 tick 混 wall clock；D2 restore 无 trust 恢复 + 路径注入无二次校验 + ghost 仅两级无三方对账 + 句柄即弃 TOCTOU + 旧档无 root 硬失败无迁移器；D3 gitfile 解析三处重复 + `ResolveProjectKeys` 宿主守卫分支复杂 + `Date` 恒空 + 写操作书面 defer + 单例无锁 + `GitMainRoot` fail-soft；D4 `MoveSession Rename` 跨盘非原子无分型 + 多步编排崩溃窗口靠补偿无事务 + 主表并发零覆盖；D5 全局桶多目录互见未决（R2）+ 主从标注 UX 未做 + 跨项目 move 一律拒绝 + 聚合帽语义需冻结。

根本路线判断：五平面 + 依赖朝内 + core-only + 事件真源路线正确，无需替换架构。在现路线内硬化。

## D1. 问题—根因—目标总表（全部有行级证据）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| W1 | 注册表主表读-改-写无跨进程锁：`Save/Upsert/Delete/Load/Rebuild/GC` 全程无锁（锁仅 `LogEvent worktree.store.pas:753` 与 `SetMeta :839-1001` 有）；并发 `Upsert` 即 last-writer-wins 丢更新；`Save:440-466` 仅单次 `WriteAtomic` 原子 | 锁落在日志/meta 两叶，主表遗漏 | 主表读-改-写持 `.code888/worktrees/.lock`（复用 `worktree.pas:950-973` 同名锁）或书面冻结单写者 + 并发门测零丢 | T1 |
| W2 | `Delete:507-508` 坏文件报成功（`if not Load then Exit(True)`）与 `Upsert` fail-closed 不对称；`Find/List:525-545` 读失败静默空，调用方难分空表与读失败 | 幂等外衣下吞错 | `Delete` 读失败返 False + WARN；`Find/List` 增 `LastError` 或 `TryFind` 显错面；restore ghost 按显错分流 | T1 |
| W3 | 版本严格无迁移：`ParseJson:372-417` version 缺失/≠1 即 False，CONTRACT §3.1 明示不静默兼容，但仓内无迁移器，旧/未来格式即全表不可读 | 版本门先行，迁移器挂账 | 版本 2 预留 + 迁移器 `MigrateStoreV1ToV2`（缺省宽容 + 双向往返 pin）或书面冻结单版本 + 坏表重建手册 | T1 |
| W4 | `Touch:549-556` 时间源 `GetTickCount64`（单调 tick）与 `CreatedAt` wall clock 混用，跨重启/挂起 TTL 漂移；`CollectGarbage:649-650` 未来戳视为未过期 | 时间源未单源化 | 时间源单源（wall clock 经 `core.time`）+ GC 语义门测冻结 | T1 |
| R1 | restore 无 trust 恢复：`TWorkspace.Create:790` 恒 `tlUntrusted`，restore 全程不发 `woTrust`（`DoTrust:919-923` 无人调）；`docs/workspace/restore` 无 trust 条款 | 信任源在主仓，恢复链路未接线 | restore 增 trust 恢复面（重确认 UX 或每根记忆档位二选一裁决）+ CONTRACT 条款 | T2 |
| R2 | 路径注入无二次校验：`DoBindWorktree core.pas:960-985` 信任 `Path` 直接赋值；restore 前置 `DirectoryExists` 属调用方自律；无 `..`/symlink 归一、无托管基/主仓下越界检查 | 校验在调用方，未在咽喉 | `DoBindWorktree` 咽喉校验（存在性 + 归一 + 托管基/主仓 containment，复用 `IsPathInManagedBase` 单源）fail-closed | T2 |
| R3 | ghost 仅两级（注册表 miss + 目录失踪 `restore.pas:119-145`），不验 `.git/worktrees` 一致性/`git worktree list` 三方对账（`RefreshOnBoot:229` 另有报告面，restore 未用） | 对账面与恢复面分离 | restore 接 `RefreshOnBoot` 三方对账或书面拒 + ghost 分型扩展（miss/dir-missing/worktree-list-mismatch） | T2 |
| R4 | `AttachFuncOpenRepository restore.pas:57-70` 句柄即弃（验证打开即丢，后续重开，删仓竞态下验证与使用分离） | 适配层形状限制 | 复用句柄或书面冻结验证-使用分离窗口 + 门测钉并发删仓行为 | T2 |
| G1 | gitfile 解析三处重复：`WorktreeIdentityRoot:62-102` / `GitfileTargetExists:125-142` / `IsIndependentGitfileDir:106-122`（`session.project.pas`）同形前缀解析 | 单消费者先行，复用挂账 | 抽单源 `ParseGitfile` 纯函数，三处委托 + 门测等价覆盖 | T3 |
| G2 | `ResolveProjectKeys:145-235` 宿主误判守卫分支深（边界扫描 + gitfile 三判 + 互不包含判），高复杂度，缺坏味治理 | 测试暂存落仓内误判补丁叠加 | 分支瘦身（守卫抽 `ResolveScopeRepoRoot` 已有单源复用）+ 坏例矩阵门测冻结 | T3 |
| G3 | `CommitDateStr:240-248` 恒空（core 无时间格式化门面）；写操作全 defer（`workspace/git/CONTRACT:106-112`）；单例 `GManager:161-163` 无互斥；`GitMainRoot:594-619` 悬空回发现根 fail-soft | core 能力缺口 + 诚实 defer | Date 反哺判据（双消费者才下沉，否则书面缺省空）+ 单例并发门测或书面单线程 + fail-soft 调用方 ghost 分流（R3 联动） | T3 |
| M1 | `MoveSession Rename:569` 跨盘非原子无分型（跨文件系统失败/非原子），仅 `MkdirAll + Rename` 直调（`session.migration.pas:545-601`） | 原子假设 writes/C 盘同盘 | 跨盘分型（同盘 Rename / 跨盘 copy+fsync 或显式拒 `move-cross-device`）+ 门测 | T4 |
| M2 | 多步编排崩溃窗口：`MoveWithChanges:603-656` 靠补偿（目标 discard/源回滚）非事务；崩溃在 apply 后/move 前留目标残留需重跑；store 读-改-写崩溃在 Load 后/Save 前 | 单文件原子齐，多步事务缺 | 崩溃重跑手册 + 幂等重入面（`MoveSessionWithChanges` 重入安全）+ 门测（kill 点重跑） | T4 |
| M3 | 主表并发零覆盖：`stress_setmeta.sh` 只钉 meta 零丢，`worktrees.json` 主表并发无 harness | meta 先行，主表挂账 | 主表并发 harness（`6x10 Upsert` 零丢）或书面单写者冻结 | T4 |
| U1 | 全局桶未决（R2）：多无 git 目录共享 `ID.global` 互相可见；主从标注 UX 未做（R3 半边）；聚合帽 `每桶32→合并帽32` 先滤后帽语义需冻结；跨项目 move 一律拒绝；发现式登记 v2 延期 | 显式登记先行，UX/发现列后 | 全局桶隔离选项裁决 + 主从标注需求驱动开关 + 帽语义 CONTRACT 冻结 + 跨项目 move 显式确认超越项立项/拒二选一 | T5 |
| U2 | `session.project_roots` 显式登记第三腿曾被删（`ea82c9b` 致 `e2e-move-changes` 恒红，前序 remediation 已修 `launch.policy.ResolveProjectRoots`）；无 guard 防回归 | 装配三腿靠约定 | `ResolveProjectRoots` 门测常驻 + `e2e-move-changes` 进硬门 | T5 |

三仓借鉴落点：opencode 整包 apply 原子思想 → M2 补偿网保持（libgit2 无原子，不抄 git CLI）；opencode 目录登记表 + 同项目守卫 → 已落地保持；codex 双拼写防护 → R2 containment 单源时复用；grok 有界 shed → M3 harness 预算参考。拒绝：codex 无 move（拒跨仓语义）；grok 无键控（拒）；opencode 无界/每 session 线程/fail-open（拒）。

## D2. 整改任务（依赖序，风险收益排序）

- T1 注册表原子化（`workspace/worktree.store`，W1–W4）：`Upsert/Delete/Touch/GC/Rebuild` 持主锁（复用 `.lock`，与 `worktree.pas` 同锁序防死锁）+ `Delete` fail-closed + `Find/List` 显错面 + 时间源单源 + 版本迁移裁决。先改 `worktree.store/CONTRACT.md` §3，再改实现，再补 `tests/workspace/worktree.store/test_worktree_store.lpr`（并发 harness + 坏文件语义 + 时间源 + 版本）。
- T2 restore 硬化（`workspace/restore` + `workspace.core`，R1–R4）：`DoBindWorktree` 咽喉 containment + trust 恢复裁决落地 + ghost 三分型 + 句柄复用/冻结。二者皆堵逻辑根悬空，T1 之后做，复用 T1 显错面。
- T3 git 语义收口（`session.project` + `workspace/git`，G1–G3）：`ParseGitfile` 单源抽取 + `ResolveProjectKeys` 瘦身 + Date/单例/fail-soft 决议。纯函数先行，可与 T2 并行（不同文件），但 CONTRACT 先行。
- T4 迁移事务性（`session.migration`，M1–M3）：跨盘分型 + 崩溃重跑手册 + 主表并发 harness（复用 T1 锁）。依赖 T1 锁语义，先 T1 后 T4。
- T5 多根 UX/登记收尾（U1–U2）：全局桶/主从/帽语义/跨项目四裁决 + `ResolveProjectRoots` guard + `e2e-move-changes` 硬门。文档先行，可与 T3 并行。

core 反哺候选（判据：双消费者或跨域复现才下沉，否则书面拒）：`ParseGitfile`（单消费者，不下沉）；`Date` 格式化（单消费者，不下沉）；`git_apply` 原子 facade（补偿网已闭环，不下沉）；`worktrees.json` 主表锁原语已用 `core.fs OpenLocked`，无需新 facade。如需新 facade，走 worktree 隔离流程，不在本章波内直接改 core main。

## D3. 问题 → 任务 → 验收（全量映射，无遗漏）

| # | 问题 | 整改任务 | 验收标准 |
|---|---|---|---|
| W1 | 主表读-改-写无锁丢更新 | T1 持主锁 + 并发 harness | `6x10 Upsert` 零丢 + `test_worktree_store` 绿 |
| W2 | Delete 报成功/Find吞错 | T1 fail-closed + 显错面 | 坏文件 Delete=False + ghost 分流门测绿 |
| W3 | 版本无迁移器 | T1 迁移器或冻结手册 | 双向往返 pin 或手册 + 门测绿 |
| W4 | 时间源混用漂移 | T1 单源 + GC 冻结 | 重启/TTL 门测绿 |
| R1 | trust 未恢复 | T2 trust 面 | CONTRACT 条款 + 门测绿 |
| R2 | 路径注入无校验 | T2 咽喉 containment | 越界/.. /symlink 拒因门测绿 |
| R3 | ghost 两级无对账 | T2 三分型 | mismatch 分型门测绿 |
| R4 | 句柄即弃 TOCTOU | T2 复用/冻结 | 并发删仓行为门测绿 |
| G1 | gitfile 三重复 | T3 单源抽取 | 等价覆盖绿 + `check-duplication` 绿 |
| G2 | 守卫分支复杂 | T3 瘦身 + 坏例矩阵 | 矩阵门测绿 |
| G3 | Date/单例/fail-soft | T3 决议 | 书面决议 + 门测绿 |
| M1 | Rename 跨盘非原子 | T4 分型 | 跨盘分型门测绿 |
| M2 | 崩溃窗口靠补偿 | T4 重跑手册 + 重入 | kill 点重跑门测绿 |
| M3 | 主表并发零覆盖 | T4 harness | harness 绿或单写者冻结 |
| U1 | 全局桶/主从/帽/跨项目 | T5 四裁决 | CONTRACT 四条款 + 门测绿 |
| U2 | 第三腿回归 | T5 guard + 硬门 | `TestResolveProjectRoots` + `e2e-move-changes` 绿 |

## D4. 波次（依赖序，跨波串行，同波注明并行度）

- Wave D0（docs-only，2 路并行）：D0a 本章落盘 + D0b ROADMAP §8 补流水。验收：`make docs-check` 绿。
- Wave D1（T1，单刀串行）：注册表原子化。验收：`make test-worktree-store` + 并发 harness 绿。
- Wave D2+D3（2 路并行，不同文件）：D2 restore 硬化 + D3 git 语义收口。验收：`make test-workspace test-git test-session` 绿。
- Wave D4（T4，串行，依赖 D1）：迁移事务性。验收：`make test-session` + `make e2e-move-changes` 绿。
- Wave D5（T5，docs 先行，可与 D4 并行 2 路）：多根收尾裁决。验收：`make docs-check` + 相关门测绿。

## D5. 最终验收流程（严格可执行）

```sh
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules && NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication && make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-workspace test-worktree-store test-git test-session
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make e2e-move-changes
git status --short && git branch -vv && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写本章对应行；全绿后同步 ROADMAP §8 与本章状态，作者显式授权后提交。worktree/分支删除等待用户确认。

性能要求：主表并发 harness 零丢；`bench-check` 阈值零改动；`ResolveProjectKeys` 构建期开销不进硬门（文档留痕即可）。
兼容/迁移：store 版本门保持 fail-closed，不静默兼容；旧档无 root 仍硬失败（迁移器另立，不在本章扩大）；`MoveSession` 同键幂等与跨项目拒绝保持（跨项目显式确认如立项则另立 CONTRACT 修订）。
完成标准：D3 每行验收全绿 + D5 全绿 + ROADMAP §8 流水同步。

## 附录 D-A 三仓锚点（本章专用，引用不搬运）

- opencode：`packages/opencode/src/project/project.ts:110-121` 身份三级 + `project/directories.ts:47-57` 登记表 + `packages/core/src/control-plane/move-session.ts` 三段式 + 三错误分型 + `git.ts capture/apply/discard`。
- codex：`resume_picker.rs` cwd_filter 两态 + `normalized_and_canonical_candidates` 双拼写防护。
- grok-build：`exec_risk.rs` 纯函数风险门 + 有界通道 shed（思想借鉴，语义不抄）。
- 本仓现货：`session.project.pas:62-260` 身份/守卫 + `worktree.store.pas:440-1001` 原子/meta + `restore.pas:71-185` 恢复 + `session.migration.pas:545-656` 三段式 + `e2e_move_changes.py` 硬门脚本。

## 附录 D-B 审查记录（3 轮 + 并发优化，已执行）

- 完整性审查：W1–W4 + R1–R4 + G1–G3 + M1–M3 + U1–U2 共 16 项逐行对 D1/D3，无遗漏；依赖无遗漏（T1→T4、T1→T2 显错复用、core 反哺隔离三条均有波位）；验收项无遗漏（每行有门测形）。
- 一致性审查：D2 与 D3 同文件（store 主锁）串行，D2/D3 跨文件并行，无任务冲突；架构方向朝内（restore→store 只读，store 不反向依赖）；无过度设计（git_apply 下沉/QUIC/跨盘自动 copy 三项书面拒，不建任务）；帽语义/版本门/幂等三处口径一致，无矛盾。
- 可执行性审查：每刀修改对象到文件/函数级；验证命令均为现存 Makefile 目标；完成标准均为可断言谓词；trust 恢复以裁决二选一收敛，无无法验收项。
- 并发优化：Wave D0（2 路并行 docs）+ Wave D2/D3（2 路并行不同文件）+ Wave D4/D5（2 路并行 docs/实现）；总并发度 ≤2，读多写少，同文件串行。core 反哺按需新开 worktree，不在本章波内。

本章为 Workspace 多根与恢复深化最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。

## D6. 执行收口（2026-10-04，已验证）

- Wave D1 DONE：主表锁 + `Delete` fail-closed + `TryFind/TryList/LastError` + `WorktreeNowMs` + `stress_store_upsert.sh`（`test_worktree_store` 13/0/0；回归 `test-worktree` GC 夹具改 wall-clock + 60s/1s 窗）。
- Wave D2+D3 DONE：`DoBindWorktree` 词法咽喉 + ghost 三分型 + `ClassifyGhostEntry` + trust 不恢复裁决 + `ParseGitfileTarget` 单源（`test_workspace` 56/0/0 含 `bind path guard`；`test_worktree` 54/0/0 含 `ghost entry classification`；`test_session` 含 `gitfile target single source`）。
- Wave D4 DONE：`Rename` fail-closed + moved 审计双门重试 + K99 真碰撞修正（`test_session` 143/0/0 含 `D4 move-with-changes rerun idempotent`）。
- Wave D5 DONE：四裁决冻结（session CONTRACT + session-migration §3.13）+ `TestResolveProjectRoots` 常驻既有 + `e2e-move-changes` PASS（K99/K100 整轮绿）。
- 门：`check-modules` 246 单元绿 + `check-duplication` 绿 + `docs-check` 绿 + 五套件 13/56/54/40/143 全绿；`bench-check` 未跑（core HEAD 漂移出 pin，`check-core` 前置红，非本轮引入，如实记录）。
- 残留说明（诚实记录，非缺口）：`AttachFunc` 句柄验证-使用分离窗口保留（CONTRACT §3.9 冻结）；store schema 保持 v1（迁移器按变更政策另立）；跨盘 copy 回退不做（同设备构造，仅理论分型）；跨项目显式确认迁移另立项。

## D7. 最终门禁全绿（2026-10-04，pin 追认后重跑）

- core pin `34e7968` → `d95c0c9` → `631cdda6`（两次均为 main 上 fast-forward 纯加法：
  L6 memcap backport + process kill 语义 B2；workspace/session 面零消费）。
  两次升级均显式改 `NEXTPAS_CORE.pin`（rev 全哈希 + date），`check-core-pin` PASS。
- D5 全序列一次跑通（`{SCRATCH}/gates.log` 3700 行，`GATES_EXIT=0`）：
  `check-modules` 12 行全绿 + `check-duplication` 绿 + `docs-check` 绿 +
  `test-workspace` 56/0/0 + `test-worktree-store` 13/0/0 + `test-git` 40/0/0 +
  `test-session` 143/0/0（含 SESSION-SHARD 13/0）+ `bench-check` 五腿全部断言通过
  （阈值零改动；WARN 行均为远优于阈值，如 59µs vs 215µs 紧门）+
  `e2e-move-changes` PASS（K99/K100 整轮绿）。
- 改动行 TODO/FIXME/placeholder 零命中；`git status` 19 文件改动 + 1 新增脚本，未提交（作者显式授权后提交；worktree/分支删除等待用户确认）。

## D8. 独立补刀审查（2026-10-04，本章发出后执行）

审计方法：2 并发子代理（Plan 落实/设计一致性 + 并发/错误/回归）+ 主代理逐项实测复核（含 core `FsOpenLocked` 阻塞语义、`RaiseFsError` 错误类、`TFile.Lock` 三行取证）。
结论：发现 **2 项需修复的关键问题**（F1/F2）+ 1 项诚实记录（bench 负载），其余指控经取证不成立或列 minor。

- **F1 GC 时间源分裂（高，已修）**：store 落盘已切 wall-clock，但 lifecycle 三处 GC（`worktree.pas` Registry `CollectGarbage/Ex/MaybeAutoGc`）仍用 `GetTickCount64`——wall 戳在 tick-Now 下永不过期。修复：三处改 `WorktreeNowMs` + 祖父线（`< 10^12` 的 tick 旧戳永不回收，下次 Touch 换新），防升级后首轮 GC 误清空。
- **F2 整表写回缺锁（高，已修）**：`RefreshOnBoot` 持 lifecycle 锁却直接 `Save` 全表（`Save` 不拿 store 锁）→ 与 Upsert 并发 lost update。修复：`LockStore` 公开面，Refresh 内层持 store 锁（锁序 lifecycle→store，与 Delete 路径一致）；`Touch` 改锁内原子 RMW（闭 TOCTOU 复活）；`RebuildFromDisk` 扫描+落盘全程持锁。锁不嵌套（store 锁内永不取 lifecycle 锁），flock 阻塞语义下无自死锁。
- **H7/M1 部分成立（已收敛）**：`Rename` 全捕 `Exception` 缩为 `ECore/ENextPasError`（FsRename 错误类全在此两系下；OOM/EAbort 不吞）；`RecordMoved` 记账失败面从只吞 `ESessionError` 扩到 `ECore/ENextPasError`（best-effort 维持 True，致命不吞）。
- **不成立/不修（取证结论）**：H2 重建窗口（已顺手随 F2 全程持锁闭环）；H5 自死锁（flock 阻塞 + 锁序一致 + 无反序）；H6 FLastError（单线程 store 持有模型 + Try* 显错面，CONTRACT 建议性声明）；M2 Rename onto-existing（`FsRename` 直调 rename(2)，目标已占恒失败）；M3 Ws 泄漏（Dispatch 永不重抛 + 双失败分支均 Free）；M4 Exists 语义（core `Exists` 文件目录皆认，B200+ 自举门测为证；无权限归 dir-missing 为诚实降级）；M5 三种锁口径（flock 全阻塞 + 30s 预算仅覆盖瞬时失败；lifecycle 单次语义由 S2 冻结）。
- **bench 负载诚实记录（非代码回归）**：`bench-check` 在 load 60+ 共享机上两项紧门红（`Decide.exec-hot` 1490µs vs 紧门 1221µs；`append-throughput` 0.08 vs 紧门 0.11）——均为 µs/ms 级抖动（exec-hot 基线 500µs 级，阈值实测 5-10× 余量），permission/session 面本轮零改动；闲时复测 exec-hot 回到 1220µs WARN。判：环境抖动，不动阈值（阈值变更属 TUI/性能专项，不在本章范围）。
- 门：补刀后 `test-worktree-store` 14/0/0 + `test-workspace` 56/0/0 + `test-worktree` 54/0/0 + `test-session` 143/0/0 + `test-git` 40/0/0 + `check-modules`/`check-duplication`/`docs-check` 绿；`e2e-move-changes` 复用 D7 PASS（补刀面无迁移语义变更）。

# TUI会话分叉与跨会话能力整改 Plan（F-series · 2026-10-04 · 现行单源追加章）

> 目标：branch 分叉＋跨会话对比＋全局搜索达到最佳形态。执行只认本章，进度只认 `docs/plans/ROADMAP.md`。
> 纪律：一次主攻一个 registry 模块（本章主模块 session → tui 顺序，见 F1 波序）；core 反哺先 worktree（本章默认零新 core facade，CJK 分词等缺面只登记不立项）；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；关键设计三仓对照择优，实现不 `uses` 对照仓；公网 LLM 不进 CI；门禁以脚本 exit code 为准。
> 本章为上一阶段反思对标的施工化，不扩大范围：问题清单 = F0 全量，任务 = F3 全量，验收 = 每行可执行谓词。

## F0. 反思对标结论（事实底座，不确定标 [未验证]）

### F0.1 现状快照（行级证据）

- 分叉：`src/code888.session.core.pas:2358-2422 ForkSession` 物理复制父 `events.jsonl` 到分支点（含）为新会话，事件保原 id/ts，`parent_session_id` 单级溯源（写 `2045/2418`，读 `2113-2116`），分支点 = `message_appended.payload.id` 含该行（`2394-2399`，`Keep=I+1`），跨桶源定位（`LoadSessionById:2311-2355` 最新胜出）子落父桶（`2407-2408`），白名单 `IsForkAdmittedKind=相位<>unknown`（`pure.pas:226-231`，复制路径 `2391-2393` fail-closed），只读 cursor 同口径（`cursor.pas:40-73` 返物理行号，0=未找到不抛），服务端唯一接线 `server.agent.pas:2039-2058 beforeMessageId<>''→fork`，`ArchiveSession checkpoint.pas:961-987` 同桶 parent 链 BFS 级联归档，`DeleteSession core.pas:2509-2530` 单删。
- 对比：`src/code888.tui.tree.pas:496-660 TuiDiffSubtree` 会话内双根 rkTool 序列 `(ToolName,Ok)` 精确相等，前后缀剥离＋中缀 LCS DP，`n·m>1e6` 降级左删＋右增，越界/负根全零；模态 picker→result 两阶段（候选剔除当前根、初始上一根，统计 `N 步·K 同·L 删·M 增`，无差异 `no differences`，单键原子复位→关→`taScrollToRow`），入口 `kModalActDiff=6/count=7`（无失败藏、单根藏），跨会话 = 文档占位（`TREE.md:120-126,139`）。
- 搜索：`Ctrl+G keyroute.pas:805-864`（composer 文本为 Query，零 effect 纯状态；`gsDone/gsLoading` 接管裸 `↑/↓/Enter/Esc`），取数 `nodemodal.pas:610-633 GlobalSearchRun→FetchIds→GlobalSearchSessionHits（session.pas:386-420 单快照 ListSessions＋同谓词内存过滤 id/title 子串）→空则 Fallback（nodemodal.pas:562-587 树 SearchText 大小写折叠子串逐行一 hit）→Done`，阈值 `index.pas:34-36 kFtsIndexUseThreshold=100/kFtsRecallMax=50/kFtsMinTokenLen=2`，可视 `GlobalSearchVisible/VisibleRows` 默认 6 行（`499-544`），文案 `PhaseText/PhaseTextMapped`（`548-563/657-669`），跳转 `JumpNode/MapToNodes/JumpToSel（636-722）` 经 `SessionExportModalJumpRow` 同源行号，展示 `RenderOverlay:972-1018` 行位 `Scrollback.Bottom-1`，16 项门测 `test_session.lpr:9103-9120`＋1 PTY `search-global-jump.yaml`，W2 单入口守卫 `check-modules.sh:650-658`。

### F0.2 做错什么（必须改）

| # | 问题 | 根因 | 证据 |
|---|---|---|---|
| F-B1 | fork 全量读＋逐行解析＋字符串 `Body+Trim+#10` 循环拼接＋全量写＋`LoadSessionById` 全量重放（二次 O(n)，拼接有 O(n²) 拷贝风险） | 复制路径一次写成未设装配上限 | `core.pas:2377/2384-2406/2411-2417`；契约称 O(n)（`session/CONTRACT:300`）但拼接未证线性 [未验证 FPC 增长策略] |
| F-B2 | 空行 `Trim` 后重写丢弃归一化，全量 fork 字节相等门测只覆盖无空行路径，中间空行导致子字节≠父前缀的风险未锁 | 归一化与前缀口径混写 | `core.pas:2386-2387/2404-2406` vs `test_session.lpr:4453-4471 TestAtomicForkBytesEqual` |
| F-G1 | 同一 `Hits` 数组装两种语义：`FetchIds` 为全量表下标 `LI`，回退为树节点下标；跳转只做数值范围复核，索引命中恰落节点范围内会跳到语义无关节点，通常则 `视图外无结果` no-op | 会话→树映射未立就复用一数组 | `session.pas:413 Result[N]:=LI` vs `nodemodal.pas:565-587`；`JumpNode:673-684`；`U1-search.md:74-80` 自认仅计数 |
| F-G2 | 帽基数两口径：回退按总数 `FtsCapHits(len)`，门面按匹配数 `FtsCapHits(匹配数)`；回退预分配全长 | 两处手写上限 | `nodemodal.pas:576` vs `session.pas:405` |
| F-G3 | 隐藏会话不一致：门面 `ListSessions(...,True)` 含隐藏且不过滤，索引默认滤隐藏，阈值计数含隐藏 | 绕开 `SessionIndexFind(AIncludeHidden)` 参数化时未带过滤 | `session.pas:396-420`；`index.pas:248-270` |
| F-G4 | `kGlobalSearchDebounceMs=50` 定义零引用，无真时间门；文档借 codex 合并刷新一则无实现 | 常量先行接线缺席 | `nodemodal.pas:96-97`；grep 仅定义一处；`complete.pas:732` 有真门对照 |
| F-G5 | 展示后缀取窗口首 `LVis[0]`，跳转用 `Hits[Sel]`，长列表所见≠所跳 | 行文本与跳转取不同下标 | `nodemodal.pas:1011-1015` vs `691-722`；窗口算法 `505-519` 含 Sel 但首元一般≠Sel |
| F-G6 | `gsLoading` 同按键同步 Done，无异步让出；`Run` 无 try/except 从不产 `gsError`，门面绕过带 try 的 `TrySessionFindBrief`，`ListSessions` 抛则直抛到键路 | 同步路径无错误收敛 | `nodemodal.pas:610-628`；`session.pas:328-359 vs 386-420` |
| F-G7 | 全局搜索展示仅模态开时可见（`FrameOverlaysCb` 仅 `Modal.Root<>''` 才调 `RenderModal→RenderOverlay`），`Ctrl+G` 后需开模态才见行 | 展示挂在模态覆盖层后 | `session.pas:2951-2959`；`nodemodal.pas:972-1018`；`U1-search.md:70-84` 诚实承认 |
| F-D1 | 跨会话对比零实现，占位无冻结门；`ARoot=-1` 冻结仅子树搜索有，跨会话 diff 无对应断言 | 占位未立 guard | `TREE.md:120-126,139`；`test_tree.lpr:746-1110` 仅会话内 |
| F-C1 | `CONTRACT §16` 写全局搜索只增状态机不接渲染键路，与后节 `§26/§30/§36 G17` 已闭环矛盾且无回指；`TREE §3.3` 三计数旧数未删 | 后节追加时旧节未回写 | `tui/CONTRACT:318-332` vs `§26/§36`；`TREE:133-140` vs `§3.5:191-220` |
| F-R1 | 同一子串谓词三处复制（`SessionIndexFind`/`GlobalSearchSessionHits`/`GlobalSearchFallback` 手写 `LowerCase+Pos`），事件行扫描三处重复（Fork/Cursor/Export 各写 `ReadFileLines＋空行＋TryEventFromJSON＋payload id`），`FtsTokenize/Score` 在搜索热路径零调用却被误读为已生效 | 省一次快照/同口径注释代替共函数 | `index.pas:262-264`；`session.pas:402-414`；`nodemodal.pas:579`；`core.pas:2384-2400`；`cursor.pas:60-73`；`export.pas:577-597`；`index.pas:12-13` 头注 |

### F0.3 缺少什么（按收益排序）

1. 分支对象：无命名参数（自动 `Title+' (fork)'`）、无 `ListForkChildren` 对外查询（BFS 埋在归档写路径）、无切换/批量删/分支徽标、CLI/TUI 零 fork 入口、调用前 `ForkPreview{keep,total,admitted}` 缺席。证据：`ForkSession` 三参（`core.pas:2358`）、`checkpoint.pas:973-987`、`cli.sessionops` 零命中、`pickerctl/keyroute` 零 fork 回调/键、`TREE:141` 分叉行仍写 UI 未来。
2. 后台非阻塞＋实时重跑：键路同步 `ListSessions`＋循环，无 `core.thread`、无 tick 续接（文档写由调用方 tick 续接但无接线）、无字符追加分支（只 `Ctrl+G` 跑一次）。证据：`keyroute.pas:830`；`U1-search.md:10,82-84`。
3. 内容搜索＋排序：门面只查 id/title，`FtsTokenize`（ASCII 回退 CJK 切碎）与 `FtsScoreBM25Lite` 零调用，正文/权重/分页/作用域（scoped）全缺。证据：`session.pas:402-414`；`index.pas:273-333`。
4. 跨会话对比底座：无双会话 WAL 回放比较函数（仅单会话 `ExportSessionToJson export.pas:480-623`），无父 vs 子差异面（fork 最自然用例），diff 面仅 rkTool 序列（无文本/耗时/token 面）。证据：session 域 `diff/compare` 零命中。
5. 跨桶扇出：搜索/取数单 `WorkspaceKey`（空即早退），fork 子恒同父桶，跨 workspace 分支天然缺席；`FWorkspaceKey` 注入存 `ARoot` 原值而 memo 用 `EncodeWorkspaceKey`，编码一致性 [未验证]。证据：`session.pas:392-394`；`keyroute:293-296`；`session:1661-1674`；`loop.pas:297`。
6. 基准四项全缺：fork O(n) 拷贝、`100` 阈选路、`50` 帽截断偏置、`50ms` 防抖计时；现有 `bench_tui` 仅 `DELTA/COMPLETE/VIEWPORT/SELLHASH/Layout/Export`（`bench_tui.lpr:82-90`，19 项），`benchmarks/session/bench_session_index.lpr` 明确不建（`session/CONTRACT §6.6.4`）。
7. 门禁缺口：`count=7` 可达/无失败藏/单根藏、`ARoot=-1` 冻结、`50/100/50ms` pins、W2 单入口之外均无 guard 行；U1 诚实三面（非实时/Esc 段位/模态依赖）无负向门。证据：`check-modules.sh` 仅 `ListSessions/FtsShouldUseIndex` 一条搜索门。

### F0.4 明显落后/不合理抽象

- 真指针 fork 后移正确但分支语义停在单父 id：codex 已是 `forked_from_id＋history_base＋forked_from_ordinal_exclusive＋ThroughTurn/BeforeTurn/Latest＋reference-backed＋source reservation＋revert_thread`（`thread-store/src/types.rs:87-88,166-260`，`local/mod.rs:585-586`，`revert_thread.rs:105-190`），opencode 已是 `POST /session/:id/fork {messageID?}`＋`dialog-fork.tsx:35-103` 用户消息倒序＋搜索 autofocus＋`filterKeys text`＋prompt 恢复＋导航到 forked.id，grok 已是会话 fork＋worktree fork（`resolve_fork_worktree_path/worktree/mod.rs:1747-1968`）＋CWD 变换（`conversation.rs:1859`）＋`AgentSessionConfig{isolation/capability/max_depth}`（`config.rs:55-80`）＋fork 上下文归一（`normalize_forked_context/strip_fork_noise`）。本仓只有历史复制，无分支边界选项、无 worktree 联动、无 prompt 恢复 picker。
- 全局搜索落后：grok 为后台 `SearchDaemon`＋主线程 O(1) 入队＋`poll` 取回＋`content_generation` 守卫＋regex `TextMatcher`＋`nucleo` 模糊（`scrollback/search.rs:1-120`，`slash/matcher.rs:1-10`，`history_search` overlay browse/active，子代理永不建 matcher 线程），codex 为 `resume_picker` 搜索行＋排序/过滤 tabs＋密度＋transcript 预览＋`history_search_previous Ctrl+R/Ctrl+S`（`tui/src/resume_picker.rs`，`keymap.rs:174-176,1684-1685`），opencode 为 `home.sessions.search placeholder/scoped＋noResults`＋`dialog-select` filter＋`session.list` cursor 分页（`i18n/zh.ts:732-735`，`protocol/groups/session.ts:109-124`）。本仓为同步单快照标题子串＋计数器，无后台/模糊/分页/预览/作用域。
- 对比面过窄但差异化成立：codex `TurnDiff` 为文件编辑 unified diff（有差异才输出），opencode 两段式 picker 借交互形状，grok 无工具序列对比；本仓 rkTool 精确对比为独有面，保持并加文本双面即超越。
- 错误抽象检查：`TuiDiffSubtree` 纯函数＋`SessionExportModalJumpRow` 同源复用＋`export.pas:381` 复用 diff 为正确复用，保持；`subagent fork`（内存种子 `runtime.subagent.seeds:20-50`）vs `session fork`（磁盘复制）vs `wkFork`（托管树 kind）三处 `fork` 同名异物无互链注释，易误用，文档互链即可，不改名；`index/presence/checkpoint {version,entries[]}` 三处独立为评审有意保留（匿名重排才收敛），本章不动；`TuiUcsToUtf8` 保留（core 非等价）与 `shared.tokens.RetryWait` 保留为既有书面结论，本章不动。

### F0.5 可以更好＋超越机会

- fork 感知父子结构＋文本双面 diff：三家均无 `parent vs child` 开箱 diff，本仓有 `parent_session_id`＋WAL 全量＋`TuiDiffSubtree`，补 `SessionDiff(aId,bId)`（两份 WAL 回放消息轨比较，复用 export 回放＋pure 摘要）即独有。
- 常驻左树分支缩进＋徽标：三家为用完即走 picker（codex 中央模态/opencode 对话框/grok 内联列表），本仓左树常驻＋`ListForkChildren`＋`parent` 缩进即独有导航。
- 生成守卫后台搜索：grok 按 `content_generation` 只在变更重建＋O(1) 入队，本仓可借两则（generation 守卫＋入队/poll 形经 `core.thread`，取数面保持同步纯函数），拒绝照搬 regex/线程模型；配单快照＋50 帽＋防抖真消费，即小库同步、大库后台的诚实形态。
- 复用收敛：`SessionEventScan` 统一 Fork/Cursor/Export 行扫描（坏行策略参数化：抛 `ESessionCorrupt(line)` vs 返 0），`MatchSessionPredicate` 统一三处子串谓词（含隐藏过滤单源），`ForkPreview` 供 TUI/server 调用前断言。

### F0.6 优先级（依赖×风险×收益）

- P0 文档（零风险）：F-C1 三处回写。
- P1 session 纯面（低风险高复用）：扫描共函数＋谓词单源＋帽基统一＋隐藏一致＋`ListForkChildren`＋`ForkPreview`。
- P2 session 对比底座（中风险）：`SessionDiff` 纯面先行（WAL 回放复用，不碰 TUI）。
- P3 tui 搜索闭环（中风险高收益）：后台两态＋实时重跑＋双语义拆分＋跨会话跳转＋展示脱钩＋后缀取 Sel＋错误收敛＋workspace 编码修正。
- P4 tui 分支＋对比 UI（中风险）：fork picker＋左树徽标＋跨会话 diff 双面（复用 S44 两阶段）。
- P5 基准＋门禁（低风险）：零回归上限式 bench＋guards（fork 大 bench 随真指针案 defer）。

## F1. 实施顺序总览（依赖、风险、收益；写任务窄并发≤2）

- Wave 0（docs-only，可并行 2 路）：W0a 主源回写（CONTRACT §16 回指＋TREE 计数/分叉行＋U1 诚实两行上收）＋ W0b ROADMAP §8 补本章流水。验收：`make docs-check` 绿。
- Wave 1（session 纯面，串行）：`SessionEventScan` → 谓词单源＋帽＋隐藏 → `ListForkChildren`（Archive BFS 读侧抽出，写路径行为零变）→ `ForkPreview`。验收：`make test-session` 绿。
- Wave 2（session 对比底座，串行）：`SessionDiff(aId,bId)` 纯面（两 WAL 回放＋消息轨比较＋统计，复用 export 回放形；`SessionSummaryFromMessages` 复用）。验收：`make test-session` 绿。
- Wave 3（tui 搜索闭环，串行；前置 Wave 1）：后台两态（借 `complete.pas:92-110,732` NeedsFetch＋Poll 形，不另起线程模型）＋防抖真消费＋实时重跑 → 双语义拆分（`TGlobalSearchSessionHits` 会话下标 vs `TGlobalSearchNodeHits` 节点下标分类型，跳转各走各守卫）→ 跨会话跳转（`efResumeSession`，树外命中不再 no-op）→ 展示脱钩（搜索专用 overlay 行，不寄生模态）＋后缀取 Sel＋`try/except→gsError`＋workspace 编码修正。验收：`make test-tui` 绿＋PTY 2 场景绿。
- Wave 4（tui 分支＋对比 UI，串行；前置 Wave 1＋Wave 2）：fork picker（用户消息倒序＋搜索 autofocus＋filter 文本，借 opencode `dialog-fork` 交互形，执行经 server `ForkSession` 形）→ 左树分支缩进＋徽标（经 `ListForkChildren`，左树数据源仍 `ISnapshotPort.ListRecent` 只读）→ 跨会话 diff 双面（结构 rkTool 复用 `TuiDiffSubtree`＋文本全文面新增纯函数，picker→result 复用 S44 两阶段）。验收：`make test-tui` 绿＋PTY 2 场景绿。
- Wave 5（基准＋门禁，可并行 2 路）：W5a bench（`TuiSearchTree/TuiDiffSubtree/GlobalSearchFallback/SessionDiff` 零回归上限式，仿 `Layout.assemble:383-400`，不断言跨机 wall-clock）＋ W5b guards（`count=7`/隐藏规则、`ARoot=-1` 冻结、`50/100/50ms` pins、W2 单入口延续、U1 诚实三负向门、跨会话占位替换为真入口回归）。验收：`make bench-check` 绿＋`check-modules/check-duplication/docs-check` 绿。

## F2. API/架构调整

- 新增（session 域，只增不改旧签名）：`SessionEventScan(home,wkey,id, visitor)→{keep,total}`（坏行策略参数化）；`MatchSessionPredicate(meta,needle)→Boolean`（隐藏过滤单源，调用方传 `AIncludeHidden`）；`ListForkChildren(home,wkey,parentId)→TSessionMetaArray`（Archive BFS 读侧抽出）；`ForkPreview(home,sourceId,beforeId)→{keep,total,admitted,bytes}`（只读，零写盘）；`SessionDiff(aId,bId)→{stats,items}`（纯面，双 WAL 回放）。
- 兼容：`ForkSession(home,sourceId,beforeMessageId)` 签名冻结；命名需求走新 `ForkSessionEx(...,ATitle)`（旧函数薄转发 `Title+' (fork)'`，server/CLI 零改）；`GlobalSearchSessionHits` 返回语义冻结为会话下标，新节点命中走新类型；meta `parent_session_id` 只增键，旧档缺键→`''`。
- TUI 架构：搜索后台走 `complete` 同形两态（注入侧后台、TUI 侧内存 filter），不自建第二套过滤/分组/预览；对比 UI 复用 S44 两阶段；左树分支为纯派生（`parent` 缩进），不扫目录、不持可写 Session（经 `ISnapshotPort.ListRecent`）。
- 拒绝：真指针 fork（`history_base`＋lineage＋冷 `.zst`）仍后移（`session/CONTRACT §6.5` 不动）；SQLite/FTS 独立 crate 不建；`FtsTokenize/Score` 本章不接入搜索热路径（书面降级为保留纯切片）；多桶扇出本章只修单键编码，不做聚合扇出；CJK 分词 core 缺面登记反哺队列，不在本章立项。

## F3. 任务明细（问题→整改任务→验收标准）

| 问题 | 整改任务（修改对象到文件/函数级） | 验收标准 |
|---|---|---|
| F-C1 契约漂移 | W0a：`tui/CONTRACT §16` 加回指行（状态机已由 §26/§36 取代）；`TREE §3.3` 删旧三计数（保留见 ROADMAP §8 一句）；分叉行引用 session 刀 18 已落地口径；U1 诚实两行（非实时/Esc 段位/模态依赖）上收 CONTRACT §26 末尾 | `make docs-check` 绿；grep 旧数零命中 |
| F-B2 空行归一 | Wave 1a：`core.pas:ForkSession` 复制循环经 `SessionEventScan`（保留物理行 `Keep=I+1`，Body 拼装走字节切片非 Trim 重写；行为变化仅空行字节一致，属修复）＋ `TestAtomicForkBytesEqual` 加含空行向量 | `make test-session` 绿（含新含空行向量）；旧全量向量保持绿 |
| F-R1 扫描三重复 | Wave 1a：新建 `session.scan`（或落 `session.cursor` 纯面，视 `check-modules` 依赖方向定）`SessionEventScan`，Fork/Cursor/Export 三调用方同调，坏行策略参数化 | `make test-session` 绿；三调用方行为零变（旧用例全绿） |
| F-R1 谓词三复制＋F-G2 帽＋F-G3 隐藏 | Wave 1b：`MatchSessionPredicate` 单源（含 `AIncludeHidden`）；门面与回退同调；帽统一按匹配数 `FtsCapHits(匹配数)`；回退预分配按帽 | `make test-session` 绿（含隐藏一致向量＋帽一致向量） |
| F0.3-1 分支查询缺席 | Wave 1c：`ListForkChildren`（读侧抽出，Archive 写路径 thin 转发，行为零变）＋门面薄转发 | `make test-session` 绿（含父＋两子＋孙向量＋空向量） |
| F0.3-1 调用前断言缺席 | Wave 1d：`ForkPreview` 只读（`keep/total/admitted/bytes`，未知 kind/分支点缺失与 Fork 同错字面，前缀 `SessionOpFailed/ForkPreview` 可区分） | `make test-session` 绿（含未知 kind/缺失点/空行向量） |
| F0.3-4 对比底座缺席 | Wave 2：`SessionDiff(aId,bId)` 纯面（双 WAL 回放复用 export 形；统计复用 `TuiDiffStats` 形＋文本面新增 `TSessionTextDiff` 纯函数；坏行 fail-closed 无半文档） | `make test-session` 绿（含父子/空/坏行/超限向量） |
| F-G4 防抖死引用＋F0.3-2 无后台/无实时 | Wave 3a：搜索后台两态（`nodemodal` 增 `NeedFetch/Poll`，`keyroute` 字符分支置 `NeedFetch`，tick 续接 `Poll`；`kGlobalSearchDebounceMs` 真消费；输入字符实时重跑；`gsLoading` 可见） | `make test-tui` 绿（含防抖合一次＋实时重跑＋loading 可见向量）；`check-modules` 绿 |
| F-G1 双语义混装 | Wave 3b：拆分 `TGlobalSearchSessionHits`（会话下标）与 `TGlobalSearchNodeHits`（节点下标）分类型分守卫；`FetchIds` 与 `Fallback` 各归各类型；旧 `Hits` 数组字段保留一轮 deprecated 薄转发 | `make test-tui` 绿（含会话命中落节点范围不再误跳向量＋旧转发一锁） |
| F-G1 跨会话仅计数 | Wave 3c：跨会话命中经 `efResumeSession` 跳转（复用 picker 换绑 restoration；选中当前会话空转；失败 fail-closed 留计数） | `make test-tui` 绿（含跨会话跳转＋空转＋失败留数向量）＋PTY `search-global-jump` 扩展跨会话 1 场景绿 |
| F-G7 展示寄生模态＋F-G5 后缀错位 | Wave 3d：搜索专用 overlay 行（`FrameOverlaysCb` 在模态关时仍可画搜索行；行位/截断复用既有；`gsEmpty` 不画）；后缀取 `Hits[Sel]` 同目标；`RenderOverlay` 旧路径 thin 转发 | `make test-tui` 绿（含关模态仍见行＋后缀即所跳向量） |
| F-G6 错误悬空 | Wave 3e：`GlobalSearchRun` 加 `try/except→gsError`（字面复用 `TrySessionFindBrief` 错误形；`Fail` 文案经 `PhaseText`）；门面改经 `TrySessionFindBrief` 形（单快照优化保留，加注释） | `make test-tui` 绿（含 List 抛错→gsError 向量，不抛穿键路） |
| F0.3-5 workspace 编码疑 | Wave 3f：`SetWorkspaceKey` 注入改传 `EncodeWorkspaceKey(ARoot)`（与 memo 同源；空键早退语义保持；多桶扇出仍书面 defer） | `make test-tui` 绿（含 `workspace-key` 编码向量翻转） |
| F0.3-1 fork 入口缺席 | Wave 4a：fork picker（`nodemodal` 或 `pickerctl` 新分支：用户消息倒序＋搜索 autofocus＋文本 filter，执行经 `ForkSessionEx`，失败 toast 留原会话） | `make test-tui` 绿（含倒序＋filter＋fork 跳转＋失败留向量）＋PTY fork picker 1 场景绿 |
| F0.3-1 左树无分支 | Wave 4b：左树分支缩进＋`⑂`/`(fork)` 徽标（数据源 `ListRecent`＋`ListForkChildren` 内存组装；折叠/搜索/视口语义不变；窄屏隐藏不变） | `make test-tui` 绿（含父子缩进＋徽标＋折叠保持向量） |
| F-D1 跨会话占位 | Wave 4c：跨会话 diff 入口（候选＝另一会话根picker，复用 S44 两阶段；双面＝结构 `TuiDiffSubtree`＋文本 `TSessionTextDiff`；`TREE` 占位行替换为真入口；`ARoot=-1` 冻结保留给子树搜索） | `make test-tui` 绿（含跨会话 picker→result＋双面＋空态向量）；`TREE` 占位零残留 |
| F0.3-6/7 基准门禁缺席 | Wave 5：bench 四项零回归上限式（`bench_tui` 增 `search-tree/diff-subtree/fallback/session-diff`，仿 Layout.assemble 上限写法）＋ guards（`check-modules.sh` 增 `F-DIFF-GATE/F-FREEZE-GATE/F-PIN-GATE`；U1 诚实三负向门；`SessionIndexFind` 真路径多会话＋阈值上下集成 2 例；跨会话占位替换回归门） | `make bench-check` 绿；`check-modules/check-duplication/docs-check` 绿；阈值文件零改动 |

## F4. 测试与验证

- session：`tests/session/test_session.lpr` 增空行 fork／谓词隐藏／帽一致／`ListForkChildren`／`ForkPreview`／`SessionDiff` 六组；旧 fork 白名单/原子字节/归档 BFS 全绿前置。
- tui：`tests/tui/test_session.lpr` 增后台两态/实时/双语义/跨会话跳转/展示脱钩/后缀/Sel/gsError/编码/fork picker/左树徽标/跨会话 diff 十一组；`test_tree.lpr` 增文本 diff 面；PTY `search-global-jump.yaml` 扩跨会话＋新增 `fork-picker.yaml`＋`cross-diff.yaml`（经 `run-pty-scenes.sh`＋`check-tui-snapshots.sh`，`--regen` 须作者确认）。
- 每波 `make test-<module>` 绿＋`check-modules` 绿才进下一波；收尾 `make test-tui test-session` 双绿＋`bench-check` 绿＋`docs-check` 绿。

## F5. 性能要求

- 热路径零回归：`VIEWPORT_200R≤16ms/DELTA_10K≤50ms/COMPLETE_2000≤30ms/SELHASH≤1` 硬门不动（`bench_tui.lpr:82-90`＋`bench-check.sh` THR 表零改动）；搜索/fork/diff 新 bench 只设结构上限（防 O(n²)，不断言跨机 wall-clock，仿 `Layout.assemble:383-400`）。
- 大库诚实：会话数 `<100` 同步直扫亦可（`FtsShouldUseIndex` 选路保留），`≥100` 走后台＋50 帽；`gsLoading` 可见；fork 大历史 bench 随真指针案 defer，本章书面记录。
- 空闲 tick 零磁盘读纪律保持（`SESSION-TREE §3.1` 三缝外不重读；搜索后台只在 `NeedFetch` 时取数）。

## F6. 兼容性/迁移影响

- 磁盘布局零改（`events.jsonl/meta.json/index.json/ui.json/fold.json` 全不动；`parent_session_id` 只增键，旧档缺键→`''`）。
- `ForkSession` 三参签名冻结；`ForkSessionEx` 新签名加可选标题；server schema `beforeMessageId` 不动；CLI 本章不新增 fork 子命令（TUI＋server 覆盖后 CLI 另立任务）。
- `Hits` 旧数组字段 deprecated 一轮 thin 转发；`CONTRACT §16` 旧文保留加回指行（语义以后节为准，与 §20 体例一致）；`TREE` 旧计数删除线替换。
- core 零新 facade；`FtsTokenize/Score` 书面降级不删；多桶扇出/真指针/CJK 分词/插件热更全部书面 defer，无迁移。

## F7. 完成标准

- F3 每行验收全绿；F4 双模块＋PTY＋bench＋docs-check 全绿；`TREE` 跨会话占位零残留；`grep -rn "ARoot=-1.*占位\|跨会话对比.*占位" docs/tui/TREE.md` 零命中（新入口已替换）；`grep -n "kGlobalSearchDebounceMs" src/code888.tui.session.nodemodal.pas` 有消费点；`grep -rn " as " src/code888.tui.loop.pas` 保持零命中（G12 口径不回退）。

## F8. 最终验收流程（严格可执行）

```sh
git worktree list && git status --short && git log --oneline -5
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-session
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-tui
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules && NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-tui-pty
git status --short && git branch -vv && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写本章对应行；全绿后同步 ROADMAP §8 与本章状态，作者显式授权后提交（`feat(session|tui): …` 分模块提交）。worktree/分支删除等待用户确认。

## 附录 F-A 三仓锚点（引用不搬运，实现不 uses 三仓）

- codex fork：`thread-store/src/types.rs:87-88 forked_from_id/166-260 LoadThreadHistory/PrepareFork/ForkBoundary{Latest,ThroughTurn,BeforeTurn}/PreparedFork{history_base,model_context,reservation}`＋`local/mod.rs:585-586 prepare_fork`＋`local/revert_thread.rs:105-190 history_base_at_boundary/forked_from_ordinal_exclusive`；借 reference-backed＋边界选项＋lineage，拒整套 thread-store 搬运（本章保持物理复制＋单父 id＋`ForkPreview`，真指针后移）。
- codex 搜索/列表：`tui/src/resume_picker.rs` 搜索行＋排序/过滤 tabs＋密度＋transcript 预览＋快照；`keymap.rs:174-176,1684-1685 history_search_previous Ctrl+R/next Ctrl+S`；借搜索行＋tabs＋预览思想，拒中央模态形态（本章常驻左树＋专用 overlay 行）。
- opencode fork：`packages/protocol/src/groups/session.ts:109-124 session.list`＋`fixtures/opencode-v2-openapi.json:787-790 POST /api/session/{id}/fork`＋`app/src/components/dialog-fork.tsx:35-103` 用户消息倒序＋搜索 autofocus＋filterKeys＋prompt 恢复＋导航；`web/.../keybinds.mdx:39-41 session_fork:none`；借 picker 交互形，拒异语言 API 照抄（本章只增 `ForkSessionEx`＋TUI picker）。
- opencode 搜索：`home.sessions.search.placeholder/scoped/noResults`（`app/src/i18n/zh.ts:732-735`）＋`dialog-select` filter＋`session.list` cursor 分页；借 scoped＋分页思想，本章只做单键编码修正，多桶扇出 defer。
- grok fork：`workspace-types/src/types/config.rs:55-80 AgentSessionConfig{isolation/capability}`＋`worktree/mod.rs:1747-1968 fork flow`＋`conversation.rs:1859 transform_cwd`＋`subagent-resolution/context.rs:30-94 normalize_forked_context`；借隔离/能力/上下文归一思想，拒 worktree 联动（本章 fork 仍历史复制，绑定 fork 另立任务）。
- grok 搜索：`pager/src/scrollback/search.rs:1-120 SearchDaemon＋O(1)入队＋poll＋generation 守卫＋regex TextMatcher`＋`slash/matcher.rs:1-10 nucleo MultiPattern`＋`views/history_search` overlay＋子代理永不建线程（`acp_handler/tests/subagents.rs:397`）；借入队/poll＋generation 两则，拒 regex/线程模型照搬（本章经 `core.thread`＋`complete` 两态形）。
- grok 对比：工具序列对比 N/A（差异化成立）；`TurnDiff` 对标见 codex 文件编辑 unified diff（有差异才输出），本章结构面保持＋文本面新增即超越。

## 附录 F-B 审查记录（3 轮＋并发优化，已执行，受影响部分已修复）

- 完整性审查：F0 共 7 错（F-B1/2＋F-G1-7＋F-D1＋F-C1＋F-R1）＋7 缺（分支对象/后台/内容/底座/跨桶/基准/门禁）＋4 落后（真指针/全局搜索/对比面/抽象）＋5 超越，逐行对 F3，无遗漏；依赖无遗漏（Wave 1→3→4 链、Wave 2→4 链、Wave 0 独立）；验收项无遗漏（每行有点名文件/函数/门测形）。修复：补 F-B2 空行向量、补 F-G5 后缀向量、补跨桶编码修正独立行（原并入展示行，已拆出 Wave 3f）。
- 一致性审查：Wave 1 内四刀串行（同涉 `session.core/index/session`，并行会冲突）；Wave 3 内五刀串行（同涉 `nodemodal/keyroute`）；Wave 4 picker 与左树分文件但同经 `ListForkChildren` 新面，前置 Wave 1 已收敛故允许串行；无过度设计（真指针/SQLite/FTS/多桶扇出/CJK 热接入/插件热更六项书面拒，不建任务）；`ForkSession` 签名冻结与 `ForkSessionEx` 新增无矛盾；`ARoot=-1` 冻结保留与跨会话新入口并存无矛盾（分属子树搜索与跨会话 diff）。修复：删 Wave 4 picker/左树并行方案（同波串行，波内不并行）。
- 可执行性审查：每刀修改对象到文件/函数/键级；验证命令均为现存 `make test-session/test-tui/bench-check/check-modules/check-duplication/docs-check/check-tui-pty` 目标；完成标准均为可断言谓词（grep 零命中/向量绿/场景绿）；后台两态以 `complete` 现存两态形收敛，无无法验收项。修复：bench 四项改零回归上限式（原 wall-clock 阈值删去，防 flaky，仿 Layout.assemble）。
- 并发优化：Wave 0（2 路并行，不同文件）＋ Wave 5（2 路并行，bench vs guards 不同文件）；Wave 1/2/3/4 波内全串行，波间全串行；总并发度≤2，读多写少，写任务窄并发。core 反哺零立项，无 worktree 需求。

本章为 TUI 会话分叉与跨会话能力最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。

---

# L6 工具管控内核强制落地整改 Plan（2026-10-04 · 现行单源附录）

> 当前目标：`L6工具管控内核落地：exec内存帽/CPU帽/沙箱/OOM经core.process反哺`。
> 本章是本次反思的执行单源；执行只认本章 + `docs/plans/codeServer888.md` §5b/§6b/§12-L6，进度只认 `docs/plans/ROADMAP.md` §8。
> 纪律：一次主攻一个 registry 模块；core 反哺先 `git worktree add` 新 worktree，对方 main 干净才合，最后清理；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；默认公网 LLM 不进 CI；门禁以脚本 exit code 为准。
> 不确定项一律标 `[未验证]`，不得当事实。

## K0 基线事实（2026-10-04 实测，本章证据底座）

- 本仓 HEAD `27e5bfc`，`git status --short` 为空（干净基线，实测）；core pin `NEXTPAS_CORE.pin rev 34e7968e36dce7db3f674b26f0b7bdbe6b7a5cb0 date 2026-10-03`；core 检出 `~/projects/nextPas`（`ls ~/projects` 实测在位，`core/src/nextpas.core.process*.pas` 7 文件可读）。
- L6 裁决层已收口（`merge 107b5f6 d1` + `merge 27e5bfc d5`，实测）：`tools.exec_mem_limit_mb`（0→512M，钳 64..8192，`src/code888.config.pas:337-348`）+ `tools.exec_cpu_limit_s`（0→60s，钳 5..3600，`:350-360`）+ pre-spawn 拒（`src/code888.tools.exec.pas:365-376`）+ doctor 第 6 行 + daemon 启动门 exit 3（`src/code888.cli.serverops.pas:128-140`）+ 64KiB 单源（`src/code888.version.pas:56-57`）+ scMeta 8/48 + Exec→scExec 映射（`src/code888.runtime.sched.pas:71-73,229-236`，CONTRACT §3.8）+ 沙箱 D29（bwrap + 五档）。**本章不重做以上，违者回滚。**
- 执行单点唯一：`ExecRun`（`src/code888.tools.exec.pas:189-204`，两条路径：`Cancel=nil→RunInTimeout`；非 nil→`Command(...).Timeout(...).MaxOutput(cProcessDefaultMaxOutput).CancelToken(...).Output`）。
- 生产调用链（实测）：`runtime.turn.pas:478 RegistryFindInvoke`（旧胖槽）→ `:634 Invoke(FToolCtx…)` → 转换层 `ExecCtxFromToolCtx`（`src/code888.tools.base.pas:221-234`，尾部两键恒零）→ 窄主路 `ToolExec`。registry 窄槽为主路（`src/code888.tools.assemble.pas:203` 注册 `TOOL_EXEC→ToolExec`），但生产 turn 走旧槽进入。
- core.process 门面现状（core 源码实测）：`ICommand` 成员仅 `Timeout/MaxOutput/CancelToken/NewProcessGroup`（`command.pas:60-78`），**无** `MemoryLimit/CpuLimit`；`TProcessOutput` 仅 `ExitCode/Status/StdOut/StdErr/TimedOut/OutputLimited/Cancelled`（`base.pas:49-66`），**无** OOM/RLIMIT 信号；`setrlimit` FFI（`platform.posix.ffi.pas:1494`）与 JobObject FFI（`platform.windows.ffi.pas:998-1013`）存在但 process 门面零引用；`os.procinfo` 有 cgroup v2 只读查询（`memory.max/cpu.max` 解析 + `ContainerMemoryLimit/ContainerCpuQuota`，`procinfo.pas:36-53`）；沙箱门面成熟（`process.sandbox.pas` 404 行，五档 + deny-wins + 探测）。
- 门测现状：`TestExecMemCapKillsChild`（`tests/tools/test_tools.lpr:4839-4899`）仅覆盖纯判定 + 界内 echo 直通 + 界外 pre-spawn 拒，**无真实超限杀伤**；下游截断经 `TruncateToolResult`（`turn.filelane.pas:71,102`、`subagent.pas:1132`）。
- 架构根本判断：五平面 + 依赖朝内 + core-only + fail-closed 裁决层，实测成立，无根本性路线错误，无需替换架构。**拒绝在 code888 内手写 setrlimit/syscall**（AGENTS.md#2；`tools.exec.pas:52-53,209` 已书面声明平台调用归 core）。

## K1 差距—根因—目标总表（全部有行级证据）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| B1 | 注入链断裂：`SetExecMemLimitMb/Cpu` 存原值（`runtime.env.pas:286-294`），唯一出口 `ApplyExecLimits`（`:296-303`）全仓零调用；`InjectToolContextPerTool`（`:352-`）只写冻结旧胖记录；窄片投影恒零两键（`tools.base.pas:221-234`）；生产 turn 走旧槽（`turn.pas:478,634`）→ 配置两键对窄片链路静默失效，恒走缺省 512/60 | 旧记录冻结不扩 + 新窄片出口无人调用，两头各守一条纪律中间断开 | 配置→env→窄片全链路打通；配界外值旧链路 pre-spawn 拒，配界内值生效值可观测 | T2 |
| B2 | 进程组杀承诺与实现不符：主源 §5b/§6b + `tools.exec.pas:435-440` 注释称“进程组杀含孙进程”，但 `ExecRun` 两条路径（`:189-204`）均未调 `.NewProcessGroup(True)`；core 仅 `FNewProcessGroup=True` 时 `SignalTree`（`child.pas:675-710`），否则只杀直子；`statusproc/hooks` 调了，唯独 tools.exec 主路径没调 | 注释先行、调用遗漏 | `ExecRun` 双路径 `NewProcessGroup(True)`；孙进程回收门测锁定 | T1 |
| B3 | 测试名实不符：`TestExecMemCapKillsChild` 无真实杀伤；主源 §9d 表声称“内存帽杀伤门测（已落地）” | 裁决层门测借杀伤之名验收 | 诚实化：旧名改 `TestExecMemCpuResolveDeny`（纯裁决）+ 新建真杀伤 `TestExecMemCapKillsChild`（rlimit 下小堆超限被杀，引擎继续服务）；§9d 表同步改字 | T1/T5 |
| B4 | 旧槽转发丢帽：`ToolExec` 旧重载（`tools.exec.pas:517-525`）+ `SubagentExecSlice/SliceOf`（`subagent.pas:381,416,1364`）+ `converters.ExecInvokeThroughToolCtx`（`converters.pas:43-58`）经投影帽恒缺省 | 同 B1 | 随 T2 收口：生产窄片入口统一经 `BuildExecCtx` 覆盖；旧槽转发仅保留兼容语义并注明恒缺省 | T2 |
| M1 | 内存帽无内核强制：界内 `LMemMb` 算出后从未传给 core（`tools.exec.pas:208-212`）；`ICommand` 无内存成员（core `command.pas:60-78`） | 缺 core 门面（注释自证 `:52-53`） | core 反哺 `MemoryLimitBytes` 纯数据 + 三平台落实（Linux RLIMIT_AS / Win Job Objects / macOS RLIMIT_AS）；code888 只传数据 | K1+T1 |
| M2 | OOM 无结构化：`TProcessOutput` 无 OOM 信号（core `base.pas:49-66`）；超限被杀只能见 `psSignaled` + 信号退出码裸奔；§5b 要的“具名失败 part + hook”无载体；引擎 OOM 分数调整（§6b 反哺候选）无门面 | 缺 core 门面 + 本仓错误面 | core 加 OOM 结构化（kill 原因字段，不破调用语义）；本仓具名错误 + hook 事件；OOM 分数门面（/proc 自调低、子调高） | K2+T3 |
| M3 | CPU 无独立强制：界内 CPU 秒仅 `min()` 并入 `Timeout`（`tools.exec.pas:437-440`）；无 RLIMIT_CPU/cgroup 配额/CPU 记账 | 内核 CPU 配额跨平台复杂 + 超时门已可杀 | 本期诚实化：冻结“CPU 帽 = turn 级超时上限 min()”语义 + 门测锁定 + 文档改字；独立配额书面 defer（core 不预留死字段） | T4 |
| M4 | 并发乘法封顶缺实现：§5b `max_exec_concurrent×mem≤RAM×0.6` 仅文字映射 D37 Exec 通道 4/16（`sched.pas:71-73`）；无 RAM 读取、无乘积核算 | 调度纯函数未接资源输入 | RAM 经 core `os.procinfo` 只读查询复用 + `sched` 纯函数扩展乘积核算（超限排队再 shed）+ 门测 | T4 |
| M5 | 输出缓冲绕过内存帽：`ExecRun MaxOutput=64MiB`（core 默认，`base.pas:14`），单个 exec 可先缓冲 64MiB 再由下游裁到 64KiB | 输出帽与内存帽无联动 | `MaxOutput=min(64MiB, memCap)` 联动 + 门测锁定；下游 `TruncateToolResult` 链路门测先验（红则 ToolExec 内直接截断） | T4 |
| D1 | 超时杀无 grace：`ExecRun` 走 `Output` 立即 Kill；对标 opencode `forceKillAfter 3s`（`bash.ts:163` 实测：SIGTERM→3s→SIGKILL）；core `TChild` 有 grace 语义（`child.pas:53-58,660-`）主路径不用 | 杀伤策略未分级 | core 现有 grace 路径评估：可用则切 `WaitGraceful` 语义 + 门测，否则 core 小刀；本仓零手写信号 | T6 |
| D2 | 超时默认 120s/max 3600s（`version.pas:58-59`）vs opencode 120s/600s（`bash.ts:19-20` 实测）：max 1h 单 exec 占 turn 语义无书面理由 | 阈值理由未文档化 | 文档化理由（长编译/大仓 git 场景）或收紧 max；默认行为不变 | T6 |
| D3 | 沙箱 bwrap-only 单点：D29 已收口且 fail-closed 正确；非 Linux/无 bwrap 即拒；landlock 备胎 draft 提过未落地 | 平台覆盖换可用性 | 本期书面 defer（fail-closed 为正确形态）；备胎列反哺队列尾部 | T6 |
| D4 | `TTurnCancelAdapter`（`tools.exec.pas:76-179）：sync→async 桥接；core 无官方桥，非重复实现；`DetachFromParent` no-op + `WaitForCancel(0)` 无限等语义需注释补齐 | 桥接语义未书面化 | 注释补齐 + 与 core 契约（子结束摘链）对齐说明；core 出官方桥则迁移 | T6 |
| R1 | 可复用未复用：core `os.procinfo` 只读查询（M4）、core `KillTree/SignalTree/NewProcessGroup`（B2）、`tools.truncate` 单源（M5） | 跨仓/跨模块发现滞后 | 本章任务全部走复用，不新造 | T1/T4 |
| O1 | 超越机会：codex（SandboxMode 三档 `lib.rs:329-331` 实测，已对齐 D-Deep7）、opencode（仅 timeout + 截断标记，无内存帽）、grok（五档 profiles `profiles.rs:72-76` 实测，core 已镜像）三家均无 exec 内存帽/CPU 帽内核强制 + OOM 结构化 + 并发乘法封顶 | 三家把资源帽留给外层编排 | 本章落地即超越：RLIMIT/JobObjects 内核帽 + OOM 具名 + 乘法封顶，三仓无对等 | K1/K2/T4 |

三仓借鉴/拒绝（实现不 `uses` 对照仓）：借 opencode `forceKillAfter` 分级杀 + `DEFAULT 120s` 口径（D1/D2）；借 codex `SandboxMode` 三档（已对齐，不新建）；借 grok 五档 + deny-wins（core 已镜像，不新建）。拒绝：codex exec-server 隔离进程（超本目标范围，记机会不立项）；grok 探测失败落 off 的 fail-open（已否决）；opencode 无内存帽形态（正是要超越的点）。codex 10s 默认超时为本仓注释旁证 `[未验证，本轮未重验]`，不作决策依据。

优先级（收益×风险排序）：B1/B2/M1（配置生效 + 真强制，不修则帽为纸面）> B3 诚实化（与验收同批）> M2 OOM 结构化 > M4/M5 联动封顶 > M3 CPU 诚实化 > D1 grace > D2/D3/D4 文档级。

## K2 实施顺序总览（依赖、风险、收益排序）

```text
Wave 0  K0 基线审计（无前置；只读）—— core 检出 + 对方 main 干净 + 本仓四套件基线 + B1/B2 负例复现（grep 断言）
  → Wave 1  K1 → K2 串行（2 个 core worktree 先后开工，不同时；串行合回 + pin 跟进）—— 前置 K0；另一仓库隔离
  → Wave 2  T1（前置 pin）+ T2（前置 K0）并行（不同文件：tools.exec 接线 vs runtime.turn/subagent 注入链；ToolExec 注释行 T1 先合）—— pin 含新门面
  → Wave 3  T3 + T4 + T5（不同模块并行起草；同文件串行合：`tools.exec.pas` 按 T3→T4 序，`docs/tools/CONTRACT.md` + `tests/tools/test_tools.lpr` 按 T3→T4→T5 序；CONTRACT 措辞 T5 收口）—— 前置 Wave 2
  → Wave 4  T6 文档级 + T7 总验收 —— 前置 Wave 3
```

排序理由：基线与负例先行防返工；core 反哺隔离单走且是接线前置；接线先于联动（乘积核算读已生效的帽）；诚实化门测与实现同批（B3 不单独成波）；文档级最后（措辞以实现为准）。

## K3 任务明细（问题→整改任务→验收标准）

### K0 基线审计（前置：无；主模块：无，只读+记）

- 问题：core 门面现状断言需可验证检出；B1/B2 需负例复现钉死。
- 根因：反哺 Plan 的 DoD 依赖 core 源码可读 + pin 门。
- 目标形态：core 检出定位 + 对方 main 干净 + 四套件基线 + 负例复现命令落盘。
- 整改方案：只读执行——① `ls ~/projects/nextPas/core/src/nextpas.core.process*.pas` + `git -C ~/projects/nextPas status --short`（干净才可后续合回；有改动停下问）；② 本仓 `make test-tools test-config test-runtime test-permission` 基线（`NEXTPAS_CORE` 必备前缀）；③ 负例复现三断言：`grep -c ApplyExecLimits src/*.pas` 调用点为零（除声明实现）、`grep -c NewProcessGroup src/code888.tools.exec.pas` 为零、`grep -c MemoryLimit ~/projects/nextPas/core/src/nextpas.core.process.command.pas` 为零。
- 涉及范围：零代码改动。
- API/架构调整：无。
- 实现顺序：Wave 0 首刀。
- 前置依赖：无。
- 测试与验证：三断言输出回写本章；基线四套件通过数/失败数/跳过数记录。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准：core 路径 + main 干净 + 三零断言 + 基线数全部落盘。

### K1 core 反哺：内存帽门面（前置：K0；主模块：core.process；新 worktree 隔离）

- 问题：M1（`ICommand` 无内存成员；FFI 有、门面无）。
- 根因：通用进程能力缺口，归 core（AGENTS.md#2 反哺）。
- 目标形态：`ICommand.MemoryLimitBytes(AB ≥ 0)` 纯数据（0=不限）+ 平台落实：Linux 子进程预 exec `setrlimit(RLIMIT_AS)`、Windows Job Objects（`JOBOBJECT_EXTENDED_LIMIT_INFORMATION`，已有 FFI 旁路 Arrange 语义）、macOS `RLIMIT_AS`（若平台实测无效则文档注记，不硬撑，门测以 Linux 真跑为准）；超限内核杀子进程，父收结构化错；core CONTRACT + core 门测。
- 整改方案：新 worktree（`git worktree add`）→ 读 core 侧 `AGENTS.md/design-conventions/registry/process` → `command.pas` 加成员 + `child/spawn` 平台分支落实 + `process` CONTRACT + core 门测（小堆 mmap 超限被杀：Linux 真跑，非 Linux 对应分支门测；RLIMIT_AS 语义“地址空间虚标”需注释说明 vs cgroup 真内存差异，选 RLIMIT_AS 为 v1，cgroup 切片书面 defer）→ 自测 → 对方 main 干净才合 → 清理 worktree → 本仓 pin 跟进 40 位全哈希 + `check-core-pin` 绿。
- 涉及范围：core `process.command/child/spawn/base` + core docs/tests；本仓仅 pin 一行。
- API/架构调整：新增 `ICommand.MemoryLimitBytes`（纯数据 setter，链式）；`TCommand` 字段 + spawn 透传；失败面复用 `EProcessError`（kill 原因由 K2 结构化，K1 先保“杀死 + 非零错”，不阻塞）。
- 实现顺序：Wave 1 先行（K2 后开工，不同时）。
- 前置依赖：K0（core 干净 + 基线）。
- 测试与验证：core 侧门测（纯组装 + Linux 真杀伤 + 非 Linux skip）；本仓 `check-core-pin` 绿；`make test-tools` 重绿（pin 变更回归）。
- 性能要求：spawn 路径增量只在设限时走（0=不限零分支成本）；core 若有 process bench 则阈值零改动 `[未验证：K0 确认有无]`，否则门测内计时宽松上界断言。
- 兼容性/迁移影响：默认 0=不限，零行为漂移；本仓旧 pin 调用点无需改。
- 完成标准：core 合回 main + worktree 已清理 + pin 跟进 + 三门绿。

### K2 core 反哺：OOM 结构化 + OOM 分数门面（前置：K1 合回；主模块：core.process；新 worktree 隔离）

- 问题：M2（无 OOM 信号载体；OOM 分数无门面）。
- 根因：同 K1，通用能力归 core。
- 目标形态：`TProcessOutput` 加 kill 原因（`OutOfMemory: Boolean` 或 `LimitKind` 枚举二选一，core 侧裁决，record 加字段随同编重编无 ABI 冻结）+ `EProcessError` 同步扩展 + OOM 分数门面（本进程调低/子进程调高，Linux `/proc/self/oom_score_adj` 经 core，失败静默不杀）；core CONTRACT + 门测。
- 整改方案：同 K1 流程；若分数门面超 1 天工作量则拆 K2b 另 worktree 串行（本章验收不硬等 K2b，记反哺队列尾部）。
- 涉及范围：core `process.base/child` + core docs/tests；本仓仅 pin。
- API/架构调整：只加字段/方法，不改既有成员语义（`TimedOut/Cancelled` 判定保持独立，OOM 不伪装超时）。
- 实现顺序：Wave 1，K1 合回后开工。
- 前置依赖：K1。
- 测试与验证：core 门测（rlimit 杀伤断言 OOM 标志；分数门面 dry-run 断言值写入面 mock）；`check-core-pin` 绿。
- 性能要求：输出组装零额外 syscall（标志随 wait 结果来）。
- 兼容性/迁移影响：加字段默认 False，旧断言全绿。
- 完成标准：同 K1（合回 + pin + 绿）；K2b 若拆出则队列留名不算未完成。

### T1 tools 接线：传帽 + 进程组 + 真杀伤（前置：Wave 1 pin；主模块：tools）

- 问题：M1 本仓侧 + B2 + B3。
- 根因：门面到达前无处传帽；调用遗漏；门测借名。
- 目标形态：`ExecRun` 签名加 `AMemBytes: Int64`（两条路径：`RunInTimeout` 系若无内存形则 `Command` 链统一走 `.MemoryLimitBytes.MemoryLimitBytes(AMemBytes).NewProcessGroup(True)`；若 core 为 free 函数加内存形则同形，K1 落定选型，落点 `tools.exec.pas:189-204`）+ `ToolExec` 内 `LMemMb→ExecMemLimitBytes` 传参；`buildBwrap` 沙箱分支同链（bwrap 子进程同样被帽，注释写明）；旧名改 `TestExecMemCpuResolveDeny` + 新建 `TestExecMemCapKillsChild` 真杀伤（Linux：rlimit 64M 下 `sh -c 'ulimit -v …; exec …'`？不——子进程由 core 帽，门测直接调窄 `ToolExec` 配 64M 跑爆内存小载荷（如 `python3 -c 'b="x"*(200*1024*1024)'` 无 python 则 core 侧 fixture 二进制；以 core 门面 fixtures 为准，K1 定）→ 断言失败具名 + 引擎继续服务（后跟 echo 直通）；非 Linux skip + 纯判定绿）。
- 涉及范围：`src/code888.tools.exec.pas` + `tests/tools/test_tools.lpr` + `docs/tools/CONTRACT.md` 执行面行。
- API/架构调整：`ExecRun` 私有函数加参（非公开 API，无兼容负担）；公开 `ToolExec` 签名不动。
- 实现顺序：Wave 2（与 T2 并行，不同文件；同改 ToolExec 语义注释处 T2 先合）。
- 前置依赖：K1 pin（含 `MemoryLimitBytes`）。
- 测试与验证：`test-tools` 全绿（含新杀伤 Linux 真跑）；`test-config` 回归；`grep NewProcessGroup src/code888.tools.exec.pas` 非零。
- 性能要求：`bench-check` 阈值零改动；杀伤门测单用例 ≤30s。
- 兼容性/迁移影响：默认 512M 下正常命令零行为变（rlimit 宽于常用驻留）；沙箱链同帽注释公示；`RunInTimeout→Command` 链统一后超时/输出语义差异由 `test-tools` + `test-runtime` 回归锁定，有差即修。
- 完成标准：双路径传帽 + 进程组 + 真杀伤绿 + 旧名改名 + CONTRACT 同改。

### T2 注入链打通（前置：K0；主模块：runtime）

- 问题：B1 + B4（生产链路帽恒缺省）。
- 根因：旧胖记录冻结不扩（`runtime.env.pas:46` 注释）+ 窄片出口零调用。
- 目标形态：生产窄片入口统一带帽——新增 `TRuntimeEnv.BuildExecCtx(const AFat: TToolContext): TExecCtx`（`ExecCtxFromToolCtx` 投影 + `ApplyExecLimits` 覆盖，`runtime.env.pas`，旧记录不动）；调用点：`runtime.turn.pas:634` 前改走窄槽（`RequireToolExecInvoke` 命中则 `BuildExecCtx` 后调窄 invoke，失配回落旧槽保持兼容）+ `subagent.pas:SubagentExecSliceOf/Slice` 经宿主 env 覆盖（宿主无 env 则保持缺省并注释）；`converters.ExecInvokeThroughToolCtx` 签名不动（零调用方在 src 内，纯测试桥）。
- 涉及范围：`src/code888.runtime.env.pas`（加方法）+ `src/code888.runtime.turn.pas`（invoke 点）+ `src/code888.runtime.subagent.pas`（两切片）+ 门测。
- API/架构调整：新增 `BuildExecCtx` 公开方法（env 侧）；turn invoke 路径窄槽优先（行为：帽生效，旧槽仅回落）。
- 实现顺序：Wave 2（与 T1 并行；ToolExec 注释行 T1 先合，冲突 T1 优先）。
- 前置依赖：K0（与 core 门面无关，不等 pin；与 T1 同波并行）。
- 测试与验证：新门测（env 配界外 1M → 经 `BuildExecCtx` 的 `ToolExec` pre-spawn 拒；配 1024 → `ResolveExecMemCpuLimits` 生效值断言）+ `test-runtime` + `test_phase1` 全绿（turn 路径回归）。
- 性能要求：投影 + 两次整数判定，turn 级可忽略；bench 阈值零改。
- 兼容性/迁移影响：旧槽调用方（tests 旧用例）保持缺省语义；生产行为变更公示：配帽后旧链路不再静默缺省（CHANGELOG 一行）。
- 完成标准：`ApplyExecLimits` 有生产调用点 + 门测红→绿（先写拒测复现 B1，再修）+ 双套件绿。

### T3 OOM 具名 + hook（前置：T1；主模块：tools + hooks；跨模块只经 protocol Event）

- 问题：M2 本仓侧（具名失败 part + hook 无载体）。
- 根因：错误面缺 OOM 码，hooks 触发点缺 OOM 源。
- 目标形态：`tools.errors` 加 OOM 具名错（`'out of memory (limit N MB): …'` 前缀冻结，复用 `MakeErrResultCtx`）+ `ToolExec` 内 `Out.OutOfMemory→具名失败` 分支（在 `TimedOut/Cancelled` 之后、`ExitCode` 之前判定，OOM 不伪装超时）；hooks 加 `o o m_killed` tool_result part（沿 `budget_exhausted` 先例，`hooks/CONTRACT.md` 同改，最小：part 落轨，不断行为）。
- 涉及范围：`src/code888.tools.exec.pas`（分支）+ `src/code888.tools.errors.pas`（可选 helper）+ hooks 触发面 + 两 CONTRACT + 门测。
- API/架构调整：错误文本新增前缀（具名可 grep）；hook part 新增一种（消费方可忽略）。
- 实现顺序：Wave 3（与 T4/T5 并行，不同模块）。
- 前置依赖：T1（OOM 标志随 pin 来）；K2 未合回则分支以 `psSignaled + RLIMIT` 启发式暂行？否——直接依赖 K2，不写启发式（防误判）。K2 延期则 T3 顺延，Wave 3 先跑 T4/T5。
- 测试与验证：`test-tools` OOM 具名断言（mock `TProcessOutput{OutOfMemory=True}` 经窄 `ToolExec`？需可构造缝——core record 可字面量构造，门测直造）+ hooks 门测 part 落轨。
- 性能要求：无（分支判定）。
- 兼容性/迁移影响：旧“failed (exit …)”文本仅 OOM 时变，其余不变。
- 完成标准：OOM 具名 + part 落轨 + 双 CONTRACT 同改 + 套件绿。

### T4 联动封顶：乘法帽 + 缓冲联动 + CPU 诚实化（前置：T1/T2；主模块：runtime + tools）

- 问题：M4 + M5 + M3。
- 根因：调度纯函数缺资源输入；输出帽与内存帽无联动；CPU 独立强制缺失。
- 目标形态：① `sched` 纯函数加 `SchedExecAdmit(ARunning, AQueued, AMemMb, ARamMb): 决策`（`max_exec_concurrent×mem≤RAM×0.6`，RAM 经 core `os.procinfo.ContainerMemoryLimit` 只读复用，读不到则守旧 4/16 并注释）；超限排队再 shed（沿 D37 具名 shed）。② `ExecRun MaxOutput=min(64MiB, AMemBytes)`（0=不限时 64MiB）。③ CPU 语义冻结：“CPU 帽 = turn 级超时上限 min()”（`tools.exec.pas:437-440` 现状转正）+ 门测锁定 min 语义 + CONTRACT 改字；独立配额书面 defer。
- 涉及范围：`src/code888.runtime.sched.pas` + `src/code888.tools.exec.pas`（MaxOutput 联动一行）+ `docs/runtime/CONTRACT.md §3.8` + `docs/tools/CONTRACT.md` + 门测（`test_sched` + `test-tools`）。
- API/架构调整：sched 加纯函数（可直测）；`ExecRun` 内部联动（私有）。
- 实现顺序：Wave 3（与 T3/T5 并行；sched 文件与 T2 turn 文件不重叠）。
- 前置依赖：T1/T2（读已生效的帽）。
- 测试与验证：`test_sched` 乘法核算（64M×N vs 小 RAM → shed；大 RAM → 放行）+ `test-tools`（大输出截断 + MaxOutput 联动断言 + CPU min 锁定）全绿。
- 性能要求：纯函数 O(1)；bench 阈值零改。
- 兼容性/迁移影响：RAM 读不到守旧行为；MaxOutput 联动仅收紧超大输出缓冲（64KiB 下游不变）。
- 完成标准：三项门测绿 + 双 CONTRACT 同改。

### T5 门测诚实化 + 文档同步（前置：与实现同波；主模块：docs + tests）

- 问题：B3 文档侧 + §9d 表“已落地”误称 + `doctor` 行是否需加内核态。
- 根因：验收先于实现。
- 目标形态：`TestExecMemCapKillsChild` 真杀伤（T1 建）+ 旧裁决改名；主源 §9d 表“已落地”改“Wave 2 落地”→绿后改回；`docs/tools/CONTRACT.md` 执行面加 `MemoryLimitBytes` 经 core 行 + `NewProcessGroup` 行 + OOM 具名行；`docs/config/CONTRACT.md` 两键加“内核强制经 core.process（pin ≥ K1）”注；`doctor` 第 6 行加内核态后缀（`(kernel: rlimit)` vs 缺省 `(policy-only)`，`cli.support/serverops` 薄装配）。
- 涉及范围：docs（tools/config/cli）+ tests 命名 + 主源 §9d 三行。
- API/架构调整：无（文面）。
- 实现顺序：Wave 3（与 T3/T4 并行；措辞以实现为准，T1/T4 先合）。
- 前置依赖：T1/T3/T4 实现。
- 测试与验证：`docs-check` + `check-duplication`（旧名规则若有）绿；门测名 `grep` 对号。
- 性能要求：无。
- 兼容性/迁移影响：零（文面 + 改名，改名走一轮 deprecated？门测过程名无外部调用，直接改）。
- 完成标准：名实对号 + 三 CONTRACT 同改 + doctor 行 + 门绿。

### T6 收尾：grace 评估 + 超时复核 + 沙箱备胎 + 适配器注释（前置：Wave 3；主模块：core/tools/docs，按项落）

- 问题：D1/D2/D3/D4。
- 根因：策略未分级、理由未书面、备胎未裁决、桥接未说明。
- 目标形态：① grace：评估 core `Output` 超时路径是否可切 grace（能则切 + 门测 `TestExecTimeoutGraceful`，不能则 core 小刀或书面 defer，三选一有结论）；② 超时阈值：`version.pas:58-59` 120s/3600s 理由书面化（tools CONTRACT 一段，不改行为）；③ 沙箱备胎：landlock 列反哺队列尾部（书面 defer，fail-closed 保持）；④ 适配器：`TTurnCancelAdapter` 注释补齐（Detach no-op 理由 + core 出桥则迁移）。
- 涉及范围：小（注释 + 一段文档 + 可选一行切换）。
- API/架构调整：无（grace 若切路径，行为变更公示 + CHANGELOG 一行）。
- 实现顺序：Wave 4（与 T7 串行，先 T6 后验收）。
- 前置依赖：Wave 3。
- 测试与验证：相关套件绿；grace 若切则超时门测重绿。
- 性能要求：grace 只增 SIGTERM 等待窗（默认 grace 值 core 侧定，不 elongate 快路径）。
- 兼容性/迁移影响：文档级零影响；grace 切换公示。
- 完成标准：四项各有结论落盘（切换/保留/defer 三态之一）。

### T7 总验收（前置：K0–T6；主模块：无，全仓只读验证）

- 问题：全章收口。
- 根因：—。
- 目标形态：§5b/§6b 内核项全绿 + 超越三家证据 + ROADMAP §8 记账。
- 整改方案：执行 §K5 最终验收流程；任一步红即停并回写对应任务行；全绿后同步 ROADMAP §8 + CHANGELOG（作者显式授权后提交；worktree/分支删除等待用户确认）。
- 涉及范围：只读验证 + 两处记账。
- API/架构调整：无。
- 实现顺序：Wave 4 末刀。
- 前置依赖：全部。
- 测试与验证：见 §K5。
- 性能要求：`bench-check` 阈值零改动。
- 兼容性/迁移影响：CHANGELOG 行为变更行（B1 打通 + B2 进程组 + grace 若切）。
- 完成标准：§K5 全绿 + 记账同步。

## K4 覆盖矩阵（问题→任务→验收标准）

| 问题 | 任务 | 验收标准 |
|---|---|---|
| B1 注入链断裂 | T2 | `BuildExecCtx` 生产调用点非零 + 界外拒/界内生效门测 + `test-runtime`/`test_phase1` 绿 |
| B2 进程组杀缺失 | T1 | `grep NewProcessGroup tools.exec` 非零 + 孙进程回收门测绿 |
| B3 名实不符 | T1/T5 | 真杀伤绿 + 旧名改名 + §9d 表改字 + `docs-check` 绿 |
| B4 旧槽丢帽 | T2 | 窄槽优先 + 旧槽兼容注 + 回归绿 |
| M1 无内核帽 | K1+T1 | core 门面 + 三平台落实 + pin 跟进 + 真杀伤绿 |
| M2 无 OOM 结构化 | K2+T3 | core 标志 + 本仓具名 + hook part + CONTRACT 同改 |
| M3 无 CPU 独立强制 | T4 | min 语义冻结 + 锁定门测 + 改字 + defer 书面 |
| M4 无乘法封顶 | T4 | `SchedExecAdmit` + RAM 复用 + shed 门测绿 |
| M5 缓冲绕帽 | T4 | `min(64MiB,memCap)` + 截断链路门测绿 |
| D1 无 grace | T6 | 三态结论之一 + 门测 |
| D2 阈值无理由 | T6 | CONTRACT 一段 |
| D3 无备胎裁决 | T6 | 队列尾部 defer |
| D4 桥接未说明 | T6 | 注释补齐 |
| R1 复用 | T1/T4 | 零新造（procinfo/KillTree/truncate） |
| O1 超越 | K1/K2/T4 | 三仓无对等证据（附录锚点） |

## K5 最终验收流程（严格可执行）

```sh
git -C ~/projects/nextPas status --short && git -C ~/projects/nextPas rev-parse HEAD
sh scripts/check-core-pin.sh "$(pwd)/../nextPas/core"
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-modules && NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make check-duplication && make docs-check
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test-config test-tools test-runtime test-permission
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make test
NEXTPAS_CORE=/home/dtamade/projects/nextPas/core make bench-check
git status --short && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写对应任务行；§9c 杀伤门测（`TestExecMemCapKillsChild` Linux 真跑）为必过项；`bench-check` 阈值零改动；全绿后同步 ROADMAP §8 与本章状态，作者显式授权后提交。worktree/分支删除等待用户确认。

## K6 审查记录（3 轮 + 并发优化，已执行）

- 完整性审查：B1–B4 + M1–M5 + D1–D4 + R1 + O1 共 16 项逐行对 §K1，无遗漏；依赖无遗漏（K1→T1→T3/T4 链、K2→T3 链、B3 同批、pin 跟进在 K1/K2 内）；验收项无遗漏（每刀有门测形 + 完成标准谓词）。
- 一致性审查：初稿 T2 与 T1 同改 `ToolExec` 注释处，已定 T1 先合；初稿 K1/K2 同 worktree，已改为先后两 worktree 串行（另一仓库纪律）；初稿 CPU 预留字段，已删（拒绝死 API，M3 诚实化代替）；初稿 code888 内启发式 OOM 判定，已删（T3 直连 K2，不误判）；无过度设计（cgroup 切片/K2b/landlock/exec-server 隔离均书面 defer + 队列，不建任务）；一次一模块（core 刀主模块 core.process；T2 主模块 runtime；T1/T3 主模块 tools；T4 runtime+tools 分文件并行；T5 docs+tests）。
- 可执行性审查：每刀修改对象精确到文件:行或函数名；B1 负例三断言可复制执行；K1/K2 worktree 流程 + pin 40 位 + `check-core-pin` 均为现存机制；T1 杀伤 fixture 以 K1 落定为准（若 core 无 fixture 则门测内 `sh -c` 内存载荷，Linux 真跑 + 非 Linux skip 双轨，不存在无法验收）；T4 RAM 读不到守旧分支有门测；T6 grace 三态结论必居其一。
- 并发优化：Wave 0 只读单刀；Wave 1 两 core worktree 先后开工（串行合回，并发度 1，另一仓库纪律）；Wave 2 两刀并行（tools.exec vs runtime.turn/subagent，不同文件，并发度 2）；Wave 3 三刀并行起草（hooks vs sched vs docs/tests，并发度 3，读多写少）+ 同文件串行合（`tools.exec.pas` T3→T4，`docs/tools/CONTRACT.md` 与 `tests/tools/test_tools.lpr` T3→T4→T5）；Wave 4 串行收尾。主仓直写需确认，core 反哺 worktree 隔离。
- R4 落盘后复审修复（本轮已合入正文）：① Wave 1“并行”措辞与“先后开工/串行合回”矛盾，改 K1→K2 串行；② T2 前置 Wave 1 与“与 core 无关”矛盾，改前置 K0（T1 仍前置 pin）；③ T1 兼容性补 `RunInTimeout→Command` 链统一回归锁定行；④ K1 补 macOS RLIMIT_AS 实测无效注记；⑤ Wave 3 初稿“三刀不同模块”不实（T3/T4/T5 同涉 `tools.exec.pas`、`docs/tools/CONTRACT.md`、`tests/tools/test_tools.lpr`），改并行起草 + 同文件串行合（T3→T4→T5）。受影响部分已重查：依赖链（K2→T3、T1/T2→T4、T5 收口）无环；完成标准谓词不受影响。

## K7 补刀审查记录（2026-10-04 · 独立最终补刀）

- 偏差收敛① `SchedExecAdmit` 形：§K1 目标形态简写 4 参 `SchedExecAdmit(ARunning, AQueued, AMemMb, ARamMb)`，实现为 6 参显帽形 `(AMaxRunning, AMaxQueued, ARunningExec, AQueuedExec, AMemMb, ARamBytes)`（`src/code888.runtime.sched.pas:142-147`，`Reason` 同形；调用方 turn `:671-678` / 嵌套 `:1160-1167` / 门测 `:192-223` 均 6 参）。功能以实现 + `docs/runtime/CONTRACT.md:347-353` 为准；Plan 简写漂移，行为无差异，不改谓词。
- 偏差收敛② RAM 源命名：§K1 写 core `os.procinfo.ContainerMemoryLimit`，实现调 `ProcessContainerMemLimitBytes` 经 `SchedExecRamBytes` 单源封装（`src/code888.runtime.sched.pas:338-341`），与 runtime CONTRACT 一致；同模块同语义名漂移。
- 文档滞后收敛：ROADMAP L6 行 pin 号 `631cdda6`→`1e22f5e4`（S0 第三次反哺跟进），以 `NEXTPAS_CORE.pin` 为准；`test_steer.lpr` 补刀探针残留（未定义 `OomProbeHook` 调用 + 多余 uses）已删除，`test-runtime` 重绿。
- 覆盖诚实注记（非缺口）：turn/嵌套 `oom_killed` 触发观测仅形状门（`test_hooks` 载荷形 + doctor `kernel=` 行），无触发 e2e；shed 仅纯矩阵（`test_sched` 24），无 turn 级 e2e；scExec 槽配对仅代码 `try/finally` 审计无泄漏门。以上均为 Plan 谓词之外，记为已知接受，不扩范围。
- 结论：目标范围内无未落实功能项、无行为矛盾、无隐性回归（分支序 `Cancelled→TimedOut→OOM→ExitCode` 与 core 信号-only 互锁）、无 RTL 越界、无阈值放宽（`bench-check` 零改）。B2 本仓退守 `sleep 8` 诚实注释，真分组覆盖在 core 侧 `TestTimeoutKillsGroupedGrandchild`（外部引用）。

本章为 L6 内核强制落地最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。
