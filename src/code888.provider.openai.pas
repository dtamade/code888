unit code888.provider.openai;
{**
 * openai_compat 适配器（D28 / Phase 2）：Chat Completions 映射。
 * 门测：脚本化响应体（无公网）；解析 SSE / 非流式 → StreamDelta。
 * 禁止 uses FPC SysUtils / Classes；JSON 经 nextpas.core.json。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.builder,
  nextpas.core.json.value,
  nextpas.core.text,
  nextpas.core.text.conv,
  nextpas.core.text.view,
  code888.protocol,
  code888.provider,
  code888.provider.adaptercommon,
  code888.provider.sse,
  code888.provider.transport;

type
  TOpenAICompatProvider = class(TInterfacedObject, TLLMProvider)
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
    { K70 活流头前重试预算与退避基准（默认 2 次 / 500ms，锚 AI SDK 默认） }
    FMaxStreamRetries: Integer;
    FStreamRetryBaseMs: Int64;
    function ChatURL: string;
    function BuildOutbound(const Messages: array of TMessage;
      const Tools: array of TToolSpec): TLLMHttpRequest;
    function EffectiveOptions(const Options: TCompletionOptions): TCompletionOptions;
    { B8：终态错误单源抛出（401 点名 key env，opencode 具名错误之诚实） }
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
    procedure SetTransport(const ATransport: ILLMTransport);
    { K70 活流头前重试策略：AMaxRetries=额外尝试次数（0=关闭），
      ABaseMs=指数退避基准。仅作用于 OpenSSE 发起失败与可重试状态码
      （429/5xx）；进入泵后的头后中断绝不重试（K69 语义） }
    procedure SetStreamRetryPolicy(AMaxRetries: Integer; ABaseMs: Int64);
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
    property Stream: Boolean read FStream;
    property Temperature: Double read FTemperature;
    property MaxTokens: Integer read FMaxTokens;
    property ToolChoice: TToolChoice read FToolChoice;
    property TopP: Double read FTopP;
    property Stop: TStopSequences read FStop;
    property Transport: ILLMTransport read FTransport;
  end;

function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double = CTempUnset;
  AMaxTokens: Integer = 0): string; overload;
function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer;
  const AToolChoice: TToolChoice): string; overload;
function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer;
  const AToolChoice: TToolChoice; ATopP: Double;
  const AStop: TStopSequences): string; overload;
function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer;
  const AToolChoice: TToolChoice; ATopP: Double;
  const AStop: TStopSequences; ASeed: Int64;
  AFrequencyPenalty, APresencePenalty: Double): string; overload;
function ParseOpenAINonStream(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
function ParseOpenAISSE(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
procedure EnsureOpenAICompatRegistered(const AModel: string = 'gpt-4o-mini');

implementation

uses
  nextpas.core.http.sse,
  nextpas.core.io.intf,
  nextpas.core.platform.thread;

type
  TToolBucket = record
    Index: Integer;
    Id: string;
    Name: string;
    { P8: 碎片用 Builder 累积，避免逐 chunk 字符串拼接 O(n²) }
    ArgsB: IStringBuilder;
    Started: Boolean;
    Ended: Boolean;
  end;
  TToolBucketArray = array of TToolBucket;

type
  { K63 真流式：SSE payload → StreamDelta 单引擎。整包 ParseOpenAISSE 与
    活流 TOPenAILSSECompletion 共用，保证两路逐 delta 等价。
    扣帧规则：message_end 落定后可能仍被 include_usage 尾包回填 usage，
    Finish 定稿前 TakeNext 不吐该尾帧——活流观察者看到的 usage 与整包一致。
    Handle False = 流中止（mid-stream error 帧 → sdkError 已入列；
    chunk json 错 → 合成 sdkError）。中止后 Finish 只封口不合成 end，
    与整包版 error 帧 Exit 语义对齐。
    锚三家：codex codex-api / grok-build sampler eventsource_stream、
    opencode tool-stream.ts 均 chunk 消费，无一家整包缓冲。 }
  TOPenAIStreamMapper = class
  private
    FBuckets: TToolBucketArray;
    FSawEnd: Boolean;
    FPendingUsage: TTokenUsage;
    FHasPendingUsage: Boolean;
    FPendingFinish: TFinishReason;
    FHasPendingFinish: Boolean;
    FAll: TStreamDeltaArray;
    FCount: Integer;
    FReported: Integer;
    FHoldTail: Boolean;   { 尾帧 message_end 暂扣待 include_usage 回填 }
    FErr: string;
    FStopped: Boolean;    { Handle False 后置位；Finish 不再合成 }
    FSealed: Boolean;
    FStreamError: Boolean;{ True=error 帧中止（整包 Result=True）；False=json 错 }
    procedure SynthError(const ACode, AMsg: string);
    procedure Emit(const D: TStreamDelta);
  public
    constructor Create;
    { 喂一个 data payload（JSON 文本）；False = 流应中止 }
    function Handle(const APayload: string): Boolean;
    { EOF / [DONE] 收束：合成缺失 end、回填 usage；幂等 }
    procedure Finish;
    { 取走已定稿前缀的下一个 delta；无货返回 False }
    function TakeNext(out Delta: TStreamDelta): Boolean;
    property Err: string read FErr;
    property StreamError: Boolean read FStreamError;
  end;

  { K63 活流 completion：feeder+reader+mapper 泵。边读边解、逐 delta 吐出；
    Cancel 语义与 TBufferedCompletion 一致（frCancelled 收束一次）。
    语义偏差（已记录）：mid-stream 错误缓冲版走 raise，活流版以 sdkError
    delta 收束后 False——观察者可先收到部分内容再收错误。 }
  TOPenAILSSECompletion = class(TInterfacedObject, ILLMCompletion)
  private
    FReader: IReader;
    FFeeder: TSSEFeeder;
    FMapper: TOPenAIStreamMapper;
    FFinished: Boolean;      { EOF / [DONE] / 错误后不再读 reader }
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

function MessageHasToolUse(const M: TMessage): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(M.Parts) do
    if M.Parts[I].Kind = pkToolUse then
      Exit(True);
end;

function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer): string;
begin
  Result := BuildOpenAIChatRequestJSON(Messages, Tools, AModel, AStream,
    ATemperature, AMaxTokens, UnsetToolChoice, CTopPUnset, nil,
    CSeedUnset, CPenaltyUnset, CPenaltyUnset);
end;

function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer;
  const AToolChoice: TToolChoice): string;
begin
  Result := BuildOpenAIChatRequestJSON(Messages, Tools, AModel, AStream,
    ATemperature, AMaxTokens, AToolChoice, CTopPUnset, nil,
    CSeedUnset, CPenaltyUnset, CPenaltyUnset);
end;

function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer;
  const AToolChoice: TToolChoice; ATopP: Double;
  const AStop: TStopSequences): string;
begin
  Result := BuildOpenAIChatRequestJSON(Messages, Tools, AModel, AStream,
    ATemperature, AMaxTokens, AToolChoice, ATopP, AStop,
    CSeedUnset, CPenaltyUnset, CPenaltyUnset);
end;

function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean; ATemperature: Double; AMaxTokens: Integer;
  const AToolChoice: TToolChoice; ATopP: Double;
  const AStop: TStopSequences; ASeed: Int64;
  AFrequencyPenalty, APresencePenalty: Double): string;
{ 对照 opencode openai-chat：
  - tool_calls / tool_call_id 原生 wire
  - temperature / max_tokens / top_p / stop / seed / penalties 仅在设置时上送
  - stream 时 stream_options.include_usage=true
  - tool_choice：auto|none|required|named；unset 省略 }
var
  B: IJsonBuilder;
  I, J: Integer;
  Role, Text, Args, Think: string;
  LMime, LB64: string;
  EmittedTool: Boolean;
begin
  B := JsonBuilder(1024);
  B.BeginObject;
  B.Key('model'); B.Str(AModel);
  B.Key('stream'); B.Bool(AStream);
  if AStream then
  begin
    B.Key('stream_options');
    B.BeginObject;
    B.Key('include_usage'); B.Bool(True);
    B.EndObject;
  end;
  if TemperatureIsSet(ATemperature) then
  begin
    B.Key('temperature'); B.Float(ATemperature);
  end;
  if AMaxTokens > 0 then
  begin
    B.Key('max_tokens'); B.Int(AMaxTokens);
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
  if ToolChoiceIsSet(AToolChoice) then
  begin
    B.Key('tool_choice');
    case AToolChoice.Kind of
      tckAuto: B.Str('auto');
      tckNone: B.Str('none');
      tckRequired: B.Str('required');
      tckNamed:
        begin
          B.BeginObject;
          B.Key('type'); B.Str('function');
          B.Key('function');
          B.BeginObject;
          B.Key('name'); B.Str(AToolChoice.Name);
          B.EndObject;
          B.EndObject;
        end;
    else
      { tckUnset 已排除 }
    end;
  end;
  B.Key('messages');
  B.BeginArray;
  for I := 0 to High(Messages) do
  begin
    case Messages[I].Role of
      mrUser: Role := 'user';
      mrAssistant: Role := 'assistant';
      mrSystem: Role := 'system';
      mrTool: Role := 'tool';
    end;

    if Messages[I].Role = mrTool then
    begin
      { 一条 protocol tool 消息可含多个 result → 拆成多条 wire tool 消息 }
      EmittedTool := False;
      for J := 0 to High(Messages[I].Parts) do
        if Messages[I].Parts[J].Kind = pkToolResult then
        begin
          B.BeginObject;
          B.Key('role'); B.Str('tool');
          B.Key('tool_call_id'); B.Str(Messages[I].Parts[J].ToolResult.Id);
          B.Key('content');
          B.Str(ToolResultText(Messages[I].Parts[J].ToolResult));
          B.EndObject;
          EmittedTool := True;
        end;
      if not EmittedTool then
      begin
        { 无 tool_result part 时仍发 role=tool，避免静默丢轮次 }
        B.BeginObject;
        B.Key('role'); B.Str('tool');
        B.Key('tool_call_id'); B.Str('');
        B.Key('content'); B.Str(MessageTextContent(Messages[I]));
        B.EndObject;
      end;
    end
    else if MessageHasToolUse(Messages[I]) and (Messages[I].Role = mrAssistant) then
    begin
      { assistant：text content + tool_calls[]（原生 wire，非纯文本糊弄） }
      B.BeginObject;
      B.Key('role'); B.Str('assistant');
      Text := MessageTextContent(Messages[I]);
      if Text <> '' then
      begin
        B.Key('content'); B.Str(Text);
      end
      else
      begin
        B.Key('content'); B.Null;
      end;
      { pkThinking → reasoning_content（兼容网关；无则省略） }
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
        B.Key('reasoning_content'); B.Str(Think);
      end;
      B.Key('tool_calls');
      B.BeginArray;
      for J := 0 to High(Messages[I].Parts) do
        if Messages[I].Parts[J].Kind = pkToolUse then
        begin
          B.BeginObject;
          B.Key('id'); B.Str(Messages[I].Parts[J].ToolUse.Id);
          B.Key('type'); B.Str('function');
          B.Key('function');
          B.BeginObject;
          B.Key('name'); B.Str(Messages[I].Parts[J].ToolUse.Name);
          Args := string(Messages[I].Parts[J].ToolUse.Input);
          if Args = '' then
            Args := '{}';
          B.Key('arguments'); B.Str(Args); { OpenAI 要求 arguments 为 JSON 字符串 }
          B.EndObject;
          B.EndObject;
        end;
      B.EndArray;
      B.EndObject;
    end
    else if (Messages[I].Role = mrAssistant) then
    begin
      B.BeginObject;
      B.Key('role'); B.Str('assistant');
      Text := MessageTextContent(Messages[I]);
      B.Key('content'); B.Str(Text);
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
        B.Key('reasoning_content'); B.Str(Think);
      end;
      B.EndObject;
    end
    else
    begin
      { 刀 56：user 含可编码图片 part → content 升级多模态数组
        （text 块保序 + image_url data URI 全串）；纯文本维持字符串
        （零回归锚）。白名单外图 part 走纯文本分支自然跳过 }
      if MessageHasEncodableImage(Messages[I]) then
      begin
        B.BeginObject;
        B.Key('role'); B.Str(Role);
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
              B.Key('type'); B.Str('text');
              B.Key('text'); B.Str(Text);
              B.EndObject;
            end;
          end
          else if (Messages[I].Parts[J].Kind = pkImage) and
                  SplitImageDataUri(Messages[I].Parts[J].ImageRef, LMime, LB64) then
          begin
            B.BeginObject;
            B.Key('type'); B.Str('image_url');
            B.Key('image_url');
            B.BeginObject;
            { data URI 全串直传（OpenAI 兼容网关原生支持） }
            B.Key('url'); B.Str(Messages[I].Parts[J].ImageRef);
            B.EndObject;
            B.EndObject;
          end;
        end;
        B.EndArray;
        B.EndObject;
      end
      else
      begin
        B.BeginObject;
        B.Key('role'); B.Str(Role);
        B.Key('content'); B.Str(MessageTextContent(Messages[I]));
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
      B.Key('function');
      B.BeginObject;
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
      B.EndObject;
    end;
    B.EndArray;
  end;
  B.EndObject;
  Result := B.ToString;
end;

function MapOpenAIFinish(const S: string): TFinishReason;
var
  L: string;
begin
  L := LowerCase(S);
  if (L = 'stop') or (L = '') then
    Result := frStop
  else if L = 'length' then
    Result := frLength
  else if L = 'tool_calls' then
    Result := frToolCalls
  else if L = 'content_filter' then
    Result := frContentFilter
  else
    Result := frUnknown;
end;

function ExtractOpenAIErrorFields(const Root: TJsonValue;
  out Code, Msg: string): Boolean;
var
  E: TJsonValue;
begin
  Result := False;
  Code := '';
  Msg := '';
  if not Root.IsObject then
    Exit;
  if not Root.ObjectHas('error') then
    Exit;
  E := Root.ObjectGet('error');
  if E.IsStr then
  begin
    Msg := ViewToStr(E.AsStr);
    Result := Msg <> '';
    Exit;
  end;
  if not E.IsObject then
    Exit;
  Msg := ViewToStr(E.ObjectGet('message').AsStr);
  Code := ViewToStr(E.ObjectGet('type').AsStr);
  if Code = '' then
    Code := ViewToStr(E.ObjectGet('code').AsStr);
  if (Msg = '') and (Code = '') then
    Msg := 'openai stream error';
  Result := True;
end;

{ 对标 opencode openai-chat mapUsage：inclusive totals + optional breakdown；不臆造 }
function MapOpenAIUsage(const Usage: TJsonValue; out U: TTokenUsage): Boolean;
var
  Details: TJsonValue;
  Cached, Reasoning: Int64;
begin
  Result := False;
  U := EmptyUsage;
  if not Usage.IsObject then
    Exit;
  U.InputTokens := Usage.ObjectGet('prompt_tokens').AsInt;
  U.OutputTokens := Usage.ObjectGet('completion_tokens').AsInt;
  U.TotalTokens := Usage.ObjectGet('total_tokens').AsInt;
  if U.TotalTokens = 0 then
    U.TotalTokens := U.InputTokens + U.OutputTokens;
  { prompt_tokens_details.cached_tokens → CacheRead；NonCached = Input - cached（仅当有 breakdown） }
  if Usage.ObjectHas('prompt_tokens_details') then
  begin
    Details := Usage.ObjectGet('prompt_tokens_details');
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
  if Usage.ObjectHas('completion_tokens_details') then
  begin
    Details := Usage.ObjectGet('completion_tokens_details');
    if Details.IsObject and Details.ObjectHas('reasoning_tokens') then
    begin
      Reasoning := Details.ObjectGet('reasoning_tokens').AsInt;
      U.ReasoningTokens := Reasoning;
    end;
  end;
  Result := True;
end;

function ParseOpenAINonStream(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
var
  Doc: IJsonDocument;
  Root, Choices, Choice, Msg, Usage, TC, Fn: TJsonValue;
  Content, Reason, TArgs, ErrCode, ErrMsg: string;
  D: TStreamDelta;
  N, J: Integer;
begin
  Result := False;
  Err := '';
  Acc := nil;
  N := 0;
  Doc := JsonParse(Body);
  if Doc.HasError then
  begin
    Err := 'openai json parse error';
    Exit;
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    Err := 'openai root not object';
    Exit;
  end;
  if ExtractOpenAIErrorFields(Root, ErrCode, ErrMsg) then
  begin
    { 非流 200 + error 对象：仍产出 sdkError }
    D := EmptyStreamDelta;
    D.Kind := sdkError;
    D.ErrorCode := ErrCode;
    if D.ErrorCode = '' then
      D.ErrorCode := 'openai_error';
    D.ErrorMessage := ErrMsg;
    if D.ErrorMessage = '' then
      D.ErrorMessage := ErrCode;
    D.Done := True;
    SetLength(Acc, 1);
    Acc[0] := D;
    Err := D.ErrorMessage;
    Result := True;
    Exit;
  end;
  Choices := Root.ObjectGet('choices');
  if (not Choices.IsArray) or (Choices.ArrayLen = 0) then
  begin
    Err := 'openai missing choices';
    Exit;
  end;
  Choice := Choices.ArrayGet(0);
  Msg := Choice.ObjectGet('message');
  { reasoning_content → thinking_delta（先于 text；对标 opencode / mappings） }
  Content := ViewToStr(Msg.ObjectGet('reasoning_content').AsStr);
  if Content <> '' then
  begin
    D := EmptyStreamDelta;
    D.Kind := sdkThinkingDelta;
    D.Text := Content;
    if N = Length(Acc) then
      if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
    Acc[N] := D;
    Inc(N);
  end;
  Content := ViewToStr(Msg.ObjectGet('content').AsStr);
  if Content <> '' then
  begin
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := Content;
    if N = Length(Acc) then
      if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
    Acc[N] := D;
    Inc(N);
  end;
  { non-stream tool_calls → start + delta + end（不执行） }
  if Msg.ObjectGet('tool_calls').IsArray then
  begin
    for J := 0 to Integer(Msg.ObjectGet('tool_calls').ArrayLen) - 1 do
    begin
      TC := Msg.ObjectGet('tool_calls').ArrayGet(UInt32(J));
      Fn := TC.ObjectGet('function');
      D := EmptyStreamDelta;
      D.Kind := sdkToolUseStart;
      D.ToolId := ViewToStr(TC.ObjectGet('id').AsStr);
      D.ToolName := ViewToStr(Fn.ObjectGet('name').AsStr);
      D.ToolIndex := J;
      if N = Length(Acc) then
        if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
      Acc[N] := D;
      Inc(N);
      TArgs := ViewToStr(Fn.ObjectGet('arguments').AsStr);
      if TArgs <> '' then
      begin
        D := EmptyStreamDelta;
        D.Kind := sdkToolUseDelta;
        D.ToolId := ViewToStr(TC.ObjectGet('id').AsStr);
        D.ToolName := ViewToStr(Fn.ObjectGet('name').AsStr);
        D.ToolIndex := J;
        D.ToolArgsFrag := TArgs;
        if N = Length(Acc) then
          if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
        Acc[N] := D;
        Inc(N);
      end;
      D := EmptyStreamDelta;
      D.Kind := sdkToolUseEnd;
      D.ToolId := ViewToStr(TC.ObjectGet('id').AsStr);
      D.ToolName := ViewToStr(Fn.ObjectGet('name').AsStr);
      D.ToolIndex := J;
      D.ToolInput := TOwnedJson(TArgs);
      if N = Length(Acc) then
        if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
      Acc[N] := D;
      Inc(N);
    end;
  end;
  Reason := ViewToStr(Choice.ObjectGet('finish_reason').AsStr);
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := MapOpenAIFinish(Reason);
  D.Done := True;
  Usage := Root.ObjectGet('usage');
  if MapOpenAIUsage(Usage, D.Usage) then
    D.HasUsage := True;
  if N = Length(Acc) then
    if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
  Acc[N] := D;
  Inc(N);
  SetLength(Acc, N);
  Result := True;
end;

function FindOrAddBucket(var Buckets: TToolBucketArray; AIndex: Integer): Integer;
var
  I, N: Integer;
begin
  for I := 0 to High(Buckets) do
    if Buckets[I].Index = AIndex then
      Exit(I);
  N := Length(Buckets);
  SetLength(Buckets, N + 1);
  Buckets[N].Index := AIndex;
  Buckets[N].Id := '';
  Buckets[N].Name := '';
  Buckets[N].ArgsB := MakeStringBuilder(256);
  Buckets[N].Started := False;
  Buckets[N].Ended := False;
  Result := N;
end;

procedure FlushOpenToolBuckets(var Acc: TStreamDeltaArray; var N: Integer;
  var Buckets: TToolBucketArray);
var
  I: Integer;
  D: TStreamDelta;
begin
  for I := 0 to High(Buckets) do
  begin
    if Buckets[I].Started and (not Buckets[I].Ended) then
    begin
      D := EmptyStreamDelta;
      D.Kind := sdkToolUseEnd;
      D.ToolId := Buckets[I].Id;
      D.ToolName := Buckets[I].Name;
      D.ToolIndex := Buckets[I].Index;
      D.ToolInput := TOwnedJson(Buckets[I].ArgsB.ToString);
      if N = Length(Acc) then
        if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
      Acc[N] := D;
      Inc(N);
      Buckets[I].Ended := True;
    end;
  end;
end;

{ ---- K63 TOPenAIStreamMapper ---- }

constructor TOPenAIStreamMapper.Create;
begin
  inherited Create;
  FBuckets := nil;
  FSawEnd := False;
  FPendingUsage := EmptyUsage;
  FHasPendingUsage := False;
  FPendingFinish := frStop;
  FHasPendingFinish := False;
  FAll := nil;
  FCount := 0;
  FReported := 0;
  FHoldTail := False;
  FErr := '';
  FStopped := False;
  FSealed := False;
  FStreamError := False;
end;

procedure TOPenAIStreamMapper.Emit(const D: TStreamDelta);
begin
  if FCount = Length(FAll) then
    if Length(FAll) = 0 then
      SetLength(FAll, 8)
    else
      SetLength(FAll, Length(FAll) * 2);
  FAll[FCount] := D;
  Inc(FCount);
  FHoldTail := False; { 新帧入列后旧尾不再可能回填 }
end;

procedure TOPenAIStreamMapper.SynthError(const ACode, AMsg: string);
var
  D: TStreamDelta;
begin
  D := EmptyStreamDelta;
  D.Kind := sdkError;
  D.ErrorCode := ACode;
  if D.ErrorCode = '' then
    D.ErrorCode := 'openai_error';
  D.ErrorMessage := AMsg;
  D.Done := True;
  Emit(D);
  FHoldTail := False; { 错误帧即流尾，立即可吐 }
  FStopped := True;
end;

function TOPenAIStreamMapper.Handle(const APayload: string): Boolean;
var
  Doc: IJsonDocument;
  Root, Choices, Choice, Delta, Usage, TCalls, TC, Fn: TJsonValue;
  Frag, Reason, Tid, TName, TArgs, ErrCode, ErrMsg: string;
  J, Bi, TIdx: Integer;
  D: TStreamDelta;
  ChunkUsage: TTokenUsage;
begin
  Result := True;
  Doc := JsonParse(APayload);
  if Doc.HasError then
  begin
    FErr := 'openai sse chunk json error';
    SynthError('protocol_malformed', FErr);
    Exit(False);
  end;
  Root := Doc.Root;
  if not Root.IsObject then
    Exit;
  { mid-stream error 帧 → sdkError（对标 opencode / 官方 error object） }
  if ExtractOpenAIErrorFields(Root, ErrCode, ErrMsg) then
  begin
    FErr := ErrMsg;
    if FErr = '' then
      FErr := ErrCode;
    FStreamError := True;
    SynthError(ErrCode, ErrMsg);
    Exit(False);
  end;
  { usage 可出现在任意 chunk（含 include_usage 尾包）；后写覆盖 }
  Usage := Root.ObjectGet('usage');
  if MapOpenAIUsage(Usage, ChunkUsage) then
  begin
    FPendingUsage := ChunkUsage;
    FHasPendingUsage := True;
  end;
  Choices := Root.ObjectGet('choices');
  if Choices.IsArray and (Choices.ArrayLen > 0) then
  begin
    Choice := Choices.ArrayGet(0);
    Delta := Choice.ObjectGet('delta');
    Frag := ViewToStr(Delta.ObjectGet('reasoning_content').AsStr);
    if Frag <> '' then
    begin
      D := EmptyStreamDelta;
      D.Kind := sdkThinkingDelta;
      D.Text := Frag;
      Emit(D);
    end;
    Frag := ViewToStr(Delta.ObjectGet('content').AsStr);
    if Frag <> '' then
    begin
      D := EmptyStreamDelta;
      D.Kind := sdkTextDelta;
      D.Text := Frag;
      Emit(D);
    end;
    { tool_calls[] index buckets — 多 index 并行；拼装在适配器内，不执行 }
    TCalls := Delta.ObjectGet('tool_calls');
    if TCalls.IsArray then
    begin
      for J := 0 to Integer(TCalls.ArrayLen) - 1 do
      begin
        TC := TCalls.ArrayGet(UInt32(J));
        if TC.ObjectHas('index') then
          TIdx := Integer(TC.ObjectGet('index').AsInt)
        else
          TIdx := J;
        Bi := FindOrAddBucket(FBuckets, TIdx);
        Tid := ViewToStr(TC.ObjectGet('id').AsStr);
        if Tid <> '' then
          FBuckets[Bi].Id := Tid;
        Fn := TC.ObjectGet('function');
        TArgs := '';
        if Fn.IsObject then
        begin
          TName := ViewToStr(Fn.ObjectGet('name').AsStr);
          if TName <> '' then
            FBuckets[Bi].Name := TName;
          TArgs := ViewToStr(Fn.ObjectGet('arguments').AsStr);
          if TArgs <> '' then
            FBuckets[Bi].ArgsB.AppendStr(TArgs);
        end;
        if not FBuckets[Bi].Started then
        begin
          if (FBuckets[Bi].Id <> '') or (FBuckets[Bi].Name <> '') then
          begin
            D := EmptyStreamDelta;
            D.Kind := sdkToolUseStart;
            D.ToolId := FBuckets[Bi].Id;
            D.ToolName := FBuckets[Bi].Name;
            D.ToolIndex := FBuckets[Bi].Index;
            Emit(D);
            FBuckets[Bi].Started := True;
          end;
        end;
        if TArgs <> '' then
        begin
          D := EmptyStreamDelta;
          D.Kind := sdkToolUseDelta;
          D.ToolId := FBuckets[Bi].Id;
          D.ToolName := FBuckets[Bi].Name;
          D.ToolIndex := FBuckets[Bi].Index;
          D.ToolArgsFrag := TArgs;
          Emit(D);
        end;
      end;
    end;
    Reason := ViewToStr(Choice.ObjectGet('finish_reason').AsStr);
    if Reason <> '' then
    begin
      FPendingFinish := MapOpenAIFinish(Reason);
      FHasPendingFinish := True;
      FlushOpenToolBuckets(FAll, FCount, FBuckets);
      D := EmptyStreamDelta;
      D.Kind := sdkMessageEnd;
      D.FinishReason := FPendingFinish;
      D.Done := True;
      if FHasPendingUsage then
      begin
        D.HasUsage := True;
        D.Usage := FPendingUsage;
      end;
      Emit(D);
      { include_usage 尾包仍可能回填本帧 usage：暂扣待定稿 }
      FHoldTail := True;
      FSawEnd := True;
    end;
  end
  else if FHasPendingUsage and FSawEnd and (FCount > 0) and
    (FAll[FCount - 1].Kind = sdkMessageEnd) then
  begin
    { 尾包只有 usage（stream_options.include_usage）：回填暂扣的 message_end }
    FAll[FCount - 1].HasUsage := True;
    FAll[FCount - 1].Usage := FPendingUsage;
  end;
end;

procedure TOPenAIStreamMapper.Finish;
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
    FlushOpenToolBuckets(FAll, FCount, FBuckets);
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    if FHasPendingFinish then
      D.FinishReason := FPendingFinish
    else
      D.FinishReason := frStop;
    D.Done := True;
    if FHasPendingUsage then
    begin
      D.HasUsage := True;
      D.Usage := FPendingUsage;
    end;
    Emit(D);
  end
  else if FHasPendingUsage and (FCount > 0) and (FAll[FCount - 1].Kind = sdkMessageEnd) and
    (not FAll[FCount - 1].HasUsage) then
  begin
    FAll[FCount - 1].HasUsage := True;
    FAll[FCount - 1].Usage := FPendingUsage;
  end;
  FHoldTail := False; { 定稿：含尾帧全部可吐 }
end;

function TOPenAIStreamMapper.TakeNext(out Delta: TStreamDelta): Boolean;
var
  Limit: Integer;
begin
  Limit := FCount;
  if FHoldTail then
    Dec(Limit);
  if FReported < Limit then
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

{ ---- K63 TOPenAILSSECompletion ---- }

constructor TOPenAILSSECompletion.Create(const AReader: IReader);
begin
  inherited Create;
  FReader := AReader;
  FFeeder := TSSEFeeder.Create;
  FMapper := TOPenAIStreamMapper.Create;
  FFinished := False;
  FCancelled := False;
  FCancelEmitted := False;
  { K69：能力探测——装饰 reader 才有头后中断语义 }
  if AReader.QueryInterface(ISSEErrorAware, FErrorAware) <> 0 then
    FErrorAware := nil;
end;

procedure TOPenAILSSECompletion.FeedEvents(const Evs: TSSEventArray);
var
  I: Integer;
begin
  for I := 0 to High(Evs) do
  begin
    if IsSSEDonePayload(Evs[I].Data) then
    begin
      FMapper.Finish;  { [DONE]=协议流尾：定稿，之后不再读 reader }
      FFinished := True;
      Break;
    end;
    if not FMapper.Handle(Evs[I].Data) then
    begin
      FFinished := True; { 错误帧/json 错：sdkError 已入列，停止读 }
      Break;
    end;
  end;
end;

function TOPenAILSSECompletion.NextDelta(out Delta: TStreamDelta): Boolean;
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
        断连绝不静默定稿）；干净 EOF → 既有优雅合成收束 }
      if (FErrorAware <> nil) and FErrorAware.TerminalError(LErr) then
      begin
        FMapper.SynthError('transport_error', LErr);
        FFinished := True;
      end
      else
      begin
        FMapper.Finish;       { 幂等；[DONE] 场景 FeedEvents 已调过 }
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

procedure TOPenAILSSECompletion.Cancel;
begin
  FCancelled := True;
  FFinished := True;
  FReader := nil;
end;

function ParseOpenAISSE(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
var
  M: TOPenAIStreamMapper;
  Payloads: TSSEDataArray;
  I, N: Integer;
  D: TStreamDelta;
begin
  { K63：整包路径委托同一 mapper 引擎（与活流逐 delta 等价）。
    error 帧 → StreamError=True（Result 保持 True，Acc 以 sdkError 收尾，
    调用方 AccHasSdkError raise）；chunk json 错 → Result=False（raise）。 }
  M := TOPenAIStreamMapper.Create;
  Payloads := ParseSSEDataPayloads(Body);
  Result := True;
  for I := 0 to High(Payloads) do
    if not M.Handle(Payloads[I]) then
    begin
      Result := M.StreamError;
      Break;
    end;
  M.Finish;
  Err := M.Err;
  N := 0;
  SetLength(Acc, 0);
  while M.TakeNext(D) do
  begin
    if N = Length(Acc) then
      if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
    Acc[N] := D;
    Inc(N);
  end;
  SetLength(Acc, N);
  M.Free;
end;

{ K64：DrainReaderText 收敛至 adaptercommon（双适配器活流共用） }

constructor TOpenAICompatProvider.Create(const AModel: string);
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
  FMaxStreamRetries := 2;
  FStreamRetryBaseMs := 500;
  FAPIKey := '';
  FKeyEnvName := '';
  FLastRequestJSON := '';
  FLastRequest := EmptyLLMRequest;
end;

procedure TOpenAICompatProvider.SetAPIKey(const Key: string);
begin
  FAPIKey := Key;
end;

procedure TOpenAICompatProvider.SetKeyEnvName(const AName: string);
begin
  FKeyEnvName := AName;
end;

function TOpenAICompatProvider.RefreshAPIKey: Boolean;
var
  LNew: string;
begin
  Result := TryRefreshAPIKey(FKeyEnvName, FAPIKey, LNew);
  if Result then
    FAPIKey := LNew;
end;

procedure TOpenAICompatProvider.RaiseStatusError(AStatus: Integer;
  const ABody: string; AHintMs: Int64);
var
  LE: ELLMError;
begin
  LE := MapHttpStatusToLLMError(AStatus, ABody, AHintMs);
  if (AStatus = 401) and (FKeyEnvName <> '') then
    LE.Message := LE.Message + ' (check ' + FKeyEnvName + ')';
  raise LE;
end;

procedure TOpenAICompatProvider.SetBaseURL(const URL: string);
begin
  FBaseURL := URL;
end;

procedure TOpenAICompatProvider.SetModel(const AModel: string);
begin
  FModel := AModel;
end;

procedure TOpenAICompatProvider.SetStream(AStream: Boolean);
begin
  FStream := AStream;
end;

procedure TOpenAICompatProvider.SetTemperature(ATemp: Double);
begin
  FTemperature := ATemp;
end;

procedure TOpenAICompatProvider.SetMaxTokens(AMax: Integer);
begin
  FMaxTokens := AMax;
end;

procedure TOpenAICompatProvider.SetToolChoice(const AChoice: TToolChoice);
begin
  FToolChoice := AChoice;
end;

procedure TOpenAICompatProvider.SetTopP(ATopP: Double);
begin
  FTopP := ATopP;
end;

procedure TOpenAICompatProvider.SetStop(const AStop: TStopSequences);
begin
  FStop := AStop;
end;

procedure TOpenAICompatProvider.SetSeed(ASeed: Int64);
begin
  FSeed := ASeed;
end;

procedure TOpenAICompatProvider.SetFrequencyPenalty(AVal: Double);
begin
  FFrequencyPenalty := AVal;
end;

procedure TOpenAICompatProvider.SetPresencePenalty(AVal: Double);
begin
  FPresencePenalty := AVal;
end;

procedure TOpenAICompatProvider.SetCompletionOptions(const Options: TCompletionOptions);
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

function TOpenAICompatProvider.EffectiveOptions(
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

procedure TOpenAICompatProvider.SetTransport(const ATransport: ILLMTransport);
begin
  FTransport := ATransport;
end;

procedure TOpenAICompatProvider.SetStreamRetryPolicy(AMaxRetries: Integer;
  ABaseMs: Int64);
begin
  if AMaxRetries < 0 then
    AMaxRetries := 0;
  FMaxStreamRetries := AMaxRetries;
  FStreamRetryBaseMs := ABaseMs;
end;

procedure TOpenAICompatProvider.SetScriptedResponse(AStatus: Integer;
  const ABody: string);
var
  CT: string;
begin
  if FStream then
    CT := 'text/event-stream'
  else
    CT := 'application/json';
  FTransport := TScriptedLLMTransport.Create(AStatus, ABody, CT);
end;

procedure TOpenAICompatProvider.ClearScriptedResponse;
begin
  FTransport := nil;
end;

function TOpenAICompatProvider.ChatURL: string;
begin
  Result := JoinProviderBaseURL(FBaseURL, 'https://api.openai.com/v1',
    '/chat/completions');
end;

function TOpenAICompatProvider.BuildOutbound(const Messages: array of TMessage;
  const Tools: array of TToolSpec): TLLMHttpRequest;
begin
  Result := EmptyLLMRequest;
  Result.Method := 'POST';
  Result.URL := ChatURL;
  Result.ContentType := 'application/json';
  Result.Body := BuildOpenAIChatRequestJSON(Messages, Tools, FModel, FStream,
    FTemperature, FMaxTokens, FToolChoice, FTopP, FStop,
    FSeed, FFrequencyPenalty, FPresencePenalty);
  FLastRequestJSON := Result.Body;
  if FAPIKey <> '' then
    AppendLLMHeader(Result.Headers, 'Authorization', 'Bearer ' + FAPIKey);
  AppendLLMHeader(Result.Headers, 'Content-Type', 'application/json');
end;

function TOpenAICompatProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
begin
  Result := ChatCompletionOpts(Messages, Tools, DefaultCompletionOptions);
end;

function TOpenAICompatProvider.ChatCompletionOpts(const Messages: array of TMessage;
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
  StErr: string;
  LAttempt: Integer;   { K70：已用重试次数（额外尝试） }
  LBody: string;
  LHintMs: Int64;      { K74：Retry-After 提示（<0 = 无） }
  LHint: ISSERetryHint;
  LAuthRefreshed: Boolean; { B8：本调用 401 刷新仅一次（codex 单次形） }
begin
  if FTransport = nil then
    raise ELLMError.CreateEx(lecTransport,
      'openai_compat: no transport; SetTransport or SetScriptedResponse');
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
    { K63 真流式：transport 支持 OpenSSE 且开流 → 活读直通，不经整包缓冲。
      Scripted/Mock transport 不挂 OpenSSE，自然落回缓冲路径（既有测试零回归）。
      K74：非 200 时 Retry-After 头经读侧 ISSERetryHint 透出（http.OpenSSE
      非 200 确定性收敛）。 }
    if FStream and (FTransport.QueryInterface(ILLMStreamTransport, ST) = 0) then
    begin
      { K70 活流头前韧性：有界自动重试，仅限零字节交付安全域——
        OpenSSE 发起失败（无响应头 ⟺ 读侧零字节）与可重试状态码
        （429/5xx：错误 reader 整体丢弃，重开=全新管道零污染）。
        进入泵后的头后中断绝不重试（K69 诚实失败语义）。
        锚 AI SDK「no chunks sent yet」契约 / codex stream_max_retries
        指数退避 / grok-build RetryPolicy::server 分类 }
      LAttempt := 0;
      LAuthRefreshed := False;
      while True do
      begin
        if not ST.OpenSSE(Req, StStatus, StReader, StErr) then
        begin
          if LAttempt < FMaxStreamRetries then
          begin
            Inc(LAttempt);
            StReader := nil;
            platform_thread_sleep_ns(UInt64(
              LLMRetryBackoffMs(LAttempt, FStreamRetryBaseMs)) * 1000000);
            Continue;
          end;
          raise ELLMError.CreateEx(lecTransport, StErr);
        end;
        if StStatus <> 200 then
        begin
          LBody := DrainReaderText(StReader);
          { B8 401 认证刷新：首见 401 且 env 轮换出新 key → 重建请求立即重试
            一次（无退避——非拥塞；不占 K70 预算）；未轮换 → 终态点名 env }
          if (StStatus = 401) and (not LAuthRefreshed) and RefreshAPIKey then
          begin
            LAuthRefreshed := True;
            StReader := nil;
            Req := BuildOutbound(Messages, Tools);
            FLastRequest := Req;
            Continue;
          end;
          { K74：Retry-After 头提示探测（读侧能力面；无装饰 = -1 回退退避） }
          LHintMs := -1;
          if (StReader <> nil) and
            (StReader.QueryInterface(ISSERetryHint, LHint) = 0) then
            LHintMs := LHint.LastRetryAfterMs;
          if (LAttempt < FMaxStreamRetries) and LLMStatusIsRetryable(StStatus) then
          begin
            Inc(LAttempt);
            StReader := nil;
            platform_thread_sleep_ns(UInt64(
              LLMStreamRetryDelayMs(LAttempt, FStreamRetryBaseMs,
              LHintMs)) * 1000000);
            Continue;
          end;
          RaiseStatusError(StStatus, LBody, LHintMs);
        end;
        Result := TOPenAILSSECompletion.Create(StReader);
        Exit;
      end;
    end;
    Resp := FTransport.RoundTrip(Req);
    if Resp.Status = 401 then
    begin
      { B8 整包路径同语义：刷新出新 key → 重建请求再打一次；幂等单次
        （RefreshAPIKey 二调恒 False，无需旗标） }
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
      Ok := ParseOpenAISSE(Resp.Body, Acc, Err)
    else
      Ok := ParseOpenAINonStream(Resp.Body, Acc, Err);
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

function TOpenAICompatProvider.APIKey: string;
begin
  Result := FAPIKey;
end;

function TOpenAICompatProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0].Id := FModel;
  Result[0].DisplayName := 'OpenAI Compat: ' + FModel;
end;

procedure EnsureOpenAICompatRegistered(const AModel: string);
var
  P: TLLMProvider;
begin
  if ProviderRegistered('openai_compat') then
    Exit;
  P := TOpenAICompatProvider.Create(AModel);
  RegisterProvider('openai_compat', P);
  RegisterProvider('openai', P);
end;

end.
