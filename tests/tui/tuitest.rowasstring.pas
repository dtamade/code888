{ Buffer 整行 glyph 串：TUI 行断言共享夹具。 }
unit tuitest.rowasstring;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell;

function RowAsString(ABuf: TBuffer; AY: Integer): string;

implementation

function RowAsString(ABuf: TBuffer; AY: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to ABuf.Width - 1 do
    Result := Result + CellGlyphAsString(ABuf.CellAt(I, AY)^);
end;

end.