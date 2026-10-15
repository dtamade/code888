program editor_probe;

{ E-EDITOR E-T7 — headless shipped-code probe for PTY scenes.

  Drives the REAL shipped editor units on a REAL file (no mocks, no printf
  theater): open gate -> first-paint tokens -> doc upgrade tokens ->
  plan edit -> undo -> dirty machine -> save temp copy -> re-read verify.
  Prints one computed summary line; PTY scenes assert on its real values.

  Usage: editor_probe <pas-file>
  Exit 0 + `probe=ok` iff every stage holds; else exit 1 with `probe=FAIL`. }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.fs,
  nextpas.core.os.env,
  nextpas.core.path,
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  nextpas.core.tui.widget.syntax,
  code888.tui.syntax,
  code888.tui.editor.plan,
  code888.tui.editor.undo,
  code888.tui.editor.doc,
  code888.tui.editor.highlight;

var
  LPath, LText, LNew, LBack: string;
  LVerdict: TFileOpenVerdict;
  LDoc: TFileDoc;
  LStarted: Boolean;
  LPlan: TEditPlan;
  LDelta: TEditDelta;
  LOut: TEditPlanOutcome;
  LErr: TEditPlanError;
  LU: TUndoStack;
  LH: TEditorHighlight;
  LLang: TLangId;
  LL0: TTuiTokenArray;
  LBuf: array[0..63] of TToken;
  LUpN, LPos, LLines, LDepth: Integer;
  LOutPath: string;
  LOk: Boolean;
  LLineArr: array of string;
  LStart, LI: Integer;
  LOne: string;

function CountLines(const S: string): Integer;
var
  I: Integer;
begin
  Result := 1;
  for I := 1 to System.Length(S) do
    if S[I] = #10 then
      Inc(Result);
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
  LLines := CountLines(LText);
  LLang := DetectLanguageByTool('read', LPath);

  { highlight: first paint + doc upgrade on line 0 (real per-line path:
    file split on LF, trailing CR stripped; whole-file-as-one-line would
    bypass the line model the upgrade machine is built for) }
  SetLength(LLineArr, 0);
  LStart := 1;
  for LI := 1 to System.Length(LText) do
    if LText[LI] = #10 then
    begin
      LOne := System.Copy(LText, LStart, LI - LStart);
      if (System.Length(LOne) > 0) and (LOne[System.Length(LOne)] = #13) then
        System.Delete(LOne, System.Length(LOne), 1);
      SetLength(LLineArr, System.Length(LLineArr) + 1);
      LLineArr[High(LLineArr)] := LOne;
      LStart := LI + 1;
    end;
  if LStart <= System.Length(LText) then
  begin
    LOne := System.Copy(LText, LStart, System.Length(LText) - LStart + 1);
    if (System.Length(LOne) > 0) and (LOne[System.Length(LOne)] = #13) then
      System.Delete(LOne, System.Length(LOne), 1);
    SetLength(LLineArr, System.Length(LLineArr) + 1);
    LLineArr[High(LLineArr)] := LOne;
  end;
  LH := TEditorHighlight.Create(LLang);
  try
    LH.SetLines(LLineArr);
    LL0 := LH.FirstPaintTokens(0);
    if System.Length(LLineArr) > 0 then
      LH.UpgradeToLine(High(LLineArr));
    LUpN := LH.UpgradeTokens(0, @LBuf[0], 64);
  finally
    LH.Free;
  end;

  { plan edit: replace first 'procedure' with 'function' }
  LPos := System.Pos('procedure', LText);
  if LPos > 0 then
  begin
    LPlan := EditPlanForReplace(LPos - 1, 9, 'procedure', 'function', -1, 11, 1);
    if not EditPlanApply(LPlan, LText, 11, 1, 0, LNew, LDelta, LOut, LErr) then
      LOk := False;
  end
  else
    LOk := False;

  { undo + dirty machine }
  UndoInit(LU);
  UndoPush(LU, LNew, 0, emkReplace, False, False);
  LDepth := UndoDepth(LU);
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
