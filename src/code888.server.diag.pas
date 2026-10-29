unit code888.server.diag;

{**
 * server/diag — 诊断与崩溃最小面（K6.6，server+cli 消费；otel 明确不做）。
 *
 * 最小件：崩溃转储纯构造 + 版本化落盘（`<base>/crashes/<id>.txt`，
 * 永不进会话目录；base 空/不可写即 fail-closed False）+ 诊断快照
 * （版本行 + 各模块错误码清单查询口）。
 * 正常路径零开销（纯函数，无后台线程/采样）。
 * 对照 crash-handler 最小思想（借转储义；拒常驻监控）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.version,
  code888.runtime.sched;

const
  kDiagCrashDir = 'crashes';
  kDiagCrashCap = 65536;      { 转储文本帽（超帽截断标记） }

{ 崩溃转储文本（纯函数：版本行 + 时间 + 类名 + 消息；超帽截断标记） }
function CrashDumpText(const AClassName, AMessage, ATs: string): string;
{ 转储路径（base 空即 ''；id 含路径分隔符即 ''，防穿越） }
function CrashDumpPath(const ABase, AId: string): string;
{ 落盘（False=base 非法/不可写，不抛；True 即路径有效） }
function CrashDumpWrite(const ABase, AId, AText: string): Boolean;
{ K17 通知类型化（grok ToolNotification 最小义：类型枚举 + send_* 锁步）。
  枚举冻结：tnProgress/tnTerminal/tnLog/tnError/tnCancelled 五值；
  发送端五面（SendProgress/SendTerminal/SendLog/SendError/SendCancelled）
  与枚举一一锁步（DiagNotificationSendFaces 长度恒 = 5，见门测锁步断言）。
  wire 不变：本单元只出纯文本行，不做传输。 }
type
  TDiagNotificationKind = (tnProgress, tnTerminal, tnLog, tnError, tnCancelled);

function DiagNotificationToStr(AKind: TDiagNotificationKind): string;
function TryStrToDiagNotification(const S: string; out AKind: TDiagNotificationKind): Boolean;
{ 发送面清单（五面，与枚举同序；改枚举必须同步改本清单，否则锁步门测即红） }
function DiagNotificationSendFaces: string;
{ 通知行（纯函数：kind=xxx + message；message 为空即 ''，不抛） }
function DiagNotificationLine(AKind: TDiagNotificationKind; const AMessage: string): string;
{ 诊断快照（版本行 + 已登记模块错误码面清单；纯文本，多行） }
function DiagSnapshot: string;
{ D 章 T4：调度快照行纯构造（调用方传入数值，本单元零锁零 IO；
  shed/dropped 由 daemon 经 TurnStats 配对读，门侧运行/排队/峰值由门快照读；
  diag-coverage 仍只留指针）。
  D2-T6：waitMs 加法键（旧函数恒记 wait=-1 未知；新函数 WithWait 显式传值，
  DiagSchedLiveLine 经门 LastWaitMs 传实测；旧 substring 断言保持绿）。 }
function DiagSchedLine(ARunningGlobal, AQueuedGlobal, APeakGlobal,
  AShedTurn, AShutdownDropped: Int64): string;
function DiagSchedLineWithWait(ARunningGlobal, AQueuedGlobal, APeakGlobal,
  AShedTurn, AShutdownDropped, AWaitMs: Int64): string;
{ E-T4：等位深度 + 失衡计数一屏行（WithWait 六参 + waitdepth/unbalanced；
  持锁快照 TurnWaitDepthSnapshot 与门 UnbalancedCount 由 daemon 侧传入，
  本函数只做文本装配；旧 WithWait 语义不动）。 }
function DiagSchedLineWithQueue(ARunningGlobal, AQueuedGlobal, APeakGlobal,
  AShedTurn, AShutdownDropped, AWaitMs, AWaitDepth, AUnbalanced: Int64): string;
{ D2-T8：一屏组合纯函数（sched 行 + delivery 行，两行一屏；复用上列两纯构造，
  本函数只做换行拼接，不读锁不读 IO；daemon 侧以 TurnStats + DeliveryStats
  实数调，门测断言双行齐）。 }
function DiagSchedDeliveryCombo(const ASchedLine, ADeliveryLine: string): string;
{ D3 本地双端深化（S4/送达等式可观测）：送达等式快照行纯构造。
  调用方传入五桶数值（ConnDeliveryStats/RelayStatsSnapshot 配对读），本函数
  只做文本装配（balanced = Enq-Flushed-PumpLost-SlowDrop-DetachLost 差值为 0；
  DropClosed 为帧数口径，只展示 dropclosed_frames 列，不进字节加法）；
  数值由调用方快照传入，本单元零锁零 IO；diag-coverage 仍只留指针。 }
function DiagDeliveryLine(AEnqueued, AFlushed, APumpLost, ASlowDrop,
  ADetachLost: Int64; ADropClosedFrames: Int64): string;
{ M14-L5-⑤ T-B：溢出可观测快照行纯构造（调用方传入两溢出计数，本单元零锁
  零 IO；cap 值见 stats/audit 单元，diag-coverage 只留指针）。 }
function DiagOverflowLine(AStatsDroppedKeys, AAuditDroppedOldest: Int64): string;
{ M14-L5-⑤ T-D：租户级送达等式快照行纯构造（tenant 归属 + balanced 判据；
  判据与 daemon.TenantDeliveryBalanced 同形，空 tenant 即本地聚合键）。 }
function DiagTenantDeliveryLine(const ATenant: string; ABalanced: Boolean): string;
{ L3 codeServer888 §6 kill-9 恢复谓词（纯面先行；真相重放 + 席位重建）。
  启动时会话真相只从 events.jsonl 重载（已落盘即重放），在飞一律按取消/
  重放处理（isReplay 去重兜底），排队位与出站余量不恢复（门席位随新
  TSessionGateTable 重建）。本谓词即该策略的可断言形态；调用方为启动
  恢复装配（见 daemon 收尾/装配注记）。 }
type
  TKillRecoveryAction = (kraReplay, kraCancelMark, kraDrop);

{ 恢复分类：已落盘即重放；在飞未落盘即取消标记；排队未准入/出站余量即丢弃。 }
function KillRecoveryAction(ACommitted, AWasInFlight: Boolean): TKillRecoveryAction;
{ 排队位与出站余量不恢复（冻结 False；门席位重建代替恢复）。 }
const
  kKillRecoveryRestoresQueue = False;

{ L3/T6 门持有超时（纯面；调用方经 gate.HoldMs 传入持有毫秒）。
  持有超窗即超时（调用方记数 + 强制放行，后到仍 FIFO）；超时 <=0 永不超时；
  持有 <=0（空闲）永不超时。 }
const
  kGateHoldTimeoutMs: Int64 = 600000;

function GateHoldTimedOut(AHoldMs, ATimeoutMs: Int64): Boolean;

implementation

uses
  nextpas.core.exception,
  nextpas.core.text.conv,
  nextpas.core.fs,
  nextpas.core.path,
  { G-34：内建剖面快照（默认 off；开启才追加，关闭态输出逐字不变）。 }
  code888.diag.profile;

function KillRecoveryAction(ACommitted, AWasInFlight: Boolean): TKillRecoveryAction;
begin
  if ACommitted then
    Exit(kraReplay);
  if AWasInFlight then
    Exit(kraCancelMark);
  Result := kraDrop;
end;

{ L3/T6：门持有超时判定（纯算；调用方传 HoldMs 实测 + 具名超时）。 }
function GateHoldTimedOut(AHoldMs, ATimeoutMs: Int64): Boolean;
begin
  if ATimeoutMs <= 0 then
    Exit(False);
  if AHoldMs <= 0 then
    Exit(False);
  Result := AHoldMs > ATimeoutMs;
end;

function CrashDumpText(const AClassName, AMessage, ATs: string): string;
var
  S: string;
begin
  S := Code888VersionLine + #10 +
    'ts=' + ATs + #10 +
    'class=' + AClassName + #10 +
    'message=' + AMessage + #10;
  if Length(S) > kDiagCrashCap then
    S := Copy(S, 1, kDiagCrashCap) + '...[truncated]';
  Result := S;
end;

function CrashDumpPath(const ABase, AId: string): string;
begin
  Result := '';
  if (ABase = '') or (AId = '') then
    Exit;
  if (Pos('/', AId) > 0) or (Pos('\', AId) > 0) or (Pos('..', AId) > 0) then
    Exit;
  Result := PathJoin(PathJoin(ABase, kDiagCrashDir), AId + '.txt');
end;

function CrashDumpWrite(const ABase, AId, AText: string): Boolean;
var
  LPath: string;
begin
  Result := False;
  LPath := CrashDumpPath(ABase, AId);
  if LPath = '' then
    Exit;
  try
    MkdirAll(PathJoin(ABase, kDiagCrashDir), PermDirDefault);
  except
    on E: Exception do
      Exit;
  end;
  try
    WriteFileText(LPath, AText);
  except
    on E: Exception do
      Exit;
  end;
  Result := True;
end;

function DiagNotificationToStr(AKind: TDiagNotificationKind): string;
begin
  case AKind of
    tnProgress: Result := 'progress';
    tnTerminal: Result := 'terminal';
    tnLog: Result := 'log';
    tnError: Result := 'error';
    tnCancelled: Result := 'cancelled';
  end;
end;

function TryStrToDiagNotification(const S: string; out AKind: TDiagNotificationKind): Boolean;
begin
  Result := True;
  if S = 'progress' then AKind := tnProgress
  else if S = 'terminal' then AKind := tnTerminal
  else if S = 'log' then AKind := tnLog
  else if S = 'error' then AKind := tnError
  else if S = 'cancelled' then AKind := tnCancelled
  else Result := False;
end;

function DiagNotificationSendFaces: string;
begin
  Result := 'SendProgress,SendTerminal,SendLog,SendError,SendCancelled';
end;

function DiagNotificationLine(AKind: TDiagNotificationKind; const AMessage: string): string;
begin
  if AMessage = '' then
    Result := ''
  else
    Result := 'kind=' + DiagNotificationToStr(AKind) + ' message=' + AMessage;
end;

{ D 章 T4：门侧实时行（进程共享门快照；shed/dropped 本层无数，记 -1，
  daemon 侧以 TurnStats 实数调 DiagSchedLine 纯构造；
  D2-T6：wait 经门 LastWaitMs 传实测）。 }
function DiagSchedLiveLine: string;
var
  G: TSchedGate;
  R, Q, P: Integer;
begin
  G := SharedSchedGate;
  if G = nil then
    Exit('');
  G.Snapshot(R, Q, P);
  Result := DiagSchedLineWithWait(R, Q, P, -1, -1, G.LastWaitMs);
end;

function DiagSnapshot: string;
begin
  { 错误码可查面：各模块 LastError/分类码入口清单（wire 不变，只汇清单；
    K17：全模块覆盖——hooks 门错误 + turn 机内错误 + session 相位面 + 既有四面） }
  Result := Code888VersionLine + #10 +
    'errors: tui=TRuntimeBridge.LastErrorCode/Text' + #10 +
    'errors: tools=TToolResult.Error(阶段前缀)' + #10 +
    'errors: runtime=ESessionOpFailed/ERuntimeError(具名)' + #10 +
    'errors: server=JSON-RPC error object(code/message)' + #10 +
    'errors: hooks=THookRegistry.GateLastError(门裁决)' + #10 +
    'errors: turn=TTurnRunner.LastError(机内兜底)' + #10 +
    'errors: session=TSessionEventPhase(ClassifySessionEventPhase)' + #10 +
    'crashdir: <base>/crashes/<id>.txt' + #10 +
    'otel: not implemented (K6.6 documents, no agent)' + #10 +
    DiagSchedLiveLine;
  { G-34：剖面开启时追加分阶段聚合（关闭态本分支不取，输出与旧版逐字相同）。 }
  if ProfileActive then
    Result := Result + #10 + ProfileSnapshot;
end;

function DiagSchedLine(ARunningGlobal, AQueuedGlobal, APeakGlobal,
  AShedTurn, AShutdownDropped: Int64): string;
begin
  Result := DiagSchedLineWithWait(ARunningGlobal, AQueuedGlobal, APeakGlobal,
    AShedTurn, AShutdownDropped, -1);
end;

function DiagSchedLineWithWait(ARunningGlobal, AQueuedGlobal, APeakGlobal,
  AShedTurn, AShutdownDropped, AWaitMs: Int64): string;
begin
  { -1=本层无此数（门侧快照无 shed/dropped，daemon 侧以 TurnStats 实数调用；
    wait=-1 为未知，WithWait 显式传实测；旧 substring 断言保持）。 }
  Result := 'sched: running=' + IntToStr(ARunningGlobal) +
    ' queued=' + IntToStr(AQueuedGlobal) +
    ' peak=' + IntToStr(APeakGlobal) +
    ' shed=' + IntToStr(AShedTurn) +
    ' dropped=' + IntToStr(AShutdownDropped) +
    ' wait=' + IntToStr(AWaitMs);
end;

{ E-T4：WithWait 六参 + waitdepth/unbalanced 加法键（旧两函数一字不动）。 }
function DiagSchedLineWithQueue(ARunningGlobal, AQueuedGlobal, APeakGlobal,
  AShedTurn, AShutdownDropped, AWaitMs, AWaitDepth, AUnbalanced: Int64): string;
begin
  Result := DiagSchedLineWithWait(ARunningGlobal, AQueuedGlobal, APeakGlobal,
    AShedTurn, AShutdownDropped, AWaitMs) +
    ' waitdepth=' + IntToStr(AWaitDepth) +
    ' unbalanced=' + IntToStr(AUnbalanced);
end;

function DiagSchedDeliveryCombo(const ASchedLine, ADeliveryLine: string): string;
begin
  Result := ASchedLine + #10 + ADeliveryLine;
end;

function DiagDeliveryLine(AEnqueued, AFlushed, APumpLost, ASlowDrop,
  ADetachLost: Int64; ADropClosedFrames: Int64): string;
var
  Diff: Int64;
begin
  Diff := AEnqueued - AFlushed - APumpLost - ASlowDrop - ADetachLost;
  Result := 'delivery: enq=' + IntToStr(AEnqueued) +
    ' flush=' + IntToStr(AFlushed) +
    ' pumplost=' + IntToStr(APumpLost) +
    ' slowdrop=' + IntToStr(ASlowDrop) +
    ' detachlost=' + IntToStr(ADetachLost) +
    ' dropclosed_frames=' + IntToStr(ADropClosedFrames) +
    ' balanced=';
  if (Diff = 0) and (ADropClosedFrames >= 0) then
    Result := Result + 'true'
  else
    Result := Result + 'false';
end;

function DiagOverflowLine(AStatsDroppedKeys, AAuditDroppedOldest: Int64): string;
begin
  Result := 'overflow: stats_dropped_keys=' + IntToStr(AStatsDroppedKeys) +
    ' audit_dropped_oldest=' + IntToStr(AAuditDroppedOldest);
end;

function DiagTenantDeliveryLine(const ATenant: string; ABalanced: Boolean): string;
begin
  Result := 'tenant_delivery: tenant=' + ATenant + ' balanced=';
  if ABalanced then
    Result := Result + 'true'
  else
    Result := Result + 'false';
end;

end.
