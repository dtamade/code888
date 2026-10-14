unit code888.server.relay;

{**
 * server/relay — 出站 WSS 常驻纯面（R3 L2，server 单模块）。
 *
 * 薄编排：本单元只做纯决策（票据窗、退避、心跳续命），不建 socket、不跑
 * 线程、不直链 `http.impl.*`；传输只经 core 新门面（worktree 反哺后接入，
 * 本刀之前调用方按“门面缺席即不可用”处理）。
 *
 * 冻结值（与 hub CONTRACT §2-§4、R3 spec §2-§3 同源）：
 * 票据 TTL 600s、轮换双窗口 300s、退避 1s 起指数到 60s（+jitter）、
 * 心跳 15s（空闲驱逐窗内有心跳即续命）。
 *
 * L5 本地最佳形态（R-series）：
 * 存活判定走 RelayLivenessExpired（deadline = min(4×heartbeat,120s)，
 * 仅 RTT 证明重装，无进展不续命，时钟回拨永假）；
 * 完整重连等待走 RelayReconnectDelayMs（backoff + 散射 + 服务端 hint 取严，
 * 60s cap，300s 钳制上界）；
 * 过载帧 data 走 RelayShedData 单源（本地 D37 与未来 tenant-relay 共用）；
 * 出站拨号头走 RelayDialBearerValue/RelayDialTenantValue 单源；
 * 转发可重放分类走 RelayFrameReplayable（查询/订阅可重放，执行不可重放）。
 * 转发准入走 RelayForwardDecision（三输入全真才转：租户允许 + 方法可重放 +
 * 载荷 64KiB 内；hub 只转分界可测形态，产品 link 本刀仍只保活，见 §13.4）。
 * Liveness 产品接线（RTT 跟踪 + 到期驱逐）待 core Pong 读面确认后另刀，本刀纯面先行。
 * R-G17：旧 RelayHeartbeatKeepsAlive 死兼容已删（存活判定 RelayLivenessExpired 单源）。
 * U-T1 转发缝：响应准入走 RelayResponseAdmitted（租户允许 + 64KiB 内，
   无方法可重放门——响应非请求）；入站帧消费者类型见 TRelayInboundFunc
   （link 侧持有，daemon/测试注入，缺席即旧保活行为）。
 * U-T4 冻结：Stop join 无超时（Cancel 约 10ms 唤醒 parked 读为唯一可靠唤醒，
   Abort 拆传输，顺序不可反；join 预算归 daemon 另刀，本单元不另起看门线程）；
   记账异常吞掉照睡（常驻护栏：link 名存实亡且 Running 真为最坏形态已在 Proc
   内注释，审计丢帧可查面随真桶冻结）；8MB 帽为条数×单帧推导（128×64KiB，
   无运行时字节计数器，超限模式为整帧拒收 + ShedRefused，本章书面冻结）；
   测试缝常开诊断冻结（SetHeartbeatSecForTest/HealthyLatched/WatchBeats：
   生产恒 0/False、Stop 复位，`{$IFDEF TEST}` 不隔离，诊断面）；
   outbox/audit/stats 三副本保留冻结（128/256/64 有界小常数，O(n) 位移，
   不抽共用 Ring；复杂度预算书面，高吞吐走 gated scale guard）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv;

const
  kRelayTicketTtlSec = 600;
  kRelayRotateWindowSec = 300;
  kRelayBackoffBaseSec = 1;
  kRelayBackoffMaxSec = 60;
  kRelayHeartbeatSec = 15;
  { 传输重建窗（ms；L5-④ 分流：握手前失败走本窗，握手后断走完整退避；
    200ms 起指数，base 2s 封顶 + 同窗确定性散射，无 RNG）。 }
  kRelayRebuildBaseMs = 200;
  kRelayRebuildMaxMs = 2000;
  { 存活 deadline 上界（s；grok min(4×ping,120s) 同形，hub ~150s 空闲之下）。 }
  kRelayLivenessCapSec = 120;
  { 心跳钳制窗（s；与 config hub.heartbeat_s 1..120 同源，越界走缺省）。 }
  kRelayHeartbeatMinSec = 1;
  kRelayHeartbeatMaxSec = 120;
  { 重连等待上界（ms；60s cap 之上的钳制网，hint 失控不穿透）。 }
  kRelayReconnectMaxMs = 300000;
  { 散射窗（ms；link 侧 kRelayLinkMaxJitterMs 保持同值，门测断言两者相等）。 }
  kRelayJitterWindowMs = 500;
  { 过载源键单源（-32002 data.source 取值；本地 D37 与未来 tenant-relay
    共用 RelayShedData 构造，逐字节稳定）。 }
  kRelayShedSourceLocal = 'local-d37';
  kRelayShedSourceTenant = 'tenant-relay';
  { P2-76 过载码字单源（P2-70/71/72 breakpoint/approval 码值单源先例：
    `turn_shed` 在双构造器手写，改码须多改；此处叶常量唯一文本环，
    双构造器同词消费）。 }
  kRelayShedCode = 'turn_shed';
  { 转发载荷上限（bytes；与 session 64KiB 截断同源；超限桩侧 REFUSED，
    调用方截断保证，环内不二次校验）。 }
  kRelayForwardPayloadMaxBytes = 65536;
  { 出站有界队列容量（帧；与 codex app-server CHANNEL_CAPACITY 同量级；
    满则具名 shed，不丢旧不阻塞）。 }
  kRelayOutboxCap = 128;
  { 健康复位阈值（ms；连续健康达此即复位退避；门测钉住）。 }
  kRelayHealthyResetMs = 30000;
  { 未 ack 窗容量（帧 id；超界按 shed，载荷不存真相）。 }
  kRelayUnackedCap = 32;
  { 首帧 verdict 预算（ms；建连轮窥首帧分类用，稳态零成本）。 }
  kRelayFirstFrameBudgetMs = 1000;
  { cursor 头名（出站重连带游标，空即不组头）。 }
  kRelayCursorHeader = 'X-Code888-Cursor';

type
  { 首帧 verdict（纯三分；握手成功≠接受，首帧才算）。 }
  TRelayFirstVerdict = (rfvNetworkError, rfvAuthRejected, rfvCleanClose);

  { 票据校验结果（纯判定；存储/撤销表归 hub DB，见 L3b-hub） }
  TRelayTicketVerdict = (rtvOk, rtvExpired, rtvRevoked, rtvWindow);

const
  { P2-80 应用层鉴权拒码单源（P2-76 过载码单源先例：`-32000` 在分类器
    手写，门测五处手写，改码须多改；此处叶常量唯一数值环，分类器 +
    门测同值消费）。 }
  kRelayAppAuthRejectedCode = -32000;

{ 票据窗判定（now/issuedAt 同单位秒；revoked 由调用方查撤销表传入） }
function RelayTicketCheck(ANowSec, AIssuedAtSec: Int64; ARevoked: Boolean): TRelayTicketVerdict; inline;
{ 轮换窗判定（old 仍在 300s 窗内即放行不断链） }
function RelayRotateAccepts(ANowSec, ARotatedAtSec: Int64): Boolean; inline;
{ 退避秒数（attempt 从 0 起：1s 指数到 60s 封顶；jitter 由调用方加） }
function RelayBackoffSec(AAttempt: Integer): Integer; inline;
{ 参数化退避秒数（L5-④ 生效值：ABaseSec/AMaxSec 越界走缺省 1/60，
  Base>Max 收敛为 Max；旧 RelayBackoffSec 转调本函数缺省值）。 }
function RelayBackoffSecParam(AAttempt, ABaseSec, AMaxSec: Integer): Integer;
{ 确定性散射（0..499ms；同 attempt 同值，跨 attempt 散开，无 RNG；
  窗常量归本单元 kRelayJitterWindowMs，link 侧直调本函数）。 }
function RelayJitterMs(AAttempt: Integer): Integer; inline;
{ 存活到期（纯判定；仅 RTT 证明重装：ALastRttMs 为最近一次成功 Pong 时刻；
  无进展不续命；时钟回拨永假；heartbeat 越界走缺省 15s）。 }
function RelayLivenessExpired(ALastRttMs, ANowMs: QWord;
  AHeartbeatSec: Int64): Boolean; inline;
{ 完整重连等待（ms；backoff + 散射 + 服务端 hint 取严 + 60s cap +
  300s 防御性钳制（现 backoff 上界下不可达，防未来上界调整穿透）；
  AServerHintMs < 0 即无 hint）。 }
function RelayReconnectDelayMs(AAttempt: Integer;
  AServerHintMs: Int64): Int64; inline;
{ 参数化完整重连等待（L5-④ 生效值：退避基/封顶由调用方带入；
  旧 RelayReconnectDelayMs 转调本函数缺省值 1/60）。 }
function RelayReconnectDelayMsParam(AAttempt: Integer; AServerHintMs: Int64;
  ABaseSec, AMaxSec: Integer): Int64;
{ 参数化心跳到期（L5-④ 生效值：AHeartbeatSec 越界走缺省 15s；
  时钟回拨永假，fail-safe）。 }
function RelayPingDueParam(ALastPingMs, ANowMs: QWord;
  AHeartbeatSec: Int64): Boolean;
{ 传输重建等待（L5-④ 分流：握手前失败走本窗——200ms 起指数、
  base 2s 封顶 + 同窗确定性散射，无 RNG；hint 不适用，无 hint 参；
  总上界 = 2s + 499ms 散射窗）。 }
function RelayRebuildDelayMs(AAttempt: Integer): Int64;
{ 过载帧 data 单源（-32002 turn_shed 配载；本地 D37 传 'local-d37'，
  未来 tenant-relay 传 'tenant-relay'；逐字节稳定，门测快照钉住）。 }
function RelayShedData(const ASource: string): string; inline;
{ M14-L5-⑤ T-C：过载细节帧 data additive 构造（RelayShedData 原形逐字节不动；
  本函数供将来 hub 富细节：缺席值 -1 即省略键，空 tenant 即省略；
  全字段键顺序稳定（code/retryable/source/tenant/limit/remaining/retryAfterMs），
  门测快照钉住。rate shed（retryable:true）为本仓唯一发射形；
  quota 形（retryable:false）归 hub 侧，见 CONTRACT shed 行分类，本仓不发射）。 }
function RelayShedDetailsData(const ASource, ATenant: string;
  ALimit, ARemaining: Int64; ARetryAfterMs: Int64): string;
{ 出站拨号头值单源（空票/空租户即 ''，调用方空值不组头）。 }
function RelayDialBearerValue(const ATicket: string): string; inline;
function RelayDialTenantValue(const ATenant: string): string; inline;
{ 转发可重放分类（查询/订阅帧可重放；执行副作用帧不可重放；
  未知方法不可重放 fail-closed）。 }
function RelayFrameReplayable(const AMethod: string): Boolean; inline;
{ 转发准入决策（纯判定；hub 只转分界：三输入全真才转，不建 socket、
  不跑 turn、不存真相；产品 link 本刀只保活，调用方以后继转发刀为准）。
  U-T1 响应准入：响应帧走 RelayResponseAdmitted（租户允许 + 64KiB 内，
  无方法门——响应非请求，不经 RelayFrameReplayable）。 }
function RelayForwardDecision(ATenantAllowed, AReplayable: Boolean;
  APayloadBytes: Int64): Boolean; inline;
function RelayResponseAdmitted(ATenantAllowed: Boolean;
  APayloadBytes: Int64): Boolean; inline;
{ 入站帧消费者类型（U-T1：link 侧持有，daemon/测试注入；签名 = 帧载荷原文
  → 是否已消费。缺席(nil)即旧保活行为：计数记活，不解码不执行。
  形态为 plain function（非方法、非嵌套）：测试用单元级函数取址注入，
  link 侧快照后锁外调用）。 }
type
  TRelayInboundFunc = function(const AFrameText: string): Boolean;
{ 健康复位判定（纯；连续健康达 kRelayHealthyResetMs 才真；握手成功、
  短连、鉴权拒一律假：复位只在接受证明时）。 }
function RelayBackoffShouldReset(AHealthyMs: Int64;
  AAccepted: Boolean): Boolean; inline;
{ 存活驱逐转调（纯；公式复用 RelayLivenessExpired，不复制；
  调用方记活，到期拆环）。 }
function RelayLivenessShouldReap(ALastActivityMs, ANowMs: QWord;
  AHeartbeatSec: Int64): Boolean; inline;
{ 出站 cursor 头值单源（空即 ''，调用方空值不组头）。 }
function RelayCursorHeaderValue(const ACursor: string): string; inline;
{ 首帧 verdict 分类（纯三分；`kRelayAppAuthRejectedCode` 形判鉴权拒；关闭帧判正常关；
  余下网络错）。 }
function RelayFirstVerdictOf(ACode: Int64;
  AIsCloseFrame: Boolean): TRelayFirstVerdict; inline;

{ 有界 outbox 纯表（容量 kRelayOutboxCap；满则拒不丢旧；条目存帧 id +
  载荷原文（128×64KiB=8MB 有界封顶）；调用方按 RelayFrameReplayable +
  ForwardDecision 门前置，link 侧 `RelayLinkEnqueue` 内执行）。 }
type
  TRelayOutboxEntry = record
    FrameId: string;
    Payload: string;
  end;

  TRelayOutbox = record
    Items: array of TRelayOutboxEntry;
    ShedRefused: Int64;
  end;

  { 未 ack 窗纯表（容量 kRelayUnackedCap；超界按 shed 丢最旧记数；
    只记 id，不存载荷）。 }
  TRelayUnackedWindow = record
    Ids: array of string;
    ShedOldest: Int64;
  end;

{ 入队（纯表操作；满即 False + ShedRefused++；空 id 即 False 不记数；
  超 64KiB 即 False 不记数）。 }
function RelayOutboxEnqueue(var Q: TRelayOutbox; const AFrameId,
  APayload: string): Boolean;
{ 出队（纯表操作；空即 False；先进先出）。 }
function RelayOutboxDequeue(var Q: TRelayOutbox; out AFrameId,
  APayload: string): Boolean;
function RelayOutboxDepth(const Q: TRelayOutbox): Integer;
{ 前端回补（纯；写败回队首；满（外来）即丢被回补帧 + ShedRefused++）。 }
procedure RelayOutboxPrependFront(var Q: TRelayOutbox; const AFrameId,
  APayload: string);
{ 记 ack 上界（纯；窗口内命中即截断到命中处，返回 True；未命中即 False）。 }
function RelayUnackedAck(var W: TRelayUnackedWindow;
  const AAckId: string): Boolean;
{ 记发送（纯；满即丢最旧 + ShedOldest++；空 id 不记）。 }
procedure RelayUnackedSent(var W: TRelayUnackedWindow;
  const AFrameId: string);
function RelayUnackedDepth(const W: TRelayUnackedWindow): Integer;

implementation

function RelayTicketCheck(ANowSec, AIssuedAtSec: Int64; ARevoked: Boolean): TRelayTicketVerdict; inline;
begin
  if ARevoked then
    Exit(rtvRevoked);
  if ANowSec - AIssuedAtSec > kRelayTicketTtlSec then
    Exit(rtvExpired);
  Result := rtvOk;
end;

function RelayRotateAccepts(ANowSec, ARotatedAtSec: Int64): Boolean; inline;
begin
  Result := ANowSec - ARotatedAtSec <= kRelayRotateWindowSec;
end;

function RelayBackoffSec(AAttempt: Integer): Integer; inline;
begin
  { 单源语义：缺省值 1/60 与参数化一致（实现体保留内联形，防编译器内联
    跨单元 ICE；等价性由 TestRelayEffectiveValues 缺省一致断言看守）。 }
  if AAttempt < 0 then
    AAttempt := 0;
  if AAttempt > 6 then
    AAttempt := 6;
  Result := kRelayBackoffBaseSec shl AAttempt;
  if Result > kRelayBackoffMaxSec then
    Result := kRelayBackoffMaxSec;
end;

function RelayBackoffSecParam(AAttempt, ABaseSec, AMaxSec: Integer): Integer;
var
  A: Integer;
  LV: Int64;
begin
  if (ABaseSec <= 0) or (ABaseSec > 300) then
    ABaseSec := kRelayBackoffBaseSec;
  if (AMaxSec <= 0) or (AMaxSec > 300) then
    AMaxSec := kRelayBackoffMaxSec;
  if ABaseSec > AMaxSec then
    ABaseSec := AMaxSec;
  A := AAttempt;
  if A < 0 then
    A := 0;
  if A > 30 then
    A := 30;
  LV := Int64(ABaseSec) shl A;
  if LV > Int64(AMaxSec) then
    LV := Int64(AMaxSec);
  Result := Integer(LV);
end;

function RelayJitterMs(AAttempt: Integer): Integer; inline;
begin
  if AAttempt < 0 then
    AAttempt := 0;
  Result := Integer((Int64(AAttempt) * 2654435761 + 12345) mod
    Int64(kRelayJitterWindowMs));
end;

function RelayLivenessExpired(ALastRttMs, ANowMs: QWord;
  AHeartbeatSec: Int64): Boolean; inline;
var
  LBeat, LDeadlineMs: QWord;
begin
  if (AHeartbeatSec < kRelayHeartbeatMinSec) or
    (AHeartbeatSec > kRelayHeartbeatMaxSec) then
    AHeartbeatSec := kRelayHeartbeatSec;
  if ANowMs < ALastRttMs then
    Exit(False);
  LBeat := QWord(AHeartbeatSec);
  if LBeat > QWord(kRelayLivenessCapSec) div 4 then
    LDeadlineMs := QWord(kRelayLivenessCapSec) * 1000
  else
    LDeadlineMs := LBeat * 4 * 1000;
  Result := (ANowMs - ALastRttMs) >= LDeadlineMs;
end;

function RelayReconnectDelayMs(AAttempt: Integer;
  AServerHintMs: Int64): Int64; inline;
var
  LTotal: Int64;
begin
  { 单源语义：缺省值 1/60 与参数化一致（实现体保留内联形，防编译器内联
    跨单元 ICE；等价性由 TestRelayEffectiveValues 缺省一致断言看守）。 }
  LTotal := Int64(RelayBackoffSec(AAttempt)) * 1000 +
    Int64(RelayJitterMs(AAttempt));
  if (AServerHintMs >= 0) and (AServerHintMs < LTotal) then
    LTotal := AServerHintMs;
  if LTotal > kRelayReconnectMaxMs then
    LTotal := kRelayReconnectMaxMs;
  Result := LTotal;
end;

function RelayReconnectDelayMsParam(AAttempt: Integer; AServerHintMs: Int64;
  ABaseSec, AMaxSec: Integer): Int64;
var
  LTotal: Int64;
begin
  LTotal := Int64(RelayBackoffSecParam(AAttempt, ABaseSec, AMaxSec)) * 1000 +
    Int64(RelayJitterMs(AAttempt));
  if (AServerHintMs >= 0) and (AServerHintMs < LTotal) then
    LTotal := AServerHintMs;
  if LTotal > kRelayReconnectMaxMs then
    LTotal := kRelayReconnectMaxMs;
  Result := LTotal;
end;

function RelayPingDueParam(ALastPingMs, ANowMs: QWord;
  AHeartbeatSec: Int64): Boolean;
begin
  if (AHeartbeatSec < kRelayHeartbeatMinSec) or
    (AHeartbeatSec > kRelayHeartbeatMaxSec) then
    AHeartbeatSec := kRelayHeartbeatSec;
  if ANowMs < ALastPingMs then
    Exit(False);
  Result := (ANowMs - ALastPingMs) >= QWord(AHeartbeatSec) * 1000;
end;

function RelayRebuildDelayMs(AAttempt: Integer): Int64;
var
  A: Integer;
  V: Int64;
begin
  A := AAttempt;
  if A < 0 then
    A := 0;
  if A > 10 then
    A := 10;
  V := Int64(kRelayRebuildBaseMs) shl A;
  if V > Int64(kRelayRebuildMaxMs) then
    V := Int64(kRelayRebuildMaxMs);
  Result := V + Int64(RelayJitterMs(AAttempt));
  if Result > Int64(kRelayRebuildMaxMs) + Int64(kRelayJitterWindowMs) - 1 then
    Result := Int64(kRelayRebuildMaxMs) + Int64(kRelayJitterWindowMs) - 1;
end;

function RelayShedData(const ASource: string): string; inline;
begin
  Result := '{"code":"' + kRelayShedCode + '","retryable":true,"source":"' +
    Trim(ASource) + '"}';
end;

function RelayShedDetailsData(const ASource, ATenant: string;
  ALimit, ARemaining: Int64; ARetryAfterMs: Int64): string;
begin
  Result := '{"code":"' + kRelayShedCode + '","retryable":true,"source":"' +
    Trim(ASource) + '"';
  if Trim(ATenant) <> '' then
    Result := Result + ',"tenant":"' + Trim(ATenant) + '"';
  if ALimit >= 0 then
    Result := Result + ',"limit":' + IntToStr(ALimit);
  if ARemaining >= 0 then
    Result := Result + ',"remaining":' + IntToStr(ARemaining);
  if ARetryAfterMs >= 0 then
    Result := Result + ',"retryAfterMs":' + IntToStr(ARetryAfterMs);
  Result := Result + '}';
end;

function RelayDialBearerValue(const ATicket: string): string; inline;
begin
  if Trim(ATicket) = '' then
    Exit('');
  Result := 'Bearer ' + Trim(ATicket);
end;

{ M14-L5-⑤ G-G2 域冻结：拨号头/帧体域内归一，与
  relay.stats RelayNormalizeTenant 键单源同形；改动走单源评审，
  不另立单源（uses 不抬 relay→stats 依赖方向）。 }
function RelayDialTenantValue(const ATenant: string): string; inline;
begin
  Result := Trim(ATenant);
end;

function RelayFrameReplayable(const AMethod: string): Boolean; inline;
begin
  Result := (AMethod = 'code888/state/get') or
    (AMethod = 'code888/event/subscribe') or
    (AMethod = 'code888/event/unsubscribe') or
    (AMethod = 'code888/control/ping') or
    (AMethod = 'code888/control/status');
end;

function RelayForwardDecision(ATenantAllowed, AReplayable: Boolean;
  APayloadBytes: Int64): Boolean; inline;
begin
  Result := ATenantAllowed and AReplayable and (APayloadBytes >= 0) and
    (APayloadBytes <= kRelayForwardPayloadMaxBytes);
end;

function RelayResponseAdmitted(ATenantAllowed: Boolean;
  APayloadBytes: Int64): Boolean; inline;
begin
  Result := ATenantAllowed and (APayloadBytes >= 0) and
    (APayloadBytes <= kRelayForwardPayloadMaxBytes);
end;

function RelayBackoffShouldReset(AHealthyMs: Int64;
  AAccepted: Boolean): Boolean; inline;
begin
  if not AAccepted then
    Exit(False);
  Result := AHealthyMs >= kRelayHealthyResetMs;
end;

function RelayLivenessShouldReap(ALastActivityMs, ANowMs: QWord;
  AHeartbeatSec: Int64): Boolean; inline;
begin
  Result := RelayLivenessExpired(ALastActivityMs, ANowMs, AHeartbeatSec);
end;

function RelayCursorHeaderValue(const ACursor: string): string; inline;
begin
  Result := Trim(ACursor);
end;

function RelayFirstVerdictOf(ACode: Int64;
  AIsCloseFrame: Boolean): TRelayFirstVerdict; inline;
begin
  if ACode = kRelayAppAuthRejectedCode then
    Exit(rfvAuthRejected);
  if AIsCloseFrame then
    Exit(rfvCleanClose);
  Result := rfvNetworkError;
end;

function RelayOutboxEnqueue(var Q: TRelayOutbox; const AFrameId,
  APayload: string): Boolean;
begin
  if Trim(AFrameId) = '' then
    Exit(False);
  if Int64(Length(APayload)) > kRelayForwardPayloadMaxBytes then
    Exit(False);
  if Length(Q.Items) >= kRelayOutboxCap then
  begin
    Inc(Q.ShedRefused);
    Exit(False);
  end;
  SetLength(Q.Items, Length(Q.Items) + 1);
  Q.Items[High(Q.Items)].FrameId := AFrameId;
  Q.Items[High(Q.Items)].Payload := APayload;
  Result := True;
end;

function RelayOutboxDequeue(var Q: TRelayOutbox; out AFrameId,
  APayload: string): Boolean;
var
  I: Integer;
begin
  if Length(Q.Items) = 0 then
  begin
    AFrameId := '';
    APayload := '';
    Exit(False);
  end;
  AFrameId := Q.Items[0].FrameId;
  APayload := Q.Items[0].Payload;
  for I := 1 to High(Q.Items) do
    Q.Items[I - 1] := Q.Items[I];
  SetLength(Q.Items, Length(Q.Items) - 1);
  Result := True;
end;

procedure RelayOutboxPrependFront(var Q: TRelayOutbox; const AFrameId,
  APayload: string);
var
  I: Integer;
begin
  if Trim(AFrameId) = '' then
    Exit;
  if Length(Q.Items) >= kRelayOutboxCap then
  begin
    Inc(Q.ShedRefused);
    Exit;
  end;
  SetLength(Q.Items, Length(Q.Items) + 1);
  for I := High(Q.Items) downto 1 do
    Q.Items[I] := Q.Items[I - 1];
  Q.Items[0].FrameId := AFrameId;
  Q.Items[0].Payload := APayload;
end;

function RelayOutboxDepth(const Q: TRelayOutbox): Integer;
begin
  Result := Length(Q.Items);
end;

function RelayUnackedAck(var W: TRelayUnackedWindow;
  const AAckId: string): Boolean;
var
  I, J: Integer;
begin
  for I := 0 to High(W.Ids) do
    if W.Ids[I] = AAckId then
    begin
      for J := I + 1 to High(W.Ids) do
        W.Ids[J - I - 1] := W.Ids[J];
      SetLength(W.Ids, Length(W.Ids) - I - 1);
      Exit(True);
    end;
  Result := False;
end;

procedure RelayUnackedSent(var W: TRelayUnackedWindow;
  const AFrameId: string);
var
  I: Integer;
begin
  if Trim(AFrameId) = '' then
    Exit;
  if Length(W.Ids) >= kRelayUnackedCap then
  begin
    for I := 1 to High(W.Ids) do
      W.Ids[I - 1] := W.Ids[I];
    SetLength(W.Ids, kRelayUnackedCap - 1);
    Inc(W.ShedOldest);
  end;
  SetLength(W.Ids, Length(W.Ids) + 1);
  W.Ids[High(W.Ids)] := AFrameId;
end;

function RelayUnackedDepth(const W: TRelayUnackedWindow): Integer;
begin
  Result := Length(W.Ids);
end;

end.
