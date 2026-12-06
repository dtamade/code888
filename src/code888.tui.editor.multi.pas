unit code888.tui.editor.multi;

{**
 * editor.multi — T5.1 多光标/多选区状态与计划（纯逻辑，零 IO）。
 *
 * 选区集合的唯一真源是 core `nextpas.core.text.selection`；本单元只做
 * 编辑器语义：当前选区、Ctrl+D 下一个同词、Ctrl+Alt+↑/↓ 加行光标、
 * 批量插入/删除的编辑计划，以及一次批量操作前/后选区快照（撤销用）。
 *
 * 不依赖 `editor.document`/`session.editor`：所有需要文档几何的方法都
 * 显式收 `IInputEditor`。应用层（TEditorFile）负责把计划写成批量事务、
 * 调 `NoteEdited` 并移动主光标；本单元不碰 buffer、不写盘、不进撤销栈。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.text.selection,
  nextpas.core.text.grapheme,
  nextpas.core.tui.widget.input_editor,
  code888.tui.selection,
  code888.tui.editor.find;

type
  { 一次批量编辑的选区快照：Before = 编辑前，After = 编辑后。
    只有插件/应用层持有；core 撤销标签用 -Id 关联。 }
  TEditorMultiSnapshot = record
    Id: Int64;
    Before: TTextSelectionSet;
    After: TTextSelectionSet;
  end;

  TEditorMulti = class
  private
    FSet: TTextSelectionSet;
    FSnapshots: array of TEditorMultiSnapshot;
    FSnapshotNext: Int64;              { 从 1 递增；0 = 无快照 }
    function OverlapsExisting(AStart, AEnd: Int64): Boolean;
    function PrevDeletionStart(AEditor: IInputEditor; AOffset: Int64): Int64;
    function NextDeletionEnd(AEditor: IInputEditor; AOffset: Int64): Int64;
  public
    constructor Create;
    procedure Clear;

    { 用单光标/单选区重置集合（persistent 单光标仍由 core 负责；这里只
      记录同一份范围，供下一次 Ctrl+D / Alt+Click 扩展）。 }
    procedure ResetToCaret(ACaret: Int64);
    procedure ResetToRange(AStart, AEnd: Int64);
    procedure ResetFromEditor(AEditor: IInputEditor);
    procedure SetSet(const A: TTextSelectionSet);

    function Active: Boolean;          { Count > 1 }
    function Count: Integer;
    function RangeAt(AIndex: Integer): TTextSelectionRange;
    function PrimaryRange: TTextSelectionRange;
    function PrimaryCaret: Int64;
    function PrimaryIndex: Integer;
    function AsSet: TTextSelectionSet;

    procedure AddCaret(AOffset: Int64);
    procedure AddRange(AStart, AEnd: Int64);

    { 收起多光标：只保留主选区（core 光标由调用方按 PrimaryRange 落位）。 }
    procedure CollapseToPrimary;

    { Ctrl+D：当前选择/词的下一个同文命中（精确大小写，不环绕）。
      未激活时调用方应先把当前选区（或词）写进集合。 }
    function SelectNextOccurrence(AEditor: IInputEditor): Boolean;

    { Ctrl+Alt+↑/↓：以主光标所在行列向 ADelta 方向添加一个行内光标。 }
    function AddLineCaret(AEditor: IInputEditor; ADelta: Integer): Boolean;

    { 批量替换计划：每个选区替换为 AText；AAfter 为编辑后的光标集。
      返回 False = 集合为空。 }
    function BuildInsert(AEditor: IInputEditor; const AText: string;
      out AAfter: TTextSelectionSet; out AEdits: TTextEditArray): Boolean;

    { 批量退格/删除计划：有选区删选区，caret 删前/后一个字素（跨行删 LF）。 }
    function BuildDelete(AEditor: IInputEditor; AForward: Boolean;
      out AAfter: TTextSelectionSet; out AEdits: TTextEditArray): Boolean;

    { 快照环（64 条，覆盖最旧）。返回正 Id；调用方把 -Id 写进 core 撤销标签。 }
    function SnapshotPush(const ABefore, AAfter: TTextSelectionSet): Int64;
    function SnapshotBefore(ATag: Int64; out ASet: TTextSelectionSet): Boolean;
    function SnapshotAfter(ATag: Int64; out ASet: TTextSelectionSet): Boolean;
  end;

const
  kEditorMultiSnapshotCap = 64;
  kEditorMultiNoteSuffix = ' · Esc 收拢';

implementation

constructor TEditorMulti.Create;
begin
  inherited Create;
  TextSelectionSetClear(FSet);
  SetLength(FSnapshots, 0);
  FSnapshotNext := 0;
end;

procedure TEditorMulti.Clear;
begin
  TextSelectionSetClear(FSet);
end;

procedure TEditorMulti.ResetToCaret(ACaret: Int64);
begin
  TextSelectionSetClear(FSet);
  TextSelectionSetAddCaret(FSet, ACaret);
end;

procedure TEditorMulti.ResetToRange(AStart, AEnd: Int64);
begin
  TextSelectionSetClear(FSet);
  TextSelectionSetAddRange(FSet, AStart, AEnd);
end;

procedure TEditorMulti.ResetFromEditor(AEditor: IInputEditor);
var
  LStart, LEnd: Integer;
begin
  if AEditor = nil then
  begin
    Clear;
    Exit;
  end;
  AEditor.SelectionSpan(LStart, LEnd);
  if LEnd > LStart then
    ResetToRange(LStart, LEnd)
  else
    ResetToCaret(AEditor.CaretByte);
end;

procedure TEditorMulti.SetSet(const A: TTextSelectionSet);
begin
  FSet := A;
  TextSelectionSetNormalize(FSet);
end;

function TEditorMulti.Active: Boolean;
begin
  Result := TextSelectionSetHasMultiple(FSet);
end;

function TEditorMulti.Count: Integer;
begin
  Result := TextSelectionSetCount(FSet);
end;

function TEditorMulti.RangeAt(AIndex: Integer): TTextSelectionRange;
begin
  Result := TextSelectionSetGet(FSet, AIndex);
end;

function TEditorMulti.PrimaryRange: TTextSelectionRange;
begin
  Result := TextSelectionSetPrimary(FSet);
end;

function TEditorMulti.PrimaryCaret: Int64;
begin
  Result := PrimaryRange.EndByte;
end;

function TEditorMulti.PrimaryIndex: Integer;
begin
  Result := TextSelectionSetPrimaryIndex(FSet);
end;

function TEditorMulti.AsSet: TTextSelectionSet;
begin
  Result := FSet;
end;

procedure TEditorMulti.AddCaret(AOffset: Int64);
begin
  TextSelectionSetAddCaret(FSet, AOffset, True);
end;

procedure TEditorMulti.AddRange(AStart, AEnd: Int64);
begin
  TextSelectionSetAddRange(FSet, AStart, AEnd, True);
end;

procedure TEditorMulti.CollapseToPrimary;
var
  LEnd: Int64;
begin
  { Esc 收起后只留主光标；有主选区时也落到选区末端（与 core 的
    CollapseSelectionToEnd 同形）。 }
  LEnd := PrimaryRange.EndByte;
  TextSelectionSetClear(FSet);
  TextSelectionSetAddCaret(FSet, LEnd);
end;

function TEditorMulti.OverlapsExisting(AStart, AEnd: Int64): Boolean;
var
  LI: Integer;
  LR: TTextSelectionRange;
begin
  for LI := 0 to Count - 1 do
  begin
    LR := RangeAt(LI);
    if (AStart < LR.EndByte) and (AEnd > LR.StartByte) then
      Exit(True);
  end;
  Result := False;
end;

function TEditorMulti.SelectNextOccurrence(AEditor: IInputEditor): Boolean;
var
  LNeedle: string;
  LSearchFrom: Int64;
  LHits: TEditorFindHits;
  LTrunc: Boolean;
  LI: Integer;
  LRange: TTextSelectionRange;
  LStart, LEnd: Int64;
begin
  Result := False;
  if (AEditor = nil) or (Count = 0) then
    Exit;
  LRange := PrimaryRange;
  if LRange.StartByte >= LRange.EndByte then
    Exit;
  LNeedle := AEditor.TextSlice(LRange.StartByte, LRange.EndByte - LRange.StartByte);
  if LNeedle = '' then
    Exit;
  LStart := LRange.StartByte;
  LEnd := LRange.EndByte;
  LSearchFrom := LEnd;
  LHits := EditorFindAllEx(AEditor.Content, LNeedle, [effCaseSensitive], LTrunc);
  for LI := 0 to High(LHits) do
  begin
    if LHits[LI].Start < LSearchFrom then
      Continue;
    LStart := LHits[LI].Start;
    LEnd := LStart + LHits[LI].Len;
    if LEnd <= LStart then
      Continue;
    if OverlapsExisting(LStart, LEnd) then
      Continue;
    AddRange(LStart, LEnd);
    Exit(True);
  end;
end;

function TEditorMulti.AddLineCaret(AEditor: IInputEditor; ADelta: Integer): Boolean;
var
  LBase, LTarget: Int64;
  LRow, LTargetRow, LLineStart, LCol, LOldCount: Integer;
  LLine: string;
begin
  Result := False;
  if (AEditor = nil) or (ADelta = 0) then
    Exit;
  if Count = 0 then
    ResetFromEditor(AEditor);
  LBase := PrimaryCaret;
  LRow := AEditor.LineOfByte(LBase);
  LTargetRow := LRow + ADelta;
  if (LTargetRow < 0) or (LTargetRow >= AEditor.LineCount) then
    Exit;
  LLineStart := Integer(AEditor.LineStart(LRow));
  LLine := AEditor.LineText(LRow);
  LCol := ColForBytePos(LLine, LBase - LLineStart);
  LTarget := Integer(AEditor.LineStart(LTargetRow)) +
    BytePosForCol(AEditor.LineText(LTargetRow), LCol);
  if LTarget = LBase then
    Exit;
  LOldCount := Count;
  AddCaret(LTarget);
  Result := Count > LOldCount;
end;

function TEditorMulti.PrevDeletionStart(AEditor: IInputEditor; AOffset: Int64): Int64;
var
  LRow, LLineStart, LLocal, LP, LPrev: Integer;
  LLine: string;
  LGR: TGraphemeResult;
begin
  Result := AOffset;
  if AOffset <= 0 then
    Exit;
  LRow := AEditor.LineOfByte(AOffset);
  LLineStart := Integer(AEditor.LineStart(LRow));
  LLocal := Integer(AOffset - LLineStart);
  if LLocal = 0 then
    Exit(AOffset - 1);                 { 行首退格：删上一行 LF }
  LLine := AEditor.LineText(LRow);
  LP := 0;
  LPrev := 0;
  while LP < LLocal do
  begin
    LPrev := LP;
    LGR := GraphemeNext(PByte(LLine) + LP, SizeUInt(System.Length(LLine) - LP));
    if LGR.ByteLen <= 0 then
      Break;
    Inc(LP, LGR.ByteLen);
  end;
  Result := LLineStart + LPrev;
end;

function TEditorMulti.NextDeletionEnd(AEditor: IInputEditor; AOffset: Int64): Int64;
var
  LRow, LLineStart, LLocal: Integer;
  LLine: string;
  LGR: TGraphemeResult;
begin
  Result := AOffset;
  if AOffset >= AEditor.ByteLen then
    Exit;
  LRow := AEditor.LineOfByte(AOffset);
  LLineStart := Integer(AEditor.LineStart(LRow));
  LLocal := Integer(AOffset - LLineStart);
  LLine := AEditor.LineText(LRow);
  if LLocal < System.Length(LLine) then
  begin
    LGR := GraphemeNext(PByte(LLine) + LLocal,
      SizeUInt(System.Length(LLine) - LLocal));
    if LGR.ByteLen > 0 then
      Result := AOffset + LGR.ByteLen;
  end
  else
    Result := AOffset + 1;             { 行尾删除：删本行 LF }
end;

function TEditorMulti.BuildInsert(AEditor: IInputEditor; const AText: string;
  out AAfter: TTextSelectionSet; out AEdits: TTextEditArray): Boolean;
begin
  TextSelectionSetClear(AAfter);
  SetLength(AEdits, 0);
  if AEditor = nil then
    Exit(False);
  Result := TextSelectionSetPlanReplace(FSet, AEditor.ByteLen, AText,
    AAfter, AEdits);
end;

function TEditorMulti.BuildDelete(AEditor: IInputEditor; AForward: Boolean;
  out AAfter: TTextSelectionSet; out AEdits: TTextEditArray): Boolean;
var
  LDel: TTextSelectionSet;
  LI, LPrimary: Integer;
  LRange: TTextSelectionRange;
  LFrom, LTo: Int64;
begin
  TextSelectionSetClear(AAfter);
  SetLength(AEdits, 0);
  if AEditor = nil then
    Exit(False);
  TextSelectionSetClear(LDel);
  LPrimary := PrimaryIndex;
  for LI := 0 to Count - 1 do
  begin
    LRange := RangeAt(LI);
    if LRange.EndByte > LRange.StartByte then
    begin
      TextSelectionSetAddRange(LDel, LRange.StartByte, LRange.EndByte,
        LI = LPrimary);
      Continue;
    end;
    if AForward then
      LFrom := LRange.StartByte
    else
      LFrom := PrevDeletionStart(AEditor, LRange.StartByte);
    if AForward then
      LTo := NextDeletionEnd(AEditor, LRange.StartByte)
    else
      LTo := LRange.StartByte;
    if LTo > LFrom then
      TextSelectionSetAddRange(LDel, LFrom, LTo, LI = LPrimary);
  end;
  if TextSelectionSetCount(LDel) = 0 then
    Exit(False);
  Result := TextSelectionSetPlanReplace(LDel, AEditor.ByteLen, '', AAfter, AEdits);
end;

function TEditorMulti.SnapshotPush(const ABefore, AAfter: TTextSelectionSet): Int64;
var
  LSlot: Integer;
begin
  Inc(FSnapshotNext);
  Result := FSnapshotNext;
  if System.Length(FSnapshots) < kEditorMultiSnapshotCap then
    System.SetLength(FSnapshots, System.Length(FSnapshots) + 1);
  if System.Length(FSnapshots) < kEditorMultiSnapshotCap then
    LSlot := System.Length(FSnapshots) - 1
  else
    LSlot := (Result - 1) mod kEditorMultiSnapshotCap;
  FSnapshots[LSlot].Id := Result;
  FSnapshots[LSlot].Before := ABefore;
  FSnapshots[LSlot].After := AAfter;
end;

function TEditorMulti.SnapshotBefore(ATag: Int64;
  out ASet: TTextSelectionSet): Boolean;
var
  LI: Integer;
begin
  for LI := 0 to High(FSnapshots) do
    if FSnapshots[LI].Id = ATag then
    begin
      ASet := FSnapshots[LI].Before;
      Exit(True);
    end;
  TextSelectionSetClear(ASet);
  Result := False;
end;

function TEditorMulti.SnapshotAfter(ATag: Int64;
  out ASet: TTextSelectionSet): Boolean;
var
  LI: Integer;
begin
  for LI := 0 to High(FSnapshots) do
    if FSnapshots[LI].Id = ATag then
    begin
      ASet := FSnapshots[LI].After;
      Exit(True);
    end;
  TextSelectionSetClear(ASet);
  Result := False;
end;

end.
