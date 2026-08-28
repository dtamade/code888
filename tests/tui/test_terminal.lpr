program test_terminal;

{$mode objfpc}{$H+}

uses
  nextpas.core.test,
  code888.tui.terminal;

procedure TestGuardPair;
var
  G: TTuiTerminalGuard;
begin
  G := Default(TTuiTerminalGuard);
  CheckFalse(G.FEntered, 'initial not entered');
  G.Enter;
  CheckTrue(G.FEntered, 'entered after Enter');
  G.Enter;
  CheckTrue(G.FEntered, 'idempotent Enter still entered');
  G.Leave;
  CheckFalse(G.FEntered, 'left after Leave');
  G.Leave;
  CheckFalse(G.FEntered, 'idempotent Leave still not entered');
  G.Done;
  CheckFalse(G.FEntered, 'Done without enter stays not entered');
end;

procedure TestGuardException;
var
  G: TTuiTerminalGuard;
begin
  G := Default(TTuiTerminalGuard);
  G.Enter;
  CheckTrue(G.FEntered, 'entered before exception');
  try
    raise Exception.Create('boom');
  except
    G.Leave;
  end;
  CheckFalse(G.FEntered, 'left on exception via finally Leave');
  // Done auto-leaves if still entered
  G := Default(TTuiTerminalGuard);
  G.Enter;
  CheckTrue(G.FEntered, 'entered again');
  G.Done;
  CheckFalse(G.FEntered, 'Done auto-leaves when entered');
end;

var
  Suite: TTestSuite;
begin
  Suite := TTestSuite.Create('terminal-guard');
  Suite.Test('Guard.Enter.Leave pair', @TestGuardPair);
  Suite.Test('Guard.Leave on exception', @TestGuardException);
  if not Suite.Run then
    Halt(1);
end.
