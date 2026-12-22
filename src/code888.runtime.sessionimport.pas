unit code888.runtime.sessionimport;
{**
 * R206：跨 agent 会话导入的**写侧**（C1 单源：消息轨直写只允许 runtime.*）。
 *
 * CLI 只负责读文件与参数；解析在 code888.session.import（纯面），落盘在本单元。
 * 导入结果是一份普通会话：events.jsonl + meta.json 与正常 turn 完全同构，
 * `-r <id>` / `session fork` / `session verify` 都可直接使用。
 *}

{$I nextpas.core.settings.inc}

interface

type
  TImportOutcome = (
    ioOk,          { 导入成功 }
    ioParse,       { transcript 解析失败（用法/坏输入） }
    ioBadId,       { 调用方给的 session id 非法 }
    ioStore        { 落盘失败 }
  );

{ 解析 AText 并为 AId 建会话。ATurns 返回导入的消息条数。
  AId='' 时由本函数生成新 id（经 ANewId 返回）。 }
function ImportTranscript(const AHome, ARoot, AId, ATitle, AFormat,
  AText: string; out ANewId: string; out ATurns: Integer;
  out AErr: string): TImportOutcome;

implementation

uses
  nextpas.core.base,
  nextpas.core.exception,
  code888.protocol,
  code888.protocol.types,
  code888.session,
  code888.session.import;

function ImportTranscript(const AHome, ARoot, AId, ATitle, AFormat,
  AText: string; out ANewId: string; out ATurns: Integer;
  out AErr: string): TImportOutcome;
var
  I: Integer;
  Id: string;
  S: TSession;
  Turns: TImportTurns;
begin
  ANewId := '';
  ATurns := 0;
  AErr := '';
  if not ParseImportText(AFormat, AText, Turns, AErr) then
    Exit(ioParse);
  Id := AId;
  if Id = '' then
    Id := NewSessionId;
  if not IsValidSessionId(Id) then
  begin
    AErr := 'invalid session id: ' + Id;
    Exit(ioBadId);
  end;
  try
    S := CreatePersistedSession(AHome, ARoot, Id);
    try
      if ATitle <> '' then
        S.Title := ATitle;
      for I := 0 to High(Turns) do
        S.RecordMessage(MakeTextMessage(S.NextId('msg'), Turns[I].Role,
          Turns[I].Text), 'import');
      S.FlushPersist(True);
    finally
      S.Free;
    end;
  except
    on E: Exception do
    begin
      AErr := E.Message;
      Exit(ioStore);
    end;
  end;
  ANewId := Id;
  ATurns := Length(Turns);
  Result := ioOk;
end;

end.
