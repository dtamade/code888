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
  code888.tui.editor.fold,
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

  { T2.7 视口前缀缓存：同一行/列宽/档位命中零扫描；MaxSegs 按请求向上
    取余量，后续更大请求可在同一前缀上延长。Complete=False 时 RawCount
    是「下一段边界」计数，只有前 RawCount-1 段可信。 }
  TEditorWrapPrefixEntry = record
    Row, Cols, MaxSegs, RawCount: Integer;
    LineVersion: Int64;
    LineId: PtrUInt;
    Complete: Boolean;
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
    FFold: TEditorFold;                    { T5.2：折叠范围/投影（视图层唯一） }
    FWrapCache: array[0..CODE888_TUI_EDITOR_WRAP_CACHE_LINES - 1] of
      TEditorWrapEntry;
    FWrapScratch: TTuiWrapBreaks;
    FWrapScratchCols: TTuiWrapBreaks;
    FWrapPrefixCache: array[0..3] of TEditorWrapPrefixEntry;
    FWrapPrefixNext: Integer;
    FWrapHits, FWrapMiss: Int64;         { 缓存命中/未命中计数（门测/诊断） }

    procedure AfterOpen; override;
    procedure AfterClose; override;
    procedure AfterEdit(const ASpan: TEditorEditSpan); override;
    procedure AddMemoryBytes(var ABytes: Int64); override;
    procedure WrapCacheClear;
    function WrapBreaksOf(ARow, ACols: Integer;
      out ABreaks, AColStarts: TTuiWrapBreaks): Integer;
    { T2.7 视口前缀：只扫到 AMaxSegs 段即停，返回断点起点数（同
      TuiWrapBreaksCols 口径）。AComplete=True 时 Result 段全部可信；
      False 时最后一项只是下一段边界，仅前 Result-1 段可渲染。 }
    function WrapPrefixOf(ARow, ACols, AMaxSegs: Integer;
      out ABreaks, AColStarts: TTuiWrapBreaks;
      out AComplete: Boolean): Integer;
    function SegCountOfRow(ARow, ACols: Integer): Integer;
    function StepVisual(var ARow, ASeg, ACols: Integer): Boolean;
    function StepVisualBack(var ARow, ASeg, ACols: Integer): Boolean;
    procedure ClampTopVisual(ACols: Integer);
    function SegByteAtCol(AP: PAnsiChar; ALen, ACol: Integer;
      ALastSeg: Boolean): Integer;
    { ALimit > 0：有界探测，任一可见行达到 ALimit 即停（宽 = ALimit）；
      0：精确最大宽（命令路径）。 }
    function MaxVisibleWidth(ALimit: Integer = 0): Integer;
  public
    constructor Create; override;
    destructor Destroy; override;
    function LineCount: Integer;
    procedure WrapCacheStats(out AHits, AMiss: Int64);
    property Fold: TEditorFold read FFold;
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
  FFold := TEditorFold.Create;
  FWrapScratch := nil;
  FWrapScratchCols := nil;
  FWrapPrefixNext := 0;
  WrapCacheClear;
end;

destructor TEditorWrapBase.Destroy;
begin
  FFold.Free;
  inherited Destroy;
end;

procedure TEditorWrapBase.AfterOpen;
begin
  inherited AfterOpen;
  FFold.Attach(FEditor);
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
  FWrapPrefixNext := 0;
  FFold.Clear;
  WrapCacheClear;
end;

procedure TEditorWrapBase.AfterEdit(const ASpan: TEditorEditSpan);
begin
  inherited AfterEdit(ASpan);
  FFold.Adjust(ASpan);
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
  for LI := Low(FWrapPrefixCache) to High(FWrapPrefixCache) do
  begin
    Inc(ABytes, System.Length(FWrapPrefixCache[LI].Breaks) * SizeOf(Integer));
    Inc(ABytes, System.Length(FWrapPrefixCache[LI].ColStarts) * SizeOf(Integer));
  end;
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
  for LI := 0 to High(FWrapPrefixCache) do
  begin
    FWrapPrefixCache[LI].Row := -1;
    FWrapPrefixCache[LI].Cols := 0;
    FWrapPrefixCache[LI].MaxSegs := 0;
    FWrapPrefixCache[LI].RawCount := 0;
    FWrapPrefixCache[LI].LineVersion := 0;
    FWrapPrefixCache[LI].LineId := 0;
    FWrapPrefixCache[LI].Complete := False;
    System.SetLength(FWrapPrefixCache[LI].Breaks, 0);
    System.SetLength(FWrapPrefixCache[LI].ColStarts, 0);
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
  { T2.7：整行纯 ASCII 时断点可算术生成，End/深滚动不再扫全行；非 ASCII
    回退通用扫描（首个非 ASCII 字节即失败，前缀代价有界）。 }
  Result := TuiWrapBreaksAscii(LP, LLen, ACols, FWrapScratch,
    FWrapScratchCols, CODE888_TUI_EDITOR_WRAP_CACHE_MAX_SEGS);
  if Result = 0 then
    Result := TuiWrapBreaksCols(LP, LLen, ACols, FWrapScratch,
      FWrapScratchCols, CODE888_TUI_EDITOR_WRAP_CACHE_MAX_SEGS);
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

function TEditorWrapBase.WrapPrefixOf(ARow, ACols, AMaxSegs: Integer;
  out ABreaks, AColStarts: TTuiWrapBreaks; out AComplete: Boolean): Integer;
var
  LP: PAnsiChar;
  LLen, LI, LMax: Integer;
  LVersion: Int64;
  LId: PtrUInt;
  LSlot: ^TEditorWrapPrefixEntry;
begin
  ABreaks := nil;
  AColStarts := nil;
  AComplete := True;
  if ACols < 1 then
    ACols := 1;
  if AMaxSegs < 1 then
    AMaxSegs := 1
  else if AMaxSegs > CODE888_TUI_EDITOR_WRAP_CACHE_MAX_SEGS then
    AMaxSegs := CODE888_TUI_EDITOR_WRAP_CACHE_MAX_SEGS;
  if ARow < 0 then
    ARow := 0
  else if ARow > LineCount - 1 then
    ARow := LineCount - 1;
  if ARow < 0 then
    Exit(1);
  LineView(ARow, LP, LLen);
  LVersion := FEditor.LineVersion(ARow);
  LId := PtrUInt(LP);
  for LI := 0 to High(FWrapPrefixCache) do
  begin
    LSlot := @FWrapPrefixCache[LI];
    if (LSlot^.Row = ARow) and (LSlot^.Cols = ACols) and
      (LSlot^.LineVersion = LVersion) and (LSlot^.LineId = LId) and
      ((LSlot^.Complete) or (LSlot^.RawCount >= AMaxSegs + 1)) then
    begin
      ABreaks := LSlot^.Breaks;
      AColStarts := LSlot^.ColStarts;
      AComplete := LSlot^.Complete;
      if AComplete then
        Exit(LSlot^.RawCount)
      else
        Exit(AMaxSegs + 1);
    end;
  end;
  { 未命中：取空槽，否则轮转；多扫 8 段余量让同帧不同档位共享前缀。 }
  LSlot := nil;
  for LI := 0 to High(FWrapPrefixCache) do
    if FWrapPrefixCache[LI].Row < 0 then
    begin
      LSlot := @FWrapPrefixCache[LI];
      Break;
    end;
  if LSlot = nil then
  begin
    LSlot := @FWrapPrefixCache[FWrapPrefixNext];
    FWrapPrefixNext := (FWrapPrefixNext + 1) mod System.Length(FWrapPrefixCache);
  end;
  LMax := AMaxSegs + 8;
  if LMax < 64 then
    LMax := 64;
  if LMax > CODE888_TUI_EDITOR_WRAP_CACHE_MAX_SEGS then
    LMax := CODE888_TUI_EDITOR_WRAP_CACHE_MAX_SEGS;
  { T2.7 纯 ASCII 快路径：前缀可打印 ASCII 时段起点 = k*ACols，免
    `RowDisplayStep` 扫描（代码行常见形态）；非 ASCII 回退通用扫描。 }
  LSlot^.RawCount := TuiWrapBreaksAscii(LP, LLen, ACols, LSlot^.Breaks,
    LSlot^.ColStarts, LMax);
  if LSlot^.RawCount = 0 then
    LSlot^.RawCount := TuiWrapBreaksCols(LP, LLen, ACols, LSlot^.Breaks,
      LSlot^.ColStarts, LMax);
  LSlot^.Complete := LSlot^.RawCount <= LMax;
  LSlot^.MaxSegs := LMax;
  LSlot^.Row := ARow;
  LSlot^.Cols := ACols;
  LSlot^.LineVersion := LVersion;
  LSlot^.LineId := LId;
  ABreaks := LSlot^.Breaks;
  AColStarts := LSlot^.ColStarts;
  AComplete := LSlot^.Complete;
  if AComplete then
    Exit(LSlot^.RawCount)
  else
    Exit(AMaxSegs + 1);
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
  LBreaks, LCols: TTuiWrapBreaks;
  LComplete: Boolean;
begin
  Result := False;
  if (ARow < 0) or (ARow > LineCount - 1) then
    Exit;
  if ACols < 1 then
    ACols := 1;
  if ASeg < 0 then
    ASeg := 0;
  LCount := WrapPrefixOf(ARow, ACols, ASeg + 2, LBreaks, LCols, LComplete);
  if not LComplete then
    Dec(LCount);
  if ASeg + 1 < LCount then
  begin
    Inc(ASeg);
    Exit(True);
  end;
  if ARow + 1 <= LineCount - 1 then
  begin
    ARow := FFold.NextVisible(ARow);
    if ARow > LineCount - 1 then
      Exit(False);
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
    ARow := FFold.PrevVisible(ARow);
    if ARow < 0 then
      Exit(False);
    ASeg := SegCountOfRow(ARow, ACols) - 1;
    if ASeg < 0 then
      ASeg := 0;
    Exit(True);
  end;
end;

procedure TEditorWrapBase.ClampTopVisual(ACols: Integer);
var
  LCount: Integer;
  LBreaks, LCols: TTuiWrapBreaks;
  LComplete: Boolean;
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
  if FFold.Count > 0 then
  begin
    LCount := FFold.ClampVisibleRow(FTopRow, LineCount);
    if LCount <> FTopRow then
    begin
      FTopRow := LCount;
      FTopSeg := 0;
    end;
  end;
  if not FWrap then
  begin
    FTopSeg := 0;
    Exit;
  end;
  if FTopSeg < 0 then
    FTopSeg := 0;
  { 页顶段本身已知即可，不必为钳制扫完整行。 }
  LCount := WrapPrefixOf(FTopRow, ACols, FTopSeg + 1, LBreaks, LCols,
    LComplete);
  if not LComplete then
    Dec(LCount);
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

function TEditorWrapBase.MaxVisibleWidth(ALimit: Integer): Integer;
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
    if ALimit > 0 then
    begin
      if not RowDisplayWidthBounded(LP, LLen, 0, ALimit, LW) then
        LW := ALimit;
    end
    else
      LW := RowDisplayColP(LP, LLen, LLen);
    if LW > Result then
      Result := LW;
    if (ALimit > 0) and (Result >= ALimit) then
      Exit;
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
