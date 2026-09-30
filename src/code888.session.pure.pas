unit code888.session.pure;

{**
 * session.pure — 会话纯规则（Budget/ack/路径/摘要/许可表）。
 * 单职责：无 IO、无锁、无时钟、无状态；执行语义由 session.core 承载。
 * 目标拆分：原 code888.session.core 内纯函数下沉至此（L1 叶）；
 * session.core 仅薄转发（inline），调用方经门面零改动。
 * 纯依赖：nextpas.core.* + code888.protocol.types；永不 uses session.core。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text.utf8,
  code888.protocol.types;

type
  TSessionLife = (
    slIdle,
    slActive,
    slSuspended,
    slCompacting,
    slTerminated
  );

  { K6 耐久确认模式（pure 判定源；执行仍经既有 FlushPersist 落盘路径） }
  TAckMode = (amFireAndForget, amAwaitAck);

  ESessionError = class(ECore);
  EBudgetExhausted = class(ESessionError)
  private
    FRemainingTokens: Int64;
    FRemainingTools: Int64;
  public
    constructor CreateEx(const AMsg: string; ATokens, ATools: Int64);
    property RemainingTokens: Int64 read FRemainingTokens;
    property RemainingTools: Int64 read FRemainingTools;
  end;

  TSessionBudget = record
    TokensLimit: Int64;
    ToolsLimit: Int64;
    TokensUsed: Int64;
    ToolsUsed: Int64;
    TokensReserved: Int64;
    ToolsReserved: Int64;
  end;

const
  { SESSION-TREE 摘要落盘字节上限：左栏摘要按 72 字符口径截断，最坏
    4 字节/字符 → 288 字节足够承载且永不切半个 rune（UTF-8 安全截断）。
    meta 侧只管「够读」，显示宽度截断仍归左树视图。 }
  kMetaLastUserBytes = 288;

function SessionLifeToStr(L: TSessionLife): string;
function IsValidSessionId(const AId: string): Boolean;
function EmptySessionBudget: TSessionBudget;
{ SESSION-TREE 摘要行只读面派生（纯函数，门测可直驱）：从消息轨取
  末条 user 首个 pkText 文本（UTF-8 安全截断至 kMetaLastUserBytes）与
  user 轮数。写侧唯一调用点 = session.core SnapshotMetaLocked（锁内、
  随 meta 落盘），读侧（ListRecent/左树）零 IO 取用。对照 grok-build
  `SessionPickerEntry.lastTurnSummary`（写侧派生、随列表载荷下发），
  拒其 `CardDetail.turn_count` 的「展开时读 transcript」路径。 }
procedure SessionSummaryFromMessages(const AMessages: array of TMessage;
  out ALastUserText: string; out ARounds: Integer);
{ Budget 纯规则（B102 起公开以便门测直驱，实现零改动；TSession 方法仅委托） }
function BudgetTokensRemainingOf(const B: TSessionBudget): Int64;
function BudgetToolsRemainingOf(const B: TSessionBudget): Int64;
procedure CheckBudgetFit(const B: TSessionBudget; ATokens, ATools: Int64);
{ K6 耐久纯规则（无 IO/无锁/无时钟；TSession.FlushAndAck 仅委托） }
function AckNeedsSync(AMode: TAckMode): Boolean;
function BarrierNeedsSync(APendingLines: Integer; AMetaDirty, AForceSync: Boolean): Boolean;
function AckQuery(AMode: TAckMode; APendingLines: Integer; AMetaDirty, AForceSync: Boolean): Boolean;
{ 目录 OwnerOnly 纯检查（mode 位 → bool；执行侧权限仍经既有 MkdirAll/落盘） }
function IsOwnerOnlyMode(AModeBits: LongWord): Boolean;
{ Fork 许可表（23 稳定 EK_* 许可；未知 kind 不默许；复制路径本刀不动） }
function IsForkAdmittedKind(const AKind: string): Boolean;

implementation

constructor EBudgetExhausted.CreateEx(const AMsg: string; ATokens, ATools: Int64);
begin
  inherited Create(AMsg);
  FRemainingTokens := ATokens;
  FRemainingTools := ATools;
end;

function EmptySessionBudget: TSessionBudget;
begin
  Result.TokensLimit := 0;
  Result.ToolsLimit := 0;
  Result.TokensUsed := 0;
  Result.ToolsUsed := 0;
  Result.TokensReserved := 0;
  Result.ToolsReserved := 0;
end;

function SessionLifeToStr(L: TSessionLife): string;
begin
  case L of
    slIdle: Result := 'Idle';
    slActive: Result := 'Active';
    slSuspended: Result := 'Suspended';
    slCompacting: Result := 'Compacting';
    slTerminated: Result := 'Terminated';
  end;
end;

function IsValidSessionId(const AId: string): Boolean;
var
  I: Integer;
  C: Char;
begin
  if AId = '' then
    Exit(False);
  if (AId = '.') or (AId = '..') then
    Exit(False);
  if Pos('..', AId) > 0 then
    Exit(False);
  for I := 1 to Length(AId) do
  begin
    C := AId[I];
    if C in ['/', '\', #0..#31] then
      Exit(False);
  end;
  Result := True;
end;

{ SESSION-TREE 摘要行只读面派生（纯函数）：倒扫消息轨，末条 user 取首个
  pkText 文本（UTF-8 安全截断），并累计 user 轮数。空轨/无 user → ('' , 0)。
  无 IO、无锁、无状态；唯一写侧调用点 = session.core SnapshotMetaLocked。 }
procedure SessionSummaryFromMessages(const AMessages: array of TMessage;
  out ALastUserText: string; out ARounds: Integer);
var
  I, P: Integer;
begin
  { 轮数：正扫全轨计 user 消息数（末条文本的有无不影响计数） }
  ARounds := 0;
  for I := 0 to System.High(AMessages) do
    if AMessages[I].Role = mrUser then
      Inc(ARounds);
  { 末条 user 文本：倒扫首个带 pkText 的 user（纯工具轮无文本则继续往前，
    取到的是「最后一条有文本的用户发言」——摘要行要能读，编造不如上溯） }
  ALastUserText := '';
  for I := System.High(AMessages) downto 0 do
  begin
    if AMessages[I].Role <> mrUser then
      Continue;
    for P := 0 to System.High(AMessages[I].Parts) do
      if AMessages[I].Parts[P].Kind = pkText then
      begin
        ALastUserText := UTF8SafeTruncate(AMessages[I].Parts[P].Text,
          kMetaLastUserBytes);
        Exit;
      end;
  end;
end;

{ Budget 纯规则：无 TSession 状态，TSession 方法仅委托，保持 Budget 职责内聚 }
function BudgetTokensRemainingOf(const B: TSessionBudget): Int64; inline;
begin
  if B.TokensLimit <= 0 then
    Exit(High(Int64) div 4);
  Result := B.TokensLimit - B.TokensUsed - B.TokensReserved;
  if Result < 0 then
    Result := 0;
end;

function BudgetToolsRemainingOf(const B: TSessionBudget): Int64; inline;
begin
  if B.ToolsLimit <= 0 then
    Exit(High(Int64) div 4);
  Result := B.ToolsLimit - B.ToolsUsed - B.ToolsReserved;
  if Result < 0 then
    Result := 0;
end;

procedure CheckBudgetFit(const B: TSessionBudget; ATokens, ATools: Int64);
var
  RT, RL: Int64;
begin
  RT := BudgetTokensRemainingOf(B);
  RL := BudgetToolsRemainingOf(B);
  if (B.TokensLimit > 0) and (ATokens > RT) then
    raise EBudgetExhausted.CreateEx('BudgetExhausted: tokens', RT, RL);
  if (B.ToolsLimit > 0) and (ATools > RL) then
    raise EBudgetExhausted.CreateEx('BudgetExhausted: tools', RT, RL);
end;

{ K6 耐久纯规则：无状态、无 IO；执行路径（FlushPendingOutside/FlushPersist）
  语义不动，本节仅作查询与门测断言源 }
function AckNeedsSync(AMode: TAckMode): Boolean; inline;
begin
  Result := AMode = amAwaitAck;
end;

function BarrierNeedsSync(APendingLines: Integer; AMetaDirty,
  AForceSync: Boolean): Boolean; inline;
begin
  if AForceSync then
    Exit(True);
  if AMetaDirty then
    Exit(True);
  Result := APendingLines > 0;
end;

function AckQuery(AMode: TAckMode; APendingLines: Integer; AMetaDirty,
  AForceSync: Boolean): Boolean; inline;
begin
  Result := AckNeedsSync(AMode) and
    BarrierNeedsSync(APendingLines, AMetaDirty, AForceSync);
end;

function IsOwnerOnlyMode(AModeBits: LongWord): Boolean; inline;
begin
  { Unix 低 6 位 = group/other（八进制 077 = 十六进制 $03F） }
  Result := (AModeBits and $03F) = 0;
end;

function IsForkAdmittedKind(const AKind: string): Boolean;
begin
  if (AKind = EK_MESSAGE_APPENDED) or
     (AKind = EK_TOOL_CALL_UPDATED) or
     (AKind = EK_TOOL_RESULT_APPENDED) or
     (AKind = EK_META_COMPACTED) or
     (AKind = EK_BUDGET_UPDATED) or
     (AKind = EK_BUDGET_WARNING) or
     (AKind = EK_TURN_FINISHED) or
     (AKind = EK_SESSION_STATE) or
     (AKind = EK_SESSION_MOVED) or
     (AKind = EK_PLAN_APPROVED) or
     (AKind = EK_PLAN_DENIED) or
     (AKind = EK_WORKSPACE_CHANGED) or
     (AKind = EK_WORKSPACE_OP_FAILED) or
     (AKind = EK_USER_MESSAGE_QUEUED) or
     (AKind = EK_USER_MESSAGE_PROMOTED) or
     (AKind = EK_USER_MESSAGE_STEERED) or
     (AKind = EK_USER_MESSAGE_INTERJECTED) or
     (AKind = EK_JOB_STARTED) or
     (AKind = EK_JOB_FINISHED) or
     (AKind = EK_CHECKPOINT_CREATED) or
     (AKind = EK_CHECKPOINT_ROLLED_BACK) or
     (AKind = EK_MEMORY_RECALLED) then
    Exit(True);
  Result := False;
end;

end.
