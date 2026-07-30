unit code888.session;
{**
 * session：内存轨 + D19 落盘（events.jsonl append/load）。
 * IO 只经 nextpas.core.fs；字符串/环境只经 nextpas.core.*。
 * 禁止 uses FPC SysUtils。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.platform.env,
  nextpas.core.text.conv,
  code888.protocol;

type
  TSessionAgentStateName = string;

  TSessionSnapshot = record
    Id: string;
    Messages: array of TMessage;
    State: TSessionAgentStateName;
    Root: string;
    MessageCount: Integer;
    EventCount: Integer;
  end;

  TSession = class
  private
    FId: string;
    FRoot: string;
    FWorkspaceKey: string;
    FPersistDir: string;
    FPersist: Boolean;
    FMessages: array of TMessage;
    FEvents: array of TEvent;
    FSeq: Integer;
    function EventsPath: string;
    function MetaPath: string;
    procedure EnsurePersistDir;
    procedure PersistEventLine(const Ev: TEvent);
  public
    constructor Create(const AId: string; const ARoot: string = '');
    destructor Destroy; override;

    property Id: string read FId;
    property Root: string read FRoot write FRoot;
    property WorkspaceKey: string read FWorkspaceKey write FWorkspaceKey;
    property PersistDir: string read FPersistDir;
    property PersistEnabled: Boolean read FPersist;

    procedure EnablePersist(const AHome, AWorkspaceKey: string);
    procedure DisablePersist;

    procedure AppendMessage(const Msg: TMessage);
    procedure AppendEvent(const Ev: TEvent);
    function MessageCount: Integer;
    function EventCount: Integer;
    function GetMessage(Index: Integer): TMessage;
    function GetEvent(Index: Integer): TEvent;
    function SnapshotOf(const StateName: string): TSessionSnapshot;
    function NextId(const Prefix: string): string;

    function LoadEventsFromDisk: Integer;
    procedure SaveMeta;
  end;

function Code888Home: string;
function EncodeWorkspaceKey(const LogicalRoot: string): string;
function SessionPersistPath(const AHome, AWorkspaceKey, ASessionId: string): string;

implementation

function Code888Home: string;
var
  Env: string;
begin
  Env := string(platform_env_get_str('CODE888_HOME'));
  if Env <> '' then
    Exit(Env);
  Result := string(platform_env_get_str('HOME'));
  if Result = '' then
    Result := '/tmp';
  Result := PathJoin2(Result, '.code888');
end;

function EncodeWorkspaceKey(const LogicalRoot: string): string;
var
  S: string;
  I: Integer;
  C: Char;
begin
  S := LogicalRoot;
  if S = '' then
    S := '_default';
  Result := '';
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if C in ['A'..'Z', 'a'..'z', '0'..'9', '.', '_', '-'] then
      Result := Result + C
    else if C = '/' then
      Result := Result + '%2F'
    else if C = ' ' then
      Result := Result + '%20'
    else
      Result := Result + '%' + IntToHex(UInt64(Ord(C)), 2);
  end;
end;

function SessionPersistPath(const AHome, AWorkspaceKey, ASessionId: string): string;
begin
  Result := PathJoin([AHome, 'sessions', AWorkspaceKey, ASessionId]);
end;

constructor TSession.Create(const AId: string; const ARoot: string);
begin
  inherited Create;
  FId := AId;
  FRoot := ARoot;
  FWorkspaceKey := EncodeWorkspaceKey(ARoot);
  FPersistDir := '';
  FPersist := False;
  FSeq := 0;
  SetLength(FMessages, 0);
  SetLength(FEvents, 0);
end;

destructor TSession.Destroy;
begin
  SetLength(FMessages, 0);
  SetLength(FEvents, 0);
  inherited Destroy;
end;

function TSession.EventsPath: string;
begin
  Result := PathJoin2(FPersistDir, 'events.jsonl');
end;

function TSession.MetaPath: string;
begin
  Result := PathJoin2(FPersistDir, 'meta.json');
end;

procedure TSession.EnsurePersistDir;
begin
  if FPersistDir = '' then
    Exit;
  MkdirAll(FPersistDir);
end;

procedure TSession.EnablePersist(const AHome, AWorkspaceKey: string);
begin
  if AWorkspaceKey <> '' then
    FWorkspaceKey := AWorkspaceKey
  else if FWorkspaceKey = '' then
    FWorkspaceKey := EncodeWorkspaceKey(FRoot);
  FPersistDir := SessionPersistPath(AHome, FWorkspaceKey, FId);
  FPersist := True;
  EnsurePersistDir;
end;

procedure TSession.DisablePersist;
begin
  FPersist := False;
end;

procedure TSession.PersistEventLine(const Ev: TEvent);
var
  Line: string;
begin
  if not FPersist then
    Exit;
  EnsurePersistDir;
  Line := EventToJSON(Ev);
  AppendFileLine(EventsPath, Line);
end;

procedure TSession.AppendMessage(const Msg: TMessage);
var
  N: Integer;
begin
  N := Length(FMessages);
  SetLength(FMessages, N + 1);
  FMessages[N] := Msg;
end;

procedure TSession.AppendEvent(const Ev: TEvent);
var
  N: Integer;
begin
  N := Length(FEvents);
  SetLength(FEvents, N + 1);
  FEvents[N] := Ev;
  PersistEventLine(Ev);
end;

function TSession.MessageCount: Integer;
begin
  Result := Length(FMessages);
end;

function TSession.EventCount: Integer;
begin
  Result := Length(FEvents);
end;

function TSession.GetMessage(Index: Integer): TMessage;
begin
  Result := FMessages[Index];
end;

function TSession.GetEvent(Index: Integer): TEvent;
begin
  Result := FEvents[Index];
end;

function TSession.SnapshotOf(const StateName: string): TSessionSnapshot;
var
  I: Integer;
begin
  Result.Id := FId;
  Result.Root := FRoot;
  Result.State := StateName;
  Result.MessageCount := Length(FMessages);
  Result.EventCount := Length(FEvents);
  SetLength(Result.Messages, Length(FMessages));
  for I := 0 to High(FMessages) do
    Result.Messages[I] := FMessages[I];
end;

function TSession.NextId(const Prefix: string): string;
begin
  Inc(FSeq);
  Result := Prefix + '-' + FId + '-' + IntToStr(FSeq);
end;

function TSession.LoadEventsFromDisk: Integer;
var
  Lines: TStringArray;
  I, N: Integer;
  Ev: TEvent;
  Err: string;
begin
  Result := 0;
  if (not FPersist) or (FPersistDir = '') then
    Exit;
  if not Exists(EventsPath) then
    Exit;
  Lines := ReadFileLines(EventsPath);
  N := Length(FEvents);
  for I := 0 to High(Lines) do
  begin
    if Trim(Lines[I]) = '' then
      Continue;
    if not TryEventFromJSON(Lines[I], Ev, Err) then
      raise EInvalidArgument.Create('SessionCorrupt: bad event line: ' + Err);
    SetLength(FEvents, N + 1);
    FEvents[N] := Ev;
    Inc(N);
    Inc(Result);
  end;
end;

procedure TSession.SaveMeta;
var
  Body: string;
begin
  if not FPersist then
    Exit;
  EnsurePersistDir;
  Body :=
    '{"id":"' + FId +
    '","workspace_key":"' + FWorkspaceKey +
    '","root":"' + FRoot +
    '","event_count":' + IntToStr(Length(FEvents)) +
    ',"message_count":' + IntToStr(Length(FMessages)) +
    '}';
  WriteFileText(MetaPath, Body);
end;

end.
