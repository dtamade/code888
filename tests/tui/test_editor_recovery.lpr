program test_editor_recovery;

{**
 * T8.2 L1 — editor.recovery 门测（真磁盘、真原子写、零 mock）。
 * 8 腿：编解码往返（含特殊字符）/ 损坏 JSON / 缺字段 / 超帽 /
 * 保存-加载-删除 / 超期失效并清理 / 路径哈希稳定且与路径无关 /
 * 损坏+超期扫描清理 + 1MiB 写盘 ≤50ms。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.bytes.ops,
  nextpas.core.test,
  nextpas.core.fs,
  nextpas.core.fs.path,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.tui.editor.recovery;

var
  GDir: string;

function Rec(const APath, AContent: string; ACaret, AVer, ATs: Int64):
  TEditorRecoveryRecord;
begin
  Result.Path := APath;
  Result.Content := AContent;
  Result.CaretByte := ACaret;
  Result.DocVersion := AVer;
  Result.TimestampMs := ATs;
end;

procedure Setup;
begin
  GDir := PathJoin2(GetTempDir, 'code888-test-recovery');
  RemoveAll(GDir);
  MkdirAll(GDir);
end;

procedure Teardown;
begin
  try
    RemoveAll(GDir);
  except
  end;
end;

procedure TestEncodeDecodeRoundTrip;
var
  R, D: TEditorRecoveryRecord;
  J: string;
begin
  { 含引号/反斜杠/换行/中文，验 JsonBuilder 转义单源。 }
  R := Rec('/w/a "q" \ path.pas',
    'line one "x" \ y'#10'中文 second', 42, 7, 123456789);
  J := EditorRecoveryEncode(R);
  CheckTrue(EditorRecoveryDecode(J, D), 'decode valid JSON');
  CheckEqual(R.Path, D.Path, 'path round-trip');
  CheckEqual(R.Content, D.Content, 'content round-trip incl escapes');
  CheckEqual(R.CaretByte, D.CaretByte, 'caret round-trip');
  CheckEqual(R.DocVersion, D.DocVersion, 'version round-trip');
  CheckEqual(R.TimestampMs, D.TimestampMs, 'timestamp round-trip');
end;

procedure TestMalformedJson;
var
  D: TEditorRecoveryRecord;
begin
  CheckFalse(EditorRecoveryDecode('', D), 'empty rejected');
  CheckFalse(EditorRecoveryDecode('{bad', D), 'bad JSON rejected');
  CheckFalse(EditorRecoveryDecode('[]', D), 'array rejected');
  CheckFalse(EditorRecoveryDecode('null', D), 'null rejected');
end;

procedure TestMissingFields;
var
  D: TEditorRecoveryRecord;
begin
  CheckFalse(EditorRecoveryDecode('{"path":"/a"}', D), 'missing content/ts');
  CheckFalse(EditorRecoveryDecode(
    '{"path":"","content":"x","ts":1}', D), 'empty path rejected');
  CheckFalse(EditorRecoveryDecode(
    '{"path":"/a","content":"x","ts":0}', D), 'zero ts rejected');
  { 空内容是合法态（空文件），只看 path/ts。 }
  CheckTrue(EditorRecoveryDecode(
    '{"path":"/a","content":"","ts":5}', D), 'empty content is legal');
end;

procedure TestOverCap;
var
  R: TEditorRecoveryRecord;
  S: string;
begin
  Setup;
  try
    System.SetLength(S, kEditorRecoveryMaxBytes + 64);
    FillChar(S[1], System.Length(S), Ord('a'));
    R := Rec('/w/huge.pas', S, 0, 0, 1000);
    CheckFalse(EditorRecoverySave(GDir, R), 'over-cap save refused');
    CheckFalse(Exists(EditorRecoverySwapPath(GDir, R.Path)),
      'over-cap leaves no file');
  finally
    Teardown;
  end;
end;

procedure TestSaveLoadDelete;
var
  R, D: TEditorRecoveryRecord;
  P: string;
begin
  Setup;
  try
    R := Rec('/w/a.pas', 'unsaved edit'#10'line2', 11, 3, 1000);
    CheckTrue(EditorRecoverySave(GDir, R), 'atomic save ok');
    P := EditorRecoverySwapPath(GDir, R.Path);
    CheckTrue(Exists(P), 'swap file exists');
    CheckTrue(EditorRecoveryLoad(GDir, R.Path, 2000, D), 'load valid');
    CheckEqual(R.Content, D.Content, 'content survived crash model');
    CheckEqual(R.CaretByte, D.CaretByte, 'caret survived');
    CheckEqual(R.DocVersion, D.DocVersion, 'version survived');
    CheckTrue(EditorRecoveryDelete(GDir, R.Path), 'delete ok');
    CheckFalse(Exists(P), 'swap removed after save/discard');
    CheckTrue(EditorRecoveryDelete(GDir, R.Path),
      'delete of missing is idempotent');
  finally
    Teardown;
  end;
end;

procedure TestExpiredAndCleanup;
var
  R, D: TEditorRecoveryRecord;
  LNow: Int64;
begin
  Setup;
  try
    LNow := 9000000000000;
    R := Rec('/w/old.pas', 'old edit', 0, 1, 1000);
    CheckTrue(EditorRecoverySave(GDir, R), 'old record saved');
    CheckFalse(EditorRecoveryLoad(GDir, R.Path, LNow, D),
      'expired record not recoverable');
    CheckFalse(Exists(EditorRecoverySwapPath(GDir, R.Path)),
      'expired file auto-removed');
  finally
    Teardown;
  end;
end;

procedure TestScanStrictSuffix;
var
  LRec: TEditorRecoveryRecord;
  LArr: TEditorRecoveryArray;
  LNow: Int64;
  LBytes: TBytes;
begin
  Setup;
  try
    LNow := 9000000000000;
    { 仅 .swap 后缀应被扫描；名字里含 .swap 但后缀不同的文件不得被
      读入/删除（旧 Pos 子串匹配会误吞无关文件）。 }
    System.SetLength(LBytes, 2);
    LBytes[0] := Ord('{');
    LBytes[1] := Ord('}');
    WriteAtomic(PathJoin2(GDir, 'e-999.swap.bak'), LBytes);
    WriteAtomic(PathJoin2(GDir, 'notes.swap.txt'), LBytes);
    LRec := Rec('/w/good.pas', 'keep', 1, 1, LNow - 1000);
    CheckTrue(EditorRecoverySave(GDir, LRec), 'good saved');
    LArr := EditorRecoveryScan(GDir, LNow);
    CheckEqual(1, System.Length(LArr), 'only real .swap survives scan');
    CheckTrue(Exists(PathJoin2(GDir, 'e-999.swap.bak')),
      '.swap.bak untouched by scan');
    CheckTrue(Exists(PathJoin2(GDir, 'notes.swap.txt')),
      '.swap.txt untouched by scan');
  finally
    Teardown;
  end;
end;

procedure TestSwapNameStable;
var
  A, B, C: string;
begin
  A := EditorRecoverySwapName('/w/a.pas');
  B := EditorRecoverySwapName('/w/a.pas');
  C := EditorRecoverySwapName('/w/b.pas');
  CheckEqual(A, B, 'same path -> same name');
  CheckTrue(A <> C, 'different path -> different name');
  CheckTrue(System.Pos('/', A) = 0, 'name has no path separator');
  CheckTrue(System.Pos('.swap', A) > 0, 'name has .swap suffix');
end;

procedure TestScanAndLargeWrite;
var
  Good, Bad, Expired: TEditorRecoveryRecord;
  Arr: TEditorRecoveryArray;
  LNow, LT0, LT1, LMed: Int64;
  LSample: array[0..2] of Int64;
  I, LN: Integer;
  S, LBig: string;
begin
  Setup;
  try
    LNow := 5000000;
    Good := Rec('/w/good.pas', 'keep me', 1, 1, LNow - 1000);
    Bad := Rec('/w/bad.pas', 'x', 0, 1, LNow - 1000);
    { 过期记录：ts 必须早于 ANowMs 超过 7 天，否则扫描会正确保留它。 }
    Expired := Rec('/w/expired.pas', 'drop me', 0, 1,
      LNow - kEditorRecoveryMaxAgeMs - 1000);
    CheckTrue(EditorRecoverySave(GDir, Good), 'good saved');
    CheckTrue(EditorRecoverySave(GDir, Bad), 'bad saved');
    CheckTrue(EditorRecoverySave(GDir, Expired), 'expired saved');
    { 手工把 bad 写成损坏 JSON，模拟半写/磁盘损坏。 }
    S := EditorRecoverySwapPath(GDir, Bad.Path);
    WriteAtomic(S, StringToBytes('{broken'));
    Arr := EditorRecoveryScan(GDir, LNow);
    LN := System.Length(Arr);
    CheckEqual(1, LN, 'only the valid record survives scan');
    if LN > 0 then
      CheckEqual(Good.Content, Arr[0].Content, 'scanned content correct');
    CheckFalse(Exists(EditorRecoverySwapPath(GDir, Bad.Path)),
      'corrupt file removed by scan');
    CheckFalse(Exists(EditorRecoverySwapPath(GDir, Expired.Path)),
      'expired file removed by scan');

    { 1MiB 快照写盘 ≤50ms（卡片要求；实测 core WriteAtomic 7~16ms）。 }
    System.SetLength(LBig, 1024 * 1024);
    for I := 1 to System.Length(LBig) do
      LBig[I] := AnsiChar(Ord('a') + (I mod 26));
    Good.Content := LBig;
    Good.TimestampMs := LNow;
    { 1MiB 快照写盘 ≤50ms（卡片要求；core WriteAtomic 实测 7–16ms）。
      并行编译负载下单次可能抖动到 ~60ms，故按项目 bench 口径取 3 次
      中位；同时保留「单次 > 250ms 必红」硬帽，不静默放宽。 }
    LT0 := Int64(GetTickCount64);
    CheckTrue(EditorRecoverySave(GDir, Good), '1MiB save ok');
    LT1 := Int64(GetTickCount64);
    LSample[0] := LT1 - LT0;
    for I := 1 to 2 do
    begin
      LT0 := Int64(GetTickCount64);
      CheckTrue(EditorRecoverySave(GDir, Good), '1MiB save repeat');
      LT1 := Int64(GetTickCount64);
      LSample[I] := LT1 - LT0;
    end;
    { 三次取中位（插入排序 3 元素）。 }
    if LSample[0] > LSample[1] then
    begin
      LT1 := LSample[0]; LSample[0] := LSample[1]; LSample[1] := LT1;
    end;
    if LSample[1] > LSample[2] then
    begin
      LT1 := LSample[1]; LSample[1] := LSample[2]; LSample[2] := LT1;
    end;
    if LSample[0] > LSample[1] then
    begin
      LT1 := LSample[0]; LSample[0] := LSample[1]; LSample[1] := LT1;
    end;
    LMed := LSample[1];
    CheckTrue(LSample[2] <= 250, 'no single write exceeds 250ms hard cap');
    CheckTrue(LMed <= 50,
      '1MiB atomic snapshot median <= 50ms (measured ' + IntToStr(LMed) +
      'ms of ' + IntToStr(LSample[0]) + '/' + IntToStr(LSample[1]) + '/' +
      IntToStr(LSample[2]) + ')');
  finally
    Teardown;
  end;
end;

procedure TestShouldSnapshot;
begin
  { 未开面 / clean：零 IO }
  CheckFalse(EditorRecoveryShouldSnapshot(-1, 10000, 0, 1, 0), 'no page');
  CheckFalse(EditorRecoveryShouldSnapshot(0, 10000, 0, 1, 0), 'clean page');
  { 首次脏面：写 }
  CheckTrue(EditorRecoveryShouldSnapshot(1, 10000, 0, 1, 0), 'first dirty writes');
  { 2s 内：不写 }
  CheckFalse(EditorRecoveryShouldSnapshot(1, 11000, 10000, 2, 1), 'throttled');
  { 2s 后但内容未变：不写 }
  CheckFalse(EditorRecoveryShouldSnapshot(1, 13000, 10000, 1, 1), 'unchanged content');
  { 2s 后且内容变了：写 }
  CheckTrue(EditorRecoveryShouldSnapshot(1, 13000, 10000, 2, 1), 'changed content writes');
end;

procedure TestGateOpen;
begin
  { 前置闸门：False 时 loop 不得取内容/哈希（性能红线）。 }
  CheckFalse(EditorRecoveryGateOpen(-1, 10000, 0), 'no page: gate closed');
  CheckFalse(EditorRecoveryGateOpen(0, 10000, 0), 'clean: gate closed');
  CheckTrue(EditorRecoveryGateOpen(1, 10000, 0), 'first dirty: gate open');
  CheckFalse(EditorRecoveryGateOpen(1, 11000, 10000), 'throttled: gate closed');
  CheckTrue(EditorRecoveryGateOpen(1, 13000, 10000), '2s elapsed: gate open');
  { ShouldSnapshot 与 GateOpen 同源：闸门关时恒 False，即使内容哈希变了。 }
  CheckFalse(EditorRecoveryShouldSnapshot(1, 11000, 10000, 99, 1),
    'should-snapshot respects gate');
end;

{ T8.3：写盘故障矩阵。用真实 POSIX 可构造故障（零 fake port、零新依赖），
  覆盖 card 的「保存失败 fail-soft / 无 .tmp 残留 / 旧数据不被破坏」。
  故障1：swap 父路径是普通文件 → MkdirAll 失败；
  故障2：swap 目标名已被占为目录 → 原子 rename 失败；
  两者都必须 EditorRecoverySave=False，且不能留下半成品。 }
procedure TestWriteFailureMatrixT83;
var
  LBlocker, LBadDir, LOkDir, LSwapName: string;
  R: TEditorRecoveryRecord;
  LEntries: TEditorRecoveryArray;
  LDirs: TDirEntryArray;
  I: Integer;
begin
  Setup;
  try
  R := Rec('/w/fail.pas', 'unsaved', 3, 7, 1000);
  LBlocker := PathJoin2(GDir, 'blocker');
  WriteFileText(LBlocker, 'not a directory', PermDefault);
  LBadDir := PathJoin2(LBlocker, 'sub');
  CheckFalse(EditorRecoverySave(LBadDir, R),
    'ENOTDIR parent: save fails closed');
  CheckFalse(DirectoryExists(LBadDir),
    'ENOTDIR parent: no directory created');

  { 故障2：目标 swap 名被占用成目录 }
  LOkDir := PathJoin2(GDir, 'badtarget');
  MkdirAll(LOkDir);
  LSwapName := EditorRecoverySwapName(R.Path);
  MkdirAll(PathJoin2(LOkDir, LSwapName));
  CheckFalse(EditorRecoverySave(LOkDir, R),
    'target-is-dir: atomic rename fails closed');
  { 目标目录必须还在，且里面没有半写内容 }
  CheckTrue(DirectoryExists(PathJoin2(LOkDir, LSwapName)),
    'target-is-dir: original target untouched');
  LEntries := EditorRecoveryScan(LOkDir, 1000);
  CheckEqual(0, System.Length(LEntries),
    'target-is-dir: scan sees no valid swap');

  { 无 .tmp 残留：两个故障目录里都不得出现 .tmp 文件 }
  LDirs := ReadDir(LOkDir);
  for I := 0 to System.Length(LDirs) - 1 do
    CheckTrue(System.Pos('.tmp', LDirs[I].Name) = 0,
      'no .tmp residue after failed atomic write');

  { 正常路径仍可成功，证明故障是构造出来的、不是全局坏掉 }
  CheckTrue(EditorRecoverySave(PathJoin2(GDir, 'clean'), R),
    'clean dir still saves after failures');
  finally
    Teardown;
  end;
  end;


{ T8.3：外部变更竞态——swap 文件被外部改写/替换/删除后，读取必须
  fail-soft 且不返回半截内容；删除后 Load=False、Scan 不含该条。 }
procedure TestExternalChangeRaceT83;
var
  LDir, LSwap: string;
  R, L: TEditorRecoveryRecord;
  LEntries: TEditorRecoveryArray;
begin
  Setup;
  try
  LDir := PathJoin2(GDir, 'race');
  MkdirAll(LDir);
  R := Rec('/w/race.pas', 'before', 1, 1, 1000);
  CheckTrue(EditorRecoverySave(LDir, R), 'race: initial save');
  LSwap := EditorRecoverySwapPath(LDir, R.Path);

  { 外部把内容改成畸形 JSON → Load 必须 False（不伪装成功） }
  WriteFileText(LSwap, '{broken', PermDefault);
  CheckFalse(EditorRecoveryLoad(LDir, R.Path, 1000, L),
    'external corruption: load fail-soft');
  CheckEqual('', L.Content, 'external corruption: out record cleared');

  { 外部删除 swap → Load=False，Scan 不列该条 }
  CheckTrue(EditorRecoveryDelete(LDir, R.Path), 'external delete removes swap');
  CheckFalse(EditorRecoveryLoad(LDir, R.Path, 1000, L),
    'external delete: load fails closed');
  LEntries := EditorRecoveryScan(LDir, 1000);
  CheckEqual(0, System.Length(LEntries), 'external delete: scan empty');
  finally
    Teardown;
  end;
  end;


{ T8.3：确定性时间——门测全部用显式 ANowMs，不读墙钟。
  同一份 swap 在「now=1000」可见、在「now=now+maxage+1」超期被清理，
  两个断言之间不 Sleep、不依赖运行速度，连续 20 次结果恒等。 }
procedure TestDeterministicTimeT83;
var
  LDir: string;
  R, L: TEditorRecoveryRecord;
  I: Integer;
begin
  Setup;
  try
  LDir := PathJoin2(GDir, 'clock');
  for I := 1 to 20 do
  begin
    R := Rec('/w/clock.pas', 'x', 0, 1, 1000);
    CheckTrue(EditorRecoverySave(LDir, R), 'clock: save ' + IntToStr(I));
    CheckTrue(EditorRecoveryLoad(LDir, R.Path, 1000, L),
      'clock: visible at t=1000 (run ' + IntToStr(I) + ')');
    CheckEqual('x', L.Content, 'clock: content exact');
    CheckFalse(EditorRecoveryLoad(LDir, R.Path,
      1000 + kEditorRecoveryMaxAgeMs + 1, L),
      'clock: expired past max age (run ' + IntToStr(I) + ')');
    CheckEqual('', L.Content, 'clock: expired clears out');
    CheckTrue(EditorRecoveryDelete(LDir, R.Path), 'clock: cleanup');
  end;
  finally
    Teardown;
  end;
  end;


{ T8.2：快照节流窗可配置 + 钳制（env 归一在 loop，本单元保持纯）。 }
procedure TestConfigurableIntervalT82;
begin
  CheckEqual(Int64(kEditorRecoveryIntervalMs), EditorRecoveryClampInterval(0),
    'zero -> default');
  CheckEqual(Int64(kEditorRecoveryIntervalMs), EditorRecoveryClampInterval(-5),
    'negative -> default');
  CheckEqual(Int64(kEditorRecoveryIntervalMs),
    EditorRecoveryClampInterval(999999), 'over-max -> default');
  CheckEqual(Int64(kEditorRecoveryMinIntervalMs), EditorRecoveryClampInterval(1),
    'tiny -> min clamp');
  CheckEqual(Int64(5000), EditorRecoveryClampInterval(5000),
    'valid passthrough');
  CheckTrue(EditorRecoveryGateOpen(1, 1000, 0, 500), 'first tick open');
  CheckFalse(EditorRecoveryGateOpen(1, 1500, 1000, 5000),
    'custom 5s window blocks 500ms');
  CheckTrue(EditorRecoveryGateOpen(1, 1500, 1000, 500),
    'custom 500ms window allows 500ms');
  CheckFalse(EditorRecoveryGateOpen(1, 2500, 1000),
    'default 2s window blocks 1.5s');
  CheckTrue(EditorRecoveryGateOpen(1, 3100, 1000),
    'default 2s window allows 2.1s');
  CheckFalse(EditorRecoveryShouldSnapshot(1, 1500, 1000, 7, 9, 5000),
    'should-snapshot honors custom interval');
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('tui.editor.recovery');
  T.Test('encode decode round trip (T8.2 L1)', @TestEncodeDecodeRoundTrip);
  T.Test('malformed json (T8.2 L1)', @TestMalformedJson);
  T.Test('missing fields (T8.2 L1)', @TestMissingFields);
  T.Test('over cap (T8.2 L1)', @TestOverCap);
  T.Test('save load delete (T8.2 L1)', @TestSaveLoadDelete);
  T.Test('expired and cleanup (T8.2 L1)', @TestExpiredAndCleanup);
  T.Test('scan strict .swap suffix (audit L0#15)', @TestScanStrictSuffix);
  T.Test('swap name stable (T8.2 L1)', @TestSwapNameStable);
  T.Test('scan cleanup and large write (T8.2 L1)', @TestScanAndLargeWrite);
  T.Test('should snapshot throttle gate (T8.2 L2)', @TestShouldSnapshot);
  T.Test('gate open before content (R997 perf)', @TestGateOpen);
  T.Test('write failure matrix (T8.3)', @TestWriteFailureMatrixT83);
  T.Test('external change race (T8.3)', @TestExternalChangeRaceT83);
  T.Test('deterministic time no wall clock (T8.3)', @TestDeterministicTimeT83);
  T.Test('configurable snapshot interval (T8.2)', @TestConfigurableIntervalT82);
  if not T.Run then
    Halt(1);
end.
