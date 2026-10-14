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
  code888.tools.mcp.store;

const
  kMcpWireMaxTools = 1000;
  kMcpWireMaxFrameBytes = 8 * 1024 * 1024;
  kMcpWireTruncatedMarker = '[truncated: tool directory exceeds 1000 entries]';

function McpWireClampTimeout(ARequestedMs: Int64): Int64;
function McpWireConnect(AStore: TMcpStore; const AServer, ACommand: string;
  ATimeoutMs: Int64; ACancel: ICancellationToken; out AErr: string): Boolean;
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
  nextpas.core.sync,
  nextpas.core.agent.base,
  nextpas.core.agent.tools.mcp,
  nextpas.core.agent.tools.mcp.transport,
  nextpas.core.process,
  code888.version;

type
  TWireConn = record
    Server: string;
    Channel: IMcpChannel;
    Client: TMcpClient;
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

function McpWireConnect(AStore: TMcpStore; const AServer, ACommand: string;
  ATimeoutMs: Int64; ACancel: ICancellationToken; out AErr: string): Boolean;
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
    SplitCommand(ACommand, Path, Args);
    if Path = '' then
    begin
      AErr := 'mcp wire: empty spawn path';
      Exit(False);
    end;
    Opts := TStdioMcpOptions.New(Path);
    Opts.Args := Args;
    Opts.ReadTimeoutMs := Ms;
    Ch := TStdioMcpChannel.Create(Opts);
  end;
  Cl := TMcpClient.Create(Ch, AServer);
  try
    Cl.Initialize;
  except
    AErr := 'mcp wire: initialize failed';
    Cl.Free;
    Exit(False);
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

function McpWireListTools(AStore: TMcpStore; const AServer: string;
  ATimeoutMs: Int64; ANowMs: Int64; ACancel: ICancellationToken;
  out ATools: TStringArray; out AErr: string): Boolean;
var
  Idx, I: Integer;
  Cl: TMcpClient;
  Defs: TMcpToolDefArray;
begin
  ATools := nil;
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
    Defs := Cl.ListTools;
  except
    AErr := 'mcp wire: list failed';
    Exit(False);
  end;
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

function McpWireCallTool(AStore: TMcpStore; const AServer, ATool,
  AArgsJson: string; ATimeoutMs: Int64; ANowMs: Int64;
  ACancel: ICancellationToken; out AResultJson, AErr: string): Boolean;
var
  Idx: Integer;
  Cl: TMcpClient;
  R: TToolResult;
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
    AErr := 'mcp wire: call failed';
    Exit(False);
  end;
  AResultJson := R.ContentJson;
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
