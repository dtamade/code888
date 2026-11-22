unit code888.runtime.request;
{**
 * runtime request 簇（重试执行：Drain + 有界重试 + 整轮重发单源）。
 * 宿主能力经 IRequestHost 端口注入（消费方定义，runtime 实现适配；
 * 可变成员调用期解引，构造期不快照——与 subagent/turn 端口同形）。
 *
 * K74 异步 turn：**一次「请求→折叠」是状态机，不是栈帧**。同步与异步两条
 * 驱动路共用**同一份**累积（TDeltaAccum）、**同一份**重试/压缩/折叠判定
 * （TRequestMachine），因此两条路的语义按构造相同——不存在「异步实现另写
 * 一遍判定」的漂移面。唯一挂起点在 rqStream：completion 自带推送面时注册后
 * **立即返回**，把「等模型输出」那段从 turn 执行线程上摘掉；不带推送面时
 * 退回同步排空（本刀不假装能异步）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.time,
  nextpas.core.thread.intf,
  nextpas.core.sync.intf,
  nextpas.core.sync,
  nextpas.core.agent.resilience,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.runtime.retry,
  code888.runtime.state,
  code888.runtime.activity,
  code888.runtime.subagent;

type
  { 排空中取消打断：drain 内抛、Request 唯一捕获收敛为取消停止。
    挂 EAbort 门下（而非 ECore/ENextPasError），沿途零误捕。 }
  ECancelAbort = class(EAbort);

  ERuntimeError = class(ECore);

  { 请求执行宿主端口（消费方定义，runtime 实现；可变成员一律调用期解引） }
  IRequestHost = interface
    ['{E5B9A2C4-7D1E-4F3A-9C22-88888888B201}']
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
    { Wave 3 刀 9：预算化自动压缩（首轮/重推理统一入口） }
    function CompactionAutoDue(const AMsgs: array of TMessage): Boolean;
    function CompactionSucceedAuto: Boolean;
    procedure SetFailed;
  end;

  { 请求状态机的相。rqStream 是**唯一**可能挂起的相。 }
  TReqPhase = (
    rqOuter,      { 外层轮首：重置本轮 provider 重试态 }
    rqBuild,      { 压缩检查 + ChatComplete（唯一可能抛 ELLMError 的相） }
    rqStream,     { 推送注册（挂起）或同步排空 }
    rqFold,       { 流尾：ClearNote / 取消门 / 折叠 / 折叠重试判定 }
    rqOuterWait,  { 折叠重试退避（取消感知；同步，罕见） }
    rqInnerWait,  { provider 错误退避（取消感知；同步，罕见） }
    rqEnd         { 终态：FResult 即返回值 }
  );
  TReqOutcome = (roDone, roSuspend);

  { 相内回话：sfContinue=让 StepBody 再转一圈；sfHalt=已终态；sfSuspend=挂起 }
  TStepFlow = (sfContinue, sfHalt, sfSuspend);

  { 恢复完成钩子：请求机器**经挂起恢复后**到达 rqEnd 时回调一次（同步驱动
    不到这里——那条路由调用方内联续跑）。上层 turn 机器用它把「折叠已就绪」
    这件事投递回 turn 池，让续跑段与工具执行各归各的池。 }
  TProcDone = procedure(ACtx: Pointer);

  TRequestMachine = class;

  { 增量累积器：推/拉两条路**共用**的唯一累积实现。
    推：泵线程经 ILLMDeltaSink.OnDelta 进来；拉：同步排空循环直调同一条
    Accumulate。故「上屏 + 几何扩容 + 思考窗口」只有一份代码、漂移不了。
    线程纪律：推模式下 OnDelta 只在**泵线程**写本对象，机器线程在挂起期间
    绝不触碰；OnStreamEnd 之后由续跑投递建立 happens-before，机器才读
    （Ended / Seal）。与 K70 门测的交接纪律同形。 }
  TDeltaAccum = class(TInterfacedObject, ILLMDeltaSink)
  private
    FHost: IRequestHost;
    FDeltas: specialize TArray<TStreamDelta>;
    FThinkMs: TInt64Array;
    FN, FCap: Integer;
    FClock: TStopwatch;
    FInWindow: Boolean;
    FEnded: Boolean;
    FAborted: Boolean;   { 流途中取消打断（推模式不回抛，只置位） }
    FAbortOnCancel: Boolean;
    FResumePump: ILLMPumpSubmit;
    FResumeCtx: Pointer;
    procedure Accumulate(const ADelta: TStreamDelta);
    procedure CloseWindow;
    function Cancelled: Boolean;
  public
    constructor Create(AHost: IRequestHost; AAbortOnCancel: Boolean);
    { 唤醒登记：流结束后把拥有者投回续跑（与推送同一泵面，故复用
      ILLMPumpSubmit——缝只需说「往哪投」，不需知道是哪个池）。 }
    procedure ArmResume(APump: ILLMPumpSubmit; ACtx: Pointer);
    function OnDelta(const ADelta: TStreamDelta): Boolean;
    function OnStreamEnd(const AErr: string): Boolean;
    { 同步排空（无推送面时的那条路）。True=流被取消打断。 }
    function PullStream(const AComp: ILLMCompletion): Boolean;
    { 收口：按实际条数截断 + 流尾思考窗口关窗取值。幂等。 }
    procedure Seal;
    procedure Reset;
    property Deltas: specialize TArray<TStreamDelta> read FDeltas;
    property ThinkMs: TInt64Array read FThinkMs;
    property Ended: Boolean read FEnded;
    property Aborted: Boolean read FAborted;
  end;

  { 请求执行件：流排空收集 + 有界重试 + 头后传输中断整轮重发。
    不持会话/provider 引用；全经端口调用期解引。 }
  TRequestRunner = class
  private
    FHost: IRequestHost;
  public
    constructor Create(AHost: IRequestHost);
    procedure DrainCompletionObserved(const Comp: ILLMCompletion;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMsList: TInt64Array; AAbortOnCancel: Boolean = False);
    function RequestAndFoldResilient(const AMessages: array of TMessage;
      const ATools: array of TToolSpec;
      out AAsst: TMessage;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMsList: TInt64Array): Boolean;
    { 机器工厂：上层编排（turn 状态机）据此拿到**同一份**请求判定的那台机器，
      并可传泵面令其在流上挂起。宿主由本执行件持有，故调用方不必知道
      IRequestHost 是谁——这是把 request 簇的宿主藏在执行件后面的又一层单源。 }
    function NewMachine(const AMessages: array of TMessage;
      const ATools: array of TToolSpec): TRequestMachine;
  end;

  { 「请求→折叠」可挂起状态机。同步路（RequestAndFoldResilient）与异步路
    （turn 状态机）都是它的驱动，判定只有这一份。 }
  TRequestMachine = class
  private
    FHost: IRequestHost;
    FMsgs: TMessageArray;
    FTools: TToolSpecArray;
    FPhase: TReqPhase;
    FAttemptIn: Integer;    { provider 错误重试计数 }
    FAttemptOut: Integer;   { 折叠/传输中断重试计数 }
    FErr: string;
    FDelayMs: Int64;
    FRebuilt: Boolean;
    FHaveE2: Boolean;       { 与旧 E2 同生命周期：一旦置位不再清（决定退避是否置 0） }
    FComp: ILLMCompletion;
    { 累积器**成对**持有：FAccRef 是机器自持的那一份引用，FAcc 只是它的裸
      视图（各相调的是具体方法，接口面上没有）。
      两点都不能省：
      ① 引用必须自持。泵任务收工时 `A^.Sink := nil` 放掉的是泵自己那一份，
         机器这边若不计数，累积器当场析构；紧跟着回投的续跑（Seal 截断 +
         DoFold 读）就在已析构对象上跑。症状极有迷惑性：写的时候 kind=5
         读的时候却是 0、长度被清成 0、而 FN/FCap 还是旧值（只有动态数组
         字段会被析构清零，整数字段不会），折叠遂报「missing message_end」，
         实测 24/24 必现。
      ② 视图**不能**写成 `TDeltaAccum(接口变量)`。TDeltaAccum 经
         TInterfacedObject 先实现 IInterface，接口引用带 VMT 槽偏移，
         硬转类不会回退偏移，拿到的是错位指针——表现为 ObserveDelta 立刻
         访问违规（实测 test_compact 的压缩摘要腿必崩）。}
    FAcc: TDeltaAccum;
    FAccRef: ILLMDeltaSink;
    FResult: Boolean;
    FAsst: TMessage;
    FPump: ILLMPumpSubmit;  { 记住泵面：折叠重试后的第二轮仍走推送 }
    FDoneProc: TProcDone;
    FDoneCtx: Pointer;
    FDoneFired: Boolean;
    { K74 生命周期：请求机器**不能**由 turn 机器裸持有——流在泵线程上还没
      结束时，turn 机器可能已经收尾并析构（取消/teardown），机器随之没了，
      泵随后 OnStreamEnd 仍会回投续跑 → 释放后访问（实测 DoStream 的
      EAccessViolation，栈 RequestMachineResumeTramp→OnWake→StepBody→
      DoStream）。故改为引用计数：创建留一票给创建者；每次注册推送再留一票
      给续跑，续跑结束归还。turn 机器那一票在取到结果（或析构兜底）时归还。}
    FRefs: Integer;
    FRefMut: INativeMutex;
    { Drive/OnWake 互斥：首段驱动与续跑驱动理论上不重叠（首段先返回），但泵
      可能在 StartPush 返回后立刻回投，两者撞上就是并发跑同一台状态机。段很
      短（折叠 + 记账），一把互斥足够，且不自死锁——首段 Driver 必然先返回
      并放锁，续跑 Driver 才排得上队。}
    FDriveMut: INativeMutex;
    procedure StepBody;
    procedure Finish(AResult: Boolean);
    { R-B82：取消时折半截公开前缀进 FAsst（Cancelled=True）；无公开前缀
      不补造。FResult 仍为 False——同步调用方（compact/subagent）契约不变，
      turn 机器在取消分支自行决定是否落消息。 }
    procedure TryFoldPartialOnCancel;
    { MC3：新 attempt 通知（可选 IActivityHost）。 }
    procedure DeclareActivityAttempt;
    { 每相一个方法，各自只管「本相做什么 + 下一步去哪」。
      **不用 Exit 表达「继续下一轮」**：Pascal 的 Exit 退出的是整个方法，
      而 overflow 重建那条腿恰恰要在 try/except **内**跳回本相重试——用
      Exit 会连 StepBody 一起退掉，表现为「同步驱动返回 roSuspend、重试
      静默丢失」（实测 test_compact 溢出重试少一次调用）。故相内一律用
      AFlow 回话，由 StepBody 的循环统一推进。 }
    procedure DoOuter(var AFlow: TStepFlow);
    procedure DoBuild(var AFlow: TStepFlow);
    procedure DoStream(var AFlow: TStepFlow);
    procedure DoFold(var AFlow: TStepFlow);
    procedure DoOuterWait(var AFlow: TStepFlow);
    procedure DoInnerWait(var AFlow: TStepFlow);
  public
    constructor Create(AHost: IRequestHost;
      const AMsgs: array of TMessage; const ATools: array of TToolSpec);
    destructor Destroy; override;
    { 驱动到「完成」或「挂起」。挂起时流已交给泵，调用方可安全归还执行
      线程；流结束后由 OnStreamEnd 唤醒，届时 OnWake 续跑到终态。 }
    function Drive(APump: ILLMPumpSubmit): TReqOutcome;
    { 唤醒入口（经泵面投递）。幂等：已终态直接返回（防 OnStreamEnd 与取消
      竞态导致双收尾）。 }
    procedure OnWake;
    procedure SetDoneHook(AProc: TProcDone; ACtx: Pointer);
    function TakeResult(out AAsst: TMessage;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMsList: TInt64Array): Boolean;
    procedure Retain;
    procedure ReleaseOne;
    property Phase: TReqPhase read FPhase;
  end;

implementation

{ 续跑跳板：泵面投递的目标。APump 与推送同面，故 OnWake 无需再收参数。 }
procedure RequestMachineResumeTramp(AData: Pointer);
var
  M: TRequestMachine;
begin
  M := TRequestMachine(AData);
  try
    M.OnWake;
  finally
    M.ReleaseOne;   { 归还「续跑票」（注册推送时留的那一票） }
  end;
end;

{ ═══ TDeltaAccum ═══════════════════════════════════════════════════════ }

constructor TDeltaAccum.Create(AHost: IRequestHost; AAbortOnCancel: Boolean);
begin
  inherited Create;
  FHost := AHost;
  FAbortOnCancel := AAbortOnCancel;
  FClock := TStopwatch.Create;
  Reset;
end;

procedure TDeltaAccum.Reset;
begin
  SetLength(FDeltas, 0);
  SetLength(FThinkMs, 0);
  FN := 0;
  FCap := 0;
  FInWindow := False;
  FEnded := False;
  FAborted := False;
end;

procedure TDeltaAccum.ArmResume(APump: ILLMPumpSubmit; ACtx: Pointer);
begin
  FResumePump := APump;
  FResumeCtx := ACtx;
end;

function TDeltaAccum.Cancelled: Boolean;
begin
  { M8 S14 C1 令牌直查式：不读带副作用的状态机，沿用旧 Drain 的判据 }
  Result := (FHost.StateMgr.TurnCancel <> nil) and
    (FHost.StateMgr.TurnCancel.Token <> nil) and
    FHost.StateMgr.TurnCancel.Token.IsCancelled;
end;

procedure TDeltaAccum.CloseWindow;
begin
  FClock.Stop;
  SetLength(FThinkMs, Length(FThinkMs) + 1);
  FThinkMs[High(FThinkMs)] := FClock.ElapsedMilliseconds;
  FInWindow := False;
end;

procedure TDeltaAccum.Accumulate(const ADelta: TStreamDelta);
begin
  { K73：多段思考窗口墙钟——每段独立计时段（thinking delta 开窗，
    首个其它种类 delta 关窗取值；K68 单窗口的推广，旧首段语义不变） }
  if ADelta.Kind = sdkThinkingDelta then
  begin
    if not FInWindow then
    begin
      FClock.Reset;
      FClock.Start;
      FInWindow := True;
    end;
  end
  else if FInWindow then
    CloseWindow;
  FHost.ObserveDelta(ADelta);
  { 几何扩容：均摊 O(1) 追加，复用既有数组（无逐 delta 重分配） }
  if FN = FCap then
  begin
    if FCap < 16 then
      FCap := 16
    else
      FCap := FCap * 2;
    SetLength(FDeltas, FCap);
  end;
  FDeltas[FN] := ADelta;
  Inc(FN);
end;

procedure TDeltaAccum.Seal;
begin
  SetLength(FDeltas, FN);
  { 流尾仍在思考 → 关窗取值（CloseWindow 清 InWindow，故 Seal 幂等） }
  if FInWindow then
    CloseWindow;
end;

function TDeltaAccum.PullStream(const AComp: ILLMCompletion): Boolean;
var
  D: TStreamDelta;
begin
  Result := False;
  if AComp = nil then
  begin
    FEnded := True;
    Exit;
  end;
  while AComp.NextDelta(D) do
  begin
    { 排空打断：取消令牌已置位即停（部分 delta 丢弃不 fold，调用方走取消
      停止）。旧路在此 raise ECancelAbort 由 RequestCompletion 捕获；这里改为
      置位返回，让推/拉两路用**同一个**中断表示。 }
    if FAbortOnCancel and Cancelled then
    begin
      FAborted := True;
      Break;
    end;
    Accumulate(D);
  end;
  FEnded := True;
end;

function TDeltaAccum.OnDelta(const ADelta: TStreamDelta): Boolean;
begin
  { False = turn 已停，源必须停止推送（K70 冻结语义） }
  if FAborted or FEnded then
    Exit(False);
  if FAbortOnCancel and Cancelled then
  begin
    FAborted := True;
    Exit(False);
  end;
  Accumulate(ADelta);
  Result := True;
end;

function TDeltaAccum.OnStreamEnd(const AErr: string): Boolean;
begin
  { 恰一次（K70 活性契约）。终态错误**不**走异常：流内错误以 delta 承载
    （TLSSECompletion 合成 transport_error delta），由 FoldStreamDeltas /
    StreamDeltasTransportBroken 读 delta 数组判定——与旧拉路同源，不新增
    一条错误通路。 }
  FEnded := True;
  Result := not FAborted;
  if FResumePump <> nil then
    FResumePump.Submit(@RequestMachineResumeTramp, FResumeCtx);
end;

{ ═══ TRequestMachine ════════════════════════════════════════════════════ }

constructor TRequestMachine.Create(AHost: IRequestHost;
  const AMsgs: array of TMessage; const ATools: array of TToolSpec);
var
  I: Integer;
begin
  inherited Create;
  FHost := AHost;
  { 输入与工具规格堆上：open array 实参在调用帧上，挂起后不可再读 }
  SetLength(FMsgs, Length(AMsgs));
  for I := 0 to High(AMsgs) do
    FMsgs[I] := AMsgs[I];
  SetLength(FTools, Length(ATools));
  for I := 0 to High(ATools) do
    FTools[I] := ATools[I];
  FPhase := rqOuter;
  FAttemptIn := 0;
  FAttemptOut := 0;
  FHaveE2 := False;
  FRebuilt := False;
  FResult := False;
  FRefs := 1;                  { 创建者一票 }
  FRefMut := Mutex;
  FDriveMut := Mutex;
  FAcc := TDeltaAccum.Create(AHost, True);
  FAccRef := FAcc;        { 类 → 接口：这一句由 FPC 做正确的槽偏移换算 }
end;

destructor TRequestMachine.Destroy;
begin
  { 引用归零才会到这里。泵面（ILLMDeltaSink）那份是**额外**的引用，机器自持
    的那一份在这里放；泵在途时本机不会因最后一票消失而没了——反过来说，
    本机消失时泵也早已收工。}
  FAcc := nil;
  FAccRef := nil;
  FComp := nil;
  inherited Destroy;
end;

procedure TRequestMachine.Retain;
begin
  FRefMut.Acquire;
  try
    Inc(FRefs);
  finally
    FRefMut.Release;
  end;
end;

procedure TRequestMachine.ReleaseOne;
var
  Last: Boolean;
begin
  FRefMut.Acquire;
  try
    Dec(FRefs);
    Last := FRefs <= 0;
  finally
    FRefMut.Release;
  end;
  if Last then
    Free;
end;

procedure TRequestMachine.Finish(AResult: Boolean);
begin
  FAcc.Seal;
  FResult := AResult;
  FPhase := rqEnd;
end;

{ R-B82：取消半截折叠（安全前缀；工具不入、空白拒绝）。失败/无前缀时
  保持 FAsst 为空，调用方按原取消路径处理。 }
procedure TRequestMachine.TryFoldPartialOnCancel;
var
  M: TMessage;
  Err: string;
begin
  if FHost.Session = nil then
    Exit;
  if FoldStreamDeltasPartial(FAcc.Deltas, FHost.Session.NextId('msg'), M, Err)
  then
    FAsst := M;
end;

procedure TRequestMachine.StepBody;
var
  Flow: TStepFlow;
begin
  repeat
    Flow := sfContinue;
    case FPhase of
      rqOuter:      DoOuter(Flow);
      rqBuild:      DoBuild(Flow);
      rqStream:     DoStream(Flow);
      rqFold:       DoFold(Flow);
      rqOuterWait:  DoOuterWait(Flow);
      rqInnerWait:  DoInnerWait(Flow);
    else
      Flow := sfHalt;   { rqEnd }
    end;
  until Flow <> sfContinue;
end;

procedure TRequestMachine.DoOuter(var AFlow: TStepFlow);
begin
  { 外层轮首：provider 重试态归零。FHaveE2 **不**归零（旧 E2 生命周期同此：
    一旦发生过错误，后续轮次的退避不再被置 0）。 }
  FAttemptIn := 0;
  FRebuilt := False;
  FAcc.Reset;
  FPhase := rqBuild;
  AFlow := sfContinue;
end;

procedure TRequestMachine.DeclareActivityAttempt;
var
  H: IActivityHost;
begin
  if (FHost <> nil) and (FHost.QueryInterface(IActivityHost, H) = 0) then
    H.ActivityAttempt(FAttemptOut + 1);
end;

procedure TRequestMachine.DoBuild(var AFlow: TStepFlow);
begin
  AFlow := sfContinue;
  { MC3：活动视图的新 attempt（可选能力面 QI；缺席零影响）。 }
  DeclareActivityAttempt;
  { 一次尝试 ↔ 一个 completion ↔ 一份干净的累积。内层重试（provider 在
    rqStream 之前报错 → rqInnerWait → 回本相）也走这里；若只在外层轮首
    (DoOuter) 清一次，上一轮的 FEnded 会留在 True，下一轮 rqStream 直接
    走「恢复」分支，折叠的是**上一轮的陈旧增量**。}
  FAcc.Reset;
  { Wave 3 刀 9：预算化自动压缩（首轮/重推理统一入口；成功则重读会话；
    否决/失败继续未压缩，溢出路径仍兜底；不占溢出重试预算） }
  if (not FRebuilt) and FHost.CompactionAutoDue(FMsgs) then
    if FHost.CompactionSucceedAuto then
      FRebuilt := True;
  try
    { 零拷贝：open array 直传 provider（无逐元复制）；仅压缩重建分配 }
    if FRebuilt then
      FComp := FHost.ChatComplete(FHost.Session.SnapshotOf('').Messages, FTools)
    else
      FComp := FHost.ChatComplete(FMsgs, FTools);
    FPhase := rqStream;
  except
    on E: EBudgetExhausted do
      raise;
    on E: ELLMError do
    begin
      { M8 S15: 上下文溢出 → 摘要压缩后重建消息重试（预算内） }
      if (E.Code = lecContextOverflow) and (FHost.CompactionBudget > 0) then
      begin
        FHost.DecCompactionBudget;
        if not FHost.CompactionSucceed then
        begin
          { B63：摘要排空中取消——取消停止不断言失败（外层按 CancelPending
            落 asCancelled） }
          if FHost.StateMgr.CancelPending then
          begin
            Finish(False);
            TryFoldPartialOnCancel;
            AFlow := sfHalt;
            Exit;
          end;
          FHost.SetFailed;
          FHost.StateMgr.AppendFail(E.Message);
          raise;
        end;
        FRebuilt := True;
        AFlow := sfContinue;   { 回本相重建重试（不重置本轮重试态） }
        Exit;
      end;
      if not FHost.RetryMgr.ShouldRetry(E, FAttemptIn) then
      begin
        FHost.SetFailed;
        FHost.StateMgr.AppendFail(E.Message);
        raise;
      end;
      FHaveE2 := True;
      { 事件 + 延迟同源（Emit 返回延迟供等待复用，零重复计算） }
      FDelayMs := FHost.RetryMgr.EmitRetry(E, FAttemptIn + 1);
      FPhase := rqInnerWait;
      AFlow := sfContinue;
    end;
    on E: ECore do
    begin
      FHost.SetFailed;
      FHost.StateMgr.AppendFail(E.Message);
      raise;
    end;
    on E: ENextPasError do
    begin
      FHost.SetFailed;
      FHost.StateMgr.AppendFail(E.Message);
      raise;
    end;
  end;
end;

procedure TRequestMachine.DoStream(var AFlow: TStepFlow);
var
  Native: ILLMCompletionPush;
  Started: Boolean;
begin
  AFlow := sfContinue;
  if FAcc.Ended then
  begin
    { 恢复路径：流已在挂起期间结束（OnStreamEnd 必到恰一次）。
      取消先于折叠判定——K74 新增不变量。 }
    FAcc.Seal;
    if FAcc.Aborted or FHost.StateMgr.CancelPending then
    begin
      Finish(False);
      TryFoldPartialOnCancel;
      AFlow := sfHalt;
      Exit;
    end;
    FPhase := rqFold;
    Exit;
  end;
  Started := False;
  Native := nil;
  if (FPump <> nil) and (FComp <> nil) then
    if FComp.QueryInterface(ILLMCompletionPush, Native) = 0 then
    begin
      { 先留续跑票再布唤醒再启动：极快的流可能在 StartPush 返回前就结束，
        那一票保证续跑回来时本机一定还活着；票由 RequestMachineResumeTramp
        归还。起不来（已推过/无泵面）就当场归还，票不外借。}
      Retain;
      FAcc.ArmResume(FPump, Self);
      Started := Native.StartPush(FAcc, FPump);
      if not Started then
        ReleaseOne;
      Native := nil;
    end;
  if Started then
  begin
    AFlow := sfSuspend;   { 流归泵线程，调用方立刻归还执行线程 }
    Exit;
  end;
  { 无推送面：本刀不假装能异步，老实同步排空（累积仍是同一份） }
  FAcc.ArmResume(nil, nil);
  if FAcc.PullStream(FComp) then
  begin
    Finish(False);
    AFlow := sfHalt;
    Exit;
  end;
  FAcc.Seal;
  FPhase := rqFold;
end;

procedure TRequestMachine.DoFold(var AFlow: TStepFlow);
begin
  AFlow := sfContinue;
  { K83：流恢复——重试提示消失（下一帧 delta 前清，避免与流式相位打架） }
  if FHost.RetryMgr.Note <> '' then
    FHost.RetryMgr.ClearNote;
  if FHost.StateMgr.CancelPending then
  begin
    Finish(False);
    TryFoldPartialOnCancel;
    AFlow := sfHalt;
    Exit;
  end;
  if FoldStreamDeltas(FAcc.Deltas, FHost.Session.NextId('msg'), FAsst, FErr,
    FAcc.ThinkMs) then
  begin
    Finish(True);
    AFlow := sfHalt;
    Exit;
  end;
  { 半截内容绝不静默定稿，也绝不重复上屏：判传输中断后整轮重发 }
  if not FHost.RetryMgr.ShouldRetryFold(
    StreamDeltasTransportBroken(FAcc.Deltas), FAttemptOut) then
  begin
    FHost.SetFailed;
    raise ERuntimeError.Create('FoldStreamDeltas failed: ' + FErr);
  end;
  Inc(FAttemptOut);
  { 事件 + 延迟同源（Emit 返回延迟复用，决定性退避零重复计算） }
  FDelayMs := FHost.RetryMgr.EmitStreamRetry(FErr, FAttemptOut);
  FHost.NotifyRestart;
  FPhase := rqOuterWait;
end;

procedure TRequestMachine.DoOuterWait(var AFlow: TStepFlow);
begin
  AFlow := sfContinue;
  { M8 S14 同款：取消优先 + 取消感知退避等待（C10 异步重载，经执行器单源） }
  if FHost.RetryMgr.WaitForRetry(
    AsyncTurnCancel(FHost.StateMgr.TurnCancel), FDelayMs) then
  begin
    Finish(False);
    TryFoldPartialOnCancel;
    AFlow := sfHalt;
    Exit;
  end;
  FPhase := rqOuter;
end;

procedure TRequestMachine.DoInnerWait(var AFlow: TStepFlow);
begin
  AFlow := sfContinue;
  Inc(FAttemptIn);
  { M8 S14: 取消优先——已取消则不再调用 provider
    (C1: ICancellationSource 锚 Token.IsCancelled) }
  if (FHost.StateMgr.TurnCancel <> nil) and
    (FHost.StateMgr.TurnCancel.Token <> nil) and
    FHost.StateMgr.TurnCancel.Token.IsCancelled then
  begin
    Finish(False);
    TryFoldPartialOnCancel;
    AFlow := sfHalt;
    Exit;
  end;
  if not FHaveE2 then
    FDelayMs := 0;
  if FHost.RetryMgr.WaitForRetry(
    AsyncTurnCancel(FHost.StateMgr.TurnCancel), FDelayMs) then
  begin
    Finish(False);
    TryFoldPartialOnCancel;
    AFlow := sfHalt;
    Exit;
  end;
  FPhase := rqBuild;
end;

function TRequestMachine.Drive(APump: ILLMPumpSubmit): TReqOutcome;
begin
  if APump <> nil then
    FPump := APump;   { 记住泵面：折叠重试的第二轮仍走推送 }
  Result := roDone;
  FDriveMut.Acquire;
  try
    if FPhase = rqEnd then
      Exit;
    StepBody;
    if FPhase = rqEnd then
      Result := roDone
    else
      Result := roSuspend;
  finally
    FDriveMut.Release;
  end;
end;

procedure TRequestMachine.OnWake;
var
  Hand: Boolean;
begin
  Hand := False;
  { 与首段驱动互斥：泵可能在首段 Drive 还没返回时就回投，不互斥就是两段
    并发跑同一台状态机。首段必然先返回并放锁，故不自死锁。}
  FDriveMut.Acquire;
  try
    { 幂等：已终态直接返回（防 OnStreamEnd 与取消竞态导致双收尾） }
    if FPhase <> rqEnd then
    begin
      StepBody;
      { 经挂起恢复而到达终态：交棒给上层（同步驱动不触此分支）。钩子
        只在锁外调——它把 turn 机器投回 turn 池，不回调本机。}
      Hand := (FPhase = rqEnd) and (not FDoneFired);
    end;
  finally
    FDriveMut.Release;
  end;
  if Hand then
  begin
    FDoneFired := True;
    if FDoneProc <> nil then
      FDoneProc(FDoneCtx);
  end;
end;

procedure TRequestMachine.SetDoneHook(AProc: TProcDone; ACtx: Pointer);
begin
  FDoneProc := AProc;
  FDoneCtx := ACtx;
end;

{ 托管记录的数组拷贝。TStreamDelta 里有 6 个 string（还有 ToolInput），
  **不能用 Move**：Move 是位拷贝，不增引用计数——副本与源共享同一批字符
  串缓冲区。源一旦析构，副本当场悬垂。累积器此前一直**泄漏**（归泵面的引用
  被泵放掉后没人再放），所以数组从不析构，副本也就「一直没出事」；改成
  请求机器自持引用后，机器释放时累积器真的析构，字符串随之释放，副本变野
  指针——崩点却落在十万八千里之外（实测崩在 core 的 git 配置解析上，只因为
  那儿碰巧是下一个要分配字符串的地方）。逐条赋值让编译器生成的引用计数生效。 }
procedure CopyDeltaArray(const AFrom: specialize TArray<TStreamDelta>;
  out ATo: specialize TArray<TStreamDelta>);
var
  I: Integer;
begin
  SetLength(ATo, Length(AFrom));
  for I := 0 to High(AFrom) do
    ATo[I] := AFrom[I];
end;

function TRequestMachine.TakeResult(out AAsst: TMessage;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array): Boolean;
begin
  AAsst := FAsst;
  CopyDeltaArray(FAcc.Deltas, ADeltas);
  AThinkMsList := FAcc.ThinkMs;
  Result := FResult;
end;

{ ═══ TRequestRunner ════════════════════════════════════════════════════ }

constructor TRequestRunner.Create(AHost: IRequestHost);
begin
  inherited Create;
  FHost := AHost;
end;

procedure TRequestRunner.DrainCompletionObserved(const Comp: ILLMCompletion;
  out ADeltas: specialize TArray<TStreamDelta>; out AThinkMsList: TInt64Array;
  AAbortOnCancel: Boolean = False);
var
  DAcc: TDeltaAccum;
  DAccRef: ILLMDeltaSink;   { 真正持有引用者：裸类指针置 nil 不等于放引用 }
  Aborted: Boolean;
begin
  { 旧同步排空面保留（ops/compact/cluster/subagent 与 test hook 走它）。
    内部委托 TDeltaAccum 的同一条累积；取消打断仍以 ECancelAbort 上抛，保持
    该面的既有契约（调用方按异常收敛），而状态机内部用置位表示。 }
  ADeltas := nil;
  AThinkMsList := nil;
  if Comp = nil then
    Exit;
  DAcc := TDeltaAccum.Create(FHost, AAbortOnCancel);
  DAccRef := DAcc;      { 类 → 接口：FPC 在这一句做槽偏移换算，别反过来硬转 }
  try
    Aborted := DAcc.PullStream(Comp);
    DAcc.Seal;
    if Aborted then
      raise ECancelAbort.Create('DrainCompletionObserved: turn cancelled');
    CopyDeltaArray(DAcc.Deltas, ADeltas);
    AThinkMsList := DAcc.ThinkMs;
  finally
    DAcc := nil;
    DAccRef := nil;     { 真正放引用的是这一句 }
  end;
end;

{ K71：Request → Fold 弹性封装。头后传输中断时通知呈现层后整轮重发：
  半截内容绝不静默定稿，也绝不重复上屏。预算/退避/事件与 M8 S14 异常重试
  同源；取消感知退避可即时打断。确定性错误不进重试。
  K74：改为 TRequestMachine 的**同步驱动**（APump=nil ⇒ rqStream 走同步排
  空、不挂起），判定与异步路同一份。 }
function TRequestRunner.RequestAndFoldResilient(const AMessages: array of TMessage;
  const ATools: array of TToolSpec;
  out AAsst: TMessage;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array): Boolean;
var
  M: TRequestMachine;
begin
  M := NewMachine(AMessages, ATools);
  try
    M.Drive(nil);
    Result := M.TakeResult(AAsst, ADeltas, AThinkMsList);
  finally
    M.ReleaseOne;   { 引用计数机器：归还创建者那一票 }
  end;
end;

function TRequestRunner.NewMachine(const AMessages: array of TMessage;
  const ATools: array of TToolSpec): TRequestMachine;
begin
  Result := TRequestMachine.Create(FHost, AMessages, ATools);
end;

end.
