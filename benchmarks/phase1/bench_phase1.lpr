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
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.bench,
  nextpas.core.time.base,
  nextpas.core.bench.base,
  nextpas.core.fs,
  nextpas.core.process,
  nextpas.core.git,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.thread,
  nextpas.core.thread.intf,
  nextpas.core.sync,
  code888.protocol,
  code888.session,
  code888.config,
  code888.cli.support,
  code888.provider,
  code888.provider.fake,
  code888.provider.openai,
  code888.runtime,
  code888.runtime.sched,
  code888.runtime.pool,
  code888.runtime.steer,
  code888.runtime.compact,
  code888.workspace.git,
  code888.workspace.permission,
  code888.server.rpc,
  code888.server.gate,
  code888.tools.base,
  code888.tools.exec,
  code888.tools.fetch,
  code888.tools.flock,
  code888.tools.fuzzy,
  code888.tools.lsp,
  code888.tools.patch,
  code888.tools.search,
  code888.tools.truncate;

var
  GFake: TLLMProvider;
  { T-23：选择面 bench 实例（接口引用钉住生命周期；class 指针只读调用） }
  GBenchAdapter: TOpenAICompatProvider;
  GBenchProviderRef: TLLMProvider;
  GBenchOpts: TCompletionOptions;
  GSess: TSession;
  GRt: TRuntime;
  GRepo: IGitRepository;
  GRepoPath: string;
  GGlobRoot: string;
  GGlobDoc: IJsonDocument;
  GGlobInput: TJsonValue;
  GSuite: IBenchSuite;
  GResults: IBenchResults;

{$I ../bench_stats.inc}

{ git 夹具用 /usr/bin/git（一次性建仓，不计入计时）。
  独占进程目录（TempDir 唯一后缀）：共享 TMPDIR 下多进程同跑固定名
  会互删 fixture（RemoveAll 竞争，实测隔壁 worktree 并发 bench 即撞），
  DiffEx warmup 见悬空 HEAD 即 `EGitError: Resolve revspec HEAD~1` 误红；
  唯一目录根除该竞争。回填上游 c7e0d01 同语义（本仓基线 e8e6efd 之前，未含该修）。 }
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
  GRepoPath := nextpas.core.fs.TempDir('', 'code888_bench_git');
  BenchGitOk(GRepoPath, ['init', '-b', 'bench']);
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

{ T-23：模型/强度切换热路径（选择面下发；不含会话 meta 落盘——
  端到端 /model 时延由 test_loop 的 ≤10ms 断言钉住）。 }
procedure BenchProviderSelectionApply(const ACtx: IBenchContext);
var
  I: Integer;
begin
  for I := 1 to 200 do
  begin
    if Odd(I) then
      ApplyProviderSelection(GBenchProviderRef, 'bench-model-a', 'high')
    else
      ApplyProviderSelection(GBenchProviderRef, 'bench-model-b', 'low');
    BenchBlackBoxInt64(I);
  end;
  ACtx.SetBytes(200 * 32);
end;

{ T-23：每轮请求装配的选项合并开销（不新增逐轮额外工作）。 }
procedure BenchProviderEffectiveOptions(const ACtx: IBenchContext);
var
  I: Integer;
  Eff: TCompletionOptions;
begin
  for I := 1 to 200 do
  begin
    Eff := GBenchAdapter.EffectiveOptions(GBenchOpts);
    BenchBlackBoxInt64(Length(Eff.Model) + Length(Eff.ReasoningEffort));
  end;
  ACtx.SetBytes(200 * SizeOf(TCompletionOptions));
end;

procedure BenchRuntimeEmptyTurn(const ACtx: IBenchContext);var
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

{ T7：Status 全量扫描回归钉子（与 DiffEx/Blame 同夹具；IsClean 经同口复用，不另设 bench） }
procedure BenchGitStatus(const ACtx: IBenchContext);
var
  I: Integer;
  E: TGitStatusEntryArray;
begin
  for I := 1 to 20 do
  begin
    E := GRepo.Status;
    BenchBlackBoxInt64(Length(E));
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
  Dir := nextpas.core.fs.TempDir('', 'code888_bench_cfg');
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

{ T-25：14 键表驱动解析 + schema 追加（Plan 要求 ≤0.1 ms/键）。
  一次迭代 = 20 遍「取键表 + 逐键规则解析 + 全 schema 构建」。 }
procedure BenchConfigKeySpecs(const ACtx: IBenchContext);
var
  I, K, N, Passes: Integer;
  Rule: TConfigRule;
  Specs: TConfigKeySpecArray;
  Schema: TConfigSchema;
begin
  Passes := 20;
  N := 0;
  Specs := code888.config.ExtendedConfigKeySpecs;
  for I := 1 to Passes do
  begin
    Specs := code888.config.ExtendedConfigKeySpecs;
    for K := 0 to High(Specs) do
      if code888.config.TryExtendedConfigRule(Specs[K].Key, Rule) then
        if Rule.Kind = Specs[K].Kind then
          Inc(N);
  end;
  Schema := code888.cli.support.BuildCliConfigSchema;
  Inc(N, Length(Schema));
  BenchBlackBoxInt64(N);
  ACtx.SetBytes(Passes * Length(Specs) * 256);
end;

{ C15真热bench空回调：顶层文件 proc（全局过程，非嵌套，匹配
  TConfigChangeEvent = procedure(ASender: TObject)）。 }
procedure BenchHotNoopCb(ASender: TObject);
begin
end;

{ C15真热bench：单层 Create 后手动 Watch 顶层，CheckReload 未命中
  （热路径廉价 stat，零 Rebuild；旧 config.Reload.3layer 只测创建路径，
  保留作创建基线）。注：Watch(nil) 即 Unwatch 语义，bench 必须传有效回调。
  独占进程目录（TempDir 唯一后缀，与主线 c7e0d01 同因：共享 TMPDIR 下
  多进程同跑固定名会互删 fixture）。 }
procedure BenchConfigHotCheck(const ACtx: IBenchContext);
var
  I: Integer;
  C: TConfig;
  Dir, L1: string;
begin
  Dir := nextpas.core.fs.TempDir('', 'code888_bench_cfg_hotcheck');
  L1 := nextpas.core.fs.PathJoin([Dir, 'top.toml']);
  nextpas.core.fs.WriteFileText(L1,
    '[a]' + LineEnding + 'k1 = "v"' + LineEnding);
  C := TConfig.Create(L1);
  try
    C.Watch(@BenchHotNoopCb);
    for I := 1 to 200 do
    begin
      if C.CheckReload then
        raise Exception.Create('hotcheck bench: unexpected reload');
      BenchBlackBoxInt64(I);
    end;
  finally
    C.Free;
    nextpas.core.fs.RemoveAll(Dir);
  end;
  ACtx.SetBytes(200 * 64);
end;

{ C15真热bench：顶层改后 CheckReload 命中走全层 merge（三层重读+env 扫描；
  每轮顶层内容递增（k3 值 + 注释行数双变，保证 mtime+size 双变），
  watcher 先原位换顶层再由 TConfig.Rebuild 重建全层；无 sleep）。 }
procedure BenchConfigHotRebuild(const ACtx: IBenchContext);
var
  I, J: Integer;
  C: TConfig;
  Dir, L1, L2, L3, LPAD: string;
begin
  Dir := nextpas.core.fs.TempDir('', 'code888_bench_cfg_hotrebuild');
  L1 := nextpas.core.fs.PathJoin([Dir, 'base.toml']);
  L2 := nextpas.core.fs.PathJoin([Dir, 'user.toml']);
  L3 := nextpas.core.fs.PathJoin([Dir, 'local.toml']);
  nextpas.core.fs.WriteFileText(L1,
    '[a]' + LineEnding + 'k1 = "base"' + LineEnding);
  nextpas.core.fs.WriteFileText(L2,
    '[a]' + LineEnding + 'k2 = "user"' + LineEnding);
  nextpas.core.fs.WriteFileText(L3,
    '[a]' + LineEnding + 'k3 = "local"' + LineEnding);
  C := TConfig.Create([L1, L2, L3]);
  try
    C.Watch(@BenchHotNoopCb);
    for I := 1 to 20 do
    begin
      LPAD := '';
      for J := 1 to I do
        LPAD := LPAD + '# pad ' + IntToStr(J) + LineEnding;
      nextpas.core.fs.WriteFileText(L3,
        '[a]' + LineEnding + 'k3 = "v' + IntToStr(I) + '"' + LineEnding + LPAD);
      if not C.CheckReload then
        raise Exception.Create('hotrebuild bench: reload expected');
      BenchBlackBoxInt64(Length(C.ToJson));
    end;
  finally
    C.Free;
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

{ P1 钉子：Glob walk 线性（fixture 1901 文件单次建仓：900 不命中 +
  1001 命中，计时内单次 GlobFiles；EmitLine 指数增长 + 线性 walk；
  复用全局根零重建。稀疏命中是刻意设计：core FsGlob 尾部为插入排序
  O(n²)，10k 全命中每轮数秒（实测 gdb 钉在 SortStrings ACount=10000），
  不宜作门测钉子——全命中排序线性化属 core 反哺任务，不在本轮文件范围；
  本钉子钉住本仓层线性 walk（1901 walk + 上限 1000 截断；1001 命中保证
  走到截断分支；命中文件名前缀 z_ 且非命中 file_ 仅保留 900 个，
  使 1901 文件总量在 2000 文件帽内（先行 test-tools 钉子已覆盖超帽截断；
  本钉子只钉 walk+JoinLines 线性，不重复覆盖帽行为）。 }
procedure MakeGlobBenchRoot;
var
  I: Integer;
  P: string;
  Lines: nextpas.core.base.TStringArray;
  Truncated: Boolean;
begin
  GGlobRoot := nextpas.core.fs.TempDir('', 'code888_bench_glob10k');
  for I := 1 to 900 do
  begin
    P := nextpas.core.fs.PathJoin([GGlobRoot, 'file_' + IntToStr(I) + '.dat']);
    nextpas.core.fs.WriteFileText(P, 'bench ' + IntToStr(I) + LineEnding);
  end;
  for I := 1 to 1001 do
  begin
    P := nextpas.core.fs.PathJoin([GGlobRoot, 'zmatch_' + IntToStr(I) + '.txt']);
    nextpas.core.fs.WriteFileText(P, 'bench ' + IntToStr(I) + LineEnding);
  end;
  { 功能门：1000 命中必须全可见（上限截断）；静默 0 行即 raise，
    不让阈值钉住空转。 }
  Lines := GlobFiles(GGlobRoot, '*.txt', '', 1000, Truncated);
  if (Length(Lines) <> 1000) or (not Truncated) then
    raise Exception.Create('glob bench: fixture verify failed');
end;

procedure BenchGlob10k(const ACtx: IBenchContext);
var
  Lines: nextpas.core.base.TStringArray;
  Truncated: Boolean;
begin
  Lines := GlobFiles(GGlobRoot, '*.txt', '', 1000, Truncated);
  BenchBlackBoxInt64(Length(Lines));
  ACtx.SetBytes(10000 * 16);
end;

{ P1 钉子：JoinLines 线性（JoinLines 为 tools.search 实现私函数，无
  公开直测口径——经其公开调用方 ToolGlob 驱动（1901 文件 walk + 1000 行
  JoinLines 公开上限满宽 + 截断标记）；输入 JSON 一次解析复用，计时内
  单次 ToolGlob；真 10k 宽直测需把 JoinLines 导出到接口（后续 src 任务，
  不在本轮范围）。 }
procedure MakeJoinLinesFixture;
var
  Ctx: TToolContext;
  Res: TToolResult;
begin
  if not TryJsonParse('{"pattern":"*.txt","max_results":1000}', GGlobDoc) then
    raise Exception.Create('joinlines bench: input parse failed');
  GGlobInput := GGlobDoc.Root;
  { 功能门：ToolGlob 必须经 JoinLines 产出千行级文本；失败即 raise，
    不让阈值钉住空转（JoinLines 私有，由此公开调用方覆盖）。 }
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := GGlobRoot;
  if not ToolGlob(Ctx, GGlobInput, Res) then
    raise Exception.Create('joinlines bench: ToolGlob failed');
  if (not Res.Ok) or (Length(Res.Text) < 10000) then
    raise Exception.Create('joinlines bench: fixture verify failed');
end;

procedure BenchJoinLines10k(const ACtx: IBenchContext);
var
  Ctx: TToolContext;
  Res: TToolResult;
  Ok: Boolean;
begin
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := GGlobRoot;
  Ok := ToolGlob(Ctx, GGlobInput, Res);
  BenchBlackBoxInt64(Length(Res.Text) + Ord(Ok) + Ord(Res.Ok));
  ACtx.SetBytes(10000 * 16);
end;

{ ── T11 工具跨平台纯叶基准（零 IO/零网；经公开纯函数直驱；阈值见 bench-check.sh） ──
  五项：换行 detect/normalize/convert（4KB CRLF 文本往返）；
  模糊点段判定（FuzzyIsIgnoredPath 循环）；exec 分词 + shell 表 + 高危判定；
  补丁 Split/Join 往返（CRLF 换行保留）；LSP URI 转义 + 后缀查找空命中。 }

var
  GLeafText: string;

procedure MakeLeafFixture;
var
  I: Integer;
begin
  GLeafText := '';
  SetLength(GLeafText, 4096);
  for I := 1 to 4096 do
    if (I mod 64 = 0) then
      GLeafText[I] := #10
    else if (I mod 64 = 63) then
      GLeafText[I] := #13
    else
      GLeafText[I] := 'a';
end;

procedure BenchLeafLineEnding(const ACtx: IBenchContext);
var
  N: string;
begin
  if DetectLineEnding(GLeafText) <> 'crlf' then
    raise Exception.Create('leaf bench: eol must detect crlf');
  N := NormalizeToLF(GLeafText);
  N := ConvertBackToEOL(N, 'crlf');
  BenchBlackBoxInt64(Length(N));
  ACtx.SetBytes(4096);
end;

procedure BenchLeafFuzzy(const ACtx: IBenchContext);
var
  I, Hits: Integer;
begin
  Hits := 0;
  for I := 1 to 200 do
  begin
    if FuzzyIsIgnoredPath('src/.git/hooks/x') then Inc(Hits);
    if FuzzyIsIgnoredPath('src/a\.b/c') then Inc(Hits);
    if not FuzzyIsIgnoredPath('src/app/main.pas') then Inc(Hits);
  end;
  if Hits <> 600 then
    raise Exception.Create('leaf bench: fuzzy gate must hold');
  BenchBlackBoxInt64(Hits);
  ACtx.SetBytes(200 * 32);
end;

procedure BenchLeafExec(const ACtx: IBenchContext);
var
  Toks: TStringArray;
  A: TStringArray;
  I: Integer;
begin
  for I := 1 to 50 do
  begin
    Toks := TokenizeCommandLine('git --git-dir="a b" status --porcelain');
    if Length(Toks) <> 4 then
      raise Exception.Create('leaf bench: tokenize must hold');
    A := ExecShellStartArgs('powershell', 'Get-ChildItem');
    if Length(A) <> 3 then
      raise Exception.Create('leaf bench: shell table must hold');
    if IsHighRiskCommand('echo hello') then
      raise Exception.Create('leaf bench: benign must not be risky');
  end;
  BenchBlackBoxInt64(Length(Toks) + Length(A));
  ACtx.SetBytes(50 * 64);
end;

procedure BenchLeafPatch(const ACtx: IBenchContext);
var
  Lines: TStringArray;
  Ends: Boolean;
  EOL, Out_: string;
begin
  SplitPatchText(GLeafText, Lines, Ends, EOL);
  Out_ := JoinPatchLines(Lines, Ends, EOL);
  if Length(Out_) = 0 then
    raise Exception.Create('leaf bench: patch roundtrip must hold');
  BenchBlackBoxInt64(Length(Out_));
  ACtx.SetBytes(4096);
end;

procedure BenchLeafLsp(const ACtx: IBenchContext);
var
  U: string;
  E: string;
  I: Integer;
begin
  { 内层 10 次：PATH 全扫描 syscall 主导，50 次过重（单 op 约 8ms）；10 次仍钉线性。 }
  for I := 1 to 10 do
  begin
    U := FilePathToUri('/a/b c/x#.pas');
    if Pos('file://', U) <> 1 then
      raise Exception.Create('leaf bench: uri must hold');
    E := LspFindExeWithSuffixes('definitely-not-a-tool-xyz', ['.exe', '.cmd', '.bat']);
    if E <> '' then
      raise Exception.Create('leaf bench: missing exe must be empty');
  end;
  BenchBlackBoxInt64(Length(U));
  ACtx.SetBytes(10 * 32);
end;

procedure BenchLeafFetch(const ACtx: IBenchContext);
var
  I, Hits: Integer;
begin
  Hits := 0;
  for I := 1 to 100 do
  begin
    if not FetchIsExplicitLocalHost('10.0.0.5') then Inc(Hits);
    if not FetchIsExplicitLocalHost('fe80::1%eth0') then Inc(Hits);
    if FetchIsExplicitLocalHost('localhost') then Inc(Hits);
  end;
  if Hits <> 300 then
    raise Exception.Create('leaf bench: fetch gate must hold');
  BenchBlackBoxInt64(Hits);
  ACtx.SetBytes(100 * 24);
end;

{ ── 并发调度基准（D37/E1-E3；纯决策 + 门 + 路径锁；无真 agent/IO） ──────
  四项：纯决策 50 agent（SchedDecide 循环，进 8 跑 42 排）；
  门 TryEnter/Leave 快径（共享池语义：建池前准入，占位即还）；
  门 50 并发峰值（50 worker 抢 agent lane，峰值 ≤8；生产侧排队者
  建池前等待，线程仅为测试驱动）；路径锁读写（同路径双读共享 +
  写独占；异路径互不干扰）。
  功能门：每项断言语义（跑/排数、峰值帽、持有语义），失败即 raise，
  不让阈值钉住空转。 }

procedure BenchSchedDecide50(const ACtx: IBenchContext);
var
  L: TSchedLimits;
  I, Running, Queued: Integer;
  D: TSchedDecision;
begin
  L := DefaultSchedLimits;
  Running := 0;
  Queued := 0;
  for I := 1 to 50 do
  begin
    D := SchedDecide(L, scAgent, Running, Queued, Running, Queued, False);
    if D = sdRun then
      Inc(Running)
    else if D = sdQueue then
      Inc(Queued);
  end;
  if (Running <> 8) or (Queued <> 42) then
    raise Exception.Create('sched bench: 50 agents must enter 8 run 42 queue');
  BenchBlackBoxInt64(Running * 1000 + Queued);
  ACtx.SetBytes(50 * 8);
end;

procedure BenchSchedGateFast(const ACtx: IBenchContext);
var
  G: TSchedGate;
  I: Integer;
  Reason: string;
begin
  G := TSchedGate.Create(DefaultSchedLimits);
  try
    for I := 1 to 200 do
    begin
      if G.TryEnter(scFile, 1, Reason) <> sdRun then
        raise Exception.Create('sched bench: file lane must admit');
      G.Leave(scFile, 1);
    end;
    BenchBlackBoxInt64(200);
  finally
    G.Free;
  end;
  ACtx.SetBytes(200 * 8);
end;

{ E-T8：wait 观测项（只观测不设硬红：`EnterTimed` 快径 wait 读数进输出，
  bench-check 无阈值条目即 no-threshold 只显示不判红；重型维持不进门）。 }
procedure BenchSchedGateWaitObserve(const ACtx: IBenchContext);
var
  G: TSchedGate;
  I: Integer;
  Reason: string;
  W: Int64;
  Total: Int64;
begin
  G := TSchedGate.Create(DefaultSchedLimits);
  try
    Total := 0;
    for I := 1 to 200 do
    begin
      if G.EnterTimed(scFile, 1, 30000, nil, Reason, W) <> sdRun then
        raise Exception.Create('sched bench: wait-observe must admit');
      if W < 0 then
        raise Exception.Create('sched bench: wait must be non-negative');
      Total := Total + W;
      G.Leave(scFile, 1);
    end;
    BenchBlackBoxInt64(Total + 200);
  finally
    G.Free;
  end;
  ACtx.SetBytes(200 * 8);
end;

type
  PBenchBurstCtx = ^TBenchBurstCtx;
  TBenchBurstCtx = record
    Gate: TSchedGate;
  end;

procedure BenchBurstProc(AData: Pointer);
var
  C: PBenchBurstCtx;
  Reason: string;
begin
  C := PBenchBurstCtx(AData);
  if C^.Gate.Enter(scAgent, 1, 30000, nil, Reason) = sdRun then
    C^.Gate.Leave(scAgent, 1);
end;

procedure BenchSchedGateBurst50(const ACtx: IBenchContext);
var
  G: TSchedGate;
  Pool: IThreadPool;
  Ctx: TBenchBurstCtx;
  I: Integer;
  R, Q, P: Integer;
begin
  G := TSchedGate.Create(DefaultSchedLimits);
  Pool := ThreadPool(50);
  Ctx.Gate := G;
  try
    for I := 1 to 50 do
      Pool.SubmitDirect(@Ctx, @BenchBurstProc);
    Pool.WaitAll;
    Pool.Shutdown;
    Pool := nil;
    G.SnapshotChannel(scAgent, R, Q, P);
    if (R <> 0) or (Q <> 0) then
      raise Exception.Create('sched bench: gate must drain');
    if P > 8 then
      raise Exception.Create('sched bench: peak must stay within agent cap');
    BenchBlackBoxInt64(P);
  finally
    Ctx.Gate := nil;
    G.Free;
  end;
  ACtx.SetBytes(50 * 8);
end;

procedure BenchFlockReadWrite(const ACtx: IBenchContext);
var
  Tbl: TPathLockTable;
  I: Integer;
  Reason: string;
begin
  Tbl := TPathLockTable.Create;
  try
    for I := 1 to 200 do
    begin
      if Tbl.TryAcquire('/bench/same.txt', plmRead, Reason) <> pldHold then
        raise Exception.Create('flock bench: read must hold');
      if Tbl.TryAcquire('/bench/same.txt', plmRead, Reason) <> pldHold then
        raise Exception.Create('flock bench: second read must share');
      Tbl.Release('/bench/same.txt', plmRead);
      Tbl.Release('/bench/same.txt', plmRead);
      if Tbl.TryAcquire('/bench/other.txt', plmWrite, Reason) <> pldHold then
        raise Exception.Create('flock bench: other path must hold');
      Tbl.Release('/bench/other.txt', plmWrite);
    end;
    BenchBlackBoxInt64(200);
  finally
    Tbl.Free;
  end;
  ACtx.SetBytes(200 * 16);
end;

type
  PBenchComboCtx = ^TBenchComboCtx;
  TBenchComboCtx = record
    Gate: TSchedGate;
    Gates: TSessionGateTable;
    SessionId: string;
  end;

procedure BenchComboProc(AData: Pointer);
var
  C: PBenchComboCtx;
  Reason: string;
begin
  C := PBenchComboCtx(AData);
  { 同会话串行（server gate）+ 跨会话全局准入（sched 门 agent lane） }
  C^.Gates.Acquire(C^.SessionId);
  try
    if C^.Gate.Enter(scAgent, 1, 30000, nil, Reason) = sdRun then
      C^.Gate.Leave(scAgent, 1);
  finally
    C^.Gates.Release(C^.SessionId);
  end;
end;

{ ── 端到端组合（E4/C1 门面；4 会话 × 2 turn 真并发，峰值 ≤ agent 帽） ──
  与 bench_sched 同函数体（快跑采样用 bench_sched；回归门以本文件为准）。
  功能门：8 作业全完成 + 峰值 ≤8 + 排空零残留，失败即 raise。 }
procedure BenchServerGateSchedCombo(const ACtx: IBenchContext);
var
  G: TSchedGate;
  Gates: TSessionGateTable;
  Pool: IThreadPool;
  Jobs: array[0..7] of TBenchComboCtx;
  I: Integer;
  R, Q, P: Integer;
begin
  G := TSchedGate.Create(DefaultSchedLimits);
  Gates := TSessionGateTable.Create;
  Pool := ThreadPool(8);
  try
    for I := 0 to 7 do
    begin
      Jobs[I].Gate := G;
      Jobs[I].Gates := Gates;
      Jobs[I].SessionId := 'ms-' + IntToStr(I div 2);
      Pool.SubmitDirect(@Jobs[I], @BenchComboProc);
    end;
    Pool.WaitAll;
    Pool.Shutdown;
    Pool := nil;
    G.SnapshotChannel(scAgent, R, Q, P);
    if (R <> 0) or (Q <> 0) then
      raise Exception.Create('combo bench: sched gate must drain');
    if P > 8 then
      raise Exception.Create('combo bench: peak must stay within agent cap');
    BenchBlackBoxInt64(P * 1000 + 8);
  finally
    Gates.Free;
    G.Free;
  end;
  ACtx.SetBytes(8 * 16);
end;

{ ── F-I exec 乘法准入（与 bench_sched 同函数体；回归门以本文件为准） ──
  O(1) 除法形纯判定 200 次，只钉判定成本与形状，不起真子进程。 }
procedure BenchSchedExecAdmit(const ACtx: IBenchContext);
var
  I, Running, Queued: Integer;
  D: TSchedDecision;
begin
  Running := 0;
  Queued := 0;
  for I := 1 to 200 do
  begin
    D := SchedExecAdmit(4, 16, Running, Queued, 512, Int64(8) * 1024 * 1024 * 1024);
    if D = sdRun then
      Inc(Running)
    else
      Inc(Queued);
  end;
  if (Running <= 0) or (Queued <= 0) then
    raise Exception.Create('sched bench: exec admit must run some and queue some');
  BenchBlackBoxInt64(Running * 1000 + Queued);
  ACtx.SetBytes(200 * 8);
end;

{ ── T6 poolReuse（注册表聚合快照读数开销；快体） ──
  与 bench_sched 同函数体（快跑采样用 bench_sched；回归门以本文件为准）。
  建池 + 2 任务 + 快照一次取齐；功能门：快照名/峰值/命中/排空四断言。
  注：`sched.Team.pool-stats` 有意 `no-threshold`（窗内建 team 快迭代，回归门以 poolReuse 为准）。 }
procedure PoolReuseNopProc(AData: Pointer);
begin
end;

procedure BenchPoolReuseSnap(const ACtx: IBenchContext);
var
  Reg: TPoolRegistry;
  Pool: IThreadPool;
  Snap: TPoolSnap;
begin
  Reg := TPoolRegistry.Create;
  try
    Pool := Reg.RegisterPool('bench:reuse', 2, plcTurn);
    Reg.NoteTask('bench:reuse');
    Reg.NoteTask('bench:reuse');
    Pool.SubmitDirect(nil, @PoolReuseNopProc);
    Pool.WaitAll;
    Reg.Snapshot('bench:reuse', Snap);
    if Snap.Name <> 'bench:reuse' then
      raise Exception.Create('poolReuse bench: snap name');
    if Snap.MaxWorkers <> 2 then
      raise Exception.Create('poolReuse bench: snap cap');
    if (Snap.HitRate < 0) or (Snap.HitRate > 1.0) then
      raise Exception.Create('poolReuse bench: hit rate range');
    if Snap.DrainLeft <> 0 then
      raise Exception.Create('poolReuse bench: drain residue');
    BenchBlackBoxInt64(Trunc(Snap.HitRate * 1000) + Snap.Peak);
  finally
    Reg.Free;
  end;
  ACtx.SetBytes(2 * 16);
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
  GBenchAdapter := TOpenAICompatProvider.Create('bench-base');
  GBenchProviderRef := GBenchAdapter;
  GBenchOpts := DefaultCompletionOptions;
  GSess := nil;
  GRt := TRuntime.Create;
  MakeGitBenchRepo;
  MakeGlobBenchRoot;
  MakeLeafFixture;
  MakeJoinLinesFixture;
  try
    GSuite := TBenchSuite.Create('phase1');
    GSuite
      .SetMinDuration(BenchMinDuration)
      .SetMinSamples(10)
      .DisableMemoryTracking
      .Add('protocol.MakeTextMessage', @BenchMakeTextMessage)
      .Add('provider.Fake.ChatCompletion.deltas', @BenchFakeChatCompletion)
      .Add('provider.Selection.apply', @BenchProviderSelectionApply)
      .Add('provider.Selection.effective-options', @BenchProviderEffectiveOptions)
      .Add('runtime.RunTurn.FoldStreamDeltas', @BenchRuntimeEmptyTurn)
      .Add('git.DiffEx.two-file', @BenchGitDiffEx)
      .Add('git.Blame.small', @BenchGitBlame)
      .Add('git.Status.small', @BenchGitStatus)
      .Add('session.Compact.1000-msgs', @BenchSessionCompact)
      .Add('permission.Decide.exec-hot', @BenchPermissionDecide)
      .Add('config.Reload.3layer', @BenchConfigReload)
      .Add('config.Keys.extended', @BenchConfigKeySpecs)
      .Add('config.HotReload.check', @BenchConfigHotCheck)
      .Add('config.HotReload.rebuild', @BenchConfigHotRebuild)
      .Add('server.JsonRpc.roundtrip', @BenchServerJsonRpc)
      .Add('runtime.Steer.submit-drain', @BenchSteerSubmitDrain)
      .Add('runtime.Compact.prune-plan', @BenchCompactPrunePlan)
      .Add('tools.Leaf.line-ending', @BenchLeafLineEnding)
      .Add('tools.Leaf.fuzzy', @BenchLeafFuzzy)
      .Add('tools.Leaf.exec', @BenchLeafExec)
      .Add('tools.Leaf.patch', @BenchLeafPatch)
      .Add('tools.Leaf.lsp', @BenchLeafLsp)
      .Add('tools.Leaf.fetch', @BenchLeafFetch)
      .Add('tools.Glob.10k-files', @BenchGlob10k)
      .Add('tools.JoinLines.10k', @BenchJoinLines10k)
      .Add('sched.Decide.50-agents', @BenchSchedDecide50)
      .Add('sched.ExecAdmit.mult', @BenchSchedExecAdmit)
      .Add('sched.Gate.fast-path', @BenchSchedGateFast)
      .Add('sched.Gate.burst-50', @BenchSchedGateBurst50)
      .Add('sched.Gate.wait-observe', @BenchSchedGateWaitObserve)
      .Add('sched.Flock.read-write', @BenchFlockReadWrite)
      .Add('server.MultiSession.gate-combo', @BenchServerGateSchedCombo)
      .Add('sched.Pool.poolReuse', @BenchPoolReuseSnap);
    GResults := GSuite.Run;
    DumpBenchStats(GResults);
    GResults := nil;
  finally
    GRt.Free;
    if GSess <> nil then
      GSess.Free;
    GRepo := nil;
    if GRepoPath <> '' then
      nextpas.core.fs.RemoveAll(GRepoPath);
    if GGlobRoot <> '' then
      nextpas.core.fs.RemoveAll(GGlobRoot);
    GGlobInput := Default(TJsonValue);
    GGlobDoc := nil;
    GBenchProviderRef := nil;
    GBenchAdapter := nil;
    ClearProviderRegistry;
  end;
end.
