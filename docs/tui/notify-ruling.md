# G23 通知与 sticky 裁决（附录草稿；CONTRACT 主节禁碰，待 G22 writer 合拢）

> 范围：Q16。`tui.{loop.services,session.frame,scrollback.viewport,session.statusbar}` + 本附录 + 门测。
> 默认行为不变，新面显式开。通知零帧成本（事件触发非每帧）。

## 1. 三仓对照（借鉴/拒绝/理由）

| 项 | grok | codex | opencode | 本仓决策 |
|---|---|---|---|---|
| OSC 标题 | 未在 pager-render 找到独立通知面（散在 terminal/） | `tui/src/terminal_title.rs`：OSC 0 + BEL 收尾 + 不可信文本消毒 + 240 截断 + 空即 no-op | 未找到对等（demo title 为块标题非终端标题） | 借 codex：`LoopNotifySanitizeTitle/LoopNotifyTitleSeq`（loop.services 纯面，调用方显式开） |
| BEL 失焦门 | 未知终端 fail-closed 保守姿态（`terminal/mod.rs:134`） | 无独立 focus-gated 面 | 无对等 | 借 grok 姿态：`LoopNotifyBelGated(AEnabled,AFocused)`（失焦才响；默认关） |
| turn 进度 | video_overlay 进度条为覆盖层几何，非 turn 语义 | 无对等 | 无对等 | 自研最小：`SessionTurnProgressText` 纯文本（显式开，状态行不自动拼接） |
| tmux 透传 | `terminal/tmux.rs` + DCS 能力面 | 无（crossterm 直写） | 无对等 | 借 grok 思想：tmux 下 DCS 包裹（`allow-passthrough` 前置，见 terminal §T7/G19）；`LoopNotifyTitleSeq(ATmux)` |
| sticky | `StickyHeaders=True` 缺省 + fade 过渡（`appearance/config.rs:131`） | 无对等 | 无对等 | 存量 `StickyHeader` 已覆盖语义（user 块首行钉）；本刀只加等价门测，不另立开关 |
| display 四项 | `ScrollbackDisplayConfig`：tab_width=4/expandable_indicator(+_running)=true/char=`›`/dim_accent=0.5/selection_buttons=false | 无对等 | 无对等 | 收敛四项：`TScrollbackDisplayOptions` + 缺省同 grok；`_running` 并入 mark 同形（动画由 view.anim 负责） |
| 睡眠抑制 | `xai-system-power` 为 sleep/wake 事件门（防睡前刷新），非 turn 抑制锁 | 无对等 | 无对等 | **书面拒**：见 §4 |

## 2. 去向（做/拒）

| Q16 子项 | 去向 | 落点 |
|---|---|---|
| OSC 标题 | 做（纯面，显式开） | `loop.services.LoopNotifySanitizeTitle/LoopNotifyTitleSeq` + `test_loop` 2 门测 |
| BEL focus-gated | 做（纯面，显式开） | `loop.services.LoopNotifyBelGated` + `test_loop` 真值表 |
| turn 进度 | 做（纯文本，显式开） | `session.statusbar.SessionTurnProgressText` + `test_session` 门测 |
| tmux 透传 | 做（纯面，显式开） | `LoopNotifyTitleSeq(ATmux)` DCS 分支 + `test_loop` 断言 |
| 睡眠抑制 | 拒（书面，见 §4） | 本附录 |
| sticky headers | 做一半：语义存量已覆盖 + 等价门测；开关/动画 defer（见 §5） | `test_scrollback.TestG23StickyEquiv` |
| display 四项 | 做（纯面 + 缺省）；R27 调整 | `scrollback.viewport.TScrollbackDisplayOptions/Defaults/ExpandableMark` + `test_scrollback` 门测；R27：tab 展开移渲染面单源（`selection.RowDisplayStep` + `render.row`），`TabWidth/ExpandTabs` 退场（tab 列口径门测在 `test_selection`/`test_render`） |
| anchor_on_fold | 书面（折叠摘要行不占逻辑行，sticky 只钉 user 首行文本） | 本节 |

## 3. 门测（先红证据）

- `test_scrollback`：`TScrollbackDisplayOptions/ScrollbackDisplayDefaults/ScrollbackExpandTabs/ScrollableExpandableMark` 未找到（12 处 Error）。
- R27 更新：`ScrollbackExpandTabs`/`TabWidth` 已随 tab 显示单源退场（见 §2 display 行）；本节首行为 G23 时点证据，保留。
- `test_loop`：`LoopNotifySanitizeTitle/LoopNotifyTitleSeq/LoopNotifyBelGated` 未找到（8 处 Error）。
- `test_session`：`SessionTurnProgressText` 未找到（4 处 Error）。
- 转绿：`make test-tui` 全绿（见任务输出）；`sh scripts/check-modules.sh` 绿。

## 4. 睡眠抑制 defer 书（统一格式）

- 借鉴：grok `xai-system-power`（sleep/wake 事件门，防睡前刷新；`DidWake` 须 cheap 非阻塞）。
- 拒绝：turn 期持抑制锁（logind delay inhibitor / macOS IOPMAssertion / Windows SetThreadExecutionState）。
- 理由：① core 无电源门面（grep `inhibit/sleep` 零命中），按 AGENTS.md §2 禁回退 RTL/自研第二套，缺口应走第 7 条反哺而非本刀；② 抑制锁是进程级副作用 + 平台三分支，塞进 TUI 纯面破坏 fail-closed；③ Q16 完成标准只要求“裁决（做或书面拒 + 理由）”，拒即闭环。
- 去向：core 反哺队列（新 `nextpas.core.power` facade 立项后另起刀；本轮无悬空）。

## 5. sticky/渲染 defer 书（统一格式）

- 借鉴：grok `sticky_headers=True` 缺省 + 被顶出 fade 过渡 + `▲` 跳读镜像。
- 拒绝（本刀不做）：sticky 开关外露 + fade/▲ 动画面 + 折叠锚点可配。
- 理由：① 存量 `StickyHeader` + 首行钉语义已满足 Q16 可感知部分，等价门测锁定确定性；② fade/▲ 涉每帧动画预算，G25/G26 未收口前开新动画面违反“帧成本先行”（G11/G12 排序）；③ display 中 `dim_accent/selection_buttons` 的消费面（选中盒按钮/弱化混合）属渲染几何，未在本刀允许文件内（禁碰 render），强做即越界。
- 去向：G25/G26 后另起刀（sticky 开关 + 消费面装配 + `∝脏行数` bench 锁死；bench 阈值本刀零改动）。

## 6. 性能

- 通知：纯函数 + 调用方事件触发（turn 起止沿/显式开），不进 tick/帧循环 → 零帧成本。
- sticky：走存量 `StickyHeader` 路径；bench 统一句阈值零改动（`scripts/bench-check.sh` 未动）。
