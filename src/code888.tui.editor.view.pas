unit code888.tui.editor.view;

{**
 * editor.view — 滚动、视口映射与鼠标寻址（T3.1）。
 *
 * 软换行几何/断点缓存已下沉 `editor.wrap`；本层只持页顶跟随、水平偏移、
 * 期望列与视口行数，并复用 wrap 的段几何做视觉行寻址。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version,
  code888.tui.port,
  code888.tui.selection,
  code888.tui.editor.wrap,
  nextpas.core.text.conv,
  nextpas.core.text.width,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.input_editor;

type
  TEditorViewBase = class(TEditorWrapBase)
  protected
    FPagePinned: Boolean;
    FWantCol: Integer;
    FWantCaret: Integer;
    FScrollOff: Integer;

    procedure AfterClose; override;
  public
    constructor Create; override;

    procedure ClampTop(AVisibleRows: Integer);
    function ScrollMargin(AVisibleRows: Integer): Integer;
    procedure FollowCursor(AVisibleRows, ACursorRow: Integer);
    function TopRow: Integer;
    function ScrollPage(ADelta, AVisibleRows: Integer): Boolean;
    function PagePinned: Boolean;
    function WrapOn: Boolean;
    function WrapCols: Integer;
    function ColOff: Integer;
    procedure SetScrollOff(AValue: Integer);
    function HScrollActive(ACols: Integer): Boolean;
    procedure SetWrap(AOn: Boolean);
    function ToggleWrap: Boolean;
    function LayoutViewport(ACols, ACapacity: Integer;
      var ARows: array of TEditorVisualRow): Integer;
    function RowAtVisual(AVisual, ACols: Integer;
      out ARow, ASeg: Integer): Boolean;
    function SegCountOf(ARow, ACols: Integer): Integer;
    function SegmentOfByte(AByte, ACols: Integer;
      out ARow, ASeg: Integer): Boolean;
    procedure FollowCursorVisual(ACols, AVisibleRows, ACursorRow,
      ACaretByte: Integer);
    function ScrollColumns(ADelta, ACols: Integer): Boolean;
    function ByteAtPoint(AX, AY: Integer): Integer;
    function CaretAtPoint(AX, AY: Integer): Boolean;
    function SelectToByte(AAnchor, ATarget: Integer): Boolean;

    { 光标/选区只读口（core 同坐标系；无面时中性值）。 }
    function CaretByte: Integer;
    function SelectionStart: Integer;
    function SelectionEnd: Integer;
    function HasSelection: Boolean;
    function SelectedText: string;
  end;

{ 编辑页头行（显示宽截断；单源纯函数）。 }
function EditorHeaderText(const APath: string; const AMark: string;
  ACursorRow, ALineCount, AWidth: Integer;
  const AExtNote: string = ''; AColFrom: Integer = 0;
  AColTo: Integer = 0): string;

{ 页顶跟随（纯函数单源）。 }
function EditorPageTop(ACursorRow, ATopRow, AVisibleRows: Integer): Integer;

implementation

function ShiftKeyOf(ACode: TKeyCodeKind): TKeyEvent; forward;

constructor TEditorViewBase.Create;
begin
  inherited Create;
  FPagePinned := False;
  FScrollOff := 0;
  FWantCol := -1;
  FWantCaret := -1;
end;

procedure TEditorViewBase.AfterClose;
begin
  inherited AfterClose;
  FPagePinned := False;
  FWantCol := -1;
  FWantCaret := -1;
end;

procedure TEditorViewBase.ClampTop(AVisibleRows: Integer);
var
  LMax: Integer;
begin
  LMax := LineCount - AVisibleRows;
  if LMax < 0 then
    LMax := 0;
  if FTopRow > LMax then
    FTopRow := LMax;
  if FTopRow < 0 then
    FTopRow := 0;
  if FFold.Count > 0 then FTopRow := FFold.ClampVisibleRow(FTopRow, LineCount);
end;

function TEditorViewBase.ScrollMargin(AVisibleRows: Integer): Integer;
begin
  Result := FScrollOff;
  if Result < 0 then
    Result := 0;
  if AVisibleRows < 3 then
    Result := 0
  else if Result > (AVisibleRows - 1) div 2 then
    Result := (AVisibleRows - 1) div 2;
end;

procedure TEditorViewBase.FollowCursor(AVisibleRows, ACursorRow: Integer);
var
  LMargin: Integer;
begin
  if (FFold.Count > 0) and FFold.HiddenAt(ACursorRow) then ACursorRow := FFold.PrevVisibleRow(ACursorRow);
  if not FPagePinned then
  begin
    FTopRow := EditorPageTop(ACursorRow, FTopRow, AVisibleRows);
    { E4 scrolloff：贴边跟随后再留边距（文件首尾钳制优先，边距不得把页顶
      推到负行或越过末页）。 }
    LMargin := ScrollMargin(AVisibleRows);
    if LMargin > 0 then
    begin
      if ACursorRow - FTopRow < LMargin then
        FTopRow := ACursorRow - LMargin
      else if FTopRow + AVisibleRows - 1 - ACursorRow < LMargin then
        FTopRow := ACursorRow - AVisibleRows + 1 + LMargin;
    end;
  end;
  ClampTop(AVisibleRows);
end;

function TEditorViewBase.TopRow: Integer;
begin
  Result := FTopRow;
end;

function TEditorViewBase.ScrollPage(ADelta, AVisibleRows: Integer): Boolean;
var
  LBeforeRow, LBeforeSeg, LI, LCount: Integer;
  LRow, LSeg: Integer;
begin
  Result := False;
  if not FOpen then
    Exit;
  FPagePinned := True;                   { 滚轮驻留：下一帧不追光标 }
  if not FWrap then
  begin
    LBeforeRow := FTopRow;
    LRow := FTopRow;
    if ADelta > 0 then
      for LI := 1 to ADelta do
      begin
        if LRow > LineCount - 1 then
          Break;
        LRow := FFold.NextVisible(LRow);
      end
    else if ADelta < 0 then
      for LI := 1 to -ADelta do
      begin
        if LRow <= 0 then
          Break;
        LRow := FFold.PrevVisible(LRow);
      end;
    FTopRow := LRow;
    ClampTop(AVisibleRows);
    Exit(FTopRow <> LBeforeRow);
  end;
  if (ADelta = 0) or (AVisibleRows <= 0) then
    Exit;
  if FWrapCols < 1 then
    FWrapCols := 1;
  LBeforeRow := FTopRow;
  LBeforeSeg := FTopSeg;
  LRow := FTopRow;
  LSeg := FTopSeg;
  if ADelta > 0 then
  begin
    for LI := 1 to ADelta do
      if not StepVisual(LRow, LSeg, FWrapCols) then
        Break;
  end
  else
    for LI := 1 to -ADelta do
      if not StepVisualBack(LRow, LSeg, FWrapCols) then
        Break;
  FTopRow := LRow;
  FTopSeg := LSeg;
  if ADelta > 0 then
  begin
    { 向下滚到末屏：不足一屏时回退，保持末视觉行贴底（不留空页）。 }
    LCount := 0;
    LRow := FTopRow;
    LSeg := FTopSeg;
    while LCount < AVisibleRows do
    begin
      Inc(LCount);
      if not StepVisual(LRow, LSeg, FWrapCols) then
        Break;
    end;
    if LCount < AVisibleRows then
      for LI := 1 to AVisibleRows - LCount do
        if not StepVisualBack(FTopRow, FTopSeg, FWrapCols) then
          Break;
  end;
  Result := (FTopRow <> LBeforeRow) or (FTopSeg <> LBeforeSeg);
end;

function TEditorViewBase.PagePinned: Boolean;
begin
  Result := FPagePinned;
end;

function TEditorViewBase.WrapOn: Boolean;
begin
  Result := FWrap;
end;

function TEditorViewBase.WrapCols: Integer;
begin
  Result := FWrapCols;
end;

function TEditorViewBase.ColOff: Integer;
begin
  Result := FColOff;
end;

procedure TEditorViewBase.SetScrollOff(AValue: Integer);
begin
  if AValue < 0 then
    AValue := 0;
  FScrollOff := AValue;
end;

function TEditorViewBase.HScrollActive(ACols: Integer): Boolean;
begin
  if ACols < 1 then
    ACols := 1;
  Result := FOpen and (not FWrap) and
    ((FColOff > 0) or (MaxVisibleWidth(ACols + 1) > ACols));
end;

procedure TEditorViewBase.SetWrap(AOn: Boolean);
begin
  if FWrap = AOn then
    Exit;
  FWrap := AOn;
  FColOff := 0;
  FWantCol := -1;
  FWantCaret := -1;
  FPagePinned := False;
  FTopSeg := 0;
  { 切态以光标行为页顶锚，避免页顶停在旧态不可见处。 }
  if FEditor <> nil then
    FTopRow := FEditor.CursorRow;
  ClampTopVisual(FWrapCols);
end;

function TEditorViewBase.ToggleWrap: Boolean;
begin
  SetWrap(not FWrap);
  Result := FWrap;
end;

function TEditorViewBase.LayoutViewport(ACols, ACapacity: Integer;
  var ARows: array of TEditorVisualRow): Integer;
var
  LRow, LSeg, LRawCount, LCount, LSegStart, LSegEnd: Integer;
  LP: PAnsiChar;
  LLen, LMaxW: Integer;
  LBreaks, LCols: TTuiWrapBreaks;
  LComplete: Boolean;
begin
  Result := 0;
  if ACols < 1 then
    ACols := 1;
  FWrapCols := ACols;
  FVisRows := ACapacity;
  if (not FOpen) or (ACapacity <= 0) or
    (System.Length(ARows) < ACapacity) or (LineCount <= 0) then
    Exit;
  ClampTopVisual(ACols);
  LRow := FTopRow;
  if FFold.HiddenAt(LRow) then LRow := FFold.NextVisible(LRow);
  LSeg := FTopSeg;
  while (Result < ACapacity) and (LRow <= LineCount - 1) do
  begin
    LineView(LRow, LP, LLen);
    if FWrap then
    begin
      { 只扫页顶之后的视口前缀：容量 = 剩余屏行 + 1 个边界证明。 }
      LRawCount := WrapPrefixOf(LRow, ACols,
        LSeg + (ACapacity - Result) + 1, LBreaks, LCols, LComplete);
      LCount := LRawCount;
      if not LComplete then
        Dec(LCount);
    end
    else
    begin
      LRawCount := 1;
      LCount := 1;
      LComplete := True;
    end;
    while (LSeg < LCount) and (Result < ACapacity) do
    begin
      if FWrap then
      begin
        LSegStart := LBreaks[LSeg];
        if LSeg + 1 < LRawCount then
          LSegEnd := LBreaks[LSeg + 1]
        else
          LSegEnd := LLen;
      end
      else
      begin
        LSegStart := 0;
        LSegEnd := LLen;
      end;
      ARows[Result].Row := LRow;
      ARows[Result].RowStart := LineStartByte(LRow);
      ARows[Result].ByteFrom := LSegStart;
      ARows[Result].ByteTo := LSegEnd;
      if FWrap and (LSeg < System.Length(LCols)) then
        ARows[Result].ColFrom := LCols[LSeg]
      else
        ARows[Result].ColFrom := 0;
      ARows[Result].MapCol := ARows[Result].ColFrom;
      ARows[Result].FirstSeg := LSeg = 0;
      ARows[Result].LastSeg := (not FWrap) or
        (LComplete and (LSeg = LCount - 1));
      Inc(Result);
      Inc(LSeg);
    end;
    LRow := FFold.NextVisible(LRow);
    LSeg := 0;
  end;
  { wrap 关：横向偏移随内容缩短回钳（只在已滚动时付一次可见行扫描）。 }
  if (not FWrap) and (FColOff > 0) then
  begin
    LMaxW := MaxVisibleWidth(FColOff + ACols + 1);
    if FColOff > LMaxW - ACols then
    begin
      if LMaxW - ACols > 0 then
        FColOff := LMaxW - ACols
      else
        FColOff := 0;
    end;
  end;
end;

function TEditorViewBase.RowAtVisual(AVisual, ACols: Integer;
  out ARow, ASeg: Integer): Boolean;
var
  LCount: Integer;
  LBreaks, LCols: TTuiWrapBreaks;
  LComplete: Boolean;
begin
  Result := False;
  ARow := 0;
  ASeg := 0;
  if (not FOpen) or (AVisual < 0) or (LineCount <= 0) then
    Exit;
  if ACols < 1 then
    ACols := 1;
  if not FWrap then
  begin
    if AVisual >= FFold.VisibleRowCount(LineCount) then
      Exit;
    ARow := FFold.RowAtProjection(AVisual, LineCount);
    Exit(True);
  end;
  ARow := 0;
  while ARow < LineCount do
  begin
    if FFold.HiddenAt(ARow) then begin ARow := FFold.NextVisible(ARow); Continue; end;
    LCount := WrapPrefixOf(ARow, ACols, AVisual + 1, LBreaks, LCols,
      LComplete);
    if not LComplete then
      Dec(LCount);
    if AVisual < LCount then
    begin
      ASeg := AVisual;
      Exit(True);
    end;
    Dec(AVisual, LCount);
    ARow := FFold.NextVisible(ARow);
  end;
end;

function TEditorViewBase.SegCountOf(ARow, ACols: Integer): Integer;
begin
  if (not FWrap) or (not FOpen) then
    Exit(1);
  if ACols < 1 then
    ACols := 1;
  Result := SegCountOfRow(ARow, ACols);
end;

function TEditorViewBase.SegmentOfByte(AByte, ACols: Integer;
  out ARow, ASeg: Integer): Boolean;
var
  LBreaks, LCols: TTuiWrapBreaks;
  LCount, LRawCount, LRel, LNeed: Integer;
  LComplete: Boolean;
begin
  Result := False;
  ARow := 0;
  ASeg := 0;
  if (not FOpen) or (LineCount <= 0) then
    Exit;
  if ACols < 1 then
    ACols := 1;
  ARow := RowOfByte(AByte);
  if not FWrap then
    Exit(True);
  LRel := AByte - LineStartByte(ARow);
  if LRel < 0 then
    LRel := 0;
  { 用字节/列宽估前缀段数；宽字素/零宽/tab 使估算偏小或偏大，命中不足
    即倍增。只扫到含 caret 的前缀，不随 1MiB 行全量展开。 }
  LNeed := LRel div ACols + 2;
  if LNeed < 2 then
    LNeed := 2;
  while True do
  begin
    LRawCount := WrapPrefixOf(ARow, ACols, LNeed, LBreaks, LCols, LComplete);
    LCount := LRawCount;
    if not LComplete then
      Dec(LCount);
    if LComplete or (LRel < LBreaks[LRawCount - 1]) then
      Break;
    if LNeed >= CODE888_TUI_EDITOR_WRAP_CACHE_MAX_SEGS then
    begin
      LCount := WrapBreaksOf(ARow, ACols, LBreaks, LCols);
      Break;
    end;
    LNeed := LNeed * 2;
    if LNeed > CODE888_TUI_EDITOR_WRAP_CACHE_MAX_SEGS then
      LNeed := CODE888_TUI_EDITOR_WRAP_CACHE_MAX_SEGS;
  end;
  ASeg := TuiWrapSegOf(LBreaks, LCount, LRel);
  if ASeg < 0 then
    ASeg := 0;
  Result := True;
end;

procedure TEditorViewBase.FollowCursorVisual(ACols, AVisibleRows, ACursorRow,
  ACaretByte: Integer);
var
  LRow, LSeg, LTopRow, LTopSeg, LTailRow, LTailSeg, LI: Integer;
  LMargin: Integer;
  LBelow: Boolean;
  LCol, LMax: Integer;
  LP: PAnsiChar;
  LLen: Integer;
begin
  if not FOpen then
    Exit;
  if ACols < 1 then
    ACols := 1;
  FWrapCols := ACols;
  FVisRows := AVisibleRows;
  if not FWrap then
  begin
    if not FPagePinned then
      FollowCursor(AVisibleRows, ACursorRow);
    { 水平跟随（wrap 关）：光标列出窗即平移到窗内；手动滚动态（PagePinned）
      不抢回偏移。列宽上界 = 可见行最大显示宽（滚到最长行末即止）。 }
    if (not FPagePinned) and (FEditor <> nil) and (LineCount > 0) then
    begin
      LRow := RowOfByte(ACaretByte);
      LineView(LRow, LP, LLen);
      LCol := RowDisplayColP(LP, LLen, ACaretByte - LineStartByte(LRow));
      if LCol < FColOff then
        FColOff := LCol
      else if LCol >= FColOff + ACols then
        FColOff := LCol - ACols + 1;
      LMax := MaxVisibleWidth(FColOff + ACols + 1);
      if FColOff > LMax - ACols then
      begin
        if LMax - ACols > 0 then
          FColOff := LMax - ACols
        else
          FColOff := 0;
      end;
      if FColOff < 0 then
        FColOff := 0;
    end;
    Exit;
  end;
  if (AVisibleRows <= 0) or (FEditor = nil) then
    Exit;
  ClampTopVisual(ACols);
  if FPagePinned then
    Exit;
  if not SegmentOfByte(ACaretByte, ACols, LRow, LSeg) then
    Exit;
  LMargin := ScrollMargin(AVisibleRows);
  LTopRow := FTopRow;
  LTopSeg := FTopSeg;
  LTailRow := LTopRow;
  LTailSeg := LTopSeg;
  for LI := 1 to AVisibleRows - 1 do
    if not StepVisual(LTailRow, LTailSeg, ACols) then
      Break;                             { 文末：窗口尾即末视觉行 }
  LBelow := (LRow > LTailRow) or ((LRow = LTailRow) and (LSeg > LTailSeg));
  if (LRow < LTopRow) or ((LRow = LTopRow) and (LSeg < LTopSeg)) then
  begin
    { 光标在窗上：页顶回退到光标前 LMargin 个视觉行（LMargin=0 即旧行为
      「页顶 = 光标」；成本 = 边距）。 }
    LTailRow := LRow;
    LTailSeg := LSeg;
    for LI := 1 to LMargin do
      if not StepVisualBack(LTailRow, LTailSeg, ACols) then
        Break;
    FTopRow := LTailRow;
    FTopSeg := LTailSeg;
  end
  else if LBelow then
  begin
    { 光标在窗下：页顶 = 光标前 (窗高-1-LMargin) 个视觉行（成本 = 窗高）。 }
    LTailRow := LRow;
    LTailSeg := LSeg;
    for LI := 1 to AVisibleRows - 1 - LMargin do
      if not StepVisualBack(LTailRow, LTailSeg, ACols) then
        Break;
    FTopRow := LTailRow;
    FTopSeg := LTailSeg;
  end;
end;

function TEditorViewBase.ScrollColumns(ADelta, ACols: Integer): Boolean;
var
  LMax, LNew: Integer;
begin
  Result := False;
  if (not FOpen) or FWrap or (ADelta = 0) then
    Exit;
  if ACols < 1 then
    ACols := 1;
  LNew := FColOff + ADelta;
  if LNew < 0 then
    LNew := 0;
  if LNew > 0 then
  begin
    { 有界探测：只需知道目标偏移后是否还有可见列，不必扫完整行。 }
    LMax := MaxVisibleWidth(LNew + ACols + 1) - ACols;
    if LMax < 0 then
      LMax := 0;
    if LNew > LMax then
      LNew := LMax;
  end;
  if LNew <> FColOff then
  begin
    FColOff := LNew;
    FPagePinned := True;                 { 视图驻留：跟随不抢回偏移（任意键解除） }
    Result := True;
  end;
end;

function TEditorViewBase.ByteAtPoint(AX, AY: Integer): Integer;
var
  LRow, LSeg, LCount, LRawCount, LLen, LSegStart, LSegEnd, LRel,
    LLineStart: Integer;
  LP: PAnsiChar;
  LBreaks, LCols: TTuiWrapBreaks;
  LComplete: Boolean;
begin
  Result := 0;
  if (not FOpen) or (LineCount <= 0) then
    Exit;
  if FWrap then
  begin
    { wrap 开：AY = 相对页顶的视觉行号（与 LayoutViewport 同源步进）。 }
    if FWrapCols < 1 then
      FWrapCols := 1;
    LRow := FTopRow;
    LSeg := FTopSeg;
    while AY > 0 do
    begin
      if not StepVisual(LRow, LSeg, FWrapCols) then
        Break;                           { 越界钳到末视觉行 }
      Dec(AY);
    end;
    LineView(LRow, LP, LLen);
    LRawCount := WrapPrefixOf(LRow, FWrapCols, LSeg + 2, LBreaks, LCols,
      LComplete);
    LCount := LRawCount;
    if not LComplete then
      Dec(LCount);
    if LSeg > LCount - 1 then
      LSeg := LCount - 1;
    if LSeg < 0 then
      LSeg := 0;
    LSegStart := LBreaks[LSeg];
    if LSeg + 1 < LRawCount then
      LSegEnd := LBreaks[LSeg + 1]
    else
      LSegEnd := LLen;
    LRel := SegByteAtCol(LP + LSegStart, LSegEnd - LSegStart, AX,
      LComplete and (LSeg = LCount - 1));
    Result := LineStartByte(LRow) + LSegStart + LRel;
    Exit;
  end;
  LRow := FFold.RowAtProjection(FFold.ProjectionRowOf(FTopRow) + AY,
    LineCount);
  if LRow < 0 then
    LRow := 0
  else if LRow > LineCount - 1 then
    LRow := LineCount - 1;
  if LRow < 0 then
    Exit(0);
  LLineStart := LineStartByte(LRow);
  if AX + FColOff <= 0 then
    Exit(LLineStart);
  LineView(LRow, LP, LLen);
  Result := LLineStart + BytePosForColP(LP, LLen, AX + FColOff);
end;

function TEditorViewBase.CaretAtPoint(AX, AY: Integer): Boolean;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  FPagePinned := False;
  FWantCol := -1;                        { 点击重锚：上下移动从落点列起算 }
  FWantCaret := -1;
  FEditor.MoveTo(ByteAtPoint(AX, AY));
  FCloseArmed := False;
  Result := True;
end;

function TEditorViewBase.SelectToByte(AAnchor, ATarget: Integer): Boolean;
var
  LLen, LRowA, LRowT, LRow, LGuard, LNow: Integer;
  LSelStart, LSelEnd, LWantStart, LWantEnd: Integer;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LLen := Integer(FEditor.ByteLen);
  if AAnchor < 0 then AAnchor := 0 else if AAnchor > LLen then AAnchor := LLen;
  if ATarget < 0 then ATarget := 0 else if ATarget > LLen then ATarget := LLen;
  FEditor.MoveTo(AAnchor);               { 清旧选区，锚 = AAnchor }
  LRowA := RowOfByte(AAnchor);
  LRowT := RowOfByte(ATarget);
  if LRowT > LRowA then
    for LRow := LRowA to LRowT - 1 do
      FEditor.HandleKey(ShiftKeyOf(kcDown))
  else if LRowT < LRowA then
    for LRow := LRowT to LRowA - 1 do
      FEditor.HandleKey(ShiftKeyOf(kcUp));
  { 目标行内列坐标：先 Shift+Home 归行首（锚保持），再逐字素右移。
    逐字素而非按列跳：列口径（tab = 4）与 core 内部列（tab = 0）不同源，
    按字节走才不会被 tab 拉偏。 }
  FEditor.HandleKey(ShiftKeyOf(kcHome));
  LGuard := 0;
  while FEditor.CaretByte < ATarget do
  begin
    LNow := FEditor.CaretByte;
    FEditor.HandleKey(ShiftKeyOf(kcRight));
    if FEditor.CaretByte = LNow then
      Break;                             { 行尾/文末防御：不前进即止 }
    Inc(LGuard);
    if LGuard > LLen + 1 then
      Break;                             { 兜底：任何异常步数都不挂死 }
  end;
  if AAnchor <= ATarget then
  begin
    LWantStart := AAnchor;
    LWantEnd := ATarget;
  end
  else
  begin
    LWantStart := ATarget;
    LWantEnd := AAnchor;
  end;
  FEditor.SelectionSpan(LSelStart, LSelEnd);
  if (LSelStart <> LWantStart) or (LSelEnd <> LWantEnd) then
  begin
    FEditor.MoveTo(ATarget);             { 失配：清选落目标，绝不半选 }
    Exit;
  end;
  Result := True;
end;

function TEditorViewBase.CaretByte: Integer;
begin
  if FEditor = nil then
    Result := 0
  else
    Result := FEditor.CaretByte;
end;

function TEditorViewBase.SelectionStart: Integer;
var
  LStart, LEnd: Integer;
begin
  if FEditor = nil then
    Exit(0);
  FEditor.SelectionSpan(LStart, LEnd);
  Result := LStart;
end;

function TEditorViewBase.SelectionEnd: Integer;
var
  LStart, LEnd: Integer;
begin
  if FEditor = nil then
    Exit(0);
  FEditor.SelectionSpan(LStart, LEnd);
  Result := LEnd;
end;

function TEditorViewBase.HasSelection: Boolean;
begin
  if FEditor = nil then
    Result := False
  else
    Result := FEditor.HasSelection;
end;

function TEditorViewBase.SelectedText: string;
begin
  if FEditor = nil then
    Result := ''
  else
    Result := FEditor.SelectedText;
end;

function ShiftKeyOf(ACode: TKeyCodeKind): TKeyEvent;
begin
  Result := Default(TKeyEvent);
  Result.Code := ACode;
  Result.Modifiers := [kmShift];
end;


function EditorHeaderText(const APath: string; const AMark: string;
  ACursorRow, ALineCount, AWidth: Integer; const AExtNote: string;
  AColFrom, AColTo: Integer): string;
var
  LNum, LRange: string;
begin
  Result := APath + AMark + ' ';
  LNum := IntToStr(ACursorRow + 1);     { 显示 1-based：ACursorRow 为 0-based 绝对行 }
  Result := Result + LNum + '/';
  LNum := IntToStr(ALineCount);
  Result := Result + LNum;
  if (AColFrom > 0) and (AColTo >= AColFrom) then
  begin
    Result := Result + ' · 列 ';
    LRange := IntToStr(AColFrom);
    Result := Result + LRange + '-';
    LRange := IntToStr(AColTo);
    Result := Result + LRange;
  end;
  if AExtNote <> '' then
    Result := Result + ' · ' + AExtNote;
  if AWidth <= 0 then
    Result := ''
  else if Integer(StringDisplayWidth(Result)) > AWidth then
    Result := TruncateToWidth(Result, AWidth);  { 显示宽：整字素丢弃，不撕 CJK }
end;

function EditorPageTop(ACursorRow, ATopRow, AVisibleRows: Integer): Integer;
begin
  Result := ATopRow;
  if AVisibleRows <= 0 then
    Exit;
  if ATopRow < 0 then
    ATopRow := 0;
  if ACursorRow < ATopRow then
    Result := ACursorRow
  else if ACursorRow >= ATopRow + AVisibleRows then
    Result := ACursorRow - AVisibleRows + 1;
  if Result < 0 then
    Result := 0;
end;

end.
