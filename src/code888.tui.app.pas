unit code888.tui.app;

{**
 * M13 S7 — TUI app 层核心：Dispatch 模型（纯函数、无 IO）+ 三区布局 + slash 命令。
 *
 * CONTRACT §4.1：Action → 同步 UI 状态 + Effects；Effect 才调 runtime。
 * 本单元无任何 IO：输入文本、滚动、状态全部是纯状态转换，
 * 门测直接驱动（无终端、无 runtime）。
 *
 * Composer 单行（core TInputState 粘合）；多行编辑器 → P6b 切片（core TInputEditor）。
 * 渲染 → core.tui buffer（S4/S5 管线）；本单元只产状态。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv,   { K67：LowerCase（UI/runtime 双词表归一判定） }
  nextpas.core.text.utils,  { K102：/status 段 token Trim }
  nextpas.core.text.strings,{ K102：StringsSplit 逗号分词 }
  nextpas.core.tui.widget.input,
  code888.version,
  code888.tui.layout,
  code888.tui.slash,
  code888.tui.scrollback;   { 刀 38：TRenderMermaid（render_mermaid 设置状态） }

type
  { S20 todo 条目（WORKBENCH §4：runtime 待办投影；只读展示）。
    刀 22 起状态四态：pending / in_progress / completed / cancelled
    （显式 todo 工具清单；未配对 tool_use 派生回退映射 running/done）。 }
  TTodoItem = record
    Status: string;      { pending / in_progress / completed / cancelled }
    Content: string;
  end;
  TTodoItemArray = array of TTodoItem;

  { 状态条内容：state / budget / session / 逻辑根 + S20 待办投影 +
    M7×D19 刀 3 工作树状态（Workspace 段；'unavailable' 时 Note=error） }
  TTuiStatusInfo = record
    State: string;       { idle / running / confirming / error }
    SessionId: string;
    Root: string;
    TokensUsed: Int64;
    TokensLimit: Int64;
    BudgetPct: Integer;  { 0..100 }
    Todo: TTodoItemArray;
    Workspace: string;       { '' | bound_main | bound_worktree | unavailable }
    WorkspaceActive: string; { bound_worktree 时托管树 id }
    WorkspaceNote: string;   { 绑定失效 note / 恢复失败 error（可为空） }
    TurnStartedAt: Double;   { 刀 40：当前 turn 起点（loop 沿沿沿 latch；
      0 = 无计时。timer 计时段用） }
    CommandSeg: string;      { K103：command 型状态段文本（空=跳过渲染） }
  end;

  { Composer 编辑状态（core TInputState 粘合，含 placeholder 语义） }
  TTuiComposer = record
    Input: TInputState;
    Active: Boolean;
    SlashMode: Boolean;  { 输入 / 时进入 slash 菜单态 }
    Optimizing: Boolean; { S33b：/optimize 运行中（渲染标题态） }
    OptimizeHint: string;{ S33b：优化提示（空参数 / 失败） }
  end;

  { 滚动模式：末尾跟随 vs 固定偏移 }
  TTuiScrollMode = (smFollow, smFixed);

  { 滚动输入流（刀 20，锚 grok-build `input/mouse.rs`）：连续滚动事件（同向
    gap ≤ kScrollGapSec）合并为流，按 16ms cadence 分帧推进（每帧上限 =
    半视口，高速滚轮/触控板惯性不平移）；单事件 ≤1 cadence 落地（跟手）。
    纯状态机：进流（TuiDispatch）+ 推进（TuiAdvanceScroll）都是纯函数。 }
  TTuiScrollStream = record
    Active: Boolean;
    Direction: Integer;      { +1/-1；反向 → 断流重开 }
    Target: Int64;           { 流目标 offset（合并累计；下界 0，上界渲染钳） }
    StartSec: Double;        { 流开始时刻（保留供未来缓动/诊断） }
    LastInputSec: Double;    { 上次滚动输入（gap 断流判定） }
    LastFlushSec: Double;    { 上次推进时刻（cadence 判定） }
    FlushCap: Int64;         { 每帧上限 = max(1, 半视口)；进流时冻结 }
  end;

  TTuiViewState = record
    Mode: TTuiScrollMode;
    Offset: Int64;       { smFixed：视口首行；smFollow：0 = 末尾 }
    Height: Integer;     { scrollback 区行数（布局注入） }
    Width: Integer;      { wrap 宽度（布局注入） }
    ScrollStream: TTuiScrollStream;
  end;

  TTuiMode = (tmNormal, tmSlashMenu, tmSessionPicker);

  { S20：工作台子视图（WORKBENCH §1/§4）——composer 默认；slash 输入 / 进入；
    todo/plan/subagents 由 Tab 切换（切换条 [composer][slash][todo][plan][subagents]） }
  TTuiSubview = (svComposer, svSlash, svTodo, svPlan, svSubagents);

  { 子代理状态（VIEWS.md §3.1） }
  TSubagentStatus = (ssRunning, ssDone, ssFailed);

  { 子代理条目（右栏第 4 面板数据源；T1 后由 runtime 事件流填充） }
  TSubagentInfo = record
    Id: string;         { subagent-<n> }
    Name: string;       { 任务摘要（首行截断） }
    Status: TSubagentStatus;
    TokensUsed: Int64;
    StartedAt: Double;  { 秒；相对时钟 }
    DoneAt: Double;     { 完成/失败时刻（秒；0 = 未知→回退 StartedAt） }
  end;
  TSubagentInfoArray = array of TSubagentInfo;

  { 刀 40：状态行段枚举（可配置 items——锚 grok-build `xai-grok-status-line`
  config.rs StatusLineItem：cwd/model/context/cost/turn-timer/session-name）。
  code888 段集（canonical kebab-case，ParseStatusLineItems 精确匹配）：
  state / session / cwd / ws / budget / timer。
  映射：cwd≈grok cwd（root）、session≈session-name、budget≈context（token
  用量）、timer≈turn-timer（新增；codex StatusIndicatorWidget elapsed 同源）。
  默认 = 刀 40 前既有全套（零回归）。K102 上移至 TTuiState 之前（字段引用）。
  }
  TStatusLineItem = (slState, slSession, slCwd, slWs, slBudget, slTimer, slCommand);
  TStatusLineItemArray = array of TStatusLineItem;

  { 状态行模式（锚 grok StatusLineType：builtin/command/disabled。
    code888 拒绝 command——外进程每刷新拉起属授权/性能/生命周期面，挂账；
    disabled 别名 off/none/hidden 收敛为 'off'（canonical 单拼写）。 }
  TStatusLineMode = (slmBuiltin, slmOff);

  { 右栏面板数据（LAYOUT §4.3：Model/RecentTools/Subagents 派生；只读元信息） }
  TTuiSideExt = record
    Model: string;
    RecentTools: array of string;
    Subagents: TSubagentInfoArray;
  end;

  { 全部 UI 状态（dispatch 的唯一可变面） }
  TTuiState = record
    Model: Pointer;        { TScrollbackModel*（只读投影，由外层注入） }
    View: TTuiViewState;
    Composer: TTuiComposer;
    Status: TTuiStatusInfo;
    Mode: TTuiMode;
    Subview: TTuiSubview;  { S20 激活子视图（Tab 循环切换） }
    SlashFilter: string;   { slash 菜单过滤词 }
    SlashSel: Integer;     { slash 菜单选中索引（0..匹配数-1） }
    SlashItems: array of string;
    Todo: TTodoItemArray;  { S20 待办列表（UpdateStatus 注入） }
    Plan: string;          { 刀 22: 最近 plan 内容（UpdatePlan 注入；''=无） }
    Side: TTuiSideExt;     { 右栏数据源（wide + PanelsVisible 才显示） }
    PanelsVisible: Boolean;{ 右栏开关（auto：wide 判定由布局承担） }
    { K102：状态行运行时态（/status 切换真源；launch 经 ApplyStatusLine 注入
      config 初值；items 空 = 渲染层默认全套兜底） }
    StatusMode: TStatusLineMode;
    StatusItems: TStatusLineItemArray;
    StatusPadding: Integer;        { K108：状态行两侧留白 0..16，锚 grok MAX_PADDING_PER_SIDE }
    FoldExpanded: array of Int64;  { 展开的折叠块索引（S12；滚动焦点 Enter 切换） }
    FoldTree: array of string;    { 树级折叠根 Id 集（S22；摘要行点击展开） }
    ModalRoot: string;            { 对话模态打开的根 Id；空 = 无模态 }
    ModalSel: Integer;            { 模态动作选中索引（0..动作数-1） }
    ModalSearch: string;          { S43 搜索查询串（模态子分支逐字符追加） }
    ModalSearchSel: Integer;      { S43 搜索命中选中索引（0..命中数-1，不回绕） }
    ModalSearchOpen: Boolean;     { S43 搜索子模态开关（仅 ModalRoot<>'' 有意义） }
    ModalDiffOpen: Boolean;       { S44 对比子模态开关（仅 ModalRoot<>'' 有意义） }
    ModalDiffResult: Boolean;     { S44 True=结果视图；False=picker 根选择 }
    ModalDiffSel: Integer;        { S44 picker 选中（RebuildDiffCandidates 唯一真源） }
    ModalDiffResSel: Integer;     { S44 结果视图选中（0..记录数-1，不回绕） }
    RecentOpen: Boolean;          { S24 会话 picker 打开（/resume 无参触发） }
    RecentSel: Integer;           { picker 选中索引（0..列表数-1） }
    RecentFilter: string;         { S26 picker 过滤串（字符键递增；空 = 全量） }
    RenderMermaid: TRenderMermaid; { 刀 38：render_mermaid 设置（/mermaid；默认 auto） }
    { 刀 47：整图折叠的 mermaid 源 key 集（内容指纹 = fence 体源码；
      ToggleMermaidFold 维护 → SetMermaidFoldKeys 注入投影。未持久化：
      resume 后展开（与 /mermaid 设置不同，非配置） }
    MermaidFoldKeys: array of string;
  end;

  { 动作：同步状态转换 + 出队 Effects }
  TTuiAction = (
    taNone,            { 映射未命中（默认） }
    taAppendUser,       { 用户文本入 scrollback（不含 composer） }
    taAppendAgent,      { 流式：assistant 文本入模型 }
    taAppendTool,       { 工具结果入模型 }
    taScrollTop,
    taScrollBottom,     { 回到末尾跟随 }
    taScrollBy,         { 相对滚动（行数） }
    taScrollToRow,      { 绝对定位（行号；S39 树导航/失败跳转） }
    taWrapWidth,        { 终端宽度变化 → 重新布局 }
    taLayout,           { 终端尺寸变化 → 重新布局 }
    taTypeChar,         { composer 输入字符 }
    taBackspace,
    taComposerMove,     { 光标左右 }
    taEnter,            { 提交 composer }
    taCancel,           { 取消当前运行 }
    taEscape,           { Esc：退出 slash 模式 / 清空 composer }
    taTogglePanels,     { 右栏开/关（/panels） }
    taToggleFold,       { 折叠块展开/收起（AArg = 块索引） }
    taSlashNext,        { slash 菜单：下一条（AArg = 匹配总数） }
    taSlashPrev,        { slash 菜单：上一条（AArg = 匹配总数） }
    taSlashTab,         { slash 菜单：Tab 补全选中命令名（AArgStr = 选中名） }
    taSlashCommand,     { 执行 slash 命令（已选定） }
    taSubviewNext,      { S20 切换条：下一个子视图（Tab 循环） }
    taToggleTreeFold,   { 树级折叠切换（AArgStr = 根 Id；S22） }
    taModalOpen,        { 打开对话模态（AArgStr = 根 Id；S22） }
    taModalClose,       { 关闭对话模态 }
    taModalSelNext,     { 模态动作选择：下一条（AArg = 动作数） }
    taModalSelPrev,     { 模态动作选择：上一条（AArg = 动作数） }
    taModalAction       { 执行模态选中动作（AArg = 动作索引；拷贝/导出 IO 在 session 层） },
    taRecentSelNext,    { 会话 picker：下一条（AArg = 列表数） }
    taRecentSelPrev,    { 会话 picker：上一条（AArg = 列表数） }
    taRecentClose,      { 会话 picker：关闭 }
    taRecentAction      { 会话 picker：恢复选中会话（AArg = 选中索引） }
  );

  { Effect：IO 边界（唯一可调 runtime 的出口） }
  TTuiEffectKind = (efNone, efRunRequest, efCancelRun, efListSessions,
    efResumeSession, efNewSession, efContinueRun, efQuit,
    efNeedDirList, efOptimizePrompt, efMermaidSetting, efStatusNote);

  TTuiEffect = record
    Kind: TTuiEffectKind;
    Payload: string;
  end;

const
  { 对话模态动作索引（TREE.md §3.2 动作栏） }
  kModalActCopy = 0;
  kModalActExport = 1;
  kModalActSearch = 2;   { S43：子树搜索（常显） }
  kModalActFold = 3;
  kModalActClose = 4;
  kModalActJumpFail = 5; { S39：定位子树首个失败工具（无失败/单根按尾部连续隐藏，可见时 no-op） }
  kModalActDiff = 6;     { S44：子树对比（RootCount≥2 且当前根含失败才可达（count=7）） }
  kModalActCount = CODE888_TUI_MODAL_ACT_COUNT;

  { 滚动输入流（刀 20，锚 grok-build `input/mouse.rs`）：分帧 cadence 16ms
    （对齐 grok 重绘 cadence 默认）、同向流合并 gap 80ms（对齐 grok
    STREAM_GAP_MS=80）。单源 CODE888_TUI_SCROLL_FRAME/GAP_SEC。 }
  kScrollFrameSec = CODE888_TUI_SCROLL_FRAME_SEC;
  kScrollGapSec = CODE888_TUI_SCROLL_GAP_SEC;

type
  { slash 命令（CONTRACT §4.1：help/new/resume/continue/cancel/quit/status/compact/panels…） }
  TTuiCommand = (tcUnknown, tcHelp, tcNew, tcResume, tcContinue, tcCancel,
    tcQuit, tcStatus, tcCompact, tcPanels, tcOptimize, tcTodo, tcPlan,
    tcMermaid);

{ slash 解析：/name [args] → 命令 + 参数（未知命令返回 tcUnknown） }
function TuiCommandParse(const ALine: string): TTuiCommand;

{ 命令 → slash 菜单项文本 }
function TuiCommandName(ACmd: TTuiCommand): string;

{ 刀 48：剪贴板设置（锚 codex clipboard_copy.rs 路由 + core TClipboard
    Detect。auto = 探测（TERM/tmux/screen → cmOSC52，否则 wl-copy/xclip/…）；
    osc52/external = 显式强制（探测不可靠的环境可手动钉死）；off = 禁用
    （cmNone 静默）。映射 TClipboardMethod 在 session.ApplyClipboard。 }
type
  TClipboardSetting = (csAuto, csOsc52, csExternal, csOff);

{ 解析 canonical 词（'builtin'/'off'；未知/空/大小写不符 → 回退 slmBuiltin，
  fail-safe 默认，对齐 ParseRenderMermaid） }
function ParseStatusLineMode(const AValue: string): TStatusLineMode;

{ 当前模式 → canonical 字符串（'builtin'/'off'） }
function StatusLineModeToStr(AMode: TStatusLineMode): string;

{ 段 → canonical kebab 名（K102：/status 反馈拼装与合法名单提示用） }
function StatusLineItemName(AItem: TStatusLineItem): string;

{ 刀 48：解析 canonical 词（'auto'/'osc52'/'external'/'off'；未知/空/大小写
  不符 → 回退 csAuto fail-safe，对齐 ParseStatusLineMode）。 }
function ParseClipboardSetting(const AValue: string): TClipboardSetting;

{ 当前设置 → canonical 字符串（'auto'/'osc52'/'external'/'off'） }
function ClipboardSettingToStr(ASetting: TClipboardSetting): string;

{ K108：状态行两侧留白钳制 0..16（锚 grok MAX_PADDING_PER_SIDE），缺省 0 }
function ClampStatusPadding(AValue: Integer): Integer;

{ 段清单解析（宽容，锚 grok lenient items：未知/空名跳过不报错）。
  空结果/缺省 → 默认段集（TOML 层面空数组与缺失不可区分）。 }
function ParseStatusLineItems(const AValues: array of string): TStatusLineItemArray;

{ 单段 canonical 精确判定（K102：/status 全未知前置门——与清单解析共用
  同一名单，防漂移）。非 canonical 词 → False。 }
function TryParseStatusLineItem(const AValue: string;
  out AItem: TStatusLineItem): Boolean;

{ AItems 是否含 AItem（顺序无关；渲染/门测共用） }
function HasStatusItem(const AItems: TStatusLineItemArray;
  AItem: TStatusLineItem): Boolean;

{ 默认段集（刀 40 前固定文本；零回归保证） }
function StatusLineItemsDefault: TStatusLineItemArray;

{ 秒 → 紧凑人读（0s / 59s / 1m 3s；timer 段用，与 session.FormatDuration
  同语义；codex fmt_elapsed_compact 到小时——code888 保留既有分粒度） }
function TuiFormatDuration(ASeconds: Int64): string;

{ 状态条文本（默认段集；刀 40 前固定输出，零回归） }
function TuiStatusLine(const AInfo: TTuiStatusInfo): string;

{ 刀 40：按段集顺序拼状态条（可配置 items；timer 段需 ANowSec ≥ 0 且
  AInfo.TurnStartedAt > 0——loop 注入递增时钟，事件驱动，默认不排定时器） }
function TuiStatusLineItems(const AInfo: TTuiStatusInfo;
  const AItems: TStatusLineItemArray; ANowSec: Double = -1): string;

{ 刀 40：turn 计时沿沿沿——running 上升沿 → ATurnStartedAt := ANowSec；
  离开 running → 清 0；维持不变。返回起点是否变化（loop 每快照 tick 调用）。 }
function TuiLatchTurnStart(ARunningNow: Boolean; var ARunningPrev: Boolean;
  ANowSec: Double; var ATurnStartedAt: Double): Boolean;

{ K67：turn 活性判定——runtime 状态机词表（AgentStateToStr：Idle/Preparing/
  Inferring/Executing/…）中非终态即 turn 在飞。此前消费侧写死 ='running'，
  词表中无此值 → 计时锁存/turn 动画为死分支（生产永不触发）。 }
function TuiTurnActive(const AState: string): Boolean;

{ K67：状态行显示词——思考流相位期间覆盖为 'Thinking'（grok-build 活动
  相位锚），其余透传快照态。 }
function TuiEffectiveStateText(const ASnapState: string;
  AThinkingPhase: Boolean): string;

{ 初始状态 }
function TuiStateInit: TTuiState;

{ Dispatch：Action → 同步状态 + Effects（纯函数；无 IO）。
  效果数组最大 4（调用方保证容量）。返回 effect 数。
  ANowSec < 0 = 立即模式（不滚动流，直接改 offset；测试直调/动画禁用）；
  ANowSec >= 0 = 滚动输入流模式（taScrollBy/taScrollToRow 进流，16ms 分帧）。 }
function TuiDispatch(var AState: TTuiState; const AAction: TTuiAction;
  AArg: Int64; const AArgStr: string;
  out AEffects: array of TTuiEffect; ANowSec: Double = -1): Integer;

{ 滚动流推进（刀 20，纯函数）：按 16ms cadence 分帧逼近 Target（半视口/帧
  上限）；剩余 ≤ 1 cadence → 落地。返回 offset 是否变化。loop 每 tick 调；
  流结束（Active=false）后不再推进。 }
function TuiAdvanceScroll(var AState: TTuiState; ANowSec: Double): Boolean;

implementation

function TuiCommandParse(const ALine: string): TTuiCommand;
var
  LName: string;
  LPos: Integer;
begin
  Result := tcUnknown;
  if (System.Length(ALine) = 0) or (ALine[1] <> '/') then
    Exit;
  LPos := 2;
  while (LPos <= System.Length(ALine)) and (ALine[LPos] <> ' ') do
    Inc(LPos);
  LName := System.Copy(ALine, 2, LPos - 2);
  if LName = 'help' then Result := tcHelp
  else if LName = 'new' then Result := tcNew
  else if LName = 'resume' then Result := tcResume
  else if LName = 'continue' then Result := tcContinue
  else if LName = 'cancel' then Result := tcCancel
  else if LName = 'quit' then Result := tcQuit
  else if LName = 'status' then Result := tcStatus
  else if LName = 'compact' then Result := tcCompact
  else if LName = 'panels' then Result := tcPanels
  else if LName = 'optimize' then Result := tcOptimize
  else if LName = 'todo' then Result := tcTodo
  else if LName = 'plan' then Result := tcPlan
  else if LName = 'mermaid' then Result := tcMermaid;
end;

function TuiCommandName(ACmd: TTuiCommand): string;
begin
  case ACmd of
    tcHelp: Result := '/help';
    tcNew: Result := '/new';
    tcResume: Result := '/resume <session>';
    tcContinue: Result := '/continue';
    tcCancel: Result := '/cancel';
    tcQuit: Result := '/quit';
    tcStatus: Result := '/status';
    tcCompact: Result := '/compact';
    tcPanels: Result := '/panels';
    tcOptimize: Result := '/optimize';
    tcTodo: Result := '/todo';
    tcPlan: Result := '/plan';
    tcMermaid: Result := '/mermaid [auto|on|off]';
    else Result := 'unknown';
  end;
end;

function ParseStatusLineMode(const AValue: string): TStatusLineMode;
begin
  if AValue = 'off' then
    Result := slmOff
  else
    Result := slmBuiltin;  { 'builtin' 或任何未知 → 默认（fail-safe） }
end;

function ParseClipboardSetting(const AValue: string): TClipboardSetting;
begin
  if AValue = 'osc52' then
    Result := csOsc52
  else if AValue = 'external' then
    Result := csExternal
  else if AValue = 'off' then
    Result := csOff
  else
    Result := csAuto;  { 'auto' 或任何未知 → 默认（fail-safe） }
end;

function ClipboardSettingToStr(ASetting: TClipboardSetting): string;
begin
  case ASetting of
    csOsc52: Result := 'osc52';
    csExternal: Result := 'external';
    csOff: Result := 'off';
    else Result := 'auto';
  end;
end;

function ClampStatusPadding(AValue: Integer): Integer;
begin
  if AValue < CODE888_STATUS_PADDING_MIN then
    Result := CODE888_STATUS_PADDING_MIN
  else if AValue > CODE888_STATUS_PADDING_MAX then
    Result := CODE888_STATUS_PADDING_MAX
  else
    Result := AValue;
end;

function StatusLineModeToStr(AMode: TStatusLineMode): string;
begin
  if AMode = slmOff then
    Result := 'off'
  else
    Result := 'builtin';
end;

function StatusLineItemName(AItem: TStatusLineItem): string;
begin
  case AItem of
    slState:   Result := 'state';
    slSession: Result := 'session';
    slCwd:     Result := 'cwd';
    slWs:      Result := 'ws';
    slBudget:  Result := 'budget';
    slTimer:   Result := 'timer';
    else       Result := 'command';
  end;
end;

function TryParseStatusLineItem(const AValue: string;
  out AItem: TStatusLineItem): Boolean;
begin
  { canonical 精确匹配纪律（grok ascii_case_insensitive 拒，刀 40 裁决） }
  if AValue = 'state' then
    AItem := slState
  else if AValue = 'session' then
    AItem := slSession
  else if AValue = 'cwd' then
    AItem := slCwd
  else if AValue = 'ws' then
    AItem := slWs
  else if AValue = 'budget' then
    AItem := slBudget
  else if AValue = 'timer' then
    AItem := slTimer
  else if AValue = 'command' then
    AItem := slCommand
  else
    Exit(False);
  Result := True;
end;

function ParseStatusLineItems(const AValues: array of string): TStatusLineItemArray;
var
  I: Integer;
  L: string;
  LParsed: TStatusLineItem;
  procedure Add(AItem: TStatusLineItem);
  begin
    SetLength(Result, System.Length(Result) + 1);
    Result[High(Result)] := AItem;
  end;
begin
  Result := nil;
  for I := 0 to High(AValues) do
  begin
    L := AValues[I];
    if TryParseStatusLineItem(L, LParsed) then
      Add(LParsed);
    { 未知/空段名：宽容跳过（锚 grok lenient items，不报错） }
  end;
  if System.Length(Result) = 0 then
    Result := StatusLineItemsDefault;   { 空/缺省 → 默认集 }
end;

function HasStatusItem(const AItems: TStatusLineItemArray;
  AItem: TStatusLineItem): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(AItems) do
    if AItems[I] = AItem then
      Exit(True);
  Result := False;
end;

function StatusLineItemsDefault: TStatusLineItemArray;
begin
  SetLength(Result, 5);
  Result[0] := slState;
  Result[1] := slSession;
  Result[2] := slCwd;
  Result[3] := slWs;
  Result[4] := slBudget;
end;

function TuiFormatDuration(ASeconds: Int64): string;
begin
  if ASeconds >= 60 then
    Result := IntToStr(ASeconds div 60) + 'm ' + IntToStr(ASeconds mod 60) + 's'
  else
    Result := IntToStr(ASeconds) + 's';
end;

{ 按段集顺序拼状态条：state / session / cwd(root) / ws(工作树+note) / budget /
  timer。空数据段跳过；段间单空格（与刀 40 前固定文本逐字节一致——
  默认段集下零回归）。AItems 空（未配置/默认）→ 默认段集（锚 grok
  items 缺省 → DEFAULT_ITEMS）。 }
function TuiStatusLineItems(const AInfo: TTuiStatusInfo;
  const AItems: TStatusLineItemArray; ANowSec: Double): string;
var
  I: Integer;
  LItem: TStatusLineItem;
  LSeg: string;
  LItems: TStatusLineItemArray;
begin
  Result := '';
  if System.Length(AItems) = 0 then
    LItems := StatusLineItemsDefault
  else
    LItems := AItems;
  for I := 0 to High(LItems) do
  begin
    LSeg := '';
    LItem := LItems[I];
    case LItem of
      slState:
        LSeg := '[' + AInfo.State + ']';
      slSession:
        if AInfo.SessionId <> '' then
          LSeg := 'session=' + AInfo.SessionId;
      slCwd:
        if AInfo.Root <> '' then
          LSeg := 'root=' + AInfo.Root;
      slWs:
        begin
          { M7×D19 刀 3：工作树状态段——绑定态显示 active 托管树；恢复失败
            显示 unavailable（note 拼接，渲染层宽度截断兜底） }
          if AInfo.Workspace = 'bound_worktree' then
          begin
            LSeg := 'ws=bound_worktree';
            if AInfo.WorkspaceActive <> '' then
              LSeg := LSeg + ' active=' + AInfo.WorkspaceActive;
          end
          else if AInfo.Workspace = 'bound_main' then
            LSeg := 'ws=bound_main'
          else if AInfo.Workspace = 'unavailable' then
            LSeg := 'ws=unavailable';
          if AInfo.WorkspaceNote <> '' then
            LSeg := LSeg + ' | ' + AInfo.WorkspaceNote;
        end;
      slBudget:
        if AInfo.TokensLimit > 0 then
          LSeg := 'budget=' + IntToStr(AInfo.TokensUsed) + '/' +
            IntToStr(AInfo.TokensLimit);
      slTimer:
        if (ANowSec >= 0) and (AInfo.TurnStartedAt > 0) then
          LSeg := 'timer=' + TuiFormatDuration(
            Trunc(ANowSec - AInfo.TurnStartedAt));
      slCommand:
        if AInfo.CommandSeg <> '' then
          LSeg := AInfo.CommandSeg;
    end;
    if LSeg <> '' then
    begin
      if Result <> '' then
        Result := Result + ' ';
      Result := Result + LSeg;
    end;
  end;
end;

function TuiStatusLine(const AInfo: TTuiStatusInfo): string;
begin
  Result := TuiStatusLineItems(AInfo, StatusLineItemsDefault, -1);
end;

function TuiLatchTurnStart(ARunningNow: Boolean; var ARunningPrev: Boolean;
  ANowSec: Double; var ATurnStartedAt: Double): Boolean;
begin
  Result := False;
  if ARunningNow then
  begin
    if not ARunningPrev then
    begin
      ATurnStartedAt := ANowSec;   { running 上升沿：记起点 }
      Result := True;
    end;
    ARunningPrev := True;
  end
  else
  begin
    if ARunningPrev then
    begin
      ATurnStartedAt := 0;         { 离开 running：清计时 }
      Result := True;
    end;
    ARunningPrev := False;
  end;
end;

{ K67：非终态即 turn 在飞。K76：UI 初始化词已并入 runtime 词表
  （TuiStateInit 发 'Idle'，写侧单源）；大小写归一保留 = 旧档/回放的
  永久读侧容忍（两拼写均判，不臆造第三种词） }
function TuiTurnActive(const AState: string): Boolean;
var
  LS: string;
begin
  LS := LowerCase(AState);
  Result := (LS <> '') and
    (LS <> 'idle') and
    (LS <> 'cancelled') and
    (LS <> 'failed') and
    (LS <> 'pausedworkspace');
end;

{ K67：思考流相位覆盖显示词，其余透传 }
function TuiEffectiveStateText(const ASnapState: string;
  AThinkingPhase: Boolean): string;
begin
  if AThinkingPhase then
    Result := 'Thinking'
  else
    Result := ASnapState;
end;

function TuiStateInit: TTuiState;
begin
  Result := Default(TTuiState);
  Result.View.Mode := smFollow;
  Result.Composer.Input := TInputState.Empty;
  Result.Composer.Active := True;
  Result.Subview := svComposer;
  Result.Mode := tmNormal;
  { K76：写侧单源——并入 runtime 词表（AgentStateToStr 'Idle'）；
    读侧容忍见 TuiTurnActive }
  Result.Status.State := 'Idle';
  Result.PanelsVisible := True;
  { K102：状态行运行时态初值——builtin + 空 items（渲染层默认全套兜底；
    launch 随后按 config 注入覆盖） }
  Result.StatusMode := slmBuiltin;
  Result.StatusPadding := 0;
end;

{ 滚动输入流：开流/合并（纯函数；TuiDispatch 滚动分支用，ANowSec >= 0）。
  同向连续（gap ≤ kScrollGapSec）→ 合并累计 Target；反向/gap 超限/无流 → 开新流。
  单事件增量 ≤ 半视口时开流即 1 cadence 内落地（跟手）。 }
procedure ScrollStreamPush(var AState: TTuiState; ADelta: Int64;
  ANowSec: Double);
var
  LDir, LCap: Int64;
begin
  with AState.View do
  begin
    Mode := smFixed;
    if ADelta = 0 then
      Exit;
    if ADelta < 0 then
      LDir := -1
    else
      LDir := 1;
    LCap := Height div 2;
    if LCap < 1 then
      LCap := 1;
    if (not ScrollStream.Active) or (ScrollStream.Direction <> LDir) or
       (ANowSec - ScrollStream.LastInputSec > kScrollGapSec) then
    begin
      ScrollStream.Active := True;
      ScrollStream.Direction := LDir;
      ScrollStream.Target := Offset + ADelta;
      if ScrollStream.Target < 0 then
        ScrollStream.Target := 0;
      ScrollStream.StartSec := ANowSec;
      ScrollStream.LastInputSec := ANowSec;
      ScrollStream.LastFlushSec := ANowSec;
      ScrollStream.FlushCap := LCap;
    end
    else
    begin
      { 同向连续：累计到流目标（不动 Offset——分帧推进在 TuiAdvanceScroll）}
      ScrollStream.Target := ScrollStream.Target + ADelta;
      if ScrollStream.Target < 0 then
        ScrollStream.Target := 0;
      ScrollStream.LastInputSec := ANowSec;
    end;
  end;
end;

{ 滚动流推进（纯函数）：按 16ms cadence 分帧逼近 Target，每帧上限 =
  FlushCap（半视口，高速滚轮不平移）；剩余 ≤ 1 cadence → 直接落地；
  慢 tick（elapsed 大）→ 多帧合并推进，天然降级不卡顿。
  返回 offset 是否变化（调用方据此触发重渲）。 }
function TuiAdvanceScroll(var AState: TTuiState; ANowSec: Double): Boolean;
var
  LDist, LStep, LNeedFrames: Int64;
  LElapsed, LFrames: Double;
begin
  Result := False;
  with AState.View do
  begin
    if not ScrollStream.Active then
      Exit;
    LDist := ScrollStream.Target - Offset;
    if LDist = 0 then
    begin
      ScrollStream.Active := False;
      Exit;
    end;
    if ANowSec < ScrollStream.LastFlushSec then
      Exit;  { 时间回退（防御）}
    LElapsed := ANowSec - ScrollStream.LastFlushSec;
    LFrames := LElapsed / kScrollFrameSec;
    LNeedFrames := (Abs(LDist) + ScrollStream.FlushCap - 1) div ScrollStream.FlushCap;
    if LFrames >= LNeedFrames then
    begin
      { 剩余 ≤ 1 cadence（或已超时）→ 直接落地 }
      Offset := ScrollStream.Target;
      ScrollStream.Active := False;
      Result := True;
      Exit;
    end;
    if LFrames >= 1 then
    begin
      LStep := Round(ScrollStream.FlushCap * LFrames);
      if LDist < 0 then
        LStep := -LStep;
      if Abs(LStep) >= Abs(LDist) then
      begin
        Offset := ScrollStream.Target;
        ScrollStream.Active := False;
      end
      else
      begin
        Offset := Offset + LStep;
        ScrollStream.LastFlushSec := ScrollStream.LastFlushSec +
          LFrames * kScrollFrameSec;
      end;
      Result := True;
    end;
  end;
end;

function TuiDispatch(var AState: TTuiState; const AAction: TTuiAction;
  AArg: Int64; const AArgStr: string;
  out AEffects: array of TTuiEffect; ANowSec: Double = -1): Integer;

  procedure Push(const AKind: TTuiEffectKind; const APayload: string);
  begin
    if Result < System.Length(AEffects) then
    begin
      AEffects[Result].Kind := AKind;
      AEffects[Result].Payload := APayload;
    end;
    Inc(Result);
  end;

  { S27：slash 命令统一执行点（Enter 提交 / 菜单选定共用） }
  procedure SlashPush(const ACmd: string; out AKeepMenu: Boolean);
  var
    LArg: string;
    LToks: TStringArray;
    LItems: TStatusLineItemArray;
    LParsedTok: TStatusLineItem;
    LNames: string;
    LValid: Boolean;
    LI2: Integer;
  begin
    AKeepMenu := False;
    case TuiCommandParse(ACmd) of
      tcQuit: Push(efQuit, '');
      tcStatus:
        { K102：状态行运行时切换（挂账「交互 toggle」清偿；无参切换范式
          对齐刀 38 /mermaid）。会话唯一真源=AState.StatusMode/Items；
          反馈经 efStatusNote → loop SetCopyHint 状态行前插段。旧「无参=
          RequestStatus 刷新」退役：可见性切换后快照数据即时在屏，刷新由
          既有快照推送承担。段集宽容解析复用刀 40 ParseStatusLineItems；
          全未知保持现段集并回合法名单。 }
        begin
          LArg := System.Copy(ACmd, 8, MaxInt);
          while (System.Length(LArg) > 0) and (LArg[1] = ' ') do
            System.Delete(LArg, 1, 1);
          if LArg = '' then
          begin
            if AState.StatusMode = slmBuiltin then
            begin
              AState.StatusMode := slmOff;
              Push(efStatusNote, 'status line off');
            end
            else
            begin
              AState.StatusMode := slmBuiltin;
              Push(efStatusNote, 'status line on');
            end;
          end
          else if LArg = 'off' then
          begin
            AState.StatusMode := slmOff;
            Push(efStatusNote, 'status line off');
          end
          else if (LArg = 'on') or (LArg = 'builtin') then
          begin
            AState.StatusMode := slmBuiltin;
            Push(efStatusNote, 'status line on');
          end
          else
          begin
            LToks := StringsSplit(LArg, ',', True);
            for LI2 := 0 to System.Length(LToks) - 1 do
              LToks[LI2] := Trim(LToks[LI2]);
            { 全未知前置门：清单解析对空结果有「默认全套」兜底（刀 40 TOML 语义），不能当无效信号——有效性以单 token 判定为准 }
            LValid := False;
            for LI2 := 0 to System.Length(LToks) - 1 do
              if TryParseStatusLineItem(LToks[LI2], LParsedTok) then
                LValid := True;
            if LValid then
            begin
              LItems := ParseStatusLineItems(LToks);
              AState.StatusMode := slmBuiltin;
              AState.StatusItems := LItems;
              LNames := '';
              for LI2 := 0 to System.Length(LItems) - 1 do
              begin
                if LI2 > 0 then
                  LNames := LNames + ' ';
                LNames := LNames + StatusLineItemName(LItems[LI2]);
              end;
              Push(efStatusNote, 'status: ' + LNames);
            end
            else
              Push(efStatusNote, 'status: unknown segment(s) — state|' +
                'session|cwd|ws|budget|timer|command');
          end;
        end;
      tcResume:
        { S24：`/resume`（无参）→ 会话 picker；带参直接恢复 }
        if System.Copy(ACmd, 9, MaxInt) = '' then
          Push(efListSessions, '')
        else
          Push(efResumeSession, System.Copy(ACmd, 9, MaxInt));
      tcContinue: Push(efContinueRun, '');
      tcNew: Push(efNewSession, '');
      tcCancel: Push(efCancelRun, '');
      tcOptimize:
        { S33b：参数 = 被优化文本（剥 '/optimize' 前缀）；空 → 仅提示 }
        begin
          LArg := System.Copy(ACmd, 10, MaxInt);
          while (System.Length(LArg) > 0) and (LArg[1] = ' ') do
            System.Delete(LArg, 1, 1);
          if LArg = '' then
            AState.Composer.OptimizeHint := '优化先输入内容'
          else
          begin
            AState.Composer.Optimizing := True;
            AState.Composer.OptimizeHint := '';
            Push(efOptimizePrompt, LArg);
          end;
        end;
      tcCompact:
        { S37：一键折叠全部（S12 折叠语义；清展开集 = 全部收起） }
        AState.FoldExpanded := nil;
      tcPanels: AState.PanelsVisible := not AState.PanelsVisible;
      tcTodo: AState.Subview := svTodo;   { 刀 22: /todo 直达待办视图 }
      tcPlan: AState.Subview := svPlan;   { 刀 22: /plan 直达计划视图 }
      tcMermaid:
        { 刀 38：/mermaid [auto|on|off]——render_mermaid 设置（锚 grok
          settings `[ui].render_mermaid` 枚举 auto/on/off）。无参 = auto↔off
          切换（on ≡ auto 显示同效，循环经 on 无感知收益）；带参显式三值。
          reducer 改状态即时生效（后续投影随新设置）；efMermaidSetting 触发
          既有块重投影（off 去 affordance 行）。 }
        begin
          LArg := System.Copy(ACmd, 9, MaxInt);
          while (System.Length(LArg) > 0) and (LArg[1] = ' ') do
            System.Delete(LArg, 1, 1);
          if LArg = '' then
          begin
            if AState.RenderMermaid = rmAuto then
              AState.RenderMermaid := rmOff
            else
              AState.RenderMermaid := rmAuto;
          end
          else
            AState.RenderMermaid := ParseRenderMermaid(LArg);
          Push(efMermaidSetting, RenderMermaidToStr(AState.RenderMermaid));
        end;
      tcHelp:
        { S37：打开命令菜单（slash 菜单即帮助中心；保持菜单态不清空） }
        begin
          AKeepMenu := True;
          AState.Composer.Input := TInputState.Empty;
          AState.Composer.Input.InsertStr('/');
          AState.SlashFilter := '';
          AState.Composer.SlashMode := True;
          AState.Mode := tmSlashMenu;
        end;
    end;
  end;

var
  LFound: Boolean;
  LI: Integer;
  LKeepMenu: Boolean;

begin
  LFound := False;
  LI := 0;
  Result := 0;
  case AAction of
    taAppendUser, taAppendAgent, taAppendTool:
      begin
        { 内容到达 → 保持末尾跟随；follow 模式无需重定位 }
      end;
    taScrollTop:
      begin
        { 立即动作必须断流：否则流激活中途回顶，下个 tick 会继续
          推进旧流目标，画面自走（刀 20 正确性） }
        AState.View.ScrollStream.Active := False;
        AState.View.Mode := smFixed;
        AState.View.Offset := 0;
      end;
    taScrollBottom:
      begin
        AState.View.ScrollStream.Active := False;
        AState.View.Mode := smFollow;
        AState.View.Offset := 0;
      end;
    taScrollBy:
      begin
        if AArg <> 0 then
        begin
          if ANowSec < 0 then
          begin
            { 立即模式（动画禁用/测试直调）：保持历史语义 }
            AState.View.ScrollStream.Active := False;
            AState.View.Mode := smFixed;
            if AState.View.Offset + AArg < 0 then
              AState.View.Offset := 0
            else
              Inc(AState.View.Offset, AArg);
          end
          else
            ScrollStreamPush(AState, AArg, ANowSec);
        end;
      end;
    taScrollToRow:
      begin
        { S39 绝对定位：smFixed + 行号（负数 → 顶；上界由渲染层
          ViewRow0 钳到 LMax——与 taScrollBy 同语义，dispatch 不越权） }
        if ANowSec < 0 then
        begin
          AState.View.ScrollStream.Active := False;
          AState.View.Mode := smFixed;
          if AArg < 0 then
            AState.View.Offset := 0
          else
            AState.View.Offset := AArg;
        end
        else
        begin
          { 滚动流模式：以当前 offset 为基准的相对增量进流（同一状态机）}
          if AArg < 0 then
            ScrollStreamPush(AState, -AState.View.Offset, ANowSec)
          else
            ScrollStreamPush(AState, AArg - AState.View.Offset, ANowSec);
        end;
      end;
    taWrapWidth:
      begin
        if AArg > 0 then
          AState.View.Width := AArg;
      end;
    taLayout:
      begin
        if AArg > 0 then
          AState.View.Height := AArg;
      end;
    taTypeChar:
      begin
        if AArgStr = '/' then
        begin
          AState.Composer.Input.InsertStr(AArgStr);
          AState.Composer.SlashMode := True;
          AState.Mode := tmSlashMenu;
        end
        else if AState.Composer.SlashMode then
        begin
          AState.Composer.Input.InsertStr(AArgStr);
          if AArgStr = ' ' then
            AState.Mode := tmNormal
          else
          begin
            AState.SlashFilter := AState.SlashFilter + AArgStr;
            AState.SlashSel := 0;
          end;
        end
        else
          AState.Composer.Input.InsertStr(AArgStr);
      end;
    taBackspace:
      begin
        AState.Composer.Input.DeleteBack;
        if AState.Composer.SlashMode then
        begin
          if System.Length(AState.Composer.Input.Text) = 0 then
          begin
            AState.Composer.SlashMode := False;
            AState.Mode := tmNormal;
            AState.SlashFilter := '';
          end
          else if System.Length(AState.SlashFilter) > 0 then
          begin
            System.Delete(AState.SlashFilter, System.Length(AState.SlashFilter), 1);
            AState.SlashSel := 0;
          end;
        end;
      end;
    taComposerMove:
      begin
        if AArg < 0 then
          AState.Composer.Input.MoveLeft
        else
          AState.Composer.Input.MoveRight;
      end;
    taEnter:
      begin
        if AState.Mode = tmSlashMenu then
        begin
          { S27：菜单态 Enter 执行已选命令（空 filter 退菜单）；
            S33b：用户直接键入带参整行（'/optimize 文本'）→ 整行执行，
            不丢参数（'/optimize' == Text 时才走纯命令语义） }
          AState.Mode := tmNormal;
          if AState.SlashFilter <> '' then
          begin
            if AState.Composer.Input.Text = '/' + AState.SlashFilter then
              SlashPush('/' + AState.SlashFilter, LKeepMenu)
            else
              SlashPush(AState.Composer.Input.Text, LKeepMenu);
          end;
          AState.SlashFilter := '';
          AState.Composer.Input := TInputState.Empty;
        end
        else if AState.Composer.SlashMode then
        begin
          AState.Composer.SlashMode := False;
          AState.Mode := tmNormal;
          { 直输 Enter：带完整文本（含参数）执行——`/optimize 帮我…`、
            `/resume 42` 等带参命令生效；菜单态 Enter 走上一分支（已选命令名） }
          SlashPush(AState.Composer.Input.Text, LKeepMenu);
          AState.SlashFilter := '';
          AState.Composer.Input := TInputState.Empty;
        end
        else if AState.Composer.Input.Text <> '' then
        begin
          Push(efRunRequest, AState.Composer.Input.Text);
          AState.Composer.Input := TInputState.Empty;
        end;
      end;
    taCancel:
      Push(efCancelRun, '');
    taEscape:
      begin
        if AState.Composer.SlashMode then
        begin
          AState.Composer.SlashMode := False;
          AState.Mode := tmNormal;
        end;
        AState.Composer.Input := TInputState.Empty;
        if AState.Subview <> svComposer then
          AState.Subview := svComposer;
      end;
    taTogglePanels:
      AState.PanelsVisible := not AState.PanelsVisible;
    taToggleFold:
      if AArg >= 0 then
      begin
        LFound := False;
        for LI := 0 to System.Length(AState.FoldExpanded) - 1 do
          if AState.FoldExpanded[LI] = AArg then
          begin
            System.Delete(AState.FoldExpanded, LI, 1);
            LFound := True;
            Break;
          end;
        if not LFound then
        begin
          System.SetLength(AState.FoldExpanded,
            System.Length(AState.FoldExpanded) + 1);
          AState.FoldExpanded[System.Length(AState.FoldExpanded) - 1] := AArg;
        end;
      end;
    taSlashNext:
      if AArg > 0 then
        AState.SlashSel := (AState.SlashSel + 1) mod AArg;
    taSlashPrev:
      if AArg > 0 then
        AState.SlashSel := (AState.SlashSel + AArg - 1) mod AArg;
    taSlashTab:
      if AArgStr <> '' then
        AState.SlashFilter := AArgStr;
    taSubviewNext:
      if AState.Subview = High(TTuiSubview) then
        AState.Subview := Low(TTuiSubview)
      else
        AState.Subview := Succ(AState.Subview);
    taSlashCommand:
      begin
        SlashPush(AArgStr, LKeepMenu);
        if not LKeepMenu then
        begin
          AState.Composer.Input := TInputState.Empty;
          AState.Composer.SlashMode := False;
          AState.Mode := tmNormal;
        end;
      end;
    taToggleTreeFold:
      if AArgStr <> '' then
      begin
        LFound := False;
        for LI := 0 to System.Length(AState.FoldTree) - 1 do
          if AState.FoldTree[LI] = AArgStr then
          begin
            System.Delete(AState.FoldTree, LI, 1);
            LFound := True;
            Break;
          end;
        if not LFound then
        begin
          System.SetLength(AState.FoldTree, System.Length(AState.FoldTree) + 1);
          AState.FoldTree[System.Length(AState.FoldTree) - 1] := AArgStr;
        end;
      end;
    taModalOpen:
      if AArgStr <> '' then
      begin
        AState.ModalRoot := AArgStr;
        AState.ModalSel := 0;
        AState.ModalSearch := '';
        AState.ModalSearchSel := 0;
        AState.ModalSearchOpen := False;
        AState.ModalDiffOpen := False;
        AState.ModalDiffResult := False;
        AState.ModalDiffSel := 0;
        AState.ModalDiffResSel := 0;
      end;
    taModalClose:
      begin
        AState.ModalRoot := '';
        AState.ModalSearch := '';
        AState.ModalSearchSel := 0;
        AState.ModalSearchOpen := False;
        AState.ModalDiffOpen := False;
        AState.ModalDiffResult := False;
        AState.ModalDiffSel := 0;
        AState.ModalDiffResSel := 0;
      end;
    taRecentSelNext:
      { 不回绕：默认选中第一个有历史会话（S31），回绕会把它环回空会话 }
      if (AArg > 0) and (AState.RecentSel < AArg - 1) then
        Inc(AState.RecentSel);
    taRecentSelPrev:
      if (AArg > 0) and (AState.RecentSel > 0) then
        Dec(AState.RecentSel);
    taRecentClose:
      AState.RecentOpen := False;
    taRecentAction:
      begin
        { 恢复选中会话：效果出队（efResumeSession + id），随后关闭 picker }
        if AArgStr <> '' then
        begin
          AState.RecentOpen := False;
          Push(efResumeSession, AArgStr);
        end;
      end;
    taModalSelNext:
      if AArg > 0 then
        AState.ModalSel := (AState.ModalSel + 1) mod AArg;
    taModalSelPrev:
      if AArg > 0 then
        AState.ModalSel := (AState.ModalSel + AArg - 1) mod AArg;
    taModalAction:
      begin
        { 0 拷贝 / 1 导出：IO 载荷在 session 层完成（这里只切纯状态） }
        if AArg = kModalActCopy then
          Exit(0)
        else if AArg = kModalActExport then
          Exit(0)
        else if AArg = kModalActSearch then
        begin
          { S43：进入搜索子模态（清查询；命中实时派生） }
          if AState.ModalRoot <> '' then
          begin
            AState.ModalSearchOpen := True;
            AState.ModalSearch := '';
            AState.ModalSearchSel := 0;
          end;
        end
        else if AArg = kModalActFold then
        begin
          { 折叠开关：按根 Id 切换（与 taToggleTreeFold 同语义） }
          if AState.ModalRoot <> '' then
          begin
            LFound := False;
            for LI := 0 to System.Length(AState.FoldTree) - 1 do
              if AState.FoldTree[LI] = AState.ModalRoot then
              begin
                System.Delete(AState.FoldTree, LI, 1);
                LFound := True;
                Break;
              end;
            if not LFound then
            begin
              System.SetLength(AState.FoldTree, System.Length(AState.FoldTree) + 1);
              AState.FoldTree[System.Length(AState.FoldTree) - 1] := AState.ModalRoot;
            end;
          end;
        end
        else if AArg = kModalActClose then
          begin
            AState.ModalRoot := '';
            AState.ModalSearch := '';
            AState.ModalSearchSel := 0;
            AState.ModalSearchOpen := False;
            AState.ModalDiffOpen := False;
            AState.ModalDiffResult := False;
            AState.ModalDiffSel := 0;
            AState.ModalDiffResSel := 0;
          end
        else if AArg = kModalActDiff then
        begin
          { S44：进入对比子模态（picker 根选择；候选在 session 分发后重建） }
          if AState.ModalRoot <> '' then
          begin
            AState.ModalSearchOpen := False;
            AState.ModalSearch := '';
            AState.ModalSearchSel := 0;
            AState.ModalDiffOpen := True;
            AState.ModalDiffResult := False;
            AState.ModalDiffSel := 0;   { 兜底；RebuildDiffCandidates 为唯一真源 }
            AState.ModalDiffResSel := 0;
          end;
        end;
      end;
  end;
end;

end.
