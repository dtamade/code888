unit code888.server.approval;

{**
 * server/approval — 双端审批仲裁纯面（codeServer888 §9b-S2，server 单模块）。
 *
 * 先到为准，后到拿明确码：同一 (sessionId,key,generation) 的首个 decide 记录
 * 裁决，后到一律 `-32602` + `data.code=approval-superseded`（`retryable:false`，
 * 附首决 `approved`），与 shed（`-32002` + `retryable:true`）正交。
 *
 * MC1.4 K3：代际分区——generation=turn 代际（owner.TurnGeneration 高水位），
 * 跨 turn 同 tool+input 审批落不同槽：旧 turn 迟到 decide 永不赢新 turn 槽、
 * 新 turn 不被旧 claim 自动裁决。stale（decide 代际 ≠ 当前 turn 代际）由
 * agent decide 面先于 Claim 类型化拒绝（`approval-stale`），不录痕迹。
 *
 * key 为运行时 `MakeApprovalKey(tool,input)`（`<tool>:<input_json>`），
 * session 域隔离；owner 仅审计留痕，不上 wire（免引号注入）。
 * 纯决策与锁分离：`ApprovalClaimPure` 零锁零 IO（门测直驱），
 * `TApprovalRegistry` 加锁包装供 agent/daemon 共用。
 *
 * 有界：`kApprovalMaxEntries` 满时新 key 具名 shed（fail-closed，
 * 与 F1 有界等位同哲学）；已决条目不淘汰（首决恒定）。代际分区使条目
 * 随 turn 增长更快（长会话更早触帽），帽值与 shed 语义不变。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.sync.intf;

const
  kApprovalMaxEntries = 4096;
  kApprovalSupersededCode = 'approval-superseded';
  { S3：仲裁 shed 码值单源（码值形无 source 键冻结；构造收敛，wire 逐字节不变）。 }
  kApprovalShedCode = 'approval-shed';
  { MC1.4 K3：stale 码值单源（decide 代际 ≠ 当前 turn 代际；类型化非静默，
    拒绝先于 Claim 不录痕迹；与 superseded 同形构造，无首决可回显故无 approved 键）。 }
  kApprovalStaleCode = 'approval-stale';

type
  TApprovalClaim = record
    SessionId: string;
    Key: string;
    { MC1.4 K3：turn 代际（owner.TurnGeneration；0=未跑 turn/legacy 直驱）。 }
    Generation: Int64;
    Owner: string;
    Approved: Boolean;
  end;
  TApprovalClaimArray = array of TApprovalClaim;

  TApprovalClaimOutcome = (acoFirst, acoSuperseded, acoShed);

{ 首决仲裁（纯函数；调用方保证 ASessionId/AKey 非空，空即 acoShed）。
  同 (session,key,generation) 首个调用 acoFirst 并记录；后到 acoShed 仅当表满。 }
function ApprovalClaimPure(var Claims: TApprovalClaimArray;
  const ASessionId, AKey: string; AGeneration: Int64;
  const AOwner: string; AApproved: Boolean;
  ACap: Integer): TApprovalClaimOutcome;
{ 首决查询（纯函数；命中 True + 首决 approved，未命中 False）。 }
function ApprovalWinnerPure(const Claims: TApprovalClaimArray;
  const ASessionId, AKey: string; AGeneration: Int64;
  out AApproved: Boolean): Boolean;
{ S3：仲裁 shed 数据单源（码值形 `{"code":"approval-shed","retryable":true}`；
  与 turn shed `data.source` 键正交，调用方按码分流）。 }
function ApprovalShedData: string;
{ P2-77：仲裁后到数据单源（与 breakpoint `BreakpointSupersededData`
  同形；agent 后到分支手拼收敛至此，wire 逐字节不变）。 }
function ApprovalSupersededData(AWinnerApproved: Boolean): string;
{ MC1.4 K3：stale 数据单源（decide 代际失配；与 superseded/shed 同形构造，
  无 approved 键——无首决可回显）。 }
function ApprovalStaleData: string;
{ MC2：会话首决切片（值拷贝，按登记序；快照重建/重连对账用，零锁纯面）。 }
function ApprovalClaimsOf(const Claims: TApprovalClaimArray;
  const ASessionId: string): TApprovalClaimArray;

type
  { 跨连接共享仲裁表（daemon 作用域一例，各连接共用；nil 时各 server 自持）。 }
  TApprovalRegistry = class
  private
    FMut: INativeMutex;
    FClaims: TApprovalClaimArray;
  public
    constructor Create;
    destructor Destroy; override;
    { 先到为准（首决记 Owner+Approved；后到经 AWinnerApproved 见首决）。
      MC1.4 K3：代际分区——同 (session,key) 异代际各槽独立首决。 }
    function Claim(const ASessionId, AKey: string; AGeneration: Int64;
      const AOwner: string; AApproved: Boolean;
      out AWinnerApproved: Boolean): TApprovalClaimOutcome;
    function Decided(const ASessionId, AKey: string; AGeneration: Int64;
      out AApproved: Boolean): Boolean;
    { MC2：本会话首决切片（state/event-stream 快照审批详情单源）。 }
    function ClaimsForSession(const ASessionId: string): TApprovalClaimArray;
    { L3 codeServer888 §6/T4：会话删随表清（内存薄表；已决他会话不受影响）。
      daemon/测试在会话删除路径调用；保持 O(n) 小表，会话删低频。 }
    procedure ClearSession(const ASessionId: string);
    function EntryCount: Integer;
  end;

implementation

function ApprovalClaimPure(var Claims: TApprovalClaimArray;
  const ASessionId, AKey: string; AGeneration: Int64;
  const AOwner: string; AApproved: Boolean;
  ACap: Integer): TApprovalClaimOutcome;
var
  N: Integer;
  Winner: Boolean;
begin
  if (ASessionId = '') or (AKey = '') then
    Exit(acoShed);
  if ACap <= 0 then
    ACap := kApprovalMaxEntries;
  if ApprovalWinnerPure(Claims, ASessionId, AKey, AGeneration, Winner) then
    Exit(acoSuperseded);
  if Length(Claims) >= ACap then
    Exit(acoShed);
  N := Length(Claims);
  SetLength(Claims, N + 1);
  Claims[N].SessionId := ASessionId;
  Claims[N].Key := AKey;
  Claims[N].Generation := AGeneration;
  Claims[N].Owner := AOwner;
  Claims[N].Approved := AApproved;
  Result := acoFirst;
end;

function ApprovalWinnerPure(const Claims: TApprovalClaimArray;
  const ASessionId, AKey: string; AGeneration: Int64;
  out AApproved: Boolean): Boolean;
var
  I: Integer;
begin
  AApproved := False;
  for I := 0 to High(Claims) do
    if (Claims[I].SessionId = ASessionId) and (Claims[I].Key = AKey) and
      (Claims[I].Generation = AGeneration) then
    begin
      AApproved := Claims[I].Approved;
      Exit(True);
    end;
  Result := False;
end;

{ S3：shed 数据单源（wire 逐字节冻结；两发射点共用，防手写漂移）。 }
function ApprovalShedData: string;
begin
  Result := '{"code":"' + kApprovalShedCode + '","retryable":true}';
end;

{ P2-77：后到数据单源（wire 逐字节冻结；agent 后到分支 + 门测同源消费）。 }
function ApprovalSupersededData(AWinnerApproved: Boolean): string;
begin
  if AWinnerApproved then
    Result := '{"code":"' + kApprovalSupersededCode +
      '","retryable":false,"approved":true}'
  else
    Result := '{"code":"' + kApprovalSupersededCode +
      '","retryable":false,"approved":false}';
end;

{ MC1.4 K3：stale 数据单源（agent decide 失配分支 + 门测同源消费）。 }
function ApprovalStaleData: string;
begin
  Result := '{"code":"' + kApprovalStaleCode + '","retryable":false}';
end;

{ MC2：会话首决切片（值拷贝，按登记序；raw 字段供快照直接序列化）。 }
function ApprovalClaimsOf(const Claims: TApprovalClaimArray;
  const ASessionId: string): TApprovalClaimArray;
var
  I, N: Integer;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(Claims) do
    if Claims[I].SessionId = ASessionId then
    begin
      SetLength(Result, N + 1);
      Result[N] := Claims[I];
      Inc(N);
    end;
end;

constructor TApprovalRegistry.Create;
begin
  inherited Create;
  FMut := Mutex;
  SetLength(FClaims, 0);
end;

destructor TApprovalRegistry.Destroy;
begin
  SetLength(FClaims, 0);
  FMut := nil;
  inherited Destroy;
end;

function TApprovalRegistry.Claim(const ASessionId, AKey: string;
  AGeneration: Int64; const AOwner: string; AApproved: Boolean;
  out AWinnerApproved: Boolean): TApprovalClaimOutcome;
begin
  AWinnerApproved := False;
  FMut.Acquire;
  try
    Result := ApprovalClaimPure(FClaims, ASessionId, AKey, AGeneration, AOwner,
      AApproved, kApprovalMaxEntries);
    if Result = acoSuperseded then
      ApprovalWinnerPure(FClaims, ASessionId, AKey, AGeneration, AWinnerApproved);
  finally
    FMut.Release;
  end;
end;

function TApprovalRegistry.Decided(const ASessionId, AKey: string;
  AGeneration: Int64; out AApproved: Boolean): Boolean;
begin
  FMut.Acquire;
  try
    Result := ApprovalWinnerPure(FClaims, ASessionId, AKey, AGeneration,
      AApproved);
  finally
    FMut.Release;
  end;
end;

function TApprovalRegistry.EntryCount: Integer;
begin
  FMut.Acquire;
  try
    Result := Length(FClaims);
  finally
    FMut.Release;
  end;
end;

function TApprovalRegistry.ClaimsForSession(
  const ASessionId: string): TApprovalClaimArray;
begin
  FMut.Acquire;
  try
    Result := ApprovalClaimsOf(FClaims, ASessionId);
  finally
    FMut.Release;
  end;
end;

{ L3/T4：会话删随表清。wire 零变；首决恒定只在会话存续期内保证。 }
procedure TApprovalRegistry.ClearSession(const ASessionId: string);
var
  I, J: Integer;
begin
  if ASessionId = '' then
    Exit;
  FMut.Acquire;
  try
    J := 0;
    for I := 0 to High(FClaims) do
      if FClaims[I].SessionId <> ASessionId then
      begin
        if J <> I then
          FClaims[J] := FClaims[I];
        Inc(J);
      end;
    SetLength(FClaims, J);
  finally
    FMut.Release;
  end;
end;

end.
