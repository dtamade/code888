{ code888.server.lifecycle — daemon 进程生命周期信号（LR-28）

  SIGTERM/SIGINT 置"停止请求"，由 Accept 循环在每个节拍消费并转成现有
  StopEv 阶段机（优雅关停）；SIGHUP 置"重载请求"，0.2.0 不做热重载，
  循环打印一条明确提示后清除（LR-44 允许的"明确需重启"形态）。

  为什么用 flag 而不是在 handler 里调 StopEv：signal handler 只允许写
  一个进程级 Int32（异步信号安全）；Event.SetEvent 会取锁/分配，禁止。
  Accept 循环 50/200ms 节拍保证停止请求 ≤1 拍生效。

  nextpas.core.platform.signal 是唯一信号入口（禁用 FPC RTL BaseUnix）。
}
unit code888.server.lifecycle;

{$I nextpas.core.settings.inc}

interface

{ 安装 SIGTERM/SIGINT/SIGHUP handler；返回 False 表示宿主不支持
  （调用方只告警，不阻断 daemon 启动——Windows 等平台走默认处置）。 }
function DaemonSignalsInstall: Boolean;
{ 恢复默认处置（daemon 退出路径；重复调用幂等）。 }
procedure DaemonSignalsRestore;
{ 停止请求信号号（0 = 无请求）。 }
function DaemonStopSignal: Int32;
function DaemonStopRequested: Boolean;
{ SIGHUP 请求（消费方调用 Clear 后打印提示）。 }
function DaemonReloadRequested: Boolean;
procedure DaemonReloadClear;
{ 门测缝：直接注入停止/重载请求，不真发信号。 }
procedure DaemonRequestStopForTest(ASignal: Int32);
procedure DaemonRequestReloadForTest;
procedure DaemonSignalsResetForTest;

implementation

uses
  nextpas.core.base,
  nextpas.core.platform.signal;

var
  GStopSignal: Int32 = 0;
  GReload: Int32 = 0;
  GInstalled: Boolean = False;

procedure DaemonSignalHandler(ASignal: Int32); cdecl;
begin
  if ASignal = PLATFORM_SIGHUP then
    GReload := 1
  else
    GStopSignal := ASignal;
end;

function DaemonSignalsInstall: Boolean;
begin
  { 每个 signal 单独装；任一失败即回滚已装项，保持"全或全无"。 }
  if platform_signal_set(PLATFORM_SIGTERM, @DaemonSignalHandler) <> 0 then
    Exit(False);
  if platform_signal_set(PLATFORM_SIGINT, @DaemonSignalHandler) <> 0 then
  begin
    platform_signal_reset(PLATFORM_SIGTERM);
    Exit(False);
  end;
  if platform_signal_set(PLATFORM_SIGHUP, @DaemonSignalHandler) <> 0 then
  begin
    platform_signal_reset(PLATFORM_SIGTERM);
    platform_signal_reset(PLATFORM_SIGINT);
    Exit(False);
  end;
  GInstalled := True;
  Result := True;
end;

procedure DaemonSignalsRestore;
begin
  if not GInstalled then
    Exit;
  platform_signal_reset(PLATFORM_SIGTERM);
  platform_signal_reset(PLATFORM_SIGINT);
  platform_signal_reset(PLATFORM_SIGHUP);
  GInstalled := False;
end;

function DaemonStopSignal: Int32;
begin
  Result := GStopSignal;
end;

function DaemonStopRequested: Boolean;
begin
  Result := GStopSignal <> 0;
end;

function DaemonReloadRequested: Boolean;
begin
  Result := GReload <> 0;
end;

procedure DaemonReloadClear;
begin
  GReload := 0;
end;

procedure DaemonRequestStopForTest(ASignal: Int32);
begin
  GStopSignal := ASignal;
end;

procedure DaemonRequestReloadForTest;
begin
  GReload := 1;
end;

procedure DaemonSignalsResetForTest;
begin
  GStopSignal := 0;
  GReload := 0;
end;

end.
