{ 探针：NewSessionId 在同毫秒连续调用下的碰撞率（只读，不写仓）。
  用法：编译后直接运行；输出 collisions=<n> of <total>。
  证据用途：为「同一毫秒内两次 fork 互相覆盖」提供可复现的量化依据。 }
program session_id_collision;
{$mode objfpc}{$H+}
uses
  nextpas.core.base, code888.session;
const
  N = 200;
var
  I, J, Collisions, AdjacentDup: Integer;
  Ids: array[0..N-1] of string;
begin
  Collisions := 0;
  AdjacentDup := 0;
  for I := 0 to N - 1 do
  begin
    Ids[I] := NewSessionId;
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
