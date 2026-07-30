unit code888.provider.fake;
{**
 * FakeProvider（D22）：零网络。
 * 产出完备 StreamDelta：text_delta → message_end。
 * 禁止 uses FPC SysUtils。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.protocol,
  code888.provider;

type
  TFakeCompletion = class(TInterfacedObject, ILLMCompletion)
  private
    FDeltas: array of TStreamDelta;
    FIndex: Integer;
    FCancelled: Boolean;
  public
    constructor Create(const AReplyText: string);
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
  end;

  TFakeProvider = class(TInterfacedObject, TLLMProvider)
  private
    FAPIKey: string;
    FBaseURL: string;
    FReplyText: string;
  public
    constructor Create(const AReplyText: string = 'fake-reply');
    procedure SetAPIKey(const Key: string);
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
    property ReplyText: string read FReplyText write FReplyText;
    property APIKey: string read FAPIKey;
    property BaseURL: string read FBaseURL;
  end;

procedure EnsureFakeRegistered(const ReplyText: string = 'fake-reply');

implementation

function EmptyDelta: TStreamDelta;
begin
  Result.Kind := sdkTextDelta;
  Result.BlockId := '';
  Result.Text := '';
  Result.ToolId := '';
  Result.ToolName := '';
  Result.ToolIndex := -1;
  Result.ToolArgsFrag := '';
  Result.ToolInput := '';
  Result.FinishReason := frUnknown;
  Result.Usage := EmptyUsage;
  Result.HasUsage := False;
  Result.ErrorCode := '';
  Result.ErrorMessage := '';
  Result.Done := False;
end;

constructor TFakeCompletion.Create(const AReplyText: string);
var
  D: TStreamDelta;
begin
  inherited Create;
  FIndex := 0;
  FCancelled := False;
  SetLength(FDeltas, 2);
  D := EmptyDelta;
  D.Kind := sdkTextDelta;
  D.Text := AReplyText;
  FDeltas[0] := D;
  D := EmptyDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.HasUsage := True;
  D.Usage.InputTokens := 1;
  D.Usage.OutputTokens := Length(AReplyText);
  if D.Usage.OutputTokens < 1 then
    D.Usage.OutputTokens := 1;
  D.Usage.TotalTokens := D.Usage.InputTokens + D.Usage.OutputTokens;
  D.Done := True;
  FDeltas[1] := D;
end;

function TFakeCompletion.NextDelta(out Delta: TStreamDelta): Boolean;
begin
  if FCancelled or (FIndex > High(FDeltas)) then
  begin
    Delta := EmptyDelta;
    Exit(False);
  end;
  Delta := FDeltas[FIndex];
  Inc(FIndex);
  Result := True;
end;

procedure TFakeCompletion.Cancel;
begin
  FCancelled := True;
end;

constructor TFakeProvider.Create(const AReplyText: string);
begin
  inherited Create;
  FReplyText := AReplyText;
  FAPIKey := '';
  FBaseURL := '';
end;

procedure TFakeProvider.SetAPIKey(const Key: string);
begin
  FAPIKey := Key;
end;

procedure TFakeProvider.SetBaseURL(const URL: string);
begin
  FBaseURL := URL;
end;

function TFakeProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  Body: string;
  Last: TMessage;
  I: Integer;
  Acc: string;
begin
  Body := FReplyText;
  if (Length(Messages) > 0) and (FReplyText = 'fake-echo') then
  begin
    Last := Messages[High(Messages)];
    Acc := '';
    for I := 0 to High(Last.Parts) do
      if Last.Parts[I].Kind = pkText then
      begin
        if Acc <> '' then
          Acc := Acc + #10;
        Acc := Acc + Last.Parts[I].Text;
      end;
    Body := 'echo:' + Acc;
  end;
  Result := TFakeCompletion.Create(Body);
end;

function TFakeProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0].Id := 'fake-model';
  Result[0].DisplayName := 'Fake Provider Model';
end;

procedure EnsureFakeRegistered(const ReplyText: string);
var
  P: TLLMProvider;
begin
  if ProviderRegistered('fake') then
    Exit;
  P := TFakeProvider.Create(ReplyText);
  RegisterProvider('fake', P);
end;

end.
