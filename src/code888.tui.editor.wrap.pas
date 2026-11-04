unit code888.tui.editor.wrap;

{**
 * editor.wrap — 软换行几何与断点缓存（T3.1 拆分）。
 *
 * 只做「源码行 → 视觉段」的纯几何与缓存：断点、段计数、视觉步进、段内
 * 列→字节、页顶段钳制、可见行最大宽。缓存键 = 行 + 列宽 + 行版本 + 行首
 * 字节：单行编辑只失效该行，行位移由行首字节识别；超帽长行走 scratch，
 * 不驻留缓存。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version,
  code888.tui.port,
  code888.tui.selection,
  code888.tui.editor.document,
  nextpas.core.text.width,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.input_editor;

const
  { E3-T6 续行标记（非末视觉段行体末列）：渲染面与 PTY 门测共用。 }
  EditorWrapMarker = '↪';
  kDefaultWrapCols = 80;

type
  { 可见视觉行映射（wrap 开时一条源码行可占多条视觉行）。 }
  TEditorVisualRow = record
    Row, ByteFrom, ByteTo, ColFrom: Integer;
    RowStart: Integer;
    MapCol: Integer;
    FirstSeg, LastSeg: Boolean;
  end;

  { wrap 断点缓存条目（键 = 行 + 视口列宽 + 行叶身份 + 行版本）。
    行叶身份 = core LineView 指针（未编辑行位移不变）；行版本内容改动即变。 }
  TEditorWrapEntry = record
    Row, Cols, SegCount: Integer;
    LineVersion: Int64;
    LineId: PtrUInt;
    Breaks, ColStarts: TTuiWrapBreaks;
  end;

  { 软换行几何层（继承链：document → wrap → view → command …）。 }
  TEditorWrapBase = class(TEditorFileBase)
  protected
    FTopRow: Integer;
    FTopSeg: Integer;
    FWrap: Boolean;
    FWrapCols: Integer;
    FColOff: Integer;
    FVisRows: Integer;
    FWrapCache: array[0..CODE888_TUI_EDITOR_WRAP_CACHE_LINES - 1] of
      TEditorWrapEntry;
    FWrapScratch: TTuiWrapBreaks;
    FWrapScratchCols: TTuiWrapBreaks;
    FWrapHits, FWrapMiss: Int64;         { 缓存命中/未命中计数（门测/诊断） }

    procedure AfterClose; override;
    procedure AddMemoryBytes(var ABytes: Int64); override;
    procedure WrapCacheClear;
    function WrapBreaksOf(ARow, ACols: Integer;
      out ABreaks, AColStarts: TTuiWrapBreaks): Integer;
    function SegCountOfRow(ARow, ACols: Integer): Integer;
    function StepVisual(var ARow, ASeg, ACols: Integer): Boolean;
    function StepVisualBack(var ARow, ASeg, ACols: Integer): Boolean;
    procedure ClampTopVisual(ACols: Integer);
    function SegByteAtCol(AP: PAnsiChar; ALen, ACol: Integer;
      ALastSeg: Boolean): Integer;
    function MaxVisibleWidth: Integer;
  public
    constructor Create; override;
    function LineCount: Integer;
    procedure WrapCacheStats(out AHits, AMiss: Int64);
  end;

implementation

procedure WrapCopyCount(var ADst: TTuiWrapBreaks; const ASrc: TTuiWrapBreaks;
  ACount: Integer); forward;



constructor TEditorWrapBase.Create;
begin
  inherited Create;
  FTopRow := 0;
  FTopSeg := 0;
  FWrap := True;
  FWrapCols := kDefaultWrapCols;
  FColOff := 0;
  FVisRows := 1;
  FWrapScratch := nil;
  FWrapScratchCols := nil;
  WrapCacheClear;
end;

procedure TEditorWrapBase.AfterClose;
begin
  inherited AfterClose;
  FTopRow := 0;
  FTopSeg := 0;
  FWrap := True;
  FWrapCols := kDefaultWrapCols;
  FColOff := 0;
  FVisRows := 1;
  WrapCacheClear;
end;

procedure TEditorWrapBase.AddMemoryBytes(var ABytes: Int64);
var
  LI: Integer;
begin
  inherited AddMemoryBytes(ABytes);
  for LI := Low(FWrapCache) to High(FWrapCache) do
  begin
    Inc(ABytes, System.Length(FWrapCache[LI].Breaks) * SizeOf(Integer));
    Inc(ABytes, System.Length(FWrapCache[LI].ColStarts) * SizeOf(Integer));
  end;
  Inc(ABytes, System.Length(FWrapScratch) * SizeOf(Integer));
  Inc(ABytes, System.Length(FWrapScratchCols) * SizeOf(Integer));
end;

procedure TEditorWrapBase.WrapCacheStats(out AHits, AMiss: Int64);
begin
  AHits := FWrapHits;
  AMiss := FWrapMiss;
end;

function TEditorWrapBase.LineCount: Integer;
begin
  if FEditor = nil then
    Exit(0);                             { 关面：无行（旧行表清空同口径） }
  Result := FEditor.LineCount;           { O(1)：buffer 行索引（caret 模型） }
end;

procedure TEditorWrapBase.WrapCacheClear;
var
  LI: Integer;
begin
  FWrapHits := 0;
  FWrapMiss := 0;
  for LI := 0 to High(FWrapCache) do
  begin
    FWrapCache[LI].Row := -1;
    FWrapCache[LI].Cols := 0;
    FWrapCache[LI].SegCount := 0;
    FWrapCache[LI].LineVersion := 0;
    FWrapCache[LI].LineId := 0;
    System.SetLength(FWrapCache[LI].Breaks, 0);
    System.SetLength(FWrapCache[LI].ColStarts, 0);
  end;
end;

function TEditorWrapBase.WrapBreaksOf(ARow, ACols: Integer;
  out ABreaks, AColStarts: TTuiWrapBreaks): Integer;
var
  LSlot: ^TEditorWrapEntry;
  LP: PAnsiChar;
  LLen: Integer;
begin
  ABreaks := nil;
  AColStarts := nil;
  if ACols < 1 then
    ACols := 1;
  if ARow < 0 then
    ARow := 0
  else if ARow > LineCount - 1 then
    ARow := LineCount - 1;
  if ARow < 0 then
    Exit(1);
  LineView(ARow, LP, LLen);
  LSlot := @FWrapCache[ARow mod CODE888_TUI_EDITOR_WRAP_CACHE_LINES];
  if (LSlot^.Row = ARow) and (LSlot^.Cols = ACols) and
    (LSlot^.LineVersion = FEditor.LineVersion(ARow)) and
    (LSlot^.LineId = PtrUInt(LP)) and (LSlot^.SegCount > 0) then
  begin
    Inc(FWrapHits);
    ABreaks := LSlot^.Breaks;
    AColStarts := LSlot^.ColStarts;
    Exit(LSlot^.SegCount);
  end;
  Inc(FWrapMiss);
  Result := TuiWrapBreaksCols(LP, LLen, ACols, FWrapScratch, FWrapScratchCols,
    CODE888_TUI_EDITOR_WRAP_CACHE_MAX_SEGS);
  if Result > CODE888_TUI_EDITOR_WRAP_CACHE_MAX_SEGS then
  begin
    { 超帽长行：本次直接用 scratch，不驻留（草稿容量仍复用）；槽位作废。 }
    LSlot^.Row := -1;
    LSlot^.SegCount := 0;
    ABreaks := FWrapScratch;
    AColStarts := FWrapScratchCols;
    Exit;
  end;
  WrapCopyCount(LSlot^.Breaks, FWrapScratch, Result);
  WrapCopyCount(LSlot^.ColStarts, FWrapScratchCols, Result);
  LSlot^.Row := ARow;
  LSlot^.Cols := ACols;
  LSlot^.LineVersion := FEditor.LineVersion(ARow);
  LSlot^.LineId := PtrUInt(LP);
  LSlot^.SegCount := Result;
  ABreaks := LSlot^.Breaks;
  AColStarts := LSlot^.ColStarts;
end;

function TEditorWrapBase.SegCountOfRow(ARow, ACols: Integer): Integer;
var
  LBreaks, LCols: TTuiWrapBreaks;
begin
  Result := WrapBreaksOf(ARow, ACols, LBreaks, LCols);
end;

function TEditorWrapBase.StepVisual(var ARow, ASeg, ACols: Integer): Boolean;
var
  LCount: Integer;
begin
  Result := False;
  if (ARow < 0) or (ARow > LineCount - 1) then
    Exit;
  LCount := SegCountOfRow(ARow, ACols);
  if ASeg + 1 < LCount then
  begin
    Inc(ASeg);
    Exit(True);
  end;
  if ARow + 1 <= LineCount - 1 then
  begin
    Inc(ARow);
    ASeg := 0;
    Exit(True);
  end;
end;

function TEditorWrapBase.StepVisualBack(var ARow, ASeg, ACols: Integer): Boolean;
begin
  Result := False;
  if (ARow < 0) or (ARow > LineCount - 1) then
    Exit;
  if ASeg > 0 then
  begin
    Dec(ASeg);
    Exit(True);
  end;
  if ARow > 0 then
  begin
    Dec(ARow);
    ASeg := SegCountOfRow(ARow, ACols) - 1;
    if ASeg < 0 then
      ASeg := 0;
    Exit(True);
  end;
end;

procedure TEditorWrapBase.ClampTopVisual(ACols: Integer);
var
  LCount: Integer;
begin
  if ACols < 1 then
    ACols := 1;
  if LineCount <= 0 then
  begin
    FTopRow := 0;
    FTopSeg := 0;
    Exit;
  end;
  if FTopRow < 0 then
    FTopRow := 0
  else if FTopRow > LineCount - 1 then
    FTopRow := LineCount - 1;
  if not FWrap then
  begin
    FTopSeg := 0;
    Exit;
  end;
  if FTopSeg < 0 then
    FTopSeg := 0;
  LCount := SegCountOfRow(FTopRow, ACols);
  if FTopSeg > LCount - 1 then
    FTopSeg := LCount - 1;
  if FTopSeg < 0 then
    FTopSeg := 0;
end;

function TEditorWrapBase.SegByteAtCol(AP: PAnsiChar; ALen, ACol: Integer;
  ALastSeg: Boolean): Integer;
var
  LPos, LStepB, LStepW, LLast, LWidth: Integer;
begin
  if ACol < 0 then
    ACol := 0;
  Result := BytePosForColP(AP, ALen, ACol);
  if ALastSeg or (ALen <= 0) or (Result < ALen) then
    Exit;
  { 非末段右端：吸附段内末字素起点——caret 留本视觉行，不跳到下一段首
    （断点字节属于下一段；不吸附会让 Down 一次跳过一条视觉行）。 }
  LPos := 0;
  LLast := 0;
  LWidth := 0;
  while LPos < ALen do
  begin
    if not RowDisplayStep(AP, ALen, LPos, LWidth, LStepB, LStepW) then
      Break;
    LLast := LPos;
    Inc(LPos, LStepB);
    Inc(LWidth, LStepW);
  end;
  Result := LLast;
end;

function TEditorWrapBase.MaxVisibleWidth: Integer;
var
  LRow, LLeft, LLen, LW: Integer;
  LP: PAnsiChar;
begin
  Result := 0;
  LRow := FTopRow;
  LLeft := FVisRows;
  if LLeft < 1 then
    LLeft := 1;
  while (LRow < LineCount) and (LLeft > 0) do
  begin
    LineView(LRow, LP, LLen);
    LW := RowDisplayColP(LP, LLen, LLen);
    if LW > Result then
      Result := LW;
    Inc(LRow);
    Dec(LLeft);
  end;
end;

procedure WrapCopyCount(var ADst: TTuiWrapBreaks; const ASrc: TTuiWrapBreaks;
  ACount: Integer);
var
  LCap: Integer;
begin
  if ACount <= 0 then
    Exit;
  LCap := System.Length(ADst);
  if LCap < ACount then
  begin
    if LCap < 8 then
      LCap := 8;
    while LCap < ACount do
      LCap := LCap * 2;
    System.SetLength(ADst, LCap);
  end;
  System.Move(ASrc[0], ADst[0], ACount * SizeOf(Integer));
end;

end.
