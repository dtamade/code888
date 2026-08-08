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
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.backend.ansi,
  nextpas.core.tui.cell,
  nextpas.core.tui.style;

var
  GPrev, GCurr: TBuffer;
  GPatches: TDiffEntries;
  GBackend: TAnsiBackend;
  GDevNull: THandle;
  GText: AnsiString;
  GSuite: IBenchSuite;
  GResults: IBenchResults;
  GAFrame, GBBuffer: TBuffer;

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
  try
    GSuite := TBenchSuite.Create('tui-render');
    GSuite
      .SetMinDuration(TDuration.FromMilliseconds(100))
      .SetMinSamples(10)
      .DisableMemoryTracking
      .Add('tui.Buffer.SetString.full', @BenchSetStringFull)
      .Add('tui.DiffInto.full-change', @BenchDiffFullChange)
      .Add('tui.DiffInto.single-dirty', @BenchDiffSingleDirty)
      .Add('tui.DiffInto.multi-dirty10', @BenchDiffMultiDirty)
      .Add('tui.AnsiBackend.DrawPatches.full', @BenchDrawPatchesFull);
    GResults := GSuite.Run;
    GResults := nil;
  finally
    GBBuffer.Free;
    GAFrame.Free;
    GCurr.Free;
    GPrev.Free;
    GBackend.Free;
    FileClose(GDevNull);
  end;
end.
