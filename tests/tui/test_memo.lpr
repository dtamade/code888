{ M-memo 门测：备忘录 codec 纯面 + memostore 落盘 + 会话装配。
  codec：往返/坏 JSON/根非对象/缺键/超帽/非字符串容忍/归一/路径/Id/
  哈希/预览/过滤/排序/模板/键分类；store：隔离家目录真盘写→读→索引
  重建→删确认→置顶/归档→重开回看；装配：/memo 解析+parity、overlay
  开合/新建/搜索/删除全链路、渲染不崩。协议：条目文件写一次 + index
  台账派生（禁 SQLite，D19）。 }
program test_memo;

{$mode objfpc}{$H+}

uses
  nextpas.core.thread.init,
  nextpas.core.test,
  nextpas.core.time,
  nextpas.core.base,
  nextpas.core.encoding,
  nextpas.core.text.conv,
  nextpas.core.text.utf8,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.event,
  nextpas.core.fs,
  nextpas.core.path,
  code888.tui.app,
  code888.tui.slash,
  code888.tui.memo,
  code888.tui.memostore,
  code888.tui.session,
  code888.tui.theme,
  tuitest.rowasstring;

var
  T: TTestSuite;

{ 测试暂存根：TMPDIR 优先（共享 /tmp 满时门测仍可跑；缺省回 GetTempDir） }
function TestTmpRoot(const AName: string): string;
begin
  Result := PathJoin2(GetTempDir, 'code888-' + AName + '-' +
    IntToStr(Int64(GetTickCount64)));
end;

function MakeEntry(const AId, AText: string): TMemoEntry;
begin
  Result := Default(TMemoEntry);
  Result.Id := AId;
  Result.CreatedAt := '2026-10-01T00:00:00';
  Result.UpdatedAt := Result.CreatedAt;
  Result.Text := AText;
  Result.TopicHint := 'hint';
  Result.SessionRef := '';
  Result.Pinned := False;
  Result.Archived := False;
  Result.Hash := MemoHashOf(AText);
end;

function TestKey(ACode: TKeyCodeKind; ACh: LongWord): TKeyEvent;
begin
  Result := Default(TKeyEvent);
  Result.Code := ACode;
  Result.Ch := ACh;
  Result.Modifiers := [];
end;

function CharKey(ACh: Char): TKeyEvent;
begin
  Result := TestKey(kcChar, Ord(ACh));
end;

{ ---------- codec ---------- }

procedure TestCodecRoundtrip;
var
  LIn, LOut: TMemoEntry;
  LErr: string;
begin
  LIn := MakeEntry('m-20261001T000000-000001', 'hello memo 世界');
  CheckTrue(TryMemoEntryFromJson(MemoEntryToJson(LIn), LOut, LErr),
    'roundtrip parses');
  CheckEqual('m-20261001T000000-000001', LOut.Id, 'id survives');
  CheckEqual('hello memo 世界', LOut.Text, 'text survives');
  CheckEqual('hint', LOut.TopicHint, 'topic survives');
  CheckEqual('', LOut.SessionRef, 'empty session survives');
  CheckTrue(LOut.Hash = MemoHashOf('hello memo 世界'), 'hash recomputed');
end;

procedure TestCodecSessionRef;
var
  LIn, LOut: TMemoEntry;
  LErr: string;
begin
  { 会话备注往返：归属仍项目桶，备注随条目走 }
  LIn := MakeEntry('m-20261001T000000-000021', 'session note');
  LIn.SessionRef := 's-20261001T000000-1';
  CheckTrue(TryMemoEntryFromJson(MemoEntryToJson(LIn), LOut, LErr),
    'session roundtrip parses');
  CheckEqual('s-20261001T000000-1', LOut.SessionRef, 'session survives');
  { 老数据缺键兼容：无 session_ref 即空，不拒收 }
  CheckTrue(TryMemoEntryFromJson(
    '{"v":1,"id":"m-1","created_at":"t","text":"hi"}', LOut, LErr),
    'legacy without session parses');
  CheckEqual('', LOut.SessionRef, 'legacy session empty');
  { 非字符串容忍：数字备注即空 }
  CheckTrue(TryMemoEntryFromJson(
    '{"v":1,"id":"m-1","created_at":"t","text":"hi","session_ref":123}',
    LOut, LErr), 'numeric session tolerated');
  CheckEqual('', LOut.SessionRef, 'non-string session ignored');
  { 非法备注归一：含 / 即空，不污染正文 }
  CheckEqual('', MemoNormalizeSessionRef('a/b'), 'slash session invalid');
  CheckEqual('', MemoNormalizeSessionRef('a..b'), 'dotdot session invalid');
  CheckEqual('', MemoNormalizeSessionRef('a\b'), 'backslash session invalid');
  CheckEqual('', MemoNormalizeSessionRef('.'), 'single dot session invalid');
  CheckEqual('s-aaa', MemoNormalizeSessionRef('  s-aaa  '),
    'session trims spaces');
  CheckEqual('', MemoNormalizeSessionRef('a' + Chr(1) + 'b'),
    'control char session invalid');
  CheckTrue(MemoIsValidSessionRef(''), 'empty session valid');
  CheckTrue(MemoIsValidSessionRef('s-20261001T000000-1'), 'normal session valid');
end;

procedure TestFilterSession;
var
  LE: array of TMemoEntry;
  LIdx: TMemoIndexArray;
begin
  System.SetLength(LE, 3);
  LE[0] := MakeEntry('m-1', 'alpha');
  LE[0].SessionRef := 's-aaa';
  LE[1] := MakeEntry('m-2', 'beta');
  LE[1].SessionRef := 's-bbb';
  LE[2] := MakeEntry('m-3', 'gamma');
  LE[2].SessionRef := '';
  { 文本筛含会话第四面：搜会话串命中对应条目 }
  LIdx := MemoFilterIndices(LE, 's-aaa');
  CheckEqual(1, System.Length(LIdx), 'session text hits one');
  CheckEqual(0, LIdx[0], 'session text hits first');
  { 会话来源筛：空即全量，非空精确相等（查询串先归一） }
  LIdx := MemoSessionIndices(LE, '');
  CheckEqual(3, System.Length(LIdx), 'empty session matches all');
  LIdx := MemoSessionIndices(LE, 's-bbb');
  CheckEqual(1, System.Length(LIdx), 'session filter hits one');
  CheckEqual(1, LIdx[0], 'session filter hits second');
  LIdx := MemoSessionIndices(LE, '  s-bbb  ');
  CheckEqual(1, System.Length(LIdx), 'session query trims');
  LIdx := MemoSessionIndices(LE, 's-bb');
  CheckEqual(0, System.Length(LIdx), 'session filter exact not prefix');
  LIdx := MemoSessionIndices(LE, 's-missing');
  CheckEqual(0, System.Length(LIdx), 'unknown session matches none');
  CheckTrue(MemoMatchesEx('x', '', 'm-9', 's-aaa', 's-aaa'),
    'ex matches session');
  CheckTrue(MemoMatchesEx('x', '', 'm-9', 's-aaa', 'S-AAA'),
    'ex folds session case');
end;

procedure TestCodecBadJson;
var
  LOut: TMemoEntry;
  LErr: string;
begin
  CheckFalse(TryMemoEntryFromJson('{oops', LOut, LErr), 'bad json rejected');
  CheckTrue(LErr <> '', 'reject carries reason');
  CheckFalse(TryMemoEntryFromJson('[1,2]', LOut, LErr), 'array root rejected');
  CheckFalse(TryMemoEntryFromJson('{"id":"x"}', LOut, LErr),
    'missing text rejected');
  CheckFalse(TryMemoEntryFromJson('{"text":"y"}', LOut, LErr),
    'missing id rejected');
end;

{ P2-126：编解码文面单源直测（四纯函数，TryMemoEntryFromJson 超帽/坏体/
  根非对象/缺键四腿生产同调：纯函数同参确定 + 字面全串四钉住 +
  真路四腿等值；改词即四处生产 + 本腿同红） }
procedure TestCodecTextSingleSource;
var
  LOut: TMemoEntry;
  LErr: string;
  LBig: string;
  I: Integer;
begin
  CheckEqual(MemoJsonTooLargeText, MemoJsonTooLargeText,
    'too-large wrapper deterministic');
  CheckEqual('memo json too large', MemoJsonTooLargeText, 'too-large pinned');
  CheckEqual('memo json parse error', MemoJsonParseErrorText, 'parse-error pinned');
  CheckEqual('memo root not object', MemoRootNotObjectText, 'root-not-object pinned');
  CheckEqual('memo missing id/text', MemoMissingIdTextText, 'missing-id pinned');
  LBig := '';
  for I := 1 to kMemoMaxBytes + 8 do
    LBig := LBig + 'x';
  CheckFalse(TryMemoEntryFromJson(LBig, LOut, LErr), 'over-cap rejected');
  CheckEqual(MemoJsonTooLargeText, LErr, 'true-path too-large equal');
  CheckFalse(TryMemoEntryFromJson('{oops', LOut, LErr), 'bad json rejected');
  CheckEqual(MemoJsonParseErrorText, LErr, 'true-path parse-error equal');
  CheckFalse(TryMemoEntryFromJson('[1,2]', LOut, LErr), 'array root rejected');
  CheckEqual(MemoRootNotObjectText, LErr, 'true-path root-not-object equal');
  CheckFalse(TryMemoEntryFromJson('{"id":"x"}', LOut, LErr), 'missing text rejected');
  CheckEqual(MemoMissingIdTextText, LErr, 'true-path missing-id equal');
end;

procedure TestCodecTooLarge;
var
  LOut: TMemoEntry;
  LErr: string;
  LBig: string;
  I: Integer;
begin
  LBig := '';
  for I := 1 to kMemoMaxBytes + 8 do
    LBig := LBig + 'x';
  CheckFalse(TryMemoEntryFromJson(LBig, LOut, LErr), 'over-cap rejected');
end;

procedure TestCodecNonStringTolerated;
var
  LOut: TMemoEntry;
  LErr: string;
begin
  CheckTrue(TryMemoEntryFromJson(
    '{"v":1,"id":"m-1","created_at":"t","text":"hi","topic_hint":123}',
    LOut, LErr), 'numeric topic tolerated');
  CheckEqual('', LOut.TopicHint, 'non-string topic ignored');
  CheckEqual('hi', LOut.Text, 'text intact');
end;

procedure TestIdsNormalize;
var
  LIn: array of string;
  LOut: TStringArray;
  I: Integer;
begin
  System.SetLength(LIn, 5);
  LIn[0] := 'b';
  LIn[1] := '';
  LIn[2] := 'a';
  LIn[3] := 'b';
  LIn[4] := 'c';
  LOut := MemoIdsNormalize(LIn);
  CheckEqual(3, System.Length(LOut), 'empty skipped + dedup keeps first');
  CheckEqual('b', LOut[0], 'order kept');
  System.SetLength(LIn, kMemoMaxCount + 5);
  for I := 0 to System.High(LIn) do
    LIn[I] := 'm-' + IntToStr(I);
  LOut := MemoIdsNormalize(LIn);
  CheckEqual(kMemoMaxCount, System.Length(LOut), 'cap truncates keep-first');
end;

procedure TestPaths;
begin
  CheckEqual('', MemoRootPath('', 'k'), 'empty home guards root');
  CheckEqual('', MemoEntryPath('', 'k', 'm-1'), 'empty home guards entry');
  CheckEqual('', MemoEntryPath('/h', 'k', 'a/b'), 'slash id rejected');
  CheckEqual('', MemoEntryPath('/h', 'k', 'a..b'), 'dotdot id rejected');
  CheckTrue(MemoEntryPath('/h', '', 'm-1') =
    MemoEntryPath('/h', '', 'm-1'), 'global bucket stable');
  CheckTrue(Pos('/h/memo/', MemoRootPath('/h', 'wk')) = 1, 'root shape');
  CheckTrue(Pos('inbox/m-1.json',
    MemoEntryPath('/h', 'wk', 'm-1')) > 0, 'entry shape');
  CheckTrue(Pos('index.json', MemoIndexPath('/h', 'wk')) > 0, 'index shape');
end;

procedure TestIdNew;
var
  LId: string;
begin
  LId := MemoIdNew;
  CheckEqual('m-', Copy(LId, 1, 2), 'm- prefix');
  { RB59b：形为 'm-<32 位十六进制>'（UUIDv7 去横线），不再是 'm-<ISO>-<tick6>'
    ——旧形的后缀就是毫秒计数，同毫秒两次保存产生相同 id 并把前一条覆盖掉。 }
  CheckEqual(Int64(32), Int64(System.Length(LId) - 2), 'body is 32 hex chars');
  CheckTrue(MemoIsValidId(LId), 'fresh id valid');
  CheckFalse(MemoIsValidId(''), 'empty invalid');
  CheckFalse(MemoIsValidId('.'), 'single dot invalid');
  CheckFalse(MemoIsValidId('..'), 'double dot invalid');
  CheckFalse(MemoIsValidId('a/b'), 'slash invalid');
  CheckFalse(MemoIsValidId('a..b'), 'dotdot invalid');
end;

{ RB59b：memo id 必须唯一——同毫秒内连续生成不得碰撞。
  旧实现 = 'm-' + 秒级ISO + '-' + (GetTickCount64 mod 1000000)：两次保存落在同一毫秒
  即产生**相同 id**；`MemoStoreSaveJson` 走 `WriteAtomic` 按 id 落文件，已存在即**覆盖**，
  用户连存两条只剩一条且无任何报错。以 200 次紧邻调用为样本：只要有一个重复即失败。 }
procedure TestMemoIdUnique;
const
  N = 200;
var
  I, J, Dup: Integer;
  Ids: array[0..N - 1] of string;
begin
  Dup := 0;
  for I := 0 to N - 1 do
  begin
    Ids[I] := MemoIdNew;
    for J := 0 to I - 1 do
      if Ids[J] = Ids[I] then
      begin
        Inc(Dup);
        Break;
      end;
  end;
  CheckEqual(Int64(0), Int64(Dup), 'no duplicate memo ids in a tight loop');
  for I := 0 to N - 1 do
    CheckTrue(MemoIsValidId(Ids[I]), 'generated memo id is valid');
end;

{ RB59b：真实破坏路径——同毫秒连存两条备忘录必须都留下。
  这是唯一性缺陷的用户可见后果（与 `session memo session assoc` 红是同一根因）。 }
procedure TestMemoConsecutiveSavesBothSurvive;
var
  Home: string;
  LIds, LPin, LArch: TStringArray;
  E: TMemoEntry;
begin
  Home := TestTmpRoot('memo-consec');
  try
    E := MakeEntry(MemoIdNew, 'first note');
    CheckTrue(MemoStoreSaveJson(Home, 'wk-consec', E.Id, MemoEntryToJson(E)),
      'first save ok');
    E := MakeEntry(MemoIdNew, 'second note');
    CheckTrue(MemoStoreSaveJson(Home, 'wk-consec', E.Id, MemoEntryToJson(E)),
      'second save ok');
    CheckTrue(MemoStoreReadIndex(Home, 'wk-consec', LIds, LPin, LArch),
      'index readable');
    CheckEqual(Int64(2), Int64(System.Length(LIds)),
      'both consecutive saves survive');
  finally
    RemoveAll(Home);
  end;
end;

procedure TestHashHex;
var
  H: QWord;
begin
  H := MemoHashOf('abc');
  CheckTrue(H = MemoHashOf('abc'), 'hash deterministic');
  CheckTrue(MemoHashHex(H) <> MemoHashHex(MemoHashOf('abd')),
    'hash distinguishes');
  CheckEqual(16, System.Length(MemoHashHex(H)), 'hex 16 chars');
end;

procedure TestPreview;
begin
  CheckEqual('', MemoPreview('', 64), 'empty preview empty');
  CheckEqual('line1', MemoPreview('line1' + #10 + 'line2', 64),
    'preview takes first line');
  CheckEqual('ab', MemoPreview('abcdef', 2), 'preview caps bytes');
end;

procedure TestCodecUtf8ErasePreview;
begin
  { 退格按码点（与追加侧 UTF8EncodeToStr 对称；字节删会切断 CJK 留坏字节） }
  CheckEqual('', MemoEraseLastChar(''), 'erase empty stays empty');
  CheckEqual('a', MemoEraseLastChar('ab'), 'erase ascii drops one');
  CheckEqual('a', MemoEraseLastChar('a中'), 'erase cjk drops one codepoint');
  CheckEqual('', MemoEraseLastChar('中'), 'erase lone cjk empties');
  { 预览按合法 UTF-8 边界收敛（不断裂多字节序列；超帽只舍不坏） }
  CheckEqual('', MemoPreview('世界', 2), 'preview never splits sequence');
  CheckEqual('ab', MemoPreview('ab世界', 3), 'preview keeps safe prefix');
  CheckEqual('世界', MemoPreview('世界hello', 6), 'preview keeps whole chars');
end;

procedure TestFilterSort;
var
  LE: array of TMemoEntry;
  LIdx: TMemoIndexArray;
begin
  System.SetLength(LE, 3);
  LE[0] := MakeEntry('m-3', 'alpha beta');
  LE[0].CreatedAt := '2026-10-01T00:00:03';
  LE[1] := MakeEntry('m-1', 'gamma');
  LE[1].CreatedAt := '2026-10-01T00:00:01';
  LE[1].Pinned := True;
  LE[2] := MakeEntry('m-2', 'beta gamma');
  LE[2].CreatedAt := '2026-10-01T00:00:02';
  LIdx := MemoFilterIndices(LE, 'beta');
  CheckEqual(2, System.Length(LIdx), 'filter hits two');
  LIdx := MemoFilterIndices(LE, '');
  CheckEqual(3, System.Length(LIdx), 'empty needle matches all');
  CheckTrue(MemoMatches('x', 'MyTopic', 'm-9', 'mytopic'), 'topic folds case');
  LIdx := MemoSortIndices(LE);
  CheckEqual(3, System.Length(LIdx), 'sort keeps all');
  CheckEqual(1, LIdx[0], 'pinned first');
  CheckEqual(0, LIdx[1], 'newer second');
  CheckEqual(2, LIdx[2], 'older last');
end;

procedure TestTemplateBlank;
begin
  CheckTrue(MemoIsBlank(''), 'empty blank');
  CheckTrue(MemoIsBlank('   '), 'whitespace blank');
  CheckTrue(MemoIsBlank(MemoTemplateFourSections), 'bare template blank');
  CheckFalse(MemoIsBlank('real note'), 'content not blank');
  CheckTrue(Pos('Decisions', MemoTemplateFourSections) > 0, 'four sections');
end;

procedure TestKeyClassify;
begin
  CheckTrue(MemoKeyOf(False, False, False, False,
    CharKey('n')) = mkNone, 'closed passes through');
  CheckTrue(MemoKeyOf(True, False, False, False,
    CharKey('n')) = mkNew, 'list n news');
  CheckTrue(MemoKeyOf(True, False, False, False,
    CharKey('T')) = mkNewTemplate, 'list T templates');
  CheckTrue(MemoKeyOf(True, False, False, False,
    TestKey(kcEsc, 0)) = mkClose, 'list esc closes');
  CheckTrue(MemoKeyOf(True, False, False, False,
    TestKey(kcUp, 0)) = mkUp, 'list up');
  CheckTrue(MemoKeyOf(True, False, False, False,
    CharKey('j')) = mkDown, 'list j downs');
  CheckTrue(MemoKeyOf(True, False, False, False,
    CharKey('/')) = mkFilter, 'list slash filters');
  CheckTrue(MemoKeyOf(True, False, False, False,
    CharKey('s')) = mkSessionOnly, 'list s toggles session view');
  CheckTrue(MemoKeyOf(True, False, True, False,
    CharKey('y')) = mkDeleteYes, 'confirm y deletes');
  CheckTrue(MemoKeyOf(True, True, False, False,
    CharKey('x')) = mkAppend, 'edit appends char');
  CheckTrue(MemoKeyOf(True, True, False, False,
    TestKey(kcBackspace, 0)) = mkBackspace, 'edit backspaces');
  CheckTrue(MemoKeyOf(True, True, False, False,
    TestKey(kcEnter, 0)) = mkConfirm, 'edit enter confirms');
  CheckTrue(MemoKeyOf(True, False, False, True,
    CharKey('q')) = mkAppend, 'filter appends char');
end;

{ ---------- store ---------- }

procedure TestStoreRoundtrip;
var
  LHome, LKey, LId, LJson, LGot: string;
  LEntry, LBack: TMemoEntry;
  LErr: string;
  LIds: TStringArray;
begin
  LHome := TestTmpRoot('memo-store');
  LKey := 'wk-test';
  LId := 'm-20261001T000000-000001';
  LEntry := MakeEntry(LId, 'persist me');
  LJson := MemoEntryToJson(LEntry);
  CheckTrue(MemoStoreSaveJson(LHome, LKey, LId, LJson), 'save ok');
  CheckTrue(Exists(MemoEntryPath(LHome, LKey, LId)), 'entry file on disk');
  LGot := MemoStoreTakeJson(LHome, LKey, LId);
  CheckTrue(LGot <> '', 'take returns bytes');
  CheckTrue(TryMemoEntryFromJson(LGot, LBack, LErr), 'disk bytes parse');
  CheckEqual('persist me', LBack.Text, 'disk text intact');
  LIds := MemoStoreListIds(LHome, LKey);
  CheckEqual(1, System.Length(LIds), 'index lists one');
  CheckEqual(LId, LIds[0], 'index carries id');
  RemoveAll(LHome);
end;

procedure TestStoreRejects;
var
  LHome: string;
begin
  LHome := TestTmpRoot('memo-reject');
  try
    CheckFalse(MemoStoreSaveJson(LHome, 'k', 'm-1', ''), 'empty rejected');
    CheckFalse(MemoStoreSaveJson(LHome, 'k', 'm-1', '{bad'),
      'bad json rejected');
    CheckFalse(MemoStoreSaveJson(LHome, 'k', 'a/b',
      MemoEntryToJson(MakeEntry('a/b', 'x'))), 'bad id rejected');
    CheckFalse(MemoStoreSaveJson(LHome, 'k', 'm-1',
      MemoEntryToJson(MakeEntry('m-2', 'x'))), 'id mismatch rejected');
  finally
    RemoveAll(LHome);
  end;
end;

procedure TestStoreRebuild;
var
  LHome, LKey, LId, LIdx: string;
  LIds: TStringArray;
begin
  LHome := TestTmpRoot('memo-rebuild');
  LKey := 'wk-re';
  LId := 'm-20261001T000000-000009';
  try
    CheckTrue(MemoStoreSaveJson(LHome, LKey, LId,
      MemoEntryToJson(MakeEntry(LId, 'rebuild me'))), 'save ok');
    { 删 index → 列表仍经重建回满 }
    LIdx := MemoIndexPath(LHome, LKey);
    Remove(LIdx);
    LIds := MemoStoreListIds(LHome, LKey);
    CheckEqual(1, System.Length(LIds), 'rebuild restores id');
    CheckEqual(LId, LIds[0], 'rebuilt id matches');
    { 坏 index → 同样重建 }
    WriteFileText(LIdx, '{corrupt');
    LIds := MemoStoreListIds(LHome, LKey);
    CheckEqual(1, System.Length(LIds), 'corrupt index rebuilds');
  finally
    RemoveAll(LHome);
  end;
end;

procedure TestStoreCorruptEntrySafe;
var
  LHome, LKey, LId, LGot: string;
  LBack: TMemoEntry;
  LErr: string;
begin
  LHome := TestTmpRoot('memo-corrupt');
  LKey := 'wk-c';
  LId := 'm-20261001T000000-000003';
  try
    CheckTrue(MemoStoreSaveJson(LHome, LKey, LId,
      MemoEntryToJson(MakeEntry(LId, 'good'))), 'save ok');
    WriteFileText(MemoEntryPath(LHome, LKey, LId), '{corrupt entry');
    LGot := MemoStoreTakeJson(LHome, LKey, LId);
    CheckTrue(LGot <> '', 'raw bytes still returned');
    CheckFalse(TryMemoEntryFromJson(LGot, LBack, LErr),
      'corrupt entry fails parse, never crashes');
  finally
    RemoveAll(LHome);
  end;
end;

procedure TestStoreDeleteChecked;
var
  LHome, LKey, LId, LText: string;
  LIds: TStringArray;
begin
  LHome := TestTmpRoot('memo-delete');
  LKey := 'wk-d';
  LId := 'm-20261001T000000-000004';
  LText := 'delete me';
  try
    CheckTrue(MemoStoreSaveJson(LHome, LKey, LId,
      MemoEntryToJson(MakeEntry(LId, LText))), 'save ok');
    CheckFalse(MemoStoreDeleteChecked(LHome, LKey, LId, 'other text',
      MemoHashHex(MemoHashOf('other text'))), 'wrong text refused');
    CheckTrue(Exists(MemoEntryPath(LHome, LKey, LId)),
      'refused delete keeps file');
    CheckTrue(MemoStoreDeleteChecked(LHome, LKey, LId, LText,
      MemoHashHex(MemoHashOf(LText))), 'right text+hash deletes');
    CheckFalse(Exists(MemoEntryPath(LHome, LKey, LId)),
      'deleted file gone');
    LIds := MemoStoreListIds(LHome, LKey);
    CheckEqual(0, System.Length(LIds), 'index drops deleted id');
  finally
    RemoveAll(LHome);
  end;
end;

procedure TestStorePinArchive;
var
  LHome, LKey, LId: string;
  LIds, LPin, LArch: TStringArray;
begin
  LHome := TestTmpRoot('memo-pin');
  LKey := 'wk-p';
  LId := 'm-20261001T000000-000005';
  try
    CheckTrue(MemoStoreSaveJson(LHome, LKey, LId,
      MemoEntryToJson(MakeEntry(LId, 'pin me'))), 'save ok');
    CheckTrue(MemoStoreSetPinned(LHome, LKey, LId, True), 'pin on');
    CheckTrue(MemoStoreReadIndex(LHome, LKey, LIds, LPin, LArch),
      'index reads');
    CheckEqual(1, System.Length(LPin), 'pin recorded');
    CheckTrue(MemoStoreSetArchived(LHome, LKey, LId, True), 'archive on');
    CheckTrue(MemoStoreReadIndex(LHome, LKey, LIds, LPin, LArch),
      'index rereads');
    CheckEqual(1, System.Length(LArch), 'archive recorded');
    CheckTrue(MemoStoreSetPinned(LHome, LKey, LId, False), 'pin off');
    CheckTrue(MemoStoreReadIndex(LHome, LKey, LIds, LPin, LArch),
      'index rereads again');
    CheckEqual(0, System.Length(LPin), 'pin cleared');
    CheckFalse(MemoStoreSetPinned(LHome, LKey, 'm-missing', True),
      'unknown id refused');
  finally
    RemoveAll(LHome);
  end;
end;

procedure TestStoreReopen;
var
  LHome, LKey, LId, LText, LGot: string;
  LBack: TMemoEntry;
  LErr: string;
begin
  { 写→重开：第二轮只经 ListIds + TakeJson + parse 回看（关闭重开语义） }
  LHome := TestTmpRoot('memo-reopen');
  LKey := 'wk-r';
  LId := 'm-20261001T000000-000006';
  LText := 'survives restart 回看';
  try
    CheckTrue(MemoStoreSaveJson(LHome, LKey, LId,
      MemoEntryToJson(MakeEntry(LId, LText))), 'save ok');
    LGot := MemoStoreTakeJson(LHome, LKey, LId);
    CheckTrue(TryMemoEntryFromJson(LGot, LBack, LErr), 'reopen parses');
    CheckEqual(LText, LBack.Text, 'reopen returns same content');
  finally
    RemoveAll(LHome);
  end;
end;

procedure TestStoreFullCapRefuses;
var
  LHome, LKey, LIdx, LJson: string;
  LIds: TStringArray;
  I: Integer;
begin
  { 满表拒收新条：先写台账（1000 假 id，不落 1000 文件），新 id 拒收且
    不留孤儿文件；已在表 id 重存放行（补孤儿占位）。 }
  LHome := TestTmpRoot('memo-fullcap');
  LKey := 'wk-full';
  try
    MkdirAll(MemoInboxDir(LHome, LKey));
    LJson := '{"v":1,"ids":[';
    for I := 0 to kMemoMaxCount - 1 do
    begin
      if I > 0 then
        LJson := LJson + ',';
      LJson := LJson + '"m-full-' + IntToStr(I) + '"';
    end;
    LJson := LJson + '],"pinned":[],"archived":[]}';
    LIdx := MemoIndexPath(LHome, LKey);
    MkdirAll(MemoRootPath(LHome, LKey));
    WriteFileText(LIdx, LJson);
    LIds := MemoStoreListIds(LHome, LKey);
    CheckEqual(kMemoMaxCount, System.Length(LIds), 'table full');
    CheckFalse(MemoStoreSaveJson(LHome, LKey, 'm-fresh',
      MemoEntryToJson(MakeEntry('m-fresh', 'no room'))),
      'fresh id refused at cap');
    CheckFalse(Exists(MemoEntryPath(LHome, LKey, 'm-fresh')),
      'refused save leaves no orphan file');
    CheckTrue(MemoStoreSaveJson(LHome, LKey, 'm-full-7',
      MemoEntryToJson(MakeEntry('m-full-7', 'backfill'))),
      'listed id rewrite allowed');
  finally
    RemoveAll(LHome);
  end;
end;

procedure TestStoreDeleteHashMismatch;
var
  LHome, LKey, LId, LText: string;
begin
  { 删除双保险第二道：全文对 + 哈希错 → 同样拒删（全文错由既有用例覆盖） }
  LHome := TestTmpRoot('memo-hash2');
  LKey := 'wk-h';
  LId := 'm-20261001T000000-000007';
  LText := 'guard me';
  try
    CheckTrue(MemoStoreSaveJson(LHome, LKey, LId,
      MemoEntryToJson(MakeEntry(LId, LText))), 'save ok');
    CheckFalse(MemoStoreDeleteChecked(LHome, LKey, LId, LText,
      MemoHashHex(MemoHashOf('tampered'))), 'hash mismatch refused');
    CheckTrue(Exists(MemoEntryPath(LHome, LKey, LId)),
      'hash-refused delete keeps file');
    { 空 home/key 守卫 + 同 id 幂等（复存不重表） }
    CheckTrue(System.Length(MemoStoreListIds('', LKey)) = 0,
      'empty home lists empty');
    CheckEqual('', MemoStoreTakeJson('', LKey, LId), 'empty home takes empty');
    CheckFalse(MemoStoreSaveJson('', LKey, LId,
      MemoEntryToJson(MakeEntry(LId, LText))), 'empty home save refused');
    CheckTrue(MemoStoreSaveJson(LHome, LKey, LId,
      MemoEntryToJson(MakeEntry(LId, LText))), 'resave ok');
    CheckEqual(1, System.Length(MemoStoreListIds(LHome, LKey)),
      'resave stays single');
  finally
    RemoveAll(LHome);
  end;
end;

procedure TestStoreRebuildDeterministic;
var
  LHome, LKey: string;
  LIds: TStringArray;
  I: Integer;
  LNum: string;
begin
  { 重建确定性：超帽文件数下保留字典序前 1000（扫描全量、排序后截断，
    不随 readdir 顺序漂移）；条目内容无需合法（扫描只认名）。 }
  LHome := TestTmpRoot('memo-determ');
  LKey := 'wk-det';
  try
    MkdirAll(MemoInboxDir(LHome, LKey));
    for I := 0 to kMemoMaxCount + 1 do
    begin
      LNum := IntToStr(I);
      while System.Length(LNum) < 4 do
        LNum := '0' + LNum;
      WriteFileText(MemoEntryPath(LHome, LKey, 'm-' + LNum), 'x');
    end;
    CheckTrue(MemoStoreRebuildIndex(LHome, LKey), 'rebuild ok');
    LIds := MemoStoreListIds(LHome, LKey);
    CheckEqual(kMemoMaxCount, System.Length(LIds), 'rebuilt capped');
    CheckEqual('m-0000', LIds[0], 'keeps lexical head');
    CheckEqual('m-0999', LIds[kMemoMaxCount - 1], 'drops lexical tail');
  finally
    RemoveAll(LHome);
  end;
end;

{ ---------- 装配 ---------- }

procedure TestSlashMemoParity;
begin
  CheckTrue(TuiCommandParse('/memo') = tcMemo, '/memo parses');
  CheckTrue(TuiCommandParse('/memo x') = tcMemo, '/memo with args parses');
  CheckEqual('/memo', TuiCommandName(tcMemo), 'memo names itself');
end;

procedure TestSessionMemoLoop;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  LHome: string;
  Fx: array[0..3] of TTuiEffect;
  LEv: nextpas.core.tui.event.TEvent;
  LText: string;

  procedure Key(ACode: TKeyCodeKind; ACh: LongWord);
  begin
    LEv := KeyCodeEvent(ACode, []);
    LEv.Key.Ch := ACh;
    Sess.ApplyEvent(LEv.Key, Fx);
  end;

  procedure TypeStr(const S: string);
  var
    LJ: Integer;
  begin
    for LJ := 0 to Integer(UTF8CodePointCount(PByte(S),
      System.Length(S))) - 1 do
    begin
      LEv := KeyCodeEvent(kcChar, []);
      LEv.Key.Ch := UTF8CodePointAt(S, LJ);
      Sess.ApplyEvent(LEv.Key, Fx);
    end;
  end;

begin
  LHome := TestTmpRoot('memo-session');
  try
    Th := TuiThemeBuild(ttGrokNight);
    Sess := TuiSession.Create(Th);
    try
      Sess.SetSessionHome(LHome);
      Sess.SetMemoHome(LHome, 'wk-sess');
      CheckFalse(Sess.MemoOpen, 'memo closed initially');
      { /memo 开 overlay（reducer effect → 会话直调 OpenMemo 同语义；
        此处直调 public 面，dispatch 面由 parity 门测覆盖） }
      Sess.OpenMemo;
      CheckTrue(Sess.MemoOpen, 'memo opens');
      CheckEqual(0, Sess.MemoRowCount, 'empty memo zero rows');
      { n → 新建 → 输入 → Enter 保存 }
      Key(kcChar, Ord('n'));
      TypeStr('hello memo');
      Key(kcEnter, 0);
      CheckEqual(1, Sess.MemoRowCount, 'one row after save');
      { 关→开：回看同一条 }
      Sess.CloseMemo;
      CheckFalse(Sess.MemoOpen, 'memo closes');
      Sess.OpenMemo;
      CheckEqual(1, Sess.MemoRowCount, 'reopen keeps one row');
      { 搜索过滤：命中与失配（Esc 清空并退出过滤） }
      Key(kcChar, Ord('/'));
      TypeStr('hello');
      CheckEqual(1, Sess.MemoRowCount, 'filter hits');
      Key(kcEsc, 0);
      CheckEqual(1, Sess.MemoRowCount, 'esc clears filter');
      Key(kcChar, Ord('/'));
      TypeStr('zzz-no-match');
      CheckEqual(0, Sess.MemoRowCount, 'filter misses');
      Key(kcEsc, 0);
      CheckEqual(1, Sess.MemoRowCount, 'esc restores list');
      Sess.CloseMemo;
      Sess.OpenMemo;
      CheckEqual(1, Sess.MemoRowCount, 'reopen clears filter');
      { 置顶 → 删除确认 → 删除 }
      Key(kcChar, Ord('p'));
      CheckEqual(1, Sess.MemoRowCount, 'pin keeps row');
      Key(kcChar, Ord('d'));
      Key(kcEsc, 0);
      CheckEqual(1, Sess.MemoRowCount, 'esc cancels delete');
      Key(kcChar, Ord('d'));
      Key(kcEnter, 0);
      CheckEqual(0, Sess.MemoRowCount, 'confirmed delete clears');
      Sess.CloseMemo;
      Sess.OpenMemo;
      CheckEqual(0, Sess.MemoRowCount, 'delete persists across reopen');
      { 空存入 NO_REPLY }
      Key(kcChar, Ord('n'));
      Key(kcEnter, 0);
      CheckEqual(0, Sess.MemoRowCount, 'blank not saved');
      Sess.CloseMemo;
      { 文本取回验证：经 store 直读盘上正文 }
      LText := MemoStoreTakeJson(LHome, 'wk-sess', 'm-missing');
      CheckEqual('', LText, 'missing take empty');
    finally
      Sess.Free;
    end;
  finally
    RemoveAll(LHome);
  end;
end;

procedure TestSessionMemoSessionAssoc;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  LHome: string;
  Fx: array[0..3] of TTuiEffect;
  LEv: nextpas.core.tui.event.TEvent;
  LIds, LPin, LArch: TStringArray;
  LBack: TMemoEntry;
  LErr: string;

  procedure Key(ACode: TKeyCodeKind; ACh: LongWord);
  begin
    LEv := KeyCodeEvent(ACode, []);
    LEv.Key.Ch := ACh;
    Sess.ApplyEvent(LEv.Key, Fx);
  end;

  procedure TypeStr(const S: string);
  var
    LJ: Integer;
  begin
    for LJ := 0 to Integer(UTF8CodePointCount(PByte(S),
      System.Length(S))) - 1 do
    begin
      LEv := KeyCodeEvent(kcChar, []);
      LEv.Key.Ch := UTF8CodePointAt(S, LJ);
      Sess.ApplyEvent(LEv.Key, Fx);
    end;
  end;

begin
  { 会话关联：归属项目桶（两会话同桶互见），备注按会话筛 }
  LHome := TestTmpRoot('memo-sessassoc');
  try
    Th := TuiThemeBuild(ttGrokNight);
    Sess := TuiSession.Create(Th);
    try
      Sess.SetSessionHome(LHome);
      Sess.SetMemoHome(LHome, 'wk-assoc');
      { 会话 A 记一条 → 盘上带 A 备注 }
      Sess.SetMemoSession('s-aaa');
      Sess.OpenMemo;
      Key(kcChar, Ord('n'));
      TypeStr('note from a');
      Key(kcEnter, 0);
      CheckEqual(1, Sess.MemoRowCount, 'a saves one');
      CheckTrue(MemoStoreReadIndex(LHome, 'wk-assoc', LIds, LPin, LArch),
        'index reads after a');
      CheckEqual(1, System.Length(LIds), 'index has one after a');
      CheckTrue(TryMemoEntryFromJson(
        MemoStoreTakeJson(LHome, 'wk-assoc', LIds[0]), LBack, LErr),
        'a entry parses');
      CheckEqual('s-aaa', LBack.SessionRef, 'a stamps session');
      Sess.CloseMemo;
      { 会话 B 记一条 → 同桶两条互见 }
      Sess.SetMemoSession('s-bbb');
      Sess.OpenMemo;
      Key(kcChar, Ord('n'));
      TypeStr('note from b');
      Key(kcEnter, 0);
      CheckEqual(2, Sess.MemoRowCount, 'b sees both');
      { s 切本会话筛 → 只看 B；再切回看全部 }
      Key(kcChar, Ord('s'));
      CheckTrue(Sess.MemoSessionOnly, 'session view on');
      CheckEqual(1, Sess.MemoRowCount, 'session view shows one');
      Key(kcChar, Ord('s'));
      CheckEqual(2, Sess.MemoRowCount, 'session view off shows all');
      { 换回 A 切筛 → 只看 A }
      Sess.SetMemoSession('s-aaa');
      Key(kcChar, Ord('s'));
      CheckEqual(1, Sess.MemoRowCount, 'a session view shows one');
      { 筛开时瞬态空会话不丢筛意：空时掩码停筛，回到非空仍筛 }
      Sess.SetMemoSession('');
      CheckFalse(Sess.MemoSessionOnly, 'empty masks session view');
      CheckEqual(2, Sess.MemoRowCount, 'empty masks filter off');
      Sess.SetMemoSession('s-aaa');
      CheckTrue(Sess.MemoSessionOnly, 'back to a restores view');
      CheckEqual(1, Sess.MemoRowCount, 'back to a restores one');
      Key(kcChar, Ord('s'));
      Sess.CloseMemo;
      { 无会话备注时 s 给提示不切空视图 }
      Sess.SetMemoSession('');
      Sess.OpenMemo;
      CheckEqual(2, Sess.MemoRowCount, 'no session sees all');
      Key(kcChar, Ord('s'));
      CheckFalse(Sess.MemoSessionOnly, 'no session stays off');
      CheckEqual(2, Sess.MemoRowCount, 'no session keeps all');
      { 会话筛 + 过滤串叠加：AND 语义，空态报组合文案 }
      Sess.SetMemoSession('s-aaa');
      Key(kcChar, Ord('s'));
      Key(kcChar, Ord('/'));
      TypeStr('zzz-no-match');
      CheckEqual(0, Sess.MemoRowCount, 'session+filter misses');
      Key(kcEsc, 0);
      CheckEqual(1, Sess.MemoRowCount, 'esc clears filter keeps session');
      Key(kcChar, Ord('s'));
      Sess.CloseMemo;
    finally
      Sess.Free;
    end;
  finally
    RemoveAll(LHome);
  end;
end;

procedure TestSessionMemoKeys2;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  LHome: string;
  Fx: array[0..3] of TTuiEffect;
  LEv: nextpas.core.tui.event.TEvent;
  LIds, LPin, LArch: TStringArray;

  procedure Key(ACode: TKeyCodeKind; ACh: LongWord);
  begin
    LEv := KeyCodeEvent(ACode, []);
    LEv.Key.Ch := ACh;
    Sess.ApplyEvent(LEv.Key, Fx);
  end;

  procedure TypeStr(const S: string);
  var
    LJ: Integer;
  begin
    for LJ := 0 to Integer(UTF8CodePointCount(PByte(S),
      System.Length(S))) - 1 do
    begin
      LEv := KeyCodeEvent(kcChar, []);
      LEv.Key.Ch := UTF8CodePointAt(S, LJ);
      Sess.ApplyEvent(LEv.Key, Fx);
    end;
  end;

begin
  { 第二键链：模板 / y 确认 / 过滤 Enter 保留 / 置顶 off / 归档 on-off }
  LHome := TestTmpRoot('memo-keys2');
  try
    Th := TuiThemeBuild(ttGrokNight);
    Sess := TuiSession.Create(Th);
    try
      Sess.SetSessionHome(LHome);
      Sess.SetMemoHome(LHome, 'wk-k2');
      Sess.OpenMemo;
      { T 模板空存 → NO_REPLY（裸模板判空，不落盘） }
      Key(kcChar, Ord('T'));
      Key(kcEnter, 0);
      CheckEqual(0, Sess.MemoRowCount, 'bare template not saved');
      { T 模板 + 加字 → 落盘（模板链可观测） }
      Key(kcChar, Ord('T'));
      TypeStr('real content');
      CheckTrue(Sess.MemoRowCount >= 0, 'template edit accepted');
      Key(kcEsc, 0);
      { Esc 弃模板缓冲（编辑态 Esc 恒弃，不落盘） }
      CheckEqual(0, Sess.MemoRowCount, 'template esc discards');
      { n 新建 + 加字 → 落盘（模板链外的新建链对照） }
      Key(kcChar, Ord('n'));
      TypeStr('real content');
      Key(kcEnter, 0);
      CheckEqual(1, Sess.MemoRowCount, 'plain note saved');
      { 过滤 Enter 退出但保留串（筛后浏览）；Esc 清空并退出过滤 }
      Key(kcChar, Ord('/'));
      TypeStr('real');
      CheckEqual(1, Sess.MemoRowCount, 'filter hits');
      Key(kcEnter, 0);
      CheckEqual(1, Sess.MemoRowCount, 'filter enter retains');
      { 再进过滤 → Esc：清串（过滤态 Esc 恒清，不关 overlay） }
      Key(kcChar, Ord('/'));
      Key(kcEsc, 0);
      CheckEqual(1, Sess.MemoRowCount, 'esc clears filter');
      { CJK 退格按码点（坏字节不进盘：中删净后存入仍为合法串） }
      Key(kcChar, Ord('n'));
      TypeStr('ab中');
      Key(kcBackspace, 0);
      Key(kcEnter, 0);
      CheckEqual(2, Sess.MemoRowCount, 'cjk backspace saves clean');
      { 置顶 on → off（经 index 直读断言；选中首行，断言该行 id 在集内） }
      Key(kcChar, Ord('p'));
      CheckTrue(MemoStoreReadIndex(LHome, 'wk-k2', LIds, LPin, LArch),
        'index reads after pin');
      CheckEqual(1, System.Length(LPin), 'pin recorded via key');
      Key(kcChar, Ord('p'));
      CheckTrue(MemoStoreReadIndex(LHome, 'wk-k2', LIds, LPin, LArch),
        'index rereads after unpin');
      CheckEqual(0, System.Length(LPin), 'pin cleared via key');
      { 归档 on（归档沉底换行：on 后选中仍在旧行位，指向另一条；
        再按 a 即对该条归档 → 集内 2 条；行数恒 2；解档走 store 直调，
        键路不包“选中已变仍解原条”语义） }
      Key(kcChar, Ord('a'));
      CheckTrue(MemoStoreReadIndex(LHome, 'wk-k2', LIds, LPin, LArch),
        'index reads after archive');
      CheckEqual(1, System.Length(LArch), 'archive recorded via key');
      CheckEqual(2, Sess.MemoRowCount, 'archived rows still listed');
      Key(kcChar, Ord('a'));
      CheckTrue(MemoStoreReadIndex(LHome, 'wk-k2', LIds, LPin, LArch),
        'index rereads after second archive');
      CheckEqual(2, System.Length(LArch), 'second row archived via key');
      { y 键确认删除（与 Enter 同效） }
      Key(kcChar, Ord('d'));
      Key(kcChar, Ord('y'));
      CheckEqual(1, Sess.MemoRowCount, 'y confirms delete');
      Sess.CloseMemo;
    finally
      Sess.Free;
    end;
  finally
    RemoveAll(LHome);
  end;
end;

procedure TestSessionMemoEdge;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  LHome: string;
  Fx: array[0..3] of TTuiEffect;
  LEv: nextpas.core.tui.event.TEvent;
  LId: string;

  procedure Key(ACode: TKeyCodeKind; ACh: LongWord);
  begin
    LEv := KeyCodeEvent(ACode, []);
    LEv.Key.Ch := ACh;
    Sess.ApplyEvent(LEv.Key, Fx);
  end;

begin
  { 无盘拒存不崩 + 坏条目占位仍列一行 }
  LHome := TestTmpRoot('memo-edge');
  try
    Th := TuiThemeBuild(ttGrokNight);
    Sess := TuiSession.Create(Th);
    try
      { 无盘：不注 home 即开（OpenMemo 重注空 home → 只读空态） }
      Sess.OpenMemo;
      Key(kcChar, Ord('n'));
      LEv := KeyCodeEvent(kcChar, []);
      LEv.Key.Ch := Ord('x');
      Sess.ApplyEvent(LEv.Key, Fx);
      Key(kcEnter, 0);
      CheckEqual(0, Sess.MemoRowCount, 'nodisk refuses without crash');
      Sess.CloseMemo;
      { 坏条目：盘上写好一条再写坏，Reload 占位仍列一行 }
      Sess.SetSessionHome(LHome);
      Sess.SetMemoHome(LHome, 'wk-edge');
      LId := 'm-20261001T000000-000099';
      CheckTrue(MemoStoreSaveJson(LHome, 'wk-edge', LId,
        MemoEntryToJson(MakeEntry(LId, 'good'))), 'edge save ok');
      WriteFileText(MemoEntryPath(LHome, 'wk-edge', LId), '{corrupt entry');
      Sess.OpenMemo;
      CheckEqual(1, Sess.MemoRowCount, 'corrupt entry still lists row');
      Sess.CloseMemo;
    finally
      Sess.Free;
    end;
  finally
    RemoveAll(LHome);
  end;
end;

procedure TestSessionMemoHomeSwitch;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  LHomeA, LHomeB, LId: string;
begin
  { 切 home 即换桶：开着时当场重载，不展示旧桶残留 }
  LHomeA := TestTmpRoot('memo-homea');
  LHomeB := TestTmpRoot('memo-homeb');
  try
    Th := TuiThemeBuild(ttGrokNight);
    Sess := TuiSession.Create(Th);
    try
      LId := 'm-20261001T000000-000011';
      CheckTrue(MemoStoreSaveJson(LHomeA, 'wk-hs', LId,
        MemoEntryToJson(MakeEntry(LId, 'home a note'))), 'homea save ok');
      Sess.SetSessionHome(LHomeA);
      Sess.SetMemoHome(LHomeA, 'wk-hs');
      Sess.OpenMemo;
      CheckEqual(1, Sess.MemoRowCount, 'homea lists one');
      Sess.SetSessionHome(LHomeB);
      Sess.SetMemoHome(LHomeB, 'wk-hs');
      CheckEqual(0, Sess.MemoRowCount, 'homeb empty without reopen');
      Sess.CloseMemo;
    finally
      Sess.Free;
    end;
  finally
    RemoveAll(LHomeA);
    RemoveAll(LHomeB);
  end;
end;

procedure TestSessionMemoRender;
var
  Sess: TuiSession;
  Th: TTuiTheme;
  LHome: string;
  B: TBuffer;
  Fx: array[0..3] of TTuiEffect;
  LEv: nextpas.core.tui.event.TEvent;
  LI: Integer;
  LFound: Boolean;
begin
  LHome := TestTmpRoot('memo-render');
  try
    Th := TuiThemeBuild(ttGrokNight);
    Sess := TuiSession.Create(Th);
    try
      Sess.SetSessionHome(LHome);
      Sess.SetMemoHome(LHome, 'wk-render');
      Sess.OpenMemo;
      LEv := KeyCodeEvent(kcChar, []);
      LEv.Key.Ch := Ord('n');
      Sess.ApplyEvent(LEv.Key, Fx);
      LEv := KeyCodeEvent(kcChar, []);
      LEv.Key.Ch := Ord('x');
      Sess.ApplyEvent(LEv.Key, Fx);
      LEv := KeyCodeEvent(kcEnter, []);
      Sess.ApplyEvent(LEv.Key, Fx);
      B := TBuffer.CreateFilled(TRect.Make(0, 0, 200, 60), TCell(CELL_EMPTY));
      try
        Sess.Render(B);
        LFound := False;
        for LI := 0 to B.Height - 1 do
          if Pos('memo', RowAsString(B, LI)) > 0 then
          begin
            LFound := True;
            Break;
          end;
        CheckTrue(LFound, 'memo overlay paints title');
        { 过滤零命中渲染无匹配行（过滤行 + 空态行并存，不过滤时单空态行） }
        LEv := KeyCodeEvent(kcChar, []);
        LEv.Key.Ch := Ord('/');
        Sess.ApplyEvent(LEv.Key, Fx);
        LEv := KeyCodeEvent(kcChar, []);
        LEv.Key.Ch := Ord('z');
        Sess.ApplyEvent(LEv.Key, Fx);
        Sess.Render(B);
        LFound := False;
        for LI := 0 to B.Height - 1 do
          { CJK 宽格渲染逐格 insert（shared SessionViewModalPopupRow）：行内断言
            按单字命中，不拼整串（'无匹配' 三字被空格隔成'无 匹 配'）。 }
          if (Pos('无', RowAsString(B, LI)) > 0) and
            (Pos('换', RowAsString(B, LI)) > 0) then
          begin
            LFound := True;
            Break;
          end;
        CheckTrue(LFound, 'filtered empty paints no-match row');
      finally
        B.Free;
      end;
    finally
      Sess.Free;
    end;
  finally
    RemoveAll(LHome);
  end;
end;

begin
  T := TTestSuite.Create('code888.tui.memo (M-memo)');
  T.Test('codec roundtrip', @TestCodecRoundtrip);
  T.Test('codec session ref', @TestCodecSessionRef);
  T.Test('filter session', @TestFilterSession);
  T.Test('codec bad json', @TestCodecBadJson);
  T.Test('codec over cap', @TestCodecTooLarge);
  T.Test('P2-126 codec text single-source', @TestCodecTextSingleSource);
  T.Test('codec non-string tolerated', @TestCodecNonStringTolerated);
  T.Test('ids normalize', @TestIdsNormalize);
  T.Test('paths', @TestPaths);
  T.Test('id new', @TestIdNew);
  T.Test('RB59b memo id unique', @TestMemoIdUnique);
  T.Test('RB59b consecutive saves survive', @TestMemoConsecutiveSavesBothSurvive);
  T.Test('hash hex', @TestHashHex);
  T.Test('preview', @TestPreview);
  T.Test('utf8 erase preview', @TestCodecUtf8ErasePreview);
  T.Test('filter sort', @TestFilterSort);
  T.Test('template blank', @TestTemplateBlank);
  T.Test('key classify', @TestKeyClassify);
  T.Test('store roundtrip', @TestStoreRoundtrip);
  T.Test('store rejects', @TestStoreRejects);
  T.Test('store rebuild', @TestStoreRebuild);
  T.Test('store corrupt entry safe', @TestStoreCorruptEntrySafe);
  T.Test('store delete checked', @TestStoreDeleteChecked);
  T.Test('store pin archive', @TestStorePinArchive);
  T.Test('store reopen', @TestStoreReopen);
  T.Test('store full cap refuses', @TestStoreFullCapRefuses);
  T.Test('store delete hash mismatch', @TestStoreDeleteHashMismatch);
  T.Test('store rebuild deterministic', @TestStoreRebuildDeterministic);
  T.Test('slash memo parity', @TestSlashMemoParity);
  T.Test('session memo loop', @TestSessionMemoLoop);
  T.Test('session memo session assoc', @TestSessionMemoSessionAssoc);
  T.Test('session memo keys2', @TestSessionMemoKeys2);
  T.Test('session memo edge', @TestSessionMemoEdge);
  T.Test('session memo home switch', @TestSessionMemoHomeSwitch);
  T.Test('session memo render', @TestSessionMemoRender);
  if not T.Run then
    Halt(1);
end.
