program test_editor_buffers_page;

{ T5.3 page-level multi-buffer gate: 10 live buffers, no cross-buffer edits,
  per-buffer cursor/scroll/fold/dirty/undo, tab strip + keys, clean/dirty
  close, LRU cap, latency, and session restore with path/content identity. }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.fs,
  nextpas.core.test,
  nextpas.core.time,
  nextpas.core.text.conv,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.event,
  nextpas.core.tui.style,
  code888.version,
  code888.tui.port,
  code888.tui.app,
  code888.tui.theme,
  code888.tui.layout,
  code888.tui.syntax,
  code888.tui.editor,
  code888.tui.editor.document,
  code888.tui.editor.doc,
  code888.tui.editor.buffers,
  code888.tui.session.editor,
  code888.tui.session,
  tuitest.rowasstring;

type
  TFakeReader = class
  private
    FPaths: array of string;
    FTexts: array of string;
    FMissing: array of string;
  public
    procedure Clear;
    procedure Add(const APath, AText: string);
    procedure MarkMissing(const APath: string);
    function Read(const APath: string; out AText: string;
      out AStatus: TuiFileReadStatus; out AByteLen: Int64;
      out AHasNul, AValidUtf8: Boolean; out ANote: string): Boolean;
  end;

var
  T: TTestSuite;

procedure TFakeReader.Clear;
begin
  SetLength(FPaths, 0);
  SetLength(FTexts, 0);
  SetLength(FMissing, 0);
end;

procedure TFakeReader.Add(const APath, AText: string);
var
  LN: Integer;
begin
  LN := System.Length(FPaths);
  SetLength(FPaths, LN + 1);
  SetLength(FTexts, LN + 1);
  FPaths[LN] := APath;
  FTexts[LN] := AText;
end;

procedure TFakeReader.MarkMissing(const APath: string);
var
  LN: Integer;
begin
  LN := System.Length(FMissing);
  SetLength(FMissing, LN + 1);
  FMissing[LN] := APath;
end;

function TFakeReader.Read(const APath: string; out AText: string;
  out AStatus: TuiFileReadStatus; out AByteLen: Int64;
  out AHasNul, AValidUtf8: Boolean; out ANote: string): Boolean;
var
  LI: Integer;
begin
  AText := '';
  AByteLen := 0;
  AHasNul := False;
  AValidUtf8 := True;
  ANote := '';
  AStatus := tfrNotFound;
  for LI := 0 to System.High(FMissing) do
    if FMissing[LI] = APath then
      Exit(True);
  for LI := 0 to System.High(FPaths) do
    if FPaths[LI] = APath then
    begin
      AText := FTexts[LI];
      AByteLen := System.Length(AText);
      AStatus := tfrOk;
      Exit(True);
    end;
  Result := True;
end;

function OpenText(ACtl: TEditorPageCtl; const APath, AText: string;
  out AFail: string): Boolean;
var
  LStatus: TuiFileReadStatus;
begin
  LStatus := tfrOk;
  AFail := '';
  Result := ACtl.Open(APath, AText, LStatus, System.Length(AText), False, True,
    '', AFail);
end;

function FixtureText(AIndex: Integer): string;
begin
  Result :=
    'unit u' + IntToStr(AIndex) + ';'#10 +
    'if a' + IntToStr(AIndex) + ':'#10 +
    '    x' + IntToStr(AIndex) + ' := ' + IntToStr(AIndex) + ';'#10 +
    '    y' + IntToStr(AIndex) + ' := ' + IntToStr(AIndex) + ';'#10 +
    'z' + IntToStr(AIndex) + ';';
end;

{ 证据用：当前进程 VmRSS（KB）；解析失败返回 0。 }
function RssKb: Int64;
var
  LText: string;
  LP, LE, LCode: Integer;
  LVal: Int64;
begin
  Result := 0;
  try
    LText := ReadFileText('/proc/self/status');
  except
    Exit;
  end;
  LP := System.Pos('VmRSS:', LText);
  if LP = 0 then
    Exit;
  Inc(LP, 6);
  while (LP <= System.Length(LText)) and (LText[LP] in [' ', #9]) do
    Inc(LP);
  LE := LP;
  while (LE <= System.Length(LText)) and (LText[LE] >= '0') and
    (LText[LE] <= '9') do
    Inc(LE);
  if LE <= LP then
    Exit;
  Val(System.Copy(LText, LP, LE - LP), LVal, LCode);
  if LCode = 0 then
    Result := LVal;
end;

procedure TestTenBuffersState;
const
  N = 10;
var
  Ctl: TEditorPageCtl;
  Th: TSessionTheme;
  LI, LIndex, LStart, LEnd, LTotal, LMax, LCount: Integer;
  LPath, LText, LFail: string;
  LContents, LPaths: array[0..N - 1] of string;
  LCarets, LTopRows: array[0..N - 1] of Integer;
  LVers: array[0..N - 1] of Int64;
  LSamples: array[0..99] of Int64;
  LSwap: Int64;
  LBegin: UInt64;
  LElapsed: Int64;

  procedure SortSamples;
  var
    I, J: Integer;
    Tmp: Int64;
  begin
    for I := 1 to High(LSamples) do
    begin
      Tmp := LSamples[I];
      J := I - 1;
      while (J >= 0) and (LSamples[J] > Tmp) do
      begin
        LSamples[J + 1] := LSamples[J];
        Dec(J);
      end;
      LSamples[J + 1] := Tmp;
    end;
  end;

begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  try
    WriteLn('rss_before_open_kb=', RssKb);
    for LI := 0 to N - 1 do
    begin
      LPath := '/tmp/t53-' + IntToStr(LI) + '.pas';
      LText := FixtureText(LI);
      CheckTrue(OpenText(Ctl, LPath, LText, LFail), 'open ' + IntToStr(LI));
      Ctl.Ed.SetWrap(False);
      Ctl.Ed.Editor.MoveTo(3 + LI);
      Ctl.Ed.ScrollPage(1, 2);
      CheckTrue(Ctl.Ed.Fold.CloseAt(1), 'fold ' + IntToStr(LI));
      Ctl.Ed.ClampTop(2);
      Ctl.Ed.KeyOp(KeyCharEvent(Ord('X'), []).Key);
      LContents[LI] := Ctl.Ed.EditorContent;
      LPaths[LI] := LPath;
      LCarets[LI] := Ctl.Ed.Editor.CaretByte;
      LTopRows[LI] := Ctl.Ed.TopRow;
      LVers[LI] := Ctl.BufferDocVersionAt(LI);
      CheckEqual(Int64(1), LVers[LI], 'per-buffer doc version');
      CheckEqual(Int64(LI), Int64(Ctl.FindBuffer(LPath)), 'find buffer');
      CheckEqual(LPaths[LI], Ctl.BufferPathAt(LI), 'buffer path');
      CheckEqual(LContents[LI], Ctl.BufferContentAt(LI), 'buffer content');
      CheckFalse(Ctl.BufferReadOnlyAt(LI), 'writable buffer');
      CheckEqual(Int64(LI + 1), Int64(Ctl.BufferCount), 'buffer count');
    end;
    CheckEqual(Int64(N), Int64(Ctl.BufferCount), 'ten buffers');
    CheckEqual(Int64(N - 1), Int64(Ctl.ActiveBufferIndex), 'last active');
    WriteLn('rss_10_buffers_kb=', RssKb);
    { Switch loop; content/state must survive and never leak. }
    for LI := 0 to N - 1 do
    begin
      CheckTrue(Ctl.SwitchBuffer(LI), 'switch ' + IntToStr(LI));
      CheckEqual(LPaths[LI], Ctl.Ed.PathText, 'active path');
      CheckEqual(LContents[LI], Ctl.Ed.EditorContent, 'content survives');
      CheckEqual(Int64(LCarets[LI]), Int64(Ctl.Ed.Editor.CaretByte),
        'caret survives');
      CheckEqual(LVers[LI], Ctl.DocVersion, 'doc version survives switch');
      CheckEqual(Int64(LTopRows[LI]), Int64(Ctl.Ed.TopRow), 'scroll survives');
      CheckTrue(Ctl.Ed.Fold.HeaderMark(1) = fmCollapsed, 'fold survives');
      CheckTrue(Ctl.Ed.DirtyFlag <> fdsClean, 'dirty survives');
      if LI <> 0 then
        CheckTrue(Pos('X', Ctl.Ed.EditorContent) > 0, 'own edit only');
    end;
    { Undo in buffer 3 restores its pre-edit content only. }
    CheckTrue(Ctl.SwitchBuffer(3), 'switch undo buffer');
    Ctl.Ed.Editor.Undo;
    CheckEqual(FixtureText(3), Ctl.Ed.EditorContent, 'undo per buffer');
    CheckTrue(Ctl.SwitchBuffer(4), 'other buffer untouched');
    CheckEqual(LContents[4], Ctl.Ed.EditorContent, 'other content intact');
    { 100 switches p95 <= 16ms (repo ms timer). }
    LBegin := GetTickCount64;
    LStart := 0;
    LEnd := 0;
    LTotal := 0;
    for LI := 0 to 99 do
    begin
      LSwap := Int64(GetTickCount64);
      Ctl.SwitchNextBuffer;
      LSamples[LI] := Int64(GetTickCount64) - LSwap;
      Inc(LTotal, Integer(LSamples[LI]));
    end;
    LElapsed := Int64(GetTickCount64) - Int64(LBegin);
    SortSamples;
    LMax := Integer(LSamples[94]);
    WriteLn('switch100_p95_ms=', LMax, ' total_ms=', LElapsed);
    CheckTrue(LMax <= 16, 'p95 switch latency (ms=' + IntToStr(LMax) + ')');
    CheckTrue(LElapsed >= 0, 'switch loop ran (total ms=' +
      IntToStr(LElapsed) + ')');
  finally
    Ctl.Free;
  end;
end;

procedure TestTabsAndClose;
var
  Th: TSessionTheme;
  Ctl: TEditorPageCtl;
  LB: TBuffer;
  L: TTuiLayout;
  LFail, LHead: string;
  LEffects: array[0..7] of TTuiEffect;
  LHandled: Boolean;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, 90, 12), TCell(CELL_EMPTY));
  L := Default(TTuiLayout);
  L.Side := TRect.Make(0, 0, 90, 12);
  try
    CheckTrue(OpenText(Ctl, '/tmp/t53-a.txt', 'aaa'#10'bbb', LFail),
      'open a');
    CheckTrue(OpenText(Ctl, '/tmp/t53-b.txt', 'ccc'#10'ddd', LFail),
      'open b');
    CheckEqual(Int64(2), Int64(Ctl.BufferCount), 'two buffers');
    CheckEqual('/tmp/t53-b.txt', Ctl.Ed.PathText, 'b active');
    Ctl.Render(LB, L);
    LHead := LB.RowAsString(0);
    CheckTrue(Pos('t53-a.txt', LHead) > 0, 'tab a label');
    CheckTrue(Pos('t53-b.txt', LHead) > 0, 'tab b label');
    CheckTrue(Pos('[t53-b.txt]', LHead) > 0, 'active tab marked');
    Ctl.Ed.KeyOp(KeyCharEvent(Ord('Z'), []).Key);
    Ctl.Render(LB, L);
    CheckTrue(Pos('t53-b.txt ●', LB.RowAsString(0)) > 0, 'dirty indicator');
    { Ctrl+Tab cycles; Ctrl+Shift+Tab back. }
    Ctl.KeyOp(KeyCodeEvent(kcTab, [kmCtrl]).Key, LEffects, LHandled);
    CheckEqual('/tmp/t53-a.txt', Ctl.Ed.PathText, 'ctrl+tab next');
    Ctl.KeyOp(KeyCodeEvent(kcTab, [kmCtrl, kmShift]).Key, LEffects, LHandled);
    CheckEqual('/tmp/t53-b.txt', Ctl.Ed.PathText, 'ctrl+shift+tab prev');
    { Dirty close arms then confirms. }
    Ctl.KeyOp(KeyCharEvent(Ord('W'), [kmCtrl, kmShift]).Key, LEffects, LHandled);
    CheckEqual(Int64(2), Int64(Ctl.BufferCount), 'dirty close armed keeps tab');
    CheckTrue(Pos('未保存', Ctl.Ed.NoteText) > 0, 'dirty close note');
    Ctl.KeyOp(KeyCharEvent(Ord('W'), [kmCtrl, kmShift]).Key, LEffects, LHandled);
    CheckEqual(Int64(1), Int64(Ctl.BufferCount), 'dirty close confirmed');
    CheckEqual('/tmp/t53-a.txt', Ctl.Ed.PathText, 'fallback tab active');
    { Clean close removes the last tab and closes the page. }
    Ctl.KeyOp(KeyCharEvent(Ord('W'), [kmCtrl, kmShift]).Key, LEffects, LHandled);
    CheckEqual(Int64(0), Int64(Ctl.BufferCount), 'clean close removes tab');
    CheckFalse(Ctl.Active, 'last tab closes page');
  finally
    LB.Free;
    Ctl.Free;
  end;
end;

procedure TestLRUCap;
var
  Th: TSessionTheme;
  Ctl: TEditorPageCtl;
  LI: Integer;
  LFail, LPath: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Ctl := TEditorPageCtl.Create(Th);
  try
    for LI := 0 to kEditorBufferCap - 1 do
    begin
      LPath := '/tmp/t53-lru-' + IntToStr(LI) + '.txt';
      CheckTrue(OpenText(Ctl, LPath, 'line ' + IntToStr(LI), LFail),
        'lru open ' + IntToStr(LI));
    end;
    CheckEqual(Int64(kEditorBufferCap), Int64(Ctl.BufferCount), 'cap filled');
    CheckTrue(OpenText(Ctl, '/tmp/t53-lru-new.txt', 'new', LFail),
      'cap+1 opens');
    CheckEqual(Int64(kEditorBufferCap), Int64(Ctl.BufferCount), 'cap stays');
    CheckEqual('/tmp/t53-lru-new.txt', Ctl.Ed.PathText, 'newest active');
    CheckTrue(Pos('/tmp/t53-lru-0.txt', Ctl.NavStateJson) = 0,
      'LRU clean evicted');
    { Make all dirty; next open must be refused with note. }
    for LI := 0 to Ctl.BufferCount - 1 do
    begin
      Ctl.SwitchBuffer(LI);
      Ctl.Ed.KeyOp(KeyCharEvent(Ord('D'), []).Key);
    end;
    CheckFalse(OpenText(Ctl, '/tmp/t53-lru-full.txt', 'full', LFail),
      'all dirty refuses');
    CheckEqual(Int64(kEditorBufferCap), Int64(Ctl.BufferCount),
      'dirty count unchanged');
    CheckTrue(Pos('上限', LFail) > 0, 'refusal note');
  finally
    Ctl.Free;
  end;
end;

procedure TestRestore;
var
  Th: TSessionTheme;
  Ctl, Ctl2, Ctl3: TEditorPageCtl;
  Reader, Reader2: TFakeReader;
  LJson, LFail: string;
  LText1, LText2: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Reader := TFakeReader.Create;
  Reader2 := TFakeReader.Create;
  LText1 := 'if a:'#10'    x'#10'    y'#10'z'#10'five'#10'six'#10'seven';
  LText2 := 'plain'#10'second'#10'third';
  Reader.Add('/tmp/t53-r1.txt', LText1);
  Reader.Add('/tmp/t53-r2.txt', LText2);
  Ctl := TEditorPageCtl.Create(Th);
  try
    CheckTrue(OpenText(Ctl, '/tmp/t53-r1.txt', LText1, LFail), 'restore open 1');
    Ctl.Ed.SetWrap(False);
    Ctl.Ed.Editor.MoveTo(3);
    Ctl.Ed.Fold.CloseAt(0);
    Ctl.Ed.ScrollPage(1, 2);
    Ctl.Ed.ClampTop(2);
    CheckTrue(OpenText(Ctl, '/tmp/t53-r2.txt', LText2, LFail), 'restore open 2');
    Ctl.Ed.Editor.MoveTo(7);
    LJson := Ctl.NavStateJson;
    CheckTrue(Pos('"buffers"', LJson) > 0, 'nav json has buffers');
    Ctl2 := TEditorPageCtl.Create(Th);
    try
      Ctl2.SetBufferReadHook(@Reader.Read);
      Ctl2.NavStateRestore(LJson);
      CheckEqual(Int64(2), Int64(Ctl2.BufferCount), 'restored count');
      CheckEqual('/tmp/t53-r2.txt', Ctl2.Ed.PathText, 'restored active');
      CheckEqual(Int64(7), Int64(Ctl2.Ed.Editor.CaretByte), 'restored caret');
      CheckTrue(Ctl2.SwitchBuffer(0), 'switch restored 0');
      CheckEqual(Int64(3), Int64(Ctl2.Ed.Editor.CaretByte), 'restored caret 0');
      CheckEqual(Int64(3), Int64(Ctl2.Ed.TopRow), 'restored top 0');
      CheckTrue(Ctl2.Ed.Fold.HeaderMark(0) = fmCollapsed, 'restored fold 0');
    finally
      Ctl2.Free;
    end;
    { Missing file drops with note. }
    Reader.MarkMissing('/tmp/t53-r2.txt');
    Ctl3 := TEditorPageCtl.Create(Th);
    try
      Ctl3.SetBufferReadHook(@Reader.Read);
      Ctl3.NavStateRestore(LJson);
      CheckEqual(Int64(1), Int64(Ctl3.BufferCount), 'missing dropped');
      CheckTrue(Pos('缺失', Ctl3.Ed.NoteText) > 0, 'missing note');
    finally
      Ctl3.Free;
    end;
    { Changed content opens with safe defaults + note. }
    Reader2.Add('/tmp/t53-r1.txt', 'changed'#10'content');
    Reader2.Add('/tmp/t53-r2.txt', LText2);
    Ctl3 := TEditorPageCtl.Create(Th);
    try
      Ctl3.SetBufferReadHook(@Reader2.Read);
      Ctl3.NavStateRestore(LJson);
      CheckEqual(Int64(2), Int64(Ctl3.BufferCount), 'changed still opens');
      CheckTrue(Pos('内容已变', Ctl3.Ed.NoteText) > 0, 'changed note');
      CheckTrue(Ctl3.SwitchBuffer(0), 'switch changed');
      CheckEqual(Int64(0), Int64(Ctl3.Ed.Editor.CaretByte), 'safe caret');
      CheckEqual(Int64(0), Int64(Ctl3.Ed.TopRow), 'safe top');
    finally
      Ctl3.Free;
    end;
  finally
    Ctl.Free;
    Reader.Free;
    Reader2.Free;
  end;
end;

procedure TestSessionRestoreRoundTrip;
var
  S1, S2: TuiSession;
  R1, R2: TFakeReader;
  LJson: string;
begin
  S1 := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  R1 := TFakeReader.Create;
  try
    R1.Add('/tmp/t53-sess-a.pas', 'aaa'#10'bbb');
    R1.Add('/tmp/t53-sess-b.pas', 'ccc'#10'ddd');
    S1.EditorSetBufferReadHook(@R1.Read);
    CheckTrue(S1.EditorOpen('/tmp/t53-sess-a.pas', 'aaa'#10'bbb',
      tfrOk, 7, False, True, ''), 'session open a');
    CheckTrue(S1.EditorOpen('/tmp/t53-sess-b.pas', 'ccc'#10'ddd',
      tfrOk, 7, False, True, ''), 'session open b');
    CheckEqual('/tmp/t53-sess-b.pas', S1.EditorPathText, 'session b active');
    LJson := S1.EditorNavJson;
    CheckTrue(Pos('"buffers"', LJson) > 0, 'session nav buffers');
    CheckTrue(Pos('t53-sess-a.pas', LJson) > 0, 'session nav a path');
    CheckTrue(Pos('t53-sess-b.pas', LJson) > 0, 'session nav b path');
  finally
    R1.Free;
    S1.Free;
  end;
  S2 := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  R2 := TFakeReader.Create;
  try
    R2.Add('/tmp/t53-sess-a.pas', 'aaa'#10'bbb');
    R2.Add('/tmp/t53-sess-b.pas', 'ccc'#10'ddd');
    S2.EditorSetBufferReadHook(@R2.Read);
    S2.RestoreEditorNav(LJson);
    CheckTrue(S2.EditorActive, 'session restore page active');
    CheckEqual('/tmp/t53-sess-b.pas', S2.EditorPathText,
      'session restore active');
    CheckEqual('ccc'#10'ddd', S2.EditorContentText, 'session restore content');
    CheckTrue(Pos('t53-sess-a.pas', S2.EditorNavJson) > 0,
      'session restore list');
  finally
    R2.Free;
    S2.Free;
  end;
end;

begin
  T := TTestSuite.Create('tui editor buffers page (T5.3)');
  T.Test('ten buffers state', @TestTenBuffersState);
  T.Test('tabs and close', @TestTabsAndClose);
  T.Test('LRU cap', @TestLRUCap);
  T.Test('restore', @TestRestore);
  T.Test('session restore round trip', @TestSessionRestoreRoundTrip);
  if not T.Run then
    Halt(1);
end.
