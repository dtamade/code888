unit code888.session;
{**
 * session 内存最小实现（Phase 1：无落盘）。
 * D19 落盘后移；此处仅支持 AppendEvent / 消息轨 / 快照。
 *}

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  code888.protocol;

type
  { 与 runtime 对齐的状态名；完整枚举在 runtime }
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
    FMessages: array of TMessage;
    FEvents: array of TEvent;
    FSeq: Integer;
  public
    constructor Create(const AId: string; const ARoot: string = '');
    destructor Destroy; override;

    property Id: string read FId;
    property Root: string read FRoot write FRoot;

    procedure AppendMessage(const Msg: TMessage);
    procedure AppendEvent(const Ev: TEvent);
    function MessageCount: Integer;
    function EventCount: Integer;
    function GetMessage(Index: Integer): TMessage;
    function SnapshotOf(const StateName: string): TSessionSnapshot;
    function NextId(const Prefix: string): string;
  end;

implementation

constructor TSession.Create(const AId: string; const ARoot: string);
begin
  inherited Create;
  FId := AId;
  FRoot := ARoot;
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

end.
