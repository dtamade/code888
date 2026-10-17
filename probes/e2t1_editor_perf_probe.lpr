program e2t1_editor_perf_probe;

{ E-EDITOR2 E2-T1 性能证据探针（CONTRACT §E1.7「性能」条）

  判据原文：
    ① 打开 10k 行文件首屏 ≤ 16ms（首屏只画视口行 + 前沿外走行级）；
    ② 保存不阻塞帧（R25：原子写移出 TUI 线程——本帧只入队，泵每拍非阻塞
       交付；若写盘回到 TUI 线程，② 入队样本 ≥ 写面时延即红）。

  测法（真装配链，非纯函数替代）：
    Enter（文件窗）→ 会话出 efFileOpen → TuiAppLoop.EffectToPort → 窄口读
    → TuiSession.EditorOpen（verdict→归一→行切分→语言判→建面）
    → TuiSession.Render 全帧（编辑面在场；首屏只画视口行）。
  窄口用 TFakeRuntimePort（tests/tui/tuitest.fakeport.pas）：
    ②a 大面（10k 行）/ ②b 小面（16B）同量，写面注入 24ms 时延
    （= R23 基线真盘 p99 24.174ms）——入队与在飞帧仍须 ≤ 预算，交付墙钟
    须 ≥ 注入时延（等真写完）；两尺寸对照 = 保存不再付整缓冲代价。
    ③a 纯落盘（窄口内原子写同形）、③b 真盘全链（绝对路径开面 → 作业线程
    → shipped 写面单源 TuiFileSaveAtomic → 真文件 ≥243KB，回读磁盘字节 =
    保存时 buffer 文本）、③c 同路径写 tmpfs 对照，把我们的代码开销与文件
    系统速度分开。写面时延注入只影响 ②；③b 用真磁盘时延。
  效应分派是同步的（src/code888.tui.loop.pas EffectToPort），R25 起写盘在
  nextpas.core.tui.task 作业线程：② 量「入队 + 在飞帧」，写盘本身由 ③a
  （裸时延）与 ③b（真盘全链）量。

  计时单源：nextpas.core.time.base 的 TInstant/TDuration（µs 分辨率）。
  bench_tui 的 GetTickCount64 是 ms 量化，对 16ms 预算不够分辨，故不复用。

  口径：预热 4 轮吸收冷缓存 → 取样 20 轮；报 min/p50/max。
  断言：冷开（首轮，用户首体验）+ p50 ≤ 16000µs；max ≤ 32000µs（2× 调度
  噪声容差，超预算即报警）。任一断言红 → Halt(1)。

  证据自证面：打印行数/字节数/升级面是否建成（caps 满足才算走到真路径）
  + 前沿推进（泵真跑）+ 交付墙钟 ≥ 注入时延 + ③b 真盘回读字节比对。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.time.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.event,
  nextpas.core.bytes,
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.path,
  code888.version,
  code888.tui.port,
  code888.tui.app,
  code888.tui.theme,
  code888.tui.session,
  code888.tui.loop,
  code888.tui.editor.filestate,
  code888.tui.editor.doc,
  tuitest.fakeport;

const
  kBudgetUs = 16000;   { §E1.7 帧预算 16ms }
  kOutlierUs = 32000;  { 离群容差 2×，仅报警不判红 }
  kWarmups = 4;
  kRounds = 20;
  kLines = 10000;      { 判据**逻辑行数** = highlight caps 行帽上界 }
  kWidth = 200;
  kHeight = 60;
  kWriteMs = 24;       { ② 写面注入时延 = R23 基线真盘 243KB 保存 p99
                         24.174ms 取整（写盘若回到 TUI 线程必触预算红） }
  kVentTicks = 200000; { ② 交付排空拍界（超界即判红，防挂死） }

type
  TSampleArray = array of Int64;

  { 只开 OnTick 可见性（与 test_editor 装配腿同形，不重实现分派）。 }
  TPerfLoop = class(TuiAppLoop)
  public
    procedure FireEvent(const Ev: TEvent);
    procedure FireTick;
  end;

var
  Fails: Integer = 0;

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

{ 零填充三位（手搓，不用 SysUtils） }
function Pad3(AValue: Int64): string;
begin
  Result := IToS(AValue);
  while System.Length(Result) < 3 do
    Result := '0' + Result;
end;

{ µs → "1.234ms" }
function Ms(AUs: Int64): string;
begin
  Result := IToS(AUs div 1000) + '.' + Pad3(AUs mod 1000) + 'ms';
end;

{ 布尔显示（手搓，不用 SysUtils 的 BoolToStr） }
function OnOff(ACond: Boolean): string;
begin
  if ACond then
    Result := 'on'
  else
    Result := 'off';
end;

function YesNo(ACond: Boolean): string;
begin
  if ACond then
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

{ 排序后取上界序号（20 样本 p50 = 第 11 小，保守） }
function AtPct(const A: TSampleArray; APercent: Integer): Int64;
var
  LIdx: Integer;
begin
  LIdx := (System.Length(A) * APercent) div 100;
  if LIdx > System.Length(A) - 1 then
    LIdx := System.Length(A) - 1;
  Result := A[LIdx];
end;

procedure Check(ACond: Boolean; const AName: string);
begin
  if not ACond then
  begin
    Inc(Fails);
    WriteLn('FAIL: ', AName);
  end
  else
    WriteLn('  ok: ', AName);
end;

{ 取样报告 + 判据断言（p50 硬判；max 超 2× 容差即红） }
procedure Stats(const AName: string; var A: TSampleArray);
var
  LMin, LP50, LMax: Int64;
begin
  SortAsc(A);
  LMin := A[0];
  LP50 := AtPct(A, 50);
  LMax := A[System.Length(A) - 1];
  WriteLn(AName, ': min=', Ms(LMin), ' p50=', Ms(LP50), ' max=', Ms(LMax),
    ' (预算 ', IToS(kBudgetUs div 1000), 'ms, n=',
    IToS(System.Length(A)), ')');
  Check(LP50 <= kBudgetUs, AName + ' p50 ≤ 预算');
  Check(LMax <= kOutlierUs, AName + ' max ≤ 2× 容差');
end;

{ 只报告不断言（用于预期「非帧预算量级」的对照量，如交付墙钟 = 写面时延）。 }
procedure Report(const AName: string; var A: TSampleArray);
var
  LMin, LP50, LMax: Int64;
begin
  if System.Length(A) = 0 then
  begin
    WriteLn(AName, ': (无样本)');
    Exit;
  end;
  SortAsc(A);
  LMin := A[0];
  LP50 := AtPct(A, 50);
  LMax := A[System.Length(A) - 1];
  WriteLn(AName, ': min=', Ms(LMin), ' p50=', Ms(LP50), ' max=', Ms(LMax),
    ' (n=', IToS(System.Length(A)), ')');
end;

{ R25 交付排空：saving 即在飞，逐拍 FireTick（记最差拍 + 拍数），交付即停。
  出参：最差在飞拍（µs）/ 排空墙钟（µs）/ 拍数；超 kVentTicks 拍仍 saving
  → False（调用方判红，防挂死）。 }
function DrainSaveInFlight(ALp: TPerfLoop; ASess: TuiSession;
  out AWorstTickUs, AWallUs: Int64; out ATicks: Integer): Boolean;
var
  I: Integer;
  LStart, LT0, LT1: TInstant;
  LUs: Int64;
begin
  AWorstTickUs := 0;
  AWallUs := 0;
  ATicks := 0;
  LStart := TInstant.Now;
  for I := 0 to kVentTicks - 1 do
  begin
    if ASess.EditorDirtyKind <> Ord(fdsSaving) then
    begin
      LT1 := TInstant.Now;
      AWallUs := LT1.DurationSince(LStart).AsMicroseconds;
      Exit(True);
    end;
    LT0 := TInstant.Now;
    ALp.FireTick;
    LT1 := TInstant.Now;
    LUs := LT1.DurationSince(LT0).AsMicroseconds;
    if LUs > AWorstTickUs then
      AWorstTickUs := LUs;
    Inc(ATicks);
  end;
  LT1 := TInstant.Now;
  AWallUs := LT1.DurationSince(LStart).AsMicroseconds;
  Result := ASess.EditorDirtyKind <> Ord(fdsSaving);
end;

{ R25 ② 保存腿（当前面）：逐轮 脏→入队→入队后帧→在飞逐拍→交付；
  写面时延由调用方预置（AInjectionMs 仅用于「交付不早于时延」断言与输出）；
  出四组样本（入队/帧/在飞最差帧/交付全链墙钟）+ 写次数与文本字节自证。
  ②a 大面 / ②b 小面共用——两尺寸对照即「保存不再付整缓冲代价」证据。 }
procedure SaveLeg(ALp: TPerfLoop; ASess: TuiSession; AFake: TFakeRuntimePort;
  ALB: TBuffer; AInjectionMs: Integer; const ALegName: string);
var
  EnqUs, FrameUs, WorstTickUs, ChainUs: TSampleArray;
  LE: TTuiEffect;
  LFx: array of TTuiEffect;
  LFin0, LWorst, LWall: Int64;
  LTicks, Round: Integer;
  T0, T1, T2, T3: TInstant;
begin
  EnqUs := nil;
  FrameUs := nil;
  WorstTickUs := nil;
  ChainUs := nil;
  LFx := nil;
  LFin0 := AFake.FileSaveFinishes;
  for Round := 0 to kWarmups + kRounds - 1 do
  begin
    ASess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, LFx);  { 置脏，不计时 }
    LE.Kind := efFileSave;
    LE.Payload := '';
    T0 := TInstant.Now;
    ALp.FireEffectForTest(LE);                 { 本帧只入队（TUI 线程） }
    T1 := TInstant.Now;
    ASess.Render(ALB);
    T2 := TInstant.Now;
    if not DrainSaveInFlight(ALp, ASess, LWorst, LWall, LTicks) then
    begin
      Check(False, ALegName + ' 交付在 ' + IToS(kVentTicks) + ' 拍内完成');
      Break;
    end;
    T3 := TInstant.Now;
    if Round >= kWarmups then
    begin
      AppendSample(EnqUs, T1.DurationSince(T0).AsMicroseconds);
      AppendSample(FrameUs, T2.DurationSince(T1).AsMicroseconds);
      AppendSample(WorstTickUs, LWorst);
      AppendSample(ChainUs, T3.DurationSince(T0).AsMicroseconds);
    end;
  end;
  Check(ASess.EditorDirtyKind = 0, ALegName + ' 交付后回到 clean');
  Check(AFake.FileSaveFinishes = LFin0 + kWarmups + kRounds,
    ALegName + ' 窄口写次数 = 轮数（一轮一次、无丢失、无重入）');
  WriteLn(ALegName, ' 保存文本 = ', IToS(System.Length(AFake.FileSaveTexts[
    System.Length(AFake.FileSaveTexts) - 1])), ' 字节');
  Stats(ALegName + ' 入队（TUI 线程：SaveBegin+快照；写盘在作业线程）', EnqUs);
  Stats(ALegName + ' 入队后帧', FrameUs);
  Stats(ALegName + ' 在飞最差帧（逐拍泵不等待）', WorstTickUs);
  Report(ALegName + ' 交付全链墙钟（入队→交付；含注入时延）', ChainUs);
  Check(AtPct(ChainUs, 50) >= AInjectionMs * 1000 - 1000,
    ALegName + ' 交付不早于写面时延（等真写完）');
end;

{ 10k 行 Pascal 源（5 行一组；≈238KB < 1MiB 字节帽（R28 并帽），逻辑行数 = 行帽上界）。
  **caret 模型**（W2a）：行数 = 1 + #10 数 ⇒ 本夹具（每行以 #10 收尾）行表
  10001 行、逻辑行数 10000 行；caps 行帽按**逻辑行数**判（`EditorLogicalLineCount`
  去空尾行），故升级面仍在场——这正是常规「10000 行、文件尾有换行」的文件。 }
function BuildBigSource(ALines: Integer): string;
var
  I, LBlocks: Integer;
begin
  Result := '';
  LBlocks := ALines div 5;
  for I := 0 to LBlocks - 1 do
    Result := Result + 'procedure P' + IToS(I) + '(const AValue: Integer);'#10 +
      'begin'#10 +
      '  LResult := AValue + ' + IToS(I) + ' * 3;'#10 +
      '  if LResult > 100 then LResult := 100;'#10 +
      'end;'#10;
end;

var
  LSrc, LSmallText, LRealPath, LOnDisk: string;
  Sess: TuiSession;
  Th: TTuiTheme;
  Fake: TFakeRuntimePort;
  RunIf: IRunPort;
  SnapIf: ISnapshotPort;
  FoldIf: IFoldPort;
  WorkIf: IWorkspacePort;
  TreeIf: ITreeFoldPort;
  Lp: TPerfLoop;
  LB: TBuffer;
  Dirs: TSessionCompleteDirArray;
  Fx: array of TTuiEffect;
  E: TTuiEffect;
  Round: Integer;
  LOpenUs, LRenderUs, LTotalUs: TSampleArray;
  LTickUs: TSampleArray;
  LDiskUs, LShmUs, LSaveFullUs: TSampleArray;
  T0, T1, T2: TInstant;
  LColdUs, LFin0, LWorstUs, LWallUs: Int64;
  LTicksIn: Integer;
  LFrontierAtOpen, LFrontierAfterTicks: Integer;
  LSaveDir, LSavePath, LSavePathOut, LSaveText, LShmPath: string;
  LBytes: TBytes;
  LPerm: TFilePermission;

begin
  Fx := nil;
  LSrc := BuildBigSource(kLines);

  WriteLn('=== E2-T1 性能探针（CONTRACT §E1.7） ===');
  WriteLn('源: ', IToS(kLines), ' 行 / ', IToS(System.Length(LSrc)), ' 字节',
    ' / 视口 ', IToS(kWidth), 'x', IToS(kHeight));

  Sess := TuiSession.Create(TuiThemeBuild(ttGrokNight));
  Th := TuiThemeBuild(ttGrokNight);
  Fake := TFakeRuntimePort.Create;
  Fake.FakeReadText := LSrc;
  Fake.FakeReadStatus := tfrOk;
  if not Fake.GetInterface(IRunPort, RunIf) then
  begin
    WriteLn('FATAL: IRunPort QI');
    Halt(2);
  end;
  if not Fake.GetInterface(ISnapshotPort, SnapIf) then
    Halt(2);
  if not Fake.GetInterface(IFoldPort, FoldIf) then
    Halt(2);
  if not Fake.GetInterface(IWorkspacePort, WorkIf) then
    Halt(2);
  if not Fake.GetInterface(ITreeFoldPort, TreeIf) then
    Halt(2);
  Lp := TPerfLoop.CreateWithPorts(Sess, RunIf, SnapIf, FoldIf, WorkIf, TreeIf,
    Th);
  RunIf := nil;
  SnapIf := nil;
  FoldIf := nil;
  WorkIf := nil;
  TreeIf := nil;
  LB := TBuffer.CreateFilled(TRect.Make(0, 0, kWidth, kHeight),
    TCell(CELL_EMPTY));
  try
    { 挂档 + 聚焦（真路：桥 ListDir 回包同源注入，只放一个文件条目） }
    System.SetLength(Dirs, 1);
    Dirs[0].Name := 'big.pas';
    Dirs[0].IsDir := False;
    Sess.SetCompletionDirs('./', Dirs);
    Sess.Render(LB);
    Sess.ApplyMouseEffect(mkDown, mbLeft, Sess.FilePaneSideRect.X + 1,
      Sess.FilePaneSideRect.Y + 1, 0, Fx);
    Check(Sess.FilePaneFocused, '文件窗已聚焦（装配前置）');

    { ── ① 首屏：Enter → 建面 → 首帧 ── }
    WriteLn;
    WriteLn('=== ① 打开 10k 行首屏（Enter→窄口读→建面→全帧） ===');
    LColdUs := 0;
    for Round := 0 to kWarmups + kRounds - 1 do
    begin
      if Sess.EditorActive then
        Lp.FireEvent(KeyCodeEvent(kcEsc, []));
      if Sess.EditorActive then
        Lp.FireEvent(KeyCodeEvent(kcEsc, []));
      LB.ClearRect(TRect.Make(0, 0, kWidth, kHeight));
      T0 := TInstant.Now;
      Lp.FireEvent(KeyCodeEvent(kcEnter, []));
      T1 := TInstant.Now;
      Sess.Render(LB);
      T2 := TInstant.Now;
      if Round = 0 then
      begin
        LColdUs := T2.DurationSince(T0).AsMicroseconds;
        { 冷开证据面：真走到升级面（caps 满足）+ 前沿起点 }
        LFrontierAtOpen := Sess.EditorFile.Frontier;
        WriteLn('冷开: ', Ms(LColdUs), ' / 行数=',
          IToS(Sess.EditorFile.LineCount), ' / 升级面=',
          OnOff(Sess.EditorFile.HasUpgrade),
          ' / 前沿=', IToS(LFrontierAtOpen),
          ' / 泵活跃=', YesNo(Sess.EditorHighlightActive));
      end;
      if Round = kWarmups then
        WriteLn('（预热 ', IToS(kWarmups), ' 轮结束，开始取样）');
      if Round >= kWarmups then
      begin
        AppendSample(LOpenUs, T1.DurationSince(T0).AsMicroseconds);
        AppendSample(LRenderUs, T2.DurationSince(T1).AsMicroseconds);
        AppendSample(LTotalUs, T2.DurationSince(T0).AsMicroseconds);
      end;
      Check(Sess.EditorActive, 'round ' + IToS(Round) + ' 面在场');
    end;
    { 行表行数 = caret 模型（= #10 数 + 1）；caps 行帽按逻辑行数（= kLines）判 }
    Check(Sess.EditorFile.LineCount = kLines + 1,
      '行表行数 = 10001（caret 模型：每行以 LF 收尾 = 空尾行）');
    Check(Sess.EditorFile.HasUpgrade,
      '升级面建成（逻辑行数 10000 = 行帽上界，真路径）');
    Stats('① 打开（Enter→建面）', LOpenUs);
    Stats('① 首帧（全帧渲染，编辑面在场）', LRenderUs);
    Stats('① 合计（Enter→首帧）', LTotalUs);
    WriteLn('① 冷开 ', Ms(LColdUs), ' （预算 ',
      IToS(kBudgetUs div 1000), 'ms）');
    Check(LColdUs <= kBudgetUs, '① 冷开首屏 ≤ 16ms');

    { ── ② 保存：脏 → efFileSave（只入队）→ 在飞逐拍 ≤ 预算 → 交付 ──
      写面注入 kWriteMs 时延：R25 若写盘回到 TUI 线程，入队样本 ≥ 该时延
      即触发预算红。②a/②b 两尺寸对照 = 保存不再付整缓冲代价。 }
    WriteLn;
    WriteLn('=== ② 保存侧（写面注入 ', IToS(kWriteMs),
      'ms 时延；TUI 侧量入队与在飞帧） ===');
    Fake.FakeFileSaveDelayMs := kWriteMs;
    SaveLeg(Lp, Sess, Fake, LB, kWriteMs, '②a 大面（10k 行）');
    { ②b 尺寸无关：换 16B 小面同量 }
    if Sess.EditorActive then
      Lp.FireEvent(KeyCodeEvent(kcEsc, []));   { 干净面单按即关 }
    Check(not Sess.EditorActive, '②b 前置：大面已关（干净面单按即关）');
    LSmallText := 'small file'#10'end'#10;
    Fake.FakeReadText := LSmallText;
    E.Kind := efFileOpen;
    E.Payload := './small.pas';
    Check(Lp.FireEffectForTest(E), '②b 小面开面分派');
    Check(Sess.EditorActive, '②b 小面在场');
    SaveLeg(Lp, Sess, Fake, LB, kWriteMs, '②b 小面（16B）');

    { ── ③ 真盘保存：③a 纯落盘（shipped 写面单源 TuiFileSaveAtomic 同径：
      StringToBytes + WriteAtomic + 权限保留）/ ③b R25 前 TUI 线程形态对照
      基线 / ③c tmpfs 对照 / ③d 真盘全链（生产形：作业线程写 + 交付） ── }
    WriteLn;
    WriteLn('=== ③ 真盘原子写（同 runtimeport.FileSave 口径） ===');
    LSaveDir := TempDir('', 'e2t1-perf-');
    if LSaveDir = '' then
      WriteLn('  warn: TempDir 空 → ③ 未做（本条未验证）')
    else
    begin
      LSavePath := PathJoin(LSaveDir, 'save.bin');
      { ③a 纯落盘（隔离磁盘开销） }
      for Round := 0 to kWarmups + kRounds - 1 do
      begin
        T0 := TInstant.Now;
        LBytes := StringToBytes(LSrc);
        LPerm := PermDefault;
        if Exists(LSavePath) then
          LPerm := Stat(LSavePath).Permission;
        WriteAtomic(LSavePath, LBytes, LPerm);
        T1 := TInstant.Now;
        if Round >= kWarmups then
          AppendSample(LDiskUs, T1.DurationSince(T0).AsMicroseconds);
      end;
      Check(Exists(LSavePath), '③ 落盘件在场');
      { ③a 是磁盘速度参照（随盘/回写压力浮动，非 TUI 侧工作量）：只报告，
        不断言帧预算——R25 起该写在作业线程（生产形见 ③d），帧预算断言在
        ②（入队/在飞帧）与门测腿。 }
      Report('③a 纯落盘（StringToBytes+WriteAtomic，243KB）', LDiskUs);

      { ③b 对照基线（R25 前 TUI 线程形态：会话生命周期 + 真盘写同步在一帧
        内；现已非生产路径，生产形见 ③d）——此量给出「移出前」的每帧阻塞
        量，与 ② 的入队量对照；只报告不断言（其值 = fsync 级磁盘成本）。
        前置：换回大面（10k 行）——基线须与 ②/③d 同载荷口径（②b 已换
        16B 小面）。 }
      if Sess.EditorActive then
        Lp.FireEvent(KeyCodeEvent(kcEsc, []));
      Fake.FakeReadText := LSrc;
      E.Kind := efFileOpen;
      E.Payload := './big.pas';
      Check(Lp.FireEffectForTest(E), '③b 前置：大面开面分派');
      Check(Sess.EditorActive, '③b 前置：大面在场');
      for Round := 0 to kWarmups + kRounds - 1 do
      begin
        Sess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);  { 置脏，不计时 }
        T0 := TInstant.Now;
        if Sess.EditorSaveBegin(LSavePathOut, LSaveText) then
        begin
          LBytes := StringToBytes(LSaveText);
          LPerm := PermDefault;
          if Exists(LSavePath) then
            LPerm := Stat(LSavePath).Permission;
          WriteAtomic(LSavePath, LBytes, LPerm);
          Sess.EditorSaveFinished(True, '');
        end;
        T1 := TInstant.Now;
        if Round >= kWarmups then
          AppendSample(LSaveFullUs, T1.DurationSince(T0).AsMicroseconds);
      end;
      Check(Sess.EditorDirtyKind = 0, '③b 基线后回到 clean');
      Report('③b 对照基线：生命周期+真盘写在 TUI 线程（R25 前形态）',
        LSaveFullUs);

      { ③c 同一代码路径写 tmpfs（/dev/shm）：把「我们的代码开销」与「文件系统
        速度」分开——③a 与 ③c 的差值即 fs 时延，不属 TUI 侧工作量。 }
      if IsDir('/dev/shm') then
      begin
        LShmPath := PathJoin('/dev/shm', 'e2t1-perf-save.bin');
        for Round := 0 to kWarmups + kRounds - 1 do
        begin
          T0 := TInstant.Now;
          LBytes := StringToBytes(LSrc);
          LPerm := PermDefault;
          if Exists(LShmPath) then
            LPerm := Stat(LShmPath).Permission;
          WriteAtomic(LShmPath, LBytes, LPerm);
          T1 := TInstant.Now;
          if Round >= kWarmups then
            AppendSample(LShmUs, T1.DurationSince(T0).AsMicroseconds);
        end;
        Stats('③c 对照：同路径写 tmpfs(/dev/shm)', LShmUs);
        DeleteFile(LShmPath);
      end
      else
        WriteLn('  note: 无 /dev/shm → ③c 对照未做');

      { ③d 真盘全链（R25 生产形）：绝对路径开真面 → 入队（TUI 帧内）→ 作业
        线程走 shipped 写面单源 TuiFileSaveAtomic 真落盘 → 逐拍交付 → clean；
        回读磁盘字节 = 保存时 buffer 文本（≥243KB 真落盘判据）。 }
      if Sess.EditorActive then
        Lp.FireEvent(KeyCodeEvent(kcEsc, []));        { 干净面单按即关 }
      Check(not Sess.EditorActive, '③d 前置：旧面已关');
      LRealPath := PathJoin(LSaveDir, 'real-chain.pas');
      Fake.FakeFileSaveDelayMs := 0;                  { 真盘腿：不注入时延 }
      Fake.FakeFileSaveToDisk := True;                { 写面 = shipped 单源真盘 }
      Fake.FakeReadText := LSrc;
      LFin0 := Fake.FileSaveFinishes;
      E.Kind := efFileOpen;
      E.Payload := LRealPath;
      Check(Lp.FireEffectForTest(E), '③d 真盘面开面分派');
      Check(Sess.EditorActive, '③d 真盘面在场');
      Lp.FireEvent(KeyCharEvent(Ord('x'), []));       { 置脏 }
      LSaveText := Sess.EditorContentText;
      E.Kind := efFileSave;
      E.Payload := '';
      T0 := TInstant.Now;
      Lp.FireEffectForTest(E);
      T1 := TInstant.Now;
      Check(Sess.EditorDirtyKind = Ord(fdsSaving),
        '③d 入队即 saving（写盘在作业线程）');
      Check(DrainSaveInFlight(Lp, Sess, LWorstUs, LWallUs, LTicksIn),
        '③d 真盘交付在预算拍内完成');
      T2 := TInstant.Now;
      Check(Sess.EditorDirtyKind = 0, '③d 真盘保存后 clean');
      Check(Fake.FileSaveFinishes = LFin0 + 1, '③d 真写一次');
      Check(Exists(LRealPath), '③d 真盘件在场');
      LOnDisk := ReadFileText(LRealPath);
      Check(LOnDisk = LSaveText, '③d 磁盘字节 = 保存时 buffer 文本');
      Check(Fake.FileSaveCalls[System.Length(Fake.FileSaveCalls) - 1] =
        LRealPath, '③d 写路径 = 真盘面路径');
      Check(System.Length(LSaveText) >= 243000, '③d ≥243KB 真落盘');
      WriteLn('③d 真盘全链：文本 ', IToS(System.Length(LSaveText)),
        ' 字节 / 入队 ', Ms(T1.DurationSince(T0).AsMicroseconds),
        ' / 排空墙钟 ', Ms(LWallUs), ' / 在飞拍数 ', IToS(LTicksIn),
        ' / 最差在飞拍 ', Ms(LWorstUs), ' / 全链 ',
        Ms(T2.DurationSince(T0).AsMicroseconds));
      Fake.FakeFileSaveToDisk := False;
      DeleteFile(LRealPath);

      WriteLn('  note: ③a/③b/③d 目标 = $TMPDIR 下临时目录（本机 ', LSaveDir,
        '）；该值随目标盘变化，非 TUI 侧工作量');
      DeleteFile(LSavePath);
      if not DeleteFile(LSaveDir) then
        WriteLn('  note: 临时目录（空壳）留存（core.fs 无 rmdir）：', LSaveDir);
    end;

    { ── ④ 泵节拍（保存不阻塞帧：泵照常推进且不等保存；③d 面在场） ── }
    WriteLn;
    WriteLn('=== ④ 泵节拍 OnTick（前沿推进 + 不等待） ===');
    for Round := 0 to kWarmups + kRounds - 1 do
    begin
      T0 := TInstant.Now;
      Lp.FireTick;
      T1 := TInstant.Now;
      if Round >= kWarmups then
        AppendSample(LTickUs, T1.DurationSince(T0).AsMicroseconds);
    end;
    LFrontierAfterTicks := Sess.EditorFile.Frontier;
    WriteLn('前沿: 开面=', IToS(LFrontierAtOpen), ' → ',
      IToS(kWarmups + kRounds), ' 拍后=', IToS(LFrontierAfterTicks));
    Check(LFrontierAfterTicks > LFrontierAtOpen, '泵真推进前沿');
    Stats('④ 泵节拍 OnTick', LTickUs);

    WriteLn;
    if Fails > 0 then
      WriteLn('RESULT: FAIL (', IToS(Fails), ' fails)')
    else
      WriteLn('RESULT: PASS (0 fails)');
  finally
    LB.Free;
    Lp.Free;
    Sess.Free;
    Fake := nil;
  end;
  if Fails > 0 then
    Halt(1);
end.
