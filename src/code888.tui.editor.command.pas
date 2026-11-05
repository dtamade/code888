unit code888.tui.editor.command;

{**
 * editor.command — 编辑语义（插入/删除/缩进/行命令）。
 *
 * 鼠标视觉寻址在 `editor.mouse`；E6-A 自动配对在 `editor.pair`。
 *
 * 每次内容变更走 core `IInputEditor` 既有写漏斗（`PasteText`/
 * `ReplaceContent`/`DeleteSelected`），随后调用继承来的 `NoteEdited`
 * 统一落账。键路决策 `KeyOp` 在门面层（它只做分派，不持状态）。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version,
  code888.tui.port,
  code888.tui.syntax,
  code888.tui.selection,
  code888.tui.editor.doc,
  code888.tui.editor.document,
  code888.tui.editor.view,
  nextpas.core.text.utf8,
  nextpas.core.text.unicode.casefold,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.input_editor;

type
  { 键路决策（session 侧映射为 effect）。 }
  TEditorKeyOp = (ekoPass, ekoConsumed, ekoNeedOpen, ekoNeedSave,
    ekoNeedExternal, ekoClose);

  { E3-T5 行级命令（`EditorCommandOf` 的产出口）。 }
  TEditorCommand = (edcNone, edcDuplicateLine, edcMoveLineUp, edcMoveLineDown,
    edcDeleteLine, edcDeleteToLineEnd, edcJoinLine, edcToggleCase,
    edcToggleComment);

  TEditorCommandBase = class(TEditorViewBase)
  protected
    procedure DelegateEdit(const AEv: TKeyEvent);
    function EditRange(AStart, AEnd: Integer; const ARepl: string;
      ACaret: Integer): Boolean;
  public
    function ApplyText(const ANewText: string; ANewCaret: Integer): Boolean;
    function CaretWindow(ABefore, AAfter: Integer;
      out AStartByte: Integer): string;
    function InsertTab: Boolean;
    function OutdentLine: Boolean;
    function IndentTextForEnter(const APrevLine: string): string;
    function CaretLinePrefix: string;
    procedure EnterWithIndent;
    function DuplicateLine: Boolean;
    function MoveLineUp: Boolean;
    function MoveLineDown: Boolean;
    function DeleteLine: Boolean;
    function DeleteToLineEnd: Boolean;
    function JoinWithNext: Boolean;
    function ToggleCaseSelection: Boolean;
    function ToggleComment: Boolean;
  end;

function EditorCommandOf(const AEv: TKeyEvent): TEditorCommand;
function EditorToggleCaseText(const AText: string): string;
function IndentKindOfLang(ALang: TLangId): TEditorIndentKind;

implementation

{ Ctrl+字母比对（大小写等价：'a' 与 'A' 同判；非字母不命中）。 }
function CtrlLetterIs(ACh: LongWord; ALower: Char): Boolean;
begin
  Result := (ACh = Ord(ALower)) or (ACh = Ord(ALower) - 32);
end;

procedure TEditorCommandBase.DelegateEdit(const AEv: TKeyEvent);
begin
  FEditor.HandleKey(AEv);                { core 键路由 }
  NoteEdited;
end;




function TEditorCommandBase.ApplyText(const ANewText: string; ANewCaret: Integer): Boolean;
begin
  Result := False;
  if not FOpen then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;
    Exit;
  end;
  if Int64(System.Length(ANewText)) > Int64(CODE888_TUI_FILE_MAX_BYTES) then
    Exit;
  FEditor.ReplaceContent(ANewText, ANewCaret);   { 单撤销步（core 整文替换） }
  FCloseArmed := False;
  NoteEdited;
  Result := True;
end;

function TEditorCommandBase.CaretWindow(ABefore, AAfter: Integer;
  out AStartByte: Integer): string;
var
  LCaret, LFrom, LTo: Integer;
begin
  Result := '';
  AStartByte := 0;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LCaret := FEditor.CaretByte;
  LFrom := LCaret - ABefore;
  if LFrom < 0 then
    LFrom := 0;
  LTo := LCaret + AAfter;
  if LTo > Integer(FEditor.ByteLen) then
    LTo := Integer(FEditor.ByteLen);
  if LTo <= LFrom then
    Exit;
  AStartByte := LFrom;
  Result := FEditor.TextSlice(LFrom, LTo - LFrom);
end;

function TEditorCommandBase.InsertTab: Boolean;
begin
  Result := False;
  if not FOpen then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;
    Exit;
  end;
  { 文件域帽与粘贴同口径（+1 字节，保守判；超帽拒绝不截断） }
  if FEditor.ByteLen + 1 > Int64(CODE888_TUI_FILE_MAX_BYTES) then
    Exit;
  FEditor.PasteText(#9);                 { core 唯一文本插入漏斗：替换选区 = 单撤销步 }
  FCloseArmed := False;
  NoteEdited;
  Result := True;
end;

function TEditorCommandBase.OutdentLine: Boolean;
var
  LSelStart, LSelEnd, LCaret, LCount: Integer;
  LRow0, LRow1, LRow: Integer;
  LCnts: array of Integer;
  LLineStart, LLineEnd, LSkip, LCopyLen: Integer;
  LTotal, LOut, LNewCaret, LRemovedBefore: Integer;
  LClamped: Boolean;
  LContent, LNew: string;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;
    Exit;
  end;
  LCount := FEditor.LineCount;
  if LCount <= 0 then
    Exit;
  FEditor.SelectionSpan(LSelStart, LSelEnd);
  LCaret := FEditor.CaretByte;
  if LSelEnd > LSelStart then
  begin
    LRow0 := FEditor.LineOfByte(LSelStart);
    LRow1 := FEditor.LineOfByte(LSelEnd);
    { 选区止于行首：该行未被覆盖（主流编辑器同口径） }
    if (LRow1 > LRow0) and
      (LSelEnd = Integer(FEditor.LineStart(LRow1))) then
      Dec(LRow1);
  end
  else
  begin
    LRow0 := FEditor.CursorRow;
    LRow1 := LRow0;
  end;
  if LRow0 < 0 then
    LRow0 := 0;
  if LRow1 >= LCount then
    LRow1 := LCount - 1;
  if LRow0 > LRow1 then
    Exit;

  { 命令级整篇成文：一次所有权拷贝（逐键路径不再付此成本）。 }
  LContent := FEditor.Content;
  System.SetLength(LCnts, LCount);
  LTotal := 0;
  for LRow := LRow0 to LRow1 do
  begin
    LLineStart := Integer(FEditor.LineStart(LRow));
    if LRow + 1 < LCount then
      LLineEnd := Integer(FEditor.LineStart(LRow + 1)) - 1   { LF 位置 = 行体尾 }
    else
      LLineEnd := System.Length(LContent);
    if LLineEnd < LLineStart then
      LLineEnd := LLineStart;
    LCnts[LRow] := EditorOutdentBytesP(@LContent[LLineStart + 1],
      LLineEnd - LLineStart);
    Inc(LTotal, LCnts[LRow]);
  end;
  if LTotal <= 0 then
    Exit;                                { 无可反缩进：零副作用 }

  { 新全文一次构造：逐行抄行体、跳过本行删除前缀；行间 LF 原样保留 }
  System.SetLength(LNew, System.Length(LContent) - LTotal);
  LOut := 1;
  for LRow := 0 to LCount - 1 do
  begin
    LLineStart := Integer(FEditor.LineStart(LRow));
    if LRow + 1 < LCount then
      LLineEnd := Integer(FEditor.LineStart(LRow + 1)) - 1
    else
      LLineEnd := System.Length(LContent);
    if LLineEnd < LLineStart then
      LLineEnd := LLineStart;
    LSkip := LCnts[LRow];
    LCopyLen := LLineEnd - LLineStart - LSkip;
    if LCopyLen > 0 then
      System.Move(LContent[LLineStart + LSkip + 1], LNew[LOut], LCopyLen);
    Inc(LOut, LCopyLen);
    if LRow + 1 < LCount then
    begin
      LNew[LOut] := #10;
      Inc(LOut);
    end;
  end;

  { 光标映射：删除均在行首；跨过已删前缀的偏移左移，落在前缀内贴新行首 }
  LNewCaret := LCaret;
  LRemovedBefore := 0;
  LClamped := False;
  for LRow := LRow0 to LRow1 do
  begin
    if LCnts[LRow] <= 0 then
      Continue;
    LLineStart := Integer(FEditor.LineStart(LRow));
    if LLineStart + LCnts[LRow] <= LCaret then
      Inc(LRemovedBefore, LCnts[LRow])
    else if LLineStart < LCaret then
    begin
      LNewCaret := LLineStart - LRemovedBefore;
      LClamped := True;
      Break;
    end;
  end;
  if not LClamped then
    Dec(LNewCaret, LRemovedBefore);

  FEditor.ReplaceContent(LNew, LNewCaret);   { 单撤销步（core 整文替换） }
  FCloseArmed := False;
  NoteEdited;
  Result := True;
end;

function TEditorCommandBase.IndentTextForEnter(const APrevLine: string): string;
begin
  Result := EditorEnterText(APrevLine, IndentKindOfLang(FLang));
end;

function TEditorCommandBase.CaretLinePrefix: string;
var
  LRow, LStart, LCaret: Integer;
begin
  Result := '';
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LCaret := FEditor.CaretByte;
  LRow := FEditor.CursorRow;
  if (LRow < 0) or (LRow >= FEditor.LineCount) then
    Exit;
  LStart := Integer(FEditor.LineStart(LRow));
  if LCaret <= LStart then
    Exit;
  Result := FEditor.TextSlice(LStart, LCaret - LStart);
end;

procedure TEditorCommandBase.EnterWithIndent;
begin
  if not FOpen then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;
    Exit;
  end;
  { 一次插入 `#10 + 缩进`：单撤销步（与 core `InsertNewline` 同粒度）；
    前导继承 + 块增量由纯函数表定，本处只做一次写。 }
  FEditor.PasteText(IndentTextForEnter(CaretLinePrefix));
  FCloseArmed := False;
  NoteEdited;
end;

function TEditorCommandBase.DuplicateLine: Boolean;
var
  LRow, LStart, LBodyEnd, LCaret, LOff: Integer;
  LLine: string;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LCaret := FEditor.CaretByte;
  LRow := RowOfByte(LCaret);
  LStart := LineStartByte(LRow);
  LBodyEnd := LineBodyEnd(LRow);
  LOff := LCaret - LStart;
  if LOff < 0 then LOff := 0;
  if LOff > LBodyEnd - LStart then LOff := LBodyEnd - LStart;
  LLine := FEditor.LineText(LRow);
  { 副本落在本行之下：插入「本行 + LF」到行首，原行整体后移一行 }
  Result := EditRange(LStart, LStart, LLine + #10,
    LStart + System.Length(LLine) + 1 + LOff);
end;

function TEditorCommandBase.MoveLineUp: Boolean;
var
  LRow, LPrevStart, LCurStart, LCurEnd, LCaret, LOff: Integer;
  LCurText, LPrevText: string;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LCaret := FEditor.CaretByte;
  LRow := RowOfByte(LCaret);
  if LRow <= 0 then
    Exit;                                { 首行上移：无操作 }
  LPrevStart := LineStartByte(LRow - 1);
  LCurStart := LineStartByte(LRow);
  LCurEnd := LineBodyEnd(LRow);
  LOff := LCaret - LCurStart;
  if LOff < 0 then LOff := 0;
  if LOff > LCurEnd - LCurStart then LOff := LCurEnd - LCurStart;
  LCurText := FEditor.LineText(LRow);
  LPrevText := FEditor.LineText(LRow - 1);
  { 跨度 = 上一行 + LF + 本行；替换 = 本行 + LF + 上一行（行尾 LF 留在原地） }
  Result := EditRange(LPrevStart, LCurEnd, LCurText + #10 + LPrevText,
    LPrevStart + LOff);
end;

function TEditorCommandBase.MoveLineDown: Boolean;
var
  LRow, LCurStart, LCurEnd, LNextStart, LNextEnd, LCaret, LOff: Integer;
  LCurText, LNextText: string;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LCaret := FEditor.CaretByte;
  LRow := RowOfByte(LCaret);
  if LRow >= LineCount - 1 then
    Exit;                                { 末行下移：无操作 }
  LCurStart := LineStartByte(LRow);
  LCurEnd := LineBodyEnd(LRow);
  LNextStart := LineStartByte(LRow + 1);
  LNextEnd := LineBodyEnd(LRow + 1);
  LOff := LCaret - LCurStart;
  if LOff < 0 then LOff := 0;
  if LOff > LCurEnd - LCurStart then LOff := LCurEnd - LCurStart;
  LCurText := FEditor.LineText(LRow);
  LNextText := FEditor.LineText(LRow + 1);
  { 跨度 = 本行 + LF + 下一行；替换 = 下一行 + LF + 本行 }
  Result := EditRange(LCurStart, LNextEnd, LNextText + #10 + LCurText,
    LCurStart + System.Length(LNextText) + 1 + LOff);
end;

function TEditorCommandBase.DeleteLine: Boolean;
var
  LRow, LCount, LRangeStart, LRangeEnd, LNewCaret, LBodyEnd: Integer;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LCount := LineCount;
  LRow := RowOfByte(FEditor.CaretByte);
  LBodyEnd := LineBodyEnd(LRow);
  if LRow + 1 < LCount then
  begin
    LRangeStart := LineStartByte(LRow);
    LRangeEnd := LineStartByte(LRow + 1);      { 含本行尾部 LF }
    LNewCaret := LRangeStart;
  end
  else if LRow > 0 then
  begin
    LRangeStart := LineBodyEnd(LRow - 1);      { 末行：删前一行 LF + 本行 }
    LRangeEnd := LBodyEnd;
    LNewCaret := LRangeStart;
  end
  else
  begin
    LRangeStart := 0;
    LRangeEnd := LBodyEnd;
    LNewCaret := 0;
  end;
  if LRangeEnd <= LRangeStart then
    Exit;                                { 唯一空行：无可删 }
  Result := EditRange(LRangeStart, LRangeEnd, '', LNewCaret);
end;

function TEditorCommandBase.DeleteToLineEnd: Boolean;
var
  LRow, LBodyEnd, LCaret: Integer;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LCaret := FEditor.CaretByte;
  LRow := RowOfByte(LCaret);
  LBodyEnd := LineBodyEnd(LRow);
  if LCaret < LBodyEnd then
    Result := EditRange(LCaret, LBodyEnd, '', LCaret)
  else if LRow + 1 < LineCount then
    Result := EditRange(LCaret, LCaret + 1, '', LCaret)   { 行尾：删 LF 接合 }
  else
    Result := False;                     { 文末行尾：无操作 }
end;

function TEditorCommandBase.JoinWithNext: Boolean;
var
  LRow, LBodyEnd, LNextStart, LNextEnd, LP, LLen, LSpaceStart: Integer;
  LRepl, LNeedSpace, LProbe1, LProbe2: string;
  LPointer: PAnsiChar;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  LRow := RowOfByte(FEditor.CaretByte);
  if LRow + 1 >= LineCount then
    Exit;
  LBodyEnd := LineBodyEnd(LRow);
  LNextStart := LineStartByte(LRow + 1);
  LNextEnd := LineBodyEnd(LRow + 1);
  LineView(LRow + 1, LPointer, LLen);
  LSpaceStart := LNextStart;
  LP := 0;
  while (LP < LLen) and ((LPointer[LP] = ' ') or (LPointer[LP] = #9)) do
  begin
    Inc(LP);
    Inc(LSpaceStart);
  end;
  LNeedSpace := '';
  if (LBodyEnd > LineStartByte(LRow)) and (LSpaceStart < LNextEnd) then
  begin
    LProbe1 := FEditor.TextSlice(LBodyEnd - 1, 1);
    LProbe2 := FEditor.TextSlice(LSpaceStart, 1);
    if (LProbe1 <> '') and (LProbe1[1] <> ' ') and (LProbe1[1] <> #9) and
      (LProbe2 <> '') and (LProbe2[1] <> ' ') and (LProbe2[1] <> #9) then
      LNeedSpace := ' ';
  end;
  Result := EditRange(LBodyEnd, LSpaceStart, LNeedSpace,
    LBodyEnd + System.Length(LNeedSpace));
end;

function TEditorCommandBase.ToggleCaseSelection: Boolean;
var
  LStart, LEnd: Integer;
  LOld, LNew: string;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  FEditor.SelectionSpan(LStart, LEnd);
  if LEnd <= LStart then
    Exit;                                { 无选区：无操作 }
  LOld := FEditor.TextSlice(LStart, LEnd - LStart);
  LNew := EditorToggleCaseText(LOld);
  if LNew = LOld then
    Exit;                                { 无可切码点：零副作用 }
  if not EditRange(LStart, LEnd, LNew, LStart + System.Length(LNew)) then
    Exit;
  SelectToByte(LStart, LStart + System.Length(LNew));  { 保留可见选区 }
  Result := True;
end;

{ T4.4：新文本中第 ARow 行（0 基）的文本与相对偏移（用于 caret 复原）。 }
function CommentToggleLineAt(const AText: string; ARow: Integer;
  out AOffset: Integer): string;
var
  LI, LPos, LNext: Integer;
begin
  Result := '';
  AOffset := 0;
  LPos := 1;
  for LI := 0 to ARow - 1 do
  begin
    while (LPos <= System.Length(AText)) and (AText[LPos] <> #10) do
      Inc(LPos);
    Inc(LPos);
  end;
  AOffset := LPos - 1;
  LNext := LPos;
  while (LNext <= System.Length(AText)) and (AText[LNext] <> #10) do
    Inc(LNext);
  Result := System.Copy(AText, LPos, LNext - LPos);
end;

function TEditorCommandBase.ToggleComment: Boolean;
var
  LOpen, LClose, LText, LNew, LLine, LNewLine, LBody: string;
  LUseLine: Boolean;
  LSelStart, LSelEnd, LCaret, LFirstRow, LLastRow, LRow: Integer;
  LRangeStart, LRangeEnd, LIndent, LCaretRow, LCaretOff, LNewCaret: Integer;
  LLineOffset, LOldLen: Integer;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  { 语言表：有行注释前缀优先行切换（SQL/Pascal/C-like…）；否则块注释
    （HTML/XML/markdown）。两者都无（diff/纯文本）→ 无操作。 }
  LUseLine := TuiCommentDelims(FLang, True, LOpen, LClose);
  if (not LUseLine) and
    (not TuiCommentDelims(FLang, False, LOpen, LClose)) then
    Exit;
  FEditor.SelectionSpan(LSelStart, LSelEnd);
  LCaret := FEditor.CaretByte;

  if LUseLine then
  begin
    if LSelEnd > LSelStart then
    begin
      LFirstRow := RowOfByte(LSelStart);
      LLastRow := RowOfByte(LSelEnd - 1);
    end
    else
    begin
      LFirstRow := RowOfByte(LCaret);
      LLastRow := LFirstRow;
    end;
    LRangeStart := LineStartByte(LFirstRow);
    LRangeEnd := LineBodyEnd(LLastRow);
    if LRangeEnd <= LRangeStart then
      Exit;                              { 全空区间：无可切内容 }
    LText := '';
    for LRow := LFirstRow to LLastRow do
    begin
      if LRow > LFirstRow then
        LText := LText + #10;
      LText := LText + FEditor.LineText(LRow);
    end;
    if not EditorCommentToggleLines(LText, LOpen, LNew) then
      Exit;
    { caret：保持原行列；前缀增删只发生在缩进位，按目标行长度差修正列。
      caret 落在缩进内（列 < 缩进）时不动，避免被推到前缀后面。 }
    LCaretRow := RowOfByte(LCaret);
    LCaretOff := LCaret - LineStartByte(LCaretRow);
    LLine := FEditor.LineText(LCaretRow);
    LIndent := 0;
    while (LIndent < System.Length(LLine)) and
      ((LLine[LIndent + 1] = ' ') or (LLine[LIndent + 1] = #9)) do
      Inc(LIndent);
    LNewLine := CommentToggleLineAt(LNew, LCaretRow - LFirstRow, LLineOffset);
    if LCaretOff >= LIndent then
      LCaretOff := LCaretOff + System.Length(LNewLine) - System.Length(LLine);
    if LCaretOff < 0 then
      LCaretOff := 0;
    if LCaretOff > System.Length(LNewLine) then
      LCaretOff := System.Length(LNewLine);
    LNewCaret := LRangeStart + LLineOffset + LCaretOff;
    if not EditRange(LRangeStart, LRangeEnd, LNew, LNewCaret) then
      Exit;
    if LSelEnd > LSelStart then
      SelectToByte(LRangeStart, LRangeStart + System.Length(LNew));
    Result := True;
    Exit;
  end;

  { 块注释：有选区包裹选区文本；无选区包裹当前行体（保留缩进）。 }
  if LSelEnd > LSelStart then
  begin
    LText := FEditor.TextSlice(LSelStart, LSelEnd - LSelStart);
    if not EditorCommentToggleBlock(LText, LOpen, LClose, LNew) then
      Exit;
    if not EditRange(LSelStart, LSelEnd, LNew,
      LSelStart + System.Length(LNew)) then
      Exit;
    SelectToByte(LSelStart, LSelStart + System.Length(LNew));
    Result := True;
    Exit;
  end;

  LRow := RowOfByte(LCaret);
  LRangeStart := LineStartByte(LRow);
  LRangeEnd := LineBodyEnd(LRow);
  LLine := FEditor.LineText(LRow);
  LIndent := 0;
  while (LIndent < System.Length(LLine)) and
    ((LLine[LIndent + 1] = ' ') or (LLine[LIndent + 1] = #9)) do
    Inc(LIndent);
  LBody := System.Copy(LLine, LIndent + 1, System.Length(LLine) - LIndent);
  if not EditorCommentToggleBlock(LBody, LOpen, LClose, LNew) then
    Exit;
  LOldLen := System.Length(LBody);
  LCaretOff := LCaret - (LRangeStart + LIndent);
  if LCaretOff < 0 then
    LCaretOff := 0;
  if LCaretOff > LOldLen then
    LCaretOff := LOldLen;
  LNewCaret := LRangeStart + LIndent + LCaretOff +
    (System.Length(LNew) - LOldLen);
  if LNewCaret < LRangeStart + LIndent then
    LNewCaret := LRangeStart + LIndent;
  if not EditRange(LRangeStart + LIndent, LRangeEnd, LNew, LNewCaret) then
    Exit;
  Result := True;
end;

function TEditorCommandBase.EditRange(AStart, AEnd: Integer; const ARepl: string;
  ACaret: Integer): Boolean;
var
  LSrc: string;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;     { E3-T6 只读：所有局部改写的总闸 }
    Exit;
  end;
  if (AStart < 0) or (AEnd < AStart) or (AEnd > Integer(FEditor.ByteLen)) then
    Exit;
  if (AStart = AEnd) and (ARepl = '') then
    Exit;                                { 空区间空替换：零内容变更 }
  if not SelectToByte(AStart, AEnd) then
    Exit;
  if ARepl = '' then
    FEditor.DeleteSelected
  else
    FEditor.PasteText(ARepl);            { 替换选区 = core 单撤销步 }
  if ACaret >= 0 then
    FEditor.MoveTo(ACaret);
  FCloseArmed := False;
  NoteEdited;                            { 升级面/前沿/变更标记单写点 }
  Result := True;
end;




function EditorCommandOf(const AEv: TKeyEvent): TEditorCommand;
var
  LCtrl, LAlt, LShift: Boolean;
begin
  Result := edcNone;
  LCtrl := kmCtrl in AEv.Modifiers;
  LAlt := kmAlt in AEv.Modifiers;
  LShift := kmShift in AEv.Modifiers;
  case AEv.Code of
    kcUp:
      if LAlt and (not LCtrl) then
      begin
        if LShift then
          Result := edcDuplicateLine
        else
          Result := edcMoveLineUp;
      end;
    kcDown:
      if LAlt and (not LCtrl) then
      begin
        if LShift then
          Result := edcDuplicateLine
        else
          Result := edcMoveLineDown;
      end;
    kcChar:
      if LCtrl and LShift and (not LAlt) then
      begin
        { kitty 别名（legacy 终端把 Ctrl+Shift+字母压成 Ctrl+字母，到不了这里） }
        if CtrlLetterIs(AEv.Ch, 'd') then
          Result := edcDuplicateLine
        else if CtrlLetterIs(AEv.Ch, 'k') then
          Result := edcDeleteLine
        else if CtrlLetterIs(AEv.Ch, 'j') then
          Result := edcJoinLine
        else if CtrlLetterIs(AEv.Ch, 'u') then
          Result := edcToggleCase;
      end
      else if LCtrl and (not LAlt) and (not LShift) then
      begin
        { 唯一 Ctrl 字母：core 未认领 K（未认领 Ctrl+字母在 core 只会因 <32 被拒） }
        if CtrlLetterIs(AEv.Ch, 'k') then
          Result := edcDeleteToLineEnd
        { T4.4 注释切换：Ctrl+/ 在多数终端发 0x1F → core 归一为 Ctrl+'_'；
          kitty 等能区分时发 Ctrl+'/'，两形同判。 }
        else if (AEv.Ch = Ord('/')) or (AEv.Ch = Ord('_')) then
          Result := edcToggleComment;
      end
      else if LAlt and (not LCtrl) then
      begin
        if CtrlLetterIs(AEv.Ch, 'k') then
          Result := edcDeleteLine
        else if CtrlLetterIs(AEv.Ch, 'j') then
          Result := edcJoinLine
        else if CtrlLetterIs(AEv.Ch, 'u') then
          Result := edcToggleCase;
      end;
  else
    begin end;
  end;
end;

function EditorToggleCaseText(const AText: string): string;
var
  LI, LLen, LOut, LTotal: Integer;
  LDec: TUTF8DecodeResult;
  LCp, LMap: LongWord;
  LBuf: array[0..3] of Byte;
  LN: Integer;
begin
  LLen := System.Length(AText);
  if LLen = 0 then
    Exit('');
  LTotal := 0;
  LI := 1;
  while LI <= LLen do
  begin
    LDec := UTF8Decode(PByte(@AText[LI]), SizeUInt(LLen - LI + 1));
    if LDec.ByteLen = 0 then
    begin
      Inc(LTotal);                       { 非法字节原样透传 1 字节 }
      Inc(LI);
      Continue;
    end;
    LMap := LDec.CodePoint;
    if CodepointToUpper(LMap) <> LMap then
      LMap := CodepointToUpper(LMap)
    else
      LMap := CodepointToLower(LMap);
    Inc(LTotal, UTF8RuneLen(LMap));
    Inc(LI, LDec.ByteLen);
  end;
  System.SetLength(Result, LTotal);
  LOut := 1;
  LI := 1;
  while LI <= LLen do
  begin
    LDec := UTF8Decode(PByte(@AText[LI]), SizeUInt(LLen - LI + 1));
    if LDec.ByteLen = 0 then
    begin
      Result[LOut] := AText[LI];
      Inc(LOut);
      Inc(LI);
      Continue;
    end;
    LCp := LDec.CodePoint;
    if CodepointToUpper(LCp) <> LCp then
      LCp := CodepointToUpper(LCp)
    else
      LCp := CodepointToLower(LCp);
    LN := Integer(UTF8Encode(LCp, @LBuf[0]));
    if LN > 0 then
      System.Move(LBuf[0], Result[LOut], LN);
    Inc(LOut, LN);
    Inc(LI, LDec.ByteLen);
  end;
end;

function IndentKindOfLang(ALang: TLangId): TEditorIndentKind;
begin
  case ALang of
    lgPascal: Result := eikPascal;
    lgPython, lgYaml: Result := eikColon;
    lgShell: Result := eikShell;
    lgJSON, lgToml: Result := eikBrace;
  else
    Result := eikNone;                   { diff/markdown/text：不增量 }
  end;
end;

function EditorPairTrigger(ACh: AnsiChar): Boolean;
begin
  Result := (ACh = '(') or (ACh = '[') or (ACh = '{') or
    (ACh = '''') or (ACh = '"');
end;




end.
