unit code888.provider.replay;
{**
 * ReplayProvider（D22 扩展）：零网络，按预录 StreamDelta 重放。
 * 与 Fake 同形 ILLMCompletion；用于确定性回归。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.protocol,
  code888.provider;

type
  TReplayProvider = class(TInterfacedObject, TLLMProvider)
  private
    FAPIKey: string;
    FBaseURL: string;
    FDeltas: TStreamDeltaArray;
  public
    constructor Create(const ADeltas: array of TStreamDelta);
    class function FromAssistantText(const AText: string): TReplayProvider; static;
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

procedure EnsureReplayRegistered(const AText: string = 'replay-reply');

implementation

constructor TReplayProvider.Create(const ADeltas: array of TStreamDelta);
var
  I: Integer;
begin
  inherited Create;
  SetLength(FDeltas, Length(ADeltas));
  for I := 0 to High(ADeltas) do
    FDeltas[I] := ADeltas[I];
  FAPIKey := '';
  FBaseURL := '';
end;

class function TReplayProvider.FromAssistantText(const AText: string): TReplayProvider;
var
  Ds: array of TStreamDelta;
  D: TStreamDelta;
begin
  SetLength(Ds, 2);
  D := EmptyStreamDelta;
  D.Kind := sdkTextDelta;
  D.Text := AText;
  Ds[0] := D;
  D := EmptyStreamDelta;
  D.Kind := sdkMessageEnd;
  D.FinishReason := frStop;
  D.Done := True;
  Ds[1] := D;
  Result := TReplayProvider.Create(Ds);
end;

procedure TReplayProvider.SetAPIKey(const Key: string);
begin
  FAPIKey := Key;
end;

{ B8：回放实现无 key 来源，恒不可刷新 }
procedure TReplayProvider.SetKeyEnvName(const AName: string);
begin
end;

function TReplayProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TReplayProvider.SetBaseURL(const URL: string);
begin
  FBaseURL := URL;
end;

function TReplayProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
begin
  Result := TBufferedCompletion.Create(FDeltas);
end;

function TReplayProvider.APIKey: string;
begin
  Result := FAPIKey;
end;

function TReplayProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0].Id := 'replay';
  Result[0].DisplayName := 'Replay Provider';
end;

procedure EnsureReplayRegistered(const AText: string);
var
  P: TLLMProvider;
begin
  if ProviderRegistered('replay') then
    Exit;
  P := TReplayProvider.FromAssistantText(AText);
  RegisterProvider('replay', P);
end;

end.
