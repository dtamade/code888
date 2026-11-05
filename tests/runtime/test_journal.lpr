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
  code888.runtime.journal;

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

begin
  Randomize;
  T := TTestSuite.Create('runtime-journal');
  T.Test('lifecycle intent done', @TestLifecycle);
  T.Test('failed terminal', @TestFailedTerminal);
  T.Test('abandon idempotent', @TestAbandonIdempotent);
  T.Test('claim resume idempotent', @TestClaimIdempotent);
  T.Test('corrupt line tolerated', @TestCorruptLineTolerated);
  T.Test('R910 audit reports damage', @TestJournalAuditReportsDamage);
  T.Test('key stability', @TestKeyStability);
  T.Test('prompt cut', @TestPromptCut);
  T.Test('seq across reopen', @TestSeqAcrossReopen);
  T.Test('latest flag', @TestLatestFlag);
  T.Test('empty persist dir', @TestEmptyPersistDir);
  T.Test('scan performance', @TestScanPerformance);
  if not T.Run then
    Halt(1);
end.
