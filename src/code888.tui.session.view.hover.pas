{ 刀 8（S45j）—— 指针 hover：命中测试、三处高亮编排、剥按钮、单击动作定位。

  持有什么：`TSessionClickAction`（单击动作码，命中测试的唯一产物类型）。
  不持有什么：选区（`sel`）、视口首行（`coord`）、消息 payload（`frame`）、
    任何会话状态——命中与高亮全走形参 + 只读借用。

  纯度：hover 的三处高亮（消息行 / mermaid affordance / 节点）各有单源，
    不重复实现。`THoverTarget` 归 `seam`：`session.state` 也要写它，
    而本单元又要读 `state` 的 `TSessionHover`，放这儿就是 2-环。
}

unit code888.tui.session.view.hover;

interface

uses
  code888.tui.app,
  code888.tui.app.view,
  code888.tui.port,
  code888.tui.render,
  code888.tui.scroll,
  code888.tui.scrollback.model,
  code888.tui.scrollback.types,
  code888.tui.session.state,
  code888.tui.session.view.coord,
  code888.tui.session.view.seam,
  code888.version,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.event,
  nextpas.core.tui.modifier,
  nextpas.core.tui.style;

type

  TSessionClickAction = (scaNone, scaCopyMermaid, scaAffordMiss,
    scaCopyNode, scaAllMiss);

function SessionViewHoverBtnStyle(const ACell: TCell;
  AHot: Boolean): TStyle;

function SessionViewHoverBtnPaint(ABuf: TBuffer; ALBX, ALRow, ALBtnW: Integer;
  const AText: string; AHot: Boolean): Boolean;

function SessionViewHoverBtnGeom(AScrollX, AScrollW, AScrollY, ARowY: Integer;
  out ALBX, ALBtnW, ALRow: Integer): Boolean;

procedure SessionViewNodeSpanBold(ABuf: TBuffer; ALX0, ALX1, ALBufRow: Integer;
  ALeftX: Integer; AHot: Boolean);

function SessionViewHoverNodeIdx(const AModel: TScrollbackModel;
  ABlock, ALocal, ACol: Integer): Integer;

function SessionViewHoverHit(const AModel: TScrollbackModel; ARow0: Int64;
  AViewH, AViewTop: Integer; ARenderer: TScrollbackRenderer;
  const ASpans: TTuiLinkOverlay; AX, AY: Integer;
  out ALinkIdx, ANodeIdx: Integer; ALeftX: Integer = 0): THoverTarget;

procedure SessionViewHoverHighlight(ABuf: TBuffer; const AScroll: TRect;
  var AHover: TSessionHover; const AModel: TScrollbackModel;
  ARenderer: TScrollbackRenderer; ARow0: Int64; AViewH: Integer);

{ 剥旧加亮行（与 StripHoverButton 旧内联一致）。 }
procedure SessionViewHoverStrip(ABuf: TBuffer; const AScroll: TRect;
  var AHover: TSessionHover; const AModel: TScrollbackModel;
  ARenderer: TScrollbackRenderer; ARow0: Int64; AViewH: Integer);

{ mermaid 节点 hover 全量重写（与 ApplyNodeHoverHighlight 旧内联一致）。 }
procedure SessionViewNodeHover(ABuf: TBuffer; const AScroll: TRect;
  const AHover: TSessionHover; const AModel: TScrollbackModel;
  ARenderer: TScrollbackRenderer; ARow0: Int64; AViewH: Integer);

function SessionViewApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
  AX, AY: Integer; ANowMs: Int64; AViewTop: Integer;
  var AHover: TSessionHover; const ASpans: TTuiLinkOverlay;
  var ANavHover: Integer; var AView: TTuiViewState; ATotalRows, AViewH: Integer;
  AScrollActive: Boolean; const ATrack: TRect;
  var ARegion: TuiScrollRegion; var AFx: array of TTuiEffect;
  ARow0: Int64; const AModel: TScrollbackModel; ARenderer: TScrollbackRenderer;
  const ATicks: array of TNavTickCellJump; ATickAt, ATickJumpPos: Integer;
  AOnDown: TSessionMouseDownFn; AOnDrag: TSessionMouseDragFn;
  AOnUp: TSessionMouseUpFn; AOnTickJump: TSessionTickJumpFn;
  AOnJumpScroll: TSessionJumpScrollFn; ALeftX: Integer = 0;
  AWheelLines: Integer = CODE888_TUI_SCROLL_WHEEL_LINES): Boolean;

function SessionViewClickAction(ARow0: Int64; AViewH: Integer;
  const AModel: TScrollbackModel; ARenderer: TScrollbackRenderer;
  AX, AY: Integer; AOnRoot: TSessionClickRootFn;
  AOnRootId: TSessionClickRootIdFn; AOnFolded: TSessionClickFoldedFn;
  out AMermaid, AFoldToggle, ANode, ARootOpen: string;
  out ARootFolded: Boolean; out AClear: Boolean;
  ALeftX: Integer = 0): TSessionClickAction;

implementation

function SessionViewHoverBtnStyle(const ACell: TCell;
  AHot: Boolean): TStyle;
begin
  Result := Default(TStyle);
  Result.Fg := ACell.Fg;
  Result.Bg := ACell.Bg;
  Result.Ul := ACell.Ul;
  if AHot then
  begin
    Result.AddMod := [mbBold, mbUnderlined];
    Result.SubMod := [];
  end
  else
  begin
    Result.AddMod := [];
    Result.SubMod := [mbBold, mbUnderlined];
  end;
end;

function SessionViewHoverBtnPaint(ABuf: TBuffer; ALBX, ALRow, ALBtnW: Integer;
  const AText: string; AHot: Boolean): Boolean;
var
  LCell: PCell;
begin
  Result := False;
  LCell := ABuf.CellAt(ALBX, ALRow);
  if LCell = nil then
    Exit;
  ABuf.SetStringN(ALBX, ALRow, AText, ALBtnW,
    SessionViewHoverBtnStyle(LCell^, AHot));
  Result := True;
end;

function SessionViewHoverBtnGeom(AScrollX, AScrollW, AScrollY, ARowY: Integer;
  out ALBX, ALBtnW, ALRow: Integer): Boolean;
var
  LRight: Integer;
begin
  Result := False;
  ALRow := ARowY + AScrollY;
  ALBX := AScrollX + kMermaidButtonCol;
  ALBtnW := System.Length(kMermaidButtonText);
  LRight := AScrollX + AScrollW;
  if LRight - ALBX < 1 then
    Exit;
  if ALBX + ALBtnW > LRight then
    ALBtnW := LRight - ALBX;
  Result := True;
end;

procedure SessionViewNodeSpanBold(ABuf: TBuffer; ALX0, ALX1, ALBufRow: Integer;
  ALeftX: Integer; AHot: Boolean);
var
  LX: Integer;
  LCell: PCell;
begin
  for LX := ALX0 to ALX1 - 1 do
  begin
    LCell := ABuf.CellAt(ALeftX + LX, ALBufRow);
    if LCell = nil then
      Continue;
    if AHot then
      LCell^.Modifier := LCell^.Modifier + [mbBold]
    else
      LCell^.Modifier := LCell^.Modifier - [mbBold];
  end;
end;

function SessionViewHoverNodeIdx(const AModel: TScrollbackModel;
  ABlock, ALocal, ACol: Integer): Integer;
var
  LBlk: TScrollbackBlock;
  LI: Integer;
begin
  Result := -1;
  LBlk := AModel.BlockAt(ABlock);
  LI := TuiMermaidNodeHit(LBlk, ALocal, ACol);
  if LI >= 0 then
    Result := LBlk.MermaidNodeHits[LI].NodeIdx;
end;

function SessionViewHoverHit(const AModel: TScrollbackModel; ARow0: Int64;
  AViewH, AViewTop: Integer; ARenderer: TScrollbackRenderer;
  const ASpans: TTuiLinkOverlay; AX, AY: Integer;
  out ALinkIdx, ANodeIdx: Integer; ALeftX: Integer): THoverTarget;
var
  LBlock, LLocal, LCol: Integer;
  LBlk: TScrollbackBlock;
  LRow: Integer;
  LI: Integer;
begin
  ALinkIdx := -1;
  ANodeIdx := -1;
  Result := htNone;
  if not SessionViewLocatePos(ARow0, AViewH, AModel, ARenderer,
    AX, AY, LBlock, LLocal, LCol, ALeftX) then
    Exit;
  LBlk := AModel.BlockAt(LBlock);
  if TuiMermaidAffordHit(LBlk, LLocal, LCol) >= 0 then
    Exit(htMermaidButton);
  { 链接 span = buffer 绝对列（含 ALeftX；link.pas LColOf 系回扫 buffer），
    命中须用原始 AX；mermaid/node span = 逻辑文本列，须用 LCol。
    首段 LCol+ALeftX=AX 等价，wrap 续段 LCol=AX-ALeftX+k*WrapWidth，
    用 LCol（+ALeftX）必错（漏命中/误命中），有树时裸 LCol 整体左偏 32。
    故两系不可统一：链接走 buffer 列，mermaid/选区走逻辑列。 }
  LRow := AY + AViewTop;
  LI := SessionHoverLinkAt(ASpans, LRow, AX);
  if LI >= 0 then
  begin
    ALinkIdx := LI;
    Exit(htLink);
  end;
  LI := TuiMermaidNodeHit(LBlk, LLocal, LCol);
  if LI >= 0 then
  begin
    ANodeIdx := LBlk.MermaidNodeHits[LI].NodeIdx;
    Exit(htMermaidNode);
  end;
end;

procedure SessionViewHoverHighlight(ABuf: TBuffer; const AScroll: TRect;
  var AHover: TSessionHover; const AModel: TScrollbackModel;
  ARenderer: TScrollbackRenderer; ARow0: Int64; AViewH: Integer);
var
  LBlock, LLocal, LCol: Integer;
  LRow, LBX, LBtnW: Integer;
  LTarget: THoverTarget;
  LBlk: TScrollbackBlock;
begin
  if (AHover.X < 0) or (AHover.Y < 0) then
    Exit;
  if (AHover.Y < 0) or (AHover.Y >= AScroll.Height) or
    (not SessionViewLocatePos(ARow0, AViewH, AModel, ARenderer,
      AHover.X, AHover.Y, LBlock, LLocal, LCol, AScroll.X)) then
  begin
    SessionViewHoverStrip(ABuf, AScroll, AHover, AModel, ARenderer,
      ARow0, AViewH);
    Exit;
  end;
  LBlk := AModel.BlockAt(LBlock);
  if not TuiIsMermaidAffordRow(LBlk, LLocal) then
  begin
    SessionViewHoverStrip(ABuf, AScroll, AHover, AModel, ARenderer,
      ARow0, AViewH);
    Exit;
  end;
  if TuiMermaidAffordHit(LBlk, LLocal, LCol) >= 0 then
    LTarget := htMermaidButton
  else
    LTarget := htNone;
  if (AHover.BtnRow >= 0) and (AHover.BtnRow <> AHover.Y) then
    SessionViewHoverStrip(ABuf, AScroll, AHover, AModel, ARenderer,
      ARow0, AViewH);
  LRow := AHover.Y + AScroll.Y;
  if not SessionViewHoverBtnGeom(AScroll.X, AScroll.Width, AScroll.Y,
    AHover.Y, LBX, LBtnW, LRow) then
  begin
    AHover.BtnRow := -1;
    Exit;
  end;
  if not SessionViewHoverBtnPaint(ABuf, LBX, LRow, LBtnW,
    kMermaidButtonText, LTarget = htMermaidButton) then
  begin
    AHover.BtnRow := -1;
    Exit;
  end;
  if LTarget = htMermaidButton then
    AHover.BtnRow := AHover.Y
  else
    AHover.BtnRow := -1;
end;

procedure SessionViewHoverStrip(ABuf: TBuffer; const AScroll: TRect;
  var AHover: TSessionHover; const AModel: TScrollbackModel;
  ARenderer: TScrollbackRenderer; ARow0: Int64; AViewH: Integer);
var
  LBlock, LLocal, LCol: Integer;
  LRow, LBX, LBtnW: Integer;
  LBlk: TScrollbackBlock;
begin
  if AHover.BtnRow < 0 then
    Exit;
  if AHover.BtnRow >= AScroll.Height then
  begin
    AHover.BtnRow := -1;
    Exit;
  end;
  if not SessionViewLocatePos(ARow0, AViewH, AModel, ARenderer,
    AScroll.X, AHover.BtnRow, LBlock, LLocal, LCol, AScroll.X) then
  begin
    AHover.BtnRow := -1;
    Exit;
  end;
  LBlk := AModel.BlockAt(LBlock);
  if not TuiIsMermaidAffordRow(LBlk, LLocal) then
  begin
    AHover.BtnRow := -1;
    Exit;
  end;
  LRow := AHover.BtnRow + AScroll.Y;
  if not SessionViewHoverBtnGeom(AScroll.X, AScroll.Width, AScroll.Y,
    AHover.BtnRow, LBX, LBtnW, LRow) then
  begin
    AHover.BtnRow := -1;
    Exit;
  end;
  if not SessionViewHoverBtnPaint(ABuf, LBX, LRow, LBtnW,
    kMermaidButtonText, False) then
  begin
    AHover.BtnRow := -1;
    Exit;
  end;
  AHover.BtnRow := -1;
end;

procedure SessionViewNodeHover(ABuf: TBuffer; const AScroll: TRect;
  const AHover: TSessionHover; const AModel: TScrollbackModel;
  ARenderer: TScrollbackRenderer; ARow0: Int64; AViewH: Integer);
var
  LBlk: TScrollbackBlock;
  LBlock, LLocal, LCol: Integer;
  Y, I, LX: Integer;
  LBufRow: Integer;
  LRight: Integer;
  LHoverNode: Integer;
begin
  if (AHover.X < 0) or (AHover.Y < 0) then
    Exit;
  LHoverNode := -1;
  if (AHover.Y >= 0) and (AHover.Y < AScroll.Height) and
    SessionViewLocatePos(ARow0, AViewH, AModel, ARenderer,
      AHover.X, AHover.Y, LBlock, LLocal, LCol, AScroll.X) then
    LHoverNode := SessionViewHoverNodeIdx(AModel, LBlock, LLocal, LCol);
  LRight := AScroll.X + AScroll.Width;
  for Y := 0 to AScroll.Height - 1 do
  begin
    if not SessionViewLocatePos(ARow0, AViewH, AModel, ARenderer,
      AScroll.X, Y, LBlock, LLocal, LCol, AScroll.X) then
      Continue;
    LBlk := AModel.BlockAt(LBlock);
    for I := 0 to System.Length(LBlk.MermaidNodeHits) - 1 do
      if LBlk.MermaidNodeHits[I].Row = LLocal then
      begin
        LBufRow := Y + AScroll.Y;
        LX := LBlk.MermaidNodeHits[I].ColTo;
        if LX > LRight - AScroll.X then
          LX := LRight - AScroll.X;
        SessionViewNodeSpanBold(ABuf, LBlk.MermaidNodeHits[I].ColFrom,
          LX, LBufRow, AScroll.X,
          LBlk.MermaidNodeHits[I].NodeIdx = LHoverNode);
      end;
  end;
end;

function SessionViewApplyMouse(AKind: TMouseEventKind; AButton: TMouseButton;
  AX, AY: Integer; ANowMs: Int64; AViewTop: Integer;
  var AHover: TSessionHover; const ASpans: TTuiLinkOverlay;
  var ANavHover: Integer; var AView: TTuiViewState; ATotalRows, AViewH: Integer;
  AScrollActive: Boolean; const ATrack: TRect;
  var ARegion: TuiScrollRegion; var AFx: array of TTuiEffect;
  ARow0: Int64; const AModel: TScrollbackModel; ARenderer: TScrollbackRenderer;
  const ATicks: array of TNavTickCellJump; ATickAt, ATickJumpPos: Integer;
  AOnDown: TSessionMouseDownFn; AOnDrag: TSessionMouseDragFn;
  AOnUp: TSessionMouseUpFn; AOnTickJump: TSessionTickJumpFn;
  AOnJumpScroll: TSessionJumpScrollFn; ALeftX, AWheelLines: Integer): Boolean;
var
  LTarget: THoverTarget;
  LLinkIdx: Integer;
  LNodeIdx: Integer;
begin
  Result := True;
  AY := AY - AViewTop;
  if AKind = mkMoved then
  begin
    LTarget := SessionViewHoverHit(AModel, ARow0, AViewH, AViewTop,
      ARenderer, ASpans, AX, AY, LLinkIdx, LNodeIdx, ALeftX);
    Result := SessionHoverNeedRedraw(AHover, Ord(LTarget), AY,
      LLinkIdx, LNodeIdx, ATickAt);
    SessionHoverMove(AHover, Ord(LTarget), AX, AY,
      LLinkIdx, LNodeIdx, ATickAt);
    ANavHover := AHover.Nav;
    Exit;
  end;
  if (AKind in [mkScrollUp, mkScrollDown]) and AScrollActive then
  begin
    SessionViewWheelAnchor(AView, ATotalRows, AViewH);
    if AKind = mkScrollUp then
      AOnJumpScroll(-AWheelLines)
    else
      AOnJumpScroll(AWheelLines);
    Exit;
  end;
  if AButton <> mbLeft then
    Exit;
  case AKind of
    mkDown:
      begin
        if ATickJumpPos >= 0 then
        begin
          AOnTickJump(ATickJumpPos);
          Exit;
        end;
        AOnDown(AX, AY, ANowMs);
      end;
    mkDrag:
      begin
        AOnDrag(AX, AY);
      end;
    mkUp:
      begin
        AOnUp(ANowMs);
      end;
    mkMoved, mkScrollUp, mkScrollDown: ;
  end;
end;

function SessionViewClickAction(ARow0: Int64; AViewH: Integer;
  const AModel: TScrollbackModel; ARenderer: TScrollbackRenderer;
  AX, AY: Integer; AOnRoot: TSessionClickRootFn;
  AOnRootId: TSessionClickRootIdFn; AOnFolded: TSessionClickFoldedFn;
  out AMermaid, AFoldToggle, ANode, ARootOpen: string;
  out ARootFolded: Boolean; out AClear: Boolean;
  ALeftX: Integer): TSessionClickAction;
var
  LBlock, LRoot: Integer;
  LLocal: Integer;
  LCol: Integer;
  LBlk: TScrollbackBlock;
  LAff: Integer;
  LNode: Integer;
begin
  AMermaid := '';
  AFoldToggle := '';
  ANode := '';
  ARootOpen := '';
  ARootFolded := False;
  AClear := False;
  Result := scaNone;
  if not SessionViewLocatePos(ARow0, AViewH, AModel, ARenderer,
    AX, AY, LBlock, LLocal, LCol, ALeftX) then
  begin
    Exit;
  end;
  LBlk := AModel.BlockAt(LBlock);
  LAff := TuiMermaidAffordHit(LBlk, LLocal, LCol);
  if LAff >= 0 then
  begin
    AMermaid := LBlk.MermaidAffords[LAff].Source;
    Result := scaCopyMermaid;
    Exit;
  end;
  LAff := TuiMermaidAffordIndexOf(LBlk, LLocal);
  if LAff >= 0 then
  begin
    { affordance 行未中按钮：载荷清空（latch 语义，与旧内联一致——
      标签区/右侧空白皆清；仅标签区附折叠切换）。 }
    if SessionModalAffordZone(LAff, LCol) = 0 then
      AFoldToggle := LBlk.MermaidAffords[LAff].Source;
    Result := scaAffordMiss;
    Exit;
  end;
  LNode := TuiMermaidNodeHit(LBlk, LLocal, LCol);
  if LNode >= 0 then
  begin
    ANode := LBlk.MermaidNodeHits[LNode].Caption;
    Result := scaCopyNode;
    Exit;
  end;
  if (LLocal <> -1) and (LBlk.Kind <> sbUser) then
  begin
    { kind 守卫退出前仍清载荷（与旧内联一致：旧先清后判，kind 退出已清）。 }
    AClear := True;
    Exit;
  end;
  LRoot := AOnRoot(LBlock);
  if LRoot < 0 then
  begin
    Exit;
  end;
  { 空 Id 不提前退出（与旧内联一致：清载荷 + Fold/ModalOpen 空串 no-op；
    隐式根 Id 可能为空，提前退出会漏清 latch）。 }
  ARootOpen := AOnRootId(LRoot);
  { 全 miss 清载荷（latch = 上次单击结果；旧在 kind 守卫后、根查询前清）。 }
  AClear := True;
  ARootFolded := AOnFolded(ARootOpen);
  Result := scaAllMiss;
end;

end.
