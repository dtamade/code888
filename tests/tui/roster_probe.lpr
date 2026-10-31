{ P2-166 PTY 真驱动探针：落盘两会话 → shipped `TuiSession.SetRoster`
  （真名册面：标题计数、当前会话 ● 与预选、过滤两段 Esc、↑↓ + Enter
  恢复、当前会话 Enter 空转提示），打印稳定证明行供 run-pty-scenes.sh
  做 contains 断言。Ludwig 复用门测夹具形（GetTempDir 子目录 +
  退出前 RemoveAll）。
  用法：roster_probe；退出码 0 = 全证明行打印，1 = 首错即红
  （先打印 `probe-fail <what>`，harness 即红）。
  输出（稳定子串，无随机量）：
    roster-open rows=2 current=r2 title=1 marker=1
    roster-filter id=r1 esc=clear
    roster-pick id=r1
    roster-current hint=1 }
program roster_probe;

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
  code888.tui.app.status,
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

{ 去空格版全屏串（全角字符尾格会转空格；断言只关心可见字符序列）。 }
function ScreenText(ABuf: TBuffer): string;
var
  I, J: Integer;
  LG: string;
begin
  Result := '';
  for J := 0 to ABuf.Height - 1 do
    for I := 0 to ABuf.Width - 1 do
    begin
      LG := CellGlyphAsString(ABuf.CellAt(I, J)^);
      if LG <> ' ' then
        Result := Result + LG;
    end;
end;

function IndexOfId(const AMetas: TSessionMetaArray;
  const AId: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to System.Length(AMetas) - 1 do
    if AMetas[I].Id = AId then
      Exit(I);
end;

var
  Home, Root, WKey, Proof, Screen: string;
  Src: TSession;
  Snap: TSessionSnapshot;
  Metas: TSessionMetaArray;
  Sess: TuiSession;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  N, LI: Integer;
  St: TTuiStatusInfo;

begin
  Home := PathJoin2(GetTempDir,
    'code888-probe-roster-' + IntToStr(Random(1000000)));
  Root := '/ws/proberoster';
  WKey := EncodeWorkspaceKey(Root);
  try
    { --- 两个真落盘会话：r1 两条、r2 三条 --- }
    Src := CreatePersistedSession(Home, Root, 'r1');
    Src.RecordMessage(MakeTextMessage('m1', mrUser, 'roster one'), 'probe');
    Src.RecordMessage(MakeTextMessage('m2', mrUser, 'roster one b'), 'probe');
    Src.SaveMeta;
    Src.Free;
    Src := CreatePersistedSession(Home, Root, 'r2');
    Src.Title := 'probe roster two';
    Src.RecordMessage(MakeTextMessage('n1', mrUser, 'roster two'), 'probe');
    Src.RecordMessage(MakeTextMessage('n2', mrUser, 'roster two b'), 'probe');
    Src.RecordMessage(MakeTextMessage('n3', mrUser, 'roster two c'), 'probe');
    Src.SaveMeta;
    Src.Free;
    Src := LoadSessionById(Home, 'r2');
    try
      Snap := Src.SnapshotOf('Idle');
    finally
      Src.Free;
    end;
    Snap.Id := 'r2';
    Metas := ListSessionsRecent(Home, WKey, 20);
    Check(System.Length(Metas) = 2, 'meta-count');
    LI := IndexOfId(Metas, 'r2');
    Check(LI >= 0, 'meta-r2');
    Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 120, 40), TCell(CELL_EMPTY));
    try
      Sess.SetSessionHome(Home);
      Sess.SetWorkRoot(Root);
      Sess.SetSnapshot(Snap);
      St := Sess.State.Status;
      St.SessionId := 'r2';
      Sess.UpdateStatus(St);
      { --- 打开：两行、当前会话预选 + 行首 ●、标题计数 --- }
      Sess.SetRoster(Metas);
      Check(Sess.State.Recent.Open, 'roster-open');
      Check(Sess.State.Recent.Mode = rmRoster, 'roster-mode');
      Check(Sess.State.Recent.Sel = LI, 'roster-preselect-current');
      Sess.Render(B);
      Screen := ScreenText(B);
      Check(Pos('roster[2]', Screen) > 0, 'roster-title');
      Check(Pos('●proberostertwo', Screen) > 0, 'roster-current-marker');
      Proof := 'roster-open rows=2 current=r2 title=1 marker=1' + #10;
      { --- 过滤 'r1' 只命中非当前会话；Enter 映射回 r1 并关闭 --- }
      Sess.ApplyEvent(KeyCharEvent(Ord('r'), []).Key, Fx);
      Sess.ApplyEvent(KeyCharEvent(Ord('1'), []).Key, Fx);
      Check(Sess.State.Recent.Filter = 'r1', 'roster-filter');
      N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
      Check(N = 1, 'roster-filter-enter');
      Check(Fx[0].Kind = efResumeSession, 'roster-filter-resume');
      Check(Fx[0].Payload = 'r1', 'roster-filter-id');
      Check(not Sess.State.Recent.Open, 'roster-filter-closed');
      { --- Esc 两段：先清过滤保持，再关闭 --- }
      Sess.SetRoster(Metas);
      Sess.ApplyEvent(KeyCharEvent(Ord('r'), []).Key, Fx);
      Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
      Check(Sess.State.Recent.Open, 'roster-esc-keeps-open');
      Check(Sess.State.Recent.Filter = '', 'roster-esc-clears-filter');
      Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
      Check(not Sess.State.Recent.Open, 'roster-esc-closes');
      Proof := Proof + 'roster-filter id=r1 esc=clear' + #10;
      { --- 非当前会话恢复：从当前行移一步到 r1，Enter 出 efResumeSession --- }
      Sess.SetRoster(Metas);
      Check(Sess.State.Recent.Sel = LI, 'roster-reopen-preselect');
      if LI = 0 then
        Sess.ApplyEvent(KeyCodeEvent(kcDown, []).Key, Fx)
      else
        Sess.ApplyEvent(KeyCodeEvent(kcUp, []).Key, Fx);
      Check(Sess.State.Recent.Sel <> LI, 'roster-move-off-current');
      N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
      Check(N = 1, 'roster-pick-enter');
      Check(Fx[0].Kind = efResumeSession, 'roster-pick-resume');
      Check(Fx[0].Payload = 'r1', 'roster-pick-id');
      Check(not Sess.State.Recent.Open, 'roster-pick-closed');
      Proof := Proof + 'roster-pick id=r1' + #10;
      { --- 当前会话 Enter：空转 + 显式提示，不重复恢复 --- }
      Sess.SetRoster(Metas);
      N := Sess.ApplyEvent(KeyCodeEvent(kcEnter, []).Key, Fx);
      Check(N = 0, 'roster-current-no-effect');
      Check(not Sess.State.Recent.Open, 'roster-current-closed');
      Check(Pos('当前会话', Sess.CopyHint) > 0, 'roster-current-hint');
      Proof := Proof + 'roster-current hint=1' + #10;
      { 原子输出：分段打印会被快照稳定采样截断（假漂移）。 }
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
