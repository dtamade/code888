unit code888.hooks;
{**
 * M10 hooks 注册表：进程内事件驱动扩展点。
 *
 * 契约：docs/hooks/CONTRACT.md · 架构：docs/hooks/ARCHITECTURE.md
 * 边界：只做「注册 + 顺序调度 + 异常隔离」；不做 IO/网络/LLM/工具执行；
 *       不改 session 生命周期（只读引用）；事件一律经 protocol TEvent。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.value,
  nextpas.core.text.conv,
  code888.protocol,
  code888.session;

type
  { 九值封闭枚举，与 CONTRACT §2 一致（末尾追加，序号冻结） }
  THookType = (htPreToolUse, htPostToolUse, htSessionStart,
               htSessionEnd, htBudgetExhausted, htWorkspaceEvent,
               htPreCompact, htPostCompact, htTurnInterrupt);

  { 回调入参：只读；Event 即 protocol 通道（Kind≡事件名，Payload≡data） }
  THookContext = record
    Event: TEvent;
    Session: TSession;   { 只读会话引用；可为 nil }
  end;

  THookCallback = procedure(const ACtx: THookContext);

  { M10 S4: 门档三档语义——Observe 观察（无裁决）/ Tool 工具门 / Stop 全量停止 }
  TGateKind = (gkObserve, gkTool, gkStop);

  { M10 S4: 门回调裁决 }
  THookDecision = (hdContinue, hdBlock, hdStop);

  { M10 S4: Fire 聚合结果；hfrBlocked/hfrStop 表示裁决已生效 }
  THookFireResult = (hfrContinue, hfrBlocked, hfrStop);

  { M10 S4: 门回调（返回裁决而非 void） }
  THookGateCallback = function(const ACtx: THookContext): THookDecision;

  { 不透明句柄：单调递增，0 无效 }
  THookId = Integer;

  { M10 外部执行器（CONTRACT §3.2 落地）：可选投递目标。
    未设置（nil）= 同步核（现状冻结，#3a）。
    observe 经 Post 投递即返（FIFO，#3b/#3c）；
    门经 InvokeGate 投递 + 有界等待裁决，超时/异常/投递失败 → hfrBlocked（fail-closed）。 }
  THookExecutor = interface
    ['{B7D2E4F1-9A3C-4E5F-8B1A-2C3D4E5F6A7B}']
    procedure Post(const ACb: THookCallback; const ACtx: THookContext);
    function InvokeGate(const ACb: THookGateCallback;
      const ACtx: THookContext; ATimeoutMs: Int64 = 5000): THookFireResult;
    procedure Shutdown;
  end;

const
  { K105: 门档超时分级 fail-closed 统一退出码；文案 timed out after (ms) 对齐 grok 但决策相反（grok fail-open） }
  GATE_EXIT_CODE = 2;
  { P2-109 门超时/拦截前缀叶常量唯一文本环（`timed out after ` + `blocked by gate: `；
    外部显式腿 + 同步核超时腿 + 同步核拦截腿同词消费，门测同词钉住）。 }
  kGateTimeoutPrefix = 'timed out after ';
  kGateBlockedPrefix = 'blocked by gate: ';
  { R832 hook kind 文面单源（9 kind × 27 手写发起腿收敛）：kind 经
    TRuntimeEnv.FireHook 进 TEvent.Kind → 外部执行器 wire 契约 + matcher 过滤键；
    与 THookType 枚举同域共处，消费方 runtime 六单元均已 uses 本单元，零新依赖边；
    htWorkspaceEvent 的 kind 是动态事件名（WorkspaceEventKindToStr），不在此列。
    测试：test_phase1 钉 9 常量全文 + 三条真路；test_compact 钉 pre/post_compact 真路。 }
  kHookKindToolUse = 'tool_use';
  kHookKindToolResult = 'tool_result';
  kHookKindOomKilled = 'oom_killed';
  kHookKindSessionStart = 'session_start';
  kHookKindSessionEnd = 'session_end';
  kHookKindTurnInterrupt = 'turn_interrupt';
  kHookKindPreCompact = 'pre_compact';
  kHookKindPostCompact = 'post_compact';
  kHookKindBudgetExhausted = 'budget_exhausted';

type
  { 内部：注册表条目 }
  THookEntry = record
    Id: THookId;
    Cb: THookCallback;
    GateCb: THookGateCallback;
    Gate: TGateKind;
    Matcher: string;   { 注册时预编译：小写归一；空 = 全量 }
    Source: string;
    TimeoutSec: Integer; { K105: 门档超时分级，默认 5s，Stop 600s }
  end;

  THookRegistry = class
  private
    FNextId: THookId;
    FCallbacks: array [THookType] of array of THookEntry;
    FGateCallbacks: array [THookType] of array of THookEntry;
    FTrustedSources: array of string;
    FToolGateEnabled: Boolean;
    FLastGateError: string;
    FLastFireTick: array[THookType] of UInt64;
    function FindObserve(AType: THookType; AId: THookId): Integer;
    function FindGate(AType: THookType; AId: THookId): Integer;
    function Matches(const E: THookEntry; const AEv: TEvent): Boolean;
    function IsTrusted(const ASource: string): Boolean;
    function AddObserve(AType: THookType; ACb: THookCallback;
      const AMatcher, ASource: string): THookId;
    function AddGate(AType: THookType; ACb: THookGateCallback;
      AGate: TGateKind; const AMatcher, ASource: string; ATimeoutSec: Integer): THookId;
  public
    constructor Create;
    { 注册：返回不透明 id；Source 供审计/调试（可选） }
    function RegisterHook(AType: THookType; ACb: THookCallback;
      const ASource: string = ''): THookId;
    { M10 S4: 观察钩子 + matcher（大小写不敏感；空=全量匹配） }
    function RegisterObserveHook(AType: THookType; ACb: THookCallback;
      const AMatcher: string = ''; const ASource: string = ''): THookId;
    { M10 S4: 门档钩子；gkTool 需 SetToolGateEnabled(True)，
      gkTool/gkStop 需信任来源（''=内部始终信任）；违反 → 返回 0 }
    function RegisterGateHook(AType: THookType; ACb: THookGateCallback;
      AGate: TGateKind; const AMatcher: string = '';
      const ASource: string = ''; ATimeoutSec: Integer = 5): THookId;
    { K105: Stop 门 wrapper，默认 600s 超时分级 }
    function RegisterStopGateHook(AType: THookType; ACb: THookGateCallback;
      const AMatcher: string = ''; const ASource: string = '';
      ATimeoutSec: Integer = 600): THookId;
    { K105: 查询门超时秒数；未知 id → 0 }
    function GateTimeoutSecOf(AId: THookId): Integer;
    { K105: 最近一次门超时/异常的文案（timed out after (ms)），供门测断言 }
    function GateLastError: string;
    { 注销：未知/重复 id 安全 no-op }
    procedure DeregisterHook(AId: THookId);
    { 触发：门档先行裁决（Block/Stop 立即生效，observe 不再派发），
      observe 后行（仅当门全过）；单个回调异常隔离，快照防重入破坏 }
    function Fire(AType: THookType; const AEv: TEvent;
      ASession: TSession): THookFireResult;
    { 该类型当前观察回调数（替身测试/断言用） }
    function CountFor(AType: THookType): Integer;
    { M10 S4: 工具门总开关（默认关 = fail-closed） }
    procedure SetToolGateEnabled(AEnabled: Boolean);
    { M10 S5: 信任来源白名单；''=内部来源始终信任 }
    procedure SetTrustedSources(const ASources: array of string);
    { M10 S4: 条目门类型；未知 id → gkObserve }
    function GateOf(AId: THookId): TGateKind;
  end;

{ 可选外部执行器单例（CONTRACT §3.2）：nil/未设置 = 同步核（现状）。
  设置/清除须在无并发 Fire 的静态时刻（#3e 生命周期归 owner）。 }
procedure SetExternalExecutor(AExecutor: THookExecutor);

{ ── 刀 79: hook payload builders 单源（自 code888.runtime 迁入）──────────
  payload JSON 字段名是 hook 消费方的 wire 契约（外部执行器跨进程解析），
  构造必须单源防漂移；归属 hooks 域（对照 codex codex_hooks.HookPayload /
  grok-build xai-grok-hooks event envelope——payload 定义在域内、宿主只组装；
  弃 opencode 触发点内联字面量路线）。全部纯函数，无 registry/时钟依赖 }
{ tool_use / tool_result 观测段：tool + input(ok/error) }
function HookPayloadToolUse(const AToolName, AInputJson: string): string;
function HookPayloadToolResult(const AToolName: string;
  const ARes: TToolResult): string;
{ session_start / session_end 共用壳段：session_id }
function HookPayloadSessionId(const ASessionId: string): string;
{ B69：拒绝错误文面单源（主 turn/子代理双消费防漂移）：无理由保持
  'user denied: <tool>' 旧文面逐字；有理由追加 ' (feedback: <text>)' }
function ConfirmDenyMessage(const AToolName, AFeedback: string): string;
{ P2-86：确认回调失败文面单源（turn 双分支 + 子代理单分支三消费防漂移：
  B87/B88 确认梯子终端分支由 RunCase 钉住字面，生产侧三处手写同值多写，
  改词须多改；此处纯函数唯一文本环，三分支同词消费，门测同词钉住，
  零新依赖边——turn/subagent/phase1 门测既有 hooks 边不动）。 }
function ConfirmCallbackFailedText: string;
{ P2-87：无回调待确认文面单源（turn 单分支 + 子代理单分支双消费防漂移：
  B87/B88 确认梯子无回调分支由 RunCase 钉住字面，生产侧双处手写同值多写，
  改词须多改；此处纯函数唯一文本环，双分支同词消费，门测同词钉住，
  零新依赖边——turn/subagent/phase1 门测既有 hooks 边不动）。 }
function NeedsConfirmText(const AToolName: string): string;
{ P2-109：门超时文面单源（`timed out after <ms>ms (GATE_EXIT_CODE=2)` 在
  外部执行器/同步核超时分支 + 门拦截分支嵌套同值多写，改词须多改；
  此处叶常量唯一文本环 + 纯函数，四腿同词消费，门测同词钉住）。 }
function GateTimeoutText(ATimeoutMs: Int64): string;
{ P2-109：门拦截文面单源（`blocked by gate: <timeout>` 在同步核 hdBlock
  分支手写嵌套超时文面；此处前缀叶常量 + 超时纯函数同词消费，
  门测同词钉住）。 }
function GateBlockedTimeoutText(ATimeoutMs: Int64): string;
{ budget_exhausted 专属段：reason }
function HookPayloadBudgetExhausted(const AReason: string): string;
{ L6 OOM 观测段（post-tool 域：tool + limit_mb + error；沿 budget_exhausted
  纯构造形状；分发走 htPostToolUse/kind 'oom_killed'，不新增 THookType 维度——
  OOM 是 tool_result 观测，matchers 零改；拒绝为可观测性加枚举维度） }
function HookPayloadOomKilled(const AToolName: string; AMemLimitMb: Int64;
  const AError: string): string;
{ Wave 3 刀 9：压缩观测段（pre 审 veto 用；post 纯通知） }
function HookPayloadCompact(const AReason: string; AHeadMsgs, ATotalMsgs: Integer;
  AEstTokens: Int64): string;
{ M10 S6：中断观测段（取消生效前 Fire，observe-only，裁决忽略；
  session_id + source('cancel' | 'request_cancel')） }
function HookPayloadTurnInterrupt(const ASessionId, ASource: string): string;

implementation

uses
  nextpas.core.time;

var
  { 单例：静态时刻写入，运行期只读（Fire 快照读取） }
  FGlobalExternalExecutor: THookExecutor;

procedure SetExternalExecutor(AExecutor: THookExecutor);
begin
  FGlobalExternalExecutor := AExecutor;
end;

function HookPayloadToolUse(const AToolName, AInputJson: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('tool'); B.Str(AToolName);
  B.Key('input'); B.Str(AInputJson);
  B.EndObject;
  Result := B.ToString;
end;

function HookPayloadToolResult(const AToolName: string;
  const ARes: TToolResult): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('tool'); B.Str(AToolName);
  B.Key('ok'); B.Bool(ARes.Ok);
  B.Key('error'); B.Str(ARes.Error);
  B.EndObject;
  Result := B.ToString;
end;

function HookPayloadSessionId(const ASessionId: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('session_id'); B.Str(ASessionId);
  B.EndObject;
  Result := B.ToString;
end;

function ConfirmDenyMessage(const AToolName, AFeedback: string): string;
begin
  Result := 'user denied: ' + AToolName;
  if AFeedback <> '' then
    Result := Result + ' (feedback: ' + AFeedback + ')';
end;

function ConfirmCallbackFailedText: string;
begin
  Result := 'confirm callback failed';
end;

function NeedsConfirmText(const AToolName: string): string;
begin
  Result := 'needs confirm: ' + AToolName;
end;

{ P2-109 门超时文面纯函数（叶常量唯一文本环） }
function GateTimeoutText(ATimeoutMs: Int64): string;
begin
  Result := kGateTimeoutPrefix + IntToStr(ATimeoutMs) + 'ms (GATE_EXIT_CODE=' +
    IntToStr(GATE_EXIT_CODE) + ')';
end;

{ P2-109 门拦截文面纯函数（叶常量唯一文本环：前缀 + 超时纯函数同词消费） }
function GateBlockedTimeoutText(ATimeoutMs: Int64): string;
begin
  Result := kGateBlockedPrefix + GateTimeoutText(ATimeoutMs);
end;

function HookPayloadBudgetExhausted(const AReason: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('reason'); B.Str(AReason);
  B.EndObject;
  Result := B.ToString;
end;

function HookPayloadOomKilled(const AToolName: string; AMemLimitMb: Int64;
  const AError: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('tool'); B.Str(AToolName);
  B.Key('limit_mb'); B.Int(AMemLimitMb);
  B.Key('error'); B.Str(AError);
  B.EndObject;
  Result := B.ToString;
end;

function HookPayloadCompact(const AReason: string; AHeadMsgs, ATotalMsgs: Integer;
  AEstTokens: Int64): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(96);
  B.BeginObject;
  B.Key('reason'); B.Str(AReason);
  B.Key('head_msgs'); B.Int(AHeadMsgs);
  B.Key('total_msgs'); B.Int(ATotalMsgs);
  B.Key('est_tokens'); B.Int(AEstTokens);
  B.EndObject;
  Result := B.ToString;
end;

function HookPayloadTurnInterrupt(const ASessionId, ASource: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(64);
  B.BeginObject;
  B.Key('session_id'); B.Str(ASessionId);
  B.Key('source'); B.Str(ASource);
  B.EndObject;
  Result := B.ToString;
end;

constructor THookRegistry.Create;
begin
  inherited Create;
  FNextId := 0;
  FToolGateEnabled := False;
  FillChar(FCallbacks, SizeOf(FCallbacks), 0);
  FillChar(FGateCallbacks, SizeOf(FGateCallbacks), 0);
  FillChar(FLastFireTick, SizeOf(FLastFireTick), 0);
end;

function THookRegistry.FindObserve(AType: THookType; AId: THookId): Integer;
var
  I: Integer;
begin
  for I := 0 to Length(FCallbacks[AType]) - 1 do
    if FCallbacks[AType][I].Id = AId then
      Exit(I);
  Result := -1;
end;

function THookRegistry.FindGate(AType: THookType; AId: THookId): Integer;
var
  I: Integer;
begin
  for I := 0 to Length(FGateCallbacks[AType]) - 1 do
    if FGateCallbacks[AType][I].Id = AId then
      Exit(I);
  Result := -1;
end;

function THookRegistry.IsTrusted(const ASource: string): Boolean;
var
  I: Integer;
begin
  if ASource = '' then
    Exit(True);
  for I := 0 to Length(FTrustedSources) - 1 do
    if FTrustedSources[I] = ASource then
      Exit(True);
  Result := False;
end;

{ matcher 匹配：gkStop 全量；gkTool 匹配 payload 'tool' 字段；
  gkObserve 匹配事件 Kind。Matcher 已在注册时小写归一。 }
function THookRegistry.Matches(const E: THookEntry; const AEv: TEvent): Boolean;
var
  Doc: IJsonDocument;
  V: TJsonValue;
begin
  case E.Gate of
    gkStop:
      Exit(True);
    gkTool:
      begin
        if E.Matcher = '' then
          Exit(True);
        if not TryJsonParse(string(AEv.Payload), Doc) or Doc.HasError then
          Exit(False);
        V := Doc.Root.ObjectGet('tool');
        if not V.IsValid or not V.IsStr then
          Exit(False);
        Exit(LowerCase(string(V.AsStr.ToString)) = E.Matcher);
      end;
    else { gkObserve }
      if E.Matcher = '' then
        Exit(True);
      Exit(LowerCase(AEv.Kind) = E.Matcher);
  end;
end;

function THookRegistry.AddObserve(AType: THookType; ACb: THookCallback;
  const AMatcher, ASource: string): THookId;
var
  N: Integer;
begin
  Inc(FNextId);
  Result := FNextId;
  N := Length(FCallbacks[AType]);
  SetLength(FCallbacks[AType], N + 1);
  FCallbacks[AType][N].Id := Result;
  FCallbacks[AType][N].Cb := ACb;
  FCallbacks[AType][N].GateCb := nil;
  FCallbacks[AType][N].Gate := gkObserve;
  FCallbacks[AType][N].Matcher := LowerCase(AMatcher);
  FCallbacks[AType][N].Source := ASource;
  FCallbacks[AType][N].TimeoutSec := 0;
end;

function THookRegistry.AddGate(AType: THookType; ACb: THookGateCallback;
  AGate: TGateKind; const AMatcher, ASource: string; ATimeoutSec: Integer): THookId;
var
  N: Integer;
begin
  if ATimeoutSec < 0 then
    ATimeoutSec := 5;
  Inc(FNextId);
  Result := FNextId;
  N := Length(FGateCallbacks[AType]);
  SetLength(FGateCallbacks[AType], N + 1);
  FGateCallbacks[AType][N].Id := Result;
  FGateCallbacks[AType][N].Cb := nil;
  FGateCallbacks[AType][N].GateCb := ACb;
  FGateCallbacks[AType][N].Gate := AGate;
  FGateCallbacks[AType][N].Matcher := LowerCase(AMatcher);
  FGateCallbacks[AType][N].Source := ASource;
  FGateCallbacks[AType][N].TimeoutSec := ATimeoutSec;
end;

function THookRegistry.RegisterHook(AType: THookType; ACb: THookCallback;
  const ASource: string): THookId;
begin
  Result := AddObserve(AType, ACb, '', ASource);
end;

function THookRegistry.RegisterObserveHook(AType: THookType; ACb: THookCallback;
  const AMatcher: string; const ASource: string): THookId;
begin
  Result := AddObserve(AType, ACb, AMatcher, ASource);
end;

function THookRegistry.RegisterGateHook(AType: THookType; ACb: THookGateCallback;
  AGate: TGateKind; const AMatcher: string; const ASource: string; ATimeoutSec: Integer): THookId;
begin
  Result := 0;
  if AGate = gkTool then
    if not FToolGateEnabled then
      Exit;
  if AGate <> gkObserve then
    if not IsTrusted(ASource) then
      Exit;
  if ATimeoutSec < 0 then
    ATimeoutSec := 5;
  { 0=显式使用执行器默认（测试用）；保留 0 存储以触发 FGateTimeoutNs 路径 }
  Result := AddGate(AType, ACb, AGate, AMatcher, ASource, ATimeoutSec);
end;

function THookRegistry.RegisterStopGateHook(AType: THookType;
  ACb: THookGateCallback; const AMatcher: string; const ASource: string;
  ATimeoutSec: Integer): THookId;
begin
  if ATimeoutSec <= 0 then
    ATimeoutSec := 600;
  Result := RegisterGateHook(AType, ACb, gkStop, AMatcher, ASource, ATimeoutSec);
end;

function THookRegistry.GateTimeoutSecOf(AId: THookId): Integer;
var
  K: THookType;
  I: Integer;
begin
  for K := Low(THookType) to High(THookType) do
  begin
    I := FindGate(K, AId);
    if I >= 0 then
      Exit(FGateCallbacks[K][I].TimeoutSec);
  end;
  Result := 0;
end;

function THookRegistry.GateLastError: string;
begin
  Result := FLastGateError;
end;

procedure THookRegistry.DeregisterHook(AId: THookId);
var
  K: THookType;
  I: Integer;
begin
  if AId <= 0 then
    Exit;
  for K := Low(THookType) to High(THookType) do
  begin
    I := FindObserve(K, AId);
    if I >= 0 then
    begin
      { 顺序移除：保持其余回调注册序（ARCHITECTURE §4.2） }
      while I < Length(FCallbacks[K]) - 1 do
      begin
        FCallbacks[K][I] := FCallbacks[K][I + 1];
        Inc(I);
      end;
      SetLength(FCallbacks[K], Length(FCallbacks[K]) - 1);
      Exit;
    end;
    I := FindGate(K, AId);
    if I >= 0 then
    begin
      while I < Length(FGateCallbacks[K]) - 1 do
      begin
        FGateCallbacks[K][I] := FGateCallbacks[K][I + 1];
        Inc(I);
      end;
      SetLength(FGateCallbacks[K], Length(FGateCallbacks[K]) - 1);
      Exit;
    end;
  end;
end;

function THookRegistry.Fire(AType: THookType; const AEv: TEvent;
  ASession: TSession): THookFireResult;
var
  GateSnap: array of THookEntry;
  ObsSnap: array of THookEntry;
  Ctx: THookContext;
  LExec: THookExecutor;
  I: Integer;
  D: THookDecision;
  F: THookFireResult;
  t0, t1: UInt64;
  LTimeoutMs: Int64;
  NowTick: UInt64;
  Throttled: Boolean;
begin
  Result := hfrContinue;
  FLastGateError := '';
  Ctx.Event := AEv;
  Ctx.Session := ASession;
  NowTick := GetTickCount64;
  Throttled := (FLastFireTick[AType] <> 0) and (NowTick - FLastFireTick[AType] < 10);
  if not Throttled then
    FLastFireTick[AType] := NowTick;

  { 外部执行器路径（CONTRACT §3.2）：gate 有界等待 fail-closed、
    observe 投递即返 FIFO；matcher 匹配仍同步（纯内存）
    K105: 超时分级 5s/600s 经 ATimeoutMs 统一杀组，超时/异常/投递失败 → hfrBlocked }
  LExec := FGlobalExternalExecutor;
  if LExec <> nil then
  begin
    GateSnap := Copy(FGateCallbacks[AType], 0, Length(FGateCallbacks[AType]));
    for I := 0 to Length(GateSnap) - 1 do
    begin
      if not Matches(GateSnap[I], AEv) then
        Continue;
      if GateSnap[I].TimeoutSec <= 0 then
        LTimeoutMs := 0
      else
        LTimeoutMs := Int64(GateSnap[I].TimeoutSec) * 1000;
      F := LExec.InvokeGate(GateSnap[I].GateCb, Ctx, LTimeoutMs);
      if F = hfrBlocked then
      begin
        { LTimeoutMs<=0 = 走执行器默认超时（实例级，测试 30ms、生产 5000ms）：
          注册表侧不知实例默认值，文案只写“执行器默认”不断言具体毫秒，
          避免硬编码数字在生产下失实；'timed out after' 前缀保留供门测断言 }
        if LTimeoutMs <= 0 then
          FLastGateError := 'timed out after executor-default timeout (GATE_EXIT_CODE=' + IntToStr(GATE_EXIT_CODE) + ')'
        else
          FLastGateError := GateTimeoutText(LTimeoutMs);
        Exit(hfrBlocked);
      end;
      if F = hfrStop then
        Exit(hfrStop);
    end;
    if Throttled then
      Exit; { 10ms 窗内 observe 限流，gate 已裁决 }
    ObsSnap := Copy(FCallbacks[AType], 0, Length(FCallbacks[AType]));
    for I := 0 to Length(ObsSnap) - 1 do
    begin
      if not Matches(ObsSnap[I], AEv) then
        Continue;
      LExec.Post(ObsSnap[I].Cb, Ctx);
    end;
    Exit;
  end;

  { 同步核（现状冻结，#3a）：门档先行，Block/Stop 立即裁决返回
    （fail-closed），超时/异常/投递失败 → hfrBlocked }
  GateSnap := Copy(FGateCallbacks[AType], 0, Length(FGateCallbacks[AType]));
  for I := 0 to Length(GateSnap) - 1 do
  begin
    if not Matches(GateSnap[I], AEv) then
      Continue;
    LTimeoutMs := Int64(GateSnap[I].TimeoutSec) * 1000;
    if LTimeoutMs <= 0 then
      LTimeoutMs := 5000;
    t0 := GetTickCount64;
    try
      D := GateSnap[I].GateCb(Ctx);
    except
      D := hdBlock;
      FLastGateError := 'gate exception (GATE_EXIT_CODE=' + IntToStr(GATE_EXIT_CODE) + ')';
      Exit(hfrBlocked);
    end;
    t1 := GetTickCount64;
    if (t1 - t0) > UInt64(LTimeoutMs) then
    begin
      FLastGateError := GateTimeoutText(LTimeoutMs);
      Exit(hfrBlocked);
    end;
    case D of
      hdContinue: ; { 门放行 → 下方 observe 派发 }
      hdBlock:
        begin
          FLastGateError := GateBlockedTimeoutText(LTimeoutMs);
          Exit(hfrBlocked);
        end;
      hdStop:
        Exit(hfrStop);
    end;
  end;

  { observe 后行：仅当门全过。快照：回调内 Register/Deregister
    延后生效，结构安全（TC-ERR-003） }
  ObsSnap := Copy(FCallbacks[AType], 0, Length(FCallbacks[AType]));
  for I := 0 to Length(ObsSnap) - 1 do
  begin
    if not Matches(ObsSnap[I], AEv) then
      Continue;
    try
      ObsSnap[I].Cb(Ctx);
    except
      { 单回调异常隔离：不影响后续回调与主流程 }
    end;
  end;
end;

function THookRegistry.CountFor(AType: THookType): Integer;
begin
  Result := Length(FCallbacks[AType]);
end;

procedure THookRegistry.SetToolGateEnabled(AEnabled: Boolean);
begin
  FToolGateEnabled := AEnabled;
end;

procedure THookRegistry.SetTrustedSources(const ASources: array of string);
var
  I: Integer;
begin
  SetLength(FTrustedSources, Length(ASources));
  for I := 0 to High(ASources) do
    FTrustedSources[I] := ASources[I];
end;

function THookRegistry.GateOf(AId: THookId): TGateKind;
var
  K: THookType;
  I: Integer;
begin
  for K := Low(THookType) to High(THookType) do
  begin
    I := FindGate(K, AId);
    if I >= 0 then
      Exit(FGateCallbacks[K][I].Gate);
  end;
  Result := gkObserve;
end;

end.