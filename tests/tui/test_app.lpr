program test_app;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.tui.base,
  code888.tui.app,
  code888.tui.port,
  code888.tui.foldpersist,
  code888.tui.app.view,
  code888.tui.app.status,
  code888.tui.layout,
  code888.tui.launch.policy,
  code888.tui.scrollback.types,
  code888.tui.slash,
  code888.version;

var
  T: TTestSuite;

{ 布局纯函数：不重叠、覆盖全屏（normal+normal：120×40） }
procedure TestLayout;
var
  L: TTuiLayout;
begin
  L := TuiLayout(120, 40, False);
  CheckTrue(L.Breakpoint = bpNormal, '120 -> normal');
  CheckTrue(L.HeightClass = hcNormal, '40 -> normal height');
  CheckEqual(0, L.TopPad, 'no top pad below 48');
  { S20：底部 = Workbench 容器（顶边+输入+状态+切换条+子视图+底边 = 9）+ Hint }
  CheckEqual(30, L.Scrollback.Height, 'scrollback height = 40 - 10');
  CheckEqual(120, L.Scrollback.Width, 'scrollback full width');
  CheckEqual(1, L.Hint.Height, 'hint 1 row (non narrow)');
  CheckEqual(1, L.Status.Height, 'status 1 row');
  CheckEqual(1, L.Composer.Height, 'composer input 1 row');
  CheckEqual(9, L.Workbench.Height, 'workbench container 9 rows');
  CheckEqual(4, L.Subview.Height, 'subview area 4 rows');
  CheckEqual(2, L.PadL, 'normal left pad');
  CheckTrue(L.Side.Width = 0, 'side off (SideWanted=false)');
  CheckTrue(L.Hint.Top = 30, 'hint above workbench');
  CheckTrue(L.Workbench.Top = 31, 'workbench top at 31');
  CheckTrue(L.Status.Top = 33, 'status row inside container');
  CheckTrue(L.Composer.Top = 32, 'input row inside container');
  CheckTrue(L.Scrollback.Bottom <= L.Hint.Top, 'no overlap sb/hint');
  CheckTrue(L.Hint.Bottom <= L.Workbench.Top, 'no overlap hint/workbench');
  CheckTrue(L.Composer.Bottom <= L.Status.Top, 'input above status row');
  CheckTrue(L.Status.Bottom <= L.Subview.Top, 'tabbar row above subview');
end;

{ slash 解析：已知/未知/带参 }
procedure TestCommandParse;
begin
  CheckTrue(TuiCommandParse('/help') = tcHelp, 'help');
  CheckTrue(TuiCommandParse('/quit') = tcQuit, 'quit');
  CheckTrue(TuiCommandParse('/resume abc') = tcResume, 'resume with arg');
  CheckTrue(TuiCommandParse('/status ') = tcStatus, 'status trailing space');
  CheckTrue(TuiCommandParse('/panels') = tcPanels, 'panels');
  CheckTrue(TuiCommandParse('/bogus') = tcUnknown, 'unknown');
  CheckTrue(TuiCommandParse('foo') = tcUnknown, 'no slash');
  CheckTrue(TuiCommandParse('') = tcUnknown, 'empty');
  CheckTrue(TuiCommandParse('/animations') = tcAnimations, 'animations');
  CheckTrue(TuiCommandParse('/animations off') = tcAnimations,
    'animations with arg');
  CheckTrue(TuiCommandParse('/jobs') = tcJobs, 'jobs');
  CheckTrue(TuiCommandParse('/jobs list') = tcJobs, 'jobs with arg');
  CheckTrue(TuiCommandParse('/mcps') = tcMcps, 'mcps');
  CheckTrue(TuiCommandParse('/mcps list') = tcMcps, 'mcps with arg');
  CheckTrue(TuiCommandParse('/workflow') = tcWorkflow, 'workflow');
  CheckTrue(TuiCommandParse('/workflow run demo') = tcWorkflow,
    'workflow with arg');
  CheckEqual('/workflow [list|status [name]|run <name>]',
    TuiCommandName(tcWorkflow), 'workflow name');
  CheckTrue(TuiCommandParse('/rewind') = tcRewind, 'rewind');
  CheckTrue(TuiCommandParse('/rewind 2') = tcRewind, 'rewind with arg');
  CheckEqual('/rewind <n>', TuiCommandName(tcRewind), 'rewind name');
  CheckEqual('/jobs [list]', TuiCommandName(tcJobs), 'jobs name');
  CheckTrue(TuiCommandParse('/animationsbogus') = tcUnknown,
    'prefix is not a match');
  CheckEqual('/animations [on|off]', TuiCommandName(tcAnimations),
    'animations name');
end;

{ 折叠块展开/收起集合（S12；t18a 新窄口：TuiDispatchMsg + 强类型 Msg） }
procedure TestFoldToggle;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
begin
  St := TuiStateInit;
  CheckEqual(0, System.Length(St.Fold.Expanded), 'empty fold set');
  TuiDispatchMsg(St, TuiMsgToggleFold(3), Fx);
  CheckEqual(1, System.Length(St.Fold.Expanded), 'one expanded');
  CheckEqual(3, St.Fold.Expanded[0], 'index kept');
  TuiDispatchMsg(St, TuiMsgToggleFold(5), Fx);
  CheckEqual(2, System.Length(St.Fold.Expanded), 'two expanded');
  TuiDispatchMsg(St, TuiMsgToggleFold(3), Fx);
  CheckEqual(1, System.Length(St.Fold.Expanded), 'toggle off removes');
  CheckEqual(5, St.Fold.Expanded[0], 'other stays');
end;

procedure TestPanelsToggle;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  St := TuiStateInit;
  CheckTrue(St.PanelsVisible, 'panels default on (auto)');
  TuiDispatchMsg(St, TuiMsgSimple(taTogglePanels), Fx);
  CheckFalse(St.PanelsVisible, 'toggle off');
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/panels'), Fx);
  CheckTrue(St.PanelsVisible, 'slash /panels back on');
  CheckEqual(0, N, 'no io effect');
end;

{ P2-166：/sessions 只读名册命令——解析、帮助、分派载荷 'roster' 单源。 }
procedure TestSessionsCommand;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  CheckTrue(TuiCommandParse('/sessions') = tcSessions, 'sessions parse');
  CheckTrue(TuiCommandParse('/sessions list') = tcSessions,
    'sessions args tolerated');
  CheckEqual('/sessions', TuiCommandName(tcSessions), 'sessions help');
  St := TuiStateInit;
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/sessions'), Fx);
  CheckEqual(1, N, 'sessions emits one effect');
  CheckTrue(Fx[0].Kind = efListSessions, 'sessions list effect');
  CheckEqual('roster', Fx[0].Payload, 'roster mode payload');
end;

{ t13j：/animations [on|off] 运行时开关（UX §1.1）。单源在 reducer——
  渲染侧（状态行动画门 / loop 布帧）直读 AState.AnimationsEnabled，
  所以本测试不需要任何 effect 回灌，只需要断言状态与反馈。 }
procedure TestAnimationsToggle;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  St := TuiStateInit;
  CheckTrue(St.AnimationsEnabled,
    'animations default on (Default() zeroes booleans; init must re-set)');
  { 无参 = 切换；每步都带一条可见反馈（efStatusNote → loop 转 SetCopyHint） }
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/animations'), Fx);
  CheckFalse(St.AnimationsEnabled, 'bare toggles off');
  CheckEqual(1, N, 'one effect');
  CheckTrue(Fx[0].Kind = efStatusNote, 'note effect');
  CheckEqual('animations off', Fx[0].Payload, 'off note');
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/animations'), Fx);
  CheckTrue(St.AnimationsEnabled, 'bare toggles back on');
  CheckEqual('animations on', Fx[0].Payload, 'on note');
  { 显式值：幂等，且不依赖当前态 }
  TuiDispatchMsg(St, TuiMsgSlashCommand('/animations off'), Fx);
  CheckFalse(St.AnimationsEnabled, 'explicit off');
  TuiDispatchMsg(St, TuiMsgSlashCommand('/animations off'), Fx);
  CheckFalse(St.AnimationsEnabled, 'explicit off is idempotent');
  CheckEqual('animations off', Fx[0].Payload, 'off note again');
  TuiDispatchMsg(St, TuiMsgSlashCommand('/animations on'), Fx);
  CheckTrue(St.AnimationsEnabled, 'explicit on');
  TuiDispatchMsg(St, TuiMsgSlashCommand('/animations on'), Fx);
  CheckTrue(St.AnimationsEnabled, 'explicit on is idempotent');
  { 非法参数**不得**翻转状态（静默把开关拨反比报错更坏），只回用法 }
  TuiDispatchMsg(St, TuiMsgSlashCommand('/animations bogus'), Fx);
  CheckTrue(St.AnimationsEnabled, 'bad arg leaves state untouched');
  CheckEqual('usage: /animations [on|off]', Fx[0].Payload, 'usage note');
  { 前导空格容忍（与 /status、/mermaid 同口径） }
  TuiDispatchMsg(St, TuiMsgSlashCommand('/animations   off'), Fx);
  CheckFalse(St.AnimationsEnabled, 'leading spaces tolerated');
end;

{ 状态条格式化 }
procedure TestStatusLine;
var
  S: TTuiStatusInfo;
begin
  S := Default(TTuiStatusInfo);
  S.State := 'idle';
  CheckEqual('[idle]', TuiStatusLine(S), 'minimal status');
  S.SessionId := 's1';
  S.Root := 'r';
  S.TokensUsed := 12;
  S.TokensLimit := 100;
  CheckTrue(Pos('session=s1', TuiStatusLine(S)) > 0, 'session shown');
  CheckTrue(Pos('budget=12/100', TuiStatusLine(S)) > 0, 'budget shown');
end;

{ R-B61：失败态必须给出**原因**，不只三个字母。
  缺陷实证（真 tmux，端点不可达）：状态栏只有 `[Failed]`，而
  `TRuntimeBridge.ErrorText`（`[tbeHttp] HTTP 500 ...` 形）在 UI 中
  零消费——错误存在内存里却不给用户看，真人不知道是网络、鉴权还是
  模型名错，也不知道该重试还是改配置。
  判据：State=Failed 且 ErrorText 非空 → 状态栏必须包含该原因文本；
  Idle 态即使 ErrorText 残留也不得显示（旧错误不得污染新状态）。 }
procedure TestStatusLineFailureReason;
var
  S: TTuiStatusInfo;
  L: string;
begin
  S := Default(TTuiStatusInfo);
  S.State := 'Failed';
  S.ErrorText := '[tbeHttp] HTTP 500: upstream said no';
  L := TuiStatusLine(S);
  CheckTrue(Pos('Failed', L) > 0, 'state shown: ' + L);
  CheckTrue(Pos('HTTP 500', L) > 0, 'failure reason shown: ' + L);

  { 负控：Idle 态不显示旧错误（陈旧错误比没有更糟） }
  S.State := 'Idle';
  L := TuiStatusLine(S);
  CheckEqual('[Idle]', L, 'idle hides stale error: ' + L);

  { 负控：无原因文本时不得凭空造 }
  S := Default(TTuiStatusInfo);
  S.State := 'Failed';
  L := TuiStatusLine(S);
  CheckEqual('[Failed]', L, 'no reason -> bare state: ' + L);
end;

{ M7×D19 刀 3：状态条工作树段——bound_worktree+active / unavailable+note /
  空段不污染（向后兼容） }
procedure TestStatusLineWorkspace;
var
  S: TTuiStatusInfo;
  L: string;
begin
  S := Default(TTuiStatusInfo);
  S.State := 'idle';
  S.Workspace := 'bound_worktree';
  S.WorkspaceActive := 'wt-9';
  L := TuiStatusLine(S);
  CheckTrue(Pos('ws=bound_worktree', L) > 0, 'bound_worktree shown');
  CheckTrue(Pos('active=wt-9', L) > 0, 'active wt shown');

  S := Default(TTuiStatusInfo);
  S.State := 'running';
  S.Workspace := 'unavailable';
  S.WorkspaceNote := 'session has no logical root';
  L := TuiStatusLine(S);
  CheckTrue(Pos('ws=unavailable', L) > 0, 'unavailable shown');
  CheckTrue(Pos('no logical root', L) > 0, 'note shown');
  { 长期机制第 4 轮：长 note（含路径）不进状态栏，避免截成半句；
    短说明仍逐字保留。 }
  S := Default(TTuiStatusInfo);
  S.State := 'idle';
  S.Workspace := 'unavailable';
  S.WorkspaceNote := 'not a git repository: /home/dtamade/.cache/gotmp/ru4g-work-amfz7z_j';
  L := TuiStatusLine(S);
  CheckTrue(Pos('ws=unavailable', L) > 0, 'short ws label kept for long note');
  CheckTrue(Pos('not a git repository', L) = 0, 'long note not on status bar');
  CheckTrue(Pos(' | ', L) = 0, 'no truncated note residue');

  S := Default(TTuiStatusInfo);
  S.State := 'idle';
  CheckEqual('[idle]', TuiStatusLine(S), 'empty workspace segment clean');
end;

{ 刀 40：状态行模式解析矩阵（canonical 精确匹配；未知/空/大小写 → builtin
  fail-safe；往返 canonical） }
procedure TestStatusLineModeParse;
begin
  CheckTrue(ParseStatusLineMode('builtin') = slmBuiltin, 'parse builtin');
  CheckTrue(ParseStatusLineMode('off') = slmOff, 'parse off');
  CheckTrue(ParseStatusLineMode('auto') = slmBuiltin, 'unknown -> builtin');
  CheckTrue(ParseStatusLineMode('') = slmBuiltin, 'empty -> builtin');
  CheckTrue(ParseStatusLineMode('Off') = slmBuiltin, 'case-sensitive -> builtin');
  CheckEqual('builtin', StatusLineModeToStr(slmBuiltin), 'toStr builtin');
  CheckEqual('off', StatusLineModeToStr(slmOff), 'toStr off');
end;

{ 刀 48：clipboard 设置解析（auto/osc52/external/off；未知/空 → auto fail-safe，
  对齐 ParseStatusLineMode canonical 精确匹配纪律；映射在 session.ApplyClipboard） }
procedure TestClipboardSettingParse;
begin
  CheckTrue(ParseClipboardSetting('auto') = csAuto, 'parse auto');
  CheckTrue(ParseClipboardSetting('osc52') = csOsc52, 'parse osc52');
  CheckTrue(ParseClipboardSetting('external') = csExternal, 'parse external');
  CheckTrue(ParseClipboardSetting('off') = csOff, 'parse off');
  CheckTrue(ParseClipboardSetting('') = csAuto, 'empty -> auto');
  CheckTrue(ParseClipboardSetting('OSC52') = csAuto, 'case-sensitive -> auto');
  CheckTrue(ParseClipboardSetting('native') = csAuto, 'unknown -> auto');
  CheckEqual('auto', ClipboardSettingToStr(csAuto), 'toStr auto');
  CheckEqual('osc52', ClipboardSettingToStr(csOsc52), 'toStr osc52');
  CheckEqual('external', ClipboardSettingToStr(csExternal), 'toStr external');
  CheckEqual('off', ClipboardSettingToStr(csOff), 'toStr off');
end;

{ 刀 40：段清单解析（宽容——未知/空跳过；空/缺省 → 默认全套；顺序保留） }
procedure TestStatusLineItemsParse;
var
  L: TStatusLineItemArray;
  D: TStatusLineItemArray;
begin
  L := ParseStatusLineItems(['state', 'timer']);
  CheckEqual(2, System.Length(L), 'ordered two items');
  CheckTrue(L[0] = slState, 'first state');
  CheckTrue(L[1] = slTimer, 'second timer');
  L := ParseStatusLineItems(['bogus', 'ws', '']);
  CheckEqual(1, System.Length(L), 'unknown/empty skipped');
  CheckTrue(L[0] = slWs, 'ws kept');
  L := ParseStatusLineItems([]);
  D := StatusLineItemsDefault;
  CheckEqual(System.Length(D), System.Length(L), 'empty -> default count');
  CheckTrue(L[0] = D[0], 'default first');
  CheckTrue(L[4] = D[4], 'default last');
  CheckTrue(HasStatusItem(D, slBudget), 'default has budget');
  CheckFalse(HasStatusItem(D, slTimer), 'default lacks timer');
end;

{ 刀 40：段集驱动格式化——仅列出的段、顺序、空数据跳过；默认段集 ≡ 旧固定输出 }
procedure TestStatusLineItemsFormat;
var
  S: TTuiStatusInfo;
begin
  S := Default(TTuiStatusInfo);
  S.State := 'idle';
  S.SessionId := 's1';
  S.Root := 'r';
  S.TokensUsed := 12;
  S.TokensLimit := 100;
  CheckEqual('[idle]', TuiStatusLineItems(S, [slState]), 'only state');
  CheckEqual('root=r session=s1',
    TuiStatusLineItems(S, [slCwd, slSession]), 'order respected');
  CheckTrue(Pos('ws=', TuiStatusLineItems(S, [slWs])) = 0, 'empty ws skipped');
  CheckTrue(TuiStatusLineItems(S, [slBudget]) = 'budget=12/100',
    'budget segment');
  { 默认段集 ≡ 刀 40 前固定输出（零回归） }
  CheckEqual(TuiStatusLine(S), TuiStatusLineItems(S, StatusLineItemsDefault),
    'default set equals legacy text');
  CheckTrue(Pos('timer=', TuiStatusLineItems(S, StatusLineItemsDefault)) = 0,
    'no timer without data');
end;

{ 刀 40：timer 计时段——ANowSec ≥ 0 且 TurnStartedAt > 0 才显示；
  格式 TuiFormatDuration 同源（42s / 1m 3s） }
procedure TestStatusLineTimer;
var
  S: TTuiStatusInfo;
begin
  S := Default(TTuiStatusInfo);
  S.State := 'running';
  S.TurnStartedAt := 100;
  CheckEqual('timer=42s', TuiStatusLineItems(S, [slTimer], 142), '42s');
  CheckEqual('timer=1m 3s', TuiStatusLineItems(S, [slTimer], 163), '1m 3s');
  CheckEqual('', TuiStatusLineItems(S, [slTimer], -1), 'no clock -> none');
  S.TurnStartedAt := 0;
  CheckEqual('', TuiStatusLineItems(S, [slTimer], 142), 'no start -> none');
  CheckEqual('42s', TuiFormatDuration(42), 'fmt 42s');
  CheckEqual('1m 3s', TuiFormatDuration(63), 'fmt 1m 3s');
  CheckEqual('2m 0s', TuiFormatDuration(120), 'fmt 2m 0s');
end;

{ K103：command 段——第七值 canonical 'command' + 解析 + 渲染（空跳过） + 默认零回归 }
procedure TestStatusLineCommand;
var
  S: TTuiStatusInfo;
  L: TStatusLineItemArray;
  D: TStatusLineItemArray;
  X: TStatusLineItem;
begin
  CheckEqual('command', StatusLineItemName(slCommand), 'name command');
  CheckTrue(TryParseStatusLineItem('command', X) and (X = slCommand), 'parse command');
  CheckFalse(TryParseStatusLineItem('Command', X), 'case-sensitive');
  L := ParseStatusLineItems(['command', 'state']);
  CheckEqual(2, System.Length(L), 'command ordered');
  CheckTrue(L[0] = slCommand, 'first command');
  CheckTrue(L[1] = slState, 'second state');
  CheckTrue(HasStatusItem(L, slCommand), 'has command');
  D := StatusLineItemsDefault;
  CheckFalse(HasStatusItem(D, slCommand), 'default lacks command (zero regression)');
  CheckEqual(6, System.Length(D), 'default 6 (model appended, no command)');
  CheckTrue(HasStatusItem(D, slModel), 'default carries model');
  S := Default(TTuiStatusInfo);
  S.CommandSeg := 'hello-cmd';
  CheckEqual('hello-cmd', TuiStatusLineItems(S, [slCommand]), 'command segment rendered');
  S.CommandSeg := '';
  CheckEqual('', TuiStatusLineItems(S, [slCommand]), 'empty command skipped');
  S.State := 'idle';
  S.CommandSeg := 'cmd_txt';
  CheckTrue(Pos('cmd_txt', TuiStatusLineItems(S, [slState, slCommand])) > 0, 'command mixed order');
  CheckEqual(TuiStatusLine(S), TuiStatusLineItems(S, D), 'default still legacy');
end;

{ T-23：状态行 model 段——canonical 'model' + 解析 + 渲染（模型/强度组合） }
procedure TestStatusLineModel;
var
  S: TTuiStatusInfo;
  L: TStatusLineItem;
begin
  CheckEqual('model', StatusLineItemName(slModel), 'name model');
  CheckTrue(TryParseStatusLineItem('model', L) and (L = slModel), 'parse model');
  CheckFalse(TryParseStatusLineItem('Model', L), 'model case-sensitive');
  S := Default(TTuiStatusInfo);
  CheckEqual('', TuiStatusLineItems(S, [slModel]), 'empty model skipped');
  S.ModelName := 'gpt-4o';
  CheckEqual('model=gpt-4o', TuiStatusLineItems(S, [slModel]), 'model rendered');
  S.Effort := 'high';
  CheckEqual('model=gpt-4o effort=high', TuiStatusLineItems(S, [slModel]),
    'model + effort rendered');
  S.ModelName := '';
  CheckEqual('effort=high', TuiStatusLineItems(S, [slModel]),
    'effort alone rendered');
end;

{ K108：状态行 padding 钳制 0..16（锚 grok MAX_PADDING_PER_SIDE） }
procedure TestStatusPaddingClamp;
begin
  CheckEqual(0, ClampStatusPadding(-1), 'negative -> 0');
  CheckEqual(0, ClampStatusPadding(0), '0 stays 0');
  CheckEqual(5, ClampStatusPadding(5), '5 stays 5');
  CheckEqual(16, ClampStatusPadding(16), '16 stays 16');
  CheckEqual(16, ClampStatusPadding(20), '20 -> 16');
  CheckEqual(16, ClampStatusPadding(100), '100 -> 16');
  CheckEqual(0, TuiStateInit.StatusLine.Padding, 'init padding 0');
end;

{ T-34：新增两个设置位也走「Default() 归零必须显式置位」纪律——
  鼠标默认开、滚轮默认 3 行，忘了就是静默「默认关 / 0 行」。 }
procedure TestTuiStateSettingsInit;
begin
  CheckTrue(TuiStateInit.MouseEnabled, 'mouse enabled by default');
  CheckEqual(CODE888_TUI_SCROLL_WHEEL_LINES, TuiStateInit.ScrollWheelLines,
    'wheel lines default');
end;

{ 刀 40：turn 计时沿沿沿——上升沿记起点、维持不变、离开清 0、再进入重记 }
procedure TestTurnLatch;
var
  LPrev: Boolean;
  LStart: Double;
  LChanged: Boolean;
begin
  LPrev := False;
  LStart := 0;
  LChanged := TuiLatchTurnStart(False, LPrev, 10, LStart);
  CheckFalse(LChanged, 'idle->idle no change');
  CheckTrue(LStart = 0, 'start stays 0');
  LChanged := TuiLatchTurnStart(True, LPrev, 10, LStart);
  CheckTrue(LChanged, 'edge to running changed');
  CheckTrue(LStart = 10, 'start latched at edge');
  LChanged := TuiLatchTurnStart(True, LPrev, 15, LStart);
  CheckFalse(LChanged, 'running steady no change');
  CheckTrue(LStart = 10, 'start preserved');
  LChanged := TuiLatchTurnStart(False, LPrev, 20, LStart);
  CheckTrue(LChanged, 'leaving running changed');
  CheckTrue(LStart = 0, 'start cleared');
  LChanged := TuiLatchTurnStart(True, LPrev, 30, LStart);
  CheckTrue(LChanged, 're-enter running changed');
  CheckTrue(LStart = 30, 'start re-latched');
end;

{ K67:turn 活性词表统一 + 思考相位覆盖。
  runtime 状态机词表（AgentStateToStr）无 'running'——此前消费侧写死
  'running' 为死分支（计时锁存/turn 动画生产环境永不触发）。
  TuiTurnActive 以非终态判定；TuiEffectiveStateText 思考流期间显示 'Thinking' }
procedure TestTurnActiveAndPhase;
begin
  CheckTrue(TuiTurnActive('Inferring'), 'inferring is active');
  CheckTrue(TuiTurnActive('Executing'), 'executing is active');
  CheckTrue(TuiTurnActive('Preparing'), 'preparing is active');
  CheckTrue(TuiTurnActive('Thinking'), 'thinking phase is active');
  CheckTrue(TuiTurnActive('Idle') = False, 'idle not active');
  CheckTrue(TuiTurnActive('idle') = False, 'ui-init lowercase idle not active');
  CheckTrue(TuiTurnActive('Cancelled') = False, 'cancelled not active');
  CheckTrue(TuiTurnActive('Failed') = False, 'failed not active');
  CheckTrue(TuiTurnActive('PausedWorkspace') = False, 'paused not active');
  CheckTrue(TuiTurnActive('') = False, 'empty not active');

  CheckEqual('Thinking', TuiEffectiveStateText('Inferring', True),
    'thinking phase overrides display state');
  CheckEqual('Inferring', TuiEffectiveStateText('Inferring', False),
    'no phase passthrough snap state');
  CheckEqual('Idle', TuiEffectiveStateText('Idle', False),
    'idle passthrough');
end;

{ K76:状态写侧单源化——UI 初始化词并入 runtime 词表（'Idle'）。
  TuiTurnActive 大小写归一保留 = 旧档/回放的永久读侧容忍（两拼写均判） }
procedure TestK76StateVocabSingleSource;
begin
  { 写侧单一词表：初始化即 runtime 词 }
  CheckEqual('Idle', TuiStateInit.Status.State, 'init emits runtime word');
  CheckTrue(TuiTurnActive(TuiStateInit.Status.State) = False,
    'init word recognized inactive');

  { 读侧容忍：大小写不敏感双向可辨（旧档小写活跃态仍识别为在飞） }
  CheckTrue(TuiTurnActive('inferring'), 'lowercase active tolerated');
  CheckTrue(TuiTurnActive('IDLE') = False, 'uppercase idle tolerated');
end;

{ Dispatch 纯函数：typing → composer 文本 + slash 模式切换 }
procedure TestDispatchType;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  St := TuiStateInit;
  N := TuiDispatchMsg(St, TuiMsgTypeChar('h'), Fx);
  CheckEqual(0, N, 'typing no effect');
  N := TuiDispatchMsg(St, TuiMsgTypeChar('i'), Fx);
  CheckEqual('hi', St.Composer.Input.Text, 'composer text');
  TuiDispatchMsg(St, TuiMsgTypeChar('/'), Fx);
  CheckTrue(St.Composer.SlashMode, 'slash mode on');
  CheckEqual('hi/', St.Composer.Input.Text, 'slash appended');
end;

{ Wave 4 刀 13 (D36)：Esc 写死顺序 modal > task > composer > none }
procedure TestEscapeModalOverTask;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  St := TuiStateInit;
  St.Status.State := 'running';
  TuiDispatchMsg(St, TuiMsgTypeChar('x'), Fx);
  St.Composer.SlashMode := True;
  St.Mode := tmSlashMenu;
  N := TuiDispatchMsg(St, TuiMsgSimple(taEscape), Fx);
  CheckEqual(0, N, 'modal esc: no effect');
  CheckFalse(St.Composer.SlashMode, 'slash menu closed');
  CheckTrue(St.Status.State = 'running', 'task untouched by modal esc');
end;

procedure TestEscapeTaskOverComposer;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  St := TuiStateInit;
  St.Status.State := 'running';
  TuiDispatchMsg(St, TuiMsgTypeChar('do not lose?'), Fx);
  N := TuiDispatchMsg(St, TuiMsgSimple(taEscape), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efCancelRun), 'task esc cancels run');
  CheckTrue(St.Composer.Input.Text <> '', 'composer kept on task esc');
end;

procedure TestEscapeComposerAndNone;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  St := TuiStateInit;
  St.Status.State := 'idle';
  TuiDispatchMsg(St, TuiMsgTypeChar('scratch'), Fx);
  N := TuiDispatchMsg(St, TuiMsgSimple(taEscape), Fx);
  { t13o 订正：本条原先断言 `N = 0`（「composer esc: no effect」）——那
    正是一条**把缺陷钉成断言**的门测（与刀 4 的模态命中判据、刀 6 的折叠
    块下标同型）。reducer 是纯函数、清不到 core 的 IInputEditor，改前只清了
    镜像就收工 ⇒ 屏上的字没动、而判据 `ComposerDirty` 已经变假，第二次 Esc
    连镜像路径都走不到。真编辑器在 session 侧，所以 etComposer 必须**同时出
    efComposerClear**。
    t13w 注：reducer 侧保持「一按即清」——arm 是会话侧瞬态（reducer 拿不到），
    第一按在键路里就被吞掉，根本到不了 dispatch。reducer 的 etComposer 是
    第二按的发射落点（此时镜像已被会话侧直写清零，这里是 no-op 语义的
    一致性兜底），故本条 reducer 级断言原样保留。 }
  CheckTrue((N = 1) and (Fx[0].Kind = efComposerClear),
    'composer esc: emits composer-clear effect');
  CheckEqual('', St.Composer.Input.Text, 'composer cleared');
  N := TuiDispatchMsg(St, TuiMsgSimple(taEscape), Fx);
  CheckEqual(0, N, 'clean idle esc: no-op');
end;

{ Wave 4 刀 13：/review 解析 + effect }
procedure TestReviewSlash;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  CheckTrue(TuiCommandParse('/review') = tcReview, 'review parsed');
  CheckEqual('/review', TuiCommandName(tcReview), 'review name');
  St := TuiStateInit;
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/review'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efReviewOpen), 'review effect');
end;

{ M-memo：/memo 解析 + effect（生产 dispatch 真路径：reducer 发 efMemoOpen，
  loop 转会话 OpenMemo；与 TestReviewSlash 同形） }
procedure TestMemoSlash;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  CheckTrue(TuiCommandParse('/memo') = tcMemo, 'memo parsed');
  CheckEqual('/memo', TuiCommandName(tcMemo), 'memo name');
  St := TuiStateInit;
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/memo'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efMemoOpen), 'memo effect');
end;

{ Dispatch：Enter 出队 run effect，composer 清空 }
procedure TestEnterDispatch;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  St := TuiStateInit;
  TuiDispatchMsg(St, TuiMsgTypeChar('ls'), Fx);
  N := TuiDispatchMsg(St, TuiMsgSimple(taEnter), Fx);
  CheckTrue(N = 1, 'one effect');
  CheckTrue(Fx[0].Kind = efRunRequest, 'run request');
  CheckEqual('ls', Fx[0].Payload, 'payload text');
  CheckEqual('', St.Composer.Input.Text, 'composer cleared');
end;

{ Dispatch：slash 命令 effect 路由 }
procedure TestSlashEffects;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  St := TuiStateInit;
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/quit'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efQuit), 'quit effect');
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/resume 42'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efResumeSession), 'resume effect');
  CheckEqual('42', Fx[0].Payload, 'resume payload');
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/new'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efNewSession),
    'new effect (S36: not a status refresh)');
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/continue'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efContinueRun),
    'continue effect (S37: not a bare run-request)');
  { P2-10：/jobs 只读面参数式（裸词/`list` ≡ efJobsList；未知子式给用法
    回执无效果）。 }
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/jobs'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efJobsList), 'jobs bare lists');
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/jobs list'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efJobsList), 'jobs list lists');
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/jobs bogus'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efStatusNote), 'jobs bogus usage note');
end;

{ T-23：/model —— 无参列清单、带参发选择效果（语法切分单测）、
  非法语法回用法提示 }
procedure TestModelSlash;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
  M, E: string;
  R, G: Boolean;
begin
  CheckTrue(TuiModelArgsParse('gpt-4o', M, E, R, G), 'args model only');
  CheckEqual('gpt-4o', M, 'model token');
  CheckEqual('', E, 'effort empty');
  CheckFalse(R, 'model only not reset');
  CheckFalse(G, 'model only no effort');
  CheckTrue(TuiModelArgsParse('gpt-4o high', M, E, R, G), 'args model + effort');
  CheckEqual('gpt-4o', M, 'model token 2');
  CheckEqual('high', E, 'effort token');
  CheckTrue(G, 'model + effort given');
  CheckTrue(TuiModelArgsParse('effort low', M, E, R, G), 'args effort only');
  CheckEqual('', M, 'effort-only model empty');
  CheckFalse(R, 'effort only keeps model');
  CheckEqual('low', E, 'effort-only effort');
  CheckTrue(G, 'effort-only given');
  CheckTrue(TuiModelArgsParse('default high', M, E, R, G), 'default model -> reset');
  CheckEqual('', M, 'default clears model');
  CheckTrue(R, 'default sets reset');
  CheckEqual('high', E, 'default keeps effort');
  CheckFalse(TuiModelArgsParse('a b c', M, E, R, G), 'too many tokens rejected');
  CheckFalse(TuiModelArgsParse('effort', M, E, R, G), 'effort needs value');
  CheckFalse(TuiModelArgsParse('', M, E, R, G), 'empty args rejected');

  St := TuiStateInit;
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/model'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efModelChoices), 'bare /model lists');

  { R-B78：`list`/`status` 与空参同义（不再被当模型名静默切换）。
    与 /jobs list、/mcps list、/workflow list、/breakpoint list 的词表一致。 }
  CheckTrue(TuiModelListRequested(''), 'empty requests list');
  CheckTrue(TuiModelListRequested('list'), 'list requests list');
  CheckTrue(TuiModelListRequested(' status '), 'status requests list (trimmed)');
  CheckFalse(TuiModelListRequested('gpt-4o'), 'model name is not a list');
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/model list'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efModelChoices), '/model list lists');
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/model status'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efModelChoices), '/model status lists');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/model gpt-4o high'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efModelSelect), 'model select effect');
  TuiModelSelectPayloadParse(Fx[0].Payload, M, E, R, G);
  CheckEqual('gpt-4o', M, 'select payload model');
  CheckEqual('high', E, 'select payload effort');
  CheckFalse(R, 'select payload not reset');
  CheckTrue(G, 'select payload effort given');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/model default'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efModelSelect), 'default effect');
  TuiModelSelectPayloadParse(Fx[0].Payload, M, E, R, G);
  CheckEqual('', M, 'default payload model empty');
  CheckTrue(R, 'default payload reset flag');
  CheckFalse(G, 'default payload no effort');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/model effort'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efStatusNote), 'bad args usage note');
end;

{ T-24：/mcps —— 无参/status 发状态效果，list 发工具目录效果，
  未知子式回用法提示。 }
procedure TestMcpsSlash;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  St := TuiStateInit;
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/mcps'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efMcpsList), 'bare /mcps effect');
  CheckEqual('status', Fx[0].Payload, 'bare /mcps status payload');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/mcps status'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efMcpsList), 'status effect');
  CheckEqual('status', Fx[0].Payload, 'status payload');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/mcps list'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efMcpsList), 'list effect');
  CheckEqual('list', Fx[0].Payload, 'list payload');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/mcps bogus'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efStatusNote), 'bogus usage note');
end;

{ T-31：/workflow —— 无参/list 发规格列表效果；status 可带 name；
  run 必带 name；其余子式回用法提示。 }
procedure TestWorkflowSlash;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  St := TuiStateInit;

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/workflow'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efWorkflowList), 'bare /workflow list');
  CheckEqual('', Fx[0].Payload, 'bare workflow empty payload');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/workflow list'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efWorkflowList), 'list effect');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/workflow status'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efWorkflowStatus), 'status effect');
  CheckEqual('', Fx[0].Payload, 'status empty payload');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/workflow status demo'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efWorkflowStatus), 'status name effect');
  CheckEqual('demo', Fx[0].Payload, 'status name payload');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/workflow run demo'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efWorkflowRun), 'run effect');
  CheckEqual('demo', Fx[0].Payload, 'run name payload');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/workflow run'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efStatusNote), 'run without name usage');
  CheckTrue(Pos('/workflow', Fx[0].Payload) > 0, 'usage names command');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/workflow status a b'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efStatusNote), 'extra args usage');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/workflow bogus'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efStatusNote), 'bogus workflow usage');
end;

{ T-32：/rewind —— 无参发计数效果；非负整数发回滚效果；其余回用法提示。 }
procedure TestRewindSlash;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  St := TuiStateInit;

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/rewind'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efRewindInfo), 'bare /rewind info');
  CheckEqual('', Fx[0].Payload, 'bare rewind empty payload');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/rewind 2'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efRewindApply), 'rewind apply effect');
  CheckEqual('2', Fx[0].Payload, 'rewind payload');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/rewind 0'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efRewindApply), 'rewind zero effect');
  CheckEqual('0', Fx[0].Payload, 'rewind zero payload');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/rewind x'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efStatusNote), 'bad rewind usage');
  CheckTrue(Pos('/rewind', Fx[0].Payload) > 0, 'usage names command');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/rewind -1'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efStatusNote), 'negative rewind usage');
end;

{ S37：/compact 一键折叠；/help 打开命令菜单 }
procedure TestSlashHelpCompact;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  St := TuiStateInit;
  System.SetLength(St.Fold.Expanded, 2);
  St.Fold.Expanded[0] := 11;
  St.Fold.Expanded[1] := 22;
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/compact'), Fx);
  CheckEqual(0, N, 'compact: no effect needed');
  CheckTrue(System.Length(St.Fold.Expanded) = 0, 'compact folds all (S37)');
  St := TuiStateInit;
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/help'), Fx);
  CheckEqual(0, N, 'help: no effect');
  CheckTrue(St.Composer.SlashMode and (St.Mode = tmSlashMenu),
    'help opens command menu (S37)');
  CheckTrue(System.Length(St.Composer.Input.Text) > 0, 'help keeps slash input');
end;

{ S33b：/optimize —— 带参 → efOptimizePrompt+payload+进行中态；空参 → 提示无效果 }
procedure TestOptimizeEffects;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  St := TuiStateInit;
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/optimize 帮我写个排序'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efOptimizePrompt), 'optimize effect');
  CheckEqual('帮我写个排序', Fx[0].Payload, 'optimize payload (stripped prefix)');
  CheckTrue(St.Composer.Optimizing, 'optimizing flag on');
  CheckEqual('', St.Composer.OptimizeHint, 'no hint while running');
  St := TuiStateInit;
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/optimize'), Fx);
  CheckEqual(0, N, 'empty optimize -> no effect');
  CheckTrue(not St.Composer.Optimizing, 'not optimzing');
  CheckTrue(St.Composer.OptimizeHint <> '', 'empty-input hint set');
end;

{ 滚动语义：follow/固定偏移 }
procedure TestScroll;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
begin
  St := TuiStateInit;
  CheckTrue(St.View.Mode = smFollow, 'follow default');
  TuiDispatchMsg(St, TuiMsgScrollBy(5), Fx);
  CheckTrue(St.View.Mode = smFixed, 'scroll -> fixed');
  CheckEqual(5, St.View.Offset, 'offset 5');
  TuiDispatchMsg(St, TuiMsgScrollBy(-10), Fx);
  CheckEqual(0, St.View.Offset, 'clamp at 0');
  TuiDispatchMsg(St, TuiMsgSimple(taScrollBottom), Fx);
  CheckTrue(St.View.Mode = smFollow, 'back to follow');
  { S39：绝对定位（树导航/失败跳转原语） }
  TuiDispatchMsg(St, TuiMsgScrollToRow(42), Fx);
  CheckTrue(St.View.Mode = smFixed, 'scrollToRow -> fixed');
  CheckEqual(42, St.View.Offset, 'scrollToRow absolute');
  TuiDispatchMsg(St, TuiMsgScrollToRow(-1), Fx);
  CheckEqual(0, St.View.Offset, 'scrollToRow negative -> top');
end;

{ t10：强类型 Msg 加法——按 ta* 分载荷，分域零拷贝视图，不透明快照句柄；
  t18a：新窄口单源（TuiDispatchMsg + TuiMsg* + 域 + Snap），旧转发仅 COMPAT 一版 }
procedure TestT10TypedMsg;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
  StOld: TTuiState;
  FxOld: array[0..3] of TTuiEffect;
  NOld: Integer;
  H: TTuiSnapHandle;
  Nav: TTuiNavDomain;
  Ed: TTuiEditDomain;
  Dlg: TTuiDialogDomain;
  Stt: TTuiStatusDomain;
begin
  St := TuiStateInit;
  CheckTrue(TuiSnapHandleIsEmpty(St.Snap), 'init snap empty');
  N := TuiDispatchMsg(St, TuiMsgTypeChar('h'), Fx);
  CheckEqual(0, N, 'msg type no effect');
  N := TuiDispatchMsg(St, TuiMsgTypeChar('i'), Fx);
  CheckEqual('hi', St.Composer.Input.Text, 'msg composer text');
  StOld := TuiStateInit;
  NOld := TuiDispatchMsg(StOld, TuiMsgScrollBy(5), FxOld);
  St := TuiStateInit;
  N := TuiDispatchMsg(St, TuiMsgScrollBy(5), Fx);
  CheckEqual(NOld, N, 'scroll msg deterministic');
  CheckEqual(StOld.View.Offset, St.View.Offset, 'scroll offset deterministic');
  CheckTrue(St.View.Mode = smFixed, 'msg scroll -> fixed');
  St := TuiStateInit;
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/new'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efNewSession), 'msg slash command');
  St := TuiStateInit;
  N := TuiDispatchMsg(St, TuiMsgToggleFold(3), Fx);
  CheckEqual(1, System.Length(St.Fold.Expanded), 'msg fold toggle on');
  N := TuiDispatchMsg(St, TuiMsgToggleTreeFold('r1'), Fx);
  CheckEqual(1, System.Length(St.Fold.Tree), 'msg tree fold on');
  St := TuiStateInit;
  N := TuiDispatchMsg(St, TuiMsgModalOpen('r9'), Fx);
  CheckEqual('r9', St.Modal.Root, 'msg modal open');
  St := TuiStateInit;
  St.Recent.Open := True;
  N := TuiDispatchMsg(St, TuiMsgRecentAction('s-1'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efResumeSession), 'msg recent action');
  CheckFalse(St.Recent.Open, 'msg recent closed');
  CheckEqual(TuiMsgFromLegacy(taScrollBy, 7, 'x').Arg, 7, 'legacy int kept'); // COMPAT(t10): 旧载荷桥一版
  CheckEqual(TuiMsgFromLegacy(taScrollBy, 7, 'x').Delta, 7, 'legacy alias same slot'); // COMPAT(t10): 别名同址一版
  CheckEqual(TuiMsgFromLegacy(taSlashCommand, 7, '/quit').Text, '/quit', 'legacy str kept'); // COMPAT(t10): 串载荷一版
  CheckEqual(TuiMsgFromLegacy(taEnter, 7, 'x').Arg, 0, 'legacy none arg zeroed'); // COMPAT(t10): 无载荷清零一版
  CheckEqual(TuiMsgFromLegacy(taEnter, 7, 'x').Text, '', 'legacy none text zeroed'); // COMPAT(t10): 无载荷清零一版
  Nav := TuiNavDomain(St);
  Ed := TuiEditDomain(St);
  Dlg := TuiDialogDomain(St);
  Stt := TuiStatusDomain(St);
  CheckTrue(Nav.PanelsVisible = St.PanelsVisible, 'nav panels value');
  CheckTrue(Nav.View.Offset = St.View.Offset, 'nav view value');
  CheckTrue(System.Length(Nav.Fold.Tree) = System.Length(St.Fold.Tree), 'nav fold value');
  Nav.PanelsVisible := not Nav.PanelsVisible;
  TuiNavDomainApply(St, Nav);
  CheckTrue(St.PanelsVisible = Nav.PanelsVisible, 'nav panels write-through');
  CheckEqual(Ed.Composer.Input.Text, St.Composer.Input.Text, 'edit composer value');
  CheckEqual(Ed.Slash.Filter, St.Slash.Filter, 'edit slash value');
  CheckTrue(Ed.Mode = St.Mode, 'edit mode value');
  CheckTrue(Ed.Subview = St.Subview, 'edit subview value');
  Ed.Subview := svTodo;
  TuiEditDomainApply(St, Ed);
  CheckTrue(St.Subview = svTodo, 'edit apply write-through');
  CheckEqual(Dlg.Modal.Root, St.Modal.Root, 'dialog modal value');
  CheckTrue(Dlg.Recent.Open = St.Recent.Open, 'dialog recent value');
  CheckEqual(Dlg.Side.Model, St.Side.Model, 'dialog side value');
  Dlg.Modal.Root := 'r-apply';
  TuiDialogDomainApply(St, Dlg);
  CheckEqual('r-apply', St.Modal.Root, 'dialog apply write-through');
  CheckEqual(Stt.Status.State, St.Status.State, 'status info value');
  CheckTrue(Stt.StatusLine.Mode = St.StatusLine.Mode, 'status line value');
  H := TuiSnapHandleFromId(42, 7);
  CheckFalse(TuiSnapHandleIsEmpty(H), 'handle non-empty');
  CheckEqual(42, TuiSnapHandleToId(H), 'handle roundtrip');
  CheckTrue(TuiSnapHandleIsEmpty(TuiSnapHandleInit()), 'init handle empty');
  CheckTrue(TuiSnapHandleIsEmpty(TuiSnapHandleFromId(0)), 'nil handle empty');
end;

{ 宽度/布局注入 }
procedure TestLayoutDispatch;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
begin
  St := TuiStateInit;
  TuiDispatchMsg(St, TuiMsgWrapWidth(120), Fx);
  CheckEqual(120, St.View.Width, 'wrap width set');
  TuiDispatchMsg(St, TuiMsgLayout(40), Fx);
  CheckEqual(40, St.View.Height, 'height set');
end;

{ 左树选中 dispatch（SESSION-TREE §6：钳制不回绕 + Count 钳制 + 分域透传） }
procedure TestTreeDispatch;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  Nav: TTuiNavDomain;
  N: Integer;
begin
  St := TuiStateInit;
  CheckEqual(0, St.Tree.Sel, 'tree sel init');
  CheckEqual('', St.Tree.Filter, 'tree filter init');
  TuiDispatchMsg(St, TuiMsgTreeSelNext(3), Fx);
  CheckEqual(1, St.Tree.Sel, 'tree next');
  TuiDispatchMsg(St, TuiMsgTreeSelNext(3), Fx);
  TuiDispatchMsg(St, TuiMsgTreeSelNext(3), Fx);
  CheckEqual(2, St.Tree.Sel, 'tree next clamps');
  TuiDispatchMsg(St, TuiMsgTreeSelPrev(3), Fx);
  CheckEqual(1, St.Tree.Sel, 'tree prev');
  TuiDispatchMsg(St, TuiMsgTreeHome(3), Fx);
  CheckEqual(0, St.Tree.Sel, 'tree home');
  TuiDispatchMsg(St, TuiMsgTreeEnd(3), Fx);
  CheckEqual(2, St.Tree.Sel, 'tree end');
  TuiDispatchMsg(St, TuiMsgTreeEnd(0), Fx);
  CheckEqual(2, St.Tree.Sel, 'tree end empty keeps');
  TuiDispatchMsg(St, TuiMsgTreeSelNext(0), Fx);
  CheckEqual(2, St.Tree.Sel, 'tree next empty keeps');
  CheckEqual(TuiMsgFromLegacy(taTreeSelNext, 7, 'x').Arg, 7, 'tree legacy int kept');
  { 项目折叠：命中删、未命中加（与 taToggleTreeFold 同语义）；S45b 起每次
    切换发一条 efTreeFoldSave 落盘（载荷 = 归一后的折叠集） }
  N := TuiDispatchMsg(St, TuiMsgTreeToggleProject('k1'), Fx);
  CheckEqual(1, N, 'collapse emits one fold-save effect');
  CheckTrue(Fx[0].Kind = efTreeFoldSave, 'collapse effect is fold save');
  CheckEqual(TuiFoldIdsToJson(St.Tree.Collapsed), Fx[0].Payload,
    'fold-save payload = collapsed set');
  CheckEqual(1, System.Length(St.Tree.Collapsed), 'project collapsed on');
  CheckEqual('k1', St.Tree.Collapsed[0], 'collapsed key');
  TuiDispatchMsg(St, TuiMsgTreeToggleProject('k1'), Fx);
  CheckEqual(0, System.Length(St.Tree.Collapsed), 'project collapsed off');
  TuiDispatchMsg(St, TuiMsgTreeToggleProject('k2'), Fx);
  TuiDispatchMsg(St, TuiMsgTreeToggleProject('k3'), Fx);
  CheckEqual(2, System.Length(St.Tree.Collapsed), 'two projects collapsed');
  N := TuiDispatchMsg(St, TuiMsgTreeToggleProject(''), Fx);
  CheckEqual(0, N, 'empty key emits no effect');
  CheckEqual(2, System.Length(St.Tree.Collapsed), 'empty key ignored');
  CheckEqual('k9', TuiMsgFromLegacy(taTreeToggleProject, 0, 'k9').Text,
    'tree project legacy str kept');
  Nav := TuiNavDomain(St);
  CheckEqual(St.Tree.Sel, Nav.Tree.Sel, 'nav tree value');
  Nav.Tree.Sel := 1;
  TuiNavDomainApply(St, Nav);
  CheckEqual(1, St.Tree.Sel, 'nav tree apply');
end;

{ P2-163：/doctor 命令面——解析、只发诊断效果（reducer 零 IO）。 }
procedure TestDoctorSlash;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  CheckTrue(TuiCommandParse('/doctor') = tcDoctor, 'doctor parsed');
  CheckEqual('/doctor', TuiCommandName(tcDoctor), 'doctor name');
  St := TuiStateInit;
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/doctor'), Fx);
  CheckEqual(1, N, 'doctor emits one effect');
  CheckTrue(Fx[0].Kind = efDoctorDiag, 'doctor effect is diag');
  CheckFalse(St.Doctor.Open, 'reducer does not open panel (loop probes)');
  CheckEqual(Int64(0), Int64(System.Length(St.Doctor.Rows)), 'no rows in reducer');
end;

{ W1 P2-165：/theme 命令面——解析、裸命令开 picker（零 effect）、
  list 列五套规范名、带名直发 commit、坏名回用法。 }
procedure TestThemeSlash;
var
  St: TTuiState;
  Fx: array[0..3] of TTuiEffect;
  N: Integer;
begin
  CheckTrue(TuiCommandParse('/theme') = tcTheme, 'theme parsed');
  CheckTrue(TuiCommandParse('/theme list') = tcTheme, 'theme list parsed');
  CheckTrue(TuiCommandParse('/theme obsidian') = tcTheme, 'theme name parsed');
  CheckEqual('/theme [list|<name>]', TuiCommandName(tcTheme), 'theme name');

  St := TuiStateInit;
  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/theme'), Fx);
  CheckEqual(0, N, 'bare /theme opens picker without effect');
  CheckTrue(St.Theme.PickerOpen, 'picker open');
  CheckEqual('grok-night', St.Theme.Original, 'original snapshot is default');
  CheckEqual(0, St.Theme.PickerSel, 'selection starts at current');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/theme list'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efStatusNote), 'theme list note');
  CheckEqual('theme: grok-night | grok-night | obsidian | atelier | ' +
    'catppuccin-mocha | tokyo-night', Fx[0].Payload, 'theme list payload');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/theme tokyo-night'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efThemeCommit), 'theme commit effect');
  CheckEqual('tokyo-night', Fx[0].Payload, 'commit canonical name');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/theme mocha'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efThemeCommit), 'alias resolves');
  CheckEqual('catppuccin-mocha', Fx[0].Payload, 'alias canonicalized');

  N := TuiDispatchMsg(St, TuiMsgSlashCommand('/theme bogus'), Fx);
  CheckTrue((N = 1) and (Fx[0].Kind = efStatusNote), 'bad name usage note');
  CheckTrue(Pos('usage: /theme', Fx[0].Payload) > 0, 'usage text');
end;

{ 长期机制第 9 轮（R-B16）+ 第 11 轮（R-B18）：真 LLM 真 tmux 实测——用户级
  config 未配 `permission.profile` 时 TUI 默认 unspecified → 只读 ListDir 也
  逐次确认，110s 卡在确认框且 BOOT 零提示。R-B18 修正：旧文案指向不存在的
  `/profile`（slash 表 25 项实测无此命令、无运行时切档 API），改为可照做的
  「config + restart TUI」。 }
procedure TestTuiProfileHintText;
var
  S: string;
begin
  { 1) 未配置：必须告知逐次确认 + 可照做路径（config 键 + 重启），且不得
    引用不存在的 slash 命令。 }
  S := TuiProfileHintText('unspecified');
  CheckTrue(Pos('permission.profile', S) > 0, 'unspecified names config key: ' + S);
  CheckTrue(Pos('restart', S) > 0, 'unspecified says restart: ' + S);
  CheckTrue(Pos('confirmation', S) > 0, 'unspecified explains confirmation: ' + S);
  CheckTrue(Pos('write', S) > 0, 'unspecified names write denial: ' + S);
  CheckTrue(Pos('denied', S) > 0, 'unspecified says write/exec denied: ' + S);
  CheckTrue(Pos('/profile', S) = 0, 'unspecified no dead /profile: ' + S);
  { R-B30：无配置必须回空 override——'unspecified' 串会被 runtime 的
    ParsePermissionProfile 当成非法值 fail-closed 成 read-only。 }
  CheckEqual('', ResolveTrustedProfileOverride(nil),
    'nil cfg -> empty profile override');
  { 2) read-only：写/执行/网络被拒 + 同样可照做路径 }
  S := TuiProfileHintText('read-only');
  CheckTrue(Pos('restart', S) > 0, 'read-only says restart: ' + S);
  CheckTrue(Pos('denied', S) > 0, 'read-only explains denial: ' + S);
  CheckTrue(Pos('/profile', S) = 0, 'read-only no dead /profile: ' + S);
  { 3) 信任档无需提示（零扰动负控） }
  CheckEqual('', TuiProfileHintText('workspace'), 'workspace no hint');
  CheckEqual('', TuiProfileHintText('full-access'), 'full-access no hint');
  { 4) 非法名 fail-closed 按 read-only 提示（不静默） }
  CheckTrue(Pos('restart', TuiProfileHintText('bogus')) > 0,
    'invalid name fails closed to hint');
  { R-B22：信任档 + Exec 白名单空 → 必须告知 tools.exec_allowlist；
    非空 / 非信任档不提示（零扰动负控）。 }
  S := TuiExecAllowlistHintText('full-access', True);
  CheckTrue(Pos('tools.exec_allowlist', S) > 0, 'empty allowlist named: ' + S);
  CheckTrue(Pos('restart', S) > 0, 'empty allowlist says restart: ' + S);
  CheckEqual('', TuiExecAllowlistHintText('full-access', False),
    'non-empty allowlist no hint');
  CheckEqual('', TuiExecAllowlistHintText('read-only', True),
    'read-only no allowlist hint');
  { R-B27b：无配置（ACfgObj=nil → origin 'default'）不得提示，否则全新
    机器首启会误报；显式空白名单（文件/env 层）才提示。旧代码在 nil
    GetOrigin 上解引用崩溃（真 tmux 空 HOME 复现 AV）。 }
  CheckTrue(not TuiAllowlistExplicitEmpty('default', 0),
    'no config (default origin) is not explicit-empty');
  CheckTrue(not TuiAllowlistExplicitEmpty('default', 3),
    'default origin never explicit-empty');
  CheckTrue(TuiAllowlistExplicitEmpty('env', 0),
    'explicit env empty allowlist');
  CheckTrue(TuiAllowlistExplicitEmpty('user', 0),
    'explicit file empty allowlist');
  CheckTrue(not TuiAllowlistExplicitEmpty('user', 2),
    'explicit non-empty allowlist');
end;

{ 长期机制第 11 轮（R-B18）：所有「下一步动作」文案里提到的 slash 命令
  必须真实存在于 TuiSlashCommands——禁止再出现 `/profile` 这类死路。
  真 tmux realuse-r8-screen 实测旧文案 `(or /profile)` 指向不存在命令。 }
procedure TestActionTextsReferenceRealCommands;
var
  Samples: array[0..6] of string;
  Cmds: TuiCommandMetaArray;
  S: string;
  I, J, K, Q: Integer;
  Tok: string;
  Known: Boolean;
begin
  Samples[0] := '[Authorizing] PermissionDenied tool=WriteFile class=Write: not trusted';
  Samples[1] := '[Executing] step limit reached: 10 rounds';
  Samples[2] := '[Executing] PermissionDenied tool=Exec: command chain not allowed: a && b';
  Samples[3] := '[Executing] PermissionDenied tool=Exec: command not in allowlist: make';
  Samples[4] := '[Executing] PermissionDenied tool=Exec: command in denylist: rm';
  Samples[5] := 'unknown tool xyz';
  Samples[6] := '[Executing] PermissionDenied tool=ReadFile: path outside logical_root: ../x';
  Cmds := TuiSlashCommands;
  for I := 0 to High(Samples) do
  begin
    S := TuiToolFailureActionOf(Samples[I]);
    J := 1;
    while J <= System.Length(S) do
    begin
      if S[J] = '/' then
      begin
        Q := J;
        while (Q <= System.Length(S)) and
              (S[Q] in ['/', 'a'..'z', 'A'..'Z', '0'..'9', '-', '_']) do
          Inc(Q);
        Tok := System.Copy(S, J, Q - J);
        if System.Length(Tok) > 1 then
        begin
          Known := False;
          for K := 0 to High(Cmds) do
            if Cmds[K].Name = Tok then
            begin
              Known := True;
              Break;
            end;
          CheckTrue(Known, 'action references real slash command ' + Tok +
            ' in: ' + S);
        end;
        J := Q;
      end
      else
        Inc(J);
    end;
  end;
  { 提示文案同样不得引用死命令 }
  CheckTrue(Pos('/profile', TuiProfileHintText('unspecified')) = 0,
    'hint has no dead command');
  { R-B19：`--allow` 实测只支持 analyze/permission rules，TUI 动作不得引用；
    allowlist 路径必须是 config 键 + 重启。 }
  { R-B21：轮次上限动作必须给真解法（/continue 与 agent.max_rounds），
    不能只说 retry（同上限下必再撞）。 }
  S := TuiToolFailureActionOf('[Executing] step limit reached: 10 rounds');
  CheckTrue(Pos('agent.max_rounds', S) > 0, 'step limit names config: ' + S);
  CheckTrue(Pos('/continue', S) > 0, 'step limit names /continue: ' + S);
  S := TuiToolFailureActionOf(
    '[Executing] PermissionDenied tool=Exec: command not in allowlist: make');
  CheckTrue(Pos('exec_allowlist', S) > 0, 'allowlist points to config: ' + S);
  CheckTrue(Pos('restart', S) > 0, 'allowlist says restart: ' + S);
  CheckTrue(Pos('--allow', S) = 0, 'no unsupported --allow in TUI action: ' + S);
end;

begin
  T := TTestSuite.Create('code888 tui app (M13 S7)');
  T.Test('layout three band (M13 S7)', @TestLayout);
  T.Test('tui-state-settings-init (t34)', @TestTuiStateSettingsInit);
  T.Test('slash parse (M13 S7)', @TestCommandParse);
  T.Test('animations toggle (t13j)', @TestAnimationsToggle);
  T.Test('status line (M13 S7)', @TestStatusLine);
  T.Test('status line workspace segment (M7xD19 knife-3)', @TestStatusLineWorkspace);
  T.Test('R-B61 status line failure reason', @TestStatusLineFailureReason);
  T.Test('status line mode parse (k40)', @TestStatusLineModeParse);
  T.Test('clipboard setting parse (k48)', @TestClipboardSettingParse);
  T.Test('status line items parse (k40)', @TestStatusLineItemsParse);
  T.Test('status line items format (k40)', @TestStatusLineItemsFormat);
  T.Test('status line timer segment (k40)', @TestStatusLineTimer);
  T.Test('status line command segment (k103)', @TestStatusLineCommand);
  T.Test('status line model segment (T-23)', @TestStatusLineModel);
  T.Test('status line padding clamp (k108)', @TestStatusPaddingClamp);
  T.Test('turn latch (k40)', @TestTurnLatch);
  T.Test('turn active vocab + phase (k67)', @TestTurnActiveAndPhase);
  T.Test('k76 state vocab single source', @TestK76StateVocabSingleSource);
  T.Test('type dispatch (M13 S7)', @TestDispatchType);
  T.Test('enter dispatch (M13 S7)', @TestEnterDispatch);
  T.Test('slash dispatch (M13 S7)', @TestSlashEffects);
  T.Test('theme slash (W1)', @TestThemeSlash);
  T.Test('doctor slash (P2-163)', @TestDoctorSlash);
  T.Test('escape modal over task (wave4 knife13)', @TestEscapeModalOverTask);
  T.Test('escape task over composer (wave4 knife13)', @TestEscapeTaskOverComposer);
  T.Test('escape composer and none (wave4 knife13)', @TestEscapeComposerAndNone);
  T.Test('review slash (wave4 knife13)', @TestReviewSlash);
  T.Test('memo slash (M-memo)', @TestMemoSlash);
  T.Test('slash help/compact (M13 S37)', @TestSlashHelpCompact);
  T.Test('model slash (T-23)', @TestModelSlash);
  T.Test('mcps slash (T-24)', @TestMcpsSlash);
  T.Test('workflow slash (T-31)', @TestWorkflowSlash);
  T.Test('rewind slash (T-32)', @TestRewindSlash);
  T.Test('optimize dispatch (M13 S33b)', @TestOptimizeEffects);
  T.Test('panels toggle (M13 S11)', @TestPanelsToggle);
  T.Test('sessions command (W2)', @TestSessionsCommand);
  T.Test('fold toggle (M13 S12)', @TestFoldToggle);
  T.Test('t10 typed msg + domains + snap handle', @TestT10TypedMsg);
  T.Test('scroll dispatch (M13 S7)', @TestScroll);
  T.Test('layout dispatch (M13 S7)', @TestLayoutDispatch);
  T.Test('tree sel dispatch (SESSION-TREE)', @TestTreeDispatch);
  T.Test('RB16 tui profile hint text', @TestTuiProfileHintText);
  T.Test('RB18 action texts reference real commands', @TestActionTextsReferenceRealCommands);

  if not T.Run then
    Halt(1);
end.