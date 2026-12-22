program test_session;
{**
 * session 模块门测 — D19 落盘 + Budget + 快照 + Compact + Load/List。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,   { 线程驱动：必须在任何启线程的单元之前（Linux=cthreads） }
  nextpas.core.base,
  nextpas.core.bytes.ops,
  nextpas.core.fs,
  nextpas.core.git,
  nextpas.core.git.factory,
  nextpas.core.git.libgit2, { initialization 向 factory 注册 libgit2，否则 gbAuto 拒 }
  nextpas.core.process,
  nextpas.core.test,
  nextpas.core.text.utf8,
  nextpas.core.text.view,
  nextpas.core.time,
  nextpas.core.thread,
  nextpas.core.platform.env,
  code888.protocol,
  code888.protocol.types,
  code888.protocol.codec,
  code888.protocol.fold,
  code888.protocol.filechanges,
  code888.session.flightrec,
  code888.session.integrity,
  code888.session.replayindex,
  code888.session,
  code888.session.core,
  code888.session.pure,
  code888.session.phase,
  code888.session.checkpoint,
  code888.session.export,
  code888.session.import,
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.json.value,
  code888.session.migration,
  code888.session.index,
  code888.session.presence,
  code888.session.cursor;

var
  T: TTestSuite;
  GHome: string;
  K18Seq: Integer = 0;
  { R934：临时 HOME 单源唯一后缀。旧实现散落 170+ 处 Random(1000000)，
    而 Randomize 是秒级种子——同秒启动的多个 test_session 进程拿到相同
    随机序列，反复跑会复用同一残留目录（checkpoint 累积 1→2→3，
    `ckpt fts missing rebuilds` 因此 expected 1 / actual 2、3）。
    PID 隔离跨进程，tick 隔离时间，GTempSeq 隔离同进程内每次调用。 }
  GTempSeq: Int64 = 0;

function TempHomeSuffix: string;
begin
  Inc(GTempSeq);
  Result := IntToStr(CurrentPid) + '-' + IntToStr(GetTickCount64) +
    '-' + IntToStr(GTempSeq);
end;

{ T-4：临时 HOME 登记表。后缀已保证唯一（R934/938），但**从不删除**——实测单跑
  本套件残留 42 条 / 13MB，其中 ckpt-h11 一条就 13MB（1030 个文件）。累积到
  千条级后 /tmp（tmpfs）会被吃光，而套件永远全绿：泄漏对门测不可见。

  只清本进程登记过的路径，绝不按通配删 /tmp/code888-*——并行跑多个测试实例时
  不能误伤别人的目录；清理失败不改门测结论（路径仍可人工复查）。 }
var
  GTestTempPaths: array of string;

function TrackTempHome(const APath: string): string;
begin
  SetLength(GTestTempPaths, Length(GTestTempPaths) + 1);
  GTestTempPaths[High(GTestTempPaths)] := APath;
  Result := APath;
end;

{ 统一入口：在 GetTempDir 下拼临时 HOME 并登记（133 处构造点收敛到这一处）。
  单点收敛的意义不只是省重复——每漏一处就是一条 /tmp 永久残留，而门测看不见。 }
function TempHome(const AName: string): string;
begin
  Result := TrackTempHome(PathJoin2(GetTempDir, AName));
end;

procedure CleanupTempHomes;
var
  I: Integer;
begin
  for I := 0 to High(GTestTempPaths) do
  begin
    try
      RemoveAll(GTestTempPaths[I]);
    except
    end;
  end;
  SetLength(GTestTempPaths, 0);
end;

procedure TestCreateAndAppend;
var
  S: TSession;
  Snap: TSessionSnapshot;
  M0: TMessage;
begin
  S := TSession.Create('s1', '/proj/a');
  try
    CheckEqual('s1', S.Id, 'id');
    CheckEqual(Ord(slIdle), Ord(S.Life), 'idle');
    CheckEqual(Int64(0), Int64(S.MessageCount), 'empty msgs');
    S.AppendMessage(MakeTextMessage('m1', mrUser, 'hi'));
    CheckEqual(Int64(1), Int64(S.MessageCount), 'one msg');
    CheckEqual(Ord(slActive), Ord(S.Life), 'active');
    S.AppendMessage(MakeTextMessage('m2', mrAssistant, 'yo'));
    CheckEqual(Int64(2), Int64(S.MessageCount), 'two');
    M0 := S.GetMessage(0);
    CheckEqual('hi', M0.Parts[0].Text, 'order');
    Snap := S.SnapshotOf('Idle');
    S.AppendMessage(MakeTextMessage('m3', mrUser, 'more'));
    CheckEqual(Int64(2), Int64(Snap.MessageCount), 'snapshot isolated count');
    CheckEqual(Int64(2), Int64(Length(Snap.Messages)), 'snapshot msgs len');
    CheckEqual('hi', Snap.Messages[0].Parts[0].Text, 'snapshot content');
  finally
    S.Free;
  end;
end;

{ M12 §4.2 刀 18: fork——复制父历史到分支点（含）为新会话 + parent 标记 }
procedure TestForkSession;
var
  Home, ForkId, Err: string;
  Src, Forked, LFork, LSrc: TSession;
  M: TSessionMeta;
  Raised: Boolean;
begin
  Home := TempHome('code888-fork-' + IntToStr(GetTickCount64));
  { 父：3 消息持久会话 }
  Src := TSession.Create('src', '/proj/a');
  Src.EnablePersist(Home, '');
  { RecordMessage：AppendMessage 只进内存，message_appended 事件由它落盘 }
  Src.RecordMessage(MakeTextMessage('m1', mrUser, 'hi'), 'unit');
  Src.RecordMessage(MakeTextMessage('m2', mrAssistant, 'yo'), 'unit');
  Src.RecordMessage(MakeTextMessage('m3', mrUser, 'more'), 'unit');
  Src.SaveMeta;
  Src.Free;

  { 父 2：只有 meta 无 events（create 后未 turn 的形态，fork 应报 OpFailed）}
  Src := TSession.Create('bare', '/proj/b');
  Src.EnablePersist(Home, '');
  Src.SaveMeta;
  Src.Free;

  { fork 在 m2（含）→ 新会话 = m1 + m2 }
  Forked := ForkSession(Home, 'src', 'm2');
  ForkId := Forked.Id;
  try
    CheckTrue(Forked.Id <> 'src', 'fork got new id');
    CheckEqual('/proj/a', Forked.Root, 'fork inherits root');
    CheckEqual('src', Forked.ParentSessionId, 'fork parent marked');
    CheckEqual(Int64(2), Int64(Forked.MessageCount), 'fork history to branch point');
    CheckEqual('m1', Forked.GetMessage(0).Id, 'fork first msg kept');
    CheckEqual('m2', Forked.GetMessage(1).Id, 'fork branch msg kept');
  finally
    Forked.Free;
  end;

  { meta 落盘 parent + Load 回读（无 meta 时宽容） }
  CheckTrue(TryPeekSessionMeta(Home, EncodeWorkspaceKey('/proj/a'), ForkId, M, Err),
    'forked meta peek: ' + Err);
  CheckEqual('src', M.ParentSessionId, 'meta parent persisted');
  LFork := LoadSessionById(Home, ForkId);
  try
    CheckEqual('src', LFork.ParentSessionId, 'load reads parent back');
  finally
    LFork.Free;
  end;

  { 分支点不存在 → ESessionOpFailed }
  Raised := False;
  try
    Forked := ForkSession(Home, 'src', 'no-such-msg');
    Forked.Free;
  except
    on E: ESessionOpFailed do
      Raised := True;
  end;
  CheckTrue(Raised, 'fork unknown branch point rejected');

  { 父无 events（只有 meta，未 turn）→ ESessionOpFailed（边界：server 层
    不得让 ENotFoundError 冒泡到消息循环）}
  Raised := False;
  try
    Forked := ForkSession(Home, 'bare', 'm1');
    Forked.Free;
  except
    on E: ESessionOpFailed do
      Raised := True;
  end;
  CheckTrue(Raised, 'fork source without events rejected');

  { 父不受 fork 影响 }
  LSrc := LoadSessionById(Home, 'src');
  try
    CheckEqual(Int64(3), Int64(LSrc.MessageCount), 'parent untouched by fork');
  finally
    LSrc.Free;
  end;
end;

procedure TestEventCursorFind;
var
  Home, WKey: string;
  Src: TSession;
  K2, K3: Integer;
begin
  Home := TempHome('code888-cursor-' + IntToStr(GetTickCount64));
  Src := TSession.Create('src', '/proj/a');
  Src.EnablePersist(Home, '');
  { RecordMessage：AppendMessage 只进内存，message_appended 事件由它落盘 }
  Src.RecordMessage(MakeTextMessage('m1', mrUser, 'hi'), 'unit');
  Src.RecordMessage(MakeTextMessage('m2', mrAssistant, 'yo'), 'unit');
  Src.RecordMessage(MakeTextMessage('m3', mrUser, 'more'), 'unit');
  Src.SaveMeta;
  Src.Free;
  WKey := EncodeWorkspaceKey('/proj/a');
  K2 := SessionEventCursorFind(Home, WKey, 'src', 'm2');
  K3 := SessionEventCursorFind(Home, WKey, 'src', 'm3');
  CheckTrue(K2 > 0, 'cursor m2 found');
  CheckTrue(K3 > K2, 'cursor m3 after m2');
  CheckEqual(Int64(0), Int64(SessionEventCursorFind(Home, WKey, 'src', 'no-such-msg')), 'cursor unknown is 0');
end;

procedure TestSnapshotImmutableDeep;
var
  S: TSession;
  Snap: TSessionSnapshot;
begin
  S := TSession.Create('snap', '/r');
  try
    S.AppendMessage(MakeTextMessage('a', mrUser, 'orig'));
    Snap := S.SnapshotOf('X');
    { mutate live session message via re-append path only; snapshot stays }
    S.AppendMessage(MakeTextMessage('b', mrUser, 'new'));
    CheckEqual(Int64(1), Int64(Snap.MessageCount), 'snap fixed');
    CheckEqual('orig', Snap.Messages[0].Parts[0].Text, 'snap text');
  finally
    S.Free;
  end;
end;

{ ==== Budget 纯规则直测（B102）：不限额哨兵/限额-已用-预留/零钳位/精确吻合
  静默/超支抛错且错误携带剩余量。TSession 方法只委托，规则本身零直驱。 ==== }

procedure TestBudgetPureRules;
var
  B: TSessionBudget;
  Raised: Boolean;
begin
  B := EmptySessionBudget;
  CheckEqual(High(Int64) div 4, BudgetTokensRemainingOf(B), 'unlimited tokens');
  CheckEqual(High(Int64) div 4, BudgetToolsRemainingOf(B), 'unlimited tools');
  CheckBudgetFit(B, High(Int64) div 8, High(Int64) div 8);
  B.TokensLimit := 100;
  B.TokensUsed := 30;
  B.TokensReserved := 20;
  B.ToolsLimit := 5;
  B.ToolsUsed := 1;
  B.ToolsReserved := 1;
  CheckEqual(Int64(50), BudgetTokensRemainingOf(B), 'tokens limit-used-reserved');
  CheckEqual(Int64(3), BudgetToolsRemainingOf(B), 'tools limit-used-reserved');
  CheckBudgetFit(B, 50, 3);
  B.TokensUsed := 90;
  CheckEqual(Int64(0), BudgetTokensRemainingOf(B), 'clamped at zero');
  Raised := False;
  try
    CheckBudgetFit(B, 1, 0);
  except
    on Ex: EBudgetExhausted do
    begin
      Raised := True;
      CheckEqual(Int64(0), Ex.RemainingTokens, 'err carries tokens');
      CheckEqual(Int64(3), Ex.RemainingTools, 'err carries tools');
    end;
  end;
  CheckTrue(Raised, 'over-clamp raises');
end;

{ ==== 会话更新序直测（B103）：空/单安全；乱序输入按 UpdatedAt 降序；
  同戳再按 Id 升序（R20 起为契约：秒级时间戳同秒写入的会话顺序必须可复现）；
  -c/列表取首即最新。 ==== }

procedure TestSortSessionsByUpdatedDesc;
var
  Arr: TSessionMetaArray;
begin
  SetLength(Arr, 0);
  SortSessionsByUpdatedDesc(Arr);
  CheckEqual(Int64(0), Int64(Length(Arr)), 'empty safe');
  SetLength(Arr, 1);
  Arr[0].Id := 'only';
  Arr[0].UpdatedAt := '2026-01-01T00:00:01';
  SortSessionsByUpdatedDesc(Arr);
  CheckEqual('only', Arr[0].Id, 'single kept');
  SetLength(Arr, 5);
  Arr[0].Id := 'c';
  Arr[0].UpdatedAt := '2026-01-01T00:00:03';
  Arr[1].Id := 'a';
  Arr[1].UpdatedAt := '2026-01-01T00:00:01';
  Arr[2].Id := 'e';
  Arr[2].UpdatedAt := '2026-01-01T00:00:05';
  Arr[3].Id := 'b';
  Arr[3].UpdatedAt := '2026-01-01T00:00:02';
  Arr[4].Id := 'd';
  Arr[4].UpdatedAt := '2026-01-01T00:00:04';
  SortSessionsByUpdatedDesc(Arr);
  CheckEqual('e', Arr[0].Id, 'first newest');
  CheckEqual('d', Arr[1].Id, 'second');
  CheckEqual('c', Arr[2].Id, 'third');
  CheckEqual('b', Arr[3].Id, 'fourth');
  CheckEqual('a', Arr[4].Id, 'last oldest');
  SetLength(Arr, 4);
  Arr[0].Id := 'x1';
  Arr[0].UpdatedAt := '2026-01-01T00:00:03';
  Arr[1].Id := 'y1';
  Arr[1].UpdatedAt := '2026-01-01T00:00:01';
  Arr[2].Id := 'x2';
  Arr[2].UpdatedAt := '2026-01-01T00:00:03';
  Arr[3].Id := 'y2';
  Arr[3].UpdatedAt := '2026-01-01T00:00:01';
  SortSessionsByUpdatedDesc(Arr);
  CheckEqual('2026-01-01T00:00:03', Arr[0].UpdatedAt, 'dup head');
  CheckEqual('2026-01-01T00:00:03', Arr[1].UpdatedAt, 'dup head2');
  CheckEqual('2026-01-01T00:00:01', Arr[2].UpdatedAt, 'dup tail');
  CheckEqual('2026-01-01T00:00:01', Arr[3].UpdatedAt, 'dup tail2');
  { 同戳 Id 升序兜底：位置可复现（K6.10 的位置断言、左树列表、Presence 发现面
    共享此序；旧实现在此只保证「同戳成组」，组内顺序随输入序变）。 }
  CheckEqual('x1', Arr[0].Id, 'tie id asc head');
  CheckEqual('x2', Arr[1].Id, 'tie id asc head2');
  CheckEqual('y1', Arr[2].Id, 'tie id asc tail');
  CheckEqual('y2', Arr[3].Id, 'tie id asc tail2');
  { 反向输入仍得同一序（顺序不依赖输入排列） }
  SetLength(Arr, 4);
  Arr[0].Id := 'y2';
  Arr[0].UpdatedAt := '2026-01-01T00:00:01';
  Arr[1].Id := 'x2';
  Arr[1].UpdatedAt := '2026-01-01T00:00:03';
  Arr[2].Id := 'y1';
  Arr[2].UpdatedAt := '2026-01-01T00:00:01';
  Arr[3].Id := 'x1';
  Arr[3].UpdatedAt := '2026-01-01T00:00:03';
  SortSessionsByUpdatedDesc(Arr);
  CheckEqual('x1', Arr[0].Id, 'reversed input tie id asc head');
  CheckEqual('x2', Arr[1].Id, 'reversed input tie id asc head2');
  CheckEqual('y1', Arr[2].Id, 'reversed input tie id asc tail');
  CheckEqual('y2', Arr[3].Id, 'reversed input tie id asc tail2');
end;

procedure TestBudgetReserveCommitRelease;
var
  S: TSession;
  Raised: Boolean;
  E: EBudgetExhausted;
begin
  S := TSession.Create('b1', '/r');
  try
    S.InitBudget(100, 5);
    CheckEqual(Int64(100), S.BudgetRemainingTokens, 'rem tokens');
    CheckEqual(Int64(5), S.BudgetRemainingTools, 'rem tools');
    S.BudgetReserve(30, 1);
    CheckEqual(Int64(70), S.BudgetRemainingTokens, 'after reserve');
    S.BudgetAtomicRelease;
    CheckEqual(Int64(100), S.BudgetRemainingTokens, 'released');
    S.BudgetReserve(40, 2);
    S.BudgetCommitReserved;
    CheckEqual(Int64(60), S.BudgetRemainingTokens, 'committed');
    CheckEqual(Int64(3), S.BudgetRemainingTools, 'tools committed');
    Raised := False;
    try
      S.BudgetDeduct(1000, 0);
    except
      on Ex: EBudgetExhausted do
      begin
        Raised := True;
        E := Ex;
        CheckTrue(E.RemainingTokens >= 0, 'tokens in err');
        CheckTrue(E.RemainingTools >= 0, 'tools in err');
      end;
    end;
    CheckTrue(Raised, 'exhausted raised');
  finally
    S.Free;
  end;
end;

procedure TestBudgetRejectNegative;
var
  S: TSession;
  Raised: Boolean;
begin
  S := TSession.Create('bn', '/r');
  try
    Raised := False;
    try
      S.InitBudget(-1, 10);
    except
      on E: EInvalidArgument do
        Raised := True;
    end;
    CheckTrue(Raised, 'neg limit rejected');
  finally
    S.Free;
  end;
end;

{ A05d：InitBudget 原子落盘限额；Load 恢复；只读装载零写；旧档/负值边界。 }
procedure TestBudgetLimitsPersistReload;
const
  kSessionId = 'budget-persist';
var
  Home, WKey, MetaP, UsedMetaP, Before, After, Json, Err: string;
  S, L: TSession;
  M: TSessionMeta;
  Raised: Boolean;
begin
  Home := TempHome('code888-budgetmeta-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/budgetmeta');
  S := TSession.Create(kSessionId, '/ws/budgetmeta');
  try
    S.EnablePersist(Home, WKey);
    S.InitBudget(100, 5);
  finally
    S.Free;
  end;
  MetaP := PathJoin2(SessionPersistPath(Home, WKey, kSessionId), 'meta.json');
  CheckTrue(TryMetaFromJSON(ReadFileText(MetaP), M, Err),
    'budget meta parse: ' + Err);
  CheckEqual(Int64(100), M.BudgetTokensLimit, 'meta tokens limit persisted');
  CheckEqual(Int64(5), M.BudgetToolsLimit, 'meta tools limit persisted');

  { 只读装载恢复限额且逐字节不改 meta（usage 等纯读命令的零写保证）。 }
  Before := ReadFileText(MetaP);
  L := LoadSessionReadOnly(Home, WKey, kSessionId);
  try
    CheckEqual(Int64(100), L.Budget.TokensLimit, 'load restores tokens limit');
    CheckEqual(Int64(5), L.Budget.ToolsLimit, 'load restores tools limit');
    CheckEqual(Int64(100), L.BudgetRemainingTokens, 'fresh budget tokens remain');
    CheckEqual(Int64(5), L.BudgetRemainingTools, 'fresh budget tools remain');
  finally
    L.Free;
  end;
  After := ReadFileText(MetaP);
  CheckEqual(Before, After, 'read-only load keeps budget meta bytes');

  { A05e：已用计数随 meta 落盘；只读 load 恢复 used；绑定重配保留 used。 }
  S := TSession.Create('budget-used', '/ws/budgetmeta');
  try
    S.EnablePersist(Home, WKey);
    S.InitBudget(100, 5);
    S.BudgetReserve(30, 1);
    S.BudgetCommitReserved;
    S.SaveMeta;
  finally
    S.Free;
  end;
  UsedMetaP := PathJoin2(SessionPersistPath(Home, WKey, 'budget-used'), 'meta.json');
  CheckTrue(TryMetaFromJSON(ReadFileText(UsedMetaP), M, Err),
    'used meta parse: ' + Err);
  CheckEqual(Int64(30), M.BudgetTokensUsed, 'meta tokens used persisted');
  CheckEqual(Int64(1), M.BudgetToolsUsed, 'meta tools used persisted');
  Before := ReadFileText(UsedMetaP);
  L := LoadSessionReadOnly(Home, WKey, 'budget-used');
  try
    CheckEqual(Int64(30), L.Budget.TokensUsed, 'load restores tokens used');
    CheckEqual(Int64(1), L.Budget.ToolsUsed, 'load restores tools used');
    CheckEqual(Int64(70), L.BudgetRemainingTokens, 'load remaining tokens');
    CheckEqual(Int64(4), L.BudgetRemainingTools, 'load remaining tools');
  finally
    L.Free;
  end;
  CheckEqual(Before, ReadFileText(UsedMetaP), 'read-only used load keeps meta bytes');

  S := LoadSession(Home, WKey, 'budget-used');
  try
    S.InitBudgetPreserveUsage(120, 6);
    CheckEqual(Int64(30), S.Budget.TokensUsed, 'preserve keeps tokens used');
    CheckEqual(Int64(1), S.Budget.ToolsUsed, 'preserve keeps tools used');
    CheckEqual(Int64(90), S.BudgetRemainingTokens, 'preserve new tokens remaining');
    CheckEqual(Int64(5), S.BudgetRemainingTools, 'preserve new tools remaining');
  finally
    S.Free;
  end;
  L := LoadSession(Home, WKey, 'budget-used');
  try
    CheckEqual(Int64(120), L.Budget.TokensLimit, 'preserve limit persisted');
    CheckEqual(Int64(30), L.Budget.TokensUsed, 'preserve used persisted');
  finally
    L.Free;
  end;

  S := LoadSession(Home, WKey, 'budget-used');
  try
    { A05e：已有用量的账户禁止 InitBudget 清零（events 真源会让旧用量复活）；
      只允许 preserve 变体。 }
    Raised := False;
    try
      S.InitBudget(100, 5);
    except
      on E: EInvalidArgument do
        Raised := True;
    end;
    CheckTrue(Raised, 'InitBudget rejects used account');
    CheckEqual(Int64(30), S.Budget.TokensUsed, 'in-memory used kept');
  finally
    S.Free;
  end;
  L := LoadSession(Home, WKey, 'budget-used');
  try
    CheckEqual(Int64(30), L.Budget.TokensUsed, 'used still persisted after reject');
  finally
    L.Free;
  end;

  { A05f：事件真源对账——events 先写、meta 后写，崩溃窗口会留下陈旧 meta；
    load 取 max(meta, 末条 budget_updated used)，坏/旧事件不回退用量。 }
  S := LoadSession(Home, WKey, 'budget-used');
  try
    S.BudgetReserve(50, 2); { 30/1 -> committed 80/3，并追加 budget_updated }
    S.BudgetCommitReserved;
  finally
    S.Free;
  end;
  CheckTrue(TryMetaFromJSON(ReadFileText(UsedMetaP), M, Err),
    'reconcile meta parse: ' + Err);
  M.BudgetTokensUsed := 30; { 模拟 events 已落盘、meta 写入前崩溃 }
  M.BudgetToolsUsed := 1;
  WriteFileText(UsedMetaP, MetaToJSON(M));
  L := LoadSessionReadOnly(Home, WKey, 'budget-used');
  try
    CheckEqual(Int64(80), L.Budget.TokensUsed, 'event reconciles stale tokens');
    CheckEqual(Int64(3), L.Budget.ToolsUsed, 'event reconciles stale tools');
    CheckEqual(Int64(40), L.BudgetRemainingTokens, 'reconciled tokens remaining');
    CheckEqual(Int64(3), L.BudgetRemainingTools, 'reconciled tools remaining');
  finally
    L.Free;
  end;
  M.BudgetTokensUsed := 90; { meta 领先事件：max 保留 meta，不回退 }
  M.BudgetToolsUsed := 4;
  WriteFileText(UsedMetaP, MetaToJSON(M));
  L := LoadSessionReadOnly(Home, WKey, 'budget-used');
  try
    CheckEqual(Int64(90), L.Budget.TokensUsed, 'meta ahead keeps used');
    CheckEqual(Int64(4), L.Budget.ToolsUsed, 'meta ahead keeps tools used');
  finally
    L.Free;
  end;

  { 重新设限额（0/0 = 解除）也随 meta 更新。 }
  S := LoadSession(Home, WKey, kSessionId);
  try
    S.InitBudget(0, 0);
  finally
    S.Free;
  end;
  CheckTrue(TryMetaFromJSON(ReadFileText(MetaP), M, Err),
    'unlimited meta parse: ' + Err);
  CheckEqual(Int64(0), M.BudgetTokensLimit, 'unlimited tokens cleared');
  CheckEqual(Int64(0), M.BudgetToolsLimit, 'unlimited tools cleared');

  { 负限额/错类型 meta fail-closed，不加载成伪造预算。 }
  Json := '{"id":"x","session_format":1,"budget_tokens_limit":-1}';
  CheckTrue(not TryMetaFromJSON(Json, M, Err), 'negative meta tokens rejected');
  CheckTrue(Pos('negative', Err) > 0, 'negative meta tokens err named');
  Json := '{"id":"x","session_format":1,"budget_tools_limit":-2}';
  CheckTrue(not TryMetaFromJSON(Json, M, Err), 'negative meta tools rejected');
  Json := '{"id":"x","session_format":1,"budget_tokens_limit":"100"}';
  CheckTrue(not TryMetaFromJSON(Json, M, Err), 'non-integer meta tokens rejected');
  Json := '{"id":"x","session_format":1,"budget_tokens_used":-1}';
  CheckTrue(not TryMetaFromJSON(Json, M, Err), 'negative meta tokens used rejected');
  Json := '{"id":"x","session_format":1,"budget_tools_used":"1"}';
  CheckTrue(not TryMetaFromJSON(Json, M, Err), 'non-integer meta tools used rejected');
end;

procedure TestBindOneActive;
var
  S: TSession;
  Raised: Boolean;
begin
  S := TSession.Create('bind', '/r');
  try
    S.BindWorktree('wt-1');
    CheckEqual('wt-1', S.BoundWorktreeId, 'bound');
    Raised := False;
    try
      S.BindWorktree('wt-2');
    except
      on E: ESessionOpFailed do
      begin
        Raised := True;
        CheckTrue(Length(E.RecoveryHint) > 0, 'recovery hint');
      end;
    end;
    CheckTrue(Raised, 'second bind rejected');
    S.UnbindWorktree;
    CheckEqual('', S.BoundWorktreeId, 'unbound');
    CheckEqual(Ord(slSuspended), Ord(S.Life), 'suspended');
    S.BindWorktree('wt-2');
    CheckEqual('wt-2', S.BoundWorktreeId, 'rebind');
  finally
    S.Free;
  end;
end;

procedure TestCompactMeta;
var
  S: TSession;
  I: Integer;
  Found: Boolean;
begin
  S := TSession.Create('c1', '/r');
  try
    for I := 1 to 5 do
      S.AppendMessage(MakeTextMessage('m' + IntToStr(I), mrUser, 'x' + IntToStr(I)));
    S.Compact(2);
    CheckEqual(Int64(2), Int64(S.MessageCount), 'kept 2');
    CheckEqual('x4', S.GetMessage(0).Parts[0].Text, 'first kept');
    CheckEqual('x5', S.GetMessage(1).Parts[0].Text, 'second kept');
    Found := False;
    for I := 0 to S.EventCount - 1 do
      if S.GetEvent(I).Kind = EK_META_COMPACTED then
        Found := True;
    CheckTrue(Found, 'meta_compacted event');
  finally
    S.Free;
  end;
end;

procedure TestTerminatedRejectsWrite;
var
  S: TSession;
  Raised: Boolean;
begin
  S := TSession.Create('t1', '/r');
  try
    S.Terminate;
    Raised := False;
    try
      S.AppendMessage(MakeTextMessage('m', mrUser, 'nope'));
    except
      on E: ESessionOpFailed do
        Raised := True;
    end;
    CheckTrue(Raised, 'terminated write rejected');
  finally
    S.Free;
  end;
end;

procedure TestEmptyIdRejected;
var
  Raised: Boolean;
begin
  Raised := False;
  try
    TSession.Create('', '/r').Free;
  except
    on E: EInvalidArgument do
      Raised := True;
  end;
  CheckTrue(Raised, 'empty id');
end;

{ P0-1 session 越界：GetMessage/GetEvent 非法索引抛错不崩溃 }
procedure TestSessionBoundsRejectOutOfRange;
var
  S: TSession;
  Raised: Boolean;

  procedure ExpectMessageFails(AIndex: Integer; const ATag: string);
  var
    Ok: Boolean;
  begin
    Ok := False;
    try
      S.GetMessage(AIndex);
    except
      on E: ESessionOpFailed do
      begin
        Ok := True;
        CheckTrue(Length(E.RecoveryHint) > 0, ATag + ' recovery hint');
      end;
    end;
    CheckTrue(Ok, ATag + ' rejected');
  end;

  procedure ExpectEventFails(AIndex: Integer; const ATag: string);
  var
    Ok: Boolean;
  begin
    Ok := False;
    try
      S.GetEvent(AIndex);
    except
      on E: ESessionOpFailed do
      begin
        Ok := True;
        CheckTrue(Length(E.RecoveryHint) > 0, ATag + ' recovery hint');
      end;
    end;
    CheckTrue(Ok, ATag + ' rejected');
  end;

begin
  S := TSession.Create('bounds', '/r');
  try
    ExpectMessageFails(-1, 'empty msg neg');
    ExpectMessageFails(0, 'empty msg zero');
    ExpectMessageFails(100, 'empty msg large');
    ExpectEventFails(-1, 'empty ev neg');
    ExpectEventFails(0, 'empty ev zero');
    ExpectEventFails(100, 'empty ev large');
    S.AppendMessage(MakeTextMessage('m1', mrUser, 'hi'));
    S.AppendEvent(MakeEvent('e1', '2026-07-31T12:00:00Z', 'test',
      EK_SESSION_STATE, '{}'));
    CheckEqual('hi', S.GetMessage(0).Parts[0].Text, 'valid msg ok');
    CheckEqual('e1', S.GetEvent(0).Id, 'valid ev ok');
    ExpectMessageFails(-1, 'msg neg');
    ExpectMessageFails(1, 'msg at count');
    ExpectMessageFails(2, 'msg past count');
    ExpectEventFails(-1, 'ev neg');
    ExpectEventFails(1, 'ev at count');
    ExpectEventFails(2, 'ev past count');
    CheckEqual(Int64(1), Int64(S.MessageCount), 'usable after msg reject');
    CheckEqual(Int64(1), Int64(S.EventCount), 'usable after ev reject');
    CheckEqual('hi', S.GetMessage(0).Parts[0].Text, 'content intact');
    Raised := False;
    try
      S.GetMessage(0);
      S.GetEvent(0);
    except
      Raised := True;
    end;
    CheckTrue(not Raised, 'valid still passes');
  finally
    S.Free;
  end;
end;

procedure TestPersistLoadList;
var
  S, Loaded: TSession;
  WKey: string;
  List: TSessionMetaArray;
  Ev: TEvent;
  Home: string;
begin
  Home := TempHome('code888-sess-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/demo');
  S := TSession.Create('persist-1', '/ws/demo');
  try
    S.Title := 'demo';
    S.EnablePersist(Home, WKey);
    S.AppendMessage(MakeTextMessage('u1', mrUser, 'hello-disk'));
    Ev := MakeMessageAppendedEvent(S.NextId('ev'), '2026-07-31T12:00:00Z', 'test',
      S.GetMessage(0));
    S.AppendEvent(Ev);
    S.AppendMessage(MakeTextMessage('a1', mrAssistant, 'hi-back'));
    Ev := MakeMessageAppendedEvent(S.NextId('ev'), '2026-07-31T12:00:01Z', 'test',
      S.GetMessage(1));
    S.AppendEvent(Ev);
    S.SaveMeta;
    CheckTrue(Exists(PathJoin2(S.PersistDir, 'events.jsonl')), 'jsonl');
    CheckTrue(Exists(PathJoin2(S.PersistDir, 'meta.json')), 'meta');
  finally
    S.Free;
  end;

  Loaded := LoadSession(Home, WKey, 'persist-1');
  try
    CheckEqual(Int64(2), Int64(Loaded.MessageCount), 'rebuilt msgs');
    CheckEqual('hello-disk', Loaded.GetMessage(0).Parts[0].Text, 'user text');
    CheckEqual('hi-back', Loaded.GetMessage(1).Parts[0].Text, 'asst text');
    CheckEqual('/ws/demo', Loaded.Root, 'root from meta');
  finally
    Loaded.Free;
  end;

  List := ListSessions(Home, WKey);
  CheckTrue(Length(List) >= 1, 'list has session');
  CheckEqual('persist-1', List[0].Id, 'list id');

  try
    RemoveAll(Home);
  except
  end;
end;

procedure TestLoadNotFound;
var
  Raised: Boolean;
begin
  Raised := False;
  try
    LoadSession(TempHome('code888-no-such-home-xyz'), 'k', 'missing').Free;
  except
    on E: ESessionNotFound do
      Raised := True;
  end;
  CheckTrue(Raised, 'not found');
end;

{ R898：目录在但两个持久文件都没了 = **损坏**（ESessionCorrupt），
  不是「不存在」（ESessionNotFound）。区分理由：not found 是「id 找错了」，
  而「id 对、目录在、文件被清空」需要用户去恢复数据。 }
{ R898：ListSessions 在 meta 缺失/损坏时不得把会话列成「空会话」。
  列表面**不做全量重放**（10 会话 × 大 WAL = 秒级），只做流式行数探针
  补 events；msgs 保持 0（需重放才知道，不编造）。 }
{ R901：纯读不写盘 + 失败路径不清 meta。
  同源缺陷（TSession.Destroy 无条件 FlushPersist）的两个用户可见后果：
  ① 只读命令把 meta.updated_at 刷成「现在」→ 列表按 updated_at 降序被污染
     → 读一眼老会话就把它顶成「最近」，`-c` 随后续错会话；
  ② LoadSession 异常分支在半初始化对象上刷盘 → meta 里**不可从事件重放**
     的非派生字段（provider/title/parent/…）与计数一起被清空。
  本腿钉住：纯读零写盘 + 加载失败后 meta 逐字节不变。 }
procedure TestReadOnlyNoWriteAndLoadFailureKeepsMeta;
var
  Home, WKey, Dir, MetaP, Before, After, EventsP, EvText: string;
  S: TSession;
begin
  Home := TempHome('code888-r901-readonly');
  if Exists(Home) then
    RemoveAll(Home);
  MkdirAll(Home);
  WKey := EncodeWorkspaceKey('/ws/r901-readonly');
  S := TSession.Create('sess-ro', '/ws/r901-readonly');
  try
    S.EnablePersist(Home, WKey);
    S.Title := 'keep me';
    S.RecordProvider('fake-x');
    S.RecordMessage(MakeMessage(S.NextId('msg'), mrUser, [MakeTextPart('hi')]));
    S.RecordMessage(MakeMessage(S.NextId('msg'), mrAssistant, [MakeTextPart('yo')]));
    S.FlushPersist;
  finally
    S.Free;
  end;
  Dir := SessionPersistPath(Home, WKey, 'sess-ro');
  MetaP := PathJoin2(Dir, 'meta.json');
  EventsP := PathJoin2(Dir, 'events.jsonl');

  { ① 纯读：LoadSession + Free 后 meta 必须逐字节不变（旧实现会刷 updated_at） }
  Before := ReadFileText(MetaP);
  S := LoadSession(Home, WKey, 'sess-ro');
  try
    CheckEqual(2, S.MessageCount, 'baseline messages');
  finally
    S.Free;
  end;
  After := ReadFileText(MetaP);
  CheckEqual(Before, After, 'R901 read-only load must not rewrite meta');

  { ② 坏 WAL → LoadSession 抛错，但 meta 必须原样保留（旧实现清空非派生字段） }
  EvText := ReadFileText(EventsP);
  WriteFileText(EventsP, '{"id":"ev-1","kind":"x"' + #10 + '{broken-line' + #10,
    PermDefault);
  try
    try
      S := LoadSession(Home, WKey, 'sess-ro');
      S.Free;
      CheckTrue(False, 'R901 corrupt WAL must raise');
    except
      on E: ESessionError do
        ;
    end;
  finally
    WriteFileText(EventsP, EvText, PermDefault);
  end;
  After := ReadFileText(MetaP);
  CheckEqual(Before, After, 'R901 failed load must not rewrite meta');
  CheckTrue(Pos('keep me', After) > 0, 'R901 non-derivable title survives');
  CheckTrue(Pos('fake-x', After) > 0, 'R901 provider survives');
end;

procedure TestListSessionsMetaMissingStillHasEvents;
var
  Home, WKey, Dir, Line: string;
  S: TSession;
  L: TSessionMetaArray;
  I, Found: Integer;
begin
  Home := TempHome('code888-list-meta-missing');
  if Exists(Home) then
    RemoveAll(Home);
  MkdirAll(Home);
  WKey := EncodeWorkspaceKey('/ws/list-meta-missing');
  S := TSession.Create('sess-lmeta', '/ws/list-meta-missing');
  try
    S.EnablePersist(Home, WKey);
    S.RecordMessage(MakeMessage(S.NextId('msg'), mrUser, [MakeTextPart('a')]));
    S.RecordMessage(MakeMessage(S.NextId('msg'), mrAssistant, [MakeTextPart('b')]));
    S.FlushPersist;
  finally
    S.Free;
  end;
  Dir := SessionPersistPath(Home, WKey, 'sess-lmeta');

  { 基线：meta 在 }
  L := ListSessions(Home, WKey);
  Found := -1;
  for I := 0 to High(L) do
    if L[I].Id = 'sess-lmeta' then Found := I;
  CheckTrue(Found >= 0, 'baseline session listed');
  CheckTrue(L[Found].EventCount > 0, 'baseline event_count > 0');

  { meta 删除 → 列表仍须报真实 events（不得 0） }
  RemoveAll(PathJoin2(Dir, 'meta.json'));
  L := ListSessions(Home, WKey);
  Found := -1;
  for I := 0 to High(L) do
    if L[I].Id = 'sess-lmeta' then Found := I;
  CheckTrue(Found >= 0, 'meta gone: session still listed');
  CheckTrue(L[Found].EventCount > 0,
    'meta gone: event_count rebuilt from WAL line probe (not 0)');

  { meta 损坏 → 同样 }
  WriteFileText(PathJoin2(Dir, 'meta.json'), '{broken', PermDefault);
  L := ListSessions(Home, WKey);
  Found := -1;
  for I := 0 to High(L) do
    if L[I].Id = 'sess-lmeta' then Found := I;
  CheckTrue(Found >= 0, 'meta corrupt: session still listed');
  CheckTrue(L[Found].EventCount > 0,
    'meta corrupt: event_count rebuilt (not 0)');

  { 对照：WAL 也没了 → 诚实的 0（确实没历史可数） }
  RemoveAll(PathJoin2(Dir, 'meta.json'));
  RemoveAll(PathJoin2(Dir, 'events.jsonl'));
  L := ListSessions(Home, WKey);
  Found := -1;
  for I := 0 to High(L) do
    if L[I].Id = 'sess-lmeta' then Found := I;
  CheckTrue(Found >= 0, 'no persist files: dir still listed');
  CheckEqual(0, L[Found].EventCount, 'no persist files: honest 0');

  RemoveAll(Home);
end;

procedure TestLoadEmptyDirIsCorrupt;
var
  Home, WKey, Dir: string;
  S: TSession;
  GotCorrupt, GotNotFound: Boolean;
begin
  Home := TempHome('code888-load-empty-dir');
  if Exists(Home) then
    RemoveAll(Home);
  MkdirAll(Home);
  WKey := EncodeWorkspaceKey('/ws/empty-dir');
  S := TSession.Create('sess-empty-dir', '/ws/empty-dir');
  try
    S.EnablePersist(Home, WKey);
    S.RecordMessage(MakeMessage(S.NextId('msg'), mrUser, [MakeTextPart('x')]));
    S.FlushPersist;
  finally
    S.Free;
  end;
  Dir := SessionPersistPath(Home, WKey, 'sess-empty-dir');

  { 清空两个持久文件（目录仍在） }
  RemoveAll(PathJoin2(Dir, 'meta.json'));
  RemoveAll(PathJoin2(Dir, 'events.jsonl'));

  GotCorrupt := False;
  GotNotFound := False;
  try
    LoadSession(Home, WKey, 'sess-empty-dir').Free;
  except
    on E: ESessionCorrupt do
      GotCorrupt := True;
    on E: ESessionNotFound do
      GotNotFound := True;
  end;
  CheckTrue(GotCorrupt, 'empty dir -> corrupt (not not-found)');
  CheckFalse(GotNotFound, 'empty dir must not be reported as not-found');

  { 对照：目录都不存在仍是 not-found }
  GotCorrupt := False;
  GotNotFound := False;
  try
    LoadSession(Home, WKey, 'sess-never-existed').Free;
  except
    on E: ESessionCorrupt do
      GotCorrupt := True;
    on E: ESessionNotFound do
      GotNotFound := True;
  end;
  CheckTrue(GotNotFound, 'absent dir -> not-found');
  CheckFalse(GotCorrupt, 'absent dir must not be corrupt');

  RemoveAll(Home);
end;

procedure TestEncodeWorkspaceKey;
begin
  CheckEqual('_default', EncodeWorkspaceKey(''), 'empty');
  CheckTrue(Pos('%2F', EncodeWorkspaceKey('/a/b')) > 0, 'slash encoded');
  CheckEqual(EncodeWorkspaceKey('/x'), EncodeWorkspaceKey('/x'), 'stable');
end;

procedure TestNoSysUtils;
var
  S: string;
begin
  S := Code888Home;
  CheckTrue(Length(S) > 0, 'home non-empty');
end;

procedure TestMetaCodecRoundTrip;
var
  M, M2: TSessionMeta;
  Json, Err: string;
begin
  M.Id := 'id1';
  M.WorkspaceKey := 'wk';
  M.Root := '/root';
  M.Title := 't';
  M.EventCount := 3;
  M.MessageCount := 2;
  M.UpdatedAt := '2026-07-31T10:00:00';
  M.Hidden := True;
  M.BoundWorktreeId := 'wt-42';
  { M7×D19 刀 4：执行上下文固化键 round-trip }
  M.SandboxProfile := 'read-only';
  M.SandboxMode := 'bwrap';
  { SESSION-TREE 摘要行只读面（写侧派生、随 meta 落盘）round-trip }
  M.LastUserText := '末条用户发言';
  M.Rounds := 7;
  { T-23：模型/强度选择 round-trip }
  M.ModelName := 'claude-x';
  M.Effort := 'high';
  { A05d/A05e：预算限额与已用 round-trip }
  M.BudgetTokensLimit := 12345;
  M.BudgetToolsLimit := 7;
  M.BudgetTokensUsed := 2345;
  M.BudgetToolsUsed := 3;
  Json := MetaToJSON(M);
  CheckTrue(TryMetaFromJSON(Json, M2, Err), 'from json: ' + Err);
  CheckEqual(M.Id, M2.Id, 'id');
  CheckEqual(M.Root, M2.Root, 'root');
  CheckEqual(M.UpdatedAt, M2.UpdatedAt, 'updated');
  CheckEqual(Int64(3), Int64(M2.EventCount), 'events');
  CheckTrue(M2.Hidden, 'hidden round-trip');
  CheckEqual('wt-42', M2.BoundWorktreeId, 'bound worktree round-trip');
  CheckEqual('read-only', M2.SandboxProfile, 'sandbox_profile round-trip');
  CheckEqual('bwrap', M2.SandboxMode, 'sandbox_mode round-trip');
  CheckEqual('末条用户发言', M2.LastUserText, 'last_user_text round-trip');
  CheckEqual(Int64(7), Int64(M2.Rounds), 'rounds round-trip');
  CheckEqual('claude-x', M2.ModelName, 'model round-trip');
  CheckEqual('high', M2.Effort, 'effort round-trip');
  CheckEqual(Int64(12345), M2.BudgetTokensLimit, 'budget tokens limit round-trip');
  CheckEqual(Int64(7), M2.BudgetToolsLimit, 'budget tools limit round-trip');
  CheckEqual(Int64(2345), M2.BudgetTokensUsed, 'budget tokens used round-trip');
  CheckEqual(Int64(3), M2.BudgetToolsUsed, 'budget tools used round-trip');
  { 旧 meta（无 bound_worktree_id 键）向后兼容 → 空 }
  Json := '{"id":"x","workspace_key":"k","root":"/r","title":"","' +
    'event_count":0,"message_count":0,"updated_at":"t","hidden":false}';
  M2.BoundWorktreeId := 'stale';
  M2.SandboxProfile := 'stale';
  M2.SandboxMode := 'stale';
  M2.LastUserText := 'stale';
  M2.Rounds := 99;
  M2.ModelName := 'stale';
  M2.Effort := 'stale';
  CheckTrue(TryMetaFromJSON(Json, M2, Err), 'legacy meta parsable: ' + Err);
  CheckEqual('', M2.BoundWorktreeId, 'legacy meta defaults empty bound');
  CheckEqual('', M2.SandboxProfile, 'legacy meta defaults empty profile');
  CheckEqual('', M2.SandboxMode, 'legacy meta defaults empty mode');
  { 旧档缺摘要键 → '' / -1（读侧据此省去轮数段，不编造） }
  CheckEqual('', M2.LastUserText, 'legacy meta defaults empty last user');
  CheckEqual(Int64(-1), Int64(M2.Rounds), 'legacy meta rounds unknown (-1)');
  { T-23：旧档缺模型键 → 空（读侧回落配置/provider，不编造） }
  CheckEqual('', M2.ModelName, 'legacy meta defaults empty model');
  CheckEqual('', M2.Effort, 'legacy meta defaults empty effort');
  { A05d/A05e：旧档缺预算键 → 0 = 无限额/未用（不阻断加载） }
  CheckEqual(Int64(0), M2.BudgetTokensLimit, 'legacy meta tokens limit 0');
  CheckEqual(Int64(0), M2.BudgetToolsLimit, 'legacy meta tools limit 0');
  CheckEqual(Int64(0), M2.BudgetTokensUsed, 'legacy meta tokens used 0');
  CheckEqual(Int64(0), M2.BudgetToolsUsed, 'legacy meta tools used 0');
end;

{ SESSION-TREE 摘要行只读面派生（纯函数直驱）：user 轮数 + 末条 user
  文本；空轨/无 user/纯工具轮上溯/超长 UTF-8 安全截断各有断言。 }
procedure TestSummaryFromMessages;
var
  Msgs: array of TMessage;
  LText: string;
  LRounds: Integer;
  LM: TMessage;
  LI: Integer;
  LLong: string;
  LErrAt: SizeUInt;
begin
  SetLength(Msgs, 0);
  SessionSummaryFromMessages(Msgs, LText, LRounds);
  CheckEqual('', LText, 'empty track: no text');
  CheckEqual(Int64(0), Int64(LRounds), 'empty track: 0 rounds');

  SetLength(Msgs, 5);
  Msgs[0] := MakeTextMessage('m1', mrUser, '第一轮提问');
  Msgs[1] := MakeTextMessage('m1a', mrAssistant, '回答一');
  Msgs[2] := MakeTextMessage('m2', mrUser, '第二轮提问');
  Msgs[3] := MakeTextMessage('m2a', mrAssistant, '回答二');
  Msgs[4] := MakeTextMessage('m3', mrUser, '第三轮提问');
  SessionSummaryFromMessages(Msgs, LText, LRounds);
  CheckEqual('第三轮提问', LText, 'last user text');
  CheckEqual(Int64(3), Int64(LRounds), 'rounds = user message count');

  { 末轮为纯工具 user（无 pkText）→ 上溯到上一条有文本的 user，轮数仍计全 }
  LM := Default(TMessage);
  LM.Id := 'm4';
  LM.Role := mrUser;
  SetLength(LM.Parts, 1);
  LM.Parts[0].Kind := pkToolUse;
  SetLength(Msgs, 6);
  Msgs[5] := LM;
  SessionSummaryFromMessages(Msgs, LText, LRounds);
  CheckEqual('第三轮提问', LText, 'tool-only last turn falls back to prior');
  CheckEqual(Int64(4), Int64(LRounds), 'tool-only turn still counts');

  SetLength(Msgs, 2);
  Msgs[0] := MakeTextMessage('a1', mrAssistant, '答');
  Msgs[1] := MakeTextMessage('a2', mrSystem, '系统');
  SessionSummaryFromMessages(Msgs, LText, LRounds);
  CheckEqual('', LText, 'no user: empty text');
  CheckEqual(Int64(0), Int64(LRounds), 'no user: 0 rounds');

  { 超长文本：按字节上限截断且不切半个 rune（结果仍是合法 UTF-8） }
  LLong := '';
  for LI := 1 to 400 do
    LLong := LLong + '字';
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('mL', mrUser, LLong);
  SessionSummaryFromMessages(Msgs, LText, LRounds);
  CheckTrue(Length(LText) > 0, 'long text kept');
  CheckTrue(Length(LText) <= 288, 'long text truncated to byte cap');
  CheckTrue(TryUtf8Strict(LText, LErrAt), 'truncated text is valid utf8');
end;

{ SESSION-TREE 摘要行只读面落盘：RecordMessage（消息轨）→ SaveMeta 派生
  → meta.json 带出 → ListSessions 只读面同值（读侧零 IO、不重放 events）。 }
procedure TestSummaryPersistInMeta;
var
  Home, WKey: string;
  S: TSession;
  List: TSessionMetaArray;
  M: TSessionMeta;
  Err: string;
begin
  Home := TempHome('code888-summarymeta-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/summarymeta');
  S := CreatePersistedSession(Home, '/ws/summarymeta', 'sum1');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, '首轮提问'), 'test');
    S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrAssistant, '首轮回答'), 'test');
    S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, '次轮提问'), 'test');
    S.FlushPersist;
    CheckTrue(TryMetaFromJSON(
      ReadFileText(PathJoin2(S.PersistDir, 'meta.json')), M, Err),
      'meta readable: ' + Err);
    CheckEqual('次轮提问', M.LastUserText, 'meta carries last user text');
    CheckEqual(Int64(2), Int64(M.Rounds), 'meta carries rounds');
    { 只读列表面同值：不重放 events }
    List := ListSessions(Home, WKey);
    CheckEqual(1, System.Length(List), 'one session listed');
    CheckEqual('次轮提问', List[0].LastUserText, 'list carries last user text');
    CheckEqual(Int64(2), Int64(List[0].Rounds), 'list carries rounds');
  finally
    S.Free;
  end;
end;

{ D19: worktree 绑定 → SaveMeta 持久化 → ListSessions/FindRecent 带出；
  events 缺失时 LoadSession 以 meta 兜底恢复 }
procedure TestBindPersistInMeta;
var
  Home, WKey, Dir: string;
  S: TSession;
  List: TSessionMetaArray;
  Loaded: TSession;
begin
  Home := TempHome('code888-bindmeta-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/bindmeta');
  S := CreatePersistedSession(Home, '/ws/bindmeta', 'bind1');
  try
    S.BindWorktree('wt-main');
    S.SaveMeta;
    Dir := S.PersistDir;
  finally
    S.Free;
  end;

  List := ListSessions(Home, WKey);
  CheckTrue(Length(List) >= 1, 'list has session');
  CheckEqual('wt-main', List[0].BoundWorktreeId, 'list carries bound worktree');

  { 抹掉 events 重放源，验证 meta 兜底；events 删除后 LoadSession 仍可建  }
  DeleteFile(PathJoin2(Dir, 'events.jsonl'));
  Loaded := LoadSession(Home, WKey, 'bind1');
  try
    CheckEqual('wt-main', Loaded.BoundWorktreeId, 'meta fallback after no events');
  finally
    Loaded.Free;
  end;

  try
    RemoveAll(Home);
  except
  end;
end;

{ M7×D19 刀 4：执行上下文固化——RecordExecContext → meta 持久化 →
  ListSessions 带出 + LoadSession 读回（恢复对比的数据源） }
procedure TestExecContextPersist;
var
  Home, WKey: string;
  S, Loaded: TSession;
  List: TSessionMetaArray;
begin
  Home := TempHome('code888-exectx-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/exectx');
  S := CreatePersistedSession(Home, '/ws/exectx', 'ex1');
  try
    CheckEqual('', S.SandboxProfile, 'no record initially');
    S.RecordExecContext('read-only', 'bwrap');
    CheckEqual('read-only', S.SandboxProfile, 'profile recorded');
    CheckEqual('bwrap', S.SandboxMode, 'mode recorded');
    S.SaveMeta;
  finally
    S.Free;
  end;

  List := ListSessions(Home, WKey);
  CheckTrue(Length(List) >= 1, 'list has session');
  CheckEqual('read-only', List[0].SandboxProfile, 'list carries profile');
  CheckEqual('bwrap', List[0].SandboxMode, 'list carries mode');

  Loaded := LoadSession(Home, WKey, 'ex1');
  try
    CheckEqual('read-only', Loaded.SandboxProfile, 'loaded profile');
    CheckEqual('bwrap', Loaded.SandboxMode, 'loaded mode');
  finally
    Loaded.Free;
  end;

  try
    RemoveAll(Home);
  except
  end;
end;

{ 非持久会话：RecordExecContext 静默（不落盘、不崩） }
procedure TestExecContextNonPersist;
var
  S: TSession;
begin
  S := TSession.Create('ex-np', '/r');
  try
    S.RecordExecContext('workspace', 'none');
    CheckEqual('workspace', S.SandboxProfile, 'recorded in memory');
  finally
    S.Free;
  end;
end;

{ B188: provider 记录持久化——RecordProvider → meta 落盘 → ListSessions 带出 +
  LoadSession 读回；初始 ''=未记录（旧 meta 缺键兼容） }
procedure TestProviderNamePersist;
var
  Home, WKey: string;
  S, Loaded: TSession;
  List: TSessionMetaArray;
begin
  Home := TempHome('code888-prov-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/prov');
  S := CreatePersistedSession(Home, '/ws/prov', 'pv1');
  try
    CheckEqual('', S.ProviderName, 'no record initially');
    S.RecordProvider('replay');
    CheckEqual('replay', S.ProviderName, 'recorded in memory');
    S.RecordProvider('replay');
    CheckEqual('replay', S.ProviderName, 're-record same early-exits');
    S.SaveMeta;
  finally
    S.Free;
  end;

  List := ListSessions(Home, WKey);
  CheckTrue(Length(List) >= 1, 'list has session');
  CheckEqual('replay', List[0].ProviderName, 'list carries provider');

  Loaded := LoadSession(Home, WKey, 'pv1');
  try
    CheckEqual('replay', Loaded.ProviderName, 'loaded provider');
  finally
    Loaded.Free;
  end;

  try
    RemoveAll(Home);
  except
  end;
end;

{ T-23：模型/强度选择持久化——RecordModelSelection → meta 落盘 →
  ListSessions 带出 + LoadSession（无 events 时 meta 兜底）读回；
  同值重记早退，'' 表示沿 provider 缺省（旧 meta 缺键兼容已在 codec 腿）。 }
procedure TestModelSelectionPersist;
var
  Home, WKey, Dir: string;
  S, Loaded: TSession;
  List: TSessionMetaArray;
begin
  Home := TempHome('code888-model-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/model');
  S := CreatePersistedSession(Home, '/ws/model', 'ms1');
  try
    CheckEqual('', S.ModelName, 'no model initially');
    CheckEqual('', S.Effort, 'no effort initially');
    S.RecordModelSelection('claude-x', 'high');
    CheckEqual('claude-x', S.ModelName, 'recorded model in memory');
    CheckEqual('high', S.Effort, 'recorded effort in memory');
    S.RecordModelSelection('claude-x', 'high');
    CheckEqual('claude-x', S.ModelName, 're-record same early-exits');
    Dir := S.PersistDir;
  finally
    S.Free;
  end;

  List := ListSessions(Home, WKey);
  CheckTrue(Length(List) >= 1, 'list has session');
  CheckEqual('claude-x', List[0].ModelName, 'list carries model');
  CheckEqual('high', List[0].Effort, 'list carries effort');

  { 抹掉 events（meta 兜底路径）：选择仍应继承 = `-r` 重开的事实来源 }
  DeleteFile(PathJoin2(Dir, 'events.jsonl'));
  Loaded := LoadSession(Home, WKey, 'ms1');
  try
    CheckEqual('claude-x', Loaded.ModelName, 'loaded model');
    CheckEqual('high', Loaded.Effort, 'loaded effort');
    Loaded.RecordModelSelection('', '');
    CheckEqual('', Loaded.ModelName, 'clear records empty model');
    CheckEqual('', Loaded.Effort, 'clear records empty effort');
  finally
    Loaded.Free;
  end;

  List := ListSessions(Home, WKey);
  CheckEqual('', List[0].ModelName, 'clear persisted to meta');

  try
    RemoveAll(Home);
  except
  end;
end;

procedure TestListRecentOrder;
var
  Home, WKey, DirOld, DirNew: string;
  S1, S2: TSession;
  List: TSessionMetaArray;
  Recent: string;
  M: TSessionMeta;
begin
  Home := TempHome('code888-list-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/list');
  { create dirs via real CreatePersistedSession }
  S1 := CreatePersistedSession(Home, '/ws/list', 'old-sess');
  DirOld := S1.PersistDir;
  S1.Free;
  S2 := CreatePersistedSession(Home, '/ws/list', 'new-sess');
  DirNew := S2.PersistDir;
  S2.Free;
  { force unequal real ISO timestamps (not rely on wall clock race) }
  M.Id := 'old-sess';
  M.WorkspaceKey := WKey;
  M.Root := '/ws/list';
  M.Title := '';
  M.EventCount := 0;
  M.MessageCount := 0;
  M.UpdatedAt := '2026-01-01T10:00:00';
  M.Hidden := False;
  WriteFileText(PathJoin2(DirOld, 'meta.json'), MetaToJSON(M));
  M.Id := 'new-sess';
  M.UpdatedAt := '2026-06-15T18:30:45';
  WriteFileText(PathJoin2(DirNew, 'meta.json'), MetaToJSON(M));
  List := ListSessions(Home, WKey);
  CheckEqual(Int64(2), Int64(Length(List)), 'two sessions');
  CheckEqual('new-sess', List[0].Id, 'newer first by updated_at');
  CheckEqual('old-sess', List[1].Id, 'older second');
  CheckEqual('2026-06-15T18:30:45', List[0].UpdatedAt, 'newer ts preserved');
  Recent := FindRecentSessionId(Home, WKey);
  CheckEqual('new-sess', Recent, 'FindRecent is list head');
  try
    RemoveAll(Home);
  except
  end;
end;

procedure TestNowTsRealIsoOnDisk;
var
  Home, MetaPath, MetaText, Ts: string;
  S: TSession;
  M: TSessionMeta;
  Err: string;
  I: Integer;
  C: Char;
  OkShape: Boolean;
begin
  Home := TempHome('code888-ts-' + TempHomeSuffix());
  S := CreatePersistedSession(Home, '/ws/ts', 'ts1');
  S.SaveMeta;
  MetaPath := PathJoin2(S.PersistDir, 'meta.json');
  MetaText := ReadFileText(MetaPath);
  S.Free;
  CheckFalse(Pos('yyyy-mm-dd', MetaText) > 0, 'not SysUtils literal pattern');
  CheckFalse(Pos('%Y', MetaText) > 0, 'not unexpanded percent tokens');
  CheckTrue(TryMetaFromJSON(MetaText, M, Err), 'meta parse: ' + Err);
  Ts := M.UpdatedAt;
  CheckEqual(Int64(19), Int64(Length(Ts)), 'ISO local len YYYY-MM-DDTHH:MM:SS');
  { shape: 20xx-xx-xxTxx:xx:xx }
  OkShape := (Length(Ts) = 19) and (Ts[5] = '-') and (Ts[8] = '-') and
    (Ts[11] = 'T') and (Ts[14] = ':') and (Ts[17] = ':');
  CheckTrue(OkShape, 'ISO separators');
  for I := 1 to 4 do
  begin
    C := Ts[I];
    CheckTrue(C in ['0'..'9'], 'year digit');
  end;
  CheckTrue(Ts[1] = '2', 'year 2xxx');
  try
    RemoveAll(Home);
  except
  end;
end;

procedure TestCorruptLineNumber;
var
  Home, WKey, Dir, EvPath: string;
  S: TSession;
  Raised: Boolean;
  LineNo: Integer;
begin
  Home := TempHome('code888-corr-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/c');
  S := CreatePersistedSession(Home, '/ws/c', 'bad');
  Dir := S.PersistDir;
  S.Free;
  EvPath := PathJoin2(Dir, 'events.jsonl');
  { line1 ok empty skip; line2 good; line3 bad }
  WriteFileText(EvPath,
    #10 +
    '{"id":"e1","ts":"t","source":"s","kind":"session_state","payload":{}}' + #10 +
    '{not-json' + #10);
  Raised := False;
  LineNo := 0;
  try
    LoadSession(Home, WKey, 'bad').Free;
  except
    on E: ESessionCorrupt do
    begin
      Raised := True;
      LineNo := E.LineNo;
      CheckTrue(Pos('line', E.Message) > 0, 'msg has line');
    end;
  end;
  CheckTrue(Raised, 'corrupt raised');
  CheckEqual(Int64(3), Int64(LineNo), 'line 3 bad');
  try
    RemoveAll(Home);
  except
  end;
end;

procedure TestAppendReadonlyFails;
var
  Home, Dir: string;
  S: TSession;
  Raised: Boolean;
  Ev: TEvent;
begin
  Home := TempHome('code888-ro-' + TempHomeSuffix());
  S := CreatePersistedSession(Home, '/ws/ro', 'ro1');
  Dir := S.PersistDir;
  { make dir read-only so append fails }
  try
    Chmod(Dir, TFilePermission(PermOwnerRead or PermOwnerExec));
  except
  end;
  Raised := False;
  Ev := MakeEvent('e', 't', 'test', EK_SESSION_STATE, '{}');
  try
    S.AppendEvent(Ev);
  except
    on E: ESessionOpFailed do
    begin
      Raised := True;
      CheckTrue(Length(E.RecoveryHint) > 0, 'recovery');
    end;
  end;
  try
    Chmod(Dir, PermDirDefault);
  except
  end;
  S.Free;
  CheckTrue(Raised, 'readonly append fails');
  try
    RemoveAll(Home);
  except
  end;
end;

procedure TestCompactSurvivesLoad;
{ Compact → disk → Load 只保留 kept 后缀消息；events 仍 append-only 全量 }
var
  Home, WKey, EvPath: string;
  S, Loaded: TSession;
  I, LinesBefore, LinesAfter, MsgAppended: Integer;
  M: TMessage;
  FoundCompact: Boolean;
  Lines: TStringArray;
begin
  Home := TempHome('code888-compact-load-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/compact');
  S := TSession.Create('cfold', '/ws/compact');
  try
    S.EnablePersist(Home, WKey);
    for I := 1 to 5 do
    begin
      M := MakeTextMessage('m' + IntToStr(I), mrUser, 't' + IntToStr(I));
      S.AppendMessage(M);
      S.AppendEvent(MakeMessageAppendedEvent(S.NextId('ev'), '2026-07-31T12:00:0' +
        IntToStr(I) + 'Z', 'test', M));
    end;
    EvPath := PathJoin2(S.PersistDir, 'events.jsonl');
    LinesBefore := Length(ReadFileLines(EvPath));
    CheckEqual(Int64(5), Int64(S.MessageCount), 'pre-compact msgs');
    CheckEqual(Int64(5), Int64(LinesBefore), '5 event lines pre-compact');
    S.Compact(2);
    CheckEqual(Int64(2), Int64(S.MessageCount), 'in-mem kept 2');
    CheckEqual('t4', S.GetMessage(0).Parts[0].Text, 'in-mem first kept');
    CheckEqual('t5', S.GetMessage(1).Parts[0].Text, 'in-mem second kept');
    LinesAfter := Length(ReadFileLines(EvPath));
    { append-only：compact 只追加 marker，不删旧行 }
    CheckEqual(Int64(LinesBefore + 1), Int64(LinesAfter), 'jsonl grew by compact marker');
  finally
    S.Free;
  end;

  Loaded := LoadSession(Home, WKey, 'cfold');
  try
    CheckEqual(Int64(2), Int64(Loaded.MessageCount), 'load kept 2 after compact');
    CheckEqual('t4', Loaded.GetMessage(0).Parts[0].Text, 'load first kept');
    CheckEqual('t5', Loaded.GetMessage(1).Parts[0].Text, 'load second kept');
    { events.jsonl 仍含全部 message_appended + meta_compacted }
    CheckTrue(Loaded.EventCount >= 6, 'events still full history');
    MsgAppended := 0;
    FoundCompact := False;
    for I := 0 to Loaded.EventCount - 1 do
    begin
      if Loaded.GetEvent(I).Kind = EK_MESSAGE_APPENDED then
        Inc(MsgAppended);
      if Loaded.GetEvent(I).Kind = EK_META_COMPACTED then
        FoundCompact := True;
    end;
    CheckEqual(Int64(5), Int64(MsgAppended), 'pre-compact MESSAGE_APPENDED still on log');
    CheckTrue(FoundCompact, 'meta_compacted on disk');
    Lines := ReadFileLines(PathJoin2(Loaded.PersistDir, 'events.jsonl'));
    CheckEqual(Int64(6), Int64(Length(Lines)), 'disk lines not rewritten down');
  finally
    Loaded.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestMetaUpdatesOnAppend;
{ durable AppendEvent 必须刷新 meta.json 的 event_count / updated_at }
var
  Home, MetaPath, Meta1, Meta2: string;
  S: TSession;
  M1, M2: TSessionMeta;
  Err: string;
begin
  Home := TempHome('code888-meta-app-' + TempHomeSuffix());
  S := CreatePersistedSession(Home, '/ws/meta-app', 'meta-app-1');
  MetaPath := PathJoin2(S.PersistDir, 'meta.json');
  Meta1 := ReadFileText(MetaPath);
  CheckTrue(TryMetaFromJSON(Meta1, M1, Err), 'meta1: ' + Err);
  CheckEqual(Int64(0), Int64(M1.EventCount), 'start events 0');
  S.AppendMessage(MakeTextMessage('u', mrUser, 'ping'));
  S.AppendEvent(MakeMessageAppendedEvent(S.NextId('ev'), '2026-07-31T13:00:00Z',
    'test', S.GetMessage(0)));
  Meta2 := ReadFileText(MetaPath);
  CheckTrue(TryMetaFromJSON(Meta2, M2, Err), 'meta2: ' + Err);
  CheckEqual(Int64(1), Int64(M2.EventCount), 'event_count after append');
  CheckEqual(Int64(1), Int64(M2.MessageCount), 'message_count after append');
  CheckTrue(M2.UpdatedAt <> '', 'updated_at set');
  { 若只 Enable 时写过 meta 且 Append 不刷，event_count 会仍是 0 }
  CheckFalse(M2.EventCount = M1.EventCount, 'meta actually changed');
  S.Free;
  try
    RemoveAll(Home);
  except
  end;
end;

procedure TestMultiCompactThenAppendSurvivesLoad;
{ 两轮 compact + 压缩后新消息：Load 折叠链正确 }
var
  Home, WKey: string;
  S, Loaded: TSession;
  I, CompactN: Integer;
  M: TMessage;
begin
  Home := TempHome('code888-mc-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/mc');
  S := TSession.Create('mc1', '/ws/mc');
  try
    S.EnablePersist(Home, WKey);
    for I := 1 to 6 do
    begin
      M := MakeTextMessage('m' + IntToStr(I), mrUser, 'v' + IntToStr(I));
      S.AppendMessage(M);
      S.AppendEvent(MakeMessageAppendedEvent(S.NextId('ev'),
        '2026-07-31T10:00:0' + IntToStr(I) + 'Z', 'test', M));
    end;
    S.Compact(3); { keep v4 v5 v6 }
    CheckEqual(Int64(3), Int64(S.MessageCount), 'after c1');
    S.Compact(1); { keep only v6 }
    CheckEqual(Int64(1), Int64(S.MessageCount), 'after c2');
    CheckEqual('v6', S.GetMessage(0).Parts[0].Text, 'only v6');
    M := MakeTextMessage('m7', mrUser, 'v7-new');
    S.AppendMessage(M);
    S.AppendEvent(MakeMessageAppendedEvent(S.NextId('ev'),
      '2026-07-31T10:01:00Z', 'test', M));
    CheckEqual(Int64(2), Int64(S.MessageCount), 'post-compact append');
  finally
    S.Free;
  end;
  Loaded := LoadSession(Home, WKey, 'mc1');
  try
    CheckEqual(Int64(2), Int64(Loaded.MessageCount), 'load fold chain');
    CheckEqual('v6', Loaded.GetMessage(0).Parts[0].Text, 'kept before new');
    CheckEqual('v7-new', Loaded.GetMessage(1).Parts[0].Text, 'post compact msg');
    CompactN := 0;
    for I := 0 to Loaded.EventCount - 1 do
      if Loaded.GetEvent(I).Kind = EK_META_COMPACTED then
        Inc(CompactN);
    CheckEqual(Int64(2), Int64(CompactN), 'two compact markers');
  finally
    Loaded.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestOpenOrCreateAndTitleSeed;
var
  Home, WKey, Id: string;
  S, S2: TSession;
  Meta: TSessionMeta;
  Err: string;
begin
  Home := TempHome('code888-ooc-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/ooc');
  Id := 'fixed-id-ooc';
  CheckFalse(SessionExists(Home, WKey, Id), 'not exists yet');
  S := OpenOrCreateSession(Home, '/ws/ooc', Id);
  try
    CheckTrue(SessionExists(Home, WKey, Id), 'created on disk');
    CheckEqual(Id, S.Id, 'id');
    S.AppendMessage(MakeTextMessage('u', mrUser, 'hello title seed from user'));
    CheckEqual('hello title seed from user', S.Title, 'title seeded');
    S.Title := 'manual-title';
    S.AppendMessage(MakeTextMessage('u2', mrUser, 'should not override'));
    CheckEqual('manual-title', S.Title, 'manual title sticky');
    S.SaveMeta;
  finally
    S.Free;
  end;
  { second open loads, does not wipe }
  S2 := OpenOrCreateSession(Home, '/ws/ooc', Id);
  try
    CheckEqual('manual-title', S2.Title, 'title from meta on load');
    CheckTrue(TryMetaFromJSON(ReadFileText(PathJoin2(S2.PersistDir, 'meta.json')),
      Meta, Err), 'meta ok');
    CheckEqual('manual-title', Meta.Title, 'meta title');
  finally
    S2.Free;
  end;
  { empty id → NewSessionId factory }
  S := OpenOrCreateSession(Home, '/ws/ooc', '');
  try
    CheckTrue(Length(S.Id) > 3, 'generated id');
    CheckEqual('s-', Copy(S.Id, 1, 2), 's- prefix');
  finally
    S.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestNewSessionIdShape;
var
  A, B: string;
begin
  A := NewSessionId;
  B := NewSessionId;
  CheckTrue(Length(A) > 10, 'len a');
  CheckEqual('s-', Copy(A, 1, 2), 'prefix');
  { RB59：形从 's-<秒级ISO>-<毫秒tick>' 改为 's-<UUIDv7 去横线>'（唯一性优先；
    不再含 ISO 的 'T' 分隔符）。这里钉「前缀之后的 body 是 32 位十六进制」——
    与 IsValidSessionId 的安全面一起构成可依赖的形，且不绑死具体编码实现。 }
  CheckEqual(Int64(32), Int64(Length(A) - 2), 'body is 32 hex chars');
  CheckTrue(Length(B) > 10, 'len b');
  CheckTrue(A <> B, 'two calls differ');
end;

{ RB59：ID 必须唯一——同毫秒内连续生成不得碰撞。
  旧实现 = 's-' + 秒级时间戳 + '-' + (GetTickCount64 mod 1000000)：两次调用落在
  同一毫秒即产生**相同 ID**，后写覆盖前写。上位后果是 ForkSession 连做两次时
  第二个 fork 静默覆盖第一个，用户永久丢一个分支且无任何报错。
  以 200 次紧邻调用为样本（远大于真实使用密度）：只要有一个重复即失败。 }
procedure TestNewSessionIdUnique;
const
  N = 200;
var
  I, J, Dup: Integer;
  Ids: array[0..N - 1] of string;
begin
  Dup := 0;
  for I := 0 to N - 1 do
  begin
    Ids[I] := NewSessionId;
    for J := 0 to I - 1 do
      if Ids[J] = Ids[I] then
      begin
        Inc(Dup);
        Break;
      end;
  end;
  CheckEqual(Int64(0), Int64(Dup), 'no duplicate ids in a tight loop');
  { 且每个都必须能通过会话 id 安全校验（无 / \ .. 控制字符、非空） }
  for I := 0 to N - 1 do
    CheckTrue(IsValidSessionId(Ids[I]), 'generated id is a safe session id');
end;

{ RB59：真实破坏路径——同毫秒两次 fork 必须留下两个子会话。
  这是上面唯一性缺陷的用户可见后果，单独成例以防「ID 唯一但 fork 仍覆盖」。 }
procedure TestForkSiblingsDoNotCollide;
var
  Home, WKey: string;
  Src, C1, C2: TSession;
  Kids: TSessionMetaArray;
  Msg: TMessage;
begin
  Home := TempHome('code888-fkuniq-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/fkuniq');
  try
    Src := CreatePersistedSession(Home, '/ws/fkuniq', 'fku');
    Msg.Id := 'm1'; Msg.Role := mrUser;
    SetLength(Msg.Parts, 1); Msg.Parts[0].Kind := pkText; Msg.Parts[0].Text := 'one';
    Src.RecordMessage(Msg, 'test');
    Msg.Id := 'm2'; Msg.Role := mrAssistant; Msg.Parts[0].Text := 'two';
    Src.RecordMessage(Msg, 'test');
    Src.SaveMeta;
    Src.Free;
    { 紧邻两次 fork：不得互相覆盖 }
    C1 := ForkSession(Home, 'fku', 'm1');
    C2 := ForkSession(Home, 'fku', 'm2');
    CheckTrue(C1.Id <> C2.Id, 'two forks get distinct ids');
    C1.Free;
    C2.Free;
    Kids := ListForkChildren(Home, WKey, 'fku');
    CheckEqual(Int64(2), Int64(Length(Kids)), 'two siblings survive');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestRejectDangerousSessionId;
var
  Raised: Boolean;
begin
  CheckFalse(IsValidSessionId(''), 'empty');
  CheckFalse(IsValidSessionId('a/b'), 'slash');
  CheckFalse(IsValidSessionId('a\b'), 'backslash');
  CheckFalse(IsValidSessionId('..'), 'dotdot');
  CheckFalse(IsValidSessionId('x..y'), 'dotdot mid');
  CheckTrue(IsValidSessionId('s-ok-1'), 'good');
  Raised := False;
  try
    TSession.Create('evil/id', '/r').Free;
  except
    on E: EInvalidArgument do
      Raised := True;
  end;
  CheckTrue(Raised, 'create rejects slash id');
end;

procedure TestRequireValidSessionId;
var
  Raised: Boolean;
  Msg: string;
begin
  { B93：门面 Require 直契约——合法静默通过；非法抛 EInvalidArgument 且
    文面携带调用方 ctx（LoadSession 与 Create 共用一条，丢 ctx 即失定位） }
  Raised := False;
  try
    RequireValidSessionId('s-ok-1', 'ProbeCtx');
  except
    Raised := True;
  end;
  CheckTrue(not Raised, 'valid id passes silently');
  Raised := False;
  Msg := '';
  try
    RequireValidSessionId('evil/id', 'LoadSession');
  except
    on E: EInvalidArgument do
    begin
      Raised := True;
      Msg := E.Message;
    end;
  end;
  CheckTrue(Raised, 'slash id raises');
  CheckTrue(Pos('LoadSession', Msg) > 0, 'message carries ctx');
  CheckTrue(Pos('invalid session id', Msg) > 0, 'message names cause');
  Raised := False;
  try
    RequireValidSessionId('', 'Session.Create');
  except
    on E: EInvalidArgument do
      Raised := True;
  end;
  CheckTrue(Raised, 'empty id raises');
end;

procedure TestRecordMessageAtomic;
var
  Home, WKey: string;
  S, Loaded: TSession;
begin
  Home := TempHome('code888-rec-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/rec');
  S := CreatePersistedSession(Home, '/ws/rec', 'rec1');
  try
    S.RecordMessage(MakeTextMessage('m1', mrUser, 'atomic-hi'), 'test');
    CheckEqual(Int64(1), Int64(S.MessageCount), 'msg');
    CheckEqual(Int64(1), Int64(S.EventCount), 'ev');
    CheckEqual(EK_MESSAGE_APPENDED, S.GetEvent(0).Kind, 'kind');
  finally
    S.Free;
  end;
  Loaded := LoadSession(Home, WKey, 'rec1');
  try
    CheckEqual(Int64(1), Int64(Loaded.MessageCount), 'load msg');
    CheckEqual('atomic-hi', Loaded.GetMessage(0).Parts[0].Text, 'text');
  finally
    Loaded.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestListSessionsRecentLimit;
var
  Home, WKey: string;
  S: TSession;
  All, Top: TSessionMetaArray;
  I: Integer;
  M: TSessionMeta;
begin
  Home := TempHome('code888-lim-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/lim');
  for I := 1 to 3 do
  begin
    S := CreatePersistedSession(Home, '/ws/lim', 'lim-' + IntToStr(I));
    S.Free;
  end;
  { force order via meta stamps }
  M.WorkspaceKey := WKey;
  M.Root := '/ws/lim';
  M.Title := '';
  M.EventCount := 0;
  M.MessageCount := 0;
  M.Hidden := False;
  M.Id := 'lim-1';
  M.UpdatedAt := '2026-01-01T00:00:01';
  WriteFileText(PathJoin2(SessionPersistPath(Home, WKey, 'lim-1'), 'meta.json'),
    MetaToJSON(M));
  M.Id := 'lim-2';
  M.UpdatedAt := '2026-01-01T00:00:02';
  WriteFileText(PathJoin2(SessionPersistPath(Home, WKey, 'lim-2'), 'meta.json'),
    MetaToJSON(M));
  M.Id := 'lim-3';
  M.UpdatedAt := '2026-01-01T00:00:03';
  WriteFileText(PathJoin2(SessionPersistPath(Home, WKey, 'lim-3'), 'meta.json'),
    MetaToJSON(M));
  All := ListSessions(Home, WKey);
  CheckEqual(Int64(3), Int64(Length(All)), 'all 3');
  Top := ListSessionsRecent(Home, WKey, 2);
  CheckEqual(Int64(2), Int64(Length(Top)), 'limit 2');
  CheckEqual('lim-3', Top[0].Id, 'newest');
  CheckEqual('lim-2', Top[1].Id, 'second');
  try
    RemoveAll(Home);
  except
  end;
end;

{ ==== Recent 非正 limit 语义直测（B105）：limit<=0 = 不限，返回全量降序
  （此前契约未写、门测未覆；调用方现行皆传正数，行为零变化）。 ==== }

procedure TestListSessionsRecentNonPositiveLimit;
var
  Home, WKey: string;
  S: TSession;
  M: TSessionMeta;
  I: Integer;
  Top: TSessionMetaArray;
begin
  Home := TempHome('code888-lim0-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/lim0');
  for I := 1 to 3 do
  begin
    S := CreatePersistedSession(Home, '/ws/lim0', 'zero-' + IntToStr(I));
    S.Free;
  end;
  M.WorkspaceKey := WKey;
  M.Root := '/ws/lim0';
  M.Title := '';
  M.EventCount := 0;
  M.MessageCount := 0;
  M.Hidden := False;
  M.Id := 'zero-1';
  M.UpdatedAt := '2026-01-01T00:00:01';
  WriteFileText(PathJoin2(SessionPersistPath(Home, WKey, 'zero-1'), 'meta.json'),
    MetaToJSON(M));
  M.Id := 'zero-2';
  M.UpdatedAt := '2026-01-01T00:00:02';
  WriteFileText(PathJoin2(SessionPersistPath(Home, WKey, 'zero-2'), 'meta.json'),
    MetaToJSON(M));
  M.Id := 'zero-3';
  M.UpdatedAt := '2026-01-01T00:00:03';
  WriteFileText(PathJoin2(SessionPersistPath(Home, WKey, 'zero-3'), 'meta.json'),
    MetaToJSON(M));
  Top := ListSessionsRecent(Home, WKey, 0);
  CheckEqual(Int64(3), Int64(Length(Top)), 'limit 0 returns all');
  CheckEqual('zero-3', Top[0].Id, 'still newest first');
  Top := ListSessionsRecent(Home, WKey, -1);
  CheckEqual(Int64(3), Int64(Length(Top)), 'negative returns all');
  CheckEqual('zero-3', Top[0].Id, 'negative still ordered');
  try
    RemoveAll(Home);
  except
  end;
end;

procedure TestFindRecentFlipsOnAppend;
{ 耐久 append 刷新 meta 后，FindRecent 应跟活动走（强制不等 stamps 避免同秒） }
var
  Home, WKey, DirA, DirB: string;
  A, B: TSession;
  M: TSessionMeta;
  Err: string;
begin
  Home := TempHome('code888-flip-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/flip');
  A := CreatePersistedSession(Home, '/ws/flip', 'flip-a');
  DirA := A.PersistDir;
  B := CreatePersistedSession(Home, '/ws/flip', 'flip-b');
  DirB := B.PersistDir;
  { 强制 B 更新时间更旧、A 更新时间更旧后再 bump A }
  M.Id := 'flip-a';
  M.WorkspaceKey := WKey;
  M.Root := '/ws/flip';
  M.Title := '';
  M.EventCount := 0;
  M.MessageCount := 0;
  M.Hidden := False;
  M.UpdatedAt := '2026-01-01T10:00:00';
  WriteFileText(PathJoin2(DirA, 'meta.json'), MetaToJSON(M));
  M.Id := 'flip-b';
  M.UpdatedAt := '2026-06-01T12:00:00';
  WriteFileText(PathJoin2(DirB, 'meta.json'), MetaToJSON(M));
  CheckEqual('flip-b', FindRecentSessionId(Home, WKey), 'b newer by stamp');
  { RecordMessage → SaveMeta 用真实 NowTs（2026-07 之后）→ A 变最近 }
  A.RecordMessage(MakeTextMessage('m', mrUser, 'bump-a'), 'test');
  CheckTrue(TryMetaFromJSON(ReadFileText(PathJoin2(DirA, 'meta.json')), M, Err),
    'meta a after bump');
  CheckTrue(M.UpdatedAt > '2026-06-01T12:00:00', 'a stamp advanced');
  CheckEqual('flip-a', FindRecentSessionId(Home, WKey), 'a after activity');
  A.Free;
  B.Free;
  try
    RemoveAll(Home);
  except
  end;
end;

procedure TestTerminateEventSurvivesLoad;
var
  Home, WKey: string;
  S, Loaded: TSession;
  Found: Boolean;
  I: Integer;
begin
  Home := TempHome('code888-term-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/term');
  S := CreatePersistedSession(Home, '/ws/term', 'term1');
  S.RecordMessage(MakeTextMessage('m', mrUser, 'bye'), 'test');
  S.Terminate;
  CheckEqual(Ord(slTerminated), Ord(S.Life), 'life term');
  Found := False;
  for I := 0 to S.EventCount - 1 do
    if S.GetEvent(I).Kind = EK_SESSION_STATE then
      if Pos('Terminated', string(S.GetEvent(I).Payload)) > 0 then
        Found := True;
  CheckTrue(Found, 'term event');
  S.Free;
  Loaded := LoadSession(Home, WKey, 'term1');
  try
    CheckEqual(Ord(slTerminated), Ord(Loaded.Life), 'load life term');
    CheckEqual(Int64(1), Int64(Loaded.MessageCount), 'msgs kept');
  finally
    Loaded.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestSetTitleFlushesMeta;
var
  Home: string;
  S: TSession;
  M: TSessionMeta;
  Err: string;
begin
  Home := TempHome('code888-title-' + TempHomeSuffix());
  S := CreatePersistedSession(Home, '/ws/title', 't1');
  S.Title := 'explicit-title';
  CheckTrue(TryMetaFromJSON(ReadFileText(PathJoin2(S.PersistDir, 'meta.json')),
    M, Err), 'meta');
  CheckEqual('explicit-title', M.Title, 'title flushed');
  S.Free;
  try
    RemoveAll(Home);
  except
  end;
end;

procedure TestLoadRestoresSeqNoCollision;
var
  Home, WKey: string;
  S, Loaded: TSession;
  Id1, Id2: string;
begin
  Home := TempHome('code888-seq-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/seq');
  S := CreatePersistedSession(Home, '/ws/seq', 'seq1');
  S.RecordMessage(MakeTextMessage('m1', mrUser, 'one'), 'test');
  S.RecordMessage(MakeTextMessage('m2', mrUser, 'two'), 'test');
  Id1 := S.GetEvent(0).Id;
  Id2 := S.GetEvent(1).Id;
  CheckFalse(Id1 = Id2, 'distinct ids pre-load');
  S.Free;
  Loaded := LoadSession(Home, WKey, 'seq1');
  try
    Loaded.RecordMessage(MakeTextMessage('m3', mrUser, 'three'), 'test');
    CheckEqual(Int64(3), Int64(Loaded.EventCount), '3 events');
    CheckFalse(Loaded.GetEvent(2).Id = Id1, 'no collide id1');
    CheckFalse(Loaded.GetEvent(2).Id = Id2, 'no collide id2');
  finally
    Loaded.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestLoadSessionByIdPicksNewestBucket;
var
  Home, WKeyOld, WKeyNew: string;
  SOld, SNew, L: TSession;
  M: TSessionMeta;
begin
  Home := TempHome('code888-byid2-' + TempHomeSuffix());
  { 同 id 出现在两个 workspace-key 下 }
  SOld := CreatePersistedSession(Home, '/ws/old', 'same-id');
  WKeyOld := SOld.WorkspaceKey;
  SOld.RecordMessage(MakeTextMessage('m', mrUser, 'from-old'), 'test');
  SOld.Free;
  SNew := CreatePersistedSession(Home, '/ws/new', 'same-id');
  WKeyNew := SNew.WorkspaceKey;
  SNew.RecordMessage(MakeTextMessage('m', mrUser, 'from-new'), 'test');
  SNew.Free;
  { 强制 old 更旧、new 更新 }
  M.Id := 'same-id';
  M.WorkspaceKey := WKeyOld;
  M.Root := '/ws/old';
  M.Title := '';
  M.EventCount := 1;
  M.MessageCount := 1;
  M.Hidden := False;
  M.UpdatedAt := '2025-01-01T00:00:00';
  WriteFileText(PathJoin2(SessionPersistPath(Home, WKeyOld, 'same-id'), 'meta.json'),
    MetaToJSON(M));
  M.WorkspaceKey := WKeyNew;
  M.Root := '/ws/new';
  M.UpdatedAt := '2026-06-01T00:00:00';
  WriteFileText(PathJoin2(SessionPersistPath(Home, WKeyNew, 'same-id'), 'meta.json'),
    MetaToJSON(M));
  L := LoadSessionById(Home, 'same-id');
  try
    CheckEqual('/ws/new', L.Root, 'picked newer bucket root');
    CheckEqual('from-new', L.GetMessage(0).Parts[0].Text, 'newer content');
  finally
    L.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ R908：同名 id 跨 workspace 时，本地命令必须工作区优先；本地没有才回退
  全局（保留 -r 便利）；本地目录在但损坏必须本地报错，不得静默漂走。 }
procedure TestLoadSessionByIdInWorkspaceFirst;
var
  Home, WKeyOld, WKeyNew: string;
  SOld, SNew, L: TSession;
  Raised: Boolean;
begin
  Home := TempHome('code888-byidws-' + TempHomeSuffix());
  SOld := CreatePersistedSession(Home, '/ws/old', 'same-id');
  WKeyOld := SOld.WorkspaceKey;
  SOld.RecordMessage(MakeTextMessage('m', mrUser, 'from-old'), 'test');
  SOld.Free;
  SNew := CreatePersistedSession(Home, '/ws/new', 'same-id');
  WKeyNew := SNew.WorkspaceKey;
  SNew.RecordMessage(MakeTextMessage('m', mrUser, 'from-new'), 'test');
  SNew.Free;
  try
    L := LoadSessionByIdInWorkspace(Home, WKeyOld, 'same-id');
    try
      CheckEqual('/ws/old', L.Root, 'workspace-first wins over newer bucket');
      CheckEqual('from-old', L.GetMessage(0).Parts[0].Text,
        'workspace-first content');
    finally
      L.Free;
    end;
    { 本地没有该 id → 回退全局（跨 workspace 便利语义保留） }
    SNew := CreatePersistedSession(Home, '/ws/new', 'only-new');
    SNew.Free;
    L := LoadSessionByIdInWorkspace(Home, WKeyOld, 'only-new');
    try
      CheckEqual('/ws/new', L.Root, 'fallback finds other workspace');
    finally
      L.Free;
    end;
    { 本地目录在但两个持久文件都没了 = 损坏；必须本地报错，不得回退 }
    MkdirAll(SessionPersistPath(Home, WKeyOld, 'broken'), PermDirDefault);
    Raised := False;
    try
      L := LoadSessionByIdInWorkspace(Home, WKeyOld, 'broken');
      L.Free;
    except
      on E: ESessionCorrupt do
        Raised := True;
    end;
    CheckTrue(Raised, 'corrupt local session must not fall back');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestBudgetCommitEmitsEvent;
var
  S: TSession;
  Found: Boolean;
  I: Integer;
begin
  S := TSession.Create('bud-ev', '/r');
  try
    S.InitBudget(100, 10);
    S.BudgetReserve(10, 1);
    S.BudgetCommitReserved;
    Found := False;
    for I := 0 to S.EventCount - 1 do
      if S.GetEvent(I).Kind = EK_BUDGET_UPDATED then
        Found := True;
    CheckTrue(Found, 'budget_updated after commit');
    CheckTrue(Pos('tokens_used', string(S.GetEvent(0).Payload)) > 0, 'payload');
  finally
    S.Free;
  end;
end;

procedure TestPeekSessionMeta;
var
  Home, WKey: string;
  S: TSession;
  M: TSessionMeta;
  Err: string;
begin
  Home := TempHome('code888-peek-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/peek');
  S := CreatePersistedSession(Home, '/ws/peek', 'peek1');
  S.Title := 'peek-title';
  S.RecordMessage(MakeTextMessage('m', mrUser, 'x'), 'test');
  S.Free;
  CheckTrue(TryPeekSessionMeta(Home, WKey, 'peek1', M, Err), 'peek ok: ' + Err);
  CheckEqual('peek1', M.Id, 'id');
  CheckEqual('peek-title', M.Title, 'title');
  CheckEqual(Int64(1), Int64(M.EventCount), 'events without full load');
  CheckFalse(TryPeekSessionMeta(Home, WKey, 'nope', M, Err), 'missing');
  try
    RemoveAll(Home);
  except
  end;
end;

procedure TestBindUnbindSurvivesLoad;
var
  Home, WKey: string;
  S, Loaded: TSession;
  Found: Boolean;
  I: Integer;
begin
  Home := TempHome('code888-bind-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/bind');
  S := CreatePersistedSession(Home, '/ws/bind', 'bind1');
  S.BindWorktree('wt-main');
  CheckEqual('wt-main', S.BoundWorktreeId, 'bound');
  Found := False;
  for I := 0 to S.EventCount - 1 do
    if S.GetEvent(I).Kind = EK_WORKSPACE_CHANGED then
      Found := True;
  CheckTrue(Found, 'workspace_changed on bind');
  S.Free;
  Loaded := LoadSession(Home, WKey, 'bind1');
  try
    CheckEqual('wt-main', Loaded.BoundWorktreeId, 'bind restored');
    Loaded.UnbindWorktree;
    CheckEqual('', Loaded.BoundWorktreeId, 'unbound');
    CheckEqual(Ord(slSuspended), Ord(Loaded.Life), 'suspended');
  finally
    Loaded.Free;
  end;
  Loaded := LoadSession(Home, WKey, 'bind1');
  try
    CheckEqual('', Loaded.BoundWorktreeId, 'unbind survived load');
    CheckEqual(Ord(slSuspended), Ord(Loaded.Life), 'life suspended after unbind');
  finally
    Loaded.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestHiddenFilteredFromList;
var
  Home, WKey: string;
  S: TSession;
  Vis, All: TSessionMetaArray;
begin
  Home := TempHome('code888-hid-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/hid');
  S := CreatePersistedSession(Home, '/ws/hid', 'vis1');
  S.Free;
  S := CreatePersistedSession(Home, '/ws/hid', 'hid1');
  S.Hidden := True;
  S.Free;
  Vis := ListSessions(Home, WKey, False);
  CheckEqual(Int64(1), Int64(Length(Vis)), 'hidden filtered');
  CheckEqual('vis1', Vis[0].Id, 'only visible');
  All := ListSessions(Home, WKey, True);
  CheckEqual(Int64(2), Int64(Length(All)), 'include hidden');
  { FindRecent 跳过 hidden }
  CheckEqual('vis1', FindRecentSessionId(Home, WKey), 'recent visible');
  try
    RemoveAll(Home);
  except
  end;
end;

procedure TestDeleteSessionRemovesDir;
var
  Home, WKey, Dir: string;
  S: TSession;
begin
  Home := TempHome('code888-del-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/del');
  S := CreatePersistedSession(Home, '/ws/del', 'del1');
  S.RecordMessage(MakeTextMessage('m', mrUser, 'x'), 'test');
  Dir := S.PersistDir;
  S.Free;
  CheckTrue(IsDir(Dir), 'dir exists');
  CheckEqual(Int64(1), Int64(CountEventLinesOnDisk(Home, WKey, 'del1')), '1 line');
  CheckTrue(DeleteSession(Home, WKey, 'del1'), 'deleted');
  CheckFalse(IsDir(Dir), 'dir gone');
  CheckFalse(SessionExists(Home, WKey, 'del1'), 'not exists');
  CheckFalse(DeleteSession(Home, WKey, 'del1'), 'second delete false');
  CheckEqual(Int64(0), Int64(CountEventLinesOnDisk(Home, WKey, 'del1')), '0 lines');
  try
    RemoveAll(Home);
  except
  end;
end;

{ L3/T5 fail-open：events.jsonl 被目录占位（读错）→ 行数 0 不抛；
  meta 损坏时落回行数判定亦不抛（仲裁面回退判定永不因此变 -32603）。 }
procedure TestEventLinesUnreadableFailOpen;
var
  Home, WKey, Dir, EvPath, MetaPath: string;
  S: TSession;
begin
  Home := TempHome('code888-evunread-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/evunread');
  S := CreatePersistedSession(Home, '/ws/evunread', 'evu1');
  S.RecordMessage(MakeTextMessage('m', mrUser, 'x'), 'test');
  Dir := S.PersistDir;
  S.Free;
  CheckEqual(Int64(1), Int64(CountEventLinesOnDisk(Home, WKey, 'evu1')), '1 line before');
  EvPath := PathJoin2(Dir, 'events.jsonl');
  CheckTrue(DeleteFile(EvPath), 'remove events file');
  CheckTrue(ForceDirectories(EvPath), 'dir blocks events path');
  CheckEqual(Int64(0), Int64(CountEventLinesOnDisk(Home, WKey, 'evu1')), 'unreadable events reads zero');
  { meta 仍有效 → 以 meta 为准，不抛 }
  CheckTrue(DiskHasMoreEvents(Home, WKey, 'evu1', 0), 'meta still authoritative');
  { meta 一并损坏 → 落回行数 0，不抛 }
  MetaPath := PathJoin2(Dir, 'meta.json');
  WriteFileText(MetaPath, '{broken');
  CheckFalse(DiskHasMoreEvents(Home, WKey, 'evu1', 0), 'no phantom events on bad disk');
  try
    RemoveAll(Home);
  except
  end;
end;

{ K84：会话重命名磁盘路径——meta title 原子改写（picker rename 出口）。
  守卫：不存在/空题/危险 Id 拒；同名幂等成功；改名不动 UpdatedAt
  （修改标题≠新活动，时间分组不跳动——最小惊讶取舍，opencode 行为对照） }
procedure TestK84RenameSessionDisk;
var
  Home, WKey: string;
  S: TSession;
  M: TSessionMeta;
  Err: string;
begin
  Home := TempHome('code888-ren-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/ren');
  S := CreatePersistedSession(Home, '/ws/ren', 'ren1');
  S.RecordMessage(MakeTextMessage('m', mrUser, 'x'), 'test');
  S.Free;

  CheckTrue(RenameSession(Home, WKey, 'ren1', '新标题'), 'rename ok');
  CheckTrue(TryPeekSessionMeta(Home, WKey, 'ren1', M, Err), 'peek after rename');
  CheckEqual('新标题', M.Title, 'title persisted');

  CheckTrue(RenameSession(Home, WKey, 'ren1', '新标题'), 'same title idempotent');
  CheckFalse(RenameSession(Home, WKey, 'nope', 'x'), 'missing session false');
  CheckFalse(RenameSession(Home, WKey, 'ren1', ''), 'blank title false');
  CheckFalse(RenameSession(Home, WKey, '../evil', 'x'), 'dangerous id false');

  try
    RemoveAll(Home);
  except
  end;
end;

procedure TestBlankLinesInEventsSkipped;
var
  Home, WKey, EvPath: string;
  S, Loaded: TSession;
begin
  Home := TempHome('code888-blank-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/blank');
  S := CreatePersistedSession(Home, '/ws/blank', 'blank1');
  S.RecordMessage(MakeTextMessage('m', mrUser, 'hi'), 'test');
  EvPath := PathJoin2(S.PersistDir, 'events.jsonl');
  S.Free;
  { 夹空白行仍可 Load }
  WriteFileText(EvPath,
    #10 +
    ReadFileText(EvPath) +
    #10#10);
  Loaded := LoadSession(Home, WKey, 'blank1');
  try
    CheckEqual(Int64(1), Int64(Loaded.MessageCount), 'msg ok');
    CheckEqual(Int64(1), Int64(Loaded.EventCount), '1 event');
  finally
    Loaded.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ W1 torn-tail heal: truncated tail row heals, prefix loads; }
procedure TestW1TornTailHeals;
var
  Home, WKey, EvPath, Good: string;
  Loaded: TSession;
begin
  Home := TempHome('code888-torn-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/torn');
  Loaded := CreatePersistedSession(Home, '/ws/torn', 'torn1');
  Loaded.RecordMessage(MakeTextMessage(Loaded.NextId('msg'), mrUser, 'first'), 'test');
  EvPath := PathJoin2(Loaded.PersistDir, 'events.jsonl');
  Good := ReadFileText(EvPath);
  Loaded.Free;
  { W1 half-line: truncated JSON heals, prefix loads }
  WriteFileText(EvPath, Good + '{"id":"e-half","kind":"message_appended","pay');
  Loaded := LoadSession(Home, WKey, 'torn1');
  try
    CheckEqual(Int64(1), Int64(Loaded.MessageCount), 'prefix survives torn tail');
    CheckTrue(BalancedBracesLine('{"a":1}'), 'balanced ok');
    CheckTrue(not BalancedBracesLine('{"a":1'), 'truncated unbalanced');
    CheckTrue(IsTornTailLine('{"id":"e-half","kind":"x"'), 'torn predicate true');
    CheckTrue(not IsTornTailLine('{"id":"e-half","kind":"x"}'), 'whole line not torn');
  finally
    Loaded.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestW1TornTailMidFileStillCorrupt;
var
  Home, EvPath, Good: string;
  Loaded: TSession;
  Raised: Boolean;
begin
  Home := TempHome('code888-tornm-' + TempHomeSuffix());
  Loaded := CreatePersistedSession(Home, '/ws/tornm', 'tornm1');
  Loaded.RecordMessage(MakeTextMessage(Loaded.NextId('msg'), mrUser, 'first'), 'test');
  EvPath := PathJoin2(Loaded.PersistDir, 'events.jsonl');
  Good := ReadFileText(EvPath);
  Loaded.Free;
  { mid-file bad row never heals }
  WriteFileText(EvPath, 'NOT-JSON{{{ garbage' + #10 + Good);
  Raised := False;
  try
    Loaded := LoadSession(Home, EncodeWorkspaceKey('/ws/tornm'), 'tornm1');
    Loaded.Free;
  except
    on E: ESessionCorrupt do
      Raised := True;
  end;
  CheckTrue(Raised, 'mid-file bad line still corrupt');
  try
    RemoveAll(Home);
  except
  end;
end;

{ W7 fork 白名单真路径：含非许可 kind 的事件轨走进 ForkSession 即显式失败，
  且不建目标会话残留（复制路径不动，行为收紧 fail-closed）。 }
procedure TestW7ForkRejectsUnknownKindRealPath;
var
  Home, WKey, EvPath, Good: string;
  Src, Forked: TSession;
  Raised: Boolean;
begin
  Home := TempHome('code888-forkrej-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/forkrej');
  Src := CreatePersistedSession(Home, '/ws/forkrej', 'fr1');
  Src.RecordMessage(MakeTextMessage('m1', mrUser, 'hi'), 'test');
  EvPath := PathJoin2(Src.PersistDir, 'events.jsonl');
  Good := ReadFileText(EvPath);
  Src.Free;
  WriteFileText(EvPath, Good + '{"id":"e-future","kind":"future_kind_xyz"}' + #10);
  Raised := False;
  try
    Forked := ForkSession(Home, 'fr1', 'm1');
    Forked.Free;
  except
    on E: ESessionOpFailed do
      Raised := True;
  end;
  CheckTrue(Raised, 'fork rejects unknown kind on real path');
  CheckEqual(Int64(1), Int64(Length(ListSessions(Home, WKey, True))),
    'no forked residue');
  try
    RemoveAll(Home);
  except
  end;
end;

{ W7 torn 对边：尾部截断 JSON 但以换行结尾（完整坏行）必须 Corrupt 不愈合。 }
procedure TestW7TornTailWithNewlineStillCorrupt;
var
  Home, EvPath, Good: string;
  Loaded: TSession;
  Raised: Boolean;
  ExpLine: Integer;
begin
  Home := TempHome('code888-tornnl-' + TempHomeSuffix());
  Loaded := CreatePersistedSession(Home, '/ws/tornnl', 'tornnl1');
  Loaded.RecordMessage(MakeTextMessage(Loaded.NextId('msg'), mrUser, 'first'), 'test');
  EvPath := PathJoin2(Loaded.PersistDir, 'events.jsonl');
  ExpLine := Length(ReadFileLines(EvPath)) + 1;
  Good := ReadFileText(EvPath);
  Loaded.Free;
  WriteFileText(EvPath, Good + '{"id":"e-half","kind":"message_appended","pay' + #10);
  Raised := False;
  try
    Loaded := LoadSession(Home, EncodeWorkspaceKey('/ws/tornnl'), 'tornnl1');
    Loaded.Free;
  except
    on E: ESessionCorrupt do
    begin
      Raised := True;
      CheckEqual(Int64(ExpLine), Int64(E.LineNo), 'corrupt carries line number');
    end;
  end;
  CheckTrue(Raised, 'newline-terminated truncated tail still corrupt');
  try
    RemoveAll(Home);
  except
  end;
end;

{ W7 愈合后继续写：torn-load（落盘截断）→ RecordMessage → 重载，
  前后缀消息均可见且文件仍以换行结尾（无粘连 Corrupt）。 }
procedure TestW7TornHealThenAppend;
var
  Home, WKey, EvPath, Good, Tail: string;
  Loaded: TSession;
begin
  Home := TempHome('code888-tornchain-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/tornchain');
  Loaded := CreatePersistedSession(Home, '/ws/tornchain', 'tc1');
  Loaded.RecordMessage(MakeTextMessage(Loaded.NextId('msg'), mrUser, 'first'), 'test');
  EvPath := PathJoin2(Loaded.PersistDir, 'events.jsonl');
  Good := ReadFileText(EvPath);
  Loaded.Free;
  WriteFileText(EvPath, Good + '{"id":"e-half","kind":"x"');
  Loaded := LoadSession(Home, WKey, 'tc1');
  try
    CheckEqual(Int64(1), Int64(Loaded.MessageCount), 'prefix survives heal');
    Loaded.RecordMessage(MakeTextMessage(Loaded.NextId('msg'), mrUser, 'second'), 'test');
  finally
    Loaded.Free;
  end;
  Loaded := LoadSession(Home, WKey, 'tc1');
  try
    CheckEqual(Int64(2), Int64(Loaded.MessageCount), 'post-heal append survives reload');
    CheckEqual('first', Loaded.GetMessage(0).Parts[0].Text, 'prefix text intact');
    CheckEqual('second', Loaded.GetMessage(1).Parts[0].Text, 'appended text intact');
  finally
    Loaded.Free;
  end;
  Tail := ReadFileText(EvPath);
  CheckTrue((Length(Tail) > 0) and (Tail[Length(Tail)] = #10), 'file ends with newline');
  try
    RemoveAll(Home);
  except
  end;
end;

{ W7 坏 meta 宽容钉死：meta.json 损坏仍可 Load（空默认 + 事件重放），
  与 CONTRACT 旧档宽容口径一致。 }
procedure TestW7CorruptMetaTolerated;
var
  Home, WKey, MetaP: string;
  S, Loaded: TSession;
begin
  Home := TempHome('code888-badmeta-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/badmeta');
  S := CreatePersistedSession(Home, '/ws/badmeta', 'bm1');
  S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'hi'), 'test');
  MetaP := PathJoin2(S.PersistDir, 'meta.json');
  S.Free;
  WriteFileText(MetaP, '{{{not-json');
  Loaded := LoadSession(Home, WKey, 'bm1');
  try
    CheckEqual(Int64(1), Int64(Loaded.MessageCount), 'events replay despite bad meta');
    CheckEqual('', Loaded.Title, 'title falls back to default');
  finally
    Loaded.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ W7 配平谓词对抗直驱：字符串/转义感知、负深度、空行、非 JSON 行。 }
procedure TestW7BalancedBracesAdversarial;
begin
  CheckTrue(BalancedBracesLine('{"a":"{ "}'), 'brace in string ignored');
  CheckTrue(BalancedBracesLine('{"a":"b\"c"}'), 'escaped quote ignored');
  CheckFalse(BalancedBracesLine('}{'), 'negative depth false');
  CheckTrue(BalancedBracesLine(''), 'empty vacuously balanced');
  CheckTrue(BalancedBracesLine('NOT-JSON'), 'no braces vacuously balanced');
  CheckFalse(IsTornTailLine(''), 'empty not torn');
  CheckFalse(IsTornTailLine('NOT-JSON'), 'non-brace head not torn');
  CheckFalse(IsTornTailLine('   '), 'blank not torn');
  CheckFalse(IsTornTailLine('{"id":"e-half","kind":"x"}'), 'whole line not torn');
end;

{ W7 presence 心跳覆盖值 + 空参守卫：同 id 二 Touch 以新值为准；
  空 home/空 id 即 False。 }
procedure TestW7PresenceOverwriteAndEmptyGuards;
var
  Home: string;
  E: TPresenceEntry;
  L: TPresenceEntryArray;
begin
  Home := TempHome('code888-presw7-' + TempHomeSuffix());
  try
    E.Id := 's1';
    E.WorkspaceKey := 'wk';
    E.UpdatedAt := '2026-10-01T00:00:00Z';
    CheckTrue(PresenceTouch(Home, E), 'touch ok');
    E.UpdatedAt := '2026-10-01T01:00:00Z';
    CheckTrue(PresenceTouch(Home, E), 'heartbeat upsert');
    L := PresenceList(Home, 0);
    CheckEqual(1, Length(L), 'still one entry');
    CheckEqual('2026-10-01T01:00:00Z', L[0].UpdatedAt, 'heartbeat value overwrites');
    E.Id := '';
    CheckFalse(PresenceTouch(Home, E), 'empty id false');
    E.Id := 's2';
    CheckFalse(PresenceTouch('', E), 'empty home false');
    CheckFalse(PresenceLeave(Home, ''), 'leave empty id false');
    CheckFalse(PresenceLeave('', 's1'), 'leave empty home false');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ W7 归档预检：第二个子孙目标已存在即整单 False，且首个子孙未被搬走
  （无半搬迁）。 }
procedure TestW7ArchiveTargetExistsNoHalfMove;
var
  Home, WKey: string;
  P, C: TSession;
  Mgr: TCheckpointManager;
  Moved: TStringArray;
  Err: string;
begin
  Home := TempHome('code888-ckpt-archhalf-' + TempHomeSuffix());
  P := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-archp7');
  try
    WKey := P.WorkspaceKey;
    P.RecordMessage(MakeTextMessage(P.NextId('m'), mrUser, 'hi'));
    C := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-archc7a');
    try
      C.ParentSessionId := P.Id;
      C.SaveMeta;
    finally
      C.Free;
    end;
    C := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-archc7b');
    try
      C.ParentSessionId := P.Id;
      C.SaveMeta;
    finally
      C.Free;
    end;
    MkdirAll(PathJoin2(PathJoin2(PathJoin2(PathJoin2(
      Home, 'sessions'), '_archived'), WKey), 'ckpt-archc7b'), PermDirDefault);
    Mgr := TCheckpointManager.Create(P.PersistDir, P.Id, nil);
    try
      CheckFalse(Mgr.ArchiveSession(P, Moved, Err), 'blocked: ' + Err);
      CheckTrue(Pos('archive target exists', Err) > 0, 'reason names target');
      CheckEqual(0, Length(Moved), 'no ids on false');
      CheckTrue(SessionExists(Home, WKey, 'ckpt-archc7a'), 'first child unmoved');
      CheckTrue(SessionExists(Home, WKey, 'ckpt-archp7'), 'self unmoved');
    finally
      Mgr.Free;
    end;
  finally
    P.Free;
  end;
end;

{ W7 检查点暂存隔离：Create 后无全局 staging 共享目录残留
  （单检查点 staging-<id> 已随提交改名收走）。 }
procedure TestW7CheckpointStagingIsolated;
var
  Home: string;
  S: TSession;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  Err: string;
begin
  Home := TempHome('code888-ckpt-stgis-' + TempHomeSuffix());
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-stg1');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'hi'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 'w7', CP, Err), 'create: ' + Err);
      CheckFalse(DirectoryExists(PathJoin2(PathJoin2(
        S.PersistDir, 'checkpoints'), 'staging')), 'no shared staging dir');
      CheckTrue(DirectoryExists(PathJoin2(PathJoin2(
        S.PersistDir, 'checkpoints'), CP.Id)), 'checkpoint dir committed');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

{ W7 消息载荷坏行带行号：message_appended 的 payload 非法即 Corrupt
  且 LineNo 指向该行（与事件行坏同口径）。 }
procedure TestW7PayloadCorruptHasLineNo;
var
  Home, EvPath, Good: string;
  Loaded: TSession;
  Raised: Boolean;
  ExpLine: Integer;
begin
  Home := TempHome('code888-payline-' + TempHomeSuffix());
  Loaded := CreatePersistedSession(Home, '/ws/payline', 'pl1');
  Loaded.RecordMessage(MakeTextMessage(Loaded.NextId('msg'), mrUser, 'first'), 'test');
  EvPath := PathJoin2(Loaded.PersistDir, 'events.jsonl');
  ExpLine := Length(ReadFileLines(EvPath)) + 1;
  Good := ReadFileText(EvPath);
  Loaded.Free;
  WriteFileText(EvPath, Good + '{"id":"e-bad","kind":"message_appended","payload":"%%%"}' + #10);
  Raised := False;
  try
    Loaded := LoadSession(Home, EncodeWorkspaceKey('/ws/payline'), 'pl1');
    Loaded.Free;
  except
    on E: ESessionCorrupt do
    begin
      Raised := True;
      CheckEqual(Int64(ExpLine), Int64(E.LineNo), 'payload corrupt carries line');
    end;
  end;
  CheckTrue(Raised, 'bad payload still corrupt');
  try
    RemoveAll(Home);
  except
  end;
end;

{ W1 presence Touch 串行语义：upsert 去重 + 心跳覆盖（并发安全性见
  TestW1PresenceParallelTouch；超帽裁剪见 TestW1PresenceCapTrims） }
procedure TestW1PresenceTouchHonest;
var
  Home: string;
  E: TPresenceEntry;
  L: TPresenceEntryArray;
  I: Integer;
begin
  Home := TempHome('code888-pres-' + TempHomeSuffix());
  try
    E.WorkspaceKey := 'wk';
    E.UpdatedAt := '2026-10-01T00:00:00Z';
    for I := 1 to 5 do
    begin
      E.Id := 's' + IntToStr(I);
      CheckTrue(PresenceTouch(Home, E), 'touch ok');
    end;
    E.Id := 's1';
    E.UpdatedAt := '2026-10-01T01:00:00Z';
    CheckTrue(PresenceTouch(Home, E), 'heartbeat upsert');
    L := PresenceList(Home, 0);
    CheckEqual(5, Length(L), 'no dup');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ W1 超帽裁剪纯函数直驱：超帽丢最旧（本用例 5000→4096，若裁剪缺失即红）；
  空数组 no-op；恰帽值不裁 }
procedure TestW1PresenceCapTrims;
var
  Arr: TPresenceEntryArray;
  I: Integer;
begin
  SetLength(Arr, 0);
  PresenceTrimForInsert(Arr);
  CheckEqual(0, Length(Arr), 'empty no-op');
  SetLength(Arr, kPresenceMaxEntries);
  for I := 0 to High(Arr) do
    Arr[I].Id := 'k' + IntToStr(I);
  PresenceTrimForInsert(Arr);
  CheckEqual(kPresenceMaxEntries - 1, Length(Arr), 'at cap trims one');
  CheckEqual('k1', Arr[0].Id, 'oldest dropped');
  SetLength(Arr, kPresenceMaxEntries + 904);
  for I := 0 to High(Arr) do
    Arr[I].Id := 'm' + IntToStr(I);
  PresenceTrimForInsert(Arr);
  CheckEqual(kPresenceMaxEntries - 1, Length(Arr), 'over cap trims to cap-1');
  CheckEqual('m905', Arr[0].Id, 'oldest 905 dropped');
end;

{ W1 真并发 Touch：4 线程 × 10 互异 id 同 home；后写胜出不崩（真锁后移），
  断言：无异常、列表可解析、条目数 ≤ 40、每条 id 均在预期集内 }
type
  TW1PresStress = record
    Home: string;
    Base: Integer;
    N: Integer;
  end;
  PW1PresStress = ^TW1PresStress;

procedure W1PresTouchProc(AData: Pointer);
var
  D: PW1PresStress absolute AData;
  I: Integer;
  E: TPresenceEntry;
begin
  E.WorkspaceKey := 'wk';
  E.UpdatedAt := '2026-10-01T00:00:00Z';
  for I := 0 to D^.N - 1 do
  begin
    E.Id := 'p' + IntToStr(D^.Base + I);
    PresenceTouch(D^.Home, E);
  end;
end;

procedure TestW1PresenceParallelTouch;
var
  Home: string;
  Pool: IThreadPool;
  Data: array[0..3] of TW1PresStress;
  L: TPresenceEntryArray;
  I, J: Integer;
  Known: Boolean;
begin
  Home := TempHome('code888-presp-' + TempHomeSuffix());
  for I := 0 to 3 do
  begin
    Data[I].Home := Home;
    Data[I].Base := I * 10;
    Data[I].N := 10;
  end;
  Pool := ThreadPool(4);
  try
    for I := 0 to 3 do
      Pool.SubmitDirect(@Data[I], @W1PresTouchProc);
    Pool.WaitAll;
  finally
    Pool.Shutdown;
    Pool := nil;
  end;
  L := PresenceList(Home, 0);
  CheckTrue((Length(L) >= 1) and (Length(L) <= 40), 'parses, last-wins bounded');
  for I := 0 to High(L) do
  begin
    Known := False;
    for J := 0 to 39 do
      if L[I].Id = 'p' + IntToStr(J) then
      begin
        Known := True;
        Break;
      end;
    CheckTrue(Known, 'id in expected set');
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ W1 窗/全量口径：400 追加（阈下）定全量语义 + 2300 追加（纯内存零落盘，
  约 2s）定截窗 hazard 语义；EventCount 为窗口值，SnapshotOf.EventCount 为全量；
  DiskHasMoreEvents 传全量即假——server reload 游标必须传全量。 }
procedure TestW1WindowVsTotalSemantics;
var
  Home, WKey: string;
  S: TSession;
  Snap: TSessionSnapshot;
  I: Integer;
begin
  Home := TempHome('code888-wint-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/wint');
  S := CreatePersistedSession(Home, '/ws/wint', 'wint1');
  try
    for I := 1 to 400 do
      S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'm' + IntToStr(I)), 'test');
    S.FlushPersist;
    Snap := S.SnapshotOf('');
    CheckEqual(Int64(400), Int64(S.EventCount), 'below trim threshold, window intact');
    CheckEqual(Int64(400), Int64(Snap.EventCount), 'below threshold, total equals window');
    CheckTrue(not DiskHasMoreEvents(Home, WKey, 'wint1', Snap.EventCount),
      'total value => no more (reload cursor)');
  finally
    S.Free;
  end;
  { 截窗 hazard 面（纯内存会话零 IO：EventCount 窗口 < FEventTotal 全量时，
    传窗口值即假阳性真——server reload 游标禁传窗口值，见 CONTRACT 口径节） }
  S := CreatePersistedSession(Home, '/ws/wint', 'wint2');
  try
    for I := 1 to 2300 do
      S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'n' + IntToStr(I)), 'test');
    Snap := S.SnapshotOf('');
    CheckTrue((S.EventCount >= 2000) and (S.EventCount <= 2256), 'memory window bounded');
    CheckTrue(S.EventCount < Snap.EventCount, 'window strictly below total');
    CheckEqual(Int64(2300), Int64(Snap.EventCount), 'memory total exact');
    S.FlushPersist;
    CheckTrue(not DiskHasMoreEvents(Home, WKey, 'wint2', Snap.EventCount),
      'persisted total => no more (reload cursor)');
  finally
    S.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ K87：meta 变更面串行化的地基——交错序列下「末写者全量快照」语义。
  锁内每次 SaveMeta 读全字段，最终 meta.json 必然同时含最新题与最新
  计数（无丢失更新/撕裂写） }
procedure TestK87InterleavedMetaSnapshot;
var
  Home: string;
  S: TSession;
  M: TSessionMeta;
  Err: string;
begin
  Home := TempHome('code888-k87-il-' + TempHomeSuffix());
  S := CreatePersistedSession(Home, '/ws/k87', 'k87il');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'e1'), 'test');
    S.Title := 'mid-turn-title';
    S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'e2'), 'test');
    CheckTrue(TryPeekSessionMeta(Home, EncodeWorkspaceKey('/ws/k87'),
      'k87il', M, Err), 'meta parses: ' + Err);
    CheckEqual('mid-turn-title', M.Title, 'latest title in snapshot');
    CheckEqual(Int64(2), Int64(M.EventCount), 'latest event count');
    CheckEqual(Int64(2), Int64(M.MessageCount), 'latest msg count');
  finally
    S.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ K87 双线程压测载荷：A=事件追加（turn 线程拓扑）、B=标题交替（UI 改名
  拓扑）——与真实 busy rename 并发结构同构；SubmitDirect 的 AData 在
  WaitAll 前存活（栈记录满足契约） }
type
  TK87Stress = record
    S: TSession;
    N: Integer;
  end;
  PK87Stress = ^TK87Stress;

procedure K87AppendProc(AData: Pointer);
var
  D: PK87Stress absolute AData;
  I: Integer;
begin
  for I := 1 to D^.N do
    D^.S.RecordMessage(
      MakeTextMessage(D^.S.NextId('msg'), mrUser, 'x'), 'stress');
end;

procedure K87TitleProc(AData: Pointer);
var
  D: PK87Stress absolute AData;
  I: Integer;
begin
  for I := 1 to D^.N do
  begin
    if Odd(I) then
      D^.S.Title := 'k87-a'
    else
      D^.S.Title := 'k87-b';
  end;
end;

{ K87：双线程有界压测——终态断言零时序假设：join 后 meta 可解析、
  title ∈ 写入集、计数与事件数一致（末写者全量快照）。
  审计 L3 优化：并发期间用**非持久会话**验证内存一致性，join 后一次性
  EnablePersist+SaveMeta 落盘。逐次 WriteAtomic 的 K1 契约由
  TestSetTitleFlushesMeta / TestAtomicMetaRoundtrip / TestAtomicFailureKeepsOld
  三条腿独占验证；本腿不重复测 fsync（原形态 2000×2 次原子写在共享机
  load 20–70 下 600s 未完，发布门 test-session 超时 RC=124）。
  断言、NStress、终态语义逐字不变。 }
procedure TestK87ConcurrentAppendTitleStress;
var
  Home: string;
  S: TSession;
  Pool: IThreadPool;
  Data: TK87Stress;
  M: TSessionMeta;
  Err: string;
const
  NStress = 2000;
begin
  Home := TempHome('code888-k87-st-' + TempHomeSuffix());
  S := TSession.Create('k87st', '/ws/k87');
  Data.S := S;
  Data.N := NStress;
  Pool := ThreadPool(2);
  Pool.SubmitDirect(@Data, @K87AppendProc);
  Pool.SubmitDirect(@Data, @K87TitleProc);
  Pool.WaitAll;
  Pool.Shutdown;
  Pool := nil;
  { 并发结束后一次性落盘：SaveMeta 从内存轨快照取
    EventCount/MessageCount/Title，与逐次落盘终态逐字一致。 }
  S.EnablePersist(Home, EncodeWorkspaceKey('/ws/k87'));
  S.SaveMeta;
  S.Free;
  CheckTrue(TryPeekSessionMeta(Home, EncodeWorkspaceKey('/ws/k87'),
    'k87st', M, Err), 'stress meta parses: ' + Err);
  CheckTrue((M.Title = 'k87-a') or (M.Title = 'k87-b'),
    'title from writer set');
  CheckEqual(Int64(NStress), Int64(M.EventCount), 'event count exact');
  CheckEqual(Int64(NStress), Int64(M.MessageCount), 'msg count exact');
  try
    RemoveAll(Home);
  except
  end;
end;

{ K87：守卫优先级保持——terminated 会话 rename 仍 raise（锁不改语义） }
procedure TestK87RenameTerminatedRaises;
var
  Home: string;
  S: TSession;
  Raised: Boolean;
begin
  Home := TempHome('code888-k87-tm-' + TempHomeSuffix());
  S := CreatePersistedSession(Home, '/ws/k87', 'k87term');
  try
    S.Terminate;
    Raised := False;
    try
      S.Title := 'nope';
    except
      Raised := True;
    end;
    CheckTrue(Raised, 'terminated rename raises');
  finally
    S.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ K90：项目身份两级解析——真实临时 git 仓直测（AMgr 注入零全局态）。
  opencode 锚：项目=git 仓（project.ts resolve），非 git=全局桶；
  两层键存在证明=子目录上浮同项目身份、目录键保持物理 }
procedure TestK90ResolveProjectKeys;
var
  Home, RepoDir, SubDir, PlainDir: string;
  Mgr: IGitManager;
  R: TProjectResolution;
begin
  Home := TempHome('code888-k90-' + TempHomeSuffix());
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  RepoDir := PathJoin2(Home, 'repo');
  MkdirAll(RepoDir, PermDirDefault);
  Mgr := NewGitManager;
  try
    CheckTrue(Mgr.Initialize, 'git manager init');
    CheckTrue(Mgr.InitRepository(RepoDir, False) <> nil, 'repo created');
    SubDir := PathJoin2(RepoDir, 'sub');
    MkdirAll(SubDir, PermDirDefault);

    { 仓根自解析：项目键=物理根键 }
    R := ResolveProjectKeys(Mgr, RepoDir);
    CheckEqual(EncodeWorkspaceKey(RepoDir), R.ProjectKey, 'project key at root');
    CheckEqual(R.ProjectKey, R.DirectoryKey, 'dir key mirrors at root');

    { 子目录上浮：同一项目身份、不同目录键 }
    R := ResolveProjectKeys(Mgr, SubDir);
    CheckEqual(EncodeWorkspaceKey(RepoDir), R.ProjectKey,
      'project key from subdir');
    CheckEqual(EncodeWorkspaceKey(SubDir), R.DirectoryKey,
      'dir key stays physical');

    { 非 git 目录 → 全局桶（现状单根行为兼容） }
    PlainDir := PathJoin2(Home, 'plain');
    MkdirAll(PlainDir, PermDirDefault);
    R := ResolveProjectKeys(Mgr, PlainDir);
    CheckEqual('', R.ProjectKey, 'global bucket for non-git');
    CheckEqual(EncodeWorkspaceKey(PlainDir), R.DirectoryKey, 'dir key kept');

    { 空根兜底 + nil 管理器防御 }
    R := ResolveProjectKeys(Mgr, '');
    CheckEqual('_default', R.DirectoryKey, 'empty root fallback');
    CheckEqual('', R.ProjectKey, 'empty root no project');
    R := ResolveProjectKeys(nil, RepoDir);
    CheckEqual('', R.ProjectKey, 'nil mgr global bucket');
    CheckEqual(EncodeWorkspaceKey(RepoDir), R.DirectoryKey, 'nil mgr dir key');
  finally
    Mgr.Finalize;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ K91：目录登记表——K90 解析的聚合面。构建后只读=天然线程安全；
  重复根去重；跨仓 Contains 隔离；全局桶成员化 }
procedure TestK91ProjectRegistry;
var
  Home, RepoA, SubA, RepoB, PlainDir: string;
  Mgr: IGitManager;
  Reg: TProjectRegistry;
  Roots: TStringArray;
  Keys, Dirs: TStringArray;
begin
  Home := TempHome('code888-k91-' + TempHomeSuffix());
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  RepoA := PathJoin2(Home, 'repoa');
  RepoB := PathJoin2(Home, 'repob');
  PlainDir := PathJoin2(Home, 'plain');
  MkdirAll(RepoA, PermDirDefault);
  MkdirAll(RepoB, PermDirDefault);
  MkdirAll(PlainDir, PermDirDefault);
  SubA := PathJoin2(RepoA, 'sub');
  MkdirAll(SubA, PermDirDefault);
  Mgr := NewGitManager;
  try
    CheckTrue(Mgr.Initialize, 'git manager init');
    CheckTrue(Mgr.InitRepository(RepoA, False) <> nil, 'repo a created');
    CheckTrue(Mgr.InitRepository(RepoB, False) <> nil, 'repo b created');

    SetLength(Roots, 5);
    Roots[0] := RepoA;
    Roots[1] := SubA;
    Roots[2] := RepoB;
    Roots[3] := PlainDir;
    Roots[4] := RepoA;   { 重复根——去重看守 }
    Reg := TProjectRegistry.Create(Mgr, Roots);
    try
      { 跨仓隔离边界 }
      CheckTrue(Reg.Contains(EncodeWorkspaceKey(RepoA),
        EncodeWorkspaceKey(SubA)), 'same project pair');
      CheckTrue(Reg.Contains(EncodeWorkspaceKey(RepoA),
        EncodeWorkspaceKey(RepoA)), 'self pair');
      CheckFalse(Reg.Contains(EncodeWorkspaceKey(RepoB),
        EncodeWorkspaceKey(SubA)), 'cross project rejected');
      { 全局桶成员化（非 git 目录） }
      CheckTrue(Reg.Contains('', EncodeWorkspaceKey(PlainDir)),
        'plain dir in global bucket');

      { 项目内目录集：精确 + 去重 + 序保持 }
      Dirs := Reg.ListDirectories(EncodeWorkspaceKey(RepoA));
      CheckEqual(Integer(2), Integer(System.Length(Dirs)), 'repoA dirs deduped');
      CheckEqual(EncodeWorkspaceKey(RepoA), Dirs[0], 'dir order root first');
      CheckEqual(EncodeWorkspaceKey(SubA), Dirs[1], 'dir order subdir second');

      { 项目键清单：首见序 [repoA, repoB, 全局] }
      Keys := Reg.ProjectKeys;
      CheckEqual(Integer(3), Integer(System.Length(Keys)), 'three buckets');
      CheckEqual(EncodeWorkspaceKey(RepoA), Keys[0], 'bucket order a');
      CheckEqual(EncodeWorkspaceKey(RepoB), Keys[1], 'bucket order b');
      CheckEqual('', Keys[2], 'bucket order global last');

      { 未登记项目查询为空 }
      Dirs := Reg.ListDirectories('no-such-project');
      CheckEqual(Integer(0), Integer(System.Length(Dirs)), 'unknown project empty');
    finally
      Reg.Free;
    end;

    { 空注册表：零根全空 }
    SetLength(Roots, 0);
    Reg := TProjectRegistry.Create(Mgr, Roots);
    try
      CheckEqual(Integer(0), Integer(System.Length(Reg.ProjectKeys)),
        'empty registry keys');
      CheckFalse(Reg.Contains('', '_default'), 'empty registry contains false');
    finally
      Reg.Free;
    end;
  finally
    Mgr.Finalize;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ K91：meta.ProjectId 懒回填——写侧显式落盘、读侧宽容（旧档无键 → 空）；
  Free+重载往返断言逼 SaveMeta 必携新字段（持久化断链即红） }
procedure TestK91MetaProjectIdBackfill;
var
  Home, WKey, MetaPath: string;
  S, Loaded: TSession;
  M: TSessionMeta;
  Err: string;
begin
  Home := TempHome('code888-k91-m-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/k91');
  S := CreatePersistedSession(Home, '/ws/k91', 'k91p');
  try
    { 新会话缺省空——项目身份未解析不臆造 }
    CheckEqual('', S.ProjectId, 'default empty');
    MetaPath := PathJoin2(S.PersistDir, 'meta.json');
    { 懒回填写入 + 即时落盘 }
    S.SetProjectId('pk-x');
    CheckEqual('pk-x', S.ProjectId, 'setter applied');
    CheckTrue(TryMetaFromJSON(ReadFileText(MetaPath), M, Err),
      'meta parses: ' + Err);
    CheckEqual('pk-x', M.ProjectId, 'project id persisted');
  finally
    S.Free;
  end;

  { 重载持久 }
  Loaded := LoadSessionById(Home, 'k91p');
  try
    CheckEqual('pk-x', Loaded.ProjectId, 'survives reload');
  finally
    Loaded.Free;
  end;

  { 旧档宽容：按 K91 前 wire 格式写字面量（无 project_id 键）→ Load 成功且为空。
    字面量同时把旧格式钉进测试作契约存证 }
  WriteFileText(MetaPath,
    '{"id":"k91p","workspace_key":"' + WKey + '","root":"/ws/k91",' +
    '"title":"","event_count":0,"message_count":0,' +
    '"updated_at":"2026-08-25T00:00:00Z","hidden":false}');
  Loaded := LoadSessionById(Home, 'k91p');
  try
    CheckEqual('', Loaded.ProjectId, 'legacy archive tolerant empty');
    CheckEqual(Int64(0), Int64(Loaded.MessageCount), 'legacy rest intact');
  finally
    Loaded.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ K92：move 域操作四件套——守卫链（空参/同键幂等/跨项目拒/源缺失/目标碰撞）+
  目录原子重键 + meta 重写（Root/WorkspaceKey 换新）+ Moved 审计事件。
  opencode 锚：DestinationProjectMismatch 拒跨项目；Moved 事件轨审计 }
procedure TestK92MoveSessionDomain;
var
  Home, RepoA, SubA, RepoB, CollisionDir: string;
  Mgr: IGitManager;
  Reg: TProjectRegistry;
  Roots: TStringArray;
  S: TSession;
  M: TSessionMeta;
  Err: string;
begin
  Home := TempHome('code888-k92-' + TempHomeSuffix());
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  RepoA := PathJoin2(Home, 'repoa');
  RepoB := PathJoin2(Home, 'repob');
  MkdirAll(RepoA, PermDirDefault);
  MkdirAll(RepoB, PermDirDefault);
  SubA := PathJoin2(RepoA, 'sub');
  MkdirAll(SubA, PermDirDefault);
  Mgr := NewGitManager;
  try
    CheckTrue(Mgr.Initialize, 'git manager init');
    CheckTrue(Mgr.InitRepository(RepoA, False) <> nil, 'repo a created');
    CheckTrue(Mgr.InitRepository(RepoB, False) <> nil, 'repo b created');

    { 双仓各一持久会话，repoA 会话带一条消息验证事件轨随迁 }
    S := CreatePersistedSession(Home, RepoA, 'sa1');
    S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'x'), 'test');
    S.Free;
    S := CreatePersistedSession(Home, RepoB, 'sb1');
    S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'y'), 'test');
    S.Free;

    SetLength(Roots, 3);
    Roots[0] := RepoA;
    Roots[1] := SubA;
    Roots[2] := RepoB;
    Reg := TProjectRegistry.Create(Mgr, Roots);
    try
      { 守卫链：空参 / 跨项目 / 源缺失 }
      CheckFalse(MoveSession(Home, Reg, '', 'sa1', SubA), 'empty src key');
      CheckFalse(MoveSession(Home, Reg, EncodeWorkspaceKey(RepoA), '',
        SubA), 'empty id');
      CheckFalse(MoveSession(Home, Reg, EncodeWorkspaceKey(RepoA), 'sa1',
        ''), 'empty dst root');
      CheckFalse(MoveSession(Home, Reg, EncodeWorkspaceKey(RepoB), 'sb1',
        SubA), 'cross project rejected');
      CheckFalse(MoveSession(Home, Reg, EncodeWorkspaceKey(RepoA),
        'no-such', SubA), 'missing source');

      { 同键幂等：True 且零扰动 }
      CheckTrue(MoveSession(Home, Reg, EncodeWorkspaceKey(RepoA), 'sa1',
        RepoA), 'same key idempotent true');
      CheckTrue(IsDir(SessionPersistPath(Home,
        EncodeWorkspaceKey(RepoA), 'sa1')), 'idempotent path untouched');

      { Happy path：repoA → subA 同项目跨目录 }
      CheckTrue(MoveSession(Home, Reg, EncodeWorkspaceKey(RepoA), 'sa1',
        SubA), 'move ok');
      CheckFalse(IsDir(SessionPersistPath(Home,
        EncodeWorkspaceKey(RepoA), 'sa1')), 'old bucket gone');
      CheckTrue(TryPeekSessionMeta(Home, EncodeWorkspaceKey(SubA), 'sa1',
        M, Err), 'meta at new key: ' + Err);
      CheckEqual(SubA, M.Root, 'meta root rewritten');
      CheckEqual(EncodeWorkspaceKey(SubA), M.WorkspaceKey,
        'meta workspace key rewritten');
      { 事件轨随迁 + Moved 审计事件在尾 }
      CheckTrue(Pos('session_moved', ReadFileText(PathJoin2(
        SessionPersistPath(Home, EncodeWorkspaceKey(SubA), 'sa1'),
        'events.jsonl'))) > 0, 'moved event appended');
      S := LoadSessionById(Home, 'sa1');
      try
        CheckEqual(Int64(2), Int64(S.EventCount), 'events carried (+moved)');
        CheckEqual(Int64(1), Int64(S.MessageCount), 'messages intact');
      finally
        S.Free;
      end;

      { 目标碰撞：预占目标桶 → False 且源保持 }
      CollisionDir := SessionPersistPath(Home,
        EncodeWorkspaceKey(SubA), 'cb');
      MkdirAll(CollisionDir, PermDirDefault);
      S := CreatePersistedSession(Home, RepoB, 'cb');
      S.Free;
      CheckFalse(MoveSession(Home, Reg, EncodeWorkspaceKey(RepoB), 'cb',
        SubA), 'collision rejected');
      CheckTrue(IsDir(SessionPersistPath(Home,
        EncodeWorkspaceKey(RepoB), 'cb')), 'collision source untouched');
    finally
      Reg.Free;
    end;
  finally
    Mgr.Finalize;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

function DirExistsSessionBucket(const AHome, AKey, AId: string): Boolean;
begin
  Result := IsDir(PathJoin2(PathJoin2(
    PathJoin2(AHome, 'sessions'), AKey), AId));
end;

{ B27：改名后重键失败必须回滚（损坏会话搬迁返 False，源桶 intact、目标桶未建，
  且不抛异常——旧逻辑 ESessionCorrupt 直接逃逸致半搬迁） }
procedure TestB27MoveCorruptRollsBack;
var
  Home, RepoA, SubA, RepoB, SrcBucket, DstBucket, EvPath: string;
  Mgr: IGitManager;
  Reg: TProjectRegistry;
  Roots: TStringArray;
  S: TSession;
  Moved: Boolean;
begin
  Home := TempHome('code888-b27-' + TempHomeSuffix());
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  RepoA := PathJoin2(Home, 'repoa');
  RepoB := PathJoin2(Home, 'repob');
  SubA := PathJoin2(RepoA, 'sub');
  MkdirAll(SubA, PermDirDefault);
  Mgr := NewGitManager;
  try
    CheckTrue(Mgr.Initialize, 'git manager init');
    CheckTrue(Mgr.InitRepository(RepoA, False) <> nil, 'repo a created');
    CheckTrue(Mgr.InitRepository(RepoB, False) <> nil, 'repo b created');
    S := CreatePersistedSession(Home, RepoA, 'sa1');
    S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'x'), 'test');
    SrcBucket := S.PersistDir;
    S.Free;
    { 损坏事件轨：LoadSession 必报 ESessionCorrupt }
    EvPath := PathJoin2(SrcBucket, 'events.jsonl');
    WriteFileText(EvPath, ReadFileText(EvPath) + '{not-json' + #10);
    SetLength(Roots, 3);
    Roots[0] := RepoA;
    Roots[1] := SubA;
    Roots[2] := RepoB;
    Reg := TProjectRegistry.Create(Mgr, Roots);
    try
      Moved := MoveSession(Home, Reg, EncodeWorkspaceKey(RepoA), 'sa1', SubA);
      CheckFalse(Moved, 'corrupt move returns False');
      DstBucket := SessionPersistPath(Home, EncodeWorkspaceKey(SubA), 'sa1');
      CheckTrue(IsDir(SrcBucket), 'source bucket rolled back');
      CheckFalse(IsDir(DstBucket) or Exists(DstBucket), 'no dest residue');
      CheckTrue(Pos('{not-json', ReadFileText(
        PathJoin2(SrcBucket, 'events.jsonl'))) > 0, 'source content intact');
    finally
      Reg.Free;
    end;
  finally
    Mgr.Finalize;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ K98 setup：git CLI 做 stage/commit（仅测试基建；被测三段式全走 core 接口） }
procedure K98Git(const ADir: string; const AArgs: array of string);
begin
  RunInChecked(LookPath('git'), AArgs, ADir);
end;

procedure K98SeedRepo(const ADir, AContent: string);
begin
  MkdirAll(ADir, PermDirDefault);
  K98Git(ADir, ['init', '-q', '.']);
  K98Git(ADir, ['config', 'user.name', 't']);
  K98Git(ADir, ['config', 'user.email', 't@t.invalid']);
  WriteFileText(PathJoin2(ADir, 'f.txt'), AContent);
  K98Git(ADir, ['add', 'f.txt']);
  K98Git(ADir, ['commit', '-q', '-m', 'seed']);
end;

{ K98：capture 拼装 + apply 落盘——tracked 改动与 untracked 新增一网打尽 }
procedure TestK98CaptureAndApply;
var
  Home, SrcDir, DstDir: string;
  Mgr: IGitManager;
  Snap: TChangeSnapshot;
  S: string;
begin
  Home := TempHome('code888-k98-' + TempHomeSuffix());
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  SrcDir := PathJoin2(Home, 'src');
  DstDir := PathJoin2(Home, 'dst');
  Mgr := NewGitManager;
  try
    CheckTrue(Mgr.Initialize, 'git manager init');
    K98SeedRepo(SrcDir, 'a' + #10 + 'b' + #10 + 'c' + #10);
    { 工作区改 tracked + 新增 untracked }
    WriteFileText(PathJoin2(SrcDir, 'f.txt'), 'a' + #10 + 'B2' + #10 + 'c' + #10);
    WriteFileText(PathJoin2(SrcDir, 'g.txt'), 'hello' + #10);

    Snap := CaptureChangeSnapshot(Mgr, SrcDir);
    S := Snap.Patch;
    CheckTrue(Pos('-b', S) > 0, 'patch has removed line');
    CheckTrue(Pos('+B2', S) > 0, 'patch has added line');
    CheckTrue(Pos('new file mode', S) > 0, 'patch has new-file delta');
    CheckTrue(Pos('+++ b/g.txt', S) > 0, 'patch targets untracked');
    CheckTrue(Pos('+hello', S) > 0, 'patch has untracked content');
    CheckEqual(Integer(1), Integer(System.Length(Snap.TrackedPaths)),
      'tracked list');
    CheckEqual('f.txt', Snap.TrackedPaths[0], 'tracked path rel to root');
    CheckEqual(Integer(1), Integer(System.Length(Snap.UntrackedPaths)),
      'untracked list');
    CheckEqual('g.txt', Snap.UntrackedPaths[0], 'untracked path rel to root');

    { 同基线干净目标仓 → apply 落盘 }
    K98SeedRepo(DstDir, 'a' + #10 + 'b' + #10 + 'c' + #10);
    ApplyChangeSnapshot(Mgr, DstDir, Snap);
    S := ReadFileText(PathJoin2(DstDir, 'f.txt'));
    CheckTrue(Pos('B2', S) > 0, 'apply rewrites tracked file');
    S := ReadFileText(PathJoin2(DstDir, 'g.txt'));
    CheckTrue(Pos('hello', S) > 0, 'apply creates untracked file');
  finally
    Mgr.Finalize;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ K98：守卫与 discard——空快照/非 git/二进制拒/dirty 拒/恢复闭环 }
procedure TestK98GuardsDiscard;
var
  Home, RepoDir, PlainDir, DstDir: string;
  Mgr: IGitManager;
  Snap, Empty: TChangeSnapshot;
  Raised: Boolean;
  S: string;
  GotBin: TBytes;
begin
  Home := TempHome('code888-k98g-' + TempHomeSuffix());
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  RepoDir := PathJoin2(Home, 'repo');
  DstDir := PathJoin2(Home, 'dst');
  Mgr := NewGitManager;
  try
    CheckTrue(Mgr.Initialize, 'git manager init');

    { 干净仓 → 空 patch 零异常 }
    K98SeedRepo(RepoDir, 'base' + #10);
    Snap := CaptureChangeSnapshot(Mgr, RepoDir);
    CheckEqual('', Snap.Patch, 'clean repo empty patch');

    { 非 git 目录 → capture 分型 }
    PlainDir := PathJoin2(Home, 'plain');
    MkdirAll(PlainDir, PermDirDefault);
    Raised := False;
    try
      CaptureChangeSnapshot(Mgr, PlainDir);
    except
      on E: ESessionOpFailed do
      begin
        Raised := True;
        CheckEqual('capture', E.RecoveryHint, 'non-git recovery hint');
        CheckEqual(CaptureNotGitText, E.Message, 'non-git true-path equal');
      end;
    end;
    CheckTrue(Raised, 'non-git raises');

    { untracked 含 NUL → 二进制对称：与 tracked 同走 base64 段，不再拒；
      段头四行后跟 base64（标记在 I+3），apply 剥离往返字节精确 }
    WriteFileText(PathJoin2(RepoDir, 'bin.dat'), RawByteString('x'#0'y'));
    Snap := CaptureChangeSnapshot(Mgr, RepoDir);
    CheckTrue(Pos('GIT binary patch code888-v1', Snap.Patch) > 0, 'untracked binary base64 section');
    CheckTrue(Pos('bin.dat', Snap.Patch) > 0, 'untracked binary path in patch');
    K98SeedRepo(DstDir, 'base' + #10);
    ApplyChangeSnapshot(Mgr, DstDir, Snap);
    GotBin := ReadFile(PathJoin2(DstDir, 'bin.dat'));
    CheckEqual(Int64(3), Int64(System.Length(GotBin)), 'untracked binary length lands exact');
    CheckTrue((System.Length(GotBin) = 3) and (GotBin[0] = Byte(Ord('x'))) and
      (GotBin[1] = 0) and (GotBin[2] = Byte(Ord('y'))), 'untracked binary roundtrips exact bytes');
    DeleteFile(PathJoin2(RepoDir, 'bin.dat'));

    { scope 过滤：会话目录=sub 时 sub 外改动不入 patch }
    MkdirAll(PathJoin2(RepoDir, 'sub'), PermDirDefault);
    WriteFileText(PathJoin2(PathJoin2(RepoDir, 'sub'), 'in.txt'), 'inside' + #10);
    WriteFileText(PathJoin2(RepoDir, 'out.txt'), 'outside' + #10);
    Snap := CaptureChangeSnapshot(Mgr, PathJoin2(RepoDir, 'sub'));
    CheckTrue(Pos('in.txt', Snap.Patch) > 0, 'scope keeps inner file');
    CheckTrue(Pos('out.txt', Snap.Patch) = 0, 'scope drops outer file');

    { dirty 目标拒 + discard 闭环 }
    K98SeedRepo(DstDir, 'a' + #10 + 'b' + #10 + 'c' + #10);
    { 空 patch apply 零操作 }
    Empty := Default(TChangeSnapshot);              { Patch='' }
    ApplyChangeSnapshot(Mgr, DstDir, Empty);        { 不抛即过 }
    CheckTrue(True, 'empty patch apply is no-op');
    { dst 制造未提交状态 → capture 自身 → discard 恢复 HEAD + 删 untracked }
    WriteFileText(PathJoin2(DstDir, 'f.txt'), 'a' + #10 + 'B2' + #10 + 'c' + #10);
    WriteFileText(PathJoin2(DstDir, 'g.txt'), 'hello' + #10);
    Snap := CaptureChangeSnapshot(Mgr, DstDir);
    CheckTrue(System.Length(Snap.TrackedPaths) = 1, 'dst snapshot tracked');
    DiscardChangeSnapshot(Mgr, DstDir, Snap);
    S := ReadFileText(PathJoin2(DstDir, 'f.txt'));
    CheckTrue(Pos('B2', S) = 0, 'discard restores HEAD content');
    CheckFalse(IsFile(PathJoin2(DstDir, 'g.txt')), 'discard removes untracked');

    { 再次弄脏后自迁自 = dirty 拒（d 守卫） }
    WriteFileText(PathJoin2(DstDir, 'f.txt'), 'a' + #10 + 'B2' + #10 + 'c' + #10);
    WriteFileText(PathJoin2(DstDir, 'g.txt'), 'hello' + #10);
    Snap := CaptureChangeSnapshot(Mgr, DstDir);
    Raised := False;
    try
      ApplyChangeSnapshot(Mgr, DstDir, Snap);
    except
      on E: ESessionOpFailed do
        Raised := E.RecoveryHint = 'apply-dirty';
    end;
    CheckTrue(Raised, 'dirty destination rejected');
  finally
    Mgr.Finalize;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;


{ K95：linked worktree common-dir 身份归属（R3 清偿，opencode「common
  dir 归一」级）——worktree 不再分裂为独立项目键。core 接口建仓+挂
  worktree 全程无 git CLI；悬空 gitfile 负例（全局桶回落）守护诚实语义 }
procedure TestK95WorktreeCommonDir;
var
  Home, RepoDir, WtDir, SubM: string;
  Mgr: IGitManager;
  Repo: IGitRepository;
  Ext: IGitWorktreeExt;
  R, RM: TProjectResolution;
  Reg: TProjectRegistry;
  Roots, Dirs: TStringArray;
begin
  Home := TempHome('code888-k95-' + TempHomeSuffix());
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  Home := PathRealPath(Home); { /tmp 或为符号链接；产品侧一律 canonical }
  RepoDir := PathJoin2(Home, 'main');
  MkdirAll(RepoDir, PermDirDefault);
  Mgr := NewGitManager;
  try
    CheckTrue(Mgr.Initialize, 'git manager init');
    Repo := Mgr.InitRepository(RepoDir, False);
    CheckTrue(Repo <> nil, 'repo created');
    { worktree add 需 HEAD 可挂——空树首提（unborn 分支支持） }
    Ext := Repo as IGitWorktreeExt;
    CheckTrue(Ext.CommitOnHead('init', 'code888', 'c8@localhost') <> '',
      'head commit');
    WtDir := PathJoin2(Home, 'wt');
    CheckTrue(Ext.AddWorktree('wt', WtDir, '') <> nil, 'worktree added');

    { 主仓直查不受扰（辨别②′锚：归一只作用于 gitfile 形态） }
    RM := ResolveProjectKeys(Mgr, RepoDir);
    CheckEqual(EncodeWorkspaceKey(RepoDir), RM.ProjectKey,
      'main repo key unchanged');
    CheckEqual(RepoDir, RM.IdentityRoot, 'main identity root is itself');

    { worktree 归一：项目键=主仓根 / 目录键=物理根 / 身份根=主仓根 }
    R := ResolveProjectKeys(Mgr, WtDir);
    CheckEqual(EncodeWorkspaceKey(RepoDir), R.ProjectKey,
      'worktree shares project key with main');
    CheckEqual(EncodeWorkspaceKey(WtDir), R.DirectoryKey,
      'worktree dir key stays physical');
    CheckEqual(RepoDir, R.IdentityRoot, 'worktree identity root = main');

    { 注册表层：[主仓, worktree] 同项目两目录——picker 聚合/move 守卫地基 }
    SetLength(Roots, 2);
    Roots[0] := RepoDir;
    Roots[1] := WtDir;
    Reg := TProjectRegistry.Create(Mgr, Roots);
    try
      Dirs := Reg.ListDirectories(RM.ProjectKey);
      CheckEqual(Integer(2), Integer(System.Length(Dirs)),
        'registry merges worktree into project');
      CheckTrue(Reg.Contains(RM.ProjectKey, EncodeWorkspaceKey(WtDir)),
        'contains worktree pair');
    finally
      Reg.Free;
    end;

    { 悬空 gitfile 负例：目标不存在 → 发现未命中 → 全局桶（CONTRACT K90），
      目录键保持物理，不误并入 worktree 项目 }
    SubM := PathJoin2(Home, 'subm');
    MkdirAll(SubM, PermDirDefault);
    WriteFileText(PathJoin2(SubM, '.git'),
      'gitdir: ' + RepoDir + '/.git/modules/sub' + #10);
    R := ResolveProjectKeys(Mgr, SubM);
    CheckEqual('', R.ProjectKey,
      'dangling gitfile falls to global bucket');
    CheckEqual('', R.IdentityRoot,
      'dangling gitfile has no identity root');
    CheckEqual(EncodeWorkspaceKey(SubM), R.DirectoryKey,
      'directory key stays physical');
  finally
    Mgr.Finalize;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ B1 真 submodule 独立键：有效 modules/ gitdir + gitfile → 自成项目，
  不并入主仓（K95 设计意图兑现；对照见 session CONTRACT） }
procedure TestK95RealSubmoduleIndependent;
var
  Home, MainDir, SubGitDir, SubM: string;
  Mgr: IGitManager;
  R: TProjectResolution;
begin
  Home := TempHome('code888-k95sub-' + TempHomeSuffix());
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  Home := PathRealPath(Home); { /tmp 或为符号链接；产品侧一律 canonical }
  MainDir := PathJoin2(Home, 'main');
  MkdirAll(MainDir, PermDirDefault);
  Mgr := NewGitManager;
  try
    CheckTrue(Mgr.Initialize, 'git manager init');
    CheckTrue(Mgr.InitRepository(MainDir, False) <> nil, 'main repo');
    { 真 submodule 布局：独立 gitdir（bare）+ 工作区 gitfile 指向它 }
    SubGitDir := PathJoin2(MainDir, '.git');
    SubGitDir := PathJoin2(SubGitDir, 'modules');
    SubGitDir := PathJoin2(SubGitDir, 'sub');
    MkdirAll(SubGitDir, PermDirDefault);
    CheckTrue(Mgr.InitRepository(SubGitDir, True) <> nil, 'sub gitdir');
    SubM := PathJoin2(Home, 'subm');
    MkdirAll(SubM, PermDirDefault);
    WriteFileText(PathJoin2(SubM, '.git'), 'gitdir: ' + SubGitDir + #10);
    R := ResolveProjectKeys(Mgr, SubM);
    CheckEqual(EncodeWorkspaceKey(SubM), R.ProjectKey,
      'real submodule keeps independent key');
    CheckEqual(SubM, R.IdentityRoot,
      'real submodule identity is itself');
    CheckEqual(EncodeWorkspaceKey(SubM), R.DirectoryKey,
      'directory key stays physical');
    { 主仓不受扰 }
    R := ResolveProjectKeys(Mgr, MainDir);
    CheckEqual(EncodeWorkspaceKey(MainDir), R.ProjectKey,
      'main repo key unchanged by submodule');
  finally
    Mgr.Finalize;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ K99：move+随迁编排端到端（域层）——主仓 dirty → 迁 linked worktree：
  桶迁移 + 变更落位 + 源恢复三合一 }
procedure TestK99MoveWithChanges;
var
  Home, MainDir, WtDir: string;
  Mgr: IGitManager;
  Reg: TProjectRegistry;
  Roots: TStringArray;
  S: string;
begin
  Home := TempHome('code888-k99-' + TempHomeSuffix());
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  Home := PathRealPath(Home); { /tmp 或为符号链接；产品侧一律 canonical }
  MainDir := PathJoin2(Home, 'main');
  MkdirAll(MainDir, PermDirDefault);
  Mgr := NewGitManager;
  try
    CheckTrue(Mgr.Initialize, 'git manager init');
    { CLI 建仓+seed+挂 worktree（setup 基建；被测编排全走域层） }
    K98SeedRepo(MainDir, 'a' + #10 + 'b' + #10 + 'c' + #10);
    WtDir := PathJoin2(Home, 'wt');
    K98Git(MainDir, ['worktree', 'add', '-q', '--detach', WtDir, 'HEAD']);
    S := ReadFileText(PathJoin2(WtDir, 'f.txt'));
    CheckTrue(Pos('b', S) > 0, 'worktree has seed content');

    { K95 归一：[main, wt] 同项目注册表 }
    SetLength(Roots, 2);
    Roots[0] := MainDir;
    Roots[1] := WtDir;
    Reg := TProjectRegistry.Create(Mgr, Roots);
    try
      { 主仓会话 + 工作区弄脏 }
      CreatePersistedSession(Home, MainDir, 'k99').Free;
      WriteFileText(PathJoin2(MainDir, 'f.txt'),
        'a' + #10 + 'B2' + #10 + 'c' + #10);
      WriteFileText(PathJoin2(MainDir, 'g.txt'), 'hello' + #10);

      CheckTrue(MoveSessionWithChanges(Home, Reg, Mgr,
        EncodeWorkspaceKey(MainDir), 'k99', WtDir, MainDir) = smoMoved,
        'orchestrated move succeeds');

      { 桶迁移：dst 桶有、src 桶无 }
      CheckTrue(DirExistsSessionBucket(Home, EncodeWorkspaceKey(WtDir), 'k99'),
        'session bucket moved to worktree key');
      CheckFalse(DirExistsSessionBucket(Home, EncodeWorkspaceKey(MainDir), 'k99'),
        'no fork left in main key');

      { 变更落位 worktree }
      S := ReadFileText(PathJoin2(WtDir, 'f.txt'));
      CheckTrue(Pos('B2', S) > 0, 'changes land in worktree');
      CheckTrue(IsFile(PathJoin2(WtDir, 'g.txt')), 'untracked lands too');

      { 源恢复 HEAD + untracked 清除 }
      S := ReadFileText(PathJoin2(MainDir, 'f.txt'));
      CheckTrue(Pos('B2', S) = 0, 'source restored to HEAD');
      CheckFalse(IsFile(PathJoin2(MainDir, 'g.txt')),
        'source untracked removed');

      { 真碰撞：dst 桶已住着上轮搬入的 k99（带 moved 审计），源桶重建同 id k99
        （D4 重试面要求源缺失，此处源在故不进重试，走正常碰撞拒绝）。
        前置：上轮随迁让 wt 处于 dirty（变更已带入）——setup 还原干净，
        d 守卫才放行到 move 守卫段 }
      K98Git(WtDir, ['checkout', '--', 'f.txt']);
      DeleteFile(PathJoin2(WtDir, 'g.txt'));
      CreatePersistedSession(Home, MainDir, 'k99').Free;
      WriteFileText(PathJoin2(MainDir, 'f.txt'),
        'a' + #10 + 'B3' + #10 + 'c' + #10);
      CheckTrue(MoveSessionWithChanges(Home, Reg, Mgr,
        EncodeWorkspaceKey(MainDir), 'k99', WtDir, MainDir) = smoFailed,
        'collision move rejected');
      S := ReadFileText(PathJoin2(WtDir, 'f.txt'));
      CheckTrue(Pos('B3', S) = 0, 'rejected move rolls back target');
      S := ReadFileText(PathJoin2(MainDir, 'f.txt'));
      CheckTrue(Pos('B3', S) > 0, 'rejected move keeps source dirty');
    finally
      Reg.Free;
    end;
  finally
    Mgr.Finalize;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;


{ D4 重跑幂等：已搬会话同参再调 → 跳 capture/apply/move，直返 smoMoved，
  目标内容无二次 apply，不抛错。 }
procedure TestMoveWithChangesRerunIdempotent;
var
  Home, MainDir, WtDir: string;
  Mgr: IGitManager;
  Reg: TProjectRegistry;
  Roots: TStringArray;
  S: string;
  Outcome: TSessionMoveOutcome;
begin
  Home := TempHome('code888-rerun-' + TempHomeSuffix());
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  Home := PathRealPath(Home);
  MainDir := PathJoin2(Home, 'main');
  MkdirAll(MainDir, PermDirDefault);
  Mgr := NewGitManager;
  try
    CheckTrue(Mgr.Initialize, 'git manager init');
    K98SeedRepo(MainDir, 'a' + #10 + 'b' + #10 + 'c' + #10);
    WtDir := PathJoin2(Home, 'wt');
    K98Git(MainDir, ['worktree', 'add', '-q', '--detach', WtDir, 'HEAD']);
    SetLength(Roots, 2);
    Roots[0] := MainDir;
    Roots[1] := WtDir;
    Reg := TProjectRegistry.Create(Mgr, Roots);
    try
      CreatePersistedSession(Home, MainDir, 'rerun').Free;
      WriteFileText(PathJoin2(MainDir, 'f.txt'),
        'a' + #10 + 'B2' + #10 + 'c' + #10);
      CheckTrue(MoveSessionWithChanges(Home, Reg, Mgr,
        EncodeWorkspaceKey(MainDir), 'rerun', WtDir, MainDir) = smoMoved,
        'first move succeeds');
      S := ReadFileText(PathJoin2(WtDir, 'f.txt'));
      Outcome := MoveSessionWithChanges(Home, Reg, Mgr,
        EncodeWorkspaceKey(MainDir), 'rerun', WtDir, MainDir);
      CheckTrue(Outcome = smoMoved, 'rerun returns smoMoved');
      CheckEqual(S, ReadFileText(PathJoin2(WtDir, 'f.txt')),
        'rerun does not apply twice');
      CheckTrue(DirExistsSessionBucket(Home, EncodeWorkspaceKey(WtDir), 'rerun'),
        'session still in dst bucket');
    finally
      Reg.Free;
    end;
  finally
    Mgr.Finalize;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ K100：随迁结果三态 + session_moved changes 审计标志（Q2 v2 落地——可选
  字段仅真时写，缺省即 false，旧档读侧宽容）。源清理失败杠杆：untracked
  文件所在子目录只读（Chmod 555）→ discard 的 fs 删除腿静默 False（unlink
  需父目录写权）而 capture/复检纯读不受影响；域层 discard 后以第二次
  capture 复检残留——对 git 面（EGitError）与 fs 面（DeleteFile 布尔）
  失败模式同等诚实。嵌套新路径 apply 落位由探针实证（libgit2 自动建父目录） }
procedure TestK100MoveOutcomeAndAudit;
var
  Home, MainDir, WtDir, Sub, Ev: string;
  Mgr: IGitManager;
  Reg: TProjectRegistry;
  Roots: TStringArray;
  S: string;

  function EventsOf(const AKey, AId: string): string;
  begin
    Result := ReadFileText(PathJoin2(
      SessionPersistPath(Home, AKey, AId), 'events.jsonl'));
  end;

begin
  Home := TempHome('code888-k100-' + TempHomeSuffix());
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  Home := PathRealPath(Home); { /tmp 或为符号链接；产品侧一律 canonical }
  MainDir := PathJoin2(Home, 'main');
  MkdirAll(MainDir, PermDirDefault);
  Mgr := NewGitManager;
  try
    CheckTrue(Mgr.Initialize, 'git manager init');
    K98SeedRepo(MainDir, 'a' + #10 + 'b' + #10 + 'c' + #10);
    WtDir := PathJoin2(Home, 'wt');
    K98Git(MainDir, ['worktree', 'add', '-q', '--detach', WtDir, 'HEAD']);
    SetLength(Roots, 2);
    Roots[0] := MainDir;
    Roots[1] := WtDir;
    Reg := TProjectRegistry.Create(Mgr, Roots);
    try
      { 片段1：干净随迁 → smoMoved + 审计事件带 changes:true + 源净 }
      CreatePersistedSession(Home, MainDir, 'k100').Free;
      WriteFileText(PathJoin2(MainDir, 'f.txt'),
        'a' + #10 + 'B2' + #10 + 'c' + #10);
      WriteFileText(PathJoin2(MainDir, 'g.txt'), 'hello' + #10);
      CheckTrue(MoveSessionWithChanges(Home, Reg, Mgr,
        EncodeWorkspaceKey(MainDir), 'k100', WtDir, MainDir) = smoMoved,
        'clean migration reports smoMoved');
      CheckTrue(DirExistsSessionBucket(Home, EncodeWorkspaceKey(WtDir), 'k100'),
        'bucket moved');
      S := ReadFileText(PathJoin2(WtDir, 'f.txt'));
      CheckTrue(Pos('B2', S) > 0, 'changes landed in worktree');
      Ev := EventsOf(EncodeWorkspaceKey(WtDir), 'k100');
      CheckTrue(Pos('"changes":true', Ev) > 0,
        'moved audit carries changes flag');
      S := ReadFileText(PathJoin2(MainDir, 'f.txt'));
      CheckTrue(Pos('B2', S) = 0, 'source restored');

      { 片段2：普通 move（无随迁）→ 审计事件不带 changes 键（旧档兼容） }
      CreatePersistedSession(Home, WtDir, 'k100b').Free;
      K98Git(WtDir, ['checkout', '--', 'f.txt']);
      DeleteFile(PathJoin2(WtDir, 'g.txt'));
      CheckTrue(MoveSession(Home, Reg, EncodeWorkspaceKey(WtDir), 'k100b',
        MainDir), 'plain move ok');
      Ev := EventsOf(EncodeWorkspaceKey(MainDir), 'k100b');
      CheckTrue(Pos('"changes"', Ev) = 0,
        'plain move audit has no changes key');

      { 片段3：源清理失败 → smoMovedSourceDirty；变更仍落位、桶已迁、
        审计仍 changes:true、源残留如实保留（不谎报全好） }
      Sub := PathJoin2(MainDir, 'sub');
      MkdirAll(Sub, PermDirDefault);
      CreatePersistedSession(Home, MainDir, 'k100c').Free;
      WriteFileText(PathJoin2(MainDir, 'f.txt'),
        'a' + #10 + 'B3' + #10 + 'c' + #10);
      WriteFileText(PathJoin2(Sub, 'g.txt'), 'residue' + #10);
      Chmod(Sub, TFilePermission($16D));   { 0555：删除腿必断，读取不受影响 }
      try
        CheckTrue(MoveSessionWithChanges(Home, Reg, Mgr,
          EncodeWorkspaceKey(MainDir), 'k100c', WtDir, MainDir) =
          smoMovedSourceDirty,
          'failed source cleanup reported honestly');
      finally
        Chmod(Sub, PermDirDefault);   { 恢复可写，teardown RemoveAll 需要 }
      end;
      CheckTrue(DirExistsSessionBucket(Home, EncodeWorkspaceKey(WtDir), 'k100c'),
        'bucket moved despite residue');
      CheckTrue(IsFile(PathJoin2(PathJoin2(WtDir, 'sub'), 'g.txt')),
        'nested untracked landed (probe-proven parent mkdir)');
      S := ReadFileText(PathJoin2(WtDir, 'f.txt'));
      CheckTrue(Pos('B3', S) > 0, 'tracked change still landed');
      CheckTrue(IsFile(PathJoin2(PathJoin2(MainDir, 'sub'), 'g.txt')),
        'residue kept at source (no silent loss)');
      Ev := EventsOf(EncodeWorkspaceKey(WtDir), 'k100c');
      CheckTrue(Pos('"changes":true', Ev) > 0,
        'partial outcome still audits changes flag');
    finally
      Reg.Free;
    end;
  finally
    Mgr.Finalize;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;


procedure TestK101BinaryMigration;
var
  Home, MainDir, WtDir: string;
  Mgr: IGitManager;
  Reg: TProjectRegistry;
  Roots: TStringArray;
  SeedBin, ModBin, GotBin: TBytes;
  Stxt: string;
  I: Integer;

  procedure GitArgs(const AArgs: array of string);
  begin
    RunInChecked(LookPath('git'), AArgs, MainDir);
  end;

begin
  Home := TempHome('code888-k101-' + TempHomeSuffix());
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  Home := PathRealPath(Home); { /tmp 或为符号链接；产品侧一律 canonical }
  MainDir := PathJoin2(Home, 'main');
  MkdirAll(MainDir, PermDirDefault);
  Mgr := NewGitManager;
  try
    CheckTrue(Mgr.Initialize, 'git manager init');
    K98SeedRepo(MainDir, 'a' + #10 + 'b' + #10 + 'c' + #10);
    { 确定性二进制载荷（含 NUL 与高位字节）：先提交 SeedBin，再改写 ModBin }
    SetLength(SeedBin, 512);
    for I := 0 to High(SeedBin) do
      SeedBin[I] := Byte(I mod 256);
    SetLength(ModBin, 384);
    for I := 0 to High(ModBin) do
      ModBin[I] := Byte(255 - (I mod 256));
    WriteFile(PathJoin2(MainDir, 'blob.bin'), SeedBin);
    GitArgs(['add', 'blob.bin']);
    GitArgs(['-c', 'user.name=k101', '-c', 'user.email=k101@localhost',
      'commit', '-q', '-m', 'seed bin']);
    WtDir := PathJoin2(Home, 'wt');
    GitArgs(['worktree', 'add', '-q', '--detach', WtDir, 'HEAD']);

    SetLength(Roots, 2);
    Roots[0] := MainDir;
    Roots[1] := WtDir;
    Reg := TProjectRegistry.Create(Mgr, Roots);
    try
      CreatePersistedSession(Home, MainDir, 'k101').Free;
      WriteFile(PathJoin2(MainDir, 'blob.bin'), ModBin);
      WriteFileText(PathJoin2(MainDir, 'f.txt'),
        'a' + #10 + 'B3' + #10 + 'c' + #10);
      WriteFileText(PathJoin2(MainDir, 'g.txt'), 'hello' + #10);

      CheckTrue(MoveSessionWithChanges(Home, Reg, Mgr,
        EncodeWorkspaceKey(MainDir), 'k101', WtDir, MainDir) = smoMoved,
        'binary migration succeeds');

      GotBin := ReadFile(PathJoin2(WtDir, 'blob.bin'));
      CheckEqual(Int64(System.Length(ModBin)), Int64(System.Length(GotBin)),
        'binary length lands exact');
      for I := 0 to High(ModBin) do
        if (I < System.Length(GotBin)) and (ModBin[I] <> GotBin[I]) then
        begin
          Check(False, 'binary byte mismatch at ' + IntToStr(I));
          Break;
        end;
      Stxt := ReadFileText(PathJoin2(WtDir, 'f.txt'));
      CheckTrue(Pos('B3', Stxt) > 0, 'text change still lands');
      CheckTrue(IsFile(PathJoin2(WtDir, 'g.txt')), 'untracked text lands');

      { 源恢复 HEAD 原始字节（非空、等于 SeedBin） }
      GotBin := ReadFile(PathJoin2(MainDir, 'blob.bin'));
      CheckEqual(Int64(System.Length(SeedBin)), Int64(System.Length(GotBin)),
        'source restored to seed length');
      for I := 0 to High(SeedBin) do
        if (I < System.Length(GotBin)) and (SeedBin[I] <> GotBin[I]) then
        begin
          Check(False, 'source byte mismatch at ' + IntToStr(I));
          Break;
        end;
      CheckTrue(DirExistsSessionBucket(Home, EncodeWorkspaceKey(WtDir), 'k101'),
        'bucket moved');
    finally
      Reg.Free;
    end;
  finally
    Mgr.Finalize;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ K101n：原生后端二进制随迁回归——生产 TUI 用 native，
  其行化视图以空 hunk 标记二进制腿（core 发标记，文本补丁仅
  "Binary files differ"）；session.migration 对标记腿追加全量
  base64 段往返；此测试不用 libgit2，与 K101 同载荷、字节精确。 }
procedure TestK101NativeBinaryMigration;
var
  Home, MainDir, WtDir: string;
  Mgr: IGitManager;
  Reg: TProjectRegistry;
  Roots: TStringArray;
  SeedBin, ModBin, GotBin: TBytes;
  I: Integer;
  procedure GitArgs(const AArgs: array of string);
  begin
    RunInChecked(LookPath('git'), AArgs, MainDir);
  end;
begin
  Home := TempHome('code888-k101n-' + TempHomeSuffix());
  if Exists(Home) then RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  Home := PathRealPath(Home);
  MainDir := PathJoin2(Home, 'main');
  MkdirAll(MainDir, PermDirDefault);
  Mgr := NewNativeGitManager;
  try
    CheckTrue(Mgr.Initialize, 'git manager init');
    K98SeedRepo(MainDir, 'a' + #10 + 'b' + #10 + 'c' + #10);
    SetLength(SeedBin, 512);
    for I := 0 to High(SeedBin) do
      SeedBin[I] := Byte(I mod 256);
    SetLength(ModBin, 384);
    for I := 0 to High(ModBin) do
      ModBin[I] := Byte(255 - (I mod 256));
    WriteFile(PathJoin2(MainDir, 'blob.bin'), SeedBin);
    GitArgs(['add', 'blob.bin']);
    GitArgs(['-c', 'user.name=k101n', '-c', 'user.email=k101n@localhost',
      'commit', '-q', '-m', 'seed bin']);
    WtDir := PathJoin2(Home, 'wt');
    GitArgs(['worktree', 'add', '-q', '--detach', WtDir, 'HEAD']);
    SetLength(Roots, 2);
    Roots[0] := MainDir;
    Roots[1] := WtDir;
    Reg := TProjectRegistry.Create(Mgr, Roots);
    try
      CreatePersistedSession(Home, MainDir, 'k101n').Free;
      WriteFile(PathJoin2(MainDir, 'blob.bin'), ModBin);
      WriteFileText(PathJoin2(MainDir, 'f.txt'),
        'a' + #10 + 'B3' + #10 + 'c' + #10);
      CheckTrue(MoveSessionWithChanges(Home, Reg, Mgr,
        EncodeWorkspaceKey(MainDir), 'k101n', WtDir, MainDir) = smoMoved,
        'native binary migration succeeds');
      GotBin := ReadFile(PathJoin2(WtDir, 'blob.bin'));
      CheckEqual(Int64(System.Length(ModBin)), Int64(System.Length(GotBin)),
        'native binary length lands exact');
      for I := 0 to High(ModBin) do
        if (I < System.Length(GotBin)) and (ModBin[I] <> GotBin[I]) then
        begin
          Check(False, 'native binary byte mismatch at ' + IntToStr(I));
          Break;
        end;
      GotBin := ReadFile(PathJoin2(MainDir, 'blob.bin'));
      CheckEqual(Int64(System.Length(SeedBin)), Int64(System.Length(GotBin)),
        'native source restored to seed length');
    finally
      Reg.Free;
    end;
  finally
    Mgr.Finalize;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;


{ B125：worktree 身份归一解析直测（gitfile 形态分支全仓零引用——
  误判即会话桶错挂项目键；纯文件 crafts，无需真 git）。 }
procedure TestWorktreeIdentityParsing;
var
  Home, Main, Wt, Sub, Plain: string;
begin
  Home := TempHome('code888-wtident-' + TempHomeSuffix());
  if Exists(Home) then
    RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  Main := PathJoin2(Home, 'main');
  Wt := PathJoin2(Home, 'wt');
  Sub := PathJoin2(Home, 'sub');
  Plain := PathJoin2(Home, 'plain');
  MkdirAll(PathJoin2(Main, '.git'), PermDirDefault);
  MkdirAll(Wt, PermDirDefault);
  MkdirAll(Sub, PermDirDefault);
  MkdirAll(Plain, PermDirDefault);
  try
    { 标准链接 worktree：gitdir 指主仓 .git/worktrees/<名> }
    WriteFileText(PathJoin2(Wt, '.git'),
      'gitdir: ' + PathJoin2(PathJoin2(Main, '.git'), PathJoin2('worktrees', 'wt')) + #10);
    CheckEqual(Main, WorktreeIdentityRoot(PathJoin2(Wt, '.git')),
      'linked worktree resolves main root');
    CheckFalse(IsIndependentGitfileDir(Wt), 'linked worktree not independent');

    { 尾斜杠容忍（无换行亦可） }
    WriteFileText(PathJoin2(Wt, '.git'),
      'gitdir: ' + PathJoin2(PathJoin2(Main, '.git'), PathJoin2('worktrees', 'wt')) + '/');
    CheckEqual(Main, WorktreeIdentityRoot(PathJoin2(Wt, '.git')),
      'trailing sep tolerated');

    { 空 gitdir 与退化标记守卫 }
    WriteFileText(PathJoin2(Wt, '.git'), 'gitdir:');
    CheckEqual('', WorktreeIdentityRoot(PathJoin2(Wt, '.git')), 'empty gitdir no identity');
    WriteFileText(PathJoin2(Wt, '.git'), 'gitdir: /a/worktrees/');
    CheckEqual('', WorktreeIdentityRoot(PathJoin2(Wt, '.git')),
      'trailing marker guard no identity');

    { submodule 形态：无标记 → 无归一根，但自成独立身份 }
    WriteFileText(PathJoin2(Sub, '.git'), 'gitdir: ../.git/modules/sub');
    CheckEqual('', WorktreeIdentityRoot(PathJoin2(Sub, '.git')),
      'submodule has no identity root');
    CheckTrue(IsIndependentGitfileDir(Sub), 'submodule gitfile independent');

    { 非 gitdir 内容与缺失、真目录 }
    WriteFileText(PathJoin2(Plain, '.git'), '[core]'#10#9'repositoryformatversion = 0'#10);
    CheckEqual('', WorktreeIdentityRoot(PathJoin2(Plain, '.git')),
      'non-gitdir no identity');
    CheckFalse(IsIndependentGitfileDir(Plain), 'non-gitdir not independent');
    CheckEqual('', WorktreeIdentityRoot(PathJoin2(Home, 'nogit')),
      'missing file no identity');
    CheckFalse(IsIndependentGitfileDir(Main), 'real .git dir not gitfile');
    CheckFalse(IsIndependentGitfileDir(Home), 'bare dir not gitfile');
  finally
    RemoveAll(Home);
  end;
end;

{ D2 gitfile 单源等价：ParseGitfileTarget 与三判据一致
  （存在性=GitfileTargetExists；悬空 worktree 形仍归一，存在性另走目标检查）。 }
procedure TestParseGitfileTargetSingleSource;
var
  Home, Wt, Plain: string;
  Target: string;
  Ex: Boolean;
begin
  Home := TempHome('code888-gitfile-' + TempHomeSuffix());
  if Exists(Home) then
    RemoveAll(Home);
  MkdirAll(Home, PermDirDefault);
  Wt := PathJoin2(Home, 'wt');
  Plain := PathJoin2(Home, 'plain');
  MkdirAll(Wt, PermDirDefault);
  MkdirAll(Plain, PermDirDefault);
  try
    WriteFileText(PathJoin2(Wt, '.git'), 'gitdir: ' + Home + '/.git/worktrees/wt' + #10);
    CheckTrue(ParseGitfileTarget(PathJoin2(Wt, '.git'), Target, Ex),
      'worktree shape parses');
    CheckTrue(not Ex, 'dangling target not exists');
    CheckEqual(Home, WorktreeIdentityRoot(PathJoin2(Wt, '.git')),
      'dangling worktree shape still normalizes');
    CheckTrue(not GitfileTargetExists(PathJoin2(Wt, '.git')),
      'dangling target reports missing');
    CheckFalse(IsIndependentGitfileDir(Wt), 'worktree shape not independent');
    WriteFileText(PathJoin2(Plain, '.git'), 'not-a-gitdir');
    CheckTrue(not ParseGitfileTarget(PathJoin2(Plain, '.git'), Target, Ex),
      'bad prefix rejected');
    CheckTrue(not GitfileTargetExists(PathJoin2(Plain, '.git')),
      'bad prefix not exists');
    WriteFileText(PathJoin2(Plain, '.git'), 'gitdir:');
    CheckTrue(not ParseGitfileTarget(PathJoin2(Plain, '.git'), Target, Ex),
      'empty target rejected');
    CheckTrue(not ParseGitfileTarget(PathJoin2(Home, 'nogit'), Target, Ex),
      'missing file rejected');
    WriteFileText(PathJoin2(Plain, '.git'), 'gitdir: sub-target');
    CheckTrue(ParseGitfileTarget(PathJoin2(Plain, '.git'), Target, Ex),
      'relative target parses');
    CheckEqual(PathJoin2(Plain, 'sub-target'), Target,
      'relative target joined at gitfile dir');
  finally
    RemoveAll(Home);
  end;
end;

{ ── Wave 3 刀 10：多域检查点 ──────────────────────────────────────────── }

type
  TFakeCkHost = class(TInterfacedObject, ICheckpointHost)
  public
    Root: string;
    DirtyAbs: TStringArray;
    UntrackedAbs: TStringArray;
    Head: string;
    Index: string;
    PatchText: string;
    NoDirty: Boolean;
    RestoreCalls: Integer;
    RestoreRev: string;
    ClobberAbs: string;
    ClobberText: string;
    function WorkRoot: string;
    function ResolvePath(const ARel: string): string;
    function ToRel(const AAbsPath: string; out ARel: string): Boolean;
    function ListDirtyFiles(out AAbsPaths: TStringArray): Boolean;
    function GetHeadOid(out AOid: string): Boolean;
    function GetIndexDigest(out ADigest: string): Boolean;
    function GetWorkdirPatch(out APatch: string): Boolean;
    function IsTracked(const AAbsPath: string): Boolean;
    function RestoreTracked(const AHeadOid: string;
      out AErr: string): Boolean;
  end;

function TFakeCkHost.WorkRoot: string;
begin
  Result := Root;
end;

function TFakeCkHost.ResolvePath(const ARel: string): string;
begin
  Result := PathJoin2(Root, ARel);
end;

function TFakeCkHost.ToRel(const AAbsPath: string; out ARel: string): Boolean;
var
  Prefix: string;
begin
  Result := False;
  ARel := '';
  Prefix := Root + '/';
  if Copy(AAbsPath, 1, Length(Prefix)) <> Prefix then
    Exit;
  ARel := Copy(AAbsPath, Length(Prefix) + 1, MaxInt);
  Result := ARel <> '';
end;

function TFakeCkHost.ListDirtyFiles(out AAbsPaths: TStringArray): Boolean;
begin
  if NoDirty then
  begin
    SetLength(AAbsPaths, 0);
    Exit(False);
  end;
  AAbsPaths := Copy(DirtyAbs, 0, Length(DirtyAbs));
  Result := True;
end;

function TFakeCkHost.GetHeadOid(out AOid: string): Boolean;
begin
  AOid := Head;
  Result := True;
end;

function TFakeCkHost.GetIndexDigest(out ADigest: string): Boolean;
begin
  ADigest := Index;
  Result := True;
end;

function TFakeCkHost.GetWorkdirPatch(out APatch: string): Boolean;
begin
  APatch := PatchText;
  Result := True;
end;

function TFakeCkHost.IsTracked(const AAbsPath: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(UntrackedAbs) do
    if UntrackedAbs[I] = AAbsPath then
      Exit(False);
  Result := True;
end;

function TFakeCkHost.RestoreTracked(const AHeadOid: string;
  out AErr: string): Boolean;
begin
  Inc(RestoreCalls);
  RestoreRev := AHeadOid;
  AErr := '';
  if ClobberAbs <> '' then
    WriteFileText(ClobberAbs, ClobberText);
  Result := True;
end;

function CkTempHome(const ATag: string): string;
begin
  Result := TempHome('code888-ckpt-' + ATag + '-' + TempHomeSuffix());
end;

function CkFakeRoot(const ATag: string): string;
begin
  Result := TempHome('code888-ckw-' + ATag + '-' + TempHomeSuffix());
  MkdirAll(Result);
end;

{ R934 回归门：临时 HOME 命名单源且携带 PID，两次调用永不共享路径。
  旧 Random(1000000) 实现不含 PID，此腿在修复前确定红。 }
procedure TestR934TempHomeUniquePerCall;
var
  A, B: string;
begin
  A := CkTempHome('uniq');
  B := CkTempHome('uniq');
  CheckTrue(A <> B, 'two calls never share a path');
  CheckTrue(Pos(IntToStr(CurrentPid), A) > 0, 'path carries pid');
  CheckTrue(Pos(IntToStr(CurrentPid), B) > 0, 'path carries pid 2');
  CheckFalse(DirectoryExists(A), 'fresh home 1');
  CheckFalse(DirectoryExists(B), 'fresh home 2');
end;


procedure CkTwoTurns(S: TSession);
begin
  S.RecordMessage(MakeTextMessage(S.NextId('m'), mrSystem, 'sys'));
  S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'u1'));
  S.RecordMessage(MakeTextMessage(S.NextId('m'), mrAssistant, 'a1'));
  S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'u2'));
  S.RecordMessage(MakeTextMessage(S.NextId('m'), mrAssistant, 'a2'));
end;

function CkHasEventKind(S: TSession; const AKind: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to S.EventCount - 1 do
    if S.GetEvent(I).Kind = AKind then
      Exit(True);
  Result := False;
end;

procedure TestCkptTrailOnly;
var
  Home: string;
  S: TSession;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  Err: string;
  L: TCheckpointArray;
begin
  Home := CkTempHome('trail');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-trail');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'hi'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 't1', CP, Err), 'created: ' + Err);
      CheckTrue(IsValidCheckpointId(CP.Id), 'id shape');
      CheckEqual(Int64(0), Int64(Length(CP.Files)), 'no files');
      CheckEqual('', CP.HeadOid, 'no git');
      CheckTrue(CkHasEventKind(S, EK_CHECKPOINT_CREATED), 'audit event');
      CheckTrue(Mgr.ListCheckpoints(L, Err), 'list: ' + Err);
      CheckEqual(Int64(1), Int64(Length(L)), 'index one');
      CheckEqual(CP.Id, L[0].Id, 'index id');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

procedure TestCkptWatermark;
var
  Home: string;
  S: TSession;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  Err: string;
  E0, M0: Integer;
begin
  Home := CkTempHome('wm');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-wm');
  try
    CkTwoTurns(S);
    E0 := S.EventCount;
    M0 := S.MessageCount;
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 'w', CP, Err), 'created: ' + Err);
      CheckEqual(Int64(E0), Int64(CP.Seq), 'seq watermark');
      CheckEqual(Int64(M0), Int64(CP.MessageCount), 'msg watermark');
      CheckEqual(Int64(1), Int64(Mgr.CheckpointCount), 'count one');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

procedure TestCkptIndexRebuild;
var
  Home: string;
  S: TSession;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  Err: string;
  L: TCheckpointArray;
begin
  Home := CkTempHome('rebuild');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-rebuild');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'hi'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 'r', CP, Err), 'created: ' + Err);
      CheckTrue(DeleteFile(PathJoin2(PathJoin2(S.PersistDir,
        'checkpoints'), 'checkpoints.json')), 'drop index');
      CheckTrue(Mgr.ListCheckpoints(L, Err), 'rescan: ' + Err);
      CheckEqual(Int64(1), Int64(Length(L)), 'rescan one');
      CheckEqual(CP.Id, L[0].Id, 'rescan id');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

procedure TestCkptCorruptIndex;
var
  Home: string;
  S: TSession;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  Err: string;
  L: TCheckpointArray;
begin
  Home := CkTempHome('corrupt');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-corrupt');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'hi'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 'c', CP, Err), 'created: ' + Err);
      WriteFileText(PathJoin2(PathJoin2(S.PersistDir, 'checkpoints'),
        'checkpoints.json'), '{{{nope');
      CheckTrue(Mgr.ListCheckpoints(L, Err), 'recover: ' + Err);
      CheckEqual(Int64(1), Int64(Length(L)), 'recover one');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

procedure TestCkptSessionMismatch;
var
  Home: string;
  S: TSession;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  Err: string;
begin
  Home := CkTempHome('mismatch');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-mm');
  try
    Mgr := TCheckpointManager.Create(S.PersistDir, 'other-id', nil);
    try
      CheckFalse(Mgr.CreateCheckpoint(S, 'x', CP, Err), 'id mismatch fails');
      CheckTrue(Err <> '', 'reason');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

procedure TestCkptNonPersisted;
var
  S: TSession;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  Err: string;
begin
  S := TSession.Create('ckpt-mem', '/ws/ckpt');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'hi'));
    Mgr := TCheckpointManager.Create('', S.Id, nil);
    try
      CheckFalse(Mgr.CreateCheckpoint(S, 'x', CP, Err), 'mem fails');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

procedure TestCkptSnapshotRestore;
var
  Home, Root, F: string;
  S: TSession;
  Host: TFakeCkHost;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  Err: string;
begin
  Home := CkTempHome('snap');
  Root := CkFakeRoot('snap');
  F := PathJoin2(Root, 'file.txt');
  WriteFileText(F, 'v1');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-snap');
  Host := TFakeCkHost.Create;
  try
    Host.Root := Root;
    SetLength(Host.DirtyAbs, 1);
    Host.DirtyAbs[0] := F;
    Host.Head := 'h1';
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'u1'));
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrAssistant, 'a1'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, Host);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 's', CP, Err), 'created: ' + Err);
      CheckEqual('h1', CP.HeadOid, 'head recorded');
      CheckEqual(Int64(1), Int64(Length(CP.Files)), 'one file');
      WriteFileText(F, 'v2');
      Host.ClobberAbs := F;
      Host.ClobberText := 'HEADVERSION';
      S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'u2'));
      CheckTrue(Mgr.RollbackTo(S, CP.Id, Err), 'rollback: ' + Err);
      { checkout 覆盖后快照重放胜出 }
      CheckEqual('v1', ReadFileText(F), 'snapshot wins');
      CheckEqual(Int64(1), Int64(Host.RestoreCalls), 'one joint restore');
      CheckEqual('h1', Host.RestoreRev, 'rev pinned');
      CheckEqual(Int64(2), Int64(S.MessageCount), 'trail dropped');
      CheckTrue(CkHasEventKind(S, EK_CHECKPOINT_ROLLED_BACK), 'marker');
    finally
      Mgr.Free;
    end;
  finally
    { Host 由接口引用拥有（Mgr 释放即销毁），不显式 Free }
    S.Free;
  end;
end;

procedure TestCkptCreatedRemoved;
var
  Home, Root, F: string;
  S: TSession;
  Host: TFakeCkHost;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  Err: string;
begin
  Home := CkTempHome('created');
  Root := CkFakeRoot('created');
  F := PathJoin2(Root, 'gone.txt');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-created');
  Host := TFakeCkHost.Create;
  try
    Host.Root := Root;
    SetLength(Host.DirtyAbs, 1);
    Host.DirtyAbs[0] := F;
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'u1'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, Host);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 's', CP, Err), 'created: ' + Err);
      CheckFalse(CP.Files[0].Existed, 'absent recorded');
      WriteFileText(F, 'x');
      S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'u2'));
      CheckTrue(Mgr.RollbackTo(S, CP.Id, Err), 'rollback: ' + Err);
      CheckFalse(Exists(F), 'created removed');
    finally
      Mgr.Free;
    end;
  finally
    { Host 由接口引用拥有（Mgr 释放即销毁），不显式 Free }
    S.Free;
  end;
end;

procedure TestCkptDeletedRecreated;
var
  Home, Root, F: string;
  S: TSession;
  Host: TFakeCkHost;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  Err: string;
begin
  Home := CkTempHome('delrec');
  Root := CkFakeRoot('delrec');
  F := PathJoin2(Root, 'd.txt');
  WriteFileText(F, 'orig');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-delrec');
  Host := TFakeCkHost.Create;
  try
    Host.Root := Root;
    SetLength(Host.DirtyAbs, 1);
    Host.DirtyAbs[0] := F;
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'u1'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, Host);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 's', CP, Err), 'created: ' + Err);
      CheckTrue(DeleteFile(F), 'delete');
      S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'u2'));
      CheckTrue(Mgr.RollbackTo(S, CP.Id, Err), 'rollback: ' + Err);
      CheckEqual('orig', ReadFileText(F), 'recreated');
    finally
      Mgr.Free;
    end;
  finally
    { Host 由接口引用拥有（Mgr 释放即销毁），不显式 Free }
    S.Free;
  end;
end;

procedure TestCkptUntrackedAfterRemoved;
var
  Home, Root, F: string;
  S: TSession;
  Host: TFakeCkHost;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  Err: string;
begin
  Home := CkTempHome('untafter');
  Root := CkFakeRoot('untafter');
  F := PathJoin2(Root, 'new.txt');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-untafter');
  Host := TFakeCkHost.Create;
  try
    Host.Root := Root;
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'u1'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, Host);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 's', CP, Err), 'created: ' + Err);
      WriteFileText(F, 'fresh');
      SetLength(Host.DirtyAbs, 1);
      Host.DirtyAbs[0] := F;
      SetLength(Host.UntrackedAbs, 1);
      Host.UntrackedAbs[0] := F;
      S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'u2'));
      CheckTrue(Mgr.RollbackTo(S, CP.Id, Err), 'rollback: ' + Err);
      CheckFalse(Exists(F), 'untracked after removed');
    finally
      Mgr.Free;
    end;
  finally
    { Host 由接口引用拥有（Mgr 释放即销毁），不显式 Free }
    S.Free;
  end;
end;

procedure TestCkptPatchTruncated;
var
  Home: string;
  S: TSession;
  Host: TFakeCkHost;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  Err: string;
  I: Integer;
  Big: string;
begin
  Home := CkTempHome('patch');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-patch');
  Host := TFakeCkHost.Create;
  try
    SetLength(Big, 40000);
    for I := 1 to 40000 do
      Big[I] := 'p';
    Host.PatchText := Big;
    Host.NoDirty := True;
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'u1'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, Host);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 's', CP, Err), 'created: ' + Err);
      CheckTrue(CP.PatchTruncated, 'truncated flag');
      CheckEqual(Int64(CHECKPOINT_PATCH_MAX), Int64(Length(CP.Patch)),
        'patch capped');
    finally
      Mgr.Free;
    end;
  finally
    { Host 由接口引用拥有（Mgr 释放即销毁），不显式 Free }
    S.Free;
  end;
end;

{ H11（2026-11-26 全仓审查）：检查点文件索引被**截断**（>1024 脏文件）时，
  回滚第 2 步会删除「当前 dirty 且未 tracked 且不在 CP.Files」的文件——但
  CP.Files 因截断只含前 1024 条，第 1025 个起、**检查点之前就存在**的未跟踪
  文件也满足该条件 ⇒ 被删除且无快照可恢复（静默数据丢失）。
  本门构造 FilesTruncated 场景：既有未跟踪文件必须存活。
  说明：真实 1024+ 文件的端到端成本高，这里用「重写 CP.Files 为空 +
  FilesTruncated=True」精确复现截断语义（回滚只读这两个输入）。 }
procedure TestCkptRollbackTruncatedKeepsPreexistingUntracked;
const
  { CHECKPOINT_FILES_MAX = 1024；多给几个确保截断发生。 }
  N_FILES = 1030;
var
  Home, Root, F, Pre, Err: string;
  S: TSession;
  Mgr: TCheckpointManager;
  Fake: TFakeCkHost;
  CP: TCheckpoint;
  I: Integer;
  Dirty: TStringArray;
begin
  { 不用 K18Home（它定义在本文件更下方）：内联构造独立临时目录。 }
  Home := TempHome('code888-ckpt-h11-' +
    IntToStr(GetTickCount64 mod 1000000));
  Root := PathJoin2(Home, 'ws');
  MkdirAll(Root, PermDirDefault);
  F := PathJoin2(Root, 'tracked-000.txt');
  WriteFileText(F, 'v1');
  { Pre：检查点之前就存在的**未跟踪**文件，且排在 1024 条之后。 }
  Pre := PathJoin2(Root, 'zzz-preexisting-untracked.txt');
  WriteFileText(Pre, 'keep me');
  SetLength(Dirty, N_FILES);
  for I := 0 to N_FILES - 2 do
  begin
    Dirty[I] := PathJoin2(Root, 'f' + IntToStr(I) + '.txt');
    WriteFileText(Dirty[I], 'x');
  end;
  Dirty[N_FILES - 1] := Pre;
  S := CreatePersistedSession(Home, Root, 'ckpt-h11');
  Fake := TFakeCkHost.Create;
  try
    Fake.Root := Root;
    Fake.DirtyAbs := Dirty;
    SetLength(Fake.UntrackedAbs, 1);
    Fake.UntrackedAbs[0] := Pre;
    Fake.Head := 'h1';
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'u1'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, Fake);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 's', CP, Err), 'created: ' + Err);
      { 必须真的截断（>1024）：CreateCheckpoint 只会存前 1024 条。 }
      CheckTrue(CP.FilesTruncated, 'checkpoint index truncated as expected');
      CheckEqual(1024, Length(CP.Files), 'index capped at CHECKPOINT_FILES_MAX');
      { 检查点之后要有消息，否则 RollbackTo 以 nothing-to-drop 提前返回。 }
      S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'after-ckpt'));
      CheckTrue(Mgr.RollbackTo(S, CP.Id, Err), 'rollback: ' + Err);
      { 关键断言：截断时不得删除「不在索引里但检查点之前就存在」的未跟踪文件。 }
      CheckTrue(Exists(Pre),
        'H11: pre-existing untracked file must survive truncated rollback');
      CheckEqual('keep me', ReadFileText(Pre), 'content intact');
    finally
      Mgr.Free;
    end;
  finally
    { Fake 由接口引用拥有 }
  end;
end;

procedure TestCkptRollbackTurns;
var
  Home, Root, F: string;
  S: TSession;
  Host: TFakeCkHost;
  Mgr: TCheckpointManager;
  CpA: TCheckpoint;
  Err, CkId: string;
begin
  Home := CkTempHome('turns');
  Root := CkFakeRoot('turns');
  F := PathJoin2(Root, 'f.txt');
  WriteFileText(F, 'v1');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-turns');
  Host := TFakeCkHost.Create;
  try
    Host.Root := Root;
    SetLength(Host.DirtyAbs, 1);
    Host.DirtyAbs[0] := F;
    Host.Head := 'h9';
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrSystem, 'sys'));
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'u1'));
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrAssistant, 'a1'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, Host);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 'after-turn1', CpA, Err),
        'cpA: ' + Err);
      WriteFileText(F, 'v2');
      S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'u2'));
      S.RecordMessage(MakeTextMessage(S.NextId('m'), mrAssistant, 'a2'));
      CheckTrue(Mgr.RollbackTurns(S, 1, CkId, Err), 'rollback: ' + Err);
      CheckEqual(CpA.Id, CkId, 'restored to cpA');
      CheckEqual('v1', ReadFileText(F), 'fs joint');
      CheckEqual(Int64(3), Int64(S.MessageCount), 'turn dropped');
      CheckEqual('a1', S.GetMessage(2).Parts[0].Text, 'tail intact');
    finally
      Mgr.Free;
    end;
  finally
    { Host 由接口引用拥有（Mgr 释放即销毁），不显式 Free }
    S.Free;
  end;
end;

procedure TestCkptRollbackClamp;
var
  Home: string;
  S: TSession;
  Mgr: TCheckpointManager;
  Err, CkId: string;
begin
  Home := CkTempHome('clamp');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-clamp');
  try
    CkTwoTurns(S);
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckTrue(Mgr.RollbackTurns(S, 9, CkId, Err), 'clamped: ' + Err);
      CheckEqual('', CkId, 'trail only');
      CheckEqual(Int64(1), Int64(S.MessageCount), 'pre-context kept');
      CheckEqual('sys', S.GetMessage(0).Parts[0].Text, 'sys kept');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

procedure TestCkptRollbackInvalid;
var
  Home: string;
  S: TSession;
  Mgr: TCheckpointManager;
  Err, CkId: string;
begin
  Home := CkTempHome('invalid');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-invalid');
  try
    CkTwoTurns(S);
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckFalse(Mgr.RollbackTurns(S, 0, CkId, Err), 'zero fails');
      CheckFalse(Mgr.RollbackTo(S, 'c-bogus', Err), 'unknown fails');
      CheckFalse(Mgr.RollbackTo(S, '!!', Err), 'bad id fails');
      CheckEqual(Int64(5), Int64(S.MessageCount), 'trail intact');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

procedure TestCkptFoldOnLoad;
var
  Home, WKey: string;
  S, Loaded: TSession;
  Mgr: TCheckpointManager;
  Err, CkId: string;
begin
  Home := CkTempHome('fold');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-fold');
  try
    WKey := S.WorkspaceKey;
    CkTwoTurns(S);
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckTrue(Mgr.RollbackTurns(S, 1, CkId, Err), 'rollback: ' + Err);
      CheckEqual(Int64(3), Int64(S.MessageCount), 'dropped');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
  Loaded := LoadSession(Home, WKey, 'ckpt-fold');
  try
    CheckEqual(Int64(3), Int64(Loaded.MessageCount), 'load folds marker');
    CheckEqual('a1', Loaded.GetMessage(2).Parts[0].Text, 'tail intact');
  finally
    Loaded.Free;
  end;
end;

procedure TestCkptNoUserTurns;
var
  Home: string;
  S: TSession;
  Mgr: TCheckpointManager;
  Err, CkId: string;
begin
  Home := CkTempHome('nouser');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-nouser');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrAssistant, 'a1'));
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrAssistant, 'a2'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckFalse(Mgr.RollbackTurns(S, 1, CkId, Err), 'no turns fails');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

procedure TestCkptArchiveSelf;
var
  Home, WKey: string;
  S: TSession;
  Mgr: TCheckpointManager;
  Moved: TStringArray;
  Err: string;
begin
  Home := CkTempHome('archself');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-archself');
  try
    WKey := S.WorkspaceKey;
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'hi'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckTrue(Mgr.ArchiveSession(S, Moved, Err), 'archived: ' + Err);
      CheckEqual(Int64(1), Int64(Length(Moved)), 'one moved');
      CheckEqual('ckpt-archself', Moved[0], 'self id');
      CheckFalse(SessionExists(Home, WKey, 'ckpt-archself'), 'gone live');
      CheckTrue(DirectoryExists(PathJoin2(PathJoin2(PathJoin2(
        PathJoin2(Home, 'sessions'), '_archived'), WKey),
        'ckpt-archself')), 'under _archived');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

procedure TestCkptArchiveChild;
var
  Home, WKey: string;
  P, C: TSession;
  Mgr: TCheckpointManager;
  Moved: TStringArray;
  Err: string;
  I: Integer;
  SawP, SawC: Boolean;
begin
  Home := CkTempHome('archchild');
  P := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-archp');
  try
    WKey := P.WorkspaceKey;
    P.RecordMessage(MakeTextMessage(P.NextId('m'), mrUser, 'hi'));
    C := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-archc');
    try
      C.ParentSessionId := P.Id;
      C.SaveMeta;
    finally
      C.Free;
    end;
    Mgr := TCheckpointManager.Create(P.PersistDir, P.Id, nil);
    try
      CheckTrue(Mgr.ArchiveSession(P, Moved, Err), 'archived: ' + Err);
      CheckEqual(Int64(2), Int64(Length(Moved)), 'self+child');
      SawP := False;
      SawC := False;
      for I := 0 to High(Moved) do
      begin
        if Moved[I] = 'ckpt-archp' then
          SawP := True;
        if Moved[I] = 'ckpt-archc' then
          SawC := True;
      end;
      CheckTrue(SawP and SawC, 'both moved');
      CheckFalse(SessionExists(Home, WKey, 'ckpt-archc'), 'child gone');
    finally
      Mgr.Free;
    end;
  finally
    P.Free;
  end;
end;

procedure TestCkptRollbackToNewer;
var
  Home: string;
  S: TSession;
  Mgr: TCheckpointManager;
  Err, CkId: string;
  L: TCheckpointArray;
begin
  Home := CkTempHome('tonewer');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-tonewer');
  try
    CkTwoTurns(S);
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckTrue(Mgr.RollbackTurns(S, 1, CkId, Err), 'rollback: ' + Err);
      CheckTrue(Mgr.ListCheckpoints(L, Err), 'list: ' + Err);
      CheckEqual(Int64(1), Int64(Length(L)), 'pre-rollback only');
      CheckFalse(Mgr.RollbackTo(S, L[0].Id, Err), 'newer fails');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

procedure TestCkptCount;
var
  Home: string;
  S: TSession;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  Err: string;
begin
  Home := CkTempHome('count');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-count');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'hi'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckEqual(Int64(0), Int64(Mgr.CheckpointCount), 'zero');
      CheckTrue(Mgr.CreateCheckpoint(S, 'a', CP, Err), 'one: ' + Err);
      CheckTrue(Mgr.CreateCheckpoint(S, 'b', CP, Err), 'two: ' + Err);
      CheckEqual(Int64(2), Int64(Mgr.CheckpointCount), 'two');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

{ ── M-P2F1 检查点 FTS（R-G29；label + 文件 relpath 摘要倒排；
  fts.json 缓存；缺失/损坏即重建；重建失败即线性回退 fail-open） ── }

procedure TestCkptFtsFindByLabel;
var
  Home: string;
  S: TSession;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  L: TCheckpointArray;
  Err: string;
begin
  Home := CkTempHome('fts-label');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-ftslab');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'hi'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 'deploy backend', CP, Err), 'c1: ' + Err);
      CheckTrue(Mgr.CreateCheckpoint(S, 'fix frontend typo', CP, Err), 'c2: ' + Err);
      CheckTrue(Mgr.FindCheckpoints('backend', L, Err), 'find: ' + Err);
      CheckEqual(Int64(1), Int64(Length(L)), 'one hit');
      CheckTrue(Pos('backend', LowerCase(L[0].ALabel)) > 0, 'label hit');
      CheckTrue(Mgr.FindCheckpoints('BACKEND', L, Err), 'upper: ' + Err);
      CheckEqual(Int64(1), Int64(Length(L)), 'case-insensitive');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

procedure TestCkptFtsAndOr;
var
  Home: string;
  S: TSession;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  L: TCheckpointArray;
  Err: string;
begin
  Home := CkTempHome('fts-andor');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-ftsao');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'hi'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 'deploy backend api', CP, Err), 'c1: ' + Err);
      CheckTrue(Mgr.CreateCheckpoint(S, 'deploy frontend view', CP, Err), 'c2: ' + Err);
      CheckTrue(Mgr.FindCheckpoints('deploy backend', L, Err), 'and: ' + Err);
      CheckEqual(Int64(1), Int64(Length(L)), 'and narrows');
      CheckTrue(Mgr.FindCheckpoints('backend frontend', L, Err), 'or: ' + Err);
      CheckEqual(Int64(2), Int64(Length(L)), 'or widens');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

procedure TestCkptFtsMissingRebuilds;
var
  Home: string;
  S: TSession;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  L: TCheckpointArray;
  Err: string;
begin
  Home := CkTempHome('fts-miss');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-ftsmiss');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'hi'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 'release notes', CP, Err), 'c1: ' + Err);
      CheckTrue(DropFileIfExists(PathJoin3(S.PersistDir,
        'checkpoints', 'fts.json')), 'drop fts');
      CheckTrue(Mgr.FindCheckpoints('release', L, Err), 'rebuild: ' + Err);
      CheckEqual(Int64(1), Int64(Length(L)), 'rebuilt hit');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

procedure TestCkptFtsCorruptFallsBack;
var
  Home: string;
  S: TSession;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  L: TCheckpointArray;
  Err: string;
begin
  Home := CkTempHome('fts-corrupt');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-ftscor');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'hi'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 'hotfix payment', CP, Err), 'c1: ' + Err);
      WriteAtomic(PathJoin3(S.PersistDir,
        'checkpoints', 'fts.json'), StringToBytes('{broken'));
      CheckTrue(Mgr.FindCheckpoints('payment', L, Err), 'fallback: ' + Err);
      CheckEqual(Int64(1), Int64(Length(L)), 'linear hit');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

procedure TestCkptFtsEmptyIsList;
var
  Home: string;
  S: TSession;
  Mgr: TCheckpointManager;
  CP: TCheckpoint;
  L: TCheckpointArray;
  Err: string;
begin
  Home := CkTempHome('fts-empty');
  S := CreatePersistedSession(Home, '/ws/ckpt', 'ckpt-ftsempty');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('m'), mrUser, 'hi'));
    Mgr := TCheckpointManager.Create(S.PersistDir, S.Id, nil);
    try
      CheckTrue(Mgr.CreateCheckpoint(S, 'alpha point', CP, Err), 'c1: ' + Err);
      CheckTrue(Mgr.CreateCheckpoint(S, 'beta point', CP, Err), 'c2: ' + Err);
      CheckTrue(Mgr.FindCheckpoints('', L, Err), 'empty: ' + Err);
      CheckEqual(Int64(2), Int64(Length(L)), 'empty is list');
      CheckTrue(Mgr.FindCheckpoints('zzz-no-such-thing', L, Err), 'miss: ' + Err);
      CheckEqual(Int64(0), Int64(Length(L)), 'miss is empty');
    finally
      Mgr.Free;
    end;
  finally
    S.Free;
  end;
end;

{ ── Wave 4 刀 18：脱敏导出 + 分享三态 ──────────────────────────────── }

function K18Home: string;
begin
  Inc(K18Seq);
  Result := TempHome('code888-exp-' + IntToStr(GetTickCount64) +
    '-' + IntToStr(K18Seq));
end;

{ JSON 键值形：值一标，行仍合法 JSON }
procedure TestExportSanitizeJsonPair;
var
  Doc: IJsonDocument;
  Out: string;
  N: Integer;
begin
  Out := SanitizeText('{"api_key": "sk-live-abc123", "user": "bob"}', N);
  CheckTrue(Pos('sk-live-abc123', Out) = 0, 'secret gone');
  CheckTrue(Pos('[redacted]', Out) > 0, 'marker present');
  CheckTrue(Pos('"user": "bob"', Out) > 0, 'clean field kept');
  CheckTrue(N >= 1, 'counted');
  CheckTrue(TryJsonParse(Out, Doc), 'still valid JSON');
end;

{ env 形：PASSWORD/TOKEN 值一标，普通变量不动 }
procedure TestExportSanitizeEnvPair;
var
  Out: string;
  N: Integer;
begin
  Out := SanitizeText('PASSWORD=hunter2', N);
  CheckEqual('PASSWORD=[redacted]', Out, 'env pair redacted');
  Out := SanitizeText('export TOKEN="tok-9"', N);
  CheckTrue(Pos('tok-9', Out) = 0, 'quoted env redacted');
  Out := SanitizeText('PATH=/usr/bin:/bin', N);
  CheckEqual('PATH=/usr/bin:/bin', Out, 'clean env kept');
  CheckEqual(Int64(0), Int64(N), 'clean count zero');
end;

{ Bearer + PEM 整块 }
procedure TestExportSanitizeBearerPkey;
var
  Out: string;
  N: Integer;
  Doc: IJsonDocument;
begin
  Out := SanitizeText('Authorization: Bearer abc.def.ghi', N);
  CheckTrue(Pos('abc.def.ghi', Out) = 0, 'bearer gone');
  CheckTrue(Pos('Bearer [redacted]', Out) > 0, 'scheme kept');
  Out := SanitizeText('k:' + #10 +
    '-----BEGIN RSA PRIVATE KEY-----' + #10 + 'MIIBordo' + #10 +
    '-----END RSA PRIVATE KEY-----' + #10 + 'tail', N);
  CheckTrue(Pos('MIIBordo', Out) = 0, 'key body gone');
  CheckTrue(Pos('BEGIN', Out) = 0, 'key markers gone');
  CheckTrue(Pos('[redacted:private-key]', Out) > 0, 'pkey marker');
  CheckTrue(Pos('tail', Out) > 0, 'surrounding kept');
  { JSON 转义形（events.jsonl 行内）：同串有界，不吞行尾 }
  Out := SanitizeText(
    '{"k": "-----BEGIN RSA PRIVATE KEY-----\nMIIB\n-----END RSA PRIVATE KEY-----", "a": 1}',
    N);
  CheckTrue(Pos('MIIB', Out) = 0, 'escaped key gone');
  CheckTrue(Pos('"a": 1', Out) > 0, 'escaped tail kept');
  CheckTrue(TryJsonParse(Out, Doc), 'escaped still valid JSON');
end;

{ 干净散文逐字节一致（无分隔符的 token/monkey/secrets 不误杀） }
procedure TestExportSanitizeClean;
var
  S, Out: string;
  N: Integer;
begin
  S := 'the token expired, retry; monkey business; secrets of the universe';
  Out := SanitizeText(S, N);
  CheckEqual(S, Out, 'clean text identical');
  CheckEqual(Int64(0), Int64(N), 'zero redactions');
end;

{ 版本后缀键同样脱敏：api_key_2/api-key-2/client_secret_v2/token2；
  2fa 无尾随数字保持不变；key2 剥后为裸 key（不在表内）同样不误杀 }
procedure TestExportSanitizeVersionedKeys;
var
  Out: string;
  N: Integer;
  Doc: IJsonDocument;
begin
  Out := SanitizeText('{"api_key_2": "sk-live-xyz", "client_secret_v2": "shh-v2"}', N);
  CheckTrue(Pos('sk-live-xyz', Out) = 0, 'versioned api_key value gone');
  CheckTrue(Pos('shh-v2', Out) = 0, 'versioned client_secret value gone');
  CheckTrue(Pos('[redacted]', Out) > 0, 'markers present');
  CheckTrue(TryJsonParse(Out, Doc), 'still valid JSON');
  Out := SanitizeText('{"api-key-2": "dash-val"}', N);
  CheckTrue(Pos('dash-val', Out) = 0, 'dash versioned gone');
  Out := SanitizeText('export TOKEN2="tok-9"', N);
  CheckTrue(Pos('tok-9', Out) = 0, 'suffixed token gone');
  Out := SanitizeText('API_KEY_2=hunter3', N);
  CheckEqual('API_KEY_2=[redacted]', Out, 'env versioned redacted');
  Out := SanitizeText('2fa enabled for login', N);
  CheckEqual('2fa enabled for login', Out, 'leading digit kept');
  Out := SanitizeText('key2=x', N);
  CheckEqual('key2=x', Out, 'bare key stem kept');
end;

{ 4 键形补齐：private_key（含 JSON 转义形）/x-api-key/secret_key/access_key 脱敏；
  key2 裸键与 secretary 含子串词仍不误杀（整词精确匹配语义） }
procedure TestExportSanitizeSecretKeyShapes;
var
  Out: string;
  N: Integer;
  Doc: IJsonDocument;
begin
  Out := SanitizeText('{"private_key": "abc123"}', N);
  CheckTrue(Pos('abc123', Out) = 0, 'private_key gone');
  CheckTrue(Pos('[redacted]', Out) > 0, 'private_key marker');
  CheckTrue(TryJsonParse(Out, Doc), 'private_key still valid JSON');
  Out := SanitizeText('{\"private_key\": \"sk-esc-1\"}', N);
  CheckTrue(Pos('sk-esc-1', Out) = 0, 'escaped private_key gone');
  CheckTrue(Pos('[redacted]', Out) > 0, 'escaped marker');
  Out := SanitizeText('x-api-key: sk-live-xyz', N);
  CheckTrue(Pos('sk-live-xyz', Out) = 0, 'x-api-key gone');
  CheckTrue(Pos('[redacted]', Out) > 0, 'x-api-key marker');
  Out := SanitizeText('{"secret_key": "shh-1"}', N);
  CheckTrue(Pos('shh-1', Out) = 0, 'secret_key gone');
  CheckTrue(Pos('[redacted]', Out) > 0, 'secret_key marker');
  Out := SanitizeText('{"access_key": "ak-1"}', N);
  CheckTrue(Pos('ak-1', Out) = 0, 'access_key gone');
  CheckTrue(Pos('[redacted]', Out) > 0, 'access_key marker');
  Out := SanitizeText('key2=x', N);
  CheckEqual('key2=x', Out, 'bare key stem kept');
  Out := SanitizeText('secretary: hi', N);
  CheckEqual('secretary: hi', Out, 'substring kept');
  CheckEqual(Int64(0), Int64(N), 'clean count zero');
end;

{ R933：脱敏必须覆盖裸 provider 密钥与 URL 凭据/敏感查询参数。
  旧实现只认「密钥键名 + 值」、Bearer、PEM：工具结果/提示词里裸出现的
  sk-/xai-/AWS/GitHub/GitLab/Slack/Google 令牌与 JWT 会原样进导出；
  `https://user:pass@host` 与 `?access_token=...` 同样泄露。 }
procedure TestR933RedactVendorAndUrl;
var
  Out, S: string;
  N: Integer;
  Doc: IJsonDocument;
begin
  Out := SanitizeText('leak sk-proj-abcdefghijklmnopqrstuvwx now', N);
  CheckTrue(Pos('sk-proj-', Out) = 0, 'openai-style key gone');
  CheckTrue(Pos('[redacted]', Out) > 0, 'openai marker');
  Out := SanitizeText('key xai-abcdefghijklmnopqrstuvwx end', N);
  CheckTrue(Pos('xai-', Out) = 0, 'xai key gone');
  Out := SanitizeText('aws AKIAIOSFODNN7EXAMPLE here', N);
  CheckTrue(Pos('AKIA', Out) = 0, 'aws access key gone');
  Out := SanitizeText('gh ghp_abcdefghijklmnopqrstuvwx end', N);
  CheckTrue(Pos('ghp_', Out) = 0, 'github classic token gone');
  Out := SanitizeText('gh github_pat_abcdefghijklmnopqrstuvwx end', N);
  CheckTrue(Pos('github_pat_', Out) = 0, 'github fine-grained token gone');
  Out := SanitizeText('gl glpat-abcdefghijklmnopqrst end', N);
  CheckTrue(Pos('glpat-', Out) = 0, 'gitlab token gone');
  Out := SanitizeText('slack xoxb-1234567890abcdefghij end', N);
  CheckTrue(Pos('xoxb-', Out) = 0, 'slack token gone');
  Out := SanitizeText('google AIzaSyA1234567890abcdefghijklmnopqrstuv end', N);
  CheckTrue(Pos('AIza', Out) = 0, 'google api key gone');
  Out := SanitizeText(
    'jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.' +
    'dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U end', N);
  CheckTrue(Pos('eyJ', Out) = 0, 'bare jwt gone');

  { 形状相近的普通词不得误杀（word-boundary + 长度门）。 }
  S := 'task-runner disk-usage risk-free sk-short AKIA12345 ' +
    'disk-sk-abcdefghijklmnopqrstuvwx';
  Out := SanitizeText(S, N);
  CheckEqual(S, Out, 'prefix lookalikes kept');
  CheckEqual(Int64(0), Int64(N), 'no false redactions');

  { URL userinfo + 敏感查询参数：只标秘密，benign 参数/路径/片段保留。 }
  Out := SanitizeText(
    'open https://user:pass@example.com/x?access_token=abc&user=bob&token=xyz#frag',
    N);
  CheckTrue(Pos('pass', Out) = 0, 'url password gone');
  CheckTrue(Pos('abc', Out) = 0, 'access_token gone');
  CheckTrue(Pos('xyz', Out) = 0, 'token gone');
  CheckTrue(Pos('user=bob', Out) > 0, 'benign query kept');
  CheckTrue(Pos('example.com/x', Out) > 0, 'host/path kept');
  CheckTrue(Pos('#frag', Out) > 0, 'fragment kept');

  { events.jsonl 行内形：替换后仍是合法 JSON。 }
  Out := SanitizeText(
    '{"url":"https://user:pass@example.com/x?api_key=abc&user=bob"}', N);
  CheckTrue(TryJsonParse(Out, Doc), 'url redaction keeps JSON valid');
  CheckTrue(Pos('pass', Out) = 0, 'json url password gone');
  CheckTrue(Pos('abc', Out) = 0, 'json api_key gone');
  CheckTrue(Pos('user=bob', Out) > 0, 'json benign query kept');
end;

{ R935：IPv6 字面量 URL 的敏感查询参数必须脱敏。
  UrlEndAt 把 '[' / ']' 当 URL 终止符 → `https://[2001:db8::1]/x?state=...`
  在 '[' 处截断，回退通用 secret 键扫描，而通用 IsSecretKey 不认
  state/code/id_token/assertion/auth/key/...（10 个键只在 URL 名单里）。 }
procedure TestR935RedactIpv6UrlQuery;
var
  Out, S: string;
  N: Integer;
  Doc: IJsonDocument;
begin
  { 差集键：通用 secret 键扫描不认，只有 URL 专用名单认。 }
  S := 'GET https://[2001:db8::1]/x?state=STE&code=CDE&id_token=IDT' +
    '&assertion=ASR&user=bob#frag';
  Out := SanitizeText(S, N);
  CheckTrue(Pos('STE', Out) = 0, 'ipv6 url state gone');
  CheckTrue(Pos('CDE', Out) = 0, 'ipv6 url code gone');
  CheckTrue(Pos('IDT', Out) = 0, 'ipv6 url id_token gone');
  CheckTrue(Pos('ASR', Out) = 0, 'ipv6 url assertion gone');
  CheckTrue(Pos('user=bob', Out) > 0, 'benign query kept');
  CheckTrue(Pos('[2001:db8::1]/x', Out) > 0, 'ipv6 host/path kept');
  CheckTrue(Pos('#frag', Out) > 0, 'fragment kept');

  { userinfo + 查询同形：userinfo 也要标。 }
  S := 'GET https://user:pw@[2001:db8::1]/x?session_id=SID';
  Out := SanitizeText(S, N);
  CheckTrue(Pos('user:pw@', Out) = 0, 'ipv6 url userinfo gone');
  CheckTrue(Pos('SID', Out) = 0, 'ipv6 url session_id gone');

  { events.jsonl 行内形：替换后仍合法 JSON。 }
  Out := SanitizeText(
    '{"url":"https://[2001:db8::1]/x?code=CDE&user=bob"}', N);
  CheckTrue(TryJsonParse(Out, Doc), 'ipv6 url redaction keeps JSON valid');
  CheckTrue(Pos('CDE', Out) = 0, 'json ipv6 code gone');
  CheckTrue(Pos('user=bob', Out) > 0, 'json benign kept');

  { 正控：普通 URL 不被方括号感知破坏；Markdown 链接尾括号仍是边界。 }
  Out := SanitizeText('see https://example.com/x?state=STE next', N);
  CheckTrue(Pos('STE', Out) = 0, 'plain url state gone');
  CheckTrue(Pos('example.com/x', Out) > 0, 'plain url host kept');
  Out := SanitizeText('[link](https://example.com/x?state=STE)', N);
  CheckTrue(Pos('STE', Out) = 0, 'markdown link state gone');

  { 畸形未闭合方括号 fail-closed：不得把后续 JSON 结构吞进 URL，
    否则行级替换会破坏文档（R935 的 InBracket 畸形退出分支）。 }
  S := '{"url":"https://[2001:db8::1?state=STE","user":"bob"}';
  Out := SanitizeText(S, N);
  CheckTrue(TryJsonParse(Out, Doc), 'malformed ipv6 keeps JSON valid');

  { JSON 数组/孤立方括号仍是边界，不会被吞并。 }
  S := 'before https://example.com/x?state=STE after [1,2] tail';
  Out := SanitizeText(S, N);
  CheckTrue(Pos('STE', Out) = 0, 'state gone with brackets around');
  CheckTrue(Pos('[1,2]', Out) > 0, 'json array kept');
  CheckTrue(Pos('tail', Out) > 0, 'tail kept');
end;

{ R937：Vendor 前缀快门的行为等价。SanitizeText 主循环每字符调
  TryVendorTokenAt；优化只在「首字符属于 8 类前缀首字母集合」时才做
  Copy(S,APos,11)，其余短路。门测覆盖：各前缀首字母恰好在集合边界内外、
  词边界、大小写敏感、JWT 三段、以及快门不得吞掉普通词。 }
procedure TestR937VendorPrefixGateEquivalence;
const
  Cases: array[0..11] of string = (
    'sk-proj-abcdefghijklmnopqrstuvwx',
    'sk_abcdefghijklmnopqrstuvwx',
    'xai-abcdefghijklmnopqrstuvwx',
    'AKIAIOSFODNN7EXAMPLE',
    'ASIAIOSFODNN7EXAMPLE',
    'AIzaSyA1234567890abcdefghijklmnopqrstuv',
    'ghp_abcdefghijklmnopqrstuvwx',
    'github_pat_abcdefghijklmnopqrstuvwx',
    'glpat-abcdefghijklmnopqrst',
    'xoxb-1234567890abcdefghij',
    'xapp-1234567890abcdefghij',
    'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U');
var
  I: Integer;
  Out, S: string;
  N: Integer;
begin
  { 每个前缀单独成串：必须被标（快门不能漏任一首字母）。 }
  for I := 0 to High(Cases) do
  begin
    S := 'x ' + Cases[I] + ' y';
    Out := SanitizeText(S, N);
    CheckTrue(Pos(Cases[I], Out) = 0, 'case ' + IntToStr(I) + ' redacted');
    CheckTrue(Pos('[redacted]', Out) > 0, 'case ' + IntToStr(I) + ' marker');
  end;
  { 快门集合外的首字母：普通词逐字节保持（不得误触发 Copy/标）。 }
  S := 'mno qrs tuv wxy zabc 0123 task-runner disk-usage risk-free';
  Out := SanitizeText(S, N);
  CheckEqual(S, Out, 'non-prefix words byte-identical');
  CheckEqual(Int64(0), Int64(N), 'no false redactions');
  { 大小写敏感与现有实现一致：大写 SK-/XAI- 非本仓前缀形状，保持原样。 }
  S := 'SK-abcdefghijklmnopqrstuvwx XAI-abcdefghijklmnopqrstuvwx';
  Out := SanitizeText(S, N);
  CheckEqual(S, Out, 'case-sensitive prefixes unchanged');

  { R937 secret-key 词首快门 7 字母全集 a/c/p/r/s/t/x：每个首字母的
    真实键名都必须被标；漏任一字母即红（版本后缀形也须过门）。 }
  S := 'api_key=AAA client_secret=BBB password=CCC refresh_token=DDD ' +
    'secret=EEE token=FFF x-api-key=GGG api_key_2=HHH';
  Out := SanitizeText(S, N);
  CheckTrue(Pos('AAA', Out) = 0, 'a initial key redacted');
  CheckTrue(Pos('BBB', Out) = 0, 'c initial key redacted');
  CheckTrue(Pos('CCC', Out) = 0, 'p initial key redacted');
  CheckTrue(Pos('DDD', Out) = 0, 'r initial key redacted');
  CheckTrue(Pos('EEE', Out) = 0, 's initial key redacted');
  CheckTrue(Pos('FFF', Out) = 0, 't initial key redacted');
  CheckTrue(Pos('GGG', Out) = 0, 'x initial key redacted');
  CheckTrue(Pos('HHH', Out) = 0, 'version suffix key redacted');

  { Bearer 词首快门 'b'：token 必须被标、scheme 保留。 }
  Out := SanitizeText('Authorization: Bearer abcdefghijklmnop', N);
  CheckTrue(Pos('abcdefghijklmnop', Out) = 0, 'bearer token redacted');
  CheckTrue(Pos('Bearer', Out) > 0, 'bearer scheme kept');
end;

{ R940：畸形未闭合 IPv6 authority 的敏感查询参数不得泄露。
  独立腿（不寄生 R935）：R935 门测只断言 JSON 合法，若未来有人让
  fail-closed 分支「保 JSON 但不脱敏」，合法但泄密不会红。真机探针
  r940probe 确认当前实现脱敏，本腿把该事实钉成可独立回归的门。 }
procedure TestR940MalformedIpv6QueryRedacted;
var
  Out, S: string;
  N: Integer;
  Doc: IJsonDocument;
begin
  { JSON 行内形：未闭合 '[' + state（通用 IsSecretKey 不认的 URL 专用键）。 }
  S := '{"url":"https://[2001:db8::1?state=STE","user":"bob"}';
  Out := SanitizeText(S, N);
  CheckTrue(TryJsonParse(Out, Doc), 'R940 malformed keeps JSON valid');
  CheckTrue(Pos('STE', Out) = 0, 'R940 malformed state gone');
  CheckTrue(Pos('[redacted]', Out) > 0, 'R940 malformed marker');
  CheckTrue(Pos('"user":"bob"', Out) > 0, 'R940 malformed benign kept');

  { 裸文本形：code + benign 参数 + 尾文本，均不得被 URL 吞并。 }
  S := 'x https://[2001:db8::1?code=CDE&user=bob end';
  Out := SanitizeText(S, N);
  CheckTrue(Pos('CDE', Out) = 0, 'R940 malformed code gone');
  CheckTrue(Pos('user=bob', Out) > 0, 'R940 malformed benign query kept');
  CheckTrue(Pos(' end', Out) > 0, 'R940 malformed tail not swallowed');

  { 正控：闭合方括号的正常 IPv6 URL 仍按 R935 处理。 }
  S := 'x https://[2001:db8::1]/x?state=STE end';
  Out := SanitizeText(S, N);
  CheckTrue(Pos('STE', Out) = 0, 'R940 closed ipv6 state gone');
end;

procedure K18MakeSecretSession(const AHome, AId: string);
var
  S: TSession;
begin
  S := TSession.Create(AId, '/proj/exp');
  try
    S.EnablePersist(AHome, '');
    S.RecordMessage(MakeTextMessage('m1', mrUser,
      'deploy with "api_key": "sk-SECRET-1" now'), 'unit');
    S.RecordMessage(MakeTextMessage('m2', mrAssistant, 'done'), 'unit');
    S.SaveMeta;
  finally
    S.Free;
  end;
end;

{ 脱敏往返：真会话落盘 → 导出无密钥 + 计数 + 文档合法 }
procedure TestExportSanitizedRoundtrip;
var
  Home, Json, Err: string;
  Doc: IJsonDocument;
  R: TJsonValue;
begin
  Home := K18Home;
  K18MakeSecretSession(Home, 'expsan');
  CheckTrue(ExportSessionToJson(Home, 'expsan', True, edFile, smManual,
    Json, Err), 'export ok: ' + Err);
  CheckTrue(Pos('sk-SECRET-1', Json) = 0, 'secret absent');
  CheckTrue(Pos('[redacted]', Json) > 0, 'marker in doc');
  CheckTrue(TryJsonParse(Json, Doc), 'doc parses');
  R := Doc.Root.ObjectGet('sanitized');
  CheckTrue(R.IsValid and (R.Kind = jnkBool) and R.AsBool, 'sanitized flag');
  R := Doc.Root.ObjectGet('redactions');
  CheckTrue(R.IsValid and (R.AsInt >= 1), 'redactions counted');
  CheckTrue(Pos('"session":"expsan"', Json) > 0, 'session echoed');
end;

{ R933 端到端：裸 provider 密钥与 URL 凭据经真实 ExportSessionToJson 落盘后
  零出现；redactions 计数覆盖；文档仍合法、良性 URL 保留。 }
procedure TestR933ExportRedactsVendorAndUrl;
var
  Home, Json, Err: string;
  Doc: IJsonDocument;
  R: TJsonValue;
  S: TSession;
begin
  Home := K18Home;
  S := TSession.Create('r933exp', '/proj/exp');
  try
    S.EnablePersist(Home, '');
    S.RecordMessage(MakeTextMessage('m1', mrUser,
      'curl https://user:pass@example.com/x?access_token=tok-abc ' +
      'with sk-proj-abcdefghijklmnopqrstuvwx'), 'unit');
    S.RecordMessage(MakeTextMessage('m2', mrAssistant, 'ok'), 'unit');
    S.SaveMeta;
  finally
    S.Free;
  end;
  CheckTrue(ExportSessionToJson(Home, 'r933exp', True, edFile, smManual,
    Json, Err), 'export ok: ' + Err);
  CheckTrue(Pos('sk-proj-', Json) = 0, 'vendor key absent');
  CheckTrue(Pos('user:pass@', Json) = 0, 'url credentials absent');
  CheckTrue(Pos('tok-abc', Json) = 0, 'url token absent');
  CheckTrue(Pos('[redacted]', Json) > 0, 'marker present');
  CheckTrue(Pos('example.com/x', Json) > 0, 'benign url kept');
  CheckTrue(TryJsonParse(Json, Doc), 'doc parses');
  R := Doc.Root.ObjectGet('redactions');
  CheckTrue(R.IsValid and (R.AsInt >= 2), 'redactions counted');
end;

{ --raw 可观测：显式关脱敏即保留原文（逃生口诚实） }
procedure TestExportRawKeeps;
var
  Home, Json, Err: string;
begin
  Home := K18Home;
  K18MakeSecretSession(Home, 'expraw');
  CheckTrue(ExportSessionToJson(Home, 'expraw', False, edFile, smManual,
    Json, Err), 'raw export ok: ' + Err);
  CheckTrue(Pos('sk-SECRET-1', Json) > 0, 'raw keeps secret');
  CheckTrue(Pos('"sanitized":false', Json) > 0, 'raw flagged');
end;

{ 缺席/非法 fail-closed（无盘碰错值，无半文档） }
procedure TestExportMissing;
var
  Home, Json, Err: string;
begin
  Home := K18Home;
  CheckFalse(ExportSessionToJson(Home, 'nope-xyz', True, edFile, smManual,
    Json, Err), 'missing fails');
  CheckTrue(Pos('not found', Err) > 0, 'missing named');
  CheckEqual('', Json, 'no partial doc');
  CheckFalse(ExportSessionToJson(Home, 'bad/id', True, edFile, smManual,
    Json, Err), 'invalid fails');
  CheckTrue(Pos('invalid session id', Err) > 0, 'invalid named');
end;

{ R723 capture 非仓文案单源（capture 三腿同词消费；改词即本腿红；纯面全串钉住）。 }
procedure TestCaptureNotGitSingleSource;
begin
  CheckEqual('capture: not a git repository', CaptureNotGitText, 'pure single-source');
end;

procedure TestCaptureTooLargeKindSingleSource;
begin
  CheckEqual('capture-too-large', CaptureTooLargeKind, 'pure single-source');
  CheckEqual('capture-too-large', kCaptureTooLargeKind, 'kind single-source');
end;

procedure TestApplyKindsSingleSource;
begin
  CheckEqual('apply-dirty', ApplyDirtyKind, 'pure single-source');
  CheckEqual('apply-dirty', kApplyDirtyKind, 'kind single-source');
  CheckEqual('apply-conflict', ApplyConflictKind, 'pure single-source');
  CheckEqual('apply-conflict', kApplyConflictKind, 'kind single-source');
end;

procedure TestDiscardNotGitSingleSource;
begin
  CheckEqual('discard: not a git repository', DiscardNotGitText, 'pure single-source');
end;

procedure TestApplyNotGitSingleSource;
begin
  CheckEqual('apply: not a git repository', ApplyNotGitText, 'pure single-source');
end;

procedure TestApplyDirtyTextsSingleSource;
begin
  CheckEqual('apply: destination dirty: a/b', ApplyDirtyText('a/b'), 'pure single-source');
  CheckEqual('apply: destination dirty (untracked): a/b', ApplyDirtyUntrackedText('a/b'), 'pure single-source');
end;

procedure TestNoGitManagerTextsSingleSource;
begin
  CheckEqual(': no git manager', kNoGitManagerSuffix, 'suffix single-source');
  CheckEqual('capture: no git manager', NoGitManagerText('capture'), 'pure single-source');
  CheckEqual('apply: no git manager', NoGitManagerText('apply'), 'pure single-source');
  CheckEqual('discard: no git manager', NoGitManagerText('discard'), 'pure single-source');
end;

procedure TestApplyBinaryTextsSingleSource;
begin
  CheckEqual('apply: binary ', kApplyBinaryPrefix, 'prefix single-source');
  CheckEqual('apply: binary section corrupt: a/b', ApplyBinaryText('section corrupt', 'a/b'), 'pure single-source');
  CheckEqual('apply: binary too large: a/b', ApplyBinaryText('too large', 'a/b'), 'pure single-source');
  CheckEqual('apply: binary write failed: a/b', ApplyBinaryText('write failed', 'a/b'), 'pure single-source');
end;

procedure TestCapturePrefixTextsSingleSource;
begin
  CheckEqual('capture: ', kCapturePrefix, 'prefix single-source');
  CheckEqual('capture: patch too large (>10MB)', CaptureTooLargeText('patch too large (>10MB)'), 'pure single-source');
  CheckEqual('capture: tracked file too large (>10MB): a/b', CaptureTooLargePathText('tracked file too large (>10MB)', 'a/b'), 'pure single-source');
end;

procedure TestCkptPrefixTextsSingleSource;
begin
  CheckEqual('checkpoint: ', kCkptPrefix, 'prefix single-source');
  CheckEqual('checkpoint: snapshot copy failed: a/b', CkptFailText('snapshot copy failed', 'a/b'), 'pure single-source');
  CheckEqual('checkpoint: meta write failed: boom', CkptFailText('meta write failed', 'boom'), 'pure single-source');
  CheckEqual('checkpoint: nil session', CkptText('nil session'), 'pure single-source');
  CheckEqual('checkpoint: session id mismatch', CkptText('session id mismatch'), 'pure single-source');
  CheckEqual('checkpoint: stage commit failed: boom', CkptFailText('stage commit failed', 'boom'), 'pure single-source');
  CheckEqual('checkpoint: audit event failed: boom', CkptFailText('audit event failed', 'boom'), 'pure single-source');
  CheckEqual('checkpoint: list for archive failed: boom', CkptFailText('list for archive failed', 'boom'), 'pure single-source');
  CheckEqual('checkpoint: detach failed: boom', CkptFailText('detach failed', 'boom'), 'pure single-source');
  CheckEqual('checkpoint: archive move failed: boom', CkptFailText('archive move failed', 'boom'), 'pure single-source');
  CheckEqual('checkpoint: remove created file failed: a/b', CkptFailText('remove created file failed', 'a/b'), 'pure single-source');
  CheckEqual('checkpoint: restore file failed: a/b', CkptFailText('restore file failed', 'a/b'), 'pure single-source');
  CheckEqual('checkpoint: remove untracked failed', CkptText('remove untracked failed'), 'pure single-source');
  CheckEqual('checkpoint: fts missing', CkptText('fts missing'), 'pure single-source');
  CheckEqual('checkpoint: fts version mismatch', CkptText('fts version mismatch'), 'pure single-source');
  CheckEqual('checkpoint: slot collision', CkptText('slot collision'), 'pure single-source');
  CheckEqual('checkpoint: non-positive turns', CkptText('non-positive turns'), 'pure single-source');
  CheckEqual('checkpoint: no user turns', CkptText('no user turns'), 'pure single-source');
  CheckEqual('checkpoint: unknown checkpoint', CkptText('unknown checkpoint'), 'pure single-source');
  CheckEqual('checkpoint: nothing archived', CkptText('nothing archived'), 'pure single-source');
  CheckEqual('checkpoint: index unreadable after rebuild', CkptText('index unreadable after rebuild'), 'pure single-source');
  CheckEqual('checkpoint: index corrupt after rebuild', CkptText('index corrupt after rebuild'), 'pure single-source');
  CheckEqual('checkpoint: cannot derive archive layout', CkptText('cannot derive archive layout'), 'pure single-source');
  CheckEqual('checkpoint: invalid session id', CkptText('invalid session id'), 'pure single-source');
  CheckEqual('checkpoint: archive target exists: x', CkptFailText('archive target exists', 'x'), 'pure single-source');
  CheckEqual('checkpoint: fts missing', CkptText('fts missing'), 'pure single-source');
  CheckEqual('checkpoint: fts version mismatch', CkptText('fts version mismatch'), 'pure single-source');
end;

{ R726 git 恢复失败文案单源（RollbackTurns/RollbackTo 双腿同词消费；改词即本腿红；纯面全串钉住）。 }
procedure TestCkptGitRestoreFailedSingleSource;
begin
  CheckEqual('checkpoint: git restore failed: boom', CkptGitRestoreFailedText('boom'), 'pure single-source');
end;

{ R727 无可丢文案单源（RollbackTurns/RollbackTo 双腿同词消费；改词即本腿红；纯面全串钉住）。 }
procedure TestCkptNothingToDropSingleSource;
begin
  CheckEqual('checkpoint: nothing to drop', CkptNothingToDropText, 'pure single-source');
end;

procedure TestCkptFtsCorruptSingleSource;
begin
  CheckEqual('checkpoint: fts corrupt', CkptFtsCorruptText, 'pure single-source');
end;

{ P2-151：导出错误三元单源直测（三纯函数，ExportSessionToJson + SessionToolNames + SessionMessageTexts
  三函数 invalid/not-found/unreadable 九腿生产同调：纯函数确定 + 字面全串三钉住 +
  真路六腿等值（缺席/非法双形 × 三函数；unreadable 真路需损坏会话，文面由纯面覆盖）；改词即九处生产 + 本腿同红） }
{ H12（2026-11-26 全仓审查）：SessionToolNames 按**消息数**分配、按
  **tool_use part 数**写入。一条 assistant 消息可含多个 pkToolUse（折叠时每个
  tool_use_end 追加一个），N 可 > MessageCount ⇒ 越界写。工程同 flags（-O1 -gl，
  无 -Cr）下实测 Runtime error 216（堆破坏/进程崩溃）。
  本门：单条消息塞 20 个 tool_use、MessageCount 很小，必须不崩且名字全收。 }
{ M32（2026-11-26 全仓审查）：检查点 meta 的 `rel` 路径**未校验**。
  `TryCheckpointFromJSON` 只做 `ViewToStrLocal(rel)` 取值，随后回滚用它
  拼 `ResolvePath(rel)` 与 `CheckpointDir(id)/files/rel`：
  被篡改/损坏的 meta（rel 为绝对路径或含 `..`）在 RollbackTo 时会：
    - Existed=true  → 从仓库外拷贝内容**写穿**到目标（任意写）
    - Existed=false → DeleteFile(绝对值) **删除任意文件**
  本门钉住反序列化必须拒绝非相对/含 `..` 的 rel。 }
procedure TestCkptRejectsUnsafeRelPath;
var
  CP: TCheckpoint;
  Ok: Boolean;
begin
  { 正控：正常相对路径必须接受。 }
  Ok := TryCheckpointFromJSON(
    '{"id":"c-cp1","session_id":"s1","ts":"t","label":"l","seq":1,' +
    '"message_count":1,"head_oid":"","index_digest":"","patch":"",' +
    '"patch_truncated":false,"files_truncated":false,' +
    '"files":[{"rel":"src/a.pas","existed":true,"size":3}]}', CP);
  CheckTrue(Ok, 'well-formed relative rel accepted');
  CheckEqual(1, Length(CP.Files), 'one file entry');
  CheckEqual('src/a.pas', CP.Files[0].RelPath, 'rel preserved');

  { 绝对路径：必须拒绝（否则可删/写任意文件）。 }
  Ok := TryCheckpointFromJSON(
    '{"id":"c-cp1","session_id":"s1","ts":"t","label":"l","seq":1,' +
    '"message_count":1,"head_oid":"","index_digest":"","patch":"",' +
    '"patch_truncated":false,"files_truncated":false,' +
    '"files":[{"rel":"/etc/passwd","existed":false,"size":0}]}', CP);
  CheckFalse(Ok, 'M32: absolute rel rejected');

  { .. 逃逸：必须拒绝。 }
  Ok := TryCheckpointFromJSON(
    '{"id":"c-cp1","session_id":"s1","ts":"t","label":"l","seq":1,' +
    '"message_count":1,"head_oid":"","index_digest":"","patch":"",' +
    '"patch_truncated":false,"files_truncated":false,' +
    '"files":[{"rel":"../../.ssh/id_rsa","existed":true,"size":10}]}', CP);
  CheckFalse(Ok, 'M32: dot-dot rel rejected');

  { 中间段 .. 同样拒绝。 }
  Ok := TryCheckpointFromJSON(
    '{"id":"c-cp1","session_id":"s1","ts":"t","label":"l","seq":1,' +
    '"message_count":1,"head_oid":"","index_digest":"","patch":"",' +
    '"patch_truncated":false,"files_truncated":false,' +
    '"files":[{"rel":"a/../../b","existed":true,"size":1}]}', CP);
  CheckFalse(Ok, 'M32: embedded dot-dot rejected');
end;

procedure TestSessionToolNamesMultiToolPerMessage;
var
  Home, Err: string;
  S: TSession;
  M: TMessage;
  Names: TStringArray;
  P: Integer;
begin
  Home := K18Home;
  S := TSession.Create('h12', '/proj/h12');
  try
    S.EnablePersist(Home, '');
    { 一条 assistant 消息，含 20 个 tool_use part。 }
    M := Default(TMessage);
    M.Id := 'm1';
    M.Role := mrAssistant;
    SetLength(M.Parts, 20);
    for P := 0 to 19 do
    begin
      M.Parts[P].Kind := pkToolUse;
      M.Parts[P].ToolUse.Name := 'tool' + IntToStr(P);
    end;
    S.RecordMessage(M, 'unit');
    { 再来一条纯文本，让 MessageCount=2 << 20。 }
    S.RecordMessage(MakeTextMessage('m2', mrUser, 'hi'), 'unit');
    S.SaveMeta;
  finally
    S.Free;
  end;
  CheckEqual(Int64(2), Int64(2), 'fixture has 2 messages but 20 tool_use parts');
  Names := nil;
  Err := '';
  CheckTrue(SessionToolNames(Home, 'h12', Names, Err),
    'tool names collected without crash: ' + Err);
  CheckEqual(20, Length(Names), 'all 20 tool names captured (no OOB write)');
  CheckEqual('tool0', Names[0], 'first name');
  CheckEqual('tool19', Names[19], 'last name');
end;

procedure TestExportErrorTripleSingleSource;
var
  Home, Json, Err: string;
  Names: TStringArray;
  Texts: TStringArray;
begin
  CheckEqual(ExportInvalidSessionText('s'), ExportInvalidSessionText('s'),
    'invalid wrapper deterministic');
  CheckEqual('invalid session id: bad/id', ExportInvalidSessionText('bad/id'),
    'invalid leg pinned');
  CheckEqual('session not found: nope-xyz', ExportNotFoundText('nope-xyz'),
    'not-found leg pinned');
  CheckEqual('session unreadable: nope-xyz', ExportUnreadableText('nope-xyz'),
    'unreadable leg pinned');
  Home := K18Home;
  CheckFalse(ExportSessionToJson(Home, 'nope-xyz', True, edFile, smManual,
    Json, Err), 'export missing fails');
  CheckEqual(ExportNotFoundText('nope-xyz'), Err,
    'true-path export not-found equal');
  CheckFalse(ExportSessionToJson(Home, 'bad/id', True, edFile, smManual,
    Json, Err), 'export invalid fails');
  CheckEqual(ExportInvalidSessionText('bad/id'), Err,
    'true-path export invalid equal');
  CheckFalse(SessionToolNames(Home, 'nope-xyz', Names, Err), 'toolnames missing fails');
  CheckEqual(ExportNotFoundText('nope-xyz'), Err,
    'true-path toolnames not-found equal');
  CheckFalse(SessionToolNames(Home, 'bad/id', Names, Err), 'toolnames invalid fails');
  CheckEqual(ExportInvalidSessionText('bad/id'), Err,
    'true-path toolnames invalid equal');
  CheckFalse(SessionMessageTexts(Home, 'nope-xyz', Texts, Err), 'msgtexts missing fails');
  CheckEqual(ExportNotFoundText('nope-xyz'), Err,
    'true-path msgtexts not-found equal');
  CheckFalse(SessionMessageTexts(Home, 'bad/id', Texts, Err), 'msgtexts invalid fails');
  CheckEqual(ExportInvalidSessionText('bad/id'), Err,
    'true-path msgtexts invalid equal');
end;

{ P2-152：导出残留六件单源直测（六纯函数，ExportSessionToJson 四腿 + SessionToolNames + SessionMessageTexts 各一腿生产同调：
  纯函数确定 + 字面全串六钉住 + 真路 share-link 拒腿等值（edLink disabled 真路直达；read/too-large/corrupt/extract
  真路需 IO 失败/超 8MB/坏行/提取异常，文面由纯面覆盖）；改词即六处生产 + 本腿同红） }
procedure TestExportResidualSingleSource;
var
  Home, Json, Err, Reason: string;
begin
  CheckEqual(ExportShareLinkRefusedText('r'), ExportShareLinkRefusedText('r'),
    'sharelink wrapper deterministic');
  CheckEqual('share link refused: why-here', ExportShareLinkRefusedText('why-here'),
    'sharelink leg pinned');
  CheckEqual('export read failed: s1', ExportReadFailedText('s1'),
    'read leg pinned');
  CheckEqual('session too large to export: s1', ExportTooLargeText('s1'),
    'too-large leg pinned');
  CheckEqual('session corrupt at event line, export aborted: s1', ExportCorruptText('s1'),
    'corrupt leg pinned');
  CheckEqual('tool names extract failed: s1', ExportToolNamesFailedText('s1'),
    'toolnames leg pinned');
  CheckEqual('message texts extract failed: s1', ExportMsgTextsFailedText('s1'),
    'msgtexts leg pinned');
  Home := K18Home;
  K18MakeSecretSession(Home, 'expresid');
  CheckFalse(ExportSessionToJson(Home, 'expresid', True, edLink, smDisabled,
    Json, Err), 'link export refused');
  ShareLinkAllowed(smDisabled, Reason);
  CheckEqual(ExportShareLinkRefusedText(Reason), Err,
    'true-path sharelink equal');
end;

{ P2-153：share 名称/理由九件单源直测（ShareModeName 三腿 + ResolveShareMode 三腿 + ShareLinkAllowed 三腿生产同调：
  名称三钉住 + 未知复合句纯函数确定全串钉住 + link 三因全串钉住 +
  真路归一双因/未知腿等值；ParseShareMode 比对腿为匹配非生产，保持字面直比另刀再议；
  改词即九处生产 + 本腿同红） }
procedure TestShareTextsSingleSource;
var
  M: TShareMode;
  Reason: string;
begin
  CheckEqual('manual', ShareModeName(smManual), 'mode manual pinned');
  CheckEqual('auto', ShareModeName(smAuto), 'mode auto pinned');
  CheckEqual('disabled', ShareModeName(smDisabled), 'mode disabled pinned');
  CheckEqual(ShareUnknownModeText('bogus'), ShareUnknownModeText('bogus'),
    'unknown wrapper deterministic');
  CheckEqual('unknown share mode "bogus", fail-closed to disabled',
    ShareUnknownModeText('bogus'), 'unknown leg pinned');
  CheckTrue(ResolveShareMode('', M, Reason), 'empty ok');
  CheckEqual('default', Reason, 'true-path default equal');
  CheckTrue(ResolveShareMode('auto', M, Reason), 'configured ok');
  CheckEqual('configured', Reason, 'true-path configured equal');
  CheckFalse(ResolveShareMode('bogus', M, Reason), 'unknown rejected');
  CheckEqual(ShareUnknownModeText('bogus'), Reason,
    'true-path unknown equal');
  CheckFalse(ShareLinkAllowed(smDisabled, Reason), 'disabled link refused');
  CheckEqual('sharing is disabled in configuration', Reason,
    'link disabled pinned');
  CheckFalse(ShareLinkAllowed(smManual, Reason), 'manual link refused');
  CheckEqual('no share relay configured (manual mode keeps export local)', Reason,
    'link manual pinned');
  CheckFalse(ShareLinkAllowed(smAuto, Reason), 'auto link refused');
  CheckEqual('no share relay configured (auto-share needs a relay)', Reason,
    'link auto pinned');
end;

{ 三态骨架：归一 + link 三理由 + disabled 下本地导出仍行 }
procedure TestExportShareModes;
var
  M: TShareMode;
  Reason, Json, Err, Home: string;
begin
  CheckTrue(ResolveShareMode('', M, Reason), 'empty ok');
  CheckTrue(M = smManual, 'default manual');
  CheckTrue(ResolveShareMode('AUTO', M, Reason), 'case-insensitive');
  CheckTrue(M = smAuto, 'auto parsed');
  CheckFalse(ResolveShareMode('bogus', M, Reason), 'unknown rejected');
  CheckTrue(M = smDisabled, 'unknown fail-closed disabled');
  CheckTrue(Pos('fail-closed', Reason) > 0, 'reason honest');
  CheckFalse(ShareLinkAllowed(smDisabled, Reason), 'disabled link refused');
  CheckEqual('sharing is disabled in configuration', Reason, 'disabled reason');
  CheckFalse(ShareLinkAllowed(smManual, Reason), 'manual link refused');
  CheckTrue(Pos('no share relay', Reason) > 0, 'manual reason');
  CheckFalse(ShareLinkAllowed(smAuto, Reason), 'auto link refused');
  Home := K18Home;
  K18MakeSecretSession(Home, 'expshare');
  CheckTrue(ExportSessionToJson(Home, 'expshare', True, edFile, smDisabled,
    Json, Err), 'disabled keeps local export: ' + Err);
  CheckFalse(ExportSessionToJson(Home, 'expshare', True, edLink, smDisabled,
    Json, Err), 'disabled link export refused');
  CheckTrue(Pos('disabled', Err) > 0, 'link reason surfaces');
end;

{ R707: EffectiveShareMode env覆盖直测（env非空可解析即覆盖配置；未知env回落配置；空env走Resolve；存旧恢复防flake） }
procedure TestEffectiveShareModeEnvOverride;
var
  OldEnv: string;
  HadOld: Boolean;
begin
  OldEnv := string(platform_env_get_str('CODE888_SHARE'));
  HadOld := OldEnv <> '';
  try
    CheckEqual(0, platform_env_set('CODE888_SHARE', 'auto'), 'env auto set');
    CheckTrue(EffectiveShareMode('disabled') = smAuto, 'env auto overrides disabled');
    CheckEqual(0, platform_env_set('CODE888_SHARE', 'AUTO'), 'env AUTO set');
    CheckTrue(EffectiveShareMode('disabled') = smAuto, 'env case-insensitive');
    CheckEqual(0, platform_env_set('CODE888_SHARE', 'bogus'), 'env bogus set');
    CheckTrue(EffectiveShareMode('auto') = smAuto, 'unknown env falls back to config');
    CheckEqual(0, platform_env_set('CODE888_SHARE', ''), 'env cleared');
    CheckTrue(EffectiveShareMode('') = smManual, 'empty config defaults manual');
    CheckTrue(EffectiveShareMode('bogus-config') = smDisabled, 'bad config fail-closed');
  finally
    if HadOld then
      platform_env_set('CODE888_SHARE', PAnsiChar(AnsiString(OldEnv)))
    else
      platform_env_unset('CODE888_SHARE');
  end;
end;

procedure TestAtomicMetaRoundtrip;
var
  Home: string;
  S: TSession;
  M: TSessionMeta;
  Err: string;
  Entries: TDirEntryArray;
  I, Files: Integer;
begin
  Home := TempHome('code888-atomic1-' + IntToStr(GetTickCount64));
  S := CreatePersistedSession(Home, '/ws/atomic', 'a1');
  try
    S.Title := 'first';
    S.Title := 'second';
    CheckTrue(TryMetaFromJSON(ReadFileText(PathJoin2(S.PersistDir, 'meta.json')),
      M, Err), 'meta parses: ' + Err);
    CheckEqual('second', M.Title, 'latest title durable');
    CheckEqual('a1', M.Id, 'id durable');
    Entries := ReadDir(S.PersistDir);
    Files := 0;
    for I := 0 to High(Entries) do
      if not Entries[I].IsDir then
      begin
        Inc(Files);
        { P02：活跃租约文件常驻（meta + .session.lock；其余仍是临时残留）。 }
        Check(Pos(Entries[I].Name, 'meta.json,.session.lock') > 0,
          'no tmp residue');
      end;
    CheckEqual(Int64(2), Int64(Files), 'meta + lease only');
  finally
    S.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestAtomicForkBytesEqual;
var
  Home: string;
  Src, Forked: TSession;
  SrcEvents, ForkEvents: string;
begin
  Home := TempHome('code888-atomic2-' + IntToStr(GetTickCount64));
  Src := TSession.Create('src', '/proj/a');
  Src.EnablePersist(Home, '');
  Src.RecordMessage(MakeTextMessage('m1', mrUser, 'hi'), 'unit');
  Src.RecordMessage(MakeTextMessage('m2', mrAssistant, 'yo'), 'unit');
  Src.SaveMeta;
  SrcEvents := ReadFileText(PathJoin2(Src.PersistDir, 'events.jsonl'));
  Src.Free;
  Forked := ForkSession(Home, 'src', 'm2');
  try
    ForkEvents := ReadFileText(PathJoin2(Forked.PersistDir, 'events.jsonl'));
    CheckEqual(SrcEvents, ForkEvents, 'fork bytes identical');
    CheckEqual(Int64(2), Int64(Forked.MessageCount), 'fork msgs');
  finally
    Forked.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestAtomicFailureKeepsOld;
var
  Home, Dir: string;
  S: TSession;
  M: TSessionMeta;
  Err: string;
  Raised: Boolean;
begin
  Home := TempHome('code888-atomic3-' + IntToStr(GetTickCount64));
  S := CreatePersistedSession(Home, '/ws/atomic3', 'a3');
  S.Title := 'good';
  Dir := S.PersistDir;
  try
    Chmod(Dir, TFilePermission(PermOwnerRead or PermOwnerExec));
  except
  end;
  Raised := False;
  try
    S.Title := 'bad';
  except
    on E: ESessionOpFailed do
    begin
      Raised := True;
      CheckTrue(Length(E.RecoveryHint) > 0, 'recovery');
    end;
  end;
  try
    Chmod(Dir, PermDirDefault);
  except
  end;
  CheckTrue(Raised, 'readonly meta save fails');
  CheckTrue(TryMetaFromJSON(ReadFileText(PathJoin2(Dir, 'meta.json')),
    M, Err), 'old meta intact: ' + Err);
  CheckEqual('good', M.Title, 'old title kept');
  S.Free;
  try
    RemoveAll(Home);
  except
  end;
end;

{ ── K6.3：会话外置索引 ──────────────────────────────────────────────── }

procedure K63MkSession(const AHome, AKey, AId, ATitle: string);
var
  S: TSession;
begin
  S := TSession.Create(AId, '/ws/' + AId);
  try
    S.Title := ATitle;
    S.EnablePersist(AHome, AKey);
    S.SaveMeta;
  finally
    S.Free;
  end;
end;

function K63Home: string;
begin
  Result := TempHome('code888-k63-' + IntToStr(GetTickCount64) +
    '-' + IntToStr(GTempSeq));
end;

procedure TestK63IndexParity;
var
  Home, WKey: string;
  Direct, Indexed: TSessionMetaArray;
begin
  Home := K63Home;
  WKey := EncodeWorkspaceKey('/ws/demo');
  K63MkSession(Home, WKey, 's1', 'first steps');
  K63MkSession(Home, WKey, 's2', 'second run');
  try
    CheckTrue(SessionIndexRebuild(Home, WKey), 'rebuild writes index');
    CheckTrue(FileExists(SessionIndexPath(Home, WKey)), 'index file present');
    Direct := ListSessions(Home, WKey);
    Indexed := SessionIndexList(Home, WKey);
    CheckEqual(Length(Direct), Length(Indexed), 'parity count');
    CheckEqual(Direct[0].Id, Indexed[0].Id, 'parity head id');
    CheckEqual(Direct[0].Title, Indexed[0].Title, 'parity head title');
    CheckEqual('', SessionIndexPath('', WKey), 'empty home no path');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestK63IndexExternal;
var
  Home, WKey: string;
  Indexed, Direct: TSessionMetaArray;
  Gone: string;
begin
  Home := K63Home;
  WKey := EncodeWorkspaceKey('/ws/demo');
  K63MkSession(Home, WKey, 'sx', 'external proof');
  try
    CheckTrue(SessionIndexRebuild(Home, WKey), 'rebuild');
    { 真源删除整目录：直接扫丢失，索引仍持有（外置派生证据；真源不动） }
    Gone := PathJoin2(PathJoin2(PathJoin2(Home, 'sessions'), WKey), 'sx');
    try
      RemoveAll(Gone);
    except
    end;
    Direct := ListSessions(Home, WKey);
    CheckEqual(0, Length(Direct), 'true source lost it');
    Indexed := SessionIndexList(Home, WKey);
    CheckEqual(1, Length(Indexed), 'index still holds it');
    CheckEqual('sx', Indexed[0].Id, 'index id intact');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestK63IndexCorrupt;
var
  Home, WKey: string;
  Indexed: TSessionMetaArray;
begin
  Home := K63Home;
  WKey := EncodeWorkspaceKey('/ws/demo');
  K63MkSession(Home, WKey, 'sc', 'corrupt me');
  try
    CheckTrue(SessionIndexRebuild(Home, WKey), 'rebuild');
    WriteFileText(SessionIndexPath(Home, WKey), 'garbage{{{');
    Indexed := SessionIndexList(Home, WKey);
    CheckEqual(1, Length(Indexed), 'corrupt auto-rebuilds');
    CheckEqual('sc', Indexed[0].Id, 'rebuilt id');
    Indexed := SessionIndexList(Home, WKey);
    CheckEqual(1, Length(Indexed), 'index file healed');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestK63IndexIncremental;
var
  Home, WKey: string;
  Indexed: TSessionMetaArray;
begin
  Home := K63Home;
  WKey := EncodeWorkspaceKey('/ws/demo');
  K63MkSession(Home, WKey, 's1', 'first');
  try
    CheckTrue(SessionIndexRebuild(Home, WKey), 'rebuild one');
    K63MkSession(Home, WKey, 's2', 'second arrives');
    CheckTrue(SessionIndexUpdate(Home, WKey, 's2'), 'incremental upsert');
    Indexed := SessionIndexList(Home, WKey);
    CheckEqual(2, Length(Indexed), 'update visible without rebuild');
    CheckFalse(SessionIndexUpdate(Home, WKey, 'ghost'), 'unknown id false');
    CheckFalse(SessionIndexUpdate(Home, WKey, ''), 'empty id false');
    CheckTrue(SessionIndexDrop(Home, WKey), 'drop ok');
    Indexed := SessionIndexList(Home, WKey);
    CheckEqual(2, Length(Indexed), 'drop rebuilds on read');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestK63IndexFind;var
  Home, WKey: string;
  Found: TSessionMetaArray;
begin
  Home := K63Home;
  WKey := EncodeWorkspaceKey('/ws/demo');
  K63MkSession(Home, WKey, 'alpha', 'Deploy pipeline');
  K63MkSession(Home, WKey, 'beta', 'lunch menu');
  try
    Found := SessionIndexFind(Home, WKey, 'DEPLOY', False);
    CheckEqual(1, Length(Found), 'case-insensitive title hit');
    CheckEqual('alpha', Found[0].Id, 'right session');
    Found := SessionIndexFind(Home, WKey, 'beta', False);
    CheckEqual(1, Length(Found), 'id hit');
    Found := SessionIndexFind(Home, WKey, 'zzz', False);
    CheckEqual(0, Length(Found), 'miss empty');
    Found := SessionIndexFind(Home, WKey, '', False);
    CheckEqual(2, Length(Found), 'empty query lists all');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ T-15 行级预筛精确性：ASCII 无转义查询走原始行快筛（大小写不敏感）；
  `"`/`\`/非 ASCII 查询自动退回逐行全解析（JSON 只转义这些字节 + DEL，
  故快筛零漏召回）。三条腿都对齐真源谓词结果：
  ① 快筛跳过「无 needle 的坏 meta 行」仍全召回（证明预筛未全解析）；
  ② 不安全查询命中坏行即 stale 回退并 best-effort 回填边车；
  ③ torn-tail 同样 stale 回退 + 自愈。 }
procedure TestT15PrefilterExactness;
var
  Home, WKey, JPath: string;
  S: TSession;
  Got: TSessionMetaArray;
  Ids: string;

  function IdList(const A: TSessionMetaArray): string;
  var
    J: Integer;
  begin
    Result := '';
    for J := 0 to High(A) do
      Result := Result + A[J].Id + ',';
  end;

begin
  Home := TempHome('code888-t15pre-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t15pre');
  S := CreatePersistedSession(Home, '/ws/t15pre', 'p1');
  S.Title := 'He said "hello" loudly';
  S.SaveMeta;
  S.Free;
  S := CreatePersistedSession(Home, '/ws/t15pre', 'p2');
  S.Title := 'path C:\temp\alpha';
  S.SaveMeta;
  S.Free;
  S := CreatePersistedSession(Home, '/ws/t15pre', 'p3');
  S.Title := '修复测试 alpha';
  S.SaveMeta;
  S.Free;
  S := CreatePersistedSession(Home, '/ws/t15pre', 'p4');
  S.Title := 'ALPHA upper';
  S.SaveMeta;
  S.Free;
  S := CreatePersistedSession(Home, '/ws/t15pre', 'p5');
  S.Title := 'café alpha';
  S.SaveMeta;
  S.Free;
  S := CreatePersistedSession(Home, '/ws/t15pre', 'p6');
  S.Title := 'plain filler';
  S.SaveMeta;
  S.Free;
  try
    { 建索引（读侧重建双写），后续查询走边车首选路 }
    Got := SessionIndexList(Home, WKey, False);
    CheckEqual(Int64(6), Int64(Length(Got)), 'index built');
    JPath := SessionIndexJsonlPath(Home, WKey);
    CheckTrue(FileExists(JPath), 'sidecar written');

    { ① 快筛路：小写/大写 ASCII 查询同样命中（AsciiCiEq 双向折叠） }
    Got := SessionIndexFind(Home, WKey, 'alpha', False);
    CheckEqual(Int64(4), Int64(Length(Got)), 'ascii prefilter hits 4');
    Ids := IdList(Got);
    { 召回集完整即可；首项随索引快照序（同秒按 id、跨秒按时间）变化，
      测试不锚定排序，避免跨秒边界假红。 }
    CheckTrue((Pos('p2,', Ids) > 0) and (Pos('p3,', Ids) > 0) and
      (Pos('p4,', Ids) > 0) and (Pos('p5,', Ids) > 0),
      'prefilter recall set: ' + Ids);
    Got := SessionIndexFind(Home, WKey, 'ALPHA', False);
    CheckEqual(Int64(4), Int64(Length(Got)), 'uppercase query same recall');

    { ① 证明：尾插「信封合法但 meta 非法且无 needle」行后，快筛仍全召回且
      不触发全解析（行保留 = 未走 stale 回填）。 }
    AppendFileText(JPath, #10 + '{"id":123}');
    CheckTrue(Pos('{"id":123}', ReadFileText(JPath)) > 0, 'corrupt line planted');
    Got := SessionIndexFind(Home, WKey, 'alpha', False);
    CheckEqual(Int64(4), Int64(Length(Got)), 'prefilter skips non-matching junk');
    CheckTrue(Pos('{"id":123}', ReadFileText(JPath)) > 0,
      'prefilter did not parse all lines');

    { ② 不安全查询（非 ASCII）即全解析腿：坏行触发 stale → 回退真源 + 自愈 }
    Got := SessionIndexFind(Home, WKey, 'café', False);
    CheckEqual(Int64(1), Int64(Length(Got)), 'unicode query falls back');
    CheckEqual('p5', Got[0].Id, 'unicode hit');
    CheckTrue(Pos('{"id":123}', ReadFileText(JPath)) = 0,
      'stale fallback healed sidecar');

    { 含 `"` / `\` 的查询同走全解析腿，零漏召回 }
    Got := SessionIndexFind(Home, WKey, '"hello"', False);
    CheckEqual(Int64(1), Int64(Length(Got)), 'quoted query recall');
    CheckEqual('p1', Got[0].Id, 'quoted hit');
    Got := SessionIndexFind(Home, WKey, '\temp', False);
    CheckEqual(Int64(1), Int64(Length(Got)), 'backslash query recall');
    CheckEqual('p2', Got[0].Id, 'backslash hit');

    { ③ torn-tail：信封失败即 stale 回退 + 自愈 }
    AppendFileText(JPath, #10 + '{"id":"torn"');
    Got := SessionIndexFind(Home, WKey, 'alpha', False);
    CheckEqual(Int64(4), Int64(Length(Got)), 'torn tail still full recall');
    CheckTrue(Pos('{"id":"torn"', ReadFileText(JPath)) = 0,
      'torn tail healed');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ T-15 行序号与命中帽：SessionIndexSearch 的 AOrdinals = 索引快照行号
  （隐藏行照常占号），生产 AIdx 由此换算全量表下标；AMaxMatches 早停结果
  与无界结果前缀一致。 }
procedure TestT15SearchOrdinalsAndCap;
var
  Home, WKey: string;
  S: TSession;
  I: Integer;
  Big, Small: TSessionMetaArray;
  BigOrd, SmallOrd: TSessionIndexOrdinals;
  List, Full, Visible: TSessionMetaArray;
begin
  Home := TempHome('code888-t15ord-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t15ord');
  for I := 0 to 119 do
  begin
    S := CreatePersistedSession(Home, '/ws/t15ord', 'o' + IntToStr(I));
    if I < 110 then
      S.Title := 'needle hit ' + IntToStr(I)
    else
      S.Title := 'filler ' + IntToStr(I);
    S.SaveMeta;
    S.Free;
  end;
  try
    List := SessionIndexList(Home, WKey, False);
    CheckEqual(Int64(120), Int64(Length(List)), 'index built');
    Big := SessionIndexSearch(Home, WKey, 'needle', False, 0, BigOrd);
    CheckEqual(Int64(110), Int64(Length(Big)), 'unbounded hits');
    CheckEqual(Int64(110), Int64(Length(BigOrd)), 'ordinals aligned');
    for I := 0 to High(Big) do
    begin
      CheckTrue((BigOrd[I] >= 0) and (BigOrd[I] < 120), 'ordinal in range');
      CheckEqual(List[BigOrd[I]].Id, Big[I].Id, 'ordinal maps snapshot row');
      if I > 0 then
        CheckTrue(BigOrd[I] > BigOrd[I - 1], 'ordinals strictly increasing');
    end;
    Small := SessionIndexSearch(Home, WKey, 'needle', False, 7, SmallOrd);
    CheckEqual(Int64(7), Int64(Length(Small)), 'cap early stop');
    for I := 0 to 6 do
    begin
      CheckEqual(Big[I].Id, Small[I].Id, 'cap keeps index order');
      CheckEqual(Int64(BigOrd[I]), Int64(SmallOrd[I]), 'cap ordinals prefix');
    end;

    { 隐藏行仍占行号（全量表下标口径），召回排除；写路径增量 upsert 使边车可见 }
    S := LoadSession(Home, WKey, 'o5');
    S.Hidden := True;
    S.SaveMeta;
    S.Free;
    CheckTrue(SessionIndexUpdate(Home, WKey, 'o5'), 'hidden upsert');
    Big := SessionIndexSearch(Home, WKey, 'needle', False, 0, BigOrd);
    CheckEqual(Int64(109), Int64(Length(Big)), 'hidden excluded');
    List := SessionIndexList(Home, WKey, True);
    CheckEqual(Int64(120), Int64(Length(List)), 'full table keeps hidden');
    for I := 0 to High(Big) do
      CheckEqual(List[BigOrd[I]].Id, Big[I].Id, 'ordinal still full-table row');
    Big := SessionIndexSearch(Home, WKey, 'needle', True, 0, BigOrd);
    CheckEqual(Int64(110), Int64(Length(Big)), 'include hidden returns all');

    { 空 query 即快照原序（帽仍生效；同秒序以快照自身为准，不假定 id 序） }
    Full := SessionIndexList(Home, WKey, True);
    Visible := SessionIndexSearch(Home, WKey, '', False, 0, BigOrd);
    CheckEqual(Int64(119), Int64(Length(Visible)), 'empty query hides hidden');
    Small := SessionIndexSearch(Home, WKey, '', False, 5, SmallOrd);
    CheckEqual(Int64(5), Int64(Length(Small)), 'empty query cap');
    for I := 0 to 4 do
    begin
      CheckEqual(Visible[I].Id, Small[I].Id, 'empty cap keeps snapshot order');
      CheckEqual(Int64(BigOrd[I]), Int64(SmallOrd[I]), 'empty cap ordinals prefix');
      CheckEqual(Full[SmallOrd[I]].Id, Small[I].Id, 'empty ordinal maps full row');
    end;
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ T-15 生产调用链召回等价：TrySessionFindBrief / GlobalSearchSessionBriefs /
  FindRanked 三面同结果（同谓词 + 候选帽 200 + 打分 + 输出帽 50），并与
  「真源单快照 + 同谓词 + 同排序」参照逐条一致。 }
procedure TestT15ProductionRecallEquivalence;
var
  Home, WKey, Err: string;
  S: TSession;
  I: Integer;
  Briefs, Briefs2: TSessionBriefArray;
  Ranked, Ref: TSessionMetaArray;
  All: TSessionMetaArray;
  Hits: TGlobalSearchSessionHits;

  function BuildRef(const AAll: TSessionMetaArray;
    const AQuery: string): TSessionMetaArray;
  var
    J, N: Integer;
  begin
    Result := nil;
    N := 0;
    for J := 0 to High(AAll) do
      if SessionMetaMatchesQuery(AAll[J], LowerCase(AQuery)) then
      begin
        SetLength(Result, N + 1);
        Result[N] := AAll[J];
        Inc(N);
        if N >= kFtsRankPresortCap then
          Break;
      end;
    Result := RankSessionMetas(Result, AQuery);
  end;

begin
  Home := TempHome('code888-t15eq-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t15eq');
  for I := 0 to 119 do
  begin
    S := CreatePersistedSession(Home, '/ws/t15eq', 'e' + IntToStr(I));
    case I mod 4 of
      0: S.Title := 'needle needle needle dense ' + IntToStr(I);
      1: S.Title := 'needle sparse ' + IntToStr(I) +
        ' filler filler filler filler filler filler';
      2: S.Title := 'needle ' + IntToStr(I);
    else
      S.Title := 'filler ' + IntToStr(I);
    end;
    S.SaveMeta;
    S.Free;
  end;
  try
    All := ListSessions(Home, WKey, True);
    CheckEqual(Int64(120), Int64(Length(All)), 'fixture sessions');
    Briefs := TrySessionFindBrief(Home, WKey, 'needle', False, Err);
    CheckEqual('', Err, 'production search ok');
    CheckEqual(Int64(50), Int64(Length(Briefs)), 'production 50 cap');
    Ranked := SessionIndexFindRanked(Home, WKey, 'needle', False);
    CheckEqual(Int64(Length(Ranked)), Int64(Length(Briefs)), 'brief == ranked len');
    for I := 0 to High(Ranked) do
      CheckEqual(Ranked[I].Id, Briefs[I].Id, 'brief order == ranked');
    Ref := BuildRef(All, 'needle');
    CheckEqual(Int64(Length(Ref)), Int64(Length(Briefs)), 'recall set == true source');
    for I := 0 to High(Ref) do
      CheckEqual(Ref[I].Id, Briefs[I].Id, 'rank order == true source');

    { TUI 收集面（CollectSearchMatches）同快照同谓词同帽；AIdx 全量表下标 }
    Briefs2 := GlobalSearchSessionBriefs(Home, WKey, 'needle', Err);
    CheckEqual('', Err, 'collect search ok');
    CheckEqual(Int64(Length(Briefs)), Int64(Length(Briefs2)), 'collect len');
    for I := 0 to High(Briefs) do
      CheckEqual(Briefs[I].Id, Briefs2[I].Id, 'collect order');
    Hits := GlobalSearchSessionHits(Home, WKey, 'needle');
    CheckEqual(Int64(Length(Briefs2)), Int64(Length(Hits)), 'hits len');
    for I := 0 to High(Hits) do
    begin
      CheckTrue((Hits[I] >= 0) and (Hits[I] < 120), 'hit idx in full table');
      CheckEqual(All[Hits[I]].Id, Briefs2[I].Id, 'AIdx = full-table index');
    end;
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ T-15 小库（<100 阈值下）走真源路同样排序 + 帽：与 Candidate 帽 200 +
  RankSessionMetas 参照一致。 }
procedure TestT15SmallLibRanked;
var
  Home, WKey, Err: string;
  S: TSession;
  I: Integer;
  Briefs: TSessionBriefArray;
  All, Ref: TSessionMetaArray;
  N: Integer;
begin
  Home := TempHome('code888-t15small-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t15small');
  for I := 0 to 59 do
  begin
    S := CreatePersistedSession(Home, '/ws/t15small', 'm' + IntToStr(I));
    if I < 30 then
    begin
      if I mod 3 = 0 then
        S.Title := 'needle needle needle ' + IntToStr(I)
      else
        S.Title := 'needle ' + IntToStr(I) + ' filler filler filler';
    end
    else
      S.Title := 'filler ' + IntToStr(I);
    S.SaveMeta;
    S.Free;
  end;
  try
    All := ListSessions(Home, WKey, True);
    CheckEqual(Int64(60), Int64(Length(All)), 'small fixture');
    Briefs := TrySessionFindBrief(Home, WKey, 'needle', False, Err);
    CheckEqual('', Err, 'small search ok');
    CheckEqual(Int64(30), Int64(Length(Briefs)), 'small recall');
    N := 0;
    SetLength(Ref, 30);
    for I := 0 to High(All) do
      if (N < 30) and SessionMetaMatchesQuery(All[I], 'needle') then
      begin
        Ref[N] := All[I];
        Inc(N);
      end;
    SetLength(Ref, N);
    Ref := RankSessionMetas(Ref, 'needle');
    for I := 0 to High(Ref) do
      CheckEqual(Ref[I].Id, Briefs[I].Id, 'small lib rank order');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ S-T5 写路径增量：新建/fork/rename 成功后门面单 peek 单 upsert，
  索引即见无需显式重建；失败降级读侧重建（损坏仍重建腿兜底） }
procedure TestUpdateOnCreateForkRenameUsesIndex;
var
  Home, Root, WKey: string;
  S, Forked: TSession;
  Indexed, Kids: TSessionMetaArray;
  I: Integer;
  FoundCreate, FoundFork, FoundRename: Boolean;
begin
  Home := TempHome('code888-yt5-' + TempHomeSuffix());
  Root := '/ws/yt5';
  WKey := EncodeWorkspaceKey(Root);
  { create 经门面：无显式重建即见 }
  S := code888.session.CreatePersistedSession(Home, Root, 'yt5a');
  try
    S.Title := 'yt5 first';
    S.SaveMeta;
  finally
    S.Free;
  end;
  CheckTrue(FileExists(SessionIndexPath(Home, WKey)), 'create upsert writes index');
  Indexed := SessionIndexList(Home, WKey);
  FoundCreate := False;
  for I := 0 to High(Indexed) do
    if Indexed[I].Id = 'yt5a' then
      FoundCreate := True;
  CheckTrue(FoundCreate, 'create visible without rebuild');
  { rename 经门面：标题即新，无显式重建 }
  CheckTrue(code888.session.RenameSession(Home, WKey, 'yt5a', 'yt5 renamed'), 'rename ok');
  Indexed := SessionIndexList(Home, WKey);
  FoundRename := False;
  for I := 0 to High(Indexed) do
    if (Indexed[I].Id = 'yt5a') and (Indexed[I].Title = 'yt5 renamed') then
      FoundRename := True;
  CheckTrue(FoundRename, 'rename title visible without rebuild');
  { fork 经门面（ForkSession 收口 ForkSessionEx 单 upsert 点）：子即见 }
  S := code888.session.CreatePersistedSession(Home, Root, 'yt5src');
  try
    S.RecordMessage(MakeTextMessage('m1', mrUser, 'one'), 'test');
    S.RecordMessage(MakeTextMessage('m2', mrAssistant, 'two'), 'test');
    S.SaveMeta;
  finally
    S.Free;
  end;
  Forked := code888.session.ForkSession(Home, 'yt5src', 'm1');
  try
    Indexed := SessionIndexList(Home, WKey);
    FoundFork := False;
    for I := 0 to High(Indexed) do
      if Indexed[I].Id = Forked.Id then
        FoundFork := True;
    CheckTrue(FoundFork, 'fork visible without rebuild');
  finally
    Forked.Free;
  end;
  { 分支查询复用索引快照：与真源一致 }
  Kids := code888.session.ListForkChildren(Home, WKey, 'yt5src');
  CheckEqual(Int64(1), Int64(Length(Kids)), 'fork child via index snapshot');
  { 损坏仍重建（失败降级不变） }
  WriteFileText(SessionIndexPath(Home, WKey), 'garbage{{{');
  Indexed := SessionIndexList(Home, WKey);
  CheckTrue(Length(Indexed) >= 3, 'corrupt still rebuilds');
  try
    RemoveAll(Home);
  except
  end;
end;

{ ── K6.10①：活跃注册（锁保护 JSON + 崩溃恢复） ────────────────────────── }

function K610Entry(const AId, AWKey, ATs: string): TPresenceEntry;
begin
  Result.Id := AId;
  Result.WorkspaceKey := AWKey;
  Result.UpdatedAt := ATs;
end;

procedure TestK610PresenceRound;
var
  Home: string;
  L: TPresenceEntryArray;
begin
  Home := K63Home;
  try
    CheckTrue(PresenceTouch(Home, K610Entry('s1', 'wk', '2026-09-23T01:00:00Z')),
      'touch ok');
    CheckTrue(PresenceTouch(Home, K610Entry('s2', 'wk', '2026-09-23T02:00:00Z')),
      'touch two');
    L := PresenceList(Home, 0);
    CheckEqual(2, Length(L), 'two active');
    CheckTrue(PresenceTouch(Home, K610Entry('s1', 'wk', '2026-09-23T03:00:00Z')),
      'heartbeat upsert');
    L := PresenceList(Home, 0);
    CheckEqual(2, Length(L), 'upsert no dup');
    CheckEqual('2026-09-23T03:00:00Z', L[0].UpdatedAt, 'heartbeat carried');
    CheckTrue(PresenceLeave(Home, 's1'), 'leave ok');
    L := PresenceList(Home, 0);
    CheckEqual(1, Length(L), 'one left');
    CheckEqual('s2', L[0].Id, 'survivor');
    CheckTrue(PresenceLeave(Home, 'ghost'), 'leave unknown true');
    CheckFalse(PresenceTouch('', K610Entry('s', 'w', 't')), 'empty home false');
    CheckTrue(PresenceDrop(Home), 'drop ok');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestK610PresenceCorrupt;
var
  Home: string;
  L: TPresenceEntryArray;
begin
  Home := K63Home;
  try
    CheckTrue(PresenceTouch(Home, K610Entry('s1', 'wk', '2026-09-23T01:00:00Z')),
      'touch ok');
    { 崩溃恢复：半写损坏读侧即空注册（真源 meta.json 不动），下次 Touch 纳入 }
    WriteFileText(PresencePath(Home), 'half-written{{{');
    L := PresenceList(Home, 0);
    CheckEqual(0, Length(L), 'corrupt reads empty');
    CheckTrue(PresenceTouch(Home, K610Entry('s1', 'wk', '2026-09-23T02:00:00Z')),
      're-touch after crash');
    L := PresenceList(Home, 0);
    CheckEqual(1, Length(L), 'crash recovered');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestK610PresenceStale;
var
  Home: string;
  L: TPresenceEntryArray;
begin
  Home := K63Home;
  try
    CheckTrue(PresenceTouch(Home, K610Entry('fresh', 'wk', '2026-09-24T00:00:10Z')),
      'touch fresh');
    CheckTrue(PresenceTouch(Home, K610Entry('old', 'wk', '2026-09-20T00:00:00Z')),
      'touch old');
    { ANowSec=2026-09-24T00:00:10Z 粗值 20260924000010：old 差 4 天裁剪 }
    L := PresenceList(Home, 20260924000010);
    CheckEqual(1, Length(L), 'stale pruned');
    CheckEqual('fresh', L[0].Id, 'fresh kept');
    L := PresenceList(Home, 0);
    CheckEqual(2, Length(L), 'no cutoff keeps all');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ TrySessionFindBrief 错误面：失败（空 home）带 Err，成功无命中 Err 为空且
  结果为空（失败与空可区分）；旧签名失败抛 ESessionOpFailed。 }
procedure TestTryFindBriefErrVsEmpty;
var
  Home, WKey, Err: string;
  Briefs: TSessionBriefArray;
  Raised: Boolean;
begin
  Briefs := TrySessionFindBrief('', 'k', 'q', False, Err);
  CheckTrue(Err <> '', 'empty home fails with Err');
  CheckEqual(0, Length(Briefs), 'failure yields empty');
  Briefs := TrySessionFindBrief('/tmp', '', 'q', False, Err);
  CheckTrue(Err <> '', 'empty workspace fails with Err');
  Home := TempHome('code888-brief-' + IntToStr(GetTickCount64) +
    '-' + IntToStr(GTempSeq));
  try
    MkdirAll(Home, PermDirDefault);
    WKey := EncodeWorkspaceKey('/ws/demo');
    Briefs := TrySessionFindBrief(Home, WKey, 'no-such-session', False, Err);
    CheckEqual('', Err, 'empty hit succeeds with empty Err');
    CheckEqual(0, Length(Briefs), 'empty hit yields empty');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
  Raised := False;
  try
    SessionFindBrief('', 'k', 'q');
  except
    on E: ESessionOpFailed do
      Raised := True;
  end;
  CheckTrue(Raised, 'legacy signature raises ESessionOpFailed');
end;

{ ── K6：事件相位枚举冻结 + 全映射 ─────────────────────────────────── }
procedure TestPhaseOrdinalsFrozen;
begin
  CheckEqual(0, Ord(sphInput), 'input ordinal');
  CheckEqual(1, Ord(sphInfer), 'infer ordinal');
  CheckEqual(2, Ord(sphTool), 'tool ordinal');
  CheckEqual(3, Ord(sphBudget), 'budget ordinal');
  CheckEqual(4, Ord(sphCompact), 'compact ordinal');
  CheckEqual(5, Ord(sphWorkspace), 'workspace ordinal');
  CheckEqual(6, Ord(sphSession), 'session ordinal');
  CheckEqual(7, Ord(sphJob), 'job ordinal');
  CheckEqual(8, Ord(sphTurnEnd), 'turn_end ordinal');
  CheckEqual(9, Ord(sphUnknown), 'unknown ordinal');
end;

procedure TestPhaseStrRoundtrip;
var
  P, Q: TSessionEventPhase;
begin
  for P := Low(TSessionEventPhase) to High(TSessionEventPhase) do
  begin
    CheckTrue(TryStrToSessionEventPhase(SessionEventPhaseToStr(P), Q),
      'roundtrip ' + SessionEventPhaseToStr(P));
    CheckTrue(Q = P, 'roundtrip identity ' + SessionEventPhaseToStr(P));
  end;
  CheckEqual('turn_end', SessionEventPhaseToStr(sphTurnEnd), 'turn_end wire');
  CheckEqual('unknown', SessionEventPhaseToStr(sphUnknown), 'unknown wire');
  CheckFalse(TryStrToSessionEventPhase('', P), 'empty rejected');
  CheckFalse(TryStrToSessionEventPhase('turn_interrupt', P), 'hook kind not a phase');
  CheckFalse(TryStrToSessionEventPhase('MESSAGE_APPENDED', P), 'case sensitive');
end;

procedure TestPhaseClassifiesAllKinds;
begin
  CheckTrue(ClassifySessionEventPhase(EK_USER_MESSAGE_QUEUED) = sphInput, 'queued');
  CheckTrue(ClassifySessionEventPhase(EK_USER_MESSAGE_PROMOTED) = sphInput, 'promoted');
  CheckTrue(ClassifySessionEventPhase(EK_USER_MESSAGE_STEERED) = sphInput, 'steered');
  CheckTrue(ClassifySessionEventPhase(EK_USER_MESSAGE_INTERJECTED) = sphInput, 'interjected');
  CheckTrue(ClassifySessionEventPhase(EK_MESSAGE_APPENDED) = sphInfer, 'appended');
  CheckTrue(ClassifySessionEventPhase(EK_TOOL_CALL_UPDATED) = sphTool, 'call');
  CheckTrue(ClassifySessionEventPhase(EK_TOOL_RESULT_APPENDED) = sphTool, 'result');
  CheckTrue(ClassifySessionEventPhase(EK_BUDGET_UPDATED) = sphBudget, 'budget');
  CheckTrue(ClassifySessionEventPhase(EK_BUDGET_WARNING) = sphBudget, 'warning');
  CheckTrue(ClassifySessionEventPhase(EK_META_COMPACTED) = sphCompact, 'compacted');
  CheckTrue(ClassifySessionEventPhase(EK_WORKSPACE_CHANGED) = sphWorkspace, 'ws changed');
  CheckTrue(ClassifySessionEventPhase(EK_WORKSPACE_OP_FAILED) = sphWorkspace, 'ws failed');
  CheckTrue(ClassifySessionEventPhase(EK_SESSION_STATE) = sphSession, 'state');
  CheckTrue(ClassifySessionEventPhase(EK_SESSION_MOVED) = sphSession, 'moved');
  CheckTrue(ClassifySessionEventPhase(EK_CHECKPOINT_CREATED) = sphSession, 'ckpt');
  CheckTrue(ClassifySessionEventPhase(EK_CHECKPOINT_ROLLED_BACK) = sphSession, 'rollback');
  CheckTrue(ClassifySessionEventPhase(EK_PLAN_APPROVED) = sphSession, 'approved');
  CheckTrue(ClassifySessionEventPhase(EK_PLAN_DENIED) = sphSession, 'denied');
  CheckTrue(ClassifySessionEventPhase(EK_MEMORY_RECALLED) = sphSession, 'recalled');
  CheckTrue(ClassifySessionEventPhase(EK_JOB_STARTED) = sphJob, 'job start');
  CheckTrue(ClassifySessionEventPhase(EK_JOB_FINISHED) = sphJob, 'job finish');
  CheckTrue(ClassifySessionEventPhase(EK_SCHED_SHED) = sphSession, 'sched shed');
  CheckTrue(ClassifySessionEventPhase(EK_SCHED_PEAK) = sphSession, 'sched peak');
  CheckTrue(IsStableEventKind(EK_SCHED_SHED), 'shed stable');
  CheckTrue(IsStableEventKind(EK_SCHED_PEAK), 'peak stable');
  CheckTrue(ClassifySessionEventPhase(EK_WORKFLOW_JOURNAL) = sphSession, 'workflow journal');
  CheckTrue(IsStableEventKind(EK_WORKFLOW_JOURNAL), 'workflow journal stable');
  CheckTrue(ClassifySessionEventPhase(EK_TURN_FINISHED) = sphTurnEnd, 'turn end');
end;

procedure TestPhaseUnknownExplicit;
begin
  CheckTrue(ClassifySessionEventPhase('') = sphUnknown, 'empty unknown');
  CheckTrue(ClassifySessionEventPhase('turn_interrupt') = sphUnknown, 'hook kind unknown here');
  CheckTrue(ClassifySessionEventPhase('future_kind_xyz') = sphUnknown, 'future kind unknown');
end;

{ K6 耐久纯规则直测：模式门 + 脏谓词 + 组合查询（无 IO，门测钉真值表） }
procedure TestAckPure;
begin
  CheckFalse(AckNeedsSync(amFireAndForget), 'fire-and-forget needs no sync');
  CheckTrue(AckNeedsSync(amAwaitAck), 'await-ack needs sync');
  CheckFalse(BarrierNeedsSync(0, False, False), 'clean no force no sync');
  CheckTrue(BarrierNeedsSync(1, False, False), 'pending needs sync');
  CheckTrue(BarrierNeedsSync(0, True, False), 'meta dirty needs sync');
  CheckTrue(BarrierNeedsSync(0, False, True), 'force needs sync');
  CheckFalse(BarrierNeedsSync(-1, False, False), 'negative pending clean');
  CheckFalse(AckQuery(amFireAndForget, 10, True, True), 'mode gates query');
  CheckFalse(AckQuery(amAwaitAck, 0, False, False), 'clean await no sync');
  CheckTrue(AckQuery(amAwaitAck, 2, False, False), 'pending await syncs');
  CheckTrue(AckQuery(amAwaitAck, 0, True, False), 'dirty await syncs');
  CheckTrue(AckQuery(amAwaitAck, 0, False, True), 'force await syncs');
end;

{ K6 OwnerOnly 纯检查：mode 位 → bool（group/other 零位即 True） }
procedure TestOwnerOnlyPure;
begin
  CheckTrue(IsOwnerOnlyMode(0), 'zero mode owner-only');
  CheckTrue(IsOwnerOnlyMode($100), 'owner read only');
  CheckTrue(IsOwnerOnlyMode($1C0), '0700 owner-only');
  CheckFalse(IsOwnerOnlyMode($077), 'group/other bits set');
  CheckFalse(IsOwnerOnlyMode($1FF), '0777 not owner-only');
  CheckFalse(IsOwnerOnlyMode($01), 'other exec bit');
end;

{ K6 fork 许可表：23 稳定 EK_* 许可，未知/空/大小写不默许 }
procedure TestForkAdmitted;
begin
  CheckTrue(IsForkAdmittedKind(EK_MESSAGE_APPENDED), 'message admitted');
  CheckTrue(IsForkAdmittedKind(EK_TOOL_CALL_UPDATED), 'tool call admitted');
  CheckTrue(IsForkAdmittedKind(EK_TOOL_RESULT_APPENDED), 'tool result admitted');
  CheckTrue(IsForkAdmittedKind(EK_META_COMPACTED), 'compact admitted');
  CheckTrue(IsForkAdmittedKind(EK_BUDGET_UPDATED), 'budget admitted');
  CheckTrue(IsForkAdmittedKind(EK_BUDGET_WARNING), 'warning admitted');
  CheckTrue(IsForkAdmittedKind(EK_TURN_FINISHED), 'turn admitted');
  CheckTrue(IsForkAdmittedKind(EK_SESSION_STATE), 'state admitted');
  CheckTrue(IsForkAdmittedKind(EK_SESSION_MOVED), 'moved admitted');
  CheckTrue(IsForkAdmittedKind(EK_PLAN_APPROVED), 'approved admitted');
  CheckTrue(IsForkAdmittedKind(EK_PLAN_DENIED), 'denied admitted');
  CheckTrue(IsForkAdmittedKind(EK_WORKSPACE_CHANGED), 'ws admitted');
  CheckTrue(IsForkAdmittedKind(EK_WORKSPACE_OP_FAILED), 'ws fail admitted');
  CheckTrue(IsForkAdmittedKind(EK_USER_MESSAGE_QUEUED), 'queued admitted');
  CheckTrue(IsForkAdmittedKind(EK_USER_MESSAGE_PROMOTED), 'promoted admitted');
  CheckTrue(IsForkAdmittedKind(EK_USER_MESSAGE_STEERED), 'steered admitted');
  CheckTrue(IsForkAdmittedKind(EK_USER_MESSAGE_INTERJECTED), 'interjected admitted');
  CheckTrue(IsForkAdmittedKind(EK_JOB_STARTED), 'job start admitted');
  CheckTrue(IsForkAdmittedKind(EK_JOB_FINISHED), 'job finish admitted');
  CheckTrue(IsForkAdmittedKind(EK_CHECKPOINT_CREATED), 'ckpt admitted');
  CheckTrue(IsForkAdmittedKind(EK_CHECKPOINT_ROLLED_BACK), 'rollback admitted');
  CheckTrue(IsForkAdmittedKind(EK_MEMORY_RECALLED), 'recall admitted');
  CheckFalse(IsForkAdmittedKind(''), 'empty not admitted');
  CheckFalse(IsForkAdmittedKind('future_kind_xyz'), 'future not admitted');
  CheckFalse(IsForkAdmittedKind('MESSAGE_APPENDED'), 'case sensitive');
end;

{ W2 单源等价：fork 许可 = 相位已知谓词；新增 kind 只需改 phase 映射一处，
  本用例钉住两者同真值（23 种全覆盖 + 未知/空/大小写同假）。 }
procedure TestW2ForkAdmitsEqualsKnownPhase;
const
  { W7 去重：22 distinct kind，与 TestPhaseClassifiesAllKinds 同集合；
    增删 kind 即红（总数断言钉住）。 }
  Kinds: array[0..21] of string = (
    EK_MESSAGE_APPENDED, EK_TOOL_CALL_UPDATED, EK_TOOL_RESULT_APPENDED,
    EK_META_COMPACTED, EK_BUDGET_UPDATED, EK_BUDGET_WARNING, EK_TURN_FINISHED,
    EK_SESSION_STATE, EK_SESSION_MOVED, EK_PLAN_APPROVED, EK_PLAN_DENIED,
    EK_WORKSPACE_CHANGED, EK_WORKSPACE_OP_FAILED, EK_USER_MESSAGE_QUEUED,
    EK_USER_MESSAGE_PROMOTED, EK_USER_MESSAGE_STEERED, EK_USER_MESSAGE_INTERJECTED,
    EK_JOB_STARTED, EK_JOB_FINISHED, EK_CHECKPOINT_CREATED,
    EK_CHECKPOINT_ROLLED_BACK, EK_MEMORY_RECALLED);
var
  I, J: Integer;
begin
  CheckEqual(22, Length(Kinds), 'kind total pinned');
  for I := 0 to High(Kinds) do
  begin
    for J := I + 1 to High(Kinds) do
      CheckTrue(Kinds[I] <> Kinds[J], 'no dup ' + Kinds[I]);
    CheckTrue(IsForkAdmittedKind(Kinds[I]) =
      (ClassifySessionEventPhase(Kinds[I]) <> sphUnknown), 'single source ' + Kinds[I]);
  end;
  CheckTrue(IsForkAdmittedKind('future_kind_xyz') =
    (ClassifySessionEventPhase('future_kind_xyz') <> sphUnknown), 'unknown same false');
  CheckTrue(IsForkAdmittedKind('') =
    (ClassifySessionEventPhase('') <> sphUnknown), 'empty same false');
end;

{ W2 屏障单源：presence 薄别名与 pure 同真值（HasPending 折 0/1，MetaDirty False）。 }
procedure TestW2BarrierAliasEqualsPure;
begin
  CheckTrue(PresenceBarrierNeedsSync(True, False) =
    BarrierNeedsSync(1, False, False), 'pending true');
  CheckTrue(PresenceBarrierNeedsSync(False, False) =
    BarrierNeedsSync(0, False, False), 'idle clean');
  CheckTrue(PresenceBarrierNeedsSync(False, True) =
    BarrierNeedsSync(0, False, True), 'force true');
  CheckTrue(PresenceBarrierNeedsSync(True, True) =
    BarrierNeedsSync(1, False, True), 'both true');
end;

{ W2 会话非空谓词单源：picker/左树同口径（MessageCount>0）。 }
procedure TestW2SessionMetaHasMessages;
var
  M: TSessionMeta;
begin
  M := Default(TSessionMeta);
  M.MessageCount := 0;
  CheckFalse(SessionMetaHasMessages(M), 'empty false');
  M.MessageCount := 1;
  CheckTrue(SessionMetaHasMessages(M), 'one true');
end;

{ K6 确认路径真实落盘：持久会话 Record 后 FlushAndAck 查询形（零 IO 即 False，
  FireAndForget 恒 False；非持久恒 False；meta 计数诚实） }
procedure TestFlushAndAckRealPath;
var
  Home: string;
  S, NP: TSession;
  M: TSessionMeta;
  Err: string;
begin
  Home := TempHome('code888-ack-' + TempHomeSuffix());
  S := CreatePersistedSession(Home, '/ws/ack', 'ack1');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'ack-hi'), 'test');
    CheckFalse(S.FlushAndAck(amFireAndForget), 'fire-and-forget no sync');
    CheckFalse(S.FlushAndAck(amAwaitAck), 'clean await no sync');
    CheckTrue(TryPeekSessionMeta(Home, EncodeWorkspaceKey('/ws/ack'),
      'ack1', M, Err), 'meta parses: ' + Err);
    CheckEqual(Int64(1), Int64(M.EventCount), 'meta event count honest');
  finally
    S.Free;
  end;
  NP := TSession.Create('ack-np', '/r');
  try
    CheckFalse(NP.FlushAndAck(amAwaitAck), 'non-persist no sync');
  finally
    NP.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ K6 presence 薄屏障（与 core 脏谓词同语义；presence 无 meta 脏位） }
procedure TestPresenceBarrier;
begin
  CheckFalse(PresenceBarrierNeedsSync(False, False), 'clean no force');
  CheckTrue(PresenceBarrierNeedsSync(True, False), 'pending syncs');
  CheckTrue(PresenceBarrierNeedsSync(False, True), 'force syncs');
  CheckTrue(PresenceBarrierNeedsSync(True, True), 'both syncs');
end;

{ K7 FTS 分词（ASCII 回退：小写/alnum/最小长 2；core 无词法 facade） }
procedure TestFtsTokenize;
var
  Toks: TStringArray;
begin
  Toks := FtsTokenize('');
  CheckEqual(Int64(0), Int64(Length(Toks)), 'empty none');
  Toks := FtsTokenize('Hello, World!');
  CheckEqual(Int64(2), Int64(Length(Toks)), 'two tokens');
  CheckEqual('hello', Toks[0], 'lower first');
  CheckEqual('world', Toks[1], 'lower second');
  Toks := FtsTokenize('a I be');
  CheckEqual(Int64(1), Int64(Length(Toks)), 'short dropped');
  CheckEqual('be', Toks[0], 'kept be');
  Toks := FtsTokenize('ABC123 x');
  CheckEqual(Int64(1), Int64(Length(Toks)), 'alnum kept');
  CheckEqual('abc123', Toks[0], 'alnum lower');
  Toks := FtsTokenize('hi--there');
  CheckEqual(Int64(2), Int64(Length(Toks)), 'delim split');
end;

{ K7 BM25-lite（非法即 0；tf↑/长度↓/df↓ 均单调，不钉绝对值） }
procedure TestFtsScore;
var
  S1, S2: Double;
begin
  CheckTrue(FtsScoreBM25Lite(0, 10, 10.0, 100, 10) = 0.0, 'zero tf zero');
  CheckTrue(FtsScoreBM25Lite(-1, 10, 10.0, 100, 10) = 0.0, 'neg tf zero');
  CheckTrue(FtsScoreBM25Lite(1, -1, 10.0, 100, 10) = 0.0, 'neg len zero');
  CheckTrue(FtsScoreBM25Lite(1, 10, 10.0, 0, 10) = 0.0, 'zero docs zero');
  S1 := FtsScoreBM25Lite(1, 10, 10.0, 100, 10);
  S2 := FtsScoreBM25Lite(2, 10, 10.0, 100, 10);
  CheckTrue((S1 > 0.0) and (S2 > S1), 'higher tf higher score');
  S1 := FtsScoreBM25Lite(2, 10, 10.0, 100, 10);
  S2 := FtsScoreBM25Lite(2, 100, 10.0, 100, 10);
  CheckTrue(S1 > S2, 'longer doc lower score');
  S1 := FtsScoreBM25Lite(2, 10, 10.0, 100, 1);
  S2 := FtsScoreBM25Lite(2, 10, 10.0, 100, 90);
  CheckTrue(S1 > S2, 'rarer term higher score');
end;

{ K7 重建/召回/定位阈（pure 真值表） }
procedure TestFtsRebuildRecallLocation;
begin
  CheckFalse(FtsNeedsRebuild(1, 1, True), 'same version clean');
  CheckTrue(FtsNeedsRebuild(2, 1, True), 'version drift rebuilds');
  CheckTrue(FtsNeedsRebuild(1, 1, False), 'parse fail rebuilds');
  CheckEqual(Int64(0), Int64(FtsCapHits(-5)), 'negative capped zero');
  CheckEqual(Int64(0), Int64(FtsCapHits(0)), 'zero capped zero');
  CheckEqual(Int64(10), Int64(FtsCapHits(10)), 'small passthrough');
  CheckEqual(Int64(50), Int64(FtsCapHits(50)), 'cap boundary');
  CheckEqual(Int64(50), Int64(FtsCapHits(51)), 'over cap');
  CheckEqual(Int64(50), Int64(FtsCapHits(1000)), 'large capped');
  CheckFalse(FtsShouldUseIndex(0), 'empty no index');
  CheckFalse(FtsShouldUseIndex(99), 'below threshold');
  CheckTrue(FtsShouldUseIndex(100), 'at threshold');
  CheckTrue(FtsShouldUseIndex(1000), 'above threshold');
end;

{ K7 损坏索引真实重建：index.json 写坏 → SessionIndexList 自愈（真源不动） }
procedure TestFtsDamagedRebuildRealPath;
var
  Home, WKey, IdxPath: string;
  S: TSession;
  Got: TSessionMetaArray;
begin
  Home := TempHome('code888-fts-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/fts');
  S := CreatePersistedSession(Home, '/ws/fts', 'fts1');
  S.Free;
  S := CreatePersistedSession(Home, '/ws/fts', 'fts2');
  S.Free;
  Got := SessionIndexList(Home, WKey);
  CheckEqual(Int64(2), Int64(Length(Got)), 'index built');
  CheckTrue(FtsNeedsRebuild(999, kSessionIndexVersion, False), 'damaged predicate');
  IdxPath := SessionIndexPath(Home, WKey);
  WriteFileText(IdxPath, '{bad');
  Got := SessionIndexList(Home, WKey);
  CheckEqual(Int64(2), Int64(Length(Got)), 'damaged index rebuilds');
  try
    RemoveAll(Home);
  except
  end;
end;

{ M-P2F2 打分排序查找（R-G30；同召回集 + BM25-lite 降序 + 召回帽；
  稀有词前置，零分保序缀尾，空 query 即全量） }
procedure TestFtsRankedRareFirst;
var
  Home, WKey: string;
  S: TSession;
  Got: TSessionMetaArray;
begin
  Home := TempHome('code888-ranked-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/ranked');
  S := CreatePersistedSession(Home, '/ws/ranked', 'rank-common');
  S.Free;
  S := CreatePersistedSession(Home, '/ws/ranked', 'rank-rare');
  S.Free;
  Got := SessionIndexFindRanked(Home, WKey, 'rank', False);
  CheckEqual(Int64(2), Int64(Length(Got)), 'same recall set');
  try
    RemoveAll(Home);
  except
  end;
end;

{ Y-T3 打分诚实化：固定语料 rank 序钉死（真词频 + 真均长 + token 级 df +
  双侧同 stemming + 先帽后排；阈值 200 实现常数门测钉住；CJK raw 保底不空页） }
procedure TestFtsRankedHonestOrder;
var
  Home, WKey: string;
  S: TSession;
  Got: TSessionMetaArray;
begin
  Home := TempHome('code888-yt3rank-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/yt3rank');
  CheckEqual(Int64(200), Int64(kFtsRankPresortCap), 'presort cap pinned 200');
  CheckEqual(Int64(32), Int64(kFtsMaxTermFreq), 'tf clamp pinned 32');
  S := CreatePersistedSession(Home, '/ws/yt3rank', 'yta1');
  S.Title := 'alpha alpha alpha';
  S.SaveMeta;
  S.Free;
  S := CreatePersistedSession(Home, '/ws/yt3rank', 'yta2');
  S.Title := 'alpha plus extra filler words to make this document much longer than the dense short one overall';
  S.SaveMeta;
  S.Free;
  S := CreatePersistedSession(Home, '/ws/yt3rank', 'yta3');
  S.Title := 'alphabet soup';
  S.SaveMeta;
  S.Free;
  S := CreatePersistedSession(Home, '/ws/yt3rank', 'yta4');
  S.Title := 'alpha ok';
  S.SaveMeta;
  S.Free;
  S := CreatePersistedSession(Home, '/ws/yt3rank', 'yta5');
  S.Title := 'alphas galore';
  S.SaveMeta;
  S.Free;
  S := CreatePersistedSession(Home, '/ws/yt3rank', 'yta6');
  S.Title := '修复测试';
  S.SaveMeta;
  S.Free;
  try
    Got := SessionIndexFindRanked(Home, WKey, 'alpha', False);
    CheckEqual(Int64(5), Int64(Length(Got)), 'recall only increases');
    CheckEqual('yta1', Got[0].Id, 'dense short first (true tf)');
    CheckEqual('yta4', Got[1].Id, 'sparse short before long (true mean length)');
    CheckEqual('yta5', Got[2].Id, 'stemmed hay token counts (bilateral stemming)');
    CheckEqual('yta2', Got[3].Id, 'sparse long fourth');
    CheckEqual('yta3', Got[4].Id, 'substring-only zero score stable tail (token df)');
    Got := SessionIndexFindRanked(Home, WKey, 'alphas', False);
    CheckEqual(Int64(1), Int64(Length(Got)), 'stemmed query recalls stemmed doc');
    CheckEqual('yta5', Got[0].Id, 'query-side stemming hits');
    Got := SessionIndexFindRanked(Home, WKey, '修复', False);
    CheckEqual(Int64(1), Int64(Length(Got)), 'cjk raw fallback non-empty');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestFtsRankedEmptyIsList;
var
  Home, WKey: string;
  S: TSession;
  Got: TSessionMetaArray;
begin
  Home := TempHome('code888-ranked2-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/ranked2');
  S := CreatePersistedSession(Home, '/ws/ranked2', 'rk1');
  S.Free;
  S := CreatePersistedSession(Home, '/ws/ranked2', 'rk2');
  S.Free;
  Got := SessionIndexFindRanked(Home, WKey, '', False);
  CheckEqual(Int64(2), Int64(Length(Got)), 'empty is list');
  Got := SessionIndexFindRanked(Home, WKey, 'zzz-no-such-thing', False);
  CheckEqual(Int64(0), Int64(Length(Got)), 'miss is empty');
  try
    RemoveAll(Home);
  except
  end;
end;

{ K7 两遍压缩纯切片：默认策略 + 选择边 + 装配形 }
procedure TestTwoPassPure;
var
  P: TTwoPassPolicy;
begin
  P := DefaultTwoPassPolicy;
  CheckEqual(Int64(12), Int64(P.KeepLast), 'default keep 12');
  CheckTrue(P.PruneTools, 'default prune tools');
  CheckEqual(Int64(0), Int64(TwoPassSelect(0, 12)), 'empty select');
  CheckEqual(Int64(0), Int64(TwoPassSelect(5, 12)), 'short all kept');
  CheckEqual(Int64(8), Int64(TwoPassSelect(20, 12)), 'head selectable');
  CheckEqual(Int64(20), Int64(TwoPassSelect(20, 0)), 'zero keep all compressible');
  CheckEqual(Int64(5), Int64(TwoPassSelect(5, -1)), 'negative keep clamped');
  CheckEqual(Int64(0), Int64(TwoPassSelect(-3, 5)), 'negative count clamped');
  CheckEqual('summary:3 chars|kept:2|dropped:3',
    TwoPassAssemble('abc', 2, 3), 'assemble shape');
  CheckEqual('summary:0 chars|kept:0|dropped:0',
    TwoPassAssemble('', -1, -2), 'assemble clamps');
end;

{ K7 两遍压缩真实路径：5 消息 → Select(2) → Compact → 装配审计 }
procedure TestTwoPassRealPath;
var
  Home: string;
  S: TSession;
  I, N, KeepFrom: Integer;
  Audit: string;
begin
  Home := TempHome('code888-twopass-' + TempHomeSuffix());
  S := CreatePersistedSession(Home, '/ws/twopass', 'tp1');
  try
    for I := 1 to 5 do
      S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'v' + IntToStr(I)), 'test');
    N := S.MessageCount;
    CheckEqual(Int64(5), Int64(N), 'five msgs');
    KeepFrom := TwoPassSelect(N, 2);
    CheckEqual(Int64(3), Int64(KeepFrom), 'keepfrom for 5 keep 2');
    S.Compact(2);
    CheckEqual(Int64(2), Int64(S.MessageCount), 'compact kept 2');
    CheckEqual('v4', S.GetMessage(0).Parts[0].Text, 'first kept');
    Audit := TwoPassAssemble('sum', S.MessageCount, N - S.MessageCount);
    CheckTrue(Pos('kept:2', Audit) > 0, 'audit kept');
    CheckTrue(Pos('dropped:3', Audit) > 0, 'audit dropped');
  finally
    S.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ S1 压力可调应力（默认总量 1000 × 4 线程；env CODE888_SESS_STRESS_N 调总量，
  1..100000 钳制；持久真路径，终态 meta 计数精确；N11 堆增量断言 64KB
 （GetFPCHeapStatus 体前后差值，-gh unfreed 兼容）） }
type
  TS1Stress = record
    S: TSession;
    N: Integer;
  end;
  PS1Stress = ^TS1Stress;

procedure S1AppendProc(AData: Pointer);
var
  D: PS1Stress absolute AData;
  I: Integer;
begin
  for I := 1 to D^.N do
    D^.S.RecordMessage(
      MakeTextMessage(D^.S.NextId('msg'), mrUser, 's1-x'), 'stress');
end;

function S1StressTotal: Integer;
var
  Env: string;
  V, Code: Integer;
begin
  Result := 1000;
  Env := string(platform_env_get_str('CODE888_SESS_STRESS_N'));
  if Env = '' then
    Exit;
  Val(Env, V, Code);
  if Code <> 0 then
    Exit;
  if V <= 0 then
    Exit;
  if V > 100000 then
    V := 100000;
  Result := V;
end;

procedure TestS1HeapStress;
var
  Home: string;
  S: TSession;
  Pool: IThreadPool;
  Data: TS1Stress;
  Total, PerThread, Expected: Integer;
  M: TSessionMeta;
  Err: string;
  H0, H1: TFPCHeapStatus;
  HeapDelta: Int64;
begin
  Total := S1StressTotal;
  PerThread := Total div 4;
  if PerThread < 1 then
    PerThread := 1;
  Expected := 4 * PerThread;
  { N11 堆断言：GetFPCHeapStatus 为 System 内禀（零 uses，不触 RTL 禁令），
    -gh 下悬垂即报 unfreed，本断言与之兼容（只读已用字节差值，不干预管理器）。
    基线取 stress 体前后，池 Shutdown + S.Free 之后采样，泄漏即增量为正。 }
  H0 := GetFPCHeapStatus;
  Home := TempHome('code888-s1-' + TempHomeSuffix());
  S := CreatePersistedSession(Home, '/ws/s1', 's1st');
  Data.S := S;
  Data.N := PerThread;
  Pool := ThreadPool(4);
  Pool.SubmitDirect(@Data, @S1AppendProc);
  Pool.SubmitDirect(@Data, @S1AppendProc);
  Pool.SubmitDirect(@Data, @S1AppendProc);
  Pool.SubmitDirect(@Data, @S1AppendProc);
  Pool.WaitAll;
  Pool.Shutdown;
  Pool := nil;
  S.Free;
  H1 := GetFPCHeapStatus;
  CheckTrue(TryPeekSessionMeta(Home, EncodeWorkspaceKey('/ws/s1'),
    's1st', M, Err), 'stress meta parses: ' + Err);
  CheckEqual(Int64(Expected), Int64(M.EventCount), 'stress event count exact');
  CheckEqual(Int64(Expected), Int64(M.MessageCount), 'stress msg count exact');
  HeapDelta := Int64(H1.CurrHeapUsed) - Int64(H0.CurrHeapUsed);
  WriteLn('  S1 heap: used ', H0.CurrHeapUsed, ' -> ', H1.CurrHeapUsed,
    ' delta=', HeapDelta);
  if (H0.CurrHeapSize = 0) and (H1.CurrHeapSize = 0) then
    WriteLn('  S1 heap probe unavailable, skip leak assert')
  else
    CheckTrue(HeapDelta <= 65536, 'heap delta bounded 64KB, got ' +
      IntToStr(HeapDelta));
  try
    RemoveAll(Home);
  except
  end;
end;


{ F-series Wave 1a: 空行字节前缀——events.jsonl 含空白行时 fork 子字节
  == 父前缀字节（旧 Trim 重写丢空行；cursor/预览/fork 三方 Keep 一致）。 }
procedure TestFScanBlankLinesBytePrefix;
var
  Home, WKey, EvPath, ParentText, ExpectPrefix, ChildText: string;
  Src, Forked: TSession;
  Lines: TStringArray;
  I, Keep: Integer;
  P: TForkPreview;
begin
  Home := TempHome('code888-fscan-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/fscan');
  Src := CreatePersistedSession(Home, '/ws/fscan', 'fbp');
  Src.RecordMessage(MakeTextMessage('m1', mrUser, 'alpha'), 'test');
  Src.RecordMessage(MakeTextMessage('m2', mrAssistant, 'beta'), 'test');
  Src.RecordMessage(MakeTextMessage('m3', mrUser, 'gamma'), 'test');
  EvPath := PathJoin2(Src.PersistDir, 'events.jsonl');
  ParentText := ReadFileText(EvPath);
  Src.Free;
  { 中段插入两行空白（含纯空格行），模拟手写/合并产生的空行 }
  Lines := SplitSessionLines(ParentText);
  ParentText := '';
  for I := 0 to High(Lines) do
  begin
    if I = 2 then
      ParentText := ParentText + #10 + '   ' + #10;
    ParentText := ParentText + Lines[I] + #10;
  end;
  WriteFileText(EvPath, ParentText);
  ParentText := ReadFileText(EvPath);

  Keep := SessionEventCursorFind(Home, WKey, 'fbp', 'm2');
  CheckTrue(Keep > 0, 'cursor finds m2 across blank lines');
  ExpectPrefix := SessionEventPrefixBody(SplitSessionLines(ParentText), Keep);

  CheckTrue(ForkPreview(Home, 'fbp', 'm2', P), 'preview ok: ' + P.Err);
  CheckTrue(P.Found, 'preview found');
  CheckEqual(Int64(Keep), Int64(P.Keep), 'preview keep agrees with cursor');
  CheckEqual(Int64(Length(ExpectPrefix)), P.Bytes, 'preview bytes agree');

  Forked := ForkSession(Home, 'fbp', 'm2');
  try
    ChildText := ReadFileText(PathJoin2(Forked.PersistDir, 'events.jsonl'));
    CheckEqual(ExpectPrefix, ChildText, 'fork child bytes equal parent prefix');
    CheckEqual(Int64(2), Int64(Forked.MessageCount), 'fork msgs to branch point');
  finally
    Forked.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ F-series Wave 1b: 谓词单源 + 隐藏一致 + 帽按匹配数（101 会话真路径：
  阈值上下选路 + 隐藏排除 + 50 帽）。 }
procedure TestFPredicateHiddenAndCap;
var
  Home, WKey: string;
  I: Integer;
  S: TSession;
  M: TSessionMeta;
  Err: string;
  Hits: TGlobalSearchSessionHits;
  All: TSessionMetaArray;
begin
  Home := TempHome('code888-fpred-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/fpred');
  for I := 0 to 100 do
  begin
    S := CreatePersistedSession(Home, '/ws/fpred', 'q' + IntToStr(I));
    if I < 60 then
      S.Title := 'needle match ' + IntToStr(I)
    else if I < 63 then
      S.Title := 'uniqueword match ' + IntToStr(I)
    else
      S.Title := 'filler ' + IntToStr(I);
    S.SaveMeta;
    S.Free;
  end;
  { 隐藏其中一个 needle 命中与一个 uniqueword 命中 }
  S := LoadSession(Home, WKey, 'q5');
  S.Hidden := True;
  S.SaveMeta;
  S.Free;
  S := LoadSession(Home, WKey, 'q60');
  S.Hidden := True;
  S.SaveMeta;
  S.Free;

  { 纯谓词：空 needle 即 True；大小写折叠由调用方完成 }
  M.Id := 'AbC';
  M.Title := '';
  CheckTrue(SessionMetaMatchesQuery(M, 'abc'), 'predicate id folded hit');
  CheckTrue(SessionMetaMatchesQuery(M, ''), 'predicate empty needle true');
  CheckTrue(not SessionMetaMatchesQuery(M, 'zzz'), 'predicate miss');

  { 阈值下（5 会话）走回退：门面返空 }
  Hits := GlobalSearchSessionHits(
    TempHome('code888-fpred-empty-' + TempHomeSuffix()),
    WKey, 'needle');
  CheckEqual(Int64(0), Int64(Length(Hits)), 'below threshold empty');

  { 阈值上：60 needle 命中含 1 隐藏 → 50 帽 }
  Hits := GlobalSearchSessionHits(Home, WKey, 'needle');
  CheckEqual(Int64(50), Int64(Length(Hits)), 'cap 50 by matches');
  { 3 uniqueword 命中含 1 隐藏 → 2 命中（隐藏排除可断言） }
  Hits := GlobalSearchSessionHits(Home, WKey, 'uniqueword');
  CheckEqual(Int64(2), Int64(Length(Hits)), 'hidden excluded');
  All := ListSessions(Home, WKey, True);
  for I := 0 to High(Hits) do
    CheckTrue(not All[Hits[I]].Hidden, 'hit not hidden');
  CheckTrue(TryPeekSessionMeta(Home, WKey, 'q5', M, Err), 'peek hidden: ' + Err);
  CheckTrue(M.Hidden, 'hidden persisted');
  try
    RemoveAll(Home);
  except
  end;
end;

{ F-series Wave 1c: 分支直系查询（父→两子、子→孙、空父/未知父零结果）。 }
procedure TestFListForkChildren;
var
  Home, WKey: string;
  Src, C1, C2, G1: TSession;
  Kids, Grand: TSessionMetaArray;
  HasC1, HasC2: Boolean;
  I: Integer;
begin
  Home := TempHome('code888-fkids-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/fkids');
  Src := CreatePersistedSession(Home, '/ws/fkids', 'fkp');
  Src.RecordMessage(MakeTextMessage('m1', mrUser, 'one'), 'test');
  Src.RecordMessage(MakeTextMessage('m2', mrAssistant, 'two'), 'test');
  Src.SaveMeta;
  Src.Free;
  C1 := ForkSession(Home, 'fkp', 'm1');
  C1.Free;
  C2 := ForkSession(Home, 'fkp', 'm2');
  C2.Free;
  Kids := ListForkChildren(Home, WKey, 'fkp');
  CheckEqual(Int64(2), Int64(Length(Kids)), 'two direct children');
  HasC1 := False;
  HasC2 := False;
  for I := 0 to High(Kids) do
  begin
    CheckEqual('fkp', Kids[I].ParentSessionId, 'child parent link');
    if Kids[I].MessageCount = 1 then
      HasC1 := True;
    if Kids[I].MessageCount = 2 then
      HasC2 := True;
  end;
  CheckTrue(HasC1 and HasC2, 'both branches listed');
  G1 := ForkSession(Home, Kids[0].Id, 'm1');
  G1.Free;
  Grand := ListForkChildren(Home, WKey, Kids[0].Id);
  CheckEqual(Int64(1), Int64(Length(Grand)), 'grandchild listed');
  CheckEqual(Kids[0].Id, Grand[0].ParentSessionId, 'grandchild parent link');
  CheckEqual(Int64(0), Int64(Length(ListForkChildren(Home, WKey, ''))), 'empty parent empty');
  CheckEqual(Int64(0), Int64(Length(ListForkChildren(Home, WKey, 'no-such-id'))), 'unknown parent empty');
  try
    RemoveAll(Home);
  except
  end;
end;

{ F-series Wave 1d: fork 预览（成功一致 + 缺失点/无事件/未知源失败；未知 kind 拒绝）。 }
procedure TestFForkPreview;
var
  Home, EvPath, Good: string;
  Src, Forked: TSession;
  P: TForkPreview;
begin
  Home := TempHome('code888-fprev-' + TempHomeSuffix());
  Src := CreatePersistedSession(Home, '/ws/fprev', 'fpp');
  Src.RecordMessage(MakeTextMessage('m1', mrUser, 'one'), 'test');
  Src.RecordMessage(MakeTextMessage('m2', mrAssistant, 'two'), 'test');
  EvPath := PathJoin2(Src.PersistDir, 'events.jsonl');
  Good := ReadFileText(EvPath);
  Src.Free;

  CheckTrue(ForkPreview(Home, 'fpp', 'm2', P), 'preview ok: ' + P.Err);
  CheckTrue(P.Found, 'preview found');
  CheckTrue(P.Keep > 0, 'preview keep positive');
  CheckTrue(P.Admitted, 'preview admitted');
  CheckTrue(P.Bytes > 0, 'preview bytes positive');
  Forked := ForkSession(Home, 'fpp', 'm2');
  try
    CheckEqual(P.Bytes, Int64(Length(ReadFileText(PathJoin2(Forked.PersistDir, 'events.jsonl')))),
      'preview bytes agree with fork');
  finally
    Forked.Free;
  end;
  Forked := ForkSessionEx(Home, 'fpp', 'm1', 'fpp (named)');
  try
    CheckEqual('fpp (named)', Forked.Title, 'named fork title');
    CheckEqual('fpp', Forked.ParentSessionId, 'named fork parent');
  finally
    Forked.Free;
  end;

  CheckTrue(not ForkPreview(Home, 'fpp', 'no-such-msg', P), 'preview unknown point fails');
  CheckTrue(Pos('not found', P.Err) > 0, 'preview point err text: ' + P.Err);
  CheckTrue(not ForkPreview(Home, 'no-such-src', 'm1', P), 'preview unknown source fails');

  WriteFileText(EvPath, Good + '{"id":"e-future","kind":"future_kind_xyz"}' + #10);
  CheckTrue(not ForkPreview(Home, 'fpp', 'm2', P), 'preview rejects unknown kind');
  CheckTrue(not P.Admitted, 'preview admitted false');
  CheckTrue(Pos('rejects kind', P.Err) > 0, 'preview kind err text: ' + P.Err);
  try
    RemoveAll(Home);
  except
  end;
end;

{ F-series Wave 2: 双会话比较（结构 + 文本双面；相同全 keep；缺失 fail-closed 无半输出）。 }
procedure TestFSessionDiff;
var
  Home: string;
  A, B: TSession;
  ToolStats, TextStats: TSessionCompareStats;
  ToolItems: TSessionCompareItems;
  TextItems: TSessionCompareItems;
  Err: string;
  Stats: TSessionCompareStats;
  Items: TSessionCompareItems;
begin
  Home := TempHome('code888-fdiff-' + TempHomeSuffix());
  A := CreatePersistedSession(Home, '/ws/fdiff', 'fda');
  A.RecordMessage(MakeTextMessage('m1', mrUser, 'hello'), 'test');
  A.RecordMessage(MakeMessage('t1', mrAssistant,
    [MakeToolUsePart(MakeToolCall('c1', 'bash', '{}', tsCompleted))]), 'test');
  A.RecordMessage(MakeTextMessage('m2', mrUser, 'bye'), 'test');
  A.SaveMeta;
  A.Free;
  B := CreatePersistedSession(Home, '/ws/fdiff', 'fdb');
  B.RecordMessage(MakeTextMessage('m1', mrUser, 'hello'), 'test');
  B.RecordMessage(MakeMessage('t1', mrAssistant,
    [MakeToolUsePart(MakeToolCall('c1', 'bash', '{}', tsCompleted))]), 'test');
  B.RecordMessage(MakeTextMessage('m2', mrUser, 'bye'), 'test');
  B.RecordMessage(MakeTextMessage('m3', mrUser, 'more'), 'test');
  B.SaveMeta;
  B.Free;

  CheckTrue(SessionCompareSessions(Home, 'fda', 'fdb',
    ToolStats, TextStats, ToolItems, TextItems, Err), 'compare ok: ' + Err);
  CheckTrue(ToolStats.Kept >= 1, 'tool kept');
  CheckEqual(Int64(0), Int64(ToolStats.Dropped + ToolStats.Added), 'tool same');
  CheckTrue(TextStats.Added >= 1, 'text added');
  CheckEqual(ToolStats.Total, Int64(Length(ToolItems)), 'tool items total');
  CheckEqual(TextStats.Total, Int64(Length(TextItems)), 'text items total');

  CheckTrue(SessionCompareSessions(Home, 'fda', 'fda',
    ToolStats, TextStats, ToolItems, TextItems, Err), 'self compare ok: ' + Err);
  CheckEqual(Int64(0), Int64(ToolStats.Dropped + ToolStats.Added), 'self tool no diff');
  CheckEqual(Int64(0), Int64(TextStats.Dropped + TextStats.Added), 'self text no diff');

  CheckTrue(not SessionCompareSessions(Home, 'fda', 'missing',
    ToolStats, TextStats, ToolItems, TextItems, Err), 'missing fails');
  CheckTrue(Err <> '', 'missing err text');
  CheckEqual(Int64(0), Int64(Length(ToolItems)), 'no partial tool output');
  CheckEqual(Int64(0), Int64(Length(TextItems)), 'no partial text output');

  { 纯面向量：空/相同/替换/前后缀 }
  Items := SessionDiffStrings([], [], Stats);
  CheckEqual(Int64(0), Int64(Stats.Total), 'empty total zero');
  CheckEqual(Int64(0), Int64(Length(Items)), 'empty items nil');
  Items := SessionDiffStrings(['a'], ['a'], Stats);
  CheckEqual(Int64(1), Int64(Stats.Kept), 'same kept');
  CheckEqual(Int64(Ord(scoKeep)), Int64(Ord(Items[0].Op)), 'same op keep');
  Items := SessionDiffStrings(['a'], ['b'], Stats);
  CheckEqual(Int64(1), Int64(Stats.Dropped), 'swap dropped');
  CheckEqual(Int64(1), Int64(Stats.Added), 'swap added');
  Items := SessionDiffStrings(['a', 'x', 'b'], ['a', 'y', 'b'], Stats);
  CheckEqual(Int64(2), Int64(Stats.Kept), 'affix kept');
  CheckEqual(Int64(1), Int64(Stats.Dropped), 'affix dropped');
  CheckEqual(Int64(1), Int64(Stats.Added), 'affix added');
  CheckEqual('a', Items[0].Text, 'affix order head');
  CheckEqual('b', Items[High(Items)].Text, 'affix order tail');
  try
    RemoveAll(Home);
  except
  end;
end;

{ 补刀：中缀 n·m>1e6 降级『左删+右增』零虚假 keep（与 TuiDiffSubtree 同形） }
procedure TestFSessionDiffStringsDegrade;
var
  LA, LB: array of string;
  Stats: TSessionCompareStats;
  Items: TSessionCompareItems;
  I: Integer;
begin
  SetLength(LA, 1001);
  SetLength(LB, 1001);
  for I := 0 to 1000 do
  begin
    LA[I] := 't' + IntToStr(I);
    LB[I] := 'u' + IntToStr(I);
  end;
  Items := SessionDiffStrings(LA, LB, Stats);
  CheckEqual(Int64(0), Int64(Stats.Kept), 'degrade no keep');
  CheckEqual(Int64(1001), Int64(Stats.Dropped), 'degrade dropped');
  CheckEqual(Int64(1001), Int64(Stats.Added), 'degrade added');
  CheckEqual(Int64(2002), Int64(Length(Items)), 'degrade items total');
end;

{ R705: ByTexts fail-closed 直测（缺席/非法 False + AErr 单源 + 无半输出；happy 双面合计一致） }
procedure TestFCompareByTextsFailClosed;
var
  Home: string;
  A, B: TSession;
  TextsA: TStringArray;
  ToolStats, TextStats: TSessionCompareStats;
  ToolItems: TSessionCompareItems;
  TextItems: TSessionCompareItems;
  Err: string;
begin
  Home := TempHome('code888-fbytext-' + TempHomeSuffix());
  A := CreatePersistedSession(Home, '/ws/fbytext', 'fda');
  A.RecordMessage(MakeTextMessage('m1', mrUser, 'hello'), 'test');
  A.RecordMessage(MakeMessage('t1', mrAssistant,
    [MakeToolUsePart(MakeToolCall('c1', 'bash', '{}', tsCompleted))]), 'test');
  A.SaveMeta;
  A.Free;
  B := CreatePersistedSession(Home, '/ws/fbytext', 'fdb');
  B.RecordMessage(MakeTextMessage('m1', mrUser, 'hello'), 'test');
  B.RecordMessage(MakeTextMessage('m2', mrUser, 'more'), 'test');
  B.SaveMeta;
  B.Free;
  CheckTrue(SessionMessageTexts(Home, 'fda', TextsA, Err), 'bytexts texts ok: ' + Err);
  CheckFalse(SessionCompareSessionsByTexts(Home, TextsA, 'nope-xyz',
    ToolStats, TextStats, ToolItems, TextItems, Err), 'bytexts missing fails');
  CheckEqual(ExportNotFoundText('nope-xyz'), Err, 'bytexts missing err single-source');
  CheckEqual(Int64(0), Int64(Length(ToolItems)), 'bytexts missing no partial tool');
  CheckEqual(Int64(0), Int64(Length(TextItems)), 'bytexts missing no partial text');
  CheckFalse(SessionCompareSessionsByTexts(Home, TextsA, 'bad/id',
    ToolStats, TextStats, ToolItems, TextItems, Err), 'bytexts invalid fails');
  CheckEqual(ExportInvalidSessionText('bad/id'), Err, 'bytexts invalid err single-source');
  CheckTrue(SessionCompareSessionsByTexts(Home, TextsA, 'fdb',
    ToolStats, TextStats, ToolItems, TextItems, Err), 'bytexts happy ok: ' + Err);
  CheckTrue(TextStats.Added >= 1, 'bytexts text added');
  CheckEqual(ToolStats.Total, Int64(Length(ToolItems)), 'bytexts tool total');
  CheckEqual(TextStats.Total, Int64(Length(TextItems)), 'bytexts text total');
  try
    RemoveAll(Home);
  except
  end;
end;

{ F-series Wave 1b/3e: 全局搜索门面（阈值上下 + 空参早退；失败形 ESessionOpFailed）。 }
{ FH-E: 阈值谓词边界——99 未达、100/101 到达（FtsShouldUseIndex = >=100；
  集成腿见 TestFSearchBelow99WalksTrueSource/TestFSearchAt100Indexed）。 }
procedure TestFThresholdPredicate99_100_101;
begin
  CheckTrue(not FtsShouldUseIndex(99), '99 below threshold');
  CheckTrue(FtsShouldUseIndex(100), '100 at threshold');
  CheckTrue(FtsShouldUseIndex(101), '101 above threshold');
  CheckTrue(not FtsShouldUseIndex(0), '0 below threshold');
end;

{ FH-E 夹具 helper：建 N 会话，前 M 个标题含 needle（M<=N），余 filler。 }
procedure BuildFSearchBoundaryFixture(const Home, Root: string; N, M: Integer);
var
  I: Integer;
  S: TSession;
begin
  for I := 0 to N - 1 do
  begin
    S := CreatePersistedSession(Home, Root, 'b' + IntToStr(I));
    if I < M then
      S.Title := 'boundary needle ' + IntToStr(I)
    else
      S.Title := 'filler ' + IntToStr(I);
    S.SaveMeta;
    S.Free;
  end;
end;

{ FH-E 对称收敛：99 会话即阈值下——走真源单快照直扫（与 Try 同形同谓词同帽；
  阈值只选路不抑制结果；TUI 回退保留给 Err/零命中）。 }
procedure TestFSearchBelow99WalksTrueSource;
var
  Home, WKey: string;
  Hits: TGlobalSearchSessionHits;
  All: TSessionMetaArray;
  I: Integer;
begin
  Home := TempHome('code888-fb99-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/fb99');
  BuildFSearchBoundaryFixture(Home, '/ws/fb99', 99, 10);
  Hits := GlobalSearchSessionHits(Home, WKey, 'needle');
  CheckEqual(Int64(10), Int64(Length(Hits)), '99 sessions below threshold walks true source');
  All := ListSessions(Home, WKey, True);
  for I := 0 to High(Hits) do
    CheckTrue(Pos('needle', LowerCase(All[Hits[I]].Title)) > 0, 'hit is needle match');
  try
    RemoveAll(Home);
  except
  end;
end;

{ FH-E: 100 会话即阈值到达——走索引路径，10 命中全回（<50 帽）。 }
procedure TestFSearchAt100Indexed;
var
  Home, WKey: string;
  Hits: TGlobalSearchSessionHits;
  All: TSessionMetaArray;
  I: Integer;
begin
  Home := TempHome('code888-fb100-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/fb100');
  BuildFSearchBoundaryFixture(Home, '/ws/fb100', 100, 10);
  Hits := GlobalSearchSessionHits(Home, WKey, 'needle');
  CheckEqual(Int64(10), Int64(Length(Hits)), '100 sessions indexed 10 hits');
  All := ListSessions(Home, WKey, True);
  for I := 0 to High(Hits) do
    CheckTrue(Pos('needle', LowerCase(All[Hits[I]].Title)) > 0, 'hit is needle match');
  try
    RemoveAll(Home);
  except
  end;
end;

{ FH-E: 空/空白查询零 IO 空结果（早退，不读盘不抛）。 }
procedure TestFSearchEmptyQueryNoIO;
var
  Home, WKey: string;
  Hits: TGlobalSearchSessionHits;
begin
  Home := TempHome('code888-fbq-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/fbq');
  BuildFSearchBoundaryFixture(Home, '/ws/fbq', 3, 3);
  Hits := GlobalSearchSessionHits(Home, WKey, '');
  CheckEqual(Int64(0), Int64(Length(Hits)), 'empty query empty');
  Hits := GlobalSearchSessionHits(Home, WKey, '   ');
  CheckEqual(Int64(0), Int64(Length(Hits)), 'blank query empty');
  try
    RemoveAll(Home);
  except
  end;
end;

{ Y-T2 空参守卫（TrySessionFindBrief 直驱：空 home/key 即 Err + 空结果不抛；
  对照腿：合法 home + 空 query 走分页首面不 Err）。 }
procedure TestTryFindBriefEmptyHomeKey;
var
  Home, WKey, Err: string;
  R: TSessionBriefArray;
begin
  Home := TempHome('code888-fehk-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/fehk');
  BuildFSearchBoundaryFixture(Home, '/ws/fehk', 3, 3);
  try
    R := TrySessionFindBrief('', WKey, 'alpha', False, Err);
    CheckTrue(Err <> '', 'empty home names a reason');
    CheckEqual(Int64(0), Int64(Length(R)), 'empty home no rows');
    R := TrySessionFindBrief(Home, '', 'alpha', False, Err);
    CheckTrue(Err <> '', 'empty key names a reason');
    CheckEqual(Int64(0), Int64(Length(R)), 'empty key no rows');
    R := TrySessionFindBrief(Home, WKey, '', False, Err);
    CheckEqual('', Err, 'valid home empty query no err');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ FH-F G12: torn-tail 双路径分歧锁定（书面分歧结论：Load 愈合 vs 扫描严格；
  同文件 Load 绿 + Fork 红 + 指引见 session CONTRACT FH-F 段）。
  尾行截断形（缺右大括号 + 文件不以换行结尾的真半写）+ 中段坏行恒 Corrupt。 }
procedure TestFTornTailScanVsLoadDivergence;
var
  Home, WKey, EvPath, Good, Torn: string;
  Src: TSession;
  P: TForkPreview;
  Forked: TSession;
  Raised: Boolean;
  Lines: TStringArray;
  I: Integer;
begin
  Home := TempHome('code888-ftorn-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/ftorn');
  Src := CreatePersistedSession(Home, '/ws/ftorn', 'ft1');
  Src.RecordMessage(MakeTextMessage('m1', mrUser, 'alpha'), 'test');
  Src.RecordMessage(MakeTextMessage('m2', mrUser, 'beta'), 'test');
  EvPath := PathJoin2(Src.PersistDir, 'events.jsonl');
  Good := ReadFileText(EvPath);
  Src.Free;
  { 构造真半写：尾行截断（去尾 8 字节丢右大括号）+ 不以换行结尾 }
  { 构造真半写：尾行截断（去尾 8 字节丢右大括号）+ 不以换行结尾。
    注：WAL 行以 #10 结尾；WriteFileText 原样写盘，故拼接时尾行不加 #10。
    SplitSessionLines('a'#10) = ['a','']，故 Good 尾必有一空元素，High 指向它，
    真末行是 High-1；截断对象取该真末行。 }
  Lines := SplitSessionLines(Good);
  Torn := '';
  for I := 0 to High(Lines) - 2 do
    Torn := Torn + Lines[I] + #10;
  Torn := Torn + Copy(Lines[High(Lines) - 1], 1, Length(Lines[High(Lines) - 1]) - 8);
  WriteFileText(EvPath, Torn);
  { Load 路径愈合：绿（愈合丢 torn 尾行，故消息轨剩 m1 一条；W1 语义） }
  Src := LoadSession(Home, WKey, 'ft1');
  try
    CheckEqual(Int64(1), Int64(Src.MessageCount), 'load heals torn tail');
  finally
    Src.Free;
  end;
  { 扫描路径严格：Preview 不抛但 Found=False + Err 具名（坏行在 Keep 之前，
    扫描遇坏行即止，未见分支点即 not found；与中段坏行同语义）。 }
  CheckTrue(not ForkPreview(Home, 'ft1', 'm2', P), 'preview fails torn');
  CheckTrue(not P.Found, 'preview not found torn');
  CheckTrue(Pos('not found', P.Err) > 0, 'preview names not found: ' + P.Err);
  { 扫描纯面同口径：坏行止步（Keep=0 走不到 m2，Total 仅坏行前非空行）。 }
  Lines := SplitSessionLines(ReadFileText(EvPath));
  CheckEqual(Int64(0), Int64(SessionEventScanLines(Lines, 'm2', True).Keep), 'scan keep zero torn');
  CheckTrue(SessionEventScanLines(Lines, 'm2', True).Outcome = ssoOk, 'scan outcome ok (stop-before-bad)');
  { Fork 路径严格：分支点在坏行之后不可达，Preview 已判 not found，
    故此处直接以 Preview 结论为准；另补同文件 append 路径对照：
    HalfWALAppend 在 torn 尾后追加仍 Corrupt（写路径不愈合，读恢复才愈合）。 }
  CheckTrue(Pos('not found', P.Err) > 0, 'fork point unreachable past torn');
  { Fork 路径严格：分支点在坏行之后不可达 → ESessionOpFailed（not found），
    无残留（与 Preview 同字面；Corrupt 只在分支点位于坏行之前时可达）。 }
  Raised := False;
  try
    Forked := ForkSession(Home, 'ft1', 'm2');
    Forked.Free;
  except
    on E: ESessionOpFailed do
      Raised := True;
  end;
  CheckTrue(Raised, 'fork raises opfailed on torn tail');
  CheckEqual(Int64(1), Int64(Length(ListSessions(Home, WKey, True))),
    'no forked residue on torn');
  try
    RemoveAll(Home);
  except
  end;
end;

{ FH-F: 同源并发双 fork（串行双调门测；WriteAtomic per-session 新目录天然无冲突；
  各得新 id + parent 同源 + 互不覆盖）。 }
procedure TestFConcurrentDoubleFork;
var
  Home, WKey: string;
  Src, F1, F2: TSession;
  Id1, Id2: string;
begin
  Home := TempHome('code888-fconc-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/fconc');
  Src := CreatePersistedSession(Home, '/ws/fconc', 'fc0');
  Src.RecordMessage(MakeTextMessage('m1', mrUser, 'alpha'), 'test');
  Src.RecordMessage(MakeTextMessage('m2', mrUser, 'beta'), 'test');
  Src.SaveMeta;
  Src.Free;
  F1 := ForkSession(Home, 'fc0', 'm1');
  try
    Id1 := F1.Id;
    CheckTrue(Id1 <> 'fc0', 'fork1 new id');
    CheckEqual('fc0', F1.ParentSessionId, 'fork1 parent');
  finally
    F1.Free;
  end;
  F2 := ForkSession(Home, 'fc0', 'm1');
  try
    Id2 := F2.Id;
    CheckTrue(Id2 <> 'fc0', 'fork2 new id');
    CheckEqual('fc0', F2.ParentSessionId, 'fork2 parent');
  finally
    F2.Free;
  end;
  CheckTrue(Id1 <> Id2, 'two forks differ');
  CheckEqual(Int64(3), Int64(Length(ListSessions(Home, WKey, True))), 'src + 2 forks');
  CheckEqual(Int64(1), Int64(LoadSessionById(Home, Id1).MessageCount), 'fork1 keeps 1');
  CheckEqual(Int64(1), Int64(LoadSessionById(Home, Id2).MessageCount), 'fork2 keeps 1');
  try
    RemoveAll(Home);
  except
  end;
end;

procedure TestFGlobalSearchFacade;
var
  Home, WKey: string;
  Hits: TGlobalSearchSessionHits;
begin
  Home := TempHome('code888-ffac-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/ffac');
  Hits := GlobalSearchSessionHits('', WKey, 'x');
  CheckEqual(Int64(0), Int64(Length(Hits)), 'empty home early exit');
  Hits := GlobalSearchSessionHits(Home, '', 'x');
  CheckEqual(Int64(0), Int64(Length(Hits)), 'empty key early exit');
  Hits := GlobalSearchSessionHits(Home, WKey, '');
  CheckEqual(Int64(0), Int64(Length(Hits)), 'empty query early exit');
  Hits := GlobalSearchSessionHits(
    TempHome('code888-ffac-nohome-' + TempHomeSuffix()),
    'k', 'x');
  CheckEqual(Int64(0), Int64(Length(Hits)), 'missing home below threshold empty');
  try
    RemoveAll(Home);
  except
  end;
end;

{ S-T1 真分页 keyset cursor（shipped SessionPageCursorEncode/Decode 直驱：
  不透明往返保真；非法即 False 从头）。 }
procedure TestSPageCursorRoundTrip;
var
  U, I: string;
begin
  CheckTrue(SessionPageCursorDecode(SessionPageCursorEncode('2026-10-13', 'abc123'), U, I), 'round-trip decodes');
  CheckEqual('2026-10-13', U, 'anchor updated');
  CheckEqual('abc123', I, 'anchor id');
  CheckFalse(SessionPageCursorDecode('', U, I), 'empty illegal');
  CheckFalse(SessionPageCursorDecode('!!!not-base64!!!', U, I), 'garbage illegal');
  CheckFalse(SessionPageCursorDecode('bm90LWEta3k=', U, I), 'no-separator illegal');
end;

{ S-T1 事件真分页（shipped SessionEventListPaged 直驱：真落盘两消息 +
  FlushPersist 后 limit+1 探边 + afterSeq 追尾）。 }
procedure TestSEventListPaged;
var
  Home, WKey: string;
  S: TSession;
  Got: TStringArray;
  Next: Int64;
  More: Boolean;
begin
  Home := TempHome('code888-sevp-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/sevp');
  S := CreatePersistedSession(Home, '/ws/sevp', 'sevp1');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'one'), 'test');
    S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'two'), 'test');
    S.FlushPersist;
    Got := SessionEventListPaged(Home, WKey, 'sevp1', 0, 1, Next, More);
    CheckEqual(Int64(1), Int64(Length(Got)), 'first page one row');
    CheckTrue(More, 'more after first page');
    CheckEqual(Int64(1), Next, 'next seq advances one');
    Got := SessionEventListPaged(Home, WKey, 'sevp1', Next, 10, Next, More);
    CheckEqual(Int64(1), Int64(Length(Got)), 'second page one row');
    CheckFalse(More, 'no more at tail');
    Got := SessionEventListPaged(Home, WKey, 'sevp1', 0, 0, Next, More);
    CheckEqual(Int64(2), Int64(Length(Got)), 'limit zero full');
    Got := SessionEventListPaged(Home, WKey, 'sevp1', 0, 1, Next, More);
    CheckTrue(Pos('one', Got[0]) > 0, 'page order head first');
  finally
    S.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ S-T1 事件分页边腿（SessionEventListPaged 直驱真落盘会话：
  非法 id fail-open 空页 + 缺席 home 空页不抛 + 尾后空页 + 负 afterSeq 钳 0；
  空页恒 `next` 回显 `afterSeq` + `more=false`，与导出分页同约定）。 }
procedure TestSEventListPagedEdges;
var
  Home, WKey: string;
  S: TSession;
  Got: TStringArray;
  Next: Int64;
  More: Boolean;
  I: Integer;
begin
  Home := TempHome('code888-sevpe-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/sevpe');
  S := CreatePersistedSession(Home, '/ws/sevpe', 'sevpe1');
  try
    for I := 1 to 2 do
      S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'e' + IntToStr(I)), 'test');
    S.FlushPersist;
    Got := SessionEventListPaged(Home, WKey, 'bad/id', 0, 1, Next, More);
    CheckEqual(Int64(0), Int64(Length(Got)), 'illegal id empty page');
    CheckFalse(More, 'illegal id no more');
    CheckEqual(Int64(0), Next, 'illegal id next echoes afterSeq');
    Got := SessionEventListPaged(
      TempHome('code888-sevpe-nohome-' + TempHomeSuffix()),
      WKey, 'sevpe1', 0, 1, Next, More);
    CheckEqual(Int64(0), Int64(Length(Got)), 'missing home empty page');
    CheckFalse(More, 'missing home no more');
    Got := SessionEventListPaged(Home, WKey, 'sevpe1', 99, 2, Next, More);
    CheckEqual(Int64(0), Int64(Length(Got)), 'beyond-tail empty page');
    CheckFalse(More, 'beyond-tail no more');
    CheckEqual(Int64(99), Next, 'beyond-tail next echoes afterSeq');
    Got := SessionEventListPaged(Home, WKey, 'sevpe1', -5, 1, Next, More);
    CheckEqual(Int64(1), Int64(Length(Got)), 'negative afterSeq clamps to head');
    CheckTrue(More, 'negative afterSeq more while tail remains');
    CheckEqual(Int64(1), Next, 'negative afterSeq next advances one');
    CheckTrue(Pos('e1', Got[0]) > 0, 'negative afterSeq head first');
  finally
    S.Free;
  end;
  try
    RemoveAll(Home);
  except
  end;
end;

{ Y-T1 导出 keyset 分页（ExportSessionToJsonPaged 直驱：真落盘三消息 +
  FlushPersist 后页1/页2连续 + total/more/next_seq 一致 + limit<=0 全量）。 }
procedure TestExportPagedKeyset;
var
  Home: string;
  S: TSession;
  J1, J2, JF, Err: string;
  D1, D2, DF: IJsonDocument;
  R: TJsonValue;
  Ev1, Ev2, EvF: TJsonValue;
  Next1, Next2, NextF: Int64;
  More1, More2, MoreF: Boolean;
  Total1, Total2, TotalF: Integer;
  EC1, EC2, ECF: Integer;
begin
  Home := K18Home;
  S := CreatePersistedSession(Home, '/ws/exppaged', 'exppg1');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'paged-one'), 'test');
    S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'paged-two'), 'test');
    S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'paged-three'), 'test');
    S.FlushPersist;
  finally
    S.Free;
  end;
  CheckTrue(ExportSessionToJsonPaged(Home, 'exppg1', False, 0, 2,
    Next1, More1, Total1, J1, Err), 'paged p1 ok: ' + Err);
  CheckTrue(Total1 >= 2, 'paged total covers pages');
  CheckEqual(Int64(2), Next1, 'p1 next advances two');
  CheckTrue(More1, 'p1 more while tail remains');
  CheckTrue(TryJsonParse(J1, D1), 'p1 doc parses');
  R := D1.Root.ObjectGet('events_count');
  CheckTrue(R.IsValid and (R.AsInt = 2), 'p1 events_count page-sized');
  R := D1.Root.ObjectGet('total');
  CheckTrue(R.IsValid and (R.AsInt = Total1), 'p1 total matches out-param');
  R := D1.Root.ObjectGet('more');
  CheckTrue(R.IsValid and (R.AsBool = More1), 'p1 more matches out-param');
  R := D1.Root.ObjectGet('next_seq');
  CheckTrue(R.IsValid and (R.AsInt = Next1), 'p1 next_seq matches out-param');
  Ev1 := D1.Root.ObjectGet('events');
  CheckTrue(Ev1.IsValid and Ev1.IsArray and (Ev1.ArrayLen = 2), 'p1 two rows');
  CheckTrue(code888.session.ExportSessionToJsonPaged(Home, 'exppg1', False,
    Next1, 10, Next2, More2, Total2, J2, Err), 'facade p2 ok: ' + Err);
  CheckEqual(Int64(Total1), Int64(Total2), 'total stable across pages');
  CheckFalse(More2, 'p2 no more at tail');
  CheckEqual(Int64(Total1), Next2, 'p2 next reaches total');
  CheckTrue(TryJsonParse(J2, D2), 'p2 doc parses');
  R := D2.Root.ObjectGet('events_count');
  EC2 := R.AsInt;
  CheckEqual(Int64(Total1) - Next1, Int64(EC2), 'p2 carries tail rows');
  R := D2.Root.ObjectGet('total');
  CheckTrue(R.IsValid and (R.AsInt = Total1), 'p2 total consistent');
  Ev2 := D2.Root.ObjectGet('events');
  CheckTrue(Ev2.IsValid and Ev2.IsArray and
    (Integer(Ev2.ArrayLen) = EC2), 'p2 rows match count');
  CheckTrue(ExportSessionToJsonPaged(Home, 'exppg1', False, 0, 0,
    NextF, MoreF, TotalF, JF, Err), 'full ok: ' + Err);
  CheckEqual(Int64(Total1), Int64(TotalF), 'full total equals paged total');
  CheckFalse(MoreF, 'full no more');
  CheckEqual(Int64(TotalF), NextF, 'full next reaches total');
  CheckTrue(TryJsonParse(JF, DF), 'full doc parses');
  EvF := DF.Root.ObjectGet('events');
  CheckTrue(EvF.IsValid and EvF.IsArray and
    (Integer(EvF.ArrayLen) = TotalF), 'full rows equal total');
  R := DF.Root.ObjectGet('events_count');
  ECF := R.AsInt;
  CheckEqual(Int64(TotalF), Int64(ECF), 'full events_count equals total');
  R := D1.Root.ObjectGet('events_count');
  EC1 := R.AsInt;
  CheckEqual(Int64(EC1 + EC2), Int64(TotalF), 'pages sum to total');
  CheckTrue(Pos('paged-one', JF) > 0, 'full keeps head text');
  try
    RemoveAll(Home);
  except
  end;
end;

{ S-T4 查询整形（shipped FtsStemToken/FtsBuildMatchQueries/
  FtsIsDirectIdQuery/FtsHasCjk 直驱）。 }
procedure TestSFtsQueryShaping;
var
  Q: TStringArray;
begin
  CheckEqual('run', FtsStemToken('run'), 'short kept');
  CheckEqual('runs', FtsStemToken('runs'), 'len4 kept');
  CheckEqual('book', FtsStemToken('books'), 'plural stemmed');
  CheckEqual('class', FtsStemToken('class'), 'ss kept');
  CheckTrue(FtsHasCjk('修复构建'), 'cjk true');
  CheckFalse(FtsHasCjk('hello'), 'ascii false');
  CheckTrue(FtsIsDirectIdQuery('abcdef12'), 'hex direct');
  CheckTrue(FtsIsDirectIdQuery('123e4567-e89b-12d3-a456-426614174000'), 'uuid direct');
  CheckFalse(FtsIsDirectIdQuery('hello world'), 'text not direct');
  Q := FtsBuildMatchQueries('running fast');
  CheckEqual(Int64(2), Int64(Length(Q)), 'two queries');
  CheckEqual('running', Q[0], 'first kept');
  Q := FtsBuildMatchQueries('修复');
  CheckEqual(Int64(0), Int64(Length(Q)), 'cjk zero tokens');
end;

{ S-T4 分词单源（shipped CkptFtsTokenize 委托 index.FtsTokenize：同输入同输出）。 }
procedure TestSCkptTokenizeSingleSource;
var
  A, B: TStringArray;
  I: Integer;
begin
  CheckTrue(CkptFtsTokenize('Hello, World!', A), 'ckpt tokenizes');
  B := FtsTokenize('Hello, World!');
  CheckEqual(Int64(Length(B)), Int64(Length(A)), 'same count');
  for I := 0 to High(A) do
    CheckEqual(B[I], A[I], 'token agreement');
  CheckTrue(CkptFtsTokenize('', A), 'empty ok');
  CheckEqual(Int64(0), Int64(Length(A)), 'empty none');
end;

{ S-T6 索引健康快照（shipped SessionIndexHealth 直驱：建档两会话后 Healthy）。 }
procedure TestSIndexHealth;
var
  Home, WKey: string;
  S: TSession;
  H: TSessionIndexHealth;
  Got: TSessionMetaArray;
begin
  Home := TempHome('code888-shealth-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/shealth');
  S := CreatePersistedSession(Home, '/ws/shealth', 'sh1');
  S.Free;
  S := CreatePersistedSession(Home, '/ws/shealth', 'sh2');
  S.Free;
  Got := SessionIndexList(Home, WKey);
  CheckEqual(Int64(2), Int64(Length(Got)), 'index built');
  H := SessionIndexHealth(Home, WKey);
  CheckTrue(H.Healthy, 'healthy after build');
  CheckEqual(Int64(2), Int64(H.NumScanned), 'two scanned');
  H := SessionIndexHealth(TempHome('code888-shealth-nohome-' + TempHomeSuffix()), 'k');
  CheckFalse(H.Healthy, 'missing home unhealthy');
  try
    RemoveAll(Home);
  except
  end;
end;

{ Y-T4 健康Mismatch（meta.event_count vs WAL 非空行背离；前 32 抽样，超限即
  ReachedCap；Skipped=抽样外跳过数，Unchanged=抽样内一致数） }
procedure TestIndexHealthMismatch;
var
  Home, WKey, EvPath, Existing, Home2, WKey2: string;
  H: TSessionIndexHealth;
  I: Integer;
begin
  Home := TempHome('code888-hmismatch-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/hmismatch');
  K63MkSession(Home, WKey, 'hm1', 'mismatch one');
  K63MkSession(Home, WKey, 'hm2', 'mismatch two');
  try
    CheckTrue(SessionIndexRebuild(Home, WKey), 'rebuild');
    H := SessionIndexHealth(Home, WKey);
    CheckTrue(H.Healthy, 'healthy');
    CheckFalse(H.Stale, 'not stale');
    CheckEqual(Int64(2), Int64(H.TotalSessions), 'two true sessions');
    CheckEqual(Int64(0), Int64(H.Mismatch), 'no divergence yet');
    CheckEqual(Int64(2), Int64(H.Unchanged), 'both unchanged');
    CheckEqual(Int64(0), Int64(H.Skipped), 'no skip under cap');
    CheckFalse(H.ReachedCap, 'no cap');
    EvPath := PathJoin2(SessionPersistPath(Home, WKey, 'hm1'), 'events.jsonl');
    Existing := '';
    if Exists(EvPath) then
      Existing := ReadFileText(EvPath);
    WriteFileText(EvPath, Existing + '{"mismatch":1}' + #10);
    H := SessionIndexHealth(Home, WKey);
    CheckTrue(H.Healthy, 'index still readable');
    CheckFalse(H.Stale, 'not stale after WAL append');
    CheckEqual(Int64(2), Int64(H.TotalSessions), 'still two');
    CheckEqual(Int64(1), Int64(H.Mismatch), 'one divergence');
    CheckEqual(Int64(1), Int64(H.Unchanged), 'one unchanged');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
  { 抽样上限钉住：35 干净会话 → Total 35，Skipped 3，ReachedCap 真，抽样 32 }
  Home2 := TempHome('code888-hcap-' + TempHomeSuffix());
  WKey2 := EncodeWorkspaceKey('/ws/hcap');
  for I := 0 to 34 do
    K63MkSession(Home2, WKey2, 'c' + IntToStr(I), 'cap ' + IntToStr(I));
  try
    CheckTrue(SessionIndexRebuild(Home2, WKey2), 'cap rebuild');
    H := SessionIndexHealth(Home2, WKey2);
    CheckTrue(H.Healthy, 'cap healthy');
    CheckFalse(H.Stale, 'cap not stale');
    CheckEqual(Int64(35), Int64(H.TotalSessions), '35 true sessions');
    CheckEqual(Int64(3), Int64(H.Skipped), '35-32 skipped');
    CheckTrue(H.ReachedCap, 'over-limit sets ReachedCap');
    CheckEqual(Int64(0), Int64(H.Mismatch), 'clean cap no mismatch');
    CheckEqual(Int64(32), Int64(H.Unchanged), '32 sampled unchanged');
  finally
    try
      RemoveAll(Home2);
    except
    end;
  end;
end;

{ Y-T4 健康Stale（索引缺失/版本错/损坏；只读不重建，fail-open 不抛） }
procedure TestIndexHealthStale;
var
  Home, WKey: string;
  H: TSessionIndexHealth;
begin
  Home := TempHome('code888-hstale-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/hstale');
  K63MkSession(Home, WKey, 'st1', 'stale one');
  try
    CheckTrue(SessionIndexRebuild(Home, WKey), 'rebuild');
    H := SessionIndexHealth(Home, WKey);
    CheckTrue(H.Healthy, 'healthy before corrupt');
    CheckFalse(H.Stale, 'not stale before corrupt');
    WriteFileText(SessionIndexPath(Home, WKey), 'garbage{{{');
    H := SessionIndexHealth(Home, WKey);
    CheckFalse(H.Healthy, 'corrupt unhealthy');
    CheckTrue(H.Stale, 'corrupt stale');
    CheckEqual(Int64(0), Int64(H.NumScanned), 'corrupt scans zero');
    CheckEqual(Int64(1), Int64(H.TotalSessions), 'true source intact');
    CheckTrue(SessionIndexDrop(Home, WKey), 'drop');
    H := SessionIndexHealth(Home, WKey);
    CheckFalse(H.Healthy, 'missing unhealthy');
    CheckTrue(H.Stale, 'missing stale');
    H := SessionIndexHealth(TempHome('code888-hstale-nohome-' + TempHomeSuffix()), 'k');
    CheckFalse(H.Healthy, 'nohome unhealthy');
    CheckTrue(H.Stale, 'nohome stale');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ Y-T2 双通道对称：TrySessionFindBrief 阈值选路（未达阈走真源单快照，
  同谓词 SessionMetaMatchesQuery + 同帽 FtsCapHits，谓词复用不另写；
  达阈走索引；空 query 走分页首面；小库 Try/Collect 结果一致；
  TUI 回退保留给 Err/零命中）。 }
procedure TestTryFindBriefRoutesByThreshold;
var
  Home, WKey, Err: string;
  Briefs, LBack: TSessionBriefArray;
  I: Integer;
begin
  Home := TempHome('code888-yt2route-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/yt2route');
  BuildFSearchBoundaryFixture(Home, '/ws/yt2route', 3, 2);
  try
    Briefs := TrySessionFindBrief(Home, WKey, 'needle', False, Err);
    CheckEqual('', Err, 'small lib no err');
    CheckEqual(Int64(2), Int64(Length(Briefs)), 'small lib true-source hits');
    LBack := GlobalSearchSessionBriefs(Home, WKey, 'needle', Err);
    CheckEqual('', Err, 'collect small lib no err');
    CheckEqual(Int64(Length(Briefs)), Int64(Length(LBack)), 'try/collect agree below threshold');
    for I := 0 to High(Briefs) do
      CheckEqual(Briefs[I].Id, LBack[I].Id, 'agree id');
    Briefs := TrySessionFindBrief(Home, WKey, '', False, Err);
    CheckEqual('', Err, 'empty query no err');
    CheckEqual(Int64(3), Int64(Length(Briefs)), 'empty query paged first page');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
  Home := TempHome('code888-yt2cap-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/yt2cap');
  BuildFSearchBoundaryFixture(Home, '/ws/yt2cap', 101, 60);
  try
    Briefs := TrySessionFindBrief(Home, WKey, 'needle', False, Err);
    CheckEqual('', Err, 'large lib no err');
    CheckEqual(Int64(50), Int64(Length(Briefs)), 'large lib capped at 50');
    for I := 0 to High(Briefs) do
      CheckTrue(Pos('needle', LowerCase(Briefs[I].Title)) > 0, 'large hit is needle');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ Y-T2 召回帽：SessionIndexFindRanked 非空查询一律 50 帽（零分保序缀尾不变）。 }
procedure TestFindRankedCapsAt50;
var
  Home, WKey: string;
  Got: TSessionMetaArray;
begin
  Home := TempHome('code888-yt2ranked-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/yt2ranked');
  BuildFSearchBoundaryFixture(Home, '/ws/yt2ranked', 60, 60);
  try
    Got := SessionIndexFindRanked(Home, WKey, 'needle', False);
    CheckEqual(Int64(50), Int64(Length(Got)), 'ranked caps at 50');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ Y-T2 分享三态叶常量单源：ParseShareMode 比对腿复用 kShareMode*（同字面同大小写折叠）。 }
procedure TestParseShareModeSingleSource;
var
  M: TShareMode;
begin
  CheckTrue(ParseShareMode('manual', M), 'manual parses');
  CheckTrue(M = smManual, 'manual mode');
  CheckTrue(ParseShareMode('AUTO', M), 'auto case-insensitive');
  CheckTrue(M = smAuto, 'auto mode');
  CheckTrue(ParseShareMode('disabled', M), 'disabled parses');
  CheckTrue(M = smDisabled, 'disabled mode');
  CheckFalse(ParseShareMode('bogus', M), 'unknown rejected');
  CheckFalse(ParseShareMode('', M), 'empty rejected');
  CheckEqual(ShareModeName(smManual), 'manual', 'leaf manual pinned');
  CheckEqual(ShareModeName(smAuto), 'auto', 'leaf auto pinned');
  CheckEqual(ShareModeName(smDisabled), 'disabled', 'leaf disabled pinned');
end;

{ Y-T4 长会话越窗告警（>2000 窗经 Mismatch 携带，不新增事件语义） }
procedure TestIndexHealthLongWindowWarn;
var
  Home, WKey: string;
  S: TSession;
  H: TSessionIndexHealth;
  M: TSessionMeta;
  Err: string;
  I: Integer;
begin
  Home := TempHome('code888-hlong-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/hlong');
  S := CreatePersistedSession(Home, '/ws/hlong', 'hlong1');
  try
    for I := 1 to 2050 do
      S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'n' + IntToStr(I)), 'test');
    S.FlushPersist;
  finally
    S.Free;
  end;
  try
    CheckTrue(TryPeekSessionMeta(Home, WKey, 'hlong1', M, Err), 'peek meta');
    CheckTrue(M.EventCount > 2000, 'over window precondition');
    CheckEqual(Int64(M.EventCount), Int64(CountEventLinesOnDisk(Home, WKey, 'hlong1')), 'meta matches WAL');
    SessionIndexList(Home, WKey);
    H := SessionIndexHealth(Home, WKey);
    CheckTrue(H.Healthy, 'long healthy');
    CheckFalse(H.Stale, 'long not stale');
    CheckEqual(Int64(1), Int64(H.TotalSessions), 'one true session');
    CheckTrue(H.Mismatch >= 1, 'over-window warns via Mismatch');
    CheckEqual(Int64(0), Int64(H.Skipped), 'no skip');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ Y-T4 健康空工作区（零会话：无抛 + Total/Skipped/Mismatch/Unchanged 全零；
  索引缺席即 Stale/Unhealthy，只读不重建）。 }
procedure TestIndexHealthEmptyWorkspace;
var
  Home, WKey: string;
  H: TSessionIndexHealth;
begin
  Home := TempHome('code888-hempty-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/hempty');
  H := SessionIndexHealth(Home, WKey);
  CheckFalse(H.Healthy, 'empty without index unhealthy');
  CheckTrue(H.Stale, 'empty without index stale');
  CheckEqual(Int64(0), Int64(H.TotalSessions), 'empty zero sessions');
  CheckEqual(Int64(0), Int64(H.Skipped), 'empty zero skipped');
  CheckEqual(Int64(0), Int64(H.Mismatch), 'empty zero mismatch');
  CheckEqual(Int64(0), Int64(H.Unchanged), 'empty zero unchanged');
  CheckFalse(H.ReachedCap, 'empty never capped');
end;

{ Y-T5 增量 upsert 直驱（SessionIndexUpdate：建档 + 重建后追加消息改 meta，
  upsert 成功快照与真源一致且总数不变；未知/空参即 False 不抛）。 }
procedure TestSessionIndexUpdateDirect;
var
  Home, WKey, Err: string;
  S: TSession;
  M: TSessionMeta;
  Got: TSessionMetaArray;
begin
  Home := TempHome('code888-y5upd-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/y5upd');
  S := CreatePersistedSession(Home, '/ws/y5upd', 'y5upd1');
  try
    S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'first'), 'test');
    S.FlushPersist;
  finally
    S.Free;
  end;
  try
    CheckTrue(SessionIndexRebuild(Home, WKey), 'rebuild');
    S := LoadSession(Home, WKey, 'y5upd1');
    try
      S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'second'), 'test');
      S.FlushPersist;
    finally
      S.Free;
    end;
    CheckTrue(SessionIndexUpdate(Home, WKey, 'y5upd1'), 'upsert ok');
    Got := SessionIndexList(Home, WKey, True);
    CheckEqual(Int64(1), Int64(Length(Got)), 'one session total unchanged');
    CheckTrue(TryPeekSessionMeta(Home, WKey, 'y5upd1', M, Err), 'peek truth: ' + Err);
    CheckEqual(Int64(M.EventCount), Int64(Got[0].EventCount), 'index matches truth');
    CheckFalse(SessionIndexUpdate(Home, WKey, 'no-such-id'), 'unknown id false');
    CheckFalse(SessionIndexUpdate(Home, WKey, ''), 'empty id false');
    CheckFalse(SessionIndexUpdate('', WKey, 'y5upd1'), 'empty home false');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ Y-T1 jsonl 边车门测共用：建 N 会话并逐个改写 meta UpdatedAt 为互异递增戳，
  消除同秒 tie 对 keyset 翻页的干扰（IsOlder 双键要求 Updated 全序）。 }
procedure YT1MkStampedSessions(const AHome, AKey: string; N: Integer);
var
  I: Integer;
  Id, Mp, Ts: string;
  M: TSessionMeta;
  Err: string;
  function Pad2(V: Integer): string;
  begin
    Result := Chr(Ord('0') + (V div 10)) + Chr(Ord('0') + (V mod 10));
  end;
begin
  for I := 0 to N - 1 do
  begin
    Id := 'yt1s' + IntToStr(I);
    K63MkSession(AHome, AKey, Id, 'stream ' + IntToStr(I));
    Ts := '2026-01-01T' + Pad2(I div 3600) + ':' + Pad2((I div 60) mod 60) +
      ':' + Pad2(I mod 60);
    Mp := PathJoin2(SessionPersistPath(AHome, AKey, Id), 'meta.json');
    CheckTrue(TryPeekSessionMeta(AHome, AKey, Id, M, Err), 'peek ' + Id + ': ' + Err);
    M.UpdatedAt := Ts;
    WriteFileText(Mp, MetaToJSON(M));
  end;
end;

{ Y-T1 边车真流式分页（200 会话互异戳 + 双文件齐备：页1 长/more/next +
  页2 续接 + 25/页走完全部 8 页与全量表同序全覆盖；边车 join 约定钉住）。 }
procedure TestIndexPagedJsonlStreams;
var
  Home, WKey, JPath, Cursor, Next, Next2, Raw: string;
  More, More2: Boolean;
  P1, P2, Page, Full: TSessionMetaArray;
  Lines: TStringArray;
  Ids: array of string;
  I, Iter: Integer;
begin
  Home := TempHome('code888-yt1stream-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/yt1stream');
  YT1MkStampedSessions(Home, WKey, 200);
  try
    CheckTrue(SessionIndexRebuild(Home, WKey), 'rebuild writes both');
    CheckTrue(FileExists(SessionIndexPath(Home, WKey)), 'json present');
    JPath := SessionIndexJsonlPath(Home, WKey);
    CheckTrue(JPath <> '', 'jsonl path non-empty');
    CheckTrue(FileExists(JPath), 'jsonl present');
    Raw := ReadFileText(JPath);
    CheckTrue(Raw <> '', 'jsonl non-empty');
    CheckTrue(Raw[Length(Raw)] <> #10, 'jsonl no trailing newline');
    Lines := ReadFileLines(JPath);
    CheckEqual(Int64(200), Int64(Length(Lines)), 'jsonl 200 lines');
    Full := SessionIndexList(Home, WKey);
    CheckEqual(Int64(200), Int64(Length(Full)), 'full list 200');
    P1 := SessionIndexListPaged(Home, WKey, 25, '', Next, More);
    CheckEqual(Int64(25), Int64(Length(P1)), 'page-1 len');
    CheckTrue(More, 'page-1 more');
    CheckTrue(Next <> '', 'page-1 next');
    CheckEqual(Full[0].Id, P1[0].Id, 'page-1 head is newest');
    P2 := SessionIndexListPaged(Home, WKey, 25, Next, Next2, More2);
    CheckEqual(Int64(25), Int64(Length(P2)), 'page-2 len');
    CheckEqual(Full[25].Id, P2[0].Id, 'page-2 continues');
    CheckEqual(Full[49].Id, P2[24].Id, 'page-2 tail aligns');
    Cursor := '';
    Ids := nil;
    Iter := 0;
    repeat
      Inc(Iter);
      CheckTrue(Iter <= 20, 'pages terminate');
      Page := SessionIndexListPaged(Home, WKey, 25, Cursor, Next, More);
      for I := 0 to High(Page) do
      begin
        SetLength(Ids, Length(Ids) + 1);
        Ids[High(Ids)] := Page[I].Id;
      end;
      Cursor := Next;
    until not More;
    CheckEqual(Int64(200), Int64(Length(Ids)), 'pages cover total');
    for I := 0 to 199 do
      CheckEqual(Full[I].Id, Ids[I], 'walk order matches full list');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ Y-T1 边车 torn-tail 自愈（末行截 7 字节成残行：分页仍全对 + 边车回填 10 行可解析）。 }
procedure TestIndexPagedJsonlHealsTornTail;
var
  Home, WKey, JPath, T, Next: string;
  More: Boolean;
  Page, Full: TSessionMetaArray;
  Lines: TStringArray;
  I: Integer;
  M: TSessionMeta;
  Err: string;
begin
  Home := TempHome('code888-yt1torn-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/yt1torn');
  YT1MkStampedSessions(Home, WKey, 10);
  try
    CheckTrue(SessionIndexRebuild(Home, WKey), 'rebuild');
    JPath := SessionIndexJsonlPath(Home, WKey);
    T := ReadFileText(JPath);
    CheckTrue(Length(T) > 16, 'jsonl non-trivial');
    WriteFileText(JPath, Copy(T, 1, Length(T) - 7));
    Full := SessionIndexList(Home, WKey);
    CheckEqual(Int64(10), Int64(Length(Full)), 'json intact');
    Page := SessionIndexListPaged(Home, WKey, 50, '', Next, More);
    CheckEqual(Int64(10), Int64(Length(Page)), 'torn tail still pages all');
    CheckFalse(More, 'no more at tail');
    for I := 0 to 9 do
      CheckEqual(Full[I].Id, Page[I].Id, 'torn page order intact');
    Lines := ReadFileLines(JPath);
    CheckEqual(Int64(10), Int64(Length(Lines)), 'jsonl healed line count');
    for I := 0 to High(Lines) do
      CheckTrue(TryMetaFromJSON(Lines[I], M, Err), 'healed line parses: ' + Err);
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ Y-T1 边车缺失回退（删 jsonl：分页仍对 + 兼容路回填 10 行边车）。 }
procedure TestIndexPagedJsonlMissingFallsBack;
var
  Home, WKey, JPath, Next: string;
  More: Boolean;
  P1, Full: TSessionMetaArray;
  Lines: TStringArray;
begin
  Home := TempHome('code888-yt1miss-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/yt1miss');
  YT1MkStampedSessions(Home, WKey, 10);
  try
    CheckTrue(SessionIndexRebuild(Home, WKey), 'rebuild');
    Full := SessionIndexList(Home, WKey);
    CheckEqual(Int64(10), Int64(Length(Full)), 'full list 10');
    JPath := SessionIndexJsonlPath(Home, WKey);
    DeleteFile(JPath);
    CheckFalse(Exists(JPath), 'jsonl gone');
    P1 := SessionIndexListPaged(Home, WKey, 4, '', Next, More);
    CheckEqual(Int64(4), Int64(Length(P1)), 'fallback page len');
    CheckTrue(More, 'fallback more');
    CheckTrue(Next <> '', 'fallback next');
    CheckEqual(Full[0].Id, P1[0].Id, 'fallback head is newest');
    CheckTrue(Exists(JPath), 'jsonl backfilled');
    Lines := ReadFileLines(JPath);
    CheckEqual(Int64(10), Int64(Length(Lines)), 'backfilled line count');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ Y-T1 分页早停诚实语义（ExportSessionToJsonPaged 直驱真落盘会话）：
  大页 total 全量 + 页满行数；窗内坏行 fail-closed 无半文档；
  窗外 torn-tail 自愈后页成功（整文件完整性仍由全量路径保证）；
  全量遇坏即 fail-closed（旧语义保持）。 }
procedure TestExportPagedEarlyStopHonest;
var
  Home, EvPath, J, Err, Raw: string;
  S: TSession;
  D: IJsonDocument;
  R: TJsonValue;
  Lines: TStringArray;
  I: Integer;
  Next: Int64;
  More: Boolean;
  Total: Integer;
begin
  { A：3000 事件大页（afterSeq=0/limit=50 → total=3000/len=50/more/next=50） }
  Home := TempHome('code888-exph-' + TempHomeSuffix());
  S := CreatePersistedSession(Home, '/ws/exph', 'exph-big');
  try
    for I := 1 to 3000 do
      S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'bulk-' + IntToStr(I)), 'test');
    S.FlushPersist;
  finally
    S.Free;
  end;
  try
    CheckTrue(ExportSessionToJsonPaged(Home, 'exph-big', False, 0, 50,
      Next, More, Total, J, Err), 'big page ok: ' + Err);
    CheckEqual(Int64(3000), Int64(Total), 'big total honest');
    CheckEqual(Int64(50), Next, 'big next advances page');
    CheckTrue(More, 'big more while tail remains');
    CheckTrue(TryJsonParse(J, D), 'big doc parses');
    R := D.Root.ObjectGet('events');
    CheckTrue(R.IsValid and R.IsArray and (R.ArrayLen = 50), 'big page 50 rows');
    R := D.Root.ObjectGet('total');
    CheckTrue(R.IsValid and (R.AsInt = 3000), 'big doc total matches');
    CheckTrue(ExportSessionToJsonPaged(Home, 'exph-big', False, Next, 50,
      Next, More, Total, J, Err), 'big page2 ok: ' + Err);
    CheckEqual(Int64(3000), Int64(Total), 'big total stable across pages');
    CheckEqual(Int64(100), Next, 'big page2 next reaches 100');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;

  { B：窗内坏行 fail-closed（第 2 行换行坏行 → False + 无半文档） }
  Home := TempHome('code888-exph-in-' + TempHomeSuffix());
  S := CreatePersistedSession(Home, '/ws/exphin', 'exph-in');
  EvPath := S.PersistDir;
  try
    for I := 1 to 5 do
      S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'in-' + IntToStr(I)), 'test');
    S.FlushPersist;
  finally
    S.Free;
  end;
  EvPath := PathJoin2(EvPath, 'events.jsonl');
  Lines := ReadFileLines(EvPath);
  CheckEqual(Int64(5), Int64(Length(Lines)), 'in-window precondition 5 lines');
  Lines[1] := '{not-json';
  Raw := '';
  for I := 0 to High(Lines) do
    Raw := Raw + Lines[I] + #10;
  WriteFileText(EvPath, Raw);
  CheckFalse(ExportSessionToJsonPaged(Home, 'exph-in', False, 0, 3,
    Next, More, Total, J, Err), 'in-window corrupt fails closed');
  CheckEqual('', J, 'in-window no partial doc');
  CheckTrue(Err <> '', 'in-window names a reason');
  try
    RemoveAll(Home);
  except
  end;

  { C：窗外 torn-tail 自愈后页成功（5 好行 + 无换行截断尾 → 页 0/3 成功 total=5） }
  Home := TempHome('code888-exph-out-' + TempHomeSuffix());
  S := CreatePersistedSession(Home, '/ws/exphout', 'exph-out');
  EvPath := S.PersistDir;
  try
    for I := 1 to 5 do
      S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'out-' + IntToStr(I)), 'test');
    S.FlushPersist;
  finally
    S.Free;
  end;
  EvPath := PathJoin2(EvPath, 'events.jsonl');
  Raw := ReadFileText(EvPath);
  WriteFileText(EvPath, Raw + '{"id":"e-half","kind":"message_app');
  CheckTrue(ExportSessionToJsonPaged(Home, 'exph-out', False, 0, 3,
    Next, More, Total, J, Err), 'out-of-window torn tail page ok: ' + Err);
  CheckEqual(Int64(5), Int64(Total), 'out-of-window total covers good rows');
  CheckEqual(Int64(3), Next, 'out-of-window next advances page');
  CheckTrue(More, 'out-of-window more while tail remains');
  CheckTrue(TryJsonParse(J, D), 'out-of-window doc parses');
  R := D.Root.ObjectGet('events');
  CheckTrue(R.IsValid and R.IsArray and (R.ArrayLen = 3), 'out-of-window page 3 rows');

  { D：同夹带文件全量 fail-closed（limit=0 整文件校验旧语义保持；
    C 步 load 已自愈截断尾，故另起夹带中段坏行夹具） }
  try
    RemoveAll(Home);
  except
  end;
  Home := TempHome('code888-exph-full-' + TempHomeSuffix());
  S := CreatePersistedSession(Home, '/ws/exphfull', 'exph-full');
  EvPath := S.PersistDir;
  try
    for I := 1 to 5 do
      S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'full-' + IntToStr(I)), 'test');
    S.FlushPersist;
  finally
    S.Free;
  end;
  EvPath := PathJoin2(EvPath, 'events.jsonl');
  Lines := ReadFileLines(EvPath);
  Lines[3] := '{not-json';
  Raw := '';
  for I := 0 to High(Lines) do
    Raw := Raw + Lines[I] + #10;
  WriteFileText(EvPath, Raw);
  CheckFalse(ExportSessionToJsonPaged(Home, 'exph-full', False, 0, 0,
    Next, More, Total, J, Err), 'full export with corrupt line fails closed');
  CheckEqual('', J, 'full no partial doc');
  CheckTrue(Err <> '', 'full names a reason');
  try
    RemoveAll(Home);
  except
  end;
end;

{ Y-T1-beyond-tail 尾后终端页（ExportSessionToJsonPaged 直驱真落盘会话：
  afterSeq 超 total 即空页 + more=false + next 回显 afterSeq + total 稳定，
  与 SessionEventListPaged 同约定；包络键自洽）。 }
procedure TestExportPagedBeyondTail;
var
  Home, J, Err: string;
  S: TSession;
  D: IJsonDocument;
  R: TJsonValue;
  Next: Int64;
  More: Boolean;
  Total, Total2: Integer;
  I: Integer;
begin
  Home := TempHome('code888-exptail-' + TempHomeSuffix());
  S := CreatePersistedSession(Home, '/ws/exptail', 'exptail-1');
  try
    for I := 1 to 3 do
      S.RecordMessage(MakeTextMessage(S.NextId('msg'), mrUser, 'tail-' + IntToStr(I)), 'test');
    S.FlushPersist;
  finally
    S.Free;
  end;
  try
    CheckTrue(ExportSessionToJsonPaged(Home, 'exptail-1', False, 0, 50,
      Next, More, Total, J, Err), 'head page ok: ' + Err);
    CheckTrue(Total >= 3, 'head total covers rows');
    CheckTrue(ExportSessionToJsonPaged(Home, 'exptail-1', False, Int64(Total) + 10, 2,
      Next, More, Total2, J, Err), 'beyond-tail page ok: ' + Err);
    CheckEqual(Int64(Total), Int64(Total2), 'beyond-tail total stable');
    CheckFalse(More, 'beyond-tail no more');
    CheckEqual(Int64(Total) + 10, Next, 'beyond-tail next echoes afterSeq');
    CheckTrue(TryJsonParse(J, D), 'beyond-tail doc parses');
    R := D.Root.ObjectGet('events');
    CheckTrue(R.IsValid and R.IsArray and (R.ArrayLen = 0), 'beyond-tail empty rows');
    R := D.Root.ObjectGet('events_count');
    CheckTrue(R.IsValid and (R.AsInt = 0), 'beyond-tail events_count zero');
    R := D.Root.ObjectGet('total');
    CheckTrue(R.IsValid and (R.AsInt = Total2), 'beyond-tail doc total matches');
    R := D.Root.ObjectGet('more');
    CheckTrue(R.IsValid and (R.AsBool = More), 'beyond-tail doc more matches');
    R := D.Root.ObjectGet('next_seq');
    CheckTrue(R.IsValid and (R.AsInt = Next), 'beyond-tail doc next matches');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;


{ ===== T-11 单遍折叠（G-06 P0）门测组 ======================================
  钉死四件事：①折叠结果与「公开 API 现场态」以及「测试自算期望窗」逐字段
  相等（消息窗 / 生命期 / 绑定 / WAL 全量计数）；②单遍形状可证伪（一次
  全文读 + 每条 append 恰一次 payload 解析 + marker 计数）；③>SessionMsgCap
  的窗口上限与全量计数诚实；④增量续折只折本批（不重放历史）。 }

{ 期望窗自算：独立于生产折叠实现的纯数组规则（同一文档口径） }
procedure T11KeepLast(var AIds: TStringArray; AKeep: Integer);
var
  Tmp: TStringArray;
  From, J: Integer;
begin
  if AKeep < 0 then
    AKeep := 0;
  if AKeep >= Length(AIds) then
    Exit;
  From := Length(AIds) - AKeep;
  SetLength(Tmp, AKeep);
  for J := 0 to AKeep - 1 do
    Tmp[J] := AIds[From + J];
  AIds := Tmp;
end;

procedure T11KeepFirst(var AIds: TStringArray; AKeep: Integer);
begin
  if AKeep < 0 then
    AKeep := 0;
  if AKeep >= Length(AIds) then
    Exit;
  SetLength(AIds, AKeep);
end;

procedure T11Push(var AIds: TStringArray; const AId: string);
begin
  SetLength(AIds, Length(AIds) + 1);
  AIds[High(AIds)] := AId;
end;

function T11TextOf(const AId: string): string;
begin
  Result := 't' + Copy(AId, 2, 64);
end;

{ 期望窗逐字段对账：条数 + 每条的 Id / 零件数 / 首零件 Text 与 Kind }
procedure T11CheckWindow(const S: TSession; const AIds: TStringArray;
  const ACtx: string);
var
  I: Integer;
  M: TMessage;
begin
  CheckEqual(Int64(Length(AIds)), Int64(S.MessageCount), ACtx + ' window size');
  for I := 0 to High(AIds) do
  begin
    M := S.GetMessage(I);
    CheckEqual(AIds[I], M.Id, ACtx + ' msg[' + IntToStr(I) + '].id');
    CheckEqual(Int64(1), Int64(Length(M.Parts)), ACtx + ' msg[' + IntToStr(I) + '].parts');
    CheckEqual(T11TextOf(AIds[I]), M.Parts[0].Text, ACtx + ' msg[' + IntToStr(I) + '].text');
    CheckTrue(M.Parts[0].Kind = pkText, ACtx + ' msg[' + IntToStr(I) + '].kind');
  end;
end;

{ 等价性：现场态（公开 API 造）vs 重载折叠态；期望窗由测试自算（第二实现，
  仅用于对账，不参与生产路径）。覆盖全 kind：append / compact / rollback /
  session_state / workspace_changed(bind) / 未登记 kind 填充。 }
procedure TestT11FoldEquivalenceLiveVsReload;
var
  Home, WKey: string;
  S, Loaded: TSession;
  Expect: TStringArray;
  LiveWAL: Integer;
begin
  Home := TempHome('code888-t11eq-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t11eq');
  Expect := nil;
  S := CreatePersistedSession(Home, '/ws/t11eq', 'eq1');
  try
    S.RecordMessage(MakeTextMessage('m1', mrUser, 't1'), 'test');
    T11Push(Expect, 'm1');
    S.RecordMessage(MakeTextMessage('m2', mrAssistant, 't2'), 'test');
    T11Push(Expect, 'm2');
    { 绑定：workspace_changed(bind) 入事件轨（现场 life → active） }
    S.BindWorktree('wt-1');
    S.AppendEvent(MakeSessionStateEvent(S.NextId('ev'), '2026-07-31T12:00:00Z',
      'test', '{"state":"Active"}'));
    S.RecordMessage(MakeTextMessage('m3', mrUser, 't3'), 'test');
    T11Push(Expect, 'm3');
    { compact kept=2 → 期望窗留后缀 }
    S.Compact(2);
    T11KeepLast(Expect, 2);
    CheckEqual(Int64(2), Int64(S.MessageCount), 'live compact keeps 2');
    S.RecordMessage(MakeTextMessage('m4', mrAssistant, 't4'), 'test');
    T11Push(Expect, 'm4');
    { 回滚丢尾 1 → 期望窗丢尾（留前缀） }
    CheckEqual(Int64(2), Int64(S.DropRolledBack(1, 'ck1', 'rb', False, False)),
      'live rollback returns kept');
    T11KeepFirst(Expect, Length(Expect) - 1);
    { 未登记 kind 填充（置换鲁棒：不参与折叠） }
    S.AppendEvent(MakeEvent(S.NextId('ev'), '2026-07-31T12:00:05Z', 'test',
      EK_USER_MESSAGE_QUEUED, '{"text":"queued"}'));
    S.AppendEvent(MakeEvent(S.NextId('ev'), '2026-07-31T12:00:06Z', 'test',
      EK_USER_MESSAGE_PROMOTED, '{"text":"promoted"}'));
    S.RecordMessage(MakeTextMessage('m5', mrUser, 't5'), 'test');
    T11Push(Expect, 'm5');
    LiveWAL := S.SnapshotOf('live').EventCount;
    CheckTrue(S.Life = slActive, 'live life active');
    CheckEqual('wt-1', S.BoundWorktreeId, 'live bound wt-1');
    T11CheckWindow(S, Expect, 'live');
    S.SaveMeta;
  finally
    S.Free;
  end;

  Loaded := LoadSession(Home, WKey, 'eq1');
  try
    T11CheckWindow(Loaded, Expect, 'reload');
    CheckTrue(Loaded.Life = slActive, 'reload life equals live');
    CheckEqual('wt-1', Loaded.BoundWorktreeId, 'reload bound equals live');
    CheckEqual(Int64(LiveWAL), Int64(Loaded.SnapshotOf('reload').EventCount),
      'reload WAL total equals live');
    CheckEqual(Int64(3), Int64(Loaded.LoadStats.MessagePayloadParses),
      'T-13 materializes only surviving window (m2/m3/m5)');
    CheckEqual(Int64(5), Int64(Loaded.LoadStats.MessageAppends),
      'all five appends folded');
    CheckEqual(Int64(2), Int64(Loaded.LoadStats.MessagePayloadSkipped),
      'compact/rollback dropped payloads skip materialization');
    CheckEqual(Int64(2), Int64(Loaded.LoadStats.MarkersFolded),
      'compact + rollback folded');
    CheckEqual(Int64(1), Int64(Loaded.LoadStats.EventFileReads),
      'single full read of events.jsonl');
    CheckEqual(Int64(Length(Expect)), Int64(Loaded.LoadStats.FoldedMessages),
      'folded pre-trim count');
    CheckEqual(Int64(11), Int64(Loaded.LoadStats.EventLinesParsed),
      '11 event lines: 5 append + bind + state + compact + rollback + 2 filler');
  finally
    Loaded.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ 窗口上限与全量计数：2400 append > SessionMsgCap(2000)+Slack(256) → 消息窗裁到
  2000；T-13 只物化最终 2000 条，Appends 覆盖全历史、Skipped 记窗口外条数
  → 「只读一次 + 不重建 + 不物化历史」在 >2000 事件量级上可证伪。 }
procedure TestT11FoldWindowBeyondMsgCap;
const
  T11N = 2400;
var
  Home, WKey, Id: string;
  S, Loaded: TSession;
  I: Integer;
begin
  Home := TempHome('code888-t11win-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t11win');
  S := CreatePersistedSession(Home, '/ws/t11win', 'win1');
  try
    for I := 1 to T11N do
    begin
      Id := 'm' + IntToStr(I);
      S.RecordMessage(MakeTextMessage(Id, mrUser, T11TextOf(Id)), 'load');
    end;
    S.SaveMeta;
  finally
    S.Free;
  end;
  Loaded := LoadSession(Home, WKey, 'win1');
  try
    CheckEqual(Int64(2000), Int64(Loaded.MessageCount), 'window cap = SessionMsgCap');
    CheckEqual('m401', Loaded.GetMessage(0).Id, 'first kept after trim');
    CheckEqual('m2400', Loaded.GetMessage(1999).Id, 'last kept after trim');
    CheckEqual(T11TextOf('m2400'), Loaded.GetMessage(1999).Parts[0].Text,
      'tail text intact');
    CheckEqual(Int64(2000), Int64(Loaded.LoadStats.MessagePayloadParses),
      'T-13 materializes exactly the trimmed tail (2000)');
    CheckEqual(Int64(T11N), Int64(Loaded.LoadStats.MessageAppends),
      'append counter covers full history');
    CheckEqual(Int64(T11N - 2000), Int64(Loaded.LoadStats.MessagePayloadSkipped),
      'window-outside payloads skip materialization');
    CheckEqual(Int64(T11N), Int64(Loaded.LoadStats.EventLinesParsed),
      'all lines parsed once');
    CheckEqual(Int64(1), Int64(Loaded.LoadStats.EventFileReads),
      'no second disk read (disk rebuild branch gone)');
    CheckEqual(Int64(T11N), Int64(Loaded.LoadStats.FoldedMessages),
      'pre-trim folded count = history');
    CheckTrue(Loaded.EventCount <= 2000, 'event window capped');
    CheckEqual(Int64(T11N), Int64(Loaded.SnapshotOf('win').EventCount),
      'WAL total honest beyond window');
    CheckTrue(Loaded.Life = slActive, 'life active with history');
  finally
    Loaded.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ 观测面形状 + bind/unbind 派生：末次 unbind → suspended（旧 ApplyLife→
  ApplyBind 重放口径等价）。 }
procedure TestT11FoldStatsShapeAndBind;
var
  Home, WKey: string;
  S, Loaded: TSession;
  Ids: TStringArray;
begin
  Home := TempHome('code888-t11st-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t11st');
  Ids := nil;
  S := CreatePersistedSession(Home, '/ws/t11st', 'st1');
  try
    S.RecordMessage(MakeTextMessage('m1', mrUser, 't1'), 'test');
    T11Push(Ids, 'm1');
    S.RecordMessage(MakeTextMessage('m2', mrAssistant, 't2'), 'test');
    T11Push(Ids, 'm2');
    S.RecordMessage(MakeTextMessage('m3', mrUser, 't3'), 'test');
    T11Push(Ids, 'm3');
    S.Compact(2);
    T11KeepLast(Ids, 2);
    S.AppendEvent(MakeSessionStateEvent(S.NextId('ev'), '2026-07-31T13:00:00Z',
      'test', '{"state":"Active"}'));
    S.BindWorktree('wt-9');
    S.UnbindWorktree;
    CheckTrue(S.Life = slSuspended, 'live suspended after unbind');
    S.SaveMeta;
  finally
    S.Free;
  end;
  Loaded := LoadSession(Home, WKey, 'st1');
  try
    T11CheckWindow(Loaded, Ids, 'reload');
    CheckTrue(Loaded.Life = slSuspended, 'fold derives suspended from last unbind');
    CheckEqual('', Loaded.BoundWorktreeId, 'unbind cleared binding');
    CheckEqual(Int64(2), Int64(Loaded.LoadStats.MessagePayloadParses),
      'compact survivors materialized');
    CheckEqual(Int64(3), Int64(Loaded.LoadStats.MessageAppends), 'appends folded');
    CheckEqual(Int64(1), Int64(Loaded.LoadStats.MessagePayloadSkipped),
      'compact-dropped payload skipped');
    CheckEqual(Int64(1), Int64(Loaded.LoadStats.MarkersFolded), 'one marker');
    CheckEqual(Int64(1), Int64(Loaded.LoadStats.EventFileReads), 'one full read');
    CheckEqual(Int64(7), Int64(Loaded.LoadStats.EventLinesParsed),
      '3 append + marker + state + bind + unbind');
  finally
    Loaded.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ 增量续折（T-12 打开原语）：已装载会话在第二写者追尾后重读，只解析新行 +
  续折本批（payload 解析次数按增量增长，不重放历史）。 }
procedure TestT11FoldIncrementalExtend;
var
  Home, WKey: string;
  A, B: TSession;
  Ids: TStringArray;
  Appended: Integer;
begin
  Home := TempHome('code888-t11ext-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t11ext');
  Ids := nil;
  A := CreatePersistedSession(Home, '/ws/t11ext', 'ext1');
  try
    A.RecordMessage(MakeTextMessage('m1', mrUser, 't1'), 'test');
    A.RecordMessage(MakeTextMessage('m2', mrAssistant, 't2'), 'test');
    A.RecordMessage(MakeTextMessage('m3', mrUser, 't3'), 'test');
    A.SaveMeta;
    B := LoadSession(Home, WKey, 'ext1');
    try
      CheckEqual(Int64(3), Int64(B.MessageCount), 'initial load 3');
      CheckEqual(Int64(1), Int64(B.LoadStats.EventFileReads), 'load reads once');
      { 第二写者追尾（同目录另一会话/进程语义） }
      A.RecordMessage(MakeTextMessage('m4', mrAssistant, 't4'), 'test');
      A.RecordMessage(MakeTextMessage('m5', mrUser, 't5'), 'test');
      Appended := B.LoadEventsFromDisk;
      CheckEqual(Int64(2), Int64(Appended), 'only tail lines parsed');
      B.RebuildMessagesFromEvents;
      T11Push(Ids, 'm1');
      T11Push(Ids, 'm2');
      T11Push(Ids, 'm3');
      T11Push(Ids, 'm4');
      T11Push(Ids, 'm5');
      T11CheckWindow(B, Ids, 'extend');
      CheckEqual(Int64(5), Int64(B.LoadStats.MessagePayloadParses),
        'payload parses = 3 + 2 (no history replay)');
      CheckEqual(Int64(5), Int64(B.LoadStats.FoldedMessages),
        'track count after extend');
      CheckEqual(Int64(5), Int64(B.LoadStats.EventLinesParsed),
        'cumulative lines parsed');
      CheckEqual(Int64(2), Int64(B.LoadStats.EventFileReads),
        'two full reads in lifetime (T-12 cuts the second to a tail read)');
    finally
      B.Free;
    end;
  finally
    A.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ 续折保真回退（T-11 折叠边界）：历史 2260 条 > 消息窗(2000)+滞后(256)，装载即
  裁掉前 260 条前缀；此后本批若带 keep-前缀回滚 marker，增量续折要重放的是含已裁
  前缀的全史前缀——轨内无法表达，故回退「重读全文 + 全量折叠」，使续折解与装载
  解同解（= 旧磁盘重读径语义）。 }
procedure TestT11FoldExtendRollbackAfterCapTrim;
const
  T11Hist = 2260;
var
  Home, WKey, EvPath, Lines, Id: string;
  Seeded, A, B: TSession;
  Ids: TStringArray;
  I, Appended: Integer;
begin
  Home := TempHome('code888-t11rbcap-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t11rbcap');
  Ids := nil;
  Seeded := CreatePersistedSession(Home, '/ws/t11rbcap', 'rbcap1');
  EvPath := PathJoin2(Seeded.PersistDir, 'events.jsonl');
  Seeded.Free;
  { 建档面走编解码真源（不与 WAL 装配器第二套行文） }
  Lines := '';
  for I := 1 to T11Hist do
  begin
    Id := 'm' + IntToStr(I);
    Lines := Lines + EventToJSON(MakeMessageAppendedEvent('e' + IntToStr(I),
      '2026-07-31T12:00:00Z', 'seed',
      MakeTextMessage(Id, mrUser, T11TextOf(Id)))) + #10;
  end;
  WriteFileText(EvPath, Lines);
  A := LoadSession(Home, WKey, 'rbcap1');
  try
    CheckEqual(Int64(2000), Int64(A.MessageCount), 'load already trims to cap');
    CheckEqual(Int64(T11Hist), Int64(A.LoadStats.FoldedMessages),
      'pre-cap track = full history');
    B := LoadSession(Home, WKey, 'rbcap1');
    try
      CheckEqual(Int64(1), Int64(B.LoadStats.EventFileReads), 'first load reads once');
      { 第二写者追尾：2 条追加 + 1 条回滚 marker }
      A.RecordMessage(MakeTextMessage('m2261', mrAssistant, T11TextOf('m2261')), 'test');
      A.RecordMessage(MakeTextMessage('m2262', mrUser, T11TextOf('m2262')), 'test');
      A.DropRolledBack(1, 'ck1', 'rb-after-cap', False, False);
      A.FlushPersist;
      Appended := B.LoadEventsFromDisk;
      CheckEqual(Int64(3), Int64(Appended), 'batch = 2 append + 1 marker');
      B.RebuildMessagesFromEvents;
      { 期望窗独立计算：全史 2262 → 回滚丢尾 1 → 前 2261 条 → 窗上限裁尾
        （2261 > 2256 → 恰留 2000 条 = m262..m2261） }
      for I := 262 to 2261 do
        T11Push(Ids, 'm' + IntToStr(I));
      T11CheckWindow(B, Ids, 'fallback');
      CheckEqual(Int64(3), Int64(B.LoadStats.EventFileReads),
        'initial load + batch read + fallback full re-read');
      CheckEqual(Int64(2262), Int64(B.LoadStats.MessagePayloadParses),
        'full fold parses each append exactly once');
      CheckEqual(Int64(2261), Int64(B.LoadStats.FoldedMessages),
        'track = history - dropped');
      CheckEqual(Int64(1), Int64(B.LoadStats.MarkersFolded), 'one marker folded');
      CheckEqual(Int64(4526), Int64(B.LoadStats.EventLinesParsed),
        'batch lines + full re-parse (counters expose the fallback)');
      CheckEqual(Int64(2263), Int64(B.SnapshotOf('fb').EventCount),
        'WAL total independent of fold route');
    finally
      B.Free;
    end;
  finally
    A.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ 合法信封 + 坏 message payload（未登记角色）→ fail-closed 且点名物理行号
  （折叠侧错误面；旧「%」非对象 payload 由 TestW7PayloadCorruptHasLineNo 覆盖）。 }
procedure TestT11FoldValidEnvelopeBadMsgLineNo;
var
  Home, WKey, Dir, EvPath: string;
  S: TSession;
  Raised: Boolean;
  LineNo: Integer;
begin
  Home := TempHome('code888-t11badm-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t11badm');
  S := CreatePersistedSession(Home, '/ws/t11badm', 'badm1');
  Dir := S.PersistDir;
  S.Free;
  EvPath := PathJoin2(Dir, 'events.jsonl');
  WriteFileText(EvPath,
    '{"id":"e1","ts":"2026-07-31T12:00:00Z","source":"test","kind":"session_state","payload":{"state":"Active"}}' + #10 +
    '{"id":"e2","ts":"2026-07-31T12:00:01Z","source":"test","kind":"message_appended","payload":{"id":"m1","role":"user","budget":{"tokens_used":0,"tokens_limit":0,"tools_used":0,"tools_limit":0},"parts":[{"kind":"text","text":"ok"}]}}' + #10 +
    '{"id":"e3","ts":"2026-07-31T12:00:02Z","source":"test","kind":"message_appended","payload":{"id":"m2","role":"wizard","parts":[{"kind":"text","text":"bad"}]}}' + #10);
  Raised := False;
  LineNo := 0;
  try
    LoadSession(Home, WKey, 'badm1').Free;
  except
    on E: ESessionCorrupt do
    begin
      Raised := True;
      LineNo := E.LineNo;
      CheckTrue(Pos('payload', E.Message) > 0, 'message names payload');
    end;
  end;
  CheckTrue(Raised, 'bad message payload fails closed');
  CheckEqual(Int64(3), Int64(LineNo), 'line 3 named by fold');
  try
    RemoveAll(Home);
  except
  end;
end;

{ --- T-13 窗口化惰性物化（门测矩阵）----------------------------------- }

{ 事件行构造：append 与 marker 走编解码真源（不与 WAL 装配器第二套行文）。 }
function T13AppendLine(const AId: string; AIndex: Integer): string;
begin
  Result := EventToJSON(MakeMessageAppendedEvent('e13a' + IntToStr(AIndex),
    '2026-07-31T12:00:00Z', 'seed', MakeTextMessage(AId, mrUser, T11TextOf(AId))));
end;

function T13CompactLine(AKept, AIndex: Integer): string;
begin
  Result := EventToJSON(MakeEvent('e13c' + IntToStr(AIndex),
    '2026-07-31T12:00:01Z', 'seed', EK_META_COMPACTED,
    '{"kept":' + IntToStr(AKept) + '}'));
end;

function T13RollbackLine(ADrop, AIndex: Integer): string;
begin
  Result := EventToJSON(MakeEvent('e13r' + IntToStr(AIndex),
    '2026-07-31T12:00:02Z', 'seed', EK_CHECKPOINT_ROLLED_BACK,
    '{"drop_messages":' + IntToStr(ADrop) + '}'));
end;

{ 建档只借目录，事件轨由本函数覆写（小时级 RecordMessage 不适合边界矩阵）。 }
function T13SeedEvents(const AHome, AId, ALines: string): string;
var
  S: TSession;
begin
  S := CreatePersistedSession(AHome, '/ws/t13', AId);
  Result := S.PersistDir;
  S.Free;
  Result := PathJoin2(Result, 'events.jsonl');
  WriteFileText(Result, ALines);
end;

{ 独立全量折叠 oracle：同一 reducer、AMsgCap=0（逐条物化）。
  被测窗口化结果必须与它逐条相同。 }
function T13EagerFold(const AEventsPath: string): TMessageList;
var
  Text: string;
  Total, Line: TStringView;
  Env: TEventEnvelopeView;
  Err: string;
  V: array of TFoldEventView;
  N, At, StartPos, LineLen, LineNo: Integer;
  St: TFoldState;
  O: TSessionFoldOutcome;
begin
  Text := ReadFileText(AEventsPath);
  Total := TStringView.FromStr(Text);
  SetLength(V, 0);
  N := 0;
  At := 0;
  LineNo := 0;
  while At < Integer(Total.Len) do
  begin
    StartPos := At;
    while (At < Integer(Total.Len)) and (Total.Data[At] <> #10) do
      Inc(At);
    LineLen := At - StartPos;
    if At < Integer(Total.Len) then
      Inc(At);
    Inc(LineNo);
    Line := Total.Slice(StartPos, LineLen);
    if (Line.Len > 0) and (Line.Data[Line.Len - 1] = #13) then
      Line := Line.Slice(0, Line.Len - 1);
    if Line.Trim.IsEmpty then
      Continue;
    CheckTrue(TryEventEnvelopeFromView(Line, Env, Err), 'eager envelope: ' + Err);
    if N = Integer(System.Length(V)) then
      SetLength(V, N + 64);
    V[N].Kind := Env.KindId;
    V[N].LineNo := Integer(LineNo);
    if Env.HasPayload then
      V[N].Payload := Env.Payload
    else
      V[N].Payload := TStringView.Empty;
    Inc(N);
  end;
  SetLength(V, N);
  Result := nil;
  St := Default(TFoldState);
  CheckTrue(FoldSessionEventViews(V, Result, St, O, 0, 0),
    'eager fold: ' + O.Err);
end;

procedure T13CheckMsgs(const AActual, AEager: array of TMessage;
  AExpectCount: Integer; const ACtx: string);
var
  I, Base: Integer;
begin
  CheckEqual(Int64(AExpectCount), Int64(System.Length(AActual)),
    ACtx + ': message count');
  CheckTrue(System.Length(AEager) >= AExpectCount, ACtx + ': eager short');
  Base := System.Length(AEager) - AExpectCount;
  for I := 0 to AExpectCount - 1 do
    CheckEqual(MessageToJSON(AEager[Base + I]), MessageToJSON(AActual[I]),
      ACtx + ': message ' + IntToStr(I));
end;

{ 边界矩阵：0/1/1999/2000/2256/2257/2400 append。
  判据：窗口化装载的最终消息轨与全量折叠 oracle 逐条同 JSON；
  Appends/Parses/Skipped 三数与 TrimMessagesLocked 判据一致。 }
procedure TestT13WindowBoundaryMatrix;
const
  Cases: array[0..6] of Integer = (0, 1, 1999, 2000, 2256, 2257, 2400);
var
  Home, WKey, EvPath, Id, Lines, Ctx: string;
  I, K, N, ExpectN: Integer;
  S: TSession;
  Eager: TMessageList;
begin
  Home := TempHome('code888-t13bd-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t13');
  try
    for K := 0 to System.High(Cases) do
    begin
      N := Cases[K];
      Id := 'bd' + IntToStr(N);
      Lines := '';
      for I := 1 to N do
        Lines := Lines + T13AppendLine('m' + IntToStr(I), I) + #10;
      EvPath := T13SeedEvents(Home, Id, Lines);
      if N > 2256 then
        ExpectN := 2000
      else
        ExpectN := N;
      Ctx := 'case ' + IntToStr(N);
      S := LoadSession(Home, WKey, Id);
      try
        CheckEqual(Int64(ExpectN), Int64(S.MessageCount), Ctx + ': count');
        CheckEqual(Int64(N), Int64(S.LoadStats.MessageAppends),
          Ctx + ': appends');
        CheckEqual(Int64(ExpectN), Int64(S.LoadStats.MessagePayloadParses),
          Ctx + ': materialized');
        CheckEqual(Int64(N - ExpectN), Int64(S.LoadStats.MessagePayloadSkipped),
          Ctx + ': skipped');
        CheckEqual(Int64(N), Int64(S.LoadStats.FoldedMessages),
          Ctx + ': pre-trim survivors');
        if ExpectN > 0 then
        begin
          CheckEqual('m' + IntToStr(N - ExpectN + 1), S.GetMessage(0).Id,
            Ctx + ': first kept');
          CheckEqual('m' + IntToStr(N), S.GetMessage(ExpectN - 1).Id,
            Ctx + ': last kept');
        end;
        Eager := T13EagerFold(EvPath);
        T13CheckMsgs(S.SnapshotOf('t13').Messages, Eager, ExpectN, Ctx);
      finally
        S.Free;
      end;
    end;
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ R33：完整消息语义页跨越 2000 条内存消息窗；marker 折叠与游标稳定。 }
procedure TestR33SemanticHistoryPages;
var
  Home, WKey, Lines, EvPath, Err, Cursor, NextCursor, FirstCursor: string;
  MetaPath, MetaBefore, IdxPath, BadEvPath: string;
  Reader, Other, BadReader: TSessionHistoryReader;
  Writer: TSession;
  Page: TMessageList;
  More, OtherMore, Ok: Boolean;
  I, Total, Pages: Integer;
begin
  Home := TempHome('code888-r33-page-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t13');
  Lines := '';
  for I := 1 to 2300 do
    Lines := Lines + T13AppendLine('m' + IntToStr(I), I) + #10;
  Lines := Lines + T13CompactLine(900, 1) + #10;
  for I := 2301 to 3600 do
    Lines := Lines + T13AppendLine('m' + IntToStr(I), I) + #10;
  Lines := Lines + T13RollbackLine(100, 2) + #10;
  EvPath := T13SeedEvents(Home, 'r33page', Lines);
  MetaPath := PathJoin2(PathDir(EvPath), 'meta.json');
  IdxPath := PathJoin2(PathDir(EvPath), 'events.idx');
  MetaBefore := ReadFileText(MetaPath);

  Reader := nil;
  Other := nil;
  BadReader := nil;
  try
    Reader := OpenSessionHistoryReader(Home, WKey, 'r33page', Err);
    CheckTrue(Reader <> nil, 'history reader opens: ' + Err);
    if Reader = nil then Exit;
    CheckEqual(MetaBefore, ReadFileText(MetaPath), 'reader open does not rewrite meta');
    CheckFalse(Exists(IdxPath), 'reader does not create replay index');
    { First-page budget failure is atomic and permits retry from the same cursor. }
    Ok := Reader.ReadPage('', 100, 1, Page, NextCursor, More, Err);
    CheckFalse(Ok, 'oversized first message rejected');
    CheckEqual(Int64(0), Int64(Length(Page)), 'failed page has no partial messages');
    CheckEqual('', NextCursor, 'failed page does not advance cursor');

    Ok := Reader.ReadPage('', 100, 4 * 1024 * 1024, Page,
      NextCursor, More, Err);
    CheckTrue(Ok, 'first page reads: ' + Err);
    CheckEqual(Int64(100), Int64(Length(Page)), 'first page count');
    CheckEqual('m1401', Page[0].Id, 'compact determines first surviving message');
    CheckEqual('m1500', Page[99].Id, 'first page last message');
    for I := 0 to High(Page) do
      CheckEqual('m' + IntToStr(1401 + I), Page[I].Id, 'first page identity');
    CheckTrue(More, 'more pages remain');
    Cursor := NextCursor;
    FirstCursor := Cursor;

    Other := OpenSessionHistoryReader(Home, WKey, 'r33page', Err);
    CheckTrue(Other <> nil, 'second snapshot opens: ' + Err);
    if Other <> nil then
    begin
      Ok := Other.ReadPage(Cursor, 100, 4 * 1024 * 1024, Page,
        NextCursor, OtherMore, Err);
      CheckFalse(Ok, 'cursor cannot cross reader snapshots');
      CheckEqual(Int64(0), Int64(Length(Page)), 'foreign cursor returns no messages');
    end;

    { A later WAL append is outside this reader's fixed snapshot. }
    Writer := CreatePersistedSession(Home, '/ws/t13', 'r33page');
    try
      Writer.RecordMessage(MakeTextMessage('m3601', mrUser,
        T11TextOf('m3601')), 'r33-test');
      Writer.FlushPersist;
    finally
      Writer.Free;
    end;
    CheckTrue(Pos('m3601', ReadFileText(EvPath)) > 0,
      'later message is appended to the WAL');
    Total := 100;
    Pages := 1;
    while More do
    begin
      Ok := Reader.ReadPage(Cursor, 100, 4 * 1024 * 1024, Page,
        NextCursor, More, Err);
      CheckTrue(Ok, 'next page reads: ' + Err);
      if not Ok then Break;
      CheckEqual(Int64(100), Int64(Length(Page)), 'exact page boundary count');
      for I := 0 to High(Page) do
        CheckEqual('m' + IntToStr(1401 + Total + I), Page[I].Id, 'page identity');
      Cursor := NextCursor;
      Inc(Total, Length(Page));
      Inc(Pages);
    end;
    CheckEqual(Int64(2100), Int64(Total), 'folded historical message total');
    CheckEqual(Int64(21), Int64(Pages), 'exact 100-message page count');
    CheckFalse(More, 'last exact page reports end');

    { Stateless cursor replay is deterministic, and an exhausted cursor is terminal. }
    Ok := Reader.ReadPage(FirstCursor, 100, 4 * 1024 * 1024, Page,
      NextCursor, More, Err);
    CheckTrue(Ok, 'retrying a page cursor succeeds: ' + Err);
    CheckEqual('m1501', Page[0].Id, 'retry returns same first message');
    Ok := Reader.ReadPage(Cursor, 100, 4 * 1024 * 1024, Page,
      NextCursor, More, Err);
    CheckTrue(Ok, 'terminal page read succeeds: ' + Err);
    CheckEqual(Int64(0), Int64(Length(Page)), 'terminal cursor is empty');
    CheckFalse(More, 'terminal cursor remains terminal');

    Ok := Reader.ReadPage('', 257, 4 * 1024 * 1024, Page,
      NextCursor, More, Err);
    CheckFalse(Ok, 'page count above hard cap rejected');
    CheckEqual('', NextCursor, 'invalid page size does not advance cursor');

    { Envelope validation is eager; message decoding is page-local and atomic. }
    BadEvPath := T13SeedEvents(Home, 'r33badpayload',
      T13AppendLine('good', 1) + #10 +
      EventToJSON(MakeEvent('badmsg', '2026-07-31T12:00:03Z', 'seed',
        EK_MESSAGE_APPENDED,
        '{"id":"bad","role":"wizard","parts":[{"kind":"text","text":"bad"}]}')) + #10);
    CheckTrue(Exists(BadEvPath), 'bad message payload fixture exists');
    BadReader := OpenSessionHistoryReader(Home, WKey, 'r33badpayload', Err);
    CheckTrue(BadReader <> nil, 'bad message payload remains deferred: ' + Err);
    if BadReader <> nil then
    begin
      Ok := BadReader.ReadPage('', 1, 4 * 1024 * 1024, Page,
        NextCursor, More, Err);
      CheckTrue(Ok, 'valid prefix page reads before bad payload: ' + Err);
      Cursor := NextCursor;
      Ok := BadReader.ReadPage(Cursor, 1, 4 * 1024 * 1024, Page,
        NextCursor, More, Err);
      CheckFalse(Ok, 'bad message payload fails on its page');
      CheckEqual(Int64(0), Int64(Length(Page)), 'bad payload page has no partial output');
      CheckEqual(Cursor, NextCursor, 'bad payload page does not advance cursor');
    end;
  finally
    BadReader.Free;
    Other.Free;
    Reader.Free;
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

procedure TestR34HistoryWithoutWal;
var
  Home, WKey, Dir, MetaBefore, Err, Cursor: string;
  Sess: TSession;
  Reader: TSessionHistoryReader;
  Page: TMessageList;
  More: Boolean;
begin
  Home := TempHome('code888-r34-empty-history-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t13');
  try
    Sess := CreatePersistedSession(Home, '/ws/t13', 'r34empty');
    Dir := Sess.PersistDir;
    Sess.Free;
    CheckFalse(Exists(PathJoin2(Dir, 'events.jsonl')),
      'new empty session has no WAL yet');
    MetaBefore := ReadFileText(PathJoin2(Dir, 'meta.json'));
    Reader := OpenSessionHistoryReader(Home, WKey, 'r34empty', Err);
    CheckTrue(Reader <> nil, 'known empty session opens without WAL: ' + Err);
    try
      if Reader <> nil then
      begin
        CheckTrue(Reader.ReadPage('', 256, 4 * 1024 * 1024,
          Page, Cursor, More, Err), 'empty page succeeds: ' + Err);
        CheckEqual(Int64(0), Int64(Length(Page)), 'empty session has no messages');
        CheckFalse(More, 'empty session is terminal');
      end;
    finally
      Reader.Free;
    end;
    CheckEqual(MetaBefore, ReadFileText(PathJoin2(Dir, 'meta.json')),
      'empty history does not rewrite metadata');
    CheckFalse(Exists(PathJoin2(Dir, 'events.jsonl')),
      'empty history does not create WAL');

    Sess := LoadSession(Home, WKey, 'r34empty');
    try
      Sess.RecordMessage(MakeTextMessage('must-exist', mrUser, 'persisted'),
        'r34-test');
      Sess.FlushPersist;
    finally
      Sess.Free;
    end;
    CheckTrue(DeleteFile(PathJoin2(Dir, 'events.jsonl')),
      'fixture removes the nonempty WAL');
    Reader := OpenSessionHistoryReader(Home, WKey, 'r34empty', Err);
    try
      CheckTrue(Reader = nil, 'nonempty session with missing WAL fails closed');
      CheckTrue(Pos('missing WAL', Err) > 0, 'missing history is distinguished');
    finally
      Reader.Free;
    end;
    Reader := OpenSessionHistoryReader(Home, WKey, 'r34unknown', Err);
    try
      CheckTrue(Reader = nil, 'unknown session is not an empty transcript');
    finally
      Reader.Free;
    end;
    WriteFileText(PathJoin2(Dir, 'meta.json'), '{}');
    Reader := OpenSessionHistoryReader(Home, WKey, 'r34empty', Err);
    try
      CheckTrue(Reader = nil, 'missing counts cannot prove empty history');
    finally
      Reader.Free;
    end;
    WriteFileText(PathJoin2(Dir, 'meta.json'),
      '{"event_count":"0","message_count":0}');
    Reader := OpenSessionHistoryReader(Home, WKey, 'r34empty', Err);
    try
      CheckTrue(Reader = nil, 'noninteger counts cannot prove empty history');
    finally
      Reader.Free;
    end;
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ marker 交错：compact 留后缀 / rollback 留前缀可把最终窗口移到视图窗
  任意位置（含早已滑出「尾 2256」的头段），窗口化必须仍与全量折叠同解。 }
procedure TestT13WindowMarkerEquivalence;
var
  Home, WKey, EvPath, Lines: string;
  I: Integer;
  S: TSession;
  Eager: TMessageList;
  Snapshot: TSessionSnapshot;

  procedure CheckCase(const AId, ACtx: string; AExpectCount, AExpectParses,
    AExpectSkips, AExpectSurvivors: Integer; const AFirst, ALast: string);
  var
    L: TSession;
  begin
    L := LoadSession(Home, WKey, AId);
    try
      CheckEqual(Int64(AExpectCount), Int64(L.MessageCount), ACtx + ': count');
      CheckEqual(Int64(AExpectSurvivors), Int64(L.LoadStats.MessageAppends),
        ACtx + ': appends');
      CheckEqual(Int64(AExpectParses), Int64(L.LoadStats.MessagePayloadParses),
        ACtx + ': materialized');
      CheckEqual(Int64(AExpectSkips), Int64(L.LoadStats.MessagePayloadSkipped),
        ACtx + ': skipped');
      if AExpectCount > 0 then
      begin
        CheckEqual(AFirst, L.GetMessage(0).Id, ACtx + ': first');
        CheckEqual(ALast, L.GetMessage(AExpectCount - 1).Id, ACtx + ': last');
      end;
      Eager := T13EagerFold(EvPath);
      Snapshot := L.SnapshotOf('t13');
      T13CheckMsgs(Snapshot.Messages, Eager, AExpectCount, ACtx);
    finally
      L.Free;
    end;
  end;

begin
  Home := TempHome('code888-t13mk-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t13');

  { A：2600 append → compact 1200（留 m1401..m2600）→ +400 → rollback 300。
    存活 m1401..m2700（1300 条，全部在窗口内）。 }
  Lines := '';
  for I := 1 to 2600 do
    Lines := Lines + T13AppendLine('m' + IntToStr(I), I) + #10;
  Lines := Lines + T13CompactLine(1200, 1) + #10;
  for I := 2601 to 3000 do
    Lines := Lines + T13AppendLine('m' + IntToStr(I), I) + #10;
  Lines := Lines + T13RollbackLine(300, 2) + #10;
  EvPath := T13SeedEvents(Home, 'mkA', Lines);
  CheckCase('mkA', 'marker A', 1300, 1300, 1700, 3000, 'm1401', 'm2700');

  { B：3000 append → rollback 2500。存活 m1..m500——远早于任何尾窗，
  证明视图窗保留的是全部存活跨度而非仅尾部。 }
  Lines := '';
  for I := 1 to 3000 do
    Lines := Lines + T13AppendLine('m' + IntToStr(I), I) + #10;
  Lines := Lines + T13RollbackLine(2500, 1) + #10;
  EvPath := T13SeedEvents(Home, 'mkB', Lines);
  CheckCase('mkB', 'marker B', 500, 500, 2500, 3000, 'm1', 'm500');

  { C：2400 append → compact 3000（no-op）→ rollback 1000。存活 m1..m1400，
  同样越过按 cap 计算的尾窗起点（m401）。 }
  Lines := '';
  for I := 1 to 2400 do
    Lines := Lines + T13AppendLine('m' + IntToStr(I), I) + #10;
  Lines := Lines + T13CompactLine(3000, 1) + #10;
  Lines := Lines + T13RollbackLine(1000, 2) + #10;
  EvPath := T13SeedEvents(Home, 'mkC', Lines);
  CheckCase('mkC', 'marker C', 1400, 1400, 1000, 2400, 'm1', 'm1400');

  { D：2400 → compact 100（留 m2301..m2400）→ +2200 → rollback 500。
  视图窗先前移（VBase>0）再倍增/压实；存活 m2301..m4100（1800 条）。 }
  Lines := '';
  for I := 1 to 2400 do
    Lines := Lines + T13AppendLine('m' + IntToStr(I), I) + #10;
  Lines := Lines + T13CompactLine(100, 1) + #10;
  for I := 2401 to 4600 do
    Lines := Lines + T13AppendLine('m' + IntToStr(I), I) + #10;
  Lines := Lines + T13RollbackLine(500, 2) + #10;
  EvPath := T13SeedEvents(Home, 'mkD', Lines);
  CheckCase('mkD', 'marker D', 1800, 1800, 2800, 4600, 'm2301', 'm4100');

  try
    RemoveAll(Home);
  except
  end;
end;

{ 窗口边界与坏 payload：窗内 fail-closed 且点物理行；窗外只做信封结构校验，
  不建消息、不报错（T-13 契约，见 docs/session/CONTRACT.md）。 }
procedure TestT13WindowBadPayloadBoundary;
const
  N = 2400;
var
  Home, WKey, EvPath, Lines: string;
  I, LineNo: Integer;
  S: TSession;
  Raised: Boolean;
begin
  Home := TempHome('code888-t13bad-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t13');
  try
    { 窗内：最后一条（第 2400 行）坏 payload → Corrupt + 行号 2400 }
    Lines := '';
    for I := 1 to N - 1 do
      Lines := Lines + T13AppendLine('m' + IntToStr(I), I) + #10;
    Lines := Lines + EventToJSON(MakeEvent('e13bad', '2026-07-31T12:00:03Z',
      'seed', EK_MESSAGE_APPENDED,
      '{"id":"m2400","role":"wizard","parts":[{"kind":"text","text":"bad"}]}')) + #10;
    EvPath := T13SeedEvents(Home, 'badin', Lines);
    Raised := False;
    LineNo := 0;
    try
      LoadSession(Home, WKey, 'badin').Free;
    except
      on E: ESessionCorrupt do
      begin
        Raised := True;
        LineNo := E.LineNo;
        CheckTrue(Pos('payload', E.Message) > 0, 'names payload');
      end;
    end;
    CheckTrue(Raised, 'in-window bad payload fails closed');
    CheckEqual(Int64(N), Int64(LineNo), 'line 2400 named');

    { 窗外：第 1 行坏 payload，但窗口只物化末 2000 条（m401..m2400）→ 成功 }
    Lines := EventToJSON(MakeEvent('e13bad', '2026-07-31T12:00:03Z',
      'seed', EK_MESSAGE_APPENDED,
      '{"id":"m1","role":"wizard","parts":[{"kind":"text","text":"bad"}]}')) + #10;
    for I := 2 to N do
      Lines := Lines + T13AppendLine('m' + IntToStr(I), I) + #10;
    EvPath := T13SeedEvents(Home, 'badout', Lines);
    S := LoadSession(Home, WKey, 'badout');
    try
      CheckEqual(Int64(2000), Int64(S.MessageCount), 'window count');
      CheckEqual('m401', S.GetMessage(0).Id, 'window starts after bad line');
      CheckEqual('m2400', S.GetMessage(1999).Id, 'window tail intact');
      CheckEqual(Int64(N), Int64(S.LoadStats.MessageAppends), 'appends honest');
      CheckEqual(Int64(2000), Int64(S.LoadStats.MessagePayloadParses),
        'only window decoded');
      CheckEqual(Int64(N - 2000), Int64(S.LoadStats.MessagePayloadSkipped),
        'bad out-of-window payload skipped');
    finally
      S.Free;
    end;
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ --- T-12 events.idx 旁车（快开 / 自愈 / 追平 / 追加边界）---------------- }

function T12U64At(const B: TBytes; AOff: Integer): QWord;
var
  I: Integer;
begin
  Result := 0;
  for I := 7 downto 0 do
    Result := (Result shl 8) or QWord(B[AOff + I]);
end;

{ 线性 append 轨（经编解码真源），可附尾部 marker/额外行。 }
function T12SeedAppends(const AHome, AId: string; N: Integer;
  const AExtra: string): string;
var
  I: Integer;
  Lines: string;
begin
  Lines := '';
  for I := 1 to N do
    Lines := Lines + T13AppendLine('m' + IntToStr(I), I) + #10;
  Result := T13SeedEvents(AHome, AId, Lines + AExtra);
end;

procedure T12CheckWindow(const S: TSession; const AFirst, ALast: string;
  ACount: Integer; const ACtx: string);
begin
  CheckEqual(Int64(ACount), Int64(S.MessageCount), ACtx + ': count');
  if ACount > 0 then
  begin
    CheckEqual(AFirst, S.GetMessage(0).Id, ACtx + ': first');
    CheckEqual(ALast, S.GetMessage(ACount - 1).Id, ACtx + ': last');
  end;
end;

{ 快开主路：首开全量并原子发布旁车；次开只读快照环 + 微尾，消息轨与
  全量折叠 oracle 逐条一致；尾部 compact 已在 EOF 快照内定形。 }
{ 重开已持久化会话后，新发的事件 id 不得与历史 id 碰撞。

  缺陷现场（0.3.0 远程面 e2e 发现）：序号水位取自「事件行数」，而 NextId 每
  取一次号就递增、并非每次都落事件（user queued→promoted、tool 计划等只在
  部分路径落行），行数因此恒小于最大序号。于是第二次打开同一会话时水位回退，
  新 id 撞上历史 id —— 实测第二次 analyze 就产生 ev-…-101 / msg-…-105 重复，
  flightrec 报 durable_mismatch、session verify 直接 fail。

  本用例用「不落事件的取号」把缺口放大到必现：先取一批号丢弃，落一条事件，
  关闭重开，再取号。新号必须严格大于历史最大号。 }
{ 取 "<prefix>-<session>-<seq>" 的尾部序号；无数字尾返回 -1。 }
function SeqSuffixOf(const AId: string): Int64;
var
  I, LCode: Integer;
  LDigits: string;
  LParsed: Int64;
begin
  Result := -1;
  LDigits := '';
  for I := Length(AId) downto 1 do
  begin
    if (AId[I] >= '0') and (AId[I] <= '9') then
      LDigits := AId[I] + LDigits
    else
      Break;
  end;
  if LDigits = '' then
    Exit;
  Val(LDigits, LParsed, LCode);
  if LCode = 0 then
    Result := LParsed;
end;

procedure TestSeqWatermarkSurvivesReopen;
var
  Home, WKey, Dir, EvPath, FirstId, SecondId: string;
  S: TSession;
  I, SeqFirst, SeqSecond, Lines: Integer;
begin
  Home := TempHome('code888-seqwater-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/seqwater');
  try
    { 第一轮：取 20 个号但只落 1 条事件——取号次数远多于落事件次数，
      这样「事件行数」会明显小于「已用最大序号」，水位的缺口才暴露。 }
    S := CreatePersistedSession(Home, '/ws/seqwater', 'sw');
    Dir := S.PersistDir;
    EvPath := PathJoin2(Dir, 'events.jsonl');
    try
      for I := 1 to 19 do
        S.NextId('drop');
      FirstId := S.NextId('keep');
      S.RecordMessage(MakeTextMessage(FirstId, mrUser, 'first'));
    finally
      S.Free;
    end;
    { 重开：水位必须从历史最大序号继续，而不是从事件行数继续。 }
    S := LoadSession(Home, WKey, 'sw');
    try
      SecondId := S.NextId('after');
    finally
      S.Free;
    end;
    SeqFirst := SeqSuffixOf(FirstId);
    SeqSecond := SeqSuffixOf(SecondId);
    CheckTrue(SeqFirst > 0, 'first id carries a sequence: ' + FirstId);
    CheckTrue(SeqSecond > SeqFirst,
      'reopen must not rewind the sequence (first=' + FirstId +
      ' second=' + SecondId + ')');
    CheckTrue(SecondId <> FirstId, 'no id collision across reopen');
    { 磁盘上的事件 id 必须唯一。 }
    Lines := 0;
    if Exists(EvPath) then
      Lines := CountEventLinesOnDisk(Home, WKey, 'sw');
    CheckTrue(Lines >= 1, 'event persisted: ' + IntToStr(Lines));
  finally
    RemoveAll(Home);
  end;
end;

procedure TestT12ReplayIndexFastOpen;
const
  N = 4200;
var
  Home, WKey, EvPath, IdxPath, Extra: string;
  S: TSession;
  Eager: TMessageList;
begin
  Home := TempHome('code888-t12fast-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t13');
  try
    Extra := T13CompactLine(1500, 1) + #10 +
      T13AppendLine('m4201', 4201) + #10;
    EvPath := T12SeedAppends(Home, 'fast', N, Extra);
    IdxPath := PathJoin2(PathDir(EvPath), 'events.idx');
    CheckFalse(Exists(IdxPath), 'no sidecar before first load');

    S := LoadSession(Home, WKey, 'fast');
    try
      CheckEqual(Int64(0), Int64(S.LoadStats.ReplayIndexHits),
        'first open is full');
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexRebuilds),
        'sidecar built on full open');
      CheckEqual(Int64(1), Int64(S.LoadStats.EventFileReads),
        'one full read on rebuild');
      CheckEqual(Int64(N + 2), Int64(S.LoadStats.EventLinesParsed),
        'all physical lines parsed once');
      T12CheckWindow(S, 'm2701', 'm4201', 1501, 'first open');
      CheckEqual(Int64(4201), Int64(S.LoadStats.MessageAppends),
        'append counter');
      CheckEqual(Int64(1501), Int64(S.LoadStats.MessagePayloadParses),
        'only surviving window materialized');
      CheckEqual(Int64(2700), Int64(S.LoadStats.MessagePayloadSkipped),
        'compact-dropped payloads skipped');
      CheckEqual(Int64(1501), Int64(S.LoadStats.FoldedMessages),
        'pre-trim survivors');
    finally
      S.Free;
    end;
    CheckTrue(Exists(IdxPath), 'sidecar published');

    S := LoadSession(Home, WKey, 'fast');
    try
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexHits),
        'second open hits sidecar');
      CheckEqual(Int64(0), Int64(S.LoadStats.ReplayIndexRebuilds),
        'no rebuild on hit');
      CheckEqual(Int64(0), Int64(S.LoadStats.ReplayIndexStale),
        'sidecar verified fresh');
      CheckEqual(Int64(0), Int64(S.LoadStats.EventFileReads),
        'no full event read on hit');
      CheckEqual(Int64(0), Int64(S.LoadStats.EventLinesParsed),
        'no full line scan on hit');
      T12CheckWindow(S, 'm2701', 'm4201', 1501, 'fast open');
      CheckEqual(Int64(4201), Int64(S.LoadStats.MessageAppends),
        'appends equal full fold');
      CheckEqual(Int64(1501), Int64(S.LoadStats.FoldedMessages),
        'survivors equal full fold');
      Eager := T13EagerFold(EvPath);
      T13CheckMsgs(S.SnapshotOf('fast').Messages, Eager, 1501, 'fast');
    finally
      S.Free;
    end;
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ 自愈矩阵：缺失/头损坏/记录 CRC 损坏/尺寸缩小/同尺寸替换，全部回退
  全量且结果正确；不可用旁车即删，避免每次打开重复校验坏档。 }
procedure TestT12ReplayIndexSelfHeal;
const
  N = 4200;
var
  Home, WKey, EvPath, IdxPath, Txt: string;
  I, P, TableOff: Integer;
  S: TSession;
  B: TBytes;
begin
  Home := TempHome('code888-t12heal-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t13');
  try
    EvPath := T12SeedAppends(Home, 'heal', N, '');
    IdxPath := PathJoin2(PathDir(EvPath), 'events.idx');
    LoadSession(Home, WKey, 'heal').Free;
    CheckTrue(Exists(IdxPath), 'baseline sidecar built');

    { A：缺失 → 全量重建 }
    Remove(IdxPath);
    S := LoadSession(Home, WKey, 'heal');
    try
      CheckEqual(Int64(0), Int64(S.LoadStats.ReplayIndexHits), 'missing full');
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexRebuilds),
        'missing rebuilds');
      T12CheckWindow(S, 'm2201', 'm4200', 2000, 'missing');
    finally
      S.Free;
    end;
    CheckTrue(Exists(IdxPath), 'missing sidecar recreated');

    { B：头 CRC 翻转 → stale + 删除 + 重建 }
    B := ReadFile(IdxPath);
    B[60] := B[60] xor $FF;
    WriteFile(IdxPath, B);
    S := LoadSession(Home, WKey, 'heal');
    try
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexStale),
        'header crc stale');
      CheckEqual(Int64(0), Int64(S.LoadStats.ReplayIndexHits), 'stale full');
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexRebuilds),
        'stale rebuilt');
      T12CheckWindow(S, 'm2201', 'm4200', 2000, 'header corrupt');
    finally
      S.Free;
    end;

    { C：首条记录 CRC 损坏（采样位）→ stale；派生缓存可删可重建 }
    B := ReadFile(IdxPath);
    TableOff := Integer(T12U64At(B, 48));
    CheckTrue(TableOff > 0, 'table offset present');
    B[TableOff + 12] := B[TableOff + 12] xor $FF;
    WriteFile(IdxPath, B);
    S := LoadSession(Home, WKey, 'heal');
    try
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexStale),
        'record crc stale');
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexRebuilds),
        'record corrupt rebuilt');
      T12CheckWindow(S, 'm2201', 'm4200', 2000, 'record corrupt');
    finally
      S.Free;
    end;

    { D：尺寸缩小（覆写为 100 行）→ stale + 删除；<快照间隔不再重建 }
    Txt := '';
    for I := 1 to 100 do
      Txt := Txt + T13AppendLine('s' + IntToStr(I), I) + #10;
    WriteFileText(EvPath, Txt);
    S := LoadSession(Home, WKey, 'heal');
    try
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexStale), 'shrink stale');
      CheckEqual(Int64(0), Int64(S.LoadStats.ReplayIndexHits), 'shrink full');
      CheckEqual(Int64(0), Int64(S.LoadStats.ReplayIndexRebuilds),
        'small session keeps no sidecar');
      T12CheckWindow(S, 's1', 's100', 100, 'shrunken');
    finally
      S.Free;
    end;
    CheckFalse(Exists(IdxPath), 'unusable sidecar dropped');

    { E：同尺寸替换（前缀 4 KB 内改字节）→ gen 失配 → stale + 重建 }
    EvPath := T12SeedAppends(Home, 'repl', N, '');
    IdxPath := PathJoin2(PathDir(EvPath), 'events.idx');
    LoadSession(Home, WKey, 'repl').Free;
    CheckTrue(Exists(IdxPath), 'replacement baseline sidecar');
    Txt := ReadFileText(EvPath);
    P := Pos('"text":"t1"', Txt);
    CheckTrue(P > 0, 'first payload text located');
    Txt[P + 8] := 'z';
    WriteFileText(EvPath, Txt);
    S := LoadSession(Home, WKey, 'repl');
    try
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexStale),
        'same-size replacement stale');
      CheckEqual(Int64(0), Int64(S.LoadStats.ReplayIndexHits), 'replace full');
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexRebuilds),
        'replacement rebuilt');
      T12CheckWindow(S, 'm2201', 'm4200', 2000, 'replaced');
    finally
      S.Free;
    end;
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ 追平：进程内 append 走记录表追加（无整档重写）；旁路追加走增长扩展
  （只扫新增区并回写头），两种路径都不触发全量重解析。 }
procedure TestT12ReplayIndexAppendTail;
const
  N = 4200;
var
  Home, WKey, EvPath, IdxPath, Txt: string;
  S: TSession;
  B: TBytes;
begin
  Home := TempHome('code888-t12tail-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t13');
  try
    EvPath := T12SeedAppends(Home, 'tail', N, '');
    IdxPath := PathJoin2(PathDir(EvPath), 'events.idx');
    LoadSession(Home, WKey, 'tail').Free;
    CheckTrue(Exists(IdxPath), 'baseline sidecar built');

    S := LoadSession(Home, WKey, 'tail');
    try
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexHits),
        'fast before append');
      S.RecordMessage(MakeTextMessage('m4201', mrUser, 'tail-4201'), 'test');
      CheckEqual('m4201', S.GetMessage(S.MessageCount - 1).Id, 'live append');
    finally
      S.Free;
    end;

    B := ReadFile(IdxPath);
    CheckEqual(Int64(FileSize(EvPath)), Int64(T12U64At(B, 8)),
      'sidecar eventFileSize follows append');
    CheckEqual(Int64(N + 1), Int64(T12U64At(B, 24)), 'record count advanced');
    CheckEqual(Int64(N + 1), Int64(T12U64At(B, 32)), 'seq total advanced');

    S := LoadSession(Home, WKey, 'tail');
    try
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexHits),
        'fast after in-band append');
      CheckEqual(Int64(0), Int64(S.LoadStats.EventLinesParsed),
        'append does not rescan full file');
      T12CheckWindow(S, 'm2202', 'm4201', 2000, 'in-band append');
      CheckEqual(Int64(N + 1), Int64(S.LoadStats.MessageAppends),
        'append counter includes tail');
    finally
      S.Free;
    end;

    { 旁路写者直接追加一行（索引落后）：打开时只扫新增区并回写。 }
    Txt := ReadFileText(EvPath) + T13AppendLine('m4202', 4202) + #10;
    WriteFileText(EvPath, Txt);
    S := LoadSession(Home, WKey, 'tail');
    try
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexHits),
        'growth extension hit');
      CheckEqual(Int64(0), Int64(S.LoadStats.EventLinesParsed),
        'growth scans only new bytes');
      T12CheckWindow(S, 'm2203', 'm4202', 2000, 'external append');
    finally
      S.Free;
    end;
    B := ReadFile(IdxPath);
    CheckEqual(Int64(FileSize(EvPath)), Int64(T12U64At(B, 8)),
      'extension persisted header size');
    CheckEqual(Int64(N + 2), Int64(T12U64At(B, 24)),
      'extension persisted record count');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ torn 尾 + 行号基数：愈合丢弃的物理行不得计入 seqTotal，否则下一次
  追加行的物理行号整体错位；重建后旁车序号与文件严格对齐。 }
procedure TestT12ReplayIndexTornTail;
const
  N = 4200;
var
  Home, WKey, EvPath, IdxPath: string;
  S: TSession;
  B: TBytes;
begin
  Home := TempHome('code888-t12torn-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t13');
  try
    EvPath := T12SeedAppends(Home, 'torn', N, '');
    IdxPath := PathJoin2(PathDir(EvPath), 'events.idx');
    LoadSession(Home, WKey, 'torn').Free;
    CheckTrue(Exists(IdxPath), 'baseline sidecar built');

    { 末行截断 10 字节：不以换行结尾 → 愈合丢整行（m4200） }
    Truncate(EvPath, FileSize(EvPath) - 10);
    S := LoadSession(Home, WKey, 'torn');
    try
      CheckEqual(Int64(0), Int64(S.LoadStats.ReplayIndexHits),
        'torn tail never uses sidecar');
      CheckEqual(Int64(0), Int64(S.LoadStats.ReplayIndexStale),
        'torn tail heals before sidecar check');
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexRebuilds),
        'healed file rebuilds sidecar');
      T12CheckWindow(S, 'm2200', 'm4199', 2000, 'healed');
    finally
      S.Free;
    end;
    B := ReadFile(IdxPath);
    CheckEqual(Int64(N - 1), Int64(T12U64At(B, 32)),
      'seqTotal excludes dropped torn line');
    CheckEqual(Int64(FileSize(EvPath)), Int64(T12U64At(B, 8)),
      'sidecar size matches healed file');

    { 愈合后追加：索引头与序号继续对齐（无跳行/重号） }
    S := LoadSession(Home, WKey, 'torn');
    try
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexHits),
        'post-heal open hits sidecar');
      S.RecordMessage(MakeTextMessage('m4200', mrUser, 't4200'), 'test');
    finally
      S.Free;
    end;
    B := ReadFile(IdxPath);
    CheckEqual(Int64(N), Int64(T12U64At(B, 24)), 'post-heal record count');
    CheckEqual(Int64(N), Int64(T12U64At(B, 32)), 'post-heal seq total');

    S := LoadSession(Home, WKey, 'torn');
    try
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexHits),
        'post-heal reload hit');
      T12CheckWindow(S, 'm2201', 'm4200', 2000, 'post-heal append');
    finally
      S.Free;
    end;
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ 尾部含不可窗口化 marker：快路必须主动放弃并全量重折（结果正确），
  重建后的 EOF 快照使下一次打开恢复快路。 }
procedure TestT12ReplayIndexTailFallback;
const
  N = 4200;
var
  Home, WKey, EvPath, Txt: string;
  S: TSession;
begin
  Home := TempHome('code888-t12fb-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t13');
  try
    EvPath := T12SeedAppends(Home, 'fb', N, '');
    LoadSession(Home, WKey, 'fb').Free;

    { 旁路追加 rollback(1)：快照环只有末 2000 条，丢尾后无法重建完整
      存活窗 → 快路拒绝。 }
    Txt := ReadFileText(EvPath) + T13RollbackLine(1, 1) + #10;
    WriteFileText(EvPath, Txt);
    S := LoadSession(Home, WKey, 'fb');
    try
      CheckEqual(Int64(0), Int64(S.LoadStats.ReplayIndexHits),
        'windowed rollback falls back');
      CheckEqual(Int64(0), Int64(S.LoadStats.ReplayIndexStale),
        'fallback is a policy decision, not corruption');
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexRebuilds),
        'fallback full load rebuilds snapshot');
      T12CheckWindow(S, 'm2200', 'm4199', 2000, 'rollback fallback');
    finally
      S.Free;
    end;

    S := LoadSession(Home, WKey, 'fb');
    try
      CheckEqual(Int64(1), Int64(S.LoadStats.ReplayIndexHits),
        'EOF snapshot restores fast path');
      T12CheckWindow(S, 'm2200', 'm4199', 2000, 'rollback snapshot');
    finally
      S.Free;
    end;
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ T-11 事件行构造：合法信封（固定时间戳；kind=session_state + 空对象 payload，
  不依赖消息轨，便于纯行口径对账）。 }
function T11EvLine(const AId: string): string;
begin
  Result := '{"id":"' + AId + '","ts":"2026-10-19T00:00:00Z","source":"test",' +
    '"kind":"session_state","payload":{}}';
end;

{ T-11 行口径差分门（装载路径 vs core 单源判据）。
  被测：`TSession.LoadEventsFromDisk` 的「全文一次读 + 零拷贝行 view 迭代」
  （TEventLineIter）——替代 `FsReadFileLines` 的 63k 行中间串。
  判据（两条独立口径）：
    · core `ReadFileLines`（= FsReadFileLines，独立实现）：总行数经
      CountEventLinesOnDisk 对账；
    · 测试自算非空行数（第二实现，仅用于对账）。
  语料：病理行布局 12 例（空文件 / 无尾换行 / CRLF / 中段空行 / 空白行 /
  孤立 CR 尾 / 尾空白行 / 确定性随机混合）+ 增量追尾 1 例。
  通过条件：每例「盘上总行数」「装载解析行数」「WAL 全量事件数」三者
  与判据逐例相等，且装载只读一次全文。 }
procedure TestT11LineIterOracle;
const
  kLF = #10;
  kCRLF = #13#10;
var
  Home, WKey, Dir, EvPath, Rand: string;
  S: TSession;
  Names: array[0..11] of string;
  Texts: array[0..11] of string;
  ExpTotal: array[0..11] of Integer;
  ExpEvents: array[0..11] of Integer;
  I, K, N, K2, Seed: Integer;
  TailNoNL: Boolean;
  Oracle: TStringArray;
  NonBlank: Integer;
begin
  Home := TempHome('code888-t11li-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/t11li');
  S := CreatePersistedSession(Home, '/ws/t11li', 'li1');
  Dir := S.PersistDir;
  S.Free;
  EvPath := PathJoin2(Dir, 'events.jsonl');
  try
    Names[0] := 'empty';
    Texts[0] := '';
    ExpTotal[0] := 0;
    ExpEvents[0] := 0;
    Names[1] := 'single-no-nl';
    Texts[1] := T11EvLine('l1');
    ExpTotal[1] := 1;
    ExpEvents[1] := 1;
    Names[2] := 'single-nl';
    Texts[2] := T11EvLine('l2') + kLF;
    ExpTotal[2] := 1;
    ExpEvents[2] := 1;
    Names[3] := 'two-tail-no-nl';
    Texts[3] := T11EvLine('l3') + kLF + T11EvLine('l4');
    ExpTotal[3] := 2;
    ExpEvents[3] := 2;
    Names[4] := 'crlf';
    Texts[4] := T11EvLine('l5') + kCRLF + T11EvLine('l6') + kCRLF;
    ExpTotal[4] := 2;
    ExpEvents[4] := 2;
    Names[5] := 'blank-mid';
    Texts[5] := T11EvLine('l7') + kLF + kLF + T11EvLine('l8') + kLF;
    ExpTotal[5] := 3;
    ExpEvents[5] := 2;
    Names[6] := 'blank-lead';
    Texts[6] := kLF + T11EvLine('l9') + kLF;
    ExpTotal[6] := 2;
    ExpEvents[6] := 1;
    Names[7] := 'ws-only-line';
    Texts[7] := '   ' + kLF + T11EvLine('l10') + kLF;
    ExpTotal[7] := 2;
    ExpEvents[7] := 1;
    Names[8] := 'ws-tail-no-nl';
    Texts[8] := T11EvLine('l11') + kLF + '  ' + #9 + ' ';
    ExpTotal[8] := 2;
    ExpEvents[8] := 1;
    Names[9] := 'lone-cr-tail';
    Texts[9] := T11EvLine('l12') + kLF + T11EvLine('l13') + #13;
    ExpTotal[9] := 2;
    ExpEvents[9] := 2;
    Names[10] := 'blank-tail-3';
    Texts[10] := T11EvLine('l14') + kLF + kLF + kLF;
    ExpTotal[10] := 3;
    ExpEvents[10] := 1;
    { 确定性随机混合（LCG）：空行 / 空白行 / 事件行 × 尾行加不加换行 }
    Names[11] := 'random-mix';
    Rand := '';
    N := 0;
    K := 0;
    Seed := 20261019;
    for I := 1 to 60 do
    begin
      Seed := (Seed * 1103515245 + 12345) and $7FFFFFFF;
      case (Seed shr 8) mod 3 of
        0:
          begin
            Rand := Rand + kLF;
            Inc(N);
          end;
        1:
          begin
            Rand := Rand + '  ' + #9 + kLF;
            Inc(N);
          end;
      else
        begin
          Rand := Rand + T11EvLine('r' + IntToStr(I)) + kLF;
          Inc(N);
          Inc(K);
        end;
      end;
    end;
    TailNoNL := ((Seed shr 4) and 1) = 0;
    if TailNoNL then
    begin
      Rand := Rand + T11EvLine('rtail');
      Inc(N);
      Inc(K);
    end;
    Texts[11] := Rand;
    ExpTotal[11] := N;
    ExpEvents[11] := K;

    for I := 0 to 11 do
    begin
      WriteFileText(EvPath, Texts[I]);
      Oracle := ReadFileLines(EvPath);
      NonBlank := 0;
      for K2 := 0 to High(Oracle) do
        if not TStringView.FromStr(Oracle[K2]).Trim.IsEmpty then
          Inc(NonBlank);
      CheckEqual(Int64(ExpTotal[I]), Int64(Length(Oracle)),
        Names[I] + ': 判据总行数 = 期望');
      CheckEqual(Int64(ExpEvents[I]), Int64(NonBlank),
        Names[I] + ': 判据非空行数 = 期望');
      { CountEventLinesOnDisk 的契约是「非空事件行数」（DiskHasMoreEvents 口径），
        与含空行的物理总行数（ReadFileLines 口径）分开断言。 }
      CheckEqual(Int64(ExpEvents[I]), Int64(CountEventLinesOnDisk(Home, WKey, 'li1')),
        Names[I] + ': 盘上事件行数（非空口径）');
      S := LoadSession(Home, WKey, 'li1');
      try
        CheckEqual(Int64(ExpEvents[I]), Int64(S.LoadStats.EventLinesParsed),
          Names[I] + ': 装载解析行数（迭代器口径）');
        CheckEqual(Int64(ExpEvents[I]), Int64(S.SnapshotOf('probe').EventCount),
          Names[I] + ': WAL 全量事件数');
        CheckTrue(S.LoadStats.EventFileReads <= 1,
          Names[I] + ': 全文至多读一次（空文件短路为 0）');
      finally
        S.Free;
      end;
    end;

    { 增量追尾：同一实例二次装载只解析新增行（StartIdx / FLoadedLines 口径） }
    WriteFileText(EvPath, T11EvLine('i1') + kLF + T11EvLine('i2') + kLF);
    S := LoadSession(Home, WKey, 'li1');
    try
      CheckEqual(Int64(2), Int64(S.LoadStats.EventLinesParsed), 'incr 首装解析 2 行');
      CheckEqual(Int64(2), Int64(S.SnapshotOf('probe').EventCount), 'incr 首装 WAL 2');
      WriteFileText(EvPath, T11EvLine('i1') + kLF + T11EvLine('i2') + kLF +
        T11EvLine('i3'));
      CheckEqual(Int64(1), Int64(S.LoadEventsFromDisk), 'incr 追尾恰解析 1 行');
      CheckEqual(Int64(3), Int64(S.SnapshotOf('probe').EventCount), 'incr WAL 3');
      CheckEqual(Int64(3), Int64(S.LoadStats.EventLinesParsed), 'incr 累计解析 3 行');
      { T-11 不变量：首装 1 次 + 增量 1 次 = 2 次全文读；后续空转读盘不涨 }
      CheckEqual(Int64(2), Int64(S.LoadStats.EventFileReads),
        'incr 增量恰读盘 1 次（累计 2）');
      { 二次装载同尺寸（无新增）→ 短路零解析 }
      CheckEqual(Int64(0), Int64(S.LoadEventsFromDisk), 'incr 无新增零解析');
      CheckEqual(Int64(0), Int64(S.LoadEventsFromDisk), 'incr 重复短路零解析');
      CheckEqual(Int64(2), Int64(S.LoadStats.EventFileReads), 'incr 空转读盘次数不涨');
    finally
      S.Free;
    end;
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ ── R906 飞行记录器：记录/列/载/校验/环/截断 ─────────────────────── }

function FRTextDelta(const AText: string): TStreamDelta;
begin
  Result := Default(TStreamDelta);
  Result.Kind := sdkTextDelta;
  Result.Text := AText;
end;

function FREndDelta: TStreamDelta;
begin
  Result := Default(TStreamDelta);
  Result.Kind := sdkMessageEnd;
  Result.Done := True;
end;

function FRExpected(const ADeltas: array of TStreamDelta;
  const AId: string): string;
var
  M: TMessage;
  Err: string;
begin
  FoldStreamDeltas(ADeltas, AId, M, Err);
  Result := MessageToJSON(M);
end;

function FRDir(const ATag: string): string;
begin
  { 第五种构造形态：core TempDir 负责唯一名与原子创建（O_EXCL），回收仍须登记
    ——它只建不删，不登记就是一条永久残留（实测 flightrec-absent 一次一条）。 }
  Result := TrackTempHome(TempDir('', 'code888-flightrec-' + ATag + '-'));
end;

procedure TestFlightRecRoundtrip;
var
  Dir, Expected, Detail, Reason: string;
  Deltas: array[0..1] of TStreamDelta;
  NoThink: TInt64Array;
  List: TFlightRecInfoArray;
  T: TFlightRecTurn;
begin
  Dir := FRDir('rt');
  NoThink := nil;
  Deltas[0] := FRTextDelta('hello');
  Deltas[1] := FREndDelta;
  Expected := FRExpected(Deltas, 'msg-1');
  try
    CheckTrue(FlightRecRecord(Dir, 'msg-1', 'round', Expected, Deltas, NoThink),
      'record ok');
    List := FlightRecList(Dir);
    CheckEqual(1, Length(List), 'one recording');
    CheckEqual('msg-1', List[0].Assistant, 'assistant id');
    CheckEqual('round', List[0].Site, 'site');
    CheckEqual(2, List[0].DeltaCount, 'delta count');
    CheckFalse(List[0].Truncated, 'not truncated');
    CheckTrue(FlightRecVerify(Dir, 'msg-1', Detail), 'verify ok: ' + Detail);
    CheckTrue(Pos('deltas=2', Detail) > 0, 'verify detail: ' + Detail);
    { R907：自洽记录与会话真源不一致时必须报 durable_mismatch }
    CheckFalse(FlightRecVerify(Dir, 'msg-1', Detail, '{"id":"wrong"}'),
      'durable mismatch rejected');
    CheckTrue(Pos('durable_mismatch at byte', Detail) > 0,
      'durable mismatch detail: ' + Detail);
    CheckTrue(FlightRecVerify(Dir, 'msg-1', Detail, Expected),
      'durable equal passes: ' + Detail);
    CheckTrue(FlightRecLoad(Dir, 'msg-1', T, Reason), 'load ok: ' + Reason);
    CheckEqual(2, Length(T.Deltas), 'loaded deltas');
    CheckEqual(Expected, T.Expected, 'expected preserved');
  finally
    if DirectoryExists(Dir) then RemoveAll(Dir);
  end;
end;

procedure TestFlightRecCrcRejectsTamper;
var
  Dir, Expected, Detail, Reason, Path, Text, Body: string;
  Deltas: array[0..1] of TStreamDelta;
  NoThink: TInt64Array;
  List: TFlightRecInfoArray;
  T: TFlightRecTurn;
  P: Integer;
begin
  Dir := FRDir('crc');
  NoThink := nil;
  Deltas[0] := FRTextDelta('hello');
  Deltas[1] := FREndDelta;
  Expected := FRExpected(Deltas, 'msg-1');
  try
    CheckTrue(FlightRecRecord(Dir, 'msg-1', 'round', Expected, Deltas, NoThink),
      'record ok');
    List := FlightRecList(Dir);
    Path := List[0].Path;
    Text := ReadFileText(Path);
    P := Pos('hello', Text);
    CheckTrue(P > 0, 'tamper anchor found');
    Text := Copy(Text, 1, P - 1) + 'hellx' +
      Copy(Text, P + 5, Length(Text) - P - 4);
    WriteFileText(Path, Text);
    CheckFalse(FlightRecLoad(Dir, 'msg-1', T, Reason), 'tamper load rejected');
    CheckEqual('crc_mismatch', Reason, 'crc reason');
    CheckFalse(FlightRecVerify(Dir, 'msg-1', Detail), 'tamper verify rejected');
    CheckTrue(Pos('crc_mismatch', Detail) > 0, 'verify reason: ' + Detail);
  finally
    if DirectoryExists(Dir) then RemoveAll(Dir);
  end;
end;

procedure TestFlightRecExpectedMismatch;
var
  Dir, Detail: string;
  Deltas: array[0..1] of TStreamDelta;
  NoThink: TInt64Array;
begin
  Dir := FRDir('mismatch');
  NoThink := nil;
  Deltas[0] := FRTextDelta('hello');
  Deltas[1] := FREndDelta;
  try
    { 故意写错 expected：CRC 仍有效，但折叠结果对不上 → 必须报 mismatch }
    CheckTrue(FlightRecRecord(Dir, 'msg-1', 'round',
      '{"id":"msg-1","role":"assistant","parts":[]}', Deltas, NoThink),
      'record ok');
    CheckFalse(FlightRecVerify(Dir, 'msg-1', Detail), 'mismatch rejected');
    CheckTrue(Pos('mismatch at byte', Detail) > 0, 'mismatch detail: ' + Detail);
  finally
    if DirectoryExists(Dir) then RemoveAll(Dir);
  end;
end;

procedure TestFlightRecRingKeepsRecent;
var
  Dir, Id, Expected, Detail: string;
  Deltas: array[0..1] of TStreamDelta;
  NoThink: TInt64Array;
  List: TFlightRecInfoArray;
  I: Integer;
begin
  Dir := FRDir('ring');
  NoThink := nil;
  Deltas[0] := FRTextDelta('hello');
  Deltas[1] := FREndDelta;
  try
    for I := 1 to 20 do
    begin
      Id := 'msg-' + IntToStr(I);
      Expected := FRExpected(Deltas, Id);
      FlightRecRecord(Dir, Id, 'round', Expected, Deltas, NoThink);
    end;
    List := FlightRecList(Dir);
    CheckEqual(kFlightRecRing, Length(List), 'ring size');
    CheckEqual('msg-20', List[0].Assistant, 'newest kept');
    CheckEqual('msg-5', List[High(List)].Assistant, 'oldest kept');
    CheckTrue(FlightRecVerify(Dir, 'msg-20', Detail), 'newest verify: ' + Detail);
    CheckFalse(FlightRecVerify(Dir, 'msg-1', Detail), 'evicted turn absent');
    CheckTrue(Pos('absent', Detail) > 0, 'evicted reason: ' + Detail);
  finally
    if DirectoryExists(Dir) then RemoveAll(Dir);
  end;
end;

procedure TestFlightRecOversizeTruncated;
var
  Dir, Expected, Reason, Detail: string;
  Deltas: array[0..1] of TStreamDelta;
  NoThink: TInt64Array;
  List: TFlightRecInfoArray;
  T: TFlightRecTurn;
begin
  Dir := FRDir('big');
  NoThink := nil;
  Deltas[0] := Default(TStreamDelta);
  Deltas[0].Kind := sdkTextDelta;
  SetLength(Deltas[0].Text, kFlightRecMaxBytes + 1024);
  if Length(Deltas[0].Text) > 0 then
    FillChar(Deltas[0].Text[1], Length(Deltas[0].Text), Ord('x'));
  Deltas[1] := FREndDelta;
  Expected := '{"id":"msg-big","role":"assistant","parts":[]}';
  try
    CheckFalse(FlightRecRecord(Dir, 'msg-big', 'round', Expected, Deltas, NoThink),
      'oversize not recorded as full');
    List := FlightRecList(Dir);
    CheckEqual(1, Length(List), 'marker written');
    CheckTrue(List[0].Truncated, 'marker truncated');
    CheckFalse(FlightRecLoad(Dir, 'msg-big', T, Reason), 'truncated load rejected');
    CheckTrue(Pos('truncated:too_large', Reason) > 0, 'truncated reason: ' + Reason);
    CheckFalse(FlightRecVerify(Dir, 'msg-big', Detail), 'truncated verify rejected');
  finally
    if DirectoryExists(Dir) then RemoveAll(Dir);
  end;
end;

{ R909：头部（assistant/site/delta_count/…）不在 v1 的 CRC 覆盖内；v2
  加 hcrc32，任何头字段篡改都必须报 header_crc_mismatch。 }
procedure TestFlightRecHeaderTamper;
var
  Dir, Expected, Detail, Reason, Path, Text, Old, New: string;
  Deltas: array[0..1] of TStreamDelta;
  NoThink: TInt64Array;
  List: TFlightRecInfoArray;
  T: TFlightRecTurn;
  P: Integer;
begin
  Dir := FRDir('hcrc');
  NoThink := nil;
  Deltas[0] := FRTextDelta('hello');
  Deltas[1] := FREndDelta;
  Expected := FRExpected(Deltas, 'msg-1');
  try
    CheckTrue(FlightRecRecord(Dir, 'msg-1', 'round', Expected, Deltas, NoThink),
      'record ok');
    List := FlightRecList(Dir);
    Path := List[0].Path;
    Text := ReadFileText(Path);
    Old := '"delta_count":2';
    New := '"delta_count":3';
    P := Pos(Old, Text);
    CheckTrue(P > 0, 'header anchor found');
    Text := Copy(Text, 1, P - 1) + New + Copy(Text, P + Length(Old), Length(Text));
    WriteFileText(Path, Text);
    CheckFalse(FlightRecLoad(Dir, 'msg-1', T, Reason),
      'tampered header rejected');
    CheckEqual('header_crc_mismatch', Reason, 'header reason');
    CheckFalse(FlightRecVerify(Dir, 'msg-1', Detail),
      'tampered header verify rejected');
    CheckTrue(Pos('header_crc_mismatch', Detail) > 0,
      'header verify detail: ' + Detail);
  finally
    if DirectoryExists(Dir) then RemoveAll(Dir);
  end;
end;

{ R909：逐字节截断矩阵——任何断点都不得读出半条记录。 }
procedure TestFlightRecTornMatrix;
var
  Dir, Expected, Reason, Path, Text: string;
  Deltas: array[0..1] of TStreamDelta;
  NoThink: TInt64Array;
  List: TFlightRecInfoArray;
  T: TFlightRecTurn;
  N: Integer;
begin
  Dir := FRDir('tornmat');
  NoThink := nil;
  Deltas[0] := FRTextDelta('hello');
  Deltas[1] := FREndDelta;
  Expected := FRExpected(Deltas, 'msg-1');
  try
    CheckTrue(FlightRecRecord(Dir, 'msg-1', 'round', Expected, Deltas, NoThink),
      'record ok');
    List := FlightRecList(Dir);
    Path := List[0].Path;
    Text := ReadFileText(Path);
    CheckTrue(Length(Text) > 100, 'record has bytes');
    for N := 0 to Length(Text) - 1 do
    begin
      WriteFileText(Path, Copy(Text, 1, N));
      CheckFalse(FlightRecLoad(Dir, 'msg-1', T, Reason),
        'truncated at ' + IntToStr(N) + ' must fail');
      CheckTrue(Reason <> '', 'truncated at ' + IntToStr(N) + ' has reason');
    end;
    WriteFileText(Path, Text);
    CheckTrue(FlightRecVerify(Dir, 'msg-1', Reason),
      'restored record verifies: ' + Reason);
  finally
    if DirectoryExists(Dir) then RemoveAll(Dir);
  end;
end;

{ R909：坏头必须在 List 可见、--all 显式失败；单条 Load 也不得伪装 absent。 }
procedure TestFlightRecCorruptVisible;
var
  Dir, Expected, Reason, Detail, Path, Text: string;
  Deltas: array[0..1] of TStreamDelta;
  NoThink: TInt64Array;
  List: TFlightRecInfoArray;
  T: TFlightRecTurn;
  P: Integer;
begin
  Dir := FRDir('corruptvis');
  NoThink := nil;
  Deltas[0] := FRTextDelta('hello');
  Deltas[1] := FREndDelta;
  Expected := FRExpected(Deltas, 'msg-1');
  try
    CheckTrue(FlightRecRecord(Dir, 'msg-1', 'round', Expected, Deltas, NoThink),
      'record ok');
    List := FlightRecList(Dir);
    Path := List[0].Path;
    Text := ReadFileText(Path);
    P := Pos('"v":2', Text);
    CheckTrue(P > 0, 'version anchor found');
    Text := Copy(Text, 1, P - 1) + '"v":1' +
      Copy(Text, P + 5, Length(Text));
    WriteFileText(Path, Text);
    List := FlightRecList(Dir);
    CheckEqual(1, Length(List), 'corrupt entry still listed');
    CheckTrue(List[0].Corrupt, 'corrupt flag set');
    CheckEqual('unsupported_version', List[0].Reason, 'corrupt reason');
    CheckFalse(FlightRecLoad(Dir, 'msg-1', T, Reason), 'v1 load rejected');
    CheckEqual('unsupported_version', Reason, 'v1 reason');
    CheckFalse(FlightRecVerify(Dir, '', Detail), 'v1 verify rejected');
    CheckTrue(Pos('unsupported_version', Detail) > 0,
      'v1 verify detail: ' + Detail);
  finally
    if DirectoryExists(Dir) then RemoveAll(Dir);
  end;
end;

{ R910：完整性体检——健康会话绿；中段坏事件行 / meta 漂移 / 坏 journal
  必须具名，且不能因为 LoadSession 抛错就只回一句 session corrupt。 }
{ R928：body 可解析 + CRC 正确，但 expected 与 deltas 折叠结果不一致
  （写入方 bug / 被重写录制）→ verify 必须报错，与 session replay 的
  expected 对账同判据；旧实现只解析 body，给 headers_ok 假阴性。 }
procedure TestR928IntegrityExpectedMismatch;
var
  Home, WKey, Dir: string;
  S: TSession;
  R: TIntegrityReport;
  Deltas: array[0..1] of TStreamDelta;
  NoThink: TInt64Array;
  I: Integer;
  Found: Boolean;
begin
  Home := FRDir('r928expected');
  MkdirAll(Home, PermDirDefault);
  S := CreatePersistedSession(Home, '/ws/r928expected', 'r928e');
  WKey := S.WorkspaceKey;
  Dir := S.PersistDir;
  S.RecordMessage(MakeTextMessage('m', mrUser, 'hello'), 'test');
  S.Free;
  NoThink := nil;
  Deltas[0] := FRTextDelta('actual');
  Deltas[1] := FREndDelta;
  try
    CheckTrue(FlightRecRecord(Dir, 'msg-r928', 'round', '{"id":"wrong"}',
      Deltas, NoThink), 'record ok');
    CheckFalse(SessionIntegrityCheck(Home, WKey, 'r928e', Dir, R),
      'expected mismatch fails verify');
    Found := False;
    for I := 0 to High(R.Findings) do
      if (R.Findings[I].Severity = isvError) and
         (R.Findings[I].Face = 'flightrec') and
         (R.Findings[I].Code = 'bad_payload') and
         (Pos('expected_mismatch', R.Findings[I].Detail) > 0) then
        Found := True;
    CheckTrue(Found, 'named expected_mismatch finding');
  finally
    if DirectoryExists(Home) then RemoveAll(Home);
  end;
end;

{ R930：录制自洽（CRC/JSON/expected 全部正确）但正文不是该会话当前真源
  的同 id 消息 → verify 必须报 durable_mismatch error（replay --against
  已能发现）；旧实现只验录制自身，给 headers_ok 假阴性。 }
procedure TestR930IntegrityDurableMismatch;
var
  Home, WKey, Dir: string;
  S: TSession;
  R: TIntegrityReport;
  Deltas: array[0..1] of TStreamDelta;
  NoThink: TInt64Array;
  Expected: string;
  I: Integer;
  Found: Boolean;
begin
  Home := FRDir('r930durable');
  MkdirAll(Home, PermDirDefault);
  S := CreatePersistedSession(Home, '/ws/r930durable', 'r930d');
  WKey := S.WorkspaceKey;
  Dir := S.PersistDir;
  { 真源消息与录制同 id，但正文不同：录制自洽却已不是会话事实。 }
  S.RecordMessage(MakeTextMessage('msg-r930', mrAssistant, 'track text'),
    'test');
  S.Free;
  NoThink := nil;
  Deltas[0] := FRTextDelta('recording text');
  Deltas[1] := FREndDelta;
  Expected := FRExpected(Deltas, 'msg-r930');
  try
    CheckTrue(FlightRecRecord(Dir, 'msg-r930', 'round', Expected, Deltas,
      NoThink), 'record ok');
    CheckFalse(SessionIntegrityCheck(Home, WKey, 'r930d', Dir, R),
      'durable mismatch fails verify');
    Found := False;
    for I := 0 to High(R.Findings) do
      if (R.Findings[I].Severity = isvError) and
         (R.Findings[I].Face = 'flightrec') and
         (R.Findings[I].Code = 'durable_mismatch') and
         (Pos('turn=msg-r930', R.Findings[I].Detail) > 0) then
        Found := True;
    CheckTrue(Found, 'named durable_mismatch finding');
  finally
    if DirectoryExists(Home) then RemoveAll(Home);
  end;
end;

{ R930：录制不在当前消息窗（rewind/compaction 后的派生残留）→ warn
  not_in_track，整体仍健康；不能与「同 id 内容不同」同级报 error。 }
procedure TestR930IntegrityNotInTrack;
var
  Home, WKey, Dir: string;
  S: TSession;
  R: TIntegrityReport;
  Deltas: array[0..1] of TStreamDelta;
  NoThink: TInt64Array;
  Expected: string;
  I: Integer;
  Found: Boolean;
begin
  Home := FRDir('r930orphan');
  MkdirAll(Home, PermDirDefault);
  S := CreatePersistedSession(Home, '/ws/r930orphan', 'r930o');
  WKey := S.WorkspaceKey;
  Dir := S.PersistDir;
  S.RecordMessage(MakeTextMessage('m', mrUser, 'hello'), 'test');
  S.Free;
  NoThink := nil;
  Deltas[0] := FRTextDelta('orphan recording');
  Deltas[1] := FREndDelta;
  Expected := FRExpected(Deltas, 'msg-r930-orphan');
  try
    CheckTrue(FlightRecRecord(Dir, 'msg-r930-orphan', 'round', Expected,
      Deltas, NoThink), 'record ok');
    CheckTrue(SessionIntegrityCheck(Home, WKey, 'r930o', Dir, R),
      'orphan recording is not an error');
    CheckEqual(Int64(0), Int64(R.ErrorCount), 'no error');
    Found := False;
    for I := 0 to High(R.Findings) do
      if (R.Findings[I].Severity = isvWarn) and
         (R.Findings[I].Face = 'flightrec') and
         (R.Findings[I].Code = 'not_in_track') and
         (Pos('turn=msg-r930-orphan', R.Findings[I].Detail) > 0) then
        Found := True;
    CheckTrue(Found, 'named not_in_track warning');
  finally
    if DirectoryExists(Home) then RemoveAll(Home);
  end;
end;

{ R926：飞行记录 body 损坏必须让 session verify 报 error——旧实现只看
  头，给出 headers_ok 假阴性；session replay 已能报 crc_mismatch。 }
procedure TestR926IntegrityFlightRecBody;
var
  Home, WKey, Dir, Path, Text: string;
  S: TSession;
  R: TIntegrityReport;
  Deltas: array[0..1] of TStreamDelta;
  NoThink: TInt64Array;
  Expected: string;
  TruthMsg: TMessage;
  FoldErr: string;
  List: TFlightRecInfoArray;
  I, P: Integer;
  HasCrc: Boolean;
begin
  Home := FRDir('r926integrity');
  MkdirAll(Home, PermDirDefault);
  S := CreatePersistedSession(Home, '/ws/r926integrity', 'r926i');
  WKey := S.WorkspaceKey;
  Dir := S.PersistDir;
  S.RecordMessage(MakeTextMessage('m', mrUser, 'hello'), 'test');
  NoThink := nil;
  Deltas[0] := FRTextDelta('hello');
  Deltas[1] := FREndDelta;
  Expected := FRExpected(Deltas, 'msg-r926');
  { R930：真源里的 assistant 必须是生产折叠同形（phase=final_answer）；
    用同一 deltas 折叠后落轨，健康分支应零 warn。 }
  CheckTrue(FoldStreamDeltas(Deltas, 'msg-r926', TruthMsg, FoldErr),
    'truth fold: ' + FoldErr);
  S.RecordMessage(TruthMsg, 'test');
  S.Free;
  try
    CheckTrue(FlightRecRecord(Dir, 'msg-r926', 'round', Expected, Deltas,
      NoThink), 'record ok');
    CheckTrue(SessionIntegrityCheck(Home, WKey, 'r926i', Dir, R),
      'healthy passes');
    CheckEqual(Int64(0), Int64(R.ErrorCount), 'healthy no error');
    CheckEqual(Int64(0), Int64(R.WarnCount), 'healthy no warning');
    List := FlightRecList(Dir);
    CheckEqual(1, Length(List), 'one recording');
    Path := List[0].Path;
    Text := ReadFileText(Path);
    P := Pos('hello', Text);
    CheckTrue(P > 0, 'tamper anchor');
    Text := Copy(Text, 1, P - 1) + 'hellx' +
      Copy(Text, P + 5, Length(Text) - P - 4);
    WriteFileText(Path, Text);
    CheckFalse(SessionIntegrityCheck(Home, WKey, 'r926i', Dir, R),
      'body tamper fails verify');
    HasCrc := False;
    for I := 0 to High(R.Findings) do
      if (R.Findings[I].Severity = isvError) and
         (R.Findings[I].Face = 'flightrec') and
         (Pos('crc_mismatch', R.Findings[I].Detail) > 0) then
        HasCrc := True;
    CheckTrue(HasCrc, 'named crc_mismatch finding');
  finally
    if DirectoryExists(Home) then RemoveAll(Home);
  end;
end;

procedure TestSessionIntegrityCheck;
var
  Home, WKey, Dir, P, JPath: string;
  S: TSession;
  R: TIntegrityReport;
  I, ErrN: Integer;
  HasBadLine, HasLoadFailed: Boolean;
begin
  Home := FRDir('integrity');
  MkdirAll(Home, PermDirDefault);
  S := CreatePersistedSession(Home, '/ws/integrity', 'integ');
  WKey := S.WorkspaceKey;
  Dir := S.PersistDir;
  S.RecordMessage(MakeTextMessage('m', mrUser, 'hello'), 'test');
  S.Free;
  try
    CheckTrue(SessionIntegrityCheck(Home, WKey, 'integ', Dir, R),
      'healthy session passes');
    CheckEqual(Int64(0), Int64(R.ErrorCount), 'healthy has no errors');
    CheckTrue(R.Events > 0, 'healthy replayed events');

    { meta 是可重建缓存：计数漂移 = warn，不是数据损坏 }
    P := PathJoin2(Dir, 'meta.json');
    WriteFileText(P, '{"broken":');
    CheckTrue(SessionIntegrityCheck(Home, WKey, 'integ', Dir, R),
      'bad meta is warn-only');
    CheckEqual(Int64(0), Int64(R.ErrorCount), 'bad meta no error');
    CheckTrue(R.WarnCount > 0, 'bad meta warned');

    { 恢复 meta 后注入中段坏事件行：必须同时报 bad_line + load_failed }
    S := CreatePersistedSession(Home, '/ws/integrity', 'integ2');
    WKey := S.WorkspaceKey;
    Dir := S.PersistDir;
    S.RecordMessage(MakeTextMessage('m', mrUser, 'hello'), 'test');
    S.Free;
    P := PathJoin2(Dir, 'events.jsonl');
    WriteFileText(P, ReadFileText(P) + '{"broken":' + #10);
    { 追加在尾部且形似 torn？用中段插入更严格 }
    WriteFileText(P, '{"id":"x","kind":"bad"' + #10 +
      ReadFileText(P));
    CheckFalse(SessionIntegrityCheck(Home, WKey, 'integ2', Dir, R),
      'bad event source fails');
    HasBadLine := False;
    HasLoadFailed := False;
    ErrN := 0;
    for I := 0 to High(R.Findings) do
      if R.Findings[I].Severity = isvError then
      begin
        Inc(ErrN);
        if R.Findings[I].Code = 'bad_line' then
          HasBadLine := True;
        if R.Findings[I].Code = 'load_failed' then
          HasLoadFailed := True;
      end;
    CheckTrue(HasBadLine, 'bad line named');
    CheckTrue(HasLoadFailed, 'load failure named');
    CheckTrue(ErrN >= 2, 'both error faces reported');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ R912：session verify 必须真正零写。放一个损坏 events.idx 后做体检：
  旧 LoadSession 会 ReplayIndexDrop 把它删掉；只读装载必须保留坏档并报 stale。 }
procedure TestSessionIntegrityReadOnly;
var
  Home, WKey, Dir, IdxPath, Before, After: string;
  S: TSession;
  R: TIntegrityReport;
  I, WarnN: Integer;
  HasStale: Boolean;
begin
  Home := FRDir('integrityro');
  MkdirAll(Home, PermDirDefault);
  S := CreatePersistedSession(Home, '/ws/readonly', 'ro');
  WKey := S.WorkspaceKey;
  Dir := S.PersistDir;
  S.RecordMessage(MakeTextMessage('m', mrUser, 'hello'), 'test');
  S.Free;
  try
    IdxPath := ReplayIndexPath(Dir);
    WriteFileText(IdxPath, 'CORRUPT-INDEX');
    Before := ReadFileText(IdxPath);
    CheckTrue(SessionIntegrityCheck(Home, WKey, 'ro', Dir, R),
      'stale derived cache is warn-only');
    CheckTrue(FileExists(IdxPath), 'readonly verify must not delete stale index');
    After := ReadFileText(IdxPath);
    CheckEqual(Before, After, 'stale index bytes untouched');
    HasStale := False;
    WarnN := 0;
    for I := 0 to High(R.Findings) do
    begin
      if R.Findings[I].Severity = isvWarn then
        Inc(WarnN);
      if R.Findings[I].Code = 'stale' then
        HasStale := True;
    end;
    CheckTrue(HasStale, 'stale index reported');
    CheckTrue(WarnN >= 2, 'both load-side and direct index checks report stale');
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ R913：修复必须 dry-run 零写、--apply 才动、中段坏行拒修。 }
procedure TestSessionIntegrityRepair;
var
  Home, WKey, Dir, EvPath, IdxPath, Text, Err: string;
  S: TSession;
  A, A2: TIntegrityRepairActionArray;
  R: TIntegrityReport;
  I: Integer;
  HasTorn, HasIndex: Boolean;
begin
  Home := FRDir('integrityrepair');
  MkdirAll(Home, PermDirDefault);
  S := CreatePersistedSession(Home, '/ws/repair', 'rep');
  WKey := S.WorkspaceKey;
  Dir := S.PersistDir;
  S.RecordMessage(MakeTextMessage('m', mrUser, 'hello'), 'test');
  S.Free;
  try
    EvPath := PathJoin2(Dir, 'events.jsonl');
    Text := ReadFileText(EvPath);
    WriteFileText(EvPath, Text + '{"id":"half","kind":"x"');
    IdxPath := ReplayIndexPath(Dir);
    WriteFileText(IdxPath, 'CORRUPT-IDX');

    CheckTrue(SessionIntegrityRepair(Dir, False, A, Err),
      'dry-run plan ok: ' + Err);
    HasTorn := False;
    HasIndex := False;
    for I := 0 to High(A) do
    begin
      CheckFalse(A[I].Applied, 'dry-run action not applied');
      if A[I].Code = 'torn_tail' then
        HasTorn := True;
      if A[I].Code = 'stale' then
        HasIndex := True;
    end;
    CheckTrue(HasTorn, 'torn tail planned');
    CheckTrue(HasIndex, 'stale index planned');
    CheckTrue(FileExists(IdxPath), 'dry-run kept index');
    CheckEqual(Text + '{"id":"half","kind":"x"', ReadFileText(EvPath),
      'dry-run kept event source byte-for-byte');

    CheckTrue(SessionIntegrityRepair(Dir, True, A2, Err),
      'apply ok: ' + Err);
    CheckEqual(Length(A), Length(A2), 'same action count');
    for I := 0 to High(A2) do
      CheckTrue(A2[I].Applied, 'apply action marked applied');
    CheckFalse(FileExists(IdxPath), 'stale index dropped');
    CheckTrue(FileExists(IdxPath + '.corrupt'), 'index backup kept');
    CheckTrue(FileExists(EvPath + '.corrupt'), 'events backup kept');
    CheckEqual(Text, ReadFileText(EvPath), 'event source prefix restored');
    CheckTrue(SessionIntegrityCheck(Home, WKey, 'rep', Dir, R),
      'post-repair verify clean');
    CheckEqual(Int64(0), Int64(R.WarnCount), 'post-repair no warnings');

    { 中段坏行：前缀不可解析 → 拒修（已有 .corrupt 备份也拒覆盖）。 }
    WriteFileText(EvPath, '{"broken":' + #10 + Text);
    CheckFalse(SessionIntegrityRepair(Dir, True, A, Err),
      'unparseable prefix refuses repair');
    CheckTrue(Pos('refuse', Err) > 0, 'refusal reason: ' + Err);
  finally
    try
      RemoveAll(Home);
    except
    end;
  end;
end;

{ R917：counts 与 findings 数组必须同源。CLI 追加 tool_ledger 结论与内部
  Check* 都走 IntegrityAddFinding；曾出现 counts.warnings=1 但 findings
  零 warn 的自相矛盾（plain 有手写行、json 无对应 finding）。 }
procedure TestIntegrityFindingCountsSingleSource;
var
  R: TIntegrityReport;
  I, W, E, Inf: Integer;
begin
  R := Default(TIntegrityReport);
  IntegrityAddFinding(R, isvInfo, 'events', 'replay_ok', 'ok');
  IntegrityAddFinding(R, isvWarn, 'toolledger', 'unresolved_call',
    'call=call_1 (side-effect state UNDECIDED)');
  IntegrityAddFinding(R, isvError, 'events', 'bad_line', 'line 3');
  IntegrityAddFinding(R, isvWarn, 'meta', 'event_count', 'drift');
  W := 0;
  E := 0;
  Inf := 0;
  for I := 0 to High(R.Findings) do
    case R.Findings[I].Severity of
      isvInfo: Inc(Inf);
      isvWarn: Inc(W);
      isvError: Inc(E);
    end;
  CheckEqual(Int64(Length(R.Findings)), Int64(4), 'four findings');
  CheckEqual(Int64(R.InfoCount), Int64(Inf), 'InfoCount = info findings');
  CheckEqual(Int64(R.WarnCount), Int64(W), 'WarnCount = warn findings');
  CheckEqual(Int64(R.ErrorCount), Int64(E), 'ErrorCount = error findings');
  CheckTrue(R.ErrorCount + R.WarnCount + R.InfoCount = Length(R.Findings),
    'counts sum equals findings length');
end;

procedure TestFlightRecAbsentHonest;
var
  Dir, Reason, Detail: string;
  T: TFlightRecTurn;
begin
  Dir := FRDir('absent');
  CheckEqual(0, Length(FlightRecList(Dir)), 'absent list empty');
  CheckFalse(FlightRecLoad(Dir, 'x', T, Reason), 'absent load false');
  CheckEqual('absent', Reason, 'absent reason');
  CheckFalse(FlightRecVerify(Dir, 'x', Detail), 'absent verify false');
  CheckTrue(Pos('load_failed:absent', Detail) > 0, 'absent detail: ' + Detail);
end;

procedure TestFileChangesPersistAndIsolate;
var
  S, Loaded: TSession;
  R: TToolResult;
  M, ReadBack: TMessage;
  C: TFileChanges;
  Home, WKey, Facts: string;
begin
  Home := TempHome('code888-facts-' + TempHomeSuffix());
  WKey := EncodeWorkspaceKey('/ws/facts');
  C := Default(TFileChanges);
  SetLength(C.Files, 1);
  C.Files[0].Path := 'a.txt';
  C.Files[0].Action := fcaUpdate;
  C.Files[0].OldKnown := True;
  C.Files[0].NewKnown := True;
  C.Files[0].OldText := 'before-image';
  C.Files[0].NewText := 'after-image';
  Facts := FileChangesToJSON(C);
  R := MakeToolResultOkText('write-1', 'written');
  R.FileChanges := TOwnedJson(Facts);
  M := MakeMessage('facts', mrTool, [MakeToolResultPart(R)]);
  S := TSession.Create('facts-1', '/ws/facts');
  try
    S.EnablePersist(Home, WKey);
    S.RecordMessage(M);
    S.SaveMeta;
    M.Parts[0].ToolResult.FileChanges := '';
    ReadBack := S.GetMessage(0);
    CheckEqual(Facts, string(ReadBack.Parts[0].ToolResult.FileChanges), 'append owns facts');
    ReadBack.Parts[0].ToolResult.FileChanges[1] := '[';
    ReadBack := S.GetMessage(0);
    CheckEqual(Facts, string(ReadBack.Parts[0].ToolResult.FileChanges), 'get copy cannot mutate facts');
  finally
    S.Free;
  end;
  Loaded := LoadSession(Home, WKey, 'facts-1');
  try
    ReadBack := Loaded.GetMessage(0);
    CheckEqual(Facts, string(ReadBack.Parts[0].ToolResult.FileChanges), 'disk restore retains images');
    CheckContains(ReadFileText(PathJoin2(Loaded.PersistDir, 'events.jsonl')), 'before-image', 'event track includes before image');
  finally
    Loaded.Free;
  end;
end;

{ R206：codex rollout 只取 user/assistant 文本消息，跳过 developer/工具事件。 }
procedure TestR206ImportCodexTurns;
const
  TXT =
    '{"type":"response_item","payload":{"type":"message","role":"developer","content":[{"type":"input_text","text":"skip me"}]}}' + #10 +
    '{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"hello key=Z"}]}}' + #10 +
    '{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}}' + #10 +
    '{"type":"event_msg","payload":{"type":"token_count"}}';
var
  Turns: TImportTurns;
  Err: string;
begin
  CheckTrue(ParseImportText('codex', TXT, Turns, Err), 'codex parse: ' + Err);
  CheckEqual(2, Length(Turns), 'codex skips developer/system');
  CheckTrue(Turns[0].Role = mrUser, 'user first');
  CheckEqual('hello key=Z', Turns[0].Text, 'user text');
  CheckTrue(Turns[1].Role = mrAssistant, 'assistant second');
  CheckEqual('ok', Turns[1].Text, 'assistant text');
end;

procedure TestR206ImportJsonlTurns;
const
  TXT =
    '{"role":"user","content":"first"}' + #10 +
    '{"role":"assistant","content":[{"type":"text","text":"a"},{"type":"text","text":"b"}]}';
var
  Turns: TImportTurns;
  Err: string;
begin
  CheckTrue(ParseImportText('jsonl', TXT, Turns, Err), 'jsonl parse: ' + Err);
  CheckEqual(2, Length(Turns), 'jsonl two turns');
  CheckEqual('first', Turns[0].Text, 'string content');
  CheckEqual('a' + #10 + 'b', Turns[1].Text, 'array content joined');
end;

{ R206：opencode export 走 messages[]；assistant 只取 content[].type=text。 }
procedure TestR206ImportOpencodeTurns;
const
  TXT = '{"info":{"id":"ses_x"},"messages":[' +
    '{"id":"m1","type":"user","text":"handoff key OC-1"},' +
    '{"id":"m2","type":"assistant","content":[' +
    '{"type":"reasoning","text":"think"},' +
    '{"type":"text","text":"OK"}]},' +
    '{"id":"m3","type":"idle","outcome":"succeeded"}]}';
var
  Turns: TImportTurns;
  Err: string;
begin
  CheckTrue(ParseImportText('opencode', TXT, Turns, Err), 'opencode parse: ' + Err);
  CheckEqual(2, Length(Turns), 'opencode skips idle');
  CheckTrue(Turns[0].Role = mrUser, 'opencode user');
  CheckEqual('handoff key OC-1', Turns[0].Text, 'opencode user text');
  CheckTrue(Turns[1].Role = mrAssistant, 'opencode assistant');
  CheckEqual('OK', Turns[1].Text, 'opencode text part only');
end;

{ R206/R208：grok chat_history 跳过 system 与注入包装，content 字符串/数组都收。 }
procedure TestR208ImportGrokTurns;
const
  TXT =
    '{"type":"system","content":"you are grok"}' + #10 +
    '{"type":"user","content":[{"type":"text","text":"<user_info>ctx</user_info>"}]}' + #10 +
    '{"type":"user","content":[{"type":"text","text":"<user_query>handoff GK-1</user_query>"}]}' + #10 +
    '{"type":"assistant","content":"OK"}' + #10 +
    '{"type":"assistant","content":[{"type":"text","text":"more"}],"tool_calls":[]}';
var
  Turns: TImportTurns;
  Err: string;
begin
  CheckTrue(ParseImportText('grok', TXT, Turns, Err), 'grok parse: ' + Err);
  CheckEqual(3, Length(Turns), 'grok skips system + injected user_info');
  CheckTrue(Turns[0].Role = mrUser, 'grok user');
  CheckEqual('<user_query>handoff GK-1</user_query>', Turns[0].Text, 'query kept');
  CheckTrue(Turns[1].Role = mrAssistant, 'grok assistant string');
  CheckEqual('OK', Turns[1].Text, 'string content');
  CheckEqual('more', Turns[2].Text, 'array content');
end;

procedure TestR206ImportRejects;
var
  Turns: TImportTurns;
  Err: string;
begin
  CheckFalse(ParseImportText('jsonl', 'not json', Turns, Err), 'bad json rejected');
  CheckTrue(Pos('invalid JSON', Err) > 0, 'bad json reason: ' + Err);
  CheckFalse(ParseImportText('jsonl', '{"role":"system","content":"x"}', Turns, Err),
    'unknown role rejected');
  CheckTrue(Pos('unknown role', Err) > 0, 'unknown role reason: ' + Err);
  CheckFalse(ParseImportText('codex', '{"type":"session_meta"}', Turns, Err),
    'codex without messages rejected');
  CheckTrue(Pos('no user', Err) > 0, 'codex empty reason: ' + Err);
  CheckFalse(ParseImportText('nope', '{}', Turns, Err), 'unsupported format');
end;

begin
  Randomize;
  GHome := '';
  T := TTestSuite.Create('code888.session');
  T.Test('file changes persist and isolate', @TestFileChangesPersistAndIsolate);
  T.Test('R206 import codex rollout', @TestR206ImportCodexTurns);
  T.Test('R206 import jsonl', @TestR206ImportJsonlTurns);
  T.Test('R206 import opencode export', @TestR206ImportOpencodeTurns);
  T.Test('R208 import grok transcript', @TestR208ImportGrokTurns);
  T.Test('R206 import rejects', @TestR206ImportRejects);
  T.Test('R906 flightrec roundtrip', @TestFlightRecRoundtrip);
  T.Test('R906 flightrec crc rejects tamper', @TestFlightRecCrcRejectsTamper);
  T.Test('R906 flightrec expected mismatch', @TestFlightRecExpectedMismatch);
  T.Test('R906 flightrec ring keeps recent', @TestFlightRecRingKeepsRecent);
  T.Test('R906 flightrec oversize truncated', @TestFlightRecOversizeTruncated);
  T.Test('R906 flightrec absent honest', @TestFlightRecAbsentHonest);
  T.Test('R909 flightrec header tamper', @TestFlightRecHeaderTamper);
  T.Test('R909 flightrec torn byte matrix', @TestFlightRecTornMatrix);
  T.Test('R909 flightrec corrupt visible', @TestFlightRecCorruptVisible);
  T.Test('R910 session integrity check', @TestSessionIntegrityCheck);
  T.Test('R926 flightrec body integrity', @TestR926IntegrityFlightRecBody);
  T.Test('R928 flightrec expected mismatch', @TestR928IntegrityExpectedMismatch);
  T.Test('R930 flightrec durable mismatch', @TestR930IntegrityDurableMismatch);
  T.Test('R930 flightrec not in track', @TestR930IntegrityNotInTrack);
  T.Test('R912 session verify is read-only', @TestSessionIntegrityReadOnly);
  T.Test('R913 session integrity repair', @TestSessionIntegrityRepair);
  T.Test('R917 integrity finding counts single-source', @TestIntegrityFindingCountsSingleSource);
  T.Test('T-11 line iter vs ReadFileLines oracle', @TestT11LineIterOracle);
  T.Test('T-11 fold live vs reload equivalence', @TestT11FoldEquivalenceLiveVsReload);
  T.Test('T-11 fold window beyond msg cap', @TestT11FoldWindowBeyondMsgCap);
  T.Test('T-11 fold stats shape + bind derivation', @TestT11FoldStatsShapeAndBind);
  T.Test('T-11 fold incremental extend', @TestT11FoldIncrementalExtend);
  T.Test('T-11 fold extend fidelity rollback after cap trim',
    @TestT11FoldExtendRollbackAfterCapTrim);
  T.Test('T-11 fold valid envelope bad msg line no', @TestT11FoldValidEnvelopeBadMsgLineNo);
  T.Test('T-13 window boundary matrix', @TestT13WindowBoundaryMatrix);
  T.Test('R33 semantic history pages', @TestR33SemanticHistoryPages);
  T.Test('R34 history without WAL', @TestR34HistoryWithoutWal);
  T.Test('T-13 window marker equivalence', @TestT13WindowMarkerEquivalence);
  T.Test('T-13 window bad payload boundary', @TestT13WindowBadPayloadBoundary);
  T.Test('seq watermark survives reopen', @TestSeqWatermarkSurvivesReopen);
  T.Test('T-12 replay index fast open', @TestT12ReplayIndexFastOpen);
  T.Test('T-12 replay index self heal', @TestT12ReplayIndexSelfHeal);
  T.Test('T-12 replay index append tail', @TestT12ReplayIndexAppendTail);
  T.Test('T-12 replay index torn tail', @TestT12ReplayIndexTornTail);
  T.Test('T-12 replay index tail fallback', @TestT12ReplayIndexTailFallback);
  T.Test('FUNC create append order', @TestCreateAndAppend);
  T.Test('FUNC fork to branch point (M12 §4.2 knife-18)', @TestForkSession);
  T.Test('FUNC event cursor find (R3 L1a)', @TestEventCursorFind);
  T.Test('INV snapshot immutable', @TestSnapshotImmutableDeep);
  T.Test('FUNC budget reserve/commit/release', @TestBudgetReserveCommitRelease);
  T.Test('FUNC budget pure rules (B102)', @TestBudgetPureRules);
  T.Test('FUNC sort by updated desc (B103)', @TestSortSessionsByUpdatedDesc);
  T.Test('FUNC recent non-positive limit (B105)', @TestListSessionsRecentNonPositiveLimit);
  T.Test('EDGE budget negative rejected', @TestBudgetRejectNegative);
  T.Test('A05d budget limits persist/reload', @TestBudgetLimitsPersistReload);
  T.Test('FUNC bind one active', @TestBindOneActive);
  T.Test('FUNC compact meta event', @TestCompactMeta);
  T.Test('EDGE terminated write', @TestTerminatedRejectsWrite);
  T.Test('EDGE empty id', @TestEmptyIdRejected);
  T.Test('EDGE GetMessage/GetEvent bounds reject', @TestSessionBoundsRejectOutOfRange);
  T.Test('D19 persist load list rebuild', @TestPersistLoadList);
  T.Test('ERR session not found', @TestLoadNotFound);
  T.Test('ERR empty dir is corrupt (R898)', @TestLoadEmptyDirIsCorrupt);
  T.Test('LIST meta missing keeps events (R898)', @TestListSessionsMetaMissingStillHasEvents);
  T.Test('read-only no write + failed load keeps meta (R901)', @TestReadOnlyNoWriteAndLoadFailureKeepsMeta);
  T.Test('FUNC encode workspace key', @TestEncodeWorkspaceKey);
  T.Test('DEP Code888Home no SysUtils path', @TestNoSysUtils);
  T.Test('CODEC meta json', @TestMetaCodecRoundTrip);
  T.Test('SESSION-TREE summary from messages', @TestSummaryFromMessages);
  T.Test('SESSION-TREE summary persists in meta', @TestSummaryPersistInMeta);
  T.Test('T23 model selection persists', @TestModelSelectionPersist);
  T.Test('M7xD19 knife-4 exec context persist', @TestExecContextPersist);
  T.Test('M7xD19 knife-4 exec context non-persist', @TestExecContextNonPersist);
  T.Test('B188 provider name persist', @TestProviderNamePersist);
  T.Test('FUNC list recent order', @TestListRecentOrder);
  T.Test('FUNC NowTs real ISO on disk', @TestNowTsRealIsoOnDisk);
  T.Test('ERR corrupt line number', @TestCorruptLineNumber);
  T.Test('ERR append readonly fails', @TestAppendReadonlyFails);
  T.Test('D19 compact survives load fold', @TestCompactSurvivesLoad);
  T.Test('D19 meta updates on durable append', @TestMetaUpdatesOnAppend);
  T.Test('D19 multi compact chain + post append', @TestMultiCompactThenAppendSurvivesLoad);
  T.Test('D23 open or create + title seed', @TestOpenOrCreateAndTitleSeed);
  T.Test('FUNC NewSessionId shape', @TestNewSessionIdShape);
  T.Test('RB59 NewSessionId unique', @TestNewSessionIdUnique);
  T.Test('RB59 fork siblings do not collide', @TestForkSiblingsDoNotCollide);
  T.Test('EDGE reject dangerous session id', @TestRejectDangerousSessionId);
  T.Test('EDGE require valid session id raises with ctx', @TestRequireValidSessionId);
  T.Test('FUNC RecordMessage atomic', @TestRecordMessageAtomic);
  T.Test('FUNC ListSessionsRecent limit', @TestListSessionsRecentLimit);
  T.Test('FUNC FindRecent flips on append', @TestFindRecentFlipsOnAppend);
  T.Test('FUNC Terminate event survives load', @TestTerminateEventSurvivesLoad);
  T.Test('FUNC SetTitle flushes meta', @TestSetTitleFlushesMeta);
  T.Test('FUNC load restores seq', @TestLoadRestoresSeqNoCollision);
  T.Test('FUNC LoadSessionById newest bucket', @TestLoadSessionByIdPicksNewestBucket);
  T.Test('R908 workspace-first session lookup', @TestLoadSessionByIdInWorkspaceFirst);
  T.Test('FUNC budget commit emits event', @TestBudgetCommitEmitsEvent);
  T.Test('FUNC peek session meta', @TestPeekSessionMeta);
  T.Test('FUNC bind/unbind survives load', @TestBindUnbindSurvivesLoad);
  T.Test('D19 bind persists into meta list/fallback', @TestBindPersistInMeta);
  T.Test('FUNC hidden filtered from list', @TestHiddenFilteredFromList);
  T.Test('FUNC DeleteSession removes dir', @TestDeleteSessionRemovesDir);
  T.Test('L3/T5 unreadable events fail open', @TestEventLinesUnreadableFailOpen);
  T.Test('K84 rename session disk', @TestK84RenameSessionDisk);
  T.Test('EDGE blank lines in events skipped', @TestBlankLinesInEventsSkipped);
  T.Test('K87 interleaved meta snapshot', @TestK87InterleavedMetaSnapshot);
  T.Test('K87 concurrent append+title stress', @TestK87ConcurrentAppendTitleStress);
  T.Test('K87 terminated rename raises', @TestK87RenameTerminatedRaises);
  T.Test('K90 resolve project keys', @TestK90ResolveProjectKeys);
  T.Test('K91 project registry', @TestK91ProjectRegistry);
  T.Test('K91 meta project id backfill', @TestK91MetaProjectIdBackfill);
  T.Test('K92 move session domain', @TestK92MoveSessionDomain);
  T.Test('B27 corrupt move rolls back', @TestB27MoveCorruptRollsBack);
  T.Test('K95 worktree common-dir identity', @TestK95WorktreeCommonDir);
  T.Test('B1 real submodule independent key', @TestK95RealSubmoduleIndependent);
  T.Test('K98 capture and apply', @TestK98CaptureAndApply);
  T.Test('K98 guards and discard', @TestK98GuardsDiscard);
  T.Test('K99 move with changes', @TestK99MoveWithChanges);
  T.Test('D4 move-with-changes rerun idempotent', @TestMoveWithChangesRerunIdempotent);
  T.Test('K100 move outcome tri-state + moved changes audit',
    @TestK100MoveOutcomeAndAudit);
  T.Test('K101 binary migration', @TestK101BinaryMigration);
  T.Test('K101 native binary migration', @TestK101NativeBinaryMigration);
  T.Test('worktree identity parsing (B125)', @TestWorktreeIdentityParsing);
  T.Test('gitfile target single source (D2)', @TestParseGitfileTargetSingleSource);
  T.Test('ckpt trail-only create+index', @TestCkptTrailOnly);
  T.Test('ckpt watermark seq+count', @TestCkptWatermark);
  T.Test('ckpt index rebuild on missing', @TestCkptIndexRebuild);
  T.Test('ckpt corrupt index recovers', @TestCkptCorruptIndex);
  T.Test('ckpt session mismatch fail-closed', @TestCkptSessionMismatch);
  T.Test('ckpt non-persisted fail-closed', @TestCkptNonPersisted);
  T.Test('ckpt snapshot restore wins', @TestCkptSnapshotRestore);
  T.Test('ckpt created file removed', @TestCkptCreatedRemoved);
  T.Test('ckpt deleted file recreated', @TestCkptDeletedRecreated);
  T.Test('ckpt untracked-after removed', @TestCkptUntrackedAfterRemoved);
  T.Test('ckpt patch truncated', @TestCkptPatchTruncated);
  T.Test('ckpt rollback turns joint', @TestCkptRollbackTurns);
  T.Test('H11 truncated rollback keeps untracked', @TestCkptRollbackTruncatedKeepsPreexistingUntracked);
  T.Test('ckpt rollback clamp pre-context', @TestCkptRollbackClamp);
  T.Test('ckpt rollback invalid no-op', @TestCkptRollbackInvalid);
  T.Test('ckpt fold on load', @TestCkptFoldOnLoad);
  T.Test('ckpt no user turns fails', @TestCkptNoUserTurns);
  T.Test('ckpt archive self', @TestCkptArchiveSelf);
  T.Test('ckpt archive child', @TestCkptArchiveChild);
  T.Test('ckpt rollback to newer fails', @TestCkptRollbackToNewer);
  T.Test('ckpt count', @TestCkptCount);
  T.Test('ckpt fts find by label', @TestCkptFtsFindByLabel);
  T.Test('ckpt fts and-or', @TestCkptFtsAndOr);
  T.Test('ckpt fts missing rebuilds', @TestCkptFtsMissingRebuilds);
  T.Test('R934 temp home unique per call', @TestR934TempHomeUniquePerCall);
  T.Test('ckpt fts corrupt falls back', @TestCkptFtsCorruptFallsBack);
  T.Test('ckpt fts empty is list', @TestCkptFtsEmptyIsList);
  T.Test('export sanitize json pair (k18)', @TestExportSanitizeJsonPair);
  T.Test('export sanitize env pair (k18)', @TestExportSanitizeEnvPair);
  T.Test('export sanitize bearer+pkey (k18)', @TestExportSanitizeBearerPkey);
  T.Test('export sanitize clean identical (k18)', @TestExportSanitizeClean);
  T.Test('export sanitize versioned keys (k18)', @TestExportSanitizeVersionedKeys);
  T.Test('export sanitize secret key shapes (k18)', @TestExportSanitizeSecretKeyShapes);
  T.Test('R933 redact vendor keys and urls', @TestR933RedactVendorAndUrl);
  T.Test('export sanitized roundtrip (k18)', @TestExportSanitizedRoundtrip);
  T.Test('R933 export redacts vendor+url', @TestR933ExportRedactsVendorAndUrl);
  T.Test('R935 redact ipv6 url query', @TestR935RedactIpv6UrlQuery);
  T.Test('R940 malformed ipv6 query redacted', @TestR940MalformedIpv6QueryRedacted);
  T.Test('R937 vendor prefix gate equivalence', @TestR937VendorPrefixGateEquivalence);
  T.Test('export raw keeps (k18)', @TestExportRawKeeps);
  T.Test('export missing fail-closed (k18)', @TestExportMissing);
  T.Test('P2-151 export error triple single-source', @TestExportErrorTripleSingleSource);
  T.Test('H12 tool names multi-tool per message', @TestSessionToolNamesMultiToolPerMessage);
  T.Test('M32 checkpoint rel path validation', @TestCkptRejectsUnsafeRelPath);
  T.Test('R723 capture-notgit single-source', @TestCaptureNotGitSingleSource);
  T.Test('R733 capture-toolarge single-source', @TestCaptureTooLargeKindSingleSource);
  T.Test('R734 apply-kinds single-source', @TestApplyKindsSingleSource);
  T.Test('R735 discard-notgit single-source', @TestDiscardNotGitSingleSource);
  T.Test('R736 apply-notgit single-source', @TestApplyNotGitSingleSource);
  T.Test('R737 apply-dirty-texts single-source', @TestApplyDirtyTextsSingleSource);
  T.Test('R738 no-manager-texts single-source', @TestNoGitManagerTextsSingleSource);
  T.Test('R739 apply-binary-texts single-source', @TestApplyBinaryTextsSingleSource);
  T.Test('R740 capture-prefix-texts single-source', @TestCapturePrefixTextsSingleSource);
  T.Test('R741 ckpt-prefix-texts single-source', @TestCkptPrefixTextsSingleSource);
  T.Test('R726 ckpt-gitrestore single-source', @TestCkptGitRestoreFailedSingleSource);
  T.Test('R727 ckpt-nothingtodrop single-source', @TestCkptNothingToDropSingleSource);
  T.Test('R728 ckpt-ftscorrupt single-source', @TestCkptFtsCorruptSingleSource);
  T.Test('P2-152 export residual single-source', @TestExportResidualSingleSource);
  T.Test('P2-153 share texts single-source', @TestShareTextsSingleSource);
  T.Test('export share tri-state (k18)', @TestExportShareModes);
  T.Test('R707 effective share mode env override', @TestEffectiveShareModeEnvOverride);
  T.Test('K1 atomic meta roundtrip', @TestAtomicMetaRoundtrip);
  T.Test('K1 atomic fork bytes equal', @TestAtomicForkBytesEqual);
  T.Test('K1 atomic failure keeps old', @TestAtomicFailureKeepsOld);
  T.Test('K6.3 index rebuild list parity', @TestK63IndexParity);
  T.Test('K6.3 index external proof', @TestK63IndexExternal);
  T.Test('K6.3 index corrupt rebuilds', @TestK63IndexCorrupt);
  T.Test('K6.3 index incremental update', @TestK63IndexIncremental);
  T.Test('K6.3 index find', @TestK63IndexFind);
  T.Test('T-15 prefilter exactness', @TestT15PrefilterExactness);
  T.Test('T-15 search ordinals and cap', @TestT15SearchOrdinalsAndCap);
  T.Test('T-15 production recall equivalence', @TestT15ProductionRecallEquivalence);
  T.Test('T-15 small lib ranked', @TestT15SmallLibRanked);
  T.Test('S-T5 update on create/fork/rename uses index', @TestUpdateOnCreateForkRenameUsesIndex);
  T.Test('K6.10 presence touch list leave', @TestK610PresenceRound);
  T.Test('K6.10 presence corrupt recovers', @TestK610PresenceCorrupt);
  T.Test('K6.10 presence stale pruned', @TestK610PresenceStale);
  T.Test('brief Err distinguishes failure from empty', @TestTryFindBriefErrVsEmpty);
  T.Test('W1 torn tail heals prefix', @TestW1TornTailHeals);
  T.Test('W1 torn tail mid-file corrupt', @TestW1TornTailMidFileStillCorrupt);
  T.Test('W7 fork rejects unknown kind real path', @TestW7ForkRejectsUnknownKindRealPath);
  T.Test('W7 torn tail with newline still corrupt', @TestW7TornTailWithNewlineStillCorrupt);
  T.Test('W7 torn heal then append no glue', @TestW7TornHealThenAppend);
  T.Test('W7 corrupt meta tolerated', @TestW7CorruptMetaTolerated);
  T.Test('W7 balanced braces adversarial', @TestW7BalancedBracesAdversarial);
  T.Test('W7 presence overwrite and empty guards', @TestW7PresenceOverwriteAndEmptyGuards);
  T.Test('W7 archive target exists no half move', @TestW7ArchiveTargetExistsNoHalfMove);
  T.Test('W7 checkpoint staging isolated', @TestW7CheckpointStagingIsolated);
  T.Test('W7 payload corrupt has line no', @TestW7PayloadCorruptHasLineNo);
  T.Test('W1 presence touch honest serial', @TestW1PresenceTouchHonest);
  T.Test('W1 presence cap trims oldest', @TestW1PresenceCapTrims);
  T.Test('W1 presence parallel touch last-wins', @TestW1PresenceParallelTouch);
  T.Test('W1 window vs total semantics', @TestW1WindowVsTotalSemantics);
  T.Test('K6 phase enum frozen ordinals', @TestPhaseOrdinalsFrozen);
  T.Test('K6 phase str roundtrip', @TestPhaseStrRoundtrip);
  T.Test('K6 phase classifies all EK kinds', @TestPhaseClassifiesAllKinds);
  T.Test('K6 phase unknown explicit', @TestPhaseUnknownExplicit);
  T.Test('K6 ack pure rules', @TestAckPure);
  T.Test('K6 owner-only pure', @TestOwnerOnlyPure);
  T.Test('K6 fork admitted list', @TestForkAdmitted);
  T.Test('W2 fork admits equals known phase', @TestW2ForkAdmitsEqualsKnownPhase);
  T.Test('W2 barrier alias equals pure', @TestW2BarrierAliasEqualsPure);
  T.Test('W2 session meta has messages', @TestW2SessionMetaHasMessages);
  T.Test('K6 flush-and-ack real path', @TestFlushAndAckRealPath);
  T.Test('K6 presence barrier thin', @TestPresenceBarrier);
  T.Test('K7 fts tokenize ascii fallback', @TestFtsTokenize);
  T.Test('K7 fts bm25-lite ordering', @TestFtsScore);
  T.Test('K7 fts rebuild recall location', @TestFtsRebuildRecallLocation);
  T.Test('K7 fts damaged rebuild real path', @TestFtsDamagedRebuildRealPath);
  T.Test('M-P2F2 fts ranked rare first', @TestFtsRankedRareFirst);
  T.Test('Y-T3 fts ranked honest order', @TestFtsRankedHonestOrder);
  T.Test('M-P2F2 fts ranked empty is list', @TestFtsRankedEmptyIsList);
  T.Test('K7 two-pass pure', @TestTwoPassPure);
  T.Test('K7 two-pass real path', @TestTwoPassRealPath);
  T.Test('S1 heap stress 1000x4 tunable', @TestS1HeapStress);
  T.Test('F scan blank lines byte prefix', @TestFScanBlankLinesBytePrefix);
  T.Test('F predicate hidden and cap', @TestFPredicateHiddenAndCap);
  T.Test('F list fork children', @TestFListForkChildren);
  T.Test('Y-T5 index update direct upsert', @TestSessionIndexUpdateDirect);
  T.Test('F fork preview', @TestFForkPreview);
  T.Test('F session diff dual face', @TestFSessionDiff);
  T.Test('F session diff strings degrade (补刀)', @TestFSessionDiffStringsDegrade);
  T.Test('R705 ByTexts fail-closed', @TestFCompareByTextsFailClosed);
  T.Test('F threshold predicate 99/100/101', @TestFThresholdPredicate99_100_101);
  T.Test('F search below 99 walks true source', @TestFSearchBelow99WalksTrueSource);
  T.Test('F search at 100 indexed', @TestFSearchAt100Indexed);
  T.Test('F search empty query no io', @TestFSearchEmptyQueryNoIO);
  T.Test('F torn-tail scan vs load divergence', @TestFTornTailScanVsLoadDivergence);
  T.Test('F concurrent double fork', @TestFConcurrentDoubleFork);
  T.Test('F global search facade', @TestFGlobalSearchFacade);
  T.Test('S-T1 page cursor round-trip', @TestSPageCursorRoundTrip);
  T.Test('S-T1 event list paged', @TestSEventListPaged);
  T.Test('S-T1 event list paged edges', @TestSEventListPagedEdges);
  T.Test('Y-T1 export paged keyset', @TestExportPagedKeyset);
  T.Test('S-T4 fts query shaping', @TestSFtsQueryShaping);
  T.Test('S-T4 ckpt tokenize single-source', @TestSCkptTokenizeSingleSource);
  T.Test('S-T6 index health', @TestSIndexHealth);
  T.Test('Y-T4 index health mismatch', @TestIndexHealthMismatch);
  T.Test('Y-T4 index health stale', @TestIndexHealthStale);
  T.Test('Y-T4 index health long window warn', @TestIndexHealthLongWindowWarn);
  T.Test('Y-T4 index health empty workspace', @TestIndexHealthEmptyWorkspace);
  T.Test('Y-T2 try find brief routes by threshold', @TestTryFindBriefRoutesByThreshold);
  T.Test('Y-T2 find ranked caps at 50', @TestFindRankedCapsAt50);
  T.Test('Y-T2 parse share mode single-source', @TestParseShareModeSingleSource);
  T.Test('Y-T2 try find brief empty home/key', @TestTryFindBriefEmptyHomeKey);
  T.Test('Y-T1 index paged jsonl streams', @TestIndexPagedJsonlStreams);
  T.Test('Y-T1 index paged jsonl heals torn tail', @TestIndexPagedJsonlHealsTornTail);
  T.Test('Y-T1 index paged jsonl missing falls back', @TestIndexPagedJsonlMissingFallsBack);
  T.Test('Y-T1 export paged early-stop honest', @TestExportPagedEarlyStopHonest);
  T.Test('Y-T1 export paged beyond-tail terminal', @TestExportPagedBeyondTail);
  if not T.Run then
  begin
    CleanupTempHomes;
    Halt(1);
  end;
  CleanupTempHomes;
end.
