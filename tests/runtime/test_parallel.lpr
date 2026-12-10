program test_parallel;

{**
 * T-22 批内并行 wave 门测（runtime.turn + runtime.turn.filelane）。
 * 纯规划：能力 × 资源键（路径/通道/全局帽）× 批内序拓扑分层。
 * 真实发货：TTurnRunner.ExecuteBatch → 池 worker → lane/配额；
 *   - 三只读声明 Parallel 同批墙钟 ≈ 最慢单体（对照串行基线）；
 *   - 读写混合批写独占（区间不重叠 + 批内序结果）；
 *   - 同路径两写串行；
 *   - 同一脚本两次运行事件序列逐字一致（events 顺序确定）。
 * 对照 codex（batch 并行工具）+ opencode（tool 并发预算）+ grok（顺序提交）。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.path,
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
  code888.protocol.types,
  code888.session,
  code888.provider,
  code888.runtime,
  code888.runtime.sched,
  code888.runtime.turn,
  code888.runtime.turn.filelane,
  code888.tools,
  code888.tools.base,
  code888.tools.registry,
  code888.tools.patch,
  code888.tools.fs,
  code888.tools.flock,
  code888.workspace.permission;

var
  T: TTestSuite;

{ ── 探针记录面（worker 线程只写本记录数组，锁内追加；断言在 turn 后） ── }
type
  TProbeSpan = record
    Key: string;
    StartMs: Int64;
    EndMs: Int64;
  end;

var
  ProbeMu: INativeMutex;
  ProbeSpans: array of TProbeSpan;
  ProbeSleepMs: Integer;

procedure ProbeReset(ASleepMs: Integer);
begin
  ProbeMu.Acquire;
  try
    ProbeSpans := nil;
    ProbeSleepMs := ASleepMs;
  finally
    ProbeMu.Release;
  end;
end;

function NowMs: Int64; inline;
begin
  Result := Int64(GetTickCount64);
end;

function ProbeRun(const AKey, AText: string;
  out AResult: TToolResult): Boolean;
var
  LStart, LEnd, LIdx: Int64;
begin
  LStart := NowMs;
  if ProbeSleepMs > 0 then
    MsSleep(ProbeSleepMs);
  LEnd := NowMs;
  ProbeMu.Acquire;
  try
    LIdx := Length(ProbeSpans);
    SetLength(ProbeSpans, LIdx + 1);
    ProbeSpans[LIdx].Key := AKey;
    ProbeSpans[LIdx].StartMs := LStart;
    ProbeSpans[LIdx].EndMs := LEnd;
  finally
    ProbeMu.Release;
  end;
  AResult := MakeToolResultOkText('', AText);
  Result := True;
end;

function ProbeSpanOf(const AKey: string; out AStart, AEnd: Int64): Boolean;
var
  I: Integer;
begin
  Result := False;
  AStart := 0;
  AEnd := 0;
  ProbeMu.Acquire;
  try
    for I := 0 to High(ProbeSpans) do
      if ProbeSpans[I].Key = AKey then
      begin
        AStart := ProbeSpans[I].StartMs;
        AEnd := ProbeSpans[I].EndMs;
        Exit(True);
      end;
  finally
    ProbeMu.Release;
  end;
end;

function SpansOverlap(AStart1, AEnd1, AStart2, AEnd2: Int64): Boolean; inline;
begin
  Result := (AStart1 < AEnd2) and (AStart2 < AEnd1);
end;

function ProbeKeyOf(const AInput: TJsonValue): string;
var
  V: TJsonValue;
begin
  Result := '';
  if (not AInput.IsValid) or (AInput.Kind <> jnkObject) then
    Exit;
  V := AInput.ObjectGet('tag');
  if V.IsValid and (V.Kind = jnkString) then
    Result := Trim(V.AsStr.ToString);
end;

function ProbePathOf(const AInput: TJsonValue): string;
var
  V: TJsonValue;
begin
  Result := '';
  if (not AInput.IsValid) or (AInput.Kind <> jnkObject) then
    Exit;
  V := AInput.ObjectGet('path');
  if V.IsValid and (V.Kind = jnkString) then
    Result := Trim(V.AsStr.ToString);
end;

{ 三只读速度探针（名字不同 → 独立 spec；实现只记录固定键）。 }
function ToolSpeedA(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
begin
  Result := ProbeRun('A', 'res-A', AResult);
end;

function ToolSpeedB(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
begin
  Result := ProbeRun('B', 'res-B', AResult);
end;

function ToolSpeedC(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
begin
  Result := ProbeRun('C', 'res-C', AResult);
end;

{ 真实名探针：ReadFile/WriteFile 名触发 filelane 路径提取与读写锁模式，
  探针自身不落盘（只记录区间）。键取 tag，便于同批同路径两写区分。 }
function ToolReadNamed(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
begin
  Result := ProbeRun('r:' + ProbeKeyOf(AInput),
    'res-read:' + ProbePathOf(AInput), AResult);
end;

function ToolWriteNamed(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
begin
  Result := ProbeRun('w:' + ProbeKeyOf(AInput),
    'res-write:' + ProbePathOf(AInput), AResult);
end;

function CapOf(AParallel, AReadOnly: Boolean): TToolCapabilities;
begin
  Result := DefaultToolCapabilities;
  Result.Parallel := AParallel;
  Result.IsReadOnly := AReadOnly;
  Result.Idempotent := True;
  Result.NeedsConfirm := False;
  Result.Streamable := False;
end;

function PathSchema: TOwnedJson;
begin
  Result := TOwnedJson('{"type":"object","properties":' +
    '{"path":{"type":"string"}}}');
end;

procedure RegisterSpeedTools(AParallel: Boolean; const APrefix: string);
var
  Cap: TToolCapabilities;
  S: string;
begin
  Cap := CapOf(AParallel, True);
  S := APrefix + 'A';
  CheckTrue(RegisterToolCap(S, 'parallel speed probe a', PathSchema,
    pcRead, seFilesystem, @ToolSpeedA, Cap), 'register ' + S);
  S := APrefix + 'B';
  CheckTrue(RegisterToolCap(S, 'parallel speed probe b', PathSchema,
    pcRead, seFilesystem, @ToolSpeedB, Cap), 'register ' + S);
  S := APrefix + 'C';
  CheckTrue(RegisterToolCap(S, 'parallel speed probe c', PathSchema,
    pcRead, seFilesystem, @ToolSpeedC, Cap), 'register ' + S);
end;

procedure RegisterNamedTools;
begin
  CheckTrue(RegisterToolCap('ReadFile', 'parallel read probe',
    TOwnedJson('{"type":"object","properties":{"path":{"type":"string"},' +
      '"tag":{"type":"string"}}}'), pcRead, seFilesystem, @ToolReadNamed,
    CapOf(True, True)), 'register ReadFile probe');
  CheckTrue(RegisterToolCap('WriteFile', 'write probe',
    TOwnedJson('{"type":"object","properties":{"path":{"type":"string"},' +
      '"tag":{"type":"string"}}}'), pcWrite, seFilesystem, @ToolWriteNamed,
    CapOf(False, False)), 'register WriteFile probe');
end;

{ ── 脚本 provider：按步回放 delta（工具批 → 文本收尾） ── }
type
  TScriptProvider = class(TInterfacedObject, TLLMProvider)
  private
    FMu: INativeMutex;
    FSteps: array of TStreamDeltaArray;
    FCall: Integer;
  public
    constructor Create;
    procedure AddStep(const AD: TStreamDeltaArray);
    procedure SetAPIKey(const Key: string);
    procedure SetBaseURL(const URL: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

constructor TScriptProvider.Create;
begin
  inherited Create;
  FMu := Mutex;
end;

procedure TScriptProvider.AddStep(const AD: TStreamDeltaArray);
begin
  SetLength(FSteps, Length(FSteps) + 1);
  FSteps[High(FSteps)] := AD;
end;

procedure TScriptProvider.SetAPIKey(const Key: string);
begin
end;

procedure TScriptProvider.SetBaseURL(const URL: string);
begin
end;

function TScriptProvider.APIKey: string;
begin
  Result := '';
end;

procedure TScriptProvider.SetKeyEnvName(const AName: string);
begin
end;

function TScriptProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

function TScriptProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  LIdx: Integer;
  D: TStreamDeltaArray;
begin
  FMu.Acquire;
  try
    LIdx := FCall;
    Inc(FCall);
  finally
    FMu.Release;
  end;
  if LIdx > High(FSteps) then
    LIdx := High(FSteps);
  D := FSteps[LIdx];
  Result := TBufferedCompletion.Create(D);
end;

function TScriptProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

function ToolBatchDeltas(const AIds, ANames, AInputs: array of string
  ): TStreamDeltaArray;
var
  I, K: Integer;
begin
  Result := nil;
  if Length(AIds) = 0 then
    Exit;
  SetLength(Result, Length(AIds) * 2 + 1);
  K := 0;
  for I := 0 to High(AIds) do
  begin
    Result[K] := EmptyStreamDelta;
    Result[K].Kind := sdkToolUseStart;
    Result[K].ToolId := AIds[I];
    Result[K].ToolName := ANames[I];
    Result[K].ToolIndex := I;
    Inc(K);
    Result[K] := EmptyStreamDelta;
    Result[K].Kind := sdkToolUseEnd;
    Result[K].ToolId := AIds[I];
    Result[K].ToolInput := TOwnedJson(AInputs[I]);
    Result[K].ToolIndex := I;
    Inc(K);
  end;
  Result[K] := EmptyStreamDelta;
  Result[K].Kind := sdkMessageEnd;
  Result[K].FinishReason := frToolCalls;
  Result[K].Done := True;
end;

function TextDeltas(const AText: string): TStreamDeltaArray;
begin
  Result := nil;
  SetLength(Result, 2);
  Result[0] := EmptyStreamDelta;
  Result[0].Kind := sdkTextDelta;
  Result[0].Text := AText;
  Result[1] := EmptyStreamDelta;
  Result[1].Kind := sdkMessageEnd;
  Result[1].FinishReason := frStop;
  Result[1].Done := True;
end;

procedure SetupRuntime(Rt: TRuntime);
var
  PermCtx: TPermissionContext;
  ToolCtx: TToolContext;
begin
  Rt.SetTools(ListToolSpecs);
  PermCtx := DefaultPermissionContext;
  PermCtx.LogicalRoot := '/tmp';
  PermCtx.Trusted := True;
  Rt.Assembly.SetPermissionContext(PermCtx);
  ToolCtx := Default(TToolContext);
  ToolCtx.LogicalRoot := '/tmp';
  Rt.Assembly.SetToolContext(ToolCtx);
end;

function ToolResultTexts(const AMsg: TMessage): string;
var
  I: Integer;
  TRs: TToolResultArray;
begin
  Result := '';
  TRs := CollectToolResults(AMsg);
  for I := 0 to High(TRs) do
    Result := Result + '|' + TRs[I].Text;
end;

{ 工具消息按批内序回填：文本出现序即 parts 序。 }
function Ordered(const AText: string; const ANeedles: array of string): Boolean;
var
  I, Last, P: Integer;
begin
  Result := False;
  Last := 0;
  for I := 0 to High(ANeedles) do
  begin
    P := Pos(ANeedles[I], AText);
    if (P = 0) or (P <= Last) then
      Exit;
    Last := P;
  end;
  Result := True;
end;

function MakeItem(AParallel: Boolean; AChannel: TSchedChannel;
  const APath: string; AExclusive: Boolean): TToolWaveItem;
begin
  Result := Default(TToolWaveItem);
  Result.Parallel := AParallel;
  Result.Channel := AChannel;
  if APath <> '' then
  begin
    SetLength(Result.Paths, 1);
    Result.Paths[0] := APath;
  end;
  Result.Exclusive := AExclusive;
end;

{ ── 1. 纯规划：能力 × 通道帽 ── }
procedure TestWavePlanGroupsParallel;
var
  Items: array of TToolWaveItem;
  Waves: TToolWaveSpanArray;
begin
  SetLength(Items, 3);
  Items[0] := MakeItem(True, scFile, '', False);
  Items[1] := MakeItem(True, scFile, '', False);
  Items[2] := MakeItem(True, scFile, '', False);
  Waves := ToolWavePlan(Items, nil);
  CheckEqual(Int64(1), Int64(Length(Waves)), 'three parallel -> one wave');
  CheckEqual(Int64(0), Int64(Waves[0].First), 'wave first');
  CheckEqual(Int64(2), Int64(Waves[0].Last), 'wave last');
end;

{ ── 2. 纯规划：串行屏障 / 路径键 / 读读共享 ── }
procedure TestWavePlanBarriersAndPaths;
var
  Items: array of TToolWaveItem;
  Waves: TToolWaveSpanArray;
begin
  { 资源键是路径：同路径独占与任意成员冲突 → 分层 }
  SetLength(Items, 2);
  Items[0] := MakeItem(True, scFile, '/tmp/a', False);
  Items[1] := MakeItem(True, scFile, '/tmp/a', True);
  Waves := ToolWavePlan(Items, nil);
  CheckEqual(Int64(2), Int64(Length(Waves)), 'same-path exclusive splits');
  CheckEqual(Int64(1), Int64(Waves[1].First), 'exclusive own wave');

  { 不同路径可同 wave：写锁只覆盖本路径 }
  SetLength(Items, 2);
  Items[0] := MakeItem(True, scFile, '/tmp/a', True);
  Items[1] := MakeItem(True, scFile, '/tmp/b', False);
  Waves := ToolWavePlan(Items, nil);
  CheckEqual(Int64(1), Int64(Length(Waves)), 'different paths share wave');

  SetLength(Items, 2);
  Items[0] := MakeItem(True, scFile, '/tmp/a', False);
  Items[1] := MakeItem(True, scFile, '/tmp/a', False);
  Waves := ToolWavePlan(Items, nil);
  CheckEqual(Int64(1), Int64(Length(Waves)), 'read-read same path merges');

  { 未声明并行的调用是硬屏障（Exec/写等独占 lane 语义） }
  SetLength(Items, 3);
  Items[0] := MakeItem(True, scFile, '', False);
  Items[1] := MakeItem(False, scFile, '', False);
  Items[2] := MakeItem(True, scFile, '', False);
  Waves := ToolWavePlan(Items, nil);
  CheckEqual(Int64(3), Int64(Length(Waves)), 'non-parallel is a barrier');
  CheckEqual(Int64(1), Int64(Waves[1].First), 'barrier owns its wave');
  CheckEqual(Int64(2), Int64(Waves[2].First), 'following wave after barrier');
end;

{ ── 3. 纯规划：通道帽 8 / 全局帽 16 ── }
procedure TestWavePlanCaps;
var
  Items: array of TToolWaveItem;
  Waves: TToolWaveSpanArray;
  I: Integer;
begin
  SetLength(Items, 9);
  for I := 0 to High(Items) do
    Items[I] := MakeItem(True, scFile, '', False);
  Waves := ToolWavePlan(Items, nil);
  CheckEqual(Int64(2), Int64(Length(Waves)), 'file cap 8 -> two waves');
  CheckEqual(Int64(7), Int64(Waves[0].Last), 'first wave full');
  CheckEqual(Int64(8), Int64(Waves[1].First), 'extra call next wave');

  SetLength(Items, 16);
  for I := 0 to 7 do
    Items[I] := MakeItem(True, scFile, '', False);
  for I := 8 to 11 do
    Items[I] := MakeItem(True, scNet, '', False);
  for I := 12 to 13 do
    Items[I] := MakeItem(True, scMedia, '', False);
  for I := 14 to 15 do
    Items[I] := MakeItem(True, scMeta, '', False);
  Waves := ToolWavePlan(Items, nil);
  CheckEqual(Int64(1), Int64(Length(Waves)), '16 fits global cap');
  CheckEqual(Int64(15), Int64(Waves[0].Last), 'global cap wave last');

  SetLength(Items, 17);
  for I := 0 to 16 do
    Items[I] := MakeItem(True, scFile, '', False);
  Waves := ToolWavePlan(Items, nil);
  CheckEqual(Int64(3), Int64(Length(Waves)), 'file 9 + global 16 -> 3 waves');
  CheckEqual(Int64(7), Int64(Waves[0].Last), 'file cap first');
  CheckEqual(Int64(15), Int64(Waves[1].Last), 'global cap second');
  CheckEqual(Int64(16), Int64(Waves[2].First), 'remainder third');
end;

{ ── 4. 真实发货：三只读同批墙钟 ≈ 最慢单体（对照串行基线） ── }
function RunSpeedBatch(AParallel: Boolean; const APrefix: string): Int64;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptProvider;
  Ids, Names, Ins: TStringArray;
  LStart: Int64;
begin
  ProbeReset(100);
  ClearTools;
  RegisterSpeedTools(AParallel, APrefix);
  Sess := TSession.Create('t22-speed-' + APrefix, '/tmp');
  Rt := TRuntime.Create;
  try
    SetupRuntime(Rt);
    Rt.BindSession(Sess, False);
    Prov := TScriptProvider.Create;
    SetLength(Ids, 3);
    SetLength(Names, 3);
    SetLength(Ins, 3);
    Ids[0] := 'c1'; Ids[1] := 'c2'; Ids[2] := 'c3';
    Names[0] := APrefix + 'A';
    Names[1] := APrefix + 'B';
    Names[2] := APrefix + 'C';
    Ins[0] := '{"path":"/tmp/t22-noop-a"}';
    Ins[1] := '{"path":"/tmp/t22-noop-b"}';
    Ins[2] := '{"path":"/tmp/t22-noop-c"}';
    Prov.AddStep(ToolBatchDeltas(Ids, Names, Ins));
    Prov.AddStep(TextDeltas('speed done'));
    Rt.SetProvider(Prov);
    LStart := NowMs;
    Rt.RunTurnText('go speed');
    Result := NowMs - LStart;
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestTurnParallelWall;
var
  WallPar, WallSer, Slowest: Int64;
  SA, EA, SB, EB, SC, EC: Int64;
begin
  WallPar := RunSpeedBatch(True, 'Par');
  CheckTrue(ProbeSpanOf('A', SA, EA), 'parallel A ran');
  CheckTrue(ProbeSpanOf('B', SB, EB), 'parallel B ran');
  CheckTrue(ProbeSpanOf('C', SC, EC), 'parallel C ran');
  CheckTrue(SpansOverlap(SA, EA, SB, EB), 'A/B overlap');
  CheckTrue(SpansOverlap(SA, EA, SC, EC), 'A/C overlap');
  CheckTrue(SpansOverlap(SB, EB, SC, EC), 'B/C overlap');

  WallSer := RunSpeedBatch(False, 'Ser');
  CheckTrue(WallSer >= 240, 'serial baseline >= 3x100ms');
  CheckTrue(WallPar * 100 <= WallSer * 65,
    'parallel wall <= 65% serial (' + IntToStr(WallPar) + ' vs ' +
    IntToStr(WallSer) + ')');
  { Plan 性能线：N ≤ 通道运行位时批量墙钟 ≤ 单工具最慢 ×1.4。
    慢工具 = 三个 span 的最大实测时长（同批同构造）。 }
  Slowest := EA - SA;
  if EB - SB > Slowest then Slowest := EB - SB;
  if EC - SC > Slowest then Slowest := EC - SC;
  CheckTrue(WallPar * 10 <= Slowest * 14,
    'parallel wall <= 1.4x slowest (' + IntToStr(WallPar) + ' vs ' +
    IntToStr(Slowest) + ')');
  ClearTools;
end;

{ ── 4b. 纯规划开销：16 调用批 ≤2 ms/批（Plan 性能线） ── }
procedure TestWavePlanOverhead;
var
  Items: array of TToolWaveItem;
  I, K: Integer;
  Waves: TToolWaveSpanArray;
  T0, T1: Int64;
begin
  SetLength(Items, 16);
  for I := 0 to High(Items) do
    Items[I] := MakeItem(True, scFile, '/tmp/t22-plan-' + IntToStr(I), False);
  T0 := NowMs;
  for K := 1 to 1000 do
    Waves := ToolWavePlan(Items, nil);
  T1 := NowMs;
  CheckTrue(Length(Waves) > 0, 'overhead plan non-empty');
  { 1000 批累计 < 1000 ms 即 ≤1 ms/批（Plan 线 2 ms/批，留 2× 余量）；
    纯函数在实测中为微秒级，阈值只拦数量级回归，不随机器抖动翻红。 }
  CheckTrue(T1 - T0 < 1000,
    'wave plan <= 1ms/batch (' + IntToStr(T1 - T0) + 'ms/1000)');
end;

{ ── 5. 真实发货：读写混合批写独占 + 批内序 ── }
procedure TestTurnMixedReadWrite;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptProvider;
  Ids, Names, Ins, Needles: TStringArray;
  Msg: TMessage;
  Text: string;
  R1S, R1E, WS, WE, R2S, R2E: Int64;
begin
  ProbeReset(60);
  ClearTools;
  RegisterNamedTools;
  Sess := TSession.Create('t22-mixed', '/tmp');
  Rt := TRuntime.Create;
  try
    SetupRuntime(Rt);
    Rt.BindSession(Sess, False);
    Prov := TScriptProvider.Create;
    SetLength(Ids, 3);
    SetLength(Names, 3);
    SetLength(Ins, 3);
    Ids[0] := 'c1'; Ids[1] := 'c2'; Ids[2] := 'c3';
    Names[0] := 'ReadFile';
    Names[1] := 'WriteFile';
    Names[2] := 'ReadFile';
    Ins[0] := '{"path":"/tmp/t22-r1.txt","tag":"r1"}';
    Ins[1] := '{"path":"/tmp/t22-w1.txt","tag":"w1"}';
    Ins[2] := '{"path":"/tmp/t22-r2.txt","tag":"r2"}';
    Prov.AddStep(ToolBatchDeltas(Ids, Names, Ins));
    Prov.AddStep(TextDeltas('mixed done'));
    Rt.SetProvider(Prov);
    Rt.RunTurnText('go mixed');
    Msg := Sess.GetMessage(2);
    CheckEqual(Ord(mrTool), Ord(Msg.Role), 'tool msg');
    Text := ToolResultTexts(Msg);
    SetLength(Needles, 3);
    Needles[0] := 'res-read:/tmp/t22-r1.txt';
    Needles[1] := 'res-write:/tmp/t22-w1.txt';
    Needles[2] := 'res-read:/tmp/t22-r2.txt';
    CheckTrue(Ordered(Text, Needles), 'results in batch order: ' + Text);
  finally
    Rt.Free;
    Sess.Free;
  end;
  CheckTrue(ProbeSpanOf('r:r1', R1S, R1E), 'read1 span');
  CheckTrue(ProbeSpanOf('w:w1', WS, WE), 'write span');
  CheckTrue(ProbeSpanOf('r:r2', R2S, R2E), 'read2 span');
  CheckTrue(R1E <= WS, 'write starts after read1 ends');
  CheckTrue(WE <= R2S, 'read2 starts after write ends');
  CheckFalse(SpansOverlap(WS, WE, R1S, R1E), 'write does not overlap read1');
  CheckFalse(SpansOverlap(WS, WE, R2S, R2E), 'write does not overlap read2');
  ClearTools;
end;

{ ── 6. 真实发货：同路径两写串行（路径键 + 写独占） ── }
procedure TestTurnSamePathWrites;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptProvider;
  Ids, Names, Ins: TStringArray;
  W1S, W1E, W2S, W2E: Int64;
  Msg: TMessage;
  Text: string;
begin
  ProbeReset(40);
  ClearTools;
  RegisterNamedTools;
  Sess := TSession.Create('t22-samepath', '/tmp');
  Rt := TRuntime.Create;
  try
    SetupRuntime(Rt);
    Rt.BindSession(Sess, False);
    Prov := TScriptProvider.Create;
    SetLength(Ids, 2);
    SetLength(Names, 2);
    SetLength(Ins, 2);
    Ids[0] := 'c1'; Ids[1] := 'c2';
    Names[0] := 'WriteFile';
    Names[1] := 'WriteFile';
    Ins[0] := '{"path":"/tmp/t22-same.txt","tag":"w1"}';
    Ins[1] := '{"path":"/tmp/t22-same.txt","tag":"w2"}';
    Prov.AddStep(ToolBatchDeltas(Ids, Names, Ins));
    Prov.AddStep(TextDeltas('same done'));
    Rt.SetProvider(Prov);
    Rt.RunTurnText('go same');
    Msg := Sess.GetMessage(2);
    Text := ToolResultTexts(Msg);
    CheckTrue(Ordered(Text, ['res-write:/tmp/t22-same.txt']), 'write1 present');
  finally
    Rt.Free;
    Sess.Free;
  end;
  CheckTrue(ProbeSpanOf('w:w1', W1S, W1E), 'write1 span');
  CheckTrue(ProbeSpanOf('w:w2', W2S, W2E), 'write2 span');
  CheckFalse(SpansOverlap(W1S, W1E, W2S, W2E), 'same path writes never overlap');
  CheckTrue(W1E <= W2S, 'batch order preserved across writes');
  ClearTools;
end;

{ ── 7. 真实发货：同脚本两次运行事件序列逐字一致 ── }
var
  DetToolText: string;

function RunDetScript: TStringArray;
var
  Sess: TSession;
  Rt: TRuntime;
  Prov: TScriptProvider;
  Ids, Names, Ins: TStringArray;
  I: Integer;
begin
  DetToolText := '';
  ProbeReset(20);
  ClearTools;
  RegisterSpeedTools(True, 'Par');
  Sess := TSession.Create('t22-det', '/tmp');
  Rt := TRuntime.Create;
  try
    SetupRuntime(Rt);
    Rt.BindSession(Sess, False);
    Prov := TScriptProvider.Create;
    SetLength(Ids, 3);
    SetLength(Names, 3);
    SetLength(Ins, 3);
    Ids[0] := 'c1'; Ids[1] := 'c2'; Ids[2] := 'c3';
    Names[0] := 'ParA'; Names[1] := 'ParB'; Names[2] := 'ParC';
    Ins[0] := '{"path":"/tmp/t22-noop-a"}';
    Ins[1] := '{"path":"/tmp/t22-noop-b"}';
    Ins[2] := '{"path":"/tmp/t22-noop-c"}';
    Prov.AddStep(ToolBatchDeltas(Ids, Names, Ins));
    Prov.AddStep(TextDeltas('det done'));
    Rt.SetProvider(Prov);
    Rt.RunTurnText('go det');
    DetToolText := ToolResultTexts(Sess.GetMessage(2));
    SetLength(Result, Sess.EventCount);
    for I := 0 to Sess.EventCount - 1 do
      Result[I] := Sess.GetEvent(I).Source + '|' + Sess.GetEvent(I).Kind +
        '|' + string(Sess.GetEvent(I).Payload);
  finally
    Rt.Free;
    Sess.Free;
  end;
end;

procedure TestTurnEventOrderDeterministic;
var
  A, B: TStringArray;
  I: Integer;
  Same: Boolean;
begin
  A := RunDetScript;
  B := RunDetScript;
  CheckEqual(Int64(Length(A)), Int64(Length(B)), 'same event count');
  Same := True;
  for I := 0 to High(A) do
    if A[I] <> B[I] then
    begin
      Same := False;
      CheckEqual(A[I], B[I], 'event ' + IntToStr(I) + ' differs');
      Break;
    end;
  CheckTrue(Same, 'event sequence byte-stable across runs');
  { 三次并行调用的 tool_result 按批内序落 parts（事件负载内顺序同源）。 }
  CheckTrue(Ordered(DetToolText, ['res-A', 'res-B', 'res-C']),
    'parallel results in batch order: ' + DetToolText);
  ClearTools;
end;

{ 两个真实runtime共用生产工具注册表和路径表；只在Invoke边界暂停holder。 }
var
  LockHolderEntered, LockHolderRelease, LockContenderEntered, LockOtherRead: IEvent;
  LockInvokeError: Boolean;

type
  TLockCompetition = (lcSecond, lcDelete, lcAlias, lcRoots, lcReverse, lcCancel, lcRead, lcError);
  TLockTurnJob = record
    Rt: TRuntime;
    Done: IEvent;
    Error: string;
  end;
  PLockTurnJob = ^TLockTurnJob;

procedure LockTurnProc(AData: Pointer);
var
  J: PLockTurnJob;
begin
  J := PLockTurnJob(AData);
  try
    try
      J^.Rt.RunTurnText('apply real patch under shared path locks');
    except
      on E: Exception do J^.Error := E.Message;
    end;
  finally
    J^.Done.SetEvent;
  end;
end;

function LockPatchInvoke(const ACtx: TExecCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
begin
  if Pos('+holder'#10, GetStrField(AInput, 'patch')) > 0 then
  begin
    LockHolderEntered.SetEvent;
    LockHolderRelease.Wait;
  end
  else
  begin
    LockContenderEntered.SetEvent;
    if LockInvokeError then raise ECore.Create('patch lock invoke failure');
  end;
  Result := code888.tools.patch.ToolApplyPatch(ACtx, AInput, AResult);
end;

function LockReadInvoke(const ACtx: TExecCtx; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
begin
  if Pos('shared.txt', GetStrField(AInput, 'path')) > 0 then
    LockContenderEntered.SetEvent
  else LockOtherRead.SetEvent;
  Result := code888.tools.fs.ToolReadFile(ACtx, AInput, AResult);
end;

function LockPatchInput(const APatch: string): string;
var B: IJsonBuilder;
begin
  B := JsonBuilder;
  B.BeginObject;
  B.Key('patch'); B.Str(APatch);
  B.EndObject;
  Result := B.ToString;
end;

procedure SetupLockTurn(out ASess: TSession; out ARt: TRuntime;
  const AId, ARoot, APatch: string; ATbl: TPathLockTable);
var
  P: TScriptProvider;
  Perm: TPermissionContext;
  Ctx: TToolContext;
begin
  ASess := TSession.Create(AId, ARoot);
  ARt := TRuntime.Create;
  ARt.SetTools(ListToolSpecs);
  ARt.BindSession(ASess, False);
  P := TScriptProvider.Create;
  P.AddStep(ToolBatchDeltas(['patch-call'], [TOOL_APPLYPATCH], [LockPatchInput(APatch)]));
  P.AddStep(TextDeltas('patch finished'));
  ARt.SetProvider(P);
  Perm := DefaultPermissionContext;
  Perm.LogicalRoot := ARoot;
  Perm.Trusted := True;
  ARt.Assembly.SetPermissionContext(Perm);
  Ctx := Default(TToolContext);
  Ctx.LogicalRoot := ARoot;
  ARt.Assembly.SetToolContext(Ctx);
  ARt.SetPathLocks(ATbl);
end;

procedure RunPatchLockCompetition(AMode: TLockCompetition);
const
  HolderPatch = '--- /dev/null'#10'+++ b/holder.txt'#10'@@ -0,0 +1,1 @@'#10'+holder'#10 +
    '--- a/shared.txt'#10'+++ b/shared.txt'#10'@@ -1,1 +1,1 @@'#10'-one'#10'+two'#10;
var
  Root, Root2, Patch, Err, SharedPath: string;
  S1, S2: TSession;
  R1, R2: TRuntime;
  J1, J2: TLockTurnJob;
  Pool: IThreadPool;
  Tbl: TPathLockTable;
  Gate: TSchedGate;
  Reg: TToolRegistry;
  Spec: TToolSpec;
  Prov: TScriptProvider;
  Entries, Waiters, Running, Queued, Peak: Integer;
  Deadline: UInt64;
  Results: TToolResultArray;
begin
  Reg := nil;
  Root := TempDir('', 'code888-patch-lock-');
  Root2 := Root;
  R1 := nil; R2 := nil; S1 := nil; S2 := nil; Pool := nil;
  Tbl := TPathLockTable.Create;
  Gate := TSchedGate.Create(DefaultSchedLimits);
  LockHolderEntered := Event(True);
  LockHolderRelease := Event(True);
  LockContenderEntered := Event(True);
  LockOtherRead := Event(True);
  LockInvokeError := AMode = lcError;
  try
    Reg := RequireDefaultRegistry(Err);
    Reg.Clear;
    CheckTrue(RegisterPhase3ToolsTo(Reg), 'production tools registered');
    CheckTrue(RequireToolSpec(Reg, TOOL_APPLYPATCH, Spec, Err), 'production patch spec');
    CheckTrue(Reg.RegisterExecInvoke(Spec.Name, Spec.Description, Spec.Input,
      Spec.Class_, Spec.SideEffect, @LockPatchInvoke, Spec.Capabilities), 'barrier delegates production patch');
    WriteFileText(PathJoin2(Root, 'shared.txt'), 'one'#10);
    WriteFileText(PathJoin2(Root, 'other.txt'), 'unrelated'#10);
    SharedPath := 'shared.txt';
    if AMode = lcAlias then SharedPath := PathJoin2(Root, './shared.txt');
    if AMode = lcRoots then
    begin
      Root2 := TempDir('', 'code888-patch-lock-other-');
      WriteFileText(PathJoin2(Root2, 'shared.txt'), 'two'#10);
    end;
    if AMode = lcDelete then
      Patch := '--- a/shared.txt'#10'+++ /dev/null'#10'@@ -1,1 +0,0 @@'#10'-two'#10
    else if AMode = lcReverse then
      Patch := '--- a/shared.txt'#10'+++ b/shared.txt'#10'@@ -1,1 +1,1 @@'#10'-two'#10'+three'#10 +
        '--- a/holder.txt'#10'+++ b/holder.txt'#10'@@ -1,1 +1,1 @@'#10'-holder'#10'+changed'#10
    else
      Patch := '--- /dev/null'#10'+++ b/contender.txt'#10'@@ -0,0 +1,1 @@'#10'+contender'#10 +
        '--- ' + SharedPath + #10'+++ ' + SharedPath + #10 +
        '@@ -1,1 +1,1 @@'#10'-two'#10'+three'#10;
    SetupLockTurn(S1, R1, 'lock-holder', Root, HolderPatch, Tbl);
    SetupLockTurn(S2, R2, 'lock-contender', Root2, Patch, Tbl);
    R1.SetSchedGate(Gate); R2.SetSchedGate(Gate);
    if AMode = lcRead then
    begin
      CheckTrue(RequireToolSpec(Reg, 'ReadFile', Spec, Err), 'real read spec');
      CheckTrue(Reg.RegisterExecInvoke(Spec.Name, Spec.Description, Spec.Input,
        Spec.Class_, Spec.SideEffect, @LockReadInvoke, Spec.Capabilities), 'barrier delegates real read');
      Prov := TScriptProvider.Create;
      Prov.AddStep(ToolBatchDeltas(['r1','r2'], ['ReadFile','ReadFile'],
        ['{"path":"shared.txt"}', '{"path":"other.txt"}']));
      Prov.AddStep(TextDeltas('read finished'));
      R2.SetProvider(Prov);
    end;
    J1 := Default(TLockTurnJob); J1.Rt := R1; J1.Done := Event(True);
    J2 := Default(TLockTurnJob); J2.Rt := R2; J2.Done := Event(True);
    Pool := ThreadPool(2);
    Pool.SubmitDirect(@J1, @LockTurnProc);
    CheckTrue(LockHolderEntered.WaitTimeout(10000000000), 'holder reached actual Invoke after lane admission');
    Tbl.Snapshot(Entries, Waiters);
    CheckTrue(Entries > 0, 'holder owns real path locks before touching disk');
    Pool.SubmitDirect(@J2, @LockTurnProc);
    Deadline := GetTickCount64 + 10000;
    repeat
      Tbl.Snapshot(Entries, Waiters);
      if (Waiters > 0) or LockContenderEntered.WaitTimeout(0) or J2.Done.WaitTimeout(0) then Break;
      MsSleep(1);
    until GetTickCount64 >= Deadline;
    WriteLn('patch lock diagnostic: mode=', Ord(AMode), ', queued=', Waiters,
      ', contender invoked=', LockContenderEntered.WaitTimeout(0));
    if AMode = lcRoots then
    begin
      CheckTrue(J2.Done.WaitTimeout(10000000000), 'different root completes while holder is paused');
      CheckTrue(LockContenderEntered.WaitTimeout(0), 'different root has independent resource');
    end
    else
    begin
      CheckFalse(LockContenderEntered.WaitTimeout(0), 'contender must wait before Invoke while shared target held');
      CheckTrue(Waiters > 0, 'real competing runtime queued on shared target');
    end;
    if AMode = lcRead then
      CheckTrue(LockOtherRead.WaitTimeout(10000000000), 'unrelated real read worker progresses while shared read waits');
    CheckEqual('one'#10, ReadFileText(PathJoin2(Root, 'shared.txt')), 'no write before holder release');
    if AMode = lcCancel then
    begin
      R2.RequestCancel;
      CheckTrue(J2.Done.WaitTimeout(10000000000), 'cancelled waiter completes before holder release');
      CheckFalse(LockContenderEntered.WaitTimeout(0), 'cancelled waiter never invoked');
      Tbl.Snapshot(Entries, Waiters);
      CheckEqual(2, Entries, 'partial contender lock returned, only holder remains');
      CheckEqual(0, Waiters, 'cancelled waiter leaves queue');
      Gate.SnapshotChannel(scFile, Running, Queued, Peak);
      CheckEqual(1, Running, 'cancel returns contender gate seat');
      CheckFalse(Exists(PathJoin2(Root, 'contender.txt')), 'cancel writes nothing');
    end;
    LockHolderRelease.SetEvent;
    CheckTrue(Pool.WaitAllTimeout(20000000000), 'both actual runtime turns completed');
    CheckEqual('', J1.Error, 'holder runtime error');
    Results := CollectToolResults(S1.GetMessage(2));
    CheckEqual(1, Length(Results), 'holder result exists');
    CheckTrue(Results[0].Ok, 'holder production patch succeeded: ' + Results[0].Error);
    if AMode = lcError then
    begin
      CheckTrue(Pos('patch lock invoke failure', J2.Error) > 0, 'real Invoke exception propagated');
      CheckEqual('two'#10, ReadFileText(PathJoin2(Root, 'shared.txt')), 'throwing tool never changed disk');
    end
    else if AMode <> lcCancel then
    begin
      CheckEqual('', J2.Error, 'contender runtime error');
      Results := CollectToolResults(S2.GetMessage(2));
      if AMode = lcRead then CheckEqual(2, Length(Results), 'two actual read worker results')
      else CheckEqual(1, Length(Results), 'contender result exists');
      CheckTrue(Results[0].Ok, 'contender production tool succeeded: ' + Results[0].Error);
      if AMode = lcRead then CheckTrue(Results[1].Ok, 'unrelated read succeeded');
      if AMode = lcDelete then
        CheckFalse(Exists(PathJoin2(Root, 'shared.txt')), 'delete reached actual disk after lock release')
      else if AMode <> lcRead then
        CheckEqual('three'#10, ReadFileText(PathJoin2(Root2, 'shared.txt')), 'patch read committed content');
      if AMode = lcReverse then
        CheckEqual('changed'#10, ReadFileText(PathJoin2(Root, 'holder.txt')), 'inverse operation order completed');
    end;
    Tbl.Snapshot(Entries, Waiters);
    CheckEqual(0, Entries, 'all held paths released');
    CheckEqual(0, Waiters, 'no waiters remain');
    Gate.SnapshotChannel(scFile, Running, Queued, Peak);
    CheckEqual(0, Running, 'all gate seats returned');
    CheckEqual(0, Queued, 'no gate waiters');
  finally
    LockHolderRelease.SetEvent;
    if (Pool <> nil) and not Pool.WaitAllTimeout(20000000000) then Halt(1);
    Pool := nil;
    R2.Free; R1.Free; S2.Free; S1.Free;
    Tbl.Free; Gate.Free;
    LockHolderEntered := nil; LockHolderRelease := nil; LockContenderEntered := nil; LockOtherRead := nil;
    LockInvokeError := False;
    if Reg <> nil then Reg.Clear;
    RemoveAll(Root);
    if Root2 <> Root then RemoveAll(Root2);
  end;
end;

procedure TestPatchLockSecondTarget;
begin RunPatchLockCompetition(lcSecond); end;
procedure TestPatchLockDeleteOnly;
begin RunPatchLockCompetition(lcDelete); end;
procedure TestPatchLockAlias;
begin RunPatchLockCompetition(lcAlias); end;
procedure TestPatchLockRoots;
begin RunPatchLockCompetition(lcRoots); end;
procedure TestPatchLockReverse;
begin RunPatchLockCompetition(lcReverse); end;
procedure TestPatchLockCancel;
begin RunPatchLockCompetition(lcCancel); end;
procedure TestPatchLockRead;
begin RunPatchLockCompetition(lcRead); end;
procedure TestPatchLockError;
begin RunPatchLockCompetition(lcError); end;

begin
  ProbeMu := Mutex;
  ProbeSleepMs := 0;
  T := TTestSuite.Create('parallel');
  T.Test('wave plan parallel groups', @TestWavePlanGroupsParallel);
  T.Test('wave plan barriers and paths', @TestWavePlanBarriersAndPaths);
  T.Test('wave plan channel/global caps', @TestWavePlanCaps);
  T.Test('wave plan overhead <=2ms/batch', @TestWavePlanOverhead);
  T.Test('R23 runtime patch locks second target', @TestPatchLockSecondTarget);
  T.Test('R23 runtime patch locks delete only', @TestPatchLockDeleteOnly);
  T.Test('R23 runtime patch locks absolute alias', @TestPatchLockAlias);
  T.Test('R23 runtime patch locks separate roots', @TestPatchLockRoots);
  T.Test('R23 runtime patch locks inverse order', @TestPatchLockReverse);
  T.Test('R23 runtime patch locks cancel partial', @TestPatchLockCancel);
  T.Test('R23 runtime patch locks parallel read', @TestPatchLockRead);
  T.Test('R23 runtime patch locks Invoke exception', @TestPatchLockError);
  T.Test('turn parallel wall ~ max', @TestTurnParallelWall);
  T.Test('turn mixed read/write exclusive', @TestTurnMixedReadWrite);
  T.Test('turn same-path writes serial', @TestTurnSamePathWrites);
  T.Test('turn event order deterministic', @TestTurnEventOrderDeterministic);
  if not T.Run then
    Halt(1);
end.
