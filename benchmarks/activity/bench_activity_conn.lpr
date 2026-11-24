{ MC3 连接面预算基准（1/2/8/32 连接），与 bench_activity（纯 activity）配套。

  口径（§6e.6 预算校准项，先校准后冻结）：
    - idle CPU：N 连接全部订阅 activity/stream、readers 阻塞读、无 turn 时的
      进程 CPU 时间 / 墙钟（µs CPU per wall-s）与上下文切换增量（/proc/self/status）
    - 控制 p95：流式中并发 state/get 往返延迟（发送时刻 → 读线程收帧时刻）
    - 增量可见延迟：provider delta 放行时刻 → 客户端读到该 delta 活动帧时刻
    - 队列字节峰值：ConnDeliveryStats 的 Enqueued-Flushed 余量在流式中的峰值
      （近似口径：含在飞字节；drop 计数另报 SlowDropBytes/DropClosed）
    - 线程数：/proc/self/status Threads（含 bench 自身 N 条 reader，按行标注）
    - 10 万 delta 保留堆：memtrack CurrentBytes（turn 结束、会话仍存活）对
      基线增量；随后下一稠密帧（state/get）往返仍被接受（延迟 + 存活计数）

  测量走 core 门面 + /proc 自解析（core 无 getrusage/线程数 API 的口径注记见
  docs/design-conventions 测量能力清单）；CPU 时间用 POSIX clock_gettime FFI
  （CLOCK_PROCESS_CPUTIME_ID=2，先例 benchmarks/session/bench_session_open.lpr），
  单调时钟 CLOCK_MONOTONIC=1 同 FFI。

  provider 注入：RegisterProvider('fake', …) 吃 daemon 默认兜底名（同
  bench_turn 既有做法）；两参 ChatCompletion 无 sessionId，turn 文本嵌
  '#bk:<conn>#' 路由键，provider 扫 Messages 定流（历史轮同键，取首个命中即可）。
  无键调用（compact 摘要等）拿到立即终态的空流，不占 worker。

  连接面：真 socket + ServeAcceptLoop 生产装配（TConnSink 出站队列 + writer
  线程 + 异步 turn 池）——与 test_daemon_fixture/bench_turn 同一夹具，零第二套。

  用法：
    build/bin/bench_activity_conn
    BENCH_ROSTERS=1,8 BENCH_DELTAS=20000 BENCH_IDLE_MS=1500 build/bin/bench_activity_conn
  原始输出落盘：tee build/logs/mc3-bench/conn-<ts>.log（runner 负责）。

  判定不在此处：数值先按 CAL 流程多轮取样进 scripts/bench-check.sh THR 表后
  才冻结门限；未登记前 bench-check 报 UNREGISTERED（红），属预期流程态。 }

program bench_activity_conn;

{$mode objfpc}{$H+}

uses
  {$ifdef unix}
  nextpas.core.thread.init,
  {$endif}
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.net,
  nextpas.core.net.intf,
  nextpas.core.thread,
  nextpas.core.thread.pool,
  nextpas.core.sync,
  nextpas.core.sync.base,
  nextpas.core.sync.intf,
  nextpas.core.time,
  nextpas.core.time.base,
  nextpas.core.text,
  nextpas.core.text.conv,
  nextpas.core.os.env,
  nextpas.core.bench.memtrack,
  code888.protocol.types,
  code888.provider,
  code888.server.conn,
  code888.server.activity,
  code888.server.daemon,
  code888.runtime.sched,
  test_daemon_fixture;

{ ── 时钟与 /proc 读数（core 测量能力缺口的自解析口径） ── }

{$ifdef unix}
function clock_gettime(clk_id: Int32; tp: Pointer): Int32; cdecl;
  external 'c' name 'clock_gettime';
{$endif}

const
  kClockMonotonic = 1;
  kClockProcessCpuTimeId = 2;

type
  TTimespec = record
    tv_sec: Int64;
    tv_nsec: Int64;
  end;

function NowMonoNs: Int64;
var
  TS: TTimespec;
begin
  Result := 0;
  {$ifdef unix}
  if clock_gettime(kClockMonotonic, @TS) = 0 then
    Result := TS.tv_sec * 1000000000 + TS.tv_nsec;
  {$endif}
  if Result = 0 then
    Result := Int64(GetTickCount64) * 1000000;
end;

function ProcessCpuMs: Double;
var
  TS: TTimespec;
begin
  Result := 0;
  {$ifdef unix}
  if clock_gettime(kClockProcessCpuTimeId, @TS) = 0 then
  begin
    Result := TS.tv_sec * 1000.0 + TS.tv_nsec / 1000000.0;
    Exit;
  end;
  {$endif}
  Result := GetTickCount64 * 1.0; { 回退：墙钟，标 ENV 行注明 }
end;

{ /proc/self/status 单值解析：'voluntary_ctxt_switches:' / 'Threads:' / 'VmRSS:' }
function ProcStatusInt(const AKey: string): Int64;
var
  Text, Line: string;
  I, P, J: Integer;
  V: Int64;
begin
  Result := -1;
  try
    Text := ReadFileText('/proc/self/status');
  except
    Exit;
  end;
  I := 1;
  while I <= Length(Text) do
  begin
    P := Pos(#10, Copy(Text, I, MaxInt));
    if P = 0 then
      P := Length(Text) - I + 2;
    Line := Copy(Text, I, P - 1);
    if Copy(Line, 1, Length(AKey)) = AKey then
    begin
      J := Length(AKey) + 1;
      while (J <= Length(Line)) and (Line[J] in [' ', #9]) do
        Inc(J);
      V := 0;
      while (J <= Length(Line)) and (Line[J] in ['0'..'9']) do
      begin
        V := V * 10 + (Ord(Line[J]) - Ord('0'));
        Inc(J);
      end;
      Result := V;
      Exit;
    end;
    I := I + P;
  end;
end;

function CtxtSwitches: Int64;
begin
  Result := ProcStatusInt('voluntary_ctxt_switches:') +
    ProcStatusInt('nonvoluntary_ctxt_switches:');
end;

function ThreadCount: Int64;
begin
  Result := ProcStatusInt('Threads:');
end;

function RssBytes: Int64;
begin
  Result := ProcStatusInt('VmRSS:') * 1024;
end;

{ ── 环境参数 ── }

function EnvInt(const AName: string; ADefault: Int64): Int64;
var
  S: string;
  V: Int64;
  I: Integer;
  Ok: Boolean;
begin
  S := GetEnvironmentVariable(AName);
  if Trim(S) = '' then
  begin
    Result := ADefault;
    Exit;
  end;
  V := 0;
  Ok := True;
  for I := 1 to Length(S) do
    if S[I] in ['0'..'9'] then
      V := V * 10 + (Ord(S[I]) - Ord('0'))
    else
      Ok := False;
  if Ok then
    Result := V
  else
    Result := ADefault;
end;

{ ── 统计工具（近邻秩百分位；与 bench-check 判读口径一致：判 median） ── }

procedure SortI64(var A: array of Int64);
var
  I, J: Integer;
  T: Int64;
begin
  for I := 1 to High(A) do
  begin
    T := A[I];
    J := I - 1;
    while (J >= 0) and (A[J] > T) do
    begin
      A[J + 1] := A[J];
      Dec(J);
    end;
    A[J + 1] := T;
  end;
end;

function PctSorted(const A: array of Int64; APct: Double): Int64;
var
  Idx: Integer;
begin
  if Length(A) = 0 then
  begin
    Result := -1;
    Exit;
  end;
  Idx := Trunc(APct * Length(A));
  if Idx > High(A) then
    Idx := High(A);
  Result := A[Idx];
end;

function MedianSorted(const A: array of Int64): Int64;
begin
  Result := PctSorted(A, 0.50);
end;

function MeanOf(const A: array of Int64): Double;
var
  I: Integer;
  S: Double;
begin
  if Length(A) = 0 then
  begin
    Result := -1;
    Exit;
  end;
  S := 0;
  for I := 0 to High(A) do
    S := S + A[I];
  Result := S / Length(A);
end;

{ ── BENCHSTAT 行（与 benchmarks/bench_stats.inc DumpBenchStats 同形；
    场景标量走 samples=1 全字段同值；分布走 median/p95/p99/mean） ── }

procedure EmitBenchStat(const AName: string; AMedian, AP95, AP99, AMean: Double;
  ASamples, AIters: Int64);
begin
  Write('BENCHSTAT ', AName,
    ' median_us=', AMedian:0:3,
    ' p95_us=', AP95:0:3,
    ' p99_us=', AP99:0:3,
    ' mean_us=', AMean:0:3,
    ' samples=', ASamples,
    ' iters=', AIters);
  WriteLn;
end;

procedure EmitScalar(const AName: string; AValue: Double);
begin
  EmitBenchStat(AName, AValue, AValue, AValue, AValue, 1, 1);
end;

procedure EmitDist(const AName: string; const A: array of Int64);
begin
  if Length(A) = 0 then
  begin
    { 空样本只可能来自配置为 0 步/0 请求；给超大门值避免假绿。 }
    EmitBenchStat(AName, 1.0e9, 1.0e9, 1.0e9, 1.0e9, 0, 0);
    Exit;
  end;
  EmitBenchStat(AName, MedianSorted(A) / 1000.0, PctSorted(A, 0.95) / 1000.0,
    PctSorted(A, 0.99) / 1000.0, MeanOf(A) / 1000.0, Length(A), 1);
end;

{ ── 流控制器：bench 主线程 Emit/Finish，turn worker 侧 NextDelta 阻塞取 ── }

type
  PDeltaItem = ^TDeltaItem;
  TDeltaItem = record
    Text: string;
    Last: Boolean;
  end;

  TStreamCtl = class
  public
    Key: string;
    Ch: IChannel;
    Dropped: Int64;
    constructor Create(const AKey: string);
    { 放行一个 text delta；满道背压 30s 后记 Dropped（死消费者不挂死基准）。 }
    procedure Emit(const AText: string);
    procedure Finish;
    procedure Cancel;
  end;

constructor TStreamCtl.Create(const AKey: string);
begin
  inherited Create;
  Key := AKey;
  Ch := Channel(4096);
  Dropped := 0;
end;

procedure TStreamCtl.Emit(const AText: string);
var
  It: PDeltaItem;
begin
  New(It);
  It^.Text := AText;
  It^.Last := False;
  if Ch.SendTimeout(It, 30000000000) <> csrOk then
  begin
    Inc(Dropped);
    Dispose(It);
  end;
end;

procedure TStreamCtl.Finish;
var
  It: PDeltaItem;
begin
  New(It);
  It^.Text := '';
  It^.Last := True;
  if Ch.SendTimeout(It, 30000000000) <> csrOk then
  begin
    Inc(Dropped);
    Dispose(It);
  end;
end;

procedure TStreamCtl.Cancel;
begin
  Ch.Close;
end;

{ ── ILLMCompletion：流式 pull 面（真 pull 形：worker 挂在读上，与真适配器同形） ── }

type
  TGatedCompletion = class(TInterfacedObject, ILLMCompletion)
  private
    FCtl: TStreamCtl;
    FDone: Boolean;
  public
    constructor Create(ACtl: TStreamCtl);
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
  end;

constructor TGatedCompletion.Create(ACtl: TStreamCtl);
begin
  inherited Create;
  FCtl := ACtl;
  FDone := False;
end;

function TGatedCompletion.NextDelta(out Delta: TStreamDelta): Boolean;
var
  It: Pointer;
  D: PDeltaItem;
begin
  Delta := EmptyStreamDelta;
  Result := False;
  if FDone then
    Exit;
  if (FCtl = nil) or (not FCtl.Ch.Recv(It)) then
  begin
    { 无控流（无键调用）或已取消/关闭：立即终态，不占 worker。 }
    if EnvInt('BENCH_TRACE', 0) > 0 then
      WriteLn(ErrOutput, 'TRACE nextdelta-empty t=', NowMonoNs);
    FDone := True;
    Exit;
  end;
  if EnvInt('BENCH_TRACE', 0) > 0 then
    WriteLn(ErrOutput, 'TRACE nextdelta t=', NowMonoNs, ' last=',
      PDeltaItem(It)^.Last);
  D := PDeltaItem(It);
  try
    if D^.Last then
    begin
      Delta.Kind := sdkMessageEnd;
      Delta.FinishReason := frStop;
      Delta.HasUsage := True;
      Delta.Usage.InputTokens := 1;
      Delta.Usage.OutputTokens := 1;
      Delta.Usage.TotalTokens := 2;
      Delta.Done := True;
      FDone := True;
      Result := True;
      Exit;
    end;
    Delta.Kind := sdkTextDelta;
    Delta.Text := D^.Text;
    Result := True;
  finally
    Dispose(D);
  end;
end;

procedure TGatedCompletion.Cancel;
begin
  FDone := True;
  if FCtl <> nil then
    FCtl.Ch.Close;
end;

{ ── TLLMProvider：两参面（daemon 兜底名 'fake' 注入）；'#bk:<key>#' 路由 ── }

type
  TGatedProvider = class(TInterfacedObject, TLLMProvider)
  public
    procedure SetAPIKey(const Key: string);
    function APIKey: string;
    procedure SetKeyEnvName(const AName: string);
    function RefreshAPIKey: Boolean;
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

const
  kMaxConns = 32;
  kMaxSteps = 512;
  kCtrlIdBase = 10000;
  kCtrlIdPerConn = 100;
  kTurnP3IdBase = 3000;
  kTurnP4IdBase = 4000;
  kNextIdBase = 20000;
  kFloodIdBase = 21000;
  kSessIdBase = 1000;
  kSubIdBase = 2000;
  kMaxWireId = 24000;

var
  GCtls: array[0..kMaxConns - 1] of TStreamCtl;

function FindCtl(const AKey: string): TStreamCtl;
var
  I: Integer;
begin
  Result := nil;
  if AKey = '' then
    Exit;
  for I := 0 to kMaxConns - 1 do
    if (GCtls[I] <> nil) and (GCtls[I].Key = AKey) then
    begin
      Result := GCtls[I];
      Exit;
    end;
end;

procedure TGatedProvider.SetAPIKey(const Key: string);
begin
end;

function TGatedProvider.APIKey: string;
begin
  Result := '';
end;

procedure TGatedProvider.SetKeyEnvName(const AName: string);
begin
end;

function TGatedProvider.RefreshAPIKey: Boolean;
begin
  Result := False;
end;

procedure TGatedProvider.SetBaseURL(const URL: string);
begin
end;

function TGatedProvider.ChatCompletion(const Messages: array of TMessage;
  const Tools: array of TToolSpec): ILLMCompletion;
var
  S, Key: string;
  I, J, P1, P2: Integer;
begin
  S := '';
  for I := 0 to High(Messages) do
    for J := 0 to High(Messages[I].Parts) do
      S := S + Messages[I].Parts[J].Text;
  Key := '';
  P1 := Pos('#bk:', S);
  if P1 > 0 then
  begin
    P2 := Pos('#', Copy(S, P1 + 4, MaxInt));
    if P2 > 0 then
      Key := Copy(S, P1 + 4, P2 - 1);
  end;
  Result := TGatedCompletion.Create(FindCtl(Key));
  if EnvInt('BENCH_DEBUG', 0) > 0 then
    WriteLn('DEBUG provider key=[', Key, '] ctl=',
      FindCtl(Key) <> nil);
end;

function TGatedProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
end;

{ ── 每连接读线程：收帧打时戳、按 token 记可见、按 id 记回包 ── }

type
  TConnState = record
    C: TClient;
    VisNs: array[0..kMaxSteps - 1] of Int64; { token '#V<c>_<k>#' 首见时刻 }
    Frames: Int64;
    ActivityFrames: Int64;
  end;

var
  GConns: array[0..kMaxConns - 1] of TConnState;
  GEmitNs: array[0..kMaxConns - 1, 0..kMaxSteps - 1] of Int64;
  GSendNs: array[0..kMaxWireId] of Int64;
  GReplyNs: array[0..kMaxWireId] of Int64;
  GReplyOk: array[0..kMaxWireId] of Boolean;
  GStop: Boolean;

function ExtractReplyId(const F: string): Integer;
var
  P, J, V: Integer;
begin
  Result := -1;
  P := Pos('"id":', F);
  if P = 0 then
    Exit;
  J := P + 5;
  if (J <= Length(F)) and (F[J] = ' ') then
    Inc(J);
  if (J > Length(F)) or not (F[J] in ['0'..'9']) then
    Exit; { string id / 无 id（推送帧）不收 }
  V := 0;
  while (J <= Length(F)) and (F[J] in ['0'..'9']) do
  begin
    V := V * 10 + (Ord(F[J]) - Ord('0'));
    Inc(J);
  end;
  Result := V;
end;

procedure NoteTokens(AIdx: Integer; const F: string; ATs: Int64);
var
  Pat, Rest: string;
  P, Q, K: Integer;
begin
  Pat := '#V' + IntToStr(AIdx) + '_';
  Rest := F;
  P := Pos(Pat, Rest);
  if EnvInt('BENCH_DEBUG', 0) > 0 then
    WriteLn('DEBUG token c=', AIdx, ' pat=[', Pat, '] pos=', P);
  while P > 0 do
  begin
    Rest := Copy(Rest, P + Length(Pat), MaxInt);
    Q := Pos('#', Rest);
    if Q = 0 then
      Break;
    K := StrToIntDef(Copy(Rest, 1, Q - 1), -1);
    if (K >= 0) and (K < kMaxSteps) and (GConns[AIdx].VisNs[K] = 0) then
    begin
      if EnvInt('BENCH_DEBUG', 0) > 0 then
        WriteLn('DEBUG token c=', AIdx, ' k=', K, ' recorded');
      if EnvInt('BENCH_TRACE', 0) > 0 then
        WriteLn(ErrOutput, 'TRACE token c=', AIdx, ' k=', K, ' t=', ATs);
      GConns[AIdx].VisNs[K] := ATs;
    end;
    Rest := Copy(Rest, Q + 1, MaxInt);
    P := Pos(Pat, Rest);
  end;
end;

procedure ReaderProc(AData: Pointer);
var
  Idx: Integer;
  RC: TClient;
  F: string;
  Ts: Int64;
  Id: Integer;
begin
  Idx := PInteger(AData)^;
  Dispose(PInteger(AData));
  RC := GConns[Idx].C;
  while not GStop do
  begin
    F := ClientRecv(RC);
    if F = '' then
    begin
      if EnvInt('BENCH_TRACE', 0) > 0 then
        WriteLn(ErrOutput, 'TRACE reader-eof c=', Idx, ' t=', NowMonoNs);
      Break;
    end;
    Ts := NowMonoNs;
    if EnvInt('BENCH_DEBUG', 0) > 0 then
      WriteLn('DEBUG frame c=', Idx, ' ', Copy(F, 1, 240));
    Inc(GConns[Idx].Frames);
    if Pos('"code888/activity"', F) > 0 then
      Inc(GConns[Idx].ActivityFrames);
    NoteTokens(Idx, F, Ts);
    Id := ExtractReplyId(F);
    if (Id >= 0) and (Id <= kMaxWireId) and (GReplyNs[Id] = 0) then
    begin
      GReplyNs[Id] := Ts;
      GReplyOk[Id] := Pos('"result"', F) > 0;
    end;
  end;
end;

{ ── 线程体检（/proc/self/task：comm + wchan；定位 writer/turn 卡点） ── }

type
  TDirentRec = record
    d_ino: QWord;
    d_off: Int64;
    d_reclen: Word;
    d_type: Byte;
    d_name: array[0..255] of Char;
  end;
  PDirentRec = ^TDirentRec;

function opendir(const AName: PChar): Pointer; cdecl; external 'c' name 'opendir';
function readdir(ADir: Pointer): PDirentRec; cdecl; external 'c' name 'readdir';
function closedir(ADir: Pointer): Integer; cdecl; external 'c' name 'closedir';

procedure DumpThreads(const ATag: string);
var
  D: Pointer;
  E: PDirentRec;
  Tid: string;
  I: Integer;
  Line, Wchan: string;
begin
  if EnvInt('BENCH_TRACE', 0) = 0 then
    Exit;
  Line := 'THREADS ' + ATag + ' n=' + IntToStr(ThreadCount) + ':';
  D := opendir('/proc/self/task');
  if D = nil then
    Exit;
  try
    E := readdir(D);
    while E <> nil do
    begin
      Tid := '';
      I := 0;
      while (I < 32) and (E^.d_name[I] <> #0) do
      begin
        Tid := Tid + E^.d_name[I];
        Inc(I);
      end;
      if (Tid <> '') and (Tid <> '.') and (Tid <> '..') then
        try
          Wchan := Trim(ReadFileText('/proc/self/task/' + Tid + '/wchan'));
          if Wchan = '' then
            Wchan := '?';
          Line := Line + ' [' + Tid + ':' +
            Trim(ReadFileText('/proc/self/task/' + Tid + '/comm')) + '@' +
            Wchan + ']';
        except
        end;
      E := readdir(D);
    end;
  finally
    closedir(D);
  end;
  WriteLn(ErrOutput, Line);
end;

{ ── 等待工具 ── }

function WaitReply(AId: Int64; ATimeoutMs: Int64): Boolean;
var
  Deadline: Int64;
begin
  Deadline := NowMonoNs + ATimeoutMs * 1000000;
  while GReplyNs[AId] = 0 do
  begin
    if NowMonoNs > Deadline then
    begin
      Result := False;
      Exit;
    end;
    TSleep.ForDuration(TDuration.FromMilliseconds(1));
  end;
  Result := True;
end;

function WaitSeen(AIdx, AK: Integer; ATimeoutMs: Int64): Boolean;
var
  Deadline: Int64;
begin
  { 直读全局数组元素：const 标量形参是调用期快照（x86_64 寄存器传值），
    轮询形参永远看不到读线程的更新——首跑 0/6 假红即此。 }
  Deadline := NowMonoNs + ATimeoutMs * 1000000;
  while GConns[AIdx].VisNs[AK] = 0 do
  begin
    if NowMonoNs > Deadline then
    begin
      Result := False;
      Exit;
    end;
    TSleep.ForDuration(TDuration.FromMilliseconds(1));
  end;
  Result := True;
end;

{ ── 单 roster 场景 ── }

procedure RunRoster(AN: Integer);
var
  Home: string;
  L: ITcpListener;
  Cfg: PAcceptCfg;
  AcceptPool, ReaderPool: IThreadPool;
  Prov: TLLMProvider;
  I, J, K, Id, Miss, Delivered, Emitted: Integer;
  CtrlN, StepsN, DeltasN: Integer;
  PI: PInteger;
  Mem0, Mem1: TMemoryStats;
  MemOk: Boolean;
  CPU0, CPU1, WallS: Double;
  Ctx0, Ctx1, Thr1, Rss1: Int64;
  T0, T1: Int64;
  CtrlLat, VisLat, NextLat, FloodLat: array of Int64;
  D0, D1: TConnDelivery;
  PeakQueued, Queued: Int64;
  Shut: TClient;
  Retained: Int64;
  Cur, PrevRetained, FrameSum, Frame0: Int64;
  ConvA, ConvR: Boolean;
  LLimits: TSchedLimits;
begin
  GStop := False;
  CtrlN := EnvInt('BENCH_CTRL_N', 10);
  StepsN := EnvInt('BENCH_STREAM_STEPS', 24);
  DeltasN := EnvInt('BENCH_DELTAS', 100000);
  if StepsN > kMaxSteps then
    StepsN := kMaxSteps;
  { 出站容量注入：验证「控制响应不被文本洪流饿死」必须能真打满队列，
    默认 256 容量在合批后打不满（负控无差异实测）。>0 时按注入值装配，
    口径写进 ENV 行；0=生产默认。 }
  if EnvInt('BENCH_OUT_CAP', 0) > 0 then
    SetConnMaxOutCap(Integer(EnvInt('BENCH_OUT_CAP', 0)));
  { turn 池下限=连接数：否则 32 档只有 8 个 turn 能跑，其余连接在等待窗
    空耗（量到的是准入排队，不是连接面预算）。bench_turn 同做法。 }
  SetConnMaxTurnWorkers(AN);
  { 调度门同抬：D37 默认全局 16 运行，32 档另 16 条 turn 永远排不上，
    P3 量到的是准入排队。SetLimits 是显式测试/运维覆盖点
    （sched.pas 注记），档末恢复冻结默认。 }
  LLimits := DefaultSchedLimits;
  LLimits.GlobalMaxRunning := AN;
  LLimits.TurnCaps.MaxRunning := AN;
  SharedSchedGate.SetLimits(LLimits);
  Home := '/tmp/code888-bench-actconn-' + IntToStr(GetTickCount64);
  GHome := Home;
  for I := 0 to kMaxConns - 1 do
    GCtls[I] := nil;
  for I := 0 to AN - 1 do
    GCtls[I] := TStreamCtl.Create(IntToStr(I));
  Prov := TGatedProvider.Create;
  RegisterProvider('fake', Prov);
  FillChar(GSendNs, SizeOf(GSendNs), 0);
  FillChar(GReplyNs, SizeOf(GReplyNs), 0);
  FillChar(GReplyOk, SizeOf(GReplyOk), 0);
  FillChar(GEmitNs, SizeOf(GEmitNs), 0);
  for I := 0 to kMaxConns - 1 do
  begin
    FillChar(GConns[I].VisNs, SizeOf(GConns[I].VisNs), 0);
    GConns[I].Frames := 0;
    GConns[I].ActivityFrames := 0;
  end;

  L := TcpListen('127.0.0.1', 0);
  New(Cfg);
  Cfg^.Listener := L;
  Cfg^.Home := Home;
  AcceptPool := CreateThreadPool(1);
  AcceptPool.SubmitDirect(Cfg, @ServeAcceptTask);
  TSleep.ForDuration(TDuration.FromMilliseconds(300));

  { 连接 + 读线程（P1 前启动：idle 口径含 readers 阻塞读；线程数注明 +N） }
  for I := 0 to AN - 1 do
    PoolClientOpen(GConns[I].C, L);
  ReaderPool := CreateThreadPool(AN);
  for I := 0 to AN - 1 do
  begin
    New(PI);
    PI^ := I;
    ReaderPool.SubmitDirect(PI, @ReaderProc);
  end;

  { 建会话 + 订阅 activity/stream（ack 后才启用推送——MC3-4 语义，此处顺带钉住） }
  for I := 0 to AN - 1 do
  begin
    SendAsync(GConns[I].C, '{"jsonrpc":"2.0","id":' + IntToStr(kSessIdBase + I) +
      ',"method":"code888/session/create","params":{"id":"ac' + IntToStr(I) +
      '","root":"/tmp"}}');
    SendAsync(GConns[I].C, '{"jsonrpc":"2.0","id":' + IntToStr(kSubIdBase + I) +
      ',"method":"' + kActivityStreamMethod + '","params":{"sessionId":"ac' +
      IntToStr(I) + '","cursor":0,"max":256}}');
  end;
  for I := 0 to AN - 1 do
  begin
    if not WaitReply(kSessIdBase + I, 5000) then
      WriteLn('WARN: session/create reply timeout conn=', I);
    if not WaitReply(kSubIdBase + I, 5000) then
      WriteLn('WARN: activity/stream ack timeout conn=', I);
  end;

  MemOk := TryEnableGlobalMemoryTracking;
  Mem0 := GetGlobalMemoryStats;

  WriteLn;
  WriteLn('════════ MC3 连接面 N=', AN, ' ════════');
  WriteLn('ENV idle_ms=', EnvInt('BENCH_IDLE_MS', 1500),
    ' stream_steps=', StepsN,
    ' ctrl_per_conn=', CtrlN,
    ' p4_deltas=', DeltasN,
    ' turn_workers=', AN,
    ' out_cap=', EnvInt('BENCH_OUT_CAP', 0),
    ' memtrack=', MemOk);

  { ── P1 idle：无 turn、无控制；CPU/ctxt/线程/RSS ── }
  T0 := NowMonoNs;
  CPU0 := ProcessCpuMs;
  Ctx0 := CtxtSwitches;
  TSleep.ForDuration(TDuration.FromMilliseconds(EnvInt('BENCH_IDLE_MS', 1500)));
  T1 := NowMonoNs;
  CPU1 := ProcessCpuMs;
  Ctx1 := CtxtSwitches;
  Thr1 := ThreadCount;
  Rss1 := RssBytes;
  WallS := (T1 - T0) / 1000000000.0;
  if WallS <= 0 then
    WallS := 1;
  WriteLn('  idle: cpu_us_per_s=', (CPU1 - CPU0) * 1000 / WallS:0:2,
    ' ctxt_per_s=', (Ctx1 - Ctx0) / WallS:0:2,
    ' threads=', Thr1, ' (含 bench readers=', AN, ')',
    ' rss=', Rss1, 'B');
  EmitScalar('activity.conn.N' + IntToStr(AN) + '.idle.cpu-us-per-s',
    (CPU1 - CPU0) * 1000 / WallS);
  EmitScalar('activity.conn.N' + IntToStr(AN) + '.idle.ctxt-per-s',
    (Ctx1 - Ctx0) / WallS);

  { ── P2 控制往返：每连接 CtrlN 个 state/get 并发飞行 ── }
  DumpThreads('p2-before');
  D0 := ConnDeliveryStats;
  for I := 0 to AN - 1 do
    for J := 0 to CtrlN - 1 do
    begin
      Id := kCtrlIdBase + I * kCtrlIdPerConn + J;
      GSendNs[Id] := NowMonoNs;
      SendAsync(GConns[I].C, '{"jsonrpc":"2.0","id":' + IntToStr(Id) +
        ',"method":"code888/state/get","params":{"sessionId":"ac' +
        IntToStr(I) + '"}}');
    end;
  SetLength(CtrlLat, AN * CtrlN);
  K := 0;
  Miss := 0;
  for I := 0 to AN - 1 do
    for J := 0 to CtrlN - 1 do
    begin
      Id := kCtrlIdBase + I * kCtrlIdPerConn + J;
      if WaitReply(Id, 5000) then
      begin
        CtrlLat[K] := GReplyNs[Id] - GSendNs[Id];
        Inc(K);
      end
      else
      begin
        { 未在窗口内回包 = 延迟 ≥ 窗口：按窗口值入样，绝不丢样本（丢样本
          会让门假绿——-1 会被判成远低于阈值）。 }
        CtrlLat[K] := 5000 * 1000000;
        Inc(K);
        Inc(Miss);
      end;
    end;
  SetLength(CtrlLat, K);
  SortI64(CtrlLat);
  D1 := ConnDeliveryStats;
  if EnvInt('BENCH_TRACE', 0) > 0 then
    WriteLn(ErrOutput, 'TRACE p2-end enq=' +
      IntToStr(D1.EnqueuedBytes - D0.EnqueuedBytes) + ' flush=' +
      IntToStr(D1.FlushedBytes - D0.FlushedBytes) + ' plost=' +
      IntToStr(D1.PumpLostBytes - D0.PumpLostBytes));
  DumpThreads('p2-after');
  WriteLn('  ctrl: samples=', K, ' miss=', Miss,
    ' p50_us=', MedianSorted(CtrlLat) / 1000.0:0:2,
    ' p95_us=', PctSorted(CtrlLat, 0.95) / 1000.0:0:2,
    ' max_us=', PctSorted(CtrlLat, 1.0) / 1000.0:0:2);
  EmitDist('activity.conn.N' + IntToStr(AN) + '.ctrl.p95-us', CtrlLat);

  { ── P3 增量可见延迟：逐步（N 同时）放行 delta，等全部客户端见到 ── }
  for I := 0 to AN - 1 do
    SendAsync(GConns[I].C, '{"jsonrpc":"2.0","id":' + IntToStr(kTurnP3IdBase + I) +
      ',"method":"code888/turn/run","params":{"sessionId":"ac' + IntToStr(I) +
      '","text":"go #bk:' + IntToStr(I) + '#"}}');
  SetLength(VisLat, AN * StepsN);
  K := 0;
  Miss := 0;
  PeakQueued := 0;
  D0 := ConnDeliveryStats;
  for J := 0 to StepsN - 1 do
  begin
    DumpThreads('p3-step' + IntToStr(J) + '-before');
    for I := 0 to AN - 1 do
    begin
      GEmitNs[I][J] := NowMonoNs;
      GCtls[I].Emit('#V' + IntToStr(I) + '_' + IntToStr(J) + '#');
    end;
    DumpThreads('p3-step' + IntToStr(J) + '-after');
    if EnvInt('BENCH_TRACE', 0) > 0 then
    begin
      D1 := ConnDeliveryStats;
      WriteLn(ErrOutput, 'TRACE step j=', J, ' after-emit enq=' +
        IntToStr(D1.EnqueuedBytes - D0.EnqueuedBytes) + ' flush=' +
        IntToStr(D1.FlushedBytes - D0.FlushedBytes) + ' plost=' +
        IntToStr(D1.PumpLostBytes - D0.PumpLostBytes) + ' thr=' +
        IntToStr(ThreadCount) + ' t=', NowMonoNs);
    end;
    for I := 0 to AN - 1 do
      if WaitSeen(I, J, EnvInt('BENCH_WAIT_MS', 5000)) then
      begin
        VisLat[K] := GConns[I].VisNs[J] - GEmitNs[I][J];
        if EnvInt('BENCH_TRACE', 0) > 0 then
          WriteLn(ErrOutput, 'TRACE step j=', J, ' c=', I, ' hit t=',
            NowMonoNs);
        Inc(K);
      end
      else
      begin
        if EnvInt('BENCH_TRACE', 0) > 0 then
          WriteLn(ErrOutput, 'TRACE step j=', J, ' c=', I, ' MISS t=',
            NowMonoNs);
        { 同上：不可见按等待窗下界入样。 }
        VisLat[K] := EnvInt('BENCH_WAIT_MS', 5000) * 1000000;
        Inc(K);
        Inc(Miss);
      end;
    D1 := ConnDeliveryStats;
    Queued := (D1.EnqueuedBytes - D1.FlushedBytes) -
      (D0.EnqueuedBytes - D0.FlushedBytes);
    if Queued > PeakQueued then
      PeakQueued := Queued;
  end;
  SetLength(VisLat, K);
  SortI64(VisLat);
  D1 := ConnDeliveryStats;
  if EnvInt('BENCH_TRACE', 0) > 0 then
    WriteLn(ErrOutput, 'TRACE p3-end enq=' +
      IntToStr(D1.EnqueuedBytes - D0.EnqueuedBytes) + ' flush=' +
      IntToStr(D1.FlushedBytes - D0.FlushedBytes) + ' plost=' +
      IntToStr(D1.PumpLostBytes - D0.PumpLostBytes) + ' t=',
      NowMonoNs);
  for I := 0 to AN - 1 do
    GCtls[I].Finish;
  for I := 0 to AN - 1 do
    if not WaitReply(kTurnP3IdBase + I, 30000) then
      WriteLn('WARN: P3 turn reply timeout conn=', I);
  WriteLn('  stream: samples=', K, ' miss=', Miss,
    ' p50_us=', MedianSorted(VisLat) / 1000.0:0:2,
    ' p95_us=', PctSorted(VisLat, 0.95) / 1000.0:0:2,
    ' queue_peak=', PeakQueued, 'B',
    ' slow_drop=', ConnDeliveryStats.SlowDropBytes - D0.SlowDropBytes,
    ' drop_closed=', ConnDeliveryStats.DropClosed - D0.DropClosed);
  EmitDist('activity.conn.N' + IntToStr(AN) + '.stream.p95-us', VisLat);
  EmitScalar('activity.conn.N' + IntToStr(AN) + '.queue.peak-bytes',
    PeakQueued);

  { ── P4 DeltasN delta 保留堆 + 下一稠密帧 ── }
  FrameSum := 0;
  for I := 0 to AN - 1 do
    Inc(FrameSum, GConns[I].ActivityFrames);   { P4 前基线 }
  Frame0 := FrameSum;
  D0 := ConnDeliveryStats;
  for I := 0 to AN - 1 do
    SendAsync(GConns[I].C, '{"jsonrpc":"2.0","id":' + IntToStr(kTurnP4IdBase + I) +
      ',"method":"code888/turn/run","params":{"sessionId":"ac' + IntToStr(I) +
      '","text":"long #bk:' + IntToStr(I) + '#"}}');
  Emitted := 0;
  { 洪流中段插控制探针：此时 turn 仍在消费积压 delta、出站仍在刷文本帧，
    state/get 走 reply 保留槽——量「控制响应不被文本洪流饿死」。 }
  for K := 0 to DeltasN - 1 do
  begin
    for I := 0 to AN - 1 do
    begin
      GCtls[I].Emit('d');
      Inc(Emitted);
    end;
    if K = DeltasN div 2 then
    begin
      for I := 0 to AN - 1 do
      begin
        Id := kFloodIdBase + I;
        GSendNs[Id] := NowMonoNs;
        SendAsync(GConns[I].C, '{"jsonrpc":"2.0","id":' + IntToStr(Id) +
          ',"method":"code888/state/get","params":{"sessionId":"ac' +
          IntToStr(I) + '"}}');
      end;
    end;
  end;
  SetLength(FloodLat, AN);
  K := 0;
  for I := 0 to AN - 1 do
  begin
    Id := kFloodIdBase + I;
    if WaitReply(Id, 60000) then
      FloodLat[K] := GReplyNs[Id] - GSendNs[Id]
    else
      FloodLat[K] := 60000 * 1000000;
    Inc(K);
  end;
  SetLength(FloodLat, K);
  SortI64(FloodLat);
  for I := 0 to AN - 1 do
    GCtls[I].Finish;
  Delivered := 0;
  for I := 0 to AN - 1 do
    if WaitReply(kTurnP4IdBase + I, 300000) then
      Inc(Delivered);
  { 保留堆口径：回复入队 ≠ turn 内存已释放（TDeltaAccum 在回复之后才归零），
    先等回落再取样——否则量到的是收尾竞态（N=1 曾读到 11MB 假保留）。 }
  PrevRetained := -1;
  for K := 0 to 39 do
  begin
    TSleep.ForDuration(TDuration.FromMilliseconds(50));
    Cur := GetGlobalMemoryStats.CurrentBytes;
    if (PrevRetained >= 0) and (Abs(Cur - PrevRetained) < 65536) then
      Break;
    PrevRetained := Cur;
  end;
  Mem1 := GetGlobalMemoryStats;
  Rss1 := RssBytes;
  Retained := Mem1.CurrentBytes - Mem0.CurrentBytes;
  { 下一稠密帧：state/get 仍被接受（延迟 + 存活） }
  for I := 0 to AN - 1 do
  begin
    Id := kNextIdBase + I;
    GSendNs[Id] := NowMonoNs;
    SendAsync(GConns[I].C, '{"jsonrpc":"2.0","id":' + IntToStr(Id) +
      ',"method":"code888/state/get","params":{"sessionId":"ac' +
      IntToStr(I) + '"}}');
  end;
  SetLength(NextLat, AN);
  K := 0;
  for I := 0 to AN - 1 do
  begin
    Id := kNextIdBase + I;
    if WaitReply(Id, 30000) then
      NextLat[K] := GReplyNs[Id] - GSendNs[Id]
    else
      NextLat[K] := 30000 * 1000000;   { 同上：不可达按窗口下界 }
    Inc(K);
  end;
  SetLength(NextLat, K);
  SortI64(NextLat);
  D1 := ConnDeliveryStats;
  FrameSum := 0;
  for I := 0 to AN - 1 do
    Inc(FrameSum, GConns[I].ActivityFrames);
  Dec(FrameSum, Frame0);
  WriteLn('  p4: emitted=', Emitted,
    ' act_frames=', FrameSum, ' events=', Emitted,
    ' dropped=', GCtls[0].Dropped + GCtls[AN - 1].Dropped,
    ' turns_done=', Delivered, '/', AN,
    ' retained=', Retained, 'B',
    ' rss=', Rss1, 'B',
    ' next_alive=', K, '/', AN,
    ' next_p95_us=', PctSorted(NextLat, 0.95) / 1000.0:0:2,
    ' slow_drop=', D1.SlowDropBytes - D0.SlowDropBytes, 'B',
    ' drop_closed=', D1.DropClosed - D0.DropClosed);
  WriteLn('  ctrl-under-flood: n=', Length(FloodLat),
    ' p50_us=', MedianSorted(FloodLat) / 1000.0:0:2,
    ' p95_us=', PctSorted(FloodLat, 0.95) / 1000.0:0:2,
    ' max_us=', PctSorted(FloodLat, 1.0) / 1000.0:0:2);
  EmitDist('activity.conn.N' + IntToStr(AN) + '.ctrl-flood.p95-us', FloodLat);
  EmitScalar('activity.conn.N' + IntToStr(AN) + '.heap.retained-bytes',
    Retained);
  EmitDist('activity.conn.N' + IntToStr(AN) + '.next.p95-us', NextLat);

  { ── 收尾：关连接（读线程随 EOF 退）→ shutdown → 有界收池 ── }
  GStop := True;
  for I := 0 to AN - 1 do
    if GConns[I].C.Conn <> nil then
      ClientClose(GConns[I].C);
  TSleep.ForDuration(TDuration.FromMilliseconds(400));
  PoolClientOpen(Shut, L);
  ClientSend(Shut,
    '{"jsonrpc":"2.0","id":99,"method":"code888/control/shutdown"}');
  ClientClose(Shut);
  ConvA := AcceptPool.WaitAllTimeout(20000000000);
  ConvR := ReaderPool.WaitAllTimeout(5000000000);
  PoolReleaseBounded(AcceptPool, ConvA);
  PoolReleaseBounded(ReaderPool, ConvR);
  SharedSchedGate.SetLimits(DefaultSchedLimits);
  for I := 0 to kMaxConns - 1 do
    GCtls[I] := nil;
end;

var
  Rosters: string;
  P, Q, N, I, V: Integer;
  RosterList: array of Integer;
begin
  Rosters := GetEnvironmentVariable('BENCH_ROSTERS');
  if Trim(Rosters) = '' then
    Rosters := '1,2,8,32';
  SetLength(RosterList, kMaxConns);
  N := 0;
  P := 1;
  while P <= Length(Rosters) do
  begin
    Q := P;
    while (Q <= Length(Rosters)) and (Rosters[Q] <> ',') do
      Inc(Q);
    V := StrToIntDef(Trim(Copy(Rosters, P, Q - P)), 0);
    if (V > 0) and (V <= kMaxConns) and (N < kMaxConns) then
    begin
      RosterList[N] := V;
      Inc(N);
    end;
    P := Q + 1;
  end;
  WriteLn('MC3 连接面预算基准（校准期原始数据；门限冻结走 bench-check CAL 流程）');
  for I := 0 to N - 1 do
    RunRoster(RosterList[I]);
  WriteLn('done.');
end.
