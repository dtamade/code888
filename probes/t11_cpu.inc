{**
 * T-11 探针共用：进程 CPU 自计（/proc/self/stat，utime+stime，USER_HZ=100）。
 *
 * 为什么不用时钟：T-11 反回归门按「解析+折叠 CPU ≤195 ms」度量，
 * 高负载机器上 wall 含调度等待/IO 等待；只有 utime+stime 是与基线同口径的量。
 *
 * 解析要点：第 2 字段是进程名（可含空格与 ')'），故字段从**最后一个 ')'**
 * 之后起切；'(' 之后的首个 token 即字段 3（state），第 14/15 token 即
 * utime/stime。不做 RTL 依赖（不 uses SysUtils），数字手工累积。
 *}
function SelfCpuTicks: Int64;
var
  S, Tok: string;
  I, P, L, F, D: Integer;
  V, Acc: Int64;
begin
  S := ReadFileText('/proc/self/stat');
  L := Length(S);
  P := 0;
  for I := L downto 1 do
    if S[I] = ')' then
    begin
      P := I;
      Break;
    end;
  V := 0;
  Tok := '';
  F := 2;
  for I := P + 1 to L + 1 do
  begin
    if (I > L) or (S[I] = ' ') then
    begin
      if Tok <> '' then
      begin
        Acc := 0;
        for D := 1 to Length(Tok) do
          if (Tok[D] >= '0') and (Tok[D] <= '9') then
            Acc := Acc * 10 + (Ord(Tok[D]) - Ord('0'));
        Inc(F);
        if F = 14 then
          V := Acc
        else if F = 15 then
        begin
          V := V + Acc;
          Break;
        end;
        Tok := '';
      end;
    end
    else
      Tok := Tok + S[I];
  end;
  Result := V;
end;

function SelfCpuMs: Double; inline;
begin
  Result := SelfCpuTicks * 10.0;
end;
