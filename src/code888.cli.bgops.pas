{ cli.bgops — R01 background session lifecycle.

  `code888 bg list|start|logs|attach|stop|rm|respawn|send` talks to the daemon
  over the existing JSON-RPC surface; a job is daemon-scoped and survives the
  client process exiting. }
unit code888.cli.bgops;

{$I nextpas.core.settings.inc}

interface

uses
  code888.config;

function CliBg(const ARest: array of string; const Fmt: string): Integer;

implementation

uses
  nextpas.core.base,
  nextpas.core.time,
  nextpas.core.fs,
  nextpas.core.platform.env,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.json.builder,
  nextpas.core.text.conv,
  code888.cli.base,
  code888.cli.sessionops;

function JsonField(const ARoot: TJsonValue; const AKey: string): TJsonValue;
begin
  Result := ARoot.ObjectGet(AKey);
end;

function StrField(const ARoot: TJsonValue; const AKey: string): string;
var
  V: TJsonValue;
begin
  Result := '';
  V := JsonField(ARoot, AKey);
  if V.IsValid and (V.Kind = jnkString) then
    Result := V.AsStr.ToString;
end;

function IntField(const ARoot: TJsonValue; const AKey: string; ADefault: Int64): Int64;
var
  V: TJsonValue;
begin
  Result := ADefault;
  V := JsonField(ARoot, AKey);
  if V.IsValid and (V.Kind = jnkInt) then
    Result := V.AsInt;
end;

function ResultRoot(const AJson: string; out ADoc: IJsonDocument): TJsonValue;
begin
  ADoc := JsonParse(AJson);
  if ADoc.HasError or (not ADoc.Root.IsObject) then
    Exit(Default(TJsonValue));
  Result := ADoc.Root;
end;

function CallBg(const AMethod, AParams: string; out AResult, AErr: string;
  out ACode: Integer): Boolean;
begin
  Result := BpCall(AMethod, AParams, '', 0, False, AResult, AErr, ACode);
end;

function ParamsStart(const ASession, AText, ARoot: string): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('sessionId'); B.Str(ASession);
  B.Key('text'); B.Str(AText);
  B.Key('root'); B.Str(ARoot);
  B.EndObject;
  Result := B.ToString;
end;

function ParamsJob(const AJobId: string; AAfter: Int64; AHasAfter: Boolean): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(160);
  B.BeginObject;
  B.Key('jobId'); B.Str(AJobId);
  if AHasAfter then
  begin
    B.Key('after'); B.Int(AAfter);
  end;
  B.EndObject;
  Result := B.ToString;
end;

function PrintJobPlain(const AJob: TJsonValue; const APrefix: string): Boolean;
begin
  Result := AJob.IsValid and AJob.IsObject;
  if not Result then
    Exit;
  WriteLn(APrefix,
    ' jobId=', StrField(AJob, 'jobId'),
    ' state=', StrField(AJob, 'state'),
    ' session=', StrField(AJob, 'sessionId'),
    ' frames=', IntToStr(IntField(AJob, 'frameCount', 0)),
    ' started=', StrField(AJob, 'startedAt'));
end;

function PrintJobListPlain(const AJson: string): Boolean;
var
  Doc: IJsonDocument;
  Root, Jobs, Job: TJsonValue;
  I: Integer;
begin
  Result := False;
  Root := ResultRoot(AJson, Doc);
  if not Root.IsValid then
    Exit;
  Jobs := JsonField(Root, 'jobs');
  if not (Jobs.IsValid and Jobs.IsArray) then
    Exit;
  for I := 0 to Integer(Jobs.ArrayLen) - 1 do
  begin
    Job := Jobs.ArrayGet(I);
    PrintJobPlain(Job, 'bg');
  end;
  Result := True;
end;

function PrintFramesPlain(const AJson: string; out ACursor: Int64;
  out AState: string): Boolean;
var
  Doc: IJsonDocument;
  Root, Job, Frames, FrameObj, FrameJson: TJsonValue;
  I: Integer;
begin
  Result := False;
  ACursor := 0;
  AState := '';
  Root := ResultRoot(AJson, Doc);
  if not Root.IsValid then
    Exit;
  Job := JsonField(Root, 'job');
  if Job.IsValid then
    AState := StrField(Job, 'state');
  ACursor := IntField(Root, 'cursor', 0);
  Frames := JsonField(Root, 'frames');
  if not (Frames.IsValid and Frames.IsArray) then
    Exit;
  for I := 0 to Integer(Frames.ArrayLen) - 1 do
  begin
    FrameObj := Frames.ArrayGet(I);
    FrameJson := JsonField(FrameObj, 'frame');
    if FrameJson.IsValid then
      WriteLn(FrameJson.RawSlice.ToString)
    else
      WriteLn(FrameObj.RawSlice.ToString);
  end;
  Result := True;
end;

function IsTerminalState(const AState: string): Boolean;
begin
  Result := (AState = 'completed') or (AState = 'failed') or
    (AState = 'cancelled') or (AState = 'interrupted');
end;

function CliBgList(const Fmt: string): Integer;
var
  Res, Err: string;
  Code: Integer;
begin
  if not CallBg('code888/bg/list', '{}', Res, Err, Code) then
  begin
    WriteLn(StdErr, 'error: bg list: daemon: ', Err);
    Exit(BpErrToExit(Code));
  end;
  if Fmt = 'json' then
    WriteLn(Res)
  else if not PrintJobListPlain(Res) then
  begin
    WriteLn(StdErr, 'error: bg list: daemon: bad result shape');
    Exit(2);
  end;
  Result := 0;
end;

function CliBgStart(const ASession, AText, ARoot, AFmt: string): Integer;
var
  Res, Err: string;
  Code: Integer;
  Doc: IJsonDocument;
  Root, Job: TJsonValue;
begin
  if not CallBg('code888/bg/start', ParamsStart(ASession, AText, ARoot),
    Res, Err, Code) then
  begin
    WriteLn(StdErr, 'error: bg start: daemon: ', Err);
    Exit(BpErrToExit(Code));
  end;
  if AFmt = 'json' then
    WriteLn(Res)
  else
  begin
    Root := ResultRoot(Res, Doc);
    if not Root.IsValid then
    begin
      WriteLn(StdErr, 'error: bg start: daemon: bad result shape');
      Exit(2);
    end;
    Job := JsonField(Root, 'job');
    if not PrintJobPlain(Job, 'bg') then
    begin
      WriteLn(StdErr, 'error: bg start: daemon: bad result shape');
      Exit(2);
    end;
  end;
  Result := 0;
end;

function CliBgFollow(const AJobId: string; AAfter: Int64; AFmt: string;
  AFollow: Boolean): Integer;
var
  Res, Err, State: string;
  Code, Guard: Integer;
  Cursor, NextCursor: Int64;
begin
  Cursor := AAfter;
  Guard := 0;
  repeat
    if not CallBg('code888/bg/logs', ParamsJob(AJobId, Cursor, True),
      Res, Err, Code) then
    begin
      WriteLn(StdErr, 'error: bg logs: daemon: ', Err);
      Exit(BpErrToExit(Code));
    end;
    if AFmt = 'json' then
      WriteLn(Res)
    else if not PrintFramesPlain(Res, NextCursor, State) then
    begin
      WriteLn(StdErr, 'error: bg logs: daemon: bad result shape');
      Exit(2);
    end;
    Cursor := NextCursor;
    if not AFollow then
      Exit(0);
    if IsTerminalState(State) then
      Exit(0);
    Inc(Guard);
    if Guard > 36000 then
    begin
      WriteLn(StdErr, 'error: bg attach: follow timeout');
      Exit(2);
    end;
    MsSleep(100);
  until False;
end;

function CliBgOneJob(const ACommand, AJobId, AFmt: string): Integer;
var
  Res, Err: string;
  Code: Integer;
  Doc: IJsonDocument;
  Root, Job: TJsonValue;
begin
  if not CallBg('code888/bg/' + ACommand, ParamsJob(AJobId, 0, False),
    Res, Err, Code) then
  begin
    WriteLn(StdErr, 'error: bg ', ACommand, ': daemon: ', Err);
    Exit(BpErrToExit(Code));
  end;
  if AFmt = 'json' then
    WriteLn(Res)
  else
  begin
    Root := ResultRoot(Res, Doc);
    if not Root.IsValid then
    begin
      WriteLn(StdErr, 'error: bg ', ACommand, ': daemon: bad result shape');
      Exit(2);
    end;
    if ACommand = 'rm' then
      WriteLn('removed ', AJobId)
    else
    begin
      Job := JsonField(Root, 'job');
      if not PrintJobPlain(Job, 'bg') then
      begin
        WriteLn(StdErr, 'error: bg ', ACommand, ': daemon: bad result shape');
        Exit(2);
      end;
    end;
  end;
  Result := 0;
end;

function CliBgSend(const AJobId, AText, AFmt: string): Integer;
var
  Res, Err, State, Sess, Root: string;
  Code: Integer;
  Doc: IJsonDocument;
  R, Job: TJsonValue;
begin
  if not CallBg('code888/bg/logs', ParamsJob(AJobId, 0, False),
    Res, Err, Code) then
  begin
    WriteLn(StdErr, 'error: bg send: daemon: ', Err);
    Exit(BpErrToExit(Code));
  end;
  R := ResultRoot(Res, Doc);
  if not R.IsValid then
  begin
    WriteLn(StdErr, 'error: bg send: daemon: bad result shape');
    Exit(2);
  end;
  Job := JsonField(R, 'job');
  State := StrField(Job, 'state');
  if not IsTerminalState(State) then
  begin
    WriteLn(StdErr, 'error: bg send: job still running');
    Exit(1);
  end;
  Sess := StrField(Job, 'sessionId');
  Root := StrField(Job, 'root');
  Result := CliBgStart(Sess, AText, Root, AFmt);
end;

function CliBg(const ARest: array of string; const Fmt: string): Integer;
var
  Cmd, Sess, Text, Root, JobId, Addr, Err: string;
  I, N: Integer;
  After: Int64;
  HasAfter, Follow, SeenSession, SeenText, SeenRoot, SeenAfter: Boolean;
  V: string;
begin
  Cmd := '';
  Sess := '';
  Text := '';
  Root := '';
  JobId := '';
  After := 0;
  HasAfter := False;
  Follow := False;
  SeenSession := False;
  SeenText := False;
  SeenRoot := False;
  SeenAfter := False;
  if Length(ARest) = 0 then
  begin
    WriteLn(StdErr, 'error: bg requires a subcommand');
    Exit(1);
  end;
  Cmd := ARest[0];
  I := 1;
  while I <= High(ARest) do
  begin
    V := ARest[I];
    if V = '--follow' then
    begin
      Follow := True;
      Inc(I);
    end
    else if (V = '--session') or (V = '--text') or (V = '--root') or
      (V = '--after') then
    begin
      if I + 1 > High(ARest) then
      begin
        WriteLn(StdErr, 'error: bg: ', V, ' requires a value');
        Exit(1);
      end;
      if V = '--session' then
      begin
        if SeenSession then begin WriteLn(StdErr, 'error: bg: duplicate --session'); Exit(1); end;
        Sess := ARest[I + 1]; SeenSession := True;
      end
      else if V = '--text' then
      begin
        if SeenText then begin WriteLn(StdErr, 'error: bg: duplicate --text'); Exit(1); end;
        Text := ARest[I + 1]; SeenText := True;
      end
      else if V = '--root' then
      begin
        if SeenRoot then begin WriteLn(StdErr, 'error: bg: duplicate --root'); Exit(1); end;
        Root := ARest[I + 1]; SeenRoot := True;
      end
      else
      begin
        if SeenAfter then begin WriteLn(StdErr, 'error: bg: duplicate --after'); Exit(1); end;
        After := StrToInt64Def(ARest[I + 1], -1);
        if After < 0 then begin WriteLn(StdErr, 'error: bg: bad --after'); Exit(1); end;
        HasAfter := True; SeenAfter := True;
      end;
      Inc(I, 2);
    end
    else if (V = 'list') or (V = 'start') or (V = 'logs') or
      (V = 'attach') or (V = 'stop') or (V = 'rm') or
      (V = 'respawn') or (V = 'send') then
    begin
      WriteLn(StdErr, 'error: bg: unknown option: ', V);
      Exit(1);
    end
    else
    begin
      if (Cmd = 'start') or (Cmd = 'send') then
      begin
        if Text <> '' then Text := Text + ' ';
        Text := Text + V;
      end
      else if JobId = '' then
        JobId := V
      else
      begin
        WriteLn(StdErr, 'error: bg: unexpected argument: ', V);
        Exit(1);
      end;
      Inc(I);
    end;
  end;

  if Cmd = 'list' then
    Exit(CliBgList(Fmt));
  if Cmd = 'start' then
  begin
    if not SeenSession or (Sess = '') then
    begin
      WriteLn(StdErr, 'error: bg start: --session is required');
      Exit(1);
    end;
    if Root = '' then
      Root := GetCwd;
    if Text = '' then
    begin
      WriteLn(StdErr, 'error: bg start: prompt text is required');
      Exit(1);
    end;
    Exit(CliBgStart(Sess, Text, Root, Fmt));
  end;
  if Cmd = 'send' then
  begin
    if JobId = '' then
    begin
      WriteLn(StdErr, 'error: bg send: jobId is required');
      Exit(1);
    end;
    if Text = '' then
    begin
      WriteLn(StdErr, 'error: bg send: prompt text is required');
      Exit(1);
    end;
    Exit(CliBgSend(JobId, Text, Fmt));
  end;
  if (Cmd = 'logs') or (Cmd = 'attach') then
  begin
    if JobId = '' then
    begin
      WriteLn(StdErr, 'error: bg ', Cmd, ': jobId is required');
      Exit(1);
    end;
    Exit(CliBgFollow(JobId, After, Fmt, Follow or (Cmd = 'attach')));
  end;
  if (Cmd = 'stop') or (Cmd = 'rm') or (Cmd = 'respawn') then
  begin
    if JobId = '' then
    begin
      WriteLn(StdErr, 'error: bg ', Cmd, ': jobId is required');
      Exit(1);
    end;
    Exit(CliBgOneJob(Cmd, JobId, Fmt));
  end;
  WriteLn(StdErr, 'error: bg: unknown subcommand: ', Cmd);
  Result := 1;
end;

end.
