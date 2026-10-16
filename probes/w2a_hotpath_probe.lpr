program w2a_hotpath_probe;

{**
 * E-EDITOR2 W2a — 编辑热路径基线探针（先测量后裁决：不凭记忆/想象/猜测）。
 *
 * 问题面（读码锚，见 docs/remediation.md §E2-2 T2）：
 *   按键 → `TEditorFile.KeyOp` → `DelegateEdit`（core `HandleKey`）→ `NoteEdited`
 *   （src/code888.tui.editor.filestate.pas:465-470）置 `FLinesStale/FContentDirty`；
 *   随后 **两条路径各做一遍全文重建**：
 *     · 帧内 `EnsureLines → RebuildLines → EditorSplitLines(FEditor.Content)`
 *       （filestate.pas:474-491，全文扫描 + 每行 Copy）
 *     · tick 内 `Resync → RebuildLines（第二遍）+ Highlight.SetLines(FLines)`
 *       （filestate.pas:684-707；SetLines 见 editor.highlight.pas:230-241 =
 *        全行数组拷贝 + `FDoc.SetLineCount` + `FDoc.Invalidate(0)`）
 *   且 `Resync` 把 `FFrontier := -1`：整篇文档重新欠账，泵按
 *   `CODE888_TUI_EDIT_HIGHLIGHT_SLICE=64` 行/拍重清（loop.pas:1184-1204）。
 *   另一条帧内 O(光标位) 路径：`TEditorFile.FollowCursor` 与页头各自调
 *   `IInputEditor.CursorRow`（session.editor.pas:353），core 实现是 0→光标
 *   逐字 grapheme 行走（core input_editor.pas:468-490）——大文件末尾每帧两次。
 *
 * 本探针回答（三档夹具：2k 行 / 10k 行 / 1MiB 宽行；同一条真装配链）：
 *   ① 每键代价：apply / 帧 / 排空（tick+帧）/ 合计 —— 随规模是否放大；
 *   ② 排空拍数（欠账收敛速度）—— 现状是否与文档规模同比（应有 O(N) 病）；
 *   ③ 光标在**文档末尾**时每键 apply/帧（量 core `CursorRow` 行走的帧内代价）；
 *   ④ 分量归因：EditorSplitLines / SetLines / 分片重清 / 裸 core buffer 逐键
 *      / CursorRow 行走 / 增量失效（Invalidate(脏行)）对照 —— 用实测数选架构。
 *
 * 口径：
 *   · 真装配链：Enter（文件窗）→ efFileOpen → 窄口读 → 会话建面 → 真帧
 *     （TFakeRuntimePort 内存窄口；磁盘时延不在本条）。
 *   · 计时单源 nextpas.core.time.base 的 TInstant（µs 分辨率）。
 *   · 预热 1 轮吸收冷缓存 → 取样 6 轮；报 min/p50/max；比例 = p50(10k)/p50(2k)。
 *   · 排空口径 = 欠账（`ContentDirty ∨ 前沿未到末行`）按 16ms 快拍连续
 *     tick+帧直到无欠账（loop.pas:1222-1223 欠账即求重渲）。
 *   · 注：切到真 app 时，首拍由 core `TApp.DispatchInputStep`
 *     （app.pas:470-490）按 `IsTickDue ∨ PendingRequests>0` 决定；编辑键路只
 *     `FCache.RequestRedraw`（loop.pas:300-303）不布动画请求 ⇒ 空闲档
 *     （`CODE888_TUI_TICK_IDLE_MS=2000`）下首拍最坏等 2s。本探针显式逐拍，
 *     量的是**进入快拍档后**的收敛成本（上条单独列为待整改项）。
 *
 * 断言：
 *   · STRUCT（恒判，红即 Halt(1)）：行数、升级面在场性（按 caps 判）、泵推进。
 *   · TARGET（冻结 T2 判据：每键 ≤16ms、排空 ≤16ms 且拍数不随规模放大；
 *     现状预期红——本轮即基线证据）。加 `--report` 只报不红，便于分段测量。
 *
 * 用法：build/bin/w2a_hotpath_probe [--report]
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.time.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.event,
  nextpas.core.fs,
  code888.version,
  code888.tui.port,
  code888.tui.app,
  code888.tui.theme,
  code888.tui.session,
  code888.tui.loop,
  code888.tui.syntax,
  code888.tui.editor.filestate,
  code888.tui.editor.highlight,
  nextpas.core.tui.widget.syntax,
  nextpas.core.tui.widget.input_editor,
  tuitest.fakeport;

const
  kBudgetUs = 16000;             { 冻结 T2：每键 ≤ 16ms }
  kRatioPct = 200;               { 冻结 T2：10k/2k 比例上限 ×100（=2.00） }
  kSettleTicksMax = 2;           { 排空拍数上限（增量失效后应 1-2 拍）}
  kBurstKeys = 10;               { 连打条带键数（欠账不推进的证据）}
  kEndRounds = 3;                { 光标末尾条带轮数（帧代价高，取小样本）}
  kWarmups = 1;
  kRounds = 6;
  kWidth = 200;
  kHeight = 60;
  kTickGuard = 4000;             { 排空拍数硬护栏（触顶即 WARN，防死循环）}
  kSizes: array[0..2] of Integer = (2000, 10000, 10000);
  kWide: array[0..2] of Boolean = (False, False, True);

type
  TSampleArray = array of Int64;

  TSizeSamples = record
    Lines: Integer;
    Wide: Boolean;
    Bytes: Integer;
    UpgradeFace: Boolean;
    ColdOpenUs: Int64;
    ColdFrameUs: Int64;
    FrontierAtOpen: Integer;
    StaleFrontier: Integer;      { 按键帧后（未 tick）的前沿 }
    StaleDirty: Boolean;
    StaleActive: Boolean;
    BurstFrontier: Integer;
    BurstDrainTicks: Integer;
    BurstDrainUs: Int64;
    EndApply: TSampleArray;      { 光标末尾条带：apply }
    EndFrame: TSampleArray;      { 光标末尾条带：帧 }
    EndDrainTicks: Integer;
    EndDrainUs: Int64;
    Apply: TSampleArray;
    Frame: TSampleArray;
    Settle: TSampleArray;
    Total: TSampleArray;
    SettleTicks: TSampleArray;
  end;

  { 只开 OnTick/FireEvent 可见性（与 test_editor 装配腿同形，不重实现分派）}
  TPerfLoop = class(TuiAppLoop)
  public
    procedure FireEvent(const Ev: TEvent);
    procedure FireTick;
  end;

  { 行源（core TSyntaxDoc 的 GetLine 回调；探针内自持，用于分量对照）}
  TLineStore = class
  private
    FLines: TEditorLineArray;
  public
    procedure Load(const AText: string);
    procedure GetLine(LineIndex: Integer; out P: PAnsiChar; out Len: Integer);
    function Count: Integer;
  end;

var
  Fails: Integer = 0;
  TargetFails: Integer = 0;
  ReportOnly: Boolean = False;
  SizeSamples: array[0..2] of TSizeSamples;

procedure TPerfLoop.FireEvent(const Ev: TEvent);
begin
  inherited HandleEvent(Ev);
end;

procedure TPerfLoop.FireTick;
begin
  inherited OnTick;
end;

procedure TLineStore.Load(const AText: string);
begin
  FLines := EditorSplitLines(AText);
end;

procedure TLineStore.GetLine(LineIndex: Integer; out P: PAnsiChar;
  out Len: Integer);
begin
  if (LineIndex >= 0) and (LineIndex < System.Length(FLines)) then
  begin
    if System.Length(FLines[LineIndex]) > 0 then
      P := @FLines[LineIndex][1]
    else
      P := nil;
    Len := System.Length(FLines[LineIndex]);
  end
  else
  begin
    P := nil;
    Len := 0;
  end;
end;

function TLineStore.Count: Integer;
begin
  Result := System.Length(FLines);
end;

function IToS(AValue: Int64): string;
begin
  System.Str(AValue, Result);
end;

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

function OnOff(ACond: Boolean): string;
begin
  if ACond then
    Result := 'on'
  else
    Result := 'off';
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

function SortedCopy(const A: TSampleArray): TSampleArray;
var
  I: Integer;
begin
  Result := nil;
  System.SetLength(Result, System.Length(A));
  for I := 0 to System.Length(A) - 1 do
    Result[I] := A[I];
  SortAsc(Result);
end;

{ 排序后取上界序号（6 样本 p50 = 第 4 小，保守）}
function AtPct(const ASorted: TSampleArray; APercent: Integer): Int64;
var
  LIdx: Integer;
begin
  if System.Length(ASorted) = 0 then
    Exit(0);
  LIdx := (System.Length(ASorted) * APercent) div 100;
  if LIdx > System.Length(ASorted) - 1 then
    LIdx := System.Length(ASorted) - 1;
  Result := ASorted[LIdx];
end;

function P50Of(const A: TSampleArray): Int64;
begin
  Result := AtPct(SortedCopy(A), 50);
end;

procedure StatLine(const AName: string; const A: TSampleArray);
var
  LS: TSampleArray;
begin
  LS := SortedCopy(A);
  if System.Length(LS) = 0 then
    Exit;
  WriteLn('  ', AName, ': min=', Ms(LS[0]), ' p50=', Ms(AtPct(LS, 50)),
    ' max=', Ms(LS[System.Length(LS) - 1]), ' n=', IToS(System.Length(LS)));
end;

procedure StructCheck(ACond: Boolean; const AName: string);
begin
  if not ACond then
  begin
    Inc(Fails);
    WriteLn('  STRUCT FAIL: ', AName);
  end
  else
    WriteLn('  ok: ', AName);
end;

procedure TargetCheck(ACond: Boolean; const AName: string);
begin
  if not ACond then
  begin
    Inc(TargetFails);
    WriteLn('  TARGET RED: ', AName);
  end
  else
    WriteLn('  TARGET PASS: ', AName);
end;

{ 5 行一组 Pascal 源（窄行 ≈123B/块；宽行每块补 3 条定长注释 → ≈486B/块，
  10k 行 ≈ 970KB：> 512KiB 字节帽（不建升级面）+ < 1MiB 文件帽（可开面））}
function BuildBigSource(ALines: Integer; AWide: Boolean): string;
var
  I, LBlocks: Integer;
  LPad: string;
begin
  Result := '';
  LBlocks := ALines div 5;
  if AWide then
  begin
    LPad := '  { pad';
    while System.Length(LPad) < 118 do
      LPad := LPad + '.';
    LPad := LPad + ' }';
  end
  else
    LPad := '';
  for I := 0 to LBlocks - 1 do
  begin
    Result := Result + 'procedure P' + IToS(I) + '(const AValue: Integer);' +
      LPad + #10 +
      'begin'#10 +
      '  LResult := AValue + ' + IToS(I) + ' * 3;' + LPad + #10 +
      '  if LResult > 100 then LResult := 100;' + LPad + #10 +
      'end;'#10;
  end;
end;

{ ── 分量：纯函数/组件级对照（不扰会话态） ────────────────────────────── }

{ D1 全文切分（现 RebuildLines 的单次成本）}
procedure CompSplit(const AText: string);
var
  LUs: TSampleArray;
  I, LCount: Integer;
  T0, T1: TInstant;
  LLines: TEditorLineArray;
begin
  LCount := 0;
  for I := 0 to kWarmups + kRounds - 1 do
  begin
    T0 := TInstant.Now;
    LLines := EditorSplitLines(AText);
    T1 := TInstant.Now;
    LCount := System.Length(LLines);
    if I >= kWarmups then
      AppendSample(LUs, T1.DurationSince(T0).AsMicroseconds);
  end;
  StatLine('D1 EditorSplitLines 全文切分（行数 ' + IToS(LCount) + '）', LUs);
end;

{ D2/D3 升级面：SetLines 全量重灌 + 泵模型（SLICE 行/拍重清全文）}
procedure CompHighlight(const ALines: TEditorLineArray; ASlice: Integer);
var
  LH: TEditorHighlight;
  LSetUs, LSliceUs: TSampleArray;
  I, K, LMax: Integer;
  T0, T1: TInstant;
  LLast, LSlicesPerDrain: Integer;
begin
  LH := TEditorHighlight.Create(lgPascal);
  try
    if not LH.HasDocUpgrade then
    begin
      WriteLn('  note: 本档不建升级面（超 caps）→ 升级面分量未做');
      Exit;
    end;
    LLast := System.Length(ALines) - 1;
    LSlicesPerDrain := (LLast div ASlice) + 1;
    for I := 0 to kWarmups + kRounds - 1 do
    begin
      T0 := TInstant.Now;
      LH.SetLines(ALines);                    { 全量拷贝 + Invalidate(0) }
      T1 := TInstant.Now;
      if I >= kWarmups then
        AppendSample(LSetUs, T1.DurationSince(T0).AsMicroseconds);
      { 泵模型：每拍推进 ASlice 行（同 loop.pas:1195-1202 的分片口径）}
      K := ASlice - 1;
      while True do
      begin
        if K > LLast then
          K := LLast;
        T0 := TInstant.Now;
        LH.UpgradeToLine(K);
        T1 := TInstant.Now;
        if I >= kWarmups then
          AppendSample(LSliceUs, T1.DurationSince(T0).AsMicroseconds);
        if K >= LLast then
          Break;
        K := K + ASlice;
      end;
    end;
    StatLine('D2 SetLines 全量重灌（n 行拷贝 + Invalidate(0)）', LSetUs);
    LMax := 0;
    for I := 0 to System.Length(LSliceUs) - 1 do
      if LSliceUs[I] > LMax then
        LMax := LSliceUs[I];
    StatLine('D3 单拍 UpgradeToLine(k)（k 递增，含 O(k) 计数环）', LSliceUs);
    WriteLn('  D3 分片最坏一拍: ', Ms(LMax), ' / 单次重清拍数 = ',
      IToS(LSlicesPerDrain), '（= 每键欠账拍数）');
  finally
    LH.Free;
  end;
end;

{ D4 裸 core buffer 逐键（把我们代码的成本与 core 自身成本分开）}
procedure CompCoreBuffer(const ASrc: string);
var
  LBuf: IInputEditor;
  LUs, LRowUs: TSampleArray;
  I, LRow: Integer;
  T0, T1: TInstant;
  LKey: TKeyEvent;
begin
  LBuf := TInputEditor.NewWithMaxLines(CODE888_TUI_FILE_MAX_BYTES + 1);
  LBuf.ReplaceContent(ASrc, 0);
  LBuf.MoveTo(0);
  LKey := KeyCharEvent(Ord('x'), []).Key;
  for I := 0 to kWarmups + kRounds - 1 do
  begin
    T0 := TInstant.Now;
    LBuf.HandleKey(LKey);
    T1 := TInstant.Now;
    if I >= kWarmups then
      AppendSample(LUs, T1.DurationSince(T0).AsMicroseconds);
  end;
  StatLine('D4 裸 core buffer 逐键 HandleKey（含 PushUndo 快照）', LUs);
  { CursorRow 行走：帧内 session.editor.pas:353 每帧一次 + FollowCursor 一次 }
  LBuf.MoveTo(0);
  T0 := TInstant.Now;
  LRow := LBuf.CursorRow;
  T1 := TInstant.Now;
  WriteLn('  D4b CursorRow @光标0: ', Ms(T1.DurationSince(T0).AsMicroseconds),
    ' (row=', IToS(LRow), ')');
  LBuf.MoveTo(System.Length(ASrc));
  for I := 0 to kWarmups + kRounds - 1 do
  begin
    T0 := TInstant.Now;
    LRow := LBuf.CursorRow;
    T1 := TInstant.Now;
    if I >= kWarmups then
      AppendSample(LRowUs, T1.DurationSince(T0).AsMicroseconds);
  end;
  if LRow < 0 then
    WriteLn('  warn: row 负');
  StatLine('  D4c CursorRow @光标末尾（每帧至少一次）', LRowUs);
end;

{ D5 增量失效对照（core TSyntaxDoc 直用：现状全量失效 vs 增量脏行失效）}
procedure CompIncremental(const AText: string);
var
  LStore: TLineStore;
  LDoc: TSyntaxDoc;
  LFullUs, LIncrUs, LNotifyUs: TSampleArray;
  I, K, LLast, LMid: Integer;
  T0, T1: TInstant;
  LSlice: Integer;
begin
  LStore := TLineStore.Create;
  try
    LStore.Load(AText);
    LLast := LStore.Count - 1;
    LMid := LLast div 2;
    LSlice := CODE888_TUI_EDIT_HIGHLIGHT_SLICE;
    LDoc := TSyntaxDoc.Create(TPascalHighlighter.Create, LStore.Count,
      @LStore.GetLine);
    try
      for I := 0 to kWarmups + kRounds - 1 do
      begin
        { 现状模型：全文失效 → 分片重清到末行（= 每键 Resync 后的欠账）}
        LDoc.Invalidate(0);
        K := LSlice - 1;
        T0 := TInstant.Now;
        while True do
        begin
          if K > LLast then
            K := LLast;
          LDoc.EnsureCleanTo(K);
          if K >= LLast then
            Break;
          K := K + LSlice;
        end;
        T1 := TInstant.Now;
        if I >= kWarmups then
          AppendSample(LFullUs, T1.DurationSince(T0).AsMicroseconds);

        { 增量模型：只失效脏行（按键所在行）→ 清到收敛（状态稳定短路）}
        LDoc.Invalidate(LMid);
        T0 := TInstant.Now;
        LDoc.EnsureCleanTo(LLast);
        T1 := TInstant.Now;
        if I >= kWarmups then
          AppendSample(LIncrUs, T1.DurationSince(T0).AsMicroseconds);

        { 行数增减：NotifyInsert/NotifyDelete 的状态数组搬移成本 }
        T0 := TInstant.Now;
        LDoc.NotifyInsert(LMid, 1);
        LDoc.NotifyDelete(LMid, 1);
        T1 := TInstant.Now;
        if I >= kWarmups then
          AppendSample(LNotifyUs, T1.DurationSince(T0).AsMicroseconds);
      end;
      StatLine('D5a 全量失效→分片重清到末行（现状欠账模型）', LFullUs);
      StatLine('D5b 增量失效（脏行）→ 清到收敛（状态稳定短路）', LIncrUs);
      StatLine('D5c NotifyInsert/NotifyDelete 一对（行数增减搬移）', LNotifyUs);
    finally
      LDoc.Free;
    end;
  finally
    LStore.Free;
  end;
end;

{ ── 主情景：一条真装配链上量「逐键三段 + 排空」 ─────────────────────── }

procedure RunSize(ASizeIndex: Integer);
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
  Round, LTicks: Integer;
  T0, T1, T2, T3: TInstant;
  R: ^TSizeSamples;
  LContent: string;
  LLines: TEditorLineArray;
  LExpectUpgrade: Boolean;
begin
  R := @SizeSamples[ASizeIndex];
  R^.Lines := kSizes[ASizeIndex];
  R^.Wide := kWide[ASizeIndex];
  LSrc := BuildBigSource(R^.Lines, R^.Wide);
  R^.Bytes := System.Length(LSrc);
  Fx := nil;

  WriteLn;
  WriteLn('=== 夹具 ', IToS(R^.Lines), ' 行 / ', IToS(R^.Bytes), ' 字节',
    ' / 宽行=', OnOff(R^.Wide), ' ===');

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
    System.SetLength(Dirs, 1);
    Dirs[0].Name := 'big.pas';
    Dirs[0].IsDir := False;
    Sess.SetCompletionDirs('./', Dirs);
    Sess.Render(LB);
    Sess.ApplyMouseEffect(mkDown, mbLeft, Sess.FilePaneSideRect.X + 1,
      Sess.FilePaneSideRect.Y + 1, 0, Fx);
    StructCheck(Sess.FilePaneFocused, '文件窗已聚焦（装配前置）');

    { 开面（冷开一次计时：Enter → 窄口读 → 建面 → 首帧）}
    LB.ClearRect(TRect.Make(0, 0, kWidth, kHeight));
    T0 := TInstant.Now;
    Lp.FireEvent(KeyCodeEvent(kcEnter, []));
    T1 := TInstant.Now;
    Sess.Render(LB);
    T2 := TInstant.Now;
    R^.ColdOpenUs := T1.DurationSince(T0).AsMicroseconds;
    R^.ColdFrameUs := T2.DurationSince(T1).AsMicroseconds;
    StructCheck(Sess.EditorActive, '编辑面在场');
    StructCheck(Sess.EditorFile.LineCount = R^.Lines,
      '行数 = ' + IToS(R^.Lines));
    LExpectUpgrade := (R^.Bytes <= CODE888_TUI_EDIT_HIGHLIGHT_MAX_BYTES) and
      (R^.Lines <= CODE888_TUI_EDIT_HIGHLIGHT_MAX_LINES);
    R^.UpgradeFace := Sess.EditorFile.HasUpgrade;
    if LExpectUpgrade then
      StructCheck(R^.UpgradeFace, '升级面建成（caps ∧ 语言现货）')
    else
      StructCheck(not R^.UpgradeFace,
        '超 caps → 升级面不在场（行级首屏，E1.6）');
    R^.FrontierAtOpen := Sess.EditorFile.Frontier;
    WriteLn('  冷开: Enter→建面 ', Ms(R^.ColdOpenUs), ' / 首帧 ',
      Ms(R^.ColdFrameUs), ' / 开面前沿=', IToS(R^.FrontierAtOpen));

    { 逐键：apply → 帧 → 排空（每拍 tick + 一帧，同真 app 欠账行为）}
    WriteLn('  逐键（预热 ', IToS(kWarmups), ' / 取样 ', IToS(kRounds),
      '，每键后排空到无欠账）:');
    for Round := 0 to kWarmups + kRounds - 1 do
    begin
      LB.ClearRect(TRect.Make(0, 0, kWidth, kHeight));
      T0 := TInstant.Now;
      Sess.ApplyEvent(KeyCharEvent(Ord('x'), []).Key, Fx);
      T1 := TInstant.Now;
      Sess.Render(LB);
      T2 := TInstant.Now;
      if Round = 0 then
      begin
        R^.StaleFrontier := Sess.EditorFile.Frontier;
        R^.StaleDirty := Sess.EditorFile.ContentDirty;
        R^.StaleActive := Sess.EditorHighlightActive;
        WriteLn('    [观测] 按键帧后（未 tick）: 前沿=',
          IToS(R^.StaleFrontier), ' / 内容欠账=', OnOff(R^.StaleDirty),
          ' / 仲裁位(HighlightActive)=', OnOff(R^.StaleActive));
      end;
      LTicks := 0;
      while (Sess.EditorFile.ContentDirty or Sess.EditorHighlightActive) and
        (LTicks < kTickGuard) do
      begin
        Lp.FireTick;
        Inc(LTicks);
        Sess.Render(LB);                     { 欠账拍真出帧（loop.pas:1222）}
      end;
      T3 := TInstant.Now;
      if LTicks >= kTickGuard then
        WriteLn('  warn: 排空触顶（', IToS(kTickGuard), ' 拍）');
      if Round >= kWarmups then
      begin
        AppendSample(R^.Apply, T1.DurationSince(T0).AsMicroseconds);
        AppendSample(R^.Frame, T2.DurationSince(T1).AsMicroseconds);
        AppendSample(R^.Settle, T3.DurationSince(T2).AsMicroseconds);
        AppendSample(R^.Total, T3.DurationSince(T0).AsMicroseconds);
        AppendSample(R^.SettleTicks, LTicks);
      end;
    end;
    StatLine('① 逐键 apply（KeyOp→HandleKey→NoteEdited）', R^.Apply);
    StatLine('② 逐键 帧（EnsureLines 全文重建 + 编辑面渲染）', R^.Frame);
    StatLine('③ 逐键 排空（tick+帧 到无欠账）', R^.Settle);
    StatLine('①+②+③ 逐键 合计', R^.Total);
    WriteLn('  ③ 排空拍数(每拍一帧): p50=',
      IToS(AtPct(SortedCopy(R^.SettleTicks), 50)), ' max=',
      IToS(AtPct(SortedCopy(R^.SettleTicks), 100)));
    if R^.UpgradeFace then
      StructCheck(Sess.EditorFile.Frontier > R^.FrontierAtOpen, '泵真推进前沿');
    WriteLn('  前沿: 开面=', IToS(R^.FrontierAtOpen), ' → 末拍=',
      IToS(Sess.EditorFile.Frontier), ' / 末行=', IToS(R^.Lines - 1));

    { 连打条带：连打 kBurstKeys 键（每键只出帧、不排空）→ 欠账是否推进 }
    WriteLn('  连打条带（', IToS(kBurstKeys), ' 键连打，期间不出 tick）:');
    for Round := 0 to kBurstKeys - 1 do
    begin
      LB.ClearRect(TRect.Make(0, 0, kWidth, kHeight));
      Sess.ApplyEvent(KeyCharEvent(Ord('y'), []).Key, Fx);
      Sess.Render(LB);
    end;
    R^.BurstFrontier := Sess.EditorFile.Frontier;
    LTicks := 0;
    T0 := TInstant.Now;
    while (Sess.EditorFile.ContentDirty or Sess.EditorHighlightActive) and
      (LTicks < kTickGuard) do
    begin
      Lp.FireTick;
      Inc(LTicks);
      Sess.Render(LB);
    end;
    T1 := TInstant.Now;
    R^.BurstDrainTicks := LTicks;
    R^.BurstDrainUs := T1.DurationSince(T0).AsMicroseconds;
    WriteLn('    连打后前沿=', IToS(R^.BurstFrontier), ' → 排空 ', IToS(LTicks),
      ' 拍 / ', Ms(R^.BurstDrainUs), '；排空后前沿=',
      IToS(Sess.EditorFile.Frontier));

    { 光标末尾条带：MoveTo(末尾) → 逐键 apply/帧（core CursorRow 行走暴露面）}
    WriteLn('  光标末尾条带（', IToS(kEndRounds), ' 键，不逐键排空）:');
    LContent := Sess.EditorFile.EditorContent;
    Sess.EditorFile.Editor.MoveTo(System.Length(LContent));
    for Round := 0 to kEndRounds - 1 do
    begin
      LB.ClearRect(TRect.Make(0, 0, kWidth, kHeight));
      T0 := TInstant.Now;
      Sess.ApplyEvent(KeyCharEvent(Ord('z'), []).Key, Fx);
      T1 := TInstant.Now;
      Sess.Render(LB);
      T2 := TInstant.Now;
      AppendSample(R^.EndApply, T1.DurationSince(T0).AsMicroseconds);
      AppendSample(R^.EndFrame, T2.DurationSince(T1).AsMicroseconds);
    end;
    StatLine('④ 末尾逐键 apply', R^.EndApply);
    StatLine('④ 末尾逐键 帧', R^.EndFrame);
    LTicks := 0;
    T0 := TInstant.Now;
    while (Sess.EditorFile.ContentDirty or Sess.EditorHighlightActive) and
      (LTicks < kTickGuard) do
    begin
      Lp.FireTick;
      Inc(LTicks);
      Sess.Render(LB);
    end;
    T1 := TInstant.Now;
    R^.EndDrainTicks := LTicks;
    R^.EndDrainUs := T1.DurationSince(T0).AsMicroseconds;
    WriteLn('    末尾排空: ', IToS(LTicks), ' 拍 / ', Ms(R^.EndDrainUs));

    { 分量对照 }
    WriteLn('  分量（同夹具、同内容）:');
    LContent := Sess.EditorFile.EditorContent;
    LLines := EditorSplitLines(LContent);
    CompSplit(LContent);
    CompHighlight(LLines, CODE888_TUI_EDIT_HIGHLIGHT_SLICE);
    CompCoreBuffer(LContent);
    CompIncremental(LContent);

    { 目标判定（冻结 T2）}
    TargetCheck(P50Of(R^.Total) <= kBudgetUs,
      '每键合计 p50 ≤ 16ms @' + IToS(R^.Lines) + ' 行');
    TargetCheck(P50Of(R^.Settle) <= kBudgetUs,
      '排空 p50 ≤ 16ms @' + IToS(R^.Lines) + ' 行');
    TargetCheck(AtPct(SortedCopy(R^.SettleTicks), 50) <= kSettleTicksMax,
      '排空拍数 p50 ≤ ' + IToS(kSettleTicksMax) + ' @' + IToS(R^.Lines) +
      ' 行');
    TargetCheck(P50Of(R^.EndFrame) <= kBudgetUs,
      '末尾逐键 帧 p50 ≤ 16ms @' + IToS(R^.Lines) + ' 行');
  finally
    LB.Free;
    Lp.Free;
    Sess.Free;
    Fake := nil;
  end;
end;

var
  SI, LI: Integer;
  LApplyRatio, LFrameRatio, LSettleRatio, LTotalRatio, LTicksRatio: Int64;
  LEndRatio: Int64;
  LLoad: string;
begin
  if (ParamCount >= 1) and (ParamStr(1) = '--report') then
    ReportOnly := True;

  WriteLn('=== E-EDITOR2 W2a 热路径基线探针 ===');
  WriteLn('切片常量: SLICE=', IToS(CODE888_TUI_EDIT_HIGHLIGHT_SLICE),
    ' / 帧预算=', IToS(kBudgetUs div 1000), 'ms / 视口 ', IToS(kWidth), 'x',
    IToS(kHeight), ' / report-only=', OnOff(ReportOnly));
  LLoad := ReadFileText('/proc/loadavg');
  if LLoad <> '' then
    WriteLn('机器负载 /proc/loadavg: ', LLoad);

  for SI := 0 to High(kSizes) do
    RunSize(SI);

  WriteLn;
  WriteLn('=== 比例（p50(10k) / p50(2k)，×100；宽行 1MiB 档单列） ===');
  LApplyRatio := (P50Of(SizeSamples[1].Apply) * 100) div
    (P50Of(SizeSamples[0].Apply) + 1);
  LFrameRatio := (P50Of(SizeSamples[1].Frame) * 100) div
    (P50Of(SizeSamples[0].Frame) + 1);
  LSettleRatio := (P50Of(SizeSamples[1].Settle) * 100) div
    (P50Of(SizeSamples[0].Settle) + 1);
  LTotalRatio := (P50Of(SizeSamples[1].Total) * 100) div
    (P50Of(SizeSamples[0].Total) + 1);
  LTicksRatio := (AtPct(SortedCopy(SizeSamples[1].SettleTicks), 50) * 100) div
    (AtPct(SortedCopy(SizeSamples[0].SettleTicks), 50) + 1);
  LEndRatio := (P50Of(SizeSamples[1].EndFrame) * 100) div
    (P50Of(SizeSamples[0].EndFrame) + 1);
  WriteLn('  apply ', IToS(LApplyRatio), ' / 帧 ', IToS(LFrameRatio),
    ' / 排空 ', IToS(LSettleRatio), ' / 合计 ', IToS(LTotalRatio),
    ' / 排空拍数 ', IToS(LTicksRatio), ' / 末尾帧 ', IToS(LEndRatio),
    '  (上限 ', IToS(kRatioPct), ')');
  TargetCheck(LTotalRatio <= kRatioPct, '每键合计 p50 比例 ≤ 2.00');
  TargetCheck(LSettleRatio <= kRatioPct, '排空 p50 比例 ≤ 2.00');
  TargetCheck(LTicksRatio <= kRatioPct, '排空拍数比例 ≤ 2.00');
  TargetCheck(LEndRatio <= kRatioPct, '末尾逐键帧 p50 比例 ≤ 2.00');

  WriteLn;
  WriteLn('抽样条带（原序，µs）:');
  for SI := 0 to High(kSizes) do
  begin
    Write('  ', IToS(SizeSamples[SI].Lines), ' 行/',
      IToS(SizeSamples[SI].Bytes), 'B 每键合计: ');
    for LI := 0 to System.Length(SizeSamples[SI].Total) - 1 do
      Write(IToS(SizeSamples[SI].Total[LI]), ' ');
    WriteLn;
  end;

  WriteLn;
  WriteLn('TARGET: ', IToS(TargetFails), ' 条未达冻结判据',
    ' / report-only=', OnOff(ReportOnly));
  if Fails > 0 then
  begin
    WriteLn('RESULT: FAIL (', IToS(Fails), ' struct fails)');
    Halt(1);
  end;
  if (TargetFails > 0) and not ReportOnly then
  begin
    WriteLn('RESULT: FAIL (target ', IToS(TargetFails), ' red)');
    Halt(1);
  end;
  WriteLn('RESULT: PASS (struct 0 fails / target red ', IToS(TargetFails),
    ')');
end.
