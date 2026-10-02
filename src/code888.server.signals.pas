{ L3 codeServer888 §6：排队三信号纯面（codeServer888.server.signals）。
  排队位算法 + 预计等待公式 + 生效序回显判定全部纯函数；读数（QueueDepth/
  PoolPending/单 turn 延迟峰值）由调用方经 TurnStats/Pool 传入，本单元零 IO
  零锁零 core.net 依赖。对照 grok-build queue_depth（只数在飞，未给等待端
  三信号）；code888 三信号直接面向等待端断言。 }
unit code888.server.signals;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

{ 排队位：后来者在门排队中的序号（0 起；-1 = 未排队/已准入）。纯算术。 }
function QueuePosition(AQueuedBefore, AAdmittedBefore: Int64): Int64;

{ 预计等待 ms：排队位 × 单 turn 延迟峰值（调用方传 TurnStats 峰值；
  峰值 ≤0 回 0，不编造）。 }
function QueueWaitEstimateMs(APosition, ALatencyPeakMs: Int64): Int64;

{ 生效序回显判定：steer 到达序即消费序（FIFO），后来者序号 = 已消费数 +
  在队数；调用方回显合并后实际生效序。 }
function SteerEffectiveOrder(AConsumed, AQueued: Int64): Int64;

{ 三信号就绪：三值齐备（位 ≥0、等待 ≥0、取消入口存在）才向等待端回显；
  任一缺失回 False（不半报）。 }
function QueueSignalsReady(APosition, AWaitMs: Int64; ACanCancel: Boolean): Boolean;

implementation

function QueuePosition(AQueuedBefore, AAdmittedBefore: Int64): Int64;
begin
  if AQueuedBefore <= AAdmittedBefore then
    Exit(-1);
  Result := AQueuedBefore - AAdmittedBefore - 1;
end;

function QueueWaitEstimateMs(APosition, ALatencyPeakMs: Int64): Int64;
begin
  if (APosition < 0) or (ALatencyPeakMs <= 0) then
    Exit(0);
  Result := APosition * ALatencyPeakMs;
end;

function SteerEffectiveOrder(AConsumed, AQueued: Int64): Int64;
begin
  if (AConsumed < 0) or (AQueued < 0) then
    Exit(-1);
  Result := AConsumed + AQueued;
end;

function QueueSignalsReady(APosition, AWaitMs: Int64; ACanCancel: Boolean): Boolean;
begin
  Result := (APosition >= 0) and (AWaitMs >= 0) and ACanCancel;
end;

end.
