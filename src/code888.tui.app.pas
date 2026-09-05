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
  nextpas.core.text.conv,
  nextpas.core.text.utils,
  nextpas.core.text.strings,
  nextpas.core.tui.widget.input,
  code888.version,
  code888.tui.layout,
  code888.tui.slash,
  code888.tui.scrollback,
  code888.tui.scrollback.types,
  code888.tui.app.status,
  code888.tui.app.view;

type
  { S20 todo 条目（WORKBENCH §4：runtime 待办投影；只读展示）。
    刀 22 起状态四态：pending / in_progress / completed / cancelled
    （显式 todo 工具清单；未配对 tool_use 派生回退映射 running/done）。
    B2 起优先级三档：high / medium / low（缺省 medium；锚 grok TodoPriority）。 }
  TTodoItem = record
    Status: string;      { pending / in_progress / completed / cancelled }
    Content: string;
    Priority: string;    { high / medium / low }
  end;
  TTodoItemArray = array of TTodoItem;

  { Re-export: 状态条与视图域已拆分至子单元（零拷贝复用） }
  TTuiStatusInfo = code888.tui.app.status.TTuiStatusInfo;
  TStatusLineItem = code888.tui.app.status.TStatusLineItem;
  TStatusLineItemArray = code888.tui.app.status.TStatusLineItemArray;
  TStatusLineMode = code888.tui.app.status.TStatusLineMode;
  TClipboardSetting = code888.tui.app.status.TClipboardSetting;
  TTuiScrollMode = code888.tui.app.view.TTuiScrollMode;
  TTuiScrollStream = code888.tui.app.view.TTuiScrollStream;
  TTuiViewState = code888.tui.app.view.TTuiViewState;

  { Composer 编辑状态（core TInputState 粘合，含 placeholder 语义） }
  TTuiComposer = record
    Input: TInputState;
    Active: Boolean;
    SlashMode: Boolean;  { 输入 / 时进入 slash 菜单态 }
    Optimizing: Boolean; { S33b：/optimize 运行中（渲染标题态） }
    OptimizeHint: string;{ S33b：优化提示（空参数 / 失败） }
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
  默认 = 刀 40 前既有全套（零回归）。 }

  { 右栏面板数据（LAYOUT §4.3：Model/RecentTools/Subagents 派生；只读元信息） }
  TTuiSideExt = record
    Model: string;
    RecentTools: array of string;
    Subagents: TSubagentInfoArray;
  end;

  { 分组子状态：按职责聚合，降低 TTuiState 顶层字段簇数量 }
  TTuiSlashState = record
    Filter: string;
    Sel: Integer;
    Items: array of string;
  end;
  TTuiFoldState = record
    Expanded: array of Int64;
    Tree: array of string;
  end;
  TTuiModalState = record
    Root: string;
    Sel: Integer;
    Search: string;
    SearchSel: Integer;
    SearchOpen: Boolean;
    DiffOpen: Boolean;
    DiffResult: Boolean;
    DiffSel: Integer;
    DiffResSel: Integer;
  end;
  TTuiRecentState = record
    Open: Boolean;
    Sel: Integer;
    Filter: string;
  end;
  TTuiMermaidState = record
    Render: TRenderMermaid;
    FoldKeys: array of string;
  end;
  TTuiStatusLineState = record
    Mode: TStatusLineMode;
    Items: TStatusLineItemArray;
    Padding: Integer;
  end;

  { 全部 UI 状态（dispatch 的唯一可变面；分组后顶层字段簇精简） }
  TTuiState = record
    Model: Pointer;
    View: TTuiViewState;
    Composer: TTuiComposer;
    Status: TTuiStatusInfo;
    Mode: TTuiMode;
    Subview: TTuiSubview;
    Slash: TTuiSlashState;
    Todo: TTodoItemArray;
    Plan: string;
    Side: TTuiSideExt;
    PanelsVisible: Boolean;
    StatusLine: TTuiStatusLineState;
    Fold: TTuiFoldState;
    Modal: TTuiModalState;
    Recent: TTuiRecentState;
    Mermaid: TTuiMermaidState;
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
    efNeedDirList, efOptimizePrompt, efMermaidSetting, efStatusNote,
    { B3a：confirm 应答（Payload 'approve' = 批准，其余 = 拒绝；末位追加，
      既有序号不动） }
    efAnswerConfirm);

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

{ 薄门面：状态域实现已下沉至 code888.tui.app.status（零拷贝复用） }
function ParseStatusLineMode(const AValue: string): TStatusLineMode;
begin
  Result := code888.tui.app.status.ParseStatusLineMode(AValue);
end;

function ParseClipboardSetting(const AValue: string): TClipboardSetting;
begin
  Result := code888.tui.app.status.ParseClipboardSetting(AValue);
end;

function ClipboardSettingToStr(ASetting: TClipboardSetting): string;
begin
  Result := code888.tui.app.status.ClipboardSettingToStr(ASetting);
end;

function ClampStatusPadding(AValue: Integer): Integer;
begin
  Result := code888.tui.app.status.ClampStatusPadding(AValue);
end;

function StatusLineModeToStr(AMode: TStatusLineMode): string;
begin
  Result := code888.tui.app.status.StatusLineModeToStr(AMode);
end;

function StatusLineItemName(AItem: TStatusLineItem): string;
begin
  Result := code888.tui.app.status.StatusLineItemName(AItem);
end;

function TryParseStatusLineItem(const AValue: string;
  out AItem: TStatusLineItem): Boolean;
begin
  Result := code888.tui.app.status.TryParseStatusLineItem(AValue, AItem);
end;

function ParseStatusLineItems(const AValues: array of string): TStatusLineItemArray;
begin
  Result := code888.tui.app.status.ParseStatusLineItems(AValues);
end;

function HasStatusItem(const AItems: TStatusLineItemArray;
  AItem: TStatusLineItem): Boolean;
begin
  Result := code888.tui.app.status.HasStatusItem(AItems, AItem);
end;

function StatusLineItemsDefault: TStatusLineItemArray;
begin
  Result := code888.tui.app.status.StatusLineItemsDefault;
end;

function TuiFormatDuration(ASeconds: Int64): string;
begin
  Result := code888.tui.app.status.TuiFormatDuration(ASeconds);
end;

function TuiStatusLineItems(const AInfo: TTuiStatusInfo;
  const AItems: TStatusLineItemArray; ANowSec: Double): string;
begin
  Result := code888.tui.app.status.TuiStatusLineItems(AInfo, AItems, ANowSec);
end;

function TuiStatusLine(const AInfo: TTuiStatusInfo): string;
begin
  Result := code888.tui.app.status.TuiStatusLine(AInfo);
end;

function TuiLatchTurnStart(ARunningNow: Boolean; var ARunningPrev: Boolean;
  ANowSec: Double; var ATurnStartedAt: Double): Boolean;
begin
  Result := code888.tui.app.status.TuiLatchTurnStart(ARunningNow, ARunningPrev, ANowSec, ATurnStartedAt);
end;

function TuiTurnActive(const AState: string): Boolean;
begin
  Result := code888.tui.app.status.TuiTurnActive(AState);
end;

function TuiEffectiveStateText(const ASnapState: string;
  AThinkingPhase: Boolean): string;
begin
  Result := code888.tui.app.status.TuiEffectiveStateText(ASnapState, AThinkingPhase);
end;

function TuiStateInit: TTuiState;
begin
  Result := Default(TTuiState);
  Result.View.Mode := smFollow;
  Result.Composer.Input := TInputState.Empty;
  Result.Composer.Active := True;
  Result.Subview := svComposer;
  Result.Mode := tmNormal;
  { K76：写侧单源——并入 runtime 词表（AgentStateToStr 'Idle'） }
  Result.Status.State := 'Idle';
  Result.PanelsVisible := True;
  { K102：状态行运行时态初值——builtin + 空 items（渲染层默认全套兜底） }
  Result.StatusLine.Mode := slmBuiltin;
  Result.StatusLine.Padding := 0;
end;

{ 滚动域已下沉至 view 单元；此处薄包装保持 API 稳定 }
procedure ScrollStreamPush(var AState: TTuiState; ADelta: Int64; ANowSec: Double);
begin
  ViewScrollStreamPush(AState.View, ADelta, ANowSec);
end;

{ S46§8.3/B2：绝对行号跳转进流（替换语义，见 view 单元注释） }
procedure ScrollStreamToRow(var AState: TTuiState; ARow: Int64; ANowSec: Double);
begin
  ViewScrollStreamToRow(AState.View, ARow, ANowSec);
end;

function TuiAdvanceScroll(var AState: TTuiState; ANowSec: Double): Boolean;
begin
  Result := ViewAdvanceScroll(AState.View, ANowSec);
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
            if AState.StatusLine.Mode = slmBuiltin then
            begin
              AState.StatusLine.Mode := slmOff;
              Push(efStatusNote, 'status line off');
            end
            else
            begin
              AState.StatusLine.Mode := slmBuiltin;
              Push(efStatusNote, 'status line on');
            end;
          end
          else if LArg = 'off' then
          begin
            AState.StatusLine.Mode := slmOff;
            Push(efStatusNote, 'status line off');
          end
          else if (LArg = 'on') or (LArg = 'builtin') then
          begin
            AState.StatusLine.Mode := slmBuiltin;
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
              AState.StatusLine.Mode := slmBuiltin;
              AState.StatusLine.Items := LItems;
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
        AState.Fold.Expanded := nil;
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
            if AState.Mermaid.Render = rmAuto then
              AState.Mermaid.Render := rmOff
            else
              AState.Mermaid.Render := rmAuto;
          end
          else
            AState.Mermaid.Render := ParseRenderMermaid(LArg);
          Push(efMermaidSetting, RenderMermaidToStr(AState.Mermaid.Render));
        end;
      tcHelp:
        { S37：打开命令菜单（slash 菜单即帮助中心；保持菜单态不清空） }
        begin
          AKeepMenu := True;
          AState.Composer.Input := TInputState.Empty;
          AState.Composer.Input.InsertStr('/');
          AState.Slash.Filter := '';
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
          { 滚动流模式：绝对跳转替换在飞目标（B2；相对增量进流会连发累加飞过头） }
          ScrollStreamToRow(AState, AArg, ANowSec);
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
            AState.Slash.Filter := AState.Slash.Filter + AArgStr;
            AState.Slash.Sel := 0;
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
            AState.Slash.Filter := '';
          end
          else if System.Length(AState.Slash.Filter) > 0 then
          begin
            System.Delete(AState.Slash.Filter, System.Length(AState.Slash.Filter), 1);
            AState.Slash.Sel := 0;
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
          if AState.Slash.Filter <> '' then
          begin
            if AState.Composer.Input.Text = '/' + AState.Slash.Filter then
              SlashPush('/' + AState.Slash.Filter, LKeepMenu)
            else
              SlashPush(AState.Composer.Input.Text, LKeepMenu);
          end;
          AState.Slash.Filter := '';
          AState.Composer.Input := TInputState.Empty;
        end
        else if AState.Composer.SlashMode then
        begin
          AState.Composer.SlashMode := False;
          AState.Mode := tmNormal;
          { 直输 Enter：带完整文本（含参数）执行——`/optimize 帮我…`、
            `/resume 42` 等带参命令生效；菜单态 Enter 走上一分支（已选命令名） }
          SlashPush(AState.Composer.Input.Text, LKeepMenu);
          AState.Slash.Filter := '';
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
        for LI := 0 to System.Length(AState.Fold.Expanded) - 1 do
          if AState.Fold.Expanded[LI] = AArg then
          begin
            System.Delete(AState.Fold.Expanded, LI, 1);
            LFound := True;
            Break;
          end;
        if not LFound then
        begin
          System.SetLength(AState.Fold.Expanded,
            System.Length(AState.Fold.Expanded) + 1);
          AState.Fold.Expanded[System.Length(AState.Fold.Expanded) - 1] := AArg;
        end;
      end;
    taSlashNext:
      if AArg > 0 then
        AState.Slash.Sel := (AState.Slash.Sel + 1) mod AArg;
    taSlashPrev:
      if AArg > 0 then
        AState.Slash.Sel := (AState.Slash.Sel + AArg - 1) mod AArg;
    taSlashTab:
      if AArgStr <> '' then
        AState.Slash.Filter := AArgStr;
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
        for LI := 0 to System.Length(AState.Fold.Tree) - 1 do
          if AState.Fold.Tree[LI] = AArgStr then
          begin
            System.Delete(AState.Fold.Tree, LI, 1);
            LFound := True;
            Break;
          end;
        if not LFound then
        begin
          System.SetLength(AState.Fold.Tree, System.Length(AState.Fold.Tree) + 1);
          AState.Fold.Tree[System.Length(AState.Fold.Tree) - 1] := AArgStr;
        end;
      end;
    taModalOpen:
      if AArgStr <> '' then
      begin
        AState.Modal.Root := AArgStr;
        AState.Modal.Sel := 0;
        AState.Modal.Search := '';
        AState.Modal.SearchSel := 0;
        AState.Modal.SearchOpen := False;
        AState.Modal.DiffOpen := False;
        AState.Modal.DiffResult := False;
        AState.Modal.DiffSel := 0;
        AState.Modal.DiffResSel := 0;
      end;
    taModalClose:
      begin
        AState.Modal.Root := '';
        AState.Modal.Search := '';
        AState.Modal.SearchSel := 0;
        AState.Modal.SearchOpen := False;
        AState.Modal.DiffOpen := False;
        AState.Modal.DiffResult := False;
        AState.Modal.DiffSel := 0;
        AState.Modal.DiffResSel := 0;
      end;
    taRecentSelNext:
      { 不回绕：默认选中第一个有历史会话（S31），回绕会把它环回空会话 }
      if (AArg > 0) and (AState.Recent.Sel < AArg - 1) then
        Inc(AState.Recent.Sel);
    taRecentSelPrev:
      if (AArg > 0) and (AState.Recent.Sel > 0) then
        Dec(AState.Recent.Sel);
    taRecentClose:
      AState.Recent.Open := False;
    taRecentAction:
      begin
        { 恢复选中会话：效果出队（efResumeSession + id），随后关闭 picker }
        if AArgStr <> '' then
        begin
          AState.Recent.Open := False;
          Push(efResumeSession, AArgStr);
        end;
      end;
    taModalSelNext:
      if AArg > 0 then
        AState.Modal.Sel := (AState.Modal.Sel + 1) mod AArg;
    taModalSelPrev:
      if AArg > 0 then
        AState.Modal.Sel := (AState.Modal.Sel + AArg - 1) mod AArg;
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
          if AState.Modal.Root <> '' then
          begin
            AState.Modal.SearchOpen := True;
            AState.Modal.Search := '';
            AState.Modal.SearchSel := 0;
          end;
        end
        else if AArg = kModalActFold then
        begin
          { 折叠开关：按根 Id 切换（与 taToggleTreeFold 同语义） }
          if AState.Modal.Root <> '' then
          begin
            LFound := False;
            for LI := 0 to System.Length(AState.Fold.Tree) - 1 do
              if AState.Fold.Tree[LI] = AState.Modal.Root then
              begin
                System.Delete(AState.Fold.Tree, LI, 1);
                LFound := True;
                Break;
              end;
            if not LFound then
            begin
              System.SetLength(AState.Fold.Tree, System.Length(AState.Fold.Tree) + 1);
              AState.Fold.Tree[System.Length(AState.Fold.Tree) - 1] := AState.Modal.Root;
            end;
          end;
        end
        else if AArg = kModalActClose then
          begin
            AState.Modal.Root := '';
            AState.Modal.Search := '';
            AState.Modal.SearchSel := 0;
            AState.Modal.SearchOpen := False;
            AState.Modal.DiffOpen := False;
            AState.Modal.DiffResult := False;
            AState.Modal.DiffSel := 0;
            AState.Modal.DiffResSel := 0;
          end
        else if AArg = kModalActDiff then
        begin
          { S44：进入对比子模态（picker 根选择；候选在 session 分发后重建） }
          if AState.Modal.Root <> '' then
          begin
            AState.Modal.SearchOpen := False;
            AState.Modal.Search := '';
            AState.Modal.SearchSel := 0;
            AState.Modal.DiffOpen := True;
            AState.Modal.DiffResult := False;
            AState.Modal.DiffSel := 0;
            AState.Modal.DiffResSel := 0;
          end;
        end;
      end;
  end;
end;

end.
