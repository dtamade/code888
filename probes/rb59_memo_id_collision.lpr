{ 探针：MemoIdNew 在紧邻调用下的碰撞率（只读仓）。
  证据用途：证明「同毫秒两次保存备忘录互相覆盖」——与 RB59 会话 id 同根同形。
  用法：编译后直接运行；判据 collisions 必须为 0。
  历史：旧签名 MemoIdNew(ATsCompact, ATick) 由调用方传 GetTickCount64 mod 1000000，
  实测 200 次紧邻调用撞 199 次；新签名无参、唯一性自持。 }
program rb59_memo_id_collision;
{$mode objfpc}{$H+}
uses
  nextpas.core.base, code888.tui.memo;
const
  N = 200;
var
  I, J, Collisions, AdjacentDup: Integer;
  Ids: array[0..N - 1] of string;
begin
  Collisions := 0;
  AdjacentDup := 0;
  for I := 0 to N - 1 do
  begin
    Ids[I] := MemoIdNew;
    for J := 0 to I - 1 do
      if Ids[J] = Ids[I] then
      begin
        Inc(Collisions);
        if J = I - 1 then
          Inc(AdjacentDup);
        Break;
      end;
  end;
  WriteLn('total=', N);
  WriteLn('collisions=', Collisions);
  WriteLn('adjacent_duplicates=', AdjacentDup);
  WriteLn('sample=', Ids[0]);
end.
