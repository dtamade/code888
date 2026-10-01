# G22 工作台三件附录草稿（Wave 5，G22 合拢前草稿）

> 状态：附录草稿，供 Wave5 CONTRACT 写者 G22 合拢进 CONTRACT 主节。
> 本刀禁碰 `CONTRACT.md` 主节、禁碰 `render/loop/modal/nodemodal/keyroute/complete/tree/img/terminal/theme/statusproc`
> 与 G23 范围（`loop.services/session.frame/scrollback.viewport/session.statusbar`）。
> 前置 G17/G21 已完成（G17 跳转映射 + G21 后台两态机）。
> 落点：`src/code888.tui.session.picker.pas` + `src/code888.tui.session.view.modal.pas`
> + `src/code888.tui.session.navring.pas` + `src/code888.tui.keybinds.pas`
> + 门测 `tests/tui/test_complete.lpr` + `tests/tui/test_input.lpr`。

## 1. 三仓对照（关键设计，借鉴/拒绝/理由；实现不 uses 三仓；模板见 reference-codebases §2.4）

| 维度 | codex | opencode | grok-build | code888 选择 |
|------|-------|----------|------------|--------------|
| 跨会话名册 | resume_picker（启动/运行中恢复：Resume/Fork 选择 + transcript 预览 + 归档恢复；单会话聚焦，无多会话并行） | dialog-session-list（会话列表对话框 + rename/move 行内动作；move 依赖多项目架构） | dashboard 全栈（views/dashboard/：多 agent 行 + peek/reply/dispatch/pin/rename/stop + dashboard-store 持久化；minimal 另有 plan/todo 视图） | 取 codex Resume 触发形 + grok 只读 meta 展示形；拒 dashboard 全栈（peek/reply/dispatch/pin/stop 并行多会话属范围爆炸，单二进制单会话模型无对应收益） |
| minimal/compact 模式 | N/A（无对等双渲染模式；只有 narrow/short 断点降级） | N/A（无对等双渲染模式；variant 仅输出形态） | minimal/ 双渲染模式（pager-minimal：commit 到原生 scrollback +  pinned live 区；in-place 非全屏重构，输入路由不变） | 取 grok in-place 思想（同状态机、只换装配）；拒另起渲染后端（单二进制已覆盖可测性，双进程成本无对应收益；U7 minimal 书面裁决保持） |
| 阻塞卡键盘 | 审批键（y/n + 方向导航；bottom_pane 组合） | 对话框键（confirm/cancel；分散各 dialog） | blocking-card 统一契约（key_owner.rs：BlockingCard 四型 Permission/CancelTurn/Question/McpElicitation；Tab 走行、Esc 逐级 park：DismissFileSearch/LeaveTextInput/DiscardPatternEdit/ClearSelection/BackOutOverlay/ParkFocus/KeepRunning） | 取 grok 四型 + Tab 走行 + Esc 逐级 park 形；拒照抄异语言公开 API（本仓只增纯函数判据 + 键位矩阵行，复用 modal 壳不新造框架） |
| 旗舰理由 | — | — | — | 名册最小 roster 只读复用 ListRecent（调用方注入，零 I/O）；模式语义零变（只改装配）；阻塞卡复用既有 modal 壳；三件默认关→显式开；core 边界：无新增 core 缺口，不开反哺 |

## 2. 名册裁决（G22-1：二选一先行）

**结论：最小 roster（做小，不暂缓）。**

- 数据源：只读复用 `ISnapshotPort.ListRecent`（调用方注入 `TSessionMetaArray`，
  本单元零 I/O；与左树 `SetTreeSessions` / picker `SetRecentPicker` /
  补全 `ckSession` 同源，不持可写 Session）。
- 只做触发与展示：`TuiRosterFilteredIndices`（判据复用 `TuiPickerRowMatches`，
  名册无标题列故标题传 `''`，与 `TuiFilePickerFilteredIndices` 同形）+
  `TuiRosterGroups`（单组全 0，与 Filtered 等长，经 `TuiPickerDisplayModel` 复用）+
  `TuiRosterTitle`（`' roster [N] '` 固定行，与 `SessionPickerTitleRow` 同装配位）+
  `TuiRosterPreviewCap`（`kFilePickerVisRows=6` 同口径，不另起常量）。
- 范围冻结：跨会话写（reply/dispatch/pin/stop/rename/move）一律不做；
  选中提交走既有 `efResumeSession` 窄口（单击即切语义与左树 `SessionTreeMouseOp` 同形，
  调用方装配，后刀接线）；grok dashboard 全栈去向记 G28 复核（范围外）。
- 去向：本节即交付；暂缓标记零（无悬空）。

## 3. compact/minimal 显示模式（G22-2）

- 语义：in-place 切换，去边距，语义零变（只改装配，不改判据）。
  `TWorkbenchDensity=(wdComfortable, wdCompact, wdMinimal)`（0 值 Comfortable
  即既有视觉，默认关→显式开；高密度须显式置值）。
- 纯函数（`session.picker` 只增）：`WorkbenchDensityChrome(ADensity)`（Comfortable→6
  = `kModalChromeH` 同值；Compact→4；Minimal→2）+ `WorkbenchDensityPad(ADensity)`
  （Comfortable→1；Compact/Minimal→0，去边距）+ `WorkbenchDensityInnerW(ABoxW, ADensity)`
  （内容宽 = 盒宽 − 2×(1+Pad)；NeedScroll 时再 −1，还槽位给滚动条，与 `ModalGeom.ContentW` 同式）。
- 零行为变化：默认 `wdComfortable` 下三函数返回值与既有内联逐项一致
  （门测 `workbench-density-default` 钉住：Chrome 6 / Pad 1 / InnerW 同式）；
  Compact/Minimal 只换数字，不换分支（NeedScroll/钳制/截断语义不变）。
- 装配点：调用方既有 modal 壳（`ModalGeom` + `SessionViewModalPopupRow`），
  本函数只产数字，不碰渲染面；`session.view.modal`/`session.navring` 本刀零改。

## 4. 阻塞卡统一键盘契约（G22-3）

- 范围：question/permission/取消三卡（grok BlockingCard 四型中 McpElicitation
  本仓无对等面，记 N/A；plan 批准循环属行为层待需求驱动，见 WORKBENCH §9）。
- 契约（纯函数，只增，不改既有判据）：
  `TBlockCardKind=(bcQuestion, bcPermission, bcCancel)` +
  `BlockCardRowNext(ACard, ACount, ASel, ADelta)`（Tab/Shift+Tab 走行：
  行内循环回绕，与 dashboard actions_focus 同形；count≤0 回 0 fail-closed）+
  `BlockCardEscStep(ACard, AHasText, AHasSel)`（Esc 逐级 park：
  有文本→`besLeaveText`（回行）；有选中→`besClearSel`（消选）；
  其余→`besPark`（park，键盘回 scrollback，卡仍绘制）；cancel 卡恒
  `besPark`（KeepRunning 同形：关面板不停 turn））。
- leader/键位矩阵（与 G21/T8/U1 同表，避冲突）：
  Tab 默认归 `subview_next`（四动作表内）；阻塞卡开时卡段在上游先吞
  （confirm/复核/模态段位不变，卡行导航不到 `KeyEditorGlobal`）；
  搜索键 Ctrl+G（U1）/Ctrl+F（左树）与本契约分支互斥（不同控制字符/段位）；
  leader 默认关（T8），两键序列不进卡行（卡行只认裸 Tab/Shift+Tab/Esc）。
- 装配点：调用方既有 modal 壳（`code888.tui.modal` 几何 + session.view 装配），
  本函数只产行移动/park 判据，不碰渲染面；`keybinds` 本刀只增帮助行，
  默认键位零变。

## 5. 默认行为零变；新面默认关→显式开

- 名册：纯函数只增，调用方未接线前零行为变化（picker/左树/补全既有语义不变）。
- 密度：默认 `wdComfortable` 与既有逐项一致（门测钉住）。
- 阻塞卡：默认键位零变（`DefaultKeybinds` 四动作值不变；leader 默认 Unbound）；
  `KeybindHelpRows` 只增三行（标题 + 三卡行），默认表下 9 行。

## 6. 门测名单（驱动真实函数，先红后绿，禁作假）

- 名册触发/展示：`test_complete` `roster-filter-groups-title-cap (G22)`
 （过滤/分组/标题/6 行钳制；先红：4 处未找到标识编译红）。
- 模式切换语义零变：`test_complete` `workbench-density-default (G22)`
 （默认 Comfortable 与既有逐项一致 + Compact/Minimal 数字；先红：3 处未找到编译红）。
- 阻塞卡 Tab/Esc：`test_input` `BlockCardNavPark (G22)`
  （Tab 走行回绕 + Esc 逐级 park + cancel 恒 park + 帮助行 9 行；先红：5 处未找到编译红）。
- 既有保持：picker/左树/补全/键位/leader/帮助既有门测全绿（默认零漂移）。

## 7. 生产接线（本刀纯面，调用方后继）

- 名册：调用方经 `ListRecent` 注入后调 `TuiRosterFilteredIndices/Groups`
  再经 `TuiPickerDisplayModel` + `TuiPickerClampTop(…, 6)` 复用；
  提交走 `efResumeSession` 窄口（后刀装配）。
- 密度：调用方 `ModalGeom` 后按 `WorkbenchDensityChrome/Pad/InnerW` 换算
  内容宽与行位（后刀装配；默认 Comfortable 零差）。
- 阻塞卡：调用方 confirm/复核/模态段内先判 `BlockCardRowNext/BlockCardEscStep`
  再落既有分支（后刀装配；默认行为零变）。
- 不确定：三面装配点后刀定，本刀纯面已就绪且门测全绿。
