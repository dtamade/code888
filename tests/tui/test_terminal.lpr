program test_terminal;

{$mode objfpc}{$H+}

uses
  nextpas.core.test,
  code888.tui.terminal;

procedure TestGuardPair;
var
  G: TTuiTerminalGuard;
begin
  G.Init;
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
  G.Init;
  G.Enter;
  CheckTrue(G.FEntered, 'entered before exception');
  try
    raise Exception.Create('boom');
  except
    G.Leave;
  end;
  CheckFalse(G.FEntered, 'left on exception via finally Leave');
  // Done auto-leaves if still entered
  G.Init;
  G.Enter;
  CheckTrue(G.FEntered, 'entered again');
  G.Done;
  CheckFalse(G.FEntered, 'Done auto-leaves when entered');
end;

{ K14 光标谁画谁清：属主登记 + 非属主不可清 + 属主可清 }
procedure TestCursorWhoDrawsClears;
var
  C: TTerminalCursor;
begin
  C.Init;
  CheckFalse(C.Visible, 'initial hidden');
  CheckFalse(C.Draw(''), 'empty owner rejected');
  CheckFalse(C.Visible, 'still hidden after empty draw');
  CheckTrue(C.Draw('composer'), 'composer draws');
  CheckTrue(C.Visible, 'visible after draw');
  CheckEqual('composer', C.Owner, 'owner recorded');
  CheckFalse(C.Clear('statusbar'), 'non-owner cannot clear');
  CheckTrue(C.Visible, 'still visible after foreign clear');
  CheckTrue(C.Clear('composer'), 'owner clears');
  CheckFalse(C.Visible, 'hidden after owner clear');
  CheckEqual('', C.Owner, 'owner released');
  CheckFalse(C.Clear('composer'), 'clear when hidden is no-op');
end;

var
  Suite: TTestSuite;
begin
  Suite := TTestSuite.Create('terminal-guard');
  Suite.Test('Guard.Enter.Leave pair', @TestGuardPair);
  Suite.Test('Guard.Leave on exception', @TestGuardException);
  Suite.Test('Cursor.who-draws-clears (K14)', @TestCursorWhoDrawsClears);
  if not Suite.Run then
    Halt(1);
end.
