unit code888.cli;
{**
 * CLI（D22 / D23）：version/help + 会话旗标 -r/--resume、-c/--continue。
 * 落盘只经 session.LoadSession / FindRecent；不手写 jsonl。
 * 禁止 uses FPC SysUtils。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.path,
  code888.version,
  code888.session,
  code888.protocol,
  code888.config,
  code888.provider,
  code888.provider.fake,
  code888.runtime,
  code888.tools,
  code888.workspace.permission,
  code888.server.rpc,
  code888.server.transport,
  code888.server.agent,
  code888.server.gate,
  code888.server.daemon,
  code888.tui.launch,
  code888.tui.theme,
  nextpas.core.platform.console;

type
  TCliCommand = (
    ccNone,
    ccVersion,
    ccTui,
    ccHelp,
    ccAnalyze,
    ccServerLsp,
    ccServerDaemon,
    ccResume,
    ccContinue,
    ccSessionId,   { -s id：有则载，无则建 }
    ccUnknown
  );

  TCliStringArray = array of string;

  TCliSessionMode = (
    csmNone,
    csmContinue,   { -c：FindRecent + Load }
    csmResume,     { -r id：仅已存在 }
    csmSessionId   { -s id：有则载无则建 }
  );

{ M9 S4: cli 已知配置键 schema（值校验：类型/范围/枚举） }
function BuildCliConfigSchema: TConfigSchema;

function RunCli(const Args: array of string): Integer;
procedure PrintHelp;
function ParseCliCommand(const Args: array of string; out Cmd: TCliCommand;
  out Rest: TCliStringArray; out SessMode: TCliSessionMode;
  out SessId: string): Integer;
{ M12 S2: server lsp --stdio }
function RunLspStdioServer: Integer;
{ M12 S11: 端口解析（全数字 → UInt16；非法/越界 → 0）}
function StrToUInt16Safe(const S: string): UInt16;

implementation

{ M9 S4: cli 已知配置键 schema（值校验：类型/范围/枚举） }
function BuildCliConfigSchema: TConfigSchema;
var
  R: TConfigRule;
  Keys: array of string;
  I: Integer;
begin
  { P8: 两遍法——先列全部键，一次 SetLength 分配，避免逐条扩容 }
  Keys := TStringArray.Create(
    'agent.max_rounds', 'agent.token_budget', 'agent.tool_budget',
    'agent.compaction_budget', 'provider.retry_max',
    'provider.retry_initial_delay_ms', 'provider.retry_max_delay_ms');
  SetLength(Result, Length(Keys));
  for I := 0 to High(Keys) do
  begin
    R := SchemaRule(Keys[I], cvInt);
    R.Min := 0;
    if Keys[I] = 'agent.max_rounds' then
    begin
      R.Min := 1;
      R.Max := 1000;
    end;
    Result[I] := R;
  end;
end;

procedure PrintHelp;
begin
  WriteLn('Usage: code888 [session-flags] <command> [options]');
  WriteLn;
  WriteLn('Session flags (D23, mutually exclusive):');
  WriteLn('  -r, --resume <id>   Load existing session; missing → exit 1; corrupt → 2');
  WriteLn('  -c, --continue      Resume most recent under workspace-key; empty → 1; corrupt → 2');
  WriteLn('  -s, --session-id <id>  Load existing or create id under workspace-key');
  WriteLn;
  WriteLn('Commands:');
  WriteLn('  version          Print version and exit');
  WriteLn('  help, --help     Show this help');
  WriteLn('  analyze <prompt…>  Run a single analysis turn (uses session store)');
  WriteLn('  server lsp       LSP server over stdio (--stdio)');
  WriteLn('  server daemon    TCP JSON-RPC daemon (--addr [--port])');
  WriteLn;
  WriteLn('Exit codes: 0 ok | 1 usage/missing resume | 2 runtime/corrupt/unimplemented | 3 config error');
end;

{ P9: 会话旗标三分支（-r/-c/-s）收敛——冲突检查 + 带值旗标消费统一路径。
  AHasValue=False（-c）：仅冲突检查。返回 False = 非法（调用方置 Result=1）。 }
function SetSessionMode(const AMode: TCliSessionMode; const AValue: string;
  const AHasValue: Boolean; var ACurMode: TCliSessionMode; var ASessId: string): Boolean;
begin
  Result := False;
  if ACurMode <> csmNone then
    Exit;
  if AHasValue then
  begin
    if AValue = '' then
      Exit;
    ASessId := AValue;
  end;
  ACurMode := AMode;
  Result := True;
end;

function ParseCliCommand(const Args: array of string; out Cmd: TCliCommand;
  out Rest: TCliStringArray; out SessMode: TCliSessionMode;
  out SessId: string): Integer;
var
  I, N: Integer;
  A: string;
  Positional: TCliStringArray;
  PCount: Integer;
begin
  Cmd := ccNone;
  SetLength(Rest, 0);
  SessMode := csmNone;
  SessId := '';
  Result := 0;
  SetLength(Positional, 0);
  PCount := 0;

  I := 0;
  while I <= High(Args) do
  begin
    A := Args[I];
    if (A = '-r') or (A = '--resume') then
    begin
      if I >= High(Args) then
      begin
        Result := 1;
        Exit;
      end;
      Inc(I);
      if not SetSessionMode(csmResume, Args[I], True, SessMode, SessId) then
      begin
        Result := 1;
        Exit;
      end;
    end
    else if (A = '-c') or (A = '--continue') then
    begin
      if not SetSessionMode(csmContinue, '', False, SessMode, SessId) then
      begin
        Result := 1;
        Exit;
      end;
    end
    else if (A = '-s') or (A = '--session-id') then
    begin
      if I >= High(Args) then
      begin
        Result := 1;
        Exit;
      end;
      Inc(I);
      if not SetSessionMode(csmSessionId, Args[I], True, SessMode, SessId) then
      begin
        Result := 1;
        Exit;
      end;
    end
    else
    begin
      SetLength(Positional, PCount + 1);
      Positional[PCount] := A;
      Inc(PCount);
    end;
    Inc(I);
  end;

  if PCount = 0 then
  begin
    if SessMode = csmResume then
    begin
      Cmd := ccResume;
      Exit;
    end;
    if SessMode = csmContinue then
    begin
      Cmd := ccContinue;
      Exit;
    end;
    if SessMode = csmSessionId then
    begin
      Cmd := ccSessionId;
      Exit;
    end;
    Cmd := ccHelp;
    Exit;
  end;

  A := Positional[0];
  if (A = 'version') or (A = '--version') or (A = '-V') then
  begin
    Cmd := ccVersion;
    Exit;
  end;
  if A = 'tui' then
  begin
    Cmd := ccTui;
    Exit;
  end;
  if (A = 'help') or (A = '--help') or (A = '-h') then
  begin
    Cmd := ccHelp;
    Exit;
  end;
  if A = 'analyze' then
  begin
    Cmd := ccAnalyze;
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;
  if A = 'server' then
  begin
    if (PCount >= 2) and (Positional[1] = 'lsp') then
    begin
      Cmd := ccServerLsp;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    if (PCount >= 2) and (Positional[1] = 'daemon') then
    begin
      Cmd := ccServerDaemon;
      N := PCount - 2;
      SetLength(Rest, N);
      for I := 2 to PCount - 1 do
        Rest[I - 2] := Positional[I];
      Exit;
    end;
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;

  { bare -r/-c/-s already handled; unknown positional with session flag → usage }
  if (SessMode = csmResume) or (SessMode = csmContinue) or
    (SessMode = csmSessionId) then
  begin
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;

  Cmd := ccUnknown;
  Result := 1;
end;

function RunCli(const Args: array of string): Integer;
var
  Cmd: TCliCommand;
  Rest: TCliStringArray;
  ParseRc: Integer;
  SessMode: TCliSessionMode;
  SessId: string;
  Home, WKey, Recent: string;
  Sess: TSession;
  Cfg: TConfig;
  CfgArgs: array of string;
  I, J: Integer;
  A: string;
  UserCfg, ProjCfg: string;
  Discovered: TCliStringArray;
  { M9 S4: 值校验结果 }
  Err: TStringArray;
  { M11: analyze 真跑 }
  Prompt: string;
  ToolsWanted: Boolean;
  { M12 S2: server lsp 传输旗标 }
  LspStdio: Boolean;
  { M12 S11: server daemon 参数 }
  DAddr: string;
  DPort: UInt16;
  Prov: TLLMProvider;
  Rt: TRuntime;
  Msg: TMessage;
  K: Integer;
begin
  { M11: --config <path> / --tools 任意位置提取；重复/缺值 → usage 1 }
  Cfg := nil;
  ToolsWanted := False;
  LspStdio := False;
  SetLength(CfgArgs, 0);
  I := 0;
  while I <= High(Args) do
  begin
    A := Args[I];
    if A = '--tools' then
      ToolsWanted := True
    else if A = '--stdio' then
      LspStdio := True
    else if A = '--config' then
    begin
      if Cfg <> nil then
      begin
        WriteLn(StdErr, 'error: duplicate --config');
        Exit(1);
      end;
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --config requires a path');
        Exit(1);
      end;
      Inc(I);
      try
        Cfg := TConfig.Create(Args[I]);
      except
        on E: EConfigError do
        begin
          WriteLn(StdErr, 'error: config: ', E.Message);
          Exit(3);
        end;
      end;
    end
    else
    begin
      J := Length(CfgArgs);
      SetLength(CfgArgs, J + 1);
      CfgArgs[J] := A;
    end;
    Inc(I);
  end;

  { M9 S3: 无 --config 时自动发现 用户级 + 项目级；显式 --config 仍最高优先 }
  if Cfg = nil then
  begin
    UserCfg := PathJoinN([Code888Home, 'config.toml']);
    ProjCfg := PathJoinN([GetCwd, '.code888', 'config.toml']);
    Discovered := DiscoverConfigLayers([UserCfg, ProjCfg]);
    if Length(Discovered) > 0 then
    begin
      try
        Cfg := TConfig.Create(Discovered);
      except
        on E: EConfigError do
        begin
          WriteLn(StdErr, 'error: config: ', E.Message);
          Exit(3);
        end;
      end;
    end;
  end;

  { M9 S4: 值校验——已知键 schema；坏值/越界 → 退出码 3 + 明细 }
  if Cfg <> nil then
  begin
    Err := Cfg.Validate(BuildCliConfigSchema);
    if Length(Err) > 0 then
    begin
      for I := 0 to High(Err) do
        WriteLn(StdErr, 'error: config: ', Err[I]);
      Exit(3);
    end;
  end;

  ParseRc := ParseCliCommand(CfgArgs, Cmd, Rest, SessMode, SessId);
  { M11 本刀职责=加载校验；校验后即释放（值消费留后续刀） }
  Cfg.Free;
  if ParseRc <> 0 then
  begin
    WriteLn(StdErr, 'error: unknown or invalid command / session flags');
    PrintHelp;
    Exit(1);
  end;

  case Cmd of
    ccNone, ccHelp:
      begin
        PrintHelp;
        Exit(0);
      end;
    ccVersion:
      begin
        WriteLn(Code888VersionLine);
        Exit(0);
      end;
    ccTui:
      begin
        { M13 S23: 真终端主循环入口（装配见 code888.tui.launch） }
        Exit(LaunchTui(ttGrokNight));
      end;
    ccResume:
      begin
        Home := Code888Home;
        { 跨 workspace 扫描 id，不依赖 cwd 猜对分桶 }
        try
          Sess := LoadSessionById(Home, SessId);
        except
          on E: ESessionNotFound do
          begin
            WriteLn(StdErr, 'error: session not found: ', SessId);
            Exit(1);
          end;
          on E: ESessionCorrupt do
          begin
            WriteLn(StdErr, 'error: session corrupt: ', E.Message);
            Exit(2);
          end;
        end;
        try
          WriteLn('resumed ', Sess.Id, ' messages=', Sess.MessageCount,
            ' events=', Sess.EventCount);
          Exit(0);
        finally
          Sess.Free;
        end;
      end;
    ccContinue:
      begin
        { D23 -c：当前逻辑根（Phase1 用 GetCwd）下 FindRecent → Load }
        Home := Code888Home;
        WKey := EncodeWorkspaceKey(GetCwd);
        Recent := FindRecentSessionId(Home, WKey);
        if Recent = '' then
        begin
          WriteLn(StdErr, 'error: no recent session under workspace');
          Exit(1);
        end;
        try
          Sess := LoadSession(Home, WKey, Recent);
        except
          on E: ESessionNotFound do
          begin
            WriteLn(StdErr, 'error: session not found: ', Recent);
            Exit(1);
          end;
          on E: ESessionCorrupt do
          begin
            WriteLn(StdErr, 'error: session corrupt: ', E.Message);
            Exit(2);
          end;
        end;
        try
          WriteLn('continued ', Sess.Id, ' messages=', Sess.MessageCount,
            ' events=', Sess.EventCount);
          Exit(0);
        finally
          Sess.Free;
        end;
      end;
    ccSessionId:
      begin
        { D23 -s：workspace-key 下有则 Load，无则 Create；坏 → 2 }
        Home := Code888Home;
        WKey := EncodeWorkspaceKey(GetCwd);
        try
          Sess := OpenOrCreateSession(Home, GetCwd, SessId);
        except
          on E: ESessionCorrupt do
          begin
            WriteLn(StdErr, 'error: session corrupt: ', E.Message);
            Exit(2);
          end;
          on E: ESessionError do
          begin
            WriteLn(StdErr, 'error: session: ', E.Message);
            Exit(1);
          end;
        end;
        try
          WriteLn('session ', Sess.Id, ' messages=', Sess.MessageCount,
            ' events=', Sess.EventCount, ' dir=', Sess.PersistDir);
          Exit(0);
        finally
          Sess.Free;
        end;
      end;
    ccAnalyze:
      begin
        { M11: analyze <prompt...> 一次性非交互执行（codex exec / opencode run 模式） }
        if Length(Rest) = 0 then
        begin
          WriteLn(StdErr, 'error: analyze requires a prompt');
          Exit(1);
        end;
        Prompt := '';
        for K := 0 to High(Rest) do
        begin
          if K > 0 then
            Prompt := Prompt + ' ';
          Prompt := Prompt + Rest[K];
        end;
        Home := Code888Home;
        WKey := EncodeWorkspaceKey(GetCwd);
        try
          Sess := OpenOrCreateSession(Home, GetCwd, 'cli-analyze');
        except
          on E: ESessionCorrupt do
          begin
            WriteLn(StdErr, 'error: session corrupt: ', E.Message);
            Exit(2);
          end;
          on E: ESessionError do
          begin
            WriteLn(StdErr, 'error: session: ', E.Message);
            Exit(1);
          end;
        end;
        { provider：注册表有则用；空表 fake 兜底（零网络默认） }
        Prov := nil;
        try
          Prov := ResolveProvider('fake');
        except
          on E: EInvalidArgument do
          begin
            EnsureFakeRegistered('fake-reply');
            Prov := ResolveProvider('fake');
          end;
        end;
        Rt := TRuntime.Create;
        try
          Rt.BindSession(Sess, False);
          Rt.SetProvider(Prov);
          if ToolsWanted then
          begin
            { M11 S2: --tools 装配内置工具 + M4 默认权限上下文 }
            RegisterPhase3Tools;
            Rt.SetTools(ListToolSpecs);
            Rt.SetPermissionContext(DefaultPermissionContext);
          end
          else
            Rt.SetTools([]);
          try
            Rt.RunTurnText(Prompt);
            { 打印最后一条 assistant 消息文本 }
            if Sess.MessageCount > 0 then
            begin
              Msg := Sess.GetMessage(Sess.MessageCount - 1);
              for K := 0 to High(Msg.Parts) do
                if (Msg.Parts[K].Kind = pkText) then
                  WriteLn(Msg.Parts[K].Text);
            end;
            Exit(0);
          except
            on E: ERuntimeError do
            begin
              WriteLn(StdErr, 'error: turn failed: ', E.Message);
              Exit(1);
            end;
          end;
        finally
          Rt.Free;
          Sess.Free;
        end;
      end;
    ccServerLsp:
      begin
        { M12 S2: stdio 必达路径；daemon 为独立子命令 `server daemon`（M12 S11） }
        if not LspStdio then
        begin
          WriteLn(StdErr, 'error: server lsp requires --stdio (use `server daemon` for TCP)');
          Exit(1);
        end;
        Exit(RunLspStdioServer);
      end;
    ccServerDaemon:
      begin
        { M12 S11: TCP daemon——--addr 默认 127.0.0.1；--port 默认 0（系统分配）}
        DAddr := '127.0.0.1';
        DPort := 0;
        I := 0;
        while I < Length(Rest) do
        begin
          if Rest[I] = '--addr' then
          begin
            if I + 1 >= Length(Rest) then
            begin
              WriteLn(StdErr, 'error: server daemon --addr requires a value');
              Exit(1);
            end;
            Inc(I);
            DAddr := Rest[I];
          end
          else if Rest[I] = '--port' then
          begin
            if I + 1 >= Length(Rest) then
            begin
              WriteLn(StdErr, 'error: server daemon --port requires a value');
              Exit(1);
            end;
            Inc(I);
            DPort := StrToUInt16Safe(Rest[I]);
            if DPort = 0 then
            begin
              WriteLn(StdErr, 'error: server daemon --port invalid');
              Exit(1);
            end;
          end
          else
          begin
            WriteLn(StdErr, 'error: server daemon unknown option: ' + Rest[I]);
            Exit(1);
          end;
          Inc(I);
        end;
        RunAgentDaemon(Code888Home, DAddr, DPort);
        Result := 0;
      end;
    ccUnknown:
      begin
        WriteLn(StdErr, 'error: unknown command');
        Exit(1);
      end;
  end;
  Result := 1;
end;

{ ── M12 S2: server lsp --stdio ─────────────────────────────────────────── }

{ 端口解析：全数字 → UInt16；非法/越界 → 0 }
function StrToUInt16Safe(const S: string): UInt16;
var
  I, V: Integer;
begin
  Result := 0;
  if S = '' then
    Exit;
  V := 0;
  for I := 1 to Length(S) do
  begin
    if (S[I] < '0') or (S[I] > '9') then
      Exit;
    V := V * 10 + (Ord(S[I]) - Ord('0'));
    if V > 65535 then
      Exit;
  end;
  Result := UInt16(V);
end;

{ 产品传输：fd 0 / fd 1 }
function CliStdinRead(var ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := SizeUInt(platform_console_read(0, @ABuf, Integer(ACount)));
  if Result = SizeUInt(Int32(-1)) then
    Result := 0;
end;

function CliStdoutWrite(const ABuf; const ACount: SizeUInt): SizeUInt;
begin
  Result := SizeUInt(platform_console_write(1, @ABuf, Integer(ACount)));
  if Result = SizeUInt(Int32(-1)) then
    Result := 0;
end;

function RunLspStdioServer: Integer;
var
  Server: TAgentServer;
  Gates: TSessionGateTable;
begin
  { M12 S3: code888/* 方法 + 标准 LSP 生命周期。
    M12 S13: 进程级门闩表（stdio 单服务器也统一语义） }
  Gates := TSessionGateTable.Create;
  Server := TAgentServer.Create(Code888Home, @CliStdoutWrite, Gates);
  try
    RunJsonRpcLoop(MakeJsonRpcIo(@CliStdinRead, @CliStdoutWrite),
      @AgentHandlerProc, Server);
  finally
    Server.Free;
    Gates.Free;
  end;
  Result := 0;
end;

end.
