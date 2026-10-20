unit code888.session.pure;

{**
 * session.pure — 会话纯规则（Budget/ack/路径/摘要/许可表/事件折叠）。
 * 单职责：无 IO、无锁、无时钟、无状态；执行语义由 session.core 承载。
 * 目标拆分：原 code888.session.core 内纯函数下沉至此（L1 叶）；
 * session.core 仅薄转发（inline），调用方经门面零改动。
 * 纯依赖：nextpas.core.* + code888.protocol.types/codec + code888.session.phase
 * （相位映射单源；IsForkAdmittedKind 为其谓词，见下）；
 * 永不 uses session.core。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text.scan,
  nextpas.core.text.view,
  nextpas.core.text.utf8,
  code888.protocol.types,
  code888.protocol.codec,
  code888.session.phase;

type
  TSessionLife = (
    slIdle,
    slActive,
    slSuspended,
    slCompacting,
    slTerminated
  );

  { T-11 单遍折叠输出轨（具名动态数组类型：var 形参不可用 open array） }
  TMessageList = array of TMessage;

  { T-11 折叠累加器：跨批次延续（续折 = 同一累加器 + 新事件再跑同一 reducer 环；
    全量折叠 = Default(TFoldState) 起步）。Terminated 一经置真恒真，LastBindOp
    记末次 bind/unbind，二者共同决定 life（终态恒胜）。 }
  TFoldState = record
    Terminated: Boolean;
    LastBindOp: string;
    BoundWorktreeId: string;
    PayloadParses: Integer; { 累计消息 payload 解析次数（= 折叠的 append 数） }
    Markers: Integer;       { 累计 compact/rollback marker 折叠次数 }
  end;

  { T-11 流式折叠输入：装载热路只带 kind 判别 + payload 视图 + 物理行号，
    免 63k 事件的信封串/payload 串物化。视图在调用期内有效。 }
  TFoldEventView = record
    Kind: TEventKindId;
    LineNo: Integer;
    Payload: TStringView;
  end;

  { T-11 折叠错误面（纯；core 侧转 ESessionCorrupt，行号由调用方供给） }
  TSessionFoldError = (sfeNone, sfeBadPayload);

  TSessionFoldOutcome = record
    Error: TSessionFoldError;
    LineNo: Integer;        { 物理行号；0 = 内存路径（无行号旧文面） }
    Err: string;            { payload 解析器原文 }
    Life: TSessionLife;
    BoundWorktreeId: string;
    MessageCount: Integer;  { 折叠后（裁剪前）消息条数 }
    PayloadParses: Integer; { 累计 payload 解析次数（= 已折叠 append 数） }
    Markers: Integer;       { 累计已折叠 marker 数 }
  end;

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
{ Fork 许可谓词（单源委托 phase 相位映射；未知 kind 不默许；复制路径不动） }
function IsForkAdmittedKind(const AKind: string): Boolean;

{ T-11 单遍折叠（G-06 P0）：事件轨一次遍历完成 messages / life / bind 三个
  reducer，取代旧「先装载 → 再读盘重建 → 再全扫 life → 再全扫 bind」。
  纯函数：无 IO / 无锁 / 无时钟 / 无状态；错误不抛异常，经 TSessionFoldOutcome
  回传（core 侧转 ESessionCorrupt，行号语义由 ALineNos 供给，0 = 内存路径旧文面）。
  - 消息 reducer：message_appended（payload 解析 + 入摊位）；meta_compacted
    按 kept 留后缀、checkpoint_rolled_back 按 drop_messages 丢尾部（留前缀）；
    尾部裁剪仍由调用方 TrimMessages 收口（本函数不设窗）。
  - life reducer：消息轨空否定基线 → session_state 含 'Terminated' 恒胜 →
    末次 bind/unbind 决定（bind→active、unbind→suspended）。
  - bind reducer：workspace_changed 的 op/worktree_id 重放；未绑定即空串。
  - ALineNos：与 AEvents 等长的事件物理行号（跳空行后的真实行号）；空 = 内存路径。
  - 摊位：容量 LC 上的滑动窗 [Base, Base+LN)，窗口外槽位恒空。「留后缀」前移
    Base、「留前缀」缩 LN 均为摊还 O(1)（含被丢条数释放），收尾一次压实并按
    LN 精确收敛（MessageCount 恒为实际条数）。两条规则与 FoldKeepLastMsgs/
    FoldKeepFirstMsgs 同解：活轨裁剪（≤ 消息窗）仍走该单源实现，装载折叠走
    等价窗口（同一输入前提下结果逐条相同）。
  - AState 为跨批次累加器：续折 = 同一累加器 + 新事件再跑同一环（T-12 增量打开
    的折叠原语）；全量折叠走 FoldSessionEvents（清空后跑同一环，无第二实现）。 }
function FoldSessionEventsContinue(const AEvents: array of TEvent;
  const ALineNos: array of Integer; var AMessages: TMessageList;
  var AState: TFoldState; out AOutcome: TSessionFoldOutcome): Boolean;
function FoldSessionEvents(const AEvents: array of TEvent;
  const ALineNos: array of Integer; var AMessages: TMessageList;
  var AState: TFoldState; out AOutcome: TSessionFoldOutcome): Boolean;

{ 流式折叠入口（T-11）：与数组路径共用同一 reducer 环；AState 由调用方延续。 }
function FoldSessionEventViews(const AEvents: array of TFoldEventView;
  var AMessages: TMessageList; var AState: TFoldState;
  out AOutcome: TSessionFoldOutcome): Boolean;

{ 消息轨折叠规则单源（compact 留后缀 / rollback 留前缀）：活轨裁剪侧
  TSession.FoldKeepLast/FoldKeepFirst 共用本实现（禁第二套）；装载折叠的
  滑动窗在「Length == 有效条数」同一输入前提下与本节同解。
  整数组替换/截断（SetLength 触发 COW），不原地改元素。 }
procedure FoldKeepLastMsgs(var AMsgs: TMessageList; AKeep: Integer);
procedure FoldKeepFirstMsgs(var AMsgs: TMessageList; AKeep: Integer);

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
  { W2 单源：相位映射（phase.ClassifySessionEventPhase）为唯一真源；
    fork 许可 = 已知相位谓词（sphUnknown 即未登记 kind，不默许）。
    23 种 EK_* 覆盖由 TestPhaseClassifiesAllKinds 与 TestForkAdmitted 联钉。 }
  Result := ClassifySessionEventPhase(AKind) <> sphUnknown;
end;

{ --- T-11 单遍折叠（G-06 P0）------------------------------------------- }

const
  { 折叠摊位初始块：16k 消息量级下倍增摊还，避免逐条 +1 重分配 }
  kFoldMsgChunk = 64;

{ life 求值单源（旧「ApplyLifeFromEvents 全扫 → ApplyBindFromEvents 重放」的
  收束式）：基线由消息轨空否决定；终态一经出现即恒胜（bind/unbind 两侧都排除
  终态，故不会离开终态）；否则由末次 bind/unbind 决定（bind→active、
  unbind→suspended、无 op→基线）。装载路径 ambient life 恒为 idle/active
  （非压缩中），故「末次 op 决定式」与「逐 op 重放式」恒等——等价性由
  tests/session 的活会话↔重载逐字段对账与置换矩阵钉死。 }
function FoldLifeOf(AMessageCount: Integer; const AState: TFoldState): TSessionLife;
begin
  if AMessageCount = 0 then
    Result := slIdle
  else
    Result := slActive;
  if AState.Terminated then
    Exit(slTerminated);
  if AState.LastBindOp = 'bind' then
    Exit(slActive);
  if AState.LastBindOp = 'unbind' then
    Exit(slSuspended);
end;

{ 消息轨折叠规则单源（compact 留后缀 / rollback 留前缀）：活轨裁剪侧
  TSession.FoldKeepLast/FoldKeepFirst 共用本实现（禁第二套）；装载折叠的
  滑动窗在「Length == 有效条数」同一输入前提下与本节同解。
  整数组替换/截断（SetLength 触发 COW），不原地改元素。 }
procedure FoldKeepLastMsgs(var AMsgs: TMessageList; AKeep: Integer);
var
  N, Start, J: Integer;
  Kept: TMessageList;
begin
  N := Length(AMsgs);
  if AKeep < 0 then
    AKeep := 0;
  if AKeep >= N then
    Exit;
  SetLength(Kept, AKeep);
  Start := N - AKeep;
  for J := 0 to AKeep - 1 do
    Kept[J] := AMsgs[Start + J];
  AMsgs := Kept;
end;

procedure FoldKeepFirstMsgs(var AMsgs: TMessageList; AKeep: Integer);
begin
  if AKeep < 0 then
    AKeep := 0;
  if AKeep >= Length(AMsgs) then
    Exit;
  SetLength(AMsgs, AKeep);
end;

{ workspace_changed 载荷取 op/worktree_id（非对象/坏 JSON 即 False=不生效，
  与旧 ApplyBindFromEvents 的跳过语义一致）。跨度浅读：1.5k 次 DOM 建树
  在装载热路上是纯开销，字段语义（缺失/非串 → ''）由 codec 单源。 }
function TryBindOpOf(const APayload: TStringView; out AOp, AWid: string): Boolean;
begin
  AOp := '';
  AWid := '';
  if not TryJsonObjectStrField(APayload, 'op', AOp) then
    Exit(False);
  if not TryJsonObjectStrField(APayload, 'worktree_id', AWid) then
    Exit(False);
  Result := True;
end;

{ compact / rollback marker 取 kept / drop_messages 双键（缺键即 0；
  坏 JSON 或缺对象同旧 ApplyEv：两键皆 0） }
procedure ParseFoldMarker(const APayload: TStringView; out AKeep, ADrop: Integer);
var
  N: Int64;
begin
  AKeep := 0;
  ADrop := 0;
  if not TryJsonObjectIntField(APayload, 'kept', N) then
    Exit;
  AKeep := Integer(N);
  if TryJsonObjectIntField(APayload, 'drop_messages', N) then
    ADrop := Integer(N);
end;

function FoldSessionEventViews(const AEvents: array of TFoldEventView;
  var AMessages: TMessageList; var AState: TFoldState;
  out AOutcome: TSessionFoldOutcome): Boolean;
var
  I, LN, LC, Base, AKeep, ADrop: Integer;
  Ev: ^TFoldEventView;
  Op, Wid: string;

  { 摊位 = 容量 LC 上的滑动窗 [Base, Base+LN)；窗口外槽位恒为空。
    于是「留后缀」只前移 Base、「留前缀」只缩 LN——O(1) + O(被丢条数) 释放，
    窗口尾部无空槽时先压实（复用被丢前缀腾出的容量）再倍增。
    旧实现每个 marker 都整数组深拷 + 按容量收敛（63k 夹具实测 250 ms 级，
    `fpc_finalize`/`RecordRTTI` 各占 7~10% Ir）；本形态摊还 O(1)/事件。
    规则等价：本窗恒与 FoldKeepLastMsgs/FoldKeepFirstMsgs 的输入前提
    「Length(AMsgs) == 有效条数（无容量残留）」一致，故两族规则同解。 }
  procedure MsgsRelease(AFrom, ATo: Integer);
  var
    K: Integer;
  begin
    for K := AFrom to ATo - 1 do
      AMessages[K] := Default(TMessage);
  end;

  procedure MsgsKeepLast(AKeepCount: Integer);
  var
    NewBase: Integer;
  begin
    if AKeepCount < 0 then
      AKeepCount := 0;
    if AKeepCount >= LN then
      Exit;
    NewBase := Base + (LN - AKeepCount);
    MsgsRelease(Base, NewBase);
    Base := NewBase;
    LN := AKeepCount;
  end;

  procedure MsgsKeepFirst(AKeepCount: Integer);
  begin
    if AKeepCount < 0 then
      AKeepCount := 0;
    if AKeepCount >= LN then
      Exit;
    MsgsRelease(Base + AKeepCount, Base + LN);
    LN := AKeepCount;
  end;

  procedure GrowMsgSlot;
  var
    J: Integer;
  begin
    if Base + LN < LC then
      Exit;
    if Base > 0 then
    begin
      for J := 0 to LN - 1 do
        AMessages[J] := AMessages[Base + J];
      MsgsRelease(LN, Base + LN);
      SetLength(AMessages, Base + LN);
      LC := Base + LN;
      Base := 0;
      if LN < LC then
        Exit;
    end;
    if LC = 0 then
      LC := kFoldMsgChunk
    else
      LC := LC * 2;
    if LC <= LN then
      LC := LN + 1;
    SetLength(AMessages, LC);
  end;

  { 收尾：窗口左移到 0 并按 LN 精确收敛——对外恒为紧凑 0 基数组 }
  procedure MsgsFinalize;
  var
    J: Integer;
  begin
    if Base > 0 then
    begin
      for J := 0 to LN - 1 do
        AMessages[J] := AMessages[Base + J];
      MsgsRelease(LN, Base + LN);
      Base := 0;
    end;
    if System.Length(AMessages) <> LN then
      SetLength(AMessages, LN);
    LC := LN;
  end;

begin
  AOutcome.Error := sfeNone;
  AOutcome.LineNo := 0;
  AOutcome.Err := '';
  AOutcome.Life := slIdle;
  AOutcome.BoundWorktreeId := AState.BoundWorktreeId;
  AOutcome.MessageCount := 0;
  AOutcome.PayloadParses := AState.PayloadParses;
  AOutcome.Markers := AState.Markers;
  { 续折：从现有条数起步（紧凑 0 基 → 首次追加触发倍增）；全量折叠由
    FoldSessionEvents 先清空消息轨与累加器再进本环 }
  LN := System.Length(AMessages);
  LC := LN;
  Base := 0;
  Result := False;

  for I := 0 to System.High(AEvents) do
  begin
    { 指针直取：record 含视图字段，按值取会多一次 24 字节拷贝 }
    Ev := @AEvents[I];
    if Ev^.Kind = ekiMessageAppended then
    begin
      { 一次 payload 解析：TryMessageFromView 自持全新自有数据，
        直接落摊位即等价于旧 CloneMessage（零二次克隆）。 }
      if Base + LN = LC then
        GrowMsgSlot;
      { 视图直喂：流式装载路径 payload 零拷贝，解析器只读跨度。 }
      if not TryMessageFromView(Ev^.Payload, AMessages[Base + LN],
        AOutcome.Err) then
      begin
        AOutcome.Error := sfeBadPayload;
        AOutcome.LineNo := Ev^.LineNo;
        MsgsFinalize;
        AOutcome.MessageCount := LN;
        Exit;
      end;
      Inc(LN);
      Inc(AState.PayloadParses);
    end
    else if (Ev^.Kind = ekiMetaCompacted) or
      (Ev^.Kind = ekiCheckpointRolledBack) then
    begin
      ParseFoldMarker(Ev^.Payload, AKeep, ADrop);
      if Ev^.Kind = ekiCheckpointRolledBack then
      begin
        if ADrop < 0 then
          ADrop := 0;
        if ADrop > LN then
          ADrop := LN;
        MsgsKeepFirst(LN - ADrop);
      end
      else
        MsgsKeepLast(AKeep);
      Inc(AState.Markers);
    end
    else if Ev^.Kind = ekiSessionState then
    begin
      { 旧 ApplyLifeFromEvents 的文面判定（子串扫描，不解析 payload）。
        视图扫描单源 text.scan：免每事件一次 string(Ev^.Payload) 拷贝。 }
      if (Ev^.Payload.Len > 0) and
        (ScanFindSubstring(PAnsiChar(Ev^.Payload.Data), SizeUInt(Ev^.Payload.Len),
          'Terminated', 10) >= 0) then
        AState.Terminated := True;
    end
    else if Ev^.Kind = ekiWorkspaceChanged then
    begin
      if TryBindOpOf(Ev^.Payload, Op, Wid) then
      begin
        if Op = 'bind' then
        begin
          AState.BoundWorktreeId := Wid;
          AState.LastBindOp := 'bind';
        end
        else if Op = 'unbind' then
        begin
          AState.BoundWorktreeId := '';
          AState.LastBindOp := 'unbind';
        end;
      end;
    end;
  end;

  MsgsFinalize;
  AOutcome.MessageCount := LN;
  AOutcome.BoundWorktreeId := AState.BoundWorktreeId;
  AOutcome.PayloadParses := AState.PayloadParses;
  AOutcome.Markers := AState.Markers;
  AOutcome.Life := FoldLifeOf(LN, AState);
  AOutcome.Err := '';
  Result := True;
end;

{ TEvent 轨适配：数组路径（增量批 / 全文重折回退）与流式路径共用同一
  reducer 环。Kind 串→枚举 + payload 串→视图均为零解析投影。 }
function FoldSessionEventsContinue(const AEvents: array of TEvent;
  const ALineNos: array of Integer; var AMessages: TMessageList;
  var AState: TFoldState; out AOutcome: TSessionFoldOutcome): Boolean;
var
  Views: array of TFoldEventView;
  I: Integer;
begin
  SetLength(Views, System.Length(AEvents));
  for I := 0 to System.High(AEvents) do
  begin
    Views[I].Kind := EventKindIdOf(AEvents[I].Kind);
    Views[I].Payload := TStringView.FromStr(AEvents[I].Payload);
    if System.Length(ALineNos) > 0 then
      Views[I].LineNo := ALineNos[I]
    else
      Views[I].LineNo := 0;
  end;
  Result := FoldSessionEventViews(Views, AMessages, AState, AOutcome);
end;

{ 全量折叠入口（装载路径）= 清空消息轨与累加器后跑同一 reducer 环
  （单源：续折与全量折无第二实现） }
function FoldSessionEvents(const AEvents: array of TEvent;
  const ALineNos: array of Integer; var AMessages: TMessageList;
  var AState: TFoldState; out AOutcome: TSessionFoldOutcome): Boolean;
begin
  SetLength(AMessages, 0);
  AState := Default(TFoldState);
  Result := FoldSessionEventsContinue(AEvents, ALineNos, AMessages, AState,
    AOutcome);
end;

end.
