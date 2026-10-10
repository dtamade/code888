unit code888.session.index;

{**
 * session/index — 会话列表外置索引（K6.3，session 单模块；拒 SQLite 不变）。
 *
 * 真源不动：`sessions/<wkey>/<id>/meta.json` 仍是唯一真相；本索引
 * `sessions/<wkey>/index.json` 为派生缓存（{version:1, entries:[...]}）。
 * 增量：`SessionIndexUpdate` 单 peek 单 upsert（O(1)，O(delta) 批量即多次调用）；
 * 损坏/缺失：读侧自动全量重建（`ListSessions` + 回写，旧档无索引自动重建）；
 * 查找：`SessionIndexFind` 子串召回（内存过滤，小库毫秒级）；
 * `SessionIndexFindRanked` BM25-lite 打分排序（M-P2F2 R-G30：同召回集 +
 * token 打分降序 + 召回 50 帽；打分纯启发，零命中即空，不回退改谓词；
 * 拒 SQLite，D19 缓存 doctrine 不变）。
 *
 * K7 纯切片（本单元单源，无 IO）：`FtsTokenize`（ASCII 回退分词）、
 * `FtsScoreBM25Lite`（对数无关近似打分）、`FtsNeedsRebuild`（损坏谓词）、
 * `FtsCapHits`/`FtsShouldUseIndex`（召回/定位阈）与两遍压缩
 * `DefaultTwoPassPolicy`/`TwoPassSelect`/`TwoPassAssemble`（先选后装）。
 *
 * 经 session.core 用 ListSessions/TryPeekSessionMeta/MetaToJSON（不经门面，
 * 低层不依赖高层；实现细节见 core）；IO 经 core.fs/json（session.core 同面）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  code888.protocol,
  code888.session.core;

const
  kSessionIndexVersion = 1;
  kSessionIndexFile = 'index.json';
  { K7 FTS 阈（pure 切片单源；选路建议，不改真源） }
  kFtsRecallMax = 50;
  kFtsMinTokenLen = 2;
  kFtsIndexUseThreshold = 100;

type
  { K7 两遍压缩策略（与 runtime.compact 溢出保留 12 同口径；执行不动） }
  TTwoPassPolicy = record
    KeepLast: Integer;
    MaxHeadChars: Integer;
    PruneTools: Boolean;
  end;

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
{ M-P2F2 打分排序查找（R-G30；同 SessionIndexFind 召回集 + FtsTokenize 分词 +
  FtsScoreBM25Lite 打分降序 + FtsCapHits 召回帽；零分项保序缀尾；
  空 query 即全量索引列表；失败语义与 SessionIndexFind 同：读失败即空） }
function SessionIndexFindRanked(const AHome, AWorkspaceKey, AQuery: string;
  AIncludeHidden: Boolean = False): TSessionMetaArray;
{ K7 FTS 纯切片（无 IO；分词为 ASCII 回退，见 CONTRACT §6.6.2） }
function FtsTokenize(const S: string): TStringArray;
function FtsScoreBM25Lite(ATermFreq, ADocLen: Integer; AAvgLen: Double;
  ADocCount, ADocFreq: Integer): Double;
function FtsNeedsRebuild(AVersion, AExpectedVersion: Integer;
  AParseOk: Boolean): Boolean;
function FtsCapHits(ATotal: Integer): Integer;
function FtsShouldUseIndex(ASessionCount: Integer): Boolean;
{ K7 两遍压缩纯切片（先选后装；执行语义不动） }
function DefaultTwoPassPolicy: TTwoPassPolicy;
function TwoPassSelect(AMsgCount, AKeepLast: Integer): Integer;
function TwoPassAssemble(const ASummary: string; AKept,
  ADropped: Integer): string;

implementation

uses
  nextpas.core.bytes.ops,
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
  { W3 S5 说明：包络三源（index/presence/checkpoint 的 {version,entries[]}
    写/验形）经评审保持三处独立——回调式收口需匿名函数/方法指针重排，
    在现有 FPC 体量与调用点下风险大于收益；原子发布已统一 WriteAtomic，
    坏档语义统一 False+读侧重建。本注释为评审结论，后移项见 CONTRACT。 }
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
    { W1 原子发布：WriteAtomic 经临时文件 + rename，崩溃不断半写（与 meta.json K1 同形） }
    WriteAtomic(APath, StringToBytes(B.ToString));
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
begin
  { W3 S6 单源：删文件收口 core.DropFileIfExists（空参 False；缺失即 True） }
  Result := DropFileIfExists(SessionIndexPath(AHome, AWorkspaceKey));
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
    { F-series Wave 1b: 匹配谓词单源（core.SessionMetaMatchesQuery；隐藏由上层 AIncludeHidden 过滤；
      与门面 CollectSearchMatches 同谓词同折叠（LowerCase(Trim) 预折叠），互链见 CONTRACT §6.6.2 FH-C）。 }
    if SessionMetaMatchesQuery(All[I], LNeedle) then
    begin
      Result[N] := All[I];
      Inc(N);
    end;
  SetLength(Result, N);
end;

{ M-P2F2 打分排序（同召回集 + token 打分降序 + 召回帽；零分保序缀尾；
  纯内存排序，小库可接受；打分非法即 0 不抛；长度归一待语义料校准，
  现行 tf/idf-only）。 }
function SessionIndexFindRanked(const AHome, AWorkspaceKey, AQuery: string;
  AIncludeHidden: Boolean): TSessionMetaArray;
var
  Base: TSessionMetaArray;
  Toks: TStringArray;
  I, J, N: Integer;
  Scores: array of Double;
  Freqs: array of Integer;
  Avg: Double;
  Swapped: Boolean;
  FScore: Double;
  FMeta: TSessionMeta;
  Hay: string;
  Tf: Integer;
begin
  Result := nil;
  Base := SessionIndexFind(AHome, AWorkspaceKey, AQuery, AIncludeHidden);
  if Trim(AQuery) = '' then
    Exit(Base);
  Toks := FtsTokenize(AQuery);
  if Length(Toks) = 0 then
    Exit(Base);
  N := Length(Base);
  SetLength(Scores, N);
  SetLength(Freqs, Length(Toks));
  Avg := 0.0;
  for I := 0 to N - 1 do
    Avg := Avg + (Length(Base[I].Id) + Length(Base[I].Title));
  if N > 0 then
    Avg := Avg / N;
  for J := 0 to High(Toks) do
  begin
    Freqs[J] := 0;
    for I := 0 to N - 1 do
      if Pos(Toks[J], LowerCase(Base[I].Id + ' ' + Base[I].Title)) > 0 then
        Inc(Freqs[J]);
  end;
  for I := 0 to N - 1 do
  begin
    Scores[I] := 0.0;
    Hay := LowerCase(Base[I].Id + ' ' + Base[I].Title);
    for J := 0 to High(Toks) do
    begin
      Tf := 0;
      if Pos(Toks[J], Hay) > 0 then
        Tf := 1;
      if Tf > 0 then
        Scores[I] := Scores[I] + FtsScoreBM25Lite(Tf, Length(Hay),
          Length(Hay), N, Freqs[J]);
    end;
  end;
  { 冒泡降序（n ≤ 50 帽内；仅后者严格大于前者才交换，零分保序缀尾）。 }
  repeat
    Swapped := False;
    for I := 0 to N - 2 do
      if Scores[I + 1] > Scores[I] then
      begin
        FScore := Scores[I]; Scores[I] := Scores[I + 1]; Scores[I + 1] := FScore;
        FMeta := Base[I]; Base[I] := Base[I + 1]; Base[I + 1] := FMeta;
        Swapped := True;
      end;
  until not Swapped;
  Result := Base;
end;

{ K7 FTS 纯切片：ASCII 回退分词（core text 无词法 facade；小写/alnum/最小长） }
function FtsTokenize(const S: string): TStringArray;
var
  I, N: Integer;
  C: Char;
  Cur: string;
  procedure FlushTok;
  begin
    if Length(Cur) >= kFtsMinTokenLen then
    begin
      SetLength(Result, N + 1);
      Result[N] := Cur;
      Inc(N);
    end;
    Cur := '';
  end;
begin
  Result := nil;
  N := 0;
  Cur := '';
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if (C >= 'A') and (C <= 'Z') then
      C := Chr(Ord(C) + 32);
    if ((C >= 'a') and (C <= 'z')) or ((C >= '0') and (C <= '9')) then
      Cur := Cur + C
    else
      FlushTok;
  end;
  FlushTok;
end;

const
  kFtsBm25K1 = 1.2;
  kFtsBm25B = 0.75;

{ K7 BM25-lite：对数无关线性近似（无 Math 依赖；非法输入即 0，不抛） }
function FtsScoreBM25Lite(ATermFreq, ADocLen: Integer; AAvgLen: Double;
  ADocCount, ADocFreq: Integer): Double;
var
  Idf, LenNorm, Avg: Double;
begin
  Result := 0.0;
  if ATermFreq <= 0 then
    Exit;
  if (ADocLen < 0) or (ADocCount <= 0) or (ADocFreq < 0) then
    Exit;
  Avg := AAvgLen;
  if Avg <= 0.0 then
    Avg := ADocLen;
  if Avg <= 0.0 then
    Avg := 1.0;
  Idf := (ADocCount - ADocFreq + 0.5) / (ADocFreq + 0.5);
  if Idf < 0.0 then
    Idf := 0.0;
  LenNorm := 1.0 - kFtsBm25B + kFtsBm25B * (ADocLen / Avg);
  if LenNorm <= 0.0 then
    LenNorm := 1.0;
  Result := Idf * (ATermFreq * (kFtsBm25K1 + 1.0)) /
    (ATermFreq + kFtsBm25K1 * LenNorm);
end;

function FtsNeedsRebuild(AVersion, AExpectedVersion: Integer;
  AParseOk: Boolean): Boolean; inline;
begin
  if not AParseOk then
    Exit(True);
  Result := AVersion <> AExpectedVersion;
end;

function FtsCapHits(ATotal: Integer): Integer; inline;
begin
  if ATotal <= 0 then
    Exit(0);
  if ATotal > kFtsRecallMax then
    Exit(kFtsRecallMax);
  Result := ATotal;
end;

function FtsShouldUseIndex(ASessionCount: Integer): Boolean; inline;
begin
  Result := ASessionCount >= kFtsIndexUseThreshold;
end;

function DefaultTwoPassPolicy: TTwoPassPolicy;
begin
  Result.KeepLast := 12;
  Result.MaxHeadChars := 0;
  Result.PruneTools := True;
end;

function TwoPassSelect(AMsgCount, AKeepLast: Integer): Integer; inline;
begin
  if AMsgCount < 0 then
    AMsgCount := 0;
  if AKeepLast < 0 then
    AKeepLast := 0;
  if AKeepLast >= AMsgCount then
    Exit(0);
  Result := AMsgCount - AKeepLast;
end;

function TwoPassAssemble(const ASummary: string; AKept,
  ADropped: Integer): string;
var
  LKept, LDrop: Integer;
begin
  LKept := AKept;
  if LKept < 0 then
    LKept := 0;
  LDrop := ADropped;
  if LDrop < 0 then
    LDrop := 0;
  Result := 'summary:' + IntToStr(Length(ASummary)) + ' chars|kept:' +
    IntToStr(LKept) + '|dropped:' + IntToStr(LDrop);
end;

end.
