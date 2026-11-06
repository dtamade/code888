unit code888.provider.responses;
{**
 * openai_responses 适配器（D28 后补）：OpenAI Responses API（/v1/responses）映射。
 * 自写协议适配，无厂商 SDK；JSON 经 nextpas.core.json；传输只见 ILLMTransport 缝。
 * v1 范围：出站 input/tools/tool_choice/max_output_tokens + temperature；
 * 入站非流式 response.output + 流式 SSE（output_text/reasoning/function_call/
 * completed/incomplete/failed）。流式单引擎 TResponsesStreamMapper：
 * 整包 ParseResponsesSSE 与活流 TResponsesLSSECompletion 共用，
 * 两路逐 delta 等价（对齐 chat K63 / anthropic K64）。
 * 门测：脚本化响应体（无公网）；编解码往返 → StreamDelta。
 * 禁止 uses FPC SysUtils / Classes。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.agent.base,
  nextpas.core.agent.client.openai.responses.encode,
  nextpas.core.base,
  nextpas.core.http.sse,
  nextpas.core.io.intf,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.text,
  nextpas.core.text.builder,
  nextpas.core.text.conv,
  nextpas.core.text.view,
  code888.protocol,
  code888.provider,
  code888.provider.adaptercommon,
  code888.provider.coremapping,
  code888.provider.reqmapping,
  code888.provider.sse,
  code888.provider.transport;

type
  { 流式 function_call 碎片桶（按 item id 聚合 arguments；name/call_id 后到补齐；
    碎片经 Builder 累积，避免逐 chunk 字符串拼接 O(n²)，对齐 chat 适配 P8） }
  TRespToolBucket = record
    ItemId: string;
    CallId: string;
    Name: string;
    ArgsB: IStringBuilder;
    Index: Integer;
    Started: Boolean;
    Ended: Boolean;
  end;
  TRespToolBucketArray = array of TRespToolBucket;

  { 真流式：SSE payload → StreamDelta 单引擎（与 chat/anthropic mapper 同构，
    差异仅协议语义）。
    整包 ParseResponsesSSE 与活流 TResponsesLSSECompletion 共用，
    保证两路逐 delta 等价。
    responses 协议差异（对照 chat）：usage 随 response.completed 原子到达，
    无 include_usage 尾包回填 → 无需扣帧（TakeNext 即产即吐）；
    流尾 = completed/incomplete/failed 或 EOF（无 [DONE]），
    EOF 未见终态时 Finish 合成 frUnknown end（与旧整包语义一致）；
    整包 Result 恒 True（error 帧/bad chunk 均以 sdkError 入列，
    调用方 AccHasSdkError 上浮——旧语义，原样保留，故无 StreamError 面）。
    Handle False = 流中止（failed/error 帧或 chunk json 错 → sdkError 已入列）。
    锚三家：codex/grok-build eventsource_stream 字节流增量、
    opencode chunk 消费，无一家整包缓冲。 }
  TResponsesStreamMapper = class(TSSEDeltaMapperBase)
  private
    FBuckets: TRespToolBucketArray;
    FSawEnd: Boolean;
    FSawTool: Boolean;
    FAll: TStreamDeltaArray;
    FCount: Integer;
    FReported: Integer;
    FStopped: Boolean;    { Handle False 后置位；Finish 只封口不合成 }
    FSealed: Boolean;
    { R927：refusal.delta 累积——与 core 非流/流式同口径：拒答文本只作
      终态信号，不上送为正文；completed 时升级 frContentFilter。 }
    FRefusal: string;
  public
    constructor Create;
    { 喂一个 data payload（JSON 文本）；False = 流应中止 }
    function Handle(const APayload: string): Boolean; override;
    { EOF 收束：合成缺失 end（幂等；中止流只封口） }
    procedure Finish; override;
    { 取走已定稿的下一个 delta；无货返回 False }
    function TakeNext(out Delta: TStreamDelta): Boolean; override;
    { K69 头后中断合成错误帧（transport_error；与另两适配器同码） }
    procedure SynthError(const ACode, AMsg: string); override;
  end;

  { 活流 completion：feeder+reader+mapper 泵（与 anthropic K64 泵同构；
    [DONE] 非 responses 协议尾，仅跳过）。
    语义偏差（已记录）：mid-stream 错误缓冲版走 raise，活流版以 sdkError
    delta 收束后 False——观察者可先收到部分内容再收错误。 }
  TResponsesLSSECompletion = class(TLSSECompletion)
  public
    constructor Create(const AReader: IReader); reintroduce;
  end;

  TResponsesProvider = class(TCompatAdapterBase)
  private
    FSeed: Int64;
    FFrequencyPenalty: Double;
    FPresencePenalty: Double;
    function ResponsesURL: string;
    function BuildOutbound(const Messages: array of TMessage;
      const Tools: array of TToolSpec): TLLMHttpRequest;
    function BuildOutboundEff(const Messages: array of TMessage;
      const Tools: array of TToolSpec;
      const Eff: TCompletionOptions): TLLMHttpRequest;
  protected
    procedure ApplySamplingExtras(const Options: TCompletionOptions); override;
    procedure EmergeSamplingExtras(var Eff: TCompletionOptions); override;
    function ScriptedContentType: string; override;
  public
    constructor Create(const AModel: string = 'gpt-4o-mini');
    procedure SetSeed(ASeed: Int64);
    procedure SetFrequencyPenalty(AVal: Double);
    procedure SetPresencePenalty(AVal: Double);
    function ChatCompletionOpts(const Messages: array of TMessage;
      const Tools: array of TToolSpec;
      const Options: TCompletionOptions): ILLMCompletion; override;
    function GetModels: specialize TArray<TLLMModel>; override;
  end;

{ 出站：TMessage[] → Responses request JSON（R3c 起委托 core 编码单一真相源；
  system 进顶层 instructions；stop/penalties 形参残留但不上送——Responses
  无此线位，两家对照 codex/opencode 亦不发） }
function BuildResponsesRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double = CTempUnset;
  AMaxTokens: Integer = 0): string; overload;
function BuildResponsesRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer;
  const AToolChoice: TToolChoice): string; overload;
function BuildResponsesRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer;
  const AToolChoice: TToolChoice; ATopP: Double;
  const AStop: TStopSequences; ASeed: Int64;
  AFrequencyPenalty, APresencePenalty: Double;
  const AEffort: string = ''): string; overload;
{ 入站非流式：response.output[] → deltas（text/function_call + usage + end） }
function ParseResponsesNonStream(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
{ 入站流式：SSE data 帧 → deltas（output_text/reasoning/function_call/
  completed/incomplete/failed；缺 end 则合成 frUnknown 收尾） }
function ParseResponsesSSE(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
procedure EnsureResponsesRegistered(const AModel: string = 'gpt-4o-mini');

implementation

procedure AccPush(var Acc: TStreamDeltaArray; var N: Integer;
  const D: TStreamDelta);
begin
  if N = Length(Acc) then
    if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
  Acc[N] := D;
  Inc(N);
end;

function FindOrAddBucket(var Buckets: TRespToolBucketArray;
  const AItemId: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Buckets) do
    if Buckets[I].ItemId = AItemId then
      Exit(I);
  Result := Length(Buckets);
  SetLength(Buckets, Result + 1);
  Buckets[Result].ItemId := AItemId;
  Buckets[Result].CallId := '';
  Buckets[Result].Name := '';
  Buckets[Result].ArgsB := MakeStringBuilder(256);
  Buckets[Result].Index := Result;
  Buckets[Result].Started := False;
  Buckets[Result].Ended := False;
end;

procedure EmitStart(var Acc: TStreamDeltaArray; var N: Integer;
  const B: TRespToolBucket);
var
  D: TStreamDelta;
begin
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseStart;
  if B.CallId <> '' then
    D.ToolId := B.CallId
  else
    D.ToolId := B.ItemId;
  D.ToolName := B.Name;
  D.ToolIndex := B.Index;
  AccPush(Acc, N, D);
end;

procedure EmitEnd(var Acc: TStreamDeltaArray; var N: Integer;
  const B: TRespToolBucket);
var
  D: TStreamDelta;
begin
  D := EmptyStreamDelta;
  D.Kind := sdkToolUseEnd;
  if B.CallId <> '' then
    D.ToolId := B.CallId
  else
    D.ToolId := B.ItemId;
  D.ToolName := B.Name;
  D.ToolIndex := B.Index;
  if B.ArgsB.ToString <> '' then
    D.ToolInput := TOwnedJson(B.ArgsB.ToString)
  else
    D.ToolInput := TOwnedJson('{}');
  AccPush(Acc, N, D);
end;

function MapResponsesUsage(const Usage: TJsonValue; out U: TTokenUsage): Boolean;
var
  Details: TJsonValue;
  Cached, Reasoning: Int64;
begin
  Result := False;
  U := EmptyUsage;
  if not Usage.IsObject then
    Exit;
  U.InputTokens := Usage.ObjectGet('input_tokens').AsInt;
  U.OutputTokens := Usage.ObjectGet('output_tokens').AsInt;
  U.TotalTokens := Usage.ObjectGet('total_tokens').AsInt;
  if U.TotalTokens = 0 then
    U.TotalTokens := U.InputTokens + U.OutputTokens;
  { 明细对齐 chat 适配（缺失保持 0，不臆造）：input_token_details.cached_tokens、
    output_token_details.reasoning_tokens；仅流式路径使用，非流式走桥 }
  if Usage.ObjectHas('input_token_details') then
  begin
    Details := Usage.ObjectGet('input_token_details');
    if Details.IsObject and Details.ObjectHas('cached_tokens') then
    begin
      Cached := Details.ObjectGet('cached_tokens').AsInt;
      U.CacheReadInputTokens := Cached;
      if U.InputTokens >= Cached then
        U.NonCachedInputTokens := U.InputTokens - Cached
      else
        U.NonCachedInputTokens := 0;
    end;
  end;
  if Usage.ObjectHas('output_token_details') then
  begin
    Details := Usage.ObjectGet('output_token_details');
    if Details.IsObject and Details.ObjectHas('reasoning_tokens') then
    begin
      Reasoning := Details.ObjectGet('reasoning_tokens').AsInt;
      U.ReasoningTokens := Reasoning;
    end;
  end;
  Result := True;
end;

function BuildResponsesRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer;
  const AToolChoice: TToolChoice): string;
begin
  Result := BuildResponsesRequestJSON(Messages, Tools, AModel, AStream,
    ATemperature, AMaxTokens, AToolChoice, CTopPUnset, nil,
    CSeedUnset, CPenaltyUnset, CPenaltyUnset);
end;

function BuildResponsesRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer;
  const AToolChoice: TToolChoice; ATopP: Double;
  const AStop: TStopSequences; ASeed: Int64;
  AFrequencyPenalty, APresencePenalty: Double;
  const AEffort: string): string;
var
  Req: nextpas.core.agent.base.TCompletionRequest;
begin
  { R3c：域模型经 reqmapping 译为 core 请求记录，JSON 装配归 core 编码器；
    AStop/penalties 残留（TCompletionOptions 共用签名），本家无此线位不上送 }
  Req := NewResponsesCoreRequest(Messages, Tools, AModel, ATemperature,
    ATopP, AMaxTokens, ASeed, AToolChoice);
  { T-23：effort 与 chat 同口径透传（core 编码器枚举命中走枚举，
    自定义档位原串上送） }
  if AEffort <> '' then
    Req := Req.WithReasoningEffortRaw(AEffort);
  Result := nextpas.core.agent.client.openai.responses.encode.EncodeResponsesRequest(
    Req, AStream);
end;

function BuildResponsesRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double;
  AMaxTokens: Integer): string;
begin
  Result := BuildResponsesRequestJSON(Messages, Tools, AModel, AStream,
    ATemperature, AMaxTokens, UnsetToolChoice);
end;

{ 非流式 output 项 → deltas；返回 True=解析成功（Acc 可能含 sdkError 帧：
  调用方经 AccHasSdkError 转终态错，与 chat 适配同语义） }
function ParseResponsesNonStream(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
var
  Doc: IJsonDocument;
  Root, E: TJsonValue;
  D: TStreamDelta;
begin
  Result := False;
  Acc := nil;
  Err := '';
  Doc := JsonParse(Body);
  if Doc.HasError then
  begin
    Err := 'responses: bad response json';
    Exit;
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    Err := 'responses: response must be an object';
    Exit;
  end;
  if Root.ObjectHas('error') then
  begin
    E := Root.ObjectGet('error');
    D := EmptyStreamDelta;
    D.Kind := sdkError;
    D.ErrorCode := 'responses_error';
    if E.IsStr then
      D.ErrorMessage := ViewToStr(E.AsStr)
    else if E.IsObject then
    begin
      D.ErrorMessage := ViewToStr(E.ObjectGet('message').AsStr);
      if D.ErrorMessage = '' then
        D.ErrorMessage := ViewToStr(E.ObjectGet('code').AsStr);
    end;
    if D.ErrorMessage = '' then
      D.ErrorMessage := 'responses error';
    D.Done := True;
    SetLength(Acc, 1);
    Acc[0] := D;
    Err := D.ErrorMessage;
    Result := True;
    Exit;
  end;
  { 成功体：core 编解码单一真相源（R3b），经桥转 delta }
  Result := CoreDecodeResponsesNonStream(Body, Acc, Err);
end;

constructor TResponsesStreamMapper.Create;
begin
  inherited Create;
  FBuckets := nil;
  FSawEnd := False;
  FSawTool := False;
  FAll := nil;
  FCount := 0;
  FReported := 0;
  FStopped := False;
  FSealed := False;
  FRefusal := '';
end;

function TResponsesStreamMapper.Handle(const APayload: string): Boolean;
var
  Doc: IJsonDocument;
  Root, Item, Usage, Rsp, E: TJsonValue;
  Typ, Frag, Id, Nm, Cid, Rev: string;
  BIdx: Integer;
  D: TStreamDelta;
begin
  Result := False;
  if FSawEnd or FStopped then
    Exit(True); { 终态后残余帧忽略（整包版 Break 等价） }
  Doc := JsonParse(APayload);
  if Doc.HasError then
  begin
    D := EmptyStreamDelta;
    D.Kind := sdkError;
    D.ErrorCode := 'responses_error';
    D.ErrorMessage := 'responses: bad stream json';
    D.Done := True;
    AccPush(FAll, FCount, D);
    FStopped := True;
    FSawEnd := True;
    Exit;
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    D := EmptyStreamDelta;
    D.Kind := sdkError;
    D.ErrorCode := 'responses_error';
    D.ErrorMessage := 'responses: stream payload must be an object';
    D.Done := True;
    AccPush(FAll, FCount, D);
    FStopped := True;
    FSawEnd := True;
    Exit;
  end;
  Typ := ViewToStr(Root.ObjectGet('type').AsStr);
  { R927：拒答分片只累积，不产出正文（core 同口径；grok/codex 同语义）。 }
  if Typ = 'response.refusal.delta' then
  begin
    Frag := ViewToStr(Root.ObjectGet('delta').AsStr);
    if Frag <> '' then
      FRefusal := FRefusal + Frag;
  end
  else if Typ = 'response.output_text.delta' then
  begin
    Frag := ViewToStr(Root.ObjectGet('delta').AsStr);
    if Frag <> '' then
    begin
      D := EmptyStreamDelta;
      D.Kind := sdkTextDelta;
      D.Text := Frag;
      AccPush(FAll, FCount, D);
    end;
  end
  else if Typ = 'response.reasoning_summary_text.delta' then
  begin
    Frag := ViewToStr(Root.ObjectGet('delta').AsStr);
    if Frag <> '' then
    begin
      D := EmptyStreamDelta;
      D.Kind := sdkThinkingDelta;
      D.Text := Frag;
      AccPush(FAll, FCount, D);
    end;
  end
  else if Typ = 'response.output_item.added' then
  begin
    Item := Root.ObjectGet('item');
    if Item.IsObject and
       (ViewToStr(Item.ObjectGet('type').AsStr) = 'function_call') then
    begin
      Id := ViewToStr(Item.ObjectGet('id').AsStr);
      if Id = '' then
        Id := ViewToStr(Item.ObjectGet('call_id').AsStr);
      if Id <> '' then
      begin
        BIdx := FindOrAddBucket(FBuckets, Id);
        Cid := ViewToStr(Item.ObjectGet('call_id').AsStr);
        if Cid <> '' then
          FBuckets[BIdx].CallId := Cid;
        Nm := ViewToStr(Item.ObjectGet('name').AsStr);
        if Nm <> '' then
          FBuckets[BIdx].Name := Nm;
        if not FBuckets[BIdx].Started then
        begin
          FBuckets[BIdx].Started := True;
          EmitStart(FAll, FCount, FBuckets[BIdx]);
        end;
      end;
    end;
  end
  else if Typ = 'response.function_call_arguments.delta' then
  begin
    Id := ViewToStr(Root.ObjectGet('item_id').AsStr);
    Frag := ViewToStr(Root.ObjectGet('delta').AsStr);
    if (Id <> '') and (Frag <> '') then
    begin
      BIdx := FindOrAddBucket(FBuckets, Id);
      if not FBuckets[BIdx].Started then
      begin
        FBuckets[BIdx].Started := True;
        EmitStart(FAll, FCount, FBuckets[BIdx]);
      end;
      FBuckets[BIdx].ArgsB.AppendStr(Frag);
      D := EmptyStreamDelta;
      D.Kind := sdkToolUseDelta;
      if FBuckets[BIdx].CallId <> '' then
        D.ToolId := FBuckets[BIdx].CallId
      else
        D.ToolId := FBuckets[BIdx].ItemId;
      D.ToolName := FBuckets[BIdx].Name;
      D.ToolIndex := FBuckets[BIdx].Index;
      D.ToolArgsFrag := Frag;
      AccPush(FAll, FCount, D);
    end;
  end
  else if Typ = 'response.output_item.done' then
  begin
    Item := Root.ObjectGet('item');
    if Item.IsObject and
       (ViewToStr(Item.ObjectGet('type').AsStr) = 'function_call') then
    begin
      Id := ViewToStr(Item.ObjectGet('id').AsStr);
      if Id = '' then
        Id := ViewToStr(Item.ObjectGet('call_id').AsStr);
      if Id <> '' then
      begin
        BIdx := FindOrAddBucket(FBuckets, Id);
        Cid := ViewToStr(Item.ObjectGet('call_id').AsStr);
        if Cid <> '' then
          FBuckets[BIdx].CallId := Cid;
        Nm := ViewToStr(Item.ObjectGet('name').AsStr);
        if Nm <> '' then
          FBuckets[BIdx].Name := Nm;
        Frag := ViewToStr(Item.ObjectGet('arguments').AsStr);
        if (Frag <> '') and (FBuckets[BIdx].ArgsB.ToString = '') then
        begin
          FBuckets[BIdx].ArgsB.AppendStr(Frag);
          D := EmptyStreamDelta;
          D.Kind := sdkToolUseDelta;
          if FBuckets[BIdx].CallId <> '' then
            D.ToolId := FBuckets[BIdx].CallId
          else
            D.ToolId := FBuckets[BIdx].ItemId;
          D.ToolName := FBuckets[BIdx].Name;
          D.ToolIndex := FBuckets[BIdx].Index;
          D.ToolArgsFrag := Frag;
          AccPush(FAll, FCount, D);
        end;
        if not FBuckets[BIdx].Started then
        begin
          { done 直达（无 added/delta 前序）也先有 start：start/end 配对不变量 }
          FBuckets[BIdx].Started := True;
          EmitStart(FAll, FCount, FBuckets[BIdx]);
        end;
        if not FBuckets[BIdx].Ended then
        begin
          FBuckets[BIdx].Ended := True;
          FSawTool := True;
          EmitEnd(FAll, FCount, FBuckets[BIdx]);
        end;
      end;
    end;
  end
  else if (Typ = 'response.completed') or (Typ = 'response.incomplete') then
  begin
    Rsp := Root.ObjectGet('response');
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    if Typ = 'response.incomplete' then
    begin
      { R927：incomplete_details.reason=content_filter 是审核截断，不是
        输出上限（grok responses.rs 明确 moderation cut 不得当 Length，
        否则 tool 截断文面会误导模型「拆小重发被过滤内容」）。 }
      Rev := '';
      if Rsp.IsObject then
        Rev := ViewToStr(Rsp.ObjectGet('incomplete_details')
          .ObjectGet('reason').AsStr);
      if Rev = TURN_CONTENT_FILTER_REASON then
        D.FinishReason := frContentFilter
      else
        D.FinishReason := frLength;
    end
    else if FSawTool then
      D.FinishReason := frToolCalls
    else if FRefusal <> '' then
      D.FinishReason := frContentFilter
    else
      D.FinishReason := frStop;
    D.Done := True;
    if Rsp.IsObject then
    begin
      Usage := Rsp.ObjectGet('usage');
      if MapResponsesUsage(Usage, D.Usage) then
        D.HasUsage := True;
    end;
    AccPush(FAll, FCount, D);
    FSawEnd := True;
  end
  else if (Typ = 'response.failed') or (Typ = 'response.error') then
  begin
    if Typ = 'response.failed' then
    begin
      Rsp := Root.ObjectGet('response');
      if Rsp.IsObject then
        E := Rsp.ObjectGet('error')
      else
        E := Root;
    end
    else
      E := Root.ObjectGet('error');
    D := EmptyStreamDelta;
    D.Kind := sdkError;
    D.ErrorCode := 'responses_error';
    if E.IsObject then
    begin
      Frag := ViewToStr(E.ObjectGet('message').AsStr);
      if Frag <> '' then
        D.ErrorMessage := Frag
      else
        D.ErrorMessage := 'responses failed';
    end
    else if E.IsStr then
      D.ErrorMessage := ViewToStr(E.AsStr)
    else
      D.ErrorMessage := 'responses failed';
    D.Done := True;
    AccPush(FAll, FCount, D);
    FSawEnd := True;
    FStopped := True;
    Exit;
  end;
  { response.created 等其余事件忽略（无 delta 语义） }
  Result := True;
end;

procedure TResponsesStreamMapper.SynthError(const ACode, AMsg: string);
var
  D: TStreamDelta;
begin
  D := EmptyStreamDelta;
  D.Kind := sdkError;
  D.ErrorCode := ACode;
  if D.ErrorCode = '' then
    D.ErrorCode := 'responses_error';
  D.ErrorMessage := AMsg;
  D.Done := True;
  AccPush(FAll, FCount, D);
  FStopped := True;
  FSawEnd := True;
end;

procedure TResponsesStreamMapper.Finish;
var
  D: TStreamDelta;
begin
  if FSealed then
    Exit;
  FSealed := True;
  if FStopped then
    Exit; { 中止流不合成 end，与整包版 error 帧 Exit 语义对齐 }
  if not FSawEnd then
  begin
    { 未见终态即 EOF：合成收尾（截断流诚实呈现，不断连） }
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frUnknown;
    D.Done := True;
    AccPush(FAll, FCount, D);
    FSawEnd := True;
  end;
end;

function TResponsesStreamMapper.TakeNext(out Delta: TStreamDelta): Boolean;
begin
  { usage 随 completed 原子到达、无尾包回填 → 即产即吐，无需扣帧 }
  if FReported < FCount then
  begin
    Delta := FAll[FReported];
    Inc(FReported);
    Result := True;
  end
  else
  begin
    Delta := EmptyStreamDelta;
    Result := False;
  end;
end;

constructor TResponsesLSSECompletion.Create(const AReader: IReader);
var
  M: TResponsesStreamMapper;
begin
  M := TResponsesStreamMapper.Create;
  inherited Create(AReader, M, sseDoneSkip);
end;

function ParseResponsesSSE(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
var
  M: TResponsesStreamMapper;
  Payloads: TSSEDataArray;
  I, N: Integer;
  D: TStreamDelta;
begin
  { 整包路径委托同一 mapper 引擎（与活流逐 delta 等价）。
    旧语义原样保留：Result 恒 True（error 帧/bad chunk 均以 sdkError
    入列，调用方 AccHasSdkError 上浮）；未见终态合成 frUnknown end。 }
  M := TResponsesStreamMapper.Create;
  Payloads := ParseSSEDataPayloads(Body);
  Result := True;
  for I := 0 to High(Payloads) do
    if not M.Handle(Payloads[I]) then
      Break;
  M.Finish;
  Err := '';
  N := 0;
  SetLength(Acc, 0);
  while M.TakeNext(D) do
    AccPush(Acc, N, D);
  SetLength(Acc, N);
  M.Free;
end;

constructor TResponsesProvider.Create(const AModel: string);
begin
  inherited Create;
  InitAssembly(AModel, 'https://api.openai.com/v1', 0);
  FSeed := CSeedUnset;
  FFrequencyPenalty := CPenaltyUnset;
  FPresencePenalty := CPenaltyUnset;
end;

procedure TResponsesProvider.ApplySamplingExtras(
  const Options: TCompletionOptions);
begin
  FSeed := Options.Seed;
  FFrequencyPenalty := Options.FrequencyPenalty;
  FPresencePenalty := Options.PresencePenalty;
end;

procedure TResponsesProvider.EmergeSamplingExtras(var Eff: TCompletionOptions);
begin
  if not SeedIsSet(Eff.Seed) then
    Eff.Seed := FSeed;
  if not PenaltyIsSet(Eff.FrequencyPenalty) then
    Eff.FrequencyPenalty := FFrequencyPenalty;
  if not PenaltyIsSet(Eff.PresencePenalty) then
    Eff.PresencePenalty := FPresencePenalty;
end;

function TResponsesProvider.ScriptedContentType: string;
begin
  Result := 'application/json';
end;

procedure TResponsesProvider.SetSeed(ASeed: Int64);
begin
  FSeed := ASeed;
end;

procedure TResponsesProvider.SetFrequencyPenalty(AVal: Double);
begin
  FFrequencyPenalty := AVal;
end;

procedure TResponsesProvider.SetPresencePenalty(AVal: Double);
begin
  FPresencePenalty := AVal;
end;

function TResponsesProvider.ResponsesURL: string;
begin
  Result := JoinProviderBaseURL(FBaseURL, 'https://api.openai.com/v1',
    '/responses');
end;

function TResponsesProvider.BuildOutbound(const Messages: array of TMessage;
  const Tools: array of TToolSpec): TLLMHttpRequest;
begin
  { 旧入口保留作薄转发：实例组装默认成 Eff 后走 Eff 版（防未知外部调用者） }
  Result := BuildOutboundEff(Messages, Tools,
    EffectiveOptions(DefaultCompletionOptions));
end;

function TResponsesProvider.BuildOutboundEff(const Messages: array of TMessage;
  const Tools: array of TToolSpec;
  const Eff: TCompletionOptions): TLLMHttpRequest;
begin
  Result := EmptyLLMRequest;
  Result.Method := 'POST';
  Result.URL := ResponsesURL;
  Result.ContentType := 'application/json';
  Result.Body := BuildResponsesRequestJSON(Messages, Tools, Eff.Model, FStream,
    Eff.Temperature, Eff.MaxTokens, Eff.ToolChoice, Eff.TopP, Eff.Stop,
    Eff.Seed, Eff.FrequencyPenalty, Eff.PresencePenalty,
    Eff.ReasoningEffort);
  RecordLastRequest(Result, Result.Body);
  if FAPIKey <> '' then
    AppendLLMHeader(Result.Headers, 'Authorization', 'Bearer ' + FAPIKey);
  AppendLLMHeader(Result.Headers, 'Content-Type', 'application/json');
end;

function TResponsesProvider.ChatCompletionOpts(const Messages: array of TMessage;
  const Tools: array of TToolSpec;
  const Options: TCompletionOptions): ILLMCompletion;
var
  Acc: TStreamDeltaArray;
  Err, ECode, EMsg: string;
  Ok: Boolean;
  Req: TLLMHttpRequest;
  Resp: TLLMHttpResponse;
  Eff: TCompletionOptions;
  RetryMs: Int64;
  ST: ILLMStreamTransport;
  StStatus: Integer;
  StReader: IReader;
  LAuthRefreshed: Boolean; { B8 整包 401 单次守卫（共享 AuthRefreshOnce） }
begin
  if FTransport = nil then
    raise ELLMError.CreateEx(lecTransport,
      'openai_responses: no transport; SetTransport or SetScriptedResponse');
  Eff := EffectiveOptions(Options);
  Req := BuildOutboundEff(Messages, Tools, Eff);
  RecordLastRequest(Req, Req.Body);
  { 活流 OpenSSE 直通（对齐 chat K63 / anthropic K64）：transport 挂
    ILLMStreamTransport 且开流 → 活读泵，不经整包缓冲。Scripted/Mock
    不挂该缝，自然落回缓冲路径（既有门测零回归）。
    K70/B8 共享重试泵：头前有界重试 + 401 单次刷新就地补头；
    头后中断走 K69 sdkError 语义。responses 协议差异（usage 原子到达
    无扣帧、终态 completed/incomplete/failed）在 mapper 内保留。 }
  if FStream and (FTransport.QueryInterface(ILLMStreamTransport, ST) = 0) then
  begin
    OpenStreamWithRetry(ST, Req, FAPIKey, FKeyEnvName,
      FMaxStreamRetries, FStreamRetryBaseMs, True, StStatus, StReader);
    RecordLastRequest(Req, Req.Body);
    Result := TResponsesLSSECompletion.Create(StReader);
    Exit;
  end;
  Resp := FTransport.RoundTrip(Req);
  if Resp.Status = 401 then
  begin
    { B8 整包 401 共享守卫：刷新出新 key → 重建请求再打一次（单次） }
    LAuthRefreshed := False;
    if AuthRefreshOnce(LAuthRefreshed, FKeyEnvName, FAPIKey) then
    begin
      Req := BuildOutboundEff(Messages, Tools, Eff);
      RecordLastRequest(Req, Req.Body);
      Resp := FTransport.RoundTrip(Req);
    end;
  end;
  if Resp.Status <> 200 then
  begin
    RetryMs := ParseRetryAfterMs(Resp.Headers);
    RaiseStatusError(Resp.Status, Resp.Body, RetryMs);
  end;
  if FStream then
    Ok := ParseResponsesSSE(Resp.Body, Acc, Err)
  else
    Ok := ParseResponsesNonStream(Resp.Body, Acc, Err);
  if not Ok then
    raise ELLMError.CreateEx(lecProtocolMalformed, Err);
  if AccHasSdkError(Acc, ECode, EMsg) then
    raise ELLMError.CreateEx(lecProtocolMalformed, EMsg);
  Result := TBufferedCompletion.Create(Acc);
end;

function TResponsesProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0].Id := FModel;
  Result[0].DisplayName := 'OpenAI Responses: ' + FModel;
end;

procedure EnsureResponsesRegistered(const AModel: string);
var
  P: TLLMProvider;
begin
  if ProviderRegistered('openai_responses') then
    Exit;
  P := TResponsesProvider.Create(AModel);
  RegisterProvider('openai_responses', P);
end;

end.
