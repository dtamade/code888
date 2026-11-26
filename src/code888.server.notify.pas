unit code888.server.notify;

{**
 * server/notify — MC5 离场通知的引擎侧接口层与失败语义（纯面 + 窄口）。
 *
 * 边界（重要，防虚报）：本单元只拥有「何时该发」「该发什么类别」「失败如何
 * 归类与退避」「设备注册状态如何迁移」；真正投递（APNs / FCM / Web Push）
 * 由仓外 codelink/hub 通道持有并经 `IServerNotifyChannel` 注入。仓内 fake
 * 通道只作隔离测试，**不构成真机/公网送达证据**（§6e.6 MC5 纪律）。
 *
 * 不变量（单源；门测各自钉住，负控可精确回红）：
 *   N1 通知永不承重：跳过/异常/失败都不得改变 turn 结果、会话状态或审批裁决
 *      （调用点在终态之后，异常在装配侧吞掉；本单元本身无副作用、无 IO）。
 *   N2 只报终态与待批准：incremental delta 永不通知（防逐帧推送放大）。
 *   N3 去重键 = (session, turnId, kind)：同一 turn 同一终态即使被重放/重连
 *      也只通知一次。
 *   N4 同类通知在 `CoalesceMs` 窗口内合并（多会话高频结束不刷屏）。
 *   N5 失败按渠道单源归类；token 失效即摘除注册（不向死 token 无限重试），
 *      权限被拒即停发并要求用户动作；可重试类走指数退避且封顶。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  { A 刀：进程级 hub 需要互斥（daemon 多连接并发派发同一台账）。
    纯函数层仍零依赖；只有 hub 类用 sync。 }
  nextpas.core.sync;

const
  { N4 合并窗口缺省（同一会话同一类别在窗口内只发一次）。 }
  kNotifyCoalesceDefaultMs = 60 * 1000;
  { N5 退避：1s 起、翻倍、封顶 60s（含 429 的 Retry-After 下限语义）。 }
  kNotifyBackoffBaseMs = 1000;
  kNotifyBackoffCapMs = 60 * 1000;
  { 台账上限：daemon 多会话并发时每会话一条，超限按最久未触达淘汰
    （有界无敌对增长；淘汰计数只增不减，供状态面观测）。 }
  kNotifyLedgerCap = 64;
  { 有界重试：可重试失败进 pending（退避后由派发泵取走重投）；上限防无界。 }
  kNotifyRetryMaxAttempts = 5;
  { 载荷上限：标题固定短句（单源常量），正文按渠道可见长度截断。 }
  kNotifyTitleMax = 80;
  kNotifyBodyMax = 240;
  kNotifyPendingCap = 32;

type
  { MC5 三类用户可见通知（完成 / 失败 / 待批准）。 }
  TNotifyKind = (nkTurnDone, nkTurnFailed, nkApprovalPending);

  { 投递渠道（编排差异只在失败分类表）。 }
  TNotifyChannelKind = (nckApns, nckFcm, nckWebPush);

  { 跳过原因单源（`nsSend` = 应当发送；其余一律不发送且不改状态）。 }
  TNotifySkip = (
    nsSend,
    nsDisabled,        { 配置关闭 }
    nsUnregistered,    { 无有效设备注册（含未知态） }
    nsDenied,          { 用户拒绝通知权限：需其主动动作，不再尝试 }
    nsInvalid,         { 请求字段不全（session/turnId 空），属调用方 bug }
    nsDuplicate,       { N3：同 turn 同终态已通知 }
    nsCoalesced,       { N4：窗口内同类已通知 }
    nsNoChannel        { 未装配渠道（null 通道）：显式跳过，零成本 }
  );

  { 渠道可显示载荷（标题/正文）；构建规则单源 `NotifyBuildPayload`。 }
  TNotifyPayload = record
    Title: string;
    Body: string;
  end;

  TNotifyRequest = record
    Kind: TNotifyKind;
    Session: string;
    TurnId: string;    { 稳定去重标识（operation/turn id；重放不生成新值） }
    AtMs: Int64;
    { 渠道侧真正要显示的内容：窄口若只有 id，仓外适配器无法渲染用户可见
      通知。空标题/空正文不得出网（构建函数保证非空回退）。 }
    Title: string;
    Body: string;
  end;

  TNotifyDecision = record
    Skip: TNotifySkip;
  end;

  { 失败归类单源（跨渠道共用词表）。 }
  TNotifyFailure = (
    nfNone,             { 未尝试（如已跳过） }
    nfDelivered,        { 渠道已接受 }
    nfRetryable,        { 5xx/连接类：可退避重试 }
    nfThrottled,        { 429：按 Retry-After 或退避 }
    nfTokenInvalid,     { 设备令牌失效/未注册：摘注册，不重试 }
    nfPermissionDenied, { 凭据/权限拒绝：停发，等用户动作 }
    nfPermanent,        { 请求本体非法或渠道永久拒绝：不重试 }
    nfChannelError      { 通道自身异常（实现缺陷/未知载荷）：不改变注册态 }
  );

  TNotifyResult = record
    Failure: TNotifyFailure;
    RetryAfterMs: Int64; { 仅 nfThrottled 有意义；<=0 表示渠道未给 }
  end;

  { 每会话通知台账（单会话一条；无敌对增长）。 }
  TNotifyLedger = record
    Session: string;
    LastKind: TNotifyKind;
    LastTurnId: string;
    LastSentMs: Int64;
    SentCount: Int64;
    SuppressedCount: Int64;
    { N4 必须**按类别独立**：单条「最后类别」在 A→B→A 交替时会被 B 冲掉，
      同类窗口失效、重复打扰用户。三类别各自记最后发送时刻与回合。 }
    KindSentMs: array[TNotifyKind] of Int64;
    KindTurnId: array[TNotifyKind] of string;
  end;

  { 重试队列条目（Attempts=已尝试次数；NextAtMs=最早可重投时刻）。 }
  TNotifyPending = record
    Req: TNotifyRequest;
    Attempts: Integer;
    NextAtMs: Int64;
  end;

  { 每会话台账表（固定容量 + LRU 淘汰；无动态增长）。 }
  TNotifyLedgerEntry = record
    Ledger: TNotifyLedger;
    LastTouchMs: Int64;
  end;

  TNotifyLedgerTable = record
    Entries: array[0..kNotifyLedgerCap - 1] of TNotifyLedgerEntry;
    Count: Integer;
    Evictions: Int64;
    { 全局聚合（观测面单源）：已发总数 + 逐跳过原因计数。只增不减，
      与每会话台账独立——用于回答「为什么没收到通知」。 }
    SentTotal: Int64;
    SkipCounts: array[TNotifySkip] of Int64;
    { 投递失败按 TNotifyFailure 原样归属（**不是**跳过：跳过=决策不发，
      失败=发了但没成功；两者口径不同，混记会让观测面说谎）。 }
    FailureCounts: array[TNotifyFailure] of Int64;
    { 有界重试队列：只存「已决定要发但没发成」的请求；take 即移除，
      重投成败再经 RecordSent/RecordFailure 回流。 }
    Pending: array[0..kNotifyPendingCap - 1] of TNotifyPending;
    PendingCount: Integer;
    PendingDropped: Int64;
    RetryExhausted: Int64;
  end;

  { 观测快照（`code888/control/status` 的 notify 段单源）。 }
  TNotifyStats = record
    Sessions: Integer;
    SentTotal: Int64;
    SuppressedTotal: Int64;
    FailedTotal: Int64;
    Evictions: Int64;
    Skips: array[TNotifySkip] of Int64;
    Failures: array[TNotifyFailure] of Int64;
    PendingCount: Integer;
    PendingDropped: Int64;
    RetryExhausted: Int64;
  end;

  TNotifyParams = record
    Enabled: Boolean;
    CoalesceMs: Int64;   { <=0 取 kNotifyCoalesceDefaultMs }
    RetryBaseMs: Int64;  { <=0 取 kNotifyBackoffBaseMs；测试注入 1ms }
  end;

  { 设备注册状态机（N5）。 }
  TNotifyState = (nstUnknown, nstRegistered, nstTokenInvalid, nstDenied);

  { 引擎侧通知渠道窄口：由仓外 codelink/hub 适配器实现；不得阻塞 turn。 }
  IServerNotifyChannel = interface
    ['{6E1C2B44-9A31-4C0D-9B7A-6F2D51C8A301}']
    function Send(const AReq: TNotifyRequest): TNotifyResult;
    function ChannelKind: TNotifyChannelKind;
  end;

  { 零成本兜底：未装配时显式永久失败（不是"假装成功"）。 }
  TServerNotifyNullChannel = class(TInterfacedObject, IServerNotifyChannel)
  public
    function Send(const AReq: TNotifyRequest): TNotifyResult;
    function ChannelKind: TNotifyChannelKind;
  end;

{ 失败结果构造（供异常路径/门测构造 TNotifyResult；公开单源）。 }
function NotifyFailResult(AFailure: TNotifyFailure;
  ARetryAfterMs: Int64): TNotifyResult;

{ 进程级通知 hub（daemon 作用域，与 Gates/Approvals/Breakpoints 同族）。
  为什么必须是进程级：台账（去重/合并/重试队列）若挂在「每连接」的
  TAgentServer 上，连接断开即丢——重连后同 turn 会重复打扰、待重试也蒸发。
  本类只做**加锁封装**，判定与记账全部委派既有纯函数（单源不复制）。
  零 IO、零线程：不自己起线程，刷新由调用方 tick 或派发点驱动。 }
type
  TNotifyHubSnapshot = record
    State: TNotifyState;
    Stats: TNotifyStats;
  end;

  TServerNotifyHub = class
  private
    FMu: INativeMutex;
    FLedgers: TNotifyLedgerTable;
    FChannel: IServerNotifyChannel;
    FParams: TNotifyParams;
    FState: TNotifyState;
  public
    constructor Create;
    destructor Destroy; override;
    { 装配/卸载渠道（nil=卸载，退化为 null 语义并把状态复位 unknown）。 }
    procedure Configure(AChannel: IServerNotifyChannel;
      const AParams: TNotifyParams);
    { 决策 + 记账（单次派发用）：返回是否应当真的调用渠道。 }
    function BeginSend(const AReq: TNotifyRequest; out ADecision: TNotifyDecision;
      out AChannel: IServerNotifyChannel; out AParams: TNotifyParams): Boolean;
    procedure NoteSent(const AReq: TNotifyRequest);
    procedure NoteSkip(const AReq: TNotifyRequest; ASkip: TNotifySkip);
    procedure NoteFailure(const AReq: TNotifyRequest;
      const AResult: TNotifyResult; ARetryBaseMs: Int64);
    { 到期重试泵（**tick 入口**）：无新通知也能重投；返回本轮成功投出条数。
      AMaxBatch<=0 取 kNotifyPendingCap。投递在锁外（渠道可慢），逐条回流记账；
      单条异常记 channel-error 并回流重试计划，绝不抛出。 }
    function PumpDue(ANowMs: Int64; AMaxBatch: Integer): Integer;

    { 取走到期重试（take 语义）。 }
    function TakeDue(ANowMs: Int64; out AReq: TNotifyRequest;
      out AAttempts: Integer): Boolean;
    { 渠道+参数快照（泵用：锁外投递，不在投递期间持锁）。 }
    procedure SnapshotChannelParams(out AChannel: IServerNotifyChannel;
      out AParams: TNotifyParams);
    { 观测快照（锁内拷贝，绝不外泄锁）。 }
    function Snapshot: TNotifyHubSnapshot;
    function LedgerFor(const ASession: string): TNotifyLedger;
    function HasPending: Boolean;
  end;

{ H6（2026-11-26 全仓审查）：hub 生命周期可观测性——创建/释放计数。
  仅用于门测（生产零成本：两个 Int64 递增）。TAgentServer 自建私有 hub 时
  必须在 Destroy 里释放，否则 HTTP `/rpc` 每请求泄漏一个（~12KB）。 }
function NotifyHubCreatedCount: Int64;
function NotifyHubFreedCount: Int64;

{ 决策纯函数（N2/N3/N4 + 状态门）。ALedger 只读。 }
function NotifyDecide(const ALedger: TNotifyLedger;
  const AReq: TNotifyRequest; const AParams: TNotifyParams;
  AState: TNotifyState): TNotifyDecision;

{ 发送后记账（N3/N4 的唯一写点）。 }
procedure NotifyNoteSent(var ALedger: TNotifyLedger;
  const AReq: TNotifyRequest);

{ 被跳过时记账（可观测性：为什么不发）。 }
procedure NotifyNoteSkipped(var ALedger: TNotifyLedger;
  const AReq: TNotifyRequest; ASkip: TNotifySkip);

{ 失败归类单源（N5）：渠道 + HTTP 状态 + 渠道错误码 → 归类。 }
function NotifyClassify(AChannel: TNotifyChannelKind; AStatus: Integer;
  const ACode: string): TNotifyResult;

{ 归类 → 注册状态迁移（N5）；返回 True = 状态改变。 }
function NotifyApplyOutcome(const AResult: TNotifyResult;
  AState: TNotifyState; out ANext: TNotifyState): Boolean;

{ 退避（N5）：基数起翻倍封顶 60s（基数由 RetryBaseMs 注入，<=0 取 1s）；
  429 携带的 Retry-After 作为下限。 }
function NotifyRetryDelayMs(const AResult: TNotifyResult;
  AAttempt: Integer; ABaseMs: Int64): Int64;

{ 载荷构建单源：标题按类别固定短句，正文经 `NotifyTextLine` 单行归一 +
  上限截断；空/纯空白正文回退到会话标识（渠道永远收不到空通知）。 }
function NotifyBuildPayload(AKind: TNotifyKind; const ASession,
  AText: string): TNotifyPayload;
function NotifyTitleFor(AKind: TNotifyKind): string;

{ 词表稳定名（日志/状态面；panic-free）。 }
function NotifyKindName(AKind: TNotifyKind): string;
function NotifySkipName(ASkip: TNotifySkip): string;
function NotifyFailureName(AFailure: TNotifyFailure): string;
function NotifyChannelName(AChannel: TNotifyChannelKind): string;

{ 文本渲染上限（剥控制字符/换行归一为单行；超限截断加省略号）。 }
function NotifyTextLine(const AText: string; AMaxLen: Integer): string;

{ 台账判空（会话切换/清理用）。 }
function NotifyLedgerEmpty(const ALedger: TNotifyLedger): Boolean;

{ 台账表：查（缺席返回 -1）+ 确保（满则淘汰最久未触达；返回下标）。 }
function NotifyTableFind(const ATable: TNotifyLedgerTable;
  const ASession: string): Integer;
function NotifyTableEnsure(var ATable: TNotifyLedgerTable;
  const ASession: string; ANowMs: Int64): Integer;

{ 台账表记账（唯一写点）：每会话台账 + 全局聚合同时更新。
  `NotifyTableRecordSent` 计已发；`NotifyTableRecordSkip` 计逐原因跳过
  （`nsSend` 是 no-op，防误用把「应发」记成「已跳过」）。 }
procedure NotifyTableRecordSent(var ATable: TNotifyLedgerTable;
  const ASession: string; ANowMs: Int64; const AReq: TNotifyRequest);
procedure NotifyTableRecordSkip(var ATable: TNotifyLedgerTable;
  const ASession: string; ANowMs: Int64; const AReq: TNotifyRequest;
  ASkip: TNotifySkip);

{ 投递失败记账（唯一写点）：按真实归类入桶；`nfDelivered`/`nfNone` 是 no-op
  （成功走 NotifyTableRecordSent，哨兵不入账）。失败**不计** suppressed。
  可重试类（retryable/throttled/channel-error）同时进有界 pending 队列，
  退避由 `NotifyRetryDelayMs` 计算（429 Retry-After 作下限）。 }
procedure NotifyTableRecordFailure(var ATable: TNotifyLedgerTable;
  const ASession: string; ANowMs: Int64; const AReq: TNotifyRequest;
  const AResult: TNotifyResult; ARetryBaseMs: Int64);

{ 取走一条到期重试（take 语义：移除即交还投递；成败再回流记账）。 }
function NotifyPendingTake(var ATable: TNotifyLedgerTable; ANowMs: Int64;
  out AReq: TNotifyRequest; out AAttempts: Integer): Boolean;

{ 观测快照（纯读；`SuppressedTotal` = 各跳过原因之和，
  `FailedTotal` = 各投递失败之和，两者互斥口径）。 }
function NotifyStatsOf(const ATable: TNotifyLedgerTable): TNotifyStats;

{ 注册态稳定名（观测面/日志用；与 TNotifyState 一一对应）。 }
function NotifyStateName(AState: TNotifyState): string;

implementation

function NotifyFailResult(AFailure: TNotifyFailure;
  ARetryAfterMs: Int64): TNotifyResult;
begin
  Result.Failure := AFailure;
  Result.RetryAfterMs := ARetryAfterMs;
end;

function TServerNotifyNullChannel.Send(const AReq: TNotifyRequest): TNotifyResult;
begin
  { 未装配渠道绝不伪造成功：明确报永久失败（不重试、不改注册态）。 }
  Result.Failure := nfPermanent;
  Result.RetryAfterMs := 0;
end;

function TServerNotifyNullChannel.ChannelKind: TNotifyChannelKind;
begin
  Result := nckWebPush;
end;

function CoalesceMsOf(const AParams: TNotifyParams): Int64;
begin
  if AParams.CoalesceMs > 0 then
    Result := AParams.CoalesceMs
  else
    Result := kNotifyCoalesceDefaultMs;
end;

function NotifyDecide(const ALedger: TNotifyLedger;
  const AReq: TNotifyRequest; const AParams: TNotifyParams;
  AState: TNotifyState): TNotifyDecision;
var
  LWindow: Int64;
begin
  { N2：只允许三类终态/待批准进入；调用方负责不在增量期调用，这里再兜
    一层「请求字段完整」——空字段属调用方 bug，跳过而不发空通知。 }
  if not AParams.Enabled then
  begin
    Result.Skip := nsDisabled;
    Exit;
  end;
  if (AReq.Session = '') or (AReq.TurnId = '') then
  begin
    Result.Skip := nsInvalid;
    Exit;
  end;
  if AState = nstDenied then
  begin
    Result.Skip := nsDenied;
    Exit;
  end;
  if AState <> nstRegistered then
  begin
    Result.Skip := nsUnregistered;
    Exit;
  end;
  if (ALedger.Session = AReq.Session)
    and (ALedger.KindTurnId[AReq.Kind] = AReq.TurnId) then
  begin
    Result.Skip := nsDuplicate;   { N3：同回合同类别 }
    Exit;
  end;
  LWindow := CoalesceMsOf(AParams);
  if (ALedger.Session = AReq.Session)
    and (ALedger.KindTurnId[AReq.Kind] <> '')
    and (AReq.AtMs >= ALedger.KindSentMs[AReq.Kind])
    and ((AReq.AtMs - ALedger.KindSentMs[AReq.Kind]) < LWindow) then
  begin
    Result.Skip := nsCoalesced;   { N4：窗口按类别独立，边界取严格小于 }
    Exit;
  end;
  Result.Skip := nsSend;
end;

procedure NotifyNoteSent(var ALedger: TNotifyLedger;
  const AReq: TNotifyRequest);
begin
  if ALedger.Session <> AReq.Session then
  begin
    ALedger.Session := AReq.Session;
    ALedger.SentCount := 0;
    ALedger.SuppressedCount := 0;
  end;
  ALedger.LastKind := AReq.Kind;
  ALedger.LastTurnId := AReq.TurnId;
  ALedger.LastSentMs := AReq.AtMs;
  ALedger.KindSentMs[AReq.Kind] := AReq.AtMs;
  ALedger.KindTurnId[AReq.Kind] := AReq.TurnId;
  Inc(ALedger.SentCount);
end;

procedure NotifyNoteSkipped(var ALedger: TNotifyLedger;
  const AReq: TNotifyRequest; ASkip: TNotifySkip);
begin
  if ASkip = nsSend then
    Exit;
  if ALedger.Session <> AReq.Session then
  begin
    ALedger.Session := AReq.Session;
    ALedger.SentCount := 0;
    ALedger.SuppressedCount := 0;
  end;
  Inc(ALedger.SuppressedCount);
end;

function SuccessfulStatus(AStatus: Integer): Boolean;
begin
  { 2xx 一律视为渠道已接受（APNs 200 / Web Push 201 / FCM 200…）。 }
  Result := (AStatus >= 200) and (AStatus <= 299);
end;

function TokenGone(AChannel: TNotifyChannelKind; AStatus: Integer;
  const ACode: string): Boolean;
begin
  { 渠道差异只在这一张表：token/subscription 永久失效的判定。 }
  Result := False;
  if AChannel = nckApns then
    Result := (AStatus = 410) or ((AStatus = 400)
      and ((ACode = 'BadDeviceToken') or (ACode = 'DeviceTokenNotForTopic')
        or (ACode = 'Unregistered')))
  else if AChannel = nckFcm then
    Result := (AStatus = 404) or ((AStatus = 400)
      and ((ACode = 'UNREGISTERED') or (ACode = 'INVALID_ARGUMENT')))
  else if AChannel = nckWebPush then
    Result := (AStatus = 404) or (AStatus = 410)
      or ((AStatus = 400) and (ACode = 'InvalidRegistration'));
end;

function NotifyClassify(AChannel: TNotifyChannelKind; AStatus: Integer;
  const ACode: string): TNotifyResult;
begin
  Result.Failure := nfDelivered;
  Result.RetryAfterMs := 0;
  if SuccessfulStatus(AStatus) then
    Exit;
  if TokenGone(AChannel, AStatus, ACode) then
  begin
    Result.Failure := nfTokenInvalid;
    Exit;
  end;
  case AStatus of
    401, 403:
      Result.Failure := nfPermissionDenied;
    429:
      Result.Failure := nfThrottled;
    408, 425:
      Result.Failure := nfRetryable;
    400, 413, 422:
      Result.Failure := nfPermanent;
  else
    if (AStatus >= 500) and (AStatus <= 599) then
      Result.Failure := nfRetryable
    else if AStatus <= 0 then
      Result.Failure := nfRetryable   { 连接层失败：可退避重试 }
    else
      Result.Failure := nfPermanent;
  end;
end;

function NotifyApplyOutcome(const AResult: TNotifyResult;
  AState: TNotifyState; out ANext: TNotifyState): Boolean;
begin
  ANext := AState;
  case AResult.Failure of
    nfTokenInvalid:
      ANext := nstTokenInvalid;
    nfPermissionDenied:
      ANext := nstDenied;
  else
    ANext := AState;   { 可重试/限流/通道异常一律不动注册态 }
  end;
  Result := ANext <> AState;
end;

function NotifyRetryDelayMs(const AResult: TNotifyResult;
  AAttempt: Integer; ABaseMs: Int64): Int64;
var
  I: Integer;
  LBase: Int64;
begin
  if AAttempt < 0 then
    I := 0
  else
    I := AAttempt;
  LBase := ABaseMs;
  if LBase <= 0 then
    LBase := kNotifyBackoffBaseMs;
  if I > 16 then
    I := 16;              { 防 1 shl 溢出；早已封顶 }
  Result := LBase shl I;
  if Result > kNotifyBackoffCapMs then
    Result := kNotifyBackoffCapMs;
  { 渠道明示的 Retry-After 是下限（不得早于它重试）。 }
  if (AResult.RetryAfterMs > 0) and (Result < AResult.RetryAfterMs) then
    Result := AResult.RetryAfterMs;
end;

function NotifyKindName(AKind: TNotifyKind): string;
begin
  if AKind = nkTurnDone then
    Result := 'turn-done'
  else if AKind = nkTurnFailed then
    Result := 'turn-failed'
  else if AKind = nkApprovalPending then
    Result := 'approval-pending'
  else
    Result := 'unknown';
end;

function NotifySkipName(ASkip: TNotifySkip): string;
begin
  if ASkip = nsSend then
    Result := 'send'
  else if ASkip = nsDisabled then
    Result := 'disabled'
  else if ASkip = nsUnregistered then
    Result := 'unregistered'
  else if ASkip = nsDenied then
    Result := 'denied'
  else if ASkip = nsInvalid then
    Result := 'invalid-request'
  else if ASkip = nsDuplicate then
    Result := 'duplicate'
  else if ASkip = nsCoalesced then
    Result := 'coalesced'
  else if ASkip = nsNoChannel then
    Result := 'no-channel'
  else
    Result := 'unknown';
end;

function NotifyFailureName(AFailure: TNotifyFailure): string;
begin
  if AFailure = nfNone then
    Result := 'none'
  else if AFailure = nfDelivered then
    Result := 'delivered'
  else if AFailure = nfRetryable then
    Result := 'retryable'
  else if AFailure = nfThrottled then
    Result := 'throttled'
  else if AFailure = nfTokenInvalid then
    Result := 'token-invalid'
  else if AFailure = nfPermissionDenied then
    Result := 'permission-denied'
  else if AFailure = nfPermanent then
    Result := 'permanent'
  else if AFailure = nfChannelError then
    Result := 'channel-error'
  else
    Result := 'unknown';
end;

function NotifyChannelName(AChannel: TNotifyChannelKind): string;
begin
  if AChannel = nckApns then
    Result := 'apns'
  else if AChannel = nckFcm then
    Result := 'fcm'
  else if AChannel = nckWebPush then
    Result := 'webpush'
  else
    Result := 'unknown';
end;

{ 截断判定：AFromIdx 之后是否只剩会被本函数丢弃的字符（是=已完整显示）。 }
function TailOnlyFiller(const AText: string; AFromIdx: Integer): Boolean;
var
  J: Integer;
  Ch: Char;
begin
  J := AFromIdx + 1;
  while J <= Length(AText) do
  begin
    Ch := AText[J];
    if not (((Ch < ' ') or (Ch = #127)) or ((Ch = ' ') and (J = Length(AText)))) then
      Exit(False);
    Inc(J);
  end;
  Result := True;
end;

{ 单行归一：换行/制表折叠为空格、控制字符丢弃、连续空白折叠；
  上限语义 = 恰好等于上限即完整显示，只有还有可见字符才截断补 '...'。 }
function NotifyTextLine(const AText: string; AMaxLen: Integer): string;
var
  I, N: Integer;
  Ch: Char;
  LOut: string;
begin
  LOut := '';
  N := 0;
  I := 1;
  while I <= Length(AText) do
  begin
    Ch := AText[I];
    if (Ch = #10) or (Ch = #13) or (Ch = #9) then
      Ch := ' ';
    if (Ch < ' ') or (Ch = #127) then
    begin
      Inc(I);
      Continue;
    end;
    if (Ch = ' ') and (N > 0) and (LOut[N] = ' ') then
    begin
      Inc(I);
      Continue;
    end;
    Inc(N);
    LOut := LOut + Ch;
    if (AMaxLen > 0) and (N >= AMaxLen) then
    begin
      if TailOnlyFiller(AText, I) then
        Result := LOut
      else
        Result := LOut + '...';
      Exit;
    end;
    Inc(I);
  end;
  Result := LOut;
end;

function NotifyTitleFor(AKind: TNotifyKind): string;
begin
  if AKind = nkTurnDone then
    Result := 'code888: turn finished'
  else if AKind = nkTurnFailed then
    Result := 'code888: turn failed'
  else if AKind = nkApprovalPending then
    Result := 'code888: approval needed'
  else
    Result := 'code888: notice';
  Result := NotifyTextLine(Result, kNotifyTitleMax);
end;

function NotifyBuildPayload(AKind: TNotifyKind; const ASession,
  AText: string): TNotifyPayload;
var
  LBody: string;
begin
  Result.Title := NotifyTitleFor(AKind);
  LBody := NotifyTextLine(AText, kNotifyBodyMax);
  if LBody = '' then
  begin
    { 空/纯空白：回退到会话标识，绝不发空通知。 }
    if ASession <> '' then
      LBody := 'session ' + ASession
    else
      LBody := 'code888 notice';
  end;
  Result.Body := LBody;
end;

function NotifyLedgerEmpty(const ALedger: TNotifyLedger): Boolean;
begin
  Result := (ALedger.Session = '') and (ALedger.LastTurnId = '')
    and (ALedger.SentCount = 0) and (ALedger.SuppressedCount = 0);
end;

function NotifyTableFind(const ATable: TNotifyLedgerTable;
  const ASession: string): Integer;
var
  I: Integer;
begin
  for I := 0 to ATable.Count - 1 do
    if ATable.Entries[I].Ledger.Session = ASession then
      Exit(I);
  Result := -1;
end;

function NotifyTableEnsure(var ATable: TNotifyLedgerTable;
  const ASession: string; ANowMs: Int64): Integer;
var
  I, Victim: Integer;
  Oldest: Int64;
begin
  Result := NotifyTableFind(ATable, ASession);
  if Result >= 0 then
  begin
    ATable.Entries[Result].LastTouchMs := ANowMs;
    Exit;
  end;
  if ATable.Count < kNotifyLedgerCap then
  begin
    Result := ATable.Count;
    Inc(ATable.Count);
  end
  else
  begin
    { 满：淘汰最久未触达（LRU）。同戳时取最小下标，保证确定性。 }
    Victim := 0;
    Oldest := ATable.Entries[0].LastTouchMs;
    for I := 1 to ATable.Count - 1 do
      if ATable.Entries[I].LastTouchMs < Oldest then
      begin
        Oldest := ATable.Entries[I].LastTouchMs;
        Victim := I;
      end;
    Result := Victim;
    Inc(ATable.Evictions);
  end;
  ATable.Entries[Result].Ledger := Default(TNotifyLedger);
  ATable.Entries[Result].Ledger.Session := ASession;
  ATable.Entries[Result].LastTouchMs := ANowMs;
end;


procedure NotifyTableRecordSent(var ATable: TNotifyLedgerTable;
  const ASession: string; ANowMs: Int64; const AReq: TNotifyRequest);
var
  Idx: Integer;
begin
  Idx := NotifyTableEnsure(ATable, ASession, ANowMs);
  NotifyNoteSent(ATable.Entries[Idx].Ledger, AReq);
  Inc(ATable.SentTotal);
end;

procedure NotifyTableRecordSkip(var ATable: TNotifyLedgerTable;
  const ASession: string; ANowMs: Int64; const AReq: TNotifyRequest;
  ASkip: TNotifySkip);
var
  Idx: Integer;
begin
  if ASkip = nsSend then
    Exit;
  Idx := NotifyTableEnsure(ATable, ASession, ANowMs);
  NotifyNoteSkipped(ATable.Entries[Idx].Ledger, AReq, ASkip);
  Inc(ATable.SkipCounts[ASkip]);
end;

function RetryableFailure(AFailure: TNotifyFailure): Boolean;
begin
  { 令牌失效/权限拒绝/永久失败不重试（向死 token 重试只会放大噪声）。 }
  Result := (AFailure = nfRetryable) or (AFailure = nfThrottled)
    or (AFailure = nfChannelError);
end;

procedure NotifyTableRecordFailure(var ATable: TNotifyLedgerTable;
  const ASession: string; ANowMs: Int64; const AReq: TNotifyRequest;
  const AResult: TNotifyResult; ARetryBaseMs: Int64);
var
  Idx, I, Attempts, Victim: Integer;
  Oldest: Int64;
begin
  if (AResult.Failure = nfDelivered) or (AResult.Failure = nfNone) then
    Exit;
  { 失败也要触达台账（会话有活跃记录），但不进 suppressed 桶。 }
  Idx := NotifyTableEnsure(ATable, ASession, ANowMs);
  if Idx < 0 then
    Exit;
  Inc(ATable.FailureCounts[AResult.Failure]);
  if not RetryableFailure(AResult.Failure) then
    Exit;
  { 同请求既有 pending 条目（幂等：重投失败不重复排队）。 }
  Attempts := 0;
  Victim := -1;
  for I := 0 to ATable.PendingCount - 1 do
    if (ATable.Pending[I].Req.Session = AReq.Session)
      and (ATable.Pending[I].Req.TurnId = AReq.TurnId)
      and (ATable.Pending[I].Req.Kind = AReq.Kind) then
    begin
      Victim := I;
      Attempts := ATable.Pending[I].Attempts;
      Break;
    end;
  if Attempts >= kNotifyRetryMaxAttempts then
  begin
    if Victim >= 0 then
    begin
      for I := Victim to ATable.PendingCount - 2 do
        ATable.Pending[I] := ATable.Pending[I + 1];
      Dec(ATable.PendingCount);
    end;
    Inc(ATable.RetryExhausted);   { 显式计数，不静默丢弃 }
    Exit;
  end;
  if Victim < 0 then
  begin
    if ATable.PendingCount >= kNotifyPendingCap then
    begin
      { 满：丢最旧（确定性）并显式计数。 }
      Victim := 0;
      Oldest := ATable.Pending[0].NextAtMs;
      for I := 1 to ATable.PendingCount - 1 do
        if ATable.Pending[I].NextAtMs < Oldest then
        begin
          Oldest := ATable.Pending[I].NextAtMs;
          Victim := I;
        end;
      for I := Victim to ATable.PendingCount - 2 do
        ATable.Pending[I] := ATable.Pending[I + 1];
      Dec(ATable.PendingCount);
      Inc(ATable.PendingDropped);
    end;
    Idx := ATable.PendingCount;
    Inc(ATable.PendingCount);
    ATable.Pending[Idx].Req := AReq;
    ATable.Pending[Idx].Attempts := 0;
  end
  else
    Idx := Victim;
  Inc(ATable.Pending[Idx].Attempts);
  ATable.Pending[Idx].NextAtMs := ANowMs +
    NotifyRetryDelayMs(AResult, ATable.Pending[Idx].Attempts - 1, ARetryBaseMs);
end;

function NotifyPendingTake(var ATable: TNotifyLedgerTable; ANowMs: Int64;
  out AReq: TNotifyRequest; out AAttempts: Integer): Boolean;
var
  I, Pick: Integer;
begin
  Result := False;
  AReq := Default(TNotifyRequest);
  AAttempts := 0;
  Pick := -1;
  for I := 0 to ATable.PendingCount - 1 do
    if ATable.Pending[I].NextAtMs <= ANowMs then
    begin
      Pick := I;
      Break;
    end;
  if Pick < 0 then
    Exit;
  Result := True;
  AReq := ATable.Pending[Pick].Req;
  AAttempts := ATable.Pending[Pick].Attempts;
  for I := Pick to ATable.PendingCount - 2 do
    ATable.Pending[I] := ATable.Pending[I + 1];
  Dec(ATable.PendingCount);
end;

function NotifyStatsOf(const ATable: TNotifyLedgerTable): TNotifyStats;
var
  S: TNotifySkip;
  F: TNotifyFailure;
begin
  Result.Sessions := ATable.Count;
  Result.SentTotal := ATable.SentTotal;
  Result.Evictions := ATable.Evictions;
  Result.SuppressedTotal := 0;
  for S := Low(TNotifySkip) to High(TNotifySkip) do
  begin
    Result.Skips[S] := ATable.SkipCounts[S];
    Result.SuppressedTotal := Result.SuppressedTotal + ATable.SkipCounts[S];
  end;
  Result.FailedTotal := 0;
  for F := Low(TNotifyFailure) to High(TNotifyFailure) do
  begin
    Result.Failures[F] := ATable.FailureCounts[F];
    Result.FailedTotal := Result.FailedTotal + ATable.FailureCounts[F];
  end;
  Result.PendingCount := ATable.PendingCount;
  Result.PendingDropped := ATable.PendingDropped;
  Result.RetryExhausted := ATable.RetryExhausted;
end;

function NotifyStateName(AState: TNotifyState): string;
begin
  if AState = nstRegistered then
    Result := 'registered'
  else if AState = nstTokenInvalid then
    Result := 'token-invalid'
  else if AState = nstDenied then
    Result := 'denied'
  else
    Result := 'unknown';
end;

{ ── TServerNotifyHub ────────────────────────────────────────────── }

var
  GNotifyHubCreated: Int64 = 0;
  GNotifyHubFreed: Int64 = 0;

function NotifyHubCreatedCount: Int64;
begin
  Result := GNotifyHubCreated;
end;

function NotifyHubFreedCount: Int64;
begin
  Result := GNotifyHubFreed;
end;

constructor TServerNotifyHub.Create;
begin
  inherited Create;
  Inc(GNotifyHubCreated);
  FMu := RecursiveMutex;
  FLedgers := Default(TNotifyLedgerTable);
  FChannel := nil;
  FParams := Default(TNotifyParams);
  FParams.Enabled := False;
  FState := nstUnknown;
end;

destructor TServerNotifyHub.Destroy;
begin
  Inc(GNotifyHubFreed);
  FChannel := nil;
  FMu := nil;
  inherited Destroy;
end;

procedure TServerNotifyHub.Configure(AChannel: IServerNotifyChannel;
  const AParams: TNotifyParams);
begin
  FMu.Acquire;
  try
    FChannel := AChannel;
    FParams := AParams;
    if AChannel = nil then
      FState := nstUnknown
    else if FState = nstUnknown then
      { 渠道在场即视为设备已注册；失效由失败归类回退（N5）。 }
      FState := nstRegistered;
  finally
    FMu.Release;
  end;
end;

function TServerNotifyHub.BeginSend(const AReq: TNotifyRequest;
  out ADecision: TNotifyDecision; out AChannel: IServerNotifyChannel;
  out AParams: TNotifyParams): Boolean;
var
  Idx: Integer;
begin
  ADecision := Default(TNotifyDecision);
  AChannel := nil;
  AParams := Default(TNotifyParams);
  FMu.Acquire;
  try
    AParams := FParams;
    { 未装配渠道：直接返回且**不建台账**（「未装配零成本」承诺；state=unknown
      已表达本机无通知能力）。渠道存在才建条目做可解释记账。 }
    if FChannel = nil then
      Exit(False);
    Idx := NotifyTableEnsure(FLedgers, AReq.Session, AReq.AtMs);
    if Idx < 0 then
    begin
      ADecision.Skip := nsInvalid;
      Exit(False);
    end;
    ADecision := NotifyDecide(FLedgers.Entries[Idx].Ledger, AReq, FParams,
      FState);
    if ADecision.Skip <> nsSend then
    begin
      NotifyTableRecordSkip(FLedgers, AReq.Session, AReq.AtMs, AReq,
        ADecision.Skip);
      Exit(False);
    end;
    AChannel := FChannel;
    Result := AChannel <> nil;
    { 未装配渠道：**不入账**（保持「未装配零成本」承诺——每 turn 都建台账
      是白费；`state=unknown` 已足够表达「本机没有通知能力」）。
      `nsNoChannel` 桶保留给「已装配 hub 但渠道被卸载」的路径，语义不减。 }
  finally
    FMu.Release;
  end;
end;

procedure TServerNotifyHub.NoteSent(const AReq: TNotifyRequest);
begin
  FMu.Acquire;
  try
    NotifyTableRecordSent(FLedgers, AReq.Session, AReq.AtMs, AReq);
  finally
    FMu.Release;
  end;
end;

procedure TServerNotifyHub.NoteSkip(const AReq: TNotifyRequest;
  ASkip: TNotifySkip);
begin
  FMu.Acquire;
  try
    NotifyTableRecordSkip(FLedgers, AReq.Session, AReq.AtMs, AReq, ASkip);
  finally
    FMu.Release;
  end;
end;

procedure TServerNotifyHub.NoteFailure(const AReq: TNotifyRequest;
  const AResult: TNotifyResult; ARetryBaseMs: Int64);
var
  LNext: TNotifyState;
begin
  FMu.Acquire;
  try
    NotifyTableRecordFailure(FLedgers, AReq.Session, AReq.AtMs, AReq, AResult,
      ARetryBaseMs);
    { 别名纪律：out 形参不得与 in 实参同一变量（FPC 会先清 out）。 }
    LNext := FState;
    NotifyApplyOutcome(AResult, FState, LNext);
    FState := LNext;
  finally
    FMu.Release;
  end;
end;

function TServerNotifyHub.PumpDue(ANowMs: Int64; AMaxBatch: Integer): Integer;
var
  LReq: TNotifyRequest;
  LAttempts, LLoop, LMax: Integer;
  LResult: TNotifyResult;
  LCh: IServerNotifyChannel;
  LParams: TNotifyParams;
begin
  Result := 0;
  if not HasPending then
    Exit;   { 空闲零开销：不取锁、不分配（accept 循环每 200ms 调它） }
  LMax := AMaxBatch;
  if LMax <= 0 then
    LMax := kNotifyPendingCap;
  SnapshotChannelParams(LCh, LParams);
  if LCh = nil then
    Exit;   { 未装配渠道：保留 pending，待装配后再投（不是丢弃） }
  for LLoop := 1 to LMax do
  begin
    if not TakeDue(ANowMs, LReq, LAttempts) then
      Break;
    try
      LResult := LCh.Send(LReq);
      if LResult.Failure = nfDelivered then
      begin
        NoteSent(LReq);
        Inc(Result);
      end
      else
        NoteFailure(LReq, LResult, LParams.RetryBaseMs);
    except
      { 单条异常不拖垮整批；记 channel-error 并回流重试计划。 }
      try
        NoteFailure(LReq, NotifyFailResult(nfChannelError, 0),
          LParams.RetryBaseMs);
      except
      end;
    end;
  end;
end;

function TServerNotifyHub.TakeDue(ANowMs: Int64; out AReq: TNotifyRequest;
  out AAttempts: Integer): Boolean;
begin
  FMu.Acquire;
  try
    Result := NotifyPendingTake(FLedgers, ANowMs, AReq, AAttempts);
  finally
    FMu.Release;
  end;
end;

procedure TServerNotifyHub.SnapshotChannelParams(
  out AChannel: IServerNotifyChannel; out AParams: TNotifyParams);
begin
  FMu.Acquire;
  try
    AChannel := FChannel;
    AParams := FParams;
  finally
    FMu.Release;
  end;
end;

function TServerNotifyHub.Snapshot: TNotifyHubSnapshot;
begin
  FMu.Acquire;
  try
    Result.State := FState;
    Result.Stats := NotifyStatsOf(FLedgers);
  finally
    FMu.Release;
  end;
end;

function TServerNotifyHub.LedgerFor(const ASession: string): TNotifyLedger;
var
  Idx: Integer;
begin
  Result := Default(TNotifyLedger);
  FMu.Acquire;
  try
    Idx := NotifyTableFind(FLedgers, ASession);
    if Idx >= 0 then
      Result := FLedgers.Entries[Idx].Ledger;
  finally
    FMu.Release;
  end;
end;

function TServerNotifyHub.HasPending: Boolean;
begin
  FMu.Acquire;
  try
    Result := FLedgers.PendingCount > 0;
  finally
    FMu.Release;
  end;
end;

end.
