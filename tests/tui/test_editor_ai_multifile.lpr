program test_editor_ai_multifile;

{ T7.1 — 多文件补丁端到端（真实 TuiSession + 真实 TuiAppLoop 开审阅/按键路）。
  覆盖：两个已打开文件 → 多文件审阅 → y 应用 → 两文件各自内容/版本更新、
  各自单撤销步；审阅期间版本变化 → rebase 拒绝且零文件改动；会话切换 →
  stale 拒绝。失败 Halt(1)。 }

{$mode objfpc}{$H+}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.test,
  code888.protocol.types,
  nextpas.core.tui.event,
  code888.session.core,
  code888.tui.theme,
  code888.tui.editor,
  code888.tui.session,
  code888.tui.loop,
  code888.tui.port,
  code888.tui.editor.ai.patch,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.base,
  nextpas.core.tui.color,
  tuitest.fakeport;

const
  kBaseA = 'aaa'#10;
  kBaseB = 'ccc'#10;
  kAgent =
    '多文件改动：'#10#10'```diff'#10 +
    '--- a//tmp/t71-a.pas'#10'+++ b//tmp/t71-a.pas'#10 +
    '@@ -1,1 +1,1 @@'#10'-aaa'#10'+AAA'#10 +
    '--- a//tmp/t71-b.pas'#10'+++ b//tmp/t71-b.pas'#10 +
    '@@ -1,1 +1,1 @@'#10'-ccc'#10'+CCC'#10 +
    '```'#10;

type
  TLoopProbe = class(TuiAppLoop)
  public
    procedure FireEvent(const AEv: TEvent);
  end;

procedure TLoopProbe.FireEvent(const AEv: TEvent);
begin
  inherited HandleEvent(AEv);
end;

procedure MakeSnapshot(out ASnap: TSessionSnapshot; const AId, AText: string);
begin
  ASnap := Default(TSessionSnapshot);
  ASnap.Id := AId;
  System.SetLength(ASnap.Messages, 1);
  ASnap.Messages[0].Role := mrAssistant;
  System.SetLength(ASnap.Messages[0].Parts, 1);
  ASnap.Messages[0].Parts[0].Kind := pkText;
  ASnap.Messages[0].Parts[0].Text := AText;
end;

procedure OpenTwoFiles(Sess: TuiSession);
begin
  CheckTrue(Sess.EditorOpen('/tmp/t71-a.pas', kBaseA, tfrOk,
    System.Length(kBaseA), False, True, ''), 'open a');
  CheckTrue(Sess.EditorOpen('/tmp/t71-b.pas', kBaseB, tfrOk,
    System.Length(kBaseB), False, True, ''), 'open b');
  CheckEqual('/tmp/t71-b.pas', Sess.EditorPathText, 'b active');
end;

procedure TestMultiFileApplyThroughLoop;
var
  Sess: TuiSession;
  Lp: TLoopProbe;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  LHint: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Lp := TLoopProbe.CreateWithPorts(Sess, nil, nil, nil, nil, nil, Th);
  try
    OpenTwoFiles(Sess);
    MakeSnapshot(Snap, 'sess-t71', kAgent);
    Sess.SetSnapshot(Snap);
    Lp.EditorAiPatchOpenForTest;
    LHint := Sess.CopyHint;
    CheckTrue(Pos('2 文件', LHint) > 0, 'review hint names files: ' + LHint);
    CheckTrue(Pos('2 hunk', LHint) > 0, 'review hint names hunks: ' + LHint);

    { 真实键路：review open 时 y 被 loop 拦截并走多文件应用。 }
    Lp.FireEvent(KeyCharEvent(Ord('y'), []));
    LHint := Sess.CopyHint;
    CheckTrue(Pos('已应用 2 文件 / 2 hunk', LHint) > 0,
      'apply hint: ' + LHint);
    CheckEqual('/tmp/t71-b.pas', Sess.EditorPathText,
      'original active buffer restored');

    CheckTrue(Sess.EditorSwitchBuffer(0), 'switch a');
    CheckEqual('AAA'#10, Sess.EditorContentText(), 'a applied');
    CheckEqual(Int64(1), Sess.EditorBufferDocVersionAt(0), 'a version bumped');
    Sess.EditorFile.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key);
    CheckEqual(kBaseA, Sess.EditorContentText(), 'a undo single step');
    CheckTrue(Sess.EditorSwitchBuffer(1), 'switch b');
    CheckEqual('CCC'#10, Sess.EditorContentText(), 'b applied');
    CheckEqual(Int64(1), Sess.EditorBufferDocVersionAt(1), 'b version bumped');
    Sess.EditorFile.KeyOp(KeyCharEvent(Ord('z'), [kmCtrl]).Key);
    CheckEqual(kBaseB, Sess.EditorContentText(), 'b undo single step');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

procedure TestVersionDriftRefusesWholeSet;
var
  Sess: TuiSession;
  Lp: TLoopProbe;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  LHint: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Lp := TLoopProbe.CreateWithPorts(Sess, nil, nil, nil, nil, nil, Th);
  try
    OpenTwoFiles(Sess);
    MakeSnapshot(Snap, 'sess-t71', kAgent);
    Sess.SetSnapshot(Snap);
    Lp.EditorAiPatchOpenForTest;
    { 审阅期间在 B 上真实编辑一次（版本 0→1），再按 y。 }
    Sess.EditorFile.KeyOp(KeyCharEvent(Ord('X'), []).Key);
    Lp.FireEvent(KeyCharEvent(Ord('y'), []));
    LHint := Sess.CopyHint;
    CheckTrue(Pos('补丁未应用', LHint) > 0, 'refused hint: ' + LHint);
    CheckTrue(Pos('rebase', LHint) > 0, 'rebase hint: ' + LHint);
    CheckTrue(Sess.EditorSwitchBuffer(0), 'switch a');
    CheckEqual(kBaseA, Sess.EditorContentText(), 'a untouched on stale set');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

procedure TestSessionSwitchRefuses;
var
  Sess: TuiSession;
  Lp: TLoopProbe;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  LHint: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Lp := TLoopProbe.CreateWithPorts(Sess, nil, nil, nil, nil, nil, Th);
  try
    OpenTwoFiles(Sess);
    MakeSnapshot(Snap, 'sess-a', kAgent);
    Sess.SetSnapshot(Snap);
    Lp.EditorAiPatchOpenForTest;
    MakeSnapshot(Snap, 'sess-b', kAgent);
    Sess.SetSnapshot(Snap);
    Lp.FireEvent(KeyCharEvent(Ord('y'), []));
    LHint := Sess.CopyHint;
    CheckTrue(Pos('会话已切换', LHint) > 0, 'session stale hint: ' + LHint);
    CheckTrue(Sess.EditorSwitchBuffer(0), 'switch a');
    CheckEqual(kBaseA, Sess.EditorContentText(), 'a untouched on session change');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

procedure TestUnopenedTargetOpensAndApplies;
var
  Sess: TuiSession;
  Lp: TLoopProbe;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  Fake: TFakeRuntimePort;
  WorkIf: IWorkspacePort;
  LHint: string;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Fake := TFakeRuntimePort.Create;
  Fake.FakeReadText := kBaseB;
  Fake.FakeReadStatus := tfrOk;
  Fake.FakeReadValidUtf8 := True;
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work QI');
  Lp := TLoopProbe.CreateWithPorts(Sess, nil, nil, nil, WorkIf, nil, Th);
  try
    { 只打开 A；B 走工作区窄口读盘 → 审阅 → 应用时自动开 B 缓冲。 }
    CheckTrue(Sess.EditorOpen('/tmp/t71-a.pas', kBaseA, tfrOk,
      System.Length(kBaseA), False, True, ''), 'open a only');
    MakeSnapshot(Snap, 'sess-t71', kAgent);
    Sess.SetSnapshot(Snap);
    Lp.EditorAiPatchOpenForTest;
    LHint := Sess.CopyHint;
    CheckTrue(Pos('2 文件', LHint) > 0, 'disk target counted: ' + LHint);
    Lp.FireEvent(KeyCharEvent(Ord('y'), []));
    CheckTrue(Pos('已应用 2 文件', Sess.CopyHint) > 0,
      'both files applied: ' + Sess.CopyHint);
    CheckTrue(Sess.EditorFindBuffer('/tmp/t71-b.pas') >= 0,
      'unopened target opened as buffer');
    CheckTrue(Sess.EditorSwitchBuffer(Sess.EditorFindBuffer('/tmp/t71-b.pas')),
      'switch b');
    CheckEqual('CCC'#10, Sess.EditorContentText(), 'b applied from disk baseline');
  finally
    Lp.Free;
    WorkIf := nil;
    Fake := nil;
    Sess.Free;
  end;
end;

procedure TestSingleFileThroughSetPath;
const
  kSingle =
    '单文件：'#10'```diff'#10 +
    '--- a//tmp/t71-a.pas'#10'+++ b//tmp/t71-a.pas'#10 +
    '@@ -1,1 +1,1 @@'#10'-aaa'#10'+AAA'#10 +
    '```'#10;
var
  Sess: TuiSession;
  Lp: TLoopProbe;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Lp := TLoopProbe.CreateWithPorts(Sess, nil, nil, nil, nil, nil, Th);
  try
    CheckTrue(Sess.EditorOpen('/tmp/t71-a.pas', kBaseA, tfrOk,
      System.Length(kBaseA), False, True, ''), 'open a');
    MakeSnapshot(Snap, 'sess-t71', kSingle);
    Sess.SetSnapshot(Snap);
    Lp.EditorAiPatchOpenForTest;
    CheckTrue(Pos('1 文件', Sess.CopyHint) > 0,
      'single-file set hint: ' + Sess.CopyHint);
    Lp.FireEvent(KeyCharEvent(Ord('y'), []));
    CheckTrue(Pos('已应用 1 文件 / 1 hunk', Sess.CopyHint) > 0,
      'single apply hint: ' + Sess.CopyHint);
    CheckEqual('AAA'#10, Sess.EditorContentText(), 'single file applied');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

procedure TestSemanticStyleInPanel;
var
  Sess: TuiSession;
  Lp: TLoopProbe;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  B: TBuffer;
  LY, LX, LPos: Integer;
  LRow: string;
  LFound: Boolean;
begin
  Th := TuiThemeBuild(ttGrokNight);
  Sess := TuiSession.Create(Th);
  Lp := TLoopProbe.CreateWithPorts(Sess, nil, nil, nil, nil, nil, Th);
  try
    OpenTwoFiles(Sess);
    MakeSnapshot(Snap, 'sess-t71', kAgent);
    Sess.SetSnapshot(Snap);
    Lp.EditorAiPatchOpenForTest;
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
    try
      Lp.EditorAiPatchRenderForTest(B);
      LFound := False;
      LX := -1;
      LY := -1;
      for LY := 0 to 29 do
      begin
        LRow := B.RowAsString(LY);
        LPos := Pos('-aaa', LRow);
        if LPos > 0 then
        begin
          LX := LPos - 1;               { 0-based 的 '-' 列 }
          LFound := True;
          Break;
        end;
      end;
      CheckTrue(LFound, 'rendered row contains -aaa');
      if LFound then
      begin
        CheckTrue(ColorEquals(B.CellAt(LX + 1, LY)^.Fg, Th.Accent),
          'changed word cell uses accent');
      end;
    finally
      B.Free;
    end;
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

var
  T: TTestSuite;

begin
  T := TTestSuite.Create('tui editor ai multifile (T7.1)');
  T.Test('two-file apply through loop + undo', @TestMultiFileApplyThroughLoop);
  T.Test('version drift refuses whole set', @TestVersionDriftRefusesWholeSet);
  T.Test('session switch refuses', @TestSessionSwitchRefuses);
  T.Test('unopened target opens/applies', @TestUnopenedTargetOpensAndApplies);
  T.Test('single file through set path', @TestSingleFileThroughSetPath);
  T.Test('semantic style in panel', @TestSemanticStyleInPanel);
  if not T.Run then
    Halt(1);
end.
