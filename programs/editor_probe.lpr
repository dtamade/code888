program editor_probe;

{ E-EDITOR E-T7 — headless shipped-code probe for PTY scenes.

  Drives the REAL shipped editor units on a REAL file (no mocks, no printf
  theater): open gate -> first-paint tokens -> doc upgrade tokens ->
  buffer edit + undo (core IInputEditor) -> dirty machine -> save temp copy
  -> re-read verify.
  Prints one computed summary line; PTY scenes assert on its real values.

  Usage: editor_probe <pas-file>
  Exit 0 + `probe=ok` iff every stage holds; else exit 1 with `probe=FAIL`. }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.fs,
  nextpas.core.os.env,
  nextpas.core.path,
  nextpas.core.text.conv,
  nextpas.core.text.lineindex,
  nextpas.core.text.utf8,
  nextpas.core.tui.widget.syntax,
  nextpas.core.tui.widget.input_editor,
  code888.tui.syntax,
  code888.tui.editor.doc,
  code888.tui.editor.highlight;

type
  { 行提供者：行文本存本类，按 TGetLineFunc 给高亮面逐行出指针（零拷贝） }
  TProbeLineSource = class
  private
    FLines: array of string;
  public
    constructor Create(const ALines: array of string);
    function LineCount: Integer;
    procedure GetLine(LineIndex: Integer; out P: PAnsiChar; out Len: Integer);
  end;

var
  LPath, LText, LNew, LBack: string;
  LVerdict: TFileOpenVerdict;
  LDoc: TFileDoc;
  LStarted: Boolean;
  LEd: IInputEditor;
  LH: TEditorHighlight;
  LLang: TLangId;
  LL0: TTuiTokenArray;
  LBuf: array[0..63] of TToken;
  LUpN, LPos, LLines, LDepth: Integer;
  LOutPath: string;
  LOk: Boolean;
  LLineArr: array of string;
  LStarts: TLineStarts;
  LSrc: TProbeLineSource;
  LI: Integer;
  LStart, LLen: SizeUInt;

constructor TProbeLineSource.Create(const ALines: array of string);
var
  I: Integer;
begin
  inherited Create;
  SetLength(FLines, System.Length(ALines));
  for I := 0 to System.Length(ALines) - 1 do
    FLines[I] := ALines[I];
end;

function TProbeLineSource.LineCount: Integer;
begin
  Result := System.Length(FLines);
end;

{ 取行指针（行文本由本类持有；越界给 nil/0） }
procedure TProbeLineSource.GetLine(LineIndex: Integer; out P: PAnsiChar;
  out Len: Integer);
begin
  P := nil;
  Len := 0;
  if (LineIndex < 0) or (LineIndex >= System.Length(FLines)) then
    Exit;
  Len := System.Length(FLines[LineIndex]);
  if Len > 0 then
    P := @FLines[LineIndex][1];
end;

function VerdictText(V: TFileOpenVerdict): string;
begin
  case V of
    fovOk: Result := 'ok';
    fovOverCap: Result := 'overcap';
    fovBinary: Result := 'binary';
    fovBadEncoding: Result := 'badenc';
  end;
end;

begin
  LOk := True;
  if ParamCount < 1 then
  begin
    WriteLn('probe=FAIL usage');
    Halt(1);
  end;
  LPath := ParamStr(1);
  LText := ReadFileText(LPath);
  LVerdict := FileOpenCheck(System.Length(LText), FileHasNul(LText),
    UTF8ValidString(LText));
  LLang := DetectLanguageByTool('read', LPath);

  { highlight: first paint + doc upgrade on line 0 (real per-line path:
    行表与行体走 core facade——caret 口径：行数 = 1 + #10 数，空文 1 行、
    末行尾 LF 开空尾行（'a'+#10 → 2 行）；行体不含 LF/CR 终止符） }
  LineIndexBuildEditor(LText, LStarts);
  SetLength(LLineArr, System.Length(LStarts));
  for LI := 0 to System.Length(LStarts) - 1 do
    if LineRangeOf(LText, LStarts, UInt32(LI) + 1, LStart, LLen) then
      LLineArr[LI] := System.Copy(LText, SizeInt(LStart) + 1, SizeInt(LLen));
  LLines := System.Length(LLineArr);   { lines= 与高亮行表同源（caret 口径） }

  LSrc := TProbeLineSource.Create(LLineArr);
  LH := TEditorHighlight.Create(LLang, @LSrc.GetLine, LSrc.LineCount);
  try
    if System.Length(LLineArr) > 0 then
    begin
      { 首屏行级 = code888.tui.syntax.TokenizeLine 单源（升级面已不持行文本） }
      LL0 := TokenizeLine(LLineArr[0], LLang);
      LH.UpgradeToLine(High(LLineArr));
    end;
    LUpN := LH.UpgradeTokens(0, @LBuf[0], 64);
  finally
    LH.Free;
    LSrc.Free;                         { 行指针归提供者所有：其晚于高亮面释放 }
  end;

  { buffer edit: replace first 'procedure' with 'function' on the live core
    IInputEditor（整文替换 = 单撤销步），Undo/Redo 往返自证 }
  LPos := System.Pos('procedure', LText);
  if LPos > 0 then
  begin
    LNew := System.Copy(LText, 1, LPos - 1) + 'function' +
      System.Copy(LText, LPos + 9, System.Length(LText));
    LEd := TInputEditor.New;
    LEd.ReplaceContent(LText, 0);
    LEd.ReplaceContent(LNew, 0);
    LEd.Undo;
    LDepth := 1;                     { 一步撤销即回编辑前文本 }
    if LEd.Content <> LText then
      LOk := False;
    LEd.Redo;
    if LEd.Content <> LNew then
      LOk := False;
  end
  else
    LOk := False;

  { dirty machine }
  LDoc := FileDocClean;
  LDoc := FileDirtyMark(LDoc);
  LDoc := FileSaveBegin(LDoc, LStarted);
  if not LStarted then
    LOk := False;

  { save temp copy + re-read verify (fixture itself untouched) }
  LOutPath := PathJoin2(GetTempDir, 'editor-probe-out.pas');
  WriteFileText(LOutPath, LNew);
  LBack := ReadFileText(LOutPath);
  if LBack <> LNew then
    LOk := False;
  LDoc := FileSaveFinished(LDoc, LBack = LNew);
  try
    DeleteFile(LOutPath);
  except
  end;

  if LOk and (LDoc.Dirty = fdsClean) then
    WriteLn('probe=ok open=' + VerdictText(LVerdict) +
      ' lines=' + IntToStr(LLines) +
      ' first_tokens=' + IntToStr(System.Length(LL0)) +
      ' upgrade_tokens=' + IntToStr(LUpN) +
      ' undo_depth=' + IntToStr(LDepth))
  else
  begin
    WriteLn('probe=FAIL');
    Halt(1);
  end;
end.
