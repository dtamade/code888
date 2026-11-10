unit code888.hooks.runner;

{**
 * hooks.runner — 通用单槽运行器原语（generic TSingleSlotRunner<T> + TRunnerWakeChannel）。
 * 同款模式收敛自 hooks.executor（TChannel + TPlatformThreadRecord 单消费者；
 * dirty 合并 + Pump 活性门 + ConsumeDisplay 去重 + Shutdown 排空）。
 * 裁决（审计 L1#6，2026-11-11）：**不合并、保持双实现**。
 * 生产 `tui.statusproc.TStatusCmdRunner` 虽同构于本单槽模式（dirty 合并 +
 * Pump 活性门 + ConsumeDisplay 去重 + Shutdown 排空），但额外承载命令/根路径、
 * 失败退避（FFailStreak）、视图尺寸、有界让渡 detach、R836 文案等业务语义；
 * 令其实例化本泛型会把业务字段挤进回调闭包/外挂状态，反而破坏可读性与
 * 线程归属。本泛型是纯调度原语（当前消费：tests/tui/test_runner.lpr 单槽门测），
 * 二者职责不同、各自单源，**不是待办挂账**。此为明确裁决，不再「待 TUI 域裁决」。
 */}


{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.thread.channel,
  code888.version,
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

// RAII: G:=FMu.Lock lifetime manages mutex; assigned-but-never-read is intentional.
// Narrow suppression to implementation only (interface keeps diagnostics).
{$PUSH}{$HINTS OFF}{$NOTES OFF}

constructor TSingleSlotRunner.Create(AExec: TExecProc);
begin
  inherited Create;
  FMu := RecursiveMutex;
  FWake := TRunnerWakeChannel.Create(4);
  FThreadUp := False;
  FStop := False;
  FBusy := False;
  FDirty := False;
  FIntervalSec := CODE888_INTERVAL_DEFAULT_SEC;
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
  if AIntervalSec < CODE888_INTERVAL_MIN_SEC then
    AIntervalSec := CODE888_INTERVAL_MIN_SEC
  else if AIntervalSec > CODE888_INTERVAL_MAX_SEC then
    AIntervalSec := CODE888_INTERVAL_MAX_SEC;
  G := FMu.Lock;
  FIntervalSec := AIntervalSec;
end;

procedure TSingleSlotRunner.RequestRefresh;
var
  G: ILockGuard;
  DoSend: Boolean;
begin
  G := FMu.Lock;
  DoSend := not FDirty;
  FDirty := True;
  G := nil;
  if DoSend and (FWake <> nil) then
    FWake.TrySend(1);
end;

procedure TSingleSlotRunner.SpawnLocked;
begin
  if FThreadUp then
    Exit;
  if FThread.Spawn(@WorkerBody, Self) = 0 then
    FThreadUp := True
  else
  begin
    FBusy := False;
    FDisplayDirty := True;
  end;
end;

procedure TSingleSlotRunner.Pump(ANow: Double; AActive: Boolean);
var
  G: ILockGuard;
  LShouldRun: Boolean;
begin
  G := FMu.Lock;
  if not AActive then
    Exit;
  if FBusy then
  begin
    if not FDirty then
    begin
      FDirty := True;
      G := nil;
      if FWake <> nil then
        FWake.TrySend(1);
    end;
    Exit;
  end;
  { ANow 来自 GetTickCount64/1000 单调源；防墙钟回拨导致长饿死：若 ANow 远小于 FNextDue 则重置 due }
  if (FNextDue <> 0) and (ANow + FIntervalSec < FNextDue) then
    FNextDue := ANow;
  LShouldRun := FDirty or (ANow >= FNextDue);
  if not LShouldRun then
    Exit;
  FBusy := True;
  FDirty := False;
  FNextDue := ANow + FIntervalSec;
  SpawnLocked;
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

class function TSingleSlotRunner.WorkerBody(AArg: Pointer): Pointer; cdecl;
var
  R: TSingleSlotRunner absolute AArg;
  Tok: Integer;
  Stop: Boolean;
  Exec: TExecProc;
  G: ILockGuard;
  ShouldRun: Boolean;
begin
  Result := nil;
  while R.FWake.Receive(Tok) do
  begin
    G := R.FMu.Lock;
    Stop := R.FStop;
    Exec := R.FExec;
    ShouldRun := R.FBusy or R.FDirty;
    if Stop then
      Break;
    if not ShouldRun then
    begin
      G := nil;
      Continue;
    end;
    if not R.FBusy then
    begin
      R.FBusy := True;
      R.FDirty := False;
    end;
    G := nil;
    try
      if Assigned(Exec) then
        Exec(Default(T));
    except
      { 单回调异常隔离：不影响后续调度与显示 }
    end;
    G := R.FMu.Lock;
    R.FBusy := False;
    R.FDisplayDirty := True;
    R.FDisplay := Default(T);
    { 若执行期间又有 RequestRefresh 置 dirty，保留 dirty 供下一轮 Receive 正常调度，
      避免同线程立即二次执行导致的自旋/活锁；下一轮循环经 ShouldRun 正常进入。 }
    G := nil;
  end;
end;

{$POP}
end.
