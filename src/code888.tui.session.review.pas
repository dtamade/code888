{ S45g —— 复核 overlay 控制器（组合面）：diff 复核的**发现/决策/渲染整块**。
  归属：从 `code888.tui.session` 搬出的复核面——复核态开关与行数、差异发现
  （经 workspace 只读桥查仓）、复核键路、决策装配、overlay 绘制。

  持有什么：一件**复核瞬态态**（FReview：开合 / 游标 / 选中 hunk / 决策 /
  消息）。复核**不产出**持久化快照——它是 loop 触发的临时对照面。
  不持有什么：reducer 状态（只读借用 `FState`，仅供 ApplyEvent 判开合）；
    主题（构造期传值）；以及四条跨关注点口——差异查询（workspace 只读桥，
    loop 注入；nil=fail-closed）、本会话免问标记、复核恢复钩子、动作派发
    （`taReviewRestore` 交回 reducer 时标由会话侧 ScrollNowSec 单源给出）。

  纯度：差异发现装配 / 渲染行构造 / 键路分类 / 决策映射 / 脚注文案的决策
    单源在 `code888.tui.session.view.review`（ReviewDiscover / ReviewRenderRows /
    ReviewKey / ReviewDecide / ReviewHint）——本单元只执行、只编排。
}
unit code888.tui.session.review;

interface

uses
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  code888.tui.app,
  code888.tui.port,
  code888.tui.review,
  code888.tui.theme,
  code888.tui.modal,
  code888.tui.layout,
  code888.tui.session.view.modal,
  code888.tui.session.view.review,
  code888.tui.session.view.seam;

type
  TSessionTheme = code888.tui.theme.TTuiTheme;


type
  TSessionLayout = code888.tui.layout.TTuiLayout;
  PTuiState = ^TTuiState;
  TSessionReviewRestoreFn = code888.tui.session.view.seam.TSessionReviewRestoreFn;
  { 恢复钩子的**字段地址**——钩子由 loop 经 public 属性在构造之后注入，
    按值拷会永远停在 nil，故借地址。 }
  PTSessionReviewRestoreFn = ^TSessionReviewRestoreFn;
  { 差异查询（workspace 只读桥；out 形参按桥签名原样注入） }
  TReviewQueryFn = function(const ARoot, ARev: string;
    out AHunks: TWorkspaceDiffHunkArray; out AErr: string): Boolean of object;
  { 动作派发（reducer 面；决策落账后关复核走本窄口） }
  TDispatchMsgFn = function(const AMsg: TTuiMsg;
    out AEffects: array of TTuiEffect): Integer of object;

  TReviewCtl = class
  public
    constructor Create(AState: PTuiState; const ATheme: TSessionTheme;
      AQuery: TReviewQueryFn; ADispatch: TDispatchMsgFn;
      ASessionAccept: PBoolean; AOnRestore: PTSessionReviewRestoreFn);
    { P2-165 热切换：复核 overlay 渲染配色换装。 }
    procedure SetTheme(const ATheme: TSessionTheme);
    destructor Destroy; override;

    { 复核态只读出口（ApplyEvent 判开合、loop 消费行数） }
    function IsOpen: Boolean;
    function RowCount: Integer;
    { 差异查询可用性（workspace 只读桥已注入；nil=fail-closed） }
    function QueryAvailable: Boolean;

    procedure OpenDiff;
    procedure Close;
    function ApplyDecision(out AEffects: array of TTuiEffect): Integer;
    function KeyEvent(AKey: TReviewKey;
      out AEffects: array of TTuiEffect): Integer;
    procedure RenderOverlay(ABuf: TBuffer; const ALayout: TSessionLayout);
  private
    FState: PTuiState;
    FTheme: TSessionTheme;
    FQuery: TReviewQueryFn;
    POnRestore: PTSessionReviewRestoreFn;
    FDispatch: TDispatchMsgFn;
    PSessionAccept: PBoolean;
    FReview: TReviewState;

    function QueryCb(const ARoot, ARev: string;
      out AHunks: TWorkspaceDiffHunkArray; out AErr: string): Boolean;
    procedure CloseCb;
  end;

implementation

uses
  nextpas.core.tui.style;

constructor TReviewCtl.Create(AState: PTuiState; const ATheme: TSessionTheme;
  AQuery: TReviewQueryFn; ADispatch: TDispatchMsgFn;
  ASessionAccept: PBoolean; AOnRestore: PTSessionReviewRestoreFn);
begin
  inherited Create;
  FState := AState;
  FTheme := ATheme;
  FQuery := AQuery;
  POnRestore := AOnRestore;
  FDispatch := ADispatch;
  PSessionAccept := ASessionAccept;
end;

procedure TReviewCtl.SetTheme(const ATheme: TSessionTheme);
begin
  FTheme := ATheme;
end;

destructor TReviewCtl.Destroy;
begin
  inherited Destroy;
end;

function TReviewCtl.IsOpen: Boolean;
begin
  Result := FReview.Open;
end;

function TReviewCtl.RowCount: Integer;
var
  Rows: TStringArray;
begin
  if not FReview.Open then
    Exit(0);
  Rows := SessionViewReviewRenderRows(FReview);
  Result := System.Length(Rows);
end;

function TReviewCtl.QueryAvailable: Boolean;
begin
  Result := FQuery <> nil;
end;

procedure TReviewCtl.OpenDiff;
var
  LMsg: string;
begin
  { 差异发现装配单源见 session.view（ReviewDiscover 纯装配；与旧内联一致；
    查询经 ReviewQueryCb 注入，空根/HEAD 由 facet 侧固定）。 }
  SessionViewReviewDiscover(FReview, PSessionAccept^, FQuery <> nil,
    @QueryCb, LMsg);
  if LMsg <> '' then
    FReview.Message := LMsg;
end;

procedure TReviewCtl.Close;
begin
  SessionViewReviewClose(FReview);
end;

function TReviewCtl.QueryCb(const ARoot, ARev: string;
  out AHunks: TWorkspaceDiffHunkArray; out AErr: string): Boolean;
begin
  Result := False;
  if FQuery = nil then
    Exit;
  Result := FQuery(ARoot, ARev, AHunks, AErr);
end;

procedure TReviewCtl.CloseCb;
begin
  SessionViewReviewClose(FReview);
end;

function TReviewCtl.ApplyDecision(out AEffects: array of TTuiEffect): Integer;
begin
  { 决策装配单源见 session.view（ReviewDecide 纯装配；与旧内联一致）。 }
  Result := SessionViewReviewDecide(FReview, PSessionAccept^,
    @CloseCb, POnRestore^, AEffects);
end;

function TReviewCtl.KeyEvent(AKey: TReviewKey;
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := 0;
  if not FReview.Open then
    Exit;
  if SessionViewReviewKey(FReview, AKey) then
    Result := ApplyDecision(AEffects);
end;

procedure TReviewCtl.RenderOverlay(ABuf: TBuffer;
  const ALayout: TSessionLayout);
var
  Rows: TStringArray;
  LRow, I, LShow, LMaxVis, LAvail, LCur, LTop: Integer;
  LG: TModalGeom;
  LHint: string;
begin
  if not FReview.Open then
    Exit;
  Rows := SessionViewReviewRenderRows(FReview);
  { 外壳走 modal：标题/[x] + hunk 行 + 动作；行帽 400 由 review 侧守，
    可见窗按 scrollback 高钳制，滚动数学走 modal Track。 }
  LAvail := Integer(ALayout.Scrollback.Height) - 6;
  if LAvail < 1 then
    LAvail := 1;
  if System.Length(Rows) < LAvail then
    LMaxVis := System.Length(Rows)
  else
    LMaxVis := LAvail;
  LG := ModalGeom(ALayout.Scrollback.X, ALayout.Scrollback.Width,
    ALayout.Scrollback.Bottom, ALayout.Scrollback.Y, 76, LMaxVis,
    System.Length(Rows));
  ModalRenderBox(ABuf, LG,
    ' review (y accept / s session / n reject / esc abort; j/k move, space toggle) ',
    FTheme);
  LRow := LG.Y + 3;
  LShow := System.Length(Rows);
  if LShow > LG.ViewH then
    LShow := LG.ViewH;
  { t13g：`FReview.Cursor` 是 **hunk 下标**，而这里画的是**展平行下标**。
    原来两者直接比，只在「光标 hunk 之前每个 hunk 都没有正文」时碰巧相等；
    一旦前面任一 hunk 带差异正文，光标高亮就落到别的行上，而且滚动条
    偏移恒 0 ⇒ 400 个 hunk 时 `j` 键往下走，光标行直接跑出视口。 }
  LCur := SessionViewReviewCursorRow(FReview);
  if LCur < 0 then
    LCur := 0;
  LTop := ModalListTop(LCur, LShow, System.Length(Rows));
  for I := LTop to LTop + LShow - 1 do
  begin
    SessionViewModalPopupRow(ABuf, LG.X + 1, LRow, Rows[I], LG.ContentW,
      I = LCur, False, FTheme);
    Inc(LRow);
  end;
  ModalRenderTrack(ABuf, LG, System.Length(Rows), LTop, FTheme);
  { 脚注单源见 session.view（ReviewHint 纯函数：消息直显/决策映射）。 }
  LHint := SessionViewReviewHint(FReview.Message, FReview.Decision);
  ModalRenderFooter(ABuf, LG, LHint, False, FTheme);
end;

end.
