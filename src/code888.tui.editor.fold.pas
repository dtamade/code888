unit code888.tui.editor.fold;

{**
 * editor.fold — T5.2 编辑器折叠（indent / marker / manual）。
 *
 * 纯模型在 core `nextpas.core.text.fold`（行区间、折叠态、投影、sticky、
 * 编辑增量调整）。本单元只做「编辑器数据面」：从 `IInputEditor` 扫描缩进/
 * 标记生成范围、za/zc/zo/zR 语义、按 `TEditorEditSpan` 调整、持久化用的
 * 折叠头行集。
 *
 * 默认不折叠；未打开文件零范围。视口投影/渲染/键路由在 editor.wrap /
 * editor.view / editor 门面与 session.editor 消费本单元，不在本单元做 IO。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.text.fold,
  nextpas.core.text.view,
  nextpas.core.tui.widget.input_editor,
  code888.tui.selection;

type
  TFoldMark = (fmNone, fmOpen, fmCollapsed);

  TEditorFold = class
  private
    FFolds: TFoldSet;
    FSource: IInputEditor;
    function IndentOfView(const AView: TStringView; out ABlank: Boolean): Integer;
    function IndentOfRow(ARow: Integer; out ABlank: Boolean): Integer;
    procedure GenerateIndentFolds;
    procedure GenerateMarkerFolds;
    function MarkerKindOf(const AView: TStringView): Integer;
    function ManualEndRow(ARow: Integer): Integer;
  public
    constructor Create;
    destructor Destroy; override;

    procedure Clear;
    procedure Attach(AEditor: IInputEditor);
    { Regenerate indent/marker ranges. APreserve keeps collapsed header rows
      (used after an undo/whole-document span). }
    procedure Rebuild(APreserve: Boolean = True);

    function Count: Integer;
    function RangeAt(AIndex: Integer): TFoldRange;
    function FoldUnder(ARow: Integer): Integer;
    function HeaderMark(ARow: Integer): TFoldMark;

    { za / zc / zo / zR. Toggle on a non-header row uses the enclosing range;
      on a row without a range it creates a manual indent fold when the block
      has a body. }
    function Toggle(ARow: Integer): Boolean;
    function CloseAt(ARow: Integer): Boolean;
    function OpenAt(ARow: Integer): Boolean;
    function OpenAll: Boolean;

    function HasCollapsed: Boolean;
    function HiddenAt(ARow: Integer): Boolean;
    function NextVisibleRow(ARow: Integer): Integer;
    function PrevVisibleRow(ARow: Integer): Integer;
    { 跳过隐藏行：ARow 可见时返回其后第一个可见行，隐藏时返回区间尾。 }
    function NextVisible(ARow: Integer): Integer;
    function PrevVisible(ARow: Integer): Integer;
    { 页顶钳制：隐藏则推进到下一可见；越过末行则取最后可见行。 }
    function ClampVisibleRow(ARow, ALineCount: Integer): Integer;
    function VisibleRowCount(ALineCount: Integer): Integer;
    function ProjectionRowOf(ARow: Integer): Integer;
    function RowAtProjection(AProjectionRow, ALineCount: Integer): Integer;
    function StickyHeader(ATopRow: Integer): Integer;

    procedure Adjust(const ASpan: TEditorEditSpan);
    function CollapsedStartRows: TIntArray;
    procedure RestoreCollapsed(const ARows: array of Integer);
  end;

implementation

function StartsWithCI(AP: PAnsiChar; ALen: Integer; const ALit: string): Boolean;
var
  LI: Integer;
  LC: Byte;
  LL: Byte;
begin
  Result := False;
  if (AP = nil) or (ALen < System.Length(ALit)) then
    Exit;
  for LI := 1 to System.Length(ALit) do
  begin
    LC := Byte(AP[LI - 1]);
    LL := Byte(ALit[LI]);
    if (LC >= Ord('A')) and (LC <= Ord('Z')) then
      Inc(LC, 32);
    if (LL >= Ord('A')) and (LL <= Ord('Z')) then
      Inc(LL, 32);
    if LC <> LL then
      Exit;
  end;
  Result := True;
end;

constructor TEditorFold.Create;
begin
  inherited Create;
  FFolds := TFoldSet.Create;
  FSource := nil;
end;

destructor TEditorFold.Destroy;
begin
  FFolds.Free;
  inherited Destroy;
end;

procedure TEditorFold.Clear;
begin
  FFolds.Clear;
end;

procedure TEditorFold.Attach(AEditor: IInputEditor);
begin
  FSource := AEditor;
  Rebuild(False);
end;

function TEditorFold.IndentOfView(const AView: TStringView;
  out ABlank: Boolean): Integer;
var
  LI: Integer;
  LTab, LCol: Integer;
  LB: Byte;
begin
  ABlank := True;
  LCol := 0;
  LTab := TuiTabWidthGet;
  if LTab < 1 then
    LTab := 1;
  for LI := 0 to Integer(AView.Len) - 1 do
  begin
    LB := Byte(AView.Data[LI]);
    if LB = 32 then
      Inc(LCol)
    else if LB = 9 then
      Inc(LCol, LTab - (LCol mod LTab))
    else
    begin
      ABlank := False;
      Break;
    end;
  end;
  Result := LCol;
end;

function TEditorFold.IndentOfRow(ARow: Integer; out ABlank: Boolean): Integer;
begin
  ABlank := True;
  Result := 0;
  if FSource = nil then
    Exit;
  Result := IndentOfView(FSource.LineView(ARow).Text, ABlank);
end;

procedure TEditorFold.GenerateIndentFolds;
var
  LStackStart, LStackIndent: array of Integer;
  LTop, LRow, LIndent, LEndRow, LPrevNonBlank: Integer;
  LBlank: Boolean;
begin
  SetLength(LStackStart, 0);
  SetLength(LStackIndent, 0);
  LTop := 0;
  LPrevNonBlank := -1;
  if FSource = nil then
    Exit;
  for LRow := 0 to FSource.LineCount - 1 do
  begin
    LIndent := IndentOfRow(LRow, LBlank);
    if LBlank then
      Continue;
    while (LTop > 0) and (LIndent <= LStackIndent[LTop - 1]) do
    begin
      { 折体止于上一个非空行：尾随空行不隐藏，空体不生成范围。 }
      LEndRow := LPrevNonBlank + 1;
      if LEndRow > LStackStart[LTop - 1] + 1 then
        FFolds.Add(LStackStart[LTop - 1], LEndRow, fkIndent, False);
      Dec(LTop);
    end;
    if LTop >= System.Length(LStackStart) then
    begin
      System.SetLength(LStackStart, LTop + 8);
      System.SetLength(LStackIndent, LTop + 8);
    end;
    LStackStart[LTop] := LRow;
    LStackIndent[LTop] := LIndent;
    Inc(LTop);
    LPrevNonBlank := LRow;
  end;
  while LTop > 0 do
  begin
    LEndRow := LPrevNonBlank + 1;
    if LEndRow > LStackStart[LTop - 1] + 1 then
      FFolds.Add(LStackStart[LTop - 1], LEndRow, fkIndent, False);
    Dec(LTop);
  end;
end;

function TEditorFold.MarkerKindOf(const AView: TStringView): Integer;
var
  LP: PAnsiChar;
  LLen, LSkip: Integer;
begin
  Result := 0;
  LP := AView.Data;
  LLen := Integer(AView.Len);
  LSkip := 0;
  while (LSkip < LLen) and ((LP[LSkip] = ' ') or (LP[LSkip] = #9)) do
    Inc(LSkip);
  Dec(LLen, LSkip);
  Inc(LP, LSkip);
  if (LLen <= 0) then
    Exit;
  if StartsWithCI(LP, LLen, '{$endregion') or
    StartsWithCI(LP, LLen, '// endregion') or
    StartsWithCI(LP, LLen, '//endregion') or
    StartsWithCI(LP, LLen, '#endregion') or
    StartsWithCI(LP, LLen, '# endregion') then
    Exit(-1);
  if StartsWithCI(LP, LLen, '{$region') or
    StartsWithCI(LP, LLen, '// region') or
    StartsWithCI(LP, LLen, '//region') or
    StartsWithCI(LP, LLen, '#region') or
    StartsWithCI(LP, LLen, '# region') then
    Exit(1);
end;

procedure TEditorFold.GenerateMarkerFolds;
var
  LStarts: array of Integer;
  LTop, LRow, LKind: Integer;
begin
  SetLength(LStarts, 0);
  LTop := 0;
  if FSource = nil then
    Exit;
  for LRow := 0 to FSource.LineCount - 1 do
  begin
    LKind := MarkerKindOf(FSource.LineView(LRow).Text);
    if LKind < 0 then
    begin
      if LTop > 0 then
      begin
        if LRow + 1 > LStarts[LTop - 1] + 1 then
          FFolds.Add(LStarts[LTop - 1], LRow + 1, fkMarker, False);
        Dec(LTop);
      end;
    end
    else if LKind > 0 then
    begin
      if LTop >= System.Length(LStarts) then
        System.SetLength(LStarts, LTop + 8);
      LStarts[LTop] := LRow;
      Inc(LTop);
    end;
  end;
end;

procedure TEditorFold.Rebuild(APreserve: Boolean);
var
  LCollapsed: TIntArray;
begin
  LCollapsed := nil;
  if APreserve then
    LCollapsed := FFolds.CollapsedStartRows;
  FFolds.Clear;
  if FSource <> nil then
  begin
    GenerateIndentFolds;
    GenerateMarkerFolds;
    FFolds.Normalize;
  end;
  if APreserve and (System.Length(LCollapsed) > 0) then
    RestoreCollapsed(LCollapsed);
end;

function TEditorFold.Count: Integer;
begin
  Result := FFolds.Count;
end;

function TEditorFold.RangeAt(AIndex: Integer): TFoldRange;
begin
  Result := FFolds.Get(AIndex);
end;

function TEditorFold.FoldUnder(ARow: Integer): Integer;
begin
  Result := FFolds.FoldUnder(ARow);
end;

function TEditorFold.HeaderMark(ARow: Integer): TFoldMark;
var
  LI, LBest, LEnd: Integer;
  R: TFoldRange;
begin
  Result := fmNone;
  LBest := -1;
  LEnd := -1;
  for LI := 0 to FFolds.Count - 1 do
  begin
    R := FFolds.Get(LI);
    if (R.StartRow = ARow) and (R.EndRow > LEnd) then
    begin
      LBest := LI;
      LEnd := R.EndRow;
    end;
  end;
  if LBest >= 0 then
  begin
    if FFolds.IsCollapsed(LBest) then
      Result := fmCollapsed
    else
      Result := fmOpen;
  end;
end;

function TEditorFold.ManualEndRow(ARow: Integer): Integer;
var
  LRow, LIndent, LRowIndent: Integer;
  LBlank, LRowBlank: Boolean;
begin
  Result := -1;
  if FSource = nil then
    Exit;
  LIndent := IndentOfRow(ARow, LBlank);
  if LBlank then
    Exit;
  for LRow := ARow + 1 to FSource.LineCount - 1 do
  begin
    LRowIndent := IndentOfRow(LRow, LRowBlank);
    if LRowBlank then
      Continue;
    if LRowIndent <= LIndent then
      Exit(LRow);
  end;
  Result := FSource.LineCount;
end;

function TEditorFold.Toggle(ARow: Integer): Boolean;
var
  LIndex, LEndRow: Integer;
begin
  Result := False;
  if FSource = nil then
    Exit;
  LIndex := FFolds.FoldUnder(ARow);
  if LIndex < 0 then
  begin
    LEndRow := ManualEndRow(ARow);
    if (LEndRow > ARow + 1) and
      (FFolds.Add(ARow, LEndRow, fkManual, True) >= 0) then
    begin
      FFolds.Normalize;
      Exit(True);
    end;
    Exit;
  end;
  Result := FFolds.SetCollapsed(LIndex, not FFolds.IsCollapsed(LIndex));
end;

function TEditorFold.CloseAt(ARow: Integer): Boolean;
var
  LIndex: Integer;
begin
  LIndex := FFolds.FoldUnder(ARow);
  if LIndex < 0 then
    Exit(False);
  Result := FFolds.SetCollapsed(LIndex, True);
end;

function TEditorFold.OpenAt(ARow: Integer): Boolean;
var
  LIndex: Integer;
begin
  LIndex := FFolds.FoldUnder(ARow);
  if LIndex < 0 then
    Exit(False);
  Result := FFolds.SetCollapsed(LIndex, False);
end;

function TEditorFold.OpenAll: Boolean;
begin
  FFolds.SetAllCollapsed(False);
  Result := True;
end;

function TEditorFold.HasCollapsed: Boolean;
begin
  Result := System.Length(FFolds.CollapsedStartRows) > 0;
end;

function TEditorFold.HiddenAt(ARow: Integer): Boolean;
begin
  Result := FFolds.HiddenAt(ARow);
end;

function TEditorFold.NextVisibleRow(ARow: Integer): Integer;
begin
  Result := FFolds.NextVisibleRow(ARow);
end;

function TEditorFold.PrevVisibleRow(ARow: Integer): Integer;
begin
  Result := FFolds.PrevVisibleRow(ARow);
end;

function TEditorFold.NextVisible(ARow: Integer): Integer;
begin
  Result := ARow;
  repeat
    Result := FFolds.NextVisibleRow(Result);
  until (Result < 0) or (not FFolds.HiddenAt(Result));
end;

function TEditorFold.PrevVisible(ARow: Integer): Integer;
begin
  Result := ARow;
  repeat
    Result := FFolds.PrevVisibleRow(Result);
  until (Result < 0) or (not FFolds.HiddenAt(Result));
end;

function TEditorFold.ClampVisibleRow(ARow, ALineCount: Integer): Integer;
begin
  if ALineCount <= 0 then
    Exit(0);
  Result := ARow;
  if Result < 0 then
    Result := 0
  else if Result > ALineCount - 1 then
    Result := ALineCount - 1;
  if FFolds.HiddenAt(Result) then
  begin
    Result := NextVisible(Result);
    if Result > ALineCount - 1 then
      Result := FFolds.RowAtProjection(FFolds.VisibleRowCount(ALineCount) - 1,
        ALineCount);
  end;
end;

function TEditorFold.VisibleRowCount(ALineCount: Integer): Integer;
begin
  Result := FFolds.VisibleRowCount(ALineCount);
end;

function TEditorFold.ProjectionRowOf(ARow: Integer): Integer;
begin
  Result := FFolds.ProjectionRowOf(ARow);
end;

function TEditorFold.RowAtProjection(AProjectionRow, ALineCount: Integer): Integer;
begin
  Result := FFolds.RowAtProjection(AProjectionRow, ALineCount);
end;

function TEditorFold.StickyHeader(ATopRow: Integer): Integer;
begin
  Result := FFolds.StickyHeader(ATopRow);
end;

procedure TEditorFold.Adjust(const ASpan: TEditorEditSpan);
begin
  if (FSource = nil) or (FFolds.Count = 0) then
    Exit;
  { Whole-document spans (undo/redo, replace) have no usable fold delta;
    regenerate and preserve collapsed header rows. }
  if (ASpan.Row = 0) and
    ((ASpan.RemovedLines >= FSource.LineCount - 1) or
     (ASpan.InsertedLines >= FSource.LineCount - 1)) then
  begin
    Rebuild(True);
    Exit;
  end;
  FFolds.Adjust(ASpan.Row, ASpan.RemovedLines, ASpan.InsertedLines);
end;

function TEditorFold.CollapsedStartRows: TIntArray;
begin
  Result := FFolds.CollapsedStartRows;
end;

procedure TEditorFold.RestoreCollapsed(const ARows: array of Integer);
var
  LI, LJ: Integer;
  R: TFoldRange;
begin
  for LI := 0 to FFolds.Count - 1 do
    FFolds.SetCollapsed(LI, False);
  for LI := 0 to System.High(ARows) do
    for LJ := 0 to FFolds.Count - 1 do
    begin
      R := FFolds.Get(LJ);
      if R.StartRow = ARows[LI] then
      begin
        FFolds.SetCollapsed(LJ, True);
        Break;
      end;
    end;
end;

end.
