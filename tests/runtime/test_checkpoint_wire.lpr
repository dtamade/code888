program test_checkpoint_wire;

{**
 * Wave 3 刀 10 每 prompt 检查点接线门测（runtime 模块）。
 * 默认关（零行为变化）+ 开后每 turn 落点 + nil 宿主轨迹模式 +
 * 联合回滚（manager + fake 宿主）。
 * 对照 grok checkpoint（借联合语义）。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.git,
  nextpas.core.git.factory,
  nextpas.core.git.libgit2,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.sync,
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.thread,
  nextpas.core.thread.intf,
  nextpas.core.time,
  code888.protocol,
  code888.config,
  code888.session,
  code888.session.checkpoint,
  code888.provider,
  code888.provider.fake,
  code888.runtime,
  code888.runtime.hosts,
  code888.tools,
  code888.workspace.permission;

var
  T: TTestSuite;

{ T-5：临时目录登记（同 T-1..T-4 单源纪律）。本套件用 core TempDir 建目录
  （自带唯一名与 O_EXCL 原子创建），但只建不删——实测单跑残留 8 条。
  只清本进程登记过的路径。 }
var
  GTestTempPaths: array of string;

function TrackTempPath(const APath: string): string;
begin
  SetLength(GTestTempPaths, Length(GTestTempPaths) + 1);
  GTestTempPaths[High(GTestTempPaths)] := APath;
  Result := APath;
end;

procedure CleanupTempPaths;
var
  I: Integer;
begin
  for I := 0 to High(GTestTempPaths) do
  begin
    try
      RemoveAll(GTestTempPaths[I]);
    except
    end;
  end;
  SetLength(GTestTempPaths, 0);
end;

type
  TWFakeHost = class(TInterfacedObject, ICheckpointHost)
  public
    Root: string;
    DirtyAbs: TStringArray;
    RestoreCalls: Integer;
    function WorkRoot: string;
    function ResolvePath(const ARel: string): string;
    function ToRel(const AAbsPath: string; out ARel: string): Boolean;
    function ListDirtyFiles(out AAbsPaths: TStringArray): Boolean;
    function GetHeadOid(out AOid: string): Boolean;
    function GetIndexDigest(out ADigest: string): Boolean;
    function GetWorkdirPatch(out APatch: string): Boolean;
    function IsTracked(const AAbsPath: string): Boolean;
    function RestoreTracked(const AHeadOid: string;
      out AErr: string): Boolean;
  end;

function TWFakeHost.WorkRoot: string;
begin
  Result := Root;
end;

function TWFakeHost.ResolvePath(const ARel: string): string;
begin
  Result := PathJoin2(Root, ARel);
end;

function TWFakeHost.ToRel(const AAbsPath: string; out ARel: string): Boolean;
var
  Prefix: string;
begin
  Result := False;
  ARel := '';
  Prefix := Root + '/';
  if Copy(AAbsPath, 1, Length(Prefix)) <> Prefix then
    Exit;
  ARel := Copy(AAbsPath, Length(Prefix) + 1, MaxInt);
  Result := ARel <> '';
end;

function TWFakeHost.ListDirtyFiles(out AAbsPaths: TStringArray): Boolean;
begin
  AAbsPaths := Copy(DirtyAbs, 0, Length(DirtyAbs));
  Result := True;
end;

function TWFakeHost.GetHeadOid(out AOid: string): Boolean;
begin
  AOid := 'wh';
  Result := True;
end;

function TWFakeHost.GetIndexDigest(out ADigest: string): Boolean;
begin
  ADigest := '';
  Result := True;
end;

function TWFakeHost.GetWorkdirPatch(out APatch: string): Boolean;
begin
  APatch := '';
  Result := True;
end;

function TWFakeHost.IsTracked(const AAbsPath: string): Boolean;
begin
  Result := True;
end;

function TWFakeHost.RestoreTracked(const AHeadOid: string;
  out AErr: string): Boolean;
begin
  Inc(RestoreCalls);
  AErr := '';
  Result := True;
end;

procedure SetupWireTurn(Rt: TRuntime);
var
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
  Prov: TLLMProvider;
begin
  ClearTools;
  CheckTrue(RegisterPhase3Tools, 'register phase3');
  Rt.SetTools(ListToolSpecs);
  PermCtx := DefaultPermissionContext;
  PermCtx.LogicalRoot := '/tmp';
  PermCtx.Trusted := True;
  Rt.Assembly.SetPermissionContext(PermCtx);
  ToolCtx := Default(TToolContext);
  ToolCtx.LogicalRoot := '/tmp';
  Rt.Assembly.SetToolContext(ToolCtx);
  Prov := TFakeProvider.Create('wire-ok');
  Rt.SetProvider(Prov);
end;

function WireHome(const ATag: string): string;
begin
  Result := TrackTempPath(TempDir('', 'code888-ckwire-' + ATag + '-'));
end;

function WireCkDir(S: TSession): string;
begin
  Result := PathJoin2(S.PersistDir, 'checkpoints');
end;

procedure TestWireDefaultOff;
var
  Home: string;
  S: TSession;
  Rt: TRuntime;
begin
  Home := WireHome('off');
  S := CreatePersistedSession(Home, PathJoin2(Home, 'ckwroot'), 'ckpt-w-off');
  Rt := TRuntime.Create;
  try
    SetupWireTurn(Rt);
    Rt.BindSession(S, False);
    Rt.RunTurnText('hi');
    CheckFalse(DirectoryExists(WireCkDir(S)), 'no checkpoints dir');
  finally
    Rt.Free;
    S.Free;
    ClearTools;
  end;
end;

{ T-32：配置键 `session.checkpoint_per_prompt` 经 ApplyConfig 消费
  （默认 off 的零行为由 default-off 腿保；本腿钉「配置开 → 每 turn 落点」）。 }
procedure TestWireConfigKey;
var
  Home, CfgPath: string;
  S: TSession;
  Rt: TRuntime;
  Cfg: TConfig;
  Mgr: TCheckpointManager;
begin
  Home := WireHome('cfg');
  S := CreatePersistedSession(Home, PathJoin2(Home, 'ckwroot'), 'ckpt-w-cfg');
  CfgPath := PathJoin2(Home, 'wire.toml');
  WriteFileText(CfgPath, '[session]' + #10 +
    'checkpoint_per_prompt = true' + #10, PermDefault);
  Rt := TRuntime.Create;
  Cfg := TConfig.Create(CfgPath);
  try
    SetupWireTurn(Rt);
    Rt.BindSession(S, False);
    Rt.Assembly.ApplyConfig(Cfg);
    Rt.RunTurnText('hi');
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckTrue(Mgr.CheckpointCount >= 1, 'config key consumed');
    finally
      Mgr.Free;
    end;
  finally
    Cfg.Free;
    Rt.Free;
    S.Free;
    ClearTools;
  end;
end;

procedure TestWirePerPrompt;var
  Home: string;
  S: TSession;
  Rt: TRuntime;
  Mgr: TCheckpointManager;
begin
  Home := WireHome('on');
  S := CreatePersistedSession(Home, PathJoin2(Home, 'ckwroot'), 'ckpt-w-on');
  Rt := TRuntime.Create;
  try
    SetupWireTurn(Rt);
    Rt.BindSession(S, False);
    Rt.Assembly.SetCheckpointPerPrompt(True);
    Rt.RunTurnText('hi1');
    Rt.RunTurnText('hi2');
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckTrue(Mgr.CheckpointCount >= 2, 'one per turn');
    finally
      Mgr.Free;
    end;
  finally
    Rt.Free;
    S.Free;
    ClearTools;
  end;
end;

procedure TestWireNilHostTrail;
var
  Home: string;
  S: TSession;
  Rt: TRuntime;
  Mgr: TCheckpointManager;
  L: TCheckpointArray;
  Err: string;
begin
  Home := WireHome('nil');
  S := CreatePersistedSession(Home, PathJoin2(Home, 'ckwroot'), 'ckpt-w-nil');
  Rt := TRuntime.Create;
  try
    SetupWireTurn(Rt);
    Rt.BindSession(S, False);
    Rt.Assembly.SetCheckpointPerPrompt(True);
    Rt.RunTurnText('hi');
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckTrue(Mgr.ListCheckpoints(L, Err), 'list: ' + Err);
      CheckEqual(Int64(1), Int64(Length(L)), 'one point');
      CheckEqual(Int64(0), Int64(Length(L[0].Files)), 'trail only');
    finally
      Mgr.Free;
    end;
  finally
    Rt.Free;
    S.Free;
    ClearTools;
  end;
end;

procedure TestWireJointRollback;
var
  Home, Root, F: string;
  S: TSession;
  Rt: TRuntime;
  Host: TWFakeHost;
  Mgr: TCheckpointManager;
  Cp0: TCheckpoint;
  Err: string;
begin
  Home := WireHome('joint');
  Root := TrackTempPath(TempDir('', 'code888-ckwroot-'));
  MkdirAll(Root);
  F := PathJoin2(Root, 'w.txt');
  WriteFileText(F, 'v1');
  S := CreatePersistedSession(Home, Root, 'ckpt-w-joint');
  Rt := TRuntime.Create;
  Host := TWFakeHost.Create;
  try
    SetupWireTurn(Rt);
    Rt.BindSession(S, False);
    Host.Root := Root;
    SetLength(Host.DirtyAbs, 1);
    Host.DirtyAbs[0] := F;
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, Host);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 'manual-v1', Cp0, Err),
        'manual: ' + Err);
      Rt.Assembly.SetCheckpointHost(Host);
      Rt.Assembly.SetCheckpointPerPrompt(True);
      Rt.RunTurnText('hi1');
      WriteFileText(F, 'v2');
      Rt.RunTurnText('hi2');
      CheckTrue(Mgr.CheckpointCount >= 3, 'manual + per-prompt');
      CheckTrue(Mgr.RollbackTo(S, Cp0.Id, Err), 'rollback: ' + Err);
      CheckEqual(Int64(0), Int64(S.MessageCount), 'turns dropped');
      CheckEqual('v1', ReadFileText(F), 'fs joint');
      CheckTrue(Host.RestoreCalls >= 1, 'git joint attempted');
    finally
      Mgr.Free;
    end;
  finally
    { Host 由接口引用拥有，不显式 Free }
    Rt.Free;
    S.Free;
    ClearTools;
  end;
end;

{ ── 真仓 host（core.git 实仓；无 stage 面故以 untracked 覆盖） ── }

procedure TestWireRealHostUntracked;
var
  Dir, F: string;
  Mgr: IGitManager;
  Host: ICheckpointHost;
  AbsPaths: TStringArray;
  Oid, Digest, Patch, Rel, Err: string;
  I: Integer;
  Found: Boolean;
begin
  Dir := TrackTempPath(TempDir('', 'code888-ckreal-'));
  MkdirAll(Dir);
  F := PathJoin2(Dir, 'u.txt');
  WriteFileText(F, 'hello');
  Mgr := NewGitManager;
  CheckTrue(Mgr.Initialize, 'git init');
  try
    CheckTrue(Mgr.InitRepository(Dir, False) <> nil, 'repo');
    Host := TRuntimeCheckpointHost.Create(Dir);
    CheckEqual(Dir, Host.WorkRoot, 'root');
    CheckEqual(F, Host.ResolvePath('u.txt'), 'resolve');
    CheckTrue(Host.ToRel(F, Rel), 'to rel');
    CheckEqual('u.txt', Rel, 'rel value');
    CheckTrue(Host.ListDirtyFiles(AbsPaths), 'dirty supported');
    Found := False;
    for I := 0 to High(AbsPaths) do
      if AbsPaths[I] = F then
        Found := True;
    CheckTrue(Found, 'untracked listed');
    CheckFalse(Host.IsTracked(F), 'untracked detection');
    CheckFalse(Host.GetHeadOid(Oid), 'no head on empty repo');
    CheckFalse(Host.GetWorkdirPatch(Patch), 'no patch without head');
    CheckTrue(Host.GetIndexDigest(Digest), 'index digest supported');
    CheckTrue(Host.RestoreTracked('HEAD', Err), 'vacuous restore');
  finally
    Mgr.Finalize;
  end;
end;

procedure TestWireRealHostNonGit;
var
  Dir: string;
  Host: ICheckpointHost;
  AbsPaths: TStringArray;
  Oid, Digest, Patch, Err: string;
begin
  Dir := TrackTempPath(TempDir('', 'code888-ckplain-'));
  MkdirAll(Dir);
  Host := TRuntimeCheckpointHost.Create(Dir);
  CheckFalse(Host.ListDirtyFiles(AbsPaths), 'no repo');
  CheckFalse(Host.GetHeadOid(Oid), 'no head');
  CheckFalse(Host.GetIndexDigest(Digest), 'no index');
  CheckFalse(Host.GetWorkdirPatch(Patch), 'no patch');
  CheckTrue(Host.IsTracked(PathJoin2(Dir, 'x.txt')), 'fail-safe tracked');
  CheckFalse(Host.RestoreTracked('HEAD', Err), 'restore fails');
  CheckTrue(Err <> '', 'reason');
end;

begin
  Randomize;
  T := TTestSuite.Create('checkpoint-wire');
  T.Test('default off', @TestWireDefaultOff);
  T.Test('config key consumed (T-32)', @TestWireConfigKey);
  T.Test('per prompt', @TestWirePerPrompt);
  T.Test('nil host trail', @TestWireNilHostTrail);
  T.Test('joint rollback', @TestWireJointRollback);
  T.Test('real host untracked', @TestWireRealHostUntracked);
  T.Test('real host non-git', @TestWireRealHostNonGit);
  if not T.Run then
  begin
    CleanupTempPaths;
    Halt(1);
  end;
  CleanupTempPaths;
end.
