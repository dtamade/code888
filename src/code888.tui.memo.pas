unit code888.tui.memo;

{**
 * M-memo codec — 备忘录纯函数面（零 IO，可单测）。
 *
 * 形态（借 grok-build v2 语义，拒存储技术直搬）：
 *   - 条目文件写一次（`inbox/<id>.json`），正文永不改写；
 *     置顶/归档只改 `index.json`（`{"v":1,"ids":[],"pinned":[],"archived":[]}`）。
 *   - 分桶：`<home>/memo/<workspaceKey>/`，跨会话恒定（借左树 fold.json
 *     跨会话论证）；`''` 键落 `_default` 全局桶（对齐 ProjectResolution 全局桶）。
 *   - 容错姿势对齐 foldpersist：坏 JSON/根非对象 → False；缺键给缺省；
 *     非字符串跳过；归一（跳空/去重保首/上限截断）读写共用单源。
 *   - 删除确认：fnv64 全文哈希（hex 16）+ 全文比对双保险，不自研哈希
 *    （core 无 BLAKE3，见 M0 审计；值不落盘比较，只做确认口径）。
 *   - 模板借 grok flush 四节形；空存入走 NO_REPLY（拒收 + 提示，不落盘）。
 *
 * 零 FPC RTL；只用 nextpas.core.json(.builder/.value) + fs.path +
 * checksum.fnv64 + text.conv/utf8 + tui.event（键分类）与 version 单源。
 * 不依赖 tree/session：序列化对输入零解释。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  nextpas.core.fs.path,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  nextpas.core.tui.event,
  code888.version;

type
  { 条目（内存 record；pinned/archived 由 index 合成，文件侧只读正文三件；
    SessionRef 为可选来源会话备注，空值合法，老数据缺键即空） }
  TMemoEntry = record
    Id: string;
    CreatedAt: string;
    UpdatedAt: string;   { v1 条目不可变，恒等于 CreatedAt；置顶/归档只改 index }
    Text: string;
    TopicHint: string;
    SessionRef: string;  { 来源会话 id（归属仍是项目工作区桶，仅检索维度） }
    Pinned: Boolean;
    Archived: Boolean;
    Hash: QWord;         { 全文 fnv64（读时由正文重算，盘上 hash 键仅审计） }
  end;
  TMemoEntryArray = array of TMemoEntry;
  { 下标数组（本单元自有；core.base 只供 TStringArray，不代定义整型数组） }
  TMemoIndexArray = array of Integer;

  { 键分类（overlay 独占输入；mkNone = 本层不接，落后续键路） }
  TMemoKey = (mkNone, mkUp, mkDown, mkConfirm, mkNew, mkNewTemplate,
    mkPin, mkArchive, mkDelete, mkDeleteYes, mkFilter, mkSessionOnly,
    mkAppend, mkBackspace, mkClose);

const
  { 协议版本 / 上限（version 单源；改值先改 pin，见 version CONTRACT §5） }
  kMemoVersion = CODE888_TUI_MEMO_VERSION;
  kMemoMaxBytes = CODE888_TUI_MEMO_MAX_BYTES;
  kMemoMaxCount = CODE888_TUI_MEMO_MAX_COUNT;

  { P2-126 编解码叶常量唯一文本环（超帽/坏体/根非对象/缺键四裸形；
    TryMemoEntryFromJson 四腿同词消费，门测同词钉住）。 }
  kMemoJsonTooLargeText = 'memo json too large';
  kMemoJsonParseErrorText = 'memo json parse error';
  kMemoRootNotObjectText = 'memo root not object';
  kMemoMissingIdTextText = 'memo missing id/text';

{ RB59b：'m-<UUIDv7 去横线 32 hex>'。**唯一性由本函数自己保证**——不接受调用方
  传入时钟/计数器（旧签名 `MemoIdNew(ATsCompact, ATick)` 的唯一性完全依赖调用方
  传入的 `GetTickCount64 mod 1000000`，它就是毫秒计数：同毫秒两次保存必撞同 id，
  `MemoStoreSaveJson` 走 `WriteAtomic` 按 id 落文件、已存在即覆盖，用户连存两条只剩
  一条且无报错。实测 200 次紧邻调用撞 199 次）。
  实现同 session `NewSessionId`：core 单调 UUIDv7（同毫秒靠 12 位计数器、超 4096/ms
  才推进逻辑时间戳、CSPRNG 种子），既唯一又可按 id 排序（列表用它做稳定次序）。 }
function MemoIdNew: string;
{ Id 合法：非空、无 / \、无 ..、无单点、无控制字符（复用会话 id 安全形；
  单点亦拒：'.' + '.json' 虽无害，但与会话 IsValidSessionId 对齐） }
function MemoIsValidId(const AId: string): Boolean;

{ 序列化：条目 → {"v":1,"id":..,"created_at":..,"text":..,"topic_hint":..,
  "session_ref":..,"hash":".."}（session_ref 空亦写，显式归属项目桶） }
function MemoEntryToJson(const AEntry: TMemoEntry): string;
{ 反序列化：容错（坏 JSON/根非对象 → False；缺键缺省；hash 键只审计，
  记录 Hash 一律由正文重算；pinned/archived 键若在则采纳，否则 False；
  session_ref 缺键/非字符串即空，老数据零迁移） }
function TryMemoEntryFromJson(const AJson: string; out AEntry: TMemoEntry;
  out AErr: string): Boolean;
{ P2-126 编解码文面单源（TryMemoEntryFromJson 超帽/坏体/根非对象/缺键四腿
  共四处手写，改词须四改；此处叶常量唯一文本环 + 纯函数，四腿同词消费，
  门测同词钉住）。 }
function MemoJsonTooLargeText: string; inline;
function MemoJsonParseErrorText: string; inline;
function MemoRootNotObjectText: string; inline;
function MemoMissingIdTextText: string; inline;

{ 归一（读写共用单源）：跳空串 → 去重保首 → 上限 kMemoMaxCount 截断保首 }
function MemoIdsNormalize(const AIds: array of string): TStringArray;

{ 落盘路径（纯串，单源）：空 home/key 回空串（调用方据此不落盘） }
function MemoRootPath(const AHome, AKey: string): string;
function MemoInboxDir(const AHome, AKey: string): string;
function MemoEntryPath(const AHome, AKey, AId: string): string;
function MemoIndexPath(const AHome, AKey: string): string;

{ 全文哈希（委托 core checksum.fnv64 单源；空文本返回偏移值） }
function MemoHashOf(const AText: string): QWord;
function MemoHashHex(AHash: QWord): string;

{ 预览：首行按字节帽截断（合法 UTF-8 边界收敛，不切断多字节序列；
  字节语义与 panel 标题行一致；空回 ''） }
function MemoPreview(const AText: string; AMaxBytes: Integer): string;
{ 退格：按码点删末字符（UTF8TrimLastChar 单源；空串回空串；
  与追加侧 UTF8EncodeToStr 按码点编码对称） }
function MemoEraseLastChar(const S: string): string;
{ 过滤：大小写折叠子串（text + topic_hint + id + session_ref 四面；
  空 needle 全匹配） }
function MemoMatches(const AText, ATopic, AId, ANeedle: string): Boolean;
function MemoMatchesEx(const AText, ATopic, AId, ASessionRef,
  ANeedle: string): Boolean;
function MemoFilterIndices(const AEntries: array of TMemoEntry;
  const ANeedle: string): TMemoIndexArray;
{ 会话来源过滤：空 ASessionId 即全量（弱关联默认视图）；非空即精确相等 }
function MemoSessionIndices(const AEntries: array of TMemoEntry;
  const ASessionId: string): TMemoIndexArray;
{ 排序：pinned 先 → created_at 降 → id 升（纯函数，返回下标序） }
function MemoSortIndices(const AEntries: array of TMemoEntry): TMemoIndexArray;

{ 四节模板（借 grok flush 形：Decisions/Technical context/Debugging/Problems） }
function MemoTemplateFourSections: string;
{ 空模板判定：trim 空或与模板逐字一致 → 空（NO_REPLY：拒收不落盘） }
function MemoIsBlank(const AText: string): Boolean;

{ 来源会话备注合法：空值合法（无备注）；非空沿用会话 id 安全形
  （复用 IsValidSessionId 形：无 / \、无 ..、无控制字符） }
function MemoIsValidSessionRef(const ARef: string): Boolean;
{ 备注归一：合法即 Trim 后原样，非法即空（落盘前收敛，不拒收正文） }
function MemoNormalizeSessionRef(const ARef: string): string;

{ 键分类（overlay 开时独占；mmNew 下字符/退格归编辑，其余键见枚举） }
function MemoKeyOf(AOpen: Boolean; AInEdit: Boolean; AInConfirm: Boolean;
  AInFilter: Boolean; const AEv: TKeyEvent): TMemoKey;

implementation

uses
  nextpas.core.checksum.fnv64,
  nextpas.core.id.uuid,
  nextpas.core.id.v7.monotonic,
  nextpas.core.text.conv,
  nextpas.core.text.utf8;

function MemoIdNew: string;
begin
  Result := 'm-' + UuidV7MonotonicRaw.ToStringNoDash;
end;

{ P2-126 编解码文面纯函数（叶常量唯一文本环） }
function MemoJsonTooLargeText: string; inline;
begin
  Result := kMemoJsonTooLargeText;
end;

function MemoJsonParseErrorText: string; inline;
begin
  Result := kMemoJsonParseErrorText;
end;

function MemoRootNotObjectText: string; inline;
begin
  Result := kMemoRootNotObjectText;
end;

function MemoMissingIdTextText: string; inline;
begin
  Result := kMemoMissingIdTextText;
end;

function MemoIsValidId(const AId: string): Boolean;
var
  I: Integer;
begin
  if AId = '' then
    Exit(False);
  if (AId = '.') or (AId = '..') then
    Exit(False);
  for I := 1 to System.Length(AId) do
    if (AId[I] = '/') or (AId[I] = '\') or (Ord(AId[I]) < 32) then
      Exit(False);
  if Pos('..', AId) > 0 then
    Exit(False);
  Result := True;
end;

function MemoEntryToJson(const AEntry: TMemoEntry): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('v');
  B.Int(kMemoVersion);
  B.Key('id');
  B.Str(AEntry.Id);
  B.Key('created_at');
  B.Str(AEntry.CreatedAt);
  B.Key('text');
  B.Str(AEntry.Text);
  B.Key('topic_hint');
  B.Str(AEntry.TopicHint);
  B.Key('session_ref');
  B.Str(AEntry.SessionRef);
  B.Key('hash');
  B.Str(MemoHashHex(MemoHashOf(AEntry.Text)));
  B.EndObject;
  Result := B.ToString;
end;

function TryMemoEntryFromJson(const AJson: string; out AEntry: TMemoEntry;
  out AErr: string): Boolean;
var
  Doc: IJsonDocument;
  Root: TJsonValue;
begin
  AEntry := Default(TMemoEntry);
  AErr := '';
  if System.Length(AJson) > kMemoMaxBytes then
  begin
    AErr := MemoJsonTooLargeText;
    Exit(False);
  end;
  Doc := JsonParse(AJson);
  if Doc.HasError then
  begin
    AErr := MemoJsonParseErrorText;
    Exit(False);
  end;
  Root := Doc.Root;
  if not Root.IsObject then
  begin
    AErr := MemoRootNotObjectText;
    Exit(False);
  end;
  if Root.ObjectHas('id') and Root.ObjectGet('id').IsStr then
    AEntry.Id := Root.ObjectGet('id').AsStr.ToString;
  if Root.ObjectHas('created_at') and Root.ObjectGet('created_at').IsStr then
    AEntry.CreatedAt := Root.ObjectGet('created_at').AsStr.ToString;
  if Root.ObjectHas('updated_at') and Root.ObjectGet('updated_at').IsStr then
    AEntry.UpdatedAt := Root.ObjectGet('updated_at').AsStr.ToString
  else
    AEntry.UpdatedAt := AEntry.CreatedAt;
  if Root.ObjectHas('text') and Root.ObjectGet('text').IsStr then
    AEntry.Text := Root.ObjectGet('text').AsStr.ToString;
  if Root.ObjectHas('topic_hint') and Root.ObjectGet('topic_hint').IsStr then
    AEntry.TopicHint := Root.ObjectGet('topic_hint').AsStr.ToString;
  if Root.ObjectHas('session_ref') and Root.ObjectGet('session_ref').IsStr then
    AEntry.SessionRef := MemoNormalizeSessionRef(
      Root.ObjectGet('session_ref').AsStr.ToString)
  else
    AEntry.SessionRef := '';
  if Root.ObjectHas('pinned') and Root.ObjectGet('pinned').IsBool then
    AEntry.Pinned := Root.ObjectGet('pinned').AsBool;
  if Root.ObjectHas('archived') and Root.ObjectGet('archived').IsBool then
    AEntry.Archived := Root.ObjectGet('archived').AsBool;
  { hash 键只审计：记录 Hash 一律由正文重算（正文为真相），坏值不拒收 }
  AEntry.Hash := MemoHashOf(AEntry.Text);
  if (AEntry.Id = '') or (AEntry.Text = '') then
  begin
    AErr := MemoMissingIdTextText;
    Exit(False);
  end;
  Result := True;
end;

function MemoIdsNormalize(const AIds: array of string): TStringArray;
var
  I, J, LK: Integer;
  LFound: Boolean;
begin
  Result := nil;
  LK := 0;
  for I := 0 to System.High(AIds) do
  begin
    if LK >= kMemoMaxCount then
      Break;
    if AIds[I] = '' then
      Continue;
    LFound := False;
    for J := 0 to LK - 1 do
      if Result[J] = AIds[I] then
      begin
        LFound := True;
        Break;
      end;
    if LFound then
      Continue;
    System.SetLength(Result, LK + 1);
    Result[LK] := AIds[I];
    Inc(LK);
  end;
end;

function MemoKeyDir(const AKey: string): string;
begin
  if AKey = '' then
    Result := '_default'
  else
    Result := AKey;
end;

function MemoRootPath(const AHome, AKey: string): string;
begin
  if AHome = '' then
    Exit('');
  Result := FsPathJoin([AHome, 'memo', MemoKeyDir(AKey)]);
end;

function MemoInboxDir(const AHome, AKey: string): string;
var
  LRoot: string;
begin
  LRoot := MemoRootPath(AHome, AKey);
  if LRoot = '' then
    Exit('');
  Result := FsPathJoin([LRoot, 'inbox']);
end;

function MemoEntryPath(const AHome, AKey, AId: string): string;
var
  LDir: string;
begin
  LDir := MemoInboxDir(AHome, AKey);
  if (LDir = '') or (not MemoIsValidId(AId)) then
    Exit('');
  Result := FsPathJoin([LDir, AId + '.json']);
end;

function MemoIndexPath(const AHome, AKey: string): string;
var
  LRoot: string;
begin
  LRoot := MemoRootPath(AHome, AKey);
  if LRoot = '' then
    Exit('');
  Result := FsPathJoin([LRoot, 'index.json']);
end;

function MemoHashOf(const AText: string): QWord;
begin
  Result := FNV1A64_OFFSET;
  if System.Length(AText) = 0 then
    Exit;
  Result := Fnv1a64Update(Result, Pointer(AText), System.Length(AText));
end;

function MemoHashHex(AHash: QWord): string;
begin
  Result := IntToHex(AHash, 16);
end;

function MemoPreview(const AText: string; AMaxBytes: Integer): string;
var
  LPos: Integer;
begin
  if (AText = '') or (AMaxBytes <= 0) then
    Exit('');
  LPos := Pos(#10, AText);
  if LPos > 0 then
    Result := System.Copy(AText, 1, LPos - 1)
  else
    Result := AText;
  if System.Length(Result) > AMaxBytes then
    Result := UTF8SafeTruncate(Result, AMaxBytes);
end;

function MemoEraseLastChar(const S: string): string;
begin
  Result := UTF8TrimLastChar(S);
end;

function MemoMatches(const AText, ATopic, AId, ANeedle: string): Boolean;
var
  LNeedle: string;
begin
  LNeedle := LowerCase(Trim(ANeedle));
  if LNeedle = '' then
    Exit(True);
  if Pos(LNeedle, LowerCase(AText)) > 0 then
    Exit(True);
  if (ATopic <> '') and (Pos(LNeedle, LowerCase(ATopic)) > 0) then
    Exit(True);
  if Pos(LNeedle, LowerCase(AId)) > 0 then
    Exit(True);
  Result := False;
end;

function MemoMatchesEx(const AText, ATopic, AId, ASessionRef,
  ANeedle: string): Boolean;
var
  LNeedle: string;
begin
  if MemoMatches(AText, ATopic, AId, ANeedle) then
    Exit(True);
  LNeedle := LowerCase(Trim(ANeedle));
  if LNeedle = '' then
    Exit(True);
  if (ASessionRef <> '') and (Pos(LNeedle, LowerCase(ASessionRef)) > 0) then
    Exit(True);
  Result := False;
end;

function MemoIsValidSessionRef(const ARef: string): Boolean;
var
  I: Integer;
begin
  if ARef = '' then
    Exit(True);
  if (ARef = '.') or (ARef = '..') then
    Exit(False);
  if Pos('..', ARef) > 0 then
    Exit(False);
  for I := 1 to System.Length(ARef) do
    if (ARef[I] = '/') or (ARef[I] = '\') or (Ord(ARef[I]) < 32) then
      Exit(False);
  Result := True;
end;

function MemoNormalizeSessionRef(const ARef: string): string;
var
  LTrim: string;
begin
  LTrim := Trim(ARef);
  if not MemoIsValidSessionRef(LTrim) then
    Exit('');
  Result := LTrim;
end;

function MemoSessionIndices(const AEntries: array of TMemoEntry;
  const ASessionId: string): TMemoIndexArray;
var
  I, LK: Integer;
  LSid: string;
begin
  Result := nil;
  LK := 0;
  { 查询串先归一（与写入/读入侧 MemoNormalizeSessionRef 对齐）；
    归一后空即全量，命中数封顶 kMemoMaxCount（UI 真路另行无帽，见 memoctl） }
  LSid := MemoNormalizeSessionRef(ASessionId);
  for I := 0 to System.High(AEntries) do
  begin
    if LK >= kMemoMaxCount then
      Break;
    if (LSid = '') or (AEntries[I].SessionRef = LSid) then
    begin
      System.SetLength(Result, LK + 1);
      Result[LK] := I;
      Inc(LK);
    end;
  end;
end;

function MemoFilterIndices(const AEntries: array of TMemoEntry;
  const ANeedle: string): TMemoIndexArray;
var
  I, LK: Integer;
begin
  Result := nil;
  LK := 0;
  { 命中数封顶 kMemoMaxCount（UI 真路另行无帽，见 memoctl.VisibleRows） }
  for I := 0 to System.High(AEntries) do
  begin
    if LK >= kMemoMaxCount then
      Break;
    if MemoMatchesEx(AEntries[I].Text, AEntries[I].TopicHint, AEntries[I].Id,
      AEntries[I].SessionRef, ANeedle) then
    begin
      System.SetLength(Result, LK + 1);
      Result[LK] := I;
      Inc(LK);
    end;
  end;
end;

function MemoSortIndices(const AEntries: array of TMemoEntry): TMemoIndexArray;
var
  I, J, N: Integer;
  LTmp: Integer;

  function Before(const A, B: Integer): Boolean;
  begin
    { pinned 先 }
    if AEntries[A].Pinned <> AEntries[B].Pinned then
      Exit(AEntries[A].Pinned);
    { created_at 降（ISO 固定形，字典序即时序） }
    if AEntries[A].CreatedAt <> AEntries[B].CreatedAt then
      Exit(AEntries[A].CreatedAt > AEntries[B].CreatedAt);
    { id 升（稳定决胜） }
    Result := AEntries[A].Id < AEntries[B].Id;
  end;

begin
  N := System.Length(AEntries);
  Result := nil;
  System.SetLength(Result, N);
  for I := 0 to N - 1 do
    Result[I] := I;
  for I := 1 to N - 1 do
  begin
    LTmp := Result[I];
    J := I - 1;
    while (J >= 0) and Before(LTmp, Result[J]) do
    begin
      Result[J + 1] := Result[J];
      Dec(J);
    end;
    Result[J + 1] := LTmp;
  end;
end;

function MemoTemplateFourSections: string;
begin
  Result := '## Decisions' + #10 + #10 +
    '## Technical context' + #10 + #10 +
    '## Debugging' + #10 + #10 +
    '## Problems' + #10;
end;

function MemoIsBlank(const AText: string): Boolean;
begin
  if Trim(AText) = '' then
    Exit(True);
  Result := Trim(AText) = Trim(MemoTemplateFourSections);
end;

function MemoKeyOf(AOpen: Boolean; AInEdit: Boolean; AInConfirm: Boolean;
  AInFilter: Boolean; const AEv: TKeyEvent): TMemoKey;
begin
  if not AOpen then
    Exit(mkNone);
  { 确认态：只认 y/yes 与退出 }
  if AInConfirm then
  begin
    case AEv.Code of
      kcEsc:
        Exit(mkClose);
      kcEnter:
        Exit(mkDeleteYes);
      kcChar:
        begin
          if (kmCtrl in AEv.Modifiers) or (kmAlt in AEv.Modifiers) then
            Exit(mkNone);
          if (AEv.Ch = Ord('y')) or (AEv.Ch = Ord('Y')) then
            Exit(mkDeleteYes);
          if (AEv.Ch = Ord('n')) or (AEv.Ch = Ord('N')) then
            Exit(mkClose);
          Exit(mkNone);
        end;
    else
      Exit(mkNone);
    end;
  end;
  { 新建编辑态：字符进缓冲，Esc/Enter/退格归编辑 }
  if AInEdit then
  begin
    case AEv.Code of
      kcEsc:
        Exit(mkClose);
      kcEnter:
        Exit(mkConfirm);
      kcBackspace:
        Exit(mkBackspace);
      kcChar:
        begin
          if (kmCtrl in AEv.Modifiers) or (kmAlt in AEv.Modifiers) then
            Exit(mkNone);
          if AEv.Ch < 32 then
            Exit(mkNone);
          Exit(mkAppend);
        end;
    else
      Exit(mkNone);
    end;
  end;
  { 过滤编辑态：字符/退格改串；Esc 清空并退出（与左树搜索同形），
    Enter 退出但保留过滤串（筛后浏览） }
  if AInFilter then
  begin
    case AEv.Code of
      kcEsc:
        Exit(mkClose);
      kcEnter:
        Exit(mkFilter);
      kcBackspace:
        Exit(mkBackspace);
      kcChar:
        begin
          if (kmCtrl in AEv.Modifiers) or (kmAlt in AEv.Modifiers) then
            Exit(mkNone);
          if AEv.Ch < 32 then
            Exit(mkNone);
          Exit(mkAppend);
        end;
    else
      Exit(mkNone);
    end;
  end;
  { 列表态 }
  case AEv.Code of
    kcEsc:
      Exit(mkClose);
    kcUp:
      Exit(mkUp);
    kcDown:
      Exit(mkDown);
    kcEnter:
      Exit(mkConfirm);
    kcChar:
      begin
        if (kmCtrl in AEv.Modifiers) or (kmAlt in AEv.Modifiers) then
          Exit(mkNone);
        case AEv.Ch of
          Ord('j'), Ord('J'):
            Exit(mkDown);
          Ord('k'), Ord('K'):
            Exit(mkUp);
          Ord('n'), Ord('N'):
            Exit(mkNew);
          Ord('T'):
            Exit(mkNewTemplate);
          Ord('p'), Ord('P'):
            Exit(mkPin);
          Ord('a'), Ord('A'):
            Exit(mkArchive);
          Ord('d'), Ord('D'):
            Exit(mkDelete);
          Ord('/'):
            Exit(mkFilter);
          Ord('s'), Ord('S'):
            Exit(mkSessionOnly);
        else
          Exit(mkNone);
        end;
      end;
  else
    Exit(mkNone);
  end;
end;

end.
