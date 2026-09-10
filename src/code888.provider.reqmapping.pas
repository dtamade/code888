{**
 * R3c: code888 域模型 → core.agent 请求词表翻译（responses encode 首刀载体）。
 *
 * 纯映射，无 IO、无协议逻辑；按名映射，永不 Ord() 直转——两边同名枚举
 * 序不同（role/part/toolchoice 皆然），直转即静默错位。
 * 有损腿见各函数注释；JSON 装配归 core 编码器，本单元只备请求记录。
 * 禁止 uses FPC RTL。
 *}

{$mode objfpc}{$H+}

unit code888.provider.reqmapping;

interface

uses
  nextpas.core.agent.base, { core 词表一律单元全限定；裸名归 code888 域模型 }
  code888.protocol,
  code888.provider,
  code888.provider.adaptercommon;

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

implementation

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

end.