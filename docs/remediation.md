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

## 0. 基线事实（2026-09-30 实测）

- 本仓：`src/*.pas` 217 个，总计约 105918 行；内核子集 52618 行（`protocol 3452` + `runtime 12970` + `session 6233` + `workspace 7384` + `provider 9452` + `tools 10640` + `hooks 1142` + `config 818` + `version 264` + `shared 263`，`wc -l` 实测）。
- 内核大文件（`wc -l` 实测）：`session.core 2548` / `worktree 2183` / `permission 1888` / `tools.lsp 1882` / `subagent 1792` / `turn 1494` / `provider.http 1410` / `hosts 1121` / `cluster 1096`。
- 测试：`tests/*/*.lpr` 59 个；内核分布为 `protocol 1` / `provider 2`（含 `test_mapper_extend`）/ `runtime 12` / `session 1` / `tools 2` / `workspace 2` / `config 1` / `phase1 2`。`session` 单文件覆盖 2548 行核心 + `checkpoint 1017` + `migration 625` + `export 617` + `index 397`。
- 基准：`benchmarks/phase1`（20 用例）/ `benchmarks/tui`（19 用例）/ `benchmarks/sched` / `benchmarks/reactor` / `benchmarks/turn`（`bench_turn` + `bench_turn_real` 本地 SSE 端点 + 生产 `THttpLLMTransport`）。硬门只含 `phase1+tui`，`turn/sched/reactor` 未进 `bench-check`。
- 文档：`CONTRACT.md` 19 个全存在，`ARCHITECTURE.md` 19 个全存在；`docs/shared` 目录缺席（`ls docs/shared` 无此目录，实测），`shared/tokens` + `shared/jsonscalar` 无文档域。
- 决策编号：D1–D29 + D31–D37，D30 空号（`grep -n "^| D" docs/design-conventions.md` 实测，D29 后直接 D31）。`design-conventions.md §9` Phase 0 行写 D1–D28，与实际 D1–D37 不一致。
- 兼容垫片：`grep -c deprecated|REMOVAL_IN` 全仓 108 处；其中 `tools.pas 38` / `tools.registry 12` / `provider.pas 6`（实测）。`tools.assemble` 12 个 `Assemble*Exec` 同形桥 + `tools.converters 91 行` + `RegisterFatBridge REMOVAL_IN t18b` 待删。
- 单源收敛：`check-modules.sh` 与 `check-duplication.sh` 本轮实测 exit 0（`217 单元依赖方向朝内` + `用量/路径/token/Retry-After/主子重试单源收敛`）。`LspStrField/LspIntField` 自实现未委托（`tools.lsp.pas:1751-1767`），`check-duplication.sh` K2.1 门未覆盖 `lsp`。
- 依赖合规：内核 `uses nextpas.core.http` 零命中（`runtime/session/cli/tui` 合规）；`src` 无真实 `uses Classes/SysUtils`（注释与字符串已剥离后零命中，实测）。`NEXTPAS_CORE.pin` 为 `rev 8d8d9d96 date 2026-09-28` 三键单源。
- 路线图：M1–M13 全 DONE，Phase 0–6 全 DONE，Phase 7 LATER，当前无 NEXT（`ROADMAP.md §0/§1.3/§2`）。`CHANGELOG.md` 快照停在 `2f6417f`，HEAD 已为 `8e57a32`，滞后约 3 提交。`docs/plans/*.md` 42 个，未收敛。
- 工作区：本轮开工时 `git status --short` 为空（干净基线，实测）。
- 不确定项（不得当事实）：全量 `make test` 通过数本轮未重跑 `[未验证]`；`bench-turn-real` 历史墙钟/线程表为文档记录，本轮未重跑 `[未验证]`；三仓远端 CI 全貌 `[未验证]`；HeapTrc 全套件零残留 `[未验证]`。
- 架构根本判断：五平面 + 依赖朝内 + core-only + `events.jsonl` 真源 + 异步 turn 缝 + 固定 worker 池，实测与三仓择优一致，无根本性路线错误，无需替换架构。本 Plan 在现路线内做硬化。

## 1. 问题—根因—目标总表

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

```sh
make check-modules && make check-duplication && make docs-check
make test
scripts/gen-test-count.sh --check
make bench-check
make test-full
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
