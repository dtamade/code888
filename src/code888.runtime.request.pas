unit code888.runtime.request;
{**
 * runtime request 簇（重试执行：Drain + 有界重试 + 整轮重发单源）。
 * 宿主能力经 IRequestHost 端口注入（消费方定义，runtime 实现适配；
 * 可变成员调用期解引，构造期不快照——与 subagent/turn 端口同形）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.exception,
  nextpas.core.time,
  nextpas.core.thread.intf,
  nextpas.core.agent.resilience,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.runtime.retry,
  code888.runtime.state,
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
    function RequestCompletion(const AMessages: array of TMessage;
      const ATools: array of TToolSpec;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMsList: TInt64Array): Boolean;
    function RequestAndFoldResilient(const AMessages: array of TMessage;
      const ATools: array of TToolSpec;
      out AAsst: TMessage;
      out ADeltas: specialize TArray<TStreamDelta>;
      out AThinkMsList: TInt64Array): Boolean;
  end;

implementation

constructor TRequestRunner.Create(AHost: IRequestHost);
begin
  inherited Create;
  FHost := AHost;
end;

procedure TRequestRunner.DrainCompletionObserved(const Comp: ILLMCompletion;
  out ADeltas: specialize TArray<TStreamDelta>; out AThinkMsList: TInt64Array;
  AAbortOnCancel: Boolean = False);
var
  D: TStreamDelta;
  N, Cap: Integer;
  ThinkClock: TStopwatch;
  InWindow: Boolean;

  procedure CloseWindow;
  begin
    ThinkClock.Stop;
    SetLength(AThinkMsList, Length(AThinkMsList) + 1);
    AThinkMsList[High(AThinkMsList)] := ThinkClock.ElapsedMilliseconds;
    InWindow := False;
  end;

begin
  ADeltas := nil;
  AThinkMsList := nil;
  if Comp = nil then
    Exit;
  ThinkClock := TStopwatch.Create;
  InWindow := False;
  N := 0;
  Cap := 0;
  while Comp.NextDelta(D) do
  begin
    { 排空打断：取消令牌已置位即抛（部分 ADeltas 丢弃不 fold，
      调用方走取消停止；M8 S14 C1 令牌直查式，不读带副作用的状态机） }
    if AAbortOnCancel and (FHost.StateMgr.TurnCancel <> nil) and
      (FHost.StateMgr.TurnCancel.Token <> nil) and
      FHost.StateMgr.TurnCancel.Token.IsCancelled then
      raise ECancelAbort.Create('DrainCompletionObserved: turn cancelled');
    { K73：多段思考窗口墙钟——每段独立计时段（thinking delta 开窗，
      首个其它种类 delta 关窗取值；K68 单窗口的推广，旧首段语义不变） }
    if D.Kind = sdkThinkingDelta then
    begin
      if not InWindow then
      begin
        ThinkClock.Reset;
        ThinkClock.Start;
        InWindow := True;
      end;
    end
    else if InWindow then
      CloseWindow;
    FHost.ObserveDelta(D);
    { 几何扩容：均摊 O(1) 追加，复用既有数组（无逐 delta 重分配） }
    if N = Cap then
    begin
      if Cap < 16 then
        Cap := 16
      else
        Cap := Cap * 2;
      SetLength(ADeltas, Cap);
    end;
    ADeltas[N] := D;
    Inc(N);
  end;
  SetLength(ADeltas, N);
  { 流尾仍在思考 → 关窗取值 }
  if InWindow then
    CloseWindow;
end;

{ K71：Request → Fold 弹性封装。头后传输中断时通知呈现层后整轮重发：
  半截内容绝不静默定稿，也绝不重复上屏。预算/退避/事件与 M8 S14
  异常重试同源；取消感知退避可即时打断。确定性错误不进重试。 }
function TRequestRunner.RequestAndFoldResilient(const AMessages: array of TMessage;
  const ATools: array of TToolSpec;
  out AAsst: TMessage;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array): Boolean;
var
  Attempt: Integer;
  Err: string;
  DelayMs: Int64;
begin
  Result := False;
  Attempt := 0;
  while True do
  begin
    if not RequestCompletion(AMessages, ATools, ADeltas, AThinkMsList) then
      Exit;   { False = 取消停止（RequestCompletion 内已落 cancelled） }
    { K83：流恢复——重试提示消失（下一帧 delta 前清，避免与流式相位打架） }
    if FHost.RetryMgr.Note <> '' then
      FHost.RetryMgr.ClearNote;
    if FHost.StateMgr.CancelPending then
      Exit;
    if FoldStreamDeltas(ADeltas, FHost.Session.NextId('msg'), AAsst, Err, AThinkMsList) then
      Exit(True);
    { 主子共用执行器门控（retry 单源；子代理经 RetryShouldRetryFold 同函数） }
    if not FHost.RetryMgr.ShouldRetryFold(
      StreamDeltasTransportBroken(ADeltas), Attempt) then
    begin
      FHost.SetFailed;
      raise ERuntimeError.Create('FoldStreamDeltas failed: ' + Err);
    end;
    Inc(Attempt);
    { 事件 + 延迟同源（Emit 返回延迟复用，决定性退避零重复计算） }
    DelayMs := FHost.RetryMgr.EmitStreamRetry(Err, Attempt);
    FHost.NotifyRestart;
    { M8 S14 同款：取消优先 + 取消感知退避等待（C10 异步重载，经执行器单源） }
    if FHost.RetryMgr.WaitForRetry(
      AsyncTurnCancel(FHost.StateMgr.TurnCancel), DelayMs) then
      Exit;
  end;
end;

function TRequestRunner.RequestCompletion(const AMessages: array of TMessage;
  const ATools: array of TToolSpec;
  out ADeltas: specialize TArray<TStreamDelta>;
  out AThinkMsList: TInt64Array): Boolean;
var
  Comp: ILLMCompletion;
  Attempt: Integer;
  E2: ELLMError;
  DelayMs: Int64;
  Cur: TMessageArray;
  Rebuilt: Boolean;
begin
  Attempt := 0;
  AThinkMsList := nil;
  Rebuilt := False;
  E2 := nil;
  DelayMs := 0;
  while True do
  begin
    { Wave 3 刀 9：预算化自动压缩（首轮/重推理统一入口；成功则重读会话；
      否决/失败继续未压缩，溢出路径仍兜底；不占溢出重试预算） }
    if (not Rebuilt) and FHost.CompactionAutoDue(AMessages) then
      if FHost.CompactionSucceedAuto then
        Rebuilt := True;
    try
      { 零拷贝：open array 直传 provider（无逐元复制）；仅压缩重建分配 }
      if Rebuilt then
      begin
        Cur := FHost.Session.SnapshotOf('').Messages;
        Comp := FHost.ChatComplete(Cur, ATools);
      end
      else
        Comp := FHost.ChatComplete(AMessages, ATools);
      try
        DrainCompletionObserved(Comp, ADeltas, AThinkMsList, True);
      except
        on E: ECancelAbort do
          Exit(False);   { 取消停止：令牌仍置位，调用方按 CancelPending 落 asCancelled }
      end;
      Exit(True);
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
            { B63：摘要排空中取消——取消停止不断言失败（外层按 CancelPending 落 asCancelled） }
            if FHost.StateMgr.CancelPending then
              Exit(False);
            FHost.SetFailed;
            FHost.StateMgr.AppendFail(E.Message);
            raise;
          end;
          Rebuilt := True;
          Continue;
        end;
        if not FHost.RetryMgr.ShouldRetry(E, Attempt) then
        begin
          FHost.SetFailed;
          FHost.StateMgr.AppendFail(E.Message);
          raise;
        end;
        E2 := E;
        { 事件 + 延迟同源（Emit 返回延迟供等待复用，零重复计算） }
        DelayMs := FHost.RetryMgr.EmitRetry(E, Attempt + 1);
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
    Inc(Attempt);
    { M8 S14: 取消优先——已取消则不再调用 provider (C1: ICancellationSource 锚 Token.IsCancelled) }
    if (FHost.StateMgr.TurnCancel <> nil) and (FHost.StateMgr.TurnCancel.Token <> nil) and FHost.StateMgr.TurnCancel.Token.IsCancelled then
      Exit(False);
    { 等待退避；等待中被取消 → 返回 False 停止（C10 异步重载，经执行器单源；
      DelayMs 由 Emit 同源复用；E2 仅作异常分支标记，不解引） }
    if E2 = nil then
      DelayMs := 0;
    if FHost.RetryMgr.WaitForRetry(
      AsyncTurnCancel(FHost.StateMgr.TurnCancel), DelayMs) then
      Exit(False);
  end;
end;

end.
