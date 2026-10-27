unit code888.cli.workflow;

{**
 * cli.workflow — `code888 workflow list|run|status`（T-31 / G-14）。
 *
 * 语义：
 *   - `list`   扫描 `<cwd>/.code888/workflows/*.json`，按 name 升序输出
 *              `name phases=N path`；坏文件输出 `! file invalid: err`（rc 0，
 *              发现面不因单文件坏而失败）；
 *   - `status` 只读推导**最近一次** run（会话缺省 `workflow-<name>`，可
 *              `--session` 覆盖）；无会话/无事件 = `no workflow runs`；
 *   - `run`    要求 `workflow.enabled=true`（关 = 具名 rc 1，零会话/provider
 *              副作用）；规格与 `workflow.max_steps` 先校验（超限 fail-fast，
 *              绝不截断）；一个 phase = 一次 `TRuntime.RunTurnText`，journal
 *              经 `EK_WORKFLOW_JOURNAL` 落会话事件轨。
 *
 * 单源：执行绑定在 `runtime.workflow.exec`，状态行在 `WorkflowStatusLine`，
 * 本单元只做 argv/装配/输出，不复制执行或状态语义。
 *
 * 退出码：0 = 成功/只读完成；1 = 用法/开关/规格/运行失败；2 = 会话 IO/损坏。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.config,
  code888.cli.base;

function CliWorkflowList(const ARest: array of string;
  const Fmt: string): Integer;
function CliWorkflowStatus(const ARest: array of string;
  const Fmt: string): Integer;
function CliWorkflowRun(const ARest: array of string; const Fmt: string;
  const ReqProvider: string; ProvSeen: Boolean; ACfg: TConfig): Integer;

implementation

uses
  nextpas.core.base,
  nextpas.core.errors,
  nextpas.core.fs,
  nextpas.core.json.builder,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.protocol,
  code888.provider.assemble,
  code888.runtime,
  code888.runtime.ops,
  code888.runtime.workflow,
  code888.runtime.workflow.exec,
  code888.runtime.workflow.run,
  code888.runtime.workflow.spec,
  code888.session,
  code888.tools.mcp.store,
  code888.workspace.permission,
  code888.cli.support;

type
  TWorkflowCliOptions = record
    Name: string;
    FilePath: string;
    SessionId: string;
    HasName: Boolean;
    HasFile: Boolean;
    HasSession: Boolean;
  end;

{ 子命令 argv 解析：位置参数至多一个（name），`--file/--session` 带值且可关。
  `--format` 已由 RunCli 全局抽取，不在此列。 }
function ParseWorkflowOptions(const ARest: array of string;
  AAllowFile, AAllowSession: Boolean; out O: TWorkflowCliOptions;
  out AErr: string): Boolean;
var
  I: Integer;
  LArg: string;
begin
  Result := False;
  O := Default(TWorkflowCliOptions);
  AErr := '';
  I := 0;
  while I <= High(ARest) do
  begin
    LArg := ARest[I];
    if (LArg = '--file') or (LArg = '--session') then
    begin
      if (LArg = '--file') and not AAllowFile then
      begin
        AErr := 'unknown option --file';
        Exit;
      end;
      if (LArg = '--session') and not AAllowSession then
      begin
        AErr := 'unknown option --session';
        Exit;
      end;
      if I = High(ARest) then
      begin
        AErr := LArg + ' requires a value';
        Exit;
      end;
      Inc(I);
      if LArg = '--file' then
      begin
        if O.HasFile then
        begin
          AErr := 'duplicate --file';
          Exit;
        end;
        O.FilePath := ARest[I];
        O.HasFile := True;
      end
      else
      begin
        if O.HasSession then
        begin
          AErr := 'duplicate --session';
          Exit;
        end;
        O.SessionId := ARest[I];
        O.HasSession := True;
      end;
    end
    else if (Length(LArg) > 1) and (LArg[1] = '-') then
    begin
      AErr := 'unknown option ' + LArg;
      Exit;
    end
    else
    begin
      if O.HasName then
      begin
        AErr := 'unexpected argument ' + LArg;
        Exit;
      end;
      O.Name := LArg;
      O.HasName := True;
    end;
    Inc(I);
  end;
  Result := True;
end;

function WorkflowSpecsJson(const AInfos: TWorkflowSpecInfoArray): string;
var
  B: IJsonBuilder;
  I: Integer;
begin
  B := JsonBuilder(512);
  B.BeginArray;
  for I := 0 to High(AInfos) do
  begin
    B.BeginObject;
    B.Key('name');
    B.Str(AInfos[I].Name);
    B.Key('path');
    B.Str(AInfos[I].Path);
    B.Key('valid');
    B.Bool(AInfos[I].Valid);
    if AInfos[I].Valid then
    begin
      B.Key('phases');
      B.Int(AInfos[I].PhaseCount);
    end
    else
    begin
      B.Key('error');
      B.Str(AInfos[I].Error);
    end;
    B.EndObject;
  end;
  B.EndArray;
  Result := B.ToString;
end;

function WorkflowStatusJson(const ASt: TWorkflowStatus;
  const ASession: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('session');
  B.Str(ASession);
  B.Key('name');
  B.Str(ASt.Name);
  B.Key('state');
  B.Str(ASt.State);
  B.Key('steps');
  B.Int(ASt.Steps);
  B.Key('phases');
  B.Int(ASt.Phases);
  B.Key('error');
  B.Str(ASt.Error);
  B.EndObject;
  Result := B.ToString;
end;

function WorkflowFmtOk(const ASub, AFmt: string): Boolean;
begin
  Result := (AFmt = 'plain') or (AFmt = 'json');
  if not Result then
    WriteLn(StdErr, 'error: workflow ', ASub,
      ' only supports --format plain|json');
end;

function CliWorkflowList(const ARest: array of string;
  const Fmt: string): Integer;
var
  O: TWorkflowCliOptions;
  LErr: string;
  LInfos: TWorkflowSpecInfoArray;
  I: Integer;
begin
  if not WorkflowFmtOk('list', Fmt) then
    Exit(1);
  if not ParseWorkflowOptions(ARest, False, False, O, LErr) then
  begin
    WriteLn(StdErr, 'error: workflow list: ', LErr);
    Exit(1);
  end;
  if O.HasName then
  begin
    WriteLn(StdErr, 'error: workflow list takes no arguments');
    Exit(1);
  end;
  LInfos := DiscoverWorkflowSpecs(GetCwd);
  if Fmt = 'json' then
  begin
    WriteLn(WorkflowSpecsJson(LInfos));
    Exit(0);
  end;
  if Length(LInfos) = 0 then
  begin
    WriteLn(kWorkflowNoSpecsText);
    Exit(0);
  end;
  for I := 0 to High(LInfos) do
    WriteLn(WorkflowSpecListLine(LInfos[I]));
  Result := 0;
end;

function CliWorkflowStatus(const ARest: array of string;
  const Fmt: string): Integer;
var
  O: TWorkflowCliOptions;
  LErr, LHome, LWKey, LSessId: string;
  LSess: TSession;
  LSt: TWorkflowStatus;
begin
  if not WorkflowFmtOk('status', Fmt) then
    Exit(1);
  if not ParseWorkflowOptions(ARest, False, True, O, LErr) then
  begin
    WriteLn(StdErr, 'error: workflow status: ', LErr);
    Exit(1);
  end;
  if (not O.HasName) and (not O.HasSession) then
  begin
    WriteLn(StdErr, 'error: workflow status requires a name or --session <id>');
    Exit(1);
  end;
  if O.HasName and O.HasSession then
  begin
    WriteLn(StdErr, 'error: workflow status takes a name or --session <id>, not both');
    Exit(1);
  end;
  if O.HasSession then
  begin
    if not IsValidSessionId(O.SessionId) then
    begin
      WriteLn(StdErr, 'error: workflow status: invalid session id');
      Exit(1);
    end;
    LSessId := O.SessionId;
  end
  else
    LSessId := 'workflow-' + O.Name;
  LHome := Code888Home;
  LWKey := EncodeWorkspaceKey(GetCwd);
  LSt := Default(TWorkflowStatus);
  LSt.State := kWorkflowStateNone;
  { 只读：会话不存在时**不创建**，直接按「无 run」返回。 }
  if SessionExists(LHome, LWKey, LSessId) then
  begin
    try
      LSess := LoadSession(LHome, LWKey, LSessId);
      try
        LSt := WorkflowStatusForSession(LSess);
      finally
        LSess.Free;
      end;
    except
      on E: ESessionCorrupt do
      begin
        WriteLn(StdErr, CliSessionCorruptText(E.Message));
        Exit(2);
      end;
      on E: ESessionError do
      begin
        WriteLn(StdErr, CliSessionErrText(E.Message));
        Exit(1);
      end;
    end;
  end;
  if Fmt = 'json' then
  begin
    WriteLn(WorkflowStatusJson(LSt, LSessId));
    Exit(0);
  end;
  WriteLn(WorkflowStatusLine(LSt));
  Result := 0;
end;

function CliWorkflowRun(const ARest: array of string; const Fmt: string;
  const ReqProvider: string; ProvSeen: Boolean; ACfg: TConfig): Integer;
var
  O: TWorkflowCliOptions;
  LErr, LPath, LHome, LSessId, LEffProvider, LSandbox: string;
  LMeta: TWorkflowMeta;
  LRunner: TWorkflowRunner;
  LMaxSteps: Integer;
  LSess: TSession;
  LRt: TRuntime;
  LResult: TWorkflowRunResult;
  LSt: TWorkflowStatus;
  LProfile: TPermissionProfile;
begin
  if not WorkflowFmtOk('run', Fmt) then
    Exit(1);
  { 开关先于一切副作用：关 = 具名 rc 1，零会话/零 provider/零事件。 }
  if (ACfg = nil) or (not ACfg.GetBool(kConfigKeyWorkflowEnabled, False)) then
  begin
    WriteLn(StdErr, 'error: workflow disabled (set workflow.enabled=true)');
    Exit(1);
  end;
  if not ParseWorkflowOptions(ARest, True, True, O, LErr) then
  begin
    WriteLn(StdErr, 'error: workflow run: ', LErr);
    Exit(1);
  end;
  if O.HasName and O.HasFile then
  begin
    WriteLn(StdErr, 'error: workflow run takes a name or --file <path>, not both');
    Exit(1);
  end;
  if (not O.HasName) and (not O.HasFile) then
  begin
    WriteLn(StdErr, 'error: workflow run requires a name or --file <path>');
    Exit(1);
  end;
  if O.HasSession and (not IsValidSessionId(O.SessionId)) then
  begin
    WriteLn(StdErr, 'error: workflow run: invalid session id');
    Exit(1);
  end;
  if O.HasName then
  begin
    if not LoadWorkflowSpecByName(GetCwd, O.Name, LMeta, LPath, LErr) then
    begin
      WriteLn(StdErr, 'error: workflow: ', LErr);
      Exit(1);
    end;
  end
  else
  begin
    if not LoadWorkflowSpec(O.FilePath, LMeta, LErr) then
    begin
      WriteLn(StdErr, 'error: workflow: ', LErr);
      Exit(1);
    end;
    LPath := O.FilePath;
  end;
  LMaxSteps := 0;
  if ACfg <> nil then
    LMaxSteps := ACfg.GetInt(kConfigKeyWorkflowMaxSteps, 0);
  { fail-fast：规格/步数上限在建会话、装 provider 之前校验，零副作用。 }
  LRunner := TWorkflowRunner.Create(LMeta, LMaxSteps);
  try
    if not LRunner.Validate(LErr) then
    begin
      WriteLn(StdErr, 'error: workflow: ', LErr);
      Exit(1);
    end;
  finally
    LRunner.Free;
  end;
  LHome := Code888Home;
  if O.HasSession then
    LSessId := O.SessionId
  else
    LSessId := 'workflow-' + LMeta.Name;
  try
    LSess := OpenOrCreateSession(LHome, GetCwd, LSessId);
  except
    on E: ESessionCorrupt do
    begin
      WriteLn(StdErr, CliSessionCorruptText(E.Message));
      Exit(2);
    end;
    on E: ESessionError do
    begin
      WriteLn(StdErr, CliSessionErrText(E.Message));
      Exit(1);
    end;
    on E: Exception do
    begin
      WriteLn(StdErr, CliSessionErrText(E.Message));
      Exit(2);
    end;
  end;
  LRt := TRuntime.Create;
  try
    try
      if ProvSeen then
        LEffProvider := CanonicalProviderName(ReqProvider)
      else if LSess.ProviderName <> '' then
        LEffProvider := LSess.ProviderName
      else
        LEffProvider := ConfiguredProviderName;
      try
        LRt.SetProvider(ResolveNamedProvider(LEffProvider));
      except
        on E: EInvalidArgument do
        begin
          WriteLn(StdErr, 'error: --provider ', E.Message);
          Exit(1);
        end;
      end;
      LRt.Assembly.ApplyConfig(ACfg);
      LProfile := PermissionProfileFromConfig(ACfg);
      LRt.BindSession(LSess, False);
      { workflow phase 是真实主 turn：工具面与 analyze --tools 同源（权限
        档位来自配置；确认由自动批准回调承担，CLI 无交互面）。 }
      LRt.Assembly.EnablePhase3Tools(
        BuildAnalyzePermissionContext([], [], LProfile, ACfg));
      LRt.Assembly.SetConfirmCallback(@AutoApprovePlanCallback);
      LSandbox := SandboxModeToStr(ParseSandboxMode(
        ACfg.GetStr('tools.sandbox', 'none')));
      LSess.RecordExecContext(PermissionProfileToStr(LProfile), LSandbox);
      LSess.RecordProvider(LEffProvider);
      LRt.Assembly.SetLogicalRoot(GetCwd);
      { T-24：单轮前推进一次 MCP 生命周期（断线重连；无配置零成本）。 }
      try
        OpsMcpTick(GetMcpStore, Int64(GetTickCount64));
      except
      end;
      WorkflowExecOnRuntime(LRt, LSess, LMeta, LMaxSteps, nil, LResult);
      LSt := WorkflowStatusOfRun(LMeta, LResult);
      if Fmt = 'json' then
        WriteLn(WorkflowStatusJson(LSt, LSessId))
      else
        WriteLn(WorkflowStatusLine(LSt));
      if LResult.Ok then
        Exit(0);
      Exit(1);
    except
      on E: ERuntimeError do
      begin
        WriteLn(StdErr, 'error: workflow: ', E.Message);
        Exit(1);
      end;
      on E: ESessionCorrupt do
      begin
        WriteLn(StdErr, CliSessionCorruptText(E.Message));
        Exit(2);
      end;
      on E: ESessionError do
      begin
        WriteLn(StdErr, CliSessionErrText(E.Message));
        Exit(2);
      end;
      on E: Exception do
      begin
        WriteLn(StdErr, CliSessionErrText(E.Message));
        Exit(2);
      end;
    end;
  finally
    LRt.Free;
    LSess.Free;
  end;
end;

end.
