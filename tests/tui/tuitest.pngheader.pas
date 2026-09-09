{ 最小 PNG 头（签名 + IHDR 宽高）：TUI 图片门测共享夹具。 }
unit tuitest.pngheader;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

function TestPngHeader(AWidth, AHeight: Integer): TBytes;

implementation

function TestPngHeader(AWidth, AHeight: Integer): TBytes;
begin
  Result := nil;
  SetLength(Result, 24);
  Result[0] := $89; Result[1] := $50; Result[2] := $4E; Result[3] := $47;
  Result[4] := $0D; Result[5] := $0A; Result[6] := $1A; Result[7] := $0A;
  Result[8] := 0; Result[9] := 0; Result[10] := 0; Result[11] := 13;
  Result[12] := Ord('I'); Result[13] := Ord('H'); Result[14] := Ord('D');
  Result[15] := Ord('R');
  Result[16] := (AWidth shr 24) and $FF; Result[17] := (AWidth shr 16) and $FF;
  Result[18] := (AWidth shr 8) and $FF; Result[19] := AWidth and $FF;
  Result[20] := (AHeight shr 24) and $FF; Result[21] := (AHeight shr 16) and $FF;
  Result[22] := (AHeight shr 8) and $FF; Result[23] := AHeight and $FF;
end;

end.