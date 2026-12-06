unit code888.tui.editor.foldkeys;

{**
 * editor.foldkeys — T5.2 折叠键语义（纯转发，零 IO/零渲染）。
 *
 * 门面 `TEditorFile.KeyOp` 在 z 前缀与上下移动处调用本单元；计算出的目标
 * 字节/列由门面落到 core `IInputEditor`，本单元不改光标、不持视图状态。
 * 与 `editor.fold` 的分工：fold 管范围/投影；本单元管键盘动作。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.event,
  nextpas.core.tui.widget.input_editor,
  code888.tui.selection,
  code888.tui.editor.fold;

{ z 前缀状态机：plain z 置前缀；a/c/o/R 执行并消费；其它键清前缀后放行
  （z 不落正文）；前缀下的 Esc 只取消。返回 True = 本键已消费。 }
function EditorFoldKey(const AEv: TKeyEvent; AFold: TEditorFold;
  AEditor: IInputEditor; var APrefix: Boolean): Boolean;

function EditorFoldToggle(AFold: TEditorFold; AEditor: IInputEditor): Boolean;
function EditorFoldClose(AFold: TEditorFold; AEditor: IInputEditor): Boolean;
function EditorFoldOpen(AFold: TEditorFold; AEditor: IInputEditor): Boolean;
function EditorFoldOpenAll(AFold: TEditorFold): Boolean;

{ 上下移动按可见行走；返回目标字节与同显示列（调用方负责 MoveTo/列缓存）。 }
function EditorFoldMoveVert(AFold: TEditorFold; AEditor: IInputEditor;
  AUp: Boolean; out ATargetByte, AOutCol: Integer): Boolean;

implementation

function EditorFoldRow(AFold: TEditorFold; AEditor: IInputEditor): Integer;
begin
  if (AFold = nil) or (AEditor = nil) then
    Result := -1
  else
    Result := AEditor.LineOfByte(AEditor.CaretByte);
end;

function EditorFoldToggle(AFold: TEditorFold; AEditor: IInputEditor): Boolean;
var
  LRow: Integer;
begin
  LRow := EditorFoldRow(AFold, AEditor);
  Result := (LRow >= 0) and AFold.Toggle(LRow);
end;

function EditorFoldClose(AFold: TEditorFold; AEditor: IInputEditor): Boolean;
var
  LRow: Integer;
begin
  LRow := EditorFoldRow(AFold, AEditor);
  Result := (LRow >= 0) and AFold.CloseAt(LRow);
end;

function EditorFoldOpen(AFold: TEditorFold; AEditor: IInputEditor): Boolean;
var
  LRow: Integer;
begin
  LRow := EditorFoldRow(AFold, AEditor);
  Result := (LRow >= 0) and AFold.OpenAt(LRow);
end;

function EditorFoldOpenAll(AFold: TEditorFold): Boolean;
begin
  Result := (AFold <> nil) and (AFold.Count > 0);
  if Result then
    AFold.OpenAll;
end;

function EditorFoldKey(const AEv: TKeyEvent; AFold: TEditorFold;
  AEditor: IInputEditor; var APrefix: Boolean): Boolean;
begin
  Result := True;
  if APrefix then
  begin
    APrefix := False;
    if (AEv.Code = kcChar) and (not (kmCtrl in AEv.Modifiers)) and
      (not (kmAlt in AEv.Modifiers)) and (not (kmShift in AEv.Modifiers)) then
      case AEv.Ch of
        Ord('a'), Ord('A'):
          begin
            EditorFoldToggle(AFold, AEditor);
            Exit;
          end;
        Ord('c'), Ord('C'):
          begin
            EditorFoldClose(AFold, AEditor);
            Exit;
          end;
        Ord('o'), Ord('O'):
          begin
            EditorFoldOpen(AFold, AEditor);
            Exit;
          end;
        Ord('r'), Ord('R'):
          begin
            EditorFoldOpenAll(AFold);
            Exit;
          end;
      end;
    if AEv.Code = kcEsc then
      Exit;
    Result := False;                    { 非折叠键：清前缀后照常处理 }
    Exit;
  end;
  { Alt+B is the prefix: bare z remains a normal text character and Alt+Z
    stays the wrap toggle (the editor is not modal). }
  if (AEv.Code = kcChar) and (kmAlt in AEv.Modifiers) and
    (not (kmCtrl in AEv.Modifiers)) and (not (kmShift in AEv.Modifiers)) and
    ((AEv.Ch = Ord('b')) or (AEv.Ch = Ord('B'))) then
  begin
    APrefix := True;
    Exit;
  end;
  Result := False;
end;

function EditorFoldMoveVert(AFold: TEditorFold; AEditor: IInputEditor;
  AUp: Boolean; out ATargetByte, AOutCol: Integer): Boolean;
var
  LRow, LTarget, LLineStart, LCol: Integer;
  LLine: string;
begin
  ATargetByte := 0;
  AOutCol := 0;
  Result := False;
  if (AFold = nil) or (AEditor = nil) or (AFold.Count = 0) then
    Exit;
  LRow := AEditor.LineOfByte(AEditor.CaretByte);
  LTarget := LRow;
  repeat
    if AUp then
      LTarget := AFold.PrevVisibleRow(LTarget)
    else
      LTarget := AFold.NextVisibleRow(LTarget);
  until (LTarget < 0) or (LTarget > AEditor.LineCount - 1) or
    (not AFold.HiddenAt(LTarget));
  if (LTarget < 0) or (LTarget > AEditor.LineCount - 1) or (LTarget = LRow) then
    Exit;
  LLineStart := Integer(AEditor.LineStart(LRow));
  LLine := AEditor.LineText(LRow);
  LCol := ColForBytePos(LLine, AEditor.CaretByte - LLineStart);
  LLineStart := Integer(AEditor.LineStart(LTarget));
  LLine := AEditor.LineText(LTarget);
  ATargetByte := LLineStart + BytePosForCol(LLine, LCol);
  AOutCol := LCol;
  Result := True;
end;

end.
