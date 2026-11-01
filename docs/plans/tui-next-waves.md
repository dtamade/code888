# TUI 四方向分波计划（2026-10-30 起）

> 状态：**W1、W2、W3 已完成并合入 main（全门绿）；W4 已完成（分支待合入）**；
> **W5/W6 自 2026-11-01 起由 `docs/tui/remediation.md` T5.1/T5.2 承接，不再单独排期**。排期单源 = 本文件；条目定义：P2-161/165/166 见
> `docs/plans/ROADMAP.md` §3「P2 回收立项」，E6 为本轮新立项。
> 节奏：一次一刀；每刀独立 worktree、独立验收；app-only 先行，core 相关后置。
> 合并：每波全门绿后提交分支，**合并 main 待用户统一确认**（可一次批准多波）。

## 0. 目标与原则

用户要求四个方向全做，按依赖与风险排序执行：

1. **P2-165 主题选择器**（TUI-only，产品可见，最快）
2. **P2-166 会话 roster**（TUI-only，复用只读快照）
3. **E6-A snippet 补全 + 自动括号配对**（编辑器 app-only，承 E5 纯引擎）
4. **P2-161 UDS 事件流长连接**（server + tui，跨模块）
5. **E6-B 多光标**（core `input_editor` 扩展 → core 落地 → app 消费）
6. **E6-C 代码折叠**（core 行模型扩展 → app 折叠态/持久化）

排序理由：W1–W3 不触 core，能最快形成用户可见价值且风险低；W4 跨
server/tui，需要协议与回放语义设计；W5/W6 改 core 单 caret/行模型，
影响面最大，放在最后并各自走 core worktree + landing。

## 1. 通用 Definition of Done（每波都适用）

- 关键设计先写三仓对照（`~/projects/codex` / `opencode` / `grok-build`），
  记录借鉴/拒绝与理由；实现不 `uses` 对照仓。
- 只改本波范围；新单元先登记 `docs/plans/tui-allowlist.md`，重生成
  `scripts/module-allowlist.txt`（`sh scripts/module-allowlist-regen.sh`）。
- 门禁：本模块 focused 套件全绿 → `MODULES_ALLOWLIST_ENFORCE=1 make check-modules`
  → `make check-duplication` → `make docs-check` → `make check-tui-snapshots`
  → `make check-tui-pty` → `FULL=1 make test`（收尾一次）。
- 文档同步：`docs/tui/CONTRACT.md`（新契约节）、`docs/user-guide.md`（用户可见键/命令）、
  `progress.md`（轮次）、`ROADMAP.md`（状态）；合并批次滚动 `CHANGELOG.md`。
- 台账：每波一个 `feat(<module>)` 提交 + R 轮记录；工作树干净、无临时文件。

## 2. W1 — P2-165 主题选择器

**目标**：`/theme` 列主题与切换；picker 实时预览；选择持久化；`Esc` 恢复原主题。

**状态（R879，2026-10-30）**：已落地 `/theme [list|<alias>]`、选择器（预览/提交/
还原/独占键路）、`tui.themeconfig` 持久化桥与 core `TomlSetStringValue` 登记；
focused 套件 `test_tui_theme` 94、`test_app` 38、`test_tui_session` 237、
`test_tui_slash` 12、`test_loop` 122 全绿，模块 allowlist 2815 边 PASS；契约见
`docs/tui/CONTRACT.md` §55。已合 main `11681023`（2026-10-30），landing 收口三笔
（`8d105443`/`76fd3192`/`b0ae8e02`，loop fail-closed 门测 + tmux cwd 门修复）随后 ff；
合并后主树复验全绿（build/check-core/docs/dup/modules + `test_loop` 122/0/0 +
快照/PTY 各 59/59），见 progress R879。

**现状（勘察）**
- `code888.tui.theme` 已有 G20 纯面：`TuiThemeName` / `TuiThemeIdOfAlias`
  （大小写/连字符/下划线/空格容忍 + 短名）、`TuiThemePreviewText`。
- `tui.theme` 已是 config 键（enum，缺省 `grok-night`）；launch 解析终值并
  `SettingsSetGlobalEffective('tui.theme', …)`。
- `TTuiTheme` 在 `TTuiSession`/`TTuiLoop` 创建期注入，控制与渲染缓存按旧主题
  构造；缺口 = 运行期热切换 + picker + 持久化。
- slash 命令表在 `code888.tui.slash.pas`，命令枚举/解析/分派在
  `code888.tui.app.pas`（`TTuiCommand` 末位追加，parity 门测自动覆盖）。

**设计要点**
- **D1 热切换**：新增 `TTuiLoop.SetTheme`（唯一写点）→ 更新 `FTheme`、重建
  `TLoopRenderCache`、刷新控件主题引用；会话侧 `TTuiSession.SetTheme` 转发。
  要求切换后首帧逐字节等于「以新主题启动」的渲染（以快照/对照组证明）。
- **D2 picker**：`ModalListTop` 单活跃模态；列出全部 `TTuiThemeId`，选中项
  `TuiThemePreviewText` 预览；`↑↓` 移动即临时应用（预览），`Enter` 确认，
  `Esc` 恢复进入前主题；宽度/行数与既有 picker 同形。
- **D3 持久化**：写用户配置 `~/.code888/config.toml` 的 `[tui] theme`；读改写
  用 core `nextpas.core.toml`（parse → set → writer），保留未知键；原子写
  （临时文件 + rename）；失败 fail-soft（内存生效 + 状态行提示），不阻断 UI。
  若 core 缺可变 TOML 文档面，按 AGENTS §7 先 core worktree 补窄 facade。
- **D4 命令**：`/theme`（列清单 + 当前值）、`/theme <alias>`（直接切换并持久化）、
  `/theme` 无参也打开 picker（与 slash 菜单选择一致）。

**门测**
- 纯面：别名归一/坏别名拒绝/预览串（`test_tui_theme`）。
- 命令面：`/theme` 解析、parity、`/theme <alias>` 生效（`test_slash`、`test_app`）。
- 页级：picker 打开/过滤/↑↓ 预览/Enter 确认/Esc 恢复/越界不写（`test_loop` 或
  `test_app`）；热切换后快照与「新主题冷启动」逐字节一致。
- 持久化：临时 HOME 夹具 read-modify-write 保留未知键、坏文件 fail-soft。

**验收**：`/theme` 全链可用；59 PTY 场景零副作用（未开 picker 时逐字节不变）；
无 core 改动则 `check-core` 沿现状。

## 3. W2 — P2-166 会话 roster

**目标**：会话面板（roster）打开、过滤、选择恢复；复用 `ListRecent` 只读快照。

**范围**：`code888.tui.session.view.*` 新 roster 视图 + `TuiCommand` 追加
`/sessions`（或复用既有 resume picker，若已有同形面则只补过滤/roster 模式位）；
提交走既有 `efResumeSession` effect，不新增写路径。

**门测**：打开/过滤/↑↓/Enter 恢复/Esc 取消；空库与单条；`ListRecent` 缺席
fail-soft；快照（roster 帧）。

**验收**：不新增轮询/线程；只在用户动作时读快照。

**状态（R880，2026-10-31）**：已落地 `/sessions` 只读名册：`TTuiRecentMode`（`rmRecent` /
`rmRoster`）复用单一 `ISnapshotPort.ListRecent` 源与既有 `efResumeSession` 恢复路径；
`efListSessions` 载荷 `'roster'` 在窄口全 nil 早退前消化，快照缺席/读失败分别给出
`sessions: list unavailable` / `sessions: read failed`；名册扁平无分组、当前会话 `● `
前缀、`Enter` 当前会话零 effect 并提示 `sessions: 当前会话已在视图`、`Esc` 两段式
（先清过滤再关闭）、按 Id 过滤且改过滤时按 Id 锚定选中。三仓对照见 CONTRACT §56：
借 codex 只读守卫/禁轮询、opencode 当前标记/空态、grok-build 两段式 Esc/选择锚；
拒分页/后台加载/服务端搜索/写操作/分组/仅 toast/失败导航/未守卫的同会话恢复。
门测：`test_tui_session` 238、`test_app` 39、`test_complete` 25、`test_tui_slash` 12、
`test_loop` 123 全绿；PTY `picker-roster-open` 四行证明 + 59/59；快照 59/59；
静态门 `check-modules` edges=2815、`check-duplication`、`docs-check`
（ttest_entries=3430）、`check-core`（132 能力 missing 0）全绿；全量
`FULL=1 make test` 72 套件 3423/0/6 rc=0（6 = `test_http` DEFERRED）。

## 4. W3 — E6-A snippet 补全 + 自动括号配对

**目标**：补全源扩展 snippet（纯表 + Tab stop 简化为顺序插入）；输入 `(`/`[`/`{`
自动配对，选中时包裹，退格删空对。

**范围**：`code888.tui.editor.complete`（snippet 源与 `Apply` 扩展）、
`code888.tui.editor.filestate`（`AutoPairText` / `BackspacePair` 纯函数 +
`ApplyText` 单撤销）、`session.editor` 接线（弹层 Kind 展示 `片段`）。

**设计**：snippet 只做本文件语言族内置模板（if/for/while/proc），占位符按
顺序跳转；自动配对仅 ASCII 括号与引号，注释/字符串上下文不配对（复用 E3
语言状态或简单行内启发式，三仓对照后定）。

**门测**：纯函数边界（已配对不重复、选中包裹、空对退格、只读拒绝）；
页级（弹层接受、撤销一步）；性能门不退化（E5 探针复跑）。

**落地（2026-10-31，R881，分支 `feat/tui-editor-snippet-w3-20261031` → main `b5e13594`）**

- 片段源：`TEditorCompletionKind` 增 `eckSnippet`；条目增 `Body`/`CaretOffset`；
  内置 4 条 Pascal 模板（if/for/while/procedure），排序关键字 > 片段 > 缓冲词，
  去重键 `(Text, Kind)`，上限仍 200。接受走 `ApplyText` 整文替换（单撤销步），
  caret 落首个占位点；**不做 Tab stop 跳转**。抑制词取触发前缀。
- 自动配对：纯决策 `EditorPairTrigger` / `EditorAutoPairPlan` /
  `EditorBackspacePair` / `EditorLineInLiteral` + 文件面 `AutoPairAtCaret` /
  `BackspacePairAtCaret`。触发仅 ASCII `( [ { ' "`；紧邻同类闭符只跳过；
  选区包裹；字面量内只跳同类闭符；`(*` 起手不补 `)`；成对/包裹经
  `PasteAtCaret`、空对退格经 `EditRange`，均单撤销步。跨行块注释不追踪
  （已知边界，换行后可能多配一次）。
- 接线：`session.editor` 弹层右列来源增 `片段`；补全自动开面与配对共用
  `EditorLineInLiteral` 单行启发式；粘贴仍原文透传不配对。
- 证据：`test_editor` 75（新增 4 条 E6-A 腿）、`test_tui_session` 238、
  `test_complete` 25；E5 探针 auto-open p50 1373µs / filter 136µs /
  closed-key 0µs PASS；`editor_probe --type` p50 364µs / p99 535µs PASS；
  静态门 `check-modules` edges=2815 / `check-duplication` / `docs-check`
  （ttest_entries=3434）/ `check-core`（132 能力）全绿；收尾快照 **59/59**、
  PTY **59/59**、`FULL=1 make test` **72 套件 3427/0/6 rc=0**、`make code888`
  强制重建绿。合并后主树复验：build/check-core/modules/dup/docs 全绿、
  `test_editor` 75、`test_tui_session` 238、`test_complete` 25、快照/PTY
  各 59/59。详见 `progress.md` R881；契约见 CONTRACT §57。

## 5. W4 — P2-161 UDS 事件流长连接

**目标**：server 事件流端点 + TUI 非阻塞单帧消费：首帧快照、心跳、256 条回放、
cursor 续传、`isReplay` 去重；断线续传不重投、空闲不重绘、缺席回退本地、硬错不降级。

**范围**：server UDS 传输/协议（新事件流消息，append-only schema）、tui
`udssnap`/`loop` 消费面（单帧非阻塞，禁常驻线程）。

**设计**：三仓对照（codex app-server stream / opencode event bus / grok-build
follow）；协议向后兼容（旧客户端忽略新帧）；cursor 单调 + 服务端 256 环缓冲；
心跳超时退避重连；`isReplay` 幂等。

**门测**：协议编解码纯面；真 UDS 夹具（断开→续传→不重投）；空闲帧计数；
缺席回退；硬错不降级；`test-server`/`test-loop` 扩展。

**落地（2026-11-01，R883，分支 `feat/tui-uds-stream-w4-20261101`）**

- server：新增 `code888.server.eventhub`（进程级 `TEventHub`：256 条/会话、
  32 会话 LRU、64 KiB 载荷帽、seq 从 1）+ `code888.server.eventstream`
  （`code888/event/stream` 编解码）；`agent` 增方法面与首帧快照/续传/心跳；
  `daemon` 在 accept 循环建 hub 并贯穿连接；`schema` 32→33。
  cursor 语义：≤0 首帧快照；环内回放全 `isReplay`；== 尾心跳；
  \> 尾或低于最老 → `reset` + 快照；无 hub → `cursor=0` + 快照。
- 传输：server 为请求/响应模型，客户端 `TUdsStreamClient` 采**单飞续挂**
  （每拍消费完按最新 cursor 再请求一次）；只回 result 体；服务端 `error`
  判硬错（与 auth 同口径，禁回退）；`SetReadDeadline` 每拍重挂绝对时刻。
- tui：`udssnap` 增 `TTuiStreamEvent`/`TTuiStreamUpdate`/TUI 侧
  `TTuiStreamState` + 抽象传输缝 `TTuiStreamTransport`（生产
  `TUdsStreamTransport` 包 server 客户端）+ `TTuiEventStreamDriver`
  （退避 250→5000ms、活跃 100ms / 空闲 1000ms、心跳窗 15s、seq 去重、
  快照锚、硬错闩、换链路复位）。`loop` 同 tick 先流后短连接；
  `PumpUdsFollow` 增 `AStreamOwns`：流在场时短腿只刷快照，不冲排队/错行。
- 证据：`test_agent` 149、`test_loop` 125（驱动 10 条 + 接线 1 条 +
  `AStreamOwns` 组）、`test_daemon` 85（真 daemon 真 UDS wire：首帧/续传/
  心跳/reset/未知会话）；静态与收尾门见 `progress.md` R883。
- 契约：server CONTRACT §9.40（协议/语义表/不变量）、tui CONTRACT §58
  （类型/状态机/归属/不变量）。

## 6. W5 — E6-B 多光标（core 先行）

> **2026-11-01 起**：本波由 `docs/tui/remediation.md` T5.1 承接；本文件保留原始
> 设计作为输入，不再单独排期/开工。

**现状**：core `input_editor` 单 `CaretByte`，无多光标/折叠。多光标必须扩
core 行模型与编辑漏斗。

**执行序（AGENTS §7 强制）**
1. core worktree：`git worktree add` → 扩展 `TInputEditor`：
   `TCaretSet`（有序、去重）、`EditAtAllCursors`（单撤销步）、选区/主光标语义、
   渲染 caret 集；core 门测 + HEACTRC。
2. core landing（origin/main）+ `scripts/core-required-symbols.txt` 登记 +
   `NEXTPAS_CORE.rev` 刷新 → app 侧才可消费。
3. app：`Ctrl+D` 选中下一个同词、`Alt+Click` 加光标、`Esc` 收束、编辑扇出；
   状态行 caret 数注记。

**门测**：core 多光标纯面 + 编辑扇出；app 键路/撤一步/渲染多 caret；
E5 补全在多光标下禁用或仅主光标（二选一并文档化）。

## 7. W6 — E6-C 代码折叠（core 先行）

> **2026-11-01 起**：本波由 `docs/tui/remediation.md` T5.2 承接；本文件保留原始
> 设计作为输入，不再单独排期/开工。

**目标**：按语言块/缩进计算折叠区间；gutter 标记；键位 `za/zc/zo` 或等价；
折叠态持久化（按文件路径 + 内容世代失效）。

**执行序**：core 行可见性模型（`TFoldRange` + `VisibleRowOf`）→ core landing →
app 折叠控制面（gutter/键/持久化文件）。渲染热路径仍走 `TRowRenderService`，
折叠只改行映射，不改逐行绘制。

**门测**：折叠区间纯面（Pascal begin/end、Python 缩进、JSON 括号）；可见行映射；
折叠态持久化与失效；帧性能门不退化。

## 8. 风险与回退

| 风险 | 应对 |
|---|---|
| 主题热切换破坏渲染缓存/快照 | 热切换后与冷启动逐字节对照；保留「重启生效」回退位 |
| 持久化写坏用户配置 | 原子写 + 读改写保留未知键 + 坏文件 fail-soft 不覆盖 |
| UDS 协议不兼容 | append-only 新帧 + 旧客户端忽略；server 门测双向 |
| core 多光标/折叠影响他消费方 | core worktree 隔离 + 全 core 门测 + app `check-core` |
| 四波并行造成半成品 | 严格单波推进；每波全门绿才开下一波 |

## 9. 进度台账

| 波 | 条目 | 状态 | 轮次 | 分支/提交 |
|---|---|---|---|---|
| W1 | P2-165 主题选择器 | 完成（main `b0ae8e02`） | R879 | `feat/tui-theme-picker-landing-20261030` |
| W2 | P2-166 会话 roster | 完成（main `03739452`） | R880 | `feat/tui-session-roster-w2-20261030` |
| W3 | E6-A snippet + 自动配对 | 完成（main `b5e13594`） | R881 | `feat/tui-editor-snippet-w3-20261031` |
| W4 | P2-161 UDS 长连接 | 完成（分支待合入） | R883 | `feat/tui-uds-stream-w4-20261101` |
| W5 | E6-B 多光标（core） | 并入编辑器整改 T5.1 | — | 见 `docs/tui/remediation.md` |
| W6 | E6-C 折叠（core） | 并入编辑器整改 T5.2 | — | 见 `docs/tui/remediation.md` |
