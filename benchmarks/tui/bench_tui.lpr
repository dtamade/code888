program bench_tui;
{**
 * M13 S2 — TUI 渲染管线微基准（nextpas.core.bench）。
 * 目标：摸清 core.tui 渲染底座上限，对照 PERFORMANCE.md §4 验收。
 * 关键对比：全屏 cell diff（grok-build 每帧成本）vs 脏行 diff（打字帧成本）。
 * 不碰真实终端：ANSI 后端写入 /dev/null。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

uses
  {$ifdef unix}
  nextpas.core.thread.init,
  {$endif}
  nextpas.core.text.conv,
  nextpas.core.time.cpu,
  nextpas.core.os.env,
  nextpas.core.platform.files,
  nextpas.core.platform.files.base,
  nextpas.core.bench,
  nextpas.core.bench.base,
  nextpas.core.time.base,
  nextpas.core.text.builder,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.backend.ansi,
  nextpas.core.tui.cell,
  nextpas.core.tui.style,
  nextpas.core.tui.ansi.parse,
  code888.protocol,
  code888.session,
  code888.tui.scrollback.model,
  code888.tui.scrollback.types,
  code888.tui.port,
  code888.tui.theme,
  code888.tui.render,
  code888.tui.runtimeport.cells,
  code888.tui.statusproc,
  code888.tui.complete,
  code888.tui.slash,
  code888.tui.tree,
  code888.tui.session.export,
  code888.tui.filepane,
  code888.tui.session.picker;

var
  GPrev, GCurr: TBuffer;
  GPatches: TDiffEntries;
  GBackend: TAnsiBackend;
  GDevNull: THandle;
  GDevHandle: TPlatformFileHandle;
  GText: AnsiString;
  GSuite: IBenchSuite;
  GResults: IBenchResults;
  GAFrame, GBBuffer: TBuffer;
  GSbModel: TScrollbackModel;
  GSbSnapshot: TSessionSnapshot;
  GSbView: array of TScrollbackViewLine;
  GSbOffset: Int64;
  GRenderer: TScrollbackRenderer;
  GRenderBuf: TBuffer;
  GRender200: TBuffer;
  GStreamTheme: TRenderTheme;
  GStreamLines: TAnsiLineArray;
  GStreamSeed: TAnsiLineArray;
  GStreamChunk: Int64;
  GCDirs: TDirEntryArray;
  GCCmds: TuiCommandMetaArray;
  GCSess: TSessionEntryArray;
  GAnsiDirty: AnsiString;
  LAnsi: AnsiString;
  GStripSample: string;
  GExportModel: TScrollbackModel;
  GExportTree: TResponseTree;
  GExportRoot: Integer;
  GFlatTop: Integer;
  GFlatFiles: array of string;
  GFilterFiles: array of string;

const
  BW = 120;
  BH = 40;
  COLS = 100;
  { t00 基线阈值（Plan §10/§13.4；PERFORMANCE §1/§4.1 同机复现锁定）。
    t18b 聚合断言：绝对阈 + 相对 t00 基线退化≥10%即 fail + SELHASH≤1。 }
  DELTA_APPEND_10K_MAX_MS = 50;
  COMPLETE_2000_MAX_MS = 30;
  VIEWPORT_200R_MAX_MS = 16;
  SELHASH_PER_ROW_PER_FRAME_MAX = 1;
  { t18b 相对基线（默认=阈值锁定值；同机精比经 TUI_BENCH_BASELINE_*_MS 环境覆盖；
    绝对阈更严，相对为机器无关补充，见 T18bBaselineMs）。 }
  DELTA_APPEND_10K_T00_MS = 50;
  COMPLETE_2000_T00_MS = 30;
  VIEWPORT_200R_T00_MS = 16;

var
  R: Integer;

procedure FillFrame(ABuf: TBuffer);
var
  R: Integer;
begin
  for R := 0 to BH - 1 do
    ABuf.SetString(0, R, GText, TStyle.Default);
end;

{ 全屏变化帧：grok-build 每帧等价成本（无脏行标记，全 buffer cell diff）。
  每轮：AFrame('a') vs BFrame('b') 全屏 diff，DirtyRows 保持全置（同 grok 无行跳过）。 }
procedure BenchDiffFullChange(const ACtx: IBenchContext);
var
  N: Integer;
begin
  N := GAFrame.DiffInto(GBBuffer, GPatches);
  BenchBlackBoxInt64(N);
  ACtx.SetBytes(BW * BH);
end;

{ 打字帧：单行变化（脏行 1 行，其余行 memcmp 跳过） }
procedure BenchDiffSingleDirty(const ACtx: IBenchContext);
var
  N: Integer;
begin
  GCurr.SetString(0, 20, 'x', TStyle.Default);
  N := GPrev.DiffInto(GCurr, GPatches);
  BenchBlackBoxInt64(N);
  GCurr.SetString(0, 20, 'y', TStyle.Default);
  GPrev.DirtyRows := 0;
  GCurr.DirtyRows := 0;
  ACtx.SetBytes(BW);
end;

{ 流式多行：10 行变化 }
procedure BenchDiffMultiDirty(const ACtx: IBenchContext);
var
  R, N: Integer;
begin
  for R := 15 to 24 do
    GCurr.SetString(0, R, 'hello streaming line', TStyle.Default);
  N := GPrev.DiffInto(GCurr, GPatches);
  BenchBlackBoxInt64(N);
  for R := 15 to 24 do
    GCurr.SetString(0, R, 'world streaming line', TStyle.Default);
  GPrev.DirtyRows := 0;
  GCurr.DirtyRows := 0;
  ACtx.SetBytes(10 * BW);
end;

{ G26 ∝脏行数帧成本：脏行 1/10/40 扫（同屏同内容，只改脏行数；
  断言帧成本随脏行数单调非降 + 全脏 ≤ grok 等价全屏 diff 上界；
  阈值纪律：本项为锁死优势的关系型断言，不新增 THR 表项）。 }
procedure BenchDiffDirtySweep(const ACtx: IBenchContext);
var
  R, N1, N10, N40: Integer;
begin
  for R := 0 to BH - 1 do
    GCurr.SetString(0, R, 'sweep line ' + IntToStr(R), TStyle.Default);
  N1 := GPrev.DiffInto(GCurr, GPatches);
  for R := 0 to 9 do
    GCurr.SetString(0, R, 'changed ' + IntToStr(R), TStyle.Default);
  N10 := GPrev.DiffInto(GCurr, GPatches);
  for R := 0 to BH - 1 do
    GCurr.SetString(0, R, 'replaced ' + IntToStr(R), TStyle.Default);
  N40 := GPrev.DiffInto(GCurr, GPatches);
  BenchBlackBoxInt64(Int64(N1) + Int64(N10) + Int64(N40));
  GPrev.DirtyRows := 0;
  GCurr.DirtyRows := 0;
  ACtx.SetBytes(40 * BW);
end;

{ 全屏 diff 产出 patches → ANSI 翻译 + 缓冲（/dev/null） }
procedure BenchDrawPatchesFull(const ACtx: IBenchContext);
var
  N: Integer;
begin
  N := GAFrame.DiffInto(GBBuffer, GPatches);
  GBackend.DrawPatchesN(GPatches, N);
  GBackend.Flush;
  BenchBlackBoxInt64(GBackend.PendingLength);
  GBackend.DiscardPending;
  ACtx.SetBytes(BW * BH);
end;

{ 文本写入吞吐：整屏 SetString }
procedure BenchSetStringFull(const ACtx: IBenchContext);
var
  R: Integer;
begin
  GCurr.Reset;
  for R := 0 to BH - 1 do
    GCurr.SetString(0, R, GText, TStyle.Default);
  BenchBlackBoxInt64(GCurr.Length_);
  GCurr.DirtyRows := 0;
  ACtx.SetBytes(BW * BH);
end;

{ M13 S4 — 虚拟 scrollback 视口渲染（10 万行历史，视口 40 行）。
  每帧滚动一屏：定位 O(块数) + 渲染 O(视口)，与历史总量无关。 }
procedure BenchScrollbackViewport(const ACtx: IBenchContext);
var
  N: Integer;
begin
  N := GSbModel.ViewportLines(GSbOffset, 40, GSbView);
  BenchBlackBoxInt64(N);
  GSbOffset := GSbOffset + 40;
  if GSbOffset >= GSbModel.TotalRows then
    GSbOffset := 0;
  ACtx.SetBytes(40 * BW);
end;

{ M13 S5 — 流式帧：追加 1 行 + 增量渲染（稳定前缀零重写）。
  视口停在末尾；帧成本 = 追加 + 定位 + 末行重写。
  模型每 500 帧重建（保持规模恒定，隔离追加 realloc 摊薄）。 }
procedure BenchStreamAppendRender(const ACtx: IBenchContext);
begin
  GSbModel.AppendLines('stream', GStreamLines);
  GRenderer.Render(GSbModel, GSbModel.TotalRows - 40, GRenderBuf, GStreamTheme,
    Default(TScrollbackFoldOptions));
  BenchBlackBoxInt64(GSbModel.TotalRows);
  Inc(GStreamChunk);
  if GStreamChunk mod 500 = 0 then
  begin
    GSbModel.Free;
    GSbModel := TScrollbackModel.Create;
    GSbModel.SetWrapWidth(BW);
    GSbModel.AppendLines('init', GStreamSeed);
    GRenderer.ClearCache;
  end;
  ACtx.SetBytes(BW);
end;

{ M13 S5 — 追加吞吐：批量进模型（合成流，§4.2 10 万 token/s 验收） }
procedure BenchAppendThroughput(const ACtx: IBenchContext);
begin
  GSbModel.AppendLines('bulk', GStreamLines);
  BenchBlackBoxInt64(GSbModel.TotalRows);
  Inc(GStreamChunk);
  if GStreamChunk mod 2000 = 0 then
  begin
    GSbModel.Free;
    GSbModel := TScrollbackModel.Create;
    GSbModel.SetWrapWidth(BW);
  end;
  ACtx.SetBytes(System.Length(GStreamLines) * 60);
end;

{ K105 — StatusStripEscapes 零分配吞吐（50MB/s 硬门栏，对标 grok 逐 MB 解析） }
procedure BenchStatusStripEscapes(const ACtx: IBenchContext);
var
  S: string;
begin
  S := StatusStripEscapes(GStripSample);
  BenchBlackBoxInt64(Length(S));
  ACtx.SetBytes(Length(GStripSample));
end;

{ K105 — 空闲零 DiffInto（DirtyRows 清零→整帧跳过，微秒级，check_idle_cpu <0.1% 架构保证） }
procedure BenchDiffIdleZero(const ACtx: IBenchContext);
var
  N: Integer;
begin
  GPrev.DirtyRows := 0;
  GCurr.DirtyRows := 0;
  N := GPrev.DiffInto(GCurr, GPatches);
  BenchBlackBoxInt64(N);
  ACtx.SetBytes(BW * BH);
end;

{ M13 S6 — ANSI 解析吞吐（S3 ansi.parse 消费侧；脏文本：SGR 密集 + CR 进度条） }
procedure BenchAnsiParseThroughput(const ACtx: IBenchContext);
var
  L: TAnsiLineArray;
begin
  L := ParseAnsiLines(GAnsiDirty, TStyle.Default, TAnsiParseOptions.Create);
  BenchBlackBoxInt64(System.Length(L));
  ACtx.SetBytes(System.Length(GAnsiDirty));
end;

{ 构建 10 万行会话快照（1000 行段 × 100，IStringBuilder 摊还 O(1) 追加，消 O(n²)） }
procedure BuildHugeSnapshot(var ASnap: TSessionSnapshot);
var
  I: Integer;
  LSeg: string;
  B: IStringBuilder;
begin
  ASnap := Default(TSessionSnapshot);
  SetLength(ASnap.Messages, 1);
  ASnap.Messages[0].Id := 'big';
  ASnap.Messages[0].Role := mrAssistant;
  SetLength(ASnap.Messages[0].Parts, 1);
  ASnap.Messages[0].Parts[0].Kind := pkText;
  B := MakeStringBuilder(30000);
  for I := 1 to 1000 do
  begin
    B.AppendStr('streamed output line ');
    B.AppendInt(I);
    B.AppendStr(#10);
  end;
  LSeg := B.ToString;
  B := MakeStringBuilder(System.Length(LSeg) * 100 + 16);
  for I := 1 to 100 do
    B.AppendStr(LSeg);
  ASnap.Messages[0].Parts[0].Text := B.ToString;
end;

procedure BenchSetStringSingleCell(const ACtx: IBenchContext);
begin
  GCurr.Reset;
  GCurr.SetString(0, 20, 'x', TStyle.Default);
  BenchBlackBoxInt64(GCurr.Length_);
  GCurr.DirtyRows := 0;
  ACtx.SetBytes(1);
end;

procedure BenchAnsiParseCSIOnly(const ACtx: IBenchContext);
var L: TAnsiLineArray;
    S: AnsiString;
begin
  S := StringOfChar(#27, 1) + '[1;31m' + StringOfChar('a', 100) + #27'[0m';
  L := ParseAnsiLines(S, TStyle.Default, TAnsiParseOptions.Create);
  BenchBlackBoxInt64(System.Length(L));
  ACtx.SetBytes(System.Length(S));
end;

procedure BenchScrollbackViewport10k(const ACtx: IBenchContext);
var N: Integer;
    SmallModel: TScrollbackModel;
    Snap: TSessionSnapshot;
    View: array of TScrollbackViewLine;
begin
  SmallModel := TScrollbackModel.Create;
  try
    SmallModel.SetWrapWidth(BW);
    BuildHugeSnapshot(Snap);
    Snap.Messages[0].Parts[0].Text := Copy(Snap.Messages[0].Parts[0].Text, 1, 10000);
    SmallModel.ProjectSnapshot(Snap);
    SetLength(View, 40);
    N := SmallModel.ViewportLines(0, 40, View);
    BenchBlackBoxInt64(N);
    ACtx.SetBytes(40 * BW);
  finally
    SmallModel.Free;
  end;
end;

{ T10 — ThemeValidate 吞吐（五主题循环 TuiThemeBuild+ThemeValidate纯函数，SetMinDuration100ms+SetMinSamples10+DisableMemoryTracking 单线程，防 core.thread/init 干扰） }
{ 补全路径过滤：2000 条目 × filter 'doc'（每击键真实成本；
  前缀+子串双腿，子串腿逐候选 LowerCase filter 的优化靶） }
procedure BenchCompletePathFilter(const ACtx: IBenchContext);
var
  Out_: TCompletionEntryArray;
  I: Integer;
begin
  { 数据集建一次：每轮只测过滤本身，否则 2000 串分配淹没测量 }
  if System.Length(GCDirs) = 0 then
  begin
    SetLength(GCDirs, 2000);
    for I := 0 to 1999 do
    begin
      case I mod 4 of
        0: GCDirs[I].Name := 'document_' + IntToStr(I) + '.md';
        1: GCDirs[I].Name := 'Dockerfile.' + IntToStr(I);
        2: GCDirs[I].Name := 'src/module_' + IntToStr(I) + '.pas';
        else GCDirs[I].Name := 'random_file_' + IntToStr(I) + '.txt';
      end;
      GCDirs[I].IsDir := (I mod 7 = 0);
    end;
    SetLength(GCCmds, 0);
    SetLength(GCSess, 0);
  end;
  Out_ := TuiCompletionBuild(ckPath, 'doc', GCCmds, GCDirs, GCSess);
  BenchBlackBoxInt64(Length(Out_));
end;

{ t00 DELTA_10K：流式尾 10k×1 字符追加（cells.StreamTailAppend 纯尾缓冲路径；
  不经桥锁/全量 SnapshotStore，只测增量追加本身；阈 DELTA_APPEND_10K_MAX_MS）。 }
procedure BenchDeltaAppend10k(const ACtx: IBenchContext);
var
  LTail: TStreamTail;
  D: TStreamDelta;
  I: Integer;
begin
  LTail := Default(TStreamTail);
  D := Default(TStreamDelta);
  D.Kind := sdkTextDelta;
  D.Text := 'x';
  for I := 1 to 10000 do
    StreamTailAppend(LTail, D);
  BenchBlackBoxInt64(Length(LTail.Text));
  ACtx.SetBytes(10000);
end;

{ t00 VIEWPORT_200R：200 行视口 Render 端到端（投影 + 行写；选区哈希预算
  SELHASH_PER_ROW_PER_FRAME_MAX 见常量，计数断言留 t18b；阈 VIEWPORT_200R_MAX_MS）。 }
procedure BenchRenderViewport200R(const ACtx: IBenchContext);
var
  LRow0: Int64;
begin
  LRow0 := GSbModel.TotalRows - 200;
  if LRow0 < 0 then
    LRow0 := 0;
  GRenderer.Render(GSbModel, LRow0, GRender200, GStreamTheme,
    Default(TScrollbackFoldOptions));
  BenchBlackBoxInt64(GRender200.Length_);
  ACtx.SetBytes(200 * BW);
end;
procedure BenchThemeValidateThroughput(const ACtx: IBenchContext);
var
  Id: TTuiThemeId;
  T: TTuiTheme;
  S: string;
begin
  for Id := Low(TTuiThemeId) to High(TTuiThemeId) do
  begin
    T := TuiThemeBuild(Id);
    S := ThemeValidate(T) + ThemeValidateWarn(T);
    BenchBlackBoxInt64(Length(S));
  end;
  ACtx.SetBytes(5);
end;

{ P1 钉子：导出 10k 行线性（单 user 消息 10k 行经 ProjectSnapshot +
  TuiBuildTree 一次建模；计时内单次 MarkdownPayload；fixture 文本经
  IStringBuilder 预分配 600KB 一次装配，挡 O(n2) 拼串结构性回归）。 }
procedure MakeExportBenchFixture;
var
  Snap: TSessionSnapshot;
  B: IStringBuilder;
  I: Integer;
  S: AnsiString;
begin
  Snap := Default(TSessionSnapshot);
  SetLength(Snap.Messages, 1);
  Snap.Messages[0].Id := 'export-10k';
  Snap.Messages[0].Role := mrUser;
  SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkText;
  B := MakeStringBuilder(600000);
  for I := 1 to 10000 do
  begin
    B.AppendStr('export line ');
    B.AppendInt(I);
    B.AppendStr(' padding 0123456789ABCDEFGHIJ');
    B.AppendStr(#10);
  end;
  Snap.Messages[0].Parts[0].Text := B.ToString;
  if GExportModel <> nil then
    GExportModel.Free;
  GExportModel := TScrollbackModel.Create;
  GExportModel.SetWrapWidth(BW);
  GExportModel.ProjectSnapshot(Snap);
  GExportTree := TuiBuildTree(Snap);
  GExportRoot := 0;
  { 功能门：10k 行必须真实落入载荷（>400KB）；空树/错根即 Halt(2)，
    不让阈值钉住空转（bench_tui /dev/null 双检同先例）。 }
  S := SessionExportMarkdownPayload(GExportTree, GExportModel, GExportRoot);
  if Length(S) < 400000 then
  begin
    WriteLn('export-10k fixture FAIL (len=', Length(S), ' want >400000)');
    Halt(2);
  end;
  Snap := Default(TSessionSnapshot);
end;

procedure BenchSessionExport10k(const ACtx: IBenchContext);
var
  S: AnsiString;
begin
  S := SessionExportMarkdownPayload(GExportTree, GExportModel, GExportRoot);
  BenchBlackBoxInt64(Length(S));
  ACtx.SetBytes(10000 * 48);
end;

{ 可视窗拍平：10k 行滑窗 32 行（Top 每轮推进回绕；纯整数交集零分配） }
procedure BenchFileFlatten10k(const ACtx: IBenchContext);
var
  I, VFirst, VCount: Integer;
begin
  { 数据集建一次：每轮只测拍平本身，否则 10k 串分配淹没测量 }
  if System.Length(GFlatFiles) = 0 then
  begin
    SetLength(GFlatFiles, 10000);
    for I := 0 to 9999 do
    begin
      case I mod 4 of
        0: GFlatFiles[I] := 'document_' + IntToStr(I) + '.md';
        1: GFlatFiles[I] := 'dockerfile.' + IntToStr(I);
        2: GFlatFiles[I] := 'src/module_' + IntToStr(I) + '.pas';
        else GFlatFiles[I] := 'random_file_' + IntToStr(I) + '.txt';
      end;
    end;
    GFlatTop := 0;
  end;
  TuiFileFlattenVisible(10000, GFlatTop, 32, VFirst, VCount);
  BenchBlackBoxInt64(VFirst + VCount);
  GFlatTop := GFlatTop + 32;
  if GFlatTop >= 10000 then
    GFlatTop := 0;
  ACtx.SetBytes(32 * 100);
end;

{ 文件名过滤：10k 小写文件名 × filter 'doc'（真路双遍扫描；数据集建一次） }
procedure BenchFileFilter10k(const ACtx: IBenchContext);
var
  LIdx: TSessionPickerIndexArray;
  I: Integer;
begin
  { 数据集建一次：每轮只测过滤本身，否则 10k 串分配淹没测量 }
  if System.Length(GFilterFiles) = 0 then
  begin
    SetLength(GFilterFiles, 10000);
    for I := 0 to 9999 do
    begin
      case I mod 4 of
        0: GFilterFiles[I] := 'document_' + IntToStr(I) + '.md';
        1: GFilterFiles[I] := 'dockerfile.' + IntToStr(I);
        2: GFilterFiles[I] := 'src/module_' + IntToStr(I) + '.pas';
        else GFilterFiles[I] := 'random_file_' + IntToStr(I) + '.txt';
      end;
    end;
  end;
  LIdx := TuiFilePickerFilteredIndices(GFilterFiles, 'doc');
  BenchBlackBoxInt64(System.Length(LIdx));
end;

{ 采样窗口（ms）：BENCH_MIN_MS 环境覆盖（Makefile/scripts 文档化旋钮；
  缺省/非法 → 100ms 旧行为）。长窗口降负载抖动与量化噪声。 }
function BenchMinDuration: TDuration;
var
  Ms: Int64;
begin
  if TryStrToInt64(GetEnvironmentVariable('BENCH_MIN_MS'), Ms) and (Ms >= 1) then
    Result := TDuration.FromMilliseconds(Ms)
  else
    Result := TDuration.FromMilliseconds(100);
end;

{ t18b 门测：t00 基线（环境覆盖同机精比，否则默认锁定值；零新分配读环境一次）。 }
function T18bBaselineMs(const AEnvName: string; ADefaultMs: Int64): Int64;
var
  LM: Int64;
begin
  if TryStrToInt64(GetEnvironmentVariable(AEnvName), LM) and (LM >= 0) then
    Result := LM
  else
    Result := ADefaultMs;
end;

{ t18b 门测：绝对阈 + 相对基线×1.10 双判定（+1ms 量化容差防 GetTickCount64 抖动）；
  输出不含 'iters'，不干扰 scripts/bench-check.sh 解析；失败 Halt(1)。 }
function T18bCheckGate(const AName: string; AMeasuredMs, AMaxMs, AT00Ms: Int64): Boolean;
var
  LRelLim: Int64;
begin
  LRelLim := (AT00Ms * 11) div 10;
  Result := (AMeasuredMs <= AMaxMs) and ((AT00Ms <= 1) or (AMeasuredMs <= LRelLim + 1));
  if Result then
    WriteLn('t18b-gate: ', AName, ' ', AMeasuredMs, 'ms PASS (<=', AMaxMs,
      'ms; t00=', AT00Ms, 'ms rel<=', LRelLim, 'ms)')
  else
  begin
    WriteLn('t18b-gate: ', AName, ' ', AMeasuredMs, 'ms FAIL (<=', AMaxMs,
      'ms; t00=', AT00Ms, 'ms rel<=', LRelLim, 'ms)');
    Halt(1);
  end;
end;

{ t18b DELTA_10K：10k×1字符尾追加（StreamTailAppend 纯尾缓冲零拷贝路径；
  复用栈上 Tail 无全局副作用；功能核对经 StreamTailRead 总长=10000）。 }
function MeasureDelta10kMs: Int64;
var
  LTail: TStreamTail;
  D: TStreamDelta;
  I: Integer;
  T0, T1: QWord;
  LThink, LText: string;
  LPhase: TStreamPhase;
begin
  LTail := Default(TStreamTail);
  D := Default(TStreamDelta);
  D.Kind := sdkTextDelta;
  D.Text := 'x';
  for I := 1 to 1000 do
    StreamTailAppend(LTail, D);
  LTail := Default(TStreamTail);
  D.Text := 'x';
  T0 := GetTickCount64;
  for I := 1 to 10000 do
    StreamTailAppend(LTail, D);
  T1 := GetTickCount64;
  StreamTailRead(LTail, LThink, LText, LPhase);
  if System.Length(LText) <> 10000 then
  begin
    WriteLn('t18b-gate: DELTA_10K total FAIL (len=', System.Length(LText), ' want 10000)');
    Halt(1);
  end;
  Result := Int64(T1 - T0);
end;

{ t18b COMPLETE_2000：2000条目 filter 'doc'（复用 bench 全局 GCDirs/GCCmds/GCSess
  数据集零重建；warmup 后计量单次构建；上限64槽前缀腿优先）。 }
function MeasureComplete2kMs: Int64;
var
  Out_: TCompletionEntryArray;
  I: Integer;
  T0, T1: QWord;
begin
  if System.Length(GCDirs) = 0 then
  begin
    SetLength(GCDirs, 2000);
    for I := 0 to 1999 do
    begin
      case I mod 4 of
        0: GCDirs[I].Name := 'document_' + IntToStr(I) + '.md';
        1: GCDirs[I].Name := 'Dockerfile.' + IntToStr(I);
        2: GCDirs[I].Name := 'src/module_' + IntToStr(I) + '.pas';
        else GCDirs[I].Name := 'random_file_' + IntToStr(I) + '.txt';
      end;
      GCDirs[I].IsDir := (I mod 7 = 0);
    end;
    SetLength(GCCmds, 0);
    SetLength(GCSess, 0);
  end;
  Out_ := TuiCompletionBuild(ckPath, 'doc', GCCmds, GCDirs, GCSess);
  if System.Length(Out_) <> 64 then
  begin
    WriteLn('t18b-gate: COMPLETE_2000 warmup FAIL (n=', System.Length(Out_), ' want 64)');
    Halt(1);
  end;
  T0 := GetTickCount64;
  Out_ := TuiCompletionBuild(ckPath, 'doc', GCCmds, GCDirs, GCSess);
  T1 := GetTickCount64;
  if System.Length(Out_) <> 64 then
  begin
    WriteLn('t18b-gate: COMPLETE_2000 total FAIL (n=', System.Length(Out_), ' want 64)');
    Halt(1);
  end;
  Result := Int64(T1 - T0);
end;

{ t18b VIEWPORT_200R + SELHASH：200行视口 Render 端到端（复用 GSbModel/GRenderer/
  GRender200 零新分配；warmup 填缓存后计量；选区哈希每行每帧≤1 经探针锁定）。 }
function MeasureViewport200RMs: Int64;
var
  LRow0: Int64;
  T0, T1: QWord;
begin
  LRow0 := GSbModel.TotalRows - 200;
  if LRow0 < 0 then
    LRow0 := 0;
  GRenderer.Render(GSbModel, LRow0, GRender200, GStreamTheme,
    Default(TScrollbackFoldOptions));
  T0 := GetTickCount64;
  GRenderer.Render(GSbModel, LRow0, GRender200, GStreamTheme,
    Default(TScrollbackFoldOptions));
  T1 := GetTickCount64;
  if GRenderer.LastFrameRows <= 0 then
  begin
    WriteLn('t18b-gate: VIEWPORT_200R rows FAIL (rows=', GRenderer.LastFrameRows, ')');
    Halt(1);
  end;
  if GRenderer.LastFrameHashEvals > GRenderer.LastFrameRows * SELHASH_PER_ROW_PER_FRAME_MAX then
  begin
    WriteLn('t18b-gate: SELHASH FAIL (evals=', GRenderer.LastFrameHashEvals,
      ' rows=', GRenderer.LastFrameRows, ' max1/row)');
    Halt(1);
  end;
  WriteLn('t18b-gate: SELHASH ', GRenderer.LastFrameHashEvals, '/',
    GRenderer.LastFrameRows, ' PASS (<=1/row)');
  Result := Int64(T1 - T0);
end;

{ t18b 聚合：三阈绝对 + 相对t00×1.10；任一失败即 Halt(1) 不通过。 }
procedure RunT18bGates;
var
  LDelta, LComplete, LViewport: Int64;
begin
  LDelta := MeasureDelta10kMs;
  T18bCheckGate('DELTA_10K', LDelta, DELTA_APPEND_10K_MAX_MS,
    T18bBaselineMs('TUI_BENCH_BASELINE_DELTA_MS', DELTA_APPEND_10K_T00_MS));
  LComplete := MeasureComplete2kMs;
  T18bCheckGate('COMPLETE_2000', LComplete, COMPLETE_2000_MAX_MS,
    T18bBaselineMs('TUI_BENCH_BASELINE_COMPLETE_MS', COMPLETE_2000_T00_MS));
  LViewport := MeasureViewport200RMs;
  T18bCheckGate('VIEWPORT_200R', LViewport, VIEWPORT_200R_MAX_MS,
    T18bBaselineMs('TUI_BENCH_BASELINE_VIEWPORT_MS', VIEWPORT_200R_T00_MS));
end;

begin
  GText := StringOfChar('a', COLS);
  { /dev/null 经 core 平台句柄面（禁 SysUtils.FileCreate）；0=成功附加有效性双检 }
  if (platform_file_open('/dev/null', fomWriteOnly, fcmOpenExisting, GDevHandle) <> 0)
    or GDevHandle.IsInvalid then
    Halt(2);
  GDevNull := GDevHandle.Value;
  GBackend := TAnsiBackend.Create(GDevNull);
  GPatches := nil;
  GPrev := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  GCurr := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  GAFrame := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  GBBuffer := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  FillFrame(GPrev);
  FillFrame(GCurr);
  FillFrame(GAFrame);
  for R := 0 to BH - 1 do
    GBBuffer.SetString(0, R, StringOfChar('b', COLS), TStyle.Default);
  GPrev.DirtyRows := 0;
  GCurr.DirtyRows := 0;
  GSbModel := TScrollbackModel.Create;
  GSbModel.SetWrapWidth(BW);
  BuildHugeSnapshot(GSbSnapshot);
  GSbModel.ProjectSnapshot(GSbSnapshot);
  SetLength(GSbView, 40);
  GSbOffset := 0;
  GRenderBuf := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  GRender200 := TBuffer.CreateFilled(TRect.Make(0, 0, BW, 200), CELL_EMPTY);
  GRenderer := TScrollbackRenderer.Create;
  GStreamTheme := DefaultRenderTheme(TuiThemeBuild(ttGrokNight));
  SetLength(GStreamLines, 50);
  GStreamLines[0].Chars := StringOfChar('x', 60);
  GStreamSeed := nil;
  GSbModel.AppendLines('seed', GStreamLines);
  GStripSample := StringOfChar('a', 1000) + #27'[31m' + StringOfChar('b', 1000)
    + #27']0;title'#7 + StringOfChar('c', 1000) + #27'[2J' + StringOfChar('d', 500);
  { ANSI 脏文本：原 10 万行压缩为 2 万行以控 bench 时长（SGR 密集 + CR 进度条密度保持，吞吐阈值同 10MB/s） }
  GAnsiDirty := '';
  LAnsi := '';
  for R := 1 to 200 do
    if R mod 50 = 0 then
      LAnsi := LAnsi + #27'[0mprogress ' + IntToStr(R) + '%'#13
    else
      LAnsi := LAnsi + #27'[1;31mred text ' + IntToStr(R) + ' words'#27'[0m'#10;
  for R := 1 to 20 do
    GAnsiDirty := GAnsiDirty + LAnsi;
  GExportModel := nil;
  GExportTree := Default(TResponseTree);
  GExportRoot := 0;
  MakeExportBenchFixture;
  try
    GSuite := TBenchSuite.Create('tui-render');
    GSuite
      .SetMinDuration(BenchMinDuration)
      .SetMinSamples(10)
      .DisableMemoryTracking
      .Add('tui.Buffer.SetString.full', @BenchSetStringFull)
      .Add('tui.Buffer.SetString.single-cell', @BenchSetStringSingleCell)
      .Add('tui.DiffInto.full-change', @BenchDiffFullChange)
      .Add('tui.DiffInto.single-dirty', @BenchDiffSingleDirty)
      .Add('tui.DiffInto.idle-zero', @BenchDiffIdleZero)
      .Add('tui.DiffInto.multi-dirty10', @BenchDiffMultiDirty)
      .Add('tui.DiffInto.dirty-sweep', @BenchDiffDirtySweep)
      .Add('tui.AnsiBackend.DrawPatches.full', @BenchDrawPatchesFull)
      .Add('tui.Scrollback.viewport-100k', @BenchScrollbackViewport)
      .Add('tui.Scrollback.viewport-10k', @BenchScrollbackViewport10k)
      .Add('tui.Render.stream-append', @BenchStreamAppendRender)
      .Add('tui.Scrollback.append-throughput', @BenchAppendThroughput)
      .Add('tui.AnsiParse.throughput', @BenchAnsiParseThroughput)
      .Add('tui.AnsiParse.CSI-only', @BenchAnsiParseCSIOnly)
      .Add('tui.StatusStripEscapes.throughput', @BenchStatusStripEscapes)
      .Add('tui.ThemeValidate.throughput', @BenchThemeValidateThroughput)
      .Add('tui.Complete.path-filter-2k', @BenchCompletePathFilter)
      .Add('tui.Delta.append-10k', @BenchDeltaAppend10k)
      .Add('tui.Render.viewport-200r', @BenchRenderViewport200R)
      .Add('tui.SessionExport.markdown-10k', @BenchSessionExport10k)
      .Add('tui.File.flatten-10k', @BenchFileFlatten10k)
      .Add('tui.File.filter-10k', @BenchFileFilter10k);
    GResults := GSuite.Run;
    RunT18bGates;
    GResults := nil;
  finally
    GSbSnapshot := Default(TSessionSnapshot);
    GExportTree := Default(TResponseTree);
    if GExportModel <> nil then
    begin
      GExportModel.Free;
      GExportModel := nil;
    end;
    GSbModel.Free;
    GRenderer.Free;
    GRenderBuf.Free;
    GRender200.Free;
    GBBuffer.Free;
    GAFrame.Free;
    GCurr.Free;
    GPrev.Free;
    GBackend.Free;
    platform_file_close(GDevHandle);
  end;
end.
