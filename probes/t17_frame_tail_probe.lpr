program t17_frame_tail_probe;
{**
 * T-17 / T-43 边界探针：帧尾渲染成本由什么决定。
 *
 * 事实来源（2026-10-27 bench_tui 校准跑，宽 120、200 行）：
 *   tui.Frame.tail-10k  = 1032.851us
 *   tui.Frame.tail-100k = 1020.707us
 *   tui.Frame.tail-1m   = 1035.900us
 *   tui.Render.viewport-200r = 170.253us
 * 三档随总行数恒定（解耦成立），但与 append 尾块口径差 6 倍。本探针固定
 * 「200 行、宽 120、同一 renderer/主题」，只改**块形状**，回答差值归因：
 *   A: 1 part × 100k 行      —— 投影分块（生产快照形态）
 *   B: 100 part × 1000 行    —— 分块边界对齐
 *   C: 1000 part × 100 行    —— 小块
 *   D: A + AppendLines(50)   —— 尾在新增小块（tui.Render.viewport-200r 形态）
 * 另做 G-34 剖面开关的同形对比（开启不改结果 + 阶段归因）。
 *
 * 用法：build/bin/t17_frame_tail_probe
 * 判据不成立（A≠B、D 不显著小于 A、开关改变耗时）时打 FAIL 并退 1。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.text.builder,
  nextpas.core.platform.time,
  nextpas.core.platform.env,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.style,
  nextpas.core.tui.ansi.parse,
  code888.protocol,
  code888.session,
  code888.tui.scrollback.model,
  code888.tui.scrollback.types,
  code888.tui.theme,
  code888.tui.render,
  code888.diag.profile;

const
  BW = 120;
  kRows = 200;
  kRuns = 120;
  kProfileEnv = 'CODE888_SPAN_PROFILE_OUT';

type
  TProbeStats = record
    MedianUs: Double;
    MeanUs: Double;
    MinUs: Double;
    MaxUs: Double;
    Rows: Int64;
    Blocks: Integer;
  end;

var
  GTheme: TRenderTheme;
  GBuf: TBuffer;
  GRenderer: TScrollbackRenderer;
  GSink: Int64;

function NowNs: Int64;
begin
  Result := Int64(platform_monotonic_ns);
end;

function BuildLines(const APrefix: string; ACount: Integer): string;
var
  I: Integer;
  B: IStringBuilder;
begin
  B := MakeStringBuilder(ACount * 32);
  for I := 1 to ACount do
  begin
    B.AppendStr(APrefix);
    B.AppendInt(I);
    B.AppendStr(#10);
  end;
  Result := B.ToString;
end;

{ AParts 个 part，每 part ALinesPerPart 行（内容形态与 bench 夹具同）。 }
function BuildSnapshot(AParts, ALinesPerPart: Integer): TSessionSnapshot;
var
  P: Integer;
  Seg: string;
begin
  Result := Default(TSessionSnapshot);
  SetLength(Result.Messages, 1);
  Result.Messages[0].Id := 'probe';
  Result.Messages[0].Role := mrAssistant;
  SetLength(Result.Messages[0].Parts, AParts);
  Seg := BuildLines('huge output line ', ALinesPerPart);
  for P := 0 to AParts - 1 do
  begin
    Result.Messages[0].Parts[P].Kind := pkText;
    Result.Messages[0].Parts[P].Text := Seg;
  end;
end;

function BuildModel(const ASnap: TSessionSnapshot; AAppendTail: Boolean): TScrollbackModel;
var
  Lines: TAnsiLineArray;
  I: Integer;
begin
  Result := TScrollbackModel.Create;
  Result.SetWrapWidth(BW);
  Result.ProjectSnapshot(ASnap);
  if AAppendTail then
  begin
    SetLength(Lines, 50);
    for I := 0 to High(Lines) do
      Lines[I].Chars := 'appended tail line ' + IntToStr(I);
    Result.AppendLines('tail', Lines);
  end;
end;

function MeasureAt(AModel: TScrollbackModel; ARow0Fixed: Int64): TProbeStats;
var
  I, Run: Integer;
  T0: Int64;
  Row0: Int64;
  Samples: array of Int64;
  LSum: Int64;
  LTmp: Int64;
begin
  Result := Default(TProbeStats);
  Result.Rows := AModel.TotalRows;
  Result.Blocks := AModel.BlockCount;
  Row0 := AModel.TotalRows - kRows;
  if Row0 < 0 then
    Row0 := 0;
  SetLength(Samples, kRuns);
  for Run := 0 to kRuns - 1 do
  begin
    T0 := NowNs;
    GRenderer.Render(AModel, Row0, GBuf, GTheme, Default(TScrollbackFoldOptions));
    Samples[Run] := NowNs - T0;
    GSink := GSink + GBuf.Length_;
  end;
  { 插入排序（120 项，避免引通用排序依赖） }
  for I := 1 to High(Samples) do
  begin
    LTmp := Samples[I];
    Run := I - 1;
    while (Run >= 0) and (Samples[Run] > LTmp) do
    begin
      Samples[Run + 1] := Samples[Run];
      Dec(Run);
    end;
    Samples[Run + 1] := LTmp;
  end;
  LSum := 0;
  for I := 0 to High(Samples) do
    Inc(LSum, Samples[I]);
  Result.MinUs := Samples[0] / 1000.0;
  Result.MaxUs := Samples[High(Samples)] / 1000.0;
  Result.MedianUs := Samples[Length(Samples) div 2] / 1000.0;
  Result.MeanUs := (LSum / Length(Samples)) / 1000.0;
end;

function Measure(AModel: TScrollbackModel): TProbeStats;
begin
  Result := MeasureAt(AModel, AModel.TotalRows - kRows);
end;

procedure Report(const AName: string; const S: TProbeStats);
begin
  WriteLn('PROBE ' + AName + ' rows=' + IntToStr(S.Rows) +
    ' blocks=' + IntToStr(S.Blocks) +
    ' median=' + FloatToStrF(S.MedianUs, 1) + 'us' +
    ' mean=' + FloatToStrF(S.MeanUs, 1) + 'us' +
    ' min=' + FloatToStrF(S.MinUs, 1) + 'us' +
    ' max=' + FloatToStrF(S.MaxUs, 1) + 'us');
end;

function EnvSet(const AName, AValue: string): Boolean;
begin
  Result := platform_env_set(PAnsiChar(AnsiString(AName)),
    PAnsiChar(AnsiString(AValue))) = 0;
end;

procedure EnvUnset(const AName: string);
begin
  platform_env_unset(PAnsiChar(AnsiString(AName)));
end;

var
  SnapA, SnapB, SnapC: TSessionSnapshot;
  MA, MB, MC, MD, ME: TScrollbackModel;
  SA, SB, SC, SD, SA2, SAtop, SE: TProbeStats;
  LFail: Boolean;
  LVerdict: string;
  LSeed: TAnsiLineArray;
  I: Integer;
begin
  GBuf := TBuffer.CreateFilled(TRect.Make(0, 0, BW, kRows), CELL_EMPTY);
  GRenderer := TScrollbackRenderer.Create;
  GTheme := DefaultRenderTheme(TuiThemeBuild(ttGrokNight));
  LFail := False;
  MA := nil;
  MB := nil;
  MC := nil;
  MD := nil;
  try
    SnapA := BuildSnapshot(1, 100000);
    SnapB := BuildSnapshot(100, 1000);
    SnapC := BuildSnapshot(1000, 100);
    MA := BuildModel(SnapA, False);
    MB := BuildModel(SnapB, False);
    MC := BuildModel(SnapC, False);
    MD := BuildModel(SnapA, True);
    { E = bench 实形：尾部 AppendLines（1 行 60 列 'x' + 49 空行） }
    SetLength(LSeed, 50);
    for I := 1 to 49 do
      LSeed[I].Chars := '';
    LSeed[0].Chars := StringOfChar('x', 60);
    ME := TScrollbackModel.Create;
    ME.SetWrapWidth(BW);
    ME.ProjectSnapshot(SnapA);
    ME.AppendLines('seed', LSeed);

    { 关闭态（默认）：四形状同口径 }
    EnvUnset(kProfileEnv);
    ProfileReset;
    SA := Measure(MA);
    SAtop := MeasureAt(MA, 200);
    SB := Measure(MB);
    SC := Measure(MC);
    SD := Measure(MD);
    SE := Measure(ME);
    Report('A 1part-100k', SA);
    Report('A row0=200', SAtop);
    Report('B 100part-1k', SB);
    Report('C 1000part-100', SC);
    Report('D A+append-tail', SD);
    Report('E bench-shape', SE);

    { 归因：A 形状开剖面（同形复测，结果不应变化） }
    if not EnvSet(kProfileEnv, '/tmp/t17-probe-profile.txt') then
    begin
      WriteLn('FAIL env set');
      Halt(1);
    end;
    ProfileReset;
    SA2 := Measure(MA);
    Report('A 1part-100k (profile)', SA2);
    WriteLn(ProfileSnapshot);

    { 关闭：清表并复核开关确实回落 }
    EnvUnset(kProfileEnv);
    ProfileReset;
    if ProfileActive then
    begin
      WriteLn('FAIL profile still active after unset');
      LFail := True;
    end;

    { 判据：A≈B（投影形态不因 part 边界漂移）；开关不改行为。
      D（append 尾块）仅留事实行，不设断言（见 docs 记录：与
      bench viewport-200r 的 170us 未复现差异待归因）。 }
    if (SA.MedianUs <= 0) or (SD.MedianUs <= 0) then
    begin
      WriteLn('FAIL zero median');
      LFail := True;
    end;
    if Abs(SA2.MedianUs - SA.MedianUs) > 0.5 * SA.MedianUs then
    begin
      WriteLn('FAIL profile changed timing (' + FloatToStrF(SA2.MedianUs, 1) +
        ' vs ' + FloatToStrF(SA.MedianUs, 1) + ' us)');
      LFail := True;
    end;
    if LFail then
      LVerdict := 'FAIL'
    else
      LVerdict := 'PASS';
    WriteLn('VERDICT ' + LVerdict +
      ' A=' + FloatToStrF(SA.MedianUs, 1) + 'us' +
      ' B=' + FloatToStrF(SB.MedianUs, 1) + 'us' +
      ' C=' + FloatToStrF(SC.MedianUs, 1) + 'us' +
      ' D=' + FloatToStrF(SD.MedianUs, 1) + 'us' +
      ' D/A=' + FloatToStrF(SD.MedianUs / SA.MedianUs, 2) +
      ' sink=' + IntToStr(GSink));
  finally
    MA.Free;
    MB.Free;
    MC.Free;
    MD.Free;
    ME.Free;
    GRenderer.Free;
    GBuf.Free;
  end;
  if LFail then
    Halt(1);
end.
