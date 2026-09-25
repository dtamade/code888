program hello;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.fs,
  code888.protocol,
  code888.session;

var
  Sess: TSession;
  Home, Cwd, WKey: string;
begin
  Home := Code888Home;
  Cwd := GetCwd;
  WKey := EncodeWorkspaceKey(Cwd);
  Sess := OpenOrCreateSession(Home, Cwd, 'hello-example');
  try
    WriteLn('session ', Sess.Id, ' dir=', Sess.PersistDir,
      ' wkey=', WKey,
      ' messages=', Sess.MessageCount(), ' events=', Sess.EventCount());
    Sess.RecordMessage(
      MakeTextMessage(Sess.NextId('msg'), mrUser, 'hello from examples/hello.pas'),
      'examples');
    WriteLn('appended user text, now messages=', Sess.MessageCount());
  finally
    Sess.Free;
  end;
end.
