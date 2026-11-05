program test_journal;

{**
 * T-32 运行层意图日志（runtime 模块）门测：
 * intent → 终态/放弃/续跑认领的幂等与扫描口径；坏行容忍；prompt 截断；
 * 跨进程重开 seq 单调；latest 标记；1000 条扫描的性能下限。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.test,
  nextpas.core.time,
  code888.runtime.journal,
  code888.runtime.tooljournal;

var
  T: TTestSuite;

function NewRoot(const ATag: string): string;
begin
  Result := PathJoin2(GetTempDir, 'code888-journal-' + ATag + '-' +
    IntToStr(GetTickCount64) + '-' + IntToStr(Random(1000000)));
  MkdirAll(Result);
end;

procedure DropRoot(const ADir: string);
begin
  try
    RemoveAll(ADir);
  except
  end;
end;

procedure TestLifecycle;
var
  Dir, Id: string;
  J: TRunJournal;
  L: TRunJournalUnfinishedArray;
begin
  Dir := NewRoot('life');
  try
    J := TRunJournal.Create('s1', Dir);
    try
      CheckTrue(J.BeginTurn('hello', 0, Id), 'intent written');
      CheckEqual(Int64(1), Int64(Length(J.ScanUnfinished)), 'one unfinished');
      CheckTrue(FileExists(J.Path), 'journal exists after intent');
      J.FinishTurn(Id, '');
      L := J.ScanUnfinished;
      CheckEqual(Int64(0), Int64(Length(L)), 'done retires intent');
      J.FinishTurn(Id, '');   { 同进程重复终态：不再追加事件 }
      L := J.ScanUnfinished;
      CheckEqual(Int64(0), Int64(Length(L)), 'second terminal harmless');
    finally
      J.Free;
    end;
  finally
    DropRoot(Dir);
  end;
end;

procedure TestFailedTerminal;
var
  Dir, Id: string;
  J: TRunJournal;
begin
  Dir := NewRoot('failed');
  try
    J := TRunJournal.Create('s1', Dir);
    try
      CheckTrue(J.BeginTurn('boom', 0, Id), 'intent');
      J.FinishTurn(Id, 'provider exploded');
      CheckEqual(Int64(0), Int64(Length(J.ScanUnfinished)), 'failed retires');
      CheckTrue(Pos('turn_failed', ReadFileText(J.Path)) > 0, 'failed kind');
    finally
      J.Free;
    end;
  finally
    DropRoot(Dir);
  end;
end;

procedure TestAbandonIdempotent;
var
  Dir, Id: string;
  J: TRunJournal;
begin
  Dir := NewRoot('abandon');
  try
    J := TRunJournal.Create('s1', Dir);
    try
      CheckTrue(J.BeginTurn('drop me', 0, Id), 'intent');
      CheckTrue(J.Abandon(Id), 'abandon first wins');
      CheckFalse(J.Abandon(Id), 'abandon second refused');
      CheckFalse(J.Abandon('t999'), 'abandon unknown refused');
      CheckEqual(Int64(0), Int64(Length(J.ScanUnfinished)),
        'abandoned not unfinished');
    finally
      J.Free;
    end;
  finally
    DropRoot(Dir);
  end;
end;

procedure TestClaimIdempotent;
var
  Dir, Id, Key, Key2: string;
  J: TRunJournal;
begin
  Dir := NewRoot('claim');
  try
    J := TRunJournal.Create('s1', Dir);
    try
      CheckTrue(J.BeginTurn('resume me', 3, Id), 'intent');
      Key := RunJournalKeyOf('s1', Id, 'resume me');
      CheckTrue(J.ClaimResume(Id, Key2), 'claim first wins');
      CheckEqual(Key, Key2, 'claim returns intent key');
      CheckFalse(J.ClaimResume(Id, Key2), 'claim second refused');
      CheckFalse(J.ClaimResume('t999', Key2), 'claim unknown refused');
      CheckEqual(Int64(0), Int64(Length(J.ScanUnfinished)),
        'resumed not unfinished');
    finally
      J.Free;
    end;
  finally
    DropRoot(Dir);
  end;
end;

procedure TestCorruptLineTolerated;
var
  Dir, Id: string;
  J: TRunJournal;
  L: TRunJournalUnfinishedArray;
begin
  Dir := NewRoot('corrupt');
  try
    J := TRunJournal.Create('s1', Dir);
    try
      CheckTrue(J.BeginTurn('survives', 0, Id), 'intent');
      AppendFileText(J.Path, 'not json at all' + #10);
      AppendFileText(J.Path,
        '{"v":1,"seq":99,"kind":"turn_intent","turn":"t98",' +
        '"key":"x","session":"s1","prompt":"forged","state":"",' +
        '"messages":0,"prompt_cut":false,"hash":"deadbeef"}' + #10);
      L := J.ScanUnfinished;
      CheckEqual(Int64(1), Int64(Length(L)), 'bad lines skipped');
      CheckEqual(Id, L[0].Turn, 'original intent intact');
      CheckTrue(L[0].Latest, 'forged seq cannot clear latest');
      CheckTrue(RunJournalMaxSeq(J.Path) >= 2, 'max seq readable');
    finally
      J.Free;
    end;
  finally
    DropRoot(Dir);
  end;
end;

{ R910：恢复列表可 fail-soft 跳过坏行，但完整性审计必须把它们数出来。 }
procedure TestJournalAuditReportsDamage;
var
  Dir, Id: string;
  J: TRunJournal;
  A: TRunJournalAudit;
begin
  Dir := NewRoot('audit');
  try
    J := TRunJournal.Create('s1', Dir);
    try
      CheckTrue(J.BeginTurn('valid intent', 0, Id), 'intent');
    finally
      J.Free;
    end;
    CheckTrue(RunJournalAudit('s1', Dir, A), 'audit reads file');
    CheckTrue(A.Exists, 'journal exists');
    CheckEqual(Int64(1), Int64(A.Valid), 'one valid line');
    CheckEqual(Int64(0), Int64(A.BadJson), 'no bad json yet');
    CheckEqual(Int64(1), Int64(A.Unfinished), 'one unfinished turn');

    AppendFileText(RunJournalPath(Dir), 'not json at all' + #10);
    AppendFileText(RunJournalPath(Dir),
      '{"v":1,"seq":99,"kind":"turn_intent","turn":"t98",' +
      '"key":"x","session":"s1","prompt":"forged","state":"",' +
      '"messages":0,"prompt_cut":false,"hash":"deadbeef"}' + #10);
    CheckTrue(RunJournalAudit('s1', Dir, A), 'audit re-reads file');
    CheckEqual(Int64(1), Int64(A.BadJson), 'bad json counted');
    CheckEqual(Int64(1), Int64(A.BadHash), 'forged hash counted');
    CheckEqual(Int64(0), Int64(A.BadSeq), 'invalid lines excluded from seq audit');
    CheckEqual(Int64(2), Int64(A.Lines - A.Valid), 'all damaged lines visible');
  finally
    DropRoot(Dir);
  end;
end;

procedure TestKeyStability;
var
  A, B, C: string;
begin
  A := RunJournalKeyOf('s1', 't1', 'hello');
  B := RunJournalKeyOf('s1', 't1', 'hello');
  C := RunJournalKeyOf('s1', 't1', 'hellO');
  CheckEqual(A, B, 'key stable');
  CheckTrue(A <> C, 'key binds prompt');
  CheckEqual(RunJournalHashOf('turn_done', 'x'),
    RunJournalHashOf('turn_done', 'x'), 'hash stable');
end;

procedure TestPromptCut;
var
  Dir, Id, Big, Stored: string;
  J: TRunJournal;
  L: TRunJournalUnfinishedArray;
  I: Integer;
begin
  Dir := NewRoot('cut');
  try
    SetLength(Big, kRunJournalPromptMax + 1024);
    for I := 1 to Length(Big) do
      Big[I] := 'a';
    J := TRunJournal.Create('s1', Dir);
    try
      CheckTrue(J.BeginTurn(Big, 0, Id), 'intent with big prompt');
      L := J.ScanUnfinished;
      CheckEqual(Int64(1), Int64(Length(L)), 'one unfinished');
      CheckTrue(L[0].PromptCut, 'prompt_cut flagged');
      Stored := L[0].Prompt;
      CheckEqual(Int64(kRunJournalPromptMax), Int64(Length(Stored)),
        'prompt capped');
    finally
      J.Free;
    end;
  finally
    DropRoot(Dir);
  end;
end;

procedure TestSeqAcrossReopen;
var
  Dir, Id1, Id2: string;
  J: TRunJournal;
begin
  Dir := NewRoot('reopen');
  try
    J := TRunJournal.Create('s1', Dir);
    try
      CheckTrue(J.BeginTurn('one', 0, Id1), 'first intent');
      J.FinishTurn(Id1, '');
    finally
      J.Free;
    end;
    J := TRunJournal.Create('s1', Dir);
    try
      CheckTrue(J.BeginTurn('two', 0, Id2), 'second intent');
      CheckTrue(Id2 <> Id1, 'turn id monotonic across reopen');
      CheckEqual(Int64(3), RunJournalMaxSeq(J.Path),
        'seq continues after reopen');
    finally
      J.Free;
    end;
  finally
    DropRoot(Dir);
  end;
end;

procedure TestLatestFlag;
var
  Dir, Id1, Id2: string;
  J: TRunJournal;
  L: TRunJournalUnfinishedArray;
begin
  Dir := NewRoot('latest');
  try
    J := TRunJournal.Create('s1', Dir);
    try
      CheckTrue(J.BeginTurn('old', 0, Id1), 'first intent');
      CheckTrue(J.BeginTurn('new', 0, Id2), 'second intent');
      L := J.ScanUnfinished;
      CheckEqual(Int64(2), Int64(Length(L)), 'two unfinished');
      CheckFalse(L[0].Latest, 'older not latest');
      CheckTrue(L[1].Latest, 'newest latest');
    finally
      J.Free;
    end;
  finally
    DropRoot(Dir);
  end;
end;

procedure TestEmptyPersistDir;
var
  J: TRunJournal;
  Id: string;
begin
  J := TRunJournal.Create('s1', '');
  try
    CheckFalse(J.BeginTurn('no dir', 0, Id), 'no persist dir refused');
    CheckEqual('', Id, 'no turn id');
  finally
    J.Free;
  end;
end;

procedure TestScanPerformance;
const
  kTurns = 1000;
var
  Dir, Id: string;
  J: TRunJournal;
  L: TRunJournalUnfinishedArray;
  I: Integer;
  Start: QWord;
begin
  Dir := NewRoot('perf');
  try
    J := TRunJournal.Create('s1', Dir);
    try
      for I := 1 to kTurns do
        CheckTrue(J.BeginTurn('p' + IntToStr(I), I, Id), 'intent ' + IntToStr(I));
      Start := GetTickCount64;
      L := J.ScanUnfinished;
      CheckTrue(GetTickCount64 - Start <= 2000,
        'scan ' + IntToStr(kTurns) + ' entries <= 2000ms');
      CheckEqual(Int64(kTurns), Int64(Length(L)), 'all unfinished listed');
      CheckEqual(Int64(kTurns), RunJournalMaxSeq(J.Path), 'max seq');
    finally
      J.Free;
    end;
  finally
    DropRoot(Dir);
  end;
end;

{ R914：工具 intent-commit 台账。intent 先落盘、commit 后落盘；
  只有 intent 无 commit = in-flight 未决，必须可列出交人工对账。 }
procedure TestToolLedgerRoundTrip;
var
  Dir, Session: string;
  A: TToolLedgerAudit;
  E: TToolLedgerEntryArray;
begin
  Dir := NewRoot('toolledger');
  Session := 's-tool';
  try
    CheckTrue(ToolLedgerIntent(Dir, Session, 't1', 'call-a', 'write_file',
      '{"path":"a.txt"}', 1), 'intent 1 fsync ok');
    CheckTrue(ToolLedgerCommit(Dir, Session, 't1', 'call-a', 'ok', 2),
      'commit 1 fsync ok');
    CheckTrue(ToolLedgerAudit(Session, Dir, A), 'audit reads ledger');
    CheckTrue(A.Exists, 'ledger exists');
    CheckEqual(Int64(1), Int64(A.IntentCount), 'one intent');
    CheckEqual(Int64(1), Int64(A.CommitCount), 'one commit');
    CheckEqual(Int64(1), Int64(A.Committed), 'call-a committed');
    CheckEqual(Int64(0), Int64(A.InFlight), 'no in-flight');
    CheckEqual(Int64(0), Int64(A.BadHash), 'no bad hash');
    CheckEqual(Int64(0), Int64(A.OrphanCommit), 'no orphan commit');
    CheckEqual(Int64(0), Int64(ToolLedgerInFlight(Session, Dir, E)),
      'in-flight list empty');
  finally
    DropRoot(Dir);
  end;
end;

procedure TestToolLedgerInFlightVisible;
var
  Dir, Session: string;
  A: TToolLedgerAudit;
  E: TToolLedgerEntryArray;
begin
  Dir := NewRoot('toolinflight');
  Session := 's-tool';
  try
    CheckTrue(ToolLedgerIntent(Dir, Session, 't1', 'call-a', 'write_file',
      '{"path":"a.txt"}', 1), 'call-a intent');
    CheckTrue(ToolLedgerCommit(Dir, Session, 't1', 'call-a', 'ok', 2),
      'call-a commit');
    { call-b 模拟：intent 已 fsync，工具执行中进程被 SIGKILL，无 commit }
    CheckTrue(ToolLedgerIntent(Dir, Session, 't1', 'call-b', 'exec',
      '{"cmd":"make"}', 3), 'call-b intent (crash here)');
    CheckTrue(ToolLedgerAudit(Session, Dir, A), 'audit after simulated crash');
    CheckEqual(Int64(2), Int64(A.IntentCount), 'two intents');
    CheckEqual(Int64(1), Int64(A.CommitCount), 'one commit');
    CheckEqual(Int64(1), Int64(A.Committed), 'call-a committed');
    CheckEqual(Int64(1), Int64(A.InFlight), 'call-b is in-flight');
    CheckEqual(Int64(1), Int64(ToolLedgerInFlight(Session, Dir, E)),
      'in-flight list has one');
    CheckEqual('call-b', E[0].CallId, 'in-flight call id');
    CheckEqual('exec', E[0].Tool, 'in-flight tool');
    CheckEqual(ToolParamsHash('exec', '{"cmd":"make"}'), E[0].ParamsHash,
      'in-flight params hash');
  finally
    DropRoot(Dir);
  end;
end;

procedure TestToolLedgerDamageNamed;
var
  Dir, Session, P: string;
  A: TToolLedgerAudit;
begin
  Dir := NewRoot('tooldamage');
  Session := 's-tool';
  try
    CheckTrue(ToolLedgerIntent(Dir, Session, 't1', 'call-a', 'write_file',
      '{"path":"a.txt"}', 1), 'valid intent');
    P := ToolLedgerPath(Dir);
    AppendFileText(P, 'not json at all' + #10);
    AppendFileText(P,
      '{"v":1,"seq":9,"kind":"commit","session":"s-tool","turn":"t1",' +
      '"call":"ghost","state":"ok","hash":"deadbeef"}' + #10);
    CheckTrue(ToolLedgerAudit(Session, Dir, A), 'audit reads damaged ledger');
    CheckEqual(Int64(1), Int64(A.BadJson), 'bad json named');
    CheckEqual(Int64(1), Int64(A.BadHash), 'forged hash named');
    CheckEqual(Int64(0), Int64(A.OrphanCommit),
      'forged row excluded from pairing');
    CheckEqual(Int64(1), Int64(A.InFlight),
      'valid intent without commit stays in-flight');
  finally
    DropRoot(Dir);
  end;
end;

{ R914 真机回归：模型每轮重发同名 call_id 是合法多轮（replay fixture 恒
  定重放 call_1）；逐对抵消后必须全 settled，不得误报 duplicate/damage。 }
procedure TestToolLedgerMultiRoundSameCall;
var
  Dir, Session: string;
  A: TToolLedgerAudit;
  I: Integer;
begin
  Dir := NewRoot('toolmulti');
  Session := 's-tool';
  try
    for I := 1 to 10 do
    begin
      CheckTrue(ToolLedgerIntent(Dir, Session, 't1', 'call_1', 'bash',
        '{"cmd":"echo"}', I * 2 - 1), 'intent round ' + IntToStr(I));
      CheckTrue(ToolLedgerCommit(Dir, Session, 't1', 'call_1', 'ok',
        I * 2), 'commit round ' + IntToStr(I));
    end;
    CheckTrue(ToolLedgerAudit(Session, Dir, A), 'audit multi-round');
    CheckEqual(Int64(10), Int64(A.IntentCount), '10 intents');
    CheckEqual(Int64(10), Int64(A.CommitCount), '10 commits');
    CheckEqual(Int64(10), Int64(A.Committed), 'all 10 settled');
    CheckEqual(Int64(0), Int64(A.InFlight), 'no in-flight');
    CheckEqual(Int64(0), Int64(A.Duplicate), 'same call_id not duplicate');
    CheckEqual(Int64(0), Int64(A.OrphanCommit), 'no orphan');
  finally
    DropRoot(Dir);
  end;
end;

{ R915 回归：seq 是台账文件级（会话级）连续值。模拟跨 turn 的新实例
  从 ToolLedgerMaxSeq 续写，严格 seq 审计必须全绿（旧行为每 turn 从 0
  重来 → 整个新 turn 被判 BadSeq，健康会话假红）。 }
procedure TestToolLedgerMaxSeqAcrossTurns;
var
  Dir, Session: string;
  A: TToolLedgerAudit;
  Base, I: Int64;
begin
  Dir := NewRoot('toolmaxseq');
  Session := 's-tool';
  try
    { 第一个 turn：10 轮 intent/commit }
    Base := ToolLedgerMaxSeq(Session, Dir);
    CheckEqual(Int64(0), Base, 'empty ledger max seq = 0');
    for I := 1 to 10 do
    begin
      CheckTrue(ToolLedgerIntent(Dir, Session, 't1', 'call_1', 'bash',
        '{"cmd":"echo"}', Base + I * 2 - 1), 't1 intent');
      CheckTrue(ToolLedgerCommit(Dir, Session, 't1', 'call_1', 'ok',
        Base + I * 2), 't1 commit');
    end;
    CheckEqual(Int64(20), ToolLedgerMaxSeq(Session, Dir), 'max seq after t1');
    { 第二个 turn：新实例从 max 续写，不得从 1 重来 }
    Base := ToolLedgerMaxSeq(Session, Dir);
    CheckEqual(Int64(20), Base, 't2 starts at 20');
    for I := 1 to 10 do
    begin
      CheckTrue(ToolLedgerIntent(Dir, Session, 't2', 'call_1', 'bash',
        '{"cmd":"echo"}', Base + I * 2 - 1), 't2 intent');
      CheckTrue(ToolLedgerCommit(Dir, Session, 't2', 'call_1', 'ok',
        Base + I * 2), 't2 commit');
    end;
    CheckEqual(Int64(40), ToolLedgerMaxSeq(Session, Dir), 'max seq after t2');
    CheckTrue(ToolLedgerAudit(Session, Dir, A), 'audit across turns');
    CheckEqual(Int64(20), Int64(A.IntentCount), '20 intents');
    CheckEqual(Int64(20), Int64(A.CommitCount), '20 commits');
    CheckEqual(Int64(20), Int64(A.Committed), 'all settled');
    CheckEqual(Int64(0), Int64(A.InFlight), 'no in-flight');
    CheckEqual(Int64(0), Int64(A.BadSeq), 'no seq breaks across turns');
    { 其它会话的行不得抬高本会话 seq（本夹具全是 s-tool 行） }
    CheckEqual(Int64(0), ToolLedgerMaxSeq('s-other', Dir),
      'foreign session sees zero');
  finally
    DropRoot(Dir);
  end;
end;

{ R916：session recover --retry 显式重跑取代旧未决。
  supersede 必须把 intent 从 active InFlight 移到 Superseded，
  且**绝不**冒充 commit（Committed 不变），副作用状态仍未知。 }
procedure TestToolLedgerSupersede;
var
  Dir, Session: string;
  A: TToolLedgerAudit;
  E: TToolLedgerEntryArray;
begin
  Dir := NewRoot('toolsupersede');
  Session := 's-tool';
  try
    CheckTrue(ToolLedgerIntent(Dir, Session, 't1', 'call-a', 'bash',
      '{"cmd":"echo"}', 1), 'intent (crash here)');
    CheckTrue(ToolLedgerAudit(Session, Dir, A), 'audit pre-supersede');
    CheckEqual(Int64(1), Int64(A.InFlight), 'one active in-flight');
    CheckEqual(Int64(0), Int64(A.Superseded), 'nothing superseded yet');
    CheckEqual(Int64(1), Int64(ToolLedgerInFlight(Session, Dir, E)),
      'in-flight list has call-a');

    CheckTrue(ToolLedgerSupersede(Dir, Session, 't1', 'call-a',
      'session recover --retry', 2), 'supersede fsync ok');
    CheckTrue(ToolLedgerAudit(Session, Dir, A), 'audit post-supersede');
    CheckEqual(Int64(0), Int64(A.InFlight), 'no active in-flight');
    CheckEqual(Int64(1), Int64(A.Superseded), 'one superseded');
    CheckEqual(Int64(0), Int64(A.Committed),
      'supersede is NOT a commit (no false "done")');
    CheckEqual(Int64(0), Int64(A.OrphanCommit), 'supersede paired, not orphan');
    CheckEqual(Int64(0), Int64(A.BadHash), 'supersede hash valid');
    CheckEqual(Int64(0), Int64(A.BadSeq), 'supersede seq valid');
    CheckEqual(Int64(0), Int64(ToolLedgerInFlight(Session, Dir, E)),
      'active in-flight list empty after supersede');

    { 负控：伪造 orphan supersede（无对应 intent）→ 必须具名 OrphanCommit }
    CheckTrue(ToolLedgerSupersede(Dir, Session, 't9', 'ghost',
      'forged', 3), 'orphan supersede written');
    CheckTrue(ToolLedgerAudit(Session, Dir, A), 'audit with orphan');
    CheckEqual(Int64(1), Int64(A.OrphanCommit), 'orphan supersede named');
    CheckEqual(Int64(1), Int64(A.Superseded), 'real one still superseded');
  finally
    DropRoot(Dir);
  end;
end;

procedure TestToolLedgerHashSingleSource;
var
  H1, H2, P1, P2: string;
begin
  H1 := ToolLedgerHashOf('intent', 's', 't1', 'c1', 'v');
  H2 := ToolLedgerHashOf('intent', 's', 't1', 'c1', 'v');
  CheckEqual(H1, H2, 'hash deterministic');
  CheckFalse(H1 = ToolLedgerHashOf('commit', 's', 't1', 'c1', 'v'),
    'kind scoped');
  CheckFalse(H1 = ToolLedgerHashOf('intent', 's', 't1', 'c2', 'v'),
    'call scoped');
  P1 := ToolParamsHash('write_file', '{"path":"a"}');
  P2 := ToolParamsHash('write_file', '{"path":"b"}');
  CheckFalse(P1 = P2, 'params hash sensitive to input');
  CheckFalse(P1 = ToolParamsHash('exec', '{"path":"a"}'), 'tool scoped');
end;

begin
  Randomize;
  T := TTestSuite.Create('runtime-journal');
  T.Test('lifecycle intent done', @TestLifecycle);
  T.Test('failed terminal', @TestFailedTerminal);
  T.Test('abandon idempotent', @TestAbandonIdempotent);
  T.Test('claim resume idempotent', @TestClaimIdempotent);
  T.Test('corrupt line tolerated', @TestCorruptLineTolerated);
  T.Test('R910 audit reports damage', @TestJournalAuditReportsDamage);
  T.Test('R914 tool ledger round trip', @TestToolLedgerRoundTrip);
  T.Test('R914 tool ledger in-flight visible', @TestToolLedgerInFlightVisible);
  T.Test('R914 tool ledger damage named', @TestToolLedgerDamageNamed);
  T.Test('R914 tool ledger multi-round same call', @TestToolLedgerMultiRoundSameCall);
  T.Test('R915 tool ledger max seq across turns', @TestToolLedgerMaxSeqAcrossTurns);
  T.Test('R916 tool ledger supersede', @TestToolLedgerSupersede);
  T.Test('R914 tool ledger hash single source', @TestToolLedgerHashSingleSource);
  T.Test('key stability', @TestKeyStability);
  T.Test('prompt cut', @TestPromptCut);
  T.Test('seq across reopen', @TestSeqAcrossReopen);
  T.Test('latest flag', @TestLatestFlag);
  T.Test('empty persist dir', @TestEmptyPersistDir);
  T.Test('scan performance', @TestScanPerformance);
  if not T.Run then
    Halt(1);
end.
