unit code888.tools.mcp.runtime;

{**
 * tools.mcp.runtime — MCP 用户闭环启动/生命周期单源（T-24）。
 *
 * 职责：
 *   1. mcp.servers → store 注册 → wire 连接 → 握手 → tools/list → 工具目录；
 *   2. 配置 reconcile（空串 no-op；'[]' 清空；增删改按 server 隔离）；
 *   3. 生命周期 tick（PollOnce + 断线重连 + 既有 backoff 租约）；
 *   4. CLI/TUI 只读状态行（不触 wire，纯 store 快照）。
 *
 * 失败隔离：单 server 启动/重连失败只标记该 server dead + 退避，不抛、
 * 不影响其它 server；结构化错误经 AErr/AReports 返回。
 * 性能：未配置（空串）零解析零分配直接返回；单 server 启动只做一次
 * 进程拉起 + 两次 JSON-RPC（initialize/tools/list）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.thread.intf,
  code888.tools.mcp.store,
  code888.tools.mcp.config;

const
  { 启动握手超时（单 server）；调用超时沿用 wire 默认 30s。 }
  kMcpStartupTimeoutMs = 3000;

type
  TMcpRuntimeReport = record
    Name: string;
    Ok: Boolean;
    Error: string;
  end;
  TMcpRuntimeReportArray = array of TMcpRuntimeReport;

function McpConfigDefToServerDef(const ADef: TMcpConfigDef): TMcpServerDef;
function McpServerDefToConfigDef(const ADef: TMcpServerDef): TMcpConfigDef;

{ 启动单 server（注册 + 连接 + 握手 + tools/list + 目录）。
  失败：关连接、标 dead、NoteUnreachable 退避；返回 False + 具名错误。 }
function McpStartServer(AStore: TMcpStore; const ADef: TMcpConfigDef;
  ATimeoutMs: Int64; ACancel: ICancellationToken; out AErr: string): Boolean;

{ 按配置数组启动（不清理未列出的 server；供启动装配/测试）。返回成功数。 }
function McpApplyServers(AStore: TMcpStore; const ADefs: TMcpConfigDefArray;
  ATimeoutMs: Int64; ACancel: ICancellationToken;
  out AReports: TMcpRuntimeReportArray): Integer;

{ 配置 reconcile 单源：空串 no-op；'[]' 清空；未列出的 server 关闭并移除。
  解析失败 fail-fast（False + AErr）；单 server 启动失败只进 AReports。 }
function McpApplyConfig(AStore: TMcpStore; const AJson: string;
  ATimeoutMs: Int64; ACancel: ICancellationToken; out AErr: string;
  out AReports: TMcpRuntimeReportArray): Boolean;

{ 生命周期 tick：先 PollOnce，再对断线/死亡 server 走 TakeSpawnCandidate
  重连（复用 store 60s cooldown；in-flight token 防双拉起）。
  返回本轮尝试重连的 server 数。 }
function McpSupervise(AStore: TMcpStore; ANowMs: Int64): Integer;

{ 确保 server 可用（已连接且 ready 即 True；否则按配置重连一次）。 }
function McpEnsureConnected(AStore: TMcpStore; const AServer: string;
  ATimeoutMs: Int64; ACancel: ICancellationToken; out AErr: string): Boolean;

{ CLI/TUI 只读状态行（每 server 一行；空表 = 'no MCP servers configured'）。 }
function McpStatusLines(AStore: TMcpStore): TStringArray;
{ CLI --format json 用（数组；空表 = '[]'）。 }
function McpStatusJson(AStore: TMcpStore): string;

{ CLI/TUI 只读工具目录（逐工具 `server__tool`；排除兼容 gateway `call`）。
  空表 = 'no MCP tools available'。 }
function McpToolLines(AStore: TMcpStore): TStringArray;
function McpToolsJson(AStore: TMcpStore): string;

implementation

uses
  nextpas.core.time,
  nextpas.core.json.builder,
  nextpas.core.json.types,
  nextpas.core.text.conv,
  code888.tools.mcp.wire;

function McpConfigDefToServerDef(const ADef: TMcpConfigDef): TMcpServerDef;
begin
  Result := Default(TMcpServerDef);
  Result.Name := ADef.Name;
  Result.Command := ADef.Command;
  Result.Transport := ADef.Transport;
  Result.Args := Copy(ADef.Args, 0, Length(ADef.Args));
  Result.Env := Copy(ADef.Env, 0, Length(ADef.Env));
  Result.Allowlist := Copy(ADef.Allowlist, 0, Length(ADef.Allowlist));
  Result.State := mssAlive;
  Result.Disabled := False;
end;

function McpServerDefToConfigDef(const ADef: TMcpServerDef): TMcpConfigDef;
begin
  Result := Default(TMcpConfigDef);
  Result.Name := ADef.Name;
  Result.Transport := ADef.Transport;
  Result.Command := ADef.Command;
  Result.Args := Copy(ADef.Args, 0, Length(ADef.Args));
  Result.Env := Copy(ADef.Env, 0, Length(ADef.Env));
  Result.Allowlist := Copy(ADef.Allowlist, 0, Length(ADef.Allowlist));
end;

procedure NoteStartFailure(AStore: TMcpStore; const AName: string);
begin
  if AStore = nil then
    Exit;
  try
    McpWireClose(AName);
  except
  end;
  AStore.MarkServer(AName, mssDead);
  AStore.NoteUnreachable(AName, Int64(GetTickCount64));
end;

function McpStartServer(AStore: TMcpStore; const ADef: TMcpConfigDef;
  ATimeoutMs: Int64; ACancel: ICancellationToken; out AErr: string): Boolean;
var
  LStoreDef: TMcpServerDef;
  LTools: TMcpToolInfoArray;
  LErr: string;
begin
  AErr := '';
  if AStore = nil then
  begin
    AErr := 'mcp start: store is nil';
    Exit(False);
  end;
  if not McpValidateServerDef(ADef, -1, AErr) then
  begin
    AErr := 'mcp start: ' + AErr;
    Exit(False);
  end;
  LStoreDef := McpConfigDefToServerDef(ADef);
  if not AStore.RegisterServer(LStoreDef) then
  begin
    AErr := 'mcp start "' + ADef.Name + '": register failed';
    Exit(False);
  end;
  try
    McpWireClose(ADef.Name);
  except
  end;
  if not AStore.InitReset(ADef.Name) then
  begin
    AErr := 'mcp start "' + ADef.Name + '": init reset failed';
    NoteStartFailure(AStore, ADef.Name);
    Exit(False);
  end;
  if not AStore.InitBegin(ADef.Name) then
  begin
    AErr := 'mcp start "' + ADef.Name + '": init begin failed';
    NoteStartFailure(AStore, ADef.Name);
    Exit(False);
  end;
  if not McpWireConnectEx(AStore, ADef.Name, ADef.Command, ADef.Args,
    ADef.Env, ATimeoutMs, ACancel, LErr) then
  begin
    AErr := 'mcp start "' + ADef.Name + '": ' + LErr;
    NoteStartFailure(AStore, ADef.Name);
    Exit(False);
  end;
  if not AStore.InitAddHandshake(ADef.Name, 'stdio:' + ADef.Command) then
  begin
    AErr := 'mcp start "' + ADef.Name + '": handshake record failed';
    NoteStartFailure(AStore, ADef.Name);
    Exit(False);
  end;
  if not AStore.InitFinish(ADef.Name) then
  begin
    AErr := 'mcp start "' + ADef.Name + '": handshake finish failed';
    NoteStartFailure(AStore, ADef.Name);
    Exit(False);
  end;
  if not AStore.InitComplete(ADef.Name) then
  begin
    AErr := 'mcp start "' + ADef.Name + '": init complete failed';
    NoteStartFailure(AStore, ADef.Name);
    Exit(False);
  end;
  if not McpWireListToolInfos(AStore, ADef.Name, ATimeoutMs,
    Int64(GetTickCount64), ACancel, LTools, LErr) then
  begin
    AErr := 'mcp start "' + ADef.Name + '": ' + LErr;
    NoteStartFailure(AStore, ADef.Name);
    Exit(False);
  end;
  if not AStore.SetToolDir(ADef.Name, LTools) then
  begin
    AErr := 'mcp start "' + ADef.Name + '": tool directory rejected';
    NoteStartFailure(AStore, ADef.Name);
    Exit(False);
  end;
  AStore.MarkServer(ADef.Name, mssAlive);
  Result := True;
end;

function SameSpawn(const A, B: TMcpServerDef): Boolean;
var
  I: Integer;
begin
  Result := (A.Command = B.Command) and (A.Transport = B.Transport) and
    (Length(A.Args) = Length(B.Args)) and
    (Length(A.Env) = Length(B.Env)) and
    (Length(A.Allowlist) = Length(B.Allowlist));
  if not Result then
    Exit;
  for I := 0 to High(A.Args) do
    if A.Args[I] <> B.Args[I] then
      Exit(False);
  for I := 0 to High(A.Env) do
    if A.Env[I] <> B.Env[I] then
      Exit(False);
  for I := 0 to High(A.Allowlist) do
    if A.Allowlist[I] <> B.Allowlist[I] then
      Exit(False);
end;

function McpApplyServers(AStore: TMcpStore; const ADefs: TMcpConfigDefArray;
  ATimeoutMs: Int64; ACancel: ICancellationToken;
  out AReports: TMcpRuntimeReportArray): Integer;
var
  I, N: Integer;
  LErr: string;
  LOk: Boolean;
begin
  Result := 0;
  AReports := nil;
  if AStore = nil then
    Exit;
  N := 0;
  for I := 0 to High(ADefs) do
  begin
    LErr := '';
    LOk := McpStartServer(AStore, ADefs[I], ATimeoutMs, ACancel, LErr);
    if LOk then
      Inc(Result);
    SetLength(AReports, N + 1);
    AReports[N].Name := ADefs[I].Name;
    AReports[N].Ok := LOk;
    AReports[N].Error := LErr;
    Inc(N);
  end;
end;

function McpApplyConfig(AStore: TMcpStore; const AJson: string;
  ATimeoutMs: Int64; ACancel: ICancellationToken; out AErr: string;
  out AReports: TMcpRuntimeReportArray): Boolean;
var
  LText: string;
  LDefs: TMcpConfigDefArray;
  LExisting: TMcpServerDefArray;
  LDesired: TMcpConfigDefArray;
  I, J, N: Integer;
  LFound, LOk: Boolean;
  LErr: string;
  LOld: TMcpServerDef;
begin
  AErr := '';
  AReports := nil;
  LText := Trim(AJson);
  if LText = '' then
    Exit(True);
  if AStore = nil then
  begin
    AErr := 'mcp config: store is nil';
    Exit(False);
  end;
  if not McpParseServers(LText, LDefs, AErr) then
    Exit(False);
  LExisting := AStore.ListServers;
  { 1) 移除配置中不存在的 server（关闭连接 + 移除 store 记录）。 }
  for I := 0 to High(LExisting) do
  begin
    LFound := False;
    for J := 0 to High(LDefs) do
      if LDefs[J].Name = LExisting[I].Name then
      begin
        LFound := True;
        Break;
      end;
    if not LFound then
    begin
      try
        McpWireClose(LExisting[I].Name);
      except
      end;
      AStore.ForgetServer(LExisting[I].Name);
    end;
  end;
  { 2) 启动/保留配置项（相同 spawn + 已连接 + ready 即复用）。 }
  N := 0;
  for I := 0 to High(LDefs) do
  begin
    LOk := False;
    LErr := '';
    LOld := Default(TMcpServerDef);
    if AStore.GetServer(LDefs[I].Name, LOld) and
      SameSpawn(LOld, McpConfigDefToServerDef(LDefs[I])) and
      McpWireIsConnected(LDefs[I].Name) and AStore.IsReady(LDefs[I].Name) then
      LOk := True
    else
      LOk := McpStartServer(AStore, LDefs[I], ATimeoutMs, ACancel, LErr);
    SetLength(AReports, N + 1);
    AReports[N].Name := LDefs[I].Name;
    AReports[N].Ok := LOk;
    AReports[N].Error := LErr;
    Inc(N);
  end;
  Result := True;
end;

function McpSupervise(AStore: TMcpStore; ANowMs: Int64): Integer;
var
  LServers: TMcpServerDefArray;
  I: Integer;
  LToken: Int64;
  LDef: TMcpConfigDef;
  LErr: string;
  LNow: Int64;
begin
  Result := 0;
  if AStore = nil then
    Exit;
  LNow := ANowMs;
  if LNow <= 0 then
    LNow := Int64(GetTickCount64);
  AStore.PollOnce(LNow);
  LServers := AStore.ListServers;
  for I := 0 to High(LServers) do
  begin
    if LServers[I].Disabled then
      Continue;
    if McpWireIsConnected(LServers[I].Name) and
      AStore.IsReady(LServers[I].Name) then
    begin
      if LServers[I].State <> mssAlive then
        AStore.MarkServer(LServers[I].Name, mssAlive);
      Continue;
    end;
    if AStore.CoolingDown(LServers[I].Name, LNow) then
      Continue;
    if not AStore.TakeSpawnCandidate(LServers[I].Name, LNow, LToken) then
      Continue;
    Inc(Result);
    try
      LDef := McpServerDefToConfigDef(LServers[I]);
      if LDef.Command = '' then
      begin
        AStore.NoteUnreachable(LServers[I].Name, LNow);
        Continue;
      end;
      if not McpStartServer(AStore, LDef, kMcpStartupTimeoutMs, nil, LErr) then
        AStore.NoteUnreachable(LServers[I].Name, LNow);
    finally
      AStore.ReleaseSpawn(LServers[I].Name, LToken);
    end;
  end;
end;

function McpEnsureConnected(AStore: TMcpStore; const AServer: string;
  ATimeoutMs: Int64; ACancel: ICancellationToken; out AErr: string): Boolean;
var
  LDef: TMcpServerDef;
  LCfg: TMcpConfigDef;
begin
  AErr := '';
  if (AStore = nil) or (AServer = '') then
  begin
    AErr := 'mcp ensure: store/server required';
    Exit(False);
  end;
  if McpWireIsConnected(AServer) and AStore.IsReady(AServer) then
    Exit(True);
  if not AStore.GetServer(AServer, LDef) then
  begin
    AErr := 'mcp ensure: unknown server "' + AServer + '"';
    Exit(False);
  end;
  if AStore.CoolingDown(AServer, Int64(GetTickCount64)) then
  begin
    AErr := 'mcp ensure: server cooling down';
    Exit(False);
  end;
  LCfg := McpServerDefToConfigDef(LDef);
  Result := McpStartServer(AStore, LCfg, ATimeoutMs, ACancel, AErr);
end;

function StateText(AState: TMcpServerState): string;
begin
  case AState of
    mssAlive: Result := 'alive';
    mssDead: Result := 'dead';
  else
    Result := 'unknown';
  end;
end;

function McpStatusLines(AStore: TMcpStore): TStringArray;
var
  LServers: TMcpServerDefArray;
  I: Integer;
  LAllow, LConn, LReady, LTransport: string;
begin
  Result := nil;
  if AStore = nil then
  begin
    SetLength(Result, 1);
    Result[0] := 'no MCP servers configured';
    Exit;
  end;
  LServers := AStore.ListServers;
  if Length(LServers) = 0 then
  begin
    SetLength(Result, 1);
    Result[0] := 'no MCP servers configured';
    Exit;
  end;
  for I := 0 to High(LServers) do
  begin
    if Length(LServers[I].Allowlist) = 0 then
      LAllow := 'all'
    else
      LAllow := IntToStr(Length(LServers[I].Allowlist));
    if McpWireIsConnected(LServers[I].Name) then
      LConn := 'yes'
    else
      LConn := 'no';
    if AStore.IsReady(LServers[I].Name) then
      LReady := 'yes'
    else
      LReady := 'no';
    if LServers[I].Url <> '' then
      LTransport := 'http'
    else if LServers[I].Transport <> '' then
      LTransport := LServers[I].Transport
    else
      LTransport := 'stdio';
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := LServers[I].Name + ' state=' +
      StateText(LServers[I].State) + ' ready=' + LReady +
      ' connected=' + LConn + ' transport=' + LTransport +
      ' tools=' + IntToStr(AStore.ToolCount(LServers[I].Name)) +
      ' allow=' + LAllow + ' command=' + LServers[I].Command;
  end;
end;

function McpStatusJson(AStore: TMcpStore): string;
var
  LServers: TMcpServerDefArray;
  I: Integer;
  B: IJsonBuilder;
begin
  B := JsonBuilder;
  B.BeginArray;
  if AStore <> nil then
  begin
    LServers := AStore.ListServers;
    for I := 0 to High(LServers) do
    begin
      B.BeginObject;
      B.Key('name');
      B.Str(LServers[I].Name);
      B.Key('state');
      B.Str(StateText(LServers[I].State));
      B.Key('ready');
      B.Bool(AStore.IsReady(LServers[I].Name));
      B.Key('connected');
      B.Bool(McpWireIsConnected(LServers[I].Name));
      B.Key('transport');
      if LServers[I].Url <> '' then
        B.Str('http')
      else if LServers[I].Transport <> '' then
        B.Str(LServers[I].Transport)
      else
        B.Str('stdio');
      B.Key('tools');
      B.Int(AStore.ToolCount(LServers[I].Name));
      B.Key('allowlist');
      B.Int(Length(LServers[I].Allowlist));
      B.Key('command');
      B.Str(LServers[I].Command);
      B.EndObject;
    end;
  end;
  B.EndArray;
  Result := B.ToString;
end;

function McpToolLines(AStore: TMcpStore): TStringArray;
var
  LServers: TMcpServerDefArray;
  LTools: TMcpToolInfoArray;
  I, J: Integer;
  LName: string;
begin
  Result := nil;
  if AStore = nil then
  begin
    SetLength(Result, 1);
    Result[0] := 'no MCP tools available';
    Exit;
  end;
  LServers := AStore.ListServers;
  for I := 0 to High(LServers) do
  begin
    LTools := AStore.GetToolDir(LServers[I].Name);
    for J := 0 to High(LTools) do
    begin
      if (LTools[J].Name = '') or (LTools[J].Name = 'call') then
        Continue;
      if not AStore.ToolAllowed(LServers[I].Name, LTools[J].Name) then
        Continue;
      if AStore.IsDisabled(LServers[I].Name, LTools[J].Name) then
        Continue;
      LName := code888.tools.mcp.store.McpToolName(LServers[I].Name,
        LTools[J].Name);
      if LName = '' then
        Continue;
      if LTools[J].Description <> '' then
        LName := LName + '  ' + LTools[J].Description;
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := LName;
    end;
  end;
  if Length(Result) = 0 then
  begin
    SetLength(Result, 1);
    Result[0] := 'no MCP tools available';
  end;
end;

function McpToolsJson(AStore: TMcpStore): string;
var
  LServers: TMcpServerDefArray;
  LTools: TMcpToolInfoArray;
  I, J: Integer;
  LName: string;
  B: IJsonBuilder;
begin
  B := JsonBuilder;
  B.BeginArray;
  if AStore <> nil then
  begin
    LServers := AStore.ListServers;
    for I := 0 to High(LServers) do
    begin
      LTools := AStore.GetToolDir(LServers[I].Name);
      for J := 0 to High(LTools) do
      begin
        if (LTools[J].Name = '') or (LTools[J].Name = 'call') then
          Continue;
        if not AStore.ToolAllowed(LServers[I].Name, LTools[J].Name) then
          Continue;
        if AStore.IsDisabled(LServers[I].Name, LTools[J].Name) then
          Continue;
        LName := code888.tools.mcp.store.McpToolName(LServers[I].Name,
          LTools[J].Name);
        if LName = '' then
          Continue;
        B.BeginObject;
        B.Key('server');
        B.Str(LServers[I].Name);
        B.Key('tool');
        B.Str(LTools[J].Name);
        B.Key('name');
        B.Str(LName);
        B.Key('description');
        B.Str(LTools[J].Description);
        B.EndObject;
      end;
    end;
  end;
  B.EndArray;
  Result := B.ToString;
end;

end.
