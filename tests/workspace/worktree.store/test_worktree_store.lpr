{ worktree.store 模块门测（契约缝隙面）：kind 编解码、条目编解码 fail-closed、
  schema 版本 pin、meta 缺键、Touch miss。CRUD/集成由 tests/workspace/test_worktree
  覆盖，此处不重复。 }
program test_worktree_store;
{$mode objfpc}{$H+}
uses
  nextpas.core.test,
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.process,
  nextpas.core.text,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.workspace.worktree.store;

{ 固定夹具根：TMPDIR 优先（共享 /tmp 满时门测仍可跑；缺省回 GetTempDir）。 }
function FixDir: string;
begin
  Result := PathJoin2(GetTempDir, 'code888-store-contract');
end;

procedure CleanFix;
begin
  if Exists(FixDir()) then
    RemoveAll(FixDir());
  MkdirAll(FixDir(), PermDirDefault);
end;

{ kind 编解码往返 + 未知串拒绝 }
procedure TestKindCodec;
const
  Kinds: array[0..4] of TWorktreeKind = (wkUnknown, wkMain, wkSubagent, wkFork, wkManual);
  Names: array[0..4] of string = ('unknown', 'main', 'subagent', 'fork', 'manual');
var
  I: Integer;
  K: TWorktreeKind;
begin
  for I := 0 to 4 do
  begin
    CheckEqual(Names[I], WorktreeKindToStr(Kinds[I]), 'kind to str');
    CheckTrue(TryStrToWorktreeKind(Names[I], K), 'kind parse');
    CheckTrue(K = Kinds[I], 'kind round-trip');
  end;
  CheckTrue(not TryStrToWorktreeKind('bogus-kind', K), 'unknown rejected');
  CheckTrue(K = wkUnknown, 'unknown defaults wkUnknown');
end;

procedure TestKindSingleSource;
begin
  CheckEqual('unknown', kWorktreeKindUnknownText, 'const single-source');
  CheckEqual('main', kWorktreeKindMainText, 'const single-source');
  CheckEqual('subagent', kWorktreeKindSubagentText, 'const single-source');
  CheckEqual('fork', kWorktreeKindForkText, 'const single-source');
  CheckEqual('manual', kWorktreeKindManualText, 'const single-source');
  CheckEqual(kWorktreeKindForkText, WorktreeKindToStr(wkFork), 'to-str consumes leaf');
end;

{ schema 版本 pin }
procedure TestSchemaVersion;
begin
  CheckTrue(WORKTREE_STORE_SCHEMA_VERSION = 1, 'schema version 1');
end;

{ 条目编解码：缺核心字段 fail-closed；未知 kind 默认 wkMain }
procedure TestEntryCodecFailClosed;
var
  Doc: IJsonDocument;
  V: TJsonValue;
  E: TWorktreeEntry;
begin
  CheckTrue(TryJsonParse('{"id":"a","path":"/x","base_ref":"b","materializer":"linked",' +
    '"created_at":1,"last_accessed_at":2,"kind":"fork","creator_pid":7}', Doc),
    'valid json parses');
  V := Doc.Root;
  CheckTrue(WorktreeEntryFromJson(V, E), 'full entry ok');
  CheckEqual('a', E.Id, 'id kept');
  CheckTrue(E.WtKind = wkFork, 'kind kept');
  CheckTrue(E.CreatorPid = 7, 'pid kept');
  CheckTrue(TryJsonParse('{"id":"","path":""}', Doc), 'empty identity parses');
  CheckTrue(not WorktreeEntryFromJson(Doc.Root, E), 'empty id+path fail-closed');
  CheckTrue(TryJsonParse('{"id":"a","path":"/x"}', Doc), 'slim json parses');
  CheckTrue(WorktreeEntryFromJson(Doc.Root, E), 'other fields default leniently');
  CheckTrue(TryJsonParse('{"id":"a","path":"/x","base_ref":"b","materializer":"linked",' +
    '"created_at":1,"last_accessed_at":2,"kind":"bogus","creator_pid":0}', Doc),
    'bogus kind parses');
  CheckTrue(WorktreeEntryFromJson(Doc.Root, E), 'bogus kind tolerated');
  CheckTrue(E.WtKind = wkMain, 'bogus kind defaults wkMain');
end;

{ meta：缺键空串；Set/Get 往返；StorePath 形状 }
procedure TestMetaStorePath;
var
  Store: TWorktreeStore;
begin
  CleanFix;
  try
    Store := TWorktreeStore.Create(FixDir());
    try
      CheckEqual('', Store.GetMeta('no-such-key'), 'missing meta empty');
      Store.SetMeta('k1', 'v1');
      CheckEqual('v1', Store.GetMeta('k1'), 'meta round-trip');
      Store.SetMeta('k2', 'v2');
      CheckEqual('v1', Store.GetMeta('k1'), 'meta keeps other keys');
      CheckTrue(Pos('worktrees.json', Store.StorePath) > 0, 'store path shape');
      CheckTrue(Pos('.code888', Store.StorePath) > 0, 'store under .code888');
    finally
      Store.Free;
    end;
  finally
    RemoveAll(FixDir());
  end;
end;

{ Touch miss → False（Find miss 已由集成覆盖，此处钉 Touch 短路） }
procedure TestTouchMiss;
var
  Store: TWorktreeStore;
begin
  CleanFix;
  try
    Store := TWorktreeStore.Create(FixDir());
    try
      CheckTrue(not Store.Touch('ghost'), 'touch miss false');
    finally
      Store.Free;
    end;
  finally
    RemoveAll(FixDir());
  end;
end;

{ R900 修订（原「Upsert 读失败 fail-closed」）：注册表确定性损坏（坏 JSON）
  时 Upsert 先走 LoadOrRebuild 自愈（磁盘扫描重建），自愈后可写、文件重建为
  合法 JSON——原「不静默覆空表」的顾虑（丢条目）在重建路径不成立（重建表
  来自磁盘事实、非空表）。临时性失败（锁不可用）仍 fail-closed（另一门）。 }
procedure TestUpsertLoadFailureFailClosed;
var
  Store: TWorktreeStore;
  E: TWorktreeEntry;
  StorePath: string;
  Raw: string;
begin
  CleanFix;
  try
    Store := TWorktreeStore.Create(FixDir());
    try
      StorePath := Store.StorePath;
      MkdirAll(PathDir(StorePath), PermDirDefault);
      WriteFileText(StorePath, '{"version":1,"worktrees":[{broken', PermDefault);
      E.Id := 'new'; E.Path := '/x'; E.BaseRef := 'b'; E.Materializer := 'linked';
      E.CreatedAt := 1; E.LastAccessedAt := 2; E.WtKind := wkMain; E.CreatorPid := 0;
      CheckTrue(Store.Upsert(E), 'upsert on corrupt store self-heals');
      Raw := ReadFileText(StorePath);
      CheckTrue(Pos('{broken', Raw) = 0, 'corrupt content replaced by rebuild');
      CheckTrue(Store.Find('new', E), 'new entry visible after self-heal');
      CheckEqual('new', E.Id, 'upserted entry id round-trips');
    finally
      Store.Free;
    end;
  finally
    RemoveAll(FixDir());
  end;
end;

{ P2-5 日志锁重试可观测：成功不丢行；锁路径被目录占用时重试+丢行均计数 }
procedure TestLogRetryCounters;
var
  Store: TWorktreeStore;
  LockPath, LogPath, Content: string;
  R0, D0: Integer;
begin
  CleanFix;
  try
    Store := TWorktreeStore.Create(FixDir());
    try
      CheckEqual(0, Store.LogRetryCount, 'log retry init 0');
      CheckEqual(0, Store.LogDroppedCount, 'log dropped init 0');
      Store.LogEvent('INFO', 'LOG_OK', 'a', 'hello');
      CheckEqual(0, Store.LogDroppedCount, 'success not dropped');
      LogPath := PathJoin([FixDir(), '.code888', 'worktrees.log']);
      CheckTrue(Exists(LogPath), 'log file created');
      Content := ReadFileText(LogPath);
      CheckTrue(Pos('LOG_OK', Content) > 0, 'log line kept');
      LockPath := PathJoin([FixDir(), '.code888', 'worktrees.log.lock']);
      if Exists(LockPath) then
        RemoveAll(LockPath);
      MkdirAll(LockPath, PermDirDefault);
      R0 := Store.LogRetryCount;
      D0 := Store.LogDroppedCount;
      Store.LogEvent('INFO', 'LOG_SHOULD_DROP', 'b', 'x');
      CheckTrue(Store.LogRetryCount > R0, 'lock failure retries counted');
      CheckTrue(Store.LogDroppedCount > D0, 'lock failure drop counted');
      RemoveAll(LockPath);
      Store.LogEvent('INFO', 'LOG_RECOVER', 'c', 'y');
      Content := ReadFileText(LogPath);
      CheckTrue(Pos('LOG_RECOVER', Content) > 0, 'recovers after lock restored');
    finally
      Store.Free;
    end;
  finally
    RemoveAll(FixDir());
  end;
end;

{ P0-G5 SetMeta 版本 CAS：旧文件缺 version 读 0；每次写 +1；保留键直写被拒；
  多 key 共存不丢（单进程语义钉，多进程并发由 stress harness 钉）。 }
procedure TestSetMetaVersionCas;
var
  Store: TWorktreeStore;
  MetaPath: string;
begin
  CleanFix;
  try
    Store := TWorktreeStore.Create(FixDir());
    try
      CheckEqual('0', Store.GetMeta('meta_version'), 'missing file defaults 0');
      Store.SetMeta('k1', 'v1');
      CheckEqual('v1', Store.GetMeta('k1'), 'k1 kept');
      CheckEqual('1', Store.GetMeta('meta_version'), 'first write ver 1');
      Store.SetMeta('k2', 'v2');
      CheckEqual('v1', Store.GetMeta('k1'), 'second write keeps k1');
      CheckEqual('v2', Store.GetMeta('k2'), 'second write keeps k2');
      CheckEqual('2', Store.GetMeta('meta_version'), 'second write ver 2');
      Store.SetMeta('meta_version', '999');
      CheckEqual('2', Store.GetMeta('meta_version'), 'reserved key guard');
      CheckEqual('v1', Store.GetMeta('k1'), 'guard keeps data');
      { 旧文件兼容：无 version 遗留文件读 0，写后版本 1 且旧键保留 }
      MetaPath := PathJoin([FixDir(), '.code888', 'worktrees.meta.json']);
      WriteFileText(MetaPath, '{"legacy":"keep"}', PermDefault);
      CheckEqual('0', Store.GetMeta('meta_version'), 'legacy file defaults 0');
      Store.SetMeta('k3', 'v3');
      CheckEqual('keep', Store.GetMeta('legacy'), 'legacy key kept');
      CheckEqual('v3', Store.GetMeta('k3'), 'new key kept');
      CheckEqual('1', Store.GetMeta('meta_version'), 'legacy rebuild ver 1');
    finally
      Store.Free;
    end;
  finally
    RemoveAll(FixDir());
  end;
end;

{ P0-G5 钉子：多进程并发压测零丢更新（scripts/stress_setmeta.sh，阈值 LOST=0）。
  此处以小规模（6 进程 × 10 写 = 60）集成断言，全量默认（8×20）由脚本直跑覆盖。 }
procedure TestSetMetaStressHarness;
var
  Candidates: array[0..2] of string;
  Script, Msg: string;
  I: Integer;
  LOut: TProcessOutput;
begin
  Candidates[0] := PathJoin([GetCurrentDir, 'scripts', 'stress_setmeta.sh']);
  Candidates[1] := 'scripts/stress_setmeta.sh';
  Candidates[2] := PathJoin([PathDir(ParamStr(0)), '..', '..', 'scripts', 'stress_setmeta.sh']);
  Script := '';
  for I := 0 to 2 do
    if Exists(Candidates[I]) then
    begin
      Script := Candidates[I];
      Break;
    end;
  CheckTrue(Script <> '', 'stress harness exists');
  LOut := Run('/bin/sh', [Script, '6', '10']);
  Msg := TextTrim(LOut.StdOut + LOut.StdErr);
  if Length(Msg) > 600 then
    Msg := Copy(Msg, Length(Msg) - 600 + 1, 600);
  CheckEqual(0, LOut.ExitCode, 'stress zero loss (6x10): ' + Msg);
  CheckTrue(Pos('lost=0', LOut.StdOut) > 0, 'stress reports lost=0: ' + Msg);
end;

{ R900 修订（原「Delete 读失败 fail-closed」）：坏 JSON 上 Delete 先自愈
  （磁盘扫描重建）；miss（id 不存在）仍返 False 但注册表已是好表。 }
procedure TestDeleteLoadFailureFailClosed;
var
  Store: TWorktreeStore;
  StorePath, Raw: string;
begin
  CleanFix;
  try
    Store := TWorktreeStore.Create(FixDir());
    try
      StorePath := Store.StorePath;
      MkdirAll(PathDir(StorePath), PermDirDefault);
      WriteFileText(StorePath, '{"version":1,"worktrees":[{broken', PermDefault);
      { R900：自愈后表为空（磁盘无 worktree），Delete(miss) 幂等 True
        （既有 miss 语义：J=Length 不写盘）；锁点 = 损坏已被重建。 }
      CheckTrue(Store.Delete('any'),
        'delete on corrupt store self-heals (miss = idempotent true)');
      Raw := ReadFileText(StorePath);
      CheckTrue(Pos('{broken', Raw) = 0,
        'corrupt content replaced by rebuild (delete path)');
      CheckTrue(Store.LastError = '', 'self-heal clears last error');
    finally
      Store.Free;
    end;
  finally
    RemoveAll(FixDir());
  end;
end;

{ D1：TryFind/TryList 显错面：坏文件读失败置 AError/LastError；
  干净库查无 id 返 False 但 AError 为空（空表≠读失败）。 }
procedure TestTryFindTryListErrorSurface;
var
  Store: TWorktreeStore;
  StorePath: string;
  E: TWorktreeEntry;
  Err: string;
  Arr: TWorktreeEntryArray;
begin
  CleanFix;
  try
    Store := TWorktreeStore.Create(FixDir());
    try
      CheckTrue(not Store.Find('nope', E), 'clean miss false');
      CheckEqual('', Store.LastError, 'clean miss keeps LastError empty');
      CheckTrue(not Store.TryFind('nope', E, Err), 'clean TryFind false');
      CheckEqual('', Err, 'clean TryFind error empty');
      Arr := Store.TryList(Err);
      CheckEqual('', Err, 'clean TryList error empty');
      CheckEqual(0, Length(Arr), 'clean list empty');
      StorePath := Store.StorePath;
      MkdirAll(PathDir(StorePath), PermDirDefault);
      WriteFileText(StorePath, '{"version":1,"worktrees":[{broken', PermDefault);
      { R900：损坏注册表先自愈——TryFind miss 但不再显错（表已重建为空集）；
        显错面语义保留给「重建也失败」的真失败。 }
      CheckTrue(not Store.TryFind('x', E, Err), 'corrupt TryFind miss after self-heal');
      CheckEqual('', Err, 'self-healed TryFind error empty');
      CheckTrue(not Store.Find('x', E), 'self-healed Find false');
      CheckEqual('', Store.LastError, 'self-healed Find clears LastError');
      Arr := Store.TryList(Err);
      CheckEqual('', Err, 'self-healed TryList error empty');
      CheckTrue(Length(Arr) >= 0, 'self-healed list usable');
    finally
      Store.Free;
    end;
  finally
    RemoveAll(FixDir());
  end;
end;

{ D1：时间单源：Touch 落 wall-clock Unix 毫秒（>1e12，单调 tick 到不了），
  且递增；LastError 在成功后清空。 }
procedure TestTouchWallClock;
var
  Store: TWorktreeStore;
  E: TWorktreeEntry;
  T1, T2: UInt64;
begin
  CleanFix;
  try
    Store := TWorktreeStore.Create(FixDir());
    try
      E.Id := 'w1'; E.Path := '/x'; E.BaseRef := 'b'; E.Materializer := 'linked';
      E.CreatedAt := 1; E.LastAccessedAt := 2; E.WtKind := wkMain; E.CreatorPid := 0;
      CheckTrue(Store.Upsert(E), 'upsert ok');
      CheckEqual('', Store.LastError, 'success clears LastError');
      CheckTrue(Store.Touch('w1'), 'touch ok');
      CheckTrue(Store.Find('w1', E), 'find after touch');
      T1 := E.LastAccessedAt;
      CheckTrue(T1 > 1000000000000, 'touch stamps wall-clock ms');
      CheckTrue(Store.Touch('w1'), 'second touch ok');
      CheckTrue(Store.Find('w1', E), 'find after second touch');
      T2 := E.LastAccessedAt;
      CheckTrue(T2 >= T1, 'touch monotonic non-decreasing');
      CheckTrue(WorktreeNowMs > 1000000000000, 'WorktreeNowMs wall-clock ms');
    finally
      Store.Free;
    end;
  finally
    RemoveAll(FixDir());
  end;
end;

{ D1 补刀：tick 旧档祖父化——升级前单调 tick 戳（< 10^12）在 wall-clock GC 下
  永不按过期回收（防升级后首轮 GC 误清空全表），下次 Touch 换新戳。 }
procedure TestTickEraGrandfathered;
var
  Store: TWorktreeStore;
  E: TWorktreeEntry;
  Collected: TWorktreeEntryArray;
begin
  CleanFix;
  try
    Store := TWorktreeStore.Create(FixDir());
    try
      E.Id := 'legacy'; E.Path := '/x'; E.BaseRef := 'b'; E.Materializer := 'linked';
      E.CreatedAt := 1; E.LastAccessedAt := 1; E.WtKind := wkMain; E.CreatorPid := 0;
      CheckTrue(Store.Upsert(E), 'upsert legacy tick entry');
      CheckTrue(Store.CollectGarbage(1, [], Collected), 'gc ok');
      CheckEqual(0, Length(Collected), 'tick-era entry not collected');
      CheckTrue(Store.Find('legacy', E), 'legacy entry survives upgrade gc');
      CheckTrue(Store.Touch('legacy'), 'touch migrates stamp');
      CheckTrue(Store.Find('legacy', E), 'find after touch');
      CheckTrue(E.LastAccessedAt > 1000000000000, 'touch writes wall-clock');
    finally
      Store.Free;
    end;
  finally
    RemoveAll(FixDir());
  end;
end;

{ D1 钉子：主表多进程并发 Upsert 零丢（scripts/stress_store_upsert.sh，阈值 lost=0）。
  此处小规模（6×10=60）集成断言，全量默认由脚本直跑覆盖。 }
procedure TestStoreUpsertStressHarness;
var
  Candidates: array[0..2] of string;
  Script, Msg: string;
  I: Integer;
  LOut: TProcessOutput;
begin
  Candidates[0] := PathJoin([GetCurrentDir, 'scripts', 'stress_store_upsert.sh']);
  Candidates[1] := 'scripts/stress_store_upsert.sh';
  Candidates[2] := PathJoin([PathDir(ParamStr(0)), '..', '..', 'scripts', 'stress_store_upsert.sh']);
  Script := '';
  for I := 0 to 2 do
    if Exists(Candidates[I]) then
    begin
      Script := Candidates[I];
      Break;
    end;
  CheckTrue(Script <> '', 'upsert stress harness exists');
  LOut := Run('/bin/sh', [Script, '6', '10']);
  Msg := TextTrim(LOut.StdOut + LOut.StdErr);
  if Length(Msg) > 600 then
    Msg := Copy(Msg, Length(Msg) - 600 + 1, 600);
  CheckEqual(0, LOut.ExitCode, 'stress zero loss (6x10): ' + Msg);
  CheckTrue(Pos('lost=0', LOut.StdOut) > 0, 'stress reports lost=0: ' + Msg);
end;

procedure TestRegistryUnreadableSingleSource;
begin
  CheckEqual('registry unreadable', WorktreeRegistryUnreadableText, 'pure single-source');
  CheckEqual('registry unreadable', kWorktreeRegistryUnreadableText, 'const single-source');
end;

procedure TestStoreSaveLockSingleSource;
begin
  CheckEqual('store save failed', WorktreeStoreSaveFailedText, 'pure single-source');
  CheckEqual('store lock unavailable', WorktreeStoreLockUnavailableText, 'pure single-source');
  CheckEqual('store save failed: boom', WorktreeStoreSaveFailedDetailText('boom'), 'pure single-source');
end;

procedure TestStoreAbortedSingleSource;
begin
  CheckEqual(' aborted: ', kWorktreeStoreAbortedInfixText, 'const single-source');
  CheckEqual(' (no partial overwrite)', kWorktreeStoreNoPartialOverwriteSuffixText, 'const single-source');
  CheckEqual('upsert aborted: store lock unavailable', WorktreeStoreAbortedText('upsert', WorktreeStoreLockUnavailableText), 'pure single-source');
  CheckEqual('gc aborted: registry unreadable', WorktreeStoreAbortedText('gc', WorktreeRegistryUnreadableText), 'pure single-source');
  CheckEqual('upsert aborted: registry unreadable (no partial overwrite)', WorktreeStoreAbortedNoOverwriteText('upsert', WorktreeRegistryUnreadableText), 'pure single-source');
end;

procedure TestMaterializerSingleSource;
begin
  CheckEqual('linked', kWorktreeMaterializerLinkedText, 'const single-source');
  CheckEqual('unknown', kWorktreeMaterializerUnknownText, 'const single-source');
end;

procedure TestEntryKeysSingleSource;
begin
  CheckEqual('id', kWorktreeKeyId, 'const single-source');
  CheckEqual('path', kWorktreeKeyPath, 'const single-source');
  CheckEqual('base_ref', kWorktreeKeyBaseRef, 'const single-source');
  CheckEqual('materializer', kWorktreeKeyMaterializer, 'const single-source');
  CheckEqual('created_at', kWorktreeKeyCreatedAt, 'const single-source');
  CheckEqual('last_accessed_at', kWorktreeKeyLastAccessedAt, 'const single-source');
  CheckEqual('kind', kWorktreeKeyKind, 'const single-source');
  CheckEqual('creator_pid', kWorktreeKeyCreatorPid, 'const single-source');
end;

procedure TestLogLevelSingleSource;
begin
  CheckEqual('WARN', kWorktreeLogWarnText, 'const single-source');
  CheckEqual('DEBUG', kWorktreeLogDebugText, 'const single-source');
  CheckEqual(kWorktreeLogWarnText, WorktreeLogWarnText, 'func consumes leaf');
  CheckEqual(kWorktreeLogDebugText, WorktreeLogDebugText, 'func consumes leaf');
end;

procedure TestStoreKeysSingleSource;
begin
  CheckEqual('version', kWorktreeStoreKeyVersion, 'const single-source');
  CheckEqual('worktrees', kWorktreeStoreKeyWorktrees, 'const single-source');
end;

procedure TestOpNamesSingleSource;
begin
  CheckEqual('upsert', kWorktreeOpUpsertText, 'const single-source');
  CheckEqual('delete', kWorktreeOpDeleteText, 'const single-source');
  CheckEqual('touch', kWorktreeOpTouchText, 'const single-source');
  CheckEqual('rebuild', kWorktreeOpRebuildText, 'const single-source');
  CheckEqual('gc', kWorktreeOpGcText, 'const single-source');
  CheckEqual('gc aborted: registry unreadable', WorktreeStoreAbortedText(kWorktreeOpGcText, WorktreeRegistryUnreadableText), 'pure single-source');
end;

procedure TestEventNamesSingleSource;
begin
  CheckEqual('STORE_LOAD_EX', kWorktreeEventStoreLoadEx, 'const single-source');
  CheckEqual('STORE_SAVE_EX', kWorktreeEventStoreSaveEx, 'const single-source');
  CheckEqual('STORE_LOCK_EX', kWorktreeEventStoreLockEx, 'const single-source');
  CheckEqual('STORE_UPSERT_LOAD_EX', kWorktreeEventStoreUpsertLoadEx, 'const single-source');
  CheckEqual('STORE_DELETE_LOAD_EX', kWorktreeEventStoreDeleteLoadEx, 'const single-source');
  CheckEqual('STORE_TOUCH_LOAD_EX', kWorktreeEventStoreTouchLoadEx, 'const single-source');
  CheckEqual('STORE_REBUILD_EX', kWorktreeEventStoreRebuildEx, 'const single-source');
  CheckEqual('STORE_GC_LOAD_EX', kWorktreeEventStoreGcLoadEx, 'const single-source');
  CheckEqual('META_VERSION_GUARD', kWorktreeEventMetaVersionGuard, 'const single-source');
  CheckEqual('META_SAVE_EX', kWorktreeEventMetaSaveEx, 'const single-source');
  CheckEqual('META_LOCK_EX', kWorktreeEventMetaLockEx, 'const single-source');
  CheckEqual('META_PARSE_EX', kWorktreeEventMetaParseEx, 'const single-source');
  CheckEqual('META_CAS', kWorktreeEventMetaCas, 'const single-source');
end;

procedure TestPathNamesSingleSource;
begin
  CheckEqual('.code888', kWorktreeDotDirName, 'const single-source');
  CheckEqual('worktrees', kWorktreeManagedDirName, 'const single-source');
  CheckEqual('worktrees.json', kWorktreeStoreFileName, 'const single-source');
  CheckEqual('worktrees.log', kWorktreeLogFileName, 'const single-source');
  CheckEqual('worktrees.log.lock', kWorktreeLogLockFileName, 'const single-source');
  CheckEqual('worktrees.meta.json', kWorktreeMetaFileName, 'const single-source');
end;

procedure TestLogDetailSingleSource;
begin
  CheckEqual('ts', kWorktreeLogKeyTs, 'const single-source');
  CheckEqual('level', kWorktreeLogKeyLevel, 'const single-source');
  CheckEqual('event', kWorktreeLogKeyEvent, 'const single-source');
  CheckEqual('id', kWorktreeLogKeyId, 'const single-source');
  CheckEqual('detail', kWorktreeLogKeyDetail, 'const single-source');
  CheckEqual('store load failed: ', kWorktreeStoreLoadFailedPrefix, 'const single-source');
  CheckEqual('rebuild from disk failed: ', kWorktreeRebuildFailedPrefix, 'const single-source');
  CheckEqual('reserved key write ignored', kWorktreeReservedKeyIgnoredText, 'const single-source');
end;

procedure TestMetaDetailSingleSource;
begin
  CheckEqual('meta mkdir failed: ', kWorktreeMetaMkdirFailedPrefix, 'const single-source');
  CheckEqual('meta save failed: ', kWorktreeMetaSaveFailedPrefix, 'const single-source');
  CheckEqual('meta lock not lockable, drop key=', kWorktreeMetaLockNotLockablePrefix, 'const single-source');
  CheckEqual('meta lock busy, drop key=', kWorktreeMetaLockBusyPrefix, 'const single-source');
  CheckEqual(' waited_ms=', kWorktreeMetaWaitedMsInfix, 'const single-source');
end;

procedure TestValidationDetailSingleSource;
begin
  CheckEqual('.git', kWorktreeGitFileName, 'const single-source');
  CheckEqual('HEAD', kWorktreeHeadFileName, 'const single-source');
  CheckEqual('key=', kWorktreeDetailKeyPrefix, 'const single-source');
  CheckEqual(' old_ver=', kWorktreeDetailOldVerInfix, 'const single-source');
  CheckEqual(' new_ver=', kWorktreeDetailNewVerInfix, 'const single-source');
  CheckEqual(' rebuilt=1', kWorktreeDetailRebuiltSuffix, 'const single-source');
end;

var
  T: TTestSuite;
begin
  T := TTestSuite.Create('code888 worktree.store contract');
  T.Test('kind codec', @TestKindCodec);
  T.Test('schema version', @TestSchemaVersion);
  T.Test('entry codec fail-closed', @TestEntryCodecFailClosed);
  T.Test('meta and store path', @TestMetaStorePath);
  T.Test('touch miss', @TestTouchMiss);
  T.Test('upsert load failure fail-closed', @TestUpsertLoadFailureFailClosed);
  T.Test('log retry counters', @TestLogRetryCounters);
  T.Test('meta version cas', @TestSetMetaVersionCas);
  T.Test('meta stress harness', @TestSetMetaStressHarness);
  T.Test('delete load failure fail-closed', @TestDeleteLoadFailureFailClosed);
  T.Test('tryfind trylist error surface', @TestTryFindTryListErrorSurface);
  T.Test('touch wall clock', @TestTouchWallClock);
  T.Test('tick era grandfathered', @TestTickEraGrandfathered);
  T.Test('store upsert stress harness', @TestStoreUpsertStressHarness);
  T.Test('R749 registry-unreadable single-source', @TestRegistryUnreadableSingleSource);
  T.Test('R758 store-save-lock single-source', @TestStoreSaveLockSingleSource);
  T.Test('R759 store-aborted single-source', @TestStoreAbortedSingleSource);
  T.Test('R760 kind single-source', @TestKindSingleSource);
  T.Test('R761 materializer single-source', @TestMaterializerSingleSource);
  T.Test('R762 entry-keys single-source', @TestEntryKeysSingleSource);
  T.Test('R763 log-level single-source', @TestLogLevelSingleSource);
  T.Test('R764 store-keys single-source', @TestStoreKeysSingleSource);
  T.Test('R765 op-names single-source', @TestOpNamesSingleSource);
  T.Test('R766 event-names single-source', @TestEventNamesSingleSource);
  T.Test('R767 path-names single-source', @TestPathNamesSingleSource);
  T.Test('R768 log-detail single-source', @TestLogDetailSingleSource);
  T.Test('R769 meta-detail single-source', @TestMetaDetailSingleSource);
  T.Test('R770 validation-detail single-source', @TestValidationDetailSingleSource);
  if not T.Run then Halt(1);
end.
