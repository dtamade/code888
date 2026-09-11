unit code888.runtime.subagent;
{**
 * M8 ④ 子代理控制面与编排簇（刀 77 第一片登记簿 + 刀 78 第二片编排迁出）。
 *
 * 刀 78 自 code888.runtime 抽出子代理编排三方法（SubagentResilient /
 * SubagentCompletion / RunSubagentText）。宿主能力经 ISubagentHost 端口
 * 注入——端口由本单元（消费方）定义，宿主（runtime）实现，零反向依赖
 * （对照：opencode TaskPromptOps 窄端口 / codex SessionTask 显式能力束 /
 * grok-build ToolCallContext 调用期取值，见 docs/reference-codebases.md）。
 *
 * per-turn / per-config 可变成员（取消源、确认回调、session 绑定、重试上限）
 * 一律经端口方法调用期解引，不构造期快照。纯簿记部分（登记簿）无 IO、
 * 无线程、不持 session/provider 引用。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.async.cancellation,
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.thread.intf,
  nextpas.core.agent.resilience,
  code888.protocol,
  code888.provider,
  code888.tools.base,
  code888.workspace.permission;

type
  { turn 旧取消源 → 异步令牌视图（C10 重载迁移桥；tools.exec 同款反向镜像，
    归 runtime 侧以避 tools 依赖倒置）。Cancel 置本地位（源不可反向取消）；
    源侧切换只经轮询可见（WaitCancelMs 分片语义不变）。 }
  TTurnCancelAsyncView = class(TInterfacedObject, IAsyncCancellationToken)
  private
    FSrc: ICancellationToken;
    FLocal: Boolean;
    FCbs: array of TCancelCallback;
    FCtxs: array of Pointer;
  public
    constructor Create(const ASrc: ICancellationToken);
    procedure Cancel;
    function IsCancelled: Boolean;
    procedure OnCancel(ACallback: TCancelCallback; AContext: Pointer = nil);
    procedure RemoveOnCancel(ACallback: TCancelCallback; AContext: Pointer = nil);
    function CreateChildToken: IAsyncCancellationToken;
    procedure DetachFromParent;
    function WaitForCancel(ATimeoutMs: UInt32 = 0): Boolean;
  end;

{ 旧源转异步视图（nil 源/token → nil 令牌；WaitCancelMs 空等价 False 不变） }
function AsyncTurnCancel(const ASource: ICancellationSource): IAsyncCancellationToken;

type
  TSubagentState = (ssRunning, ssDone, ssFailed, ssCancelled);

  { 子代理句柄——值语义（不持 session/provider 引用 = 弱注册表） }
  TSubagentHandle = record
    Id: string;
    Prompt: string;
    State: TSubagentState;
    CreatedTs: string;
    DoneTs: string;
    Output: string;
    Ok: Boolean;
  end;

  { Id 源：宿主对象绑定（运行期经绑定实例解引用） }
  TSubagentIdFn = function(const APrefix: string): string of object;
  { 时钟源：宿主对象绑定 }
  TSubagentNowFn = function: string of object;

  { K71：整轮重试前通知呈现层清直播尾（刀 78 自 runtime 迁入；
    runtime 以同名别名保持公开名不变） }
  TRuntimeRestartCallback = procedure;
  { K72：子代理弹性封装三态——soOk=AAsst 有效；soAbort=取消或瞬态
    （transport 异常/流中断）预算尽（AErr 带因，工具失败出口）；
    soFoldError=确定性 Fold 失败不重试（AErr 带因，tool_result 错误出口，
    主 turn 继续——S32 既有语义保持） }
  TSubagentOutcome = (soOk, soAbort, soFoldError);

  TMessageArray = array of TMessage;

  { 子代理编排宿主端口（刀 78）——消费方定义，runtime 实现适配。
    分组：推理 / 重试策略 / 取消 / 事件通知 / 会话资源 / 工具裁决审批 / 预算。
    标注「调用期解引」的方法对应 runtime 内每 turn / 每次配置可变的成员，
    实现侧必须实时读取字段而非缓存 }
  ISubagentHost = interface
    ['{B8C88801-0D22-4F18-9B01-C0DE888F0078}']
    { ── 推理 ── }
    { provider 推理入口（FProvider.ChatCompletion 包装）；调用期解引 provider 绑定 }
    function ChatComplete(const AMessages: TMessageArray;
      const ATools: TToolSpecArray): ILLMCompletion;
    { 流排空：deltas 收集 + 观察者回调 + 逐思考窗口计时 }
    procedure DrainObserved(const AComp: ILLMCompletion;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMsList: TInt64Array);
    { ── 重试策略 ── }
    function ProviderMaxRetries: Integer;
    function ErrorRetryable(const E: ELLMError): Boolean;
    function RetryDelayMs(const E: ELLMError; AAttempt: Integer): Int64;
    function BackoffMs(AAttempt: Integer): Int64;
    { ── 取消 ── }
    { 本 turn 取消源——每 turn 换装，调用期解引 (C1: ICancellationSource 归一，锚 core WaitCancelMs) }
    function TurnCancel: ICancellationSource;
    { cancelled 态判定（状态机已落 cancelled 则 True） }
    function CancelPendingNow: Boolean;
    { ── 事件通知 ── }
    { 流中断整轮重试事件（session_state Inferring，与 AppendRetryEvent 同格式） }
    procedure StreamRetryEvent(const AReason: string; AAttempt, AMax: Integer;
      ADelayMs: Int64);
    { 整轮重启前通知呈现层（nil=不通知）；调用期解引回调槽位 }
    function RestartCallback: TRuntimeRestartCallback;
    { K83：流恢复信号——重试瞬态提示清除（deltas 交付即流已活动；
      子代理路径主 turn 状态不迁移，须显式清防残留） }
    procedure StreamResumed;
    { ── 会话资源 ── }
    { 下一条 assistant 消息 Id（FSession.NextId('msg') 包装）；BindSession
      可重绑，调用期解引 }
    function NextMessageId: string;
    { 会话预算耗尽 or 本 turn 预算命中 }
    function BudgetExhausted: Boolean;
    { ── 工具裁决审批 ── }
    { 全量可见工具（子代理过滤剔 run_agent 在编排侧做） }
    function AllTools: TToolSpecArray;
    { 逐命令权限裁决上下文（git -C 目标 memo 缓存，有 IO） }
    function DecisionContext(const ASpec: TToolSpec;
      const AInput: string): TPermissionContext;
    { per-tool 上下文注入（Exec 超时+沙箱）并返回当前工具上下文快照 }
    function AcquireToolCtx: TToolContext;
    function HasConfirmCallback: Boolean;
    { 确认回调询问；False=回调本身失败 }
    function ConfirmAsk(const AName, AReason: string;
      out AApproved: Boolean; out AFeedback: string): Boolean;
    { 审批存储查/写（runtime 持有存储，var 变异经端口包装） }
    function ApprovalCheck(const AKey: string;
      out AApproved: Boolean): Boolean;
    procedure ApprovePut(const AKey: string; AApproved: Boolean);
    { B86：计划审批审计直通（载荷与主 turn B68/B69 同形，见 PlanAuditPayload；
      仅交互式 plan 批准/拒绝调用，存储重放不记——规则同 B68） }
    procedure AuditPlanDecision(const ACallId, AToolName: string;
      AApproved: Boolean; const AFeedback: string);
    { ── 预算 ── }
    function MaxToolRounds: Integer;
    { 与主 turn 一致的预算扣减（子代理消耗计入全局） }
    procedure BudgetDeduct(ATokens, ATools: Int64);
  end;

  { 会话生命周期累计的子代理句柄登记簿（值拷贝进出） }
  TSubagentRegistry = class
  private
    FIdFn: TSubagentIdFn;
    FNowFn: TSubagentNowFn;
    FItems: array of TSubagentHandle;
  public
    constructor Create(AIdFn: TSubagentIdFn; ANowFn: TSubagentNowFn);
    { 追加 ssRunning 条目并返回索引；prompt 从 input-json 宽松提取
      （坏 JSON/缺键/非对象根=空串） }
    function RegisterStart(const AInputJson, ATs: string): Integer;
    { 终态收敛：cancelled > done > failed；越界索引静默忽略 }
    procedure RegisterEnd(AIndex: Integer; const AOutput: string;
      AOk, ACancelled: Boolean);
    function Count: Integer;
    { 值拷贝；越界返回空句柄（Default） }
    function HandleAt(AIndex: Integer): TSubagentHandle;
    procedure Reset;
  end;

  { K72：子代理版弹性封装（SubagentCompletion → Fold）——流中断预算内
    整轮重发，事件/退避/重启回调经端口与主路径同源；出口三态见
    TSubagentOutcome（刀 78 自 TRuntime.SubagentResilient 迁入，逻辑逐行保持） }
function SubagentResilient(const AH: ISubagentHost;
  const AMessages: array of TMessage;
  const ATools: array of TToolSpec;
  out AAsst: TMessage;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array; out AErr: string): TSubagentOutcome;

{ S32: subagent 专用 completion——无压缩、失败不落 session 状态；
  错误转字符串由 run_agent tool_result 承载；False=取消
  （刀 78 自 TRuntime.SubagentCompletion 迁入，逻辑逐行保持） }
function SubagentCompletion(const AH: ISubagentHost;
  const AMessages: array of TMessage;
  const ATools: array of TToolSpec;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AErr: string; out AThinkMsList: TInt64Array): Boolean;

{ S32: 执行子代理（独立消息上下文 + 工具循环）；
  AOut=结果文本/错误信息；AOk=任务结果；函数值 False=取消
  （刀 78 自 TRuntime.RunSubagentText 迁入，逻辑逐行保持） }
function RunSubagentText(const AH: ISubagentHost; const AInput: string;
  out AOut: string; out AOk: Boolean): Boolean;

{ B86：计划审批审计载荷单源（主 turn B68/B69 与子代理编排三消费：
  批准 → (call_id, tool)；拒绝 → (call_id, tool, feedback)。
  字段序与既有落盘形状逐字节一致，转调方只换构造不换文面） }
function PlanAuditPayload(const ACallId, AToolName, AFeedback: string;
  AApproved: Boolean): string;

{ 审批+执行前置单源（与 turn.pas RunOneToolCall 同语义；turn 待迁入防双轨漂移） }
function SubagentConfirmReason(ANeedPolicy: Boolean): string;
function SubagentInvokeNotFoundPart(const ACall: TToolCall): TPart;
{ True=已决断（APart 已填，调用方 Continue），False=放行执行 }
function SubagentAuthorizeCall(const AH: ISubagentHost; const ACall: TToolCall;
  const ASpec: TToolSpec; const ADecision: TPermissionDecision;
  out APart: TPart): Boolean;

implementation

uses
  nextpas.core.json.builder,
  code888.tools;

constructor TTurnCancelAsyncView.Create(const ASrc: ICancellationToken);
begin
  inherited Create;
  FSrc := ASrc;
end;

procedure TTurnCancelAsyncView.Cancel;
var
  I: Integer;
begin
  FLocal := True;
  for I := 0 to High(FCbs) do
    FCbs[I](FCtxs[I]);
  SetLength(FCbs, 0);
  SetLength(FCtxs, 0);
end;

function TTurnCancelAsyncView.IsCancelled: Boolean;
begin
  Result := FLocal or ((FSrc <> nil) and FSrc.IsCancelled);
end;

procedure TTurnCancelAsyncView.OnCancel(ACallback: TCancelCallback; AContext: Pointer);
begin
  if IsCancelled then
  begin
    ACallback(AContext);
    Exit;
  end;
  SetLength(FCbs, Length(FCbs) + 1);
  SetLength(FCtxs, Length(FCtxs) + 1);
  FCbs[High(FCbs)] := ACallback;
  FCtxs[High(FCtxs)] := AContext;
end;

procedure TTurnCancelAsyncView.RemoveOnCancel(ACallback: TCancelCallback; AContext: Pointer);
var
  I, J: Integer;
begin
  for I := High(FCbs) downto 0 do
    if (FCbs[I] = ACallback) and (FCtxs[I] = AContext) then
    begin
      for J := I to High(FCbs) - 1 do
      begin
        FCbs[J] := FCbs[J + 1];
        FCtxs[J] := FCtxs[J + 1];
      end;
      SetLength(FCbs, Length(FCbs) - 1);
      SetLength(FCtxs, Length(FCtxs) - 1);
    end;
end;

function TTurnCancelAsyncView.CreateChildToken: IAsyncCancellationToken;
begin
  Result := TTurnCancelAsyncView.Create(FSrc);
end;

procedure TTurnCancelAsyncView.DetachFromParent;
begin
  { 无父侧注册表（子只共享源引用），摘链 no-op（幂等安全） }
end;

function TTurnCancelAsyncView.WaitForCancel(ATimeoutMs: UInt32): Boolean;
begin
  if FLocal then
    Exit(True);
  if FSrc = nil then
    Exit(False);
  if ATimeoutMs = 0 then
    Exit(IsCancelled);
  Result := IsCancelled or FSrc.WaitCancellation(Int64(ATimeoutMs) * 1000000);
end;

function AsyncTurnCancel(const ASource: ICancellationSource): IAsyncCancellationToken;
begin
  Result := nil;
  if (ASource = nil) or (ASource.Token = nil) then
    Exit;
  Result := TTurnCancelAsyncView.Create(ASource.Token);
end;

function PlanAuditPayload(const ACallId, AToolName, AFeedback: string;
  AApproved: Boolean): string;
var
  B: IJsonBuilder;
begin
  if AApproved then
    B := JsonBuilder(64)
  else
    B := JsonBuilder(128);
  B.BeginObject;
  B.Key('call_id'); B.Str(ACallId);
  B.Key('tool'); B.Str(AToolName);
  if not AApproved then
  begin
    B.Key('feedback'); B.Str(AFeedback);
  end;
  B.EndObject;
  Result := B.ToString;
end;

constructor TSubagentRegistry.Create(AIdFn: TSubagentIdFn; ANowFn: TSubagentNowFn);
begin
  inherited Create;
  FIdFn := AIdFn;
  FNowFn := ANowFn;
end;

function TSubagentRegistry.RegisterStart(const AInputJson, ATs: string): Integer;
var
  Doc: IJsonDocument;
  N: Integer;
begin
  N := Length(FItems);
  SetLength(FItems, N + 1);
  FItems[N].Id := FIdFn('sa');
  FItems[N].State := ssRunning;
  FItems[N].CreatedTs := ATs;
  FItems[N].Prompt := '';
  if TryJsonParse(AInputJson, Doc) and Assigned(Doc) then
  begin
    if Doc.Root.IsObject and Doc.Root.ObjectGet('prompt').IsValid then
      FItems[N].Prompt := Doc.Root.ObjectGet('prompt').AsStr.ToString;
  end;
  Result := N;
end;

procedure TSubagentRegistry.RegisterEnd(AIndex: Integer; const AOutput: string;
  AOk, ACancelled: Boolean);
begin
  if (AIndex < 0) or (AIndex > High(FItems)) then
    Exit;
  FItems[AIndex].Output := AOutput;
  FItems[AIndex].Ok := AOk;
  FItems[AIndex].DoneTs := FNowFn();
  if ACancelled then
    FItems[AIndex].State := ssCancelled
  else if AOk then
    FItems[AIndex].State := ssDone
  else
    FItems[AIndex].State := ssFailed;
end;

function TSubagentRegistry.Count: Integer;
begin
  Result := Length(FItems);
end;

function TSubagentRegistry.HandleAt(AIndex: Integer): TSubagentHandle;
begin
  Result := Default(TSubagentHandle);
  if (AIndex >= 0) and (AIndex < Length(FItems)) then
    Result := FItems[AIndex];
end;

procedure TSubagentRegistry.Reset;
begin
  SetLength(FItems, 0);
end;

{ K72：子代理版弹性封装。与 RequestAndFoldResilient 同构——流中断重试
  共用事件/退避/重启回调；差异仅在出口语义（S32：错误转字符串由
  run_agent tool_result 承载，不落主 session 失败状态） }
function SubagentResilient(const AH: ISubagentHost;
  const AMessages: array of TMessage;
  const ATools: array of TToolSpec;
  out AAsst: TMessage;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array; out AErr: string): TSubagentOutcome;
var
  Attempt: Integer;
  DelayMs: Int64;
  RCb: TRuntimeRestartCallback;
begin
  AErr := '';
  Result := soAbort;
  Attempt := 0;
  while True do
  begin
    if not SubagentCompletion(AH, AMessages, ATools, ADeltas, AErr, AThinkMsList) then
      Exit(soAbort);   { 取消 / 瞬态异常预算尽（AErr 已带因） }
    { K83：流恢复——清重试瞬态提示（幂等；首试即成时 note 本空） }
    AH.StreamResumed;
    if AH.CancelPendingNow then
      Exit(soAbort);
    if FoldStreamDeltas(ADeltas, AH.NextMessageId, AAsst, AErr, AThinkMsList) then
      Exit(soOk);
    { 确定性 Fold 失败（malformed 等）不重试——S32 语义保持（tool_result
      错误串、主 turn 继续） }
    if not StreamDeltasTransportBroken(ADeltas) then
      Exit(soFoldError);
    { 流中断重试耗尽 = 瞬态传输失败 → 工具失败出口（与 M8 transport
      异常耗尽同族；AErr 补前缀对齐 SubagentCompletion 格式） }
    if Attempt >= AH.ProviderMaxRetries then
    begin
      AErr := 'run_agent: ' + AErr;
      Exit(soAbort);
    end;
    Inc(Attempt);
    DelayMs := AH.BackoffMs(Attempt);
    AH.StreamRetryEvent(AErr, Attempt, AH.ProviderMaxRetries, DelayMs);
    RCb := AH.RestartCallback;
    if Assigned(RCb) then
      RCb();
    { core WaitCancelMs 单点（取消优先 + 溢出守卫内建；C10 异步重载） }
    if WaitCancelMs(AsyncTurnCancel(AH.TurnCancel), DelayMs) then
      Exit(soAbort);
  end;
end;

function SubagentCompletion(const AH: ISubagentHost;
  const AMessages: array of TMessage;
  const ATools: array of TToolSpec;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AErr: string; out AThinkMsList: TInt64Array): Boolean;
var
  Comp: ILLMCompletion;
  Attempt: Integer;
  E2: ELLMError;
  DelayMs: Int64;
  Cur: TMessageArray;
  ToolsArr: TToolSpecArray;
  I: Integer;
begin
  AErr := '';
  AThinkMsList := nil;
  Attempt := 0;
  { 端口收动态数组——open array 一次性拷贝（内容循环内不变） }
  SetLength(ToolsArr, Length(ATools));
  for I := 0 to High(ATools) do
    ToolsArr[I] := ATools[I];
  while True do
  begin
    try
      { 子代理上下文由调用方持有（不会像 RequestCompletion 那样
        在压缩重试时重建为主 session 消息） }
      SetLength(Cur, Length(AMessages));
      for I := 0 to High(AMessages) do
        Cur[I] := AMessages[I];
      Comp := AH.ChatComplete(Cur, ToolsArr);
      AH.DrainObserved(Comp, ADeltas, AThinkMsList);
      Exit(True);
    except
      { B62：排空打断（主 turn 取消在子流内）→ soAbort（S32 取消出口；
        EAbort 门与 ECore/ENextPasError 无交集，首捕获优先级显式） }
      on E: EAbort do
      begin
        if AH.CancelPendingNow then
          AErr := 'run_agent: cancelled'
        else
          AErr := 'run_agent: aborted: ' + E.Message;
        Exit(False);
      end;
      on E: ELLMError do
      begin
        { S32: 子代理不做上下文压缩（嵌套上下文由调用方控制）；
          错误转字符串返回，不落 session 失败状态（主 turn 继续） }
        if E.Code = lecContextOverflow then
        begin
          AErr := 'run_agent: context overflow: ' + E.Message;
          Exit(False);
        end;
        if (not AH.ErrorRetryable(E)) or (Attempt >= AH.ProviderMaxRetries) then
        begin
          AErr := 'run_agent: ' + E.Message;
          Exit(False);
        end;
        E2 := E;
      end;
      { 预算耗尽经宿主端口判定，不直连 session 域 }
      on E: ECore do
      begin
        if AH.BudgetExhausted then
          AErr := 'run_agent: budget exhausted: ' + E.Message
        else
          AErr := 'run_agent: internal: ' + E.Message;
        Exit(False);
      end;
      on E: ENextPasError do
      begin
        AErr := 'run_agent: internal: ' + E.Message;
        Exit(False);
      end;
    end;
    Inc(Attempt);
    { 与主循环一致的退避重试（共享取消源；C10 异步重载） }
    DelayMs := AH.RetryDelayMs(E2, Attempt);
    if WaitCancelMs(AsyncTurnCancel(AH.TurnCancel), DelayMs) then
      Exit(False);
  end;
end;

{ ── S32: subagent（run_agent 工具后端） ────────────────────────────────── }

function SubagentConfirmReason(ANeedPolicy: Boolean): string;
begin
  if ANeedPolicy then
    Result := 'permission policy requires confirmation'
  else
    Result := 'tool capability requires confirmation';
end;

function SubagentInvokeNotFoundPart(const ACall: TToolCall): TPart;
begin
  Result := MakeToolResultPart(
    MakeToolResultError(ACall.Id, esExecuting, 'tool invoke not found'));
end;

{ B69/B81 文面镜像：与 hooks.ConfirmDenyMessage 逐字一致，本层不 trim }
function SubagentDenyText(const AToolName, AFeedback: string): string;
begin
  Result := 'user denied: ' + AToolName;
  if AFeedback <> '' then
    Result := Result + ' (feedback: ' + AFeedback + ')';
end;

function SubagentAuthorizeCall(const AH: ISubagentHost; const ACall: TToolCall;
  const ASpec: TToolSpec; const ADecision: TPermissionDecision;
  out APart: TPart): Boolean;
var
  ConfirmReason, ApproveKey, ConfirmFeedback: string;
  ApproveOk: Boolean;
begin
  Result := False;
  if not (ADecision.NeedConfirm or ASpec.Capabilities.NeedsConfirm) then
    Exit(False);
  ConfirmReason := SubagentConfirmReason(ADecision.NeedConfirm);
  ApproveKey := MakeApprovalKey(ACall.Name, string(ACall.Input));
  if AH.ApprovalCheck(ApproveKey, ApproveOk) then
  begin
    if not ApproveOk then
    begin
      APart := MakeToolResultPart(
        MakeToolResultError(ACall.Id, esAuthorizing, 'user denied: ' + ACall.Name));
      Exit(True);
    end;
    Exit(False);
  end;
  if not AH.HasConfirmCallback then
  begin
    APart := MakeToolResultPart(
      MakeToolResultError(ACall.Id, esAuthorizing, 'needs confirm: ' + ACall.Name));
    Exit(True);
  end;
  ConfirmFeedback := '';
  if not AH.ConfirmAsk(ACall.Name, ConfirmReason, ApproveOk, ConfirmFeedback) then
  begin
    APart := MakeToolResultPart(
      MakeToolResultError(ACall.Id, esAuthorizing, 'confirm callback failed'));
    Exit(True);
  end;
  AH.ApprovePut(ApproveKey, ApproveOk);
  if not ApproveOk then
  begin
    APart := MakeToolResultPart(
      MakeToolResultError(ACall.Id, esAuthorizing,
        SubagentDenyText(ACall.Name, ConfirmFeedback)));
    if ACall.Name = TOOL_PLAN then
      AH.AuditPlanDecision(ACall.Id, ACall.Name, False, ConfirmFeedback);
    Exit(True);
  end;
  if ACall.Name = TOOL_PLAN then
    AH.AuditPlanDecision(ACall.Id, ACall.Name, True, '');
  Result := False;
end;

function RunSubagentText(const AH: ISubagentHost; const AInput: string;
  out AOut: string; out AOk: Boolean): Boolean;
var
  Doc, Doc2: IJsonDocument;
  Prompt: string;
  SubMsgs: TMessageArray;
  SubTools: TToolSpecArray;
  AllTs: TToolSpecArray;
  SubDeltas: specialize TArray<TStreamDelta>;
  SubAsst: TMessage;
  SubErr: string;
  SubThinkMsList: TInt64Array;
  SubCalls: TToolCallArray;
  SubParts: array of TPart;
  SubRound: Integer;
  I, Cnt: Integer;
  Spec: TToolSpec;
  FoundSpec: Boolean;
  PermCtx: TPermissionContext;
  Decision: TPermissionDecision;
  Invoke: TToolInvoke;
  ToolCtxSnap: TToolContext;
  InputVal: TJsonValue;
  { S11: 调用侧 schema 校验错误描述 }
  CheckErr: string;
  ToolRes: TToolResult;
  PromptVal: TJsonValue;
  MsgIdx: Integer;
  Idx: Integer;
begin
  Result := True;
  AOk := False;
  AOut := '';

  { 解析 prompt；语义错误 → ok:false（函数值 True=完成但失败） }
  if not (TryJsonParse(AInput, Doc) and Assigned(Doc)) then
  begin
    AOut := 'run_agent: invalid input json';
    Exit(True);
  end;
  Prompt := '';
  if Doc.Root.IsObject then
  begin
    PromptVal := Doc.Root.ObjectGet('prompt');
    if PromptVal.IsValid and (PromptVal.Kind = jnkString) then
      Prompt := PromptVal.AsStr.ToString;
  end;
  if Prompt = '' then
  begin
    AOut := 'run_agent: missing prompt';
    Exit(True);
  end;

  if AH.BudgetExhausted then
  begin
    AOut := 'run_agent: budget exhausted';
    Exit(True);
  end;

  { 子代理上下文：单条 user(prompt)；独立于主 session }
  SetLength(SubMsgs, 1);
  SubMsgs[0] := MakeTextMessage('sa0', mrUser, Prompt);

  { 子代理可见工具 = 主可见工具剔除 run_agent（深度 1，禁止孙代嵌套） }
  AllTs := AH.AllTools;
  SetLength(SubTools, 0);
  Cnt := 0;
  for I := 0 to High(AllTs) do
    if (AllTs[I].Exposure <> teHidden) and (AllTs[I].Name <> TOOL_RUN_AGENT) then
      Inc(Cnt);
  SetLength(SubTools, Cnt);
  Cnt := 0;
  for I := 0 to High(AllTs) do
    if (AllTs[I].Exposure <> teHidden) and (AllTs[I].Name <> TOOL_RUN_AGENT) then
    begin
      SubTools[Cnt] := AllTs[I];
      Inc(Cnt);
    end;

  { 子代理首轮推理（流经共享观察者 → 主会话可见）。K72：流中断预算内重启 }
  case SubagentResilient(AH, SubMsgs, SubTools, SubAsst, SubDeltas,
    SubThinkMsList, SubErr) of
    soOk: ; { 首轮推理成功 → 下方工具循环 }
    soAbort:
      begin
        AOut := SubErr;
        if AOut = '' then
          AOut := 'run_agent: cancelled';
        Exit(False);
      end;
    soFoldError:
      begin
        AOut := 'run_agent: ' + SubErr;
        Exit(True);
      end;
  end;

  { 子代理工具循环（串行；预算/轮次上限与主 turn 一致防失控） }
  SubCalls := CollectToolUses(SubAsst);
  SubRound := 0;
  while (Length(SubCalls) > 0) and (SubRound < AH.MaxToolRounds) do
  begin
    if AH.CancelPendingNow then
      Exit(False);
    if AH.BudgetExhausted then
      Break;

    SetLength(SubParts, Length(SubCalls));
    for I := 0 to High(SubCalls) do
    begin
      { 裁决（与主循环同语义；CallInput=子代理工具输入） }
      FoundSpec := FindToolSpec(SubCalls[I].Name, Spec);
      if FoundSpec then
      begin
        PermCtx := AH.DecisionContext(Spec, string(SubCalls[I].Input));
        Decision := Decide(Spec, PermCtx);
      end
      else
      begin
        Decision.Allowed := False;
        Decision.Reason := 'unknown tool: ' + SubCalls[I].Name;
        Decision.NeedConfirm := False;
      end;
      if not Decision.Allowed then
      begin
        SubParts[I] := MakeToolResultPart(
          MakeToolResultError(SubCalls[I].Id, esAuthorizing, Decision.Reason));
        Continue;
      end;

      { 审批：共享单源 SubagentAuthorizeCall（与主 turn 同语义，含 plan 审计） }
      if SubagentAuthorizeCall(AH, SubCalls[I], Spec, Decision, SubParts[I]) then
        Continue;

      { 执行（串行；run_agent 已剔除，无嵌套） }
      Invoke := FindTool(SubCalls[I].Name);
      if not Assigned(Invoke) then
      begin
        SubParts[I] := SubagentInvokeNotFoundPart(SubCalls[I]);
        Continue;
      end;
      if TryJsonParse(string(SubCalls[I].Input), Doc2) and Assigned(Doc2) then
        InputVal := Doc2.Root
      else
      begin
        TryJsonParse('{}', Doc2);
        InputVal := Doc2.Root;
      end;

      { S11: 调用侧 schema 校验——非法 → ToolFailure 不入 Invoke（对照 opencode Tool.make decode） }
      if FoundSpec then
      begin
        CheckErr := ValidateToolInput(Spec, InputVal);
        if CheckErr <> '' then
        begin
          SubParts[I] := MakeToolResultPart(
            MakeToolResultError(SubCalls[I].Id, esExecuting, CheckErr));
          Continue;
        end;
      end;
      { per-tool 上下文注入（超时 + 沙箱）后取当前快照执行 }
      ToolCtxSnap := AH.AcquireToolCtx;

      ToolRes := Default(TToolResult);
      if Invoke(ToolCtxSnap, InputVal, ToolRes) then
      begin
        ToolRes.Id := SubCalls[I].Id;
        if not ToolRes.Ok then
          ToolRes := MakeToolResultError(SubCalls[I].Id, esExecuting, ToolRes.Error);
      end
      else
      begin
        if ToolRes.Error <> '' then
          ToolRes := MakeToolResultError(SubCalls[I].Id, esExecuting, ToolRes.Error)
        else
          ToolRes := MakeToolResultError(SubCalls[I].Id, esExecuting, 'tool returned false');
      end;
      TruncateToolResult(ToolRes);
      SubParts[I] := MakeToolResultPart(ToolRes);
    end;

    { 子代理 tool 消息回填到子上下文 }
    MsgIdx := Length(SubMsgs);
    SetLength(SubMsgs, MsgIdx + 1);
    SubMsgs[MsgIdx].Id := 'sa' + IntToStr(SubRound + 2);
    SubMsgs[MsgIdx].Role := mrTool;
    SubMsgs[MsgIdx].Parts := SubParts;

    { 与主 turn 一致的预算扣减（子代理消耗计入全局） }
    AH.BudgetDeduct(0, Length(SubCalls));
    if AH.BudgetExhausted then
      Break;

    Inc(SubRound);
    { K72：流中断预算内重启 }
    case SubagentResilient(AH, SubMsgs, SubTools, SubAsst, SubDeltas,
      SubThinkMsList, SubErr) of
      soOk: ; { 本轮推理成功 → 下方工具调用收集 }
      soAbort:
        begin
          AOut := SubErr;
          if AOut = '' then
            AOut := 'run_agent: cancelled';
          Exit(False);
        end;
      soFoldError:
        begin
          AOut := 'run_agent: ' + SubErr;
          Exit(True);
        end;
    end;
    SubCalls := CollectToolUses(SubAsst);
  end;

  { 结果 = 子代理最终 assistant 文本（无文本则给占位） }
  AOut := '';
  for Idx := 0 to High(SubAsst.Parts) do
    if SubAsst.Parts[Idx].Kind = pkText then
      AOut := AOut + SubAsst.Parts[Idx].Text;
  if AOut = '' then
    AOut := '(subagent completed)';
  AOk := True;
  Result := True;
end;

end.
