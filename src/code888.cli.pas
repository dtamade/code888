unit code888.cli;
{**
 * CLI 薄分发（D22/D23）：argv 全局旗标提取 + 承诺域守卫 + 命令分发。
 * 解析经 cli.parse，输出经 cli.format，装配经 cli.support，
 * 执行经 cli.analyze/sessionops/serverops/worktreeops；本单元不持有业务逻辑。
 * 类型单源见 cli.base；本单元别名保持 tests/旧调用兼容。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.config,
  code888.session,
  code888.workspace.core,
  code888.workspace.permission,
  code888.workspace.worktree,
  code888.workspace.worktree.store,
  code888.cli.base,
  nextpas.core.tls.logging;

type
  TCliCommand = code888.cli.base.TCliCommand;
  TCliStringArray = code888.cli.base.TCliStringArray;
  TCliSessionMode = code888.cli.base.TCliSessionMode;
  TDiagItem = code888.cli.base.TDiagItem;
  TDiagItemArray = code888.cli.base.TDiagItemArray;

const
  ccNone = code888.cli.base.ccNone;
  ccVersion = code888.cli.base.ccVersion;
  ccTui = code888.cli.base.ccTui;
  ccHelp = code888.cli.base.ccHelp;
  ccAnalyze = code888.cli.base.ccAnalyze;
  ccServerLsp = code888.cli.base.ccServerLsp;
  ccServerDaemon = code888.cli.base.ccServerDaemon;
  ccServerSchema = code888.cli.base.ccServerSchema;
  ccResume = code888.cli.base.ccResume;
  ccContinue = code888.cli.base.ccContinue;
  ccSessionId = code888.cli.base.ccSessionId;
  ccDoctor = code888.cli.base.ccDoctor;
  ccUsage = code888.cli.base.ccUsage;
  ccBg = code888.cli.base.ccBg;
  ccAcp = code888.cli.base.ccAcp;
  ccCompletion = code888.cli.base.ccCompletion;
  ccSessionList = code888.cli.base.ccSessionList;
  ccSessionState = code888.cli.base.ccSessionState;
  ccSessionRewind = code888.cli.base.ccSessionRewind;
  ccSessionRecover = code888.cli.base.ccSessionRecover;
  ccSessionReplay = code888.cli.base.ccSessionReplay;
  ccSessionVerify = code888.cli.base.ccSessionVerify;
  ccSessionMigrate = code888.cli.base.ccSessionMigrate;
  ccSessionImport = code888.cli.base.ccSessionImport;
  ccSessionDelete = code888.cli.base.ccSessionDelete;
  ccSessionFork = code888.cli.base.ccSessionFork;
  ccSessionUndo = code888.cli.base.ccSessionUndo;
  ccSessionGc = code888.cli.base.ccSessionGc;
  ccExport = code888.cli.base.ccExport;
  ccWorktreeList = code888.cli.base.ccWorktreeList;
  ccWorktreeCreate = code888.cli.base.ccWorktreeCreate;
  ccWorktreeRemove = code888.cli.base.ccWorktreeRemove;
  ccWorktreeApply = code888.cli.base.ccWorktreeApply;
  ccPermissionRules = code888.cli.base.ccPermissionRules;
  ccPermissionExplain = code888.cli.base.ccPermissionExplain;
  ccBreakpointSet = code888.cli.base.ccBreakpointSet;
  ccBreakpointClear = code888.cli.base.ccBreakpointClear;
  ccBreakpointList = code888.cli.base.ccBreakpointList;
  ccBreakpointDecide = code888.cli.base.ccBreakpointDecide;
  ccJobsList = code888.cli.base.ccJobsList;
  ccTurnCancel = code888.cli.base.ccTurnCancel;
  ccMcpList = code888.cli.base.ccMcpList;
  ccMcpStatus = code888.cli.base.ccMcpStatus;
  ccConfig = code888.cli.base.ccConfig;
  ccErrors = code888.cli.base.ccErrors;
  ccDaemonStatus = code888.cli.base.ccDaemonStatus;
  ccWorkflowList = code888.cli.base.ccWorkflowList;
  ccWorkflowRun = code888.cli.base.ccWorkflowRun;
  ccWorkflowStatus = code888.cli.base.ccWorkflowStatus;
  ccLogin = code888.cli.base.ccLogin;
  ccLogout = code888.cli.base.ccLogout;
  ccAuth = code888.cli.base.ccAuth;
  ccInit = code888.cli.base.ccInit;
  ccUnknown = code888.cli.base.ccUnknown;
  csmNone = code888.cli.base.csmNone;
  csmContinue = code888.cli.base.csmContinue;
  csmResume = code888.cli.base.csmResume;
  csmSessionId = code888.cli.base.csmSessionId;

function BuildCliConfigSchema: TConfigSchema;
function StoreApiKeyFromStdin(const AProvider: string;
  out AErr: string): Boolean;

{ Args 里是否出现了某个命令词（跳过旗标与它们的值不必要——命令词是裸位置参数）。
  用于在 ParseCliCommand 之前的参数扫描里判断「这条命令是不是 X」。 }
function ArgsHaveCommand(const AArgs: array of string;
  const ACommand: string): Boolean;

function RunCli(const Args: array of string): Integer;
procedure PrintHelp;
function ParseCliCommand(const Args: array of string; out Cmd: TCliCommand;
  out Rest: TCliStringArray; out SessMode: TCliSessionMode;
  out SessId: string): Integer;
function RejectIfDuplicate(const ASeen: Boolean; const AMsg: string): Boolean;
function BuildAnalyzePermissionContext(const AAllowCls, ADenyCls: TPClassSet;
  const AProfile: TPermissionProfile; const ACfg: TConfig): TPermissionContext;
function SessionMetaToPlain(const AList: TSessionMetaArray): string;
function SessionMetaToJSON(const AList: TSessionMetaArray): string;
function WorktreeEntriesToPlain(const AList: TWorktreeEntryArray): string;
function ParseWorktreeMaterializer(const S: string; out M: string): Boolean;
function ParseWorktreeApplyMode(const S: string; out M: TApplyMode): Boolean;
function DoctorBinaryPresent(const AExePath: string): Boolean;
function BuildDoctorDiag(const AExePath, AHome, ACwd: string): TDiagItemArray; overload;
function BuildDoctorDiag(const AExePath, AHome, ACwd: string;
  ACfg: TConfig): TDiagItemArray; overload;
function DoctorRowText(const AItem: TDiagItem): string;
function RunLspStdioServer(const ACfg: TConfig = nil;
  const AToolsEnabled: Boolean = False): Integer;
function StrToUInt16Safe(const S: string): UInt16;
function ParseServerDaemonOptions(const ARest: array of string; out AAddr: string;
  out APort: UInt16; out AUds: string; out AHasTcp: Boolean;
  out AErr: string): Boolean;
function ParseRelayOutboundOptions(const ARest: array of string; out AHubUrl,
  AHubTicket, ATenant, AErr: string): Boolean;
function IsAnalyzeForeignFlag(const A: string): Boolean;
function CompletionCommandWords: string;
function CompletionOptionWords: string;
function CompletionBashWords: string;
function CompletionZshText: string;
function ExecContextReportText(const AProfile, AMode, AProvider: string): string;
function IsLoopbackAddress(const AAddr: string): Boolean;
procedure WarnTrustedServerProfile(const ACfg: TConfig);
function TrustedServerProfileWarning(const ACfg: TConfig): string;

implementation

uses
  nextpas.core.base,
  nextpas.core.errors,
  nextpas.core.fs,
  nextpas.core.platform.signal,
  nextpas.core.path,
  nextpas.core.process.sandbox,
  nextpas.core.text.conv,
  code888.version,
  code888.provider.assemble,
  code888.protocol,
  code888.runtime,
  code888.runtime.env,
  code888.provider.model,
  code888.tui.facade,
  code888.cli.format,
  code888.cli.parse,
  code888.cli.support,
  code888.cli.analyze,
  code888.cli.sessionops,
  code888.cli.usageops,
  code888.cli.bgops,
  code888.cli.acpops,
  code888.cli.configops,
  code888.cli.errorsops,
  code888.cli.modelsops,
  code888.cli.authops,
  code888.cli.initops,
  code888.cli.mcp,
  code888.cli.daemon,
  { P2-164：doctor --json 的终端面（env→caps 单源 + 纯 JSON 编解码）。 }
  code888.tui.terminal,
  code888.tui.terminal.runtime,
  code888.cli.workflow,
  code888.cli.serverops,
  code888.cli.worktreeops,
  code888.auth,
  code888.secrets;

function ArgsHaveCommand(const AArgs: array of string;
  const ACommand: string): Boolean;
var
  J: Integer;
begin
  for J := 0 to High(AArgs) do
    if AArgs[J] = ACommand then
      Exit(True);
  Result := False;
end;

{ R82：从 stdin 读一行 API key 并存到与 `code888 login` 相同的存储。
  空行/EOF 都算失败并给出可执行原因——不能静默存一个空 key。 }
function StoreApiKeyFromStdin(const AProvider: string;
  out AErr: string): Boolean;
var
  Key: string;
  Sec: TSecrets;
  Status: TAuthStatus;
begin
  AErr := '';
  Key := '';
  try
    ReadLn(Key);
  except
    AErr := '--api-key-stdin: could not read a line from stdin';
    Exit(False);
  end;
  Key := Trim(Key);
  if Key = '' then
  begin
    AErr := '--api-key-stdin: no API key on stdin';
    AErr := AErr + #10 + '  pipe one: echo $KEY | code888 analyze --provider ' +
      AProvider + ' --api-key-stdin "hi"';
    Exit(False);
  end;
  Sec := TSecrets.Create('');
  try
    Result := AuthStoreApiKey(Sec, AProvider, Key, Status, AErr);
    if Result then
      WriteLn(StdErr, 'note: stored API key for ', AProvider,
        ' (', AuthSourceName(Status.Source), ')');
  finally
    Sec.Free;
  end;
end;

function BuildCliConfigSchema: TConfigSchema;
begin
  Result := code888.cli.support.BuildCliConfigSchema;
end;

procedure PrintHelp;
begin
  code888.cli.format.PrintHelp;
end;

function ParseCliCommand(const Args: array of string; out Cmd: TCliCommand;
  out Rest: TCliStringArray; out SessMode: TCliSessionMode;
  out SessId: string): Integer;
begin
  Result := code888.cli.parse.ParseCliCommand(Args, Cmd, Rest, SessMode, SessId);
end;

function RejectIfDuplicate(const ASeen: Boolean; const AMsg: string): Boolean;
begin
  Result := code888.cli.support.RejectIfDuplicate(ASeen, AMsg);
end;

function BuildAnalyzePermissionContext(const AAllowCls, ADenyCls: TPClassSet;
  const AProfile: TPermissionProfile; const ACfg: TConfig): TPermissionContext;
begin
  Result := code888.cli.support.BuildAnalyzePermissionContext(AAllowCls, ADenyCls, AProfile, ACfg);
end;

function SessionMetaToPlain(const AList: TSessionMetaArray): string;
begin
  Result := code888.cli.format.SessionMetaToPlain(AList);
end;

function SessionMetaToJSON(const AList: TSessionMetaArray): string;
begin
  Result := code888.cli.format.SessionMetaToJSON(AList);
end;

function WorktreeEntriesToPlain(const AList: TWorktreeEntryArray): string;
begin
  Result := code888.cli.format.WorktreeEntriesToPlain(AList);
end;

function ParseWorktreeMaterializer(const S: string; out M: string): Boolean;
begin
  Result := code888.cli.parse.ParseWorktreeMaterializer(S, M);
end;

function ParseWorktreeApplyMode(const S: string; out M: TApplyMode): Boolean;
begin
  Result := code888.cli.parse.ParseWorktreeApplyMode(S, M);
end;

function DoctorBinaryPresent(const AExePath: string): Boolean;
begin
  Result := code888.cli.support.DoctorBinaryPresent(AExePath);
end;

function BuildDoctorDiag(const AExePath, AHome, ACwd: string): TDiagItemArray; overload;
begin
  Result := code888.cli.support.BuildDoctorDiag(AExePath, AHome, ACwd);
end;

function BuildDoctorDiag(const AExePath, AHome, ACwd: string;
  ACfg: TConfig): TDiagItemArray; overload;
begin
  Result := code888.cli.support.BuildDoctorDiag(AExePath, AHome, ACwd, ACfg);
end;

function DoctorRowText(const AItem: TDiagItem): string;
begin
  Result := code888.cli.format.DoctorRowText(AItem);
end;

function RunLspStdioServer(const ACfg: TConfig; const AToolsEnabled: Boolean): Integer;
begin
  Result := code888.cli.support.RunLspStdioServer(ACfg, AToolsEnabled);
end;

function StrToUInt16Safe(const S: string): UInt16;
begin
  Result := code888.cli.parse.StrToUInt16Safe(S);
end;

function ParseServerDaemonOptions(const ARest: array of string; out AAddr: string;
  out APort: UInt16; out AUds: string; out AHasTcp: Boolean;
  out AErr: string): Boolean;
begin
  Result := code888.cli.parse.ParseServerDaemonOptions(ARest, AAddr, APort,
    AUds, AHasTcp, AErr);
end;

function ParseRelayOutboundOptions(const ARest: array of string; out AHubUrl,
  AHubTicket, ATenant, AErr: string): Boolean;
begin
  Result := code888.cli.parse.ParseRelayOutboundOptions(ARest, AHubUrl,
    AHubTicket, ATenant, AErr);
end;

function IsAnalyzeForeignFlag(const A: string): Boolean;
begin
  Result := code888.cli.parse.IsAnalyzeForeignFlag(A);
end;

function CompletionCommandWords: string;
begin
  Result := code888.cli.format.CompletionCommandWords;
end;

function CompletionOptionWords: string;
begin
  Result := code888.cli.format.CompletionOptionWords;
end;

function CompletionBashWords: string;
begin
  Result := code888.cli.format.CompletionBashWords;
end;

function CompletionZshText: string;
begin
  Result := code888.cli.format.CompletionZshText;
end;

function ExecContextReportText(const AProfile, AMode, AProvider: string): string;
begin
  Result := code888.cli.format.ExecContextReportText(AProfile, AMode, AProvider);
end;

function IsLoopbackAddress(const AAddr: string): Boolean;
begin
  Result := code888.cli.parse.IsLoopbackAddress(AAddr);
end;

procedure WarnTrustedServerProfile(const ACfg: TConfig);
begin
  code888.cli.support.WarnTrustedServerProfile(ACfg);
end;

function TrustedServerProfileWarning(const ACfg: TConfig): string;
begin
  Result := code888.cli.support.TrustedServerProfileWarning(ACfg);
end;

{ P2-164：终端面 JSON（纯编解码单源；env 读取经 terminal.runtime 收口）。
  仅在 `doctor --format` 调用链上执行，plain 面不触碰。 }
function CliDoctorTerminalJson: string;
var
  LCaps: TTermCaps;
  LTmux, LSsh: Boolean;
begin
  TuiDoctorScanEnv(LCaps, LTmux, LSsh);
  Result := TuiTermDoctorToJson(LCaps, LTmux, LSsh);
end;

function SelfRescueRequested(const Args: array of string): Boolean;
var
  I: Integer;
  LSkipNext: Boolean;
begin
  for I := 0 to High(Args) do
    if (Args[I] = '--help') or (Args[I] = '-h') then
      Exit(True);
  { LR-31：跳过全局选项的值，避免把 `--config <path> version` 的 path
    当成命令 → 自救误判失效（坏配置下 version/doctor 必须仍可跑）。
    兼容 `--opt=value`（整 token 以 - 开头，不消费下一个）。 }
  I := 0;
  LSkipNext := False;
  while I <= High(Args) do
  begin
    if LSkipNext then
    begin
      LSkipNext := False;
      Inc(I);
      Continue;
    end;
    if Args[I] = '' then
    begin
      Inc(I);
      Continue;
    end;
    if Args[I][1] = '-' then
    begin
      if (Pos('=', Args[I]) = 0) and
        ((Args[I] = '--config') or (Args[I] = '--provider') or
         (Args[I] = '--model') or (Args[I] = '--effort') or
         (Args[I] = '--format') or (Args[I] = '--profile') or
         (Args[I] = '--sandbox') or (Args[I] = '--session-id') or
         (Args[I] = '-s') or (Args[I] = '-r') or (Args[I] = '--resume') or
         (Args[I] = '--allow') or (Args[I] = '--deny') or
         (Args[I] = '--uds') or (Args[I] = '--addr') or (Args[I] = '--port') or
         (Args[I] = '--out') or (Args[I] = '--file') or (Args[I] = '--to') or
         (Args[I] = '--turn') or (Args[I] = '--mode') or
         (Args[I] = '--materializer') or (Args[I] = '--id') or
         (Args[I] = '--tool') or (Args[I] = '--input') or
         (Args[I] = '--ref') or (Args[I] = '--path')) then
        LSkipNext := True;
      Inc(I);
      Continue;
    end;
    { `config recover` 必须在坏配置下可跑（自救）；migrate/schema 也不依赖
      已加载配置。 }
    Exit((Args[I] = 'help') or (Args[I] = 'version') or
      (Args[I] = 'doctor') or (Args[I] = 'config'));
  end;
  Result := False;
end;

function RunCli(const Args: array of string): Integer;
var
  Cmd: TCliCommand;
  SelfRescue: Boolean;
  { doctor 同样要能跑坏配置，但它需要读配置才能诊断（见下方加载分支注释）。 }
  DoctorRequested: Boolean;
  Rest: TCliStringArray;
  ParseRc: Integer;
  SessMode: TCliSessionMode;
  SessId: string;
  Cfg: TConfig;
  CfgArgs: array of string;
  I, J: Integer;
  A: string;
  UserCfg, ProjCfg: string;
  CfgErr: string;
  Discovered: TCliStringArray;
  Err: TStringArray;
  ToolsWanted: Boolean;
  LspStdio: Boolean;
  RecoverRc: Integer;
  LocalWanted: Boolean;
  LocalSeen: Boolean;
  ExplicitConfig: Boolean;
  FmtSeen: Boolean;
  Fmt: string;
  AllowCls, DenyCls: TPClassSet;
  OutputLastMessage: Boolean;
  PCls: TPermissionClass;
  ReqProfile, ReqSandbox: string;
  ReqProvider: string;
  ProvSeen: Boolean;
  LProviderFromCfg: string;
  ApiKeyStdin: Boolean;
  ProviderSwitchJustified: Boolean;
  ReqModel, ReqEffort: string;
  LTuiResumeId: string;
  ModelSeen, EffortSeen: Boolean;
  ErrModel: string;
  ProfileParsed: TPermissionProfile;
  BpMode: Boolean;
  TuiSock, TuiSockErr, TuiAddr: string;
  TuiPort: UInt16;
  TuiHasTcp: Boolean;
begin
  Cfg := nil;
  { R81：core 的 TSecurityLog 默认 TConsoleLogger 把 `[INFO] [OpenSSL] SSL
    Context created` 打到 **stdout**——污染 analyze 的管道输出（脚本拿到的
    "回复"里混进一行日志，实测）。TUI 早就用 SetMinLevel(selWarning) 静音，
    但那条注释明确写着「analyze/daemon 不受影响」，于是 CLI 一直漏着。

    与 TUI 同口径，不新造日志框架：抬到 selWarning，Info/Debug/Trace 静音，
    Warning/Error/Audit/Critical（握手失败等）仍可见。只影响终端呈现，不改
    任何判定。 }
  TSecurityLog.SetMinLevel(selWarning);
  { R133：**忽略 SIGXFSZ**，让"文件写不下"变成普通 IO 错误。

    实测（`ulimit -f 1` 模拟磁盘满）：`analyze` 被 SIGXFSZ 直接杀死，
    **没有任何输出**，退出码 153。用户只看到程序消失，不知道是磁盘满了；
    落盘还留下半截文件。写满磁盘会退出码 153（128+25=SIGXFSZ），
    这是真实用户会遇到的场景（磁盘写满、配额用尽、tmpfs 满）。

    忽略该信号后，内核让 write() 返回 EFBIG，既有的 IO 错误处理
    会给出可读的错误信息，而不是进程凭空消失。

    用的是本仓唯一信号入口（nextpas.core.platform.signal），不碰 FPC RTL。
    该信号在 Linux/macOS/FreeBSD 上均为 25。 }
  platform_signal_ignore(25);
  { R-B60：注入面按调用隔离。config→装配的 provider 注入是进程级单值，
    旧实现无清除路径 ⇒ 同进程内上一次 RunCli 的端点/模型会泄漏给下一次
    （test-phase1 的 10 条 analyze 红即此因）。每次调用入口先复位，
    本次注入面只由本次 config 决定。 }
  ResetProviderInjection;
  { P3-bpcli：断点预判（全局 --deny<cls> 与 decide --deny 开关同形；
    断点调用下 --deny 直通子命令解析，strict M11 路径零变）。 }
  BpMode := ArgsHaveBreakpointCommand(Args);
  ToolsWanted := False;
  LspStdio := False;
  LocalWanted := False;
  LocalSeen := False;
  ExplicitConfig := False;
  Fmt := 'plain';
  FmtSeen := False;
  TuiSock := '';
  TuiAddr := '';
  TuiPort := 0;
  TuiHasTcp := False;
  AllowCls := [];
  DenyCls := [];
  OutputLastMessage := False;
  ReqProfile := '';
  ReqSandbox := '';
  ReqProvider := '';
  ProvSeen := False;
  ApiKeyStdin := False;
  ProviderSwitchJustified := False;
  SelfRescue := SelfRescueRequested(Args);
  DoctorRequested := False;
  for I := 0 to High(Args) do
    if Args[I] = 'doctor' then
    begin
      DoctorRequested := True;
      Break;
    end;
  { LR-31: every command's --help is a terminal help request; do not enter
    config/provider/tool assembly first. }
  for I := 0 to High(Args) do
    if (Args[I] = '--help') or (Args[I] = '-h') then
    begin
      PrintHelp;
      Exit(0);
    end;
  ReqModel := '';
  ReqEffort := '';
  ModelSeen := False;
  EffortSeen := False;
  SetLength(CfgArgs, 0);
  I := 0;
  while I <= High(Args) do
  begin
    A := Args[I];
    if A = '--tools' then
      ToolsWanted := True
    else if A = '--local' then
    begin
      if RejectIfDuplicate(LocalSeen, CliDuplicateText('--local')) then
        Exit(1);
      LocalWanted := True;
      LocalSeen := True;
    end
    else if A = '--stdio' then
      LspStdio := True
    else if A = '--format' then
    begin
      if RejectIfDuplicate(FmtSeen, CliDuplicateText('--format')) then
        Exit(1);
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --format requires a value');
        Exit(1);
      end;
      Inc(I);
      Fmt := Args[I];
      FmtSeen := True;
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
      if BpMode then
      begin
        { P3-bpcli：断点面 --deny 为 decide 开关（M11 类值不在断点面出现；
          误用如 list 下 --deny 由子命令解析报域错，仍退出 1，不烧模型）。 }
        J := Length(CfgArgs);
        SetLength(CfgArgs, J + 1);
        CfgArgs[J] := A;
      end
      else if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --deny requires a permission class');
        Exit(1);
      end
      else
      begin
        Inc(I);
        if not TryStrToPermissionClass(Args[I], PCls) then
        begin
          WriteLn(StdErr, 'error: --deny unknown class: ', Args[I]);
          Exit(1);
        end;
        DenyCls := DenyCls + [PCls];
      end;
    end
    else if A = '--output-last-message' then
      OutputLastMessage := True
    else if A = '--profile' then
    begin
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --profile requires a value (read-only|workspace|full-access)');
        Exit(1);
      end;
      Inc(I);
      if RejectIfDuplicate(ReqProfile <> '', CliDuplicateText('--profile')) then
        Exit(1);
      if (Args[I] <> 'read-only') and (Args[I] <> 'workspace') and
        (Args[I] <> 'full-access') then
      begin
        WriteLn(StdErr, 'error: --profile must be read-only|workspace|full-access');
        Exit(1);
      end;
      ReqProfile := Args[I];
    end
    else if A = '--sandbox' then
    begin
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --sandbox requires a value (none|workspace|devbox|read-only|strict; bwrap|off compat)');
        Exit(1);
      end;
      Inc(I);
      if RejectIfDuplicate(ReqSandbox <> '', CliDuplicateText('--sandbox')) then
        Exit(1);
      { E-series T-E6：五档 + 兼容 bwrap/off（与 config schema 同值域；
        未知用法错误，不降级）。 }
      if (Args[I] <> 'none') and (Args[I] <> 'workspace') and
         (Args[I] <> 'devbox') and (Args[I] <> 'read-only') and
         (Args[I] <> 'strict') and (Args[I] <> 'bwrap') and
         (Args[I] <> 'off') then
      begin
        WriteLn(StdErr, 'error: --sandbox must be none|workspace|devbox|read-only|strict (bwrap|off compat)');
        Exit(1);
      end;
      ReqSandbox := Args[I];
    end
    else if (A = '--api-key-stdin') and ArgsHaveCommand(Args, 'analyze') then
    begin
      { R82：让 `analyze --provider X --api-key-stdin` 一条命令完成「配置 + 跑」。
        用户已经有 key，却要先 login 再 analyze（实测 3 条命令），而 opencode
        一条就出结果。这里读完 key、存好、再照常用它跑本轮——不新增存储路径，
        复用 AuthStoreApiKey（与 `code888 login` 同一条）。

        注意两件实测踩到的坑：
         · **不能用 `Cmd = ccAnalyze` 判断**：本循环在 ParseCliCommand 之前
           执行，Cmd 此时尚未赋值，条件恒假（把功能整个吞掉）；
         · 只有 analyze 在顶层消费它——login / init 有各自的子命令解析，
           在这里截走会让它们收不到这个参数（实测打断过 login）。 }
      ApiKeyStdin := True;
    end
    else if A = '--provider' then
    begin
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --provider requires a value');
        Exit(1);
      end;
      Inc(I);
      if RejectIfDuplicate(ProvSeen, CliDuplicateText('--provider')) then
        Exit(1);
      if Args[I] = '' then
      begin
        WriteLn(StdErr, 'error: --provider requires a non-empty value');
        Exit(1);
      end;
      ReqProvider := Args[I];
      ProvSeen := True;
    end
    else if A = '--model' then
    begin
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --model requires a value');
        Exit(1);
      end;
      Inc(I);
      if RejectIfDuplicate(ModelSeen, CliDuplicateText('--model')) then
        Exit(1);
      if Trim(Args[I]) = '' then
      begin
        WriteLn(StdErr, 'error: --model requires a non-empty value');
        Exit(1);
      end;
      ReqModel := Args[I];
      ModelSeen := True;
    end
    else if A = '--effort' then
    begin
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --effort requires a value (low|medium|high)');
        Exit(1);
      end;
      Inc(I);
      if RejectIfDuplicate(EffortSeen, CliDuplicateText('--effort')) then
        Exit(1);
      if not code888.provider.model.ValidateEffort(Args[I], ErrModel) then
      begin
        WriteLn(StdErr, 'error: ', ErrModel);
        Exit(1);
      end;
      ReqEffort := code888.provider.model.NormalizeEffort(Args[I]);
      EffortSeen := True;
    end
    else if A = '--config' then
    begin
      if RejectIfDuplicate(Cfg <> nil, CliDuplicateText('--config')) then
        Exit(1);
      if I >= High(Args) then
      begin
        WriteLn(StdErr, 'error: --config requires a path');
        Exit(1);
      end;
      Inc(I);
      try
        Cfg := TConfig.Create(Args[I]);
        ExplicitConfig := True;
      except
        on E: EConfigError do
        begin
          WriteLn(StdErr, 'error: config: ', E.Message);
          if SelfRescue or DoctorRequested then
            Cfg := nil
          else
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
  if AllowCls * DenyCls <> [] then
  begin
    WriteLn(StdErr, 'error: --allow/--deny conflict on same permission class');
    Exit(1);
  end;
  { doctor 是自救命令：配置坏了它也必须能跑。但「必须能跑」不等于「不看配置」——
    此前 doctor 完全跳过加载，于是它看到的永远是空配置，配置里的问题（模型名
    不存在、端点与凭据不匹配）一条都报不出来，用户只会拿到全绿然后跑不起来。
    这里让它照常加载：加载失败时不退出、带着 Cfg=nil 继续自检，把失败本身也
    作为自检信息。help/version 保持不加载（它们不需要，也不该被坏配置拖慢）。 }
  if ((not SelfRescue) or DoctorRequested) and (Cfg = nil) then
  begin
    UserCfg := PathJoinN([Code888Home, 'config.toml']);
    ProjCfg := PathJoinN([GetCwd, '.code888', 'config.toml']);
    { H15（2026-11-26 全仓审查）：**项目层候选与用户层重合时视为无项目层**。
      场景：cwd 恰在用户配置目录内（如 `cd ~/.code888` 或 Code888Home 指向
      cwd）⇒ 两个候选是同一文件。此时若仍按项目层校验，用户自己的配置会被
      当「恶意项目配置」拒绝（含 permission.profile 等禁键即 exit 3），且其
      permission.rules 的 allow 会被当「未接受的项目放宽」静默剔除。
      修法：同一路径即清空项目层候选（用户层已覆盖该文件，语义上不存在
      独立的项目层）。发现层自身也做了去重（双保险）。 }
    if (ProjCfg <> '') and (ProjCfg = UserCfg) then
      ProjCfg := '';
    Discovered := DiscoverConfigLayers([UserCfg, ProjCfg]);
    if Length(Discovered) > 0 then
    begin
      try
        Cfg := TConfig.Create(Discovered);
      except
        on E: EConfigError do
        begin
          WriteLn(StdErr, 'error: config: ', E.Message);
          if SelfRescue then
            Cfg := nil
          else
            Exit(3);
        end;
      end;
    end;
  end;
  if ((not SelfRescue) or DoctorRequested) and (Cfg <> nil) then
  begin
    { D4 项目层 denylist：自动发现链中的项目层命中禁键即错（退出码 3）。
      覆写语义需在 Validate 之前裁决：禁键命中即拒，不看合并后有效值
      （无辜回退键不豁免——声明即错）。显式 --config 与用户层放行。
      迁移：禁键改放用户层或显式层。 }
    if (ProjCfg <> '') and (Cfg.LayerIndexOf(ProjCfg) >= 0) then
    begin
      { R-B50：登记项目层路径——裁决层据此把项目层 permission.rules 分级
        （收紧直接用、放宽须接受），不再整键 exit 3。 }
      code888.workspace.permission.SetProjectConfigPath(ProjCfg);
      Err := ValidateProjectLayerKeys(Cfg.LayerKeys(Cfg.LayerIndexOf(ProjCfg)));
      if Length(Err) > 0 then
      begin
        for I := 0 to High(Err) do
          WriteLn(StdErr, 'error: config: ', Err[I]);
        Exit(3);
      end;
    end;
    Err := Cfg.Validate(BuildCliConfigSchema);
    if Length(Err) > 0 then
    begin
      for I := 0 to High(Err) do
        WriteLn(StdErr, 'error: config: ', Err[I]);
      Exit(3);
    end;
    { R-B3 刀 3：用户级 config.toml 的 provider.* 一次注入装配点
      （零 env 也能用真 provider）。具名错 = 退出码 3，不静默吞。 }
    CfgErr := ApplyProviderConfig(Cfg);
    if CfgErr <> '' then
    begin
      WriteLn(StdErr, 'error: ', CfgErr);
      Exit(3);
    end;
    KeepLastGoodConfig(PathJoinN([Code888Home, 'config.toml']));
  end;
  ProfileParsed := PermissionProfileFromConfig(Cfg);
  if Cfg <> nil then
    if ParseSandboxMode(Cfg.GetStr('tools.sandbox', 'none')) = sbmBwrap then
      if not BwrapAvailable then
      begin
        WriteLn(StdErr, 'error: config: tools.sandbox=bwrap requires bubblewrap ' +
          '(bwrap not found or sandboxing unavailable in this environment)');
        Exit(3);
      end;
  ParseRc := ParseCliCommand(CfgArgs, Cmd, Rest, SessMode, SessId);
  if ParseRc <> 0 then
  begin
    WriteLn(StdErr, 'error: unknown or invalid command / session flags');
    PrintHelp;
    Exit(1);
  end;
  if (Cmd <> ccAnalyze) and (Cmd <> ccInit) and (Cmd <> ccPermissionExplain) and
    ((ReqProfile <> '') or (ReqSandbox <> '')) then
  begin
    WriteLn(StdErr, 'error: --profile/--sandbox only valid with analyze and init');
    Exit(1);
  end;
  if (Cmd = ccPermissionExplain) and (ReqSandbox <> '') then
  begin
    WriteLn(StdErr, 'error: permission explain takes no --sandbox');
    Exit(1);
  end;
  if (Cmd in [ccTui, ccCompletion, ccServerLsp, ccServerDaemon,
    ccServerSchema, ccResume, ccContinue, ccSessionId]) and
    (Fmt <> 'plain') then
  begin
    WriteLn(StdErr, 'error: --format is only supported by analyze, version, doctor, models, init, login, logout, auth, session list, worktree, mcp and workflow');
    Exit(1);
  end;
  if (Cmd = ccVersion) and (Fmt <> 'plain') and (Fmt <> 'json') then
  begin
    WriteLn(StdErr, 'error: version only supports --format plain|json');
    Exit(1);
  end;

  if (Cmd = ccModels) and (Fmt <> 'plain') and (Fmt <> 'json') then
  begin
    WriteLn(StdErr, 'error: models only supports --format plain|json');
    Exit(1);
  end;
  if (Cmd in [ccLogin, ccLogout, ccAuth, ccInit]) and (Fmt <> 'plain') and
    (Fmt <> 'json') then
  begin
    WriteLn(StdErr, 'error: auth/init commands only supports --format plain|json');
    Exit(1);
  end;
  if ((AllowCls <> []) or (DenyCls <> [])) and
    not (Cmd in [ccAnalyze, ccPermissionRules, ccPermissionExplain]) then
  begin
    WriteLn(StdErr, 'error: --allow/--deny is only supported by analyze and permission rules');
    Exit(1);
  end;
  if OutputLastMessage and (Cmd <> ccAnalyze) then
  begin
    WriteLn(StdErr, 'error: --output-last-message is only supported by analyze');
    Exit(1);
  end;
  if ToolsWanted and not (Cmd in [ccAnalyze, ccServerLsp, ccServerDaemon]) then
  begin
    WriteLn(StdErr, 'error: --tools is only supported by analyze, server lsp and server daemon');
    Exit(1);
  end;
  if LocalWanted and (Cmd <> ccAnalyze) then
  begin
    WriteLn(StdErr, 'error: --local is only supported by analyze');
    Exit(1);
  end;
  if ProvSeen and not (Cmd in [ccAnalyze, ccWorkflowRun, ccServerDaemon, ccTui, ccModels, ccInit]) then
  begin
    WriteLn(StdErr, 'error: --provider is only supported by analyze, workflow run and server daemon');
    Exit(1);
  end;
  if (ModelSeen or EffortSeen) and not (Cmd in [ccAnalyze, ccTui, ccInit]) then
  begin
    WriteLn(StdErr, 'error: --model/--effort are only supported by analyze and tui');
    Exit(1);
  end;
  if (SessMode <> csmNone) and not (Cmd in [ccAnalyze, ccResume, ccContinue,
    ccSessionId, ccVersion, ccHelp, ccTui]) then
  begin
    WriteLn(StdErr, 'error: -r/-c/-s is only supported by analyze');
    Exit(1);
  end;
  if Cmd = ccAnalyze then
  begin
    if LspStdio then
    begin
      WriteLn(StdErr, 'error: --out/--addr/--port/--uds/--ref/--materializer/--mode/--stdio is not supported by analyze');
      Exit(1);
    end;
    for I := 0 to High(Rest) do
      if IsAnalyzeForeignFlag(Rest[I]) then
      begin
        WriteLn(StdErr, 'error: --out/--addr/--port/--uds/--ref/--materializer/--mode/--stdio is not supported by analyze');
        Exit(1);
      end;
  end;
  if (Cmd in [ccWorktreeList, ccWorktreeCreate, ccWorktreeRemove,
    ccWorktreeApply]) and
    (Fmt <> 'plain') then
  begin
    WriteLn(StdErr, 'error: worktree only supports --format plain in v1');
    Exit(1);
  end;
  if (Cmd = ccDoctor) and (Fmt = 'jsonl') then
  begin
    WriteLn(StdErr, 'error: doctor only supports --format plain|json');
    Exit(1);
  end;
  if (Cmd = ccUsage) and (Fmt <> 'plain') and (Fmt <> 'json') then
  begin
    WriteLn(StdErr, 'error: usage only supports --format plain|json');
    Exit(1);
  end;
  if (Cmd = ccBg) and (Fmt <> 'plain') and (Fmt <> 'json') then
  begin
    WriteLn(StdErr, 'error: bg only supports --format plain|json');
    Exit(1);
  end;
  if (Cmd = ccSessionList) and (Fmt = 'jsonl') then
  begin
    WriteLn(StdErr, 'error: session list only supports --format plain|json');
    Exit(1);
  end;
  if (Cmd = ccSessionState) and (Fmt = 'jsonl') then
  begin
    WriteLn(StdErr, 'error: session state only supports --format plain|json');
    Exit(1);
  end;
  if (Cmd = ccSessionState) and (Fmt = 'jsonl') then
  begin
    WriteLn(StdErr, 'error: session state only supports --format plain|json');
    Exit(1);
  end;
  if (Cmd = ccSessionRewind) and (Fmt = 'jsonl') then
  begin
    WriteLn(StdErr, 'error: session rewind only supports --format plain|json');
    Exit(1);
  end;
  if (Cmd = ccSessionRecover) and (Fmt = 'jsonl') then
  begin
    WriteLn(StdErr, 'error: session recover only supports --format plain|json');
    Exit(1);
  end;
  if (Cmd = ccSessionReplay) and (Fmt = 'jsonl') then
  begin
    WriteLn(StdErr, 'error: session replay only supports --format plain|json');
    Exit(1);
  end;
  if (Cmd = ccSessionVerify) and (Fmt = 'jsonl') then
  begin
    WriteLn(StdErr, 'error: session verify only supports --format plain|json');
    Exit(1);
  end;
  if (Cmd = ccExport) and (Fmt <> 'plain') then
  begin
    WriteLn(StdErr, 'error: export takes no --format (single JSON document)');
    Exit(1);
  end;
  if (Cmd in [ccSessionDelete, ccSessionGc]) and (Fmt <> 'plain') then
  begin
    WriteLn(StdErr, 'error: session delete/gc only supports --format plain');
    Exit(1);
  end;
  if (Cmd = ccPermissionRules) and (Fmt <> 'plain') then
  begin
    WriteLn(StdErr, 'error: permission rules takes no --format (plain text audit export)');
    Exit(1);
  end;
  if (Cmd = ccPermissionExplain) and (Fmt <> 'plain') then
  begin
    WriteLn(StdErr, 'error: permission explain only supports --format plain');
    Exit(1);
  end;
  if (Cmd in [ccBreakpointSet, ccBreakpointClear, ccBreakpointList,
    ccBreakpointDecide, ccJobsList, ccTurnCancel]) and (Fmt <> 'plain') then
  begin
    WriteLn(StdErr, 'error: breakpoint takes no --format (plain text RPC surface)');
    Exit(1);
  end;
  if (Cmd in [ccVersion, ccServerLsp, ccDoctor,
    ccWorktreeList, ccPermissionRules]) and
    (Length(Rest) > 0) then
  begin
    case Cmd of
      ccVersion: WriteLn(StdErr, 'error: version takes no arguments');
      ccServerLsp: WriteLn(StdErr, 'error: server lsp takes no arguments');
      ccDoctor: WriteLn(StdErr, 'error: doctor takes no arguments');
      ccWorktreeList: WriteLn(StdErr, 'error: worktree list takes no arguments');
      ccPermissionRules: WriteLn(StdErr, 'error: permission rules takes no arguments');
    else
      WriteLn(StdErr, 'error: session list takes no arguments');
    end;
    Exit(1);
  end;
  { P2-15 tui 跟随链路覆盖（细解析下沉 ParseTuiOptions；未知/重复/
    空值/单给/互斥一律用法错，不进 TUI；P2-30 起收 `--addr/--port`
    TCP 臂（须双给，与 `--uds` 互斥）；`--local` 在 tui 面无装配意图，
    仍按未知项拒（与 analyze 本地豁免区分：tui 本地态 = 缺席回退，
    不是旗标）。 }
  if (Cmd = ccTui) and (Length(Rest) > 0) then
  begin
    if not ParseTuiOptions(Rest, TuiSock, TuiAddr, TuiPort, TuiHasTcp,
      TuiSockErr) then
    begin
      WriteLn(StdErr, 'error: tui ', TuiSockErr);
      Exit(1);
    end;
  end;
  { P3-bpcli：断点四式旗标必填（空 Rest 即用法错，不进 RPC/落盘；
    细解析下沉 ParseBreakpointOptions，纯位置参数误用给用法错）。 }
  if (Cmd in [ccBreakpointSet, ccBreakpointClear, ccBreakpointList,
    ccBreakpointDecide, ccJobsList, ccTurnCancel]) and (Length(Rest) = 0) then
  begin
    case Cmd of
      ccBreakpointSet: WriteLn(StdErr, 'error: breakpoint set takes --session <id> --id <bid> --tool <name> [--input <json>] [--disabled] [--addr <h> --port <p>]');
      ccBreakpointClear: WriteLn(StdErr, 'error: breakpoint clear takes --session <id> --id <bid> [--addr <h> --port <p>]');
      ccBreakpointList: WriteLn(StdErr, 'error: breakpoint list takes --session <id> [--addr <h> --port <p>]');
      ccJobsList: WriteLn(StdErr, 'error: jobs list takes --session <id> [--addr <h> --port <p>]');
      ccTurnCancel: WriteLn(StdErr, 'error: turn cancel takes --session <id> [--addr <h> --port <p>]');
    else
      WriteLn(StdErr, 'error: breakpoint decide takes --session <id> --id <bid> (--approve|--deny) [--addr <h> --port <p>]');
    end;
    Exit(1);
  end;
  { M14-L5-② T-X2：session list 只收 --addr/--port 远端（细解析下沉
    ParseTcpEndpointOptions；未知项由 CliSessionList 判用法错，不进 RPC）。 }
  { L2-3：session state 只收 --session 旗标（ParseStateOptions 再判；
    纯位置参数误用给用法错，不进 RPC/落盘）。 }
  if (Cmd = ccSessionState) and (Length(Rest) = 0) then
  begin
    WriteLn(StdErr, 'error: session state takes --session <id> (no positional args)');
    Exit(1);
  end;
  if (Cmd = ccCompletion) and (Length(Rest) > 1) then
  begin
    WriteLn(StdErr, 'error: completion takes a single shell (bash|zsh)');
    Exit(1);
  end;
  { R72：--provider 缺省时统一用配置里的 provider.name，覆盖所有子命令
    （此前只有 TUI 分支设过，analyze/workflow run 等仍回落到 fake）。
    显式 --provider 永远优先。 }
  if (not ProvSeen) and (Cfg <> nil) then
  begin
    LProviderFromCfg := Trim(Cfg.GetStr(kConfigKeyProviderName));
    if LProviderFromCfg <> '' then
    begin
      SetForcedProviderName(LProviderFromCfg);
      ReqProvider := LProviderFromCfg;
    end;
  end;
  { R82：`analyze --provider X --api-key-stdin` —— 一条命令完成「配置 + 跑」。

    读一行 key、按与 `code888 login` 完全相同的路径存下（AuthStoreApiKey），
    然后照常跑本轮。这样「有 key 的用户从零到真实回复」从 3 条命令降到 2 条
    （首轮冒烟 + 这一条），与 opencode 的差距从 2 缩小到 1。

    限定条件：
     · 只支持 analyze（其余命令没有「本轮」可继续的意义）；
     · 必须配合 --provider（否则不知道存到哪家）；
     · key 只从 stdin 读，不出现在 argv（避免进 ps/shell 历史）。 }
  if ApiKeyStdin then
  begin
    if Cmd <> ccAnalyze then
    begin
      WriteLn(StdErr, 'error: --api-key-stdin is only supported by analyze here; ' +
        'use `code888 login`');
      Exit(1);
    end;
    if not ProvSeen then
    begin
      WriteLn(StdErr, 'error: --api-key-stdin requires --provider <name>');
      WriteLn(StdErr, '  e.g. code888 analyze --provider anthropic --api-key-stdin "hi"');
      Exit(1);
    end;
    if not StoreApiKeyFromStdin(ReqProvider, ErrModel) then
    begin
      WriteLn(StdErr, 'error: ', ErrModel);
      Exit(1);
    end;
    { 会话记录可能还钉在 fake（首轮冒烟留下的）。刚刚用户**在本次命令里**
      提供了凭据，这正是"配置改变"的正当理由，让会话漂移检查放行。 }
    SetForcedProviderName(CanonicalProviderName(ReqProvider));
    ProviderSwitchJustified := True;
  end;
  case Cmd of
    ccNone, ccHelp:
      begin
        PrintHelp;
        Exit(0);
      end;
    ccModels:
      Exit(CliModels(ReqProvider, Rest, Fmt));
    ccInit:
      Exit(CliInit(Rest, Fmt, Cfg, ReqProvider, ReqModel, ReqProfile,
        ProvSeen));
    ccLogin:
      Exit(CliLogin(Rest, Fmt, Cfg));
    ccLogout:
      Exit(CliLogout(Rest, Fmt));
    ccAuth:
      Exit(CliAuth(Rest, Fmt, Cfg));
    ccVersion:
      begin
        if Fmt = 'json' then
          WriteLn(Code888VersionJson)
        else
          WriteLn(Code888VersionLine);
        Exit(0);
      end;
    ccTui:
      begin
        { P2-30：TCP 臂经 LaunchTuiTcp 进装配（与 LaunchTuiSock 同形；
          缺省/UDS 臂沿旧路零变）。
          T-14：`-r <id> tui` 透传恢复目标（首装后台执行，首帧不等 I/O；
          `-c/-s` 在 TUI 下不换绑，保持旧行为）。 }
        LTuiResumeId := '';
        if SessMode = csmResume then
          LTuiResumeId := SessId;
        { A04: local TUI first run — no user config, fake provider, TTY.
          Init runs before the full-screen launch; cancel keeps the fake TUI. }
        if (not TuiHasTcp) and (TuiSock = '') and (Cfg = nil) and
          InitAutoNeeded(PathJoinN([Code888Home, 'config.toml'])) then
        begin
          if CliInit([], 'plain', nil, '', '', '', False) = 0 then
          begin
            try
              Cfg := TConfig.Create(UserCfg);
            except
              Cfg := nil;
            end;
          end;
        end;
        if ProvSeen then
          SetForcedProviderName(ReqProvider);
        if TuiHasTcp then
          Exit(LaunchTuiTcp(ttGrokNight, Cfg, TuiAddr, TuiPort,
            ReqModel, ReqEffort, LTuiResumeId));
        Exit(LaunchTuiSock(ttGrokNight, Cfg, TuiSock, '', 0,
          ReqModel, ReqEffort, LTuiResumeId));
      end;
    ccResume:
      Exit(CliResume(SessId));
    ccContinue:
      Exit(CliContinue);
    ccSessionId:
      Exit(CliSessionId(SessId));
    ccAnalyze:
      begin
        { R213：`-c`/`-r` 且没有新 prompt → 若有 latest 未收尾 turn，自动重跑；
          没有可恢复 turn 时保持原“缺 prompt”错误路径。 }
        if (Length(Rest) = 0) and (SessMode <> csmNone) then
        begin
          RecoverRc := CliAutoRecover(SessMode, SessId, ToolsWanted, ReqProfile, ReqSandbox);
          if RecoverRc >= 0 then
            Exit(RecoverRc);
        end;
        Exit(CliAnalyze(Rest, SessMode, SessId, Cfg, Fmt, ToolsWanted,
          AllowCls, DenyCls, ReqProfile, ReqSandbox, ReqProvider,
          ProvSeen, ProfileParsed, LocalWanted, ExplicitConfig,
          ReqModel, ReqEffort, ProviderSwitchJustified));
      end;
    ccServerLsp:
      Exit(CliServerLsp(Rest, Cfg, LspStdio, ToolsWanted));
    ccServerDaemon:
      Exit(CliServerDaemon(Rest, Cfg, ToolsWanted, ReqProvider));
    ccServerSchema:
      Exit(CliServerSchema(Rest));
    ccUsage:
      Exit(CliUsage(Rest, Fmt));
    ccBg:
      Exit(CliBg(Rest, Fmt));
    ccAcp:
      Exit(CliAcp(Cfg));
    ccDoctor:
      { P2-164：`--format json` 追加 terminal 对象（plain 仍纯 env 自检）。
        JSON 由纯编解码单源产出，装配顶只做 env→caps 注入。 }
      Exit(CliDoctor(Fmt, Cfg, CliDoctorTerminalJson));
    ccCompletion:
      Exit(CliCompletion(Rest));
    ccSessionList:
      Exit(CliSessionList(Rest, Fmt));
    ccSessionState:
      Exit(CliSessionState(Rest, Fmt));
    ccSessionRewind:
      Exit(CliSessionRewind(Rest, Fmt));
    ccSessionRecover:
      Exit(CliSessionRecover(Rest, Fmt));
    ccSessionReplay:
      Exit(CliSessionReplay(Rest, Fmt));
    ccSessionVerify:
      Exit(CliSessionVerify(Rest, Fmt));
    ccSessionMigrate:
      Exit(CliSessionMigrate(Rest, Fmt));
    ccSessionImport:
      Exit(CliSessionImport(Rest, Fmt));
    ccSessionFork:
      Exit(CliSessionFork(Rest));
    ccSessionUndo:
      Exit(CliSessionUndo(Rest, Fmt));
    ccSessionDelete:
      Exit(CliSessionDelete(Rest));
    ccSessionGc:
      Exit(CliSessionGc(Rest));
    ccExport:
      begin
        if Cfg <> nil then
          Exit(CliExport(Rest, Cfg.GetStr('share', '')))
        else
          Exit(CliExport(Rest, ''));
      end;
    ccWorktreeList:
      Exit(CliWorktreeList(Rest));
    ccWorktreeCreate:
      Exit(CliWorktreeCreate(Rest));
    ccWorktreeRemove:
      Exit(CliWorktreeRemove(Rest));
    ccWorktreeApply:
      Exit(CliWorktreeApply(Rest));
    ccPermissionRules:
      Exit(CliPermissionRules(AllowCls, DenyCls, ProfileParsed, Cfg));
    ccPermissionExplain:
      Exit(CliPermissionExplain(Rest, Cfg, ProfileParsed, ReqProfile <> '',
        AllowCls, DenyCls));
    ccBreakpointSet:
      Exit(CliBreakpointSet(Rest));
    ccBreakpointClear:
      Exit(CliBreakpointClear(Rest));
    ccBreakpointList:
      Exit(CliBreakpointList(Rest));
    ccBreakpointDecide:
      Exit(CliBreakpointDecide(Rest));
    ccJobsList:
      Exit(CliJobsList(Rest));
    ccMcpList:
      Exit(CliMcpList(Rest, Fmt, Cfg));
    ccMcpStatus:
      Exit(CliMcpStatus(Rest, Fmt, Cfg));
    ccConfig:
      Exit(CliConfig(Rest, Fmt));
    ccErrors:
      Exit(CliErrors(Rest, Fmt));
    ccDaemonStatus:
      Exit(CliDaemonStatus(Rest, Fmt));
    ccWorkflowList:
      Exit(CliWorkflowList(Rest, Fmt));
    ccWorkflowStatus:
      Exit(CliWorkflowStatus(Rest, Fmt));
    ccWorkflowRun:
      Exit(CliWorkflowRun(Rest, Fmt, ReqProvider, ProvSeen, Cfg));
    ccTurnCancel:
      Exit(CliTurnCancel(Rest));
    ccUnknown:
      begin
        WriteLn(StdErr, 'error: unknown command');
        Exit(1);
      end;
  end;
  Result := 1;
end;

end.
