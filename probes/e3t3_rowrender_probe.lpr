program e3t3_rowrender_probe;

{ E-EDITOR3 T3/T4 热路径证据探针（本文件由 E3-T3 新建；T4 复用其夹具/口径）。

  判据（Plan X5 §4；相对基线 = W0 同机本探针 --measure 现测落盘值）：
    ① 稳态（无内容变化）每帧堆分配 == 0（或 ≤ 常量小界且不随行数/行长增长）
    ② 编辑页整帧 p50 ≤ 基线 ×0.6 且 max ≤16ms（244KB / 963KB 两档，7 轮）
    ③ 行缓存稳态命中率 ≥90%（W2 服务落地后；计数器断言）；打字 1 键只失效
       光标源行——miss 数 ≤ 该行在当帧 wrap 列宽下的视觉段数（wrap 关恒 1）
    ④ 迁移前/后同夹具帧 cell 网格逐字节相等（--grid-expect <hex>）
    泵：10k 行冷开总墙钟 min ≤ 基线 ×0.8（≥5 轮；min 抗共享宿主负载噪声，
    p50 仍报告）+ 单 tick p99 ≤16ms

  用法：
    build/bin/e3t3_rowrender_probe \
      --fixture build/fixtures/e3-10k-244k.txt \
      --fixture2 build/fixtures/e3-963k.txt \
      --rounds 7 --pump-rounds 5 \
      [--measure] [--grid-expect HEX] \
      [--frame-baseline-us N] [--frame-baseline-us2 N] [--pump-baseline-us N]

  --measure：只报告，不断言相对判据（W0 基线取证用）；结构自检（打开成功/行数/
  升级面/网格可算）仍断言。相对判据参数缺省时同样只报告。

  测法（真装配链，非纯函数替代）：窄口注入夹具文本 → efFileOpen 分派 →
  TuiSession.Render 全帧（编辑页在右栏 Side 在场）；泵由 TPerfLoop.FireTick
  逐拍推进（OnTick 真路），直到 EditorHighlightActive 落。

  计时单源 = nextpas.core.time.base TInstant（µs，非 ms 量化）。
  内存判据 = nextpas.core.bench.memtrack 全局 hook；计时腿在 hook 安装前完成
  （hook 有 10-20× 失真），分配腿单独一段。

  证据：stdout 由调用方 tee 到 build/logs/e3t3-rowrender.log（build/ gitignored）。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.time.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.event,
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.bench.memtrack,
  code888.version,
  code888.tui.port,
  code888.tui.app,
  code888.tui.theme,
  code888.tui.session,
  code888.tui.loop,
  code888.tui.editor.filestate,
  tuitest.fakeport;

const
  kBudgetUs = 16000;        { 帧预算 16ms（判据上界） }
  kPumpTickLimit = 200000;  { 泵排空拍界（防挂死） }
  kAllocFrames = 20;        { 分配腿取样帧数 }

type
  TSampleArray = array of Int64;

  { 只开 OnTick / HandleEvent 可见性（与 test_editor、e2t1 探针同形，不重实现分派） }
  TPerfLoop = class(TuiAppLoop)
  public
    procedure FireEvent(const Ev: TEvent);
    procedure FireTick;
  end;

var
  GFails: Integer = 0;
  GMeasureOnly: Boolean = False;
  GFixture, GFixture2, GGridExpect: string;
  GRounds, GPumpRounds, GWidth, GHeight: Integer;
  GFrameBaselineUs, GFrameBaselineUs2, GPumpBaselineUs: Int64;
  GSess: TuiSession;
  GLoop: TPerfLoop;
  GFake: TFakeRuntimePort;
  GBuf: TBuffer;

procedure TPerfLoop.FireEvent(const Ev: TEvent);
begin
  inherited HandleEvent(Ev);
end;

procedure TPerfLoop.FireTick;
begin
  inherited OnTick;
end;

function IToS(AValue: Int64): string;
begin
  System.Str(AValue, Result);
end;

{ µs → "1.234ms" }
function Ms(AUs: Int64): string;
var
  LFrac: string;
begin
  LFrac := IToS(AUs mod 1000);
  while System.Length(LFrac) < 3 do
    LFrac := '0' + LFrac;
  Result := IToS(AUs div 1000) + '.' + LFrac + 'ms';
end;

procedure Check(ACond: Boolean; const AName: string);
begin
  if ACond then
    WriteLn('  ok: ', AName)
  else
  begin
    Inc(GFails);
    WriteLn('FAIL: ', AName);
  end;
end;

function BoolStr(AValue: Boolean): string;
begin
  if AValue then
    Result := 'yes'
  else
    Result := 'no';
end;

procedure AppendSample(var A: TSampleArray; AValue: Int64);
var
  L: Integer;
begin
  L := System.Length(A);
  System.SetLength(A, L + 1);
  A[L] := AValue;
end;

procedure SortAsc(var A: TSampleArray);
var
  I, J: Integer;
  LKey: Int64;
begin
  for I := 1 to System.Length(A) - 1 do
  begin
    LKey := A[I];
    J := I - 1;
    while (J >= 0) and (A[J] > LKey) do
    begin
      A[J + 1] := A[J];
      Dec(J);
    end;
    A[J + 1] := LKey;
  end;
end;

{ 排序后取上界序号（n=7 的 p50 = 第 4 小，保守） }
function AtPct(const A: TSampleArray; APercent: Integer): Int64;
var
  LIdx: Integer;
begin
  if System.Length(A) = 0 then
    Exit(0);
  LIdx := (System.Length(A) * APercent) div 100;
  if LIdx > System.Length(A) - 1 then
    LIdx := System.Length(A) - 1;
  Result := A[LIdx];
end;

{ 样本报告：返回 p50 / max（已排序数组的调用方保证） }
procedure ReportStats(const AName: string; var A: TSampleArray;
  out AP50, AMax: Int64);
begin
  AP50 := 0;
  AMax := 0;
  if System.Length(A) = 0 then
  begin
    WriteLn(AName, ': (无样本)');
    Exit;
  end;
  SortAsc(A);
  AP50 := AtPct(A, 50);
  AMax := A[System.Length(A) - 1];
  WriteLn(AName, ': min=', Ms(A[0]), ' p50=', Ms(AP50), ' p99=',
    Ms(AtPct(A, 99)), ' max=', Ms(AMax), ' (n=',
    IToS(System.Length(A)), ')');
end;

{ FNV-1a 64 over TCell 原始 40 字节：迁移前后同夹具/同视口必须逐字节相等。
  只依赖 packed 布局（cell 单元已以 SizeOf 守卫钉住），不依赖字段语义。 }
function HashGrid(ABuf: TBuffer): QWord;
var
  X, Y, K: Integer;
  P: PCell;
  PB: PByte;
  H: QWord;
begin
  H := QWord(14695981039346656037);
  for Y := 0 to Integer(ABuf.Height) - 1 do
    for X := 0 to Integer(ABuf.Width) - 1 do
    begin
      P := ABuf.CellAt(X, Y);
      if P = nil then
        Continue;
      PB := PByte(P);
      for K := 0 to SizeOf(TCell) - 1 do
      begin
        H := H xor QWord(PB[K]);
        H := H * QWord(1099511628211);
      end;
    end;
  Result := H;
end;

function GridHex: string;
begin
  Result := HexStr(HashGrid(GBuf), 16);
end;

function CloseEditor: Boolean;
var
  I: Integer;
begin
  { 脏面需要「第一按 armed → 第二按关」两拍（干净面单按即关，见 TEditorFile.KeyOp）；
    这里按到关为止（有界 4 拍），避免脏面把后续档位卡死在「上一编辑面无法关闭」。 }
  for I := 1 to 4 do
  begin
    if not GSess.EditorActive then
      Break;
    GLoop.FireEvent(KeyCodeEvent(kcEsc, []));
  end;
  Result := not GSess.EditorActive;
end;

{ 夹具注入 → efFileOpen 真分派 → 面在场。返回打开是否成功。 }
function OpenFixture(const APath: string): Boolean;
var
  LText: string;
  Efx: TTuiEffect;
begin
  Result := False;
  if not TryReadFileText(APath, LText) then
  begin
    WriteLn('FATAL: 夹具不可读: ', APath);
    Exit;
  end;
  if GSess.EditorActive then
    if not CloseEditor then
    begin
      WriteLn('FATAL: 上一编辑面无法关闭');
      Exit;
    end;
  GFake.FakeReadText := LText;
  GFake.FakeReadStatus := tfrOk;
  GFake.FakeReadHasNul := False;
  GFake.FakeReadValidUtf8 := True;
  GFake.FakeReadNote := '';
  Efx := Default(TTuiEffect);
  Efx.Kind := efFileOpen;
  Efx.Payload := './fixture.pas';
  if not GLoop.FireEffectForTest(Efx) then
  begin
    WriteLn('FATAL: efFileOpen 分派失败');
    Exit;
  end;
  Result := GSess.EditorActive;
end;

{ 泵排空：逐拍 FireTick 直到 EditorHighlightActive 落；出总墙钟、
  单拍 max、单拍 p99。超拍界返回 False（防挂死）。 }
function DrainPump(out AWallUs, AMaxUs, AP99Us: Int64): Boolean;
var
  Samples: TSampleArray;
  I: Integer;
  T0, T1: TInstant;
  LUs: Int64;
begin
  Samples := nil;
  AWallUs := 0;
  AMaxUs := 0;
  AP99Us := 0;
  T0 := TInstant.Now;
  for I := 0 to kPumpTickLimit - 1 do
  begin
    if not GSess.EditorHighlightActive then
    begin
      T1 := TInstant.Now;
      AWallUs := T1.DurationSince(T0).AsMicroseconds;
      if System.Length(Samples) > 0 then
      begin
        SortAsc(Samples);
        AMaxUs := Samples[System.Length(Samples) - 1];
        AP99Us := AtPct(Samples, 99);
      end;
      Exit(True);
    end;
    T1 := TInstant.Now;
    GLoop.FireTick;
    LUs := TInstant.Now.DurationSince(T1).AsMicroseconds;
    AppendSample(Samples, LUs);
  end;
  T1 := TInstant.Now;
  AWallUs := T1.DurationSince(T0).AsMicroseconds;
  Result := False;
end;

{ ── 腿 1：稳态整帧（无内容变化，行缓存应全命中） ── }
function MeasureSteady(const ALabel: string; ABaselineUs: Int64): Boolean;
var
  Samples: TSampleArray;
  I: Integer;
  T0, T1: TInstant;
  LP50, LMax: Int64;
begin
  Samples := nil;
  for I := 1 to 3 do
    GSess.Render(GBuf);
  for I := 1 to GRounds do
  begin
    T0 := TInstant.Now;
    GSess.Render(GBuf);
    T1 := TInstant.Now;
    AppendSample(Samples, T1.DurationSince(T0).AsMicroseconds);
  end;
  ReportStats('② ' + ALabel + ' 稳态整帧', Samples, LP50, LMax);
  if ABaselineUs > 0 then
  begin
    Check(LP50 <= (ABaselineUs * 6) div 10,
      ALabel + ' 整帧 p50 ≤ 基线×0.6');
    Check(LMax <= kBudgetUs, ALabel + ' 整帧 max ≤16ms');
  end;
  Result := True;
end;

{ ── 腿 5：行缓存命中率（判据③：稳态 ≥90%，打字 1 键 1 行 miss） ── }
function MeasureRowCache(const ALabel: string): Boolean;
const
  kSteadyFrames = 5;
  kKeys = 5;
var
  I, LH, LM, LH0, LM0, LH1, LM1: Int64;
  LSteadyHits, LSteadyMiss, LKeyMiss, LKeyMax, LKeyHits, LMaxSegs: Integer;
  Fx: array of TTuiEffect;
begin
  Result := False;
  { 打字腿从 caret 0 起只在首行插入（无换行），故「1 键」应失效的视觉行数 =
    首行在当前 wrap 列宽下的段数（wrap 关恒 1）。判据按源行语义：键改一行，
    该行的每条视觉段各 miss 一次；wrap 开时不再机械要求 ≤1。 }
  LMaxSegs := 1;
  if GSess.EditorFile.WrapOn then
  begin
    LMaxSegs := GSess.EditorFile.SegCountOf(0, GSess.EditorFile.WrapCols);
    if LMaxSegs < 1 then
      LMaxSegs := 1;
  end;
  { 稳态：连续帧无内容变化 → 行缓存应全命中（泵已排空）。 }
  GSess.Render(GBuf);
  GSess.EditorRowStats(LH0, LM0);
  for I := 1 to kSteadyFrames do
    GSess.Render(GBuf);
  GSess.EditorRowStats(LH1, LM1);
  LSteadyHits := Integer(LH1 - LH0);
  LSteadyMiss := Integer(LM1 - LM0);
  { 打字：每键改 1 行 → 只允许该行 miss（光标行内容/光标位同键变化）。 }
  LKeyMax := 0;
  LKeyHits := 0;
  for I := 1 to kKeys do
  begin
    GSess.EditorRowStats(LH0, LM0);
    Fx := nil;
    GSess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);
    GSess.Render(GBuf);
    GSess.EditorRowStats(LH1, LM1);
    LKeyMiss := Integer(LM1 - LM0);
    if LKeyMiss > LKeyMax then
      LKeyMax := LKeyMiss;
    Inc(LKeyHits, Integer(LH1 - LH0));
  end;
  WriteLn('⑤ ', ALabel, ' 行缓存: 稳态命中率=',
    (100.0 * LSteadyHits / (LSteadyHits + LSteadyMiss)):0:1, '% (',
    IToS(LSteadyHits), '/', IToS(LSteadyHits + LSteadyMiss), ') 打字每键 miss=',
    IToS(LKeyMax), ' (max, n=', IToS(kKeys), ', 段界=', IToS(LMaxSegs),
    ', hits=', IToS(LKeyHits), ')');
  if not GMeasureOnly then
  begin
    Check((LSteadyHits + LSteadyMiss) > 0, ALabel + ' 行缓存计数非空');
    Check(LSteadyHits >= ((LSteadyHits + LSteadyMiss) * 9) div 10,
      ALabel + ' 稳态行缓存命中率 ≥90%');
    Check(LKeyMax <= LMaxSegs, ALabel + ' 打字 1 键 miss ≤ 光标行视觉段数');
  end;
  Result := True;
end;

{ ── 腿 2：键→帧（打字延迟；内容每键改变 1 行） ── }
function MeasureTyping(const ALabel: string): Boolean;
var
  Samples: TSampleArray;
  Fx: array of TTuiEffect;
  I: Integer;
  T0, T1: TInstant;
  LP50, LMax: Int64;
begin
  Samples := nil;
  for I := 1 to 3 do
  begin
    Fx := nil;
    GSess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);
    GSess.Render(GBuf);
  end;
  for I := 1 to GRounds do
  begin
    T0 := TInstant.Now;
    Fx := nil;
    GSess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);
    GSess.Render(GBuf);
    T1 := TInstant.Now;
    AppendSample(Samples, T1.DurationSince(T0).AsMicroseconds);
  end;
  ReportStats('③ ' + ALabel + ' 键→帧', Samples, LP50, LMax);
  Result := True;
end;

{ ── 腿 3：稳态每帧堆分配（memtrack 全局 hook） ── }
function MeasureAlloc(const ALabel: string): Boolean;
var
  I: Integer;
  Stats0, Stats1: TMemoryStats;
  LAllocs, LBytes: Int64;
begin
  Result := False;
  if not IsGlobalMemoryTrackingEnabled then
    if not TryEnableGlobalMemoryTracking then
    begin
      WriteLn('warn: global memtrack 不可用（heaptrc/安装失败），分配腿未做');
      Exit;
    end;
  { 预热：让复用池按稳态规模长足，再清零取样。基准值必须在 Reset **之后**取
    （清零后计数从零起，先前取会混入清零前存量 → 负值假象，2026-10-19 实测）。 }
  for I := 1 to 5 do
    GSess.Render(GBuf);
  ResetGlobalMemoryTracker;
  Stats0 := GetGlobalMemoryStats;
  for I := 1 to kAllocFrames do
    GSess.Render(GBuf);
  Stats1 := GetGlobalMemoryStats;
  LAllocs := Stats1.AllocCount - Stats0.AllocCount;
  LBytes := Int64(Stats1.AllocBytes - Stats0.AllocBytes) -
    Int64(Stats1.FreeBytes - Stats0.FreeBytes);
  WriteLn('① ', ALabel, ' 稳态每帧堆分配: allocs/frame=',
    (LAllocs / kAllocFrames):0:2, ' net_bytes/frame=',
    (LBytes / kAllocFrames):0:1, ' (n=', IToS(kAllocFrames), ')');
  if not GMeasureOnly then
    Check(LAllocs = 0, ALabel + ' 稳态每帧堆分配 == 0');
  Result := True;
end;

{ ── 腿 4：泵冷开（关闭→开面→首帧→排空；总墙钟 + tick p99） ── }
function MeasurePump(const APath, ALabel: string): Boolean;
var
  Totals, P99s, OpenS, RenderS, DrainS: TSampleArray;
  Round, I: Integer;
  T0, T1, T2, T3: TInstant;
  LWall, LMaxUs, LP99Us: Int64;
  LText: string;
  Efx: TTuiEffect;
  LTotalP50, LTotalMax, LTickP99, LP50a, LP50b, LP50c, LMaxDummy: Int64;
begin
  Totals := nil;
  P99s := nil;
  OpenS := nil;
  RenderS := nil;
  DrainS := nil;
  Result := True;
  for Round := 0 to GPumpRounds - 1 do
  begin
    if not CloseEditor then
    begin
      WriteLn('FATAL: 泵冷开轮无法关面');
      Exit(False);
    end;
    if not TryReadFileText(APath, LText) then
      Exit(False);
    GFake.FakeReadText := LText;
    GBuf.ClearRect(TRect.Make(0, 0, GWidth, GHeight));
    Efx := Default(TTuiEffect);
    Efx.Kind := efFileOpen;
    Efx.Payload := './fixture.pas';
    T0 := TInstant.Now;
    if not GLoop.FireEffectForTest(Efx) then
      Exit(False);
    T1 := TInstant.Now;
    GSess.Render(GBuf);
    T2 := TInstant.Now;
    if not DrainPump(LWall, LMaxUs, LP99Us) then
    begin
      WriteLn('FAIL: 泵在 ', IToS(kPumpTickLimit), ' 拍内未排空');
      Inc(GFails);
      Exit(False);
    end;
    T3 := TInstant.Now;
    AppendSample(OpenS, T1.DurationSince(T0).AsMicroseconds);
    AppendSample(RenderS, T2.DurationSince(T1).AsMicroseconds);
    AppendSample(DrainS, T3.DurationSince(T2).AsMicroseconds);
    AppendSample(Totals, T3.DurationSince(T0).AsMicroseconds);
    AppendSample(P99s, LP99Us);
    if Round = 0 then
      WriteLn('  冷开首轮: 行数=', IToS(GSess.EditorFile.LineCount),
        ' 升级面=', BoolStr(GSess.EditorFile.HasUpgrade),
        ' 排空墙钟=', Ms(LWall), ' tick_max=', Ms(LMaxUs),
        ' tick_p99=', Ms(LP99Us));
  end;
  ReportStats('④ ' + ALabel + ' 冷开总墙钟', Totals, LTotalP50, LTotalMax);
  ReportStats('④ ' + ALabel + ' 冷开分解·开面', OpenS, LP50a, LMaxDummy);
  ReportStats('④ ' + ALabel + ' 冷开分解·首帧', RenderS, LP50b, LMaxDummy);
  ReportStats('④ ' + ALabel + ' 冷开分解·排空', DrainS, LP50c, LMaxDummy);
  SortAsc(P99s);
  LTickP99 := AtPct(P99s, 99);
  WriteLn('④ ', ALabel, ' 冷开单 tick p99 = ', Ms(LTickP99),
    ' (rounds=', IToS(GPumpRounds), ')');
  Check(LTickP99 <= kBudgetUs, ALabel + ' 冷开单 tick p99 ≤16ms');
  if (GPumpBaselineUs > 0) and (System.Length(Totals) > 0) then
  begin
    { 相对基线用 min（Totals 已升序）：共享宿主负载可在同一二进制上把 p50
      抬高 ~25%（实测 5.10–6.41ms，load 10–23/44 核），绝对阈值 5.748ms 落在
      噪声带内；min 估内在成本的口径与 `check_idle_cpu.py`（min-of-rounds）
      一致。p50 仍照常报告，供偏离复核。 }
    Check(Totals[0] * 10 <= GPumpBaselineUs * 8,
      ALabel + ' 冷开总墙钟 min ≤ 基线×0.8');
    WriteLn('④ ', ALabel, ' 冷开总墙钟 min=', Ms(Totals[0]), '（门 ≤',
      Ms((GPumpBaselineUs * 8) div 10), '，p50 仅报告）');
  end;
  Result := True;
end;

function ParseIntDef(const AText: string; ADefault: Integer): Integer;
var
  LCode: Integer;
begin
  Val(AText, Result, LCode);
  if LCode <> 0 then
    Result := ADefault;
end;

procedure PrintUsage;
begin
  WriteLn('usage: e3t3_rowrender_probe [--fixture PATH] [--fixture2 PATH]');
  WriteLn('  [--rounds N] [--pump-rounds N] [--measure] [--grid-expect HEX]');
  WriteLn('  [--frame-baseline-us N] [--frame-baseline-us2 N] [--pump-baseline-us N]');
  WriteLn('  [--viewport WxH]');
end;

var
  I: Integer;
  LArg, LVal, LGrid: string;
  LVp: Integer;
  LDirs: TSessionCompleteDirArray;
  LRunIf: IRunPort;
  LSnapIf: ISnapshotPort;
  LFoldIf: IFoldPort;
  LWorkIf: IWorkspacePort;
  LTreeIf: ITreeFoldPort;
  LTh: TTuiTheme;
  LP50, LMax, LTotalP50, LTotalMax: Int64;
  LUs, LMaxUs, LP99Us: Int64;
  LEfx: array of TTuiEffect;

begin
  GFixture := 'build/fixtures/e3-10k-244k.txt';
  GFixture2 := 'build/fixtures/e3-963k.txt';
  GGridExpect := '';
  GMeasureOnly := False;
  GRounds := 7;
  GPumpRounds := 5;
  GWidth := 200;
  GHeight := 60;
  GFrameBaselineUs := 0;
  GFrameBaselineUs2 := 0;
  GPumpBaselineUs := 0;

  I := 1;
  while I <= ParamCount do
  begin
    LArg := ParamStr(I);
    if LArg = '--measure' then
      GMeasureOnly := True
    else if LArg = '--help' then
    begin
      PrintUsage;
      Halt(0);
    end
    else if (LArg = '--fixture') or (LArg = '--fixture2') or
      (LArg = '--grid-expect') or (LArg = '--rounds') or
      (LArg = '--pump-rounds') or (LArg = '--frame-baseline-us') or
      (LArg = '--frame-baseline-us2') or
      (LArg = '--pump-baseline-us') or (LArg = '--viewport') then
    begin
      Inc(I);
      if I > ParamCount then
      begin
        WriteLn('FATAL: ', LArg, ' 缺参数值');
        Halt(2);
      end;
      LVal := ParamStr(I);
      if LArg = '--fixture' then
        GFixture := LVal
      else if LArg = '--fixture2' then
        GFixture2 := LVal
      else if LArg = '--grid-expect' then
        GGridExpect := LVal
      else if LArg = '--rounds' then
        GRounds := ParseIntDef(LVal, GRounds)
      else if LArg = '--pump-rounds' then
        GPumpRounds := ParseIntDef(LVal, GPumpRounds)
      else if LArg = '--frame-baseline-us' then
        GFrameBaselineUs := ParseIntDef(LVal, 0)
      else if LArg = '--frame-baseline-us2' then
        GFrameBaselineUs2 := ParseIntDef(LVal, 0)
      else if LArg = '--pump-baseline-us' then
        GPumpBaselineUs := ParseIntDef(LVal, 0)
      else if LArg = '--viewport' then
      begin
        LVp := Pos('x', LVal);
        if LVp > 0 then
        begin
          GWidth := ParseIntDef(System.Copy(LVal, 1, LVp - 1), GWidth);
          GHeight := ParseIntDef(System.Copy(LVal, LVp + 1,
            System.Length(LVal) - LVp), GHeight);
        end;
      end;
    end
    else
    begin
      WriteLn('FATAL: 未知参数 ', LArg);
      PrintUsage;
      Halt(2);
    end;
    Inc(I);
  end;
  if GRounds < 1 then
    GRounds := 1;
  if GPumpRounds < 1 then
    GPumpRounds := 1;

  WriteLn('=== E3-T3 行渲染热路径探针 ===');
  WriteLn('fixture=', GFixture, ' fixture2=', GFixture2, ' viewport=',
    IToS(GWidth), 'x', IToS(GHeight), ' rounds=', IToS(GRounds),
    ' pump_rounds=', IToS(GPumpRounds), ' mode=',
    BoolStr(GMeasureOnly));

  GSess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  LTh := TuiThemeBuild(ttGrokNight);
  GFake := TFakeRuntimePort.Create;
  GFake.FakeReadStatus := tfrOk;
  if not GFake.GetInterface(IRunPort, LRunIf) then
    Halt(2);
  if not GFake.GetInterface(ISnapshotPort, LSnapIf) then
    Halt(2);
  if not GFake.GetInterface(IFoldPort, LFoldIf) then
    Halt(2);
  if not GFake.GetInterface(IWorkspacePort, LWorkIf) then
    Halt(2);
  if not GFake.GetInterface(ITreeFoldPort, LTreeIf) then
    Halt(2);
  GLoop := TPerfLoop.CreateWithPorts(GSess, LRunIf, LSnapIf, LFoldIf, LWorkIf,
    LTreeIf, LTh);
  LRunIf := nil;
  LSnapIf := nil;
  LFoldIf := nil;
  LWorkIf := nil;
  LTreeIf := nil;
  try
    GBuf := TBuffer.CreateFilled(TRect.Make(0, 0, GWidth, GHeight),
      TCell(CELL_EMPTY));
    System.SetLength(LDirs, 1);
    LDirs[0].Name := 'fixture.pas';
    LDirs[0].IsDir := False;
    GSess.SetCompletionDirs('./', LDirs);
    GSess.Render(GBuf);
    LEfx := nil;
    GSess.ApplyMouseEffect(mkDown, mbLeft, GSess.FilePaneSideRect.X + 1,
      GSess.FilePaneSideRect.Y + 1, 0, LEfx);
    Check(GSess.FilePaneFocused, '文件窗已聚焦（装配前置）');

    { ── 档 1：244KB ── }
    WriteLn;
    WriteLn('--- 档 1 (244KB) ---');
    Check(OpenFixture(GFixture), '档 1 打开成功');
    if not GSess.EditorActive then
      Halt(2);
    WriteLn('行数=', IToS(GSess.EditorFile.LineCount), ' 升级面=',
      BoolStr(GSess.EditorFile.HasUpgrade), ' 前沿=',
      IToS(GSess.EditorFile.Frontier));
    Check(GSess.EditorFile.HasUpgrade, '档 1 升级面建成（真升级路径）');
    Check(DrainPump(LUs, LMaxUs, LP99Us), '档 1 泵排空');
    MeasureSteady('档 1', GFrameBaselineUs);
    LGrid := GridHex;
    MeasureRowCache('档 1');
    WriteLn('GRID:', LGrid);
    MeasureAlloc('档 1');
    MeasureTyping('档 1');

    { ── 档 2：963KB（若与档 1 同路径或缺失则跳过） ── }
    if (GFixture2 <> '') and (GFixture2 <> GFixture) then
    begin
      WriteLn;
      WriteLn('--- 档 2 (963KB) ---');
      if OpenFixture(GFixture2) then
      begin
        WriteLn('行数=', IToS(GSess.EditorFile.LineCount), ' 升级面=',
          BoolStr(GSess.EditorFile.HasUpgrade), ' 前沿=',
          IToS(GSess.EditorFile.Frontier));
        Check(GSess.EditorFile.HasUpgrade, '档 2 升级面建成');
        Check(DrainPump(LUs, LMaxUs, LP99Us), '档 2 泵排空');
        MeasureSteady('档 2', GFrameBaselineUs2);
        MeasureRowCache('档 2');
        MeasureAlloc('档 2');
        MeasureTyping('档 2');
      end
      else
      begin
        WriteLn('warn: 档 2 夹具不可用（', GFixture2, '），跳过');
      end;
    end;

    { ── 泵冷开（档 1，≥5 轮） ── }
    WriteLn;
    WriteLn('--- 泵冷开 10k 行（档 1） ---');
    MeasurePump(GFixture, '档 1');

    { ── ④ 网格逐字节相等 ── }
    WriteLn;
    if GGridExpect <> '' then
      Check(LGrid = GGridExpect, '④ 迁移前后 cell 网格逐字节相等 (expect=' +
        GGridExpect + ' got=' + LGrid + ')')
    else
      WriteLn('④ 网格哈希: ', LGrid, '（--grid-expect 未给：仅取证）');

    WriteLn;
    WriteLn('SUMMARY: fails=', IToS(GFails), ' grid=', LGrid);
    if GFails > 0 then
      Halt(1);
  finally
    { 收尾：先把编辑面关干净（脏面两按），再按 e2t1 探针的成熟顺序拆装配
      （loop → session → 假端口置 nil）。 }
    CloseEditor;
    GBuf.Free;
    GLoop.Free;
    GSess.Free;
    GFake := nil;
  end;
end.
