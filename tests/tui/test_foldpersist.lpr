{ M13 S41/S45b 门测：折叠持久化纯函数（code888.tui.foldpersist）——
  序列化/反序列化往返、CJK 与引号转义、坏 JSON/非数组容错、去重、
  512 上限、>1MiB 拒；写侧归一单源 TuiFoldSetNormalize；左栏折叠桶
  路径 tree/<wsKey>/fold.json 与 cells 落盘缝（往返/缺档/坏载荷/超帽/
  无键）。协议：含 v=1 与 folds 数组 }
program test_foldpersist;

{$mode objfpc}{$H+}

uses
  nextpas.core.test,
  nextpas.core.time,
  nextpas.core.text.conv,
  nextpas.core.fs,
  code888.session,
  code888.tui.foldpersist,
  code888.tui.runtimeport.cells;

var
  T: TTestSuite;

{ 测试暂存根：TMPDIR 优先（共享 /tmp 满时门测仍可跑；缺省回 GetTempDir） }
function TestTmpRoot(const AName: string): string;
begin
  Result := PathJoin2(GetTempDir, 'code888-' + AName + '-' +
    IntToStr(GetTickCount64));
end;

{ 填充 helper：动态数组构造（避开 array literal 语法差异） }
procedure FillIds(var A: TuiFoldIdArray; const APrefix: string; ACount: Integer);
var
  I: Integer;
begin
  System.SetLength(A, ACount);
  for I := 0 to ACount - 1 do
    A[I] := APrefix + IntToStr(I);
end;

procedure TestEmptyJson;
var
  LIds: TuiFoldIdArray;
  LErr: string;
  LOk: Boolean;
begin
  LIds := nil;
  LOk := TuiTryFoldIdsFromJson(TuiFoldIdsToJson(LIds), LIds, LErr);
  CheckTrue(LOk, 'empty ids roundtrip ok');
  CheckEqual(0, System.Length(LIds), 'empty parses to zero ids');
end;

procedure TestRoundtrip;
var
  LIds, LGot: TuiFoldIdArray;
  LErr: string;
  LI: Integer;
  LOk: Boolean;
begin
  FillIds(LIds, 'm-', 3);
  LOk := TuiTryFoldIdsFromJson(TuiFoldIdsToJson(LIds), LGot, LErr);
  CheckTrue(LOk, 'multi roundtrip parses');
  CheckEqual(3, System.Length(LGot), 'count preserved');
  for LI := 0 to System.Length(LIds) - 1 do
    CheckEqual(LIds[LI], LGot[LI], 'id[' + IntToStr(LI) + '] equal');
end;

procedure TestEscaping;
var
  LIds, LGot: TuiFoldIdArray;
  LErr: string;
  LI: Integer;
  LOk: Boolean;
begin
  System.SetLength(LIds, 2);
  LIds[0] := '行"力';
  LIds[1] := 'a"b\c';
  LOk := TuiTryFoldIdsFromJson(TuiFoldIdsToJson(LIds), LGot, LErr);
  CheckTrue(LOk, 'escaped roundtrip parses');
  CheckEqual(2, System.Length(LGot), 'escaped count');
  for LI := 0 to System.Length(LIds) - 1 do
    CheckEqual(LIds[LI], LGot[LI], 'escaped id[' + IntToStr(LI) + '] equal');
end;

procedure TestBadJson;
var
  LIds: TuiFoldIdArray;
  LErr: string;
  LOk: Boolean;
begin
  LOk := TuiTryFoldIdsFromJson('not json at all', LIds, LErr);
  CheckFalse(LOk, 'bad json rejected');
  CheckEqual(0, System.Length(LIds), 'bad json yields empty');
end;

procedure TestFoldsNotArray;
var
  LIds: TuiFoldIdArray;
  LErr: string;
  LOk: Boolean;
begin
  { 字符串 folds → 空不崩 }
  LOk := TuiTryFoldIdsFromJson('{"v":1,"folds":"x"}', LIds, LErr);
  CheckTrue(LOk, 'string folds tolerated');
  CheckEqual(0, System.Length(LIds), 'string folds yields empty');
  { 对象 folds → 空不崩 }
  LOk := TuiTryFoldIdsFromJson('{"v":1,"folds":{}}', LIds, LErr);
  CheckTrue(LOk, 'object folds tolerated');
  CheckEqual(0, System.Length(LIds), 'object folds yields empty');
  { 缺失 folds → 空不崩 }
  LOk := TuiTryFoldIdsFromJson('{"v":1}', LIds, LErr);
  CheckTrue(LOk, 'missing folds tolerated');
  CheckEqual(0, System.Length(LIds), 'missing folds yields empty');
end;

procedure TestNonStringSkipped;
var
  LIds: TuiFoldIdArray;
  LErr: string;
  LOk: Boolean;
begin
  LOk := TuiTryFoldIdsFromJson('{"v":1,"folds":["m-a",42,true,"m-b"]}',
    LIds, LErr);
  CheckTrue(LOk, 'mixed folds parses');
  CheckEqual(2, System.Length(LIds), 'non-string elements skipped');
  CheckEqual('m-a', LIds[0], 'first kept');
  CheckEqual('m-b', LIds[1], 'last kept');
end;

procedure TestDedup;
var
  LIds: TuiFoldIdArray;
  LErr: string;
  LOk: Boolean;
begin
  LOk := TuiTryFoldIdsFromJson('{"v":1,"folds":["m-a","m-b","m-a","m-c"]}',
    LIds, LErr);
  CheckTrue(LOk, 'dups parses');
  CheckEqual(3, System.Length(LIds), 'dups removed');
  CheckEqual('m-a', LIds[0], 'first kept');
  CheckEqual('m-c', LIds[2], 'order preserved');
end;

procedure TestCap512;
var
  LIds: TuiFoldIdArray;
  LGot: TuiFoldIdArray;
  LJson: string;
  LErr: string;
  LI: Integer;
  LOk: Boolean;
begin
  FillIds(LIds, 'f-', kFoldMaxCount + 8);
  LJson := TuiFoldIdsToJson(LIds);
  LOk := TuiTryFoldIdsFromJson(LJson, LGot, LErr);
  CheckTrue(LOk, 'over-cap parses');
  CheckEqual(kFoldMaxCount, System.Length(LGot), 'truncated at kFoldMaxCount');
  for LI := 0 to kFoldMaxCount - 1 do
    CheckEqual('f-' + IntToStr(LI), LGot[LI], 'first kept in order');
end;

procedure TestTooLarge;
var
  LIds: TuiFoldIdArray;
  LErr: string;
  LOk: Boolean;
  LJson: string;
begin
  { 造 >1MiB 输入：合法 JSON 但巨大（解析前按字节帽拒绝） }
  LJson := '{"v":1,"folds":["' + StringOfChar('x', kFoldMaxBytes + 16) + '"]}';
  LOk := TuiTryFoldIdsFromJson(LJson, LIds, LErr);
  CheckFalse(LOk, 'over 1MiB rejected');
  CheckEqual(0, System.Length(LIds), 'over 1MiB yields empty');
end;

procedure TestNormalizeSkipsEmptyDedups;
var
  LIn, LOut: TuiFoldIdArray;
begin
  System.SetLength(LIn, 6);
  LIn[0] := 'p-a';
  LIn[1] := '';
  LIn[2] := 'p-b';
  LIn[3] := 'p-a';
  LIn[4] := '';
  LIn[5] := 'p-c';
  LOut := TuiFoldSetNormalize(LIn);
  CheckEqual(3, System.Length(LOut), 'normalize drops empty + dups');
  CheckEqual('p-a', LOut[0], 'first occurrence kept');
  CheckEqual('p-b', LOut[1], 'middle kept');
  CheckEqual('p-c', LOut[2], 'last kept');
end;

procedure TestNormalizeEmpty;
var
  LIn, LOut: TuiFoldIdArray;
begin
  LIn := nil;
  LOut := TuiFoldSetNormalize(LIn);
  CheckEqual(0, System.Length(LOut), 'nil input normalizes to empty');
  System.SetLength(LIn, 2);
  LIn[0] := '';
  LIn[1] := '';
  LOut := TuiFoldSetNormalize(LIn);
  CheckEqual(0, System.Length(LOut), 'all-empty normalizes to empty');
end;

procedure TestNormalizeCap;
var
  LIn, LOut: TuiFoldIdArray;
  LI: Integer;
begin
  FillIds(LIn, 'k-', kFoldMaxCount + 5);
  LOut := TuiFoldSetNormalize(LIn);
  CheckEqual(kFoldMaxCount, System.Length(LOut), 'normalize caps at kFoldMaxCount');
  for LI := 0 to kFoldMaxCount - 1 do
    CheckEqual('k-' + IntToStr(LI), LOut[LI], 'cap keeps first in order');
end;

procedure TestTreeFoldPath;
begin
  CheckEqual('/h/tree/k1/fold.json', TreeFoldPersistPath('/h', 'k1'),
    'path = <home>/tree/<key>/fold.json');
  CheckEqual('', TreeFoldPersistPath('', 'k1'), 'no home -> no bucket');
  CheckEqual('', TreeFoldPersistPath('/h', ''), 'no key -> no bucket');
end;

procedure TestTreeCacheRoundTrip;
var
  LHome: string;
  LC, LC2: TFoldCache;
  LIds, LGot: TuiFoldIdArray;
begin
  LHome := TestTmpRoot('tfold-rt');
  try
    FillIds(LIds, 'proj-', 3);
    TreeFoldCacheSave(LC, LHome, 'ws1', TuiFoldIdsToJson(LIds));
    CheckEqual(3, System.Length(FoldTakeCopy(LC)), 'save fills cache');
    CheckTrue(Exists(TreeFoldPersistPath(LHome, 'ws1')), 'file landed');
    TreeFoldCacheLoad(LC2, LHome, 'ws1');
    LGot := FoldTakeCopy(LC2);
    CheckEqual(3, System.Length(LGot), 'load reads back');
    CheckEqual('proj-0', LGot[0], 'key[0] roundtrip');
    CheckEqual('proj-2', LGot[2], 'key[2] roundtrip');
  finally
    RemoveAll(LHome);
  end;
end;

procedure TestTreeCacheLoadMissing;
var
  LHome: string;
  LC: TFoldCache;
  LIds: TuiFoldIdArray;
begin
  LHome := TestTmpRoot('tfold-miss');
  try
    FillIds(LIds, 'x-', 2);
    FoldReplace(LC, LIds);
    TreeFoldCacheLoad(LC, LHome, 'ws-none');
    CheckEqual(0, System.Length(FoldTakeCopy(LC)), 'missing file -> empty cache');
  finally
    RemoveAll(LHome);
  end;
end;

procedure TestTreeCacheSaveRejects;
var
  LHome: string;
  LC: TFoldCache;
  LEmpty: TuiFoldIdArray;
begin
  LHome := TestTmpRoot('tfold-bad');
  LEmpty := nil;
  try
    TreeFoldCacheSave(LC, LHome, 'ws1', 'not json at all');
    CheckFalse(Exists(TreeFoldPersistPath(LHome, 'ws1')),
      'malformed payload never lands');
    TreeFoldCacheSave(LC, LHome, 'ws2',
      '{"v":1,"folds":["' + StringOfChar('x', kFoldMaxBytes) + '"]}');
    CheckFalse(Exists(TreeFoldPersistPath(LHome, 'ws2')),
      'over-cap payload never lands');
    TreeFoldCacheSave(LC, LHome, '', TuiFoldIdsToJson(LEmpty));
    CheckFalse(Exists(TreeFoldPersistPath(LHome, '')), 'no key -> no write');
  finally
    RemoveAll(LHome);
  end;
end;

procedure TestTreeCacheSeparatesWorkspaces;
var
  LHome: string;
  LC: TFoldCache;
  LIds, LGot: TuiFoldIdArray;
begin
  LHome := TestTmpRoot('tfold-ws');
  try
    System.SetLength(LIds, 1);
    LIds[0] := 'proj-x';
    TreeFoldCacheSave(LC, LHome, 'wsA', TuiFoldIdsToJson(LIds));
    TreeFoldCacheLoad(LC, LHome, 'wsB');
    LGot := FoldTakeCopy(LC);
    CheckEqual(0, System.Length(LGot), 'other workspace bucket untouched');
    TreeFoldCacheLoad(LC, LHome, 'wsA');
    LGot := FoldTakeCopy(LC);
    CheckEqual(1, System.Length(LGot), 'own workspace bucket intact');
    CheckEqual('proj-x', LGot[0], 'key survives bucket isolation');
  finally
    RemoveAll(LHome);
  end;
end;

{ D-T2 v=2 拒收：未知版本即 False + 空集（与缺 v 兼容腿对照） }
procedure TestFoldVersionReject;
var
  LIds: TuiFoldIdArray;
  LErr: string;
  LOk: Boolean;
begin
  LOk := TuiTryFoldIdsFromJson('{"v":2,"folds":["m-a"]}', LIds, LErr);
  CheckFalse(LOk, 'v=2 rejected');
  CheckEqual(kFoldBadVersionText, LErr, 'v=2 reason pinned');
  CheckEqual(0, System.Length(LIds), 'v=2 yields empty');
end;

{ D-T2 缺 v 兼容：旧文件无 v 即 v1 照读（与 v 拒腿对照） }
procedure TestFoldNoVersionCompat;
var
  LIds: TuiFoldIdArray;
  LErr: string;
  LOk: Boolean;
begin
  LOk := TuiTryFoldIdsFromJson('{"folds":["m-a"]}', LIds, LErr);
  CheckTrue(LOk, 'missing v reads as v1');
  CheckEqual(1, System.Length(LIds), 'one id kept');
  CheckEqual('m-a', LIds[0], 'id value kept');
end;

{ S41 权威覆盖：Save 即全量替换；子集收缩即删键（unfold 落盘）；空输入即清空 }
procedure TestFoldCacheOverwriteShrink;
var
  LHome: string;
  LC, LC2: TFoldCache;
  LIds, LGot: TuiFoldIdArray;
begin
  LHome := TestTmpRoot('fold-merge');
  try
    System.SetLength(LIds, 2);
    LIds[0] := 'm-a';
    LIds[1] := 'm-b';
    FoldCacheSave(LC, LHome, 'k1', 's1', LIds);
    { 收缩为子集：盘上 [a,b] + Save([a]) 必须落 [a]，已删键不得复活 }
    System.SetLength(LIds, 1);
    LIds[0] := 'm-a';
    FoldCacheSave(LC, LHome, 'k1', 's1', LIds);
    LC2 := Default(TFoldCache);
    FoldCacheLoad(LC2, LHome, 'k1', 's1');
    LGot := FoldTakeCopy(LC2);
    CheckEqual(1, System.Length(LGot), 'shrink to subset persists subset');
    CheckEqual('m-a', LGot[0], 'kept key survives shrink');
    { 空输入清空腿：Save[] 后 Load 空 }
    LIds := nil;
    FoldCacheSave(LC, LHome, 'k1', 's1', LIds);
    LC2 := Default(TFoldCache);
    FoldCacheLoad(LC2, LHome, 'k1', 's1');
    CheckEqual(0, System.Length(FoldTakeCopy(LC2)), 'empty input clears');
  finally
    RemoveAll(LHome);
  end;
end;

{ S45b 权威覆盖：JSON 载荷全量替换；子集收缩即删键；空载荷清空 }
procedure TestTreeCacheOverwriteShrink;
var
  LHome: string;
  LC, LC2: TFoldCache;
  LIds, LGot: TuiFoldIdArray;
begin
  LHome := TestTmpRoot('tfold-merge');
  try
    System.SetLength(LIds, 2);
    LIds[0] := 'p-a';
    LIds[1] := 'p-b';
    TreeFoldCacheSave(LC, LHome, 'ws1', TuiFoldIdsToJson(LIds));
    { 收缩为子集：盘上 [a,b] + Save([a]) 必须落 [a]，已删键不得复活 }
    System.SetLength(LIds, 1);
    LIds[0] := 'p-a';
    TreeFoldCacheSave(LC, LHome, 'ws1', TuiFoldIdsToJson(LIds));
    LC2 := Default(TFoldCache);
    TreeFoldCacheLoad(LC2, LHome, 'ws1');
    LGot := FoldTakeCopy(LC2);
    CheckEqual(1, System.Length(LGot), 'tree shrink to subset persists subset');
    CheckEqual('p-a', LGot[0], 'tree kept key survives shrink');
    LIds := nil;
    TreeFoldCacheSave(LC, LHome, 'ws1', TuiFoldIdsToJson(LIds));
    LC2 := Default(TFoldCache);
    TreeFoldCacheLoad(LC2, LHome, 'ws1');
    CheckEqual(0, System.Length(FoldTakeCopy(LC2)), 'tree empty payload clears');
  finally
    RemoveAll(LHome);
  end;
end;

{ S41 超帽：>1MiB 文件 → TooLarge=1 且空 }
procedure TestFoldCacheOverCapWarn;
var
  LHome, LDir: string;
  LC: TFoldCache;
begin
  LHome := TestTmpRoot('fold-overcap');
  try
    LDir := SessionPersistPath(LHome, 'k1', 's1');
    MkdirAll(LDir);
    WriteFileText(PathJoin2(LDir, 'ui.json'),
      StringOfChar('x', kFoldMaxBytes + 16));
    LC := Default(TFoldCache);
    FoldCacheLoad(LC, LHome, 'k1', 's1');
    CheckEqual(0, System.Length(FoldTakeCopy(LC)), 'over-cap yields empty');
    CheckEqual(1, LC.Warn.TooLarge, 'over-cap counts TooLarge');
    CheckEqual(0, LC.Warn.BadJson, 'no BadJson on over-cap');
    CheckEqual(0, LC.Warn.NonObject, 'no NonObject on over-cap');
    CheckEqual(0, LC.Warn.BadVersion, 'no BadVersion on over-cap');
    CheckEqual(0, LC.Warn.IoFail, 'no IoFail on over-cap');
  finally
    RemoveAll(LHome);
  end;
end;

{ S45b 超帽：>1MiB 文件 → TooLarge=1 且空 }
procedure TestTreeCacheOverCapWarn;
var
  LHome: string;
  LC: TFoldCache;
begin
  LHome := TestTmpRoot('tfold-overcap');
  try
    MkdirAll(PathJoin2(PathJoin2(LHome, 'tree'), 'ws1'));
    WriteFileText(TreeFoldPersistPath(LHome, 'ws1'),
      StringOfChar('x', kFoldMaxBytes + 16));
    LC := Default(TFoldCache);
    TreeFoldCacheLoad(LC, LHome, 'ws1');
    CheckEqual(0, System.Length(FoldTakeCopy(LC)), 'tree over-cap empty');
    CheckEqual(1, LC.Warn.TooLarge, 'tree over-cap counts TooLarge');
    CheckEqual(0, LC.Warn.BadJson, 'tree no BadJson on over-cap');
    CheckEqual(0, LC.Warn.NonObject, 'tree no NonObject on over-cap');
    CheckEqual(0, LC.Warn.BadVersion, 'tree no BadVersion on over-cap');
    CheckEqual(0, LC.Warn.IoFail, 'tree no IoFail on over-cap');
  finally
    RemoveAll(LHome);
  end;
end;

{ S41 坏文件计数：坏 JSON / 数组根 / v=2 各精确一笔 }
procedure TestFoldCacheWarnCounts;
var
  LHome, LDir: string;
  LC: TFoldCache;
begin
  LHome := TestTmpRoot('fold-warn');
  try
    LDir := SessionPersistPath(LHome, 'k1', 's1');
    MkdirAll(LDir);
    WriteFileText(PathJoin2(LDir, 'ui.json'), 'not json at all');
    LC := Default(TFoldCache);
    FoldCacheLoad(LC, LHome, 'k1', 's1');
    CheckEqual(0, System.Length(FoldTakeCopy(LC)), 'bad json empty');
    CheckEqual(1, LC.Warn.BadJson, 'bad json counts once');
    CheckEqual(0, LC.Warn.NonObject, 'bad json touches nothing else');
    CheckEqual(0, LC.Warn.BadVersion, 'bad json touches no version');
    WriteFileText(PathJoin2(LDir, 'ui.json'), '[1,2]');
    LC := Default(TFoldCache);
    FoldCacheLoad(LC, LHome, 'k1', 's1');
    CheckEqual(1, LC.Warn.NonObject, 'array root counts NonObject');
    CheckEqual(0, LC.Warn.BadJson, 'array root touches no BadJson');
    WriteFileText(PathJoin2(LDir, 'ui.json'), '{"v":2,"folds":["m-a"]}');
    LC := Default(TFoldCache);
    FoldCacheLoad(LC, LHome, 'k1', 's1');
    CheckEqual(1, LC.Warn.BadVersion, 'v=2 counts BadVersion');
    CheckEqual(0, LC.Warn.BadJson, 'v=2 touches no BadJson');
  finally
    RemoveAll(LHome);
  end;
end;

{ P2-167：折叠告警展示面纯函数——零值零噪音 + 分类序 + 差分/累加。 }
procedure TestFoldWarnTextAndDelta;
var
  W, D: TFoldWarn;
begin
  W := Default(TFoldWarn);
  CheckEqual('', FoldWarnText(W), 'zero warns -> empty text');

  W.BadJson := 1;
  CheckEqual('fold: warn 1 (bad-json=1)', FoldWarnText(W), 'single class');

  W := Default(TFoldWarn);
  W.TooLarge := 2;
  W.BadJson := 1;
  W.NonObject := 3;
  W.BadVersion := 1;
  W.IoFail := 4;
  CheckEqual('fold: warn 11 (too-large=2 bad-json=1 non-object=3 bad-version=1 io-fail=4)',
    FoldWarnText(W), 'all classes in fixed order');

  { 差分：只取增量；回退项按 0（绝不产出负数）。 }
  D := FoldWarnDelta(W, Default(TFoldWarn));
  CheckEqual(W.TooLarge, D.TooLarge, 'delta from zero = now');
  CheckEqual(W.IoFail, D.IoFail, 'delta io from zero');
  D := FoldWarnDelta(W, W);
  CheckEqual('', FoldWarnText(D), 'no change -> empty delta');
  D := FoldWarnDelta(Default(TFoldWarn), W);
  CheckEqual('', FoldWarnText(D), 'regression counted as zero');

  { 累加：多笔并入同一队列。 }
  D := Default(TFoldWarn);
  D.BadJson := 2;
  FoldWarnAdd(D, W);
  CheckEqual(3, D.BadJson, 'add accumulates bad-json');
  CheckEqual(2, D.TooLarge, 'add accumulates too-large');
  CheckEqual(11 + 2, 2 + D.BadJson + D.NonObject + D.BadVersion + D.IoFail,
    'add total matches sum');
end;

{ S45b 坏文件计数：坏 JSON / 数组根 / v=2 各精确一笔 }
procedure TestTreeCacheWarnCounts;
var
  LHome: string;
  LC: TFoldCache;
begin
  LHome := TestTmpRoot('tfold-warn');
  try
    MkdirAll(PathJoin2(PathJoin2(LHome, 'tree'), 'ws1'));
    WriteFileText(TreeFoldPersistPath(LHome, 'ws1'), 'not json at all');
    LC := Default(TFoldCache);
    TreeFoldCacheLoad(LC, LHome, 'ws1');
    CheckEqual(1, LC.Warn.BadJson, 'tree bad json counts once');
    CheckEqual(0, LC.Warn.NonObject, 'tree bad json touches nothing else');
    CheckEqual(0, LC.Warn.BadVersion, 'tree bad json touches no version');
    CheckEqual(0, LC.Warn.IoFail, 'tree bad json touches no IoFail');
    WriteFileText(TreeFoldPersistPath(LHome, 'ws1'), '[1,2]');
    LC := Default(TFoldCache);
    TreeFoldCacheLoad(LC, LHome, 'ws1');
    CheckEqual(1, LC.Warn.NonObject, 'tree array root counts NonObject');
    CheckEqual(0, LC.Warn.BadJson, 'tree array root touches no BadJson');
    WriteFileText(TreeFoldPersistPath(LHome, 'ws1'),
      '{"v":2,"folds":["p-a"]}');
    LC := Default(TFoldCache);
    TreeFoldCacheLoad(LC, LHome, 'ws1');
    CheckEqual(1, LC.Warn.BadVersion, 'tree v=2 counts BadVersion');
    CheckEqual(0, LC.Warn.BadJson, 'tree v=2 touches no BadJson');
  finally
    RemoveAll(LHome);
  end;
end;

{ 补刀 M4：IO 失败可观测——落盘路径被非空目录占位，写失败回 False，
  记一笔（IoFail 或 BadJson，按 core 抛类），缓存与盘不变 }
procedure TestFoldSaveIoFailCounts;
var
  LHome, LDir, LPath: string;
  LC: TFoldCache;
  LIds: TuiFoldIdArray;
begin
  LHome := TestTmpRoot('fold-iofail');
  try
    LDir := SessionPersistPath(LHome, 'k1', 's1');
    MkdirAll(LDir);
    LPath := PathJoin2(LDir, 'ui.json');
    MkdirAll(LPath);
    WriteFileText(PathJoin2(LPath, 'child'), 'x');
    LC := Default(TFoldCache);
    System.SetLength(LIds, 1);
    LIds[0] := 'm-a';
    CheckFalse(FoldCacheSave(LC, LHome, 'k1', 's1', LIds), 'io failure returns false');
    CheckEqual(1, LC.Warn.IoFail + LC.Warn.BadJson, 'io failure counted once');
    CheckEqual(0, LC.Warn.TooLarge, 'io failure touches no TooLarge');
    CheckEqual(0, System.Length(FoldTakeCopy(LC)), 'failed save keeps cache empty');
  finally
    RemoveAll(LHome);
  end;
end;

{ 补刀 M4：S45b 同形 }
procedure TestTreeSaveIoFailCounts;
var
  LHome, LPath: string;
  LC: TFoldCache;
  LIds: TuiFoldIdArray;
begin
  LHome := TestTmpRoot('tfold-iofail');
  try
    LPath := TreeFoldPersistPath(LHome, 'ws1');
    MkdirAll(LPath);
    WriteFileText(PathJoin2(LPath, 'child'), 'x');
    LC := Default(TFoldCache);
    System.SetLength(LIds, 1);
    LIds[0] := 'p-a';
    CheckFalse(TreeFoldCacheSave(LC, LHome, 'ws1', TuiFoldIdsToJson(LIds)),
      'tree io failure returns false');
    CheckEqual(1, LC.Warn.IoFail + LC.Warn.BadJson, 'tree io failure counted once');
    CheckEqual(0, System.Length(FoldTakeCopy(LC)), 'tree failed save keeps cache empty');
  finally
    RemoveAll(LHome);
  end;
end;

{ S41 空桶：空 SessId 不写盘 + 空读不崩（会话桶以 SessId 为桶主键） }
procedure TestFoldEmptyBucket;
var
  LHome: string;
  LC: TFoldCache;
  LIds: TuiFoldIdArray;
begin
  LHome := TestTmpRoot('fold-emptybuck');
  try
    LC := Default(TFoldCache);
    System.SetLength(LIds, 1);
    LIds[0] := 'm-a';
    FoldCacheSave(LC, LHome, 'k1', '', LIds);
    CheckFalse(Exists(PathJoin2(SessionPersistPath(LHome, 'k1', ''),
      'ui.json')), 'empty SessId writes nothing');
    FoldReplace(LC, LIds);
    FoldCacheLoad(LC, LHome, 'k1', '');
    CheckEqual(0, System.Length(FoldTakeCopy(LC)), 'empty SessId reads empty');
  finally
    RemoveAll(LHome);
  end;
end;

{ P2-156：拒绝文本单源直测（三腿生产同调：叶常量全串三钉住 + 真路三腿等值；
  改词即三处生产 + 本腿同红） }
procedure TestRejectTextsSingleSource;
var
  LIds: TuiFoldIdArray;
  LErr: string;
  LOk: Boolean;
  LJson: string;
begin
  CheckEqual('fold json too large', kFoldTooLargeText, 'too-large pinned');
  CheckEqual('fold json parse error', kFoldParseErrorText, 'parse-error pinned');
  CheckEqual('fold root not object', kFoldRootNotObjectText, 'root-not-object pinned');
  LJson := '{"v":1,"folds":["' + StringOfChar('x', kFoldMaxBytes + 16) + '"]}';
  LOk := TuiTryFoldIdsFromJson(LJson, LIds, LErr);
  CheckFalse(LOk, 'over 1MiB rejected');
  CheckEqual(kFoldTooLargeText, LErr, 'true-path too-large equal');
  LOk := TuiTryFoldIdsFromJson('not json at all', LIds, LErr);
  CheckFalse(LOk, 'bad json rejected');
  CheckEqual(kFoldParseErrorText, LErr, 'true-path parse-error equal');
  LOk := TuiTryFoldIdsFromJson('[1,2]', LIds, LErr);
  CheckFalse(LOk, 'array root rejected');
  CheckEqual(kFoldRootNotObjectText, LErr, 'true-path root-not-object equal');
end;

begin
  T := TTestSuite.Create('code888.tui.foldpersist (S41 + S45b)');
  T.Test('fold ids empty json', @TestEmptyJson);
  T.Test('fold ids roundtrip', @TestRoundtrip);
  T.Test('fold ids escaping (cjk/quote)', @TestEscaping);
  T.Test('fold ids bad json', @TestBadJson);
  T.Test('fold ids folds-not-array', @TestFoldsNotArray);
  T.Test('fold ids non-string skipped', @TestNonStringSkipped);
  T.Test('fold ids dedup', @TestDedup);
  T.Test('fold ids cap 512', @TestCap512);
  T.Test('fold ids over 1MiB reject', @TestTooLarge);
  T.Test('fold v=2 rejected (D-T2)', @TestFoldVersionReject);
  T.Test('fold missing v reads as v1 (D-T2)', @TestFoldNoVersionCompat);
  T.Test('fold set normalize skips empty + dedups', @TestNormalizeSkipsEmptyDedups);
  T.Test('fold set normalize empty', @TestNormalizeEmpty);
  T.Test('fold set normalize cap 512', @TestNormalizeCap);
  T.Test('tree fold persist path', @TestTreeFoldPath);
  T.Test('tree fold cache roundtrip', @TestTreeCacheRoundTrip);
  T.Test('tree fold cache load missing', @TestTreeCacheLoadMissing);
  T.Test('tree fold cache save rejects', @TestTreeCacheSaveRejects);
  T.Test('tree fold cache per workspace', @TestTreeCacheSeparatesWorkspaces);
  T.Test('fold cache overwrite shrinks honestly (D-T1 S41)', @TestFoldCacheOverwriteShrink);
  T.Test('tree cache overwrite shrinks honestly (D-T1 S45b)', @TestTreeCacheOverwriteShrink);
  T.Test('fold cache over-cap warns (S41)', @TestFoldCacheOverCapWarn);
  T.Test('tree cache over-cap warns (S45b)', @TestTreeCacheOverCapWarn);
  T.Test('fold cache warn counts (S41)', @TestFoldCacheWarnCounts);
  T.Test('tree cache warn counts (S45b)', @TestTreeCacheWarnCounts);
  T.Test('fold save io failure counts (补刀 M4)', @TestFoldSaveIoFailCounts);
  T.Test('tree save io failure counts (补刀 M4)', @TestTreeSaveIoFailCounts);
  T.Test('fold empty bucket (S41)', @TestFoldEmptyBucket);
  T.Test('P2-156 reject texts single-source', @TestRejectTextsSingleSource);
  T.Test('P2-167 fold warn text + delta', @TestFoldWarnTextAndDelta);
  if not T.Run then
    Halt(1);
end.