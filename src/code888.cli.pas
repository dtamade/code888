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
  nextpas.core.errors,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.process.sandbox,
  nextpas.core.git,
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
  code888.server.auth,
  code888.server.schema,
  code888.workspace,
  code888.workspace.git,
  code888.workspace.worktree.store,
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
    ccServerSchema,   { M12 后置刀: server schema [--out file] }
    ccResume,
    ccContinue,
    ccSessionId,   { -s id：有则载，无则建 }
    ccDoctor,      { M11: 环境自检 }
    ccCompletion,  { M11: shell 补全生成 }
    ccSessionList,  { D19: session list——当前 workspace 会话列表（含绑定缓存） }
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
{ M11 S2/D-Deep7: 组装 analyze 权限上下文——默认基线 + --allow/--deny 覆写 +
  permission.profile 档位 + config 白名单键（tools.exec_allowlist /
  tools.net_allowed_domains）；纯数据无 IO，可单测。 }
function BuildAnalyzePermissionContext(const AAllowCls, ADenyCls: TPClassSet;
  const AProfile: TPermissionProfile; const ACfg: TConfig): TPermissionContext;
{ D19: session list 纯格式化——plain 多行文本（含 bound_worktree_id）}
function SessionMetaToPlain(const AList: TSessionMetaArray): string;
{ D19: session list 纯格式化——JSON 裸数组（逐条复用 session.MetaToJSON，
  零新 codec）；items 封装由输出层决定（cli 对齐 doctor 的 {"items":[...]}）}
function SessionMetaToJSON(const AList: TSessionMetaArray): string;
{ M7×D19 恢复语义闭环（刀 1+2）：会话 → 工作树恢复装配。
  成功 → Ws 就绪（wsBoundMain；绑定存在且存活 → wsBoundWorktree + 逻辑根=托管树），
  调用方负责 Free；ANote = 成功路径附注（绑定失效降级等，可为空）；
  失败 → False + AError（root 空 / 非 git / git 打开失败）——不改变会话本身。 }
function RestoreSessionWorkspace(const Sess: TSession; out Ws: TWorkspace;
  out AError, ANote: string): Boolean;
{ M12 S2: server lsp --stdio }
function RunLspStdioServer: Integer;
{ M12 S11: 端口解析（全数字 → UInt16；非法/越界 → 0）}
function StrToUInt16Safe(const S: string): UInt16;

implementation

type
  TDiagItem = record
    Name: string;
    Detail: string;
    Ok: Boolean;
    Severe: Boolean;  { 严重项：fail 时驱动退出码 4；非严重项仅提示 }
  end;

{ M12 后置刀: 回环地址判定（IPv4/IPv6 字面量 + localhost；鉴权豁免依据）}
function IsLoopbackAddress(const AAddr: string): Boolean;
begin
  Result := (AAddr = '127.0.0.1') or (AAddr = 'localhost') or (AAddr = '::1');
end;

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
    'provider.retry_initial_delay_ms', 'provider.retry_max_delay_ms',
    'permission.profile', 'tools.exec_timeout_ms',
    'tools.exec_allowlist', 'tools.net_allowed_domains',
    'tools.sandbox', 'tools.sandbox_writable');
  SetLength(Result, Length(Keys));
  for I := 0 to High(Keys) do
  begin
    if Keys[I] = 'permission.profile' then
    begin
      { D-Deep7: 档位枚举校验；坏值 → 退出码 3（CLI 层提前拦截，
        模块级 ParsePermissionProfile 仍 fail-closed 兜底） }
      R := SchemaRule(Keys[I], cvStr);
      SetLength(R.Enum, 3);
      R.Enum[0] := 'read-only';
      R.Enum[1] := 'workspace';
      R.Enum[2] := 'full-access';
    end
    else if Keys[I] = 'tools.sandbox' then
    begin
      { D29: Exec OS 沙箱档位（缺省 none=不包装；bwrap 需环境可用，校验见后）。
        enum 值经 runtime SandboxModeToStr 单点生成，档位名只在 runtime 出现一次 }
      R := SchemaRule(Keys[I], cvStr);
      SetLength(R.Enum, 2);
      R.Enum[0] := SandboxModeToStr(sbmNone);
      R.Enum[1] := SandboxModeToStr(sbmBwrap);
    end
    else if Keys[I] = 'tools.sandbox_writable' then
    begin
      { D29: 沙箱可写挂载（宿主路径[=沙箱路径]；空=仅逻辑根） }
      R := SchemaRule(Keys[I], cvStrArray);
    end
    else if Keys[I] = 'tools.exec_timeout_ms' then
    begin
      { S12: Exec 单次执行超时（毫秒；0=core 默认） }
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
      R.Max := 3600000;
    end
    else if (Keys[I] = 'tools.exec_allowlist') or
            (Keys[I] = 'tools.net_allowed_domains') then
    begin
      { S12: config 白名单键通道——Exec 命令主名 / Net 域名数组 }
      R := SchemaRule(Keys[I], cvStrArray);
    end
    else
    begin
      R := SchemaRule(Keys[I], cvInt);
      R.Min := 0;
      if Keys[I] = 'agent.max_rounds' then
      begin
        R.Min := 1;
        R.Max := 1000;
      end;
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
  WriteLn('  doctor           Environment self-check (--format json)');
  WriteLn('  session list     List sessions under the current workspace');
  WriteLn('  completion <shell>  Generate shell completion (bash|zsh)');
  WriteLn('  server lsp       LSP server over stdio (--stdio)');
  WriteLn('  server daemon    TCP JSON-RPC daemon (--addr [--port] [--uds <path>]);');
  WriteLn('                   auth: CODE888_SERVER_PASSWORD / home server.auth (0600)');
  WriteLn('  server schema    Print server JSON-RPC schema (--out <file>)');
  WriteLn;
  WriteLn('Options:');
  WriteLn('  --format plain|json|jsonl  Output format (analyze/doctor/session list)');
  WriteLn('  --allow/--deny <class>     Permission class override (read|write|exec|net|meta|pure)');
  WriteLn;
  WriteLn('Exit codes: 0 ok | 1 usage/missing resume | 2 runtime/corrupt/unimplemented | 3 config error | 4 doctor env problem | 5 completion unsupported');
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

function BuildAnalyzePermissionContext(const AAllowCls, ADenyCls: TPClassSet;
  const AProfile: TPermissionProfile; const ACfg: TConfig): TPermissionContext;
begin
  { 默认基线 + profile + config 白名单键由 runtime 工厂单点提供；
     --allow/--deny 覆写是 cli 旗标概念，在此叠加 }
  Result := BuildDefaultPermissionContext(AProfile, ACfg);
  Result.AllowClasses := AAllowCls;
  Result.DenyClasses := ADenyCls;
end;

function SessionMetaToPlain(const AList: TSessionMetaArray): string;
var
  I: Integer;
  LBind: string;
begin
  Result := '';
  for I := 0 to High(AList) do
  begin
    if I > 0 then
      Result := Result + #10;
    LBind := AList[I].BoundWorktreeId;
    if LBind = '' then
      LBind := '-';
    Result := Result + AList[I].Id + '  ' + AList[I].UpdatedAt +
      '  msgs=' + IntToStr(AList[I].MessageCount) +
      '  events=' + IntToStr(AList[I].EventCount) +
      '  bound=' + LBind;
    if AList[I].Title <> '' then
      Result := Result + '  ' + AList[I].Title;
  end;
end;

function SessionMetaToJSON(const AList: TSessionMetaArray): string;
var
  I: Integer;
begin
  Result := '[';
  for I := 0 to High(AList) do
  begin
    if I > 0 then
      Result := Result + ',';
    { 逐条复用 session.MetaToJSON（含 bound_worktree_id；单条 codec 唯一实现） }
    Result := Result + MetaToJSON(AList[I]);
  end;
  Result := Result + ']';
end;

{ M7×D19 恢复语义闭环（刀 1）：OpenRepository 适配为 TAttachFunc 形状——
  TAttachFunc 无异常通道；成功 → Root=打开路径，EGitError → Error 串。
  依赖方向：适配放 cli（L1 最外层），workspace.git（L3 子层）不反向 uses workspace。 }
function AttachFuncOpenRepository(const APath: string; out ARoot: string;
  out AError: string): Boolean;
begin
  try
    OpenRepository(APath);
    ARoot := APath;
    Result := True;
  except
    on E: EGitError do
    begin
      AError := E.Message;
      Result := False;
    end;
  end;
end;

function RestoreSessionWorkspace(const Sess: TSession; out Ws: TWorkspace;
  out AError, ANote: string): Boolean;
var
  Store: TWorktreeStore;
  Entry: TWorktreeEntry;
  Cmd: TWorkspaceCommand;
  Ev: TWorkspaceEvent;
begin
  Result := False;
  Ws := nil;
  ANote := '';
  { 决策 A（resume-closure-draft §4）：主仓根来源 = Session.Root（meta.root 已填回，
    刀 0 摸底确认）；root 空（旧 meta 无逻辑根）→ 明确报错，不猜 cwd }
  if Sess.Root = '' then
  begin
    AError := 'session has no logical root (old metadata?)';
    Exit;
  end;
  Ws := TWorkspace.Create(nil, @AttachFuncOpenRepository);
  Cmd := Default(TWorkspaceCommand);
  Cmd.Op := woAttach;
  Cmd.Path := Sess.Root;
  if not Ws.Dispatch(Cmd) then
  begin
    AError := 'attach failed';
    while Ws.PopEvent(Ev) do
      if Ev.Kind = wekWorktreeOpFailed then
        AError := Ev.OpName + ': ' + Ev.Error;
    Ws.Free;
    Ws := nil;
    Exit;
  end;
  { 决策 B（刀 2）：绑定恢复——注册表（<root>/.code888/worktrees.json）只读查询：
    恢复场景不执行 worktree op，不需要完整 lifecycle，Store.Find 即足（对齐 YAGNI）；
    绑定存活 → BindWorktree 注入托管树路径（woBindWorktree 显式 Path 优先，
    M7×D19 刀 2 契约微扩）；失效（已删除/GC）→ 不 bind、保持主仓根，
    note 显式告知不静默 }
  if Sess.BoundWorktreeId <> '' then
  begin
    Store := TWorktreeStore.Create(Sess.Root);
    try
      if Store.Find(Sess.BoundWorktreeId, Entry) then
      begin
        Cmd := Default(TWorkspaceCommand);
        Cmd.Op := woBindWorktree;
        Cmd.TargetId := Entry.Id;
        Cmd.Path := Entry.Path;
        if not Ws.Dispatch(Cmd) or (Ws.State <> wsBoundWorktree) then
        begin
          AError := 'bind failed for bound worktree ' + Entry.Id;
          Ws.Free;
          Ws := nil;
          Exit;
        end;
      end
      else
        ANote := 'bound worktree ' + Sess.BoundWorktreeId +
          ' no longer registered; restored on main root';
    finally
      Store.Free;
    end;
  end;
  Result := True;
end;

{ M7×D19 恢复语义闭环（刀 1+2）：恢复报告——成功打印 attached/bound 行（附绑定失效
  提示）；失败打印 unavailable 行。会话本身已恢复，不改变退出码：尽力恢复 +
  显式告知（对照 opencode workspace-unavailable 显式对话框），
  不 fail-closed 判死旧元数据/非 git 目录下的会话。 }
procedure ReportWorkspaceRestore(const Sess: TSession);
var
  Ws: TWorkspace;
  Err, Note: string;
begin
  if RestoreSessionWorkspace(Sess, Ws, Err, Note) then
  begin
    if Ws.State = wsBoundWorktree then
      WriteLn('workspace: attached ', Ws.Root, ' (', WorktreeStateToStr(Ws.State),
        ') active=', Ws.ActiveWorktree)
    else
      WriteLn('workspace: attached ', Ws.Root, ' (',
        WorktreeStateToStr(Ws.State), ')');
    if Note <> '' then
      WriteLn('workspace: ', Note);
    Ws.Free;
  end
  else
    WriteLn('workspace: unavailable: ', Err);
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
  if A = 'doctor' then
  begin
    Cmd := ccDoctor;
    N := PCount - 1;
    SetLength(Rest, N);
    for I := 1 to PCount - 1 do
      Rest[I - 1] := Positional[I];
    Exit;
  end;
  if A = 'completion' then
  begin
    Cmd := ccCompletion;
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
    if (PCount >= 2) and (Positional[1] = 'schema') then
    begin
      Cmd := ccServerSchema;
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
  if A = 'session' then
  begin
    { D19: session list——当前 workspace-key 会话列表（-c 同桶语义） }
    if (PCount >= 2) and (Positional[1] = 'list') then
    begin
      Cmd := ccSessionList;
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
  { M12 后置刀: UDS 控制面路径 + 鉴权 token }
  DUds: string;
  DToken: string;
  { M12 后置刀: --uds 父目录权限校验 + server schema --out }
  DDir: string;
  DInfo: TFileInfo;
  SchemaOut: string;
  SchemaText: string;
  Prov: TLLMProvider;
  Rt: TRuntime;
  Msg: TMessage;
  K: Integer;
  List: TSessionMetaArray;  { D19: session list 输出 }
  { M11: --format / --allow / --deny }
  Fmt: string;
  AllowCls, DenyCls: TPClassSet;
  PCls: TPermissionClass;
  { D-Deep7: config `permission.profile` 提取值（config 校验后即释放，需先落局部） }
  ProfileParsed: TPermissionProfile;
  Shell: string;
  { M11: doctor 诊断 }
  Diag: array of TDiagItem;
  DCount, DIdx: Integer;
  DKey: string;
  Drc: Integer;
begin
  { M11: --config <path> / --tools / --format / --allow / --deny 任意位置提取 }
  Cfg := nil;
  ToolsWanted := False;
  LspStdio := False;
  Fmt := 'plain';
  AllowCls := [];
  DenyCls := [];
  SetLength(CfgArgs, 0);
  I := 0;
  while I <= High(Args) do
  begin
    A := Args[I];
    if A = '--tools' then
      ToolsWanted := True
    else if A = '--stdio' then
      LspStdio := True
    else if A = '--format' then
    begin
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --format requires a value');
        Exit(1);
      end;
      Inc(I);
      Fmt := Args[I];
      if (Fmt <> 'plain') and (Fmt <> 'json') and (Fmt <> 'jsonl') then
      begin
        WriteLn(StdErr, 'error: --format must be plain|json|jsonl');
        Exit(1);
      end;
    end
    else if A = '--allow' then
    begin
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --allow requires a permission class');
        Exit(1);
      end;
      Inc(I);
      if not TryStrToPermissionClass(Args[I], PCls) then
      begin
        WriteLn(StdErr, 'error: --allow unknown class: ', Args[I]);
        Exit(1);
      end;
      AllowCls := AllowCls + [PCls];
    end
    else if A = '--deny' then
    begin
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --deny requires a permission class');
        Exit(1);
      end;
      Inc(I);
      if not TryStrToPermissionClass(Args[I], PCls) then
      begin
        WriteLn(StdErr, 'error: --deny unknown class: ', Args[I]);
        Exit(1);
      end;
      DenyCls := DenyCls + [PCls];
    end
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

  { M11: 同 class 既 --allow 又 --deny → usage 1（裁决侧 deny 优先，CLI 层提前拒绝） }
  if AllowCls * DenyCls <> [] then
  begin
    WriteLn(StdErr, 'error: --allow/--deny conflict on same permission class');
    Exit(1);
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

  { D-Deep7: `permission.profile` 提前提取——config 在下方即释放，
    装载到权限上下文在 ccAnalyze --tools 分支；缺省未配置 → ppUnspecified
    （提取单点 = runtime.PermissionProfileFromConfig，cli/TUI 共用） }
  ProfileParsed := PermissionProfileFromConfig(Cfg);

  { D29: tools.sandbox=bwrap 但 bwrap 不可用 → 退出码 3（fail-closed，
    不做静默降级直跑——对照 grok 探测失败落 off 的反例否决） }
  if Cfg <> nil then
    if ParseSandboxMode(Cfg.GetStr('tools.sandbox', 'none')) = sbmBwrap then
      if not BwrapAvailable then
      begin
        WriteLn(StdErr, 'error: config: tools.sandbox=bwrap requires bubblewrap ' +
          '(bwrap not found or sandboxing unavailable in this environment)');
        Exit(3);
      end;

  ParseRc := ParseCliCommand(CfgArgs, Cmd, Rest, SessMode, SessId);
  { config 生命周期：ccAnalyze 分支末尾 Free（该分支 Rt.ApplyConfig 消费）；
    其余分支/Exit 路径不 Free（进程退出回收，与校验失败路径一致） }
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
        { M13 S23: 真终端主循环入口（装配见 code888.tui.launch）；
          config 生命周期移交 TUI（长生命周期；LaunchTui 末尾释放），
          TUI 内 ApplyConfig + 工具装配与 cli 对齐（M13 装配一致性） }
        Exit(LaunchTui(ttGrokNight, Cfg));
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
          ReportWorkspaceRestore(Sess);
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
          ReportWorkspaceRestore(Sess);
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
          ReportWorkspaceRestore(Sess);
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
          { S12: config → runtime 全链路（agent.*/provider.*/runtime.*/tools.exec_timeout_ms） }
          if Cfg <> nil then
            Rt.ApplyConfig(Cfg);
          Rt.BindSession(Sess, False);
          Rt.SetProvider(Prov);
          if ToolsWanted then
          begin
            { M11 S2: --tools 装配内置工具 + 权限上下文（BuildAnalyzePermissionContext
              单点组装：默认基线 + allow/deny + profile + 白名单键） }
            Rt.EnablePhase3Tools(
              BuildAnalyzePermissionContext(AllowCls, DenyCls, ProfileParsed, Cfg));
            { D-Deep7: 显式信任档位需确认意图（防误配放开权限）；
              直跑无交互确认渠道，先打警告；交互确认路径留 TUI/server 层 }
            if ProfileParsed in [ppWorkspace, ppFullAccess] then
              WriteLn(StdErr, 'warning: permission.profile=' +
                PermissionProfileToStr(ProfileParsed) +
                '（信任档位已启用：write/meta 免确认）');
          end
          else
            Rt.SetTools([]);
          try
            Rt.RunTurnText(Prompt);
            if Fmt = 'plain' then
            begin
              { 打印最后一条 assistant 消息文本 }
              if Sess.MessageCount > 0 then
              begin
                Msg := Sess.GetMessage(Sess.MessageCount - 1);
                for K := 0 to High(Msg.Parts) do
                  if (Msg.Parts[K].Kind = pkText) then
                    WriteLn(Msg.Parts[K].Text);
              end;
            end
            else
            begin
              { M11: --format json/jsonl 事件流（protocol 编解码；每行可逐条 Decode） }
              if Fmt = 'json' then
                Write('[');
              for K := 0 to Sess.EventCount - 1 do
              begin
                if K > 0 then
                begin
                  if Fmt = 'json' then
                    Write(',')
                  else
                    WriteLn;
                end;
                Write('{"event":', EventToJSON(Sess.GetEvent(K)), '}');
              end;
              if Fmt = 'json' then
                WriteLn(']')
              else
                WriteLn;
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
          Cfg.Free;   { 分支唯一 config 消费点；Error 分支 Exit 前经此释放 }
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
        { M12 S11: TCP daemon——--addr 默认 127.0.0.1；--port 默认 0（系统分配）。
          M12 后置刀: --uds <path> 切 UDS 控制面（Unix）；鉴权 token 由
          ResolveServerToken 解析（env → home/server.auth → 首启生成 0600）。}
        DAddr := '127.0.0.1';
        DPort := 0;
        DUds := '';
        DToken := '';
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
          else if Rest[I] = '--uds' then
          begin
            if I + 1 >= Length(Rest) then
            begin
              WriteLn(StdErr, 'error: server daemon --uds requires a path');
              Exit(1);
            end;
            Inc(I);
            DUds := Rest[I];
          end
          else
          begin
            WriteLn(StdErr, 'error: server daemon unknown option: ' + Rest[I]);
            Exit(1);
          end;
          Inc(I);
        end;
        { 鉴权 token 解析（env → file → 首启生成）；失败 = 配置错误 → 拒启 }
        try
          DToken := ResolveServerToken(Code888Home);
        except
          on E: Exception do
          begin
            WriteLn(StdErr, 'error: server auth: ' + E.Message);
            Exit(1);
          end;
        end;
        { 服务端运行期总有 token（env/文件/首启生成），非回环网络鉴权天然
          成立（客户端须经 code888/auth）；提示 token 来源便于客户端取用。 }
        if (DUds = '') and (not IsLoopbackAddress(DAddr)) then
          WriteLn(StdErr, 'code888 daemon: listening non-loopback ' + DAddr +
            ': auth token in ' + PathJoinN([Code888Home, 'server.auth']));
        { UDS 权限即访问控制（codex 0700 目录语义）：父目录组/他位越权拒绝 }
        if DUds <> '' then
        begin
          DDir := PathDir(DUds);
          if (DDir <> '') and Exists(DDir) and IsDir(DDir) then
          begin
            DInfo := Stat(DDir);
            if (DInfo.Permission and (PermGroupRead or PermGroupWrite or
              PermGroupExec or PermOtherRead or PermOtherWrite or
              PermOtherExec)) <> 0 then
            begin
              WriteLn(StdErr, 'error: server daemon --uds directory must be ' +
                '0700 (chmod 0700 ' + DDir + ')');
              Exit(1);
            end;
          end;
          RunAgentDaemonUds(Code888Home, DUds, DToken);
        end
        else
          RunAgentDaemon(Code888Home, DAddr, DPort, DToken);
        Result := 0;
      end;
    ccServerSchema:
      begin
        { M12 后置刀: server schema [--out file]——输出 server JSON-RPC 面
          schema（默认 stdout；--out 落盘）。静态生成，无运行时反射。 }
        SchemaOut := '';
        I := 0;
        while I < Length(Rest) do
        begin
          if Rest[I] = '--out' then
          begin
            if I + 1 >= Length(Rest) then
            begin
              WriteLn(StdErr, 'error: server schema --out requires a path');
              Exit(1);
            end;
            Inc(I);
            SchemaOut := Rest[I];
          end
          else
          begin
            WriteLn(StdErr, 'error: server schema unknown option: ' + Rest[I]);
            Exit(1);
          end;
          Inc(I);
        end;
        SchemaText := BuildServerSchema;
        if SchemaOut <> '' then
        begin
          WriteFileText(SchemaOut, SchemaText);
          WriteLn('wrote ' + SchemaOut);
        end
        else
          WriteLn(SchemaText);
        Result := 0;
      end;
    ccDoctor:
      begin
        { M11: 环境自检——构建产物 / core 路径 / 密钥存在性 / config 层链；发现问题 → 4 }
        DCount := 0;
        SetLength(Diag, 6);

        { 1. 构建产物（严重：缺失 → 退出 4） }
        DIdx := DCount;
        Inc(DCount);
        Diag[DIdx].Name := 'build binary';
        Diag[DIdx].Ok := FileExists('build/bin/code888');
        Diag[DIdx].Severe := True;
        if not Diag[DIdx].Ok then
          Diag[DIdx].Detail := 'build/bin/code888 not found (run make)';

        { 2. core 路径（构建期信息；运行时不强制） }
        DIdx := DCount;
        Inc(DCount);
        Diag[DIdx].Name := 'core path';
        Diag[DIdx].Ok := GetEnv('NEXTPAS_CORE') <> '';
        if not Diag[DIdx].Ok then
          Diag[DIdx].Detail := 'NEXTPAS_CORE not set (build-time only)';

        { 3. 供应商密钥（仅报存在性，不打印值；fake 默认无需） }
        DIdx := DCount;
        Inc(DCount);
        Diag[DIdx].Name := 'openai key';
        Diag[DIdx].Ok := GetEnv('CODE888_OPENAI_API_KEY') <> '';
        if not Diag[DIdx].Ok then
          Diag[DIdx].Detail := 'CODE888_OPENAI_API_KEY not set (fake provider ok)';
        DIdx := DCount;
        Inc(DCount);
        Diag[DIdx].Name := 'claude key';
        Diag[DIdx].Ok := GetEnv('CODE888_CLAUDE_API_KEY') <> '';
        if not Diag[DIdx].Ok then
          Diag[DIdx].Detail := 'CODE888_CLAUDE_API_KEY not set (fake provider ok)';

        { 4. config 层链：用户级 + 项目级存在性（坏 TOML 由 --config 路径的退出码 3 覆盖） }
        DIdx := DCount;
        Inc(DCount);
        Diag[DIdx].Name := 'user config';
        DKey := PathJoinN([Code888Home, 'config.toml']);
        Diag[DIdx].Ok := FileExists(DKey);
        if not Diag[DIdx].Ok then
          Diag[DIdx].Detail := DKey + ' not found (optional)';
        DIdx := DCount;
        Inc(DCount);
        Diag[DIdx].Name := 'project config';
        DKey := PathJoinN([GetCwd, '.code888', 'config.toml']);
        Diag[DIdx].Ok := FileExists(DKey);
        if not Diag[DIdx].Ok then
          Diag[DIdx].Detail := DKey + ' not found (optional)';

        if Fmt = 'json' then
        begin
          Write('{"items":[');
          for DIdx := 0 to DCount - 1 do
          begin
            if DIdx > 0 then
              Write(',');
            if Diag[DIdx].Ok then
              DKey := 'true'
            else
              DKey := 'false';
            if Diag[DIdx].Severe then
              Write('{"name":"', Diag[DIdx].Name, '","ok":', DKey,
                ',"severe":true,"detail":"', Diag[DIdx].Detail, '"}')
            else
              Write('{"name":"', Diag[DIdx].Name, '","ok":', DKey,
                ',"severe":false,"detail":"', Diag[DIdx].Detail, '"}');
          end;
          WriteLn(']}');
        end
        else
        begin
          for DIdx := 0 to DCount - 1 do
          begin
            if Diag[DIdx].Ok then
              Write('ok:   ', Diag[DIdx].Name)
            else
            begin
              Write('fail: ', Diag[DIdx].Name);
              if Diag[DIdx].Detail <> '' then
                Write(' — ', Diag[DIdx].Detail);
            end;
            WriteLn;
          end;
        end;
        Drc := 0;
        for DIdx := 0 to DCount - 1 do
          if (not Diag[DIdx].Ok) and Diag[DIdx].Severe then
            Inc(Drc);
        if Drc > 0 then
          Exit(4);
        Exit(0);
      end;
    ccCompletion:
      begin
        { M11: shell 补全脚本生成（bash/zsh）；不支持 → 5 }
        if Length(Rest) = 0 then
        begin
          WriteLn(StdErr, 'error: completion requires a shell (bash|zsh)');
          Exit(1);
        end;
        Shell := Rest[0];
        if Shell = 'bash' then
        begin
          WriteLn('_code888_completion() {');
          WriteLn('    local cur="${COMP_WORDS[COMP_CWORD]}"');
          WriteLn('    COMPREPLY=( $(compgen -W "version help analyze session tui server doctor completion');
          WriteLn('        -r -c -s --config --tools --format --allow --deny" -- "$cur") )');
          WriteLn('}');
          WriteLn('complete -F _code888_completion code888');
          Exit(0);
        end;
        if Shell = 'zsh' then
        begin
          WriteLn('#compdef code888');
          WriteLn('_arguments ''1:command:(version help analyze session tui server doctor completion)''');
          Exit(0);
        end;
        WriteLn(StdErr, 'error: completion unsupported shell: ', Shell);
        Exit(5);
      end;
    ccSessionList:
      begin
        { D19: 当前 workspace-key 会话列表（含绑定缓存 bound_worktree_id；
          --format json 对齐 doctor 的 {"items":[...]} 封装；plain 逐行） }
        Home := Code888Home;
        WKey := EncodeWorkspaceKey(GetCwd);
        List := ListSessions(Home, WKey);
        if Fmt = 'json' then
          WriteLn('{"items":', SessionMetaToJSON(List), '}')
        else
          WriteLn(SessionMetaToPlain(List));
        Exit(0);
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
