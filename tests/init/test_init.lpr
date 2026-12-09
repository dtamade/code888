program test_init;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  code888.cli.initops;

var
  T: TTestSuite;

procedure TestExistingGuard;
var
  P: TInitProbe;
begin
  P := Default(TInitProbe);
  P.HasConfig := True;
  P.IsTTY := True;
  CheckEqual(Ord(idExisting), Ord(DecideInit(P)), 'existing no force');
  P.Force := True;
  CheckEqual(Ord(idCreateFake), Ord(DecideInit(P)), 'existing force creates');
end;

procedure TestNoTTY;
var
  P: TInitProbe;
begin
  P := Default(TInitProbe);
  P.NonInteractive := False;
  P.IsTTY := False;
  CheckEqual(Ord(idNoTTY), Ord(DecideInit(P)), 'interactive needs tty');
  P.NonInteractive := True;
  CheckEqual(Ord(idCreateFake), Ord(DecideInit(P)), 'noninteractive no tty');
end;

procedure TestProviderMatrix;
var
  P: TInitProbe;
begin
  P := Default(TInitProbe);
  P.IsTTY := True;
  P.Provider := 'openai';
  P.Online := True;
  CheckEqual(Ord(idCreateReal), Ord(DecideInit(P)), 'real provider');
  P.Provider := 'bogus';
  CheckEqual(Ord(idBadProvider), Ord(DecideInit(P)), 'unknown provider');
  P.Provider := 'fake';
  P.Offline := True;
  CheckEqual(Ord(idCreateFake), Ord(DecideInit(P)), 'fake offline allowed');
end;

procedure TestOfflineReal;
var
  P: TInitProbe;
begin
  P := Default(TInitProbe);
  P.IsTTY := True;
  P.Provider := 'gemini';
  P.Offline := True;
  CheckEqual(Ord(idOffline), Ord(DecideInit(P)), 'offline real rejected');
  P.NonInteractive := True;
  CheckEqual(Ord(idCreateReal), Ord(DecideInit(P)), 'noninteractive real bypasses probe');
end;

procedure TestProfileMatrix;
var
  P: TInitProbe;
begin
  Check(InitProfileValid('workspace'), 'workspace valid');
  Check(InitProfileValid(' full-access '), 'trimmed full-access valid');
  Check(InitProfileValid('read-only'), 'read-only valid');
  Check(not InitProfileValid('bogus'), 'bogus invalid');
  P := Default(TInitProbe);
  P.IsTTY := True;
  P.Profile := 'bogus';
  CheckEqual(Ord(idBadProfile), Ord(DecideInit(P)), 'bad profile decision');
end;

procedure TestProviderAliases;
var
  P: TInitProbe;
begin
  P := Default(TInitProbe);
  P.IsTTY := True;
  P.Provider := 'claude';
  CheckEqual(Ord(idCreateReal), Ord(DecideInit(P)), 'claude alias real');
  P.Provider := 'replay';
  CheckEqual(Ord(idCreateFake), Ord(DecideInit(P)), 'replay builtin');
end;

begin
  T := TTestSuite.Create('code888.cli.init');
  T.Test('existing config guard', @TestExistingGuard);
  T.Test('TTY requirement', @TestNoTTY);
  T.Test('provider matrix', @TestProviderMatrix);
  T.Test('offline real provider', @TestOfflineReal);
  T.Test('profile matrix', @TestProfileMatrix);
  T.Test('provider aliases', @TestProviderAliases);
  if not T.Run then
    Halt(1);
end.
