{ MC1.3 controlled stream. The barrier follows a delivered first delta; cancel
  and explicit end-of-stream release are independent observable actions. }
unit test_stream_fixture;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.sync,
  code888.protocol,
  code888.provider,
  code888.provider.fake;

const
  ControlledStreamWaitNs: Int64 = 10000000000;
  ControlledStreamText = 'mc13-first-delta';

type
  TControlledStreamProbe = class(TInterfacedObject)
  private
    FMu: INativeMutex;
    FCalls, FCancels: Integer;
  public
    Entered, Release, Cancelled, Exited: IEvent;
    constructor Create;
    procedure CountCall;
    procedure CountCancel;
    function Calls: Integer;
    function Cancels: Integer;
  end;

  TControlledStreamCompletion = class(TInterfacedObject, ILLMCompletion)
  private
    FProbe: TControlledStreamProbe;
    FKeep: IInterface;
    FIndex: Integer;
  public
    constructor Create(AProbe: TControlledStreamProbe);
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
  end;

  TControlledStreamProvider = class(TInterfacedObject, TLLMProvider)
  private
    FProbe: TControlledStreamProbe;
    FKeep: IInterface;
    FInner: TLLMProvider;
  public
    constructor Create(AProbe: TControlledStreamProbe);
    procedure SetAPIKey(const Key: string);
    procedure SetBaseURL(const URL: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    function GetModels: specialize TArray<TLLMModel>;
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
  end;

implementation

constructor TControlledStreamProbe.Create;
begin
  inherited Create;
  FMu := Mutex;
  Entered := Event;
  Release := Event;
  Cancelled := Event;
  Exited := Event;
end;

procedure TControlledStreamProbe.CountCall;
begin
  FMu.Acquire;
  try Inc(FCalls); finally FMu.Release; end;
end;

procedure TControlledStreamProbe.CountCancel;
begin
  FMu.Acquire;
  try Inc(FCancels); finally FMu.Release; end;
  Cancelled.SetEvent;
end;

function TControlledStreamProbe.Calls: Integer;
begin
  FMu.Acquire;
  try Result := FCalls; finally FMu.Release; end;
end;

function TControlledStreamProbe.Cancels: Integer;
begin
  FMu.Acquire;
  try Result := FCancels; finally FMu.Release; end;
end;

constructor TControlledStreamCompletion.Create(AProbe: TControlledStreamProbe);
begin
  inherited Create;
  FProbe := AProbe;
  FKeep := AProbe;
end;

function TControlledStreamCompletion.NextDelta(out Delta: TStreamDelta): Boolean;
begin
  Delta := EmptyStreamDelta;
  Result := True;
  case FIndex of
    0:
      begin
        Delta.Kind := sdkTextDelta;
        Delta.Text := ControlledStreamText;
      end;
    1:
      begin
        FProbe.Entered.SetEvent;
        if not FProbe.Release.WaitTimeout(ControlledStreamWaitNs) then
          raise ECore.Create('controlled stream release timed out');
        FProbe.Exited.SetEvent;
        if FProbe.Cancels > 0 then Exit(False);
        Delta.Kind := sdkMessageEnd;
        Delta.FinishReason := frStop;
        Delta.HasUsage := True;
        Delta.Usage.InputTokens := 1;
        Delta.Usage.OutputTokens := 1;
        Delta.Usage.TotalTokens := 2;
        Delta.Done := True;
      end;
  else Exit(False);
  end;
  Inc(FIndex);
end;

procedure TControlledStreamCompletion.Cancel;
begin
  FProbe.CountCancel;
end;

constructor TControlledStreamProvider.Create(AProbe: TControlledStreamProbe);
begin
  inherited Create;
  FProbe := AProbe;
  FKeep := AProbe;
  FInner := TFakeProvider.Create;
end;

procedure TControlledStreamProvider.SetAPIKey(const Key: string);
begin FInner.SetAPIKey(Key); end;

procedure TControlledStreamProvider.SetBaseURL(const URL: string);
begin FInner.SetBaseURL(URL); end;

function TControlledStreamProvider.APIKey: string;
begin Result := FInner.APIKey; end;

procedure TControlledStreamProvider.SetKeyEnvName(const AName: string);
begin FInner.SetKeyEnvName(AName); end;

function TControlledStreamProvider.RefreshAPIKey: Boolean;
begin Result := FInner.RefreshAPIKey; end;

function TControlledStreamProvider.GetModels: specialize TArray<TLLMModel>;
begin Result := FInner.GetModels; end;

function TControlledStreamProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
begin
  FProbe.CountCall;
  Result := TControlledStreamCompletion.Create(FProbe);
end;

end.
