unit code888.provider.anthropic;
{**
 * anthropic_messages 适配器（D28 / Phase 2）：Messages API 映射。
 * 门测：脚本化响应体（无公网）；非流式 + event-stream → StreamDelta。
 * 禁止 uses FPC SysUtils / Classes。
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
  code888.provider.transport,
  code888.version;

type
  TAnthropicMessagesProvider = class(TInterfacedObject, TLLMProvider)
  private
    FAPIKey: string;
    { B8：key 来源 env 名（装配层写入；空 = 无刷新源） }
    FKeyEnvName: string;
    FBaseURL: string;
    FModel: string;
    FStream: Boolean;
    FMaxTokens: Integer;
    FTemperature: Double;
    FToolChoice: TToolChoice;
    FTopP: Double;
    FStop: TStopSequences;
    FTopK: Integer;
    FTransport: ILLMTransport;
    FLastRequestJSON: string;
    FLastRequest: TLLMHttpRequest;
    { K70 活流头前重试预算与退避基准（默认 2 次 / 500ms，锚 AI SDK 默认） }
    FMaxStreamRetries: Integer;
    FStreamRetryBaseMs: Int64;
    function MessagesURL: string;
    function BuildOutbound(const Messages: array of TMessage;
      const Tools: array of TToolSpec): TLLMHttpRequest;
    function EffectiveOptions(const Options: TCompletionOptions): TCompletionOptions;
    { B8：终态错误单源抛出（401 点名 key env） }
    procedure RaiseStatusError(AStatus: Integer; const ABody: string;
      AHintMs: Int64);
  public
    constructor Create(const AModel: string = 'claude-sonnet-4-20250514');
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    procedure SetModel(const AModel: string);
    procedure SetStream(AStream: Boolean);
    procedure SetMaxTokens(AMax: Integer);
    procedure SetTemperature(ATemp: Double);
    procedure SetToolChoice(const AChoice: TToolChoice);
    procedure SetTopP(ATopP: Double);
    procedure SetStop(const AStop: TStopSequences);
    procedure SetTopK(ATopK: Integer);
    procedure SetCompletionOptions(const Options: TCompletionOptions);
    procedure SetTransport(const ATransport: ILLMTransport);
    { K70 活流头前重试策略：AMaxRetries=额外尝试次数（0=关闭），
      ABaseMs=指数退避基准。仅作用于 OpenSSE 发起失败与可重试状态码
      （429/5xx）；进入泵后的头后中断绝不重试（K69 语义） }
    procedure SetStreamRetryPolicy(AMaxRetries: Integer; ABaseMs: Int64);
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
    property MaxTokens: Integer read FMaxTokens;
    property Temperature: Double read FTemperature;
    property ToolChoice: TToolChoice read FToolChoice;
    property TopP: Double read FTopP;
    property Stop: TStopSequences read FStop;
    property Transport: ILLMTransport read FTransport;
  end;

function BuildAnthropicMessagesRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AMaxTokens: Integer; AStream: Boolean;
  ATemperature: Double = CTempUnset): string; overload;
function BuildAnthropicMessagesRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AMaxTokens: Integer; AStream: Boolean; ATemperature: Double;
  const AToolChoice: TToolChoice): string; overload;
function BuildAnthropicMessagesRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AMaxTokens: Integer; AStream: Boolean; ATemperature: Double;
  const AToolChoice: TToolChoice; ATopP: Double;
  const AStop: TStopSequences): string; overload;
function BuildAnthropicMessagesRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AMaxTokens: Integer; AStream: Boolean; ATemperature: Double;
  const AToolChoice: TToolChoice; ATopP: Double;
  const AStop: TStopSequences; ATopK: Integer): string; overload;
function ParseAnthropicNonStream(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
function ParseAnthropicSSE(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
procedure EnsureAnthropicMessagesRegistered(
  const AModel: string = 'claude-sonnet-4-20250514');

implementation

uses
  nextpas.core.http.sse,
  nextpas.core.io.intf,
  nextpas.core.platform.thread;

const
  CDefaultMaxTokens = CODE888_PROVIDER_ANTHROPIC_DEFAULT_MAX_TOKENS;
  CAnthropicVersion = '2023-06-01';

type
  { K64 真流式：SSE payload → StreamDelta 单引擎（与刀 63 openai mapper 同构）。
    ParseAnthropicSSE 与活流 TAnthropicLSSECompletion 共用，两路逐 delta 等价。
    anthropic 协议差异（对照 openai）：usage 在 message_start/message_delta 右偏合并、
    先于 message_stop 到达 → 无需扣帧；流尾 = message_stop 或 EOF（无 [DONE]），
    EOF 缺 message_stop 时 Finish 合成 end；空流（无任何 delta）= 整包语义失败。
    Handle False = 流中止（error 帧 → sdkError 已入列 / chunk json 错 → 合成 sdkError）。
    锚三家：codex/grok-build eventsource_stream 字节流增量、opencode chunk 消费 }
  TAnthropicStreamMapper = class
  private
    FCurToolId, FCurToolName: string;
    { P8: 碎片用 Builder 累积，避免逐 chunk 字符串拼接 O(n²) }
    FCurToolArgsB: IStringBuilder;
    FPendingStop: TFinishReason;
    FPendingUsage: TTokenUsage;
    FHasPendingUsage: Boolean;
    FAll: TStreamDeltaArray;
    FCount, FReported: Integer;
    FErr: string;
    FStopped: Boolean;    { Handle False 后置位；Finish 只封口不合成 }
    FSealed: Boolean;
    FStreamError: Boolean;{ True=error 帧中止（整包 Result=True）；False=json 错 }
    procedure SynthError(const ACode, AMsg: string);
    procedure Emit(const D: TStreamDelta);
  public
    constructor Create;
    { 喂一个 data payload（JSON 文本）；False = 流应中止 }
    function Handle(const APayload: string): Boolean;
    { EOF 收束：合成缺失 end（幂等） }
    procedure Finish;
    { 取走已定稿的下一个 delta；无货返回 False }
    function TakeNext(out Delta: TStreamDelta): Boolean;
    property Err: string read FErr;
    property StreamError: Boolean read FStreamError;
  end;

  { K64 活流 completion：feeder+reader+mapper 泵（与刀 63 openai 泵同构；
    差异仅 [DONE] 只跳过不封口——anthropic 协议尾是 message_stop/EOF）。
    语义偏差（已记录）：mid-stream 错误缓冲版走 raise，活流版以 sdkError
    delta 收束后 False——观察者可先收到部分内容再收错误。 }
  TAnthropicLSSECompletion = class(TInterfacedObject, ILLMCompletion)
  private
    FReader: IReader;
    FFeeder: TSSEFeeder;
    FMapper: TAnthropicStreamMapper;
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

function BuildAnthropicMessagesRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AMaxTokens: Integer; AStream: Boolean; ATemperature: Double): string;
begin
  Result := BuildAnthropicMessagesRequestJSON(Messages, Tools, AModel,
    AMaxTokens, AStream, ATemperature, UnsetToolChoice, CTopPUnset, nil, 0);
end;

function BuildAnthropicMessagesRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AMaxTokens: Integer; AStream: Boolean; ATemperature: Double;
  const AToolChoice: TToolChoice): string;
begin
  Result := BuildAnthropicMessagesRequestJSON(Messages, Tools, AModel,
    AMaxTokens, AStream, ATemperature, AToolChoice, CTopPUnset, nil, 0);
end;

function BuildAnthropicMessagesRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AMaxTokens: Integer; AStream: Boolean; ATemperature: Double;
  const AToolChoice: TToolChoice; ATopP: Double;
  const AStop: TStopSequences): string;
begin
  Result := BuildAnthropicMessagesRequestJSON(Messages, Tools, AModel,
    AMaxTokens, AStream, ATemperature, AToolChoice, ATopP, AStop, 0);
end;

function BuildAnthropicMessagesRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AMaxTokens: Integer; AStream: Boolean; ATemperature: Double;
  const AToolChoice: TToolChoice; ATopP: Double;
  const AStop: TStopSequences; ATopK: Integer): string;
var
  B: IJsonBuilder;
  I, J: Integer;
  SysAcc, Role, Args, Txt: string;
  LMime, LB64: string;
  MaxT: Integer;
  WroteBlock: Boolean;
begin
  if AMaxTokens <= 0 then
    MaxT := CDefaultMaxTokens
  else
    MaxT := AMaxTokens;
  SysAcc := '';
  B := JsonBuilder(1024);
  B.BeginObject;
  B.Key('model'); B.Str(AModel);
  B.Key('max_tokens'); B.Int(MaxT); { Anthropic 必填 }
  B.Key('stream'); B.Bool(AStream);
  if TemperatureIsSet(ATemperature) then
  begin
    B.Key('temperature'); B.Float(ATemperature);
  end;
  if TopPIsSet(ATopP) then
  begin
    B.Key('top_p'); B.Float(ATopP);
  end;
  if ATopK > 0 then
  begin
    B.Key('top_k'); B.Int(ATopK);
  end;
  if Length(AStop) > 0 then
  begin
    B.Key('stop_sequences');
    B.BeginArray;
    for I := 0 to High(AStop) do
      B.Str(AStop[I]);
    B.EndArray;
  end;
  { tool_choice：auto→(type:auto)；required→any；none→(type:none)；named→tool }
  if ToolChoiceIsSet(AToolChoice) then
  begin
    B.Key('tool_choice');
    B.BeginObject;
    case AToolChoice.Kind of
      tckAuto:
        begin
          B.Key('type'); B.Str('auto');
        end;
      tckNone:
        begin
          B.Key('type'); B.Str('none');
        end;
      tckRequired:
        begin
          B.Key('type'); B.Str('any');
        end;
      tckNamed:
        begin
          B.Key('type'); B.Str('tool');
          B.Key('name'); B.Str(AToolChoice.Name);
        end;
    else
      B.Key('type'); B.Str('auto');
    end;
    B.EndObject;
  end;
  B.Key('messages');
  B.BeginArray;
  for I := 0 to High(Messages) do
  begin
    if Messages[I].Role = mrSystem then
    begin
      if SysAcc <> '' then
        SysAcc := SysAcc + #10;
      SysAcc := SysAcc + MessageTextContent(Messages[I]);
      Continue;
    end;
    { Anthropic：tool_result 必须在 user content 块；mrTool → role=user }
    case Messages[I].Role of
      mrUser: Role := 'user';
      mrAssistant: Role := 'assistant';
      mrTool: Role := 'user';
    else
      Role := 'user';
    end;
    B.BeginObject;
    B.Key('role'); B.Str(Role);
    B.Key('content');
    B.BeginArray;
    WroteBlock := False;
    for J := 0 to High(Messages[I].Parts) do
    begin
      case Messages[I].Parts[J].Kind of
        pkText:
          begin
            Txt := Messages[I].Parts[J].Text;
            if Txt <> '' then
            begin
              B.BeginObject;
              B.Key('type'); B.Str('text');
              B.Key('text'); B.Str(Txt);
              B.EndObject;
              WroteBlock := True;
            end;
          end;
        pkThinking:
          begin
            { 原生 thinking 块（对标 opencode anthropic-messages）；签名/budget 产品面后移 }
            Txt := Messages[I].Parts[J].Text;
            if Txt <> '' then
            begin
              B.BeginObject;
              B.Key('type'); B.Str('thinking');
              B.Key('thinking'); B.Str(Txt);
              B.EndObject;
              WroteBlock := True;
            end;
          end;
        pkToolUse:
          begin
            { assistant tool_use content block }
            B.BeginObject;
            B.Key('type'); B.Str('tool_use');
            B.Key('id'); B.Str(Messages[I].Parts[J].ToolUse.Id);
            B.Key('name'); B.Str(Messages[I].Parts[J].ToolUse.Name);
            Args := string(Messages[I].Parts[J].ToolUse.Input);
            if Args = '' then
              Args := '{}';
            B.Key('input'); B.RawJson(Args);
            B.EndObject;
            WroteBlock := True;
          end;
        pkToolResult:
          begin
            { user tool_result content block（Messages 原生） }
            B.BeginObject;
            B.Key('type'); B.Str('tool_result');
            B.Key('tool_use_id'); B.Str(Messages[I].Parts[J].ToolResult.Id);
            B.Key('content'); B.Str(ToolResultText(Messages[I].Parts[J].ToolResult));
            if not Messages[I].Parts[J].ToolResult.Ok then
            begin
              B.Key('is_error'); B.Bool(True);
            end;
            B.EndObject;
            WroteBlock := True;
          end;
        pkImage:
          begin
            { 刀 56：base64 image block（data URI 拆 mime+载荷；白名单外跳过） }
            if SplitImageDataUri(Messages[I].Parts[J].ImageRef, LMime, LB64) then
            begin
              B.BeginObject;
              B.Key('type'); B.Str('image');
              B.Key('source');
              B.BeginObject;
              B.Key('type'); B.Str('base64');
              B.Key('media_type'); B.Str(LMime);
              B.Key('data'); B.Str(LB64);
              B.EndObject;
              B.EndObject;
              WroteBlock := True;
            end;
          end;
      end;
    end;
    if not WroteBlock then
    begin
      B.BeginObject;
      B.Key('type'); B.Str('text');
      B.Key('text'); B.Str('');
      B.EndObject;
    end;
    B.EndArray;
    B.EndObject;
  end;
  B.EndArray;
  if SysAcc <> '' then
  begin
    B.Key('system'); B.Str(SysAcc);
  end;
  if Length(Tools) > 0 then
  begin
    B.Key('tools');
    B.BeginArray;
    for I := 0 to High(Tools) do
    begin
      B.BeginObject;
      B.Key('name'); B.Str(Tools[I].Name);
      if Tools[I].Description <> '' then
      begin
        B.Key('description'); B.Str(Tools[I].Description);
      end;
      if string(Tools[I].Input) <> '' then
      begin
        B.Key('input_schema'); B.RawJson(string(Tools[I].Input));
      end
      else
      begin
        B.Key('input_schema'); B.RawJson('{"type":"object","properties":{}}');
      end;
      B.EndObject;
    end;
    B.EndArray;
  end;
  B.EndObject;
  Result := B.ToString;
end;

function MapAnthropicStop(const S: string): TFinishReason;
var
  L: string;
begin
  L := LowerCase(S);
  if (L = 'end_turn') or (L = 'stop_sequence') or (L = '') then
    Result := frStop
  else if L = 'max_tokens' then
    Result := frLength
  else if L = 'tool_use' then
    Result := frToolCalls
  else
    Result := frUnknown;
end;

{ 对标 opencode anthropic-messages mapUsage：
  input_tokens = non-cached；cache_* 另计；InputTokens = 三者之和；不臆造 }
function MapAnthropicUsage(const Usage: TJsonValue; out U: TTokenUsage): Boolean;
var
  NonCached, CacheRead, CacheWrite, OutTok: Int64;
begin
  Result := False;
  U := EmptyUsage;
  if not Usage.IsObject then
    Exit;
  NonCached := 0;
  CacheRead := 0;
  CacheWrite := 0;
  OutTok := 0;
  if Usage.ObjectHas('input_tokens') then
    NonCached := Usage.ObjectGet('input_tokens').AsInt;
  if Usage.ObjectHas('cache_read_input_tokens') then
    CacheRead := Usage.ObjectGet('cache_read_input_tokens').AsInt;
  if Usage.ObjectHas('cache_creation_input_tokens') then
    CacheWrite := Usage.ObjectGet('cache_creation_input_tokens').AsInt;
  if Usage.ObjectHas('output_tokens') then
    OutTok := Usage.ObjectGet('output_tokens').AsInt;
  U.NonCachedInputTokens := NonCached;
  U.CacheReadInputTokens := CacheRead;
  U.CacheWriteInputTokens := CacheWrite;
  U.InputTokens := NonCached + CacheRead + CacheWrite;
  U.OutputTokens := OutTok;
  U.TotalTokens := U.InputTokens + U.OutputTokens;
  { Anthropic 不拆 reasoning；ReasoningTokens 保持 0 }
  Result := True;
end;

{ message_start + message_delta 右偏合并（opencode mergeUsage）。
  注意：调用方可能把同一变量既作 Left 又作 out — 必须先拷贝 Left。 }
function MergeAnthropicUsage(const Left: TTokenUsage; LeftOk: Boolean;
  const Right: TTokenUsage; RightOk: Boolean; out U: TTokenUsage): Boolean;
var
  L: TTokenUsage;
begin
  Result := LeftOk or RightOk;
  L := Left; { 防 alias：U:=Empty 会清掉与 Left 同址的 PendingUsage }
  U := EmptyUsage;
  if not Result then
    Exit;
  if not LeftOk then
  begin
    U := Right;
    Exit;
  end;
  if not RightOk then
  begin
    U := L;
    Exit;
  end;
  { 右偏：right 非零字段优先；input 分解重算 inclusive }
  if Right.NonCachedInputTokens <> 0 then
    U.NonCachedInputTokens := Right.NonCachedInputTokens
  else
    U.NonCachedInputTokens := L.NonCachedInputTokens;
  if Right.CacheReadInputTokens <> 0 then
    U.CacheReadInputTokens := Right.CacheReadInputTokens
  else
    U.CacheReadInputTokens := L.CacheReadInputTokens;
  if Right.CacheWriteInputTokens <> 0 then
    U.CacheWriteInputTokens := Right.CacheWriteInputTokens
  else
    U.CacheWriteInputTokens := L.CacheWriteInputTokens;
  U.InputTokens := U.NonCachedInputTokens + U.CacheReadInputTokens +
    U.CacheWriteInputTokens;
  if Right.OutputTokens <> 0 then
    U.OutputTokens := Right.OutputTokens
  else
    U.OutputTokens := L.OutputTokens;
  U.TotalTokens := U.InputTokens + U.OutputTokens;
end;

function ParseAnthropicNonStream(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
var
  Doc: IJsonDocument;
  Root, Content, Block, Usage: TJsonValue;
  I: UInt32;
  N: Integer;
  Typ, Text, Stop: string;
  D: TStreamDelta;
begin
  Result := False;
  Err := '';
  Acc := nil;
  N := 0;
  Doc := JsonParse(Body);
  if Doc.HasError then
  begin
    Err := 'anthropic json parse error';
    Exit;
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    Err := 'anthropic root not object';
    Exit;
  end;
  Content := Root.ObjectGet('content');
  if Content.IsArray then
  begin
    for I := 0 to Content.ArrayLen - 1 do
    begin
      Block := Content.ArrayGet(I);
      Typ := ViewToStr(Block.ObjectGet('type').AsStr);
      if Typ = 'text' then
      begin
        Text := ViewToStr(Block.ObjectGet('text').AsStr);
        if Text <> '' then
        begin
          D := EmptyStreamDelta;
          D.Kind := sdkTextDelta;
          D.Text := Text;
          if N = Length(Acc) then
            if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
          Acc[N] := D;
          Inc(N);
        end;
      end
      else if Typ = 'thinking' then
      begin
        Text := ViewToStr(Block.ObjectGet('thinking').AsStr);
        if Text <> '' then
        begin
          D := EmptyStreamDelta;
          D.Kind := sdkThinkingDelta;
          D.Text := Text;
          if N = Length(Acc) then
            if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
          Acc[N] := D;
          Inc(N);
        end;
      end
      else if Typ = 'tool_use' then
      begin
        D := EmptyStreamDelta;
        D.Kind := sdkToolUseStart;
        D.ToolId := ViewToStr(Block.ObjectGet('id').AsStr);
        D.ToolName := ViewToStr(Block.ObjectGet('name').AsStr);
        if N = Length(Acc) then
          if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
        Acc[N] := D;
        Inc(N);
        { input：对象 JsonStringify；Fold 只认 tool_use_end.ToolInput }
        Text := '';
        if Block.ObjectHas('input') then
        begin
          if Block.ObjectGet('input').IsStr then
            Text := ViewToStr(Block.ObjectGet('input').AsStr)
          else if Block.ObjectGet('input').IsObject or Block.ObjectGet('input').IsArray then
            Text := JsonStringify(Block.ObjectGet('input'))
          else
            Text := ViewToStr(Block.ObjectGet('input').AsStr);
          if Text = '' then
            Text := '{}';
          D := EmptyStreamDelta;
          D.Kind := sdkToolUseDelta;
          D.ToolId := ViewToStr(Block.ObjectGet('id').AsStr);
          D.ToolName := ViewToStr(Block.ObjectGet('name').AsStr);
          D.ToolArgsFrag := Text;
          if N = Length(Acc) then
            if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
          Acc[N] := D;
          Inc(N);
        end;
        D := EmptyStreamDelta;
        D.Kind := sdkToolUseEnd;
        D.ToolId := ViewToStr(Block.ObjectGet('id').AsStr);
        D.ToolName := ViewToStr(Block.ObjectGet('name').AsStr);
        if Text <> '' then
          D.ToolInput := TOwnedJson(Text)
        else
          D.ToolInput := TOwnedJson('{}');
        if N = Length(Acc) then
          if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
        Acc[N] := D;
        Inc(N);
      end;
    end;
  end;
  Stop := ViewToStr(Root.ObjectGet('stop_reason').AsStr);
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := MapAnthropicStop(Stop);
  D.Done := True;
  Usage := Root.ObjectGet('usage');
  if MapAnthropicUsage(Usage, D.Usage) then
    D.HasUsage := True;
  if N = Length(Acc) then
    if Length(Acc) = 0 then SetLength(Acc, 8) else SetLength(Acc, Length(Acc) * 2);
  Acc[N] := D;
  Inc(N);
  SetLength(Acc, N);
  Result := True;
end;

{ ---- K64 TAnthropicStreamMapper / TAnthropicLSSECompletion ---- }

constructor TAnthropicStreamMapper.Create;
begin
  inherited Create;
  FCurToolId := '';
  FCurToolName := '';
  FCurToolArgsB := MakeStringBuilder(256);
  FPendingStop := frStop;
  FPendingUsage := EmptyUsage;
  FHasPendingUsage := False;
  FAll := nil;
  FCount := 0;
  FReported := 0;
  FErr := '';
  FStopped := False;
  FSealed := False;
  FStreamError := False;
end;

procedure TAnthropicStreamMapper.Emit(const D: TStreamDelta);
begin
  if FCount = Length(FAll) then
    if Length(FAll) = 0 then
      SetLength(FAll, 8)
    else
      SetLength(FAll, Length(FAll) * 2);
  FAll[FCount] := D;
  Inc(FCount);
end;

procedure TAnthropicStreamMapper.SynthError(const ACode, AMsg: string);
var
  D: TStreamDelta;
begin
  D := EmptyStreamDelta;
  D.Kind := sdkError;
  D.ErrorCode := ACode;
  if D.ErrorCode = '' then
    D.ErrorCode := 'anthropic_error';
  D.ErrorMessage := AMsg;
  if D.ErrorMessage = '' then
    D.ErrorMessage := D.ErrorCode;
  D.Done := True;
  Emit(D);
  FStopped := True;
end;

function TAnthropicStreamMapper.Handle(const APayload: string): Boolean;
var
  Doc: IJsonDocument;
  Root, Delta, Usage, Block, Msg: TJsonValue;
  Typ, DTyp, Frag, Stop, ErrCode, ErrMsg: string;
  ChunkOk: Boolean;
  ChunkUsage: TTokenUsage;
  D: TStreamDelta;
begin
  Result := True;
  Doc := JsonParse(APayload);
  if Doc.HasError then
  begin
    FErr := 'anthropic sse json error';
    SynthError('protocol_malformed', FErr);
    Exit(False);
  end;
  Root := Doc.Root;
  if not Root.IsObject then
    Exit;
  Typ := ViewToStr(Root.ObjectGet('type').AsStr);
  if Typ = 'message_start' then
  begin
    { message.usage 常带 input/cache；与 message_delta 右偏合并 }
    Msg := Root.ObjectGet('message');
    if Msg.IsObject then
    begin
      Usage := Msg.ObjectGet('usage');
      ChunkOk := MapAnthropicUsage(Usage, ChunkUsage);
      if ChunkOk then
      begin
        FHasPendingUsage := MergeAnthropicUsage(FPendingUsage, FHasPendingUsage,
          ChunkUsage, True, FPendingUsage);
      end;
    end;
  end
  else if Typ = 'content_block_start' then
  begin
    Block := Root.ObjectGet('content_block');
    if ViewToStr(Block.ObjectGet('type').AsStr) = 'tool_use' then
    begin
      FCurToolId := ViewToStr(Block.ObjectGet('id').AsStr);
      FCurToolName := ViewToStr(Block.ObjectGet('name').AsStr);
      FCurToolArgsB.Clear;
      D := EmptyStreamDelta;
      D.Kind := sdkToolUseStart;
      D.ToolId := FCurToolId;
      D.ToolName := FCurToolName;
      Emit(D);
    end;
  end
  else if Typ = 'content_block_delta' then
  begin
    Delta := Root.ObjectGet('delta');
    DTyp := ViewToStr(Delta.ObjectGet('type').AsStr);
    if DTyp = 'text_delta' then
    begin
      Frag := ViewToStr(Delta.ObjectGet('text').AsStr);
      if Frag <> '' then
      begin
        D := EmptyStreamDelta;
        D.Kind := sdkTextDelta;
        D.Text := Frag;
        Emit(D);
      end;
    end
    else if DTyp = 'thinking_delta' then
    begin
      Frag := ViewToStr(Delta.ObjectGet('thinking').AsStr);
      if Frag <> '' then
      begin
        D := EmptyStreamDelta;
        D.Kind := sdkThinkingDelta;
        D.Text := Frag;
        Emit(D);
      end;
    end
    else if DTyp = 'input_json_delta' then
    begin
      Frag := ViewToStr(Delta.ObjectGet('partial_json').AsStr);
      if Frag <> '' then
      begin
        FCurToolArgsB.AppendStr(Frag); { 累积；end 写入 ToolInput 供 Fold }
        D := EmptyStreamDelta;
        D.Kind := sdkToolUseDelta;
        D.ToolId := FCurToolId;
        D.ToolName := FCurToolName;
        D.ToolArgsFrag := Frag;
        Emit(D);
      end;
    end;
  end
  else if Typ = 'content_block_stop' then
  begin
    if FCurToolId <> '' then
    begin
      D := EmptyStreamDelta;
      D.Kind := sdkToolUseEnd;
      D.ToolId := FCurToolId;
      D.ToolName := FCurToolName;
      { FoldStreamDeltas 只信 ToolInput，不信 ToolArgsFrag }
      if FCurToolArgsB.Len > 0 then
        D.ToolInput := TOwnedJson(FCurToolArgsB.ToString)
      else
        D.ToolInput := TOwnedJson('{}');
      Emit(D);
      FCurToolId := '';
      FCurToolName := '';
      FCurToolArgsB.Clear;
    end;
  end
  else if Typ = 'message_delta' then
  begin
    Delta := Root.ObjectGet('delta');
    Stop := ViewToStr(Delta.ObjectGet('stop_reason').AsStr);
    if Stop <> '' then
      FPendingStop := MapAnthropicStop(Stop);
    Usage := Root.ObjectGet('usage');
    ChunkOk := MapAnthropicUsage(Usage, ChunkUsage);
    if ChunkOk then
      FHasPendingUsage := MergeAnthropicUsage(FPendingUsage, FHasPendingUsage,
        ChunkUsage, True, FPendingUsage);
  end
  else if Typ = 'message_stop' then
  begin
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := FPendingStop;
    D.Done := True;
    if FHasPendingUsage then
    begin
      D.HasUsage := True;
      D.Usage := FPendingUsage;
    end;
    Emit(D);
  end
  else if Typ = 'error' then
  begin
    { Anthropic stream error event → sdkError }
    ErrCode := '';
    ErrMsg := '';
    if Root.ObjectHas('error') then
    begin
      Block := Root.ObjectGet('error');
      if Block.IsObject then
      begin
        ErrCode := ViewToStr(Block.ObjectGet('type').AsStr);
        ErrMsg := ViewToStr(Block.ObjectGet('message').AsStr);
      end
      else if Block.IsStr then
        ErrMsg := ViewToStr(Block.AsStr);
    end;
    if ErrMsg = '' then
      ErrMsg := ViewToStr(Root.ObjectGet('message').AsStr);
    FErr := ErrMsg;
    if FErr = '' then
      FErr := ErrCode;
    FStreamError := True;
    SynthError(ErrCode, ErrMsg); { 兜底链与整包版一致 }
    Exit(False);
  end;
end;

procedure TAnthropicStreamMapper.Finish;
var
  D: TStreamDelta;
begin
  if FSealed then
    Exit;
  FSealed := True;
  { 中止只封口；空流由委托层判失败（整包既有语义）。
    anthropic usage 先于 message_stop → 无 openai 式扣帧，尾帧直接定稿。 }
  if FStopped or (FCount = 0) then
    Exit;
  if FAll[FCount - 1].Kind <> sdkMessageEnd then
  begin
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := FPendingStop;
    D.Done := True;
    if FHasPendingUsage then
    begin
      D.HasUsage := True;
      D.Usage := FPendingUsage;
    end;
    Emit(D);
  end;
end;

function TAnthropicStreamMapper.TakeNext(out Delta: TStreamDelta): Boolean;
begin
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

constructor TAnthropicLSSECompletion.Create(const AReader: IReader);
begin
  inherited Create;
  FReader := AReader;
  FFeeder := TSSEFeeder.Create;
  FMapper := TAnthropicStreamMapper.Create;
  FFinished := False;
  FCancelled := False;
  FCancelEmitted := False;
  { K69：能力探测——装饰 reader 才有头后中断语义 }
  if AReader.QueryInterface(ISSEErrorAware, FErrorAware) <> 0 then
    FErrorAware := nil;
end;

procedure TAnthropicLSSECompletion.FeedEvents(const Evs: TSSEventArray);
var
  I: Integer;
begin
  for I := 0 to High(Evs) do
  begin
    { 防御一致：[DONE] 非 anthropic 协议尾（尾=message_stop/EOF），仅跳过 }
    if IsSSEDonePayload(Evs[I].Data) then
      Continue;
    if not FMapper.Handle(Evs[I].Data) then
    begin
      FFinished := True; { 错误帧/json 错：sdkError 已入列，停止读 }
      Break;
    end;
  end;
end;

function TAnthropicLSSECompletion.NextDelta(out Delta: TStreamDelta): Boolean;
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
        FMapper.Finish;       { EOF 缺 message_stop 时合成 end（幂等） }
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

procedure TAnthropicLSSECompletion.Cancel;
begin
  FCancelled := True;
  FFinished := True;
  FReader := nil;
end;

function ParseAnthropicSSE(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
var
  M: TAnthropicStreamMapper;
  Payloads: TSSEDataArray;
  I, N: Integer;
  D: TStreamDelta;
begin
  { K64：整包路径委托同一 mapper 引擎（与活流逐 delta 等价）。
    error 帧 → StreamError=True（Result 保持 True，Acc 以 sdkError 收尾）；
    chunk json 错 / 空流 → Result=False（既有语义）。 }
  M := TAnthropicStreamMapper.Create;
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
  if Result and (Length(Acc) = 0) then
  begin
    Result := False; { 空流：无任何 delta 即协议失败（既有门测锚定） }
    if Err = '' then
      Err := 'anthropic sse produced no deltas';
  end;
end;

constructor TAnthropicMessagesProvider.Create(const AModel: string);
begin
  inherited Create;
  FModel := AModel;
  FBaseURL := 'https://api.anthropic.com';
  FStream := False;
  FMaxTokens := CDefaultMaxTokens;
  FTemperature := CTempUnset;
  FToolChoice := UnsetToolChoice;
  FTopP := CTopPUnset;
  FStop := nil;
  FTopK := 0;
  FTransport := nil;
  FMaxStreamRetries := 2;
  FStreamRetryBaseMs := 500;
  FAPIKey := '';
  FKeyEnvName := '';
  FLastRequestJSON := '';
  FLastRequest := EmptyLLMRequest;
end;

procedure TAnthropicMessagesProvider.SetAPIKey(const Key: string);
begin
  FAPIKey := Key;
end;

procedure TAnthropicMessagesProvider.SetKeyEnvName(const AName: string);
begin
  FKeyEnvName := AName;
end;

function TAnthropicMessagesProvider.RefreshAPIKey: Boolean;
var
  LNew: string;
begin
  Result := TryRefreshAPIKey(FKeyEnvName, FAPIKey, LNew);
  if Result then
    FAPIKey := LNew;
end;

procedure TAnthropicMessagesProvider.RaiseStatusError(AStatus: Integer;
  const ABody: string; AHintMs: Int64);
var
  LE: ELLMError;
begin
  LE := MapHttpStatusToLLMError(AStatus, ABody, AHintMs);
  if (AStatus = 401) and (FKeyEnvName <> '') then
    LE.Message := LE.Message + ' (check ' + FKeyEnvName + ')';
  raise LE;
end;

procedure TAnthropicMessagesProvider.SetBaseURL(const URL: string);
begin
  FBaseURL := URL;
end;

procedure TAnthropicMessagesProvider.SetModel(const AModel: string);
begin
  FModel := AModel;
end;

procedure TAnthropicMessagesProvider.SetStream(AStream: Boolean);
begin
  FStream := AStream;
end;

procedure TAnthropicMessagesProvider.SetMaxTokens(AMax: Integer);
begin
  if AMax <= 0 then
    FMaxTokens := CDefaultMaxTokens
  else
    FMaxTokens := AMax;
end;

procedure TAnthropicMessagesProvider.SetTemperature(ATemp: Double);
begin
  FTemperature := ATemp;
end;

procedure TAnthropicMessagesProvider.SetToolChoice(const AChoice: TToolChoice);
begin
  FToolChoice := AChoice;
end;

procedure TAnthropicMessagesProvider.SetTopP(ATopP: Double);
begin
  FTopP := ATopP;
end;

procedure TAnthropicMessagesProvider.SetStop(const AStop: TStopSequences);
begin
  FStop := AStop;
end;

procedure TAnthropicMessagesProvider.SetTopK(ATopK: Integer);
begin
  FTopK := ATopK;
end;

procedure TAnthropicMessagesProvider.SetCompletionOptions(
  const Options: TCompletionOptions);
begin
  if Options.Model <> '' then
    FModel := Options.Model;
  FTemperature := Options.Temperature;
  if Options.MaxTokens > 0 then
    FMaxTokens := Options.MaxTokens;
  if ToolChoiceIsSet(Options.ToolChoice) then
    FToolChoice := Options.ToolChoice;
  FTopP := Options.TopP;
  if Length(Options.Stop) > 0 then
    FStop := Options.Stop;
  if Options.TopK > 0 then
    FTopK := Options.TopK;
end;

function TAnthropicMessagesProvider.EffectiveOptions(
  const Options: TCompletionOptions): TCompletionOptions;
begin
  Result := Options;
  if Result.Model = '' then
    Result.Model := FModel;
  if not TemperatureIsSet(Result.Temperature) then
    Result.Temperature := FTemperature;
  if Result.MaxTokens <= 0 then
    Result.MaxTokens := FMaxTokens;
  if Result.MaxTokens <= 0 then
    Result.MaxTokens := CDefaultMaxTokens;
  if not ToolChoiceIsSet(Result.ToolChoice) then
    Result.ToolChoice := FToolChoice;
  if not TopPIsSet(Result.TopP) then
    Result.TopP := FTopP;
  if Length(Result.Stop) = 0 then
    Result.Stop := FStop;
  if Result.TopK <= 0 then
    Result.TopK := FTopK;
end;

procedure TAnthropicMessagesProvider.SetTransport(const ATransport: ILLMTransport);
begin
  FTransport := ATransport;
end;

procedure TAnthropicMessagesProvider.SetStreamRetryPolicy(AMaxRetries: Integer;
  ABaseMs: Int64);
begin
  if AMaxRetries < 0 then
    AMaxRetries := 0;
  FMaxStreamRetries := AMaxRetries;
  FStreamRetryBaseMs := ABaseMs;
end;

procedure TAnthropicMessagesProvider.SetScriptedResponse(AStatus: Integer;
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

procedure TAnthropicMessagesProvider.ClearScriptedResponse;
begin
  FTransport := nil;
end;

function TAnthropicMessagesProvider.MessagesURL: string;
begin
  Result := JoinProviderBaseURL(FBaseURL, 'https://api.anthropic.com',
    '/v1/messages');
end;

function TAnthropicMessagesProvider.BuildOutbound(
  const Messages: array of TMessage;
  const Tools: array of TToolSpec): TLLMHttpRequest;
begin
  Result := EmptyLLMRequest;
  Result.Method := 'POST';
  Result.URL := MessagesURL;
  Result.ContentType := 'application/json';
  Result.Body := BuildAnthropicMessagesRequestJSON(Messages, Tools, FModel,
    FMaxTokens, FStream, FTemperature, FToolChoice, FTopP, FStop, FTopK);
  FLastRequestJSON := Result.Body;
  if FAPIKey <> '' then
    AppendLLMHeader(Result.Headers, 'x-api-key', FAPIKey);
  AppendLLMHeader(Result.Headers, 'anthropic-version', CAnthropicVersion);
  AppendLLMHeader(Result.Headers, 'Content-Type', 'application/json');
end;

function TAnthropicMessagesProvider.ChatCompletion(
  const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
begin
  Result := ChatCompletionOpts(Messages, Tools, DefaultCompletionOptions);
end;

function TAnthropicMessagesProvider.ChatCompletionOpts(
  const Messages: array of TMessage;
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
  SavedTopK: Integer;
  RetryMs: Int64;
  ST: ILLMStreamTransport;
  StStatus: Integer;
  StReader: IReader;
  StErr: string;
  LAttempt: Integer;   { K70：已用重试次数（额外尝试） }
  LBody: string;
  LHintMs: Int64;      { K74：Retry-After 提示（<0 = 无） }
  LHint: ISSERetryHint;
  LAuthRefreshed: Boolean; { B8：本调用 401 刷新仅一次 }
begin
  if FTransport = nil then
    raise ELLMError.CreateEx(lecTransport,
      'anthropic_messages: no transport; SetTransport or SetScriptedResponse');
  Eff := EffectiveOptions(Options);
  SavedModel := FModel;
  SavedTemp := FTemperature;
  SavedMax := FMaxTokens;
  SavedChoice := FToolChoice;
  SavedTopP := FTopP;
  SavedStop := FStop;
  SavedTopK := FTopK;
  FModel := Eff.Model;
  FTemperature := Eff.Temperature;
  FMaxTokens := Eff.MaxTokens;
  FToolChoice := Eff.ToolChoice;
  FTopP := Eff.TopP;
  FStop := Eff.Stop;
  FTopK := Eff.TopK;
  try
    Req := BuildOutbound(Messages, Tools);
    FLastRequest := Req;
    { K64 真流式：transport 支持 OpenSSE 且开流 → 活读直通（与刀 63 openai 同构）。
      Scripted/Mock transport 不挂 OpenSSE，自然落回缓冲路径（零回归）。
      K74：非 200 时 Retry-After 头经读侧 ISSERetryHint 透出（http.OpenSSE
      非 200 确定性收敛）。 }
    if FStream and (FTransport.QueryInterface(ILLMStreamTransport, ST) = 0) then
    begin
      { K70 活流头前韧性：与 openai 泵同构——仅零字节交付安全域重试
        （发起失败 / 429·5xx 丢弃错误 reader 重开全新管道）；进入泵后
        的头后中断绝不重试（K69 语义） }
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
          { B8 401 认证刷新（与 openai 同构）：首见 401 且 env 轮换出新 key →
            重建请求立即重试一次，不占 K70 预算；未轮换 → 终态点名 env }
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
        Result := TAnthropicLSSECompletion.Create(StReader);
        Exit;
      end;
    end;
    Resp := FTransport.RoundTrip(Req);
    if Resp.Status = 401 then
    begin
      { B8 整包路径同语义：刷新出新 key → 重建请求再打一次（单次） }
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
      Ok := ParseAnthropicSSE(Resp.Body, Acc, Err)
    else
      Ok := ParseAnthropicNonStream(Resp.Body, Acc, Err);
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
    FTopK := SavedTopK;
  end;
end;

function TAnthropicMessagesProvider.APIKey: string;
begin
  Result := FAPIKey;
end;

function TAnthropicMessagesProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0].Id := FModel;
  Result[0].DisplayName := 'Anthropic Messages: ' + FModel;
end;

procedure EnsureAnthropicMessagesRegistered(const AModel: string);
var
  P: TLLMProvider;
begin
  if ProviderRegistered('anthropic_messages') then
    Exit;
  P := TAnthropicMessagesProvider.Create(AModel);
  RegisterProvider('anthropic_messages', P);
  RegisterProvider('anthropic', P);
  RegisterProvider('claude', P);
end;

end.
