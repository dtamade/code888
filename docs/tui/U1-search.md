# U1 全局搜索装配（触发→取数→展示→跳转）

> 前置 U0；主模块 tui；索引经 `session.index` 只读复用，真源不动。
> 状态机（T9）已在 `nodemodal.pas` 锁定；本刀只做装配：取数调用点 + 键路触发 + 跳转闭环。

## 对照短表（借鉴/拒绝/理由）

| 对照点 | 借鉴/拒绝 | 理由 |
|--------|-----------|------|
| grok `scrollback/search.rs` 后台 `SearchDaemon` + 主线程 O(1) 入队 + `poll` 取回 | 借鉴入队/poll 两则 | 取数不阻塞 turn；TUI 侧只断言非阻塞触发（`GlobalSearchRun` 同步纯面，后台化由调用方 tick 续接） |
| grok 同文件 regex/线程模型 | 拒绝照搬 | Pascal 经 `core.thread`，忌全量锁 UI；本刀取数面为同步纯函数，无锁 |
| codex `frame_requester` 多请求合一次刷新 | 借鉴合并一则 | 防抖沿 T5 50ms（`kGlobalSearchDebounceMs=50`，与 `complete.pas TUI_COMPLETE_SUBSTRING_DEBOUNCE_MS` 同值），连发只刷一次 |
| codex/opencode 全文索引内嵌 | 拒绝 | 索引只读复用 `session.index`（真源不动），不在仓内第二套实现 |

## 键位矩阵（新触发键 vs 既有键位）

| 键 | 归属 | 冲突结论 |
|----|------|----------|
| Ctrl+G（全局搜索触发，`keyroute.KeyGlobalSearch`） | 新增 | 无冲突：全仓此前零 `Ord('g')` 命中；置于选区/arm 之后、编辑器前导航之前 |
| Ctrl+F（左树搜索聚焦，`input.tsoFocus`） | 既有（T5 前） | 不抢：树搜索聚焦时 `tsoIgnore` 在上游吞键，Ctrl+G 到不了本段；故不用 Ctrl+F 做全局触发 |
| Ctrl+S（stash 开关，`keyroute.KeyEscArm`） | 既有（t13w） | 不冲突：不同控制字符，分支互斥 |
| Ctrl+C/X/V（复制/剪切/直粘，`input.peo*`） | 既有（t13q） | 不冲突：不同控制字符 |
| Ctrl+D/R/O（picker 删除/重命名/迁移，`input.pko*`） | 既有（K62/K84/K93） | 不冲突：picker 开时 `pkoIgnore` 在上游吞键 |
| T8 全量重绑四动作 + leader | 既有 | 不冲突：默认键位零变；Ctrl+G 不在四动作表内 |
| Enter（搜索态 `gsDone/gsLoading`） | 全局搜索 `JumpToSel` | 搜索态接管：模态/抽屉/左树/slash/补全在上游先吞（开浮层时到不了本段）；模态关+搜索开时本段吞 Enter 跳树内命中，编辑器发送到不了 |
| ↑/↓（搜索态 `gsDone/gsLoading`） | 全局搜索 `Move(±1)` | 搜索态接管：裸键才吞（含修饰直落）；composer 非空时编辑器前导航本就 Pass，故与 PreEdit 无抢 |
| Esc（搜索态非空） | 全局搜索 `Close` | 搜索态接管：选区/arm 在上游先吞——composer 非空时首按 arm、次按清槽、三按才到本段关闭；空 composer 时直达 |

## 生产接线图（本刀闭环）

```text
Ctrl+G（composer 文本为 Query）
  → GlobalSearchOpen(Query)
  → GlobalSearchRunQuery(AHome, '', 树 SearchText 数组)
      → FetchIds(AHome,'',Query) 为空回退
      → Fallback(树 SearchText, Query) → Done（空亦 Done）
  → RenderOverlay 追加行 PhaseText（+ 首可见命中 #id）
  → ↑/↓ Move（钳界）→ Enter JumpToSel（树内命中滚屏，纯状态零 effect）
  → Esc Close（gsEmpty 复位；非空他键 Pass）
```

段位：`KeyOp` 内选区/arm 之后、编辑器前导航之前（原位置不变）；
`RenderOverlay` 内模态覆盖层之后、Scrollback 底上一行（模态盒底与 Bottom 间
1 行空隙，不重叠；`SessionViewModalPopupRow` 复用截断防越界）。

## workspace key 取值依据

- `AHome`：`KeyOp(AHome, …)` 现取透传（`session.ApplyEvent → KeyOp(FSessionHome)`），真家目录。
- workspace key：`TKeyRouteCtl.SetWorkspaceKey` 由会话 `SetWorkRoot` 转调注入
  （`FWorkspaceKey` 字段，空初值；`FetchIds` 空键早退走回退）。索引只读复用
  `session.index` 真源不动；阈值只选路不抑制结果（Y-T2）：未达阈走真源直扫、达阈走索引快照
  （读侧缺失自动重建），零命中回退全量扫。
- `AMessages`：`TTuiState` 无消息数组；唯一可达全文是 `PTree^.Nodes[].SearchText`
 （快照正文派生，节点序即下标）。本段按节点序组装传入，命中下标即节点下标，
  与 `JumpToSel` 的节点越界守卫同源；树空/树 nil 时传 nil（空查询语义保持
  `gsEmpty`）。

## 装配点

- 取数：`nodemodal.GlobalSearchRun`（`FetchIds` 首个调用点；命中>0 则 Done，
  否则 `Fallback` 全量扫后 Done；空查询保持 `gsEmpty`）+
  `TNodeModalCtl.GlobalSearchRunQuery` 薄包装。
- 展示：复用 `GlobalSearchVisible`/`GlobalSearchPhaseText` 纯面（T9），不复制。
- 跳转：`TNodeModalCtl.GlobalSearchJumpToSel` 经 `FDispatch(TuiMsgScrollToRow(...))`，
  行号复用 `SessionExportModalJumpRow` 同源。
- 触发（本刀闭环）：`keyroute.KeyGlobalSearch(AHome, AEv, AEffects)`——Ctrl+G 取
  composer 文本 `Open` + 即时 `RunQuery(AHome, FWorkspaceKey, 树 SearchText)`（零 effect 纯状态）；
  `gsDone/gsLoading` 接管裸 `↑/↓`（`Move`）、裸 `Enter`（`JumpToSel` 经 `AEffects`
  出参）、裸 `Esc`（`Close`，含 `gsError` 可解）；`gsEmpty` 非 Ctrl+G 一律 Pass。
  私有签名可改，`KeyOp` 公开签名与段位不变。
- 展示（本刀闭环）：`nodemodal.RenderOverlay` 在模态覆盖层后追加一行
  `PhaseText`（`gsDone` 有命中时后缀首可见 `· #id`），行位 Scrollback 底上一行，
  经 `SessionViewModalPopupRow` 截断防越界；`gsEmpty` 不画。

## 诚实说明（映射缺口）

回退命中下标即树节点下标（消息源为树 `SearchText` 派生，节点序组装），故
`GlobalSearchJumpToSel` 的节点越界守卫即映射守卫：命中落节点范围且块有效才经
`ModalJumpRow` 同源行号滚动（`taScrollToRow` 纯状态零 effect，门测以
`View.Mode/Offset` 断跳转，不以 effect 条数断）；树外/空/坏块一律 no-op。
索引未命中（空键/错参/零命中）回退全量扫；未达阈走真源直扫（Y-T2 对称收敛，不再回退），见 `GlobalSearchRun`；`FState` 无
消息数组（传树派生，树空则 nil）；`Esc` 在 composer 非空时需经 arm 两按才到
关闭（段位不变的代价）；输入字符不实时重跑（只 Ctrl+G 时跑一次）；展示行仅
`RenderOverlay` 被调时可见（模态关时 `FrameOverlaysCb` 不调本面，`Ctrl+G` 后
需开模态才见行，门测即此路径）。

## 后节取代声明（F-series，2026-10-04）

> 上文为 U1 落地时口径；F-series Wave 3/4 已取代以下三处，语义以新口径为准（旧节文字保留作历史）：
> 1. 「回退命中下标即树节点下标、树外一律 no-op」→ 会话源/节点源分类型分守卫（`TGlobalSearchSource`），跨会话命中经 `efResumeSession` 跳转（选中当前会话空转，失败留计数），见 [`../remediation.md`](../remediation.md) F-series 章 Wave 3b/3c。
> 2. 「输入字符不实时重跑（只 Ctrl+G 跑一次）」→ 字符分支 `NoteKey` 置 pending、50ms 防抖（`kGlobalSearchDebounceMs` 真消费）后 `PollFetch` 实时重跑，`gsLoading` 可见，见 Wave 3a。
> 3. 「展示行仅模态开时可见、后缀取首可见」→ 独立搜索行（模态关仍画，`gsEmpty` 不画）+ 后缀取 `Hits[Sel]` 所见即所跳（会话源取会话 id），见 Wave 3d。
> 契约现行口径见 [`CONTRACT.md`](CONTRACT.md) §16 后节取代声明、§26 诚实局限上收与 §36 G17 映射纯函数与跳转守卫。

## 验收证据

- `build/bin/test_tui_session`：全绿（含旧 3 项 + 新增 4 项：
  `global-search-keyroute-ctrlg`、`global-search-keyroute-move-jump`、
  `global-search-keyroute-render`、`global-search-keyroute-esc-close`；
  旧 `global-search-run-fallback`/`run-empty-noop`/`jump-noop` 保留）。
- `scripts/check-modules.sh`：绿（含 RTL 零新增）。
- `GlobalSearchFetchIds` 调用点：`GlobalSearchRun` 内（此前零调用点）；
  生产调用链：`ApplyEvent → KeyOp → KeyGlobalSearch → RunQuery → Run → FetchIds/Fallback`；
  展示调用链：`Render → FrameOverlaysCb → RenderModal → RenderOverlay → PhaseText 行`。
