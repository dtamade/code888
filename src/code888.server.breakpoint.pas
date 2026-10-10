{ code888.server.breakpoint — 断点管理纯面（P3-bpui1，server 单模块）。

  会话域断点表：SessId→TBreakpointRegistry（runtime.breakpoint 纯叶值语义）。
  纯决策与锁分离：BreakpointScope{Set,Clear,List,Snapshot}Pure 零锁零 IO
  （门测直驱），TBreakpointTable 加锁包装供 agent/daemon 共用
  （daemon 作用域一例跨连接一致；nil 时各 server 自持私有）。

  key 为服务端 MakeApprovalKey(tool,input) 生成（客户端禁重序列化）；
  exact-only v1。单会话 64 封顶（超限 shed fail-closed，approval 4096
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
  code888.runtime.breakpoint;

const
  kBreakpointMaxPerSession = 64;
  kBreakpointBusyCode = 'breakpoint-busy';
  kBreakpointShedCode = 'breakpoint-shed';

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

type
  { 跨连接共享断点表（daemon 作用域一例，各连接共用；nil 时各 server 自持）。 }
  TBreakpointTable = class
  private
    FMut: INativeMutex;
    FScopes: TBreakpointScopeArray;
  public
    constructor Create;
    destructor Destroy; override;
    function SetPoint(const ASessId, AId, AKey: string;
      AEnabled: Boolean): Boolean;
    function ClearPoint(const ASessId, AId: string): Boolean;
    function ListPoints(const ASessId: string): TBreakpointArray;
    function Snapshot(const ASessId: string): TBreakpointRegistry;
    function SessionCount: Integer;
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

constructor TBreakpointTable.Create;
begin
  inherited Create;
  FMut := Mutex;
  SetLength(FScopes, 0);
end;

destructor TBreakpointTable.Destroy;
begin
  SetLength(FScopes, 0);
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

end.
