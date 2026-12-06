unit code888.tui.editor.multictl;

{**
 * editor.multictl — T5.1 多光标应用控制器（批量写回/撤销恢复）。
 *
 * 纯状态与编辑计划在 `editor.multi`；本单元把计划接到 `IInputEditor`：
 * 批量事务、逐笔 `NoteEdited`、撤销快照标签、主光标落位。应用层通过
 * `TEditorMultiHooks` 显式传入编辑器与回调，避免反向依赖 document/session。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.tui.editor.document,
  code888.tui.editor.multi,
  code888.tui.selection,
  nextpas.core.text.conv,
  nextpas.core.text.newlines,
  nextpas.core.text.selection,
  nextpas.core.tui.widget.input_editor;

type
  TEditorMultiNotify = procedure of object;
  TEditorMultiNote = procedure(const AText: string) of object;
  TEditorMultiSelect = function(AStartByte, AEndByte: Integer): Boolean of object;

  { 应用层钩子：批量计划写回 buffer 时需要的编辑器/落账/文案/选区落点。
    全部显式传入，editor.multi 不反向依赖 editor.document/session.editor。 }
  TEditorMultiHooks = record
    Editor: IInputEditor;
    NoteEdited: TEditorMultiNotify;
    SetNote: TEditorMultiNote;
    CloseArmedClear: TEditorMultiNotify;
    SelectToByte: TEditorMultiSelect;
    ReadOnly: Boolean;
    IsOpen: Boolean;
  end;

  { 应用层控制器：状态 + 计划 + 批量写回/撤销恢复。TEditorFile 只持有一个
    实例并转发；重活都在本单元，门面行数不膨胀。 }
  TEditorMultiCtl = class
  private
    FState: TEditorMulti;
    function SelectWordAtCaret(const AHooks: TEditorMultiHooks): Boolean;
    function ApplyPlan(const AHooks: TEditorMultiHooks;
      const ABefore, AAfter: TTextSelectionSet;
      const AEdits: TTextEditArray): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    function State: TEditorMulti;
    function Active: Boolean;
    function Count: Integer;
    function AsSet: TTextSelectionSet;
    function PrimaryCaret: Int64;
    function SelectNext(const AHooks: TEditorMultiHooks): Boolean;
    function AddCaretAtByte(const AHooks: TEditorMultiHooks;
      AByte: Int64): Boolean;
    function AddLineCaret(const AHooks: TEditorMultiHooks;
      ADelta: Integer): Boolean;
    function Collapse(const AHooks: TEditorMultiHooks): Boolean;
    function Insert(const AHooks: TEditorMultiHooks;
      const AText: string): Boolean;
    function Delete(const AHooks: TEditorMultiHooks;
      AForward: Boolean): Boolean;
    function Paste(const AHooks: TEditorMultiHooks;
      const AText: string): Boolean;
    function Cut(const AHooks: TEditorMultiHooks): Boolean;
    function SelectedText(const AHooks: TEditorMultiHooks): string;
    function Undo(const AHooks: TEditorMultiHooks): Boolean;
    function Redo(const AHooks: TEditorMultiHooks): Boolean;
  end;

implementation

 { TEditorMultiCtl }

constructor TEditorMultiCtl.Create;
begin
  inherited Create;
  FState := TEditorMulti.Create;
end;

destructor TEditorMultiCtl.Destroy;
begin
  FState.Free;
  inherited Destroy;
end;

function TEditorMultiCtl.State: TEditorMulti;
begin
  Result := FState;
end;

function TEditorMultiCtl.Active: Boolean;
begin
  Result := FState.Active;
end;

function TEditorMultiCtl.Count: Integer;
begin
  Result := FState.Count;
end;

function TEditorMultiCtl.AsSet: TTextSelectionSet;
begin
  Result := FState.AsSet;
end;

function TEditorMultiCtl.PrimaryCaret: Int64;
begin
  Result := FState.PrimaryCaret;
end;

function TEditorMultiCtl.SelectWordAtCaret(
  const AHooks: TEditorMultiHooks): Boolean;
var
  LRow, LLineStart, LCol, LStart, LLen: Integer;
  LLine: string;
begin
  Result := False;
  if (AHooks.Editor = nil) or (not Assigned(AHooks.SelectToByte)) then
    Exit;
  LRow := AHooks.Editor.LineOfByte(AHooks.Editor.CaretByte);
  LLineStart := Integer(AHooks.Editor.LineStart(LRow));
  LLine := AHooks.Editor.LineText(LRow);
  LCol := ColForBytePos(LLine, AHooks.Editor.CaretByte - LLineStart);
  SelWord(LLine, LCol, LStart, LLen);
  if LLen <= 0 then
    Exit;
  Result := AHooks.SelectToByte(LLineStart + LStart, LLineStart + LStart + LLen);
end;

function TEditorMultiCtl.SelectNext(const AHooks: TEditorMultiHooks): Boolean;
var
  LSelStart, LSelEnd: Integer;
begin
  Result := False;
  if AHooks.Editor = nil then
    Exit;
  if not FState.Active then
  begin
    AHooks.Editor.SelectionSpan(LSelStart, LSelEnd);
    if LSelEnd = LSelStart then
    begin
      if not SelectWordAtCaret(AHooks) then
      begin
        if Assigned(AHooks.SetNote) then
          AHooks.SetNote('无可扩展的词');
        Exit;
      end;
      AHooks.Editor.SelectionSpan(LSelStart, LSelEnd);
    end;
    FState.ResetToRange(LSelStart, LSelEnd);
  end;
  if FState.SelectNextOccurrence(AHooks.Editor) then
  begin
    AHooks.Editor.MoveTo(FState.PrimaryCaret);
    if Assigned(AHooks.SetNote) then
      AHooks.SetNote(IntToStr(FState.Count) + ' 光标' + kEditorMultiNoteSuffix);
    Result := True;
  end
  else if FState.Active then
  begin
    if Assigned(AHooks.SetNote) then
      AHooks.SetNote(IntToStr(FState.Count) + ' 光标 · 无更多匹配');
  end
  else if Assigned(AHooks.SetNote) then
    AHooks.SetNote('无更多匹配');
end;

function TEditorMultiCtl.AddCaretAtByte(const AHooks: TEditorMultiHooks;
  AByte: Int64): Boolean;
var
  LSelStart, LSelEnd: Integer;
begin
  Result := False;
  if (AHooks.Editor = nil) or (AByte < 0) or (AByte > AHooks.Editor.ByteLen) then
    Exit;
  if not FState.Active then
  begin
    AHooks.Editor.SelectionSpan(LSelStart, LSelEnd);
    if LSelEnd > LSelStart then
      FState.ResetToRange(LSelStart, LSelEnd)
    else
      FState.ResetToCaret(AHooks.Editor.CaretByte);
  end;
  FState.AddCaret(AByte);
  AHooks.Editor.MoveTo(FState.PrimaryCaret);
  if FState.Active then
  begin
    if Assigned(AHooks.SetNote) then
      AHooks.SetNote(IntToStr(FState.Count) + ' 光标' + kEditorMultiNoteSuffix);
    Result := True;
  end;
end;

function TEditorMultiCtl.AddLineCaret(const AHooks: TEditorMultiHooks;
  ADelta: Integer): Boolean;
begin
  Result := False;
  if AHooks.Editor = nil then
    Exit;
  if not FState.Active then
    FState.ResetFromEditor(AHooks.Editor);
  if not FState.AddLineCaret(AHooks.Editor, ADelta) then
    Exit;
  AHooks.Editor.MoveTo(FState.PrimaryCaret);
  if Assigned(AHooks.SetNote) then
    AHooks.SetNote(IntToStr(FState.Count) + ' 光标' + kEditorMultiNoteSuffix);
  Result := True;
end;

function TEditorMultiCtl.Collapse(const AHooks: TEditorMultiHooks): Boolean;
begin
  Result := False;
  if (AHooks.Editor = nil) or (not FState.Active) then
    Exit;
  FState.CollapseToPrimary;
  AHooks.Editor.MoveTo(FState.PrimaryCaret);
  if Assigned(AHooks.SetNote) then
    AHooks.SetNote('');
  Result := True;
end;

function TEditorMultiCtl.ApplyPlan(const AHooks: TEditorMultiHooks;
  const ABefore, AAfter: TTextSelectionSet;
  const AEdits: TTextEditArray): Boolean;
var
  LI: Integer;
  LTag: Int64;
begin
  Result := False;
  if (AHooks.Editor = nil) or (not AHooks.IsOpen) then
    Exit;
  if AHooks.ReadOnly then
  begin
    if Assigned(AHooks.SetNote) then
      AHooks.SetNote(code888.tui.editor.document.EditorReadOnlyEditNote);
    Exit;
  end;
  if System.Length(AEdits) = 0 then
    Exit;
  AHooks.Editor.BeginBatch('multi');
  try
    for LI := High(AEdits) downto 0 do
    begin
      AHooks.Editor.Edit(AEdits[LI].StartByte, AEdits[LI].RemoveLen,
        AEdits[LI].InsertText);
      if Assigned(AHooks.NoteEdited) then
        AHooks.NoteEdited;
    end;
    AHooks.Editor.EndBatch;
  except
    AHooks.Editor.RollbackBatch;
    if Assigned(AHooks.NoteEdited) then
      AHooks.NoteEdited;
    FState.SetSet(ABefore);
    AHooks.Editor.MoveTo(FState.PrimaryCaret);
    Exit(False);
  end;
  if Assigned(AHooks.CloseArmedClear) then
    AHooks.CloseArmedClear;
  FState.SetSet(AAfter);
  LTag := FState.SnapshotPush(ABefore, AAfter);
  AHooks.Editor.SetLastTag(-LTag);
  AHooks.Editor.MoveTo(FState.PrimaryCaret);
  if Assigned(AHooks.SetNote) then
    AHooks.SetNote(IntToStr(FState.Count) + ' 光标' + kEditorMultiNoteSuffix);
  Result := True;
end;

function TEditorMultiCtl.Insert(const AHooks: TEditorMultiHooks;
  const AText: string): Boolean;
var
  LBefore, LAfter: TTextSelectionSet;
  LEdits: TTextEditArray;
begin
  Result := False;
  if (AHooks.Editor = nil) or (not FState.Active) then
    Exit;
  LBefore := FState.AsSet;
  if not FState.BuildInsert(AHooks.Editor, AText, LAfter, LEdits) then
    Exit;
  Result := ApplyPlan(AHooks, LBefore, LAfter, LEdits);
end;

function TEditorMultiCtl.Delete(const AHooks: TEditorMultiHooks;
  AForward: Boolean): Boolean;
var
  LBefore, LAfter: TTextSelectionSet;
  LEdits: TTextEditArray;
begin
  Result := False;
  if (AHooks.Editor = nil) or (not FState.Active) then
    Exit;
  LBefore := FState.AsSet;
  if not FState.BuildDelete(AHooks.Editor, AForward, LAfter, LEdits) then
    Exit;
  Result := ApplyPlan(AHooks, LBefore, LAfter, LEdits);
end;

function TEditorMultiCtl.Paste(const AHooks: TEditorMultiHooks;
  const AText: string): Boolean;
begin
  Result := Insert(AHooks, NormalizeToLF(AText));
end;

function TEditorMultiCtl.SelectedText(const AHooks: TEditorMultiHooks): string;
var
  LI: Integer;
  LRange: TTextSelectionRange;
  LText: string;
begin
  Result := '';
  if AHooks.Editor = nil then
    Exit;
  for LI := 0 to FState.Count - 1 do
  begin
    LRange := FState.RangeAt(LI);
    if LRange.EndByte <= LRange.StartByte then
      Continue;
    LText := AHooks.Editor.TextSlice(LRange.StartByte,
      LRange.EndByte - LRange.StartByte);
    if Result <> '' then
      Result := Result + #10;
    Result := Result + LText;
  end;
end;

function TEditorMultiCtl.Cut(const AHooks: TEditorMultiHooks): Boolean;
begin
  Result := False;
  if SelectedText(AHooks) = '' then
    Exit;
  Result := Insert(AHooks, '');
end;

function TEditorMultiCtl.Undo(const AHooks: TEditorMultiHooks): Boolean;
var
  LVersion: Int64;
  LTag: Int64;
  LSet: TTextSelectionSet;
begin
  Result := False;
  if AHooks.Editor = nil then
    Exit;
  LVersion := AHooks.Editor.Version;
  AHooks.Editor.Undo;
  if AHooks.Editor.Version = LVersion then
    Exit;
  if Assigned(AHooks.NoteEdited) then
    AHooks.NoteEdited;
  LTag := AHooks.Editor.LastUndoTag;
  if LTag < 0 then
  begin
    if FState.SnapshotBefore(-LTag, LSet) then
    begin
      FState.SetSet(LSet);
      AHooks.Editor.MoveTo(FState.PrimaryCaret);
    end
    else
      FState.ResetFromEditor(AHooks.Editor);
  end
  else
    FState.ResetFromEditor(AHooks.Editor);
  if Assigned(AHooks.SetNote) then
    AHooks.SetNote('');
  Result := True;
end;

function TEditorMultiCtl.Redo(const AHooks: TEditorMultiHooks): Boolean;
var
  LVersion: Int64;
begin
  Result := False;
  if AHooks.Editor = nil then
    Exit;
  LVersion := AHooks.Editor.Version;
  AHooks.Editor.Redo;
  if AHooks.Editor.Version = LVersion then
    Exit;
  if Assigned(AHooks.NoteEdited) then
    AHooks.NoteEdited;
  FState.ResetFromEditor(AHooks.Editor);
  if Assigned(AHooks.SetNote) then
    AHooks.SetNote('');
  Result := True;
end;

end.

