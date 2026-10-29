program e3t9_paste_probe;

{ E3-T9 ① 先测后判：大粘贴经 shipped `TEditorFile.PasteAtCaret` 的真实成本。

  本探针只报告，不设门：
    - 4 KiB（占位阈边界）粘贴进 10k 行 / ~244 KiB 文件；
    - 512 KiB 粘贴进同一文件；
    - 512 KiB 粘贴进空文件。
  用途：决定「大粘贴占位机制」是否必要（若 512 KiB 已在帧预算 16 ms 内，
  占位换来的收益不抵语义风险 → 书面否决，`editor.paste` 纯面保留为测试面）。

  用法：build/bin/e3t9_paste_probe
  输出：每个 case 一行 `e3t9_paste case=<name> bytes=<n> min_us=<n> p50_us=<n> rounds=<n>`。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.time.base,
  nextpas.core.text.conv,
  code888.tui.syntax,
  code888.tui.editor.filestate;

const
  kRounds = 7;
  kBaseLines = 10000;
  kBaseLineBytes = 24;            { 10k × ~24B ≈ 244 KiB }

function NowUs(const AStart: TInstant): Int64;
begin
  Result := TInstant.Now.DurationSince(AStart).AsMicroseconds;
end;

function BuildBase: string;
var
  I: Integer;
  LLine: string;
begin
  Result := '';
  for I := 1 to kBaseLines do
  begin
    LLine := 'line ' + IntToStr(I) + ' xxxxxxxxxxx';
    while System.Length(LLine) < kBaseLineBytes do
      LLine := LLine + 'x';
    Result := Result + LLine + #10;
  end;
end;

{ 粘贴体：整行 64 字节（含换行），保证行表/语法面都被驱动 }
function BuildPaste(ABytes: Integer): string;
var
  LLine: string;
  LCount: Integer;
begin
  LLine := 'Pasted content line 0123456789 abcdefghijklmnopqrstuvwxyz ABCDEFGH'#10;
  LCount := ABytes div System.Length(LLine);
  if LCount < 1 then
    LCount := 1;
  Result := '';
  while System.Length(Result) < LCount * System.Length(LLine) do
    Result := Result + LLine;
end;

function Percentile(A: array of Int64; AN, APct: Integer): Int64;
var
  I, J: Integer;
  LT: Int64;
begin
  for I := 0 to AN - 2 do
    for J := I + 1 to AN - 1 do
      if A[J] < A[I] then
      begin
        LT := A[I]; A[I] := A[J]; A[J] := LT;
      end;
  Result := A[(AN - 1) * APct div 100];
end;

procedure RunCase(const AName, ABase, APaste: string);
var
  LSamples: array[0..kRounds - 1] of Int64;
  LN, I: Integer;
  LEd: TEditorFile;
  LT0: TInstant;
  LMin: Int64;
begin
  LN := 0;
  for I := 1 to kRounds do
  begin
    LEd := TEditorFile.Create;
    try
      if not LEd.Open('probe.txt', ABase, lgPascal) then
      begin
        WriteLn('e3t9_paste case=', AName, ' open=FAIL');
        Halt(1);
      end;
      LT0 := TInstant.Now;
      if not LEd.PasteAtCaret(APaste) then
      begin
        WriteLn('e3t9_paste case=', AName, ' paste=FAIL');
        Halt(1);
      end;
      LSamples[LN] := NowUs(LT0);
      Inc(LN);
      LEd.Close;
    finally
      LEd.Free;
    end;
  end;
  LMin := LSamples[0];
  for I := 1 to LN - 1 do
    if LSamples[I] < LMin then
      LMin := LSamples[I];
  WriteLn('e3t9_paste case=', AName,
    ' bytes=', IntToStr(System.Length(APaste)),
    ' min_us=', IntToStr(LMin),
    ' p50_us=', IntToStr(Percentile(LSamples, LN, 50)),
    ' rounds=', IntToStr(LN));
end;

begin
  RunCase('paste_4k_base244k', BuildBase, BuildPaste(4096));
  RunCase('paste_512k_base244k', BuildBase, BuildPaste(512 * 1024));
  RunCase('paste_512k_empty', '', BuildPaste(512 * 1024));
end.
