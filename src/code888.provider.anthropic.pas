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
  nextpas.core.text.conv,
  nextpas.core.text.view,
  code888.protocol,
  code888.provider,
  code888.provider.sse,
  code888.provider.transport;

type
  TAnthropicMessagesProvider = class(TInterfacedObject, TLLMProvider)
  private
    FAPIKey: string;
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
    function MessagesURL: string;
    function BuildOutbound(const Messages: array of TMessage;
      const Tools: array of TToolSpec): TLLMHttpRequest;
    function EffectiveOptions(const Options: TCompletionOptions): TCompletionOptions;
  public
    constructor Create(const AModel: string = 'claude-sonnet-4-20250514');
    procedure SetAPIKey(const Key: string);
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
    property APIKey: string read FAPIKey;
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

const
  CDefaultMaxTokens = 4096;
  CAnthropicVersion = '2023-06-01';

function ViewToStr(const V: TStringView): string;
begin
  Result := V.ToString;
end;

function MessageTextContent(const M: TMessage): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(M.Parts) do
    if M.Parts[I].Kind = pkText then
    begin
      if Result <> '' then
        Result := Result + #10;
      Result := Result + M.Parts[I].Text;
    end;
end;

function ToolResultBodyText(const R: TToolResult): string;
begin
  if not R.Ok then
    Result := R.Error
  else if R.BodyKind = trbText then
    Result := R.Text
  else if R.BodyKind = trbJson then
  begin
    Result := string(R.Output);
    if Result = '' then
      Result := '{}';
  end
  else
    Result := R.Text;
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
  { tool_choice：auto→{type:auto}；required→any；none→{type:none}；named→tool }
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
            B.Key('content'); B.Str(ToolResultBodyText(Messages[I].Parts[J].ToolResult));
            if not Messages[I].Parts[J].ToolResult.Ok then
            begin
              B.Key('is_error'); B.Bool(True);
            end;
            B.EndObject;
            WroteBlock := True;
          end;
        pkImage:
          begin
            { image 后移；跳过 }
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
          SetLength(Acc, N + 1);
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
          SetLength(Acc, N + 1);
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
        SetLength(Acc, N + 1);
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
          SetLength(Acc, N + 1);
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
        SetLength(Acc, N + 1);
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
  SetLength(Acc, N + 1);
  Acc[N] := D;
  Result := True;
end;

function ParseAnthropicSSE(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
var
  Payloads: TSSEDataArray;
  I, N: Integer;
  Doc: IJsonDocument;
  Root, Delta, Usage, Block, Msg: TJsonValue;
  Typ, DTyp, Frag, Stop, CurToolId, CurToolName, CurToolArgs: string;
  D: TStreamDelta;
  PendingStop: TFinishReason;
  PendingUsage, ChunkUsage: TTokenUsage;
  HasPendingUsage: Boolean;
  ChunkOk: Boolean;
begin
  Result := False;
  Err := '';
  Acc := nil;
  N := 0;
  PendingStop := frStop;
  HasPendingUsage := False;
  PendingUsage := EmptyUsage;
  CurToolId := '';
  CurToolName := '';
  CurToolArgs := '';
  Payloads := ParseSSEDataPayloads(Body);
  for I := 0 to High(Payloads) do
  begin
    Doc := JsonParse(Payloads[I]);
    if Doc.HasError then
    begin
      Err := 'anthropic sse json error';
      Exit;
    end;
    Root := Doc.Root;
    if not Root.IsObject then
      Continue;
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
          HasPendingUsage := MergeAnthropicUsage(PendingUsage, HasPendingUsage,
            ChunkUsage, True, PendingUsage);
        end;
      end;
    end
    else if Typ = 'content_block_start' then
    begin
      Block := Root.ObjectGet('content_block');
      if ViewToStr(Block.ObjectGet('type').AsStr) = 'tool_use' then
      begin
        CurToolId := ViewToStr(Block.ObjectGet('id').AsStr);
        CurToolName := ViewToStr(Block.ObjectGet('name').AsStr);
        CurToolArgs := '';
        D := EmptyStreamDelta;
        D.Kind := sdkToolUseStart;
        D.ToolId := CurToolId;
        D.ToolName := CurToolName;
        SetLength(Acc, N + 1);
        Acc[N] := D;
        Inc(N);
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
          SetLength(Acc, N + 1);
          Acc[N] := D;
          Inc(N);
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
          SetLength(Acc, N + 1);
          Acc[N] := D;
          Inc(N);
        end;
      end
      else if DTyp = 'input_json_delta' then
      begin
        Frag := ViewToStr(Delta.ObjectGet('partial_json').AsStr);
        if Frag <> '' then
        begin
          CurToolArgs := CurToolArgs + Frag; { 累积；end 写入 ToolInput 供 Fold }
          D := EmptyStreamDelta;
          D.Kind := sdkToolUseDelta;
          D.ToolId := CurToolId;
          D.ToolName := CurToolName;
          D.ToolArgsFrag := Frag;
          SetLength(Acc, N + 1);
          Acc[N] := D;
          Inc(N);
        end;
      end;
    end
    else if Typ = 'content_block_stop' then
    begin
      if CurToolId <> '' then
      begin
        D := EmptyStreamDelta;
        D.Kind := sdkToolUseEnd;
        D.ToolId := CurToolId;
        D.ToolName := CurToolName;
        { FoldStreamDeltas 只信 ToolInput，不信 ToolArgsFrag }
        if CurToolArgs <> '' then
          D.ToolInput := TOwnedJson(CurToolArgs)
        else
          D.ToolInput := TOwnedJson('{}');
        SetLength(Acc, N + 1);
        Acc[N] := D;
        Inc(N);
        CurToolId := '';
        CurToolName := '';
        CurToolArgs := '';
      end;
    end
    else if Typ = 'message_delta' then
    begin
      Delta := Root.ObjectGet('delta');
      Stop := ViewToStr(Delta.ObjectGet('stop_reason').AsStr);
      if Stop <> '' then
        PendingStop := MapAnthropicStop(Stop);
      Usage := Root.ObjectGet('usage');
      ChunkOk := MapAnthropicUsage(Usage, ChunkUsage);
      if ChunkOk then
        HasPendingUsage := MergeAnthropicUsage(PendingUsage, HasPendingUsage,
          ChunkUsage, True, PendingUsage);
    end
    else if Typ = 'message_stop' then
    begin
      D := EmptyStreamDelta;
      D.Kind := sdkMessageEnd;
      D.FinishReason := PendingStop;
      D.Done := True;
      if HasPendingUsage then
      begin
        D.HasUsage := True;
        D.Usage := PendingUsage;
      end;
      SetLength(Acc, N + 1);
      Acc[N] := D;
      Inc(N);
    end
    else if Typ = 'error' then
    begin
      { Anthropic stream error event → sdkError }
      D := EmptyStreamDelta;
      D.Kind := sdkError;
      D.Done := True;
      if Root.ObjectHas('error') then
      begin
        Block := Root.ObjectGet('error');
        if Block.IsObject then
        begin
          D.ErrorCode := ViewToStr(Block.ObjectGet('type').AsStr);
          D.ErrorMessage := ViewToStr(Block.ObjectGet('message').AsStr);
        end
        else if Block.IsStr then
          D.ErrorMessage := ViewToStr(Block.AsStr);
      end;
      if D.ErrorMessage = '' then
        D.ErrorMessage := ViewToStr(Root.ObjectGet('message').AsStr);
      if D.ErrorCode = '' then
        D.ErrorCode := 'anthropic_error';
      if D.ErrorMessage = '' then
        D.ErrorMessage := D.ErrorCode;
      SetLength(Acc, N + 1);
      Acc[N] := D;
      Inc(N);
      Err := D.ErrorMessage;
      Result := True;
      Exit;
    end;
  end;
  if N = 0 then
  begin
    Err := 'anthropic sse produced no deltas';
    Exit;
  end;
  if Acc[High(Acc)].Kind <> sdkMessageEnd then
  begin
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := PendingStop;
    D.Done := True;
    if HasPendingUsage then
    begin
      D.HasUsage := True;
      D.Usage := PendingUsage;
    end;
    SetLength(Acc, N + 1);
    Acc[N] := D;
  end;
  Result := True;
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
  FAPIKey := '';
  FLastRequestJSON := '';
  FLastRequest := EmptyLLMRequest;
end;

procedure TAnthropicMessagesProvider.SetAPIKey(const Key: string);
begin
  FAPIKey := Key;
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

function AnthropicAccHasSdkError(const Acc: TStreamDeltaArray;
  out Code, Msg: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  Code := '';
  Msg := '';
  for I := 0 to High(Acc) do
    if Acc[I].Kind = sdkError then
    begin
      Code := Acc[I].ErrorCode;
      Msg := Acc[I].ErrorMessage;
      if Msg = '' then
        Msg := Code;
      Exit(True);
    end;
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
    Resp := FTransport.RoundTrip(Req);
    if Resp.Status <> 200 then
    begin
      RetryMs := ParseRetryAfterMs(Resp.Headers);
      raise MapHttpStatusToLLMError(Resp.Status, Resp.Body, RetryMs);
    end;
    if FStream then
      Ok := ParseAnthropicSSE(Resp.Body, Acc, Err)
    else
      Ok := ParseAnthropicNonStream(Resp.Body, Acc, Err);
    if not Ok then
      raise ELLMError.CreateEx(lecProtocolMalformed, Err);
    if AnthropicAccHasSdkError(Acc, ECode, EMsg) then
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
