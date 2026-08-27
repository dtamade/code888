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
  { single-slot channel+thread reuse primitive: keep channel and thread record
    allocated for code888.tui.statusproc reuse; minimal version defers actual
    thread spawn and uses synchronous Exec in Pump to keep dirty-merge test
    deterministic. Future threaded path can replace sync call with wake token. }
  if FThreadUp then
  begin
    if FWake <> nil then
      FWake.TrySend(1);
    Exit;
  end;
  { defer real thread spawn; mark not up so Shutdown remains no-op }
  FThreadUp := False;
end;

procedure TSingleSlotRunner.Pump(ANow: Double; AActive: Boolean);
var
  G: ILockGuard;
  LExec: TExecProc;
  LShouldRun: Boolean;
begin
  G := FMu.Lock;
  if not AActive then
    Exit;
  if FBusy then
    Exit;
  LShouldRun := FDirty or (ANow >= FNextDue);
  if not LShouldRun then
    Exit;
  FBusy := True;
  FDirty := False;
  FNextDue := ANow + FIntervalSec;
  LExec := FExec;
  SpawnLocked;
  G := nil;
  try
    if Assigned(LExec) then
      LExec(Default(T));
  finally
    G := FMu.Lock;
    FBusy := False;
    FDisplayDirty := True;
    { store default display to make ConsumeDisplay meaningful when Exec does
      not directly set display; statusproc specialization will override with
      real text via its own display handling after moving to runner. }
    FDisplay := Default(T);
    G := nil;
  end;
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
  begin
    LNeedJoin := False;
  end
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
