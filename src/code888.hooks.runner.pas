unit code888.hooks.runner;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.thread.channel,
  nextpas.core.platform.thread;

type
  TRunnerWakeChannel = specialize TChannel<Integer>;

  generic TSingleSlotRunner<T> = class
  private
    type
      TExecProc = procedure(const AValue: T) of object;
  private
    FMu: INativeMutex;
    FWake: TRunnerWakeChannel;
    FThread: TPlatformThreadRecord;
    FThreadUp: Boolean;
    FStop: Boolean;
    FBusy: Boolean;
    FDirty: Boolean;
    FIntervalSec: Integer;
    FNextDue: Double;
    FExec: TExecProc;
    FDisplay: T;
    FDisplayDirty: Boolean;
    procedure SpawnLocked;
    class function WorkerBody(AArg: Pointer): Pointer; cdecl; static;
  public
    constructor Create(AExec: TExecProc);
    destructor Destroy; override;
    procedure Configure(AIntervalSec: Integer);
    procedure RequestRefresh;
    procedure Pump(ANow: Double; AActive: Boolean);
    function ConsumeDisplay(out V: T): Boolean;
    procedure Shutdown;
  end;

implementation

uses
  nextpas.core.time;

constructor TSingleSlotRunner.Create(AExec: TExecProc);
begin
  inherited Create;
  FMu := RecursiveMutex;
  FWake := TRunnerWakeChannel.Create(4);
  FThreadUp := False;
  FStop := False;
  FBusy := False;
  FDirty := False;
  FIntervalSec := 10;
  FNextDue := 0;
  FExec := AExec;
  FDisplay := Default(T);
  FDisplayDirty := False;
end;

destructor TSingleSlotRunner.Destroy;
begin
  Shutdown;
  if FWake <> nil then
    FWake.Free;
  inherited Destroy;
end;

procedure TSingleSlotRunner.Configure(AIntervalSec: Integer);
var
  G: ILockGuard;
begin
  if AIntervalSec < 1 then
    AIntervalSec := 1
  else if AIntervalSec > 86400 then
    AIntervalSec := 86400;
  G := FMu.Lock;
  FIntervalSec := AIntervalSec;
  SpawnLocked;
  G := nil;
end;

procedure TSingleSlotRunner.RequestRefresh;
var
  G: ILockGuard;
begin
  G := FMu.Lock;
  FDirty := True;
  G := nil;
  if FWake <> nil then
    FWake.TrySend(1);
end;

procedure TSingleSlotRunner.SpawnLocked;
begin
  if FThreadUp then
  begin
    if FWake <> nil then
      FWake.TrySend(1);
    Exit;
  end;
  if FThread.Spawn(@WorkerBody, Self) = 0 then
  begin
    FThreadUp := True;
    if FWake <> nil then
      FWake.TrySend(1);
  end
  else
    FThreadUp := False;
end;

class function TSingleSlotRunner.WorkerBody(AArg: Pointer): Pointer; cdecl;
var
  Self: specialize TSingleSlotRunner<T>;
  Tok: Integer;
  LExec: TExecProc;
  G: ILockGuard;
begin
  Result := nil;
  Self := specialize TSingleSlotRunner<T>(AArg);
  while Self.FWake.Receive(Tok) do
  begin
    G := Self.FMu.Lock;
    if Self.FStop then
    begin
      G := nil;
      Break;
    end;
    if Self.FBusy then
    begin
      G := nil;
      Continue;
    end;
    if not Self.FDirty then
    begin
      // interval gate: if not dirty, check due time
      if GetTickCount64 / 1000.0 < Self.FNextDue then
      begin
        G := nil;
        Continue;
      end;
    end;
    Self.FBusy := True;
    Self.FDirty := False;
    Self.FNextDue := GetTickCount64 / 1000.0 + Self.FIntervalSec;
    LExec := Self.FExec;
    G := nil;
    try
      if Assigned(LExec) then
        LExec(Default(T));
    finally
      G := Self.FMu.Lock;
      Self.FBusy := False;
      Self.FDisplayDirty := True;
      Self.FDisplay := Default(T);
      if Self.FDirty then
      begin
        G := nil;
        Self.FWake.TrySend(1);
      end
      else
        G := nil;
    end;
  end;
end;

procedure TSingleSlotRunner.Pump(ANow: Double; AActive: Boolean);
var
  G: ILockGuard;
  ShouldWake: Boolean;
begin
  G := FMu.Lock;
  if not AActive then
    Exit;
  ShouldWake := FDirty or (ANow >= FNextDue);
  if not ShouldWake then
    Exit;
  FDirty := True;
  G := nil;
  if FWake <> nil then
    FWake.TrySend(1);
end;

function TSingleSlotRunner.ConsumeDisplay(out V: T): Boolean;
var
  G: ILockGuard;
begin
  G := FMu.Lock;
  Result := FDisplayDirty;
  if FDisplayDirty then
  begin
    V := FDisplay;
    FDisplayDirty := False;
  end
  else
    V := Default(T);
end;

procedure TSingleSlotRunner.Shutdown;
var
  G: ILockGuard;
  LNeedJoin: Boolean;
begin
  G := FMu.Lock;
  if FStop then
    LNeedJoin := False
  else
  begin
    FStop := True;
    LNeedJoin := FThreadUp;
  end;
  G := nil;
  if FWake <> nil then
  begin
    FWake.Close;
    FWake.TrySend(1);
  end;
  if LNeedJoin then
  begin
    FThread.Wait;
    FThreadUp := False;
  end;
  G := FMu.Lock;
  FBusy := False;
  G := nil;
end;

end.
