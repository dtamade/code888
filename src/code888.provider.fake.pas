unit code888.provider.fake;
{**
 * FakeProvider（D22）：零网络。
 * 产出完备 StreamDelta：text_delta → message_end。
 * 禁止 uses FPC SysUtils。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.protocol,
  code888.provider;

type
  { 泵任务参数（K70 缝：把「读 + 解码 + 推」整段放到调用方指定的泵面上） }
  PFakePushArgs = ^TFakePushArgs;
  TFakePushArgs = record
    Comp: ILLMCompletion;
    Sink: ILLMDeltaSink;
  end;

  TFakeCompletion = class(TInterfacedObject, ILLMCompletion,
    ILLMCompletionPush)
  private
    FDeltas: array of TStreamDelta;
    FIndex: Integer;
    FCancelled: Boolean;
    { C6'：模拟延迟**落在流上**（首个 delta 前睡一次），不在 ChatComplete。
      取真实适配器的形状：ChatCompletion 只等到响应头就返回（SSE 传输面由
      feeder 线程跑 RoundTrip），**整个模型响应的等待都发生在 NextDelta 读
      管道**（TLSSECompletion.NextDelta 的 FReader.Read）。旧版把延迟放在
      ChatComplete 里，形状正好相反：那样量到的排队来自建流那一瞬，而真实
      出站的建流只占首字节之前的一小段。门测要卡的是「turn 等模型输出时是否
      占着 worker」，那就必须让等待落在读侧，否则量到的不是那件事。 }
    FDelayMs: Integer;
    FDelayPending: Boolean;
    { K74：闩住二次启动——两个泵抢同一份增量会双推上屏。 }
    FPushed: Boolean;
  public
    constructor Create(const AReplyText: string; ADelayMs: Integer = 0);
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
    { K70 推送面：注册后**立即返回**，把整段等待挪到泵面上。真实适配器由
      自带 feeder 驱动；fake 没有 feeder，故在调用方给的泵面上跑同构的
      读-推循环——形状与真实路径一致，门测因此量到的是真事。 }
    function StartPush(const ASink: ILLMDeltaSink;
      const APump: ILLMPumpSubmit): Boolean;
  end;

  TFakeProvider = class(TInterfacedObject, TLLMProvider, ILLMSelection)
  private
    FAPIKey: string;
    FBaseURL: string;
    FReplyText: string;
    { T-23：模型/强度选择面——fake 与真实 provider 同形，状态栏与
      EffectiveModelName 才有可读的真实模型（缺省 = 族缺省 fake-model）。 }
    FModel: string;
    FDefaultModel: string;
    FEffort: string;
    { C6：每请求模拟延迟（ms）——复现真实 LLM 的 IO 等待，用于 turn
      执行层并发门测（默认 0 = 零延迟，既有行为不变） }
    FDelayMs: Integer;
  public
    constructor Create(const AReplyText: string = 'fake-reply');
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    procedure SetDelayMs(const Ms: Integer);
    { ILLMSelection（T-23）：空模型回落装配基线，空强度清空。 }
    procedure SetModel(const AModel: string);
    function GetModel: string;
    procedure SetReasoningEffort(const AEffort: string);
    function GetReasoningEffort: string;
    property ReplyText: string read FReplyText write FReplyText;
    property BaseURL: string read FBaseURL;
  end;

procedure EnsureFakeRegistered(const ReplyText: string = 'fake-reply');

implementation

uses
  nextpas.core.base,
  nextpas.core.time,
  nextpas.core.time.base,
  nextpas.core.exception,
  nextpas.core.os.env,
  nextpas.core.text.conv;

procedure TFakeProvider.SetDelayMs(const Ms: Integer);
begin
  FDelayMs := Ms;
end;

constructor TFakeCompletion.Create(const AReplyText: string; ADelayMs: Integer);
var
  D: TStreamDelta;
begin
  inherited Create;
  FIndex := 0;
  FCancelled := False;
  FPushed := False;
  FDelayMs := ADelayMs;
  FDelayPending := ADelayMs > 0;
  SetLength(FDeltas, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := AReplyText;
  FDeltas[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.HasUsage := True;
  D.Usage.InputTokens := 1;
  D.Usage.OutputTokens := Length(AReplyText);
  if D.Usage.OutputTokens < 1 then
    D.Usage.OutputTokens := 1;
  D.Usage.TotalTokens := D.Usage.InputTokens + D.Usage.OutputTokens;
  D.Done := True;
  FDeltas[1] := D;
end;

function TFakeCompletion.NextDelta(out Delta: TStreamDelta): Boolean;
begin
  { C6'：等待落在**读侧**——首次取 delta 前睡满（模拟等模型首个 token）。
    睡在读侧才与真实适配器同形，也才让门测量到「turn 等模型输出时是否占着
    worker」；睡在 ChatComplete 里则量不到那件事。 }
  if FDelayPending then
  begin
    FDelayPending := False;
    TSleep.ForDuration(TDuration.FromMilliseconds(FDelayMs));
  end;
  if FCancelled or (FIndex > High(FDeltas)) then
  begin
    Delta := EmptyStreamDelta;
    Exit(False);
  end;
  Delta := FDeltas[FIndex];
  Inc(FIndex);
  Result := True;
end;

procedure TFakeCompletion.Cancel;
begin
  FCancelled := True;
end;

{ 泵面任务：读-推循环（形状与 adaptercommon 的 LLMPumpProc 同构——fake 没有
  自带 feeder，故在此驱动；真实适配器由 SSE 自带 feeder 驱动同一段）。 }
procedure TFakePumpProc(AData: Pointer);
var
  A: PFakePushArgs;
  D: TStreamDelta;
  Stop: Boolean;
  ErrMsg: string;
begin
  A := PFakePushArgs(AData);
  if A = nil then
    Exit;
  Stop := False;
  ErrMsg := '';
  try
    while A^.Comp.NextDelta(D) do
    begin
      if not A^.Sink.OnDelta(D) then
      begin
        Stop := True;
        Break;
      end;
    end;
  except
    on Ex: TObject do
      ErrMsg := CurrentExceptionMessage;
  end;
  { OnStreamEnd **必到恰一次**（K70 活性契约）：正常尾、取消、异常都算。}
  A^.Sink.OnStreamEnd(ErrMsg);
  A^.Comp := nil;
  A^.Sink := nil;
  Dispose(A);
end;

function TFakeCompletion.StartPush(const ASink: ILLMDeltaSink;
  const APump: ILLMPumpSubmit): Boolean;
var
  A: PFakePushArgs;
begin
  Result := False;
  if (ASink = nil) or (APump = nil) or FPushed then
    Exit;
  FPushed := True;
  New(A);
  A^.Comp := Self;
  A^.Sink := ASink;
  APump.Submit(@TFakePumpProc, A);
  Result := True;
end;

constructor TFakeProvider.Create(const AReplyText: string);
begin
  inherited Create;
  FReplyText := AReplyText;
  FAPIKey := '';
  FBaseURL := '';
  FDelayMs := 0;        { C6：默认零延迟（既有行为不变） }
  FDefaultModel := 'fake-model';
  FModel := FDefaultModel;
  FEffort := '';
end;

procedure TFakeProvider.SetModel(const AModel: string);
begin
  if AModel = '' then
    FModel := FDefaultModel
  else
    FModel := AModel;
end;

function TFakeProvider.GetModel: string;
begin
  Result := FModel;
end;

procedure TFakeProvider.SetReasoningEffort(const AEffort: string);
begin
  FEffort := AEffort;
end;

function TFakeProvider.GetReasoningEffort: string;
begin
  Result := FEffort;
end;

function TFakeProvider.APIKey: string;
begin
  Result := FAPIKey;
end;

procedure TFakeProvider.SetAPIKey(const Key: string);
begin
  FAPIKey := Key;
end;

{ B8：假实现无 key 来源，恒不可刷新 }
procedure TFakeProvider.SetKeyEnvName(const AName: string);
begin
end;

function TFakeProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TFakeProvider.SetBaseURL(const URL: string);
begin
  FBaseURL := URL;
end;

function TFakeProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  Body: string;
  Last: TMessage;
  I: Integer;
  Acc: string;
begin
  { C6'：**这里不睡**。延迟随 completion 走到读侧（见 TFakeCompletion），
    与真实适配器同形：建流只等首字节之前的一小段，整段模型响应在 NextDelta。 }
  Body := FReplyText;
  if (Length(Messages) > 0) and (FReplyText = 'fake-echo') then
  begin
    Last := Messages[High(Messages)];
    Acc := '';
    for I := 0 to High(Last.Parts) do
      if Last.Parts[I].Kind = pkText then
      begin
        if Acc <> '' then
          Acc := Acc + #10;
        Acc := Acc + Last.Parts[I].Text;
      end;
    Body := 'echo:' + Acc;
  end;
  Result := TFakeCompletion.Create(Body, FDelayMs);
end;

function TFakeProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0].Id := 'fake-model';
  Result[0].DisplayName := 'Fake Provider Model';
end;

procedure EnsureFakeRegistered(const ReplyText: string);
var
  P: TFakeProvider;
  V: Int64;
begin
  if ProviderRegistered('fake') then
    Exit;
  P := TFakeProvider.Create(ReplyText);
  { Test/diagnostic only: make the fake turn occupy a bounded window so daemon
    lifecycle tests can observe running/cancel/rm states deterministically. }
  if TryStrToInt64(GetEnvironmentVariable('CODE888_FAKE_DELAY_MS'), V) and (V > 0) then
    P.SetDelayMs(Integer(V));
  RegisterProvider('fake', P);
end;

end.
