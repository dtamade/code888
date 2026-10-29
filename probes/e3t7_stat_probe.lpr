program e3t7_stat_probe;

{ E-EDITOR3 E3-T7 指纹 stat 成本证据探针（本文件由 E3-T7 新建）。

  判据（E3-T7「性能要求」）：编辑页在场时 loop tick 的指纹 stat 单次
  ≤0.1ms。节流（≥1s 一次）由门测 `test_editor` 的 `loop editor watch
  pump` 腿钉住（同拍多 tick 只 stat 一次、WatchAdd 失败不按帧率重试）。

  测法（真 shipped 路径的同一调用面）：`TuiWorkspaceAdapter.StatFile`
  直调 core `fs.Stat`（`src/code888.tui.runtimeport.pas`），本探针对真实
  临时文件取 N 轮样本（首轮预热丢弃），µs 时钟单源 `TInstant`；报告
  min/p50/p99/max，断言 **p99 ≤ 100µs**。文件与目录缓存均热（稳态编辑页
  每秒一次 stat 的形态），冷缓存首拍不在判据内。

  用法：
    build/bin/e3t7_stat_probe [--rounds 10000] [--report]

  --report：只报告，不断言。stdout 由调用方 tee 到
  <scratch>/e3t7-stat.log（build/ gitignored）。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.time.base,
  nextpas.core.fs,
  nextpas.core.path,
  nextpas.core.text.conv,
  nextpas.core.os.env;

const
  kRoundsDefault = 10000;
  kStatGateUs = 100;             { 卡片判据：单次 ≤0.1ms（p99） }

var
  GRounds: Integer;
  GReport: Boolean;
  GFails: Integer;
  GPath: string;

procedure Fail(const AWhy: string);
begin
  WriteLn('  FAIL ' + AWhy);
  Inc(GFails);
end;

procedure ParseArgs;
var
  I: Integer;
  LArg: string;
begin
  GRounds := kRoundsDefault;
  GReport := False;
  I := 1;
  while I <= ParamCount do
  begin
    LArg := ParamStr(I);
    if LArg = '--report' then
      GReport := True
    else if (LArg = '--rounds') and (I < ParamCount) then
    begin
      Inc(I);
      GRounds := Integer(StrToIntDef(ParamStr(I), kRoundsDefault));
    end
    else
    begin
      WriteLn('unknown arg: ' + LArg);
      Halt(2);
    end;
    Inc(I);
  end;
  if GRounds < 100 then
    GRounds := 100;
end;

{ 升序插入排序（样本量 ≤20k，O(n²) 在此规模不可接受 → 用快速排序） }
procedure SortSamples(var A: array of Int64; ALo, AHi: Integer);
var
  LI, LJ: Integer;
  LP, LT: Int64;
begin
  if ALo >= AHi then
    Exit;
  LP := A[(ALo + AHi) div 2];
  LI := ALo;
  LJ := AHi;
  while LI <= LJ do
  begin
    while A[LI] < LP do
      Inc(LI);
    while A[LJ] > LP do
      Dec(LJ);
    if LI <= LJ then
    begin
      LT := A[LI];
      A[LI] := A[LJ];
      A[LJ] := LT;
      Inc(LI);
      Dec(LJ);
    end;
  end;
  SortSamples(A, ALo, LJ);
  SortSamples(A, LI, AHi);
end;

function Pct(const A: array of Int64; APct: Integer): Int64;
var
  LIdx: Integer;
begin
  LIdx := (System.Length(A) - 1) * APct div 100;
  if LIdx < 0 then
    LIdx := 0;
  Result := A[LIdx];
end;

var
  LSamples: array of Int64;
  I: Integer;
  LInfo: TFileInfo;
  LT0: TInstant;
  LMin, LP50, LP99, LMax, LSum: Int64;
begin
  ParseArgs;
  GPath := PathJoin2(GetTempDir, 'code888-e3t7-stat-probe.txt');
  WriteFileText(GPath, StringOfChar('x', 4096), PermDefault);
  try
    LInfo := Stat(GPath);
    if LInfo.Size <> 4096 then
      Fail('fixture stat size');
    { 预热：文件/目录项进缓存后再计时 }
    for I := 1 to 32 do
      LInfo := Stat(GPath);
    System.SetLength(LSamples, GRounds);
    for I := 0 to GRounds - 1 do
    begin
      LT0 := TInstant.Now;
      LInfo := Stat(GPath);
      LSamples[I] := TInstant.Now.DurationSince(LT0).AsMicroseconds;
    end;
    SortSamples(LSamples, 0, System.Length(LSamples) - 1);
    LMin := LSamples[0];
    LP50 := Pct(LSamples, 50);
    LP99 := Pct(LSamples, 99);
    LMax := LSamples[System.Length(LSamples) - 1];
    LSum := 0;
    for I := 0 to System.Length(LSamples) - 1 do
      LSum := LSum + LSamples[I];
    WriteLn('STAT rounds=' + IntToStr(GRounds) + ' file=' + GPath +
      ' min=' + IntToStr(LMin) + 'us p50=' + IntToStr(LP50) + 'us p99=' +
      IntToStr(LP99) + 'us max=' + IntToStr(LMax) + 'us mean=' +
      FormatFloat('0.000', LSum / GRounds) + 'us');
    if LP99 > kStatGateUs then
      Fail('stat p99 ' + IntToStr(LP99) + 'us > ' + IntToStr(kStatGateUs) + 'us');
    if LInfo.Size <> 4096 then
      Fail('stat result drifted');
  finally
    DeleteFile(GPath);
  end;
  if GFails > 0 then
  begin
    WriteLn('VERDICT: FAIL');
    Halt(1);
  end;
  if GReport then
    WriteLn('VERDICT: REPORT')
  else
    WriteLn('VERDICT: PASS');
end.
