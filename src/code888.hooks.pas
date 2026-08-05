unit code888.hooks;
{**
 * M10 hooks 注册表：进程内事件驱动扩展点。
 *
 * 契约：docs/hooks/CONTRACT.md · 架构：docs/hooks/ARCHITECTURE.md
 * 边界：只做「注册 + 顺序调度 + 异常隔离」；不做 IO/网络/LLM/工具执行；
 *       不改 session 生命周期（只读引用）；事件一律经 protocol TEvent。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.protocol,
  code888.session;

type
  { 六值封闭枚举，与 CONTRACT §2 一致 }
  THookType = (htPreToolUse, htPostToolUse, htSessionStart,
               htSessionEnd, htBudgetExhausted, htWorkspaceEvent);

  { 回调入参：只读；Event 即 protocol 通道（Kind≡事件名，Payload≡data） }
  THookContext = record
    Event: TEvent;
    Session: TSession;   { 只读会话引用；可为 nil }
  end;

  THookCallback = procedure(const ACtx: THookContext);

  { 不透明句柄：单调递增，0 无效 }
  THookId = Integer;

  { 内部：注册表条目 }
  THookEntry = record
    Id: THookId;
    Cb: THookCallback;
    Source: string;
  end;

  THookRegistry = class
  private
    FNextId: THookId;
    FCallbacks: array [THookType] of array of THookEntry;
    function FindEntry(AType: THookType; AId: THookId): Integer;
  public
    constructor Create;
    { 注册：返回不透明 id；Source 供审计/调试（可选） }
    function RegisterHook(AType: THookType; ACb: THookCallback;
      const ASource: string = ''): THookId;
    { 注销：未知/重复 id 安全 no-op }
    procedure DeregisterHook(AId: THookId);
    { 触发：按注册序调用该类型全部回调；单回调异常隔离，快照防重入破坏 }
    procedure Fire(AType: THookType; const AEv: TEvent; ASession: TSession);
    { 该类型当前回调数（替身测试/断言用） }
    function CountFor(AType: THookType): Integer;
  end;

implementation

constructor THookRegistry.Create;
begin
  inherited Create;
  FNextId := 0;
  FillChar(FCallbacks, SizeOf(FCallbacks), 0);
end;

function THookRegistry.FindEntry(AType: THookType; AId: THookId): Integer;
var
  I: Integer;
begin
  for I := 0 to Length(FCallbacks[AType]) - 1 do
    if FCallbacks[AType][I].Id = AId then
      Exit(I);
  Result := -1;
end;

function THookRegistry.RegisterHook(AType: THookType; ACb: THookCallback;
  const ASource: string): THookId;
var
  N: Integer;
begin
  Inc(FNextId);
  Result := FNextId;
  N := Length(FCallbacks[AType]);
  SetLength(FCallbacks[AType], N + 1);
  FCallbacks[AType][N].Id := Result;
  FCallbacks[AType][N].Cb := ACb;
  FCallbacks[AType][N].Source := ASource;
end;

procedure THookRegistry.DeregisterHook(AId: THookId);
var
  K: THookType;
  I: Integer;
begin
  if AId <= 0 then
    Exit;
  for K := Low(THookType) to High(THookType) do
  begin
    I := FindEntry(K, AId);
    if I >= 0 then
    begin
      { 顺序移除：保持其余回调注册序（ARCHITECTURE §4.2） }
      while I < Length(FCallbacks[K]) - 1 do
      begin
        FCallbacks[K][I] := FCallbacks[K][I + 1];
        Inc(I);
      end;
      SetLength(FCallbacks[K], Length(FCallbacks[K]) - 1);
      Exit;
    end;
  end;
end;

procedure THookRegistry.Fire(AType: THookType; const AEv: TEvent;
  ASession: TSession);
var
  Snapshot: array of THookEntry;
  Ctx: THookContext;
  I: Integer;
begin
  { 快照：回调内 Register/Deregister 延后生效，结构安全（TC-ERR-003） }
  Snapshot := Copy(FCallbacks[AType], 0, Length(FCallbacks[AType]));
  if Length(Snapshot) = 0 then
    Exit;
  Ctx.Event := AEv;
  Ctx.Session := ASession;
  for I := 0 to Length(Snapshot) - 1 do
  begin
    try
      Snapshot[I].Cb(Ctx);
    except
      { 单回调异常隔离：不影响后续回调与主流程 }
    end;
  end;
end;

function THookRegistry.CountFor(AType: THookType): Integer;
begin
  Result := Length(FCallbacks[AType]);
end;

end.
