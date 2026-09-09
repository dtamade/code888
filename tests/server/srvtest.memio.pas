{ 服务器门测共享内存传输夹具：输入缓冲 + 输出采集 + 读写位。
  MemRead/MemWrite 签名匹配传输层回调位，可直接取地址传入。 }
unit srvtest.memio;

{$mode objfpc}{$H+}

interface

var
  GInBuf: string;
  GOutBuf: string;
  GInPos: Integer;
  GOutPos: Integer;

function MemRead(var ABuf; const ACount: SizeUInt): SizeUInt;
function MemWrite(const ABuf; const ACount: SizeUInt): SizeUInt;
procedure ResetMemIo(const AInput: string);

implementation

function MemRead(var ABuf; const ACount: SizeUInt): SizeUInt;
var
  N: SizeUInt;
begin
  N := ACount;
  if (GInPos - 1 + N) > SizeUInt(Length(GInBuf)) then
    N := Length(GInBuf) - (GInPos - 1);
  Move(GInBuf[GInPos], ABuf, N);
  Inc(GInPos, Integer(N));
  Result := N;
end;

function MemWrite(const ABuf; const ACount: SizeUInt): SizeUInt;
var
  I: Integer;
  P: PByte;
begin
  SetLength(GOutBuf, Length(GOutBuf) + Integer(ACount));
  P := PByte(@ABuf);
  for I := 0 to Integer(ACount) - 1 do
    GOutBuf[Length(GOutBuf) - Integer(ACount) + I + 1] := AnsiChar(P[I]);
  Result := ACount;
end;

procedure ResetMemIo(const AInput: string);
begin
  GInBuf := AInput;
  GOutBuf := '';
  GInPos := 1;
  GOutPos := 1;
end;

end.