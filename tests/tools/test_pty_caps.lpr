program test_pty_caps;

{ LR-69: real PTY child gets RLIMIT_CPU via prlimit; a busy loop must be
  terminated by the kernel cap, not by a test-side kill. }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.test,
  nextpas.core.base,
  nextpas.core.platform.env,
  nextpas.core.time,
  code888.tools.exec;

procedure TestCpuCap;
var
  S: TTerminalSession;
  V: TTerminalView;
  Deadline: QWord;
begin
  platform_env_set('CODE888_PTY_CPU_SEC', PAnsiChar(AnsiString('1')));
  S := TerminalSessionCreate('cap1', '/bin/sh',
    ['-c', 'while :; do :; done'], '/tmp', 80, 24);
  try
    Deadline := GetTickCount64 + 8000;
    repeat
      V := S.Snapshot;
      if TerminalStateIsFinal(V.State) then
        Break;
      MsSleep(50);
    until GetTickCount64 >= Deadline;
    CheckTrue(TerminalStateIsFinal(V.State), 'pty cpu cap terminated child');
  finally
    S.Free;
    platform_env_unset('CODE888_PTY_CPU_SEC');
  end;
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('LR-69 PTY caps');
  T.Test('cpu cap', @TestCpuCap);
  if not T.Run then
    Halt(1);
end.
