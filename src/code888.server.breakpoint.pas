{ code888.server.breakpoint — 断点管理纯面（P3-bpui1，server 单模块）。

  会话域断点表：SessId→TBreakpointRegistry（runtime.breakpoint 纯叶值语义）。
  纯决策与锁分离：BreakpointScope{Set,Clear,List,Snapshot}Pure 零锁零 IO
  （门测直驱），TBreakpointTable 加锁包装供 agent/daemon 共用
  （daemon 作用域一例跨连接一致；nil 时各 server 自持私有）。

  key 由服务端 BreakpointServerKeyOf 单源生成（input 非空即
  MakeApprovalKey(tool,input) exact，缺席/空即 BreakpointNameKeyOf(tool)
  名键；客户端禁重序列化）；
  exact-only v1（名键供给见 P2-18，registry 宽匹配见 P2-17）。单会话 64 封顶（超限 shed fail-closed，approval 4096
  同哲学收紧版）；忙态（turn 在飞）由调用方经 gate HoldMs 只读判定，
  本单元不持 gate（wire data 单源只给码形）。

  对照：借 opencode once（批准不写 store）/codex session-memory/grok
  workflow 用户控制入口；三仓均无 per-tool breakpoint 前例
  （gpt-6.1-sol xhigh 裁决，见 server CONTRACT §9.5）。

  应用代码仅经 nextpas.core 门面做 IO/同步/文本。 }

unit code888.server.breakpoint;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.sync.intf,
  code888.protocol.types,
  code888.runtime.breakpoint;

const
  kBreakpointMaxPerSession = 64;
  kBreakpointBusyCode = 'breakpoint-busy';
  kBreakpointShedCode = 'breakpoint-shed';
  { P2-70 daemon 英文短语单源（P2-67 TUI 桥 note 常量先例：同值多写，
    改词须多改；此处 leaf 常量唯一文本环，agent 三处同词消费）。 }
  kBreakpointBusyNote = 'breakpoint table busy (turn in flight)';
  kBreakpointShedNote = 'server busy; breakpoint table shed (retryable)';
  { P3-bptui：命中前缀单源下沉 protocol.types（此处别名保 server.agent
    引用名稳定，零行为差）。 }
  kBreakpointHitPrefix = code888.protocol.types.kBreakpointHitPrefix;
  kBreakpointSupersededCode = 'breakpoint-superseded';
  kBreakpointExpiredCode = 'breakpoint-expired';

type
  TBreakpointScope = record
    SessId: string;
    Reg: TBreakpointRegistry;
  end;
  TBreakpointScopeArray = array of TBreakpointScope;
  { 叶数组重导出（调用方只用本单元即可组 list 响应，无需另 uses 叶）。 }
  TBreakpointArray = code888.runtime.breakpoint.TBreakpointArray;

{ 设点（纯；同 Id 覆盖不增行；新 Id 在 ACap 封顶即 False=shed；
  调用方保证 ASessId/AId/AKey 非空，空即 False）。 }
function BreakpointScopeSetPure(var Scopes: TBreakpointScopeArray;
  const ASessId, AId, AKey: string; AEnabled: Boolean;
  ACap: Integer): Boolean;
{ 清点（纯；幂等，无会话/无此 Id 仍 True 无副作用）。 }
function BreakpointScopeClearPure(var Scopes: TBreakpointScopeArray;
  const ASessId, AId: string): Boolean;
{ 列表（纯；值拷贝，缺席即空）。 }
function BreakpointScopeListPure(const Scopes: TBreakpointScopeArray;
  const ASessId: string): TBreakpointArray;
{ 快照（纯；值语义，供 BindLocal/ReloadEntry 后回装新 Rt；缺席即空）。 }
function BreakpointScopeSnapshotPure(const Scopes: TBreakpointScopeArray;
  const ASessId: string): TBreakpointRegistry;
{ wire data 单源（码值形；busy 与 shed 均为 retryable:true，transient；
  与 approval-superseded false 正交）。 }
function BreakpointBusyData: string;
function BreakpointShedData: string;
{ P2-18 名键供给单源（set 侧 key 生成唯一入口：input 非空即 exact
  MakeApprovalKey(tool,input)，缺席/空即 tool-name-only 名键
  BreakpointNameKeyOf(tool)；空 tool 即 ''，调用方视为空拒）。 }
function BreakpointServerKeyOf(const ATool, AInput: string): string;

type
  { P3-bpui2 在飞命中（turn 内断点命中即登记一条，decide 首决消费；
    不写 ApprovalStore；超时/取消由等待方 Expire 摘除，迟到 decide 见 expired）。 }
  TBreakpointHit = record
    SessId: string;
    Id: string;
    Key: string;
    Tool: string;
    Seq: Int64;
    Decided: Boolean;
    Approved: Boolean;
  end;
  TBreakpointHitArray = array of TBreakpointHit;
  { 首决仲裁（三态：首决 / 已决后到 / 无在飞命中）。
    后到 superseded 附首决（retryable:false，与 approval 同形）；
    无在飞（超时摘除后迟到、从未命中）一律 expired（retryable:false，
    重跑 turn 即重命中，重决无意义）。 }
  TBreakpointDecideOutcome = (bdoFirst, bdoSuperseded, bdoExpired);

{ 登记在飞命中（纯；同 (sess,id) 已有在飞即 join（返既有 Seq，不增行，
  首赢）；空参返 -1 不登记）。 }
function BreakpointHitPushPure(var Hits: TBreakpointHitArray;
  const ASessId, AId, AKey, ATool: string; ASeq: Int64): Int64;
{ 首决（纯；在飞未决即记决返 bdoFirst；已决后到返 bdoSuperseded 附首决；
  无在飞返 bdoExpired）。 }
function BreakpointHitDecidePure(var Hits: TBreakpointHitArray;
  const ASessId, AId: string; AApproved: Boolean;
  out AWinnerApproved: Boolean): TBreakpointDecideOutcome;
{ 轮询消费（纯；已决即取决 consume 摘除返 True，未决/无在飞返 False；
  一次性：同条只被取走一次）。 }
function BreakpointHitPollPure(var Hits: TBreakpointHitArray;
  const ASessId, AId: string; out AApproved: Boolean): Boolean;
{ 过期摘除（纯；幂等，无在飞无副作用；超时/取消等待方调用）。 }
procedure BreakpointHitExpirePure(var Hits: TBreakpointHitArray;
  const ASessId, AId: string);
{ 在飞判定（纯；等决/已决未取走皆算在飞）。 }
function BreakpointHitPendingPure(const Hits: TBreakpointHitArray;
  const ASessId, AId: string): Boolean;
{ decide wire data 单源（superseded 附首决 approved；expired 无附带）。 }
function BreakpointSupersededData(AWinnerApproved: Boolean): string;
function BreakpointExpiredData: string;
{ MC2：会话在飞命中切片（值拷贝；未决/已决未取走均在内，快照重建用）。 }
function BreakpointHitsOf(const Hits: TBreakpointHitArray;
  const ASessId: string): TBreakpointHitArray;

type
  { 跨连接共享断点表（daemon 作用域一例，各连接共用；nil 时各 server 自持）。 }
  TBreakpointTable = class
  private
    FMut: INativeMutex;
    FScopes: TBreakpointScopeArray;
    { P3-bpui2 在飞命中（同锁；仅存活等待，消费/过期即摘，无界增长面：
      条数 ≤ 在飞 turn 数，turn 收尾恒摘）。 }
    FHits: TBreakpointHitArray;
    FHitSeq: Int64;
  public
    constructor Create;
    destructor Destroy; override;
    function SetPoint(const ASessId, AId, AKey: string;
      AEnabled: Boolean): Boolean;
    function ClearPoint(const ASessId, AId: string): Boolean;
    function ListPoints(const ASessId: string): TBreakpointArray;
    function Snapshot(const ASessId: string): TBreakpointRegistry;
    function SessionCount: Integer;
    { P3-bpui2 在飞命中（锁包装纯面；decide 经 agent 不过 gate，
      turn 持门期间他端可决）。 }
    function PushHit(const ASessId, AId, AKey, ATool: string): Int64;
    function DecideHit(const ASessId, AId: string; AApproved: Boolean;
      out AWinnerApproved: Boolean): TBreakpointDecideOutcome;
    function PollHit(const ASessId, AId: string;
      out AApproved: Boolean): Boolean;
    procedure ExpireHit(const ASessId, AId: string);
    function HitPending(const ASessId, AId: string): Boolean;
    { MC2：本会话在飞命中切片（快照待审批详情单源）。 }
    function HitsForSession(const ASessId: string): TBreakpointHitArray;
  end;

implementation

function FindScope(const Scopes: TBreakpointScopeArray;
  const ASessId: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(Scopes) do
    if Scopes[I].SessId = ASessId then
      Exit(I);
end;

function BreakpointScopeSetPure(var Scopes: TBreakpointScopeArray;
  const ASessId, AId, AKey: string; AEnabled: Boolean;
  ACap: Integer): Boolean;
var
  Idx, N, J: Integer;
  HasId: Boolean;
begin
  Result := False;
  if (ASessId = '') or (AId = '') or (AKey = '') then
    Exit;
  if ACap <= 0 then
    ACap := kBreakpointMaxPerSession;
  Idx := FindScope(Scopes, ASessId);
  if Idx < 0 then
  begin
    N := Length(Scopes);
    SetLength(Scopes, N + 1);
    Scopes[N].SessId := ASessId;
    Scopes[N].Reg := Default(TBreakpointRegistry);
    Idx := N;
  end;
  { 同 Id 覆盖由叶保证不增行；新 Id 才查封顶。 }
  HasId := False;
  for J := 0 to High(Scopes[Idx].Reg.Entries) do
    if Scopes[Idx].Reg.Entries[J].Id = AId then
    begin
      HasId := True;
      Break;
    end;
  if (not HasId) and (Length(Scopes[Idx].Reg.Entries) >= ACap) then
    Exit(False);
  Result := BreakpointSet(Scopes[Idx].Reg, AId, AKey, AEnabled);
end;

function BreakpointScopeClearPure(var Scopes: TBreakpointScopeArray;
  const ASessId: string; const AId: string): Boolean;
var
  Idx: Integer;
begin
  { 幂等：空参/缺席/无此 Id 一律 True 无副作用（CancelJob 先例）。 }
  Result := True;
  if (ASessId = '') or (AId = '') then
    Exit;
  Idx := FindScope(Scopes, ASessId);
  if Idx < 0 then
    Exit;
  BreakpointClear(Scopes[Idx].Reg, AId);
end;

function BreakpointScopeListPure(const Scopes: TBreakpointScopeArray;
  const ASessId: string): TBreakpointArray;
var
  Idx: Integer;
begin
  Result := nil;
  if ASessId = '' then
    Exit;
  Idx := FindScope(Scopes, ASessId);
  if Idx < 0 then
    Exit;
  Result := BreakpointList(Scopes[Idx].Reg);
end;

function BreakpointScopeSnapshotPure(const Scopes: TBreakpointScopeArray;
  const ASessId: string): TBreakpointRegistry;
var
  Idx: Integer;
begin
  Result := Default(TBreakpointRegistry);
  if ASessId = '' then
    Exit;
  Idx := FindScope(Scopes, ASessId);
  if Idx < 0 then
    Exit;
  Result := Scopes[Idx].Reg;
end;

function BreakpointBusyData: string;
begin
  Result := '{"code":"' + kBreakpointBusyCode + '","retryable":true}';
end;

function BreakpointShedData: string;
begin
  Result := '{"code":"' + kBreakpointShedCode + '","retryable":true}';
end;

function BreakpointServerKeyOf(const ATool, AInput: string): string;
begin
  if AInput <> '' then
    Exit(code888.protocol.types.MakeApprovalKey(ATool, AInput));
  Result := BreakpointNameKeyOf(ATool);
end;

function FindHit(const Hits: TBreakpointHitArray;
  const ASessId, AId: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  if (ASessId = '') or (AId = '') then
    Exit;
  for I := 0 to High(Hits) do
    if (Hits[I].SessId = ASessId) and (Hits[I].Id = AId) then
      Exit(I);
end;

procedure RemoveHit(var Hits: TBreakpointHitArray; AIdx: Integer);
begin
  if (AIdx < 0) or (AIdx > High(Hits)) then
    Exit;
  { 顺序无关，尾换首删 O(1)（在飞小表，顺序无语义）。 }
  Hits[AIdx] := Hits[High(Hits)];
  SetLength(Hits, Length(Hits) - 1);
end;

function BreakpointHitPushPure(var Hits: TBreakpointHitArray;
  const ASessId, AId, AKey, ATool: string; ASeq: Int64): Int64;
var
  Idx, N: Integer;
begin
  Result := -1;
  if (ASessId = '') or (AId = '') then
    Exit;
  Idx := FindHit(Hits, ASessId, AId);
  if Idx >= 0 then
    Exit(Hits[Idx].Seq);
  N := Length(Hits);
  SetLength(Hits, N + 1);
  Hits[N].SessId := ASessId;
  Hits[N].Id := AId;
  Hits[N].Key := AKey;
  Hits[N].Tool := ATool;
  Hits[N].Seq := ASeq;
  Hits[N].Decided := False;
  Hits[N].Approved := False;
  Result := ASeq;
end;

function BreakpointHitDecidePure(var Hits: TBreakpointHitArray;
  const ASessId, AId: string; AApproved: Boolean;
  out AWinnerApproved: Boolean): TBreakpointDecideOutcome;
var
  Idx: Integer;
begin
  AWinnerApproved := False;
  Idx := FindHit(Hits, ASessId, AId);
  if Idx < 0 then
    Exit(bdoExpired);
  if Hits[Idx].Decided then
  begin
    AWinnerApproved := Hits[Idx].Approved;
    Exit(bdoSuperseded);
  end;
  Hits[Idx].Decided := True;
  Hits[Idx].Approved := AApproved;
  AWinnerApproved := AApproved;
  Result := bdoFirst;
end;

function BreakpointHitPollPure(var Hits: TBreakpointHitArray;
  const ASessId, AId: string; out AApproved: Boolean): Boolean;
var
  Idx: Integer;
begin
  AApproved := False;
  Idx := FindHit(Hits, ASessId, AId);
  if (Idx < 0) or (not Hits[Idx].Decided) then
    Exit(False);
  AApproved := Hits[Idx].Approved;
  RemoveHit(Hits, Idx);
  Result := True;
end;

procedure BreakpointHitExpirePure(var Hits: TBreakpointHitArray;
  const ASessId, AId: string);
begin
  RemoveHit(Hits, FindHit(Hits, ASessId, AId));
end;

function BreakpointHitPendingPure(const Hits: TBreakpointHitArray;
  const ASessId, AId: string): Boolean;
begin
  Result := FindHit(Hits, ASessId, AId) >= 0;
end;

{ MC2：会话在飞命中切片（值拷贝，按登记序）。 }
function BreakpointHitsOf(const Hits: TBreakpointHitArray;
  const ASessId: string): TBreakpointHitArray;
var
  I, N: Integer;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(Hits) do
    if Hits[I].SessId = ASessId then
    begin
      SetLength(Result, N + 1);
      Result[N] := Hits[I];
      Inc(N);
    end;
end;

function BreakpointSupersededData(AWinnerApproved: Boolean): string;
begin
  if AWinnerApproved then
    Result := '{"code":"' + kBreakpointSupersededCode +
      '","retryable":false,"approved":true}'
  else
    Result := '{"code":"' + kBreakpointSupersededCode +
      '","retryable":false,"approved":false}';
end;

function BreakpointExpiredData: string;
begin
  Result := '{"code":"' + kBreakpointExpiredCode + '","retryable":false}';
end;

constructor TBreakpointTable.Create;
begin
  inherited Create;
  FMut := Mutex;
  SetLength(FScopes, 0);
  SetLength(FHits, 0);
  FHitSeq := 0;
end;

destructor TBreakpointTable.Destroy;
begin
  SetLength(FScopes, 0);
  SetLength(FHits, 0);
  FMut := nil;
  inherited Destroy;
end;

function TBreakpointTable.SetPoint(const ASessId, AId, AKey: string;
  AEnabled: Boolean): Boolean;
begin
  FMut.Acquire;
  try
    Result := BreakpointScopeSetPure(FScopes, ASessId, AId, AKey, AEnabled,
      kBreakpointMaxPerSession);
  finally
    FMut.Release;
  end;
end;

function TBreakpointTable.ClearPoint(const ASessId, AId: string): Boolean;
begin
  FMut.Acquire;
  try
    Result := BreakpointScopeClearPure(FScopes, ASessId, AId);
  finally
    FMut.Release;
  end;
end;

function TBreakpointTable.ListPoints(const ASessId: string): TBreakpointArray;
begin
  FMut.Acquire;
  try
    Result := BreakpointScopeListPure(FScopes, ASessId);
  finally
    FMut.Release;
  end;
end;

function TBreakpointTable.Snapshot(const ASessId: string): TBreakpointRegistry;
begin
  FMut.Acquire;
  try
    Result := BreakpointScopeSnapshotPure(FScopes, ASessId);
  finally
    FMut.Release;
  end;
end;

function TBreakpointTable.SessionCount: Integer;
begin
  FMut.Acquire;
  try
    Result := Length(FScopes);
  finally
    FMut.Release;
  end;
end;

function TBreakpointTable.PushHit(const ASessId, AId, AKey,
  ATool: string): Int64;
begin
  FMut.Acquire;
  try
    Inc(FHitSeq);
    Result := BreakpointHitPushPure(FHits, ASessId, AId, AKey, ATool,
      FHitSeq);
  finally
    FMut.Release;
  end;
end;

function TBreakpointTable.DecideHit(const ASessId, AId: string;
  AApproved: Boolean;
  out AWinnerApproved: Boolean): TBreakpointDecideOutcome;
begin
  FMut.Acquire;
  try
    Result := BreakpointHitDecidePure(FHits, ASessId, AId, AApproved,
      AWinnerApproved);
  finally
    FMut.Release;
  end;
end;

function TBreakpointTable.PollHit(const ASessId, AId: string;
  out AApproved: Boolean): Boolean;
begin
  FMut.Acquire;
  try
    Result := BreakpointHitPollPure(FHits, ASessId, AId, AApproved);
  finally
    FMut.Release;
  end;
end;

procedure TBreakpointTable.ExpireHit(const ASessId, AId: string);
begin
  FMut.Acquire;
  try
    BreakpointHitExpirePure(FHits, ASessId, AId);
  finally
    FMut.Release;
  end;
end;

function TBreakpointTable.HitPending(const ASessId, AId: string): Boolean;
begin
  FMut.Acquire;
  try
    Result := BreakpointHitPendingPure(FHits, ASessId, AId);
  finally
    FMut.Release;
  end;
end;

function TBreakpointTable.HitsForSession(
  const ASessId: string): TBreakpointHitArray;
begin
  FMut.Acquire;
  try
    Result := BreakpointHitsOf(FHits, ASessId);
  finally
    FMut.Release;
  end;
end;

end.
