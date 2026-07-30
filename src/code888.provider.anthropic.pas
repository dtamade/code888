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
  code888.provider.sse;

type
  TAnthropicMessagesProvider = class(TInterfacedObject, TLLMProvider)
  private
    FAPIKey: string;
    FBaseURL: string;
    FModel: string;
    FStream: Boolean;
    FMaxTokens: Integer;
    FScriptedStatus: Integer;
    FScriptedBody: string;
    FScripted: Boolean;
    FLastRequestJSON: string;
  public
    constructor Create(const AModel: string = 'claude-sonnet-4-20250514');
    procedure SetAPIKey(const Key: string);
    procedure SetBaseURL(const URL: string);
    procedure SetModel(const AModel: string);
    procedure SetStream(AStream: Boolean);
    procedure SetMaxTokens(AMax: Integer);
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

function BuildAnthropicMessagesRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AMaxTokens: Integer; AStream: Boolean): string;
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

function BuildAnthropicMessagesRequestJSON(const Messages: array of TMessage;
  const Tools: array of TToolSpec; const AModel: string;
  AMaxTokens: Integer; AStream: Boolean): string;
var
  B: IJsonBuilder;
  I: Integer;
  SysAcc, Role: string;
  MaxT: Integer;
begin
  if AMaxTokens <= 0 then
    MaxT := CDefaultMaxTokens
  else
    MaxT := AMaxTokens;
  SysAcc := '';
  B := JsonBuilder(512);
  B.BeginObject;
  B.Key('model'); B.Str(AModel);
  B.Key('max_tokens'); B.Int(MaxT);
  B.Key('stream'); B.Bool(AStream);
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
    case Messages[I].Role of
      mrUser: Role := 'user';
      mrAssistant: Role := 'assistant';
      mrTool: Role := 'user'; { tool_result 在 user 轮；最小路径当 text }
    else
      Role := 'user';
    end;
    B.BeginObject;
    B.Key('role'); B.Str(Role);
    B.Key('content');
    B.BeginArray;
    B.BeginObject;
    B.Key('type'); B.Str('text');
    B.Key('text'); B.Str(MessageTextContent(Messages[I]));
    B.EndObject;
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
      end;
    end;
  end;
  Stop := ViewToStr(Root.ObjectGet('stop_reason').AsStr);
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := MapAnthropicStop(Stop);
  D.Done := True;
  Usage := Root.ObjectGet('usage');
  if Usage.IsObject then
  begin
    D.HasUsage := True;
    D.Usage.InputTokens := Usage.ObjectGet('input_tokens').AsInt;
    D.Usage.OutputTokens := Usage.ObjectGet('output_tokens').AsInt;
    D.Usage.TotalTokens := D.Usage.InputTokens + D.Usage.OutputTokens;
  end;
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
  Root, Delta, Usage: TJsonValue;
  Typ, DTyp, Frag, Stop: string;
  D: TStreamDelta;
  PendingStop: TFinishReason;
  PendingUsage: TTokenUsage;
  HasPendingUsage: Boolean;
begin
  Result := False;
  Err := '';
  Acc := nil;
  N := 0;
  PendingStop := frStop;
  HasPendingUsage := False;
  PendingUsage := EmptyUsage;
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
    if Typ = 'content_block_delta' then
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
      end;
    end
    else if Typ = 'message_delta' then
    begin
      Delta := Root.ObjectGet('delta');
      Stop := ViewToStr(Delta.ObjectGet('stop_reason').AsStr);
      if Stop <> '' then
        PendingStop := MapAnthropicStop(Stop);
      Usage := Root.ObjectGet('usage');
      if Usage.IsObject then
      begin
        HasPendingUsage := True;
        PendingUsage.OutputTokens := Usage.ObjectGet('output_tokens').AsInt;
        PendingUsage.InputTokens := Usage.ObjectGet('input_tokens').AsInt;
        PendingUsage.TotalTokens := PendingUsage.InputTokens +
          PendingUsage.OutputTokens;
      end;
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
  FScripted := False;
  FScriptedStatus := 200;
  FScriptedBody := '';
  FAPIKey := '';
  FLastRequestJSON := '';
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
  FMaxTokens := AMax;
end;

procedure TAnthropicMessagesProvider.SetScriptedResponse(AStatus: Integer;
  const ABody: string);
begin
  FScripted := True;
  FScriptedStatus := AStatus;
  FScriptedBody := ABody;
end;

procedure TAnthropicMessagesProvider.ClearScriptedResponse;
begin
  FScripted := False;
  FScriptedBody := '';
  FScriptedStatus := 200;
end;

function TAnthropicMessagesProvider.ChatCompletion(
  const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  Acc: TStreamDeltaArray;
  Err: string;
  Ok: Boolean;
begin
  FLastRequestJSON := BuildAnthropicMessagesRequestJSON(Messages, Tools, FModel,
    FMaxTokens, FStream);
  if not FScripted then
    raise ELLMError.CreateEx(lecTransport,
      'anthropic_messages: no transport; SetScriptedResponse for mock');
  if FScriptedStatus <> 200 then
    raise MapHttpStatusToLLMError(FScriptedStatus, FScriptedBody);
  if FStream then
    Ok := ParseAnthropicSSE(FScriptedBody, Acc, Err)
  else
    Ok := ParseAnthropicNonStream(FScriptedBody, Acc, Err);
  if not Ok then
    raise ELLMError.CreateEx(lecProtocolMalformed, Err);
  Result := TBufferedCompletion.Create(Acc);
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
