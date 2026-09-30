unit code888.tui.dirty;

{**
 * 脏行标记单源：QWord 位图（行 <64 fast-path）+ 显式集合（任意高度权威）。
 * core TBuffer.DirtyRows 仅覆盖前 64 行（`QWord(1) shl 64 =0`，`shl 负数`未定义）；
 * 高行（≥64）由 TTuiDirtySet 显式记录（按 64 分字；grow-only，清零留容，稳态零分配）。
 * 供 tui.render / tui.session 共享，避免跨单元 Y<64 双写分散。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.buffer;

type
  { 显式脏集合：Words[W] 覆盖行 [W*64, W*64+63]；权威覆盖任意高度。
    QWord DirtyRows 仅为行 <64 的 core DiffInto 加速（fast-path）。 }
  TTuiDirtySet = record
    Words: array of QWord;
  end;

{ 旧路径：仅 QWord fast-path（行 <64；越界/负值/nil 无操作）。 }
procedure TuiMarkDirty(ABuf: TBuffer; AY: Integer); inline;

{ 全高度：QWord fast-path（行 <64）+ 显式集合（任意 AY≥0）。
  render/session 直写 cell 后的迁移目标。
  注：core TBuffer.MarkRowDirty 为私有（SetString 系内部标脏）；
  外部直写（cursor 反转 / ▀ cell 直写）走本口显式记账，
  与 core IsRowDirty/ClearDirtyRows 同口径。 }
procedure TuiMarkDirtyFull(ABuf: TBuffer; var ASet: TTuiDirtySet; AY: Integer);

{ 显式集合原语：Ensure 按高度预扩（只增不减）；Mark 标记任意 AY≥0
  （缺容即扩，稳态零分配）；IsMarked 查询（只读零分配）；
  Clear 清零留容（帧间复用）。负值/超容一律 fail-closed 无操作。 }
procedure TuiDirtyEnsure(var ASet: TTuiDirtySet; AHeight: Integer);
procedure TuiDirtyMark(var ASet: TTuiDirtySet; AY: Integer);
function TuiDirtyIsMarked(const ASet: TTuiDirtySet; AY: Integer): Boolean; inline;
procedure TuiDirtyClear(var ASet: TTuiDirtySet); inline;

implementation

procedure TuiMarkDirty(ABuf: TBuffer; AY: Integer); inline;
begin
  if (ABuf <> nil) and (AY >= 0) and (AY < 64) then
    ABuf.DirtyRows := ABuf.DirtyRows or (QWord(1) shl AY);
end;

procedure TuiDirtyEnsure(var ASet: TTuiDirtySet; AHeight: Integer);
var
  LNeed, LOld, I: Integer;
begin
  if AHeight <= 0 then
    Exit;
  LNeed := (AHeight + 63) shr 6;
  LOld := System.Length(ASet.Words);
  if LNeed <= LOld then
    Exit;
  System.SetLength(ASet.Words, LNeed);
  for I := LOld to LNeed - 1 do
    ASet.Words[I] := 0;
end;

procedure TuiDirtyMark(var ASet: TTuiDirtySet; AY: Integer);
var
  W: Integer;
begin
  if AY < 0 then
    Exit;
  TuiDirtyEnsure(ASet, AY + 1);
  { AY = MaxInt 时 AY+1 上溢，Ensure 无操作；二次守卫 fail-closed。 }
  W := AY shr 6;
  if W >= System.Length(ASet.Words) then
    Exit;
  ASet.Words[W] := ASet.Words[W] or (QWord(1) shl (AY and 63));
end;

function TuiDirtyIsMarked(const ASet: TTuiDirtySet; AY: Integer): Boolean; inline;
begin
  if AY < 0 then
    Exit(False);
  if (AY shr 6) >= System.Length(ASet.Words) then
    Exit(False);
  Result := (ASet.Words[AY shr 6] and (QWord(1) shl (AY and 63))) <> 0;
end;

procedure TuiDirtyClear(var ASet: TTuiDirtySet); inline;
var
  I: Integer;
begin
  for I := 0 to System.Length(ASet.Words) - 1 do
    ASet.Words[I] := 0;
end;

procedure TuiMarkDirtyFull(ABuf: TBuffer; var ASet: TTuiDirtySet; AY: Integer);
begin
  if (ABuf = nil) or (AY < 0) then
    Exit;
  if AY < 64 then
    ABuf.DirtyRows := ABuf.DirtyRows or (QWord(1) shl AY);
  TuiDirtyMark(ASet, AY);
end;

end.
