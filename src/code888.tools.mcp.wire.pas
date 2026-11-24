unit code888.tools.mcp.wire;

{**
 * tools/mcp.wire — MCP stdio wire minimal loop (W2-T2, tools-impl leaf).
 *
 * Core channels only (TStdioMcpChannel / TLoopbackMcpChannel / TMcpClient),
 * no second line protocol. Timeouts clamp to version single source
 * (default 30s, max 120s). Cancel checked before call (fail-closed).
 * Named errors, never raises. 8MB frame guard is longitudinal docs
 * (core 1MiB line cap enforces first). Tool directory capped at 1000
 * with truncation marker; stdio has no cursor so repeat-cursor is N/A.
 * Close kills child via channel Close (core.process tree kill owner).
 * No threads; tick driven via store PollOnce.
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.thread.intf,
  nextpas.core.agent.tools.mcp,
  code888.tools.mcp.store;

const
  kMcpWireMaxTools = 1000;
  kMcpWireMaxFrameBytes = 8 * 1024 * 1024;
  { T-24：错误回喂上限（业务/传输错误文本，防止异常 server 放大回合）。 }
  kMcpWireMaxErrorText = 2048;
  kMcpWireTruncatedMarker = '[truncated: tool directory exceeds 1000 entries]';

function McpWireClampTimeout(ARequestedMs: Int64): Int64;
{ T-24: spawn 构造单源（命令分词 + Args 追加 + POSIX env 包装）。
  空命令/空 path/坏 env 项即 False；loopback: 通道忽略 Args/Env。 }
function McpWireBuildSpawn(const ACommand: string;
  const AArgs, AEnv: TStringArray; out APath: string;
  out AArgsOut: TStringArray; out AErr: string): Boolean;
function McpWireConnect(AStore: TMcpStore; const AServer, ACommand: string;
  ATimeoutMs: Int64; ACancel: ICancellationToken; out AErr: string): Boolean;
{ T-24: 带 args/env 的 stdio 连接（env 经 POSIX `env K=V... <cmd>` 包装）。 }
function McpWireConnectEx(AStore: TMcpStore; const AServer, ACommand: string;
  const AArgs, AEnv: TStringArray; ATimeoutMs: Int64;
  ACancel: ICancellationToken; out AErr: string): Boolean;
function McpWireListToolDefs(AStore: TMcpStore; const AServer: string;
  ATimeoutMs: Int64; ANowMs: Int64; ACancel: ICancellationToken;
  out ADefs: TMcpToolDefArray; out AErr: string): Boolean;
{ T-24：core 工具定义 → store 目录（名称/描述/schema），目录上限 1000。
  runtime 只依赖本单元，不直接 uses core.agent.tools.mcp（边界收敛）。 }
function McpWireListToolInfos(AStore: TMcpStore; const AServer: string;
  ATimeoutMs: Int64; ANowMs: Int64; ACancel: ICancellationToken;
  out ATools: TMcpToolInfoArray; out AErr: string): Boolean;
function McpWireListTools(AStore: TMcpStore; const AServer: string;
  ATimeoutMs: Int64; ANowMs: Int64; ACancel: ICancellationToken;
  out ATools: TStringArray; out AErr: string): Boolean;
function McpWireCallTool(AStore: TMcpStore; const AServer, ATool,
  AArgsJson: string; ATimeoutMs: Int64; ANowMs: Int64;
  ACancel: ICancellationToken; out AResultJson, AErr: string): Boolean;
procedure McpWireClose(const AServer: string);
function McpWireIsConnected(const AServer: string): Boolean;

implementation

uses
  nextpas.core.exception,
  nextpas.core.sync,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.agent.base,
  nextpas.core.agent.errors,
  nextpas.core.agent.tools.mcp.transport,
  nextpas.core.process,
  code888.version;

type
  TWireConn = record
    Server: string;
    Channel: IMcpChannel;
    Client: TMcpClient;
  end;

  { T-24：JSON-RPC 通知（无 id）本无响应；core TMcpClient.Initialize 经
    Request 投递 `notifications/initialized` 会等满读超时（3s 起）。装饰器
    把通知挂起，随下一请求同帧前导写出（保持协议顺序），握手零等待。
    仅包装 stdio 行通道；loopback 单请求解析语义不同，保持原样。 }
  TDeferredNotifyMcpChannel = class(TInterfacedObject, IMcpChannel)
  private
    FInner: IMcpChannel;
    FPending: TJsonText;
  public
    constructor Create(const AInner: IMcpChannel);
    function Request(const ARequestJson: TJsonText): TJsonText;
  end;

function JsonRpcIsNotification(const AJson: TJsonText): Boolean;
var
  D: IJsonDocument;
  M, Id: TJsonValue;
begin
  Result := False;
  if AJson = '' then
    Exit;
  D := JsonParse(AJson);
  if D.HasError or (not D.Root.IsObject) then
    Exit;
  Id := D.Root.Get('id');
  if Id.IsValid then
    Exit;
  M := D.Root.Get('method');
  Result := M.IsValid and M.IsStr;
end;

constructor TDeferredNotifyMcpChannel.Create(const AInner: IMcpChannel);
begin
  inherited Create;
  FInner := AInner;
  FPending := '';
end;

function TDeferredNotifyMcpChannel.Request(
  const ARequestJson: TJsonText): TJsonText;
begin
  if JsonRpcIsNotification(ARequestJson) then
  begin
    if FPending = '' then
      FPending := ARequestJson
    else
      FPending := FPending + #10 + ARequestJson;
    Exit('');
  end;
  if FPending <> '' then
  begin
    Result := FInner.Request(FPending + #10 + ARequestJson);
    FPending := '';
  end
  else
    Result := FInner.Request(ARequestJson);
end;

var
  GMu: INativeMutex = nil;
  GConns: array of TWireConn = nil;

function FindConnLocked(const AServer: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(GConns) do
    if GConns[I].Server = AServer then
      Exit(I);
  Result := -1;
end;

function McpWireClampTimeout(ARequestedMs: Int64): Int64;
begin
  if ARequestedMs <= 0 then
    Exit(CODE888_MCP_CALL_TIMEOUT_DEFAULT_MS);
  if ARequestedMs > CODE888_MCP_CALL_TIMEOUT_MAX_MS then
    Exit(CODE888_MCP_CALL_TIMEOUT_MAX_MS);
  Result := ARequestedMs;
end;

function Cancelled(ACancel: ICancellationToken): Boolean;
begin
  Result := (ACancel <> nil) and ACancel.IsCancelled;
end;

{ T-24b：MCP wire 异常 → 可区分错误文本单源。
  形如 `mcp wire: <op> failed [<类别>]: <原因>`：
  - 前缀稳定：既有消费者与日志按前缀分类，加细不漂移；
  - 类别走 core 单源 AgentErrorCodeName（transport/timeout/protocol/config…），
    非 EAgentError 记 `unhandled`（防御位：本单元内不应出现，出现即真 bug）；
  - 原因透传异常 Message；整体受 kMcpWireMaxErrorText 约束（与工具错误回喂
    同一预算，异常 server 不能放大回合）。
  动机：改造前三处 `except` 都把异常压成同一句通用文本，「子进程死」与
  「对端协议违约」在用户/模型可见面完全同形——既不可归因，也无法据此
  选择重试还是改配置。 }
function McpWireExceptText(const AOp: string; E: Exception): string;
var
  LKind, LMsg: string;
begin
  if E is EAgentError then
    LKind := AgentErrorCodeName(EAgentError(E).ErrorCode)
  else
    LKind := 'unhandled';
  LMsg := '';
  if E <> nil then
    LMsg := E.Message;
  if LMsg = '' then
    LMsg := 'no message';
  Result := 'mcp wire: ' + AOp + ' failed [' + LKind + ']: ' + LMsg;
  if Length(Result) > kMcpWireMaxErrorText then
    Result := System.Copy(Result, 1, kMcpWireMaxErrorText) + '...';
end;

procedure SplitCommand(const ACommand: string; out APath: string;
  out AArgs: TStringArray);
var
  I, N: Integer;
  Cur: string;
begin
  APath := '';
  AArgs := nil;
  Cur := '';
  N := 0;
  for I := 1 to Length(ACommand) do
  begin
    if ACommand[I] = ' ' then
    begin
      if Cur <> '' then
      begin
        if N = 0 then
          APath := Cur
        else
        begin
          SetLength(AArgs, Length(AArgs) + 1);
          AArgs[High(AArgs)] := Cur;
        end;
        Inc(N);
        Cur := '';
      end;
    end
    else
      Cur := Cur + ACommand[I];
  end;
  if Cur <> '' then
  begin
    if N = 0 then
      APath := Cur
    else
    begin
      SetLength(AArgs, Length(AArgs) + 1);
      AArgs[High(AArgs)] := Cur;
    end;
  end;
end;

function McpWireBuildSpawn(const ACommand: string;
  const AArgs, AEnv: TStringArray; out APath: string;
  out AArgsOut: TStringArray; out AErr: string): Boolean;
var
  LPath: string;
  LArgs, LWrapped: TStringArray;
  I, N: Integer;
begin
  APath := '';
  AArgsOut := nil;
  AErr := '';
  if ACommand = '' then
  begin
    AErr := 'mcp wire: empty spawn command';
    Exit(False);
  end;
  SplitCommand(ACommand, LPath, LArgs);
  if LPath = '' then
  begin
    AErr := 'mcp wire: empty spawn path';
    Exit(False);
  end;
  for I := 0 to High(AArgs) do
  begin
    SetLength(LArgs, Length(LArgs) + 1);
    LArgs[High(LArgs)] := AArgs[I];
  end;
  if Length(AEnv) = 0 then
  begin
    APath := LPath;
    AArgsOut := LArgs;
    Exit(True);
  end;
  { POSIX env 包装：core TStdioMcpOptions 当前无 Env 字段；用标准 env(1)
    显式传递，语义与子进程环境一致，且不改 core 共享仓。 }
  for I := 0 to High(AEnv) do
  begin
    if (AEnv[I] = '') or (Pos('=', AEnv[I]) <= 1) then
    begin
      AErr := 'mcp wire: invalid env entry "' + AEnv[I] + '"';
      Exit(False);
    end;
  end;
  N := 0;
  SetLength(LWrapped, Length(AEnv) + 1 + Length(LArgs));
  for I := 0 to High(AEnv) do
  begin
    LWrapped[N] := AEnv[I];
    Inc(N);
  end;
  LWrapped[N] := LPath;
  Inc(N);
  for I := 0 to High(LArgs) do
  begin
    LWrapped[N] := LArgs[I];
    Inc(N);
  end;
  APath := 'env';
  AArgsOut := LWrapped;
  Result := True;
end;

function McpWireConnectEx(AStore: TMcpStore; const AServer, ACommand: string;
  const AArgs, AEnv: TStringArray; ATimeoutMs: Int64;
  ACancel: ICancellationToken; out AErr: string): Boolean;
var
  Opts: TStdioMcpOptions;
  Path: string;
  Args: TStringArray;
  Ch: IMcpChannel;
  Cl: TMcpClient;
  Idx: Integer;
  Ms: Int64;
begin
  AErr := '';
  if (AStore = nil) or (AServer = '') or (ACommand = '') then
  begin
    AErr := 'mcp wire: connect requires store/server/command';
    Exit(False);
  end;
  if Cancelled(ACancel) then
  begin
    AErr := 'mcp wire: cancelled before connect';
    Exit(False);
  end;
  Ms := McpWireClampTimeout(ATimeoutMs);
  if (Length(ACommand) > 9) and (Copy(ACommand, 1, 9) = 'loopback:') then
  begin
    Ch := TLoopbackMcpChannel.Create(Copy(ACommand, 10, MaxInt));
  end
  else
  begin
    if not McpWireBuildSpawn(ACommand, AArgs, AEnv, Path, Args, AErr) then
      Exit(False);
    Opts := TStdioMcpOptions.New(Path);
    Opts.Args := Args;
    Opts.ReadTimeoutMs := Ms;
    Ch := TDeferredNotifyMcpChannel.Create(TStdioMcpChannel.Create(Opts));
  end;
  Cl := TMcpClient.Create(Ch, AServer);
  try
    Cl.Initialize;
  except
    on E: Exception do
    begin
      AErr := McpWireExceptText('initialize', E);
      Cl.Free;
      Exit(False);
    end;
  end;
  GMu.Acquire;
  try
    Idx := FindConnLocked(AServer);
    if Idx < 0 then
    begin
      SetLength(GConns, Length(GConns) + 1);
      Idx := High(GConns);
    end
    else
    begin
      try
        if GConns[Idx].Client <> nil then
          GConns[Idx].Client.Free;
      except
      end;
      GConns[Idx].Channel := nil;
      GConns[Idx].Client := nil;
    end;
    GConns[Idx].Server := AServer;
    GConns[Idx].Channel := Ch;
    GConns[Idx].Client := Cl;
    Result := True;
  finally
    GMu.Release;
  end;
end;

function McpWireConnect(AStore: TMcpStore; const AServer, ACommand: string;
  ATimeoutMs: Int64; ACancel: ICancellationToken; out AErr: string): Boolean;
begin
  Result := McpWireConnectEx(AStore, AServer, ACommand, nil, nil, ATimeoutMs,
    ACancel, AErr);
end;

function McpWireListToolDefs(AStore: TMcpStore; const AServer: string;
  ATimeoutMs: Int64; ANowMs: Int64; ACancel: ICancellationToken;
  out ADefs: TMcpToolDefArray; out AErr: string): Boolean;
var
  Idx, I: Integer;
  Cl: TMcpClient;
  LDefs: TMcpToolDefArray;
begin
  ADefs := nil;
  AErr := '';
  if (AStore = nil) or (AServer = '') then
  begin
    AErr := 'mcp wire: list requires store/server';
    Exit(False);
  end;
  if not AStore.IsReady(AServer) then
  begin
    AErr := 'mcp wire: server not ready';
    Exit(False);
  end;
  if AStore.CoolingDown(AServer, ANowMs) then
  begin
    AErr := 'mcp wire: server cooling down';
    Exit(False);
  end;
  if Cancelled(ACancel) then
  begin
    AErr := 'mcp wire: cancelled before list';
    Exit(False);
  end;
  GMu.Acquire;
  try
    Idx := FindConnLocked(AServer);
    if Idx < 0 then
    begin
      AErr := 'mcp wire: not connected';
      Exit(False);
    end;
    Cl := GConns[Idx].Client;
  finally
    GMu.Release;
  end;
  if Cl = nil then
  begin
    AErr := 'mcp wire: not connected';
    Exit(False);
  end;
  try
    LDefs := Cl.ListTools;
  except
    on E: Exception do
    begin
      AErr := McpWireExceptText('list', E);
      Exit(False);
    end;
  end;
  SetLength(ADefs, 0);
  for I := 0 to High(LDefs) do
  begin
    { 多留 1 条供 McpWireListTools 判截断并落 marker；目录消费侧再裁到 1000。 }
    if Length(ADefs) >= kMcpWireMaxTools + 1 then
      Break;
    SetLength(ADefs, Length(ADefs) + 1);
    ADefs[High(ADefs)] := LDefs[I];
  end;
  Result := True;
end;

function McpWireListToolInfos(AStore: TMcpStore; const AServer: string;
  ATimeoutMs: Int64; ANowMs: Int64; ACancel: ICancellationToken;
  out ATools: TMcpToolInfoArray; out AErr: string): Boolean;
var
  Defs: TMcpToolDefArray;
  I: Integer;
begin
  ATools := nil;
  AErr := '';
  if not McpWireListToolDefs(AStore, AServer, ATimeoutMs, ANowMs, ACancel,
    Defs, AErr) then
    Exit(False);
  SetLength(ATools, 0);
  for I := 0 to High(Defs) do
  begin
    if Length(ATools) >= kMcpStoreMaxTools then
      Break;
    SetLength(ATools, Length(ATools) + 1);
    ATools[High(ATools)].Name := Defs[I].Name;
    ATools[High(ATools)].Description := Defs[I].Description;
    ATools[High(ATools)].InputSchemaJson := Defs[I].InputSchemaJson;
  end;
  Result := True;
end;

function McpWireListTools(AStore: TMcpStore; const AServer: string;
  ATimeoutMs: Int64; ANowMs: Int64; ACancel: ICancellationToken;
  out ATools: TStringArray; out AErr: string): Boolean;
var
  Defs: TMcpToolDefArray;
  I: Integer;
begin
  ATools := nil;
  AErr := '';
  if not McpWireListToolDefs(AStore, AServer, ATimeoutMs, ANowMs, ACancel,
    Defs, AErr) then
    Exit(False);
  SetLength(ATools, 0);
  for I := 0 to High(Defs) do
  begin
    if Length(ATools) >= kMcpWireMaxTools then
    begin
      SetLength(ATools, Length(ATools) + 1);
      ATools[High(ATools)] := kMcpWireTruncatedMarker;
      Break;
    end;
    SetLength(ATools, Length(ATools) + 1);
    ATools[High(ATools)] := Defs[I].Name;
  end;
  Result := True;
end;

{ T-24：解析 core 合成信封（{"output":...} 业务 / {"error":...} 传输）。
  返回 True = 传输/解码失败（需重连），False = 业务错误或未知形态。 }
function McpResultErrorText(const AJson: string; out AText: string): Boolean;
var
  D: IJsonDocument;
  V: TJsonValue;
begin
  Result := False;
  AText := '';
  if AJson = '' then
    Exit;
  D := JsonParse(AJson);
  if D.HasError then
    Exit;
  V := D.Root.Get('error');
  if V.IsValid and V.IsStr then
  begin
    Result := True;
    AText := V.AsStr.ToString;
  end
  else
  begin
    V := D.Root.Get('output');
    if V.IsValid and V.IsStr then
      AText := V.AsStr.ToString;
  end;
  if Length(AText) > kMcpWireMaxErrorText then
    AText := System.Copy(AText, 1, kMcpWireMaxErrorText) + '...';
end;

function McpWireCallTool(AStore: TMcpStore; const AServer, ATool,
  AArgsJson: string; ATimeoutMs: Int64; ANowMs: Int64;
  ACancel: ICancellationToken; out AResultJson, AErr: string): Boolean;
var
  Idx: Integer;
  Cl: TMcpClient;
  R: TToolResult;
  LText: string;
  LTransport: Boolean;
begin
  AResultJson := '';
  AErr := '';
  if (AStore = nil) or (AServer = '') or (ATool = '') then
  begin
    AErr := 'mcp wire: call requires store/server/tool';
    Exit(False);
  end;
  if AStore.IsDisabled(AServer, ATool) then
  begin
    AErr := 'mcp wire: tool disabled';
    Exit(False);
  end;
  if not AStore.IsReady(AServer) then
  begin
    AErr := 'mcp wire: server not ready';
    Exit(False);
  end;
  if AStore.CoolingDown(AServer, ANowMs) then
  begin
    AErr := 'mcp wire: server cooling down';
    Exit(False);
  end;
  if Cancelled(ACancel) then
  begin
    AErr := 'mcp wire: cancelled before call';
    Exit(False);
  end;
  if Length(AArgsJson) > kMcpWireMaxFrameBytes then
  begin
    AErr := 'mcp wire: args exceed 8MB frame guard';
    Exit(False);
  end;
  GMu.Acquire;
  try
    Idx := FindConnLocked(AServer);
    if Idx < 0 then
    begin
      AErr := 'mcp wire: not connected';
      Exit(False);
    end;
    Cl := GConns[Idx].Client;
  finally
    GMu.Release;
  end;
  if Cl = nil then
  begin
    AErr := 'mcp wire: not connected';
    Exit(False);
  end;
  try
    R := Cl.CallTool(ATool, AArgsJson);
  except
    on E: Exception do
    begin
      AErr := McpWireExceptText('call', E);
      Exit(False);
    end;
  end;
  AResultJson := R.ContentJson;
  if R.IsError then
  begin
    { T-24：业务 isError 与传输失败分流——前者回结构化工具错误、server
      保持可用；后者关连接并登记 backoff，交给 McpSupervise 冷却后重连。 }
    LTransport := McpResultErrorText(R.ContentJson, LText);
    if LTransport then
    begin
      McpWireClose(AServer);
      AStore.NoteUnreachable(AServer, ANowMs);
      if LText = '' then
        LText := 'mcp wire: call failed';
      AErr := 'mcp wire: transport failure: ' + LText;
      Exit(False);
    end;
    if LText = '' then
      LText := 'mcp tool reported error';
    AErr := 'mcp tool error: ' + LText;
    Exit(False);
  end;
  Result := True;
end;

procedure McpWireClose(const AServer: string);
var
  Idx, J: Integer;
begin
  GMu.Acquire;
  try
    Idx := FindConnLocked(AServer);
    if Idx < 0 then
      Exit;
    try
      if GConns[Idx].Client <> nil then
        GConns[Idx].Client.Free;
    except
    end;
    GConns[Idx].Channel := nil;
    GConns[Idx].Client := nil;
    for J := Idx to High(GConns) - 1 do
      GConns[J] := GConns[J + 1];
    SetLength(GConns, Length(GConns) - 1);
  finally
    GMu.Release;
  end;
end;

function McpWireIsConnected(const AServer: string): Boolean;
begin
  GMu.Acquire;
  try
    Result := FindConnLocked(AServer) >= 0;
  finally
    GMu.Release;
  end;
end;

initialization
  GMu := RecursiveMutex;

finalization
  GMu := nil;

end.
