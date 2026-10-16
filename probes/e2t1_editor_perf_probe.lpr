program e2t1_editor_perf_probe;

{ E-EDITOR2 E2-T1 性能证据探针（CONTRACT §E1.7「性能」条）

  判据原文：
    ① 打开 10k 行文件首屏 ≤ 16ms（首屏只画视口行 + 前沿外走行级）；
    ② 保存不阻塞帧（原子写在窄口内一次完成，泵不等待）。

  测法（真装配链，非纯函数替代）：
    Enter（文件窗）→ 会话出 efFileOpen → TuiAppLoop.EffectToPort → 窄口读
    → TuiSession.EditorOpen（verdict→归一→行切分→语言判→建面）
    → TuiSession.Render 全帧（编辑面在场；首屏只画视口行）。
  窄口用 TFakeRuntimePort（tests/tui/tuitest.fakeport.pas，内存实现，无磁盘 IO）：
  判据只计 TUI 侧工作量，磁盘时延不在本条。故另起 ③ 段补真盘口径：
  `TRuntimeBridge.FileSave`（src/code888.tui.runtimeport.pas:1963-1981）体 =
  Exists/Stat 取权限 + StringToBytes + WriteAtomic，③ 用同形调用真落盘，量出
  「窄口内原子写」在 TUI 线程上的真实开销（③a 纯落盘 / ③b 与会话保存生命周期
  合成的每帧阻塞量 / ③c 同路径写 tmpfs 的对照，用来把我们的代码开销与文件系统
  速度分开）。效应分派是同步的（src/code888.tui.loop.pas:1031-1033
  ApplyEvent → EffectToPort），故这段写在 TUI 线程上发生——③b 即为该帧的
  真实延迟量。

  计时单源：nextpas.core.time.base 的 TInstant/TDuration（µs 分辨率）。
  bench_tui 的 GetTickCount64 是 ms 量化，对 16ms 预算不够分辨，故不复用。

  口径：预热 4 轮吸收冷缓存 → 取样 20 轮；报 min/p50/max。
  断言：冷开（首轮，用户首体验）+ p50 ≤ 16000µs；max ≤ 32000µs（2× 调度
  噪声容差，超预算即报警）。任一断言红 → Halt(1)。

  证据自证面：打印行数/字节数/升级面是否建成（caps 满足才算走到真路径）
  + 前沿推进（泵真跑）。 }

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
  tuitest.fakeport;

const
  kBudgetUs = 16000;   { §E1.7 帧预算 16ms }
  kOutlierUs = 32000;  { 离群容差 2×，仅报警不判红 }
  kWarmups = 4;
  kRounds = 20;
  kLines = 10000;      { 判据**逻辑行数** = highlight caps 行帽上界 }
  kWidth = 200;
  kHeight = 60;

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

{ 10k 行 Pascal 源（5 行一组；≈238KB < 512KiB 字节帽，逻辑行数 = 行帽上界）。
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
  LSrc: string;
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
  LSaveUs, LFrameUs, LTickUs: TSampleArray;
  LDiskUs, LSaveFullUs, LShmUs: TSampleArray;
  T0, T1, T2: TInstant;
  LColdUs: Int64;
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

    { ── ② 保存：脏 → efFileSave → 窄口原子写 → 回灌 → 帧 ── }
    WriteLn;
    WriteLn('=== ② 保存侧（脏→SaveBegin→窄口写→SaveFinished→帧） ===');
    for Round := 0 to kWarmups + kRounds - 1 do
    begin
      Sess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);  { 置脏，不计时 }
      E.Kind := efFileSave;
      E.Payload := '';
      T0 := TInstant.Now;
      Lp.FireEffectForTest(E);
      T1 := TInstant.Now;
      Sess.Render(LB);
      T2 := TInstant.Now;
      if Round >= kWarmups then
      begin
        AppendSample(LSaveUs, T1.DurationSince(T0).AsMicroseconds);
        AppendSample(LFrameUs, T2.DurationSince(T1).AsMicroseconds);
      end;
    end;
    Check(Sess.EditorDirtyKind = 0, '保存后回到 fdsClean');
    Check(System.Length(Fake.FileSaveCalls) = kWarmups + kRounds,
      '窄口写次数 = 轮数（一次原子写/保存）');
    Stats('② 保存 effect（TUI 侧全量）', LSaveUs);
    Stats('② 保存后帧', LFrameUs);

    { ── ③ 真盘保存（窄口内落盘的真实开销；口径同 TRuntimeBridge.FileSave
      runtimeport.pas:1963-1981：StringToBytes + WriteAtomic + 权限保留） ── }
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
      Stats('③a 纯落盘（StringToBytes+WriteAtomic，243KB）', LDiskUs);

      { ③b 合成：会话保存生命周期 + 真盘 = 真窄口路径在 TUI 线程上的每帧阻塞量 }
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
      Check(Sess.EditorDirtyKind = 0, '③b 保存后回到 fdsClean');
      Stats('③b 保存合成（生命周期 + 真盘写，TUI 线程）', LSaveFullUs);

      { ③c 同一代码路径写 tmpfs（/dev/shm）：把「我们的代码开销」与「文件系统
        速度」分开——③b 与 ③c 的差值即 fs 时延，不属 TUI 侧工作量。 }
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

      WriteLn('  note: ③a/③b 目标 = $TMPDIR 下临时目录（本机 ', LSaveDir,
        '）；该值随目标盘变化，非 TUI 侧工作量');
      DeleteFile(LSavePath);
      if not DeleteFile(LSaveDir) then
        WriteLn('  note: 临时目录（空壳）留存（core.fs 无 rmdir）：', LSaveDir);
    end;

    { ── ② 泵节拍（保存不阻塞帧：泵照常推进且不等保存） ── }
    WriteLn;
    WriteLn('=== ② 泵节拍 OnTick（前沿推进 + 不等待） ===');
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
    Stats('② 泵节拍 OnTick', LTickUs);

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
