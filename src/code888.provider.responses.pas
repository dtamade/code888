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
  nextpas.core.base,
  nextpas.core.http.sse,
  nextpas.core.io.intf,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.value,
  nextpas.core.text,
  nextpas.core.text.builder,
  nextpas.core.text.conv,
  nextpas.core.text.view,
  code888.protocol,
  code888.provider,
  code888.provider.adaptercommon,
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
  TResponsesStreamMapper = class
  private
    FBuckets: TRespToolBucketArray;
    FSawEnd: Boolean;
    FSawTool: Boolean;
    FAll: TStreamDeltaArray;
    FCount: Integer;
    FReported: Integer;
    FStopped: Boolean;    { Handle False 后置位；Finish 只封口不合成 }
    FSealed: Boolean;
    { K69 头后中断合成错误帧（transport_error；与另两适配器同码） }
    procedure SynthError(const ACode, AMsg: string);
  public
    constructor Create;
    { 喂一个 data payload（JSON 文本）；False = 流应中止 }
    function Handle(const APayload: string): Boolean;
    { EOF 收束：合成缺失 end（幂等；中止流只封口） }
    procedure Finish;
    { 取走已定稿的下一个 delta；无货返回 False }
    function TakeNext(out Delta: TStreamDelta): Boolean;
  end;

  { 活流 completion：feeder+reader+mapper 泵（与 anthropic K64 泵同构；
    [DONE] 非 responses 协议尾，仅跳过）。
    语义偏差（已记录）：mid-stream 错误缓冲版走 raise，活流版以 sdkError
    delta 收束后 False——观察者可先收到部分内容再收错误。 }
  TResponsesLSSECompletion = class(TInterfacedObject, ILLMCompletion)
  private
    FReader: IReader;
    FFeeder: TSSEFeeder;
    FMapper: TResponsesStreamMapper;
    FFinished: Boolean;
    FCancelled: Boolean;
    FCancelEmitted: Boolean;
    { K69：头后中断探测面（nil = reader 无装饰 → 干净 EOF 优雅语义） }
    FErrorAware: ISSEErrorAware;
    procedure FeedEvents(const Evs: TSSEventArray);
  public
    constructor Create(const AReader: IReader);
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
  end;

  TResponsesProvider = class(TInterfacedObject, TLLMProvider)
  private
    FAPIKey: string;
    { B8：key 来源 env 名（装配层写入；空 = 无刷新源） }
    FKeyEnvName: string;
    FBaseURL: string;
    FModel: string;
    FStream: Boolean;
    FTemperature: Double;
    FMaxTokens: Integer;
    FToolChoice: TToolChoice;
    FTopP: Double;
    FStop: TStopSequences;
    FSeed: Int64;
    FFrequencyPenalty: Double;
    FPresencePenalty: Double;
    FTransport: ILLMTransport;
    FLastRequestJSON: string;
    FLastRequest: TLLMHttpRequest;
    function ResponsesURL: string;
    function BuildOutbound(const Messages: array of TMessage;
      const Tools: array of TToolSpec): TLLMHttpRequest;
    { B8：终态错误单源抛出（401 点名 key env） }
    procedure RaiseStatusError(AStatus: Integer; const ABody: string;
      AHintMs: Int64);
  public
    constructor Create(const AModel: string = 'gpt-4o-mini');
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    procedure SetModel(const AModel: string);
    procedure SetStream(AStream: Boolean);
    procedure SetTemperature(ATemp: Double);
    procedure SetMaxTokens(AMax: Integer);
    procedure SetToolChoice(const AChoice: TToolChoice);
    procedure SetTopP(ATopP: Double);
    procedure SetStop(const AStop: TStopSequences);
    procedure SetSeed(ASeed: Int64);
    procedure SetFrequencyPenalty(AVal: Double);
    procedure SetPresencePenalty(AVal: Double);
    procedure SetCompletionOptions(const Options: TCompletionOptions);
    function EffectiveOptions(const Options: TCompletionOptions): TCompletionOptions;
    procedure SetTransport(const ATransport: ILLMTransport);
    { 便利：安装 TScriptedLLMTransport（仍走 RoundTrip，非旁路） }
    procedure SetScriptedResponse(AStatus: Integer; const ABody: string);
    procedure ClearScriptedResponse;
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function ChatCompletionOpts(const Messages: array of TMessage;
      const Tools: array of TToolSpec;
      const Options: TCompletionOptions): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    property LastRequestJSON: string read FLastRequestJSON;
    property LastRequest: TLLMHttpRequest read FLastRequest;
    property BaseURL: string read FBaseURL;
    property Model: string read FModel;
    property Transport: ILLMTransport read FTransport;
  end;

{ 出站：TMessage[] → Responses request JSON（input + tools + tool_choice；
  system 进 role=system 输入项；工具调用/结果分别落 function_call /
  function_call_output 输入项） }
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
  AFrequencyPenalty, APresencePenalty: Double): string; overload;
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
    output_token_details.reasoning_tokens }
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

{ tool_choice：unset 省略；auto/none/required 字面；named → {type:function,name} }
procedure WriteResponsesToolChoice(B: IJsonBuilder; const AChoice: TToolChoice);
begin
  if not ToolChoiceIsSet(AChoice) then
    Exit;
  B.Key('tool_choice');
  case AChoice.Kind of
    tckAuto: B.Str('auto');
    tckNone: B.Str('none');
    tckRequired: B.Str('required');
    tckNamed:
      begin
        B.BeginObject;
        B.Key('type'); B.Str('function');
        B.Key('name'); B.Str(AChoice.Name);
        B.EndObject;
      end;
  else
    { tckUnset 已排除 }
  end;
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
  AFrequencyPenalty, APresencePenalty: Double): string;
var
  B: IJsonBuilder;
  I, J: Integer;
  Text, Args, Think: string;
  LMime, LB64: string;
begin
  B := JsonBuilder(1024);
  B.BeginObject;
  B.Key('model'); B.Str(AModel);
  B.Key('stream'); B.Bool(AStream);
  if TemperatureIsSet(ATemperature) then
  begin
    B.Key('temperature'); B.Float(ATemperature);
  end;
  if AMaxTokens > 0 then
  begin
    B.Key('max_output_tokens'); B.Int(AMaxTokens);
  end;
  if TopPIsSet(ATopP) then
  begin
    B.Key('top_p'); B.Float(ATopP);
  end;
  if Length(AStop) > 0 then
  begin
    B.Key('stop');
    B.BeginArray;
    for I := 0 to High(AStop) do
      B.Str(AStop[I]);
    B.EndArray;
  end;
  if SeedIsSet(ASeed) then
  begin
    B.Key('seed'); B.Int(ASeed);
  end;
  if PenaltyIsSet(AFrequencyPenalty) then
  begin
    B.Key('frequency_penalty'); B.Float(AFrequencyPenalty);
  end;
  if PenaltyIsSet(APresencePenalty) then
  begin
    B.Key('presence_penalty'); B.Float(APresencePenalty);
  end;
  WriteResponsesToolChoice(B, AToolChoice);
  B.Key('input');
  B.BeginArray;
  for I := 0 to High(Messages) do
  begin
    case Messages[I].Role of
      mrSystem:
        begin
          Text := MessageTextContent(Messages[I]);
          if Text = '' then
            Continue;
          B.BeginObject;
          B.Key('role'); B.Str('system');
          B.Key('content');
          B.BeginArray;
          B.BeginObject;
          B.Key('type'); B.Str('input_text');
          B.Key('text'); B.Str(Text);
          B.EndObject;
          B.EndArray;
          B.EndObject;
        end;
      mrTool:
        begin
          { tool 结果 → function_call_output（逐 result 一项） }
          for J := 0 to High(Messages[I].Parts) do
            if Messages[I].Parts[J].Kind = pkToolResult then
            begin
              B.BeginObject;
              B.Key('type'); B.Str('function_call_output');
              B.Key('call_id'); B.Str(Messages[I].Parts[J].ToolResult.Id);
              B.Key('output');
              B.Str(ToolResultText(Messages[I].Parts[J].ToolResult));
              B.EndObject;
            end;
        end;
      mrAssistant:
        begin
          { 文本历史 → assistant output_text；thinking 随文（Responses 无
            reasoning_content 输入位，文本合并不断轮次） }
          Text := MessageTextContent(Messages[I]);
          Think := '';
          for J := 0 to High(Messages[I].Parts) do
            if Messages[I].Parts[J].Kind = pkThinking then
            begin
              if Think <> '' then
                Think := Think + #10;
              Think := Think + Messages[I].Parts[J].Text;
            end;
          if Think <> '' then
          begin
            if Text <> '' then
              Text := Think + #10 + Text
            else
              Text := Think;
          end;
          if Text <> '' then
          begin
            B.BeginObject;
            B.Key('role'); B.Str('assistant');
            B.Key('content');
            B.BeginArray;
            B.BeginObject;
            B.Key('type'); B.Str('output_text');
            B.Key('text'); B.Str(Text);
            B.EndObject;
            B.EndArray;
            B.EndObject;
          end;
          { 工具调用 → function_call 输入项（原生 wire，非纯文本糊弄） }
          for J := 0 to High(Messages[I].Parts) do
            if Messages[I].Parts[J].Kind = pkToolUse then
            begin
              Args := string(Messages[I].Parts[J].ToolUse.Input);
              if Args = '' then
                Args := '{}';
              B.BeginObject;
              B.Key('type'); B.Str('function_call');
              B.Key('call_id'); B.Str(Messages[I].Parts[J].ToolUse.Id);
              B.Key('name'); B.Str(Messages[I].Parts[J].ToolUse.Name);
              B.Key('arguments'); B.Str(Args);
              B.EndObject;
            end;
        end;
    else
      { mrUser：文本 input_text；可编码图片升级 input_image（保序） }
      if MessageHasEncodableImage(Messages[I]) then
      begin
        B.BeginObject;
        B.Key('role'); B.Str('user');
        B.Key('content');
        B.BeginArray;
        for J := 0 to High(Messages[I].Parts) do
        begin
          if Messages[I].Parts[J].Kind = pkText then
          begin
            Text := Messages[I].Parts[J].Text;
            if Text <> '' then
            begin
              B.BeginObject;
              B.Key('type'); B.Str('input_text');
              B.Key('text'); B.Str(Text);
              B.EndObject;
            end;
          end
          else if (Messages[I].Parts[J].Kind = pkImage) and
                  SplitImageDataUri(Messages[I].Parts[J].ImageRef, LMime, LB64) then
          begin
            B.BeginObject;
            B.Key('type'); B.Str('input_image');
            B.Key('image_url'); B.Str(Messages[I].Parts[J].ImageRef);
            B.EndObject;
          end;
        end;
        B.EndArray;
        B.EndObject;
      end
      else
      begin
        Text := MessageTextContent(Messages[I]);
        if Text = '' then
          Continue;
        B.BeginObject;
        B.Key('role'); B.Str('user');
        B.Key('content');
        B.BeginArray;
        B.BeginObject;
        B.Key('type'); B.Str('input_text');
        B.Key('text'); B.Str(Text);
        B.EndObject;
        B.EndArray;
        B.EndObject;
      end;
    end;
  end;
  B.EndArray;
  if Length(Tools) > 0 then
  begin
    B.Key('tools');
    B.BeginArray;
    for I := 0 to High(Tools) do
    begin
      B.BeginObject;
      B.Key('type'); B.Str('function');
      B.Key('name'); B.Str(Tools[I].Name);
      if Tools[I].Description <> '' then
      begin
        B.Key('description'); B.Str(Tools[I].Description);
      end;
      if string(Tools[I].Input) <> '' then
      begin
        B.Key('parameters'); B.RawJson(string(Tools[I].Input));
      end
      else
      begin
        B.Key('parameters'); B.RawJson('{}');
      end;
      B.EndObject;
    end;
    B.EndArray;
  end;
  B.EndObject;
  Result := B.ToString;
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
  Root, Out, Item, Content, Part, Usage, E: TJsonValue;
  I, J, N: Integer;
  D: TStreamDelta;
  Kind, Txt: string;
  SawTool: Boolean;
begin
  Result := False;
  Acc := nil;
  Err := '';
  N := 0;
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
    AccPush(Acc, N, D);
    SetLength(Acc, N);
    Result := True;
    Exit;
  end;
  SawTool := False;
  Out := Root.ObjectGet('output');
  if Out.IsArray then
  begin
    for I := 0 to Integer(Out.ArrayLen) - 1 do
    begin
      Item := Out.ArrayGet(UInt32(I));
      if not Item.IsObject then
        Continue;
      Kind := ViewToStr(Item.ObjectGet('type').AsStr);
      if Kind = 'message' then
      begin
        Content := Item.ObjectGet('content');
        if not Content.IsArray then
          Continue;
        for J := 0 to Integer(Content.ArrayLen) - 1 do
        begin
          Part := Content.ArrayGet(UInt32(J));
          if not Part.IsObject then
            Continue;
          Txt := '';
          if ViewToStr(Part.ObjectGet('type').AsStr) = 'output_text' then
            Txt := ViewToStr(Part.ObjectGet('text').AsStr)
          else if ViewToStr(Part.ObjectGet('type').AsStr) = 'refusal' then
            Txt := ViewToStr(Part.ObjectGet('refusal').AsStr);
          if Txt = '' then
            Continue;
          D := EmptyStreamDelta;
          D.Kind := sdkTextDelta;
          D.Text := Txt;
          AccPush(Acc, N, D);
        end;
      end
      else if Kind = 'function_call' then
      begin
        SawTool := True;
        D := EmptyStreamDelta;
        D.Kind := sdkToolUseStart;
        D.ToolId := ViewToStr(Item.ObjectGet('call_id').AsStr);
        D.ToolName := ViewToStr(Item.ObjectGet('name').AsStr);
        D.ToolIndex := I;
        AccPush(Acc, N, D);
        Txt := ViewToStr(Item.ObjectGet('arguments').AsStr);
        if Txt <> '' then
        begin
          D := EmptyStreamDelta;
          D.Kind := sdkToolUseDelta;
          D.ToolId := ViewToStr(Item.ObjectGet('call_id').AsStr);
          D.ToolName := ViewToStr(Item.ObjectGet('name').AsStr);
          D.ToolIndex := I;
          D.ToolArgsFrag := Txt;
          AccPush(Acc, N, D);
        end;
        D := EmptyStreamDelta;
        D.Kind := sdkToolUseEnd;
        D.ToolId := ViewToStr(Item.ObjectGet('call_id').AsStr);
        D.ToolName := ViewToStr(Item.ObjectGet('name').AsStr);
        D.ToolIndex := I;
        if Txt <> '' then
          D.ToolInput := TOwnedJson(Txt)
        else
          D.ToolInput := TOwnedJson('{}');
        AccPush(Acc, N, D);
      end;
    end;
  end;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  if SawTool then
    D.FinishReason := frToolCalls
  else
    D.FinishReason := frStop;
  D.Done := True;
  Usage := Root.ObjectGet('usage');
  if MapResponsesUsage(Usage, D.Usage) then
    D.HasUsage := True;
  AccPush(Acc, N, D);
  SetLength(Acc, N);
  Result := True;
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
end;

function TResponsesStreamMapper.Handle(const APayload: string): Boolean;
var
  Doc: IJsonDocument;
  Root, Item, Usage, Rsp, E: TJsonValue;
  Typ, Frag, Id, Nm, Cid: string;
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
  if Typ = 'response.output_text.delta' then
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
      D.FinishReason := frLength
    else if FSawTool then
      D.FinishReason := frToolCalls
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
begin
  inherited Create;
  FReader := AReader;
  FFeeder := TSSEFeeder.Create;
  FMapper := TResponsesStreamMapper.Create;
  FFinished := False;
  FCancelled := False;
  FCancelEmitted := False;
  { K69：能力探测——装饰 reader 才有头后中断语义 }
  if AReader.QueryInterface(ISSEErrorAware, FErrorAware) <> 0 then
    FErrorAware := nil;
end;

procedure TResponsesLSSECompletion.FeedEvents(const Evs: TSSEventArray);
var
  I: Integer;
begin
  for I := 0 to High(Evs) do
  begin
    { 防御一致：[DONE] 非 responses 协议尾（尾=completed/EOF），仅跳过 }
    if IsSSEDonePayload(Evs[I].Data) then
      Continue;
    if not FMapper.Handle(Evs[I].Data) then
    begin
      FFinished := True; { 错误帧/json 错：sdkError 已入列，停止读 }
      Break;
    end;
  end;
end;

function TResponsesLSSECompletion.NextDelta(out Delta: TStreamDelta): Boolean;
var
  Evs: TSSEventArray;
  Buf: array[0..4095] of Byte;
  S: string;
  N: SizeInt;
  LErr: string;
begin
  { Cancel 语义与 TBufferedCompletion 一致：frCancelled 收束一次 }
  if FCancelled then
  begin
    if FCancelEmitted then
    begin
      Delta := EmptyStreamDelta;
      Exit(False);
    end;
    FCancelEmitted := True;
    Delta := EmptyStreamDelta;
    Delta.Kind := sdkMessageEnd;
    Delta.FinishReason := frCancelled;
    Delta.Done := True;
    Exit(True);
  end;

  repeat
    if FMapper.TakeNext(Delta) then
      Exit(True);
    if FFinished or (FReader = nil) then
      Break;
    N := SizeInt(FReader.Read(Buf[0], SizeOf(Buf)));
    if N <= 0 then
    begin
      FReader := nil;
      FFeeder.Finish(Evs);  { EOF 残余帧镜像 ParseSSE 语义 }
      FeedEvents(Evs);
      { K69：头后传输中断 → sdkError 收束（锚 codex Transport 上浮——
        断连绝不静默定稿）；干净 EOF → 既有合成 end（幂等） }
      if (FErrorAware <> nil) and FErrorAware.TerminalError(LErr) then
      begin
        FMapper.SynthError('transport_error', LErr);
        FFinished := True;
      end
      else
      begin
        FMapper.Finish;       { 幂等；completed 场景已定稿 }
        FFinished := True;
      end;
    end
    else
    begin
      SetLength(S, N);
      Move(Buf[0], S[1], N);
      FFeeder.Feed(S, Evs);
      FeedEvents(Evs);
    end;
  until False;
  Delta := EmptyStreamDelta;
  Result := False;
end;

procedure TResponsesLSSECompletion.Cancel;
begin
  FCancelled := True;
  FFinished := True;
  FReader := nil;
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
  FModel := AModel;
  FBaseURL := 'https://api.openai.com/v1';
  FStream := False;
  FTemperature := CTempUnset;
  FMaxTokens := 0;
  FToolChoice := UnsetToolChoice;
  FTopP := CTopPUnset;
  FStop := nil;
  FSeed := CSeedUnset;
  FFrequencyPenalty := CPenaltyUnset;
  FPresencePenalty := CPenaltyUnset;
  FTransport := nil;
  FAPIKey := '';
  FKeyEnvName := '';
  FLastRequestJSON := '';
  FLastRequest := EmptyLLMRequest;
end;

procedure TResponsesProvider.SetAPIKey(const Key: string);
begin
  FAPIKey := Key;
end;

function TResponsesProvider.APIKey: string;
begin
  Result := FAPIKey;
end;

procedure TResponsesProvider.SetKeyEnvName(const AName: string);
begin
  FKeyEnvName := AName;
end;

function TResponsesProvider.RefreshAPIKey: Boolean;
var
  LNew: string;
begin
  Result := TryRefreshAPIKey(FKeyEnvName, FAPIKey, LNew);
  if Result then
    FAPIKey := LNew;
end;

procedure TResponsesProvider.RaiseStatusError(AStatus: Integer;
  const ABody: string; AHintMs: Int64);
var
  LE: ELLMError;
begin
  LE := MapHttpStatusToLLMError(AStatus, ABody, AHintMs);
  if (AStatus = 401) and (FKeyEnvName <> '') then
    LE.Message := LE.Message + ' (check ' + FKeyEnvName + ')';
  raise LE;
end;

procedure TResponsesProvider.SetBaseURL(const URL: string);
begin
  FBaseURL := URL;
end;

procedure TResponsesProvider.SetModel(const AModel: string);
begin
  FModel := AModel;
end;

procedure TResponsesProvider.SetStream(AStream: Boolean);
begin
  FStream := AStream;
end;

procedure TResponsesProvider.SetTemperature(ATemp: Double);
begin
  FTemperature := ATemp;
end;

procedure TResponsesProvider.SetMaxTokens(AMax: Integer);
begin
  FMaxTokens := AMax;
end;

procedure TResponsesProvider.SetToolChoice(const AChoice: TToolChoice);
begin
  FToolChoice := AChoice;
end;

procedure TResponsesProvider.SetTopP(ATopP: Double);
begin
  FTopP := ATopP;
end;

procedure TResponsesProvider.SetStop(const AStop: TStopSequences);
begin
  FStop := AStop;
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

procedure TResponsesProvider.SetCompletionOptions(const Options: TCompletionOptions);
begin
  if Options.Model <> '' then
    FModel := Options.Model;
  FTemperature := Options.Temperature;
  FMaxTokens := Options.MaxTokens;
  if ToolChoiceIsSet(Options.ToolChoice) then
    FToolChoice := Options.ToolChoice;
  FTopP := Options.TopP;
  if Length(Options.Stop) > 0 then
    FStop := Options.Stop;
  FSeed := Options.Seed;
  FFrequencyPenalty := Options.FrequencyPenalty;
  FPresencePenalty := Options.PresencePenalty;
end;

function TResponsesProvider.EffectiveOptions(
  const Options: TCompletionOptions): TCompletionOptions;
begin
  Result := Options;
  if Result.Model = '' then
    Result.Model := FModel;
  if not TemperatureIsSet(Result.Temperature) then
    Result.Temperature := FTemperature;
  if Result.MaxTokens <= 0 then
    Result.MaxTokens := FMaxTokens;
  if not ToolChoiceIsSet(Result.ToolChoice) then
    Result.ToolChoice := FToolChoice;
  if not TopPIsSet(Result.TopP) then
    Result.TopP := FTopP;
  if Length(Result.Stop) = 0 then
    Result.Stop := FStop;
  if not SeedIsSet(Result.Seed) then
    Result.Seed := FSeed;
  if not PenaltyIsSet(Result.FrequencyPenalty) then
    Result.FrequencyPenalty := FFrequencyPenalty;
  if not PenaltyIsSet(Result.PresencePenalty) then
    Result.PresencePenalty := FPresencePenalty;
end;

procedure TResponsesProvider.SetTransport(const ATransport: ILLMTransport);
begin
  FTransport := ATransport;
end;

procedure TResponsesProvider.SetScriptedResponse(AStatus: Integer;
  const ABody: string);
begin
  FTransport := TScriptedLLMTransport.Create(AStatus, ABody);
end;

procedure TResponsesProvider.ClearScriptedResponse;
begin
  FTransport := nil;
end;

function TResponsesProvider.ResponsesURL: string;
begin
  Result := JoinProviderBaseURL(FBaseURL, 'https://api.openai.com/v1',
    '/responses');
end;

function TResponsesProvider.BuildOutbound(const Messages: array of TMessage;
  const Tools: array of TToolSpec): TLLMHttpRequest;
begin
  Result := EmptyLLMRequest;
  Result.Method := 'POST';
  Result.URL := ResponsesURL;
  Result.ContentType := 'application/json';
  Result.Body := BuildResponsesRequestJSON(Messages, Tools, FModel, FStream,
    FTemperature, FMaxTokens, FToolChoice, FTopP, FStop,
    FSeed, FFrequencyPenalty, FPresencePenalty);
  FLastRequestJSON := Result.Body;
  if FAPIKey <> '' then
    AppendLLMHeader(Result.Headers, 'Authorization', 'Bearer ' + FAPIKey);
  AppendLLMHeader(Result.Headers, 'Content-Type', 'application/json');
end;

function TResponsesProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
begin
  Result := ChatCompletionOpts(Messages, Tools, DefaultCompletionOptions);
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
  SavedModel: string;
  SavedTemp: Double;
  SavedMax: Integer;
  SavedChoice: TToolChoice;
  SavedTopP: Double;
  SavedStop: TStopSequences;
  SavedSeed: Int64;
  SavedFreq, SavedPres: Double;
  RetryMs: Int64;
  ST: ILLMStreamTransport;
  StStatus: Integer;
  StReader: IReader;
  StErr, LBody: string;
  LHintMs: Int64;
  LHint: ISSERetryHint;
begin
  if FTransport = nil then
    raise ELLMError.CreateEx(lecTransport,
      'openai_responses: no transport; SetTransport or SetScriptedResponse');
  Eff := EffectiveOptions(Options);
  SavedModel := FModel;
  SavedTemp := FTemperature;
  SavedMax := FMaxTokens;
  SavedChoice := FToolChoice;
  SavedTopP := FTopP;
  SavedStop := FStop;
  SavedSeed := FSeed;
  SavedFreq := FFrequencyPenalty;
  SavedPres := FPresencePenalty;
  FModel := Eff.Model;
  FTemperature := Eff.Temperature;
  FMaxTokens := Eff.MaxTokens;
  FToolChoice := Eff.ToolChoice;
  FTopP := Eff.TopP;
  FStop := Eff.Stop;
  FSeed := Eff.Seed;
  FFrequencyPenalty := Eff.FrequencyPenalty;
  FPresencePenalty := Eff.PresencePenalty;
  try
    Req := BuildOutbound(Messages, Tools);
    FLastRequest := Req;
    { 活流 OpenSSE 直通（对齐 chat K63 / anthropic K64）：transport 挂
      ILLMStreamTransport 且开流 → 活读泵，不经整包缓冲。Scripted/Mock
      不挂该缝，自然落回缓冲路径（既有门测零回归）。
      未移植项（已记录）：K70 有界自动重试——本 provider 无重试预算面，
      OpenSSE 发起失败直接 transport 错；头后中断走 K69 sdkError 语义。 }
    if FStream and (FTransport.QueryInterface(ILLMStreamTransport, ST) = 0) then
    begin
      if not ST.OpenSSE(Req, StStatus, StReader, StErr) then
        raise ELLMError.CreateEx(lecTransport, StErr);
      { B8 活流 401：env 轮换出新 key → 重建请求单次重试（无退避非拥塞）；
        未轮换 → 终态点名 env（RaiseStatusError 内缀 env 名） }
      if (StStatus = 401) and RefreshAPIKey then
      begin
        Req := BuildOutbound(Messages, Tools);
        FLastRequest := Req;
        if not ST.OpenSSE(Req, StStatus, StReader, StErr) then
          raise ELLMError.CreateEx(lecTransport, StErr);
      end;
      if StStatus <> 200 then
      begin
        LBody := DrainReaderText(StReader);
        { K74：Retry-After 头提示探测（读侧能力面；无装饰 = -1 回退） }
        LHintMs := -1;
        if (StReader <> nil) and
          (StReader.QueryInterface(ISSERetryHint, LHint) = 0) then
          LHintMs := LHint.LastRetryAfterMs;
        RaiseStatusError(StStatus, LBody, LHintMs);
      end;
      Result := TResponsesLSSECompletion.Create(StReader);
      Exit;
    end;
    Resp := FTransport.RoundTrip(Req);
    if Resp.Status = 401 then
    begin
      { B8 整包路径：刷新出新 key → 重建请求再打一次；幂等单次 }
      if RefreshAPIKey then
      begin
        Req := BuildOutbound(Messages, Tools);
        FLastRequest := Req;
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
  finally
    FModel := SavedModel;
    FTemperature := SavedTemp;
    FMaxTokens := SavedMax;
    FToolChoice := SavedChoice;
    FTopP := SavedTopP;
    FStop := SavedStop;
    FSeed := SavedSeed;
    FFrequencyPenalty := SavedFreq;
    FPresencePenalty := SavedPres;
  end;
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
