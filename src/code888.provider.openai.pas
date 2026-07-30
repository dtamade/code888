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
  nextpas.core.text.conv,
  nextpas.core.text.view,
  code888.protocol,
  code888.provider,
  code888.provider.sse;

type
  TOpenAICompatProvider = class(TInterfacedObject, TLLMProvider)
  private
    FAPIKey: string;
    FBaseURL: string;
    FModel: string;
    FStream: Boolean;
    FScriptedStatus: Integer;
    FScriptedBody: string;
    FScripted: Boolean;
    FLastRequestJSON: string;
  public
    constructor Create(const AModel: string = 'gpt-4o-mini');
    procedure SetAPIKey(const Key: string);
    procedure SetBaseURL(const URL: string);
    procedure SetModel(const AModel: string);
    procedure SetStream(AStream: Boolean);
    procedure SetScriptedResponse(AStatus: Integer; const ABody: string);
    procedure ClearScriptedResponse;
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    property LastRequestJSON: string read FLastRequestJSON;
    property APIKey: string read FAPIKey;
    property BaseURL: string read FBaseURL;
    property Model: string read FModel;
    property Stream: Boolean read FStream;
  end;

function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean): string;
function ParseOpenAINonStream(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
function ParseOpenAISSE(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
procedure EnsureOpenAICompatRegistered(const AModel: string = 'gpt-4o-mini');

implementation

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

function BuildOpenAIChatRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AStream: Boolean): string;
var
  B: IJsonBuilder;
  I: Integer;
  Role: string;
begin
  B := JsonBuilder(512);
  B.BeginObject;
  B.Key('model'); B.Str(AModel);
  B.Key('stream'); B.Bool(AStream);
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
    B.BeginObject;
    B.Key('role'); B.Str(Role);
    B.Key('content'); B.Str(MessageTextContent(Messages[I]));
    B.EndObject;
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

function ParseOpenAINonStream(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
var
  Doc: IJsonDocument;
  Root, Choices, Choice, Msg, Usage: TJsonValue;
  Content, Reason: string;
  D: TStreamDelta;
  N: Integer;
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
  Choices := Root.ObjectGet('choices');
  if (not Choices.IsArray) or (Choices.ArrayLen = 0) then
  begin
    Err := 'openai missing choices';
    Exit;
  end;
  Choice := Choices.ArrayGet(0);
  Msg := Choice.ObjectGet('message');
  Content := ViewToStr(Msg.ObjectGet('content').AsStr);
  if Content <> '' then
  begin
    D := EmptyStreamDelta;
    D.Kind := sdkTextDelta;
    D.Text := Content;
    SetLength(Acc, 1);
    Acc[0] := D;
    N := 1;
  end;
  Reason := ViewToStr(Choice.ObjectGet('finish_reason').AsStr);
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := MapOpenAIFinish(Reason);
  D.Done := True;
  Usage := Root.ObjectGet('usage');
  if Usage.IsObject then
  begin
    D.HasUsage := True;
    D.Usage.InputTokens := Usage.ObjectGet('prompt_tokens').AsInt;
    D.Usage.OutputTokens := Usage.ObjectGet('completion_tokens').AsInt;
    D.Usage.TotalTokens := Usage.ObjectGet('total_tokens').AsInt;
  end;
  SetLength(Acc, N + 1);
  Acc[N] := D;
  Result := True;
end;

function ParseOpenAISSE(const Body: string; out Acc: TStreamDeltaArray;
  out Err: string): Boolean;
var
  Payloads: TSSEDataArray;
  I, N: Integer;
  Doc: IJsonDocument;
  Root, Choices, Choice, Delta, Usage: TJsonValue;
  Frag, Reason: string;
  D: TStreamDelta;
  SawEnd: Boolean;
begin
  Result := False;
  Err := '';
  Acc := nil;
  N := 0;
  SawEnd := False;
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
    Choices := Root.ObjectGet('choices');
    if Choices.IsArray and (Choices.ArrayLen > 0) then
    begin
      Choice := Choices.ArrayGet(0);
      Delta := Choice.ObjectGet('delta');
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
      Reason := ViewToStr(Choice.ObjectGet('finish_reason').AsStr);
      if Reason <> '' then
      begin
        D := EmptyStreamDelta;
        D.Kind := sdkMessageEnd;
        D.FinishReason := MapOpenAIFinish(Reason);
        D.Done := True;
        Usage := Root.ObjectGet('usage');
        if Usage.IsObject then
        begin
          D.HasUsage := True;
          D.Usage.InputTokens := Usage.ObjectGet('prompt_tokens').AsInt;
          D.Usage.OutputTokens := Usage.ObjectGet('completion_tokens').AsInt;
          D.Usage.TotalTokens := Usage.ObjectGet('total_tokens').AsInt;
        end;
        SetLength(Acc, N + 1);
        Acc[N] := D;
        Inc(N);
        SawEnd := True;
      end;
    end;
  end;
  if not SawEnd then
  begin
    D := EmptyStreamDelta;
    D.Kind := sdkMessageEnd;
    D.FinishReason := frStop;
    D.Done := True;
    SetLength(Acc, N + 1);
    Acc[N] := D;
  end;
  Result := True;
end;

constructor TOpenAICompatProvider.Create(const AModel: string);
begin
  inherited Create;
  FModel := AModel;
  FBaseURL := 'https://api.openai.com/v1';
  FStream := False;
  FScripted := False;
  FScriptedStatus := 200;
  FScriptedBody := '';
  FAPIKey := '';
  FLastRequestJSON := '';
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

procedure TOpenAICompatProvider.SetScriptedResponse(AStatus: Integer;
  const ABody: string);
begin
  FScripted := True;
  FScriptedStatus := AStatus;
  FScriptedBody := ABody;
end;

procedure TOpenAICompatProvider.ClearScriptedResponse;
begin
  FScripted := False;
  FScriptedBody := '';
  FScriptedStatus := 200;
end;

function TOpenAICompatProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  Acc: TStreamDeltaArray;
  Err: string;
  Ok: Boolean;
begin
  FLastRequestJSON := BuildOpenAIChatRequestJSON(Messages, Tools, FModel, FStream);
  if not FScripted then
    raise ELLMError.CreateEx(lecTransport,
      'openai_compat: no transport; SetScriptedResponse for mock or wire HTTP later');
  if FScriptedStatus <> 200 then
    raise MapHttpStatusToLLMError(FScriptedStatus, FScriptedBody);
  if FStream then
    Ok := ParseOpenAISSE(FScriptedBody, Acc, Err)
  else
    Ok := ParseOpenAINonStream(FScriptedBody, Acc, Err);
  if not Ok then
    raise ELLMError.CreateEx(lecProtocolMalformed, Err);
  Result := TBufferedCompletion.Create(Acc);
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
