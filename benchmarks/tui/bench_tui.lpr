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
  SysUtils,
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
  code888.tui.scrollback,
  code888.tui.scrollback.types,
  code888.tui.theme,
  code888.tui.render,
  code888.tui.statusproc,
  code888.tui.complete,
  code888.tui.slash;

var
  GPrev, GCurr: TBuffer;
  GPatches: TDiffEntries;
  GBackend: TAnsiBackend;
  GDevNull: THandle;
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

const
  BW = 120;
  BH = 40;
  COLS = 100;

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

begin
  GText := StringOfChar('a', COLS);
  GDevNull := FileCreate('/dev/null');
  if GDevNull = -1 then
    Halt(2);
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
      .Add('tui.AnsiBackend.DrawPatches.full', @BenchDrawPatchesFull)
      .Add('tui.Scrollback.viewport-100k', @BenchScrollbackViewport)
      .Add('tui.Scrollback.viewport-10k', @BenchScrollbackViewport10k)
      .Add('tui.Render.stream-append', @BenchStreamAppendRender)
      .Add('tui.Scrollback.append-throughput', @BenchAppendThroughput)
      .Add('tui.AnsiParse.throughput', @BenchAnsiParseThroughput)
      .Add('tui.AnsiParse.CSI-only', @BenchAnsiParseCSIOnly)
      .Add('tui.StatusStripEscapes.throughput', @BenchStatusStripEscapes)
      .Add('tui.ThemeValidate.throughput', @BenchThemeValidateThroughput)
      .Add('tui.Complete.path-filter-2k', @BenchCompletePathFilter);
    GResults := GSuite.Run;
    GResults := nil;
  finally
    GSbSnapshot := Default(TSessionSnapshot);
    GSbModel.Free;
    GRenderer.Free;
    GRenderBuf.Free;
    GBBuffer.Free;
    GAFrame.Free;
    GCurr.Free;
    GPrev.Free;
    GBackend.Free;
    FileClose(GDevNull);
  end;
end.
