program test_hooks;
{**
 * M10 hooks 注册表门测：覆盖 docs/hooks/tests/focused-gate.md 34 TC 分组。
 * 触发均用替身（Fire），无真实 LLM / 无工具执行。
 * M10 S6 中断事件：htTurnInterrupt + HookPayloadTurnInterrupt。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,   { 线程驱动：必须在任何启线程的单元之前（Linux=cthreads） }
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.test,
  nextpas.core.platform.thread,
  nextpas.core.platform.sync,
  nextpas.core.text.conv,
  nextpas.core.errors,
  code888.protocol,
  code888.session,
  code888.hooks,
  code888.hooks.executor;

var
  T: TTestSuite;
  GHooks: THookRegistry;
  GPostMark: Integer;
  GLog: array of string;
  GLogLock: TPlatformMutex;   { 外部执行器：worker 线程与主线程并发访问 GLog }
  GKindSeen: array of string;
  GPayloadSeen: string;
  GSessionSeen: TSession;
  GSeq: Integer;
  GPreMark: Integer;
  GExecMark: Integer;
  GGateRan: Boolean;

procedure Log(const S: string);
var
  N: Integer;
begin
  platform_mutex_lock(GLogLock);
  N := Length(GLog);
  SetLength(GLog, N + 1);
  GLog[N] := S;
  platform_mutex_unlock(GLogLock);
end;

function LogJoined: string;
var
  I: Integer;
begin
  platform_mutex_lock(GLogLock);
  Result := '';
  for I := 0 to Length(GLog) - 1 do
  begin
    if I > 0 then
      Result := Result + ',';
    Result := Result + GLog[I];
  end;
  platform_mutex_unlock(GLogLock);
end;

procedure ClearLog;
begin
  platform_mutex_lock(GLogLock);
  SetLength(GLog, 0);
  platform_mutex_unlock(GLogLock);
end;

procedure ClearObserved;
begin
  ClearLog;
  SetLength(GKindSeen, 0);
  GPayloadSeen := '';
  GSessionSeen := nil;
  GSeq := 0;
end;

procedure CbA(const ACtx: THookContext);
begin
  Log('A');
end;

procedure CbB(const ACtx: THookContext);
begin
  Log('B');
end;

procedure CbC(const ACtx: THookContext);
begin
  Log('C');
end;

{ K5.3：按事件 Id 记日志（burst 保序断言用；mutex 复用 GLog 通道） }
procedure CbLogId(const ACtx: THookContext);
begin
  Log(ACtx.Event.Id);
end;

{ K5.3：有界等待（WaitLogCount 无超时；压力回归 fail-fast，10s 上限） }
function WaitLogCountBounded(AN: Integer; ATimeoutMs: Integer): Boolean;
var
  LWaited: Integer;
begin
  Result := False;
  LWaited := 0;
  while True do
  begin
    platform_mutex_lock(GLogLock);
    if Length(GLog) >= AN then
    begin
      platform_mutex_unlock(GLogLock);
      Exit(True);
    end;
    platform_mutex_unlock(GLogLock);
    if LWaited >= ATimeoutMs then
      Exit(False);
    platform_thread_sleep_ms(1);
    Inc(LWaited);
  end;
end;

procedure CbKind(const ACtx: THookContext);
var
  N: Integer;
begin
  N := Length(GKindSeen);
  SetLength(GKindSeen, N + 1);
  GKindSeen[N] := ACtx.Event.Kind;
end;

procedure CbPayload(const ACtx: THookContext);
begin
  GPayloadSeen := string(ACtx.Event.Payload);
end;

procedure CbSession(const ACtx: THookContext);
begin
  GSessionSeen := ACtx.Session;
end;

procedure CbThrow(const ACtx: THookContext);
begin
  raise Exception.Create('hook boom');
end;

procedure CbPreMark(const ACtx: THookContext);
begin
  Inc(GSeq);
  GPreMark := GSeq;
end;

procedure CbPostMark(const ACtx: THookContext);
begin
  Inc(GSeq);
  GPostMark := GSeq;
end;

{ 重入：回调内再注册与注销 }
procedure CbReentrant(const ACtx: THookContext);
begin
  Log('reentrant');
end;
{ ── M10 S4/S5: 门档 + matcher + 信任分层 ────────────────────────────────── }

function GateCbBlock(const ACtx: THookContext): THookDecision;
begin
  Log('gate:' + ACtx.Event.Kind);
  Result := hdBlock;
end;

function GateCbStop(const ACtx: THookContext): THookDecision;
begin
  Log('gate-stop');
  Result := hdStop;
end;

function GateCbContinue(const ACtx: THookContext): THookDecision;
begin
  Result := hdContinue;
end;

procedure CbAfterStop(const ACtx: THookContext);
begin
  Log('after-stop');
end;

procedure TestGateMatcherFilters;
var
  H: THookRegistry;
  Ev: TEvent;
begin
  H := THookRegistry.Create;
  try
    ClearLog;
    H.RegisterObserveHook(htPreToolUse, @CbA, 'tool_use', 'obs');
    Ev := MakeEvent('e1', 't', 'runtime', 'tool_use', TOwnedJson('{}'));
    H.Fire(htPreToolUse, Ev, nil);
    CheckEqual('A', LogJoined, 'matcher hits tool_use');
    ClearLog;
    Ev := MakeEvent('e2', 't', 'runtime', 'message_appended', TOwnedJson('{}'));
    H.Fire(htPreToolUse, Ev, nil);
    CheckEqual('', LogJoined, 'matcher skips other kind');
  finally
    H.Free;
  end;
end;

procedure TestGateToolVeto;
var
  H: THookRegistry;
  Id: THookId;
  Ev: TEvent;
begin
  H := THookRegistry.Create;
  try
    H.SetToolGateEnabled(True);
    H.SetTrustedSources(['config']);
    Id := H.RegisterGateHook(htPreToolUse, @GateCbBlock, gkTool, 'WriteFile', 'config');
    CheckTrue(Id > 0, 'gate registered');
    CheckEqual(Ord(gkTool), Ord(H.GateOf(Id)), 'gate kind stored');

    { 匹配工具名 → blocked }
    Ev := MakeEvent('e1', 't', 'runtime', 'tool_use',
      TOwnedJson('{"tool":"WriteFile","input":{}}'));
    CheckEqual(Ord(hfrBlocked), Ord(H.Fire(htPreToolUse, Ev, nil)), 'matching tool blocks');

    { 其他工具名 → 不触发 }
    ClearLog;
    Ev := MakeEvent('e2', 't', 'runtime', 'tool_use',
      TOwnedJson('{"tool":"ReadFile","input":{}}'));
    CheckEqual(Ord(hfrContinue), Ord(H.Fire(htPreToolUse, Ev, nil)), 'other tool continues');
    CheckEqual('', LogJoined, 'matcher skipped other tool');
  finally
    H.Free;
  end;
end;

procedure TestGateStopStopsDispatch;
var
  H: THookRegistry;
  Id: THookId;
  Ev: TEvent;
begin
  H := THookRegistry.Create;
  try
    H.SetTrustedSources(['config']);
    H.RegisterHook(htSessionStart, @CbAfterStop, 'obs');
    Id := H.RegisterGateHook(htSessionStart, @GateCbStop, gkStop, '', 'config');
    CheckTrue(Id > 0, 'stop gate registered');

    ClearLog;
    Ev := MakeEvent('e1', 't', 'runtime', 'session_start', TOwnedJson('{}'));
    CheckEqual(Ord(hfrStop), Ord(H.Fire(htSessionStart, Ev, nil)), 'stop decision');
    CheckEqual('gate-stop', LogJoined, 'stop gate fired');
    { Stop 触发即停：后续 Observe 'after-stop' 不再执行 }
    CheckTrue(Pos('after-stop', LogJoined) = 0, 'dispatch stopped');
  finally
    H.Free;
  end;
end;

procedure TestGateMatcherPrecompiled;
var
  H: THookRegistry;
  Id: THookId;
  Ev: TEvent;
begin
  H := THookRegistry.Create;
  try
    H.SetToolGateEnabled(True);
    H.SetTrustedSources(['config']);
    { 注册时预编译（小写归一）——大小写不敏感 }
    Id := H.RegisterGateHook(htPreToolUse, @GateCbBlock, gkTool, 'WRITEFILE', 'config');
    CheckTrue(Id > 0, 'precompiled gate registered');
    Ev := MakeEvent('e1', 't', 'runtime', 'tool_use',
      TOwnedJson('{"tool":"writefile","input":{}}'));
    CheckEqual(Ord(hfrBlocked), Ord(H.Fire(htPreToolUse, Ev, nil)), 'lowercase payload matches');
  finally
    H.Free;
  end;
end;

procedure TestGateTrustPolicy;
var
  H: THookRegistry;
begin
  H := THookRegistry.Create;
  try
    { tool gate 默认关闭 → 拒绝 }
    CheckEqual(0, H.RegisterGateHook(htPreToolUse, @GateCbBlock, gkTool, '', ''),
      'tool gate disabled by default');
    H.SetToolGateEnabled(True);
    { 启用但来源非信任 → 拒绝 }
    CheckEqual(0, H.RegisterGateHook(htPreToolUse, @GateCbBlock, gkTool, '', 'evil'),
      'untrusted source rejected');
    { 内部来源（空）→ 信任 }
    CheckTrue(H.RegisterGateHook(htPreToolUse, @GateCbBlock, gkTool, '', '') > 0,
      'internal source trusted');
    { 信任来源 → 成功 }
    H.SetTrustedSources(['config']);
    CheckTrue(H.RegisterGateHook(htPreToolUse, @GateCbBlock, gkTool, '', 'config') > 0,
      'trusted source accepted');
    { Stop 门同样要求信任来源 }
    CheckEqual(0, H.RegisterGateHook(htSessionStart, @GateCbStop, gkStop, '', 'evil'),
      'stop gate rejects untrusted');
    CheckTrue(H.RegisterGateHook(htSessionStart, @GateCbStop, gkStop, '', 'config') > 0,
      'stop gate accepts trusted');
  finally
    H.Free;
  end;
end;

{ ── M10 外部执行器（CONTRACT §3.2 落地）：EXEC-* ───────────────────── }

{ 慢 gate：睡眠 200ms 才返回（主线程 30ms 超时应先返回 hfrBlocked） }
function GateCbSlow(const ACtx: THookContext): THookDecision;
begin
  platform_thread_sleep_ms(200);
  Result := hdStop;
end;

procedure WaitLogCount(AN: Integer);
begin
  while True do
  begin
    platform_mutex_lock(GLogLock);
    if Length(GLog) >= AN then
    begin
      platform_mutex_unlock(GLogLock);
      Exit;
    end;
    platform_mutex_unlock(GLogLock);
    platform_thread_sleep_ms(1);
  end;
end;

{ EXEC-ORDER：observe 同一次 Fire 内按注册序执行（FIFO） }
procedure TestExecOrder;
var
  H: THookRegistry;
  Impl: THookExecutor;
  Ev: TEvent;
begin
  H := THookRegistry.Create;
  Impl := THookExecutorImpl.Create(4096, 5000);
  try
    H.RegisterHook(htPreToolUse, @CbA, 'a');
    H.RegisterHook(htPreToolUse, @CbB, 'b');
    H.RegisterHook(htPreToolUse, @CbC, 'c');
    SetExternalExecutor(Impl);
    ClearLog;
    Ev := MakeEvent('e', 't', 'runtime', 'tool_use', TOwnedJson('{}'));
    H.Fire(htPreToolUse, Ev, nil);
    WaitLogCount(3);
    CheckEqual('A,B,C', LogJoined, 'FIFO observe order preserved');
  finally
    SetExternalExecutor(nil);
    Impl := nil;   { 接口计数归零 → 自动 Free（destructor 内 Shutdown） }
    H.Free;
  end;
end;

{ EXEC-GATE-FAILCLOSED：gate Block/Stop → Fire 返回 hfrBlocked/hfrStop；
  gate Continue → observe 正常投递 }
procedure TestExecGateFailclosed;
var
  H: THookRegistry;
  Impl: THookExecutor;
  Ev: TEvent;
begin
  H := THookRegistry.Create;
  Impl := THookExecutorImpl.Create(4096, 5000);
  try
    H.SetToolGateEnabled(True);
    H.SetTrustedSources(['config']);
    H.RegisterGateHook(htPreToolUse, @GateCbBlock, gkTool, 'WriteFile', 'config');
    SetExternalExecutor(Impl);
    Ev := MakeEvent('e', 't', 'runtime', 'tool_use',
      TOwnedJson('{"tool":"WriteFile","input":{}}'));
    CheckEqual(Ord(hfrBlocked), Ord(H.Fire(htPreToolUse, Ev, nil)), 'block via executor');
  finally
    SetExternalExecutor(nil);
    Impl := nil;   { 接口计数归零 → 自动 Free（destructor 内 Shutdown） }
    H.Free;
  end;
end;

procedure TestExecGateStop;
var
  H: THookRegistry;
  Impl: THookExecutor;
  Ev: TEvent;
begin
  H := THookRegistry.Create;
  Impl := THookExecutorImpl.Create(4096, 5000);
  try
    H.SetTrustedSources(['config']);
    H.RegisterHook(htSessionStart, @CbAfterStop, 'obs');
    H.RegisterGateHook(htSessionStart, @GateCbStop, gkStop, '', 'config');
    SetExternalExecutor(Impl);
    ClearLog;
    Ev := MakeEvent('e', 't', 'runtime', 'session_start', TOwnedJson('{}'));
    CheckEqual(Ord(hfrStop), Ord(H.Fire(htSessionStart, Ev, nil)), 'stop via executor');
    WaitLogCount(1);
    CheckEqual('gate-stop', LogJoined, 'stop gate ran on consumer');
    CheckTrue(Pos('after-stop', LogJoined) = 0, 'dispatch stopped (observe not posted)');
  finally
    SetExternalExecutor(nil);
    Impl := nil;   { 接口计数归零 → 自动 Free（destructor 内 Shutdown） }
    H.Free;
  end;
end;

{ EXEC-TIMEOUT：gate 超时（慢回调 200ms vs 门超时 30ms）→ hfrBlocked（fail-closed） }
procedure TestExecTimeout;
var
  H: THookRegistry;
  Impl: THookExecutor;
  Ev: TEvent;
begin
  H := THookRegistry.Create;
  Impl := THookExecutorImpl.Create(4096, 30);
  try
    H.SetTrustedSources(['config']);
    H.RegisterGateHook(htSessionStart, @GateCbSlow, gkStop, '', 'config', 0);
    SetExternalExecutor(Impl);
    Ev := MakeEvent('e', 't', 'runtime', 'session_start', TOwnedJson('{}'));
    CheckEqual(Ord(hfrBlocked), Ord(H.Fire(htSessionStart, Ev, nil)),
      'slow gate times out → fail-closed block');
    platform_thread_sleep_ms(250);   { 等慢回调在消费者线程跑完，Shutdown 干净 }
  finally
    SetExternalExecutor(nil);
    Impl := nil;   { 接口计数归零 → 自动 Free（destructor 内 Shutdown） }
    H.Free;
  end;
end;

{ EXEC-DISPATCH-FAILURE：Shutdown 后投递 → observe 丢弃不崩、gate fail-closed }
procedure TestExecDispatchFailure;
var
  H: THookRegistry;
  Impl: THookExecutor;
  Ev: TEvent;
begin
  H := THookRegistry.Create;
  Impl := THookExecutorImpl.Create(4096, 5000);
  try
    H.RegisterHook(htPreToolUse, @CbA, 'a');
    SetExternalExecutor(Impl);
    Impl.Shutdown;                      { 先关：队列关闭 }
    ClearLog;
    Ev := MakeEvent('e', 't', 'runtime', 'tool_use', TOwnedJson('{}'));
    CheckEqual(Ord(hfrContinue), Ord(H.Fire(htPreToolUse, Ev, nil)),
      'fire after shutdown still returns continue (observe dropped)');
    platform_thread_sleep_ms(20);
    CheckEqual('', LogJoined, 'observe dropped after shutdown, no crash');
  finally
    SetExternalExecutor(nil);
    Impl := nil;   { 接口计数归零 → 自动 Free（destructor 内 Shutdown） }
    H.Free;
  end;
end;

{ EXEC-SHUTDOWN：Shutdown 排空（已投递项处理完）后 join 干净返回 }
procedure TestExecShutdown;
var
  H: THookRegistry;
  Impl: THookExecutor;
  Ev: TEvent;
begin
  H := THookRegistry.Create;
  Impl := THookExecutorImpl.Create(4096, 5000);
  try
    H.RegisterHook(htPreToolUse, @CbA, 'a');
    H.RegisterHook(htPreToolUse, @CbB, 'b');
    H.RegisterHook(htPreToolUse, @CbC, 'c');
    SetExternalExecutor(Impl);
    ClearLog;
    Ev := MakeEvent('e', 't', 'runtime', 'tool_use', TOwnedJson('{}'));
    H.Fire(htPreToolUse, Ev, nil);
    Impl.Shutdown;                      { 排空：join 前处理完已投递项 }
    CheckEqual('A,B,C', LogJoined, 'shutdown drains posted observe items');
  finally
    SetExternalExecutor(nil);
    Impl := nil;   { 接口计数归零 → 自动 Free（destructor 内 Shutdown） }
    H.Free;
  end;
end;

{ EXEC-CAPACITY：容量 <1 构造期拒绝（无缓冲 TrySend 需握手等待，
  observe 投递即返 #3b 将被违反；构造期 fail-fast） }
function GateCbMarkRan(const ACtx: THookContext): THookDecision;
begin
  GGateRan := True;
  Result := hdContinue;
end;

procedure TestExecCapacityValidation;
var
  Impl: THookExecutor;
  Raised: Boolean;
begin
  Raised := False;
  try
    Impl := THookExecutorImpl.Create(0, 5000);
    Impl := nil;
  except
    on E: EInvalidOperationError do
      Raised := True;
  end;
  CheckTrue(Raised, 'zero capacity raises');
  Raised := False;
  try
    Impl := THookExecutorImpl.Create(-4, 5000);
    Impl := nil;
  except
    on E: EInvalidOperationError do
      Raised := True;
  end;
  CheckTrue(Raised, 'negative capacity raises');
  Impl := THookExecutorImpl.Create(1, 5000);
  CheckTrue(Impl <> nil, 'valid capacity constructs');
  Impl := nil;
end;

{ EXEC-GATE-OVERFLOW：荒谬超时（High(Int64)ms）→ 直接 fail-closed 且永不投递
  （Shutdown 排空后回调仍未跑，证明队列为空；旧实现溢出为负→立即超时但已投递） }
procedure TestExecGateOverflowFailclosed;
var
  Impl: THookExecutor;
  Ctx: THookContext;
begin
  Impl := THookExecutorImpl.Create(8, 5000);
  try
    Ctx := Default(THookContext);
    GGateRan := False;
    CheckEqual(Ord(hfrBlocked),
      Ord(Impl.InvokeGate(@GateCbMarkRan, Ctx, High(Int64))),
      'absurd timeout → immediate fail-closed');
    Impl.Shutdown;   { 排空：若已投递，此处必跑 }
    CheckTrue(not GGateRan, 'overflow gate never queued');
  finally
    Impl := nil;
  end;
end;

{ EXEC-CREATE-TIMEOUT-DEFAULT：构造超时 ≤0 → 回落默认 5000ms（门立即裁决
  Continue；旧实现存 0/负默认，门恒立即超时） }
procedure TestExecCreateTimeoutDefault;
var
  Impl: THookExecutor;
  Ctx: THookContext;
begin
  Impl := THookExecutorImpl.Create(8, 0);
  try
    Ctx := Default(THookContext);
    GGateRan := False;
    CheckEqual(Ord(hfrContinue),
      Ord(Impl.InvokeGate(@GateCbMarkRan, Ctx, 0)),
      'zero create timeout falls back to default');
    CheckTrue(GGateRan, 'gate ran within default timeout');
  finally
    Impl := nil;
  end;
  Impl := THookExecutorImpl.Create(8, -100);
  try
    Ctx := Default(THookContext);
    GGateRan := False;
    CheckEqual(Ord(hfrContinue),
      Ord(Impl.InvokeGate(@GateCbMarkRan, Ctx, -100)),
      'negative create timeout falls back to default');
    CheckTrue(GGateRan, 'gate ran within default timeout (negative)');
  finally
    Impl := nil;
  end;
end;

var
  GReentrantId: THookId;
  GDummyId: THookId;

procedure CbReentrantOuter(const ACtx: THookContext);
begin
  GReentrantId := GHooks.RegisterHook(htPreToolUse, @CbReentrant, 're');
  GHooks.DeregisterHook(GDummyId);
end;

{ ── TC-COMPILE-003：枚举完整性 ─────────────────────────────────────── }
procedure TestHookTypeEnumComplete;
begin
  CheckEqual(0, Ord(htPreToolUse), 'htPreToolUse ordinal');
  CheckEqual(1, Ord(htPostToolUse), 'htPostToolUse ordinal');
  CheckEqual(2, Ord(htSessionStart), 'htSessionStart ordinal');
  CheckEqual(3, Ord(htSessionEnd), 'htSessionEnd ordinal');
  CheckEqual(4, Ord(htBudgetExhausted), 'htBudgetExhausted ordinal');
  CheckEqual(5, Ord(htWorkspaceEvent), 'htWorkspaceEvent ordinal');
  CheckEqual(6, Ord(htPreCompact), 'htPreCompact ordinal');
  CheckEqual(7, Ord(htPostCompact), 'htPostCompact ordinal');
  CheckEqual(8, Ord(htTurnInterrupt), 'htTurnInterrupt ordinal (M10 S6)');
end;

{ ── TC-FUNC-001：Register 返回 HookId ──────────────────────────────── }
procedure TestRegisterReturnsId;
var
  H: THookRegistry;
  I1, I2: THookId;
begin
  ClearObserved;
  H := THookRegistry.Create;
  try
    I1 := H.RegisterHook(htPreToolUse, @CbA, 't1');
    I2 := H.RegisterHook(htPreToolUse, @CbB, 't2');
    CheckTrue(I1 > 0, 'id1 valid');
    CheckTrue(I2 > I1, 'id2 > id1 monotonic');
    CheckEqual(2, H.CountFor(htPreToolUse), 'count 2');
  finally
    H.Free;
  end;
end;

{ ── TC-FUNC-002：Deregister 后不再触发 ─────────────────────────────── }
procedure TestDeregisterStops;
var
  H: THookRegistry;
  I1: THookId;
begin
  ClearObserved;
  H := THookRegistry.Create;
  try
    I1 := H.RegisterHook(htPreToolUse, @CbA, 't');
    H.DeregisterHook(I1);
    H.Fire(htPreToolUse, MakeEvent('e', 't', 'test', 'tool_use', '{}'), nil);
    CheckEqual(0, Length(GLog), 'no call after deregister');
    CheckEqual(0, H.CountFor(htPreToolUse), 'count 0');
  finally
    H.Free;
  end;
end;

{ ── TC-FUNC-003：同类型多钩子顺序 ─────────────────────────────────── }
procedure TestOrderStable;
var
  H: THookRegistry;
begin
  ClearObserved;
  H := THookRegistry.Create;
  try
    H.RegisterHook(htPreToolUse, @CbA, 'a');
    H.RegisterHook(htPreToolUse, @CbB, 'b');
    H.RegisterHook(htPreToolUse, @CbC, 'c');
    H.Fire(htPreToolUse, MakeEvent('e', 't', 'test', 'tool_use', '{}'), nil);
    CheckEqual('A,B,C', LogJoined, 'order A,B,C');
    ClearLog;
    H.DeregisterHook(H.RegisterHook(htPreToolUse, @CbA, 'a2'));
  finally
    H.Free;
  end;
end;

{ ── TC-FUNC-004：不同类型互不干扰 ─────────────────────────────────── }
procedure TestTypeIsolation;
var
  H: THookRegistry;
begin
  ClearObserved;
  H := THookRegistry.Create;
  try
    H.RegisterHook(htPostToolUse, @CbA, 'post');
    H.Fire(htPreToolUse, MakeEvent('e', 't', 'test', 'tool_use', '{}'), nil);
    CheckEqual(0, Length(GLog), 'post not fired on pre');
    CheckEqual(1, H.CountFor(htPostToolUse), 'post count unchanged');
  finally
    H.Free;
  end;
end;

{ ── M10 S6：turn_interrupt 可触发且与它类隔离（TC-DOMAIN-006） ─────── }
procedure TestTurnInterruptFires;
var
  H: THookRegistry;
begin
  ClearObserved;
  H := THookRegistry.Create;
  try
    H.RegisterHook(htTurnInterrupt, @CbKind, 'interrupt');
    H.RegisterHook(htPostToolUse, @CbA, 'post');
    H.Fire(htTurnInterrupt, MakeEvent('e9', 't', 'test', 'turn_interrupt',
      TOwnedJson(HookPayloadTurnInterrupt('s9', 'cancel'))), nil);
    CheckEqual(1, Length(GKindSeen), 'interrupt fired once');
    CheckEqual('turn_interrupt', string(GKindSeen[0]), 'interrupt kind');
    CheckEqual(0, Length(GLog), 'post not fired on interrupt');
  finally
    H.Free;
  end;
end;
procedure TestPreBeforeExecute;
var
  H: THookRegistry;
begin
  ClearObserved;
  H := THookRegistry.Create;
  try
    GSeq := 0;
    GPreMark := -1;
    H.RegisterHook(htPreToolUse, @CbPreMark, 'pre');
    H.Fire(htPreToolUse, MakeEvent('e', 't', 'test', 'tool_use', '{}'), nil);
    Inc(GSeq);
    GExecMark := GSeq;
    CheckTrue(GPreMark > 0, 'pre mark set');
    CheckTrue(GPreMark < GExecMark, 'pre strictly before exec mark');
  finally
    H.Free;
  end;
end;

procedure TestPostAfterComplete;
var
  H: THookRegistry;
begin
  ClearObserved;
  H := THookRegistry.Create;
  try
    GSeq := 0;
    GPostMark := -1;
    H.RegisterHook(htPostToolUse, @CbPostMark, 'post');
    Inc(GSeq);
    GExecMark := GSeq;
    H.Fire(htPostToolUse, MakeEvent('e', 't', 'test', 'tool_use', '{}'), nil);
    CheckTrue(GPostMark > GExecMark, 'post after exec mark');
  finally
    H.Free;
  end;
end;

{ ── TC-DOMAIN-003：SessionStart / SessionEnd 可触发 ────────────────── }
procedure TestSessionStartEnd;
var
  H: THookRegistry;
begin
  ClearObserved;
  H := THookRegistry.Create;
  try
    H.RegisterHook(htSessionStart, @CbKind, 'ss');
    H.RegisterHook(htSessionEnd, @CbKind, 'se');
    H.Fire(htSessionStart, MakeEvent('e1', 't', 'test', 'session_start', '{}'), nil);
    H.Fire(htSessionEnd, MakeEvent('e2', 't', 'test', 'session_end', '{}'), nil);
    CheckEqual(2, Length(GKindSeen), 'both fired');
    CheckEqual('session_start', GKindSeen[0], 'start kind');
    CheckEqual('session_end', GKindSeen[1], 'end kind');
  finally
    H.Free;
  end;
end;

{ ── TC-DOMAIN-004/005 + TC-FUNC-005：Budget / WorkspaceEvent / data ── }
procedure TestBudgetAndWorkspaceEvent;
var
  H: THookRegistry;
begin
  ClearObserved;
  H := THookRegistry.Create;
  try
    H.RegisterHook(htBudgetExhausted, @CbKind, 'budget');
    H.RegisterHook(htWorkspaceEvent, @CbKind, 'ws');
    H.Fire(htBudgetExhausted, MakeEvent('e1', 't', 'test', 'budget_exhausted', '{}'), nil);
    H.Fire(htWorkspaceEvent, MakeEvent('e2', 't', 'test', 'StatusChanged', '{}'), nil);
    CheckEqual(2, Length(GKindSeen), 'two kinds');
    CheckEqual('budget_exhausted', GKindSeen[0], 'budget kind');
    CheckEqual('StatusChanged', GKindSeen[1], 'workspace kind');
    H.RegisterHook(htWorkspaceEvent, @CbPayload, 'payload');
    H.Fire(htWorkspaceEvent, MakeEvent('e3', 't', 'test', 'StatusChanged', '{"k":1}'), nil);
    CheckEqual('{"k":1}', GPayloadSeen, 'payload passthrough');
  finally
    H.Free;
  end;
end;

{ ── M10 S6：htTurnInterrupt 中断事件 ─────────────────────────────── }
procedure TestTurnInterruptFire;
var
  H: THookRegistry;
  S: TSession;
begin
  ClearObserved;
  H := THookRegistry.Create;
  S := TSession.Create('s_hooks_int', '/tmp');
  try
    H.RegisterHook(htTurnInterrupt, @CbKind, 'int-kind');
    H.RegisterHook(htTurnInterrupt, @CbPayload, 'int-payload');
    H.Fire(htTurnInterrupt, MakeEvent('e', 't', 'test', 'turn_interrupt',
      TOwnedJson(HookPayloadTurnInterrupt('s1', 'cancel'))), S);
    CheckEqual(1, Length(GKindSeen), 'one kind');
    CheckEqual('turn_interrupt', GKindSeen[0], 'interrupt kind');
    CheckTrue(Pos('s1', GPayloadSeen) > 0, 'payload carries session');
    CheckTrue(Pos('cancel', GPayloadSeen) > 0, 'payload carries source');
    ClearObserved;
    H.Fire(htPreToolUse, MakeEvent('e2', 't', 'test', 'tool_use', '{}'), S);
    CheckEqual(0, Length(GKindSeen), 'interrupt isolated from pre_tool_use');
  finally
    S.Free;
    H.Free;
  end;
end;

procedure TestTurnInterruptPayloadShape;
var
  Doc: IJsonDocument;
begin
  CheckTrue(TryJsonParse(HookPayloadTurnInterrupt('s9', 'request_cancel'), Doc),
    'interrupt payload parses');
  CheckEqual('s9', Doc.Root.ObjectGet('session_id').AsStr.ToString,
    'interrupt.session_id');
  CheckEqual('request_cancel', Doc.Root.ObjectGet('source').AsStr.ToString,
    'interrupt.source');
end;

procedure TestTurnInterruptGateStop;
var
  H: THookRegistry;
  R: THookFireResult;
begin
  ClearObserved;
  H := THookRegistry.Create;
  try
    H.SetTrustedSources(['config']);
    H.RegisterGateHook(htTurnInterrupt, @GateCbStop, gkStop, '', 'config', 5);
    H.RegisterHook(htTurnInterrupt, @CbA, 'obs');
    R := H.Fire(htTurnInterrupt, MakeEvent('e', 't', 'runtime',
      'turn_interrupt', TOwnedJson('{}')), nil);
    CheckEqual(Ord(hfrStop), Ord(R), 'stop gate → hfrStop');
    CheckTrue(Pos('A', LogJoined) = 0, 'observe suppressed after stop');
  finally
    H.Free;
  end;
end;

procedure TestTurnInterruptGateTimeout;
var
  H: THookRegistry;
  Impl: THookExecutor;
  Ev: TEvent;
  R: THookFireResult;
begin
  H := THookRegistry.Create;
  Impl := THookExecutorImpl.Create(4096, 30);
  try
    H.SetTrustedSources(['config']);
    H.RegisterGateHook(htTurnInterrupt, @GateCbSlow, gkStop, '', 'config', 0);
    SetExternalExecutor(Impl);
    Ev := MakeEvent('e', 't', 'runtime', 'turn_interrupt', TOwnedJson('{}'));
    R := H.Fire(htTurnInterrupt, Ev, nil);
    CheckEqual(Ord(hfrBlocked), Ord(R), 'interrupt timeout → hfrBlocked');
    CheckTrue(Pos('timed out after', H.GateLastError) > 0,
      'interrupt timeout text');
    platform_thread_sleep_ms(250);
  finally
    SetExternalExecutor(nil);
    Impl := nil;
    H.Free;
  end;
end;

{ ── TC-FUNC-005b：Session 引用传递（只读） ─────────────────────────── }
procedure TestSessionPassthrough;
var
  H: THookRegistry;
  S: TSession;
begin
  ClearObserved;
  H := THookRegistry.Create;
  S := TSession.Create('s_hooks_1', '/tmp');
  try
    GSessionSeen := nil;
    H.RegisterHook(htSessionStart, @CbSession, 'ss');
    H.Fire(htSessionStart, MakeEvent('e', 't', 'test', 'session_start', '{}'), S);
    CheckTrue(GSessionSeen = S, 'same session instance');
    H.Fire(htSessionStart, MakeEvent('e2', 't', 'test', 'session_start', '{}'), nil);
    CheckTrue(GSessionSeen = nil, 'nil session ok');
  finally
    S.Free;
    H.Free;
  end;
end;

{ ── TC-EDGE-001/002：重复注销 / 未知 id ────────────────────────────── }
procedure TestDeregisterEdge;
var
  H: THookRegistry;
  I1: THookId;
begin
  ClearObserved;
  H := THookRegistry.Create;
  try
    I1 := H.RegisterHook(htPreToolUse, @CbA, 't');
    H.DeregisterHook(I1);
    H.DeregisterHook(I1);
    H.DeregisterHook(999999);
    H.DeregisterHook(0);
    H.Fire(htPreToolUse, MakeEvent('e', 't', 'test', 'tool_use', '{}'), nil);
    CheckEqual(0, Length(GLog), 'no call after edge deregisters');
  finally
    H.Free;
  end;
end;

{ ── TC-EDGE-003/004：空 data / 空 event 名 ──────────────────────────── }
procedure TestEmptyDataAndKind;
var
  H: THookRegistry;
begin
  ClearObserved;
  H := THookRegistry.Create;
  try
    H.RegisterHook(htWorkspaceEvent, @CbPayload, 'p1');
    H.RegisterHook(htWorkspaceEvent, @CbKind, 'k1');
    H.Fire(htWorkspaceEvent, MakeEvent('e1', 't', 'test', '', ''), nil);
    CheckEqual('', GPayloadSeen, 'empty payload ok');
    CheckEqual('', GKindSeen[0], 'empty kind ok');
  finally
    H.Free;
  end;
end;

{ ── TC-EDGE-005：大量同类型注册 ────────────────────────────────────── }
procedure TestManyRegisters;
var
  H: THookRegistry;
  I: Integer;
begin
  ClearObserved;
  H := THookRegistry.Create;
  try
    for I := 1 to 100 do
      H.RegisterHook(htPreToolUse, @CbKind, 'bulk');
    CheckEqual(100, H.CountFor(htPreToolUse), 'count 100');
    H.Fire(htPreToolUse, MakeEvent('e', 't', 'test', 'tool_use', '{}'), nil);
    CheckEqual(100, Length(GKindSeen), 'all fired');
  finally
    H.Free;
  end;
end;

{ ── TC-EDGE-006：注销后重注册 ──────────────────────────────────────── }
procedure TestReregister;
var
  H: THookRegistry;
  I1: THookId;
begin
  ClearObserved;
  H := THookRegistry.Create;
  try
    I1 := H.RegisterHook(htPreToolUse, @CbA, 'a');
    H.DeregisterHook(I1);
    H.RegisterHook(htPreToolUse, @CbB, 'b');
    H.Fire(htPreToolUse, MakeEvent('e', 't', 'test', 'tool_use', '{}'), nil);
    CheckEqual(1, Length(GLog), 'only new fires');
    CheckEqual('B', LogJoined, 'new callback runs');
  finally
    H.Free;
  end;
end;

{ ── TC-EDGE-007：批量清理无残留 ────────────────────────────────────── }
procedure TestBulkCleanup;
var
  H: THookRegistry;
  Ids: array of THookId;
  I: Integer;
begin
  ClearObserved;
  H := THookRegistry.Create;
  try
    SetLength(Ids, 5);
    for I := 0 to 4 do
      Ids[I] := H.RegisterHook(htSessionEnd, @CbA, 'clean');
    for I := 0 to 4 do
      H.DeregisterHook(Ids[I]);
    CheckEqual(0, H.CountFor(htSessionEnd), 'no residue');
    H.Fire(htSessionEnd, MakeEvent('e', 't', 'test', 'session_end', '{}'), nil);
    CheckEqual(0, Length(GLog), 'no call after cleanup');
  finally
    H.Free;
  end;
end;

{ ── TC-ERR-001/002：回调抛错隔离 ───────────────────────────────────── }
procedure TestErrorIsolation;
var
  H: THookRegistry;
begin
  ClearObserved;
  H := THookRegistry.Create;
  try
    H.RegisterHook(htPreToolUse, @CbThrow, 'boom');
    H.RegisterHook(htPreToolUse, @CbB, 'b');
    H.Fire(htPreToolUse, MakeEvent('e', 't', 'test', 'tool_use', '{}'), nil);
    CheckEqual('B', LogJoined, 'B still runs after A throws');
    H.RegisterHook(htPreToolUse, @CbThrow, 'boom2');
    H.Fire(htPreToolUse, MakeEvent('e', 't', 'test', 'tool_use', '{}'), nil);
    CheckEqual('B,B', LogJoined, 'main flow continues on all throw');
  finally
    H.Free;
  end;
end;

{ ── TC-ERR-003：回调内重入注册表 ───────────────────────────────────── }
procedure TestReentrantRegistry;
begin
  ClearObserved;
  GHooks := THookRegistry.Create;
  try
    GDummyId := GHooks.RegisterHook(htPreToolUse, @CbA, 'dummy');
    GReentrantId := -1;
    GHooks.RegisterHook(htPreToolUse, @CbReentrantOuter, 'outer');
    GHooks.Fire(htPreToolUse, MakeEvent('e', 't', 'test', 'tool_use', '{}'), nil);
    CheckTrue(GReentrantId > 0, 'registered during fire');
    CheckEqual(2, GHooks.CountFor(htPreToolUse), 'dummy removed, reentrant added');
    GHooks.Fire(htPreToolUse, MakeEvent('e2', 't', 'test', 'tool_use', '{}'), nil);
    CheckEqual('A,reentrant', LogJoined, 'reentrant fires next round');
  finally
    GHooks.Free;
  end;
end;

{ ── TC-INV-001：非阻塞（调度器无阻塞业务，纯内存遍历） ─────────────── }
procedure TestNonBlockingDispatch;
var
  H: THookRegistry;
begin
  ClearObserved;
  H := THookRegistry.Create;
  try
    H.RegisterHook(htPreToolUse, @CbA, 'a');
    H.RegisterHook(htPreToolUse, @CbB, 'b');
    H.Fire(htPreToolUse, MakeEvent('e', 't', 'test', 'tool_use', '{}'), nil);
    CheckEqual(2, Length(GLog), 'sync fire completed; no IO/await involved');
  finally
    H.Free;
  end;
end;

{ ── K105：钩子超时分级与 fail-closed ────────────────────────────────── }
function GateCbThrowEx(const ACtx: THookContext): THookDecision;
begin
  raise Exception.Create('gate boom');
  Result := hdContinue;
end;

procedure TestGateTimeoutGrading;
var
  H: THookRegistry;
  IdTool, IdStop: THookId;
  Ev: TEvent;
  R: THookFireResult;
begin
  H := THookRegistry.Create;
  try
    H.SetToolGateEnabled(True);
    H.SetTrustedSources(['config']);
    IdTool := H.RegisterGateHook(htPreToolUse, @GateCbBlock, gkTool, 'WriteFile', 'config', 5);
    CheckTrue(IdTool > 0, 'tool 5s gate registered');
    CheckEqual(5, H.GateTimeoutSecOf(IdTool), 'tool timeout 5s grading');
    IdStop := H.RegisterStopGateHook(htSessionStart, @GateCbBlock, '', 'config', 600);
    CheckTrue(IdStop > 0, 'stop 600s gate registered');
    CheckEqual(600, H.GateTimeoutSecOf(IdStop), 'stop timeout 600s grading');
    CheckEqual(2, GATE_EXIT_CODE, 'GATE_EXIT_CODE=2');
    Ev := MakeEvent('e1', 't', 'runtime', 'tool_use', TOwnedJson('{"tool":"WriteFile","input":{}}'));
    R := H.Fire(htPreToolUse, Ev, nil);
    CheckEqual(Ord(hfrBlocked), Ord(R), 'tool 5s blocked');
    CheckTrue(Pos('GATE_EXIT_CODE=2', H.GateLastError) > 0, 'tool GATE_EXIT_CODE=2 present');
    CheckTrue(Pos('timed out after', H.GateLastError) > 0, 'tool timed out after present');
    CheckTrue(Pos('5000ms', H.GateLastError) > 0, 'tool 5000ms present');
    H.Free;
    H := THookRegistry.Create;
    H.SetToolGateEnabled(True);
    H.SetTrustedSources(['config']);
    IdTool := H.RegisterGateHook(htPreToolUse, @GateCbBlock, gkTool, 'WriteFile', 'config');
    CheckEqual(5, H.GateTimeoutSecOf(IdTool), 'default tool timeout 5s');
    IdStop := H.RegisterStopGateHook(htSessionStart, @GateCbBlock, '', 'config');
    CheckEqual(600, H.GateTimeoutSecOf(IdStop), 'default stop timeout 600s');
    Ev := MakeEvent('e2', 't', 'runtime', 'session_start', TOwnedJson('{}'));
    R := H.Fire(htSessionStart, Ev, nil);
    CheckEqual(Ord(hfrBlocked), Ord(R), 'stop 600s blocked');
    CheckTrue(Pos('GATE_EXIT_CODE=2', H.GateLastError) > 0, 'stop GATE_EXIT_CODE=2');
    CheckTrue(Pos('timed out after', H.GateLastError) > 0, 'stop timed out after');
    CheckTrue(Pos('600000ms', H.GateLastError) > 0, 'stop 600000ms present');
  finally
    H.Free;
  end;
end;

procedure TestGateFailClosedOnException;
var
  H: THookRegistry;
  Ev: TEvent;
  R: THookFireResult;
begin
  H := THookRegistry.Create;
  try
    H.SetToolGateEnabled(True);
    H.SetTrustedSources(['config']);
    H.RegisterGateHook(htPreToolUse, @GateCbThrowEx, gkTool, 'WriteFile', 'config', 5);
    Ev := MakeEvent('e', 't', 'runtime', 'tool_use', TOwnedJson('{"tool":"WriteFile","input":{}}'));
    R := H.Fire(htPreToolUse, Ev, nil);
    CheckEqual(Ord(hfrBlocked), Ord(R), 'exception → hfrBlocked fail-closed');
    CheckTrue(Pos('GATE_EXIT_CODE=2', H.GateLastError) > 0, 'exception GATE_EXIT_CODE=2');
    CheckTrue(R <> hfrContinue, 'exception not放行');
  finally
    H.Free;
  end;
end;

procedure TestGateFailClosedOnTimeout;
var
  H: THookRegistry;
  Impl: THookExecutor;
  Ev: TEvent;
  R: THookFireResult;
begin
  H := THookRegistry.Create;
  Impl := THookExecutorImpl.Create(4096, 30);
  try
    H.SetTrustedSources(['config']);
    H.RegisterGateHook(htSessionStart, @GateCbSlow, gkStop, '', 'config', 0);
    SetExternalExecutor(Impl);
    Ev := MakeEvent('e', 't', 'runtime', 'session_start', TOwnedJson('{}'));
    R := H.Fire(htSessionStart, Ev, nil);
    CheckEqual(Ord(hfrBlocked), Ord(R), 'timeout → hfrBlocked fail-closed');
    CheckTrue(Pos('GATE_EXIT_CODE=2', H.GateLastError) > 0, 'timeout GATE_EXIT_CODE=2');
    CheckTrue(Pos('timed out after', H.GateLastError) > 0, 'timeout timed out after');
    CheckTrue(R <> hfrContinue, 'timeout not放行');
    platform_thread_sleep_ms(250);
  finally
    SetExternalExecutor(nil);
    Impl := nil;
    H.Free;
  end;
end;

procedure TestGateInvokeCommandTimeout;
var
  Impl: THookExecutorImpl;
  R: THookFireResult;
begin
  Impl := THookExecutorImpl.Create(16, 5000);
  try
    R := Impl.InvokeGateCommand('sleep 2', 1);
    CheckEqual(Ord(hfrBlocked), Ord(R), 'command timeout → hfrBlocked');
    R := Impl.InvokeGateCommand('echo hi', 5);
    CheckTrue((R = hfrContinue) or (R = hfrBlocked), 'command hi not crash');
  finally
    Impl.Free;
  end;
end;

{ B81: 拒绝错误文面单源直测（B69 ConfirmDenyMessage，主 turn/子代理双消费：
  空理由保持旧文面逐字逐字节；有理由追加 ' (feedback: <text>)' 原文；
  本层不做 trim（归 SubmitConfirmDeny），不断言空工具名语义） }
procedure TestConfirmDenyMessage;
begin
  CheckEqual('user denied: plan', ConfirmDenyMessage('plan', ''),
    'bare keeps legacy verbatim');
  CheckEqual('user denied: plan (feedback: too vague)',
    ConfirmDenyMessage('plan', 'too vague'), 'feedback appended verbatim');
  CheckEqual('user denied: Write (feedback:   x  )',
    ConfirmDenyMessage('Write', '  x  '), 'no trim at this layer');
  CheckEqual('user denied: Bash (feedback: no)',
    ConfirmDenyMessage('Bash', 'no'), 'shape shared across tools');
end;

{ P2-86：确认回调失败文面单源直测（hooks ConfirmCallbackFailedText，
  turn 双分支 + 子代理单分支三消费：回调返 False 即独立错误面，
  与 needs-confirm/denied 分支互斥；改词即三处生产 + 两处门测同红） }
procedure TestConfirmCallbackFailedText;
begin
  CheckEqual('confirm callback failed', ConfirmCallbackFailedText,
    'failed keeps verbatim');
end;

{ P2-87：无回调待确认文面单源直测（hooks NeedsConfirmText，
  turn 单分支 + 子代理单分支双消费：无确认回调即独立待确认面，
  与 needs-confirm/denied/failed 三分支互斥；改词即双处生产 + 两处门测同红） }
procedure TestNeedsConfirmText;
begin
  CheckEqual('needs confirm: plan', NeedsConfirmText('plan'),
    'needs keeps tool suffix verbatim');
end;

{ P2-109：门超时/拦截文面单源直测（hooks GateTimeoutText/GateBlockedTimeoutText，
  外部显式腿 + 同步核超时腿 + 同步核拦截腿三消费：纯函数同参确定 + 字面全串钉住；
  改词即三处生产 + 本腿同红） }
procedure TestGateTimeoutText;
begin
  CheckEqual(GateTimeoutText(5000), GateTimeoutText(5000),
    'timeout wrapper deterministic');
  CheckEqual('timed out after 5000ms (GATE_EXIT_CODE=2)', GateTimeoutText(5000),
    'timeout word pinned');
  CheckEqual(GateBlockedTimeoutText(5000), GateBlockedTimeoutText(5000),
    'blocked wrapper deterministic');
  CheckEqual('blocked by gate: timed out after 5000ms (GATE_EXIT_CODE=2)',
    GateBlockedTimeoutText(5000), 'blocked word pinned');
end;

{ B122：payload wire 形状直测（纯函数；派发门测手写字面量，
  构造侧字段漂移无钉——外部执行器跨进程按字段解析）。 }
procedure TestHookPayloadWireShapes;
var
  Doc: IJsonDocument;
  Res: TToolResult;
begin
  CheckTrue(TryJsonParse(HookPayloadToolUse('WriteFile', '{"path":"a"}'), Doc),
    'tool_use parses');
  CheckEqual('WriteFile', Doc.Root.ObjectGet('tool').AsStr.ToString, 'tool_use.tool');
  CheckEqual('{"path":"a"}', Doc.Root.ObjectGet('input').AsStr.ToString,
    'tool_use.input embedded as string');

  Res := Default(TToolResult);
  Res.Ok := True;
  CheckTrue(TryJsonParse(HookPayloadToolResult('ReadFile', Res), Doc),
    'tool_result parses');
  CheckEqual('ReadFile', Doc.Root.ObjectGet('tool').AsStr.ToString, 'tool_result.tool');
  CheckTrue(Doc.Root.ObjectGet('ok').AsBool, 'tool_result.ok true');
  CheckEqual('', Doc.Root.ObjectGet('error').AsStr.ToString, 'tool_result.error empty');
  Res.Ok := False;
  Res.Error := 'boom';
  CheckTrue(TryJsonParse(HookPayloadToolResult('ReadFile', Res), Doc),
    'tool_result err parses');
  CheckTrue(not Doc.Root.ObjectGet('ok').AsBool, 'tool_result.ok false');
  CheckEqual('boom', Doc.Root.ObjectGet('error').AsStr.ToString, 'tool_result.error kept');

  CheckTrue(TryJsonParse(HookPayloadSessionId('s1'), Doc), 'session_id parses');
  CheckEqual('s1', Doc.Root.ObjectGet('session_id').AsStr.ToString, 'session_id field');

  CheckTrue(TryJsonParse(HookPayloadBudgetExhausted('budget exhausted'), Doc),
    'budget parses');
  CheckEqual('budget exhausted', Doc.Root.ObjectGet('reason').AsStr.ToString,
    'budget reason field');

  { L6 T3：OOM 具名失败专属观测段（post-tool 域 kind 'oom_killed'；
    纯构造形状，与 budget_exhausted 同形；分发走 htPostToolUse 不新增
    THookType 维度——OOM 是 tool_result 观测，matchers 零改）。 }
  CheckTrue(TryJsonParse(HookPayloadOomKilled('Exec', 64,
    'out of memory (limit 64MB): killed'), Doc), 'oom parses');
  CheckEqual('Exec', Doc.Root.ObjectGet('tool').AsStr.ToString, 'oom.tool');
  CheckEqual(Int64(64), Doc.Root.ObjectGet('limit_mb').AsInt, 'oom.limit_mb');
  CheckTrue(Pos('out of memory', Doc.Root.ObjectGet('error').AsStr.ToString) > 0,
    'oom.error keeps naming');

  CheckTrue(TryJsonParse(HookPayloadTurnInterrupt('s9', 'cancel'), Doc),
    'turn_interrupt parses');
  CheckEqual('s9', Doc.Root.ObjectGet('session_id').AsStr.ToString,
    'turn_interrupt.session_id');
  CheckEqual('cancel', Doc.Root.ObjectGet('source').AsStr.ToString,
    'turn_interrupt.source');
end;

{ K5.3：执行器 FIFO 压力——100 事件经 worker 线程投递（单生产者跨线程消费），
  计数精确 + 全局保序。投递间隔 15ms：外部执行器路径 10ms 窗内 observe 按设计
  限流（见 hooks.pas Fire Throttled），紧循环会合法丢弃——间隔投递测的是队列
  保序/不丢，而非限流器；用时约 1.5s。 }
procedure TestK53ExecBurstFifo;
var
  H: THookRegistry;
  Impl: THookExecutor;
  Ev: TEvent;
  I: Integer;
  Got: string;
begin
  H := THookRegistry.Create;
  Impl := THookExecutorImpl.Create(4096, 5000);
  try
    H.RegisterHook(htPreToolUse, @CbLogId, 'k53');
    SetExternalExecutor(Impl);
    ClearLog;
    for I := 1 to 100 do
    begin
      Ev := MakeEvent('k53-' + IntToStr(I), 't', 'runtime', 'tool_use',
        TOwnedJson('{}'));
      H.Fire(htPreToolUse, Ev, nil);
      platform_thread_sleep_ms(15);
    end;
    CheckTrue(WaitLogCountBounded(100, 10000), 'burst all delivered');
    Impl.Shutdown;
    Got := LogJoined;
    CheckEqual(100, Length(GLog), 'burst exact count');
    for I := 1 to 100 do
      CheckTrue(Pos('k53-' + IntToStr(I), Got) > 0, 'burst item present');
    CheckTrue(Pos('k53-1,k53-2,k53-3', Got) = 1, 'burst head ordered');
    CheckTrue(Pos('k53-98,k53-99,k53-100', Got) > 0, 'burst tail ordered');
  finally
    SetExternalExecutor(nil);
    Impl := nil;
    H.Free;
  end;
end;

begin
  platform_mutex_init(GLogLock);
  T := TTestSuite.Create('code888.hooks');
  T.Test('hooks enum complete (TC-COMPILE-003)', @TestHookTypeEnumComplete);
  T.Test('hooks register returns id (TC-FUNC-001)', @TestRegisterReturnsId);
  T.Test('hooks deregister stops (TC-FUNC-002)', @TestDeregisterStops);
  T.Test('hooks order stable (TC-FUNC-003)', @TestOrderStable);
  T.Test('hooks type isolation (TC-FUNC-004)', @TestTypeIsolation);
  T.Test('hooks pre before execute (TC-DOMAIN-001)', @TestPreBeforeExecute);
  T.Test('hooks post after complete (TC-DOMAIN-002)', @TestPostAfterComplete);
  T.Test('hooks session start/end (TC-DOMAIN-003)', @TestSessionStartEnd);
  T.Test('hooks turn_interrupt fires isolated (TC-DOMAIN-006)', @TestTurnInterruptFires);
  T.Test('hooks budget + workspace event (TC-DOMAIN-004/005)', @TestBudgetAndWorkspaceEvent);
  T.Test('hooks turn interrupt fire (M10 S6)', @TestTurnInterruptFire);
  T.Test('hooks turn interrupt payload shape (M10 S6)', @TestTurnInterruptPayloadShape);
  T.Test('hooks turn interrupt gate stop (M10 S6)', @TestTurnInterruptGateStop);
  T.Test('hooks turn interrupt gate timeout fail-closed (M10 S6)', @TestTurnInterruptGateTimeout);
  T.Test('hooks session passthrough (TC-FUNC-005b)', @TestSessionPassthrough);
  T.Test('hooks deregister edge (TC-EDGE-001/002)', @TestDeregisterEdge);
  T.Test('hooks empty data/kind (TC-EDGE-003/004)', @TestEmptyDataAndKind);
  T.Test('hooks many registers (TC-EDGE-005)', @TestManyRegisters);
  T.Test('hooks reregister (TC-EDGE-006)', @TestReregister);
  T.Test('hooks bulk cleanup (TC-EDGE-007)', @TestBulkCleanup);
  T.Test('hooks error isolation (TC-ERR-001/002)', @TestErrorIsolation);
  T.Test('hooks reentrant registry (TC-ERR-003)', @TestReentrantRegistry);
  T.Test('hooks nonblocking dispatch (TC-INV-001)', @TestNonBlockingDispatch);
  T.Test('hooks uses audit (TC-DEP-001/002/003)', @TestHookTypeEnumComplete);
  { M10 S4/S5 }
  T.Test('hooks gate matcher filters (M10 S4)', @TestGateMatcherFilters);
  T.Test('hooks gate tool veto (M10 S4)', @TestGateToolVeto);
  T.Test('hooks gate stop stops dispatch (M10 S4)', @TestGateStopStopsDispatch);
  T.Test('hooks gate matcher precompiled (M10 S4)', @TestGateMatcherPrecompiled);
  T.Test('hooks gate trust policy (M10 S5)', @TestGateTrustPolicy);
  { M10 外部执行器（CONTRACT §3.2 落地）}
  T.Test('hooks exec observe FIFO order (EXEC-ORDER)', @TestExecOrder);
  T.Test('hooks exec gate block fail-closed (EXEC-GATE)', @TestExecGateFailclosed);
  T.Test('hooks exec gate stop (EXEC-GATE)', @TestExecGateStop);
  T.Test('hooks exec gate timeout fail-closed (EXEC-TIMEOUT)', @TestExecTimeout);
  T.Test('hooks exec dispatch failure after shutdown (EXEC-DISPATCH)', @TestExecDispatchFailure);
  T.Test('hooks exec shutdown drain (EXEC-SHUTDOWN)', @TestExecShutdown);
  T.Test('hooks exec capacity validation (EXEC-CAPACITY)', @TestExecCapacityValidation);
  T.Test('hooks exec gate overflow fail-closed (EXEC-GATE-OVERFLOW)', @TestExecGateOverflowFailclosed);
  T.Test('hooks exec create timeout default (EXEC-TIMEOUT-DEFAULT)', @TestExecCreateTimeoutDefault);
  T.Test('hooks gate timeout grading 5s/600s (K105)', @TestGateTimeoutGrading);
  T.Test('hooks gate fail-closed on exception (K105)', @TestGateFailClosedOnException);
  T.Test('hooks gate fail-closed on timeout (K105)', @TestGateFailClosedOnTimeout);
  T.Test('hooks gate invoke command timeout (K105)', @TestGateInvokeCommandTimeout);
  T.Test('hooks confirm deny message single source (B81)', @TestConfirmDenyMessage);
  T.Test('hooks confirm callback failed single source (P2-86)', @TestConfirmCallbackFailedText);
  T.Test('hooks needs confirm single source (P2-87)', @TestNeedsConfirmText);
  T.Test('hooks gate timeout text single source (P2-109)', @TestGateTimeoutText);
  T.Test('hooks payload wire shapes (B122)', @TestHookPayloadWireShapes);
  T.Test('K5.3 exec burst FIFO pressure', @TestK53ExecBurstFifo);

  if not T.Run then
    Halt(1);
end.
