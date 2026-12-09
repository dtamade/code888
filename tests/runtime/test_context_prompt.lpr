program test_context_prompt;

{**
 * T-21 上下文装配门测：系统提示 + 项目指令（root→cwd）+ 字节预算。
 *
 * 覆盖 docs/remediation.md T-21 验收：
 *   1. root / 子目录 / 深层子目录三档指令按 root→cwd 顺序进入系统文本；
 *   2. 同目录 CODE888.override.md 优先于 AGENTS.md；
 *   3. cwd 越出会话根时只取根，逐层链在根处终止；
 *   4. context.project_instructions=false → 零注入（系统文本为空串）；
 *   5. context.max_bytes 预算裁剪带显式标记，UTF-8 边界安全；
 *   6. 缓存命中按 stat 失效（mtime/size），命中 ≤0.5ms、装配 ≤5ms；
 *   7. 真实发货链路：runtime 请求宿主在 provider 前注入唯一系统消息，
 *      文本与 AssembleSystemText 单源逐字节一致；配置键经 ApplyConfig 生效。
 *
 * 对照 codex（agents_md root→cwd + override）、opencode（instructions 分层）、
 * grok-build（system 与项目指令分离）。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.sync,
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  nextpas.core.time,
  code888.config,
  code888.context.prompt,
  code888.protocol,
  code888.protocol.types,
  code888.provider,
  code888.runtime,
  code888.session;

type
  TMsgArray = array of TMessage;
  TCallArray = array of TMsgArray;

  { 捕获型 provider：记录每次 ChatCompletion 的入站消息，回放定长文本。 }
  TCaptureProvider = class(TInterfacedObject, TLLMProvider)
  private
    FMu: INativeMutex;
    FCalls: TCallArray;
  public
    constructor Create;
    procedure SetAPIKey(const Key: string);
    procedure SetBaseURL(const URL: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    function CallCount: Integer;
    function MessageCount(ACall: Integer): Integer;
    function RoleOf(ACall, AMsg: Integer): TMessageRole;
    function TextOf(ACall, AMsg: Integer): string;
    function HasSystem(ACall: Integer): Boolean;
    function SystemTextOf(ACall: Integer): string;
  end;

var
  T: TTestSuite;

{ ── 测试夹具 ── }

function NewWorkDir(const AName: string): string;
begin
  Result := PathJoin(GetTempDir,
    'code888-t21-' + AName + '-' + IntToStr(GetTickCount64));
  RemoveAll(Result);
  ForceDirectories(Result);
end;

function Join(const ABase, ARel: string): string;
begin
  Result := PathJoin(ABase, ARel);
end;

function MakeDirs(const ABase: string;
  const ARels: array of string): string;
var
  I: Integer;
  LPath: string;
begin
  Result := ABase;
  for I := 0 to High(ARels) do
  begin
    LPath := PathJoin(ABase, ARels[I]);
    ForceDirectories(LPath);
  end;
end;

function RepeatedText(const AChunk: string; ACount: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to ACount do
    Result := Result + AChunk;
end;

function EnabledSettings(AMaxBytes: Int64): TContextPromptSettings;
begin
  Result.Enabled := True;
  Result.MaxBytes := AMaxBytes;
end;

function DisabledSettings: TContextPromptSettings;
begin
  Result.Enabled := False;
  Result.MaxBytes := kContextMaxBytesDefault;
end;

function MsgText(const AMsg: TMessage): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(AMsg.Parts) do
    if AMsg.Parts[I].Kind = pkText then
      Result := Result + AMsg.Parts[I].Text;
end;

{ ── TCaptureProvider ── }

constructor TCaptureProvider.Create;
begin
  inherited Create;
  FMu := Mutex;
end;

procedure TCaptureProvider.SetAPIKey(const Key: string);
begin
end;

procedure TCaptureProvider.SetBaseURL(const URL: string);
begin
end;

function TCaptureProvider.APIKey: string;
begin
  Result := '';
end;

procedure TCaptureProvider.SetKeyEnvName(const AName: string);
begin
end;

function TCaptureProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

function TCaptureProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  LIdx, I: Integer;
  LDeltas: specialize TArray<TStreamDelta>;
begin
  FMu.Acquire;
  try
    LIdx := Length(FCalls);
    SetLength(FCalls, LIdx + 1);
    SetLength(FCalls[LIdx], Length(Messages));
    for I := 0 to High(Messages) do
      FCalls[LIdx][I] := Messages[I];
  finally
    FMu.Release;
  end;
  SetLength(LDeltas, 2);
  LDeltas[0] := EmptyStreamDelta;
  LDeltas[0].Kind := sdkTextDelta;
  LDeltas[0].Text := 'ok';
  LDeltas[1] := EmptyStreamDelta;
  LDeltas[1].Kind := sdkMessageEnd;
  LDeltas[1].FinishReason := frStop;
  LDeltas[1].Done := True;
  Result := TBufferedCompletion.Create(LDeltas);
end;

function TCaptureProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

function TCaptureProvider.CallCount: Integer;
begin
  FMu.Acquire;
  try
    Result := Length(FCalls);
  finally
    FMu.Release;
  end;
end;

function TCaptureProvider.MessageCount(ACall: Integer): Integer;
begin
  FMu.Acquire;
  try
    if (ACall < 0) or (ACall > High(FCalls)) then
      Exit(0);
    Result := Length(FCalls[ACall]);
  finally
    FMu.Release;
  end;
end;

function TCaptureProvider.RoleOf(ACall, AMsg: Integer): TMessageRole;
begin
  FMu.Acquire;
  try
    if (ACall < 0) or (ACall > High(FCalls)) or
      (AMsg < 0) or (AMsg > High(FCalls[ACall])) then
      Exit(mrUser);
    Result := FCalls[ACall][AMsg].Role;
  finally
    FMu.Release;
  end;
end;

function TCaptureProvider.TextOf(ACall, AMsg: Integer): string;
begin
  FMu.Acquire;
  try
    if (ACall < 0) or (ACall > High(FCalls)) or
      (AMsg < 0) or (AMsg > High(FCalls[ACall])) then
      Exit('');
    Result := MsgText(FCalls[ACall][AMsg]);
  finally
    FMu.Release;
  end;
end;

function TCaptureProvider.HasSystem(ACall: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to MessageCount(ACall) - 1 do
    if RoleOf(ACall, I) = mrSystem then
      Exit(True);
end;

function TCaptureProvider.SystemTextOf(ACall: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to MessageCount(ACall) - 1 do
    if RoleOf(ACall, I) = mrSystem then
      Exit(TextOf(ACall, I));
end;

{ ── 纯装配门测 ── }

procedure TestBasePromptDeterministic;
var
  A, B: string;
begin
  A := ContextBasePrompt;
  B := ContextBasePrompt;
  CheckEqual(A, B, 'base prompt byte-stable');
  CheckTrue(Length(A) > 300, 'base prompt non-trivial: ' + IntToStr(Length(A)));
  CheckTrue(Pos('code888', A) > 0, 'base prompt names runtime');
  CheckTrue(Pos('Safety:', A) > 0, 'base prompt has safety section');
  CheckTrue(Pos('Operating principles:', A) > 0, 'base prompt has principles');
end;

procedure TestInstructionDirsChain;
var
  LRoot: string;
  LDirs: TStringArray;
begin
  LRoot := NewWorkDir('dirs');
  try
    MakeDirs(LRoot, ['a', 'a/b']);
    LDirs := ContextInstructionDirs(LRoot, Join(LRoot, 'a/b'));
    CheckEqual(Int64(3), Int64(Length(LDirs)), 'root + a + a/b');
    CheckEqual(PathNormalize(LRoot), LDirs[0], 'dir[0] = root');
    CheckEqual(PathNormalize(Join(LRoot, 'a')), LDirs[1], 'dir[1] = a');
    CheckEqual(PathNormalize(Join(LRoot, 'a/b')), LDirs[2], 'dir[2] = a/b');

    CheckEqual(Int64(1), Int64(Length(ContextInstructionDirs(LRoot, LRoot))),
      'cwd = root → root only');
    CheckEqual(Int64(1),
      Int64(Length(ContextInstructionDirs(LRoot, PathDir(LRoot)))),
      'cwd above root → root only');
  finally
    RemoveAll(LRoot);
  end;
end;

procedure TestRootToCwdAssembly;
var
  LRoot: string;
  LAsm: TContextAssembly;
  LBase: string;
begin
  LRoot := NewWorkDir('chain');
  try
    WriteFileText(Join(LRoot, 'AGENTS.md'), 'ROOT-RULE');
    MakeDirs(LRoot, ['sub', 'sub/deep']);
    WriteFileText(Join(LRoot, 'sub/AGENTS.md'), 'SUB-RULE');
    WriteFileText(Join(LRoot, 'sub/deep/AGENTS.md'), 'DEEP-RULE');

    LAsm := AssembleSystemText(LRoot, Join(LRoot, 'sub/deep'),
      EnabledSettings(kContextMaxBytesDefault));
    CheckEqual(Int64(3), Int64(Length(LAsm.Files)), 'three instruction files');
    CheckEqual(PathNormalize(Join(LRoot, 'AGENTS.md')), LAsm.Files[0],
      'files[0] = root');
    CheckEqual(PathNormalize(Join(LRoot, 'sub/AGENTS.md')), LAsm.Files[1],
      'files[1] = sub');
    CheckEqual(PathNormalize(Join(LRoot, 'sub/deep/AGENTS.md')), LAsm.Files[2],
      'files[2] = sub/deep');
    CheckTrue(Pos('ROOT-RULE', LAsm.Text) > 0, 'root rule present');
    CheckTrue(Pos('SUB-RULE', LAsm.Text) > 0, 'sub rule present');
    CheckTrue(Pos('DEEP-RULE', LAsm.Text) > 0, 'deep rule present');
    CheckTrue(Pos('ROOT-RULE', LAsm.Text) < Pos('SUB-RULE', LAsm.Text),
      'root before sub');
    CheckTrue(Pos('SUB-RULE', LAsm.Text) < Pos('DEEP-RULE', LAsm.Text),
      'sub before deep');
    LBase := ContextBasePrompt;
    CheckEqual(LBase, Copy(LAsm.Text, 1, Length(LBase)),
      'text starts with stable base prompt');
    CheckTrue(Pos('Later files take precedence', LAsm.Text) > 0,
      'precedence note present');
    CheckFalse(LAsm.Truncated, 'well under budget not truncated');
    CheckTrue(LAsm.ProjectBytes > 0, 'project bytes counted');
    CheckEqual(Int64(Length(LAsm.Text) - Length(LBase) - 2),
      LAsm.ProjectBytes, 'project bytes exclude base + separator');

    { 缺文件层只跳过，不打断链 }
    RemoveAll(Join(LRoot, 'sub/AGENTS.md'));
    LAsm := AssembleSystemText(LRoot, Join(LRoot, 'sub/deep'),
      EnabledSettings(kContextMaxBytesDefault));
    CheckEqual(Int64(2), Int64(Length(LAsm.Files)), 'missing middle skipped');
    CheckFalse(Pos('SUB-RULE', LAsm.Text) > 0, 'removed sub rule gone');
  finally
    RemoveAll(LRoot);
  end;
end;

procedure TestOverridePrecedence;
var
  LRoot: string;
  LAsm: TContextAssembly;
begin
  LRoot := NewWorkDir('override');
  try
    WriteFileText(Join(LRoot, 'AGENTS.md'), 'LEGACY-RULE');
    WriteFileText(Join(LRoot, 'CODE888.override.md'), 'OVERRIDE-RULE');
    LAsm := AssembleSystemText(LRoot, LRoot,
      EnabledSettings(kContextMaxBytesDefault));
    CheckEqual(Int64(1), Int64(Length(LAsm.Files)), 'override replaces agents');
    CheckTrue(Pos('OVERRIDE-RULE', LAsm.Text) > 0, 'override content present');
    CheckTrue(Pos('LEGACY-RULE', LAsm.Text) = 0, 'agents content suppressed');
    CheckTrue(Pos('CODE888.override.md', LAsm.Files[0]) > 0,
      'override path recorded');

    { 空 override 也是显式覆盖：不再读取同目录 AGENTS.md }
    WriteFileText(Join(LRoot, 'CODE888.override.md'), '');
    LAsm := AssembleSystemText(LRoot, LRoot,
      EnabledSettings(kContextMaxBytesDefault));
    CheckEqual(Int64(1), Int64(Length(LAsm.Files)), 'empty override still wins');
    CheckTrue(Pos('LEGACY-RULE', LAsm.Text) = 0, 'agents suppressed by empty override');
  finally
    RemoveAll(LRoot);
  end;
end;

procedure TestAboveRootStopsAtRoot;
var
  LRoot: string;
  LAsm: TContextAssembly;
begin
  LRoot := NewWorkDir('above');
  try
    WriteFileText(Join(LRoot, 'AGENTS.md'), 'ABOVE-ROOT-RULE');
    LAsm := AssembleSystemText(LRoot, PathDir(LRoot),
      EnabledSettings(kContextMaxBytesDefault));
    CheckEqual(Int64(1), Int64(Length(LAsm.Files)), 'cwd above root → root only');
    CheckTrue(Pos('ABOVE-ROOT-RULE', LAsm.Text) > 0, 'root rule loaded');
  finally
    RemoveAll(LRoot);
  end;
end;

procedure TestDisabledZeroInjection;
var
  LRoot: string;
  LAsm: TContextAssembly;
begin
  LRoot := NewWorkDir('off');
  try
    WriteFileText(Join(LRoot, 'AGENTS.md'), 'SHOULD-NOT-APPEAR');
    LAsm := AssembleSystemText(LRoot, LRoot, DisabledSettings);
    CheckEqual('', LAsm.Text, 'disabled → empty text');
    CheckEqual(Int64(0), Int64(Length(LAsm.Files)), 'disabled → no files');
    CheckEqual(Int64(0), LAsm.ProjectBytes, 'disabled → zero bytes');
    CheckFalse(LAsm.Truncated, 'disabled → not truncated');
  finally
    RemoveAll(LRoot);
  end;
end;

procedure TestBudgetTruncation;
var
  LRoot: string;
  LAsm: TContextAssembly;
  LBase, LMarker: string;
begin
  LRoot := NewWorkDir('budget');
  try
    WriteFileText(Join(LRoot, 'AGENTS.md'), RepeatedText('0123456789', 400));
    LAsm := AssembleSystemText(LRoot, LRoot, EnabledSettings(512));
    CheckTrue(LAsm.Truncated, 'over budget flagged');
    CheckEqual(Int64(512), LAsm.ProjectBytes, 'project bytes clamped to budget');
    LBase := ContextBasePrompt;
    CheckEqual(Int64(Length(LAsm.Text) - Length(LBase) - 2),
      LAsm.ProjectBytes, 'budget includes project text only');
    LMarker := '[code888: project instructions truncated to 512 bytes by ' +
      'context.max_bytes]';
    CheckTrue(Pos(LMarker, LAsm.Text) > 0, 'explicit truncation marker');
    CheckTrue(UTF8ValidString(LAsm.Text), 'budget truncation keeps UTF-8 valid');
    CheckTrue(Pos(RepeatedText('0123456789', 400), LAsm.Text) = 0,
      'full oversized content not present');

    { 多字节边界：裁剪落在码点中间也必须保持合法 UTF-8 }
    WriteFileText(Join(LRoot, 'AGENTS.md'), RepeatedText('项目规则。', 200));
    LAsm := AssembleSystemText(LRoot, LRoot, EnabledSettings(512));
    CheckTrue(LAsm.Truncated, 'multibyte over budget flagged');
    CheckTrue(UTF8ValidString(LAsm.Text), 'multibyte truncation keeps UTF-8 valid');
    CheckTrue(Pos(LMarker, LAsm.Text) > 0, 'multibyte marker present');

    { 0 = 不限：不裁剪，但仍受单文件硬帽保护（此处远低于硬帽） }
    WriteFileText(Join(LRoot, 'AGENTS.md'), RepeatedText('0123456789', 400));
    LAsm := AssembleSystemText(LRoot, LRoot, EnabledSettings(0));
    CheckFalse(LAsm.Truncated, 'zero budget = unlimited');
    CheckTrue(Pos(RepeatedText('0123456789', 400), LAsm.Text) > 0,
      'unlimited loads full content');
  finally
    RemoveAll(LRoot);
  end;
end;

procedure TestCacheStatsAndInvalidation;
var
  LRoot, LFirst: string;
  LCache: TContextPromptCache;
  LAsm: TContextAssembly;
  LStart: UInt64;
  I: Integer;
begin
  LRoot := NewWorkDir('cache');
  LCache := TContextPromptCache.Create;
  try
    WriteFileText(Join(LRoot, 'AGENTS.md'), 'CACHE-V1');
    LAsm := LCache.Resolve(LRoot, LRoot, EnabledSettings(kContextMaxBytesDefault));
    LFirst := LAsm.Text;
    CheckTrue(Pos('CACHE-V1', LFirst) > 0, 'first resolve reads file');
    LAsm := LCache.Resolve(LRoot, LRoot, EnabledSettings(kContextMaxBytesDefault));
    CheckEqual(LFirst, LAsm.Text, 'cache hit returns byte-identical text');

    { 内容 + 大小变化（mtime/size 指纹）→ 重建 }
    MsSleep(20);
    WriteFileText(Join(LRoot, 'AGENTS.md'), 'CACHE-V2-LONGER');
    LAsm := LCache.Resolve(LRoot, LRoot, EnabledSettings(kContextMaxBytesDefault));
    CheckTrue(Pos('CACHE-V2-LONGER', LAsm.Text) > 0, 'rebuild on file change');
    CheckTrue(Pos('CACHE-V1', LAsm.Text) = 0, 'stale content dropped');

    { 设置变化 → 重建；关闭 → 零注入；恢复 → 重新装配 }
    LAsm := LCache.Resolve(LRoot, LRoot, DisabledSettings);
    CheckEqual('', LAsm.Text, 'settings change to off clears output');
    LAsm := LCache.Resolve(LRoot, LRoot, EnabledSettings(kContextMaxBytesDefault));
    CheckTrue(Pos('CACHE-V2-LONGER', LAsm.Text) > 0, 're-enabled reassembles');

    { 命中成本：500 次 ≤ 250ms（≤0.5ms/次）；命中路径只 stat 不读盘 }
    LStart := GetTickCount64;
    for I := 1 to 500 do
      LAsm := LCache.Resolve(LRoot, LRoot,
        EnabledSettings(kContextMaxBytesDefault));
    CheckTrue(GetTickCount64 - LStart <= 250,
      'cache hit <=0.5ms avg (' + IntToStr(GetTickCount64 - LStart) +
      'ms / 500)');
    CheckTrue(Pos('CACHE-V2-LONGER', LAsm.Text) > 0, 'hit text stable');

    { Invalidate 后仍能重建 }
    WriteFileText(Join(LRoot, 'AGENTS.md'), 'CACHE-V3');
    LCache.Invalidate;
    LAsm := LCache.Resolve(LRoot, LRoot, EnabledSettings(kContextMaxBytesDefault));
    CheckTrue(Pos('CACHE-V3', LAsm.Text) > 0, 'invalidate forces rebuild');
  finally
    LCache.Free;
    RemoveAll(LRoot);
  end;
end;

procedure TestAssemblyLatency;
var
  LRoot: string;
  LStart: UInt64;
  LAsm: TContextAssembly;
  I: Integer;
begin
  LRoot := NewWorkDir('perf');
  try
    WriteFileText(Join(LRoot, 'AGENTS.md'), RepeatedText('root-rule ', 200));
    MakeDirs(LRoot, ['a', 'a/b']);
    WriteFileText(Join(LRoot, 'a/AGENTS.md'), RepeatedText('a-rule ', 200));
    WriteFileText(Join(LRoot, 'a/b/AGENTS.md'), RepeatedText('b-rule ', 200));
    { 预热一次，排除首次编译路径/页缓存噪声 }
    LAsm := AssembleSystemText(LRoot, Join(LRoot, 'a/b'),
      EnabledSettings(kContextMaxBytesDefault));
    LStart := GetTickCount64;
    for I := 1 to 50 do
      LAsm := AssembleSystemText(LRoot, Join(LRoot, 'a/b'),
        EnabledSettings(kContextMaxBytesDefault));
    CheckTrue(GetTickCount64 - LStart <= 250,
      'assembly <=5ms avg (' + IntToStr(GetTickCount64 - LStart) +
      'ms / 50)');
    CheckEqual(Int64(3), Int64(Length(LAsm.Files)), 'perf fixture loads 3 files');
  finally
    RemoveAll(LRoot);
  end;
end;

{ ── 真实发货：runtime 请求宿主注入 ── }

procedure SetupCapture(const ARoot, AConfigText: string;
  out Sess: TSession; out Rt: TRuntime; out Prov: TCaptureProvider);
var
  Cfg: TConfig;
  CfgPath: string;
begin
  Prov := TCaptureProvider.Create;
  Sess := TSession.Create('t21-e2e', ARoot);
  Rt := TRuntime.Create;
  Rt.BindSession(Sess, False);
  { provider 由 runtime 的接口字段持有：调用方只释放 Rt/Sess，不 Free Prov }
  Rt.SetProvider(Prov);
  if AConfigText <> '' then
  begin
    CfgPath := Join(ARoot, 't21.toml');
    WriteFileText(CfgPath, AConfigText);
    Cfg := TConfig.Create(CfgPath);
    try
      Rt.Assembly.ApplyConfig(Cfg);
    finally
      Cfg.Free;
    end;
  end;
end;

procedure TestRuntimeInjectsSystemText;
var
  LRoot, LExpected: string;
  Sess: TSession;
  Rt: TRuntime;
  Prov: TCaptureProvider;
begin
  LRoot := NewWorkDir('e2e');
  try
    WriteFileText(Join(LRoot, 'AGENTS.md'), 'E2E-ROOT-RULE');
    SetupCapture(LRoot, '', Sess, Rt, Prov);
    try
      Rt.RunTurnText('hello');
      CheckEqual(Int64(1), Int64(Prov.CallCount), 'one provider call');
      CheckEqual(Int64(2), Int64(Prov.MessageCount(0)),
        'system message prepended to user message');
      CheckEqual(Ord(mrSystem), Ord(Prov.RoleOf(0, 0)), 'first message is system');
      CheckEqual(Ord(mrUser), Ord(Prov.RoleOf(0, 1)), 'user message follows');
      { cwd（仓库根）在 session 根之外 → 只取会话根一层，单源可比 }
      LExpected := AssembleSystemText(LRoot, GetCurrentDir,
        DefaultContextPromptSettings).Text;
      CheckTrue(Pos('E2E-ROOT-RULE', LExpected) > 0, 'fixture rule assembled');
      CheckEqual(LExpected, Prov.SystemTextOf(0),
        'runtime system text == assembler single source');
      CheckEqual('hello', Prov.TextOf(0, 1), 'user text untouched');
    finally
      Rt.Free;
      Sess.Free;
    end;
  finally
    RemoveAll(LRoot);
  end;
end;

procedure TestRuntimeConfigDisablesInjection;
var
  LRoot: string;
  Sess: TSession;
  Rt: TRuntime;
  Prov: TCaptureProvider;
begin
  LRoot := NewWorkDir('e2e-off');
  try
    WriteFileText(Join(LRoot, 'AGENTS.md'), 'DISABLED-RULE');
    SetupCapture(LRoot,
      '[context]' + #10 + 'project_instructions = false' + #10, Sess, Rt, Prov);
    try
      Rt.RunTurnText('hello');
      CheckEqual(Int64(1), Int64(Prov.CallCount), 'one provider call');
      CheckFalse(Prov.HasSystem(0), 'no system message when disabled');
      CheckEqual(Int64(1), Int64(Prov.MessageCount(0)), 'user message only');
      CheckEqual(Ord(mrUser), Ord(Prov.RoleOf(0, 0)), 'user is first');
      CheckEqual('hello', Prov.TextOf(0, 0), 'user text intact');
    finally
      Rt.Free;
      Sess.Free;
    end;
  finally
    RemoveAll(LRoot);
  end;
end;

procedure TestRuntimeConfigBudget;
var
  LRoot, LSystem: string;
  Sess: TSession;
  Rt: TRuntime;
  Prov: TCaptureProvider;
begin
  LRoot := NewWorkDir('e2e-budget');
  try
    WriteFileText(Join(LRoot, 'AGENTS.md'), RepeatedText('0123456789', 400));
    SetupCapture(LRoot,
      '[context]' + #10 + 'max_bytes = 512' + #10, Sess, Rt, Prov);
    try
      Rt.RunTurnText('hello');
      CheckEqual(Int64(1), Int64(Prov.CallCount), 'one provider call');
      CheckTrue(Prov.HasSystem(0), 'system message present');
      LSystem := Prov.SystemTextOf(0);
      CheckTrue(Pos('[code888: project instructions truncated to 512 bytes ' +
        'by context.max_bytes]', LSystem) > 0,
        'runtime budget marker present');
      CheckTrue(UTF8ValidString(LSystem), 'runtime system text UTF-8 valid');
    finally
      Rt.Free;
      Sess.Free;
    end;
  finally
    RemoveAll(LRoot);
  end;
end;

procedure TestRuntimeReinjectsEveryTurn;
var
  LRoot, LExpected: string;
  Sess: TSession;
  Rt: TRuntime;
  Prov: TCaptureProvider;
begin
  LRoot := NewWorkDir('e2e-turns');
  try
    WriteFileText(Join(LRoot, 'AGENTS.md'), 'TURN-RULE');
    SetupCapture(LRoot, '', Sess, Rt, Prov);
    try
      Rt.RunTurnText('first');
      Rt.RunTurnText('second');
      CheckEqual(Int64(2), Int64(Prov.CallCount), 'two turns -> two calls');
      CheckTrue(Prov.HasSystem(0), 'turn 1 system');
      CheckTrue(Prov.HasSystem(1), 'turn 2 system');
      LExpected := AssembleSystemText(LRoot, GetCurrentDir,
        DefaultContextPromptSettings).Text;
      CheckEqual(LExpected, Prov.SystemTextOf(0), 'turn 1 text single-source');
      CheckEqual(LExpected, Prov.SystemTextOf(1), 'turn 2 text single-source');
    finally
      Rt.Free;
      Sess.Free;
    end;
  finally
    RemoveAll(LRoot);
  end;
end;

procedure TestSnapshotAndReinject;
var
  LRoot: string;
  LCache: TContextPromptCache;
  LAsm: TContextAssembly;
  Snap, Snap2, Re: TContextSnapshot;
begin
  LRoot := NewWorkDir('snapshot');
  try
    WriteFileText(Join(LRoot, 'AGENTS.md'), 'SNAPSHOT-RULE');
    LCache := TContextPromptCache.Create;
    try
      LAsm := LCache.Resolve(LRoot, LRoot, EnabledSettings(kContextMaxBytesDefault));
      Snap := LCache.Snapshot;
      CheckEqual(LAsm.Text, Snap.Text, 'snapshot text matches assembly');
      CheckTrue(Snap.SourceHash <> '', 'snapshot source hash non-empty');
      CheckEqual(Int64(kContextMaxBytesDefault), Snap.MaxBytes, 'snapshot budget');
      CheckEqual(0, Snap.Epoch, 'initial epoch 0');
      { 无变更二次请求：字节与 hash 相同（epoch 不变）。 }
      LCache.Resolve(LRoot, LRoot, EnabledSettings(kContextMaxBytesDefault));
      Snap2 := LCache.Snapshot;
      CheckEqual(Snap.Text, Snap2.Text, 'same request bytes');
      CheckEqual(Snap.SourceHash, Snap2.SourceHash, 'same source hash');
      CheckEqual(Snap.Epoch, Snap2.Epoch, 'same epoch on cache hit');
      { 失效 → epoch+1；重注入 → epoch+1 且 text/hash 不变。 }
      LCache.Invalidate;
      Re := LCache.ReinjectAfterCompaction;
      CheckTrue(Re.Epoch > Snap.Epoch, 'reinject bumps epoch');
      CheckEqual(Snap.Text, Re.Text, 'reinject keeps text');
      CheckEqual(Snap.SourceHash, Re.SourceHash, 'reinject keeps hash');
      LCache.Resolve(LRoot, LRoot, EnabledSettings(kContextMaxBytesDefault));
      Snap := LCache.Snapshot;
      CheckTrue(Snap.Epoch >= Re.Epoch, 'resolve after invalidate keeps epoch');
      { 内容变化 → hash 变化。 }
      MsSleep(20);
      WriteFileText(Join(LRoot, 'AGENTS.md'), 'SNAPSHOT-RULE-V2');
      LCache.Resolve(LRoot, LRoot, EnabledSettings(kContextMaxBytesDefault));
      Snap2 := LCache.Snapshot;
      CheckTrue(Snap2.SourceHash <> Snap.SourceHash, 'content change hash');
      { 关闭 → 空快照。 }
      LCache.Resolve(LRoot, LRoot, DisabledSettings);
      Snap := LCache.Snapshot;
      CheckEqual('', Snap.Text, 'disabled snapshot empty');
      CheckTrue(Snap.SourceHash <> '', 'disabled snapshot still hashed');
    finally
      LCache.Free;
    end;
  finally
    RemoveAll(LRoot);
  end;
end;

begin
  T := TTestSuite.Create('context-prompt');
  T.Test('base prompt deterministic', @TestBasePromptDeterministic);
  T.Test('instruction dirs root->cwd', @TestInstructionDirsChain);
  T.Test('root->cwd assembly order', @TestRootToCwdAssembly);
  T.Test('override precedence', @TestOverridePrecedence);
  T.Test('above root stops at root', @TestAboveRootStopsAtRoot);
  T.Test('disabled zero injection', @TestDisabledZeroInjection);
  T.Test('budget truncation marker', @TestBudgetTruncation);
  T.Test('cache stat invalidation + hit cost', @TestCacheStatsAndInvalidation);
  T.Test('assembly latency <=5ms', @TestAssemblyLatency);
  T.Test('runtime injects system text', @TestRuntimeInjectsSystemText);
  T.Test('runtime config disables injection', @TestRuntimeConfigDisablesInjection);
  T.Test('runtime config budget', @TestRuntimeConfigBudget);
  T.Test('runtime reinjects every turn', @TestRuntimeReinjectsEveryTurn);
  T.Test('F06b snapshot/hash/epoch/reinject', @TestSnapshotAndReinject);
  if not T.Run then
    Halt(1);
end.
