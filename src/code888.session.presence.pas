unit code888.session.presence;

{**
 * session/presence — 会话活跃注册最小面（K6.10①，session 单模块）。
 *
 * `<home>/sessions/presence.json`（{version:1, entries:[{id,wkey,updated}]}）
 * 无进程内锁：PresenceTouch 为 read-modify-write，后写胜出不崩（并发 lost-update
 * 为已知诚实缺口，真锁后移）；落盘原子（WriteAtomic，崩溃不损坏）；读侧损坏即空注册
 * （旧会话下次 Touch 自动纳入）；stale 条目（updated 超阈）读侧裁剪。
 * 全量 dashboard 明确后继（布局排名不在本刀）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

const
  kPresenceVersion = 1;
  kPresenceFile = 'presence.json';
  kPresenceStaleSec = 86400;   { stale 阈（1 天；读侧裁剪，不删真源） }
  kPresenceMaxEntries = 4096;  { 注册上限（防无界增长） }

type
  TPresenceEntry = record
    Id: string;
    WorkspaceKey: string;
    UpdatedAt: string;         { RFC3339，调用方给（本单元不取时钟） }
  end;
  TPresenceEntryArray = array of TPresenceEntry;

{ 注册路径（sessions/presence.json；home 空即 ''） }
function PresencePath(const AHome: string): string;
{ 心跳（upsert + 落盘；失败 False；超帽丢最旧） }
function PresenceTouch(const AHome: string;
  const AEntry: TPresenceEntry): Boolean;
{ 离开（删除 + 落盘；无此 id 亦 True；缺文件 True） }
function PresenceLeave(const AHome, AId: string): Boolean;
{ 活跃列表（损坏即空；stale 按 ANowSec 裁剪，0=不裁） }
function PresenceList(const AHome: string;
  ANowSec: Int64): TPresenceEntryArray;
{ 删注册（下次读侧重建；缺失亦 True） }
function PresenceDrop(const AHome: string): Boolean;
{ W1 超帽裁剪纯函数（无 IO：upsert 新条目前先调；超帽丢最旧，门测直驱） }
procedure PresenceTrimForInsert(var AEntries: TPresenceEntryArray);
{ K6 确认薄别名（pure，与 core 屏障同语义；presence 无 meta 脏位） }
function PresenceBarrierNeedsSync(AHasPending, AForceSync: Boolean): Boolean;

implementation

uses
  nextpas.core.exception,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  nextpas.core.json.builder,
  nextpas.core.text.conv,
  nextpas.core.fs,
  nextpas.core.path,
  code888.session.core,
  code888.session.pure;

function PresencePath(const AHome: string): string;
begin
  if AHome = '' then
    Exit('');
  Result := PathJoin(PathJoin(AHome, 'sessions'), kPresenceFile);
end;

procedure PresenceTrimForInsert(var AEntries: TPresenceEntryArray);
begin
  { W1 超帽丢最旧：Touch/Leave 后调均可；空数组 no-op；只裁超额部分 }
  while Length(AEntries) >= kPresenceMaxEntries do
    Delete(AEntries, 0, 1);
end;

function PresenceRead(const APath: string;
  out AEntries: TPresenceEntryArray): Boolean;
var
  Doc: IJsonDocument;
  Root, V, Item, F: TJsonValue;
  I: Integer;
  S: string;
begin
  Result := False;
  AEntries := nil;
  if APath = '' then
    Exit;
  try
    if not FileExists(APath) then
    begin
      Result := True;
      Exit;
    end;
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
  if not V.IsValid or not V.IsInt or (V.AsInt <> kPresenceVersion) then
    Exit;
  V := Root.ObjectGet('entries');
  if not V.IsValid or not V.IsArray then
    Exit;
  SetLength(AEntries, V.ArrayLen);
  for I := 0 to V.ArrayLen - 1 do
  begin
    Item := V.ArrayGet(I);
    F := Item.ObjectGet('id');
    if F.IsValid and F.IsStr then
      AEntries[I].Id := F.AsStr.ToString
    else
      AEntries[I].Id := '';
    F := Item.ObjectGet('wkey');
    if F.IsValid and F.IsStr then
      AEntries[I].WorkspaceKey := F.AsStr.ToString
    else
      AEntries[I].WorkspaceKey := '';
    F := Item.ObjectGet('updated');
    if F.IsValid and F.IsStr then
      AEntries[I].UpdatedAt := F.AsStr.ToString
    else
      AEntries[I].UpdatedAt := '';
  end;
  Result := True;
end;

function PresenceWrite(const APath: string;
  const AEntries: array of TPresenceEntry): Boolean;
var
  B: IJsonBuilder;
  I: Integer;
begin
  Result := False;
  if APath = '' then
    Exit;
  B := JsonBuilder(512);
  B.BeginObject;
  B.Key('version');
  B.Int(kPresenceVersion);
  B.Key('entries');
  B.BeginArray;
  for I := 0 to High(AEntries) do
  begin
    B.BeginObject;
    B.Key('id');
    B.Str(AEntries[I].Id);
    B.Key('wkey');
    B.Str(AEntries[I].WorkspaceKey);
    B.Key('updated');
    B.Str(AEntries[I].UpdatedAt);
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  try
    { sessions 目录未建时先建（presence 独立于会话目录存在；WriteAtomic
      不建父目录，缺目录即 False——首个 Touch 即建） }
    MkdirAll(PathDir(APath), PermDirDefault);
    WriteAtomic(APath, TBytes(B.ToString), PermDefault);
  except
    on E: Exception do
      Exit;
  end;
  Result := True;
end;

function PresenceTouch(const AHome: string;
  const AEntry: TPresenceEntry): Boolean;
var
  Cur: TPresenceEntryArray;
  I: Integer;
  LFound: Boolean;
begin
  Result := False;
  if (AHome = '') or (AEntry.Id = '') then
    Exit;
  if not PresenceRead(PresencePath(AHome), Cur) then
    SetLength(Cur, 0);
  LFound := False;
  for I := 0 to High(Cur) do
    if Cur[I].Id = AEntry.Id then
    begin
      Cur[I] := AEntry;
      LFound := True;
      Break;
    end;
  if not LFound then
  begin
    PresenceTrimForInsert(Cur);
    SetLength(Cur, Length(Cur) + 1);
    Cur[High(Cur)] := AEntry;
  end;
  Result := PresenceWrite(PresencePath(AHome), Cur);
end;

function PresenceLeave(const AHome, AId: string): Boolean;
var
  Cur: TPresenceEntryArray;
  I, N: Integer;
begin
  Result := False;
  if AHome = '' then
    Exit;
  if AId = '' then
    Exit;
  if not PresenceRead(PresencePath(AHome), Cur) then
    SetLength(Cur, 0);
  N := 0;
  for I := 0 to High(Cur) do
    if Cur[I].Id <> AId then
    begin
      Cur[N] := Cur[I];
      Inc(N);
    end;
  SetLength(Cur, N);
  Result := PresenceWrite(PresencePath(AHome), Cur);
end;

function PresenceTsSec(const AUpdated: string): Int64;
var
  I, N: Integer;
  V: Int64;
begin
  { 最小 RFC3339 粗解析：取前 14 位数字（YYYYMMDDhhmmss，跳过分隔符）；
    不足 8 位即 0=永不 stale，保守保留 }
  Result := 0;
  N := 0;
  V := 0;
  for I := 1 to Length(AUpdated) do
  begin
    if (AUpdated[I] >= '0') and (AUpdated[I] <= '9') then
    begin
      if N < 14 then
      begin
        V := V * 10 + (Ord(AUpdated[I]) - Ord('0'));
        Inc(N);
      end;
    end;
  end;
  if N >= 8 then
    Result := V;
end;

function PresenceList(const AHome: string;
  ANowSec: Int64): TPresenceEntryArray;
var
  Cur: TPresenceEntryArray;
  I, N: Integer;
  LTs: Int64;
begin
  Result := nil;
  if not PresenceRead(PresencePath(AHome), Cur) then
    Exit;
  N := 0;
  SetLength(Result, Length(Cur));
  for I := 0 to High(Cur) do
  begin
    if (ANowSec > 0) and (Cur[I].UpdatedAt <> '') then
    begin
      LTs := PresenceTsSec(Cur[I].UpdatedAt);
      if (LTs > 0) and (ANowSec - LTs > kPresenceStaleSec) then
        Continue;
    end;
    Result[N] := Cur[I];
    Inc(N);
  end;
  SetLength(Result, N);
end;

function PresenceDrop(const AHome: string): Boolean;
begin
  { W3 S6 单源：删文件收口 core.DropFileIfExists（presence 用纯 core 引用，
    不经门面，低层不依赖高层） }
  Result := code888.session.core.DropFileIfExists(PresencePath(AHome));
end;

function PresenceBarrierNeedsSync(AHasPending, AForceSync: Boolean): Boolean; inline;
begin
  { W2 单源：委托 pure.BarrierNeedsSync，presence 无 meta 脏位故 MetaDirty:=False；
    Pending 布尔折为 0/1 行数。行为与 AHasPending or AForceSync 同值，语义单源。 }
  Result := code888.session.pure.BarrierNeedsSync(Ord(AHasPending), False, AForceSync);
end;

end.
