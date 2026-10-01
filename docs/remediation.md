# code888 内核卓越整改 Plan（现行单源 · 2026-09-30 worktree 实况修订版）

> 目标：搭建完善卓越的内核。内核范围：`protocol` + `runtime`（含 `workflow`）+ `session` + `workspace`（含 `git`/`worktree`/`permission`/`restore`/`store`/`util`）+ `provider` + `tools` + `hooks` + `config` + `version` + `shared`。表面（`tui`/`cli`/`server`）只允许薄装配接线，禁止在本 Plan 内改表面业务逻辑（N-series 冻结语；G 轮为 TUI 专项，tui 业务修改走 G 轮纪律，见 G 轮章节）。
> 前任 `docs/remediation.md`（K0–K19 grok-build 对标轮，落定 commit `2e81cba`）已经全部落地，历史以 `git log -- docs/remediation.md` 为准。本文件是内核迭代的新单源，执行只认本文件，进度只认 `docs/plans/ROADMAP.md`。
> 纪律：一次主攻一个 registry 模块（先 CONTRACT 再实现再 `tests/<module>` 绿）；core 反哺先 `git worktree add` 新 worktree，core main 干净才合，最后清理 worktree；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；关键设计沿 `docs/reference-codebases.md` 写借鉴/拒绝/理由，实现不 `uses` 对照仓。
> 本次修订（2026-09-30）：4 路并发实测全部 worktree 后，以收敛分支为输入重排 Wave。TUI T2 分支与 M14 R1 分支为已验证增量，优先合入；pin 保持不动；卫生单走。
> 本次修订（2026-09-30 G 轮）：TUI 完全对标超越 grok-build 新一轮。4 路并发勘探（本仓架构 / 本仓实现 / grok-build 全貌 / 复用与工程债）+ 主代理实测复核后立项。本文件头部新增 G-series 章节为现行执行单源；下方 N-series 与 T-series 原文保留为历史执行痕迹，不得另起新文件（一事一主源）。进度仍只认 `docs/plans/ROADMAP.md`。基线数字以G轮基线事实为准，旧 §0 数字视为过期快照。

# G 轮：TUI 完全对标超越 grok-build（现行执行单源 · 2026-09-30 立项）

> 目标：code888 TUI 在布局、渲染、流式、输入、补全、主题、快捷键、图像、搜索、会话管理、性能、稳定性、可扩展性维度达到 grok-build 的成熟度，并在单二进制交付、硬 bench 门禁、行级脏 diff、对比度矩阵、CONTRACT 先行纪律上形成超越。范围界定：TUI 交互/渲染/输入维度完全对标；ACP/分发/遥测/多媒体不在 TUI 目标内（见 G27 书面裁决）；screen-reader/IME/LSP/分词经 core 反哺队列，除队列项外完全。
> 对照仓版本锚点（本次实测）：grok-build Rust workspace（`edition=2024`），TUI 主体 `crates/codegen/xai-grok-pager`（656 `.rs` + 48 `.md`）+ 表现原语 `xai-grok-pager-render`（84 `.rs` + 3 `.tmtheme`）+ PTY harness `xai-grok-pager-pty-harness`（288 `.rs` + 45 `.yaml`）+ 运行时 `xai-grok-shell`（691 `.rs`）。演进先更基线再改设计。
> 纪律：主模块恒为 `tui`（一次主攻一个模块；先 CONTRACT 再实现再 `tests/tui` 绿）；关键设计走三仓对照（codex / opencode / grok-build，写借鉴/拒绝/理由，实现不 `uses` 对照仓）；core 反哺走新 worktree 隔离（AGENTS §7）；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；默认公网 LLM 不进 CI；不确定项标 `[未验证]`。

## G轮基线事实（2026-09-30 实测复核，本轮证据底座）

- 本仓：`src/*.pas` 227 个；TUI 域 `src/code888.tui.*.pas` 101 个、约 43863 行；最大 `tui.session.pas 2519`、`session.core 2432`、`worktree 2115`、`runtime.subagent 1710`、`tui.runtimeport 1674`、`permission 1591`、`turn 1425`、`provider.http 1410`（`wc -l` 实测）。
- 测试：`tests/*/*.lpr` 共 64 个；`tests/tui/*.lpr` 29 个不变；`tests/tui/pty/*.yaml` 24 个（基线 12→24，目标 ≥45 仍缺 21）；`test_session.lpr` 171 用例为全仓最多；`test_runner.lpr` 聚合 29 套件 + 3 helper。
- 门禁（本轮实跑 40s）：`check-modules.sh` exit 0（227 单元依赖朝内、RTL 干净、core 门面收敛、T2/T4 单源）；`check-duplication.sh` exit 0（用量/路径/token/Retry-After/主子重试单源）。
- 依赖合规：`src` 无真实 `uses Classes/SysUtils`（命中全为注释禁令）；`System.*` 1573 处为 FPC 内建惯例豁免（`design-conventions.md §0.2/§1.2` 措辞与豁免字面冲突，G16 回写一句话）；`nextpas.core` 覆盖 214/227，无 `http/git` 旁路；`tui` 仅经 `core.tui/*` 呈现。
- 旧文件内过期快照（以本节为准）：旧 §0 写 217 单元 / 59 测试 / plans 42 个 / allowlist 61 / PTY 12 / `docs/shared` 缺席 / D30 空号，现为 227 / 64 / plans 33 个 / tui 101 文件 / PTY 24 / `docs/shared` 四件套已存在 / D30 已注销（`design-conventions.md:326`）。旧 §0.5 的三个 worktree 与本 worktree（`2026-09-30-d5b29758`，HEAD `3b45337`）无对应，W1–W4 视为历史已收敛，不再立项。
- T0–T14 名义全绿后的诚实缺口（本轮复核确认，全部转入 G 任务）：全局搜索跳转会话→树映射未立（`nodemodal.pas:552-612` 状态机与 `keyroute.pas:782-832` 键路已接，`GlobalSearchJumpToSel` 命中落节点范围外 no-op）；mermaid 真 worker 书面 defer（同步渲染三重封顶 `200/60/48000` 已落地，`version.pas:164-166`）；全链路真机数字待回写（`PERFORMANCE §4.4` 方法已立，grok 端数字 `[未验证]`）；PTY 24/45（持续目标）；`QuantGate` 默认关（两阶段未走完）；COMPAT `REMOVAL_IN` 91 处 + `RegisterFatBridge REMOVAL_IN t18b` sunset 未到；`bench-sched` 存在但未进 `bench-check`（定义见 `Makefile:318`，`bench-check` 依赖见 `Makefile:371`）；`check-tui-pixels/resize/pty` 在 `test-full`（`Makefile:299`）之外（三者在 `:412/417/420`）；`CHANGELOG` 快照停在 `256394e`，HEAD 已为 `3b45337`（滞后 2–3 提交）；allowlist 口径 99 vs 现状 101（又超 2）；`a11y/ScreenReader` 全仓零命中。
- 对标能力锚（grok-build 实测路径）：事件驱动 + tick 仲裁；ratatui 全 buffer 逐 cell diff；`xai-grok-markdown/src/streaming.rs + checkpoint.rs` 流式检查点；三套补全下拉 + 后台 `nucleo` 历史搜索 daemon；图片 overlay 几何 + 三路由粘贴 + `image 0.25` + blake3；6 主题 + auto 系统跟随（5s 轮询 + OSC11）+ `/theme` 实时预览 + 三档量化；slash 三源注册表 + hooks 15 事件 + status-line 独立 crate（stdin JSON 脚本契约）；resize 防抖 + mermaid engine trait（`engine/pure/raster/mmdc/subprocess`）+ vendored dagre；92 级测试体量感 + 45 PTY yaml + insta 快照 + criterion 4 benches；`/doctor` 可修复诊断（`diagnostics/{model,view,fix,probes}` + `terminal/probe.rs`）；dashboard 多会话名册 + `minimal/` 双渲染模式 + blocking-card 统一键盘契约；会话 JSONL 事件流 + `xai-grok-session-search`（FTS5 + manager + bootstrap + recovery）；通知族 `notifications/`（OSC/focus/进度/睡眠抑制）；headless 4 输出 + ACP `x.ai/*` 扩展方法。
- 架构根本判断：五平面 + 依赖朝内 + core-only + `events.jsonl` 真源 + 异步 turn + 固定 worker 池，与三仓择优一致，无根本性路线错误。拒绝照抄：Rust crate 切分、tokio/nucleo/SQLite-FTS、遥测外发、语音视频、marketplace 不搬运；吸收其契约与矩阵思想，用 Pascal + core facade 重做一遍。

## G轮问题总表（问题 Q1–Q20，全部有行级证据；任务 G0/G11–G28）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| Q1 | 像素图片分支每帧重解码：`render.pas:647` else 分支（`AImagePixels=True`）每 place 每帧调 `TuiImageHalfBlockFromPng` 全量解码缩放，半块分支走 LRU（`render.pas:416-439 DecodeHalfCached` 只在非像素路径使用） | 单图解码假设延续到 kitty 像素路 | 像素路同享 LRU/单元缓存，命中零重解 | G11 |
| Q2 | `ChromeDimmed` 每行线性扫全 spans：`render.pas:872` 定义 + `render.pas:1045` paint 循环逐行调用，行数×span 数 O(n·m) | 正确性优先实现，未建索引 | 随视口建块→span 索引，复杂度与帧预算书面化 | G11 |
| Q3 | `SeedFence` 新 Row0 即重扫 + 行 tokenize 无缓存 + `RowTextEquals` 逐 cell 间接调用（`render.pas:709-744,1070-1073,1117 起`） | 正确性优先，缓存只到 `(Gen,Row0)` | 围栏/tokenize/行比对三缓存策略 + bench 门钉住，滚动回看零重复 tokenize | G11 |
| Q4 | 模态滚动每次建控制器：`modal.pas:129,182,194,214,318` 五处 `TuiScrollCtrl.Create…Free`，高频键路重复分配 | 两层皮（modal 自算 + scroll 控制器）未收敛 | 复用单例或直调 core，`ModalListTop` 除外零分配 | G12 |
| Q5 | deprecated 面仍是主路径：`port.pas:173-204 IRuntimePort REMOVAL_IN 0.2.0`，但 `loop.pas:37,97,114` 持有 + `loop.pas:220,230,314,323,340-342,504-506` 共 10 处 `as` 强转（`loop.services` 已窄口，保持）；`blockrender.pas:437-480` 全局 `GDefault` 单例 + 串重载 deprecated 与 `DispatchBlockIn` 双分发源 | 窄口拆分未收敛调用点 | 调用点收敛四窄口，单例只留显式注册表，删除时钟统一 | G12 |
| Q6 | 图像上限三轨：`img.pas:229` data-URI 64MB vs `img.pas:33,551` 粘贴/检查 50MB vs `img.pas:329-336` 解码炸弹三档；`TuiImageFromDataUri` 与 `TuiImageInspect` 双门（后者五级，前者仅前缀+base64+上限+PNG） | 显示侧与粘贴侧各立一门 | 上限走 version 单源，data-URI 门与 inspect 五级门对齐，fail-closed 一致 | G13 |
| Q7 | 大文件仍集中：8 文件 ≥1400 行（`tui.session 2519` / `session.core 2432` / `worktree 2115` / `subagent 1710` / `runtimeport 1674` / `permission 1591` / `turn 1425` / `provider.http 1410`）；`session.pas:37-88 uses 20+`；N5 的 300–800 行目标未达 | 功能内聚但文件组织落后；T3 只做方法拆分未续拆 | 沿既有 seams 一刀一文件续拆，单文件 ≤800 行或 CONTRACT 书面保留 | G14 |
| Q8 | 薄转发双跳：token `tree→tree.tokens→shared`（`tree.pas:130,189-191` → `tree.tokens.pas:17-24` → `shared.tokens.pas:20,57`，门禁规则 3 只查含 `1000` 文件故漏网）；`shared.tokens.RetryWait` 与紧凑串同文件职责混杂；`TuiUcsToUtf8`（`input.pas:38-56`）与 core `text.utf8/conv` 疑似重复；mermaid 门面 `mermaid.pas:180-500` 全为一行 relay（保 128 处测试引用） | 调用面兼容逐层包装；单源门覆盖不全 | 每处删/保留书面 + guard 补齐；relay 门面立测试迁移后删除路径 | G15 |
| Q9 | 门禁缺口：`bench-sched` 定义见 `Makefile:318` 未进 `bench-check` 依赖（`Makefile:371`）；`check-tui-pixels/resize/pty` 在 `test-full`（`Makefile:299`）外（三者在 `:412/417/420`）；allowlist 99 vs 101；`design-conventions §0.2/§1.2` 禁 `System.` 措辞与豁免冲突；`CHANGELOG` 滞后；`docs/plans` 33 个多头 | 收口后门禁与文档联动滞后 | 缺口进门或书面 defer；allowlist 重登记；措辞回写；快照滚动纪律书面化 | G16 |
| Q10 | 全局搜索跳转未闭环：取数装配已接（`nodemodal.pas:552 GlobalSearchFetchIds` 经 `session.index` 只读 + 阈值回退全量扫；`keyroute.pas:782 KeyGlobalSearch`），会话级 hits→树节点映射未立，范围外 no-op；grok 为 SQLite FTS5 + BM25 + lease + recovery（`session-search/src/{fts,manager,bootstrap,recovery}.rs`） | 搜索停在状态机，展示映射缺 | 跳转映射立项：命中落节点范围经 `ModalJumpRow` 同源滚动，否则显式无结果态；索引为派生缓存可删，真源不动 | G17 |
| Q11 | 状态行缺脚本契约：本仓 `statusproc + app.status + session.statusbar + view.status` 四散面已收敛 leaf（`TStatusRaw→TStatusResolved`），无外部脚本面；grok 为独立 crate + stdin JSON 字段表 + refresh 计时 + 失败保留上次输出（`status-line/src/{config,context,lib}.rs`） | 扩展面缺注册表 | 外部 command 脚本契约：stdin JSON + 超时/上限/失败保留上次输出 + 缺字段省略永不伪造 | G18 |
| Q12 | 终端诊断缺探针矩阵：本仓 `terminal.pas` 有 guard/探测/降级/doctordry-run 分级；缺 16 品牌矩阵 + 可机读报告 + 自动修复；grok 有 `terminal/probe.rs + keyboard.rs + kitty_keyboard.rs` + `diagnostics/{model,view,fix,probes}` + `doctor --json` | 探测面未做全 | 探测矩阵 + `doctor --json` 机读 + dry-run fix（写持久配置须作者确认） | G19 |
| Q13 | 主题两阶段未走完：5 主题 + 57 项矩阵 + 量化链 + auto/覆写/预览已立，`QuantGate` 默认关；grok 为 6 内置 + auto（OS/SSH/tmux/OSC11，5s 轮询）+ 三档量化 + Terminal 穿透 + tmTheme 三文件 | 默认开怕视觉回归 | 两阶段版号：先告警后强制；PTY 像素场景锁；颜色永不硬编码 guard 抽查 | G20 |
| Q14 | 补全后台化待硬化：`@` 文件词 + 文件 picker 纯面 + ckFile 同步内存 filter（50ms 防抖）已立；LSP 符号缺；grok 为后台 nucleo daemon + channel + poll 非阻塞 | 补全停在同步内存过滤 | 后台 glob 两态机 + 非阻塞门测（fake clock/注入延迟）；LSP 符号缺进 core 反哺队列，不在仓内第二套 | G21 |
| Q15 | 工作台跃迁缺三件：跨会话 dashboard 名册（grok `views/dashboard/` + `dashboard-store`：peek/reply/dispatch/pin/rename/stop）；`minimal/` 双渲染模式 in-place 切换；blocking-card 统一 Tab/Esc（question/permission/MCP-elicit/cancel-turn） | 单会话 TUI 已熟，多会话与模式切换未做 | 名册裁决（最小 roster 经 `ListRecent` 或书面 defer，禁范围爆炸）；compact/minimal；阻塞卡契约 | G22 |
| Q16 | 通知族与 sticky 缺：本仓无 OSC 标题/BEL/进度/睡眠抑制面；无 sticky headers；grok 有 `notifications/{protocol,focus,progress,title,tmux,hooks}` + `scrollback/sticky.rs` + `[scrollback.display]` 可配项 | 感知层未收尾 | 通知三件（标题/BEL focus-gated/进度）+ 睡眠抑制裁决；sticky 决策带性能 guard；display 可配项收敛版 | G23 |
| Q17 | hooks 事件表疑为子集：本仓 `hooks executor/runner`；grok 15 事件 + 输出改写/门控 + 超时 fail-open + folder-trust + managed/requirements 强制层（`hooks/src/{dispatcher,matcher,trust,runner}.rs`） | 扩展面缺注册表 | 事件差距表 + fail-open + 信任分级；TUI 只消费 hooks 面，不自建第二套 | G24 |
| Q18 | mermaid 真 worker 未决：同步三重封顶已落地；grok 为 engine trait（`engine/pure/raster/mmdc/subprocess`）+ vendored dagre 离线 + 重型走带超时/进程组回收子进程 | 帧预算未覆盖重排 | 线程 vs 子进程二选一裁决执行（缺省沿子进程隔离思想）；超时 kill；语义零变 | G25 |
| Q19 | 全链路实测数缺：等价路径 62×/2.1× 同机对比保持；完整 App vs grok-build 真机未比（`PERFORMANCE §4.4` 方法已立，数字 `[未验证]`） | 口径文档化足够但实测未做 | 方法 + 场景 + 机器留痕回写，不夸大；超额口径（布局不变量全尺寸属性、57 项矩阵、选区重锚、动画节拍、∝脏行数帧成本）bench 锁死产品化 | G26 |
| Q20 | 范围外四项需书面：marketplace/策略分发、遥测 OTEL 外发、视频/语音、ACP/IDE 嵌入全矩阵；另 screen-reader/IME、LSP 符号、Rhai 脚本面走 core 反哺队列（本仓禁第二套实现） | 对标不是照抄 | 逐项借鉴/拒绝/理由书面；ACP 仅做兼容性核对（读 `docs/protocol/`），headless 烟雾 parity 保持；其余拒绝项写清理由 | G27 |

优先级（收益×风险排序）：G0 基线 > G11/G12 渲染与调用点正确性（fail-closed 与帧成本先行）> G13/G14/G15/G16 门禁与结构（防返工）> G17/G21 输入与搜索（日报频次最高）> G18/G19/G20 状态行与终端主题（弱终端体验）> G22/G23/G24 工作台与扩展（默认关，禁爆炸）> G25/G26 性能收尾（锁死优势）> G27 范围裁决 > G28 总验收。

## G轮实施顺序总览（依赖、风险、收益排序）

```text
Wave 0  G0 基线审计 + 三仓对照方法冻结 —— 无前置，低风险，全后续前置
  → Wave 1  G11 渲染帧成本 + G12 调用点收敛 —— 前置 G0；G11 先行冻结缓存策略并合入 CONTRACT 后 G12 启动（文件面可并行，语义串行）；fail-closed 类最高优
  → Wave 2  G16 门禁文档（措辞冻结先行，前置 G0）→ G13 上限统一（前置 G11）+ G15 转发收敛（前置 G0）→ G14 tui 2 刀续拆（前置 G12，全串行）；G13/G15 文件零重叠可并行；CONTRACT 写者串行，余文字先落附录草稿
  → Wave 3  G17 搜索闭环 + G21 补全后台化 —— 前置 G14/G15（消费冻结的 view/complete 边界）；两刀并行（不同单元）
  → Wave 4  G18 状态行 + G19 诊断（terminal）→ G20 主题两阶段（theme，告警阶段）—— 前置 G14（+ G16 口径）；G19/G20 按文件串行；core 反哺排队（缺面先审计再 worktree，不在仓内第二套）
  → Wave 5  G22 工作台 + G23 通知 sticky + G24 hooks 消费 —— 前置 G17/G21（G24 仅需 G17；消费搜索/picker 装配点，避键位冲突）；G22 名册裁决先行，G23/G24 并行（默认关）
  → Wave 6  G25 worker + G26 实测锁死 —— 前置全部功能刀；G25 裁决执行先，G26 回写后
  → Wave 7  G27 范围裁决 + G28 总验收 —— 最后；G27 书面先于 G28 点名
```

排序理由：审计与对照方法先行防返工；帧成本与调用点先行因错误放行与每帧浪费不可逆；上限与结构先于功能因 view 边界是功能输入；搜索与补全先于工作台因装配点是扩展输入；诊断主题与状态行按文件串并结合；性能收尾因每项需稳定门禁；范围裁决与总验收最后。
- CONTRACT 串行合拢规则：同 Wave 内 CONTRACT 写者唯一（Wave1=G11，Wave2=G16→G13/G15→G14，Wave3=G17，Wave4=G18，Wave5=G22，Wave6=G26）；非 writer 刀的 CONTRACT 文字先落 `docs/tui/` 附录草稿，Wave 末由 writer 串行合拢。G16 措辞冻结为全后续前置口径。
- defer 裁决书统一格式：落盘 `docs/tui/` 附录（文件名执行时定），必填借鉴/拒绝/理由 + 去向任务号或反哺队列号；“无悬空” = grep 'defer' 计数与清单数一致。G22/G23/G25 的 defer 分支按此格式。
单模块纪律：每刀主模块恒为 `tui`；跨模块只允许薄装配（`session.index` 只读复用、`workspace.permission` 只读判据、hooks 面只读消费、文档同步），禁业务逻辑外溢；core 新增 `uses` 先改 registry + bridge §4。

## G轮任务明细（问题 Q→整改任务 G→验收标准）

### G0 存量基线审计 + 对照方法冻结（前置：无；主模块：无（审计任务，读+记，豁免单模块纪律））

- 问题：旧 §0/G0 快照过期（217→227、59→64、42→33 plans、allowlist 99 vs 101、PTY 12→24、W 系列 worktree 已不存在）。
- 根因：连续收口后无现状清单刷新纪律。
- 目标形态：一份审计表（每 Q ID → 现状文件:行/门状态/去向任务号）+ 三仓对照模板（借鉴/拒绝/理由三栏）+ core 反哺候选队列刷新。任务号沿用 N/T 轮号段，G1–G10 空号（本轮任务为 G0+G11–G28）。
- 术语（bench 统一句）：t18b ms 硬门（`benchmarks/tui/bench_tui.lpr:82-90`：50/30/16ms）+ bench-check 紧门（`bench-check.sh:110-112`：1200/1200µs，×0.40 系数）双绿 + `bench-repeat.sh` 3 轮取优；后续各任务引用此定义。
- 整改方案：只读；`ls` + `wc -l` + `grep -c` + 门禁实跑定位证据；输出本文件G轮基线事实与问题总表定稿；`ROADMAP §8` 只增一审计行，不改旧正文。
- 涉及范围：docs 只增审计行；不碰 src/tests。
- API/架构调整：无。
- 实现顺序：Wave 0 首刀。
- 前置依赖：无。
- 测试与验证：审计表行数 = Q ID 总数；`ls src/code888.tui.*.pas | wc -l` 复核 101；`ls tests/tui/*.lpr | wc -l` 复核 29；`ls tests/tui/pty/*.yaml | wc -l` 复核 24；`check-modules` + `check-duplication` exit 0 留痕。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更。
- 完成标准：Q1–Q20 全行有去向（以G轮问题总表为准）；反哺队列落 bridge §4/§6 登记；对照模板冻结；ROADMAP §8 增一审计行。
- 执行注记（2026-09-30 G0 落定）：基线复核 227/101/64+29/24/91；门禁双 exit 0 实跑；对照模板落 `reference-codebases.md §2.4`；反哺队列 GQ1–GQ5 落 `bridge §6.10`；ROADMAP §8 增 G0 审计行。

### G11 渲染帧成本收敛（前置：G0；主模块：tui）

- 问题：Q1 + Q2 + Q3（像素重解、ChromeDimmed O(n·m)、SeedFence/tokenize/行比对）。
- 根因：正确性优先实现，缓存与索引未建。
- 目标形态：像素路同享 LRU（容量走 version 单源，缺省 4 保持）；块→span 索引随视口建；围栏/tokenize/行比对三缓存策略书面 + bench 门钉住；行为零变。
- 整改方案：`render.pas:441-501 SettleTrackedBlock` + `503-600 CollectImageRow` + `602-671 PlaceImages`：像素分支（647-648 逐 place 重解 + 488/535/537 `AImagePixels` 分支）改走 `DecodeHalfCached`（416-439）同源缓存（cells 级复用，失败亦缓存 fail-closed 保持）；`render.pas:868-884` 建视口块→span 索引（每帧一次，随视口失效）；`SeedFence` 缓存键扩展（块首 + 配置指纹已部分有，补滚动增量）；行 tokenize 结果随行流缓存（模型侧回写，栈数组只读快照保持）；`RowTextEquals` 保持语义，优化只换实现（先 bench 后改）。
- 涉及范围：`tui.{render,render.row,img,scrollback.viewport,scrollback.layout}` + CONTRACT + 门测 + bench。
- API/架构调整：无公开签名变更；内部缓存面。
- 实现顺序：Wave 1 先行（缓存策略冻结并合入 CONTRACT 后 G12 启动）。
- 前置依赖：G0。
- 测试与验证：多图同屏解码计数门测（LRU 命中零重解，像素路与半块路各一例）；span 索引等价门测；滚动回看 tokenize 零重复门测（计数探针）；`make test-tui bench-check` 绿（bench 统一句：阈值见 `scripts/bench-check.sh` + `PERFORMANCE.md §4.1`）。
- 性能要求：bench 统一句（t18b 硬门 + bench-check 紧门双绿）；像素路帧成本从 O(PNG解码) 降为 O(缓存命中）。
- 兼容性/迁移影响：行为零变；失败语义保持 fail-closed。
- 完成标准：Q1–Q3 每条有门测（新增 ≥1 有名单）；块→span 索引复杂度与帧预算落 CONTRACT（grep 'O(' 可查）；bench 统一句双绿。
- 执行注记（2026-09-30 G11 落定）：像素/半块统一走 DecodeHalfCached 同源 LRU（CAP=4，改前 len=0 永不命中）；TViewportSpanIndex 每帧建一次 + 行 O(1)；SeedFence 五元组 + 同块 resume；行 tokenize 256 槽 round-robin；RowTextEquals 换 ContentPtr 直读。门测 test_render 30/0/0（+5：pixel/halflru/span-equiv/tokenize-no-repeat/fence-resume，先红后绿）；CONTRACT §31（grep 'O(' 可查）；改后 viewport-200r +4.1%（<10% 门）。

### G12 调用点收敛（前置：G0；主模块：tui）

- 问题：Q4 + Q5（模态重复分配、IRuntimePort 主路径、BlockRegistry 双源）。
- 根因：窄口拆分与控制器复用未收敛调用点。
- 目标形态：loop 系持有四窄口（`ISnapshotPort/IFoldPort/IWorkspacePort/IRunPort`），`IRuntimePort` 只留 deprecated 别名一版；分发只走显式注册表 `DispatchBlockIn`；模态滚动零重复分配；COMPAT 删除时钟统一（`REMOVAL_IN 0.2.0` 或转正书面）。
- 整改方案：先 `grep -rn REMOVAL_IN src | wc -l` 造全仓分布表（本轮实测 91 处；TUI 域约 40 处：port/blockrender/scrollback.compat/view.permission-plan-question/review/scroll/session/tree 等），TUI 域本刀收敛，非 TUI 域（tools/provider/protocol）转对应模块另立任务，去向记分布表；`loop.pas:37,97,114` 持有类型改为窄口组合（`loop.pas:220,230,314,323,340-342,504-506` 10 处 `as` 强转逐个删除，`loop.services` 已窄口保持，门测绿后删）；`blockrender.pas:437-480 GDefault` 改显式注入（测试迁移到 `DispatchBlockIn` 后删单例）；`modal.pas` 五处 `Create…Free` 改复用单例或直调 core（`ModalListTop` 贴边语义保持）；`RegisterFatBridge REMOVAL_IN t18b` 按号删除或转正书面；guard 扩展到新增旧引用即红（豁免一行转发）。
- 涉及范围：`tui.{loop,loop.services,port,modal,blockrender,scroll}` + guard 脚本 + CONTRACT + 门测。
- API/架构调整：删除只删 deprecated 旧签名；新签名不变。
- 实现顺序：Wave 1，G11 冻结合入后启动（文件面可并行准备，语义串行）。
- 前置依赖：G0；G11 缓存策略冻结（避免同函数并发语义冲突）。
- 测试与验证：`loop.pas:220-506 as` 强转清零（全仓 grep 留痕）；guard 故意引用即红；分布表行数 = 全仓 REMOVAL_IN 数；`make test-tui` 绿。
- 性能要求：bench 统一句；模态键路零分配断言（探针或计数门测一例）。
- 兼容性/迁移影响：旧签名删除走删版号；门面转发保留一版。
- 完成标准：Q4/Q5 全去向；guard 绿。
- 执行注记（2026-09-30 G12 落定）：loop 改持五窄口（`CreateWithPorts` 主构造；旧 `Create(ABridge)` COMPAT 一版 + deprecated REMOVAL_IN 0.2.0，构造期 QI 一次拆解）；`loop.pas:220-506` 10 处 `as` 清零（guard `G12-LOOP-NARROW`）；`AnswerConfirm` 纠正走快照口；modal 五处 `Create…Free` 收敛单元单例 `GModalScroll`（零分配门测：旧实现 1264 vs 14）；`GDefault` 转书面保留 + 删版号（唯一生产调用 `render.pas:380` 迁显式转 G13/G14）；胖桥转正书面（删号 t18b 未到转 tools 域）；guard 四规则（`G12-IRUNTIME-REF/LOOP-NARROW/BLOCK-SINGLETON/BLOCK-FWD`，探针验红）；分布表全仓 101（TUI 53/非 TUI 48，去向记表）；CONTRACT §32。门测：test_modal 13/0/0（+1）、test_blockrender 13/0/0（显式迁移）、test_loop 58/0/0（+1，基线 57）；`make test-tui` 29 套件全绿（主代理复核）；bench t18b 四项 PASS + `viewport-200r 153.42µs`。

### G13 图像上限统一（前置：G11；主模块：tui）

- 问题：Q6（三轨上限 + 双门不对齐）。
- 根因：显示侧与粘贴侧各立一门。
- 目标形态：上限走 version 单源（文本/OSC52/图片 MB 三键；保留 `CODE888_TUI_IMAGE_MAX_FILE_BYTES=50MB`，`CODE888_TUI_IMAGE_MAX_BYTES=64MB` 去向二选一裁决：删键走删版号或书面保留，CONTRACT 定）；data-URI 门与 inspect 五级门对齐（deny-ext/empty/over-cap/bad-magic/mime-mismatch/broken-image 全覆盖）；kitty f=100 回接保持占位直到 core P5；PRIMARY 保持只读 CLIPBOARD 书面。
- 整改方案：`img.pas:33` 别名 + `551-553` FileSize + `592-593` Length 三处全改单键（数值 CONTRACT 定，缺省建议沿 grok 50MB 锚）；`TuiImageFromDataUri` 补五级门调用（只增校验，不改生成网关 signature）；转码前头探维度先行（大图全解码仅按需）。
- 涉及范围：`tui.{img,clipimage,render}` 消费侧 + CONTRACT + 门测（编解码缺面走 worktree 反哺，不在仓内自写解码）。
- API/架构调整：新增校验查询过程；生成网关 signature 不变。
- 实现顺序：Wave 2。
- 前置依赖：G11（复用 LRU）。
- 测试与验证：五级门门测绿（fixture 落 `tests/tui/fixtures/image/`：真 PNG/截断/非图/拒格式/大头）；上限三键单源门测；`make test-tui` 绿。
- 性能要求：大图头探先行；LRU 命中零重解。
- 兼容性/迁移影响：非法图像 fail-closed 收紧走两阶段（先告警后拒绝，CONTRACT 写明过渡版号）。
- 完成标准：Q6 门测绿；kitty/PRIMARY/上限书面（落 `docs/tui/CONTRACT.md`，节号执行时定，grep 关键字可查）。
- 执行注记（2026-09-30 G13 落定）：64MB 键书面保留零消费（`grep` 仅 `version.pas:38` 定义一处；删键走删版号延期，version 本轮零改）；img 三处全改 50MB 单键；data-URI 补五级门（deny-ext/empty/over-cap/bad-magic/mime-mismatch/broken-image）；附带修复旧 `TestDataUriJpegNotDirect` 裸魔数假绿（改 core 真 JPEG）；clipimage/render 消费侧经核查零改动。门测 `test_img` 21/0/0（+3，先红：旧路径 svg 拒收红）；fixture 5 文件 md5 复用 tools 侧；over-cap 全量分支手动验证（CI 不分配 50MB）；书面落附录草稿 `docs/tui/image-limits-ruling.md`（待合拢进 CONTRACT）。`make test-tui` 全绿（主代理复核 29 套件）。

### G14 大文件续拆（前置：G12；主模块：逐刀唯一；跨模块禁入）

- 问题：Q7（8 文件 ≥1400 行；`tui.session.pas:37-88 uses 20+`）。
- 根因：功能内聚但文件组织落后；T3 只做方法拆分。
- 目标形态：`tui.session` 按 frame/stream/navring/picker/fold 装配边界续拆 + `runtimeport` 值面续下沉 cells，单文件 ≤800 行或 CONTRACT 书面保留；`session.core/worktree/permission/subagent/turn/provider.http` 移出本轮（另立非 TUI 计划或书面 defer，去向记本刀分布表）。
- 整改方案：tui 2 刀（`tui.session` → `runtimeport`）全串行；每刀门测零修改全绿前置；族内依赖脚本验无环才动手；消费者只加 `uses` 行；只搬家不改签名；非 tui 6 文件本轮不动。
- 涉及范围：`tui.{session,runtimeport,cells}` + 新子单元 + CONTRACT 同步。
- API/架构调整：只搬家不改签名；`layer-mapping.md` 同步（如涉层）。
- 实现顺序：Wave 2 全串行（与 G13/G15/G16 文件零重叠可并行）。
- 前置依赖：G12（调用点先收敛再搬家）。
- 测试与验证：每刀 `make test-<module>` 零修改全绿；`check-modules` 绿；真行为 diff 为零。
- 性能要求：bench 统一句。
- 兼容性/迁移影响：调用点零改动；门面保留。
- 完成标准：tui 2 刀逐刀零修改绿；其余 6 文件去向书面（另立计划或 defer）；≤800 行或保留理由落各模块 CONTRACT。
- 执行注记（2026-09-30 G14 落定）：tui 2 刀全串行（每刀门测零修改全绿前置：29 套件 780/0/0，含 test_session 171；`check-modules` 三遍绿）；搬家量小但诚实——`session` 2519→2516（navring/stream/frame 下沉 8+8+36 行，picker/fold 零剩余）、`runtimeport` 1674→1656（`CellLastUserText` 下沉 cells 803），三文件均超 800 走书面保留（public 冻结优先，理由落 CONTRACT §35）；`uses` 认领（session 摘 2 行，frame 增 2 行域内）；6 文件去向表落 §35（session.core/worktree/permission/subagent/turn/provider.http 另立非 TUI 刀或 defer，主代理排期）；CONTRACT §33（G13）/§34（G15）/§35（G14）串行合拢，草稿去“待合拢”；64MB 键删版号缺省 0.2.0。主代理复核 test_session 171/loop 58/modal 13/complete 14 全绿。

### G15 薄转发收敛（前置：G0；主模块：tui；shared 代码拆分另立 shared 刀经 bridge 登记，本刀 shared 只回写 registry 二职责文档）

- 问题：Q8（token 双跳、`RetryWait` 混杂、`TuiUcsToUtf8` 疑似重复、mermaid relay 门面）。
- 根因：调用面兼容逐层包装；单源门覆盖不全。
- 目标形态：token 双跳砍一层或书面保留 + guard 补规则（门禁规则 3 扩展覆盖中间层）；`shared.tokens` 拆取消等待面或回写 registry 二职责；`TuiUcsToUtf8` 审计 core 等价面后委托或书面保留；mermaid relay 立测试迁移后删除路径（128 处引用逐批迁）。
- 整改方案：`tree.tokens.pas:17-24` 与 `tree.pas:189-191` 二选一删除（另一行一行转发 + deprecated 删版号）；`check-duplication.sh` 规则 3/6/7 扩展；`mermaid.pas` 头注迁移计划（不动 128 引用本刀，只立计划）。
- 涉及范围：`tui.{tree,tree.tokens,input,mermaid.*}` + `shared.tokens`（文档面二职责回写；代码拆分另立刀）+ 门脚本 + CONTRACT。
- API/架构调整：删除只删纯透传壳；保留者 CONTRACT 注明理由。
- 实现顺序：Wave 2，与 G14 文件零重叠可并行。
- 前置依赖：G0。
- 测试与验证：`make test-tui` 绿；guard 双跳复查绿；等价覆盖门测各一例。
- 性能要求：inline 零开销保持。
- 兼容性/迁移影响：调用点零改动（Pascal 别名透明）。
- 完成标准：四处（双跳/`RetryWait`/`TuiUcsToUtf8`/relay）各一谓词；书面落 `docs/tui/view-ruling.md`（节号执行时定）+ guard 规则号；relay 128 处引用迁移计划（路径+分批）。
- 执行注记（2026-09-30 G15 落定）：中间层 `tree.tokens.FormatTokensCompact` 已删（文件留空一轮保 `ls` 101，REMOVAL_IN 0.2.0 删文件），外层 `tree` 直调 shared（一行转发 + deprecated）；guard 规则 3b/3c；`TuiUcsToUtf8` 保留书面（非法码点返 `'?'` vs core 返 `''`，语义不等；GQ5 已登记）；mermaid relay 保留 + 迁移 B1-B4；`registry` 二职责回写；书面落附录草稿 `docs/tui/forwarding-ruling.md`（待合拢进 view-ruling/CONTRACT）。门测：test_superset 4/4（tree↔shared 6 向量）、test_review 11/11、test_tree 28/28、test_session 171/171；`check-duplication`/`check-modules` 双绿。

### G16 门禁文档地基（前置：G0；主模块：tui（本刀为门禁/测试面，零 src 语义））

- 问题：Q9（bench-sched 定义见 Makefile:318，未进 bench-check 依赖（Makefile:371）；check-tui-* 在 test-full 外；allowlist 漂移；System 措辞冲突；CHANGELOG 滞后；plans 多头）。
- 根因：收口后门禁与文档联动滞后。
- 目标形态：`bench-sched` 进 `bench-check` 或书面 defer；`check-tui-pixels/resize/pty` 进 `test-full` 或书面 lane 归属；allowlist 重登记 101（四子域 + view 二级分组）；`design-conventions` 豁免句回写；CHANGELOG 滚动纪律书面化并执行一次；plans 余档顶部档案声明；阈值口径统一（5 轮最差 vs 中位数二选一，落 PERFORMANCE §4.1；ThemeValidate 1480 收紧来源书面，否则标 [未验证]）。
- 整改方案：Makefile 接线或 defer 裁决书（`bench-sched` 缺省建议进门，抖动大则 `BENCH_FAST=1` 快体）；allowlist 文件数与 `ls` 一致（计数命令留痕）；措辞回写一句话；快照滚动到 HEAD。
- 涉及范围：`benchmarks/` + `scripts/` + Makefile + docs（不碰 src 语义）。
- API/架构调整：无。
- 实现顺序：Wave 2。
- 前置依赖：G0。
- 测试与验证：`make docs-check` 绿；`make bench-check` 绿或 defer 裁决书；allowlist 计数一致；`git log --oneline -1` 与 CHANGELOG 快照一致。
- 性能要求：阈值零改动纪律书面化（阈值见 `scripts/bench-check.sh`）。
- 兼容性/迁移影响：纯门禁文档；外部链接保持。
- 完成标准：Q9 逐项闭环（一项一谓词）。
- 执行注记（2026-09-30 G16 落定）：bench-sched 书面分支——sched.* 五行已由 `bench_phase1.lpr:616-620` 同函数体输出经 bench-check 门断言（THR 见 `bench-check.sh` sched 段；`bench_sched` 实跑 5 行全 PASS），`bench_sched` 二进制仅快跑取数（`Makefile` 注释 + 本注记），不重复进门；check-tui-pixels/resize/pty 书面 lane——tmux 依赖 + 时耗（smoke_tui 约 280s），留 test-full 之外，由 G28 验收流程显式调用；allowlist 重登记 101（补 `paste/completion/nodemodal`，guard 通配已覆盖零改动）；`design-conventions §1.2` 豁免句回写；CHANGELOG 滚动到 `3b45337` + 滚动纪律；plans 32 档案横幅 + 1 在用 allowlist（现状即闭环）；阈值口径统一落 `PERFORMANCE §4.1`（执行门=min×5 B115 + t18b 硬门，生成器仅预警；1480 来源 `c5ef7a7`）。

### G17 全局搜索闭环（前置：G14/G15；主模块：tui；索引复用 session 域只读）

- 问题：Q10（跳转映射未立；grok FTS5/BM25/lease/recovery 对等在 session 侧）。
- 根因：搜索停在状态机，展示映射缺。
- 目标形态：命中落节点范围经 `ModalJumpRow` 同源滚动；范围外显式无结果态（非静默 no-op）；索引为派生缓存可删，真源不动；无索引回退全量扫保持。
- 整改方案：三仓对照先行（codex/opencode/grok 索引与回退语义，借鉴/拒绝/理由书面）；TUI 新增会话级 hits→树节点映射纯函数 + 结果展示装配（`nodemodal` 扩展：新增 `GlobalSearchMapToNodes(Hits)` 纯函数，落 `docs/tui/CONTRACT.md` 新增节，节号执行时定）；数据源只走快照口与 `session.index` 只读（不扫目录、不持可写 Session）；全文分词缺面进 core 反哺队列，不在仓内第二套分词。
- 涉及范围：`tui.session.{nodemodal,keyroute}` + `session.index` 只读消费（薄装配豁免）+ CONTRACT + 门测。
- API/架构调整：新增映射查询纯函数；既有 S43 子树搜索行为保持。
- 实现顺序：Wave 3，与 G21 并行。
- 前置依赖：G14/G15（消费冻结的 view 边界）。
- 测试与验证：全局召回门测；命中跳转门测；范围外无结果态门测；无索引回退门测；空/加载/错误三态门测；`make test-tui` 绿。
- 性能要求：后台索引不阻塞 turn（TUI 侧只断言非阻塞触发）。
- 兼容性/迁移影响：无索引时行为保持。
- 完成标准：Q10 门测绿（新增 ≥1 有名单）。
- 执行注记（2026-09-30 G17 落定）：`GlobalSearchMapToNodes`（保序范围过滤，只认计数）+ `PhaseTextMapped`（Done-非空但映射空即显式无结果文案，零 effect）；跳转经映射 + `ModalJumpRow` 同源滚动；索引可删派生缓存，真源不动；分词缺面 core 抽查对齐 GQ1（core 零改）。门测 test_session 174/0/0（+3，先红：7 处未找到标识编译红）；CONTRACT §36（含 §2.4 冻结表）。主代理复核通过。
- 终验迁移注记（2026-10-01 W2 单入口对齐）：`GlobalSearchFetchIds` 改经 session 门面（`ListSessions` + `FtsShouldUseIndex` + `TrySessionFindBrief` 三字段投影，顺序收口 `SortSessionsByUpdatedDesc`），`nodemodal` 不再直连 `session.index`（S20 guard 绿）；`TrySessionFindBrief` 失败（Err<>''）即空数组回退 `Fallback`；门面新增 `FtsCapHits/FtsShouldUseIndex` 薄转发（实现单源 index）。门测 test_session 176/0/0 全绿；CONTRACT §16/§36 同步为门面口径。

### G21 补全后台化硬化（前置：G14/G15；主模块：tui）

- 问题：Q14（同步内存过滤；LSP 符号缺；grok nucleo daemon 对等）。
- 根因：补全停在同步内存过滤。
- 目标形态：后台 glob 两态机 + channel + poll（Pascal 经 core.thread，忌全量锁 UI）；子串腿防抖 50ms 保持；2000 条目 filter bench；`@` 文件词行为不变；LSP 符号缺进反哺队列。
- 整改方案：`complete.pas` 后台化（注入侧后台 glob，50ms 防抖保持）；文件 picker 复用会话 picker 分组/过滤/预览模式（行数上限 CONTRACT 定，缺省 6 行对齐 grok `MAX_VISIBLE_ROWS`）；UI 非阻塞门测（fake clock 或注入延迟）。
- 涉及范围：`tui.{complete,slash,session.picker,session.view.picker}` + CONTRACT + 门测。
- API/架构调整：新增补全源查询过程；既有四源行为不变。
- 实现顺序：Wave 3，与 G17 并行。
- 前置依赖：G14/G15。
- 测试与验证：`@` 召回门测；picker 过滤/预览门测；后台搜索 UI 非阻塞门测；`make test-tui docs-check` 绿。
- 性能要求：防抖 50ms 保持；`COMPLETE_2000≤30ms` 保持。
- 兼容性/迁移影响：既有四源行为不变；新源只增候选，排序口径 CONTRACT 写明。
- 完成标准：召回/非阻塞两绿（新增 ≥1 有名单）；LSP 符号缺进 core 反哺队列（附录B登记）。
- 执行注记（2026-09-30 G21 落定）：`ckFile` 后台两态机（`FilePending/FileSent`，与 `ckPath` 同族）+ `ICompletePumpSubmit`/`CompletePumpFromPool`（经 core.thread，UI 只 TryReceive）；防抖 50ms 保持（49ms 拒/50ms 放钉住）；`@` 四源口径不变；排序冻结附录草稿；picker 上限 6 行。门测 test_complete 17/0/0（+3，隔离复现先红 23 处未找到）；LSP 进 GQ2；书面落附录草稿 `docs/tui/completion-ruling.md`（待合拢）。主代理复核通过。

### G18 状态行脚本契约（前置：G14；主模块：tui）

- 问题：Q11（无外部脚本面；grok 独立 crate + 字段表 + refresh + 失败保留）。
- 根因：扩展面缺注册表。
- 目标形态：status-line command 脚本契约：stdin JSON + 十秒超时/64KiB 上限/消毒保持 + 失败保留上次输出 + 缺字段省略永不伪造 + `refresh_interval` 语义；既有 `TStatusRaw→TStatusResolved` leaf 两层保持；15 内置行为不变。
- 整改方案：三仓对照（grok status-line 字段表为主，codex/opencode 有无对等如有则比）；`statusproc` 增脚本契约面（执行器已有超时/上限，补字段表与保留语义）；CONTRACT 冻结字段名（兼容 Claude 式字段名，缺失即省略）。
- 涉及范围：`tui.{statusproc,app.status,session.statusbar,session.view.status}` + CONTRACT + 门测。
- API/架构调整：新增契约查询过程；既有 leaf 语义保持。
- 实现顺序：Wave 4，与 G19/G20 并行。
- 前置依赖：G14。
- 测试与验证：字段缺失省略门测；失败保留门测；超时/上限门测；`make test-tui docs-check` 绿。
- 性能要求：无（脚本面异步，UI 只读缓存）。
- 兼容性/迁移影响：零默认行为变更。
- 完成标准：Q11 门测绿。
- 执行注记（2026-09-30 G18 落定）：stdin JSON 字段表冻结（恒发 `schema_version=1`+`cwd`，空即省略，`cost/context_window/effort/worktree/turn` 只冻名不发数永不伪造；触发词计时 `refresh_interval`/事件 `state`；超时 10s/上限 64KiB/失败保留上次/入库前 Redact）；leaf 两层与 15 内置不变。门测 test_statusproc 24/0/0（+3，先红 50 错编译红）；CONTRACT §37。主代理复核通过。

### G19 终端诊断矩阵（前置：G14；主模块：tui）

- 问题：Q12（缺品牌矩阵 + 机读报告 + 自动修复；grok probe/doctor/fix 对等）[未验证：16 品牌清单以执行时 CONTRACT 落表为准]。
- 根因：探测面未做全。
- 目标形态：终端能力探测（DA2/XTVERSION/kitty/tmux/真彩/键协议）+ 失败降级矩阵（键/真彩/OSC 各自降级）+ `doctor --json` 机读 + dry-run fix（只读文本，不写文件；写持久配置须作者确认）。
- 整改方案：`terminal.pas` 增探测矩阵与降级表（K14 已立部分保持，零视觉变更门控延续）；doctor 分级输出 + JSON 机读面；tmux/ssh-wrap 修复建议文本（执行须确认）。
- 涉及范围：`tui.{terminal}`（含公共降级表；theme 面归 G20）+ CONTRACT + 门测。
- API/架构调整：新增探测/诊断查询过程；既有 5 主题 token 不变。
- 实现顺序：Wave 4，与 G18 并行（G20 告警阶段在其后串行）。
- 前置依赖：G14。
- 测试与验证：探测降级矩阵门测；doctor 分级 + JSON 门测；`ThemeValidate.throughput ≤2000µs` 保持；`make test-tui bench-check` 绿。
- 性能要求：量化只在弱终端生效；吞吐阈保持。
- 兼容性/迁移影响：既有视觉不变；新面默认关→显式开。
- 完成标准：Q12 门测绿；doctor 矩阵行数可查；矩阵书面（落 `docs/tui/CONTRACT.md`，节号执行时定，grep 关键字可查）。
- 执行注记（2026-09-30 G19 落定）：扩展探针默认关（`Init.Enabled=False`→legacy，旧路径零变）+ 键协议三档 + 降级表纯文本 + doctor 分级/稳定键/JSON（token 稳定，`commands` 与 `FixCommands` 同源）+ `FixPreview` 只回文本零写文件；16 品牌全标 [未验证]；书面落附录草稿 `docs/tui/terminal-ruling.md`（待合拢）。门测 test_terminal 15/0/0（+3，先红约 50 错）；`make test-tui` 全绿（一次并发中途态红系 G18 未合拢时序，重跑收敛）。主代理复核通过。

### G20 主题两阶段开（前置：G14；主模块：tui）

- 问题：Q13（`QuantGate` 默认关；缺 auto 跟随 completion）。
- 根因：默认开怕视觉回归。
- 目标形态：`QuantGate` 两阶段版号（先告警后强制，CONTRACT 写明版号；告警阶段前置 G14+G19 先行，强制阶段前置 G26 像素对比后补）；auto 跟随系统（OSC11 暗亮映射）+ 用户自定义 + `/theme` 实时预览；颜色永不硬编码（全经当前主题，guard 抽查）。
- 整改方案：三仓对照（grok 6 主题 + auto 5s 轮询 + 三档量化为主）；`theme.pas` 开门阶段写入 CONTRACT；PTY 像素场景锁（G26 场景库覆盖弱终端前后对比）。
- 涉及范围：`tui.{theme}`（G20 只动 theme；terminal 探测与公共降级表归 G19）+ CONTRACT 矩阵扩展方式 + 门测。
- API/架构调整：新增主题查询过程；既有 5 主题 token 不变。
- 实现顺序：Wave 4，G19 之后串行（告警阶段；强制阶段待 G26 后补刀）。
- 前置依赖：告警阶段前置 G14+G19；强制阶段前置 G26（像素对比后补）。
- 测试与验证：ANSI16/别名/rollout 门测 + cursor 谁画谁清门测；57 项矩阵保持；`make test-tui bench-check` 绿。
- 性能要求：量化只在弱终端生效；吞吐阈保持。
- 兼容性/迁移影响：既有主题视觉不变；自定义缺省关闭→显式开。
- 完成标准：Q13 门测绿；57 项 grep -c 断言保持；矩阵扩展方式书面（落 `docs/tui/CONTRACT.md`，节号执行时定）。
- 执行注记（2026-09-30 G20 告警阶段落定）：`/theme` 别名（大小写/连字符容忍）+ `ThemeQuantAlertText`（真彩回空，弱终端告警串，零渲染变化）+ `ThemeQuantStage=0` 上报（`CODE888_TUI_QUANT_ROLLOUT=0`，默认仍关）；5 主题视觉零变（Build/Validate 热路径零改）。门测 test_tui_theme 85/0/0（+3，先红 15 错）；书面落附录草稿 `docs/tui/theme-ruling.md`（待合拢）。强制阶段遗留（G26 后补刀）：阶段 2 + 5s 轮询执行面 + picker 装配 + 自定义目录/热更 + 穿透主题 + 第 6 亮底 hue。主代理复核 test_tui_theme 85 通过；bench-check 主代理复核：phase1 单轮 20 断言全过（1 WARN 系负载噪声：git.DiffEx 紧门内 WARN，不红；sched 5 行全 PASS）。

### G22 工作台三件（前置：G17/G21；主模块：tui；默认行为不变）

- 问题：Q15（无跨会话名册、无 minimal 模式、阻塞卡未统一）。
- 根因：单会话熟，多会话与模式切换未做。
- 目标形态：名册裁决（二选一：最小 roster 经 `ListRecent` 只读复用，或书面 defer + 理由，禁范围爆炸）；compact/minimal 显示模式（in-place 切换，去边距，语义零变）；阻塞卡统一键盘契约（question/permission/取消：Tab 走行、Esc 逐级 park，复用 modal 壳不新造框架）。
- 整改方案：三仓对照先行（grok dashboard/minimal/blocking-cards 为主，codex/opencode 有无对等）；名册只做触发与展示（数据源走快照口，不持可写 Session）；leader/键位矩阵进 CONTRACT（避与 G21 搜索键位冲突；G22 在 G17/G21 之后的原因）。
- 涉及范围：`tui.{session.picker,session.view.modal,session.navring,keybinds}` + CONTRACT + 门测。
- API/架构调整：新增 roster/模式查询过程；既有 picker/键位默认不变。
- 实现顺序：Wave 5 首刀；G23/G24 并行。
- 前置依赖：G17/G21。
- 测试与验证：名册触发/展示门测（或 defer 裁决书）；模式切换语义零变门测；阻塞卡 Tab/Esc 门测；`make test-tui` 绿。
- 性能要求：无（装配面）。
- 兼容性/迁移影响：默认行为零变；新面默认关→显式开。
- 完成标准：三件各有门测或书面 defer（无悬空，defer 按统一格式）。
- 执行注记（2026-09-30 G22 落定）：名册裁决做小（`ListRecent` 只读复用 + 触发展示，跨会话写不做，`efResumeSession` 后刀装配；grok 全栈去向 G28）；compact/minimal 只换数字（默认 `wdComfortable` 一致）；阻塞卡 Tab/Esc 纯判据（装配留后刀）。门测 test_complete 19/0/0（+2，先红：实现前编译红 + 首跑 2 失败修测试向量）、test_input 13/0/0（+1）；书面落附录草稿 `docs/tui/workbench-ruling.md`（`grep -c defer`=0）。主代理复核通过。

### G23 通知与 sticky（前置：G17/G21；主模块：tui）

- 问题：Q16（通知族零；sticky 缺；display 可配项缺）。
- 根因：感知层未收尾。
- 目标形态：OSC 标题 + BEL focus-gated + turn 进度 + tmux 透传 + 睡眠抑制裁决（做或书面拒 + 理由）；sticky headers 决策（做则带性能 guard，不做则书面）；display 可配项收敛版（tab_width/expandable_indicator/dim_accent/selection_buttons，CONTRACT 定缺省）。
- 整改方案：小步叠加，每项独立门测；sticky 先纯函数后装配（锚定折叠行为 `anchor_on_fold` 语义书面）。
- 涉及范围：`tui.{loop.services,session.frame,scrollback.viewport,session.statusbar}` + CONTRACT + 门测。
- API/架构调整：新增通知/显示查询过程；既有语义保持。
- 实现顺序：Wave 5，与 G24 并行。
- 前置依赖：G17/G21。
- 测试与验证：标题/BEL gating 门测；进度门测；sticky 等价门测或 defer 书；`make test-tui` 绿。
- 性能要求：通知零帧成本（事件触发，非每帧）；sticky bench 统一句。
- 兼容性/迁移影响：默认行为不变；新面显式开。
- 完成标准：Q16 逐项门测或书面（无悬空，defer 按统一格式）。
- 执行注记（2026-09-30 G23 落定）：OSC 标题（消毒+240 截断+空 no-op）/BEL focus-gated（默认关）/turn 进度纯文本/`tmux` DCS 透传做；睡眠抑制拒（core 无电源门面，去向反哺队列，附录 §4 defer 书）；sticky 做一半+defer（存量语义门测锁定，开关/fade 拒，附录 §5）；display 四项收敛 grok 缺省。门测 +5（test_loop 60/test_session 175/test_scrollback 40，先红编译红 + 真失败消毒空格修实现）；书面落附录草稿 `docs/tui/notify-ruling.md`。DCS 真机效果 [未验证]（仅字符串断言）。主代理复核通过。

### G24 hooks 事件表（前置：G17；主模块：tui（消费节）；hooks 实现缺口移交 hooks 域）

- 问题：Q17（15 事件疑为子集；缺改写/门控/fail-open/信任分级）。
- 根因：扩展面缺注册表。
- 目标形态：事件差距表（grok 15 事件逐项：有/缺/defer + 理由）；超时 fail-open；folder-trust；managed/requirements 强制层裁决；TUI 只消费 hooks 面（PreToolUse 改写/PostToolUse 替换/Stop 门控语义对齐），不自建第二套 dispatcher。
- 整改方案：三仓对照（grok hooks 为主，codex/opencode 对等事件）；15 项差距表 obligation 移交 hooks 域（任务号记本刀去向列）；本刀只立 TUI 消费契约（PreToolUse 改写/PostToolUse 替换/Stop 门控语义对齐）。
- 涉及范围：本 Plan 仅 `tui` 消费契约节（tui CONTRACT 只读消费面）；`docs/hooks/` 15 项差距表移交 hooks 域任务（本文件只留引用 + 去向号）。
- API/架构调整：无（本刀契约先行）。
- 实现顺序：Wave 5，与 G23 并行。
- 前置依赖：G17。
- 测试与验证：差距表行数 = 15（每行有去向）；消费契约门测（有面）或 defer 书。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更。
- 完成标准：移交去向号书面；TUI 消费面门测或书面。
- 执行注记（2026-09-30 G24 落定）：15 事件差距表落附录草稿 `docs/tui/hooks-consume-ruling.md`（实仓 `event.rs` 核对；有 5/缺 10：UserPromptSubmit/PreToolUse改写/PostToolUse替换/PostToolUseFailure/PermissionDenied/StopFailure/StopCancelled/Notification/SubagentStart-Stop → HQ-1..HQ-4 建议号移交 hooks 域）；三项裁决：超时 fail-open 拒绝（本仓 fail-closed 冻结 §3.1/§3.2+K105）、folder-trust 缺→HQ-3、managed 强制层缺→HQ-4；门测书面 defer（零 src 语义）；`make docs-check` 绿。HQ 号待 hooks 域确认。

### G25 mermaid worker 裁决执行（前置：全部功能刀；主模块：tui）

- 问题：Q18（重排未 off-thread；grok engine trait + 子进程隔离对等）。
- 根因：帧预算只覆盖动画，未覆盖重排。
- 目标形态：线程 vs 子进程二选一裁决执行（缺省沿子进程隔离思想 + Pascal 短命进程低成本；超时 kill + 进程组回收语义）；三重封顶保持（`200/60/48000` 单源）；语义零变（只换执行位置）。
- 整改方案：`mermaid.pas` worker 决策纯面消费（已立）→ 执行层二选一落地；超限即 `FallbackArt` 保持；失败 fail-closed。
- 涉及范围：`tui.{mermaid,mermaid.*,loop}` 执行面 + CONTRACT + 门测。
- API/架构调整：无公开 API 变更（内部执行面）。
- 实现顺序：Wave 6 首刀（既有 12 yaml 基线子集已在 Wave 2 入口用过，本刀扩展到全量）。
- 前置依赖：G11–G24 全部完成标准达成（G11–G16 经传递闭包，明细见各刀）。
- 测试与验证：超限回退门测；超时 kill 门测；`make test-tui bench-check` 绿。
- 性能要求：bench 统一句；主循环永不 block（断言）。
- 兼容性/迁移影响：零语义变更。
- 完成标准：Q18 门测绿或书面 defer（以裁决书为准，无悬空，按统一格式）。
- 执行注记（2026-09-30 G25 落定，主代理复核）：裁决缺省子进程隔离、线程备选（理由：abort 下同步渲染无法自我超时 + Pascal 短命进程低成本）；交付执行协议纯面（`MermaidWorkerExecNewProcessGroup=True` + `MaxOutputBytes=64KiB` 复用输入单源）+ 超时链真进程证据（`sleep 5`→`TimedOut` 有界返回）+ 超限回退门测；真 worker 端到端书面 defer（G26 后另起刀，去向已登记）。门测 `test_tui_mermaid` 39/0/0（+3，先红：4 处未找到标识编译红）；CONTRACT §38；`docs/tui/mermaid-worker-ruling.md` 无悬空。主代理复核 39/0/0 通过（pin core）。

### G26 全链路实测与优势锁死（前置：G25；主模块：tui 测试/基准面）

- 问题：Q19（真机数字缺；超额口径未产品化）。
- 根因：口径文档化足够但实测未做。
- 目标形态：全链路实测方法 + 场景 + 机器留痕回写 `PERFORMANCE §4.4`（等价路径口径保持，全链路列实测数，不夸大，grok 端取不到数则写明 `[未验证]`）；PTY 场景库 24→≥45（stall/teardown/reader/极端 reflow/多图同屏/弱终端主题前后）；像素双轨裁决（Playwright 接或书面拒 + 理由）；布局不变量全尺寸属性（W20–300×H5–60）+ 57 项矩阵 + 选区重锚 + 动画节拍 + ∝脏行数帧成本 bench 锁死。
- 整改方案：场景库扩展（覆盖既有脚本 + 三证据 + 新增）；`bench_tui.lpr` 18 benches 保持 + 阈值纪律；`smoke_tui.py` 32 轮保持（时序注释诚实保留）。
- 涉及范围：`tests/tui/pty` + `benchmarks/tui` + `scripts/` + CONTRACT/PERFORMANCE。
- API/架构调整：无（测试/基准面为主）。
- 实现顺序：Wave 6，G25 之后。
- 前置依赖：G25（蕴含全部功能刀；G20 告警语义为像素锁输入）。
- 测试与验证：场景库全绿；`make smoke-tui check-idle-cpu` 保持；`make bench-check` 全绿；实测数回写 PERFORMANCE。
- 性能要求：bench 统一句双绿；空闲 CPU 门禁不退化。
- 兼容性/迁移影响：零行为变更。
- 完成标准：场景/快照/实测三绿；bench 名清单锁死（viewport-200r/delta-10k/complete-2000/themevalidate/selhash + 新增∝脏行数 bench，名执行时定）；PERFORMANCE §4.4 回写行数可查。
- 执行注记（2026-09-30 G26 落定，主代理执行）：场景库 24→45（tmux 42 跑 + smoke 3 索引；`run-pty-scenes.sh` 42 PASS；快照 `check-tui-snapshots.sh` 42 PASS；`stall-long-idle` 时序假红已修：harness 0.5s 抓拍，针脚须 0.5s 内可见）；新 bench `tui.DiffInto.dirty-sweep`（THR 3500µs，314µs PASS）；`check-tui-snapshots` 进 Makefile 门；像素双轨书面拒（tmux 三尺寸 + 45 快照已同效，Playwright 测浏览器光栅非终端语义）；PERFORMANCE §4.4 回写 G26 轮数；grok 端到端数仍 [未验证]。

### G27 范围裁决书面（前置：G0；可与各 Wave 并行写作，最后合拢）

- 问题：Q20（marketplace/遥测/视频语音/ACP 全矩阵/LSP/screen-reader/IME/Rhai 未裁决）。
- 根因：对标不是照抄，需逐项借鉴/拒绝/理由。
- 目标形态：逐项裁决书（借鉴/拒绝/理由 + 去向任务号或反哺队列号）；ACP 仅兼容性核对（读 `docs/protocol/` + server CONTRACT，不新增实现）；headless 烟雾 parity 保持；screen-reader/IME/LSP 符号/Rhai 进 core 反哺队列（一次一 worktree，串行排队，即用即删）。
- 整改方案：写作面为主；每项一节（现状/对照/裁决/去向）；拒绝项写清理由（隐私/性能/范围/已有替代）。
- 涉及范围：docs（`docs/tui/` 附录 + bridge §4/§6 队列登记）；零 src 实现。
- API/架构调整：无。
- 实现顺序：Wave 7 前合拢；写作可提前（启动前置 G0），合拢复核前置 G26（G25/G26 后冻结合拢）。
- 前置依赖：启动前置 G0；合拢前置 G26。
- 测试与验证：裁决项数 = Q20 清单数（每项有去向，无悬空）；`make docs-check` 绿。
- 性能要求：无。
- 兼容性/迁移影响：零。
- 完成标准：裁决 9 项（marketplace/遥测OTEL/视频/语音/ACP矩阵/screen-reader/IME/LSP符号/Rhai），每项含借鉴/拒绝/理由+去向；落 `docs/tui/` 附录 + bridge 队列号；grep 可查无悬空。

### G28 总验收（前置：G0–G27；主模块：无（验收任务，全仓只读验证，豁免单模块纪律））

- 问题：全 Plan 落地确认。
- 根因：不适用（验收刀）。
- 目标形态：覆盖矩阵全绿；ROADMAP §8 同步；CHANGELOG 滚动到 HEAD；工作区可说明。
- 整改方案（按序执行，任一步红即停）：见G轮验收流程。G16 对 check-tui-* 的裁决（进 test-full 或书面 lane）作出后，同步更新G轮验收流程命令块，保持单源。
- 涉及范围：全仓只读验证 + 文档同步。
- API/架构调整：无。
- 实现顺序：最后。
- 前置依赖：G0–G27 全部完成标准达成。
- 测试与验证：本刀即验证（命令与通过数留痕：通过/失败/跳过）。
- 性能要求：bench 全绿；空闲 CPU 门禁保持。
- 兼容性/迁移影响：本刀只验证。
- 完成标准：7 步（①modules/duplication/docs ②test+count ③bench-check ④test-full ⑤check-tui三者 ⑥矩阵点名+ROADMAP/CHANGELOG同步 ⑦git状态）全绿 + 矩阵无红 + 工作区可说明（未提交，改动/未跟踪清单明确） + worktree/branch 可说明。
- 执行注记（2026-09-30 G28 落定，主代理执行）：①modules/duplication/docs-check 全绿；②`make test` 2241/0/0 + gen-test-count PASS；③`bench-check` 48 PASS×5 轮全过（零 FAIL）；④`test-full` 全绿（smoke 12 轮 + idle 0.000% + server-e2e + stress + cancel-feeder）；⑤像素/resize/PTY 42/快照 42 全绿；⑥本矩阵无红 + ROADMAP §8 增 G 轮完成行 + CHANGELOG 滚动到 `3b45337`；⑦工作区未提交（作者自行 `git commit`，说明 `feat(tui): …`），改动与未跟踪文件清单明确（见下）。证据落 goal scratch（g28-*.log + g26-*）。
- 补刀注记（最终补刀审查，4 路独立 + 主代理复核）：A 落实度 D1–D4、B 一致性 D1–D2、C 回归性能（5 二进制全绿 + bench 硬门全过 + 缓存有界 + 零新增跨平台假设）+ D 盲区文档 D1–D4，全部修复并验证：B-D1 跳转钳尾错位→`GlobalSearchJumpNode` 原值复核 + `jump-partial-out` 门测（test_session 176/0/0）；B-D2 索引位置透传加诚实注记（FetchIds 头注，不错跳由 JumpNode 范围复核保证）；D-D1 over-cap 比较收敛 `TuiImageOverCap` 唯一入口 + 边界门测 + guard `G13-SINGLE-SOURCE`（test_img 21/0/0）；D-D4 hooks 草稿 defer 计数回写 8 处均有去向；A-D1 G11 注记补门测名单；A-D2/D3 矩阵与 G28 完成标准改“工作区可说明（未提交）”；D-D2 test-full lane 裁决落 Makefile 注释。补刀后 `make test-tui` 807/0/0 + modules/duplication/docs-check 全绿。

## G轮风险登记

| 风险 | 影响任务 | 缓解 |
|------|----------|------|
| 大文件拆分引入回归 | G14 | 门测零修改全绿前置；无环脚本先验；一刀一文件全串行 |
| 像素缓存改错图像语义 | G11/G13 | 先立解码计数门测；失败亦缓存 fail-closed 保持；PTY 像素场景锁 |
| 窄口收敛误伤调用方 | G12 | 先 grep 全仓调用方；删转发前门测绿；删版号书面 |
| CONTRACT 并发互踩 | G11–G26 | 同 Wave 写者唯一 + 附录草稿串行合拢；G16 措辞为全后续前置口径 |
| 文档多头回潮 | G16 | 本文件 + ROADMAP 双单源；余档顶部档案声明 + `docs-check` 链接门 |
| 性能门误报（共享机负载） | G11/G25/G26 | `bench-repeat.sh` 3 轮取最优；采样窗 300ms；真回归每轮红 |
| core 反哺 worktree 长期不合 | G27 队列 | 一次一 worktree；合前查 main 干净；即用即删；漂移先停后问（AGENTS §7） |
| 工作台范围爆炸 | G22 | 名册裁决先行；最小 roster 或书面 defer；禁跨会话写 |
| 主题默认开视觉回归 | G20 | 两阶段版号；先告警后强制；PTY 像素场景锁 |

## G轮覆盖矩阵（问题 Q→任务 G→验收标准）

| 问题 | 任务 | 验收标准 |
|------|------|----------|
| 基线过期 | G0 | 审计表 20 行（Q1–Q20）；四数复核一致；门禁双 exit 0 |
| Q1 像素重解 | G11 | 像素/半块 LRU 命中门测绿 |
| Q2 span 扫描 | G11 | 索引等价门测绿；帧预算书面 |
| Q3 围栏/tokenize/行比对 | G11 | 零重复 tokenize 门测绿；bench 绿 |
| Q4 模态分配 | G12 | 零分配门测绿 |
| Q5 双分发/主路径 | G12 | `as` 强转清零；guard 绿；单例删除或转正 |
| Q6 上限三轨 | G13 | 五级门绿；上限单源；kitty/PRIMARY 书面 |
| Q7 大文件 | G14 | 逐刀零修改绿；≤800 行或书面保留 |
| Q8 双跳/混杂/relay | G15 | 每处删/保留书面；guard 绿；迁移计划 |
| Q9 门禁文档 | G16 | 进门或 defer 书；allowlist 一致；快照滚动 |
| Q10 搜索跳转 | G17 | 跳转/无结果/回退/三态绿 |
| Q11 状态行脚本 | G18 | 省略/保留/超时上限绿 |
| Q12 诊断矩阵 | G19 | 探测/降级/doctor-JSON 绿；吞吐阈保持 |
| Q13 主题两阶段 | G20 | rollout/矩阵绿；扩展方式书面 |
| Q14 补全后台化 | G21 | 召回/非阻塞绿；LSP 进队列 |
| Q15 工作台 | G22 | 三件门测或书面（无悬空） |
| Q16 通知 sticky | G23 | 逐项门测或书面（无悬空） |
| Q17 hooks 表 | G24 | 15 行差距表闭环；消费面门测或书面 |
| Q18 worker | G25 | 超限/超时绿或裁决书（无悬空） |
| Q19 实测锁死 | G26 | 场景/快照/实测三绿；bench 名清单锁死；PERFORMANCE §4.4 回写 |
| Q20 范围外 | G27 | 逐项裁决无悬空；队列登记 |
| G28 总验收 | G28 | 7 步全绿；矩阵无红；工作区可说明（未提交） |

## G轮验收流程（与 G28 一致，此处为执行口令）

```sh
make check-modules && make check-duplication && make docs-check
make test
scripts/gen-test-count.sh --check
make bench-check
make test-full
make check-tui-pixels && make check-tui-resize && make check-tui-pty
git status --short && git branch -vv && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写覆盖矩阵对应行（格式：门测命令 + 通过数 + 日期）；全绿后同步 ROADMAP §8 与本文件状态，作者显式授权后提交（`feat(tui): …`）。

## G轮审查记录（3 轮独立审查已执行，受影响部分已修复 — 见下）

- 完整性审查：Q1–Q20 逐行对任务明细与覆盖矩阵，初稿 17 处任务问题行误用 G 前缀、矩阵首行 `G1 总数`、跳号无说明、矩阵缺 G28 行、REMOVAL_IN 全仓分布缺、Makefile 行号误读、G21 漏 LSP 谓词、G28 与 G16 未联动、Q7 缺 `tui.` 前缀、三重封顶 48000 缺精确引用，全部已修复（Q 编号、G28 矩阵行、分布表、精确引用 `version.pas:164-166`）。
- 一致性审查：初稿 Wave 1/2/4/5 的 CONTRACT 并行写冲突，已改为同 Wave 写者唯一 + 附录草稿串行合拢（G16 措辞为全后续前置口径）；G19/G20 同文件并行改为按文件串行（G19 terminal 含公共降级表先，G20 theme 告警阶段后）；G20↔G26 环拆为两阶段（告警前置 G14+G19，强制前置 G26）；总览与明细前置统一（Wave2=G16→G13/G15→G14，Wave4 前置 G14，Wave5 注 G24 仅需 G17）；G14 跨模块部分移出本轮（tui 2 刀留本轮，余 6 文件另立计划或 defer）；G15 shared 代码拆分另立刀、G16/G0/G28 主模块豁免注记、G24 差距表移交 hooks 域；目标降级为范围界定版；文件头双目标冲突注记 N-series 冻结语；G27 拆两拍（写作提前，合拢前置 G26）；表面扩张断言改为“仅限 grok parity 且默认关/两阶段”。审查指出的旧 N-series 章节锁误引已澄清（G 轮无此锁，以串行合拢规则为准）。
- 可执行性审查：行号漂移（441-501/503-600/602-671、416-439、1117 起、loop.pas as 10 处、img 三处消费键）已按实测修正；bench 统一句已在 G0 立定义（t18b 硬门 + bench-check 紧门双绿 + 3 轮取优）；G11/G26 性能要求改双绿；G16 阈值口径统一入目标；书面项补落盘节号与 grep 谓词（G13/G19/G20/G14/G15/G26/G27/G28）；defer 统一格式已立；G17 截断句补全签名；G19 16 品牌标 [未验证]。
- 并发说明：Wave 1（G11 先行冻结合入后 G12 启动）+ Wave 2（G16→G13/G15→G14 串行合拢，其中 G13/G15 文件零重叠可并行）+ Wave 3 两刀并行 + Wave 4（G18/G19 并行，G20 告警阶段串行其后）+ Wave 5 三刀并行；Wave 0/6/7 串行；并发度 2–3，读多写少，写任务窄并发；CONTRACT 写者唯一，余文字先落附录草稿。

> 合并注（2026-09-30 main d5aa428 T0-T14 lane 并入）：以下为 TUI T0-T14 lane 原文，单源归属见本文件头 + ROADMAP §8 双行；N-series 为内核执行单源，T-series 为 TUI 专项单源附录。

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

# code888 TUI 备忘录（memo）专项 Plan（M-series · 2026-10-01 立项）

> 目标：在 TUI 中交付一个可持久化、可书写的备忘录模块。命名裁决：叫 **memo**，不用 inbox（`runtime.inbox` 已是 turn 输入队列，`src/code888.runtime.inbox.pas:1-8`；新模块叫 inbox 必混淆）。
> 单源归属：本文件附录 M-series 为执行单源，进度只认 `docs/plans/ROADMAP.md §8`（新起一行，不改旧正文）。N-series（内核）与 T-series（TUI 收口）已完成语义一律只增不改，本专项不重写旧节。
> 主模块恒为 **tui**（一次一个模块纪律；session 零改动、D19 布局不动、protocol 不扩类）。跨模块只允许薄装配（registry 登记 + bridge §4 同步 + 文档同步），禁业务逻辑外溢。
> 对照仓版本锚点以本次实测为准：codex（`codex-rs/tui/src/slash_command.rs:12-86`，无 memo）、opencode（`packages/opencode/src/session/todo.ts:1-72` + `packages/core/src/session/input.ts`，Todo 随会话、无跨会话 inbox）、grok-build（`crates/codegen/xai-grok-memory/src/v2.rs:133,170-234` 不可变 `observations/_inbox/` + `/memory` 模态，为主要借鉴）。实现不 `uses` 对照仓，不抄异语言公开 API。
> 不确定项一律标 `[未验证]`，不得当事实。

## M0. 基线事实（2026-10-01 实测，本专项证据底座）

- TUI 无 memo/inbox/notes/草稿持久化：`src/` 内 `memo|inbox|notes|draft` grep 命中 17 行，无一是备忘录；最接近的两处均为纯内存瞬态（Esc 单槽 stash `session.pas:278,781` 明示不落盘；`FRetryNote` 快照派生态 `session.pas:322,767,1048-1060`）。
- 唯一 TUI 持久是折叠态：codec `src/code888.tui.foldpersist.pas:175`（协议 `{"v":1,"folds":[]}` + 归一单源 `TuiFoldSetNormalize:88` + 容错 `TuiTryFoldIdsFromJson:125` + 帽 `kFoldMaxCount=512/kFoldMaxBytes=1MiB`）双桶（`sessions/<wsKey>/<sid>/ui.json` 会话桶经 `runtimeport.cells.pas:640-678` + `<home>/tree/<wsKey>/fold.json` 工作区桶经 `TreeFoldPersistPath:118`）。已知边界：崩溃窗口 + 双实例全量替换互覆盖（`docs/tui/TREE.md §3.1`）。
- 会话 D19 冻结：`$CODE888_HOME/sessions/<workspace-key>/<sid>/{meta.json,events.jsonl,…}`（`docs/session/CONTRACT.md §6`），显式拒绝 SQLite（家目录与外置索引均禁，索引只是 `index.json` 派生缓存 `§6.2.1/§6.3`）。
- 最接近的跨会话文本存储是 `tools.memory`（默认关）：`<base>/v1/chunks.json`（`src/code888.tools.memory.pas:30-31,283-367`，1000 chunks/500 字切段/2000 字 carry 帽），TUI 未接线。`todo` 只是事件内投影（`session.derive.pas:229-236`），无独立文件。`ScratchFile` 只是 journal 虚拟路径（`workflow.pas:642-654`），无文件写。
- 右栏 tabs 零实现（`docs/tui/RIGHT-TABS.md` 有 spec，`src/` 内 `RightTab|RightPanel` 零检出）；workbench 无归属单元（容器逻辑散 `session.frame/layout/view.panel/subviews` 四处）。窄口现行四口 `IRunPort/ISnapshotPort/IFoldPort/IWorkspacePort` + `ITreeFoldPort`（`src/code888.tui.port.pas:107-170`）；`runtimeport.pas:1696` 行数封顶 1800（T3 冻结，超限再拆）。
- ROADMAP 口径差：§0 仍标 `NEXT = M14 R3`，§8 末行已是 `2026-10-01 M14 R3 Phase 8 DONE（ce035ac）`——按 §8 已无 NEXT，开工前以 §8 为准并订正 §0。
- 原子写三件套现存：`WriteAtomic`（`session.core.pas:572-573` + `cells.pas:678,738`）+ fail-soft（坏文件→空集不崩）+ version 常量单源（`src/code888.version.pas:36-47`）。哈希面：`core.checksum.fnv64` 已登记（bridge §4，图片/投影指纹在用）；core 有无 BLAKE3 `[未验证]`，M0 审计。

## M1. 问题—根因—目标总表（全部有行级证据）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| G1 | memo 零起点：TUI 无备忘持久/书写入口（§M0） | 从未立项 | `/memo` 可写、可持久、可回看 | M1/M2/M3 |
| G2 | `runtime.inbox` 已占 inbox 名（`runtime.inbox.pas:1-8` admit→promote 待执行队列） | 命名先占 | 新模块恒叫 memo，inbox 词只出现在对照文档 | M0 裁决+M1 |
| G3 | RIGHT-TABS 有 spec 无实现（`RightTab` 零检出） | 未开工 | memo 一期不挂右栏，书面 defer | M3 |
| G4 | WORKBENCH 无归属单元（四处散落） | 设计先行归属未定 | memo 一期走 modal 壳 + slash，不新开 workbench 接缝 | M3 |
| G5 | foldpersist 双实例全量替换互覆盖 + 崩溃窗口（TREE §3.1） | 单文件全量替换语义 | memo 每条一文件，互覆盖窗口天然缩小；残余边界书面 | M2 |
| G6 | Esc stash 单槽瞬态 + RetryNote 派生态（`session.pas:278,322`） | 草稿语义从未设计持久 | stash 保持瞬态不动；memo 为独立持久，书面分工 | M1/M3 |
| G7 | `MermaidFoldKeys` 疑似漂移（focused-gate TC-D27-009 称经它持久，实现为 `FoldTree+ui.json`） | 文档与实现未对齐 `[未验证]` | M0 grep 核实；残留则注记，不扩大范围 | M0 |
| R1 | ROADMAP §0 vs §8 NEXT 口径不一致 | §0 文案未随 §8 滚动 | §0 订正 + §8 新起 memo 行 | M0 |
| R2 | 跨 tui+session 双写面踩“一次一个模块”红线 | 备忘天然跨视图与存储 | 主模块恒 tui；session 零改；D19 不动 | M0 定形 |
| B1 | 收件箱不可变 + 生成物可推导（grok `v2.rs:180-234,302-364`） | — | inbox 只进；整理只改索引/归档，不改写正文 | M1/M2 |
| B2 | 原子发布 + 配额（tempfile+fsync+noclobber，64KB 单条 `MAX_MANUAL_OBSERVATION_BYTES`） | — | WriteAtomic + 单条 64KB + 总量帽 version 单源 | M1/M2 |
| B3 | 删除内容哈希守卫（grok `memory_forget.rs:20-30` BLAKE3） | — | 删除需读-比-删（哈希经 core 面，M0 确认有无） | M2/M3 |
| B4 | flush 只存可复用知识禁瞬态（grok `flush.rs` 四节 + NO_REPLY） | — | memo 模板借四节形；自动沉淀一期 defer，只做手动 | M3 |
| B5 | flush 水位 + 周期去重（grok `should_flush`） | — | 自动落盘一期 defer，书面 | M3 |
| B6 | 暂存 0700 + symlink 拒绝 + 终态删（grok `goal_tracker.rs:220-267`） | — | 附件/草稿暂存同等处理；正文必 durable | M2 |
| B7 | 注册表 + PID 裁剪防多实例（grok active_sessions） | — | 双实例边界书面 + 单条文件降低冲突 | M2 |
| B8 | 认领制 + 单写者合并（codex memories README Phase1/2） | — | 整理为显式动作；后台合并 defer | M3 |
| J1 | 拒 codex 全自动代写默认（consolidation 无审批） | 用户主权数据 | 默认显式可预览可撤销；自动整理 opt-in 且 diff 预览（一期 defer） | M3 |
| J2 | 拒 opencode Todo 即备忘（`todo.ts` 绑 session_id，换会话即丢） | 会话绑定 | memo 按工作区桶跨会话恒定 + 全局桶；todo 保持随会话不混用 | M1 |
| J3 | 拒 grok legacy 日志直写记忆树（v2 已用台账纠正） | 形态落后 | 直接做 v2 形态：文件载体 + `index.json` 台账，不走弯路 | M1 |
| J4 | 拒存储技术直搬（git-baseline/Drizzle/rusqlite+FTS 均非 Pascal） | 语言底座不同 | IO/JSON 全走 `nextpas.core.*`；缺面走反哺，不回退 RTL | M1/M2 |
| J5 | 拒 goal-scratch 退出即删用于正文 | 语义错配 | 正文 durable；暂存语义只给附件 | M2 |
| O1 | 每条一文件超越 foldpersist 单文件全量替换 | — | 互覆盖窗口缩小，门测锁定 | M2 |
| O2 | 文件载体 + `index.json` 派生缓存延续 D19 禁 SQLite 领先 | — | opencode SQLite 形态不跟，台账损坏自愈 | M1/M2 |
| O3 | 复用既有口径（picker 6 行 + 50ms 防抖 + modal 几何单源） | — | 零第二套过滤/分组/预览/滚动实现 | M3 |

优先级（收益×风险）：M0 单源与基线 > M1 codec 纯面 > M2 窄口与落盘 > M3 装配与交互 > M4 回归与文档。

## M2. 实施顺序总览

```text
Wave 0  M0 单源与基线审计（只读+两行文档）—— 无前置，全后续前置
  → Wave 1  M1 memo codec 纯面（新单元 tui.memo + version 常量 + test_memo 纯面段）—— 前置 M0；零 IO
  → Wave 2  M2 存储窄口与落盘（IMemoPort + memostore bridge + test_memo 盘段）—— 前置 M1；session 零改
  → Wave 3  M3 TUI 装配（/memo slash + modal + memoctl + 搜索 + 删除确认）—— 前置 M2；右栏/workbench/自动沉淀书面 defer
  → Wave 4  M4 回归与文档收口（PTY + 快照 + bench + CONTRACT §31 + allowlist + ROADMAP §8）—— 前置 M3
```

排序理由：单源与命名先行防返工；codec 形状是端口与装配的输入；端口是装配的输入；回归收尾因每项需稳定门禁。
并发说明：M0 内 4 路只读审计已并发完成；M1→M4 为真依赖链（codec→端口→装配→回归），不强行并行，写任务窄并发（一次一刀）。

## M3. 任务明细（问题→整改任务→验收标准）

### M0 单源与基线审计（前置：无；主模块：docs 薄装配）

- 问题：G2/G7/R1/R2/R3 + 全后续输入冻结。
- 根因：ROADMAP §0 文案滞后；memo 无归属；core 哈希/fsnc 面未确认；疑似漂移未核实。
- 目标形态：单源归属书面（本文件 M-series + ROADMAP §8 新行）；§0 订正；命名 memo 冻结；core 面存在性消项；G7 核实结论。
- 整改方案（只读为主）：`grep -rn MermaidFoldKeys src docs` 核实 G7；确认 core `checksum.fnv64` 可用性与有无 BLAKE3/fsnc 面 `[未验证→落定]`；ROADMAP §0 订正两行 + §8 增 memo 立项行（只增行，不改旧正文）；registry `tui` 行与 bridge §4 的 `core.fs/core.json` 登记意向书面（改表在 M1 动 `uses` 前一步执行）。
- 涉及范围：`docs/plans/ROADMAP.md` 两处行级 + 本文件 M-series；不碰 src/tests。
- API/架构调整：无（意向登记非实现）。
- 实现顺序：Wave 0 首刀。
- 前置依赖：无。
- 测试与验证：`make docs-check` 绿；`grep -rn "MermaidFoldKeys" src | wc -l` 留痕；core 面结论一行落本节。
- 性能要求：无。
- 兼容性/迁移影响：零行为变更。
- 完成标准：命名 memo 冻结；§0/§8 一致；core 面消项；G7 有结论（残留/无残留二选一）。

### M1 memo codec 纯面（前置：M0；主模块：tui）

- 问题：G1/G6/J2/J3/O2（P1/P4 复用裁决见下）。
- 根因：无载体；Todo/memory 语义皆非备忘。
- 目标形态：新单元 `code888.tui.memo` 纯函数零 IO：`TMemoEntry{id,created_at,updated_at,text,pinned,archived,topic_hint,hash}` + `MemoEntryToJson/TryMemoEntryFromJson` + `MemoSetNormalize`（跳空/去重保首/上限截断，复用 foldpersist 归一形）+ `MemoPersistPath/MemoIndexPath`（`<home>/memo/<workspaceKey>/inbox/<id>.json` + `…/index.json`；空 home/key 回空串不落盘，复用 `TreeFoldPersistPath` 守门形）+ `MemoIdNew`（`m-YYYYMMDDTHHMMSS-<tick>`，复用 `NewSessionId` 形）+ 模板 `MemoTemplateFourSections`（借 grok flush 四节形：Decisions/Technical context/Debugging/Problems + 空 NO_REPLY 惯例）。
- 整改方案：只增新单元，不碰既有 tui 单元（立项时 101，落地后 104：+memo/memostore/memoctl；附带删 2 死常量 `kMemoVisRows/kMemoPreviewRows` + 2 死成员 `FEditTemplate/SetWorkRoot/Hint`——补刀收敛，见本节补刀记）；上限走 version 单源新增 `CODE888_TUI_MEMO_MAX_BYTES=65536`（锚 grok 64KB）+ `CODE888_TUI_MEMO_MAX_COUNT=1000`（锚 memory chunks）+ `CODE888_TUI_MEMO_VERSION=1`；分桶：工作区键桶跨会话恒定（借左树 fold.json 跨会话论证）+ `''` 全局桶（对齐 `ProjectResolution` 全局桶）；`tools.memory` 不接线（书面：memory 是 agent 自动管线默认关，memo 是用户主权显式数据默认开，主权不同）；protocol 不扩类（memo 独立桶不需要事件 kind，`LoadEventsSince` 预留不动）；JSON 存储 helper 不硬抽（各域语义不同，memo 只复用 WriteAtomic+fail-soft+归一三件套模式）；`port.pas` 不动（review 同形：`OpenReviewDiff` 亦由 loop 直调会话具体方法，无窄口；`TTuiEffectKind` 为内存序非持久化 ABI，新增插既有尾二值前——补刀订正原“末位”措辞）；`inbox` 子目录名为落盘布局段（CONTRACT §31 定义），G2“inbox 词只在对照文档”按布局段例外落定。
- 涉及范围：新 `src/code888.tui.memo.pas` + `src/code888.version.pas` 三常量 + `tests/tui/test_memo.lpr` 纯面段 + registry/bridge §4 登记行（动 `uses` 前）。
- API/架构调整：新增纯函数；既有签名零改；`check-modules.sh` tui 行同步。
- 实现顺序：Wave 1。
- 前置依赖：M0（命名 + core 面 + 登记意向）。
- 测试与验证：坏 JSON/根非对象/缺键/非字符串跳过/去重保首/上限截断/1MiB 级坏文件拒收门测（对齐 foldpersist 容错姿势）；`make test-tui` 绿。
- 性能要求：归一线性扫描（集小不引哈希，复用 foldpersist 注记）；2000 条目内存 filter bench 口径见 M4。
- 兼容性/迁移影响：新顶层 `memo/` 零旧数据迁移；todo/scratch/memory 行为零变（书面分工）。
- 完成标准：codec 门测绿；三常量 version 单源；`check-modules` 绿。

### M2 存储窄口与落盘（前置：M1；主模块：tui）

- 问题：G1/G5/B1/B2/B3/B6/B7/O1/O2/J4/J5。
- 根因：无落盘路径；单文件全量替换有互覆盖窗口。
- 目标形态：新窄口 `IMemoPort`（`port.pas` 只增：`MemoList/MemoTake/MemoSaveJson/MemoDelete/MemoArchive`，失败静默不崩，复用 `IFoldPort/ITreeFoldPort` 取回+写回形）+ 新 bridge 单元 `code888.tui.memostore`（IO 只在此：读经 `core.fs`、写经 `WriteAtomic` 原子发布、坏文件→空集 fail-soft、`index.json` 为派生缓存缺失/损坏即扫 inbox 重建复用 `session.index` 自愈形）；`runtimeport.pas` 零改（1696 行封顶，不碰）；删除走读-比-删（哈希经 M0 落定的 core 面 + 全文比对双保险，不自研哈希）。
- 整改方案：每条一文件（`inbox/<id>.json` 只增不改写正文；置顶/归档只改索引或改名归档区，不改写正文——B1 不可变语义）；`index.json` 只存 id/更新序/pin/archive 位（可删可重建）；双实例残余边界书面（单条文件级冲突窗口 << foldpersist 单文件全量替换，O1 超越锁定）；附件暂存 0700 + symlink 拒绝 + 用后删（B6；正文永不进暂存，J5）。
- 涉及范围：`src/code888.tui.port.pas` 只增 + 新 `src/code888.tui.memostore.pas` + `tests/tui/test_memo.lpr` 盘段（隔离 `CODE888_HOME` 双跑，真盘断言 `inbox/*.json` + 重建）。
- API/架构调整：只增窄口；既有四口零改；`IRuntimePort` 不动。
- 实现顺序：Wave 2。
- 前置依赖：M1（codec 形状）。
- 测试与验证：fake 端口纯测 + 真盘隔离双跑（写→读→坏文件自愈→删确认→重建）；`make test-tui` 绿 + `check-modules` 绿。
- 性能要求：小库整读整写 ms 级（memory/index 同量级先例）；大库 bench 列后继（`index.json` 单 JSON 整读整写，10 万行定位列后继，不改真源）。
- 兼容性/迁移影响：新目录零迁移；多实例语义只收紧不放宽（书面）。
- 完成标准：落盘门测绿；`index.json` 删后重建绿；删除无哈希/全文确认拒删绿。

### M3 TUI 装配与交互（前置：M2；主模块：tui）

- 问题：G1/G3/G4/B4/B5/B8/J1 + F1/F2 衔接（补全/搜索口径复用）。
- 根因：无入口；接缝不唯一处须避让。
- 目标形态：slash `/memo`（`slash.pas` 15→16，`TuiSlashCommands` 增一行 + `table/enum parity` 门测同步更新；内置保护同 T11）+ 新编排单元 `code888.tui.session.memoctl`（S45b-h 子域同形：组合不决策，判据调 memo 纯面 + memostore 端口）+ modal 复用（`modal.pas` 几何单源，不新造框架；Esc 恒关 D36）+ 列表/预览/新建/置顶/归档/删除（删除需哈希二次确认，B3）+ 搜索复用（内存 filter + 50ms 防抖 + 6 行可视，`complete`/`GlobalSearchVisible` 同口径，不复制第二套）+ 模板新建（M1 四节模板，空 NO_REPLY）。
- 整改方案：右栏 tabs 不接（G3 书面 defer：RIGHT-TABS 零实现，memo 不以不存在的页为前置）；workbench 不新开接缝（G4 书面 defer：容器归属未定前 memo 只走 modal）；自动沉淀/后台合并 defer（B5/B8/J1：turn 结束自动 flush 与整理合并一期零实现，显式动作先行）；键路一期只保 `/memo` + modal 内键（全局快捷键不抢 `Ctrl+F` 左树/`Ctrl+G` 搜索；若加键走 `keybinds` 登记，默认键位零变）。
- 涉及范围：`tui.{slash,modal}` 只增 + 新 `tui.session.memoctl.pas` + `test_memo` 装配段 + `test_slash` parity 更新。
- API/架构调整：新增 slash 枚举成员 + memoctl 查询过程；既有 15 命令行为不变，`/memo` 为第 16 内置（落地后 16，parity 钉住）。
- 实现顺序：Wave 3。
- 前置依赖：M2（端口）。
- 测试与验证：CRUD/置顶/归档/删除确认/搜索 filter/空态三态门测；`make test-tui docs-check` 绿。
- 性能要求：filter 防抖 50ms 保持；2000 条目正确性门测（耗时不断言防 flaky，复用 T5 注记）。
- 兼容性/迁移影响：新命令只增；默认键位零变；todo `/todo` 行为不变（书面分工：todo 随会话，memo 跨会话）。
- 完成标准：装配门测绿；parity 门测绿；defer 三项书面（右栏/workbench/自动沉淀）。

### M4 回归与文档收口（前置：M3；主模块：tui 测试/文档面）

- 问题：全专项落地确认 + D1/D2 类文档测试缺口。
- 根因：不适用（收尾刀）。
- 目标形态：PTY 场景 +24→27（新增 `memo-create-list`/`memo-corrupt-index`/`memo-over-cap`，经 `scripts/run-pty-scenes.sh` + `make check-tui-pty` 全绿；快照新增须作者确认 `--regen`，沿 U7 纪律）+ bench 口径（2000 条目 filter 正确性 + `index.json` 重建，`bench-check` 统一句，阈值见 `bench_tui` 现行）+ 文档（`docs/tui/CONTRACT.md` 只增 §31 冻结 memo 语义 + ARCHITECTURE + `tests/focused-gate.md` + allowlist 重登记 + RIGHT-TABS/WORKBENCH defer 注记行）+ ROADMAP §8 同步。
- 整改方案：测试面为主，src 零语义改；harness 若需登记新 yaml 则同步脚本（以实测为准）；空闲门禁保持（`CODE888_TUI_TICK_IDLE_MS=2000`）。
- 涉及范围：`tests/tui/pty/` + `benchmarks/tui` 口径 + docs；src 只许注释/文面同步。
- API/架构调整：无。
- 实现顺序：Wave 4 最后。
- 前置依赖：M3。
- 测试与验证：`make test-tui bench-check check-tui-pty docs-check check-modules` 全绿；快照两次连续运行确定性。
- 性能要求：bench 统一句；空闲 CPU 门禁不退化。
- 兼容性/迁移影响：只验证。
- 完成标准：5 步全绿 + §M5 矩阵无红 + 工作区可说明。

## M4. 依赖与风险登记

| 风险 | 影响任务 | 缓解 |
|------|----------|------|
| core 哈希/fsnc 面缺失 | M2 删除确认 | M0 先审计；缺则 fnv64+全文比对双保险，不自研哈希，不在仓内第二套实现 |
| slash 15→16 parity 漏更新 | M3 | `table/enum parity` 门测即红；M3 验收含 parity 绿 |
| runtimeport 封顶 1800 误碰 | M2 | 新 memostore 单元隔离，runtimeport 零改，guard 看守 |
| D19/session 误改 | M1/M2 | memo 顶层 `memo/` 独立桶；session 零改；改布局同步三处纪律不触发 |
| 右栏/workbench 接缝诱惑 | M3 | 一期书面 defer；modal+slash 先行，不以不存在的页为前置 |
| 双实例互覆盖 | M2 | 每条一文件缩小窗口；残余书面；`index.json` 可重建 |
| 文档多头回潮 | M0/M4 | 本文件 M-series + ROADMAP §8 双单源；余档不动 |

## M5. 覆盖矩阵（问题→任务→验收标准）

| 问题 | 任务 | 验收标准 |
|------|------|----------|
| G1 | M1/M2/M3 | `/memo` 写→关→开回看绿 |
| G2 | M0/M1 | 全仓新命名 memo；inbox 词只在对照文档 |
| G3/G4 | M3 | defer 书面 + modal/slash 先行绿 |
| G5/O1 | M2 | 每条一文件 + 重建门测绿 |
| G6 | M1/M3 | stash 瞬态不动书面 + memo 独立持久绿 |
| G7 | M0 | grep 结论落盘（二选一，无悬空） |
| R1 | M0 | §0/§8 一致 + docs-check 绿 |
| R2/R3 | M0 | 主模块 tui 冻结；session 零改 |
| B1–B8 | M1/M2/M3 | 每条有落点（见 M1–M3 文） |
| J1–J5 | M0–M3 | 每条拒绝书面 + 行为门测（默认显式/跨会话/文件台账/core 面/durable） |
| O2/O3 | M1–M4 | 禁 SQLite 台账自愈绿；复用口径零第二套实现 |
| P2/P3/P4/P5/P6/P7 | M0/M1 | 六项书面分工（不混用/不动/不接线/不扩类/不硬抽/不碰）+ 行为零变 |

## M6. 最终验收流程（与 M4 一致，此处为执行口令）

```sh
make check-modules && make docs-check
make test-tui
make bench-check
make check-tui-pty
git status --short && git worktree list
```

每步记录通过/失败/跳过数；任一步红即停并回写 §M5 对应行（格式：门测命令 + 通过数 + 日期）；全绿后同步 ROADMAP §8 与本文件状态，作者显式授权后提交（`feat(tui): …`）。

## 附录 E M-series 审查记录（3 轮 + 并发优化，落盘前已执行）

- 完整性审查：§M1 全行有 M 落点；G7/P4–P7/J 系/O 系逐行对 §M3/§M5；初稿遗 G7 无结论与 P5 无交代，已补 M0（G7 grep 结论 + LoadEventsSince 不动书面）；O1 初稿只在正文，已收敛为 M2 门测锁死。
- 一致性审查：M1 纯面零 IO vs M2 bridge IO 分离（foldpersist 同形，无冲突）；新 memostore 避开 runtimeport 1800 封顶；slash 15→16 与 parity 门测同步（M3 验收含）；version 新增常量非改值不触 pin（§5 改值纪律不触发）；memo 默认开 vs memory 默认关已书面主权区分；D19/session/protocol 三不动与 M1/M2 独立桶一致。过度设计项（自动沉淀/后台合并/右栏/workbench/全文 FTS/SQLite 台账）已压为书面 defer，不在本专项实现。
- 可执行性审查：每刀修改对象精确到文件名级；验证命令均为 Makefile/scripts 现存目标（`test-tui/bench-check/check-tui-pty/docs-check/check-modules` 实测存在；PTY 现状 24 yaml + 21 快照）；完成标准均为可断言谓词。harness 新 yaml 登记方式以实测为准（M4 文已留分支）。
- 并发优化：M0 内只读审计 4 路并发已执行；M1→M4 真依赖链全串行（codec→端口→装配→回归），写任务窄并发度 1；读操作（grep/读文件）默认并行。不为并行而并行。

## 附录 F M-memo 补刀审查记录（2026-10-01 独立最终审查，本次执行）

三路只读评审（Plan 落实/边界 API/回归性能各一 agent）+ 主线复核，共识结论与
本次落点（只列有证据项；无证据臆测一律不收）：

- 关键缺陷已修（门测钉住）：① 编辑/过滤退格按字节删，切断 CJK 留坏字节并可
  经 SaveJson 落盘污染条目 → `MemoEraseLastChar`（`UTF8TrimLastChar` 单源，
  与追加侧 `UTF8EncodeToStr` 按码点对称）+ `MemoPreview` 改
  `UTF8SafeTruncate`（合法边界收敛），门测 `utf8 erase preview` 锁定；
  ② 满 1000 cap 新存先写文件后被归一保首截断丢 id，回 True 用户见“已保存”
  但重开不可见 + 孤儿文件 → `MemoStoreSaveJson` 先判后写（新 id 且表满拒收，
  已在表 id 重存放行）+ memoctl 保存前配额提示，门测 `store full cap refuses`
  锁定；③ `Reload` 空 home/IO 全败早退残留 `FOrder/FSel` 越界 → 早退统一清序，
  重开清过滤串（与 Esc-清空语义对齐，列表恒回满），CONTRACT §31 同步。
- 边界/API 已收敛：① `TTuiEffectKind`“末位”措辞不实（后有 `efTreeFoldSave`/
  `efComposerClear`；枚举为内存序非持久化 ABI）→ 注释与 CONTRACT §31 改
  “插既有尾二值前”；② `check-modules.sh`/`tui-allowlist.md` 计数漂移
  （`core(12)`/`core-base(6)`/`61 单元` vs 实际 14/8）→ 同步；③ registry/bridge
  未登记 memo 新增 core 面（违反“动 uses 先登记”纪律）→ 两表补登记；
  ④ `slash.pas` 三处“15 内置”残留 → 16；⑤ `test-gap-matrix.md` 抄数
  （29/24）→ 指 ROADMAP 唯一源 + 补 M-memo 行；⑥ `focused-gate.md`
  TC-D27-009 `MermaidFoldKeys` 持久化旧文（实现仅内存，LAYOUT 称不持久）→
  改左树 fold.json 真形 + 新增 TC-D27-013 memo 行；⑦ ROADMAP §8/M13 行补 memo
  落地行（NEXT=M14 R3 不动，memo 为 tui 深化）；⑧ 死码收敛（`kMemoVisRows`/
  `kMemoPreviewRows`/`FEditTemplate`/`SetWorkRoot`/`Hint` 删；`VisibleRows` 自写
  循环保留——`MemoFilterIndices` 纯面仍为 codec 门测载体，不动）。
- 评审指出的非关键项（书面收敛，不改行为）：`IMemoPort` 缺席——Plan M2 原文要
  求 port 增窄口，实际 review 同形（`OpenReviewDiff` 亦 loop 直调会话具体方法，
  无窄口）且 memostore 经 store 门测直驱已覆盖，`port.pas` 不动落定（remediation
  M2 行同步）；`inbox` 子目录名——CONTRACT §31 定义布局段，G2 按布局段例外落定；
  归档沉底换行（on 后选中行位指向另一条）——门测如实锁定该语义；
  `bench_tui` 无 memo 项——memo 非热路径（关态零 IO/零分配既有证据），不进 bench。
- 全绿门（本次实测）：`test_memo` 29/0 + `test_app` 31/0 + `test_slash` 11/0 +
  `run-tui-shards.sh` 30/0（含 test_memo，脚本漏登记已补）+ `test_runner` 12/0 +
  `check-modules` rc=0（234 单元）+ `check-duplication` + `docs-check` +
  `gen-test-count --check` PASS + 快照门 run=24 全过；`run-session-shards.sh`
  FAIL 系权威门二进制缺失（`build/bin/test_session` 未构建）+ 脚本自身注明
  分片 INFO-only（权威=全量二进制），非 memo 回归。

## 附录 G M-memo 深度审查修复记录（2026-10-01，落地分支对象）

只读三单元 + 集成 diff + main 侧 FM 增量（`taFilePaneNext/Prev`、
`SetCompletionDirs` 三参、`RefreshChanges`、`FILE_PREVIEW/FLATTEN` 配额），
六项有证据修复（门测钉住，不改行为契约）：

- 单点 id 拒收：`MemoIsValidId` 补拒 `'.'`（与会话 `IsValidSessionId` 对齐；
  `'.json'` 隐患虽被 `<=5` 长度守卫兜住，判据仍收紧），门测补 `.`/`..` 断言。
- 超帽重建漂移：`StoreScanIds` 扫描侧截断会使保留集随 `readdir` 顺序漂移 →
  全量扫描、排序后截断保首（确定性字典序前 1000），门测
  `store rebuild deterministic`（1002 文件 → 头 `m-0000` 尾 `m-0999`）锁定。
- 野指针借用：`TMemoCtl` 构造借 `@FState` 从未解引用 → 删 `FState` 字段与
  `AState` 形参（`Create(const ATheme)`），会话侧调用点同步；装配注释同步。
- 切桶残留：`SetSessionHome`/`SetMemoHome` 只换值不重载，开着切桶展示旧桶 →
  `SetMemoHome` 开态当场 `Reload`，门测 `session memo home switch` 锁定。
- 空态行丢失：过滤零命中时空态行被过滤行挤掉（行数恒 1，空态不可见）→
  空集恒补空态行；选中滚动顶部按显示选中行算（与高亮同值），门测 render 段
  补零命中渲染断言（CJK 宽格逐格 insert，行内按单字命中）。
- 注释漂移：`text.utf8` uses 注记、`SetWorkspaceKey` 注入注记同步。
- main 侧 FM 增量零冲突：`taFilePaneNext/Prev` 纯 reducer 空分支、
  `SetCompletionDirs` 三参（调用点同文件）、`RefreshChanges` 新方法、
  `FILE_*` 常量、`filepane` 新 feature 域单元，均不碰 memo 符号；
  `check-modules` 233→234 系 FM 所致，memo 零新增。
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

# session 彻底收尾整改 Plan（现行单源 · 2026-10-01 实测版）

> 目标：彻底完成 session 部分，达到最佳形态：模块化、性能、高级感、复用度、稳定性、完整性。
> 范围恒为 registry `session` 一行：`src/code888.session*.pas` 11 文件 + `tests/session/test_session.lpr`
> + `docs/session/` 四件套 + 薄装配消费点（runtime/server/tui/cli/workspace.restore 只读或绑定元数据）。
> 前任 `docs/remediation.md` 内核 N-series + TUI T-series 历史以 `git log -- docs/remediation.md` 为准，
> 本文件自 2026-10-01 起为 session 收口唯一执行单源，进度以 `docs/plans/ROADMAP.md` M2 行增补为准。
> 纪律：一次主攻 session；先 CONTRACT 再实现再 `make test-session` 绿；core 反哺先 `git worktree add`
> 新 worktree，对方 main 干净才合，最后清理；测试只认 `nextpas.core.test`，基准只认 `nextpas.core.bench`；
> 关键设计写借鉴/拒绝/理由，实现不 `uses` 对照仓；`uses` 只允许 `nextpas.core.*` + `code888.protocol*`
> + `code888.session.*` + `code888.version` + `nextpas.core.git.*`（project/migration 已登记）。
> 不确定项一律标 `[未验证]`，不得当事实。

## 0. 基线事实（2026-10-01 实测，证据底座）

- 源码 11 文件合计 6588 行（`wc -l` 实测）：门面 `session.pas 359` / `pure 251` / `phase 117`
  / `index 397` / `presence 292` / `cursor 76` / `project 353` / `core 2432`
  / `checkpoint 1017` / `migration 677` / `export 617`。
  旧 remediation 写 `session.core 2548` 为历史快照，现 2432，以本次实测为准。
- 公开面：`TSession=class`（`core.pas:111`）、`TSessionMeta/MetaArray/Snapshot`（`core.pas:70-109`）、
  纯叶 `pure`（Life/Ack/Budget/Summary/`kMetaLastUserBytes=288`）、相位冻结 `phase`（10 值）、
  `index`（`index.json v1` + FTS/TwoPass 纯切片）、`presence`（`presence.json v1`）、`cursor`（1 函数）、
  `project`（K90/K91/K95）、`checkpoint`（`checkpoints/` + JSON 索引）、`migration`（K92/B27/K98-K101）、
  `export`（8MB 帽 + 三态门 link 恒拒）。门面 `session.pas:78-130` 全 inline 转发，自有逻辑仅
  `TrySessionFindBrief/SessionFindBrief`（`session.pas:316-358` 经 `index.SessionIndexFind`）。
- 锁：唯一有锁 `TSession.FMu（Recursive）+FFlushMu（Mutex）`（`core.pas:147,151,460-461`）；
  `FlushPendingOutside` steal（FMu 短临界）→ IO（只持 FFlushMu，永不嵌套）→ 游标推进（FMu 短临界）；
  `DisablePersist` 锁序 `FFlushMu→FMu` 唯一。其余 10 文件零锁。
  内存窗 `SessionMemCap=2000/SessionMsgCap=2000/SessionTrimSlack=256`（`core.pas:296-302`），
  全量 `FEventTotal` 恒增不随窗缩水，`SnapshotMetaLocked` 取全量。
- 刷盘：`events.jsonl` 追加 + 按 `EventSyncBatch` 攒批 Sync 为唯一耐久点；`meta.json`/fork 拷贝经
  `WriteAtomic`；`index.json` 经 `WriteFileText`（非原子）；`presence.json` 经 `WriteAtomic`；
  `checkpoint meta/index` 经 `WriteFileText`（非原子）。历史行永不就地改写。
- 测试：`tests/session/test_session.lpr 4810 行`，`procedure Test*` 123 个，`T.Test(` 注册 123 个，
  覆盖 core 约 57 + checkpoint 20 + export 8 + migration 8 + project 6 + index 5 + presence 4
  + phase 4 + pure 7+2 复用 + cursor 1。`Makefile:106-110 test-session` 全量二进制为权威门，
  `scripts/run-session-shards.sh` 仅 `|| true` INFO 复核（头注写 122 用例，与实际 123 差 1）。
- 消费：runtime 为唯一消息轨写侧（turn/steer/compact 经 `RecordMessage/AppendEvent`，source='runtime'）；
  server/tui/cli/workspace.restore 零直写消息轨（TUI/CLI/server 的 `RecordExecContext/RecordProvider`
  为绑定元数据装配；export 直接读 `events.jsonl` 只读；restore 只读 `Root/BoundWorktreeId`）。
- 工作区基线：本 worktree `git status --porcelain` 为空（干净）；HEAD `e8e6efd`；
  ROADMAP M2 session 为 DONE（D19 旗舰），本 Plan 为彻底收尾抛光，不重开新架构。
- 架构根本判断：五平面 + 依赖朝内 + core-only + `events.jsonl` 单一 Event 真源，与三仓择优一致，
  无根本性路线错误，无需替换架构。本 Plan 在现路线内硬化。
- 对照仓版本锚点：`~/projects/codex`（`codex-rs/rollout` + `thread-store`）、`~/projects/opencode`
  （`packages/core/src/session*` + `database`）、`~/projects/grok-build`
  （`xai-grok-shell/src/session/*` + `xai-grok-session-search`），以本次实测文件路径为准。

## 1. 问题—根因—目标—任务总表（全部有行级证据，无猜测）

| ID | 问题（位置证据） | 根因 | 目标形态 | 任务 |
|----|------------------|------|----------|------|
| S1 | `core.pas 2432` 上帝类：WAL/窗/meta/fork/list/budget/绑定全在一类（`core.pas:111-241`） | 切片逐刀追加，core 内聚但文件组织落后 | core 只留轨 + 锁 + WAL + Load/List 主干；装配下沉已拆叶 | W3 |
| S2 | 层环：`index` iface 用门面 `session`（`index.pas:25-28`），门面 impl 用 `index`（`session.pas:134-136`） | 经门面取 `ListSessions/TryPeek/MetaToJSON` 图省事 | 低层不依赖高层：index 只用 `session.core` | W2 |
| S3 | 23 `EK_*` 许可双源：`pure.IsForkAdmittedKind:223-243` 与 `phase.Classify:82-113` 同覆盖全集 | 两处各称全覆盖，新增 kind 须同改两处 | 相位映射为单源，fork 许可为其谓词 | W2 |
| S4 | 纯规则三层手写转发：`pure→core:304-359` + `→facade:139-260` 每规则碰三文件 | 单源后转发未自动化 | 转发零手写或书面冻结三文件同改清单 | W3 |
| S5 | 版本化 `{version,entries[]}` 包络三源：`index:97-163` / `presence:66-161` / `checkpoint:188-297` | 各自 builder 写 version+数组、坏档 false | 包络编解码 helper 单源 | W3 |
| S6 | `Drop` 三胞胎：`index:238-253` 与 `presence:268-285` 逐行同构 + checkpoint 删除同形 | 空 path/不存在/DeleteFile 样板复制 | `DropFileIfExists` 单源 | W3 |
| S7 | 行切分三源：`export.SplitExportLines:443-468` / `migration:400-419` / 读侧 `ReadFileLines+Trim` | `#10` 切 + 去 `#13` 各写一次 | `SplitLines` 单源（core.text 或 session 内聚） | W3 |
| S8 | gitfile 身份双写：正源 `project:55-135,138-228`，`migration.Capture:139-189` 内联复刻 | 注释明写同源守卫但分支骨架复制 | `Capture` 收口为 `project.ResolveScopeRepoRoot` 一函数 | W3 |
| S9 | 动态数组 `Cap×2` 追加样板：`project:249-344` / `migration:94-443` | `if Cap=0 then 8 else Cap*2; SetLength` 复制 | 通用 Append helper 或 builder 单源 | W3 |
| S10 | `BarrierNeedsSync` 双源：`pure:200-208` 三参 vs `presence:288-290` 同名两参 | 少一维但同名易误用 | presence 别名 pure（`Pending>0, MetaDirty:=False`），不另起同名 | W2 |
| S11 | 隐式 `System` 内建仍在用：`System.Length` 约 30 处（migration/project/core）、`Pos/LowerCase/Copy/Delete/Chr/Ord/IntToStr` | 显式 `uses` 合规，内建面未裁决 | core facade 有则委托，无则书面豁免 + guard 锁定 | W2 |
| S12 | presence 谎称锁保护：头注锁保护内存注册，实无 mutex（`presence:162-251` read-modify-write） | 注释超前实现 | 注释改诚实 + `Touch` lost-update 门测锁定；真锁后移 | W1 |
| S13 | 耐久不一致：index/checkpoint `WriteFileText` 非原子；events 有 Sync 攒批但无父目录 fsync、无 torn-tail 愈合、无 NotCommitted/Committed 二分 | 每次只修主路径，索引/检查点落下 | 派生缓存全 `WriteAtomic`；torn-tail 愈合 + 错误二分文档化；父目录 fsync 走 core 桥或书面 defer | W1 |
| S14 | 窗语义易误用：`EventCount` 为窗内，`FEventTotal` 为全量；`DiskHasMoreEvents` 须传全量（CONTRACT 已警告） | 双口径并存，调用方须知 | 窗/全量命名冻结 + 调用方审计 + export 经 WAL 回放保持无损 | W1 |
| S15 | 增量重放缺席：`LoadEventsSince/ApplyEventsSince` 仅 CONTRACT 预留，实现零引用；server 跨连接 reload 靠 `CountEventLinesOnDisk` 全量判定 | 预留不排期，server 侧重造风险 | 本轮只冻结接口形状 + 全量判定保留；真增量追尾后移并书面化 | W4 |
| S16 | FTS 为 ASCII 回退（`index:280-310` 小写 + 非 alnum 切 +  len<2 丢）+ BM25-lite 无 ln（`index` 纯启发）+ 索引整读整写（500 会话实测与直扫同量级）+ 阈 `kFtsIndexUseThreshold=100` 仅选路建议 | core 无分词 facade，索引为正确性件 | 契约冻结（小写/alnum/最小长度）+ `content_hash` 去重 + 损坏自愈保留；真分页/mmap 后移；core 出分词 facade 后替换实现 | W4 |
| S17 | 两遍压缩纯切片与执行双源：`index.TwoPassSelect/Assemble`（KeepLast=12）vs `runtime.compact` + `core.Compact/Fold` | 先选后装纯化，但执行语义在别处 | 本轮冻结同口径（12），不改执行语义；prompt 模板（固定结构 + 合并旧总结 + 工具截断）后移 | W4 |
| S18 | 导出 8MB 帽 fail-closed + `link` 恒拒有理由（`export:531-535,489-495`） | 本地优先诚实拒绝云 relay | 本地单文件 `ExportDoc v1` 冻结；远端分享恒拒保持 | W4 |
| S19 | TUI 小重复：`MessageCount>0` 在 `cells.pas:522` 与 `sessiontree.pas:463` 各写一次 | 装配层谓词复制 | 一处纯函数单源 | W2 |
| S20 | search 第二装配：`nodemodal.GlobalSearchFetchIds:552-565` 直调 `SessionIndexFind` + 自做 `SessionIndexList` + `FtsShouldUseIndex` 分支，绕门面 `TrySessionFindBrief` | 全量表 + 分支在 TUI 重做 | TUI 经门面三字段投影；`index` 保留全量表单源 | W2 |
| D1 | 文档漂移：`ARCH:42` + `README:114` 仍 `type Session = record`，实现为 class | 早期笔误只修了 CONTRACT | 两处改 class，与 `core.pas:111` 对齐 | W0 |
| D2 | 导航 API 过时：README §3.1 + ARCH §5.1 `Create/GetState/AppendMessage`，实现为 `TSession.Create(AId,ARoot)/SnapshotOf/RecordMessage/AppendEvent/GetEvent` | D19 后主路径改名，导航未跟 | 导航改现名，旧名括号注明历史别名 | W0 |
| D3 | CONTRACT §6.3 自由过程形状 vs 方法：`AppendEvent/RecordMessage/SaveMeta/SnapshotOf` 实际为 `TSession` 方法（`core:205-242`） | 名实可对应但归属漂移 | 改方法归属写法，自由函数只留 Load/List/Fork 等 | W0 |
| D4 | `focused-gate.md` 40 用例停在 Phase 0：约 25 语义落地（改名超额），约 15 字面未落地（编译字段/空队列/Compacting/物理树/FIFO/依赖图），D19 后 Load/List/Fork/Move/checkpoint/export/index/presence/phase 无 TC 编号 | 门测随刀追加无矩阵规划 | focused-gate 重写为 9 子域矩阵，旧 40 映射到新编号 | W6 |
| D5 | `run-session-shards.sh:1` 头注 122 vs 实际 123 | 人工数字 | 改 123，与 `grep T.Test` 一致 | W0 |
| D6 | 单文件 123 用例 + shard `|| true` INFO 复核：权威门为全量二进制，分片残留 INFO 跳过 | 多进程复跑目录碰撞（头注已诚实） | 单入口保留 + 分片过滤器文档化；真分片文件后移 | W6 |
| D7 | `Makefile test-session` 单二进制聚合（N6 分片文件未落地） | 同 D6 | 本轮不拆文件，保持单入口 | W6 |
| D8 | HeapTrc 门：`TestS1HeapStress` 已存在但未确认进 `test-full` 硬门 | 稳定性证据散 | 本轮确认接线或书面 defer | W6 |
| C1 | 好消息：无绕过 runtime 直写消息轨（server/tui/cli/workspace 零 `RecordMessage/AppendMessage/DropRolledBack`） | — | guard 锁定，零改动 | W2 |
| T1 | 耐久学 grok：双档 + 错误二分 + `temp+rename+file fsync+parent fsync` + torn-tail 愈合 + `SummaryPatch` 意图式 | 三仓最强 | 本轮落地原子发布 + 愈合 + 二分；父目录 fsync 走 core 桥 | W1 |
| T2 | 存储学 codex：不可变 rollout + 指针 CAS + 指针式 fork（`history_base` + lineage 防环）+ 冷热 `.zst` | 大会话零拷贝分支 | 本轮只加 lineage meta（parent 键已有）+ 白名单冻结；真指针 fork/冷压缩后移 | W5 |
| T3 | 索引学 grok：独立 FTS crate + `SessionSource` 解耦 + 自愈 + bootstrap 租约 + `content_hash` 去重 | 唯一生产级索引 | 本轮只加 `content_hash` 去重（若无大改）；租约/独立 crate 后移 | W4 |
| T4 | 接口学 opencode：revert 三段 stage/clear/commit + anchor 游标 `(time,id)` + 事件源读模型 | 语义最清晰 | 本轮只文档化三段映射（pre-rollback 已有）；真 preview/commit 后移 | W5 |
| T5 | 拒绝项：opencode `synchronous=NORMAL`/仅 title LIKE/无本地 fork/分享绑远端；codex 纯 flush/日期分桶/双历史模式；grok unified 多 lane/facet 全量/prefire 双遍 | — | 全部拒绝，书面冻结 | W4/W5 |

三仓借鉴/拒绝一句话：存储学 codex（不可变 + 指针 + 指针 fork + 冷热分离方向），耐久与索引学 grok
（双档 fsync + 原子发布 + 独立 FTS 方向），接口语义学 opencode（三段 revert + anchor 游标方向）；
三家的弱耐久、无索引、日期分桶、双轨历史、多 lane 全量、prefire 双遍一律不学。

优先级（收益×风险排序）：W0 文档地基 > W1 正确性（fail-closed 与耐久先行）> W2 分层收敛 >
W3 去重抽取 > W4 前向演进（只冻结不重写）> W5 fork/revert 小步 > W6 门测收口 > W7 总验收。

## 2. 实施顺序总览（依赖、风险、收益排序）

```text
Wave 0  W0 文档单源（D1/D2/D3/D5）—— 无前置，低风险，全后续措辞前置
  → Wave 1  W1 正确性硬化（S12/S13/S14 + T1 子集）—— 前置 W0；崩溃安全先行
  → Wave 2  W2 分层收敛（S2/S3/S10/S11/S19/S20 + C1 守卫）—— 前置 W1；调用面冻结后才搬家
  → Wave 3  W3 去重抽取（S1/S4/S5/S6/S7/S8/S9）—— 前置 W2；先定方向再动代码
  → Wave 4  W4 前向冻结（S15/S16/S17/S18 + T3/T5 拒绝面）—— 前置 W2；只冻结不重写执行语义
  → Wave 5  W5 fork/revert 小步（T2/T4 子集）—— 前置 W4；演进最小增量
  → Wave 6  W6 门测收口（D4/D6/D7/D8）—— 前置 W0-W5；门测最后锁定新行为
  → Wave 7  W7 总验收 —— 前置 W6
```

排序理由：措辞先行防返工；崩溃与原子性先行因不可逆；分层先于抽取因搬家污染 diff；
语义冻结先于门测因门是行为输入；演进最小增量因 fork/revert 动真源语义风险最高；门测收尾锁定。

## 3. 分波任务（问题→整改任务→验收标准）

### W0 文档单源（D1/D2/D3/D5）

- 范围：`docs/session/CONTRACT.md`、`ARCHITECTURE.md`、`README.md`、
  `scripts/run-session-shards.sh:1`。零实现改动。
- API/架构调整：无。只改文字。
- 任务：
  - W0-1 D1：`ARCH:42` + `README:114` `record` 改 `class`，与 `core.pas:111` 对齐。
  - W0-2 D2：README §3.1 + ARCH §5.1 改现名
    `TSession.Create(AId,ARoot)/SnapshotOf/RecordMessage/AppendEvent/GetEvent`，旧名括号注历史别名。
  - W0-3 D3：CONTRACT §6.3 改方法归属写法（`TSession.AppendEvent/RecordMessage/SaveMeta/SnapshotOf`），
    自由函数只留 Load/List/Fork 等（`core:253-280` + 门面 `:84-99`）。
  - W0-4 D5：shard 头注 122 改 123。
- 测试与验证：`grep -rn "type Session = record" docs/session/` 零命中；
  `grep -rn "GetState()/AppendMessage" docs/session/` 只剩历史别名括号；
  `grep -c "T.Test(" tests/session/test_session.lpr` = 123 与头注一致。
- 性能：无。
- 兼容/迁移：无（文档面）。
- 完成标准：W0-1—W0-4 全绿，`docs-check` 通过。

### W1 正确性硬化（S12/S13/S14 + T1 子集）

- 范围：`src/code888.session.presence.pas`、`index.pas`、`checkpoint.pas`、`core.pas`
 （读侧 torn-tail + 错误二分注释 + `DiskHasMoreEvents` 调用审计）。
- API/架构调整：无签名变化。行为收紧：派生缓存全原子写；presence 注释诚实化。
- 任务：
  - W1-1 S13a：`index.IndexWrite:97-120` + `checkpoint.WriteCheckpointMeta:411/IndexPath:455`
    改 `WriteAtomic`（与 presence:155-156 同形）。快照拷贝 `CopyFile` 保留，写后校验存在。
  - W1-2 S13b/T1：读侧 torn-tail 愈合文档化 + 实现（尾行无 `\n` 则补分隔或丢尾行，锚 grok），
    `events.jsonl` 追加失败错误二分（`NotCommitted` 可重试 / `Committed` 已落盘不重放），
    落盘注释与 `FlushPendingOutside:591-840` 对齐。
  - W1-3 S12：presence 头注改诚实（无进程内锁，`Touch` read-modify-write 可 lost-update），
    加并发 `Touch` 门测锁定行为（期望：后写胜出不崩，数量帽 `kPresenceMaxEntries=4096` 生效）。
  - W1-4 S14：窗/全量调用审计：`DiskHasMoreEvents` 全调用点传全量口径（meta/`FEventTotal`/WAL 行数），
    禁传 `EventCount` 窗口值；export WAL 回放无损断言保留。
  - W1-5 T1：父目录 fsync 决策：有 core 门面则用，无则书面 defer（`docs/session/CONTRACT.md §6.3`
    登记，不在仓内第二套 fsync）。
- 测试与验证：`make test-session` 全量 123+新增（原子崩溃用例 + presence 并发用例 + torn-tail 用例）绿；
  `grep -rn "WriteFileText" src/code888.session.index.pas src/code888.session.checkpoint.pas` 零命中（写侧）。
- 性能要求：原子写不增加 `AppendEvent` 热路径 Sync 次数（`EventSyncBatch` 口径不变）；
  500 会话 `ListSessions` 墙钟不劣于基线 10%（`timing-baseline.txt` 口径复测）。
- 兼容/迁移：`index.json v1`/`presence.json v1`/`checkpoints.json` 同形，旧档可删可重建；
  `events.jsonl` 永不改写。
- 完成标准：W1-1—W1-5 全绿，崩溃不断半写（meta/index/checkpoint 原子），torn-tail 自愈有门测。

### W2 分层收敛（S2/S3/S10/S11/S19/S20 + C1 守卫）

- 范围：`session.index.pas`、`session.pas`、`pure.pas`、`phase.pas`、`presence.pas`、
  `tui.session.nodemodal.pas`、`tui.runtimeport.cells.pas`、`tui.sessiontree.pas`、
  `scripts/check-modules.sh`（guard 增补）。
- API/架构调整：
  - `index` 不再 `uses session` 门面，改 `uses session.core`（与 cursor/project/checkpoint/export 同形）。
  - `IsForkAdmittedKind := ClassifySessionEventPhase <> sphUnknown`（或反向单源，选一处，另一处 inline 别名）。
  - `PresenceBarrierNeedsSync` 改为 pure 别名（`HasPending:=Pending>0, MetaDirty:=False`）。
  - TUI search 唯一入口为门面 `TrySessionFindBrief`（三字段投影）；`SessionIndexFind/SessionIndexList`
    仍为 `index` 单源，TUI 不直调。
- 任务：
  - W2-1 S2：index iface 换 `session.core`，门面注释更新（低层不依赖高层）。
  - W2-2 S3：EK 许可单源化 + 门测定住 23 kind 全覆盖，未知 kind 显式 `unknown`/False。
  - W2-3 S10：presence 屏障别名化，删同名双源。
  - W2-4 S11：隐式 `System` 裁决：有 `core.text.*` facade 则委托，无则 `check-modules.sh` 豁免清单书面化
    （`System.Length/Pos/LowerCase/Copy` 为 FPC 内建惯例，不算旁路；`Classes/SysUtils` 仍零容忍）。
  - W2-5 S19/S20：`MessageCount>0` 抽一处纯函数；nodemodal 经门面三字段投影，删第二装配分支。
  - W2-6 C1：guard 锁定无直写：`grep -rn "\.RecordMessage|\.AppendMessage|\.DropRolledBack" src`
    只允许定义 + runtime 写侧 + checkpoint 内部；server/tui/cli 新增直写即红。
- 测试与验证：`make test-session` + `make test-runtime` + `make test-tui` 绿；
  `sh scripts/check-modules.sh` exit 0（含新增 guard）。
- 性能：无（分层零行为变化）。
- 兼容/迁移：签名恒同（别名 inline），调用方零改。
- 完成标准：环消除（`index` iface 无 `session`），双源合一，TUI 单入口，guard 红线生效。

### W3 去重抽取（S1/S4/S5/S6/S7/S8/S9）

- 范围：`session.core.pas`、`pure.pas`、`session.pas`、`index.pas`、`presence.pas`、
  `checkpoint.pas`、`migration.pas`、`export.pas`、`project.pas`。一次一文件，串行。
- API/架构调整：只做同语义抽取，不改行为。`core 2432` 沿既有 seams 续拆，不新开大重构。
- 任务：
  - W3-1 S1/S4：core 瘦身第一刀：纯规则转发改别名/`include` 或书面冻结三文件同改清单（二选一，改前写死一种）。
    落定（W3 执行）：`include` 方案否决——FPC `{$I}` 文本包含破坏单元边界与行号定位，
    且门面常量/类型别名已有 B113 薄转发决议。采用书面冻结：pure 为唯一实现源，
    core 与门面为 inline 薄转发（零调用开销，B113），新增纯规则必须同改三处
    （pure 实现 + core 转发 + 门面透传），`check-duplication.sh` 不对此告警。
    core 行数目标改为装配下沉续拆（已拆叶：pure/phase/index/presence/cursor/project/
    checkpoint/migration/export），不做 include 式合并。
  - W3-2 S5：版本化包络 helper（写/验/读三件套）单源，index/presence/checkpoint 同调。
    落定（W3 执行）：回调式收口否决——FPC 无匿名函数，三处 entries 载荷形状各异
    （meta 数组/raw、presence 三字段对象、checkpoint 全对象），方法指针重排在现有
    体量下风险大于收益。采用语义冻结：三处保持独立实现，但原子发布统一
    `WriteAtomic`（W1 已落地），坏档语义统一 `False` + 读侧重建（index 重建/
    presence 空注册/checkpoint 重建）；`index.pas` 注释登记该评审结论。
  - W3-3 S6：`DropFileIfExists` 单源（core.fs 有则用，无则 session 内聚小函数 + 反哺候选登记）。
  - W3-4 S7：`SplitLines` 单源（`#10` 切 + 去 `#13`），export/migration/读侧同调。
  - W3-5 S8：migration `Capture:139-189` 收口为 `project.ResolveScopeRepoRoot` 一函数。
  - W3-6 S9：`Cap×2` 追加 helper 单源。
- 测试与验证：每刀前后 `make test-session` 全量绿（零修改全绿前置）；`check-duplication.sh` 增补
  `lsp` 外的 session 包络/Drop/切行覆盖或书面缺口。
- 性能：抽取零额外拷贝（`Move`/引用移动保持）。
- 兼容/迁移：文件格式不变；函数签名不变。
- 完成标准：6 刀每刀独立可回滚，`core` 行数下降且门测零回归。

### W4 前向冻结（S15/S16/S17/S18 + T3/T5 拒绝面）

- 范围：`session.cursor.pas`、`index.pas`、CONTRACT §6.3/§6.5、`runtime.compact` 口径注释、
  `export.pas`。只冻结不重写执行语义。
- API/架构调整：无执行语义变化。接口形状预留保持。
- 任务：
  - W4-1 S15：`LoadEventsSince/ApplyEventsSince` 保持预留不排期；server 跨连接 reload 判定
    保持 `CountEventLinesOnDisk` 全量口径；CONTRACT 登记避免 server 重造。
  - W4-2 S16/T3：FTS 契约冻结（小写/alnum/最小长度 2、`kFtsRecallMax=50`、`kFtsIndexUseThreshold=100`
    选路建议）；`content_hash` 去重若小改则加，大改则后移；真分页/mmap/增量 diff 后移并书面化；
    core 出分词 facade 后替换实现（CONTRACT 登记）。
  - W4-3 S17：两遍压缩同口径冻结（KeepLast=12 与 `runtime.compact` 一致）；prompt 模板
    （固定结构 + 合并旧总结 + 工具截断）后移。
  - W4-4 S18：`ExportDoc v1` + 8MB 帽 + link 恒拒冻结；本地 JSONL 信封方向书面化（学 grok 双轨信封，
    不跟远端化）。
  - W4-5 拒绝面：opencode `synchronous=NORMAL`/title LIKE/远端分享、codex 日期分桶/双历史、
    grok 多 lane/prefire 双遍，CONTRACT 短表登记拒绝理由。
- 测试与验证：`make test-session` FTS/TwoPass/导出/share 三态门测全绿；`FtsShouldUseIndex` 阈值门测保留。
- 性能：索引仍为正确性件，不承诺超越直扫；`benchmarks/session/bench_session_index.lpr` 本轮不建
  （建空 bench 即测试剧场，CONTRACT 已登记）。
- 兼容/迁移：索引为派生缓存，可删可重建；真源不动。
- 完成标准：冻结语义有门测钉住，后移项有书面去向。

### W5 fork/revert 小步（T2/T4 子集）

- 范围：`session.core.pas`（ForkSession 路径不动）、`checkpoint.pas`、CONTRACT §6.5。
- API/架构调整：不改复制路径。只加 lineage meta + 白名单谓词调用前断言。
- 任务：
  - W5-1 T2：fork 保持物理复制（O(n)，跨 root 简单），meta `parent_session_id` 溯源保留；
    真指针 fork（`history_base` + lineage 防环）+ 冷 `.zst` 压缩只出设计页，后移。
  - W5-2 T4：revert 保持 `RollbackTurns/RollbackTo` + pre-rollback 点；opencode 三段
    stage/clear/commit 只文档化映射，真 preview/commit 后移。
  - W5-3 白名单：`IsForkAdmittedKind` 23 kind 谓词作为 fork 调用前断言（复制逻辑不动）。
- 测试与验证：fork/rollback 现有门测全绿；新增 lineage 断言用例。
- 性能：fork 仍 O(n) 复制，大会话场景文档化后移指针优化。
- 兼容/迁移：fork 事件保留原 id/ts 可审计；`parent_session_id` 缺键即非 fork。
- 完成标准：小步可回滚，设计页明确后移边界。

### W6 门测收口（D4/D6/D7/D8）

- 范围：`docs/session/tests/focused-gate.md`、`tests/session/test_session.lpr`（只加用例不拆文件）、
  `scripts/run-session-shards.sh`、`Makefile test-session` 段。
- API/架构调整：无。
- 任务：
  - W6-1 D4：focused-gate 重写为 9 子域矩阵
   （core/checkpoint/export/migration/project/index/presence/phase+pure/cursor），旧 40 映射到新编号，
    D19 后 Load/List/Fork/Move/checkpoint/export/index/presence/phase 补 TC 编号。
  - W6-2 D6/D7：单入口保留（不拆文件），分片过滤器文档化；shard 头注与注册数一致（123）。
  - W6-3 D8：`TestS1HeapStress` 接线确认（`CODE888_SESS_STRESS_N` 可调、上限钳 100000、`-gh` 零泄漏），
    进 `test-full` 或书面 defer。
- 测试与验证：`make test-session` 123+新增全绿；`docs-check` 绿；`check-modules` 绿。
- 性能：压力门默认 `1000×4` 线程终态计数精确 + meta 可解析。
- 兼容/迁移：无。
- 完成标准：新矩阵每条可指名到子域，任一红指名到文件。

### W7 总验收（见 §5）

## 4. 前置依赖图

```text
W0 → W1 → W2 → W3 → W4 → W5 → W6 → W7
         ↘ W4 可与 W3 尾部并行（冻结面 vs 抽取面，文件不重叠：cursor/index 注释 vs core/migration 实现）
W6 需 W0-W5 全部落盘；W7 需 W6 全绿。
```

- 外部依赖：core 分词/`fsync` 父目录门面若缺失，一律书面 defer，不在仓内第二套（AGENTS.md 第 2 条）。
- 跨模块：runtime/server/tui/cli 只允许薄装配验证（只读快照、绑定元数据、列表投影），禁业务逻辑。

## 5. 最终验收流程（严格、可执行）

1. 基线：`git status --porcelain` 为空；`git log --oneline -3` 记录本 Plan 提交。
2. 文档：`grep -rn "type Session = record" docs/session/` 零命中；CONTRACT §6.3 方法归属正确；
   shard 头注 123 与 `grep -c "T.Test(" tests/session/test_session.lpr` 一致。
3. 实现：`grep -rn "WriteFileText" src/code888.session.index.pas src/code888.session.checkpoint.pas`
   写侧零命中；`index` iface 无 `code888.session`；EK 双源合一；TUI search 经门面。
4. 门测：`make test-session` 全量绿（123+新增，失败 0）；`make test-runtime test-tui test-server`
   受影响面绿；`sh scripts/check-modules.sh` exit 0；`docs-check` exit 0。
5. 性能：`ListSessions` 500 会话墙钟不劣于基线 10%；`EventSyncBatch` 口径不变；
   HeapTrc（`-gh`）`TestS1HeapStress` unfreed 为 0。
6. 兼容：旧档（无 `last_user_text`/`rounds`/`parent_session_id`/`projectId`）Load 宽容；
   `events.jsonl` 全量保留；`index.json`/`presence.json` 可删可重建后 `ListSessions` 一致。
7. 回归：全量 `make test` 收尾跑一次（日常保持增量验证，收尾扩大范围）。
8. 落盘：本文件 + ROADMAP M2 行 + CHANGELOG 快照同步；`git status` 可说明（已提交或改动清单明确）。

## 6. 并发优化（plan 层并行面）

- 同波内不同文件并行：W1（presence/index/checkpoint/core 读侧）可 2-3 并行；W2（index 层环 + TUI 两装配）
  可 2 并行；W3 必须串行（一刀一文件，防 diff 污染）；W4（cursor/index 注释 + export 文档）可 2 并行。
- 读操作默认并行，写操作按文件分组：同文件串行，不同文件并行。
- 验证并行：`test-session` / `check-modules` / `docs-check` 同批发出，无依赖。
- 并发上限 2-8，写任务窄并发；阻塞项（core 桥缺失）隔离单独推进，非阻塞先行。

## 7. 三轮审查记录（已执行，问题已修入上文终版）

- 完整性审查：确认 S1-S20 + D1-D8 + C1 + T1-T5 全部有任务归属；补 `S14 DiskHasMoreEvents` 调用审计
  （首版缺调用方清单，已补 W1-4）；补 `D8 HeapTrc` 接线确认（首版只写存在，已补 W6-3）；补 `T5` 拒绝面
  落盘位置（已补 W4-5）。
- 一致性审查：删除 `index` 真分页/mmap 本轮落地的矛盾表述（与 §6.2.1 后继冲突，改后移）；
  删除 `LoadEventsSince` 本轮实现的矛盾表述（与 CONTRACT 预留不排期冲突，改冻结）；
  删除 W3 与 W4 同改 `index` 的冲突（W3 不碰 `index` FTS 纯切片，只碰包络/Drop，W4 只碰注释/阈值）；
  删除过度设计（独立 FTS crate、指针 fork 真实现、prefire 双遍均改后移）。
- 可执行性审查：每任务补修改对象文件 + 行号 + 验证命令；`WriteAtomic` 任务补 `CopyFile` 保留说明；
  presence 真锁改诚实注释 + 门测（不可实现、不可验证的真锁不列本轮）；`bench_session_index`
  明确不建（不可验收的空 bench 不列）；W7 每步可执行命令齐备。

---

本文件为 session 收口最终版本，无已知遗漏、冲突或无法执行项，可直接按波执行。
