unit code888.tui.dirty;

{**
 * 脏行位图单源（0≤Y<64 守卫）。
 * core TBuffer.DirtyRows 为 QWord 位图（仅前 64 行），`QWord(1) shl 64 =0` 且
 * `shl 负数` 未定义需双侧守卫；守卫失败时靠 DiffInto memcmp 兜底正确但失速。
 * 供 tui.render / tui.session 共享，避免跨单元 Y<64 双写分散。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.buffer;

procedure TuiMarkDirty(ABuf: TBuffer; AY: Integer); inline;

implementation

procedure TuiMarkDirty(ABuf: TBuffer; AY: Integer); inline;
begin
  if (AY >= 0) and (AY < 64) then
    ABuf.DirtyRows := ABuf.DirtyRows or (QWord(1) shl AY);
end;

end.
