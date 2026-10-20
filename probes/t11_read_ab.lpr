program t11_read_ab;
{**
 * T-11 读盘路径 A/B 探针（同进程、交替顺序、内容等长校验）。
 *
 * 目的：判定 `nextpas.core.fs.ReadFileTextVerbatim`（单次分配 + 单次读入，
 * 不校验 UTF-8）相对通用 `ReadFileText`（TBytes 中转 + UTF-8 校验 + 二次拷贝）
 * 在 10 MB 级事件文件上的真实收益，排除跨进程/跨核频率差。
 *
 * 使用：build/bin/t11_read_ab <fixture> [reps]
 * 输出：每轮 `RESULT readab rep=… order=… gen_ms=… verbatim_ms=…`（wall）+ cpu。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

uses
  {$ifdef unix}
  nextpas.core.thread.init,
  {$endif}
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.fs,
  nextpas.core.time.base;

{$I t11_cpu.inc}

var
  GPath: string;

function Fmt3(const V: Double): string;
begin
  Str(V:0:3, Result);
end;

procedure RunOne(const AUseVerbatim: Boolean; out AWallMs: Double;
  out ACpuMs: Double; out ALen: Int64);
var
  T0: TInstant;
  C0: Double;
  S: string;
begin
  C0 := SelfCpuMs;
  T0 := TInstant.Now;
  if AUseVerbatim then
    S := ReadFileTextVerbatim(GPath)
  else
    S := ReadFileText(GPath);
  AWallMs := TInstant.Now.DurationSince(T0).AsNanoseconds / 1e6;
  ACpuMs := SelfCpuMs - C0;
  ALen := Length(S);
  { 触碰内容，防优化/惰性读被裁掉 }
  if Length(S) > 0 then
    if S[1] = #0 then
      Writeln('unexpected NUL');
end;

var
  Reps, I: Integer;
  Order, SGen, SVer: Int64;
  GenMs, GenCpu, VerMs, VerCpu: Double;
  L1, L2: Int64;
begin
  if ParamCount < 1 then
  begin
    Writeln('usage: t11_read_ab <fixture> [reps]');
    Halt(2);
  end;
  GPath := ParamStr(1);
  Reps := 7;
  if ParamCount >= 2 then
    Reps := StrToIntDef(ParamStr(2), 7);
  { 预热（不进统计） }
  RunOne(False, GenMs, GenCpu, L1);
  RunOne(True, VerMs, VerCpu, L2);
  for I := 1 to Reps do
  begin
    if Odd(I) then
    begin
      Order := 0;
      RunOne(False, GenMs, GenCpu, L1);
      RunOne(True, VerMs, VerCpu, L2);
    end
    else
    begin
      Order := 1;
      RunOne(True, VerMs, VerCpu, L2);
      RunOne(False, GenMs, GenCpu, L1);
    end;
    if L1 <> L2 then
      Writeln('MISMATCH len gen=', L1, ' verbatim=', L2);
    Writeln('RESULT readab rep=', I, ' order=', Order,
      ' gen_ms=', Fmt3(GenMs), ' gen_cpu=', Fmt3(GenCpu),
      ' verbatim_ms=', Fmt3(VerMs), ' verbatim_cpu=', Fmt3(VerCpu),
      ' len=', L1);
  end;
end.
