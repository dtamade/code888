unit code888.session.cursor;

{**
 * session/cursor — events.jsonl 只读 cursor 索引（R3 L1a，session 单模块）。
 *
 * 真源不动：`sessions/<wkey>/<id>/events.jsonl` append-only 不变；本面只读，
 * 不加载会话、不复制历史（fork 的写侧复制仍归 `ForkSession`）。
 *
 * 语义：`SessionEventCursorFind` 返回 message id 所在行的 1-based 行位
 * （Keep：续传时应保留的前缀行数，与 `ForkSession` 的分支点口径一致）；
 * `0` = 未找到（坏 id/无 events/空参/读错/坏行一律 0，不抛错——调用方按
 * 缺席处理；严格语义仍走 `ForkSession`/`LoadSessionById` 的抛错路径）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

{ cursor 查找（只读；未找到/坏参即 0） }
function SessionEventCursorFind(const AHome, AWorkspaceKey, ASessionId,
  AMessageId: string): Integer;

implementation

uses
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.text.conv,
  code888.protocol,
  code888.session.core;

function SessionEventCursorFind(const AHome, AWorkspaceKey, ASessionId,
  AMessageId: string): Integer;
var
  Path: string;
  Lines: TStringArray;
  I: Integer;
  Ev: TEvent;
  Err: string;
  Doc: IJsonDocument;
begin
  Result := 0;
  if (AMessageId = '') or (not IsValidSessionId(ASessionId)) then
    Exit;
  Path := PathJoin2(SessionPersistPath(AHome, AWorkspaceKey, ASessionId), 'events.jsonl');
  if not Exists(Path) then
    Exit;
  try
    Lines := ReadFileLines(Path);
  except
    on E: ECore do
      Exit;
    on E: ENextPasError do
      Exit;
  end;
  for I := 0 to High(Lines) do
  begin
    if Trim(Lines[I]) = '' then
      Continue;
    if not TryEventFromJSON(Lines[I], Ev, Err) then
      Exit;
    if Ev.Kind = EK_MESSAGE_APPENDED then
    begin
      Doc := JsonParse(string(Ev.Payload));
      if (not Doc.HasError) and (Doc.Root.ObjectGet('id').AsStr.ToString = AMessageId) then
        Result := I + 1;
    end;
  end;
end;

end.
