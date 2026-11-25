program test_notify;

{**
 * MC5 离场通知接口层纯门（server 模块）。
 *
 * 本套件只验证**引擎侧决策与失败语义**，不验证任何真机/公网送达：
 *   N1 通知不承重（跳过后 turn 结果/状态不变；纯函数无副作用）
 *   N2 只三类终态/待批准；incremental 不进模型（门以「非三类」的调用方契约
 *      断言 = 请求构造只有三类，且 invalid 请求一律跳过）
 *   N3 去重键 = (session, turnId, kind)
 *   N4 同会话同类在 CoalesceMs 窗口内合并
 *   N5 失败归类 + 注册态迁移 + 退避封顶（429 Retry-After 作下限）
 * 另含词表稳定名、文本单行归一、null 通道不伪造成功。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.server.notify;

var
  T: TTestSuite;

function Params(ACoalesceMs: Int64): TNotifyParams;
begin
  Result.Enabled := True;
  Result.CoalesceMs := ACoalesceMs;
end;

function Req(AKind: TNotifyKind; const ASession, ATurnId: string;
  AAtMs: Int64): TNotifyRequest;
begin
  Result.Kind := AKind;
  Result.Session := ASession;
  Result.TurnId := ATurnId;
  Result.AtMs := AAtMs;
end;

type
  { 纯面用的最小渠道：记录调用次数，结果由测试指定（引用计数归 hub 所有）。 }
  TProbeChannel = class(TInterfacedObject, IServerNotifyChannel)
  public
    Calls: Integer;
    Result: TNotifyResult;
    function Send(const AReq: TNotifyRequest): TNotifyResult;
    function ChannelKind: TNotifyChannelKind;
  end;

function TProbeChannel.Send(const AReq: TNotifyRequest): TNotifyResult;
begin
  Inc(Calls);
  Result := Self.Result;
end;

function TProbeChannel.ChannelKind: TNotifyChannelKind;
begin
  Result := nckFcm;
end;

function FailRes(AFailure: TNotifyFailure; ARetryAfterMs: Int64): TNotifyResult;
begin
  Result.Failure := AFailure;
  Result.RetryAfterMs := ARetryAfterMs;
end;

{ ── N2/N3/N4 决策纯面 ─────────────────────────────────────────────── }

procedure TestNotifyDecideBasic;
var
  L: TNotifyLedger;
  D: TNotifyDecision;
begin
  L := Default(TNotifyLedger);
  CheckTrue(NotifyLedgerEmpty(L), 'fresh ledger empty');

  D := NotifyDecide(L, Req(nkTurnDone, 's1', 't1', 1000), Params(60000),
    nstRegistered);
  CheckTrue(D.Skip = nsSend, 'registered + complete → send');

  NotifyNoteSent(L, Req(nkTurnDone, 's1', 't1', 1000));
  CheckEqual(1, L.SentCount, 'sent counted');
  CheckEqual(0, L.SuppressedCount, 'no suppression yet');

  { N3：同 turn 同 kind 重放 → 去重（重连/重放不重复打扰）。 }
  D := NotifyDecide(L, Req(nkTurnDone, 's1', 't1', 1500), Params(60000),
    nstRegistered);
  CheckTrue(D.Skip = nsDuplicate, 'same turn+kind duplicate');

  { 同 turn 不同 kind（完成 → 之后失败重试同一 turn id 不可能，但纯面须区分）。 }
  D := NotifyDecide(L, Req(nkTurnFailed, 's1', 't1', 1500), Params(60000),
    nstRegistered);
  CheckTrue(D.Skip = nsSend, 'different kind same turn → send');
end;

procedure TestNotifyCoalesce;
var
  L: TNotifyLedger;
  D: TNotifyDecision;
begin
  L := Default(TNotifyLedger);
  NotifyNoteSent(L, Req(nkTurnDone, 's1', 't1', 1000));

  { N4：窗口内不同 turn 同类 → 合并。 }
  D := NotifyDecide(L, Req(nkTurnDone, 's1', 't2', 1000 + 59999),
    Params(60000), nstRegistered);
  CheckTrue(D.Skip = nsCoalesced, 'inside window coalesced');

  { 窗口边界（恰好等于窗口）→ 放行：`<` 而非 `<=` 的单源边界。 }
  D := NotifyDecide(L, Req(nkTurnDone, 's1', 't2', 1000 + 60000),
    Params(60000), nstRegistered);
  CheckTrue(D.Skip = nsSend, 'window boundary sends');

  { 不同 kind 不受合并影响。 }
  D := NotifyDecide(L, Req(nkTurnFailed, 's1', 't2', 1000 + 1),
    Params(60000), nstRegistered);
  CheckTrue(D.Skip = nsSend, 'different kind not coalesced');

  { CoalesceMs<=0 取缺省（60s）：1s 差仍合并。 }
  D := NotifyDecide(L, Req(nkTurnDone, 's1', 't9', 1000 + 1000),
    Params(0), nstRegistered);
  CheckTrue(D.Skip = nsCoalesced, 'default window used when <=0');

  { 不同会话各自独立（台账 per-session 单条，换了就重置计数）。 }
  D := NotifyDecide(L, Req(nkTurnDone, 's2', 't1', 1000 + 1),
    Params(60000), nstRegistered);
  CheckTrue(D.Skip = nsSend, 'other session independent');
  NotifyNoteSent(L, Req(nkTurnDone, 's2', 't1', 1001));
  CheckEqual('s2', L.Session, 'ledger switched session');
  CheckEqual(1, L.SentCount, 'per-session counter reset');
end;

procedure TestNotifyStateGates;
var
  L: TNotifyLedger;
  D: TNotifyDecision;
  P: TNotifyParams;
begin
  L := Default(TNotifyLedger);
  P := Params(60000);

  P.Enabled := False;
  D := NotifyDecide(L, Req(nkTurnDone, 's1', 't1', 1), P, nstRegistered);
  CheckTrue(D.Skip = nsDisabled, 'disabled gate');
  P.Enabled := True;

  D := NotifyDecide(L, Req(nkTurnDone, 's1', 't1', 1), P, nstUnknown);
  CheckTrue(D.Skip = nsUnregistered, 'unknown state not sendable');
  D := NotifyDecide(L, Req(nkTurnDone, 's1', 't1', 1), P, nstTokenInvalid);
  CheckTrue(D.Skip = nsUnregistered, 'invalid token not sendable');
  D := NotifyDecide(L, Req(nkTurnDone, 's1', 't1', 1), P, nstDenied);
  CheckTrue(D.Skip = nsDenied, 'denied is distinct from unregistered');

  { 缺字段 = 调用方 bug：跳过而不发（不是"发个空通知"）。 }
  D := NotifyDecide(L, Req(nkTurnDone, '', 't1', 1), P, nstRegistered);
  CheckTrue(D.Skip = nsInvalid, 'empty session invalid');
  D := NotifyDecide(L, Req(nkTurnDone, 's1', '', 1), P, nstRegistered);
  CheckTrue(D.Skip = nsInvalid, 'empty turn id invalid');
end;

procedure TestNotifySkippedAccounting;
var
  L: TNotifyLedger;
begin
  L := Default(TNotifyLedger);
  NotifyNoteSkipped(L, Req(nkTurnDone, 's1', 't1', 10), nsCoalesced);
  CheckEqual(1, L.SuppressedCount, 'suppression counted');
  CheckEqual(0, L.SentCount, 'skip does not count as sent');
  CheckEqual('', L.LastTurnId, 'skip does not consume dedup slot');

  { nsSend 记账是 no-op（防止误用把"应发"记成"已发"）。 }
  NotifyNoteSkipped(L, Req(nkTurnDone, 's1', 't1', 10), nsSend);
  CheckEqual(1, L.SuppressedCount, 'nsSend no-op');
end;

{ ── N5 失败归类 / 注册态 / 退避 ─────────────────────────────────── }

procedure TestNotifyClassifyApns;
var
  R: TNotifyResult;
begin
  R := NotifyClassify(nckApns, 200, '');
  CheckTrue(R.Failure = nfDelivered, 'apns 200 delivered');
  R := NotifyClassify(nckApns, 410, 'Unregistered');
  CheckTrue(R.Failure = nfTokenInvalid, 'apns 410 unregistered');
  R := NotifyClassify(nckApns, 400, 'BadDeviceToken');
  CheckTrue(R.Failure = nfTokenInvalid, 'apns 400 BadDeviceToken');
  R := NotifyClassify(nckApns, 400, 'BadCollapseId');
  CheckTrue(R.Failure = nfPermanent, 'apns 400 other code permanent');
  R := NotifyClassify(nckApns, 403, '');
  CheckTrue(R.Failure = nfPermissionDenied, 'apns 403 denied');
  R := NotifyClassify(nckApns, 429, 'TooManyRequests');
  CheckTrue(R.Failure = nfThrottled, 'apns 429 throttled');
  R := NotifyClassify(nckApns, 503, '');
  CheckTrue(R.Failure = nfRetryable, 'apns 503 retryable');
  R := NotifyClassify(nckApns, 0, '');
  CheckTrue(R.Failure = nfRetryable, 'apns connection failure retryable');
end;

procedure TestNotifyClassifyFcmWebPush;
var
  R: TNotifyResult;
begin
  R := NotifyClassify(nckFcm, 404, 'UNREGISTERED');
  CheckTrue(R.Failure = nfTokenInvalid, 'fcm 404 unregistered');
  R := NotifyClassify(nckFcm, 400, 'UNREGISTERED');
  CheckTrue(R.Failure = nfTokenInvalid, 'fcm 400 UNREGISTERED');
  R := NotifyClassify(nckFcm, 400, 'SOMETHING_ELSE');
  CheckTrue(R.Failure = nfPermanent, 'fcm 400 other permanent');
  R := NotifyClassify(nckFcm, 401, '');
  CheckTrue(R.Failure = nfPermissionDenied, 'fcm 401 denied');
  R := NotifyClassify(nckFcm, 500, '');
  CheckTrue(R.Failure = nfRetryable, 'fcm 500 retryable');

  R := NotifyClassify(nckWebPush, 201, '');
  CheckTrue(R.Failure = nfDelivered, 'webpush 201 delivered');
  R := NotifyClassify(nckWebPush, 404, '');
  CheckTrue(R.Failure = nfTokenInvalid, 'webpush 404 gone');
  R := NotifyClassify(nckWebPush, 410, '');
  CheckTrue(R.Failure = nfTokenInvalid, 'webpush 410 gone');
  R := NotifyClassify(nckWebPush, 413, '');
  CheckTrue(R.Failure = nfPermanent, 'webpush 413 permanent');
  R := NotifyClassify(nckWebPush, 425, '');
  CheckTrue(R.Failure = nfRetryable, 'webpush 425 retryable');
end;

procedure TestNotifyStateTransition;
var
  R: TNotifyResult;
  Next: TNotifyState;
begin
  R.Failure := nfDelivered;
  R.RetryAfterMs := 0;
  CheckFalse(NotifyApplyOutcome(R, nstRegistered, Next), 'delivered no change');
  CheckTrue(Next = nstRegistered, 'stays registered');

  R.Failure := nfTokenInvalid;
  CheckTrue(NotifyApplyOutcome(R, nstRegistered, Next), 'token invalid changes');
  CheckTrue(Next = nstTokenInvalid, '→ token invalid');

  R.Failure := nfPermissionDenied;
  CheckTrue(NotifyApplyOutcome(R, nstRegistered, Next), 'denied changes');
  CheckTrue(Next = nstDenied, '→ denied');

  { 可重试失败不得改注册态（否则临时抖动会把设备永久摘除）。 }
  R.Failure := nfRetryable;
  CheckFalse(NotifyApplyOutcome(R, nstRegistered, Next),
    'retryable keeps registration');
  CheckTrue(Next = nstRegistered, 'retryable stays');
  R.Failure := nfThrottled;
  CheckFalse(NotifyApplyOutcome(R, nstRegistered, Next),
    'throttled keeps registration');
  R.Failure := nfChannelError;
  CheckFalse(NotifyApplyOutcome(R, nstRegistered, Next),
    'channel error keeps registration');
end;

procedure TestNotifyBackoff;
var
  R: TNotifyResult;
begin
  R.Failure := nfRetryable;
  R.RetryAfterMs := 0;
  CheckEqual(Int64(1000), NotifyRetryDelayMs(R, 0, kNotifyBackoffBaseMs), 'attempt 0 = base');
  CheckEqual(Int64(2000), NotifyRetryDelayMs(R, 1, kNotifyBackoffBaseMs), 'doubles');
  CheckEqual(Int64(4000), NotifyRetryDelayMs(R, 2, kNotifyBackoffBaseMs), 'doubles again');
  CheckEqual(Int64(32000), NotifyRetryDelayMs(R, 5, kNotifyBackoffBaseMs), '32s');
  CheckEqual(Int64(60000), NotifyRetryDelayMs(R, 6, kNotifyBackoffBaseMs), 'capped at 60s');
  CheckEqual(Int64(60000), NotifyRetryDelayMs(R, 64, kNotifyBackoffBaseMs), 'cap stays at cap');
  CheckEqual(Int64(1000), NotifyRetryDelayMs(R, -5, kNotifyBackoffBaseMs), 'negative attempt clamps');

  { 429 的 Retry-After 是下限：退避不得早于渠道明示。 }
  R.Failure := nfThrottled;
  R.RetryAfterMs := 120000;
  CheckEqual(Int64(120000), NotifyRetryDelayMs(R, 0, kNotifyBackoffBaseMs),
    'retry-after wins as floor');
  R.RetryAfterMs := 500;
  CheckEqual(Int64(1000), NotifyRetryDelayMs(R, 0, kNotifyBackoffBaseMs),
    'backoff floor when retry-after smaller');
end;

{ ── 词表 / 文本 / null 通道 ───────────────────────────────────── }

procedure TestNotifyNames;
begin
  CheckEqual('turn-done', NotifyKindName(nkTurnDone), 'done name');
  CheckEqual('turn-failed', NotifyKindName(nkTurnFailed), 'failed name');
  CheckEqual('approval-pending', NotifyKindName(nkApprovalPending),
    'approval name');
  CheckEqual('send', NotifySkipName(nsSend), 'send skip');
  CheckEqual('coalesced', NotifySkipName(nsCoalesced), 'coalesced skip');
  CheckEqual('no-channel', NotifySkipName(nsNoChannel), 'no-channel skip');
  CheckEqual('delivered', NotifyFailureName(nfDelivered), 'delivered');
  CheckEqual('token-invalid', NotifyFailureName(nfTokenInvalid), 'token');
  CheckEqual('apns', NotifyChannelName(nckApns), 'apns name');
  CheckEqual('fcm', NotifyChannelName(nckFcm), 'fcm name');
  CheckEqual('webpush', NotifyChannelName(nckWebPush), 'webpush name');
end;

procedure TestNotifyTextLine;
begin
  CheckEqual('plain text', NotifyTextLine('plain text', 240), 'unchanged');
  CheckEqual('a b', NotifyTextLine('a' + #10 + 'b', 240), 'newline folded');
  CheckEqual('a b', NotifyTextLine('a' + #13#10 + 'b', 240),
    'crlf folded to one space');
  CheckEqual('a b', NotifyTextLine('a' + #9 + 'b', 240), 'tab folded');
  CheckEqual('a b', NotifyTextLine('a   b', 240), 'runs collapsed');
  CheckEqual('ab', NotifyTextLine('a' + #7 + 'b', 240), 'control dropped');
  CheckEqual('abc...', NotifyTextLine('abcdef', 3), 'truncated with ellipsis');
  CheckEqual('abcd', NotifyTextLine('abcd', 4), 'exact length no ellipsis');
  CheckEqual('', NotifyTextLine('', 240), 'empty stays empty');
end;

procedure TestNullChannelNeverFakesSuccess;
var
  Ch: IServerNotifyChannel;
  R: TNotifyResult;
begin
  Ch := TServerNotifyNullChannel.Create;
  R := Ch.Send(Req(nkTurnDone, 's1', 't1', 1));
  CheckTrue(R.Failure = nfPermanent, 'null channel is a hard failure');
  CheckFalse(R.Failure = nfDelivered, 'never claims delivered');
  CheckEqual(0, R.RetryAfterMs, 'no retry hint');
end;

{ ── 进程级 hub：只做加锁封装，判定/记账必须与纯函数**逐字段等价** ──
  防「hub 里悄悄长出第二套判据」：同一入参经 hub 与经纯函数的决策/统计
  必须完全一致。 }

procedure TestNotifyHubMatchesPureFunctions;
var
  Hub: TServerNotifyHub;
  Ch, LCh: TProbeChannel;
  Req1: TNotifyRequest;
  Snap: TNotifyHubSnapshot;
  Pure: TNotifyStats;
  Tab: TNotifyLedgerTable;
  L: TNotifyLedger;
begin
  Hub := TServerNotifyHub.Create;
  Ch := TProbeChannel.Create;
  Ch.Result := NotifyFailResult(nfDelivered, 0);
  try
    { 未装配：state=unknown、零台账（与「未装配零成本」同义）。 }
    Snap := Hub.Snapshot;
    CheckTrue(Snap.State = nstUnknown, 'hub starts unknown');
    CheckEqual(0, Snap.Stats.Sessions, 'no sessions before config');
    CheckEqual(Int64(0), Snap.Stats.SentTotal, 'no sent before config');

    LCh := TProbeChannel.Create;
    LCh.Result := NotifyFailResult(nfDelivered, 0);
    Hub.Configure(LCh, Params(60000));
    Snap := Hub.Snapshot;
    CheckTrue(Snap.State = nstRegistered, 'channel present → registered');

    Req1 := Req(nkTurnDone, 's1', 't1', 1000);
    Hub.NoteSent(Req1);
    Snap := Hub.Snapshot;
    CheckEqual(Int64(1), Snap.Stats.SentTotal, 'hub counted one sent');

    { 等价性：同一记账序列在裸表上跑一遍，统计必须逐字段相同。 }
    Tab := Default(TNotifyLedgerTable);
    NotifyTableRecordSent(Tab, 's1', 1000, Req1);
    Pure := NotifyStatsOf(Tab);
    CheckEqual(Pure.SentTotal, Snap.Stats.SentTotal, 'sent total equal');
    CheckEqual(Pure.SuppressedTotal, Snap.Stats.SuppressedTotal,
      'suppressed total equal');
    CheckEqual(Pure.Sessions, Snap.Stats.Sessions, 'sessions equal');
    CheckEqual(Pure.Evictions, Snap.Stats.Evictions, 'evictions equal');

    { 跳过与失败也走同一单源。 }
    Hub.NoteSkip(Req(nkTurnDone, 's1', 't2', 2000), nsCoalesced);
    NotifyTableRecordSkip(Tab, 's1', 2000, Req(nkTurnDone, 's1', 't2', 2000),
      nsCoalesced);
    Hub.NoteFailure(Req(nkTurnFailed, 's1', 't3', 3000),
      NotifyFailResult(nfTokenInvalid, 0), 1000);
    NotifyTableRecordFailure(Tab, 's1', 3000, Req(nkTurnFailed, 's1', 't3', 3000),
      NotifyFailResult(nfTokenInvalid, 0), 1000);
    Snap := Hub.Snapshot;
    Pure := NotifyStatsOf(Tab);
    CheckEqual(Pure.SuppressedTotal, Snap.Stats.SuppressedTotal,
      'skip parity');
    CheckEqual(Pure.FailedTotal, Snap.Stats.FailedTotal, 'failure parity');
    CheckEqual(Pure.Skips[nsCoalesced], Snap.Stats.Skips[nsCoalesced],
      'skip bucket parity');
    CheckEqual(Pure.Failures[nfTokenInvalid], Snap.Stats.Failures[nfTokenInvalid],
      'failure bucket parity');

    { N5：tokenInvalid 经 hub 记账后状态迁移（不可重试、摘注册）。 }
    CheckTrue(Snap.State = nstTokenInvalid, 'hub applies N5 transition');
    CheckTrue(Hub.LedgerFor('s1').SentCount = 1, 'ledger readable per session');

    { 卸载渠道：状态复位 unknown（不假装 registered）。 }
    Hub.Configure(nil, Default(TNotifyParams));
    CheckTrue(Hub.Snapshot.State = nstUnknown, 'unconfigure resets unknown');
  finally
    Ch.Free;
    Hub.Free;
  end;
end;

{ ── 多会话 × 多类别矩阵（D 刀）：hub 级台账必须按 (session, kind) 独立 ──
  单会话门无法证明「A 的窗口不影响 B」「A 的类别不影响 A 的另一类别」——
  多设备/多会话并发正是真实负载。 }

procedure TestNotifyMatrixMultiSession;
var
  Hub: TServerNotifyHub;
  LCh: TProbeChannel;
  Snap: TNotifyHubSnapshot;
  Dec: TNotifyDecision;
  Ch: IServerNotifyChannel;
  P: TNotifyParams;
begin
  Hub := TServerNotifyHub.Create;
  LCh := TProbeChannel.Create;
  LCh.Result := NotifyFailResult(nfDelivered, 0);
  try
    Hub.Configure(LCh, Params(60000));

    { 全部走 **BeginSend 真实决策**（不是直接记账）——否则门对窗口/去重逻辑
      不敏感，负控下仍绿（实测过一次，属假绿）。BeginSend 为 True 时由调用方
      投递并 NoteSent，与生产 Dispatch 同形。 }
    CheckTrue(Hub.BeginSend(Req(nkTurnDone, 'A', 'a1', 1000), Dec, Ch, P),
      'A done sends');
    Hub.NoteSent(Req(nkTurnDone, 'A', 'a1', 1000));
    CheckTrue(Hub.BeginSend(Req(nkTurnDone, 'B', 'b1', 1100), Dec, Ch, P),
      'B done sends independently');
    Hub.NoteSent(Req(nkTurnDone, 'B', 'b1', 1100));
    CheckTrue(Hub.BeginSend(Req(nkApprovalPending, 'A', 'h1', 1200), Dec, Ch, P),
      'A approval sends (other kind, same session)');
    Hub.NoteSent(Req(nkApprovalPending, 'A', 'h1', 1200));

    Snap := Hub.Snapshot;
    CheckEqual(Int64(3), Snap.Stats.SentTotal, 'three sends');
    CheckEqual(2, Snap.Stats.Sessions, 'two ledger entries');

    { A done @2000（距自己同类 1s）→ 合并；B done @2100 → 也合并。
      若台账是「全局单条最后类别」，A 的窗口会被 A 的 approval 冲掉 ⇒ 此处会
      真发（负控下精确红）。 }
    CheckFalse(Hub.BeginSend(Req(nkTurnDone, 'A', 'a2', 2000), Dec, Ch, P),
      'A done coalesces in its own window');
    CheckTrue(Dec.Skip = nsCoalesced, 'A skip reason coalesced');
    CheckFalse(Hub.BeginSend(Req(nkTurnDone, 'B', 'b2', 2100), Dec, Ch, P),
      'B done coalesces in its own window');
    CheckTrue(Dec.Skip = nsCoalesced, 'B skip reason coalesced');

    Snap := Hub.Snapshot;
    CheckEqual(Int64(2), Snap.Stats.Skips[nsCoalesced],
      'each session coalesced once');
    CheckEqual(Int64(3), Snap.Stats.SentTotal, 'no extra send');
    CheckEqual(Int64(2), Snap.Stats.SuppressedTotal,
      'suppression total = both windows only');

    { 逐会话台账独立。 }
    CheckTrue(Hub.LedgerFor('A').LastKind = nkApprovalPending,
      'A last kind independent');
    CheckTrue(Hub.LedgerFor('B').LastKind = nkTurnDone, 'B last kind');
    CheckEqual(Int64(2), Hub.LedgerFor('A').SentCount, 'A sent 2');
    CheckEqual(Int64(1), Hub.LedgerFor('B').SentCount, 'B sent 1');
    CheckEqual(Int64(1), Hub.LedgerFor('A').SuppressedCount, 'A one suppression');
    CheckEqual(Int64(1), Hub.LedgerFor('B').SuppressedCount, 'B one suppression');
  finally
    Hub.Free;
  end;
end;

{ 拒绝后停发（N5 端到端）：permissionDenied → state=denied →
  后续决策 nsDenied，渠道零新增调用。 }
procedure TestNotifyDeniedStopsFutureSends;
var
  Hub: TServerNotifyHub;
  LCh: TProbeChannel;
  Dec: TNotifyDecision;
  Ch: IServerNotifyChannel;
  P: TNotifyParams;
  Snap: TNotifyHubSnapshot;
begin
  Hub := TServerNotifyHub.Create;
  LCh := TProbeChannel.Create;
  LCh.Result := NotifyClassify(nckApns, 403, '');
  try
    Hub.Configure(LCh, Params(60000));
    Hub.NoteFailure(Req(nkTurnDone, 'A', 'a1', 1000),
      NotifyClassify(nckApns, 403, ''), 1000);
    Snap := Hub.Snapshot;
    CheckTrue(Snap.State = nstDenied, 'permission denied stops sending');

    { 后续请求在决策层即被拒（不进渠道）。 }
    CheckFalse(Hub.BeginSend(Req(nkTurnDone, 'A', 'a2', 90000), Dec, Ch, P),
      'denied state refuses to send');
    CheckTrue(Dec.Skip = nsDenied, 'skip reason is denied');
    CheckEqual(Int64(1), Hub.Snapshot.Stats.FailedTotal,
      'no new delivery attempt after denial');
  finally
    Hub.Free;
  end;
end;

{ ── 每会话台账表（有界 + LRU） ─────────────────────────────── }

procedure TestNotifyLedgerTable;
var
  Tab: TNotifyLedgerTable;
  I, Idx: Integer;
  Name: string;
begin
  Tab := Default(TNotifyLedgerTable);
  CheckEqual(0, Tab.Count, 'fresh table empty');
  CheckEqual(-1, NotifyTableFind(Tab, 's1'), 'absent is -1');

  Idx := NotifyTableEnsure(Tab, 's1', 100);
  CheckEqual(0, Idx, 'first slot');
  CheckEqual(1, Tab.Count, 'count grows');
  CheckEqual(0, NotifyTableEnsure(Tab, 's1', 200), 'same session reuses slot');
  CheckEqual(1, Tab.Count, 'no duplicate entry');
  CheckEqual(Int64(200), Tab.Entries[0].LastTouchMs, 'touch refreshed');

  { 会话隔离：一个会话的发送不得重置另一会话的去重窗口。 }
  NotifyNoteSent(Tab.Entries[0].Ledger, Req(nkTurnDone, 's1', 't1', 200));
  Idx := NotifyTableEnsure(Tab, 's2', 210);
  CheckEqual(1, Idx, 'second session separate slot');
  CheckEqual('s2', Tab.Entries[Idx].Ledger.Session, 'new entry owns its session');
  CheckEqual(Int64(0), Tab.Entries[Idx].Ledger.SentCount, 'other session clean');
  CheckEqual(Int64(0), Tab.Entries[Idx].Ledger.SuppressedCount,
    'other session no suppression');
  CheckEqual(1, Tab.Entries[0].Ledger.SentCount, 'first session untouched');

  { 容量：填满 kNotifyLedgerCap 后仍不增长，且开始淘汰。 }
  Tab := Default(TNotifyLedgerTable);
  for I := 0 to kNotifyLedgerCap - 1 do
  begin
    Name := 'cap-' + IntToStr(I);
    NotifyTableEnsure(Tab, Name, 1000 + I);
  end;
  CheckEqual(kNotifyLedgerCap, Tab.Count, 'table at cap');
  CheckEqual(Int64(0), Tab.Evictions, 'no eviction before cap');

  { LRU：淘汰最久未触达者（cap-0 是戳最早），不是最新。 }
  Idx := NotifyTableEnsure(Tab, 'cap-overflow', 9999);
  CheckEqual(kNotifyLedgerCap, Tab.Count, 'count stays capped');
  CheckEqual(Int64(1), Tab.Evictions, 'eviction counted');
  CheckEqual('cap-overflow', Tab.Entries[Idx].Ledger.Session, 'newcomer in slot');
  CheckEqual(-1, NotifyTableFind(Tab, 'cap-0'), 'oldest evicted');
  CheckTrue(NotifyTableFind(Tab, 'cap-1') >= 0, 'second oldest survives');

  { 触达后不再是 LRU 受害者。 }
  Tab := Default(TNotifyLedgerTable);
  for I := 0 to kNotifyLedgerCap - 1 do
    NotifyTableEnsure(Tab, 'x-' + IntToStr(I), 1000 + I);
  NotifyTableEnsure(Tab, 'x-0', 5000);   { 触达 x-0 }
  NotifyTableEnsure(Tab, 'x-new', 5001);
  CheckTrue(NotifyTableFind(Tab, 'x-0') >= 0, 'touched entry survives');
  CheckEqual(-1, NotifyTableFind(Tab, 'x-1'), 'next oldest evicted instead');
end;

{ ── 观测聚合：全局计数 + 快照（回答「为什么没收到通知」） ──────── }

procedure TestNotifyTableAggregates;
var
  Tab: TNotifyLedgerTable;
  St: TNotifyStats;
begin
  Tab := Default(TNotifyLedgerTable);
  St := NotifyStatsOf(Tab);
  CheckEqual(0, St.Sessions, 'empty stats no sessions');
  CheckEqual(Int64(0), St.SentTotal, 'empty stats no sent');
  CheckEqual(Int64(0), St.SuppressedTotal, 'empty stats no suppression');

  NotifyTableRecordSent(Tab, 's1', 100, Req(nkTurnDone, 's1', 't1', 100));
  St := NotifyStatsOf(Tab);
  CheckEqual(1, St.Sessions, 'one session tracked');
  CheckEqual(Int64(1), St.SentTotal, 'sent counted globally');
  CheckEqual(Int64(1), Tab.Entries[0].Ledger.SentCount, 'session ledger too');
  CheckEqual(Int64(0), St.SuppressedTotal, 'no suppression yet');

  NotifyTableRecordSkip(Tab, 's1', 200, Req(nkTurnDone, 's1', 't2', 200),
    nsCoalesced);
  St := NotifyStatsOf(Tab);
  CheckEqual(Int64(1), St.SuppressedTotal, 'suppression counted globally');
  CheckEqual(Int64(1), St.Skips[nsCoalesced], 'coalesced bucket');
  CheckEqual(Int64(0), St.Skips[nsDisabled], 'other buckets untouched');
  CheckEqual(Int64(1), Tab.Entries[0].Ledger.SuppressedCount,
    'session suppression too');

  NotifyTableRecordSkip(Tab, 's1', 300, Req(nkTurnDone, 's1', 't3', 300),
    nsDisabled);
  St := NotifyStatsOf(Tab);
  CheckEqual(Int64(2), St.SuppressedTotal, 'sum of reasons');
  CheckEqual(Int64(1), St.Skips[nsDisabled], 'disabled bucket');
  CheckEqual(Int64(1), St.Skips[nsCoalesced], 'coalesced bucket kept');

  { nsSend 是 no-op：防把「应发」记成「已跳过」。 }
  NotifyTableRecordSkip(Tab, 's1', 400, Req(nkTurnDone, 's1', 't4', 400),
    nsSend);
  St := NotifyStatsOf(Tab);
  CheckEqual(Int64(2), St.SuppressedTotal, 'nsSend no-op on stats');
  CheckEqual(Int64(0), St.Skips[nsSend], 'send bucket stays zero');

  { 多会话不串账：会话数增长，聚合是全局。 }
  NotifyTableRecordSent(Tab, 's2', 500, Req(nkTurnFailed, 's2', 'u1', 500));
  St := NotifyStatsOf(Tab);
  CheckEqual(2, St.Sessions, 'two sessions');
  CheckEqual(Int64(2), St.SentTotal, 'global sent grows');
  { 每会话台账互不影响：s1 仍 1 条已发，s2 自己 1 条（全局才是 2）。 }
  CheckEqual(Int64(1), Tab.Entries[0].Ledger.SentCount,
    'first session ledger unchanged');
end;

procedure TestNotifyStateNames;
begin
  CheckEqual('unknown', NotifyStateName(nstUnknown), 'unknown state name');
  CheckEqual('registered', NotifyStateName(nstRegistered), 'registered name');
  CheckEqual('token-invalid', NotifyStateName(nstTokenInvalid), 'token name');
  CheckEqual('denied', NotifyStateName(nstDenied), 'denied name');
end;

{ ── 失败归属：投递失败 ≠ 跳过（观测面不得说谎） ────────────────
  旧实现在「非 delivered」时一律记 `nsUnregistered` 跳过：500/429/403/令牌
  失效在观测面全变成「未注册」，且**渠道抛异常完全无计数**。
  本门钉住：失败按 TNotifyFailure 原样归属，不进 suppressed 桶。 }

procedure TestNotifyFailureAccounting;
var
  Tab: TNotifyLedgerTable;
  St: TNotifyStats;
begin
  Tab := Default(TNotifyLedgerTable);
  NotifyTableRecordFailure(Tab, 's1', 100, Req(nkTurnDone, 's1', 't1', 100),
    FailRes(nfRetryable, 0), 1000);
  St := NotifyStatsOf(Tab);
  CheckEqual(Int64(1), St.FailedTotal, 'failed counted');
  CheckEqual(Int64(1), St.Failures[nfRetryable], 'retryable bucket');
  CheckEqual(Int64(0), St.SuppressedTotal, 'failure is not suppression');
  CheckEqual(Int64(0), St.SentTotal, 'failure is not sent');
  CheckEqual(Int64(0), St.Skips[nsUnregistered], 'must not be filed as unregistered');

  NotifyTableRecordFailure(Tab, 's1', 200, Req(nkTurnFailed, 's1', 't2', 200),
    FailRes(nfThrottled, 0), 1000);
  NotifyTableRecordFailure(Tab, 's1', 300, Req(nkTurnFailed, 's1', 't3', 300),
    FailRes(nfTokenInvalid, 0), 1000);
  NotifyTableRecordFailure(Tab, 's1', 400, Req(nkTurnFailed, 's1', 't4', 400),
    FailRes(nfChannelError, 0), 1000);
  St := NotifyStatsOf(Tab);
  CheckEqual(Int64(4), St.FailedTotal, 'all failures counted');
  CheckEqual(Int64(1), St.Failures[nfThrottled], 'throttled bucket');
  CheckEqual(Int64(1), St.Failures[nfTokenInvalid], 'token bucket');
  CheckEqual(Int64(1), St.Failures[nfChannelError], 'channel-error bucket');
  CheckEqual(Int64(0), St.Failures[nfDelivered], 'delivered bucket untouched');

  { delivered 不计失败；nfNone 是哨兵不入账。 }
  NotifyTableRecordFailure(Tab, 's1', 500, Req(nkTurnDone, 's1', 't5', 500),
    FailRes(nfNone, 0), 1000);
  CheckEqual(Int64(4), NotifyStatsOf(Tab).FailedTotal, 'nfNone is a no-op');
end;

{ ── 有界重试（N5 文档化语义的落地：可重试类走退避、封顶、有界队列） ──
  上一刀只把失败记账，却**从不重试**：503/429 计数后永久丢弃，而
  `NotifyRetryDelayMs` 无任何产品调用方（死面）。本门钉住真实重试计划。 }

procedure TestNotifyRetrySchedule;
var
  Tab: TNotifyLedgerTable;
  Req1: TNotifyRequest;
  Got: TNotifyRequest;
  Attempts: Integer;
  St: TNotifyStats;
begin
  Tab := Default(TNotifyLedgerTable);
  Req1 := Req(nkTurnDone, 's1', 't1', 1000);

  { 可重试失败：入 pending，NextAt = now + backoff(attempts=1 = 2s)。 }
  NotifyTableRecordFailure(Tab, 's1', 1000, Req1, FailRes(nfRetryable, 0), 1000);
  St := NotifyStatsOf(Tab);
  CheckEqual(Int64(1), St.PendingCount, 'retryable failure scheduled');
  CheckEqual(Int64(1), St.FailedTotal, 'failure still counted');
  CheckTrue(NotifyPendingTake(Tab, 1999, Got, Attempts) = False,
    'not due before backoff (first retry waits base)');
  CheckTrue(NotifyPendingTake(Tab, 2000, Got, Attempts), 'due at backoff');
  CheckEqual('t1', Got.TurnId, 'pending carries the original request');
  CheckEqual(1, Attempts, 'attempts carried');
  CheckEqual(Int64(0), NotifyStatsOf(Tab).PendingCount, 'take removes entry');

  { 429 的 Retry-After 是下限（不得早于渠道明示）。 }
  NotifyTableRecordFailure(Tab, 's1', 5000, Req1, FailRes(nfThrottled, 30000), 5000);
  CheckFalse(NotifyPendingTake(Tab, 34000, Got, Attempts), 'retry-after floor');
  CheckTrue(NotifyPendingTake(Tab, 35000, Got, Attempts), 'due after floor');

  { 不可重试：令牌失效/权限拒绝/永久失败 → 不入 pending（不向死 token 重试）。 }
  NotifyTableRecordFailure(Tab, 's1', 6000, Req1, FailRes(nfTokenInvalid, 0), 6000);
  NotifyTableRecordFailure(Tab, 's1', 6000, Req1, FailRes(nfPermissionDenied, 0), 6000);
  NotifyTableRecordFailure(Tab, 's1', 6000, Req1, FailRes(nfPermanent, 0), 6000);
  CheckEqual(Int64(0), NotifyStatsOf(Tab).PendingCount, 'unretryable not queued');

  { 渠道异常可重试（实现缺陷值得重试一次）。 }
  NotifyTableRecordFailure(Tab, 's1', 7000, Req1, FailRes(nfChannelError, 0), 7000);
  CheckEqual(Int64(1), NotifyStatsOf(Tab).PendingCount, 'channel error retried');
end;

procedure TestNotifyRetryBounds;
var
  Tab: TNotifyLedgerTable;
  Req1, Got: TNotifyRequest;
  I, Attempts: Integer;
  St: TNotifyStats;
begin
  Tab := Default(TNotifyLedgerTable);
  Req1 := Req(nkTurnDone, 's1', 't1', 1000);

  { 尝试上限：同请求幂等复用同一条目（Attempts 递增），第 6 次失败耗尽、
    条目移除并显式计数——不是静默丢弃，也不是无界重投。 }
  for I := 1 to kNotifyRetryMaxAttempts do
    NotifyTableRecordFailure(Tab, 's1', 1000 * I, Req1,
      FailRes(nfRetryable, 0), 1000);
  St := NotifyStatsOf(Tab);
  CheckEqual(1, St.PendingCount, 'idempotent single entry per request');
  CheckEqual(Int64(0), St.RetryExhausted, 'not exhausted yet');
  NotifyTableRecordFailure(Tab, 's1', 9999, Req1, FailRes(nfRetryable, 0), 1000);
  St := NotifyStatsOf(Tab);
  CheckEqual(0, St.PendingCount, 'entry removed at exhaustion');
  CheckEqual(Int64(1), St.RetryExhausted, 'exhaustion counted');

  { 队列容量：填满后拒绝入队并计数（有界，不无界增长）。 }
  Tab := Default(TNotifyLedgerTable);
  for I := 1 to kNotifyPendingCap do
    NotifyTableRecordFailure(Tab, 's1', I, Req(nkTurnDone, 's1', 'c' + IntToStr(I), I),
      FailRes(nfRetryable, 0), 1000);
  St := NotifyStatsOf(Tab);
  CheckEqual(Int64(kNotifyPendingCap), St.PendingCount, 'queue at cap');
  CheckEqual(Int64(0), St.PendingDropped, 'no drop before cap');
  NotifyTableRecordFailure(Tab, 's1', 999, Req(nkTurnDone, 's1', 'over', 999),
    FailRes(nfRetryable, 0), 1000);
  St := NotifyStatsOf(Tab);
  CheckEqual(Int64(kNotifyPendingCap), St.PendingCount, 'cap holds');
  CheckEqual(Int64(1), St.PendingDropped, 'overflow counted, not silent');
  CheckFalse(NotifyPendingTake(Tab, 999999, Got, Attempts) and (Got.TurnId = 'over'),
    'dropped request never surfaces');
end;

{ ── 载荷构建：渠道必须拿得到可显示文案（窄口原先只有 id，不可用） ──
  同时让 `NotifyTextLine` 从死面转为产品可见（单行归一 + 上限截断）。 }

procedure TestNotifyBuildPayload;
var
  P: TNotifyPayload;
begin
  P := NotifyBuildPayload(nkTurnDone, 's1', 'Fixed the failing tests.');
  CheckEqual('code888: turn finished', P.Title, 'done title single-source');
  CheckEqual('Fixed the failing tests.', P.Body, 'short body unchanged');

  P := NotifyBuildPayload(nkTurnFailed, 's1', 'provider returned 500');
  CheckEqual('code888: turn failed', P.Title, 'failed title');
  CheckEqual('provider returned 500', P.Body, 'failure body');

  P := NotifyBuildPayload(nkApprovalPending, 's1', 'Exec rm -rf /tmp/x');
  CheckEqual('code888: approval needed', P.Title, 'approval title');
  CheckEqual('Exec rm -rf /tmp/x', P.Body, 'approval body');

  { 多行/控制字符归一为单行（复用 NotifyTextLine 单源）。 }
  P := NotifyBuildPayload(nkTurnDone, 's1', 'line1' + #10 + 'line2' + #9 + 'x' + #7);
  CheckEqual('line1 line2 x', P.Body, 'body normalized to one line');

  { 超长截断（上限单源 kNotifyBodyMax，末尾省略号）。 }
  P := NotifyBuildPayload(nkTurnDone, 's1',
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
    + 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
    + 'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc'
    + 'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd'
    + 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee');
  CheckTrue(System.Length(P.Body) <= kNotifyBodyMax + 3, 'body bounded');
  CheckTrue(Pos('...', P.Body) > 0, 'truncation marked');

  { 空文本：不得发空通知——回退到会话标识（渠道永远有可显示内容）。 }
  P := NotifyBuildPayload(nkTurnDone, 'sess-42', '');
  CheckTrue(P.Body <> '', 'empty text gets fallback body');
  CheckTrue(Pos('sess-42', P.Body) > 0, 'fallback names the session');
  P := NotifyBuildPayload(nkTurnDone, 'sess-42', '   ' + #10 + '  ');
  CheckTrue(P.Body <> '', 'whitespace-only text gets fallback');

  { 标题永远非空且带上限（渠道不能收到空标题）。 }
  CheckTrue(P.Title <> '', 'title never empty');
  CheckTrue(System.Length(NotifyBuildPayload(nkTurnFailed, 's', 'x').Title)
    <= kNotifyTitleMax, 'title bounded');
end;

{ ── N4 合并窗口必须**按类别独立**（交替类别不得互相冲掉窗口） ──────
  旧台账只有单条「最后类别」记录：A→B→A 时第二次 A 与首次 A 之间的同类
  窗口已被 B 覆盖，于是重复打扰用户。多设备/多会话常见「完成→待批准→完成」
  交替，本门钉住按类别窗口。 }

procedure TestNotifyCoalescePerKind;
var
  L: TNotifyLedger;
  D: TNotifyDecision;
  P: TNotifyParams;
begin
  L := Default(TNotifyLedger);
  P := Params(60000);

  { 完成@1000 发送。 }
  D := NotifyDecide(L, Req(nkTurnDone, 's1', 't1', 1000), P, nstRegistered);
  CheckTrue(D.Skip = nsSend, 'done 1 sends');
  NotifyNoteSent(L, Req(nkTurnDone, 's1', 't1', 1000));

  { 待批准@2000 发送（不同类别不合并）。 }
  D := NotifyDecide(L, Req(nkApprovalPending, 's1', 'h1', 2000), P, nstRegistered);
  CheckTrue(D.Skip = nsSend, 'approval sends');
  NotifyNoteSent(L, Req(nkApprovalPending, 's1', 'h1', 2000));

  { 完成@3000：距上次**同类**（1000）仅 2s，必须合并。旧实现此处会发。 }
  D := NotifyDecide(L, Req(nkTurnDone, 's1', 't2', 3000), P, nstRegistered);
  CheckTrue(D.Skip = nsCoalesced,
    'done within window of previous done (not clobbered by approval)');

  { 待批准@4000：距上次同类（2000）2s，同样必须合并。 }
  D := NotifyDecide(L, Req(nkApprovalPending, 's1', 'h2', 4000), P, nstRegistered);
  CheckTrue(D.Skip = nsCoalesced, 'approval coalesced by its own window');

  { 各自越过窗口后放行。 }
  D := NotifyDecide(L, Req(nkTurnDone, 's1', 't3', 1000 + 60000), P, nstRegistered);
  CheckTrue(D.Skip = nsSend, 'done past its window sends');
  D := NotifyDecide(L, Req(nkApprovalPending, 's1', 'h3', 2000 + 60000), P, nstRegistered);
  CheckTrue(D.Skip = nsSend, 'approval past its window sends');

  { 去重（N3）优先于窗口：同回合同类即便过了窗口仍是 duplicate——
    「重放不重复打扰」不依赖时间。 }
  D := NotifyDecide(L, Req(nkTurnDone, 's1', 't1', 1000 + 90000), P, nstRegistered);
  CheckTrue(D.Skip = nsDuplicate,
    'same turn+kind far later is duplicate (N3 beats window)');
end;

{ N1：决策是纯函数——同一入参两次调用结果相同，且不改台账。 }
procedure TestNotifyDecideIsPure;
var
  L, L0: TNotifyLedger;
  D1, D2: TNotifyDecision;
  R: TNotifyRequest;
begin
  L := Default(TNotifyLedger);
  NotifyNoteSent(L, Req(nkTurnDone, 's1', 't1', 1000));
  L0 := L;
  R := Req(nkTurnFailed, 's1', 't2', 2000);
  D1 := NotifyDecide(L, R, Params(60000), nstRegistered);
  D2 := NotifyDecide(L, R, Params(60000), nstRegistered);
  CheckTrue(D1.Skip = D2.Skip, 'deterministic');
  CheckEqual(L0.SentCount, L.SentCount, 'ledger untouched by decide');
  CheckEqual(L0.LastTurnId, L.LastTurnId, 'last turn untouched');
end;

begin
  T := TTestSuite.Create('server/notify (MC5)');

  T.Test('N1 notify ledger table bounded LRU', @TestNotifyLedgerTable);
  T.Test('N5 notify aggregate counters', @TestNotifyTableAggregates);
  T.Test('N5 notify failure accounting', @TestNotifyFailureAccounting);
  T.Test('N5 notify retry schedule', @TestNotifyRetrySchedule);
  T.Test('N5 notify retry bounds', @TestNotifyRetryBounds);
  T.Test('N5 notify state names', @TestNotifyStateNames);
  T.Test('N1 notify decide is pure (never load-bearing)', @TestNotifyDecideIsPure);
  T.Test('N2/N3 notify decide basic dedup', @TestNotifyDecideBasic);
  T.Test('N4 notify coalesce window', @TestNotifyCoalesce);
  T.Test('N4 notify coalesce per kind', @TestNotifyCoalescePerKind);
  T.Test('hub parity with pure functions', @TestNotifyHubMatchesPureFunctions);
  T.Test('notify matrix multi-session', @TestNotifyMatrixMultiSession);
  T.Test('notify denied stops future sends', @TestNotifyDeniedStopsFutureSends);
  T.Test('N5 notify state gates', @TestNotifyStateGates);
  T.Test('N5 notify skipped accounting', @TestNotifySkippedAccounting);
  T.Test('N5 apns classify', @TestNotifyClassifyApns);
  T.Test('N5 fcm and webpush classify', @TestNotifyClassifyFcmWebPush);
  T.Test('N5 state transition', @TestNotifyStateTransition);
  T.Test('N5 backoff cap and retry-after floor', @TestNotifyBackoff);
  T.Test('names single-source', @TestNotifyNames);
  T.Test('payload build single-source', @TestNotifyBuildPayload);
  T.Test('text line normalization', @TestNotifyTextLine);
  T.Test('null channel never fakes success', @TestNullChannelNeverFakesSuccess);

  if not T.Run then
    Halt(1);
end.