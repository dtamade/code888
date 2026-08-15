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
  SysUtils,
  nextpas.core.bench,
  nextpas.core.time.base,
  nextpas.core.bench.base,
  nextpas.core.fs,
  nextpas.core.process,
  nextpas.core.git,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.provider.fake,
  code888.runtime,
  code888.workspace.git;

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
      .Add('protocol.MakeTextMessage', @BenchMakeTextMessage)
      .Add('provider.Fake.ChatCompletion.deltas', @BenchFakeChatCompletion)
      .Add('runtime.RunTurn.FoldStreamDeltas', @BenchRuntimeEmptyTurn)
      .Add('git.DiffEx.two-file', @BenchGitDiffEx)
      .Add('git.Blame.small', @BenchGitBlame);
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
