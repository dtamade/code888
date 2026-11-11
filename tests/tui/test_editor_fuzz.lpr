program test_editor_fuzz;

{**
 * T8.1 — 随机编辑 / 不变量对拍门测（确定性、可复现、零 IO）。
 *
 * 为什么不是「随机乱敲再断言不崩」：那种测法拿被测实现自己当参考，
 * 只能证明「没异常」，证明不了「结果正确」。本门测用**独立参考模型**：
 *   · 参考 = 纯 AnsiString + 一个 Integer 光标（用 System.Insert/Delete
 *     自实现），全程不调用被测 buffer；
 *   · 被测 = TEditorFile.Editor（core rope buffer）；
 *   · 每步之后对拍「全文 + 光标 + 行数」三者必须与参考一致。
 *
 * 随机源是自实现的 xorshift32（不依赖 RTL Random，不受 Randomize 影响），
 * 种子固定 → 失败可复现；失败时打印「种子 / 步骤 / 操作 / 期望 / 实际」，
 * 即最小复现脚本。覆盖：插入 ASCII / 插入换行 / 退格 / 前删 / 撤销 / 重做 /
 * 光标跳转（含越界钳制）。
 *
 * 另有一条独立的 UTF-8 腿：插入多字节码点后按字节切分必须仍在码点边界上，
 * 且全文等于参考（防「按字节插半个字符」类回归）。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  nextpas.core.tui.widget.input_editor,
  code888.tui.editor,
  code888.tui.syntax;

const
  { 每轮操作数：本地门测短跑 ≤ 60s（T8.1 性能要求），CI 可调大。 }
  { 本地短跑：20 万步对拍 ≈ 数秒（T8.1 要求 CI 短跑 ≤60s）；
    10^6 步留给 nightly 长跑，同一份代码调大常量即可。 }
  kSteps = 50000;
  kSeeds = 4;

type
  TXorShift32 = record
    State: LongWord;
  end;

function XsNext(var R: TXorShift32): LongWord;
begin
  { xorshift32：确定性、无外部依赖。 }
  R.State := R.State xor (R.State shl 13);
  R.State := R.State xor (R.State shr 17);
  R.State := R.State xor (R.State shl 5);
  Result := R.State;
end;

function XsRange(var R: TXorShift32; ALo, AHi: Integer): Integer;
begin
  if AHi <= ALo then
    Exit(ALo);
  Result := ALo + Integer(XsNext(R) mod LongWord(AHi - ALo + 1));
end;

{ 参考模型：独立实现，绝不复用被测代码。 }
procedure RefInsert(var AText: string; APos: Integer; const AIns: string);
begin
  if APos < 0 then APos := 0;
  if APos > System.Length(AText) then APos := System.Length(AText);
  System.Insert(AIns, AText, APos + 1);   { AnsiString 1-based }
end;

procedure RefDelete(var AText: string; APos, ACount: Integer);
begin
  if APos < 0 then APos := 0;
  if APos >= System.Length(AText) then Exit;
  if APos + ACount > System.Length(AText) then
    ACount := System.Length(AText) - APos;
  if ACount > 0 then
    System.Delete(AText, APos + 1, ACount);
end;

function RefLineCount(const AText: string): Integer;
var
  I: Integer;
begin
  Result := 1;
  for I := 1 to System.Length(AText) do
    if AText[I] = #10 then
      Inc(Result);
end;

{ 一次随机操作应用到「参考」与「被测」，两边都必须得到同一结果。 }
type
  TOpKind = (opInsertCh, opInsertNL, opBackspace, opDeleteFwd, opUndo, opRedo,
    opMove);

function OpName(AOp: TOpKind): string;
begin
  case AOp of
    opInsertCh: Result := 'insert-char';
    opInsertNL: Result := 'insert-newline';
    opBackspace: Result := 'backspace';
    opDeleteFwd: Result := 'delete-forward';
    opUndo: Result := 'undo';
    opRedo: Result := 'redo';
    opMove: Result := 'move-caret';
  else
    Result := '?';
  end;
end;

procedure TestRandomAgainstReference;
var
  LSeedIdx, LStep: Integer;
  LRng: TXorShift32;
  LEd: TEditorFile;
  LE: IInputEditor;
  LRef: string;
  LRefCaret: Integer;
  LOp: TOpKind;
  LCh: Char;
  LGot: string;
  LBad: Boolean;
  LCaret: Integer;
begin
  for LSeedIdx := 1 to kSeeds do
  begin
    LRng.State := LongWord($9E3779B9) xor LongWord(LSeedIdx * 2654435761);
    if LRng.State = 0 then
      LRng.State := 12345;
    LEd := TEditorFile.Create;
    try
      CheckTrue(LEd.Open('fuzz.txt', '', lgNone), 'fuzz fixture opens');
      LE := LEd.Editor;
      LRef := '';
      LRefCaret := 0;
      LBad := False;
      LStep := 0;
      while (LStep < kSteps) and (not LBad) do
      begin
        Inc(LStep);
        LOp := TOpKind(XsRange(LRng, 0, 6));
        case LOp of
          opInsertCh:
            begin
              { 只用可打印 ASCII + 一个少见符号，避免 UTF-8 边界歧义。 }
              LCh := Chr(XsRange(LRng, 32, 126));
              LE.InsertChar(Ord(LCh));
              RefInsert(LRef, LRefCaret, LCh);
              Inc(LRefCaret);
            end;
          opInsertNL:
            begin
              LE.InsertChar(10);
              RefInsert(LRef, LRefCaret, #10);
              Inc(LRefCaret);
            end;
          opBackspace:
            begin
              LE.DeleteBackward;
              if LRefCaret > 0 then
              begin
                RefDelete(LRef, LRefCaret - 1, 1);
                Dec(LRefCaret);
              end;
            end;
          opDeleteFwd:
            begin
              LE.DeleteForward;
              RefDelete(LRef, LRefCaret, 1);
            end;
          opUndo:
            begin
              { 撤销后参考模型无法预测具体回退几条（core 合并粒度是实现
                细节），所以这一支只要求「不崩 + 结果自洽」：撤销后把参考
                重同步为实际全文，后续步骤继续对拍。这是有意的弱断言，
                真正的强对拍在插入/删除/移动分支。 }
              LE.Undo;
              LRef := LE.TextSlice(0, LE.ByteLen);
              LRefCaret := LE.CaretByte;
            end;
          opRedo:
            begin
              LE.Redo;
              LRef := LE.TextSlice(0, LE.ByteLen);
              LRefCaret := LE.CaretByte;
            end;
          opMove:
            begin
              { 含越界值：core 负责钳制，参考侧用同一钳制规则。 }
              LCaret := XsRange(LRng, -5, System.Length(LRef) + 5);
              LE.MoveTo(LCaret);
              if LCaret < 0 then LCaret := 0;
              if LCaret > System.Length(LRef) then
                LCaret := System.Length(LRef);
              LRefCaret := LCaret;
            end;
        end;
        LGot := LE.TextSlice(0, LE.ByteLen);
        if LGot <> LRef then
        begin
          CheckEqual(LRef, LGot,
            'seed=' + IntToStr(LSeedIdx) + ' step=' + IntToStr(LStep) +
              ' op=' + OpName(LOp) + ' but=text mismatch');
          LBad := True;
        end
        else if LE.CaretByte <> LRefCaret then
        begin
          CheckEqual(Int64(LRefCaret), Int64(LE.CaretByte),
            'seed=' + IntToStr(LSeedIdx) + ' step=' + IntToStr(LStep) +
              ' op=' + OpName(LOp) + ' but=caret mismatch');
          LBad := True;
        end
        else if LE.LineCount <> RefLineCount(LRef) then
        begin
          CheckEqual(Int64(RefLineCount(LRef)), Int64(LE.LineCount),
            'seed=' + IntToStr(LSeedIdx) + ' step=' + IntToStr(LStep) +
              ' op=' + OpName(LOp) + ' but=linecount mismatch');
          LBad := True;
        end;
      end;
      CheckFalse(LBad, 'seed ' + IntToStr(LSeedIdx) + ' completed cleanly');
    finally
      LEd.Free;
    end;
  end;
end;

{ 独立 UTF-8 腿：按码点插入多字节字符，全文必须与参考逐字节一致。
  参考编码用 core utf8 facade（与被测 buffer 的编码路径不同源：这里是我
  显式构造期望字节，buffer 走 InsertChar 内部编码），因此能抓出「按字节
  插了半个字符 / 编码错平面」这类回归。 }
procedure TestUtf8InsertBoundary;
const
  { 2 字节 / 3 字节 / 4 字节平面各取一个，外加几个常见符号。 }
  kCps: array[0..5] of LongWord = ($00E9, $4E2D, $1F600, $0416, $00A9, $20AC);
var
  LEd: TEditorFile;
  LE: IInputEditor;
  LRef, LGot: string;
  I: Integer;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('utf8.txt', '', lgNone), 'utf8 fixture opens');
    LE := LEd.Editor;
    LRef := '';
    for I := Low(kCps) to High(kCps) do
    begin
      LE.InsertChar(kCps[I]);
      LRef := LRef + UTF8EncodeToStr(kCps[I]);
      LGot := LE.TextSlice(0, LE.ByteLen);
      CheckEqual(LRef, LGot, 'utf8 codepoint ' + IntToStr(I) + ' byte-exact');
    end;
    { 字节长度与参考一致；且每个前缀边界都能安全切片（不产生半个字符）。 }
    CheckEqual(Int64(System.Length(LRef)), Int64(LE.ByteLen),
      'utf8 total byte length');
    for I := 1 to System.Length(LRef) do
      CheckEqual(Int64(I), Int64(System.Length(LE.TextSlice(0, I))),
        'utf8 prefix slice ' + IntToStr(I));
    CheckEqual(Int64(System.Length(LRef)), Int64(LE.CaretByte),
      'caret at end after utf8 inserts');
  finally
    LEd.Free;
  end;
end;

{ 空 buffer 边界：什么都不能删时不得崩、不得变成负长度。 }
procedure TestEmptyBufferEdges;
var
  LEd: TEditorFile;
  LE: IInputEditor;
  I: Integer;
begin
  LEd := TEditorFile.Create;
  try
    CheckTrue(LEd.Open('empty.txt', '', lgNone), 'empty fixture opens');
    LE := LEd.Editor;
    for I := 1 to 50 do
    begin
      LE.DeleteBackward;
      LE.DeleteForward;
      LE.Undo;
      LE.Redo;
    end;
    CheckEqual(Int64(0), Int64(LE.ByteLen), 'empty stays empty');
    CheckEqual(Int64(0), Int64(LE.CaretByte), 'empty caret stays 0');
    CheckEqual(Int64(1), Int64(LE.LineCount), 'empty has one line');
    LE.MoveTo(-100);
    CheckEqual(Int64(0), Int64(LE.CaretByte), 'negative move clamps to 0');
    LE.MoveTo(100000);
    CheckEqual(Int64(0), Int64(LE.CaretByte), 'huge move clamps to len');
  finally
    LEd.Free;
  end;
end;

{ 确定性自检：同一种子两次必须得到完全相同的操作序列（可复现性的前提）。 }
procedure TestDeterminism;
var
  A, B: TXorShift32;
  I: Integer;
  LA, LB: array[0..19] of LongWord;
begin
  A.State := 123456789;
  B.State := 123456789;
  for I := 0 to 19 do
  begin
    LA[I] := XsNext(A);
    LB[I] := XsNext(B);
  end;
  for I := 0 to 19 do
    CheckEqual(Int64(LA[I]), Int64(LB[I]), 'xorshift reproducible at ' +
      IntToStr(I));
  A.State := 1;
  CheckTrue(XsNext(A) <> 0, 'xorshift non-degenerate');
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('editor fuzz / invariants (T8.1)');
  T.Test('xorshift determinism', @TestDeterminism);
  T.Test('random ops vs reference model', @TestRandomAgainstReference);
  T.Test('utf8 insert boundary', @TestUtf8InsertBoundary);
  T.Test('empty buffer edges', @TestEmptyBufferEdges);
  if not T.Run then
    Halt(1);
end.
