unit code888.tui.editor.pair;

{**
 * editor.pair — E6-A 自动配对（括号/引号成对插入、空对退格、选区包裹）。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version,
  code888.tui.port,
  code888.tui.editor.document,
  code888.tui.editor.command,
  code888.tui.editor.mouse,
  nextpas.core.text.utf8,
  nextpas.core.tui.event,
  nextpas.core.tui.widget.input_editor;

type
  { E6-A 自动配对决策。 }
  TEditorPairKind = (epkNone, epkPair, epkWrap, epkSkip);
  TEditorPairPlan = record
    Kind: TEditorPairKind;
    Text: string;
    CaretDelta: Integer;
  end;

  TEditorPairBase = class(TEditorMouseBase)
  public
    function PasteAtCaret(const AText: string): Boolean;
    function AutoPairAtCaret(ACh: LongWord): Boolean;
    function BackspacePairAtCaret: Boolean;
  end;

{ 触发字符/决策/空对判据/行前缀字面量（纯函数单源）。 }
function EditorPairTrigger(ACh: AnsiChar): Boolean; inline;
function EditorAutoPairPlan(ACh: AnsiChar; const ASelected: string;
  AInLiteral: Boolean; ANext: AnsiChar): TEditorPairPlan;
function EditorBackspacePair(ALeft, ARight: AnsiChar): Boolean; inline;
function EditorLineInLiteral(const ALinePrefix: string): Boolean;

implementation

function EditorPairTrigger(ACh: AnsiChar): Boolean;
begin
  Result := (ACh = '(') or (ACh = '[') or (ACh = '{') or
    (ACh = '''') or (ACh = '"');
end;

function TEditorPairBase.PasteAtCaret(const AText: string): Boolean;
begin
  Result := False;
  if not FOpen then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;     { E3-T6 只读：粘贴拒写 }
    Exit;
  end;
  if AText = '' then
    Exit(True);                          { 空粘贴：接受且零副作用 }
  { 文件域帽（与打开同帽）：现值 + 粘贴值 > 帽即拒（不截断）。选区替换会略高估
    （替换本可缩身），拒绝侧保守——与 composer 帽「reject-don't-truncate」同锚。 }
  if FEditor.ByteLen + Int64(System.Length(AText)) >
    Int64(CODE888_TUI_FILE_MAX_BYTES) then
    Exit;
  FEditor.PasteText(AText);              { 替换选区 = core 单撤销步 }
  FCloseArmed := False;
  NoteEdited;
  Result := True;
end;

function TEditorPairBase.AutoPairAtCaret(ACh: LongWord): Boolean;
var
  LBase, LLen, LNext, LLineStart, LSelStart, LSelEnd: Integer;
  LPlan: TEditorPairPlan;
  LSel, LLinePrefix, LProbe: string;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;
    Exit;
  end;
  if (ACh > 127) or (not EditorPairTrigger(AnsiChar(ACh))) then
    Exit;
  LLen := Integer(FEditor.ByteLen);
  if HasSelection then
  begin
    FEditor.SelectionSpan(LSelStart, LSelEnd);
    LBase := LSelStart;
    LSel := FEditor.TextSlice(LSelStart, LSelEnd - LSelStart);
  end
  else
  begin
    LBase := FEditor.CaretByte;
    LSel := '';
  end;
  if LBase < LLen then
  begin
    LProbe := FEditor.TextSlice(LBase, 1);
    if LProbe <> '' then
      LNext := Byte(LProbe[1])
    else
      LNext := 0;
  end
  else
    LNext := 0;
  LLineStart := LineStartByte(RowOfByte(LBase));
  LLinePrefix := FEditor.TextSlice(LLineStart, LBase - LLineStart);
  LPlan := EditorAutoPairPlan(AnsiChar(ACh), LSel,
    EditorLineInLiteral(LLinePrefix), AnsiChar(LNext));
  case LPlan.Kind of
    epkNone:
      Exit;
    epkSkip:
      begin
        FEditor.MoveTo(FEditor.CaretByte + 1);  { 跳过已有闭符：零撤销步 }
        Result := True;
      end;
    epkPair, epkWrap:
      begin
        if not PasteAtCaret(LPlan.Text) then
          Exit;                          { 只读/帽拒绝：交回普通输入 }
        FEditor.MoveTo(LBase + LPlan.CaretDelta);
        Result := True;
      end;
  end;
end;

function TEditorPairBase.BackspacePairAtCaret: Boolean;
var
  LCaret: Integer;
  LProbe: string;
begin
  Result := False;
  if (not FOpen) or (FEditor = nil) then
    Exit;
  if FReadOnly then
  begin
    FNote := EditorReadOnlyEditNote;
    Exit;
  end;
  if HasSelection then
    Exit;                                { 有选区：交 core 删选区 }
  LCaret := FEditor.CaretByte;
  if (LCaret <= 0) or (LCaret >= Integer(FEditor.ByteLen)) then
    Exit;
  LProbe := FEditor.TextSlice(LCaret - 1, 2);
  if System.Length(LProbe) < 2 then
    Exit;
  if not EditorBackspacePair(LProbe[1], LProbe[2]) then
    Exit;
  Result := EditRange(LCaret - 1, LCaret + 1, '', LCaret - 1);
end;

function EditorAutoPairPlan(ACh: AnsiChar; const ASelected: string;
  AInLiteral: Boolean; ANext: AnsiChar): TEditorPairPlan;
var
  LClose: AnsiChar;
begin
  Result.Kind := epkNone;
  Result.Text := '';
  Result.CaretDelta := 0;
  case ACh of
    '(': LClose := ')';
    '[': LClose := ']';
    '{': LClose := '}';
    '''': LClose := '''';
    '"': LClose := '"';
  else
    Exit;
  end;
  { 已在字符串/注释内：只有紧邻同类闭符时跳过（关闭引号），否则按普通字符。 }
  if AInLiteral then
  begin
    if ANext = LClose then
    begin
      Result.Kind := epkSkip;
      Result.CaretDelta := 1;
    end;
    Exit;
  end;
  if ASelected <> '' then
  begin
    Result.Kind := epkWrap;
    Result.Text := ACh + ASelected + LClose;
    Result.CaretDelta := System.Length(Result.Text);
    Exit;
  end;
  if ANext = LClose then
  begin
    Result.Kind := epkSkip;
    Result.CaretDelta := 1;
    Exit;
  end;
  { Pascal `(*` 注释起手：不自动补 `)`，保持注释语法可输入。 }
  if (ACh = '(') and (ANext = '*') then
    Exit;
  Result.Kind := epkPair;
  Result.Text := ACh + LClose;
  Result.CaretDelta := 1;
end;

function EditorBackspacePair(ALeft, ARight: AnsiChar): Boolean;
begin
  Result := ((ALeft = '(') and (ARight = ')')) or
    ((ALeft = '[') and (ARight = ']')) or
    ((ALeft = '{') and (ARight = '}')) or
    ((ALeft = '''') and (ARight = '''')) or
    ((ALeft = '"') and (ARight = '"'));
end;

function EditorLineInLiteral(const ALinePrefix: string): Boolean;
var
  LI: Integer;
  LQuote: Boolean;
  LC: Char;
begin
  LQuote := False;
  LI := 1;
  while LI <= System.Length(ALinePrefix) do
  begin
    LC := ALinePrefix[LI];
    if LQuote then
    begin
      if LC = '''' then
      begin
        if (LI < System.Length(ALinePrefix)) and
          (ALinePrefix[LI + 1] = '''') then
          Inc(LI)                        { Pascal 串内 '' = 一个引号 }
        else
          LQuote := False;
      end;
    end
    else if LC = '''' then
      LQuote := True
    else if (LC = '/') and (LI < System.Length(ALinePrefix)) and
      (ALinePrefix[LI + 1] = '/') then
      Exit(True)
    else if LC = '{' then
      Exit(True)
    else if (LC = '(') and (LI < System.Length(ALinePrefix)) and
      (ALinePrefix[LI + 1] = '*') then
      Exit(True);
    Inc(LI);
  end;
  Result := LQuote;
end;

end.
