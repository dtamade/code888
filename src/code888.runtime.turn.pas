unit code888.runtime.turn;
{**
 * runtime turn 编排簇（God-object 拆分第七片）。
 * 将 TRuntime.RunOneTurn 444 行主循环拆为独立协作件，零拷贝薄组合。
 * 对照 codex rollout loop + opencode tool_loop + grok-build turn_orchestrator
 * 三家择优：codex 重试/状态机显式、opencode 事件溯源可观测、grok-build 并行
 * 执行与 UX 分层（见 docs/reference-codebases.md §0.3）。
 * 资源/异常路径完整（线程池 WaitAll/Shutdown、取消感知、预算扣减）。
 * 复用证据：ADeltas const 引用直传 budget.WeightedTokens，无拷贝展开。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.thread.intf,
  code888.protocol,
  code888.session,
  code888.tools.base,
  code888.tools.flock,
  code888.workspace.permission,
  code888.hooks,
  code888.runtime.budget,
  code888.runtime.state,
  code888.runtime.sched,
  code888.runtime.subagent,
  code888.runtime.jobs;

type
  { K2 能力正交拆分：TTurnRunner 只依赖小接口，TRuntime 侧聚合实现。
    新代码优先依赖小接口；ITurnHost 保留为聚合别名（兼容冻结）。
    注：FPC 接口只允许单继承，此处链式仅为承载形式，无语义分层含义；
    方法归属仍按能力正交划分（runner 各字段只调本级方法）。
    另注：ISubagentHost（推理/重试/取消，runtime.subagent）不在本链——turn
    宿主不实现推理入口，runner 经 ITeamHost.SubHost 方法取得，不直连。 }
  IBudgetHost = interface
    ['{28AC07C7-0D04-459A-81C1-19F85A3C6F65}']
    function BudgetMgr: TRuntimeBudget;
    procedure DeductBudget(ATokens, ATools: Int64);
    function WeightedTokens(const ADeltas: specialize TArray<TStreamDelta>): Int64;
  end;

  IApprovalHost = interface(IBudgetHost)
    ['{2D29AA07-6EB5-4454-8607-527B579AE6DE}']
    function ApprovalHas(const AKey: string; out AApproved: Boolean): Boolean;
    procedure ApprovalPut(const AKey: string; AApproved: Boolean);
    function HasConfirmCallback: Boolean;
    function ConfirmAsk(const AName, AReason: string; out AApproved: Boolean;
      out AFeedback: string): Boolean;
  end;

  IToolCtxHost = interface(IApprovalHost)
    ['{7C48B3DD-6F10-4595-86B9-2A73BCE66A80}']
    procedure InjectToolContext;
    function AcquireToolCtx: TToolContext;
    function PrepareDecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    function AllTools: TToolSpecArray;
  end;

  IHookHost = interface(IToolCtxHost)
    ['{98FC4DC0-1FB9-4B15-9AAC-5A130CC53E5D}']
    function FireHook(AType: THookType; const AKind: string;
      const APayload: string): THookFireResult;
  end;

  IDrainHost = interface(IHookHost)
    ['{5B143904-4503-4947-9B28-2A2CC416907E}']
    { Wave 2 刀 7：后台完成项取用并落会话消息；无新完成=False }
    function DrainJobs(out AMsg: TMessage): Boolean;
    { Wave 2 刀 8：插话取用并落会话消息；空=False }
    function DrainInterject(out AMsg: TMessage): Boolean;
    { Wave 2 刀 5: 取用 steer 盒队首并落会话消息；空=False }
    function DrainSteer(out AMsg: TMessage): Boolean;
  end;

  IContextHost = interface(IDrainHost)
    ['{4A484FCA-0A7A-4EA5-9F4E-ED774334A9D7}']
    function Session: TSession;
    function StateMgr: TRuntimeState;
    function NowTs: string;
    procedure SetStateByEnum(AState: Integer);
    function CancelPending: Boolean;
  end;

  IRequestHost = interface(IContextHost)
    ['{CDDCDAF0-54D8-4B9B-BFBD-CF653797205D}']
    function RequestAndFoldResilient(const AMsgs: array of TMessage;
      const ATools: array of TToolSpec;
      out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array): Boolean;
  end;

  IFinishHost = interface(IRequestHost)
    ['{BA5D0519-E513-4167-B000-9175BE17D1B5}']
    procedure AppendTurnFinished(const AReason: string);
    function FinishWithText(const AReason: string): Boolean;
    function AskIfDoomLoop(const ACalls: TToolCallArray): Boolean;
  end;

  ITeamHost = interface(IFinishHost)
    ['{D3703F99-A7FF-405E-A605-A656F78152CE}']
    function SubHost: ISubagentHost;
    function RegisterSubagentStart(const ACall: TToolCall;
      const ATs: string): Integer;
    procedure RegisterSubagentEnd(AIndex: Integer; const AOutput: string;
      AOk, ACancelled: Boolean);
    { Wave 2 刀 6：team 并行扇出读登记簿（值语义句柄保持） }
    function SubagentRegistry: TSubagentRegistry;
    { Wave 2 刀 7：后台任务注册表（前台转后台装配） }
    function JobRegistry: TJobRegistry;
    { E1：agent lane 准入门（调用期解引；nil=不门控；默认宿主返回进程
      共享门；排队者建池前等待，不占执行线程） }
    function SchedGate: TSchedGate;
    { E3：文件 lane 路径锁表（调用期解引；nil=不锁；默认宿主返回进程
      共享表；跨会话同路径互斥） }
    function PathLocks: TPathLockTable;
  end;

  ITurnHost = interface(ITeamHost)
    ['{D4A9F3E1-8C3A-4B2D-9E11-88888888A101}']
    { 聚合别名：零自有方法，能力经链式继承全量（链式只为别名聚合免重声明，
      无语义分层）。实现者必须在类声明中显式列出全部小接口：FPC
      QueryInterface 只应答显式列出的 IID，不应答继承祖先，仅实现本别名
      会使 TTurnRunner.Create 构造期拒收。 }
  end;

  TPartArray = array of TPart;
  TTurnRunner = class
  private
    { K2：runner 只持有小能力接口；构造期经 QueryInterface 解析，缺失即 fail-fast }
    FBudget: IBudgetHost;
    FApproval: IApprovalHost;
    FToolCtx: IToolCtxHost;
    FHook: IHookHost;
    FDrain: IDrainHost;
    FCtx: IContextHost;
    FReq: IRequestHost;
    FFin: IFinishHost;
    FTeam: ITeamHost;
    FSub: ISubagentHost;
    { E3：文件 lane 双门持有（AcquireFileLane 占位，ReleaseFileLane 归还；
      跨 RunOneToolCall 调用对：通道位 + 路径锁位） }
    FFileGateHeld: Boolean;
    FFilePathHeld: string;
    FFilePathMode: TPathLockMode;
    function BuildVisibleTools(out ATools: TToolSpecArray): Integer;
    function RunOneToolCall(const ACall: TToolCall; out APart: TPart;
      var AHookStop: Boolean): Boolean;
    procedure ExecuteBatch(const ACalls: TToolCallArray;
      out AParts: TPartArray; var AHookStop: Boolean);
    { Wave 2 刀 6：执行前置单源（串行/team 共用，见实现注释） }
    function PrepareToolCall(const ACall: TToolCall; out ASpec: TToolSpec;
      out AInvoke: TToolInvoke; out APart: TPart;
      var AHookStop: Boolean): Boolean;
    function AllRunAgentCalls(const ACalls: TToolCallArray): Boolean;
    procedure ExecuteAgentTeam(const ACalls: TToolCallArray;
      out AParts: TPartArray; var AHookStop: Boolean);
    procedure SnapshotParentMsgs(out AParent: TMessageArray);
    { E3：文件 lane 双门（True=两席位已占，调用方须 ReleaseFileLane；
      False=已落具名错 part，调用方直接返回 True）。
      通道门经 SchedGate.Enter（file 通道，turn 取消可打断）；
      路径锁经 PathLocks.Acquire（同路径串行，写独占）；
      任一拒绝归还已占位，不进 Invoke。 }
    function AcquireFileLane(const ACall: TToolCall;
      const AInput: TJsonValue; out APart: TPart): Boolean;
    procedure ReleaseFileLane;
    function ReInfer(const ATools: array of TToolSpec;
      out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMs: TInt64Array): Boolean;
  public
    constructor Create(AHost: ITurnHost);
    procedure Run(const AUserMessage: TMessage);
  end;

implementation

uses
  nextpas.core.time,
  nextpas.core.thread,
  nextpas.core.json.builder,
  code888.tools.registry,
  code888.tools.validate,
  code888.tools.truncate;

constructor TTurnRunner.Create(AHost: ITurnHost);
begin
  inherited Create;
  { K2：小接口逐一解析（QueryInterface 能力探测，沿 provider/agentbridge 惯例）；
    任一缺失说明宿主未实现聚合别名，直接拒收 }
  if AHost.QueryInterface(IBudgetHost, FBudget) <> 0 then
    raise ECore.Create('TTurnRunner: host lacks IBudgetHost');
  if AHost.QueryInterface(IApprovalHost, FApproval) <> 0 then
    raise ECore.Create('TTurnRunner: host lacks IApprovalHost');
  if AHost.QueryInterface(IToolCtxHost, FToolCtx) <> 0 then
    raise ECore.Create('TTurnRunner: host lacks IToolCtxHost');
  if AHost.QueryInterface(IHookHost, FHook) <> 0 then
    raise ECore.Create('TTurnRunner: host lacks IHookHost');
  if AHost.QueryInterface(IDrainHost, FDrain) <> 0 then
    raise ECore.Create('TTurnRunner: host lacks IDrainHost');
  if AHost.QueryInterface(IContextHost, FCtx) <> 0 then
    raise ECore.Create('TTurnRunner: host lacks IContextHost');
  if AHost.QueryInterface(IRequestHost, FReq) <> 0 then
    raise ECore.Create('TTurnRunner: host lacks IRequestHost');
  if AHost.QueryInterface(IFinishHost, FFin) <> 0 then
    raise ECore.Create('TTurnRunner: host lacks IFinishHost');
  if AHost.QueryInterface(ITeamHost, FTeam) <> 0 then
    raise ECore.Create('TTurnRunner: host lacks ITeamHost');
  { 推理宿主不在 turn 宿主链上：经 ITeamHost.SubHost 方法取得（原 FHost.SubHost） }
  FSub := FTeam.SubHost;
  if FSub = nil then
    raise ECore.Create('TTurnRunner: host SubHost is nil');
end;

function TTurnRunner.BuildVisibleTools(out ATools: TToolSpecArray): Integer;
var
  AllTs: TToolSpecArray;
  I, Cnt, W: Integer;
begin
  AllTs := FToolCtx.AllTools;
  Cnt := 0;
  for I := 0 to High(AllTs) do
    if AllTs[I].Exposure <> teHidden then
      Inc(Cnt);
  SetLength(ATools, Cnt);
  W := 0;
  for I := 0 to High(AllTs) do
    if AllTs[I].Exposure <> teHidden then
    begin
      ATools[W] := AllTs[I];
      Inc(W);
    end;
  Result := Cnt;
end;

{ 刀 6：执行前置单源（串行 RunOneToolCall / team ExecuteAgentTeam 共用）：
  Decide → 确认 → Invoke 存在性 → pre-hook → schema 校验。
  Result=True=可执行（ASpec/AInvoke 有效）；False=已决断（APart 已填；
  AHookStop=True 时调用方按停止处理）。自 RunOneToolCall 逐行迁入，
  判定序与文面逐字一致，串行路径仅换调用不换语义。 }
function TTurnRunner.PrepareToolCall(const ACall: TToolCall;
  out ASpec: TToolSpec; out AInvoke: TToolInvoke; out APart: TPart;
  var AHookStop: Boolean): Boolean;
var
  FoundSpec: Boolean;
  PermCtx: TPermissionContext;
  Decision: TPermissionDecision;
  Doc: IJsonDocument;
  InputVal: TJsonValue;
  CheckErr: string;
  ApproveKey: string;
  ApproveOk: Boolean;
  ConfirmReason: string;
  ConfirmFeedback: string;
  Ev: TEvent;
  ToolRes: TToolResult;
begin
  Result := False;
  FoundSpec := RegistryFindSpec(ACall.Name, ASpec);
  if FoundSpec then
  begin
    PermCtx := FToolCtx.PrepareDecisionContext(ASpec, string(ACall.Input));
    Decision := Decide(ASpec, PermCtx);
  end
  else
  begin
    Decision.Allowed := False;
    Decision.Reason := 'unknown tool: ' + ACall.Name;
    Decision.NeedConfirm := False;
  end;
  if not Decision.Allowed then
  begin
    APart := MakeToolResultPart(
      MakeToolResultError(ACall.Id, esAuthorizing, Decision.Reason));
    Exit(False);
  end;
  if Decision.NeedConfirm or ASpec.Capabilities.NeedsConfirm then
  begin
    if Decision.NeedConfirm then
      ConfirmReason := 'permission policy requires confirmation'
    else
      ConfirmReason := 'tool capability requires confirmation';
    ApproveKey := MakeApprovalKey(ACall.Name, string(ACall.Input));
    if FApproval.ApprovalHas(ApproveKey, ApproveOk) then
    begin
      if not ApproveOk then
      begin
        APart := MakeToolResultPart(
          MakeToolResultError(ACall.Id, esAuthorizing, 'user denied: ' + ACall.Name));
        Exit(False);
      end;
    end
    else if FApproval.HasConfirmCallback then
    begin
      ConfirmFeedback := '';
      if not FApproval.ConfirmAsk(ACall.Name, ConfirmReason, ApproveOk,
        ConfirmFeedback) then
      begin
        APart := MakeToolResultPart(
          MakeToolResultError(ACall.Id, esAuthorizing, 'confirm callback failed'));
        Exit(False);
      end;
      FApproval.ApprovalPut(ApproveKey, ApproveOk);
      if not ApproveOk then
      begin
        APart := MakeToolResultPart(
          MakeToolResultError(ACall.Id, esAuthorizing,
            ConfirmDenyMessage(ACall.Name, ConfirmFeedback)));
        { B69：plan 交互式拒绝审计（含拒因，与 B68 批准轨对称；
          B86 起载荷单源 PlanAuditPayload，文面不变） }
        if ((ACall.Name = TOOL_PLAN) or (ACall.Name = TOOL_PLAN_EXIT)) then
        begin
          Ev := MakeEvent(FCtx.Session.NextId('ev'), FCtx.NowTs, 'runtime',
            EK_PLAN_DENIED, PlanAuditPayload(ACall.Id, ACall.Name,
            ConfirmFeedback, False));
          FCtx.Session.AppendEvent(Ev);
        end;
        Exit(False);
      end;
      { B68：plan 交互式批准审计——用户经确认通道批准才落盘（store 重放/
        headless 自动批准不记）；拒绝/无回调分支不记，审计恒等于人工批准轨；
        B86 起载荷单源 PlanAuditPayload，文面不变） }
      if ((ACall.Name = TOOL_PLAN) or (ACall.Name = TOOL_PLAN_EXIT)) then
      begin
        Ev := MakeEvent(FCtx.Session.NextId('ev'), FCtx.NowTs, 'runtime',
          EK_PLAN_APPROVED, PlanAuditPayload(ACall.Id, ACall.Name, '', True));
        FCtx.Session.AppendEvent(Ev);
      end;
    end
    else
    begin
      APart := MakeToolResultPart(
        MakeToolResultError(ACall.Id, esAuthorizing, 'needs confirm: ' + ACall.Name));
      Exit(False);
    end;
  end;
  AInvoke := RegistryFindInvoke(ACall.Name);
  if not Assigned(AInvoke) then
  begin
    APart := MakeToolResultPart(
      MakeToolResultError(ACall.Id, esExecuting, 'tool invoke not found'));
    Exit(False);
  end;
  case FHook.FireHook(htPreToolUse, 'tool_use',
    HookPayloadToolUse(ACall.Name, string(ACall.Input))) of
    hfrContinue: ; { 门放行 → 下方正常调用 }
    hfrBlocked:
      begin
        ToolRes := MakeToolResultError(ACall.Id, esExecuting,
          'blocked by pre-tool hook: ' + ACall.Name);
        APart := MakeToolResultPart(ToolRes);
        FHook.FireHook(htPostToolUse, 'tool_result',
          HookPayloadToolResult(ACall.Name, ToolRes));
        Exit(False);
      end;
    hfrStop:
      begin
        AHookStop := True;
        FFin.AppendTurnFinished('hook_stop');
        Exit(False);
      end;
  end;
  if FoundSpec then
  begin
    if TryJsonParse(string(ACall.Input), Doc) and Assigned(Doc) then
      InputVal := Doc.Root
    else
    begin
      TryJsonParse('{}', Doc);
      InputVal := Doc.Root;
    end;
    CheckErr := ValidateToolInput(ASpec, InputVal);
    if CheckErr <> '' then
    begin
      ToolRes := MakeToolResultError(ACall.Id, esExecuting, CheckErr);
      APart := MakeToolResultPart(ToolRes);
      FHook.FireHook(htPostToolUse, 'tool_result',
        HookPayloadToolResult(ACall.Name, ToolRes));
      Exit(False);
    end;
  end;
  Result := True;
end;

function TTurnRunner.RunOneToolCall(const ACall: TToolCall;
  out APart: TPart; var AHookStop: Boolean): Boolean;
var
  Spec: TToolSpec;
  Invoke: TToolInvoke;
  ToolRes: TToolResult;
  Doc: IJsonDocument;
  InputVal: TJsonValue;
  SubIdx: Integer;
  SubOut: string;
  SubOk: Boolean;
  ParentMsgs: TMessageArray;
  SubOpts: TSubagentRunOpts;
  JobId: string;
  JobErr: string;
  Gate: TSchedGate;
  GateReason: string;
  GateHeld: Boolean;
  CancelSrc: ICancellationSource;
  CancelTok: ICancellationToken;
begin
  if not PrepareToolCall(ACall, Spec, Invoke, APart, AHookStop) then
    Exit(not AHookStop);
  FToolCtx.InjectToolContext;
  if ACall.Name = TOOL_RUN_AGENT then
  begin
    { 刀 7：background:true → 前台转后台（注册表单成员 team 即跑；
      登记由 jobs 侧 team Spawn 承担，此处不再重复登记） }
    if InputWantsBackground(string(ACall.Input)) then
    begin
      SnapshotParentMsgs(ParentMsgs);
      if FTeam.JobRegistry.StartJob(string(ACall.Input), ParentMsgs,
        FCtx.Session, FCtx.NowTs, JobId, JobErr) then
        ToolRes := MakeToolResultOkText(ACall.Id, JobStartedText(JobId))
      else
        ToolRes := MakeToolResultError(ACall.Id, esExecuting, JobErr);
      TruncateToolResult(ToolRes);
      APart := MakeToolResultPart(ToolRes);
      FHook.FireHook(htPostToolUse, 'tool_result',
        HookPayloadToolResult(ACall.Name, ToolRes));
      Exit(True);
    end;
    { E1：单 agent 占 1 个 agent lane 运行位（turn 线程同步跑成员，
      不另起池，但计入全局；拒绝具名 fail-closed，不静默丢） }
    Gate := FTeam.SchedGate;
    GateHeld := False;
    if Gate <> nil then
    begin
      CancelTok := nil;
      CancelSrc := FSub.TurnCancel;
      if CancelSrc <> nil then
        CancelTok := CancelSrc.Token;
      if Gate.Enter(scAgent, 1, -1, CancelTok, GateReason) <> sdRun then
      begin
        ToolRes := MakeToolResultError(ACall.Id, esExecuting, GateReason);
        TruncateToolResult(ToolRes);
        APart := MakeToolResultPart(ToolRes);
        FHook.FireHook(htPostToolUse, 'tool_result',
          HookPayloadToolResult(ACall.Name, ToolRes));
        Exit(True);
      end;
      GateHeld := True;
    end;
    try
      SubIdx := FTeam.RegisterSubagentStart(ACall, FCtx.NowTs);
      { 刀 6：fork 源快照（引用拷贝；sfNone 时忽略，成本可忽略） }
      SnapshotParentMsgs(ParentMsgs);
      SubOpts := DefaultSubagentRunOpts;
      SubOpts.Parent := ParentMsgs;
      if code888.runtime.subagent.RunSubagentOpts(FSub,
        string(ACall.Input), SubOpts, SubOut, SubOk) then
      begin
        if SubOk then
          ToolRes := MakeToolResultOkText(ACall.Id, SubOut)
        else
          ToolRes := MakeToolResultError(ACall.Id, esExecuting, SubOut);
        FTeam.RegisterSubagentEnd(SubIdx, SubOut, SubOk, False);
      end
      else
      begin
        FTeam.RegisterSubagentEnd(SubIdx, SubOut, False, SubOut = 'run_agent: cancelled');
        ToolRes := MakeToolResultError(ACall.Id, esExecuting, SubOut);
      end;
    finally
      if GateHeld then
        Gate.Leave(scAgent, 1);
    end;
    TruncateToolResult(ToolRes);
    APart := MakeToolResultPart(ToolRes);
    FHook.FireHook(htPostToolUse, 'tool_result',
      HookPayloadToolResult(ACall.Name, ToolRes));
    Exit(True);
  end;
  if TryJsonParse(string(ACall.Input), Doc) and Assigned(Doc) then
    InputVal := Doc.Root
  else
  begin
    TryJsonParse('{}', Doc);
    InputVal := Doc.Root;
  end;
  { E3：文件 lane 双门（通道槽 + 同路径锁；串行 turn 内为快径，
    跨会话/后台并发时真正排队；拒绝具名 fail-closed，不静默丢）。
    路径提取失败（无路径工具）只走通道门；通道拒绝不进路径锁；
    路径拒绝归还通道位；Invoke 在 finally 释放两席位。 }
  if not AcquireFileLane(ACall, InputVal, APart) then
    Exit(True);
  try
    ToolRes := Default(TToolResult);
    if Invoke(FToolCtx.AcquireToolCtx(), InputVal, ToolRes) then
    begin
      ToolRes.Id := ACall.Id;
      if not ToolRes.Ok then
        ToolRes := MakeToolResultError(ACall.Id, esExecuting, ToolRes.Error);
    end
    else
    begin
      if ToolRes.Error <> '' then
        ToolRes := MakeToolResultError(ACall.Id, esExecuting, ToolRes.Error)
      else
        ToolRes := MakeToolResultError(ACall.Id, esExecuting, 'tool returned false');
    end;
  finally
    ReleaseFileLane;
  end;
  TruncateToolResult(ToolRes);
  APart := MakeToolResultPart(ToolRes);
  FHook.FireHook(htPostToolUse, 'tool_result',
    HookPayloadToolResult(ACall.Name, ToolRes));
  Result := True;
end;

{ E3：文件 lane 双门实现。注意 PrepareToolCall 已做权限/确认/pre-hook/
  校验，此处只做并发准入；拒绝落 esExecuting 错 part + hook（与执行错
  同形，调用方可重试）。run_agent 早退（上方分支已 Exit），此处 ACall
  必为非 agent 工具。file 通道工具走双门（通道位 + 同路径锁）；
  其余工具（Exec/Net/Meta）只走各自通道位（路径锁仅文件 lane）。 }
function TTurnRunner.AcquireFileLane(const ACall: TToolCall;
  const AInput: TJsonValue; out APart: TPart): Boolean;
var
  Ch: TSchedChannel;
  Gate: TSchedGate;
  Tbl: TPathLockTable;
  Mode: TPathLockMode;
  Kind: TPathExtractKind;
  LockPath: string;
  GateReason, LockReason: string;
  GateHeld: Boolean;
  CancelSrc: ICancellationSource;
  CancelTok: ICancellationToken;
  Spec: TToolSpec;
  ToolRes: TToolResult;
begin
  Result := False;
  APart := Default(TPart);
  FFileGateHeld := False;
  FFilePathHeld := '';
  Ch := SchedChannelOf(ACall.Name, pcRead, seFilesystem);
  Gate := FTeam.SchedGate;
  Tbl := FTeam.PathLocks;
  GateHeld := False;
  { 通道位（file 通道；无路径工具同样占通道位，防通道超配） }
  if (Ch = scFile) and (Gate <> nil) then
  begin
    CancelTok := nil;
    CancelSrc := FSub.TurnCancel;
    if CancelSrc <> nil then
      CancelTok := CancelSrc.Token;
    if Gate.Enter(scFile, 1, -1, CancelTok, GateReason) <> sdRun then
    begin
      ToolRes := MakeToolResultError(ACall.Id, esExecuting, GateReason);
      TruncateToolResult(ToolRes);
      APart := MakeToolResultPart(ToolRes);
      FHook.FireHook(htPostToolUse, 'tool_result',
        HookPayloadToolResult(ACall.Name, ToolRes));
      Exit(False);
    end;
    GateHeld := True;
    FFileGateHeld := True;
  end;
  { 同路径锁（仅 file 通道有路径工具；无路径/提取失败跳过） }
  Kind := PathExtractKindOf(ACall.Name);
  LockPath := '';
  if Kind = pekSingle then
    LockPath := PathExtractSingle(AInput)
  else if Kind = pekPatchFirst then
    LockPath := PathExtractPatchFirst(AInput);
  if (LockPath <> '') and (Tbl <> nil) then
  begin
    if RegistryFindSpec(ACall.Name, Spec) then
      Mode := PathLockModeOf(ACall.Name, not Spec.Capabilities.IsReadOnly)
    else
      Mode := PathLockModeOf(ACall.Name, False);
    CancelTok := nil;
    CancelSrc := FSub.TurnCancel;
    if CancelSrc <> nil then
      CancelTok := CancelSrc.Token;
    if Tbl.Acquire(LockPath, Mode, -1, CancelTok, LockReason) <> pldHold then
    begin
      if GateHeld then
      begin
        Gate.Leave(scFile, 1);
        FFileGateHeld := False;
      end;
      ToolRes := MakeToolResultError(ACall.Id, esExecuting, LockReason);
      TruncateToolResult(ToolRes);
      APart := MakeToolResultPart(ToolRes);
      FHook.FireHook(htPostToolUse, 'tool_result',
        HookPayloadToolResult(ACall.Name, ToolRes));
      Exit(False);
    end;
    FFilePathHeld := LockPath;
    FFilePathMode := Mode;
  end;
  Result := True;
end;

procedure TTurnRunner.ReleaseFileLane;
var
  Gate: TSchedGate;
  Tbl: TPathLockTable;
begin
  if FFilePathHeld <> '' then
  begin
    Tbl := FTeam.PathLocks;
    if Tbl <> nil then
      Tbl.Release(FFilePathHeld, FFilePathMode);
    FFilePathHeld := '';
  end;
  if FFileGateHeld then
  begin
    Gate := FTeam.SchedGate;
    if Gate <> nil then
      Gate.Leave(scFile, 1);
    FFileGateHeld := False;
  end;
end;

procedure TTurnRunner.SnapshotParentMsgs(out AParent: TMessageArray);
var
  S: TSession;
  I: Integer;
begin
  AParent := nil;
  S := FCtx.Session;
  if S = nil then
    Exit;
  SetLength(AParent, S.MessageCount);
  for I := 0 to S.MessageCount - 1 do
    AParent[I] := S.GetMessage(I);
end;

function TTurnRunner.AllRunAgentCalls(const ACalls: TToolCallArray): Boolean;
var
  I: Integer;
begin
  Result := Length(ACalls) > 1;
  if not Result then
    Exit;
  for I := 0 to High(ACalls) do
    if ACalls[I].Name <> TOOL_RUN_AGENT then
      Exit(False);
end;

{ 刀 6：纯 run_agent 批并行扇出。前置（Decide/确认/pre-hook/校验）逐条
  走 PrepareToolCall 单源（turn 线程，确认通道安全）；存活者进 team 并行，
  结果按装配序回填（与完成序无关，确定性）；超帽装配失败逐条串行回落。
  混合批保持串行（正确性优先）。成员内确认 fail-closed（team 决断拒绝），
  与串行单 run_agent 的可确认语义差异见 runtime CONTRACT §3.2。 }
procedure TTurnRunner.ExecuteAgentTeam(const ACalls: TToolCallArray;
  out AParts: TPartArray; var AHookStop: Boolean);
var
  Team: TSubagentTeam;
  Inputs: array of string;
  Parent: TMessageArray;
  Surv: array of Integer;
  Fg: array of Integer;
  I, N, FgN: Integer;
  StopHit: Boolean;
  Spec: TToolSpec;
  Invoke: TToolInvoke;
  OutTxt: string;
  Ok: Boolean;
  St: TSubagentTeamState;
  JobId: string;
  JobErr: string;
  IjMsg: TMessage;
  ToolRes: TToolResult;
  Gate: TSchedGate;
  GateReason: string;
  GateHeld: Boolean;
  TeamCancelSrc: ICancellationSource;
  TeamCancelTok: ICancellationToken;
begin
  AHookStop := False;
  SetLength(AParts, Length(ACalls));
  SetLength(Surv, Length(ACalls));
  N := 0;
  StopHit := False;
  for I := 0 to High(ACalls) do
  begin
    if not PrepareToolCall(ACalls[I], Spec, Invoke, AParts[I], AHookStop) then
    begin
      if AHookStop then
      begin
        StopHit := True;
        Break;
      end;
      Continue;
    end;
    Surv[N] := I;
    Inc(N);
  end;
  if StopHit then
    Exit;
  if N = 0 then
    Exit;
  SnapshotParentMsgs(Parent);
  FToolCtx.InjectToolContext;
  { 刀 7：批内 background 项分流 jobs（回执即 part，结果走回注）；
    前景项压缩后进 team }
  SetLength(Fg, N);
  FgN := 0;
  for I := 0 to N - 1 do
  begin
    if InputWantsBackground(string(ACalls[Surv[I]].Input)) then
    begin
      if FTeam.JobRegistry.StartJob(string(ACalls[Surv[I]].Input), Parent,
        FCtx.Session, FCtx.NowTs, JobId, JobErr) then
        ToolRes := MakeToolResultOkText(ACalls[Surv[I]].Id,
          JobStartedText(JobId))
      else
        ToolRes := MakeToolResultError(ACalls[Surv[I]].Id, esExecuting,
          JobErr);
      TruncateToolResult(ToolRes);
      AParts[Surv[I]] := MakeToolResultPart(ToolRes);
      FHook.FireHook(htPostToolUse, 'tool_result',
        HookPayloadToolResult(ACalls[Surv[I]].Name, ToolRes));
    end
    else
    begin
      Fg[FgN] := Surv[I];
      Inc(FgN);
    end;
  end;
  if FgN = 0 then
    Exit;
  { 刀 8：起跑前插话检查——在途 team 跑满全程不抢占，边界处拦截并标记 }
  if FDrain.DrainInterject(IjMsg) then
  begin
    FCtx.Session.RecordMessage(IjMsg, 'runtime');
    for I := 0 to FgN - 1 do
    begin
      ToolRes := MakeToolResultError(ACalls[Fg[I]].Id, esExecuting,
        'interrupted by user interject');
      TruncateToolResult(ToolRes);
      AParts[Fg[I]] := MakeToolResultPart(ToolRes);
      FHook.FireHook(htPostToolUse, 'tool_result',
        HookPayloadToolResult(ACalls[Fg[I]].Name, ToolRes));
    end;
    Exit;
  end;
  SetLength(Inputs, FgN);
  for I := 0 to FgN - 1 do
    Inputs[I] := string(ACalls[Fg[I]].Input);
  { E1：整批占 FgN 个 agent lane 运行位（建池前准入；排队者不占执行线程）。
    拒绝具名 fail-closed（逐条落错 + hook，不静默丢）；拒绝不走串行回落
    （回落会绕过保护）。超静态帽（FgN > 通道运行帽）不进门，走既有
    串行回落（逐条经单路径门，顺序执行天然有界）。 }
  Gate := FTeam.SchedGate;
  GateHeld := False;
  if (Gate <> nil) and (FgN <= Gate.RunningCap(scAgent)) then
  begin
    TeamCancelTok := nil;
    TeamCancelSrc := FSub.TurnCancel;
    if TeamCancelSrc <> nil then
      TeamCancelTok := TeamCancelSrc.Token;
    if Gate.Enter(scAgent, FgN, -1, TeamCancelTok, GateReason) <> sdRun then
    begin
      for I := 0 to FgN - 1 do
      begin
        ToolRes := MakeToolResultError(ACalls[Fg[I]].Id, esExecuting,
          GateReason);
        TruncateToolResult(ToolRes);
        AParts[Fg[I]] := MakeToolResultPart(ToolRes);
        FHook.FireHook(htPostToolUse, 'tool_result',
          HookPayloadToolResult(ACalls[Fg[I]].Name, ToolRes));
      end;
      Exit;
    end;
    GateHeld := True;
  end;
  Team := TSubagentTeam.Create(FTeam.SubHost, FTeam.SubagentRegistry, FgN);
  try
    if not Team.Spawn(Inputs, Parent, FCtx.NowTs) then
    begin
      { 超帽回落：逐条串行（前置跑过第二遍；确认经 store 幂等，hook 为通知） }
      if GateHeld then
      begin
        Gate.Leave(scAgent, FgN);
        GateHeld := False;
      end;
      for I := 0 to FgN - 1 do
      begin
        if not RunOneToolCall(ACalls[Fg[I]], AParts[Fg[I]], AHookStop) then
          Break;
        if AHookStop then
          Break;
      end;
      Exit;
    end;
    Team.WaitAll(-1);
    for I := 0 to FgN - 1 do
    begin
      if Team.MemberResult(I, OutTxt, Ok, St) then
      begin
        if Ok then
          ToolRes := MakeToolResultOkText(ACalls[Fg[I]].Id, OutTxt)
        else
          ToolRes := MakeToolResultError(ACalls[Fg[I]].Id, esExecuting,
            OutTxt);
      end
      else
        ToolRes := MakeToolResultError(ACalls[Fg[I]].Id, esExecuting,
          'team member missing');
      TruncateToolResult(ToolRes);
      AParts[Fg[I]] := MakeToolResultPart(ToolRes);
      FHook.FireHook(htPostToolUse, 'tool_result',
        HookPayloadToolResult(ACalls[Fg[I]].Name, ToolRes));
    end;
  finally
    if GateHeld then
      Gate.Leave(scAgent, FgN);
    Team.Free;
  end;
end;

procedure TTurnRunner.ExecuteBatch(const ACalls: TToolCallArray;
  out AParts: TPartArray; var AHookStop: Boolean);
var
  I, J: Integer;
  IjMsg: TMessage;
  ToolRes: TToolResult;
begin
  { 刀 6：纯 run_agent 批（>1）并行扇出；混合批保持串行（正确性优先）。
    前置判定逐条单源复用，混合批 blocked/schema 校验完整性不变。 }
  if AllRunAgentCalls(ACalls) then
  begin
    ExecuteAgentTeam(ACalls, AParts, AHookStop);
    Exit;
  end;
  { 串行执行（零拷贝 Input 引用，复用预算/hook 单源） }
  SetLength(AParts, Length(ACalls));
  for I := 0 to High(ACalls) do
  begin
    { 刀 8：插话抢占——批首/批间取用并落盘；剩余调用标记中断不再执行
      （调用方照常组 tool 消息 + 重推理，插话已在上下文中） }
    if FDrain.DrainInterject(IjMsg) then
    begin
      FCtx.Session.RecordMessage(IjMsg, 'runtime');
      for J := I to High(ACalls) do
      begin
        ToolRes := MakeToolResultError(ACalls[J].Id, esExecuting,
          'interrupted by user interject');
        TruncateToolResult(ToolRes);
        AParts[J] := MakeToolResultPart(ToolRes);
        FHook.FireHook(htPostToolUse, 'tool_result',
          HookPayloadToolResult(ACalls[J].Name, ToolRes));
      end;
      Break;
    end;
    if not RunOneToolCall(ACalls[I], AParts[I], AHookStop) then
      Break;
    if AHookStop then
      Break;
  end;
end;

function TTurnRunner.ReInfer(const ATools: array of TToolSpec;
  out AAsst: TMessage; out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMs: TInt64Array): Boolean;
var
  Msgs: array of TMessage;
  I: Integer;
begin
  SetLength(Msgs, FCtx.Session.MessageCount);
  for I := 0 to FCtx.Session.MessageCount - 1 do
    Msgs[I] := FCtx.Session.GetMessage(I);
  Result := FReq.RequestAndFoldResilient(Msgs, ATools, AAsst, ADeltas, AThinkMs);
end;

procedure TTurnRunner.Run(const AUserMessage: TMessage);
var
  Tools: TToolSpecArray;
  Msgs: array of TMessage;
  Deltas: specialize TArray<TStreamDelta>;
  Asst: TMessage;
  ThinkMsList: TInt64Array;
  ToolCalls: TToolCallArray;
  Round: Integer;
  Parts: TPartArray;
  ToolMsg: TMessage;
  I: Integer;
  HookStop: Boolean;
  SteerDrained: Boolean;
  SteerMsg: TMessage;
  JobsDrained: Boolean;
  JobMsg: TMessage;
  S: TSession;
begin
  S := FCtx.Session;
  FCtx.StateMgr.NewTurnCancel;
  FCtx.SetStateByEnum(1); // asPreparing
  FBudget.BudgetMgr.ResetTurn;
  S.RecordMessage(AUserMessage, 'runtime');
  { 刀 7：上轮遗留的后台完成项先并入上下文（首轮推理即见） }
  if FDrain.DrainJobs(JobMsg) then
    S.RecordMessage(JobMsg, 'runtime');
  FCtx.SetStateByEnum(2); // asInferring
  BuildVisibleTools(Tools);
  SetLength(Msgs, S.MessageCount);
  for I := 0 to S.MessageCount - 1 do
    Msgs[I] := S.GetMessage(I);
  if not FReq.RequestAndFoldResilient(Msgs, Tools, Asst, Deltas, ThinkMsList) then
  begin
    if FCtx.CancelPending then
      FCtx.SetStateByEnum(8) // asCancelled
    else
      FCtx.SetStateByEnum(9); // asFailed
    Exit;
  end;
  S.RecordMessage(Asst, 'runtime');
  FBudget.DeductBudget(FBudget.WeightedTokens(Deltas), 0);
  if FCtx.CancelPending then
  begin
    FCtx.SetStateByEnum(0);
    Exit;
  end;
  ToolCalls := CollectToolUses(Asst);
  Round := 0;
  while (Length(ToolCalls) > 0) and (Round < FBudget.BudgetMgr.MaxToolRounds)
    and (not FBudget.BudgetMgr.BudgetHit) do
  begin
    if FCtx.CancelPending then
    begin
      FCtx.SetStateByEnum(0);
      Exit;
    end;
    { Wave 2 刀 5: steer 取用——到轮次边界即并入上下文并重推理，
      陈旧 ToolCalls 本轮不再执行（steer 重定向语义，D31） }
    SteerDrained := FDrain.DrainSteer(SteerMsg);
    if SteerDrained then
    begin
      FCtx.SetStateByEnum(2); // asInferring
      if not ReInfer(Tools, Asst, Deltas, ThinkMsList) then
      begin
        if FCtx.CancelPending then
          FCtx.SetStateByEnum(8)
        else
          FCtx.SetStateByEnum(9);
        Exit;
      end;
      S.RecordMessage(Asst, 'runtime');
      ToolCalls := CollectToolUses(Asst);
      FBudget.DeductBudget(FBudget.WeightedTokens(Deltas), 0);
      if FBudget.BudgetMgr.BudgetHit then
        Break;
      Continue;
    end;
    { 刀 7：后台完成项取用——并入上下文并重推理（与 steer 同语义；
      本轮陈旧 ToolCalls 不再执行，结果已在消息中） }
    JobsDrained := FDrain.DrainJobs(JobMsg);
    if JobsDrained then
    begin
      FCtx.SetStateByEnum(2); // asInferring
      if not ReInfer(Tools, Asst, Deltas, ThinkMsList) then
      begin
        if FCtx.CancelPending then
          FCtx.SetStateByEnum(8)
        else
          FCtx.SetStateByEnum(9);
        Exit;
      end;
      S.RecordMessage(Asst, 'runtime');
      ToolCalls := CollectToolUses(Asst);
      FBudget.DeductBudget(FBudget.WeightedTokens(Deltas), 0);
      if FBudget.BudgetMgr.BudgetHit then
        Break;
      Continue;
    end;
    if FBudget.BudgetMgr.IsExhausted then
      Break;
    if (FBudget.BudgetMgr.DoomThreshold > 0) and (not FFin.AskIfDoomLoop(ToolCalls)) then
      Break;
    FCtx.SetStateByEnum(3); // asToolPending
    HookStop := False;
    ExecuteBatch(ToolCalls, Parts, HookStop);
    if HookStop then
      Break;
    FCtx.SetStateByEnum(6); // asObserving
    ToolMsg := Default(TMessage);
    ToolMsg.Id := S.NextId('msg');
    ToolMsg.Role := mrTool;
    ToolMsg.Parts := Parts;
    S.RecordMessage(ToolMsg, 'runtime');
    FBudget.DeductBudget(0, Length(ToolCalls));
    if FBudget.BudgetMgr.IsExhausted then
      Break;
    Inc(Round);
    FCtx.SetStateByEnum(2); // asInferring
    if not ReInfer(Tools, Asst, Deltas, ThinkMsList) then
    begin
      if FCtx.CancelPending then
        FCtx.SetStateByEnum(8)
      else
        FCtx.SetStateByEnum(9);
      Exit;
    end;
    S.RecordMessage(Asst, 'runtime');
    ToolCalls := CollectToolUses(Asst);
    FBudget.DeductBudget(FBudget.WeightedTokens(Deltas), 0);
    if FBudget.BudgetMgr.BudgetHit then
      Break;
    if (Round >= FBudget.BudgetMgr.MaxToolRounds) and (Length(ToolCalls) > 0) then
    begin
      SetLength(Parts, Length(ToolCalls));
      for I := 0 to High(ToolCalls) do
        Parts[I] := MakeToolResultPart(
          MakeToolResultError(ToolCalls[I].Id, esExecuting,
            'step limit reached: ' + IntToStr(FBudget.BudgetMgr.MaxToolRounds) + ' rounds'));
      ToolMsg := Default(TMessage);
      ToolMsg.Id := S.NextId('msg');
      ToolMsg.Role := mrTool;
      ToolMsg.Parts := Parts;
      S.RecordMessage(ToolMsg, 'runtime');
      SetLength(ToolCalls, 0);
      if not FFin.FinishWithText('max_steps') then
        Exit;
    end;
  end;
  if S.PersistEnabled then
    S.FlushPersist;
  FCtx.SetStateByEnum(7); // asCompleting
  FCtx.SetStateByEnum(0); // asIdle
end;

end.
