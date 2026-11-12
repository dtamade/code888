# 长期机制第 25 轮（R-B33）：权限操作台 docked 化 + 风险分级 / always 二次确认

## 来源
真 tmux 120×40 + mock provider 触发 `Exec` 确认后，用户提出的形态要求：

- 权限确认**不能是居中模态**：必须紧贴 composer 上方，焦点进入操作台，
  不压暗、不覆盖消息区。
- 通用模态解剖固定为「标题 / 分隔 / 可滚正文 / 分隔 / 居中按钮」，
  标题与按钮不滚，四边闭合，正文右侧有滚动条。
- 界面不出现垃圾文案（“鼠标可点”“原因：”“批准范围：”）；
  scope 只在选中「始终允许」时出现。
- 正文按显示列换行（CJK/tab 安全），最多 8 行；超出滚动：
  PgUp/PgDn/↑↓/滚轮，按钮固定。
- 风险分级：安全 / 敏感 / 危险；危险级隐藏「始终允许」且默认拒绝。
- 「始终允许」二次确认，明示本会话保存范围（Exec 前缀 / 路径 / 工具名）；
  v1 只做本会话，不做项目级持久化。
- 拒绝可填理由并回传模型；不出现“死路”动作文案。

## 四家对照（实现不 `uses` 对照仓）
- **codex** `bottom_pane/approval_overlay.rs`：审批是 **bottom pane overlay**
  （紧贴输入区），不是居中 modal；header 带 Reason/命令/输入，选项含
  session grant；长命令由 overlay 自身裁剪滚动。→ 借 docked 位置与
  “session 范围”语义；拒其 header 里重复 `Reason:` 文案。
- **opencode** `routes/session/permission.tsx`：`PermissionStage =
  "permission" | "reject"`；once/always/reject 选项；`always` 进入独立
  scope 视图；拒绝有独立输入页；`escapeKey="reject"`；未展开时相对底部、
  展开才 Portal。→ 借两阶段（permission/reject）+ always 独立视图；
  拒其展开后全屏 Portal（会覆盖消息）。
- **grok-build** `pager/views/permission_view.rs`：`PermissionFocus =
  Options | FollowupInput | PatternEdit`；选项、追问输入、范围编辑同一
  操作台焦点；`ALLOW_EDITS_SESSION_OPTION_ID` 明示 session 级；bash 命令
  高亮/软换行。→ 借焦点操作台 + session 级范围；拒其多焦点态 v1 全做
  （本轮只做 permission/always/reject 三阶段）。
- **deepseek-harness** `client/ui-approval/ApprovalCard.tsx`：正文是独立
  可滚区（`data-approval-scroll`），动作行固定在滚动区外；Enter=allow、
  Esc=reject；IME composition 守卫；可选 `onAlways` 持久选择；长命令有
  cap/overflow e2e。→ 借“正文滚动、动作固定”解剖与 IME 守卫；拒其
  web-only 组件形态，TUI 用字符网格实现。

**本轮超越四家之处**：显式三档风险（危险级隐藏 always 且默认拒绝）+
always 保存范围在按钮旁预览（选中才出现）+ 正文最多 8 行的固定高度
操作台（四家多为按内容扩张或全屏）。

## 设计契约
1. **布局**：`TTuiLayout.Confirm` 新 rect；高度 = `6 chrome + 可见正文
   （≤8）+ scope 行（仅选中 always）`，布局再按屏幕钳制（保底 1 行
   scrollback）。`Confirm` 紧贴 `Workbench` 顶边；`Hint` 上移；scrollback
   相应缩短；composer 不动；narrow/short 贴 composer 上方。
2. **解剖**：复用 `ModalRenderBox`（标题行、两端分隔、正文侧框、底框；
   本卡不画 `[x]`，右侧放风险 chip）+ `ModalRenderButtons`（居中按钮、
   选中反色、可选 scope 行）。正文逐行填底再写，滚动无残影。
3. **状态**：`TSessionConfirmBox` 增 `Prompt/Stage/Selected/Scroll/
   ScrollMax/PageLines/BodyW/WrappedBody`；`SetConfirmPending` 只在
   新打开时装配（泵每帧重报会重置 stage，真机键路曾因此失效）。
4. **风险**：`crSafe/crSensitive/crDanger`；`Exec` 用 `IsHighRiskCommand`
   判危险，其余写/网络/未知工具为敏感，读/列目录为安全；危险隐藏
   always、默认选拒绝。
5. **范围**：`Exec` 用 `ExecAlwaysKey(命令文本)` 的前缀；写/读用路径；
   其他用工具名；无 input（快照未到）回退工具名，保证 always 入口存在。
   UI 文案固定 `本会话 · <scope>`。
6. **键路**：permission：`←/→`、`Tab/Shift+Tab`、`h/l` 选按钮，
   `Enter` 激活，`y` 允许一次，`a` always，`n` 拒绝，`Esc` 拒绝，
   `↑/↓/PgUp/PgDn` 滚正文；always：`Enter` 保存、`Esc` 取消；
   reject：可打印字符进理由、Backspace、`Enter` 发送、`Esc` 返回。
   不再画 `[y]/[n]`/`Enter=批准` 旧提示。
7. **input 交接**：`runtime.turn` 在调用确认宿主前
   `SetConfirmInput(ACall.Input)`；`runtime.confirmctx` 线程局部登记；
   `TRuntimeBridge.AskConfirm` 在同线程 `TakeConfirmInput`（取走即清空），
   并回落 runtime session 快照。桥 `PollConfirm` 新增 3 参重载带出
   input；`SetConfirmPending` 3 参装配真实正文/scope。

## 改动文件
- 新：`src/code888.tui.session.confirm.types.pas`（风险/阶段/动作/按钮单源）
- 新：`src/code888.tui.session.confirm.prompt.pas`（正文行、scope、风险、
  按显示列换行）
- 新：`src/code888.runtime.confirmctx.pas`（确认 input 线程内交接）
- `src/code888.tui.session.state.pas`：确认盒展示态与阶段/滚动 helper
- `src/code888.tui.session.pas`：`SetConfirmPending` 装配、`ConfirmLines`
  高度/换行/滚动上限、渲染前补建
- `src/code888.tui.session.frame.pas`：docked 操作台渲染（三阶段正文、
  风险 chip、固定按钮/scope）
- `src/code888.tui.session.input.pas`：三阶段键路决策
- `src/code888.tui.session.keyroute.pas`：阶段动作执行
- `src/code888.tui.layout.pas`：`Confirm` rect + 高度/scrollback 联动
- `src/code888.tui.modal.pas`：`ModalRenderBox` 可选关闭键/右文本 +
  `ModalRenderButtons`
- `src/code888.tui.loop.services.pas`：确认只装配一次 + input 传递
- `src/code888.tui.port.pas` / `runtimeport.pas` / `runtimeport.cells.pas`：
  `PollConfirm` 3 参、`TConfirmBox.InputJson`
- `src/code888.runtime.turn.pas`：确认前登记 input
- 测试：`tests/tui/test_session.lpr`（RB33 操作台）、`test_layout.lpr`
  （Confirm rect/scrollback）、`test_loop.lpr`（input 交接）、
  `tests/tui/tuitest.fakeport.pas`、`tests/tui/test_loop.lpr` 桩签名
- `scripts/module-allowlist.txt`：regen（edges=3269 / rows=3264）

## 门测
- `test_tui_session` **253/0**：docked 位置、三按钮、风险 chip、命令正文、
  always 阶段/scope/保存载荷、危险级隐藏 always、拒绝理由载荷、
  20 行正文滚动到尾部、无 input 回落 always。
- `test_layout` **15/0**：`Confirm` 紧贴 workbench、hint 上移、
  scrollback 缩短、无确认空 rect。
- `test_loop` **136/0**：确认 input 线程内交接（登记/取走即清空/覆盖）。
- `check-modules` **PASS**（allowlist body fresh，edges=3269）。

## 真 tmux 证据（120×40，隔离 HOME/workspace，mock provider）
1. 卡片 docked 在 workbench 上方，标题 `确认 · Exec` + 右侧 `敏感`，
   正文 `$ git config user.name tester`，按钮行 `拒绝 允许一次 始终允许`；
   下方 composer 完整可见。
2. `→` 选中 always → 同一卡片出现 scope 行 `本会话 · git`。
3. `Enter` → always 二次确认阶段：标题 `始终允许 · 本会话`、
   `本会话 · git`、按钮 `取消 保存`。
4. `Esc` → 返回 permission 阶段（命令正文/三按钮恢复）。
5. `Enter` → 批准一次，工具执行，会话 `Done.` 并回 Idle。
6. 1200 字符 `git config user.name xxx…`：正文固定 8 行，右侧
   `█` 拇指 + `│` 轨；连按 PgDn 后看到正文尾部，按钮行位置不变。
7. `git config alias.zz '!rm -rf build'`：标题右侧 `危险`，按钮仅
   `拒绝 允许一次`；Enter → 拒绝输入页；输入 `no thanks` + Enter 后
   events 落盘 `user denied: Exec (feedback: no thanks)`（理由回传模型）。

## 观察项 / 后续刀
- 项目级持久 always 未做（v1 明确只做本会话）。
- `/permissions` 驾驶舱（查看/撤销会话内 always）未做。
- 鼠标点击按钮未接（键路完整；四家均以键盘为主）。
- 项目层 denylist 仍未包含 `tools.write_allowlist` / `tools.exec_allowlist`
  （沿用 R-B32 登记，待权限策略裁决）。
- `runtime.confirmctx` 是线程内交接而非正式 `ConfirmAsk` 参数；当前
  12 处 `ConfirmAsk` 接口/桩会因扩参大范围翻动，留待接口统一刀。

## 纪律
不放宽断言/阈值；真 tmux 只写隔离 HOME/workspace；提交用显式文件列表；
`v0.1.0` tag 不动。
