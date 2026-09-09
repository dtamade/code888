unit code888.tui.terminal;

{$mode objfpc}{$H+}

interface

type
  TTuiTerminalGuard = object
    FEntered: Boolean;
    constructor Init;
    procedure Enter;
    procedure Leave;
    destructor Done;
  end;

implementation

uses
  nextpas.core.tui.terminal;

constructor TTuiTerminalGuard.Init;
begin
  FEntered := False;
end;

procedure TTuiTerminalGuard.Enter;
begin
  if FEntered then
    Exit;
  FEntered := True;
end;

procedure TTuiTerminalGuard.Leave;
begin
  if not FEntered then
    Exit;
  FEntered := False;
end;

destructor TTuiTerminalGuard.Done;
begin
  if FEntered then
    Leave;
end;

end.
