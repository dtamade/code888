unit code888.session.index;

{**
 * session/index — 会话列表外置索引（K6.3，session 单模块；拒 SQLite 不变）。
 *
 * 真源不动：`sessions/<wkey>/<id>/meta.json` 仍是唯一真相；本索引
 * `sessions/<wkey>/index.json` 为派生缓存（{version:1, entries:[...]}）。
 * Y-T1 流式边车：`sessions/<wkey>/index.jsonl` 与 json 同序快照（一行一 meta，
 * 单 #10 分隔、无尾换行；双写时边车先行、各自原子发布）；分页首选路经
 * ScanFileLines 单遍早停，坏行/空洞即退回 json 兼容路并回填自愈。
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
  { Y-T1 流式边车（与 index.json 同目录；新文件优先旧兼容读） }
  kSessionIndexJsonlFile = 'index.jsonl';
  { K7 FTS 阈（pure 切片单源；选路建议，不改真源） }
  kFtsRecallMax = 50;
  kFtsMinTokenLen = 2;
  kFtsIndexUseThreshold = 100;
  { Y-T4 健康抽样上限 32（超限即 ReachedCap，不随库放大） }
  kHealthSampleMax = 32;
  { Y-T4 长会话越窗阈值 2000（与 core SessionMemCap 同口径；越窗经 Mismatch 告警） }
  kHealthLongWindow = 2000;
  { Y-T3 先帽后排阈（实现常数；召回超此即先截候选再精排，门测钉住） }
  kFtsRankPresortCap = 200;
  { Y-T3 词频钳制（防爆炸；同 token 在单档计数上限） }
  kFtsMaxTermFreq = 32;

type
  { K7 两遍压缩策略（与 runtime.compact 溢出保留 12 同口径；执行不动） }
  TTwoPassPolicy = record
    KeepLast: Integer;
    MaxHeadChars: Integer;
    PruneTools: Boolean;
  end;

  { S-T1 真分页 keyset cursor（不透明 base64；解码失败即非法游标从头） }
  TSessionPageCursor = record
    AnchorUpdatedAt: string;
    AnchorId: string;
    Valid: Boolean;
  end;

  { S-T6 索引健康只读快照（无锁快照；损坏/版本/租约状态可查询） }
  { Y-T4 加法收口：旧字段序值不变；Stale=索引缺失/版本错/损坏，
    Mismatch=meta.event_count vs WAL 非空行背离数（含>2000越窗告警），
    TotalSessions=真源会话数；Skipped=抽样外跳过数，Unchanged=抽样内一致数 }
  TSessionIndexHealth = record
    NumScanned: Integer;
    ReachedCap: Boolean;
    Skipped: Integer;
    Unchanged: Integer;
    BytesRead: Int64;
    BootstrapGen: Integer;
    Healthy: Boolean;
    Stale: Boolean;
    Mismatch: Integer;
    TotalSessions: Integer;
  end;

{ 索引路径（sessions/<wkey>/index.json；空参即 ''） }
function SessionIndexPath(const AHome, AWorkspaceKey: string): string;
{ 边车路径（sessions/<wkey>/index.jsonl；空参即 ''；Y-T1 首选读路） }
function SessionIndexJsonlPath(const AHome, AWorkspaceKey: string): string;
{ 边车写（Updated 降序快照；单 #10 分隔、无尾换行、无尾空行；原子发布；
  空表即空文件；失败 False） }
function IndexWriteJsonl(const APath: string;
  const AEntries: array of TSessionMeta): Boolean;
{ 增量更新（单 peek 单 upsert；peek 失败 False；写回失败 False） }
function SessionIndexUpdate(const AHome, AWorkspaceKey,
  ASessionId: string): Boolean;
{ P02 删除后索引清理：从首选快照移除该 id 并原子写回（单次 O(n)）。
  索引缺失/不可读=True（读侧重建覆盖，无需清理）；写回失败=False。 }
function SessionIndexRemove(const AHome, AWorkspaceKey,
  ASessionId: string): Boolean;
{ 索引列表（含隐藏过滤 + Updated 降序；缺失/损坏即重建后返回） }
function SessionIndexList(const AHome, AWorkspaceKey: string;
  AIncludeHidden: Boolean = False): TSessionMetaArray;
{ 全量重建（ListSessions 真源 + 回写；失败 False） }
function SessionIndexRebuild(const AHome, AWorkspaceKey: string): Boolean;
{ 删索引（下次读侧重建；缺失亦 True） }
function SessionIndexDrop(const AHome, AWorkspaceKey: string): Boolean;
type
  { 索引行序号 / 排序排列（同一形状：索引快照下标数组） }
  TSessionIndexOrdinals = array of Integer;

{ 索引查找（id/title 子串，大小写不敏感；空 query 即全量索引列表；
  AMaxMatches>0 即命中数达帽早停，0 = 无界） }
function SessionIndexFind(const AHome, AWorkspaceKey, AQuery: string;
  AIncludeHidden: Boolean = False; AMaxMatches: Integer = 0): TSessionMetaArray;
{ 检索单源（T-15；SessionIndexFind 与门面 CollectSearchMatches 共用）：
  边车单遍 = 行级保守预筛（ASCII 无转义查询：`"`/`\`/控制字符之外才启用，
  JSON 只转义这些字节 + DEL，故预筛零漏召回）+ 谓词下推 + 命中帽早停；
  预筛跳过的行只做信封校验（`{`…`}`），坏信封/坏命中行即 stale 回退兼容路。
  AOrdinals 返回每条命中在索引快照中的行序号（门面 AIdx 保持全量表下标语义）。
  空 query 即全量（帽仍生效）；失败即空。 }
function SessionIndexSearch(const AHome, AWorkspaceKey, AQuery: string;
  AIncludeHidden: Boolean; AMaxMatches: Integer;
  out AOrdinals: TSessionIndexOrdinals): TSessionMetaArray;
{ 排序单源（纯内存、无 IO；T-15 生产调用链）：按 BM25-lite 分数降序的下标排列；
  先帽后排（候选先截 kFtsRankPresortCap=200，输出再 FtsCapHits=50）；
  直查 id 走 id 短路、零 token（CJK）走 raw 保底；零分项保序缀尾。 }
function RankSessionOrder(const ABase: TSessionMetaArray;
  const AQuery: string): TSessionIndexOrdinals;
{ 排序投影（RankSessionOrder 的物化薄包装；空 query 即原序全量） }
function RankSessionMetas(const ABase: TSessionMetaArray;
  const AQuery: string): TSessionMetaArray;
{ M-P2F2 打分排序查找（R-G30；同 SessionIndexFind 召回集 + FtsTokenize 分词 +
  FtsScoreBM25Lite 打分降序 + FtsCapHits 召回帽；零分项保序缀尾；
  空 query 即全量索引列表；失败语义与 SessionIndexFind 同：读失败即空；
  Y-T3 诚实化：真词频 + 真均长 + token 级 df + 双侧同 stemming + 先帽后排；
  unicode61 打底，CJK n-gram 仅留 ACjkNgram 参数位，不实现完整词表） }
function SessionIndexFindRanked(const AHome, AWorkspaceKey, AQuery: string;
  AIncludeHidden: Boolean = False; ACjkNgram: Integer = 0): TSessionMetaArray;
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
{ S-T1 真分页（keyset；不透明 cursor；limit+1 探边；旧全量入口保留兼容） }
function SessionPageCursorEncode(const AUpdatedAt, AId: string): string;
function SessionPageCursorDecode(const ACursor: string; out AUpdatedAt,
  AId: string): Boolean;
function SessionIndexListPaged(const AHome, AWorkspaceKey: string;
  ALimit: Integer; const ACursor: string; out ANextCursor: string;
  out AMore: Boolean; AIncludeHidden: Boolean = False): TSessionMetaArray;
{ S-T4 查询整形（切分→丢空→保守 stemming→AND；CJK raw 保底；契约不变） }
function FtsStemToken(const S: string): string;
function FtsBuildMatchQueries(const S: string): TStringArray;
function FtsIsDirectIdQuery(const S: string): Boolean;
function FtsHasCjk(const S: string): Boolean;
{ S-T6 健康快照（只读；无 IO 抛错；缺失/损坏即 Healthy=False） }
function SessionIndexHealth(const AHome, AWorkspaceKey: string): TSessionIndexHealth;

implementation

uses
  nextpas.core.bytes.ops,
  nextpas.core.encoding,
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

function SessionIndexJsonlPath(const AHome, AWorkspaceKey: string): string;
begin
  if (AHome = '') or (AWorkspaceKey = '') then
    Exit('');
  Result := PathJoin(PathJoin(PathJoin(AHome, 'sessions'), AWorkspaceKey),
    kSessionIndexJsonlFile);
end;

{ 由 index.json 全路径推导同目录边车（仅目录部分 + 固定文件名；空目录即裸文件名） }
function IndexJsonlSibling(const AIndexPath: string): string;
var
  LDir: string;
begin
  if AIndexPath = '' then
    Exit('');
  LDir := ExtractFileDir(AIndexPath);
  if LDir = '' then
    Exit(kSessionIndexJsonlFile);
  Result := PathJoin(LDir, kSessionIndexJsonlFile);
end;

function IndexWriteJsonl(const APath: string;
  const AEntries: array of TSessionMeta): Boolean;
var
  Sorted: TSessionMetaArray;
  I: Integer;
  S: string;
begin
  { Y-T1 边车写：拷贝后 SortSessionsByUpdatedDesc（Updated 降序，与 json 同序）；
    join 语义：单 #10 分隔、无尾换行、无尾空行；空表即空文件；
    Scanner 按行消费与尾换行有无无关，本约定由门测钉住。 }
  Result := False;
  if APath = '' then
    Exit;
  SetLength(Sorted, System.Length(AEntries));
  for I := 0 to High(AEntries) do
    Sorted[I] := AEntries[I];
  SortSessionsByUpdatedDesc(Sorted);
  S := '';
  for I := 0 to High(Sorted) do
  begin
    if I > 0 then
      S := S + #10;
    S := S + MetaToJSON(Sorted[I]);
  end;
  try
    WriteAtomic(APath, StringToBytes(S));
  except
    on E: Exception do
      Exit;
  end;
  Result := True;
end;

function IndexWrite(const APath: string;
  const AEntries: array of TSessionMeta): Boolean;
var
  B: IJsonBuilder;
  I: Integer;
  LJsonl: string;
begin
  { W3 S5 说明：包络三源（index/presence/checkpoint 的 {version,entries[]}
    写/验形）经评审保持三处独立——回调式收口需匿名函数/方法指针重排，
    在现有 FPC 体量与调用点下风险大于收益；原子发布已统一 WriteAtomic，
    坏档语义统一 False+读侧重建。本注释为评审结论，后移项见 CONTRACT。 }
  Result := False;
  if APath = '' then
    Exit;
  { Y-T1 双写：边车 index.jsonl 先行（新文件优先旧兼容读，写侧仍原子发布，
    两文件各自 WriteAtomic）；崩溃夹缝 = jsonl-newer，首选读路自洽
    （已排序快照），下次 Update 经首选路读回并双写弥合；边车失败即 False。 }
  LJsonl := IndexJsonlSibling(APath);
  if LJsonl <> '' then
    if not IndexWriteJsonl(LJsonl, AEntries) then
      Exit(False);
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
    { T-15 完整性：索引行必须带会话 id；空 id 行来自坏边车/手改文件，
      放行会在召回中引入幽灵条目并打乱行号对齐，一律判坏走重建/回退。 }
    if M.Id = '' then
      Exit(False);
    AEntries[I] := M;
  end;
  Result := True;
end;

{ 边车行读（严格：空行跳过，坏行/扫描异常即 False + 空数组；
  空文件即 True + 空数组，由调用方以 json 为准裁决） }
function IndexReadJsonlLines(const APath: string;
  out AEntries: TSessionMetaArray): Boolean;
var
  Scanner: IScanner;
  Line, Err: string;
  M: TSessionMeta;
  N: Integer;
begin
  Result := False;
  AEntries := nil;
  if APath = '' then
    Exit;
  try
    if not FileExists(APath) then
      Exit;
    Scanner := ScanFileLines(APath);
  except
    on E: Exception do
      Exit;
  end;
  N := 0;
  try
    while Scanner.Scan do
    begin
      Line := Trim(Scanner.Text);
      if Line = '' then
        Continue;
      if not TryMetaFromJSON(Line, M, Err) then
      begin
        AEntries := nil;
        Exit(False);
      end;
      if M.Id = '' then
      begin
        AEntries := nil;
        Exit(False);
      end;
      SetLength(AEntries, N + 1);
      AEntries[N] := M;
      Inc(N);
    end;
  except
    on E: Exception do
    begin
      AEntries := nil;
      Exit(False);
    end;
  end;
  Result := True;
end;

{ 首选路读（jsonl 存在且逐行可解析即优先；空边车以 json 为准，
  json 非空即 json 为准；边车坏行/缺失即退回 json；
  双不可读即 False，调用方走重建） }
function IndexReadPreferred(const AHome, AWorkspaceKey: string;
  out AEntries: TSessionMetaArray): Boolean;
var
  LPath, JPath: string;
begin
  Result := False;
  AEntries := nil;
  LPath := SessionIndexPath(AHome, AWorkspaceKey);
  JPath := SessionIndexJsonlPath(AHome, AWorkspaceKey);
  if (JPath <> '') and FileExists(JPath) and
    IndexReadJsonlLines(JPath, AEntries) then
  begin
    if System.Length(AEntries) > 0 then
      Exit(True);
    if IndexRead(LPath, AEntries) then
      Exit(True);
    AEntries := nil;
    Exit(False);
  end;
  Result := IndexRead(LPath, AEntries);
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
  { Y-T1 首选路读回（jsonl 优先、json 兼容；双不可读即全量重建）；
    写回经 IndexWrite 双写边车 + json。 }
  if not IndexReadPreferred(AHome, AWorkspaceKey, Cur) then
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

function SessionIndexRemove(const AHome, AWorkspaceKey,
  ASessionId: string): Boolean;
var
  LPath: string;
  Cur: TSessionMetaArray;
  I, N: Integer;
begin
  Result := False;
  LPath := SessionIndexPath(AHome, AWorkspaceKey);
  if (LPath = '') or (ASessionId = '') then
    Exit;
  if not IndexReadPreferred(AHome, AWorkspaceKey, Cur) then
  begin
    { 无索引/双不可读：读侧会重建，无需清理；破坏性删除已由调用方完成。 }
    Result := True;
    Exit;
  end;
  N := 0;
  SetLength(Cur, Length(Cur));
  for I := 0 to High(Cur) do
    if Cur[I].Id <> ASessionId then
    begin
      Cur[N] := Cur[I];
      Inc(N);
    end;
  SetLength(Cur, N);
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
  JPath: string;
begin
  { W3 S6 单源：删文件收口 core.DropFileIfExists（空参 False；缺失即 True）；
    Y-T1 双删：json 与边车 jsonl 同删（下次读侧重建双写回；
    剩单边即 stale，但 Drop 语义应干净）。 }
  Result := DropFileIfExists(SessionIndexPath(AHome, AWorkspaceKey));
  JPath := SessionIndexJsonlPath(AHome, AWorkspaceKey);
  if JPath <> '' then
    if not DropFileIfExists(JPath) then
      Result := False;
end;

{ T-15 行级保守预筛：JSON 只转义 `"`、`\`、<0x20 与 DEL（core text.escape
  JsonEscapeToBuilder），故「纯 ASCII 可打印且不含 `"`/`\`」的 needle 在原始行里
  出现即必要条件；否则退回逐行全解析（零漏召回优先）。 }
function RawPrefilterSafe(const ANeedle: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if ANeedle = '' then
    Exit;
  for I := 1 to System.Length(ANeedle) do
  begin
    if (ANeedle[I] < #32) or (ANeedle[I] > #126) then
      Exit;
    if (ANeedle[I] = '"') or (ANeedle[I] = '\') then
      Exit;
  end;
  Result := True;
end;

function AsciiCiEq(AC: AnsiChar; ANeedle: AnsiChar): Boolean; inline;
begin
  if AC = ANeedle then
    Exit(True);
  Result := (AC >= 'A') and (AC <= 'Z') and (AnsiChar(Ord(AC) + 32) = ANeedle);
end;

function RawLineHasNeedle(const ALine, ANeedle: string): Boolean;
var
  I, J, LL, LN: Integer;
begin
  LL := System.Length(ALine);
  LN := System.Length(ANeedle);
  if LN = 0 then
    Exit(True);
  if LL < LN then
    Exit(False);
  for I := 1 to LL - LN + 1 do
    if AsciiCiEq(ALine[I], ANeedle[1]) then
    begin
      J := 1;
      while (J < LN) and AsciiCiEq(ALine[I + J], ANeedle[J + 1]) do
        Inc(J);
      if J >= LN then
        Exit(True);
    end;
  Result := False;
end;

{ 预筛跳过行的廉价信封校验：坏信封（torn/截断/尾随垃圾）仍判 stale 回退，
  与旧「任一行解析失败即 stale」保持同一兜底面（深坏 JSON 且无 needle 的行
  不参与召回，跳过不影响召回集）。 }
function RawLineEnvelopeOk(const ALine: string): Boolean; inline;
begin
  Result := (ALine <> '') and (ALine[1] = '{') and
    (ALine[System.Length(ALine)] = '}');
end;

function SessionIndexSearch(const AHome, AWorkspaceKey, AQuery: string;
  AIncludeHidden: Boolean; AMaxMatches: Integer;
  out AOrdinals: TSessionIndexOrdinals): TSessionMetaArray;
var
  All, All2: TSessionMetaArray;
  LNeedle, LPath, Line, Err: string;
  I, N, Cap, Ordinal: Integer;
  M: TSessionMeta;
  Scanner: IScanner;
  Stale, LPre: Boolean;

  { 几何增长追加（防逐个 SetLength O(n²) 写放大，大召回仍线性）；
    AOrdinals 与 Result 同步扩容，命中下标始终与索引快照对齐。 }
  procedure Push(const AM: TSessionMeta; const AOrdinal: Integer);
  begin
    if N >= Cap then
    begin
      if Cap <= 0 then
        Cap := 64
      else
        Cap := Cap * 2;
      SetLength(Result, Cap);
      SetLength(AOrdinals, Cap);
    end;
    Result[N] := AM;
    AOrdinals[N] := AOrdinal;
    Inc(N);
  end;

begin
  Result := nil;
  AOrdinals := nil;
  LNeedle := LowerCase(Trim(AQuery));
  LPre := (LNeedle <> '') and RawPrefilterSafe(LNeedle);
  { S6 有界门：jsonl 边车存在即流式召回（逐行解析 + 谓词下推，
    与 ListPaged 首选路同源；坏行即 stale 退回兼容路，不抛）。 }
  LPath := SessionIndexJsonlPath(AHome, AWorkspaceKey);
  if (LPath <> '') and FileExists(LPath) then
  begin
    N := 0;
    Cap := 0;
    Ordinal := 0;
    Stale := False;
    try
      try
        Scanner := ScanFileLines(LPath);
      except
        on E: Exception do
          Stale := True;
      end;
      if not Stale then
        while Scanner.Scan do
        begin
          Line := Scanner.Text;
          { 仅在实际有首尾空白时才 Trim（避免 10 万行逐行分配） }
          if (Line <> '') and ((Line[1] <= ' ') or
            (Line[System.Length(Line)] <= ' ')) then
            Line := Trim(Line);
          if Line = '' then
            Continue;
          try
            if LPre then
            begin
              if not RawLineEnvelopeOk(Line) then
              begin
                Stale := True;
                Break;
              end;
              if not RawLineHasNeedle(Line, LNeedle) then
              begin
                Inc(Ordinal);
                Continue;
              end;
            end;
            if not TryMetaFromJSON(Line, M, Err) then
            begin
              Stale := True;
              Break;
            end;
            if M.Id = '' then
            begin
              Stale := True;
              Break;
            end;
            if (not AIncludeHidden) and M.Hidden then
            begin
              Inc(Ordinal);
              Continue;
            end;
            if (LNeedle = '') or SessionMetaMatchesQuery(M, LNeedle) then
            begin
              Push(M, Ordinal);
              if (AMaxMatches > 0) and (N >= AMaxMatches) then
              begin
                Inc(Ordinal);
                Break;
              end;
            end;
            Inc(Ordinal);
          except
            on E: Exception do
            begin
              Stale := True;
              Break;
            end;
          end;
        end;
    except
      on E: Exception do
        Stale := True;
    end;
    if not Stale then
    begin
      SetLength(Result, N);
      SetLength(AOrdinals, N);
      Exit;
    end;
    Result := nil;
    AOrdinals := nil;
  end;
  All := SessionIndexList(AHome, AWorkspaceKey, AIncludeHidden);
  { T-15 边车自愈（与 SessionIndexListPaged 同形）：stale（坏行/坏信封/扫描异常）
    即退回 json 兼容路并 best-effort 回填边车，避免每次检索都重扫坏边车；
    仅 json 可读非空时覆盖（禁空快照覆盖有效边车），回填失败不影响本次结果。 }
  if LPath <> '' then
    try
      if IndexRead(SessionIndexPath(AHome, AWorkspaceKey), All2) and
        (System.Length(All2) > 0) then
        IndexWriteJsonl(LPath, All2);
    except
      on E: Exception do
        ;
    end;
  N := 0;
  Cap := 0;
  for I := 0 to High(All) do
  begin
    if (AMaxMatches > 0) and (N >= AMaxMatches) then
      Break;
    { F-series Wave 1b: 匹配谓词单源（core.SessionMetaMatchesQuery；隐藏由上层 AIncludeHidden 过滤；
      与门面 CollectSearchMatches 同谓词同折叠（LowerCase(Trim) 预折叠），互链见 CONTRACT §6.6.2 FH-C）。 }
    if (LNeedle = '') or SessionMetaMatchesQuery(All[I], LNeedle) then
      Push(All[I], I);
  end;
  SetLength(Result, N);
  SetLength(AOrdinals, N);
end;

function SessionIndexFind(const AHome, AWorkspaceKey, AQuery: string;
  AIncludeHidden: Boolean; AMaxMatches: Integer): TSessionMetaArray;
var
  LOrdinals: TSessionIndexOrdinals;
begin
  Result := SessionIndexSearch(AHome, AWorkspaceKey, AQuery, AIncludeHidden,
    AMaxMatches, LOrdinals);
end;

{ M-P2F2 打分排序（同召回集 + token 打分降序 + 召回帽；零分保序缀尾；
  纯内存排序，小库可接受；打分非法即 0 不抛；
  Y-T3 诚实化：真词频 + 真均长 + token 级 df + 双侧同 stemming + 先帽后排；
  unicode61 打底，CJK n-gram 仅留 ACjkNgram 参数位，不实现完整词表。
  S-series 对称收敛：非空查询一律 FtsCapHits 截帽；UUID/hex 直查短路；
  零 token（CJK 等）走 raw 子串保底不空页；分词经 FtsBuildMatchQueries 单源） }
function RankSessionOrder(const ABase: TSessionMetaArray;
  const AQuery: string): TSessionIndexOrdinals;
var
  Toks: TStringArray;
  I, J, K, N, LOut, LDirect: Integer;
  Scores: array of Double;
  Freqs: array of Integer;
  DocLens: array of Integer;
  DocToks: array of TStringArray;
  Avg: Double;
  Swapped: Boolean;
  FIdx: Integer;
  Hay, LNeedle: string;
  Tf, LDocLen: Integer;
begin
  Result := nil;
  N := System.Length(ABase);
  if N = 0 then
    Exit;
  LNeedle := LowerCase(Trim(AQuery));
  { 空 query 即原序全量（调用方自负帽；生产两侧均早退，不进本函数） }
  if LNeedle = '' then
  begin
    SetLength(Result, N);
    for I := 0 to N - 1 do
      Result[I] := I;
    Exit;
  end;
  { UUID/hex 特路：id 直查，不进分词（借 grok UUID 短路思想，不抄 API） }
  if FtsIsDirectIdQuery(AQuery) then
  begin
    SetLength(Result, N);
    LDirect := 0;
    for I := 0 to N - 1 do
      if Pos(LNeedle, LowerCase(ABase[I].Id)) > 0 then
      begin
        Result[LDirect] := I;
        Inc(LDirect);
      end;
    SetLength(Result, FtsCapHits(LDirect));
    Exit;
  end;
  Toks := FtsBuildMatchQueries(AQuery);
  if System.Length(Toks) = 0 then
  begin
    { 零 token（CJK 整段等）：raw 子串即判据，保底不空页 }
    LOut := FtsCapHits(N);
    SetLength(Result, LOut);
    for I := 0 to LOut - 1 do
      Result[I] := I;
    Exit;
  end;
  { Y-T3 先帽后排：候选超 kFtsRankPresortCap 即先截，冒泡精排只在帽内；
    截断保序，不断言 wall-clock，只保大召回不劣于现行。 }
  if N > kFtsRankPresortCap then
    N := kFtsRankPresortCap;
  SetLength(Result, N);
  for I := 0 to N - 1 do
    Result[I] := I;
  SetLength(Scores, N);
  SetLength(Freqs, System.Length(Toks));
  SetLength(DocLens, N);
  SetLength(DocToks, N);
  Avg := 0.0;
  for I := 0 to N - 1 do
  begin
    { 单遍取 hay：字符长与 token 集同源一次算出，不做 Length(Hay) 双传；
      ACjkNgram 仅留参数位（CJK n-gram 可插拔），本章不实现完整词表。 }
    Hay := ABase[Result[I]].Id + ' ' + ABase[Result[I]].Title;
    DocToks[I] := FtsBuildMatchQueries(Hay);
    DocLens[I] := System.Length(Hay);
    Avg := Avg + DocLens[I];
  end;
  if N > 0 then
    Avg := Avg / N;
  for J := 0 to High(Toks) do
  begin
    { Y-T3 token 级 df：分词后集合比对，非 raw 子串。 }
    Freqs[J] := 0;
    for I := 0 to N - 1 do
      for K := 0 to High(DocToks[I]) do
        if DocToks[I][K] = Toks[J] then
        begin
          Inc(Freqs[J]);
          Break;
        end;
  end;
  for I := 0 to N - 1 do
  begin
    Scores[I] := 0.0;
    { Y-T3 真均长入参：复用已算 Avg，单遍 LDocLen 不双调 Length(Hay)。 }
    LDocLen := DocLens[I];
    for J := 0 to High(Toks) do
    begin
      { Y-T3 真词频计数：同 token 在 hay token 集内计数，上限钳制防爆炸；
        双侧同 stemming：hay 侧同样 FtsTokenize+Stem 后比对（见上 DocToks）。 }
      Tf := 0;
      for K := 0 to High(DocToks[I]) do
        if DocToks[I][K] = Toks[J] then
        begin
          Inc(Tf);
          if Tf >= kFtsMaxTermFreq then
            Break;
        end;
      if Tf > 0 then
        Scores[I] := Scores[I] + FtsScoreBM25Lite(Tf, LDocLen,
          Avg, N, Freqs[J]);
    end;
  end;
  { 冒泡降序（n ≤ 200 帽内；仅后者严格大于前者才交换，零分保序缀尾）。 }
  repeat
    Swapped := False;
    for I := 0 to N - 2 do
      if Scores[Result[I + 1]] > Scores[Result[I]] then
      begin
        FIdx := Result[I];
        Result[I] := Result[I + 1];
        Result[I + 1] := FIdx;
        Swapped := True;
      end;
  until not Swapped;
  { S-series 对称：补 50 帽（CONTRACT 已有 kFtsRecallMax，本次补实现） }
  LOut := FtsCapHits(N);
  SetLength(Result, LOut);
end;

function RankSessionMetas(const ABase: TSessionMetaArray;
  const AQuery: string): TSessionMetaArray;
var
  Order: TSessionIndexOrdinals;
  I: Integer;
begin
  Result := nil;
  Order := RankSessionOrder(ABase, AQuery);
  SetLength(Result, System.Length(Order));
  for I := 0 to High(Order) do
    Result[I] := ABase[Order[I]];
end;

{ M-P2F2 打分排序（同召回集 + token 打分降序 + 召回帽；零分保序缀尾；
  纯内存排序，小库可接受；打分非法即 0 不抛；
  Y-T3 诚实化：真词频 + 真均长 + token 级 df + 双侧同 stemming + 先帽后排；
  unicode61 打底，CJK n-gram 仅留 ACjkNgram 参数位，不实现完整词表。
  S-series 对称收敛：非空查询一律 FtsCapHits 截帽；UUID/hex 直查短路；
  零 token（CJK 等）走 raw 子串保底不空页；分词经 FtsBuildMatchQueries 单源。
  T-15 接活：生产查找/检索调用链 = 本函数；候选帽在 Find 侧早停（≤200），
  与旧「全扫后截 200」召回集逐条等价；直查 id 走无界（预筛下稀有查询成本低）。 }
function SessionIndexFindRanked(const AHome, AWorkspaceKey, AQuery: string;
  AIncludeHidden: Boolean; ACjkNgram: Integer): TSessionMetaArray;
var
  LCap: Integer;
begin
  Result := nil;
  if Trim(AQuery) = '' then
    Exit(SessionIndexFind(AHome, AWorkspaceKey, AQuery, AIncludeHidden, 0));
  if FtsIsDirectIdQuery(AQuery) then
    LCap := 0
  else
    LCap := kFtsRankPresortCap;
  Result := RankSessionMetas(
    SessionIndexFind(AHome, AWorkspaceKey, AQuery, AIncludeHidden, LCap),
    AQuery);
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

{ S-T1 不透明 keyset cursor（AnchorUpdatedAt|AnchorId 经 base64；非法即 False 从头） }
function SessionPageCursorEncode(const AUpdatedAt, AId: string): string;
begin
  Result := Base64Encode(StringToBytes(AUpdatedAt + '|' + AId));
end;

function SessionPageCursorDecode(const ACursor: string; out AUpdatedAt,
  AId: string): Boolean;
var
  Raw: TBytes;
  S: string;
  P: Integer;
begin
  Result := False;
  AUpdatedAt := '';
  AId := '';
  if Trim(ACursor) = '' then
    Exit;
  try
    Raw := Base64Decode(Trim(ACursor));
  except
    on E: Exception do
      Exit;
  end;
  if System.Length(Raw) = 0 then
    Exit;
  S := BytesToString(Raw);
  P := Pos('|', S);
  if P <= 0 then
    Exit;
  AUpdatedAt := Copy(S, 1, P - 1);
  AId := Copy(S, P + 1, System.Length(S) - P);
  if (AUpdatedAt = '') or (AId = '') then
    Exit;
  Result := True;
end;

{ Y-T1 真流式分页（(updated_at DESC,id DESC) 稳定序；limit+1 探边；
  cursor 非法/空即首面；limit<=0 即不限全量经 SessionIndexList 不变）。
  首选路：index.jsonl 经 ScanFileLines 单遍流式（隐藏过滤 + keyset skip
  下推行内；取满 ALimit+1 即 Break 早停，不做全量物化）。
  stale 即退回 json 兼容路（旧全量语义）并 best-effort 回填边车：
  坏行（含 torn-tail 残行）/扫描异常/空边车与 json 背离（json 非空或不可读），
  仅 json 可读非空时覆盖边车，避免空快照覆盖有效边车；回填失败不影响本页。 }
function SessionIndexListPaged(const AHome, AWorkspaceKey: string;
  ALimit: Integer; const ACursor: string; out ANextCursor: string;
  out AMore: Boolean; AIncludeHidden: Boolean): TSessionMetaArray;
var
  AU, AId: string;
  HasCursor: Boolean;
  LPath, JPath: string;
  Scanner: IScanner;
  Line, Err: string;
  M: TSessionMeta;
  Tmp: TSessionMetaArray;
  Take, N, LValid: Integer;
  Stale: Boolean;

  function IsOlder(const M: TSessionMeta): Boolean;
  begin
    { keyset older 谓词（借 opencode older() 思想，不抄 API）：
      (updated_at < anchor) 或 (= 且 id < anchorId)；双键稳定不漂移 }
    if M.UpdatedAt < AU then
      Exit(True);
    if M.UpdatedAt > AU then
      Exit(False);
    Result := M.Id < AId;
  end;

  { 兼容路：json 全量 + 内存切片（旧档无 jsonl 时的唯一真相；
    语义与旧实现完全一致；附带 best-effort 回填边车） }
  function SliceLegacy: TSessionMetaArray;
  var
    All, Full: TSessionMetaArray;
    I, Start, LTake, LN: Integer;
  begin
    Result := nil;
    All := SessionIndexList(AHome, AWorkspaceKey, AIncludeHidden);
    Start := 0;
    if HasCursor then
    begin
      Start := System.Length(All);
      for I := 0 to System.Length(All) - 1 do
        if IsOlder(All[I]) then
        begin
          Start := I;
          Break;
        end;
    end;
    if Start >= System.Length(All) then
      Exit(nil);
    { limit+1 探边（借 codex/opencode limit+1 思想）：多取一条判 more }
    LTake := ALimit + 1;
    LN := System.Length(All) - Start;
    if LN > LTake then
      LN := LTake;
    SetLength(Result, LN);
    for I := 0 to LN - 1 do
      Result[I] := All[Start + I];
    if System.Length(Result) > ALimit then
    begin
      AMore := True;
      SetLength(Result, ALimit);
      ANextCursor := SessionPageCursorEncode(
        Result[System.Length(Result) - 1].UpdatedAt,
        Result[System.Length(Result) - 1].Id);
    end;
    { 回填边车（fail-soft，不影响本页）：仅 json 可读非空时覆盖 }
    try
      if (JPath <> '') and IndexRead(LPath, Full) and
        (System.Length(Full) > 0) then
        IndexWriteJsonl(JPath, Full);
    except
      on E: Exception do
        ;
    end;
  end;

begin
  Result := nil;
  ANextCursor := '';
  AMore := False;
  if ALimit <= 0 then
    Exit(SessionIndexList(AHome, AWorkspaceKey, AIncludeHidden));
  HasCursor := SessionPageCursorDecode(ACursor, AU, AId);
  LPath := SessionIndexPath(AHome, AWorkspaceKey);
  JPath := SessionIndexJsonlPath(AHome, AWorkspaceKey);
  if (JPath = '') or (not FileExists(JPath)) then
    Exit(SliceLegacy);
  { 首选流式路：逐行解析 + 谓词下推 + 取满即停 }
  Take := ALimit + 1;
  N := 0;
  LValid := 0;
  Stale := False;
  SetLength(Result, Take);
  try
    try
      Scanner := ScanFileLines(JPath);
    except
      on E: Exception do
        Stale := True;
    end;
    if not Stale then
      while Scanner.Scan do
      begin
        Line := Trim(Scanner.Text);
        if Line = '' then
          Continue;
        if not TryMetaFromJSON(Line, M, Err) then
        begin
          Stale := True;
          Break;
        end;
        if M.Id = '' then
        begin
          Stale := True;
          Break;
        end;
        Inc(LValid);
        if (not AIncludeHidden) and M.Hidden then
          Continue;
        if HasCursor and (not IsOlder(M)) then
          Continue;
        Result[N] := M;
        Inc(N);
        { ReadStop 早停：已取 limit+1 即停，不再消费后续行 }
        if N >= Take then
          Break;
      end;
  except
    on E: Exception do
      Stale := True;
  end;
  { 空边车无法自证：以 json 为准；json 非空或不可读即走兼容路
    （不可读时兼容路承担重建语义；双方皆空即真空，直接空页） }
  if (not Stale) and (LValid = 0) then
  begin
    if IndexRead(LPath, Tmp) then
      Stale := System.Length(Tmp) > 0
    else
      Stale := True;
  end;
  if Stale then
  begin
    Result := nil;
    ANextCursor := '';
    AMore := False;
    Exit(SliceLegacy);
  end;
  SetLength(Result, N);
  if N > ALimit then
  begin
    AMore := True;
    SetLength(Result, ALimit);
    ANextCursor := SessionPageCursorEncode(
      Result[System.Length(Result) - 1].UpdatedAt,
      Result[System.Length(Result) - 1].Id);
  end;
end;

{ S-T4 保守 stemming（仅纯字母≥4；含数字/_/-/ss 结尾保持精确；拒英文规则套中文） }
function FtsStemToken(const S: string): string;
var
  I: Integer;
begin
  Result := S;
  if System.Length(S) < 4 then
    Exit;
  for I := 1 to System.Length(S) do
    if not (S[I] in ['a'..'z']) then
      Exit;
  if (System.Length(S) >= 2) and
    (Copy(S, System.Length(S) - 1, 2) = 'ss') then
    Exit;
  if (System.Length(S) > 4) and (S[System.Length(S)] = 's') and
    (S[System.Length(S) - 1] <> 's') then
    SetLength(Result, System.Length(S) - 1);
end;

{ S-T4 CJK 判定（非 ASCII 字节存在即真；raw 保底用） }
function FtsHasCjk(const S: string): Boolean;
var
  I: Integer;
begin
  for I := 1 to System.Length(S) do
    if Ord(S[I]) > 127 then
      Exit(True);
  Result := False;
end;

{ S-T4 UUID/hex 直查判定（连字符 UUID 或 ≥8 hex 前缀；不进分词） }
function FtsIsDirectIdQuery(const S: string): Boolean;
var
  T: string;
  I, HexN: Integer;
begin
  Result := False;
  T := LowerCase(Trim(S));
  if T = '' then
    Exit;
  if Pos('-', T) > 0 then
  begin
    HexN := 0;
    for I := 1 to System.Length(T) do
      if T[I] in ['0'..'9', 'a'..'f', '-'] then
        Inc(HexN);
    if (HexN >= 8) and (HexN = System.Length(T)) then
      Exit(True);
    Exit(False);
  end;
  if System.Length(T) < 8 then
    Exit;
  for I := 1 to System.Length(T) do
    if not (T[I] in ['0'..'9', 'a'..'f']) then
      Exit;
  Result := True;
end;

{ S-T4 查询整形（切分→丢空→保守 stemming；零 token 即空数组由调用方 raw 保底） }
function FtsBuildMatchQueries(const S: string): TStringArray;
var
  Base: TStringArray;
  I: Integer;
begin
  Result := nil;
  Base := FtsTokenize(S);
  SetLength(Result, System.Length(Base));
  for I := 0 to System.Length(Base) - 1 do
    Result[I] := FtsStemToken(Base[I]);
end;

{ Y-T4 健康快照收口（只读无锁快照，fail-open 不抛；IndexRead 判存活/Stale，
  ListSessions 真源计数 + 前 32 抽样对账 meta.event_count vs WAL 非空行，
  超限即 ReachedCap；>2000 越窗经 Mismatch 告警，不新增事件语义；
  Skipped=抽样外跳过数，Unchanged=抽样内一致数；
  DiskHasMoreEvents meta 先信语义不动） }
function SessionIndexHealth(const AHome, AWorkspaceKey: string): TSessionIndexHealth;
var
  Cur: TSessionMetaArray;
  TrueAll: TSessionMetaArray;
  IdxPath: string;
  I, N, DiskN: Integer;
begin
  Result.NumScanned := 0;
  Result.ReachedCap := False;
  Result.Skipped := 0;
  Result.Unchanged := 0;
  Result.BytesRead := 0;
  Result.BootstrapGen := kSessionIndexVersion;
  Result.Healthy := False;
  Result.Stale := True;
  Result.Mismatch := 0;
  Result.TotalSessions := 0;
  IdxPath := SessionIndexPath(AHome, AWorkspaceKey);
  if IdxPath = '' then
    Exit;
  try
    if IndexRead(IdxPath, Cur) then
    begin
      Result.NumScanned := System.Length(Cur);
      Result.ReachedCap := System.Length(Cur) >= kFtsRecallMax;
      try
        Result.BytesRead := FileSize(IdxPath);
      except
        on E: Exception do
          Result.BytesRead := 0;
      end;
      Result.Healthy := True;
      Result.Stale := False;
    end
    else
    begin
      Result.Healthy := False;
      Result.Stale := True;
    end;
  except
    on E: Exception do
    begin
      Result.Healthy := False;
      Result.Stale := True;
    end;
  end;
  try
    TrueAll := ListSessions(AHome, AWorkspaceKey, True);
  except
    on E: Exception do
      TrueAll := nil;
  end;
  Result.TotalSessions := System.Length(TrueAll);
  N := Result.TotalSessions;
  if N > kHealthSampleMax then
    N := kHealthSampleMax;
  Result.Skipped := Result.TotalSessions - N;
  if Result.TotalSessions > kHealthSampleMax then
    Result.ReachedCap := True;
  for I := 0 to N - 1 do
  begin
    DiskN := 0;
    try
      DiskN := CountEventLinesOnDisk(AHome, AWorkspaceKey, TrueAll[I].Id);
    except
      on E: Exception do
        DiskN := 0;
    end;
    if (TrueAll[I].EventCount <> DiskN) or
      (TrueAll[I].EventCount > kHealthLongWindow) or
      (DiskN > kHealthLongWindow) then
      Inc(Result.Mismatch)
    else
      Inc(Result.Unchanged);
  end;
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
