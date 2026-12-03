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
  nextpas.core.text.utf8,
  nextpas.core.time.cpu,
  nextpas.core.os.env,
  nextpas.core.platform.files,
  nextpas.core.platform.files.base,
  nextpas.core.fs,
  nextpas.core.bench,
  nextpas.core.bench.base,
  nextpas.core.time.base,
  nextpas.core.text.builder,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.backend.ansi,
  nextpas.core.tui.cell,
  nextpas.core.tui.event,
  nextpas.core.tui.style,
  nextpas.core.tui.ansi.parse,
  nextpas.core.tui.widget.input_editor,
  code888.protocol,
  code888.session,
  code888.session.core,
  code888.tui.session,
  code888.tui.scrollback.model,
  code888.tui.scrollback.types,
  code888.tui.port,
  code888.tui.app,
  code888.tui.loop,
  code888.tui.theme,
  code888.tui.render,
  code888.tui.runtimeport.cells,
  code888.tui.statusproc,
  code888.tui.complete,
  code888.tui.slash,
  code888.tui.tree,
  code888.tui.layout,
  code888.session.export,
  code888.tui.session.export,
  code888.tui.session.nodemodal,
  code888.tui.syntax,
  code888.tui.editor.doc,
  code888.tui.editor,
  code888.tui.editor.highlight,
  code888.tui.session.editor,
  tuitest.fakeport;

type
  { E-EDITOR3 T4：编辑页 bench 装配腿（同 probes/e3t3_rowrender_probe.lpr 的
    TPerfLoop——只开 OnTick 可见性，泵走真 OnTick，不重实现分派）。 }
  TBenchLoop = class(TuiAppLoop)
  public
    procedure FireTick;
  end;

  { 行提供者（E-EDITOR E-T7 高亮升级用例）：行文本存本类，供高亮面按行取指针 }
  TBenchLineSource = class
  private
    FLines: array of string;
  public
    constructor Create(const ALines: array of string);
    function LineCount: Integer;
    procedure GetLine(LineIndex: Integer; out P: PAnsiChar; out Len: Integer);
  end;

var
  GPrev, GCurr: TBuffer;
  GPatches: TDiffEntries;
  GBackend: TAnsiBackend;
  GDevNull: THandle;
  GDevHandle: TPlatformFileHandle;
  GText: AnsiString;
  GSuite: IBenchSuite;
  GFilter: string;
  GResults: IBenchResults;
  GAFrame, GBBuffer: TBuffer;
  GSbModel: TScrollbackModel;
  GSbSnapshot: TSessionSnapshot;
  GSbView: array of TScrollbackViewLine;
  GSbOffset: Int64;
  { T-17 三档帧解耦（T-43 前置度量）：10k/100k/1M 历史尾视口 Render。
    100k 复用 GSbModel；10k/1M 在 init 段一次构建，避免把模型构建计入帧成本。 }
  GFrame10k, GFrame100k, GFrame1m: TScrollbackModel;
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
  { FH-G bench 夹具家目录（init 段一次建成真会话落盘，finalize 清理；
    独立 GetTempDir 子目录，不碰生产 ~/.code888）。 }
  GForkHome: string;
  GForkWKey: string;
  GForkLines: TStringArray;
  GIdxHome99: string;
  GIdxKey99: string;
  GIdxHome101: string;
  GIdxKey101: string;
  { E-EDITOR3 T4：编辑页 bench 装配（244KB / 963KB 两档各一套真会话；
    夹具 build/fixtures/e3-*.txt 由 Makefile bench-fixtures 目标生成）。 }
  GEditSess244: TuiSession;
  GEditSess963: TuiSession;
  GEditBuf244: TBuffer;
  GEditBuf963: TBuffer;
  GEditLoop244: TBenchLoop;
  GEditLoop963: TBenchLoop;
  GEditFake244: TFakeRuntimePort;
  GEditFake963: TFakeRuntimePort;
  GTypePending: Boolean;
  { T1.3：新增行的持久面（Open/建面在计时窗外；回调只做被测工作）。 }
  GEditApplyF: TEditorFile;
  GEdit1mF: TEditorFile;
  GCjkPage: TEditorPageCtl;
  GCjkBuf: TBuffer;
  GCjkLay: TTuiLayout;
  GCjkBytes: Int64;
  GEmojiPage: TEditorPageCtl;
  GEmojiBuf: TBuffer;
  GEmojiLay: TTuiLayout;
  GEmojiBytes: Int64;
  GCompPage: TEditorPageCtl;
  GCompBuf: TBuffer;
  GCompLay: TTuiLayout;
  GThemePage: TEditorPageCtl;
  GThemeBuf: TBuffer;
  GThemeLay: TTuiLayout;
  GThemeIdx: Integer;

const
  BW = 120;
  BH = 40;
  COLS = 100;
  { t18b 绝对阈（T-17 重标定，2026-10-27 本机）：实测总耗时 ×2.0–2.5，
    口径见 docs/tui/PERFORMANCE.md §4.1b。测量已改 ns 分辨率 + best-of-5，
    旧 GetTickCount64 ms 量化（0ms 永远通过）已移除。 }
  DELTA_APPEND_10K_MAX_NS = 210000;        { 10k 追加；t18b best-of-5 两轮 70955~96378ns，取中位 ×2.5 }
  COMPLETE_2000_MAX_NS = 9600;             { 2000 条目过滤单次；两轮 3300~4374ns，取中位 ×2.5 }
  VIEWPORT_200R_MAX_NS = 400000;           { 200 行 Render 单次；实测 159369ns → ×2.51 }
  SELHASH_PER_ROW_PER_FRAME_MAX = 1;
  { t18b 相对基线（默认=阈值锁定值；同机精比经 TUI_BENCH_BASELINE_*_NS 环境覆盖；
    绝对阈更严，相对为机器无关补充，见 T18bBaselineNs）。 }
  DELTA_APPEND_10K_T00_NS = 500000;
  COMPLETE_2000_T00_NS = 10000;
  VIEWPORT_200R_T00_NS = 500000;
  { E-T5 Editor 三门（只增；旧四门零改）：1KB 编辑应用 ×100 / 1KB 撤销对 ×200 /
    200 行升级重分词。阈 = 实测 ×2.0–2.2（T-17），相对 t00 同值。 }
  { R948 / T-17 重标定：core T2.4 把 input_editor 迁到 text.buffer AVL rope
    后，TTextBuffer.Edit 的通用路径按 TEXT_BUFFER_REBUILD_BYTES=8192 扩窗，
    1KB/64 行小文档的单字符编辑会整篇 RangeText×2 + FreeTree + BuildLeaves
    重打包（分段插桩实测 bufedit=908191ns/100 键，占 99%；slice/tx/trim 均
    可忽略）。旧 350000ns 是快照模型时代基线 135290ns×2.59，架构迁移后
    已不适用。新基线 = 3 次隔离重编重跑中位 1014444ns（944089/1014444/
    1052187），×2.5 = 2536110 → 取 2540000。生成器 gen-bench-thresholds.sh
    只覆盖 BENCHSTAT 表、不覆盖 t18b 常量门，故附实测原始值而非生成器输出。
    其余 editor 三门（UNDO/HL）与 t18b 四门零改、仍全 PASS。 }
  EDITOR_EDIT_APPLY_MAX_NS = 2540000;
  EDITOR_UNDO_PUSH_MAX_NS = 10000000;      { R948：同 R948 rope 架构重标定；6 次实测 3694133..4519540ns 中位≈4.0ms ×2.5 }
  EDITOR_HL_UPGRADE_MAX_NS = 150000;       { 实测 59403ns → ×2.53 }
  EDITOR_EDIT_APPLY_T00_NS = 2540000;  { R948：与 MAX_NS 同口径重标定，相对限 2844000ns }
  EDITOR_UNDO_PUSH_T00_NS = 10000000;     { R948：与 MAX_NS 同口径，相对限 11050000ns }
  EDITOR_HL_UPGRADE_T00_NS = 200000;
  { E-EDITOR3 T4（W2b）编辑页三门（只增；旧门零改）：244KB 整帧 ×8 /
    963KB 整帧 ×8 / 键→帧 ×8。阈 = 每次取样合计 ns，本机实测中位 ×2.0
    （T-17 R 门），相对 t00 同值；三条 TUI_BENCH_BASELINE_EDITOR_*_NS
    环境变量可覆写（PAGE_FRAME / PAGE_FRAME_963K / TYPE_LATENCY）。}
  EDITOR_PAGE_FRAME_MAX_NS = 3200000;      { 8 帧合计；实测 ~1.51ms → ×2.1 }
  EDITOR_PAGE_FRAME_963K_MAX_NS = 3200000; { 8 帧合计；实测 ~1.49ms → ×2.1 }
  EDITOR_TYPE_LATENCY_MAX_NS = 8000000;    { 8 键合计；实测 ~3.68ms → ×2.2 }
  EDITOR_PAGE_FRAME_T00_NS = 3200000;
  EDITOR_PAGE_FRAME_963K_T00_NS = 3200000;
  EDITOR_TYPE_LATENCY_T00_NS = 8000000;
  { 编辑页 bench 视口 / 夹具（E-EDITOR3 X5 §4 口径：200×60，10k 行两档）。
    夹具 10000 行均以 LF 结尾，core 行索引语义下逻辑行 = 10001（末尾空行）。 }
  EDITOR_BENCH_W = 200;
  EDITOR_BENCH_H = 60;
  EDITOR_BENCH_LINES = 10001;
  EDITOR_BENCH_PUMP_TICKS = 200000;

var
  R: Integer;

{$I ../bench_stats.inc}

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

{ 打字帧：单行变化（脏行 1 行，其余行 IsRowDirty 跳过）。
  被测路径为 DiffInto 同行（grok-build 逐行 diff 等价成本）；
  SetString 只做输入装配（MarkRowDirty 后 TextSpanWriteRow），
  本用例不测 SetString 写成本（写吞吐由 SetString.full 覆盖）。 }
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
  { core 自 T2.4 起把 DrawPatchesN 收敛为 DrawPatches(APatches, ACount)（签名与
    语义一致，只是去掉了 N 后缀）；本处是仓内唯一调用点，core 重命名后未同步
    ⇒ bench-tui-bin 编译失败 ⇒ bench-check 整条门禁不可运行。 }
  GBackend.DrawPatches(GPatches, N);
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

{ K105 — 空闲零 DiffInto（DirtyRows 清零→整帧跳过，微秒级，check_idle_cpu <0.1% 架构保证）。
  注意：DirtyRows 仅覆盖 0..63 行（core 兼容窗，见 tui.buffer.pas:143-146），
  本用例 BH（40 行）全在窗内；IsRowDirty 窗外行恒真（高度>64 的空闲帧行为
  由 viewport/loop 侧覆盖，不在本用例口径内）。 }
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

{ T-17 三档解耦夹具：1M 行快照（1000 行段 ×1000，同 100k 口径）。
  仅 init 段调用一次；模型构建不计入任何帧基准。 }
procedure BuildHugeSnapshot1m(var ASnap: TSessionSnapshot);
var
  I: Integer;
  LSeg: string;
  B: IStringBuilder;
begin
  ASnap := Default(TSessionSnapshot);
  SetLength(ASnap.Messages, 1);
  ASnap.Messages[0].Id := 'huge';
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
  B := MakeStringBuilder(System.Length(LSeg) * 1000 + 16);
  for I := 1 to 1000 do
    B.AppendStr(LSeg);
  ASnap.Messages[0].Parts[0].Text := B.ToString;
end;

{ init 段：10k 取 100k 文本前 1 万行；1M 独立构建。 }
procedure BuildFrameModels;
var
  Snap: TSessionSnapshot;
begin
  Snap := GSbSnapshot;
  Snap.Messages[0].Parts[0].Text := Copy(Snap.Messages[0].Parts[0].Text, 1, 240000);
  GFrame10k := TScrollbackModel.Create;
  GFrame10k.SetWrapWidth(BW);
  GFrame10k.ProjectSnapshot(Snap);
  GFrame100k := TScrollbackModel.Create;
  GFrame100k.SetWrapWidth(BW);
  GFrame100k.ProjectSnapshot(GSbSnapshot);
  BuildHugeSnapshot1m(Snap);
  GFrame1m := TScrollbackModel.Create;
  GFrame1m.SetWrapWidth(BW);
  GFrame1m.ProjectSnapshot(Snap);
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
  SELHASH_PER_ROW_PER_FRAME_MAX 见常量，计数断言留 t18b；阈 VIEWPORT_200R_MAX_NS）。 }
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

{ T-17 三档解耦：同一 200 行尾视口 Render，历史 10k/100k/1M。
  成本与历史长度同阶（门禁侧断言 ≤1.5×）证明 DirtyRows 结构解耦。 }
procedure BenchFrameTail10k(const ACtx: IBenchContext);
var
  LRow0: Int64;
begin
  LRow0 := GFrame10k.TotalRows - 200;
  if LRow0 < 0 then
    LRow0 := 0;
  GRenderer.Render(GFrame10k, LRow0, GRender200, GStreamTheme,
    Default(TScrollbackFoldOptions));
  BenchBlackBoxInt64(GRender200.Length_);
  ACtx.SetBytes(200 * BW);
end;

procedure BenchFrameTail100k(const ACtx: IBenchContext);
var
  LRow0: Int64;
begin
  LRow0 := GFrame100k.TotalRows - 200;
  if LRow0 < 0 then
    LRow0 := 0;
  GRenderer.Render(GFrame100k, LRow0, GRender200, GStreamTheme,
    Default(TScrollbackFoldOptions));
  BenchBlackBoxInt64(GRender200.Length_);
  ACtx.SetBytes(200 * BW);
end;

procedure BenchFrameTail1m(const ACtx: IBenchContext);
var
  LRow0: Int64;
begin
  LRow0 := GFrame1m.TotalRows - 200;
  if LRow0 < 0 then
    LRow0 := 0;
  GRenderer.Render(GFrame1m, LRow0, GRender200, GStreamTheme,
    Default(TScrollbackFoldOptions));
  BenchBlackBoxInt64(GRender200.Length_);
  ACtx.SetBytes(200 * BW);
end;

{ L5 layout-assemble：全尺寸扫描零回归上限（W20-300×H5-60 纯装配，不测 wall-clock 跨机阈值；
  计时内只跑 TuiLayout/TuiLayoutTree/TuiColumnBudget + SizeClass 判据，挡 O(n) 结构性回归）。 }
procedure BenchLayoutAssemble(const ACtx: IBenchContext);
var
  W, H: Integer;
  L: TTuiLayout;
  Bd: TColumnBudget;
  LW, LH: Boolean;
begin
  for W := 20 to 300 do
    for H := 5 to 60 do
    begin
      L := TuiLayout(W, H, True);
      Bd := TuiColumnBudget(W, True, True);
      L := TuiLayoutTree(W, H, True, True);
      TuiSizeClassChanged(W, W, H, H, LW, LH);
      BenchBlackBoxInt64(L.Scrollback.Width + Bd.SideW + Ord(LW) + Ord(LH));
    end;
  ACtx.SetBytes((300 - 20 + 1) * (60 - 5 + 1));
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

{ FH-G bench 夹具：fork 真会话 + 内存行快照 + 索引 99/101 会话落盘
  （init 段一次建成；落盘/读盘成本放计时外，计时内只跑门面纯路径；
  功能门：夹具缺失即 Halt(2)，不让阈值钉住空转；
  finalize 见主块清理段 RemoveAll 三目录）。
  注：fork 计时只跑扫描装配（GForkLines 内存快照，200 行级基准行数，
  与 BenchFSessionDiff 同量级，挡 O(n²)；大用量语义由门测 101 会话夹具
  + 2004 行降级 bench 腿覆盖，不在此重复建超大落盘夹具）。 }
procedure MakeForkIndexBenchFixtures;
var
  S: TSession;
  I: Integer;
  P: TForkPreview;
  Briefs: TSessionBriefArray;
  Err: string;
begin
  GForkHome := PathJoin2(GetTempDir, 'code888-bench-ffork');
  GForkWKey := EncodeWorkspaceKey('/ws/bfork');
  S := CreatePersistedSession(GForkHome, '/ws/bfork', 'fbench');
  for I := 1 to 200 do
  begin
    S.RecordMessage(MakeTextMessage('mbench' + IntToStr(I), mrUser,
      'bench fork line ' + IntToStr(I) + ' padding 0123456789ABCDEFGHIJ'), 'bench');
  end;
  S.SaveMeta;
  S.Free;
  if not ForkPreview(GForkHome, 'fbench', 'mbench200', P) or not P.Found then
  begin
    WriteLn('fork-prefix fixture FAIL (preview not found: ', P.Err, ')');
    Halt(2);
  end;
  GForkLines := SplitSessionLines(ReadFileText(PathJoin2(SessionPersistPath(GForkHome, GForkWKey, 'fbench'), 'events.jsonl')));
  if Length(GForkLines) < 200 then
  begin
    WriteLn('fork-lines fixture FAIL (want >=200 lines, got ', Length(GForkLines), ')');
    Halt(2);
  end;
  GIdxHome99 := PathJoin2(GetTempDir, 'code888-bench-fidx99');
  GIdxKey99 := EncodeWorkspaceKey('/ws/bidx99');
  for I := 0 to 98 do
  begin
    S := CreatePersistedSession(GIdxHome99, '/ws/bidx99', 'i99-' + IntToStr(I));
    if I < 10 then
      S.Title := 'benchneedle match ' + IntToStr(I)
    else
      S.Title := 'filler ' + IntToStr(I);
    S.SaveMeta;
    S.Free;
  end;
  GIdxHome101 := PathJoin2(GetTempDir, 'code888-bench-fidx101');
  GIdxKey101 := EncodeWorkspaceKey('/ws/bidx101');
  for I := 0 to 100 do
  begin
    S := CreatePersistedSession(GIdxHome101, '/ws/bidx101', 'i101-' + IntToStr(I));
    if I < 10 then
      S.Title := 'benchneedle match ' + IntToStr(I)
    else
      S.Title := 'filler ' + IntToStr(I);
    S.SaveMeta;
    S.Free;
  end;
  Briefs := GlobalSearchSessionBriefs(GIdxHome99, GIdxKey99, 'benchneedle', Err);
  if (Err <> '') or (Length(Briefs) <> 10) then
  begin
    WriteLn('index99 fixture FAIL (want 10 hits via true-source scan below threshold Y-T2, got ', Length(Briefs), ', err=', Err, ')');
    Halt(2);
  end;
  Briefs := GlobalSearchSessionBriefs(GIdxHome101, GIdxKey101, 'benchneedle', Err);
  if (Err <> '') or (Length(Briefs) <> 10) then
  begin
    WriteLn('index101 fixture FAIL (want 10 hits, got ', Length(Briefs), ', err=', Err, ')');
    Halt(2);
  end;
end;

procedure BenchSessionExport10k(const ACtx: IBenchContext);
var
  S: AnsiString;
begin
  S := SessionExportMarkdownPayload(GExportTree, GExportModel, GExportRoot);
  BenchBlackBoxInt64(Length(S));
  ACtx.SetBytes(10000 * 48);
end;

{ FH-G fork 前缀 bench（Preview 内存轨全路径：init 段一次建真会话落盘并预载
  内存快照；计时内只跑扫描装配纯路径（SessionEventScanLines 全轨检查 +
  SessionEventPrefixBody 字节装配；Preview 的 LoadSessionById + 读盘 excluded，
  落盘 excluded）；大用量语义由门测夹具 + 2004 行降级 bench 腿覆盖；
  不断言跨机 wall-clock，只挡 O(n²) 与分配爆炸；
  初值 50000µs 同 Wave 5a 四纯面口径，待 5 轮回写收紧）。 }
procedure BenchFForkPrefix(const ACtx: IBenchContext);
var
  Scan: TSessionScanResult;
  Body: string;
begin
  Scan := SessionEventScanLines(GForkLines, 'mbench200', True);
  Body := SessionEventPrefixBody(GForkLines, Scan.Keep);
  BenchBlackBoxInt64(Scan.Keep + Scan.Total + Length(Body));
  ACtx.SetBytes(Length(Body));
end;

{ F-series Wave 5a: 搜索/对比结构上限 bench（计时内只跑纯面：
  TuiSearchTree 全文子串 + TuiDiffSubtree LCS + Fallback 逐行一 hit +
  SessionDiffStrings 双面；不断言跨机 wall-clock，只挡 O(n2) 结构回归）。 }
procedure BenchFIndexRoute99(const ACtx: IBenchContext);
var
  Briefs: TSessionBriefArray;
  Err: string;
begin
  { FH-G 索引选路 99 行（阈值下真源直扫命中；Y-T2 对称收敛后阈值只选路不抑制结果，夹具见 MakeForkIndexBenchFixtures；
    经门面 Briefs，与 CollectSearchMatches 同快照同谓词同帽，见 CONTRACT FH-B）。 }
  Briefs := GlobalSearchSessionBriefs(GIdxHome99, GIdxKey99, 'benchneedle', Err);
  BenchBlackBoxInt64(Length(Briefs) + Length(Err));
  ACtx.SetBytes(Length(Briefs));
end;

procedure BenchFIndexRoute101(const ACtx: IBenchContext);
var
  Briefs: TSessionBriefArray;
  Err: string;
begin
  { FH-G 索引选路 101 行（阈值上索引命中；夹具同上）。 }
  Briefs := GlobalSearchSessionBriefs(GIdxHome101, GIdxKey101, 'benchneedle', Err);
  BenchBlackBoxInt64(Length(Briefs) + Length(Err));
  ACtx.SetBytes(Length(Briefs));
end;

{ FH-G 跨 diff 大向量 bench（200 行错位，与 BenchFSessionDiff 同形；
  另 2004 行降级腿只跑 SessionDiffStrings，不断言精确，只挡 O(n²) 爆炸）。 }
procedure BenchFCrossDiffLarge(const ACtx: IBenchContext);
var
  LA, LB: array of string;
  I: Integer;
  Stats: TSessionCompareStats;
  Items: TSessionCompareItems;
begin
  SetLength(LA, 200);
  SetLength(LB, 200);
  for I := 0 to 199 do
  begin
    LA[I] := 'cross line ' + IntToStr(I);
    LB[I] := 'cross line ' + IntToStr(I + 1);
  end;
  Items := SessionDiffStrings(LA, LB, Stats);
  BenchBlackBoxInt64(Stats.Total + Length(Items));
  ACtx.SetBytes(200 * 48);
end;

procedure BenchFCrossDiffDegrade(const ACtx: IBenchContext);
var
  LA, LB: array of string;
  I: Integer;
  Stats: TSessionCompareStats;
  Items: TSessionCompareItems;
begin
  SetLength(LA, 2004);
  SetLength(LB, 2004);
  for I := 0 to 2003 do
  begin
    LA[I] := 'degrade line ' + IntToStr(I);
    LB[I] := 'degrade line ' + IntToStr(I + 1);
  end;
  Items := SessionDiffStrings(LA, LB, Stats);
  BenchBlackBoxInt64(Stats.Total + Length(Items));
  ACtx.SetBytes(2004 * 48);
end;

constructor TBenchLineSource.Create(const ALines: array of string);
var
  I: Integer;
begin
  inherited Create;
  SetLength(FLines, System.Length(ALines));
  for I := 0 to System.Length(ALines) - 1 do
    FLines[I] := ALines[I];
end;

function TBenchLineSource.LineCount: Integer;
begin
  Result := System.Length(FLines);
end;

{ 取行指针（行文本由本类持有；越界给 nil/0） }
procedure TBenchLineSource.GetLine(LineIndex: Integer; out P: PAnsiChar;
  out Len: Integer);
begin
  P := nil;
  Len := 0;
  if (LineIndex < 0) or (LineIndex >= System.Length(FLines)) then
    Exit;
  Len := System.Length(FLines[LineIndex]);
  if Len > 0 then
    P := @FLines[LineIndex][1];
end;

{ E-EDITOR E-T5 夹具：1KB 档（64 行 pascal 样句 + LF；承接原 plan-apply 行口径）}
function BuildEditorSmallText: string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to 64 do
    Result := Result + 'procedure Step' + IntToStr(I) + '; // note' + #10;
end;

{ E-EDITOR E-T5 夹具：200 行 pascal 样句（升级重分词档） }
procedure BuildEditorUpgradeLines(out ALines: TStringArray);
var
  I: Integer;
begin
  SetLength(ALines, 200);
  for I := 0 to 199 do
    ALines[I] := 'procedure Step' + IntToStr(I) + '(A: Integer); // n' + IntToStr(I);
end;

{ E-EDITOR E-T5：编辑应用缝（承接退役 plan 单替换行的角色；现单源 =
  TEditorFile → core 单漏斗键路 + NoteEdited：镜像/行表/升级面增量 + 前沿
  回拉）。1KB 档 ×100 键/轮；只测缝本身，不含文件 IO（路径仅作面标识）。 }
{ T1.3：edit-apply 的唯一工作负载（bench 行与 t18b 门同源）。交替插入/退格
  保持净零，可重复调用；Create/Open 在计时窗外（bench 用全局持久面）。 }
procedure EditorEditApply100(F: TEditorFile);
var
  I: Integer;
begin
  for I := 1 to 50 do
  begin
    F.KeyOp(KeyCharEvent(Ord('x'), []).Key);
    F.KeyOp(KeyCodeEvent(kcBackspace, []).Key);
  end;
end;

procedure BenchEditorEditApply(const ACtx: IBenchContext);
begin
  EditorEditApply100(GEditApplyF);
  BenchBlackBoxInt64(GEditApplyF.LineCount + GEditApplyF.Frontier);
  ACtx.SetBytes(100 * 1024);
end;

{ T1.3：Open 单独成行（Create+Open+Free 全在行内；面小，Free 可忽略）。 }
procedure BenchEditorOpen(const ACtx: IBenchContext);
var
  F: TEditorFile;
begin
  F := TEditorFile.Create;
  try
    if not F.Open('/bench/open.pas', BuildEditorSmallText, lgPascal) then
      Halt(3);
    BenchBlackBoxInt64(F.LineCount + F.Frontier);
  finally
    F.Free;
  end;
  ACtx.SetBytes(1024);
end;

{ E-EDITOR E-T5：撤销入栈 + 回退（承接退役纯栈行；现撤销归 core 单源：
  每笔编辑一个快照（引用共享），深度帽 UNDO_MAX + 字节帽 UNDO_MAX_BYTES，
  `UndoBytes` = 真实驻留）。1KB 档 ×200 对（编辑入栈 → Undo 回退，自还原；
  每对净改动为零，轮内确定态）。 }
procedure BenchEditorUndoPush(const ACtx: IBenchContext);
var
  F: TEditorFile;
  I: Integer;
begin
  F := TEditorFile.Create;
  try
    if not F.Open('/bench/undo-push.pas', BuildEditorSmallText, lgPascal) then
      Halt(3);
    for I := 1 to 200 do
    begin
      F.KeyOp(KeyCharEvent(Ord('x'), []).Key);
      F.Editor.Undo;
    end;
    BenchBlackBoxInt64(F.Editor.UndoBytes);
  finally
    F.Free;
  end;
  ACtx.SetBytes(200 * 16);
end;

{ E-EDITOR E-T5：文档升级重分词（200 行 pascal 全量 EnsureCleanTo/轮；
  行提供者随轮装载（Create 持 provider；首拍 UpgradeToLine 完成全量
  分词），测升级本身）。 }
procedure BenchEditorHighlightUpgrade(const ACtx: IBenchContext);
var
  H: TEditorHighlight;
  LSrc: TBenchLineSource;
  LLines: TStringArray;
begin
  BuildEditorUpgradeLines(LLines);
  LSrc := TBenchLineSource.Create(LLines);
  H := TEditorHighlight.Create(lgPascal, @LSrc.GetLine, LSrc.LineCount);
  try
    BenchBlackBoxInt64(H.UpgradeToLine(199));
  finally
    H.Free;
    LSrc.Free;                         { 行指针归提供者所有：其晚于高亮面释放 }
  end;
  ACtx.SetBytes(200 * 48);
end;

procedure TBenchLoop.FireTick;
begin
  inherited OnTick;
end;

{ 编辑页真绘制自证：右栏由编辑页整块占用，数非空字形（空壳/未画即 0）。 }
function EditorSidePaintedCells(ABuf: TBuffer): Integer;
var
  L: TTuiLayout;
  X, Y: Integer;
  P: PCell;
begin
  Result := 0;
  L := TuiLayoutTree(EDITOR_BENCH_W, EDITOR_BENCH_H, True, True, 6);
  for Y := Integer(L.Side.Y) to Integer(L.Side.Y) + Integer(L.Side.Height) - 1 do
    for X := Integer(L.Side.X) to Integer(L.Side.X) + Integer(L.Side.Width) - 1 do
    begin
      P := ABuf.CellAt(X, Y);
      if (P <> nil) and (P^.Glyph.Len > 0) and (P^.Glyph.Bytes[0] <> 32) then
        Inc(Result);
    end;
end;

{ E-EDITOR3 T4：编辑页 bench 装配（照 probes/e3t3_rowrender_probe.lpr 的
  OpenFixture + DrainPump 最小必要段：TFakeRuntimePort 窄口 → efFileOpen 真
  分派 → Render 首帧 → FireTick 泵到高亮前沿；夹具两档共用一函数）。
  功能门：夹具不可读 / 分派失败 / 面无 / 泵不排空 / 行数≠10k / 右栏未画
  即 Halt(2)，不让阈值钉住空转。 }
function BuildEditorBenchSession(const APath: string; out ASess: TuiSession;
  out ABuf: TBuffer; out ALoop: TBenchLoop;
  out AFake: TFakeRuntimePort): Boolean;
var
  LText: string;
  LTheme: TTuiTheme;
  LRun: IRunPort;
  LSnap: ISnapshotPort;
  LFold: IFoldPort;
  LWork: IWorkspacePort;
  LTreeFold: ITreeFoldPort;
  Efx: TTuiEffect;
  LTicks: Integer;
begin
  Result := False;
  ASess := nil;
  ABuf := nil;
  ALoop := nil;
  AFake := nil;
  if not TryReadFileText(APath, LText) then
  begin
    WriteLn('t18b-gate: EDITOR_PAGE_FRAME fixture FAIL (unreadable ', APath, ')');
    Halt(2);
  end;
  LTheme := TuiThemeBuild(ttGrokNight);
  ASess := TuiSession.Create(LTheme);
  AFake := TFakeRuntimePort.Create;
  if not AFake.GetInterface(IRunPort, LRun) then
    Halt(2);
  if not AFake.GetInterface(ISnapshotPort, LSnap) then
    Halt(2);
  if not AFake.GetInterface(IFoldPort, LFold) then
    Halt(2);
  if not AFake.GetInterface(IWorkspacePort, LWork) then
    Halt(2);
  if not AFake.GetInterface(ITreeFoldPort, LTreeFold) then
    Halt(2);
  ALoop := TBenchLoop.CreateWithPorts(ASess, LRun, LSnap, LFold, LWork,
    LTreeFold, LTheme);
  LRun := nil;
  LSnap := nil;
  LFold := nil;
  LWork := nil;
  LTreeFold := nil;
  ABuf := TBuffer.CreateFilled(TRect.Make(0, 0, EDITOR_BENCH_W,
    EDITOR_BENCH_H), TCell(CELL_EMPTY));
  AFake.FakeReadText := LText;
  AFake.FakeReadStatus := tfrOk;
  AFake.FakeReadHasNul := False;
  AFake.FakeReadValidUtf8 := True;
  AFake.FakeReadNote := '';
  Efx := Default(TTuiEffect);
  Efx.Kind := efFileOpen;
  Efx.Payload := './fixture.pas';
  if not ALoop.FireEffectForTest(Efx) then
  begin
    WriteLn('t18b-gate: EDITOR_PAGE_FRAME open FAIL (', APath, ')');
    Halt(2);
  end;
  if not ASess.EditorActive then
  begin
    WriteLn('t18b-gate: EDITOR_PAGE_FRAME open FAIL (inactive ', APath, ')');
    Halt(2);
  end;
  ASess.Render(ABuf);
  if EditorSidePaintedCells(ABuf) < 64 then
  begin
    WriteLn('t18b-gate: EDITOR_PAGE_FRAME paint FAIL (', APath, ')');
    Halt(2);
  end;
  for LTicks := 1 to EDITOR_BENCH_PUMP_TICKS do
  begin
    if not ASess.EditorHighlightActive then
      Break;
    ALoop.FireTick;
  end;
  if ASess.EditorHighlightActive then
  begin
    WriteLn('t18b-gate: EDITOR_PAGE_FRAME pump FAIL (', APath, ')');
    Halt(2);
  end;
  if ASess.EditorFile.LineCount <> EDITOR_BENCH_LINES then
  begin
    WriteLn('t18b-gate: EDITOR_PAGE_FRAME lines FAIL (', ASess.EditorFile.LineCount,
      ' want ', EDITOR_BENCH_LINES, ')');
    Halt(2);
  end;
  Result := True;
end;

{ E-EDITOR3 T4：244KB 档编辑页整帧（真 TEditorFile + TuiSession.Render 200×60）。 }
procedure BenchEditorPageFrame(const ACtx: IBenchContext);
begin
  GEditSess244.Render(GEditBuf244);
  BenchBlackBoxInt64(GEditSess244.EditorFile.Frontier);
  ACtx.SetBytes(249856);
end;

{ E-EDITOR3 T4：963KB 顶档同形。 }
procedure BenchEditorPageFrame963k(const ACtx: IBenchContext);
begin
  GEditSess963.Render(GEditBuf963);
  BenchBlackBoxInt64(GEditSess963.EditorFile.Frontier);
  ACtx.SetBytes(986112);
end;

{ E-EDITOR3 T4：键→帧（一次 KeyOp 编辑 + 一次 Sess.Render 合计耗时）。
  插入/退格交替，内容自还原（每轮净改动为零，行长度不随轮次增长）。 }
procedure BenchEditorTypeLatency(const ACtx: IBenchContext);
begin
  if GTypePending then
    GEditSess244.EditorFile.KeyOp(KeyCodeEvent(kcBackspace, []).Key)
  else
    GEditSess244.EditorFile.KeyOp(KeyCharEvent(Ord('x'), []).Key);
  GTypePending := not GTypePending;
  GEditSess244.Render(GEditBuf244);
  BenchBlackBoxInt64(GEditSess244.EditorFile.Frontier);
  ACtx.SetBytes(1);
end;

function BuildEditor1mText: string;
var
  I, LPad: Integer;
  LLine: string;
begin
  Result := '';
  for I := 0 to 16383 do
  begin
    LLine := '  FixtureVal' + IntToStr(I) + ': Integer;';
    LPad := 63 - System.Length(LLine);
    while LPad > 0 do
    begin
      LLine := LLine + ' ';
      Dec(LPad);
    end;
    Result := Result + LLine + #10;
  end;
end;

function BuildEditorCjkText: string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to 200 do
    Result := Result + '  中文注释' + IntToStr(I) + '：宽字符与组合 e' +
      #$CC#$81 + '；制表' + #9 + '列' + IntToStr(I) + ';' + #10;
end;

function BuildEditorEmojiText: string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to 200 do
    Result := Result + '  emoji 😀🚀✅ #' + IntToStr(I) +
      ' tail ascii' + #10;
end;

procedure BenchPageOpen(const AText: string; out APage: TEditorPageCtl;
  out ABuf: TBuffer; out ALay: TTuiLayout);
var
  LFail: string;
begin
  ALay := Default(TTuiLayout);
  ALay.Side := TRect.Make(0, 0, 100, 30);
  ABuf := TBuffer.CreateFilled(TRect.Make(0, 0, 100, 30), TCell(CELL_EMPTY));
  APage := TEditorPageCtl.Create(TuiThemeBuild(ttGrokNight));
  if not APage.Open('/bench/page.pas', AText, tfrOk, System.Length(AText),
    FileHasNul(AText), UTF8ValidString(AText), '', LFail) then
    Halt(3);
  APage.Render(ABuf, ALay);            { 预热一帧（窗外） }
end;

procedure BenchSendText(APage: TEditorPageCtl; const AText: string);
var
  I: Integer;
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  for I := 1 to System.Length(AText) do
    APage.KeyOp(KeyCharEvent(Ord(AText[I]), []).Key, LEffects, LHandled);
end;

{ T1.3：1MiB 档编辑应用（与 `tui.Editor.edit-apply` 同一工作负载，
  唯一差别是夹具 1MiB；Open 在计时窗外）。 }
procedure BenchEditorEditApply1m(const ACtx: IBenchContext);
begin
  EditorEditApply100(GEdit1mF);
  BenchBlackBoxInt64(GEdit1mF.Frontier);
  ACtx.SetBytes(100 * 1024);
end;

procedure BenchEditorPageFrameCjk(const ACtx: IBenchContext);
begin
  GCjkPage.Render(GCjkBuf, GCjkLay);
  BenchBlackBoxInt64(GCjkPage.Ed.LineCount);
  ACtx.SetBytes(GCjkBytes);
end;

procedure BenchEditorPageFrameEmoji(const ACtx: IBenchContext);
begin
  GEmojiPage.Render(GEmojiBuf, GEmojiLay);
  BenchBlackBoxInt64(GEmojiPage.Ed.LineCount);
  ACtx.SetBytes(GEmojiBytes);
end;

{ T1.3：补全扫描（Ctrl+Space 开面 + 整帧；与 `editor_probe --complete`
  同 shipped 路径）。 }
procedure BenchEditorCompletionScan(const ACtx: IBenchContext);
var
  LEffects: array[0..1] of TTuiEffect;
  LHandled: Boolean;
begin
  GCompPage.KeyOp(KeyCharEvent(32, [kmCtrl]).Key, LEffects, LHandled);
  GCompPage.Render(GCompBuf, GCompLay);
  if GCompPage.CompletionCount <= 0 then
    Halt(3);
  BenchBlackBoxInt64(GCompPage.CompletionCount);
  ACtx.SetBytes(3);
end;

{ T1.3：主题热切换（建主题 + SetTheme + 整帧；与 `editor_probe
  --theme-cycle` 同路径）。 }
procedure BenchEditorThemeSwitch(const ACtx: IBenchContext);
const
  kThemeIds: array[0..4] of TTuiThemeId = (ttGrokNight, ttObsidian,
    ttAtelier, ttCatppuccinMocha, ttTokyoNight);
var
  LTheme: TTuiTheme;
begin
  Inc(GThemeIdx);
  LTheme := TuiThemeBuild(kThemeIds[GThemeIdx mod 5]);
  GThemePage.SetTheme(LTheme);
  GThemePage.Render(GThemeBuf, GThemeLay);
  BenchBlackBoxInt64(GThemePage.Ed.LineCount);
  ACtx.SetBytes(1);
end;

procedure BenchFSearchTree(const ACtx: IBenchContext);
var
  V: array of Integer;
  N: Integer;
begin
  N := TuiSearchTree(GExportTree, GExportRoot, 'export line 5000', V);
  BenchBlackBoxInt64(N + Length(V));
  ACtx.SetBytes(10000);
end;

procedure BenchFDiffSubtree(const ACtx: IBenchContext);
var
  V: array of TuiDiffItem;
  St: TuiDiffStats;
begin
  St := TuiDiffSubtree(GExportTree, GExportRoot, GExportRoot, V);
  BenchBlackBoxInt64(St.Total + Length(V));
  ACtx.SetBytes(10000);
end;

procedure BenchFFallbackScan(const ACtx: IBenchContext);
var
  V: array of Integer;
  I: Integer;
  Msgs: array of string;
begin
  SetLength(Msgs, 200);
  for I := 0 to 199 do
    Msgs[I] := 'fallback line ' + IntToStr(I) + ' padding 0123456789';
  V := GlobalSearchFallback(Msgs, 'line 150');
  BenchBlackBoxInt64(Length(V));
  ACtx.SetBytes(200 * 48);
end;

procedure BenchFSessionDiff(const ACtx: IBenchContext);
var
  LA, LB: array of string;
  I: Integer;
  Stats: TSessionCompareStats;
  Items: TSessionCompareItems;
begin
  SetLength(LA, 200);
  SetLength(LB, 200);
  for I := 0 to 199 do
  begin
    LA[I] := 'session line ' + IntToStr(I);
    LB[I] := 'session line ' + IntToStr(I + 1);
  end;
  Items := SessionDiffStrings(LA, LB, Stats);
  BenchBlackBoxInt64(Stats.Total + Length(Items));
  ACtx.SetBytes(200 * 48);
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
function T18bBaselineNs(const AEnvName: string; ADefaultNs: Int64): Int64;
var
  LV: Int64;
begin
  if TryStrToInt64(GetEnvironmentVariable(AEnvName), LV) and (LV >= 0) then
    Result := LV
  else
    Result := ADefaultNs;
end;

{ t18b 门测（T-17）：绝对阈 + 相对基线×1.10 + 50µs 量化容差；输入为 ns 总耗时，
  输出含每操作均值（ns/op），0ms 条目不再可能永远通过。输出不含 'iters'，
  不干扰 scripts/bench-check.sh 解析；失败 Halt(1)。 }
function T18bCheckGate(const AName: string; ATotalNs, AOps, AMaxNs, AT00Ns: Int64): Boolean;
var
  LRelLimNs: Int64;
  LPerOp: Double;
begin
  LRelLimNs := (AT00Ns * 11) div 10 + 50000;
  Result := (ATotalNs <= AMaxNs) and ((AT00Ns <= 100000) or (ATotalNs <= LRelLimNs));
  if AOps > 0 then
    LPerOp := ATotalNs / AOps
  else
    LPerOp := 0;
  if Result then
    WriteLn('t18b-gate: ', AName, ' ', ATotalNs, 'ns/', AOps, 'ops ', LPerOp:0:3,
      'ns/op PASS (<=', AMaxNs, 'ns; t00=', AT00Ns, 'ns rel<=', LRelLimNs, 'ns)')
  else
  begin
    WriteLn('t18b-gate: ', AName, ' ', ATotalNs, 'ns/', AOps, 'ops ', LPerOp:0:3,
      'ns/op FAIL (<=', AMaxNs, 'ns; t00=', AT00Ns, 'ns rel<=', LRelLimNs, 'ns)');
    Halt(1);
  end;
end;

{ t18b DELTA_10K：10k×1字符尾追加（StreamTailAppend 纯尾缓冲零拷贝路径；
  best-of-5 取最小总耗时；功能核对经 StreamTailRead 总长=10000。 }
function MeasureDelta10kNs: Int64;
const
  kRounds = 5;
var
  LTail: TStreamTail;
  D: TStreamDelta;
  I, R: Integer;
  T0: TInstant;
  LNs, LBest: Int64;
  LThink, LText: string;
  LPhase: TStreamPhase;
begin
  D := Default(TStreamDelta);
  D.Kind := sdkTextDelta;
  D.Text := 'x';
  LTail := Default(TStreamTail);
  for I := 1 to 1000 do
    StreamTailAppend(LTail, D);
  LBest := High(Int64);
  for R := 1 to kRounds do
  begin
    LTail := Default(TStreamTail);
    T0 := TInstant.Now;
    for I := 1 to 10000 do
      StreamTailAppend(LTail, D);
    LNs := TInstant.Now.DurationSince(T0).AsNanoseconds;
    if LNs < LBest then
      LBest := LNs;
  end;
  StreamTailRead(LTail, LThink, LText, LPhase);
  if System.Length(LText) <> 10000 then
  begin
    WriteLn('t18b-gate: DELTA_10K total FAIL (len=', System.Length(LText), ' want 10000)');
    Halt(1);
  end;
  Result := LBest;
end;

{ t18b COMPLETE_2000：2000条目 filter 'doc'（复用 bench 全局 GCDirs/GCCmds/GCSess
  数据集零重建；warmup 后 best-of-5 单次构建；上限64槽前缀腿优先）。 }
function MeasureComplete2kNs: Int64;
const
  kRounds = 5;
var
  Out_: TCompletionEntryArray;
  I, R: Integer;
  T0: TInstant;
  LNs, LBest: Int64;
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
  LBest := High(Int64);
  for R := 1 to kRounds do
  begin
    T0 := TInstant.Now;
    Out_ := TuiCompletionBuild(ckPath, 'doc', GCCmds, GCDirs, GCSess);
    LNs := TInstant.Now.DurationSince(T0).AsNanoseconds;
    if LNs < LBest then
      LBest := LNs;
  end;
  if System.Length(Out_) <> 64 then
  begin
    WriteLn('t18b-gate: COMPLETE_2000 total FAIL (n=', System.Length(Out_), ' want 64)');
    Halt(1);
  end;
  Result := LBest;
end;

{ t18b VIEWPORT_200R + SELHASH：200行视口 Render 端到端（复用 GSbModel/GRenderer/
  GRender200 零新分配；warmup 填缓存后 best-of-5；选区哈希每行每帧≤1 经探针锁定）。 }
function MeasureViewport200RNs: Int64;
const
  kRounds = 5;
var
  LRow0: Int64;
  R: Integer;
  T0: TInstant;
  LNs, LBest: Int64;
begin
  LRow0 := GSbModel.TotalRows - 200;
  if LRow0 < 0 then
    LRow0 := 0;
  GRenderer.Render(GSbModel, LRow0, GRender200, GStreamTheme,
    Default(TScrollbackFoldOptions));
  LBest := High(Int64);
  for R := 1 to kRounds do
  begin
    T0 := TInstant.Now;
    GRenderer.Render(GSbModel, LRow0, GRender200, GStreamTheme,
      Default(TScrollbackFoldOptions));
    LNs := TInstant.Now.DurationSince(T0).AsNanoseconds;
    if LNs < LBest then
      LBest := LNs;
  end;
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
  Result := LBest;
end;

{ t18b EDITOR_EDIT_APPLY：1KB ×100 键编辑应用（真实缝；结构自证 = 行数不变；
  best-of-5，Open 在计时窗外）。 }
function MeasureEditorEditApplyNs: Int64;
const
  kRounds = 5;
var
  F: TEditorFile;
  LLine0: Integer;
  I, R: Integer;
  T0: TInstant;
  LNs, LBest: Int64;
begin
  LBest := High(Int64);
  for R := 1 to kRounds do
  begin
    F := TEditorFile.Create;
    try
      if not F.Open('/bench/edit-apply.pas', BuildEditorSmallText, lgPascal) then
      begin
        WriteLn('t18b-gate: EDITOR_EDIT_APPLY open FAIL');
        Halt(1);
      end;
      LLine0 := F.LineCount;
      T0 := TInstant.Now;
      EditorEditApply100(F);
      LNs := TInstant.Now.DurationSince(T0).AsNanoseconds;
      if F.LineCount <> LLine0 then
      begin
        WriteLn('t18b-gate: EDITOR_EDIT_APPLY lines FAIL (', F.LineCount,
          ' want ', LLine0, ')');
        Halt(1);
      end;
    finally
      F.Free;
    end;
    if LNs < LBest then
      LBest := LNs;
  end;
  Result := LBest;
end;

{ t18b EDITOR_UNDO_PUSH：1KB ×200 对（编辑入栈 → Undo 回退）；结构自证 =
  内容自还原 ∧ UndoBytes ≤ 字节帽；best-of-5。 }
function MeasureEditorUndoPushNs: Int64;
const
  kRounds = 5;
var
  F: TEditorFile;
  LBase: string;
  I, R: Integer;
  T0: TInstant;
  LNs, LBest: Int64;
begin
  LBest := High(Int64);
  for R := 1 to kRounds do
  begin
    F := TEditorFile.Create;
    try
      if not F.Open('/bench/undo-push.pas', BuildEditorSmallText, lgPascal) then
      begin
        WriteLn('t18b-gate: EDITOR_UNDO_PUSH open FAIL');
        Halt(1);
      end;
      LBase := F.EditorContent;
      T0 := TInstant.Now;
      for I := 1 to 200 do
      begin
        F.KeyOp(KeyCharEvent(Ord('x'), []).Key);
        F.Editor.Undo;
      end;
      LNs := TInstant.Now.DurationSince(T0).AsNanoseconds;
      if F.EditorContent <> LBase then
      begin
        WriteLn('t18b-gate: EDITOR_UNDO_PUSH restore FAIL');
        Halt(1);
      end;
      if F.Editor.UndoBytes > UNDO_MAX_BYTES then
      begin
        WriteLn('t18b-gate: EDITOR_UNDO_PUSH resident FAIL (',
          F.Editor.UndoBytes, ')');
        Halt(1);
      end;
    finally
      F.Free;
    end;
    if LNs < LBest then
      LBest := LNs;
  end;
  Result := LBest;
end;

{ t18b EDITOR_HL_UPGRADE：200 行全量重分词；结构自证 = 面在场 ∧ 清到末行；
  best-of-5（Create+Upgrade 同窗，与 bench 口径一致）。 }
function MeasureEditorHlUpgradeNs: Int64;
const
  kRounds = 5;
var
  H: TEditorHighlight;
  LSrc: TBenchLineSource;
  LLines: TStringArray;
  LClean: Integer;
  R: Integer;
  T0: TInstant;
  LNs, LBest: Int64;
begin
  BuildEditorUpgradeLines(LLines);
  LBest := High(Int64);
  for R := 1 to kRounds do
  begin
    LSrc := TBenchLineSource.Create(LLines);
    T0 := TInstant.Now;
    H := TEditorHighlight.Create(lgPascal, @LSrc.GetLine, LSrc.LineCount);
    LClean := H.UpgradeToLine(199);
    LNs := TInstant.Now.DurationSince(T0).AsNanoseconds;
    if not H.HasDocUpgrade then
    begin
      WriteLn('t18b-gate: EDITOR_HL_UPGRADE face FAIL');
      Halt(1);
    end;
    if LClean < System.Length(LLines) then
    begin
      WriteLn('t18b-gate: EDITOR_HL_UPGRADE clean FAIL (', LClean, ')');
      Halt(1);
    end;
    H.Free;
    LSrc.Free;
    if LNs < LBest then
      LBest := LNs;
  end;
  Result := LBest;
end;

{ t18b EDITOR_PAGE_FRAME / _963K（T-17）：编辑页整帧（真开真渲；结构自证 =
  面在场 ∧ 行数 = 夹具 10k 行）。best-of-5 取最小合计 ns；warmup 一帧在窗外。 }
function MeasureEditorPageFrameNs(ASess: TuiSession; ABuf: TBuffer;
  const AGate: string): Int64;
const
  kFrames = 8;
  kRounds = 5;
var
  T0: TInstant;
  I, R: Integer;
  LNs, LBest: Int64;
begin
  if not ASess.EditorActive then
  begin
    WriteLn('t18b-gate: ', AGate, ' face FAIL');
    Halt(1);
  end;
  ASess.Render(ABuf);
  LBest := High(Int64);
  for R := 1 to kRounds do
  begin
    T0 := TInstant.Now;
    for I := 1 to kFrames do
      ASess.Render(ABuf);
    LNs := TInstant.Now.DurationSince(T0).AsNanoseconds;
    if LNs < LBest then
      LBest := LNs;
  end;
  if ASess.EditorFile.LineCount <> EDITOR_BENCH_LINES then
  begin
    WriteLn('t18b-gate: ', AGate, ' lines FAIL (', ASess.EditorFile.LineCount,
      ' want ', EDITOR_BENCH_LINES, ')');
    Halt(1);
  end;
  Result := LBest;
end;

{ t18b EDITOR_TYPE_LATENCY（T-17）：一次 KeyOp 编辑 + 一次 Sess.Render 合计，
  8 键一批 best-of-5。插入/退格成对自还原（轮内确定态）；结构自证 = 行数不变。 }
function MeasureEditorTypeLatencyNs: Int64;
const
  kKeys = 8;
  kRounds = 5;
var
  T0: TInstant;
  LLine0: Integer;
  I, R: Integer;
  LNs, LBest: Int64;
begin
  if GTypePending then
  begin
    GEditSess244.EditorFile.KeyOp(KeyCodeEvent(kcBackspace, []).Key);
    GEditSess244.Render(GEditBuf244);
    GTypePending := False;
  end;
  LLine0 := GEditSess244.EditorFile.LineCount;
  GEditSess244.EditorFile.KeyOp(KeyCharEvent(Ord('x'), []).Key);
  GEditSess244.Render(GEditBuf244);
  GEditSess244.EditorFile.KeyOp(KeyCodeEvent(kcBackspace, []).Key);
  GEditSess244.Render(GEditBuf244);
  LBest := High(Int64);
  for R := 1 to kRounds do
  begin
    T0 := TInstant.Now;
    for I := 1 to kKeys do
    begin
      GEditSess244.EditorFile.KeyOp(KeyCharEvent(Ord('x'), []).Key);
      GEditSess244.Render(GEditBuf244);
    end;
    LNs := TInstant.Now.DurationSince(T0).AsNanoseconds;
    for I := 1 to kKeys do
    begin
      GEditSess244.EditorFile.KeyOp(KeyCodeEvent(kcBackspace, []).Key);
      GEditSess244.Render(GEditBuf244);
    end;
    if LNs < LBest then
      LBest := LNs;
  end;
  if GEditSess244.EditorFile.LineCount <> LLine0 then
  begin
    WriteLn('t18b-gate: EDITOR_TYPE_LATENCY lines FAIL (',
      GEditSess244.EditorFile.LineCount, ' want ', LLine0, ')');
    Halt(1);
  end;
  Result := LBest;
end;

{ t18b 聚合：十阈（旧七 + E-EDITOR3 T4 编辑页三）绝对 + 相对t00×1.10；任一失败即
  Halt(1) 不通过。 }
procedure RunT18bGates;
var
  LDelta, LComplete, LViewport: Int64;
  LEditApply, LUndoPush, LHlUpgrade: Int64;
  LPageFrame, LPageFrame963k, LTypeLatency: Int64;
begin
  LDelta := MeasureDelta10kNs;
  T18bCheckGate('DELTA_10K', LDelta, 10000, DELTA_APPEND_10K_MAX_NS,
    T18bBaselineNs('TUI_BENCH_BASELINE_DELTA_NS', DELTA_APPEND_10K_T00_NS));
  LComplete := MeasureComplete2kNs;
  T18bCheckGate('COMPLETE_2000', LComplete, 1, COMPLETE_2000_MAX_NS,
    T18bBaselineNs('TUI_BENCH_BASELINE_COMPLETE_NS', COMPLETE_2000_T00_NS));
  LViewport := MeasureViewport200RNs;
  T18bCheckGate('VIEWPORT_200R', LViewport, 1, VIEWPORT_200R_MAX_NS,
    T18bBaselineNs('TUI_BENCH_BASELINE_VIEWPORT_NS', VIEWPORT_200R_T00_NS));
  LEditApply := MeasureEditorEditApplyNs;
  T18bCheckGate('EDITOR_EDIT_APPLY', LEditApply, 100, EDITOR_EDIT_APPLY_MAX_NS,
    T18bBaselineNs('TUI_BENCH_BASELINE_EDITOR_APPLY_NS',
      EDITOR_EDIT_APPLY_T00_NS));
  LUndoPush := MeasureEditorUndoPushNs;
  T18bCheckGate('EDITOR_UNDO_PUSH', LUndoPush, 200, EDITOR_UNDO_PUSH_MAX_NS,
    T18bBaselineNs('TUI_BENCH_BASELINE_EDITOR_UNDO_NS',
      EDITOR_UNDO_PUSH_T00_NS));
  LHlUpgrade := MeasureEditorHlUpgradeNs;
  T18bCheckGate('EDITOR_HL_UPGRADE', LHlUpgrade, 200, EDITOR_HL_UPGRADE_MAX_NS,
    T18bBaselineNs('TUI_BENCH_BASELINE_EDITOR_HL_NS',
      EDITOR_HL_UPGRADE_T00_NS));
  LPageFrame := MeasureEditorPageFrameNs(GEditSess244, GEditBuf244,
    'EDITOR_PAGE_FRAME');
  T18bCheckGate('EDITOR_PAGE_FRAME', LPageFrame, 8,
    EDITOR_PAGE_FRAME_MAX_NS,
    T18bBaselineNs('TUI_BENCH_BASELINE_EDITOR_PAGE_FRAME_NS',
      EDITOR_PAGE_FRAME_T00_NS));
  LPageFrame963k := MeasureEditorPageFrameNs(GEditSess963, GEditBuf963,
    'EDITOR_PAGE_FRAME_963K');
  T18bCheckGate('EDITOR_PAGE_FRAME_963K', LPageFrame963k, 8,
    EDITOR_PAGE_FRAME_963K_MAX_NS,
    T18bBaselineNs('TUI_BENCH_BASELINE_EDITOR_PAGE_FRAME_963K_NS',
      EDITOR_PAGE_FRAME_963K_T00_NS));
  LTypeLatency := MeasureEditorTypeLatencyNs;
  T18bCheckGate('EDITOR_TYPE_LATENCY', LTypeLatency, 8,
    EDITOR_TYPE_LATENCY_MAX_NS,
    T18bBaselineNs('TUI_BENCH_BASELINE_EDITOR_TYPE_LATENCY_NS',
      EDITOR_TYPE_LATENCY_T00_NS));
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
  BuildFrameModels;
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
  MakeForkIndexBenchFixtures;
  GTypePending := False;
  BuildEditorBenchSession('build/fixtures/e3-10k-244k.txt', GEditSess244,
    GEditBuf244, GEditLoop244, GEditFake244);
  BuildEditorBenchSession('build/fixtures/e3-963k.txt', GEditSess963,
    GEditBuf963, GEditLoop963, GEditFake963);
  GEditApplyF := TEditorFile.Create;
  if not GEditApplyF.Open('/bench/edit-apply.pas', BuildEditorSmallText,
    lgPascal) then
    Halt(3);
  GEdit1mF := TEditorFile.Create;
  if not GEdit1mF.Open('/bench/edit-apply-1m.pas', BuildEditor1mText,
    lgPascal) then
    Halt(3);
  BenchPageOpen(BuildEditorCjkText, GCjkPage, GCjkBuf, GCjkLay);
  GCjkBytes := System.Length(BuildEditorCjkText);
  BenchPageOpen(BuildEditorEmojiText, GEmojiPage, GEmojiBuf, GEmojiLay);
  GEmojiBytes := System.Length(BuildEditorEmojiText);
  BenchPageOpen(BuildEditorSmallText, GCompPage, GCompBuf, GCompLay);
  BenchSendText(GCompPage, 'pro');
  BenchPageOpen(BuildEditorSmallText, GThemePage, GThemeBuf, GThemeLay);
  GThemeIdx := 0;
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
      .Add('tui.Complete.path-filter-2k', @BenchCompletePathFilter)
      .Add('tui.Delta.append-10k', @BenchDeltaAppend10k)
      .Add('tui.Render.viewport-200r', @BenchRenderViewport200R)
      .Add('tui.Frame.tail-10k', @BenchFrameTail10k)
      .Add('tui.Frame.tail-100k', @BenchFrameTail100k)
      .Add('tui.Frame.tail-1m', @BenchFrameTail1m)
      .Add('tui.Layout.assemble', @BenchLayoutAssemble)
      .Add('tui.SessionExport.markdown-10k', @BenchSessionExport10k)
      .Add('tui.F.search-tree', @BenchFSearchTree)
      .Add('tui.F.diff-subtree', @BenchFDiffSubtree)
      .Add('tui.F.fallback-scan', @BenchFFallbackScan)
      .Add('tui.F.session-diff', @BenchFSessionDiff)
      .Add('tui.F.fork-prefix', @BenchFForkPrefix)
      .Add('tui.F.index-route-99', @BenchFIndexRoute99)
      .Add('tui.F.index-route-101', @BenchFIndexRoute101)
      .Add('tui.F.cross-diff-large', @BenchFCrossDiffLarge)
      .Add('tui.F.cross-diff-degrade', @BenchFCrossDiffDegrade)
      .Add('tui.Editor.open', @BenchEditorOpen)
      .Add('tui.Editor.edit-apply', @BenchEditorEditApply)
      .Add('tui.Editor.highlight-upgrade', @BenchEditorHighlightUpgrade)
      .Add('tui.Editor.undo-push', @BenchEditorUndoPush)
      .Add('tui.Editor.page-frame', @BenchEditorPageFrame)
      .Add('tui.Editor.page-frame-963k', @BenchEditorPageFrame963k)
      .Add('tui.Editor.type-latency', @BenchEditorTypeLatency)
      .Add('tui.Editor.edit-apply-1m', @BenchEditorEditApply1m)
      .Add('tui.Editor.page-frame-cjk', @BenchEditorPageFrameCjk)
      .Add('tui.Editor.page-frame-emoji', @BenchEditorPageFrameEmoji)
      .Add('tui.Editor.completion-scan', @BenchEditorCompletionScan)
      .Add('tui.Editor.theme-switch', @BenchEditorThemeSwitch);
    { core suite 的 SetFilter 会覆盖 runner 从 env 读到的过滤器（suite 自身
      FFilter 为空），故显式转接 NEXTPAS_BENCH_FILTER（如 'tui.Editor.*'）。 }
    GFilter := GetEnvironmentVariable('NEXTPAS_BENCH_FILTER');
    if GFilter <> '' then
      GSuite.SetFilter(GFilter);
    GResults := GSuite.Run;
    DumpBenchStats(GResults);
    RunT18bGates;
    GResults := nil;
  finally
    GEditApplyF.Free;
    GEdit1mF.Free;
    GCjkBuf.Free;
    GCjkPage.Free;
    GEmojiBuf.Free;
    GEmojiPage.Free;
    GCompBuf.Free;
    GCompPage.Free;
    GThemeBuf.Free;
    GThemePage.Free;
    GEditBuf244.Free;
    GEditBuf963.Free;
    GEditLoop244.Free;
    GEditLoop963.Free;
    GEditSess244.Free;
    GEditSess963.Free;
    GEditFake244 := nil;
    GEditFake963 := nil;
    GSbSnapshot := Default(TSessionSnapshot);
    GExportTree := Default(TResponseTree);
    try
      RemoveAll(GForkHome);
    except
    end;
    try
      RemoveAll(GIdxHome99);
    except
    end;
    try
      RemoveAll(GIdxHome101);
    except
    end;
    if GExportModel <> nil then
    begin
      GExportModel.Free;
      GExportModel := nil;
    end;
    GSbModel.Free;
    GFrame10k.Free;
    GFrame100k.Free;
    GFrame1m.Free;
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
