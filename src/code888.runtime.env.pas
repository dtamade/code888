unit code888.runtime.env;
{**
 * runtime 执行环境簇（god-object 拆分：权限/工具上下文 + git-memo + 沙箱 + 钩子触发）。
 * 有 IO 的上下文组装单源（permission 保持纯）；零拷贝委托（记录/数组均为
 * 托管引用计数共享，无逐元复制）。
 * 对照 codex session_env/filter 分层 + opencode permission 装配集中化 +
 * grok-build ToolCallContext 调用期取值：可变上下文调用期解引、扫描失败
 * fail-closed、有界 memo——三家共识，本单元收口。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.time,
  nextpas.core.process.sandbox,
  nextpas.core.thread.intf,
  nextpas.core.fs,
  nextpas.core.git,
  nextpas.core.text.conv,
  code888.protocol,
  code888.session,
  code888.tools,
  code888.tools.base,
  code888.hooks,
  code888.config,
  code888.workspace.permission,
  code888.version;

type
  { 执行环境容器：会话绑定（非拥有）+ 权限/工具上下文 + git-memo 缓存 +
    沙箱档位/超时 + 钩子注册表（非拥有）+ 触发序号 }
  TRuntimeEnv = class
  private
    FSession: TSession;
    FPermCtx: TPermissionContext;
    FToolCtx: TToolContext;
    FReviewKeeper: IInterface;  { D35 复核器保活（方法指针悬垂防线） }
    FGitCfgCache: TGitTargetStatusArray;
    FExecTimeoutMs: Int64;
    { K3-3：fetch 配置帽（tools.fetch_timeout_ms/max_bytes；0=未配走内置缺省） }
    FFetchTimeoutMs: Int64;
    FFetchMaxBytes: Int64;
    FUseBwrap: Boolean;
    FSandboxWritable: TStringArray;
    FHookRegistry: THookRegistry;
    FHookSeq: Integer;
    function NowTs: string;
  public
    constructor Create;
    procedure BindSession(ASession: TSession);
    procedure SetPermissionContext(const ACtx: TPermissionContext);
    procedure SetToolContext(const ACtx: TToolContext);
    procedure SetLogicalRoot(const ARoot: string);
    procedure SetSandboxBwrap(AUse: Boolean);
    procedure SetExecTimeout(AMs: Int64);
    procedure SetFetchTimeout(AMs: Int64);
    procedure SetFetchMaxBytes(AMs: Int64);
    procedure SetSandboxWritable(const AValue: TStringArray);
    { Wave 4 刀 14 (D35)：高风险复核总开关（默认开；关=高风险直行，仍受
      permission/confirm 纵深约束）+ 复核通道注入（keeper 保活） }
    procedure SetReviewHighRisk(AOn: Boolean);
    procedure SetCommandReviewer(const AKeeper: IInterface;
      const AFunc: TCommandReviewFunc);
    procedure ApplySandboxConfig(AUseBwrap: Boolean;
      const AWritable: TStringArray; AExecTimeoutMs: Int64);
    procedure ApplyHookConfig(const ACfg: TConfig);
    procedure InjectToolContextPerTool(const ACancel: ICancellationToken);
    function GitTargetStatusFor(const ALexical: string): TGitConfigStatus;
    function PrepareDecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    procedure SetHookRegistry(AHooks: THookRegistry);
    function FireHook(AType: THookType; const AKind,
      APayload: string): THookFireResult;
    function GetPermCtx: TPermissionContext;
    function GetToolCtx: TToolContext;
    function ToolLogicalRoot: string;
    function PermissionCanonicalRoot: string;
    function PermissionGitConfigStatus: TGitConfigStatus;
    property ExecTimeoutMs: Int64 read FExecTimeoutMs;
    property FetchTimeoutMs: Int64 read FFetchTimeoutMs;
    property FetchMaxBytes: Int64 read FFetchMaxBytes;
    property UseBwrap: Boolean read FUseBwrap;
  end;

function ScanGitRepoConfigStatus(const ARoot: string): TGitConfigStatus;
function BuildDefaultPermissionContext(const AProfile: TPermissionProfile;
  const ACfg: TConfig): TPermissionContext;
function PermissionProfileFromConfig(const ACfg: TConfig): TPermissionProfile;
function CompareResumeExecContext(const ARecProfile, ARecMode, AReqProfile,
  AReqMode: string; out ARecText, AReqText, ANote: string): Boolean;

implementation

uses
  nextpas.core.exception,
  nextpas.core.git.libgit2;

function ScanGitRepoConfigStatus(const ARoot: string): TGitConfigStatus;
var
  Mgr: IGitManager;
  Repo: IGitRepository;
  Ext: IGitRepositoryExt;
  Entries: TGitConfigEntryArray;
  LRepoPath: string;
  I: Integer;
begin
  if Trim(ARoot) = '' then
    Exit(gcsUnknown);
  try
    Mgr := NewGitManager;
    if not Mgr.Initialize then
      Exit(gcsRisky);
    LRepoPath := Mgr.DiscoverRepository(ARoot);
    if LRepoPath = '' then
      Exit(gcsClean);
    Repo := Mgr.OpenRepository(LRepoPath);
    if Repo = nil then
      Exit(gcsRisky);
    Ext := Repo as IGitRepositoryExt;
    Entries := Ext.ConfigEntries;
    for I := 0 to High(Entries) do
      if GitConfigEntryIsExecRisk(Entries[I].Name, Entries[I].Value) then
        Exit(gcsRisky);
    Result := gcsClean;
  except
    Result := gcsRisky;
  end;
end;

function BuildDefaultPermissionContext(const AProfile: TPermissionProfile;
  const ACfg: TConfig): TPermissionContext;
begin
  Result := DefaultPermissionContext;
  Result.Profile := AProfile;
  if ACfg <> nil then
  begin
    Result.ExecAllowlist := ACfg.GetStrArray('tools.exec_allowlist');
    Result.NetAllowlist := ACfg.GetStrArray('tools.net_allowed_domains');
  end;
end;

function PermissionProfileFromConfig(const ACfg: TConfig): TPermissionProfile;
begin
  if ACfg = nil then
    Result := ppUnspecified
  else
    Result := ParsePermissionProfile(ACfg.GetStr('permission.profile'));
end;

function ExecContextText(const AProfile, AMode: string): string;
begin
  Result := 'sandbox_profile=' + AProfile + ' sandbox_mode=' + AMode;
end;

function CompareResumeExecContext(const ARecProfile, ARecMode, AReqProfile,
  AReqMode: string; out ARecText, AReqText, ANote: string): Boolean;
begin
  ARecText := ExecContextText(ARecProfile, ARecMode);
  AReqText := ExecContextText(AReqProfile, AReqMode);
  if (ARecProfile = '') and (ARecMode = '') then
  begin
    ANote := '';
    Result := True;
    Exit;
  end;
  Result := (ARecProfile = AReqProfile) and (ARecMode = AReqMode);
  if Result then
    ANote := ''
  else
    ANote := 'session ' + ARecText + '; current config ' + AReqText +
      '; using current (exec context migrated)';
end;

constructor TRuntimeEnv.Create;
begin
  inherited Create;
  FSession := nil;
  FPermCtx := DefaultPermissionContext;
  FToolCtx.LogicalRoot := '';
  FToolCtx.GitRepo := nil;
  FToolCtx.OnProgress := nil;
  FToolCtx.OnStream := nil;
  FToolCtx.ExecTimeoutMs := 0;
  FToolCtx.Sandbox := Default(TSandboxSpec);
  { D35 默认开：生产 env 恒带复核门；测试/按需经 SetReviewHighRisk 关 }
  FToolCtx.ReviewHighRisk := True;
  FToolCtx.OnReviewCommand := nil;
  FReviewKeeper := nil;
  FExecTimeoutMs := 0;
  FFetchTimeoutMs := 0;
  FFetchMaxBytes := 0;
  FUseBwrap := False;
  FSandboxWritable := nil;
  FHookRegistry := nil;
  FHookSeq := 0;
end;

procedure TRuntimeEnv.BindSession(ASession: TSession);
begin
  FSession := ASession;
end;

function TRuntimeEnv.NowTs: string;
begin
  Result := FormatDateTime('%Y-%m-%dT%H:%M:%S', DateTimeNow);
end;

procedure TRuntimeEnv.SetPermissionContext(const ACtx: TPermissionContext);
begin
  FPermCtx := ACtx;
  if (FPermCtx.GitConfigStatus = gcsUnknown) and (FSession <> nil) and
    (Trim(FSession.Root) <> '') then
    FPermCtx.GitConfigStatus := ScanGitRepoConfigStatus(FSession.Root);
end;

procedure TRuntimeEnv.SetToolContext(const ACtx: TToolContext);
begin
  FToolCtx := ACtx;
end;

procedure TRuntimeEnv.SetLogicalRoot(const ARoot: string);
begin
  FPermCtx.LogicalRoot := ARoot;
  FToolCtx.LogicalRoot := ARoot;
  FPermCtx.CanonicalRoot := '';
  try
    FPermCtx.CanonicalRoot := PathRealPath(ARoot);
  except
    on E: ECore do
      FPermCtx.CanonicalRoot := '';
    on E: ENextPasError do
      FPermCtx.CanonicalRoot := '';
  end;
end;

procedure TRuntimeEnv.SetSandboxBwrap(AUse: Boolean);
begin
  FUseBwrap := AUse;
end;

procedure TRuntimeEnv.SetExecTimeout(AMs: Int64);
begin
  FExecTimeoutMs := AMs;
end;

{ K3-3：fetch 配置帽 setter（0=未配；钳制由工具侧 Resolve* 执行，此处存原值） }
procedure TRuntimeEnv.SetFetchTimeout(AMs: Int64);
begin
  FFetchTimeoutMs := AMs;
end;

procedure TRuntimeEnv.SetFetchMaxBytes(AMs: Int64);
begin
  FFetchMaxBytes := AMs;
end;

procedure TRuntimeEnv.SetSandboxWritable(const AValue: TStringArray);
begin
  FSandboxWritable := AValue;
end;

procedure TRuntimeEnv.SetReviewHighRisk(AOn: Boolean);
begin
  { 模板单源：门禁读 FToolCtx，setter 只写一处 }
  FToolCtx.ReviewHighRisk := AOn;
end;

procedure TRuntimeEnv.SetCommandReviewer(const AKeeper: IInterface;
  const AFunc: TCommandReviewFunc);
begin
  FReviewKeeper := AKeeper;
  FToolCtx.OnReviewCommand := AFunc;
end;

procedure TRuntimeEnv.ApplySandboxConfig(AUseBwrap: Boolean;
  const AWritable: TStringArray; AExecTimeoutMs: Int64);
begin
  FUseBwrap := AUseBwrap;
  FSandboxWritable := AWritable;
  FExecTimeoutMs := AExecTimeoutMs;
end;

procedure TRuntimeEnv.ApplyHookConfig(const ACfg: TConfig);
begin
  if (FHookRegistry <> nil) and (ACfg <> nil) then
    if ACfg.GetBool('hooks.tool_gate', False) then
    begin
      FHookRegistry.SetToolGateEnabled(True);
      FHookRegistry.SetTrustedSources(ACfg.GetStrArray('hooks.trusted_sources'));
    end;
end;

procedure TRuntimeEnv.InjectToolContextPerTool(const ACancel: ICancellationToken);
begin
  FToolCtx.ExecTimeoutMs := FExecTimeoutMs;
  { 本 turn 取消令牌直达工具上下文（Exec 取消 Kill 通道；nil = 旧语义） }
  FToolCtx.Cancel := ACancel;
  if FUseBwrap then
  begin
    FToolCtx.Sandbox := DefaultSandboxSpec;
    if Length(FSandboxWritable) > 0 then
      FToolCtx.Sandbox.Writable := FSandboxWritable
    else if FToolCtx.LogicalRoot <> '' then
    begin
      SetLength(FToolCtx.Sandbox.Writable, 1);
      FToolCtx.Sandbox.Writable[0] := FToolCtx.LogicalRoot;
    end;
  end
  else
    FToolCtx.Sandbox := Default(TSandboxSpec);
end;

function TRuntimeEnv.GitTargetStatusFor(const ALexical: string): TGitConfigStatus;
var
  I: Integer;
  Base, Root: string;
begin
  for I := 0 to High(FGitCfgCache) do
    if FGitCfgCache[I].Target = ALexical then
      Exit(FGitCfgCache[I].Status);
  Base := FToolCtx.LogicalRoot;
  if (FSession <> nil) and (Trim(Base) = '') then
    Base := FSession.Root;
  if (Length(ALexical) > 0) and (ALexical[1] = '/') then
    Root := ALexical
  else if Trim(Base) <> '' then
    Root := Base + '/' + ALexical
  else
    Root := ALexical;
  Result := ScanGitRepoConfigStatus(Root);
  if Length(FGitCfgCache) >= CODE888_GIT_CFG_CACHE_CAP then
  begin
    for I := 1 to High(FGitCfgCache) do
      FGitCfgCache[I - 1] := FGitCfgCache[I];
    SetLength(FGitCfgCache, CODE888_GIT_CFG_CACHE_CAP);
  end
  else
    SetLength(FGitCfgCache, Length(FGitCfgCache) + 1);
  FGitCfgCache[High(FGitCfgCache)].Target := ALexical;
  FGitCfgCache[High(FGitCfgCache)].Status := Result;
end;

function TRuntimeEnv.PrepareDecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
var
  Info: TGitCommandInfo;
  Source: string;
begin
  Result := FPermCtx;
  Result.CallInput := AInput;
  Source := ExecInputCandidate(ASpec, Result);
  Info := GitCommandInfo(Source);
  if Info.CTarget <> '' then
  begin
    GitTargetStatusFor(Info.CTarget);
    Result.GitTargetStatuses := FGitCfgCache;
  end;
end;

procedure TRuntimeEnv.SetHookRegistry(AHooks: THookRegistry);
begin
  FHookRegistry := AHooks;
end;

function TRuntimeEnv.FireHook(AType: THookType; const AKind,
  APayload: string): THookFireResult;
var
  Ev: TEvent;
begin
  Result := hfrContinue;
  if FHookRegistry = nil then
    Exit;
  Inc(FHookSeq);
  Ev := MakeEvent('h' + IntToStr(FHookSeq), NowTs, 'runtime', AKind, APayload);
  Result := FHookRegistry.Fire(AType, Ev, FSession);
end;

function TRuntimeEnv.GetPermCtx: TPermissionContext;
begin
  Result := FPermCtx;
end;

function TRuntimeEnv.GetToolCtx: TToolContext;
begin
  Result := FToolCtx;
end;

function TRuntimeEnv.ToolLogicalRoot: string;
begin
  Result := FToolCtx.LogicalRoot;
end;

function TRuntimeEnv.PermissionCanonicalRoot: string;
begin
  Result := FPermCtx.CanonicalRoot;
end;

function TRuntimeEnv.PermissionGitConfigStatus: TGitConfigStatus;
begin
  Result := FPermCtx.GitConfigStatus;
end;

end.
