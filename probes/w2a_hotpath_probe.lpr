program w2a_hotpath_probe;

{**
 * E-EDITOR2 W2a — 编辑热路径探针（先测量后裁决：不凭记忆/想象/猜测）。
 *
 * 现状（W2a 后的真装配链，读码锚）：
 *   按键 → `TEditorFile.KeyOp` → `DelegateEdit`（core `HandleKey`）→ `NoteEdited`
 *   （src/code888.tui.editor.filestate.pas:488-508）——改动落账**帧内一次走完**：
 *     ① `SyncSource` 镜像唯一副本（每改动一次 O(全文) 拷贝）；
 *     ② `LineIndexSplice` 行表按 core `EditSpan` 跨度增量拼接（O(改动 + 尾行)）；
 *     ③ `TEditorHighlight.ApplySpan` 文档域增量失效（core `NotifySyntaxRange`
 *        同形：行内改动 O(1)，行增删搬尾行状态数组 O(尾行)）；
 *     ④ `PullFrontier` 前沿回拉（内容欠账并入 `HighlightActive`）。
 *   旧面两条全文重建路径（帧内 `EnsureLines → EditorSplitLines` 全文切分；
 *   tick 内 `Resync` 二次重建 + `SetLines` 全量重灌 + 前沿归 -1 整篇欠账）
 *   已随 W2a 删除，本探针不再测这些面（分量表见下）。
 *
 * 本探针回答（三档夹具：2k 行 / 10k 行 / 1MiB 宽行；同一条真装配链）：
 *   ① 每键代价：apply / 帧 / 排空（tick+帧）/ 合计 —— 随规模是否放大；
 *   ② 排空拍数（欠账收敛速度）—— 现状是否与文档规模同比；
 *   ③ 光标在**文档末尾**时每键 apply/帧（core 光标查询的帧内代价）；
 *   ④ 分量归因（按 W2a 后面重新对位，逐条口径见各分量注释）：
 *      D1a `LineIndexBuildEditor` 冷建行表（一次 O(全文)）/ D1b `LineIndexSplice`
 *      逐键拼接（O(改动 + 尾行)）/ D1c 对照：同数据整表重建（非现路径）/
 *      D2 升级面冷建（provider 版 `Create`）/ D3 单拍 `UpgradeToLine(k)` /
 *      D4 裸 core buffer 逐键 + D4b/D4c/D4e `CursorRowCol`（新装配每帧一次；
 *      D4e = 每键改动后首查）+ D4d 对照 `CursorRow`（旧帧路径 API，已不在架上）/
 *      D5 自有增量文档三态 / D6 `ApplySpan` 逐键增量失效（对位旧 D2 的
 *      「逐键全量重灌」角色）/ D7 撤销驻留字节（P6 证据腿：bench.memtrack
 *      真实分配记账，量 100 步历史的无帽驻留；core 第 5 提交后由本腿的
 *      TARGET 判据钉住）。
 *
 * 口径：
 *   · 真装配链：Enter（文件窗）→ efFileOpen → 窄口读 → 会话建面 → 真帧
 *     （TFakeRuntimePort 内存窄口；磁盘时延不在本条）。
 *   · 计时单源 nextpas.core.time.base 的 TInstant（µs 分辨率）。
 *   · 预热 1 轮吸收冷缓存 → 取样 6 轮；报 min/p50/max；比例 = p50(10k)/p50(2k)。
 *   · 排空口径 = 欠账（`HighlightActive` = 升级面在场 ∧ 前沿未到末行）按 16ms
 *     快拍连续 tick+帧直到无欠账（loop.pas:1221-1223 欠账即求重渲）。W2a 后
 *     **内容欠账已并入该判据**（内容改动回拉前沿，filestate.NoteEdited ④），
 *     旧面 `ContentDirty` 判据不存在；**无升级面（超 caps）档位无 tick 欠账**
 *     ——内容在帧内已同步落账（行表/镜像随改动更新），帧后即终态。
 *   · 前沿推进口径 = 泵按 `Frontier + SLICE` 取目标、`UpgradeToLine` 返真实
 *     干净前缀（core `CleanLineCount`），前沿按 `返回值 - 1` 一次跳满
 *     （loop.pas:1184-1204；旧式按目标行数估值会说谎）。
 *   · 注：切到真 app 时，首拍由 core `TApp.DispatchInputStep`
 *     （app.pas:470-490）按 `IsTickDue ∨ PendingRequests>0` 决定；编辑键路只
 *     `FCache.RequestRedraw`（loop.pas:300-303）不布动画请求 ⇒ 空闲档
 *     （`CODE888_TUI_TICK_IDLE_MS=2000`）下首拍最坏等 2s。本探针显式逐拍，
 *     量的是**进入快拍档后**的收敛成本（上条单独列为待整改项）。
 *   · 行数口径 = **caret 模型**（行数 = 1 + #10 数，末行可为空尾行；空文占
 *     1 行），与 core `IInputEditor.LineCount/CursorRow` 同形。夹具文本以 #10
 *     收尾 ⇒ 行数 = 夹具行数 + 1；升级面 caps 按**逻辑行数**（行数去掉空尾行，
 *     `EditorLogicalLineCount`）判（`HighlightCapsOk` 单源，字节帽 = 文件帽
 *     1MiB（R28 并帽：band 顶档由「无升级面」翻为「升级面建成」）∧
 *     行帽 10000 逻辑行）。
 *
 * 断言：
 *   · STRUCT（恒判，红即 Halt(1)）：行数（caret 模型）、升级面在场性（caps
 *     单源判）、泵推进、D1b 增量表与整表重建逐项一致（防回退路径冒充）。
 *   · TARGET（冻结 T2 判据：每键 ≤16ms、排空 ≤16ms 且拍数不随规模放大；
 *     D7 撤销驻留增量 ≤ 2×4MiB 字节预算）。
 *     加 `--report` 只报不红，便于分段测量。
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
  nextpas.core.text.lineindex,
  nextpas.core.bench.memtrack,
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
  kUndoSteps = 100;              { D7 撤销驻留：造 100 步历史（core UNDO_MAX 同量）}
  kUndoBudgetBytes = 4 * 1024 * 1024;  { D7 判据口径 = core 撤销字节预算
                                 UNDO_MAX_BYTES 裁决值（钉住：改帽先改此钉；
                                 探针不引 core 常量是为了同源探针可在未修 core
                                 上编译——红/绿两跑同一份探针源码） }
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
    StaleActive: Boolean;        { 按键帧后的欠账位（= 内容欠账 ∧ 升级面欠账） }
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
    UndoResidentDelta: Int64;    { D7：100 步历史的驻留增量（字节） }
  end;

  { 只开 OnTick/FireEvent 可见性（与 test_editor 装配腿同形，不重实现分派）}
  TPerfLoop = class(TuiAppLoop)
  public
    procedure FireEvent(const Ev: TEvent);
    procedure FireTick;
  end;

  { 行源（core TSyntaxDoc / TEditorHighlight 的 TGetLineFunc 提供者；探针内自持，
    与 TEditorFile 同形：自持文本 + caret 行表，按 LineRangeOf 零拷贝取指针）}
  TLineStore = class
  private
    FText: string;
    FStarts: TLineStarts;
  public
    procedure Load(const AText: string);     { 建表一次 O(全文)（对位冷开） }
    procedure GetLine(LineIndex: Integer; out P: PAnsiChar; out Len: Integer);
    function Count: Integer;                 { caret 模型行数 = Length(FStarts) }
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
  System.SetLength(FText, System.Length(AText));
  if System.Length(AText) > 0 then
    Move(AText[1], FText[1], System.Length(AText));
  FStarts := nil;
  LineIndexBuildEditor(FText, FStarts);  { caret 模型：行数 = 1 + #10 数 }
end;

procedure TLineStore.GetLine(LineIndex: Integer; out P: PAnsiChar;
  out Len: Integer);
var
  LStart, LLen: SizeUInt;
begin
  P := nil;
  Len := 0;
  if LineIndex < 0 then
    Exit;
  { 行体口径与 TEditorFile.GetLineP 同源：core LineRangeOf（LF/CR 终止符不算行体）}
  if not LineRangeOf(FText, FStarts, UInt32(LineIndex) + 1, LStart, LLen) then
    Exit;
  if LLen > 0 then
    P := @FText[SizeInt(LStart) + 1];
  Len := Integer(LLen);
end;

function TLineStore.Count: Integer;
begin
  Result := System.Length(FStarts);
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
  10k 行 ≈ 970KB = **band 顶档**：R28 前 > 512KiB 字节帽（无升级面）、
  R28 并帽后 ≤ 文件帽 1MiB（升级面建成）——本档即「可开面必有升级面」
  边界的实测面；caps 若回退旧形态，本档由 LExpectUpgrade 直判红）}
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

{ D1 行表：D1a 冷建（LineIndexBuildEditor，一次 O(全文)）/ D1b 逐键拼接
  （LineIndexSplice，O(改动 + 尾行)）/ D1c 对照 = 同数据整表重建（非现路径）。

  D1b 跨度取**真实值**：夹具中间一行行内插 1 个字符（Offset = 该行体中点，
  Removed = 0，Inserted = 1，Row = 该行 0-based 行号；post 文本按同一跨度
  构造——LineIndexSplice 的 AText 契约是**改动后**文本，喂改动前文本会踩
  契约防线回退整表重建，量的就不是增量）。每轮取样前用逆跨度还原（不计时）。}
function StartsEqual(const A, B: TLineStarts): Boolean;
var
  I: Integer;
begin
  Result := False;
  if System.Length(A) <> System.Length(B) then
    Exit;
  for I := 0 to System.Length(A) - 1 do
    if A[I] <> B[I] then
      Exit;
  Result := True;
end;

procedure CompLineIndex(const AText: string);
var
  LBuilt, LSplice, LRebuild: TSampleArray;
  LStarts, LCtrl: TLineStarts;
  LStart, LLen: SizeUInt;
  LPost: string;
  LMid, LOff, I, LLf: Integer;
  T0, T1: TInstant;
begin
  { D1a：冷开一次（= TEditorFile.Open 内部那一遍，含 caret 尾行） }
  LStarts := nil;
  for I := 0 to kWarmups + kRounds - 1 do
  begin
    T0 := TInstant.Now;
    LineIndexBuildEditor(AText, LStarts);
    T1 := TInstant.Now;
    if I >= kWarmups then
      AppendSample(LBuilt, T1.DurationSince(T0).AsMicroseconds);
  end;
  StatLine('D1a LineIndexBuildEditor 冷建行表（一次 O(全文)，行数 ' +
    IToS(System.Length(LStarts)) + '）', LBuilt);

  { 真实改动跨度：中间行行内插 1 字符 }
  LMid := System.Length(LStarts) div 2;
  LineRangeOf(AText, LStarts, UInt32(LMid) + 1, LStart, LLen);
  LOff := Integer(LStart) + Integer(LLen) div 2;
  LPost := System.Copy(AText, 1, LOff) + 'x' +
    System.Copy(AText, LOff + 1, System.Length(AText));
  WriteLn('  D1b 真实跨度: 行=', IToS(LMid), ' Offset=', IToS(LOff),
    ' Removed=0 Inserted=1 行体长=', IToS(Integer(LLen)));

  { 正确性前置校验：增量拼接表必须与整表重建逐项一致（否则 D1b 是回退路径冒充） }
  LCtrl := nil;
  LineIndexSplice(LPost, SizeUInt(LOff), 0, 1, SizeUInt(LMid), LStarts);
  LineIndexBuildEditor(LPost, LCtrl);
  StructCheck(StartsEqual(LStarts, LCtrl),
    'D1b 增量拼接表 = 同数据整表重建表（非契约回退冒充）');
  LineIndexSplice(AText, SizeUInt(LOff), 1, 0, SizeUInt(LMid), LStarts);
  LineIndexBuildEditor(AText, LCtrl);
  StructCheck(StartsEqual(LStarts, LCtrl), 'D1b 逆跨度还原后表 = 原表');

  { 对照（一次性，不进样本）：越界跨度直接踩 core 契约防线（LTailNew > 文长）
    → 回退整表重建，标定「回退长什么样」：D1b ≪ 本值 ⇒ 走的是增量腿。 }
  T0 := TInstant.Now;
  LineIndexSplice(AText, SizeUInt(System.Length(AText)) + 100, 0, 1,
    SizeUInt(LMid), LCtrl);
  T1 := TInstant.Now;
  WriteLn('  D1d 对照（一次性）：越界跨度 → 契约防线回退整表重建 ',
    Ms(T1.DurationSince(T0).AsMicroseconds), '（D1b 走增量腿的量级旁证）');

  for I := 0 to kWarmups + kRounds - 1 do
  begin
    T0 := TInstant.Now;
    LineIndexSplice(LPost, SizeUInt(LOff), 0, 1, SizeUInt(LMid), LStarts);
    T1 := TInstant.Now;
    if I >= kWarmups then
      AppendSample(LSplice, T1.DurationSince(T0).AsMicroseconds);
    { 还原（不计时）：同一跨度反向删除，表回改动前形态 }
    LineIndexSplice(AText, SizeUInt(LOff), 1, 0, SizeUInt(LMid), LStarts);
    { 对照（同轮同数据）：整表重建 O(全文) }
    T0 := TInstant.Now;
    LineIndexBuildEditor(LPost, LCtrl);
    T1 := TInstant.Now;
    if I >= kWarmups then
      AppendSample(LRebuild, T1.DurationSince(T0).AsMicroseconds);
  end;
  LLf := 0;
  for I := 1 to System.Length(LPost) do
    if LPost[I] = #10 then
      Inc(LLf);
  StatLine('D1b LineIndexSplice 逐键行表拼接（O(改动 + 尾行)）', LSplice);
  StatLine('D1c 对照：同文本整表重建 LineIndexBuildEditor（O(全文)，非现路径）',
    LRebuild);
  WriteLn('  D1c 对照口径: 同一 post 文本（', IToS(System.Length(LPost)),
    ' 字节 / ', IToS(LLf + 1), ' 行）直接整表重建；现路径不再走它');
end;

{ D2/D3 升级面（provider 版）：本机不持行文本，只收 TGetLineFunc。
  D2 = 冷建一次（core 文档状态数组 + token 池，O(行数)）；D3 = 分片泵模型
  （每拍推进 ASlice 行，同 loop.pas:1184-1204 的取目标口径）。
  旧面「每帧 SetLines 全量重灌（n 行拷贝 + Invalidate(0)）」已随 W2a 删除，
  本分量不再有对应腿——现路径每键的升级面成本见 D6（ApplySpan）。}
procedure CompHighlight(AStore: TLineStore; ASlice: Integer);
var
  LH: TEditorHighlight;
  LBuildUs, LSliceUs: TSampleArray;
  I, K, LMax: Integer;
  T0, T1: TInstant;
  LLast, LSlicesPerDrain: Integer;
begin
  LLast := AStore.Count - 1;
  LSlicesPerDrain := (LLast div ASlice) + 1;
  LBuildUs := nil;
  LSliceUs := nil;
  for I := 0 to kWarmups + kRounds - 1 do
  begin
    T0 := TInstant.Now;
    LH := TEditorHighlight.Create(lgPascal, @AStore.GetLine, AStore.Count);
    T1 := TInstant.Now;
    if I >= kWarmups then
      AppendSample(LBuildUs, T1.DurationSince(T0).AsMicroseconds);
    try
      if not LH.HasDocUpgrade then
      begin
        WriteLn('  note: 本档不建升级面（超 caps / 无语言现货）→ 升级面分量未做');
        Exit;
      end;
      { 泵模型：每拍推进 ASlice 行（同 loop.pas:1191-1202 的分片口径）}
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
    finally
      LH.Free;
    end;
  end;
  StatLine('D2 升级面冷建（provider 版 Create：core 文档 + token 池，O(行数)）',
    LBuildUs);
  LMax := 0;
  for I := 0 to System.Length(LSliceUs) - 1 do
    if LSliceUs[I] > LMax then
      LMax := LSliceUs[I];
  StatLine('D3 单拍 UpgradeToLine(k)（k 递增，分片泵模型）', LSliceUs);
  WriteLn('  D3 分片最坏一拍: ', Ms(LMax), ' / 单次冷清拍数 = ',
    IToS(LSlicesPerDrain), '（冷开整篇欠账时的拍数上界）');
end;

{ D6 逐键高亮侧增量失效（W2a 新面；对位旧 D2「逐键全量重灌」的角色）。
  D6a = 行内插 1 字符（RemovedLines=0 / InsertedLines=0 → 只有 Invalidate(Row)）；
  D6b = 插 1 个换行（InsertedLines=1 → NotifyInsert 搬移改动行之后的全部状态
  数组，O(尾行)），量完逆跨度还原（不计时）。
  口径注：ApplySpan 只搬状态数组、不读行文本，故这里 provider 文本保持原样；
  真链上文本由 TEditorFile 镜像同步更新（不影响被测代码路径）。}
procedure CompApplySpan(AStore: TLineStore);
var
  LH: TEditorHighlight;
  LInlineUs, LNewlineUs: TSampleArray;
  I: Integer;
  T0, T1: TInstant;
  LSpan: TEditorEditSpan;
  LN: Integer;
begin
  LH := TEditorHighlight.Create(lgPascal, @AStore.GetLine, AStore.Count);
  try
    if not LH.HasDocUpgrade then
    begin
      WriteLn('  note: 本档不建升级面（超 caps / 无语言现货）→ D6 分量未做');
      Exit;
    end;
    LN := AStore.Count;
    LH.UpgradeToLine(LN - 1);            { 先清到末行：量的是失效调用本身 }
    LInlineUs := nil;
    LNewlineUs := nil;
    LSpan := Default(TEditorEditSpan);
    LSpan.Row := LN div 2;               { 真实改动行（中间行） }
    for I := 0 to kWarmups + kRounds - 1 do
    begin
      T0 := TInstant.Now;
      LH.ApplySpan(LSpan, LN);           { 行内插 1 字符：0 行增删 }
      T1 := TInstant.Now;
      if I >= kWarmups then
        AppendSample(LInlineUs, T1.DurationSince(T0).AsMicroseconds);
      { 逆跨度还原不需要（行数未变、失效是幂等的） }
    end;
    StatLine('D6a ApplySpan 逐键（行内插 1 字符：0 行增删，仅 Invalidate(Row)）',
      LInlineUs);
    LSpan.RemovedLines := 0;
    LSpan.InsertedLines := 1;
    for I := 0 to kWarmups + kRounds - 1 do
    begin
      T0 := TInstant.Now;
      LH.ApplySpan(LSpan, LN + 1);       { 插 1 换行：NotifyInsert 搬尾行 }
      T1 := TInstant.Now;
      if I >= kWarmups then
        AppendSample(LNewlineUs, T1.DurationSince(T0).AsMicroseconds);
      LSpan.RemovedLines := 1;           { 还原：删回该行（不计时） }
      LSpan.InsertedLines := 0;
      LH.ApplySpan(LSpan, LN);
      LSpan.RemovedLines := 0;
      LSpan.InsertedLines := 1;
    end;
    StatLine('D6b ApplySpan 逐键（插 1 换行：NotifyInsert 搬尾行状态数组，O(尾行)）',
      LNewlineUs);
  finally
    LH.Free;
  end;
end;

{ D4 裸 core buffer 逐键（把我们代码的成本与 core 自身成本分开）}
procedure CompCoreBuffer(const ASrc: string);
var
  LBuf: IInputEditor;
  LUs, LRowUs, LRowOldUs, LRowEditUs: TSampleArray;
  I, LRow, LCol: Integer;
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
  { 光标查询：W2a 后帧内单源 = `CursorRowCol`（session.editor.pas:346-350，
    一帧一次；行号走 core 行缓存 + 行内列行走）。旧面每帧 `CursorRow` +
    `CursorScreenPos` 各走一遍 + FollowCursor 再走一遍，已全部退役；
    D4d 留 `CursorRow` 对照（同一 core 实现，仅口径为「已不在架上的旧路径」）。 }
  LBuf.MoveTo(0);
  T0 := TInstant.Now;
  LBuf.CursorRowCol(LRow, LCol);
  T1 := TInstant.Now;
  WriteLn('  D4b CursorRowCol @光标0: ',
    Ms(T1.DurationSince(T0).AsMicroseconds), ' (row=', IToS(LRow), ', col=',
    IToS(LCol), ')');
  LBuf.MoveTo(System.Length(ASrc));
  for I := 0 to kWarmups + kRounds - 1 do
  begin
    T0 := TInstant.Now;
    LBuf.CursorRowCol(LRow, LCol);
    T1 := TInstant.Now;
    if I >= kWarmups then
      AppendSample(LRowUs, T1.DurationSince(T0).AsMicroseconds);
  end;
  if LRow < 0 then
    WriteLn('  warn: row 负');
  StatLine('  D4c CursorRowCol @光标末尾（热态重复查询；新装配每帧一次）', LRowUs);
  LBuf.MoveTo(System.Length(ASrc));
  for I := 0 to kWarmups + kRounds - 1 do
  begin
    T0 := TInstant.Now;
    LRow := LBuf.CursorRow;
    T1 := TInstant.Now;
    if I >= kWarmups then
      AppendSample(LRowOldUs, T1.DurationSince(T0).AsMicroseconds);
  end;
  StatLine('  D4d 对照：CursorRow @光标末尾（旧帧路径 API，已不在架上；同热态）',
    LRowOldUs);
  { D4e：帧内真实形态 = 编辑 → 查询（改动后**首查**，行缓存被改动平移/失效）。
    D4c/D4d 是热态重复查询；每键改动后的首查成本只有这一腿与链级 ④ 覆盖。 }
  for I := 0 to kWarmups + kRounds - 1 do
  begin
    LBuf.MoveTo(System.Length(ASrc));      { 移到末尾（不计时） }
    LBuf.HandleKey(LKey);                  { 末尾插一字符（不计时） }
    T0 := TInstant.Now;
    LBuf.CursorRowCol(LRow, LCol);
    T1 := TInstant.Now;
    if I >= kWarmups then
      AppendSample(LRowEditUs, T1.DurationSince(T0).AsMicroseconds);
  end;
  StatLine('  D4e CursorRowCol 改动后首查（帧内真实形态：编辑→查询）', LRowEditUs);
end;

{ D5 文档域失效对照（core TSyntaxDoc 直用；行源 = 复用同一 TLineStore）：
  D5a = **对照**：整篇失效 → 分片重清到末行（旧面 Resync 后的欠账成本；
        W2a 后现路径不再整篇重清，此腿只作对照量）
  D5b = 增量失效（脏行）→ 清到收敛（状态稳定短路）= W2a 后每键的真实形态
  D5c = 行数增减的状态数组搬移一对（NotifyInsert/NotifyDelete，O(尾行)）}
procedure CompIncremental(AStore: TLineStore);
var
  LDoc: TSyntaxDoc;
  LFullUs, LIncrUs, LNotifyUs: TSampleArray;
  I, K, LLast, LMid: Integer;
  T0, T1: TInstant;
  LSlice: Integer;
begin
  LLast := AStore.Count - 1;
  LMid := LLast div 2;
  LSlice := CODE888_TUI_EDIT_HIGHLIGHT_SLICE;
  LDoc := TSyntaxDoc.Create(TPascalHighlighter.Create, AStore.Count,
    @AStore.GetLine);
  try
    for I := 0 to kWarmups + kRounds - 1 do
    begin
      { 旧面模型：整篇失效 → 分片重清到末行（对照，非现路径）}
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
    StatLine('D5a 对照：整篇失效→分片重清到末行（旧面欠账模型，非现路径）',
      LFullUs);
    StatLine('D5b 增量失效（脏行）→ 清到收敛（状态稳定短路）', LIncrUs);
    StatLine('D5c NotifyInsert/NotifyDelete 一对（行数增减搬移）', LNotifyUs);
  finally
    LDoc.Free;
  end;
end;

{ D7 撤销驻留字节（P6 证据腿；口径 = 真实分配记账，不是逻辑估算）。
  core 撤销栈 = 引用共享的**全文快照**：PushUndo 只把当前 FText 记进快照
  （引用计数 +1），随后改动经 COW 生成新全文副本 ⇒ 无字节帽时 N 步历史驻留
  ≈ N × 文本字节。本腿用 `nextpas.core.bench.memtrack` 的全局记账
  （GetMem/AllocMem/FreeMem/ReAllocMem 包装，RTL 干净）测「装载文本后 →
  kUndoSteps 次改动后」的 `CurrentBytes` 差 = 驻留增量。记账方向：编辑期内
  只新增本腿自身的分配（编辑器/文本/快照都在开关之后建），免费噪声只会
  低估增量（保守）。STRUCT：一次 Undo 仍还原最后一步——字节帽落地后史仓
  不得被清空（至少保一步）。
  TARGET（增量 ≤ 2×(预算)）：core 撤销字节预算落地后开启，落地前只报数。}
function CompUndoResident(const AText: string): Int64;
var
  LBuf: IInputEditor;
  LKey: TKeyEvent;
  I: Integer;
  LBase, LAfter, LDelta: Int64;
  LPre, LExpect: string;
begin
  Result := 0;
  if not TryEnableGlobalMemoryTracking then
  begin
    WriteLn('  note: memtrack 不可用（heaptrc 在场 / 安装被拒）→ D7 腿未做');
    Result := -1;
    Exit;
  end;
  try
    { 记账器是进程级累加：跨档残留（前档 in-flight 对象在开关外释放）会虚高
      base。本档开关后立刻清零，base = 本档编辑器自身footprint；增量不受
      残留影响（本档分配/释放都在开关内成对记账）。 }
    ResetGlobalMemoryTracker;
    LBuf := TInputEditor.NewWithMaxLines(CODE888_TUI_FILE_MAX_BYTES + 1);
    LBuf.ReplaceContent(AText, 0);
    LPre := LBuf.Content;
    LBase := GetGlobalMemoryStats.CurrentBytes;
    LKey := KeyCharEvent(Ord('x'), []).Key;
    for I := 0 to kUndoSteps - 1 do
    begin
      LBuf.MoveTo(0);
      LBuf.HandleKey(LKey);
    end;
    LAfter := GetGlobalMemoryStats.CurrentBytes;
    LDelta := LAfter - LBase;
    Result := LDelta;
    WriteLn('  D7 撤销驻留: 装载后 base=', IToS(LBase div 1024), 'KiB / ',
      IToS(kUndoSteps), ' 步后 after=', IToS(LAfter div 1024), 'KiB / 增量 ',
      IToS(LDelta div 1024), 'KiB（', IToS(LDelta div kUndoSteps div 1024),
      'KiB/步；文本 ', IToS(System.Length(AText) div 1024), 'KiB）');
    { STRUCT：一次 Undo 仍还原最后一步（历史非空；帽落地也不得清空）。
      期望 = 前 (kUndoSteps-1) 步的 'x' 前缀 + 原文（独立构造，非 LPost 派生）。 }
    LBuf.Undo;
    LExpect := StringOfChar('x', kUndoSteps - 1) + LPre;
    StructCheck(LBuf.Content = LExpect,
      'D7 一次 Undo 还原最后一步（史仓非空）');
  finally
    DisableGlobalMemoryTracking;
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
  LStore: TLineStore;
  LLf: Integer;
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
    { 行数口径 = caret 模型（W2a 换）：行数 = 1 + #10 数，末行可为空尾行。
      夹具文本以 #10 收尾 ⇒ 期望行数 = 夹具行数 + 1（旧模型末换行不产空尾行，
      同一文本旧期望 = R^.Lines）。 }
    LLf := 0;
    for Round := 1 to System.Length(LSrc) do
      if LSrc[Round] = #10 then
        Inc(LLf);
    WriteLn('  夹具 #10 数 = ', IToS(LLf), '（caret 模型行数 = #10 数 + 1）');
    StructCheck(Sess.EditorFile.LineCount = LLf + 1,
      '行数 = 1 + #10 数 = ' + IToS(LLf + 1) + '（caret 模型，末行可为空尾行）');
    { 升级面在场判据 = caps 单源（与 TFile.Open 内部同一对函数，不另写第二套
      公式）：字节帽按字节，行帽按**逻辑行数**（caret 行数去掉空尾行）。
      夹具以 #10 收尾 ⇒ 行表 10001 行、逻辑 10000 行 ⇒ 10k 档仍在帽内，
      升级面在场（与 W2a 前的旧模型一致）。 }
    LExpectUpgrade := HighlightCapsOk(R^.Bytes,
      EditorLogicalLineCount(LLf + 1, EditorSourceTailEmpty(LSrc)));
    R^.UpgradeFace := Sess.EditorFile.HasUpgrade;
    if LExpectUpgrade then
      StructCheck(R^.UpgradeFace, '升级面建成（caps ∧ 语言现货）')
    else
      StructCheck(not R^.UpgradeFace,
        '超 caps → 升级面不在场（行级首屏，E1.6）');
    if not R^.UpgradeFace then
      WriteLn('    注: 本档无升级面 ⇒ 无高亮欠账（HighlightActive 恒 off），',
        '排空腿 0 拍（内容在帧内已同步落账）');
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
        R^.StaleActive := Sess.EditorHighlightActive;
        WriteLn('    [观测] 按键帧后（未 tick）: 前沿=',
          IToS(R^.StaleFrontier), ' / 欠账(HighlightActive，含内容欠账)=',
          OnOff(R^.StaleActive));
      end;
      LTicks := 0;
      { 欠账判据单源 = HighlightActive（升级面在场 ∧ 前沿未到末行）；W2a 后
        内容改动回拉前沿，故它同时是内容欠账判据（旧面 ContentDirty 已删）。 }
      while Sess.EditorHighlightActive and (LTicks < kTickGuard) do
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
    StatLine('① 逐键 apply（KeyOp→HandleKey→NoteEdited：镜像+行表拼接+失效）',
      R^.Apply);
    StatLine('② 逐键 帧（编辑面渲染：一帧一次 CursorRowCol + 视口绘制）', R^.Frame);
    StatLine('③ 逐键 排空（tick+帧 到无欠账）', R^.Settle);
    StatLine('①+②+③ 逐键 合计', R^.Total);
    WriteLn('  ③ 排空拍数(每拍一帧): p50=',
      IToS(AtPct(SortedCopy(R^.SettleTicks), 50)), ' max=',
      IToS(AtPct(SortedCopy(R^.SettleTicks), 100)));
    if R^.UpgradeFace then
      StructCheck(Sess.EditorFile.Frontier > R^.FrontierAtOpen, '泵真推进前沿');
    WriteLn('  前沿: 开面=', IToS(R^.FrontierAtOpen), ' → 末拍=',
      IToS(Sess.EditorFile.Frontier), ' / 末行(idx)=',
      IToS(Sess.EditorFile.LineCount - 1), '（caret 行数=',
      IToS(Sess.EditorFile.LineCount), '）');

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
    while Sess.EditorHighlightActive and (LTicks < kTickGuard) do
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

    { 光标末尾条带：MoveTo(末尾) → 逐键 apply/帧（core 光标查询暴露面）}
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
    while Sess.EditorHighlightActive and (LTicks < kTickGuard) do
    begin
      Lp.FireTick;
      Inc(LTicks);
      Sess.Render(LB);
    end;
    T1 := TInstant.Now;
    R^.EndDrainTicks := LTicks;
    R^.EndDrainUs := T1.DurationSince(T0).AsMicroseconds;
    WriteLn('    末尾排空: ', IToS(LTicks), ' 拍 / ', Ms(R^.EndDrainUs));

    { 分量对照（同夹具、同内容；一份行源供 D2/D3/D5/D6 复用，不写第二套行存储）}
    WriteLn('  分量（同夹具、同内容）:');
    LContent := Sess.EditorFile.EditorContent;
    LStore := TLineStore.Create;
    try
      LStore.Load(LContent);
      CompLineIndex(LContent);
      CompHighlight(LStore, CODE888_TUI_EDIT_HIGHLIGHT_SLICE);
      CompApplySpan(LStore);
      CompCoreBuffer(LContent);
      CompIncremental(LStore);
      R^.UndoResidentDelta := CompUndoResident(LContent);
      if R^.UndoResidentDelta >= 0 then
        TargetCheck(R^.UndoResidentDelta <= 2 * kUndoBudgetBytes,
          'D7 撤销驻留增量 ≤ 2×预算(' +
          IToS(2 * kUndoBudgetBytes div 1024 div 1024) + 'MiB) @' +
          IToS(R^.Lines) + ' 行')
      else
        WriteLn('  note: D7 判据未做（memtrack 不可用）');
    finally
      LStore.Free;
    end;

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
  WriteLn('D7 撤销驻留增量（', IToS(kUndoSteps), ' 步历史；P6）：');
  for SI := 0 to High(kSizes) do
  begin
    Write('  ', IToS(SizeSamples[SI].Bytes), 'B 文本 / ',
      IToS(SizeSamples[SI].Lines), ' 行: ');
    if SizeSamples[SI].UndoResidentDelta >= 0 then
      WriteLn(IToS(SizeSamples[SI].UndoResidentDelta div 1024), 'KiB')
    else
      WriteLn('n/a（memtrack 不可用）');
  end;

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
