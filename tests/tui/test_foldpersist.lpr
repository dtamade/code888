{ M13 S41 门测：折叠持久化纯函数（code888.tui.foldpersist）——
  序列化/反序列化往返、CJK 与引号转义、坏 JSON/非数组容错、去重、
  512 上限、>1MiB 拒。协议：ui.json = {"v":1,"folds":["<root-id>",...]} }
program test_foldpersist;

{$mode objfpc}{$H+}

uses
  nextpas.core.test,
  nextpas.core.text.conv,
  code888.tui.foldpersist;

var
  T: TTestSuite;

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

begin
  T := TTestSuite.Create('code888.tui.foldpersist (S41)');
  T.Test('fold ids empty json', @TestEmptyJson);
  T.Test('fold ids roundtrip', @TestRoundtrip);
  T.Test('fold ids escaping (cjk/quote)', @TestEscaping);
  T.Test('fold ids bad json', @TestBadJson);
  T.Test('fold ids folds-not-array', @TestFoldsNotArray);
  T.Test('fold ids non-string skipped', @TestNonStringSkipped);
  T.Test('fold ids dedup', @TestDedup);
  T.Test('fold ids cap 512', @TestCap512);
  T.Test('fold ids over 1MiB reject', @TestTooLarge);
  if not T.Run then
    Halt(1);
end.