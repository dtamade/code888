{ M13 S23: 运行时桥门测——快照镜像 / 异步 turn / 重入拒绝 / 取消 / quit / resume }
program test_loop;

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.test,
  nextpas.core.time,
  nextpas.core.time.base,
  code888.provider,
  code888.protocol,
  code888.session,
  code888.tui.runtimeport;

var
  GHome: string;

procedure CleanHome;
begin
  if (GHome <> '') and IsDir(GHome) then
  try
    RemoveAll(GHome);
  except
  end;
end;

procedure WaitIdle(const Br: TRuntimeBridge; var Snap: TSessionSnapshot);
var
  I: Integer;
begin
  I := 0;
  while (I < 5000) and Br.IsBusy do
  begin
    TSleep.ForDuration(TDuration.FromMilliseconds(1));
    Inc(I);
  end;
  Br.PollSnapshot(Snap);
end;

procedure TestInitialMirror;
var
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/bridge');
  try
    CheckTrue(Br.PollSnapshot(Snap), 'first poll has snapshot');
    CheckFalse(Br.PollSnapshot(Snap), 'second poll no change');
    CheckEqual('', Br.ErrorText, 'no error initially');
    CheckFalse(Br.IsBusy, 'idle initially');
  finally
    Br.Free;
  end;
end;

procedure TestAsyncTurn;
var
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/bridge');
  try
    Br.RunRequest('hello tui');
    CheckTrue(Br.IsBusy, 'busy while running');
    WaitIdle(Br, Snap);
    CheckFalse(Br.IsBusy, 'idle after turn');
    CheckTrue(Snap.MessageCount >= 2, 'user + assistant folded');
    CheckEqual('', Br.ErrorText, 'clean turn no error');
  finally
    Br.Free;
  end;
end;

procedure TestRejectReentry;
var
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/bridge');
  try
    Br.RunRequest('first');
    Br.RunRequest('second-ignored');
    WaitIdle(Br, Snap);
    CheckTrue(Snap.MessageCount <= 2, 'reentrant request ignored; msgs=' +
      IntToStr(Snap.MessageCount));
  finally
    Br.Free;
  end;
end;

procedure TestCancel;
var
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/bridge');
  try
    Br.RunRequest('cancel me');
    Br.CancelRun;           { fake 几乎立即完成；取消不炸 + 收尾干净 }
    WaitIdle(Br, Snap);
    CheckFalse(Br.IsBusy, 'idle after cancel');
    CheckTrue(Snap.MessageCount >= 1, 'user msg recorded');
  finally
    Br.Free;
  end;
end;

procedure TestQuit;
var
  Br: TRuntimeBridge;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/bridge');
  try
    CheckFalse(Br.QuitRequested, 'quit not set initially');
    Br.Quit;
    CheckTrue(Br.QuitRequested, 'quit set after Quit');
  finally
    Br.Free;
  end;
end;

procedure TestResume;
var
  Br1, Br2: TRuntimeBridge;
  Snap: TSessionSnapshot;
  SessId: string;
  LM, LP: Integer;
  LAll: string;
begin
  Br1 := TRuntimeBridge.Create(GHome, '/ws/bridge');
  try
    Br1.RunRequest('session to save');
    WaitIdle(Br1, Snap);
    SessId := Snap.Id;
    CheckTrue(SessId <> '', 'session id assigned');
  finally
    Br1.Free;
  end;
  Br2 := TRuntimeBridge.Create(GHome, '/ws/bridge');
  try
    Br2.ResumeSession(SessId);
    CheckTrue(Br2.PollSnapshot(Snap), 'resumed snapshot present');
    CheckEqual(SessId, Snap.Id, 'same session id');
    CheckTrue(Snap.MessageCount >= 2, 'history restored');
    { S30：内容级恢复断言——镜像必须含原始用户文本与 fake 回显 }
    LAll := '';
    for LM := 0 to System.Length(Snap.Messages) - 1 do
      for LP := 0 to System.Length(Snap.Messages[LM].Parts) - 1 do
        if Snap.Messages[LM].Parts[LP].Kind = pkText then
          LAll := LAll + Snap.Messages[LM].Parts[LP].Text;
    CheckTrue(Pos('session to save', LAll) > 0, 'user text restored');
    CheckTrue(Pos('fake-reply', LAll) > 0, 'assistant reply restored');
  finally
    Br2.Free;
  end;
end;

{ 7) 会话 picker 列表：当前根下最近会话（含 S23 落盘的会话） }
procedure TestListRecent;
var
  Br: TRuntimeBridge;
  Metas: TSessionMetaArray;
  Snap: TSessionSnapshot;
  SessId: string;
  I: Integer;
  Found: Boolean;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/bridge');
  try
    Br.RunRequest('picker target');
    WaitIdle(Br, Snap);
    SessId := Snap.Id;
    Metas := Br.ListRecent;
    CheckTrue(System.Length(Metas) >= 1, 'recent list non-empty');
    Found := False;
    for I := 0 to System.Length(Metas) - 1 do
      if Metas[I].Id = SessId then
        Found := True;
    CheckTrue(Found, 'current session listed');
  finally
    Br.Free;
  end;
end;

{ 8) /new：新建会话——换绑后镜像为新 id 且内容为空（S36） }
procedure TestNewSession;
var
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
  OldId, NewId: string;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/bridge');
  try
    Br.RunRequest('first session');
    WaitIdle(Br, Snap);
    OldId := Snap.Id;
    Br.NewSession;
    WaitIdle(Br, Snap);
    NewId := Snap.Id;
    CheckTrue(NewId <> '', 'new session has id');
    CheckTrue(NewId <> OldId, 'session id changed');
    CheckEqual(0, System.Length(Snap.Messages), 'new session empty');
  finally
    Br.Free;
  end;
end;

{ 9) /continue：重发最后一条用户文本（S37）——消息计数 +2（user+assistant） }
procedure TestContinueRun;
var
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
  Before, After: Integer;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/bridge');
  try
    Br.RunRequest('continue me');
    WaitIdle(Br, Snap);
    Before := System.Length(Snap.Messages);
    Br.ContinueRun;
    WaitIdle(Br, Snap);
    After := System.Length(Snap.Messages);
    CheckTrue(After > Before, 'continue appended a turn (msg count grew)');
  finally
    Br.Free;
  end;
end;

var
  T: TTestSuite;
begin
  GHome := PathJoin2(GetTempDir, 'code888-loop-' +
    IntToStr(Integer(GetTickCount64 mod 1000000)));
  T := TTestSuite.Create('code888.tui.runtimeport');
  T.Test('initial mirror', @TestInitialMirror);
  T.Test('async turn', @TestAsyncTurn);
  T.Test('reject reentry', @TestRejectReentry);
  T.Test('cancel', @TestCancel);
  T.Test('quit', @TestQuit);
  T.Test('resume', @TestResume);
  T.Test('picker list', @TestListRecent);
  T.Test('new session', @TestNewSession);
  T.Test('continue run', @TestContinueRun);
  if not T.Run then
    Halt(1);
  if GetEnv('KEEP') <> '1' then
    CleanHome;
end.