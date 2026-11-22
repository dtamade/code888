unit code888.runtime.hosts;
{**
 * runtime host 适配器簇（God-object 拆分：TRuntime 瘦身）。
 * 原 code888.runtime 内三适配器（Subagent/Turn/Request）迁此单源；
 * 薄转发零业务逻辑，复用证据见各方法注释。
 * 宿主可变/组合能力经 Ops 端口调用期解引（live，不快照）；
 * 稳定协作件经 Shared 记录零拷贝共享（对象引用，无逐元复制）。
 * 对照 codex/opencode/grok-build 三家择优见 runtime 文档。
 * 资源/异常路径：不持会话/provider 拥有权；构造期不分配堆；
 * 异常沿用各单源语义（预算/取消/传输），本单元不吞错。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.git.intf,
  nextpas.core.thread.intf,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.tools,
  code888.tools.base,
  code888.workspace.permission,
  code888.hooks,
  code888.runtime.env,
  code888.runtime.subagent,
  code888.runtime.budget,
  code888.runtime.retry,
  code888.runtime.sched,
  code888.tools.flock,
  code888.runtime.state,
  code888.runtime.activity,
  code888.runtime.turn,
  code888.runtime.request,
  code888.runtime.steer,
  code888.runtime.jobs;

type
  { 稳定协作件共享（Create 期一次装配；对象身份稳定，引用零拷贝） }
  THostShared = record
    Retry: TRuntimeRetry;
    State: TRuntimeState;
    Budget: TRuntimeBudget;
    Env: TRuntimeEnv;
    SubReg: TSubagentRegistry;
    Steer: TSteerBox;
    JobReg: TJobRegistry;
    Interject: TSteerBox;
  end;

  { 子代理宿主组合口（TRuntime 私有实现，调用期解引） }
  ISubagentOps = interface
    ['{A1B2C3D4-E5F6-47A8-B9C0-D1E2F3888001}']
    function GetSession: TSession;
    function GetProvider: TLLMProvider;
    procedure Drain(const AComp: ILLMCompletion;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array);
    function GetTools: TToolSpecArray;
    procedure InjectCtx;
    function AcquireCtx: TToolContext;
    function HasConfirm: Boolean;
    function AskConfirm(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string;
      out AAlways: Boolean): Boolean;
    function ApprovalHas(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovalPut(const AKey: string; AApproved: Boolean);
    { F-F：always 前缀键沉淀（窄桥自宿主共享面取）。 }
    function ApprovalPutAlways(const AKey: string;
      AApproved: Boolean): Boolean;
    function GetRestart: TRuntimeRestartCallback;
    function NowStr: string;
    { T-21：系统提示/项目指令装配结果（空串 = 零注入） }
    function GetSystemText: string;
  end;

  { Turn 宿主组合口（同上） }
  ITurnOps = interface
    ['{A1B2C3D4-E5F6-47A8-B9C0-D1E2F3888002}']
    function GetSession: TSession;
    function GetTools: TToolSpecArray;
    function ApprovalHas(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovalPut(const AKey: string; AApproved: Boolean);
    { F-F：always 前缀键沉淀（窄桥自宿主共享面取）。 }
    function ApprovalPutAlways(const AKey: string;
      AApproved: Boolean): Boolean;
    function HasConfirm: Boolean;
    function AskConfirm(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string;
      out AAlways: Boolean): Boolean;
    procedure InjectCtx;
    function AcquireCtx: TToolContext;
    function FinishText(const AReason: string): Boolean;
    function DoomAsk(const ACalls: TToolCallArray): Boolean;
    function RequestFold(const AMsgs: array of TMessage;
      const ATools: array of TToolSpec;
      out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array): Boolean;
    { K74 异步 turn：取一台 request 簇的「请求→折叠」状态机（可带泵面挂起）。
      与 RequestFold 同一份判定，后者是它的同步驱动。 }
    function NewRequestMachine(const AMsgs: array of TMessage;
      const ATools: array of TToolSpec): TRequestMachine;
    function NowStr: string;
    procedure SetStateByOrd(AState: Integer);
    { MC3 活动视图：turn 开始/终态收口（实现=ops 共享状态）。 }
    procedure ActivityBegin(const ATurnId: string);
    procedure ActivityEnd(ACancelled: Boolean);
    procedure ActivityAttempt(AAttempt: Integer);
  end;

  { 请求宿主组合口（同上） }
  IRequestOps = interface
    ['{A1B2C3D4-E5F6-47A8-B9C0-D1E2F3888003}']
    function GetSession: TSession;
    function GetProvider: TLLMProvider;
    procedure Observe(const ADelta: TStreamDelta);
    procedure Notify;
    function GetCompBudget: Integer;
    procedure DecCompBudget;
    function DoCompaction: Boolean;
    { Wave 3 刀 9：预算化自动压缩面 }
    function CompactionAutoDue(const AMsgs: array of TMessage): Boolean;
    function CompactionSucceedAuto: Boolean;
    procedure DoFail;
    { T-21：系统提示/项目指令装配结果（空串 = 零注入） }
    function GetSystemText: string;
    { MC3：请求 attempt 变化（活动视图）。 }
    procedure ActivityAttempt(AAttempt: Integer);
  end;

  { 重试宿主基类（五函数组合单源：FShared.Retry 零拷贝引用；
    主子同执行器；锁差异保留在派生/成员宿主加锁委托） }
  TRetryHostBase = class(TInterfacedObject)
  protected
    FShared: THostShared;
  public
    constructor Create(const AShared: THostShared);
    function RetryMaxRetries: Integer;
    function RetryIsRetryable(const E: ELLMError): Boolean;
    function RetryDelayFor(const E: ELLMError; AAttempt: Integer): Int64;
    function RetryBackoffFor(AAttempt: Integer): Int64;
    procedure RetryStreamEvent(const AReason: string; AAttempt, AMax: Integer;
      ADelayMs: Int64);
    procedure RetryResumed;
    function RetryExecutor: TRuntimeRetry;
  end;

  { ISubagentHost 宿主端适配器（纯转发零逻辑；可变经 Ops 实时读；
    重试五函数经基类组合单源） }
  TRuntimeSubagentHost = class(TRetryHostBase, ISubagentHost)
  private
    FOps: ISubagentOps;
  public
    constructor Create(const AShared: THostShared; AOops: ISubagentOps);
    function ChatComplete(const AMessages: TMessageArray;
      const ATools: TToolSpecArray): ILLMCompletion;
    procedure DrainObserved(const AComp: ILLMCompletion;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMsList: TInt64Array);
    function ProviderMaxRetries: Integer;
    function ErrorRetryable(const E: ELLMError): Boolean;
    function RetryDelayMs(const E: ELLMError; AAttempt: Integer): Int64;
    function BackoffMs(AAttempt: Integer): Int64;
    function TurnCancel: ICancellationSource;
    function CancelPendingNow: Boolean;
    procedure StreamRetryEvent(const AReason: string;
      AAttempt, AMax: Integer; ADelayMs: Int64);
    procedure StreamResumed;
    function RestartCallback: TRuntimeRestartCallback;
    function NextMessageId: string;
    function BudgetExhausted: Boolean;
    function AllTools: TToolSpecArray;
    function DecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    function AcquireToolCtx: TToolContext;
    function AcquireExecCtx: TExecCtx;
    function FireHook(AType: THookType; const AKind: string;
      const APayload: string): THookFireResult;
    function HasConfirmCallback: Boolean;
    function ConfirmAsk(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string;
      out AAlways: Boolean): Boolean;
    function ApprovalCheck(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovePut(const AKey: string; AApproved: Boolean);
    { F-F：always 前缀键沉淀（TRuntimeSubagentHost 薄转发 FOps）。 }
    function ApprovePutAlways(const AKey: string;
      AApproved: Boolean): Boolean;
    procedure AuditPlanDecision(const ACallId, AToolName: string;
      AApproved: Boolean; const AFeedback: string);
    function MaxToolRounds: Integer;
    procedure BudgetDeduct(ATokens, ATools: Int64);
    function WeightedTokens(
      const ADeltas: specialize TArray<TStreamDelta>): Int64;
  end;

  { Wave 3 刀 10：ICheckpointHost git 实现（root + 懒 git；
    异常一律转 False/空 → 轨迹模式退化；构造期不碰磁盘；IsTracked
    不确定时取 True（永不误删）） }
  TRuntimeCheckpointHost = class(TInterfacedObject, ICheckpointHost)
  private
    FRoot: string;
    function OpenRepo(out ARepo: IGitRepository): Boolean;
    function RepoDirtyPaths(ARepo: IGitRepository;
      out AAbsPaths: TStringArray): Boolean;
  public
    constructor Create(const ARoot: string);
    function WorkRoot: string;
    function ResolvePath(const ARel: string): string;
    function ToRel(const AAbsPath: string; out ARel: string): Boolean;
    function ListDirtyFiles(out AAbsPaths: TStringArray): Boolean;
    function GetHeadOid(out AOid: string): Boolean;
    function GetIndexDigest(out ADigest: string): Boolean;
    function GetWorkdirPatch(out APatch: string): Boolean;
    function IsTracked(const AAbsPath: string): Boolean;
    function RestoreTracked(const AHeadOid: string; out AErr: string): Boolean;
  end;

  { Wave 4 刀 14 (D35)：provider 直连命令复核器（第二模型通道的生产实现：
    同一 provider 上独立 reviewer prompt 单回合问答；verdict 保守解析见
    tools.exec ParseReviewVerdict；异常/空回一律 False 交调用方 fail-closed。
    不同物理模型由装配点绑定便宜 variant 兑现，本类只管“第二次问”。) }
  TProviderCommandReviewer = class(TInterfacedObject)
  private
    FProvider: TLLMProvider;
  public
    constructor Create(const AProvider: TLLMProvider);
    { TCommandReviewFunc 具名实现（env 经方法指针持有，本实例由 env keeper 保活） }
    function ReviewCommand(const ACmd: string; out AApproved: Boolean): Boolean;
  end;

  { ITurnHost 宿主端适配器（同上）。
    K2：类声明须显式列出全部小接口——FPC QueryInterface 只应答显式列出的
    IID，不应答继承链祖先（实证），仅列 ITurnHost 会使 runner 构造期拒收。 }
  TRuntimeTurnHost = class(TInterfacedObject, code888.runtime.turn.ITurnHost,
    code888.runtime.turn.IBudgetHost, code888.runtime.turn.IApprovalHost,
    code888.runtime.turn.IToolCtxHost, code888.runtime.turn.IHookHost,
    code888.runtime.turn.IDrainHost, code888.runtime.turn.IContextHost,
    code888.runtime.turn.IRequestHost, code888.runtime.turn.IFinishHost,
    code888.runtime.turn.ITeamHost, code888.runtime.activity.IActivityHost,
    { K74：可选能力面——turn 编排据此拿 request 簇那台状态机并令其在流上
      挂起。独立于 IRequestHost 继承链，故既有实现者（含测试替身）零改动。 }
    code888.runtime.turn.IRequestMachineFactory)  private
    FShared: THostShared;
    FSubHost: ISubagentHost;
    FOps: ITurnOps;
    { E1：agent lane 准入门（nil=进程共享默认门；测试经 SetSchedGate 注入） }
    FGate: TSchedGate;
    { E3：文件 lane 路径锁表（nil=进程共享默认表；测试经 SetSchedGate 注入） }
    FPathLocks: TPathLockTable;
  public
    constructor Create(const AShared: THostShared;
      ASubHost: ISubagentHost; AOops: ITurnOps);
    procedure SetSchedGate(AGate: TSchedGate);
    procedure SetPathLocks(ATbl: TPathLockTable);
    procedure ActivityBegin(const ATurnId: string);
    procedure ActivityEnd(ACancelled: Boolean);
    procedure ActivityAttempt(AAttempt: Integer);
    function Session: TSession;
    function BudgetMgr: TRuntimeBudget;
    function StateMgr: TRuntimeState;
    function SubHost: ISubagentHost;
    function ApprovalHas(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovalPut(const AKey: string; AApproved: Boolean);
    { F-F：always 前缀键沉淀（TRuntimeTurnHost 薄转发 FOps）。 }
    function ApprovalPutAlways(const AKey: string;
      AApproved: Boolean): Boolean;
    function HasConfirmCallback: Boolean;
    function ConfirmAsk(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string;
      out AAlways: Boolean): Boolean;
    procedure InjectToolContext;
    function AcquireToolCtx: TToolContext;
    function AcquireExecCtx: TExecCtx;
    function PrepareDecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    function FireHook(AType: THookType; const AKind: string;
      const APayload: string): THookFireResult;
    procedure DeductBudget(ATokens, ATools: Int64);
    function WeightedTokens(
      const ADeltas: specialize TArray<TStreamDelta>): Int64;
    procedure AppendTurnFinished(const AReason: string);
    function FinishWithText(const AReason: string): Boolean;
    function AskIfDoomLoop(const ACalls: TToolCallArray): Boolean;
    function RegisterSubagentStart(const ACall: TToolCall;
      const ATs: string): Integer;
    procedure RegisterSubagentEnd(AIndex: Integer; const AOutput: string;
      AOk, ACancelled: Boolean);
    { Wave 2 刀 6：team 并行扇出读登记簿 }
    function SubagentRegistry: TSubagentRegistry;
    { Wave 2 刀 7：后台任务注册表 }
    function JobRegistry: TJobRegistry;
    { E1：agent lane 准入门（调用期解引；默认进程共享门） }
    function SchedGate: TSchedGate;
    { E3：文件 lane 路径锁表（调用期解引；默认进程共享表） }
    function PathLocks: TPathLockTable;
    { Wave 2 刀 7：后台完成项取用并落会话消息；无新完成=False }
    function DrainJobs(out AMsg: TMessage): Boolean;
    { Wave 2 刀 8：插话取用并落会话消息；空=False }
    function DrainInterject(out AMsg: TMessage): Boolean;    function NowTs: string;
    function RequestAndFoldResilient(const AMsgs: array of TMessage;
      const ATools: array of TToolSpec;
      out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array): Boolean;
    { K74：可选能力面 IRequestMachineFactory 的实现（拿 request 簇状态机） }
    function NewRequestMachine(const AMsgs: array of TMessage;
      const ATools: array of TToolSpec): TRequestMachine;
    function AllTools: TToolSpecArray;
    procedure SetStateByEnum(AState: Integer);
    function CancelPending: Boolean;
    { Wave 2 刀 5: 取用 steer 盒队首并落会话消息；空=False }
    function DrainSteer(out AMsg: TMessage): Boolean;
  end;

  { IRequestHost 宿主端适配器（同上；重试五函数经基类组合与子代理同源） }
  TRuntimeRequestHost = class(TRetryHostBase, code888.runtime.request.IRequestHost,
    code888.runtime.activity.IActivityHost)
  private
    FOps: IRequestOps;
  public
    constructor Create(const AShared: THostShared; AOops: IRequestOps);
    function Session: TSession;
    function RetryMgr: TRuntimeRetry;
    function StateMgr: TRuntimeState;
    function ChatComplete(const AMessages: array of TMessage;
      const ATools: array of TToolSpec): ILLMCompletion;
    procedure ObserveDelta(const ADelta: TStreamDelta);
    procedure NotifyRestart;
    function CompactionBudget: Integer;
    procedure DecCompactionBudget;
    function CompactionSucceed: Boolean;
    function CompactionAutoDue(const AMsgs: array of TMessage): Boolean;
    function CompactionSucceedAuto: Boolean;
    procedure SetFailed;
    { MC3：请求重试 attempt 变化（活动视图新 attempt 重置 live 块）。
      Begin/End 由 turn 宿主负责；请求宿主只实现 attempt（接口完整性）。 }
    procedure ActivityAttempt(AAttempt: Integer);
    procedure ActivityBegin(const ATurnId: string);
    procedure ActivityEnd(ACancelled: Boolean);
  end;

implementation

uses
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.git,
  nextpas.core.git.base,
  nextpas.core.git.libgit2,
  nextpas.core.path,
  nextpas.core.text.conv,
  code888.tools.exec;

{ T-21：出站单源前置系统文本（空串 = 原样返回，零拷贝路径）。
  系统文本以域 mrSystem 消息承载，经各协议族既有 mrSystem 映射出站；
  内部工具提示（review/optimize/compaction）不走 ChatComplete，故不受注入。 }
function PrependSystemText(const AText: string;
  const AMessages: array of TMessage): TMessageArray;
var
  I: Integer;
begin
  if AText = '' then
  begin
    SetLength(Result, Length(AMessages));
    for I := 0 to High(AMessages) do
      Result[I] := AMessages[I];
    Exit;
  end;
  SetLength(Result, Length(AMessages) + 1);
  Result[0] := MakeTextMessage('', mrSystem, AText);
  for I := 0 to High(AMessages) do
    Result[I + 1] := AMessages[I];
end;

{ TRuntimeCheckpointHost }

constructor TRuntimeCheckpointHost.Create(const ARoot: string);
begin
  inherited Create;
  FRoot := ExcludeTrailingPathDelimiter(ARoot);
end;

function TRuntimeCheckpointHost.WorkRoot: string;
begin
  Result := FRoot;
end;

function TRuntimeCheckpointHost.ResolvePath(const ARel: string): string;
begin
  Result := PathJoin2(FRoot, ARel);
end;

function TRuntimeCheckpointHost.ToRel(const AAbsPath: string;
  out ARel: string): Boolean;
var
  Prefix: string;
begin
  Result := False;
  ARel := '';
  if FRoot = '' then
    Exit;
  Prefix := IncludeTrailingPathDelimiter(FRoot);
  if Copy(AAbsPath, 1, Length(Prefix)) <> Prefix then
    Exit;
  ARel := Copy(AAbsPath, Length(Prefix) + 1, MaxInt);
  Result := ARel <> '';
end;

function TRuntimeCheckpointHost.OpenRepo(out ARepo: IGitRepository): Boolean;
var
  Mgr: IGitManager;
  RepoPath: string;
begin
  Result := False;
  ARepo := nil;
  if FRoot = '' then
    Exit;
  try
    Mgr := NewGitManager;
    if not Mgr.Initialize then
      Exit;
    RepoPath := Mgr.DiscoverRepository(FRoot);
    if RepoPath = '' then
      Exit;
    ARepo := Mgr.OpenRepository(RepoPath);
    Result := ARepo <> nil;
  except
    ARepo := nil;
    Result := False;
  end;
end;

function TRuntimeCheckpointHost.RepoDirtyPaths(ARepo: IGitRepository;
  out AAbsPaths: TStringArray): Boolean;
var
  Filter: TGitStatusFilter;
  Entries: TGitStatusEntryArray;
  I: Integer;
  Base: string;
begin
  Result := False;
  SetLength(AAbsPaths, 0);
  try
    Filter.IncludeUntracked := True;
    Filter.IncludeIgnored := False;
    Filter.WorkingTreeOnly := False;
    Filter.IndexOnly := False;
    Entries := (ARepo as IGitRepositoryExt).StatusDetailed(Filter);
    Base := ExcludeTrailingPathDelimiter(ARepo.WorkDir);
    if Base = '' then
      Base := FRoot;
    SetLength(AAbsPaths, Length(Entries));
    for I := 0 to High(Entries) do
      AAbsPaths[I] := PathJoin2(Base, Entries[I].Path);
    Result := True;
  except
    SetLength(AAbsPaths, 0);
    Result := False;
  end;
end;

function TRuntimeCheckpointHost.ListDirtyFiles(
  out AAbsPaths: TStringArray): Boolean;
var
  Repo: IGitRepository;
begin
  Result := False;
  SetLength(AAbsPaths, 0);
  if not OpenRepo(Repo) then
    Exit;
  Result := RepoDirtyPaths(Repo, AAbsPaths);
end;

function TRuntimeCheckpointHost.GetHeadOid(out AOid: string): Boolean;
var
  Repo: IGitRepository;
begin
  Result := False;
  AOid := '';
  if not OpenRepo(Repo) then
    Exit;
  try
    if Repo.IsEmpty then
      Exit;
    AOid := Repo.HeadCommit.OIDString;
    Result := AOid <> '';
  except
    AOid := '';
    Result := False;
  end;
end;

function TRuntimeCheckpointHost.GetIndexDigest(out ADigest: string): Boolean;
var
  Repo: IGitRepository;
  Filter: TGitStatusFilter;
  Entries: TGitStatusEntryArray;
  I, Staged: Integer;
  Oid, Acc: string;
begin
  Result := False;
  ADigest := '';
  if not OpenRepo(Repo) then
    Exit;
  try
    if not GetHeadOid(Oid) then
      Oid := '';
    Filter.IncludeUntracked := False;
    Filter.IncludeIgnored := False;
    Filter.WorkingTreeOnly := False;
    Filter.IndexOnly := True;
    Entries := (Repo as IGitRepositoryExt).StatusDetailed(Filter);
    Staged := 0;
    Acc := '';
    for I := 0 to High(Entries) do
    begin
      Inc(Staged);
      if Length(Acc) < 1536 then
        Acc := Acc + Entries[I].Path + ';';
    end;
    ADigest := 'head=' + Oid + ';staged=' + IntToStr(Staged) + ':' + Acc;
    Result := True;
  except
    ADigest := '';
    Result := False;
  end;
end;

function TRuntimeCheckpointHost.GetWorkdirPatch(out APatch: string): Boolean;
var
  Repo: IGitRepository;
  Ext: IGitRepositoryExt;
  AbsPaths, RelPaths: TStringArray;
  I: Integer;
  Rel: string;
begin
  Result := False;
  APatch := '';
  if not OpenRepo(Repo) then
    Exit;
  try
    Ext := Repo as IGitRepositoryExt;
    if not RepoDirtyPaths(Repo, AbsPaths) then
      Exit;
    SetLength(RelPaths, 0);
    for I := 0 to High(AbsPaths) do
    begin
      if not ToRel(AbsPaths[I], Rel) then
        Continue;
      SetLength(RelPaths, Length(RelPaths) + 1);
      RelPaths[High(RelPaths)] := Rel;
      if Length(RelPaths) >= 512 then
        Break;
    end;
    APatch := Ext.WorkdirPatchText('HEAD', RelPaths, False);
    Result := True;
  except
    APatch := '';
    Result := False;
  end;
end;

function TRuntimeCheckpointHost.IsTracked(const AAbsPath: string): Boolean;
var
  Repo: IGitRepository;
  Filter: TGitStatusFilter;
  Entries: TGitStatusEntryArray;
  I: Integer;
  Base, Rel: string;
begin
  { fail-safe：不确定一律 True（永不误删） }
  Result := True;
  if not OpenRepo(Repo) then
    Exit;
  try
    Base := IncludeTrailingPathDelimiter(
      ExcludeTrailingPathDelimiter(Repo.WorkDir));
    if Copy(AAbsPath, 1, Length(Base)) <> Base then
      Exit;
    Rel := Copy(AAbsPath, Length(Base) + 1, MaxInt);
    Filter.IncludeUntracked := True;
    Filter.IncludeIgnored := False;
    Filter.WorkingTreeOnly := False;
    Filter.IndexOnly := False;
    Entries := (Repo as IGitRepositoryExt).StatusDetailed(Filter);
    for I := 0 to High(Entries) do
      if Entries[I].Path = Rel then
      begin
        Result := not (gsWtNew in Entries[I].Flags) or
          ((gsIndexNew in Entries[I].Flags) or
          (gsIndexModified in Entries[I].Flags));
        Exit;
      end;
  except
    Result := True;
  end;
end;

function TRuntimeCheckpointHost.RestoreTracked(const AHeadOid: string;
  out AErr: string): Boolean;
var
  Repo: IGitRepository;
  Ext: IGitRepositoryExt;
  AbsPaths, RelPaths: TStringArray;
  I: Integer;
  Rel, Rev: string;
begin
  Result := False;
  AErr := '';
  if not OpenRepo(Repo) then
  begin
    AErr := 'no repository';
    Exit;
  end;
  try
    if not RepoDirtyPaths(Repo, AbsPaths) then
    begin
      AErr := 'status failed';
      Exit;
    end;
    SetLength(RelPaths, 0);
    for I := 0 to High(AbsPaths) do
    begin
      if not ToRel(AbsPaths[I], Rel) then
        Continue;
      if not IsTracked(AbsPaths[I]) then
        Continue;
      SetLength(RelPaths, Length(RelPaths) + 1);
      RelPaths[High(RelPaths)] := Rel;
    end;
    if Length(RelPaths) = 0 then
      Exit(True);
    Rev := AHeadOid;
    if Rev = '' then
      Rev := 'HEAD';
    Ext := Repo as IGitRepositoryExt;
    Ext.CheckoutPaths(Rev, RelPaths);
    Result := True;
  except
    on E: Exception do
    begin
      AErr := E.Message;
      Result := False;
    end;
  end;
end;

constructor TRetryHostBase.Create(const AShared: THostShared);
begin
  inherited Create;
  { 记录值拷贝；对象引用零拷贝共享（无逐元复制，不拥有会话/provider） }
  FShared := AShared;
end;

function TRetryHostBase.RetryMaxRetries: Integer;
begin
  if FShared.Retry = nil then
    Exit(0);
  Result := FShared.Retry.MaxRetries;
end;

function TRetryHostBase.RetryIsRetryable(const E: ELLMError): Boolean;
begin
  if (FShared.Retry = nil) or (E = nil) then
    Exit(False);
  Result := FShared.Retry.ErrorRetryable(E);
end;

function TRetryHostBase.RetryDelayFor(const E: ELLMError;
  AAttempt: Integer): Int64;
begin
  if (FShared.Retry = nil) or (E = nil) then
    Exit(0);
  Result := FShared.Retry.RetryDelayMs(E, AAttempt);
end;

function TRetryHostBase.RetryBackoffFor(AAttempt: Integer): Int64;
begin
  if FShared.Retry = nil then
    Exit(0);
  Result := FShared.Retry.BackoffMs(AAttempt);
end;

procedure TRetryHostBase.RetryStreamEvent(const AReason: string;
  AAttempt, AMax: Integer; ADelayMs: Int64);
begin
  if FShared.Retry = nil then
    Exit;
  FShared.Retry.AppendStreamRetryEvent(AReason, AAttempt, AMax, ADelayMs);
end;

procedure TRetryHostBase.RetryResumed;
begin
  if FShared.Retry = nil then
    Exit;
  FShared.Retry.ClearNote;
end;

function TRetryHostBase.RetryExecutor: TRuntimeRetry;
begin
  Result := FShared.Retry;
end;

constructor TRuntimeSubagentHost.Create(const AShared: THostShared;
  AOops: ISubagentOps);
begin
  inherited Create(AShared);
  FOps := AOops;
end;

{ Wave 4 刀 14 (D35)：第二模型复核单回合（同步排空，4KB 截帽；空回/异常
  一律 False，调用方 fail-closed；verdict 保守解析见 ParseReviewVerdict） }
constructor TProviderCommandReviewer.Create(const AProvider: TLLMProvider);
begin
  inherited Create;
  FProvider := AProvider;
end;

function TProviderCommandReviewer.ReviewCommand(const ACmd: string;
  out AApproved: Boolean): Boolean;
const
  kMaxChars = 4096;
var
  Msgs: TMessageArray;
  Tools: TToolSpecArray;
  Comp: ILLMCompletion;
  D: TStreamDelta;
  Txt: string;
begin
  Result := False;
  AApproved := False;
  if (FProvider = nil) or (Trim(ACmd) = '') then
    Exit;
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('review-0', mrUser,
    'You are a shell command safety reviewer. Reply with APPROVE on the ' +
    'first line only if the command is safe to run in a developer sandbox, ' +
    'otherwise reply REJECT with a one-line reason. Command: ' + ACmd);
  SetLength(Tools, 0);
  try
    { 实例默认 Options（MaxTokens 走适配器缺省；reviewer 文本短，4KB 截帽兜底） }
    Comp := FProvider.ChatCompletion(Msgs, Tools);
    if Comp = nil then
      Exit;
    Txt := '';
    while Comp.NextDelta(D) do
    begin
      if D.Text <> '' then
        Txt := Txt + D.Text;
      if Length(Txt) >= kMaxChars then
        Break;
    end;
    if Txt = '' then
      Exit;
    AApproved := ParseReviewVerdict(Txt);
    Result := True;
  except
    on E: Exception do
    begin
      AApproved := False;
      Result := False;
    end;
  end;
end;

function TRuntimeSubagentHost.ChatComplete(const AMessages: TMessageArray;
  const ATools: TToolSpecArray): ILLMCompletion;
var
  LMsgs: TMessageArray;
begin
  LMsgs := PrependSystemText(FOps.GetSystemText, AMessages);
  Result := FOps.GetProvider.ChatCompletion(LMsgs, ATools);
end;

procedure TRuntimeSubagentHost.DrainObserved(const AComp: ILLMCompletion;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array);
begin
  FOps.Drain(AComp, ADeltas, AThinkMsList);
end;

function TRuntimeSubagentHost.ProviderMaxRetries: Integer;
begin
  Result := RetryMaxRetries;
end;

function TRuntimeSubagentHost.ErrorRetryable(const E: ELLMError): Boolean;
begin
  Result := RetryIsRetryable(E);
end;

function TRuntimeSubagentHost.RetryDelayMs(const E: ELLMError;
  AAttempt: Integer): Int64;
begin
  Result := RetryDelayFor(E, AAttempt);
end;

function TRuntimeSubagentHost.BackoffMs(AAttempt: Integer): Int64;
begin
  Result := RetryBackoffFor(AAttempt);
end;

function TRuntimeSubagentHost.TurnCancel: ICancellationSource;
begin
  Result := FShared.State.TurnCancel;
end;

function TRuntimeSubagentHost.CancelPendingNow: Boolean;
begin
  Result := FShared.State.CancelPending;
end;

procedure TRuntimeSubagentHost.StreamRetryEvent(const AReason: string;
  AAttempt, AMax: Integer; ADelayMs: Int64);
begin
  RetryStreamEvent(AReason, AAttempt, AMax, ADelayMs);
end;

procedure TRuntimeSubagentHost.StreamResumed;
begin
  RetryResumed;
end;

function TRuntimeSubagentHost.RestartCallback: TRuntimeRestartCallback;
begin
  Result := FOps.GetRestart;
end;

function TRuntimeSubagentHost.NextMessageId: string;
begin
  Result := FOps.GetSession.NextId('msg');
end;

function TRuntimeSubagentHost.BudgetExhausted: Boolean;
begin
  Result := FShared.Budget.IsExhausted;
end;

function TRuntimeSubagentHost.AllTools: TToolSpecArray;
begin
  Result := FOps.GetTools;
end;

function TRuntimeSubagentHost.DecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
begin
  Result := FShared.Env.PrepareDecisionContext(ASpec, AInput);
end;

function TRuntimeSubagentHost.AcquireToolCtx: TToolContext;
begin
  FOps.InjectCtx;
  Result := FOps.AcquireCtx;
end;

function TRuntimeSubagentHost.AcquireExecCtx: TExecCtx;
begin
  { L6 T2：嵌套生产窄片出口（与 TurnHost 同源 env 覆盖）。 }
  FOps.InjectCtx;
  Result := FShared.Env.BuildExecCtx(FOps.AcquireCtx);
end;

function TRuntimeSubagentHost.FireHook(AType: THookType; const AKind: string;
  const APayload: string): THookFireResult;
begin
  Result := FShared.Env.FireHook(AType, AKind, APayload);
end;

function TRuntimeSubagentHost.HasConfirmCallback: Boolean;
begin
  Result := FOps.HasConfirm;
end;

function TRuntimeSubagentHost.ConfirmAsk(const AName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  AAlways := False;
  Result := FOps.AskConfirm(AName, AReason, AApproved, AFeedback, AAlways);
end;

function TRuntimeSubagentHost.ApprovalCheck(const AKey: string;
  out AApproved: Boolean): Boolean;
begin
  Result := FOps.ApprovalHas(AKey, AApproved);
end;

procedure TRuntimeSubagentHost.ApprovePut(const AKey: string;
  AApproved: Boolean);
begin
  FOps.ApprovalPut(AKey, AApproved);
end;

function TRuntimeSubagentHost.ApprovePutAlways(const AKey: string;
  AApproved: Boolean): Boolean;
begin
  Result := FOps.ApprovalPutAlways(AKey, AApproved);
end;

procedure TRuntimeSubagentHost.AuditPlanDecision(const ACallId, AToolName: string;
  AApproved: Boolean; const AFeedback: string);
var
  LKind: string;
  LSess: TSession;
begin
  if AApproved then
    LKind := EK_PLAN_APPROVED
  else
    LKind := EK_PLAN_DENIED;
  LSess := FOps.GetSession;
  LSess.AppendEvent(MakeEvent(LSess.NextId('ev'), FOps.NowStr,
    'runtime', LKind, PlanAuditPayload(ACallId, AToolName, AFeedback,
    AApproved)));
end;

function TRuntimeSubagentHost.MaxToolRounds: Integer;
begin
  Result := FShared.Budget.MaxToolRounds;
end;

procedure TRuntimeSubagentHost.BudgetDeduct(ATokens, ATools: Int64);
begin
  { T2 hook 对齐：命中即发 htBudgetExhausted（与 TurnHost.DeductBudget 同形） }
  if FShared.Budget.Deduct(ATokens, ATools) then
    FShared.Env.FireHook(htBudgetExhausted, kHookKindBudgetExhausted,
      HookPayloadBudgetExhausted(kBudgetExhaustedReason));
end;

function TRuntimeSubagentHost.WeightedTokens(
  const ADeltas: specialize TArray<TStreamDelta>): Int64;
begin
  { T2 单源委托：计费口径唯一归 TRuntimeBudget.WeightedTokens }
  Result := FShared.Budget.WeightedTokens(ADeltas);
end;

constructor TRuntimeTurnHost.Create(const AShared: THostShared;
  ASubHost: ISubagentHost; AOops: ITurnOps);
begin
  inherited Create;
  FShared := AShared;
  FSubHost := ASubHost;
  FOps := AOops;
  FGate := nil;
  FPathLocks := nil;
end;

procedure TRuntimeTurnHost.SetSchedGate(AGate: TSchedGate);
begin
  FGate := AGate;
end;

procedure TRuntimeTurnHost.SetPathLocks(ATbl: TPathLockTable);
begin
  FPathLocks := ATbl;
end;

{ E1：agent lane 准入门（nil 注入时回落进程共享默认门） }
function TRuntimeTurnHost.SchedGate: TSchedGate;
begin
  if FGate <> nil then
    Result := FGate
  else
    Result := SharedSchedGate;
end;

{ E3：文件 lane 路径锁表（nil 注入时回落进程共享默认表） }
function TRuntimeTurnHost.PathLocks: TPathLockTable;
begin
  if FPathLocks <> nil then
    Result := FPathLocks
  else
    Result := SharedPathLockTable;
end;

function TRuntimeTurnHost.Session: TSession;
begin
  Result := FOps.GetSession;
end;

function TRuntimeTurnHost.BudgetMgr: TRuntimeBudget;
begin
  Result := FShared.Budget;
end;

function TRuntimeTurnHost.StateMgr: TRuntimeState;
begin
  Result := FShared.State;
end;

function TRuntimeTurnHost.SubHost: ISubagentHost;
begin
  Result := FSubHost;
end;

function TRuntimeTurnHost.ApprovalHas(const AKey: string;
  out AApproved: Boolean): Boolean;
begin
  Result := FOps.ApprovalHas(AKey, AApproved);
end;

procedure TRuntimeTurnHost.ApprovalPut(const AKey: string; AApproved: Boolean);
begin
  FOps.ApprovalPut(AKey, AApproved);
end;

function TRuntimeTurnHost.ApprovalPutAlways(const AKey: string;
  AApproved: Boolean): Boolean;
begin
  Result := FOps.ApprovalPutAlways(AKey, AApproved);
end;

function TRuntimeTurnHost.HasConfirmCallback: Boolean;
begin
  Result := FOps.HasConfirm;
end;

function TRuntimeTurnHost.ConfirmAsk(const AName, AReason: string;
  out AApproved: Boolean; out AFeedback: string;
  out AAlways: Boolean): Boolean;
begin
  AAlways := False;
  Result := FOps.AskConfirm(AName, AReason, AApproved, AFeedback, AAlways);
end;

procedure TRuntimeTurnHost.InjectToolContext;
begin
  FOps.InjectCtx;
end;

function TRuntimeTurnHost.AcquireToolCtx: TToolContext;
begin
  Result := FOps.AcquireCtx;
end;

function TRuntimeTurnHost.AcquireExecCtx: TExecCtx;
begin
  { L6 T2：唯一生产窄片出口（env 覆盖；快照时序与 AcquireToolCtx 一致，
    调用方须先 InjectToolContext，见 RunOneToolCall）。 }
  Result := FShared.Env.BuildExecCtx(FOps.AcquireCtx);
end;

function TRuntimeTurnHost.PrepareDecisionContext(const ASpec: TToolSpec;
  const AInput: string): TPermissionContext;
begin
  Result := FShared.Env.PrepareDecisionContext(ASpec, AInput);
end;

function TRuntimeTurnHost.FireHook(AType: THookType; const AKind: string;
  const APayload: string): THookFireResult;
begin
  Result := FShared.Env.FireHook(AType, AKind, APayload);
end;

procedure TRuntimeTurnHost.DeductBudget(ATokens, ATools: Int64);
begin
  if FShared.Budget.Deduct(ATokens, ATools) then
    FShared.Env.FireHook(htBudgetExhausted, kHookKindBudgetExhausted,
      HookPayloadBudgetExhausted(kBudgetExhaustedReason));
end;

function TRuntimeTurnHost.WeightedTokens(
  const ADeltas: specialize TArray<TStreamDelta>): Int64;
begin
  Result := FShared.Budget.WeightedTokens(ADeltas);
end;

procedure TRuntimeTurnHost.AppendTurnFinished(const AReason: string);
begin
  FShared.State.AppendTurnFinished(AReason);
end;

function TRuntimeTurnHost.FinishWithText(const AReason: string): Boolean;
begin
  Result := FOps.FinishText(AReason);
end;

function TRuntimeTurnHost.AskIfDoomLoop(const ACalls: TToolCallArray): Boolean;
begin
  Result := FOps.DoomAsk(ACalls);
end;

function TRuntimeTurnHost.RegisterSubagentStart(const ACall: TToolCall;
  const ATs: string): Integer;
begin
  Result := FShared.SubReg.RegisterStart(string(ACall.Input), ATs);
end;

procedure TRuntimeTurnHost.RegisterSubagentEnd(AIndex: Integer;
  const AOutput: string; AOk, ACancelled: Boolean);
begin
  FShared.SubReg.RegisterEnd(AIndex, AOutput, AOk, ACancelled);
end;

{ Wave 2 刀 6：team 并行扇出读登记簿 }
function TRuntimeTurnHost.SubagentRegistry: TSubagentRegistry;
begin
  Result := FShared.SubReg;
end;

{ Wave 2 刀 7：后台任务注册表 + 完成项取用 }
function TRuntimeTurnHost.JobRegistry: TJobRegistry;
begin
  Result := FShared.JobReg;
end;

function TRuntimeTurnHost.DrainJobs(out AMsg: TMessage): Boolean;
begin
  AMsg := Default(TMessage);
  Result := (FShared.JobReg <> nil) and
    FShared.JobReg.DrainFinished(FOps.GetSession, NowTs, AMsg);
end;

function TRuntimeTurnHost.DrainInterject(out AMsg: TMessage): Boolean;
begin
  AMsg := Default(TMessage);
  Result := (FShared.Interject <> nil) and
    DrainSteerToSession(FShared.Interject, FOps.GetSession, NowTs, AMsg);
end;

function TRuntimeTurnHost.NowTs: string;
begin
  Result := FOps.NowStr;
end;

function TRuntimeTurnHost.RequestAndFoldResilient(const AMsgs: array of TMessage;
  const ATools: array of TToolSpec;
  out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMs: TInt64Array): Boolean;
begin
  Result := FOps.RequestFold(AMsgs, ATools, AAsst, ADeltas, AThinkMs);
end;

function TRuntimeTurnHost.NewRequestMachine(const AMsgs: array of TMessage;
  const ATools: array of TToolSpec): TRequestMachine;
begin
  Result := FOps.NewRequestMachine(AMsgs, ATools);
end;

function TRuntimeTurnHost.AllTools: TToolSpecArray;
begin
  Result := FOps.GetTools;
end;

procedure TRuntimeTurnHost.SetStateByEnum(AState: Integer);
begin
  FOps.SetStateByOrd(AState);
end;

procedure TRuntimeTurnHost.ActivityBegin(const ATurnId: string);
begin
  FOps.ActivityBegin(ATurnId);
end;

procedure TRuntimeTurnHost.ActivityEnd(ACancelled: Boolean);
begin
  FOps.ActivityEnd(ACancelled);
end;

procedure TRuntimeTurnHost.ActivityAttempt(AAttempt: Integer);
begin
  FOps.ActivityAttempt(AAttempt);
end;

function TRuntimeTurnHost.CancelPending: Boolean;
begin
  Result := FShared.State.CancelPending;
end;

function TRuntimeTurnHost.DrainSteer(out AMsg: TMessage): Boolean;
begin
  Result := DrainSteerToSession(FShared.Steer, FOps.GetSession, NowTs, AMsg);
end;

constructor TRuntimeRequestHost.Create(const AShared: THostShared;
  AOops: IRequestOps);
begin
  inherited Create(AShared);
  FOps := AOops;
end;

function TRuntimeRequestHost.Session: TSession;
begin
  Result := FOps.GetSession;
end;

function TRuntimeRequestHost.RetryMgr: TRuntimeRetry;
begin
  Result := FShared.Retry;
end;

function TRuntimeRequestHost.StateMgr: TRuntimeState;
begin
  Result := FShared.State;
end;

function TRuntimeRequestHost.ChatComplete(const AMessages: array of TMessage;
  const ATools: array of TToolSpec): ILLMCompletion;
var
  LMsgs: TMessageArray;
begin
  LMsgs := PrependSystemText(FOps.GetSystemText, AMessages);
  Result := FOps.GetProvider.ChatCompletion(LMsgs, ATools);
end;

procedure TRuntimeRequestHost.ObserveDelta(const ADelta: TStreamDelta);
begin
  FOps.Observe(ADelta);
end;

procedure TRuntimeRequestHost.NotifyRestart;
begin
  FOps.Notify;
end;

function TRuntimeRequestHost.CompactionBudget: Integer;
begin
  Result := FOps.GetCompBudget;
end;

procedure TRuntimeRequestHost.DecCompactionBudget;
begin
  FOps.DecCompBudget;
end;

function TRuntimeRequestHost.CompactionSucceed: Boolean;
begin
  Result := FOps.DoCompaction;
end;

function TRuntimeRequestHost.CompactionAutoDue(
  const AMsgs: array of TMessage): Boolean;
begin
  Result := FOps.CompactionAutoDue(AMsgs);
end;

function TRuntimeRequestHost.CompactionSucceedAuto: Boolean;
begin
  Result := FOps.CompactionSucceedAuto;
end;

procedure TRuntimeRequestHost.SetFailed;
begin
  FOps.DoFail;
end;

procedure TRuntimeRequestHost.ActivityAttempt(AAttempt: Integer);
begin
  if FOps <> nil then
    FOps.ActivityAttempt(AAttempt);
end;

procedure TRuntimeRequestHost.ActivityBegin(const ATurnId: string);
begin
  { turn 宿主负责开始；这里满足可选接口形状。 }
end;

procedure TRuntimeRequestHost.ActivityEnd(ACancelled: Boolean);
begin
  { turn 宿主负责收口；这里满足可选接口形状。 }
end;

end.
