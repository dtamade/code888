program hello;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  code888.session;

var
  Sess: TSession;
  Home, WKey: string;
begin
  Home := Code888Home;
  WKey := EncodeWorkspaceKey(GetCwd);
  Sess := OpenOrCreateSession(Home, GetCwd, 'hello-example');
  try
    WriteLn('session ', Sess.Id, ' dir=', Sess.PersistDir,
      ' messages=', Sess.MessageCount, ' events=', Sess.EventCount);
    Sess.AppendUserText('hello from examples/hello.pas');
    WriteLn('appended user text, now messages=', Sess.MessageCount);
  finally
    Sess.Free;
  end;
end.
