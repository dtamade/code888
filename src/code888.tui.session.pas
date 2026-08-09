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
  code888.session,
  code888.tui.theme,
  code888.tui.scrollback,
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
    function ViewRow0(AHeight: Integer): Int64;
    function BlockIndexAtRow0: Integer;
    procedure RenderViewport(ABuf: TBuffer; const ALayout: TTuiLayout);
    procedure RenderSide(ABuf: TBuffer; const ALayout: TTuiLayout);
    procedure RenderHint(ABuf: TBuffer; const ALayout: TTuiLayout);
    procedure RenderStatusLine(ABuf: TBuffer; const ALayout: TTuiLayout);
    procedure RenderComposer(ABuf: TBuffer; const ALayout: TTuiLayout);
    procedure RenderSlashMenu(ABuf: TBuffer; const ALayout: TTuiLayout);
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
  end;

implementation

uses
  nextpas.core.text.conv;

constructor TuiSession.Create(const ATheme: TTuiTheme);
begin
  inherited Create;
  FTheme := ATheme;
  FModel := TScrollbackModel.Create;
  FRenderer := TScrollbackRenderer.Create;
  FState := TuiStateInit;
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
  LMap := TuiMapKey(AEv, FViewH);
  if not LMap.Handled then
    Exit(0);
  Result := ApplyAction(LMap.Action, LMap.Arg, LMap.ArgStr, AEffects);
end;

function TuiSession.ApplyAction(AAction: TTuiAction; AArg: Int64;
  const AArgStr: string; out AEffects: array of TTuiEffect): Integer;
begin
  Result := TuiDispatch(FState, AAction, AArg, AArgStr, AEffects);
end;

procedure TuiSession.RenderViewport(ABuf: TBuffer; const ALayout: TTuiLayout);
var
  LFold: TScrollbackFoldOptions;
begin
  LFold := Default(TScrollbackFoldOptions);
  LFold.ToolResultRows := kFoldToolResultRows;
  LFold.GroupMax := kFoldGroupMax;
  LFold.Expanded := FState.FoldExpanded;
  FRenderer.Render(FModel, ViewRow0(ALayout.Scrollback.Height), ABuf,
    DefaultRenderTheme(FTheme), LFold, ALayout.Scrollback.Height,
    ALayout.Scrollback.Y);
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
end;

procedure TuiSession.RenderHint(ABuf: TBuffer; const ALayout: TTuiLayout);
var
  LText: string;
begin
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
begin
  ABuf.ClearRect(ALayout.Status);
  LText := TuiStatusLine(FState.Status);
  if System.Length(LText) > ALayout.Status.Width then
    LText := System.Copy(LText, 1, ALayout.Status.Width);
  ABuf.SetString(ALayout.Status.X, ALayout.Status.Y, LText,
    ThemeStyleDim(FTheme));
end;

procedure TuiSession.RenderComposer(ABuf: TBuffer; const ALayout: TTuiLayout);
var
  LPrompt: string;
  LText: string;
  LCur: Integer;
  LCell: TCell;
  LStyle: TStyle;
begin
  LPrompt := '❯ ';
  ABuf.ClearRect(TRect.Make(ALayout.Composer.X, ALayout.Composer.Y,
    ALayout.Composer.Width, 1));
  LText := LPrompt + FState.Composer.Input.Text;
  if System.Length(LText) > ALayout.Composer.Width then
    LText := System.Copy(LText, 1, ALayout.Composer.Width);
  ABuf.SetString(ALayout.Composer.X, ALayout.Composer.Y, LText,
    ThemeStyleText(FTheme));
  { 光标 cell（Prompt + cursor 位置） }
  LCur := ALayout.Composer.X + System.Length(LPrompt) +
    FState.Composer.Input.Cursor;
  if LCur < ALayout.Composer.X + ALayout.Composer.Width then
  begin
    LStyle := StyleFgBg(FTheme.Primary, FTheme.Text);
    if LCur < ABuf.Width then
    begin
      LCell := ABuf.CellAt(LCur, ALayout.Composer.Y)^;
      LCell.Fg := FTheme.Text;
      LCell.Bg := FTheme.Primary;
      ABuf.CellAt(LCur, ALayout.Composer.Y)^ := LCell;
      ABuf.DirtyRows := ABuf.DirtyRows or
        (QWord(1) shl ALayout.Composer.Y);
    end;
  end;
end;

{ slash 弹出层（LAYOUT §5.2）：覆盖 scrollback 底部 1-2 行，不占布局 rect；
  独立于 Hint 行 → narrow/short 档均可用。composer 输入保留（Esc 恢复）。 }
procedure TuiSession.RenderSlashMenu(ABuf: TBuffer; const ALayout: TTuiLayout);
var
  LRow0, LRow1: Integer;
  LText: string;
  LFilter: string;
  LCmd: TTuiCommand;
  LName: string;
begin
  if not FState.Composer.SlashMode then
    Exit;
  LRow1 := ALayout.Scrollback.Bottom - 1;
  LRow0 := LRow1 - 1;
  if ALayout.Scrollback.Height < 3 then
    LRow0 := LRow1;
  { 行 1：过滤输入 + 匹配命令列表（前缀匹配，按命令名去 / 前缀） }
  LFilter := FState.SlashFilter;
  ABuf.ClearRect(TRect.Make(0, LRow0, ALayout.Scrollback.Width, 1));
  LText := '/ ' + LFilter + '  ▸';
  for LCmd := tcHelp to tcCompact do
  begin
    LName := TuiCommandName(LCmd);
    if (System.Length(LFilter) = 0) or
      (System.Copy(LName, 2, System.Length(LFilter)) = LFilter) then
      LText := LText + ' ' + LName;
  end;
  if System.Length(LText) > ALayout.Scrollback.Width then
    LText := System.Copy(LText, 1, ALayout.Scrollback.Width);
  ABuf.SetString(0, LRow0, LText, ThemeStyleText(FTheme));
  { 行 2：操作提示 }
  ABuf.ClearRect(TRect.Make(0, LRow1, ALayout.Scrollback.Width, 1));
  LText := '↑↓ 选择 · Enter 执行 · Esc 关闭';
  if System.Length(LText) > ALayout.Scrollback.Width then
    LText := System.Copy(LText, 1, ALayout.Scrollback.Width);
  ABuf.SetString(0, LRow1, LText, ThemeStyleDim(FTheme));
end;

procedure TuiSession.Render(ABuf: TBuffer);
var
  L: TTuiLayout;
begin
  L := TuiLayout(ABuf.Width, ABuf.Height, FState.PanelsVisible);
  FViewH := L.Scrollback.Height;
  FModel.SetWrapWidth(ABuf.Width);
  RenderViewport(ABuf, L);
  RenderSide(ABuf, L);
  RenderHint(ABuf, L);
  RenderStatusLine(ABuf, L);
  RenderComposer(ABuf, L);
  RenderSlashMenu(ABuf, L);
end;

end.
