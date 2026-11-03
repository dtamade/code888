unit code888.tui.editor.mouse;

{**
 * editor.mouse — 视觉行上的光标寻址（Up/Down 保列、选区锚反推）。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.tui.port,
  code888.tui.selection,
  code888.tui.editor.view,
  code888.tui.editor.command,
  nextpas.core.text.width,
  nextpas.core.tui.widget.input_editor;

type
  TEditorMouseBase = class(TEditorCommandBase)
  protected
    function SelAnchorByte: Integer;
    function CaretScreenCol(ACols: Integer): Integer;
  public
    function VisualMove(ADelta: Integer; ASelecting: Boolean): Boolean;
  end;

implementation

function TEditorMouseBase.VisualMove(ADelta: Integer; ASelecting: Boolean): Boolean;
var
  LCaret, LRow, LSeg, LTargetRow, LTargetSeg, LWant, LCount: Integer;
  LBreaks, LCols: TTuiWrapBreaks;
  LP: PAnsiChar;
  LLen, LSegStart, LSegEnd, LSegW, LRel, LByte, LLineStart, LI: Integer;
  LAnchor: Integer;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) or (ADelta = 0) or (not FWrap) then
    Exit;
  LCaret := FEditor.CaretByte;
  if not SegmentOfByte(LCaret, FWrapCols, LRow, LSeg) then
    Exit;
  LWant := FWantCol;
  { 期望列只对「上次垂直移动落点」有效：光标经跳转/查找/直接 MoveTo 挪过
    则旧列作废，按当前屏幕列重锚（否则会带着上一次夹紧后的 0 列乱跳）。 }
  if (LWant < 0) or (FWantCaret <> LCaret) then
    LWant := CaretScreenCol(FWrapCols);
  LTargetRow := LRow;
  LTargetSeg := LSeg;
  if ADelta > 0 then
  begin
    for LI := 1 to ADelta do
      if not StepVisual(LTargetRow, LTargetSeg, FWrapCols) then
      begin
        FWantCol := LWant;
        FWantCaret := LCaret;
        Exit;
      end;
  end
  else
    for LI := 1 to -ADelta do
      if not StepVisualBack(LTargetRow, LTargetSeg, FWrapCols) then
      begin
        FWantCol := LWant;
        FWantCaret := LCaret;
        Exit;
      end;
  if (LTargetRow = LRow) and (LTargetSeg = LSeg) then
    Exit;
  LineView(LTargetRow, LP, LLen);
  LCount := WrapBreaksOf(LTargetRow, FWrapCols, LBreaks, LCols);
  TuiWrapSegment(LBreaks, LCount, LLen, LTargetSeg, LSegStart, LSegEnd);
  LSegW := RowDisplayColP(LP, LLen, LSegEnd) - RowDisplayColP(LP, LLen, LSegStart);
  if LWant > LSegW then
    LWant := LSegW;
  LRel := SegByteAtCol(LP + LSegStart, LSegEnd - LSegStart, LWant,
    LTargetSeg = LCount - 1);
  LLineStart := LineStartByte(LTargetRow);
  LByte := LLineStart + LSegStart + LRel;
  if ASelecting then
  begin
    LAnchor := SelAnchorByte;
    if not SelectToByte(LAnchor, LByte) then
      Exit;
  end
  else
  begin
    FEditor.MoveTo(LByte);
    FCloseArmed := False;
  end;
  FWantCol := LWant;
  FWantCaret := FEditor.CaretByte;
  Result := True;
end;

function TEditorMouseBase.SelAnchorByte: Integer;
var
  LStart, LEnd, LCaret: Integer;
begin
  LCaret := CaretByte;
  if not HasSelection then
    Exit(LCaret);
  FEditor.SelectionSpan(LStart, LEnd);
  if LCaret <= LStart then
    Result := LEnd
  else
    Result := LStart;
end;

function TEditorMouseBase.CaretScreenCol(ACols: Integer): Integer;
var
  LCaret, LRow, LSeg, LLen, LRel: Integer;
  LP: PAnsiChar;
  LBreaks, LCols: TTuiWrapBreaks;
  LCount: Integer;
begin
  Result := 0;
  if FEditor = nil then
    Exit;
  LCaret := FEditor.CaretByte;
  if not SegmentOfByte(LCaret, ACols, LRow, LSeg) then
    Exit;
  LineView(LRow, LP, LLen);
  LRel := LCaret - LineStartByte(LRow);
  Result := RowDisplayColP(LP, LLen, LRel);
  if FWrap then
  begin
    LCount := WrapBreaksOf(LRow, ACols, LBreaks, LCols);
    if (LSeg >= 0) and (LSeg < LCount) and (LSeg < System.Length(LCols)) then
      Dec(Result, LCols[LSeg]);
  end;
end;

end.
