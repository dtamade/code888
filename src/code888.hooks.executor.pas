unit code888.hooks.executor;
{**
 * M10 hooks 外部执行器：内置参考实现（CONTRACT §3.2 落地）。
 *
 * 设计：docs/hooks/EXECUTOR.md
 * 形态：专用消费者线程（单消费者保 FIFO）+ 有界任务队列 +
 *       gate 有界等待裁决（超时/异常/投递失败 → hfrBlocked fail-closed）。
 * 线程初始化：nextpas.core.thread.channel 底层依赖 platform.sync，
 *       平台线程经 nextpas.core.platform.thread（Linux=pthread）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.errors,
  nextpas.core.platform.thread,
  nextpas.core.platform.sync,
  nextpas.core.thread.channel,
  nextpas.core.process,
  nextpas.core.process.base,
  nextpas.core.time.base,
  code888.protocol,
  code888.session,
  code888.hooks,
  code888.version;

type
  { 投递上下文：THookContext 不可变共享快照（跨线程只读，#3d）。
    TEvent.Payload 为不可变 string（TOwnedJson），managed 引用计数共享即安全；
    Session 为只读引用（调用方保证只读面线程安全，否则不得投递含 session 项）。 }
  PExecCtx = ^THookContext;

  PExecGateSlot = ^TExecGateSlot;
  TExecGateSlot = record
    Mutex: TPlatformMutex;
    Cond: TPlatformCondVar;
    RefCount: Int32;    { 主线程 + 消费者各持 1；最后释放者销毁（超时竞态） }
    Done: Boolean;
    Result: THookFireResult;
  end;

  { 执行器投递项（纯 unmanaged：函数指针 + 指针，FIFO 队列零管理拷贝） }
  TExecItem = record
    Kind: Int32;              { 0 = observe，1 = gate }
    Cb: THookCallback;        { observe 回调 }
    GateCb: THookGateCallback;{ gate 回调 }
    Ctx: PExecCtx;
    Slot: PExecGateSlot;      { 仅 gate 项非 nil }
    TimeoutNs: Int64;         { K105: per-gate 超时分级，0=默认 FGateTimeoutNs }
  end;

  TExecChannel = specialize TChannel<TExecItem>;

  { 内置参考实现：SetExternalExecutor(THookExecutorImpl.Create(...)) 即可启用 }
  THookExecutorImpl = class(TInterfacedObject, THookExecutor)
  private
    FChannel: TExecChannel;
    FThread: TPlatformThreadRecord;
    FShuttingDown: Boolean;
    FGateTimeoutNs: Int64;
  public
    constructor Create(ACapacity: Integer = CODE888_HOOKS_EXEC_CAPACITY; AGateTimeoutMs: Int64 = CODE888_HOOKS_GATE_TIMEOUT_MS);
    destructor Destroy; override;
    { THookExecutor — K105 分级超时：ATimeoutMs 覆盖默认 FGateTimeoutNs }
    procedure Post(const ACb: THookCallback; const ACtx: THookContext);
    function InvokeGate(const ACb: THookGateCallback;
      const ACtx: THookContext; ATimeoutMs: Int64 = CODE888_HOOKS_GATE_TIMEOUT_MS): THookFireResult;
    procedure Shutdown;
    { K105: 外部命令门统一杀组示例：经 Command.Timeout(...).NewProcessGroup.MaxOutput 执行 }
    function InvokeGateCommand(const ACmd: string; ATimeoutSec: Integer): THookFireResult;
  end;

implementation

{ 响应槽引用计数释放：最后释放者销毁。
  超时路径：主线程先释放自己那份（可能不归零），消费者稍后写完再释放，无 use-after-free。 }
procedure ExecSlotRelease(ASlot: PExecGateSlot);
begin
  platform_mutex_lock(ASlot^.Mutex);
  Dec(ASlot^.RefCount);
  if ASlot^.RefCount <= 0 then
  begin
    platform_mutex_unlock(ASlot^.Mutex);
    platform_condvar_destroy(ASlot^.Cond);
    platform_mutex_destroy(ASlot^.Mutex);
    Dispose(ASlot);
  end
  else
    platform_mutex_unlock(ASlot^.Mutex);
end;

{ 专用消费者线程入口：顺序消费 FIFO（#3c），单回调异常隔离 }
function HookExecutorWorker(AArg: Pointer): Pointer; cdecl;
var
  Exec: THookExecutorImpl;
  Item: TExecItem;
  Ctx: PExecCtx;
  Slot: PExecGateSlot;
  D: THookDecision;
begin
  Exec := THookExecutorImpl(AArg);
  while Exec.FChannel.Receive(Item) do
  begin
    Ctx := Item.Ctx;
    if Item.Kind = 0 then
    begin
      try
        if Assigned(Item.Cb) then
          Item.Cb(Ctx^);
      except
        { observe 单回调异常隔离：不影响后续与主流程 }
      end;
      Dispose(Ctx);
    end
    else
    begin
      D := hdBlock;
      try
        if Assigned(Item.GateCb) then
          D := Item.GateCb(Ctx^);
      except
        D := hdBlock;   { 门异常 fail-closed（对齐同步核 deny-wins） }
      end;
      Dispose(Ctx);
      Slot := Item.Slot;
      platform_mutex_lock(Slot^.Mutex);
      Slot^.Done := True;
      case D of
        hdBlock: Slot^.Result := hfrBlocked;
        hdStop:  Slot^.Result := hfrStop;
        else     Slot^.Result := hfrContinue;
      end;
      platform_condvar_signal(Slot^.Cond);
      platform_mutex_unlock(Slot^.Mutex);
      ExecSlotRelease(Slot);
    end;
  end;
  Result := nil;
end;

constructor THookExecutorImpl.Create(ACapacity: Integer; AGateTimeoutMs: Int64);
begin
  inherited Create;
  { 无缓冲通道的 TrySend 需与接收方握手等待——observe 投递即返契约（#3b）
    要求永不阻塞，故容量必须 ≥1；构造期显式拒绝胜过静默退化无缓冲 }
  if ACapacity < 1 then
    raise EInvalidOperationError.Create('hook executor: capacity must be >= 1');
  FChannel := TExecChannel.Create(ACapacity);
  FShuttingDown := False;
  { 非正默认超时 → 回落常量（与 InvokeGate 的 ATimeoutMs<=0 取默认同约定，
    避免 0/负默认造成门恒立即超时） }
  if AGateTimeoutMs <= 0 then
    AGateTimeoutMs := CODE888_HOOKS_GATE_TIMEOUT_MS;
  FGateTimeoutNs := AGateTimeoutMs * 1000000;   { ms → ns }
  if FThread.Spawn(@HookExecutorWorker, Self) <> 0 then
    raise EInvalidOperationError.Create('hook executor: worker thread spawn failed');
end;

destructor THookExecutorImpl.Destroy;
begin
  Shutdown;
  { K5.3：channel 环形缓冲（4096 槽 ≈192KiB）随执行器释放；构造期抛错时
    FChannel 仍 nil，Free(nil) 安全。 }
  FChannel.Free;
  inherited Destroy;
end;

procedure THookExecutorImpl.Post(const ACb: THookCallback; const ACtx: THookContext);
var
  Item: TExecItem;
  Ctx: PExecCtx;
begin
  if FShuttingDown then
    Exit;                  { #3e：Shutdown 后不再投递 }
  New(Ctx);
  Ctx^ := ACtx;            { 深拷贝（managed 字段自动引用计数） }
  Item.Kind := 0;
  Item.Cb := ACb;
  Item.GateCb := nil;
  Item.Ctx := Ctx;
  Item.Slot := nil;
  Item.TimeoutNs := 0;
  if not FChannel.TrySend(Item) then
    Dispose(Ctx);          { 队列满 → 丢弃（不阻塞主流程，对齐 core.event） }
end;

function THookExecutorImpl.InvokeGate(const ACb: THookGateCallback;
  const ACtx: THookContext; ATimeoutMs: Int64): THookFireResult;
var
  Item: TExecItem;
  Ctx: PExecCtx;
  Slot: PExecGateSlot;
  LTimeoutNs: Int64;
begin
  Result := hfrBlocked;    { fail-closed 默认 }
  if FShuttingDown then
    Exit;                  { #3e }
  if ATimeoutMs <= 0 then
    LTimeoutNs := FGateTimeoutNs
  else if ATimeoutMs > High(Int64) div 1000000 then
    Exit                  { 荒谬等待（>292M 年）→ 直接 fail-closed，不做溢出乘法 }
  else
    LTimeoutNs := ATimeoutMs * 1000000;
  New(Ctx);
  Ctx^ := ACtx;
  New(Slot);
  platform_mutex_init(Slot^.Mutex);
  platform_condvar_init(Slot^.Cond);
  Slot^.RefCount := 2;
  Slot^.Done := False;
  Slot^.Result := hfrBlocked;
  Item.Kind := 1;
  Item.Cb := nil;
  Item.GateCb := ACb;
  Item.Ctx := Ctx;
  Item.Slot := Slot;
  Item.TimeoutNs := LTimeoutNs;
  if not FChannel.TrySend(Item) then
  begin
    { 投递失败（队列满/已关闭）→ 释放并 fail-closed }
    Dispose(Ctx);
    platform_condvar_destroy(Slot^.Cond);
    platform_mutex_destroy(Slot^.Mutex);
    Dispose(Slot);
    Exit;
  end;
  { 有界等待裁决：timedwait 返回时重新持有锁 — K105 分级超时 }
  platform_mutex_lock(Slot^.Mutex);
  while (not Slot^.Done) do
    if platform_condvar_timedwait(Slot^.Cond, Slot^.Mutex, LTimeoutNs) <> 0 then
      Break;               { 超时 → 保持 hfrBlocked fail-closed }
  if Slot^.Done then
    Result := Slot^.Result;
  platform_mutex_unlock(Slot^.Mutex);
  ExecSlotRelease(Slot);   { 主线程释放自己那份 }
end;

function THookExecutorImpl.InvokeGateCommand(const ACmd: string;
  ATimeoutSec: Integer): THookFireResult;
var
  Cmd: ICommand;
  Out_: TProcessOutput;
  ATimeoutMs: Int64;
begin
  Result := hfrBlocked; { fail-closed 默认 }
  ATimeoutMs := Int64(ATimeoutSec) * 1000;
  if ATimeoutMs <= 0 then
    ATimeoutMs := CODE888_HOOKS_GATE_TIMEOUT_MS;
  try
    Cmd := Command('/bin/sh')
      .Arg('-c')
      .Arg(ACmd)
      .Timeout(TDuration.FromMilliseconds(ATimeoutMs))
      .NewProcessGroup(True)
      .MaxOutput(64 * 1024);
    try
      Out_ := Cmd.Output;
      if Out_.TimedOut then
      begin
        Result := hfrBlocked; { 超时 fail-closed，文案 timed out after N ms }
        Exit;
      end;
      if Out_.ExitCode = GATE_EXIT_CODE then
        Result := hfrBlocked
      else if Out_.ExitCode <> 0 then
        Result := hfrBlocked
      else if Out_.StdOut <> '' then
        Result := hfrContinue
      else
        Result := hfrBlocked;
    except
      Result := hfrBlocked; { 异常 fail-closed }
    end;
  except
    Result := hfrBlocked; { 投递/构造失败 fail-closed }
  end;
end;

procedure THookExecutorImpl.Shutdown;
begin
  if FShuttingDown then
    Exit;
  FShuttingDown := True;
  { 构造期校验抛错时 RTL 调 Destroy：FChannel 仍 nil，跳过 Close；
    FThread 未 Spawn 时 Handle=nil，Wait 直接返回错误码 }
  if FChannel <> nil then
    FChannel.Close;          { 唤醒消费者：Receive 返回 False → 线程退出 }
  FThread.Wait;            { join }
end;

end.
