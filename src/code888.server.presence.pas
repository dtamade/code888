unit code888.server.presence;

{**
 * server/presence — 受限发现最小面（K6.10②，server 单模块）。
 *
 * 元数据 only：id/title/updated 三字段（无消息体、无逻辑根路径原文、
 * 无事件载荷）；数量帽 + 标题截帽（有界，不做全量 dashboard；
 * 布局排名列后继）。真源经 `session` 门面三字段投影 `SessionFindBrief`
 * （内部经 `session.index`，索引缺失自动重建；本单元不直连 `session.index`）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.protocol,
  code888.session;

const
  kForeignMaxSessions = 100;   { 发现数量帽 }
  kForeignMaxTitleChars = 72;  { 标题截帽（与 transcript 首行口径一致） }

type
  TForeignSession = record
    Id: string;
    Title: string;
    UpdatedAt: string;
  end;
  TForeignSessionArray = array of TForeignSession;

{ 受限发现（空参=nil；query 空即前 N；有界截帽；失败=nil 不抛） }
function ForeignSessions(const AHome, AWorkspaceKey, AQuery: string;
  AMax: Integer): TForeignSessionArray;
{ JSON 渲染（{"sessions":[{"id","title","updated"}]}；nil 即空数组） }
function ForeignSessionsToJson(const ASessions: array of TForeignSession): string;

implementation

uses
  nextpas.core.exception,
  nextpas.core.json.builder,
  nextpas.core.text.conv;

function ForeignSessions(const AHome, AWorkspaceKey, AQuery: string;
  AMax: Integer): TForeignSessionArray;
var
  Found: TSessionBriefArray;
  I, N, Cap: Integer;
begin
  Result := nil;
  if (AHome = '') or (AWorkspaceKey = '') then
    Exit;
  Cap := AMax;
  if Cap <= 0 then
    Cap := kForeignMaxSessions;
  if Cap > kForeignMaxSessions then
    Cap := kForeignMaxSessions;
  try
    Found := SessionFindBrief(AHome, AWorkspaceKey, AQuery, False);
  except
    on E: Exception do
      Exit;
  end;
  N := Length(Found);
  if N > Cap then
    N := Cap;
  SetLength(Result, N);
  for I := 0 to N - 1 do
  begin
    Result[I].Id := Found[I].Id;
    if Length(Found[I].Title) > kForeignMaxTitleChars then
      Result[I].Title := Copy(Found[I].Title, 1, kForeignMaxTitleChars) + '…'
    else
      Result[I].Title := Found[I].Title;
    Result[I].UpdatedAt := Found[I].UpdatedAt;
  end;
end;

function ForeignSessionsToJson(const ASessions: array of TForeignSession): string;
var
  B: IJsonBuilder;
  I: Integer;
begin
  B := JsonBuilder(512);
  B.BeginObject;
  B.Key('sessions');
  B.BeginArray;
  for I := 0 to High(ASessions) do
  begin
    B.BeginObject;
    B.Key('id');
    B.Str(ASessions[I].Id);
    B.Key('title');
    B.Str(ASessions[I].Title);
    B.Key('updated');
    B.Str(ASessions[I].UpdatedAt);
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

end.
