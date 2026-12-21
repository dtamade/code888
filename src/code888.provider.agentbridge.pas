{**
 * R4 门面桥：code888 TLLMProvider 薄封装为 core IAgentProvider。
 *
 * 兑现 assemble.pas BLOCKED 注记的替代方向（旧栈进 core 韧性装饰器）。
 * 纯接缝：请求词表 core→域翻译；delta 逐项按名转码（两边同名枚举序不同，
 * 永不 Ord() 直转）；取消经 Cancel 直达；重试/退避归调用方叠装的 core
 * 装饰器，本单元不自重试（与 core 禁 provider 自重试同律）。
 * 错误只译 ELLMError（非 ELLMError 原样上抛，不替不理解的异常编故事；
 * fallback 只接 EAgentError——编程 bug 不触发降级，诚实）。
 * 有损腿见各函数注释；生产接线经 BuildProductionChain 活链
 *（TRuntimeCluster.CreateConfiguredProvider 消费；零配置仍直通）。
 * 禁止 uses FPC RTL。
 *}

{$mode objfpc}{$H+}

unit code888.provider.agentbridge;

interface

uses
  nextpas.core.async.cancellation,
  nextpas.core.agent.intf,
  nextpas.core.agent.base,
  nextpas.core.agent.errors,
  nextpas.core.agent.fold, { 仅供全限定引用；裸名一律域词表 }
  code888.provider,
  code888.protocol, { 反向桥接口签名需域消息/工具类型；protocol 不反引本单元，无环 }
  nextpas.core.base; { EInvalidArgument 单源（core.base；assemble 同源） }

{ 内层 code888 provider 经桥进入 core 装饰器链（fallback/hedge/
  throttle/retry）。AName 为桥在链中的归因名。 }
function BridgeLLMProvider(const AInner: TLLMProvider;
  const AName: string; ARaiseFirstError: Boolean = False): IAgentProvider;
{ R-series T-PR4b 反向桥：装配好的 core 韧性链（IAgentProvider）回包为旧栈
  TLLMProvider（生产消费面：cluster/hosts 只会旧栈调用）。
  AName 归因名供 core 侧错误透传。 }
function ChainToLLMProvider(const AChain: IAgentProvider;
  const AName: string): TLLMProvider;
type
  { 反向桥实现类（FPC 要求同一 type 块内完整定义，不可跨段前置声明） }
  TChainLLMProvider = class(TInterfacedObject, TLLMProvider,
    ILLMProviderOpts, ILLMSelection)
  private
    FChain: IAgentProvider;
    FName: string;
    { T-23：链面选择（显式设置优先于内层装配缺省；空 = 沿内层） }
    FModel: string;
    FEffort: string;
    function DomainToCore(const AMsgs: array of code888.protocol.TMessage;
      const ATools: array of code888.protocol.TToolSpec): nextpas.core.agent.base.TCompletionRequest;
  public
    constructor Create(const AChain: IAgentProvider; const AName: string);
    procedure SetAPIKey(const Key: string);
    procedure SetBaseURL(const URL: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetModel(const AModel: string);
    function GetModel: string;
    procedure SetReasoningEffort(const AEffort: string);
    function GetReasoningEffort: string;
    function ChatCompletion(const Messages: array of code888.protocol.TMessage;
      const Tools: array of code888.protocol.TToolSpec): ILLMCompletion;
    function ChatCompletionOpts(const Messages: array of code888.protocol.TMessage;
      const Tools: array of code888.protocol.TToolSpec;
      const Options: TCompletionOptions): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

  { 反向桥流式 completion：chain.Stream 增量透传（转回域增量；非整包缓冲） }
  TChainStreamCompletion = class(TInterfacedObject, ILLMCompletion)
  private
    FInner: nextpas.core.agent.intf.IAgentCompletion;
    FCancelTok: IAsyncCancellationToken;
    FDone: Boolean;
    FPendingFinish: code888.protocol.TStreamDelta;
    FHasPendingFinish: Boolean;
    FPendingUsage: nextpas.core.agent.base.TTokenUsage;
    FHasPendingUsage: Boolean;
    procedure MergeUsage(var S: code888.protocol.TStreamDelta);
  public
    constructor Create(const AInner: nextpas.core.agent.intf.IAgentCompletion;
      const AToken: IAsyncCancellationToken);
    function NextDelta(out Delta: code888.protocol.TStreamDelta): Boolean;
    procedure Cancel;
  end;
{ R-series T-PR2：hint 载体约定纯函数（TStreamDelta 无 RetryAfterMs 位）：
  `transport_error[:<ms>]` ↔ ms；`<0`/缺席/非数 → CRetryAfterUnknown。
  GW-T5：网关感知旁挂 `;gateway=rotate-egress|wait-retry`（缺席容忍，旧串照读；
  旧 hint 语义冻结，B 分支新增 BridgeGateway*，不改旧函数签名）。 }
function BridgeHintMsFromCode(const ACode: string): Int64;
function BridgeHintMsToCode(ARetryAfterMs: Int64): string;
{ GW-T5 B 分支：gateway 值对象编解码 + 调度谓词（纯函数零 IO；值域仅
  rotate-egress|wait-retry，其余缺席/未知→'' 容忍；执行仍沿名单链，行为零变）。 }
function BridgeGatewayFromCode(const ACode: string): string;
function BridgeHintToCodeWithGateway(ARetryAfterMs: Int64; const AGateway: string): string;
{ GW-T5 调度表谓词：rotate-egress→True 切下一家不冷却整 IP；wait-retry→False
  同 IP honor hint；其余（含缺席/未知）→False 透传不切。 }
function BridgeGatewayShouldSwitch(const AGateway: string): Boolean;

implementation

uses
  code888.provider.adaptercommon,
  code888.provider.coremapping, { 反向错误逆译直用正向单表，无第二码表 }
  nextpas.core.text.conv; { R-series T-PR2：StrToInt64Def/IntToStr 单源 }
  { code888.protocol/nextpas.core.base 经接口段可见，实现段不再重复 uses
   （同单元重复即 Duplicate 错）。 }

type
  TDomainMessageArray = array of code888.protocol.TMessage;

  TBridgeCompletion = class(TInterfacedObject, IAgentCompletion)
  private
    FInner: ILLMCompletion;
    FName: string;
    FSeen: nextpas.core.agent.base.TStreamDeltaArray;
    FPending: nextpas.core.agent.base.TStreamDeltaArray;
    FArgsSent: array of Boolean;
    FCancelled: Boolean;
    FError: nextpas.core.agent.base.TAgentErrorInfo;
    FHasError: Boolean;
    FRaiseFirstError: Boolean;
    FContentSeen: Boolean;
    procedure Emit(const D: nextpas.core.agent.base.TStreamDelta);
    function TakePending(out D: nextpas.core.agent.base.TStreamDelta): Boolean;
    procedure ForwardEnd(const S: TStreamDelta);
  public
    constructor Create(const AInner: ILLMCompletion; const AName: string;
      ARaiseFirstError: Boolean = False);
    function NextDelta(out ADelta: nextpas.core.agent.base.TStreamDelta): Boolean;
    procedure Cancel;
    function GetCancelled: Boolean;
    function GetMessage: nextpas.core.agent.base.TMessage;
    function GetUsage: nextpas.core.agent.base.TTokenUsage;
  end;

  TBridgeProvider = class(TInterfacedObject, IAgentProvider)
  private
    FInner: TLLMProvider;
    FName: string;
    FRaiseFirstError: Boolean;
    function InvokeInner(const AMsgs: array of code888.protocol.TMessage;
      const ATools: array of code888.protocol.TToolSpec;
      const AOpts: TCompletionOptions): ILLMCompletion;
  public
    constructor Create(const AInner: TLLMProvider; const AName: string;
      ARaiseFirstError: Boolean = False);
    function GetName: string;
    function Complete(const AReq: nextpas.core.agent.base.TCompletionRequest
      ): nextpas.core.agent.base.TMessage; overload;
    function Complete(const AReq: nextpas.core.agent.base.TCompletionRequest;
      const AToken: IAsyncCancellationToken
      ): nextpas.core.agent.base.TMessage; overload;
    function Stream(const AReq: nextpas.core.agent.base.TCompletionRequest
      ): IAgentCompletion; overload;
    function Stream(const AReq: nextpas.core.agent.base.TCompletionRequest;
      const AToken: IAsyncCancellationToken): IAgentCompletion; overload;
  end;

{ R-series T-PR2：hint 全路径透传载体约定（TStreamDelta 无 RetryAfterMs 位）：
  mid-stream/传输错误帧 code 形 `transport_error[:<ms>]`（ms ≥ 0；冒号后缀由
  读侧拼装点写入）；`<0`/缺席/非数 → CRetryAfterUnknown。纯函数，可门测直驱。 }
function BridgeLLMProvider(const AInner: TLLMProvider;
  const AName: string; ARaiseFirstError: Boolean = False): IAgentProvider;
begin
  Result := TBridgeProvider.Create(AInner, AName, ARaiseFirstError);
end;

function BridgeHintMsFromCode(const ACode: string): Int64;
var
  P, Q: Integer;
  S: string;
  V: Int64;
begin
  Result := nextpas.core.agent.base.CRetryAfterUnknown;
  if Pos('transport_error', ACode) <> 1 then
    Exit;
  P := Pos(':', ACode);
  if P <= 0 then
    Exit;
  S := Copy(ACode, P + 1, High(Integer));
  { GW-T5：旁挂容忍——';gateway=' 后缀不进 ms 解析（旧串无';'行为零变）。 }
  Q := Pos(';', S);
  if Q > 0 then
    S := Copy(S, 1, Q - 1);
  V := nextpas.core.text.conv.StrToInt64Def(S, -1);
  if V < 0 then
    Exit;
  Result := V;
end;

function BridgeHintMsToCode(ARetryAfterMs: Int64): string;
begin
  if ARetryAfterMs < 0 then
    Exit('transport_error');
  Result := 'transport_error:' + nextpas.core.text.conv.IntToStr(ARetryAfterMs);
end;

{ GW-T5 B 分支：gateway 值对象（缺席/未知→'' 容忍；确值比对，大小写不归一）。 }
function BridgeGatewayFromCode(const ACode: string): string;
var
  P: Integer;
  S: string;
begin
  Result := '';
  if Pos('transport_error', ACode) <> 1 then
    Exit;
  P := Pos(';gateway=', ACode);
  if P <= 0 then
    Exit;
  S := Copy(ACode, P + Length(';gateway='), High(Integer));
  { 截断后续 ';'（未来扩展旁挂容忍）；空即缺席。 }
  P := Pos(';', S);
  if P > 0 then
    S := Copy(S, 1, P - 1);
  if (S = 'rotate-egress') or (S = 'wait-retry') then
    Result := S
  else
    Result := '';
end;

function BridgeHintToCodeWithGateway(ARetryAfterMs: Int64; const AGateway: string): string;
begin
  Result := BridgeHintMsToCode(ARetryAfterMs);
  if (AGateway = 'rotate-egress') or (AGateway = 'wait-retry') then
    Result := Result + ';gateway=' + AGateway;
end;

function BridgeGatewayShouldSwitch(const AGateway: string): Boolean;
begin
  { GW-T5 调度表谓词单源：仅 rotate 切下一家；wait 同 IP honor；其余透传不切。 }
  Result := AGateway = 'rotate-egress';
end;

{ ---- 错误：ELLMError → EAgentError（码按名，消息与 retry 透传） ---- }

function LLMCodeToAgent(ACode: TLLMErrorCode
  ): nextpas.core.agent.base.TAgentErrorCode;
begin
  case ACode of
    lecUnauthorized: Result := nextpas.core.agent.base.aecAuthentication;
    lecRateLimited: Result := nextpas.core.agent.base.aecRateLimited;
    lecContextOverflow: Result := nextpas.core.agent.base.aecContextOverflow;
    lecProtocolMalformed: Result := nextpas.core.agent.base.aecProtocol;
    lecTransport: Result := nextpas.core.agent.base.aecTransport;
    lecCancelled: Result := nextpas.core.agent.base.aecCancelled;
  else
    { lecOther 多为余下 4xx 终端错（5xx/429/401 各有其位），落不可重试
      客户端错；原文透传供诊断 }
    Result := nextpas.core.agent.base.aecInvalidRequest;
  end;
end;

function LLMErrorToAgent(const E: ELLMError; const AProvider: string
  ): nextpas.core.agent.errors.EAgentError;
begin
  if E.Code = lecCancelled then
    raise nextpas.core.agent.errors.EAgentCancelled.Create;
  Result := nextpas.core.agent.errors.EAgentError.CreateUpstream(LLMCodeToAgent(E.Code), AProvider,
    E.Message, '', '', E.RetryAfterMs);
end;

{ ---- 请求：core 请求记录 → 域消息/工具/选项 ---- }

function CorePartToDomain(const P: nextpas.core.agent.base.TPart): code888.protocol.TPart;
var
  C: code888.protocol.TToolCall;
  R: code888.protocol.TToolResult;
begin
  { case 标签须为裸常量，core 枚举一律单元全限定故走 if 链 }
  if P.Kind = nextpas.core.agent.base.pkText then
    Result := MakeTextPart(P.Text)
  else if P.Kind = nextpas.core.agent.base.pkThinking then
    Result := MakeThinkingPart(P.Text)
  else if P.Kind = nextpas.core.agent.base.pkImage then
    Result := MakeImagePart(P.ImageUrl)
  else if P.Kind = nextpas.core.agent.base.pkToolCall then
  begin
    C.Id := P.ToolCallId;
    C.Name := P.ToolName;
    C.Input := TOwnedJson(P.ArgumentsJson);
    C.Status := tsCompleted;
    Result := MakeToolUsePart(C);
  end
  else
  begin
    { pkToolResult：Ok/体种按 IsError 还原（ToolResultText 往返恒等） }
    R.Id := P.ToolCallId;
    R.Ok := not P.IsError;
    if P.IsError then
    begin
      R.BodyKind := trbError;
      R.Error := string(P.ResultJson);
    end
    else
    begin
      R.BodyKind := trbJson;
      R.Output := TOwnedJson(P.ResultJson);
    end;
    Result := MakeToolResultPart(R);
  end;
end;

function CoreRoleToDomain(ARole: nextpas.core.agent.base.TMessageRole
  ): code888.protocol.TMessageRole;
begin
  if ARole = nextpas.core.agent.base.mrUser then
    Result := mrUser
  else if ARole = nextpas.core.agent.base.mrAssistant then
    Result := mrAssistant
  else if ARole = nextpas.core.agent.base.mrSystem then
    Result := mrSystem
  else
    Result := mrTool;
end;

procedure CoreRequestToDomain(const AReq: nextpas.core.agent.base.TCompletionRequest;
  out AMsgs: TDomainMessageArray; out ATools: code888.protocol.TToolSpecArray;
  out AOpts: TCompletionOptions);
var
  I, J: Integer;
  Parts: array of code888.protocol.TPart;
begin
  AOpts := DefaultCompletionOptions;
  AOpts.Model := AReq.Model;
  { T-23：effort 原串回路（core 请求唯一载体；未知档位不丢） }
  AOpts.ReasoningEffort := AReq.ReasoningEffortRaw;
  if (AReq.Temperature <> nextpas.core.agent.base.CTemperatureUnset) then
    AOpts.Temperature := AReq.Temperature;
  if AReq.MaxTokens > High(Integer) then
    AOpts.MaxTokens := High(Integer)
  else if AReq.MaxTokens > 0 then
    AOpts.MaxTokens := Integer(AReq.MaxTokens);
  if (AReq.TopP <> nextpas.core.agent.base.CTopPUnset) then
    AOpts.TopP := AReq.TopP;
  AOpts.Seed := AReq.Seed;
  { penalties/top_k 一等字段直通（core 已恢复；哨兵门控与出站同谓词，
    未设位沿 DefaultCompletionOptions 哨兵/0 缺省）。 }
  if PenaltyIsSet(AReq.FrequencyPenalty) then
    AOpts.FrequencyPenalty := AReq.FrequencyPenalty;
  if PenaltyIsSet(AReq.PresencePenalty) then
    AOpts.PresencePenalty := AReq.PresencePenalty;
  AOpts.TopK := AReq.TopK;
  SetLength(AOpts.Stop, Length(AReq.StopSequences));
  for I := 0 to High(AReq.StopSequences) do
    AOpts.Stop[I] := AReq.StopSequences[I];
  if AReq.ToolChoice = nextpas.core.agent.base.tcmAuto then
    AOpts.ToolChoice := ToolChoiceAuto
  else if AReq.ToolChoice = nextpas.core.agent.base.tcmNone then
    AOpts.ToolChoice := ToolChoiceNone
  else if AReq.ToolChoice = nextpas.core.agent.base.tcmRequired then
    AOpts.ToolChoice := ToolChoiceRequired
  else if AReq.ToolChoice = nextpas.core.agent.base.tcmNamed then
    AOpts.ToolChoice := ToolChoiceNamed(AReq.ToolChoiceName)
  else
    AOpts.ToolChoice := UnsetToolChoice;
  { System 无选项载体，前置 system 消息（编码器合并，零语义差）；
    Thinking/ReasoningEffort/ResponseSchema/PreviousResponseID/
    ParallelToolCalls/CacheControl/IdempotencyKey 无域载体，
    舍去（各家编码本就忽略或单列，不影响文本/工具主干） }
  SetLength(AMsgs, 0);
  if AReq.System <> '' then
  begin
    SetLength(AMsgs, 1);
    AMsgs[0] := MakeTextMessage('', code888.protocol.mrSystem, AReq.System);
  end;
  for I := 0 to High(AReq.Messages) do
  begin
    SetLength(Parts, Length(AReq.Messages[I].Parts));
    for J := 0 to High(AReq.Messages[I].Parts) do
      Parts[J] := CorePartToDomain(AReq.Messages[I].Parts[J]);
    SetLength(AMsgs, Length(AMsgs) + 1);
    AMsgs[High(AMsgs)] :=
      MakeMessage(AReq.Messages[I].Id,
        CoreRoleToDomain(AReq.Messages[I].Role), Parts);
  end;
  SetLength(ATools, Length(AReq.Tools));
  for I := 0 to High(AReq.Tools) do
    ATools[I] := MakeToolSpec(AReq.Tools[I].Name,
      AReq.Tools[I].Description,
      TOwnedJson(string(AReq.Tools[I].ParametersJson)), pcPure, seNone);
end;

{ ---- 增量：域 delta → core 增量（按名逐项） ---- }

procedure PushSeen(var AArr: nextpas.core.agent.base.TStreamDeltaArray;
  const D: nextpas.core.agent.base.TStreamDelta);
begin
  SetLength(AArr, Length(AArr) + 1);
  AArr[High(AArr)] := D;
end;

function MapFinish(AF: code888.protocol.TFinishReason
  ): nextpas.core.agent.base.TFinishReason;
begin
  if AF = code888.protocol.frStop then
    Result := nextpas.core.agent.base.frStop
  else if AF = code888.protocol.frLength then
    Result := nextpas.core.agent.base.frLength
  else if AF = code888.protocol.frToolCalls then
    Result := nextpas.core.agent.base.frToolCalls
  else if AF = code888.protocol.frContentFilter then
    Result := nextpas.core.agent.base.frContentFilter
  else
  begin
    { frError/frCancelled/frUnknown 无 core 对应位；取消走 Cancel 通道，
      其余落 frNone（fold 仅终态标记） }
    Result := nextpas.core.agent.base.frNone;
  end;
end;

procedure MapUsage(const AU: code888.protocol.TTokenUsage; AHas: Boolean;
  out CU: nextpas.core.agent.base.TTokenUsage);
begin
  if not AHas then
  begin
    nextpas.core.agent.base.AgentInitUsageUnknown(CU);
    Exit;
  end;
  CU := Default(nextpas.core.agent.base.TTokenUsage);
  CU.InputTokens := AU.InputTokens;
  CU.OutputTokens := AU.OutputTokens;
  CU.CacheReadInputTokens := AU.CacheReadInputTokens;
  CU.CacheWriteInputTokens := AU.CacheWriteInputTokens;
  CU.ReasoningTokens := AU.ReasoningTokens;
  { T-P9 CostNanos：core TTokenUsage 无成本载体，舍去（pricing 侧按用量重算） }
end;

constructor TBridgeCompletion.Create(const AInner: ILLMCompletion;
  const AName: string; ARaiseFirstError: Boolean);
begin
  inherited Create;
  FInner := AInner;
  FName := AName;
  FSeen := nil;
  FPending := nil;
  FArgsSent := nil;
  FCancelled := False;
  FHasError := False;
  FRaiseFirstError := ARaiseFirstError;
  FContentSeen := False;
end;

procedure TBridgeCompletion.Emit(
  const D: nextpas.core.agent.base.TStreamDelta);
begin
  PushSeen(FSeen, D);
  PushSeen(FPending, D);
end;

function TBridgeCompletion.TakePending(
  out D: nextpas.core.agent.base.TStreamDelta): Boolean;
var
  I: Integer;
begin
  if Length(FPending) = 0 then
    Exit(False);
  D := FPending[0];
  for I := 1 to High(FPending) do
    FPending[I - 1] := FPending[I];
  SetLength(FPending, Length(FPending) - 1);
  Result := True;
end;

procedure TBridgeCompletion.ForwardEnd(const S: code888.protocol.TStreamDelta);
var
  D: nextpas.core.agent.base.TStreamDelta;
  LArgs: string;
begin
  { 工具 end：无前序碎片时补发终参（空参补空对象，旧 end 全量同形），
    否则纯 end 标记（碎片即全文，防双计） }
  if (S.ToolIndex >= 0) and
    ((S.ToolIndex >= Length(FArgsSent)) or (not FArgsSent[S.ToolIndex])) then
  begin
    LArgs := string(S.ToolInput);
    if LArgs = '' then
      LArgs := '{}';
    D := Default(nextpas.core.agent.base.TStreamDelta);
    D.Kind := nextpas.core.agent.base.sdkToolCallDelta;
    D.ToolIndex := S.ToolIndex;
    D.ToolCallId := S.ToolId;
    D.ToolName := S.ToolName;
    D.ArgumentsDelta := LArgs;
    Emit(D);
  end;
  D := Default(nextpas.core.agent.base.TStreamDelta);
  D.Kind := nextpas.core.agent.base.sdkToolCallEnd;
  D.ToolIndex := S.ToolIndex;
  D.ToolCallId := S.ToolId;
  D.ToolName := S.ToolName;
  Emit(D);
end;

function TBridgeCompletion.NextDelta(
  out ADelta: nextpas.core.agent.base.TStreamDelta): Boolean;
var
  S: code888.protocol.TStreamDelta;
  D: nextpas.core.agent.base.TStreamDelta;
begin
  if FCancelled then
    Exit(False);
  if TakePending(ADelta) then
    Exit(True);
  if not FInner.NextDelta(S) then
    Exit(False);
  { S.Kind 分支须用域枚举全限定比对（case 标签不接受点式常量） }
  if (S.Kind = code888.protocol.sdkTextDelta) or
    (S.Kind = code888.protocol.sdkThinkingDelta) then
  begin
    D := Default(nextpas.core.agent.base.TStreamDelta);
    if S.Kind = code888.protocol.sdkTextDelta then
      D.Kind := nextpas.core.agent.base.sdkTextDelta
    else
      D.Kind := nextpas.core.agent.base.sdkThinkingDelta;
    D.ToolIndex := -1;
    D.TextDelta := S.Text;
    FContentSeen := True;
    Emit(D);
  end
  else if S.Kind = code888.protocol.sdkToolUseStart then
  begin
    D := Default(nextpas.core.agent.base.TStreamDelta);
    D.Kind := nextpas.core.agent.base.sdkToolCallStart;
    D.ToolIndex := S.ToolIndex;
    D.ToolCallId := S.ToolId;
    D.ToolName := S.ToolName;
    FContentSeen := True;
    Emit(D);
  end
  else if S.Kind = code888.protocol.sdkToolUseDelta then
  begin
    D := Default(nextpas.core.agent.base.TStreamDelta);
    D.Kind := nextpas.core.agent.base.sdkToolCallDelta;
    D.ToolIndex := S.ToolIndex;
    D.ToolCallId := S.ToolId;
    D.ToolName := S.ToolName;
    D.ArgumentsDelta := S.ToolArgsFrag;
    FContentSeen := True;
    Emit(D);
    if S.ToolIndex >= 0 then
    begin
      if S.ToolIndex >= Length(FArgsSent) then
        SetLength(FArgsSent, S.ToolIndex + 1);
      FArgsSent[S.ToolIndex] := True;
    end;
  end
  else if S.Kind = code888.protocol.sdkToolUseEnd then
  begin
    FContentSeen := True;
    ForwardEnd(S);
  end
  else if S.Kind = code888.protocol.sdkMessageEnd then
  begin
    if FRaiseFirstError and (not FContentSeen) and
       (S.FinishReason in [code888.protocol.frError,
         code888.protocol.frCancelled]) then
      raise nextpas.core.agent.errors.EAgentError.CreateUpstream(
        nextpas.core.agent.base.aecTransport, FName,
        'stream ended before content', '', '', -1);
    D := Default(nextpas.core.agent.base.TStreamDelta);
    D.Kind := nextpas.core.agent.base.sdkFinish;
    D.ToolIndex := -1;
    D.FinishReason := MapFinish(S.FinishReason);
    Emit(D);
    D := Default(nextpas.core.agent.base.TStreamDelta);
    D.Kind := nextpas.core.agent.base.sdkUsage;
    D.ToolIndex := -1;
    MapUsage(S.Usage, S.HasUsage, D.Usage);
    Emit(D);
  end
  else if S.Kind = code888.protocol.sdkError then
  begin
    { R-series T-PR2：hint 全路径透传。TStreamDelta 无 RetryAfterMs 载体：
      code 值约定 `transport_error:<ms>`（ms≥0；adaptercommon+transport 拼装面）；
      解析失败/缺席一律 Unknown，honor 断链即红由门测钉死。 }
    D := Default(nextpas.core.agent.base.TStreamDelta);
    D.Kind := nextpas.core.agent.base.sdkError;
    D.ToolIndex := -1;
    if Pos('transport_error', S.ErrorCode) = 1 then
      D.Error.Code := nextpas.core.agent.base.aecTransport
    else if Pos('cancel', S.ErrorCode) > 0 then
      D.Error.Code := nextpas.core.agent.base.aecCancelled
    else
      D.Error.Code := nextpas.core.agent.base.aecProtocol;
    D.Error.Message := S.ErrorMessage;
    D.Error.Retryable :=
      nextpas.core.agent.errors.IsRetryable(D.Error.Code);
    D.Error.RetryAfterMs := BridgeHintMsFromCode(S.ErrorCode);
    if FRaiseFirstError and (not FContentSeen) and D.Error.Retryable then
      raise nextpas.core.agent.errors.EAgentError.CreateUpstream(
        D.Error.Code, FName, D.Error.Message, '', '', D.Error.RetryAfterMs);
    FError := D.Error;
    FHasError := True;
    Emit(D);
  end;
  Result := TakePending(ADelta);
end;

procedure TBridgeCompletion.Cancel;
begin
  FCancelled := True;
  FInner.Cancel;
end;

function TBridgeCompletion.GetCancelled: Boolean;
begin
  Result := FCancelled;
end;

{ TBridgeCompletion.GetMessage: 中途流错误帧同样上抛错误码与消息
  （hint 经 EAgentError.RetryAfterMs 透传，见 TBridgeProvider.Complete）。 }
function TBridgeCompletion.GetMessage: nextpas.core.agent.base.TMessage;
var
  LE: nextpas.core.agent.errors.EAgentError;
begin
  { 中途错误在终局上抛（core IAgentCompletion 契约）；否则 fold 定稿 }
  if FHasError then
  begin
    LE := nextpas.core.agent.errors.EAgentError.CreateLocal(FError.Code, FError.Message);
    LE.RetryAfterMs := FError.RetryAfterMs;
    raise LE;
  end;
  nextpas.core.agent.fold.FoldDeltas(FSeen, Result);
end;

function TBridgeCompletion.GetUsage: nextpas.core.agent.base.TTokenUsage;
var
  I: Integer;
begin
  for I := High(FSeen) downto 0 do
    if FSeen[I].Kind = nextpas.core.agent.base.sdkUsage then
      Exit(FSeen[I].Usage);
  nextpas.core.agent.base.AgentInitUsageUnknown(Result);
end;

{ ---- 提供者桥 ---- }

constructor TBridgeProvider.Create(const AInner: TLLMProvider;
  const AName: string; ARaiseFirstError: Boolean);
begin
  inherited Create;
  FInner := AInner;
  FName := AName;
  FRaiseFirstError := ARaiseFirstError;
end;

function TBridgeProvider.GetName: string;
begin
  Result := FName;
end;

function TBridgeProvider.InvokeInner(const AMsgs: array of TMessage;
  const ATools: array of TToolSpec;
  const AOpts: TCompletionOptions): ILLMCompletion;
begin
  { Provider-single 单入口：经 ProviderChatCompletion 三参主路；
    无 QueryInterface 探测回落，旧实现经 WrapLegacyProvider 显式包装，
    缺席即 Err（由主路报 ELLMError，调用方经 LLMErrorToAgent 映射）。 }
  Result := ProviderChatCompletion(FInner, AMsgs, ATools, AOpts);
end;

function TBridgeProvider.Complete(
  const AReq: nextpas.core.agent.base.TCompletionRequest
  ): nextpas.core.agent.base.TMessage;
begin
  Result := Complete(AReq, nil);
end;

function TBridgeProvider.Complete(
  const AReq: nextpas.core.agent.base.TCompletionRequest;
  const AToken: IAsyncCancellationToken
  ): nextpas.core.agent.base.TMessage;
var
  Msgs: TDomainMessageArray;
  Tools: code888.protocol.TToolSpecArray;
  Opts: TCompletionOptions;
  Inner: ILLMCompletion;
  Acc: nextpas.core.agent.base.TStreamDeltaArray;
  D: nextpas.core.agent.base.TStreamDelta;
  Bridge: TBridgeCompletion;
  LE: nextpas.core.agent.errors.EAgentError;
begin
  if (AToken <> nil) and AToken.IsCancelled then
    raise nextpas.core.agent.errors.EAgentCancelled.Create;
  CoreRequestToDomain(AReq, Msgs, Tools, Opts);
  try
    Inner := InvokeInner(Msgs, Tools, Opts);
  except
    on E: ELLMError do
      raise LLMErrorToAgent(E, FName);
  end;
  { 整包排空：sdkError 帧转异常上抛（fold 跳过会静默吞错，hint 经
    EAgentError.RetryAfterMs 透传）；余量经 fold 定稿 }
  Bridge := TBridgeCompletion.Create(Inner, FName);
  try
    Acc := nil;
    while Bridge.NextDelta(D) do
    begin
      if D.Kind = nextpas.core.agent.base.sdkError then
      begin
        LE := nextpas.core.agent.errors.EAgentError.CreateLocal(D.Error.Code, D.Error.Message);
        LE.RetryAfterMs := D.Error.RetryAfterMs;
        raise LE;
      end;
      PushSeen(Acc, D);
    end;
    nextpas.core.agent.fold.FoldDeltas(Acc, Result);
  finally
    Bridge.Free;
  end;
end;

function TBridgeProvider.Stream(
  const AReq: nextpas.core.agent.base.TCompletionRequest): IAgentCompletion;
begin
  Result := Stream(AReq, nil);
end;

function TBridgeProvider.Stream(
  const AReq: nextpas.core.agent.base.TCompletionRequest;
  const AToken: IAsyncCancellationToken): IAgentCompletion;
var
  Msgs: TDomainMessageArray;
  Tools: code888.protocol.TToolSpecArray;
  Opts: TCompletionOptions;
  Inner: ILLMCompletion;
begin
  if (AToken <> nil) and AToken.IsCancelled then
    raise nextpas.core.agent.errors.EAgentCancelled.Create;
  CoreRequestToDomain(AReq, Msgs, Tools, Opts);
  try
    Inner := InvokeInner(Msgs, Tools, Opts);
  except
    on E: ELLMError do
      raise LLMErrorToAgent(E, FName);
  end;
  Result := TBridgeCompletion.Create(Inner, FName, FRaiseFirstError);
end;

{ ---- R-series T-PR4b 反向桥：core 韧性链 → 旧栈 TLLMProvider ----
  生产消费面（cluster/hosts 只会旧栈调用）经此拿活链；
  BuildProductionChain 经 ChainToLLMProvider 返活链，零配置仍返 AMain 本体。
  方向与 BridgeLLMProvider 对偶：请求域→core 翻译；core 增量逐项按名转回域增量；
  core 错误逆译 ELLMError；取消经自建令牌直达。流式保持（chain.Stream 增量透传，
  ChatCompletionOpts 整包排空 + TBufferedCompletion 背板——旧栈非流主路语义）。
  有损腿：thinking Signature/DurationMs 无域载体舍去（与正向同保真度）；
  image 增量无域 kind 载体显式 lecProtocolMalformed；envelope 无域载体跳过；
  Budget/Phase 无载体舍去。 }

function ChainMapFinish(
  const AFinish: nextpas.core.agent.base.TFinishReason
  ): code888.protocol.TFinishReason; forward;

function ChainCoreDeltaToDomain(const D: nextpas.core.agent.base.TStreamDelta;
  out S: code888.protocol.TStreamDelta): Boolean; forward;

function ChainErrorToLLM(const ACode: nextpas.core.agent.base.TAgentErrorCode;
  const AMsg: string; ARetryAfterMs: Int64): ELLMError; forward;

function AppendToolSpec(const AArr: array of nextpas.core.agent.base.TToolSpec;
  const AItem: nextpas.core.agent.base.TToolSpec
  ): nextpas.core.agent.base.TToolSpecArray; forward;

{ 单映射面直用正向表：反向桥错误逆译经 coremapping.CoreErrorToLLMCode
  同一函数（不另写第二张码表，不另写同表壳函数——R-series T-PR1 退避单源同律）。
  nil 输入 fail-closed 落 other。 }
function ReverseAgentErrorToLLM(const E: nextpas.core.agent.errors.EAgentError;
  out ACode: TLLMErrorCode): Boolean; forward;

function ReverseAgentErrorToLLM(const E: nextpas.core.agent.errors.EAgentError;
  out ACode: TLLMErrorCode): Boolean;
begin
  Result := True;
  if E = nil then
  begin
    ACode := lecOther;
    Exit;
  end;
  ACode := CoreErrorToLLMCode(E.ErrorCode);
end;

function ChainMapFinish(
  const AFinish: nextpas.core.agent.base.TFinishReason
  ): code888.protocol.TFinishReason;
begin
  { 按名转码（两边同名枚举序不同，永不 Ord 直转；与正向
    CoreFinishToCode888Finish 同表，frNone/未知缺省收敛 frUnknown）。 }
  if AFinish = nextpas.core.agent.base.frStop then
    Result := code888.protocol.frStop
  else if AFinish = nextpas.core.agent.base.frLength then
    Result := code888.protocol.frLength
  else if AFinish = nextpas.core.agent.base.frToolCalls then
    Result := code888.protocol.frToolCalls
  else if AFinish = nextpas.core.agent.base.frContentFilter then
    Result := code888.protocol.frContentFilter
  else
    Result := code888.protocol.frUnknown;
end;

function AppendToolSpec(const AArr: array of nextpas.core.agent.base.TToolSpec;
  const AItem: nextpas.core.agent.base.TToolSpec
  ): nextpas.core.agent.base.TToolSpecArray;
var
  I: Integer;
begin
  SetLength(Result, Length(AArr) + 1);
  for I := 0 to High(AArr) do
    Result[I] := AArr[I];
  Result[High(Result)] := AItem;
end;

constructor TChainLLMProvider.Create(const AChain: IAgentProvider;
  const AName: string);
begin
  inherited Create;
  if AChain = nil then
    raise EInvalidArgument.Create('ChainToLLMProvider: chain is required');
  FChain := AChain;
  FName := AName;
end;

procedure TChainLLMProvider.SetAPIKey(const Key: string);
begin
  { 反向桥无密钥载体：密钥属内层旧栈装配期（TryAssemble* 注入），链上不重设 }
end;

procedure TChainLLMProvider.SetBaseURL(const URL: string);
begin
  { 同上：基址属内层装配期 }
end;

function TChainLLMProvider.APIKey: string;
begin
  Result := '';
end;

procedure TChainLLMProvider.SetKeyEnvName(const AName: string);
begin
  { 同上：刷新源属内层 }
end;

function TChainLLMProvider.RefreshAPIKey: Boolean;
begin
  { 内层 B8 单刷仍在内层适配器生效（401 经链逐层上抛 ELLMError，
    内层 AuthRefreshOnce 语义保持）；链面无刷新可做 }
  Result := False;
end;

{ T-23 选择面：链面只记显式选择，逐请求经 WithModel/WithReasoningEffortRaw
  下传（core 装饰器链不感知模型；内层装配缺省在空值时保持）。 }
procedure TChainLLMProvider.SetModel(const AModel: string);
begin
  FModel := AModel;
end;

function TChainLLMProvider.GetModel: string;
begin
  Result := FModel;
end;

procedure TChainLLMProvider.SetReasoningEffort(const AEffort: string);
begin
  FEffort := AEffort;
end;

function TChainLLMProvider.GetReasoningEffort: string;
begin
  Result := FEffort;
end;

function TChainLLMProvider.DomainToCore(const AMsgs: array of code888.protocol.TMessage;
  const ATools: array of code888.protocol.TToolSpec): nextpas.core.agent.base.TCompletionRequest;
var
  I, J: Integer;
  M: nextpas.core.agent.base.TMessage;
  P: nextpas.core.agent.base.TPart;
  T: nextpas.core.agent.base.TToolSpec;
begin
  { 请求域→core 翻译（CoreRequestToDomain 对偶：role/part 按名；
    工具结果文本经 ToolResultText 拆包，与正向往返恒等口径同源）。
    模型位留空（链不强加模型：内层各家保持装配期模型；显式 Options.Model
    才覆写——空模型经正向 CoreRequestToDomain 落默认选项，legacy 两参主路
    直通，非默认选项不误拒）。 }
  Result := nextpas.core.agent.base.TCompletionRequest.New('');
  for I := 0 to High(AMsgs) do
  begin
    M := Default(nextpas.core.agent.base.TMessage);
    case AMsgs[I].Role of
      code888.protocol.mrSystem: M.Role := nextpas.core.agent.base.mrSystem;
      code888.protocol.mrAssistant: M.Role := nextpas.core.agent.base.mrAssistant;
      code888.protocol.mrTool: M.Role := nextpas.core.agent.base.mrTool;
    else
      M.Role := nextpas.core.agent.base.mrUser;
    end;
    M.Id := AMsgs[I].Id;
    SetLength(M.Parts, Length(AMsgs[I].Parts));
    for J := 0 to High(AMsgs[I].Parts) do
    begin
      P := Default(nextpas.core.agent.base.TPart);
      case AMsgs[I].Parts[J].Kind of
        code888.protocol.pkText:
        begin
          P.Kind := nextpas.core.agent.base.pkText;
          P.Text := AMsgs[I].Parts[J].Text;
        end;
        code888.protocol.pkThinking:
        begin
          P.Kind := nextpas.core.agent.base.pkThinking;
          P.Text := AMsgs[I].Parts[J].Text;
        end;
        code888.protocol.pkToolUse:
        begin
          P.Kind := nextpas.core.agent.base.pkToolCall;
          P.ToolCallId := AMsgs[I].Parts[J].ToolUse.Id;
          P.ToolName := AMsgs[I].Parts[J].ToolUse.Name;
          P.ArgumentsJson := AMsgs[I].Parts[J].ToolUse.Input;
        end;
        code888.protocol.pkToolResult:
        begin
          P.Kind := nextpas.core.agent.base.pkToolResult;
          P.ToolCallId := AMsgs[I].Parts[J].ToolResult.Id;
          P.ResultJson := ToolResultText(AMsgs[I].Parts[J].ToolResult);
          P.IsError := not AMsgs[I].Parts[J].ToolResult.Ok;
        end;
        code888.protocol.pkImage:
        begin
          P.Kind := nextpas.core.agent.base.pkImage;
          P.ImageUrl := AMsgs[I].Parts[J].ImageRef;
        end;
      end;
      M.Parts[J] := P;
    end;
    Result := Result.WithMessage(M);
  end;
  for I := 0 to High(ATools) do
  begin
    T := Default(nextpas.core.agent.base.TToolSpec);
    T.Name := ATools[I].Name;
    T.Description := ATools[I].Description;
    T.ParametersJson := ATools[I].Input;
    Result := Result.WithTools(AppendToolSpec(Result.Tools, T));
  end;
end;

function ChainCoreDeltaToDomain(const D: nextpas.core.agent.base.TStreamDelta;
  out S: code888.protocol.TStreamDelta): Boolean;
begin
  { core 增量逐项按名转回域增量：文本/thinking/工具槽/用量/finish 直译；
    envelope 跳过（域 message_end 由 finish/usage 双帧合成）；
    image 无域 kind 载体由调用方显式处理（此处流接口只做跳过，
    Complete 终局经 ChainErrorToLLM 上抛）；sdkError/未知 kind 跳过
    （Complete 终局抛，见下）。 }
  case D.Kind of
    nextpas.core.agent.base.sdkTextDelta:
    begin
      S := EmptyStreamDelta;
      S.Kind := code888.protocol.sdkTextDelta;
      S.Text := D.TextDelta;
      Result := True;
    end;
    nextpas.core.agent.base.sdkThinkingDelta:
    begin
      S := EmptyStreamDelta;
      S.Kind := code888.protocol.sdkThinkingDelta;
      S.Text := D.TextDelta;
      Result := True;
    end;
    nextpas.core.agent.base.sdkToolCallStart:
    begin
      S := EmptyStreamDelta;
      S.Kind := code888.protocol.sdkToolUseStart;
      S.ToolId := D.ToolCallId;
      S.ToolName := D.ToolName;
      S.ToolIndex := D.ToolIndex;
      Result := True;
    end;
    nextpas.core.agent.base.sdkToolCallDelta:
    begin
      S := EmptyStreamDelta;
      S.Kind := code888.protocol.sdkToolUseDelta;
      S.ToolId := D.ToolCallId;
      S.ToolName := D.ToolName;
      S.ToolIndex := D.ToolIndex;
      S.ToolArgsFrag := D.ArgumentsDelta;
      Result := True;
    end;
    nextpas.core.agent.base.sdkToolCallEnd:
    begin
      S := EmptyStreamDelta;
      S.Kind := code888.protocol.sdkToolUseEnd;
      S.ToolId := D.ToolCallId;
      S.ToolIndex := D.ToolIndex;
      Result := True;
    end;
    nextpas.core.agent.base.sdkFinish:
    begin
      S := EmptyStreamDelta;
      S.Kind := code888.protocol.sdkMessageEnd;
      S.FinishReason := ChainMapFinish(D.FinishReason);
      S.Done := True;
      Result := True;
    end;
    nextpas.core.agent.base.sdkUsage:
    begin
      S := EmptyStreamDelta;
      S.Kind := code888.protocol.sdkMessageEnd;
      S.FinishReason := code888.protocol.frStop;
      S.Usage.InputTokens := D.Usage.InputTokens;
      S.Usage.OutputTokens := D.Usage.OutputTokens;
      S.Usage.TotalTokens := D.Usage.TotalKnownTokens;
      S.Usage.NonCachedInputTokens := D.Usage.InputTokens;
      S.Usage.CacheReadInputTokens := D.Usage.CacheReadInputTokens;
      S.Usage.CacheWriteInputTokens := D.Usage.CacheWriteInputTokens;
      S.Usage.ReasoningTokens := D.Usage.ReasoningTokens;
      S.Usage.CostNanos := 0; { T-P9：core 无成本载体，恒未知 }
      S.HasUsage := D.Usage.Known;
      S.Done := True;
      Result := True;
    end;
    nextpas.core.agent.base.sdkEnvelope:
    begin
      Result := False;
    end;
  else
    Result := False;
  end;
end;

function ChainErrorToLLM(const ACode: nextpas.core.agent.base.TAgentErrorCode;
  const AMsg: string; ARetryAfterMs: Int64): ELLMError;
var
  LCode: TLLMErrorCode;
  LE: nextpas.core.agent.errors.EAgentError;
begin
  { 码逆译直用正向单表 coremapping.CoreErrorToLLMCode（无第二码表）。 }
  LE := nextpas.core.agent.errors.EAgentError.CreateLocal(ACode, AMsg);
  try
    LE.RetryAfterMs := ARetryAfterMs;
    ReverseAgentErrorToLLM(LE, LCode);
    if ARetryAfterMs >= 0 then
      Result := ELLMError.CreateExRetry(LCode, AMsg, ARetryAfterMs)
    else
      Result := ELLMError.CreateEx(LCode, AMsg);
  finally
    LE.Free;
  end;
end;

constructor TChainStreamCompletion.Create(
  const AInner: nextpas.core.agent.intf.IAgentCompletion;
  const AToken: IAsyncCancellationToken);
begin
  inherited Create;
  FInner := AInner;
  FCancelTok := AToken;
  FDone := False;
  FHasPendingFinish := False;
  FHasPendingUsage := False;
end;

procedure TChainStreamCompletion.MergeUsage(
  var S: code888.protocol.TStreamDelta);
begin
  S.Usage.InputTokens := FPendingUsage.InputTokens;
  S.Usage.OutputTokens := FPendingUsage.OutputTokens;
  S.Usage.TotalTokens := FPendingUsage.TotalKnownTokens;
  S.Usage.NonCachedInputTokens := FPendingUsage.InputTokens;
  S.Usage.CacheReadInputTokens := FPendingUsage.CacheReadInputTokens;
  S.Usage.CacheWriteInputTokens := FPendingUsage.CacheWriteInputTokens;
  S.Usage.ReasoningTokens := FPendingUsage.ReasoningTokens;
  S.Usage.CostNanos := 0;
  S.HasUsage := True;
end;

function TChainStreamCompletion.NextDelta(
  out Delta: code888.protocol.TStreamDelta): Boolean;
var
  D: nextpas.core.agent.base.TStreamDelta;
  S: code888.protocol.TStreamDelta;
begin
  if FDone then
    Exit(False);
  if (FCancelTok <> nil) and FCancelTok.IsCancelled then
  begin
    FDone := True;
    Exit(False);
  end;
  while FInner.NextDelta(D) do
  begin
    if D.Kind = nextpas.core.agent.base.sdkUsage then
    begin
      FPendingUsage := D.Usage;
      FHasPendingUsage := D.Usage.Known;
      if FHasPendingFinish then
      begin
        MergeUsage(FPendingFinish);
        Delta := FPendingFinish;
        FHasPendingFinish := False;
        FHasPendingUsage := False;
        Exit(True);
      end;
      Continue;
    end;
    if D.Kind = nextpas.core.agent.base.sdkFinish then
    begin
      S := EmptyStreamDelta;
      S.Kind := code888.protocol.sdkMessageEnd;
      S.FinishReason := ChainMapFinish(D.FinishReason);
      S.Done := True;
      if FHasPendingUsage then
      begin
        MergeUsage(S);
        FHasPendingUsage := False;
        Delta := S;
        Exit(True);
      end;
      { 等一帧 usage，合并成单个 message_end（否则会产出两个 end，
        fold 第二个必报 build already terminal）。 }
      FPendingFinish := S;
      FHasPendingFinish := True;
      Continue;
    end;
    if FHasPendingFinish then
    begin
      Delta := FPendingFinish;
      FHasPendingFinish := False;
      Exit(True);
    end;
    if ChainCoreDeltaToDomain(D, S) then
    begin
      Delta := S;
      Exit(True);
    end;
  end;
  if FHasPendingFinish then
  begin
    Delta := FPendingFinish;
    FHasPendingFinish := False;
    Exit(True);
  end;
  if FHasPendingUsage then
  begin
    S := EmptyStreamDelta;
    S.Kind := code888.protocol.sdkMessageEnd;
    S.FinishReason := code888.protocol.frStop;
    MergeUsage(S);
    FHasPendingUsage := False;
    Delta := S;
    Exit(True);
  end;
  FDone := True;
  Result := False;
end;

procedure TChainStreamCompletion.Cancel;
begin
  if FCancelTok <> nil then
    FCancelTok.Cancel
  else
    FInner.Cancel;
end;

function TChainLLMProvider.ChatCompletion(
  const Messages: array of code888.protocol.TMessage;
  const Tools: array of code888.protocol.TToolSpec): ILLMCompletion;
begin
  { 两参旧形：Default 选项直通 }
  Result := ChatCompletionOpts(Messages, Tools, DefaultCompletionOptions);
end;

function TChainLLMProvider.ChatCompletionOpts(
  const Messages: array of code888.protocol.TMessage;
  const Tools: array of code888.protocol.TToolSpec;
  const Options: TCompletionOptions): ILLMCompletion;
var
  Req: nextpas.core.agent.base.TCompletionRequest;
  Tok: IAsyncCancellationToken;
  Inner: nextpas.core.agent.intf.IAgentCompletion;
  Acc: array of code888.protocol.TStreamDelta;
  D: nextpas.core.agent.base.TStreamDelta;
  S: code888.protocol.TStreamDelta;
  PendingFinish: code888.protocol.TStreamDelta;
  PendingUsage: nextpas.core.agent.base.TTokenUsage;
  HasPendingFinish, HasPendingUsage: Boolean;
  E: ELLMError;

  procedure MergeUsage(var X: code888.protocol.TStreamDelta);
  begin
    X.Usage.InputTokens := PendingUsage.InputTokens;
    X.Usage.OutputTokens := PendingUsage.OutputTokens;
    X.Usage.TotalTokens := PendingUsage.TotalKnownTokens;
    X.Usage.NonCachedInputTokens := PendingUsage.InputTokens;
    X.Usage.CacheReadInputTokens := PendingUsage.CacheReadInputTokens;
    X.Usage.CacheWriteInputTokens := PendingUsage.CacheWriteInputTokens;
    X.Usage.ReasoningTokens := PendingUsage.ReasoningTokens;
    X.Usage.CostNanos := 0;
    X.HasUsage := True;
  end;

  procedure AppendDomain(const X: code888.protocol.TStreamDelta);
  begin
    SetLength(Acc, Length(Acc) + 1);
    Acc[High(Acc)] := X;
  end;
begin
  { 选项 Model/effort 透传：显式值优先，其次链面选择；余下采样分量由内层
    EffectiveOptions 同口径收敛（本桥不重算）。 }
  Req := DomainToCore(Messages, Tools);
  if Options.Model <> '' then
    Req := Req.WithModel(Options.Model)
  else if FModel <> '' then
    Req := Req.WithModel(FModel);
  if Options.ReasoningEffort <> '' then
    Req := Req.WithReasoningEffortRaw(Options.ReasoningEffort)
  else if FEffort <> '' then
    Req := Req.WithReasoningEffortRaw(FEffort);
  Tok := nextpas.core.async.cancellation.CreateCancellationToken;
  try
    Inner := FChain.Stream(Req, Tok);
  except
    on E: nextpas.core.agent.errors.EAgentCancelled do
      raise ELLMError.CreateEx(lecCancelled, FName + ': cancelled');
    on E: nextpas.core.agent.errors.EAgentError do
      raise ChainErrorToLLM(E.ErrorCode, E.Message, E.RetryAfterMs);
  end;
  { 整包排空 + TBufferedCompletion 背板；流内 sdkError 转 ELLMError 上抛
    （与正向桥“fold 跳过会静默吞错”同律，fail-closed）。 }
  SetLength(Acc, 0);
  HasPendingFinish := False;
  HasPendingUsage := False;
  try
    while Inner.NextDelta(D) do
    begin
      if D.Kind = nextpas.core.agent.base.sdkError then
      begin
        E := ChainErrorToLLM(D.Error.Code, D.Error.Message,
          D.Error.RetryAfterMs);
        raise E;
      end;
      if D.Kind = nextpas.core.agent.base.sdkUsage then
      begin
        PendingUsage := D.Usage;
        HasPendingUsage := D.Usage.Known;
        if HasPendingFinish then
        begin
          MergeUsage(PendingFinish);
          AppendDomain(PendingFinish);
          HasPendingFinish := False;
          HasPendingUsage := False;
        end;
        Continue;
      end;
      if D.Kind = nextpas.core.agent.base.sdkFinish then
      begin
        S := EmptyStreamDelta;
        S.Kind := code888.protocol.sdkMessageEnd;
        S.FinishReason := ChainMapFinish(D.FinishReason);
        S.Done := True;
        if HasPendingUsage then
        begin
          MergeUsage(S);
          AppendDomain(S);
          HasPendingUsage := False;
        end
        else
        begin
          PendingFinish := S;
          HasPendingFinish := True;
        end;
        Continue;
      end;
      if HasPendingFinish then
      begin
        AppendDomain(PendingFinish);
        HasPendingFinish := False;
      end;
      if ChainCoreDeltaToDomain(D, S) then
        AppendDomain(S);
    end;
    if HasPendingFinish then
    begin
      AppendDomain(PendingFinish);
      HasPendingFinish := False;
    end;
    if HasPendingUsage then
    begin
      S := EmptyStreamDelta;
      S.Kind := code888.protocol.sdkMessageEnd;
      S.FinishReason := code888.protocol.frStop;
      MergeUsage(S);
      AppendDomain(S);
      HasPendingUsage := False;
    end;
    Result := TBufferedCompletion.Create(Acc);
  except
    on E: nextpas.core.agent.errors.EAgentCancelled do
    begin
      Inner.Cancel;
      raise ELLMError.CreateEx(lecCancelled, FName + ': cancelled');
    end;
    on E: nextpas.core.agent.errors.EAgentError do
    begin
      Inner.Cancel;
      raise ChainErrorToLLM(E.ErrorCode, E.Message, E.RetryAfterMs);
    end;
    on E: ELLMError do
    begin
      Inner.Cancel;
      raise;
    end;
  end;
end;

function TChainLLMProvider.GetModels: specialize TArray<TLLMModel>;
begin
  { 链面无模型目录：空表（不臆造名单） }
  Result := nil;
end;

function ChainToLLMProvider(const AChain: IAgentProvider;
  const AName: string): TLLMProvider;
begin
  Result := TChainLLMProvider.Create(AChain, AName) as TLLMProvider;
end;

end.