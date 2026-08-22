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
    function ChatURL: string;
    function BuildOutbound(const Messages: array of TMessage;
      const Tools: array of TToolSpec): TLLMHttpRequest;
    function EffectiveOptions(const Options: TCompletionOptions): TCompletionOptions;
  public
    constructor Create(const AModel: string = 'gpt-4o-mini');
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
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
    SetLength(Acc, N + 1);
    Acc[N] := D;
    Inc(N);
  end;
  Content := ViewToStr(Msg.ObjectGet('content').AsStr);
  if Content <> '' then
  begin
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := Content;
    SetLength(Acc, N + 1);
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
      SetLength(Acc, N + 1);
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
        SetLength(Acc, N + 1);
        Acc[N] := D;
        Inc(N);
      end;
      D := EmptyStreamDelta;
      D.Kind := sdkToolUseEnd;
      D.ToolId := ViewToStr(TC.ObjectGet('id').AsStr);
      D.ToolName := ViewToStr(Fn.ObjectGet('name').AsStr);
      D.ToolIndex := J;
      D.ToolInput := TOwnedJson(TArgs);
      SetLength(Acc, N + 1);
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
  SetLength(Acc, N + 1);
  Acc[N] := D;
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
      SetLength(Acc, N + 1);
      Acc[N] := D;
      Inc(N);
      Buckets[I].Ended := True;
    end;
  end;
end;

function ParseOpenAISSE(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
var
  Payloads: TSSEDataArray;
  I, J, N, Bi, TIdx: Integer;
  Doc: IJsonDocument;
  Root, Choices, Choice, Delta, Usage, TCalls, TC, Fn: TJsonValue;
  Frag, Reason, Tid, TName, TArgs, ErrCode, ErrMsg: string;
  D: TStreamDelta;
  SawEnd: Boolean;
  Buckets: TToolBucketArray;
  PendingUsage: TTokenUsage;
  HasPendingUsage: Boolean;
  PendingFinish: TFinishReason;
  HasPendingFinish: Boolean;
  ChunkUsage: TTokenUsage;
begin
  Result := False;
  Err := '';
  Acc := nil;
  N := 0;
  SawEnd := False;
  Buckets := nil;
  HasPendingUsage := False;
  PendingUsage := EmptyUsage;
  HasPendingFinish := False;
  PendingFinish := frStop;
  Payloads := ParseSSEDataPayloads(Body);
  for I := 0 to High(Payloads) do
  begin
    Doc := JsonParse(Payloads[I]);
    if Doc.HasError then
    begin
      Err := 'openai sse chunk json error';
      Exit;
    end;
    Root := Doc.Root;
    if not Root.IsObject then
      Continue;
    { mid-stream error 帧 → sdkError（对标 opencode / 官方 error object） }
    if ExtractOpenAIErrorFields(Root, ErrCode, ErrMsg) then
    begin
      D := EmptyStreamDelta;
      D.Kind := sdkError;
      D.ErrorCode := ErrCode;
      if D.ErrorCode = '' then
        D.ErrorCode := 'openai_error';
      D.ErrorMessage := ErrMsg;
      D.Done := True;
      SetLength(Acc, N + 1);
      Acc[N] := D;
      Inc(N);
      Err := ErrMsg;
      if Err = '' then
        Err := ErrCode;
      Result := True; { Acc 已含 error；调用方据此 raise / 展示 }
      Exit;
    end;
    { usage 可出现在任意 chunk（含 include_usage 尾包）；后写覆盖 }
    Usage := Root.ObjectGet('usage');
    if MapOpenAIUsage(Usage, ChunkUsage) then
    begin
      PendingUsage := ChunkUsage;
      HasPendingUsage := True;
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
        SetLength(Acc, N + 1);
        Acc[N] := D;
        Inc(N);
      end;
      Frag := ViewToStr(Delta.ObjectGet('content').AsStr);
      if Frag <> '' then
      begin
        D := EmptyStreamDelta;
        D.Kind := sdkTextDelta;
        D.Text := Frag;
        SetLength(Acc, N + 1);
        Acc[N] := D;
        Inc(N);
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
          Bi := FindOrAddBucket(Buckets, TIdx);
          Tid := ViewToStr(TC.ObjectGet('id').AsStr);
          if Tid <> '' then
            Buckets[Bi].Id := Tid;
          Fn := TC.ObjectGet('function');
          TArgs := '';
          if Fn.IsObject then
          begin
            TName := ViewToStr(Fn.ObjectGet('name').AsStr);
            if TName <> '' then
              Buckets[Bi].Name := TName;
            TArgs := ViewToStr(Fn.ObjectGet('arguments').AsStr);
            if TArgs <> '' then
              Buckets[Bi].ArgsB.AppendStr(TArgs);
          end;
          if not Buckets[Bi].Started then
          begin
            if (Buckets[Bi].Id <> '') or (Buckets[Bi].Name <> '') then
            begin
              D := EmptyStreamDelta;
              D.Kind := sdkToolUseStart;
              D.ToolId := Buckets[Bi].Id;
              D.ToolName := Buckets[Bi].Name;
              D.ToolIndex := Buckets[Bi].Index;
              SetLength(Acc, N + 1);
              Acc[N] := D;
              Inc(N);
              Buckets[Bi].Started := True;
            end;
          end;
          if TArgs <> '' then
          begin
            D := EmptyStreamDelta;
            D.Kind := sdkToolUseDelta;
            D.ToolId := Buckets[Bi].Id;
            D.ToolName := Buckets[Bi].Name;
            D.ToolIndex := Buckets[Bi].Index;
            D.ToolArgsFrag := TArgs;
            SetLength(Acc, N + 1);
            Acc[N] := D;
            Inc(N);
          end;
        end;
      end;
      Reason := ViewToStr(Choice.ObjectGet('finish_reason').AsStr);
      if Reason <> '' then
      begin
        PendingFinish := MapOpenAIFinish(Reason);
        HasPendingFinish := True;
        FlushOpenToolBuckets(Acc, N, Buckets);
        D := EmptyStreamDelta;
        D.Kind := sdkMessageEnd;
        D.FinishReason := PendingFinish;
        D.Done := True;
        if HasPendingUsage then
        begin
          D.HasUsage := True;
          D.Usage := PendingUsage;
        end;
        SetLength(Acc, N + 1);
        Acc[N] := D;
        Inc(N);
        SawEnd := True;
      end;
    end
    else if HasPendingUsage and SawEnd and (N > 0) and
      (Acc[N - 1].Kind = sdkMessageEnd) then
    begin
      { 尾包只有 usage（stream_options.include_usage）：回填 message_end }
      Acc[N - 1].HasUsage := True;
      Acc[N - 1].Usage := PendingUsage;
    end;
  end;
  if not SawEnd then
  begin
    FlushOpenToolBuckets(Acc, N, Buckets);
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    if HasPendingFinish then
      D.FinishReason := PendingFinish
    else
      D.FinishReason := frStop;
    D.Done := True;
    if HasPendingUsage then
    begin
      D.HasUsage := True;
      D.Usage := PendingUsage;
    end;
    SetLength(Acc, N + 1);
    Acc[N] := D;
  end
  else if HasPendingUsage and (N > 0) and (Acc[N - 1].Kind = sdkMessageEnd) and
    (not Acc[N - 1].HasUsage) then
  begin
    Acc[N - 1].HasUsage := True;
    Acc[N - 1].Usage := PendingUsage;
  end;
  Result := True;
end;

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
  FAPIKey := '';
  FLastRequestJSON := '';
  FLastRequest := EmptyLLMRequest;
end;

procedure TOpenAICompatProvider.SetAPIKey(const Key: string);
begin
  FAPIKey := Key;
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
    Resp := FTransport.RoundTrip(Req);
    if Resp.Status <> 200 then
    begin
      RetryMs := ParseRetryAfterMs(Resp.Headers);
      raise MapHttpStatusToLLMError(Resp.Status, Resp.Body, RetryMs);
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
