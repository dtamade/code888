program test_editor_ai_queue;

{ T7.1 — AI 补丁提案队列纯门测。
  钉住：同路径串行（前条未决时后条不 ready）、异路径并行（互不阻塞）、
  拒绝也推进、条目身份（ProposalId/SourceSessionId）保留、边界 fail-soft。 }

{$mode objfpc}{$H+}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.text.conv,
  nextpas.core.time,
  code888.tui.editor.ai.queue;

var
  T: TTestSuite;

procedure TestSamePathSerialDifferentPathParallel;
var
  Q: TEditorAiProposalQueue;
  A, B, C: Integer;
begin
  Q := TEditorAiProposalQueue.Create;
  try
    A := Q.Add(1, 'w/a.pas', 'sess-a');
    B := Q.Add(2, 'w/a.pas', 'sess-b');
    C := Q.Add(3, 'w/b.pas', 'sess-a');
    CheckEqual(Int64(3), Int64(Q.Count), 'three entries');
    CheckTrue(Q.Ready(A), 'first same-path proposal ready');
    CheckFalse(Q.Ready(B), 'second same-path waits for first');
    CheckTrue(Q.Ready(C), 'different path is independent/parallel');
    CheckEqual(Int64(2), Int64(Q.ReadyCount), 'two independent paths ready');
    CheckEqual(Int64(A), Int64(Q.NextReady), 'first ready is A');

    CheckTrue(Q.Resolve(A, True), 'resolve A applied');
    CheckFalse(Q.Ready(A), 'applied entry no longer ready');
    CheckTrue(Q.Ready(B), 'B ready after A resolved');
    CheckTrue(Q.Ready(C), 'C stays ready');
    CheckEqual(Int64(2), Int64(Q.PendingCount), 'pending count stays 2');
    CheckEqual('sess-b', Q.EntryAt(B).SourceSessionId, 'session id kept');
    CheckEqual(Int64(2), Q.EntryAt(B).ProposalId, 'proposal id kept');

    CheckTrue(Q.Resolve(B, False), 'resolve B rejected');
    CheckTrue(Q.Resolve(C, True), 'resolve C applied');
    CheckEqual(Int64(0), Int64(Q.PendingCount), 'queue drained');
    CheckEqual(Int64(-1), Int64(Q.NextReady), 'no ready entries left');
  finally
    Q.Free;
  end;
end;

procedure TestRejectAdvancesAndEdges;
var
  Q: TEditorAiProposalQueue;
  A, B: Integer;
begin
  Q := TEditorAiProposalQueue.Create;
  try
    CheckEqual(Int64(-1), Int64(Q.NextReady), 'empty queue no ready');
    CheckEqual('', Q.EntryAt(0).Path, 'out-of-range entry fail-soft');
    CheckFalse(Q.Ready(-1), 'negative index not ready');
    CheckFalse(Q.Resolve(0, True), 'cannot resolve missing entry');

    A := Q.Add(10, 'w/a.pas', 's1');
    B := Q.Add(11, 'w/a.pas', 's2');
    CheckFalse(Q.Ready(B), 'B blocked by A');
    CheckTrue(Q.Resolve(A, False), 'A rejected advances queue');
    CheckTrue(Q.Ready(B), 'B ready after reject');
    CheckFalse(Q.Resolve(A, True), 'double resolve refused');
    CheckTrue(Q.EntryAt(A).State = qisRejected, 'A state rejected');
    CheckTrue(Q.Resolve(B, True), 'B applied');
    CheckEqual(Int64(0), Int64(Q.PendingCount), 'no pending');

    Q.Clear;
    CheckEqual(Int64(0), Int64(Q.Count), 'clear empties');
  finally
    Q.Free;
  end;
end;

procedure TestHundredFileQueueBudget;
var
  Q: TEditorAiProposalQueue;
  LStart: Int64;
  LI, LReady, LDone: Integer;
begin
  Q := TEditorAiProposalQueue.Create;
  try
    for LI := 0 to 99 do
      Q.Add(LI, 'w/f' + IntToStr(LI mod 10) + '.pas', 'sess-' +
        IntToStr(LI mod 3));
    LStart := Int64(GetTickCount64);
    { 10 路径各 10 条：每轮每路径只放行一条 → 10 轮清空。 }
    LDone := 0;
    while Q.PendingCount > 0 do
    begin
      LReady := Q.ReadyCount;
      CheckTrue(LReady <= 10, 'at most one ready per path');
      for LI := 0 to Q.Count - 1 do
        if Q.Ready(LI) then
        begin
          CheckTrue(Q.Resolve(LI, True), 'resolve ready');
          Inc(LDone);
        end;
    end;
    LStart := Int64(GetTickCount64) - LStart;
    CheckEqual(Int64(100), Int64(LDone), 'all 100 resolved');
    CheckTrue(LStart <= 1000, '100-entry queue <=1s (ms=' +
      IntToStr(LStart) + ')');
  finally
    Q.Free;
  end;
end;

begin
  T := TTestSuite.Create('tui editor ai queue (T7.1)');
  T.Test('same path serial / different path parallel', @TestSamePathSerialDifferentPathParallel);
  T.Test('reject advances + edges', @TestRejectAdvancesAndEdges);
  T.Test('100-entry queue budget', @TestHundredFileQueueBudget);
  if not T.Run then
    Halt(1);
end.
