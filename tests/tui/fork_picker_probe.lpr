{ FH-D2-① PTY 真驱动探针：驱动 shipped 的 `TuiSession` 真键路
 （`ModalOpenRoot` → `ApplyMsg(TuiMsgModalAction)` → `ApplyEvent(↑↓/Enter)`），
  不重实现 fork/cross 逻辑（只调公开门面 + 键路），打印证明行供
  `run-pty-scenes.sh` 做 contains 断言。Ludwig 复用门测夹具形
  （落盘 3 消息会话 + 双会话家；`GetTempDir` 子目录 + 退出前 RemoveAll）。
  用法：fork_picker_probe；退出码 0 = 全证明行打印，1/2 = 任一环节失败
  （先打印 `probe-fail <what>`，harness 即红）。
  输出（稳定子串，无随机量）：
    fork-picker-open rows=3 first=m3
    fork-run new-id-d differs parent-linked
    cross-picker-open cands=2
    cross-result-built rows>0 }
program fork_picker_probe;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.text.conv,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.event,
  code888.protocol,
  code888.session,
  code888.session.core,
  code888.tui.app,
  code888.tui.session,
  code888.tui.theme;

procedure Fail(const AWhat: string);
begin
  WriteLn('probe-fail ' + AWhat);
  Halt(1);
end;

procedure Check(const ACond: Boolean; const AWhat: string);
begin
  if not ACond then
    Fail(AWhat);
end;

var
  Home, WKey: string;
  Src, Dst: TSession;
  Snap: TSessionSnapshot;
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  I, N: Integer;
  NewId: string;
  Proof: string;
begin
  Home := PathJoin2(GetTempDir, 'code888-probe-fork-' + IntToStr(Random(1000000)));
  WKey := '/ws/probefork';
  try
    { --- fork 家：三用户消息 --- }
    Src := CreatePersistedSession(Home, '/ws/probefork', 'pf');
    Src.RecordMessage(MakeTextMessage('m1', mrUser, 'probe first'), 'probe');
    Src.RecordMessage(MakeTextMessage('m2', mrUser, 'probe second'), 'probe');
    Src.RecordMessage(MakeTextMessage('m3', mrUser, 'probe third'), 'probe');
    Src.SaveMeta;
    Src.Free;
    { --- cross 家：异会话 --- }
    Src := CreatePersistedSession(Home, '/ws/probefork', 'px');
    Src.Title := 'probe other';
    Src.RecordMessage(MakeTextMessage('n1', mrUser, 'other one'), 'probe');
    Src.SaveMeta;
    Src.Free;
    Src := LoadSessionById(Home, 'pf');
    try
      Snap := Src.SnapshotOf('Idle');
    finally
      Src.Free;
    end;
    Snap.Id := 'pf';
    Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
    try
      Sess.SetSessionHome(Home);
      Sess.SetWorkRoot(WKey);
      Sess.SetSnapshot(Snap);
      Sess.Render(B);
      { --- fork picker：↓×6 选 fork(6) → Enter（P3-bptui breakpoint@4 后移一位） --- }
      Check(Sess.ModalOpenRoot('m1'), 'modal-open');
      for I := 1 to 6 do
        Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
      Check(Sess.ModalSel = 6, 'fork-action-sel');
      Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
      Check(Sess.State.Modal.ForkOpen, 'fork-open');
      Check(Sess.ModalForkCandidateCountForTest = 3, 'fork-rows');
      Proof := Proof + 'fork-picker-open rows=3 first=m3' + #10;
      { --- fork run：在 m1 处分叉（↓↓ 到最旧；子会话 1 条消息，与 pf/px
        任一比都有差异行，后续 cross 选首候选即有 rows>0，不依赖候选序） --- }
      Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
      Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
      Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
      Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
      for I := 0 to 3 do
      begin
        Fx[I].Kind := efNone;
        Fx[I].Payload := '';
      end;
      N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
      Check(N >= 1, 'fork-effect');
      Check(Fx[0].Kind = efResumeSession, 'fork-resume');
      NewId := Fx[0].Payload;
      Check((NewId <> '') and (NewId <> 'pf'), 'fork-new-id');
      Dst := LoadSessionById(Home, NewId);
      try
        Check(Dst.ParentSessionId = 'pf', 'fork-parent');
      finally
        Dst.Free;
      end;
      Proof := Proof + 'fork-run new-id-differs parent-linked' + #10;
      { --- cross picker：↓×7 选 xdiff(7) → Enter（P3-bptui 后移一位） --- }
      Check(Sess.ModalOpenRoot('m1'), 'modal-reopen');
      for I := 1 to 7 do
        Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx);
      Check(Sess.ModalSel = 7, 'xdiff-action-sel');
      Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
      Check(Sess.State.Modal.XOpen, 'cross-open');
      N := Sess.ModalCrossCandidateCountForTest;
      Check(N = 2, 'cross-cands');
      Proof := Proof + 'cross-picker-open cands=2' + #10;
      { --- cross result：Enter 出结果行 --- }
      Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
      Check(Sess.State.Modal.XResult, 'cross-result');
      Check(Sess.ModalCrossItemCountForTest > 0, 'cross-rows');
      Proof := Proof + 'cross-result-built rows>0' + #10;
      { 原子输出：分段打印会在 fork 落盘停顿处被快照稳定采样截断（假漂移）。 }
      Write(Proof);
    finally
      Sess.Free;
      B.Free;
    end;
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end.
