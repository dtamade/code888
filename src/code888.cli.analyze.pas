unit code888.cli.analyze;
{**
 * CLI analyze 命令单源：prompt 拼装 + 会话消解 + provider/档位装配 + turn 执行输出。
 * 资源：Rt/Sess/Cfg 经 try-finally；turn 内盘写 IO fail-closed 退出 2。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.config,
  code888.workspace.permission,
  code888.cli.base;

function CliAnalyze(const ARest: array of string; SessMode: TCliSessionMode;
  const SessId: string; ACfg: TConfig; const Fmt: string; ToolsWanted: Boolean;
  const AllowCls, DenyCls: TPClassSet; const ReqProfile, ReqSandbox: string;
  const ReqProvider: string; ProvSeen: Boolean;
  ProfileParsed: TPermissionProfile): Integer;

implementation

uses
  nextpas.core.base,
  nextpas.core.errors,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.process.sandbox,
  nextpas.core.text.builder,
  nextpas.core.text.conv,
  nextpas.core.text,
  code888.version,
  code888.protocol,
  code888.provider,
  code888.provider.assemble,
  code888.provider.routing,
  code888.runtime,
  code888.runtime.env,
  code888.session,
  code888.workspace.core,
  code888.cli.format,
  code888.cli.support;

function CliAnalyze(const ARest: array of string; SessMode: TCliSessionMode;
  const SessId: string; ACfg: TConfig; const Fmt: string; ToolsWanted: Boolean;
  const AllowCls, DenyCls: TPClassSet; const ReqProfile, ReqSandbox: string;
  const ReqProvider: string; ProvSeen: Boolean;
  ProfileParsed: TPermissionProfile): Integer;
var
  Home, WKey, Recent: string;
  Sess: TSession;
  Rt: TRuntime;
  Msg: TMessage;
  K: Integer;
  Prompt: string;
  PromptBlank: Boolean;
  ReqProfileEff, ReqSandboxEff: string;
  RecProfileN, RecModeN, ARecText, AReqText, ANoteText: string;
  RecText, ReqText: string;
  EffProviderName, ProvDriftNote: string;
  SmallProviderName: string;
  MainProv, SmallProv: TLLMProvider;
  Route: TModelTaskRoute;
  EffProfileParsed: TPermissionProfile;
  EffSandboxStr: string;
  MatchOK: Boolean;
begin
  if Length(ARest) = 0 then
  begin
    WriteLn(StdErr, 'error: analyze requires a prompt');
    Exit(1);
  end;
  if (Length(ARest) = 1) and ((ARest[0] = '--help') or (ARest[0] = '-h')) then
  begin
    PrintHelp;
    Exit(0);
  end;
  if (Length(ARest) = 1) and ((ARest[0] = '--version') or (ARest[0] = '-V')) then
  begin
    WriteLn(Code888VersionLine);
    Exit(0);
  end;
  Prompt := '';
  for K := 0 to High(ARest) do
  begin
    if K > 0 then
      Prompt := Prompt + ' ';
    Prompt := Prompt + ARest[K];
  end;
  PromptBlank := True;
  for K := 1 to Length(Prompt) do
    if Prompt[K] > ' ' then
      PromptBlank := False;
  if PromptBlank then
  begin
    WriteLn(StdErr, 'error: analyze requires a non-empty prompt');
    Exit(1);
  end;
  Home := Code888Home;
  WKey := EncodeWorkspaceKey(GetCwd);
  case SessMode of
    csmSessionId:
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
        on E: Exception do
        begin
          WriteLn(StdErr, 'error: session: ', E.Message);
          Exit(2);
        end;
      end;
    csmResume:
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
    csmContinue:
      begin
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
      end;
  else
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
      on E: Exception do
      begin
        WriteLn(StdErr, 'error: session: ', E.Message);
        Exit(2);
      end;
    end;
  end;
  if ProvSeen then
    EffProviderName := CanonicalProviderName(ReqProvider)
  else if Sess.ProviderName <> '' then
    EffProviderName := Sess.ProviderName
  else
    EffProviderName := 'fake';
  if ProvSeen and not CompareResumeProvider(Sess.ProviderName,
    EffProviderName, ProvDriftNote) then
  begin
    WriteLn(StdErr, 'error: provider mismatch: requested ' + ReqProvider +
      ' but session ' + Sess.Id + ' recorded ' + Sess.ProviderName);
    WriteLn(StdErr, 'hint: omit --provider to continue on ' +
      Sess.ProviderName + ', or start a fresh session (new workspace / -s)');
    Exit(1);
  end;
  Rt := TRuntime.Create;
  try
    try
      MainProv := ResolveNamedProvider(EffProviderName);
      Rt.SetProvider(MainProv);
    except
      on E: EInvalidArgument do
      begin
        WriteLn(StdErr, 'error: --provider ', E.Message);
        Exit(1);
      end;
    end;
    { P2（surpass-final §5 刀 12）：CLI 装配——model.small_provider 具名 small 路，
      CompactionProvider = summary 路由；未配保持 nil（=主）；坏名 fail-closed 1.
      router-split：直用口3 TModelTaskRoute（small 缺省 nil 由调用方显式传入，
      routing 内无缺省字面量） }
    SmallProviderName := '';
    if ACfg <> nil then
      SmallProviderName := ACfg.GetStr('model.small_provider');
    if SmallProviderName <> '' then
    begin
      try
        SmallProv := ResolveNamedProvider(SmallProviderName);
      except
        on E: EInvalidArgument do
        begin
          WriteLn(StdErr, 'error: model.small_provider ', E.Message);
          Exit(1);
        end;
      end;
      Route := TModelTaskRoute.Create(MainProv);
      try
        Route.SetSmallProvider(SmallProv);
        Rt.Assembly.SetCompactionProvider(Route.CompactionProvider);
      finally
        Route.Free;
      end;
    end;
    if ACfg <> nil then
      Rt.Assembly.ApplyConfig(ACfg);
    EffProfileParsed := ProfileParsed;
    if ReqProfile <> '' then
      EffProfileParsed := ParsePermissionProfile(ReqProfile);
    EffSandboxStr := '';
    if ACfg <> nil then
      EffSandboxStr := SandboxModeToStr(ParseSandboxMode(
        ACfg.GetStr('tools.sandbox')));
    if ReqSandbox <> '' then
      EffSandboxStr := ReqSandbox;
    if (EffSandboxStr = 'bwrap') and not BwrapAvailable then
    begin
      WriteLn(StdErr, 'error: --sandbox=bwrap requires bubblewrap ' +
        '(bwrap not found or sandboxing unavailable in this environment)');
      Exit(3);
    end;
    if (ReqProfile <> '') or (ReqSandbox <> '') then
    begin
      MatchOK := True;
      if (Sess.SandboxProfile <> '') or (Sess.SandboxMode <> '') then
      begin
        RecProfileN := Sess.SandboxProfile;
        if RecProfileN = '' then
          RecProfileN := 'unspecified';
        RecModeN := Sess.SandboxMode;
        if RecModeN = '' then
          RecModeN := 'none';
        ReqProfileEff := ReqProfile;
        if ReqProfileEff = '' then
          ReqProfileEff := RecProfileN;
        ReqSandboxEff := ReqSandbox;
        if ReqSandboxEff = '' then
          ReqSandboxEff := RecModeN;
        MatchOK := code888.runtime.env.CompareResumeExecContext(
          RecProfileN, RecModeN, ReqProfileEff, ReqSandboxEff,
          ARecText, AReqText, ANoteText);
      end;
      if not MatchOK then
      begin
        WriteLn(StdErr, 'error: exec context mismatch: requested ' + AReqText +
          ' but session ' + Sess.Id + ' recorded ' + ARecText);
        WriteLn(StdErr, 'hint: omit --profile/--sandbox to migrate, ' +
          'or start a fresh session (new workspace / -s)');
        Exit(1);
      end;
    end;
    Rt.BindSession(Sess, False);
    if ToolsWanted then
    begin
      Rt.Assembly.EnablePhase3Tools(
        BuildAnalyzePermissionContext(AllowCls, DenyCls, EffProfileParsed, ACfg));
      Rt.Assembly.SetConfirmCallback(@AutoApprovePlanCallback);
      if EffProfileParsed in [ppWorkspace, ppFullAccess] then
        WriteLn(StdErr, 'warning: permission.profile=' +
          PermissionProfileToStr(EffProfileParsed) +
          '（信任档位已启用：write/meta 免确认）');
    end
    else
      Rt.SetTools([]);
    if ReqSandbox <> '' then
      Rt.Assembly.SetSandboxBwrap(ParseSandboxMode(ReqSandbox) = sbmBwrap);
    try
      if (ReqProfile <> '') or (ReqSandbox <> '') then
      begin
        RecText := Sess.SandboxProfile;
        ReqText := Sess.SandboxMode;
        if ReqProfile <> '' then
          RecText := ReqProfile;
        if ReqSandbox <> '' then
          ReqText := ReqSandbox;
        Sess.RecordExecContext(RecText, ReqText);
      end
      else if ACfg <> nil then
        Sess.RecordExecContext(PermissionProfileToStr(EffProfileParsed),
          EffSandboxStr);
      Sess.RecordProvider(EffProviderName);
      Rt.Assembly.SetLogicalRoot(GetCwd);
      Rt.RunTurnText(Prompt);
      if Fmt = 'plain' then
      begin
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
      on E: ESessionCorrupt do
      begin
        WriteLn(StdErr, 'error: session corrupt: ', E.Message);
        Exit(2);
      end;
      on E: ESessionError do
      begin
        WriteLn(StdErr, 'error: session: ', E.Message);
        Exit(2);
      end;
      on E: Exception do
      begin
        WriteLn(StdErr, 'error: session: ', E.Message);
        Exit(2);
      end;
    end;
  finally
    Rt.Free;
    Sess.Free;
    ACfg.Free;
  end;
end;

end.
