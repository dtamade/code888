{**
 * R3c/R3d: code888 域模型 → core.agent 请求词表翻译（encode 委托共用载体）。
 *
 * 纯映射，无 IO、无协议逻辑；按名映射，永不 Ord() 直转——两边同名枚举
 * 序不同（role/part/toolchoice 皆然），直转即静默错位。
 * 有损腿见各函数注释；JSON 装配归 core 编码器，本单元只备请求记录。
 * responses 与 chat 两家消息形不同（空消息取舍/思考去留），故各备其一，
 * 工具与选项映射两家共用。
 * 禁止 uses FPC RTL。
 *}

{$mode objfpc}{$H+}

unit code888.provider.reqmapping;

interface

uses
  nextpas.core.agent.base, { core 词表一律单元全限定；裸名归 code888 域模型 }
  nextpas.core.base, { EInvalidArgument：fail-closed 守卫，非 RTL }
  nextpas.core.agent.client.common.write, { WireFloatIsFinite：core wire 叶拆分后迁入 write，与旧装配同谓词 }
  nextpas.core.json.builder, { ExtraJson 逃生舱装配：与旧装配同写器 }
  code888.protocol,
  code888.provider,
  code888.provider.adaptercommon,
  code888.version;

{ code888 消息组 → core 消息组（role 按名；空消息丢弃：旧出站同口径跳过）。
  文本以 MessageTextContent 口径合并（多段换行连，与旧单 input_text 一致）；
  thinking 不回喂（Responses 无 reasoning 输入位）；不可编码图片 part 跳过。 }
function MapResponsesMessages(const AMsgs: array of TMessage
  ): nextpas.core.agent.base.TMessageArray;
{ code888 工具声明 → core 工具声明（名/描述/参数 schema 原样；能力位无
  对应域，缺省：旧出站亦只发三件套）。 }
function MapResponsesTools(const ATools: array of TToolSpec
  ): nextpas.core.agent.base.TToolSpecArray;
{ code888 tool_choice → core tool_choice（按名；named 带名）。 }
procedure MapResponsesToolChoice(const AChoice: TToolChoice;
  out AMode: nextpas.core.agent.base.TToolChoiceMode; out AName: string);
{ 组装 core responses 请求记录（哨兵门控：未设位一律不上送；stop/penalties
  无 core 对应位，调用方不得传入——旧出站误发，R3c 起 intentionally dropped）。 }
function NewResponsesCoreRequest(const AMessages: array of TMessage;
  const ATools: array of TToolSpec; const AModel: string;
  ATemperature, ATopP: Double; AMaxTokens: Integer; ASeed: Int64;
  const AToolChoice: TToolChoice
  ): nextpas.core.agent.base.TCompletionRequest;
{ code888 消息组 → core 消息组（chat 家系：system 合并由 core 编码器去重，
  空 system 丢弃；user/assistant 空文本保留空串（旧出站恒发 content）；
  thinking 预合并（#10 连）单段透传（core 以 reasoning_content 回显，
  多段直连）；tool 无结果时合成空占位（旧出站同形不断轮次））。 }
function MapChatMessages(const AMsgs: array of TMessage
  ): nextpas.core.agent.base.TMessageArray;
{ 组装 core chat 请求记录（哨兵门控同 responses；penalties 经 ExtraJson
  逃生舱透传——core 精简后无一等字段，同一 Float 写器，线值一致；
  未设位 ExtraJson 留空不上送）。 }
function NewChatCoreRequest(const AMessages: array of TMessage;
  const ATools: array of TToolSpec; const AModel: string;
  ATemperature, ATopP: Double; AMaxTokens: Integer; ASeed: Int64;
  AFrequencyPenalty, APresencePenalty: Double;
  const AStop: TStopSequences; const AToolChoice: TToolChoice
  ): nextpas.core.agent.base.TCompletionRequest;
{ code888 消息组 → core 消息组（anthropic 家系：role 直通（mrTool 由编码器
  落 user）；空文本跳过；不可编码图跳过（http(s) URL 透传，厂商原生支持，
  旧出站静默丢弃，意图增益）；错位 part（user 内 thinking/toolcall、
  assistant 内 image/result）透传由编码器 fail-closed（旧出站容忍发怪线，
  从严）；空消息合成空文本占位（旧出站同形）；工具参数原样透传（编码器
  校验归一，旧出站 verbatim））。 }
function MapAnthropicMessages(const AMsgs: array of TMessage
  ): nextpas.core.agent.base.TMessageArray;
{ 域角色 → core 角色（全函数：四值逐一按名直通 + 未知 loud 拒绝；
  system 抽顶层/tool 落 user 由编码器处置）。 }
function MapAnthropicRole(const ARole: TMessageRole
  ): nextpas.core.agent.base.TMessageRole;
{ 组装 core anthropic 请求记录（max_tokens 必填：未设位补缺省，旧出站同口径；
  top_k 经 ExtraJson 逃生舱透传（core 精简后无一等字段；
  本缝只调非 count 入口，旧“count 下省略”规则天然成立）；none 由编码器
  收敛为 omit tools+choice）。 }
function NewAnthropicCoreRequest(const AMessages: array of TMessage;
  const ATools: array of TToolSpec; const AModel: string;
  AMaxTokens: Integer; ATemperature, ATopP: Double; ATopK: Integer;
  const AStop: TStopSequences; const AToolChoice: TToolChoice
  ): nextpas.core.agent.base.TCompletionRequest;

implementation

{ Anthropic max_tokens 缺省（旧出站同口径；与具体适配器同源 code888.version，
  共享映射不再直引具体适配器解耦）。 }
const
  CDefaultMaxTokens = CODE888_PROVIDER_ANTHROPIC_DEFAULT_MAX_TOKENS;

{ 采样旋钮经 ExtraJson 逃生舱注入（core 精简后无一等字段；同一写器，
  同一哨兵/有限谓词，线值与旧一等位逐字节一致；未设位 ExtraJson 留空）。 }
procedure InjectPenaltyExtra(var AReq: nextpas.core.agent.base.TCompletionRequest;
  AFrequencyPenalty, APresencePenalty: Double);
var
  B: nextpas.core.json.builder.IJsonBuilder;
  LHas: Boolean;
begin
  LHas := False;
  B := nextpas.core.json.builder.JsonBuilder(64);
  B.BeginObject;
  if PenaltyIsSet(AFrequencyPenalty) and
    nextpas.core.agent.client.common.write.WireFloatIsFinite(AFrequencyPenalty) then
  begin
    B.Key('frequency_penalty');
    B.Float(AFrequencyPenalty);
    LHas := True;
  end;
  if PenaltyIsSet(APresencePenalty) and
    nextpas.core.agent.client.common.write.WireFloatIsFinite(APresencePenalty) then
  begin
    B.Key('presence_penalty');
    B.Float(APresencePenalty);
    LHas := True;
  end;
  B.EndObject;
  if LHas then
    AReq.ExtraJson := B.ToString;
end;

procedure InjectTopKExtra(var AReq: nextpas.core.agent.base.TCompletionRequest;
  ATopK: Integer);
var
  B: nextpas.core.json.builder.IJsonBuilder;
begin
  if ATopK <= 0 then
    Exit;
  B := nextpas.core.json.builder.JsonBuilder(32);
  B.BeginObject;
  B.Key('top_k');
  B.Int(ATopK);
  B.EndObject;
  AReq.ExtraJson := B.ToString;
end;

procedure PushPart(var AParts: nextpas.core.agent.base.TPartArray;
  const P: nextpas.core.agent.base.TPart);
begin
  SetLength(AParts, Length(AParts) + 1);
  AParts[High(AParts)] := P;
end;

function MapMessagesUser(const AMsg: TMessage
  ): nextpas.core.agent.base.TMessage;
var
  I: Integer;
  P: nextpas.core.agent.base.TPart;
  LMime, LB64, LText: string;
  LHasImage: Boolean;
begin
  Result := Default(nextpas.core.agent.base.TMessage);
  Result.Role := nextpas.core.agent.base.mrUser;
  Result.Parts := nil;
  LHasImage := False;
  for I := 0 to High(AMsg.Parts) do
    if (AMsg.Parts[I].Kind = pkImage) and
      SplitImageDataUri(AMsg.Parts[I].ImageRef, LMime, LB64) then
    begin
      LHasImage := True;
      Break;
    end;
  if LHasImage then
  begin
    { 图文混排：逐 part 保序（空文本跳过，与旧 input_text 展开一致） }
    for I := 0 to High(AMsg.Parts) do
    begin
      if (AMsg.Parts[I].Kind = pkText) and (AMsg.Parts[I].Text <> '') then
      begin
        P := Default(nextpas.core.agent.base.TPart);
        P.Kind := nextpas.core.agent.base.pkText;
        P.Text := AMsg.Parts[I].Text;
        PushPart(Result.Parts, P);
      end
      else if (AMsg.Parts[I].Kind = pkImage) and
        SplitImageDataUri(AMsg.Parts[I].ImageRef, LMime, LB64) then
      begin
        P := Default(nextpas.core.agent.base.TPart);
        P.Kind := nextpas.core.agent.base.pkImage;
        P.ImageUrl := AMsg.Parts[I].ImageRef;
        PushPart(Result.Parts, P);
      end;
    end;
  end
  else
  begin
    LText := MessageTextContent(AMsg);
    if LText <> '' then
    begin
      P := Default(nextpas.core.agent.base.TPart);
      P.Kind := nextpas.core.agent.base.pkText;
      P.Text := LText;
      PushPart(Result.Parts, P);
    end;
  end;
end;

function MapMessagesAssistant(const AMsg: TMessage
  ): nextpas.core.agent.base.TMessage;
var
  I: Integer;
  P: nextpas.core.agent.base.TPart;
  LText, LArgs: string;
begin
  Result := Default(nextpas.core.agent.base.TMessage);
  Result.Role := nextpas.core.agent.base.mrAssistant;
  Result.Parts := nil;
  LText := MessageTextContent(AMsg);
  if LText <> '' then
  begin
    P := Default(nextpas.core.agent.base.TPart);
    P.Kind := nextpas.core.agent.base.pkText;
    P.Text := LText;
    PushPart(Result.Parts, P);
  end;
  for I := 0 to High(AMsg.Parts) do
    if AMsg.Parts[I].Kind = pkToolUse then
    begin
      LArgs := string(AMsg.Parts[I].ToolUse.Input);
      if LArgs = '' then
        LArgs := '{}';
      P := Default(nextpas.core.agent.base.TPart);
      P.Kind := nextpas.core.agent.base.pkToolCall;
      P.ToolCallId := AMsg.Parts[I].ToolUse.Id;
      P.ToolName := AMsg.Parts[I].ToolUse.Name;
      P.ArgumentsJson :=
        nextpas.core.agent.base.TJsonText(LArgs);
      PushPart(Result.Parts, P);
    end;
end;

function MapMessagesTool(const AMsg: TMessage
  ): nextpas.core.agent.base.TMessage;
var
  I: Integer;
  P: nextpas.core.agent.base.TPart;
begin
  Result := Default(nextpas.core.agent.base.TMessage);
  Result.Role := nextpas.core.agent.base.mrTool;
  Result.Parts := nil;
  for I := 0 to High(AMsg.Parts) do
    if AMsg.Parts[I].Kind = pkToolResult then
    begin
      P := Default(nextpas.core.agent.base.TPart);
      P.Kind := nextpas.core.agent.base.pkToolResult;
      P.ToolCallId := AMsg.Parts[I].ToolResult.Id;
      P.ResultJson := nextpas.core.agent.base.TJsonText(
        ToolResultText(AMsg.Parts[I].ToolResult));
      P.IsError := not AMsg.Parts[I].ToolResult.Ok;
      PushPart(Result.Parts, P);
    end;
end;

function MapResponsesMessages(const AMsgs: array of TMessage
  ): nextpas.core.agent.base.TMessageArray;
var
  I: Integer;
  C: nextpas.core.agent.base.TMessage;
  P: nextpas.core.agent.base.TPart;
  LText: string;
begin
  Result := nil;
  for I := 0 to High(AMsgs) do
  begin
    case AMsgs[I].Role of
      mrSystem:
        begin
          LText := MessageTextContent(AMsgs[I]);
          if LText = '' then
            Continue;
          C := Default(nextpas.core.agent.base.TMessage);
          C.Role := nextpas.core.agent.base.mrSystem;
          P := Default(nextpas.core.agent.base.TPart);
          P.Kind := nextpas.core.agent.base.pkText;
          P.Text := LText;
          SetLength(C.Parts, 1);
          C.Parts[0] := P;
        end;
      mrUser:
        C := MapMessagesUser(AMsgs[I]);
      mrAssistant:
        C := MapMessagesAssistant(AMsgs[I]);
      mrTool:
        C := MapMessagesTool(AMsgs[I]);
    end;
    if Length(C.Parts) = 0 then
      Continue;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := C;
  end;
end;

function MapResponsesTools(const ATools: array of TToolSpec
  ): nextpas.core.agent.base.TToolSpecArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(ATools));
  for I := 0 to High(ATools) do
  begin
    Result[I].Name := ATools[I].Name;
    Result[I].Description := ATools[I].Description;
    Result[I].ParametersJson :=
      nextpas.core.agent.base.TJsonText(string(ATools[I].Input));
  end;
end;

procedure MapResponsesToolChoice(const AChoice: TToolChoice;
  out AMode: nextpas.core.agent.base.TToolChoiceMode; out AName: string);
begin
  AName := '';
  case AChoice.Kind of
    tckAuto: AMode := nextpas.core.agent.base.tcmAuto;
    tckNone: AMode := nextpas.core.agent.base.tcmNone;
    tckRequired: AMode := nextpas.core.agent.base.tcmRequired;
    tckNamed:
      begin
        AMode := nextpas.core.agent.base.tcmNamed;
        AName := AChoice.Name;
      end;
  else
    AMode := nextpas.core.agent.base.tcmUnset;
  end;
end;

function NewResponsesCoreRequest(const AMessages: array of TMessage;
  const ATools: array of TToolSpec; const AModel: string;
  ATemperature, ATopP: Double; AMaxTokens: Integer; ASeed: Int64;
  const AToolChoice: TToolChoice
  ): nextpas.core.agent.base.TCompletionRequest;
var
  LMode: nextpas.core.agent.base.TToolChoiceMode;
  LName: string;
begin
  Result := nextpas.core.agent.base.TCompletionRequest.New(AModel);
  Result.Messages := MapResponsesMessages(AMessages);
  Result.Tools := MapResponsesTools(ATools);
  if TemperatureIsSet(ATemperature) then
    Result.Temperature := ATemperature;
  if TopPIsSet(ATopP) then
    Result.TopP := ATopP;
  if AMaxTokens > 0 then
    Result.MaxTokens := AMaxTokens;
  if SeedIsSet(ASeed) then
    Result.Seed := ASeed;
  MapResponsesToolChoice(AToolChoice, LMode, LName);
  Result.ToolChoice := LMode;
  Result.ToolChoiceName := LName;
end;

function MapChatUser(const AMsg: TMessage
  ): nextpas.core.agent.base.TMessage;
var
  I: Integer;
  P: nextpas.core.agent.base.TPart;
  LMime, LB64: string;
  LHasImage: Boolean;
begin
  Result := Default(nextpas.core.agent.base.TMessage);
  Result.Role := nextpas.core.agent.base.mrUser;
  Result.Parts := nil;
  LHasImage := False;
  for I := 0 to High(AMsg.Parts) do
    if (AMsg.Parts[I].Kind = pkImage) and
      SplitImageDataUri(AMsg.Parts[I].ImageRef, LMime, LB64) then
    begin
      LHasImage := True;
      Break;
    end;
  if LHasImage then
  begin
    { 图文混排：逐 part 保序（空文本/不可编码图跳过；旧多模态分支同口径） }
    for I := 0 to High(AMsg.Parts) do
    begin
      if (AMsg.Parts[I].Kind = pkText) and (AMsg.Parts[I].Text <> '') then
      begin
        P := Default(nextpas.core.agent.base.TPart);
        P.Kind := nextpas.core.agent.base.pkText;
        P.Text := AMsg.Parts[I].Text;
        PushPart(Result.Parts, P);
      end
      else if (AMsg.Parts[I].Kind = pkImage) and
        SplitImageDataUri(AMsg.Parts[I].ImageRef, LMime, LB64) then
      begin
        P := Default(nextpas.core.agent.base.TPart);
        P.Kind := nextpas.core.agent.base.pkImage;
        P.ImageUrl := AMsg.Parts[I].ImageRef;
        PushPart(Result.Parts, P);
      end;
    end;
  end;
  if not LHasImage then
  begin
    { 纯文本恒发 content（空亦发空串，旧出站同形） }
    P := Default(nextpas.core.agent.base.TPart);
    P.Kind := nextpas.core.agent.base.pkText;
    P.Text := MessageTextContent(AMsg);
    PushPart(Result.Parts, P);
  end;
end;

function MapChatAssistant(const AMsg: TMessage
  ): nextpas.core.agent.base.TMessage;
var
  I: Integer;
  P: nextpas.core.agent.base.TPart;
  LArgs, LThink: string;
begin
  Result := Default(nextpas.core.agent.base.TMessage);
  Result.Role := nextpas.core.agent.base.mrAssistant;
  Result.Parts := nil;
  { 文本恒占一段（空亦占，旧 content 空串/null 由编码器按工具位决） }
  P := Default(nextpas.core.agent.base.TPart);
  P.Kind := nextpas.core.agent.base.pkText;
  P.Text := MessageTextContent(AMsg);
  PushPart(Result.Parts, P);
  { 思考预合并单段透传（core 以 reasoning_content 回显；多段直连备用） }
  LThink := '';
  for I := 0 to High(AMsg.Parts) do
    if AMsg.Parts[I].Kind = pkThinking then
    begin
      if LThink <> '' then
        LThink := LThink + #10;
      LThink := LThink + AMsg.Parts[I].Text;
    end;
  if LThink <> '' then
  begin
    P := Default(nextpas.core.agent.base.TPart);
    P.Kind := nextpas.core.agent.base.pkThinking;
    P.Text := LThink;
    PushPart(Result.Parts, P);
  end;
  for I := 0 to High(AMsg.Parts) do
    if AMsg.Parts[I].Kind = pkToolUse then
    begin
      LArgs := string(AMsg.Parts[I].ToolUse.Input);
      if LArgs = '' then
        LArgs := '{}';
      P := Default(nextpas.core.agent.base.TPart);
      P.Kind := nextpas.core.agent.base.pkToolCall;
      P.ToolCallId := AMsg.Parts[I].ToolUse.Id;
      P.ToolName := AMsg.Parts[I].ToolUse.Name;
      P.ArgumentsJson :=
        nextpas.core.agent.base.TJsonText(LArgs);
      PushPart(Result.Parts, P);
    end;
end;

function MapChatTool(const AMsg: TMessage
  ): nextpas.core.agent.base.TMessage;
var
  I: Integer;
  P: nextpas.core.agent.base.TPart;
begin
  Result := Default(nextpas.core.agent.base.TMessage);
  Result.Role := nextpas.core.agent.base.mrTool;
  Result.Parts := nil;
  for I := 0 to High(AMsg.Parts) do
    if AMsg.Parts[I].Kind = pkToolResult then
    begin
      P := Default(nextpas.core.agent.base.TPart);
      P.Kind := nextpas.core.agent.base.pkToolResult;
      P.ToolCallId := AMsg.Parts[I].ToolResult.Id;
      P.ResultJson := nextpas.core.agent.base.TJsonText(
        ToolResultText(AMsg.Parts[I].ToolResult));
      P.IsError := not AMsg.Parts[I].ToolResult.Ok;
      PushPart(Result.Parts, P);
    end;
  if Length(Result.Parts) = 0 then
  begin
    { 无结果占位（旧出站空 id 断轮续发同形，不断轮次） }
    P := Default(nextpas.core.agent.base.TPart);
    P.Kind := nextpas.core.agent.base.pkToolResult;
    P.ToolCallId := '';
    P.ResultJson := nextpas.core.agent.base.TJsonText(
      MessageTextContent(AMsg));
    PushPart(Result.Parts, P);
  end;
end;

function MapChatMessages(const AMsgs: array of TMessage
  ): nextpas.core.agent.base.TMessageArray;
var
  I: Integer;
  C: nextpas.core.agent.base.TMessage;
  P: nextpas.core.agent.base.TPart;
  LText: string;
begin
  Result := nil;
  for I := 0 to High(AMsgs) do
  begin
    case AMsgs[I].Role of
      mrSystem:
        begin
          LText := MessageTextContent(AMsgs[I]);
          if LText = '' then
            Continue;
          C := Default(nextpas.core.agent.base.TMessage);
          C.Role := nextpas.core.agent.base.mrSystem;
          P := Default(nextpas.core.agent.base.TPart);
          P.Kind := nextpas.core.agent.base.pkText;
          P.Text := LText;
          SetLength(C.Parts, 1);
          C.Parts[0] := P;
        end;
      mrUser:
        C := MapChatUser(AMsgs[I]);
      mrAssistant:
        C := MapChatAssistant(AMsgs[I]);
      mrTool:
        C := MapChatTool(AMsgs[I]);
    end;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := C;
  end;
end;

function NewChatCoreRequest(const AMessages: array of TMessage;
  const ATools: array of TToolSpec; const AModel: string;
  ATemperature, ATopP: Double; AMaxTokens: Integer; ASeed: Int64;
  AFrequencyPenalty, APresencePenalty: Double;
  const AStop: TStopSequences; const AToolChoice: TToolChoice
  ): nextpas.core.agent.base.TCompletionRequest;
var
  LMode: nextpas.core.agent.base.TToolChoiceMode;
  LName: string;
  I: Integer;
begin
  Result := nextpas.core.agent.base.TCompletionRequest.New(AModel);
  Result.Messages := MapChatMessages(AMessages);
  Result.Tools := MapResponsesTools(ATools);
  if TemperatureIsSet(ATemperature) then
    Result.Temperature := ATemperature;
  if TopPIsSet(ATopP) then
    Result.TopP := ATopP;
  if AMaxTokens > 0 then
    Result.MaxTokens := AMaxTokens;
  if SeedIsSet(ASeed) then
    Result.Seed := ASeed;
  InjectPenaltyExtra(Result, AFrequencyPenalty, APresencePenalty);
  SetLength(Result.StopSequences, Length(AStop));
  for I := 0 to High(AStop) do
    Result.StopSequences[I] := AStop[I];
  MapResponsesToolChoice(AToolChoice, LMode, LName);
  Result.ToolChoice := LMode;
  Result.ToolChoiceName := LName;
end;

function IsHttpImageRef(const ARef: string): Boolean;
begin
  Result := (System.Copy(ARef, 1, 7) = 'http://') or
    (System.Copy(ARef, 1, 8) = 'https://');
end;

procedure PushAnthropicPart(var AParts: nextpas.core.agent.base.TPartArray;
  const AMsg: TMessage; I: Integer; var AKept: Boolean);
var
  P: nextpas.core.agent.base.TPart;
  LMime, LB64, LArgs: string;
begin
  case AMsg.Parts[I].Kind of
    pkText:
      if AMsg.Parts[I].Text <> '' then
      begin
        P := Default(nextpas.core.agent.base.TPart);
        P.Kind := nextpas.core.agent.base.pkText;
        P.Text := AMsg.Parts[I].Text;
        PushPart(AParts, P);
        AKept := True;
      end;
    pkThinking:
      if AMsg.Parts[I].Text <> '' then
      begin
        P := Default(nextpas.core.agent.base.TPart);
        P.Kind := nextpas.core.agent.base.pkThinking;
        P.Text := AMsg.Parts[I].Text;
        PushPart(AParts, P);
        AKept := True;
      end;
    pkToolUse:
      begin
        LArgs := string(AMsg.Parts[I].ToolUse.Input);
        P := Default(nextpas.core.agent.base.TPart);
        P.Kind := nextpas.core.agent.base.pkToolCall;
        P.ToolCallId := AMsg.Parts[I].ToolUse.Id;
        P.ToolName := AMsg.Parts[I].ToolUse.Name;
        P.ArgumentsJson :=
          nextpas.core.agent.base.TJsonText(LArgs);
        PushPart(AParts, P);
        AKept := True;
      end;
    pkToolResult:
      begin
        P := Default(nextpas.core.agent.base.TPart);
        P.Kind := nextpas.core.agent.base.pkToolResult;
        P.ToolCallId := AMsg.Parts[I].ToolResult.Id;
        P.ResultJson := nextpas.core.agent.base.TJsonText(
          ToolResultText(AMsg.Parts[I].ToolResult));
        P.IsError := not AMsg.Parts[I].ToolResult.Ok;
        PushPart(AParts, P);
        AKept := True;
      end;
    pkImage:
      if SplitImageDataUri(AMsg.Parts[I].ImageRef, LMime, LB64) or
        IsHttpImageRef(AMsg.Parts[I].ImageRef) then
      begin
        P := Default(nextpas.core.agent.base.TPart);
        P.Kind := nextpas.core.agent.base.pkImage;
        P.ImageUrl := AMsg.Parts[I].ImageRef;
        PushPart(AParts, P);
        AKept := True;
      end;
  end;
end;

function MapAnthropicRole(const ARole: TMessageRole
  ): nextpas.core.agent.base.TMessageRole;
begin
  { if 链 + 末端 raise（不用 case：四臂 case 后 else 触发 Unreachable 告警，
    去 else 又退回静默归零；if 链无此两难）——缺任一臂，其测试腿必定变红
    （无零值巧合可乘）；未知输入 loud 拒绝（静默归零即 core.mrSystem 特权位）。 }
  if ARole = mrUser then
    Result := nextpas.core.agent.base.mrUser
  else if ARole = mrAssistant then
    Result := nextpas.core.agent.base.mrAssistant
  else if ARole = mrSystem then
    Result := nextpas.core.agent.base.mrSystem
  else if ARole = mrTool then
    Result := nextpas.core.agent.base.mrTool
  else
    raise nextpas.core.base.EInvalidArgument.Create(
      'MapAnthropicRole: unknown role');
end;

function MapAnthropicMessages(const AMsgs: array of TMessage
  ): nextpas.core.agent.base.TMessageArray;
var
  I, J: Integer;
  C: nextpas.core.agent.base.TMessage;
  P: nextpas.core.agent.base.TPart;
  LText: string;
  LKept: Boolean;
begin
  Result := nil;
  for I := 0 to High(AMsgs) do
  begin
    case AMsgs[I].Role of
      mrSystem:
        begin
          LText := MessageTextContent(AMsgs[I]);
          if LText = '' then
            Continue;
          C := Default(nextpas.core.agent.base.TMessage);
          C.Role := nextpas.core.agent.base.mrSystem;
          P := Default(nextpas.core.agent.base.TPart);
          P.Kind := nextpas.core.agent.base.pkText;
          P.Text := LText;
          SetLength(C.Parts, 1);
          C.Parts[0] := P;
        end;
    else
      begin
        C := Default(nextpas.core.agent.base.TMessage);
        C.Role := MapAnthropicRole(AMsgs[I].Role);
        LKept := False;
        for J := 0 to High(AMsgs[I].Parts) do
          PushAnthropicPart(C.Parts, AMsgs[I], J, LKept);
        if not LKept then
        begin
          P := Default(nextpas.core.agent.base.TPart);
          P.Kind := nextpas.core.agent.base.pkText;
          P.Text := '';
          PushPart(C.Parts, P);
        end;
      end;
    end;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := C;
  end;
end;

function NewAnthropicCoreRequest(const AMessages: array of TMessage;
  const ATools: array of TToolSpec; const AModel: string;
  AMaxTokens: Integer; ATemperature, ATopP: Double; ATopK: Integer;
  const AStop: TStopSequences; const AToolChoice: TToolChoice
  ): nextpas.core.agent.base.TCompletionRequest;
var
  LMode: nextpas.core.agent.base.TToolChoiceMode;
  LName: string;
  I: Integer;
begin
  Result := nextpas.core.agent.base.TCompletionRequest.New(AModel);
  Result.Messages := MapAnthropicMessages(AMessages);
  Result.Tools := MapResponsesTools(ATools);
  if AMaxTokens > 0 then
    Result.MaxTokens := AMaxTokens
  else
    Result.MaxTokens := CDefaultMaxTokens;
  if TemperatureIsSet(ATemperature) then
    Result.Temperature := ATemperature;
  if TopPIsSet(ATopP) then
    Result.TopP := ATopP;
  InjectTopKExtra(Result, ATopK);
  SetLength(Result.StopSequences, Length(AStop));
  for I := 0 to High(AStop) do
    Result.StopSequences[I] := AStop[I];
  MapResponsesToolChoice(AToolChoice, LMode, LName);
  Result.ToolChoice := LMode;
  Result.ToolChoiceName := LName;
end;

end.