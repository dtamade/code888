unit code888.tui.statusproc;

{**
 * K103 — command 型状态行执行器：外进程短命拉起，stdout 首行作状态段文本。
 *
 * 三家对照与裁决见 docs/plans/status-command-draft.md：
 *  · cadence 锚 grok-build——interval 从运行结束起算（end-anchored）、
 *    到点重挂、在飞跳过（欠账合并为单次）
 *  · 失败计门锚 grok POLL_FAILURES_TO_PAINT=3：连续失败保持 last-good，
 *    第 3 次才画错误；无任何确认内容时首败即画；成功清 streak
 *  · 退出码语义锚 grok——有输出优先于退出码（`printf ok; exit 3`→ok）
 *  · 超时 10s + 输出上限 64KiB 锚 grok COMMAND_TIMEOUT/MAX_COMMAND_OUTPUT
 *  · 载体 core ICommand：/bin/sh -c + NewProcessGroup(True)（超时 kill_group
 *    全组击杀，含 sh 孙进程）+ Dir(root) + GIT 加固 env
 *  · 决策核注入式（SetRunProc 换假启动）确定性门测；生产=持久消费者线程
 *    （hooks.executor 同款 TChannel + TPlatformThreadRecord 单槽）
 *}

interface

uses
  nextpas.core.base,
  nextpas.core.sync,
  nextpas.core.thread.channel,
  nextpas.core.platform.thread,
  nextpas.core.process,
  nextpas.core.process.base;

const
  { 锚 grok command.rs COMMAND_TIMEOUT=10s }
  kStatusCmdTimeoutMs = 10000;
  { 锚 grok MAX_COMMAND_OUTPUT_BYTES=64KiB }
  kStatusCmdMaxBytes = 65536;
  { 锚 grok POLL_FAILURES_TO_PAINT=3：poll 连败保持 last-good 的容忍窗 }
  kStatusFailPaintAfter = 3;

type
  { 启动钩子——生产=SpawnRealRun（线程槽）；测试注入假启动后手动 FinishRun。
    ACmd 为配置原文；shell 组合在执行层做，注入面只看命令串。 }
  TRunProc = procedure(const ACmd: string) of object;

  TStatusCmdRunner = class
  private
    FMu: INativeMutex;
    FWake: specialize TChannel<Integer>;
    FThread: TPlatformThreadRecord;
    FThreadUp: Boolean;
    FStop: Boolean;
    FCmd: string;
    FRoot: string;
    FIntervalSec: Integer;
    FNextDueSec: Double;
    FInFlight: Boolean;
    FFailStreak: Integer;
    FDisplay: string;
    FDirty: Boolean;
    FRefreshPending: Boolean;
    FPendText: string;
    FPendErr: string;
    FPendDone: Boolean;
    FWorkerCmd: string;
    FWorkerRoot: string;
    FWorkerCols: Integer;
    FWorkerRows: Integer;
    FCols: Integer;
    FRows: Integer;
    FRunProc: TRunProc;
    procedure AbsorbLocked(const ANowSec: Double);
    procedure SpawnRealRun;
  public
    constructor Create;
    destructor Destroy; override;
    { 配置命令与会话根（子进程 cwd）；AIntervalSec 钳 1..86400（锚 grok） }
    procedure Configure(const ACmd, ARoot: string; AIntervalSec: Integer);
    procedure UpdateViewport(ACols, ARows: Integer);
    { 注入启动钩子（不调 = 生产线程路径） }
    procedure SetRunProc(AProc: TRunProc);
    { loop tick 泵：吸收完成结果 + 到期见闲发起。AActive=False（slmOff 或
      items 无 slCommand）时不发起——隐藏≠继续烧进程 }
    procedure Pump(const ANowSec: Double; AActive: Boolean);
    procedure RequestRefresh;
    { 运行完成交付（worker 线程 / 测试注入调用）；''/'' = 空输出成功 }
    procedure FinishRun(const AText, AErr: string);
    { 投影取用：显示串有变化时 True 并清脏标记（同值去重不重渲） }
    function ConsumeDisplay(out AText: string): Boolean;
  end;

{ 纯函数：剥 ANSI 转义序列（CSI/OSC/单字符 ESC），其余字节原样保留。
  段粒度只需丢转义——ParseAnsiLines 是整块终端仿真（erase/cursor/SGR 态），
  单行段场景过重；多行命令块视图出现时再切 core 解析器。 }
function StatusStripEscapes(const AValue: string): string;

{ 纯函数：首个非空白行（纯空白行跳过；全空白 → ''）。外进程多行输出在
  单行段形态下取首行，其余丢弃——对 grok 保 5 行的有意偏离（立项 §0）。 }
function StatusFirstLine(const AValue: string): string;

{ 生产执行一发：/bin/sh -c + 进程组 + 超时/上限钳制；grok 退出码语义——
  有展示文本则 AErr 空，空输出且失败才报 'exit N'/'timed out'/'failed'。
  恒返回 True（失败进 AErr 文案）；Result 预留给未来同步化接口。 }
function StatusCmdExecute(const ACmd, ARootDir: string;
  out AText, AErr: string; ACols: Integer = 0; ARows: Integer = 0): Boolean;

implementation

uses
  nextpas.core.time.base,
  nextpas.core.errors;

function StatusWorkerBody(AArg: Pointer): Pointer; cdecl; forward;

function StatusStripEscapes(const AValue: string): string;
var
  i, j, n: Integer;
  c: Char;
  dst: PChar;
begin
  n := Length(AValue);
  if n = 0 then
    Exit('');
  SetLength(Result, n);
  dst := PChar(Result);
  j := 0;
  i := 1;
  while i <= n do
  begin
    c := AValue[i];
    if (c = #27) and (i < n) then
    begin
      case AValue[i + 1] of
        '[': { CSI: params/intermediates until $40..$7E terminator }
          begin
            Inc(i, 2);
            while (i <= n) and not (Byte(AValue[i]) in [$40..$7E]) do
              Inc(i);
            if i <= n then
              Inc(i);
            Continue;
          end;
        ']': { OSC: BEL or ESC \ terminator }
          begin
            Inc(i, 2);
            while i <= n do
              if AValue[i] = #7 then
              begin
                Inc(i);
                Break;
              end
              else if (AValue[i] = #27) and (i < n) and (AValue[i + 1] = '\') then
              begin
                Inc(i, 2);
                Break;
              end
              else
                Inc(i);
            Continue;
          end;
      else { single-char ESC sequence }
        Inc(i, 2);
        Continue;
      end;
    end;
    dst[j] := c;
    Inc(j);
    Inc(i);
  end;
  SetLength(Result, j);
end;

function StatusFirstLine(const AValue: string): string;
var
  i, s, e, n: Integer;
begin
  n := Length(AValue);
  i := 1;
  while i <= n do
  begin
    s := i;
    while (i <= n) and (AValue[i] <> #10) do
      Inc(i);
    e := i - 1;
    while (e >= s) and (AValue[e] in [#13, ' ', #9]) do
      Dec(e);
    if e >= s then
    begin
      Result := Copy(AValue, s, e - s + 1);
      Exit;
    end;
    if i <= n then
      Inc(i);
  end;
  Result := '';
end;

function StatusCmdExecute(const ACmd, ARootDir: string;
  out AText, AErr: string; ACols: Integer = 0; ARows: Integer = 0): Boolean;
var
  Out_: TProcessOutput;
  LCmd: ICommand;
begin
  Result := True;
  AText := '';
  AErr := '';
  try
    LCmd := Command('/bin/sh')
      .Arg('-c')
      .Arg(ACmd)
      .Stdin(stNull)
      .Stdout(stPiped)
      .Stderr(stNull)
      .EnvAdd('GIT_OPTIONAL_LOCKS', '0')     { 锚 codex 探针 / grok pager_env }
      .EnvAdd('GIT_TERMINAL_PROMPT', '0')
      .NewProcessGroup(True)                 { 超时 kill_group 全组（含孙进程） }
      .Timeout(TDuration.FromMilliseconds(kStatusCmdTimeoutMs))
      .MaxOutput(kStatusCmdMaxBytes);
    if ACols > 0 then
      LCmd := LCmd.EnvAdd('COLUMNS', IntToStr(ACols));
    if ARows > 0 then
      LCmd := LCmd.EnvAdd('LINES', IntToStr(ARows));
    if ARootDir <> '' then
      LCmd := LCmd.Dir(ARootDir);            { 空 root → 继承进程 cwd }
    Out_ := LCmd.Output;
    AText := StatusFirstLine(StatusStripEscapes(Out_.StdOut));
    if AText <> '' then
      Exit;                                  { 有输出优先于退出码（锚 grok） }
    if Out_.TimedOut or Out_.Cancelled then
      AErr := 'timed out'
    else if Out_.Status = psSignaled then
      AErr := 'killed by signal'
    else if Out_.ExitCode <> 0 then
      AErr := 'exit ' + IntToStr(Out_.ExitCode);
  except
    on PE: EProcessError do
    begin
      if PE.TimedOut then
        AErr := 'timed out'
      else
        AErr := 'failed';
    end;
    on ECore: Exception do
      AErr := 'failed';                      { spawn 失败等——文案统一 }
  end;
end;

procedure TStatusCmdRunner.AbsorbLocked(const ANowSec: Double);
begin
  { 前置：调用方持锁、FPendDone=True }
  FPendDone := False;
  if FPendErr <> '' then
  begin
    Inc(FFailStreak);
    { 连败计门（锚 grok POLL_FAILURES_TO_PAINT）；无任何确认内容时首败即画 }
    if (FFailStreak >= kStatusFailPaintAfter) or (FDisplay = '') then
    begin
      FDisplay := 'cmd_err=' + FPendErr;
      FDirty := True;
    end;
  end
  else
  begin
    FFailStreak := 0;
    if FPendText <> FDisplay then
    begin
      FDisplay := FPendText;
      FDirty := True;
    end;
  end;
  { cadence 锚 grok：interval 从运行结束起算 }
  FNextDueSec := ANowSec + FIntervalSec;
  FInFlight := False;
end;

constructor TStatusCmdRunner.Create;
begin
  inherited Create;
  FMu := RecursiveMutex;
  FWake := specialize TChannel<Integer>.Create(4);
  FIntervalSec := 10;
  FNextDueSec := 0;   { 首拉立即——code888 无事件触发系统，等一个 interval 才
                        有首帧反人类；对 grok 初挂 now+interval 的有意偏离 }
end;

destructor TStatusCmdRunner.Destroy;
var
  G: ILockGuard;
begin
  G := FMu.Lock;
  FStop := True;
  G := nil;
  if FThreadUp then
  begin
    FWake.TrySend(1);      { 叫醒消费循环使其观察 FStop }
    FThread.Wait;          { join（最坏等一次在飞 exec 到超时帽） }
  end;
  inherited Destroy;
end;

procedure TStatusCmdRunner.Configure(const ACmd, ARoot: string;
  AIntervalSec: Integer);
var
  G: ILockGuard;
begin
  if AIntervalSec < 1 then
    AIntervalSec := 1
  else if AIntervalSec > 86400 then
    AIntervalSec := 86400;                 { 锚 grok MIN/MAX_REFRESH_INTERVAL_SECS }
  G := FMu.Lock;
  FCmd := ACmd;
  FRoot := ARoot;
  FIntervalSec := AIntervalSec;
end;

procedure TStatusCmdRunner.UpdateViewport(ACols, ARows: Integer);
var
  G: ILockGuard;
begin
  G := FMu.Lock;
  FCols := ACols;
  FRows := ARows;
end;

procedure TStatusCmdRunner.SetRunProc(AProc: TRunProc);
var
  G: ILockGuard;
begin
  G := FMu.Lock;
  FRunProc := AProc;
end;

procedure TStatusCmdRunner.RequestRefresh;
var
  G: ILockGuard;
begin
  G := FMu.Lock;
  FRefreshPending := True;
end;

procedure TStatusCmdRunner.Pump(const ANowSec: Double; AActive: Boolean);
var
  G: ILockGuard;
  DoRefresh: Boolean;
begin
  G := FMu.Lock;
  if FPendDone then
    AbsorbLocked(ANowSec);
  if (not AActive) or FInFlight or (FCmd = '') then
    Exit;
  DoRefresh := FRefreshPending;
  if DoRefresh then
  begin
    FRefreshPending := False;
    FInFlight := True;
    FWorkerCmd := FCmd;
    FWorkerRoot := FRoot;
    FWorkerCols := FCols;
    FWorkerRows := FRows;
    if FRunProc <> nil then
    begin
      G := nil;
      FRunProc(FWorkerCmd);
    end
    else
    begin
      G := nil;
      SpawnRealRun;
    end;
    FNextDueSec := ANowSec + FIntervalSec;
    Exit;
  end;
  if ANowSec >= FNextDueSec then
  begin
    FInFlight := True;
    FWorkerCmd := FCmd;
    FWorkerRoot := FRoot;
    FWorkerCols := FCols;
    FWorkerRows := FRows;
    if FRunProc <> nil then
    begin
      G := nil;          { 先放锁再回调——假启动可能同拍 FinishRun 重入取锁 }
      FRunProc(FWorkerCmd);
    end
    else
    begin
      G := nil;
      SpawnRealRun;
    end;
  end;
end;

procedure TStatusCmdRunner.SpawnRealRun;
begin
  if not FThreadUp then
  begin
    if FThread.Spawn(@StatusWorkerBody, Self) = 0 then
    begin
      FThreadUp := True;
      FWake.TrySend(1);      { 首发令牌——worker 阻塞在 Receive 等唤醒 }
    end
    else
    begin
      FInFlight := False;                { spawn 失败：如实记一次失败 }
      FinishRun('', 'failed');
    end;
  end
  else
    FWake.TrySend(1);                    { 常驻消费者：投递唤醒令牌 }
end;

procedure TStatusCmdRunner.FinishRun(const AText, AErr: string);
var
  G: ILockGuard;
begin
  G := FMu.Lock;
  FPendText := AText;
  FPendErr := AErr;
  FPendDone := True;
end;

function TStatusCmdRunner.ConsumeDisplay(out AText: string): Boolean;
var
  G: ILockGuard;
begin
  G := FMu.Lock;
  Result := FDirty;
  if FDirty then
  begin
    AText := FDisplay;
    FDirty := False;
  end
  else
    AText := '';
end;

{ 常驻 worker：Receive 阻塞等唤醒令牌 → 观察停机 → 执行 → 交付。
  FWorkerCmd/FWorkerRoot 由 Pump 在发令牌前写好，channel 往返提供次序。 }
function StatusWorkerBody(AArg: Pointer): Pointer; cdecl;
var
  R: TStatusCmdRunner absolute AArg;
  Tok: Integer;
  T, E: string;
  LCmd, LRoot: string;
  LCols, LRows: Integer;
  Stop: Boolean;
  G: ILockGuard;
begin
  Result := nil;
  while R.FWake.Receive(Tok) do
  begin
    G := R.FMu.Lock;
    Stop := R.FStop;
    LCmd := R.FWorkerCmd;
    LRoot := R.FWorkerRoot;
    LCols := R.FWorkerCols;
    LRows := R.FWorkerRows;
    G := nil;
    if Stop then
      Break;
    T := '';
    E := '';
    if StatusCmdExecute(LCmd, LRoot, T, E, LCols, LRows) then
      R.FinishRun(T, E)
    else
      R.FinishRun('', 'failed');         { 在飞结果绝不因停机而吞 }
  end;
end;

end.
