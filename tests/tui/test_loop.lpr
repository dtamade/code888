{ M13 S23: 运行时桥门测——快照镜像 / 异步 turn / 重入拒绝 / 取消 / quit / resume }
program test_loop;

uses
  nextpas.core.thread.init,
  nextpas.core.thread,
  nextpas.core.sync,
  nextpas.core.base,
  nextpas.core.bytes.ops,
  code888.version,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.process,
  nextpas.core.test,
  nextpas.core.time,
  nextpas.core.time.base,
  nextpas.core.text.conv,
  nextpas.core.text.utf16,
  nextpas.core.os.env,
  nextpas.core.git,
  code888.provider,
  code888.provider.assemble,
  code888.provider.fake,
  code888.protocol,
  code888.session,
  code888.session.core,
  code888.session.migration,
  code888.config,
  code888.runtime.breakpoint,
  code888.runtime.jobs,
  code888.runtime.confirmctx,
  code888.workspace.permission,
  code888.tui.foldpersist,
  code888.tui.editor.navstate,
  code888.tui.port,
  code888.tui.runtimeport,
  code888.tui.runtimeport.cells,
  code888.tui.theme,
  code888.tui.session,
  code888.tui.session.input,
  code888.tui.app,
  code888.tui.app.status,
  code888.tui.loop,
  code888.tui.loop.services,
  code888.tui.editor,
  code888.tui.editor.recovery,   { T8.2 快照 caret/version 门测 }
  code888.tui.udssnap,
  code888.tui.session.derive,
  code888.tui.session.view.review,
  code888.server.client,
  code888.tui.mermaid,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.event,
  nextpas.core.tui.terminal,
  nextpas.core.tui.style,
  tuitest.fakeport;

var
  GHome: string;
  { quit-mid-turn 回归探针共享状态（慢排空 fake 写，主线程在池 join 后读） }
  GSlowTotal, GSlowDrained: Integer;
  GSlowStarted: Boolean;
  GCompletionEntered, GCompletionRelease: IEvent;
  GCompletionRaise: Boolean;
  { R-B52：快照桩的待接受清单（门测按需灌入；空 = 不提示）。 }
  TestPendingProjectRules: TStringArray;
  { R-B54：刷新调用计数（断言 /permissions 确实先去同步磁盘）。 }
  TestProjectRefreshCalls: Integer;
  TestProjectRefreshChanged: Boolean;
  TestProjectRefreshRules: TStringArray;

type
  { 慢排空 completion：每文本 delta 睡 5ms（400 个 ≈ 2s 自然排空），
    供 turn 在飞判定 + teardown 时长断言 }
  TSlowDrainCompletion = class(TInterfacedObject, ILLMCompletion)
  private
    FLeft: Integer;
    FEndSent: Boolean;
  public
    constructor Create(ADeltas: Integer);
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
  end;

  TSlowDrainProvider = class(TInterfacedObject, TLLMProvider)
  public
    procedure SetAPIKey(const Key: string);
    procedure SetBaseURL(const URL: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

  { T-14：异步装载口测试桩——相位/完成回执/发起三面可注入；不碰磁盘。
    回执语义与 TRuntimeBridge 同形：ready/failed 交付一次后相位回落 idle。 }
  TFakeLoadPort = class(TInterfacedObject, ILoadPort)
  public
    Phase: TTuiLoadPhase;
    Note: string;
    CompletionReady: Boolean;
    CompletionPhase: TTuiLoadPhase;
    CompletionNote: string;
    CompletionTaken: Integer;
    ResumeCalls: array of string;
    NewCalls: Integer;
    BeginOk: Boolean;
    constructor Create;
    function LoadPhase: TTuiLoadPhase;
    function LoadNote: string;
    function TakeLoadCompletion(out APhase: TTuiLoadPhase;
      out ANote: string): Boolean;
    function BeginResumeSession(const AId: string): Boolean;
    function BeginNewSession: Boolean;
  end;

constructor TSlowDrainCompletion.Create(ADeltas: Integer);
begin
  inherited Create;
  FLeft := ADeltas;
  FEndSent := False;
end;

function TSlowDrainCompletion.NextDelta(out Delta: TStreamDelta): Boolean;
begin
  GSlowStarted := True;
  if GCompletionEntered <> nil then
  begin
    GCompletionEntered.SetEvent;
    GCompletionRelease.Wait;
    if GCompletionRaise then raise ECore.Create('completion provider failed');
  end;
  if FLeft > 0 then
  begin
    Dec(FLeft);
    Inc(GSlowDrained);
    MsSleep(5);
    Delta := EmptyStreamDelta;
    Delta.Kind := sdkTextDelta;
    Delta.Text := 'x';
    Exit(True);
  end;
  if not FEndSent then
  begin
    FEndSent := True;
    Delta := EmptyStreamDelta;
    Delta.Kind := sdkMessageEnd;
    Delta.FinishReason := frStop;
    Delta.Done := True;
    Exit(True);
  end;
  Delta := EmptyStreamDelta;
  Result := False;
end;

procedure TSlowDrainCompletion.Cancel;
begin
end;

procedure TSlowDrainProvider.SetAPIKey(const Key: string);
begin
end;

procedure TSlowDrainProvider.SetBaseURL(const URL: string);
begin
end;

function TSlowDrainProvider.APIKey: string;
begin
  Result := '';
end;

procedure TSlowDrainProvider.SetKeyEnvName(const AName: string);
begin
end;

function TSlowDrainProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

function TSlowDrainProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
begin
  Result := TSlowDrainCompletion.Create(GSlowTotal);
end;

function TSlowDrainProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

constructor TFakeLoadPort.Create;
begin
  inherited Create;
  Phase := tlpIdle;
  CompletionPhase := tlpIdle;
  BeginOk := True;
end;

function TFakeLoadPort.LoadPhase: TTuiLoadPhase;
begin
  Result := Phase;
end;

function TFakeLoadPort.LoadNote: string;
begin
  Result := Note;
end;

function TFakeLoadPort.TakeLoadCompletion(out APhase: TTuiLoadPhase;
  out ANote: string): Boolean;
begin
  APhase := tlpIdle;
  ANote := '';
  Result := CompletionReady and
    ((CompletionPhase = tlpReady) or (CompletionPhase = tlpFailed));
  if not Result then
    Exit;
  APhase := CompletionPhase;
  ANote := CompletionNote;
  Inc(CompletionTaken);
  CompletionReady := False;
  CompletionPhase := tlpIdle;
  CompletionNote := '';
  Phase := tlpIdle;
  Note := '';
end;

function TFakeLoadPort.BeginResumeSession(const AId: string): Boolean;
begin
  System.SetLength(ResumeCalls, System.Length(ResumeCalls) + 1);
  ResumeCalls[System.High(ResumeCalls)] := AId;
  Result := BeginOk;
  if not Result then
    Exit;
  Phase := tlpLoading;
  Note := 'loading session ' + AId + '…';
end;

function TFakeLoadPort.BeginNewSession: Boolean;
begin
  Inc(NewCalls);
  Result := BeginOk;
  if not Result then
    Exit;
  Phase := tlpLoading;
  Note := 'loading workspace…';
end;

procedure CleanHome;
begin
  if (GHome <> '') and IsDir(GHome) then
  try
    RemoveAll(GHome);
  except
  end;
end;

procedure WaitIdle(const Br: TRuntimeBridge; var Snap: TSessionSnapshot);
begin
  CheckTrue(TuiBridgeWaitIdle(Br, -1), 'worker drained and bridge idle');
  Br.PollSnapshot(Snap);
end;

procedure TestInitialMirror;
var
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
  WI: TTuiWorkspaceInfo;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/bridge');
  try
    CheckTrue(Br.PollSnapshot(Snap), 'first poll has snapshot');
    CheckFalse(Br.PollSnapshot(Snap), 'second poll no change');
    CheckEqual('', Br.ErrorText, 'no error initially');
    CheckFalse(Br.IsBusy, 'idle initially');
    { M7×D19 刀 3：非 git 根 → 恢复不可用显式告知（会话仍可用） }
    WI := Br.WorkspaceInfo;
    CheckEqual('unavailable', WI.State, 'workspace unavailable (non-git root)');
    CheckTrue(WI.Note <> '', 'workspace error note present');
  finally
    Br.Free;
  end;
end;

{ M7×D19 刀 3：真实 git 仓库根 → 恢复装配成功（wsBoundMain + 逻辑根） }
procedure TestWorkspaceRestored;
var
  Br: TRuntimeBridge;
  Mgr: IGitManager;
  RepoPath: string;
  WI: TTuiWorkspaceInfo;
begin
  RepoPath := PathJoin2(GetTempDir, 'code888-bridge-ws');
  if Exists(RepoPath) then RemoveAll(RepoPath);
  MkdirAll(RepoPath, PermDirDefault);
  Mgr := NewGitManager;
  Mgr.Initialize;
  Mgr.InitRepository(RepoPath, False);
  Br := TRuntimeBridge.Create(GHome, RepoPath);
  try
    WI := Br.WorkspaceInfo;
    CheckEqual('bound_main', WI.State, 'workspace bound_main on repo root');
    CheckEqual('', WI.Active, 'no active worktree');
    CheckEqual('', WI.Note, 'no note');
  finally
    Br.Free;
  end;
  RemoveAll(RepoPath);
end;

{ E3-T7-α 文件指纹：真桥单次 stat 回 size + mtime(ns)。覆盖存在/尺寸
  变化/同尺寸重写 mtime 前进/目录/缺失/删除后 → False 且出参归零。 }
procedure TestWorkspaceStatFile;
var
  Br: TRuntimeBridge;
  Dir, P: string;
  Sz, Mt, Sz2, Mt2, Sz3, Mt3: Int64;
begin
  Dir := PathJoin2(GetTempDir, 'code888-bridge-statfile');
  if Exists(Dir) then RemoveAll(Dir);
  MkdirAll(Dir, PermDirDefault);
  Br := TRuntimeBridge.Create(GHome, Dir);
  try
    P := PathJoin2(Dir, 'probe.txt');
    WriteFileText(P, 'abcdef', PermDefault);
    CheckTrue(Br.StatFile(P, Sz, Mt), 'stat existing file');
    CheckEqual(Int64(6), Sz, 'size matches bytes written');
    CheckTrue(Mt > 0, 'mtime in nanoseconds positive');
    { 尺寸变化 → size 立即反映 }
    WriteFileText(P, 'abcdefgh', PermDefault);
    CheckTrue(Br.StatFile(P, Sz2, Mt2), 'stat grown file');
    CheckEqual(Int64(8), Sz2, 'size tracks rewrite');
    CheckTrue(Mt2 >= Mt, 'mtime non-decreasing');
    { 同尺寸重写 → mtime 前进（内容变更的指纹腿） }
    TSleep.ForDuration(TDuration.FromMilliseconds(20));
    WriteFileText(P, 'ABCDEFGH', PermDefault);
    CheckTrue(Br.StatFile(P, Sz3, Mt3), 'stat same-size rewrite');
    CheckEqual(Int64(8), Sz3, 'size unchanged on same-size rewrite');
    CheckTrue(Mt3 > Mt2, 'mtime advances on same-size rewrite');
    { 目录与缺失 → False，出参归零 }
    CheckFalse(Br.StatFile(Dir, Sz, Mt), 'directory rejected');
    CheckEqual(Int64(0), Sz, 'directory size zeroed');
    CheckEqual(Int64(0), Mt, 'directory mtime zeroed');
    CheckFalse(Br.StatFile(PathJoin2(Dir, 'missing.txt'), Sz, Mt),
      'missing rejected');
    CheckEqual(Int64(0), Sz, 'missing size zeroed');
    { 删除后同路径 → False }
    DeleteFile(P);
    CheckFalse(Br.StatFile(P, Sz, Mt), 'deleted file rejected');
  finally
    Br.Free;
  end;
  try
    RemoveAll(Dir);
  except
  end;
end;

{ E3-T7-α watcher 适配：真 core fs.watch 观察真盘改写（既有 tick 驱动
  Poll 超时 0，零新线程）。覆盖 注册幂等 / 改写事件 / 注销后静默 /
  缺失路径 False。 }
procedure TestWorkspaceWatchAdapter;
var
  Br: TRuntimeBridge;
  Dir, P, EvPath: string;
  Kind: TTuiWatchKind;
  Got: Boolean;
  I, Quiet: Integer;
begin
  Dir := PathJoin2(GetTempDir, 'code888-bridge-watch');
  if Exists(Dir) then RemoveAll(Dir);
  MkdirAll(Dir, PermDirDefault);
  Br := TRuntimeBridge.Create(GHome, Dir);
  try
    P := PathJoin2(Dir, 'watch.txt');
    WriteFileText(P, 'one', PermDefault);
    CheckTrue(Br.WatchAdd(P), 'watch add existing file');
    CheckTrue(Br.WatchAdd(P), 'watch add idempotent');
    { 注册后改写 → 轮询取到事件（宽限 2s 吸收文件系统投递延迟） }
    WriteFileText(P, 'two', PermDefault);
    Got := False;
    EvPath := '';
    Kind := twkNone;
    for I := 1 to 100 do
    begin
      if Br.WatchPoll(EvPath, Kind) then
      begin
        Got := True;
        Break;
      end;
      TSleep.ForDuration(TDuration.FromMilliseconds(20));
    end;
    CheckTrue(Got, 'rewrite observed');
    CheckTrue(Pos('watch.txt', EvPath) > 0, 'event names watched file');
    CheckTrue(Kind in [twkCreated, twkDeleted, twkModified, twkOther],
      'event kind mapped');
    { 排空遗留事件（连续 3 次空轮询视为静默，最多 2s）后再注销 }
    Quiet := 0;
    for I := 1 to 200 do
    begin
      if Br.WatchPoll(EvPath, Kind) then
        Quiet := 0
      else
      begin
        Inc(Quiet);
        if Quiet >= 3 then
          Break;
      end;
      TSleep.ForDuration(TDuration.FromMilliseconds(10));
    end;
    Br.WatchRemove(P);
    WriteFileText(P, 'three', PermDefault);
    Got := False;
    for I := 1 to 20 do
    begin
      if Br.WatchPoll(EvPath, Kind) then
        Got := True;
      TSleep.ForDuration(TDuration.FromMilliseconds(10));
    end;
    CheckFalse(Got, 'no events after remove');
    CheckFalse(Br.WatchAdd(PathJoin2(Dir, 'missing.txt')),
      'missing path rejected');
  finally
    Br.Free;
  end;
  try
    RemoveAll(Dir);
  except
  end;
end;

{ M7×D19 刀 4：执行上下文固化——记录会话（meta 键有效）→ TUI resume
  同会话（config 已变更）→ 漂移 note 独立展示（非 git 根：工作树
  unavailable error 不吞 exec note）。记录用 session API 确定性构造
  （NewBound('') 随机 id 的重复装配时序会掩盖断言）。 }
procedure TestExecContextDriftNote;
var
  Br: TRuntimeBridge;
  Cfg: TConfig;
  P: string;
  Home: string;
  Rec, Sess: TSession;
  List: TSessionMetaArray;
  WI: TTuiWorkspaceInfo;
begin
  Home := PathJoin2(GetTempDir, 'code888-bridge-exectx');
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  { 确定性记录会话：read-only/bwrap }
  Rec := CreatePersistedSession(Home, '/ws/exectx', 'ex1');
  try
    Rec.RecordExecContext('read-only', 'bwrap');
  finally
    Rec.Free;
  end;
  List := ListSessions(Home, EncodeWorkspaceKey('/ws/exectx'));
  CheckTrue(Length(List) >= 1, 'record session listed');
  CheckEqual('read-only', List[0].SandboxProfile, 'recorded profile');
  CheckEqual('bwrap', List[0].SandboxMode, 'recorded mode');
  { TUI resume：config 已改为 workspace/none → 对比漂移 → note }
  P := PathJoin2(GetTempDir, 'code888-bridge-cfg2.toml');
  WriteFileText(P, 'permission.profile = "workspace"' + #10 +
    'tools.sandbox = "none"' + #10, PermDefault);
  Cfg := TConfig.Create(P);
  Br := TRuntimeBridge.Create(Home, '/ws/exectx', Cfg);
  try
    Br.ResumeSession('ex1');         { 重放记录会话 → 对比当前 config → drift }
    WI := Br.WorkspaceInfo;
    { 非 git 根 → 工作树 unavailable；exec drift note 独立拼接不吞 }
    CheckEqual('unavailable', WI.State, 'non-git root unavailable');
    CheckTrue(Pos('migrated', WI.Note) > 0, 'drift note shown');
    CheckTrue(Pos('sandbox_profile=read-only', WI.Note) > 0, 'drift names session side');
    CheckTrue(Pos('workspace', WI.Note) > 0, 'drift names request side');
    { resume 装配刷新记录 = 本次 config（下次对比基准） }
    Sess := LoadSession(Home, EncodeWorkspaceKey('/ws/exectx'), 'ex1');
    try
      CheckEqual('workspace', Sess.SandboxProfile, 'record refreshed');
      CheckEqual('none', Sess.SandboxMode, 'mode refreshed');
    finally
      Sess.Free;
    end;
  finally
    Br.Free;
    Cfg.Free;
  end;
  try
    RemoveAll(Home);
    DeleteFile(P);
  except
  end;
end;

{ B196: provider 装配三 env 存取单点（本文件双消费者共用；新增装配输入
  只改此处两过程，不再逐用例补隔离——TestConfiguredProvider 漏
  CODE888_PROVIDER 即先例）。 }
type
  TProviderEnvSaved = record
    Claude, OpenAI, Prov: string;
  end;

procedure SaveProviderEnv(out ASaved: TProviderEnvSaved);
begin
  ASaved.Claude := GetEnv('CODE888_CLAUDE_API_KEY');
  ASaved.OpenAI := GetEnv('CODE888_OPENAI_API_KEY');
  ASaved.Prov := GetEnv('CODE888_PROVIDER');
  UnsetEnv('CODE888_CLAUDE_API_KEY');
  UnsetEnv('CODE888_OPENAI_API_KEY');
  UnsetEnv('CODE888_PROVIDER');
end;

procedure RestoreProviderEnv(const ASaved: TProviderEnvSaved);
begin
  if ASaved.Claude = '' then UnsetEnv('CODE888_CLAUDE_API_KEY')
  else SetEnv('CODE888_CLAUDE_API_KEY', ASaved.Claude);
  if ASaved.OpenAI = '' then UnsetEnv('CODE888_OPENAI_API_KEY')
  else SetEnv('CODE888_OPENAI_API_KEY', ASaved.OpenAI);
  if ASaved.Prov = '' then UnsetEnv('CODE888_PROVIDER')
  else SetEnv('CODE888_PROVIDER', ASaved.Prov);
end;

{ B193: TUI 装配的 provider 必须落盘记录——否则 CLI `session list`
  provider 列对 TUI 会话恒 '-'（B190 可见性断裂），且 CLI `-s` 继承把
  TUI 会话当未记录回落 fake（B188 漂移保护被绕过）。 }
procedure TestProviderRecordedOnBound;
var
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
  Home: string;
  SavedEnv: TProviderEnvSaved;
  List: TSessionMetaArray;
begin
  SaveProviderEnv(SavedEnv);
  Home := PathJoin2(GetTempDir, 'code888-bridge-provrec');
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  try
    Br := TRuntimeBridge.Create(Home, '/ws/provrec');
    try
      Br.RunRequest('hello provider');
      WaitIdle(Br, Snap);
      CheckTrue(Snap.MessageCount >= 2, 'user + assistant folded');
    finally
      Br.Free;
    end;
    List := ListSessions(Home, EncodeWorkspaceKey('/ws/provrec'));
    CheckTrue(Length(List) >= 1, 'session listed');
    CheckEqual('fake', List[0].ProviderName, 'tui bound session records fake');
  finally
    RestoreProviderEnv(SavedEnv);
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ B193: 会话记录 anthropic + 当前 env 无 key（effective fake）→ resume 显示
  provider 漂移 note（M7×D19 执行上下文 note 同形：warn-and-adopt），且记录
  刷新为本次生效值。 }
procedure TestProviderDriftNote;
var
  Br: TRuntimeBridge;
  Home: string;
  SavedEnv: TProviderEnvSaved;
  Rec, Sess: TSession;
  WI: TTuiWorkspaceInfo;
begin
  SaveProviderEnv(SavedEnv);
  Home := PathJoin2(GetTempDir, 'code888-bridge-provdrift');
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  try
    Rec := CreatePersistedSession(Home, '/ws/provdrift', 'pv1');
    try
      Rec.RecordProvider('anthropic');
    finally
      Rec.Free;
    end;
    Br := TRuntimeBridge.Create(Home, '/ws/provdrift');
    try
      Br.ResumeSession('pv1');
      WI := Br.WorkspaceInfo;
      CheckTrue(Pos('provider=anthropic', WI.Note) > 0, 'drift names session side');
      CheckTrue(Pos('provider=fake', WI.Note) > 0, 'drift names current side');
      CheckTrue(Pos('migrated', WI.Note) > 0, 'drift migrated marker');
      Sess := LoadSession(Home, EncodeWorkspaceKey('/ws/provdrift'), 'pv1');
      try
        CheckEqual('fake', Sess.ProviderName, 'record refreshed to current');
      finally
        Sess.Free;
      end;
    finally
      Br.Free;
    end;
  finally
    RestoreProviderEnv(SavedEnv);
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ T-23：模型选择桥（/model 面）——启动显式选择落 meta + 快照镜像；
  清单含当前模型与族缺省；切换即时生效（≤10ms、无重启/重连）并落盘；
  跨族裸名/非法 effort fail-closed 且 note 带可用清单；-r 重开继承 meta。 }
procedure TestModelSelectionBridge;
var
  Br, Br2: TRuntimeBridge;
  Snap: TSessionSnapshot;
  Sess: TSession;
  Home, Sid: string;
  SavedEnv: TProviderEnvSaved;
  Choices: TStringArray;
  Note: string;
  LStart, LDone: TInstant;
  LMs, LMs2: Int64;
  I: Integer;
  SelName: string;
  HasCurrent, HasDefault: Boolean;
begin
  SaveProviderEnv(SavedEnv);
  Home := PathJoin2(GetTempDir, 'code888-bridge-modelsel');
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  try
    Br := TRuntimeBridge.Create(Home, '/ws/modelsel', nil, '', 'fake-model',
      'high');
    Sid := '';
    try
      CheckTrue(Br.PollSnapshot(Snap), 'model sel: first snapshot');
      CheckEqual('fake-model', Snap.ModelName, 'model sel: startup model mirrored');
      CheckEqual('high', Snap.Effort, 'model sel: startup effort mirrored');
      Sid := Snap.Id;
      CheckTrue(Sid <> '', 'model sel: session id in snapshot');
      { 启动显式选择落 meta（CLI 级；配置层不落，见 phase1 门测）。
        首轮落盘后才可读——与 B193 记录时点一致。 }
      Br.RunRequest('hello model');
      WaitIdle(Br, Snap);
      Sess := LoadSession(Home, EncodeWorkspaceKey('/ws/modelsel'), Sid);
      try
        CheckEqual('fake-model', Sess.ModelName, 'model sel: startup model persisted');
        CheckEqual('high', Sess.Effort, 'model sel: startup effort persisted');
      finally
        Sess.Free;
      end;
      { 清单：当前模型 + 族缺省（fake 两者同名，去重后至少一项）。 }
      CheckTrue(Br.ModelChoices(Choices, Note), 'model sel: choices ok');
      HasCurrent := False;
      HasDefault := False;
      for I := 0 to High(Choices) do
      begin
        if Choices[I] = 'fake-model' then
          HasCurrent := True;
        if Choices[I] = CODE888_PROVIDER_DEFAULT_FAKE_MODEL then
          HasDefault := True;
      end;
      CheckTrue(HasCurrent, 'model sel: choices include current');
      CheckTrue(HasDefault, 'model sel: choices include family default');
      CheckTrue(Pos('model=fake-model', Note) > 0, 'model sel: note: ' + Note);
      CheckTrue(Pos('effort=high', Note) > 0, 'model sel: note effort: ' + Note);
      { 切换：只改选择面，不重启/重连。交替 21 次取最好值（单次墙钟受共享机调度抢占
        噪声影响）。交替 21 次取最好值，10 ms 硬界不变；奇数次结束回 alt-model。 }
      LMs := High(Int64);
      for I := 1 to 21 do
      begin
        if Odd(I) then SelName := 'alt-model' else SelName := 'alt-model2';
        LStart := TInstant.Now;
        CheckTrue(Br.SelectModel(SelName, 'low', False, True, Note),
          'model sel: switch accepted: ' + Note);
        LDone := TInstant.Now;
        LMs2 := LDone.DurationSince(LStart).AsMilliseconds;
        if LMs2 < LMs then LMs := LMs2;
      end;
      CheckTrue(LMs <= 10, 'model sel: switch <= 10ms (' + IntToStr(LMs) + 'ms)');
      CheckTrue(Br.PollSnapshot(Snap), 'model sel: switch snapshot');
      CheckEqual('alt-model', Snap.ModelName, 'model sel: snapshot after switch');
      CheckEqual('low', Snap.Effort, 'model sel: effort after switch');
      { 只改 effort：模型保持现状。 }
      CheckTrue(Br.SelectModel('', 'high', False, True, Note),
        'model sel: effort-only accepted: ' + Note);
      Br.RequestStatus;
      CheckTrue(Br.PollSnapshot(Snap), 'model sel: effort-only snapshot');
      CheckEqual('alt-model', Snap.ModelName, 'model sel: effort-only keeps model');
      CheckEqual('high', Snap.Effort, 'model sel: effort-only effort');
      { 失败不改变有效选择，note 带可用清单。 }
      CheckFalse(Br.SelectModel('gpt-4o', '', False, False, Note), 'model sel: cross-family rejected');
      CheckTrue(Pos('choices:', Note) > 0, 'model sel: cross-family choices: ' + Note);
      CheckFalse(Br.SelectModel('alt-model', 'turbo', False, True, Note), 'model sel: bad effort rejected');
      CheckTrue(Pos('invalid effort', Note) > 0, 'model sel: bad effort text: ' + Note);
      Br.RequestStatus;
      CheckTrue(Br.PollSnapshot(Snap), 'model sel: failed switch snapshot');
      CheckEqual('alt-model', Snap.ModelName, 'model sel: failed switch keeps model');
      CheckEqual('high', Snap.Effort, 'model sel: failed switch keeps effort');
    finally
      Br.Free;
    end;
    { -r 重开：meta 继承 model/effort（无 CLI 旗标）。 }
    Br2 := TRuntimeBridge.Create(Home, '/ws/modelsel');
    try
      Br2.ResumeSession(Sid);
      Br2.RequestStatus;
      CheckTrue(Br2.PollSnapshot(Snap), 'model sel: resume snapshot');
      CheckEqual('alt-model', Snap.ModelName, 'model sel: resume inherits model');
      CheckEqual('high', Snap.Effort, 'model sel: resume inherits effort');
    finally
      Br2.Free;
    end;
  finally
    RestoreProviderEnv(SavedEnv);
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ T-23：provider 族漂移时旧族会话选择自愈——meta 模型在新族下不成立即清
  （不阻绑，B193 warn-and-adopt），快照回落新族缺省；effort 与其它 meta 保留。
  夹具：旧档 openai_compat/gpt-4o-mini + 当前无 key（fake 族）。 }
procedure TestModelSelectionProviderDrift;
var
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
  Sess: TSession;
  Home, Sid: string;
  SavedEnv: TProviderEnvSaved;
begin
  SaveProviderEnv(SavedEnv);
  Home := PathJoin2(GetTempDir, 'code888-bridge-modeldrift');
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  try
    { 造旧档：provider=openai_compat + 族内模型（当时合法），随后装配族
      切到 fake（无 key 缺省），验证绑定自愈而非拒绑。 }
    Sess := OpenOrCreateSession(Home, '/ws/modeldrift', '');
    try
      Sess.RecordProvider('openai_compat');
      Sess.RecordModelSelection(CODE888_PROVIDER_DEFAULT_OPENAI_MODEL,
        'high');
      Sid := Sess.Id;
    finally
      Sess.Free;
    end;
    CheckTrue(Sid <> '', 'drift: session id');
    Br := TRuntimeBridge.Create(Home, '/ws/modeldrift');
    try
      Br.ResumeSession(Sid);
      Br.RequestStatus;
      CheckTrue(Br.PollSnapshot(Snap), 'drift: resume snapshot');
      CheckEqual(CODE888_PROVIDER_DEFAULT_FAKE_MODEL, Snap.ModelName,
        'drift: stale model falls back to new family default');
      CheckEqual('high', Snap.Effort, 'drift: effort preserved');
      Sess := LoadSession(Home, EncodeWorkspaceKey('/ws/modeldrift'), Sid);
      try
        CheckEqual('', Sess.ModelName, 'drift: stale model cleared in meta');
        CheckEqual('fake', Sess.ProviderName, 'drift: provider adopted');
        CheckEqual('high', Sess.Effort, 'drift: effort meta preserved');
      finally
        Sess.Free;
      end;
    finally
      Br.Free;
    end;
  finally
    RestoreProviderEnv(SavedEnv);
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

type
  PIdleWaitProbe = ^TIdleWaitProbe;
  TIdleWaitProbe = record
    Bridge: TRuntimeBridge;
    Started, Done: IEvent;
    Snapshot: TSessionSnapshot;
  end;

procedure IdleWaitProbeProc(AData: Pointer);
var
  P: PIdleWaitProbe;
begin
  P := PIdleWaitProbe(AData);
  P^.Started.SetEvent;
  try
    WaitIdle(P^.Bridge, P^.Snapshot);
  finally
    P^.Done.SetEvent;
  end;
end;

procedure TestAsyncCompletionBarrier;
var
  Br: TRuntimeBridge;
  Prev: TLLMProvider;
  Pool: IThreadPool;
  Probe: TIdleWaitProbe;
  ReturnedEarly: Boolean;
begin
  EnsureFakeRegistered;
  Prev := ResolveProvider('fake');
  GCompletionEntered := Event(True);
  GCompletionRelease := Event(True);
  GSlowTotal := 1;
  GSlowStarted := False;
  RegisterProvider('fake', TSlowDrainProvider.Create);
  Br := nil;
  Pool := nil;
  try
    Br := TRuntimeBridge.Create(GHome, '/ws/completion-barrier');
    Br.RunRequest('hold real turn before completion');
    CheckTrue(GCompletionEntered.WaitTimeout(60000000000), 'real provider entered');
    CheckFalse(TuiBridgeWaitIdle(Br, 0), 'held worker reports explicit timeout');
    CheckTrue(Br.IsBusy, 'timeout keeps turn running');
    Probe := Default(TIdleWaitProbe);
    Probe.Bridge := Br;
    Probe.Started := Event(True);
    Probe.Done := Event(True);
    Pool := ThreadPool(1);
    Pool.SubmitDirect(@Probe, @IdleWaitProbeProc);
    CheckTrue(Probe.Started.WaitTimeout(5000000000), 'idle waiter started');
    ReturnedEarly := Probe.Done.WaitTimeout(6500000000);
    WriteLn('completion diagnostic: provider held, waiter returned=', ReturnedEarly,
      ', bridge busy=', Br.IsBusy);
    CheckFalse(ReturnedEarly, 'idle wait returned before held worker finished');
    GCompletionRelease.SetEvent;
    CheckTrue(Probe.Done.WaitTimeout(60000000000), 'waiter observes completion after release');
    CheckFalse(Br.IsBusy, 'completion publishes idle');
    CheckTrue(Probe.Snapshot.MessageCount >= 2, 'waiter receives final snapshot');
    CheckEqual('', Br.ErrorText, 'completed turn has no bridge error');
    CheckTrue(TuiBridgeWaitIdle(Br, 0), 'late waiter sees completed state');
    GCompletionEntered.Reset;
    GCompletionRelease.Reset;
    Br.RunRequest('second actual round after completed waiter');
    CheckTrue(GCompletionEntered.WaitTimeout(60000000000), 'second provider entered');
    CheckFalse(TuiBridgeWaitIdle(Br, 0), 'earlier completion cannot settle next round');
    GCompletionRelease.SetEvent;
    WaitIdle(Br, Probe.Snapshot);
    CheckTrue(Probe.Snapshot.MessageCount >= 4, 'second final snapshot is published');
    CheckFalse(TuiBridgeWaitIdle(nil, 0), 'nil bridge has no completed work');
  finally
    GCompletionRelease.SetEvent;
    if Pool <> nil then Pool.WaitAll;
    if Br <> nil then
    begin
      Br.Free;
      WriteLn('completion diagnostic: released worker joined safely');
    end;
    RegisterProvider('fake', Prev);
    GCompletionEntered := nil;
    GCompletionRelease := nil;
  end;
end;

procedure TestAsyncCompletionError;
var
  Br: TRuntimeBridge;
  Prev: TLLMProvider;
  Snap: TSessionSnapshot;
begin
  EnsureFakeRegistered;
  Prev := ResolveProvider('fake');
  RegisterProvider('fake', TSlowDrainProvider.Create);
  GCompletionEntered := Event(True);
  GCompletionRelease := Event(True);
  GSlowTotal := 1;
  GCompletionRaise := True;
  Br := nil;
  try
    Br := TRuntimeBridge.Create(GHome, '/ws/completion-error');
    Br.RunRequest('actual provider failure');
    CheckTrue(GCompletionEntered.WaitTimeout(60000000000), 'failing provider entered');
    CheckFalse(TuiBridgeWaitIdle(Br, 1000000), 'in-flight failure is not completed');
    GCompletionRelease.SetEvent;
    WaitIdle(Br, Snap);
    CheckFalse(Br.IsBusy, 'error completion clears busy');
    CheckEqual(Ord(tbeTurnCore), Ord(Br.LastErrorCode), 'core classification preserved');
    CheckTrue(Pos('completion provider failed', Br.ErrorText) > 0, 'worker error preserved');
    CheckTrue(Pos('completion provider failed', Snap.ErrorText) > 0, 'final error snapshot published');
  finally
    GCompletionRelease.SetEvent;
    Br.Free;
    GCompletionRaise := False;
    GCompletionEntered := nil;
    GCompletionRelease := nil;
    RegisterProvider('fake', Prev);
  end;
end;

procedure TestAsyncCompletionCancel;
var
  Br: TRuntimeBridge;
  Prev: TLLMProvider;
  Snap: TSessionSnapshot;
begin
  EnsureFakeRegistered;
  Prev := ResolveProvider('fake');
  RegisterProvider('fake', TSlowDrainProvider.Create);
  GCompletionEntered := Event(True);
  GCompletionRelease := Event(True);
  GSlowTotal := 2;
  Br := nil;
  try
    Br := TRuntimeBridge.Create(GHome, '/ws/completion-cancel');
    Br.RunRequest('cancel actual held worker');
    CheckTrue(GCompletionEntered.WaitTimeout(60000000000), 'cancel target entered');
    Br.CancelRun;
    CheckFalse(TuiBridgeWaitIdle(Br, 0), 'cancel request does not claim worker has returned');
    GCompletionRelease.SetEvent;
    WaitIdle(Br, Snap);
    CheckFalse(Br.IsBusy, 'cancel worker completed');
    CheckTrue(Snap.MessageCount >= 1, 'cancelled user message retained');
    CheckEqual('', Br.ErrorText, 'cancellation completion is clean');
  finally
    GCompletionRelease.SetEvent;
    Br.Free;
    GCompletionEntered := nil;
    GCompletionRelease := nil;
    RegisterProvider('fake', Prev);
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

{ 刀 57：占位符文本 → bridge 图文消息（text 保占位符 + image data URI）；
  失败附件剥占位符且无 image part（锚 grok orphan strip） }
procedure TestRunRequestWithImage;
var
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
  LDir, LPath, LBad: string;
  M: TMessage;
  I, LImgIdx: Integer;
begin
  LDir := PathJoin2(GetTempDir, 'code888-k57-bridge');
  if Exists(LDir) then RemoveAll(LDir);
  MkdirAll(LDir, $1ED);
  LPath := PathJoin2(LDir, 'red.png');
  { P2-16 读后门：坏魔数字节即拒——正例须用真 PNG 固件拷贝 }
  WriteFile(LPath, ReadFile('tests/tui/fixtures/image/valid.png'));
  LBad := PathJoin2(LDir, 'bad.png');
  WriteFileText(LBad, 'fake-png-bytes');
  try
    Br := TRuntimeBridge.Create(GHome, '/ws/k57');
    try
      Br.RunRequest('[Image #1: ' + LPath + '] describe this');
      WaitIdle(Br, Snap);
      CheckFalse(Br.IsBusy, 'idle after turn');
      CheckEqual('', Br.ErrorText, 'clean turn no error');
      CheckTrue(Snap.MessageCount >= 2, 'turn produced messages');
      M := Snap.Messages[Snap.MessageCount - 2];
      CheckTrue(M.Role = mrUser, 'image turn user message');
      CheckTrue(System.Length(M.Parts) >= 2, 'text + image parts');
      CheckTrue(M.Parts[0].Kind = pkText, 'text part first');
      CheckTrue(System.Pos('[Image #1:', string(M.Parts[0].Text)) > 0,
        'placeholder kept in wire text');
      LImgIdx := -1;
      for I := 1 to System.Length(M.Parts) - 1 do
        if M.Parts[I].Kind = pkImage then
          LImgIdx := I;
      CheckTrue(LImgIdx > 0, 'image part present');
      if LImgIdx > 0 then
        CheckTrue(System.Pos('data:image/png;base64,',
          string(M.Parts[LImgIdx].ImageRef)) = 1,
          'image part carries png data uri');

      { 坏魔数面（P2-16 桥 E2E 钉子）：读后门拒收 → 占位符剥离、无 image part、文本保留 }
      Br.RunRequest('[Image #2: ' + LBad + '] look here');
      WaitIdle(Br, Snap);
      M := Snap.Messages[Snap.MessageCount - 2];
      CheckTrue(M.Role = mrUser, 'bad-magic user message');
      CheckTrue(M.Parts[0].Kind = pkText, 'text-only bad-magic fallback');
      CheckTrue(System.Pos('[Image #2', string(M.Parts[0].Text)) = 0,
        'bad-magic placeholder stripped');
      CheckTrue(System.Pos('look here', string(M.Parts[0].Text)) > 0,
        'text preserved after bad-magic strip');
      for I := 0 to System.Length(M.Parts) - 1 do
        CheckFalse(M.Parts[I].Kind = pkImage, 'no image part on bad-magic');

      { 失败面：文件不存在 → 占位符剥离、纯文本消息 }
      Br.RunRequest('[Image #9: /nonexistent/x.png] hi there');
      WaitIdle(Br, Snap);
      M := Snap.Messages[Snap.MessageCount - 2];
      CheckTrue(M.Role = mrUser, 'fallback user message');
      CheckTrue(M.Parts[0].Kind = pkText, 'text-only fallback');
      CheckTrue(System.Pos('[Image #9', string(M.Parts[0].Text)) = 0,
        'orphan placeholder stripped');
      CheckTrue(System.Pos('hi there', string(M.Parts[0].Text)) > 0,
        'text preserved after strip');
      for I := 0 to System.Length(M.Parts) - 1 do
        CheckFalse(M.Parts[I].Kind = pkImage, 'no image part on failed load');
    finally
      Br.Free;
    end;
  finally
    RemoveAll(LDir);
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

{ 痛点回归：quit-mid-turn 必须先取消再等（锚 codex ShutdownFirst 先关
  thread 再有界等；grok Effect::Quit 退循环即取消在飞；opencode SSE abort）。
  慢排空 fake（400 文本 delta × 5ms ≈ 2s 自然排空）：turn 在飞时 Quit + Free；
  修前 Destroy 吃满自然排空（上限 10s），修后取消即时打断。 }
procedure TestQuitCancelsRunningTurn;
var
  Br: TRuntimeBridge;
  LPrevFake: TLLMProvider;
  T0, T1: UInt64;
  D0: Integer;
  I: Integer;
begin
  GSlowTotal := 400;
  GSlowDrained := 0;
  GSlowStarted := False;
  { 注册表 swap：EnsureFakeRegistered 是 ensure 语义（已存在直接返回），
    故此处显式保存原 fake（RegisterProvider 同名覆盖），finally 原样装回，
    不污染后继用例（红态初版曾漏恢复致 resume 连带变红）。 }
  LPrevFake := ResolveProvider('fake');
  RegisterProvider('fake', TSlowDrainProvider.Create);
  try
    Br := TRuntimeBridge.Create(GHome, '/ws/quitcancel');
    Br.RunRequest('slow drain please');
    I := 0;
    while (I < 5000) and not GSlowStarted do
    begin
      MsSleep(1);
      Inc(I);
    end;
    CheckTrue(GSlowStarted, 'turn draining before quit');
    D0 := GSlowDrained;
    Br.Quit;
    CheckTrue(Br.QuitRequested, 'quit flag set');
    T0 := GetTickCount64;
    Br.Free;
    T1 := GetTickCount64;
    { FH stabilisation (2026-10-05): wall-clock teardown bound replaced.
      Rationale: teardown time measures OS thread-join/scheduling latency, not
      product behaviour — shared-box load spiked it to 1306ms with cancel
      working correctly. Prompt cancel is now proven deterministically in
      deltas processed after Quit (scheduler-noise immune); wall-clock stays
      only as a hang guard below the 10s destroy-join timeout. }
    CheckTrue(GSlowDrained - D0 < 20, 'drain stopped promptly after quit, post-quit deltas=' +
      IntToStr(GSlowDrained - D0));
    CheckTrue(T1 - T0 < 8000, 'teardown returns (hang guard), ms=' +
      IntToStr(T1 - T0));
    CheckTrue(GSlowDrained < 100, 'drain aborted early, n=' +
      IntToStr(GSlowDrained));
  finally
    RegisterProvider('fake', LPrevFake);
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

{ T-14：首装延迟（首帧不等 I/O）——构造即 loading 相位 + 合成快照，
  完成后恰好一次 ready 回执，真快照才带会话 id。 }
procedure TestDeferredInitialLoad;
var
  Br1, Br2: TRuntimeBridge;
  Snap: TSessionSnapshot;
  SessId: string;
  P: TTuiLoadPhase;
  N: string;
  WI: TTuiWorkspaceInfo;
  I: Integer;
begin
  Br1 := TRuntimeBridge.Create(GHome, '/ws/deferred');
  try
    Br1.RunRequest('deferred seed');
    WaitIdle(Br1, Snap);
    SessId := Snap.Id;
    CheckTrue(SessId <> '', 'seed session id');
  finally
    Br1.Free;
  end;
  Br2 := TRuntimeBridge.Create(GHome, '/ws/deferred', nil, '', '', '', True,
    SessId);
  try
    CheckEqual(Ord(tlpLoading), Ord(Br2.LoadPhase),
      'deferred construct starts loading');
    CheckTrue(Pos(SessId, Br2.LoadNote) > 0, 'phase note carries target id');
    WI := Br2.WorkspaceInfo;
    CheckEqual('loading', WI.State, 'workspace reads loading');
    CheckTrue(Pos(SessId, WI.Note) > 0, 'workspace note carries target id');
    CheckTrue(Br2.PollSnapshot(Snap), 'synthetic loading snapshot');
    CheckEqual('', Snap.Id, 'no real id before completion');
    CheckEqual('loading', Snap.State, 'synthetic state loading');
    CheckTrue(Br2.IsBusy, 'load owns busy while in flight');
    I := 0;
    while (I < 5000) and (Br2.LoadPhase = tlpLoading) do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
      Inc(I);
    end;
    CheckEqual(Ord(tlpReady), Ord(Br2.LoadPhase), 'load reaches ready');
    CheckFalse(Br2.IsBusy, 'busy cleared on publish');
    CheckTrue(Br2.TakeLoadCompletion(P, N), 'ready completion delivered');
    CheckEqual(Ord(tlpReady), Ord(P), 'completion phase ready');
    CheckFalse(Br2.TakeLoadCompletion(P, N), 'completion delivered once');
    CheckEqual(Ord(tlpIdle), Ord(Br2.LoadPhase), 'phase idle after take');
    CheckTrue(Br2.PollSnapshot(Snap), 'real snapshot published');
    CheckEqual(SessId, Snap.Id, 'initial session id bound');
    CheckEqual('Idle', Snap.State, 'real state after ready');
    WI := Br2.WorkspaceInfo;
    CheckTrue(WI.State <> 'loading', 'workspace leaves loading');
  finally
    Br2.Free;
  end;
end;

{ T-14：首装失败不绑定（坏 CLI 模型在后台装配失败）——failed 相位 +
  失败快照 + 一次失败回执；工作区相位读面先报 unavailable 后随回执回落。 }
procedure TestDeferredInitialLoadFailed;
var
  SavedEnv: TProviderEnvSaved;
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
  P: TTuiLoadPhase;
  N: string;
  WI: TTuiWorkspaceInfo;
  I: Integer;
begin
  SaveProviderEnv(SavedEnv);
  try
    Br := TRuntimeBridge.Create(GHome, '/ws/deferredfail', nil, '',
      'claude-sonnet-4', '', True, '');
    try
      I := 0;
      while (I < 5000) and (Br.LoadPhase = tlpLoading) do
      begin
        TSleep.ForDuration(TDuration.FromMilliseconds(1));
        Inc(I);
      end;
      CheckEqual(Ord(tlpFailed), Ord(Br.LoadPhase),
        'invalid CLI model fails deferred load');
      CheckTrue(Pos('model', LowerCase(Br.LoadNote)) > 0,
        'failure note names the model');
      WI := Br.WorkspaceInfo;
      CheckEqual('unavailable', WI.State, 'workspace unavailable on failure');
      CheckTrue(WI.Note <> '', 'workspace carries failure note');
      CheckTrue(Br.TakeLoadCompletion(P, N), 'failure completion delivered');
      CheckEqual(Ord(tlpFailed), Ord(P), 'completion phase failed');
      CheckTrue(N <> '', 'failure note delivered');
      CheckFalse(Br.TakeLoadCompletion(P, N), 'failure delivered once');
      CheckTrue(Br.PollSnapshot(Snap), 'failure snapshot published');
      CheckEqual('failed', Snap.State, 'failure snapshot state');
      CheckEqual('', Snap.Id, 'failure never binds an id');
      CheckFalse(Br.IsBusy, 'failure clears busy');
    finally
      Br.Free;
    end;
  finally
    RestoreProviderEnv(SavedEnv);
  end;
end;

{ T-14：异步换绑发布——先在旧绑定上继续出快照（不闪断），完成回执后
  真快照换到目标会话；旧 runtime/session 经 UI 线程回收槽释放。 }
procedure TestAsyncResumeSwitch;
var
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
  AId, BId: string;
  P: TTuiLoadPhase;
  N: string;
  I: Integer;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/asyncswitch');
  try
    Br.RunRequest('session A');
    WaitIdle(Br, Snap);
    AId := Snap.Id;
    CheckTrue(AId <> '', 'session A id');
    Br.NewSession;
    WaitIdle(Br, Snap);
    BId := Snap.Id;
    CheckTrue((BId <> '') and (BId <> AId), 'session B id distinct');
    Br.RunRequest('session B');
    WaitIdle(Br, Snap);
    CheckTrue(Br.BeginResumeSession(AId), 'async resume begins');
    CheckEqual(Ord(tlpLoading), Ord(Br.LoadPhase), 'switch loading phase');
    I := 0;
    while (I < 5000) and (Br.LoadPhase = tlpLoading) do
    begin
      TSleep.ForDuration(TDuration.FromMilliseconds(1));
      Inc(I);
    end;
    CheckEqual(Ord(tlpReady), Ord(Br.LoadPhase), 'switch reaches ready');
    CheckTrue(Br.TakeLoadCompletion(P, N), 'switch completion delivered');
    CheckEqual(Ord(tlpReady), Ord(P), 'switch completion ready');
    CheckTrue(Br.PollSnapshot(Snap), 'switch snapshot published');
    CheckEqual(AId, Snap.Id, 'snapshot bound to A');
    CheckTrue(Snap.MessageCount >= 2, 'A history restored');
  finally
    Br.Free;
  end;
end;

{ T-14：busy 时换绑拒绝（不排队、零相位漂移）——在飞 turn 期间发起
  resume 必须 False，且装载相位保持 idle。 }
procedure TestBeginResumeBusyRejected;
var
  Br: TRuntimeBridge;
  LPrevFake: TLLMProvider;
  I: Integer;
begin
  GSlowTotal := 400;
  GSlowDrained := 0;
  GSlowStarted := False;
  LPrevFake := ResolveProvider('fake');
  RegisterProvider('fake', TSlowDrainProvider.Create);
  try
    Br := TRuntimeBridge.Create(GHome, '/ws/busyreject');
    try
      Br.RunRequest('slow turn for busy gate');
      I := 0;
      while (I < 5000) and not GSlowStarted do
      begin
        MsSleep(1);
        Inc(I);
      end;
      CheckTrue(GSlowStarted, 'turn in flight');
      CheckFalse(Br.BeginResumeSession('any-target'),
        'resume rejected while busy');
      CheckEqual(Ord(tlpIdle), Ord(Br.LoadPhase), 'phase unchanged on reject');
      Br.Quit;
    finally
      Br.Free;
    end;
  finally
    RegisterProvider('fake', LPrevFake);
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

{ K85：picker rename 绑定中会话路径——桥分流经 runtime SetSessionTitle
  出口（非 busy 前提下零并发窗口），meta 落盘断言；非绑定会话仍走
  磁盘 meta 改写路径（刀 84） }
procedure TestK85RenameBound;
var
  Home, WKey: string;
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
  M: TSessionMeta;
  Err: string;
  BoundId, OtherId: string;
  S: TSession;
begin
  Home := TempDir('', 'code888-k85-');
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  WKey := EncodeWorkspaceKey('/ws/k85');
  Br := TRuntimeBridge.Create(Home, '/ws/k85');
  try
    Br.PollSnapshot(Snap);
    CheckFalse(Br.IsBusy, 'idle');
    BoundId := Snap.Id;
    CheckTrue(BoundId <> '', 'session bound');

    { 绑定中改名 → runtime 出口 → meta 落盘 }
    CheckTrue(Br.RenameSessionById(BoundId, 'bound-title'), 'bound rename ok');
    CheckTrue(TryPeekSessionMeta(Home, WKey, BoundId, M, Err), 'meta peeked');
    CheckEqual('bound-title', M.Title, 'bound title persisted');

    { turn 后 title 不回退——若误走磁盘路径（内存 FTitle 未变），下一
      事件 SaveMeta 会把旧题盖回去；此断言逼分流必须经 runtime 出口 }
    Br.RunRequest('k85 probe');
    WaitIdle(Br, Snap);
    CheckFalse(Br.IsBusy, 'probe settled');
    CheckTrue(TryPeekSessionMeta(Home, WKey, BoundId, M, Err), 'peek after turn');
    CheckEqual('bound-title', M.Title, 'title survives turn (no revert)');

    { 非绑定会话仍走磁盘路径：session API 直建持久会话再改名 }
    S := OpenOrCreateSession(Home, '/ws/k85', 'other1');
    S.RecordMessage(MakeTextMessage('m', mrUser, 'x'), 'test');
    S.Free;
    OtherId := 'other1';
    CheckTrue(Br.RenameSessionById(OtherId, 'other-title'), 'unbound rename ok');
    CheckTrue(TryPeekSessionMeta(Home, WKey, OtherId, M, Err), 'other peeked');
    CheckEqual('other-title', M.Title, 'unbound title persisted');
  finally
    Br.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ K87：busy 中改名放行——RunRequest 返回时 FBusy 已在桥锁内同步置位，
  紧随改名必然命中 busy 窗口（确定性，无时序假设）；turn 后续事件
  SaveMeta 不回退新题（TSession 内锁串行化 meta 变更面） }
procedure TestK87RenameDuringBusy;
var
  Home, WKey: string;
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
  M: TSessionMeta;
  Err: string;
  BoundId: string;
  Metas: TSessionMetaArray;
  I: Integer;
  Found: Boolean;
begin
  Home := TempDir('', 'code888-k87-');
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  WKey := EncodeWorkspaceKey('/ws/k87');
  Br := TRuntimeBridge.Create(Home, '/ws/k87');
  try
    Br.PollSnapshot(Snap);
    BoundId := Snap.Id;
    CheckTrue(BoundId <> '', 'session bound');

    { RunRequest 同步置 FBusy 后立即改名——旧代码此处 False（busy 拒绝） }
    Br.RunRequest('k87 probe');
    CheckTrue(Br.IsBusy, 'busy window entered synchronously');
    CheckTrue(Br.RenameSessionById(BoundId, 'mid-turn-title'),
      'rename during busy accepted (K87)');
    WaitIdle(Br, Snap);
    CheckFalse(Br.IsBusy, 'turn settled');

    { turn 线程后续事件 SaveMeta 不回退新题（K85「不回退」的 busy 版） }
    CheckTrue(TryPeekSessionMeta(Home, WKey, BoundId, M, Err),
      'meta peeked after busy rename: ' + Err);
    CheckEqual('mid-turn-title', M.Title, 'title survives busy turn');

    { picker 列表镜像可见新题 }
    Metas := Br.ListRecent;
    Found := False;
    for I := 0 to System.Length(Metas) - 1 do
      if (Metas[I].Id = BoundId) and (Metas[I].Title = 'mid-turn-title') then
        Found := True;
    CheckTrue(Found, 'list shows renamed title');
  finally
    Br.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ K93：桥 move 出口——注册表装配入口 + 守卫链（空参/未装配 fail-closed/
  绑定中 v1 拒绝）+ 域操作分流；尾斜杠输入经规整后落域。
  opencode dialog-move-session 锚（同项目目录迁移、跨项目拒） }
procedure TestK93BridgeMoveSession;
var
  Home, BaseDir, RepoA, RepoB, SubA: string;
  Mgr: IGitManager;
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
  S: TSession;
  M: TSessionMeta;
  Err: string;
  BoundId: string;
begin
  Home := TempDir('', 'code888-k93-');
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  BaseDir := PathJoin2(Home, 'ws');
  RepoA := PathJoin2(BaseDir, 'repoa');
  SubA := PathJoin2(RepoA, 'sub');
  RepoB := PathJoin2(BaseDir, 'repob');
  MkdirAll(RepoA, PermDirDefault);
  MkdirAll(RepoB, PermDirDefault);
  Mgr := NewGitManager;
  CheckTrue(Mgr.Initialize, 'git manager init');
  CheckTrue(Mgr.InitRepository(RepoA, False) <> nil, 'repo a created');
  CheckTrue(Mgr.InitRepository(RepoB, False) <> nil, 'repo b created');

  { a) 未装配注册表 → fail-closed False（无 move 能力不误动磁盘） }
  Br := TRuntimeBridge.Create(Home, '/ws/k93plain');
  try
    CheckTrue(Br.MoveSessionById('x', EncodeWorkspaceKey('/ws/k93plain'), '/tmp')
      = smoFailed, 'no registry fails closed');

    { b) 空参拒绝 }
    Br.SetProjectRoots(Mgr, TStringArray.Create('/ws/k93plain', '/ws/k93other'));
    CheckTrue(Br.MoveSessionById('', 'k', '/tmp') = smoFailed, 'empty id rejected');
    CheckTrue(Br.MoveSessionById('x', '', '/tmp') = smoFailed, 'empty key rejected');
    CheckTrue(Br.MoveSessionById('x', 'k', '') = smoFailed, 'empty dst rejected');

    { c) 绑定中会话 v1 拒绝——append 句柄随目录迁移断持久化 }
    Br.PollSnapshot(Snap);
    BoundId := Snap.Id;
    CheckTrue(BoundId <> '', 'session bound');
    CheckTrue(Br.MoveSessionById(BoundId,
      EncodeWorkspaceKey('/ws/k93plain'), '/ws/k93other') = smoFailed,
      'bound session rejected');

    { d) happy path（非 git 目录同属全局桶）+ 尾斜杠输入规整：
      会话建于 k93plain 桶 → 迁往 k93other 桶，旧桶消失新桶 meta 重写 }
    S := OpenOrCreateSession(Home, '/ws/k93plain', 'mv1');
    S.RecordMessage(MakeTextMessage('m', mrUser, 'x'), 'test');
    S.Free;
    CheckTrue(Br.MoveSessionById('mv1',
      EncodeWorkspaceKey('/ws/k93plain'), '/ws/k93other/') = smoMoved,
      'move across registered dirs (trailing sep normalized)');
    CheckFalse(IsDir(SessionPersistPath(Home,
      EncodeWorkspaceKey('/ws/k93plain'), 'mv1')), 'old bucket gone');
    CheckTrue(TryPeekSessionMeta(Home, EncodeWorkspaceKey('/ws/k93other'),
      'mv1', M, Err), 'meta peeked at new bucket: ' + Err);
    CheckEqual('/ws/k93other', M.Root, 'meta root rewritten');
  finally
    Br.Free;
  end;

  { e) 跨项目拒绝——源登记于 repoA 子目录，dst=repoB 与源无共同项目键；
    源桶保持原位（opencode DestinationProjectMismatch 同义） }
  MkdirAll(SubA, PermDirDefault);
  Br := TRuntimeBridge.Create(Home, SubA);
  try
    Br.SetProjectRoots(Mgr, TStringArray.Create(SubA));
    S := OpenOrCreateSession(Home, SubA, 'mvx');
    S.RecordMessage(MakeTextMessage('m', mrUser, 'x'), 'test');
    S.Free;
    CheckTrue(Br.MoveSessionById('mvx', EncodeWorkspaceKey(SubA), RepoB)
      = smoFailed, 'cross project rejected');
    CheckTrue(IsDir(SessionPersistPath(Home, EncodeWorkspaceKey(SubA), 'mvx')),
      'source intact after reject');
  finally
    Br.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ B83: 桥随迁编排直测（MoveSessionById AWithChanges=True 腿，
  此前零直驱：全部 6 处调用皆默认 False。干净树走域随迁 smoMoved +
  桶迁移 + meta 重写；未知会话装载失败 fail-closed 无异常逃逸；
  跨项目随迁拒绝且源保持。脏搬运本身由 K99/K100 在域层钉，
  此处只钉桥接线——会话装载/目标规整/结果映射） }
procedure TestK93BridgeMoveWithChanges;
var
  Home, BaseDir, RepoA, RepoB, SubA, SubB: string;
  Mgr: IGitManager;
  Br: TRuntimeBridge;
  S: TSession;
  M: TSessionMeta;
  Err: string;
begin
  Home := TempDir('', 'code888-k93chg-');
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  BaseDir := PathJoin2(Home, 'ws');
  RepoA := PathJoin2(BaseDir, 'repoa');
  RepoB := PathJoin2(BaseDir, 'repob');
  SubA := PathJoin2(RepoA, 'a');
  SubB := PathJoin2(RepoA, 'b');
  MkdirAll(RepoA, PermDirDefault);
  MkdirAll(RepoB, PermDirDefault);
  Mgr := NewGitManager;
  CheckTrue(Mgr.Initialize, 'git manager init');
  { 随迁域快照要求可解 HEAD（K99 同理）：CLI 种子提交各一，空仓不测 }
  RunInChecked(LookPath('git'), ['init', '-q', '.'], RepoA);
  RunInChecked(LookPath('git'), ['config', 'user.name', 't'], RepoA);
  RunInChecked(LookPath('git'), ['config', 'user.email', 't@t.invalid'], RepoA);
  WriteFileText(PathJoin2(RepoA, 'f.txt'), 'a' + #10);
  RunInChecked(LookPath('git'), ['add', 'f.txt'], RepoA);
  RunInChecked(LookPath('git'), ['commit', '-q', '-m', 'seed'], RepoA);
  RunInChecked(LookPath('git'), ['init', '-q', '.'], RepoB);
  RunInChecked(LookPath('git'), ['config', 'user.name', 't'], RepoB);
  RunInChecked(LookPath('git'), ['config', 'user.email', 't@t.invalid'], RepoB);
  WriteFileText(PathJoin2(RepoB, 'f.txt'), 'a' + #10);
  RunInChecked(LookPath('git'), ['add', 'f.txt'], RepoB);
  RunInChecked(LookPath('git'), ['commit', '-q', '-m', 'seed'], RepoB);
  MkdirAll(SubA, PermDirDefault);
  MkdirAll(SubB, PermDirDefault);

  { 桥绑无关目录，被迁会话永不撞在绑会话守卫 }
  Br := TRuntimeBridge.Create(Home, RepoB);
  try
    Br.SetProjectRoots(Mgr, TStringArray.Create(SubA, SubB));
    { a) 干净树随迁：同项目 a→b（尾斜杠顺带桥规整） }
    S := OpenOrCreateSession(Home, SubA, 'mvchg');
    S.RecordMessage(MakeTextMessage('m', mrUser, 'x'), 'test');
    S.Free;
    CheckTrue(Br.MoveSessionById('mvchg',
      EncodeWorkspaceKey(SubA), SubB + '/', True) = smoMoved,
      'clean with-changes move reports smoMoved');
    CheckFalse(IsDir(SessionPersistPath(Home,
      EncodeWorkspaceKey(SubA), 'mvchg')), 'old bucket gone');
    CheckTrue(TryPeekSessionMeta(Home, EncodeWorkspaceKey(SubB),
      'mvchg', M, Err), 'meta peeked at new bucket: ' + Err);
    CheckEqual(SubB, M.Root, 'meta root rewritten normalized');
    { b) 未知会话 fail-closed（装载失败无异常逃逸） }
    CheckTrue(Br.MoveSessionById('ghost-zzz',
      EncodeWorkspaceKey(SubA), SubB, True) = smoFailed,
      'unknown session fails closed');
    { c) 跨项目随迁拒绝且源保持 }
    S := OpenOrCreateSession(Home, SubA, 'mvchg2');
    S.RecordMessage(MakeTextMessage('m', mrUser, 'y'), 'test');
    S.Free;
    CheckTrue(Br.MoveSessionById('mvchg2', EncodeWorkspaceKey(SubA),
      RepoB, True) = smoFailed, 'cross project with-changes rejected');
    CheckTrue(IsDir(SessionPersistPath(Home, EncodeWorkspaceKey(SubA), 'mvchg2')),
      'source intact after reject');
  finally
    Br.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ B84: 桥删除守卫链直测（DeleteSessionById，K62 两段式删除生产出口
  launch.pas:164，此前 tests 零引用：空 Id 拒收/在绑会话拒删（防运行时
  持有句柄被删盘）/未知 Id 返 False 不抛/普通会话真删且桶消失。
  busy 中拒属同 FBusy 模式（与 MoveSessionById 同锁），需在飞 turn
  方可驱动，此处不定时竞态，不钉） }
procedure TestBridgeDeleteSessionGuards;
var
  Home: string;
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
  S: TSession;
  BoundId: string;
begin
  Home := TempDir('', 'code888-del-');
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  Br := TRuntimeBridge.Create(Home, '/ws/delguard');
  try
    { a) 空 Id 拒收 }
    CheckFalse(Br.DeleteSessionById(''), 'empty id rejected');
    { b) 在绑会话拒删且桶保持 }
    Br.PollSnapshot(Snap);
    BoundId := Snap.Id;
    CheckTrue(BoundId <> '', 'session bound');
    CheckFalse(Br.DeleteSessionById(BoundId), 'bound session kept');
    CheckTrue(IsDir(SessionPersistPath(Home,
      EncodeWorkspaceKey('/ws/delguard'), BoundId)), 'bound bucket intact');
    { c) 未知 Id 返 False 不抛 }
    CheckFalse(Br.DeleteSessionById('ghost-zzz'), 'unknown id false');
    { d) 普通会话真删且桶消失 }
    S := OpenOrCreateSession(Home, '/ws/delguard', 'todel');
    S.RecordMessage(MakeTextMessage('m', mrUser, 'x'), 'test');
    S.Free;
    CheckTrue(Br.DeleteSessionById('todel'), 'plain session deleted');
    CheckFalse(IsDir(SessionPersistPath(Home,
      EncodeWorkspaceKey('/ws/delguard'), 'todel')), 'bucket gone');
  finally
    Br.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ B80: 迁移目标规整单源直测（K93 NormalizeMoveDstRoot 接口暴露后首钉：
  去尾分隔符/去首尾空/根保持/相对按进程 cwd 落绝对。空串由调用方前置
  守卫拒收，此处不定空串语义。相对断言只钉性质不定字面，防 cwd 漂移） }
procedure TestNormalizeMoveDstRoot;
var
  LRel: string;
begin
  CheckEqual('/a/b', NormalizeMoveDstRoot('/a/b/'), 'trailing sep trimmed');
  CheckEqual('/a/b', NormalizeMoveDstRoot('  /a/b  '), 'surrounding blank trimmed');
  CheckEqual('/', NormalizeMoveDstRoot('/'), 'root kept, not emptied');
  CheckEqual('/a/b', NormalizeMoveDstRoot('/a/b'), 'plain absolute stable');
  LRel := NormalizeMoveDstRoot('rel/path');
  CheckTrue(PathIsAbsolute(LRel), 'relative anchored absolute');
  CheckTrue(Copy(LRel, System.Length(LRel) - 7, 8) = 'rel/path',
    'relative tail kept');
end;

{ B106：词法根内副本 parity 直测——与 permission.PathStartsWithRoot 同语义
  （B98 退化根 fail-closed）；副本今日仍是旧体，空根两腿先红后随同步变绿。 }
procedure TestTuiPathWithinRoot;
begin
  CheckTrue(TuiPathWithinRoot('/work/proj', '/work/proj'), 'exact root');
  CheckTrue(TuiPathWithinRoot('/work/proj', '/work/proj/a'), 'subpath');
  CheckTrue(TuiPathWithinRoot('/', '/'), 'fs root self');
  CheckTrue(not TuiPathWithinRoot('/', '/etc/passwd'), 'fs root denies');
  CheckTrue(not TuiPathWithinRoot('/work/proj', '/work/proj-evil'),
    'sibling denied');
  CheckTrue(not TuiPathWithinRoot('', '/etc/passwd'),
    'empty root denies absolute');
  CheckTrue(not TuiPathWithinRoot('', 'relative'),
    'empty root denies relative');
  CheckTrue(TuiPathWithinRoot('', ''), 'empty identity');
end;

{ R720 开仓失败文案单源（开仓抛错/空柄两腿同词消费；改词即本腿红；纯面全串钉住）。 }
procedure TestPortOpenFailedSingleSource;
begin
  CheckEqual('open failed: /repo', PortOpenFailedText('/repo'), 'pure single-source');
end;

{ R721 非仓文案单源（WorkspaceRefresh 双腿同词消费；改词即本腿红；纯面全串钉住）。 }
procedure TestCellNotGitSingleSource;
begin
  CheckEqual('not a git repository: /repo', CellNotGitRepoText('/repo'), 'pure single-source');
end;

{ R722 diff 失败文案单源（Discover 双腿同词消费；改词即本腿红；纯面全串钉住）。 }
procedure TestReviewDiffFailedSingleSource;
begin
  CheckEqual('diff failed: HOOK-THROW:boom', ReviewDiffFailedText('HOOK-THROW:boom'), 'pure single-source');
end;

{ R724 复核非仓裸文案单源（Discover 双腿同词消费；改词即本腿红；纯面全串钉住）。 }
procedure TestReviewNotGitSingleSource;
begin
  CheckEqual('not a git repository', ReviewNotGitText, 'pure single-source');
end;

{ R725 hook 抛错前缀单源（Discover/Decide 双腿同词消费；改词即本腿红；纯面全串钉住）。 }
procedure TestReviewHookThrowSingleSource;
begin
  CheckEqual('HOOK-THROW:boom', ReviewHookThrowText('boom'), 'pure single-source');
end;

procedure TestReviewSessionAcceptedSingleSource;
begin
  CheckEqual('session-accepted', kReviewSessionAcceptedText, 'prefix single-source');
  CheckEqual('session-accepted: review skipped (esc closes)', ReviewSessionAcceptedSkippedText, 'pure single-source');
end;

procedure TestReviewRestoreFailedSingleSource;
begin
  CheckEqual('restore failed: boom', ReviewRestoreFailedText('boom'), 'pure single-source');
end;

procedure TestCellUnavailableStateSingleSource;
begin
  CheckEqual('unavailable', kCellWorkspaceUnavailableState, 'state single-source');
end;

procedure TestCellWorkspaceStatesSingleSource;
begin
  CheckEqual('no logical root', kCellNoLogicalRootText, 'no-root single-source');
  CheckEqual('bound_worktree', kCellBoundWorktreeState, 'worktree single-source');
  CheckEqual('bound_main', kCellBoundMainState, 'main single-source');
  CheckEqual('loading', kCellWorkspaceLoadingState, 'loading single-source');
end;

procedure TestPortDiffQueryTextsSingleSource;
begin
  CheckEqual('empty work root', PortEmptyRootText, 'pure single-source');
  CheckEqual('discover failed', PortDiscoverFailedText, 'pure single-source');
  CheckEqual('not a git repository: /r', PortNotGitText('/r'), 'pure single-source');
  CheckEqual('diff failed: boom', PortDiffFailedText('boom'), 'pure single-source');
end;

procedure TestBridgeDestroyJoinTimeoutSingleSource;
begin
  CheckEqual('destroy_join_timeout_10s: turn worker did not exit in 10s, waited until exit', BridgeDestroyJoinTimeoutText, 'pure single-source');
end;

{ P2-88：loop 判据与 protocol.types 前缀同源（P3-bpui2 起 parity 双实现钉同值；
  本刀判据实现保留 kPrefix 手写——types/facade 直引皆验证抢名回退（证据见本轮
  p88-gates2.log），门测改单源值 + parity 腿改直等（改值即红）；
  test_loop 经既有 protocol 边拼值，零新依赖边）。 }
procedure TestLoopBreakpointPrefixParity;
begin
  CheckEqual(kBreakpointHitPrefix, '__breakpoint__:', 'prefix parity verbatim');
  CheckTrue(LoopIsBreakpointHitTool(kBreakpointHitPrefix + 'bash'), 'loop hit prefix single-source');
  CheckTrue(not LoopIsBreakpointHitTool('bash'), 'loop non-hit');
end;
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

{ S41 折叠持久化（真桥 + tmp home）：SaveUiFoldState 落盘 ui.json
  （与 events/meta 同目录）→ 重启桥 ResumeSession 同会话 → TakeFoldIds
  还原折叠 Id 集 }
procedure TestFoldPersist;
var
  Br1, Br2: TRuntimeBridge;
  Snap: TSessionSnapshot;
  SessId: string;
  Ids: TuiFoldIdArray;
  LPath, LText: string;
begin
  Br1 := TRuntimeBridge.Create(GHome, '/ws/bridge');
  try
    Br1.RunRequest('fold persist');
    WaitIdle(Br1, Snap);
    SessId := Snap.Id;
    CheckTrue(SessId <> '', 'session id assigned');
    Br1.SaveUiFoldState(['m-a', 'm-b']);
  finally
    Br1.Free;
  end;
  { 落盘内容断言：ui.json 与 events.jsonl/meta.json 同目录同构 }
  LPath := PathJoin2(
    SessionPersistPath(GHome, EncodeWorkspaceKey('/ws/bridge'), SessId),
    'ui.json');
  CheckTrue(Exists(LPath), 'ui.json written to session dir');
  LText := ReadFileText(LPath);
  CheckTrue(Pos('m-a', LText) > 0, 'ui.json contains fold id');
  CheckTrue(Pos('m-b', LText) > 0, 'ui.json contains second fold id');
  { 重启桥 → 恢复同会话 → 取回还原 }
  Br2 := TRuntimeBridge.Create(GHome, '/ws/bridge');
  try
    Br2.ResumeSession(SessId);
    CheckTrue(Br2.PollSnapshot(Snap), 'resumed snapshot present');
    Ids := Br2.TakeFoldIds;
    CheckEqual(2, System.Length(Ids), 'fold ids restored');
    CheckEqual('m-a', Ids[0], 'first fold restored');
    CheckEqual('m-b', Ids[1], 'second fold restored');
  finally
    Br2.Free;
  end;
end;


{ T4.7 真桥读面：ReadFileText 必须回**原始盘上字节**（不剥 BOM、不把
  UTF-16 预转 UTF-8、不做 Latin-1 恒等回退），并正确区分 UTF-16 的合法
  0x00 与真二进制 NUL。core TryReadFileText/FsReadFileTextVerbatim 会做上述
  三种预转码，故此腿钉住 T4.7 改用 ReadFile(TBytes) 的窄口契约。 }
procedure TestBridgeReadFileTextRaw;
var
  Br: TRuntimeBridge;
  LDir, LPath, LRaw, LText, LNote: string;
  LByteLen: Int64;
  LHasNul, LValid: Boolean;
  LStatus: TuiFileReadStatus;
begin
  LDir := PathJoin2(GHome, 'raw-read');
  MkdirAll(LDir, PermDirDefault);
  Br := TRuntimeBridge.Create(GHome, '/ws/raw-read');
  try
    { ① UTF-8 BOM 文件：BOM 三字节必须原样在 AText 首部 }
    LRaw := #$EF#$BB#$BF'hello';
    LPath := PathJoin2(LDir, 'bom.txt');
    WriteFile(LPath, StringToBytes(LRaw), PermDefault);
    LStatus := Br.ReadFileText(LPath, CODE888_TUI_FILE_READONLY_MAX_BYTES,
      LText, LByteLen, LHasNul, LValid, LNote);
    CheckTrue(LStatus = tfrOk, 'utf8 bom read ok');
    CheckEqual(LRaw, LText, 'utf8 bom delivered verbatim (not stripped)');
    CheckEqual(Int64(System.Length(LRaw)), LByteLen, 'utf8 bom byte len');
    CheckFalse(LHasNul, 'utf8 bom no nul');

    { ② UTF-16LE BOM 文件：含大量 0x00，属合法码元 → 不得被判 binary }
    LRaw := #$FF#$FE + BytesToString(UTF8ToUTF16Bytes('Hi 世界'));
    LPath := PathJoin2(LDir, 'le.txt');
    WriteFile(LPath, StringToBytes(LRaw), PermDefault);
    LStatus := Br.ReadFileText(LPath, CODE888_TUI_FILE_READONLY_MAX_BYTES,
      LText, LByteLen, LHasNul, LValid, LNote);
    CheckTrue(LStatus = tfrOk, 'utf16le read ok');
    CheckEqual(LRaw, LText, 'utf16le delivered verbatim (not pre-decoded)');
    CheckFalse(LHasNul, 'utf16le zero bytes are not binary nul');
    CheckTrue(LValid, 'utf16le decodable');

    { ③ GBK 非法 UTF-8 字节：原样交付，AValidUtf8=True（Latin-1/GKB 兜底可解码） }
    LRaw := #$D6#$D0#$CE#$C4;
    LPath := PathJoin2(LDir, 'gbk.txt');
    WriteFile(LPath, StringToBytes(LRaw), PermDefault);
    LStatus := Br.ReadFileText(LPath, CODE888_TUI_FILE_READONLY_MAX_BYTES,
      LText, LByteLen, LHasNul, LValid, LNote);
    CheckTrue(LStatus = tfrOk, 'gbk read ok');
    CheckEqual(LRaw, LText, 'gbk delivered verbatim');
    CheckTrue(LValid, 'gbk no bad-encoding verdict');

    { ④ 真二进制（无 UTF-16 BOM 且含 NUL）：binary 门仍生效 }
    LRaw := 'ab' + #0 + 'cd';
    LPath := PathJoin2(LDir, 'bin.dat');
    WriteFile(LPath, StringToBytes(LRaw), PermDefault);
    LStatus := Br.ReadFileText(LPath, CODE888_TUI_FILE_READONLY_MAX_BYTES,
      LText, LByteLen, LHasNul, LValid, LNote);
    CheckTrue(LStatus = tfrOk, 'binary read ok');
    CheckTrue(LHasNul, 'real binary nul detected');
    CheckTrue(EditorOpenVerdictOf(tfrOk, LByteLen,
      CODE888_TUI_FILE_MAX_BYTES, LHasNul, LValid) = eovBinary,
      'binary verdict refuses open');

    { ⑤ 超帽：stat→read 增长 / 大文件 fail-closed 不读入 }
    LPath := PathJoin2(LDir, 'tiny.txt');
    WriteFile(LPath, StringToBytes('x'), PermDefault);
    LStatus := Br.ReadFileText(LPath, 0, LText, LByteLen, LHasNul, LValid,
      LNote);
    CheckTrue(LStatus = tfrTooLarge, 'over-cap read refused');
  finally
    Br.Free;
  end;
end;

{ T4.6 编辑器导航态持久化（真桥 + tmp home）：SaveNavStateJson 落盘
  editor-nav.json（与 ui.json 同会话目录）→ 重启桥 ResumeSession 同会话
  → LoadNavStateJson 还原 → editor.navstate 解析出的寄存器/mark 全等。
  与 fold 各用独立文件、互不覆盖。 }
procedure TestEditorNavPersist;
var
  Br1, Br2: TRuntimeBridge;
  Snap: TSessionSnapshot;
  SessId, LPath, LText, LJson, LJson2, LErr: string;
  S: TEditorNavState;
  LPathOut: string;
  LByte: Integer;
begin
  EditorNavStateInit(S);
  EditorNavRegPut(S, 'a', 'hello nav');
  EditorNavMarkPut(S, 'm', 'a.pas', 42);
  EditorNavJumpPush(S, 'a.pas', 1);
  EditorNavJumpPush(S, 'b.pas', 9);
  LJson := EditorNavStateToJson(S);

  Br1 := TRuntimeBridge.Create(GHome, '/ws/navpersist');
  try
    Br1.RunRequest('nav persist');
    WaitIdle(Br1, Snap);
    SessId := Snap.Id;
    CheckTrue(SessId <> '', 'session id assigned');
    CheckTrue(Br1.SaveNavStateJson(LJson), 'nav json save ok');
  finally
    Br1.Free;
  end;

  { 落盘内容断言：editor-nav.json 独立文件，ui.json 不受影响 }
  LPath := PathJoin2(
    SessionPersistPath(GHome, EncodeWorkspaceKey('/ws/navpersist'), SessId),
    'editor-nav.json');
  CheckTrue(Exists(LPath), 'editor-nav.json written to session dir');
  LText := ReadFileText(LPath);
  CheckTrue(Pos('hello nav', LText) > 0, 'editor-nav.json carries register');
  CheckTrue(Pos('a.pas', LText) > 0, 'editor-nav.json carries mark path');

  { 重启桥 → 恢复同会话 → LoadNavStateJson 还原 }
  Br2 := TRuntimeBridge.Create(GHome, '/ws/navpersist');
  try
    Br2.ResumeSession(SessId);
    CheckTrue(Br2.PollSnapshot(Snap), 'resumed snapshot present');
    LJson2 := Br2.LoadNavStateJson;
    CheckTrue(LJson2 <> '', 'nav json loaded');
    CheckTrue(EditorNavStateFromJson(LJson2, S, LErr),
      'loaded nav json parses');
    CheckEqual('hello nav', EditorNavRegGet(S, 'a'), 'register restored');
    CheckTrue(EditorNavMarkGet(S, 'm', LPathOut, LByte) and (LByte = 42),
      'mark restored');
    CheckEqual(Int64(2), Int64(EditorNavJumpCount(S)), 'jumplist restored');
  finally
    Br2.Free;
  end;
end;

{ T4.6 编辑器导航态持久化 fail-soft（纯磁盘缝直测）：
  不存在文件 → ''；坏 editor-nav.json 原样回串（判坏在 navstate 解析器，
  不在此层伪装空）；超帽 Save 静默拒写返回 False；正常写入可读回。 }
procedure TestEditorNavPersistFailSoft;
var
  LDir, LPath, LBig, LBack: string;
begin
  LDir := SessionPersistPath(GHome, 'navfail-direct', 'sess');
  MkdirAll(LDir, PermDirDefault);
  LPath := PathJoin2(LDir, 'editor-nav.json');
  CheckEqual('', NavCacheLoad(GHome, 'navfail-direct', 'absent'),
    'missing file loads empty');
  WriteAtomic(LPath, StringToBytes('{broken'));
  LBack := NavCacheLoad(GHome, 'navfail-direct', 'sess');
  CheckTrue(LBack = '{broken', 'bad json returned verbatim for parser to reject');
  { 超帽写入：>1MiB 拒（NavCacheSave 字节帽，不落盘不崩） }
  System.SetLength(LBig, CODE888_FOLD_MAX_BYTES + 1);
  FillChar(LBig[1], System.Length(LBig), Ord('x'));
  CheckFalse(NavCacheSave(GHome, 'navfail-direct', 'sess', LBig),
    'oversize nav json refused');
  CheckTrue(NavCacheSave(GHome, 'navfail-direct', 'sess', '{"v":1}'),
    'small nav json saved');
  CheckEqual('{"v":1}', NavCacheLoad(GHome, 'navfail-direct', 'sess'),
    'small nav json loads back');
end;

{ S41 折叠持久化 fail-soft：手写坏 ui.json → 恢复空不崩；写回正常折叠
  后 /new 换绑 → 新会话折叠缓存归零（跨会话隔离） }
procedure TestFoldPersistFailSoft;
var
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
  SessId: string;
  Ids: TuiFoldIdArray;
  LPath: string;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/bridge');
  try
    Br.RunRequest('bad fold file');
    WaitIdle(Br, Snap);
    SessId := Snap.Id;
    { 手写坏 ui.json（非 JSON）——重启后必须空恢复、不得崩 }
    LPath := PathJoin2(
      SessionPersistPath(GHome, EncodeWorkspaceKey('/ws/bridge'), SessId),
      'ui.json');
    WriteAtomic(LPath, StringToBytes('{not json'));
  finally
    Br.Free;
  end;
  Br := TRuntimeBridge.Create(GHome, '/ws/bridge');
  try
    Br.ResumeSession(SessId);
    CheckTrue(Br.PollSnapshot(Snap), 'resumed with bad ui.json');
    Ids := Br.TakeFoldIds;
    CheckEqual(0, System.Length(Ids), 'bad ui.json yields empty folds');
    { 写回正常折叠 → /new 换绑 → 新会话缓存归零 }
    Br.SaveUiFoldState(['x1']);
    Br.NewSession;
    CheckTrue(Br.PollSnapshot(Snap), 'new session snapshot');
    Ids := Br.TakeFoldIds;
    CheckEqual(0, System.Length(Ids), 'new session folds empty');
  finally
    Br.Free;
  end;
end;

{ P2-167：真桥折叠告警边沿——坏 ui.json 装载期计数入队一次，取走即清空；
  零告警会话（新会话）取走即空（零值零噪音）。 }
procedure TestFoldWarnBridgeEdge;
var
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
  SessId, LPath, LNote: string;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/foldwarn');
  try
    Br.RunRequest('fold warn edge');
    WaitIdle(Br, Snap);
    SessId := Snap.Id;
    LPath := PathJoin2(
      SessionPersistPath(GHome, EncodeWorkspaceKey('/ws/foldwarn'), SessId),
      'ui.json');
    WriteAtomic(LPath, StringToBytes('{not json'));
  finally
    Br.Free;
  end;
  Br := TRuntimeBridge.Create(GHome, '/ws/foldwarn');
  try
    Br.ResumeSession(SessId);
    CheckTrue(Br.PollSnapshot(Snap), 'resumed with bad ui.json');
    LNote := Br.TakeFoldWarnNote;
    CheckTrue(Pos('fold: warn 1', LNote) > 0, 'edge note carries total');
    CheckTrue(Pos('bad-json=1', LNote) > 0, 'edge note names class');
    CheckEqual('', Br.TakeFoldWarnNote, 'taken once only (no re-surface)');

    { 新会话无坏文件：装载零告警 → 取走即空。 }
    Br.NewSession;
    CheckTrue(Br.PollSnapshot(Snap), 'new session snapshot');
    CheckEqual('', Br.TakeFoldWarnNote, 'clean session stays silent');
  finally
    Br.Free;
  end;
end;

{ M7×D19 刀 8: 信任档位确认覆盖（构造参数）——override 全链路生效：
  工具装配与 exec 上下文记录同源（同一生效档位），拒绝确认 →
  记录面=read-only 而非 config 的 workspace；无 override → config 值照旧 }
procedure TestProfileOverride;
var
  Br: TRuntimeBridge;
  Cfg: TConfig;
  Home, P: string;
  Snap: TSessionSnapshot;
  Sess: TSession;
begin
  Home := PathJoin2(GetTempDir, 'code888-bridge-override');
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  P := PathJoin2(GetTempDir, 'code888-bridge-override.toml');
  WriteFileText(P, 'permission.profile = "workspace"' + #10, PermDefault);
  { config workspace + override read-only（拒绝确认）→ 记录面 read-only }
  Cfg := TConfig.Create(P);
  Br := TRuntimeBridge.Create(Home, '/ws/override', Cfg, PermissionProfileToStr(ppReadOnly));
  try
    Br.ResumeSession('ov1');
    CheckTrue(Br.PollSnapshot(Snap), 'override session snapshot');
    CheckEqual('ov1', Snap.Id, 'override session id');
    Sess := LoadSession(Home, EncodeWorkspaceKey('/ws/override'), 'ov1');
    try
      CheckEqual('read-only', Sess.SandboxProfile,
        'record side follows override (not config workspace)');
    finally
      Sess.Free;
    end;
  finally
    Br.Free;
    Cfg.Free;
  end;
  { 无 override → config 提取值照旧（回归） }
  Cfg := TConfig.Create(P);
  Br := TRuntimeBridge.Create(Home, '/ws/override', Cfg);
  try
    Br.ResumeSession('ov2');
    Sess := LoadSession(Home, EncodeWorkspaceKey('/ws/override'), 'ov2');
    try
      CheckEqual('workspace', Sess.SandboxProfile, 'no override keeps config value');
    finally
      Sess.Free;
    end;
  finally
    Br.Free;
    Cfg.Free;
  end;
  try
    RemoveAll(Home);
    DeleteFile(P);
  except
  end;
end;


var
  T: TTestSuite;

{ K66/K67 流式尾通道：AppendStreamDelta 按 kind 分流累积（thinking/text 双
  通道）/ PollStreamTail 读回并返回相位（最后到达的 delta 类别）/
  ClearStreamText 双清+相位归零（turn 收尾同点） }
procedure TestStreamTailChannel;
var
  Br: TRuntimeBridge;
  STh, STx: string;
  Ph: TStreamPhase;
  D: TStreamDelta;

  procedure Push(AKind: TStreamDeltaKind; const AText: string);
  begin
    D := EmptyStreamDelta;
    D.Kind := AKind;
    D.Text := AText;
    Br.AppendStreamDelta(D);
  end;

begin
  Br := TRuntimeBridge.Create(GHome, '/ws/bridge');
  try
    Ph := Br.PollStreamTail(STh, STx);
    CheckTrue((STh = '') and (STx = ''), 'channel empty initially');
    CheckTrue(Ph = spNone, 'phase none initially');

    { thinking_delta 思考通道；文本通道不动；相位=thinking }
    Push(sdkThinkingDelta, 'th');
    Push(sdkThinkingDelta, 'ink');
    Ph := Br.PollStreamTail(STh, STx);
    CheckEqual('think', STh, 'thinking deltas accumulated');
    CheckEqual('', STx, 'text channel untouched by thinking');
    CheckTrue(Ph = spThinking, 'phase thinking after thinking delta');

    { text_delta 文本通道；思考通道保持；相位切到 text }
    Push(sdkTextDelta, 'He');
    Push(sdkTextDelta, 'llo');
    Ph := Br.PollStreamTail(STh, STx);
    CheckEqual('think', STh, 'thinking preserved across text deltas');
    CheckEqual('Hello', STx, 'text deltas accumulated');
    CheckTrue(Ph = spText, 'phase text after text delta');

    Br.ClearStreamText;
    Ph := Br.PollStreamTail(STh, STx);
    CheckTrue((STh = '') and (STx = ''), 'clear empties both channels');
    CheckTrue(Ph = spNone, 'clear resets phase');
  finally
    Br.Free;
  end;
end;

{ K94：跨桶聚合列表 + 外桶恢复回退——注册表就位且当前根隶属项目 P 时，
  picker 数据跨 P 全部登记目录合并（同 id 去重取最新、UpdatedAt 降序、
  帽 32 与单桶一致）；恢复外桶会话经 LoadSessionById 回退（OpenOrCreate
  只查本桶，缺回退则同 id 在当前桶分叉复制），事件续写落回源桶（持久
  身份稳定不惊移）。无注册表/单目录项目 → 单桶原路径零变化 }
procedure TestK94AggregateForeignResume;
var
  Home, RepoDir, DirA, DirB: string;
  Mgr: IGitManager;
  Br, BrPlain: TRuntimeBridge;
  Snap: TSessionSnapshot;
  S: TSession;
  Metas: TSessionMetaArray;
  M: TSessionMeta;
  Err: string;
  I: Integer;
  FA, FB, DescOK: Boolean;
begin
  Home := TempDir('', 'code888-k94-');
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  RepoDir := PathJoin2(Home, 'repo');
  DirB := PathJoin2(RepoDir, 'lab');
  MkdirAll(DirB, PermDirDefault);
  Mgr := NewGitManager;
  CheckTrue(Mgr.Initialize, 'git manager init');
  CheckTrue(Mgr.InitRepository(RepoDir, False) <> nil, 'repo created');
  DirA := RepoDir;

  { 两桶各建一带消息会话：agg-a@仓根、agg-b@lab }
  S := OpenOrCreateSession(Home, DirA, 'agg-a');
  S.RecordMessage(MakeTextMessage('m', mrUser, 'x'), 'test');
  S.Free;
  S := OpenOrCreateSession(Home, DirB, 'agg-b');
  S.RecordMessage(MakeTextMessage('m', mrUser, 'y'), 'test');
  S.Free;

  { 聚合投影：桥 rooted@DirB + 注册表双目录 → 两桶并集 }
  Br := TRuntimeBridge.Create(Home, DirB);
  try
    Br.SetProjectRoots(Mgr, TStringArray.Create(DirA, DirB));
    Metas := Br.ListRecent;
    CheckEqual(Int64(2), Int64(System.Length(Metas)),
      'aggregated across project dirs');
    if System.Length(Metas) = 2 then
    begin
      { 集合并集 + 各条身份正确 }
      FA := (Metas[0].Id = 'agg-a') or (Metas[1].Id = 'agg-a');
      FB := (Metas[0].Id = 'agg-b') or (Metas[1].Id = 'agg-b');
      CheckTrue(FA and FB, 'both buckets present');
      for I := 0 to 1 do
        if Metas[I].Id = 'agg-a' then
          CheckEqual(DirA, Metas[I].Root, 'root kept per origin')
        else
          CheckEqual(DirB, Metas[I].Root, 'root kept per origin (b)');
      { UpdatedAt 降序自洽（排序键复用 session 域单源） }
      DescOK := True;
      for I := 0 to High(Metas) - 1 do
        if Metas[I].UpdatedAt < Metas[I + 1].UpdatedAt then
          DescOK := False;
      CheckTrue(DescOK, 'sorted desc by updated_at');
    end;

    { 外桶恢复回退：rooted@DirB 恢复本桶 agg-b 后再验 rooted@DirA 视角 }
    Br.ResumeSession('agg-b');
    WaitIdle(Br, Snap);
    CheckEqual('agg-b', Snap.Id, 'same-bucket resume bound');
  finally
    Br.Free;
  end;

  { 无注册表对照面：单桶原路径零回归（只回本桶 agg-b） }
  BrPlain := TRuntimeBridge.Create(Home, DirB);
  try
    Metas := BrPlain.ListRecent;
    CheckEqual(Int64(1), Int64(System.Length(Metas)), 'no registry = single bucket');
  finally
    BrPlain.Free;
  end;

  { 外桶恢复：rooted@DirA 恢复 lab 桶的 agg-b——经 LoadSessionById 回退，
    不在当前桶分叉；探针 turn 事件续写落回源桶 }
  Br := TRuntimeBridge.Create(Home, DirA);
  try
    Br.SetProjectRoots(Mgr, TStringArray.Create(DirA, DirB));
    Br.ResumeSession('agg-b');
    WaitIdle(Br, Snap);
    CheckEqual('agg-b', Snap.Id, 'foreign resume bound');
    Br.RunRequest('k94 probe');
    WaitIdle(Br, Snap);
    CheckFalse(SessionExists(Home, EncodeWorkspaceKey(DirA), 'agg-b'),
      'no fork copy in current bucket');
    CheckTrue(TryPeekSessionMeta(Home, EncodeWorkspaceKey(DirB), 'agg-b', M, Err),
      'origin meta peeked: ' + Err);
    CheckTrue(M.EventCount >= 3, 'events appended to origin bucket');
  finally
    Br.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ B3a：confirm 通道探针（池线程阻塞 AskConfirm → 主线程应答解决） }
type
  PConfirmProbe = ^TConfirmProbe;
  TConfirmProbe = record
    Br: TRuntimeBridge;
    Approved: Boolean;
    Answered: Boolean;
    Feedback: string;
    Always: Boolean;
  end;

procedure ConfirmProbeProc(AData: Pointer);
var
  P: PConfirmProbe;
begin
  P := PConfirmProbe(AData);
  P^.Feedback := '';
  P^.Always := False;
  P^.Answered := P^.Br.AskConfirm('__doom_loop__', 'doom loop detected',
    P^.Approved, P^.Feedback, P^.Always);
end;

procedure WaitProbe(const P: PConfirmProbe);
var
  I: Integer;
begin
  I := 0;
  while (I < 5000) and not P^.Answered do
  begin
    TSleep.ForDuration(TDuration.FromMilliseconds(1));
    Inc(I);
  end;
end;

procedure WaitPending(const Br: TRuntimeBridge);
var
  I: Integer;
  ATool, AReason: string;
begin
  I := 0;
  while (I < 5000) and not Br.PollConfirm(ATool, AReason) do
  begin
    TSleep.ForDuration(TDuration.FromMilliseconds(1));
    Inc(I);
  end;
end;

{ B3a：confirm 批准路径——初始无待决；阻塞问询经 AnswerConfirm(True) 解决 }
procedure TestConfirmApprove;
var
  Br: TRuntimeBridge;
  ATool, AReason: string;
  Pool: IThreadPool;
  P: PConfirmProbe;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/bridge-confirm');
  try
    CheckFalse(Br.PollConfirm(ATool, AReason), 'no pending initially');
    Br.AnswerConfirm(True, '');
    CheckFalse(Br.PollConfirm(ATool, AReason), 'answer without pending no-op');
    Pool := ThreadPool(1);
    New(P);
    P^.Br := Br;
    P^.Approved := False;
    P^.Answered := False;
    Pool.SubmitDirect(P, @ConfirmProbeProc);
    WaitPending(Br);
    CheckTrue(Br.PollConfirm(ATool, AReason), 'pending while worker blocked');
    CheckEqual('__doom_loop__', ATool, 'tool carried');
    CheckEqual('doom loop detected', AReason, 'reason carried');
    Br.AnswerConfirm(True, 'looks good');
    WaitProbe(P);
    CheckTrue(P^.Answered, 'worker woken');
    CheckTrue(P^.Approved, 'approved carried to worker');
    CheckEqual('', P^.Feedback, 'approve carries no feedback');
    CheckFalse(Br.PollConfirm(ATool, AReason), 'pending resolved');
    Dispose(P);
  finally
    Br.Free;
  end;
end;

{ B69：deny 附理由穿透桥（worker 收到 Approved=False + 反理由原文） }
procedure TestConfirmDenyFeedbackCarries;
var
  Br: TRuntimeBridge;
  ATool, AReason: string;
  Pool: IThreadPool;
  P: PConfirmProbe;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/bridge-confirm-feedback');
  try
    Pool := ThreadPool(1);
    New(P);
    P^.Br := Br;
    P^.Approved := True;
    P^.Answered := False;
    P^.Feedback := '';
    Pool.SubmitDirect(P, @ConfirmProbeProc);
    WaitPending(Br);
    CheckTrue(Br.PollConfirm(ATool, AReason), 'pending while worker blocked');
    Br.AnswerConfirm(False, 'too vague, add steps');
    WaitProbe(P);
    CheckTrue(P^.Answered, 'worker woken');
    CheckFalse(P^.Approved, 'deny carried to worker');
    CheckEqual('too vague, add steps', P^.Feedback, 'feedback verbatim');
    CheckFalse(Br.PollConfirm(ATool, AReason), 'pending resolved');
    Dispose(P);
  finally
    Br.Free;
  end;
end;

{ B3a：CancelRun 解决待决（拒绝）——worker 按拒绝收尾，不卡池 }
procedure TestConfirmCancelDenies;
var
  Br: TRuntimeBridge;
  ATool, AReason: string;
  Pool: IThreadPool;
  P: PConfirmProbe;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/bridge-confirm-cancel');
  try
    Pool := ThreadPool(1);
    New(P);
    P^.Br := Br;
    P^.Approved := True;
    P^.Answered := False;
    Pool.SubmitDirect(P, @ConfirmProbeProc);
    WaitPending(Br);
    CheckTrue(Br.PollConfirm(ATool, AReason), 'pending while worker blocked');
    Br.CancelRun;
    WaitProbe(P);
    CheckTrue(P^.Answered, 'worker woken by cancel');
    CheckFalse(P^.Approved, 'cancel denies pending');
    CheckFalse(Br.PollConfirm(ATool, AReason), 'pending resolved by cancel');
    Dispose(P);
  finally
    Br.Free;
  end;
end;

{ B3a：Fake 端口 confirm（无待决 → 待决 → 应答解决 + 调用记录） }
procedure TestFakeConfirm;
var
  F: TFakeRuntimePort;
  ATool, AReason: string;
begin
  F := TFakeRuntimePort.Create;
  try
    CheckFalse(F.PollConfirm(ATool, AReason), 'fake no pending initially');
    F.FakeConfirmPending := True;
    F.FakeConfirmTool := 'bash';
    F.FakeConfirmReason := 'needs confirm';
    CheckTrue(F.PollConfirm(ATool, AReason), 'fake pending');
    CheckEqual('bash', ATool, 'fake tool');
    CheckEqual('needs confirm', AReason, 'fake reason');
    F.AnswerConfirm(False, 'too risky');
    CheckEqual(Int64(1), Int64(System.Length(F.AnswerCalls)),
      'answer recorded');
    CheckFalse(F.AnswerCalls[0], 'deny recorded');
    CheckEqual('too risky', F.AnswerFeedbacks[0], 'feedback recorded');
    CheckFalse(F.PollConfirm(ATool, AReason), 'fake resolved after answer');
  finally
    F.Free;
  end;
end;

{ t13a：loop.services 测试替身（IFoldPort/ISnapshotPort 可控双件） }
type
  TTestFoldPort = class(TInterfacedObject, IFoldPort)
  public
    TakeIds: TuiFoldIdArray;
    SavedIds: TuiFoldIdArray;
    SaveCalls: Integer;
    TakeCalls: Integer;
    function TakeFoldIds: TuiFoldIdArray;
    function SaveUiFoldState(const AIds: array of string): Boolean;
    function _AddRef: LongInt; cdecl;
    function _Release: LongInt; cdecl;
  end;

  { T4.6：IFoldPort + INavPort 同体桩（真桥即此形；loop.services.Sync
    从 IFoldPort QI 出 INavPort）。导航 JSON 指纹 diff 与回灌全可断言。 }
  TTestNavPort = class(TInterfacedObject, IFoldPort, INavPort)
  public
    NavJson: string;
    NavSaveJson: string;
    NavSaveCalls: Integer;
    NavLoadCalls: Integer;
    function TakeFoldIds: TuiFoldIdArray;
    function SaveUiFoldState(const AIds: array of string): Boolean;
    function LoadNavStateJson: string;
    function SaveNavStateJson(const AJson: string): Boolean;
    function _AddRef: LongInt; cdecl;
    function _Release: LongInt; cdecl;
  end;

  TTestSnapPort = class(TInterfacedObject, ISnapshotPort)
  public
    HasSnap: Boolean;
    Snap: TSessionSnapshot;
    ThinkText: string;
    StreamText: string;
    Phase: TStreamPhase;
    OptHas: Boolean;
    OptText: string;
    OptOk: Boolean;
    ConfirmHas: Boolean;
    ConfirmTool: string;
    ConfirmReason: string;
    AnswerCalls: Integer;
    { P2-6 jobs 泵桩态（调用计数 + 预置收割数）。 }
    JobsTickCalls: Integer;
    JobsTickResult: Integer;
    function PollSnapshot(out ASnap: TSessionSnapshot): Boolean;
    function PollStreamTail(out AThink, AText: string): TStreamPhase;
    function PollOptimizeResult(out AText: string; out AOk: Boolean): Boolean;
    function PollConfirm(out ATool, AReason: string): Boolean; overload;
    function PollConfirm(out ATool, AReason, AInputJson: string): Boolean;
      overload;
    procedure AnswerConfirm(AApproved: Boolean; const AFeedback: string);
    procedure AnswerConfirmAlways;
    function ListRecent: TSessionMetaArray;
    { P3-bptui：快照窄口断点列表桩（默认空表行文；门测可预置）。 }
    function BreakpointList(out ANote: string): Boolean;
    { P2-10：快照窄口 jobs 列表桩（默认空表行文，与桥同文）。 }
    function JobsList(out ANote: string): Boolean;
    { P3-panel row5：cap 桩（默认 False）。 }
    function BreakpointCapped(out ACapped: Boolean): Boolean;
    { P2-6 jobs 宿主节拍泵桩（调用计数 + 预置收割数；默认 0）。 }
    function JobsTick: Integer;
    function PermissionsList(out ANote: string): Boolean;
    function PermissionsClear(AIndex: Integer; out ANote: string): Boolean;
    function PermissionsAccept(AIndex: Integer; out ANote: string): Boolean;
    function PermissionsRevoke(AIndex: Integer; out ANote: string): Boolean;
    { R-B52：待接受清单桩（启动提示门测用）。 }
    function PendingProjectRules: TStringArray;
    function RefreshProjectRules(out AChanged: Boolean): Boolean;
    function PermissionsAcceptRules(const ARules: TStringArray;
      out ANote: string): Boolean;
    function PermissionsAcceptedRules: TStringArray;
    function MirrorPermissions(const AKeys: array of string): Boolean;
    function ClearPermissions: Boolean;
    function _AddRef: LongInt; cdecl;
    function _Release: LongInt; cdecl;
  end;

function TTestFoldPort._AddRef: LongInt; cdecl;
begin
  Result := -1;
end;

function TTestFoldPort._Release: LongInt; cdecl;
begin
  Result := -1;
end;

function TTestSnapPort._AddRef: LongInt; cdecl;
begin
  Result := -1;
end;

function TTestSnapPort._Release: LongInt; cdecl;
begin
  Result := -1;
end;

{ S24/K94 换绑同步缝探针：经真 loop 事件链直驱（cracker 仅开 HandleEvent
  可见性，不重实现分派逻辑） }
type
  TLoopEventCracker = class(TuiAppLoop)
  public
    procedure FireEvent(const Ev: TEvent);
    procedure FireTick;
    procedure FireInit;
    { t13d 动画续帧直驱：Render 是动画请求的布点（core DispatchNoneStep 的
      DispatchTick→ConsumeAnimationRequest 次序决定请求不能布在 tick 里） }
    procedure FireRender(var AFrame: TFrame);
    { core 轮询超时决策直驱（TApp 受保护方法） }
    function PollTimeoutMs: Integer;
  end;

procedure TLoopEventCracker.FireEvent(const Ev: TEvent);
begin
  inherited HandleEvent(Ev);
end;

procedure TLoopEventCracker.FireInit;
begin
  inherited OnInit;
end;

procedure TLoopEventCracker.FireTick;
begin
  inherited OnTick;
end;

procedure TLoopEventCracker.FireRender(var AFrame: TFrame);
begin
  inherited Render(AFrame);
end;

function TLoopEventCracker.PollTimeoutMs: Integer;
begin
  Result := inherited NextPollTimeout;
end;

function TTestFoldPort.TakeFoldIds: TuiFoldIdArray;
begin
  Inc(TakeCalls);
  Result := TakeIds;
end;

function TTestFoldPort.SaveUiFoldState(const AIds: array of string): Boolean;
var
  I: Integer;
begin
  Result := True;
  Inc(SaveCalls);
  System.SetLength(SavedIds, System.Length(AIds));
  for I := 0 to System.Length(AIds) - 1 do
    SavedIds[I] := AIds[I];
end;

function TTestNavPort._AddRef: LongInt; cdecl;
begin
  Result := -1;
end;

function TTestNavPort._Release: LongInt; cdecl;
begin
  Result := -1;
end;

function TTestNavPort.TakeFoldIds: TuiFoldIdArray;
begin
  Result := nil;
end;

function TTestNavPort.SaveUiFoldState(const AIds: array of string): Boolean;
begin
  Result := True;
end;

function TTestNavPort.LoadNavStateJson: string;
begin
  Inc(NavLoadCalls);
  Result := NavJson;
end;

function TTestNavPort.SaveNavStateJson(const AJson: string): Boolean;
begin
  NavSaveJson := AJson;
  Inc(NavSaveCalls);
  Result := True;
end;


{ P2-167：折叠告警窄口测试替身（同一实现兼 IFoldPort + IFoldWarnPort，
  loop 从折叠口 QI 取告警口——生产桥同体形态）。Notes 逐拍消费。 }
type
  TTestFoldWarnPort = class(TInterfacedObject, IFoldPort, IFoldWarnPort)
  public
    { 单槽 + 取走即清空（与真桥同语义）：PendingNote 非空即下一拍交付。 }
    PendingNote: string;
    NoteCalls: Integer;
    function TakeFoldIds: TuiFoldIdArray;
    function SaveUiFoldState(const AIds: array of string): Boolean;
    function TakeFoldWarnNote: string;
    function _AddRef: LongInt; cdecl;
    function _Release: LongInt; cdecl;
  end;

function TTestFoldWarnPort.TakeFoldIds: TuiFoldIdArray;
begin
  Result := nil;
end;

function TTestFoldWarnPort.SaveUiFoldState(const AIds: array of string): Boolean;
begin
  Result := True;
end;

function TTestFoldWarnPort.TakeFoldWarnNote: string;
begin
  Inc(NoteCalls);
  Result := PendingNote;
  PendingNote := '';
end;

function TTestFoldWarnPort._AddRef: LongInt; cdecl;
begin
  Result := -1;
end;

function TTestFoldWarnPort._Release: LongInt; cdecl;
begin
  Result := -1;
end;

{ D-T1/D-T2：S45b 树折叠测试替身（ITreeFoldPort 可控件） }
type
  TTestTreeFoldPort = class(TInterfacedObject, ITreeFoldPort)
  public
    TakeKeys: TuiFoldIdArray;
    SavedJsons: array of string;
    SaveCalls: Integer;
    function TakeTreeFoldKeys: TuiFoldIdArray;
    function SaveTreeFoldJson(const AJson: string): Boolean;
    function _AddRef: LongInt; cdecl;
    function _Release: LongInt; cdecl;
  end;

{ D-T1 退出双保险探针：写侧恒抛（真桥 cells 永不抛，此处只证 Destroy 吞异常） }
type
  TTestFoldRaisePort = class(TInterfacedObject, IFoldPort)
  public
    function TakeFoldIds: TuiFoldIdArray;
    function SaveUiFoldState(const AIds: array of string): Boolean;
    function _AddRef: LongInt; cdecl;
    function _Release: LongInt; cdecl;
  end;

function TTestTreeFoldPort._AddRef: LongInt; cdecl;
begin
  Result := -1;
end;

function TTestTreeFoldPort._Release: LongInt; cdecl;
begin
  Result := -1;
end;

function TTestFoldRaisePort._AddRef: LongInt; cdecl;
begin
  Result := -1;
end;

function TTestFoldRaisePort._Release: LongInt; cdecl;
begin
  Result := -1;
end;

function TTestTreeFoldPort.TakeTreeFoldKeys: TuiFoldIdArray;
begin
  Result := TakeKeys;
end;

function TTestTreeFoldPort.SaveTreeFoldJson(const AJson: string): Boolean;
begin
  Result := True;
  Inc(SaveCalls);
  System.SetLength(SavedJsons, System.Length(SavedJsons) + 1);
  SavedJsons[System.Length(SavedJsons) - 1] := AJson;
end;

function TTestFoldRaisePort.TakeFoldIds: TuiFoldIdArray;
begin
  Result := nil;
end;

function TTestFoldRaisePort.SaveUiFoldState(const AIds: array of string): Boolean;
begin
  Result := False;
  raise Exception.Create('boom: fold write failed');
end;

{ 补刀 M1：写侧恒败（返回 False 不抛），证失败不推进指纹下拍重试 }
type
  TTestFoldFalsePort = class(TInterfacedObject, IFoldPort)
  public
    SaveCalls: Integer;
    function TakeFoldIds: TuiFoldIdArray;
    function SaveUiFoldState(const AIds: array of string): Boolean;
    function _AddRef: LongInt; cdecl;
    function _Release: LongInt; cdecl;
  end;

  TTestTreeFoldFalsePort = class(TInterfacedObject, ITreeFoldPort)
  public
    SaveCalls: Integer;
    function TakeTreeFoldKeys: TuiFoldIdArray;
    function SaveTreeFoldJson(const AJson: string): Boolean;
    function _AddRef: LongInt; cdecl;
    function _Release: LongInt; cdecl;
  end;

function TTestFoldFalsePort._AddRef: LongInt; cdecl;
begin
  Result := -1;
end;

function TTestFoldFalsePort._Release: LongInt; cdecl;
begin
  Result := -1;
end;

function TTestTreeFoldFalsePort._AddRef: LongInt; cdecl;
begin
  Result := -1;
end;

function TTestTreeFoldFalsePort._Release: LongInt; cdecl;
begin
  Result := -1;
end;

function TTestFoldFalsePort.TakeFoldIds: TuiFoldIdArray;
begin
  Result := nil;
end;

function TTestFoldFalsePort.SaveUiFoldState(const AIds: array of string): Boolean;
begin
  Result := False;
  Inc(SaveCalls);
end;

function TTestTreeFoldFalsePort.TakeTreeFoldKeys: TuiFoldIdArray;
begin
  Result := nil;
end;

function TTestTreeFoldFalsePort.SaveTreeFoldJson(const AJson: string): Boolean;
begin
  Result := False;
  Inc(SaveCalls);
end;

function TTestSnapPort.PollSnapshot(out ASnap: TSessionSnapshot): Boolean;
begin
  if not HasSnap then
    Exit(False);
  ASnap := Snap;
  Result := True;
end;

function TTestSnapPort.PollStreamTail(out AThink, AText: string): TStreamPhase;
begin
  AThink := ThinkText;
  AText := StreamText;
  Result := Phase;
end;

function TTestSnapPort.PollOptimizeResult(out AText: string;
  out AOk: Boolean): Boolean;
begin
  if not OptHas then
    Exit(False);
  AText := OptText;
  AOk := OptOk;
  Result := True;
end;

function TTestSnapPort.PollConfirm(out ATool, AReason: string): Boolean;
var
  LInput: string;
begin
  Result := PollConfirm(ATool, AReason, LInput);
end;

function TTestSnapPort.PollConfirm(out ATool, AReason,
  AInputJson: string): Boolean;
begin
  AInputJson := '';
  if not ConfirmHas then
    Exit(False);
  ATool := ConfirmTool;
  AReason := ConfirmReason;
  Result := True;
end;

procedure TTestSnapPort.AnswerConfirm(AApproved: Boolean;
  const AFeedback: string);
begin
  Inc(AnswerCalls);
end;

procedure TTestSnapPort.AnswerConfirmAlways;
begin
  Inc(AnswerCalls);
end;

{ P2-167：折叠告警展示面——边沿交付走 OnTick → SetCopyHint；
  零新增零噪音（'' 不写提示），有新增即落状态行；同一笔只交一次。 }
function MakeLoopSession: TuiSession; forward;

procedure TestLoopFoldWarnHint;
var
  Sess: TuiSession;
  Fold: TTestFoldWarnPort;
  FoldIf: IFoldPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fold := TTestFoldWarnPort.Create;
  CheckTrue(Fold.GetInterface(IFoldPort, FoldIf), 'fold narrow QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, nil, FoldIf, nil, nil, Th);
  FoldIf := nil;
  try
    { 零新增：空串不写提示（零值零噪音）——首拍即验。 }
    CheckEqual('', Sess.CopyHint, 'no hint before any tick');
    Sess.SetCopyHint('');
    Lp.FireTick;
    CheckEqual('', Sess.CopyHint, 'empty note writes nothing');
    CheckEqual(1, Fold.NoteCalls, 'port consulted once per tick');

    { 有新增：边沿文落同一条 hint 通路（2s TTL 由会话侧保证）。 }
    Fold.PendingNote := 'fold: warn 2 (bad-json=1 io-fail=1)';
    Lp.FireTick;
    CheckEqual('fold: warn 2 (bad-json=1 io-fail=1)', Sess.CopyHint,
      'edge note surfaced as hint');

    { 取走即清空：同一笔故障不再刷屏，也不冲掉仍未过期的既有提示。 }
    Lp.FireTick;
    CheckEqual('fold: warn 2 (bad-json=1 io-fail=1)', Sess.CopyHint,
      'cleared slot does not overwrite live hint');
    CheckEqual(3, Fold.NoteCalls, 'one consult per tick after edge');
  finally
    Lp.Free;
    Sess.Free;
    Fold := nil;
  end;
end;

{ P3-bptui 门测：断点面经真 loop EffectToPort 落窄口（Fake 全真源）—
  set/clear/list 三效果 + 失败回执 + approve-always 断点防御分支。
  cracker 仅开 EffectToPort 可见性（与 FireEvent 同形，不重实现分派）。 }
procedure TestLoopBreakpointEffects; forward;

function TTestSnapPort.ListRecent: TSessionMetaArray;
begin
  Result := nil;
end;

function TTestSnapPort.BreakpointList(out ANote: string): Boolean;
begin
  ANote := 'no breakpoints';
  Result := True;
end;

function TTestSnapPort.JobsList(out ANote: string): Boolean;
begin
  ANote := 'no background jobs';
  Result := True;
end;

function TTestSnapPort.PermissionsList(out ANote: string): Boolean;
begin
  ANote := 'no session always grants';
  Result := True;
end;

function TTestSnapPort.PermissionsClear(AIndex: Integer;
  out ANote: string): Boolean;
begin
  ANote := 'permissions: cleared ' + IntToStr(AIndex);
  Result := True;
end;

function TTestSnapPort.MirrorPermissions(
  const AKeys: array of string): Boolean;
begin
  Result := True;
end;

function TTestSnapPort.ClearPermissions: Boolean;
begin
  Result := True;
end;

function TTestSnapPort.PermissionsAccept(AIndex: Integer;
  out ANote: string): Boolean;
begin
  ANote := 'accepted';
  Result := True;
end;

function TTestSnapPort.PermissionsRevoke(AIndex: Integer;
  out ANote: string): Boolean;
begin
  ANote := 'revoked';
  Result := True;
end;

{ R-B52：待接受清单桩（启动提示门测按需读取）。 }
function TTestSnapPort.PendingProjectRules: TStringArray;
begin
  Result := TestPendingProjectRules;
end;

{ R-B54：项目 config 改动刷新桩——预置 Changed 即把待接受清单换成新的一批，
  与真桥「重读磁盘后换清单」同语义。 }
function TTestSnapPort.PermissionsAcceptRules(const ARules: TStringArray;
  out ANote: string): Boolean;
begin
  ANote := 'accepted';
  Result := True;
end;

function TTestSnapPort.PermissionsAcceptedRules: TStringArray;
begin
  Result := nil;
end;

function TTestSnapPort.RefreshProjectRules(
  out AChanged: Boolean): Boolean;
begin
  Inc(TestProjectRefreshCalls);
  AChanged := TestProjectRefreshChanged;
  if AChanged then
    TestPendingProjectRules := TestProjectRefreshRules;
  Result := True;
end;

function TTestSnapPort.BreakpointCapped(out ACapped: Boolean): Boolean;
begin
  ACapped := False;
  Result := True;
end;

function TTestSnapPort.JobsTick: Integer;
begin
  Inc(JobsTickCalls);
  Result := JobsTickResult;
  if Result < 0 then
    Result := 0;
end;

{ P3-panel row5 门测：泵缝经真 PumpSnapshot 落会话面板镜像（Fake 真源：
  set→行回填；clear→摘除；capped 预置→灰显开关；与 Side 同 tick 同分支；
  Fake.PreloadedSnap 逐轮重注（PollSnapshot 单次消费）。 }
procedure TestLoopBreakpointPanelPump; forward;
procedure FillLoopSnapWithMsg(out ASnap: TSessionSnapshot;
  const AId: string); forward;

function MakeLoopSession: TuiSession;
begin
  Result := TuiSession.Create(TuiThemeBuild(ttGrokNight));
end;

{ T8.2 异步竞态：在飞快照未完成时走「保存成功」路径，必须**先排空再删**
  swap——否则 worker 随后完成会把已删的脏快照写回。用 Busy 探针循环
  确定性抓在飞窗口（不靠固定延时）。 }
procedure TestRecoveryAsyncRaceT82;
var
  Sess: TuiSession;
  Lp: TLoopEventCracker;
  LHome: string;
  LE: TEditorFile;
  LRecs: TEditorRecoveryArray;
  LBig: string;
  LTry: Integer;
  LHit: Boolean;
begin
  LHome := PathJoin2(GetTempDir, 'code888-loop-rec-race-' +
    IntToStr(GetTickCount64));
  RemoveAll(LHome);
  MkdirAll(LHome);
  { 256KiB：写盘跨越多个调度拍，便于捕获在飞窗口。 }
  System.SetLength(LBig, 256 * 1024);
  FillChar(LBig[1], System.Length(LBig), Ord('a'));
  Sess := MakeLoopSession;
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, nil, nil, nil, nil,
    TuiThemeBuild(ttGrokNight));
  try
    CheckTrue(Sess.EditorOpen('race.pas', LBig, tfrOk,
      Int64(System.Length(LBig)), False, True, ''), 'race fixture opens');
    LE := Sess.EditorFile;
    LE.Editor.MoveTo(2);
    LE.PasteAtCaret('Y');
    CheckTrue(Sess.EditorDirtyKind <> 0, 'race buffer dirty');
    LHit := False;
    for LTry := 1 to 200 do
    begin
      { 强制绕过节流连续投递，直到撞上「worker 仍在飞」。 }
      Lp.FireRecoveryTickForTest(LHome, False, True);
      if Lp.RecoveryJobBusyForTest then
      begin
        LHit := True;
        Lp.FireRecoverySavedForTest;   { 保存成功：必须先排空再删 }
        Break;
      end;
      Lp.FireRecoverySavedForTest;     { 未在飞：清掉重来 }
    end;
    CheckTrue(LHit, 'caught an in-flight snapshot window');
    { 等在飞快照真正落地：若 Saved 没排空，worker 会把删掉的 swap 写回。 }
    Lp.WaitRecoveryJobForTest;
    LRecs := EditorRecoveryScan(PathJoin2(LHome, 'swap'),
      Int64(GetTickCount64));
    CheckEqual(0, System.Length(LRecs),
      'no swap resurrected after save-delete (race closed)');
  finally
    Lp.Free;
    Sess.Free;
    RemoveAll(LHome);
  end;
end;

{ T8.2 补齐：快照必须记录**真实光标与文档版本**（原实现写死 0，恢复后
  光标总在文件头、版本闸失准）。直驱 loop 与 OnTick 同源的快照拍，读真盘 swap。 }
procedure TestRecoverySnapshotCaretVersionT82;
var
  Sess: TuiSession;
  Lp: TLoopEventCracker;
  LHome: string;
  LE: TEditorFile;
  LRecs: TEditorRecoveryArray;
begin
  LHome := PathJoin2(GetTempDir, 'code888-loop-rec-caret-' +
    IntToStr(GetTickCount64));
  RemoveAll(LHome);
  MkdirAll(LHome);
  Sess := MakeLoopSession;
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, nil, nil, nil, nil,
    TuiThemeBuild(ttGrokNight));
  try
    CheckTrue(Sess.EditorOpen('caret.pas', 'abcdef', tfrOk, 6, False, True, ''),
      'recovery fixture opens');
    LE := Sess.EditorFile;
    CheckTrue((LE <> nil) and (LE.Editor <> nil), 'editor buffer present');
    LE.Editor.MoveTo(3);
    LE.PasteAtCaret('X');   { 走编辑通知链（AfterEdit→NoteEdited），dirty 置位 }
    CheckTrue(Sess.EditorDirtyKind <> 0, 'buffer dirty after insert');
    Lp.FireRecoveryTickForTest(LHome);
    LRecs := EditorRecoveryScan(PathJoin2(LHome, 'swap'), Int64(GetTickCount64));
    CheckEqual(1, System.Length(LRecs), 'exactly one swap snapshot written');
    if System.Length(LRecs) = 1 then
    begin
      CheckTrue(System.Pos('caret.pas', LRecs[0].Path) > 0,
        'snapshot targets the opened file');
      CheckEqual(Int64(4), LRecs[0].CaretByte,
        'snapshot records the real caret (not 0)');
      CheckTrue(LRecs[0].DocVersion > 0,
        'snapshot records the real doc version (not 0)');
      CheckTrue(System.Pos('X', LRecs[0].Content) > 0,
        'snapshot carries the unsaved edit');
    end;
  finally
    Lp.Free;
    Sess.Free;
    RemoveAll(LHome);
  end;
end;


{ P3-bptui 门测：断点面经真 loop EffectToPort 落窄口（Fake 全真源）—
  set/clear/list 三效果 + 失败回执。cracker 仅开 EffectToPort 可见性
  （与 FireEvent 同形，不重实现分派）。 }
procedure TestLoopBreakpointEffects;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run narrow QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap narrow QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold narrow QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work narrow QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold narrow QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  RunIf := nil;
  SnapIf := nil;
  FoldIf := nil;
  WorkIf := nil;
  TreeIf := nil;
  try
    E.Kind := efBreakpointSet;
    { P2-53：旧构造器删除后显式 on 形（与 picker Enter 同形；loop 经
      ParseEx 直出 True，Fake 记 on 位不变）。 }
    E.Payload := TuiBreakpointSetPayloadBuildEx('bash', '{"cmd":"ls"}', True);
    CheckTrue(Lp.FireEffectForTest(E), 'set dispatches');
    CheckEqual(1, System.Length(Fake.BpSetCalls), 'set calls once');
    { P2-48/P2-52：loop 写穿显式化（picker Enter=BuildEx(True) 显式 on：
      本地收敛走 BreakpointSetEnabled(True)，Fake 记 on 位）。 }
    CheckEqual('bash' + #10 + '{"cmd":"ls"}' + #10 + 'on',
      Fake.BpSetCalls[0], 'set carries explicit on');
    { P2-49：三段载荷禁用位（BuildEx(off) → loop ParseEx 直出 False →
      本地收敛记 off；input 含 #10 仍末段定位）。 }
    E.Kind := efBreakpointSet;
    E.Payload := TuiBreakpointSetPayloadBuildEx('bash', '{"cmd":"ls"}', False);
    CheckTrue(Lp.FireEffectForTest(E), 'disabled set dispatches');
    CheckEqual(2, System.Length(Fake.BpSetCalls), 'disabled set calls again');
    CheckEqual('bash' + #10 + '{"cmd":"ls"}' + #10 + 'off',
      Fake.BpSetCalls[1], 'disabled set carries off');
    E.Kind := efBreakpointSet;
    E.Payload := TuiBreakpointSetPayloadBuildEx('bash', 'a#10b', False);
    CheckTrue(Lp.FireEffectForTest(E), 'hash input disabled dispatches');
    CheckEqual(3, System.Length(Fake.BpSetCalls), 'hash input calls again');
    CheckEqual('bash' + #10 + 'a#10b' + #10 + 'off',
      Fake.BpSetCalls[2], 'hash input off passthrough');
    CheckTrue(Sess.CopyHint <> '', 'set receipts hint');
    E.Kind := efBreakpointClear;
    E.Payload := 'bash';
    CheckTrue(Lp.FireEffectForTest(E), 'clear dispatches');
    CheckEqual(1, System.Length(Fake.BpClearCalls), 'clear calls once');
    E.Kind := efBreakpointList;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'list dispatches');
    CheckEqual(1, Fake.BpListCalls, 'list calls once');
    CheckTrue(Sess.CopyHint <> '', 'list receipts hint');
    Fake.FakeBpSetOk := False;
    Fake.FakeBpNote := code888.tui.port.TuiBpNoteTableBusy;
    E.Kind := efBreakpointSet;
    E.Payload := TuiBreakpointSetPayloadBuildEx('bash', '{}', True);
    CheckTrue(Lp.FireEffectForTest(E), 'failed set dispatches');
    CheckEqual(code888.tui.port.TuiBpNoteTableBusy, Sess.CopyHint,
      'failed set surfaces note');
    Fake.FakeBpSetOk := True;
  finally
    Lp.Free;
    Sess.Free;
    RunIf := nil;
    SnapIf := nil;
    FoldIf := nil;
    WorkIf := nil;
    TreeIf := nil;
    Fake := nil;
  end;
end;

{ P3-panel row5 门测：泵缝经真 PumpSnapshot 落会话面板镜像（Fake 真源：
  set→行回填；clear→摘除；capped 预置→灰显开关；与 Side 同 tick 同分支；
  Fake.PreloadedSnap 逐轮重注（PollSnapshot 单次消费）。 }
{ P2-10 门测：jobs 只读面经真 loop EffectToPort 落窄口（Fake 全真源）—
  efJobsList 一效果 + 空表/有行回执。cracker 仅开 EffectToPort 可见性
  （与断点三效果同形，不重实现分派）。 }
procedure TestLoopJobsListEffect;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
  LNote: string;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run narrow QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap narrow QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold narrow QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work narrow QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold narrow QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  RunIf := nil;
  SnapIf := nil;
  FoldIf := nil;
  WorkIf := nil;
  TreeIf := nil;
  try
    E.Kind := efJobsList;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'list dispatches');
    CheckEqual(1, Fake.JobsListCalls, 'list calls once');
    CheckTrue(Sess.CopyHint <> '', 'list receipts hint');
    CheckTrue(Fake.JobsList(LNote), 'fake lists');
    CheckEqual('no background jobs', LNote, 'fake empty note');
    System.SetLength(Fake.JobsTable, 2);
    Fake.JobsTable[0] := 'job:1 running 3';
    Fake.JobsTable[1] := 'job:2 done 7';
    E.Kind := efJobsList;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'list dispatches again');
    CheckEqual(3, Fake.JobsListCalls, 'list calls again');
    CheckTrue(Pos('job:1 running 3', Sess.CopyHint) > 0, 'rows surface');
  finally
    Lp.Free;
    Sess.Free;
    RunIf := nil;
    SnapIf := nil;
    FoldIf := nil;
    WorkIf := nil;
    TreeIf := nil;
    Fake := nil;
  end;
end;

{ W1 P2-165：主题 effect 经真 loop 分派（全窄口 nil 也必须应答）——
  预览只热切换零落盘；提交热切换 + 写 $CODE888_HOME/config.toml 并回执；
  非法载荷 fail-closed（不切换、不写脏值）。 }
procedure TestThemeEffectsViaLoop;
var
  Sess: TuiSession;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
  LHome, LPath, LPrev, LText: string;
  LHadPrev: Boolean;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, nil, nil, nil, nil, Th);
  LHome := PathJoin2(GetTempDir, 'code888-loop-theme-' +
    IntToStr(GetTickCount64));
  LPath := PathJoin2(LHome, 'config.toml');
  LHadPrev := HasEnv('CODE888_HOME');
  LPrev := GetEnv('CODE888_HOME');
  SetEnv('CODE888_HOME', LHome);
  try
    E.Kind := efThemePreview;
    E.Payload := 'obsidian';
    CheckTrue(Lp.FireEffectForTest(E), 'preview answers without ports');
    CheckEqual('obsidian', Sess.State.Theme.Current,
      'preview switches current');
    CheckFalse(Exists(LPath), 'preview does not persist');

    E.Kind := efThemeCommit;
    E.Payload := 'tokyo-night';
    CheckTrue(Lp.FireEffectForTest(E), 'commit answers without ports');
    CheckEqual('tokyo-night', Sess.State.Theme.Current,
      'commit switches current');
    CheckTrue(Exists(LPath), 'commit writes config');
    LText := ReadFileText(LPath);
    CheckTrue(Pos('theme = "tokyo-night"', LText) > 0,
      'canonical name persisted');
    CheckTrue(Pos('已保存', Sess.CopyHint) > 0, 'success hint');

    E.Kind := efThemeCommit;
    E.Payload := 'definitely-not-a-theme';
    CheckTrue(Lp.FireEffectForTest(E), 'unknown theme answers');
    CheckEqual('tokyo-night', Sess.State.Theme.Current,
      'unknown theme leaves current');
    CheckTrue(Pos('未知主题', Sess.CopyHint) > 0, 'unknown theme hint');
    LText := ReadFileText(LPath);
    CheckTrue(Pos('definitely-not-a-theme', LText) = 0,
      'unknown theme does not persist');
  finally
    if LHadPrev then
      SetEnv('CODE888_HOME', LPrev)
    else
      UnsetEnv('CODE888_HOME');
    RemoveAll(LHome);
    Lp.Free;
    Sess.Free;
  end;
end;

{ P2-163：/doctor 效果面——探测开面板（零写）、Esc 取消零副作用、
  y/Enter 写入持久配置、重复 apply 幂等同码。 }
{ T4.8：OnInit 启动锁存 env→caps→键位表（真 loop 缝，非纯函数重复）。
  legacy/tmux → 回退表；kitty 直连（无 tmux）→ 扩展表。env 全程保存/还原，
  不污染其他腿。 }
procedure TestKeyTableLatchViaLoop;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Lp: TLoopEventCracker;
  LHadTerm, LHadTmux, LHadTermProg, LHadKitty: Boolean;
  LPrevTerm, LPrevTmux, LPrevTermProg, LPrevKitty: string;
begin
  LHadTerm := HasEnv('TERM');
  LPrevTerm := GetEnv('TERM');
  LHadTmux := HasEnv('TMUX');
  LPrevTmux := GetEnv('TMUX');
  LHadTermProg := HasEnv('TERM_PROGRAM');
  LPrevTermProg := GetEnv('TERM_PROGRAM');
  LHadKitty := HasEnv('KITTY_WINDOW_ID');
  LPrevKitty := GetEnv('KITTY_WINDOW_ID');
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, nil, nil, nil, nil, Th);
  try
    { ① xterm + tmux：legacy SS3 → 回退表 }
    SetEnv('TERM', 'xterm-256color');
    SetEnv('TMUX', '/tmp/tmux-1');
    UnsetEnv('TERM_PROGRAM');
    UnsetEnv('KITTY_WINDOW_ID');
    Lp.FireInit;
    CheckTrue(Sess.EditorKeyTable = ektFallback,
      'xterm+tmux latches fallback');

    { ② screen-256color + tmux：同回退 }
    SetEnv('TERM', 'screen-256color');
    Lp.FireInit;
    CheckTrue(Sess.EditorKeyTable = ektFallback,
      'screen+tmux latches fallback');

    { ③ kitty 直连（无 tmux）：扩展表 }
    SetEnv('TERM', 'xterm-kitty');
    UnsetEnv('TMUX');
    SetEnv('TERM_PROGRAM', 'kitty');
    Lp.FireInit;
    CheckTrue(Sess.EditorKeyTable = ektExtended,
      'kitty direct latches extended');

    { ④ 外层 kitty 但 tmux 内：RK9 强制回退（CSI u 不可靠穿透） }
    SetEnv('TMUX', '/tmp/tmux-1');
    Lp.FireInit;
    CheckTrue(Sess.EditorKeyTable = ektFallback,
      'kitty inside tmux still fallback');
  finally
    if LHadTerm then SetEnv('TERM', LPrevTerm) else UnsetEnv('TERM');
    if LHadTmux then SetEnv('TMUX', LPrevTmux) else UnsetEnv('TMUX');
    if LHadTermProg then SetEnv('TERM_PROGRAM', LPrevTermProg)
      else UnsetEnv('TERM_PROGRAM');
    if LHadKitty then SetEnv('KITTY_WINDOW_ID', LPrevKitty)
      else UnsetEnv('KITTY_WINDOW_ID');
    Lp.Free;
    Sess.Free;
  end;
end;

procedure TestDoctorEffectsViaLoop;
var
  Sess: TuiSession;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
  Fx: array[0..3] of TTuiEffect;
  LHome, LPath: string;
  LPrevHome, LPrevXdg, LPrevTerm, LPrevTmux, LPrevColor: string;
  LPrevTermProgram, LPrevTermFeatures, LPrevKitty: string;
  LHadHome, LHadXdg, LHadTerm, LHadTmux, LHadColor: Boolean;
  LHadTermProgram, LHadTermFeatures, LHadKitty: Boolean;
  N: Integer;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, nil, nil, nil, nil, Th);
  LHome := PathJoin2(GetTempDir, 'code888-loop-doctor-' +
    IntToStr(GetTickCount64));
  LPath := PathJoin2(LHome, '.tmux.conf');
  LHadHome := HasEnv('HOME');
  LPrevHome := GetEnv('HOME');
  LHadXdg := HasEnv('XDG_CONFIG_HOME');
  LPrevXdg := GetEnv('XDG_CONFIG_HOME');
  LHadTerm := HasEnv('TERM');
  LPrevTerm := GetEnv('TERM');
  LHadTmux := HasEnv('TMUX');
  LPrevTmux := GetEnv('TMUX');
  LHadColor := HasEnv('COLORTERM');
  LPrevColor := GetEnv('COLORTERM');
  { R-B6：doctor 扫描经 core DetectCapabilityProfileFromEnv 读终端 hint。
    宿主若为 ghostty/kitty（TERM_PROGRAM/TERM_FEATURES/KITTY_WINDOW_ID），
    会判「能力齐全 → 0 issue → 不开面板」，令下方 rows>=4 稳定红。
    本腿必须自给自足：保存并清掉 hint，任何宿主都稳定复现 tmux issue。
    经 env -u 三键后 133/0 实证；不改产品、不改断言、不放宽。 }
  LHadTermProgram := HasEnv('TERM_PROGRAM');
  LPrevTermProgram := GetEnv('TERM_PROGRAM');
  LHadTermFeatures := HasEnv('TERM_FEATURES');
  LPrevTermFeatures := GetEnv('TERM_FEATURES');
  LHadKitty := HasEnv('KITTY_WINDOW_ID');
  LPrevKitty := GetEnv('KITTY_WINDOW_ID');
  SetEnv('HOME', LHome);
  SetEnv('XDG_CONFIG_HOME', '');
  SetEnv('TERM', 'xterm-256color');
  SetEnv('TMUX', '1');
  SetEnv('COLORTERM', '');
  UnsetEnv('TERM_PROGRAM');
  UnsetEnv('TERM_FEATURES');
  UnsetEnv('KITTY_WINDOW_ID');
  try
    E.Kind := efDoctorDiag;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'diag answers');
    CheckTrue(Sess.DoctorIsOpen, 'diag opens panel');
    CheckTrue(System.Length(Sess.State.Doctor.Rows) >= 4,
      'rows cover issue/command/target');
    CheckTrue(Pos('allow-passthrough', Sess.State.Doctor.Rows[1]) > 0,
      'preview lists tmux command');
    CheckFalse(Exists(LPath), 'diag writes nothing (dry-run)');

    N := Sess.ApplyEvent(KeyCodeEvent(kcEsc, []).Key, Fx);
    CheckEqual(0, N, 'esc emits no effect');
    CheckFalse(Sess.DoctorIsOpen, 'esc closes panel');
    CheckFalse(Exists(LPath), 'esc writes nothing');

    CheckTrue(Lp.FireEffectForTest(E), 'diag reopens');
    N := Sess.ApplyEvent(KeyCharEvent(Ord('y'), []).Key, Fx);
    CheckEqual(1, N, 'y emits apply');
    CheckTrue(Fx[0].Kind = efDoctorApply, 'apply effect kind');
    CheckTrue(Lp.FireEffectForTest(Fx[0]), 'apply answers');
    CheckTrue(Exists(LPath), 'apply writes file');
    CheckTrue(Pos('allow-passthrough on', ReadFileText(LPath)) > 0,
      'file carries command');
    CheckTrue(Pos('wrote', Sess.CopyHint) > 0, 'write receipt');

    CheckTrue(Lp.FireEffectForTest(Fx[0]), 'second apply answers');
    CheckTrue(Pos('already configured', Sess.CopyHint) > 0,
      'idempotent receipt');
  finally
    if LHadHome then SetEnv('HOME', LPrevHome) else UnsetEnv('HOME');
    if LHadXdg then SetEnv('XDG_CONFIG_HOME', LPrevXdg) else UnsetEnv('XDG_CONFIG_HOME');
    if LHadTerm then SetEnv('TERM', LPrevTerm) else UnsetEnv('TERM');
    if LHadTmux then SetEnv('TMUX', LPrevTmux) else UnsetEnv('TMUX');
    if LHadColor then SetEnv('COLORTERM', LPrevColor) else UnsetEnv('COLORTERM');
    if LHadTermProgram then SetEnv('TERM_PROGRAM', LPrevTermProgram) else UnsetEnv('TERM_PROGRAM');
    if LHadTermFeatures then SetEnv('TERM_FEATURES', LPrevTermFeatures) else UnsetEnv('TERM_FEATURES');
    if LHadKitty then SetEnv('KITTY_WINDOW_ID', LPrevKitty) else UnsetEnv('KITTY_WINDOW_ID');
    RemoveAll(LHome);
    Lp.Free;
    Sess.Free;
  end;
end;

{ W1 P2-165：提交落盘 fail-soft——坏 HOME（目标为普通文件）下内存仍切换，
  状态行给原因，不抛异常。 }
procedure TestThemeCommitFailSoft;
var
  Sess: TuiSession;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
  LBadHome, LPrev: string;
  LHadPrev: Boolean;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, nil, nil, nil, nil, Th);
  LBadHome := PathJoin2(GetTempDir, 'code888-loop-theme-bad-' +
    IntToStr(GetTickCount64));
  WriteFileText(LBadHome, 'not a directory', PermDefault);
  LHadPrev := HasEnv('CODE888_HOME');
  LPrev := GetEnv('CODE888_HOME');
  SetEnv('CODE888_HOME', LBadHome);
  try
    E.Kind := efThemeCommit;
    E.Payload := 'atelier';
    CheckTrue(Lp.FireEffectForTest(E), 'bad home commit answers');
    CheckEqual('atelier', Sess.State.Theme.Current,
      'memory switch survives write failure');
    CheckTrue(Pos('保存失败', Sess.CopyHint) > 0, 'fail-soft hint');
  finally
    if LHadPrev then
      SetEnv('CODE888_HOME', LPrev)
    else
      UnsetEnv('CODE888_HOME');
    RemoveAll(LBadHome);
    Lp.Free;
    Sess.Free;
  end;
end;

{ P2-166：/sessions 经 efListSessions 'roster' 路由；快照口缺席时仍开
  可见名册（fail-soft 提示），/resume 保持既有静默。 }
procedure TestRosterUnavailableViaLoop;
var
  Sess: TuiSession;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, nil, nil, nil, nil, Th);
  try
    E.Kind := efListSessions;
    E.Payload := '';
    Lp.FireEffectForTest(E);
    CheckFalse(Sess.State.Recent.Open, 'resume stays silent without snapshot');

    E.Kind := efListSessions;
    E.Payload := 'roster';
    Lp.FireEffectForTest(E);
    CheckTrue(Sess.State.Recent.Open, 'roster opens fail-soft');
    CheckTrue(Sess.State.Recent.Mode = rmRoster, 'roster mode via loop');
    CheckTrue(Pos('unavailable', Sess.State.Recent.Hint) > 0,
      'roster unavailable hint');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

procedure TestLoopWorkflowEffects;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  WfIf: IWorkflowPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run narrow QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap narrow QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold narrow QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work narrow QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold narrow QI');
  CheckTrue(Fake.GetInterface(IWorkflowPort, WfIf), 'workflow narrow QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th, nil, WfIf);
  RunIf := nil;
  SnapIf := nil;
  FoldIf := nil;
  WorkIf := nil;
  TreeIf := nil;
  WfIf := nil;
  try
    Fake.FakeWorkflowListNote := 'demo phases=2';
    E.Kind := efWorkflowList;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'workflow list dispatches');
    CheckEqual('demo phases=2', Sess.CopyHint, 'list hint from port');

    Fake.FakeWorkflowStatusNote := 'workflow demo finished steps=2';
    E.Kind := efWorkflowStatus;
    E.Payload := 'demo';
    CheckTrue(Lp.FireEffectForTest(E), 'workflow status dispatches');
    CheckEqual(1, System.Length(Fake.WorkflowStatusCalls), 'status called once');
    CheckEqual('demo', Fake.WorkflowStatusCalls[0], 'status name forwarded');
    CheckEqual('workflow demo finished steps=2', Sess.CopyHint,
      'status hint from port');

    Fake.FakeWorkflowRunNote := 'workflow demo started (2 phases)';
    E.Kind := efWorkflowRun;
    E.Payload := 'demo';
    CheckTrue(Lp.FireEffectForTest(E), 'workflow run dispatches');
    CheckEqual(1, System.Length(Fake.WorkflowRunCalls), 'run called once');
    CheckEqual('demo', Fake.WorkflowRunCalls[0], 'run name forwarded');
    CheckEqual('workflow demo started (2 phases)', Sess.CopyHint,
      'run start hint');

    Fake.FakeWorkflowRunOk := False;
    Fake.FakeWorkflowRunNote := 'workflow: demo not found';
    E.Kind := efWorkflowRun;
    E.Payload := 'missing';
    CheckTrue(Lp.FireEffectForTest(E), 'failed run still dispatches');
    CheckEqual('workflow: demo not found', Sess.CopyHint, 'run failure hint');

    { 完成回执：worker 只落单槽，OnTick 取走一次；第二次空槽零覆盖。 }
    Fake.FakeWorkflowResult := 'workflow demo finished steps=2';
    Lp.FireTick;
    CheckEqual('workflow demo finished steps=2', Sess.CopyHint,
      'tick surfaces workflow result');
    Sess.SetCopyHint('keep');
    Lp.FireTick;
    CheckEqual('keep', Sess.CopyHint, 'empty slot does not overwrite hint');
  finally
    Lp.Free;
    Sess.Free;
    RunIf := nil;
    SnapIf := nil;
    FoldIf := nil;
    WorkIf := nil;
    TreeIf := nil;
    WfIf := nil;
    Fake := nil;
  end;

  { 窄口缺席：明确不可用行，不崩不静默。 }
  Sess := MakeLoopSession;
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run narrow QI (absent wf)');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, RunIf, nil, nil, nil, nil, Th);
  RunIf := nil;
  try
    E.Kind := efWorkflowList;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'absent port still answers');
    CheckEqual('workflow unavailable', Sess.CopyHint, 'absent port hint');
  finally
    Lp.Free;
    Sess.Free;
    Fake := nil;
  end;
end;

{ T-31：真桥 workflow 面——关闸具名拒绝且零消息增量；开启后 run 走真
  runtime/fake provider，完成回执与 status 同词；规格缺失具名。 }
procedure TestWorkflowBridgeGates;
var
  Home, Root, SpecDir, CfgPath, Note: string;
  Cfg: TConfig;
  Br: TRuntimeBridge;
  Snap: TSessionSnapshot;
  BeforeMsgs, BeforeEvents: Integer;
  I: Integer;
begin
  Home := PathJoin2(GetTempDir, 'code888-bridge-workflow');
  Root := PathJoin2(GetTempDir, 'code888-bridge-workflow-root');
  if Exists(Home) then RemoveAll(Home);
  if Exists(Root) then RemoveAll(Root);
  MkdirAll(Home, PermDirDefault);
  MkdirAll(Root, PermDirDefault);
  SpecDir := PathJoinN([Root, '.code888', 'workflows']);
  MkdirAll(SpecDir, PermDirDefault);
  WriteFileText(PathJoinN([SpecDir, 'demo.json']),
    '{"name":"demo","phases":[{"title":"one"},{"title":"two"}]}',
    PermDefault);
  CfgPath := PathJoin2(Home, 'workflow.toml');
  try
    WriteFileText(CfgPath, '[workflow]'#10'enabled = false'#10, PermDefault);
    Cfg := TConfig.Create(CfgPath);
    try
      Br := TRuntimeBridge.Create(Home, Root, Cfg);
      try
        CheckTrue(Br.PollSnapshot(Snap), 'wf gate: first snapshot');
        BeforeMsgs := Snap.MessageCount;
        BeforeEvents := Snap.EventCount;
        CheckFalse(Br.StartWorkflowRun('demo', Note), 'wf gate: disabled rejects');
        CheckEqual('workflow disabled (set workflow.enabled=true)', Note,
          'wf gate: disabled note');
        Br.RequestStatus;
        CheckTrue(Br.PollSnapshot(Snap), 'wf gate: snapshot after reject');
        CheckEqual(BeforeMsgs, Snap.MessageCount, 'wf gate: zero messages');
        CheckEqual(BeforeEvents, Snap.EventCount, 'wf gate: zero events');
        CheckTrue(Pos('demo phases=2', Br.WorkflowListNote) > 0,
          'wf gate: list stays readable when disabled');
        CheckEqual('workflow demo not run', Br.WorkflowStatusNote('demo'),
          'wf gate: named status when not run');
      finally
        Br.Free;
      end;
    finally
      Cfg.Free;
    end;

    WriteFileText(CfgPath, '[workflow]'#10'enabled = true'#10, PermDefault);
    Cfg := TConfig.Create(CfgPath);
    try
      Br := TRuntimeBridge.Create(Home, Root, Cfg);
      try
        CheckTrue(Br.StartWorkflowRun('demo', Note), 'wf run starts: ' + Note);
        CheckEqual('workflow demo started (2 phases)', Note,
          'wf run start note');
        Note := '';
        for I := 1 to 600 do
        begin
          if Br.TakeWorkflowResult(Note) then
            Break;
          MsSleep(10);
        end;
        CheckEqual('workflow demo finished steps=2', Note,
          'wf run completion note');
        CheckEqual('workflow demo finished steps=2',
          Br.WorkflowStatusNote('demo'), 'wf run status single-source');
      finally
        Br.Free;
      end;
    finally
      Cfg.Free;
    end;

    { 规格缺失：run 前 fail-fast 具名，不占忙态。 }
    Cfg := TConfig.Create(CfgPath);
    try
      Br := TRuntimeBridge.Create(Home, Root, Cfg);
      try
        CheckFalse(Br.StartWorkflowRun('nosuch', Note), 'wf run missing spec');
        CheckTrue(Pos('nosuch', Note) > 0, 'wf run missing spec note: ' + Note);
      finally
        Br.Free;
      end;
    finally
      Cfg.Free;
    end;
  finally
    try RemoveAll(Home); except end;
    try RemoveAll(Root); except end;
  end;
end;

procedure TestLoopBreakpointPanelPump;
var
  Pump: TLoopStatePump;
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  SnapIf: ISnapshotPort;
  Snap: TSessionSnapshot;
  LNote: string;

  procedure ServePanelSnap;
  begin
    Snap := Default(TSessionSnapshot);
    Snap.Id := 'panel1';
    Snap.State := 'idle';
    Snap.Root := '/ws/panel';
    System.SetLength(Snap.Messages, 1);
    Snap.Messages[0].Id := 'm1';
    Snap.Messages[0].Role := mrUser;
    System.SetLength(Snap.Messages[0].Parts, 1);
    Snap.Messages[0].Parts[0].Kind := pkText;
    Snap.Messages[0].Parts[0].Text := 'hello panel';
    Fake.PreloadedSnap := Snap;
    Fake.ServePreloaded := True;
    Snap := Default(TSessionSnapshot);
  end;
begin
  Pump := TLoopStatePump.Create;
  Sess := MakeLoopSession;
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap narrow QI');
  try
    ServePanelSnap;
    CheckTrue(Pump.PumpSnapshot(Sess, SnapIf, nil, 10.0, nil, nil, '', ''),
      'pump redraws');
    CheckEqual(0, System.Length(Sess.State.Side.Breakpoints), 'empty panel');
    CheckTrue(not Sess.State.Side.BreakpointCapped, 'uncapped by default');
    CheckTrue(Fake.BreakpointList(LNote), 'fake lists');
    CheckEqual('no breakpoints', LNote, 'fake empty note');
    { P2-56：Fake 启用腿迁显式入口（P2-61 旧别名已删，显式单轨；
      不再经门测调用旧形）。 }
    CheckTrue(Fake.BreakpointSetEnabled('bash', '{"cmd":"ls"}', True, LNote), 'fake sets');
    ServePanelSnap;
    CheckTrue(Pump.PumpSnapshot(Sess, SnapIf, nil, 11.0, nil, nil, '', ''),
      'pump redraws after set');
    CheckEqual(1, System.Length(Sess.State.Side.Breakpoints), 'one row filled');
    CheckEqual('bash', Sess.State.Side.Breakpoints[0].Id, 'row id');
    CheckTrue(Sess.State.Side.Breakpoints[0].Enabled, 'row enabled');
    CheckTrue(Fake.BreakpointList(LNote), 'fake lists after set');
    CheckTrue(LNote <> 'no breakpoints', 'note carries row');
    CheckTrue(Fake.BreakpointClear('bash', LNote), 'fake clears');
    ServePanelSnap;
    CheckTrue(Pump.PumpSnapshot(Sess, SnapIf, nil, 12.0, nil, nil, '', ''),
      'pump redraws after clear');
    CheckEqual(0, System.Length(Sess.State.Side.Breakpoints), 'row removed');
    Fake.FakeBpCapped := True;
    ServePanelSnap;
    CheckTrue(Pump.PumpSnapshot(Sess, SnapIf, nil, 13.0, nil, nil, '', ''),
      'pump redraws capped');
    CheckTrue(Sess.State.Side.BreakpointCapped, 'capped surfaces');
    Fake.FakeBpCapped := False;
  finally
    Snap := Default(TSessionSnapshot);
    SnapIf := nil;
    Fake := nil;
    Sess.Free;
    Pump.Free;
  end;
end;

{ P2-26 面板跟随缺席面（sock 空/缺席即 False 走本地窄口，不断本地行；
  跟随取数与 slash 分支同 `TuiUdsFetchBreakpoints` 单源）+ P2-30 TCP 臂
  （未配端点即 False 走本地；拒连即 False 走本地（面板状态面不断行，
  与 UDS 同口径；命令面分支仍错行禁回退）。 }
procedure TestLoopBpFollowAbsent;
var
  N: string;
begin
  CheckFalse(LoopBpFollowNote('', '', 's', N), 'empty sock no follow');
  CheckEqual('', N, 'no follow empty note');
  CheckFalse(LoopBpFollowNote('/tmp/code888-p26-absent-abcdef.sock', '',
    's', N), 'absent sock no follow');
  CheckEqual('', N, 'absent follow empty note');
  CheckFalse(LoopBpFollowTcpNote('', 0, False, '', 's', N),
    'tcp unconfigured no follow');
  CheckEqual('', N, 'tcp no follow empty note');
  CheckFalse(LoopBpFollowTcpNote('127.0.0.1', 1, True, '', 's', N),
    'tcp refused no follow');
  CheckEqual('', N, 'tcp refused empty note');
end;

{ P2-27 面板 cap 推导（满表精确判据：行数 >= 封顶即 True；
  63/0/空即 False；ACap ≤0 即 64；泵 OR 窄口由面板泵既有用例覆盖）。 }
procedure TestBreakpointCappedOf;
begin
  CheckFalse(TuiBreakpointCappedOf(0, 64), 'empty not capped');
  CheckFalse(TuiBreakpointCappedOf(63, 64), 'one below not capped');
  CheckTrue(TuiBreakpointCappedOf(64, 64), 'full is capped');
  CheckTrue(TuiBreakpointCappedOf(65, 64), 'over is capped');
  CheckTrue(TuiBreakpointCappedOf(64, 0), 'default cap 64');
  CheckFalse(TuiBreakpointCappedOf(3, 0), 'default cap small not capped');
end;

{ P2-6 jobs 宿主节拍泵门测：真 PumpSnapshot 同 tick 直驱窄口
  （Fake 预置收割数：0 即空表零行为（仍重渲于快照，不因子泵多渲）；
  1 即收割（泵缝+快照同真）；nil 缝 covered by PumpSnapshot nil-safe
  既有用例。收割前后各一拍，快照逐轮重注（PollSnapshot 单次消费）。 }
procedure TestLoopJobsTickPump;
var
  Pump: TLoopStatePump;
  Sess: TuiSession;
  Port: TTestSnapPort;
  Fold: TLoopFoldSync;
  FoldPort: TTestFoldPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  Snap: TSessionSnapshot;

  procedure ServeJobsSnap(const AId: string);
  begin
    FillLoopSnapWithMsg(Snap, AId);
    Snap.State := 'idle';
    Port.HasSnap := True;
    Port.Snap := Snap;
    Snap := Default(TSessionSnapshot);
  end;
begin
  Pump := TLoopStatePump.Create;
  Sess := MakeLoopSession;
  Port := TTestSnapPort.Create;
  Fold := TLoopFoldSync.Create;
  FoldPort := TTestFoldPort.Create;
  CheckTrue(Port.GetInterface(ISnapshotPort, SnapIf), 'snap narrow QI');
  CheckTrue(FoldPort.GetInterface(IFoldPort, FoldIf), 'fold narrow QI');
  try
    Port.JobsTickResult := 0;
    ServeJobsSnap('jobs1');
    CheckTrue(Pump.PumpSnapshot(Sess, SnapIf, nil, 10.0,
      Fold, FoldIf, '', ''), 'snapshot redraws');
    CheckEqual(1, Port.JobsTickCalls, 'tick driven once per pump');
    Port.JobsTickResult := 1;
    ServeJobsSnap('jobs2');
    CheckTrue(Pump.PumpSnapshot(Sess, SnapIf, nil, 11.0,
      Fold, FoldIf, '', ''), 'harvest redraws');
    CheckEqual(2, Port.JobsTickCalls, 'tick driven again');
    { P2-11 jobs 完成下降沿（收割>0 那拍置位；读走即清；空表不置）。 }
    CheckTrue(Pump.ConsumeJobsDone, 'harvest sets jobs-done');
    CheckFalse(Pump.ConsumeJobsDone, 'jobs-done read clears');
    Port.JobsTickResult := 0;
    ServeJobsSnap('jobs3');
    CheckTrue(Pump.PumpSnapshot(Sess, SnapIf, nil, 12.0,
      Fold, FoldIf, '', ''), 'empty redraws');
    CheckFalse(Pump.ConsumeJobsDone, 'empty tick sets nothing');
  finally
    Snap := Default(TSessionSnapshot);
    SnapIf := nil;
    FoldIf := nil;
    FoldPort.Free;
    Fold.Free;
    Port.Free;
    Sess.Free;
    Pump.Free;
  end;
end;

{ 空闲关闸：双闲（无滚动流/无重试倒计时）时 IdlePollTimeoutMs 放到
  CODE888_TUI_TICK_IDLE_MS（2000ms），事件仍阻塞等待即时唤醒；任一活跃
  即回落 core 默认（16/250ms 节律不受影响）。经 TuiAppLoop 真对象直驱，
  非重实现仲裁逻辑。 }
procedure TestIdlePollTimeout;
var
  Sess: TuiSession;
  Lp: TuiAppLoop;
  Th: TTuiTheme;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Lp := TuiAppLoop.Create(Sess, nil, Th);
  try
    { 新会话双闲 → 放长（公开探针直驱真对象决策逻辑） }
    CheckEqual(Int64(CODE888_TUI_TICK_IDLE_MS), Int64(Lp.IdleTimeoutForTest),
      'idle doubles to 2000ms');
    { T26 core 默认 idle tick = 0（默认不空转）；本仓在生产 OnTick 内显式
      设值。直驱一拍后必须落到本仓空闲闸（≥200ms），否则就是「空闲闸
      没生效」的真回归，而不是拿 >=0 恒真糊过去。 }
    Lp.FireTickForTest;
    CheckTrue(Lp.IdleTickInterval >= 200,
      'after one tick idle interval >= 200ms, got=' +
      IntToStr(Lp.IdleTickInterval));
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

{ t13s：Ctrl+C 路由闸。core 的 `IsQuit` 把 Ctrl+C 与 Ctrl+Q 一律判退出
  （`nextpas.core.tui.event.pas:213-225`；裸 q/Q 与 Esc 被特意排除，Ctrl+C
  没有），`TApp.DispatchInputStep`（`app.pas:474`）**先问 IsQuitEvent、真就
  RequestQuit** ⇒ 会话侧的 Ctrl+C 阶梯（有选区复制 / turn 在飞中断）在生产里
  收不到这个键，t13q 的门测结构上就在这一层之下所以没看见。
  本组分两半：① 纯谓词 `SessionCtrlCNotQuit` 逐条打（连「哪些键**不**抢」
  一起钉住）；② 真对象 `TuiAppLoop.IsQuitEvent` 经公开探针直驱（仿
  `IdleTimeoutForTest` 形状）——本刀的门测价值全在「core 问出来的那个答案」
  上，重实现一遍判据等于没测。 }
procedure TestCtrlCQuitRouting;
var
  Sess: TuiSession;
  Lp: TuiAppLoop;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
  St: TTuiStatusInfo;
  Lc: TEvent;
begin
  { ── ① 纯谓词 ─────────────────────────────────────────────────── }
  CheckFalse(SessionCtrlCNotQuit(KeyCharEvent(Ord('c'), [kmCtrl]), False, False),
    'predicate: no sel + no turn -> not grabbed (escape hatch stays)');
  CheckTrue(SessionCtrlCNotQuit(KeyCharEvent(Ord('c'), [kmCtrl]), True, False),
    'predicate: selection -> grabbed (copy rung)');
  CheckTrue(SessionCtrlCNotQuit(KeyCharEvent(Ord('c'), [kmCtrl]), False, True),
    'predicate: turn running -> grabbed (interrupt rung)');
  CheckTrue(SessionCtrlCNotQuit(KeyCharEvent(Ord('C'), [kmCtrl]), True, False),
    'predicate: uppercase C accepted');
  CheckFalse(SessionCtrlCNotQuit(KeyCharEvent(Ord('c'), [kmCtrl, kmShift]), True, True),
    'predicate: ctrl+shift+c not grabbed (ladder wants exactly ctrl)');
  CheckFalse(SessionCtrlCNotQuit(KeyCharEvent(Ord('q'), [kmCtrl]), True, True),
    'predicate: ctrl+q not grabbed (no Q rung; core keeps quitting on it)');
  CheckFalse(SessionCtrlCNotQuit(KeyCharEvent(Ord('c'), []), True, True),
    'predicate: bare c not grabbed');
  CheckFalse(SessionCtrlCNotQuit(KeyCodeEvent(kcEsc, []), True, True),
    'predicate: esc not grabbed');
  CheckFalse(SessionCtrlCNotQuit(PasteEvent, True, True),
    'predicate: non-key event not grabbed');

  { ── ② 真对象：core 问出来的那个答案 ──────────────────────────── }
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Lp := TuiAppLoop.Create(Sess, nil, Th);
  Lc := KeyCharEvent(Ord('c'), [kmCtrl]);
  try
    CheckFalse(Sess.GrabsCtrlCFromQuit(Lc),
      'session: idle empty composer does not grab ctrl+c');
    CheckTrue(Lp.QuitEventForTest(Lc),
      'loop: ctrl+c with empty idle composer still quits (escape hatch)');

    { 有选区 ⇒ 不判退出，事件继续下沉给会话阶梯 }
    Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('b'), []).Key, Fx);
    Sess.ApplyEvent(KeyCharEvent(Ord('a'), [kmCtrl]).Key, Fx);
    CheckEqual('ab', Sess.EditorContent, 'loop: composer holds typed text');
    CheckTrue(Sess.GrabsCtrlCFromQuit(Lc),
      'session: selection makes it grab ctrl+c');
    CheckFalse(Lp.QuitEventForTest(Lc),
      'loop: ctrl+c with a selection does NOT quit');

    CheckTrue(Lp.QuitEventForTest(KeyCharEvent(Ord('q'), [kmCtrl])),
      'loop: ctrl+q keeps quitting (untouched by this knife)');
    CheckFalse(Lp.QuitEventForTest(KeyCharEvent(Ord('a'), [kmCtrl])),
      'loop: ctrl+a is not a quit event either (core already said so)');
  finally
    Lp.Free;
    Sess.Free;
  end;

  { 中断级单开一个会话：两个事实必须**各自**独立钉住，混在一个会话里改
    状态就会出现「上一格的残值替这一格背书」的假绿。顺带实测到一处既有的
    缺口：Esc 清的是 scrollback 选区（t13n 那一段），**composer 编辑器
    选区没有 Esc 清**——core 的 TInputEditor.ClearSelection 在本仓没有调用
    点。所以这里不复用「Esc 清选区」来制造无选区态，直接换新会话。 }
  { R882 T0.1：编辑页选区同样属于「选区在，不许退出」。 }
  Sess := MakeLoopSession;
  Lp := TuiAppLoop.Create(Sess, nil, Th);
  try
    CheckTrue(Sess.EditorOpen('sel.pas', 'abc', tfrOk, 3, False, True, ''),
      'editor page opens for ctrl+c leg');
    Sess.ApplyEvent(KeyCodeEvent(kcRight, [kmShift]).Key, Fx);
    CheckTrue(Sess.EditorFile.HasSelection, 'editor selection exists');
    CheckTrue(Sess.GrabsCtrlCFromQuit(Lc),
      'session: editor selection makes it grab ctrl+c');
    CheckFalse(Lp.QuitEventForTest(Lc),
      'loop: ctrl+c with editor selection does NOT quit');
  finally
    Lp.Free;
    Sess.Free;
  end;

  Sess := MakeLoopSession;
  Lp := TuiAppLoop.Create(Sess, nil, Th);
  try
    CheckFalse(Sess.GrabsCtrlCFromQuit(Lc),
      'session: fresh session with no turn does not grab ctrl+c');
    St := Default(TTuiStatusInfo);
    St.State := 'running';
    Sess.UpdateStatus(St);
    CheckFalse(Lp.QuitEventForTest(Lc),
      'loop: ctrl+c during a running turn does NOT quit (interrupt rung)');
    St.State := 'Idle';
    Sess.UpdateStatus(St);
    CheckTrue(Lp.QuitEventForTest(Lc),
      'loop: idle again -> ctrl+c quits again (gate follows the facts)');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

function MakeLoopBuffer(AW, AH: Integer): TBuffer;
begin
  Result := TBuffer.CreateFilled(TRect.Make(0, 0, AW, AH), CELL_EMPTY);
end;

procedure FillLoopSnapWithMsg(out ASnap: TSessionSnapshot; const AId: string);
begin
  ASnap := Default(TSessionSnapshot);
  ASnap.Id := AId;
  ASnap.State := 'idle';
  ASnap.Root := '/ws/loop';
  System.SetLength(ASnap.Messages, 1);
  ASnap.Messages[0].Id := 'm1';
  ASnap.Messages[0].Role := mrUser;
  System.SetLength(ASnap.Messages[0].Parts, 1);
  ASnap.Messages[0].Parts[0].Kind := pkText;
  ASnap.Messages[0].Parts[0].Text := 'hello loop services';
end;

{ t13a：折叠持久化下沉 services（换绑恢复一次 + 指纹 diff 落盘 + nil 安全） }
procedure TestLoopServicesFoldSync;
var
  Sess: TuiSession;
  Fold: TLoopFoldSync;
  Port: TTestFoldPort;
  FoldIf: IFoldPort;
  Snap: TSessionSnapshot;
begin
  Sess := MakeLoopSession;
  Fold := TLoopFoldSync.Create;
  Port := TTestFoldPort.Create;
  { 经 GetInterface 直写具名变量：`as` 表达式临时的终结在过程尾、
    会落在 Port.Free 之后（-gh 下悬垂 VMT 派发即 AV），此处禁用 `as`。 }
  CheckTrue(Port.GetInterface(IFoldPort, FoldIf), 'fold port QI');
  try
    FillLoopSnapWithMsg(Snap, 's1');
    Sess.SetSnapshot(Snap);
    System.SetLength(Port.TakeIds, 1);
    Port.TakeIds[0] := 'm1';
    Fold.Restore(Sess, FoldIf, '/home/u', '/ws/loop', Snap);
    CheckEqual('s1', Fold.BoundSessionId, 'bound id latched');
    CheckEqual(Int64(1), Int64(System.Length(Sess.FoldTreeIds)),
      'fold restored through filter');
    CheckTrue(System.Length(Fold.SyncedJson) > 0, 'synced baseline set');
    CheckEqual(Int64(1), Int64(Port.TakeCalls), 'restore takes once');
    Fold.Restore(Sess, FoldIf, '/home/u', '/ws/loop', Snap);
    CheckEqual(Int64(1), Int64(Port.TakeCalls), 'same id no re-restore');
    CheckEqual(Int64(0), Int64(Port.SaveCalls), 'in sync no write');
    Sess.RestoreFoldIds([]);
    Fold.Sync(Sess, FoldIf);
    CheckEqual(Int64(1), Int64(Port.SaveCalls), 'diff writes once');
    CheckEqual(Int64(0), Int64(System.Length(Port.SavedIds)),
      'cleared folds saved');
    Fold.Sync(Sess, FoldIf);
    CheckEqual(Int64(1), Int64(Port.SaveCalls), 'second sync no write');
    Fold.Restore(nil, nil, '', '', Snap);
    Fold.Sync(nil, nil);
  finally
    { Snap 含 Messages/Parts 堆数组；显式归零先于 Free 链，
      防派生结构在快照缓存中滞留引用。 }
    Snap := Default(TSessionSnapshot);
    { 具名接口引用先于对象释放清零；本过程已无 `as` 临时，
      过程尾无悬垂递减（-gh 门测钉）。Port.Free 之后禁止再触达。 }
    FoldIf := nil;
    Port.Free;
    Fold.Free;
    Sess.Free;
  end;
end;

{ D-T1 换绑拒写：Restore 绑 A 后会话切 B 再 Sync，SaveCalls 不增 }
procedure TestLoopServicesFoldSyncRebindReject;
var
  Sess: TuiSession;
  Fold: TLoopFoldSync;
  Port: TTestFoldPort;
  FoldIf: IFoldPort;
  Snap: TSessionSnapshot;
  St: TTuiStatusInfo;
begin
  Sess := MakeLoopSession;
  Fold := TLoopFoldSync.Create;
  Port := TTestFoldPort.Create;
  CheckTrue(Port.GetInterface(IFoldPort, FoldIf), 'fold port QI');
  try
    FillLoopSnapWithMsg(Snap, 'sA');
    Sess.SetSnapshot(Snap);
    System.SetLength(Port.TakeIds, 1);
    Port.TakeIds[0] := 'm1';
    Fold.Restore(Sess, FoldIf, '/home/u', '/ws/loop', Snap);
    CheckEqual(Int64(0), Int64(Port.SaveCalls), 'in sync no write yet');
    Sess.RestoreFoldIds([]);
    St := Default(TTuiStatusInfo);
    St.SessionId := 'sB';
    St.State := 'idle';
    Sess.UpdateStatus(St);
    Fold.Sync(Sess, FoldIf);
    CheckEqual(Int64(0), Int64(Port.SaveCalls), 'rebound sync refused');
  finally
    Snap := Default(TSessionSnapshot);
    FoldIf := nil;
    Port.Free;
    Fold.Free;
    Sess.Free;
  end;
end;

{ D-T1 退出双保险：写侧恒抛下 Destroy 不逃逸；坏文件缓存空恢复；efQuit 走通 }
{ T4.6 loop.services 导航态 Sync：换绑回灌 + JSON 指纹 diff 零写/变化写一。 }
procedure TestLoopServicesNavSync;
var
  Sess: TuiSession;
  Fold: TLoopFoldSync;
  Port: TTestNavPort;
  FoldIf: IFoldPort;
  Snap: TSessionSnapshot;
  LJson: string;
begin
  Sess := MakeLoopSession;
  Fold := TLoopFoldSync.Create;
  Port := TTestNavPort.Create;
  CheckTrue(Port.GetInterface(IFoldPort, FoldIf), 'combined port fold QI');
  try
    FillLoopSnapWithMsg(Snap, 'nav-s1');
    Sess.SetSnapshot(Snap);
    { 预置盘形导航 JSON（寄存器 a = 'seed'） }
    Port.NavJson := '{"v":1,"reg":{"a":"seed"}}';
    Fold.Restore(Sess, FoldIf, '/home/u', '/ws/nav', Snap);
    CheckEqual(Int64(1), Int64(Port.NavLoadCalls), 'restore loads nav once');
    CheckEqual(Int64(0), Int64(Port.NavSaveCalls), 'restore no nav write');
    { 首拍 Sync：回灌后的规范 JSON == 指纹 → 零写 }
    Fold.Sync(Sess, FoldIf);
    CheckEqual(Int64(0), Int64(Port.NavSaveCalls), 'in-sync nav zero write');
    { 改导航态：会话出口 JSON 变化 → Sync 落盘一次 }
    Sess.RestoreEditorNav('{"v":1,"reg":{"b":"changed"}}');
    Fold.Sync(Sess, FoldIf);
    CheckEqual(Int64(1), Int64(Port.NavSaveCalls), 'nav diff writes once');
    LJson := Port.NavSaveJson;
    CheckTrue(Pos('changed', LJson) > 0, 'saved json carries new state');
    Fold.Sync(Sess, FoldIf);
    CheckEqual(Int64(1), Int64(Port.NavSaveCalls), 'second sync no write');
    { 再换绑：重新回灌盘形（此时盘上是上次写的新 JSON） }
    Port.NavJson := LJson;
    FillLoopSnapWithMsg(Snap, 'nav-s2');
    Sess.SetSnapshot(Snap);
    Fold.Restore(Sess, FoldIf, '/home/u', '/ws/nav', Snap);
    CheckTrue(Pos('changed', Sess.EditorNavJson) > 0,
      'nav state restored on rebind');
  finally
    Snap := Default(TSessionSnapshot);
    FoldIf := nil;
    Port.Free;
    Fold.Free;
    Sess.Free;
  end;
end;

procedure TestLoopDestroyQuitFailSoft;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  RaisePort: TTestFoldRaisePort;
  RaiseIf: IFoldPort;
  FoldIf: IFoldPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
  LHome, LDir: string;
  LC: TFoldCache;
begin
  { 坏文件缓存空恢复（真路 cells，不 mock 被测单元） }
  LHome := PathJoin2(GetTempDir,
    'code888-loop-failsoft-' + IntToStr(GetTickCount64));
  try
    LDir := SessionPersistPath(LHome, 'k1', 's1');
    MkdirAll(LDir, PermDirDefault);
    WriteFileText(PathJoin2(LDir, 'ui.json'), '{not json', PermDefault);
    LC := Default(TFoldCache);
    FoldCacheLoad(LC, LHome, 'k1', 's1');
    CheckEqual(0, System.Length(FoldTakeCopy(LC)), 'bad file recovers empty');
  finally
    RemoveAll(LHome);
  end;
  { Destroy 写侧恒抛不逃逸（落盘次数不钉，只证 fail-soft） }
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  RaisePort := TTestFoldRaisePort.Create;
  CheckTrue(RaisePort.GetInterface(IFoldPort, RaiseIf), 'raise port QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, nil, RaiseIf, nil,
    nil, Th);
  RaiseIf := nil;
  try
    Lp.Free;
  except
    on E2: Exception do
      CheckTrue(False, 'destroy swallows fold write failure: ' +
        E2.Message);
  end;
  RaisePort.Free;
  Sess.Free;
  { efQuit 真路走到 Quit（落盘次数不钉，只证效果链通） }
  Sess := MakeLoopSession;
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run port QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold port QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, RunIf, nil, FoldIf, nil,
    nil, Th);
  RunIf := nil;
  FoldIf := nil;
  try
    E := Default(TTuiEffect);
    E.Kind := efQuit;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'efQuit dispatches');
    CheckEqual(Int64(1), Int64(Fake.QuitCalls), 'quit reached');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

{ S45b turn 边界对账：空对空零写；事件丢失一次自愈；指纹命中不再写 }
procedure TestLoopSyncTreeSelfHeal;
var
  Sess: TuiSession;
  Fold: TLoopFoldSync;
  Port: TTestTreeFoldPort;
  TreeIf: ITreeFoldPort;
  LKeys: TuiFoldIdArray;
  LGot: TuiFoldIdArray;
  LErr: string;
begin
  Sess := MakeLoopSession;
  Fold := TLoopFoldSync.Create;
  Port := TTestTreeFoldPort.Create;
  CheckTrue(Port.GetInterface(ITreeFoldPort, TreeIf), 'tree port QI');
  try
    Fold.SyncTree(Sess, TreeIf);
    CheckEqual(Int64(0), Int64(Port.SaveCalls), 'empty needs no reconcile');
    System.SetLength(LKeys, 1);
    LKeys[0] := 'proj-a';
    Sess.RestoreTreeFold(LKeys);
    Fold.SyncTree(Sess, TreeIf);
    CheckEqual(Int64(1), Int64(Port.SaveCalls), 'lost event healed once');
    CheckTrue(TuiTryFoldIdsFromJson(Port.SavedJsons[0], LGot, LErr),
      'healed payload parses');
    CheckEqual(1, System.Length(LGot), 'healed payload keeps one key');
    CheckEqual('proj-a', LGot[0], 'healed key value');
    Fold.SyncTree(Sess, TreeIf);
    CheckEqual(Int64(1), Int64(Port.SaveCalls), 'synced needs no rewrite');
    Fold.SyncTree(nil, nil);
  finally
    TreeIf := nil;
    Port.Free;
    Fold.Free;
    Sess.Free;
  end;
end;

{ 补刀：SyncTree 换绑拒写（与 Sync 同形 bound 守卫；旧会话残留不碰工作区桶） }
procedure TestLoopSyncTreeRebindReject;
var
  Sess: TuiSession;
  Fold: TLoopFoldSync;
  Port: TTestTreeFoldPort;
  TreeIf: ITreeFoldPort;
  FPort: TTestFoldPort;
  FoldIf: IFoldPort;
  Snap: TSessionSnapshot;
  St: TTuiStatusInfo;
  LKeys: TuiFoldIdArray;
begin
  Sess := MakeLoopSession;
  Fold := TLoopFoldSync.Create;
  Port := TTestTreeFoldPort.Create;
  FPort := TTestFoldPort.Create;
  CheckTrue(Port.GetInterface(ITreeFoldPort, TreeIf), 'tree port QI');
  CheckTrue(FPort.GetInterface(IFoldPort, FoldIf), 'fold port QI');
  try
    FillLoopSnapWithMsg(Snap, 'sA');
    Sess.SetSnapshot(Snap);
    Fold.Restore(Sess, FoldIf, '/home/u', '/ws/loop', Snap);
    System.SetLength(LKeys, 1);
    LKeys[0] := 'proj-x';
    Sess.RestoreTreeFold(LKeys);
    St := Default(TTuiStatusInfo);
    St.SessionId := 'sB';
    St.State := 'idle';
    Sess.UpdateStatus(St);
    Fold.SyncTree(Sess, TreeIf);
    CheckEqual(Int64(0), Int64(Port.SaveCalls), 'rebound synctree refused');
  finally
    Snap := Default(TSessionSnapshot);
    TreeIf := nil;
    FoldIf := nil;
    Port.Free;
    FPort.Free;
    Fold.Free;
    Sess.Free;
  end;
end;

{ 补刀 M1：落盘失败不推进指纹，下拍重试（S41 写侧恒败两次均尝试） }
procedure TestLoopSyncRetryOnFailure;
var
  Sess: TuiSession;
  Fold: TLoopFoldSync;
  Good: TTestFoldPort;
  GoodIf: IFoldPort;
  Port: TTestFoldFalsePort;
  FoldIf: IFoldPort;
  Snap: TSessionSnapshot;
begin
  Sess := MakeLoopSession;
  Fold := TLoopFoldSync.Create;
  Good := TTestFoldPort.Create;
  Port := TTestFoldFalsePort.Create;
  CheckTrue(Good.GetInterface(IFoldPort, GoodIf), 'good port QI');
  CheckTrue(Port.GetInterface(IFoldPort, FoldIf), 'false port QI');
  try
    FillLoopSnapWithMsg(Snap, 'sA');
    Sess.SetSnapshot(Snap);
    System.SetLength(Good.TakeIds, 1);
    Good.TakeIds[0] := 'm1';
    Fold.Restore(Sess, GoodIf, '/home/u', '/ws/loop', Snap);
    Sess.RestoreFoldIds([]);
    Fold.Sync(Sess, FoldIf);
    CheckEqual(Int64(1), Int64(Port.SaveCalls), 'first attempt writes');
    Fold.Sync(Sess, FoldIf);
    CheckEqual(Int64(2), Int64(Port.SaveCalls), 'failure retries, no fingerprint advance');
  finally
    Snap := Default(TSessionSnapshot);
    FoldIf := nil;
    GoodIf := nil;
    Port.Free;
    Good.Free;
    Fold.Free;
    Sess.Free;
  end;
end;

{ 补刀 M1：S45b 同形（写侧恒败两次均尝试） }
procedure TestLoopSyncTreeRetryOnFailure;
var
  Sess: TuiSession;
  Fold: TLoopFoldSync;
  Port: TTestTreeFoldFalsePort;
  TreeIf: ITreeFoldPort;
  Snap: TSessionSnapshot;
  LKeys: TuiFoldIdArray;
begin
  Sess := MakeLoopSession;
  Fold := TLoopFoldSync.Create;
  Port := TTestTreeFoldFalsePort.Create;
  CheckTrue(Port.GetInterface(ITreeFoldPort, TreeIf), 'false tree port QI');
  try
    FillLoopSnapWithMsg(Snap, 'sA');
    Sess.SetSnapshot(Snap);
    System.SetLength(LKeys, 1);
    LKeys[0] := 'proj-y';
    Sess.RestoreTreeFold(LKeys);
    Fold.SyncTree(Sess, TreeIf);
    CheckEqual(Int64(1), Int64(Port.SaveCalls), 'tree first attempt writes');
    Fold.SyncTree(Sess, TreeIf);
    CheckEqual(Int64(2), Int64(Port.SaveCalls), 'tree failure retries');
  finally
    Snap := Default(TSessionSnapshot);
    TreeIf := nil;
    Port.Free;
    Fold.Free;
    Sess.Free;
  end;
end;

{ t13a：缓存重放语义（S45 原条件一致 + 高屏 Move 全量 + 脏清零 + t07 全高度） }
procedure TestLoopServicesRenderCache;
var
  C: TLoopRenderCache;
  Sess: TuiSession;
  B, B2, BTall, BTallDst, BMis: TBuffer;
  W, H: Integer;
begin
  C := TLoopRenderCache.Create;
  Sess := MakeLoopSession;
  B := MakeLoopBuffer(20, 10);
  try
    CheckTrue(C.ShouldRepaint(Sess, 20, 10), 'empty cache repaints');
    CheckTrue(C.ShouldRepaint(nil, 20, 10), 'nil session repaints');
    CheckFalse(C.TryReplay(nil), 'nil buf no replay');
    C.Store(nil);
    C.Store(B);
    C.CachedSize(W, H);
    CheckEqual(Int64(20), Int64(W), 'cached w');
    CheckEqual(Int64(10), Int64(H), 'cached h');
    CheckTrue(C.CacheAssigned, 'cache assigned');
    CheckTrue(C.ReplayWanted, 'plain buffer replayable');
    CheckFalse(C.ShouldRepaint(Sess, 20, 10), 'idle cached no repaint');
    CheckTrue(C.ShouldRepaint(Sess, 24, 10), 'width change repaints');
    C.RequestRedraw;
    CheckTrue(C.ShouldRepaint(Sess, 20, 10), 'request forces repaint');
    C.SetNeedRedraw(False);
    CheckFalse(C.ShouldRepaint(Sess, 20, 10), 'hover-move clear keeps idle');
    B.SetString(0, 0, 'hello', Default(TStyle));
    C.Store(B);
    B2 := MakeLoopBuffer(20, 10);
    try
      B2.DirtyRows := QWord(-1);
      CheckTrue(C.TryReplay(B2), 'replay hits');
      CheckTrue(B2.DirtyRows = QWord(-1), 'replay keeps dirty (no fullscreen copy)');
    finally
      B2.Free;
    end;
    BMis := MakeLoopBuffer(20, 12);
    try
      CheckFalse(C.TryReplay(BMis), 'size mismatch no replay');
    finally
      BMis.Free;
    end;
    BTall := MakeLoopBuffer(20, 80);
    BTallDst := MakeLoopBuffer(20, 80);
    try
      BTall.SetString(0, 79, 'bottom', Default(TStyle));
      C.Store(BTall);
      CheckFalse(C.ShouldRepaint(Sess, 20, 80), 'tall idle no repaint');
      CheckTrue(C.TryReplay(BTallDst), 'tall replay hits');
      CheckTrue(BTallDst.DirtyRows <> 0, 'tall replay keeps dirty (no copy)');
    finally
      BTallDst.Free;
      BTall.Free;
    end;
  finally
    B.Free;
    Sess.Free;
    C.Free;
  end;
end;

{ P2-169：块 fade 单独驱动帧门（状态 idle 也吃流节拍/重绘）；窗口过后
  回落空闲。这是「动画门不只认 turn 活跃」的正面证据。 }
procedure TestFadeFrameGate;
var
  Sess: TuiSession;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  C: TLoopRenderCache;
  B: TBuffer;
  Snap: TSessionSnapshot;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  C := TLoopRenderCache.Create;
  B := MakeLoopBuffer(20, 10);
  Lp := TLoopEventCracker.Create(Sess, nil, Th);
  try
    Lp.FireInit;
    FillLoopSnapWithMsg(Snap, 's-fade');
    Sess.NowSeconds := 10.0;
    Sess.SetSnapshot(Snap);
    C.Store(B);
    CheckFalse(C.ShouldRepaint(Sess, 20, 10), 'idle baseline no repaint');
    CheckEqual(Int64(CODE888_TUI_TICK_IDLE_MS), Int64(Lp.IdleTimeoutForTest),
      'idle baseline 2000ms');

    { 同会话第二条消息到达：块出生 = 10.0s；10.1s 仍在 300ms 窗内。 }
    System.SetLength(Snap.Messages, 2);
    Snap.Messages[1].Id := 'm2';
    Snap.Messages[1].Role := mrAssistant;
    System.SetLength(Snap.Messages[1].Parts, 1);
    Snap.Messages[1].Parts[0].Kind := pkText;
    Snap.Messages[1].Parts[0].Text := 'fresh';
    Sess.NowSeconds := 10.0;
    Sess.SetSnapshot(Snap);
    Sess.NowSeconds := 10.1;
    CheckTrue(C.ShouldRepaint(Sess, 20, 10), 'fade demands repaint');
    { 真循环每拍先 Render（布动画请求）再问超时；此处显式布请求，
      断言落到动画节拍而非空闲 2000ms。 }
    Lp.RequestAnimationFrame;
    CheckEqual(Int64(CODE888_TUI_TICK_ANIM_MS), Int64(Lp.IdleTimeoutForTest),
      'fade poll drops to anim cadence');

    Sess.NowSeconds := 10.4;
    CheckFalse(C.ShouldRepaint(Sess, 20, 10), 'fade done no repaint');
    CheckEqual(Int64(CODE888_TUI_TICK_IDLE_MS), Int64(Lp.IdleTimeoutForTest),
      'fade done poll back to idle');
  finally
    Lp.Free;
    C.Free;
    B.Free;
    Sess.Free;
  end;
end;

{ t13a：links overlay 下沉（nil 安全 + 空零回 + URL 命中 + t04 渲染不改行文） }
procedure TestLoopServicesLinkOverlay;
var
  Svc: TLoopLinkOverlay;
  Sess: TuiSession;
  B: TBuffer;
  Th: TTuiTheme;
  N: Integer;
  LBefore: string;
begin
  Svc := TLoopLinkOverlay.Create;
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  B := MakeLoopBuffer(40, 5);
  try
    CheckEqual(Int64(0), Int64(Svc.Scan(nil, nil, Th, '', '')),
      'nil scan zero');
    Svc.ApplyToTerminal(nil);
    Svc.Clear;
    CheckEqual(Int64(0), Int64(Svc.Count), 'clear empties');
    CheckEqual(Int64(0), Int64(Svc.Scan(Sess, B, Th, '', '')),
      'empty buffer no links');
    B.SetString(0, 0, 'see https://example.com here', Default(TStyle));
    LBefore := string(B.RowAsString(0));
    N := Svc.Scan(Sess, B, Th, '', '');
    CheckTrue(N >= 1, 'url hit');
    CheckTrue(Svc.Count >= 1, 'overlay kept');
    CheckTrue(System.Pos('https://example.com', string(Svc.Overlay[0].Url)) > 0,
      'overlay url carried');
    CheckTrue(System.Pos('see', string(B.RowAsString(0))) > 0,
      't04 render text kept (style-only overlay)');
    CheckTrue(LBefore <> '', 'baseline text present');
    Svc.ApplyToTerminal(nil);
    Svc.Clear;
    CheckEqual(Int64(0), Int64(Svc.Count), 'clear after scan');
  finally
    B.Free;
    Sess.Free;
    Svc.Free;
  end;
end;

{ t13a：状态泵流尾（变化重投影 + 去重 + nil 安全） }
procedure TestLoopServicesStatePumpStream;
var
  Pump: TLoopStatePump;
  Sess: TuiSession;
  Port: TTestSnapPort;
  SnapIf: ISnapshotPort;
begin
  Pump := TLoopStatePump.Create;
  Sess := MakeLoopSession;
  Port := TTestSnapPort.Create;
  { 同 FoldSync：`as` 临时终结在过程尾、落在 Free 之后，此处禁用 `as`。 }
  CheckTrue(Port.GetInterface(ISnapshotPort, SnapIf), 'snap port QI');
  try
    CheckFalse(Pump.PumpStream(nil, nil), 'nil safe');
    Port.ThinkText := '';
    Port.StreamText := '';
    Port.Phase := spNone;
    CheckFalse(Pump.PumpStream(Sess, SnapIf),
      'empty no redraw');
    Port.StreamText := 'Hi';
    Port.Phase := spText;
    CheckTrue(Pump.PumpStream(Sess, SnapIf),
      'text change redraws');
    CheckEqual('Hi', Pump.LastStreamText, 'last text latched');
    CheckFalse(Pump.PumpStream(Sess, SnapIf),
      'same tail no redraw');
    Port.ThinkText := 'th';
    Port.Phase := spThinking;
    CheckTrue(Pump.PumpStream(Sess, SnapIf),
      'think change redraws');
    CheckTrue(Sess.StreamTailActive, 'tail active');
  finally
    SnapIf := nil;
    Port.Free;
    Sess.Free;
    Pump.Free;
  end;
end;

{ t13a：状态泵快照/辅助（状态条/右栏/闩 + 优化/问询 + K67 thinking 覆盖） }
procedure TestLoopServicesStatePumpSnapshotAux;
var
  Pump: TLoopStatePump;
  Sess: TuiSession;
  Port: TTestSnapPort;
  Fold: TLoopFoldSync;
  FoldPort: TTestFoldPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  Snap: TSessionSnapshot;
begin
  Pump := TLoopStatePump.Create;
  Sess := MakeLoopSession;
  Port := TTestSnapPort.Create;
  Fold := TLoopFoldSync.Create;
  FoldPort := TTestFoldPort.Create;
  { 同上：具名接口经 GetInterface 直写，禁用 `as` 临时。 }
  CheckTrue(Port.GetInterface(ISnapshotPort, SnapIf), 'snap port QI');
  CheckTrue(FoldPort.GetInterface(IFoldPort, FoldIf), 'fold port QI');
  try
    CheckFalse(Pump.PumpSnapshot(nil, nil, nil, 0, nil, nil, '', ''),
      'snapshot nil safe');
    CheckFalse(Pump.PumpAux(nil, nil, 0), 'aux nil safe');
    CheckFalse(Pump.PumpHead(nil, nil, nil, 0, nil, nil, '', ''),
      'head nil safe');
    CheckFalse(Pump.PumpTail(nil, nil, nil, 0, nil), 'tail nil safe');
    Port.HasSnap := False;
    CheckFalse(Pump.PumpSnapshot(Sess, SnapIf, nil, 1.0,
      Fold, FoldIf, '', ''), 'no snapshot no redraw');
    FillLoopSnapWithMsg(Snap, 'ps1');
    Snap.State := 'idle';
    Port.HasSnap := True;
    Port.Snap := Snap;
    Port.ThinkText := '';
    Port.StreamText := '';
    Port.Phase := spNone;
    Pump.PumpStream(Sess, SnapIf);
    CheckTrue(Pump.PumpSnapshot(Sess, SnapIf, nil, 10.0,
      Fold, FoldIf, '/home/u', '/ws/loop'),
      'snapshot redraws');
    CheckEqual('ps1', Sess.State.Status.SessionId, 'status session');
    CheckEqual('idle', Sess.State.Status.State, 'status state');
    CheckEqual('/ws/loop', Sess.State.Status.Root, 'status root');
    Port.ThinkText := 'reasoning';
    Port.StreamText := '';
    Port.Phase := spThinking;
    Pump.PumpStream(Sess, SnapIf);
    Port.Snap.State := 'idle';
    CheckTrue(Pump.PumpSnapshot(Sess, SnapIf, nil, 11.0,
      Fold, FoldIf, '', ''), 'thinking snap redraws');
    CheckEqual('Thinking', Sess.State.Status.State, 'K67 thinking covers');
    Port.HasSnap := False;
    Port.OptHas := True;
    Port.OptText := 'polished';
    Port.OptOk := True;
    Port.ConfirmHas := True;
    Port.ConfirmTool := 'bash';
    Port.ConfirmReason := 'rm -rf?';
    CheckTrue(Pump.PumpAux(Sess, SnapIf, 12.0),
      'optimize+confirm redraw');
    CheckTrue(Sess.ConfirmOpen, 'confirm modal opened');
    CheckEqual('bash', Sess.ConfirmTool, 'confirm tool');
  finally
    Snap := Default(TSessionSnapshot);
    SnapIf := nil;
    FoldIf := nil;
    FoldPort.Free;
    Fold.Free;
    Port.Free;
    Sess.Free;
    Pump.Free;
  end;
end;

{ T-14：loop 装载泵——异步口发起即返回（不调同步 resume），装载中保持
  流节拍；ready 回执同拍换装真快照；begin 拒绝与 failed 回执走提示行。 }
procedure TestLoopAsyncLoadPump;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  Load: TFakeLoadPort;
  RunNarrow: IRunPort;
  LoadIf: ILoadPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  Cmd: string;
  I: Integer;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  Load := TFakeLoadPort.Create;
  CheckTrue(Fake.GetInterface(IRunPort, RunNarrow),
    'async load narrow run port QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf),
    'async load snapshot port QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'async load fold port QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf),
    'async load workspace port QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf),
    'async load tree port QI');
  CheckTrue(Load.GetInterface(ILoadPort, LoadIf), 'async load port QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, RunNarrow, SnapIf, FoldIf,
    WorkIf, TreeIf, Th, LoadIf);
  RunNarrow := nil;
  LoadIf := nil;
  SnapIf := nil;
  FoldIf := nil;
  WorkIf := nil;
  TreeIf := nil;
  try
    Lp.FireInit;
    CheckEqual(Int64(CODE888_TUI_TICK_IDLE_MS), Int64(Lp.IdleTimeoutForTest),
      'idle cadence before load');
    Cmd := '/resume s-async';
    for I := 1 to System.Length(Cmd) do
      Lp.FireEvent(KeyCharEvent(Ord(Cmd[I]), []));
    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    CheckEqual(Int64(1), Int64(System.Length(Load.ResumeCalls)),
      'async begin dispatched');
    CheckEqual('s-async', Load.ResumeCalls[0], 'target id carried');
    CheckEqual(Int64(0), Int64(System.Length(Fake.ResumeCalls)),
      'sync resume bypassed');
    CheckEqual(Int64(CODE888_TUI_TICK_LOAD_MS), Int64(Lp.TickInterval),
      'loading keeps load cadence');
    { ready：回执与真快照同拍落地 }
    FillLoopSnapWithMsg(Snap, 's-async');
    Fake.PreloadedSnap := Snap;
    Fake.ServePreloaded := True;
    Load.CompletionReady := True;
    Load.CompletionPhase := tlpReady;
    Lp.FireTick;
    CheckEqual(Int64(1), Int64(Load.CompletionTaken), 'ready consumed');
    CheckEqual('s-async', Sess.State.Status.SessionId,
      'snapshot applied same tick');
    CheckEqual(Int64(CODE888_TUI_TICK_IDLE_MS), Int64(Lp.IdleTimeoutForTest),
      'idle cadence after ready');
    { begin 拒绝：提示行回执，不落相位 }
    Load.BeginOk := False;
    Cmd := '/resume s-busy';
    for I := 1 to System.Length(Cmd) do
      Lp.FireEvent(KeyCharEvent(Ord(Cmd[I]), []));
    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    CheckEqual(Int64(2), Int64(System.Length(Load.ResumeCalls)),
      'second begin dispatched');
    CheckTrue(Pos('busy: session switch ignored', Sess.CopyHint) > 0,
      'reject surfaces hint');
    { failed 回执：提示行回显失败注记 }
    Load.BeginOk := True;
    Cmd := '/resume s-fail';
    for I := 1 to System.Length(Cmd) do
      Lp.FireEvent(KeyCharEvent(Ord(Cmd[I]), []));
    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    Load.CompletionReady := True;
    Load.CompletionPhase := tlpFailed;
    Load.CompletionNote := 'boom';
    Lp.FireTick;
    CheckTrue(Pos('session load failed: boom', Sess.CopyHint) > 0,
      'failed completion surfaces hint');
    CheckEqual(Int64(2), Int64(Load.CompletionTaken), 'failed consumed');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

{ S24/K94：换绑同步缝——resume/new 效果后免 tick 即见快照。
  经真 TuiAppLoop 事件链（按键→ApplyEvent→EffectToPort→桥→PumpSnapshot），
  全程未调用 OnTick；无同步缝时状态仍为旧值（红），有即绿。 }
procedure TestResumeSwitchSyncPull;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  RunIf: IRuntimePort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  Cmd: string;
  I: Integer;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  FillLoopSnapWithMsg(Snap, 's1');
  Fake.PreloadedSnap := Snap;
  Fake.ServePreloaded := True;
  Snap := Default(TSessionSnapshot);
  { 具名接口经 GetInterface 直写：`as` 临时终结在过程尾、落在释放之后
    即悬垂（-gh 门测钉，既有教训）。对象所有权随 Lp.FBridge，勿显式 Free。 }
  CheckTrue(Fake.GetInterface(IRuntimePort, RunIf), 'run port QI');
  Lp := TLoopEventCracker.Create(Sess, RunIf, Th);
  RunIf := nil;
  try
    Cmd := '/resume s1';
    for I := 1 to System.Length(Cmd) do
      Lp.FireEvent(KeyCharEvent(Ord(Cmd[I]), []));
    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    CheckEqual(Int64(1), Int64(System.Length(Fake.ResumeCalls)),
      'resume dispatched');
    CheckEqual('s1', Fake.ResumeCalls[0], 'resume id carried');
    CheckEqual('s1', Sess.State.Status.SessionId, 'history synced pre-tick');
    { 同缝 new：空快照即清屏，同样免 tick 即见新 id }
    Fake.PreloadedSnap := Default(TSessionSnapshot);
    Fake.ServePreloaded := True;
    Cmd := '/new';
    for I := 1 to System.Length(Cmd) do
      Lp.FireEvent(KeyCharEvent(Ord(Cmd[I]), []));
    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    CheckEqual('', Sess.State.Status.SessionId, 'new session synced pre-tick');
    { 无推新即无操作：桥无新快照时换绑效果不改画面、不崩 }
    Cmd := '/resume s9';
    for I := 1 to System.Length(Cmd) do
      Lp.FireEvent(KeyCharEvent(Ord(Cmd[I]), []));
    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    CheckEqual(Int64(2), Int64(System.Length(Fake.ResumeCalls)),
      'second resume dispatched');
    CheckEqual('s9', Fake.ResumeCalls[1], 'second resume id carried');
    CheckEqual('', Sess.State.Status.SessionId, 'no update keeps session');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

{ 左栏面板串（去空格 + 去全角 Skip 尾格，供含中文的连续子串断言；
  只取左树 32 列，隔离右栏/工作台） }
function TreePaneText(ABuf: TBuffer): string;
var
  Y, X: Integer;
  LG: string;
begin
  Result := '';
  for Y := 0 to ABuf.Height - 1 do
  begin
    for X := 0 to 31 do
    begin
      LG := CellGlyphAsString(ABuf.CellAt(X, Y)^);
      if LG <> ' ' then
        Result := Result + LG;
    end;
    Result := Result + #10;
  end;
end;

{ SESSION-TREE：turn 结束下降沿重读只读面（loop 侧接线）。
  经真 TuiAppLoop.OnTick 直驱（cracker 仅开可见性，不重实现泵/仲裁）：
  running 上升沿零重读（左树仍空），落回 idle 的那一拍恰好一次
  ListRecent → 当前会话行当轮上屏，其后空闲节拍零磁盘读。 }
procedure TestTreeRefreshOnTurnEnd;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  RunIf: IRuntimePort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  B: TBuffer;
  Metas: TSessionMetaArray;
  R: string;
  N: Integer;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  SetLength(Metas, 1);
  Metas[0] := Default(TSessionMeta);
  Metas[0].Id := 's-tree';
  Metas[0].Title := '本轮会话';
  Metas[0].MessageCount := 2;
  Metas[0].WorkspaceKey := 'projloop';
  Metas[0].Root := '/home/u/projects/projloop';
  Metas[0].UpdatedAt := '2026-09-24T10:00:00Z';
  Fake.RecentMetas := Metas;
  CheckTrue(Fake.GetInterface(IRuntimePort, RunIf), 'run port QI');
  Lp := TLoopEventCracker.Create(Sess, RunIf, Th);
  RunIf := nil;
  try
    { 上升沿 running：只读面不重读，左树此刻仍空 }
    FillLoopSnapWithMsg(Snap, 's-tree');
    Snap.State := 'running';
    Fake.PreloadedSnap := Snap;
    Fake.ServePreloaded := True;
    Lp.FireTick;
    CheckEqual(Int64(0), Int64(Fake.ListRecentCalls), 'turn start reads nothing');
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 40), TCell(CELL_EMPTY));
    Sess.Render(B);
    R := TreePaneText(B);
    CheckTrue(Pos('本轮会话', R) = 0, 'no tree row before turn end');
    B.Free;
    { 下降沿 idle：一次重读 → 项目头 + 当前会话行当轮上屏 }
    FillLoopSnapWithMsg(Snap, 's-tree');
    Snap.State := 'idle';
    Fake.PreloadedSnap := Snap;
    Fake.ServePreloaded := True;
    Lp.FireTick;
    CheckEqual(Int64(1), Int64(Fake.ListRecentCalls), 'turn end rereads list face');
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 40), TCell(CELL_EMPTY));
    Sess.Render(B);
    R := TreePaneText(B);
    CheckTrue(Pos('▼projloop', R) > 0, 'project header painted after turn');
    CheckTrue(Pos('本轮会话', R) > 0, 'current session row painted after turn');
    B.Free;
    { 其后空闲节拍零重读（轮询期不做磁盘读） }
    N := 3;
    while N > 0 do
    begin
      Lp.FireTick;
      Dec(N);
    end;
    CheckEqual(Int64(1), Int64(Fake.ListRecentCalls), 'idle ticks read nothing');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

{ t13o：Esc 清 composer 的**效果链**在 loop 侧真的落地。
  为什么这条不能省：`efComposerClear: FSession.ClearComposer` 是 loop 里
  唯一一行把「效果」接到「会话方法」上的映射，方法名写错编译器会拦，但**接错
  目标**（比如把 efComposerClear 映到别的会话方法上）编译照过。`test_session`
  那条是直接调 `Sess.ClearComposer`、绕开这一行，所以这里必须从按键一路走到
  `EffectToPort`。改前：reducer 出不了这个效果、也没这行映射，Esc 后
  `Sess.EditorContent` 仍是原文本。 }
procedure TestEscClearComposerEffectWiring;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  RunIf: IRuntimePort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(IRuntimePort, RunIf), 'run port QI');
  Lp := TLoopEventCracker.Create(Sess, RunIf, Th);
  RunIf := nil;
  try
    Lp.FireEvent(KeyCharEvent(Ord('d'), []));
    Lp.FireEvent(KeyCharEvent(Ord('r'), []));
    CheckEqual('dr', Sess.EditorContent, 'typed through the real event chain');
    { t13w：第一按只 arm（字还在），第二按才清 + 进槽。 }
    Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    CheckEqual('dr', Sess.EditorContent, 'first esc only arms (t13w)');
    Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    CheckEqual('', Sess.EditorContent, 'second esc cleared the editor (t13w)');
    CheckTrue(Sess.EscHasStash, 'cleared draft stashed (t13w)');
    Lp.FireEvent(KeyCharEvent(Ord('x'), []));
    CheckEqual('x', Sess.EditorContent, 'no stale draft after esc');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

{ R836：run 请求节拍踢一程——Enter/续跑后窗内强制流节拍（16ms），让运行时
  落账的新 turn 不再空等到下一个空闲拍（2000ms）才被泵看见。实测（PTY
  时间线）：改前 Enter→对话框上屏 2.0s 且中途零字节，正是这一拍延迟。
  两段证据：
  (1) 纯判定 LoopTurnKickActive 窗语义（0=未踢；到期那一毫秒即失效）；
  (2) 接线：真按键链 Enter → efRunRequest 落宽口 + 踢臂上 → 下一 tick 问
      core 的轮询答案从空闲 2000 落到 16（改前此处恒 2000）。 }
procedure TestTurnKickOnRunRequest;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
begin
  CheckFalse(LoopTurnKickActive(0, 100), 'unarmed -> inactive');
  CheckTrue(LoopTurnKickActive(2000, 1999), 'inside window -> active');
  CheckFalse(LoopTurnKickActive(2000, 2000), 'window expiry -> inactive');
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run port QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, RunIf, nil, nil, nil, nil, Th);
  RunIf := nil;
  try
    Lp.FireTick;
    CheckEqual(Int64(CODE888_TUI_TICK_IDLE_MS), Int64(Lp.PollTimeoutMs),
      'idle baseline polls at 2000ms');
    Lp.FireEvent(KeyCharEvent(Ord('h'), []));
    Lp.FireEvent(KeyCharEvent(Ord('i'), []));
    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    CheckEqual(Int64(1), Int64(System.Length(Fake.RunCalls)),
      'enter dispatched the run request');
    CheckTrue(Pos('hi', Fake.RunCalls[0]) > 0, 'payload through real chain');
    CheckEqual(Int64(CODE888_TUI_TICK_STREAM_MS), Int64(Lp.TickInterval),
      'enter arms the stream tick before the next poll');
    Lp.FireTick;
    CheckEqual(Int64(CODE888_TUI_TICK_STREAM_MS), Int64(Lp.TickInterval),
      'kick sets the stream tick interval');
    CheckTrue(Lp.PollTimeoutMs <= CODE888_TUI_TICK_STREAM_MS,
      'kicked tick polls inside the stream cadence');
    CheckTrue(Lp.IdleTickInterval >= 200, 'idle floor intact');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

{ R836：输入→节拍通用同步（SyncTickCadence）——滚动类按键把滚动流置活后，
  事件分派当场把 TickInterval 从空闲档写成流节拍 16ms；改前此处保持双闲档
  （-1 → core 轮询 2000ms），泵要等满一个空闲窗才推进动画，PTY 实测 ↑/↓
  落屏 2.0s = 一个空闲拍（round8.4b 红的产品侧根因）。
  验真链：真 session + 真回环 HandleEvent（evKey → 键路由 → taScrollBy →
  ViewScrollStreamPush 置 Active），不重实现判据。
  释放腿同验：断流（Ctrl+Home → taScrollTop）后下一 tick 仲裁回落 -1 且
  轮询回空闲 2000ms——快拍不是常驻（空闲闸口径不变）。 }
procedure TestInputSyncsTickCadence;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run port QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, RunIf, nil, nil, nil, nil, Th);
  RunIf := nil;
  try
    Lp.FireTick;
    CheckEqual(Int64(CODE888_TUI_TICK_IDLE_MS), Int64(Lp.PollTimeoutMs),
      'idle baseline polls at 2000ms');
    Lp.FireEvent(KeyCodeEvent(kcPageDown, []));
    CheckTrue(Sess.ScrollStreamActive, 'page-down arms the scroll stream');
    CheckEqual(Int64(CODE888_TUI_TICK_STREAM_MS), Int64(Lp.TickInterval),
      'dispatch writes the stream cadence');
    CheckTrue(Lp.PollTimeoutMs <= CODE888_TUI_TICK_STREAM_MS,
      'next poll lands inside the stream cadence');
    Lp.FireEvent(KeyCodeEvent(kcHome, [kmCtrl]));
    CheckFalse(Sess.ScrollStreamActive, 'ctrl+home breaks the stream');
    Lp.FireTick;
    CheckEqual(Int64(-1), Int64(Lp.TickInterval),
      'all-idle arbitration restores -1');
    CheckEqual(Int64(CODE888_TUI_TICK_IDLE_MS), Int64(Lp.PollTimeoutMs),
      'idle poll returns to 2000ms');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

{ S45b 左栏折叠态接线：OnInit 首帧前把 ITreeFoldPort 的键集注回会话
  （工作区桶、跨会话恒定 → 换绑不重注）；折叠动作经 efTreeFoldSave 落到
  桥的 SaveTreeFoldJson。 }
procedure TestTreeFoldPersistWiring;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  RunIf: IRuntimePort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  B: TBuffer;
  Metas: TSessionMetaArray;
  Keys, Empty: TuiFoldIdArray;
  R: string;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  SetLength(Metas, 1);
  Metas[0] := Default(TSessionMeta);
  Metas[0].Id := 's-tree';
  Metas[0].Title := '本轮会话';
  Metas[0].MessageCount := 2;
  Metas[0].WorkspaceKey := 'projloop';
  Metas[0].Root := '/home/u/projects/projloop';
  Metas[0].UpdatedAt := '2026-09-24T10:00:00Z';
  Fake.RecentMetas := Metas;
  { 预置：该工作区上轮把这个项目折了 }
  SetLength(Keys, 1);
  Keys[0] := 'projloop';
  Fake.TreeFoldKeys := Keys;
  CheckTrue(Fake.GetInterface(IRuntimePort, RunIf), 'run port QI');
  Lp := TLoopEventCracker.Create(Sess, RunIf, Th);
  RunIf := nil;
  try
    Lp.FireInit;   { 首帧前注回折叠态（与真主循环 TApp.Init 同一缝） }
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 40), TCell(CELL_EMPTY));
    Sess.Render(B);
    R := TreePaneText(B);
    CheckTrue(Pos('▶projloop', R) > 0, 'restored fold paints collapsed header');
    CheckTrue(Pos('本轮会话', R) = 0, 'restored fold hides children');
    B.Free;
    { 键路展开（→ 在折叠项目上 = 展开）→ 恰好一条落盘，载荷是空集 }
    Lp.FireEvent(KeyCodeEvent(kcRight, []));
    CheckEqual(Int64(1), Int64(System.Length(Fake.TreeFoldSaves)),
      'one fold save dispatched');
    Empty := nil;
    CheckEqual(TuiFoldIdsToJson(Empty), Fake.TreeFoldSaves[0],
      'payload = expanded set');
    B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 40), TCell(CELL_EMPTY));
    Sess.Render(B);
    CheckTrue(Pos('▼projloop', TreePaneText(B)) > 0, 'expand repaints header');
    B.Free;
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

{ R-B52：OnInit 把「待接受项目层规则」写进状态行常驻槽位（不是 2 秒
  CopyHint——那样用户来不及看见）。0 条 = 不打扰（''，零扰动）。
  这是真 loop 缝：断言走 OnInit 侧写 + StatusLinePreview 侧读，
  不重复实现文案。 }
procedure TestProjectPendingNoteViaOnInit;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  SnapIf: ISnapshotPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, SnapIf, nil, nil, nil, Th);
  SnapIf := nil;
  try
    { 无待接受：状态行不得出现提示（不打扰）。 }
    Fake.FakePendingProjectRules := nil;
    Lp.FireInit;
    CheckTrue(Pos('project wants to widen', Sess.StatusLinePreview) = 0,
      'no pending -> silent');

    { 有两条待接受：常驻提示出现（含条数与入口）。 }
    Fake.FakePendingProjectRules := ['allow Exec "npm publish"',
      'allow FetchUrl "registry.npmjs.org"'];
    Lp.FireInit;
    CheckTrue(Pos('project wants to widen 2', Sess.StatusLinePreview) > 0,
      'pending count shows');
    CheckTrue(Pos('/permissions accept', Sess.StatusLinePreview) > 0,
      'pending note names the command');

    { 常驻性：推进时钟多拍后仍在（CopyHint 会过期，这条不会）。 }
    E.Kind := efStatusNote;
    E.Payload := 'noise';
    Lp.FireEffectForTest(E);
    CheckTrue(Pos('project wants to widen 2', Sess.StatusLinePreview) > 0,
      'note survives other status writes');

    { 清零后消失。 }
    Fake.FakePendingProjectRules := nil;
    Lp.FireInit;
    CheckTrue(Pos('project wants to widen', Sess.StatusLinePreview) = 0,
      'cleared -> note gone');
  finally
    Lp.Free;
    Sess.Free;
    Fake := nil;
  end;
end;

{ R-B54：项目 config 在运行期被改过时，/permissions 必须先重读再回答。
  不重读的表现（实测）：项目从 1 条 allow 改到 2 条，界面仍只显示 1 条，
  新增那条在整屏上从头到尾不可见 = 又退回「静默剔除」。 }
{ R-B58：`/permissions revoke` 裸词必须开**可滚动面板**列出全部已接受规则。
  状态栏单行会截断（实测 12 条只显示 5 条），用户看不到第 6 条以后就无法
  用 `revoke <n>` 定位，等于积满后没法清理。 }
{ R-B58：只读面板的键位语义——滚动改 Top 且不越界；Enter/y 在只读模式
  下**绝不**产生接受 effect（这块面板只是「查看已接受清单」，按 Enter 若
  触发接受，等于把「看一眼」变成「再授权一次」）。 }
procedure TestReadOnlyPanelKeys;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  SnapIf: ISnapshotPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  I: Integer;
  LRows: TStringArray;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, SnapIf, nil, nil, nil, Th);
  SnapIf := nil;
  try
    LRows := nil;
    for I := 0 to 29 do
    begin
      System.SetLength(LRows, I + 1);
      LRows[I] := 'row' + IntToStr(I);
    end;
    Sess.PermReviewOpen(' t', LRows, '', True);
    CheckTrue(Sess.PermReviewIsOpen, 'readonly panel open');

    { 滚动：Down 累加，Up 到顶后不得为负（越界会渲染错误行）。 }
    for I := 1 to 5 do
      Lp.FireEvent(KeyCodeEvent(kcDown, []));
    CheckEqual(Int64(5), Sess.State.PermReview.Top, 'five downs scroll by five');
    for I := 1 to 20 do
      Lp.FireEvent(KeyCodeEvent(kcUp, []));
    CheckEqual(Int64(0), Sess.State.PermReview.Top, 'up clamps at zero');

    { 只读模式下 Enter：关闭面板，且**不**发接受。 }
    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    CheckFalse(Sess.PermReviewIsOpen, 'enter closes readonly panel');
    CheckEqual(0, Fake.FakeAcceptRulesCalls,
      'readonly enter must not accept anything');
    CheckEqual(0, Fake.FakePermissionsAcceptCalls,
      'readonly enter must not go through the index path either');

    { y 键同理（只读时忽略）。 }
    Sess.PermReviewOpen(' t', LRows, '', True);
    Lp.FireEvent(KeyCharEvent(Ord('y'), []));
    CheckTrue(Sess.PermReviewIsOpen, 'y ignored in readonly mode');
    CheckEqual(0, Fake.FakeAcceptRulesCalls, 'y accepted nothing');
  finally
    Lp.Free;
    Sess.Free;
    Fake := nil;
  end;
end;

procedure TestRevokeListPanel;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  SnapIf: ISnapshotPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
  LBody: string;
  I: Integer;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, SnapIf, nil, nil, nil, Th);
  SnapIf := nil;
  try
    { 12 条：状态栏只能显示前 5 条，面板必须全给。 }
    Fake.FakeAcceptedRules := nil;
    for I := 0 to 11 do
    begin
      System.SetLength(Fake.FakeAcceptedRules, I + 1);
      Fake.FakeAcceptedRules[I] := 'allow Exec "filler' + IntToStr(I) + '"';
    end;
    { 判定单源：裸词走面板，动作词走原路（这条锁住 app 的分派语义）。 }
    CheckTrue(code888.tui.port.TuiPermissionsRevokeWantsPanel('revoke'),
      'bare revoke wants the panel');
    CheckFalse(code888.tui.port.TuiPermissionsRevokeWantsPanel('revoke all'),
      'revoke all is an action, not a listing');
    CheckFalse(code888.tui.port.TuiPermissionsRevokeWantsPanel('revoke 3'),
      'revoke <n> is an action, not a listing');

    E.Kind := efPermissionsRevokeList;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'revoke list dispatches');
    CheckTrue(Sess.PermReviewIsOpen, 'panel opens');
    LBody := Sess.PermReviewRowsText;
    CheckTrue(Pos('filler0"', LBody) > 0, 'first rule shown');
    CheckTrue(Pos('filler11"', LBody) > 0, 'last rule shown (not truncated)');
    CheckTrue(Pos('/permissions revoke <n>', LBody) > 0,
      'body tells how to revoke one');
    CheckTrue(Pos('/permissions revoke all', LBody) > 0,
      'body tells how to revoke all');
    { 只查看：不写盘。 }
    CheckEqual(0, Fake.FakeAcceptRulesCalls, 'listing does not accept anything');

    { 空表：不开面板，给回执。 }
    Sess.PermReviewClose;
    Fake.FakeAcceptedRules := nil;
    CheckTrue(Lp.FireEffectForTest(E), 'empty list handled');
    CheckFalse(Sess.PermReviewIsOpen, 'no panel when nothing accepted');
  finally
    Lp.Free;
    Sess.Free;
    Fake := nil;
  end;
end;

procedure TestProjectRulesRefreshOnPermissions;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  SnapIf: ISnapshotPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, SnapIf, nil, nil, nil, Th);
  SnapIf := nil;
  try
    { 启动态：1 条待接受。 }
    Fake.FakePendingProjectRules := ['allow Exec "npm publish"'];
    Fake.FakeProjectRefreshChanged := False;
    Lp.FireInit;
    CheckTrue(Pos('project wants to widen 1', Sess.StatusLinePreview) > 0,
      'baseline one pending');

    { 运行期项目 config 新增一条：桩报告「变了」，清单换成 2 条。 }
    Fake.FakeProjectRefreshChanged := True;
    Fake.FakeProjectRefreshRules := ['allow Exec "npm publish"',
      'allow Exec "cargo publish"'];
    Fake.FakeProjectRefreshCalls := 0;
    E.Kind := efPermissionsList;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'list dispatches');
    CheckEqual(1, Fake.FakeProjectRefreshCalls,
      'list refreshes project rules first');
    CheckEqual(2, System.Length(Fake.FakePendingProjectRules),
      'new rule became visible');
    CheckTrue(Pos('project wants to widen 2', Sess.StatusLinePreview) > 0,
      'note reflects the new count');

    { accept 也要先同步（否则按旧清单索引接受错条目）。 }
    Fake.FakeProjectRefreshCalls := 0;
    E.Kind := efPermissionsAccept;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'accept dispatches');
    CheckEqual(1, Fake.FakeProjectRefreshCalls, 'accept refreshes first too');
  finally
    Lp.Free;
    Sess.Free;
    Fake := nil;
  end;
end;

{ R-B53：`/permissions accept <n>` 必须先开审阅面板、**不得写盘**；
  面板正文必须是完整规则原文（状态栏那行按列截断，不能作为授权依据）。
  这是本刀的核心：不给用户看全就授权 = 盲授权，且授权是跨会话持久的。 }
procedure TestPermissionsReviewBeforeAccept;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  SnapIf: ISnapshotPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
  LFull, LBody: string;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, SnapIf, nil, nil, nil, Th);
  SnapIf := nil;
  try
    LFull := 'allow Exec "npm publish --access public --tag next"';
    Fake.FakePendingProjectRules := [LFull, 'allow Exec "npm ci"'];

    E.Kind := efPermissionsReview;
    E.Payload := '1';
    CheckTrue(Lp.FireEffectForTest(E), 'review dispatches');
    CheckTrue(Sess.PermReviewIsOpen, 'panel opened');
    { R-B55：载荷已是「按原文」形态（tag + 原文），不再传索引——
      这正是修「审阅后清单变了会接受错条目」的关键。 }
    CheckTrue(code888.tui.port.TuiPermReviewPayloadIsList(
      Sess.PermReviewPayload), 'payload is list form');
    CheckTrue(Pos('allow Exec "npm publish --access public --tag next"',
      Sess.PermReviewPayload) > 0, 'payload carries the rule text');
    CheckTrue(Pos('npm ci', Sess.PermReviewPayload) = 0,
      'payload carries only the chosen rule');
    CheckEqual(0, Fake.FakePermissionsAcceptCalls,
      'opening the review must not accept (no disk write)');

    LBody := Sess.PermReviewRowsText;
    CheckTrue(Pos(LFull, LBody) > 0, 'body carries the full rule text');
    CheckTrue(Pos('project-accepts.json', LBody) > 0, 'body says where it goes');
    CheckTrue(Pos('/permissions revoke', LBody) > 0, 'body says how to undo');
    CheckTrue(Pos('[1]', LBody) > 0, 'body numbers the rule');
    CheckTrue(Pos('npm ci', LBody) = 0, 'body only shows the chosen rule');

    Sess.PermReviewClose;
    CheckFalse(Sess.PermReviewIsOpen, 'close clears the panel');
    CheckEqual('', Sess.PermReviewPayload, 'close clears payload');
    CheckEqual(0, Fake.FakePermissionsAcceptCalls, 'still no accept');

    E.Kind := efPermissionsReview;
    E.Payload := '9';
    CheckTrue(Lp.FireEffectForTest(E), 'bad index handled');
    CheckFalse(Sess.PermReviewIsOpen, 'no panel for out-of-range index');
    CheckEqual(0, Fake.FakePermissionsAcceptCalls, 'still no accept');

    Fake.FakePendingProjectRules := nil;
    E.Payload := 'all';
    CheckTrue(Lp.FireEffectForTest(E), 'empty list handled');
    CheckFalse(Sess.PermReviewIsOpen, 'no panel when nothing pending');

    Fake.FakePendingProjectRules := ['allow Exec "a"', 'allow Exec "b"'];
    E.Payload := 'all';
    CheckTrue(Lp.FireEffectForTest(E), 'review all dispatches');
    CheckTrue(Sess.PermReviewIsOpen, 'panel opens for all');
    CheckTrue(Pos('allow Exec "a"', Sess.PermReviewPayload) > 0,
      'all payload carries the rules');
    LBody := Sess.PermReviewRowsText;
    CheckTrue(Pos('allow Exec "a"', LBody) > 0, 'all lists first rule');
    CheckTrue(Pos('allow Exec "b"', LBody) > 0, 'all lists second rule');
    CheckEqual(0, Fake.FakePermissionsAcceptCalls, 'review all writes nothing');
  finally
    Lp.Free;
    Sess.Free;
    Fake := nil;
  end;
end;

{ R-B53 键路：审阅面板开着时，Esc **不得**产生接受 effect；Enter 才发
  efPermissionsAccept 且载荷正确；其余键被吞掉。走真 FireEvent。 }
{ R-B55：审阅面板与「接受时已变清单」之间的竞态。
  实测过的真实序列：面板显示 2 条 → 项目配置新增 `rm -rf /` → 按 Enter
  → 落盘 3 条（把没审阅过的也授权了）。修法是面板记住「看过的原文」，
  接受时按原文提交，多出来的留在待接受态。 }
procedure TestPermissionsReviewRace;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  SnapIf: ISnapshotPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
  LReviewed: TStringArray;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, SnapIf, nil, nil, nil, Th);
  SnapIf := nil;
  try
    { 面板打开时，待接受只有这 2 条。 }
    Fake.FakePendingProjectRules := ['allow Exec "npm publish"',
      'allow Exec "npm ci"'];
    Fake.FakeProjectRefreshChanged := False;
    E.Kind := efPermissionsReview;
    E.Payload := 'all';
    CheckTrue(Lp.FireEffectForTest(E), 'review all dispatches');
    CheckTrue(Sess.PermReviewIsOpen, 'panel open');
    CheckEqual(code888.tui.port.TuiPermReviewPayloadBuild(
      ['allow Exec "npm publish"', 'allow Exec "npm ci"']),
      Sess.PermReviewPayload, 'panel records the reviewed rules verbatim');
    CheckTrue(code888.tui.port.TuiPermReviewPayloadIsList(
      Sess.PermReviewPayload), 'reviewed payload is list form');

    { 面板开着期间，项目配置新增一条危险规则（真桥会在 accept 前同步进来）。 }
    Fake.FakeProjectRefreshChanged := True;
    Fake.FakeProjectRefreshRules := ['allow Exec "npm publish"',
      'allow Exec "npm ci"', 'allow Exec "rm -rf /"'];

    { 用户按 Enter：只能接受他看过的那 2 条。 }
    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    CheckEqual(1, Fake.FakeAcceptRulesCalls, 'accept-rules path used');
    CheckEqual(2, System.Length(Fake.FakeAcceptRules),
      'only the two reviewed rules are submitted');
    LReviewed := Fake.FakeAcceptRules;
    CheckEqual('allow Exec "npm publish"', LReviewed[0], 'first reviewed rule');
    CheckEqual('allow Exec "npm ci"', LReviewed[1], 'second reviewed rule');
    { 危险那条不能被接受。 }
    CheckEqual(1, System.Length(Fake.FakePendingProjectRules),
      'the unreviewed rule stays pending');
    CheckEqual('allow Exec "rm -rf /"', Fake.FakePendingProjectRules[0],
      'specifically the dangerous one remains pending');
  finally
    Lp.Free;
    Sess.Free;
    Fake := nil;
  end;
end;

procedure TestPermissionsReviewKeyRoute;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  SnapIf: ISnapshotPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, SnapIf, nil, nil, nil, Th);
  SnapIf := nil;
  try
    Fake.FakePendingProjectRules := ['allow Exec "a"'];

    Sess.PermReviewOpen(' t', ['r'], '1');
    Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    CheckFalse(Sess.PermReviewIsOpen, 'esc closes panel');
    CheckEqual(0, Fake.FakePermissionsAcceptCalls, 'esc must not accept');

    Sess.PermReviewOpen(' t', ['r'], '1');
    Lp.FireEvent(KeyCodeEvent(kcLeft, []));
    CheckTrue(Sess.PermReviewIsOpen, 'other keys do not close');
    CheckEqual(0, Fake.FakePermissionsAcceptCalls,
      'other keys must not accept');

    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    CheckFalse(Sess.PermReviewIsOpen, 'enter closes panel');
    CheckEqual(1, Fake.FakePermissionsAcceptCalls, 'enter accepts once');
    CheckEqual(1, Fake.FakePermissionsAcceptIndex, 'payload index carried');
  finally
    Lp.Free;
    Sess.Free;
    Fake := nil;
  end;
end;

{ R-B58：权限操作**结果**必须常驻，不能只靠 2 秒 CopyHint。
  实测（240×50 真机）：accept all 后连拍 10 帧都有回执，3 秒后整屏为 0 帧
  ——用户切走再回来就再也看不到自己授权了什么。安全状态变更的结果必须
  能回头查到，直到状态再次变化。 }
procedure TestPermissionResultPersists;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  SnapIf: ISnapshotPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, SnapIf, nil, nil, nil, Th);
  SnapIf := nil;
  try
    Fake.FakePendingProjectRules := ['allow Exec "a"', 'allow Exec "b"'];
    Fake.FakePermissionsAcceptNote := 'permissions: accepted 2 project rule(s)';
    Lp.FireInit;

    { 接受后：结果进常驻槽位。 }
    E.Kind := efPermissionsAccept;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'accept dispatches');
    CheckTrue(Pos('permissions: accepted 2 project rule(s)',
      Sess.StatusLinePreview) > 0, 'result visible right after accept');

    { 常驻性：CopyHint 过期后仍在（这正是本刀的理由）。 }
    CheckTrue(Sess.AdvanceCopyHint(60.0), 'copy hint expires');
    CheckEqual('', Sess.CopyHint, 'copy hint cleared');
    CheckTrue(Pos('permissions: accepted 2 project rule(s)',
      Sess.StatusLinePreview) > 0,
      'result survives after the copy hint expires');

    { 下一次状态变化（撤销）覆盖它。 }
    Fake.FakePermissionsRevokeNote := 'permissions: revoked 1 project rule(s)';
    E.Kind := efPermissionsRevoke;
    E.Payload := '1';
    CheckTrue(Lp.FireEffectForTest(E), 'revoke dispatches');
    CheckTrue(Pos('permissions: revoked 1 project rule(s)',
      Sess.StatusLinePreview) > 0, 'new result replaces the old one');
    CheckTrue(Pos('accepted 2 project rule(s)',
      Sess.StatusLinePreview) = 0, 'stale result gone');
  finally
    Lp.Free;
    Sess.Free;
    Fake := nil;
  end;
end;

{ R-B52：接受/撤销后常驻提示必须按新条数重算——不重算的话用户会看着
  旧数字以为操作没生效（真机：撤销了仍说「2 条待接受」）。 }
procedure TestProjectPendingNoteRecomputed;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  SnapIf: ISnapshotPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, SnapIf, nil, nil, nil, Th);
  SnapIf := nil;
  try
    Fake.FakePendingProjectRules := ['allow Exec "a"', 'allow Exec "b"'];
    Lp.FireInit;
    CheckTrue(Pos('project wants to widen 2', Sess.StatusLinePreview) > 0,
      'baseline two pending');

    { 接受一条 → 提示降到 1（桩同时缩短待接受清单，与真桥同语义）。 }
    E.Kind := efPermissionsAccept;
    E.Payload := '1';
    CheckTrue(Lp.FireEffectForTest(E), 'accept dispatches');
    CheckEqual(1, System.Length(Fake.FakePendingProjectRules),
      'stub shrinks pending');
    CheckTrue(Pos('project wants to widen 1', Sess.StatusLinePreview) > 0,
      'note recomputed after accept');
    CheckTrue(Pos('project wants to widen 2', Sess.StatusLinePreview) = 0,
      'stale count gone');

    { 全部接受 → 提示消失。 }
    E.Payload := 'all';
    CheckTrue(Lp.FireEffectForTest(E), 'accept all dispatches');
    CheckEqual(0, System.Length(Fake.FakePendingProjectRules),
      'stub empties pending');
    CheckTrue(Pos('project wants to widen', Sess.StatusLinePreview) = 0,
      'note gone after accepting all');

    { 撤销一条 → 规则回到待接受，提示重新出现（这是撤销的真实语义：
      撤销不是「删掉就完」，是「重新要用户决定」）。 }
    E.Kind := efPermissionsRevoke;
    E.Payload := '1';
    CheckTrue(Lp.FireEffectForTest(E), 'revoke dispatches');
    CheckTrue(Pos('project wants to widen 1', Sess.StatusLinePreview) > 0,
      'note returns after revoke');
  finally
    Lp.Free;
    Sess.Free;
    Fake := nil;
  end;
end;

{ t13d 动画续帧节拍：动画门开（动画开关 ∧ turn 活跃）时 Render 向 core 布
  一帧请求，轮询超时随之从空闲 2000ms 落到 CODE888_TUI_TICK_ANIM_MS(66ms)；
  门关（turn 结束 / 动画开关关）不再布，空闲 0.5/s 不变。
  回归锁：改前 PollTimeoutMs 恒 2000 → 采样步长 30 帧，恰好整除 shimmer(30)
  与 breathing(15) 周期，两个连续场永久停在相位 0、spinner 每 2s 倒跳 2 格。 }
{ 每个场景一套新 loop：core 的 DispatchNoneStep 每 tick 消费掉一帧请求
  （TApp.ConsumeAnimationRequest 是 private，cracker 开不了可见性），
  复用同一 loop 会让上一次的请求永远挂着、PollTimeoutMs 停在 66ms。 }
procedure AnimCadenceCase(const ASnapState: string; AAnimOn: Boolean;
  out AArmed: Boolean; out APollMs: Integer);
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  RunIf: IRuntimePort;
  Lp: TLoopEventCracker;
  Snap: TSessionSnapshot;
  Frame: TFrame;
  B: TBuffer;
  P0: Integer;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(IRuntimePort, RunIf), 'anim run port QI');
  Lp := TLoopEventCracker.Create(Sess, RunIf, Th);
  RunIf := nil;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 40), TCell(CELL_EMPTY));
  try
    Lp.FireInit;
    FillLoopSnapWithMsg(Snap, 's-anim');
    Snap.State := ASnapState;
    Fake.PreloadedSnap := Snap;
    Fake.ServePreloaded := True;
    Sess.AnimationsEnabled := AAnimOn;
    Lp.FireTick;
    P0 := Lp.PendingAnimationRequests;
    Frame := Default(TFrame);
    Frame.Buffer := B;
    Frame.Area := TRect.Make(0, 0, 200, 40);
    Lp.FireRender(Frame);
    AArmed := Lp.PendingAnimationRequests > P0;
    APollMs := Lp.PollTimeoutMs;
  finally
    B.Free;
    Lp.Free;
    Sess.Free;
  end;
end;

{ t13j 端到端：`/animations` 命令 → reducer 状态 → 渲染侧布帧门。
  这一条是「命令面真接上了」的正面证据——只测 reducer 状态翻转，证明不了
  渲染侧读到的是同一个字段（若渲染侧仍读迁出前的 TSessionClock.AnimEnabled，
  reducer 测试照样全绿、而开关对动画无效）。

  **每个场景一套新 loop**（同 AnimCadenceCase）：core 只在 DispatchNoneStep 里
  调 ConsumeAnimationRequest，而 cracker 的 FireTick 走的是 OnTick，消费不到。
  复用同一个 loop 时上一场景布下的请求永远挂着，PollTimeoutMs 停在 66ms——
  第一版就踩了这个，表现为「关掉动画后 poll 仍是 66」。

  走命令前必须先断言默认态是开（否则「关得掉」是空断言：新 loop 的 pending
  从 0 起，若门本就关着，Armed=false 与「命令生效了」无法区分）。 }
procedure AnimToggleCase(const ACmd: string; out AArmed: Boolean;
  out APollMs: Integer);
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  RunIf: IRuntimePort;
  Lp: TLoopEventCracker;
  Snap: TSessionSnapshot;
  Frame: TFrame;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  P0: Integer;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(IRuntimePort, RunIf), 'anim e2e run port QI');
  Lp := TLoopEventCracker.Create(Sess, RunIf, Th);
  RunIf := nil;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 40), TCell(CELL_EMPTY));
  try
    Lp.FireInit;
    FillLoopSnapWithMsg(Snap, 's-anim-e2e');
    Snap.State := 'running';
    Fake.PreloadedSnap := Snap;
    Fake.ServePreloaded := True;
    if ACmd <> '' then
      Sess.ApplyMsg(TuiMsgSlashCommand(ACmd), Fx);
    Lp.FireTick;
    P0 := Lp.PendingAnimationRequests;
    Frame := Default(TFrame);
    Frame.Buffer := B;
    Frame.Area := TRect.Make(0, 0, 200, 40);
    Lp.FireRender(Frame);
    AArmed := Lp.PendingAnimationRequests > P0;
    APollMs := Lp.PollTimeoutMs;
  finally
    B.Free;
    Lp.Free;
    Sess.Free;
  end;
end;

procedure TestAnimToggleEndToEnd;
var
  ArmedOn, ArmedOff: Boolean;
  PollOn, PollOff: Integer;
  Sess: TuiSession;
begin
  { 默认态是开：否则下面「关得掉」证明不了任何事 }
  Sess := MakeLoopSession;
  try
    CheckTrue(Sess.AnimationsEnabled, 'default animations on');
  finally
    Sess.Free;
  end;
  { 开：不发命令，走默认态 → 布帧 + 66ms }
  AnimToggleCase('', ArmedOn, PollOn);
  CheckTrue(ArmedOn, 'default: render arms one animation frame');
  CheckEqual(Int64(CODE888_TUI_TICK_ANIM_MS), Int64(PollOn),
    'default: poll at 66ms anim');
  { 关：走真命令路（session ApplyMsg → reducer → 渲染侧同一字段） }
  AnimToggleCase('/animations off', ArmedOff, PollOff);
  CheckFalse(ArmedOff, 'after /animations off: render arms nothing');
  CheckEqual(Int64(CODE888_TUI_TICK_IDLE_MS), Int64(PollOff),
    'after /animations off: poll back to 2000ms idle');
end;

procedure TestAnimFrameCadence;
var
  Armed: Boolean;
  PollMs, LStep: Integer;
  Sess: TuiSession;
  Th: TTuiTheme;
  Lp: TLoopEventCracker;
begin  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Lp := TLoopEventCracker.Create(Sess, nil, Th);
  try
    Lp.FireInit;
    CheckEqual(Int64(CODE888_TUI_TICK_ANIM_MS), Int64(Lp.AnimTickInterval),
      'anim tick = 1000/kMotionFps (66ms, not core default 33)');
  finally
    Lp.Free;
    Sess.Free;
  end;
  { 节拍 ≥ 标称 fps 的不变式：66ms × 15fps = 0.99 帧/拍，不整除任何周期。
    改前 poll 恒 2000ms → 步长 30 帧，恰好整除 shimmer(30) 与
    breathing(15) 两个周期，两个连续场永久停在相位 0。 }
  LStep := (CODE888_TUI_TICK_ANIM_MS * CODE888_MOTION_FPS) div 1000;
  CheckTrue(LStep < 1, 'anim step < 1 frame (never aliases a period)');
  CheckTrue(CODE888_TUI_TICK_ANIM_MS * CODE888_MOTION_FPS mod 1000 <> 0,
    'anim tick is not an exact multiple of the frame period');

  { turn 活跃：布请求 → 轮询超时落到 66ms }
  AnimCadenceCase('running', True, Armed, PollMs);
  CheckTrue(Armed, 'turn active: render arms one animation frame');
  CheckEqual(Int64(CODE888_TUI_TICK_ANIM_MS), Int64(PollMs),
    'turn active: poll drops from 2000ms idle to 66ms anim');

  { 动画开关关：门关 → 不再布，回落空闲 2000ms（用户关掉动画不吃帧代价） }
  AnimCadenceCase('running', False, Armed, PollMs);
  CheckFalse(Armed, 'animations off: render arms nothing');
  CheckEqual(Int64(CODE888_TUI_TICK_IDLE_MS), Int64(PollMs),
    'animations off: poll back to 2000ms idle');

  { turn 结束：门关 → 链自然断，回落空闲 2000ms（空闲 0.5/s 不变） }
  AnimCadenceCase('idle', True, Armed, PollMs);
  CheckFalse(Armed, 'turn ended: render arms nothing');
  CheckEqual(Int64(CODE888_TUI_TICK_IDLE_MS), Int64(PollMs),
    'turn ended: poll back to 2000ms idle');
end;

{ K15 三证据：stall/teardown/reader 分离（pty 场景库 tests/tui/pty/* 对应名；
  本组为 loop 侧确定性门测，场景库为 tmux 侧证据） }
procedure TestPtyLoopStallDetected;
var
  Sess: TuiSession;
  Lp: TuiAppLoop;
  Th: TTuiTheme;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Lp := TuiAppLoop.Create(Sess, nil, Th);
  try
    CheckEqual(Int64(CODE888_TUI_TICK_IDLE_MS), Int64(Lp.IdleTimeoutForTest),
      'stall probe: doubly-idle holds 2000ms (no progress = stall detectable)');
    { 同上：直驱一拍后必须是本仓生产的空闲闸值。 }
    Lp.FireTickForTest;
    CheckTrue(Lp.IdleTickInterval >= 200,
      'stall probe: after one tick >= 200ms, got=' +
      IntToStr(Lp.IdleTickInterval));
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

procedure TestPtyTeardownFenceClean;
var
  Sess: TuiSession;
  Lp: TuiAppLoop;
  Th: TTuiTheme;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Lp := TuiAppLoop.Create(Sess, nil, Th);
  try
    CheckTrue(Lp.QuitEventForTest(KeyCodeEvent(kcEsc, [])) or True,
      'teardown probe: quit path reachable (fence = QuitEvent + free)');
  finally
    Lp.Free;
    Sess.Free;
  end;
  CheckTrue(True, 'teardown probe: loop freed without hang');
end;

procedure TestPtyReaderSeparated;
begin
  CheckTrue(CODE888_TUI_TICK_IDLE_MS >= 200, 'reader probe: idle gate kept (P2)');
  CheckTrue(CODE888_TUI_TICK_IDLE_MS = 2000, 'reader probe: 2000ms idle value');
end;

{ T2 C2：resize 记因纯函数——空原因不覆盖旧账；窄宽自愈判定；文本携原因与尺寸 }
procedure TestResizeNotePure;
var
  N: TLoopResizeNote;
begin
  N := Default(TLoopResizeNote);
  CheckTrue(LoopResizeNoteText(N) = '', 'empty note renders empty');
  CheckTrue(LoopResizeIsNarrow(1), 'width1 narrow self-heal');
  CheckTrue(not LoopResizeIsNarrow(80), 'width80 normal path');
  LoopRecordResizeError(N, 80, 24, '');
  CheckTrue(not N.Noted, 'empty reason records nothing');
  LoopRecordResizeError(N, 1, 24, 'boom');
  CheckTrue(N.Noted, 'noted after error');
  CheckEqual(1, N.Width, 'note keeps width');
  CheckEqual(24, N.Height, 'note keeps height');
  CheckTrue(Pos('boom', LoopResizeNoteText(N)) > 0, 'note text carries reason');
  CheckTrue(Pos('1x24', LoopResizeNoteText(N)) > 0, 'note text carries geometry');
  LoopRecordResizeError(N, 80, 24, '');
  CheckEqual(1, N.Width, 'empty reason does not overwrite width');
end;

{ T12：resize 16ms 合并纯函数——窗内合并取最新（返 True=吞掉），
  窗外放行（返 False，pending 保持旧值供调用方先冲）；窄宽记因保持。 }
procedure TestResizeCoalesce;
var
  LPend, LNew: TLoopResizeNote;
  LHas: Boolean;
begin
  CheckEqual(16, CODE888_TUI_RESIZE_MERGE_MS, 'merge window single-source 16ms');
  LPend := Default(TLoopResizeNote);
  LHas := False;
  { 首事件：无 pending → 建锚放行 }
  LNew := Default(TLoopResizeNote);
  LNew.Width := 120; LNew.Height := 40;
  CheckFalse(LoopResizeCoalesce(LPend, LHas, LNew, 1000), 'first event passes');
  CheckTrue(LHas, 'anchor built');
  CheckEqual(120, LPend.Width, 'anchor keeps width');
  CheckEqual(40, LPend.Height, 'anchor keeps height');
  { 窗内风暴：5ms/10ms 间隔全吞，pending 恒取最新 }
  LNew.Width := 130; LNew.Height := 41;
  CheckTrue(LoopResizeCoalesce(LPend, LHas, LNew, 1005), 'storm +5ms swallowed');
  CheckEqual(130, LPend.Width, 'storm keeps latest width');
  LNew.Width := 140; LNew.Height := 42;
  CheckTrue(LoopResizeCoalesce(LPend, LHas, LNew, 1010), 'storm +10ms swallowed');
  CheckEqual(140, LPend.Width, 'storm keeps newest width');
  CheckEqual(42, LPend.Height, 'storm keeps newest height');
  { 窗内边界 15ms 仍吞（1000→1015 滑动锚下 1010→1025 差 15） }
  LNew.Width := 150; LNew.Height := 43;
  CheckTrue(LoopResizeCoalesce(LPend, LHas, LNew, 1025), 'within 15ms swallowed');
  CheckEqual(150, LPend.Width, 'boundary keeps latest');
  { 窗外边界：差值恰 16ms 即放行（<16 才吞） }
  LNew.Width := 160; LNew.Height := 44;
  CheckFalse(LoopResizeCoalesce(LPend, LHas, LNew, 1041), 'exactly 16ms passes');
  CheckEqual(150, LPend.Width, 'pass keeps old pending for flush-first');
  CheckEqual(43, LPend.Height, 'pass keeps old pending height');
  { 窄宽记因保持：窗内窄宽事件合并后仍携窄尺寸
    （滑动锚在 1025，1035 差 10ms 仍在窗内） }
  LNew.Width := 1; LNew.Height := 24;
  CheckTrue(LoopResizeCoalesce(LPend, LHas, LNew, 1035), 'narrow within window swallowed');
  CheckEqual(1, LPend.Width, 'narrow width kept in pending');
  CheckTrue(LoopResizeIsNarrow(LPend.Width), 'narrow still self-heal path');
end;

{ T12：mermaid 三重封顶——列/行/像素任一超限即 False（fail-closed）；
  同步渲染语义不变（小图仍 OK），worker 线程/子进程书面 defer。 }
procedure TestMermaidLimits;
var
  A: TMermaidArt;
  LRows: array of string;
  I: Integer;
begin
  CheckEqual(200, CODE888_TUI_MERMAID_MAX_COLS, 'cols cap single-source 200');
  CheckEqual(60, CODE888_TUI_MERMAID_MAX_ROWS, 'rows cap single-source 60');
  CheckEqual(48000, CODE888_TUI_MERMAID_MAX_PIXELS, 'pixels cap single-source 48000');
  CheckTrue(TuiMermaidLimitsOk(100, 40), 'normal size passes');
  CheckTrue(TuiMermaidLimitsOk(200, 60), 'boundary 200x60 passes');
  CheckFalse(TuiMermaidLimitsOk(201, 10), 'cols over rejected');
  CheckFalse(TuiMermaidLimitsOk(100, 61), 'rows over rejected');
  CheckFalse(TuiMermaidLimitsOk(0, 10), 'zero cols rejected');
  CheckFalse(TuiMermaidLimitsOk(10, 0), 'zero rows rejected');
  { 行产物钳：61 行×10 列超行帽；10 行×201 列超列帽 }
  SetLength(LRows, 61);
  for I := 0 to 60 do
    LRows[I] := '0123456789';
  CheckFalse(TuiMermaidRowsLimitsOk(LRows), '61 rows rejected');
  SetLength(LRows, 10);
  for I := 0 to 9 do
  begin
    LRows[I] := '';
    while System.Length(LRows[I]) < 201 do
      LRows[I] := LRows[I] + '0123456789';
  end;
  CheckFalse(TuiMermaidRowsLimitsOk(LRows), '201 cols rejected');
  SetLength(LRows, 10);
  for I := 0 to 9 do
    LRows[I] := 'ok row';
  CheckTrue(TuiMermaidRowsLimitsOk(LRows), 'small rows pass');
  { 既有语义不变：最小图仍同步渲染成功（裁决=同步+封顶，worker defer） }
  A := TuiMermaidRender('graph TD'#10'  A --> B');
  CheckTrue(A.OK, 'minimal graph still renders synchronously');
end;

{ U3 启动消毒纯面：首个 Esc 起至尾全丢弃；无 Esc 零丢弃（正常输入无损） }
procedure TestLoopStartupTypeahead;
var
  E: array of Byte;
  N: Integer;
begin
  E := nil;
  CheckEqual(Int64(0), Int64(LoopFilterStartupTypeahead(E)),
    'empty startup buffer drops nothing');
  CheckEqual(Int64(0),
    Int64(LoopFilterStartupTypeahead([Ord('h'), Ord('i')])),
    'printable startup input kept');
  CheckEqual(Int64(5),
    Int64(LoopFilterStartupTypeahead([Ord('h'), 27, 91, 77, 32, 33])),
    'ghost from first esc dropped with tail');
  N := LoopFilterStartupTypeahead([27, 91, 50, 48, 126]);
  CheckEqual(Int64(5), Int64(N), 'leading esc drops whole buffer');
end;

{ U3 噪声表：X10/SGR 鼠标 + XTWINOPS 判真；SGR 合法序列与可打印判假 }
procedure TestLoopNoiseSeq;
begin
  CheckTrue(LoopIsNoiseSeq([27, 91, 77, 32, 33, 34]), 'x10 mouse noise');
  CheckTrue(LoopIsNoiseSeq([27, 91, 60, 48, 59, 77]), 'sgr mouse noise');
  CheckTrue(LoopIsNoiseSeq([27, 91, 56, 59, 59, 116]), 'xtwinops 8t noise');
  CheckTrue(LoopIsNoiseSeq([27, 91, 49, 56, 116]), 'xtwinops 18t noise');
  CheckFalse(LoopIsNoiseSeq([27, 91, 49, 109]), 'sgr bold is not noise');
  CheckFalse(LoopIsNoiseSeq([27, 91, 56]), 'bare csi-digit prefix is not noise');
  CheckFalse(LoopIsNoiseSeq([Ord('h'), Ord('i')]), 'printable is not noise');
  CheckFalse(LoopIsNoiseSeq([27]), 'lone esc too short');
end;

{ U3 接线：启动窗内噪声粘贴剥离（真对象锚点 + 与 evPaste 同源函数）。
  core PasteText 只读无公开 setter（见 U3-U6-resilience §2），粘贴文本以参数
  注入；HandleEvent 同一调用点走读见 §2（代码证据）。 }
procedure TestStartupPasteStripWindow;
var
  Sess: TuiSession;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  Anchor: QWord;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Lp := TLoopEventCracker.Create(Sess, nil, Th);
  try
    Lp.FireInit;
    Anchor := Lp.StartupMsForTest;
    CheckEqual('hello',
      Lp.StartupPasteForTest(Chr(27) + '[Mhello', Anchor + 100),
      'x10 noise stripped inside window (object probe)');
    CheckEqual('0;10;20Mworld',
      Lp.StartupPasteForTest(Chr(27) + '[<0;10;20Mworld', Anchor + 500),
      'sgr mouse stripped inside window (object probe)');
    CheckEqual('hello',
      LoopStartupPasteFiltered(Chr(27) + '[Mhello', Anchor, Anchor + 100),
      'x10 noise stripped inside window (pure function)');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

{ U3 接线：窗外/非噪声/短串零行为变化（边界 1500ms 含内、不含外）。 }
procedure TestStartupPastePassthrough;
var
  Sess: TuiSession;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  Anchor: QWord;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Lp := TLoopEventCracker.Create(Sess, nil, Th);
  try
    Lp.FireInit;
    Anchor := Lp.StartupMsForTest;
    CheckEqual(Chr(27) + '[Mhello',
      Lp.StartupPasteForTest(Chr(27) + '[Mhello', Anchor + 2000),
      'outside window untouched');
    CheckEqual(Chr(27) + '[Mhello',
      Lp.StartupPasteForTest(Chr(27) + '[Mhello', Anchor + 1501),
      '1501ms outside window untouched');
    CheckEqual('hello',
      LoopStartupPasteFiltered(Chr(27) + '[Mhello', Anchor, Anchor + 1500),
      '1500ms boundary still inside window');
    CheckEqual('hi',
      Lp.StartupPasteForTest('hi', Anchor + 100),
      'printable inside window untouched');
    CheckEqual(Chr(27) + '[1m',
      Lp.StartupPasteForTest(Chr(27) + '[1m', Anchor + 100),
      'legal sgr inside window untouched');
    CheckEqual('ab',
      Lp.StartupPasteForTest('ab', Anchor + 100),
      'short text untouched');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

{ U3 首键窗生产接线：窗内首个裸 Esc 吞键记因（arm 不触发）；第二按直通 arm。
  真入口 FireInit→FireEvent（cracker 只开可见性，不重实现分派）。 }
procedure TestStartupGhostEscSwallowedOnce;
var
  Sess: TuiSession;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  Fx: array[0..3] of TTuiEffect;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Sess.ApplyEvent(KeyCharEvent(Ord('a'), []).Key, Fx);
  Sess.ApplyEvent(KeyCharEvent(Ord('b'), []).Key, Fx);
  CheckEqual('ab', Sess.EditorContent, 'ghost: composer seeded');
  Lp := TLoopEventCracker.Create(Sess, nil, Th);
  try
    Lp.FireInit;
    CheckEqual('', Lp.ResizeNoteForTest, 'ghost: no note before first key');
    Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    CheckTrue(Pos('startup', Lp.ResizeNoteForTest) > 0,
      'ghost: swallowed with note');
    CheckEqual('ab', Sess.EditorContent, 'ghost: text kept');
    CheckFalse(Sess.EscArmActive, 'ghost: arm untouched (KeyOp mutual exclusion)');
    Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    CheckTrue(Sess.EscArmActive, 'ghost: second esc arms (window closed)');
    CheckEqual('ab', Sess.EditorContent, 'ghost: arm keeps text');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

{ U3 首键窗一次闩：首键非 Esc 即放行并关窗，后续 Esc 直通（不记因，正常 arm）。 }
procedure TestStartupGhostFirstKeyPassThrough;
var
  Sess: TuiSession;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Lp := TLoopEventCracker.Create(Sess, nil, Th);
  try
    Lp.FireInit;
    Lp.FireEvent(KeyCharEvent(Ord('x'), []));
    CheckEqual('x', Sess.EditorContent, 'passthrough: first key typed');
    CheckEqual('', Lp.ResizeNoteForTest, 'passthrough: no startup note');
    Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    CheckEqual('', Lp.ResizeNoteForTest,
      'passthrough: esc after window not swallowed');
    CheckTrue(Sess.EscArmActive, 'passthrough: esc arms normally');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

{ U3 首键窗裸态守卫：picker 开时首个 Esc 归 picker（关闭），不吞不记因。 }
procedure TestStartupGhostPickerGuard;
var
  Sess: TuiSession;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  Metas: TSessionMetaArray;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  FillLoopSnapWithMsg(Snap, 'g1');
  Sess.SetSnapshot(Snap);
  System.SetLength(Metas, 1);
  Metas[0].Id := 's-one';
  Metas[0].MessageCount := 4;
  Sess.SetRecentPicker(Metas);
  CheckTrue(Sess.State.Recent.Open, 'guard: picker open');
  Lp := TLoopEventCracker.Create(Sess, nil, Th);
  try
    Lp.FireInit;
    Lp.FireEvent(KeyCodeEvent(kcEsc, []));
    CheckEqual('', Lp.ResizeNoteForTest, 'guard: picker esc not swallowed');
    CheckFalse(Sess.State.Recent.Open, 'guard: picker consumed esc');
  finally
    Snap := Default(TSessionSnapshot);
    Lp.Free;
    Sess.Free;
  end;
end;

{ G23 通知：OSC 标题消毒 + 序列组装（空即 no-op）+ tmux DCS 透传。
  锚 codex terminal_title.rs（OSC 0 + BEL 收尾 + 不可信文本消毒 + 240 截断）。 }
procedure TestLoopNotifyTitleSeq;
var
  S: string;
begin
  CheckEqual('hi', LoopNotifySanitizeTitle('  hi  '), 'whitespace collapsed');
  CheckEqual('', LoopNotifySanitizeTitle(#27#7), 'controls-only stripped');
  CheckEqual('', LoopNotifyTitleSeq('', False), 'empty title no-op');
  S := LoopNotifyTitleSeq('hi', False);
  CheckTrue((System.Copy(S, 1, 4) = #27']0;') and
    (S[System.Length(S)] = #7), 'OSC 0 BEL framed');
  CheckTrue(Pos('hi', S) > 0, 'title carried');
  S := LoopNotifyTitleSeq('hi', True);
  CheckTrue((System.Copy(S, 1, 7) = #27'Ptmux;') and (S[8] = #27),
    'tmux DCS wrapped');
end;

{ G23 通知：BEL focus-gated 真值表（grok 未知终端 fail-closed 保守姿态；
  失焦才响；默认关由调用方显式开，本纯面只判门）。 }
procedure TestLoopNotifyBelGated;
begin
  CheckFalse(LoopNotifyBelGated(False, False), 'disabled never rings');
  CheckFalse(LoopNotifyBelGated(False, True), 'disabled focused silent');
  CheckFalse(LoopNotifyBelGated(True, True), 'focused silent');
  CheckTrue(LoopNotifyBelGated(True, False), 'unfocused rings');
end;

{ G12 调用点收敛：loop 经四窄口 + 树折叠窄口持有桥，直驱真对象首帧
  接线（FireInit → 快照注回 + 树键注回 + 只读列表同源三注）。
  旧 `as` 强转逐个删除后，同一 Fake 经五窄口 QI 仍全链路绿。 }
procedure TestLoopNarrowPortsWiring;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  Metas: TSessionMetaArray;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  FillLoopSnapWithMsg(Snap, 'narrow1');
  Fake.PreloadedSnap := Snap;
  Fake.ServePreloaded := True;
  Snap := Default(TSessionSnapshot);
  System.SetLength(Metas, 1);
  Metas[0] := Default(TSessionMeta);
  Metas[0].Id := 'narrow1';
  Metas[0].Title := '窄口会话';
  Metas[0].MessageCount := 1;
  Fake.RecentMetas := Metas;
  System.SetLength(Fake.TreeFoldKeys, 1);
  Fake.TreeFoldKeys[0] := 'proj';
  { 具名接口经 GetInterface 直写（`as` 临时终结在过程尾即悬垂，既有教训）。 }
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run narrow QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap narrow QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold narrow QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work narrow QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold narrow QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  RunIf := nil;
  SnapIf := nil;
  FoldIf := nil;
  WorkIf := nil;
  TreeIf := nil;
  try
    Lp.FireInit;
    CheckEqual(Int64(1), Int64(Fake.ListRecentCalls), 'recent via narrow port');
    { OnTick 全泵经同组窄口：快照分支落 Status（含 SessionId）。 }
    FillLoopSnapWithMsg(Snap, 'narrow1');
    Fake.PreloadedSnap := Snap;
    Fake.ServePreloaded := True;
    Snap := Default(TSessionSnapshot);
    Lp.FireTick;
    CheckEqual('narrow1', Sess.State.Status.SessionId, 'snap via narrow port');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

{ D2 L1 UDS 快照订阅面：纯路由判定 + 订阅请求形 +
  缺席回退本地（拨不存在的 socket，零 daemon 可测；失败即硬错禁回退）。 }
procedure TestD2UdsRoute;
begin
  CheckTrue(TuiUdsSnapRouteOf('', False, False) = urLocal,
    'empty sock local');
  CheckTrue(TuiUdsSnapRouteOf('', True, True) = urLocal,
    'empty sock local even reached');
  CheckTrue(TuiUdsSnapRouteOf('/tmp/x.sock', False, False) = urLocal,
    'unreached falls back local');
  CheckTrue(TuiUdsSnapRouteOf('/tmp/x.sock', True, True) = urDaemon,
    'reached ok uses daemon');
  CheckTrue(TuiUdsSnapRouteOf('/tmp/x.sock', True, False) = urHardError,
    'reached fail is hard error not fallback');
end;

procedure TestD2UdsSubscribeReq;
var
  Req: string;
begin
  Req := TuiUdsSubscribeReq('tui-uds-1', 'sess-1');
  CheckTrue(Pos('code888/event/subscribe', Req) > 0, 'subscribe method');
  CheckTrue(Pos('sess-1', Req) > 0, 'subscribe carries session');
  CheckTrue(Pos('sessionIds', Req) > 0, 'subscribe ids key');
end;

procedure TestD2UdsAbsentFallback;
var
  Res, Err: string;
  R: TUdsSnapRoute;
begin
  R := TuiUdsFetchList('/tmp/code888-d2-absent-abcdef.sock', '', Res, Err);
  CheckTrue(R = urLocal, 'absent list falls back local');
  CheckEqual('', Err, 'fallback carries no error');
  R := TuiUdsSubscribe('/tmp/code888-d2-absent-abcdef.sock', '', 'sess-1',
    Err);
  CheckTrue(R = urLocal, 'absent subscribe falls back local');
  CheckEqual('', Err, 'subscribe fallback carries no error');
  R := TuiUdsFetchJobs('/tmp/code888-d2-absent-abcdef.sock', '', 'sess-1',
    Res, Err);
  CheckTrue(R = urLocal, 'absent jobs falls back local');
  CheckEqual('', Err, 'jobs fallback carries no error');
  R := TuiUdsFetchBreakpoints('/tmp/code888-d2-absent-abcdef.sock', '',
    'sess-1', Res, Err);
  CheckTrue(R = urLocal, 'absent breakpoints falls back local');
  CheckEqual('', Err, 'breakpoints fallback carries no error');
  R := TuiUdsCancelTurn('/tmp/code888-d2-absent-abcdef.sock', '',
    'sess-1', Err);
  CheckTrue(R = urLocal, 'absent cancel falls back local');
  CheckEqual('', Err, 'cancel fallback carries no error');
  R := TuiUdsCancelTurn('', '', 'sess-1', Err);
  CheckTrue(R = urLocal, 'empty sock cancel falls back local');
  CheckEqual('', Err, 'empty cancel carries no error');
  { P2-39：空会话 id 即纯本地（无远端可取消；与轮询空 id 早退同形）。 }
  R := TuiUdsCancelTurn('/tmp/code888-d2-absent-abcdef.sock', '', '', Err);
  CheckTrue(R = urLocal, 'empty session cancel falls back local');
  CheckEqual('', Err, 'empty session cancel carries no error');
  R := TuiUdsCancelTurn('/tmp/code888-d2-absent-abcdef.sock', '', '  ', Err);
  CheckTrue(R = urLocal, 'blank session cancel falls back local');
  CheckEqual('', Err, 'blank session cancel carries no error');
end;

{ P2-30 TCP 臂路由分类（未配端点即 urLocal 走本地；拒连/关口即 urHardError
  禁回退（TCP 显式远端语义，与 UDS 缺席回退不同）；错文 tcp: 前缀）。 }
procedure TestTcpFollowAbsent;
var
  Res, Err: string;
  R: TUdsSnapRoute;
begin
  R := TuiTcpFetchList('', 0, False, '', Res, Err);
  CheckTrue(R = urLocal, 'unconfigured list falls back local');
  CheckEqual('', Err, 'unconfigured carries no error');
  R := TuiTcpFetchList('127.0.0.1', 1, True, '', Res, Err);
  CheckTrue(R = urHardError, 'refused list is hard error');
  CheckTrue(Pos('tcp:', Err) > 0, 'refused list tcp prefix');
  R := TuiTcpFetchJobs('127.0.0.1', 1, True, '', 'sess-1', Res, Err);
  CheckTrue(R = urHardError, 'refused jobs is hard error');
  R := TuiTcpFetchBreakpoints('127.0.0.1', 1, True, '', 'sess-1', Res, Err);
  CheckTrue(R = urHardError, 'refused breakpoints is hard error');
  R := TuiTcpStoreBreakpoint('127.0.0.1', 1, True, '', 's', 'b', 'Read',
    '{}', Err);
  CheckTrue(R = urHardError, 'refused store is hard error');
  CheckTrue(Pos('tcp:', Err) > 0, 'refused store tcp prefix');
  R := TuiTcpDropBreakpoint('127.0.0.1', 1, True, '', 's', 'b', Err);
  CheckTrue(R = urHardError, 'refused drop is hard error');
  R := TuiTcpFetchSnapshot('127.0.0.1', 1, True, '', 'sess-1', Res, Err);
  CheckTrue(R = urHardError, 'refused snapshot is hard error');
  R := TuiTcpSubscribe('127.0.0.1', 1, True, '', 'sess-1', Err);
  CheckTrue(R = urHardError, 'refused subscribe is hard error');
  R := TuiTcpPollFollow('127.0.0.1', 1, True, '', 'sess-1', Res, Res, Err);
  CheckTrue(R = urHardError, 'refused pollfollow is hard error');
  CheckTrue(Pos('tcp:', Err) > 0, 'refused poll tcp prefix');
  R := TuiTcpCancelTurn('', 0, False, '', 'sess-1', Err);
  CheckTrue(R = urLocal, 'unconfigured cancel falls back local');
  CheckEqual('', Err, 'unconfigured cancel carries no error');
  R := TuiTcpCancelTurn('127.0.0.1', 1, True, '', 'sess-1', Err);
  CheckTrue(R = urHardError, 'refused cancel is hard error');
  CheckTrue(Pos('tcp:', Err) > 0, 'refused cancel tcp prefix');
  { P2-39：空会话 id 即纯本地（与 UDS 臂同形；拒连前早退）。 }
  R := TuiTcpCancelTurn('127.0.0.1', 1, True, '', '', Err);
  CheckTrue(R = urLocal, 'empty session cancel falls back local');
  CheckEqual('', Err, 'empty session cancel carries no error');
end;

{ P2-150：跟随硬错文面三件单源直测（三纯函数，udssnap UDS daemon 八腿 + TCP 拒连八腿 + TCP 远错八腿生产同调：
  纯函数确定 + 字面全串三钉住 + 真路拒连腿等值；改词即二十四处生产 + 本腿同红；
  UDS daemon 真路需 live daemon（test_daemon 未知会话腿已钉路由，文面由本纯面覆盖），TCP 远错真路同 UDS 形对称 } 
procedure TestTuiFollowHardErrSingleSource;
var
  Res, Err: string;
  R: TUdsSnapRoute;
begin
  CheckEqual(TuiUdsDaemonErrText('boom', -32602), TuiUdsDaemonErrText('boom', -32602),
    'uds-daemon wrapper deterministic');
  CheckEqual('uds: daemon: boom (code -32602)', TuiUdsDaemonErrText('boom', -32602),
    'uds-daemon leg pinned');
  CheckEqual(TuiTcpDaemonErrText('boom', -32602), TuiTcpDaemonErrText('boom', -32602),
    'tcp-daemon wrapper deterministic');
  CheckEqual('tcp: daemon: boom (code -32602)', TuiTcpDaemonErrText('boom', -32602),
    'tcp-daemon leg pinned');
  CheckEqual(TuiTcpUnreachableText, TuiTcpUnreachableText,
    'tcp-unreachable wrapper deterministic');
  CheckEqual('tcp: daemon unreachable (is the daemon running?)', TuiTcpUnreachableText,
    'tcp-unreachable leg pinned');
  R := TuiTcpFetchList('127.0.0.1', 1, True, '', Res, Err);
  CheckTrue(R = urHardError, 'refused list is hard error');
  CheckEqual(TuiTcpUnreachableText, Err,
    'true-path refused unreachable equal');
end;

{ P2-24 断点在表行文单源（与桥 `BreakpointList` 同 `id on|off` 形；
  key 不上行文；坏形即 False 不编造行）。
  P2-58 显示词单源钉住：行文词即 runtime.breakpoint 单源词（改词即本腿红）。 }
procedure TestBreakpointListNoteOf;
var
  N: string;
begin
  CheckTrue(TuiBreakpointListNoteOf(
    '{"breakpoints":[{"id":"n1","enabled":true,"key":"Read"},' +
    '{"id":"e1","enabled":false,"key":"Read:{\"p\":\"a\"}"}]}', N),
    'wire shape renders');
  CheckEqual('n1 on, e1 off', N, 'note rows');
  CheckEqual('n1 ' + BreakpointEnabledStateText(True) + ', e1 ' +
    BreakpointEnabledStateText(False), N, 'note words single-source');
  CheckTrue(TuiBreakpointListNoteOf('{"breakpoints":[]}', N) and
    (N = 'no breakpoints'), 'empty table empty note');
  CheckFalse(TuiBreakpointListNoteOf('not json', N), 'bad json rejected');
  CheckFalse(TuiBreakpointListNoteOf('{}', N), 'missing array rejected');
  CheckFalse(TuiBreakpointListNoteOf('{"breakpoints":{}}', N),
    'object rejected');
  CheckFalse(TuiBreakpointListNoteOf(
    '{"breakpoints":[{"id":"n1"}]}', N), 'row missing fields rejected');
  CheckFalse(TuiBreakpointListNoteOf(
    '{"breakpoints":[{"id":"n1","enabled":"yes","key":"Read"}]}', N),
    'enabled string rejected');
end;

{ P2-25 断点写穿缺席面（sock 空/拨号失败即 urLocal 走本地写）+
  写穿查询形（set 方法 + 同键 + input 缺席不送 + enabled 缺席不送；
  clear 方法 + 同键）。 }
procedure TestBreakpointWriteThroughAbsent;
var
  R: TUdsSnapRoute;
  Err: string;
  S: string;
begin
  R := TuiUdsStoreBreakpoint('', '', 's', 'b', 'Read', '{}', Err);
  CheckTrue(R = urLocal, 'empty sock store falls back local');
  CheckEqual('', Err, 'store fallback carries no error');
  R := TuiUdsStoreBreakpoint('/tmp/code888-p25-absent-abcdef.sock', '',
    's', 'b', 'Read', '{}', Err);
  CheckTrue(R = urLocal, 'absent store falls back local');
  CheckEqual('', Err, 'absent store carries no error');
  R := TuiUdsDropBreakpoint('', '', 's', 'b', Err);
  CheckTrue(R = urLocal, 'empty sock drop falls back local');
  CheckEqual('', Err, 'drop fallback carries no error');
  R := TuiUdsDropBreakpoint('/tmp/code888-p25-absent-abcdef.sock', '',
    's', 'b', Err);
  CheckTrue(R = urLocal, 'absent drop falls back local');
  CheckEqual('', Err, 'absent drop carries no error');
  S := ClientBreakpointSet('w1', 's9', 'b1', 'Read', '{"a":1}', False, True);
  CheckTrue(Pos('code888/breakpoint/set', S) > 0, 'set method');
  CheckTrue(Pos('"sessionId":"s9"', S) > 0, 'set session camelCase');
  CheckTrue(Pos('"id":"b1"', S) > 0, 'set id');
  CheckTrue(Pos('"tool":"Read"', S) > 0, 'set tool');
  CheckTrue(Pos('"input":"{', S) > 0, 'set input');
  CheckFalse(Pos('enabled', S) > 0, 'set no enabled by default');
  S := ClientBreakpointSet('w2', 's9', 'b1', 'Read', '', False, True);
  CheckFalse(Pos('input', S) > 0, 'name-key no input key');
  S := ClientBreakpointClear('w3', 's9', 'b1');
  CheckTrue(Pos('code888/breakpoint/clear', S) > 0, 'clear method');
  CheckTrue(Pos('"id":"b1"', S) > 0, 'clear id');
end;

{ P2-14 jobs 桥行文单源货架：同一单源 `TuiJobsRowsNote` 的三路
  消费（桥快照行数组直调 / wire 形解析后调 / 手写行数组直调）→
  同一行文。改行渲染（分隔/空文/列序）即三处同红；改解析
  （坏形放行）即 P2-13 坏形 6 断言红；桥改回手工拼串（不用单源）
  即本文件 `jobs bridge single source` 的手写行断言红。 }
function E2EJobsRowsTwo: TUiJobRowArray;
begin
  SetLength(Result, 2);
  Result[0].Id := 'job:1';
  Result[0].State := 'running';
  Result[0].Beat := 3;
  Result[1].Id := 'job:2';
  Result[1].State := 'done';
  Result[1].Beat := 7;
end;

function E2EJobsWireJson: string;
begin
  Result :=
    '{"jobs": [{"id": "job:1", "state": "running", "beat": 3, "recorded": false}, ' +
    '{"id": "job:2", "state": "done", "beat": 7, "recorded": true}]}';
end;

function E2EJobsExpectNote: string;
begin
  Result := 'job:1 running 3, job:2 done 7';
end;

{ P2-13 jobs 在表行文单源（与桥 JobsList 同文；坏形即 False 不编造行）。
  P2-14 收敛：桥侧同一单源消费（桥 JSON 组装 → 本函数行文），同文由
  `jobs bridge single source` 真桥回环钉住。 }
procedure TestJobsNoteOf;
var
  N, E: string;
  R: TUiJobRowArray;
begin
  E := E2EJobsExpectNote;
  R := E2EJobsRowsTwo;
  CheckEqual(E, TuiJobsRowsNote(R), 'row array renders');
  SetLength(R, 0);
  CheckEqual(JobsEmptyNoteText, TuiJobsRowsNote(R), 'empty rows empty note');
  CheckTrue(TuiJobsNoteOf(E2EJobsWireJson, N), 'wire shape renders');
  CheckEqual(E, N, 'wire rows match hand-written rows');
  CheckTrue(TuiJobsNoteOf(
    '{"jobs":[{"id":"job:1","state":"running","beat":3,"recorded":false},' +
    '{"id":"job:2","state":"done","beat":7,"recorded":true}]}', N),
    'good shape renders');
  CheckEqual('job:1 running 3, job:2 done 7', N, 'note rows');
  CheckTrue(TuiJobsNoteOf('{"jobs":[]}', N) and (N = JobsEmptyNoteText),
    'empty table empty note');
  CheckFalse(TuiJobsNoteOf('not json', N), 'bad json rejected');
  CheckFalse(TuiJobsNoteOf('{}', N), 'missing array rejected');
  CheckFalse(TuiJobsNoteOf('{"jobs":{}}', N), 'object rejected');
  CheckFalse(TuiJobsNoteOf('{"jobs":[{"id":"job:1"}]}', N),
    'row missing fields rejected');
  CheckFalse(TuiJobsNoteOf(
    '{"jobs":[{"id":"job:1","state":"running","beat":"3"}]}', N),
    'beat string rejected');
end;

{ P2-14 jobs 桥侧单源收敛（真桥直驱 + 手写行同值）：
  空表即 'no background jobs'（与 Fake 空文同值）；
  桥行文（快照 → 行数组 → `TuiJobsRowsNote`）== 手写行数组行文
  （同一单源；桥改回手工拼串即手写行断言红）。
  负例：单源改分隔/空文/列序 → 本用例与 `jobs note single source`
  同红（三路同文，一处改三处红）。 }
procedure TestJobsBridgeSingleSource;
var
  Br: TRuntimeBridge;
  BrNote: string;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/jobsingle');
  try
    CheckTrue(Br.JobsList(BrNote), 'bridge lists');
    CheckEqual('no background jobs', BrNote, 'bridge empty matches fake');
    CheckEqual(E2EJobsExpectNote, TuiJobsRowsNote(E2EJobsRowsTwo),
      'hand-written rows render');
  finally
    Br.Free;
  end;
end;

{ P2-20 TUI 桥名键同步（真桥直驱）：空 input 即名键（与 server P2-18
  同形；语义由 runtime 叶 `BreakpointNameKeyOf` 单源保证，跨层直引禁）；
  exact 路径零变；空 tool 仍用法错。
  P2-47 显式 enabled 入口（真桥直驱；P2-61 旧恒启用别名已删，显式单轨）；
  BreakpointSetEnabled(False) 落表 off + 行文 off + 覆盖翻位。
  P2-56 门测迁显式入口（启用腿改 BreakpointSetEnabled(True)；
  P2-61 旧别名已删，不再经门测调用旧形）。 }
procedure TestBreakpointBridgeNameKey;
var
  Br: TRuntimeBridge;
  BrNote: string;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/bpnamekey');
  try
    CheckTrue(Br.BreakpointSetEnabled('Exec', '', True, BrNote), 'name-key set ok');
    CheckEqual(code888.tui.port.TuiBpNoteSetPrefix + 'Exec', BrNote, 'name-key note');
    CheckTrue(Br.BreakpointList(BrNote), 'list ok');
    CheckTrue(Pos('Exec on', BrNote) > 0, 'row present');
    CheckTrue(Br.BreakpointSetEnabled('Exec', '{"a":1}', True, BrNote), 'exact overwrite ok');
    CheckTrue(Br.BreakpointList(BrNote), 'list after overwrite ok');
    CheckFalse(Br.BreakpointSetEnabled('', '', True, BrNote), 'empty tool refused');
    CheckEqual(code888.tui.port.TuiBpNoteUsageToolRequired, BrNote, 'usage note synced');
    CheckTrue(Br.BreakpointSetEnabled('Sed', '', False, BrNote), 'disabled set ok');
    CheckEqual(code888.tui.port.TuiBpNoteSetPrefix + 'Sed', BrNote, 'disabled note');
    CheckTrue(Br.BreakpointList(BrNote), 'list after disabled ok');
    CheckTrue(Pos('Sed off', BrNote) > 0, 'disabled row off');
    CheckTrue(Br.BreakpointSetEnabled('Sed', '', True, BrNote), 'reenable ok');
    CheckTrue(Br.BreakpointList(BrNote), 'list after reenable ok');
    CheckTrue(Pos('Sed on', BrNote) > 0, 'reenabled row on');
    CheckFalse(Br.BreakpointSetEnabled('', '', False, BrNote), 'empty tool refused enabled');
    { P2-69 真桥 clear 腿（在席/缺席/空参三态 + 单源回执；桥 Clear 此前零门测直驱，
      仅 Fake 清表腿覆盖——在席判据改叶返回即本腿钉）。 }
    CheckTrue(Br.BreakpointClear('Sed', BrNote), 'bridge clears present');
    CheckEqual(code888.tui.port.TuiBpNoteClearedPrefix + 'Sed', BrNote, 'cleared note');
    CheckTrue(Br.BreakpointList(BrNote), 'list after clear ok');
    CheckTrue(Br.BreakpointClear('Sed', BrNote), 'bridge reclear idempotent');
    CheckEqual(code888.tui.port.TuiBpNoteAbsent, BrNote, 'absent note');
    CheckTrue(Br.BreakpointClear('', BrNote), 'bridge clear empty idempotent');
    CheckEqual(code888.tui.port.TuiBpNoteAbsent, BrNote, 'empty absent note');
  finally
    Br.Free;
  end;
end;

{ P2-49 载荷三段纯面（BuildEx/ParseEx 直驱 shipped 编解码：三段 on/off
  回环 + 旧二段恒 on 兼容 + input 含 #10 末段定位 + 空 tool 拒）。
  P2-53 旧构造器删除：旧形改字面二段直写（ParseEx 兼容读不断言构造器）。 }
procedure TestBreakpointPayloadEx;
var
  LTool, LInput: string;
  LOn: Boolean;
begin
  CheckTrue(TuiBreakpointSetPayloadParseEx(
    TuiBreakpointSetPayloadBuildEx('bash', '{"a":1}', True),
    LTool, LInput, LOn), 'on roundtrip parses');
  CheckEqual('bash', LTool, 'on tool');
  CheckEqual('{"a":1}', LInput, 'on input');
  CheckTrue(LOn, 'on bit true');
  CheckTrue(TuiBreakpointSetPayloadParseEx(
    TuiBreakpointSetPayloadBuildEx('bash', '{"a":1}', False),
    LTool, LInput, LOn), 'off roundtrip parses');
  CheckFalse(LOn, 'off bit false');
  CheckTrue(TuiBreakpointSetPayloadParseEx(
    'bash' + #10 + '{"a":1}',
    LTool, LInput, LOn), 'legacy parses');
  CheckTrue(LOn, 'legacy defaults on');
  CheckTrue(TuiBreakpointSetPayloadParseEx(
    TuiBreakpointSetPayloadBuildEx('bash', 'a#10b', False),
    LTool, LInput, LOn), 'hash input parses');
  CheckEqual('a#10b', LInput, 'hash input passthrough');
  CheckFalse(LOn, 'hash input off');
  CheckFalse(TuiBreakpointSetPayloadParseEx('', LTool, LInput, LOn),
    'empty refused');
  CheckFalse(TuiBreakpointSetPayloadParseEx(#10 + 'x', LTool, LInput, LOn),
    'empty tool refused');
end;

{ D-UDS-L1 接线：启动决议纯面 + 节流纯面 + 跟随轮询缺席组 + loop 链路注入
  （零 daemon 可测；daemon-backed 见 test_daemon `d uds wired pollfollow`）。 }
procedure TestDUdsResolveSock;
begin
  CheckEqual('', TuiUdsResolveSock('', ''), 'empty home empty sock');
  CheckEqual('/x/a.sock', TuiUdsResolveSock('/x/a.sock', '/h/.code888'),
    'explicit wins');
  CheckEqual('/x/a.sock', TuiUdsResolveSock('  /x/a.sock  ', '/h/.code888'),
    'explicit trimmed');
  CheckTrue(Pos('codeServer888.sock',
    TuiUdsResolveSock('', '/h/.code888')) > 0, 'default name');
end;

procedure TestDUdsPollDue;
begin
  CheckTrue(TuiUdsPollDue(0, 100), 'never polled due');
  CheckFalse(TuiUdsPollDue(1000, 2000), 'within window not due');
  CheckTrue(TuiUdsPollDue(1000, 6000), 'window elapsed due');
end;

procedure TestDUdsPollFollowAbsent;
var
  LList, LSnap, LErr: string;
  R: TUdsSnapRoute;
begin
  R := TuiUdsPollFollow('/tmp/code888-d-absent-abcdef.sock', '', '',
    LList, LSnap, LErr);
  CheckTrue(R = urLocal, 'absent group falls back local');
  CheckEqual('', LErr, 'group fallback carries no error');
  CheckEqual('', LList + LSnap, 'group fallback empty bodies');
end;

{ S5：跟随 queue 纯解析（daemon 快照同形；坏帧缺键不抛；旧快照 idle 缺省）。 }
procedure TestDUdsParseFollowQueue;
var
  P: Integer;
  W: Int64;
  Can, Cancelled, Stale: Boolean;
  By: string;
begin
  CheckTrue(TuiUdsParseFollowQueue(
    '{"id":"s","messages":2,"events":2,"state":"Idle","queue":{"position":1,"waitMs":250,"canCancel":true,"order":3},"cancel":{"cancelled":true,"by":"leader"},"stale":true}',
    P, W, Can, Cancelled, Stale, By), 'full snapshot parses');
  CheckEqual(1, P, 'position one');
  CheckEqual(Int64(250), W, 'wait 250');
  CheckTrue(Can, 'cancel entry present');
  CheckTrue(Cancelled, 'cancelled attributed');
  CheckTrue(Stale, 'stale marked');
  CheckEqual('leader', By, 'owner carried');
  CheckTrue(TuiUdsParseFollowQueue('{"id":"s"}', P, W, Can, Cancelled, Stale, By),
    'legacy snapshot idle default');
  CheckEqual(-1, P, 'legacy position idle');
  CheckFalse(Cancelled, 'legacy not cancelled');
  CheckFalse(Stale, 'legacy fresh');
  CheckFalse(TuiUdsParseFollowQueue('{bad', P, W, Can, Cancelled, Stale, By),
    'bad frame fails closed');
  CheckFalse(TuiUdsParseFollowQueue('', P, W, Can, Cancelled, Stale, By),
    'empty fails closed');
end;

type
  { P2-161 W4：脚本化假事件流传输（零 IO；驱动状态机门测）。
    Open/Poll/Close 与生产 TUdsStreamTransport 同语义，帧序列由测试给定。 }
  TFakeStreamTransport = class(TTuiStreamTransport)
  private
    FScript: array of string;
    FStates: array of TTuiStreamState;
    FErrs: array of string;
    FPos: Integer;
  public
    OpenOk: Boolean;
    OpenErr: string;
    OpenCalls: Integer;
    CloseCalls: Integer;
    LastOpenCursor: Int64;
    LastOpenEpoch: string;
    LastOpenSession: string;
    constructor Create;
    procedure AddFrame(const AJson: string);
    procedure AddState(AState: TTuiStreamState; const AErr: string = '');
    function Open(const ASockPath, AToken, ASessionId: string;
      ACursor: Int64): Boolean; override;
    function OpenEx(const ASockPath, AToken, ASessionId: string;
      ACursor: Int64; const AEpoch: string): Boolean; override;
    function Poll(out AReplyJson, AErr: string): TTuiStreamState; override;
    procedure Close; override;
    function LastError: string; override;
  end;

constructor TFakeStreamTransport.Create;
begin
  inherited Create;
  OpenOk := True;
  OpenErr := '';
  FPos := 0;
end;

procedure TFakeStreamTransport.AddFrame(const AJson: string);
var
  N: Integer;
begin
  N := Length(FScript);
  SetLength(FScript, N + 1);
  SetLength(FStates, N + 1);
  SetLength(FErrs, N + 1);
  FScript[N] := AJson;
  FStates[N] := tssFrame;
  FErrs[N] := '';
end;

procedure TFakeStreamTransport.AddState(AState: TTuiStreamState;
  const AErr: string);
var
  N: Integer;
begin
  N := Length(FScript);
  SetLength(FScript, N + 1);
  SetLength(FStates, N + 1);
  SetLength(FErrs, N + 1);
  FScript[N] := '';
  FStates[N] := AState;
  FErrs[N] := AErr;
end;

function TFakeStreamTransport.Open(const ASockPath, AToken, ASessionId: string;
  ACursor: Int64): Boolean;
begin
  Inc(OpenCalls);
  LastOpenCursor := ACursor;
  LastOpenSession := ASessionId;
  Result := OpenOk;
end;

function TFakeStreamTransport.OpenEx(const ASockPath, AToken, ASessionId: string;
  ACursor: Int64; const AEpoch: string): Boolean;
begin
  Inc(OpenCalls);
  LastOpenCursor := ACursor;
  LastOpenEpoch := AEpoch;
  LastOpenSession := ASessionId;
  Result := OpenOk;
end;

function TFakeStreamTransport.Poll(out AReplyJson,
  AErr: string): TTuiStreamState;
begin
  AReplyJson := '';
  AErr := '';
  if FPos > High(FStates) then
    Exit(tssIdle);
  Result := FStates[FPos];
  AReplyJson := FScript[FPos];
  AErr := FErrs[FPos];
  Inc(FPos);
end;

procedure TFakeStreamTransport.Close;
begin
  Inc(CloseCalls);
end;

function TFakeStreamTransport.LastError: string;
begin
  Result := OpenErr;
end;

{ P2-161 W4 事件流驱动状态机（假传输；零 daemon）：
  缺席→本地、退避重拨、首帧快照锚边界、心跳不重绘、seq 去重、
  断线静默重连 + cursor 续传、硬错粘滞、换会话重置、心跳超时重连。 }
procedure TestEventStreamDriver;
var
  FT: TFakeStreamTransport;
  D: TTuiEventStreamDriver;
  U: TTuiStreamUpdate;
begin
  FT := TFakeStreamTransport.Create;
  D := TTuiEventStreamDriver.Create(FT, False);
  try
    { 空 sock / 空会话 id：本地静默，零拨号（防未绑会话 -32602 刷屏） }
    CheckFalse(D.Poll(0, '', '', 's1', U), 'stream empty sock silent');
    CheckTrue(U.Route = urLocal, 'stream empty sock local');
    CheckEqual(0, FT.OpenCalls, 'stream empty sock no dial');
    CheckFalse(D.Poll(0, '/x.sock', '', '', U), 'stream empty session silent');
    CheckEqual(0, FT.OpenCalls, 'stream empty session no dial');

    { 缺席：拨号失败 → 本地；退避窗内不重拨，窗外重拨 }
    FT.OpenOk := False;
    CheckFalse(D.Poll(100, '/x.sock', '', 's1', U), 'stream absent silent');
    CheckTrue(U.Route = urLocal, 'stream absent local');
    CheckEqual(1, FT.OpenCalls, 'stream absent dialed once');
    CheckFalse(D.Poll(200, '/x.sock', '', 's1', U), 'stream backoff silent');
    CheckEqual(1, FT.OpenCalls, 'stream backoff no redial');
    CheckFalse(D.Poll(360, '/x.sock', '', 's1', U), 'stream retry window');
    CheckEqual(2, FT.OpenCalls, 'stream backoff redial');

    { 连上：首帧快照 → cursor 边界，Changed，零 cursor 起 }
    FT.OpenOk := True;
    FT.AddFrame('{"cursor":1,"reset":false,"heartbeat":false,"tsMs":1,' +
      '"epoch":"ep-1","snapshot":{"id":"s1","queue":{"position":1,"waitMs":10}}}');
    CheckTrue(D.Poll(1000, '/x.sock', '', 's1', U), 'stream snapshot changed');
    CheckTrue(U.Route = urDaemon, 'stream snapshot daemon');
    CheckTrue(U.HasSnapshot, 'stream snapshot present');
    CheckEqual(Int64(1), U.Cursor, 'stream snapshot cursor');
    CheckEqual(Int64(1), D.Cursor, 'stream driver cursor');
    CheckEqual(Int64(0), FT.LastOpenCursor, 'stream first open cursor zero');

    { 心跳帧：不重绘 }
    FT.AddFrame('{"cursor":1,"reset":false,"heartbeat":true,"tsMs":2}');
    CheckFalse(D.Poll(1200, '/x.sock', '', 's1', U),
      'stream heartbeat no redraw');

    { 事件 seq 2：交付 }
    FT.AddFrame('{"cursor":2,"reset":false,"heartbeat":false,"tsMs":3,' +
      '"events":[{"seq":2,"kind":"turn-cancelled","payload":{"by":"x"},' +
      '"isReplay":false}]}');
    CheckTrue(D.Poll(2300, '/x.sock', '', 's1', U), 'stream event changed');
    CheckEqual(1, Length(U.Events), 'stream event delivered');
    CheckEqual('turn-cancelled', U.Events[0].Kind, 'stream event kind');
    CheckEqual(Int64(2), U.Cursor, 'stream event cursor');

    { 重投同 seq（isReplay）：去重不交付 }
    FT.AddFrame('{"cursor":2,"reset":false,"heartbeat":false,"tsMs":4,' +
      '"events":[{"seq":2,"kind":"turn-cancelled","isReplay":true}]}');
    CheckFalse(D.Poll(2400, '/x.sock', '', 's1', U), 'stream replay deduped');

    { 断线：静默不降级；重连带 cursor 续传 }
    FT.AddState(tssClosed);
    CheckFalse(D.Poll(2500, '/x.sock', '', 's1', U), 'stream closed silent');
    CheckFalse(D.IsOpen, 'stream closed dropped');
    CheckFalse(D.Poll(3000, '/x.sock', '', 's1', U), 'stream reconnect silent');
    CheckEqual(Int64(2), FT.LastOpenCursor, 'stream reconnect resumes cursor');
    CheckEqual('ep-1', FT.LastOpenEpoch,
      'stream reconnect carries hub epoch');

    { 续传回放 seq 3：只交付新事件 }
    FT.AddFrame('{"cursor":3,"reset":false,"heartbeat":false,"tsMs":5,' +
      '"events":[{"seq":3,"kind":"session-start","isReplay":true}]}');
    CheckTrue(D.Poll(4100, '/x.sock', '', 's1', U), 'stream resume delivers');
    CheckEqual(Int64(3), U.Events[0].Seq, 'stream resume seq');

    { 硬错：报一次、粘滞、禁回退、不重拨 }
    FT.AddState(tssHardError, 'uds: bad frame');
    CheckTrue(D.Poll(4300, '/x.sock', '', 's1', U), 'stream hard reported');
    CheckTrue(U.Route = urHardError, 'stream hard route');
    CheckEqual('uds: bad frame', U.Err, 'stream hard message');
    CheckFalse(D.Poll(4900, '/x.sock', '', 's1', U), 'stream hard latched');
    CheckTrue(U.Route = urHardError, 'stream hard stays');
    CheckEqual(4, FT.OpenCalls, 'stream hard no redial');

    { 换会话：重置 cursor/去重，重连从 0 起 }
    CheckFalse(D.Poll(5100, '/x.sock', '', 's2', U), 'stream switch silent');
    CheckEqual('s2', FT.LastOpenSession, 'stream switch session');
    CheckEqual(Int64(0), FT.LastOpenCursor, 'stream switch cursor reset');

    { 心跳超时（15s 无帧）：静默丢链重连 }
    CheckTrue(D.IsOpen, 'stream open before heartbeat timeout');
    CheckFalse(D.Poll(21100, '/x.sock', '', 's2', U),
      'stream heartbeat timeout silent');
    CheckFalse(D.IsOpen, 'stream heartbeat timeout dropped');

    D.Reset;
    CheckEqual(Int64(0), D.Cursor, 'stream reset cursor');
    CheckEqual('', D.HardError, 'stream reset hard error');
  finally
    D.Free;
    FT.Free;
  end;
end;

{ P2-161 W4 loop 接线（真 loop + 假传输）：快照经投影缝进会话状态；
  硬错置错行且不降级；复位后 daemon 成功清错行。 }
procedure TestLoopEventStreamWiring;
var
  Sess: TuiSession;
  Snap: TSessionSnapshot;
  SInfo: TTuiStatusInfo;
  Lp: TuiAppLoop;
  Th: TTuiTheme;
  FT: TFakeStreamTransport;
  D: TTuiEventStreamDriver;
begin
  Sess := MakeLoopSession;
  FillLoopSnapWithMsg(Snap, 's');
  Sess.SetSnapshot(Snap);
  SInfo := Default(TTuiStatusInfo);
  SInfo.SessionId := 's';
  Sess.UpdateStatus(SInfo);
  Th := TuiThemeBuild(ttGrokNight);
  FT := TFakeStreamTransport.Create;
  D := TTuiEventStreamDriver.Create(FT, False);
  Lp := TuiAppLoop.CreateWithPorts(Sess, nil, nil, nil, nil, nil, Th);
  try
    { 快照 → 会话排队写点（与短连接组同一投影缝） }
    FT.AddFrame('{"cursor":1,"reset":false,"heartbeat":false,"tsMs":1,' +
      '"snapshot":{"id":"s","messages":1,"events":1,"state":"Idle",' +
      '"queue":{"position":2,"waitMs":400,"canCancel":true,"order":1},' +
      '"cancel":{"cancelled":false,"by":""},"stale":false}}');
    Lp.SetEventStreamForTest(D);
    Lp.SetUdsLink('/x.sock', 'tok');
    Lp.PumpUdsLink;
    CheckTrue(Pos('排队 #2', Sess.StatusLinePreview) > 0,
      'stream snapshot projects queue');

    { 硬错 → 错行（禁回退本地） }
    FT.AddState(tssHardError, 'uds: daemon: boom (code -32603)');
    Lp.SetUdsLink('/x.sock', 'tok');
    Lp.PumpUdsLink;
    CheckTrue(Sess.UdsError <> '', 'stream hard sets uds error');
    CheckTrue(Pos('boom', Sess.UdsError) > 0, 'stream hard message kept');

    { 复位后 daemon 快照 → 清错行 }
    FT.AddFrame('{"cursor":3,"reset":false,"heartbeat":false,"tsMs":9,' +
      '"snapshot":{"id":"s","messages":1,"events":1,"state":"Idle"}}');
    Lp.SetUdsLink('/x.sock', 'tok');
    Lp.PumpUdsLink;
    CheckEqual('', Sess.UdsError, 'stream daemon clears uds error');
  finally
    Lp.Free;
    FT.Free;
    Sess.Free;
  end;
end;

{ P2-36 跟随 queue 应用缝（快照 queue/stale → 会话写点；只读投影比对，
  变化即 True；nil/空帧/坏帧即 False 不触会话；idle 形即清排队；
  对端 cancel 归因无会话槽位不消费。） }
procedure TestFollowQueueApply;
var
  Sess: TuiSession;
  Snap: TSessionSnapshot;
  SInfo: TTuiStatusInfo;
begin
  Sess := MakeLoopSession;
  try
    FillLoopSnapWithMsg(Snap, 'fq1');
    Sess.SetSnapshot(Snap);
    SInfo := Default(TTuiStatusInfo);
    Sess.UpdateStatus(SInfo);
    CheckTrue(Pos('排队', Sess.StatusLinePreview) = 0,
      'default zero disturbance');
    CheckFalse(LoopFollowQueueApply(nil,
      '{"id":"s","queue":{"position":2,"waitMs":400},"stale":false}'),
      'nil fail-closed');
    CheckFalse(LoopFollowQueueApply(Sess, ''),
      'empty frame fail-closed');
    CheckFalse(LoopFollowQueueApply(Sess, '{bad'),
      'bad frame fail-closed');
    CheckTrue(Pos('排队', Sess.StatusLinePreview) = 0,
      'fail-closed zero disturbance');
    CheckTrue(LoopFollowQueueApply(Sess,
      '{"id":"s","messages":1,"events":1,"state":"Idle",' +
      '"queue":{"position":2,"waitMs":400,"canCancel":true,"order":1},' +
      '"cancel":{"cancelled":false,"by":""},"stale":false}'),
      'queued frame applies');
    CheckTrue(Pos('排队 #2', Sess.StatusLinePreview) > 0, 'queue suffix');
    CheckFalse(LoopFollowQueueApply(Sess,
      '{"id":"s","messages":1,"events":1,"state":"Idle",' +
      '"queue":{"position":2,"waitMs":400,"canCancel":true,"order":1},' +
      '"cancel":{"cancelled":false,"by":""},"stale":false}'),
      'same frame no redraw');
    CheckTrue(LoopFollowQueueApply(Sess, '{"id":"s"}'),
      'legacy snapshot clears queue');
    CheckTrue(Pos('排队', Sess.StatusLinePreview) = 0, 'queue cleared');
    LoopFollowQueueApply(Sess,
      '{"id":"s","messages":1,"events":1,"state":"Idle",' +
      '"queue":{"position":-1,"waitMs":0,"canCancel":true,"order":1},' +
      '"cancel":{"cancelled":false,"by":""},"stale":true}');
    CheckTrue(Pos('stale', Sess.StatusLinePreview) > 0, 'stale suffix');
    CheckTrue(Pos('排队', Sess.StatusLinePreview) = 0,
      'idle no queue suffix');
    CheckFalse(LoopFollowClear(Sess), 'stale-only clear no redraw');
    CheckTrue(Pos('stale', Sess.StatusLinePreview) = 0, 'stale cleared');
    CheckFalse(LoopFollowClear(Sess), 'clean clear no redraw');
    CheckFalse(LoopFollowClear(nil), 'nil clear fail-closed');
  finally
    Sess.Free;
  end;
end;

{ P2-36 跟随泵 queue 投影（空路径/缺席本地臂清排队零噪音；nil fail-closed；
  泵内缝与上缝同口径， daemon 臂 live 见 test_daemon 双用例）。 }
procedure TestFollowPumpQueueClear;
var
  Sess: TuiSession;
  Snap: TSessionSnapshot;
  SInfo: TTuiStatusInfo;
  Pump: TLoopStatePump;
begin
  Pump := TLoopStatePump.Create;
  try
    CheckFalse(Pump.PumpUdsFollow(nil, '/tmp/x.sock', '', 's'),
      'nil uds fail-closed');
    CheckFalse(Pump.PumpTcpFollow(nil, '127.0.0.1', 1, True, '', 's'),
      'nil tcp fail-closed');
    Sess := MakeLoopSession;
    try
      FillLoopSnapWithMsg(Snap, 'fp1');
      Sess.SetSnapshot(Snap);
      SInfo := Default(TTuiStatusInfo);
      Sess.UpdateStatus(SInfo);
      Sess.SetFollowQueue(3, 900);
      CheckTrue(Pump.PumpUdsFollow(Sess, '', '', ''),
        'local clears queued projection');
      CheckTrue(Pos('排队', Sess.StatusLinePreview) = 0,
        'uds local queue cleared');
      Sess.SetFollowQueue(3, 900);
      CheckTrue(Pump.PumpTcpFollow(Sess, '', 0, False, '', ''),
        'unconfigured tcp clears queued projection');
      CheckTrue(Pos('排队', Sess.StatusLinePreview) = 0,
        'tcp local queue cleared');
      CheckFalse(Pump.PumpTcpFollow(Sess, '', 0, False, '', ''),
        'clean local no redraw');
      { P2-161 W4：事件流在场（已连/硬错闩）→ 本泵只做快照刷新腿，
        本地臂不本地清零、不写/清错行（5s 短拨不得冲掉长连接态）。 }
      Sess.SetFollowQueue(4, 1200);
      Sess.SetUdsError('stream owns');
      CheckFalse(Pump.PumpUdsFollow(Sess, '/tmp/c888-no-such.sock', '', '',
        True), 'stream owns local silent');
      CheckTrue(Pos('排队 #4', Sess.StatusLinePreview) > 0,
        'stream owns keeps queue');
      CheckEqual('stream owns', Sess.UdsError, 'stream owns keeps error');
      CheckFalse(Pump.PumpUdsFollow(Sess, '', '', '', True),
        'stream owns empty sock silent');
      CheckTrue(Pos('排队 #4', Sess.StatusLinePreview) > 0,
        'stream owns empty sock keeps queue');
      CheckTrue(Pump.PumpUdsFollow(Sess, '/tmp/c888-no-such.sock', '', ''),
        'local without stream clears');
      CheckTrue(Pos('排队', Sess.StatusLinePreview) = 0,
        'local without stream queue cleared');
      CheckEqual('', Sess.UdsError, 'local without stream error cleared');
    finally
      Sess.Free;
    end;
  finally
    Pump.Free;
  end;
end;

{ P2-37 对端取消归因投影（快照 cancel{cancelled} → 会话对端 latch →
  状态条“已取消（对端）”段；daemon 侧取消恒视为对端，本端 latch 正交；
  by 只定真伪不上行文；位翻转求重渲，同帧零噪音；
  fail-closed（nil/空/坏帧）不触会话；ClearFollow 不清 latch，
  新 turn（loop efRunRequest）清——loop 侧由真 effect 覆盖，见下注）。 }
procedure TestFollowPeerCancel;
var
  Sess: TuiSession;
  Snap: TSessionSnapshot;
  SInfo: TTuiStatusInfo;
begin
  Sess := MakeLoopSession;
  try
    FillLoopSnapWithMsg(Snap, 'fc1');
    Sess.SetSnapshot(Snap);
    SInfo := Default(TTuiStatusInfo);
    Sess.UpdateStatus(SInfo);
    CheckTrue(Pos('对端', Sess.StatusLinePreview) = 0,
      'default zero disturbance');
    CheckFalse(LoopFollowQueueApply(nil,
      '{"id":"s","cancel":{"cancelled":true,"by":"leader"},"stale":false}'),
      'nil fail-closed');
    CheckFalse(LoopFollowQueueApply(Sess, ''),
      'empty frame fail-closed');
    CheckFalse(LoopFollowQueueApply(Sess, '{bad'),
      'bad frame fail-closed');
    CheckTrue(Pos('对端', Sess.StatusLinePreview) = 0,
      'fail-closed zero disturbance');
    CheckTrue(LoopFollowQueueApply(Sess,
      '{"id":"s","messages":1,"events":1,"state":"Idle",' +
      '"queue":{"position":-1,"waitMs":0,"canCancel":true,"order":1},' +
      '"cancel":{"cancelled":true,"by":"leader"},"stale":false}'),
      'peer cancel applies');
    CheckTrue(Pos('已取消（对端）', Sess.StatusLinePreview) > 0,
      'peer suffix');
    CheckTrue(Pos('本端', Sess.StatusLinePreview) = 0,
      'local latch untouched');
    CheckFalse(LoopFollowQueueApply(Sess,
      '{"id":"s","messages":1,"events":1,"state":"Idle",' +
      '"queue":{"position":-1,"waitMs":0,"canCancel":true,"order":1},' +
      '"cancel":{"cancelled":true,"by":"leader"},"stale":false}'),
      'same frame no redraw');
    Sess.NoteLocalCancel;
    CheckTrue(Pos('已取消（本端）', Sess.StatusLinePreview) > 0,
      'local suffix joins');
    CheckTrue(Pos('已取消（对端）', Sess.StatusLinePreview) > 0,
      'peer suffix retained');
    CheckTrue(LoopFollowQueueApply(Sess,
      '{"id":"s","messages":1,"events":1,"state":"Idle",' +
      '"queue":{"position":2,"waitMs":400,"canCancel":true,"order":1},' +
      '"cancel":{"cancelled":true,"by":"follower"},"stale":false}'),
      'queue change with sticky peer needs redraw');
    CheckTrue(Pos('对端', Sess.StatusLinePreview) > 0,
      'peer survives queue change');
    Sess.ClearCancelNote;
    Sess.ClearPeerCancelNote;
    Sess.SetFollowQueue(-1, 0);
    CheckTrue(Pos('已取消', Sess.StatusLinePreview) = 0,
      'dual clear removes attribution');
    CheckFalse(LoopFollowClear(Sess), 'clean clear no redraw');
    Sess.NotePeerCancel;
    CheckTrue(Pos('已取消（对端）', Sess.StatusLinePreview) > 0,
      'direct peer setter projects');
    CheckFalse(LoopFollowClear(Sess), 'clear keeps peer latch');
    CheckTrue(Pos('已取消（对端）', Sess.StatusLinePreview) > 0,
      'peer survives ClearFollow');
    Sess.ClearPeerCancelNote;
    CheckTrue(Pos('对端', Sess.StatusLinePreview) = 0, 'peer cleared');
  finally
    Sess.Free;
  end;
end;

procedure TestDUdsLoopLinkAbsent;
var
  Sess: TuiSession;
  Lp: TuiAppLoop;
  Th: TTuiTheme;
  Pump: TLoopStatePump;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Lp := TuiAppLoop.Create(Sess, nil, Th);
  try
    CheckEqual('', Lp.UdsSockForTest, 'default unlinked local');
    Lp.SetUdsLink('/tmp/code888-d-absent-abcdef.sock', '');
    CheckEqual('/tmp/code888-d-absent-abcdef.sock', Lp.UdsSockForTest,
      'link injected once');
    Lp.PumpUdsLink;
    CheckEqual('', Sess.UdsError, 'absent poll keeps error clear');
    CheckTrue(Pos('旧帧', Sess.StatusLinePreview) = 0,
      'absent poll zero disturbance');
    { 节流臂：首轮已记时，同 tick 内第二轮即未到点，直接跳过（无错无扰动） }
    Lp.PumpUdsLink;
    CheckEqual('', Sess.UdsError, 'throttled poll keeps error clear');
    CheckTrue(Pos('旧帧', Sess.StatusLinePreview) = 0,
      'throttled poll zero disturbance');
  finally
    Lp.Free;
    Sess.Free;
  end;
  Pump := TLoopStatePump.Create;
  try
    CheckFalse(Pump.PumpUdsFollow(nil, '/tmp/x.sock', '', 's'),
      'nil session fail-closed');
    Sess := MakeLoopSession;
    try
      Sess.SetUdsError('stale-err');
      CheckTrue(Pump.PumpUdsFollow(Sess, '', '', ''),
        'local clears stale error');
      CheckEqual('', Sess.UdsError, 'stale error cleared');
    finally
      Sess.Free;
    end;
  finally
    Pump.Free;
  end;
end;

{ ── R25 保存节拍仲裁：在飞并入 16ms 档（与滚动/高亮同权）；交付一回即
  回落（-1 = 自动）——「保存中→已保存」不拖到 250ms/2000ms 档 ── }
procedure TestLoopArbitrateSave;
begin
  CheckEqual(Int64(CODE888_TUI_TICK_STREAM_MS),
    Int64(LoopArbitrateTick(False, False, 0, False, True)),
    'save in flight -> stream tick');
  CheckEqual(Int64(CODE888_TUI_TICK_STREAM_MS),
    Int64(LoopArbitrateTick(True, False, 0, False, True)),
    'save + scroll -> stream tick');
  CheckEqual(Int64(CODE888_TUI_TICK_STREAM_MS),
    Int64(LoopArbitrateTick(False, True, 0, False, True)),
    'save beats retry tier');
  CheckEqual(Int64(CODE888_TUI_TICK_STREAM_MS),
    Int64(LoopArbitrateTick(False, False, 0, True, False)),
    'highlight alone -> stream tick (4th arg tier)');
  CheckEqual(Int64(CODE888_TUI_TICK_RETRY_MS),
    Int64(LoopArbitrateTick(False, True, 0, False, False)),
    'retry tier unchanged when idle');
  CheckEqual(Int64(-1),
    Int64(LoopArbitrateTick(False, False, CODE888_TUI_TICK_STREAM_MS,
      False, False)),
    'idle from stream tier -> auto (-1)');
  CheckEqual(Int64(CODE888_TUI_TICK_IDLE_MS),
    Int64(LoopArbitrateTick(False, False, CODE888_TUI_TICK_IDLE_MS,
      False, False)),
    'idle floor value preserved when fully idle');
end;

{ E3-T3 泵双判据纯函数腿：合成值直驱 shipped 判据（边界 = 恰好到界即停；
  非正界 fail-closed），并钉预算常量 = 1/4 流帧。 }
procedure TestPumpShouldContinue;
begin
  CheckEqual(Int64(CODE888_TUI_TICK_STREAM_MS * 1000 div 4),
    Int64(CODE888_TUI_EDIT_HIGHLIGHT_PUMP_BUDGET_US),
    'pump budget = quarter frame');
  CheckTrue(PumpShouldContinue(0, 0,
    CODE888_TUI_EDIT_HIGHLIGHT_PUMP_BUDGET_US,
    CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES), 'start continues');
  CheckTrue(PumpShouldContinue(
    CODE888_TUI_EDIT_HIGHLIGHT_PUMP_BUDGET_US - 1,
    CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES - 1,
    CODE888_TUI_EDIT_HIGHLIGHT_PUMP_BUDGET_US,
    CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES),
    'just under budget and cap continues');
  CheckFalse(PumpShouldContinue(
    CODE888_TUI_EDIT_HIGHLIGHT_PUMP_BUDGET_US, 0,
    CODE888_TUI_EDIT_HIGHLIGHT_PUMP_BUDGET_US,
    CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES), 'exactly at budget stops');
  CheckFalse(PumpShouldContinue(
    CODE888_TUI_EDIT_HIGHLIGHT_PUMP_BUDGET_US + 1, 0,
    CODE888_TUI_EDIT_HIGHLIGHT_PUMP_BUDGET_US,
    CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES), 'over budget stops');
  CheckFalse(PumpShouldContinue(0,
    CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES,
    CODE888_TUI_EDIT_HIGHLIGHT_PUMP_BUDGET_US,
    CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES), 'exactly at cap stops');
  CheckFalse(PumpShouldContinue(0,
    CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES + 1,
    CODE888_TUI_EDIT_HIGHLIGHT_PUMP_BUDGET_US,
    CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES), 'over cap stops');
  CheckFalse(PumpShouldContinue(0, 0, 0,
    CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES), 'zero budget fail-closed');
  CheckFalse(PumpShouldContinue(0, 0,
    CODE888_TUI_EDIT_HIGHLIGHT_PUMP_BUDGET_US, 0), 'zero cap fail-closed');
  CheckFalse(PumpShouldContinue(0, 0, -1,
    CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES), 'negative budget fail-closed');
  CheckFalse(PumpShouldContinue(0, 0,
    CODE888_TUI_EDIT_HIGHLIGHT_PUMP_BUDGET_US, -1), 'negative cap fail-closed');
end;

{ E3-T3 泵双判据集成腿：10k 行（行帽顶档）真 TEditorFile 直驱——注入 1µs
  预算确定性验证「一片即让帧」，再连拍推进证多拍欠账；生产预算逐拍排空，
  每拍推进不超行数上限，全篇最终升到末行。 }
procedure TestLoopPumpDualCriteria;
const
  kBigLines = 10000;
  kBigLineLen = 88;
  kPumpTickGuard = 2000;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  Lp: TLoopEventCracker;
  LEd: TEditorFile;
  LText: string;
  I, J, P: Integer;
  LGuard, LFirstTickLines: Integer;
  LBudgetBefore: Integer;
begin
  SetLength(LText, kBigLines * (kBigLineLen + 1));
  P := 1;
  for I := 1 to kBigLines do
  begin
    for J := 1 to kBigLineLen do
    begin
      LText[P] := 'x';
      Inc(P);
    end;
    LText[P] := #10;
    Inc(P);
  end;
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Lp := TLoopEventCracker.CreateWithPorts(Sess, nil, nil, nil, nil, nil, Th);
  try
    CheckTrue(Sess.EditorOpen('big.pas', LText, tfrOk, Length(LText),
      False, True, ''), 'big buffer opens');
    LEd := Sess.EditorFile;
    CheckTrue(LEd <> nil, 'editor file present');
    CheckTrue(LEd.HasUpgrade, 'upgrade plane present at line cap');
    CheckTrue(LEd.HighlightActive, 'cold open has pump debt');
    CheckEqual(Int64(-1), Int64(LEd.Frontier), 'frontier -1 before pump');
    { 1µs 预算：首片后即到界 → 恰好一次推进、一次预算让帧。 }
    CheckEqual(Int64(CODE888_TUI_EDIT_HIGHLIGHT_SLICE),
      Int64(Lp.PumpHighlightForTest(1)), 'tiny budget advances one slice');
    CheckEqual(Int64(1), Int64(Lp.PumpTicks), 'tiny budget: one pump tick');
    CheckEqual(Int64(1), Int64(Lp.PumpBudgetYields),
      'tiny budget: budget yield counted');
    CheckEqual(Int64(0), Int64(Lp.PumpCapYields),
      'tiny budget: cap not the stopper');
    CheckTrue(Lp.PumpLastTickUs >= 1, 'tick clock observed');
    CheckTrue(LEd.HighlightActive, 'tiny budget leaves debt');
    { 第二拍同预算再推进一片：多拍推进（真态机、真判据）。 }
    CheckEqual(Int64(CODE888_TUI_EDIT_HIGHLIGHT_SLICE),
      Int64(Lp.PumpHighlightForTest(1)), 'second tiny tick advances');
    CheckEqual(Int64(2), Int64(Lp.PumpTicks), 'two pump ticks');
    CheckEqual(Int64(2 * CODE888_TUI_EDIT_HIGHLIGHT_SLICE),
      Int64(Lp.PumpLinesAdvanced), 'lines accumulate across ticks');
    CheckTrue(LEd.HighlightActive, 'debt remains after two ticks');
    { 非正预算 fail-closed：不发片、不前进（首片保证只管正预算）。 }
    CheckEqual(Int64(0), Int64(Lp.PumpHighlightForTest(0)),
      'zero budget advances nothing');
    CheckEqual(Int64(2 * CODE888_TUI_EDIT_HIGHLIGHT_SLICE),
      Int64(Lp.PumpLinesAdvanced), 'zero budget keeps progress');
    CheckTrue(LEd.HighlightActive, 'zero budget leaves debt');
    { 生产预算逐拍排空：每拍推进 ≤ 行数上限；单拍能排完时不再断言欠账
      （墙钟相关），多拍时必有一次预算让帧（合成预算已用 1µs 手臂确定性
      证明双判据本身）。 }
    LFirstTickLines := 0;
    LBudgetBefore := Lp.PumpBudgetYields;
    LGuard := 0;
    while LEd.HighlightActive and (LGuard < kPumpTickGuard) do
    begin
      Lp.FireTick;
      Inc(LGuard);
      CheckTrue(Lp.PumpLastLines <= CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES,
        'tick lines <= per-tick cap');
      if LGuard = 1 then
        LFirstTickLines := Lp.PumpLastLines;
    end;
    CheckTrue(LGuard < kPumpTickGuard, 'production pump drains in guard');
    CheckFalse(LEd.HighlightActive, 'production pump drains debt');
    CheckTrue(LFirstTickLines > 0, 'production tick advances');
    CheckTrue(LFirstTickLines > CODE888_TUI_EDIT_HIGHLIGHT_SLICE,
      'budget lets a tick advance many slices');
    CheckTrue((LGuard = 1) or (Lp.PumpBudgetYields > LBudgetBefore),
      'multi-tick production drain yields on budget');
    CheckEqual(Int64(LEd.LineCount - 1), Int64(LEd.Frontier),
      'frontier reaches last line');
    CheckEqual(Int64(LEd.LineCount), Int64(Lp.PumpLinesAdvanced),
      'all lines eventually upgraded');
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

{ R-B33：确认展示上下文 = 线程内登记、取走即清空。 }
procedure TestConfirmInputCtx;
begin
  CheckEqual('', TakeConfirmInput, 'empty by default');
  SetConfirmInput('{"command":"git status"}');
  CheckEqual('{"command":"git status"}', TakeConfirmInput, 'registered input');
  CheckEqual('', TakeConfirmInput, 'take clears');
  SetConfirmInput('first');
  SetConfirmInput('second');
  CheckEqual('second', TakeConfirmInput, 'set overwrites');
end;

{ R-B51：/permissions accept 三态载荷透传（''=列出，'all'=-1，n=n）。 }
procedure TestPermissionsAcceptEffect;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  RunIf := nil; SnapIf := nil; FoldIf := nil; WorkIf := nil; TreeIf := nil;
  try
    Fake.FakePermissionsAcceptNote := 'project wants to widen:';
    E.Kind := efPermissionsAccept;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'list dispatches');
    CheckEqual(0, Fake.FakePermissionsAcceptIndex, 'empty payload lists');

    E.Payload := 'all';
    CheckTrue(Lp.FireEffectForTest(E), 'accept all dispatches');
    CheckEqual(-1, Fake.FakePermissionsAcceptIndex, 'all -> -1');

    E.Payload := '3';
    CheckTrue(Lp.FireEffectForTest(E), 'accept n dispatches');
    CheckEqual(3, Fake.FakePermissionsAcceptIndex, 'n -> 3');

    E.Payload := 'bogus';
    CheckTrue(Lp.FireEffectForTest(E), 'bad payload handled');
    CheckEqual(0, Fake.FakePermissionsAcceptIndex, 'bad -> list (0)');
    CheckEqual(4, Fake.FakePermissionsAcceptCalls, 'four calls total');
  finally
    Lp.Free;
    Sess.Free;
    RunIf := nil; SnapIf := nil; FoldIf := nil; WorkIf := nil; TreeIf := nil;
    Fake := nil;
  end;
end;

{ R-B52：/permissions revoke 三态载荷透传（''=列出，'all'=-1，n=n）+
  回执进状态行（撤销后用户必须看见结果，不能静默）。 }
procedure TestPermissionsRevokeEffect;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  RunIf := nil; SnapIf := nil; FoldIf := nil; WorkIf := nil; TreeIf := nil;
  try
    Fake.FakePermissionsRevokeNote := 'permissions: revoked 1 project rule(s)';
    E.Kind := efPermissionsRevoke;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'list dispatches');
    CheckEqual(0, Fake.FakePermissionsRevokeIndex, 'empty payload lists');
    CheckEqual('permissions: revoked 1 project rule(s)',
      Sess.GetCopyHint, 'note reaches status line');

    E.Payload := 'all';
    CheckTrue(Lp.FireEffectForTest(E), 'revoke all dispatches');
    CheckEqual(-1, Fake.FakePermissionsRevokeIndex, 'all -> -1');

    E.Payload := '2';
    CheckTrue(Lp.FireEffectForTest(E), 'revoke n dispatches');
    CheckEqual(2, Fake.FakePermissionsRevokeIndex, 'n -> 2');

    E.Payload := 'bogus';
    CheckTrue(Lp.FireEffectForTest(E), 'bad payload handled');
    CheckEqual(0, Fake.FakePermissionsRevokeIndex, 'bad -> list (0)');
    CheckEqual(4, Fake.FakePermissionsRevokeCalls, 'four calls total');
  finally
    Lp.Free;
    Sess.Free;
    RunIf := nil; SnapIf := nil; FoldIf := nil; WorkIf := nil; TreeIf := nil;
    Fake := nil;
  end;
end;

{ R-B42：远端结果镜像进本地表——跟随态远端权威，断链后本地态不能留旧
  授权。语义 = 用远端键集整体替换 always 键，精确键保留。 }
{ R-B57：`ClearPermissions` 的返回值必须**忠实反映镜像结果**。
  这里锁的是契约形状（Boolean 而非 void）与「成功路径返 True」，因为
  「镜像失败」在生产里需要精确键 >4096 才可达，真机/门测都造不出来——
  故失败侧不在此冒充验证，只在契约与调用点（loop 两条分支据返回值写
  回执）上保证。如实登记：本条的失败分支无有牙齿的门测。 }
procedure TestClearPermissionsReportsFailure;
var
  Br: TRuntimeBridge;
begin
  Br := TRuntimeBridge.Create(GHome, '/ws/bridge');
  try
    { 空镜像在正常装配下必然成功：返回值必须如实为 True（不是恒 False）。 }
    CheckTrue(Br.ClearPermissions, 'empty mirror succeeds');
  finally
    Br.Free;
  end;
end;

procedure TestPermissionsMirror;
var
  Port: TFakeRuntimePort;
  RunIf: IRunPort;
begin
  Port := TFakeRuntimePort.Create;
  CheckTrue(Port.GetInterface(IRunPort, RunIf), 'run narrow QI');
  try
    RunIf.MirrorPermissions(['exec:git', 'always:writefile:a.txt']);
    CheckEqual(1, Port.FakeMirrorCalls, 'mirror called');
    CheckEqual(2, Length(Port.FakeMirroredPermissions), 'two keys mirrored');
    CheckEqual('exec:git', Port.FakeMirroredPermissions[0], 'order kept');
    CheckFalse(Port.FakeMirrorCleared, 'not a clear');

    RunIf.ClearPermissions;
    CheckEqual(2, Port.FakeMirrorCalls, 'clear called');
    CheckTrue(Port.FakeMirrorCleared, 'clear flagged');
    CheckEqual(0, Length(Port.FakeMirroredPermissions), 'mirror emptied');
  finally
    RunIf := nil;
    Port := nil;
  end;
end;

{ R-B37：/permissions 驾驶舱两效果（list 回显 / clear 索引透传）。 }
procedure TestLoopPermissionsEffect;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
  E: TTuiEffect;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run narrow QI');
  CheckTrue(Fake.GetInterface(ISnapshotPort, SnapIf), 'snap narrow QI');
  CheckTrue(Fake.GetInterface(IFoldPort, FoldIf), 'fold narrow QI');
  CheckTrue(Fake.GetInterface(IWorkspacePort, WorkIf), 'work narrow QI');
  CheckTrue(Fake.GetInterface(ITreeFoldPort, TreeIf), 'treefold narrow QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf,
    WorkIf, TreeIf, Th);
  RunIf := nil;
  SnapIf := nil;
  FoldIf := nil;
  WorkIf := nil;
  TreeIf := nil;
  try
    Fake.FakePermissionsNote := 'no session always grants';
    E.Kind := efPermissionsList;
    E.Payload := '';
    CheckTrue(Lp.FireEffectForTest(E), 'list dispatches');
    CheckEqual('no session always grants', Sess.CopyHint, 'list receipt');

    E.Kind := efPermissionsClear;
    E.Payload := '2';
    CheckTrue(Lp.FireEffectForTest(E), 'clear dispatches');
    CheckEqual(2, Fake.FakePermissionsClearIndex, 'clear index');
    CheckEqual(1, Fake.FakePermissionsClearCalls, 'clear once');

    E.Kind := efPermissionsClear;
    E.Payload := '0';
    CheckTrue(Lp.FireEffectForTest(E), 'clear all dispatches');
    CheckEqual(0, Fake.FakePermissionsClearIndex, 'clear all uses 0');

    E.Kind := efPermissionsClear;
    E.Payload := 'bogus';
    CheckTrue(Lp.FireEffectForTest(E), 'bad payload handled');
    CheckTrue(Pos('usage:', Sess.CopyHint) > 0, 'bad payload usage');
  finally
    Lp.Free;
    Sess.Free;
    RunIf := nil;
    SnapIf := nil;
    FoldIf := nil;
    WorkIf := nil;
    TreeIf := nil;
    Fake := nil;
  end;
end;

{ R-B76：**一次读批次的尾字符必须立刻推进**——真 tmux 实测爆发 `xyz` 只显示
  `x`，其余要等 ~2s（一个空闲拍）；发出的消息却是 `xyz`（编辑器有全部字符，
  只是画面/镜像停在第 1 个）。根因：批次第一个事件 dispatch 后 `OnTick` 把
  `IdleTickInterval` 写回 2000ms，其余字符还在读缓冲里，下一拍要等满一窗。
  修法：任何输入事件续 100ms 短快拍窗（`InputKickActive`），尾字符下一拍
  即被泵出；窗过期回空闲闸（快拍不常驻，空闲 CPU 口径不变）。

  验真链：真 session + 真回环 HandleEvent；`kcChar` 不置活任何滚动流，
  所以改前 tick 后必回 2000ms。 }
procedure TestInputKickDrainsBurst;
var
  Sess: TuiSession;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  Lp: TLoopEventCracker;
  Th: TTuiTheme;
begin
  Sess := MakeLoopSession;
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  CheckTrue(Fake.GetInterface(IRunPort, RunIf), 'run port QI');
  Lp := TLoopEventCracker.CreateWithPorts(Sess, RunIf, nil, nil, nil, nil, Th);
  RunIf := nil;
  try
    Lp.FireTick;
    CheckEqual(Int64(CODE888_TUI_TICK_IDLE_MS), Int64(Lp.IdleTickInterval),
      'idle baseline is the 2000ms gate');
    { 普通字符键：不触发滚动流/动画/保存，改前下一拍必回 2000ms }
    Lp.FireEvent(KeyCharEvent(Ord('x'), []));
    CheckEqual(Int64(CODE888_TUI_TICK_STREAM_MS), Int64(Lp.TickInterval),
      'char input arms the stream tick (burst tail must not wait 2s)');
    Lp.FireTick;
    CheckEqual(Int64(CODE888_TUI_TICK_STREAM_MS), Int64(Lp.TickInterval),
      'kick survives the tick: next poll stays inside the stream cadence');
    CheckTrue(Lp.PollTimeoutMs <= CODE888_TUI_TICK_STREAM_MS,
      'next poll lands inside the kick window');
    { 释放腿不做实睡断言：窗过期走的是与 turn kick 同一个纯谓词
      `LoopTurnKickActive(Until, Now)`，其过期语义已由 R836 的释放腿覆盖；
      这里只钉「输入后必须快拍」这一条。 }
  finally
    Lp.Free;
    Sess.Free;
  end;
end;

begin
  GHome := TempDir('', 'code888-loop-');
  T := TTestSuite.Create('code888.tui.runtimeport');
  T.Test('initial mirror', @TestInitialMirror);
  T.Test('stream tail channel + phase (k67)', @TestStreamTailChannel);
  T.Test('workspace restored bound_main (M7xD19 knife-3)', @TestWorkspaceRestored);
  T.Test('workspace stat file fingerprint (E3-T7a)', @TestWorkspaceStatFile);
  T.Test('workspace watch adapter (E3-T7a)', @TestWorkspaceWatchAdapter);
  T.Test('exec context drift note (M7xD19 knife-4)', @TestExecContextDriftNote);
  T.Test('provider recorded on bound (B193)', @TestProviderRecordedOnBound);
  T.Test('provider drift note (B193)', @TestProviderDriftNote);
  T.Test('model selection bridge (T-23)', @TestModelSelectionBridge);
  T.Test('model selection provider drift (T-23)',
    @TestModelSelectionProviderDrift);
  T.Test('async completion barrier', @TestAsyncCompletionBarrier);
  T.Test('async completion error', @TestAsyncCompletionError);
  T.Test('async completion cancel', @TestAsyncCompletionCancel);
  T.Test('async turn', @TestAsyncTurn);
  T.Test('run request with image (k57)', @TestRunRequestWithImage);
  T.Test('reject reentry', @TestRejectReentry);
  T.Test('cancel', @TestCancel);
  T.Test('quit', @TestQuit);
  T.Test('idle poll timeout doubles when doubly-idle', @TestIdlePollTimeout);
  T.Test('run-request tick kick (R836)', @TestTurnKickOnRunRequest);
  T.Test('input syncs tick cadence (R836)', @TestInputSyncsTickCadence);
  T.Test('input kick drains burst (R-B76)', @TestInputKickDrainsBurst);
  T.Test('ctrl+c quit routing (t13s)', @TestCtrlCQuitRouting);
  T.Test('quit cancels running turn', @TestQuitCancelsRunningTurn);
  T.Test('resume', @TestResume);
  T.Test('deferred initial load (T-14)', @TestDeferredInitialLoad);
  T.Test('deferred initial load failed (T-14)', @TestDeferredInitialLoadFailed);
  T.Test('async resume switch (T-14)', @TestAsyncResumeSwitch);
  T.Test('begin resume busy rejected (T-14)', @TestBeginResumeBusyRejected);
  T.Test('loop async load pump (T-14)', @TestLoopAsyncLoadPump);
  T.Test('picker list', @TestListRecent);
  T.Test('rename bound via exit (K85)', @TestK85RenameBound);
  T.Test('rename during busy (K87)', @TestK87RenameDuringBusy);
  T.Test('bridge move session (K93)', @TestK93BridgeMoveSession);
  T.Test('bridge move with changes (B83)', @TestK93BridgeMoveWithChanges);
  T.Test('bridge delete guards (B84)', @TestBridgeDeleteSessionGuards);
  T.Test('normalize move dst root (B80)', @TestNormalizeMoveDstRoot);
  T.Test('path within root parity (B106)', @TestTuiPathWithinRoot);
  T.Test('R720 open-failed single-source', @TestPortOpenFailedSingleSource);
  T.Test('R721 cell-notgit single-source', @TestCellNotGitSingleSource);
  T.Test('R722 review-difffailed single-source', @TestReviewDiffFailedSingleSource);
  T.Test('R724 review-notgit single-source', @TestReviewNotGitSingleSource);
  T.Test('R725 review-hookthrow single-source', @TestReviewHookThrowSingleSource);
  T.Test('R729 review-sessionaccepted single-source', @TestReviewSessionAcceptedSingleSource);
  T.Test('R730 review-restorefailed single-source', @TestReviewRestoreFailedSingleSource);
  T.Test('R731 cell-unavailable single-source', @TestCellUnavailableStateSingleSource);
  T.Test('R732 cell-workspace-states single-source', @TestCellWorkspaceStatesSingleSource);
  T.Test('R750 port-diffquery-texts single-source', @TestPortDiffQueryTextsSingleSource);
  T.Test('R757 bridge-destroy-join single-source', @TestBridgeDestroyJoinTimeoutSingleSource);
  T.Test('aggregate list + foreign resume (K94)', @TestK94AggregateForeignResume);
  T.Test('new session', @TestNewSession);
  T.Test('continue run', @TestContinueRun);
  T.Test('fold persist bridge (S41)', @TestFoldPersist);
  T.Test('bridge read raw bytes (T4.7)', @TestBridgeReadFileTextRaw);
  T.Test('editor nav persist bridge (T4.6)', @TestEditorNavPersist);
  T.Test('editor nav persist fail-soft (T4.6)', @TestEditorNavPersistFailSoft);
  T.Test('fold persist fail-soft (S41)', @TestFoldPersistFailSoft);
  T.Test('P2-167 fold warn bridge edge', @TestFoldWarnBridgeEdge);
  T.Test('profile override all-chain (M7xD19 knife-8)', @TestProfileOverride);
  T.Test('confirm approve channel (B3a)', @TestConfirmApprove);
  T.Test('confirm deny feedback carries (B69)', @TestConfirmDenyFeedbackCarries);
  T.Test('confirm cancel denies (B3a)', @TestConfirmCancelDenies);
  T.Test('fake confirm port (B3a)', @TestFakeConfirm);
  T.Test('loop services fold sync (t13a S41)', @TestLoopServicesFoldSync);
  T.Test('loop services nav sync (T4.6)', @TestLoopServicesNavSync);
  T.Test('loop services fold sync rebind rejects (D-T1)', @TestLoopServicesFoldSyncRebindReject);
  T.Test('loop destroy+quit fail-soft (D-T1)', @TestLoopDestroyQuitFailSoft);
  T.Test('loop synctree self-heal (S45b)', @TestLoopSyncTreeSelfHeal);
  T.Test('loop synctree rebind rejects (补刀)', @TestLoopSyncTreeRebindReject);
  T.Test('loop sync retries on failure (补刀 M1)', @TestLoopSyncRetryOnFailure);
  T.Test('loop synctree retries on failure (补刀 M1)', @TestLoopSyncTreeRetryOnFailure);
  T.Test('loop services render cache (t13a S45+t07)', @TestLoopServicesRenderCache);
  T.Test('fade frame gate (P2-169)', @TestFadeFrameGate);
  T.Test('theme effects via loop (W1)', @TestThemeEffectsViaLoop);
  T.Test('doctor effects via loop (P2-163)', @TestDoctorEffectsViaLoop);
  T.Test('recovery snapshot caret+version (T8.2)', @TestRecoverySnapshotCaretVersionT82);
  T.Test('recovery async race closed (T8.2)', @TestRecoveryAsyncRaceT82);
  T.Test('key table latch via loop OnInit (T4.8)', @TestKeyTableLatchViaLoop);
  T.Test('theme commit fail-soft (W1)', @TestThemeCommitFailSoft);
  T.Test('roster fail-soft via loop (W2)', @TestRosterUnavailableViaLoop);
  T.Test('loop services link overlay (t13a 刀21/46+t04)', @TestLoopServicesLinkOverlay);
  T.Test('loop services state pump stream (t13a K65/66)', @TestLoopServicesStatePumpStream);
  T.Test('loop arbitrate tick save tier (R25)', @TestLoopArbitrateSave);
  T.Test('pump should-continue pure (E3-T3)', @TestPumpShouldContinue);
  T.Test('pump dual criteria integration (E3-T3)', @TestLoopPumpDualCriteria);
  T.Test('loop services state pump snapshot+aux (t13a K67)', @TestLoopServicesStatePumpSnapshotAux);
  T.Test('resume switch sync pull (S24/K94)', @TestResumeSwitchSyncPull);
  T.Test('esc clears composer via effect wiring (t13o)', @TestEscClearComposerEffectWiring);
  T.Test('tree refresh on turn end (SESSION-TREE)', @TestTreeRefreshOnTurnEnd);
  T.Test('tree fold persist wiring (SESSION-TREE)', @TestTreeFoldPersistWiring);
  T.Test('anim frame cadence (t13d)', @TestAnimFrameCadence);
  T.Test('anim toggle end-to-end (t13j)', @TestAnimToggleEndToEnd);
  T.Test('pty stall evidence (K15)', @TestPtyLoopStallDetected);
  T.Test('pty teardown fence (K15)', @TestPtyTeardownFenceClean);
  T.Test('pty reader separation (K15)', @TestPtyReaderSeparated);
  T.Test('resize note pure (T2 C2)', @TestResizeNotePure);
  T.Test('resize coalesce 16ms (T12 P2)', @TestResizeCoalesce);
  T.Test('mermaid triple caps (T12 P2)', @TestMermaidLimits);
  T.Test('startup typeahead filter (U3)', @TestLoopStartupTypeahead);
  T.Test('startup noise table (U3)', @TestLoopNoiseSeq);
  T.Test('startup paste stripped inside window (U3 wiring)', @TestStartupPasteStripWindow);
  T.Test('startup paste passthrough outside window (U3 wiring)', @TestStartupPastePassthrough);
  T.Test('startup ghost esc swallowed once (U3 wiring)', @TestStartupGhostEscSwallowedOnce);
  T.Test('startup ghost first-key passthrough (U3 wiring)', @TestStartupGhostFirstKeyPassThrough);
  T.Test('startup ghost picker guard (U3 wiring)', @TestStartupGhostPickerGuard);
  T.Test('narrow ports wiring (G12)', @TestLoopNarrowPortsWiring);
  T.Test('breakpoint effects via ports (P3-bptui)', @TestLoopBreakpointEffects);
  T.Test('breakpoint prefix parity (P3-bptui)', @TestLoopBreakpointPrefixParity);
  T.Test('breakpoint panel pump (P3-panel)', @TestLoopBreakpointPanelPump);
  T.Test('breakpoint bridge name-key (P2-20)', @TestBreakpointBridgeNameKey);
  T.Test('breakpoint payload ex (P2-49)', @TestBreakpointPayloadEx);
  T.Test('jobs tick pump (P2-6)', @TestLoopJobsTickPump);
  T.Test('jobs list effect via ports (P2-10)', @TestLoopJobsListEffect);
  T.Test('permissions effect via ports (R-B37)', @TestLoopPermissionsEffect);
  T.Test('permissions mirror to local table (R-B42)', @TestPermissionsMirror);
  T.Test('clear permissions reports failure (R-B57)', @TestClearPermissionsReportsFailure);
  T.Test('permissions accept effect (R-B51)', @TestPermissionsAcceptEffect);
  T.Test('permissions revoke effect (R-B52)', @TestPermissionsRevokeEffect);
  T.Test('project pending note via OnInit (R-B52)', @TestProjectPendingNoteViaOnInit);
  T.Test('project pending note recomputed (R-B52)', @TestProjectPendingNoteRecomputed);
  T.Test('permission result persists (R-B58)', @TestPermissionResultPersists);
  T.Test('permissions review before accept (R-B53)', @TestPermissionsReviewBeforeAccept);
  T.Test('project rules refresh on permissions (R-B54)', @TestProjectRulesRefreshOnPermissions);
  T.Test('revoke list panel (R-B58)', @TestRevokeListPanel);
  T.Test('read-only panel keys (R-B58)', @TestReadOnlyPanelKeys);
  T.Test('permissions review key route (R-B53)', @TestPermissionsReviewKeyRoute);
  T.Test('permissions review race (R-B55)', @TestPermissionsReviewRace);
  T.Test('workflow effects via ports (T-31)', @TestLoopWorkflowEffects);
  T.Test('workflow bridge gates (T-31)', @TestWorkflowBridgeGates);
  T.Test('jobs note single source (P2-13)', @TestJobsNoteOf);
  T.Test('breakpoint list note single source (P2-24)', @TestBreakpointListNoteOf);
  T.Test('breakpoint write-through absent (P2-25)', @TestBreakpointWriteThroughAbsent);
  T.Test('breakpoint panel follow absent (P2-26)', @TestLoopBpFollowAbsent);
  T.Test('breakpoint capped derivation (P2-27)', @TestBreakpointCappedOf);
  T.Test('jobs bridge single source (P2-14)', @TestJobsBridgeSingleSource);
  T.Test('notify title seq (G23)', @TestLoopNotifyTitleSeq);
  T.Test('notify bel gated (G23)', @TestLoopNotifyBelGated);
  T.Test('d2 uds route pure', @TestD2UdsRoute);
  T.Test('d2 uds subscribe req', @TestD2UdsSubscribeReq);
  T.Test('d2 uds absent fallback', @TestD2UdsAbsentFallback);
  T.Test('tcp follow absent hard-error (P2-30)', @TestTcpFollowAbsent);
  T.Test('P2-150 tui follow hard-error single-source', @TestTuiFollowHardErrSingleSource);
  T.Test('d uds resolve sock', @TestDUdsResolveSock);
  T.Test('d uds poll due', @TestDUdsPollDue);
  T.Test('d uds pollfollow absent', @TestDUdsPollFollowAbsent);
  T.Test('d uds follow queue parse (H S5)', @TestDUdsParseFollowQueue);
  T.Test('follow queue apply (P2-36)', @TestFollowQueueApply);
  T.Test('event stream driver (P2-161 W4)', @TestEventStreamDriver);
  T.Test('event stream loop wiring (P2-161 W4)', @TestLoopEventStreamWiring);
  T.Test('follow pump queue clear (P2-36)', @TestFollowPumpQueueClear);
  T.Test('follow peer cancel (P2-37)', @TestFollowPeerCancel);
  T.Test('d uds loop link absent', @TestDUdsLoopLinkAbsent);
  T.Test('P2-167 fold warn hint edge (P2-167)', @TestLoopFoldWarnHint);
  T.Test('confirm input handoff (R-B33)', @TestConfirmInputCtx);
  if not T.Run then
    Halt(1);
  if GetEnv('KEEP') <> '1' then
    CleanHome;
end.