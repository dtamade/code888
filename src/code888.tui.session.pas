unit code888.tui.session;

{**
 * M13 S8 — TuiSession：一个会话的 UI 状态闭环（纯状态 + 合成渲染，无 IO）。
 *
 * 职责唯一：把「事件 → TuiDispatch（纯函数）→ 三区渲染（core buffer）」
 * 串成一个可单测整体。核心持有：
 *   - TScrollbackModel（虚拟 scrollback，S4）
 *   - TScrollbackRenderer（增量行渲染，S5）
 *   - TTuiState（reducer 状态，S7）
 * 输出只有 TBuffer（由 core TFrame.Buffer 提供）；不碰终端、不碰 runtime。
 *
 * 可重构性：本单元没有键位表（code888.tui.input）、没有 IO 边界
 * （code888.tui.port）、没有主循环（code888.tui.loop）——各司其职。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.style,
  nextpas.core.tui.color,
  nextpas.core.tui.event,
  nextpas.core.tui.clipboard,
  nextpas.core.tui.borders,
  nextpas.core.tui.widget.input_editor,
  code888.session,
  code888.tui.theme,
  code888.tui.scrollback,
  code888.tui.selection,
  code888.tui.motion,
  code888.tui.slash,
  code888.tui.render,
  code888.tui.app,
  code888.tui.input,
  code888.tui.layout;

type
  TuiSession = class
  private
    FModel: TScrollbackModel;       { 只读投影源；owner }
    FRenderer: TScrollbackRenderer; { owner }
    FState: TTuiState;
    FTheme: TTuiTheme;
    FViewH: Integer;                { 滚动区高（上次 Render 布局；PageUp 用） }
    { S13b 文本选择交互态（不进 reducer：临时鼠标状态，无命令语义） }
    FSelection: TTextSelection;
    FSelActive: Boolean;
    FClickCount: Integer;           { 连击次数（双击=2 / 三击=3） }
    FLastClickMs: Int64;
    FLastDownPos: TPosition;
    FClipboard: TClipboardMethod;   { 释放复制通道；默认 cmNone（发布层注入 Detect） }
    FNowSeconds: Double;            { 渲染时钟（子代理耗时/动画帧；AppLoop 注入） }
    FAnimEnabled: Boolean;          { 动画开关（UX §1.1 可关；关闭→静态降级） }
    FLastSeenRows: Int64;           { 上次渲染时已见行数（新内容指示） }
    FUnseenRows: Int64;             { follow 后新到达行数（smFixed 时显示 ▼ N new） }
    { S19：composer 多行编辑（core IInputEditor：undo/redo/选区/Shift+Enter 换行）。
      FState.Composer.Input 保留为镜像（dispatch 只读 Text/发送后清空） }
    FEditor: IInputEditor;
    procedure SyncComposerFromEditor;
    function AnimFrame: QWord;
    function ViewRow0(AHeight: Integer): Int64;
    function BlockIndexAtRow0: Integer;
    function MouseToLogical(AX, AY: Integer): TPosition;
    function SelectedText: string;
    procedure ApplyMouseDown(AX, AY: Integer; ANowMs: Int64);
    procedure ApplyMouseDrag(AX, AY: Integer);
    procedure ApplyMouseUp(ANowMs: Int64);
    procedure RenderViewport(ABuf: TBuffer; const ALayout: TTuiLayout);
    procedure RenderSide(ABuf: TBuffer; const ALayout: TTuiLayout);
    procedure RenderSubagentRow(ABuf: TBuffer; AX, ARow, AWidth: Integer;
      const ASub: TSubagentInfo);
    function FormatDuration(ASeconds: Int64): string;
    procedure RenderHint(ABuf: TBuffer; const ALayout: TTuiLayout);
    procedure RenderStatusLine(ABuf: TBuffer; const ALayout: TTuiLayout);
    function WorkbenchActive(const ALayout: TTuiLayout): Boolean;
    procedure RenderWorkbenchFrame(ABuf: TBuffer; const ALayout: TTuiLayout);
    procedure RenderComposer(ABuf: TBuffer; const ALayout: TTuiLayout);
    procedure RenderSlashMenu(ABuf: TBuffer; const ALayout: TTuiLayout);
    function WriteSlashName(ABuf: TBuffer; ARow: Integer; ACol: Integer;
      const AName: string; const AHits: array of Integer): Integer;
  public
    constructor Create(const ATheme: TTuiTheme);
    destructor Destroy; override;

    { 注入历史快照（会话加载/续跑） }
    procedure SetSnapshot(const ASnap: TSessionSnapshot);

    { 事件 → action → reducer；返回 effects 数 }
    function ApplyEvent(const AEv: TKeyEvent;
      out AEffects: array of TTuiEffect): Integer;
    { 直接执行 action（无事件映射；测试/内部用） }
    function ApplyAction(AAction: TTuiAction; AArg: Int64; const AArgStr: string;
      out AEffects: array of TTuiEffect): Integer;

    { 按当前状态绘制到 ABuf（终端画面；内部同步布局/宽度） }
    procedure Render(ABuf: TBuffer);

    property State: TTuiState read FState;
    { 视口首行块折叠开关（滚动焦点 Enter 展开交互，S12） }
    function ToggleFoldAtRow0: Boolean;

    { 外部注入只读元信息（右栏数据源；dispatch 无关的展示数据） }
    procedure UpdateStatus(const AInfo: TTuiStatusInfo);
    procedure UpdateSide(const AExt: TTuiSideExt);
    property Model: TScrollbackModel read FModel;

    { S13b 鼠标选择（AX/AY = 滚动区视口内 0-based 坐标；ANowMs = 毫秒时钟，
      双击/三击判定；释放时 smWordSelect 模式自动复制 SelText 到 FClipboard） }
    procedure ApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
      AX, AY: Integer; ANowMs: Int64);
    { 当前选区文本（空选区 = ''；测试/复制共用） }
    property SelectionText: string read SelectedText;
    property ClipboardMethod: TClipboardMethod read FClipboard write FClipboard;
    { 渲染时钟（秒；子代理耗时/动画；缺省 0） }
    property NowSeconds: Double read FNowSeconds write FNowSeconds;
    { 动画开关（UX §1.1；关闭退化为静态） }
    property AnimationsEnabled: Boolean read FAnimEnabled write FAnimEnabled;
    { S19 调试/测试：editor 内容镜像 }
    function EditorContent: string;
  end;

implementation

uses
  nextpas.core.text.conv,
  nextpas.core.text.utf8;

constructor TuiSession.Create(const ATheme: TTuiTheme);
begin
  inherited Create;
  FTheme := ATheme;
  FModel := TScrollbackModel.Create;
  FRenderer := TScrollbackRenderer.Create;
  FState := TuiStateInit;
  FEditor := TInputEditor.NewWithMaxLines(6)
    .WithTextStyle(StyleFgBg(FTheme.Text, FTheme.Surface))
    .WithPlaceholder('输入消息，Enter 发送 · Shift+Enter 换行')
    .WithPlaceholderStyle(StyleFgBg(FTheme.Dim, FTheme.Surface))
    as IInputEditor;
  FClipboard := cmNone;
  FAnimEnabled := True;
end;

destructor TuiSession.Destroy;
begin
  FRenderer.Free;
  FModel.Free;
  inherited Destroy;
end;

procedure TuiSession.SetSnapshot(const ASnap: TSessionSnapshot);
begin
  FModel.ProjectSnapshot(ASnap);
  FState.View.Mode := smFollow;
  FState.View.Offset := 0;
end;

function TuiSession.ViewRow0(AHeight: Integer): Int64;
var
  LMax: Int64;
begin
  LMax := FModel.TotalRows - AHeight;
  if LMax < 0 then
    LMax := 0;
  if FState.View.Mode = smFollow then
    Result := LMax
  else
  begin
    Result := FState.View.Offset;
    if Result > LMax then
      Result := LMax;      { 滚过头 → 钉末尾（等价 follow） }
  end;
end;

{ 视口首行所在块索引（滚动焦点 Enter 展开/收起用；-1 = 无） }
function TuiSession.BlockIndexAtRow0: Integer;
begin
  Result := FModel.RowBlockIndex(ViewRow0(FViewH));
end;

{ 视口坐标 → 全局逻辑位置（AX/AY 为滚动区视口内 0-based；越界 → Y=-1） }
function TuiSession.MouseToLogical(AX, AY: Integer): TPosition;
var
  LRow, LCol: Integer;
begin
  Result := PositionMake(0, -1);
  if (AY < 0) or (AY >= FViewH) then
    Exit;
  if FModel.ViewRowToLogicalPos(ViewRow0(FViewH), AY, AX, LRow, LCol) then
  begin
    Result.Y := LRow;
    Result.X := LCol;
  end
  else
    Result.Y := -1;
end;

{ 当前选区复制文本（逻辑行范围逐行取；行间 #10；空选区 ''） }
function TuiSession.SelectedText: string;
var
  LSel: TTextSelection;
  LLines: array of string;
  LCount, I, LFrom, LTo: Integer;
begin
  Result := '';
  if not FSelection.Active then
    Exit;
  LSel := SelNormalize(FSelection);
  LFrom := LSel.Anchor.Y;
  LTo := LSel.Head.Y;
  if (LFrom < 0) or (LTo >= FModel.LogicalLineCount) then
    Exit;
  LCount := LTo - LFrom + 1;
  SetLength(LLines, LCount);
  for I := 0 to LCount - 1 do
    LLines[I] := FModel.LogicalLineText(LFrom + I);
  Result := SelText(LLines, FSelection);
end;

{ 按下：连击判定（<500ms 同位）→ 双击选词 / 三击选行 / 单击起选 }
procedure TuiSession.ApplyMouseDown(AX, AY: Integer; ANowMs: Int64);
var
  LP: TPosition;
  LStart, LLen: Integer;
begin
  LP := MouseToLogical(AX, AY);
  if LP.Y < 0 then
    Exit;
  if (ANowMs - FLastClickMs < 500) and (LP.X = FLastDownPos.X) and
    (LP.Y = FLastDownPos.Y) then
    Inc(FClickCount)
  else
    FClickCount := 1;
  FLastDownPos := LP;
  case FClickCount of
    2:
      begin
        SelWord(FModel.LogicalLineText(LP.Y), LP.X, LStart, LLen);
        if LLen > 0 then
        begin
          SelBegin(FSelection, PositionMake(LStart, LP.Y));
          SelExtend(FSelection, PositionMake(LStart + LLen - 1, LP.Y));
          FSelActive := True;
        end;
      end;
    3:
      begin
        SelLine(FModel.LogicalLineText(LP.Y), LStart, LLen);
        SelBegin(FSelection, PositionMake(0, LP.Y));
        SelExtend(FSelection,
          PositionMake(System.Length(FModel.LogicalLineText(LP.Y)) - 1, LP.Y));
        FSelActive := True;
      end;
    else
      SelBegin(FSelection, LP);
      FSelActive := True;
  end;
end;

{ 拖动扩展（无按下会话则忽略） }
procedure TuiSession.ApplyMouseDrag(AX, AY: Integer);
var
  LP: TPosition;
begin
  if not FSelActive then
    Exit;
  LP := MouseToLogical(AX, AY);
  if LP.Y < 0 then
    Exit;
  SelExtend(FSelection, LP);
end;

{ 释放：记录单击时间戳（连击窗口）；smWordSelect 语义下自动复制 }
procedure TuiSession.ApplyMouseUp(ANowMs: Int64);
var
  LCB: TClipboard;
begin
  FSelActive := False;
  FLastClickMs := ANowMs;
  { 单击未拖动（Anchor=Head）→ 清空选区（终端惯例：单击仅定位） }
  if (FClickCount = 1) and (FSelection.Active) and
    (FSelection.Anchor.X = FSelection.Head.X) and
    (FSelection.Anchor.Y = FSelection.Head.Y) then
    SelClear(FSelection);
  if FSelection.Active and (FClipboard <> cmNone) then
  begin
    LCB := Default(TClipboard);
    LCB.Method := FClipboard;
    LCB.Copy(SelectedText);
  end;
end;

procedure TuiSession.ApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
  AX, AY: Integer; ANowMs: Int64);
begin
  if AButton <> mbLeft then
    Exit;
  case AKind of
    mkDown: ApplyMouseDown(AX, AY, ANowMs);
    mkDrag: ApplyMouseDrag(AX, AY);
    mkUp: ApplyMouseUp(ANowMs);
  end;
end;

{ 切换视口首行块的折叠状态（S12 展开交互入口） }
function TuiSession.ToggleFoldAtRow0: Boolean;
var
  LIdx: Integer;
  Fx: array[0..3] of TTuiEffect;
begin
  LIdx := BlockIndexAtRow0;
  Result := LIdx >= 0;
  if Result then
    ApplyAction(taToggleFold, LIdx, '', Fx);
end;

procedure TuiSession.UpdateStatus(const AInfo: TTuiStatusInfo);
begin
  FState.Status := AInfo;
end;

procedure TuiSession.UpdateSide(const AExt: TTuiSideExt);
begin
  FState.Side := AExt;
end;

function TuiSession.ApplyEvent(const AEv: TKeyEvent;
  out AEffects: array of TTuiEffect): Integer;
var
  LMap: TTuiInputMap;
begin
  { S19：composer 编辑键先交 core IInputEditor（字符/退格/移动/undo/redo/
    选区/Shift+Enter 换行）；仅无修饰 Enter 返回 False → 交给 dispatch 发送。
    kcEnd/kcHome 让位全局导航（回底/回顶），行首/行尾后续切片提供 }
  if (AEv.Code <> kcEnd) and (AEv.Code <> kcHome) and
    FEditor.HandleKey(AEv) then
  begin
    SyncComposerFromEditor;
    Exit(0);
  end;
  LMap := TuiMapKey(AEv, FViewH);
  if not LMap.Handled then
    Exit(0);
  Result := ApplyAction(LMap.Action, LMap.Arg, LMap.ArgStr, AEffects);
end;

{ S19：editor 内容 → reducer 状态镜像（dispatch 只读 Text；slash 判定重建） }
procedure TuiSession.SyncComposerFromEditor;
var
  LText, LFilter: string;
  LSpace: Integer;
begin
  LText := FEditor.Content;
  FState.Composer.Input.Text := LText;
  FState.Composer.Input.Cursor := System.Length(LText);
  if (LText <> '') and (LText[1] = '/') then
  begin
    FState.Composer.SlashMode := True;
    LFilter := System.Copy(LText, 2, System.Length(LText) - 1);
    LSpace := Pos(' ', LFilter);
    if LSpace > 0 then
      LFilter := System.Copy(LFilter, 1, LSpace - 1);
    FState.SlashFilter := LFilter;
    FState.SlashSel := 0;
    FState.Mode := tmSlashMenu;
  end
  else
  begin
    FState.Composer.SlashMode := False;
    FState.SlashFilter := '';
    if FState.Mode = tmSlashMenu then
      FState.Mode := tmNormal;
  end;
end;

function TuiSession.EditorContent: string;
begin
  Result := FEditor.Content;
end;

function TuiSession.ApplyAction(AAction: TTuiAction; AArg: Int64;
  const AArgStr: string; out AEffects: array of TTuiEffect): Integer;
var
  LI: Integer;
begin
  { S19：编辑类 action 直接路由进 core IInputEditor（避免镜像双写），
     slash 状态由 SyncComposerFromEditor 统一重建；dispatch 类不 sync
     （dispatch 内部管理 slash 状态，sync 会把退出/清空还原） }
  case AAction of
    taTypeChar:
      begin
        { AArgStr 可能是多字符串（测试直接传）；逐码点插入。
          UTF8CodePointAt 为 0-based 码点索引 }
        LI := 0;
        while LI < UTF8Length(AArgStr) do
        begin
          FEditor.InsertChar(UTF8CodePointAt(AArgStr, LI));
          Inc(LI);
        end;
        SyncComposerFromEditor;
      end;
    taBackspace:
      begin
        FEditor.DeleteBackward;
        SyncComposerFromEditor;
      end;
    taComposerMove:
      begin
        if AArg < 0 then
          FEditor.MoveLeft
        else
          FEditor.MoveRight;
        SyncComposerFromEditor;
      end;
    taEnter:
      begin
        Result := TuiDispatch(FState, AAction, AArg, AArgStr, AEffects);
        { 发送后 dispatch 清空镜像 → 同步清空 editor }
        if FState.Composer.Input.Text = '' then
          FEditor.Clear;
      end;
    else
      Result := TuiDispatch(FState, AAction, AArg, AArgStr, AEffects);
  end;
end;

procedure TuiSession.RenderViewport(ABuf: TBuffer; const ALayout: TTuiLayout);
var
  LFold: TScrollbackFoldOptions;
begin
  LFold := Default(TScrollbackFoldOptions);
  LFold.ToolResultRows := kFoldToolResultRows;
  LFold.GroupMax := kFoldGroupMax;
  LFold.Expanded := FState.FoldExpanded;
  FRenderer.RenderSel(FModel, ViewRow0(ALayout.Scrollback.Height), ABuf,
    DefaultRenderTheme(FTheme), LFold, FSelection, ALayout.Scrollback.Height,
    ALayout.Scrollback.Y);
  { 新内容指示（UX §1.3）：smFixed 且有未读行 → 视口顶行 ▼ N new }
  if FAnimEnabled and (FState.View.Mode = smFixed) and (FUnseenRows > 0) then
    ABuf.SetString(ALayout.Scrollback.X, ALayout.Scrollback.Y,
      '▼ ' + IntToStr(FUnseenRows) + ' new（Ctrl+L 回底）',
      ThemeStyleFocus(FTheme));
end;

{ 右栏面板栈（LAYOUT §4.1/§4.2）：Budget → Context → Tools 垂直栈；
  每面板最小高（标题+1 行），放不下整块隐藏；数据 = TTuiStatusInfo + TTuiSideExt }
procedure TuiSession.RenderSide(ABuf: TBuffer; const ALayout: TTuiLayout);
const
  kPanelMinH = 2;
var
  LX, LY: Integer;
  LText: string;
  LRow: Integer;
  LTool: string;
  LSub: TSubagentInfo;
begin
  if ALayout.Side.Width = 0 then
    Exit;
  LX := ALayout.Side.X;
  LY := ALayout.Side.Y;
  { Budget：占位条（▓░░ 按 BudgetPct） }
  if ALayout.Side.Height >= kPanelMinH then
  begin
    LText := ' Budget ';
    if System.Length(LText) > ALayout.Side.Width then
      LText := System.Copy(LText, 1, ALayout.Side.Width);
    ABuf.SetString(LX, LY, LText, ThemeStyleFocus(FTheme));
    if ALayout.Side.Height >= kPanelMinH + 1 then
    begin
      LText := '';
      while System.Length(LText) <
        (FState.Status.BudgetPct * ALayout.Side.Width) div 100 do
        LText := LText + '▓';
      while System.Length(LText) < ALayout.Side.Width do
        LText := LText + '░';
      ABuf.SetString(LX, LY + 1, LText, ThemeStyleDim(FTheme));
      LRow := LY + 2;
    end
    else
      LRow := LY + 1;
  end
  else
    LRow := LY;
  { Context：model / session / root }
  if ALayout.Side.Bottom - LRow >= kPanelMinH then
  begin
    LText := ' Context ';
    if System.Length(LText) > ALayout.Side.Width then
      LText := System.Copy(LText, 1, ALayout.Side.Width);
    ABuf.SetString(LX, LRow, LText, ThemeStyleFocus(FTheme));
    LRow := LRow + 1;
    LText := FState.Side.Model;
    if LText = '' then
      LText := 'model —';
    if System.Length(LText) > ALayout.Side.Width then
      LText := System.Copy(LText, 1, ALayout.Side.Width);
    ABuf.SetString(LX, LRow, LText, ThemeStyleText(FTheme));
    LRow := LRow + 1;
    LText := FState.Status.SessionId;
    if LText = '' then
      LText := 'session —';
    if System.Length(LText) > ALayout.Side.Width then
      LText := System.Copy(LText, 1, ALayout.Side.Width);
    ABuf.SetString(LX, LRow, LText, ThemeStyleDim(FTheme));
    LRow := LRow + 1;
  end;
  { Tools：RecentTools 列表（面板高不够则整块隐藏） }
  if ALayout.Side.Bottom - LRow >= kPanelMinH then
  begin
    LText := ' Tools ';
    if System.Length(LText) > ALayout.Side.Width then
      LText := System.Copy(LText, 1, ALayout.Side.Width);
    ABuf.SetString(LX, LRow, LText, ThemeStyleFocus(FTheme));
    LRow := LRow + 1;
    if System.Length(FState.Side.RecentTools) = 0 then
    begin
      LText := '▸ —';
      if System.Length(LText) > ALayout.Side.Width then
        LText := System.Copy(LText, 1, ALayout.Side.Width);
      ABuf.SetString(LX, LRow, LText, ThemeStyleDim(FTheme));
    end
    else
      for LTool in FState.Side.RecentTools do
      begin
        if LRow >= ALayout.Side.Bottom then
          Break;
        LText := '▸ ' + LTool;
        if System.Length(LText) > ALayout.Side.Width then
          LText := System.Copy(LText, 1, ALayout.Side.Width);
        ABuf.SetString(LX, LRow, LText, ThemeStyleText(FTheme));
        LRow := LRow + 1;
      end;
  end;
  { Subagents：第 4 面板（VIEWS.md §3.2；空态整块隐藏） }
  if System.Length(FState.Side.Subagents) > 0 then
    if ALayout.Side.Bottom - LRow >= kPanelMinH then
    begin
      LText := ' Subagents ';
      if System.Length(LText) > ALayout.Side.Width then
        LText := System.Copy(LText, 1, ALayout.Side.Width);
      ABuf.SetString(LX, LRow, LText, ThemeStyleFocus(FTheme));
      LRow := LRow + 1;
      for LSub in FState.Side.Subagents do
      begin
        if LRow >= ALayout.Side.Bottom then
          Break;
        RenderSubagentRow(ABuf, LX, LRow, ALayout.Side.Width, LSub);
        LRow := LRow + 1;
      end;
    end;
end;

{ 子代理行：状态点 + 名称（截断）+ 耗时（右对齐） }
procedure TuiSession.RenderSubagentRow(ABuf: TBuffer; AX, ARow, AWidth: Integer;
  const ASub: TSubagentInfo);
var
  LText: string;
  LStyle: TStyle;
  LElapsed: Int64;
  LDur: string;
  LMaxName: Integer;
begin
  case ASub.Status of
    ssRunning: begin
      LText := '●';
      LStyle := ThemeStyleFocus(FTheme);
    end;
    ssFailed: begin
      LText := '✗';
      LStyle := StyleFg(FTheme.Err);
    end;
    else begin
      LText := '○';
      LStyle := ThemeStyleDim(FTheme);
    end;
  end;
  ABuf.SetString(AX, ARow, LText, LStyle);
  { 耗时：running 用当前秒推进；done/failed 用完成时刻（缺省回退 StartedAt） }
  if ASub.Status = ssRunning then
    LElapsed := Trunc(FNowSeconds - ASub.StartedAt)
  else
    LElapsed := Trunc(ASub.DoneAt - ASub.StartedAt);
  if LElapsed < 0 then
    LElapsed := 0;
  LDur := FormatDuration(LElapsed);
  { 名称截断留出状态点 + 耗时（≥6 列） }
  LMaxName := AWidth - System.Length(LDur) - 2;
  if LMaxName < 1 then
    LMaxName := 1;
  LText := System.Copy(ASub.Name, 1, LMaxName);
  ABuf.SetString(AX + 2, ARow, LText, ThemeStyleText(FTheme));
  ABuf.SetString(AX + AWidth - System.Length(LDur), ARow, LDur,
    ThemeStyleDim(FTheme));
end;

{ 动画帧号：秒 × 帧率（AppLoop OnTick 以秒注入时钟） }
function TuiSession.AnimFrame: QWord;
begin
  Result := Trunc(FNowSeconds * kMotionFps);
end;

{ 秒 → '42s' / '1m 3s' }
function TuiSession.FormatDuration(ASeconds: Int64): string;
begin
  if ASeconds >= 60 then
    Result := IntToStr(ASeconds div 60) + 'm ' + IntToStr(ASeconds mod 60) + 's'
  else
    Result := IntToStr(ASeconds) + 's';
end;

procedure TuiSession.RenderHint(ABuf: TBuffer; const ALayout: TTuiLayout);
var
  LText: string;
begin
  if WorkbenchActive(ALayout) then
    Exit;
  if ALayout.Hint.Height < 1 then
    Exit;
  ABuf.ClearRect(ALayout.Hint);
  LText := 'Enter 发送 · Esc 取消 · Ctrl+L 回底 · / 命令 · Ctrl+C 中断';
  if System.Length(LText) > ALayout.Hint.Width then
    LText := System.Copy(LText, 1, ALayout.Hint.Width);
  ABuf.SetString(ALayout.Hint.X, ALayout.Hint.Y, LText, ThemeStyleDim(FTheme));
end;

procedure TuiSession.RenderStatusLine(ABuf: TBuffer; const ALayout: TTuiLayout);
var
  LText: string;
  LFrame: QWord;
  LStyle: TStyle;
  LSpin: string;
  LShimmer: Single;
  LBandPos, LCol, LEnd: Integer;
  LX0, LXMax: Integer;
  LWB: Boolean;
begin
  LWB := WorkbenchActive(ALayout);
  if LWB then
  begin
    LX0 := ALayout.Workbench.X + 2;
    LXMax := ALayout.Workbench.X + ALayout.Workbench.Width - 2;
    { 状态行 = 容器内最暗层（fg1/Dim；WORKBENCH §3.1 Surface 底） }
    ABuf.FillRect(TRect.Make(LX0, ALayout.Workbench.Bottom - 2,
      LXMax - LX0, 1), ' ', StyleFgBg(FTheme.Soft, FTheme.Surface));
    LText := TuiStatusLine(FState.Status) + '  ' +
      'Enter 发送 · Esc 取消 · Ctrl+L 回底 · / 命令 · Ctrl+C 中断';
  end
  else
  begin
    LX0 := ALayout.Status.X;
    LXMax := ALayout.Status.X + ALayout.Status.Width;
    ABuf.ClearRect(ALayout.Status);
    LText := TuiStatusLine(FState.Status);
  end;
  { 动画（UX §1.3）：running → spinner 帧 + 状态文本 shimmer 扫描 + 呼吸光标 }
  LFrame := AnimFrame;
  if FAnimEnabled and (FState.Status.State = 'running') then
  begin
    { spinner 每字符 3 字节（kSpinnerFrames UTF-8），按字符取 }
    LSpin := System.Copy(kSpinnerFrames, SpinnerFrame(LFrame) * 3 + 1, 3);
    LStyle := StyleFg(ColorInterp(FTheme.Dim, FTheme.RowFocus,
      BreathingT(LFrame)));
  end
  else
    LStyle := ThemeStyleDim(FTheme);
  { 主体截断预留动画余量（spinner 4 + 呼吸 3 列），spinner 永不被砍 }
  if System.Length(LText) > LXMax - LX0 - 7 then
    LText := System.Copy(LText, 1, LXMax - LX0 - 7);
  if FAnimEnabled and (FState.Status.State = 'running') then
    LText := LText + ' ' + LSpin;
  ABuf.SetString(LX0, ALayout.Workbench.Bottom - 2, LText, LStyle);
  { shimmer band=5 扫描（整行之后覆盖写，避免被基样式压掉） }
  if FAnimEnabled and (FState.Status.State = 'running') then
  begin
    LShimmer := ShimmerScan(LFrame);
    LBandPos := Trunc(LShimmer * System.Length(LText));
    LEnd := LBandPos + 5;
    if LEnd > System.Length(LText) then
      LEnd := System.Length(LText);
    if LEnd > LBandPos then
      ABuf.SetString(LX0 + LBandPos, ALayout.Workbench.Bottom - 2,
        System.Copy(LText, LBandPos + 1, LEnd - LBandPos),
        ThemeStyleFocus(FTheme));
    { 呼吸光标后缀（预算 1 行；最后写） }
    if System.Length(LText) + 1 < LXMax - LX0 then
      ABuf.SetString(LX0 + System.Length(LText),
        ALayout.Workbench.Bottom - 2, '▍',
        StyleFg(ColorInterp(FTheme.Dim, FTheme.RowFocus,
        BreathingT(AnimFrame))));
  end;
end;

{ 工作台容器（WORKBENCH §1-2）：圆角边框包输入行（normal/wide）；
  narrow 去边框。边框静态（Border 色），内容行 Surface 底。 }
procedure TuiSession.RenderWorkbenchFrame(ABuf: TBuffer;
  const ALayout: TTuiLayout);
var
  LBorder: string;
  LStyle: TStyle;
  LI: Integer;
begin
  if not WorkbenchActive(ALayout) then
    Exit;
  LStyle := ThemeStyleBorder(FTheme);
  { 顶边 + 标题（工作台 · composer，嵌入顶边，标题后补 ─ 至右角）}
  LBorder := '╭─ 工作台 · composer ─';
  while System.Length(LBorder) < ALayout.Workbench.Width - 1 do
    LBorder := LBorder + '─';
  ABuf.SetString(ALayout.Workbench.X, ALayout.Workbench.Y, LBorder, LStyle);
  ABuf.SetString(ALayout.Workbench.Right, ALayout.Workbench.Y, '╮', LStyle);
  { 左右竖边（容器内各行）}
  for LI := ALayout.Workbench.Y + 1 to ALayout.Workbench.Bottom - 1 do
  begin
    ABuf.SetString(ALayout.Workbench.X, LI, '│', LStyle);
    ABuf.SetString(ALayout.Workbench.Right, LI, '│', LStyle);
  end;
  { 底边 }
  LBorder := '╰';
  while System.Length(LBorder) < ALayout.Workbench.Width - 1 do
    LBorder := LBorder + '─';
  LBorder := LBorder + '╯';
  ABuf.SetString(ALayout.Workbench.X, ALayout.Workbench.Bottom - 1, LBorder,
    LStyle);
end;

{ 工作台启用（非 narrow/short） }
function TuiSession.WorkbenchActive(const ALayout: TTuiLayout): Boolean;
begin
  Result := (ALayout.Breakpoint <> bpNarrow) and
    (ALayout.HeightClass <> hcShort);
end;

procedure TuiSession.RenderComposer(ABuf: TBuffer; const ALayout: TTuiLayout);
var
  LCur: TPosition;
  LCell: TCell;
  LStyle: TStyle;
  LEditorArea: TRect;
begin
  RenderWorkbenchFrame(ABuf, ALayout);
  if WorkbenchActive(ALayout) then
  begin
    { 输入区 = 容器内（左侧 '❯' 提示 + editor 内容）；多行由 editor 绘制 }
    LEditorArea := TRect.Make(ALayout.Composer.X + 3, ALayout.Composer.Y,
      ALayout.Composer.Width - 3, ALayout.Composer.Height);
    { 输入区 = 容器内最亮层（fg0；WORKBENCH §3.1 Surface 底） }
    ABuf.FillRect(ALayout.Composer, ' ',
      StyleFgBg(FTheme.Text, FTheme.Surface));
    ABuf.SetString(ALayout.Composer.X + 1, ALayout.Composer.Y, '❯',
      StyleFgBg(FTheme.Soft, FTheme.Surface));
    FEditor.Render(LEditorArea, ABuf);
    { 光标（editor 不画）：反转 cell；越界则省略 }
    LCur := FEditor.CursorScreenPos(LEditorArea);
    if (LCur.X < LEditorArea.Right) and (LCur.Y < LEditorArea.Bottom) then
    begin
      LStyle := StyleFgBg(FTheme.Primary, FTheme.Text);
      if LCur.X < ABuf.Width then
      begin
        LCell := ABuf.CellAt(LCur.X, LCur.Y)^;
        LCell.Fg := FTheme.Text;
        LCell.Bg := FTheme.Primary;
        ABuf.CellAt(LCur.X, LCur.Y)^ := LCell;
        ABuf.DirtyRows := ABuf.DirtyRows or (QWord(1) shl LCur.Y);
      end;
    end;
  end
  else
  begin
    LEditorArea := TRect.Make(ALayout.Composer.X + 3, ALayout.Composer.Y,
      ALayout.Composer.Width - 3, 1);
    ABuf.ClearRect(TRect.Make(ALayout.Composer.X, ALayout.Composer.Y,
      ALayout.Composer.Width, 1));
    ABuf.SetString(ALayout.Composer.X, ALayout.Composer.Y, '❯',
      ThemeStyleText(FTheme));
    FEditor.Render(LEditorArea, ABuf);
    LCur := FEditor.CursorScreenPos(LEditorArea);
    if (LCur.X < ALayout.Composer.X + ALayout.Composer.Width) and
      (LCur.Y = ALayout.Composer.Y) then
    begin
      LStyle := StyleFgBg(FTheme.Primary, FTheme.Text);
      if LCur.X < ABuf.Width then
      begin
        LCell := ABuf.CellAt(LCur.X, LCur.Y)^;
        LCell.Fg := FTheme.Text;
        LCell.Bg := FTheme.Primary;
        ABuf.CellAt(LCur.X, LCur.Y)^ := LCell;
        ABuf.DirtyRows := ABuf.DirtyRows or (QWord(1) shl LCur.Y);
      end;
    end;
  end;
end;

{ slash 弹出层（LAYOUT §5.2）：覆盖 scrollback 底部 1-2 行，不占布局 rect；
  独立于 Hint 行 → narrow/short 档均可用。composer 输入保留（Esc 恢复）。 }
{ slash 弹出层（UX §4.2）：filter 行 + 分组列表（组头 Dim 小字、选中行 Accent
  底 + ▸、fuzzy 命中反色）+ 空态 + 提示行；自底向上叠，超高截断 }
procedure TuiSession.RenderSlashMenu(ABuf: TBuffer; const ALayout: TTuiLayout);
var
  LCmds: TuiCommandMetaArray;
  LFilter: string;
  LHits: array[0..7] of Integer;
  LMatched: array of TuiCommandMeta;
  LGroups: array of TuiSlashGroup;
  LI, LJ, LK: Integer;
  LRow, LRowBase: Integer;
  LText: string;
  LStyle: TStyle;
  LGroup: TuiSlashGroup;
  LSelIdx: Integer;
  LName: string;
  LCol: Integer;
  LDesc: string;
begin
  if not FState.Composer.SlashMode then
    Exit;
  LCmds := TuiSlashCommands;
  LFilter := FState.SlashFilter;
  { 匹配列表（顺序 = 命令表序 = 组内序） }
  SetLength(LMatched, 0);
  SetLength(LGroups, 0);
  for LI := 0 to System.Length(LCmds) - 1 do
    if TuiSlashMatch(LFilter, LCmds[LI].Name, LHits) then
    begin
      System.SetLength(LMatched, System.Length(LMatched) + 1);
      LMatched[System.Length(LMatched) - 1] := LCmds[LI];
      if (System.Length(LGroups) = 0) or
        (LGroups[System.Length(LGroups) - 1] <> LCmds[LI].Group) then
      begin
        System.SetLength(LGroups, System.Length(LGroups) + 1);
        LGroups[System.Length(LGroups) - 1] := LCmds[LI].Group;
      end;
    end;
  LSelIdx := FState.SlashSel;
  if (LSelIdx >= System.Length(LMatched)) and (System.Length(LMatched) > 0) then
    LSelIdx := System.Length(LMatched) - 1;
  { 列表从底向上叠：提示行 + 列表 + filter 行 }
  LRowBase := ALayout.Scrollback.Bottom;
  { 提示行 }
  Dec(LRowBase);
  LText := '↑↓ 选择 · Tab 补全 · Enter 执行 · Esc 关闭';
  if System.Length(LText) > ALayout.Scrollback.Width then
    LText := System.Copy(LText, 1, ALayout.Scrollback.Width);
  ABuf.SetString(0, LRowBase, LText, ThemeStyleDim(FTheme));
  { 列表（空态单行） }
  if System.Length(LMatched) = 0 then
  begin
    LText := 'no matching commands';
    if System.Length(LText) > ALayout.Scrollback.Width then
      LText := System.Copy(LText, 1, ALayout.Scrollback.Width);
    ABuf.SetString(0, LRowBase, LText, ThemeStyleDim(FTheme));
    Dec(LRowBase);
  end
  else
  begin
    LK := 0;
    for LI := 0 to System.Length(LGroups) - 1 do
    begin
      LGroup := LGroups[LI];
      { 组头 }
      Dec(LRowBase);
      LText := '  ' + TuiSlashGroupName(LGroup);
      if System.Length(LText) > ALayout.Scrollback.Width then
        LText := System.Copy(LText, 1, ALayout.Scrollback.Width);
      ABuf.SetString(0, LRowBase, LText, ThemeStyleDim(FTheme));
      { 组内命令 }
      while (LK < System.Length(LMatched)) and (LMatched[LK].Group = LGroup) do
      begin
        Dec(LRowBase);
        LName := LMatched[LK].Name;
        if LK = LSelIdx then
          LStyle := StyleFgBg(FTheme.Text, FTheme.Primary)
        else
          LStyle := ThemeStyleText(FTheme);
        LCol := 0;
        { ▸ 或缩进 + 图标 }
        if LK = LSelIdx then
        begin
          ABuf.SetString(LCol, LRowBase, '▸ ', LStyle);
          LCol := LCol + 2;
        end
        else
        begin
          ABuf.SetString(LCol, LRowBase, '  ', LStyle);
          LCol := LCol + 2;
        end;
        ABuf.SetString(LCol, LRowBase, LMatched[LK].Icon + ' ', LStyle);
        LCol := LCol + System.Length(LMatched[LK].Icon) + 1;
        { 命令名 + fuzzy 命中反色 }
        if LK = LSelIdx then
          ABuf.SetString(LCol, LRowBase, LName, LStyle)
        else if TuiSlashMatch(LFilter, LName, LHits) then
        begin
          LCol := LCol + WriteSlashName(ABuf, LRowBase, LCol, LName, LHits);
          LCol := LCol + 0;
        end
        else
          ABuf.SetString(LCol, LRowBase, LName, LStyle);
        LCol := LCol + System.Length(LName);
        { 描述（宽裕时右对齐；选中行不显描述，省宽度给 ▸） }
        if (LCol + 3 + System.Length(LMatched[LK].Desc) <
          ALayout.Scrollback.Width) and (LK <> LSelIdx) then
        begin
          LDesc := System.Copy(LMatched[LK].Desc, 1,
            ALayout.Scrollback.Width - LCol - 2);
          ABuf.SetString(ALayout.Scrollback.Width - System.Length(LDesc),
            LRowBase, LDesc, ThemeStyleSoft(FTheme));
        end;
        Inc(LK);
      end;
    end;
  end;
  { filter 行 }
  Dec(LRowBase);
  LText := '/ ' + LFilter;
  ABuf.SetString(0, LRowBase, LText, ThemeStyleText(FTheme));
  LCol := System.Length(LText);
  if (LSelIdx >= 0) and (LSelIdx < System.Length(LMatched)) then
  begin
    LText := '  ▸ ' + LMatched[LSelIdx].Name + '  ' + LMatched[LSelIdx].Desc;
    if LCol + System.Length(LText) < ALayout.Scrollback.Width then
      ABuf.SetString(LCol, LRowBase, LText, ThemeStyleSoft(FTheme));
  end;
  { 列表上方清残 }
  if LRowBase > ALayout.Scrollback.Y then
    ABuf.ClearRect(TRect.Make(0, ALayout.Scrollback.Y, ALayout.Scrollback.Width,
      LRowBase - ALayout.Scrollback.Y));
end;

{ fuzzy 命中子串反色（write 分段；返回写过的列数） }
function TuiSession.WriteSlashName(ABuf: TBuffer; ARow: Integer; ACol: Integer;
  const AName: string; const AHits: array of Integer): Integer;
var
  LSeg: string;
  LI, LPrev, LByte: Integer;
begin
  Result := 0;
  LPrev := 1;
  for LI := 0 to System.Length(AHits) - 1 do
  begin
    LByte := AHits[LI];
    if LByte < LPrev then
      Continue;
    if LByte > LPrev then
    begin
      LSeg := System.Copy(AName, LPrev, LByte - LPrev);
      ABuf.SetString(ACol, ARow, LSeg, ThemeStyleText(FTheme));
      Inc(ACol, System.Length(LSeg));
      Inc(Result, System.Length(LSeg));
    end;
    LSeg := System.Copy(AName, LByte, 1);
    ABuf.SetString(ACol, ARow, LSeg, StyleInverted(ThemeStyleText(FTheme)));
    Inc(ACol, System.Length(LSeg));
    Inc(Result, System.Length(LSeg));
    LPrev := LByte + 1;
  end;
  if LPrev <= System.Length(AName) then
  begin
    LSeg := System.Copy(AName, LPrev, System.Length(AName) - LPrev + 1);
    ABuf.SetString(ACol, ARow, LSeg, ThemeStyleText(FTheme));
    Inc(Result, System.Length(LSeg));
  end;
end;

procedure TuiSession.Render(ABuf: TBuffer);
var
  L: TTuiLayout;
  LTotal: Int64;
begin
  { S19：输入行数（多行编辑器行数）→ Workbench 动态高 }
  L := TuiLayout(ABuf.Width, ABuf.Height, FState.PanelsVisible,
    FEditor.LineCount);
  FViewH := L.Scrollback.Height;
  FModel.SetWrapWidth(ABuf.Width);
  { 未读行追踪：follow 消费增量；fixed 累计 }
  LTotal := FModel.TotalRows;
  if FState.View.Mode = smFollow then
  begin
    FUnseenRows := 0;
    FLastSeenRows := LTotal;
  end
  else if LTotal > FLastSeenRows then
    FUnseenRows := LTotal - FLastSeenRows;
  RenderViewport(ABuf, L);
  RenderSide(ABuf, L);
  RenderHint(ABuf, L);
  RenderStatusLine(ABuf, L);
  RenderComposer(ABuf, L);
  RenderSlashMenu(ABuf, L);
end;

end.
