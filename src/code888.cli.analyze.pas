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
  ProfileParsed: TPermissionProfile; ALocalWanted,
  AExplicitConfig: Boolean; const ReqModel: string = '';
  const ReqEffort: string = '';
  { R82：本次命令里刚存过凭据——允许覆盖会话记录的 builtin provider。 }
  AProviderSwitchJustified: Boolean = False): Integer;
{ L2-A 纯决策（无 IO，可单测）：bare + plain 才走 RPC；`--local`/json 系/
  tools/override/provider/显式 config 任一命中即本地（D5 旗域）。 }
function ShouldAnalyzeUseRpc(ALocalWanted: Boolean; const AFmt: string;
  AToolsWanted: Boolean; const AAllowCls, ADenyCls: TPClassSet;
  const AReqProfile, AReqSandbox: string; AProvSeen,
  AExplicitConfig: Boolean): Boolean;
{ L2-A 退出码单源（码值或文案认缺席 →1，其余硬错 →2；与 ExportErrToExit/
  StateErrToExit 同族分立，不合一避免跨命令误映射）。 }
function AnalyzeTurnErrToExit(AErrCode: Integer; const AErrMsg: string): Integer;
{ P2-159 daemon turn提文本纯函数（叶常量三件唯一文本环；DaemonTurnAssistant 三腿同词消费，门测同词钉住） }
function DaemonTurnNotJsonText: string; inline;
function DaemonTurnNotObjectText: string; inline;
function DaemonTurnMissingAssistantText: string; inline;
{ L2-A 内点出口（纯；门测直驱）：turn 终态 `{"assistant":...}` 提文本 }
function DaemonTurnAssistant(const AResultJson: string; out AText,
  AErr: string): Boolean;
{ R168：跨工作区 resume 守卫（纯；门测直驱）。会话记录的 root 不覆盖当前
  cwd → True。空 root（旧会话）放行，子目录放行。 }
function SessionWorkspaceMismatch(const ASessionRoot, ACwd: string): Boolean;

implementation

uses
  nextpas.core.base,
  nextpas.core.errors,
  nextpas.core.fs,
  nextpas.core.os.env,
  nextpas.core.path,
  nextpas.core.process.sandbox,
  nextpas.core.text.builder,
  nextpas.core.text.conv,
  nextpas.core.text,
  nextpas.core.time,
  code888.version,
  code888.protocol,
  code888.provider,
  code888.provider.model,
  code888.provider.assemble,
  code888.runtime.config,
  code888.provider.routing,
  code888.runtime,
  code888.runtime.env,
  code888.runtime.journal,
  code888.runtime.ops,
  code888.tools.mcp.store,
  code888.session,
  code888.workspace.core,
  code888.cli.format,
  code888.cli.support,
  code888.cli.opencode,
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.json.value,
  code888.server.discover,
  code888.server.udsrpc,
  code888.provider.local,
  code888.provider.sharedauth;

{ L2-A 内点：RPC 回退哨兵（退出码域 0..5 外，永不漏到进程退出码）。 }
const
  kAnalyzeFallbackLocal = -1;
  { P2-159 daemon turn提文本叶常量唯一文本环（三件；DaemonTurnAssistant 三腿同词消费，门测同词钉住） }
  kDaemonTurnNotJsonText = 'daemon turn: result is not JSON';
  kDaemonTurnNotObjectText = 'daemon turn: result is not an object';
  kDaemonTurnMissingAssistantText = 'daemon turn: missing assistant';

{ L2-A 内点：缺席判定（码值或文案；daemon 方法面发出，直驱/生产同源；
  文案只认会话缺席两短语——`not found` 故意不认：`model not found` 等
  -32603 执行期错含该子串，误认即把硬错洗成回退，违“连上后硬错不回退”）。 }
function IsUnknownSessionErr(AErrCode: Integer; const AErrMsg: string): Boolean;
begin
  { -32602 = JSONRPC_INVALID_PARAMS（字面，cf server.rpc；cli 不直引
    server.rpc，常量单源在彼；daemon -32602 只发会话缺席/参数缺失两类，
    码值分支覆盖两者，文案分支只认会话缺席）。
    P2-81 数字码直写收敛（P2-78/79 门测数字码具名单源先例；cli 叶 `uses`
    不扩，保持窄依赖，码值注释保留）： }
  Result := (AErrCode = -32602) { = JSONRPC_INVALID_PARAMS，单源在 server.rpc } or (Pos('unknown session', AErrMsg) > 0) or
    (Pos('sessionId is required', AErrMsg) > 0);
end;

{ L2-A 内点：turn 终态 `{"assistant":...}` 提文本（纯；缺键即 False → 2）。 }
{ P2-159 daemon turn提文本纯函数（叶常量唯一文本环） }
function DaemonTurnNotJsonText: string; inline;
begin
  Result := kDaemonTurnNotJsonText;
end;

function DaemonTurnNotObjectText: string; inline;
begin
  Result := kDaemonTurnNotObjectText;
end;

function DaemonTurnMissingAssistantText: string; inline;
begin
  Result := kDaemonTurnMissingAssistantText;
end;

function DaemonTurnAssistant(const AResultJson: string; out AText,
  AErr: string): Boolean;
var
  Doc: IJsonDocument;
  Root, V: TJsonValue;
begin
  AText := '';
  AErr := '';
  Doc := JsonParse(AResultJson);
  if Doc.HasError then
  begin
    AErr := DaemonTurnNotJsonText;
    Exit(False);
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    AErr := DaemonTurnNotObjectText;
    Exit(False);
  end;
  V := Root.ObjectGet('assistant');
  if not (V.IsValid and (V.Kind = jnkString)) then
  begin
    AErr := DaemonTurnMissingAssistantText;
    Exit(False);
  end;
  AText := V.AsStr.ToString;
  Result := True;
end;

function SessionWorkspaceMismatch(const ASessionRoot, ACwd: string): Boolean;
var
  Root, Cwd: string;
begin
  Result := False;
  if (ASessionRoot = '') or (ACwd = '') then
    Exit;
  Root := PathNormalize(ASessionRoot);
  Cwd := PathNormalize(ACwd);
  if (Root = '') or (Cwd = '') then
    Exit;
  Result := not PathWithinRoot(Root, Cwd);
end;

{ R168：守卫 IO 面（本地与 daemon-prefight 共用）。True=放行；False=已打印
  fail-closed 错误。显式 env 覆盖时打印 warning 并放行。 }
function SessionWorkspaceGuard(const ASessionId, ASessionRoot: string): Boolean;
begin
  Result := True;
  if not SessionWorkspaceMismatch(ASessionRoot, GetCwd) then
    Exit;
  if GetEnv('CODE888_ALLOW_WORKSPACE_MISMATCH') = '1' then
  begin
    WriteLn(StdErr, 'warning: session ' + ASessionId + ' belongs to ' +
      ASessionRoot + '; continuing in ' + GetCwd +
      ' (CODE888_ALLOW_WORKSPACE_MISMATCH=1)');
    Exit;
  end;
  WriteLn(StdErr, 'error: session ' + ASessionId +
    ' belongs to workspace ' + ASessionRoot + ', not ' + GetCwd);
  WriteLn(StdErr, 'hint: run from the session workspace, start a fresh ' +
    'session (-s), or set CODE888_ALLOW_WORKSPACE_MISMATCH=1 to override');
  Result := False;
end;

{ L2-A 内点：经 UDS 走 daemon turn 一次（D3 同连接两阶段：先 `state/get`
  单快照形暖加载触发 daemon 侧磁盘真相载入（server 会话内存逐连接隔离，
  跨连接暖加载无效），再同连接 `turn/run`；会话消解纯本地零写，FindRecent
  只读；成功不写本地 store，真相归 daemon；回退仅缺席/不可达/未知，
  其余硬错按码退出，永不静默回退）。 }
{ R74：builtin provider 判定——fake/replay 不连任何服务，回的是固定文本。
  零配置首次运行时它会让用户以为模型答复了（四家里只有本仓产出这种假成功）。 }
function IsBuiltinProviderName(const AName: string): Boolean;
var
  L: string;
begin
  L := CanonicalProviderFamily(AName);
  Result := (L = 'fake') or (L = 'replay');
end;

{ R78：零配置时一次说清**全部**可行路径，而不是只提登录。

  实测对比（R74–R77 基线）：opencode 零配置有内置免费档能真出结果；我们不做
  免费档（要付费），所以零配置下 fake 这条路必须**可操作**——用户看完提示就
  能挑一条照做，而不是只知道「该配东西」。

  三条路径覆盖三种真实处境：
    A. 本机已经/愿意跑模型（不花钱、数据不出机）
    B. 已有某家厂商的 key（绝大多数有账号的人）
    C. 想用交互式向导（不想记命令的人）

  每条都给可直接粘贴的命令。只在 builtin provider 时输出。 }
{ R185：无 code888 模型时，发现本机 opencode 的 provider/model/baseURL，
  只提示一键导入，不打印 key、不改任何文件。解析单源在
  code888.cli.opencode。 }
function OpenCodeImportHint: string;
var
  Ep: TOpencodeEndpoint;
  Err: string;
begin
  Result := '';
  if not DiscoverOpencodeEndpoint(Ep, Err) then
    Exit;
  Result := 'note: found opencode config: ' + Ep.Provider + '/' + Ep.ModelId +
    ' at ' + CliSafeEndpoint(Ep.BaseURL) + #10 +
    '      import it: code888 init --import opencode';
end;

function CliBuiltinProviderNotice(const AName: string): string;
var
  L, Hint: string;
begin
  L := CanonicalProviderFamily(AName);
  Result := 'note: provider "' + AName + '" is the builtin ' + L +
    ' provider — it does not contact any model; this reply is fixed text.';
  Result := Result + #10 + 'no model is configured yet. three ways to get real replies:';
  Result := Result + #10 + '  A. run a model on this machine (free, stays local):';
  Result := Result + #10 + '       ollama serve';
  Result := Result + #10 + '       code888 analyze "hello"     # auto-detected, no key needed';
  Result := Result + #10 + '  B. use a provider you already have a key for:';
  Result := Result + #10 + '       code888 login anthropic     # or openai | gemini | grok';
  Result := Result + #10 + '       echo $KEY | code888 login anthropic --api-key-stdin';
  Result := Result + #10 + '       export CODE888_CLAUDE_API_KEY=...';
  Result := Result + #10 + '  C. let the guided setup pick for you:';
  Result := Result + #10 + '       code888 init               # interactive (needs a TTY)';
  Result := Result + #10 + '       code888 init --non-interactive   # no TTY: writes a smoke config';
  Hint := OpenCodeImportHint;
  if Hint <> '' then
    Result := Result + #10 + Hint;
  Result := Result + #10 + 'check what is configured: code888 auth status';
end;

function CliAnalyzeRpcAttempt(const APrompt: string; ASessMode: TCliSessionMode;
  const ASessId: string): Integer;
var
  Home, WKey, SessIdEff, Recent, Sock, Tok, Txt, Err, GuardRoot: string;
  CreateRoot: string;
  Turn: TUdsRpcResult;
begin
  Home := Code888Home;
  WKey := EncodeWorkspaceKey(GetCwd);
  case ASessMode of
    csmSessionId:
      SessIdEff := ASessId;
    csmResume:
      begin
        SessIdEff := ASessId;
        { R168：RPC 先于本地装载；daemon 若允许宽松 root，必须在这里
          先做同一守卫，否则 `-r` 会绕过 fail-closed。只读 meta，不装载事件。 }
        if TrySessionRootById(Home, ASessId, GuardRoot) then
          if not SessionWorkspaceGuard(ASessId, GuardRoot) then
            Exit(1);
      end;
    csmContinue:
      begin
        Recent := FindRecentSessionId(Home, WKey);
        if Recent = '' then
        begin
          WriteLn(StdErr, 'error: no recent session under workspace');
          Exit(1);
        end;
        SessIdEff := Recent;
      end;
  else
    SessIdEff := 'cli-analyze';
  end;
  Sock := DiscoverDefaultSockPath(Home);
  if Sock = '' then
    Exit(kAnalyzeFallbackLocal);
  Tok := UdsLocalToken(Home);
  { R219：`-s <新 id>` 首轮允许 daemon 用 cwd 建会话（同连接 create→turn），
    这样首轮就有工具；`-r` 未知仍不创建（resume 语义是 load）。 }
  CreateRoot := '';
  if ASessMode = csmSessionId then
    CreateRoot := GetCwd;
  Turn := UdsAnalyzeTurn(Sock, Tok, SessIdEff, APrompt, CreateRoot);
  if not Turn.Reached then
    Exit(kAnalyzeFallbackLocal);
  if Turn.Ok then
  begin
    if not DaemonTurnAssistant(Turn.ResultJson, Txt, Err) then
    begin
      WriteLn(StdErr, 'error: analyze: daemon: ', Err);
      Exit(2);
    end;
    WriteLn(Txt);
    Exit(0);
  end;
  if IsUnknownSessionErr(Turn.ErrorCode, Turn.ErrorMessage) then
    Exit(kAnalyzeFallbackLocal);
  WriteLn(StdErr, 'error: analyze: daemon: ', Turn.ErrorMessage,
    ' (code ', Turn.ErrorCode, ')');
  Exit(AnalyzeTurnErrToExit(Turn.ErrorCode, Turn.ErrorMessage));
end;

{ T-32：本地续跑前提示运行层 journal 残留（只提示，不自动重放；RPC 路径
  由 daemon 侧负责）。journal 缺失/不可读 = 无提示（恢复是增强不是门）。 }
procedure NotifyUnfinishedTurns(const ASess: TSession);
var
  L: TRunJournalUnfinishedArray;
begin
  if (ASess = nil) or (not ASess.PersistEnabled) or
    (ASess.PersistDir = '') then
    Exit;
  try
    L := RunJournalScan(ASess.Id, ASess.PersistDir);
  except
    Exit;
  end;
  if Length(L) = 0 then
    Exit;
  WriteLn(StdErr, 'note: session ', ASess.Id, ' has ', Length(L),
    ' unfinished turn(s); run ''code888 session recover --session ',
    ASess.Id, ''' to inspect');
end;

function CliAnalyze(const ARest: array of string; SessMode: TCliSessionMode;
  const SessId: string; ACfg: TConfig; const Fmt: string; ToolsWanted: Boolean;
  const AllowCls, DenyCls: TPClassSet; const ReqProfile, ReqSandbox: string;
  const ReqProvider: string; ProvSeen: Boolean;
  ProfileParsed: TPermissionProfile; ALocalWanted,
  AExplicitConfig: Boolean; const ReqModel: string;
  const ReqEffort: string;
  AProviderSwitchJustified: Boolean): Integer;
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
  LocalNotice: string;
  LocalModelName: string;
  SharedCred: TSharedCredential;
  LocalEp: TLocalModelEndpoint;
  EffModel, EffModelChecked, EffEffort, ModelErr, ModelEcho: string;
  SelModel, SelEffort: string;
  LConfigModel, LConfigEffort, LRecModel, LRecEffort: string;
  SmallProviderName: string;
  MainProv, SmallProv: TLLMProvider;
  LRes: TResilienceCache;
  LChain: TLLMProvider;
  Route: TModelTaskRoute;
  EffProfileParsed: TPermissionProfile;
  EffSandboxStr: string;
  MatchOK: Boolean;
  RpcRc: Integer;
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
  { L2-A 切流：bare + plain 才 RPC（D5 旗域纯判定）；回退哨兵即走本地老路，
    本地 store 只在本地路径内写，RPC 成功零写（D3 真相归 daemon）。 }
  if ShouldAnalyzeUseRpc(ALocalWanted, Fmt, ToolsWanted, AllowCls, DenyCls,
    ReqProfile, ReqSandbox, ProvSeen, AExplicitConfig) then
  begin
    RpcRc := CliAnalyzeRpcAttempt(Prompt, SessMode, SessId);
    if RpcRc <> kAnalyzeFallbackLocal then
      Exit(RpcRc);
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
          WriteLn(StdErr, CliSessionCorruptText(E.Message));
          Exit(2);
        end;
        on E: ESessionError do
        begin
          WriteLn(StdErr, CliSessionErrText(E));
          Exit(1);
        end;
        on E: Exception do
        begin
          WriteLn(StdErr, CliSessionErrText(E.Message));
          Exit(2);
        end;
      end;
    csmResume:
      try
        Sess := LoadSessionById(Home, SessId);
      except
        on E: ESessionNotFound do
        begin
          WriteLn(StdErr, CliSessionNotFoundText(SessId));
          Exit(1);
        end;
        on E: ESessionCorrupt do
        begin
          WriteLn(StdErr, CliSessionCorruptText(E.Message));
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
            WriteLn(StdErr, CliSessionNotFoundText(Recent));
            Exit(1);
          end;
          on E: ESessionCorrupt do
          begin
            WriteLn(StdErr, CliSessionCorruptText(E.Message));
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
        WriteLn(StdErr, CliSessionCorruptText(E.Message));
        Exit(2);
      end;
      on E: ESessionError do
      begin
        WriteLn(StdErr, CliSessionErrText(E));
        Exit(1);
      end;
      on E: Exception do
      begin
        WriteLn(StdErr, CliSessionErrText(E.Message));
        Exit(2);
      end;
    end;
  end;
  NotifyUnfinishedTurns(Sess);
  { R76：零配置时先看本机有没有在跑的模型服务（Ollama / llama.cpp / LM Studio）。
    只在**没有任何凭据**时参与决策——凭据优先是既有契约，本地发现只是
    在「本来要回落到 fake」的那个空隙里换成一个真能用的东西。
    探测失败 = 不存在，静默继续走 fake，不报错。 }
  LocalNotice := '';
  { R127：**续会话也要能复用本机模型**。

    实测缺陷：第 1 次 `analyze` 自动拉起 ollama 并用上本机模型，会话记下
    `openai_compat`；第 2 次同一会话直接报
    `provider "openai_compat" requires CODE888_OPENAI_API_KEY`——
    因为续会话分支只取名字，**没有把端点与占位 key 重新注入**。

    用户看到的是「第一次好好的，第二次就报错」。这不是测量问题，是功能坏了。

    修法：把「本机模型探测」从「首轮才有」放宽到「只要还没注入过端点」。
    仍然只在本机回环上探测，不会碰远端。
  }
  if (not ProvSeen) and (ConfiguredProviderName = 'fake') and
     ((Sess.ProviderName = '') or (Sess.ProviderName = 'openai_compat')) then
  begin
    if DetectLocalModel(LocalEp) then
    begin
      { 走既有注入通道：本地服务是 OpenAI 兼容的，不需要第二套 provider。
        API key 给一个占位值——Ollama 等本地服务不校验，但不给会让装配层
        走「缺 key fail-closed」分支。 }
      { R84：必须问本机服务**它有哪些模型**。openai_compat 的缺省模型名是
        `gpt-4o-mini`（OpenAI 的），发给真 ollama 会 404——而替身永远接受任何
        名字，所以只有接真 ollama 才暴露。 }
      LocalModelName := QueryLocalModelName(LocalEp);
      if LocalModelName = '' then
        LocalNotice := 'note: a local model server is running at ' +
          LocalEp.BaseURL + ' but it has no models; pull one first: ' +
          'ollama pull llama3.2'
      else
      begin
        SetOpenAIProviderConfig(LocalEp.BaseURL, 'local', LocalModelName, '');
        SetForcedProviderName('openai_compat');
        LocalNotice := LocalModelNotice(LocalEp) + #10 + '  model: ' + LocalModelName;
      end;
    end
    else if FindSharedCredential(SharedCred) and SharedCred.Found then
    begin
      { R85：用户开启了共享（CODE888_SHARE_LOCAL_AUTH=1 / --share-local-auth），
        而本机已有别家的登录身份。**只读、只用于本轮、不落盘**。
        必须说明来源——否则等于偷偷借用了别人的身份。 }
      if SharedCred.ProviderName = 'openai_compat' then
        SetOpenAIProviderConfig('', SharedCred.Credential, '', '')
      else if SharedCred.ProviderName = 'grok' then
        SetOpenAIProviderConfig('', '', '', '');
      SetForcedProviderName(CanonicalProviderName(SharedCred.ProviderName));
      LocalNotice := SharedCredentialNotice(SharedCred);
    end
    else if CanAutoStartLocalModel and TryStartLocalModel(LocalEp) then
    begin
      { R80：ollama **已装但没启动**。拉起它并明确告诉用户——我们改变了
        本机进程状态，不说等于偷偷动手。只拉起，绝不安装或下载。 }
      LocalModelName := QueryLocalModelName(LocalEp);
      if LocalModelName = '' then
        LocalNotice := 'note: started "ollama serve" but it has no models; ' +
          'pull one first: ollama pull llama3.2'
      else
      begin
        SetOpenAIProviderConfig(LocalEp.BaseURL, 'local', LocalModelName, '');
        SetForcedProviderName('openai_compat');
        LocalNotice := LocalModelStartedNotice(LocalEp) + #10 +
          '  model: ' + LocalModelName;
      end;
    end;
  end;
  if ProvSeen then
    EffProviderName := CanonicalProviderName(ReqProvider)
  else if (Sess.ProviderName <> '') and
    (not (IsBuiltinProviderName(Sess.ProviderName) and
          (not IsBuiltinProviderName(ConfiguredProviderName)))) then
    { R81：会话记录的 provider 优先——但**builtin 例外**。
      实测用户路径：零配置跑一次 analyze（会话记下 fake）→ 按引导
      `code888 login anthropic` → 再 analyze，仍然 fake。因为会话记录恒压过
      新出现的凭据，而登录正是我们教用户做的事。
      规则：只有「会话记的是 builtin、配置侧现在有真 provider」时才改用配置。
      显式 --provider、以及会话本来记的就是真 provider 的情况，行为不变。 }
    EffProviderName := Sess.ProviderName
  else
    EffProviderName := ConfiguredProviderName;
  if ProvSeen and (not AProviderSwitchJustified) and
    not CompareResumeProvider(Sess.ProviderName,
    EffProviderName, ProvDriftNote) then
  begin
    WriteLn(StdErr, 'error: provider mismatch: requested ' + ReqProvider +
      ' but session ' + Sess.Id + ' recorded ' + Sess.ProviderName);
    WriteLn(StdErr, 'hint: omit --provider to continue on ' +
      Sess.ProviderName + ', or start a fresh session (new workspace / -s)');
    Exit(1);
  end;
  { T-23 三级来源：CLI 显式 > 会话记录（/model 或上次显式运行）> 配置
    provider.model/effort（env 经 config 层同名覆写）。校验先行，
    非法即 fail-fast，不烧模型。 }
  LConfigModel := '';
  LConfigEffort := '';
  if ACfg <> nil then
  begin
    LConfigModel := Trim(ACfg.GetStr('provider.model'));
    LConfigEffort := LowerCase(Trim(ACfg.GetStr('provider.effort')));
  end;
  EffModel := PickSelectionValue(ReqModel, Sess.ModelName, LConfigModel);
  EffEffort := PickSelectionValue(ReqEffort, Sess.Effort, LConfigEffort);
  EffModelChecked := '';
  if EffModel <> '' then
    if not ValidateModelForProvider(EffProviderName, EffModel,
      EffModelChecked, ModelErr) then
    begin
      WriteLn(StdErr, 'error: --model ', ModelErr);
      Exit(1);
    end;
  if not ValidateEffort(EffEffort, ModelErr) then
  begin
    WriteLn(StdErr, 'error: --effort ', ModelErr);
    Exit(1);
  end;
  EffEffort := NormalizeEffort(EffEffort);
  { 仅显式 CLI 选择落 meta（配置层保持最低优先级，不因一次运行变成
    会话记录）；未给的一侧沿用会话现值，避免清掉 /model 设置。 }
  if (ReqModel <> '') or (ReqEffort <> '') then
  begin
    LRecModel := Sess.ModelName;
    if ReqModel <> '' then
      LRecModel := EffModelChecked;
    LRecEffort := Sess.Effort;
    if ReqEffort <> '' then
      LRecEffort := EffEffort;
    Sess.RecordModelSelection(LRecModel, LRecEffort);
  end;
  Rt := TRuntime.Create;
  try
    { R168：跨工作区 resume 默认 fail-closed。会话 root 不覆盖当前 cwd 时，
      拒绝把 B 的 turn 追加进 A 的会话；显式 env 覆盖才放行并告警。 }
    if not SessionWorkspaceGuard(Sess.Id, Sess.Root) then
      Exit(1);
    try
      MainProv := ResolveNamedProvider(EffProviderName);
      { R113：**把选中的模型真正下发**。

        此前 `--model` 只被校验、只被回显，从未落到 provider 上——也就是说
        「你选了模型」这件事在请求里根本没发生，适配器一直用它自己的缺省值
        （openai 族 = gpt-4o-mini）。接真端点时这不是小问题：模型名错了就
        404；而回显还写着用户选的名字，**界面与事实不一致**。

        走既有单源 `ApplyProviderSelection`（provider.pas 的 T-23 选择面），
        不另写一套探测；无选择面的 fake/replay 返回 False，不编造。 }
      if EffModelChecked <> '' then
        ApplyProviderSelection(MainProv, EffModelChecked, EffEffort);
      LRes := DefaultResilienceCache;
      ApplyResilienceConfig(ACfg, LRes);
      LChain := BuildProductionChain(MainProv, LRes.FallbackNames,
        ResilienceCacheTuning(LRes), AssemblySilentHooks,
        procedure(const AName, AReason: string)
        begin
          WriteLn(StdErr, 'warning: fallback "' + AName + '" skipped: ' +
            AReason);
        end);
      Rt.SetProvider(LChain);
      { 回显真实生效模型（显式 > 适配器实例 > 族缺省；fake 等无选择面
        走族缺省，不编造实例值）。 }
      ModelEcho := EffModelChecked;
      if ModelEcho = '' then
        if TryGetProviderSelection(MainProv, SelModel, SelEffort) then
          ModelEcho := SelModel;
      if ModelEcho = '' then
        ModelEcho := FamilyDefaultModel(EffProviderName);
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
      { T-24：单轮前推进一次 MCP 生命周期（断线重连；无配置零成本）。 }
      try
        OpsMcpTick(GetMcpStore, Int64(GetTickCount64));
      except
      end;
      Rt.RunTurnText(Prompt);
      { R76：主动说明正在用本机模型——否则用户会以为连了云端。
        与 R74 的 fake 提示同形：说清楚来源，stdout 不动。 }
      if LocalNotice <> '' then
        WriteLn(StdErr, LocalNotice);
      { R74：builtin provider（fake/replay）**不是能用的模型**：它对本机回固定
        文本、不连任何服务。只输出 `fake-reply` 会让用户以为是模型回答（实测：
        这正是本仓零配置首次成功的唯一失败点，四家里只有我们产出假成功）。
        在结果**之前**打一行具名提示到 stderr，stdout 保持纯净（管道/脚本不受
        影响）。只在 builtin 时出现，真 provider 零变化。 }
      if IsBuiltinProviderName(EffProviderName) then
        WriteLn(StdErr, CliBuiltinProviderNotice(EffProviderName));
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
          Write('{"event":', EventToJSON(Sess.GetEvent(K)), ',"model":"',
            JsonEscape(ModelEcho), '"}');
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
        WriteLn(StdErr, CliSessionCorruptText(E.Message));
        Exit(2);
      end;
      on E: ESessionError do
      begin
        WriteLn(StdErr, CliSessionErrText(E));
        Exit(2);
      end;
      on E: Exception do
      begin
        WriteLn(StdErr, CliSessionErrText(E.Message));
        Exit(2);
      end;
    end;
  finally
    Rt.Free;
    Sess.Free;
    ACfg.Free;
  end;
end;

function ShouldAnalyzeUseRpc(ALocalWanted: Boolean; const AFmt: string;
  AToolsWanted: Boolean; const AAllowCls, ADenyCls: TPClassSet;
  const AReqProfile, AReqSandbox: string; AProvSeen,
  AExplicitConfig: Boolean): Boolean;
begin
  Result := False;
  if ALocalWanted then
    Exit;
  if (AFmt = 'json') or (AFmt = 'jsonl') then
    Exit;
  if AToolsWanted then
    Exit;
  if (AAllowCls <> []) or (ADenyCls <> []) then
    Exit;
  if (AReqProfile <> '') or (AReqSandbox <> '') then
    Exit;
  if AProvSeen then
    Exit;
  if AExplicitConfig then
    Exit;
  Result := True;
end;

function AnalyzeTurnErrToExit(AErrCode: Integer; const AErrMsg: string): Integer;
begin
  if IsUnknownSessionErr(AErrCode, AErrMsg) then
    Exit(1);
  Exit(2);
end;

end.
