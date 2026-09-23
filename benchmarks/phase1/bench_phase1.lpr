program bench_phase1;
{**
 * Phase 1 微基准 — nextpas.core.bench。
 * Fake delta 空转 / protocol 构造 / runtime fold；不测真网。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}
{$modeswitch anonymousfunctions}
{$modeswitch functionreferences}

uses
  {$ifdef unix}
  nextpas.core.thread.init,
  {$endif}
  nextpas.core.text.conv,
  nextpas.core.exception,
  nextpas.core.bench,
  nextpas.core.time.base,
  nextpas.core.bench.base,
  nextpas.core.fs,
  nextpas.core.process,
  nextpas.core.git,
  code888.protocol,
  code888.session,
  code888.config,
  code888.provider,
  code888.provider.fake,
  code888.runtime,
  code888.runtime.steer,
  code888.runtime.compact,
  code888.workspace.git,
  code888.workspace.permission,
  code888.server.rpc;

var
  GFake: TLLMProvider;
  GSess: TSession;
  GRt: TRuntime;
  GRepo: IGitRepository;
  GRepoPath: string;
  GSuite: IBenchSuite;
  GResults: IBenchResults;

{ git 夹具用 /usr/bin/git（一次性建仓，不计入计时） }
procedure BenchGitOk(const ADir: string; const AArgs: array of string);
var
  Out: TProcessOutput;
begin
  Out := RunIn('/usr/bin/git', AArgs, ADir);
  if Out.ExitCode <> 0 then
    raise Exception.Create('git fixture: ' + Out.StdErr);
end;

procedure MakeGitBenchRepo;
var
  SeedPath: string;
begin
  GRepoPath := nextpas.core.fs.PathJoin([GetTempDir, 'code888_bench_git']);
  nextpas.core.fs.RemoveAll(GRepoPath);
  nextpas.core.fs.MkdirAll(GRepoPath);
  BenchGitOk(GRepoPath, ['init']);
  BenchGitOk(GRepoPath, ['config', 'user.name', 'Code888 Bench']);
  BenchGitOk(GRepoPath, ['config', 'user.email', 'bench@example.invalid']);
  SeedPath := nextpas.core.fs.PathJoin([GRepoPath, 'seed.txt']);
  nextpas.core.fs.WriteFileText(SeedPath,
    'line1' + LineEnding + 'line2' + LineEnding + 'line3' + LineEnding);
  BenchGitOk(GRepoPath, ['add', '.']);
  BenchGitOk(GRepoPath, ['commit', '-m', 'c1']);
  nextpas.core.fs.WriteFileText(SeedPath,
    'line1' + LineEnding + 'line2-changed' + LineEnding + 'line3' + LineEnding);
  BenchGitOk(GRepoPath, ['add', '.']);
  BenchGitOk(GRepoPath, ['commit', '-m', 'c2']);
  GRepo := OpenRepository(GRepoPath);
end;

procedure BenchMakeTextMessage(const ACtx: IBenchContext);
var
  M: TMessage;
  I: Integer;
begin
  for I := 1 to 100 do
  begin
    M := MakeTextMessage('id', mrUser, 'hello world from phase1 bench');
    BenchBlackBoxInt64(Length(M.Parts[0].Text));
  end;
  ACtx.SetBytes(100 * 32);
end;

procedure BenchFakeChatCompletion(const ACtx: IBenchContext);
var
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  I: Integer;
begin
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'ping');
  SetLength(Tools, 0);
  for I := 1 to 50 do
  begin
    Comp := GFake.ChatCompletion(Msgs, Tools);
    Deltas := DrainCompletion(Comp);
    BenchBlackBoxInt64(Length(Deltas));
  end;
  ACtx.SetBytes(50 * 16);
end;

procedure BenchRuntimeEmptyTurn(const ACtx: IBenchContext);
var
  I: Integer;
  Snap: TSessionSnapshot;
begin
  for I := 1 to 10 do
  begin
    if GSess <> nil then
      GSess.Free;
    GSess := TSession.Create('bench-sess');
    GRt.BindSession(GSess, False);
    GRt.SetProvider(GFake);
    GRt.RunTurnText('bench turn');
    Snap := GRt.GetState;
    BenchBlackBoxInt64(Snap.MessageCount);
  end;
  ACtx.SetBytes(10 * 64);
end;

procedure BenchGitDiffEx(const ACtx: IBenchContext);
var
  I: Integer;
  D: TGitDiff;
begin
  for I := 1 to 20 do
  begin
    D := GRepo.DiffEx('HEAD~1', 'HEAD', -1, []);
    BenchBlackBoxInt64(Length(D.Hunks));
  end;
  ACtx.SetBytes(20 * 96);
end;

procedure BenchGitBlame(const ACtx: IBenchContext);
var
  I: Integer;
  B: TGitBlame;
begin
  for I := 1 to 20 do
  begin
    B := GRepo.Blame('seed.txt');
    BenchBlackBoxInt64(Length(B.Hunks));
  end;
  ACtx.SetBytes(20 * 64);
end;

procedure BenchSessionCompact(const ACtx: IBenchContext);
var
  I, J: Integer;
  S: TSession;
begin
  for I := 1 to 3 do
  begin
    S := TSession.Create('bench-compact');
    for J := 1 to 1000 do
      S.AppendMessage(MakeTextMessage('u' + IntToStr(J), mrUser,
        'message body line ' + IntToStr(J)));
    S.Compact(50);
    BenchBlackBoxInt64(S.MessageCount);
    S.Free;
  end;
  ACtx.SetBytes(3 * 1000 * 48);
end;

procedure BenchPermissionDecide(const ACtx: IBenchContext);
var
  I: Integer;
  Spec: TToolSpec;
  Ctx: TPermissionContext;
  D: TPermissionDecision;
begin
  Spec := MakeToolSpec('exec', 'run a command',
    '{"command":"ls -la /home/bench"}', pcExec, seNone);
  Ctx := DefaultPermissionContext;
  Ctx.LogicalRoot := '/home/bench/root';
  Ctx.CanonicalRoot := Ctx.LogicalRoot;
  Ctx.ExecAllowlist := ['ls'];
  SetLength(Ctx.ExecDenylist, 1);
  Ctx.ExecDenylist[0] := 'rm';
  for I := 1 to 200 do
  begin
    D := Decide(Spec, Ctx);
    BenchBlackBoxInt64(Ord(D.Allowed));
  end;
  ACtx.SetBytes(200 * 16);
end;

procedure BenchConfigReload(const ACtx: IBenchContext);
var
  I: Integer;
  C: TConfig;
  Dir, L1, L2, L3: string;
begin
  Dir := nextpas.core.fs.PathJoin([GetTempDir, 'code888_bench_cfg']);
  nextpas.core.fs.RemoveAll(Dir);
  nextpas.core.fs.MkdirAll(Dir);
  L1 := nextpas.core.fs.PathJoin([Dir, 'base.toml']);
  L2 := nextpas.core.fs.PathJoin([Dir, 'user.toml']);
  L3 := nextpas.core.fs.PathJoin([Dir, 'local.toml']);
  nextpas.core.fs.WriteFileText(L1,
    '[a]' + LineEnding + 'k1 = "base"' + LineEnding);
  nextpas.core.fs.WriteFileText(L2,
    '[a]' + LineEnding + 'k2 = "user"' + LineEnding);
  nextpas.core.fs.WriteFileText(L3,
    '[a]' + LineEnding + 'k3 = "local"' + LineEnding);
  try
    for I := 1 to 20 do
    begin
      C := TConfig.Create([L1, L2, L3]);
      BenchBlackBoxInt64(Length(C.ToJson));
      C.Free;
    end;
  finally
    nextpas.core.fs.RemoveAll(Dir);
  end;
  ACtx.SetBytes(20 * 192);
end;

procedure BenchServerJsonRpc(const ACtx: IBenchContext);
var
  I: Integer;
  Req: string;
  Dec: TJsonRpcDecodeResult;
  Res: TJsonRpcMessage;
  Out: string;
begin
  Req := '{"jsonrpc":"2.0","id":7,"method":"code888/status","params":{"v":1}}';
  for I := 1 to 200 do
  begin
    Dec := DecodeJsonRpcMessage(Req);
    Res := MakeJsonRpcResult('7', '{"ok":true,"state":"idle"}');
    Out := EncodeJsonRpcMessage(Res);
    BenchBlackBoxInt64(Length(Out) + Ord(Dec.Ok));
  end;
  ACtx.SetBytes(200 * 96);
end;

{ P1 护栏：steer 提交→取用帧延迟（轮次边界取用热路径；落盘 DrainSteerToSession
  由门测覆盖，不进 bench）。每轮 2000 次 Submit+TakePending 往返。 }
procedure BenchSteerSubmitDrain(const ACtx: IBenchContext);
var
  I: Integer;
  Box: TSteerBox;
  Item, Got: TSteerItem;
begin
  Box := TSteerBox.Create;
  try
    for I := 1 to 2000 do
    begin
      Item := MakeSteerItem('s' + IntToStr(I), '追问文本 ' + IntToStr(I), stCurrent);
      Box.Submit(Item);
      if not Box.TakePending(Got) then
        raise Exception.Create('steer bench: TakePending failed');
      BenchBlackBoxInt64(Length(Got.Id));
    end;
  finally
    Box.Free;
  end;
  ACtx.SetBytes(2000 * 32);
end;

{ P1 护栏：预算压缩剪枝规划吞吐（纯函数 PlanCompaction；500 user 消息/轮，
  以 user 为轮次 delim，复门测形状）。 }
procedure BenchCompactPrunePlan(const ACtx: IBenchContext);
var
  I, R: Integer;
  Msgs: array of TMessage;
  Plan: TCompactPlan;
begin
  for R := 1 to 3 do
  begin
    SetLength(Msgs, 500);
    for I := 0 to 499 do
      Msgs[I] := MakeTextMessage('u' + IntToStr(I), mrUser,
        'message body line ' + IntToStr(I));
    Plan := PlanCompaction(Msgs, DefaultCompactKnobs);
    BenchBlackBoxInt64(Plan.KeepFrom + Plan.EstTokens);
    SetLength(Msgs, 0);
  end;
  ACtx.SetBytes(3 * 500 * 48);
end;

{ 采样窗口（ms）：BENCH_MIN_MS 环境覆盖（Makefile/scripts 文档化旋钮；
  缺省/非法 → 100ms 旧行为）。长窗口降负载抖动与量化噪声。 }
function BenchMinDuration: TDuration;
var
  Ms: Int64;
begin
  if TryStrToInt64(GetEnvironmentVariable('BENCH_MIN_MS'), Ms) and (Ms >= 1) then
    Result := TDuration.FromMilliseconds(Ms)
  else
    Result := TDuration.FromMilliseconds(100);
end;

begin
  ClearProviderRegistry;
  GFake := TFakeProvider.Create('bench-reply');
  RegisterProvider('fake', GFake);
  GSess := nil;
  GRt := TRuntime.Create;
  MakeGitBenchRepo;
  try
    GSuite := TBenchSuite.Create('phase1');
    GSuite
      .SetMinDuration(BenchMinDuration)
      .SetMinSamples(10)
      .DisableMemoryTracking
      .Add('protocol.MakeTextMessage', @BenchMakeTextMessage)
      .Add('provider.Fake.ChatCompletion.deltas', @BenchFakeChatCompletion)
      .Add('runtime.RunTurn.FoldStreamDeltas', @BenchRuntimeEmptyTurn)
      .Add('git.DiffEx.two-file', @BenchGitDiffEx)
      .Add('git.Blame.small', @BenchGitBlame)
      .Add('session.Compact.1000-msgs', @BenchSessionCompact)
      .Add('permission.Decide.exec-hot', @BenchPermissionDecide)
      .Add('config.Reload.3layer', @BenchConfigReload)
      .Add('server.JsonRpc.roundtrip', @BenchServerJsonRpc)
      .Add('runtime.Steer.submit-drain', @BenchSteerSubmitDrain)
      .Add('runtime.Compact.prune-plan', @BenchCompactPrunePlan);
    GResults := GSuite.Run;
    GResults := nil;
  finally
    GRt.Free;
    if GSess <> nil then
      GSess.Free;
    GRepo := nil;
    if GRepoPath <> '' then
      nextpas.core.fs.RemoveAll(GRepoPath);
    ClearProviderRegistry;
  end;
end.
