unit code888.session.index;

{**
 * session/index — 会话列表外置索引（K6.3，session 单模块；拒 SQLite 不变）。
 *
 * 真源不动：`sessions/<wkey>/<id>/meta.json` 仍是唯一真相；本索引
 * `sessions/<wkey>/index.json` 为派生缓存（{version:1, entries:[...]}）。
 * 增量：`SessionIndexUpdate` 单 peek 单 upsert（O(1)，O(delta) 批量即多次调用）；
 * 损坏/缺失：读侧自动全量重建（`ListSessions` + 回写，旧档无索引自动重建）；
 * 查找：id/title 大小写不敏感子串（内存过滤，小库毫秒级）。
 *
 * 经 session 门面用 ListSessions/TryPeekSessionMeta/MetaToJSON（不直连 core
 * 实现细节）；IO 经 core.fs/json（session.core 同面）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.protocol,
  code888.session;

const
  kSessionIndexVersion = 1;
  kSessionIndexFile = 'index.json';

{ 索引路径（sessions/<wkey>/index.json；空参即 ''） }
function SessionIndexPath(const AHome, AWorkspaceKey: string): string;
{ 增量更新（单 peek 单 upsert；peek 失败 False；写回失败 False） }
function SessionIndexUpdate(const AHome, AWorkspaceKey,
  ASessionId: string): Boolean;
{ 索引列表（含隐藏过滤 + Updated 降序；缺失/损坏即重建后返回） }
function SessionIndexList(const AHome, AWorkspaceKey: string;
  AIncludeHidden: Boolean = False): TSessionMetaArray;
{ 全量重建（ListSessions 真源 + 回写；失败 False） }
function SessionIndexRebuild(const AHome, AWorkspaceKey: string): Boolean;
{ 删索引（下次读侧重建；缺失亦 True） }
function SessionIndexDrop(const AHome, AWorkspaceKey: string): Boolean;
{ 索引查找（id/title 子串，大小写不敏感；空 query 即全量索引列表） }
function SessionIndexFind(const AHome, AWorkspaceKey, AQuery: string;
  AIncludeHidden: Boolean = False): TSessionMetaArray;

implementation

uses
  nextpas.core.exception,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.json.builder,
  nextpas.core.text.conv,
  nextpas.core.fs,
  nextpas.core.path;

function SessionIndexPath(const AHome, AWorkspaceKey: string): string;
begin
  if (AHome = '') or (AWorkspaceKey = '') then
    Exit('');
  Result := PathJoin(PathJoin(PathJoin(AHome, 'sessions'), AWorkspaceKey),
    kSessionIndexFile);
end;

function IndexWrite(const APath: string;
  const AEntries: array of TSessionMeta): Boolean;
var
  B: IJsonBuilder;
  I: Integer;
begin
  Result := False;
  if APath = '' then
    Exit;
  B := JsonBuilder(1024);
  B.BeginObject;
  B.Key('version');
  B.Int(kSessionIndexVersion);
  B.Key('entries');
  B.BeginArray;
  for I := 0 to High(AEntries) do
    B.RawJson(MetaToJSON(AEntries[I]));
  B.EndArray;
  B.EndObject;
  try
    WriteFileText(APath, B.ToString);
  except
    on E: Exception do
      Exit;
  end;
  Result := True;
end;

function IndexRead(const APath: string; out AEntries: TSessionMetaArray): Boolean;
var
  Doc: IJsonDocument;
  Root, V, Item: TJsonValue;
  I: Integer;
  M: TSessionMeta;
  Err, S: string;
begin
  Result := False;
  AEntries := nil;
  if APath = '' then
    Exit;
  try
    if not FileExists(APath) then
      Exit;
    S := ReadFileText(APath);
  except
    on E: Exception do
      Exit;
  end;
  if not TryJsonParse(S, Doc) or (Doc = nil) or Doc.HasError then
    Exit;
  Root := Doc.Root;
  if not Root.IsObject then
    Exit;
  V := Root.ObjectGet('version');
  if not V.IsValid or not V.IsInt or (V.AsInt <> kSessionIndexVersion) then
    Exit;
  V := Root.ObjectGet('entries');
  if not V.IsValid or not V.IsArray then
    Exit;
  SetLength(AEntries, V.ArrayLen);
  for I := 0 to V.ArrayLen - 1 do
  begin
    Item := V.ArrayGet(I);
    if not TryMetaFromJSON(JsonStringify(Item), M, Err) then
      Exit(False);
    AEntries[I] := M;
  end;
  Result := True;
end;

function SessionIndexRebuild(const AHome, AWorkspaceKey: string): Boolean;
var
  All: TSessionMetaArray;
begin
  Result := False;
  if SessionIndexPath(AHome, AWorkspaceKey) = '' then
    Exit;
  All := ListSessions(AHome, AWorkspaceKey, True);
  Result := IndexWrite(SessionIndexPath(AHome, AWorkspaceKey), All);
end;

function SessionIndexUpdate(const AHome, AWorkspaceKey,
  ASessionId: string): Boolean;
var
  M: TSessionMeta;
  Err, LPath: string;
  Cur: TSessionMetaArray;
  I: Integer;
  LFound: Boolean;
begin
  Result := False;
  LPath := SessionIndexPath(AHome, AWorkspaceKey);
  if (LPath = '') or (ASessionId = '') then
    Exit;
  if not TryPeekSessionMeta(AHome, AWorkspaceKey, ASessionId, M, Err) then
    Exit;
  if not IndexRead(LPath, Cur) then
    Exit(SessionIndexRebuild(AHome, AWorkspaceKey));
  LFound := False;
  for I := 0 to High(Cur) do
    if Cur[I].Id = M.Id then
    begin
      Cur[I] := M;
      LFound := True;
      Break;
    end;
  if not LFound then
  begin
    SetLength(Cur, Length(Cur) + 1);
    Cur[High(Cur)] := M;
  end;
  SortSessionsByUpdatedDesc(Cur);
  Result := IndexWrite(LPath, Cur);
end;

function SessionIndexList(const AHome, AWorkspaceKey: string;
  AIncludeHidden: Boolean): TSessionMetaArray;
var
  Cur: TSessionMetaArray;
  I, N: Integer;
begin
  Result := nil;
  if not IndexRead(SessionIndexPath(AHome, AWorkspaceKey), Cur) then
  begin
    if not SessionIndexRebuild(AHome, AWorkspaceKey) then
      Exit;
    if not IndexRead(SessionIndexPath(AHome, AWorkspaceKey), Cur) then
      Exit;
  end;
  N := 0;
  SetLength(Result, Length(Cur));
  for I := 0 to High(Cur) do
  begin
    if (not AIncludeHidden) and Cur[I].Hidden then
      Continue;
    Result[N] := Cur[I];
    Inc(N);
  end;
  SetLength(Result, N);
end;

function SessionIndexDrop(const AHome, AWorkspaceKey: string): Boolean;
var
  LPath: string;
begin
  LPath := SessionIndexPath(AHome, AWorkspaceKey);
  if LPath = '' then
    Exit(False);
  try
    if not FileExists(LPath) then
      Exit(True);
    if not DeleteFile(LPath) then
      Exit(False);
  except
    on E: Exception do
      Exit(False);
  end;
  Result := True;
end;

function SessionIndexFind(const AHome, AWorkspaceKey, AQuery: string;
  AIncludeHidden: Boolean): TSessionMetaArray;
var
  All: TSessionMetaArray;
  LNeedle: string;
  I, N: Integer;
begin
  Result := nil;
  All := SessionIndexList(AHome, AWorkspaceKey, AIncludeHidden);
  LNeedle := LowerCase(Trim(AQuery));
  if LNeedle = '' then
    Exit(All);
  N := 0;
  SetLength(Result, Length(All));
  for I := 0 to High(All) do
    if (Pos(LNeedle, LowerCase(All[I].Id)) > 0) or
      (Pos(LNeedle, LowerCase(All[I].Title)) > 0) then
    begin
      Result[N] := All[I];
      Inc(N);
    end;
  SetLength(Result, N);
end;

end.
