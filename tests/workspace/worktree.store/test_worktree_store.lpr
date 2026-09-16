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
  code888.workspace.worktree.store;

const
  FIX_DIR = '/tmp/code888-store-contract';

procedure CleanFix;
begin
  if Exists(FIX_DIR) then
    RemoveAll(FIX_DIR);
  MkdirAll(FIX_DIR, PermDirDefault);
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
    Store := TWorktreeStore.Create(FIX_DIR);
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
    RemoveAll(FIX_DIR);
  end;
end;

{ Touch miss → False（Find miss 已由集成覆盖，此处钉 Touch 短路） }
procedure TestTouchMiss;
var
  Store: TWorktreeStore;
begin
  CleanFix;
  try
    Store := TWorktreeStore.Create(FIX_DIR);
    try
      CheckTrue(not Store.Touch('ghost'), 'touch miss false');
    finally
      Store.Free;
    end;
  finally
    RemoveAll(FIX_DIR);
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
    Store := TWorktreeStore.Create(FIX_DIR);
    try
      CheckEqual(0, Store.LogRetryCount, 'log retry init 0');
      CheckEqual(0, Store.LogDroppedCount, 'log dropped init 0');
      Store.LogEvent('INFO', 'LOG_OK', 'a', 'hello');
      CheckEqual(0, Store.LogDroppedCount, 'success not dropped');
      LogPath := PathJoin([FIX_DIR, '.code888', 'worktrees.log']);
      CheckTrue(Exists(LogPath), 'log file created');
      Content := ReadFileText(LogPath);
      CheckTrue(Pos('LOG_OK', Content) > 0, 'log line kept');
      LockPath := PathJoin([FIX_DIR, '.code888', 'worktrees.log.lock']);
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
    RemoveAll(FIX_DIR);
  end;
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
  T.Test('log retry counters', @TestLogRetryCounters);
  if not T.Run then Halt(1);
end.
